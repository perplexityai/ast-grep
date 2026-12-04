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

def _ast_grep_manifest_impl(ctx):
    lines = ["ast_grep=" + _rlocation_path(ctx, ctx.executable._ast_grep)]
    seen = {}
    for dep in ctx.attr.languages:
        info = dep[AstGrepLanguageInfo]
        if info.lang_name in seen:
            fail("Duplicate ast_grep_language name: %r" % info.lang_name)
        seen[info.lang_name] = True
        lines.append(
            "lang=" + "\t".join([
                info.lang_name,
                _rlocation_path(ctx, info.library),
                info.symbol,
                ",".join(info.extensions),
                info.expando_char,
                info.meta_var_char,
            ]),
        )

    out = ctx.actions.declare_file(ctx.label.name + ".manifest")
    ctx.actions.write(output = out, content = "\n".join(lines) + "\n")
    return [DefaultInfo(files = depset([out]), runfiles = ctx.runfiles(files = [out]))]

_ast_grep_manifest = rule(
    implementation = _ast_grep_manifest_impl,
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
    manifest_target = "_" + name + "_manifest"
    _ast_grep_manifest(
        name = manifest_target,
        languages = languages,
        visibility = ["//visibility:private"],
    )
    rust_binary(
        name = name,
        srcs = [Label("//bazel:launcher.rs")],
        data = [
            Label("//:ast-grep"),
            ":" + manifest_target,
        ] + list(languages),
        edition = "2024",
        rustc_env = {
            "AST_GREP_MANIFEST_RLOC": "$(rlocationpath :" + manifest_target + ")",
        },
        deps = [Label("@rules_rust//rust/runfiles")],
        **kwargs
    )
