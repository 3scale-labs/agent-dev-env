#!/bin/bash
# description: Atlassian CLI (acli) logged in to Jira with an API token
# input JIRA_SITE =
# input JIRA_EMAIL =
# input JIRA_TOKEN =

# dnf5 has no yum-config-manager; fetch the repo file directly (it enables gpgcheck).
sudo curl -fsSLo /etc/yum.repos.d/acli.repo https://acli.atlassian.com/linux/rpm/acli.repo
sudo dnf install -y acli

# The token goes on stdin; site and email are not secret.
printf '%s\n' "$JIRA_TOKEN" | acli jira auth login --site "$JIRA_SITE" --email "$JIRA_EMAIL" --token
