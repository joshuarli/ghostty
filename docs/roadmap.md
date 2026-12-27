# Roadmap

This is the single plan for this repository: all current and future work, and the handoff for resuming it. Campaigns are sections below, and their items interleave in **Sequence**. "Resume the roadmap" means continue from **Status**.

## Status

- State: active; DB (Fleet terminal specialization) newly authorized; no implementation slice accepted yet. Laputa M2 evidence remains historical.
- Last recorded acceptance: M2 at `1dfca6c9f`; the integration branch was green for the recorded software suite and VM runs, but its current state is unverified.
- Parked branches: none recorded.
- Next: DB0, pin baseline + personal assets, run native/VM qualification and benchmark both profiles.
- Resume prompt: "resume the roadmap" ("resume the campaign" means the same); start DB0 from a clean tree; first verify HEAD and run `sh host/wayland-vm/vm.sh test`.

## Sequence

DB0 ready. After DB0, DB1, DB2, DB3 and DB4 have independent leaf work; coordinator integrates shared interfaces. DB5 decisions parked; DB6 release qualification depends on parity and applicable approvals. DB7 follows. This sequence supersedes the previous Laputa benchmark-only next step.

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
- OpenGL profile: mostly-static musl + dynamic EGL/Mesa drivers; keep FreeType+HarfBuzz+Fontconfig. Fully-static EGL is a non-goal. Software profile: fully static musl with no EGL, OpenGL, or custom shaders.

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

State: active, planning committed; implementation and measurements pending. Owner direction 2026-12-26: macOS arm64 and Linux static only, one window/tab (tmux owns multiplexing), minimal platform integration, preserve personal audio effects, GLSL shaders and prebaked custom font. Baseline fork main `6f27f0a0dd17f269ce474336db7b323dbf901d26`. Zig minimum 0.17.0 in build.zig.zon; record exact compiler revision and all asset/dependency hashes in baseline. Prior Laputa additive-only GTK rule and prohibition on CI edits are superseded for DB; previous milestone evidence remains historical. No production release or downstream pin change until qualified. All approval-gated decisions below remain parked, not blockers to safe cuts.

### Product contract

- macOS arm64: minimal native window, existing Metal backend and internal Zig-to-macOS bridge, CoreAudio and current sound semantics. First simplify current Swift/AppKit frontend in place, retain AppKit input/IME/accessibility basics; do not rewrite it merely to change language. Eliminate SwiftUI-only feature UI after tracing call graph. No universal/x86 macOS slice.
- Linux x86_64 and aarch64 musl: native Wayland one-window runtime, existing software renderer as static baseline, direct ALSA PCM; no GTK, X11, D-Bus, systemd, portals, EGL/Mesa or driver dynamic dependencies in final static artifact. Harden static PIE where supported; inspect ELF, not just ldd. No lowering default ISA; use explicit legacy opt-in if existing fleet policy requires it.
- One window/surface/PTY per process; retain ability to launch a separate process normally. tmux handles tabs, splits, session persistence, search as configured. Keep resize, fullscreen, scaling, key/mouse/modifiers/repeat, clipboard, IME, close/quit, PTY lifecycle, command execution, font sizing, sensible keyboard shortcuts and terminal security behavior.
- Retain terminal core/parser, Unicode width and graphemes, alternate screen, history, selection, terminal mouse protocols, bracketed paste, Kitty keyboard/graphics initially, terminfo, efficient rendering, conformance/fuzz/regression tests. No speculative rewrite or reduction of terminal standards.
- Preserve fork keyboard press/release sounds, shortcut chimes, bell independent of mute, mute IPC (`mute`, `+mute`, PID targeting), volume and timing; preserve exact actual personal font and shader assets, defaults and appearance. Locate assets in fork and usr config first, fingerprint them; do not assume their embedding or license status. Embed licensed/owner-authorized actual font data or generated glyph data into the shipped artifact, not a guessed font. Keep existing fallback and shaping until separately approved.
- Static Linux and GLSL are simultaneous requirements: software profile currently explicitly ignores custom shaders. Keep Metal GLSL translation and current Linux OpenGL path as reference/transition only; no release that silently ignores configured personal shaders. DB3 qualifies the exact shaders in software before retiring OpenGL. Arbitrary runtime GLSL compatibility is a separate owner decision.

### Execution and dependency graph

Coordinator owns build.zig, src/build/, build.zig.zon, runtime enums, shared action/config contracts, release schema and roadmap. One writer per shared file, worktree lanes for disjoint leaf modules, small tested commits, integrate in dependency order, no bespoke orchestration. Preserve upstream baseline reference for security fixes and differential tests. Use existing tests rather than replace with bespoke bureaucracy. Do not delete licenses, conformance corpora, useful benchmark/fuzz tools, or the internal library needed by macOS. Local builds/proofs and repository CI edits authorized; implementation agents must not push or publish without existing repository authority. Do not change external repos as part of this initial DB slice.

