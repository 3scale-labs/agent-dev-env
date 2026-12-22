# Getting started with adev

## 1. Install Lima and adev

Install Lima (>= 2.0): https://lima-vm.io/docs/installation/ (macOS: `brew install lima`; Linux: Homebrew or the
release tarball, **plus QEMU**, e.g. `sudo dnf install qemu-kvm` / `sudo apt install qemu-system qemu-utils`).
Also needed: Python >= 3.9 and `ssh`.

```
git clone -b lima-prototype https://github.com/3scale-labs/agent-dev-env.git   # -b only until PR #13 is merged
cd agent-dev-env
mkdir -p ~/.local/bin
ln -s "$PWD/lima/adev" ~/.local/bin/adev    # ~/.local/bin must be on PATH (or use any dir that is)
adev --help
```

## 2. Configure the Bob API key

`~/.config/adev/config` overrides feature inputs; each value is a command whose output is the value.

```
mkdir -p ~/.config/adev
cat > ~/.config/adev/config <<'EOF'
[inputs]
BOBSHELL_API_KEY = op read "op://Private/Bob/credential"
EOF
```

Needs the 1Password CLI installed and signed in ([setup](https://developer.1password.com/docs/cli/get-started/));
adjust the `op://` reference to your item and check it with `op read "op://Private/Bob/credential"`. Other
password managers: [Configuring inputs](README.md#configuring-inputs). Without this entry, adev uses
`$BOBSHELL_API_KEY` from your environment.

## 3. Create a VM with Bob

```
adev new myvm bob
```

Takes a few minutes: boots a Fedora VM, runs `base` (git, asdf, nodejs...), then `bob`.

## 4. Use Bob

```
adev ssh myvm     # shell in the VM
bob               # inside the VM
```

Or directly: `adev ssh myvm bob`, or with a prompt: `adev ssh myvm bob -p "say hi"`.

## 5. More features

Built-in features: [`features/`](features/); what each sets up and which inputs it needs:
[README](README.md#built-in-features). `adev features` lists all available ones. Add one to an existing VM with
`adev add myvm FEATURE` (its inputs come from the defaults in the README table unless you override them in
`~/.config/adev/config`).

## 6. Your own feature

Features in `lima/user-features/` are found automatically. Keep them outside the repo (so `git clean` cannot
delete them) and link the directory in, from the repo root:

```
mkdir -p ~/adev-features && ln -s ~/adev-features lima/user-features
```

(Alternative: set `ADEV_FEATURES_PATH=~/adev-features`.) Example `~/adev-features/mysetup.sh`:

```bash
#!/bin/bash
# description: My git identity and htop
# input GIT_USER_NAME = git config user.name
# input GIT_USER_EMAIL = git config user.email
git config --global user.name "$GIT_USER_NAME"
git config --global user.email "$GIT_USER_EMAIL"
sudo dnf install -y htop
```

Defaults are commands run on the host (here: your host's git identity; adev aborts if it is unset). To override,
add lines under the existing `[inputs]` section of `~/.config/adev/config` (a second `[inputs]` header is an
error), e.g.:

```ini
GIT_USER_EMAIL = echo jane@example.com
```

```
adev features            # lists mysetup
adev add myvm mysetup
```

Header format, variables and rules: [Writing a custom feature](README.md#writing-a-custom-feature).

When done: `adev rm myvm` (deletes the VM and its disk).
