# Installation

Nyia Keeper needs **Docker** and **git**. Pick your platform below, then head to the
[Quick Start](QUICKSTART.md) to launch your first assistant.

## Requirements

- **Docker** — Docker Engine (Linux) or Docker Desktop (macOS / Windows).
- **git** — your projects must be git repositories (the assistant works on a branch).
- **jq** and **flock** (util-linux) — the machine logs are written with them (`apt install jq util-linux`).
- **bash** — Linux/macOS ship it; on Windows use WSL2.

## Linux

```bash
curl -fsSL https://raw.githubusercontent.com/KaizendoFr/nyia-keeper/main/install.sh | bash
```

This installs the commands to `~/.local/bin`, the libraries to `~/.local/lib/nyiakeeper` and the
container files to `~/.local/docker`. Settings and logins live in `~/.config/nyiakeeper`. If
`~/.local/bin` is not on your PATH, add this line to your shell profile:

```bash
export PATH="$HOME/.local/bin:$PATH"
```

Docker Engine must be installed and running (`docker info` should succeed), and your user
should be in the `docker` group.

## macOS

Install Docker Desktop, then run the same installer as Linux. See the
[macOS Setup guide](MACOS_SETUP.md) for Docker Desktop installation, Apple-Silicon notes,
and troubleshooting.

## Windows (WSL2)

Nyia Keeper runs inside WSL2 with Docker Desktop's WSL2 backend. See the
[Windows (WSL2) Setup guide](WSL2_SETUP.md) for the full walkthrough.

## Channels

The installer follows the **`beta` channel by default** (beta is the default
channel; the `alpha` channel is deprecated and frozen). To install a specific
version or a different channel, pass a channel name or set `NYIA_CHANNEL`:

```bash
# Explicit channel name
curl -fsSL https://raw.githubusercontent.com/KaizendoFr/nyia-keeper/main/install.sh | bash -s -- beta
curl -fsSL https://raw.githubusercontent.com/KaizendoFr/nyia-keeper/main/install.sh | bash -s -- latest

# Or via env var
NYIA_CHANNEL=beta bash -c "$(curl -fsSL https://raw.githubusercontent.com/KaizendoFr/nyia-keeper/main/install.sh)"
```

Selection precedence (highest first): **positional version tag** →
`NYIA_VERSION` → `NYIA_CHANNEL` → the installer's default (**`beta`**). The chosen
channel is written to the installed `CHANNEL` state so `nyia update` keeps
following it.

### Installing one specific version

Name the version explicitly — either positionally or via `NYIA_VERSION`:

```bash
# positional
curl -fsSL https://raw.githubusercontent.com/KaizendoFr/nyia-keeper/main/install.sh | bash -s -- v0.1.0-beta.11

# or by env var
NYIA_VERSION=v0.1.0-beta.11 bash -c "$(curl -fsSL https://raw.githubusercontent.com/KaizendoFr/nyia-keeper/main/install.sh)"
```

To move an **existing** install to another version, use the updater rather than re-running the
installer — it also checks that the version's images are still published:

```bash
nyia update list                      # what is installable
nyia update install v0.1.0-beta.11
```

Since v0.1.0-beta.9 each release publishes per-version image tags, so installing a specific version
also gives you **that version's container image**, not just its host scripts.

> **Downloading a release's own `install.sh`** (the
> `releases/download/<tag>/install.sh` URL shown in release notes) installs **that** release.
> In releases up to and including v0.1.0-beta.12 it did not: a bug made every release installer
> discard its pinned tag and install the newest release instead. If you used that URL to pin a
> version on an older build, check `nyia update status` — you may be on a different version than you
> asked for. Naming the version explicitly, as above, has always worked.

Channels: **`beta` (default)**, `latest` (stable — resolves only once a stable
release exists), and `alpha` (**deprecated & frozen** — pinned at
`v0.1.0-alpha.103` as a bridge for existing installs; it no longer receives
updates and is refused by name on macOS). Missing/legacy `CHANNEL` state resolves
to **beta** everywhere (update channel and container image tag alike).

> **macOS.** The macOS installer resolves the **beta** channel (and the default)
> directly from GitHub `/releases` — filtered to real `-beta.N` tags, both runtime
> assets verified, and **fail-closed** (never a silent alpha/stable/draft
> fallback). `latest` maps to `/releases/latest`; `alpha` is refused (deprecated);
> an exact version tag pins that tag.

## Verify

```bash
nyia list            # show available assistants
nyia-claude --check-requirements   # verify Docker, git, permissions
```

## Uninstall

```bash
# Stop the audit collector, while the command still exists
nyia audit stop

# Commands, libraries and container files. The names are listed one by one:
# ~/.local/bin may hold other programs.
rm -f ~/.local/bin/nyia ~/.local/bin/nyia-claude ~/.local/bin/nyia-codex ~/.local/bin/nyia-opencode \
      ~/.local/bin/nyia-opencodev2 ~/.local/bin/nyia-vibe
rm -f ~/.local/bin/assistant-template.sh ~/.local/bin/common-functions.sh
rm -f ~/.local/bin/common/shared.sh ~/.local/bin/common/version-policy.sh
rmdir ~/.local/bin/common 2>/dev/null
rm -rf ~/.local/lib/nyiakeeper ~/.local/docker

# Optional: settings, logins and the assistant history of all your projects
rm -rf ~/.config/nyiakeeper

# Optional: the audit log and the network of restrict-local
docker volume rm nyiakeeper-audit-data
docker network rm nyia-egress
```

Then remove from your shell profile the lines you or the installer added: the `~/.local/bin` PATH line
(only if nothing else there needs it) and any `nyia completions` line. Docker images stay until you
remove them (`docker images`). If you loaded the Codex AppArmor profile, see
[Configuration](CONFIGURATION.md#what-loading-the-profile-changes-on-your-host) to remove it.
The `.nyiakeeper/` folder inside each project is yours to keep or delete.

Next: [Quick Start →](QUICKSTART.md)
