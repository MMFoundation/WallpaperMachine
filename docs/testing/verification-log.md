# Verification log

Append-only history of what was actually verified, when, and with what result.
The newest entry goes on top; never rewrite an older entry to match today's
tree. Every entry is evidence about the tree it was taken on, not about the
current one — re-run the relevant checks after integration and add a new entry
instead of reusing an old result. Durable guidance belongs in the sibling docs:
test layers and policy in [README.md](README.md), renderer commands and
regression areas in [renderer.md](renderer.md), manual checks in
[manual-smoke.md](manual-smoke.md). Result bundles and probe output are local
and disposable, so entries state counts and commands rather than artifact
paths.

Entry format, so the log stays skimmable: a one-line summary heading, one short
paragraph of context only when the result needs it, then a bullet per command
with its exit status, counts and any skip. Keep an entry around ten lines. A
fact that will still matter next week is not an entry — promote it to the doc
that owns it (renderer behaviour and known-failing tests to
[renderer.md](renderer.md), build and signing traps to
[../build.md](../build.md)) and cite it from there.

Retention: this file keeps the ten newest entries. Add an entry with
`python3 scripts/log_verification.py --title "…" --line "…"`, which prepends it
and moves whatever falls past ten verbatim into a monthly file under
[archive/](archive/); promote anything durable before it goes. Editing an
entry's recorded result is not allowed.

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
