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
        self.home = Path(tempfile.mkdtemp())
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
        self.home = Path(tempfile.mkdtemp())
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


class ReclaimableTests(unittest.TestCase):
    def setUp(self):
        self.root = Path(tempfile.mkdtemp())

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
                        "-C", str(directory), *arguments], check=True, capture_output=True)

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
        with mock.patch.object(clean, "ROOT", self.current), \
                mock.patch.object(sys, "argv", ["clean.py", "--worktrees", *flags]), \
                contextlib.redirect_stdout(io.StringIO()) as output:
            self.assertEqual(clean.main(), 0)
        return output.getvalue()

    def remaining(self, checkout):
        return [name for name in clean.WORKTREE_BUILD_OUTPUT if (checkout / name).exists()]

    def test_it_only_lists_without_apply(self):
        self.assertIn(str(self.idle / "build"), self.clean())
        self.assertIn(str(self.idle / "build"), self.clean("--apply", "--dry-run"))
        self.assertEqual(self.remaining(self.idle), list(clean.WORKTREE_BUILD_OUTPUT))

    def test_apply_removes_build_output_and_keeps_the_work(self):
        (self.idle / "source.swift").write_text("uncommitted")
        self.age(self.idle)
        self.clean("--apply")
        self.assertEqual(self.remaining(self.idle), [])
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

    def test_a_process_running_from_a_worktree_counts_as_use(self):
        process = subprocess.Popen([sys.executable, "-c", "import sys; sys.stdin.read()", str(self.idle / "build")],
                                   stdin=subprocess.PIPE)
        self.addCleanup(lambda: (process.kill(), process.communicate()))
        self.assertTrue(clean.in_use(self.idle))
        self.assertFalse(clean.in_use(self.home / "idl"))

    def test_a_linked_output_directory_is_left_alone(self):
        shutil.rmtree(self.idle / "build")
        (self.idle / "build").symlink_to(self.main / "build")
        self.git(self.main, "config", "core.excludesFile", str(self.home / "ignore"))
        (self.home / "ignore").write_text("build\n")
        with mock.patch.object(clean, "used_since", return_value=False):
            self.clean("--apply")
        self.assertTrue((self.idle / "build").is_symlink())
        self.assertTrue((self.main / "build/file").exists())

    def test_output_behind_a_linked_parent_belongs_to_another_checkout(self):
        shutil.rmtree(self.idle / "artifacts/renderer")
        (self.idle / "artifacts/renderer").symlink_to(self.main / "artifacts/renderer")
        with mock.patch.object(clean, "used_since", return_value=False):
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
