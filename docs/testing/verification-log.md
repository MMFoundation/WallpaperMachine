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

## 2026-12-03 — Native Workshop downloads: host-only redirects, interim responses, an 8 MiB manifest limit (#305 review)

Three changes from the review of pull request #339, as local commits `dac6676a1`, `bc55bead0` and `24435021d` on top of `17aa3cc37`: a plain content server's redirect may change only the host and the port, interim (1xx) responses ahead of an answer are skipped, and a manifest may unpack to 8 MiB instead of 32.

- `python3 scripts/test.py` on `24435021d` — exit 0; 47 Python modules OK; 5920 tests: 5850 passed, 0 failed, 70 skipped (62 in the three video `…MediaTests` classes, the 5 opt-in live tests including both `SteamNativeLiveTests`, 3 others); no build warning; 2 runtime warnings, both "This method should not be called on the main thread as it may lead to UI unresponsiveness.", the same two as in the earlier gates of this series.
- Redirects: `python3 scripts/test.py --only SteamPlainHTTPTests` with the new `testARedirectThatChangesMoreThanTheHostIsNotFollowed` before the rule — 15 passed, 1 failed of 16: the redirects to another path and to another, an added and a dropped query were followed, the one to HTTPS was tried until `URLSession` timed out, and the second server had received 5 requests. After — 16 of 16, and that server received none. The older redirect tests now redirect to the request's own path, and the `file:` redirect is asked for at the file's own path, so that only its scheme refuses it.
- Interim responses: the same class with `testInterimResponsesAheadOfAnAnswerAreSkipped` and `testAnAnswerThatFollowsAnInterimResponseIsDelivered` before the change — 16 passed, 2 failed of 18: a `103` and a `200` in one buffer were no response until the connection ended, and over the loopback the fetch failed with `http(status: 103)`. After — 18 of 18.
- Manifest limit: no new test. `testAManifestThatUnpacksPastTheLimitIsFetchedFromTheNextServer` and `testAManifestThatUnpacksToTheLimitIsTaken` use the constant and pass unchanged; `--only SteamContentClientTests --only SteamDepotManifestTests --only SteamPlainHTTPTests` — 47 of 47.
- What parsing a manifest at the limit costs, measured outside the app with a probe compiled from `SteamProto.swift` and `SteamDepotManifest.swift` (`swiftc -O` and `-Onone`, one process for each shape, peak physical footprint above the footprint before parsing), for 14 shapes of 8 MiB: empty entries 673 MiB, entries with one empty chunk each 675 MiB, entries with a size 546 MiB, one file of 4 million empty chunks 446 MiB, top-level fields with a number of their own 209 MiB, the others between 398 and 571 MiB; the two builds within 4 MiB of each other. 32 MiB of the first two: 2690 and 2699 MiB. The 1062 MiB peak once seen for entries with a size was the lifetime peak of a process that had parsed the empty entries first.
- `python3 scripts/check_code_health.py` — OK, 10 of 10 files, 0 below the ratchet; `cs delta origin/main` — no new issue; `python3 scripts/tests/test_doc_links.py` — OK.
- Not run: a real download over plain HTTP, so the app met no redirect and no interim response of a real CDN; the redirects and refusals the feature doc quotes are the maintainer's probes. No real manifest was measured against the limit: 150 bytes a file and 45 a chunk follow from the format. No Release build.

## 2026-12-03 — Native Workshop downloads: one idle timer for each plain HTTP request (#305)

A finished plain HTTP request kept its whole response in memory until its idle timeout. Local commit `859ee6cea`, on top of `aad4dfcb7`, gives each request one timer that is moved when data arrives and cancelled when the request ends.

- `python3 scripts/test.py` — exit 0; 47 Python modules OK; 5917 tests: 5847 passed, 0 failed, 70 skipped (62 in the three video `…MediaTests` classes, the 5 opt-in live tests including both `SteamNativeLiveTests`, 3 others); no build warning; 2 runtime warnings, both "This method should not be called on the main thread as it may lead to UI unresponsiveness.", the same two as in the first gate of this series.
- `python3 scripts/test.py --only SteamPlainHTTPTests` before the fix, with `SteamPlainHTTP.Exchange` made visible to the tests — 14 passed, 1 failed of 15: an answered exchange held weakly was still alive after 10 s of its 60 s idle timeout. After — 15 of 15, the exchange gone within the test's 0.02 s.
- `testAnAnswerThatKeepsArrivingOutlastsTheIdleTimeout` is new as well, because nothing tested that an arrival postpones the timeout. It passes before and after; with the timer never moved it fails as timed out.
- `python3 scripts/check_code_health.py` — OK, 10 of 10 files, 0 below the ratchet; `cs delta origin/main` — no new issue.
- `python3 scripts/tests/test_doc_links.py` — OK.
- Measured outside the app with a compiled probe: a cancelled work item queued with `asyncAfter` for 3 s released what it captured after 3.15 s; a cancelled timer source with a deadline 60 s away, moved 1000 times, released its handler's capture after 0.006 s and itself at once.
- Not run: a real download over plain HTTP, so the memory a download holds was not measured in the app. No Release build.

