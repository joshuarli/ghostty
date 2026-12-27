# Ghostty

This fork of [Ghostty](https://ghostty.org/) targets macOS and Linux
on Wayland. The [roadmap](docs/roadmap.md) tracks the differences from
upstream and qualification alongside [XTTY](https://github.com/laputa-systems/xtty).

Use the Zig version in [.zig-version](.zig-version). Build the app with
`zig build` on macOS. For Linux, see the [software Wayland build](docs/SOFTWARE-WAYLAND.md).

Run the terminal core tests with `zig build test-lib-vt` and the full suite
with `zig build test`. The fuzzers and esctest use the internal Zig module.
XTTY links a private static engine built with `zig build -Dapp-runtime=host`.
This fork no longer distributes libghostty-vt or Nix packages.
