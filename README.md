# ast-grep Bazel overlay (`ast-grep`)

Bazel Central Registry (BCR) overlay for [ast-grep/ast-grep](https://github.com/ast-grep/ast-grep),
following the [RocksDB overlay](https://github.com/perplexityai/rocksdb) layout
and using BuildBuddy RBE as the main CI workhorse (matching
[gazelle_rs](https://github.com/perplexityai/gazelle_rs)). Upstream sources are
pinned to **0.51.3**.

## Development build

The development harness registers hermetic `@llvm` C/C++ toolchains and
`@rules_rs` Rust toolchains (Rust 1.95.0, edition 2024). Bazel 9.2.0 is pinned
in `.bazelversion`.

```sh
bazel build //:ast-grep //:sg
bazel test @ast_grep//:all
```

Cross-compiled optimized distribution targets:

```sh
bazel build //:ast-grep-x86_64-unknown-linux-gnu
bazel build //:ast-grep-aarch64-unknown-linux-gnu
bazel build //:ast-grep-aarch64-apple-darwin
bazel build //:ast-grep-x86_64-pc-windows-gnullvm
```

## BCR overlay

The consumer API is:

```starlark
bazel_dep(name = "ast-grep", version = "0.51.3")
```

Depend on `@ast-grep//:ast-grep` (CLI binary), `@ast-grep//:sg` (alias binary),
or any of the underlying Rust library crates (`@ast-grep//:ast_grep_core`,
`ast_grep_config`, `ast_grep_dynamic`, `ast_grep_language`, `ast_grep_lsp`,
`ast_grep_outline`, `ast_grep_lib`).

`bcr/overlay` and `bcr/MODULE.bazel` are the single maintained source of truth.
The publisher stamps a versioned BCR entry with SRI checksums and presubmit
configuration. Hermetic `@llvm` and `@rules_rs` (`@default_rust_toolchains`)
toolchains are declared with `dev_dependency = True` so standalone development
and BCR presubmit build hermetically while downstream consumers bring their own
toolchains without registration conflicts.

## Custom tree-sitter languages

To bundle custom tree-sitter grammars with `ast-grep` via Bazel runfiles (with
no upstream patches, no relinking of `ast-grep`, and no fragile `bazel-bin/` or
`.cache/` `libraryPath` entries in `sgconfig.yml`), load `ast_grep_language`
and `ast_grep_binary` from `@ast-grep//bazel:defs.bzl`:

```starlark
load("@ast-grep//bazel:defs.bzl", "ast_grep_binary", "ast_grep_language")

ast_grep_language(
    name = "typespec",
    expando_char = "_",
    extensions = ["tsp"],
    symbol = "tree_sitter_typespec",
    deps = ["//oss/treesitter-typespec:parser"],
)

ast_grep_binary(
    name = "ast-grep",
    languages = [":typespec"],
)
```

`ast_grep_language` accepts either `deps` (builds a platform-appropriate
`.so`/`.dylib`/`.dll` automatically) or an existing `library` target.
`ast_grep_binary` wraps `@ast-grep//:ast-grep` with a small native launcher
that carries the shared libraries in Bazel runfiles and merges `customLanguages`
with any project `sgconfig.yml` automatically.

See [examples/custom_language](examples/custom_language/README.md) for a
complete runnable demo covering pattern search, rewrites, and `sgconfig.yml`
project scans.

To validate the overlay through a local staged registry:

```sh
python3 tests/validate_bcr.py
registry=$(mktemp -d)
python3 tools/stage_bcr_entry.py --source-registry bcr \
  --target-registry "$registry" --module ast-grep --version 0.51.3
cd tests/bcr
bazel test --registry="file://$registry" \
  --registry=https://bcr.bazel.build //:smoke_test @ast-grep//:all
```

## CI and releases

CI runs on BuildBuddy RBE (`grpcs://remote.buildbuddy.io`) with:
- `vars.BB_RO_KEY` on pull requests (`--noremote_upload_local_results`)
- `secrets.BB_RW_KEY` in the `ci` environment on `main` pushes (`--remote_upload_local_results`)
- `secrets.GH_RELEASE_TOKEN` for `release-please.yml`
- `secrets.BCR_PUBLISH_TOKEN` for `publish-bcr.yml`

See [CI details](.github/ci/README.md).

## License

Overlay scaffolding is Apache-2.0. Upstream ast-grep keeps its MIT license.