## 2026-12-03 — Native Workshop downloads: manifests that add up, a manifest size limit, redirect tests (#305 follow-ups)

Follow-ups to the content server fixes, as local commits `56146b2fc` to `efe6b27fe` on top of them: a manifest that does not add up or unpacks past 32 MiB is refused, and the real fetcher's redirects to other hosts are tested.

- `python3 scripts/test.py` — exit 0; 47 Python modules OK; 5915 tests: 5845 passed, 0 failed, 70 skipped (62 in the three video `…MediaTests` classes, the 5 opt-in live tests including both `SteamNativeLiveTests`, 3 others); no build or runtime warning.
- `python3 scripts/test.py --only SteamContentClientTests` before the manifest check — 24 passed, 3 failed of 27: a forged manifest had 5096 bytes written for a 3000-byte item, and sizes that overflow and a chunk past its file's end both parsed. After — 27 of 27.
- The same class before the size limit was enforced — 28 passed, 1 failed of 29: the oversized manifest's file was what got installed. After — 29 of 29, with a manifest of exactly the limit taken.
- `python3 scripts/test.py --only SteamPlainHTTPTests` — 13 of 13 with the three redirect tests, which describe behaviour that existed. With the scheme check removed 1 failed (the `file:` address was read and answered as status 0); with redirects kept to one server 2 failed.
- After moving the manifest tests to `SteamDepotManifestTests`: the three classes together, 42 of 42.
- `python3 scripts/check_code_health.py` — OK, 10 of 10 files, 0 below the ratchet; `cs delta origin/main` — no new issue.
- `python3 scripts/tests/test_doc_links.py` — OK.
- Measured for the limit: 8 MiB of empty two-byte manifest entries parsed into 4,194,304 files with 673 MiB of memory in 7.4 s (debug build).
- Not run: a download through a mainland content server, which needs a Steam sign-in there. The two redirects in the feature doc are the maintainer's probes of 2 December 2026; asked from this Mac, those two hosts gave no answer within 12 s. No Release build.

## 2026-12-02 — Native Workshop downloads: content servers without HTTPS, CDN tokens, bounded failover (#305)

Issue #305: to a direct mainland China connection Steam's directory lists only three partner CDNs without HTTPS, which the QR sign-in downloader skipped. Five fix commits; the four that change download behavior each failed first in `SteamContentClientTests`. macOS arm64, Debug.

- Failing first, `python3 scripts/test.py --only SteamContentClientTests` before each fix — plain HTTP: 10 passed, 2 failed of 12; CDN token: 12 passed, 4 failed of 16; failover rounds: 16 passed, 7 failed of 23; zero manifest request code: 23 passed, 1 failed of 24
- After, one targeted run on each of those four commits (`--only SteamContentClientTests --only SteamPlainHTTPTests --only NativeWorkshopDownloadTests --only SteamNativeLiveTests`, from the third on also `--only PanelDownloadActionsTests --only WorkshopUpdatesPopoverTests`) — exit 0 each; 42, 46, 97 and 98 passed, 0 failed, 2 skipped (the opt-in `SteamNativeLiveTests`)
- `python3 scripts/test.py` — exit 0; 47 Python modules OK; 5907 native tests: 5837 passed, 0 failed, 70 skipped; 2 runtime warnings, both "This method should not be called on the main thread as it may lead to UI unresponsiveness."
- `python3 scripts/check_code_health.py` — OK, 8 of 8 files reviewed, 0 below the ratchet; `cs delta origin/main` — no new finding
- Measured with public probes inside mainland China (December 2026): `GetServersForSteamPipe` for cells 47, 0, 202 and none listed only `st.dl.eccdnx.com`, `dl.steam.clngaa.com` and `xz.pphimalayanrt.com`, all `https_support` `unavailable`; without a token they answered plain HTTP with 403 (`X-block-reason: no-authkey` on the last) or a redirect, and HTTPS with a refusal or a failed handshake
- One-off probes in the test host, not kept as tests: `URLSession` to such an address failed with `appTransportSecurityRequiresSecureConnection`; `SteamPlainHTTP` got the server's 403
- Not verified: a download through the mainland CDNs with a signed-in session (whether they take the token as sent), the reporter's own network, a SOCKS system proxy. The opt-in live tests were not run; no Release build, the app was not rebuilt

## 2026-12-02 — Workshop updates in the Library toolbar

