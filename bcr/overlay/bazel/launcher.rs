use std::collections::HashMap;
use std::env;
use std::fs;
use std::path::{Path, PathBuf};
use std::process::{Command, ExitCode};
use std::time::{SystemTime, UNIX_EPOCH};

const MANIFEST_RLOC: &str = env!("AST_GREP_MANIFEST_RLOC");

#[derive(Debug, PartialEq, Eq)]
struct LangSpec {
    name: String,
    lib_rloc: String,
    symbol: String,
    extensions: Vec<String>,
    expando_char: Option<String>,
    meta_var_char: Option<String>,
}

#[derive(Debug, PartialEq, Eq)]
struct Manifest {
    ast_grep_rloc: String,
    languages: Vec<LangSpec>,
}

fn parse_manifest(text: &str) -> Result<Manifest, String> {
    let mut ast_grep_rloc = None;
    let mut languages = Vec::new();

    for (idx, line) in text.lines().enumerate() {
        let line = line.trim_end_matches('\r');
        if line.is_empty() || line.starts_with('#') {
            continue;
        }
        if let Some(val) = line.strip_prefix("ast_grep=") {
            ast_grep_rloc = Some(val.to_string());
        } else if let Some(rest) = line.strip_prefix("lang=") {
            let parts: Vec<&str> = rest.split('\t').collect();
            if parts.len() != 6 {
                return Err(format!(
                    "invalid lang entry on manifest line {}: expected 6 tab-separated fields, got {}",
                    idx + 1,
                    parts.len()
                ));
            }
            let extensions = if parts[3].is_empty() {
                Vec::new()
            } else {
                parts[3].split(',').map(str::to_string).collect()
            };
            languages.push(LangSpec {
                name: parts[0].to_string(),
                lib_rloc: parts[1].to_string(),
                symbol: parts[2].to_string(),
                extensions,
                expando_char: (!parts[4].is_empty()).then(|| parts[4].to_string()),
                meta_var_char: (!parts[5].is_empty()).then(|| parts[5].to_string()),
            });
        } else {
            return Err(format!("unknown manifest directive on line {}: {line}", idx + 1));
        }
    }

    let ast_grep_rloc = ast_grep_rloc.ok_or_else(|| "manifest missing ast_grep= entry".to_string())?;
    Ok(Manifest {
        ast_grep_rloc,
        languages,
    })
}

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
                    Err(format!(
                        "runfile not found: {} (under {})",
                        path,
                        root.display()
                    ))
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
    let escaped = s.replace('\\', "\\\\").replace('"', "\\\"");
    format!("\"{escaped}\"")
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
        .or_else(|| trimmed.strip_prefix('\'').and_then(|s| s.strip_suffix('\'')))
        .unwrap_or(trimmed);
    let p = Path::new(unquoted);
    if p.is_absolute() {
        yaml_quote(unquoted)
    } else {
        yaml_quote(&base_dir.join(p).to_string_lossy())
    }
}

fn render_custom_languages(languages: &[LangSpec], rf: &Runfiles) -> Result<String, String> {
    let mut block = String::new();
    for lang in languages {
        let lib_path = rf.rlocation(&lang.lib_rloc)?;
        let lib_abs = fs::canonicalize(&lib_path).unwrap_or(lib_path);
        block.push_str(&format!("  {}:\n", lang.name));
        block.push_str(&format!(
            "    libraryPath: {}\n",
            yaml_quote(&lib_abs.to_string_lossy())
        ));
        block.push_str(&format!("    languageSymbol: {}\n", yaml_quote(&lang.symbol)));
        let exts: Vec<String> = lang.extensions.iter().map(|e| yaml_quote(e)).collect();
        block.push_str(&format!("    extensions: [{}]\n", exts.join(", ")));
        if let Some(ch) = &lang.expando_char {
            block.push_str(&format!("    expandoChar: {}\n", yaml_quote(ch)));
        }
        if let Some(ch) = &lang.meta_var_char {
            block.push_str(&format!("    metaVarChar: {}\n", yaml_quote(ch)));
        }
    }
    Ok(block)
}

fn merge_yaml(base_yaml: Option<(&str, &Path)>, custom_block: &str) -> String {
    let Some((raw, base_dir)) = base_yaml else {
        return format!("customLanguages:\n{custom_block}");
    };

    let mut out = String::new();
    let mut section = "";
    let mut injected_custom = false;

    for line in raw.lines() {
        let trimmed = line.trim();
        let is_top_level = !line.starts_with(' ')
            && !line.starts_with('\t')
            && !trimmed.is_empty()
            && !trimmed.starts_with('#');
        if is_top_level {
            if section == "customLanguages" && !injected_custom {
                out.push_str(custom_block);
                injected_custom = true;
            }
            section = trimmed.split(':').next().unwrap_or("");
            out.push_str(line);
            out.push('\n');
            continue;
        }

        if (section == "ruleDirs" || section == "utilDirs") && trimmed.starts_with("- ") {
            let indent = &line[..line.len() - line.trim_start().len()];
            let val = trimmed.trim_start_matches("- ").trim();
            out.push_str(&format!("{indent}- {}\n", rebase_scalar_path(val, base_dir)));
            continue;
        }

        if section == "testConfigs" {
            if let Some(idx) = line.find("testDir:") {
                let (prefix, rest) = line.split_at(idx + "testDir:".len());
                out.push_str(&format!("{prefix} {}\n", rebase_scalar_path(rest, base_dir)));
                continue;
            }
            if let Some(idx) = line.find("snapshotDir:") {
                let (prefix, rest) = line.split_at(idx + "snapshotDir:".len());
                out.push_str(&format!("{prefix} {}\n", rebase_scalar_path(rest, base_dir)));
                continue;
            }
        }

        if section == "customLanguages" {
            if let Some(idx) = line.find("libraryPath:") {
                let (prefix, rest) = line.split_at(idx + "libraryPath:".len());
                if !rest.trim().is_empty() {
                    out.push_str(&format!("{prefix} {}\n", rebase_scalar_path(rest, base_dir)));
                    continue;
                }
            }
        }

        out.push_str(line);
        out.push('\n');
    }

    if !injected_custom {
        if section == "customLanguages" {
            out.push_str(custom_block);
        } else {
            out.push_str("customLanguages:\n");
            out.push_str(custom_block);
        }
    }

    out
}

