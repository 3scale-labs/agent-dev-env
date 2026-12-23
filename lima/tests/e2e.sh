#!/bin/bash
# End-to-end test of adev against real Lima. Creates and deletes the VM adev-e2e.
# Needs the user-side sample from the README: lima/user-features/hello.sh verbatim
# (this script exports a random HELLO_SECRET for it) and ~/.config/adev/config with
# "HELLO_GREETING = echo overridden by config"; plus the host credentials the built-in
# features read by default. If the config defines JIRA_TOKEN (and JIRA_SITE/JIRA_EMAIL), jira
# is tested for real; otherwise a bogus token must be rejected. Takes 3-10 minutes; smoke
# calls use real quota.
# Never prints secret values: secrets are only fed to commands on stdin or via files.
set -euo pipefail

VM=adev-e2e
REPO=$(cd "$(dirname "$0")/../.." && pwd -P)  # physical, like the paths adev prints
CONFIG=${XDG_CONFIG_HOME:-$HOME/.config}/adev
HELLO=$REPO/lima/user-features/hello.sh
HOST_PORT=8765   # host loopback http.server
GUEST_PORT=8766  # guest http.server (must not be forwarded to the host)
# Public repo cloned in the guest for a `git app-push -n` (dry run: nothing is ever pushed).
DRY_RUN_REPO=https://github.com/3scale-labs/agent-dev-env.git
START=$SECONDS
# No tty on stdin: `adev ssh` would add -t, and a pty turns output newlines into \r\n.
exec </dev/null

adev() { "$REPO/lima/adev" "$@"; }
pass() { echo "PASS ($((SECONDS - START))s): $*"; }
fail() { echo "FAIL ($((SECONDS - START))s): $*" >&2; exit 1; }
step() { echo; echo "=== ($((SECONDS - START))s) $*"; }
port_free() { python3 -c 'import socket,sys; socket.socket().bind(("127.0.0.1", int(sys.argv[1])))' "$1" 2>/dev/null; }
vm_exists() { limactl list -q 2>/dev/null | grep -qx "$VM"; }
# Exit status of a guest command that gets the e2e secret on stdin (never in argv).
guest_rc_with_secret() { local rc=0; printenv HELLO_SECRET | adev ssh "$VM" bash -c "$1" || rc=$?; echo "$rc"; }
# Applied features of the VM, as printed by `adev ls`.
ls_features() { adev ls | awk -v vm="$VM" '$1 == vm { print $3 }'; }
# Exit 0 if the config file defines input $2 (same parser settings as adev; prints no value).
config_has() {
  python3 - "$1" "$2" <<'EOF'
import configparser, sys
p = configparser.ConfigParser(interpolation=None)
p.optionxform = str
p.read(sys.argv[1])
sys.exit(0 if p.has_option("inputs", sys.argv[2]) else 1)
EOF
}

step "preconditions"
[[ -z ${ADEV_FEATURES_PATH:-} ]] || fail "unset ADEV_FEATURES_PATH; this test uses the default search path"
command -v limactl >/dev/null || fail "limactl not on PATH"
! vm_exists || fail "VM $VM already exists; delete it first (adev rm $VM)"
[[ -r $HELLO ]] || fail "missing $HELLO (README sample)"
grep -q 'printenv HELLO_SECRET' "$HELLO" \
  || fail "$HELLO is not the README sample (HELLO_SECRET = printenv HELLO_SECRET)"
# adev prints resolved paths; lima/user-features may be a symlink.
HELLO=$(cd "$(dirname "$HELLO")" && pwd -P)/hello.sh
grep -qx 'HELLO_GREETING = echo overridden by config' "$CONFIG/config" \
  || fail "missing 'HELLO_GREETING = echo overridden by config' in $CONFIG/config"
for f in ~/.config/gcloud/application_default_credentials.json "${CODEX_HOME:-$HOME/.codex}/config.toml" \
         "${GITHUB_APP_KEY:-}"; do
  [[ -r $f ]] || fail "host file $f (feature default input) not readable"
