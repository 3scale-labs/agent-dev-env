"""Unit tests for lima/adev; no VM needed. Run: python3 -m unittest discover -s lima/tests -v"""
import contextlib
import importlib.util
import io
import os
import shlex
import subprocess
import sys
import tempfile
import unittest
from importlib.machinery import SourceFileLoader
from pathlib import Path
from unittest import mock

# adev has no .py suffix, so load it explicitly. No bytecode cache: its mtime+size check can serve a
# stale lima/__pycache__/adev.*.pyc after a same-second, same-size edit of adev.
sys.dont_write_bytecode = True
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
    """Runs each test in an empty tmp cwd with fake config, user-features and built-in feature dirs."""

    def setUp(self):
        tmp = tempfile.TemporaryDirectory()
        self.addCleanup(tmp.cleanup)
        self.tmp = Path(tmp.name)
        self.user = self.tmp / "repo/user-features"
        self.repo = self.tmp / "repo/features"

        old_cwd = os.getcwd()
        os.chdir(self.tmp)
        self.addCleanup(os.chdir, old_cwd)

        env = mock.patch.dict(os.environ, {"XDG_CONFIG_HOME": str(self.tmp / "config")})
        env.start()
        self.addCleanup(env.stop)
        os.environ.pop("ADEV_FEATURES_PATH", None)  # undone by env.stop

        for attr, path in [("USER_FEATURES", self.user), ("REPO_FEATURES", self.repo)]:
            patch = mock.patch.object(adev, attr, path)
            patch.start()
            self.addCleanup(patch.stop)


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
    def test_default_search_path_is_user_then_repo(self):
        self.assertEqual(adev.feature_dirs(), [self.user.resolve(), self.repo.resolve()])

    def test_env_path_dirs_come_first_in_order(self):
        a, b = self.tmp / "a", self.tmp / "b"
        os.environ["ADEV_FEATURES_PATH"] = os.pathsep.join([str(a), str(b)])
        self.assertEqual(adev.feature_dirs(), [a.resolve(), b.resolve(), self.user.resolve(), self.repo.resolve()])

    def test_empty_env_path_means_unset(self):
        os.environ["ADEV_FEATURES_PATH"] = ""
        self.assertEqual(adev.feature_dirs(), [self.user.resolve(), self.repo.resolve()])

    def test_first_dir_wins_env_then_user_then_repo(self):
        env = self.tmp / "team"
        os.environ["ADEV_FEATURES_PATH"] = str(env)
        for d, tag in [(env, "env"), (self.user, "user"), (self.repo, "repo")]:
            write_feature(d, "all3", f"# description: {tag}\n")
        # A user feature shadows a built-in of the same name.
        write_feature(self.user, "builtin", "# description: user\n")
        write_feature(self.repo, "builtin", "# description: repo\n")
        write_feature(self.repo, "repo_only", "# description: repo\n")

        found = adev.find_features(["all3", "builtin", "repo_only"])

        self.assertEqual([f.description for f in found], ["env", "user", "repo"])

    def test_relative_env_path_feature_path_is_absolute(self):
        # Feature default commands later run with cwd = the feature's directory.
        os.environ["ADEV_FEATURES_PATH"] = "rel"  # resolved against the tmp cwd
        write_feature(Path("rel"), "p", "")
        self.assertTrue(adev.find_features(["p"])[0].path.is_absolute())

    def test_missing_user_features_dir_is_fine(self):
        # The repo does not create lima/user-features; users add it (or a symlink) themselves.
        self.assertFalse(self.user.exists())
        write_feature(self.repo, "base", "")
        self.assertEqual(list(adev.discover()), ["base"])

    def test_user_features_symlink_to_outside_dir(self):
        # The documented setup: lima/user-features -> ~/adev-features.
        outside = self.tmp / "adev-features"
        path = write_feature(outside, "mine", "")
        self.user.parent.mkdir(parents=True, exist_ok=True)
        self.user.symlink_to(outside)
        self.assertEqual(adev.discover(), {"mine": path.resolve()})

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



