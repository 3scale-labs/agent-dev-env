#!/bin/bash
# description: GitHub CLI and git over https as a GitHub App (virt-lightning/gh-wrapper as ~/bin/gh), git-app-push
# input GH_WRAPPER = cat ../../virt-lightning/gh-wrapper
# input GIT_APP_PUSH = cat ../bin/git-app-push
# input GITHUB_APP_PEM = cat ~/.config/github-bot.pem
# input GITHUB_APP_ID = printenv GITHUB_APP_ID
# input GITHUB_INSTALLATION_ID = printenv GITHUB_INSTALLATION_ID

# The wrapper needs jq, openssl and which; it runs the real gh found after itself on PATH.
# git-app-push (~/bin, so `git app-push` works) needs python3.
sudo dnf install -y gh jq openssl which python3

# Fedora's ~/.bashrc puts ~/bin before /usr/bin, so the wrapper shadows the real gh.
printf '%s\n' "$GH_WRAPPER" | install -D -m 755 /dev/stdin ~/bin/gh
printf '%s\n' "$GIT_APP_PUSH" | install -D -m 755 /dev/stdin ~/bin/git-app-push
printf '%s\n' "$GITHUB_APP_PEM" | install -D -m 600 /dev/stdin ~/.config/github-bot.pem
printf 'export %s=%q\n' \
  GITHUB_APP_ID "$GITHUB_APP_ID" \
  GITHUB_INSTALLATION_ID "$GITHUB_INSTALLATION_ID" \
  GITHUB_APP_KEY "$HOME/.config/github-bot.pem" \
  | install -m 600 /dev/stdin ~/.bashrc.d/gh.sh
# A token cached for previous inputs (another App or installation) must not be reused.
rm -f ~/.cache/gh-app-token.json

# What `gh auth setup-git` writes, but idempotent, offline, and with `!gh` (the wrapper on
# PATH) instead of the absolute path of the real gh. The empty helper resets inherited ones.
for host in https://github.com https://gist.github.com; do
  git config --global --replace-all "credential.$host.helper" ''
  git config --global --add "credential.$host.helper" '!gh auth git-credential'
done

# Push instructions for agents; ~/AGENTS.md is regenerated as in base.
mkdir -p ~/.config/adev/agents.d
cat > ~/.config/adev/agents.d/50-gh.md <<'EOF'

## GitHub

- `gh` is pre-authenticated as a GitHub App; git over https uses the same credentials.
- Push with `git app-push REMOTE BRANCH`, not plain `git push`: it re-creates your commits as the App,
  so they show as Verified. Read `git app-push -h` before committing (unsigned commits, linear
  history) and run `git app-push -n REMOTE BRANCH` (dry run) first.
- Your git identity is preconfigured as the App's bot (`git config --global user.name`/`user.email`);
  do not change it: only unsigned commits whose author email equals `app-push.agentEmail` (default
  `user.email`) are re-created.
- Pushed commits get new SHAs and the local branch is moved to them; do not reuse the old SHAs.
EOF
cat ~/.config/adev/agents.d/*.md | install -m 644 /dev/stdin ~/AGENTS.md

# Commit as the App's bot user: the author git-app-push's re-created commits get anyway, and the
# default app-push.agentEmail (user.email). GraphQL viewer is the bot for an installation token.
ident=$(GITHUB_APP_ID=$GITHUB_APP_ID GITHUB_INSTALLATION_ID=$GITHUB_INSTALLATION_ID \
  GITHUB_APP_KEY=$HOME/.config/github-bot.pem ~/bin/gh api graphql -f query='{viewer{login databaseId}}' \
  --jq '.data.viewer | "\(.login) \(.databaseId)"')
read -r bot_login bot_id <<<"$ident"
if [[ $bot_login != *'[bot]' || ! $bot_id =~ ^[0-9]+$ ]]; then
  echo "gh: unexpected App bot identity '$bot_login' '$bot_id'" >&2
  exit 1
fi
git config --global user.name "$bot_login"
git config --global user.email "$bot_id+$bot_login@users.noreply.github.com"