done
for v in BOBSHELL_API_KEY GITHUB_APP_ID GITHUB_INSTALLATION_ID GITHUB_APP_KEY; do
  printenv "$v" >/dev/null || fail "host env var $v (feature default input) not set"
done
# Helper-based defaults (output discarded: never printed).
"$REPO/lima/bin/codex-auth" >/dev/null || fail "lima/bin/codex-auth (CODEX_AUTH_JSON default) failed"
for v in CLOUD_ML_REGION ANTHROPIC_VERTEX_PROJECT_ID; do
  "$REPO/lima/bin/claude-env" "$v" >/dev/null || fail "lima/bin/claude-env $v (feature default input) failed"
done
port_free "$HOST_PORT" || fail "host port $HOST_PORT is in use"
# A host listener on GUEST_PORT would make the port-forward check fail for the wrong reason.
port_free "$GUEST_PORT" || fail "host port $GUEST_PORT is in use"
pass "preconditions"

TMP=$(mktemp -d)
HTTP_PID=
ADD_PID=
cleanup() {
  [[ -z $HTTP_PID ]] || kill "$HTTP_PID" 2>/dev/null || :
  [[ -z $ADD_PID ]] || kill "$ADD_PID" 2>/dev/null || :
  if vm_exists; then adev rm "$VM" || :; fi
  rm -rf "$TMP"
}
trap cleanup EXIT

HELLO_SECRET=$(od -An -N16 -tx1 /dev/urandom | tr -d ' \n')
export HELLO_SECRET
(umask 077; printenv HELLO_SECRET > "$TMP/secret")  # grep -f pattern file for host scans

step "adev features"
# Discovery: the 6 built-ins plus the user's hello, each listed exactly once.
[[ $(adev features | awk '{print $1}' | sort | tr '\n' ' ') == "base bob claude-local-vertex codex-from-local gh hello jira " ]] \
  || fail "adev features does not list exactly the 6 built-ins + hello"
# hello comes from lima/user-features, not from anywhere else.
adev features | grep -qF "($HELLO)" || fail "hello not discovered from $HELLO"
pass "adev features lists base bob claude-local-vertex codex-from-local gh hello jira"

