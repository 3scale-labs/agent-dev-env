#!/bin/bash
# Smoke test of adev against real Lima, without host credentials (runs in CI). Creates and deletes
# the VM $ADEV_SMOKE_VM (default adev-smoke) with only base plus a throwaway feature whose inputs
# come from a default command and a config override (temp ADEV_FEATURES_PATH and XDG_CONFIG_HOME).
# Takes 1-5 minutes with the Fedora image cached (mostly base installing packages).
set -euo pipefail

VM=${ADEV_SMOKE_VM:-adev-smoke}
REPO=$(cd "$(dirname "$0")/../.." && pwd -P)
START=$SECONDS
# No tty on stdin: `adev ssh` would add -t, and a pty turns output newlines into \r\n.
exec </dev/null

adev() { "$REPO/lima/adev" "$@"; }
pass() { echo "PASS ($((SECONDS - START))s): $*"; }
fail() { echo "FAIL ($((SECONDS - START))s): $*" >&2; exit 1; }
step() { echo; echo "=== ($((SECONDS - START))s) $*"; }
vm_exists() { limactl list -q 2>/dev/null | grep -qx "$VM"; }
ls_row() { adev ls | awk -v vm="$VM" '$1 == vm { print $2, $3 }'; }
guest() { adev ssh "$VM" bash -c "$1"; }

step "preconditions"
command -v limactl >/dev/null || fail "limactl not on PATH"
! vm_exists || fail "VM $VM already exists; delete it first (adev rm $VM)"
pass "preconditions"

TMP=$(mktemp -d)
cleanup() {
  local rc=$?
  if vm_exists; then
    # On failure, show Lima's host agent and serial logs (boot/ssh problems) before they are deleted.
    if [[ $rc != 0 ]]; then
      local dir; dir=$(limactl list --format '{{.Dir}}' "$VM") || dir=
      [[ -z $dir ]] || tail -n 40 "$dir"/ha.stderr.log "$dir"/serial*.log || :
    fi
    adev rm "$VM" || :
  fi
  rm -rf "$TMP"
}
trap cleanup EXIT

# Feature defaults run in the feature's directory, config commands in the config's directory:
# the relative `cat` paths below only resolve there.
mkdir -p "$TMP/features" "$TMP/xdg/adev"
echo "from default" > "$TMP/features/default.txt"
echo "from config" > "$TMP/xdg/adev/override.txt"
cat > "$TMP/features/smoke.sh" <<'EOF'
#!/bin/bash
# description: adev smoke test feature
# input SMOKE_DEFAULT = cat default.txt
# input SMOKE_OVERRIDE = echo not overridden
mkdir -p ~/.config/smoke
printf '%s\n' "$SMOKE_DEFAULT" > ~/.config/smoke/default
printf '%s\n' "$SMOKE_OVERRIDE" > ~/.config/smoke/override
EOF
printf '[inputs]\nSMOKE_OVERRIDE = cat override.txt\n' > "$TMP/xdg/adev/config"
export ADEV_FEATURES_PATH=$TMP/features XDG_CONFIG_HOME=$TMP/xdg

[[ $(adev features | awk '$1 == "smoke"') == *"adev smoke test feature  ($(cd "$TMP/features" && pwd -P)/smoke.sh)" ]] \
  || fail "adev features does not list the smoke feature from ADEV_FEATURES_PATH"
pass "adev features lists smoke from ADEV_FEATURES_PATH"

step "adev new $VM smoke"
adev new "$VM" smoke || fail "adev new failed"
[[ $(ls_row) == "Running base,smoke" ]] || fail "adev ls: '$(ls_row)', want 'Running base,smoke'"
pass "adev ls: Running base,smoke"
[[ $(guest 'cat ~/.config/smoke/default') == "from default" ]] || fail "default input value"
pass "default input arrived (command ran in the feature dir)"
[[ $(guest 'cat ~/.config/smoke/override') == "from config" ]] || fail "config override value"
pass "config override arrived (command ran in the config dir)"
guest 'type -P git jq tmux rg asdf node >/dev/null' || fail "base tools missing"
guest 'cmp -s ~/AGENTS.md ~/.config/adev/agents.d/00-base.md' || fail "guest AGENTS.md is not base's fragment"
pass "base tools installed, ~/AGENTS.md = base fragment"
[[ -z $(guest 'findmnt -n -t virtiofs,9p,fuse.sshfs || :') ]] || fail "guest has host mounts"
pass "no host mounts in guest"
# shellcheck disable=SC2016  # $HOME must reach the guest unexpanded
[[ $(adev ssh "$VM" printf '%s|' 'a b' "it's \"q\"" '$HOME' '*') == "a b|it's \"q\"|\$HOME|*|" ]] \
  || fail "adev ssh did not keep argument boundaries"
pass "adev ssh keeps argument boundaries"
adev ssh "$VM" grep -qx 'makestep 1.0 -1' /etc/chrony.conf || fail "base did not set chrony makestep 1.0 -1"
pass "chrony always steps (makestep 1.0 -1)"

step "skip and --force"
out=$(adev add "$VM" smoke 2>&1) || fail "add smoke (already applied) failed"
grep -qx -- '--> skip smoke (applied)' <<<"$out" || { echo "$out"; fail "add smoke did not skip"; }
grep -qx -- '--> skip base (applied)' <<<"$out" || { echo "$out"; fail "add smoke did not skip base"; }
pass "add skips applied smoke and base"
guest 'rm ~/.config/smoke/override'
out=$(adev add --force "$VM" smoke 2>&1) || { echo "$out"; fail "add --force smoke failed"; }
grep -qx -- '--> smoke' <<<"$out" || fail "add --force did not run smoke"
! grep -q -- '--> base' <<<"$out" || fail "add --force re-ran implicit base"
[[ $(guest 'cat ~/.config/smoke/override') == "from config" ]] || fail "--force did not recreate override"
[[ $(ls_row) == "Running base,smoke" ]] || fail "adev ls after --force: '$(ls_row)'"
pass "add --force re-ran smoke only, markers unchanged"

step "adev rm"
adev rm "$VM"
! vm_exists || fail "$VM still listed by limactl after adev rm"
pass "adev rm $VM"

echo
echo "ALL PASSED in $((SECONDS - START))s"