class ResolveInputsTest(IsolatedTest):
    def setUp(self):
        super().setUp()
        self.config = self.tmp / "config/adev/config"
        self.config.parent.mkdir(parents=True)

    def feature(self, name, *inputs, directory=None):
        header = "".join(f"# input {line}\n" for line in inputs)
        return adev.parse_feature(write_feature(directory or self.repo, name, header))

    def write_config(self, *lines):
        self.config.write_text("[inputs]\n" + "".join(line + "\n" for line in lines), encoding="utf-8")

    def resolve_error(self, features):
        with self.assertRaises(SystemExit) as cm:
            adev.resolve_inputs(features, self.config)
        return str(cm.exception)

    def test_config_beats_feature_default(self):
        self.write_config("X = echo from config")
        f = self.feature("f", "X = echo from default")
        self.assertEqual(adev.resolve_inputs([f], self.config), {"X": "from config"})

    def test_missing_config_file_uses_defaults(self):
        self.assertFalse(self.config.exists())
        f = self.feature("f", "X = echo default")
        self.assertEqual(adev.resolve_inputs([f], self.config), {"X": "default"})

    def test_shared_input_resolved_once_first_feature_wins(self):
        count = self.tmp / "count"
        a = self.feature("a", f"S = echo run >> {count}; echo from-a")
        b = self.feature("b", f"S = echo run >> {count}; echo from-b")
        self.assertEqual(adev.resolve_inputs([a, b], self.config), {"S": "from-a"})
        self.assertEqual(count.read_text(), "run\n")

    def test_same_command_runs_once(self):
        count = self.tmp / "count"
        cmd = f"echo run >> {count}; echo v"
        f = self.feature("f", f"A = {cmd}", f"B = {cmd}")
        self.assertEqual(adev.resolve_inputs([f], self.config), {"A": "v", "B": "v"})
        self.assertEqual(count.read_text(), "run\n")

    def test_unselected_inputs_never_run(self):
        # Both commands would fail if they ran.
        self.write_config("UNUSED = false")
        self.feature("unselected", "OTHER = false")
        f = self.feature("f", "X = echo x")
        self.assertEqual(adev.resolve_inputs([f], self.config), {"X": "x"})

    def test_failed_command_names_input_and_command_not_output(self):
        cmd = "printf 'sec%s' ret-output; exit 4"
        msg = self.resolve_error([self.feature("f", f"X = {cmd}")])
        # Exact match: names input, feature and command; the output "secret-output" is absent.
        self.assertEqual(msg, f"adev: input X (feature f): command failed (exit 4): {cmd}")

    def test_empty_output_is_error(self):
        msg = self.resolve_error([self.feature("f", "X = printf '\\n'")])
        self.assertIn("input X (feature f): command printed nothing", msg)

    def test_non_utf8_output_is_error(self):
        msg = self.resolve_error([self.feature("f", "X = printf '\\377'")])
        self.assertIn("input X (feature f): output is not UTF-8 text", msg)

    def test_nul_output_is_error(self):
        msg = self.resolve_error([self.feature("f", "X = printf 'a\\0b'")])
        self.assertIn("input X (feature f): output contains NUL bytes", msg)

    def test_missing_required_input_names_config_file(self):
        msg = self.resolve_error([self.feature("f", "X =")])
        self.assertEqual(msg, f"adev: input X (feature f) needs a command in the [inputs] section of {self.config}")

    def test_empty_config_entry_is_error(self):
        self.write_config("X =")
        msg = self.resolve_error([self.feature("f", "X = echo default")])
        self.assertIn(str(self.config), msg)

    def test_trailing_newlines_stripped_like_command_substitution(self):
        f = self.feature("f", "X = printf 'a\\n\\nb\\n\\n'")
        self.assertEqual(adev.resolve_inputs([f], self.config), {"X": "a\n\nb"})

    def test_default_runs_in_feature_dir(self):
        f = self.feature("f", "X = pwd -P", directory=self.user)
        self.assertEqual(adev.resolve_inputs([f], self.config)["X"], str(self.user.resolve()))

    def test_same_command_in_two_feature_dirs_runs_in_each(self):
        (self.user / "v").parent.mkdir(parents=True)
        (self.user / "v").write_text("user v")
        (self.repo / "v").parent.mkdir(parents=True)
        (self.repo / "v").write_text("repo v")
        a = self.feature("a", "A = cat ./v", directory=self.user)
        b = self.feature("b", "B = cat ./v", directory=self.repo)
        self.assertEqual(adev.resolve_inputs([a, b], self.config), {"A": "user v", "B": "repo v"})

    def test_config_command_runs_in_config_dir(self):
        self.write_config("X = pwd -P")
        f = self.feature("f", "X = false")
        self.assertEqual(adev.resolve_inputs([f], self.config)["X"], str(self.config.parent.resolve()))


