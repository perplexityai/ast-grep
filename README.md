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
configuration. The published module uses the consumer's registered Rust and
C/C++ toolchains; `@llvm` and `@default_rust_toolchains` are registered only in
the development harness.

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
