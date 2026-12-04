"""Bazel rules for extending ast-grep with statically linked tree-sitter languages."""

load("@rules_cc//cc/common:cc_common.bzl", "cc_common")
load("@rules_cc//cc/common:cc_info.bzl", "CcInfo")
load("@rules_rs//rs:rust_binary.bzl", "rust_binary")

AstGrepLanguageInfo = provider(
    doc = "Metadata for a tree-sitter grammar statically linked into an ast-grep binary.",
    fields = {
        "expando_char": "Optional single-character string used as the expando character.",
        "extensions": "List of file extensions (without leading dot) associated with this language.",
        "lang_name": "Language name recognized by ast-grep CLI and YAML rules (e.g. 'typespec').",
        "meta_var_char": "Optional single-character string used as the metavariable prefix (defaults to '$').",
        "symbol": "C ABI symbol exported by the tree-sitter parser (e.g. 'tree_sitter_typespec').",
    },
)

def _validate_identifier(value, attr_name):
    if not value:
        fail("{} must be non-empty".format(attr_name))
    for i, ch in enumerate(value.elems()):
        is_alpha = ("a" <= ch and ch <= "z") or ("A" <= ch and ch <= "Z") or ch == "_"
        is_digit = "0" <= ch and ch <= "9"
        if i == 0 and not is_alpha:
            fail("{} must be a valid C identifier, got {!r}".format(attr_name, value))
        if not (is_alpha or is_digit):
            fail("{} must be a valid C identifier, got {!r}".format(attr_name, value))

def _validate_optional_char(value, attr_name):
    if value and len(value) != 1:
        fail("{} must be a single character, got {!r}".format(attr_name, value))

def _rust_escape_str(value):
    return value.replace("\\", "\\\\").replace("\"", "\\\"")

def _rust_opt_char(value):
    if not value:
        return "None"
    escaped = value.replace("\\", "\\\\").replace("'", "\\'")
    return "Some('{}')".format(escaped)

def _ast_grep_language_impl(ctx):
    lang_name = ctx.attr.lang_name or ctx.label.name
    symbol = ctx.attr.symbol or ("tree_sitter_" + lang_name.replace("-", "_"))
    _validate_identifier(symbol, "symbol")
    _validate_optional_char(ctx.attr.meta_var_char, "meta_var_char")
    _validate_optional_char(ctx.attr.expando_char, "expando_char")

    extensions = [ext.lstrip(".") for ext in ctx.attr.extensions]
    if not extensions:
        fail("ast_grep_language requires at least one file extension in `extensions`")

    cc_infos = [dep[CcInfo] for dep in ctx.attr.deps if CcInfo in dep]
    if not cc_infos:
        fail("ast_grep_language `deps` must provide at least one CcInfo target (e.g. a cc_library compiling src/parser.c)")

    return [
        AstGrepLanguageInfo(
            lang_name = lang_name,
            symbol = symbol,
            extensions = extensions,
            meta_var_char = ctx.attr.meta_var_char,
            expando_char = ctx.attr.expando_char,
        ),
        cc_common.merge_cc_infos(direct_cc_infos = cc_infos),
    ]

ast_grep_language = rule(
    implementation = _ast_grep_language_impl,
    doc = """Declares a custom tree-sitter language to statically link into an `ast_grep_binary`.

Example:
    ast_grep_language(
        name = "typespec",
        extensions = ["tsp"],
        deps = ["//oss/treesitter-typespec:parser"],
    )
""",
    attrs = {
        "deps": attr.label_list(
            mandatory = True,
            providers = [CcInfo],
            doc = "C/C++ library targets compiling the tree-sitter grammar (e.g. parser.c and optional scanner.c/cc).",
        ),
        "expando_char": attr.string(
            default = "",
            doc = "Optional single expando character for metavariables (defaults to meta_var_char).",
        ),
        "extensions": attr.string_list(
            mandatory = True,
            doc = "File extensions (with or without leading dot) handled by this language.",
        ),
        "lang_name": attr.string(
            default = "",
            doc = "Language name recognized by ast-grep CLI (`-l`) and YAML rules (defaults to target name).",
        ),
        "meta_var_char": attr.string(
            default = "",
            doc = "Optional single metavariable prefix character (defaults to '$').",
        ),
        "symbol": attr.string(
            default = "",
            doc = "Exported C symbol returning `const TSLanguage *` (defaults to `tree_sitter_<lang_name>`).",
        ),
    },
)

