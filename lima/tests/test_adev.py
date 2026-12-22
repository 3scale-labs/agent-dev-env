"""Unit tests for lima/adev; no VM needed. Run: python3 -m unittest discover -s lima/tests -v"""
import contextlib
import importlib.util
import io
import os
import tempfile
import unittest
from importlib.machinery import SourceFileLoader
from pathlib import Path
from unittest import mock

# adev has no .py suffix, so load it explicitly.
ADEV_PATH = str(Path(__file__).resolve().parent.parent / "adev")
_loader = SourceFileLoader("adev", ADEV_PATH)
_spec = importlib.util.spec_from_loader("adev", _loader)
adev = importlib.util.module_from_spec(_spec)
_loader.exec_module(adev)


def write_feature(directory, name, body):
    directory.mkdir(parents=True, exist_ok=True)
    path = directory / f"{name}.sh"
    path.write_text(body, encoding="utf-8")
    return path


class IsolatedTest(unittest.TestCase):
    """Runs each test in an empty tmp cwd with fake user config and repo feature dirs."""

    def setUp(self):
        tmp = tempfile.TemporaryDirectory()
        self.addCleanup(tmp.cleanup)
        self.tmp = Path(tmp.name)
        self.project = Path(".adev/features")  # relative: resolved against the tmp cwd
        self.user = self.tmp / "config/adev/features"
        self.repo = self.tmp / "repo/features"

        old_cwd = os.getcwd()
        os.chdir(self.tmp)
        self.addCleanup(os.chdir, old_cwd)

        env = mock.patch.dict(os.environ, {"XDG_CONFIG_HOME": str(self.tmp / "config")})
        env.start()
        self.addCleanup(env.stop)
        os.environ.pop("ADEV_FEATURES_PATH", None)  # undone by env.stop

        repo = mock.patch.object(adev, "REPO_FEATURES", self.repo)
        repo.start()
        self.addCleanup(repo.stop)


class ParseFeatureTest(IsolatedTest):
    def test_header(self):
        path = write_feature(self.tmp, "codex", "\n".join([
            "#!/bin/bash",
            "# description: Codex CLI  ",
            "",  # a blank line must not end the header
            "# input CODEX_AUTH = cat ~/.codex/auth.json",
            "# input JIRA_SITE =",  # empty command: required input
            "# input lower = ignored",  # not a valid input name
            "echo code",  # first code line ends the header
            "# input LATE = echo body comment, not header",
        ]) + "\n")

        f = adev.parse_feature(path)

        self.assertEqual(f.name, "codex")
        self.assertEqual(f.path, path)
        self.assertEqual(f.description, "Codex CLI")
        self.assertEqual(f.inputs, {"CODEX_AUTH": "cat ~/.codex/auth.json", "JIRA_SITE": ""})

    def test_no_header(self):
        f = adev.parse_feature(write_feature(self.tmp, "bare", "echo hi\n"))
        self.assertEqual((f.description, f.inputs), ("", {}))


class DiscoveryTest(IsolatedTest):
    def test_priority_project_user_repo(self):
        for d, tag in [(self.project, "project"), (self.user, "user"), (self.repo, "repo")]:
            write_feature(d, "all3", f"# description: {tag}\n")
        write_feature(self.user, "user_repo", "# description: user\n")
        write_feature(self.repo, "user_repo", "# description: repo\n")
        write_feature(self.repo, "repo_only", "# description: repo\n")

        found = adev.find_features(["all3", "user_repo", "repo_only"])

        self.assertEqual([f.description for f in found], ["project", "user", "repo"])

    def test_env_path_replaces_user_dirs_and_keeps_repo(self):
        a, b = self.tmp / "a", self.tmp / "b"
        os.environ["ADEV_FEATURES_PATH"] = os.pathsep.join([str(a), str(b)])
        write_feature(self.project, "shadowed", "# description: project\n")
        write_feature(self.repo, "shadowed", "# description: repo\n")

        self.assertEqual(adev.feature_dirs(), [a.resolve(), b.resolve(), self.repo.resolve()])
        # The project dir is no longer searched, so the repo copy wins.
        self.assertEqual(adev.find_features(["shadowed"])[0].description, "repo")

    def test_empty_env_path_means_unset(self):
        os.environ["ADEV_FEATURES_PATH"] = ""
        self.assertEqual(adev.feature_dirs()[0], (self.tmp / self.project).resolve())

    def test_project_feature_path_is_absolute(self):
        # Feature default commands later run with cwd = the feature's directory.
        write_feature(self.project, "p", "")
        self.assertTrue(adev.find_features(["p"])[0].path.is_absolute())

    def test_invalid_file_names_are_not_features(self):
        write_feature(self.repo, "has space", "")
        write_feature(self.repo, "ok", "")
        self.assertEqual(list(adev.discover()), ["ok"])

    def test_unknown_feature(self):
        write_feature(self.repo, "known", "")
        with self.assertRaises(SystemExit) as cm:
            adev.find_features(["known", "nope"])
        self.assertEqual(str(cm.exception), "adev: unknown feature(s): nope (see 'adev features')")


class FeaturesCommandTest(IsolatedTest):
    def test_lists_each_name_once_with_winning_path(self):
        user_path = write_feature(self.user, "dup", "# description: from user\n")
        write_feature(self.repo, "dup", "# description: from repo\n")
        repo_path = write_feature(self.repo, "base", "# description: base tools\n")

        out = io.StringIO()
        with contextlib.redirect_stdout(out):
            adev.main(["features"])

        self.assertEqual(out.getvalue().splitlines(), [
            f"base  base tools  ({repo_path.resolve()})",
            f"dup   from user  ({user_path.resolve()})",
        ])


if __name__ == "__main__":
    unittest.main()
