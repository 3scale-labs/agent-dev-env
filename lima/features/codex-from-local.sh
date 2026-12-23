#!/bin/bash
# description: OpenAI Codex CLI with ~/.codex/auth.json copied from the host (shares the login)
# input CODEX_AUTH_JSON = if python3 -c 'import json,sys; sys.exit(not isinstance(json.load(open(sys.argv[1])), dict))' ~/.codex/auth.json 2>/dev/null; then cat ~/.codex/auth.json; else echo "codex-from-local: ~/.codex/auth.json is missing or not a JSON object (is your codex login in the OS keyring?); use cli_auth_credentials_store = \"file\" and codex login, or override CODEX_AUTH_JSON" >&2; exit 1; fi

# npm comes from base's asdf nodejs; the reshim creates the codex shim.
npm install -g @openai/codex
asdf reshim nodejs

printf '%s\n' "$CODEX_AUTH_JSON" | install -D -m 600 /dev/stdin ~/.codex/auth.json
# The host's config.toml is not copied (MCP servers, commands, tokens); codex defaults read auth.json.
# Codex reads global instructions from $CODEX_HOME/AGENTS.md (default ~/.codex).
ln -sfnT ~/AGENTS.md ~/.codex/AGENTS.md

cat >&2 <<EOF
WARNING: codex-from-local copied the host's ~/.codex/auth.json, which holds a refresh token.
  Host and VM now share one login; when either side rotates the token, the other may be
  logged out (run 'codex login' there, or re-run: adev add --force $ADEV_VM codex-from-local).
EOF
