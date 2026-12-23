#!/bin/bash
# description: OpenAI Codex CLI with ~/.codex/auth.json and config.toml copied from the host (shares the login)
# input CODEX_AUTH_JSON = cat ~/.codex/auth.json
# input CODEX_CONFIG_TOML = cat ~/.codex/config.toml

# npm comes from base's asdf nodejs; the reshim creates the codex shim.
npm install -g @openai/codex
asdf reshim nodejs

printf '%s\n' "$CODEX_AUTH_JSON" | install -D -m 600 /dev/stdin ~/.codex/auth.json
printf '%s\n' "$CODEX_CONFIG_TOML" | install -D -m 600 /dev/stdin ~/.codex/config.toml
# Codex reads global instructions from $CODEX_HOME/AGENTS.md (default ~/.codex).
ln -sfnT ~/AGENTS.md ~/.codex/AGENTS.md

cat >&2 <<EOF
WARNING: codex-from-local copied the host's ~/.codex/auth.json, which holds a refresh token.
  Host and VM now share one login; when either side rotates the token, the other may be
  logged out (run 'codex login' there, or re-run: adev add --force $ADEV_VM codex-from-local).
EOF