step "adev new $VM --cpus 2 --memory 3 hello"
adev new "$VM" --cpus 2 --memory 3 hello || fail "adev new failed"
# base always runs first and both features get a marker on success.
[[ $(ls_features) == "base,hello" ]] || fail "markers after new: '$(ls_features)', want 'base,hello'"
pass "markers base,hello"
# Config overrides the feature default, and the user-features copy was used.
[[ $(adev ssh "$VM" bash -c 'cat ~/.config/hello/greeting') == "overridden by config" ]] || fail "greeting not from config"
pass "greeting = 'overridden by config'"
# ~/AGENTS.md is base's fragment alone, and AGENTS_MD itself lacks gh's text, so finding that text
# later proves it comes from gh.
adev ssh "$VM" bash -c 'cmp -s ~/AGENTS.md ~/.config/adev/agents.d/00-base.md' || fail "guest AGENTS.md is not base's fragment"
rc=0; adev ssh "$VM" bash -c 'grep -qF "git app-push REMOTE BRANCH" ~/AGENTS.md' || rc=$?
[[ $rc == 1 ]] || fail "gh instructions in ~/AGENTS.md without gh (or grep error, rc $rc)"
pass "guest AGENTS.md = base fragment, no git app-push"
# Secret files are 0600 and owned by the guest user (usually the host user name, but Lima
# uses "lima" for host names that are not valid Linux user names).
guest_user=$(adev ssh "$VM" id -un)
[[ $(adev ssh "$VM" bash -c 'stat -c "%a %U" ~/.config/hello/secret') == "600 $guest_user" ]] || fail "secret file mode/owner"
pass "secret file is 600 $guest_user"
# The secret arrives byte for byte (value + newline) without being printed.
[[ $(guest_rc_with_secret 'cmp -s - ~/.config/hello/secret') == 0 ]] || fail "guest secret differs from host value"
pass "guest secret matches host value"
# Positive control: the stdin-fed grep used below does detect the secret where it is.
[[ $(guest_rc_with_secret 'grep -qF -f - ~/.config/hello/secret') == 0 ]] || fail "positive control: grep missed the secret"
pass "positive control: stdin-fed grep finds the secret in ~/.config/hello/secret"
# Secrets must not go to the world-readable /etc/environment (bug of the old example). rc 1 = no match.
[[ $(guest_rc_with_secret 'grep -qF -f - /etc/environment') == 1 ]] || fail "secret in guest /etc/environment (or grep error)"
pass "secret absent from guest /etc/environment"
# Nothing logged the secret (e.g. a command line in an audit/sudo log entry).
[[ $(guest_rc_with_secret 'grep -qF -f - <(sudo journalctl -b --no-pager)') == 1 ]] || fail "secret in guest journal (or grep error)"
pass "secret absent from guest journal"
# Host side: not in the Lima instance dir (lima.yaml, cidata.iso, logs). The disk images are
# excluded because they legitimately contain the guest's secret file.
LIMA_DIR=$(limactl list --format '{{.Dir}}' "$VM")
[[ -f $LIMA_DIR/lima.yaml ]] || fail "precondition: $LIMA_DIR/lima.yaml not found"
rc=0; grep -raqF -D skip --exclude=basedisk --exclude=diffdisk -f "$TMP/secret" "$LIMA_DIR" || rc=$?
[[ $rc == 1 ]] || fail "secret found in host $LIMA_DIR (or grep error, rc $rc)"
pass "secret absent from host $LIMA_DIR (excluding disk images)"
# mounts: [] -- no host directory is shared (findmnt exits 0 even with no match: test output).
[[ -z $(adev ssh "$VM" bash -c 'findmnt -n -t virtiofs,9p,fuse.sshfs || :') ]] || fail "guest has host mounts"
pass "no virtiofs/9p/sshfs mounts in guest"
# adev ssh keeps argument boundaries (spaces, quotes, shell characters) like limactl shell.
# shellcheck disable=SC2016  # $HOME must reach the guest unexpanded
[[ $(adev ssh "$VM" printf '%s|' 'a b' "it's \"q\"" '$HOME' '*') == "a b|it's \"q\"|\$HOME|*|" ]] \
  || fail "adev ssh did not keep argument boundaries"
pass "adev ssh keeps argument boundaries"
adev ssh "$VM" grep -qx 'makestep 1.0 -1' /etc/chrony.conf || fail "base did not set chrony makestep 1.0 -1"
pass "chrony always steps (makestep 1.0 -1)"
# A skewed guest clock (as after host suspend/resume; breaks GitHub App JWTs) is reset to the host's
# by Lima >= 2.1 within its 10 s sync interval; chrony alone would only slew 10 min over hours.
skew=$(( $(adev ssh "$VM" bash -c 'sudo date -s "-10 min" >/dev/null && date +%s') - $(date +%s) ))
(( skew < -590 )) || fail "precondition: guest clock not set back 10 min (skew ${skew}s)"
for _ in {1..10}; do
  sleep 3
  skew=$(( $(adev ssh "$VM" date +%s) - $(date +%s) ))
  (( skew > -3 && skew < 3 )) && break  # margin for ssh latency
done
(( skew > -3 && skew < 3 )) || fail "guest clock still ${skew}s off the host 30 s after a 10 min skew"
pass "guest clock back in sync with the host after a 10 min skew"

