#!/usr/bin/env bash
set -euo pipefail

AST_GREP="$1"
SGCONFIG="$2"
SAMPLE="$3"

# 1. Ad-hoc pattern search using the runfiles-bundled custom language.
match_out="$("$AST_GREP" run -p '$KEY = $VAL' -l minilang "$SAMPLE")"
echo "run match: $match_out"
grep -q 'deprecated_key = hello_world' <<< "$match_out"

# 2. Structural rewrite using metavariables.
rewrite_out="$("$AST_GREP" run -p 'deprecated_key = $VAL' -r 'modern_key = $VAL' -l minilang "$SAMPLE")"
echo "rewrite: $rewrite_out"
grep -q 'modern_key = hello_world' <<< "$rewrite_out"

# 3. Project scan using sgconfig.yml (ruleDirs: [rules]) merged automatically
#    with the runfiles-bundled minilang grammar.
#    Copy into a temp dir so ast-grep walks real files rather than Bazel runfiles symlinks.
work="$(mktemp -d)"
trap 'rm -rf "$work"' EXIT
mkdir -p "$work/rules"
cp -L "$SGCONFIG" "$work/sgconfig.yml"
cp -L "$(dirname "$SGCONFIG")/rules/no-deprecated-key.yml" "$work/rules/no-deprecated-key.yml"
cp -L "$SAMPLE" "$work/sample.mini"

scan_out="$(cd "$work" && "$OLDPWD/$AST_GREP" scan || true)"
echo "project scan: $scan_out"
grep -q 'no-deprecated-key' <<< "$scan_out"
grep -q 'deprecated_key = hello_world' <<< "$scan_out"
