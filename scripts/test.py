#!/usr/bin/env python3
"""Run non-interactive native tests; desktop automation requires --ui.

Order: the Python script tests in `scripts/tests/`, then `xcodegen generate`, then
the Swift test bundle. Result bundles and the full xcodebuild log land in
`artifacts/tests/` and are disposable; `scripts/clean.py` removes them. The terminal
only gets compile errors, failing tests and a one-line verdict; pass `--verbose` for
the raw stream. See docs/testing/README.md.

`--only` narrows the native run to test classes or methods
(`--only LibraryStoreTests --only WorkshopSearchTests/testPagination`) for quick
iteration on a small change; the full gate is still the default and the final word.
`--python-only` runs just the script tests, which need no Xcode; the Checks workflow
runs it on Linux for every pull request into `main`.

Opt-in layers are off by default and are requested through the environment:
`WALLPAPER_MACHINE_MEDIA_TESTS=1` (real video decoding) and
`WALLPAPER_MACHINE_NETWORK_TESTS=1` (live Steam pages and temporary native SteamCMD install;
with `WALLPAPER_MACHINE_STEAM_TOKEN_FILE=<file>` holding a QR sign-in's refresh token, also a
live download through the app's own Steam client).
`WALLPAPER_MACHINE_WEB_REFERENCE=<job file>` is not a layer of checks but the web page
renderer of `scripts/we_reference.py render`, which sets it.
"""
import argparse
from concurrent.futures import ThreadPoolExecutor
from datetime import datetime
import os
from pathlib import Path
import shutil
import subprocess
import sys

from lib.glyphs import markers
from lib.paths import BUILD, ROOT, TEST_ARTIFACTS, XCODEPROJ
from lib.xcode import run_quiet, test_summary

MARK = markers()
SCRIPT_TESTS = sorted((ROOT / "scripts/tests").glob("test_*.py"))
NATIVE_TARGET = "WallpaperMachineTests"
UI_TARGET = "WallpaperMachineUITests"

# Opt-in test layers. xcodebuild does not hand its own environment to the hosted test
# process; `TEST_RUNNER_`-prefixed variables are forwarded with the prefix stripped,
# which is what makes these reach the tests that gate themselves on them.
OPT_IN_VARIABLES = (
    "WALLPAPER_MACHINE_MEDIA_TESTS", "WALLPAPER_MACHINE_NETWORK_TESTS", "WALLPAPER_MACHINE_WEB_REFERENCE",
    "WALLPAPER_MACHINE_STEAM_TOKEN_FILE",
)

# Xcode's thread performance checker runs inside the test host, and its report of a
# priority inversion is symbolicated on the main thread; under the gate's load that
# has held tests past their time allowance. AppKit raises one itself: the first time
# a focused text field with unchecked text is removed, the main thread waits for its
# data detectors to load. Only the inversion reports are turned off.
TEST_HOST_VARIABLES = {"PERFC_DISABLE_PRIORITY_INVERSIONS": "1"}

# Result bundles are tens of megabytes each and only the newest ones are ever read.
KEPT_RESULT_BUNDLES = 5


def test_identifiers(target, only):
    """`-only-testing:` identifiers for a target, given `Class` or `Class/method` names."""
    identifiers = []
    for entry in only or ():
        name = entry.strip().strip("/")
        if not name:
            continue
        if name.startswith(target + "/"):
            name = name[len(target) + 1:]
        identifiers.append(f"{target}/{name}")
    return identifiers or [target]


def test_host_environment(environ):
    """`environ` with the test host's own variables and the opt-in layers forwarded to it."""
    env = dict(environ)
    for name, value in TEST_HOST_VARIABLES.items():
        env["TEST_RUNNER_" + name] = value
    for name in OPT_IN_VARIABLES:
        if name in env:
            env["TEST_RUNNER_" + name] = env[name]
    return env


def execution_allowance(environ):
    """Per-test execution budget in seconds for the selected test layer."""
    if environ.get("WALLPAPER_MACHINE_WEB_REFERENCE"):
        return "3600"
    return "660" if environ.get("WALLPAPER_MACHINE_NETWORK_TESTS") == "1" else "90"