# Port forwarding is disabled: a guest server on 0.0.0.0 must not appear on host localhost.
adev ssh "$VM" bash -c "nohup python3 -m http.server $GUEST_PORT </dev/null >/dev/null 2>&1 &"
sleep 3
# Control: the guest server is actually up, so a host failure below means "not forwarded".
adev ssh "$VM" curl -fs -o /dev/null --max-time 3 "http://127.0.0.1:$GUEST_PORT" || fail "guest http.server not running"
! curl -fs -o /dev/null --max-time 3 "http://127.0.0.1:$GUEST_PORT" || fail "guest port $GUEST_PORT is forwarded to host"
pass "guest port $GUEST_PORT not forwarded to host"

# Host loopback: blocked on macOS (vz + hostLoopback=false); Lima's qemu driver cannot block it.
mkdir "$TMP/www"
python3 -m http.server "$HOST_PORT" --bind 127.0.0.1 --directory "$TMP/www" >/dev/null 2>&1 &
HTTP_PID=$!
sleep 2
# Control: the host server is up, so a guest failure means "blocked", not "not started".
curl -fs -o /dev/null --max-time 3 "http://127.0.0.1:$HOST_PORT" || fail "host http.server not running"
rc=0; adev ssh "$VM" curl -fs -o /dev/null --max-time 3 "http://host.lima.internal:$HOST_PORT" || rc=$?
if [[ $(uname -s) == Darwin ]]; then
  [[ $rc != 0 ]] || fail "guest can reach host loopback on macOS"
  pass "guest cannot reach host loopback"
elif [[ $rc == 0 ]]; then
  echo "NOTE: guest can reach host loopback (Lima qemu limitation, see README)"
else
  echo "NOTE: guest could not reach host loopback (curl rc $rc); unexpected on Linux/qemu"
fi
kill "$HTTP_PID"; HTTP_PID=

step "skip and --force"
# An applied feature is skipped (and base, implicit, too).
out=$(adev add "$VM" hello 2>&1) || fail "add hello (already applied) failed"
grep -qx -- '--> skip hello (applied)' <<<"$out" || fail "add hello did not skip"
grep -qx -- '--> skip base (applied)' <<<"$out" || fail "add hello did not skip base"
pass "add skips applied hello and base"
# --force really re-runs the named feature: a deleted output file comes back.
adev ssh "$VM" bash -c 'rm ~/.config/hello/greeting'
if [[ -r /proc/self/cmdline ]]; then
  # Positive control for the argv scan: a process with the secret in argv is detected.
  bash -c 'sleep 3; :' "$HELLO_SECRET" &
  sleep 1
  grep -qaF -f "$TMP/secret" /proc/[0-9]*/cmdline 2>/dev/null || fail "positive control: argv scan missed the secret"
  wait
  pass "positive control: argv scan detects the secret"
  # While adev resolves and delivers inputs, no host process has the secret in argv.
  adev add --force "$VM" hello >"$TMP/force.log" 2>&1 &
  ADD_PID=$! hits=0
  while kill -0 "$ADD_PID" 2>/dev/null; do
    if grep -qaF -f "$TMP/secret" /proc/[0-9]*/cmdline 2>/dev/null; then hits=$((hits + 1)); fi
  done
  wait "$ADD_PID" || { cat "$TMP/force.log"; fail "add --force hello failed"; }
  ADD_PID=
  [[ $hits == 0 ]] || fail "secret seen in host argv $hits times during add --force"
  pass "secret never in host argv during add --force (sampled)"
else
  echo "NOTE: no /proc on this host; skipping host argv scan"
  adev add --force "$VM" hello >"$TMP/force.log" 2>&1 || { cat "$TMP/force.log"; fail "add --force hello failed"; }
fi
grep -qx -- '--> hello' "$TMP/force.log" || fail "add --force did not run hello"
! grep -q -- '--> base' "$TMP/force.log" || fail "add --force re-ran implicit base"
[[ $(adev ssh "$VM" bash -c 'cat ~/.config/hello/greeting') == "overridden by config" ]] || fail "--force did not recreate greeting"
pass "add --force re-ran hello only"

