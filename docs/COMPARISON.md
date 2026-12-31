# How Nyia compares

Nyia Keeper is a **workflow + data-control layer** for running AI coding assistants — not a new
isolation technology. **If you need a hardware escape boundary, use a microVM (Docker Sandboxes),
possibly *underneath* Nyia.** What Nyia adds is keeping the agent off your
secrets, a git-safe reviewable workflow, and one setup across several assistants.

| | **Nyia Keeper** | **Docker Sandboxes** | **Dev Containers** | **Raw CLI** (agent on host) |
|---|---|---|---|---|
| Isolation boundary | Container (shares host kernel) | **microVM (hardware)** | Container | Depends on the CLI: Codex has a sandbox on by default, Claude Code has an optional one, off by default |
| Hides *your secrets* from the agent | **Yes** — auto-excluded + you curate | No — mounts the project wholesale | No | Not by default: you write the rules |
| Git-safe by default (protected branches) | **Yes** | No | No | No |
| Network egress control | Opt-in LAN allowlist (Linux; public egress stays open) | Yes (its own) | No | Codex: network off by default. Claude Code: only with its sandbox on |
| Reviewed workflow (plan → review → checkpoint) | **Yes, shipped** | No | No | No |
| Multi-assistant (Claude/Codex/OpenCode/OpenCode V2/Vibe) | **Yes (5)** | Runs agents, not an orchestration layer | No | One at a time |
| Runs | On your machine | On your machine | On your machine / IDE | On your machine |
| Setup cost | Low (Docker) | Higher (microVM) | Medium | None |

## What Nyia protects, and what it does not

"CLI on your computer" means the assistant started directly, with your user account and default settings.

| Risk | CLI on your computer | Nyia, default settings |
|---|---|---|
| Reads your SSH keys, cloud keys and home files | Possible | **Protected**: they are not in the container |
| Reads your browser profile (saved passwords, extension data) | Possible | **Protected**: it is not in the container |
| Reads secrets in the project | Possible | **Mostly**: known patterns are hidden, and you add your own files |
| Changes your shell setup or the files of your other projects | Possible | **Protected**, except workspace members you mount as writable. The assistant's own config folder is [shared by all your projects](THREAT_MODEL.md) |
| Reaches your local network, a VPN or an open SSH tunnel | Possible | **Not protected.** On Linux, [`restrict-local`](NETWORK_EGRESS.md) blocks private addresses |
| Sends project content to the internet | Possible | **Not protected** |
| Changes code that you later run or deploy | Possible | **Not protected**: read the diff first |
| Uses a flaw in Docker or in the kernel to reach your computer | Not needed | **Possible**: only a VM adds a second wall |

The CLIs have their own sandboxes, and they change the middle column:

- **Codex** runs commands in a sandbox by default. It writes only in the workspace and temporary folders, and
  [its network is off](https://learn.chatgpt.com/codex/agent-approvals-security). For sending data out, that default is
  stricter than Nyia's.
- **Claude Code** has a sandbox that is [off until you turn it on](https://code.claude.com/docs/en/sandboxing). It covers shell
  commands. It does not cover the Read and Edit tools, hooks or local MCP servers.

On a computer with production access: keep production keys out of the project, and close VPNs and tunnels during a
session. For the most sensitive work, run Nyia in a VM that has no production access.

*CLI defaults checked in December 2026. They change often: see the linked pages.*

## When to use which

- **Raw CLI** — you accept the CLI's own sandbox and permission prompts as the only limit, and want no setup.
- **Dev Containers** — you want a reproducible toolchain for humans; hiding secrets from an agent and
  git guardrails aren't the goal.
- **Docker Sandboxes** — you need a true escape boundary (untrusted code, hostile input). It mounts
  your project wholesale, so it does **not** hide your secrets from the agent — pair it *under* Nyia
  if you want both.
- **Nyia Keeper** — you want the agent to work on your project **without seeing your secrets**, on a
  **git-safe** branch, with a **reviewable** workflow, across **several assistants** — on your own
  machine, with ordinary Docker.

> A container shares the host kernel, so Nyia does not give the isolation of a VM: see the
> [Security model](THREAT_MODEL.md).
