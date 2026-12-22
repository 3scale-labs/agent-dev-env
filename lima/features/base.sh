#!/bin/bash
# description: Base tools for all features: git jq tmux ripgrep, asdf + nodejs, podman and tmux config, ~/AGENTS.md
# input AGENTS_MD = cat ../../virt-lightning/AGENTS.md

ASDF_VERSION=v0.19.0
NODEJS_VERSION=24.15.0

sudo dnf install -y git jq tmux ripgrep

mkdir -p ~/.config/containers/registries.conf.d
cat > ~/.config/containers/registries.conf.d/00-shortnames.conf <<'EOF'
short-name-mode = "permissive"
unqualified-search-registries = ["docker.io"]
EOF

case "$(uname -m)" in
  x86_64) arch=amd64 ;;
  aarch64) arch=arm64 ;;
  *) echo "base: unsupported architecture $(uname -m)" >&2; exit 1 ;;
esac
curl -fsSL "https://github.com/asdf-vm/asdf/releases/download/$ASDF_VERSION/asdf-$ASDF_VERSION-linux-$arch.tar.gz" \
  | sudo tar -xz -C /usr/local/bin asdf

mkdir -p ~/.bashrc.d
cat > ~/.bashrc.d/asdf.sh <<'EOF'
export ASDF_DATA_DIR="$HOME/.asdf"
export PATH="$ASDF_DATA_DIR/shims:$PATH"
if [[ $- == *i* ]]; then . <(asdf completion bash); fi
EOF
# shellcheck source=/dev/null
. ~/.bashrc.d/asdf.sh

asdf plugin add nodejs
asdf install nodejs "$NODEJS_VERSION"
asdf set --home nodejs "$NODEJS_VERSION"

cat > ~/.tmux.conf <<'EOF'
setw -g mouse on
bind-key m set -g mouse \; display-message "Mouse: #{?mouse,on,off}"
EOF

printf '%s\n' "$AGENTS_MD" | install -m 644 /dev/stdin ~/AGENTS.md