fn is_passthrough(args: &[String]) -> bool {
    if args.is_empty() {
        return true;
    }
    if matches!(
        args[0].as_str(),
        "help" | "completions" | "-h" | "--help" | "-V" | "--version"
    ) {
        return true;
    }
    args.iter()
        .any(|a| matches!(a.as_str(), "-h" | "--help" | "-V" | "--version"))
}

fn main() -> ExitCode {
    let rf = match Runfiles::discover() {
        Ok(r) => r,
        Err(e) => {
            eprintln!("ast-grep launcher error: {e}");
            return ExitCode::FAILURE;
        }
    };
    let manifest_path = match rf.rlocation(MANIFEST_RLOC) {
        Ok(p) => p,
        Err(e) => {
            eprintln!("ast-grep launcher error: {e}");
            return ExitCode::FAILURE;
        }
    };
    let manifest_text = match fs::read_to_string(&manifest_path) {
        Ok(t) => t,
        Err(e) => {
            eprintln!(
                "ast-grep launcher error: failed to read {}: {e}",
                manifest_path.display()
            );
            return ExitCode::FAILURE;
        }
    };
    let manifest = match parse_manifest(&manifest_text) {
        Ok(m) => m,
        Err(e) => {
            eprintln!("ast-grep launcher error: {e}");
            return ExitCode::FAILURE;
        }
    };
    let ast_grep_bin = match rf.rlocation(&manifest.ast_grep_rloc) {
        Ok(p) => p,
        Err(e) => {
            eprintln!("ast-grep launcher error: {e}");
            return ExitCode::FAILURE;
        }
    };

    let raw_args: Vec<String> = env::args().skip(1).collect();
    if manifest.languages.is_empty() || is_passthrough(&raw_args) {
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

    let custom_block = match render_custom_languages(&manifest.languages, &rf) {
        Ok(b) => b,
        Err(e) => {
            eprintln!("ast-grep launcher error: {e}");
            return ExitCode::FAILURE;
        }
    };

    let base_config = explicit_config.or_else(find_default_config);
    let yaml = match base_config {
        Some(ref cfg_path) => {
            let base_dir = cfg_path
                .parent()
                .map(Path::to_path_buf)
                .unwrap_or_else(|| PathBuf::from("."));
            let base_dir = fs::canonicalize(&base_dir).unwrap_or(base_dir);
            let raw = match fs::read_to_string(cfg_path) {
                Ok(r) => r,
                Err(e) => {
                    eprintln!("ast-grep launcher error: failed to read {}: {e}", cfg_path.display());
                    return ExitCode::FAILURE;
                }
            };
            merge_yaml(Some((&raw, &base_dir)), &custom_block)
        }
        None => merge_yaml(None, &custom_block),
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
        eprintln!(
            "ast-grep launcher error: failed to write {}: {e}",
            temp_cfg.display()
        );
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

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn test_parse_manifest() {
        let input = "\
ast_grep=ast-grep+/ast-grep
lang=typespec\t_main/oss/libtypespec.so\ttree_sitter_typespec\ttsp,typespec\t_\t
";
        let m = parse_manifest(input).unwrap();
        assert_eq!(m.ast_grep_rloc, "ast-grep+/ast-grep");
        assert_eq!(m.languages.len(), 1);
        assert_eq!(m.languages[0].name, "typespec");
        assert_eq!(m.languages[0].extensions, vec!["tsp", "typespec"]);
        assert_eq!(m.languages[0].expando_char.as_deref(), Some("_"));
        assert_eq!(m.languages[0].meta_var_char, None);
    }

    #[test]
    fn test_merge_yaml_rebases_rule_dirs() {
        let base = "ruleDirs:\n  - rules\nlanguageGlobs:\n  tsx:\n    - '**/*.ts'\n";
        let custom = "  typespec:\n    libraryPath: \"/rf/libtypespec.so\"\n";
        let merged = merge_yaml(Some((base, Path::new("/repo"))), custom);
        assert!(merged.contains("  - \"/repo/rules\""));
        assert!(merged.contains("customLanguages:\n  typespec:"));
    }
}
