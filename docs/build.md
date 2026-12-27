# Build and packaging

Run `python3 scripts/build.py --help` and `python3 scripts/package.py --help` for current flags.

## Prerequisites

For Nix installation, see [nix.md](nix.md).

- **Hardware / OS:** Apple Silicon (`arm64`), macOS 15.6+ with full Xcode 26 (`xcode-select`) and
  the Metal Toolchain (`xcodebuild -downloadComponent MetalToolchain`). App deployment target is
  macOS 15.0 (lock-screen extension activates on macOS 26+).
- **Homebrew renderer deps:** `brew install quickjs-ng libpng brotli lz4 nlohmann-json argparse`
- **Build tools:** `brew install rustup python cmake ninja pkg-config xcodegen` (Python 3.11+,
  Rust toolchain pinned by `Renderer/rust-toolchain.toml`).
- **Optional:** `brew install ccache`. When it is installed, the scripts reuse compiled C++ engine
  objects between build variants and worktrees. Build trees configured before it was installed need
  one clean configure to pick it up; `CCACHE_DISABLE=1` turns it off.

Quick start:

```sh
python3 scripts/build.py --configuration Release
python3 scripts/package.py --configuration Release --install
```

### Build output

Xcode normally puts derived data and the built app in `build/`. On macOS, checkouts on a
different volume from your home directory use a private subdirectory under
`~/Library/Caches/WallpaperMachine/DerivedData/`. This keeps the test host and its live
result bundle on the home volume. Finished test bundles return to `artifacts/tests/`.

Set `WALLPAPER_MACHINE_BUILD_DIR` to choose a **parent** for these private directories.
Relative paths start at the checkout root. Each checkout gets a separate subdirectory
so cleanup and packaging use the right app. Use the same setting for building, testing,
packaging and cleanup. The renderer always builds into `Renderer/target/` so Xcode and
the Swift bindings use the same library.

### Idle worktrees

Run `python3 scripts/clean.py --worktrees` for a read-only preview of `build/`,
`Renderer/target/` and `artifacts/renderer/bin/` in other linked checkouts. The default
idle period is seven days. Use `--idle-days 30` for a month. The main and current
checkouts and locked or busy worktrees are excluded. The script keeps tracked output,
nested repositories, private build caches and Xcode's `SourcePackages/` directory in
place. Process checks require `pgrep` and `lsof`. A failed process check skips the worktree.

`python3 scripts/clean.py --worktrees --apply` checks again and **moves** eligible
directories into private `*.wm-recovery` folders beside the worktrees. The preview and
apply lists may differ. Each folder retains the original relative paths. To restore,
move a directory back while the destination is absent. To reclaim space, review and
delete the recovery folder yourself. Moving output alone frees no disk space.
These operations include any locally built app in `build/` and leave other evidence
in `artifacts/` in place.

### Release signing

Published releases are signed with Developer ID (`DT6YQU64FF`), hardened runtime, secure
timestamp, and notarized/stapled on both the `.app` and `.dmg`. The designated requirement pins
team ID `DT6YQU64FF` (not a specific leaf certificate) so macOS preserves Keychain, System Audio,
and Apple Events permissions across updates.
