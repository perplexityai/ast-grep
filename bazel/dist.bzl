"""Build optimized ast-grep binaries for Linux, Darwin, and Windows target triples."""

load("@with_cfg.bzl", "with_cfg")

_linux_x64_builder = with_cfg(native.filegroup)
_linux_x64_builder.set("platforms", [Label("@rules_rs//rs/platforms:x86_64-unknown-linux-gnu")])
_linux_x64_builder.set("compilation_mode", "opt")
linux_x86_64_dist, _linux_x86_64_dist_internal = _linux_x64_builder.build()

_linux_arm64_builder = with_cfg(native.filegroup)
_linux_arm64_builder.set("platforms", [Label("@rules_rs//rs/platforms:aarch64-unknown-linux-gnu")])
_linux_arm64_builder.set("compilation_mode", "opt")
linux_aarch64_dist, _linux_aarch64_dist_internal = _linux_arm64_builder.build()

_macos_arm64_builder = with_cfg(native.filegroup)
_macos_arm64_builder.set("platforms", [Label("@rules_rs//rs/platforms:aarch64-apple-darwin")])
_macos_arm64_builder.set("compilation_mode", "opt")
macos_aarch64_dist, _macos_aarch64_dist_internal = _macos_arm64_builder.build()

_windows_x64_builder = with_cfg(native.filegroup)
_windows_x64_builder.set("platforms", [Label("@rules_rs//rs/platforms:x86_64-pc-windows-gnullvm")])
_windows_x64_builder.set("compilation_mode", "opt")
windows_x86_64_dist, _windows_x86_64_dist_internal = _windows_x64_builder.build()
