$ErrorActionPreference = "Stop"
if (-not $env:USE_BAZEL_VERSION) {
  throw "USE_BAZEL_VERSION is required"
}
$platform = "windows-amd64"
$work = Join-Path ([System.IO.Path]::GetTempPath()) ("ast-grep-smoke-" + [System.Guid]::NewGuid().ToString("N"))
New-Item -ItemType Directory -Force -Path $work | Out-Null
try {
  $src = Join-Path $PWD ".ci-artifacts/smoke/$($env:USE_BAZEL_VERSION)/$platform"
  $dst = Join-Path $work "bin"
  Copy-Item -Recurse -Force $src $dst
  python3 .github/ci/artifacts.py verify $dst $platform
  if ($LASTEXITCODE -ne 0) { exit $LASTEXITCODE }
  $astGrep = Join-Path $dst "ast-grep.exe"
  $version = & $astGrep --version
  if ($LASTEXITCODE -ne 0) { exit $LASTEXITCODE }
  Write-Host "version: $version"
  if ($version -notlike "ast-grep *") {
    throw "Unexpected version output: $version"
  }
  $fixture = Join-Path $work "sample.ts"
  Set-Content -Path $fixture -Value 'console.log("hello");'
  $out = & $astGrep run -p 'console.log($MSG)' -l ts $fixture
  if ($LASTEXITCODE -ne 0) { exit $LASTEXITCODE }
  Write-Host $out
  if ($out -notmatch 'console\.log\("hello"\)') {
    throw "Expected ast-grep match not found"
  }
} finally {
  Remove-Item -Recurse -Force -ErrorAction SilentlyContinue $work
}
