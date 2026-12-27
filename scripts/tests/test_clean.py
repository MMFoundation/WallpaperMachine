#!/usr/bin/env python3
"""Unit tests for scripts/clean.py."""
from __future__ import annotations

import contextlib
import importlib.util
import io
import os
import shutil
import subprocess
import sys
import tempfile
import time
import unittest
from pathlib import Path
from unittest import mock

SCRIPTS = Path(__file__).resolve().parents[1]
sys.path.insert(0, str(SCRIPTS))
SPEC = importlib.util.spec_from_file_location("clean", SCRIPTS / "clean.py")
clean = importlib.util.module_from_spec(SPEC)
assert SPEC.loader is not None
SPEC.loader.exec_module(clean)

# `clean.ROOT`, `clean.ARTIFACTS` and `clean.BUILD` are bound to the real checkout at
# import time, and `clean.main` deletes what they name. Every test that calls into
# `clean.main` has to redirect all three, and prove it did.
REAL_ROOT = clean.ROOT
REAL_ARTIFACTS = clean.ARTIFACTS
REAL_BUILD = clean.BUILD


def project(root, name, staged=("a.png",)):
    directory = root / name
    directory.mkdir(parents=True)
    (directory / "project.json").write_text("{}")
    if staged is None:
        return directory
    staging = directory / clean.USER_ASSETS_DIR
    staging.mkdir()
    for entry in staged:
        (staging / entry).write_bytes(b"staged")
    return directory


class UserAssetDiscoveryTests(unittest.TestCase):
    def setUp(self):
        directory = tempfile.TemporaryDirectory()
        self.addCleanup(directory.cleanup)
        self.home = Path(directory.name).resolve()
        os.environ["WALLPAPER_MACHINE_HOME"] = str(self.home / "support")
        self.library = self.home / "support/Library"

    def tearDown(self):
        os.environ.pop("WALLPAPER_MACHINE_HOME", None)

    def found(self):
        with mock.patch.object(clean.Path, "home", staticmethod(lambda: self.home)):
            return sorted(clean.user_assets())

    def test_staging_directories_are_found_in_the_imported_library(self):
        project(self.library, "starter-aurora")
        self.assertEqual(self.found(), [self.library / "starter-aurora" / clean.USER_ASSETS_DIR])

    def test_steam_workshop_projects_are_included(self):
        workshop = self.home / clean.STEAM_WORKSHOP
        project(workshop, "123456")
        self.assertEqual(self.found(), [workshop / "123456" / clean.USER_ASSETS_DIR])

    def test_wallpapers_without_staged_assets_are_left_alone(self):
        project(self.library, "plain", staged=None)
        self.assertEqual(self.found(), [])

    def test_missing_roots_are_not_an_error(self):
        self.assertEqual(self.found(), [])

    def test_only_the_staging_directory_is_listed_not_the_wallpaper(self):
        directory = project(self.library, "starter-aurora")
        found = self.found()
        self.assertNotIn(directory, found)
        self.assertTrue((directory / "project.json").exists())

    def test_default_pass_never_includes_staged_assets(self):
        project(self.library, "starter-aurora")
        with mock.patch.object(clean.Path, "home", staticmethod(lambda: self.home)):
            self.assertEqual([path for path in clean.evidence() if clean.USER_ASSETS_DIR in path.parts], [])


