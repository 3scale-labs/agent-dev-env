"""Unit tests for lima/bin/git-app-push; no network. Run with the other lima tests."""
import base64
import contextlib
import io
import os
import runpy
import subprocess
import tempfile
import unittest
import unittest.mock
from pathlib import Path

gap = runpy.run_path(str(Path(__file__).resolve().parent.parent / "bin" / "git-app-push"))
Abort, Commit = gap["Abort"], gap["Commit"]

AGENT = "agent@example.com"


def c(sha, sig="N", email=AGENT, parents=("p",)):
    return Commit(sha, list(parents), sig, email, f"subject {sha}")


class PlanTest(unittest.TestCase):
    def test_human_and_signed_prefix_then_agent_commits(self):
        commits = [c("a", email="human@example.com"), c("b", sig="G"), c("c"), c("d", email="AGENT@example.com")]
        self.assertEqual(gap["plan"](commits, AGENT), (commits[:2], commits[2:]))

    def test_no_agent_commits_all_pushed(self):
        commits = [c("a", email="human@example.com"), c("b", sig="E")]
        self.assertEqual(gap["plan"](commits, AGENT), (commits, []))

    def test_refuses_human_commit_after_agent_commit(self):
        with self.assertRaisesRegex(Abort, "not by the agent"):
            gap["plan"]([c("a"), c("b", email="human@example.com")], AGENT)

    def test_refuses_signed_commit_after_agent_commit(self):
        with self.assertRaisesRegex(Abort, "is signed"):
            gap["plan"]([c("a"), c("b", sig="G")], AGENT)

    def test_refuses_merge_and_root_commits(self):
        for parents in (("p", "q"), ()):
            with self.assertRaisesRegex(Abort, "merge or root"):
                gap["plan"]([c("a", email="human@example.com", parents=parents)], AGENT)


class CliTest(unittest.TestCase):
    def test_remote_and_branch_are_required(self):
        for argv in ([], ["-n"], ["-n", "origin"]):
            with self.assertRaises(SystemExit) as cm, contextlib.redirect_stderr(io.StringIO()) as err:
                gap["main"](argv)
            self.assertEqual(cm.exception.code, 2, argv)
            self.assertIn("required", err.getvalue())

    def test_help_includes_epilog(self):
        with self.assertRaises(SystemExit), contextlib.redirect_stdout(io.StringIO()) as out:
            gap["main"](["--help"])
        self.assertIn(gap["EPILOG"], out.getvalue())


class RepoSlugTest(unittest.TestCase):
    def test_urls(self):
        for url in ("https://github.com/3scale/zync", "https://github.com/3scale/zync.git",
                    "https://x-access-token@github.com/3scale/zync", "git@github.com:3scale/zync.git",
                    "ssh://git@github.com/3scale/zync/"):
            self.assertEqual(gap["repo_slug"](url), "3scale/zync", url)

    def test_rejects_other_hosts(self):
        for url in ("https://gitlab.com/3scale/zync.git", "https://notgithub.com/a/b",
                    "https://gitlab.com/github.com/a/b.git"):
            with self.assertRaises(Abort, msg=url):
                gap["repo_slug"](url)


class TreeEntriesTest(unittest.TestCase):
    """tree_entries against a temp repo; a fake API stores blobs locally and the entries are applied with
    the base_tree semantics of POST git/trees (via a temp index), which must reproduce the commit's tree."""

    def setUp(self):
        tmp = tempfile.TemporaryDirectory()
        self.addCleanup(tmp.cleanup)
        self.addCleanup(os.chdir, os.getcwd())
        os.chdir(tmp.name)
        self.env = dict(os.environ, GIT_INDEX_FILE=os.path.join(tmp.name, "test-index"),
                        GIT_AUTHOR_NAME="a", GIT_AUTHOR_EMAIL=AGENT, GIT_COMMITTER_NAME="a",
                        GIT_COMMITTER_EMAIL=AGENT, GIT_CONFIG_GLOBAL=os.devnull, GIT_CONFIG_NOSYSTEM="1")
        self.git("init", "-q")

    def git(self, *args, stdin=b""):
        return subprocess.run(["git", *args], input=stdin, env=self.env, capture_output=True,
                              check=True).stdout.decode().strip()

    def blob(self, data):
        return self.git("hash-object", "-w", "--stdin", stdin=data)

    def commit(self, entries, parent=None):
        """entries: {path: (mode, sha)}; sha None removes the path from the previous index."""
        info = b"".join(b"%s %s\t%s\0" % (mode.encode(), (sha or "0" * 40).encode(), path.encode())
                        for path, (mode, sha) in entries.items())
        self.git("update-index", "-z", "--index-info", stdin=info)
        tree = self.git("write-tree")
        return self.git("commit-tree", tree, *(["-p", parent] if parent else []), "-m", "m")

    def test_modes_deletes_symlinks_submodules_odd_paths(self):
        sub = "1" * 40
        parent = self.commit({
            "keep.txt": ("100644", self.blob(b"keep\n")),
            "dir/gone.txt": ("100644", self.blob(b"gone\n")),
            "run.sh": ("100644", self.blob(b"#!/bin/sh\n")),
            "old-sub": ("160000", sub),
        })
        odd = "we\rird ünïcöde  \x1c.bin"
        child = self.commit({
            "dir/gone.txt": ("0", None),
            "old-sub": ("0", None),
            "run.sh": ("100755", self.blob(b"#!/bin/sh\n")),
            "link": ("120000", self.blob(b"run.sh")),
            odd: ("100644", self.blob(b"\x00\xff\r\n")),
            "new-sub": ("160000", "2" * 40),
        }, parent)

        def fake_api(method, path, body):
            self.assertEqual((method, path, body["encoding"]), ("POST", "git/blobs", "base64"))
            return {"sha": self.blob(base64.b64decode(body["content"]))}

        entries = gap["tree_entries"](fake_api, parent, child)
        self.git("read-tree", f"{parent}^{{tree}}")
        info = b"".join(b"%s %s\t%s\0" % (b"0" if e["sha"] is None else e["mode"].encode(),
                                           (e["sha"] or "0" * 40).encode(), e["path"].encode())
                        for e in entries)
        self.git("update-index", "-z", "--index-info", stdin=info)
        self.assertEqual(self.git("write-tree"), self.git("rev-parse", f"{child}^{{tree}}"))
        self.assertIn(odd, {e["path"] for e in entries})


