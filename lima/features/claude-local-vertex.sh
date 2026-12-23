#!/bin/bash
# description: Claude Code on Vertex AI with the host's gcloud Application Default Credentials
# input GCLOUD_ADC = cat ~/.config/gcloud/application_default_credentials.json
# input CLOUD_ML_REGION = ../bin/claude-env CLOUD_ML_REGION
# input ANTHROPIC_VERTEX_PROJECT_ID = ../bin/claude-env ANTHROPIC_VERTEX_PROJECT_ID

# Application Default Credentials are all Claude Code needs from gcloud; no gcloud CLI.
printf '%s\n' "$GCLOUD_ADC" | install -D -m 600 /dev/stdin ~/.config/gcloud/application_default_credentials.json

{
  echo 'export CLAUDE_CODE_USE_VERTEX=1'
  printf 'export CLOUD_ML_REGION=%q\n' "$CLOUD_ML_REGION"
  printf 'export ANTHROPIC_VERTEX_PROJECT_ID=%q\n' "$ANTHROPIC_VERTEX_PROJECT_ID"
} | install -m 600 /dev/stdin ~/.bashrc.d/claude-vertex.sh

curl -fsSL https://claude.ai/install.sh | bash

mkdir -p ~/.claude
ln -sfnT ~/AGENTS.md ~/.claude/CLAUDE.md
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
