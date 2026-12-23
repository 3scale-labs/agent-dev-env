"""Unit tests for the host-side input helpers in lima/bin/; no VM needed."""
import contextlib
import hashlib
import io
import json
import os
import subprocess
import sys
import tempfile
import unittest
import unittest.mock
from pathlib import Path

BIN = Path(__file__).resolve().parent.parent / "bin"
CODEX_AUTH = BIN / "codex-auth"
CLAUDE_ENV = BIN / "claude-env"
AUTH = {"OPENAI_API_KEY": None, "tokens": {"refresh_token": "r", "id_token": "\u00e9"}}

# Stands in for macOS `security`: records its argv, then prints $FAKE_SECURITY_OUT (exit 44 if unset, like
# "item not found"). Real `security -w` prints the value plus a newline.
FAKE_SECURITY = """#!/bin/sh
printf '%s\\n' "$@" > "$FAKE_SECURITY_ARGS"
[ -n "${FAKE_SECURITY_OUT+x}" ] || exit 44
printf '%s\\n' "$FAKE_SECURITY_OUT"
"""


def run(script, *args, env):
    return subprocess.run([sys.executable, str(script), *args], env=env, capture_output=True, text=True)


class CodexAuthTest(unittest.TestCase):
    def setUp(self):
        tmp = tempfile.TemporaryDirectory()
        self.addCleanup(tmp.cleanup)
        self.tmp = Path(tmp.name)
        self.home = self.tmp / "home"
        (self.home / ".codex").mkdir(parents=True)
        bindir = self.tmp / "bin"
        bindir.mkdir()
        (bindir / "security").write_text(FAKE_SECURITY)
        (bindir / "security").chmod(0o755)
        self.fake_security = str(bindir / "security")
        self.args_file = self.tmp / "security-args"
        self.env = {"HOME": str(self.home), "PATH": os.environ["PATH"], "FAKE_SECURITY_ARGS": str(self.args_file)}

    def darwin(self, **env):
        """Run codex-auth in-process as if on macOS, with the fake `security`; returns (exit code, stdout, stderr)."""
        script = {"__name__": "codex_auth"}
        exec(compile(CODEX_AUTH.read_text(), str(CODEX_AUTH), "exec"), script)
        script["SECURITY"] = self.fake_security
        out, err = io.TextIOWrapper(io.BytesIO(), encoding="utf-8"), io.StringIO()
        code = 0
        with unittest.mock.patch.dict(os.environ, {**self.env, **env}, clear=True), \
                unittest.mock.patch.object(sys, "platform", "darwin"), \
                contextlib.redirect_stdout(out), contextlib.redirect_stderr(err):
            try:
                script["main"]()
            except SystemExit as e:
                code, msg = (e.code, "") if isinstance(e.code, int) else (1, str(e.code))
                err.write(msg)
        out.flush()
        return code, out.buffer.getvalue().decode(), err.getvalue()

    def expected_account(self, home):
        return "cli|" + hashlib.sha256(str(Path(home).resolve()).encode()).hexdigest()[:16]

    def test_auth_json_is_printed_verbatim(self):
        (self.home / ".codex" / "auth.json").write_text('{"a": 1}\n')
        r = run(CODEX_AUTH, env=self.env)
        self.assertEqual((r.returncode, r.stdout), (0, '{"a": 1}\n'))
        self.assertFalse(self.args_file.exists())

    def test_codex_home_is_respected(self):
        other = self.tmp / "other"
        other.mkdir()
        (other / "auth.json").write_text("{}")
        (self.home / ".codex" / "auth.json").write_text('{"wrong": 1}')
        r = run(CODEX_AUTH, env={**self.env, "CODEX_HOME": str(other)})
        self.assertEqual((r.returncode, r.stdout), (0, "{}"))

    @unittest.skipIf(sys.platform == "darwin", "Linux branch")
    def test_no_auth_json_off_macos_fails_with_hint(self):
        r = run(CODEX_AUTH, env=self.env)
        self.assertEqual(r.returncode, 1)
        self.assertIn("auth.json", r.stderr)
        self.assertIn("codex login --device-auth", r.stderr)
        self.assertIn(self.expected_account(self.home / ".codex"), r.stderr)
        self.assertFalse(self.args_file.exists())

    def test_keychain_plain_value(self):
        code, out, _ = self.darwin(FAKE_SECURITY_OUT=json.dumps(AUTH, ensure_ascii=True))
        self.assertEqual(code, 0)
        self.assertEqual(json.loads(out), AUTH)
        self.assertEqual(self.args_file.read_text().splitlines(),
                         ["find-generic-password", "-s", "Codex Auth", "-a",
                          self.expected_account(self.home / ".codex"), "-w"])

    def test_keychain_hex_value_is_decoded(self):
        # `security -w` prints hex when the value has non-printable bytes (newline, non-ASCII).
        value = json.dumps(AUTH, ensure_ascii=False, indent=1)
        code, out, _ = self.darwin(FAKE_SECURITY_OUT=value.encode().hex())
        self.assertEqual(code, 0)
        self.assertEqual(out, value + "\n")

    def test_keychain_account_uses_canonical_codex_home(self):
        real = self.tmp / "real"
        real.mkdir()
        link = self.tmp / "link"
        link.symlink_to(real)
        code, _, _ = self.darwin(CODEX_HOME=str(link), FAKE_SECURITY_OUT="{}")
        self.assertEqual(code, 0)
        account = self.args_file.read_text().splitlines()[4]
        self.assertEqual(account, self.expected_account(real))

    def test_keychain_account_fixed_vector(self):
        # Independently computed: printf %s /Users/me/.codex | sha256sum | cut -c1-16
        code, _, _ = self.darwin(CODEX_HOME="/Users/me/.codex", FAKE_SECURITY_OUT="{}")
        self.assertEqual(code, 0)
        self.assertEqual(self.args_file.read_text().splitlines()[4], "cli|01a08c84bee1350d")

    def test_keychain_item_missing(self):
        code, out, err = self.darwin()
        self.assertEqual((code, out), (1, ""))
        self.assertIn("no Keychain", err)
        self.assertIn("echo none", err)

    def test_keychain_garbage_is_not_printed(self):
        # "c3" * 20 = invalid UTF-8 as hex; long enough that it cannot occur in the 16-hex account in the error.
        for garbage in ("not json SECRET", "zz", "c3" * 20):
            with self.subTest(garbage=garbage):
                code, out, err = self.darwin(FAKE_SECURITY_OUT=garbage)
                self.assertEqual((code, out), (1, ""))
                self.assertIn("not the expected JSON", err)
                self.assertNotIn(garbage, err)


