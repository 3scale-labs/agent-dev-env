#!/bin/bash
# description: OpenAI Codex CLI with the host's Codex login and config.toml (shares the login)
# input CODEX_AUTH_JSON = ../bin/codex-auth
# input CODEX_CONFIG_TOML = cat "${CODEX_HOME:-$HOME/.codex}/config.toml"

# npm comes from base's asdf nodejs; the reshim creates the codex shim.
npm install -g @openai/codex
asdf reshim nodejs

# The VM has no OS keyring: force file storage (~/.codex/auth.json) whatever the host uses.
{
  echo 'cli_auth_credentials_store = "file"  # set by adev'
  printf '%s\n' "$CODEX_CONFIG_TOML" | sed '/^[[:space:]]*cli_auth_credentials_store[[:space:]]*=/d'
} | install -D -m 600 /dev/stdin ~/.codex/config.toml
# Codex reads global instructions from $CODEX_HOME/AGENTS.md (default ~/.codex).
ln -sfnT ~/AGENTS.md ~/.codex/AGENTS.md

if [[ $CODEX_AUTH_JSON == none ]]; then
  echo "codex-from-local: no login copied; run 'codex login --device-auth' in the VM." >&2
  exit 0
fi
printf '%s\n' "$CODEX_AUTH_JSON" | install -D -m 600 /dev/stdin ~/.codex/auth.json
cat >&2 <<EOF
WARNING: codex-from-local copied the host's Codex login (auth.json), which holds a refresh token.
  Host and VM now share one login; when either side rotates the token, the other may be
  logged out (run 'codex login' there, or re-run: adev add --force $ADEV_VM codex-from-local).
EOF
