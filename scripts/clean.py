#!/usr/bin/env python3
"""Remove testing and build byproducts.

Default pass deletes only regenerable evidence: `artifacts/`, stray result bundles
and logs left in `build/`, `__pycache__` directories, and `.DS_Store` files. Xcode's
derived data and the built app survive unless `--derived` or `--all` is requested,
because `build/Build/Products/Release/WallpaperMachine.app` is the locally
delivered app. See docs/testing/README.md for the evidence policy.
`--user-assets` is separate from all of that: it deletes the regenerable bridge each
wallpaper keeps inside its own folder, which is live wallpaper state rather than a
byproduct, and so is never touched by the default pass or by `--all`. The bridge is
rebuilt from managed storage the next time the wallpaper loads, so nothing is lost.

`--worktrees` looks past this checkout: it lists the build output (`build/`,
`Renderer/target` and `artifacts/renderer/bin`, several GB each) of the repository's
other worktrees that nobody has used for `--idle-days`, and deletes it only with
`--apply`. The worktrees, their sources and their uncommitted work stay; the next build
there starts cold. The main checkout, this one and any worktree a running process names
are always skipped.

`--managed-user-assets` is the destructive one: it deletes the app's own copies of the
files the user imported for `file` and `directory` wallpaper properties. Those copies
are the system of record and nothing regenerates them, so no other flag — not
`--all`, not `--derived`, not `--user-assets` — ever reaches them.
"""
import argparse
import os
from pathlib import Path
import re
import shutil
import subprocess
import time

from lib.glyphs import markers
from lib.paths import ARTIFACTS, BUILD, ROOT

MARK = markers()

# Xcode owns these entries under build/. Anything else there is a stray byproduct:
# an ad-hoc derived-data tree, a saved .app snapshot, a result bundle, or a log.
PRODUCTS_DIR = "Build"
DERIVED_CACHES = (
    "ModuleCache.noindex",
    "Index.noindex",
    "CompilationCache.noindex",
    "ExplicitPrecompiledModules",
    "SDKExplicitPrecompiledModules",
    "SDKStatCaches.noindex",
    "SourcePackages",
    "XCBuildData",
    "Symbols",
    "TextIndex",
    "Logs",
    "TestResults",
    "info.plist",
    "LogStoreManifest.plist",
)

# Round 6 staged user picks here and nowhere else. Round 7 made this a derived bridge
# onto MANAGED_USER_ASSETS_DIR, kept inside the project only because WebKit grants a
# page read access below its project directory and nowhere else.
USER_ASSETS_DIR = ".mwe-user-assets"
# The app's own copies, mirroring ClientPaths.userAssetsURL. Deliberately not under
# any directory named Cache: nothing regenerates these.
MANAGED_USER_ASSETS_DIR = "UserAssets"
STEAM_WORKSHOP = "Library/Application Support/Steam/steamapps/workshop/content/431960"


def evidence():
    """Regenerable evidence, wherever a script or an older layout left it."""
    if ARTIFACTS.exists():
        yield ARTIFACTS
    if BUILD.is_dir():
        for child in sorted(BUILD.iterdir()):
            if child.name not in DERIVED_CACHES and child.name != PRODUCTS_DIR:
                yield child
    for pattern in ("**/__pycache__", "**/.DS_Store"):
        for path in sorted(ROOT.glob(pattern)):
            if BUILD not in path.parents:
                yield path


def derived():
    for name in DERIVED_CACHES:
        path = BUILD / name
        if path.exists():
            yield path


def support_root():
    """The app's data directory, mirroring ClientPaths.supportURL."""
    override = os.environ.get("WALLPAPER_MACHINE_HOME")
    if override:
        return Path(override)
    return Path.home() / "Library/Application Support/WallpaperMachine"


def user_assets():
    """The regenerable bridge each wallpaper keeps in its own folder.

    Live wallpaper state, not a byproduct, so no other pass touches it. Since round 7
    this is derived: every entry is a link onto the app's own copy under
    `MANAGED_USER_ASSETS_DIR`, and the next load of the wallpaper rebuilds whatever
    this removes. The user's originals were never at risk and still are not.
    """
    for root in (support_root() / "Library", Path.home() / STEAM_WORKSHOP):
        if not root.is_dir():
            continue
        for project in sorted(root.iterdir()):
            staging = project / USER_ASSETS_DIR
            if staging.is_dir():
                yield staging