class ManagedUserAssetTests(unittest.TestCase):
    """The app's own copies of what the user imported. Nothing regenerates them, so
    every pass that is not the one flag naming them has to leave them alone."""

    def setUp(self):
        directory = tempfile.TemporaryDirectory()
        self.addCleanup(directory.cleanup)
        self.home = Path(directory.name).resolve()
        self.support = self.home / "support"
        os.environ["WALLPAPER_MACHINE_HOME"] = str(self.support)
        self.managed = self.support / clean.MANAGED_USER_ASSETS_DIR / "2001" / "cover" / "abc"
        self.managed.mkdir(parents=True)
        self.asset = self.managed / "clouds.png"
        self.asset.write_bytes(b"imported")
        # A stand-in repository. `clean.main` deletes what `evidence()` finds, and
        # `evidence()` reads the module-level ROOT / ARTIFACTS / BUILD, which are bound
        # to the real checkout at import. Redirecting `Path.home()` alone is not enough:
        # without all four, running this file deletes the developer's own `artifacts/`
        # and `build/`.
        self.repository = self.home / "repository"
        (self.repository / "artifacts").mkdir(parents=True)
        (self.repository / "artifacts" / "log.txt").write_text("evidence")
        (self.repository / "build" / "Build").mkdir(parents=True)
        (self.repository / "build" / "stray.log").write_text("stray")
        self.real = self.setUpReal()

    def setUpReal(self):
        return {path: path.exists() for path in (REAL_ARTIFACTS, REAL_BUILD)}

    def tearDown(self):
        os.environ.pop("WALLPAPER_MACHINE_HOME", None)
        # The check that would have caught cleaning the wrong tree: the real
        # `artifacts/` and `build/` are exactly as they were before this test ran.
        for path, existed in self.real.items():
            self.assertEqual(
                existed, path.exists(),
                f"these tests must never reach the real {path}")

    def isolated(self, *flags):
        return (
            mock.patch.object(clean.Path, "home", staticmethod(lambda: self.home)),
            mock.patch.object(clean, "ROOT", self.repository),
            mock.patch.object(clean, "ARTIFACTS", self.repository / "artifacts"),
            mock.patch.object(clean, "BUILD", self.repository / "build"),
            mock.patch.object(sys, "argv", ["clean.py", *flags]),
        )

    def run_clean(self, *flags):
        with contextlib.ExitStack() as stack:
            for patch in self.isolated(*flags):
                stack.enter_context(patch)
            # Structural, not merely careful: a redirection that silently stopped
            # working would otherwise be invisible on a machine with no build output.
            for redirected in (clean.ROOT, clean.ARTIFACTS, clean.BUILD):
                self.assertTrue(
                    self.home in redirected.parents,
                    f"{redirected} is outside the test's own directory")
            self.assertEqual(clean.main(), 0)

    def test_the_default_pass_leaves_the_managed_store_alone(self):
        self.run_clean()
        self.assertTrue(self.asset.exists())

    def test_all_leaves_the_managed_store_alone(self):
        self.run_clean("--all")
        self.assertTrue(self.asset.exists())

    def test_derived_leaves_the_managed_store_alone(self):
        self.run_clean("--derived")
        self.assertTrue(self.asset.exists())

    def test_clearing_the_regenerable_bridge_leaves_the_managed_store_alone(self):
        library = self.support / "Library"
        project(library, "2001")
        bridge = library / "2001" / clean.USER_ASSETS_DIR
        self.run_clean("--user-assets")
        self.assertFalse(bridge.exists(), "the bridge is what --user-assets removes")
        self.assertTrue(
            self.asset.exists(),
            "the bridge is derived from the store; removing it must not remove the store")

    def test_only_the_flag_that_says_so_deletes_the_managed_store(self):
        self.run_clean("--managed-user-assets")
        self.assertFalse(self.asset.exists())
        self.assertFalse((self.support / clean.MANAGED_USER_ASSETS_DIR).exists())

    def test_a_dry_run_of_the_destructive_flag_deletes_nothing(self):
        self.run_clean("--managed-user-assets", "--dry-run")
        self.assertTrue(self.asset.exists())

    def test_the_managed_store_is_never_reported_as_evidence(self):
        with contextlib.ExitStack() as stack:
            for patch in self.isolated():
                stack.enter_context(patch)
            self.assertEqual(
                [path for path in clean.evidence()
                 if clean.MANAGED_USER_ASSETS_DIR in path.parts],
                [])

    def test_the_stand_in_repository_is_what_the_default_pass_actually_cleans(self):
        """Proves the redirection is real rather than merely careful: with ROOT,
        ARTIFACTS and BUILD left unpatched this pass would be deleting the checkout."""
        self.run_clean()
        self.assertFalse((self.repository / "artifacts").exists())
        self.assertTrue(
            (self.repository / "build" / "Build").exists(),
            "the default pass keeps the built app; only strays under build/ go")
        self.assertFalse((self.repository / "build" / "stray.log").exists())

    def test_nested_evidence_is_reported_once_and_cleanup_finishes(self):
        nested = self.repository / "artifacts/cache/__pycache__"
        nested.mkdir(parents=True)
        (nested / "cached.pyc").write_bytes(b"cache")
        (nested.parent / ".DS_Store").write_bytes(b"metadata")
        later = self.repository / "scripts/__pycache__"
        later.mkdir(parents=True)
        (later / "cached.pyc").write_bytes(b"cache")
        preview = io.StringIO()
        with contextlib.redirect_stdout(preview):
            self.run_clean("--dry-run")
        self.assertTrue(nested.exists())
        self.assertNotIn("artifacts/cache", preview.getvalue())
        self.assertIn("scripts/__pycache__", preview.getvalue())
        self.run_clean()
        self.assertFalse((self.repository / "artifacts").exists())
        self.assertFalse(later.exists())
        self.assertFalse((self.repository / "build/stray.log").exists())
        self.assertTrue(self.asset.exists())

    def test_disappearing_candidate_and_cache_symlink_do_not_affect_other_targets(self):
        outside = self.home / "outside"
        outside.mkdir()
        sentinel = outside / "keep.txt"
        sentinel.write_text("preserved")
        link = self.repository / "__pycache__"
        link.symlink_to(outside, target_is_directory=True)
        missing = self.repository / "already-removed"
        with contextlib.redirect_stdout(io.StringIO()):
            clean.remove([missing, link, self.repository / "build/stray.log"], dry_run=False)
        self.assertFalse(link.is_symlink())
        self.assertEqual(sentinel.read_text(), "preserved")
        self.assertFalse((self.repository / "build/stray.log").exists())

    def run_with_build_parent(self, parent, *flags):
        from lib.paths import resolve_build_dir
        owned = resolve_build_dir(self.repository, {"WALLPAPER_MACHINE_BUILD_DIR": str(parent)})
        with contextlib.ExitStack() as stack:
            for patch in self.isolated(*flags):
                stack.enter_context(patch)
            stack.enter_context(mock.patch.object(clean, "BUILD", owned))
            self.assertTrue(owned.is_relative_to(self.home))
            self.assertEqual(clean.main(), 0)
        return owned

    def test_a_checkout_or_shared_override_cannot_enlarge_the_cleanup_scope(self):
        source = self.repository / "App.swift"
        source.write_text("source")
        shared = self.home / "shared"
        shared.mkdir()
        sibling = shared / "other-build"
        sibling.mkdir()
        for parent in (shared, self.repository, self.support):
            with self.subTest(parent=parent):
                owned = self.run_with_build_parent(parent)
                (owned / "Build").mkdir(parents=True)
                self.run_with_build_parent(parent, "--all")
                self.assertEqual(source.read_text(), "source")
                self.assertTrue(sibling.is_dir())
                self.assertTrue(self.asset.exists())
                self.assertEqual(owned.exists(), parent == self.support)

    def test_nested_build_override_keeps_products_and_other_checkouts(self):
        parent = self.repository / "build/DerivedData"
        owned = self.run_with_build_parent(parent, "--dry-run")
        app = owned / "Build/Products/Release/WallpaperMachine.app"
        app.mkdir(parents=True)
        cache = owned / "Logs"
        cache.mkdir()
        sibling = parent / "other-checkout"
        sibling.mkdir()
        self.run_with_build_parent(parent)
        self.assertTrue(app.is_dir())
        self.assertTrue(cache.is_dir())
        self.run_with_build_parent(parent, "--derived")
        self.assertTrue(app.is_dir())
        self.assertFalse(cache.exists())
        self.run_with_build_parent(parent, "--all")
        self.assertFalse(owned.exists())
        self.assertTrue(sibling.is_dir())

    def test_another_checkouts_private_cache_survives_without_the_override(self):
        from lib.paths import resolve_build_dir
        for parent in (self.repository / "build", self.repository / "build/shared"):
            foreign = resolve_build_dir(self.home / "linked", {"WALLPAPER_MACHINE_BUILD_DIR": str(parent)})
            app = foreign / "Build/Products/Release/WallpaperMachine.app"
            app.mkdir(parents=True)
            for flags in ((), ("--derived",), ("--all",)):
                self.run_clean(*flags)
                self.assertTrue(app.is_dir(), flags)

    def test_recovery_folders_cannot_be_removed_by_another_cleanup(self):
        recovery = self.repository / "build" / ("idle-wm-output-example" + clean.RECOVERY_SUFFIX)
        recovery.mkdir()
        recovered = recovery / "file"
        recovered.write_text("review me")
        for flags in ((), ("--derived",), ("--all",)):
            self.run_clean(*flags)
            self.assertEqual(recovered.read_text(), "review me")

    def test_ordinary_cleanup_leaves_source_packages_and_their_local_changes(self):
        dependency = self.repository / "build/SourcePackages/checkouts/project"
        (dependency / ".git").mkdir(parents=True)
        source = dependency / "source.swift"
        source.write_text("only copy")
        for flags in ((), ("--derived",), ("--all",)):
            self.run_clean(*flags)
            self.assertEqual(source.read_text(), "only copy")
        self.assertFalse((self.repository / "build/Build").exists())

    def test_build_symlinks_do_not_expose_unrelated_files(self):
        original = self.repository / "build"
        saved = self.home / "keep"
        original.rename(saved)
        original.symlink_to(saved)
        for flags in ((), ("--derived",), ("--all",)):
            self.run_clean(*flags)
            self.assertEqual((saved / "stray.log").read_text(), "stray")
            self.assertTrue(original.is_symlink())

    def test_a_disappearing_child_does_not_hide_a_remaining_directory(self):
        target = self.repository / "artifacts"
        with mock.patch.object(clean.shutil, "rmtree", side_effect=FileNotFoundError()) as removal:
            with self.assertRaises(FileNotFoundError):
                clean.remove([target], dry_run=False)
        self.assertEqual(removal.call_count, 3)
        self.assertTrue(target.is_dir())

    def test_a_retry_cannot_remove_a_different_directory_at_the_same_path(self):
        target = self.repository / "artifacts"

        def replace_directory(path):
            path.rename(self.repository / "saved")
            path.mkdir()
            (path / "new").write_text("unrelated")
            raise OSError(clean.errno.ENOTEMPTY, "Directory not empty", str(path))

        with mock.patch.object(clean.shutil, "rmtree", side_effect=replace_directory) as removal, \
                self.assertRaises(OSError) as error:
            clean.remove([target], dry_run=False)
        self.assertEqual(error.exception.errno, clean.errno.EBUSY)
        self.assertEqual(removal.call_count, 1)
        self.assertEqual((target / "new").read_text(), "unrelated")

    def test_a_replacement_during_sizing_cannot_be_unlinked(self):
        target = self.repository / "build/stray.log"

        def replace_file(path):
            path.rename(self.repository / "saved.log")
            path.write_text("new file")
            return 1

        with mock.patch.object(clean, "reclaimable", side_effect=replace_file), self.assertRaises(OSError) as error:
            clean.remove([target], dry_run=False)
        self.assertEqual(error.exception.errno, clean.errno.EBUSY)
        self.assertEqual(target.read_text(), "new file")

    def test_remove_retries_transient_enotempty_from_external_volume_metadata_race(self):
        target = self.repository / "artifacts"
        real_rmtree = clean.shutil.rmtree
        calls = []

        def flaky_rmtree(path, *args, **kwargs):
            calls.append(Path(path))
            if len(calls) == 1:
                raise OSError(clean.errno.ENOTEMPTY, "Directory not empty", str(path))
            return real_rmtree(path, *args, **kwargs)

        with mock.patch.object(clean.shutil, "rmtree", side_effect=flaky_rmtree), \
                contextlib.redirect_stdout(io.StringIO()):
            clean.remove([target], dry_run=False)
        self.assertEqual(len(calls), 2)
        self.assertFalse(target.exists())


