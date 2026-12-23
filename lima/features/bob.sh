#!/bin/bash
# description: IBM Bob Shell (bob) with API key, license accepted, $HOME trusted, no turn limit
# input BOBSHELL_API_KEY = printenv BOBSHELL_API_KEY

# npm (from base's asdf nodejs) installs bob; the reshim creates its asdf shim.
curl -fsSL https://bob.ibm.com/download/bobshell.sh | bash -s -- --pm npm
asdf reshim nodejs

printf 'export BOBSHELL_API_KEY=%q\n' "$BOBSHELL_API_KEY" | install -m 600 /dev/stdin ~/.bashrc.d/bob.sh

# Set keys in one of bob's JSON files, keeping the keys bob or the user set.
set_json() {  # FILE JQ_FILTER [JQ_ARGS...]
  local file=$1 filter=$2
  shift 2
  mkdir -p "$(dirname "$file")"
  [[ -s $file ]] || echo '{}' > "$file"
  jq "$@" "$filter" "$file" > "$file.tmp"
  mv "$file.tmp" "$file"
}
# bob >= 2 ignores /etc/bobshell/settings.json; these are the example's settings in the
# current format. licenseConsent is what `bob --accept-license` stores.
set_json ~/.bob/settings/settings.json '.licenseConsent = true | .session.maxTurns = 0 | .session.respectGitIgnore = false'
# Trust $HOME so interactive bob does not ask.
# shellcheck disable=SC2016  # $home is a jq variable
set_json ~/.bob/trustedFolders.json '.version = 1 | .folders[$home] = "TRUST_FOLDER"' --arg home "$HOME"
# bob reads every file in ~/.bob/rules/ as global rules; AGENTS.md only from the workspace root.
mkdir -p ~/.bob/rules
ln -sfnT ~/AGENTS.md ~/.bob/rules/AGENTS.md
