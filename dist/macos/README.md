# Runtime shaders in the Zig AppKit bundle

On Apple silicon, `zig build` installs the signed app in `zig-out/Ghostty.app`.
Use `zig build run -- -e COMMAND` to launch it. `make app` builds the
arm64 release bundle and verifies its identity and signature. `make install`
copies it to `~/Applications/Ghostty Custom.app`. The single-window Zig
frontend replaces the Swift app. The frozen `oracle/2026-12-26` tag
retains the old implementation for comparison.

Build and test the bundle from the repository root.

```sh
zig build appkit test-appkit -Doptimize=ReleaseSafe
```

These two targets build the standalone `xtty-shader` Rust archive from the
XTTY commit in `shader.lock`. Install the toolchain in that revision's
`rust-toolchain.toml` with rustup. To fetch from a local XTTY repository,
set `XTTY_REPO` to its absolute path. Cargo uses XTTY's lockfile. The archive
has no terminal engine dependency. Building just `-Dapp-runtime=host` needs
no Rust compiler.

The default effect is the baked Black Phosphor CRT. To translate the same
effect at launch, run

```sh
zig-out/Ghostty.app/Contents/MacOS/ghostty --shader-animation true \
  --shader src/renderer/shaders/black-phosphor-pulse.glsl -e /bin/sh
```

Supply a trusted UTF-8 GLSL fragment up to 4 MiB. Omit the version directive.
Define `void mainImage(out vec4 color, in vec2 position)` after its helpers.
Naga accepts a subset of GLSL. Ghostty supplies the uniforms and `iChannel0`
from `src/renderer/shaders/shadertoy_prefix.glsl`. Animation modes are
`false` for damage only, `true` for redraws while focused (the default),
and `always` for continuous redraws.

When updating the pin, run the build and test command above. The AppKit
test compares baked and runtime CRT pixels across two sizes, two color
modes and three times. Each channel may differ by one level.
