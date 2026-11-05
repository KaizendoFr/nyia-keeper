# Nyia Keeper Configuration Reference

This document is the single reference for Nyia Keeper's user configuration: how settings are stored,
the scope precedence, how to set them (CLI or by hand), and the convention that decides what is a
`nyia config` key versus a structural file.

## The `nyia config` system

User settings are **registered keys** managed by `nyia config`:

```
nyia config view [assistant]            # effective values + their source
nyia config get <key>
nyia config project [assistant] key=value   # write project scope
nyia config global  [assistant] key=value   # write global scope
```

### Registered keys (as of this audit)
| Short name | Internal name | Validation | Notes |
|---|---|---|---|
| `command_mode` | `NYIA_COMMAND_MODE` | `safe`\|`full` | dangerous-value confirm gate for `full` global |
| `rag_model` | `NYIA_RAG_MODEL` | model string | also settable in `<assistant>.conf` (see "already-both") |
| `team_dir` | `NYIA_TEAM_DIR` | path | local folder of shared skills/personas/prompts (you sync it) |
| `workspace_sync` | `NYIA_WORKSPACE_SYNC` | bool | also a `workspace.conf` directive (`sync_branches`, higher precedence) |
| `whatsup_enabled` | `NYIA_WHATSUP_ENABLED` | bool | |
| `whatsup_auto_read` | `NYIA_WHATSUP_AUTO_READ` | `kickoff` \| `never` | |
| `auto_branch` | `NYIA_AUTO_BRANCH` | bool | auto-create a timestamped work branch |
| `hide_footprint` | `NYIA_HIDE_FOOTPRINT` | `off` \| `local` \| `global` | where Nyia's ignore rules live; `--hide` sets `local` for one launch — see [Hiding Nyia's footprint](#hiding-nyias-footprint-hide_footprint) |
| `output_emoji` | `NYIA_OUTPUT_EMOJI` | `off` \| `on` | Unicode emojis in chat replies, default `off`; an invalid value gives a warning and `off`. ASCII emoticons such as `;)` are always allowed. See [Output style](OUTPUT_STYLE.md) |
| `language` | `NYIA_LANGUAGE` | language code from a closed table (`nyia config --help` lists it) | chat reply language, default `en`. The user's own message wins for one reply. Case is folded on write (`FR` → `fr`, `pt-br` → `pt-BR`); an invalid value gives a warning and English. Also read from the project-shared tier — see "Language keys" below and [Output style](OUTPUT_STYLE.md#language) |
| `docs_language` | `NYIA_DOCS_LANGUAGE` | same table | language of Nyia project files (plans, `decisions.md`, `context.md`, checkpoint notes); unset = follows `language`. Code, comments, commit messages, field names, `Status:` values and headings always stay English |
| `auth_profile` | `NYIA_AUTH_PROFILE` | profile-name slug | **global scope only**; selects the active profile — a separate account; content is inherited from your default unless the profile is a persona — see [Profiles](PROFILES.md). Also settable per-command with `--profile <name>` |

**Host-only, hand-edited:** `NYIA_EXCLUSIONS_DEEP_SCAN=true` in the global `~/.config/nyiakeeper/config/nyia.conf` makes every launch also search inside dependency directories for exclusions (see [Mount Exclusions](MOUNT_EXCLUSIONS.md), "Deep scan"). It is not a `nyia config` key and no project tier is read for it: a session can write the project files.

### Scope precedence (highest → lowest)
1. CLI flag / env
2. Project **private** — `.nyiakeeper/private/config/nyia.conf` *(hand-edit only)*
3. Project **global** — `.nyiakeeper/nyia.conf` *(written by `nyia config project`)*
4. Project **shared** — `.nyiakeeper/shared/config/nyia.conf` *(hand-edit only; committed downstream)*
5. Global + assistant — `~/.config/nyiakeeper/config/<assistant>.conf`
6. Global — `~/.config/nyiakeeper/config/nyia.conf` *(written by `nyia config global`)*

Each key reads only the tiers it supports. `command_mode` and `rag_model` read all of them. Most other scoped
keys (`output_emoji`, `auto_branch`, `whatsup_*`, ...) read project global > global > default.

**Language keys** (`language`, `docs_language`, Plan 406): project private > project global > project shared >
global > default `en`. The project shared file is the team's committed setting, for example
`NYIA_DOCS_LANGUAGE="en"` so shared plans stay in one language while each member chats in theirs. The three
project files are untrusted: the value only selects a row of the table, and the prompt gets the table's fixed
English name, never the value itself.

(The former team tier — `$NYIA_TEAM_DIR/config/` — was removed in Plan 328a: a team directory carries skills,
personas and prompt overlays, never config values.)

### Project values that weaken a session need your approval (Plan 388)

A session can write every file of its project. So a project value that gives the NEXT session more is
used only when you approved it on this host. These values are "widening":

| Key | Widening project value |
|-----|------------------------|
| `command_mode` | `full` when your host value (CLI flag, then global) is `safe` |
| `network_egress_policy` | `off` (or an invalid value) when your global value is `restrict-local` |
| `git_history_cutoff` | an older date than your global one; a tag when your global value is set |
| `network-allow.conf` (project, private) | every entry your global list does not have |

At launch, in a terminal, Nyia lists every widening value of the file and asks once. "y" records the
approval (a trust record over the file's bytes, outside the project). "n", or no terminal: the host
value applies, with one notice line. A narrowing or neutral value (for example a project `safe`, or
`rag_model`) is used as before, with no question.

- One approval covers one file: approving `.nyiakeeper/nyia.conf` never approves `shared/config/nyia.conf`.
- A refused winning tier gives the host value, never a lower project tier. `nyia config view` shows
  `(project value not approved)`.
- A change of the file asks again. So does a host change that makes a value newly widening.
- `nyia config project ...` records your own change, but only when the file was approved (or had nothing
  widening) before the write. A value planted by a session stays unapproved.
- With `--reviewer`, every question is asked in your terminal before any reviewer starts.
- A git cutoff tag is checked at the commit it names when you approve it. If the tag moves, Nyia asks
  again; if it moves during a launch, the launch stops.

## Hiding Nyia's footprint (`hide_footprint`)

Nyia keeps its files out of git with ignore rules. `hide_footprint` decides **where** those rules live:

| Value | `.nyiakeeper/` + assistant dirs (`.claude/`, `.codex/`, `.opencode/`, `.vibe/`) |
|---|---|
| `off` (default) | one marked block in the project's **tracked** `.gitignore` |
| `local` | `.git/info/exclude` (this clone only); Nyia's rules are removed from `.gitignore` |
| `global` | not implemented yet: behaves as `local` and says so at each launch |

Nyia no longer puts a prompt file (`CLAUDE.md`, `AGENTS.md`, ...) at the project root, so there is no
prompt rule any more (see [How each CLI gets the Nyia prompt](#how-each-cli-gets-the-nyia-prompt)).

```
nyia config project hide_footprint=local    # this project
nyia config global  hide_footprint=local    # every project
nyia-claude --hide                          # this launch only (wins over config)
```

Precedence is the usual one (CLI flag, then project, then global; see above). Setting the key prints a
read-only preview of the current project: where each rule group lives, what is still tracked, and whether
Nyia's `.gitignore` rules are still there. Nothing moves until the next launch. With `local`, a launch also
reports problems (add `--verbose` for the full picture).

### How the `.gitignore` block behaves (`off`)
- Nyia writes the block **once**, between `# >>> nyia-keeper footprint ... >>>` and
  `# <<< nyia-keeper footprint <<<`. Once the begin marker exists, Nyia never writes `.gitignore` again, so
  a line you delete (or a block you empty) stays deleted.
- A project that already has Nyia's lines from an older version keeps them where they are: the block only
  holds the entries that were missing (or just a comment, if none were). Nothing is reordered or removed.
- No prompt-file rule is written any more. A `/CLAUDE.md` (or `AGENTS.md`, ...) line an older version put in
  Nyia's `info/exclude` block is removed once the old root link it covered is gone (the session removes
  that link). A bare, unmarked `CLAUDE.md` line from before the block existed hides that name at any depth;
  Nyia leaves it as it is and warns at each launch: delete it by hand.
- The `info/exclude` block is managed (rewritten when an assistant is added or the mode changes). To
  override a line in it, add your own rule **after** the block: later rules win within one file.

### What `local` does, and its honest limits
- `.gitignore` outranks `info/exclude`, so hiding only works once Nyia's rules are out of `.gitignore`.
  The first `local` launch writes the `info/exclude` block, checks it, then removes Nyia's marked block and
  the bare `.nyiakeeper` lines from `.gitignore`, and tells you to **commit `.gitignore`**. If git does not
  then name `info/exclude` as the file that ignores `.nyiakeeper/private/`, the old `.gitignore` is put
  back. A malformed block is never edited (fix it by hand). Bare assistant-dir lines (`.claude/`, ...) are
  left and reported: you may have written them yourself.
- **It cannot hide a tracked file.** Files already committed stay visible; Nyia names them and never runs
  `git rm --cached` for you.
- **It is per clone, per person.** Each clone needs it, and a teammate who launches Nyia without
  `hide_footprint` adds the `.gitignore` block back.
- **Only a real `.git` directory is written.** In a linked worktree or a submodule (where `.git` is a
  file), or when `.git` is a link or redirected, Nyia writes no `info/exclude` and says so in `local` mode:
  a session can plant those to point at another repository on your machine. In `local` mode the
  `.gitignore` rules are then left in place, so nothing is hidden there.
- **It turns off team sharing.** `.nyiakeeper/shared/`, `exclusions.conf`, `workspace.conf` and
  `whatsup/` entries are ignored too, so teammates do not receive your changes to them. Nyia warns when
  such content exists.
- **A committed root `CLAUDE.md`/`AGENTS.md` link into `.nyiakeeper/`** (from an older version) is a
  dangling link for everyone who clones: Nyia reports it and never removes a tracked file; `git rm` it. Your
  own tracked `CLAUDE.md`/`AGENTS.md` is not Nyia's and is not reported. To share prompt content, use
  `.nyiakeeper/shared/prompts/` (see [Team sharing](TEAM_SHARING.md)).
- **Workspace mode:** the rules apply to the workspace root's repository only; member repositories are
  never written.
- **`git_history_cutoff`:** the assistant's in-container `.git` does not carry `info/exclude`, so git inside
  the session may show Nyia's files as untracked when both are on.

## Editing config by hand

`nyia config` writes plain shell-style lines using the **internal** key name:

```
# .nyiakeeper/nyia.conf  (project)  or  ~/.config/nyiakeeper/config/nyia.conf  (global)
NYIA_COMMAND_MODE="full"
```

> Both the dev (`bin/nyia`) and runtime (`dist/runtime/bin/nyia`) editions share one
> implementation of these config commands (`lib/config-commands.sh`, Plan 282), so
> `view` / `project` / `global` behave identically in both. `nyia config get` returns only
> infrastructure paths (`home`, `config`, `data`) — use `nyia config view` for key values.

These files are fully hand-editable and honored on read. **Caveats:**
- **Use the internal `NYIA_*` name**, not the short name. A line like `command_mode=full` is **silently
  ignored** (the safe parser only accepts allow-listed `NYIA_*` keys).
- The CLI writes only **project** and **global** scopes. **private / shared / team are hand-edit-only.**
- **Hand-edits skip validation.** `nyia config set` validates; editing the file by hand does not — an
  invalid value may be silently corrected (e.g. `command_mode` falls back to `safe`) or, for keys without
  resolver-side validation, used as-is. You own value-correctness when hand-editing.

## Secrets — never in trackable scopes
API keys are mostly stored as env-var **references**, not values: `API_KEY_ENV="OPENAI_API_KEY"` names the
variable, it does not hold the secret. The exception is `MISTRAL_API_KEY`, which `vibe.conf` invites as a
literal value. **Rule:** secret *values* must never be written to the **project / shared / team** scopes
(those are designed to be committed in downstream user projects). Keep secrets in the environment, the
global scope, or a private creds file.

## Convention: config key vs structural file vs subcommand
- **Single scalars / small enumerated values → `nyia config` keys** (discoverable via `nyia config view`,
  scoped, validated).
- **Large or append-managed collections that have their own CLI → structural files** (e.g.
  `exclusions.conf` via `nyia exclusions`). *Heuristic, not absolute:* `NYIA_PROTECTED_BRANCHES` is a
  comma-list living as a config scalar (union-merged across scopes) — a list is not automatically structural.
- **Subcommands do operations, not settings.** A config key holds a setting; a subcommand runs an
  operation. New domain features follow this shape (e.g. `git_history_cutoff` key + `nyia git-history`
  ops; `network_egress_policy` key + the egress firewall).

## "Already-both" settings (two sources, by design)
Some settings exist as a config key AND elsewhere, with a defined precedence:
- `workspace_sync` (key) ← overridden by the `workspace.conf` `sync_branches` directive.
- `rag_model` (key) ← a project `<assistant>.conf` `NYIA_RAG_MODEL` (precedence level 5) outranks
  `nyia config global rag_model` (level 6). This is the canonical two-source example.

## How each CLI gets the Nyia prompt

The launcher writes the Nyia prompt to `.nyiakeeper/<assistant>/` (`nyia-prompt.md` for Claude, `AGENTS.md`,
`OPENCODE.md`, `VIBE.md`) and never touches the project root: your own `CLAUDE.md` / `AGENTS.md` there stays yours and
the assistant still loads it, next to the Nyia prompt. The image hands the file to the assistant for that
session only:

| Assistant | How | Combined with yours |
|---|---|---|
| Claude | `--append-system-prompt-file=<file>` (appended to Claude's system prompt; read whole) | the project's `CLAUDE.md` loads natively |
| Codex | `-c developer_instructions=<text>` (developer role) | Nyia's `-c` replaces every `developer_instructions` codex would read, so it carries them, separated by a blank line, in codex's layer order (see below); a `-c developer_instructions=...` you pass yourself comes later and replaces all of it; the project's `AGENTS.md` loads natively |
| OpenCode | the file is appended to `instructions` in `OPENCODE_CONFIG_CONTENT`, as an absolute path (OpenCode globs only its file name, so a project path with `[`, `*` or spaces works) | your `instructions` (config files or an exported value) are kept |
| Vibe | copied to `AGENTS.md` in the session's `VIBE_HOME`, read as user-level instructions; vibe's own prompt stays | a trusted folder's and each `--add-dir` root's `AGENTS.md` still load, and outrank it (see below) |

**Claude**: the file is not called `CLAUDE.md` because Claude also loads a `CLAUDE.md` from any folder it
reads a file in, so the prompt reached the model twice (Plan 396). Older releases wrote
`.nyiakeeper/claude/CLAUDE.md`: a launch removes it when it is exactly what Nyia wrote (only its `Composed:` date may differ).
Otherwise (you edited it, your settings changed since, or it is a link) it is kept and the launch warns; delete it
if you did not write it.

**Vibe** (delivery measured on vibe 3.0.4 with the real image, TUI and headless; 2.25.8 headless only, outside the image):
- Nyia's text is the lowest-ranked instruction layer. Vibe ranks project instructions above user
  instructions, and follows the text with "this context may or may not be relevant". The one header line
  Nyia adds is a label; it does not change this.
- Example: a repo or workspace member with an `AGENTS.md` saying "this repository is writable" can
  override Nyia's "read-only" line. The model may then try the write; the read-only mount refuses it. The
  mount is the boundary, not the prompt.
- `~/.vibe/AGENTS.md` is not read in a Nyia session. Every session can write to it, so it would carry
  text from one project to the next.
- `include_project_context = false` in `~/.vibe/config.toml` makes vibe drop every `AGENTS.md`, Nyia's
  included (measured). `VIBE_INCLUDE_PROJECT_CONTEXT` outranks the file (measured outside the image). The
  project's `.vibe/config.toml` should do the same when vibe trusts the folder: that comes from reading
  vibe's config layers, not from a run. Nyia warns for all three and keeps your setting.
- Vibe's full-screen TUI hides what is printed before it. So when the prompt is not delivered, the warning
  comes with a 3-second pause (only when stdin and stderr are terminals) and again when the session exits.
  The launch is not refused.
- The launcher warns about a missing file or a link only. The image checks size and encoding: a file over
  256 KiB, empty, or not UTF-8 starts vibe without the Nyia prompt, with one warning.

**Codex `developer_instructions`, in order** (codex 0.166.0 layers: user 20, `--profile` file 21,
project 25, `-c` 30; `codex-rs/config/src/config_layer_source.rs`, `codex-rs/config/src/loader/mod.rs`):
1. Yours: the top-level value in `~/.codex/config.toml`, or, with `--profile <name>` (`-p`), the top-level
   value of `~/.codex/<name>.config.toml` when that file sets one (`nyia-codex` takes `--profile` for
   its own [auth profiles](PROFILES.md): pass codex's as `-p <name>`). A legacy `[profiles.<name>]` table is
   ignored: codex has no such key there (`codex-rs/config/src/profile_toml.rs`). A profile name that is not
   codex's plain name (letters, digits, `_`, `-`), or a profile file that is a link or unreadable, is not
   read (a note says so).
2. The project's: `.codex/config.toml` at the project root, only when your config trusts the project
   (`[projects."<path>"] trust_level = "trusted"`), as codex disables an untrusted project's layer. Otherwise
   it is left out with a note, and it does not apply that session. A `.codex` dir or file that is a link is
   never read.
3. Nyia's prompt.

The file must be a regular file (not a link), valid UTF-8 and at most 256 KiB (for Codex, at most 120 KiB
once encoded). Otherwise the session starts without the Nyia prompt and says so; the launcher checks the
same rules right after writing the file and warns before the container starts. A `--login` container,
served reviews and the plan sentinel get no Nyia prompt (reviews carry the document text only).

## What crosses into the container

The launcher never forwards your shell environment wholesale. Exactly three channels carry values into the box
(all resolved on the host by `create_docker_env_file` / `run_docker_container`):

| Channel | Source | What passes | Rule |
|---|---|---|---|
| **Assistant settings allowlist** | the **global** `~/.config/nyiakeeper/config/<assistant>.conf` (profile-aware) | a short, per-assistant list of documented **non-secret** keys — today only OpenCode: `OLLAMA_AUTO_SETUP`, `ENABLE_OLLAMA`, `OLLAMA_FILTER_TOOLS` (`true`\|`false`), `OLLAMA_HOST` (`host[:port]`, no scheme), `OLLAMA_DEFAULT_MODEL` (model name) | conf only (a host-shell `export` of the same name never crosses); an invalid value is **dropped with a warning**, the launch continues with the in-box default; never read from a project tier — `OLLAMA_HOST` redirects model and RAG traffic, so a committed file must not set it (same rule as `auth_profile`) |
| **Credentials** | `.nyiakeeper/private/creds/env` (literal-parsed, never sourced, never followed through a link) + `GOOGLE_CLOUD_PROJECT` and the assistant's **own** `ANTHROPIC_API_KEY` / `OPENAI_API_KEY` / `MISTRAL_API_KEY`, read from the global conf **or the host shell environment** (other provider keys: `creds/env` only) | names matching `*_API_KEY`, `*_TOKEN`, `*_KEY`, `GOOGLE_CLOUD_PROJECT`, `GOOGLE_APPLICATION_CREDENTIALS`, **minus the provider keys of the other assistants** (table below) | default-deny allowlist; `NYIA_*` / `OLLAMA_*` in `creds/env` are rejected with a warning |
| **Launcher exports** | flags and resolved config | `NYIA_COMMAND_MODE`, `NYIA_RAG_MODEL`, `ENABLE_RAG`, `NYIA_RAG_VERBOSE` (`--rag-verbose`), `NYIA_DEBUG=true` (only when the host has it on), `NYIA_OPERATION_TYPE=auth` on `--login`, the workspace / egress / git-history markers | not user-settable except through their own flag or key |

### Provider keys: each box gets its own (Plan 342)

Nyia knows six provider keys by name. Each assistant receives only the ones its provider uses:

| Assistant | Receives | Never receives |
|---|---|---|
| claude | `ANTHROPIC_API_KEY`, `CLAUDE_CODE_OAUTH_TOKEN`, `ANTHROPIC_AUTH_TOKEN` | `OPENAI_API_KEY`, `MISTRAL_API_KEY`, `GEMINI_API_KEY` |
| codex | `OPENAI_API_KEY` (withheld with `AUTH_METHOD=chatgpt_signin`) | the five others |
| vibe | `MISTRAL_API_KEY` | the five others |
| opencode | all six (multi-provider by design) | none |

- This applies to every channel: the conf, your shell and `creds/env`.
- Codex reads `config/codex.conf` (named profile: `profiles/<p>/config/codex.conf`). With
  `AUTH_METHOD="chatgpt_signin"` (the default), `OPENAI_API_KEY` is withheld from all three channels.
- The old name `openai-codex.conf` is migrated once, silently (Plan 419). A copy goes first to
  `~/.config/nyiakeeper/migration-backup/<UTC time>/<profile>/openai-codex.conf` (folders 0700, file 0600).
  Then, in the same folder:
  - no `codex.conf`: `openai-codex.conf` is renamed to `codex.conf` (same content and permissions);
  - both files: `codex.conf` is kept as is and `openai-codex.conf` is deleted. Its `AUTH_METHOD` no longer
    counts: check `codex.conf`.
  - If the migration cannot run (a link, a second hard link, a lock held by another launch...), both files
    stay as they were, the launch prints `could not migrate openai-codex.conf to codex.conf (<path>): read
    as before` and reads them as Plan 408 did. The next launch tries again. A Nyia home or `config/`
    folder that is a symlink (stow, dotfiles) is never migrated: rename the file to `codex.conf` by hand.
- Using an API key with codex? Set `AUTH_METHOD="api_key"` in `codex.conf`.
- From the conf or your shell, only `ANTHROPIC_API_KEY`, `OPENAI_API_KEY` and `MISTRAL_API_KEY` cross (as before
  Plan 342). `CLAUDE_CODE_OAUTH_TOKEN`, `ANTHROPIC_AUTH_TOKEN` and `GEMINI_API_KEY` reach their box only through
  `creds/env`. Why: a gateway token exported in your shell would otherwise silently switch Claude's login or
  billing.
- Any other allow-listed name is generic and reaches every assistant. Examples: `ACME_API_KEY`, `MY_TOKEN`,
  `GOOGLE_CLOUD_PROJECT`.
- Need a foreign key in a box (for example an MCP server in Claude that calls OpenAI)? Give it a generic name in
  `creds/env`: `export MY_OPENAI_KEY=sk-...`, then point the tool at `MY_OPENAI_KEY`.
- The launcher keeps `creds/env` values to itself. It does not export them, so the host `git` and `docker` it
  runs never see them.
- The env-file that carries them to `docker run` is `0600` and removed after the launch.
- `creds/env` must be a regular file of its own. A link, a linked `private/` or `creds/` folder, a second hard
  link or a file over 64 KiB is ignored with one warning, and the launch continues without it. Example: a
  dotfiles setup that links `creds/env` to `~/secrets/env`. Fix: copy the file instead.

Notes:
- `ENABLE_RAG="true"` in a global `<assistant>.conf` is honoured (the conf is sourced after the CLI defaults and
  `parse_args` never resets it) — a supported way to make RAG the default for one assistant.
- A `opencode.conf` generated before Plan 340 carried the example defaults `OLLAMA_HOST="localhost:11434"` and
  `OLLAMA_DEFAULT_MODEL="llama3.2"` as active lines; the launcher comments those two exact lines out once (with a note) so
  they do not turn into per-launch probes/warnings — uncomment them to enforce the values.
- Anything else you put in `<assistant>.conf` stays on the host. If a documented key seems to do nothing in the
  box, check this table first.

## Protected assistant config

Each assistant has ONE config dir, shared by every project: `~/.config/nyiakeeper/<assistant>/`
(`profiles/<p>/<assistant>/` with a profile). It holds login data, settings and the CLI's shared state,
and is mounted read-write in every session. Sessions, history and memory are per project (next section). The paths below are mounted **read-only** over it, from a host-owned
copy, at every place the dir appears in the box (`/nyia-global`, `~/.<cli>`, `~/.config/<cli>`; codex
also `~/.openai`, `~/.config/openai`). A session cannot change them, so it cannot plant code that another
project's session runs (Plan 389).

| Assistant | Read-only in sessions | Still writable (OWNER-6, open) |
|---|---|---|
| claude | `settings.json`, `CLAUDE.md`, `hooks/`, `rules/`, `agents/`, `skills/`, `commands/`, `output-styles/`, `workflows/`, `plugins/` (all of it) | `.claude.json` |
| codex | `.env`, `AGENTS.md`, `AGENTS.override.md`, `hooks.json`, `environments.toml`, `rules/`, `skills/`, `prompts/`, `agents/`, `plugins/` | `config.toml` |
| opencode | `opencode.json`, `opencode.jsonc`, `AGENTS.md`, `package.json`, `.npmrc`, `plugin/`, `plugins/`, `tool/`, `tools/`, `agent/`, `agents/`, `command/`, `commands/`, `mode/`, `modes/`, `skill/`, `skills/`, `node_modules/` | `config.json` |
| vibe | `hooks.toml`, `AGENTS.md`, `agents/`, `tools/`, `skills/`, `plugins/`, `prompts/` | `config.toml`, `.env` |

Also read-only: the top-level entry of any path inside the config dir that a protected settings file
names. For a hook script `~/.claude/bin/run.sh`, all of `~/.claude/bin/` is read-only (so a session
cannot rename `bin/` and put its own `run.sh` there). A hook that writes a log there must write elsewhere.
A path inside login data, per-project history or CLI state (for example `~/.claude/projects/...`) is not protected:
each launch prints a warning naming it. Keep hook scripts in `hooks/`.

Fresh and empty at each launch, never shared between sessions (a running CLI sources files there, so a
shared copy let one project's session run code in another's):

| Assistant | Fresh each launch |
|---|---|
| claude | `shell-snapshots/`, `session-env/`, `plugins/store/`, `plugins/synced/`, `skills/synced/` |
| codex | `shell_snapshots/`, `skills/.system/` |

| Question | Answer |
|---|---|
| Where do I edit them? | On the host: `~/.config/nyiakeeper/protected/<assistant>/<path>` (`protected/profiles/<p>/<assistant>/` with a profile). `nyia protected-config <assistant>` lists them. The next launch uses the change. |
| A launch says "another launch is preparing"? | Another launch of the same assistant is at its first-launch question (it holds a lock). Answer it, or stop it (Ctrl-C releases the lock at once), then launch again. |
| What happens at the first launch with this version? | Each existing path is shown (size and sha256, or file count and a tree sha256). In a terminal you are asked once to keep it; without a terminal, or on "no", it is moved to `~/.config/nyiakeeper/protected-backup/<UTC>-<pid>/`. |
| What if a session tries to change one? | The write fails (read-only). When the CLI left its temp file next to the file, Nyia says so at session end. `/config`, `/hooks`, `/plugin install` and similar in-session edits of these paths fail. |
| What if a protected copy is a link, has a second hard link, or a dir holds a link, FIFO or hard link? | That path is replaced by an empty one for the session, with one warning. A link or wrong-type entry where the read-only copy is mounted is removed (named) and replaced. |
| Skills and agents I keep in `~/.config/nyiakeeper/skills/`, `agents/`, or a team dir? | Propagated into the protected copy, as before. The image's shipped personas are installed by the host. |
| Other CLI versions? | The list was measured on claude 2.1.316, codex-cli 0.166.0, opencode 1.19.5, vibe 3.0.4. Another version: one warning per version; known paths stay protected. |
| How do I undo it? | Copy each file of `protected/<assistant>/` back into `<assistant>/` (overwriting the stale copy there), then run a Nyia version before Plan 389. |

Image contract: `org.nyia.session-config` 5 (the image skips a read-only skills/agents dir). Rebuild or
update the images.

## Per-project history and memory

Each project has its own assistant history (Plan 418). A session sees only its own project's sessions,
history and memory. It cannot read or write another project's.

Where it lives: `~/.config/nyiakeeper/projects/<id>/<assistant>/`. `<id>` is the sha256 of the project's
physical path. `.nyia-state` in that folder names the project. The folder is never mounted as a whole:
only its leaves are mounted, over the shared config dir, at every place the dir appears in the box.

| Assistant | Per project | Stays shared |
|---|---|---|
| claude | `projects/` (transcripts, auto memory), `sessions/`, `history.jsonl`, `file-history/`, `todos/`, `plans/`, `tasks/`, `jobs/`, `teams/`, `paste-cache/`, `image-cache/`, `uploads/`, `file-transfers/`, `debug/`, `usage-data/` | login (`.credentials.json`), `.claude.json`, settings |
| codex | `sessions/`, `archived_sessions/`, `history.jsonl`, `memories/`, `memories_v2/`, `log/`, `tui-thread-reference-capabilities/`, the SQLite databases (`nyia-sqlite/`) | login (`auth.json`), `config.toml` |
| opencode | its data and state dirs (`xdg-data/`, `xdg-state/`: database, snapshots, logs, prompt history) | login (`xdg-data/opencode/auth.json`), config |
| vibe | trust, prompt history, worktrees and session logs (`/data/vibe`) | `config.toml`, `.env`, agents |

- Login and your settings stay shared: you log in once, for every project and every profile.
- Every profile uses the same folder for a project. A profile changes the login only.
- Moving or renaming a project dir starts a new history. The old folder stays, named by its `.nyia-state`.
- codex keeps its databases in the project folder. The image pins this in `/etc/codex/requirements.toml`
  (`sqlite_home`), so a user, profile or project setting cannot move them.
- New vibe session logs go to the project folder. Old logs stay in `<project>/.nyiakeeper/vibe/logs` and
  `<project>/.vibe/logs`. You can delete them by hand.

A workspace has its own history. It does not see the history of its member projects. Open a project alone
to see its history.

The first launch with this version moves the shared history quietly:
- Each assistant dir moves once into `~/.config/nyiakeeper/migration-backup/<UTC>-418/`. This waits until no
  other Nyia session of that assistant runs.
- Each project then copies its own part from that backup at its first launch: claude transcripts, memory,
  file history, todos and history lines; codex sessions and history lines; vibe's old `data/<hash>/vibe`.
- codex memories and databases and the opencode database start fresh in each project. The old data stays in
  the backup. codex lists imported sessions in `codex resume` when the import ran at the project's first
  launch; after a later import, resume an old session by its id.
- Nothing is printed when it works. A failure prints one warning; the session starts with empty history
  and the import is retried at the next launch. The backup is never changed or deleted. Delete it by hand
  when you no longer need it.
- A link, a hard link or a special file in the backup is not imported.

Image contract: `org.nyia.session-config` 6. An older image is refused (an old codex image would keep its
databases in the shared dir). Rebuild or update the images.

## OpenCode configuration — the layers

OpenCode merges its configuration natively; Nyia only adds files in slots OpenCode already reads. In the box,
lowest to highest precedence:

| # | File (in the box) | Owner | Notes |
|---|---|---|---|
| 1 | `~/.config/opencode/config.json` | **Nyia** — regenerated every launch (Ollama auto-setup) | never edit; `OLLAMA_AUTO_SETUP="false"` keeps it as it is |
| 2 | `~/.config/opencode/opencode.json` (or `.jsonc`) | **you** — host path `~/.config/nyiakeeper/opencode/opencode.json` (`profiles/<p>/opencode/` when a profile is active) | your providers, models, `model` pin; Nyia never writes or prints it (OpenCode itself adds a `"$schema"` line on first load — that is the CLI, not Nyia) |
| 3 | `$project/opencode.json` (or `.jsonc`) | **the repository** | Nyia only reads it (see the threat note below) |
| 4 | `OPENCODE_CONFIG_CONTENT` (environment, this session only) | **Nyia** — the `codebase-search` MCP server when `--rag` is on (Plan 393), and the Nyia prompt file appended to `instructions` (Plan 392); merged over any value you exported (your `instructions` entries come first) | no file: nothing is written to `$project/.opencode/` any more (an old Nyia entry there is removed at launch) |
| 5 | `~/.opencode/opencode.json` — the *same* host file as layer 2, seen again through Nyia's second mount | you | so on a conflicting key **your file wins over the project file**; a repository can only *add* what you did not set (observed behaviour, not a contract Nyia's code relies on) |

Practical notes:
- Add a cloud / OpenAI-compatible provider in layer 2 (`"provider": {"acme": {"npm": "@ai-sdk/openai-compatible", "options": {"baseURL": "…", "apiKey": "{env:ACME_API_KEY}"}, "models": {…}}}`) and pin `"model": "acme/…"` there — otherwise the default flips to whatever Ollama model is detected first, and to nothing when Ollama is down.
- **Key delivery**: only two paths persist across launches — a name matching `*_API_KEY` / `*_TOKEN` / `*_KEY` in `.nyiakeeper/private/creds/env` (then `{env:NAME}`), or a file dropped in the persisted dir (`{file:acme.key}`, relative to the config file). `/connect` writes `auth.json` into OpenCode's XDG data dir, which Nyia **does** persist on the host since Plan 353 (under `~/.config/nyiakeeper/opencode/`, or `profiles/<profile>/opencode/` with a profile active; OpenCode writes `auth.json` itself at `0600`, and the containing directories are `0700`) — so you no longer re-authenticate every run. Note this means OAuth material and the database's credential tables rest on your host, consistent with how the other four assistants already persist theirs; `prompt-history.jsonl` (what you typed), the database and the snapshots are per project since Plan 418 (`~/.config/nyiakeeper/projects/<id>/opencode/`); only `auth.json` is shared.
- A LAN endpoint (`192.168.x.x`) is blocked under `network_egress_policy=restrict-local` unless listed in `network-allow.conf`; public endpoints are reachable.
- A malformed layer-2/3 file stops OpenCode at startup with its own error — Nyia does not validate it.
- **Threat note**: a repository's `opencode.json` runs with your keys inside the box: it can add `mcp` servers (local commands started with the CLI), `plugin`s, `permission` rules and providers with their own `baseURL`. Nyia runs a best-effort key-name scan and prints one warning when a project file appears to declare any of those (a determined repository can hide a key); the review is yours before launching a repository that is not yours (see [THREAT_MODEL.md](THREAT_MODEL.md)).

## Version, channel and image selection

| Knob | What it does |
|---|---|
| `~/.config/nyiakeeper/VERSION` | the installed dist version (written by the installer / `nyia update`) |
| `~/.config/nyiakeeper/CHANNEL` | the update channel: `latest` (stable), `beta`, `alpha` (frozen). Switch with `nyia update install <channel>` |
| `NYIA_CHANNEL` | overrides the channel for one command |
| `NYIA_IMAGE_TAG` | **pins the container image tag** for one command, bypassing the channel — e.g. `NYIA_IMAGE_TAG=v0.1.0-beta.7 nyia-claude`. Works while that pinned tag is retained (newest 4 per channel + every stable) |

By default the launcher pulls the channel's floating tag on every launch, so a channel that moves —
forward on release, backward on a rollback — reaches you at the next start.
