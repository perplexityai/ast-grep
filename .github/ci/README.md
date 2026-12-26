# CI architecture

- BuildBuddy Workflows runs the Bazel 9.2.0/8.7.0 test and BCR consumer suites
  from [`buildbuddy.yaml`](../../buildbuddy.yaml). BuildBuddy supplies
  credentials to its own runs, so the repository stores no BuildBuddy keys.
- Pull requests and merge queues use a separate remote cache from `main`; only
  post-merge builds write the cache `main` reads.
- GitHub Actions runs hook and release checks and cross-builds `ast-grep` and
  `sg` for Linux AMD64, macOS ARM64 and Windows AMD64 without a remote cache.
  Native jobs verify the commit, run attempt, repository, platform and SHA-256,
  then run those binaries without compiling.
- `CI` fails if any of these jobs or any BuildBuddy action fails or is missing.
  It waits up to 90 minutes for BuildBuddy. After rerunning a failed BuildBuddy
  action, rerun the failed GitHub Actions jobs too.
- BCR publishing (`publish-bcr.yml`) and Release Please (`release-please.yml`)
  require green `ci.yml` runs on the exact `main` commit via `gha-release-gate.py`.
