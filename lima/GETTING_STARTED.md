# Getting started with adev

## 1. Install Lima and adev

Install Lima (>= 2.0): https://lima-vm.io/docs/installation/ (macOS: `brew install lima`; Linux: Homebrew or the
release tarball, **plus QEMU**, e.g. `sudo dnf install qemu-kvm` / `sudo apt install qemu-system qemu-utils`).
Also needed: Python >= 3.9 and `ssh`.

```
git clone https://github.com/3scale-labs/agent-dev-env.git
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

Features in `lima/user-features/` are found automatically. Keep them outside the repo and link the directory in
(`git clean` then removes only the link, not your features), from the repo root:

```
mkdir -p ~/adev-features && ln -s ~/adev-features lima/user-features
```

Example `~/adev-features/myskills.sh`: copies your agent skills (`<name>/SKILL.md` directories) into the VM.
Inputs are text, so the default command packs the host directory as base64 tar:

```bash
#!/bin/bash
# description: My agent skills (<name>/SKILL.md dirs) from the host, for Claude, Codex and Bob
# input MYSKILLS_TAR = cd ~/.claude/skills && COPYFILE_DISABLE=1 tar --no-xattrs -chzf - . | base64
# One copy in ~/.agents/skills (read by Codex and Bob), linked for Claude. Re-running replaces it.
rm -rf ~/.agents/skills ~/.claude/skills
mkdir -p ~/.agents/skills ~/.claude
printf '%s\n' "$MYSKILLS_TAR" | base64 -d | tar -xzf - -C ~/.agents/skills
ln -s ~/.agents/skills ~/.claude/skills
```

The default command runs on the host and reads `~/.claude/skills` (symlinks are followed; adev aborts if it
does not exist). Skills elsewhere? Add a line under the existing `[inputs]` section of `~/.config/adev/config` (a second `[inputs]`
header is an error), e.g.:

```ini
MYSKILLS_TAR = cd ~/my-skills && COPYFILE_DISABLE=1 tar --no-xattrs -chzf - . | base64
```

```
adev features            # lists myskills
adev add myvm myskills   # after changing your skills: adev add --force myvm myskills
```

Header format, variables and rules: [Writing a custom feature](README.md#writing-a-custom-feature).

When done: `adev rm myvm` (deletes the VM and its disk).
