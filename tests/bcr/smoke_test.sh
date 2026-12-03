#!/usr/bin/env bash
set -euo pipefail

AST_GREP="$1"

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
