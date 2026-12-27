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

`--worktrees` previews build output in other idle worktrees. Add `--apply` to move
eligible output to private recovery folders beside those worktrees. Review the
reported folders before deleting them to reclaim space. No files are deleted in
worktree mode. The next build in a cleaned worktree starts cold.

`--managed-user-assets` is the destructive one: it deletes the app's own copies of the
files the user imported for `file` and `directory` wallpaper properties. Those copies
are the system of record and nothing regenerates them, so no other flag — not
`--all`, not `--derived`, not `--user-assets` — ever reaches them.
"""
import argparse
import errno
import os
from pathlib import Path
import shutil
import stat
import subprocess
import tempfile
import time

from lib.glyphs import markers
from lib.paths import ARTIFACTS, BUILD, ROOT, checkout_cache_name
from lib.worktree_cleanup import (
    PRIVATE_DIRECTORIES, RECOVERY_SUFFIX, WORKTREE_BUILD_OUTPUT, KeepWorktree, ProtectedOutput,
    build_output, check_ignored, checked_admin, git_path, in_use,
    inspect_output, other_worktrees, output_directories, park, repository_names, used_since,
)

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


def overlaps(first, second):
    """Removing an ancestor is as destructive as removing a protected path directly."""
    return first.is_relative_to(second) or second.is_relative_to(first)


def owned_build_root(path):
    if path.is_symlink() or not path.is_dir():
        return False
    return not repository_names(child.name for child in path.iterdir())


def build_roots():
    """Only owned directories. Never treat an override's parent as disposable."""
    local = ROOT / "build"
    candidates = [BUILD] if BUILD == local or BUILD.name == checkout_cache_name(ROOT) else []
    # A configured cache inside build/ can also contain products of other worktrees.
    # In that case clean just our dedicated subdirectory, including under --all.
    if not overlaps(local, BUILD):
        candidates.append(local)
    return tuple(path for path in candidates if owned_build_root(path))


def is_inside_any(path, roots):
    """Whether `path` equals or sits inside any directory in `roots`."""
    return any(path == root or root in path.parents for root in roots)


def stray_build_entries(build_dir):
    """Stray non-Xcode entries inside a single `build/` directory."""
    for child in sorted(build_dir.iterdir()):
        if child.name not in DERIVED_CACHES and child.name != PRODUCTS_DIR:
            yield child


def stray_checkout_entries(roots):
    """Python bytecode caches and `.DS_Store` files outside `build/`."""
    for pattern in ("**/__pycache__", "**/.DS_Store"):
        for path in sorted(ROOT.glob(pattern)):
            if any(directory.name.endswith(PRIVATE_DIRECTORIES) for directory in path.parents):
                continue
            if not any(overlaps(path, root) for root in roots):
                yield path


def evidence():
    """Regenerable evidence, wherever a script or an older layout left it."""
    if ARTIFACTS.exists() and not overlaps(ARTIFACTS, BUILD):
        yield ARTIFACTS
    roots = build_roots()
    for build_dir in roots:
        yield from stray_build_entries(build_dir)
    yield from stray_checkout_entries((ROOT / "build", BUILD))


def derived():
    for build_dir in build_roots():
        for name in DERIVED_CACHES:
            path = build_dir / name
            if path.exists():
                yield path


def support_root():
    """The app's data directory, mirroring ClientPaths.supportURL."""
    override = os.environ.get("WALLPAPER_MACHINE_HOME")
    if override:
        return Path(override)
    return Path.home() / "Library/Application Support/WallpaperMachine"


def asset_bridges(root):
    for project in sorted(root.iterdir()):
        staging = project / USER_ASSETS_DIR
        if staging.is_dir():
            yield staging


def user_assets():
    """The regenerable bridge each wallpaper keeps in its own folder.

    Live wallpaper state, not a byproduct, so no other pass touches it. Since round 7
    this is derived: every entry is a link onto the app's own copy under
    `MANAGED_USER_ASSETS_DIR`, and the next load of the wallpaper rebuilds whatever
    this removes. The user's originals were never at risk and still are not.
    """
    for root in (support_root() / "Library", Path.home() / STEAM_WORKSHOP):
        if root.is_dir():
            yield from asset_bridges(root)


def managed_user_assets():
    """The app's own copies of the files the user imported.

    Nothing regenerates these: once the user's original has moved or gone, this is the
    only copy the wallpaper has. Reached only by the flag that says so in as many words.
    """
    managed = support_root() / MANAGED_USER_ASSETS_DIR
    if managed.is_dir():
        yield managed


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


