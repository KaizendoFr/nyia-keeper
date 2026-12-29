# Assistant Agent Persona Matrix

Last verified: 2026-02-22

This document describes agent persona capabilities for each assistant supported by Nyia Keeper.

## Nyia Keeper Abstraction

Nyia provides two optional flags for agent persona management:

| Flag | Description |
|------|-------------|
| `--agent <name>` | Select an agent persona for the session |
| `--list-agents` | List available agent personas (host-side discovery) |

Project-shared agents (`.nyiakeeper/shared/agents/`) are staged per session in the container (Plan 393):
Claude gets them through `--add-dir`, OpenCode through `OPENCODE_CONFIG_DIR` (unless you set it); vibe and
codex get none. Nothing is copied into the project.

### Scope Precedence

1. **Session override** (`--agent <name>`) — highest priority
2. **Project-local** agent definitions (assistant-specific project path)
3. **Global user** agent definitions (assistant-specific global path)
4. **Assistant default** behavior (no explicit persona)

### Unsupported Behavior

- If an assistant does not support `--agent`, Nyia prints guidance and continues with the default launch behavior. No hard error.
- If an assistant does not support `--list-agents`, Nyia prints guidance and returns success.

---

## Per-Assistant Capabilities

### Claude Code (Anthropic)

| Feature | Support | Details |
|---------|---------|---------|
| `--agent <name>` | Direct mapping | Maps to `claude --agent <name>` |
| `--list-agents` | File-based discovery | Scans `.claude/agents/` and `~/.claude/agents/` |
| In-session switching | `/agents` slash command | Native Claude feature |
| Agent format | Markdown | Frontmatter with `name`, `description`, optional `tools` |

**Agent paths:**
- Project: `.claude/agents/*.md`
- Global: `~/.claude/agents/*.md` (mounted from host `~/.config/nyiakeeper/claude/agents/`)

### Codex CLI (OpenAI)

| Feature | Support | Details |
|---------|---------|---------|
| `--agent <name>` | Guidance-only | No CLI flag; prints manual instructions |
| `--list-agents` | Guidance-only | Points to config file location |
| In-session switching | `/agent` slash command | Native Codex feature |
| Agent format | TOML config | `[agents.<name>]` sections in `~/.codex/config.toml` |

**Why guidance-only:** Codex does not expose a top-level `--agent` CLI flag. Agent selection requires interactive `/agent` commands or pre-configured `config.toml` sections.

### OpenCode

| Feature | Support | Details |
|---------|---------|---------|
| `--agent <name>` | Direct mapping | Maps to `opencode --agent <name>` |
| `--list-agents` | File-based discovery | Scans `.opencode/agents/` and `~/.config/opencode/agents/` |
| In-session switching | Tab key, `@` mention | Native OpenCode feature |
| Agent format | Markdown or JSON | `.md` and `.json` definitions |

**Agent paths:**
- Project: `.opencode/agents/*.md`, `.opencode/agents/*.json`
- Global: `~/.config/opencode/agents/` (mounted from host config)

### Vibe (Mistral)

| Feature | Support | Details |
|---------|---------|---------|
| `--agent <name>` | Direct mapping | Maps to `vibe --agent <name>` |
| `--list-agents` | File-based discovery | Scans `<project>/.vibe/agents/`, `.nyiakeeper/shared/agents/`, the team dir and `$NYIAKEEPER_HOME/agents/`. It does not scan `~/.vibe/agents/`, where the shipped personas are |
| In-session switching | Shift+Tab | See the note below |
| Agent format | TOML | `~/.vibe/agents/*.toml` |

**Reserved names (vibe 3.0.4):** `ask`, `accept-edits`, `smart-approve`, `auto-approve`, `explore`, `lean`, `main`

**Selecting a persona:** use `--agent` at launch. A persona is delivered at launch or on a Shift+Tab press before the first message; a later press brought no text in the one run measured; pressing away drops it.

**Approvals:** a persona starts from ask-like approval and has all of vibe's tools, so it is not read-only. Reading prompts nothing; an edit or a shell write prompts; `git status` does not.

**Agent file format:** vibe reads the text from top-level `instructions`. It does not read `[prompt] system`, on any version measured (2.25.8, 2.26.1, 3.0.1, 3.0.4). Keys must come before any table:

```toml
display_name = "My Reviewer"
description = "Reviews against the plan."
instructions = """
You are acting as a pragmatic reviewer.
"""
```

Vibe 2.x is not supported for personas. Measured with `instructions`: delivered on 3.0.4, 3.0.1 and 2.26.1; on 2.25.8 the file loads and no text is delivered.

If the persona you select from `~/.vibe/agents/` has `[prompt]` and no `instructions`, Nyia warns before the session and at exit, and the session still starts. On upgrade, Nyia replaces a shipped persona you did not edit. A file you edited is never overwritten: move its text to `instructions` yourself.