def xcodebuild_command(scheme, target, result, only=None, parallel=True):
    command = [
        "xcodebuild", "-project", str(XCODEPROJ),
        "-scheme", scheme, "-configuration", "Debug", "-derivedDataPath", str(BUILD),
        "-destination", "platform=macOS,arch=arm64", "-resultBundlePath", str(result),
    ]
    command += ["-only-testing:" + identifier for identifier in test_identifiers(target, only)]
    # Test classes run in parallel worker processes. Every suite already isolates its
    # state through `WALLPAPER_MACHINE_HOME`, temporary directories and per-test
    # `UserDefaults` suites, so workers do not share a home, a preferences domain or a
    # staging tree. Most of the wall clock is spent waiting on debounce intervals and
    # child-process reaping, which overlaps well.
    command += ["-parallel-testing-enabled", "YES" if parallel else "NO"]
    allowance = execution_allowance(os.environ)
    command += ["-maximum-test-execution-time-allowance", allowance, "-test-timeouts-enabled", "YES", "test"]
    return command


def prune_result_bundles(keep=KEPT_RESULT_BUNDLES, directory=TEST_ARTIFACTS):
    """Keep the newest timestamped bundles and logs across native and UI runs."""
    bundles = sorted((entry for entry in directory.glob("*.xcresult") if entry.is_dir()),
                     key=lambda entry: (entry.stem.partition("-")[2], entry.name), reverse=True)
    for stale in bundles[keep:]:
        shutil.rmtree(stale, ignore_errors=True)
        stale.with_suffix(".log").unlink(missing_ok=True)
    return bundles[keep:]


def script_test_environment(environ):
    """Keep Git fixtures independent of hooks, signing and inherited repository paths."""
    env = {name: value for name, value in environ.items() if not name.startswith("GIT_")}
    env.update(GIT_CONFIG_GLOBAL=os.devnull, GIT_CONFIG_NOSYSTEM="1")
    return env


def run_script_tests(modules=SCRIPT_TESTS, verbose=False):
    """Run the Python script tests side by side; the first failing module's exit status, or 0."""
    # Every module isolates itself in temporary directories, so they run side by
    # side; the gate waits for the slowest one instead of their sum. unittest
    # reports on stderr; the scripts under test chatter on stdout. Keep both
    # unless something failed, and print one line per module in a fixed order.
    env = script_test_environment(os.environ)
    with ThreadPoolExecutor(max_workers=os.cpu_count() or 4) as pool:
        runs = list(pool.map(lambda module: subprocess.run(
            [sys.executable, str(module)], cwd=ROOT, env=env, capture_output=True, text=True, errors="replace"),
            modules))
    failed_modules = []
    for module, script_tests in zip(modules, runs):
        if script_tests.returncode != 0 or verbose:
            sys.stdout.write(script_tests.stdout)
            sys.stdout.write(script_tests.stderr)
        if script_tests.returncode != 0:
            print(f"{MARK.missing} {module.relative_to(ROOT)} failed", flush=True)
            failed_modules.append(script_tests.returncode)
            continue
        ran = next((line for line in script_tests.stderr.splitlines() if line.startswith("Ran ")), "ran")
        print(f"{MARK.ok} {module.relative_to(ROOT)}: {ran}", flush=True)
    return failed_modules[0] if failed_modules else 0


def existing_ancestor(path):
    """Nearest existing path at or above `path`."""
    candidate = Path(path)
    while not candidate.exists() and candidate != candidate.parent:
        candidate = candidate.parent
    return candidate


def same_volume(first, second):
    """Whether two paths (or their nearest existing parents) reside on the same filesystem."""
    try:
        return os.stat(existing_ancestor(first)).st_dev == os.stat(existing_ancestor(second)).st_dev
    except OSError:
        return True


def prepare_live_result(result, relocated):
    """Return the path `xcodebuild` writes its `.xcresult` bundle to during the run."""
    if not relocated:
        return result
    staged = BUILD / "TestResults" / result.name
    staged.parent.mkdir(parents=True, exist_ok=True)
    if os.path.lexists(staged):
        raise FileExistsError(staged)
    return staged


