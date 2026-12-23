#!/bin/bash
# description: OpenAI Codex CLI with ~/.codex/auth.json and config.toml copied from the host (shares the login)
# input CODEX_AUTH_JSON = if python3 -c 'import json,sys; sys.exit(not isinstance(json.load(open(sys.argv[1])), dict))' ~/.codex/auth.json 2>/dev/null; then cat ~/.codex/auth.json; else echo "codex-from-local: ~/.codex/auth.json is missing or not a JSON object (is your codex login in the OS keyring?); use cli_auth_credentials_store = \"file\" and codex login, or override CODEX_AUTH_JSON" >&2; exit 1; fi
# input CODEX_CONFIG_TOML = v=$(sed -nE 's/^[[:space:]]*cli_auth_credentials_store[[:space:]]*=[[:space:]]*.(keyring|ephemeral).*/\1/p' ~/.codex/config.toml 2>/dev/null); if [ -n "$v" ]; then echo "codex-from-local: ~/.codex/config.toml sets cli_auth_credentials_store = $v; the VM has no keyring: use \"file\" or \"auto\", or override CODEX_CONFIG_TOML" >&2; exit 1; fi; cat ~/.codex/config.toml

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
