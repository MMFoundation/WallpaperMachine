"""Canonical repository paths, so no script re-derives them from `__file__`.

Two rules the layout depends on:

* `BUILD` (`build/` on the startup disk, or an internal cache directory when the
  checkout lives on an external macOS volume) holds Xcode derived data and built
  products, nothing else.
* `artifacts/` holds every piece of test or verification evidence. It is
  Git-ignored and disposable; `scripts/clean.py` removes it.
"""
import hashlib
import os
from pathlib import Path
import sys

ROOT = Path(__file__).resolve().parents[2]
# Other checkouts may share the configured parent, including under a local build/ tree.
CHECKOUT_CACHE_SUFFIX = ".wm-derived"


def is_external_macos_checkout(root=ROOT, home=None):
    """Whether `root` is mounted on a different volume than the macOS home/startup disk.

    Xcode's hosted unit-test runner launches the ad-hoc-signed `WallpaperMachine.app`
    as its own TCC responsible process. Each rebuild produces a new ad-hoc CDHash, so
    keeping `-derivedDataPath` on an external `/Volumes/...` disk would trigger a new
    `kTCCServiceSystemPolicyRemovableVolumes` prompt on every test run.
    """
    if sys.platform != "darwin":
        return False
    try:
        target_home = Path.home() if home is None else Path(home)
        return os.stat(root).st_dev != os.stat(target_home).st_dev
    except OSError:
        return False


def checkout_cache_name(root):
    """Two worktrees with the same folder name must never share a built app."""
    checkout = Path(root).resolve()
    digest = hashlib.sha256(os.fsencode(checkout)).hexdigest()[:16]
    return f"{checkout.name}-{digest}{CHECKOUT_CACHE_SUFFIX}"


def resolve_build_dir(root=ROOT, environ=None, home=None):
    """Give Xcode a private directory, even when the configured *parent* is shared."""
    env = os.environ if environ is None else environ
    override = env.get("WALLPAPER_MACHINE_BUILD_DIR", "").strip()
    if override:
        parent = (Path(root) / Path(override).expanduser()).resolve()
    elif is_external_macos_checkout(root, home=home):
        target_home = Path.home() if home is None else Path(home)
        parent = target_home / "Library/Caches/WallpaperMachine/DerivedData"
    else:
        return Path(root) / "build"
    return parent / checkout_cache_name(root)


APP = ROOT / "App"
EXTENSION = ROOT / "Extension"
SHARED = ROOT / "Shared"
TESTS = ROOT / "Tests"

# Swift bindings written by `uniffi-bindgen` during `scripts/build.py`.
GENERATED_BRIDGE = APP / "Bridge/Generated"

# The renderer: the Rust workspace (Shader, Core, Bridge; cargo's target/ is here) and
# the C++ areas, among them the scene engine the core crate builds with CMake.
RENDERER = ROOT / "Renderer"
ENGINE = RENDERER / "Engine"

# Vendored third-party code only, each item with its own license; provenance.json
# records where every vendored item and the project's imported code came from.
THIRD_PARTY = ROOT / "ThirdParty"
PROVENANCE = THIRD_PARTY / "provenance.json"

PROJECT_YML = ROOT / "project.yml"
XCODEPROJ = ROOT / "WallpaperMachine.xcodeproj"

BUILD = resolve_build_dir()
PRODUCTS = BUILD / "Build/Products"

ARTIFACTS = ROOT / "artifacts"
TEST_ARTIFACTS = ARTIFACTS / "tests"
# Full tool logs from scripts/build.py; the terminal only shows their failures.
BUILD_ARTIFACTS = ARTIFACTS / "build"
RENDERER_ARTIFACTS = ARTIFACTS / "renderer"
# One folder per scripts/check_code_health.py run, each with its report.json.
CODE_HEALTH_ARTIFACTS = ARTIFACTS / "code-health"


def app_bundle(configuration="Debug"):
    """Path of the built application for a build configuration."""
    return PRODUCTS / configuration / "WallpaperMachine.app"


def main_checkout(root=ROOT):
    """The main checkout a tree belongs to: itself, or the one a worktree was made from."""
    import subprocess

    result = subprocess.run(["git", "-C", str(root), "rev-parse", "--path-format=absolute", "--git-common-dir"],
                            capture_output=True, text=True)
    return Path(result.stdout.strip()).parent if result.returncode == 0 else Path(root)