class ClaudeEnvTest(unittest.TestCase):
    def setUp(self):
        tmp = tempfile.TemporaryDirectory()
        self.addCleanup(tmp.cleanup)
        self.home = Path(tmp.name)
        (self.home / ".claude").mkdir()
        self.settings = self.home / ".claude" / "settings.json"
        self.env = {"HOME": str(self.home), "PATH": os.environ["PATH"]}

    def test_settings_env_block_wins(self):
        # Like Claude Code itself, which writes settings.json "env" over the inherited environment.
        self.settings.write_text(json.dumps({"env": {"CLOUD_ML_REGION": "from-file"}}))
        for env in (self.env, {**self.env, "CLOUD_ML_REGION": "from-env"}):
            r = run(CLAUDE_ENV, "CLOUD_ML_REGION", env=env)
            self.assertEqual((r.returncode, r.stdout), (0, "from-file\n"))

    def test_environment_fallback(self):
        for content in (None, "{}", '{"env": {"OTHER": "x"}}'):
            with self.subTest(content=content):
                if content is None:
                    self.settings.unlink(missing_ok=True)
                else:
                    self.settings.write_text(content)
                r = run(CLAUDE_ENV, "CLOUD_ML_REGION", env={**self.env, "CLOUD_ML_REGION": "us-east5"})
                self.assertEqual((r.returncode, r.stdout), (0, "us-east5\n"))

    def test_usage(self):
        for args in ((), ("A", "B")):
            with self.subTest(args=args):
                r = run(CLAUDE_ENV, *args, env=self.env)
                self.assertEqual((r.returncode, r.stdout), (2, ""))
                self.assertIn("Usage: claude-env VAR", r.stderr)

    def test_claude_config_dir(self):
        other = self.home / "other"
        other.mkdir()
        (other / "settings.json").write_text(json.dumps({"env": {"X": "y"}}))
        r = run(CLAUDE_ENV, "X", env={**self.env, "CLAUDE_CONFIG_DIR": str(other)})
        self.assertEqual((r.returncode, r.stdout), (0, "y\n"))

    def test_missing_everywhere(self):
        for content in (None, "{}", '{"env": {"X": 5}}', "[]", '{"env": []}'):
            with self.subTest(content=content):
                if content is None:
                    self.settings.unlink(missing_ok=True)
                else:
                    self.settings.write_text(content)
                r = run(CLAUDE_ENV, "X", env=self.env)
                self.assertEqual((r.returncode, r.stdout), (1, ""))
                self.assertIn("X is set neither", r.stderr)

    def test_invalid_json(self):
        self.settings.write_text("{")
        r = run(CLAUDE_ENV, "X", env=self.env)
        self.assertEqual(r.returncode, 1)
        self.assertIn("not valid JSON", r.stderr)


if __name__ == "__main__":
    unittest.main()