class LoadConfigTest(IsolatedTest):
    def test_keeps_case_percent_and_quotes(self):
        path = self.tmp / "config"
        path.write_text("[inputs]\nJIRA_TOKEN = op read \"op://Private/Jira/credential\"\nP = echo 100%\n",
                        encoding="utf-8")
        self.assertEqual(adev.load_config(path), {
            "JIRA_TOKEN": 'op read "op://Private/Jira/credential"',
            "P": "echo 100%",
        })

    @unittest.skipIf(os.geteuid() == 0, "root can read mode-000 files")
    def test_unreadable_file_is_error(self):
        # Silently ignoring it would run feature defaults instead of the user's commands.
        path = self.tmp / "config"
        path.write_text("[inputs]\nX = echo x\n", encoding="utf-8")
        path.chmod(0)
        with self.assertRaises(SystemExit) as cm:
            adev.load_config(path)
        self.assertTrue(str(cm.exception).startswith(f"adev: config {path}: "), cm.exception)

    def test_syntax_error_is_clean_exit(self):
        path = self.tmp / "config"
        path.write_text("[inputs]\nno equals sign\n", encoding="utf-8")
        with self.assertRaises(SystemExit) as cm:
            adev.load_config(path)
        self.assertTrue(str(cm.exception).startswith(f"adev: config {path}: "), cm.exception)


class BuildScriptTest(IsolatedTest):
    def run_script(self, body, values=None, inputs="", after=""):
        path = write_feature(self.repo, "f", inputs + body)
        # adev appends its "mark applied" step after the built script.
        script = adev.build_script("vm1", adev.parse_feature(path), values or {}) + after
        # The script comes on stdin, as it does over ssh.
        return subprocess.run(["bash", "-s"], input=script.encode("utf-8"), stdout=subprocess.PIPE)

    def test_value_round_trips_byte_for_byte(self):
        value = "it's $(touch pwned) `id` \\ \"q\"\nline2\n\u00e9"
        proc = self.run_script('printf %s "$X"', {"X": value}, "# input X = echo unused\n")
        self.assertEqual(proc.stdout.decode("utf-8"), value)
        self.assertFalse((self.tmp / "pwned").exists())

    def test_vm_and_feature_names_are_set(self):
        proc = self.run_script('echo "$ADEV_VM $ADEV_FEATURE"')
        self.assertEqual(proc.stdout, b"vm1 f\n")

    def test_body_cannot_read_rest_of_script(self):
        proc = self.run_script("cat\necho after\n", after="echo marker\n")
        self.assertEqual((proc.returncode, proc.stdout), (0, b"after\nmarker\n"))

    def test_failing_command_stops_script(self):
        proc = self.run_script("false\necho not reached\n")
        self.assertEqual((proc.returncode, proc.stdout), (1, b""))

    def test_undefined_variable_stops_script(self):
        proc = self.run_script('echo "$UNDEFINED"\necho not reached\n')
        self.assertEqual((proc.returncode != 0, proc.stdout), (True, b""))

    def test_failure_inside_pipeline_stops_script(self):
        proc = self.run_script("false | true\necho not reached\n")
        self.assertEqual((proc.returncode != 0, proc.stdout), (True, b""))

    def test_exit_status_propagates(self):
        self.assertEqual(self.run_script("exit 3\n").returncode, 3)

    def test_header_only_feature_succeeds(self):
        proc = self.run_script("# description: nothing to do\n", after="echo marker\n")
        self.assertEqual((proc.returncode, proc.stdout), (0, b"marker\n"))

    def test_exit_0_continues_with_appended_lines(self):
        proc = self.run_script("exit 0\n", after="echo marker\n")
        self.assertEqual((proc.returncode, proc.stdout), (0, b"marker\n"))


