# CI architecture

GitHub Actions uses BuildBuddy RBE (`grpcs://remote.buildbuddy.io`) as the main
build and test workhorse, following the `perplexityai/gazelle_rs` setup:

- Pull requests authenticate with `vars.BB_RO_KEY` and `--noremote_upload_local_results`
  so untrusted builds can execute remotely and read the Action Cache without
  writing to it.
- Main branch pushes authenticate with `secrets.BB_RW_KEY` (scoped to the `ci`
  environment) and `--remote_upload_local_results` to warm the Action Cache.
- Cross-compiled `ast-grep` and `sg` binaries for Linux AMD64, macOS ARM64, and
  Windows AMD64 are built remotely on BuildBuddy, fetched from BuildBuddy CAS by
  `buildbuddy_artifacts.py`, and smoke-tested on native GitHub runners without
  rebuilding on macOS or Windows.
- BCR publishing (`publish-bcr.yml`) and Release Please (`release-please.yml`)
  require green `ci.yml` runs on the exact `main` commit via `gha-release-gate.py`.
