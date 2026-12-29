# Roadmap

This is the single plan for this repository: all current and future work, and the handoff for resuming it. Campaigns are sections below, and their items interleave in **Sequence**. "Resume the roadmap" means continue from **Status**.

## Status

### Release candidates, 2026-12-29

The four `build/terminal-rollout` branches are for staged adoption. Keep the
production releases, installer pins, OpenGL and the frozen oracle. The engine
pin in [XTTY](https://github.com/laputa-systems/xtty/commit/fbe903c3a50a4ccc2de829d19b700f3b84a82f53)
is `64867aa88`. Use [make build-linux](SOFTWARE-WAYLAND.md#forge-and-crabc)
for development and `make build-musl` for rollback. The desktop XTTY candidate
uses Crabc unwind. Ghostty uses immediate abort pending separate unwind
qualification for its Zig entry point.

Run `QUALIFY_OWNED=1 make qualify ARCH=aarch64` and the x86_64 equivalent on
the corresponding native hosts in XTTY. Check the
[native jobs](https://github.com/laputa-systems/xtty/actions/runs/52539627599).
Copy each resulting candidate directory to a separate prefix and check
`sha256sum -c SHA256SUMS` from there. Archive each macOS app with its own
RC name and bundle identifier. Use ad hoc signatures only for local testing.

Before promotion, inspect the 24-hour Sway runs on the Mac's Docker host.
Use `docker logs` and `docker inspect` on `rc-APP-CPU-64867aa88` with APP
`ghostty` or `xtty` and CPU `arm` or `x86`. Require a completion marker,
zero exit, continuing PTY replies and bounded RSS, threads and open descriptors
at each alternating resolution. The x86 runs use emulation. Native x86 and
macOS still need long sessions. Repeat the three-way benchmarks on isolated
hardware, including first frame, input to frame, clean and incremental builds.
Keep the Wayland Rustix split open until the upstream client and backend use
the same provider as Tinyland. Physical ALSA, scaling, IME, CRT latency,
display pacing and owner acceptance remain release gates.

### Shared platform dependencies

Keep the Zig terminal, PTY, specialized fonts, software rasterizer, CRT and
Metal renderer. Share protocol mechanics with [Tinyland](https://github.com/laputa-systems/tinyland/tree/2a9c49e9a92e0aadd40fa31b7129ae23cb7cb62c/wayland-client-core)
and translation with XTTY. Keep independent application state and the fixed
oracle.

The default build's display and proxies belong to zig-wayland and
libwayland-client. With `-Dwayland-rust=true` the static library in
`pkg/wayland-client` owns the connection, queue, proxies and keymap, and
neither libwayland-client, libffi nor xkbcommon is linked. The Zig frontend is
the same in both. On native x86-64 and arm64 this candidate matched 140 cases
and 65 frames under Sway and passed the input method, compositor loss, pixel
format and paste checks in [the client's guide](SOFTWARE-WAYLAND.md#build).
Both options pass the same 110 Wayland tests on arm64.

[`dist/linux/build-forge.sh`](SOFTWARE-WAYLAND.md#forge-and-crabc) also builds
this candidate with Forge and Crabc, without the toolchain unwinder, musl or
prebuilt Rust std. These executables passed the same comparison and checks on
native x86-64 and arm64.

1. Try it on physical hardware with fractional scaling, a real input method and
   a long session.
2. Then make it the default and delete the C client build, xkbcommon and libffi.

Keep compositor, DRM and seat authority, widgets and layout outside the shared
client. The current AppKit
[shader build](../dist/macos/README.md) pins the standalone XTTY library
at `32c2cfb`. All 12 hidden Metal comparisons stayed within one channel
level. Display-link creation failed in that environment, so test actual
display pacing on screen before release.

### Compiled profile

The software Wayland frontend, Zig AppKit and the private engine use a typed compiled profile and single-window shortcuts. See [launch and settings](SOFTWARE-WAYLAND.md#launch-and-settings). The Linux software CLI rejects old settings. Integrate Laputa `69ae2254` for direct `-e` arguments and usr `cec5945a` for `+show-terminfo` before adoption. The November 29 release still requires the legacy export. Run the Workstation guest drill and the Alpine provisioning journey with the matching Linux resolution before switching pins.

- State: active; DB is the subtractive lane of the dual terminal campaign with [XTTY](https://github.com/laputa-systems/xtty/blob/main/docs/roadmap.md), the additive Rust + Zig lane. The first accepted slice is the engine XTTY links: `-Dapp-runtime=host` builds `libghostty-engine.a` from `src/main_engine.zig`, the full surface (PTY, terminal, input encoding, fonts, Metal on macOS and the software renderer on Linux) behind a versioned C ABI. The GTK and public VT packaging cuts have landed. Laputa M2 evidence remains historical.
- Base: rebased 2026-12-26 onto upstream `277bf810a` (56 commits). Oracle is tag `oracle/2026-12-26` (`c09e690df98da96f7e0f154df9a0be97caf8afb2`). Pre-rebase history is branch `backup/pre-upstream-2026-12-26`.
- Verified at the oracle: macOS `zig build test -Demit-macos-app=false`, 4565 passed, 32 skipped, xcodebuild unit tests included (pre-rebase tree: 4538 passed, 32 skipped); native aarch64 Alpine software profile, 112 Wayland and 153 renderer tests passed.
- Failed at the oracle: the static aarch64 software build on native Alpine. The link needs `__aarch64_swp4_sync`, an outline atomic that Alpine's `libffi.a` expects from libgcc and Zig's compiler-rt lacks. `-Dwayland-rust=true` builds it, because it links no libffi.
- Engine ABI v7 covers a Metal layer the host puts into its own view (or frames as pixels, for a host without a window), the CRT effect, native keycodes, input method text, pointer and its shape, copy, paste with confirmation, titles, key sound, visibility, and screen and selected text. The engine reads no configuration or theme files and discovers no fonts. On Linux it needs only libc. Zig draws and shapes the embedded font and handles the mute socket. The archive is position-independent, so it links into a static PIE on x86_64 and aarch64; XTTY's tests pass on both and on macOS. The host names its terminfo database, and an empty command runs the login shell. Gaps: programs cannot read the clipboard; no child exit code because macOS reports 0.
- DB3 kernel done: `src/renderer/software/crt.zig` draws `black-phosphor-pulse.glsl` on the CPU, switched by `crt-effect`, on by default only for the engine. `src/renderer/metal/crt_test.zig` runs the vendored shader through Metal on two image sizes, three times and both color modes; all but a few samples in 10,000 differ by at most one level, the rest by at most 6. Only damaged rows and pulsing spans redraw, at 30 frames a second while focused, and nothing wakes without a highlight. A full 3456x2234 redraw of typical text takes about 80 ms of CPU time over up to six threads, counted on a loaded host. Remaining before DB5I: latency at 1080p and 4K on a quiet Linux host, then turning it on for the Wayland release.
- Fixed on the way, for every runtime: on Linux the last output of a command that exits at once was never drawn, because the read thread left on hangup with data still queued.
- On Wayland, unsafe text needs an identical second paste within five seconds. A title warning lasts until confirmation, timeout or loss of focus. Run `sh test/wayland-paste.sh PATH-TO-GHOSTTY` on Linux with Sway, wtype and wl-clipboard to check expiry and changed content in a raw PTY. Clipboard read and write requests that require permission have no dialog and are refused. The native Linux frontend still lacks XTTY’s pointer shapes.
- Unverified at the oracle: `host/wayland-vm/vm.sh test`, x86_64 Linux, the GTK and OpenGL profiles, real hardware. M2 at `1dfca6c9f` is the last VM acceptance.
- DB5E landed at `e6ff6f2838`. Nix and the public VT package are gone. The internal Zig module, private engine and `dist/linux` release inputs remain. macOS passed 4574 tests with 32 skips, Xcode 300 with one skip, VT 3490 with 28 skips, the host build and the esctest resize check. Alpine aarch64 passed 4604 software tests with 46 skips and built OpenGL ReleaseFast. AFL++ is outside acceptance.
- The harness runs: `make qualify` in XTTY compares this fork at the revision in XTTY's `engine.lock` with the oracle, XTTY and foot, against replies written from the specifications. It found that the native Linux frontend misread the keymap: Ctrl and Alt combinations, German and French layouts, and virtual keyboards. Fixed, with a test in `seat.zig`. The only difference left is LNM, which upstream applies to the Return key alone.
- `+show-terminfo` prints the terminfo source, for the usr installer's move away from the `+ssh` trick (DB5G).
- DB1 first cut done: the GTK runtime, Flatpak, Snap, D-Bus, systemd and gettext integration, and the translations are gone, and Linux builds default to the Wayland runtime. The macOS suite and the Linux aarch64 software suite pass, and the OpenGL release profile builds. `a8d9c0c8c` removes the obsolete GTK, X11 and cgroup settings and diagnoses old keys.
- On baseline x86_64 the CRT kernel called `floorf` once per pixel for each rounding, which no ARM measurement could show. Without that a full redraw takes 2.6 times less CPU time there: six of six interleaved pairs, under Rosetta, 1080p. ARM is unchanged at about 26 ms of CPU time per 1080p redraw. Latency is still unmeasured.
- Next: the **Handoff** below, which is newer than the bullets above. Benchmarks wait for a quiet host.
- Resume with "resume the dual terminal campaign". Read this Status, the **Handoff** and XTTY's Status. Verify that both main branches are clean and Ghostty contains the revision in XTTY's `engine.lock`.

### Handoff (2026-12-27, evening)

**Earlier work on main** (through `ec2dbee3a0`): the Windows process paths are gone, so DB1's platform deletion is done. DB5D is done: no native scrollback, history or search. DB4 is done: Ghostty draws only with the embedded font and has no font discovery, Fontconfig or libxml2. Linux CI runs on pushes to main and `work/no-c`, pull requests and manual dispatch. XTTY's CI also runs the four-terminal comparison, which now covers frames and a tmux session. [XTTY PR 3](https://github.com/laputa-systems/xtty/pull/3) pins `3fca55a63`.

**The `work/no-c` cut** includes main. It removes unused CLI commands (part of DB5G) and removes stb, libpng, zlib, Oniguruma and Wuffs. Zig handles bitmap glyphs, PNG decoding, mute transport and Linux text rendering. The macOS engine uses pretranslated Metal for the personal CRT shader. Each commit message has its own evidence.

Checked on the branch: at `fbc185cc90` or in the tree committed as it, macOS `zig build test -Demit-macos-app=false` passed 4478 tests with 12 skips, and with `-Dfont-backend=embedded` 4434 with 16 skips. The new font code matched the old FreeType and HarfBuzz path in 398,544 rendered glyphs and 780,000 shaping runs on Linux. Alpine aarch64 last passed in full at `dce5477313`, before the font change: 4497 tests, 21 skips, and the OpenGL ReleaseFast build.

At `107e3b3cd3`, `zig build test` with the macOS app and Xcode tests passed: 4478 tests, 12 skips. That run predates the removal of Swift.

At `cc59a113b`, the Alpine aarch64 OpenGL ReleaseFast and host engine builds passed. The [qualification run](https://github.com/joshuarli/ghostty/actions/runs/52219823240) passed both Linux OpenGL builds and clean Alpine smoke tests, plus the static x86_64 software build. Both [manual](https://github.com/joshuarli/ghostty/actions/runs/52218859928) [runs](https://github.com/joshuarli/ghostty/actions/runs/52221085291) passed Linux CI. GitHub rejected those checks for the main ruleset. Use the push-triggered `gate` on the exact head before fast-forwarding main.

The [push gate](https://github.com/joshuarli/ghostty/actions/runs/52236406035) for `1a20e34bc` covered the PNG and ABI 7 changes. The macOS suite passed 4,480 tests with 12 skips. XTTY’s `profile.sha256` checks the shared font, palette, sound pack and CRT programs when building the engine.

**Native macOS candidate.** The comparison tag `upstream/2026-12-28` is the fork after integrating upstream `dfee099cf` at `86329762f`. Only the vouched list changed upstream. A merge preserves the published engine history. Keep the original oracle and use both comparison points.

On macOS arm64 `zig build` now installs the Zig frontend by default. Run `zig build appkit test-appkit -Doptimize=ReleaseSafe` for the bundle and hidden checks. The ad-hoc signed bundle is `zig-out/Ghostty.app`. It needs the Apple SDK, Metal tools, iconutil, sips and tic. It builds without the Swift frontend or xcodebuild app packaging. The Zig view hosts the engine's Metal layer, follows display and backing changes and starts in full screen. It starts `~/.local/bin/ish` unless given `-e COMMAND [ARG...]`. Inspect it with `+show-config`, export terminfo with `+show-terminfo`, and use `mute` or `+mute` for the sound server. Unknown CLI settings fail. The shared profile now allows 320,000,000 bytes of Kitty images per screen, as in the personal config. An explicit zero still disables them.

The hidden test covers two launches, resize, focus, layer attachment, zoom, synthetic typing, marked text and its candidate rectangle, committed Unicode, paste refusal, a direct RGB upload and device status reply, accessibility text, pointer selection and copy on a private pasteboard. The bundle check compares the exported and installed terminfo and verifies signing, icon, plist and CLI. The test session used fallback rendering when CoreVideo could not create a display link. Still check real input sources, accessibility, audible output, presentation, frame pacing and lifetime before release. Keep the owner's single on-screen check for the release candidate. The Zig bundle uses the pinned XTTY shader translator for runtime GLSL.

Next, in order:

1. The first `work/no-c` cut landed at `3fca55a63` after the [push gate](https://github.com/joshuarli/ghostty/actions/runs/52224370070).
2. The arm64 base64 path and macOS shim removals landed at `547a08170`. [XTTY PR 4](https://github.com/laputa-systems/xtty/pull/4) checks archive members on cache hits and fresh builds. The AppKit candidate and image defaults landed at `569d8ec55` after the [push gate](https://github.com/joshuarli/ghostty/actions/runs/52234031342). Keep `oracle.lock` fixed.
3. All builds use Zig for UTF-8, width, search and base64. The simdutf and Highway packages and `-Dsimd` switch are gone. Continue XT6. C and C++ left after the branch: glslang and SPIRV-Cross for runtime GLSL in standalone macOS Ghostty, libwayland-client and xkbcommon in the native Linux frontend, and glad for OpenGL. Both macOS C shims are gone. The private archive contains only `ghostty_zcu.o` and `compiler_rt.o` on macOS and Linux. The final Linux executable still depends on musl. The CoreText bounds wrapper was unused. `cd pkg/macos && zig build test -Doptimize=ReleaseSafe` checks the direct call against typographic measurements.
4. Wave 3 continues with DB2, retirement of the legacy loaders and the rest of DB5G. DB5I waits for Linux hardware. Then DB6 and DB7, with a 24-hour soak for each release target.

**Shared priorities after the pin**

Keep both candidates through the paired hillclimb. Continue the native frontends, Crabc integration and configuration work in the existing sequence.

- **XT6 runtime GLSL.** The private macOS engine pretranslates the personal CRT shader. ABI 7 also accepts one host-translated UTF-8 Metal fragment with entry point `main0`, mutually exclusive with CRT. The host can disable animation, animate while focused (default) or request continuous redraws. The engine copies the program at creation and reports a Metal pipeline rejection on tick. XTTY consumes `share/shadertoy_prefix.glsl` from the same build for its runtime translator. Keep comparing alternate shaders against the legacy Metal path and test invalid inputs. Linux keeps its baked effects.
- **Base64 images.** The first prototype at `05e8b3e8d` reduced the engine profile from 204.1 to 138.7 million instructions on a fresh deterministic APC corpus on macOS arm64 (oracle 139.2, standalone 121.2). See the commit for reproduction. The original 170M to 275M corpus is missing. `c8bdf72d5` keeps the vector loop on arm64, where it beat scalar on Alpine, and avoids the slower emulated x86_64 result. Tests cover in-place tails, padding and malformed input. Repeat the full comparison on native Linux before any x86_64 switch.
- **PNG decoding.** `ec3eeeb1b` vectorizes Adler-32, reducing macOS arm64 instructions by about 13% on the icon and 2–3% on the photo and text. The middle-third Paeth predictor and contiguous RGBA copy reduce instructions for full decode another 4–6% across these inputs. The original 2.2–2.8× CPU time gap with Wuffs remains open. Inflation costs more than row reconstruction on `images/gnome/1024.png`. Use the same icon, photo and text corpus to compare optimized Zig inflate implementations. The Adler and row commits give the procedure. Check decoded pixels and track damaged-input differences separately. Repeat both performance comparisons in release builds on each Linux architecture and macOS before the final comparison.

**No history: what is and is not gone.** Zero rows are retained, and a test on main holds page memory constant under output and resizes. Private memory in an aarch64 container, idle, then after 8 runs of 13 MB of output, then after resizes, in KB: oracle 14236, 19576, 23828; Ghostty 11528, 15476, 16068; XTTY 14912, 16572, 15700. After the first run Ghostty and XTTY stay flat. The shared `PageList` stays, as do about 1,355 lines in `src/terminal/compress/` and 410 compression lines in `PageList.zig`. Nothing in production calls `PageList.compress`, and the engine archive contains only `PageList.Node.restore` (1,844 bytes) of it. Do not rewrite the page storage to save lines: it has no measured benefit and costs upstream rebases.

**Costs to know about:**

- Emoji, CJK, Nerd Font symbols and U+FFFD draw as hollow boxes, because only the embedded font exists.
- Terminal throughput, median instructions in millions, native arm64 macOS, oracle / with simd / without simd: ASCII 1549/1526/1617, mixed UTF-8 7040/7088/6639, short lines 3831/3808/3882, scroll region 1978/1955/1997, base64 images 170/144/275. The engine uses the build without simd. x86_64 is not measured.
- On `work/no-c`, image decoding takes 2.2 to 2.8 times the CPU time of Wuffs, and 217 of 60,000 generated files, all damaged, that Wuffs accepted are now rejected. JPEG background images, the `link` key and `freetype-load-flags` are gone. Glyph drawing is faster than FreeType at the three sizes measured.

What the runs taught:

- The Linux suite no longer needs a system font. Fontconfig caused its earlier hang.
- `-Dfont-backend=embedded` on `work/no-c` builds and tests the Linux font code on macOS.
- Build the OpenGL profile without `-Dtarget`, which turns off the system library paths. Building the oracle tag needs `-Dversion-string=1.4.0`.
- Zig prints "failed command" for passing tests that wrote to stderr. Judge a run by its exit status and Build Summary.
- Run one container job at a time. The container VM crashed under more.

Owner decisions (2026-12-27):

- **Font rights: settled.** The owner confirms the right to embed and redistribute the personal font. The licensing gate in DB4 is met for that font.
- **Linux hardware: none yet.** The CRT latency at 1080p and 4K, audible ALSA sound and a physical display wait until the owner has a machine. They block a Linux release and DB5I, not the other cuts. Until then use containers, emulation and the VM, and report those results as such.
- **XTTY gets CI** that follows the fleet's rules. XTTY's roadmap has the task.
- **The macOS check on screen comes last.** The owner does it once, at the very end, on the release candidate: the CRT effect, the start in full screen, opening the bundle from Finder, a real input method, VoiceOver and audible sound. Do not ask for it earlier; automate what can be automated.

## Sequence

DB5 A–J are owner-approved (2026-12-26). XTTY owns the shared harness and fixture contract.

1. Wave 1 is done except for the latency of the CRT kernel on a quiet Linux host (DB3).
2. Wave 2 is done: platform deletion (DB1, DB5E), the search and history cut (DB5D) and the embedded font (DB4).
3. Wave 3, after DB1 settles the build graph and DB-X fixes the ABI: the native macOS frontend (DB2), the compiled profile (DB5F), the CLI cut (DB5G).
4. DB5I after DB3 parity, then DB6 and DB7.

**Upstream sync.** Upstream landed 56 commits in the 12 days before the rebase, about 1,300 changed lines of them in `src/terminal/`. Three rules keep the fork rebasable: delete whole files or directories in commits that do nothing else, so later conflicts are modify/delete and resolve mechanically; do not edit `src/terminal/` for size alone; rebase before each wave. The oracle tag in **Status** never moves. Each rebase adds a second tag, `upstream/<date>`, on the rebased tree before any new cut, and the harness compares the candidates with both.

## Campaign: Laputa — minimal Wayland runtime for Ghostty

### Goal and state

State: active. Build a native Wayland runtime in `src/apprt/wayland/` for this fork: musl, no GTK, X11, or D-Bus, and one window. The OpenGL profile reads GPU frames back to CPU and presents them through `wl_shm`; the software profile uses `-Drenderer=software` and a fully static musl binary. Both profiles must be QEMU-proven. See [the software profile](SOFTWARE-WAYLAND.md).

Both profiles build. The recorded `zig build test -Dapp-runtime=wayland -Drenderer=software` suite passed with 4206 tests passed and 44 skipped, and the VM test passed twice from a fresh setup with the static ReleaseFast binary. The suite includes the apprt and software-backend tests. Review fixes cover connection teardown, dmabuf double close, key repeat, keyboard focus, keymap descriptor, shm format checks, text-input-v3 IME, software frame copies, keyboard sound, and the bell through ALSA without libasound. `host/wayland-fake/run.sh` checks input method traffic, compositor loss, and a missing shm format against a scripted compositor. Pixel-differential tests compare the CPU rasterizer with a GLSL-derived reference and found six divergences, now fixed. The release workflow publishes a static x86_64 software artifact with `PT_INTERP` and `DT_NEEDED` checks.

DMA-BUF is not negotiated, so the OpenGL profile pays GPU readback. A real input method has not been exercised. Sound has only been run against real hardware silently and at inaudible volume. The rasterizer has not been benchmarked.

### Execution rules

- Decide and keep going. Record a decision only when a later slice depends on it.
- Within the execution grant, proceed without approval. Park items needing outside authority.
- Hard stops park the item: irreversible or outside-repo actions, forbidden boundaries, uncheckable loops. Pushing is forbidden.
- Fix egregious breakage met on the way in its own commit to numeric thresholds below. Otherwise record and leave.
- Parity before optimization. Size/polish gates only in P4.
- One writer by default. Parallel lanes only for the disjoint pairs in Sequence, in `.work/wt/<lane>`, never `/tmp`, per orchestrate worktree lifecycle.
- Every commit is Conventional Commit with workstream scope; item ID in body. Code comments never cite the roadmap.
- After each accepted slice run the parent steering checkpoint; rewrite Status in place. Git history is the log.

### Decisions

Owner-decided (from goal brief, 2026-10-30; historical for original Laputa campaign, superseded where DB explicitly changes scope):
- Additive runtime: keep GTK backend intact, add `-Dapp-runtime=wayland`. No replacement.
- Single window, no tabs/splits/inspector GUI, no D-Bus/portals/notifications/systemd.
- OpenGL profile: mostly-static musl + dynamic EGL/Mesa drivers; use the same embedded font backend as the software renderer. Fully-static EGL is a non-goal. Software profile: fully static musl with no EGL, OpenGL, or custom shaders.

Prescribed (code settles it, overrule with reason):
- Reuse `renderer/OpenGL`, `Device` surfaceless EGL, `Target.exportDmabuf` + `readPixelsAlloc` verbatim; new code is only the Wayland present path. Renderer has zero GTK imports; only consumer is `gtk/class/render_surface.zig`.
- Protocol set: `wl_compositor, wl_shm, xdg_wm_base, wl_seat, wl_data_device_manager, wp_viewporter, wp_fractional_scale`. `zwp_linux_dmabuf_v1` and xdg-activation are not bound. Drop kde/vicinae/slide/layer-shell.
- QEMU harness merges `.github/scripts/freebsd-vm/vm.sh` lifecycle with `~/usr/host/alpine/tests/vm.sh` serial/monitor helpers; native x86_64 Alpine + `cage`, pixman, KVM, `-display none`, `screendump` oracle.
- Loop: narrowest suite per slice; full suite only at M1/M2/close.

Delegated (executor decides, smallest reversible assumption, log it):
- Exact `wayland/App.zig` structure within the ~15-fn `App/Surface` contract, bound: no new cross-runtime shared types.
- Cage vs weston-headless for local (non-QEMU) smoke, bound: must run without host compositor changes.
- Fontconfig elimination sketch stays a P4 note, bound: no behavior change before close.

### Baseline

At the original baseline, known red: none established; tree clean at `d1b1ba52c`. Top commits are local tweaks (`35369bcdb` personal defaults, `73f54a1fe` key-sound) — rebase risk noted, not red.
Loop timings (2026-10-30, this x86_64 Linux host): `zig: NOT INSTALLED` (need >=0.17.0 per `build.zig.zon`), no `zig-out/`, no `.zig-cache/`; proxy `200x git rev-parse HEAD = 0.56s`. First build is cold-cache + LLVM link, the critical path. QEMU `11.1.2` present, `nc`+`qemu-img` present, edk2 `x86_64`+`aarch64` firmware present.
Numbers the goal moves (set by L0, targets in Acceptance): GTK/x11 ldd closure, wayland `readelf -d` closure, RSS idle, binary bytes.

### Acceptance

- D1 Wayland binary exists, GTK-free: `readelf -d zig-out/bin/ghostty` shows no `libgtk-4|libadwaita|libglib-2.0|X11`; `ldd` subset of GTK baseline. Fail: any listed NEEDED present.
- D2 Single window opens under Wayland, renders text: Q1 `screendump` ppm differs from blank by >2% pixels and `pgrep -f ghostty-wayland` alive. Fail: blank or exit !=0.
- D3 Present path correct: frames reach the compositor through `wl_shm` with identical sRGB bytes (±1 LSB); an unsupported dmabuf frame is released once and never crashes. DMA-BUF presentation is not implemented. Fail: crash or double release on a dmabuf frame.
- D4 Input correct: en-US layout, modifiers, repeat, Kitty keyboard encode/decode roundtrip, clipboard paste == copy bytes. Fail: any byte mismatch.
- D5 musl mostly-static: `file zig-out/bin/ghostty` reports static-pie or musl with only `libEGL/libwayland-client/libxkbcommon/c` dynamic; `strip=true` ReleaseFast boots in Q1. Fail: GTK/X11 NEEDED or Q1 boot fail.
- D6 QEMU harness reproducible: `sh host/wayland-vm/vm.sh test` PASS twice from clean `.work/vm` with checksummed guest image; console log tail on failure + `failure.ppm` saved. Fail: second run needs manual steps.
- D7 Static software artifact: `readelf -lW` shows no `INTERP` and `readelf -dW` shows no `NEEDED` for the `-Drenderer=software` musl build, and it runs `--version` and `+show-config`. Fail: either entry present.

### Needs environment

- Physical HiDPI fractional-scale eyeball (150%/200% on real panel): owner runs Q1 guest with `-device virtio-gpu-pci,xres=3840,yres=2160` and compares `desktop.ppm` to eyeball. Local proof is `smoke-graphics.sh` only.
- Real GPU EGL (virtio-gpu virgl vs pixman): default harness forces `WLR_RENDERER=pixman`; owner with GPU runs `WLR_RENDERER=gles2 sh host/wayland-vm/vm.sh test`.

### Execution boundary and non-goals

Authorized: provision Zig 0.17.0+ via pinned channel; edit `src/apprt/wayland/*`, `src/apprt/{runtime,}.zig`, `src/build*`, `host/wayland-vm/*`, `docs/roadmap.md` Status; run `zig build`, `zig build test*`, QEMU with KVM on this host; download Alpine virt ISO + apk packages with sha256 check.
Forbidden: `git push`, replacing/removing GTK backend, changing pinned dep URLs/hashes without owner note, host network/DNS changes, touching `~` outside repo, `/tmp` for worktrees/scratch (use `.work/`), adding CI workflows.
Non-goals: tabs/splits/tab-overview, D-Bus single-instance/portals/notifications, X11 backend, libadwaita/GResource/blueprint, fully-static EGL/Mesa, `libghostty-vt` renderer rewrite, custom GLSL shaders in the software profile.
Contract changes for owner: new `-Dapp-runtime=wayland` value; `Action` allowlist limited to `new_window/close/quit` in wayland runtime; no D-Bus activation contract.

### Reference

Verified map (all at `d1b1ba52c`):
- `src/apprt/runtime.zig:5-24` enum `{none,gtk}`, default gtk on linux/freebsd.
- `src/apprt.zig:43-50` comptime `runtime` switch; `src/build_config.zig:41` forwards `app_runtime`; `src/main_ghostty.zig:77,104-114` init/run/terminate.
- `src/build/Config.zig:202-206` `-Dapp-runtime`, `:256-266` `-Dgtk-wayland/-Dgtk-x11` (GTK-only wording to generalize).
- `src/build/SharedDeps.zig:672-678` EGL link gated on `.gtk`, `:697-700` `switch app_runtime {.none,.gtk}`, `:711-882` `addGtk` (gobject `:719-737`, x11 `:755-772`, wayland scanner `:774-864`, gresource `:866-881`).
- Renderer reuse: `src/renderer/OpenGL.zig:52-90` surfaceless-agnostic context, `:277-324` `ExportedFrame{memory|dmabuf}`; `src/renderer/opengl/Device.zig:37-74` `SURFACELESS_MESA` + injectable `Options.display`; `src/renderer/opengl/Target.zig:148-215` `exportDmabuf`, `:224-242` `readPixelsAlloc`; `src/renderer/Dmabuf.zig:10-75` wire format. Zero GTK imports in `src/renderer/`.
- Sole GTK consumer: `src/apprt/gtk/class/render_surface.zig:149-175` `takeFrame`, `:307-365` dmabuf builder + `DmabufBuildFailed`, `:390-429` shm `GdkMemoryTexture` fallback — mirror for Wayland present.
- Exhaustive `app_runtime` switches to arm: `src/input/Binding.zig:995`, `src/datastruct/split_tree.zig:1332`, `src/config/Config.zig:4941,9021,9419,10141`, `src/apprt/{surface:174,structs:47+53+216,action:733}`, `src/font/face.zig:61`, `src/terminal/mouse.zig:84`, `src/cli/version.zig:45-49`.
- Deps pinned: `build.zig.zon:57-59` zig_wayland, `:104-110` wayland_protocols; no existing `src/apprt/wayland/`.
- Harness prior art: `.github/scripts/freebsd-vm/vm.sh:351-381,383-417` daemonize/pidfile/ssh-wait/stop, `:437-444` snapshot; `test-freebsd.sh:1-92` proves cross-built test binaries in-VM; `~/usr/host/alpine/tests/vm.sh:38-66` `wait_for/send/run/must/poll`, `:78-88` serial fifo bridge, `:206-221` cage-like dwl+foot + `screendump` + `! pidof Xwayland`, `:115-141` accel/firmware/virtio-gpu flags.

### Original sequence and milestone commands

These are the original slice definitions and acceptance commands. The recorded status above supersedes their ordering as current work.

P0 ground. L0 provisions Zig 0.17.0+, records GTK baseline (size, ldd, configure+build seconds). No parallel work until W1 lands.

- L0 provision+baseline. Owns: nothing (env) + roadmap Status. Prereq: none. Accept: `zig version | grep -q 0.17 && zig build -Dapp-runtime=gtk -Demit-themes=false -Di18n=false -Doptimize=Debug && ls -lh zig-out/bin/ghostty && ldd zig-out/bin/ghostty | tee .work/baseline-ldd.txt`.
- W1 runtime stub + build gate. Owns: `src/apprt/runtime.zig`, `src/apprt.zig`, `src/build_config.zig`, `src/build/Config.zig`, `src/build/SharedDeps.zig`, `src/apprt/wayland/*`. Prereq: L0. Accept: `zig build -Dapp-runtime=wayland -Dtarget=x86_64-linux-musl -Demit-themes=false -Di18n=false && readelf -d zig-out/bin/ghostty | tee .work/wayland-dyn.txt && ! grep -Ei 'gtk|adwaita|gobject|X11' .work/wayland-dyn.txt`.

P1 parity, serial (all share `src/apprt/wayland/` + renderer contract). May parallelize with Q-harness skeleton only (disjoint: `host/wayland-vm/*`).

- W2 window+present. Owns: `src/apprt/wayland/{App,Surface,present}.zig`, scanner protocol list. Prereq: W1. Accept: `zig build -Dapp-runtime=wayland && zig build test -Dtest-filter=wayland && WAYLAND_DISPLAY=test .work/smoke-present.sh` (headless compositor, opens 800x600, dmabuf or shm frame, resize, exit 0; blank-screen fails).
- W3 input+clipboard. Owns: `src/apprt/wayland/{seat,keyboard,pointer,clipboard}.zig`. Prereq: W2. Accept: `zig build test -Dtest-filter='wayland.*input|kitty|clipboard' && .work/smoke-input.sh` (xkb layout, modifiers, repeat, Kitty encode, paste roundtrip; mismatch fails).
- W4 config/single-window parity, no-desktop-baggage. Owns: `src/apprt/wayland/config.zig`, action allowlist. Prereq: W3. Accept: `zig-out/bin/ghostty +show-config >/dev/null && zig-out/bin/ghostty --version | grep -q wayland && ! strings zig-out/bin/ghostty | grep -Ei 'org\.gtk\.Actions|libadwaita'`.

P2 hardening (serial on `src/apprt/wayland/`).

- W5 scaling+graphics+fallback. Owns: `src/apprt/wayland/*`. Prereq: W4. Accept: `zig build test -Dtest-filter='renderer|dmabuf|fractional' && .work/smoke-graphics.sh` (fractional 150%, Kitty graphics, animation frame, forced-shm fallback all render; `DmabufBuildFailed` must fall back, never crash).

P3 optimization + QEMU harness build-out. Disjoint pair: W6 (tree: `src/`, build flags) || Q1 (tree: `host/wayland-vm/`) may run parallel once W5 green.

- W6 size/static triage. Owns: build flags, docs. Prereq: W5. Accept: `zig build -Dapp-runtime=wayland -Dtarget=x86_64-linux-musl -Doptimize=ReleaseFast -Dstrip=true -Demit-themes=false -Di18n=false && ls -l zig-out/bin/ghostty && readelf -d zig-out/bin/ghostty | ! grep -Ei 'gtk|adwaita|X11'` + RSS logged (`ps -o rss` idle < GTK baseline).
- Q1 QEMU harness. Owns: `host/wayland-vm/{vm.sh,answers,smoke.sh}` only. Prereq: W1 (binary to test); full pass needs W5. Accept: `sh host/wayland-vm/vm.sh test` PASS (boots Alpine x86_64 KVM, cage+pixman, autologin, ghostty-wayland opens, `screendump` non-blank, wayland socket owned, `! pidof Xwayland`, key smoke adds a shell prompt line).

Milestones: M1 after W4 (narrow suites + `zig build test-lib-vt`); M2 after W6+Q1 (full `zig build test` + Q1 PASS). Red tree blocks new slices. Attempt cap 3 per slice, then park on branch with cause + retry condition.

## Campaign: Fleet terminal — radical specialization (DB)

State: active, planning committed; implementation and measurements pending. Owner direction 2026-12-26: macOS arm64 and Linux static only, one window/tab (tmux owns multiplexing), minimal platform integration, preserve personal audio effects, GLSL shaders and prebaked custom font. Baseline: the oracle in **Status**. Zig minimum 0.17.0 in build.zig.zon; record exact compiler revision and all asset/dependency hashes in baseline. Prior Laputa additive-only GTK rule and prohibition on CI edits are superseded for DB; previous milestone evidence remains historical. No production release or downstream pin change until qualified. All ten DB5 choices are owner-approved (2026-12-26); implement subject to qualification, without another scope approval. Conditional cuts remain gated by evidence, not discretionary deferral.

### Product contract

- macOS arm64 uses Zig AppKit, Metal and CoreAudio. The Swift frontend remains available in the frozen oracle tag.
- Linux x86_64 and aarch64 musl: native Wayland one-window runtime, existing software renderer as static baseline, direct ALSA PCM; no GTK, X11, D-Bus, systemd, portals, EGL/Mesa or driver dynamic dependencies in final static artifact. Harden static PIE where supported; inspect ELF, not just ldd. No lowering default ISA; use explicit legacy opt-in if existing fleet policy requires it.
- One window/surface/PTY per process; retain ability to launch a separate process normally. tmux handles tabs, splits, session persistence, search as configured. Keep resize, fullscreen, scaling, key/mouse/modifiers/repeat, clipboard, IME, close/quit, PTY lifecycle, command execution, font sizing, sensible keyboard shortcuts and terminal security behavior.
- Retain terminal core/parser, Unicode width and graphemes, alternate screen, visible-screen selection, terminal mouse protocols, bracketed paste, Kitty keyboard/graphics, terminfo, efficient rendering, conformance/fuzz/regression tests. No speculative rewrite or reduction of terminal standards beyond the explicit no-history contract. No native retained scrollback or search in either screen; tmux owns history and copy/search mode. Ordinary output still scrolls the viewport correctly; screen storage, alternate-screen semantics and resize invariants remain intact.
- Preserve fork keyboard press/release sounds, shortcut chimes, bell independent of mute, mute IPC (`mute`, `+mute`, PID targeting), volume and timing; preserve exact actual personal font and shader assets, defaults and appearance. Locate assets in fork and usr config first, fingerprint them; do not assume their embedding or license status. Embed licensed/owner-authorized actual font data or generated glyph data into the shipped artifact, not a guessed font. Only the exact embedded personal font face(s); no system font discovery, external fallback faces, or bundled fallback emoji fonts. Missing glyphs use a deterministic missing-glyph representation. Keep Unicode segmentation/width, shaping required by the embedded font, and existing procedural terminal glyphs (box drawing etc.) that are not fallback fonts. No font substitution. Config is compile-time by default; retain only operational runtime controls needed for launch, audio mute, diagnostics, sizing/scaling and macOS runtime GLSL.
- Static Linux and GLSL are simultaneous requirements: software profile currently explicitly ignores custom shaders. Keep Metal GLSL translation and current Linux OpenGL path as reference/transition only; no release that silently ignores configured personal shaders. DB3 qualifies the exact shaders in software before retiring OpenGL. Linux supports only the baked personal shader pipeline; arbitrary runtime GLSL is not a supported Linux feature. macOS retains runtime GLSL.

### Execution and dependency graph

Coordinator owns build.zig, src/build/, build.zig.zon, runtime enums, shared action/config contracts, release schema and roadmap. One writer per shared file, worktree lanes for disjoint leaf modules, small tested commits, integrate in dependency order, no bespoke orchestration. Preserve upstream baseline reference for security fixes and differential tests. Use existing tests rather than replace with bespoke bureaucracy. Do not delete licenses, conformance corpora, useful benchmark/fuzz tools, or the internal library needed by macOS. Local builds/proofs and repository CI edits authorized; implementation agents must not push or publish without existing repository authority. Do not change external repos as part of this initial DB slice.

- **DB0 (ready, baseline + dependency inventory; correctness parts gate wave 2, measurements do not).** Inventory tracked production source LOC by subsystem (exclude vendored/generated/tests separately), compiled symbol sizes, installed bundle and compressed package bytes, dynamic deps, build-time fetched deps, release and CI matrix, clean/warm build wall time, idle RSS/PSS, startup-to-first-frame, p50/p95/p99 key-to-frame, sustained tmux/log scroll throughput, CPU at idle/animated shader and 1080p/4K. Record hardware, exact toolchain/profile and run counts; isolate benchmark host, no concurrent builds during timed runs. Run existing static release command in SOFTWARE-WAYLAND.md, `zig build test -Dapp-runtime=wayland -Drenderer=software`, `sh host/wayland-fake/run.sh`, `sh host/wayland-vm/vm.sh test`, macOS native tests and lint. Collect config, font/shader/audio asset manifest and golden captures. Audit usr/Laputa consumers and library dependents, including package checks and user config. If environment unavailable, record exact blocker and don't claim green. DB0 acceptance: reproducible measurements and executable asset/protocol golden fixtures; old failures identified.
- **DB1 (after DB0; coordinator + disjoint platform leaves).** Remove GTK runtime and GTK/GObject/libadwaita/X11/layer-shell/portal/systemd integrations; delete Windows, FreeBSD, browser/WASM and iOS app-specific paths not needed by two targets or known fleet consumers. Remove foreign-target CI/packaging, universal release slices, snap/flatpak/distro publishing, i18n catalogs/gettext (English only), upstream telemetry/crash upload (local diagnostics retained), graphical inspector/ImGui and GUI theme browser/stock theme bundle; preserve user palette/config and dev tests. Eliminate manifest entries and build branches after reachability and consumer proof, not merely disable flags. Remove unnecessary public VT distribution/ABI surface under DB5E after the external-consumer audit; keep internal VT engine and tests plus the versioned private static engine adapter required by XTTY. Retain old macOS glue only as long as the transition requires it; do not delete embedded/runtime functionality needed by XTTY without a proven replacement. Default Linux to native Wayland/software in developer builds, but preserve existing release until DB3/DB4/DB6. Acceptance: supported builds compile, forbidden dependencies absent from manifest/closure after reachability sweep, existing native tests and static ELF/Wayland fake/VM gates pass. No shipped contract regressions.
- **DB2.** The owner approved removing Swift and the Xcode project before on-screen acceptance. The [Zig AppKit frontend](../dist/macos/README.md) now supplies the default app, install and DMG builds. Preserve the private engine for XTTY. Live input, accessibility, sound, display timing and lifecycle acceptance remain release checks.
- **DB3 (wave 1, owns renderer/software/ and personal shader fixture assets; renderer generic ABI changes via coordinator).** The pipeline is one shader: `black-phosphor-pulse.glsl`, SHA-256 `8dd0e53e420cc3abfa9d7fff61f1ff82b24bed99ccaa666191fe8f92f9cd0901`, one pass, seven samples of `iChannel0`, no loops or trigonometry. It reads `iResolution`, `iTime`, `iBackgroundColor` and `iSelectionBackgroundColor`. It is vendored in `src/renderer/shaders/`, and the engine embeds it. The other profiles still load it from `~/.config/ghostty/shaders` and silently run without it when absent. Port it as one CPU kernel; use existing renderer damage and framebuffer design, no new GPU stack or generic interpreter by default. Compare against existing OpenGL/Metal reference renders at fixed frame/time/size/scale; test animation, resize, compositing, idle scheduling and damage invalidation (global/time-dependent effects may require full frame). Gate each effect using numeric tolerances fixed before evaluating; initial target <=2 channel LSB for deterministic matching where comparable, otherwise document approved visual metric and exact diffs. Require visible effect, no ignored-shader warning, sane CPU/latency at 1080p and 4K and no static ELF deps; optimize measured kernels only. Retain runtime GLSL on macOS and existing transitional OpenGL Linux only until baked shader parity is proven. Do not implement generic runtime GLSL on Linux; reject unsupported runtime shader overrides explicitly rather than silently ignoring them. DB5I then deletes OpenGL/EGL/driver-related code and dependencies from Linux, preserving shader translation inputs needed by macOS. If exact shader parity or performance fails, park renderer retirement; do not release a degraded static replacement.
- **DB4 (after DB0, parallel, owns font/ and generated font assets).** Embedded personal font only. Use the embedded Zig backend on Linux and construct CoreText face directly from embedded bytes on macOS, prevent automatic system cascade/fallback. Pin exact authorized font assets and styles; synthetic bold/italic only as existing personal behavior requires. Remove Fontconfig/Rust Fontconfig, family scanning/discovery/cache, fallback face/emoji assets and related configuration. Preserve metrics, atlas, Unicode width/grapheme segmentation, shaping needed by actual face and procedural box-drawing sprites. For missing codepoints render deterministic tofu without wrong cell width or crashes; measure and report coverage loss (including CJK/emoji/Arabic/Indic) as an approved tradeoff, not a regression to conceal. Test exact glyph/atlas goldens at multiple sizes/scales, missing glyphs, wide/combining clusters, and operation with no system fonts or font configuration. Keep CoreText shaping on macOS and Zig shaping on Linux, and only prune demonstrably unused code after differential proof. No removing shared Laputa font packages used by other apps. Licensing gate: only embed/redistribute actual asset with appropriate rights; do not substitute an unauthorized or guessed font. Do not confuse embedded font bytes with fixed-size glyph bitmaps.
- **DB5 (owner-approved A–J; execution, not a decision queue).** A: bake personal GLSL effects on Linux; retain macOS runtime GLSL (DB3). B: embedded personal font only, no fallback/discovery (DB4). C: keep Kitty graphics protocol and its necessary codecs. D: delete native scrollback and search. E: remove public libghostty-vt distribution only if fleet consumer audit proves zero external consumers of that public surface; XTTY is a known consumer of the private static engine seam, which must remain; keep VT core/tests. F: compile in almost everything. G: remove unnecessary CLI/shell helpers after migration. H: retain input, IME, accessibility and scaling (DB2 + shared/Wayland proof). I: delete Linux OpenGL after DB3 parity. J: pursue pure Zig + Objective-C/AppKit macOS frontend (DB2). These choices supersede earlier recommendations. The following leaf slices are authorized after DB0:
  - **DB5D (terminal/ + search/ leaf ownership; renderer selection interfaces via coordinator).** First pin differential fixtures against baseline with scrollback disabled, then remove terminal-native search UI/state/worker/overlays/keybindings/actions and fix `Screen.no_scrollback` to true at compile time, deleting the scrollback configuration. That path already exists, is upstream-tested, and serves the alternate screen: it shifts rows instead of growing `PageList`. Keep `PageList` itself. Removing its history internals would edit the file upstream changes most, for no user-visible effect; reconsider only with a measured gain. Prove zero history rows as a property over random streams and resizes, and measure scroll throughput, because row shifting costs more per line than growing. Preserve only screen/viewport and alternate-screen state plus transient scratch required for correct scrolling, wide-cell handling, resize/reflow, erase/insert/delete, selection of visible content, image placement and prompt semantics. No offscreen retained history accessible via scrolling/search, no history growth with output; a runtime `scrollback-limit=0` does not satisfy this, since configuration could undo it. Test fixed geometry with sustained output (bounded live memory after warmup, apart from separately bounded image caches), scroll regions, wrap/resize, alternate screen, Kitty graphics placement/eviction, tmux copy mode/history/search and non-tmux visible selection. Preserve conformance tests; isolate intentional history semantic differences and keep old baseline available for comparison.
  - **DB5E (public VT packaging audit; coordinator owns build/exports).** Audit done 2026-12-27: every repository of joshuarli and laputa-systems that is active in 2026 and not a third-party fork was searched for `ghostty`, on disk or in a fresh clone, because GitHub code search finds nothing in these accounts. No repository uses this fork's libghostty-vt, headers or Zig modules. niceforge vendors upstream's released `ghostty-vt.wasm` and forbids building its own. The removal may proceed in wave 2. Search all tiers and fleet package/release/build consumers for libghostty-vt, ghostty-vt-static, C headers, Zig module imports and transitive use; absence of search hits alone is not proof. If no consumers of public distribution remain, remove standalone public C/Zig distribution, cross-target packaging, ABI release workflows, examples and public ABI commitments; retain internal VT modules, parser tests and the private static engine ABI for XTTY. XTTY's pinned adapter build must work before any removal of its prerequisites. If a consumer exists or audit is incomplete, park this cut until migration/verification, do not remove its API.
  - **DB5F (coordinator owns config/ + shared action/keybinding schema; lane prepares inventory and generated-profile fixtures).** Extract exact personal defaults and build-time inputs from actual configuration; generate a typed compile-time personal profile. Freeze colors, font family/face, audio assets/default levels, terminal behavior, shortcut set, and Linux shader choices. Retain minimal runtime launch/command arguments, diagnostics, mute control, user zoom and native scale, and macOS runtime GLSL path/animation options; keep environment/TERM/PTY contracts. No general-purpose theme/config discovery, recursive includes, broad keybinding parser or live-reload system in final product unless a proven retained requirement needs a narrow mechanism. Audit actual usr/Laputa configs and all retained actions before pruning; legacy runtime settings must fail with an actionable migration diagnostic, not silently change behavior. Test compiled defaults, effective config introspection, startup and unsupported option errors. Do not introduce a second configuration language.
  - **DB5G (CLI and installer contract; CLI leaf, coordinator approves shared configuration edits).** Retain --version, --help, -e, mute/+mute, +show-config (effective compiled profile), and a direct terminfo export/install contract. Prefer a small +show-terminfo or equivalent text export to replace usr's +ssh shim without changing single-binary archives. Stage an installer migration before deleting +ssh, shell integrations and unneeded CLI helpers; audit all callers and TERM behavior through tmux/SSH. Do not edit external repos or publish from this roadmap-only change; coordinate downstream changes through existing fleet authority.
  - **DB5I (after DB3 + Linux candidate parity, renderer/opengl/ + obsolete GL packaging via coordinator).** Delete the Linux OpenGL backend and EGL/Mesa/GL/dmabuf-readback integration when static baked shaders meet visual and latency/CPU budgets on real hardware and QEMU. Preserve source baseline for reproducible shader oracles, macOS Metal/GLSL path, and compositor GPU independence. If the CPU shader budget fails, park retirement/release and optimize; do not choose degraded shaders or resurrect a dynamic production dependency by default.
- **DB6 (after DB1–4 and applicable DB5 execution gates accepted; integration/release candidate).** Build arm64 macOS and static x86_64/aarch64 native musl, pinned native aarch64 archives (current software release x86_64 only), no PT_INTERP/DT_NEEDED; check PIE and hardening; QEMU both arches and actual hardware (audio at audible volume, shader animation and fractional/HiDPI). Keep release asset names/format/checksum contract expected by usr and Laputa; use non-production candidate channel that usr's newest release resolver cannot auto-adopt. Current Laputa recipe pins `9438d6d83cfbb4bf408f11d38dfba0f0db94d65d` and depends on Mesa, wayland-client, rust-fontconfig, freetype, harfbuzz, xkbcommon, musl and runtime font/XKB data. usr host/alpine/build/ghostty.sh fetches newest release- tag, expects `ghostty-custom-$arch-linux-musl.tar.xz` one top-level binary, SHA256SUMS, +show-config, --version and +ssh terminfo shim. Keep these working or coordinate atomic downstream migration (DB5G direct terminfo export preserves the existing one-binary archive contract). Prove no-history tmux workflow, single embedded font with no installed fonts, compile-time settings, Kitty graphics, retained input/accessibility and pure Zig macOS app build without Swift/Xcode build tools. Qualify existing Laputa profile-test and package proof against candidate, verify usr install/rollback including older CPU policy. Do not change release defaults before these gates and explicit release authority.
- **DB7 (after DB6).** Report paired deltas, identify residual largest deps/code, tighten acceptance based on evidence; remove unreachable legacy branches, update docs and upstream sync policy. Desired targets, not claimed measurements: >=30% first-party production LOC reduction vs fork, >=50% desktop-specific source reduction, fewer fetched/link dependencies and release jobs, no material (>5% median / >10% p95 beyond measured noise) latency/throughput regressions on matched workloads, no idle CPU regression with shader off. Report compressed and installed bytes separately, and baseline static binary may grow to embed font/shader assets; explain asset bytes and net dependency closure. No gaming LOC by deleting tests or moving source.

### Joint campaign with XTTY (owner-approved 2026-12-26)

[XTTY roadmap](https://github.com/laputa-systems/xtty/blob/main/docs/roadmap.md) is authoritative for the additive implementation, shared fixture schema, immutable baseline oracle, qualification and paired benchmarks. This roadmap remains authoritative for DB-specific cuts and gates. One coordinator owns both; maintain separate candidate binaries and platform implementations. Start DB0 and XT0 as a single shared baseline job; pin the immutable oracle in **Status** and exact assets/toolchains. The oracle and both candidates share one Zig engine, so agreement between them cannot reveal an engine bug: expected values must also come from written specifications or a non-Ghostty terminal. No candidate becomes its own oracle. Run the same independent three-way comparison against the oracle and both candidates, with explicit intentional deviation fixtures (no history, single embedded font, etc.), exact PTY/state parity, backend-specific pixel tolerances, input/audio/PTY/security tests, real applications, native platform smoke and soak; preserve and extend existing tests, don't replace them with self-comparison.

**DB-X (private adapter, coordinated with XT1).** Own private adapter/runtime seam in this fork; inspect `src/Surface.zig`, `src/apprt/embedded.zig`, `src/termio/Termio.zig`, `src/renderer/Software.zig` and `src/lib_vt.zig`. Reuse full terminal surface, IO, input encoding, selection, glyph/renderer state and image handling wherever possible; the public VT API is insufficient for the application, but sufficient for the first differential slice (state and PTY responses). The next step is a frame: `src/build/Config.zig` currently restricts `-Drenderer=software` to Linux with the Wayland runtime, so allow it for a headless library build. The existing embedded runtime is macOS-oriented; qualify Linux software seam explicitly. Thin Zig-only static C-ABI adapter (no C glue), opaque handles, typed event/frame/PTY/audio hooks, allocator/free ownership, ABI layout/version tests, thread affinity and lifetime gates. Pin engine revisions in XTTY rather than consuming moving main. Establish headless Rust -> Zig -> terminal state/response/frame early; do not serialize DB platform deletions on completion of the Rust candidate. Shared core/font/shader improvements can be adopted by both via qualified commits, but no platform implementation sharing that obscures comparison. Coordinator owns shared build/config/apprt boundaries and sequences destructive changes around the adapter; keep a known-good pinned source revision buildable during migration. DB5E no longer means removal of the private static artifact or adapter. DB2 may retire old Swift-specific bridge only after private consumers are migrated. XTTY owns Forge/Crabc/no-C closure work; DB remains subtractive Zig, not a second Rust port.

DB6 adds shared lab qualification and DB7 publishes paired comparisons using XTTY's matched workload/metrics protocol. Preserve production release and rollback artifacts; neither candidate is automatically promoted. No changes to usr/Laputa production pins or release tags until explicit release authority and package qualification.

### Resume instruction

Read both roadmaps and continue the current wave in **Sequence** from clean worktrees. All scope decisions are settled. DB1 and DB5F shared build/config/action edits are coordinator-serialized; inventory/generation work may run independently, with one writer per overlapping file. Integrate small tested leaf patches as ready. DB5I waits for DB3 parity; DB5E and DB5G deletions wait for consumer proof/migration, not further preference decisions. Narrow shared interfaces only after consumers are integrated. Keep old released artifacts available as rollback. Update Status and Sequence after each accepted slice, preserve exact test results and skips. Any failure to prove static shader compatibility, aarch64 or asset rights parks the corresponding release gate, not unrelated cuts.
