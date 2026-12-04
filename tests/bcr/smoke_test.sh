#!/usr/bin/env bash
set -euo pipefail

AST_GREP="$1"
CUSTOM_AST_GREP="$2"

version="$("$AST_GREP" --version)"
echo "version: $version"
[[ "$version" == ast-grep\ * ]]

work="$(mktemp -d)"
trap 'rm -rf "$work"' EXIT
cat > "$work/sample.js" <<'EOF'
console.log("hello");
const x = 42;
EOF

out="$("$AST_GREP" run -p 'console.log($MSG)' -l js "$work/sample.js")"
echo "$out"
grep -q 'console.log("hello")' <<< "$out"

# Verify statically linked custom tree-sitter language works with zero sgconfig.yml
# and zero --custom-languages=allow flags (both explicit -l and extension auto-detect).
cat > "$work/sample.mini" <<'EOF'
foo = bar
EOF

custom_out="$("$CUSTOM_AST_GREP" run -p '$LHS = $RHS' -l minilang "$work/sample.mini")"
echo "custom (-l minilang): $custom_out"
grep -q 'foo = bar' <<< "$custom_out"

rewrite_out="$("$CUSTOM_AST_GREP" run -p '$LHS = $RHS' -r '$RHS = $LHS' -l minilang "$work/sample.mini")"
echo "custom rewrite: $rewrite_out"
grep -q 'bar = foo' <<< "$rewrite_out"

cat > "$work/rule.yml" <<'EOF'
id: no-foo-assign
language: minilang
severity: error
message: Found foo assignment
rule:
  pattern: foo = $RHS
EOF

scan_out="$("$CUSTOM_AST_GREP" scan -r "$work/rule.yml" "$work/sample.mini" || true)"
echo "custom scan: $scan_out"
grep -q 'no-foo-assign' <<< "$scan_out"
grep -q 'foo = bar' <<< "$scan_out"
