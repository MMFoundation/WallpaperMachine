"""Validate idle linked checkouts and park their build output without deleting it."""

from contextlib import ExitStack
import os
from pathlib import Path
import re
import stat
import subprocess
from typing import NamedTuple

from lib.paths import CHECKOUT_CACHE_SUFFIX

# Never a whole artifacts/: it can hold the only evidence from a test run.
WORKTREE_BUILD_OUTPUT = ("build", "Renderer/target", "artifacts/renderer/bin")
RECOVERY_SUFFIX = ".wm-recovery"
PRIVATE_DIRECTORIES = (CHECKOUT_CACHE_SUFFIX, RECOVERY_SUFFIX)


class KeepWorktree(Exception):
    """The checkout is active or its output could not be verified."""


class ProtectedOutput(KeepWorktree):
    """This output contains work to keep. Other output may still be safe."""


class Output(NamedTuple):
    path: Path
    status: os.stat_result
    size: int


def git(directory, *arguments):
    """Ignore a hook's repository paths. Preserve all bytes in NUL-delimited file names."""
    env = {key: value for key, value in os.environ.items() if not key.startswith("GIT_")}
    raw = subprocess.check_output(["git", "--no-optional-locks", "-C", str(directory), *arguments],
                                  env=env, stderr=subprocess.PIPE)
    return os.fsdecode(raw)


def other_worktrees(root):
    """Git lists the main checkout first. Only unlocked linked worktrees are eligible."""
    entries = git(root, "worktree", "list", "--porcelain", "-z").split("\0\0")[1:]
    for entry in filter(None, entries):
        location, *attributes = entry.split("\0")
        path = Path(location.removeprefix("worktree "))
        if any(field.partition(" ")[0] in {"locked", "prunable"} for field in attributes):
            continue
        if all((path.is_absolute(), path != root, path.is_dir())):
            yield path


def git_path(root, option):
    return Path(git(root, "rev-parse", "--path-format=absolute", option).removesuffix("\n"))


def linked_path(pointer, prefix=""):
    """Resolve a Git pointer relative to its containing directory, including relative worktrees."""
    if not stat.S_ISREG(pointer.lstat().st_mode):
        raise KeepWorktree("invalid Git metadata")
    raw = os.fsdecode(pointer.read_bytes()).removesuffix("\n")
    if not raw.startswith(prefix):
        raise KeepWorktree("invalid Git pointer")
    return (pointer.parent / raw.removeprefix(prefix)).resolve(strict=True)


def registered_admin(pointer, common):
    """Check both directions. Git can list a path now occupied by a different checkout."""
    admin = linked_path(pointer, "gitdir: ")
    if admin.parent != common / "worktrees" or linked_path(admin / "commondir") != common:
        raise KeepWorktree("unrelated Git directory")
    if linked_path(admin / "gitdir") != pointer:
        raise KeepWorktree("stale worktree registration")
    return admin


def checked_admin(worktree, common):
    if worktree.resolve(strict=True) != worktree:
        raise KeepWorktree("linked path has changed")
    admin = registered_admin(worktree / ".git", common)
    if git_path(worktree, "--show-toplevel") != worktree:
        raise KeepWorktree("Git identifies a different checkout")
    if os.path.lexists(admin / "locked"):
        raise KeepWorktree("worktree locked")
    return admin


def activity(worktree, admin):
    """Git metadata and every changed or untracked path, including recent deletions."""
    yield admin / "HEAD"
    yield admin / "index"
    log = admin / "logs/HEAD"
    if log.exists():
        yield log
    changed = git(worktree, "status", "--porcelain", "-z", "--no-renames", "--untracked-files=all")
    for entry in filter(None, changed.split("\0")):
        path = worktree / entry[3:]
        while path != worktree and not os.path.lexists(path):
            path = path.parent
        yield path