def _ast_grep_main_rs_impl(ctx):
    out = ctx.actions.declare_file(ctx.label.name + ".rs")
    seen_names = {}
    seen_symbols = {}
    externs = []
    registrations = []

    for lang_target in ctx.attr.languages:
        info = lang_target[AstGrepLanguageInfo]
        if info.lang_name in seen_names:
            fail("Duplicate ast-grep language name: {!r}".format(info.lang_name))
        seen_names[info.lang_name] = True
        if info.symbol not in seen_symbols:
            seen_symbols[info.symbol] = True
            externs.append("    fn {}() -> *const ::std::ffi::c_void;".format(info.symbol))

        exts = ", ".join(["\"{}\".to_string()".format(_rust_escape_str(e)) for e in info.extensions])
        registrations.append(
            "\n".join([
                "        ::ast_grep_dynamic::StaticRegistration {",
                "            lang_name: \"{}\".to_string(),".format(_rust_escape_str(info.lang_name)),
                "            language_fn: {},".format(info.symbol),
                "            meta_var_char: {},".format(_rust_opt_char(info.meta_var_char)),
                "            expando_char: {},".format(_rust_opt_char(info.expando_char)),
                "            extensions: vec![{}],".format(exts),
                "        },",
            ]),
        )

    lines = [
        "use std::process::ExitCode;",
        "",
    ]
    if externs:
        lines.append("unsafe extern \"C\" {")
        lines.extend(externs)
        lines.append("}")
        lines.append("")
    lines.extend([
        "fn main() -> ExitCode {",
    ])
    if registrations:
        lines.extend([
            "    if let Err(err) = ::ast_grep_dynamic::DynamicLang::register_static(vec![",
            "\n".join(registrations),
            "    ]) {",
            "        eprintln!(\"Error: {err:?}\");",
            "        return ExitCode::FAILURE;",
            "    }",
        ])
    lines.extend([
        "    match ::ast_grep::execute_main() {",
        "        Ok(code) => code,",
        "        Err(err) => {",
        "            eprintln!(\"Error: {err:?}\");",
        "            ExitCode::FAILURE",
        "        }",
        "    }",
        "}",
        "",
    ])

    ctx.actions.write(out, "\n".join(lines))
    return [DefaultInfo(files = depset([out]))]

_ast_grep_main_rs = rule(
    implementation = _ast_grep_main_rs_impl,
    attrs = {
        "languages": attr.label_list(
            providers = [AstGrepLanguageInfo],
        ),
    },
)

def ast_grep_binary(name, languages = [], **kwargs):
    """Builds an ast-grep CLI binary with optional statically linked custom languages.

    Reuses the precompiled `@ast-grep//:ast_grep_cli_lib` and `@ast-grep//:ast_grep_dynamic`
    libraries without recompiling ast-grep's core crates.
    """
    main_rs = name + "_main_rs"
    _ast_grep_main_rs(
        name = main_rs,
        languages = languages,
        visibility = ["//visibility:private"],
    )
    rust_binary(
        name = name,
        srcs = [":" + main_rs],
        crate_name = name.replace("-", "_"),
        edition = "2024",
        rustc_env = {
            "CARGO_PKG_NAME": "ast-grep",
        },
        deps = [
            Label("//:ast_grep_lib"),
            Label("//:ast_grep_dynamic"),
        ] + list(languages),
        **kwargs
    )