def managed_user_assets():
    """The app's own copies of the files the user imported.

    Nothing regenerates these: once the user's original has moved or gone, this is the
    only copy the wallpaper has. Reached only by the flag that says so in as many words.
    """
    managed = support_root() / MANAGED_USER_ASSETS_DIR
    if managed.is_dir():
        yield managed


# What a build regenerates in any checkout. Never a whole `artifacts/`: another worktree's
# evidence may be the only record of its work.
WORKTREE_BUILD_OUTPUT = ("build", "Renderer/target", "artifacts/renderer/bin")


def git(directory, *arguments):
    """Git's output for `directory`, whatever checkout a hook's GIT_DIR points at."""
    environment = {name: value for name, value in os.environ.items() if not name.startswith("GIT_")}
    return subprocess.check_output(["git", "--no-optional-locks", "-C", str(directory), *arguments],
                                   text=True, errors="surrogateescape", env=environment)


def other_worktrees(root):
    """The repository's linked worktrees except `root`; Git lists the main checkout first."""
    entries = git(root, "worktree", "list", "--porcelain").strip().split("\n\n")[1:]
    for lines in map(str.splitlines, entries):
        path = Path(lines[0].removeprefix("worktree "))
        if any(line.split(" ")[0] == "locked" for line in lines) or not path.is_dir():
            continue
        if path.resolve() != Path(root).resolve():
            yield path


def build_output(worktree):
    """The worktree's own build output; nothing that a link anywhere in the path leads to."""
    paths = [worktree / name for name in WORKTREE_BUILD_OUTPUT]
    return [path for path in paths if path.is_dir() and path.resolve() == worktree.resolve() / path.relative_to(worktree)]


def activity(worktree):
    """Paths whose modification times show a commit, checkout, edit, deletion or build."""
    administration = Path(git(worktree, "rev-parse", "--absolute-git-dir").strip())
    yield from (administration / "HEAD", administration / "index", administration / "logs/HEAD")
    changed = git(worktree, "status", "--porcelain", "-z", "--no-renames", "--untracked-files=all")
    for entry in filter(None, changed.split("\0")):
        path = worktree / entry[3:]
        while not os.path.lexists(path):  # deleted: the directory it left has the time
            path = path.parent
        yield path
    for output in build_output(worktree):
        yield output
        yield from output.rglob("*")


def used_since(worktree, moment):
    for path in activity(worktree):
        try:
            if path.lstat().st_mtime > moment:
                return True
        except FileNotFoundError:
            continue  # a build tidying up after itself
    return False


def in_use(worktree):
    """Whether a running process (a build, a test host, the built app) names `worktree`."""
    pattern = re.escape(str(worktree)) + "(/|$| )"
    return subprocess.run(["pgrep", "-f", pattern], stdout=subprocess.DEVNULL).returncode == 0


def idle(worktree, days):
    return not in_use(worktree) and not used_since(worktree, time.time() - days * 86400)


def label(path):
    """Repository-relative where possible, `~`-relative for the user's own library."""
    for base, prefix in ((ROOT, Path()), (Path.home(), Path("~"))):
        try:
            return prefix / path.relative_to(base)
        except ValueError:
            continue
    return path


def reclaimable(path):
    """Bytes an unlink actually frees. A file with other hard links onto it frees none,
    which is how every staged user asset on the same volume as its source is held."""
    try:
        status = path.lstat()
    except FileNotFoundError:
        return 0  # A concurrent cleanup may already have removed this candidate.
    return status.st_size if status.st_nlink == 1 else 0


def independent_targets(paths):
    """Each lexical path once, omitting children already covered by a parent.

    Do not resolve symbolic links: cleaning a link must never name its target.
    """
    accepted = []
    for path in sorted({Path(os.path.abspath(path)) for path in paths}, key=lambda p: (len(p.parts), str(p))):
        if not any(parent == path or parent in path.parents for parent in accepted):
            accepted.append(path)
    return accepted


