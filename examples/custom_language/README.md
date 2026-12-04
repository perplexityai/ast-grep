# Custom Tree-sitter Language Example

This standalone Bazel module shows how to bundle a custom Tree-sitter grammar
(`minilang`, parsing `identifier = identifier`) with `ast-grep` using Bazel
runfiles — with no upstream patches and no `bazel-bin/` or `.cache/` paths in
`sgconfig.yml`.

## How it works

1. `cc_library(name = "minilang_parser")` compiles `grammar/parser.c`.
2. `ast_grep_language(name = "minilang", deps = [":minilang_parser"], ...)`
   links a platform-appropriate shared library (`.so` / `.dylib` / `.dll`) and
   exposes its metadata (`extensions`, `symbol`, `expando_char`).
3. `ast_grep_binary(name = "ast-grep", languages = [":minilang"])` wraps
   `@ast-grep//:ast-grep` with a lightweight native launcher that carries the
   grammar shared library in Bazel runfiles and merges `customLanguages` into
   any project `sgconfig.yml` at runtime.

## Running the example

Once `ast-grep` is published to BCR (or against a local staged registry):

```sh
# Stage the local BCR overlay from the repo root:
registry=$(mktemp -d)
python3 tools/stage_bcr_entry.py \
  --source-registry bcr \
  --target-registry "$registry" \
  --module ast-grep \
  --version 0.51.3

cd examples/custom_language

# Run the end-to-end test (pattern search, rewrite, and project sgconfig.yml scan):
bazel test \
  --registry="file://$registry" \
  --registry=https://bcr.bazel.build \
  //:example_test

# Or invoke the bundled binary directly:
bazel run \
  --registry="file://$registry" \
  --registry=https://bcr.bazel.build \
  //:ast-grep -- run -p '$KEY = $VAL' -l minilang "$PWD/sample.mini"

bazel run \
  --registry="file://$registry" \
  --registry=https://bcr.bazel.build \
  //:ast-grep -- scan -c "$PWD/sgconfig.yml" "$PWD/sample.mini"
```