class CliTest(IsolatedTest):
    def parse(self, *argv):
        seen = []
        with mock.patch.object(adev, "cmd_new", seen.append), mock.patch.object(adev, "cmd_add", seen.append):
            adev.main(list(argv))
        return seen[0]

    def test_features_after_options(self):
        # Python < 3.12 argparse would reject the trailing "b".
        args = self.parse("new", "vm", "a", "--cpus", "2", "--memory", "3", "b")
        self.assertEqual((args.features, args.cpus, args.memory), (["a", "b"], 2, 3.0))

    def test_extra_args_rejected_without_features(self):
        with contextlib.redirect_stderr(io.StringIO()), self.assertRaises(SystemExit):
            adev.main(["ls", "x"])

    def test_unknown_option_still_rejected(self):
        with contextlib.redirect_stderr(io.StringIO()), self.assertRaises(SystemExit):
            self.parse("add", "vm", "x", "--bogus")

    def test_run_order_base_first_no_duplicates(self):
        self.assertEqual(adev.run_order(["x", "base", "y", "x"]), ["base", "x", "y"])


class RunEngineTest(IsolatedTest):
    def setUp(self):
        super().setUp()
        self.ssh = ["ssh", "-F", "cfg", "lima-vm"]
        self.ssh_calls = []
        self.ssh_rc = 0
        real_run = subprocess.run

        def fake_run(argv, **kwargs):  # intercept ssh only; input commands really run
            if argv[0] != "ssh":
                return real_run(argv, **kwargs)
            self.ssh_calls.append((argv, kwargs.get("input")))
            return subprocess.CompletedProcess(argv, self.ssh_rc)

        patcher = mock.patch.object(adev.subprocess, "run", fake_run)
        patcher.start()
        self.addCleanup(patcher.stop)

    def test_values_only_on_stdin(self):
        f = adev.parse_feature(write_feature(self.repo, "f", "# input X = echo s3cr3t\necho body\n"))
        with contextlib.redirect_stderr(io.StringIO()):
            adev.run_features("vm", self.ssh, [f], adev.resolve_inputs([f], self.tmp / "config"))
        (argv, stdin), = self.ssh_calls
        self.assertEqual(argv, self.ssh + ["bash", "-l", "-s"])
        self.assertIn(b"X=s3cr3t\n", stdin)
        # Clearing the marker first means a failed --force re-run is not skipped later.
        self.assertTrue(stdin.startswith(b"sudo rm -f /var/lib/adev/done/f || exit 1\n"))
        self.assertTrue(stdin.endswith(b"sudo install -D -m 644 /dev/null /var/lib/adev/done/f\n"))

    def test_failure_stops_and_names_remaining_features(self):
        fs = [adev.parse_feature(write_feature(self.repo, n, "")) for n in ("a", "b")]
        self.ssh_rc = 1
        with contextlib.redirect_stderr(io.StringIO()), self.assertRaises(SystemExit) as cm:
            adev.run_features("vm", self.ssh, fs, {})
        self.assertEqual(len(self.ssh_calls), 1)  # b never ran
        self.assertEqual(str(cm.exception), "adev: feature a failed; fix and re-run: adev add vm a b")