def target_status(path):
    try:
        return path.lstat()
    except FileNotFoundError:
        return None


def same_target(path, expected):
    """A different directory at the same path is outside this cleanup request."""
    current = target_status(path)
    if current is None:
        return False
    if not os.path.samestat(current, expected):
        raise OSError(errno.EBUSY, "cleanup target changed during inspection", str(path))
    return True


def retryable(error):
    return isinstance(error, FileNotFoundError) or error.errno == errno.ENOTEMPTY


def remove_tree(path, expected, attempts=3):
    """Remove a directory tree, retrying transient `ENOTEMPTY` races (such as macOS
    Finder or Spotlight writing `.DS_Store` on external volumes during deletion)."""
    for attempt in range(attempts):
        if not same_target(path, expected):
            return
        try:
            shutil.rmtree(path)
            return
        except OSError as error:
            if isinstance(error, FileNotFoundError) and not os.path.lexists(path):
                return
            if not retryable(error) or attempt + 1 >= attempts:
                raise


def output_size(path, directory):
    if not directory:
        return reclaimable(path)
    return sum(reclaimable(file) for file in path.rglob("*") if file.is_file() or file.is_symlink())


def remove_entry(path, expected):
    if stat.S_ISDIR(expected.st_mode):
        remove_tree(path, expected)
    elif same_target(path, expected):
        path.unlink(missing_ok=True)


def remove(paths, dry_run):
    total = 0
    for path in independent_targets(paths):
        expected = target_status(path)
        if expected is None:
            continue
        size = output_size(path, stat.S_ISDIR(expected.st_mode))
        total += size
        print(f"{MARK.step} {'would remove' if dry_run else 'removing'} {label(path)} ({size / 1e9:.2f} GB)")
        if not dry_run:
            remove_entry(path, expected)
    return total


def verify_idle(worktree, common, cutoff):
    if in_use(worktree):
        raise KeepWorktree("active or process check inconclusive")
    admin = checked_admin(worktree, common)
    if used_since(worktree, admin, cutoff):
        raise KeepWorktree("recent Git activity or edits")


def worktree_targets(worktree):
    """Xcode can place source checkouts in SourcePackages. Leave that entire directory in place."""
    for path in build_output(worktree):
        if path.name == "build" and os.path.lexists(path / "SourcePackages"):
            names = [PRODUCTS_DIR, *[name for name in DERIVED_CACHES if name != "SourcePackages"]]
            yield from build_output(path, names)
        else:
            yield path


def idle_output(worktree, common, cutoff):
    paths = list(worktree_targets(worktree))
    if not paths:
        return []
    checked_admin(worktree, common)
    protected = (support_root().resolve(), BUILD.resolve(), ROOT.resolve())
    if any(overlaps(path, root) for path in paths for root in protected):
        raise KeepWorktree("app data or current checkout inside build output")
    outputs = []
    for path in paths:
        try:
            check_ignored(worktree, path)
            outputs.append(inspect_output(path, cutoff, reclaimable))
        except ProtectedOutput as error:
            print(f"{MARK.warn} Keeping {path}: {error}")
    verify_idle(worktree, common, cutoff)
    return outputs


def move_output(worktree, common, cutoff, outputs):
    """Recheck after sizing and between moves. A partial move is still recoverable."""
    backup = None
    for output in outputs:
        if output.path not in worktree_targets(worktree):
            raise KeepWorktree("output path changed")
        check_ignored(worktree, output.path)
        inspect_output(output.path, cutoff)
        verify_idle(worktree, common, cutoff)
        if backup is None:
            backup = Path(tempfile.mkdtemp(prefix=f"{worktree.name}-wm-output-", suffix=RECOVERY_SUFFIX,
                                           dir=worktree.parent))
            print(f"{MARK.step} Recovery folder: {backup}", flush=True)
        checked_admin(worktree, common)
        destination = park(worktree, output, backup)
        print(f"{MARK.step} Moved {output.path} to {destination}", flush=True)


