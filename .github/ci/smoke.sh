#!/usr/bin/env bash
set -euo pipefail
: "${USE_BAZEL_VERSION:?}"
case "$(uname -s)-$(uname -m)" in
  Linux-x86_64) platform=linux-amd64 ;;
  Darwin-arm64) platform=darwin-arm64 ;;
  *) echo 'Unsupported smoke platform' >&2; exit 1 ;;
esac
work=$(mktemp -d)
trap 'rm -rf "$work"' EXIT
artifact=".ci-artifacts/smoke/$USE_BAZEL_VERSION/$platform"
cp -R "$PWD/.ci-artifacts" "$work/"
directory="$work/$artifact"
python3 .github/ci/artifacts.py verify "$directory" "$platform"
version="$("$directory/ast-grep" --version)"
echo "version: $version"
[[ "$version" == ast-grep\ * ]]
mkdir -p "$work/fixture"
cat > "$work/fixture/sample.ts" <<'EOF'
console.log("hello");
const answer: number = 42;
EOF
out="$("$directory/ast-grep" run -p 'console.log($MSG)' -l ts "$work/fixture/sample.ts")"
echo "$out"
grep -q 'console.log("hello")' <<< "$out"
