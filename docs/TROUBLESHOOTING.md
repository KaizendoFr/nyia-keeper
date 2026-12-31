# Troubleshooting

Common first-run issues and fixes. If something here doesn't help, run
`nyia-<assistant> --check-requirements` for a diagnostic.

## "Docker is not running" / cannot connect to the daemon

Start Docker (Docker Desktop, or `sudo systemctl start docker` on Linux) and confirm:

```bash
docker info
```

On Linux, add your user to the `docker` group (then log out/in):

```bash
sudo usermod -aG docker "$USER"
```

## "Not in a Git repository"

The assistant works on a git branch, so your project must be a repo:

```bash
git init && git add . && git commit -m "initial commit"
```

Or bypass the check for a throwaway run with `--skip-checks`.

## `nyia` / `nyia-claude` not found

The installer adds Nyia Keeper to your `PATH` via an env file — activate it (and add the
line to your shell profile):

```bash
# Linux
export PATH="$HOME/.local/bin:$PATH"

# macOS (the launchers install to ~/.local/bin)
export PATH="$HOME/.local/bin:$PATH"
```

## Assistant says it's not authenticated

Authenticate once per assistant — `nyia-<assistant> --login` (OAuth/device) or
`--set-api-key` (key-based). See [Quick Start → Authentication](QUICKSTART.md#setup-authentication).

## restrict-local won't launch on macOS / Windows

[Network egress](NETWORK_EGRESS.md) enforcement is native-Linux only for now; on Docker
Desktop / WSL2 it refuses with a clear message. Set `network_egress_policy=off` there.

## restrict-local stops with "cannot resolve allowlist host 'sidecar'"

Under `network_egress_policy=restrict-local` the firewall refuses to start when an allowlist line names a host
that this machine cannot resolve. An older installer copied an example with one active line,
`tcp sidecar 2222`, to your global allowlist. A fresh install no longer does: that line is now a comment.

An existing install keeps its file. Look for the line in the three allowlist files (all are merged):

- `~/.config/nyiakeeper/config/network-allow.conf` (global; the installer wrote this one)
- `.nyiakeeper/network-allow.conf` (project)
- `.nyiakeeper/private/network-allow.conf` (project, private)

Put a `#` in front of `tcp sidecar 2222`, or delete the line, unless you run a test sidecar that this machine
resolves under that name.

## Codex runs no command in safe mode ("bwrap: ...")

On Ubuntu 24.04 and later the host sets `kernel.apparmor_restrict_unprivileged_userns=1`, and Codex's own
sandbox (bubblewrap) cannot start in the container. Nyia prints a red line at start and at close. The command
output shows one of:

| Message | Cause | Fix |
|---|---|---|
| `bwrap: Failed to make / slave: Permission denied` | Docker's default AppArmor profile (no user namespace mounts) | install Nyia's profile once with the two lines that `nyia-codex --check-requirements` prints (a no-clobber copy to `/etc/apparmor.d/`, then a load checked against Nyia's sha256; see CONFIGURATION.md, "Codex on hosts that restrict user namespaces"), then relaunch (`codex_sandbox=auto` uses it) |
| `bwrap: No permissions to create new namespace` | Docker's default seccomp filter (a custom launch without Nyia's filter for Codex) | launch through `nyia-codex`, which gives Codex's sandbox the calls it needs |
| `the system call filter for Codex is missing or cannot be read` | the Nyia install lost `docker/codex/seccomp/nyia-codex.json` | install Nyia Keeper again |
| `Resource temporarily unavailable` or `can't start new thread` in a very large build | the limit of 4096 processes and threads per container | lower the number of parallel jobs of the build |
| `bwrap: loopback: Failed RTM_NEWADDR: Operation not permitted` | AppArmor `unconfined`: the host's `unprivileged_userns` profile drops the capabilities | same as the first row: Nyia's profile |

Or run `--command-mode full` (no Codex sandbox, no prompts; the Nyia container stays around the session).
`codex_sandbox=apparmor` with the profile not loaded stops the launch and prints the `sudo` line. A codex
`--reviewer` on such a host says "text-only" when it attaches; a review whose command was blocked arrives with a
warning (`reviewer-command-blocked`).

## "Codex prerequisite: FAIL" before the launch

The requirements check says it before any container starts. It runs when codex is in the launch
(the main assistant, or a `--reviewer`) and codex needs its sandbox. `nyia-<assistant> --check-requirements`, with
the same `--reviewer`, `--command-mode` and `--codex-sandbox` flags as your launch, shows the same result.

- `Codex prerequisite: FAIL. This host blocks the sandbox that Codex needs`: a `--reviewer` launch with codex in it,
  on a host that restricts user namespaces, without Nyia's profile. A codex screen would be refused later. Load the
  profile with the line it prints, then launch again; if you set `codex_sandbox=bwrap`, change it as the text says.
- `Codex prerequisite: FAIL. codex_sandbox=apparmor ..., but the AppArmor profile nyia-codex-userns is not loaded`:
  load it with the line it prints.
- `Codex prerequisite: warning ...`: the launch goes on. A plain codex session will run no command on this host,
  or Nyia cannot read the host setting or the list of loaded profiles (the text says how to check by hand).

`--codex-sandbox` applies to every codex container of the launch: the session, a codex reviewer, and the codex
screens. `--skip-checks` skips the check; the later guards stay.

## I need more (or less) launcher output

Use `-v` (or `NYIA_DEBUG=true`) for one run, or set `log_level` for good: `nyia config project log_level=debug`
(`critical` is the quiet default, `warning` adds fallbacks). `nyia config list` shows the level and where it
comes from. Errors and security notices always print.

Debug output shows paths, file names, image and branch names, the names of credential variables and modes.
Eight lines that used to print raw text no longer do. The prompt, the command-line arguments and a login
command line show a size (`USER_PROMPT: set (12 chars)`, `Login command: 2 args`). The Docker environment
arguments and the env-file listing show names only (`ANTHROPIC_API_KEY=***`). `AUTH_METHOD` shows its value
only when it is one of the known method names (`api_key`, `chatgpt_signin`, ...), else `<other>`.
This is not a promise for every debug line. Read debug output before you share it,
and do not paste it publicly.

## Still stuck?

Open an issue on the [GitHub repository](https://github.com/KaizendoFr/nyia-keeper).

## "The channel was rolled back to …"

A release was withdrawn and the channel now points at the previous version. Your container images
follow automatically on the next launch (the launcher re-pulls the channel tag). Accept the prompt,
or run `nyia update install <version>`, to bring your host side in line. Nothing is broken — you are
being moved back to the last good release.

## "That version's images are no longer published"

`nyia update install <old-version>` refuses versions whose images were pruned: only your channel's
current version plus the newest 4 of that channel are kept (plus every stable one). Run
`nyia update list` to see what is installable. The refusal needs per-version image tags, which
releases from v0.1.0-beta.10 onwards carry; for anything older the check cannot tell and the
install proceeds with a warning. If you need an exact old version, pin the image tag instead:
`NYIA_IMAGE_TAG=v0.1.0-beta.7 nyia-claude` — that only works while that pinned tag still exists.

## I installed a specific version but got a different one

Up to and including v0.1.0-beta.12, downloading a release's own installer
(`releases/download/<tag>/install.sh`) ignored that tag and installed the newest release.

Check what you actually have with `nyia update status`. To install a specific version reliably on
any build, name it explicitly:

```bash
curl -fsSL https://raw.githubusercontent.com/KaizendoFr/nyia-keeper/main/install.sh | bash -s -- v0.1.0-beta.11
nyia update install v0.1.0-beta.11     # for an existing install
```

## "Falling back to the channel image"

Your installed version's image is no longer published — usually because retention pruned it (only
the channel's current version plus the newest 4 are kept). The launcher warns once and starts with
the channel image instead of refusing, so you are never stranded; the container may differ from your
installed host scripts. Run `nyia update list` and move to a listed version to get back to a matched
pair.

You will NOT see this for an image you selected yourself: an explicit `--image` or
`NYIA_IMAGE_TAG` that cannot be pulled is reported as that image failing, never silently swapped.
A timeout or an authentication error does not trigger the fallback either — only a definitive
"this tag does not exist" does, so a flaky network cannot quietly move you to a different version.

## `--list-images` says "No images found" but the assistant runs

Fixed: the listing of an older version only matched locally built images (`nyiakeeper/<name>`), never the
published ones (`ghcr.io/kaizendofr/nyiakeeper-<name>`). Update to a build that includes the fix.
