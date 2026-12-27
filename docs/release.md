# Release process

CI workflows live in `.github/workflows/` (`version.yml`, `build.yml`, `release.yml`,
`rehearsal.yml`); release scripts live in `scripts/` (`bump_version.py`, `release_notes.py`,
`publish_release.py`, `sparkle_release.py`, `update_manifest.py`, `update_nix_release.py`).

## Release specs in commit messages

A standalone line in a pushed commit message (or squash-merge body) triggers the Version workflow:

- `release: patch` / `release: minor` / `release: major` / `release: x.y.z`

Never add a `release:` line unless cutting a release. Never edit versions in `project.yml` by hand.

## Release notes

Set the repository Actions secret `OPENAI_API_KEY` to a project key with access to
`gpt-6.3-astra`. Version and Build expose it only to the steps that generate notes.
For local previews, set the same environment variable and run
`python3 scripts/release_notes.py --ai --tag vX.Y.Z --to HEAD` with the intended version.
This calls the OpenAI Responses API and incurs API usage. Leave `RELEASE_NOTES_API_BASE`
unset. The previous gateway key is no longer used.

The script sends the selected commit text to OpenAI and requests structured English,
Simplified Chinese and Korean notes with storage disabled. It checks translations
and commit references before writing. A recorded localized section is reused without
a model call. Failed or incomplete responses stop publication.

## Hotfix releases

To ship an urgent fix without unreleased commits on `main`:

### Emergency patch release for someone else (agents)

1. Identify the latest release tag (`git describe --tags --abbrev=0`).
2. Create `hotfix/<next-patch>` from that tag (never from `main`).
3. Put only the minimal fix and its regression test on the hotfix branch.
4. Run the full verification gate (`python3 scripts/test.py`, plus Rust/renderer checks if touched).
5. Commit with a standalone `release: patch` line in the commit body.
6. Show the exact diff and commit message to the developer; push the `hotfix/<x.y.z>` branch only
   after explicit confirmation. Never push, squash, or rebase `main` for a hotfix — CI releases it
   and merges it back into `main`.

### Build (`build.yml`)

Called by `version.yml`, `release.yml`, and `rehearsal.yml` (`workflow_call`). Compiles the app
icon on `macos-26-intel` (working around Xcode 26 `actool` crashes on macOS 15), builds/signs/notarizes
the app on the `namespace-profile-wallpapermachine-build` Namespace runner (macOS 15 with
Xcode 26), then publishes the release and updates the Nix pin on `ubuntu-latest`.

### Release compiler cache

Daily runs keep the renderer and C++ caches warm. The extra Xcode Release build and its
snapshot restore are off by default. The build summary records the elapsed time under
`xcodebuild-Release`, including cold builds.

If cold builds slow down releases, set the repository Actions variable
`WALLPAPER_MACHINE_RELEASE_COMPILER_CACHE` to `true`. Run **Warm caches** on `main` or wait
for its next scheduled run. Only the macOS 15 job on `main` can save a compiler snapshot.
A release without a compatible snapshot builds from source. Remove the variable to turn
off both warming and restoring. Local `scripts/build.py --compiler-cache` is independent.

## Recovering a failed release

Published tags are never moved or deleted, and an existing `CHANGELOG.md` section for a tagged
version is never extended. Fix the issue and ship the next patch version.
