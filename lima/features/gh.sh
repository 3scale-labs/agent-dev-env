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

# What `gh auth setup-git` writes, but idempotent, offline, and with `!gh` (the wrapper on
# PATH) instead of the absolute path of the real gh. The empty helper resets inherited ones.
for host in https://github.com https://gist.github.com; do
  git config --global --replace-all "credential.$host.helper" ''
  git config --global --add "credential.$host.helper" '!gh auth git-credential'
done
