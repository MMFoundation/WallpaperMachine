# Verification log archive — 2026-11 and earlier

Retired entries from [../verification-log.md](../verification-log.md), moved
here when that log was capped at its ten newest entries. No recorded result was
rewritten: each entry is reproduced verbatim, and the only edit is that
relative Markdown links gained one `../` for this file's extra directory
level.

These are historical results about the trees they were taken on. They are not
evidence about the current tree and must never be cited as such.

## 2026-11-30 — Scene renderer battery and memory optimizations (stacked)

- check_rust.py: passed (core 447, bridge 1004, core-integration 20, shader 1094; 0 failed; opt-in desktop window tests skipped).
- check_renderer.py: passed (109 binaries, 12/12 pooled-vs-isolated generated pixel comparisons, 8x2 reload cycles; opt-in local clip/corpus tests skipped).
- test.py: passed (40/40 Python suites including 111 perf/power harness tests; 5617 passed, 0 failed, 70 skipped native tests).
- perf_bench.py identity --require-comparable (origin/main vs integrated, 3456x2234@2): 18/18 byte-identical across 6 deterministic scenes.
- perf_bench.py cost --saturated --counters (5-pair ABBA on AC, 3456x2234@2): 3798584436 post-burst -273 mW (-10.1%), CPU -26.3%, peak RAM -113 MB, passes 24->21.
- perf_bench.py cost (3784370784, 4 clean pairs): -1,982 mW (-15.7%), CPU -22.6%, peak RAM -257 MB, blits 11->0 (520.5 MB->0), FPS 59.12->60.00.
- perf_bench.py cost (3808922316, 5 clean pairs): passes 111->107, sat GPU p50 5.57->5.00 ms, render targets -7.08 MB, peak RAM -34 MB.
- Release app not rebuilt (PR-only); desktop power_ab.py / powermetrics not run.

## 2026-11-30 — Menu bar panel scaling mode and Scale percentage (#280)

The menu bar panel gains a scaling row for a scene or video on the chosen display: a Scaling mode menu (saved at once) and the Scale percentage slider (edited and applied at once, as Settings → Displays does), keeping an open inspector on its own wallpaper.

