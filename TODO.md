Prefix: GHO
Next: 3
### GHO-1 · P1 · musl release binaries need librust_fontconfig that the release does not ship

- **Area:** Linux release
- **Where:** `.github/workflows/release.yml`, `dist/linux/build-rust-fontconfig.sh` (since c4f036c)
- **Problem:** Release `release-c4f036c721c3e48f02568222b5f3dfbc86acd817` publishes `ghostty-custom-<arch>-linux-musl.tar.gz` with a `ghostty` binary whose NEEDED list includes `librust_fontconfig.so.5.0.2`, but the tarball holds only the binary and no Alpine package provides the library. On Alpine edge x86_64 the extracted binary fails at load: `Error loading shared library librust_fontconfig.so.5.0.2: No such file or directory (needed by ./ghostty)`, then unresolved `fc_*` symbols. Reproduce: download that asset, `tar -xzf` it, run `./ghostty --version`. The usr Alpine provisioner (`host/alpine/build/ghostty.sh`) installs the newest `release-*` prerelease and expects a single self-contained binary, so every desktop provision fails at its `+ssh --terminfo=true` export and usr's `host/alpine/tests/vm.sh` cannot pass its desktop layer on either architecture. The release verification checks NEEDED but never runs the extracted binary. Still present in `release-9438d6d83cfbb4bf408f11d38dfba0f0db94d65d` (the first `.tar.xz` release) on aarch64: `readelf -d` lists `librust_fontconfig.so.5.0.2` beside freetype, harfbuzz, EGL, wayland-client and xkbcommon, and on clean Alpine edge aarch64 with usr `packages.txt` and `packages-desktop.txt` installed the binary fails to load with the same missing-library error. usr's aarch64 VM journey on 2026-11-29 failed its desktop layer at `home: ghostty terminfo install failed`.
- **Recommendation:** Link rust-fontconfig statically into the musl binaries (or otherwise make the published tarball self-contained), and make the release job run the extracted binary's `--version`, `+show-config` and `+ssh --terminfo=true` on a clean Alpine edge container before publishing. Acceptance: a new `release-*` asset whose `ghostty` passes those three commands on clean Alpine edge with only usr `host/alpine/packages-desktop.txt` installed, and usr `VM_ARCH=x86_64 sh host/alpine/tests/vm.sh` passes its desktop layer.
- **Fix with:** none
- **Effort:** S

### GHO-2 · P3 · Terminal version output omits the owned maintainer footer

- **Area:** Owned-tool CLI
- **Where:** `src/cli/help.zig`; `4bdd99c4e85b`; https://github.com/joshuarli/usr/blob/d90ae42ca55055ff4a665b861168ac77ee87feb9/dotfiles/base/.agents/standards/design-cli.md#owned-tools
- **Problem:** The provenance-verified macOS installation returned success for `ghostty-custom +version` with stdout on a pseudoterminal. Its version response lacked the exact owned maintainer line. The redirected response also had no footer. Terminal version output is a support discovery path.
- **Recommendation:** Recheck the current built commands. Share the primary-help footer with the terminal version path. Add a PTY assertion for one exact footer and a redirected-output regression assertion. Preserve machine version and protocol output, existing version selectors, and other meanings of -v.
- **Fix with:** none
- **Effort:** S

