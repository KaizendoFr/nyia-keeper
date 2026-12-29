# Nyia Keeper Quick Start

Get up and running with AI-powered development assistants in under 2 minutes.

## Install

### Linux
```bash
curl -fsSL https://raw.githubusercontent.com/KaizendoFr/nyia-keeper/main/install.sh | bash
export PATH="$HOME/.local/bin:$PATH"
```

### macOS
```bash
curl -fsSL https://raw.githubusercontent.com/KaizendoFr/nyia-keeper/main/scripts/install-macos.sh | bash
```
See [macOS Setup Guide](MACOS_SETUP.md) for Docker Desktop installation and troubleshooting.

### Windows (WSL2)
Run inside a **WSL2 terminal (Ubuntu), not PowerShell** — Nyia Keeper is a bash + Docker
tool. Install [Docker Desktop](https://docs.docker.com/desktop/install/windows-install/)
(enable the WSL2 engine + WSL Integration), then in your WSL2 terminal:
```bash
curl -fsSL https://raw.githubusercontent.com/KaizendoFr/nyia-keeper/main/install.sh | bash
export PATH="$HOME/.local/bin:$PATH"
```
See [Windows (WSL2) Setup Guide](WSL2_SETUP.md). (WSL1 is not supported.)

## Choose Your Assistant

```bash
nyia list                    # Show available assistants
```

Available options: `claude`, `codex`, `opencode`, `opencodev2`, `vibe`

## Setup Authentication

Each assistant requires one-time authentication:

**Claude:**
```bash
nyia-claude --login          # Follow prompts to authenticate
nyia-claude --status         # Verify setup
```

**Codex:**
```bash
nyia-codex --login           # OAuth (ChatGPT) or --set-api-key for an OpenAI key
```

**OpenCode:**
```bash
nyia-opencode --status       # No authentication required
```

**Vibe (Mistral AI):**
```bash
export MISTRAL_API_KEY="your-api-key"  # Get key from console.mistral.ai
nyia-vibe --status                      # Verify setup
```

## Start Coding

Navigate to your project directory and start an interactive session:

```bash
cd /your/project
nyia-claude                  # Or nyia-codex, nyia-opencode, etc.
```

## Branch Management

By default, Nyia Keeper works on your current branch. Nyia asks for a work branch when you launch on a protected branch. It checks once, at launch.
For a timestamped branch at each launch, set `auto_branch=true`:

```bash
nyia config project auto_branch=true
nyia-claude                    # Creates: claude-2026-01-11-143052
```

For named branches:

```bash
# Create a named branch
nyia-claude --work-branch feature/my-feature --create

# Resume existing branch
nyia-claude --work-branch feature/my-feature
```

See [docs/BRANCH_MANAGEMENT.md](BRANCH_MANAGEMENT.md) for detailed workflows.

## Built-in Skills

All assistants include built-in skills (following the [Agent Skills](https://agentskills.io) standard), all
prefixed **`nyia-`** — type `/nyia-` to list them. Any other slash command is the assistant CLI's own or yours.

> **Autocomplete tip** — in Claude Code, a `/` at the *start* of a line matches fuzzily (`/ck` finds `nyia-checkpoint`),
> but a `/` typed *mid-line* matches by prefix only: type `/nyia-` and the list appears. That is the CLI's palette, not Nyia.

| Skill | Command | Purpose |
|-------|---------|---------|
| **nyia-kickoff** | `/nyia-kickoff` | Start a session — reconstructs state from `.nyiakeeper/` and proposes the next steps |
| **nyia-checkpoint** | `/nyia-checkpoint` | Save session state before ending or when context runs long |
| **nyia-make-a-plan** | `/nyia-make-a-plan` | Turn a goal into a phased, resumable plan under `.nyiakeeper/plans/` |
| **nyia-plan-review** | `/nyia-plan-review` | Architect-level plan review, round-tripping between assistants |
| **nyia-plan-autoreview** | `/nyia-plan-autoreview` | Review rounds with an attached reviewer and no human until the plan is ready to implement (needs `--reviewer`) |
| **nyia-implement-plan** | `/nyia-implement-plan` | Execute one plan with pre-flight checks, per-step verification, regression detection |
| **nyia-run-plans** | `/nyia-run-plans` | Execute several Ready plans in safe parallel batches |
| **nyia-code-review** | `/nyia-code-review` | Pragmatic, security-first review of the code written for a plan: your self-check plus a reviewer on another model or persona |
| **nyia-flow** | `/nyia-flow` | One command from a Draft plan to reviewed code: autoreview, implement, two-agent code review and fix loop, or a clear stop (needs `--reviewer`; never pushes) |
| **nyia-plan-status** | `/nyia-plan-status` | "Where are we?" — a filterable table of plans by status / roadmap label |
| **nyia-show-decisions** | `/nyia-show-decisions` | The decision trail of a plan — what was decided, by whom, why |
| **nyia-share** | `/nyia-share` | Promote / demote plans between private and team-shared |
| **nyia-whatsup** | `/nyia-whatsup` | Team news — read what changed since your last session, or publish an entry. `/nyia-whatsup nyia`: what is new in Nyia itself |
| **nyia-overlay** | `/nyia-overlay` | Customize the assistant's Docker image with extra packages or tools |
| **nyia-to-web** | `/nyia-to-web` | Continue the terminal work in the web UI of a `--web` launch (saves the state, opens a new chat with a handover) |
| **nyia-test-vm** | `/nyia-test-vm` | Helper for a safe test VM: two templates (Vagrantfile, provision script) the assistant adapts to the project, and a report of what differs |
| **nyia-cos-triage** | `/nyia-cos-triage` | Too much open or late? One proposal per task, until the list is back inside your limits |
| **nyia-cos-week** | `/nyia-cos-week` | Plan the week or look back on it: carried over, focus, tasks inside your limits and, if you set a weekly capacity, inside your hours |
| **nyia-cos-members** | `/nyia-cos-members` | Chief of staff in Nyia Keeper: what is open in the other projects of your workspace (read-only, a copy made at launch) |
| **nyia-cos-setup** | `/nyia-cos-setup` | Set or review the limits and preferences of the `chief-of-staff` role |

Skills are invoked as slash commands within your assistant session.

These skills read and write execution plans under `.nyiakeeper/plans/`. From the host shell you can
inspect the same store with **`nyia plans`** (migrate, status, decisions, …) and **`nyia todo`** (the
generated plan inventory, refreshed automatically at launch and after each session) — see
[Plan tracking](CLI_REFERENCE.md#plan-tracking). `nyia` itself never runs inside the container: the skills
work with the plan files directly ([the file contract](PLAN_FILE_CONTRACT.md)).

## Power User Features

```bash
# Custom image overlays
mkdir -p ~/.config/nyiakeeper/claude/overlay
cat > ~/.config/nyiakeeper/claude/overlay/Dockerfile << 'EOF'
ARG BASE_IMAGE
FROM ${BASE_IMAGE}
USER root
RUN apt-get update && apt-get install -y python3-dev build-essential
USER node
EOF

nyia-claude --build-custom-image     # shows the overlay and asks before it builds
nyia-claude --flavor custom          # run it
# after `nyia update`, rebuild it (the launch warns when its base is outdated)
```

## Troubleshooting

**Docker Issues:**
```bash
# Check Docker is running
docker --version
sudo systemctl start docker    # Linux
open -a Docker                  # macOS
```

**Authentication Problems:**
```bash
# Log in again, even when a login is already stored (also nyia-codex; the other assistants print how to log in)
nyia-claude --login --force
```

**Permission Errors:**
```bash
# Fix Docker permissions (Linux only)
sudo usermod -aG docker $USER
newgrp docker
```

## What's Next?

- **Full Documentation**: [GitHub Repository](https://github.com/KaizendoFr/nyia-keeper)
- **Advanced Usage**: `nyia-claude --help`
- **Custom Overlays**: Check `~/.config/nyiakeeper/claude/overlay/`
- **macOS Setup**: [docs/MACOS_SETUP.md](MACOS_SETUP.md)

---

*Runtime distribution - optimized for production deployment*