- `python3 scripts/build.py --renderer-only` — OK; needed because build/ held a renderer older than the 83 commits fast-forwarded from origin/main (undefined owe_* symbols at link). Bindings regenerated with no diff.
- `python3 scripts/test.py --only StatusPanelControllerTests --only StatusPanelRenderTests --only StatusPanelModelTests --only InspectorInputTests` — 78 passed. A first layout overflowed the 820 pt height budget (en 833, ja/ko/pt-BR 847); the row was compacted to the Volume row's shape.
- `python3 scripts/test.py` — first run: 5624 passed, 1 failed, 70 skipped; the failure was EnergyUsageMonitorTests/testKernelCountersForThisProcessAdvanceWithGPUWork (1.94 mW < 10 mW), the asynchronous-attribution case coverage.md documents. Isolated case passed; gate rerun: 5625 passed, 0 failed, 70 skipped.
- Not checked: the real popover on a desktop (menu look, the glyph's hover, VoiceOver on the live status item), and the scaling change on real displays; see the new manual smoke item. The app was not rebuilt.

## 2026-11-30 — Code health check (#284)

On-demand CodeScene ratchet: `scripts/check_code_health.py`, its baseline and rule sets, and the `cs` row in `scripts/check_dev_tools.py`. Python and documentation only, checked on an Apple silicon Mac with `cs` 1.0.58.

- `python3 scripts/tests/test_check_code_health.py` and `python3 scripts/tests/test_check_dev_tools.py` — exit 0; 47 and 8 tests passed, and again with `cs` off `PATH`. Five of them run git in a temporary repository and one starts a stand-in `cs` shell script as a real process.
- `python3 scripts/test.py --python-only` — exit 0; 39 modules OK in 12 seconds.
- `python3 scripts/check_code_health.py --all --enforce` — exit 0 in 18 seconds: 2269 of 2269 files reviewed, 0 below the ratchet, 0 improved, 239 without a score, so the committed baseline (390 entries) needs no update.
- The same command with one tracked file deleted and not staged — exit 0: 2268 of 2268 reviewed, and the deleted file reported as a baseline entry that is gone.
- `python3 scripts/check_code_health.py --enforce` (the files changed since `origin/main`) — exit 0; 5 of 5 reviewed, each at 10.0.
- `cs delta origin/main` — no new issue; `scripts/check_dev_tools.py` went from 9.53 to 10.0.
- Rule sets: over the 2,266 first-party files at `f4e14490`, `.codescene/code-health-rules.json` raised 135 scores and lowered none; files below 9.0 went from 447 to 390 and the line-weighted mean from 7.60 to 7.83.
- Hosted: the Checks workflow (`python3 scripts/test.py --python-only` on ubuntu-latest, where `cs` is not installed) passed before the review changes. No workflow runs the check itself.
- Not run: the native phase of `python3 scripts/test.py` (no Swift, Rust or C++ changed), a Release build, any desktop run.
- Not verified: a signed-out or failing real `cs` (those paths are tested against fakes, and `cs auth` was never run), a CLI version other than 1.0.58, `cs` itself on Linux.

## 2026-11-30 — Menu bar icon visibility setting (#281)

- Added Settings -> General -> Show menu bar icon (WallpaperMachine.showMenuBarIcon, on by default, backed up and reset by Reset all settings) with immediate NSStatusBar add/remove and menu bar energy timer suspension while hidden.
- Targeted gate: python3 scripts/test.py --only MenuBarEnergyMeterTests --only StatusPanelControllerTests --only WallpaperBackupTests --only SettingsControlsRenderTests --only SettingsSectionsLocalizationTests --only SettingsEditingModelTests -> 114 passed, 0 failed, 0 skipped.
- Full gate: python3 scripts/test.py -> 37/37 Python suites passed; 5591 passed, 0 failed, 70 skipped (opt-in media/network/hardware suites).
- Not checked: live desktop visual click-through of removing the menu bar icon and reopening the Control Panel from Applications/Spotlight; Release .app not rebuilt.

## 2026-11-29 — Linked-folder moves, source case aliases and removal confirmations

- The case-only source rename failed before the fix on case-insensitive APFS: an incomplete project was eligible and a readable replacement could not retire its old copy. The panel regression passes with temporary source and library directories.
- The five focused scanner, planner, coordinator, panel removal and watcher suites passed all 113 tests. Real bookmarks cover moving a parent during enumeration; deleted, replaced and trashed roots stay unavailable.
- The full macOS gate (`python3 scripts/test.py`) passed all 37 Python modules and 5,572 native tests; 0 failed, 70 skipped, 2 runtime warnings. No live iCloud, physical remount, UI run or Release build.

## 2026-11-29 — Wallpaper usage tracking, Most used sort, and Inspector Usage row (#269)

Added WallpaperUsageStore (UsageStats.json), Installed library Most used sort, and the Inspector Usage row with 6-language localizations and docs.

- `python3 scripts/build.py --renderer-only` — exit 0 (built libwallpaper_bridge.a for worktree tests; no bridge diff)
- `python3 scripts/test.py` (Homebrew Python 3.15) — exit 0; all 37 Python suites passed; XcodeGen regenerated project; native suite 5455 passed, 0 failed, 70 skipped of 5525 in 198s (including 148 tests across WallpaperUsageStoreTests, LibrarySortTests, InstalledBrowserModelTests, InspectorWordingTests, InspectorRenderTests, WallpaperHistoryStoreTests, WallpaperReapplyTests)
- Gaps: live desktop UI inspection and Release app build were not run (not requested); visual layout verified via InspectorRenderTests across all 6 shipped languages.

## 2026-11-29 — Linked-folder removal and transient scan recovery

- Two regression tests reproduced a queued Workshop replacement being authorized for Trash while its original project name was back but unreadable. Tests now cover persisted ownership, a missing/partial manifest, evicted content, and recovery without blocking unrelated known replacements.
- The scanner recovers from a file added during enumeration without a second watcher event; an offline root waits for an event. Preset fallback is covered beside a regular file, directory symlink and temporary cloud placeholder.
- Focused run: 184 passed in ImportTests, LinkedFolderScannerTests, LinkedFolderPlannerTests, LinkedFolderCoordinatorTests and PanelLibraryRemovalTests.
- Full gate: `python3 scripts/test.py` passed 37 Python modules and 5,564 native tests, 0 failed, 70 skipped; two runtime warnings. No live iCloud, desktop UI or Release build.

## 2026-11-29 — Linked presets and renamed sources

- Three preset regression tests failed before the fix: a changing sibling base could be copied, a late sibling could replace the installed fallback, and base-only edits did not settle the preset again.
- Planner regressions reproduced missed departures after deleting a renamed backup and blocked updates beside a differently cased library sibling.
- The focused run of ImportTests, LinkedFolderScannerTests, LinkedFolderPlannerTests and LinkedFolderCoordinatorTests passed all 165 tests.
- Full gate: `python3 scripts/test.py` passed 37 Python modules and 5,558 native tests, 0 failed, 70 skipped; one runtime warning.
- The tests used temporary files and a simulated case-sensitive installed-ID set; no live iCloud, physical remount, desktop UI or Release build.

## 2026-11-29 — Linked updates across renames, cloud eviction and in-place edits

- 178 targeted native tests passed across the scanner, planner, coordinator, importer, FSEvents watcher and panel removal suites.
- python3 scripts/test.py — all 37 Python test modules passed; 5,553 native tests passed, 0 failed, 70 skipped. A previous run on the case-only change spanned system sleep; its four failures passed in isolation and on an unchanged full rerun.
- The real FSEvents regression moved a temporary parent and observed a subsequent file edit. Cloud placeholder cases used temporary APFS files, not a live iCloud service. No physical remount, desktop UI test or Release build.

## 2026-11-29 — Linked-folder identity checks and collision-safe library moves

- Reproduced a source directory replaced after scanning: the old importer overwrote the installed project with unrelated bytes. After the fix the installed directory and its contents survive; source replacement during staging also defers publication.
- Targeted macOS tests: 165 passed for import, planner, scanner, coordinator and cleanup; 38 passed for the final scanner, storage copier and move suites.
- python3 scripts/test.py — 37 Python test modules passed; 5,544 native tests passed, 0 failed, 70 skipped.
- Filesystem regressions used temporary directories on APFS. No physical disk remount, desktop UI test or Release build was performed.

## 2026-11-29 — Linked-folder recovery across storage moves and removals

- The linked-folder, import, storage and panel suites passed 182 focused tests; the final coordinator, move and panel run passed 53 after the last retry changes.
- python3 scripts/test.py: all 37 Python test modules passed. The native suite passed 5,517 tests, failed none and skipped 70.
- The storage tests simulate a volume change with temporary directories and injected volume identities. No physical drive move or desktop/UI run was performed; no Release app was rebuilt.

## 2026-11-28 — Update handover and lock-screen poster recovery

- Local focused run: `python3 scripts/test.py --only DesktopWallpaperTests --only LockScreenWallpaperTests --only QuitReasonTests --only QuitSupervisorTests --only QuitRequestAnswerTests --only PixivDeepBrowsingTests` — exit 0; 274 passed.
- Local full run on `d2ccb327` (Apple silicon, macOS 27.0.1, Xcode 27.2): `python3 scripts/test.py` — exit 0; all 37 Python modules passed. XCTest reported 5,444 passed, 0 failed and 70 skipped out of 5,514 in 123 seconds, with one runtime warning. These are not hosted CI results.
- Regression coverage includes archive replay with poster writing off, already-pruned records, same-size atomic journal replacement, damaged baselines, bounded poster writes and installer requests during an existing quit.
- Not exercised: a real Sparkle install, live desktop/lock-screen handback, or the opt-in asset and network cases. No Release app was built.

## 2026-11-28 — Linked folders (#274)

Settings → Library & Steam → Linked folders: import what a folder gains, optionally mirror deletions. Verified on a Mac with Command Line Tools only (no Xcode).

- `swiftc` harness (LinkedFolder*.swift, DirectoryWatcher, WallpaperImportService + small stubs, an XCTest shim) running the real LinkedFolderPlannerTests and LinkedFolderCoordinatorTests plus a scanner check on a temporary folder — 24/24 passed; a mutated planner (no mass guard, no size-stability wait) failed 7
- `swiftc -typecheck` of every App/ and Shared/ source with an empty Sparkle module — only SoftwareUpdateController's Sparkle symbols unresolved; no error or warning in the files this change touched
- `GIT_CONFIG_GLOBAL=/dev/null GIT_CONFIG_NOSYSTEM=1 python3 scripts/test.py --python-only` — exit 0, 37 modules OK (catalogs, panel localization, doc links)
- Not run: the XCTest suite (`python3 scripts/test.py`), XcodeGen, an app build and the Settings page drawn; no folder was linked in a running app

## 2026-11-27 — Christmas seasonal look and Liquid Glass window appearance (#267)

- Command: python3 scripts/brand.py --seasonal
- Result: regenerated AppIconHalloween.imageset/halloween.png and AppIconChristmas.imageset/christmas.png
- Command: python3 scripts/test.py
- Result: all 37 Python test modules (748 tests, including brand, design tokens, localization catalogs, doc links) passed; XcodeGen regenerated project; native suite 5434 passed, 0 failed, 70 skipped of 5504 in 167s
- Coverage added: AppThemeTests (Christmas dates, mutual exclusivity, Liquid Glass preview/commit/validation), AppIconImageTests, SurfacePaletteTests (Christmas WCAG contrast & miniatures), PanelThemeTests (Liquid Glass opacity curve & window style), AppearanceSettingsTests, LibraryTileRulesTests, ShellRenderTests, SettingsSectionsLocalizationTests, WallpaperBackupTests, test_brand.py
- Not run: Release build (not requested) and live desktop visual check of Liquid Glass translucency, Reduce Transparency toggle, and Christmas Dock icon/horizon on screen

## 2026-11-27 — Fill with blurred backdrop (#268)

- Added WallpaperScalingMode::FILL_BLURRED (5, fill_blurred, FillBlurred) across C++ Metal renderer, Rust core/bridge, Swift bindings, native video/lock-screen/preview layout, inspector, Settings > Displays, localization and docs.
- python3 scripts/build.py --renderer-only -> OK (cargo release build + uniffi-bindgen Swift bindings regenerated).
- python3 scripts/check_rust.py -> OK (core 447 passed, 5 desktop_window excluded; bridge 1004 passed; core-integration 20 passed; shader all passed; desktop/media/network opt-ins disabled).
- python3 scripts/check_renderer.py -> OK (exit 0; backdrop_geometry_test, backdrop_scene_test, hdr_output_gpu_test, unchanged_present_test, metal_scene_draw_smoke, 12 generated cases + reload cycles; 7 local-asset/corpus tests skipped).
- python3 scripts/test.py -> OK (all 37 Python test files passed; native unit/integration 5423 passed, 0 failed, 70 skipped; initial run had 1 unrelated PixivStoreTests timeout before clean rerun).
- Gaps: live desktop, lock-screen, Mission Control and panel visual appearance not inspected on a display (no authorized desktop run); Release app not rebuilt.

## 2026-11-26 — Lock-screen hover cursor reactivity (#266)

- Added Shared/LockScreenPointerTracker.swift, DOM hover delivery in WebWallpaperProtocol/ScreenSaverWebSurface, and extension hover tracking in WallpaperSurface/WallpaperController for active lock-screen Scene and Web surfaces.
- Targeted: python3 scripts/test.py --only LockScreenPointerTrackerTests (5/5 passed), ScreenSaverWebSurfaceTests (19/19 passed), WebWallpaperPageMessageTests (3/3 passed).
- Gate: python3 scripts/test.py — all 37 Python test modules OK; native suite 5422 passed, 0 failed, 70 skipped of 5492 (182s).
- Skips/gaps: 70 pre-existing skips in full suite; Release app not rebuilt; live macOS lock-screen cursor updates inside the sandboxed WallpaperMachineExtension were not exercised on a locked desktop.

## 2026-11-26 — Prewarm the optimized Xcode compiler outside the release path

- The five successful Version runs v1.11.1–v1.15.0 had a median elapsed time of 24m16s. For v1.15.0, Xcode took 11m19s; about five minutes waiting for the macOS runner and 1m41s for packaging/notarization are not addressed by a compiler cache.
- Headless arm64 replay on Xcode 27.2 beta (27B5019j), using the workflow's warm and unpack commands, existing renderer archive and pinned Sparkle dependency, and fresh DerivedData each time: cold Release 221.1s (0/174 hits); a version, history and public-key change restored all 174 jobs in 9.6s. The 174.3 MiB snapshot unpacked in 1s locally; no GitHub transfer or runner queue was measured.
- One Swift edit in a disposable copy of the extension caused one miss: 173 hits, 16.5s. Checked the linked extension for the new and not the old string; checked the new marketing/build versions in both plists, the current public key, feed URL, bundled changelog and fresh ad-hoc code signatures. Neither build used a cached app.
- Ran the unpack step with a damaged archive: no compiler directory was handed to Build. Exercised legacy, cold Sparkle and warm Sparkle build arguments, identical keys across version bumps and separate prefixes across Xcode builds. Actionlint and shellcheck accepted the changed workflow paths with actionlint 1.7.12's known exception for the unchanged publish concurrency option (queue: max).
- python3 scripts/test.py --serial (the hosted native CI mode): all 747 Python tests and 5,408 native tests passed; 70 native cases skipped. Two preceding parallel runs failed different pre-existing timer-order, GPU sampling and SteamCMD fixture PID assertions; the timer-order case also passed in isolation. No assertion, selector, signing or publication gate was changed to get a pass.
- A hosted macOS 15/Xcode 26.3 warm-up, nonpublishing signing/notarization rehearsal, and end-to-end hosted timings still require the workflow changes on GitHub; no release or tag was created.

## 2026-11-26 — Signed Sparkle software updates

- python3 scripts/test.py: all Python modules passed; 5,408 native tests passed, 0 failed, 70 skipped. The first run hit Git maintenance during temporary repository cleanup; the passing run disabled automatic Git maintenance for the test process only.
- An isolated Sparkle 2.10 host with disposable Ed25519 keys discovered the signed update without fetching the archive, retried a 502 once at the alternate endpoint, and rejected a modified feed without a retry.
- Focused Release tooling checks include signed appcast/ZIP verification and rejecting tampering; the legacy DMG manifest still resolves from both GitHub repository names. Debug packaging preflight passed with existing local Homebrew macOS-floor and crc-catalog notice warnings.
- Companion website: nine Worker route tests, typecheck and build passed. No desktop installation/restart, Release build, notarization, deployment or publication. Configure the dedicated Actions signing key pair and deploy the update routes before shipping.

## 2026-11-26 — Lock screen and screen saver keep interactive scene layer choices (#262)

- Two independent, offscreen Native Metal renderers loaded Workshop 3632513108 with null audio. Clicking its character switch showed Female Rover on the desktop; a fresh renderer showed Male Rover. Importing the 55-byte layer reply showed Female Rover without replaying the click.
- The existing Wallpaper Engine 2.8.0.42 default frames at 30.06/45.86 seconds were compared with scripts/we_reference.py before and after. Mean absolute difference: 18.09 → 18.09 and 19.03 → 19.04; pixels off by >48: 15.93% and 17.49%, unchanged. Those captures contain no click and do not verify a lock transition.
- python3 scripts/test.py: 731 Python tests; 5,489 native tests passed, 70 skipped, none failed. The focused lock-screen, handoff and authority selection passed 35/35.
- python3 scripts/check_rust.py: core, bridge, integrations and shader suites exited 0. Five real-window cases were excluded; desktop/media/network opt-ins stayed off.
- python3 scripts/build.py --renderer-only rebuilt the archive and bindings. The six interactive-layer tests cover delayed writes, switch-back, release of omitted values, and invalid input. A detached CAMetalLayer separately verified the native notification and restore while paused.
- The first check_renderer.py --project run exposed a crash in the diagnostic PPM writer: mono glyph atlases have one byte per pixel, not four. After rebuilding the probe, WE_TEST_RANDOM_SEED=1 python3 scripts/check_renderer.py --skip-build --project <project.json> exited 0. All 12 generated scenes and the reported project matched between pooled and isolated rendering; the project still logs a pre-existing malformed particle bounds value. Optional corpus, local video and energy checks were skipped.
- No desktop interaction, real macOS lock/saver transition, install or Release app build. Windows reference shots were reused, not recaptured.

## 2026-11-26 — Wave 4B: Pixiv deep browsing phase B (#28a) and cross-Mac manual sync folder (#28b)

- test.py: PASS (36/36 Python suites / 731 tests; 5477 passed, 0 failed, 70 skipped of 5547 native tests in 210s)
- verifier-w4b: PASS after fixing Pixiv translation cancellation/generation guards, Author Refresh actor cache ordering, PixivBrowseState mid-load scope/sign-in state, pre-parse JSON node cap, off-main-actor bookmark resolution, and multi-display widget merge
- Localization: 110 new keys inserted surgically as text into App/Resources/Localizable.xcstrings across all 6 shipped languages; Extension/Localizable.xcstrings untouched
- Scope: pure Swift/UI/tests/docs (no Rust/C++ renderer changes); Release .app not rebuilt (unrequested); opt-in --ui/desktop/live-Pixiv/iCloud-Drive checks not run

## 2026-11-26 — Wave 4A: MP4 HDR mdcv/clli & >2ch AAC/Vorbis downmix (#25a/#25c), video A-B trim (#25b), multi-display span phase 1 (#27), WebAudio GainNode & safe usershortcut (#26a/#26c), audio-response FFT tuning & per-app capture (#26b)

- build.py --renderer-only: OK (C++ Media/Sound/Engine + Rust Core/Bridge rebuilt, App/Bridge/Generated regenerated)
- check_rust.py: PASS (core 446, bridge 1003, core-integration 20, shader 1089; 0 failed; 5 desktop window opt-in tests excluded)
- check_renderer.py: PASS (all C++ regression suites incl. isobmff/matroska/webm/audio_tests 86/86/scenescript_media_event_smoke, 12/12 GPU parity pixels_equal=True diagnostics=0, 8x2 reload cycles: 0; 7 opt-in local-asset skips)
- test.py: PASS (36/36 Python suites / 731 tests; 5453 passed, 0 failed, 70 skipped of 5523 native tests in 165s)
- verifier-w4a: PASS (19/19 [MUST-FIX] blockers fixed & re-verified: cross-wallpaper usershortcut isolation, non-blocking Shortcuts runner, WebAudio iframe/seed sync, WebM trimmed audio/DTS/live seek, still-span/Web host sequencing & posters, zero-I/O AudioResponse UI, CoreAudio rollback & helper matching)
- Gaps: Release .app not rebuilt (unrequested); opt-in --ui/desktop/live-Steam/local-corpus/WE-VM visual checks not run; Wave 4B (#27 Scene compat w/ WE VM, #28 Pixiv B & manual sync folder) remains queued

## 2026-11-26 — Wave 3B: automation matrix (#17b), per-wallpaper quality & VRAM diagnostics (#21), storage health (#22), .wmpack & per-display lock screen playlists (#23)

- build.py --renderer-only: OK (rebuilt C++/Rust renderer and regenerated App/Bridge/Generated bindings)
- check_rust.py: PASS (core 436, bridge 999, core-integration 20, shader 1090; 0 failed; 5 desktop window opt-in tests excluded)
- check_renderer.py: PASS (C++ Metal tests incl. metal_vram_gauges_test, 12/12 generated GPU parity pixels_equal=True diagnostics=0, 8x2 reload cycles: 0; 7 opt-in local-asset/corpus tests skipped)
- test.py: PASS (36/36 Python suites / 731 tests; 5392 passed, 0 failed, 70 skipped of 5462 native tests in 171s)
- verifier-w3b: PASS after fixing Rust restart persistence, stacked-Spaces SpacePosters protection, parked-Space render_scale reset, lower-quality floor, .wmpack autoApplyOnConnect guard, and lock-screen rotation cancellation
- Gaps: Release .app not rebuilt (unrequested); opt-in UI/desktop/local-corpus/WE-VM visual checks not run; 3 pre-existing XCTest main-thread runtime warnings in signature/keychain tests

## 2026-11-25 — Wave 3A Parallax power fix, Automation/Intents, Smart Playlists, and Media Widgets (#24, #17a, #20, #19, #18)

- Scope: Parallax static subgraph cache & on-demand easing convergence (#24), display-topology auto-layout (#17a), query/action App Intents + status.json + extended hotkeys + Presentation Mode (#20), wallpaper metadata + Smart Playlists + skip-recent + weighted shuffle + Sleep Timer (#19), Now Playing & Image Sticker widgets + per-wallpaper/Space scope (#18).
- python3 scripts/build.py --renderer-only -> PASS (0 diff in App/Bridge/Generated/).
- python3 scripts/check_renderer.py -> PASS (all C++ tests incl. 9 new parallax/on-demand/timer/NodeBinding tests + 12 generated GPU parity checks pixels_equal=True, diagnostics=0, reload cycles 0; 7 opt-in local asset/corpus tests skipped).
- python3 scripts/check_rust.py -> PASS (core 436, bridge 992, core-integration 20, shader 1094; 0 failed; opt-in desktop/media/network disabled).
- python3 scripts/test.py -> PASS (36/36 Python suites OK; 5343 passed, 0 failed, 70 skipped of 5413 native tests in 175s).
- Localization & review: App/Resources/Localizable.xcstrings edited as text (+131 net keys across en/ja/ko/pt-BR/zh-Hans/zh-Hant); verifier-w3a PASS after resolving 3 blockers (sticker test/undo isolation, sleep timer pause cancel, Presentation Mode async re-entrancy).
- Not run: Release .app build (not requested), desktop UI tests (--ui), live Steam/media opt-ins, and live macOS visual/energy inspection of parallax reuse, Now Playing widget, and display hotplug.

## 2026-11-25 — Wave 2B Settings, Widgets Undo, and Browse/Downloads upgrades (#12-#15)

- Scope: Settings unified thumbnail chooser, Automation enable/reorder/solar readout, merged Scale (>1.0 preserved), async Storage metrics, Search section titles/live units/scoping (#12); Desktop Widgets scoped Undo/Redo, gesture coalescing, safe canvas Delete, .sun Displays link (#13); Workshop Collection/Favorites Download missing, lazy tile context menus, Pixiv multi-page strip & batch save, Downloads batch controls & Pixiv Download next, async disk space, Steam web persona identity, Workshop update dismiss, LibraryFolderRow Storage jump (#14-#15).
- python3 scripts/test.py: PASS (36/36 Python suites OK; 5296 passed, 0 failed, 70 skipped of 5366 native tests in 137s).
- Localization: App/Resources/Localizable.xcstrings edited as text (+38 new keys across en, ja, ko, pt-BR, zh-Hans, zh-Hant; -1 superseded unreferenced key); catalog and panel localization suites passed.
- Code review: verifier-w2b re-verified all fixes and signed off PASS (no blockers).
- Not run: Release build (not requested), opt-in --ui desktop tests, and live visual inspection.

## 2026-11-25 — Wave 2A UI/UX workflow upgrades (#8, #9, #10, #11, #16)

- Scope: three-page clickable tags, ActiveFilterChipsBar, Workshop Hide installed (#8); Collections scope menu, quick actions, target display wallpaper titles, inline playlist controls (#9); Inspector search/modified/collapsible headings, artwork Preview, Preview shortcuts/Apply (#10); Menu Bar dynamic scroll/compact picker/Mute All/playlist badge/reveal (#11); Shift+Arrow, Cmd+S, Placement pinch/Option+scroll/double-click/center guides, Preset Update & Apply & Save (#16).
- Routine gate: python3 scripts/test.py — PASS (36/36 Python suites OK; 5251 passed, 0 failed, 70 skipped of 5321 native tests in 161s).
- Localization: App/Resources/Localizable.xcstrings +37/-1 keys across all 6 shipped languages (en, ja, ko, pt-BR, zh-Hans, zh-Hant), verified by test_localization_catalogs.py and test_panel_localization.py.
- Review: verifier-w2a read-only review PASS (0 blockers after fixing 3 must-fix and 3 nit findings with added unit tests).
- Not run: Release build (not requested), --ui desktop tests, and live visual inspection.

## 2026-11-25 — Wave 1 P0 fixes and quick wins (#1-#7)

- Scope: NowPlaying theme/day-night, empty Favorites/narrowingFilterCount/collectionID, a11y/focus/cursor/SelectButton, thermal hysteresis/battery renderScale/Web middle-click+language, Workshop updates/comments/UpdateWindow, Widgets multi-display preview+Copy Style+Cmd-D, Switch Transitions, Lock Screen renderScale.
- python3 scripts/build.py --renderer-only -> PASS (0 diff in App/Bridge/Generated/).
- python3 scripts/check_rust.py -> PASS (core 436, bridge 992, core-integration 20, shader 1094; 0 failed; opt-in desktop/media/network disabled).
- python3 scripts/check_renderer.py -> PASS (pixels_equal=True, diagnostics=0, reload cycles 0; 7 opt-in local asset/corpus tests skipped).
- python3 scripts/test.py -> PASS (36/36 Python suites OK; 5207 passed, 0 failed, 70 skipped of 5277 native tests in 162s).
- Localization: App/Resources/Localizable.xcstrings edited as text (+22 keys across en/ja/ko/pt-BR/zh-Hans/zh-Hant, -2 superseded keys); test_localization_catalogs and test_panel_localization passed.
- Not run: Release .app build (not requested), desktop UI tests (--ui), live Steam network/media opt-ins, and live macOS visual inspection of Halloween Light popover/multi-display widgets/switch transitions.

## 2026-11-25 — Lock-screen and screen-saver live media integration and audio response (#258)

Forwarded Now Playing media state and 224-band system-audio spectra from the main app to the sandboxed lock-screen/screen-saver extension for Scene and Web wallpapers while keeping previews, unlocked desktop settle surfaces and plain videos excluded.

- `python3 scripts/build.py --renderer-only` — exit 0; rebuilt workspace and regenerated `App/Bridge/Generated/`
- `python3 scripts/check_rust.py` — exit 0; core 436 passed (5 desktop-window excluded), bridge 992 passed, core-integration 20 passed, shader all suites passed, 0 failed; desktop/media/network opt-ins disabled
- `python3 scripts/check_renderer.py` — exit 0; all C++/Metal suites passed (audio_tests 80/80, SpectrumExport128Test 11/11), 12/12 generated scenes pixels_equal=True, reload cycles 0; 7 local-corpus asset checks skipped
- `python3 scripts/test.py` — exit 0; 36/36 Python suites OK, Swift unit/integration 5172 passed, 0 failed, 70 skipped of 5242 (including LockScreenLiveFeedTests 6/6 and ScreenSaverWebSurfaceTests 17/17)
- Unverified offscreen: live macOS 26+ lock-screen/screen-saver presentation, real MediaRemote/AppleScript players and live CoreAudio tap across lock/unlock/display sleep require an authorized manual check; Release app was not rebuilt

## 2026-11-24 — Ignore WallpaperAgent LastUse updates and isolate lock-screen transient retries (#259)

Fix for #259: SystemWallpaperStore ignores WallpaperAgent LastUse timestamp advances when confirming or replaying Desktop/Idle/Linked choices, and LockScreenWallpaperService resets transient failure budgets on new targets while keeping unrelated refreshes from bypassing back-off.

- Red before fix (python3 scripts/test.py --only SystemWallpaperStoreTests --only LockScreenWallpaperServiceTests/...): 4 new regression tests failed (26 passed, 4 failed of 30) reproducing both LastUse reload conflicts and burned/shared retry budgets.
- Targeted after fix (SystemWallpaperStoreTests, LockScreenWallpaperServiceTests, LockScreenWallpaperTests): 208 passed, 0 failed, 0 skipped.
- Full gate (python3 scripts/test.py, macOS 27.3): all 36 Python test modules passed; native 5,165 passed, 0 failed, 70 skipped of 5,235 (1 runtime warning).
- Not verified: live WallpaperAgent reload on the desktop, visual lock-screen check, or Release app build.

## 2026-11-23 — Workshop queue pauses after Steam limits sign-ins (#256)

Fix for #256: a rate-limited sign-in (SteamCMD .rateLimited, QR logOnRefused(84)) pauses the jobs still waiting instead of each spending another sign-in. Verified on a fork's Test workflow (hosted macOS 26) because the contributor's machine has no Xcode.

- Test workflow, --only the two new tests, tests-only commit 76246585 — both failed as expected: SteamCMD launched ["1","2","3"] instead of ["1"]; QR path opened 2 logons instead of 1
- Test workflow, full, fix commit 3790b0bb — native: 5153 passed, 2 failed, 74 skipped of 5229; both new tests pass
- The 2 native failures are pre-existing on hosted runners, not this change: DesktopWidgetTests/testADateCanBeWrittenInAnotherCalendarInThatCalendarsOwnWords (九月30 vs 九月三十) and WebWallpaperErrorStackTests/testStacksReadAsV8WritesThem; upstream Test run 43986617796 (2026-11-17) failed both the same way
- Test workflow rust job — passed; renderer job — blocked: check_renderer.py's cmake build of the test targets timed out after 600 s on the fork's cold cache (no renderer or bridge change here)
- `python3 scripts/test.py --python-only` (Python 3.13, local) — exit 0, 36 script test files OK
- Not verified: a real Steam rate limit (scripted SteamCMD and fake Steam only), no desktop/UI run, nothing checked visually

## 2026-11-23 — Scale percentage slider for a display (#248)

A slider from 10% to 100% that sets a display's scale factor, in the inspector's display card and in Settings › Displays.

- `python3 scripts/test.py` (Python 3.15) — exit 0; 36 Python modules passed; native 5223 tests: 5153 passed, 70 skipped, 0 failed. Run with the energy-ratings refresh fix applied, which ships as its own change.
- The same gate without that fix — 5152 passed, 1 failed: `PanelLibraryRowsTests/testRefreshEnergyRatingsRebuildsAndNotifiesOnlyWhenRatingsMoved`, which fails the same way on `main` at `2f7cd127` without this change.
- `python3 scripts/test.py --only InspectorInputTests --only InspectorRenderTests/testADisplayCardsScaleSliderSendsTheScaleFactorOfThePercentageItSettlesOn` — 7 passed.
- Not checked: the slider on a real display (no desktop run was requested), the row's layout by eye in the five languages, and the Settings › Displays slider, which no automated test drives. No Release build.

## 2026-11-21 — Installed library sort by Energy use (#251)

- `python3 scripts/test.py --python-only` — exit 0; all 36 Python modules passed (including `test_panel_localization.py`, `test_localization_catalogs.py`, `test_doc_links.py`).
- `xcodebuild -project WallpaperMachine.xcodeproj -scheme WallpaperMachine -configuration Debug -derivedDataPath build -destination 'platform=macOS,arch=arm64' CODE_SIGNING_ALLOWED=NO build-for-testing` — exit 0 (`TEST BUILD SUCCEEDED`, zero warnings in touched files).
- `python3 scripts/test.py --only LibrarySortTests --only InstalledBrowserModelTests --only PanelLibraryRowsTests --only PanelViewStateTests --only InstalledPageRenderTests` — blocked (exit 70): `xcodebuild` failed in this sandbox with `Failed to prevent system sleep during UI testing. Error code: -536870211` (`IOPMAssertionCreateWithName`).
- Native XCTest execution and live UI visual verification of the Energy use sort menu remain to be run outside the sandbox; the Release app was not rebuilt.

## 2026-11-20 — OhMyShot in Settings › About and the Help menu

Settings › About gains More from MMFoundation (OhMyShot's icon, a line about it and Get OhMyShot, which opens www.ohmyshot.org, /zh/ for either Chinese) and Help gains OhMyShot Screenshot Tool. Both appear only on macOS 26 and later, which OhMyShot needs; an older macOS shows neither and Settings search does not find the row.

- `python3 scripts/test.py` (run by the developer in Terminal) — 5148 passed, 0 failed, 70 skipped of 5218; every script test OK
- `ExternalLinkTests.testOhMyShotIsOfferedFromMacOS26OnItsWebsiteInThePanelLanguage` — new, passed
- The agent's shell could not run native tests: `IOPMAssertionCreateWithName` fails there (even `caffeinate`), and `xcodebuild test` needs that assertion; an unsigned `build-for-testing` there succeeded
- System Python 3.9 fails several script tests (no `hashlib.file_digest`); Homebrew's python3 passes them all
- Not checked: how the About row looks in light and dark, and the Help menu on macOS 15; no Release build

## 2026-11-18 — Steam Workshop sign-in from Browse and Settings

- Offscreen Workshop regression: the public list offers sign-in when anonymous, hides it after sign-in and offers it again after sign-out.
- Full gate: python3 scripts/test.py (Homebrew Python 3.15); Python checks passed, native tests: 5,128 passed, 70 skipped, 0 failed.
- No live Steam login or on-desktop visual check; no Release build.

## 2026-11-17 — Panel close releases Discover and pixiv results

- `python3 scripts/test.py --only WorkshopSourceTests --only PixivStoreTests`: 75 passed, including the two new unload/resume tests.
- `python3 scripts/test.py` (Xcode 26.6, macOS 26.6.2): 5113 passed, 2 failed, 72 skipped. The two failures, `DesktopWidgetTests/testADateCanBeWrittenInAnotherCalendarInThatCalendarsOwnWords` ("九月30" for "九月三十") and `WebWallpaperErrorStackTests/testStacksReadAsV8WritesThem`, fail the same way on `main` without this change.
- Debug build by hand: Discover searched and paged a few pages, then the window closed. Footprint 213 MB open, 108 MB closed; `heap` showed 111 `DecodedPanelImage` open and none closed, no `WorkshopItem` arrays or `WorkshopPage` caches closed.
- Before the change, the release app after several close/reopen cycles kept 502 `DecodedPanelImage` (187 MB of CG raster data) and six `PanelController`s after the window closed.
- Each closed window left its `PanelController` behind: `leaks --traceTree` rooted it in the toolbar `Menu` (`AppKitPopUpAdaptor`) host, held by an `NSView` notification block. `ControlPanelWindow.tearDown` now takes the toolbar off before the content; a scripted run of ten identical open, page and close cycles went from one more controller and about 1 MB of live heap per close to none left after any close.
- Not checked: reopening on pixiv and Back after reopening by hand (covered by the unit tests); `check_renderer.py` (no renderer change).

## 2026-11-17 — Resume SteamCMD Workshop downloads after native timeouts

- Replayed issue #228 output with a scripted SteamCMD on a real PTY; the new regression failed before the fix with the misleading ownership/Steam Guard error.
- Added four regressions covering split and unterminated native timeout output, automatic retry, checkpoint recovery, bounded retries and no inferred sign-in.
- python3 scripts/test.py --only DownloaderRetryTests --only DownloaderStorageTests — exit 0; 31 passed before isolating the change from PR #229.
- On main, the first full run timed out in the existing retry-sign-in stall test; its isolated rerun passed (1 passed), with no assertion or timeout changes.
- Final python3 scripts/test.py on main — exit 0; all 36 Python modules passed; 5119 native tests passed, 0 failed, 70 skipped; 3 runtime warnings.
- Real Steam large-file transfer, desktop behavior and Release delivery were not exercised; no renderer or bridge changes.

## 2026-11-16 — Nix release pin and login-path integration

- Nix regression against the original Home Manager module: expected failure; the corrected module passes.
- Linux Nix evaluation, one process per system/check: 6/6 derivations pass across x86_64-linux, aarch64-linux and aarch64-darwin.
- Linux Nix module/package builds: 2/2 pass, including five XML preference profiles and the released DMG hash, unchanged bundle, identifiers, version and arm64 executable.
- Nix formatting: all six files pass. Release-pin Python tests: 12 passed, covering updates, races, retries, immutability and downgrade prevention.
- python3 scripts/test.py: all 36 Python modules passed; native results: 5,106 passed, 1 failed, 70 skipped of 5,177, with two runtime warnings. The UUID-recovery lock-screen deadline test also fails alone; tracked as CHE-2. App and native test sources are unchanged by this task.
- The initial native link failure came from a stale bridge archive. python3 scripts/build.py --renderer-only passed and regenerated byte-identical tracked bindings; the subsequent gate linked successfully.
- Documentation links passed (11 tests); git diff --check passed. actionlint passed with the pre-existing queue: max line omitted from its input because installed actionlint 1.7.12 does not support that key; the workflow itself retains it.
- Not verified: actual Darwin Nix builds/sandbox, Home Manager activation, real login startup or release publication. No Release app build, app installation, desktop run, commit or push.

## 2026-11-15 — Nix package and Home Manager documentation

Documented the release package, named settings and extraSettings, and Home Manager standalone or inside nix-darwin. This update changes documentation only.

- nix flake check --print-build-logs: passed on x86_64-linux; existing package and module check results were reused from the Nix store.
- Parsed all four Nix examples with their external arguments bound. Evaluated the standalone, extraSettings and Home Manager inside nix-darwin examples to their activation or system derivations using the locked inputs. No activation ran.
- nix fmt -- --check flake.nix nix/*.nix: passed.
- python3 scripts/tests/test_doc_links.py: passed, 11 tests.
- Earlier implementation checks evaluated all exported systems and passed all 35 Python test modules. The native test gate stopped at missing XcodeGen on Linux and did not pass. Native tests were not rerun for this documentation update.
- macOS signing, activation, wallpaper playback and extension registration remain unverified. The native app was not rebuilt or launched.

## 2026-11-16 — PR #218: preserve audio rollback after a save failure

- A failed audio activation followed by failed rollback persistence no longer splits the restored draft from the authoritative map or skips live cleanup and operation invalidation.
- Two real-actor regressions failed on unchanged production head 2d436018: audio stayed enabled immediately after rollback-save failure and after a subsequent failed Apply with a late audio report.
- Four new cases cover registration/response and demand failures, original plus persistence/cleanup errors, unchanged on-disk optimistic data, downstream callbacks, fresh/stale Apply tickets and multi-display cleanup.
- The complete focused selection passed 15 tests, retaining healthy initialize-once, ownership-read idempotence, earlier publication races and per-display failure isolation; no existing assertion was weakened.
- python3 scripts/check_rust.py passed: core 436, bridge 990, core integration 20 and shader 1098. Five desktop-window cases excluded; desktop/media/network opt-ins disabled.
- python3 scripts/build.py --renderer-only passed and regenerated unchanged public bridge bindings. No API schema, new UI literal, polling or per-frame work was introduced.
- python3 scripts/test.py passed 718 Python and 5108 native tests, with 70 native skips and two runtime warnings without source locations. An initial Python failure was caused by the harness placing TMPDIR inside the checkout; normal temporary-directory isolation fixed it without changing tests or production code.
- python3 scripts/check_renderer.py passed 3535 tests with seven optional skips; all 12 generated pixel cases and eight projects x two reload cycles passed. The timer benchmark is diagnostic, not energy evidence.
- A focused compile was interrupted with exit 143 during a device disconnect. Source/log/process inspection after reconnect confirmed no surviving run before retry; no interrupted or partial result was counted as passing.
- No Release app, installed-app restart, live capture/player, permission prompt, desktop or energy check. Source fingerprints remained unchanged across the final gates.

## 2026-11-16 — PR #218: resilient capture publication

- PR #218 follow-up: isolate per-display registration errors and verify actual capture ownership before skipping publication repair; no polling or per-frame work.
- The partial-registration regression failed before the fix because the second display retained no owner. Synchronization now attempts every handle and shared demand while preserving the first error.
- The independent-review between-writes schedule was reproduced in the real bridge actor with the worker held after capture registration but before its response write; the descriptor matched while ownership was absent.
- Publication now reads the capture controller through its existing serialized worker lane. Healthy registrations are not repeated; the read does not query permissions or start/restart hardware.
- Nine targeted Rust tests passed, including both new failure regressions, capture-lane read idempotence and the existing saved-audio initializes-once contract.
- `python3 scripts/check_rust.py` passed on the combined source: core 436, bridge 978, integration and shader suites all passed. Five desktop-window cases excluded; the primary-display sanity probe explicitly skipped with no active display; live media/network opt-ins off.
- `python3 scripts/build.py --renderer-only` passed. `python3 scripts/test.py`: 718 Python tests and 5,071 native tests passed, 70 native skips, zero failures; two runtime warnings plus compiler/linker warnings remain.
- `python3 scripts/check_renderer.py`: 3,530 tests passed, seven optional corpus/media skips; all 12 synthetic pixel cases and reload cycles passed. The earlier pipeline was deliberately stopped before the combined correction and is not final-source evidence.
- The combined pipeline survived a device disconnect; surviving processes and exact-source logs were checked before continuing. No duplicate suite was started. Heavy processes were confirmed absent before releasing the shared Mac slot.
- No Release app, live audio/player test, permission prompt, desktop action or energy measurement. Media replay remains driven by host reconciliation; automatic surface recovery without a snapshot waits for the next reconciliation trigger.

## 2026-11-16 — Issue #215: audio startup and media replay

- Issue #215: repair activation-time audio capture and replay system media to a replacement renderer on a retained display handle; no wallpaper-specific conditions or per-frame work.
- Both audio ordering regressions failed before the fix (capture left suspended; response/registration overwritten); the same-handle media replay regression also failed before comparing renderer load IDs.
- Targeted native media tests: 23 passed. Targeted bridge operation/audio/media tests: 168 passed, including the new media-instance consent and presentation test.
- `python3 scripts/check_rust.py` passed: core 436, bridge 975, integration and shader suites all passed. Five desktop-window tests excluded; live media/network opt-ins disabled.
- `python3 scripts/build.py --renderer-only` passed and regenerated Swift/FFI bindings from the changed bridge API.
- `python3 scripts/test.py` ran once as the final routine gate: 718 Python tests across 35 modules and 5,071 native tests passed; 70 native skips, no failures. Four main-thread runtime warnings had no source location; compiler/linker warnings also remain.
- `python3 scripts/check_renderer.py` passed: 3,530 tests, seven optional corpus/media skips; all 12 generated pixel cases and reload cycles passed.
- `we_reference.py capture/render/compare` used Wallpaper Engine frames for the reported item. Static before/after output was unchanged: MAD 32.90/33.68 and off48 25.5%/26.1% versus the two references. Existing scene-image differences remain; muted static captures do not verify live music or capture startup.
- The actual wallpaper rendered synthetic song/artist/cover input with 63 generated spectrum bars, nonzero audio response and zero script errors. Lifecycle regressions verify the host fixes without opening an audio device.
- No Release build, installed-app restart, live player, system audio capture, permission prompt or Mac desktop test. The VM was already running for another task and was returned to that task after capture.

## 2026-11-16 — Preserve native readiness across disabled-source normalization (#193)

- Normalize only disabled source fields consistently in partial-disable and prepared manifests; retain active absent-versus-empty semantics. Update the successful-input cache only after readiness is confirmed.
- Controlled red proof on 3ef3427c production files: both new service regressions failed, exposing a redundant saver publication and a restarted lock-screen wait after UUID recovery. The complete six-file prepared patch was preserved and restored byte-for-byte before fixed-source checks.
- python3 scripts/test.py --only LockScreenWallpaperServiceTests --only LockScreenContentSelectionTests: 98 passed, 0 failed, 0 skipped, covering both disable directions, withheld frames, monitor/cancelled refreshes, original timeout and explicit retry.
- python3 scripts/test.py: all Python modules passed; 5106 native tests passed, 0 failed, 70 opt-in tests skipped; two runtime warnings. No failed-gate retry was needed on the corrected source.
- Native work used the Captain-authorized exclusive Mac slot, released after completion. No renderer/Rust changes, Release build, desktop actions or feature-level energy measurement.

## 2026-11-16 — Disable native modes before initial readiness (#193)

- Published display mappings are retained separately from successful-readiness inputs. Either native mode can be disabled during initial activation without a current display UUID, while preserving the other selection and its outstanding first-frame deadline.
- python3 scripts/test.py --only LockScreenWallpaperServiceTests: 89 passed, 0 failed, 0 skipped; the two new cases withhold initial readiness and then remove the UUID before disabling each independent mode.
- python3 scripts/test.py: all Python modules passed; 5100 native tests passed, 0 failed, 70 opt-in tests skipped; two runtime warnings were reported.
- The native gate used the Captain-authorized serial Mac slot, which was released afterward. No renderer/Rust changes or gates; no desktop actions, Release build or installation. This gate predates the separate explicit-error acknowledgement correction.

## 2026-11-16 — Native source lifecycle and inactive preparation fixes (#193)

- Revision-scoped handled exits cannot rearm a stale PID; the existing live-survivor policy remains unchanged. Pending acquire replies survive renderer replacement and complete once for the current generation.
- Invisible existing surfaces defer source preparation until presentation resumes; explicit pending host acquires still receive their readiness frame. The source picker adopts the panel presentation locale.
- Focused service, acquire-reply/policy, presentation authority, registry and panel suites: 128 passed, 0 failed, 0 skipped.
- python3 scripts/test.py: all Python modules passed; 5098 native tests passed, 0 failed, 70 opt-in tests skipped; three main-thread runtime warnings were reported.
- Heavy verification was serialized through the Review PR Captain. No Rust/C++ changes; their gates were not rerun. Callback/policy tests model inactive start counts, not real CAContext delivery or energy use. Live desktop/visual behavior remains unverified; no Release build, install or desktop action.

## 2026-11-16 — Independent native wallpaper source failure isolation (#193)

- Export errors are isolated to the affected native mode; the healthy mode retains its system selection, automatic refreshes and sleeping-display mapping. The unavailable saved choice and error remain visible until it can recover.
- Both new service regressions failed before the fix, reproducing an unavailable lock source disabling a healthy saver and the inverse.
- python3 scripts/test.py --only LockScreenWallpaperServiceTests: 85 passed, 0 failed, 0 skipped, including startup, deletion, refresh, sleep and Retry recovery for both independent modes.
- python3 scripts/test.py: all Python modules passed; 5090 native tests passed, 0 failed, 70 opt-in tests skipped. Two runtime warnings were reported.
- Swift service and tests only; renderer and bridge unchanged from their passing checks. Live desktop transitions remain unverified; no Release build or installation.

## 2026-11-16 — Independent lock-screen and screen-saver wallpapers (#193)

- Added independent saved library choices with Same as desktop defaults, source-aware extension playback, and read-only native exports without changing desktop assignments.
- Focused bridge tests: 8 new independent-export cases and 18 existing activation/export cases passed; python3 scripts/build.py --renderer-only passed and regenerated bindings.
- Focused native settings/service checks: 114 passed; subsequent legacy-manifest, content-selection, diagnostics and GPU-energy checks: 109 passed.
- python3 scripts/test.py: final full gate passed, 5088 native tests passed, 0 failed, 70 opt-in tests skipped; all Python modules passed.
- The first full gate found a legacy-manifest compatibility regression (fixed with version-2 decoding) and a GPU-energy threshold failure; the unchanged energy test passed in isolation and in the final full gate without the renderer suite running concurrently.
- python3 scripts/check_rust.py --output artifacts/issue-193/rust: all four groups passed; five desktop-window cases excluded, desktop/media/network opt-ins disabled.
- python3 scripts/check_renderer.py: passed, 12 generated pooled/isolated comparisons matched, reload cycles passed; seven local-asset cases across five binaries skipped.
- Live desktop/lock/idle transitions, screenshots and UI automation were not authorized and remain unverified. No Release app build, install, commit or push.

## 2026-11-16 — Replaceable shared state in scene scripts

- Issue #216: allow a scene script to replace shared state so media visibility switches reach other scripts; no per-frame work added.
- The new generic shared-state regression failed before the fix; all three focused shared-state tests passed afterwards.
- Wallpaper Engine origin probe: mean pixel error 50.12 → 0.37; pixels differing by more than 48: 20.4% → 0.4% for both captures.
- Reported wallpaper with synthetic song/audio: media panel returned from x=-1200 to x=2000; all 63 cloned spectrum bars regained width, with nonzero heights in the injected tone bands.
- Reported wallpaper without media: reference mean error 8.14 → 7.46 and 3.79 → 3.11; unchanged background animation still prevents pixel identity.
- python3 scripts/test.py: 35 Python modules passed; 5070 native tests passed, 0 failed, 70 skipped; 3 runtime main-thread warnings.
- python3 scripts/check_rust.py: core, bridge, core integration and shader checks passed; five desktop-window cases excluded.
- python3 scripts/check_renderer.py: registered checks and generated pixel/reload probes passed; optional corpus/media/energy inputs skipped.
- Windows reference VM suspended after capture. Live player/audio capture unverified; #215 and #202 remain unresolved. No Release build or app restart.

## 2026-11-15 — Independent-display wallpaper volume and mute

Issue #213: optional per-wallpaper, per-display sound choices inherit existing wallpaper defaults until set; mirror settings and temporary playback rules are preserved.

- Regression proof: the previous implementation returned global volume 0.8 and unmuted instead of the left display choice 0.2 and muted. Seven focused Rust cases passed after the change.
- python3 scripts/build.py --renderer-only: passed; regenerated the Swift bindings through the build pipeline, including trailing-whitespace normalization.
- Targeted native display, wallpaper-settings and status-panel suites: 43 passed, no failures or skips.
- python3 scripts/check_rust.py: all checks passed; 2,523 tests in the printed summaries, with five explicitly excluded desktop-window cases and desktop/media/network opt-ins disabled.
- python3 scripts/check_renderer.py --skip-build: full rerun passed with 3,529 tests passed and seven asset-dependent checks skipped; all 12 synthetic scenes and 16 reload cycles passed. The initial run failed one NV12 readiness case, which passed in isolation and in the full rerun.
- python3 scripts/test.py: all 35 Python modules passed; 5,070 native tests passed, 0 failed, 70 skipped; one runtime warning. The initial full run timed out in an existing lock-screen readiness test; its isolated check and full rerun passed without source changes.
- Build-script, localization and Markdown-link checks and git diff --check passed. The app help is translated into all six shipped languages.
- No live multi-display sound or desktop interaction check, Release app build, installation or restart.

## 2026-11-15 — Retry native selection before a raced store write

Refs #198. This implements bounded pre-write retries; historical-Space scaling and main-actor work remain open.

- Regression proof: five new or updated race scenarios failed on the previous implementation.
- Targeted selection, service and shared-store suites: 187 passed; focused restoration and reload checks: 2 passed.
- python3 scripts/test.py: all 35 Python test modules passed; 5,069 native tests passed, 0 failed, 70 skipped; two runtime main-thread warnings.
- An earlier parallel gate timed out in the Workshop filter layout matrix. Serial diagnosis also exposed a poster assertion before publication finished; test-only fixes wait for publication, traverse the accessibility tree once and split the appearance matrix.
- git diff --check and scripts/tests/test_doc_links.py: passed.
- Synthetic stores and injected services only. No live wallpaper or lock-screen test, Release build, app installation or restart.

## 2026-11-15 — Installed wallpaper resolution and full tags (#205)

- Installed rows join cached public Workshop tags with local manifest facts, removing case-insensitive duplicates; metadata updates invalidate the row cache without creating update badges.
- The inspector shows local video dimensions including rotation, original packaged-image dimensions or a loose scene's fixed canvas; otherwise it uses Steam's resolution tag and omits unknown dimensions.
- Workshop details survive relaunch, remain available offline and are refreshed for a selected item when missing or day-old, independently of automatic update checks; update checks and downloads also populate the cache.
- Deletion, reinstall, selection changes and panel closure invalidate pending detail reads; edited manifests are remeasured on library refresh.
- Targeted native run: 63 passed, 0 failed; full gate also covered the subsequently added selection-cancellation case. Header checks covered six languages and both appearances in a 320-point column.
- python3 scripts/test.py: 35 Python modules passed; native 5,064 passed, 0 failed, 70 skipped (opt-in checks).
- Three runtime main-thread warnings came from VideoFormatSupportTests.testTheOpenedFilesAreKeyedByTheFileAndForgetAChangedOne, WebMOpeningTests.testAVp9FileOpensWithItsFormatSizeAndLength and AppUpdateTests.testSignatureCheckRefusesAnUnsignedOrAlteredCopy; no warning was attributed to the added tests.
- A read-only public Steam details request returned a 3840 x 2160 tag and all 10 tags for a scene, including Puppet Warp and Media Integration.
- git diff --check passed; 116 local documentation link targets exist. XcodeGen regenerated the project for the two new Swift files.
- No Release build or live desktop interaction; packed/automatic scenes and unreadable local formats depend on known Workshop resolution tags.

## 2026-11-15 — Workshop Application and Asset filters (#206)

- Application and Category → Asset are visible, independent checkboxes, excluded by default; Clear restores those defaults.
- Regression first: the previous implementation failed three targeted tests because the options were absent.
- Targeted filter, browser model and download-policy tests passed; the added offscreen layout case passed in all six shipped languages, both appearances and 760×560 / 1240×800 windows.
- python3 scripts/test.py: 35 Python modules passed; native tests 5,050 passed, 0 failed, 70 skipped (opt-in checks).
- One runtime warning came from AppUpdateTests.testSignatureCheckRefusesAnUnsignedOrAlteredCopy: a method was called on the main thread. No warning was attributed to the filter tests.
- Read-only anonymous Steam queries: Asset returned 30 tagged rows and a total of 1,290; Application returned no rows, so live Application results were not verified.
- git diff --check and 17 local link targets in the owning Workshop document passed.
- No desktop run or Release build; live visual interaction and Application search results remain unverified.

## 2026-11-14 — Continue playback after deleting wallpapers (#207)

- Deleting an active wallpaper now restores that display’s recent playable wallpaper or continues its playlist; batch exclusions, mirrors, failed trash moves and failed replacements are covered.
- Both initial deletion regressions failed before implementation. Targeted deletion, playlist, panel and display checks passed: 118 tests.
- First full run: 5047 native tests passed, 1 fixed-delay fullscreen-occlusion test failed, 70 skipped. The untouched baseline then passed 5032 native tests with 70 skipped; no occlusion code or test was changed.
- Final python3 scripts/test.py: all Python suites passed; 5048 native tests passed, 0 failed, 70 opt-in tests skipped.
- Three main-thread runtime warnings were attributed to existing video-decoder, video-format and update-signature tests; all passed.
- Deletion confirmation and playback-recovery errors are translated into all six app languages. No live desktop check or Release build.

## 2026-11-14 — Recover orphaned lock-screen selections (#204)

- Reproduced both regressions before the fix: startup skipped archived originals without a live journal, and a Desktop recovery error disabled an otherwise usable screen saver.
- Targeted LockScreenWallpaperTests and LockScreenWallpaperServiceTests: 157 passed; two additional recovery and startup integration regressions also passed.
- python3 scripts/test.py: all Python suites passed; 5032 native tests passed, 0 failed, 70 opt-in tests skipped.
- One native runtime warning came from AppUpdateTests.testSignatureCheckRefusesAnUnsignedOrAlteredCopy; no test failed.
- Recovery preserves manual and foreign selections, journals a verified system-image fallback before writing, and runs the orphan scan only during recovery.
- No live lock-screen or screen-saver run and no Release build; the reporter’s exact system wallpaper store was not included in the diagnostics.

## 2026-11-14 — Compact pixiv pages after filtering

- Matching works are deduplicated and paginated after filtering; rankings report exact matching totals and searches refill on demand with lookahead.
- Targeted pixiv store and panel regression run: 84 passed, 0 failed, 0 skipped.
- `python3 scripts/test.py`: exit 0; all Python script modules passed; native tests: 4,933 passed, 0 failed, 70 skipped.
- Seven new pagination cases cover cross-page refill, cached refiltering, search lookahead, retry, duplicates, empty ratings, in-flight filter changes and a fully filtered tail.
- Opt-in media, live-network and snapshot checks remained skipped. Two runtime main-thread warnings were reported by the full suite.
- Live pixiv and desktop presentation were not checked; no desktop control, Release build, installation or restart was performed.

## 2026-11-14 — Shared wallpaper-store coordination (issue 199)

- Implemented a shared FIFO transaction queue for native selection and desktop posters, with bounded verified WallpaperAgent turnover and selection readback.
- Recovery retries preserve unrelated fields and reject foreign selections; cancelled writes and restarts remain admission barriers; both journals survive unconfirmed restoration.
- Poster acknowledgements drain as a batch; native takeover and quit cancel and drain queued poster work before changing ownership.
- python3 scripts/build.py --renderer-only — passed; prepared the missing test-link dependency and regenerated bindings; no renderer source changes.
- Targeted native run across coordinator, lock-screen, desktop, panel-settings and native-video host tests — 436 passed, 0 failed, 0 skipped.
- python3 scripts/test.py — passed all Python modules; native gate: 5017 passed, 0 failed, 70 skipped of 5087.
- Three runtime main-thread warnings came from VideoFormatSupportTests, AppUpdateTests and WebMFilteredVideoSinkTests; compiler warnings remain in existing code.
- Documentation links and git diff --check passed. Live desktop/WallpaperAgent behavior was not exercised; no desktop authorization, Release build, install, commit or push.
- Removed this task’s disposable test result bundles and renderer-build logs after recording the verdicts; retained compiled build outputs.

## 2026-11-13 — Sign-in window hosts and sign-outs the keychain resists

Security report on the Steam/pixiv sign-in (allowlist for the Steam sign-in window; Steam Community and pixiv sign-out emptying a keychain item another build saved, failing only when the session stays). The report's third finding, memory corruption in `SteamCMDRuntimeService.fingerprint` `readlinkat`, was not reproduced: SIL shows `&link` passing the element buffer (`_convertMutableArrayToPointerArgument<UInt8, UnsafeMutablePointer<Int8>>`), and the same pattern ran clean under AddressSanitizer with a 1022-byte target; the code is unchanged.

- `python3 scripts/test.py --only` WebSignInPolicyTests, KeychainGenericPasswordTests, SteamWebSessionTests, WorkshopSourceTests, PixivStoreTests, PanelWorkshopSubscriptionsTests, NativeWorkshopDownloadTests, PanelPixivActionsTests, PanelDownloadActionsTests — 143 passed
- `python3 scripts/test.py` — first run 4980 passed, 1 failed (`ScreenSaverWebSurfaceTests` frame rate 8.7 < 14 under load; 16/16 alone); rerun 4981 passed, 0 failed, 70 skipped
- Not checked: a live Steam or pixiv sign-in and sign-out against the allowlist, and macOS's real answer to emptying another build's item (modelled by `MemoryKeychain`)

## 2026-11-13 — Keep scenes through empty active-display reports

- Issue #196: build each refresh plan from one CoreGraphics report and its captured main-display flag. An empty active list skips reconciliation, retains scenes/assignments/handles and logs once; actual read errors still propagate.
- Two new empty-report regressions failed before the fix, including loss of the secondary scene. Five added regressions cover empty reports, return/disconnect behavior, preserved paused state and renderer identity, coherent primary selection, bounded diagnostics and error propagation.
- Targeted wallpaper-core display tests: 138 passed. `python3 scripts/check_rust.py --output artifacts/issue-196/rust`: all checks passed; Core 436 and Bridge 962 library tests passed, as did all six integration targets and Shader checks. Five real-desktop cases were explicitly excluded and the opt-in window gate remained disabled.
- `python3 scripts/check_renderer.py`: exit 0; 110 executable/probe statuses succeeded, 12 synthetic pooled/isolated comparisons passed and reload cycles passed. GPU and realtime checks ran; the timer diagnostic was collected.
- Renderer coverage gaps: seven optional local video, particle, wallpaper, energy and corpus cases skipped; four pre-existing corpus/benchmark/worker cases remained disabled.
- `python3 scripts/test.py --only DisplayRefreshCoalescerTests --only SystemWakeRevalidatorTests --only WallpaperPresentationPolicyTests`: 96 passed, 0 failed, 0 skipped.
- `python3 scripts/test.py`: all 35 Python modules passed; 4,971 native tests passed, 0 failed, 70 skipped of 5,041. Skips require opt-in media, live Steam/network, reference jobs or snapshots.
- The full native run reported main-thread warnings in unchanged VideoFormatSupportTests.testTheOpenedFilesAreKeyedByTheFileAndForgetAChangedOne and AppUpdateTests.testSignatureCheckRefusesAnUnsignedOrAlteredCopy; both passed. Documentation links and git diff --check passed.
- No real lock/sleep/multi-display wake cycle or wallpaper reference comparison was performed. No Release app was built, installed or restarted.

## 2026-11-13 — Keep settings searches responsive

- Issue #201: retain the settings result view while typing, build result sections lazily, and reset scrolling explicitly; entering/leaving search resets only the list layout.
- Baseline production source d82c4249: refining wallp through wallpaper and back caused 32 additional system-reading refreshes across eight edits. The regression now passes with no additional refreshes.
- Same offscreen Debug fixture, 760 x 560 points, eight query edits: mean update time 315.52 ms before, 45.75 ms after; maximum 341.32 ms before, 47.01 ms after. Each sample includes a fixed 30 ms settle wait; this is not a live keyboard-latency or Release benchmark. Search calculation remained about 3.1 ms.
- `python3 scripts/test.py --only SettingsSearchRenderingTests --only SettingsSearchTests --only SettingsSearchOfferTests --only DisplaysSettingsSearchTests --only SettingsSectionsRenderTests/testSearchResultsOfTheSixPagesLayOutInTheNarrowColumn --only SettingsWindowRenderTests/testEverySectionFitsTheSmallestWindowAtEveryHeightWhileMovingBetweenSections`: 30 passed, 0 failed, 0 skipped.
- `python3 scripts/test.py`: all 35 Python modules passed; 4,971 native tests passed, 0 failed, 70 skipped of 5,041.
- Skipped checks require opt-in media, live Steam/network, web reference jobs or panel snapshot output. Two main-thread runtime warnings came from unchanged LockScreenWebMPlayerTests.testAFailureTheClipHadBeforeAHandlerWasSetIsHeldAndDeliveredOnce and AppUpdateTests.testSignatureCheckRefusesAnUnsignedOrAlteredCopy; both passed.
- `git diff --check`, `python3 scripts/tests/test_doc_links.py`, and `python3 scripts/tests/test_panel_lazy_lists.py`: passed. XcodeGen registered the new render-test file.
- No real desktop interaction or screenshots; windows stayed unordered. No Release app was built, installed or restarted.

## 2026-11-13 — Preserve desktop originals after native restoration failures

- Issue #197: keep poster synchronization suspended until native restoration succeeds; reject native desktop selections when recording poster originals and preserve the existing recovery journal.
- Regression run on the previous implementation: 4 expected failures and 1 passing control across the five selected desktop/lock-screen tests.
- `python3 scripts/test.py --only DesktopWallpaperTests --only LockScreenWallpaperServiceTests --only LockScreenWallpaperTests`: 252 passed, 0 failed, 0 skipped.
- `python3 scripts/test.py`: all 35 Python modules passed; 4,967 native tests passed, 0 failed, 70 skipped of 5,037.
- Skipped checks require opt-in media, live Steam/network, web reference jobs or panel snapshot output.
- The full native run reported main-thread warnings in unchanged AppUpdateTests.testSignatureCheckRefusesAnUnsignedOrAlteredCopy and WebMOpeningTests.testAVp9FileOpensWithItsFormatSizeAndLength; both passed. The targeted run reported no runtime warnings.
- `git diff --check` and `python3 scripts/tests/test_doc_links.py`: passed.
- No live desktop/lock-screen/quit cycle was performed; no Release app was built, installed or restarted. Existing incorrectly recorded still-image originals are not migrated from the lock-screen journal; shared WallpaperAgent write/reload coordination remains #199.

## 2026-11-13 — Covered-desktop sound: PR 194 review and reconnect fix

- Four reconnect regressions failed before the fix, covering retained pauses and refused resumes for Mute and Reduce volume.
- Targeted playback, preference, backup and panel checks: 169 passed, 0 failed, 0 skipped; no runtime warnings.
- python3 scripts/test.py on main ef6c85c5 plus the final PR source: all 35 Python modules passed; 4,963 native passed, 0 failed, 70 skipped of 5,033 (Xcode 27.2).
- The integration run used temporary test-home and path-backed preference-suite overrides to isolate the installed app.
- Skipped: opt-in media, live Steam, reference rendering and panel snapshots. Two main-thread warnings came from unchanged VideoFormatSupportTests and AppUpdateTests cases.
- Real coverage probes, audible output and narrow-window presentation were not exercised. No Release build, installation or desktop run.

## 2026-11-13 — Project triage and grouped GitHub Actions updates

- Project triage maintains area and lifecycle labels from GitHub closing links, current-head reviews, CI, mergeability and DCO trailers; Dependabot groups weekly GitHub Actions updates.
- `python3 scripts/tests/test_project_triage.py` — 24 behavior tests passed; no network or writes in tests.
- `actionlint .github/workflows/project-triage.yml`, Dependabot YAML parse and Markdown link checks — passed.
- `python3 scripts/project_triage.py --repo MMFoundation/WallpaperMachine --apply` — reconciled 11 live items; DCO statuses and PR area labels read back. PR #194 has five unsigned commits; PR #195 has eight signed-off commits.
- `python3 scripts/test.py` — exit 0 after documented Debug-product xattr cleanup; 35 Python modules passed; native 4,926 passed, 0 failed, 70 skipped, two runtime warnings.
- The native gate used an isolated app home and preferences. Opt-in tests remained skipped; no Release build or interactive desktop validation was performed.
- The workflows are not deployed yet: continuous triage and Dependabot require the configuration on the default branch. No commit, push, workflow installation or required-check rule was performed.

## 2026-11-13 — Audio capture startup timeout recovery

Core Audio start receive timeouts now stop and release the uncertain session before one fresh attempt; cleanup failures block replacement. Native status stays typed, and permission advice is limited to authorization errors.

- Injected AudioDeviceStart status 268451843: the new recovery regression failed before the fix (one attempt instead of two). After the fix, targeted cargo tests passed: 60 core audio and 32 audio-worker tests.
- `python3 scripts/check_rust.py --output artifacts/audio-startup/rust` — exit 0 across core, bridge, integration and shader checks; five desktop-window tests excluded, desktop/media/network opt-ins disabled, primary-display probe skipped without an active display.
- `python3 scripts/build.py --renderer-only` — exit 0; renderer library rebuilt and Swift bindings regenerated. No Release app build.
- `python3 scripts/test.py` — exit 65: Python checks passed; native results were 4,925 passed, 1 failed, 70 skipped. InspectorRenderTests/testTheFooterNeverCoversTheRowWhoseEditBringsItIn failed because the footer covered Show the clock; the same targeted test also failed alone. Its fixture uses a test bridge, not native audio capture.
- `python3 scripts/check_renderer.py` — initial build interrupted by a killed backdrop_geometry_test discovery process; rebuilding that target succeeded. The subsequent full run and a final --skip-build run both exited 1 because backdrop_scene_test was killed (signal 9); all other registered binaries returned 0.
- Renderer runs exercised GPU and realtime checks, twelve generated pooled/isolated image comparisons and eight reload projects twice, all successful. Seven local asset/corpus cases were skipped; authored wallpaper compatibility remains unverified.
- Live system audio capture, permission prompts, device changes and desktop behavior were not exercised. No app was installed, launched or restarted. Full native and renderer gates remain blocked by the failures above.

## 2026-11-12 — Gate run on a Mac for the covered-desktop sound choices (#192)

Run on an M4 Mac mini with macOS 27.2 and Xcode 27.2 (27B52) through DEVELOPER_DIR; build.md asks for Xcode 26 and the Test workflow uses macos-26 runners, which this run did not use. Commit d1d5d4e2, with no changes needed.

- `python3 scripts/build.py` (full, Debug) — exit 0
- `python3 scripts/test.py --only` PlaybackPolicyCompositionTests, WallpaperPresentationPolicyTests, PlaybackPreferencesTests, WallpaperBackupTests, OtherAudioVolumeSettingsTests, SettingsSectionsLocalizationTests, PanelSettingsValuesTests, SettingsSectionsRenderTests, SettingsWindowRenderTests — exit 0; 175 passed, 0 failed, 0 skipped
- `python3 scripts/test.py` — exit 0; 34 script test modules OK; 4936 passed, 0 failed, 70 skipped of 5006; 2 runtime warnings in the result bundle not examined
- Not checked: a Release build, the four-segment Quick Settings module in each language, real coverage-probe occlusion and audible output; the five translations are machine-written
- Found in passing, not caused by this change: `AppUpdateTests` builds `AppUpdateStore` without `defaults:`, and the gate wrote `WallpaperMachine.updates.lastAttempt` into the installed app's preferences

## 2026-11-12 — Mute or Reduce volume when windows cover the desktop (#192)

Written on a Linux host without Xcode or Swift: nothing native was compiled or run.

- `python3 scripts/test.py --python-only` — exit 0; 34 script test files OK, including `test_localization_catalogs.py` and `test_panel_localization.py` for the three new catalog keys in pt-BR, ko, ja, zh-Hans and zh-Hant
- `python3 scripts/test.py` (XcodeGen and the native unit tests) — not run: no macOS host. New and changed tests in `PlaybackPolicyCompositionTests`, `PlaybackPreferencesTests`, `WallpaperBackupTests`, `OtherAudioVolumeSettingsTests` and `SettingsSectionsLocalizationTests` have not been compiled
- Release build — not run
- Gaps: real coverage-probe occlusion and audible output not checked; the four-segment Quick Settings module not checked visually in any language; translations are machine-written and want a native review

## 2026-11-12 — Desktop widgets workspace: canvas, tabbed inspector, handles, ready-made widgets

- Settings › Desktop Widgets without a search is now a workspace (large canvas, layers, inspector with Content/Text/Style/Position tabs); search still lists every row.
- Canvas: corner handles resize, a knob turns (15° snap, Command free, double click upright), arrow keys nudge, context menu; preview frame raised to 2048 px.
- Ready-made widgets (11 presets, groups laid out by measured size) via a popover and the empty inspector; style swatches replace the Apply Style menu.
- python3 scripts/test.py --only WidgetsSettingsTests: 16 passed (new: handles/nudge, presets layout and limit, inspector tabs, workspace layout at 460/980/1400 in en and ja for every tab).
- python3 scripts/test.py: 4924 passed, 0 failed, 70 skipped.
- Offscreen renders (testSnapshotsOnRequest with TEST_RUNNER_WALLPAPER_MACHINE_WIDGET_SNAPSHOTS) checked by eye in English, dark: empty, each tab, turning, narrow, search.
- Not checked: the live app (no Release build, no desktop run); pointer cursors, real drags and the popover on screen; other languages' renders; light appearance.

## 2026-11-12 — Desktop widgets introduction after an update

A window that introduces desktop widgets once to people updating from 1.10.0 or older, opening Settings › Desktop Widgets.

- `python3 scripts/test.py --only FeatureIntroductionTests --only FeatureIntroWindowTests --only ActivationPolicyRuleTests` — passed
- `python3 scripts/test.py` — exit 0; 4990 tests: 4921 passed, 69 skipped
- Offscreen renders of the window (`FeatureIntroWindowTests.testSnapshotsOnRequest`, `WALLPAPER_MACHINE_FEATURE_INTRO_SNAPSHOTS`) checked by eye in en, zh-Hans, zh-Hant, ja, ko and pt-BR, light and dark
- Gap: not opened on the desktop; the launch path (window over the panel, Set Up opening Settings › Desktop Widgets, the Dock icon) was not exercised in a running app

## 2026-11-12 — Desktop widget fonts, effects and clock options

Installed font families, italic, letter spacing, line height and case; gradient fill, accent colour, outline, glow, a configurable shadow, a background plate and rotation; style presets; clock leading zero, AM/PM and stacked layout; clock-face dial marks, numbers and ring. Rebased onto the layers and snapping change (05e13ded); the preview's frame, snapping and the Center buttons use the turned box of a rotated widget.

- `python3 scripts/test.py` on the rebased tree — exit 0; 4979 tests: 4911 passed, 68 skipped
- Offscreen renders of each style preset, a stacked clock, an italic installed family, a turned outlined date, numbered and ticked clock faces, an accented calendar and a gradient with glow, drawn by DesktopWidgetView into PNGs by a throwaway test (not committed) and inspected
- Not checked: widgets on a real desktop, over moving wallpapers and across Spaces; snapping a rotated widget by hand

## 2026-11-12 — Desktop widgets: layers list, snapping guides, Center buttons

- python3 scripts/test.py: Python stage passed; native 4906 passed, 0 failed, 68 skipped.
- Targeted: WidgetsSettingsTests, DesktopWidgetSnappingTests, DesktopWidgetTests, DesktopWidgetControllerTests, SettingsSectionsLocalizationTests passed.
- Covered: layer order (add in front, move, refused stale drop, duplicate), window stacking, preview stacking, snap lines and guides, drag snap on the display and Command bypass, Center buttons for a left-aligned text.
- Gap: the panel and the desktop windows were not looked at; drag-and-drop of list rows, the guides' look over real wallpapers and window stacking on a real desktop are unchecked by hand.
- App not rebuilt.

## 2026-11-12 — Menu bar energy use (issue 188)

- Added Settings → General → Show energy use in the menu bar (off by default) and an Energy use row in the menu bar panel, both from one MenuBarEnergyMeter (5 s for the figure, 2 s with the panel open, nothing while unattended).
- Targeted: python3 scripts/test.py --only MenuBarEnergyMeterTests --only EnergyReadoutTests --only StatusPanelControllerTests --only StatusPanelRenderTests --only WallpaperPresentationPolicyTests --only SettingsSectionsRenderTests --only EnergyUsageMonitorTests --only WallpaperBackupTests: 155 passed.
- Gate: python3 scripts/test.py: 4897 passed, 0 failed, 68 skipped.
- Not checked: the status item drawn in the real menu bar (no desktop run, no Release build); the figure's width beside other menu bar items.

## 2026-11-12 — Integrate Steam sign-in retry recovery

- Integrated the fix from fix/steam-sign-in-retry-186 onto current main; removed an obsolete sign-in-only assertion and documentation after that API was removed.
- `python3 scripts/test.py --only PanelDownloadActionsTests --only DownloadDialogResolutionTests --only DownloaderFailureOutputTests`: 42 passed, 0 failed, 0 skipped.
- Initial full gate: 4888 passed, 1 failed, 68 skipped; the welcome accessibility regression also failed on unchanged main. Fixed separately in a1f9824.
- `python3 scripts/test.py --only WelcomeRenderTests --only FirstRunModelTests --only PanelDownloadActionsTests`: 59 passed, 0 failed, 0 skipped.
- `python3 scripts/test.py` after the welcome fix: Python checks passed; 4889 native tests passed, 0 failed, 68 opt-in media/network/reference checks skipped.
- Steam timeout/password rejection, corrected-account retry, QR recovery through import, an existing QR session, and normal transfer retries were exercised with offline fakes.
- Live Steam sign-in, the reporter’s network/account, desktop interaction and VoiceOver remain unverified. No Release build or renderer changes.

## 2026-11-12 — Control panel UI critique fixes (ws1-ws7) on claude/ui-critique-fixes

- Scope: 34 local commits over main 54227ed3: Apply/Play symbols and wording, Workshop inspector Apply and Command-Return, staged-edit footer and Not applied marks (Rust bridge staged flags), collapsible display cards, welcome Skip setup and the delayed support prompt, P3 polish, and the panel type scale, shared buttons, scrims, tile marks and design-token lint.
- python3 scripts/test.py on the final tree: 4887 passed, 0 failed, 68 skipped; script tests incl. test_panel_design_tokens, catalogs and doc links OK. Each workstream also passed the full gate before its commits.
- Known flake seen once under full-gate load: WebWallpaperPageTests.testRefusedOrReplacedNavigationDoesNotFailTheWallpaper (10 s WebKit deadline) in ws3's first run; the rerun passed. Not caused by this branch.
- python3 scripts/check_rust.py after the bridge change: core 429, bridge 961, shader 958 and core-integration passed, 0 failed; desktop-window tests excluded (need an authorized desktop run). No Rust or bridge change since.
- python3 scripts/check_renderer.py on the final tree: exit 0; 12 generated scenes pixel-equal pooled vs isolated, 0 reload cycles; 19 local-corpus and energy checks skipped (no corpus or opt-ins), so asset coverage is skipped, not passed.
- Not rendered: no Release build, no app launch, no screenshots. Unverified by eye: paused vs waiting rings, scrim strengths, the new markHeart pink and the library mark's contrast, the translucent secondary fill in dark mode, the View menu titles, the welcome Skip setup and Escape routing.
- Not covered by tests: whether a click (not a key) focuses a tile and makes its ring show the cancel mark instead of the percentage; pixiv Command-Return wiring (manual smoke only); the scope bar's middle tier; translations without native-speaker review.

## 2026-11-11 — Feeling good? offers Sponsor on Open Collective; README lists Open Collective sponsors

The support prompt's second choice opens MMFoundation's Open Collective (approved by Open Source Collective on 2026-11-11) instead of the website's pricing page, with new strings in every shipped language; the four READMEs gain a sponsors block drawn by Open Collective.

- `python3 scripts/build.py --renderer-only` — OK; the checkout's `libwallpaper_bridge.a` predated main's Steam QR sign-in bridge, so the first targeted build failed to link
- `xattr -cr build/Build/Products/Debug` — cleared after the extension's CodeSign refused Finder/File Provider attributes (docs/build.md)
- `python3 scripts/test.py --only SupportPromptPresenterTests --only PanelSupportPromptTests --only PanelPerformanceDataTests --only ExternalLinkTests` — 32 passed; `--only PanelSharingTests` — 5 passed
- `python3 scripts/test.py` — exit 0: every Python suite, XcodeGen, and 4,843 native tests passed, 0 failed, 68 skipped of 4,911 (two main-thread API runtime warnings)
- Not checked: the sheet's longer row in six languages on screen (no desktop run, no Release build); the README block through GitHub's image proxy (rendered with GitHub's Markdown API, images loaded from Open Collective directly)

## 2026-11-11 — Wallpaper-switch teardown and lock-screen recovery (issue 184)

- `python3 scripts/test.py` in an isolated HEAD checkout plus this patch: 687 Python tests passed; native gate 4,741 passed, 66 skipped, zero failures. The shared checkout was blocked by its pre-existing missing `CLAUDE.md`; an earlier targeted build also encountered concurrent desktop-widget API edits.
- Native result: one main-thread runtime warning, attributed by the detailed xcresult issue to `AppUpdateTests.testSignatureCheckRefusesAnUnsignedOrAlteredCopy()`; no source location.
- `scripts/check_renderer.py` entry point with its output redirected to the task directory: 3,520 passed, seven local-asset/opt-in tests skipped; all 12 generated image comparisons and eight projects with two reload cycles passed. GPU and cadence checks ran; timer diagnostics were collected.
- `python3 scripts/check_rust.py`: all four groups passed (2,499 tests); five desktop-window cases were explicitly excluded, and desktop/media/network opt-ins remained disabled.
- The retiring-renderer acknowledgement regression and the pending-Metal-command release regression failed before their respective fixes and passed afterwards. Interrupted refreshes and genuine repeated renderer exits remain covered.
- No live desktop run, Wallpaper Engine comparison, or Release app build. The exact Apple Metal HUD crash on the reported macOS build remains unverified; tests cover the identified teardown and acknowledgement races.

## 2026-11-11 — Review fixes for the Steam QR sign-in and native downloads

Addresses the PR review: CM logon cleanup, endpoint fallback and cancellation; HTTPS-only content servers with failover promotion; Workshop app check; free-space check from the manifest size; QR actions through PanelController and cancelled when the dialog closes; localized native failure messages.

- `python3 scripts/test.py` — 4839 tests: 4767 passed, 70 skipped, 2 failed: WebWallpaperErrorStackTests/testStacksReadAsV8WritesThem and WebWallpaperWindowCompositionTests/testPreservingLiveSurfacesLeavesOtherWindowPoliciesIntact, both failing the same way on main on this Mac
- `python3 scripts/test.py --only SteamCMConnectionTests SteamContentClientTests NativeWorkshopDownloadTests SteamQRSignInTests SteamKeyValuesTests WorkshopStoreTests DownloadQueueTests` — 58 passed, including 10 new tests (logon cleanup, endpoint fallback, cancellation, wrong app, free space, server promotion, HTTPS-only servers, joined logon failure, message mapping)
- `python3 -m unittest scripts.tests.test_localization_catalogs scripts.tests.test_panel_localization` — 17 passed
- Not covered: live Steam and the UI were not rerun after these fixes

## 2026-11-11 — Desktop widgets: seven more kinds

- Added Text, Countdown, Greeting, Battery, Sunrise and sunset, Analog clock and Month calendar widgets; clocks and dates gained Time zone and Label, dates gained month-year, week and day-of-year styles and other calendars.
- python3 scripts/test.py --only DesktopWidgetTests --only DesktopWidgetControllerTests --only WidgetsSettingsTests --only LowBatteryTests --only SettingsSectionsLocalizationTests: 49 passed.
- python3 scripts/test.py: 4779 passed, 66 skipped, 0 failed (run with CLAUDE.md restored temporarily; the working tree has it deleted, which fails test_doc_links).
- Not checked: how the clock face, month grid and multi-line text look on a real desktop; no Release build.

## 2026-11-11 — Desktop widgets

Clocks and dates drawn on the desktop over any wallpaper (Settings › Desktop Widgets); see [desktop widgets](../../features/desktop-widgets.md).

- `python3 scripts/build.py --renderer-only` — OK; the renderer library was stale against the committed bindings (`set_audio_gain`), rebuilt so the app links
- `python3 scripts/test.py --only DesktopWidgetTests --only DesktopWidgetControllerTests --only WidgetsSettingsTests` (plus the Settings search, localization and window render classes) — 45 passed
- `python3 scripts/test.py` — exit 0; Python stage OK; 4831 native tests: 4765 passed, 66 skipped, 0 failed
- The Settings page was drawn off screen in light and dark and checked by eye; the Arrange picture matches the desktop geometry
- Not checked: widget windows on a real desktop (over scene, video and web wallpapers, across Spaces, with the notch strip, after sleep); no desktop run was authorized. No Release build

## 2026-11-11 — Reduce volume while another app plays sound (issue 182)

Adds Reduce volume beside Mute under When another app plays sound, with a Reduce volume to slider (0% to 100%, default 30%). The bridge gains a transient audio gain (set_audio_gain) multiplied into each saved volume for scenes, web pages and native video; no saved volume is rewritten.

- `python3 scripts/build.py --renderer-only` — exit 0; renderer built and Swift bindings regenerated (one added call, `setAudioGain`).
- `python3 scripts/check_rust.py` — exit 0; 2,499 passing tests (core 429, bridge 956, core-integration 20, shader 1,094), 0 failed. Five desktop-window tests explicitly excluded; desktop/media/network opt-ins disabled.
- New bridge tests: the gain scales an open scene's volume live and restores the saved one, a volume or a mirror's volume changed meanwhile is saved whole and played reduced, a wallpaper applied meanwhile starts reduced, web and native-video descriptors carry the product, a display refresh does not reload a turned-down scene, and a gain outside 0 to 1 is refused.
- `python3 scripts/check_renderer.py` — exit 0; all 12 generated scenes matched between pooled and isolated runs; seven local-asset-dependent cases skipped.
- `python3 scripts/test.py` — exit 0: all 32 Python suites, XcodeGen, and 4,739 native tests passed, 0 failed, 66 skipped of 4,805, the skip count of the gate runs logged before it (opt-in media, live Steam and reference jobs). An earlier targeted run failed in CodeSign on build-product extended attributes; `xattr -cr build/Build/Products/Debug`, as [build](../../build.md#troubleshooting) says, cleared it.
- Three runtime warnings, all the known main-thread one (a method that should not be called on the main thread); none was traced to this change.
- New native tests cover the level preference (default, range, corrupt values, reset, one change posted), its backup validation, the policy's gain channel (only while other sound plays and Reduce volume is chosen, a new level delivered while the rule holds, mute still silences, refused delivery retried, teardown restores) and the panel row (offered beside Mute, shown only while chosen, out-of-range refused).
- Not checked: the lower volume was not heard on a real output, and the slider was not operated in the running app; no desktop automation and no Release build. A [manual smoke](../manual-smoke.md#audio-responsiveness) item covers both.

## 2026-11-11 — Workshop inspector removal (#183)

- Added Move to Trash for installed Workshop items using the existing confirmed library removal action; collections remain open-only.
- Reused the existing label and translations in all shipped app languages; documented removal in workshop-downloads.md.
- python3 scripts/test.py --only WorkshopInspectorTests: 13 passed.
- Initial full gate blocked by the pre-existing deleted CLAUDE.md documentation link; temporarily restored its relative symlink for validation.
- Parallel full gate: 4722 passed, 5 timing/session failures, 66 skipped.
- python3 scripts/test.py --serial: 4727 passed, 0 failed, 66 skipped; one runtime warning.
- Opt-in media/network and desktop UI checks were not run; visual behavior was not manually checked.

## 2026-11-10 — Steam QR-code sign-in and native Workshop downloads

Downloads signed in with a QR code run through the app's own Steam client (App/Services/Steam/) instead of SteamCMD; the Rust bridge unpacks depot content (decompress_steam_content).

- `python3 scripts/test.py` — 4830 tests: 4759 passed, 70 skipped, 1 failed: WebWallpaperErrorStackTests/testStacksReadAsV8WritesThem, which fails the same way on main without this change
- `python3 scripts/check_rust.py` — passed; `cargo test -p wallpaper-bridge steam_content` — 3 passed (zstd, VZip LZMA, zip stored/deflated, CRC and truncation)
- `python3 scripts/test.py --only Steam…Tests NativeWorkshopDownloadTests` — 23 passed against a scripted Steam: QR flow, logon, Multi routing, manifests, chunks, unsafe paths, PICS, queue import, shared connection, refused token
- `WALLPAPER_MACHINE_NETWORK_TESTS=1 WALLPAPER_MACHINE_STEAM_TOKEN_FILE=… python3 scripts/test.py --only SteamNativeLiveTests` — 2 passed against live Steam (QR session; logon with a QR token and download of Workshop item 3521337568); the later depot-431961 chunk check was not run live
- Manual Debug-build run: QR sign-in from the panel, 8 Workshop items and the shared scene assets downloaded and imported natively; the log shows no SteamCMD run and no staging left behind
- Not covered: welcome guide has no QR option yet; no free-space check before the ~800 MB scene depot; native jobs restart from zero after a pause

## 2026-11-10 — Library tile menu, drop to import, keyboard and batch favorites; service fixes

Installed gains a right-click menu on tiles (the inspector's More actions list, shared as WallpaperActionItems), files dropped on the page import, Command-Delete and Command-Return on the grid, File › Import… and Refresh Library, and a favorite tool for the ticked selection. The same change fixes six service defects (unreadable saved entries no longer erase their neighbours; an automatic command replacing a queued rule or Focus change no longer marks it handled; a day and night display keeps a manual choice across a relaunch; a shuffle round ends without a wallpaper that keeps failing; a stale Steam request no longer signs out a newer session; equal day and night start times are refused), adds feedback where actions were silent, and gathers the renderer's leftover material constants into one log line per scene.

- `python3 scripts/test.py` — exit 0; 4789 tests: 4723 passed, 0 failed, 66 skipped (the first run failed two tests that asserted the old batch-limit error; both were updated and the gate rerun)
- `python3 scripts/check_renderer.py` — exit 0; generated scenes pixel-equal pooled and isolated, 0 reload-cycle diagnostics; the local-corpus tests (particle corpus, local projects through the native backend, poster pictures, energy, corpus stamps, a local clip) skipped: no corpus configured
- New unit tests: PreservedJSONTests; unreadable entries in WallpaperAutomationStoreTests, PlaylistStoreTests, WallpaperCollectionStoreTests and PlaybackPreferencesTests; queue outcomes in UserCommandQueueTests; a Focus change replaced by a reload in WallpaperAutomationSchedulerTests; relaunch and shuffle rounds in PlaylistSchedulerTests; the Steam session in WorkshopSourceTests
- New panel tests: add-to-playlist and refresh notices, the unreadable-library state, the failed-still mark (offscreen render), drop import, the favorite tool, Command-Delete and Command-Return on the hosted grid, equal start times, preset and batch-limit refusals
- Renderer: two gtest cases for UnmatchedConstantTally in material_constant_behavior_test; no frame output changed, so no Wallpaper Engine reference comparison was made
- Not exercised: the tile's context menu, the drop outline and a real Finder drag, and the File menu items with their shortcuts in a real window. They need desktop control, which was not authorized; the menu's item rules are InspectorPolicy's existing tests, and the drop and menu actions are covered through the model
- Not rebuilt: no Release build was made, so the delivered app does not contain these changes
- Runtime warnings in the result bundle (2, main-thread call) come from AppUpdateTests and WebMOpeningTests, which this change does not touch

## 2026-11-09 — Web wallpaper submitted background for Stage Manager

- The desktop web container now submits one opaque black 1×1 Metal frame per backing layer and retains it through resize and page suspension, with no recurring GPU submission or rendering loop. The bounded allocation trade-off was approved; battery impact was not measured.
- On the Dell display, the user reported that a submitted surface kept Belle smooth, removing it or replacing it with an empty Metal queue brought the freeze back, and using the submitted surface as the existing black background looked normal and stayed smooth.
- The earlier tag-only Release candidate and native backing-flattening override failed the visible Stage Manager check. The override is removed; the existing transition tag remains alongside the submitted background.
- `python3 scripts/test.py --only WebWallpaperWindowCompositionTests` — before the Metal implementation, 3 passed and 2 new regressions failed; final run: 7 passed, 0 failed, 0 skipped. Coverage includes a real submitted frame, resize, suspension/resume and the no-Metal fallback.
- `python3 scripts/test.py` — passed: Python checks and XcodeGen succeeded; native suite: 4,698 passed, 0 failed, 66 skipped. Three unrelated runtime warnings concerned main-thread use in video and app-update tests.
- `python3 scripts/build.py --renderer-only` rebuilt current upstream dependencies; `python3 scripts/build.py --swift-only --configuration Release` passed. No renderer source changes were made by this fix.
- The clean Release app was restarted with the original covered-desktop preference restored. Runtime inspection confirmed attached web views and submitted 1×1 Metal backgrounds on both the Dell and built-in displays, with no diagnostic layer or runtime patch.
- The additional clean-build Stage Manager and Mission Control visual check was requested but remains unconfirmed. The accepted smoothness result above is from the working prototype, not a claimed final-build visual observation.
- Wallpaper Engine reference-frame comparison and measured power consumption were not performed; this change addresses host-window presentation rather than wallpaper content rendering.

## 2026-11-09 — Issue #177 rebuilt candidate rejected

- The user tested the Release app from local commit 5cb12719 and reported that the issue was not fixed. Its prior passing gate and manual flag-toggle trials do not establish a fix.
- Read-only process inspection confirmed the running executable was build/Build/Products/Release/WallpaperMachine.app/Contents/MacOS/WallpaperMachine.
- WindowServer readback acknowledged tag 55 on both the Built-in Retina Display and DELL U2725QE web windows. The debugger detached after inspection; no window policy was changed.
- The built-in window contained its live web view. The Dell window contained an NSImageView suspension poster; session logs recorded repeated presentation suspend/resume decisions for display 3.
- The foreground-app rule was Keep running, covered-desktop behavior was the default Pause, and the power source was External. The relationship between this pause and the reported stutter remains unconfirmed; a controlled manual retest with the coverage rule disabled is pending authorization.
- No new fix, desktop automation, app restart or settings mutation was performed. The candidate remains local and must not be treated as resolving #177.

## 2026-11-09 — Web transition composition final review (#177)

- Reviewed the web-window transition policy and live-resize restoration against current main; retained the general fix without wallpaper-specific behavior or per-frame work.
- python3 scripts/test.py --only WebWallpaperWindowCompositionTests: 3 passed, 0 failed, 0 skipped; reads WindowServer policy on unordered windows and exercises an AppKit live-resize cycle.
- python3 scripts/test.py: all 32 Python suites passed; 4,667 native passed, 0 failed, 66 skipped. The skipped asset, media, network and desktop-dependent checks are not passing coverage.
- One runtime warning in AppUpdateTests.testSignatureCheckRefusesAnUnsignedOrAlteredCopy: a method called on the main thread may cause unresponsiveness; unrelated to web transition composition.
- python3 scripts/build.py --swift-only --configuration Release: passed; built build/Build/Products/Release/WallpaperMachine.app. Existing linker deployment-target warnings remain.
- Prior same-window Belle manual trials recorded smooth playback with tag 55 set, stutter after clearing it, and smooth playback after setting it again; the prior rebuilt app readback also showed the flag set automatically.
- Final rebuilt-app visual acceptance remains unconfirmed. No desktop automation, wallpaper changes or app restart were performed during this final review. No valid Wallpaper Engine frame comparison is available.

## 2026-11-09 — Preload desktop wallpapers and preserve their uncleared frames

- Scope: serial preparation of inactive desktop scene, video and web wallpapers, parked-instance reuse and bounded shared still windows for repeated assignments.
- python3 scripts/build.py --renderer-only passed and regenerated Swift bridge bindings; XcodeGen regenerated the project for the source and test additions.
- Targeted scripts/test.py run passed: 240 native tests across parking, pinning, replicas, switch holds and video/web host lifecycles.
- Full scripts/test.py gate passed with local-only XCODE_XCCONFIG_FILE bundle identities: 4,686 native tests passed, 66 skipped; all 32 Python test modules passed.
- scripts/check_rust.py passed in an isolated child-process home with serial tests: core 428, bridge 941, all selected integration and shader suites passed; five desktop-window cases were excluded.
- Five targeted Metal regressions passed three consecutive rounds (15/15); all 77 render graph contract tests passed.
- python3 scripts/check_renderer.py passed: all registered binaries succeeded, 12 generated pooled/isolated frame comparisons matched and eight generated projects reloaded twice successfully.
- Uncleared output preserves prior pixels before partial writes; overflow coverage asserts draw admission without an Inf/NaN pixel-equivalence claim, while finite inputs retain exact frame comparisons.
- Asset-dependent renderer cases were skipped; desktop/media/network opt-ins, real Space animations, WindowServer stacking and Wallpaper Engine reference comparisons were not checked. No Release app was built or installed.
- Gitleaks scans of 1,278 existing commits, candidate staged differences and full staged files found no leaks; agent paths, private assets and build output are excluded.

## 2026-11-08 — Issue 177: rejected candidates and visible-frame regression

Issue #177 remains unresolved. The user rejected the delivered candidate after repeating the Stage Manager desktop transition; passing callback timing and unit checks did not establish smooth visible playback.

- The `isVisible` override and its offscreen-only regression were removed; they did not fix the reported desktop behavior.
- A Release candidate adding `canJoinAllApplications` also still froze with original Belle. That source change was reverted.
- That candidate's checks passed: `python3 scripts/test.py --only WebWallpaperSuspensionTests` (24 passed), `python3 scripts/test.py` (32 Python suites; 4,658 native passed, 66 skipped, 0 failed; 3 runtime warnings), and `python3 scripts/build.py --swift-only --configuration Release`. These results are not a fix verification.
- During a user-confirmed 90-second freeze reproduction, animation callbacks continued with no visibility changes; after startup, the largest recorded callback gap was 29 ms. Callback timing does not measure screen presentation.
- The asset-free WebGL, Canvas 2D and CSS [continuity fixture](../../../Tests/UI/Fixtures/WebFrameContinuity/project.json) also froze, including with the control panel closed. A one-tile library did not prevent the freeze. The [manual regression](../manual-smoke.md#native-desktop-posters-and-mission-control) requires repeated visible transitions because the failure is intermittent.
- Raising the web window one level, with coverage probes moved above it, failed a controlled repeat: the same window retained its raised level while the user observed freezes. An earlier smooth run was inconclusive because wallpapers changed during it. Original levels were restored.
- Wallpaper Engine comparison was **not done**: the available VM's captures did not show Belle, so they cannot serve as reference frames. The VM was suspended again.
- `python3 scripts/tests/test_doc_links.py` passed 11 tests. No fix was committed.

## 2026-11-08 — Belle Release build and Stage Manager retest

Requested Release build and repeat desktop test for [issue #177](https://github.com/MMFoundation/WallpaperMachine/issues/177). The candidate visibility change remains uncommitted; the reported Stage Manager stutter is **not verified as resolved**.

- `python3 scripts/build.py --swift-only --configuration Release` — exit 0; built and ran `build/Build/Products/Release/WallpaperMachine.app`, binary UUID `C60DA559-5CD2-3C21-BE10-2ED77F3A5D02`. The installed app was not overwritten.
- Five automated panel-focus / Show Desktop cycles in installed 1.9.3 and five in the updated build on macOS 27.0.1, external 3840×2160 @2x / 120 Hz, wallpaper 60 fps / scale 1.0. A disposable copy measured animation callbacks and calls into the wallpaper's drawing function; production code contains no wallpaper detection.
- Longest measured draw gap during the automated cycle intervals: baseline 95 ms, updated 113 ms. Neither reproduced the reported approximately 600 ms hold. No page visibility changes or forwarded desktop clicks were recorded in those intervals; these cycles are not the exact mouse-click reproduction.
- The user reported visible stuttering in reply to the baseline question after the updated app had started. That observation lacks a timestamp identifying the binary/transition, and no separate updated-build manual verdict was received. Page callback timing cannot exclude a compositor-held frame. Current main also includes earlier changes absent from installed 1.9.3, so this is not an isolated patch A/B.
- The unchanged candidate code previously passed the full routine gate: 32 Python suites, XcodeGen, 4,659 native passed, zero failed, 66 skipped. The gate was not repeated for this build/test-only follow-up. Wallpaper Engine comparison remains **not done**: the available VM's captures did not contain Belle; no pixel metrics are claimed.
- Restored Lost Tower on the primary display and Stage Manager off, retained the internal display wallpaper, moved the temporary import to Trash and cleared the search. The updated Release build remains running. No commit, push or issue closure.

## 2026-11-08 — Desktop web scheduling during window visibility changes

Investigation of [issue #177](https://github.com/MMFoundation/WallpaperMachine/issues/177). The change repairs an independently reproduced window-visibility scheduling gap; its connection to the reporter's exact Stage Manager transition remains unconfirmed.

- The attached video holds different last frames for roughly 0.6 s on repeated returns to the desktop. The attached logs show no matching host presentation suspension; the CPU sample was taken later with another wallpaper active.
- WebKit checks window visibility separately from occlusion. An attached desktop page now remains schedulable until the host suspends it; no wallpaper identification, timer, polling loop or extra render pass was added.
- Before the fix, `python3 scripts/test.py --only WebWallpaperSuspensionTests/testDesktopPageSchedulingFollowsHostSuspensionWithoutAnOrderedWindow` failed: zero animation frames while the host permitted playback.
- After the fix, `python3 scripts/test.py --only WebWallpaperSuspensionTests --only WebWallpaperHostLifecycleTests --only WebWallpaperFramePacingTests` passed: 74 tests, no failures or skips. The regression also measures stopped frames during explicit suspension and resumed frames without reloading.
- `python3 scripts/test.py` passed: all 32 Python suites, XcodeGen, and 4,659 native tests; zero failures, 66 skipped of 4,725. Skips: 62 opt-in video/media asset cases, one live Steam install, two Workshop cases and the opt-in web reference renderer.
- One runtime warning came from `AppUpdateTests.testSignatureCheckRefusesAnUnsignedOrAlteredCopy()`: a method called on the main thread may cause UI unresponsiveness. No warning was attributed to the new scheduling regression.
- Wallpaper Engine comparison **not done**. The Windows VM was available, but two muted `scripts/we_reference.py capture` attempts produced a black desktop with the Start menu, not Belle. The attempted native reference render also failed with `DecodingError.typeMismatch`; no valid before/after pixel metrics are claimed.
- Authorized desktop probing of installed 1.9.3 on macOS 27.0.1 did not reproduce the reporter's repeatable macOS 27.2 stall. This is not confirmation of the changed app's visual behavior. The previous wallpaper and Stage Manager setting were restored, the temporary import was removed, and the VM was suspended again.
- Updated the [web runtime description](../../features/web-wallpapers.md#runtime-shape) and [test coverage](../coverage.md#webwallpaper). No renderer/Rust changes or corresponding gates; no Release build, installation, commit or push.

## 2026-11-07 — Mission Control composition and desktop poster refresh

PR #175, including author updates 070caaa7 and 2ce3da8d, capture-cancellation fixes and native exported-web scheduling.

- `python3 scripts/build.py --renderer-only` — exit 0; renderer built and Swift bindings regenerated. The later author commits leave Renderer sources unchanged.
- `python3 scripts/test.py` — exit 0 on the final integrated tree: 687 Python tests passed; 4,648 native tests passed, 0 failed, 66 skipped (4,714 total).
- Native skips cover opt-in live Steam, media/device integration and Wallpaper Engine web-reference jobs. One runtime warning remains: a method called on the main thread may cause UI unresponsiveness.
- `python3 scripts/check_rust.py` — exit 0; 2,476 passing tests. Five desktop-window tests explicitly excluded; desktop/media/network opt-ins disabled.
- `cmake --build artifacts/renderer/bin --parallel 6` — exit 0; completed the cold build separately after the renderer check hit its 600-second build limit.
- `python3 scripts/check_renderer.py --skip-build` — exit 0; all 109 registered binaries succeeded, with seven local-asset-dependent cases skipped. All 12 generated scenes matched between pooled and isolated rendering; eight projects completed two reload cycles.
- Regression coverage checks final-settle publication over a black startup picture, intermediate-frame retention, appearance refresh precedence, cancellation of replaced timers, and cache reuse. Native exported web layers retain the existing 10/20 FPS and pause/resume assertions.
- Live Mission Control transitions, cancelled swipes and multiple displays were not exercised. No desktop automation or Release app build.

## 2026-11-07 — Update cache ownership — final follow-up

Final updater inspection added a cache-directory symlink guard and an explicit byte-count bound while rehashing a recovered package. The routine gate had already passed and was not repeated.

- python3 scripts/test.py --only AppUpdatePolicyTests --only AppUpdatePersistenceTests --only AppUpdateTests — passed: 83 passed, 0 failed, 0 skipped; covers the final code including preservation of files behind a linked cache directory.
- Earlier feature gate: python3 scripts/test.py — 4,642 native tests passed, 66 skipped, all Python modules passed. Targeted follow-up is additional evidence, not a replacement full-gate claim.
- Live desktop update, real release migration/signing/publication and Release delivery build remain unrun. No installed app or user wallpaper data changed.

## 2026-11-07 — Persistent, nonintrusive app updates

Existing updater retained: three modes, conservative migration, per-version postponement, verified complete-package recovery, passive update surfaces and artifact-derived publish metadata.

- python3 -m unittest scripts.tests.test_update_manifest scripts.tests.test_publish_release scripts.tests.test_dmg scripts.tests.test_package scripts.tests.test_localization_catalogs — passed, 76 tests; real synthetic signed DMG metadata round trip included.
- python3 scripts/test.py --only AppUpdatePolicyTests --only AppUpdatePersistenceTests --only AppUpdateTests --only AppReleaseHistoryTests --only UpdateWindowTests --only UpdatePresentationTests --only AboutSettingsTests --only StatusPanelModelTests --only StatusPanelControllerTests --only StatusPanelRenderTests --only FirstRunModelTests --only WelcomeRenderTests --only SettingsSectionsLocalizationTests — passed, 199 tests at the targeted checkpoint; final additional coordinator coverage included in the full gate.
- python3 scripts/test.py — passed once at completion: all 32 Python modules passed; native 4,642 passed, 0 failed, 66 skipped of 4,708. One runtime warning reported by the runner; skips are not passing evidence.
- Cache and installer tests use isolated temporary paths/defaults and fake restart/open actions; they do not replace the installed app.
- git diff --check and introduced documentation-link targets — passed. CLAUDE.md remains a relative symlink to AGENTS.md.
- Not run: authorized desktop/UI session, live old-to-new release update, production signing/notarization/publishing, or a Release delivery build. No app launch/restart, release or push performed.
- Rust/C++ renderer checks not applicable: no renderer changes. Task-owned transient test artifacts removed after recording the results.

## 2026-11-07 — Preserve saved sign-ins when keychain updates fail

- pixiv and Steam Community now share generic-password storage; refused updates preserve the saved item and the original keychain status.
- `python3 scripts/test.py --only KeychainGenericPasswordTests --only PixivStoreTests --only SteamWebSessionTests --only WorkshopStoreTests` — exit 0; 34 passed, 0 failed, 0 skipped.
- `python3 scripts/test.py` — exit 0; 682 Python tests across 32 modules passed; native: 4,641 passed, 0 failed, 66 skipped of 4,707.
- The first targeted build failed because Debug products carried Finder extended attributes; the documented `xattr -cr build/Build/Products/Debug` recovery cleared the signing failure before the passing runs.
- The full gate reported two main-thread runtime warnings, attributed to AppUpdateTests.testSignatureCheckRefusesAnUnsignedOrAlteredCopy and VideoFormatSupportTests.testTheOpenedFilesAreKeyedByTheFileAndForgetAChangedOne; both tests passed.
- Keychain regressions use injected in-memory calls. Real keychain authorization prompts and signed-release upgrades remain unverified; no desktop/UI, live Steam or opt-in media run was requested.
- No Rust or renderer changes; their additional gates were not run. No Release build or version release was requested.

## 2026-11-07 — Fullscreen Space presentation guard (#173)

- Four focused regressions failed before the fix: early preview resume, cancelled swipes, hidden-display classification and Space-monitor arrival.
- python3 scripts/test.py --only WallpaperPresentationPolicyTests --only WallpaperSpaceMonitorTests --only PlaybackPolicyCompositionTests --only ActiveDisplayTrackerTests: 101 passed, 0 failed, 0 skipped.
- python3 scripts/test.py: Python checks passed; 4638 native tests passed, 0 failed, 66 skipped (opt-in media, live Steam and web reference rendering).
- The full gate reported one main-thread runtime warning in AppUpdateTests.testSignatureCheckRefusesAnUnsignedOrAlteredCopy, outside the changed presentation code.
- Restored the installed Xcode Metal Toolchain after the first test build could not find it.
- Live Mission Control transitions and the reported foreground-window trails were not checked. No Release build or desktop run; no wallpaper-specific rendering changes.

## 2026-11-06 — Reduce redundant lighting, video and idle media work

- Changed light packing to reuse exact per-draw arrays, preserving reflection camera ordering and rebuilding after simulation; no quality or cadence settings changed.
- Shader updater regression suite: 32 passed; 20 passes plus 20 reuse-key reads pack each light family 40 times without a draw scope and once within it, with identical bytes and hashes.
- AppleScript fallback has no timer while Music and Spotify are absent; launch/exit observation preserves immediate recovery and the existing 1 Hz live cadence.
- Filtered WebM reuses one compatible output format description; regression checks cover timing, pixels and changed dimensions.
- Targeted native tests: AppleScriptMediaProviderTests, FallbackSystemMediaProviderTests and WebMFilteredVideoSinkTests; 23 passed, none skipped.
- python3 scripts/test.py passed: Python checks plus 4622 native tests passed, 66 skipped, no failures; one main-thread runtime warning was reported.
- python3 scripts/check_rust.py --output artifacts/power-efficiency/rust-unsandboxed passed; desktop/media/network opt-ins remained disabled. Initial sandbox run could not access cache and IOSurface services.
- python3 scripts/check_renderer.py passed: 12 generated pooled/isolated pixel comparisons equal, zero diagnostic errors, reload cycles passed; local asset-dependent checks explicitly skipped.
- Missing Xcode Metal Toolchain component installed before native verification; no desktop run, Wallpaper Engine comparison or hardware battery/power measurement. No Release build or commit.

## 2026-11-05 — Nine features adopted from rival Mac wallpaper apps

Menu bar Now Playing panel, inactivity pause, playlist wait for a clip's end, hev1 HEVC from a retagged copy, broader Installed search and Last used, library-drive follow, Workshop search translation, Hide Desktop Icons and the notch strip, and the stalled audio-tap rebuild. Each was reviewed independently, plus once across all nine, and fixed in two verified rounds.

- `python3 scripts/test.py` — exit 0; 4653 tests: 4587 passed, 66 skipped
- `python3 scripts/check_rust.py` — exit 0; desktop/media/network opt-ins off
- `python3 scripts/check_renderer.py` — exit 0; generated probes pixel-equal, corpus and local-energy cases skipped
- `python3 scripts/build.py --configuration Release` — exit 0
- Offscreen captures (light and dark) of the menu bar panel and of Settings › General, Playback & Power and Desktop & Lock Screen; hover, popover attachment and active control colours unverified
- Not run on the desktop: status-item click routing, real idle detection, Finder restart and the notch strip's look, a real drive eject and remount, the Translation framework with real language packs (macOS 15 hand-off untested), a real hev1 Workshop clip, a real stalled audio tap
- Not compared with Wallpaper Engine: no change to how a scene is drawn

## 2026-11-05 — Battery: scene pass merge and opt-in battery choices

Scene draws that only their object order or depth attachment kept apart share one render pass (WALLPAPER_MACHINE_SCENE_PASS_MERGE); When another app is in front gains Pause on battery, the menu bar an On Battery submenu, and the panel a one-time battery question. M5 Pro, macOS 27.

- `python3 scripts/test.py` — exit 0; 4396 passed, 0 failed, 61 skipped
- `python3 scripts/check_renderer.py` — exit 0; generated cases pixels_equal=True, reload cycles 0; local-corpus tests skipped (no environment)
- Sweep of 91 installed scenes (metal_scene_draw_smoke, WE_TEST_METAL_TIMING, 3456x2234@2): every scene draws; 11 change structurally, e.g. 3808922316 32 → 11 scene render passes, 958 → 213 MB loaded a frame
- `perf_bench.py identity` base vs merge — identical on every compared frame of 7 changed scenes; 3 not comparable (base differs from itself)
- `perf_bench.py cost` base vs merge, 60 fps, 3456x2234@2, 5 ABBA pairs — GPU 4.36 → 3.84 W on 3808922316 (saving, CI −0.56 to −0.50 W); 3226487183 −0.71 W and 3662790108 −0.82 W in every pair taken but short of a verdict (thermal rejections); 2 scenes within spread
- `perf_bench.py cost` Reduced quality (30 fps, 75 %) vs full, 3 pairs — GPU 1.60 → 0.41 W (3802900973), 2.27 → 0.56 W (3413921910)
- `python3 scripts/build.py --configuration Release` — OK
- Not verified: a real unplug or plug-in, WindowServer and whole-desktop power (need an authorized desktop run), native review of the new translations

## 2026-11-05 — Faster, rehearsable release pipeline

Build reuses the cached renderer build through scripts/source_times.py, compiles beside the app-icon job instead of after it, checks the signing secrets before building, and gains a rehearsal mode (rehearsal.yml); CodeQL stops saving C++ object caches, and Warm caches becomes the daily writer of the caches a release restores. CI behaviour is not yet observed: nothing was pushed.

- Local clone, cargo after a fresh checkout over a cached Renderer/target: 4 crates in 17.7 s today; with source_times.py restore: 0 crates (0.09 s) for the same commit, wallpaper-bridge only (9.2 s) for a Swift-only commit, core + bridge (11.0 s) for a Core change, one C++ compile for an engine change; an added and a removed msdfgen source both reran CMake and the archive followed
- Local clone, `scripts/build.py --configuration Release --no-app-icon` then `--install-app-icon`: AppIcon.icns, CFBundleIconName and the compiled Assets.car present; `codesign --verify --deep --strict` passed
- Icon wait loop against a fake gh: artifact after polls exit 0; failed API calls retried; failed icon job exit 1
- `actionlint` with shellcheck on every workflow: no findings besides the existing `queue` key it does not know
- `python3 scripts/test.py` — exit 0; Python script tests all OK (test_source_times 9, test_build new cases); native 4424: 4363 passed, 0 failed, 61 skipped
- Not run: any GitHub Actions run (Rehearsal, Warm caches, a release); Developer ID signing and notarization unchanged and unexercised locally

## 2026-11-04 — Library previews play on every tile on screen; hover-only is a setting

- Change: Installed tiles on screen all play their animated preview through LivePreviewScheduler (six loading at once, grid order); Settings › General › Play Library previews only on hover (off by default, WallpaperMachine.libraryPreviewsOnHover) restores the one hovered/focused tile.
- python3 scripts/test.py --only InstalledBrowserModelTests --only PanelPreferencesTests --only PanelSettingsResetTests --only SettingsEditingModelTests --only LivePreviewSchedulerTests --only LibraryTileRulesTests: 99 passed.
- python3 scripts/test.py: 4357 passed, 0 failed, 61 skipped of 4418; 2 runtime warnings in the result bundle, not examined.
- Catalog: two new strings translated into pt-BR, ko, ja, zh-Hans, zh-Hant; localization catalog and panel localization checks pass.
- Not checked: the grid playing in a real window (scrolling, many GIF tiles at once, Reduce Motion) and its CPU/energy cost; no desktop run, no Release build.

## 2026-11-04 — Developer ID signing and Apple notarization for releases

- Change: package.py signs every library, framework, the extension and the app with the hardened runtime and a secure timestamp for a Developer ID, has Apple notarize and staple the app and then the signed disk image, and writes the checksum last; build.yml imports the Developer ID certificate and an App Store Connect API key (five secrets, all present in the repository). The bundle contract enforces host entitlements, the runtime flag, no get-task-allow and one signing team.
- Certificate: G2 Developer ID Application (SHA-1 2076E28E…2E62, expires 2027-12-02); its signature meets the requirement 1.8.0 shipped (codesign -R).
- `python3 scripts/test.py` after rebasing onto main c32fb8d4: 4355 passed, 0 failed, 61 skipped. Upstream's scripts/tests/test_power_ab.py crashes on import on this Mac (dataclass in a module loaded without sys.modules; Python 3.13 and 3.14), though main's Checks pass it on Linux; the gate ran with a local, uncommitted `sys.modules` line in that test, restored afterwards. The Debug app carried a com.apple.FinderInfo attribute that made CodeSign refuse it; cleared.
- Real artifact (Release build of 1.8.2 contents, signed with the G2 certificate): Apple's notary service held the app submission 575b4e21 for about 18 hours (2026-11-03 01:50Z to 19:57Z, new-team hold, as were the team's earlier submissions); then Accepted. `stapler staple` and `stapler validate` passed; `spctl --assess --type execute` reports source=Notarized Developer ID.
- A fresh disk image of that app, signed with the Developer ID, was Accepted in about 2 minutes (a69de3ee, 20:02Z), so the 50-minute CI wait is enough again.
- Local `notarytool submit --wait` lost its connection through this Mac's system proxy (TLS -1200); submitting without waiting and polling `notarytool info` worked. CI has no proxy.
- Gap: this Mac has SIP and Gatekeeper assessments disabled, so library validation and first-launch behavior were not enforced here; the hardened runtime (Apple Events, system audio tap, lock screen including web wallpapers, SteamCMD) needs the 1.9.0 manual smoke on a Mac with both on. The full CI pipeline (package.py --notarize with the DMG step) runs for the first time on the 1.9.0 release.

## 2026-11-03 — Web wallpapers laid out in device pixels and fed silence, compared with Wallpaper Engine

Read off Wallpaper Engine 2.8.42's webwallpaper64.exe (CEF 146) in IDA: force-device-scale-factor=1, disable-web-security, autoplay without a gesture, CefSettings background black, the listener contract. Applied the two differences the local Workshop pages showed: the layout in device pixels and the audio listener called through silence.

- `python3 scripts/we_reference.py capture` of 9 local Workshop web wallpapers in the Parallels VM (Wallpaper Engine 2.8.0.42), then `render --label before/after` and `compare`: mean difference to Wallpaper Engine's frame 3.6 → 0.9 (RE4 case), 2.7 → 0.0 (Audio Visualizer), 3.6 → 1.0 (a visualiser that stayed dark), 19.1 → 15.6 (ZZZ capsules); the others unchanged within noise
- Performance A/B, same jobs back to back, 30 s per page on this Mac: WebContent CPU unchanged on all 9; frame rate unchanged on 7, Rhine Lab 60 → 52 (its renderer supersamples 1.8x at the device-pixel layout, as under Wallpaper Engine), ZZZ capsules 38 → 33 (GPU-bound before); pages that size a canvas from innerWidth draw 4x the pixels (Audio Visualizer GPU 9 → 19 %). WebKit's zoom itself costs no more memory than a native scale of 1 (probe: 69 vs 70 MB)
- `python3 scripts/test.py` after the rebase — 4335 passed, 1 failed (AppUpdateTests installer test over its 2-minute allowance under load; passes alone), 61 skipped; `--only WebWallpaperDeviceLayoutTests --only ScreenSaverWebSurfaceTests` — 22 passed
- Not checked: the desktop app on a real display (offscreen pages only), how a page reads matchMedia resolution queries, the GPU figures are the whole Mac's

## 2026-11-03 — Moving-layer effect reuse on by default

Developer decision: accept rare one-level texel differences from joined render passes for the GPU time layer-local reuse saves (WALLPAPER_MACHINE_LAYER_LOCAL_SIGNATURES, now on unless =0). Supersedes the opt-in line of the power and performance entry.

- `python3 scripts/check_renderer.py` — exit 0, including MetalSceneDraw.AMovingLayerBetweenTwoCardsIsReusedAndJoinsTheCardsRenderPasses
- `python3 scripts/perf_bench.py identity` =0 against the default, 240 draws hashed every 30, both surfaces — identical on 3796026374 and 3624257712; 3808922316 at 3456x2234@2 differs in frame 149 (2 pixels, max channel 1), identical at 3840x2160@2
- Saving (earlier Metal System Trace, 3808922316 at 3840x2160@2): 17 passes a frame left out, about 0.4 ms or 8 % of its GPU time

## 2026-11-03 — Experimental switch: draw only the visible part of cropped scenes

SDR display framing behind `scene_display_framing` under `[experimental]`, off by default; `WALLPAPER_MACHINE_SDR_FRAMING=1`/`=0` overrides it. Measured on an M5 Pro.

- `python3 -m unittest scripts/tests/test_localization_catalogs.py scripts/tests/test_panel_localization.py scripts/tests/test_doc_links.py scripts/tests/test_perf_bench.py` — OK, 56 tests
- `python3 scripts/check_rust.py` — exit 0 (core 419, bridge 935, shader 954 passed); AppKit window cases excluded without an authorized desktop run
- `python3 scripts/check_renderer.py` — exit 0; `RasterWindow.*` (10) and `SdrDisplayFraming.*` (6) pass; local-project and corpus cases skipped (no corpus named)
- `python3 scripts/test.py --only` PanelPerformanceSettingsTests, PanelSettingsResetTests, PanelEnergyRestartTests, DesktopSettledPosterStoreTests and the settings search, localization and render classes — 59 passed
- `perf_bench.py identity` setting off against the branch point (3784370784, 3796026374, 3626305963, 3808922316 at 3840x2160@2 and 3456x2234@2): identical on comparable frames; the remaining verdicts repeat in base-against-base runs (3784370784 is nondeterministic in the base itself)
- With `WALLPAPER_MACHINE_SDR_FRAMING=1` a cropped scene's frames change as stated (3808922316 at 3456x2234@2) and an uncropped one stays identical (3808922316 at 3840x2160@2)
- Cost figures (Miyabi 3784370784 at 3840x2160@2: render targets 508.5 → 437 MB, GPU about −6 to −16%; 16:9 scenes on 3456x2234@2: −3 to −5.5% memory, GPU within noise) come from the framing experiment, not rerun on this branch
- Not run: full `python3 scripts/test.py`, a desktop run, a power measurement and a Release build

## 2026-11-03 — Power and performance: byte-identical renderer savings, host idle work, frame pacing

Branch t3/optimize-power-usage (PR #156) against the v1.8.2 renderer on an M5 Pro (macOS 27), on the local library's heaviest scenes at the developer's settings (render scale 0.75, 60 fps, display resolution, fill), surfaces 3840x2160@2 and 3456x2234@2.

- `python3 scripts/check_rust.py`, `python3 scripts/check_renderer.py`, `python3 scripts/test.py` on the final tree — exit 0; test.py 4320 passed, 0 failed, 60 skipped
- `python3 scripts/perf_bench.py identity` base vs final, 240 draws hashed every 30, both surfaces — 128/128 comparable frames identical on 3808922316, 3796026374, 3626305963, 3624257712, 3669681034, 3537671609, 3441873795, 3013702957; 3784370784 differs between two baseline runs (wall-clock text), covered by masked comparison and equal pass plans
- Layer-local reuse signatures (`WALLPAPER_MACHINE_LAYER_LOCAL_SIGNATURES`) changed 2 pixels by one level on 3808922316 at 3456x2234 (merged render passes blend differently on Apple GPUs) — made opt-in; with it off the scene is identical
- Deterministic counters, all optimisation switches off vs on, 3840x2160@2: memory read by loading render passes 3,187 → 1,543 MB per frame over seven scenes; 3808922316 blits 14 → 0, copies 17.1 → 0 MB per frame
- Metal System Trace with `WALLPAPER_MACHINE_GPU_LABELS=1`: 3784370784 audio visualizer passes 0.81 → 0.01 ms per frame while silent
- Back-to-back GPU ms per draw, off vs on, 3 rounds on battery with other GPU load — indicative only: -7 to -10 % on four scenes, within noise on three
- Not run: `scripts/power_ab.py` desktop windows and the paired `perf_bench.py cost` energy run (machine on battery at 21–26 % and in use); frame pacing's on-screen gap distribution unverified on a real display
- SDR display framing measured and not merged (interior not byte-identical); Wallpaper Engine reference frames captured for 3784370784, 3796026374, 3626305963, 3808922316

## 2026-11-03 — Web lock screen: silence for audio listeners, wallpaper switches no longer count as renderer exits (issue 155)

- Cause 1: the lock-screen page never called the audio listener; 音域回响 starts its idle animation only after the first call, so it held its first frame. ScreenSaverWebSurface now feeds a subscribed, playing page 128 zeros once a second (the desktop's quiet-stretch spacing).
- Cause 2: applying a wallpaper reloads WallpaperAgent, which ends the old renderer while its exit watch was still armed; four switches in ten minutes restored the system wallpaper (seen with ZZZ at 15:58:05). LockScreenWallpaperService now cancels renderer watches before publishing a new revision.
- New tests testASubscribedPageHearsSilenceWhilePlayingAndAgainAfterAResume and testSwitchingWallpapersIsNotCountedAsTheRendererFailing fail with the fixes removed and pass with them.
- python3 scripts/test.py: 4298 passed, 0 failed, 53 skipped. Release build OK.
- Gap: real lock behaviour not checked by the agent; ZZZ's earlier memory-limit stall is unchanged.

## 2026-11-03 — Web lock screen: page paused state follows the surface (issue 155)

- Cause: the extension created a web page paused before its first frame while WallpaperSurface tracked it as playing; applyPolicy never resumed it, so the settling desktop and any lock within ~15 s kept the readiness frame (black/grey for 音域回响 and 阿洛娜指纹识别2.0). Evidence: unified log showed WebPageProxy::suspend 60 ms after load and no resume at the following lock.
- Fix: Extension/WallpaperSurface.swift creates and updates the page with rendererPaused, like scenes and clips; docs/features/lock-screen.md updated.
- python3 scripts/test.py: 4296 passed, 0 failed, 53 skipped.
- python3 scripts/build.py --swift-only --configuration Release: OK.
- Gap: WallpaperSurface is extension-only and has no unit-test harness, so no regression test; real lock behaviour not checked by the agent.

## 2026-11-03 — Web lock screen: a busy page no longer fails its pause or resume

- Symptom: a 3D web wallpaper sometimes held a still frame on lock; the app log showed 'The web wallpaper did not produce a frame in time.' at unlock and the lock screen was handed back to macOS.
- Unified log: on resume the extension's WebKit GPU process got a process-limit-critical memory event (32) and WebKit's display link reported the main thread stuck; the page's property delivery ran only after the 5 s transition deadline had closed the page.
- Fix: ScreenSaverWebSurface bounds waits on the page (properties, media, held frame) at 5 s and goes on without them; only WebKit's suspend/resume not answering within 15 s fails the surface.
- New test ScreenSaverWebSurfaceTests/testABusyPageIsStillResumedAndPausedWithoutFailingTheSurface fails on the old reconcile with timedOut, passes with the fix.
- python3 scripts/test.py: 4291 passed, 0 failed, 53 skipped. Release build OK.
- Not verified: repeated real locks with the user's wallpaper; why the GPU process reaches its limit on resume (two copies of a heavy page: desktop and lock screen) is not addressed.

## 2026-11-03 — Web lock screen and screen saver: export the live page, not only its snapshot

- Symptom after the issue 155 change: a web wallpaper on the lock screen showed a still frame; extension.log showed it was not paused while locked.
- Cause: ScreenSaverWebSurface.attach added the content view's backing layer to the exported root; AppKit kept it in the window's tree, so the CAContext held only the readiness snapshot beneath it (screen saver too).
- Headless probe (never-ordered window, CARenderer over the root): old attach left the root empty; exporting the frame view layer rendered the page's canvas alternating red/blue.
- New test ScreenSaverWebSurfaceTests/testTheLivePageStaysInTheLayerTreeItWasAttachedTo fails on the old attach, passes with the fix.
- python3 scripts/test.py: 4290 passed, 0 failed, 53 skipped. Release build: python3 scripts/build.py --swift-only --configuration Release, OK.
- Not verified: a real lock with the web wallpaper (the user's next run), and the screen saver on a real idle.

## 2026-11-03 — Web and still wallpapers animate the lock screen (issue 155)

- Change: web projects (and still images, which are web projects) are published for Animate lock screen, take the Desktop selection and follow the lock-screen settle/pause policy in the extension; the 'not applicable' status and compatibility verdict are gone.
- python3 scripts/test.py --only LockScreenWallpaperServiceTests --only WallpaperCompatibilityTests --only ScreenSaverWebSurfaceTests --only WallpaperPresentationAuthorityTests: 108 passed.
- python3 scripts/test.py: 4289 passed, 0 failed, 53 skipped; Python stage (localization catalogs, panel localization, doc links) OK.
- New test: a web wallpaper takes the lock screen and keeps it when the screen saver turns off.
- Catalogs: five web-surface errors reworded from 'web screen saver' to 'web wallpaper' in both catalogs; compatibility and Settings copy updated; three unused keys removed; all six languages.
- Not verified: a real lock/unlock with a web wallpaper on the desktop, extension WebKit memory while held, no Release build.

## 2026-11-02 — When another app is in front (discussion #91)

- Feature: Settings → Playback & Power gains When another app is in front (Keep running / Mute / Pause), default Keep running.
- AppRuleMonitor adds the chosen action while the frontmost app is not Finder or this app; no app in front counts as the desktop.
- python3 scripts/test.py --only AppRuleMonitorTests, PlaybackPreferencesTests, PanelSettingsResetTests, ConditionOverrideTests and six more Panel/Backup classes: 120 passed.
- python3 scripts/test.py: Python stage OK; native 4287 passed, 0 failed, 53 skipped.
- Localization catalog and panel localization checks pass; five languages added for title, note and prose.
- Not checked: the setting on a real desktop (no desktop run requested); the app was not rebuilt.

## 2026-11-01 — Discord invitation, About entry and Help menu item

A fifth one-time prompt, Join us on Discord?, invites once to MMFoundation's Discord through https://mmfoundation.dev/discord (ExternalLink.discord, allowlisted; never the invite itself), last in priority, after 21 days and 7 days of panel use on the star prompt's clock. Settings › About gains Join Discord beside MMFoundation and the Help menu gains Join Discord; either spends the invitation. Strings in all six languages.

- `python3 scripts/test.py --only SupportPromptStoreTests --only PanelSupportPromptTests --only SupportPromptPresenterTests --only WelcomeRenderTests --only SettingsSectionsLocalizationTests --only ExternalLinkTests` — 62 passed (after `xattr -cr build/Build/Products/Debug`, docs/build.md)
- `python3 scripts/test.py` — 4268 passed, 0 failed, 52 skipped
- `python3 scripts/build.py --swift-only --configuration Release` — OK
- Sheet (en, zh-Hans) and Settings › About (en, zh-Hans) rendered offscreen from a never-shown window to check the layout; the app was not launched and the Help menu item was not opened by hand

## 2026-11-01 — MMFoundation link in Settings › About

Settings › About gains an MMFoundation button beside the GPL link, opening https://mmfoundation.dev/ through ExternalLink's allowlist (mmfoundation.dev added); READMEs in all four languages name MMFoundation with a link. Run while another task's uncommitted Spaces/desktop-picture edits were in the same checkout.

- `python3 scripts/test.py --only ExternalLinkTests` — 5 passed (after `xattr -cr build/Build/Products/Debug`, docs/build.md)
- `python3 scripts/test.py --only SettingsSectionsLocalizationTests` — 2 passed; MMFoundation added to its same-everywhere names
- `python3 scripts/test.py` — first run 2 failed: the localization test above (fixed) and EnergyUsageMonitorTests.testKernelCountersForThisProcessAdvanceWithGPUWork (3.4 mW, hardware counter); rerun 4258 passed, 0 failed, 52 skipped
- Not checked: the button on screen (no desktop run requested); no Release build

