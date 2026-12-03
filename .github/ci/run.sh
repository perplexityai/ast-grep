#!/usr/bin/env bash
set -euo pipefail
source .github/ci/setup.sh

case "${1:-}" in
  test)
    bazelisk build //:ast-grep //:sg
    bazelisk test @ast_grep//:all
    ;;
  bcr)
    python3 tests/validate_bcr.py
    version="$(python3 -c 'import json; print(json.load(open("bcr/metadata.json"))["versions"][-1])')"
    registry="$(mktemp -d)"
    trap 'rm -rf "$registry"' EXIT
    python3 tools/stage_bcr_entry.py \
      --source-registry bcr \
      --target-registry "$registry" \
      --module ast-grep \
      --version "$version"
    # Standalone consumer module does not have @ast_grep_development, so override
    # the BuildBuddy execution platform to its local definition.
    cd tests/bcr
    platform_flags=()
    if [[ -n "${BB_RO_KEY:-}${BB_RW_KEY:-}" ]]; then
      platform_flags=(
        --extra_execution_platforms=//:buildbuddy_linux_x86_64_gnu
        --platforms=//:buildbuddy_linux_x86_64_gnu
      )
    fi
    bazelisk test \
      --registry="file://$registry" \
      --registry=https://bcr.bazel.build \
      ${platform_flags[@]+"${platform_flags[@]}"} \
      //:smoke_test @ast-grep//:all
    ;;
  release-smoke)
    install_dependencies
    npm test
    python3 tests/validate_bcr.py
    ;;
  *) echo 'Unknown CI suite' >&2; exit 1 ;;
esac
