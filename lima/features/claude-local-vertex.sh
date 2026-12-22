#!/bin/bash
# description: Claude Code on Vertex AI with the host's gcloud credentials and project settings
# input GCLOUD_ADC = cat ~/.config/gcloud/application_default_credentials.json
# input GCLOUD_CONFIG = cat ~/.config/gcloud/configurations/config_default
# input CLOUD_ML_REGION = printenv CLOUD_ML_REGION
# input ANTHROPIC_VERTEX_PROJECT_ID = printenv ANTHROPIC_VERTEX_PROJECT_ID

# https://docs.cloud.google.com/sdk/docs/install-sdk
sudo install -m 644 /dev/stdin /etc/yum.repos.d/google-cloud-sdk.repo <<EOF
[google-cloud-cli]
name=Google Cloud CLI
baseurl=https://packages.cloud.google.com/yum/repos/cloud-sdk-el10-$(uname -m)
enabled=1
gpgcheck=1
repo_gpgcheck=0
gpgkey=https://packages.cloud.google.com/yum/doc/rpm-package-key-v10.gpg
EOF
sudo dnf install -y google-cloud-cli

printf '%s\n' "$GCLOUD_CONFIG" | install -D -m 600 /dev/stdin ~/.config/gcloud/configurations/config_default
printf '%s\n' "$GCLOUD_ADC" | install -D -m 600 /dev/stdin ~/.config/gcloud/application_default_credentials.json
# Intentionally adds disable_prompts to the copied config_default (re-applied on each run).
gcloud config set core/disable_prompts true

{
  echo 'export CLAUDE_CODE_USE_VERTEX=1'
  printf 'export CLOUD_ML_REGION=%q\n' "$CLOUD_ML_REGION"
  printf 'export ANTHROPIC_VERTEX_PROJECT_ID=%q\n' "$ANTHROPIC_VERTEX_PROJECT_ID"
} | install -m 600 /dev/stdin ~/.bashrc.d/claude-vertex.sh

curl -fsSL https://claude.ai/install.sh | bash

mkdir -p ~/.claude
ln -sfn ~/AGENTS.md ~/.claude/CLAUDE.md
install -m 600 /dev/stdin ~/.claude/settings.json <<'EOF'
{
  "permissions": {
    "allow": [
      "Bash",
      "WebSearch",
      "WebFetch",
      "Read",
      "Write",
      "Edit",
      "Glob",
      "Grep",
      "Task",
      "NotebookEdit",
      "Skill"
    ]
  }
}
EOF