**Agent paths:**
- Global: `~/.vibe/agents/*.toml` (mounted from host config)
- Config: the global `~/.vibe/config.toml`. Since Plan 393 Nyia gives vibe a session `VIBE_HOME` in the
  container (links to the global entries; trust, history, worktrees and logs in the project's own folder,
  `/data/vibe`, Plan 418; old logs stay in `.nyiakeeper/vibe/logs` and can be deleted by hand); a `/config` change is copied back to the global file at exit when nobody else
  changed it meanwhile (else a `config.toml.conflict-<time>-<pid>` copy). The copy-back cannot tell who made
  a change: an edit the agent makes during the session (through `/config` or by rewriting `config.toml` or
  `.env`) reaches the global vibe dir too, as it did when these files were linked there directly.
  No `<project>/.vibe/` is created.
- Project-shared agents (`.nyiakeeper/shared/agents/`) are not given to vibe (nor to codex).

---

## Models of the shipped personas and subagents (Plan 454)

The goal is cost: work that needs no heavy reasoning runs on a cheaper model. Every shipped Claude persona file has a
`model:` line. The line is only a default: a skill or a call that names a model overrides it.

| Persona | `model:` | Floor ("Allowed models") |
|---|---|---|
| Security Reviewer | `fable` | fable, then opus |
| Architect Reviewer | `opus` | opus or fable, never sonnet |
| Test QA Reviewer | `sonnet` | sonnet, then opus |
| Code Reviewer, The Scout, The Source Reader, The Prioritizer, The Verifier | `sonnet` | none |
| CEO Strategy, CTO Engineering, CPO Product, Customer Success, Finance Accounting, Legal Compliance, Operations, People Ops HR, VP Marketing Growth, VP Sales | `sonnet` | none |
| The Explainer | `haiku` | none |

Rules: `haiku` for lookups, rendering and formatting; `sonnet` for reading, gathering, tests, self-check, plan
implementation and most reviews; `opus` or `fable` only for security, architecture and final arbitration. A floor
always wins over the tier rule, and a reviewer never runs on the session's own model. The block "Subagent models" in
the system prompt tells the assistant the same, and a test fails when a security, architecture or tests persona
lists a lower model. Nyia does not intercept spawn calls: the floors are rules in files plus that test.
Leave `CLAUDE_CODE_SUBAGENT_MODEL` unset: whether it overrides a model named in a call is NOT verified, and it could
defeat a floor.

Per assistant (what is verified):

| Assistant | Persona `model:` field | Subagent model per call | Source |
|---|---|---|---|
| Claude | yes, set in every shipped file | `model` of the Agent tool: `haiku`, `sonnet`, `opus`, `fable` | files and skills observed; the env var not run |
| Codex | none (the personas are text in the system prompt) | `spawn_agent` `model`: the child runs on it; an unknown name is refused with the list of accepted ones | measured on codex 0.179.0 (scripted model API) |
| OpenCode | the field exists: opencode 1.19.6 reads `model: provider/model` from an agent file (probe, `opencode debug agent`). Shipped files carry none: the id is provider-specific and would break a user on another provider | none: `task` has no model choice | field VERIFIED (parse); effect not run |
| Vibe | the shipped toml files carry none; `active_model` in an agent file works | none per call: name an agent file that sets `active_model` | measured on vibe 3.2.7 (scripted model API) |

The OpenCode copies carry no model line by decision (a provider-specific id); the Vibe copies carry none either: the name is an alias of the user's own config. Claude is the only assistant where the persona files steer the cost.

---

## Container Boundary

Nyia runs on the host; assistants run inside Docker containers. The agent selection mechanism works as follows:

1. **Host-side parser** parses `--agent <name>` and stores it in `NYIA_AGENT`
2. **Host-side launcher** passes `NYIA_AGENT` as a Docker env var into the container
3. **Container entrypoint** reads `NYIA_AGENT` and maps it to the assistant's native flag
4. **`--list-agents`** runs entirely host-side by scanning mounted paths — no container needed

Agent definition files are accessible from the host because:
- Project-local paths (`.claude/agents/`) are in the project directory, which is mounted into the container
- Global paths (`~/.claude/agents/`) are in the Nyia config directory, also mounted into the container

---

## Source Anchors

- [Claude Code CLI](https://docs.anthropic.com/en/docs/claude-code/cli-usage)
- [Claude Code Sub-agents](https://docs.anthropic.com/en/docs/claude-code/sub-agents)
- [Codex Multi-agent](https://developers.openai.com/codex/multi-agent)
- [Codex Config](https://developers.openai.com/codex/config-basic)
- [OpenCode Agents](https://opencode.ai/docs/agents/)
- [OpenCode CLI](https://opencode.ai/docs/cli/)
- [Vibe Agents & Skills](https://docs.mistral.ai/mistral-vibe/agents-skills)
- [Vibe Configuration](https://docs.mistral.ai/mistral-vibe/introduction/configuration)