class ReclaimableTests(unittest.TestCase):
    def setUp(self):
        directory = tempfile.TemporaryDirectory()
        self.addCleanup(directory.cleanup)
        self.root = Path(directory.name).resolve()

    def test_a_hard_link_reports_no_reclaimable_space(self):
        source = self.root / "source.png"
        source.write_bytes(b"0" * 4096)
        link = self.root / "staged.png"
        os.link(source, link)
        self.assertEqual(clean.reclaimable(link), 0)

    def test_a_sole_copy_reports_its_size(self):
        copied = self.root / "copy.png"
        copied.write_bytes(b"0" * 4096)
        self.assertEqual(clean.reclaimable(copied), 4096)


class LabelTests(unittest.TestCase):
    def test_repository_paths_stay_relative(self):
        self.assertEqual(str(clean.label(clean.ROOT / "artifacts")), "artifacts")

    def test_paths_in_the_user_library_are_reported_without_the_home_directory(self):
        self.assertEqual(str(clean.label(Path.home() / "Library/x")), "~/Library/x")


class IdleWorktreeTests(unittest.TestCase):
    """Real worktrees of a throwaway repository, aged through their modification times."""

    def setUp(self):
        directory = tempfile.TemporaryDirectory()
        self.addCleanup(directory.cleanup)
        self.home = Path(directory.name).resolve()
        self.main = self.home / "main"
        self.main.mkdir()
        self.git(self.main, "init", "--quiet")
        (self.main / ".gitignore").write_text("build/\nartifacts/\nRenderer/target/\n")
        (self.main / "source.swift").write_text("committed")
        self.git(self.main, "add", ".")
        self.git(self.main, "commit", "--quiet", "-m", "source")
        self.current = self.worktree("current")
        self.idle = self.worktree("idle")
        self.build_output(self.main)

    def git(self, directory, *arguments):
        subprocess.run(["git", "-c", "user.name=Test", "-c", "user.email=test@example.com", "-c", "commit.gpgsign=false",
                        "-C", str(directory), *arguments], check=True, capture_output=True,
                       env={"PATH": os.environ["PATH"], "GIT_CONFIG_GLOBAL": os.devnull, "GIT_CONFIG_NOSYSTEM": "1"})

    def build_output(self, checkout):
        for name in (*clean.WORKTREE_BUILD_OUTPUT, "artifacts/evidence"):
            (checkout / name).mkdir(parents=True)
            (checkout / name / "file").write_text("output")

    def worktree(self, name):
        path = self.home / name
        self.git(self.main, "worktree", "add", "--quiet", "--detach", str(path))
        self.build_output(path)
        self.age(path)
        return path

    def age(self, path, days=30):
        old = time.time() - days * 86400
        administration = [self.main / ".git/worktrees" / path.name] if path != self.main else []
        for tree in (path, *administration):
            for entry in [tree, *tree.rglob("*")]:
                os.utime(entry, (old, old))

    def clean(self, *flags):
        with mock.patch.multiple(clean, ROOT=self.current, BUILD=self.current / "build",
                                 ARTIFACTS=self.current / "artifacts"), \
                mock.patch.object(sys, "argv", ["clean.py", "--worktrees", *flags]), \
                contextlib.redirect_stdout(io.StringIO()) as output:
            self.assertEqual(clean.main(), 0)
        return output.getvalue()

    def remaining(self, checkout):
        return [name for name in clean.WORKTREE_BUILD_OUTPUT if (checkout / name).exists()]

    def assert_not_listed(self, path):
        self.assertNotIn(f"Candidate {path} (", self.clean())
        self.clean("--apply")
        self.assertTrue(path.is_dir(), f"{path} was moved despite a failed safety check")

    def test_a_different_repository_at_a_former_worktree_path_is_skipped(self):
        self.idle.rename(self.home / "moved")
        self.idle.mkdir()
        self.git(self.idle, "init", "--quiet")
        (self.idle / ".gitignore").write_text("build/\nartifacts/\nRenderer/target/\n")
        self.git(self.idle, "add", ".gitignore")
        self.git(self.idle, "commit", "--quiet", "-m", "different repository")
        self.build_output(self.idle)
        self.age(self.idle)
        self.assert_not_listed(self.idle / "build")

    def test_a_locked_checkout_inside_build_is_kept(self):
        nested = self.idle / "build" / "review"
        self.git(self.main, "worktree", "add", "--quiet", "--detach", str(nested))
        self.git(self.main, "worktree", "lock", str(nested))
        (nested / "source.swift").write_text("locked checkout's uncommitted edit")
        self.age(self.idle)
        self.assert_not_listed(self.idle / "build")

    def test_an_old_change_in_a_dependency_checkout_is_kept(self):
        dependency = self.idle / "Renderer/target/debug/build/project/out/_deps/googletest-src"
        dependency.mkdir(parents=True)
        self.git(dependency, "init", "--quiet")
        source = dependency / "test.cc"
        source.write_text("committed")
        self.git(dependency, "add", source.name)
        self.git(dependency, "commit", "--quiet", "-m", "dependency")
        source.write_text("local edit")
        self.age(self.idle)
        self.assert_not_listed(self.idle / "Renderer/target")

    def test_an_old_edit_of_a_tracked_file_under_build_is_kept(self):
        source = self.idle / "build" / "local.swift"
        source.write_text("committed")
        self.git(self.idle, "add", "-f", "build/local.swift")
        self.git(self.idle, "commit", "--quiet", "-m", "tracked file")
        source.write_text("only copy of local edit")
        self.age(self.idle)
        self.assert_not_listed(self.idle / "build")

    def test_idle_days_alone_is_rejected_before_ordinary_cleanup(self):
        # --dry-run also protects the fixture if validation regresses.
        with mock.patch.multiple(clean, ROOT=self.current, BUILD=self.current / "build",
                                 ARTIFACTS=self.current / "artifacts"), \
                mock.patch.object(sys, "argv", ["clean.py", "--idle-days", "30", "--dry-run"]), \
                contextlib.redirect_stdout(io.StringIO()), contextlib.redirect_stderr(io.StringIO()), \
                self.assertRaises(SystemExit) as error:
            clean.main()
        self.assertEqual(error.exception.code, 2)

    def test_unrelated_flags_cannot_select_the_current_checkout(self):
        for flags in (["--apply"], ["--idle-days", "7"], ["--worktrees", "--idle-days", "0"],
                      ["--worktrees", "--managed-user-assets"], ["--worktrees", "--all"], ["--wor"]):
            with self.subTest(flags=flags), mock.patch.multiple(
                    clean, ROOT=self.current, BUILD=self.current / "build", ARTIFACTS=self.current / "artifacts"), \
                    mock.patch.object(sys, "argv", ["clean.py", *flags]), contextlib.redirect_stderr(io.StringIO()), \
                    mock.patch.object(clean, "select_targets", side_effect=AssertionError("ordinary cleanup")), \
                    self.assertRaises(SystemExit) as error:
                clean.main()
            self.assertEqual(error.exception.code, 2)

    @unittest.skipUnless(shutil.which("lsof"), "lsof is required to inspect real open files")
    def test_a_reader_using_a_relative_path_keeps_the_output(self):
        reader = "import sys; f = open('build/file'); print('ready', flush=True); sys.stdin.readline()"
        with subprocess.Popen([sys.executable, "-c", reader], cwd=self.idle,
                              stdin=subprocess.PIPE, stdout=subprocess.PIPE, text=True) as process:
            try:
                self.assertEqual(process.stdout.readline().strip(), "ready")
                self.assert_not_listed(self.idle / "build")
            finally:
                process.communicate("\n", timeout=5)

    def test_an_open_descriptor_counts_even_with_lsof_exit_one(self):
        no_match = subprocess.CompletedProcess([], 1, b"", b"")
        for result in (subprocess.CompletedProcess([], 1, b"123\n", b""),
                       subprocess.CompletedProcess([], 1, b"", b"unreadable"),
                       subprocess.CompletedProcess([], 2, b"", b"")):
            with self.subTest(result=result), mock.patch.object(clean.subprocess, "run", side_effect=[no_match, result]):
                self.assertTrue(clean.in_use(self.idle))

    def test_an_inconclusive_process_check_keeps_the_worktree(self):
        real_run = subprocess.run

        def run(command, *args, **kwargs):
            if command[0] == "pgrep":
                return subprocess.CompletedProcess(command, 3)
            return real_run(command, *args, **kwargs)

        with mock.patch.object(clean.subprocess, "run", side_effect=run):
            self.assert_not_listed(self.idle / "build")

    def test_a_lock_taken_after_the_initial_listing_is_respected(self):
        worktrees = clean.other_worktrees
        locked = False

        def lock_after_listing(root):
            nonlocal locked
            for checkout in worktrees(root):
                if checkout == self.idle and not locked:
                    self.git(self.main, "worktree", "lock", str(checkout))
                    locked = True
                yield checkout

        with mock.patch.object(clean, "other_worktrees", lock_after_listing):
            self.assert_not_listed(self.idle / "build")
        self.assertTrue(locked)

    def test_an_edit_during_size_calculation_stops_removal(self):
        reclaimable = clean.reclaimable
        source = self.idle / "source.swift"

        def edit_during_sizing(path):
            if path == self.idle / "build/file":
                source.write_text("resumed work")
            return reclaimable(path)

        with mock.patch.multiple(clean, BUILD=self.current / "build", ARTIFACTS=self.current / "artifacts"), \
                mock.patch.object(clean, "reclaimable", side_effect=edit_during_sizing), \
                mock.patch.object(clean.shutil, "rmtree") as removal:
            self.clean("--apply")
        self.assertEqual(source.read_text(), "resumed work")
        removal.assert_not_called()
        self.assertEqual(self.remaining(self.idle), list(clean.WORKTREE_BUILD_OUTPUT))

    def test_a_lock_taken_during_final_process_check_prevents_move(self):
        calls = 0

        def lock_on_second_check(path):
            nonlocal calls
            calls += 1
            if calls == 2:
                self.git(self.main, "worktree", "lock", str(path))
            return False

        with mock.patch.object(clean, "in_use", side_effect=lock_on_second_check):
            self.assertTrue(self.kept())
        self.assertEqual(calls, 2)
        self.assertEqual(list(self.home.glob("*-wm-output-*")), [])

    def test_output_below_a_nested_repository_is_preserved(self):
        (self.idle / "build/SourcePackages").mkdir()
        paths = ["Renderer/target", "artifacts/renderer/bin", "build/Build"]
        for name in paths:
            path = self.idle / name
            path.mkdir(exist_ok=True)
            self.git(path.parent, "init", "--quiet")
            source = path / "only-copy.swift"
            source.write_text("committed")
            self.git(path.parent, "add", "-f", f"{path.name}/{source.name}")
            self.git(path.parent, "commit", "--quiet", "-m", "source")
            source.write_text("edit")
        self.age(self.idle)
        with mock.patch.object(clean, "in_use", return_value=False):
            report = self.clean("--apply")
        self.assertNotIn("Candidate ", report)
        for name in paths:
            self.assertEqual((self.idle / name / "only-copy.swift").read_text(), "edit")

    def test_staged_deletion_does_not_make_a_file_disposable(self):
        source = self.idle / "build/source.swift"
        source.write_text("tracked")
        self.git(self.idle, "add", "-f", "build/source.swift")
        self.git(self.idle, "commit", "--quiet", "-m", "keep")
        self.git(self.idle, "rm", "--cached", "--quiet", "build/source.swift")
        source.write_text("only copy")
        self.age(self.idle)
        self.assert_not_listed(self.idle / "build")
        self.assertEqual(source.read_text(), "only copy")

    def test_renamed_parent_cannot_redirect_a_move(self):
        move = clean.park
        moved_parent = self.idle / "artifacts/kept"
        renderer = self.idle / "artifacts/renderer"
        protected = self.main / "artifacts/renderer"

        def swap_before_move(worktree, output, backup):
            if output.path.parent == renderer:
                renderer.rename(moved_parent)
                renderer.symlink_to(protected)
            return move(worktree, output, backup)

        with mock.patch.object(clean, "park", side_effect=swap_before_move), \
                mock.patch.object(clean, "in_use", return_value=False):
            self.clean("--apply")
        self.assertTrue(renderer.is_symlink())
        self.assertEqual((protected / "bin/file").read_text(), "output")
        self.assertEqual((moved_parent / "bin/file").read_text(), "output")

    def test_xcode_source_packages_stay_while_build_products_can_move(self):
        packages = self.idle / "build/SourcePackages/checkouts/dependency"
        packages.mkdir(parents=True)
        self.git(packages, "init", "--quiet")
        (packages / "source.swift").write_text("edit")
        products = self.idle / "build/Build/Products"
        products.mkdir(parents=True)
        (products / "app").write_text("product")
        self.age(self.idle)
        with mock.patch.object(clean, "in_use", return_value=False):
            self.clean("--apply")
        self.assertEqual((packages / "source.swift").read_text(), "edit")
        self.assertFalse(products.exists())
        backup, = self.home.glob("idle-wm-output-*")
        self.assertEqual((backup / "build/Build/Products/app").read_text(), "product")

    def test_it_only_lists_without_apply(self):
        with mock.patch.object(clean, "in_use", return_value=False):
            self.assertIn(f"Candidate {self.idle / 'build'} (", self.clean())
            self.assertIn(f"Candidate {self.idle / 'build'} (", self.clean("--apply", "--dry-run"))
        self.assertEqual(list(self.home.glob("*-wm-output-*")), [])
        self.assertEqual(self.remaining(self.idle), list(clean.WORKTREE_BUILD_OUTPUT))

    def test_apply_preserves_all_output_for_review_and_keeps_the_work(self):
        (self.idle / "source.swift").write_text("uncommitted")
        self.age(self.idle)
        with mock.patch.object(clean.shutil, "rmtree", side_effect=AssertionError("recursive delete")), \
                mock.patch.object(clean, "in_use", return_value=False):
            report = self.clean("--apply")
        self.assertEqual(self.remaining(self.idle), [])
        backup, = self.home.glob("idle-wm-output-*")
        self.assertIn(str(backup), report)
        for name in clean.WORKTREE_BUILD_OUTPUT:
            self.assertEqual((backup / name / "file").read_text(), "output")
        self.assertEqual((self.idle / "source.swift").read_text(), "uncommitted")
        self.assertTrue((self.idle / "artifacts/evidence/file").exists())

    def test_the_main_and_current_checkouts_are_never_touched(self):
        self.age(self.main)
        self.clean("--apply")
        for checkout in (self.main, self.current):
            self.assertEqual(self.remaining(checkout), list(clean.WORKTREE_BUILD_OUTPUT))

    def test_recent_builds_and_edits_keep_a_worktree(self):
        for touched in ("Renderer/target/file", "source.swift", "untracked.swift"):
            with self.subTest(touched=touched):
                self.age(self.idle)
                (self.idle / touched).write_text("new")
                self.clean("--apply")
                self.assertEqual(self.remaining(self.idle), list(clean.WORKTREE_BUILD_OUTPUT))
                if touched == "untracked.swift":
                    (self.idle / touched).unlink()

    def test_a_locked_worktree_or_one_in_use_is_kept(self):
        with mock.patch.object(clean, "in_use", return_value=True):
            self.clean("--apply")
        self.git(self.main, "worktree", "lock", str(self.idle))
        self.clean("--apply")
        self.assertEqual(self.remaining(self.idle), list(clean.WORKTREE_BUILD_OUTPUT))

    @unittest.skipUnless(shutil.which("lsof"), "lsof is required to check a process-free directory")
    def test_a_process_running_from_a_worktree_counts_as_use(self):
        process = subprocess.Popen([sys.executable, "-c", "import sys; sys.stdin.read()", str(self.idle / "build")],
                                   stdin=subprocess.PIPE)
        self.addCleanup(lambda: (process.kill(), process.communicate()))
        self.assertTrue(clean.in_use(self.idle))
        (self.home / "idl").mkdir()
        self.assertFalse(clean.in_use(self.home / "idl"))

    def test_a_linked_output_directory_is_left_alone(self):
        shutil.rmtree(self.idle / "build")
        (self.idle / "build").symlink_to(self.main / "build")
        self.git(self.main, "config", "core.excludesFile", str(self.home / "ignore"))
        (self.home / "ignore").write_text("build\n")
        with mock.patch.object(clean, "used_since", return_value=False), \
                mock.patch.object(clean, "in_use", return_value=False):
            self.clean("--apply")
        self.assertTrue((self.idle / "build").is_symlink())
        self.assertTrue((self.main / "build/file").exists())

    def test_output_behind_a_linked_parent_belongs_to_another_checkout(self):
        shutil.rmtree(self.idle / "artifacts/renderer")
        (self.idle / "artifacts/renderer").symlink_to(self.main / "artifacts/renderer")
        with mock.patch.object(clean, "used_since", return_value=False), \
                mock.patch.object(clean, "in_use", return_value=False):
            self.clean("--apply")
        self.assertTrue((self.main / "artifacts/renderer/bin/file").exists())
        self.assertFalse((self.idle / "build").exists())

    def kept(self):
        self.clean("--apply")
        return self.remaining(self.idle) == list(clean.WORKTREE_BUILD_OUTPUT)

    def test_an_edit_deep_in_an_untracked_or_output_directory_counts(self):
        for name in ("new/sub/source.swift", "build/Build/Products/App/binary"):
            with self.subTest(path=name):
                path = self.idle / name
                path.parent.mkdir(parents=True)
                path.write_text("old")
                self.age(self.idle)
                os.utime(path)  # leaves the directories' own times old
                self.assertTrue(self.kept())

    def test_a_recent_deletion_counts(self):
        (self.idle / "source.swift").unlink()
        old = time.time() - 30 * 86400
        administration = self.main / ".git/worktrees/idle"
        for entry in administration.rglob("*"):
            os.utime(entry, (old, old))
        self.assertTrue(self.kept())

    def test_an_inherited_git_directory_does_not_hide_an_edit(self):
        (self.idle / "source.swift").write_text("edited just now")
        with mock.patch.dict(os.environ, {"GIT_DIR": str(self.main / ".git"), "GIT_WORK_TREE": str(self.main)}):
            self.assertTrue(self.kept())


if __name__ == "__main__":
    unittest.main()