def remove(paths, dry_run):
    total = 0
    for path in independent_targets(paths):
        if not path.exists() and not path.is_symlink():
            continue
        directory = path.is_dir() and not path.is_symlink()
        size = sum(reclaimable(file) for file in path.rglob("*") if file.is_file() or file.is_symlink()) if directory else reclaimable(path)
        total += size
        print(f"{MARK.step} {'would remove' if dry_run else 'removing'} {label(path)} ({size / 1e9:.2f} GB)")
        if not dry_run:
            try:
                shutil.rmtree(path) if directory else path.unlink(missing_ok=True)
            except FileNotFoundError:
                pass
    return total


def clean_worktrees(idle_days, dry_run):
    """List or remove the build output of idle worktrees, checking each just before its turn."""
    total = found = 0
    for worktree in other_worktrees(ROOT):
        output = build_output(worktree)
        if output and idle(worktree, idle_days):
            found += 1
            total += remove(output, dry_run)
    if not found:
        print(f"{MARK.ok} No worktree idle for {idle_days} days holds build output.")
    else:
        print(f"{MARK.ok} {'Would reclaim' if dry_run else 'Reclaimed'} {total / 1e9:.2f} GB"
              + (" (add --apply to delete)" if dry_run else ""))
    return 0


def selected_targets(args):
    """What the flags select in this checkout and the user's library."""
    targets = list(evidence())
    if args.all:
        targets = [path for path in targets if BUILD not in path.parents and path != BUILD]
        if BUILD.exists():
            targets.append(BUILD)
    elif args.derived:
        targets += list(derived())
    if args.user_assets:
        targets += list(user_assets())
    if args.managed_user_assets:
        targets += list(managed_user_assets())
    return targets


def check_worktree_flags(parser, args):
    if args.apply and not args.worktrees:
        parser.error("--apply belongs to --worktrees")
    if args.idle_days < 1:
        parser.error("--idle-days must be at least 1")
    if args.worktrees and any((args.all, args.derived, args.user_assets, args.managed_user_assets)):
        parser.error("--worktrees cleans only other worktrees; run the other flags separately")


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--derived", action="store_true", help="Also clear Xcode's derived-data caches under build/.")
    parser.add_argument("--all", action="store_true", help="Remove build/ entirely, including the built app.")
    parser.add_argument("--dry-run", action="store_true", help="List what would be removed and exit.")
    parser.add_argument("--user-assets", action="store_true",
                        help="Also remove the regenerable in-project bridge for file/directory "
                             "wallpaper properties. The app rebuilds it from managed storage on "
                             "the next load, so nothing the user imported is lost.")
    parser.add_argument("--managed-user-assets", action="store_true",
                        help="DESTRUCTIVE: also delete the app's own copies of the files the user "
                             "imported for file/directory wallpaper properties. Nothing "
                             "regenerates these; an import whose original has since moved or been "
                             "deleted is gone for good. No other flag reaches them.")
    parser.add_argument("--worktrees", action="store_true",
                        help="Only list the build output of this repository's other, idle worktrees.")
    parser.add_argument("--idle-days", type=int, default=7, metavar="DAYS",
                        help="With --worktrees: how long a worktree must be unused (default 7, at least 1).")
    parser.add_argument("--apply", action="store_true", help="With --worktrees: delete what it lists.")
    args = parser.parse_args()
    check_worktree_flags(parser, args)
    if args.worktrees:
        return clean_worktrees(args.idle_days, dry_run=args.dry_run or not args.apply)
    targets = selected_targets(args)
    if not targets:
        print(f"{MARK.ok} Nothing to remove.")
        return 0
    total = remove(targets, args.dry_run)
    verb = "Would reclaim" if args.dry_run else "Reclaimed"
    print(f"{MARK.ok} {verb} {total / 1e9:.2f} GB")
    if args.all and not args.dry_run:
        print(f"{MARK.warn} build/ is gone: rebuild with `python3 scripts/build.py --configuration Release` before running the app.")
    return 0


if __name__ == "__main__":
    raise SystemExit(main())
