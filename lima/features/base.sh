#!/bin/bash
# description: Base tools for all features: git jq tmux ripgrep, asdf + nodejs, podman and tmux config, chrony always steps, ~/AGENTS.md
# input AGENTS_MD = cat ../AGENTS.md

# Node.js major: conservative, still-supported LTS line; the latest release of it is installed.
NODEJS_MAJOR=24  # Maintenance LTS until 2028-04-30

sudo dnf install -y git jq tmux ripgrep

# chrony steps the clock whenever it is off by > 1 s, not only in its first 3 updates (Fedora's
# default). Lima already syncs the guest clock from the host; this covers other ways to run the VM.
if ! grep -qx 'makestep 1.0 -1' /etc/chrony.conf; then
  sudo sed -i 's/^makestep .*/makestep 1.0 -1/' /etc/chrony.conf
  grep -qx 'makestep 1.0 -1' /etc/chrony.conf || { echo "base: no makestep line in /etc/chrony.conf" >&2; exit 1; }
  sudo systemctl try-restart chronyd
fi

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
# releases/latest redirects to the latest tag; avoids the GitHub API rate limit
asdf_url=$(curl -fsSLI -o /dev/null -w '%{url_effective}' https://github.com/asdf-vm/asdf/releases/latest)
asdf_version=${asdf_url##*/}
curl -fsSL "https://github.com/asdf-vm/asdf/releases/download/$asdf_version/asdf-$asdf_version-linux-$arch.tar.gz" \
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
nodejs_version=$(asdf latest nodejs "$NODEJS_MAJOR")
asdf install nodejs "$nodejs_version"
asdf set --home nodejs "$nodejs_version"

cat > ~/.tmux.conf <<'EOF'
setw -g mouse on
bind-key m set -g mouse \; display-message "Mouse: #{?mouse,on,off}"
EOF

# ~/AGENTS.md is the concatenation of the fragments in agents.d (base, gh); every feature that
# writes a fragment regenerates it, so re-running them in any order keeps the others' fragments.
mkdir -p ~/.config/adev/agents.d
printf '%s\n' "$AGENTS_MD" > ~/.config/adev/agents.d/00-base.md
cat ~/.config/adev/agents.d/*.md | install -m 644 /dev/stdin ~/AGENTS.md