class CommandTest(IsolatedTest):
    def add(self, *argv, done):
        for name in ("base", "x", "y"):
            write_feature(self.repo, name, "")
        ran, err = [], io.StringIO()
        with mock.patch.object(adev, "ssh_argv", return_value=["ssh"]), \
                mock.patch.object(adev, "applied", return_value=done), \
                mock.patch.object(adev, "run_features", lambda vm, ssh, fs, values: ran.extend(f.name for f in fs)), \
                contextlib.redirect_stderr(err):
            adev.main(["add", *argv])
        return ran, err.getvalue()

    def test_applied_features_are_skipped(self):
        ran, err = self.add("vm", "x", "y", done={"base", "x"})
        self.assertEqual(ran, ["y"])
        self.assertEqual(err, "--> skip base (applied)\n--> skip x (applied)\n")

    def test_unapplied_base_runs_first(self):
        # e.g. a 'new' that failed during base is resumed by 'add'.
        ran, _ = self.add("vm", "x", done=set())
        self.assertEqual(ran, ["base", "x"])

    def test_new_refuses_existing_vm(self):
        with mock.patch.object(adev, "vm_list", return_value={"vm": {}}), \
                mock.patch.object(adev, "vm_create") as create, self.assertRaises(SystemExit) as cm:
            adev.main(["new", "vm"])
        self.assertEqual(str(cm.exception),
                         "adev: VM vm exists; use 'adev add vm ...', or 'adev rm vm' if it is broken")
        create.assert_not_called()

    def test_new_resolves_inputs_once(self):
        count = self.tmp / "count"
        write_feature(self.repo, "base", f"# input X = echo run >> {count}; echo v\n")
        with mock.patch.object(adev, "vm_list", return_value={}), \
                mock.patch.object(adev, "vm_create"), \
                mock.patch.object(adev, "ssh_argv", return_value=["ssh"]), \
                mock.patch.object(adev, "run_features") as run:
            adev.main(["new", "vm"])
        self.assertEqual(run.call_args.args[3], {"X": "v"})
        self.assertEqual(count.read_text(), "run\n")

    def test_force_reruns_only_named_features(self):
        ran, _ = self.add("--force", "vm", "x", done={"base", "x"})
        self.assertEqual(ran, ["x"])


class SshCommandTest(IsolatedTest):
    def ssh(self, *cmd, stdin_tty=False, stdout_tty=False):
        with mock.patch.object(adev, "ssh_argv", return_value=["ssh", "-F", "cfg", "lima-vm"]), \
                mock.patch.object(adev.sys.stdin, "isatty", return_value=stdin_tty), \
                mock.patch.object(adev.sys.stdout, "isatty", return_value=stdout_tty), \
                mock.patch.object(adev.os, "execvp") as execvp:
            adev.main(["ssh", "vm", *cmd])
        (file, ssh_argv), = [c.args for c in execvp.call_args_list]
        self.assertEqual(file, ssh_argv[0])
        return ssh_argv

    def test_no_cmd_opens_shell(self):
        self.assertEqual(self.ssh(), ["ssh", "-F", "cfg", "lima-vm"])

    def test_cmd_words_stay_arguments_options_included(self):
        # -p belongs to the remote command, not to adev.
        argv = self.ssh("bob", "-p", "hello world", "it's \"quoted\"")
        self.assertEqual(argv[:5], ["ssh", "-F", "cfg", "lima-vm", "--"])
        (remote,) = argv[5:]  # ssh sends one string to the remote shell
        self.assertEqual(shlex.split(remote), ["bob", "-p", "hello world", "it's \"quoted\""])

    def test_shell_syntax_is_not_interpreted(self):
        (remote,) = self.ssh("ls", "|", "wc", "-l")[5:]
        self.assertEqual(remote, "ls '|' wc -l")

    def test_empty_argument_is_kept(self):
        (remote,) = self.ssh("echo", "")[5:]
        self.assertEqual(shlex.split(remote), ["echo", ""])

    def test_t_only_when_stdin_and_stdout_are_ttys(self):
        self.assertEqual(self.ssh("bob", stdin_tty=True, stdout_tty=True),
                         ["ssh", "-t", "-F", "cfg", "lima-vm", "--", "bob"])
        # $(adev ssh vm ...) from a terminal: no pty, so no CRLF and no stderr mixed into stdout.
        self.assertEqual(self.ssh("bob", stdin_tty=True), ["ssh", "-F", "cfg", "lima-vm", "--", "bob"])


if __name__ == "__main__":
    unittest.main()