- Library lists installed Workshop updates regardless of the current search or filters, with per-wallpaper actions, resumed paused requests, deferred-batch cleanup on trash/rate limit and Update All.
- `python3 scripts/test.py --python-only` passed (888 tests), including panel-source and localization checks. The new strings ship in all six app languages.
- Focused Workshop/popover suites (`scripts/test.py --only`): 67–114 passed across the follow-up rounds, including offscreen accessibility activation, mixed sign-in batches, trash cancellation and rate-limit deferral.
- `python3 scripts/test.py` under the shared Xcode gate: 5,796 native tests passed, 0 failed, 70 skipped.
- `python3 scripts/check_code_health.py`: 0 introduced or degraded findings across all changed files; none below the ratchet.
- Live Steam, media and reference-asset checks were not enabled. No visible desktop verification, screenshot or Release build.

## 2026-12-02 — Menu bar wallpaper preview playback

The Now Playing artwork, switcher and Recently used play eligible local previews while visible. They share reads, prioritize hover over keyboard focus, avoid repeated rejected reads and honor Reduce Motion and the Library’s hover-only setting.

- Targeted menu bar, player and preview-file suites (`scripts/test.py --only`): 69 passed, none skipped. Offscreen hosting checked all three placements, hover-over-focus priority, single-frame fallback and teardown.
- Full `python3 scripts/test.py` under the shared Xcode gate: 888 Python checks passed; 5,785 native tests passed, 70 skipped, none failed.
- `python3 scripts/check_code_health.py`: all 15 changed source files met the ratchet.
- No live desktop or popover visual check; no Release build.

## 2026-12-02 — Liquid Glass tab selection and menu bar entrance

- `python3 scripts/test.py --only PanelTransitionTests --only StatusPanelRenderTests --only ShellModelTests/testSeveralQuickClicksEndOnTheLastPage --only ShellRenderTests/testCommandFPutsTheKeyboardInTheSearchFieldOfEveryPage` — 16 passed offscreen, including navigation, accessibility and popover sizing.
- `python3 scripts/test.py` under the shared gate lock — Python passed; the native retry on macOS 27.3 passed 5,781, failed 0 and skipped 70 (including local-asset and live-service tests).
- On the first full run the unrelated `PixivStoreTests` prefetch test requested page 3 twice. The single test passed with `PanelTransitionTests` on an isolated rerun, then in the full retry without changing Pixiv code.
- `python3 scripts/check_code_health.py` — five files reviewed, none below the baseline.
- The target compiled for macOS 15; no macOS 15 runtime, desktop animation check or Release build was run.

## 2026-12-02 — Native Workshop failure diagnostics

- `python3 scripts/test.py --only NativeWorkshopDownloadTests --only DiagnosticsRedactorTests --only SteamContentClientTests`: 39 passed. Before the fix, the new cases failed: a manifest HTTP failure lost the job and host, its temporary request code survived export, and retry timeouts lost the manifest/chunk label.
- `python3 scripts/we_reference.py fetch 2985290493 --download --into artifacts/issue-305`: the saved SteamCMD sign-in downloaded all 523,515,135 bytes. This tests a different transport from the reported QR failure; no live QR session was used.
- `python3 scripts/test.py`: 888 Python tests passed; 5,781 native passed, 70 skipped, 0 failed. `python3 scripts/check_code_health.py`: all seven changed Swift files met the ratchet. No download or retry behavior changed.

## 2026-12-02 — Date added in the Installed inspector

The inspector shows the calendar day from the same measured folder timestamp as the Date added sort; it does not substitute a Workshop update date.

- `python3 scripts/test.py --python-only`: all 47 Python suites passed (888 tests run), including panel strings and the existing Date added translations.
- Targeted `scripts/test.py --only` run: 7 passed, including folder measurement, row propagation, sort order, locale formatting and header presentation with and without a date. The dated header was exercised offscreen in six languages and both appearances.
- `python3 scripts/test.py` under the shared gate lock: 5,780 native tests passed, 0 failed, 70 skipped on the rerun. The first run failed only the WebKit replaced-navigation test (“Cannot open file”); it passed in isolation and in the full rerun without edits.
- `python3 scripts/check_code_health.py`: all four changed Swift files met the ratchet.
- Media, live Steam, reference-render and snapshot cases were skipped; no desktop visual check or Release build.

## 2026-12-01 — Menu bar playlist controls and badge contrast

- The five focused controller, render, playlist and scheduler suites passed all 151 tests, including saved list, smart query and Day and night plans on a second display.
- Offscreen SwiftUI renders inspected in light and dark. Default text contrast measured 4.63:1 while running, 13.16:1 paused in light and 8.14:1 paused in dark. The render suite also checks custom accents, tones and seasons.
- python3 scripts/test.py passed the Python gate and 5,721 native tests. 70 cases skipped, including private media, live Steam and opt-in render checks. Xcode reported two main-thread runtime warnings. Live desktop interaction was not exercised.