- **DB0 (ready, baseline + dependency inventory).** Pin the base above, verify current head, inventory tracked production source LOC by subsystem (exclude vendored/generated/tests separately), compiled symbol sizes, installed bundle and compressed package bytes, dynamic deps, build-time fetched deps, release and CI matrix, clean/warm build wall time, idle RSS/PSS, startup-to-first-frame, p50/p95/p99 key-to-frame, sustained tmux/log scroll throughput, CPU at idle/animated shader and 1080p/4K. Record hardware, exact toolchain/profile and run counts; isolate benchmark host, no concurrent builds during timed runs. Run existing static release command in SOFTWARE-WAYLAND.md, `zig build test -Dapp-runtime=wayland -Drenderer=software`, `sh host/wayland-fake/run.sh`, `sh host/wayland-vm/vm.sh test`, macOS native tests and lint. Collect config, font/shader/audio asset manifest and golden captures. Audit usr/Laputa consumers and library dependents, including package checks and user config. If environment unavailable, record exact blocker and don't claim green. DB0 acceptance: reproducible measurements and executable asset/protocol golden fixtures; old failures identified.
- **DB1 (after DB0; coordinator + disjoint platform leaves).** Remove GTK runtime and GTK/GObject/libadwaita/X11/layer-shell/portal/systemd integrations; delete Windows, FreeBSD, browser/WASM and iOS app-specific paths not needed by two targets or known fleet consumers. Remove foreign-target CI/packaging, universal release slices, snap/flatpak/distro publishing, i18n catalogs/gettext (English only), upstream telemetry/crash upload (local diagnostics retained), graphical inspector/ImGui and GUI theme browser/stock theme bundle; preserve user palette/config and dev tests. Eliminate manifest entries and build branches after reachability and consumer proof, not merely disable flags. Preserve optional public VT library for DB5 decision, and macOS internal glue. Default Linux to native Wayland/software in developer builds, but preserve existing release until DB3/DB4/DB6. Acceptance: supported builds compile, forbidden dependencies absent from manifest/closure after reachability sweep, existing native tests and static ELF/Wayland fake/VM gates pass. No shipped contract regressions.
- **DB2 (after DB0, parallel DB1 leaf work; macos/ exclusively).** Reduce to a single window/controller and one terminal surface; delete native tabs/splits, tab overview, window restoration, quick/dropdown terminal, settings/theme GUI, preferences window, automation integrations (AppleScript, Shortcuts/AppIntents), global hotkeys, desktop notifications, app updater if present. Keep basic app menu for quit/copy/paste/zoom, accessibility bridge, IME, fullscreen/resize, focus and clipboard; retain Xcode bundle pipeline until proven redundant. Reuse surface/view/input and audio code. Acceptance: native arm64 launch, resize, Unicode/IME, tmux, copy/paste, shader pixels, audio/mute/bell, fullscreen and repeated launch/exit; unit tests + lint. Coordinator removes orphan actions/config keys only after both runtime lanes integrate; removed keys get explicit migration diagnostics for existing config.
- **DB3 (after DB0, parallel, owns renderer/software/ and personal shader fixture assets; renderer generic ABI changes via coordinator).** Exact user shader pipeline discovery: ordered GLSL sources, uniforms, textures, time/frame animation and color space. First implement small CPU postprocessing kernels for current shader semantics generated offline from pinned inputs or directly ported with provenance; use existing renderer damage and framebuffer design, no new GPU stack or generic interpreter by default. Compare against existing OpenGL/Metal reference renders at fixed frame/time/size/scale; test animation, resize, compositing, idle scheduling and damage invalidation (global/time-dependent effects may require full frame). Gate each effect using numeric tolerances fixed before evaluating; initial target <=2 channel LSB for deterministic matching where comparable, otherwise document approved visual metric and exact diffs. Require visible effect, no ignored-shader warning, sane CPU/latency at 1080p and 4K and no static ELF deps; optimize measured kernels only. Retain runtime GLSL on macOS and existing transitional OpenGL Linux until parity and owner decision on arbitrary GLSL. If exact shader parity or performance fails, park renderer retirement; do not release a degraded static replacement.
- **DB4 (after DB0, parallel, owns font/ and generated font assets).** Use existing no-discovery freetype backend as starting point for built-in primary face on Linux; register embedded data explicitly on macOS with existing CoreText. Preserve actual glyphs, metrics, bold/italic treatment, Unicode fallback and shaping first. Evaluate fixed embedded primary + explicit fallback assets without Fontconfig/Rust Fontconfig discovery; only remove discovery if fallback quality meets contract or owner approves tradeoff. Inspect existing Laputa shared font stack; no removing packages used by other applications. Test asset hash, glyph/atlas golden renders for primary, box drawing, wide and combining glyphs, emoji and current CJK/Arabic/Indic fallback behavior (where installed). Retain FreeType/HarfBuzz unless DB5 authorizes narrower engine. Do not confuse prebaked font bytes with fixed-size glyph bitmaps. Licensing gate: only embed/redistribute with appropriate rights.
- **DB5 (parked decisions, independent measurements permitted).** A: arbitrary runtime custom GLSL vs exact baked personal effects on static Linux; recommend baked kernels with macOS GLSL unchanged. B: embedded primary + fallback vs entirely fixed glyph repertoire/no system fallback; recommend primary + small explicit fallback and preserve Unicode shaping. C: drop Kitty graphics/background images/image codecs or retain; recommend retain Kitty graphics initially. D: remove terminal-native scrollback search/history vs keep bounded history/search for non-tmux sessions; recommend retain bounded history and selection. E: remove public libghostty-vt C/Zig packaging/ABI commitments after verified fleet consumer audit; recommend remove distribution surfaces only if zero consumers, retain internal parser/tests/macOS bridge. F: freeze config at build-time vs retain small runtime config for font size, colors, audio, shader settings and launch; recommend runtime config, no live reload only after proving no workflow needs it. G: drop +ssh, shell integration helpers and remaining CLI extras; recommend migrate usr's terminfo extraction first, retain +show-config, --version, -e, mute and terminfo installation. H: remove OS font scaling/accessibility/IME; recommend keep input accessibility and scaling; no decision pending on basic correctness. I: drop compositor-side GPU path altogether after DB3, or retain non-default transitional fallback; recommend delete once static shader profile meets real hardware budget and owner confirms shader scope. J: narrow macOS UI to pure Zig/ObjC and remove Swift/Xcode; recommend defer until measured benefit, not a wholesale rewrite. No destructive DB5 changes until owner selects.
- **DB6 (after DB1–4 accepted + applicable DB5 decisions; integration/release candidate).** Build arm64 macOS and static x86_64/aarch64 native musl, pinned native aarch64 archives (current software release x86_64 only), no PT_INTERP/DT_NEEDED; check PIE and hardening; QEMU both arches and actual hardware (audio at audible volume, shader animation and fractional/HiDPI). Keep release asset names/format/checksum contract expected by usr and Laputa; use non-production candidate channel that usr's newest release resolver cannot auto-adopt. Current Laputa recipe pins `9438d6d83cfbb4bf408f11d38dfba0f0db94d65d` and depends on Mesa, wayland-client, rust-fontconfig, freetype, harfbuzz, xkbcommon, musl and runtime font/XKB data. usr host/alpine/build/ghostty.sh fetches newest release- tag, expects `ghostty-custom-$arch-linux-musl.tar.xz` one top-level binary, SHA256SUMS, +show-config, --version and +ssh terminfo shim. Keep these working or coordinate atomic downstream migration (direct terminfo payload preferable but needs installer change). Qualify existing Laputa profile-test and package proof against candidate, verify usr install/rollback including older CPU policy. Do not change release defaults before these gates and explicit release authority.
- **DB7 (after DB6).** Report paired deltas, identify residual largest deps/code, tighten acceptance based on evidence; remove unreachable legacy branches, update docs and upstream sync policy. Desired targets, not claimed measurements: >=30% first-party production LOC reduction vs fork, >=50% desktop-specific source reduction, fewer fetched/link dependencies and release jobs, no material (>5% median / >10% p95 beyond measured noise) latency/throughput regressions on matched workloads, no idle CPU regression with shader off. Report compressed and installed bytes separately, and baseline static binary may grow to embed font/shader assets; explain asset bytes and net dependency closure. No gaming LOC by deleting tests or moving source.

### Resume instruction

Start DB0 immediately from clean worktree; do not wait for DB5 decisions to inventory and remove unambiguous features. Start independent DB2/DB3/DB4 after shared baseline and asset fixtures are pinned. Coordinator integrates DB1 and leaf patches, narrows shared interface only after leaf work. Keep old released artifacts available as rollback. Update Status and Sequence after each accepted slice, preserve exact test results and skips. Any failure to prove static shader compatibility, aarch64 or asset rights parks the corresponding release gate, not unrelated cuts.