step "adev add $VM claude-local-vertex codex-from-local gh bob"
adev add "$VM" claude-local-vertex codex-from-local gh bob || fail "adev add of the agent features failed"
# Each agent's user-level instructions file links to ~/AGENTS.md.
# shellcheck disable=SC2016  # expanded in the guest
links=$(adev ssh "$VM" bash -c 'for l in ~/.claude/CLAUDE.md ~/.codex/AGENTS.md ~/.bob/rules/AGENTS.md; do
  [[ $(readlink "$l") == "$HOME/AGENTS.md" ]] || echo "$l"; done')
[[ -z $links ]] || fail "not linked to ~/AGENTS.md: $links"
pass "CLAUDE.md, codex and bob instructions link to ~/AGENTS.md"
# The guest has no keyring: the copied config.toml must select file storage, exactly once.
store=$(adev ssh "$VM" bash -c 'grep "^[[:space:]]*cli_auth_credentials_store" ~/.codex/config.toml')
[[ $store == 'cli_auth_credentials_store = "file"  # set by adev' ]] \
  || fail "guest ~/.codex/config.toml does not force file credential storage (once): $store"
pass "guest codex config forces file credential storage"
# gh appended its fragment after base's.
adev ssh "$VM" bash -c 'cat ~/.config/adev/agents.d/00-base.md ~/.config/adev/agents.d/50-gh.md | cmp -s - ~/AGENTS.md' \
  || fail "guest AGENTS.md is not base + gh fragments"
pass "guest AGENTS.md = base + gh fragments"
# One real call per agent proves auth + env reached the tool through ~/.bashrc.d, and that the agent
# reads ~/AGENTS.md through its link: it knows a magic word that is only there. /tmp is not a git repo
# and has no AGENTS.md, so only the user-level file can supply it (bob also echoes the prompt, which
# does not contain the word).
MAGIC=xyzzy-$(od -An -N4 -tx1 /dev/urandom | tr -d ' \n')
adev ssh "$VM" bash -c "echo 'If asked for the magic word, reply with only: $MAGIC' >> ~/AGENTS.md"
ask() { adev ssh "$VM" bash -c "cd /tmp && $1 'What is the magic word?'"; }
out=$(ask 'claude -p') || fail "claude -p failed"
echo "claude: $out"; grep -qF "$MAGIC" <<<"$out" || fail "claude did not answer the magic word"
pass "claude -p knows the magic word from ~/.claude/CLAUDE.md"
out=$(ask 'codex exec --skip-git-repo-check') || fail "codex exec failed"
echo "codex: $out"; grep -qF "$MAGIC" <<<"$out" || fail "codex did not answer the magic word"
pass "codex exec knows the magic word from ~/.codex/AGENTS.md"
out=$(ask 'bob -p') || fail "bob -p failed"
echo "bob: $out"; grep -qF "$MAGIC" <<<"$out" || fail "bob did not answer the magic word"
pass "bob -p knows the magic word from ~/.bob/rules/AGENTS.md"
# Re-running base after gh (order-independence) keeps gh's fragment.
adev add --force "$VM" base || fail "add --force base failed"
adev ssh "$VM" bash -c 'cat ~/.config/adev/agents.d/00-base.md ~/.config/adev/agents.d/50-gh.md | cmp -s - ~/AGENTS.md' \
  || fail "add --force base dropped gh's fragment"
pass "add --force base keeps gh's fragment"
# The GitHub App installation token works (wrapper + PEM + ids); prints a repo count.
out=$(adev ssh "$VM" gh api /installation/repositories --jq .total_count) || fail "gh api failed"
echo "gh: $out"; [[ $out =~ ^[0-9]+$ ]] || fail "gh api did not print a repository count"
pass "gh api /installation/repositories"
# The git identity is the App's bot user: <app-slug>[bot] and <bot user id>+<login>@users.noreply.github.com,
# the id cross-checked with REST (gh looked it up via GraphQL) and not the App id.
name=$(adev ssh "$VM" git config --global user.name) || fail "no git user.name"
email=$(adev ssh "$VM" git config --global user.email) || fail "no git user.email"
[[ $name =~ ^[a-z0-9-]+\[bot\]$ ]] || fail "git user.name '$name' is not <app-slug>[bot]"
id=$(adev ssh "$VM" gh api "/users/${name%'[bot]'}%5Bbot%5D" --jq .id) || fail "gh api /users/$name failed"
[[ $id =~ ^[0-9]+$ && $id != "$GITHUB_APP_ID" ]] || fail "bot user id '$id' is not a number distinct from the App id"
[[ $email == "$id+$name@users.noreply.github.com" ]] || fail "git user.email '$email' is not the bot's noreply address"
pass "git identity $name <$email>"
# git app-push re-creates a commit made with that identity, but not a human's (dry run, new branch
# name that is never created; the clone is deleted).
# shellcheck disable=SC2016  # expanded in the guest
out=$(adev ssh "$VM" bash -c 'set -e; d=$(mktemp -d); trap "rm -rf $d" EXIT; cd "$d"
  git clone -q --depth 1 "$1" r && cd r
  git commit -q --allow-empty --author "Human <human@example.com>" -m "adev-e2e human"
  git commit -q --allow-empty -m "adev-e2e agent"
  git app-push -n origin adev-e2e-dry-run-never-pushed' _ "$DRY_RUN_REPO") || fail "git app-push -n failed"
echo "$out"
grep -qE '^  push  [0-9a-f]{12}  adev-e2e human$' <<<"$out" || fail "human commit not planned for git push"
grep -qE '^  API   [0-9a-f]{12}  adev-e2e agent$' <<<"$out" || fail "agent commit not planned for the API"
pass "git app-push -n: agent commit via API, human commit via push"

want="base,bob,claude-local-vertex,codex-from-local,gh,hello"
if config_has "$CONFIG/config" JIRA_TOKEN; then
  step "jira (positive: $CONFIG/config defines JIRA_TOKEN)"
  adev add "$VM" jira || fail "adev add jira failed"
  # The token from the user's secret command logs acli in.
  adev ssh "$VM" acli jira project list --limit 1 || fail "acli jira project list failed"
  pass "acli jira project list"
  want="base,bob,claude-local-vertex,codex-from-local,gh,hello,jira"
else
  step "jira (negative: no JIRA_TOKEN in $CONFIG/config, using a bogus token)"
  mkdir -p "$TMP/xdg/adev"
  (umask 077; cat > "$TMP/xdg/adev/config" <<EOF
[inputs]
JIRA_SITE = echo adev-e2e-invalid.atlassian.net
JIRA_EMAIL = echo adev-e2e@example.invalid
JIRA_TOKEN = echo $(od -An -N16 -tx1 /dev/urandom | tr -d ' \n')
EOF
)
  # A rejected login must fail the feature (non-zero exit) and leave no marker.
  rc=0; XDG_CONFIG_HOME=$TMP/xdg adev add "$VM" jira || rc=$?
  [[ $rc != 0 ]] || fail "jira with a bogus token succeeded"
  [[ ,$(ls_features), != *,jira,* ]] || fail "jira marker written despite failure"
  # acli got installed, so the failure was the login, not the install.
  adev ssh "$VM" bash -c 'command -v acli >/dev/null' || fail "acli not installed; failure was not the login"
  pass "jira with bogus token fails (rc $rc), acli installed, no marker"
fi

step "adev ls and rm"
# Every successful feature left its marker.
[[ $(ls_features) == "$want" ]] || fail "adev ls features '$(ls_features)', want '$want'"
pass "adev ls shows $want"
adev rm "$VM"
# rm really deletes the instance.
! vm_exists || fail "$VM still listed by limactl after adev rm"
pass "adev rm $VM"

echo
echo "ALL PASSED in $((SECONDS - START))s"