def used_since(worktree, admin, cutoff):
    return any(path.lstat().st_mtime > cutoff for path in activity(worktree, admin))


def in_use(worktree):
    """Check arguments, working directories and open files. Only a clear negative is safe."""
    pattern = re.escape(str(worktree)) + "(/|$| )"
    for command in (["pgrep", "-f", pattern], ["lsof", "-nP", "-t", "+D", str(worktree)]):
        result = subprocess.run(command, capture_output=True, timeout=60)
        # macOS lsof can return 1 alongside a PID. Errors are inconclusive too.
        if any((result.returncode != 1, result.stdout, result.stderr)):
            return True
    return False


def build_output(worktree, names=WORKTREE_BUILD_OUTPUT):
    """Reject symbolic links at any level between a checkout and its output."""
    for name in names:
        path = worktree / name
        if path.is_dir() and path.resolve(strict=True) == path:
            yield path


def check_ignored(worktree, path):
    """Protect files in HEAD, the index, and any output that is no longer ignored."""
    # A separate repository may be rooted *above* this output but below the
    # worktree (e.g. Renderer/.git owns Renderer/target). The outer index is blind to it.
    if git_path(path, "--show-toplevel") != worktree:
        raise ProtectedOutput("a different repository owns the output")
    name = str(path.relative_to(worktree))
    if git(worktree, "ls-files", "-z", "--cached", "--others", "--exclude-standard", "--", name):
        raise ProtectedOutput("tracked or unignored files in build output")
    if git(worktree, "ls-tree", "-z", "--name-only", "HEAD", "--", name):
        raise ProtectedOutput("committed files in build output")


def raise_walk_error(error):
    raise error


def repository_names(names):
    """Both ordinary and bare repositories can hold irreplaceable work."""
    entries = {name.casefold() for name in names}
    return ".git" in entries or {"head", "objects", "refs"} <= entries


def output_directories(path):
    """Refuse nested repositories and other checkouts' private caches. Propagate read errors."""
    for parent, directories, files in os.walk(path, onerror=raise_walk_error):
        names = directories + files
        if repository_names(names):
            raise ProtectedOutput("nested repository in build output")
        if any(name.endswith(PRIVATE_DIRECTORIES) for name in directories):
            raise ProtectedOutput("nested private build or recovery directory")
        yield Path(parent), names


def output_entries(path):
    yield path
    for parent, names in output_directories(path):
        for name in names:
            yield parent / name


def directory_status(path):
    status = path.lstat()
    if not stat.S_ISDIR(status.st_mode):
        raise KeepWorktree("output is no longer a directory")
    return status


def inspect_output(path, cutoff, measure=None):
    """Check every entry's own timestamp, including files under seemingly idle directories."""
    status = directory_status(path)
    size = 0
    for entry in output_entries(path):
        info = entry.lstat()
        if info.st_dev != status.st_dev or info.st_mtime > cutoff:
            raise KeepWorktree("mounted or recently changed build output")
        if measure and not stat.S_ISDIR(info.st_mode):
            size += measure(entry)
    return Output(path, status, size)


def park(worktree, output, backup):
    """Rename on the same volume only. Never follow a swapped parent or copy then delete."""
    relative = output.path.relative_to(worktree)
    destination = backup / relative
    destination.parent.mkdir(parents=True, exist_ok=True)
    flags = os.O_RDONLY | os.O_DIRECTORY | os.O_NOFOLLOW
    with ExitStack() as stack:
        parent = os.open(worktree, flags)
        stack.callback(os.close, parent)
        for part in relative.parent.parts:
            parent = os.open(part, flags, dir_fd=parent)
            stack.callback(os.close, parent)
        current = os.stat(relative.name, dir_fd=parent, follow_symlinks=False)
        if not os.path.samestat(current, output.status):
            raise KeepWorktree("build directory replaced during cleanup")
        os.rename(relative.name, destination, src_dir_fd=parent)
    return destination