class SameTreeRerunTest(unittest.TestCase):
    """main() when the remote branch is not an ancestor of HEAD, against a local bare 'remote'."""

    def setUp(self):
        tmp = tempfile.TemporaryDirectory()
        self.addCleanup(tmp.cleanup)
        self.addCleanup(os.chdir, os.getcwd())
        env = {"GIT_CONFIG_GLOBAL": os.devnull, "GIT_CONFIG_NOSYSTEM": "1", "GIT_AUTHOR_NAME": "a",
               "GIT_AUTHOR_EMAIL": AGENT, "GIT_COMMITTER_NAME": "a", "GIT_COMMITTER_EMAIL": AGENT}
        patcher = unittest.mock.patch.dict(os.environ, env)
        patcher.start()
        self.addCleanup(patcher.stop)
        bare = os.path.join(tmp.name, "remote.git")
        subprocess.run(["git", "init", "-q", "--bare", bare], check=True)
        os.chdir(tmp.name)
        self.git("init", "-q", "work")
        os.chdir("work")
        self.git("remote", "add", "origin", bare)
        self.git("config", "user.email", AGENT)
        self.git("symbolic-ref", "HEAD", "refs/heads/feature")
        empty = self.git("mktree", stdin=b"")
        self.tree = self.git("mktree", stdin=b"100644 blob %s\tf\n" % self.git(
            "hash-object", "-w", "--stdin", stdin=b"x").encode())
        self.base = self.git("commit-tree", empty, "-m", "base")
        self.local = self.commit("agent change")
        # What the API produces: same tree and message, other committer/date, so another SHA.
        os.environ["GIT_COMMITTER_DATE"] = "2001-01-01T00:00:00Z"
        self.copy = self.commit("agent change")
        del os.environ["GIT_COMMITTER_DATE"]
        self.git("push", "-q", "origin", f"{self.copy}:refs/heads/feature")
        # The repo has no github.com remote: pin the slug (only used for API calls, none happen here).
        patcher = unittest.mock.patch.dict(gap["main"].__globals__, repo_slug=lambda url: "o/r")
        patcher.start()
        self.addCleanup(patcher.stop)

    def git(self, *args, stdin=b""):
        return subprocess.run(["git", *args], input=stdin, capture_output=True, check=True).stdout.decode().strip()

    def commit(self, message):
        return self.git("commit-tree", self.tree, "-p", self.base, "-m", message)

    def run_main(self, head, *args):
        self.git("update-ref", "refs/heads/feature", head)
        with contextlib.redirect_stdout(io.StringIO()) as out:
            gap["main"]([*args, "origin", "feature"])
        return out.getvalue()

    def test_dry_run_reports_but_does_not_sync(self):
        self.assertIn("would sync", self.run_main(self.local, "-n"))
        self.assertEqual(self.git("rev-parse", "feature"), self.local)

    def test_syncs_to_the_app_copy(self):
        self.assertIn("syncing only", self.run_main(self.local))
        self.assertEqual(self.git("rev-parse", "feature"), self.copy)

    def test_reworded_local_commit_aborts(self):
        reworded = self.commit("reworded")
        for args in ([], ["-n"]):
            with self.assertRaisesRegex(Abort, "not an ancestor of HEAD"):
                self.run_main(reworded, *args)
            self.assertEqual(self.git("rev-parse", "feature"), reworded)


if __name__ == "__main__":
    unittest.main()
