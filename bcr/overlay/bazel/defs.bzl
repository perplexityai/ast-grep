"""Bazel rules for bundling custom tree-sitter languages with ast-grep via runfiles."""

load("@rules_cc//cc:cc_binary.bzl", "cc_binary")
load("@rules_rs//rs:rust_binary.bzl", "rust_binary")

AstGrepLanguageInfo = provider(
    doc = "Metadata and shared library for a custom tree-sitter grammar bundled with ast-grep.",
    fields = {
        "expando_char": "Optional single-character string used as expandoChar.",
        "extensions": "List of file extensions (without leading dot) associated with this language.",
        "lang_name": "Language name registered in ast-grep customLanguages.",
        "library": "File: compiled shared library (.so / .dylib / .dll) for the grammar.",
        "meta_var_char": "Optional single-character string used as metaVarChar.",
        "symbol": "C symbol name returning `const TSLanguage *` (e.g. `tree_sitter_typespec`).",
    },
)

def _rlocation_path(ctx, file):
    if file.short_path.startswith("../"):
        return file.short_path[len("../"):]
    return ctx.workspace_name + "/" + file.short_path

def _ast_grep_language_impl(ctx):
    lang_name = ctx.attr.lang_name or ctx.label.name
    symbol = ctx.attr.symbol or ("tree_sitter_" + lang_name.lower().replace("-", "_"))

    if ctx.attr.expando_char and len(ctx.attr.expando_char) != 1:
        fail("expando_char must be a single character, got: %r" % ctx.attr.expando_char)
    if ctx.attr.meta_var_char and len(ctx.attr.meta_var_char) != 1:
        fail("meta_var_char must be a single character, got: %r" % ctx.attr.meta_var_char)

    lib_file = ctx.file.library
    return [
        AstGrepLanguageInfo(
            lang_name = lang_name,
            library = lib_file,
            symbol = symbol,
            extensions = [ext.lstrip(".") for ext in ctx.attr.extensions],
            expando_char = ctx.attr.expando_char,
            meta_var_char = ctx.attr.meta_var_char,
        ),
        DefaultInfo(
            files = depset([lib_file]),
            runfiles = ctx.runfiles(files = [lib_file]),
        ),
    ]

_ast_grep_language = rule(
    implementation = _ast_grep_language_impl,
    attrs = {
        "expando_char": attr.string(default = ""),
        "extensions": attr.string_list(mandatory = True),
        "lang_name": attr.string(default = ""),
        "library": attr.label(
            allow_single_file = True,
            mandatory = True,
        ),
        "meta_var_char": attr.string(default = ""),
        "symbol": attr.string(default = ""),
    },
)

def ast_grep_language(
        name,
        extensions,
        deps = None,
        library = None,
        lang_name = "",
        symbol = "",
        expando_char = "",
        meta_var_char = "",
        visibility = None,
        **kwargs):
    """Declares a custom tree-sitter language plugin for ast-grep.

    Provide either `deps` (one or more `cc_library` targets such as a tree-sitter
    parser + optional scanner, which are linked into a platform-appropriate shared
    library automatically) or `library` (an existing `.so`/`.dylib`/`.dll` target).
    """
    if bool(deps) == bool(library):
        fail("ast_grep_language %r requires exactly one of `deps` or `library`" % name)

    lib_target = library
    if deps:
        so_name = "libast_grep_lang_" + name + ".so"
        dylib_name = "libast_grep_lang_" + name + ".dylib"
        dll_name = "ast_grep_lang_" + name + ".dll"
        cc_binary(
            name = so_name,
            linkshared = True,
            visibility = ["//visibility:private"],
            deps = deps,
        )
        cc_binary(
            name = dylib_name,
            linkshared = True,
            visibility = ["//visibility:private"],
            deps = deps,
        )
        cc_binary(
            name = dll_name,
            linkshared = True,
            visibility = ["//visibility:private"],
            deps = deps,
        )
        lib_target = select({
            "@platforms//os:macos": ":" + dylib_name,
            "@platforms//os:windows": ":" + dll_name,
            "//conditions:default": ":" + so_name,
        })

    _ast_grep_language(
        name = name,
        expando_char = expando_char,
        extensions = extensions,
        lang_name = lang_name,
        library = lib_target,
        meta_var_char = meta_var_char,
        symbol = symbol,
        visibility = visibility,
        **kwargs
    )

def _rust_str(value):
    return '"' + value.replace("\\", "\\\\").replace('"', '\\"') + '"'