def publish_live_result(live_result, result, relocated):
    """Move a relocated `.xcresult` bundle back into `artifacts/tests/`."""
    if relocated and live_result.exists():
        if os.path.lexists(result):
            raise FileExistsError(result)
        shutil.move(str(live_result), str(result))


def run_native_tests(scheme, target, result, only, parallel, verbose):
    """Run `xcodebuild test`, staging host-visible paths on `BUILD`'s volume when relocated."""
    BUILD.mkdir(parents=True, exist_ok=True)
    relocated = not same_volume(ROOT, BUILD)
    live_result = prepare_live_result(result, relocated)
    command = xcodebuild_command(scheme, target, live_result, only, parallel=parallel)
    env = test_host_environment(os.environ)
    xcode_cwd = BUILD if relocated else ROOT
    if relocated:
        env["PWD"] = str(xcode_cwd)
    try:
        return run_quiet(command, result.with_suffix(".log"), cwd=xcode_cwd, env=env, verbose=verbose)
    finally:
        publish_live_result(live_result, result, relocated)


def build_parser():
    """CLI argument parser for `scripts/test.py`."""
    parser = argparse.ArgumentParser(description=__doc__, formatter_class=argparse.RawDescriptionHelpFormatter)
    parser.add_argument("--ui", action="store_true", help="Run desktop UI tests instead (takes over the desktop).")
    parser.add_argument(
        "--only", action="append", metavar="CLASS[/METHOD]",
        help="Run only this native test class or method (repeatable). Skips the Python script tests.",
    )
    parser.add_argument(
        "--python-only", action="store_true",
        help="Run only the Python script tests (no Xcode needed; the pull request check on Linux).",
    )
    parser.add_argument(
        "--serial", action="store_true",
        help="Run test classes one at a time instead of in parallel (for diagnosing interference).",
    )
    parser.add_argument(
        "--verbose", action="store_true",
        help="Echo the whole xcodebuild stream instead of only failures; the log gets it either way.",
    )
    return parser


def print_native_notices(args):
    """Print pre-flight warnings for `--ui` or `--only` runs."""
    if args.ui:
        print(f"{MARK.warn} Desktop automation explicitly enabled: do not use the mouse or keyboard during this run.", flush=True)
    if args.only:
        print(f"{MARK.warn} Targeted run ({', '.join(args.only)}): not a substitute for the full gate.", flush=True)


def report_native_outcome(result, completed, log):
    """Print parsed `.xcresult` summary lines and the test evidence path."""
    failed = None
    if (result / "Info.plist").exists():
        lines, failed = test_summary(result, cwd=ROOT)
        for line in lines:
            print(line, flush=True)
    status = MARK.ok if completed.returncode == 0 and not failed else MARK.missing
    print(f"{status} Test evidence: {result} (log: {log.name})", flush=True)
    return completed.returncode or int(bool(failed))


def main():
    parser = build_parser()
    args = parser.parse_args()
    if args.python_only:
        if args.ui or args.only:
            parser.error("--python-only runs no native tests; drop --ui and --only")
        return run_script_tests(verbose=args.verbose)
    print_native_notices(args)
    if not args.only:
        failed = run_script_tests(verbose=args.verbose)
        if failed:
            return failed
    subprocess.run(["xcodegen", "generate", "--use-cache", "--quiet"], cwd=ROOT, check=True)
    TEST_ARTIFACTS.mkdir(parents=True, exist_ok=True)
    scheme = "WallpaperMachineUI" if args.ui else "WallpaperMachine"
    target = UI_TARGET if args.ui else NATIVE_TARGET
    prefix = "UI-" if args.ui else "Tests-"
    result = TEST_ARTIFACTS / (prefix + datetime.now().strftime("%Y%m%d-%H%M%S-%f") + ".xcresult")
    completed, log = run_native_tests(
        scheme, target, result, args.only, parallel=not (args.serial or args.ui), verbose=args.verbose)
    status = report_native_outcome(result, completed, log)
    prune_result_bundles()
    return status


if __name__ == "__main__":
    raise SystemExit(main())
