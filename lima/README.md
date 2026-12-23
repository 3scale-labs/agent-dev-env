# adev: disposable Lima VMs for coding agents

New here? Start with [GETTING_STARTED.md](GETTING_STARTED.md).

`adev` creates named, local Fedora VMs with [Lima](https://lima-vm.io) and provisions them with
*features*: small bash scripts pushed over SSH. Credentials come from commands you choose
(`op`, `bw`, `cat`, `printenv`...), run on the host only when a feature needs them.

```
adev new myvm bob jira          # create + start "myvm", run base, bob, jira
adev add myvm codex-from-local  # run more features later
adev ssh myvm                   # shell
adev ssh myvm claude -p "say ok"
adev ls                         # VMs and their applied features
adev rm myvm
adev features                   # discoverable features
```

## Install

Requirements: Lima >= 2.3 (`limactl` on PATH), Python >= 3.9 (stdlib only), `ssh`. macOS or Linux.

From the repo root, link it into a directory on PATH:

```
ln -s "$PWD/lima/adev" "$(brew --prefix)/bin/adev"   # macOS (Homebrew)
ln -s "$PWD/lima/adev" ~/.local/bin/adev             # Linux
```

adev finds `lima/features/` and `lima/user-features/` (if present) next to the real (symlink-resolved) script.

## Usage

| Command | What it does |
|---|---|
| `adev new NAME [FEATURE...] [--cpus N] [--memory GiB] [--disk GiB]` | Create and start VM NAME from `lima/adev.yaml`, then run `base` and the FEATUREs. Without size flags Lima's defaults apply. Inputs are resolved before the VM boots, so config errors fail fast. Fails if NAME exists. |
| `adev add NAME FEATURE... [--force]` | Run features on an existing VM (started first if stopped). Features already applied are skipped; `--force` re-runs the named ones (never the implicit `base`). |
| `adev ssh NAME [CMD...]` | Shell, or run CMD. Starts the VM if stopped. |
| `adev ls` | `NAME STATUS FEATURES` (features only for running VMs). |
| `adev rm NAME` | Delete the VM and its disk. |
| `adev features` | `name  description  (path)` for every discoverable feature. |

- `base` always runs first. A feature that fails stops the run; adev prints the `adev add ...` command to
  resume. A feature is marked applied (`/var/lib/adev/done/<feature>` in the guest) only when its last run
  succeeded.
- `adev ssh NAME CMD...` keeps each argument as given, like `limactl shell` or `docker exec` (unlike plain ssh,
  which re-splits them): `adev ssh vm claude -p "say ok"`. For pipes, `~`, `$VAR` or globs use a shell:
  `adev ssh vm bash -c 'ls ~ | wc -l'`.
  Remote commands run through the guest's `~/.bashrc`, so PATH and `~/.bashrc.d/*` env are set.
- Guest clock: Lima sets it to the host's every 10 s when they differ by more than 100 ms, e.g. after
  host suspend/resume, so the guest needs no NTP tuning. The guest is only as right as the host: if GitHub
  App calls fail with 401 (JWT `iat`/`exp`), fix the host clock (e.g. `makestep 1.0 -1` in its chrony.conf;
  macOS: `sudo sntp -sS time.apple.com`).
- Port forwarding from guest to host is disabled (see Security). To reach a dev server in the VM:
  `ssh -F "$(limactl list --format '{{.SSHConfigFile}}' NAME)" -L 8080:localhost:8080 lima-NAME`.
- Guest user = your host user name (or `lima` if that is not a valid Linux user name, e.g. `first.last`),
  `HOME` = `/home/<user>.guest`.

## Built-in features

Every input can be overridden in the config (next section). Default commands run on the host.

| Feature | Sets up | Inputs (default command) |
|---|---|---|
| `base` | git jq tmux ripgrep, asdf (latest) + nodejs 24 (latest 24.x), podman short-name config, `~/.tmux.conf`, chrony `makestep 1.0 -1`, [`~/AGENTS.md`](#agent-instructions-agentsmd) | `AGENTS_MD` (`cat ../AGENTS.md`, i.e. [`lima/AGENTS.md`](AGENTS.md)) |
| `bob` | IBM Bob Shell, API key, license consent, `$HOME` trusted, no turn limit, `~/.bob/rules/AGENTS.md -> ~/AGENTS.md` | `BOBSHELL_API_KEY` (`printenv BOBSHELL_API_KEY`) |
| `claude-local-vertex` | your gcloud ADC file, Vertex env, Claude Code, `~/.claude/settings.json` allow-list, `~/.claude/CLAUDE.md -> ~/AGENTS.md` | `GCLOUD_ADC` (`cat ~/.config/gcloud/application_default_credentials.json`), `CLOUD_ML_REGION`, `ANTHROPIC_VERTEX_PROJECT_ID` ([`../bin/claude-env NAME`](bin/claude-env): the `env` block of `~/.claude/settings.json`, else `$NAME`; Claude Code's own precedence) |
| `codex-from-local` | Codex CLI with your Codex login (`auth.json`) and `config.toml` (forced to file credential storage), `~/.codex/AGENTS.md -> ~/AGENTS.md` | `CODEX_AUTH_JSON` ([`../bin/codex-auth`](bin/codex-auth): `$CODEX_HOME/auth.json`, default `~/.codex`; else the macOS Keychain), `CODEX_CONFIG_TOML` (`cat "${CODEX_HOME:-$HOME/.codex}/config.toml"`) |
| `gh` | gh, [`lima/bin/gh-wrapper`](bin/gh-wrapper) as `~/bin/gh` (GitHub App auth), PEM, git credential helper, git identity = the App's bot, [`git app-push`](#git-app-push-app-signed-commits) and how to use it in `~/AGENTS.md` | `GH_WRAPPER` (`cat ../bin/gh-wrapper`), `GIT_APP_PUSH` (`cat ../bin/git-app-push`), `GITHUB_APP_PEM` (`cat "$GITHUB_APP_KEY"`), `GITHUB_APP_ID`, `GITHUB_INSTALLATION_ID` (`printenv`): one consistent set from the host env |
| `jira` | Atlassian CLI `acli`, logged in to Jira | `JIRA_SITE`, `JIRA_EMAIL`, `JIRA_TOKEN` (required, no default) |

Notes:
- **bob** (Bob Shell 2.x): settings go to `~/.bob/settings/settings.json` (`session.maxTurns = 0`,
  `session.respectGitIgnore = false`, `licenseConsent = true`, which is what `bob --accept-license` stores);
  `/etc/bobshell` is no longer read by bob 2.x. Trust is in `~/.bob/trustedFolders.json`. bob updates itself.
- **claude-local-vertex**: no gcloud CLI; Claude Code only reads the ADC file, the project comes from
  `ANTHROPIC_VERTEX_PROJECT_ID`. ADC from `gcloud auth application-default login` on the host.
- **codex-from-local**: `codex exec` needs `--skip-git-repo-check` outside a git repo (e.g. in `$HOME`).
  No `~/.codex/config.toml` on the host? Set `CODEX_CONFIG_TOML = echo '# empty'`.
  Host codex with `cli_auth_credentials_store = "keyring"`/`"auto"` has no `auth.json`: on macOS `codex-auth` reads
  codex's Keychain item instead (macOS may ask to allow access); elsewhere set `CODEX_AUTH_JSON` yourself.
  To log in separately instead, set `CODEX_AUTH_JSON = echo none` and run `codex login --device-auth` in the VM.
  `[projects."/host/path"]` entries copied from the host are harmless in the guest; host paths elsewhere (MCP
  `command`, `notify`) need an override. See the refresh-token warning under Security.
- **gh**: git uses the helper `!gh auth git-credential`, which resolves to the wrapper only in shells that source
  `~/.bashrc` (`~/bin` first on PATH, `GITHUB_*` exported). `adev ssh` shells and commands do.
  The global git identity is the App's bot user, looked up when the feature runs (GraphQL `viewer` with the
  installation token): `user.name` = `<app-slug>[bot]`, `user.email` =
  `<bot-user-id>+<app-slug>[bot]@users.noreply.github.com` (the bot *user* id, not the App id). That is the
  author GitHub gives commits re-created by `git app-push`, and, as `user.email`, the default
  `app-push.agentEmail`, so the agent's own commits are the ones re-created.
- **jira**: acli prints a deprecation notice pointing to the "Teamwork Graph CLI"; it still works. Use an
  Atlassian API token (https://id.atlassian.com/manage-profile/security/api-tokens), not acli's stored login.

## Agent instructions: ~/AGENTS.md

`~/AGENTS.md` (in the VM) holds the instructions every agent reads; each agent feature links its user-level
instructions file to it:

| Agent | File | Source |
|---|---|---|
| Claude Code | `~/.claude/CLAUDE.md` | user memory |
| Codex | `~/.codex/AGENTS.md` | `$CODEX_HOME/AGENTS.md`, global instructions |
| Bob Shell | `~/.bob/rules/AGENTS.md` | every file in `~/.bob/rules/` is a global rule; `AGENTS.md` is read only from the workspace root |

`~/AGENTS.md` is generated: it is the concatenation of `~/.config/adev/agents.d/*.md`, rewritten by every
feature that adds a fragment: `base` writes `00-base.md` (`AGENTS_MD`), `gh` writes `50-gh.md` (use
`git app-push`, see below). So `adev add --force VM base` after `gh` keeps the gh part. Edits to
`~/AGENTS.md` itself are lost on the next such run; a custom feature can add its own fragment the same way.

## git app-push: App-signed commits

`lima/bin/git-app-push` (installed by the `gh` feature as `~/bin/git-app-push`) pushes the current branch (HEAD)
to a GitHub branch so that the agent's commits show as **Verified**, signed by the GitHub App. `git app-push -h`
(or `git-app-push --help`) is written for agents: how to prepare commits, what happens. `git app-push --help`
would look for a man page instead.

```
git app-push -n origin my-feature   # plan: which commits go via git push, which via the API
git app-push origin my-feature      # push HEAD to my-feature on origin (created if missing)
```

- REMOTE and BRANCH are required: no guessing from upstream/pushRemote config, so the target is always
  explicit. The remote's push and fetch URLs must point at the same github.com repo.
- Agent commits = unsigned (`%G?` is `N`) with author email == `git config app-push.agentEmail` (default
  `user.email`, which the gh feature sets to the App bot's; **on a human's machine that means all of
  your unsigned commits would be re-authored as the bot**, check `-n` or set `app-push.agentEmail`). They
  are re-created with the REST git data API (blobs, trees, commits) as the App; GitHub signs App commits
  only when no author/committer is given, so they are authored by `<app>[bot]`, committed by `GitHub`, with
  the original message unchanged. GraphQL `createCommitOnBranch` is not used: it has no file modes
  (executable bit, symlinks, submodules).
- Commits before the first agent commit go via plain `git push`. A signed or non-agent commit after an agent
  commit is refused (re-creating it would drop its signature/authorship); so are merge commits.
- Each API commit's tree must equal the local commit's tree. All API commits are published with one
  fast-forward-only ref update (`force: false`), so a concurrent remote change fails cleanly; nothing is ever
  forced. A remote that is not an ancestor of HEAD is refused up front (rebase first).
- Afterwards the local branch is moved to the new remote head with `git update-ref` (guarded by the old value).
  Same tree, so index, working tree and uncommitted changes are untouched; this is the end state of a rebase
  onto the new commits without any checkout. Upstream is set if the branch had none; an existing upstream is
  left unchanged, as with plain `git push`. If this last step fails, the error prints the exact command to
  finish it; re-running `git app-push` also does. A re-run syncs only if the remote holds exactly the
  re-created commits (same trees and messages since the merge-base); any other divergence, e.g. a local
  reword or squash, is refused with "rebase first".
- Pushing to the remote's default branch is refused unless `--allow-default-branch`.
- Auth is whatever `gh api` uses (the gh-wrapper's installation token); no token is printed or put in argv.
  Locally `%G?` shows the re-created commits as `E` (GitHub's key not in your keyring); that is expected.

## Configuring inputs

Optional file `~/.config/adev/config` (`$XDG_CONFIG_HOME/adev/config`, also on macOS). Every value is a
**command**; its stdout (trailing newlines stripped) is the value. A config entry overrides the feature's default.

```ini
[inputs]
JIRA_SITE = echo mycompany.atlassian.net
JIRA_EMAIL = echo me@example.com
JIRA_TOKEN = op read "op://Private/Jira API token/credential"
BOBSHELL_API_KEY = bw get password bob-api-key
GITHUB_APP_PEM = bw get notes github-app-pem
GCLOUD_ADC = cat ./gcloud-adc.json
ANTHROPIC_VERTEX_PROJECT_ID = printenv MY_VERTEX_PROJECT
CODEX_CONFIG_TOML = op read "op://Private/Codex/config.toml"
```

- 1Password: `op read "op://VAULT/ITEM/FIELD"`. Bitwarden: `bw get password ITEM` / `bw get notes ITEM`
  (needs an unlocked session, `BW_SESSION`).
  macOS Keychain: `security find-generic-password -s NAME -w` (values with line breaks or non-ASCII characters
  come back hex-encoded). Store: `security add-generic-password -s NAME -a "$USER" -w` (`-w` last prompts).
  Literal values (non-secret only; the command is visible in the host process list and the config file):
  `echo VALUE`. Files: `cat PATH`. Environment: `printenv VAR`.
- Commands run with `sh` on the host, with your stdin/stderr, so password managers can prompt.
- Working directory: config commands run in the config file's directory (`cat ./token` = file next to the
  config); a feature's default commands run in the feature's directory.
- Only the inputs of features that actually run are resolved, each command at most once per invocation.
  A failing command, empty output, or non-UTF-8 output aborts with the input and command name (never the value).
- Required inputs (no default) and empty config entries are errors.
- No `%` interpolation; keys are case-sensitive.

## Writing a custom feature

Keep your features outside the repo and link them in as `lima/user-features` (git-ignored, not created by the
repo): `git clean -xdf` then removes only the symlink, the features stay in `~/adev-features`. From the repo root
(already have a `lima/user-features` dir? `mv lima/user-features ~/adev-features` first):

```
mkdir -p ~/adev-features && ln -s ~/adev-features lima/user-features
```

Or list your directories in `ADEV_FEATURES_PATH` instead (e.g. `export ADEV_FEATURES_PATH=$HOME/adev-features`;
adev does not expand `~`). Search order, first match wins: the directories in
`ADEV_FEATURES_PATH` (optional, `:`-separated, e.g. a team-shared features repo), then `lima/user-features/`,
then the built-ins in `lima/features/`. A feature with a built-in's name shadows it.

`lima/user-features/hello.sh`:

```bash
#!/bin/bash
# description: Sample custom feature: greeting + secret file
# input HELLO_GREETING = echo default greeting
# input HELLO_SECRET = printenv HELLO_SECRET
mkdir -p ~/.config/hello
printf '%s\n' "$HELLO_GREETING" > ~/.config/hello/greeting
printf '%s\n' "$HELLO_SECRET" | install -m 600 /dev/stdin ~/.config/hello/secret
```

Then `adev new vm hello` or `adev add vm hello`. A practical example, copying your agent skills into the VM
(a directory passed as a base64 tar input): [GETTING_STARTED step 6](GETTING_STARTED.md#6-your-own-feature).

- File name `NAME.sh`, NAME matching `[A-Za-z0-9_.-]+`. Only the leading comment block is parsed:
  `# description: TEXT` and `# input VAR = COMMAND` (`VAR` matches `[A-Z_][A-Z0-9_]*`; empty COMMAND = required).
  Parsing stops at the first non-comment line.
- The script runs **as the guest user** in `bash -l` with `set -euo pipefail` and stdin from `/dev/null`;
  use `sudo` for system changes (passwordless).
- Variables: each declared input, `ADEV_VM`, `ADEV_FEATURE`, plus the usual `HOME`, `USER`. Inputs are plain
  shell variables, not exported; pass one to a command explicitly (`TOKEN="$TOKEN" tool ...`, it goes into the
  environment, not argv). **Input names must not collide with environment variables** (`HOME`, `PATH`, ...):
  such a name would be exported to every child process.
- Never put a value in argv. Write secrets with the builtin printf:
  `printf '%s\n' "$X" | install -D -m 600 /dev/stdin ~/path`. Inputs are text (no NUL bytes).
- Make it re-runnable: write whole files (`cat >`, `install`), never append with `>>`; use `mkdir -p`,
  `ln -sfnT`, `dnf install -y`, `git config` (replaces values). Put env settings in `~/.bashrc.d/NAME.sh`.
- Exit status 0 (including `exit 0`) = success, marker written; non-zero = failed, re-run later with `adev add`.

## Security notes

- **What lands in the VM**: only the inputs of the features you run. Inputs travel only on the stdin of the ssh
  session that runs the feature; nothing goes to `/etc/environment`, the Lima yaml or cloud-init/cidata.
  Secret inputs are written as files mode 0600 owned by the guest user (bob/codex/gcloud/claude/gh/acli files
  under `$HOME`, env files in `~/.bashrc.d/`) and never appear on a command line on host or guest.
  Non-secret exceptions: `AGENTS_MD` -> `~/AGENTS.md` and its fragment (0644), `GH_WRAPPER` -> `~/bin/gh`
  and `GIT_APP_PUSH` -> `~/bin/git-app-push` (0755), `JIRA_SITE`/`JIRA_EMAIL` on acli's argv.
- **The agent has passwordless sudo**, so in-VM file permissions are hygiene, not a boundary. Treat everything
  you give a VM as available to the agent and anything it runs.
- **Codex refresh token**: `codex-from-local` copies the login (`auth.json`), which holds a refresh token shared
  by host and VM. When either side rotates it, the other may be logged out (`codex login` again, or
  `adev add --force VM codex-from-local`).
- **Input commands run on the host with your user's privileges.** Only use features and configs you trust.
- **Isolation from the host** (`lima/adev.yaml`): no host directories are mounted (`mounts: []`), no
  containerd, and Lima's automatic guest-to-host port forwarding is disabled (also avoids port clashes between
  VMs). SSH from the host still works.
- **Host loopback**:
  - macOS (vz): adev passes `--set .networkOpts.hostLoopback=false`, so the guest cannot reach services on the
    host's 127.0.0.1 (documented by Lima, untested here). The host's LAN addresses remain reachable, as for any machine on your network.
  - **Linux (qemu): the guest CAN reach host loopback services** at `host.lima.internal` (192.168.5.2); Lima 2.x
    supports `hostLoopback: false` only with vz. Alternatives, not implemented: (a) a guest nftables rule
    dropping traffic to 192.168.5.2, hygiene only since the agent has sudo; (b) on the host (needs root), run
    limactl/qemu in a dedicated systemd scope and drop its loopback connections with nft `socket cgroupv2`.
  - Intel Macs before macOS 15.5 need `vmType: qemu`, where the `--set` above makes `limactl start` fail.
    Workaround: create the VM yourself with `limactl start --name=NAME --tty=false lima/adev.yaml`, then use
    `adev add NAME FEATURE...` (or delete the `darwin` branch in `vm_create` in `adev`).

## Tests

```
python3 -m unittest discover -s lima/tests -v    # no VM needed
bash lima/tests/e2e.sh    # real VM adev-e2e, 3-10 min, real agent calls; prerequisites in its header
```