def _ast_grep_launcher_src_impl(ctx):
    ast_grep_rloc = _rlocation_path(ctx, ctx.executable._ast_grep)

    lang_entries = []
    seen = {}
    for dep in ctx.attr.languages:
        info = dep[AstGrepLanguageInfo]
        if info.lang_name in seen:
            fail("Duplicate ast_grep_language name: %r" % info.lang_name)
        seen[info.lang_name] = True
        lib_rloc = _rlocation_path(ctx, info.library)
        exts = ", ".join([_rust_str(e) for e in info.extensions])
        expando = "Some(%s)" % _rust_str(info.expando_char) if info.expando_char else "None"
        meta_var = "Some(%s)" % _rust_str(info.meta_var_char) if info.meta_var_char else "None"
        lang_entries.append(
            "    LangSpec { name: %s, lib_rloc: %s, symbol: %s, extensions: &[%s], expando_char: %s, meta_var_char: %s }," % (
                _rust_str(info.lang_name),
                _rust_str(lib_rloc),
                _rust_str(info.symbol),
                exts,
                expando,
                meta_var,
            ),
        )

    src = """use std::collections::HashMap;
use std::env;
use std::fs;
use std::path::{Path, PathBuf};
use std::process::{Command, ExitCode};
use std::time::{SystemTime, UNIX_EPOCH};

struct LangSpec {
    name: &'static str,
    lib_rloc: &'static str,
    symbol: &'static str,
    extensions: &'static [&'static str],
    expando_char: Option<&'static str>,
    meta_var_char: Option<&'static str>,
}

const AST_GREP_RLOC: &str = %s;

const LANGUAGES: &[LangSpec] = &[
%s
];

enum Runfiles {
    Dir(PathBuf),
    Manifest(HashMap<String, PathBuf>),
}

impl Runfiles {
    fn discover() -> Result<Self, String> {
        if let Ok(manifest) = env::var("RUNFILES_MANIFEST_FILE") {
            if !manifest.is_empty() && Path::new(&manifest).is_file() {
                let text = fs::read_to_string(&manifest)
                    .map_err(|e| format!("failed to read runfiles manifest {manifest}: {e}"))?;
                let mut map = HashMap::new();
                for line in text.lines() {
                    if let Some((k, v)) = line.split_once(' ') {
                        map.insert(k.to_string(), PathBuf::from(v));
                    }
                }
                return Ok(Self::Manifest(map));
            }
        }
        for var in ["RUNFILES_DIR", "TEST_SRCDIR"] {
            if let Ok(dir) = env::var(var) {
                if !dir.is_empty() && Path::new(&dir).is_dir() {
                    return Ok(Self::Dir(PathBuf::from(dir)));
                }
            }
        }
        if let Ok(exe) = env::current_exe() {
            let candidate = PathBuf::from(format!("{}.runfiles", exe.display()));
            if candidate.is_dir() {
                return Ok(Self::Dir(candidate));
            }
        }
        if let Some(arg0) = env::args_os().next() {
            let candidate = PathBuf::from(format!("{}.runfiles", Path::new(&arg0).display()));
            if candidate.is_dir() {
                return Ok(Self::Dir(candidate));
            }
        }
        Err("could not locate Bazel runfiles (set RUNFILES_DIR or RUNFILES_MANIFEST_FILE)".into())
    }

    fn rlocation(&self, path: &str) -> Result<PathBuf, String> {
        match self {
            Self::Dir(root) => {
                let p = root.join(path);
                if p.exists() {
                    Ok(p)
                } else {
                    Err(format!("runfile not found: {} (under {})", path, root.display()))
                }
            }
            Self::Manifest(map) => map
                .get(path)
                .cloned()
                .ok_or_else(|| format!("runfile not found in manifest: {path}")),
        }
    }
}

fn yaml_quote(s: &str) -> String {
    let escaped = s.replace('\\\\', "\\\\\\\\").replace('"', "\\\\\\"");
    format!("\\"{escaped}\\"")
}

fn find_default_config() -> Option<PathBuf> {
    let mut dir = env::current_dir().ok()?;
    loop {
        for name in ["sgconfig.yml", "sgconfig.yaml"] {
            let candidate = dir.join(name);
            if candidate.is_file() {
                return Some(candidate);
            }
        }
        if !dir.pop() {
            return None;
        }
    }
}

fn rebase_scalar_path(raw: &str, base_dir: &Path) -> String {
    let trimmed = raw.trim();
    let unquoted = trimmed
        .strip_prefix('"')
        .and_then(|s| s.strip_suffix('"'))
        .or_else(|| trimmed.strip_prefix('\\'').and_then(|s| s.strip_suffix('\\'')))
        .unwrap_or(trimmed);
    let p = Path::new(unquoted);
    if p.is_absolute() {
        yaml_quote(unquoted)
    } else {
        yaml_quote(&base_dir.join(p).to_string_lossy())
    }
}

fn build_merged_yaml(base_config: Option<&Path>, rf: &Runfiles) -> Result<String, String> {
    let mut custom_block = String::new();
    for lang in LANGUAGES {
        let lib_path = rf.rlocation(lang.lib_rloc)?;
        let lib_abs = fs::canonicalize(&lib_path).unwrap_or(lib_path);
        custom_block.push_str(&format!("  {}:\\n", lang.name));
        custom_block.push_str(&format!(
            "    libraryPath: {}\\n",
            yaml_quote(&lib_abs.to_string_lossy())
        ));
        custom_block.push_str(&format!("    languageSymbol: {}\\n", yaml_quote(lang.symbol)));
        let exts: Vec<String> = lang.extensions.iter().map(|e| yaml_quote(e)).collect();
        custom_block.push_str(&format!("    extensions: [{}]\\n", exts.join(", ")));
        if let Some(ch) = lang.expando_char {
            custom_block.push_str(&format!("    expandoChar: {}\\n", yaml_quote(ch)));
        }
        if let Some(ch) = lang.meta_var_char {
            custom_block.push_str(&format!("    metaVarChar: {}\\n", yaml_quote(ch)));
        }
    }

    let Some(cfg_path) = base_config else {
        return Ok(format!("customLanguages:\\n{custom_block}"));
    };

    let base_dir = cfg_path
        .parent()
        .map(Path::to_path_buf)
        .unwrap_or_else(|| PathBuf::from("."));
    let base_dir = fs::canonicalize(&base_dir).unwrap_or(base_dir);
    let raw = fs::read_to_string(cfg_path)
        .map_err(|e| format!("failed to read {}: {e}", cfg_path.display()))?;

    let mut out = String::new();
    let mut section = "";
    let mut injected_custom = false;

    for line in raw.lines() {
        let trimmed = line.trim();
        let is_top_level = !line.starts_with(' ') && !line.starts_with('\\t') && !trimmed.is_empty() && !trimmed.starts_with('#');
        if is_top_level {
            if section == "customLanguages" && !injected_custom {
                out.push_str(&custom_block);
                injected_custom = true;
            }
            section = trimmed.split(':').next().unwrap_or("");
            out.push_str(line);
            out.push('\\n');
            continue;
        }

        if (section == "ruleDirs" || section == "utilDirs") && trimmed.starts_with("- ") {
            let indent = &line[..line.len() - line.trim_start().len()];
            let val = trimmed.trim_start_matches("- ").trim();
            out.push_str(&format!("{indent}- {}\\n", rebase_scalar_path(val, &base_dir)));
            continue;
        }

        if section == "testConfigs" {
            if let Some(idx) = line.find("testDir:") {
                let (prefix, rest) = line.split_at(idx + "testDir:".len());
                out.push_str(&format!("{prefix} {}\\n", rebase_scalar_path(rest, &base_dir)));
                continue;
            }
            if let Some(idx) = line.find("snapshotDir:") {
                let (prefix, rest) = line.split_at(idx + "snapshotDir:".len());
                out.push_str(&format!("{prefix} {}\\n", rebase_scalar_path(rest, &base_dir)));
                continue;
            }
        }

        if section == "customLanguages" {
            if let Some(idx) = line.find("libraryPath:") {
                let (prefix, rest) = line.split_at(idx + "libraryPath:".len());
                if !rest.trim().is_empty() {
                    out.push_str(&format!("{prefix} {}\\n", rebase_scalar_path(rest, &base_dir)));
                    continue;
                }
            }
        }

        out.push_str(line);
        out.push('\\n');
    }

    if !injected_custom {
        if section == "customLanguages" {
            out.push_str(&custom_block);
        } else {
            out.push_str("customLanguages:\\n");
            out.push_str(&custom_block);
        }
    }

    Ok(out)
}

fn is_passthrough(args: &[String]) -> bool {
    if args.is_empty() {
        return true;
    }
    if matches!(args[0].as_str(), "help" | "completions" | "-h" | "--help" | "-V" | "--version") {
        return true;
    }
    args.iter().any(|a| matches!(a.as_str(), "-h" | "--help" | "-V" | "--version"))
}

fn main() -> ExitCode {
    let rf = match Runfiles::discover() {
        Ok(r) => r,
        Err(e) => {
            eprintln!("ast-grep launcher error: {e}");
            return ExitCode::FAILURE;
        }
    };
    let ast_grep_bin = match rf.rlocation(AST_GREP_RLOC) {
        Ok(p) => p,
        Err(e) => {
            eprintln!("ast-grep launcher error: {e}");
            return ExitCode::FAILURE;
        }
    };

    let raw_args: Vec<String> = env::args().skip(1).collect();
    if LANGUAGES.is_empty() || is_passthrough(&raw_args) {
        let status = Command::new(&ast_grep_bin).args(&raw_args).status();
        return match status {
            Ok(s) => ExitCode::from(s.code().unwrap_or(1) as u8),
            Err(e) => {
                eprintln!("failed to execute {}: {e}", ast_grep_bin.display());
                ExitCode::FAILURE
            }
        };
    }

    let mut explicit_config: Option<PathBuf> = None;
    let mut has_custom_lang_flag = false;
    let mut forwarded: Vec<String> = Vec::with_capacity(raw_args.len());
    let mut i = 0;
    while i < raw_args.len() {
        let arg = &raw_args[i];
        if arg == "-c" || arg == "--config" {
            if i + 1 < raw_args.len() {
                explicit_config = Some(PathBuf::from(&raw_args[i + 1]));
                i += 2;
                continue;
            }
        } else if let Some(val) = arg.strip_prefix("--config=") {
            explicit_config = Some(PathBuf::from(val));
            i += 1;
            continue;
        } else if arg == "--custom-languages" || arg.starts_with("--custom-languages=") {
            has_custom_lang_flag = true;
        }
        forwarded.push(arg.clone());
        i += 1;
    }

    let base_config = explicit_config.or_else(find_default_config);
    let yaml = match build_merged_yaml(base_config.as_deref(), &rf) {
        Ok(y) => y,
        Err(e) => {
            eprintln!("ast-grep launcher error: {e}");
            return ExitCode::FAILURE;
        }
    };

    let nanos = SystemTime::now()
        .duration_since(UNIX_EPOCH)
        .map(|d| d.as_nanos())
        .unwrap_or(0);
    let temp_cfg = env::temp_dir().join(format!(
        "ast-grep-runfiles-{}-{}.yml",
        std::process::id(),
        nanos
    ));
    if let Err(e) = fs::write(&temp_cfg, &yaml) {
        eprintln!("ast-grep launcher error: failed to write {}: {e}", temp_cfg.display());
        return ExitCode::FAILURE;
    }

    let has_subcommand = forwarded
        .first()
        .map(|s| {
            matches!(
                s.as_str(),
                "run" | "scan" | "test" | "new" | "lsp" | "outline" | "docs"
            )
        })
        .unwrap_or(false);

    let mut cmd = Command::new(&ast_grep_bin);
    if has_subcommand {
        cmd.arg(&forwarded[0]);
        if !has_custom_lang_flag {
            cmd.arg("--custom-languages=allow");
        }
        cmd.arg("-c").arg(&temp_cfg).args(&forwarded[1..]);
    } else {
        if !has_custom_lang_flag {
            cmd.arg("--custom-languages=allow");
        }
        cmd.arg("-c").arg(&temp_cfg).args(&forwarded);
    }

    let status = cmd.status();
    let _ = fs::remove_file(&temp_cfg);

    match status {
        Ok(s) => ExitCode::from(s.code().unwrap_or(1) as u8),
        Err(e) => {
            eprintln!("failed to execute {}: {e}", ast_grep_bin.display());
            ExitCode::FAILURE
        }
    }
}
""" % (_rust_str(ast_grep_rloc), "\n".join(lang_entries))

    out = ctx.actions.declare_file(ctx.label.name + ".rs")
    ctx.actions.write(output = out, content = src)
    return [DefaultInfo(files = depset([out]))]

_ast_grep_launcher_src = rule(
    implementation = _ast_grep_launcher_src_impl,
    attrs = {
        "languages": attr.label_list(providers = [AstGrepLanguageInfo]),
        "_ast_grep": attr.label(
            default = Label("//:ast-grep"),
            executable = True,
            cfg = "target",
        ),
    },
)

def ast_grep_binary(
        name,
        languages = [],
        **kwargs):
    """Builds an ast-grep launcher with custom tree-sitter languages bundled in runfiles.

    No upstream patches or relinking of ast-grep are required: `@ast-grep//:ast-grep`
    and each language's compiled shared library travel in Bazel runfiles and are
    wired automatically into `sgconfig.yml` at invocation time.
    """
    src_target = "_" + name + "_launcher_src"
    _ast_grep_launcher_src(
        name = src_target,
        languages = languages,
        visibility = ["//visibility:private"],
    )
    rust_binary(
        name = name,
        srcs = [":" + src_target],
        data = [Label("//:ast-grep")] + list(languages),
        edition = "2024",
        **kwargs
    )