def clean_worktrees(idle_days, dry_run):
    """Only a separate, deliberate action by the developer can permanently remove output."""
    cutoff = time.time() - idle_days * 86400
    common = git_path(ROOT, "--git-common-dir")
    total = 0
    for worktree in other_worktrees(ROOT):
        try:
            outputs = idle_output(worktree, common, cutoff)
            for output in outputs:
                total += output.size
                print(f"{MARK.step} Candidate {output.path} ({output.size / 1e9:.2f} GB)")
            if outputs and not dry_run:
                move_output(worktree, common, cutoff, outputs)
        except (KeepWorktree, OSError, subprocess.SubprocessError) as error:
            print(f"{MARK.warn} Skipping {worktree}: {error}")
    if dry_run:
        print(f"{MARK.ok} Preview of {total / 1e9:.2f} GB. Add --apply to move eligible output to recovery folders.")
    else:
        print(f"{MARK.ok} Review recovery folders before deleting them to reclaim space.")
    return 0


def all_build_targets(targets):
    """Replace per-entry `build/` targets with the full `build/` roots themselves."""
    roots = build_roots()
    kept = [path for path in targets if not is_inside_any(path, roots)]
    kept.extend(root for root in roots if root.exists())
    return kept


def contains_other_work(path):
    """A shared build parent can contain another checkout's output even with no override set."""
    if path.is_symlink() or not path.is_dir():
        return False
    if path != BUILD and path.name.endswith(PRIVATE_DIRECTORIES):
        return True
    try:
        for _ in output_directories(path):
            pass
    except ProtectedOutput:
        return True
    return False


def disposable_targets(paths):
    """Keep entire protected subtrees. Under --all the remaining build entries can still go."""
    roots = build_roots()
    protected = support_root().resolve()
    for path in independent_targets(paths):
        if overlaps(path.resolve(), protected):
            continue
        if not contains_other_work(path):
            yield path
        elif path in roots:
            yield from (child for child in path.iterdir() if not contains_other_work(child))
        else:
            print(f"{MARK.warn} Keeping {label(path)} because it contains a checkout, private build or recovery folder.")


def select_targets(args):
    """Collect cleanup targets requested by `args`."""
    targets = list(evidence())
    if args.all:
        targets = all_build_targets(targets)
    elif args.derived:
        targets += list(derived())
    # An override can overlap the app's data directory. No build flag grants
    # permission to delete live data, even via a parent of the support folder.
    targets = list(disposable_targets(targets))
    if args.user_assets:
        targets += list(user_assets())
    if args.managed_user_assets:
        targets += list(managed_user_assets())
    return targets


def check_worktree_flags(parser, args):
    worktree_options = args.apply or args.idle_days is not None
    if worktree_options and not args.worktrees:
        parser.error("--apply and --idle-days require --worktrees")
    if args.idle_days is not None and args.idle_days < 1:
        parser.error("--idle-days must be at least 1")
    if args.worktrees and any((args.all, args.derived, args.user_assets, args.managed_user_assets)):
        parser.error("--worktrees cleans only other worktrees; run the other flags separately")


def build_parser():
    """CLI argument parser for `scripts/clean.py`."""
    parser = argparse.ArgumentParser(description=__doc__, allow_abbrev=False)
    parser.add_argument("--derived", action="store_true", help="Also clear Xcode's derived-data caches under build/.")
    parser.add_argument("--all", action="store_true", help="Remove build output including the app, keeping nested checkouts.")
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
                        help="Preview other idle worktrees' output under " + ", ".join(WORKTREE_BUILD_OUTPUT) + ".")
    parser.add_argument("--idle-days", type=int, metavar="DAYS",
                        help="With --worktrees: how long a worktree must be unused (default 7, at least 1).")
    parser.add_argument("--apply", action="store_true", help="Move eligible output to recovery folders beside the worktrees.")
    return parser


def main():
    parser = build_parser()
    args = parser.parse_args()
    check_worktree_flags(parser, args)
    if args.worktrees:
        return clean_worktrees(args.idle_days or 7, dry_run=args.dry_run or not args.apply)
    targets = select_targets(args)
    if not targets:
        print(f"{MARK.ok} Nothing to remove.")
        return 0
    total = remove(targets, args.dry_run)
    verb = "Would reclaim" if args.dry_run else "Reclaimed"
    print(f"{MARK.ok} {verb} {total / 1e9:.2f} GB")
    if all((args.all, not args.dry_run, BUILD in targets)):
        print(f"{MARK.warn} {label(BUILD)} is gone: rebuild with `python3 scripts/build.py --configuration Release` before running the app.")
    return 0


if __name__ == "__main__":
    raise SystemExit(main())
