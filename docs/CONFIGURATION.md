# Nyia Keeper Configuration Reference

This document is the single reference for Nyia Keeper's user configuration: how settings are stored,
the scope precedence, how to set them (CLI or by hand), and the convention that decides what is a
`nyia config` key versus a structural file.

## The `nyia config` system

User settings are **registered keys** managed by `nyia config`:

```
nyia config view [assistant]            # effective values + their source
nyia config get <key> [--assistant <name>] [--show-origin]   # the effective value of one setting
nyia config project [assistant] key=value   # write project scope
nyia config global  [assistant] key=value   # write global scope
```

### Registered keys
| Short name | Internal name | Default | Scope | Validation | Notes |
|---|---|---|---|---|---|
| `command_mode` | `NYIA_COMMAND_MODE` | `safe` | any; a project `full` needs approval | `safe`\|`full` | dangerous-value confirm gate for `full` global |
| `rag_model` | `NYIA_RAG_MODEL` | `nomic-embed-text` | any; also per assistant | model string | also settable in `<assistant>.conf` (see "already-both") |
| `team_dir` | `NYIA_TEAM_DIR` | none | global only | absolute path | local folder of shared skills/personas/prompts (you sync it) |
| `workspace_sync` | `NYIA_WORKSPACE_SYNC` | `false` | global only (in a project: `workspace.conf`) | bool | also a `workspace.conf` directive (`sync_branches`, higher precedence) |
| `whatsup_enabled` | `NYIA_WHATSUP_ENABLED` | `false` | any | bool | |
| `whatsup_auto_read` | `NYIA_WHATSUP_AUTO_READ` | `never` | any | `kickoff` \| `never` | |
| `auto_branch` | `NYIA_AUTO_BRANCH` | `false` | any | bool | auto-create a timestamped work branch at launch; the project value wins over the global one. A reviewer or screen container never creates a branch |
| `hide_footprint` | `NYIA_HIDE_FOOTPRINT` | `off` | project only (a global value is ignored) | `off` \| `local` | where Nyia's ignore rules live (per project only: a global value is ignored); `--hide` sets `local` for one launch — see [Hiding Nyia's footprint](#hiding-nyias-footprint-hide_footprint) |
| `output_emoji` | `NYIA_OUTPUT_EMOJI` | `off` | any | `off` \| `on` | Unicode emojis in chat replies, default `off`; an invalid value gives a warning and `off`. ASCII emoticons such as `;)` are always allowed. See [Output style](OUTPUT_STYLE.md) |
| `log_level` | `NYIA_LOG_LEVEL` | `critical` | any, not project shared | `critical` \| `warning` \| `debug` | how much the host launcher prints, default `critical`; each level includes the ones before it. Reads env > project private > project global > global (never project shared); `-v` and `NYIA_DEBUG=true` mean `debug`. An invalid value gives one fixed warning and `critical`. See "Log level" below |
| `language` | `NYIA_LANGUAGE` | `en` | any | language code from a closed table (`nyia config --help` lists it) | chat reply language, default `en`. The user's own message wins for one reply. Case is folded on write (`FR` → `fr`, `pt-br` → `pt-BR`); an invalid value gives a warning and English. Also read from the project-shared tier — see "Language keys" below and [Output style](OUTPUT_STYLE.md#language) |
| `docs_language` | `NYIA_DOCS_LANGUAGE` | follows `language` | any | same table | language of Nyia project files (plans, `decisions.md`, `context.md`, checkpoint notes); unset = follows `language`. Code, comments, commit messages, field names, `Status:` values and headings always stay English |
| `autoreview_max_rounds` | `NYIA_AUTOREVIEW_MAX_ROUNDS` | `3` | any; a project can only lower it | `2` to `8` | review rounds a plan gets from `/nyia-plan-autoreview` IN TOTAL, across runs (counted from its round files), default `3`; the owner grants more with a `decided-by: user` entry `Topic: autoreview budget` (`Decision: grant <n> rounds`). There is no extra round. A project value can only lower it; reads project global > global > default |
| `autoreview_second_opinion_after` | `NYIA_AUTOREVIEW_SECOND_OPINION_AFTER` | the last round | global for `0`; a project can only ask earlier | `0` or `2` to `8` | the round after which autoreview asks a second opinion (a subagent on another model); default: the last round. `0` = off, **global only** (a project `0` is refused by `nyia config project` and ignored at launch). A project value can only ask earlier |
| `codex_sandbox` | `NYIA_CODEX_SANDBOX` | `auto` | global only | `auto` \| `bwrap` \| `apparmor` | **global scope only**: Codex's own sandbox in safe mode — see [Codex on hosts that restrict user namespaces](#codex-on-hosts-that-restrict-user-namespaces-codex_sandbox). Also `--codex-sandbox` for one launch |
| `role` | `NYIA_ROLE` | `dev` | project, project shared, global | role name: lower-case letters, digits and `-`, a letter first, 32 characters at most | the role of the sessions: `dev` (default), `devops`, `sysadmin`, `dba`, `general`, `chief-of-staff` or your own role file. Reads project global > project shared > global > `dev` (the table in "Launch defaults" below); `--role <name>` wins for one launch; an empty value removes the choice. The value only names a file: a project role file needs your approval on each host. A name with no usable file gives one warning and `dev`. See [Roles](ROLES.md) |
| `flavor` | `NYIA_FLAVOR` | none | project, project shared, global | a flavor of `--list-flavors` (python, php, node, ...), `custom`, or `<flavor>-custom`; empty removes it | the image flavor of the sessions, so `nyia-claude` alone does what `nyia-claude --flavor python` does. Reads the same tiers as `role` ("Launch defaults" below); `--flavor <name>` wins for one launch. `nyia config project\|global flavor=<name>`; per-assistant files are not read. A value in a file that is not a flavor name gives one warning and no flavor (the next file is not tried). A launch that takes its flavor from a file prints `Flavor: python (project config)`. `custom` and `<flavor>-custom` select a local image you built; it is never pulled — see "Launch defaults" |
| `screen_model` | `NYIA_SCREEN_MODEL` | the built-in small model | global only, per assistant | a model id or alias (letters, digits, `.` `_` `:` `-`, 64 characters at most), `default`, or empty | **global scope only, per assistant** (`nyia config global claude screen_model=<id>`, `nyia config global codex screen_model=<id>`): the model of the first call of every mesh screen made with that supplier. Empty = the built-in small model (claude `haiku`, codex `gpt-6-luna`); `default` = the account's default model. A project file that names it is ignored with one notice at launch. A value of another shape stops a `--reviewer` launch. A model outside the measured lists is used, and its verdicts are marked `calibrated=0` in `nyia mesh why` |
| `network_egress_policy` | `NYIA_NETWORK_EGRESS_POLICY` | `off` | any; a project value that lowers `restrict-local` needs approval | `off` \| `restrict-local` | LAN egress restriction of the container, Linux only; default `off`. Any other value in the project or global `nyia.conf` stops the launch. A project value that lowers your global `restrict-local` needs your approval (see "Project values that weaken a session") |
| `git_history_cutoff` | `NYIA_GIT_HISTORY_CUTOFF` | none (full history) | any; a project value that widens needs approval | a date `YYYY-MM-DD` or a tag (never a commit SHA) | limits the git history the assistant sees; unset = full history. Reviewed with `nyia git-history` |
| `addons_enabled` | `NYIA_ADDONS_ENABLED` | `false` | any; a project `true` needs approval | `true` \| `false` | host add-ons usable, default `false`; a project value needs your approval |
| `audit_log` | `NYIA_AUDIT_LOG` | `on` | global only | `on` \| `off` | record host events in the sealed audit log, default `on`; **global scope only**, a project file cannot switch it off — see [Audit log](AUDIT_LOG.md). `--require-audit` refuses a launch when the audit is not ready |
| `opencode_default_models` | `NYIA_OPENCODE_DEFAULT_MODELS` | `false` | any; a project can set it, like any project setting | `true` \| `false` | `nyia-opencodev2` keeps OpenCode's own hosted free models (prompts may go to opencode.ai), default `false`; see [Which models a session gets](#which-models-a-session-gets) |
| `auth_profile` | `NYIA_AUTH_PROFILE` | `default` | global only | profile-name slug | **global scope only**; selects the active profile — a separate account; content is inherited from your default unless the profile is a persona — see [Profiles](PROFILES.md). Also settable per-command with `--profile <name>` |

**Host-only, hand-edited:** `NYIA_EXCLUSIONS_DEEP_SCAN=true` in the global `~/.config/nyiakeeper/config/nyia.conf` makes every launch also search inside dependency directories for exclusions (see [Mount Exclusions](MOUNT_EXCLUSIONS.md), "Deep scan"). It is not a `nyia config` key and no project tier is read for it: a session can write the project files.

An assistant name is accepted only for `command_mode`, `rag_model`, `screen_model` and `codex_sandbox`
(`codex`): no launch reads another key from an assistant file, so the write is refused. One `key=value` per
command. `nyia --path <dir> config project|view|get` works on that project. The assistant files Nyia ships
leave `rag_model` unset; if an older one of yours sets it, `nyia config global rag_model=...` names that file.

### Scope precedence (highest → lowest)
1. CLI flag / env
2. Project **private** — `.nyiakeeper/private/config/nyia.conf` *(hand-edit only)*
3. Project **global** — `.nyiakeeper/nyia.conf` *(written by `nyia config project`)*
4. Project **shared** — `.nyiakeeper/shared/config/nyia.conf` *(hand-edit only; committed downstream)*
5. Global + assistant — `~/.config/nyiakeeper/config/<assistant>.conf`
6. Global — `~/.config/nyiakeeper/config/nyia.conf` *(written by `nyia config global`)*

Each key reads only the tiers it supports. `network_egress_policy` reads only the project global and global files; a `restrict-local` in another file stops the launch and says where to put it. `command_mode` and `rag_model` read all of them. `role` and `flavor` read project global > project shared > global ("Launch defaults" below). Most other scoped
keys (`output_emoji`, `auto_branch`, `whatsup_*`, ...) read project global > global > default.
`log_level` reads env > project private > project global > global > default (never project shared).

**Language keys** (`language`, `docs_language`): project private > project global > project shared >
global > default `en`. The project shared file is the team's committed setting, for example
`NYIA_DOCS_LANGUAGE="en"` so shared plans stay in one language while each member chats in theirs. The three
project files are untrusted: the value only selects a row of the table, and the prompt gets the table's fixed
English name, never the value itself.

(The former team tier — `$NYIA_TEAM_DIR/config/` — was removed: a team directory carries skills,
personas and prompt overlays, never config values.)

### Launch defaults (`flavor`, `role`)

A project carries its usual launch choices, so a short command does what a long one did. Two keys
work this way today. Each reads three `nyia.conf` files, and a flag typed on the command line always wins:

| Order | Where | `role` | `flavor` |
|---|---|---|---|
| 1 | the flag | `--role <name>` | `--flavor <name>` |
| 2 | project config `.nyiakeeper/nyia.conf` (yours: git ignores it) | `role=` | `flavor=` |
| 3 | project shared config `.nyiakeeper/shared/config/nyia.conf` (committed: the team's value) | `role=` | `flavor=` |
| 4 | global config `~/.config/nyiakeeper/config/nyia.conf` | `role=` | `flavor=` |
| 5 | nothing set | `dev` | no flavor |

- With no key set and no shared file, a launch is exactly what it was before. One exception, by design: a
  typed custom selector (`--flavor custom`, `--flavor <flavor>-custom`) starts its containers with
  `--pull=never` (below), also with no key set.
- The shared file is hand-edited, like every key there (`nyia config` writes the project and global files).
  It gives a role **name** only: the role file is looked up as before (project file, approved on each host,
  then global file, then built-in), and a project role file is not committed, so a shared name suits the
  built-in roles and a role file each teammate has. A name with no usable file gives one warning and `dev`.
- A value read from a file is untrusted text. For `flavor` it must be 1 to 64 characters: lower-case ASCII
  letters, digits and `-`, a letter or digit first, and then a flavor of `--list-flavors` or a custom selector.
  Otherwise there is one warning that names the file's scope (never the value) and **no flavor** for that
  launch. The value of one file is never replaced by the next file's. `flavor` is **not** read from
  `<assistant>.conf`, from the private config file, or from the environment.
- Not applied: with `--image`, and in a `--reviewer` peer (its flavor is `--reviewer-flavor`).
- It is applied before the command line is checked, so `--build`, `--build-custom-image`, `--login` and
  `--status` see the configured flavor like a typed one. `--status` shows the image it selects and prints no
  `Flavor:` line.
- The flavor key needs no approval: a flavor only changes which tools the image holds; mounts and policy stay.
  A session can still write it into the project file, and a teammate can commit it, so the launch prints the
  source: `Flavor: python (project shared config)`. `role` prints `Role: devops (built-in, project shared
  config)` when its name came from the shared file.
- `nyia config view` shows both keys with the source.

**Custom selectors are local only.** A custom selector (`custom`, `<flavor>-custom`), typed or from the
config, names an image **you** built (`--build-custom-image`) under a fixed `nyiakeeper/<assistant>...-custom`
name. Every container Nyia creates from that image (the session, `--shell`, `--login`, the helper
checks, and a `--reviewer` screen or peer whose own flavor is a custom selector) carries `--pull=never`: a
tag that vanished makes the run fail; it is never fetched from a registry. A reviewer that runs its
official image is unchanged. A configured selector behaves exactly like the typed one (same image name, same
check that the image exists, same errors and hints). Official flavors are pulled on first use, as before.

### Log level (`log_level`)

How much the **host launcher** prints. It does not change what the launcher decides, only what it
shows. The host forwards the effective level to the container as `NYIA_LOG_LEVEL`, and the
container's start-up lines follow it: the Git Status block (printed once), the work-branch lines and the
`[SKILLS]`/`[AGENTS]` notices appear at `debug` only. Errors and warnings in the container are unchanged.
Hooks and MCP servers are not covered yet.

| Level | Prints |
|---|---|
| `critical` (default) | errors that stop a launch or command, security notices (hidden or unreadable exclusions, trust notices, refusals, `command_mode=full` and egress warnings), and the invalid-value warning |
| `warning` | also deprecations, fallbacks and skipped optional features that were moved to this level |
| `debug` | also progress and diagnostics (everything `--verbose` shows) |

Each level includes the ones before it. Errors and security notices are never hidden at any level.

Order, highest first: `--verbose`/`-v` (= `debug`) and `NYIA_DEBUG=true` (= `debug`, the same rung), env
`NYIA_LOG_LEVEL`, project private, project global, global, default `critical`. The project **shared** file is
never read for this key: it is committed, and a teammate or a repo could lower the level and bury your
warnings. `-v` and `NYIA_DEBUG=true` also switch on the diagnostics printed before the project trust gate; a
`log_level` from a project or global file applies after the trust gate. `NYIA_DEBUG=true` together with
`NYIA_LOG_LEVEL=critical` gives `debug`; the container still gets `NYIA_DEBUG` only when it is `true`, exactly
as before, and always gets `NYIA_LOG_LEVEL` set to one of the three names.

An invalid value (in a file or in `NYIA_LOG_LEVEL`) gives `critical` and one fixed warning that never repeats
the value. An empty `NYIA_LOG_LEVEL` counts as unset. `nyia config project|global log_level=<bad>` is
refused.

**Phase 1 boundary.** Only some launcher messages follow the level so far. Examples: the warning "Config
directory missing, creating: ..." appears at `warning` and `debug`; the image-selection line "Image selection:
Using ..." and the auto-initialized-exclusions line appear at `debug` only, and only when debug comes from
`-v`, `NYIA_DEBUG=true` or `NYIA_LOG_LEVEL=debug`: they print before the config files are read, so
`log_level=debug` in a file does not show them. The launch progress lines (image found,
project, branch, image, project hash, config dir, user, "Starting interactive session", the launch id and
audit path, the reviewer and screen progress, the `Codex sandbox:` line unless auto chose `apparmor`) to
`debug`. Every other (legacy) message still prints at every level until it is moved. `nyia config list` shows the effective level and its source.

### Codex on hosts that restrict user namespaces (`codex_sandbox`)

Recent Ubuntu (24.04 and later) sets `kernel.apparmor_restrict_unprivileged_userns=1`. Codex's own
sandbox (bubblewrap) then cannot start inside Docker, so in **safe mode Codex runs no command at all**. Nyia
says so with a red line when the session starts and again when it ends, each with the two fixes.

| Value | What the codex container gets |
|---|---|
| `auto` (default) | `apparmor` when Nyia's profile is loaded; otherwise `bwrap` |
| `bwrap` | `seccomp=unconfined` only. Codex's sandbox then works only on a host where Docker does not use AppArmor: Docker's own profile forbids the mounts it needs, also when the setting above is `0` |
| `apparmor` | also `--security-opt apparmor=nyia-codex-userns`. The launch stops, with the exact `sudo` lines, when the profile is not loaded |

Fix once (needs root; Nyia never runs `sudo` for you). `nyia-codex --check-requirements` prints these two
lines with the exact path of your install, without launching anything:

```bash
sudo cp -n ~/.local/docker/codex/apparmor/nyia-codex-userns /etc/apparmor.d/nyia-codex-userns
echo '<sha256 printed by Nyia>  /etc/apparmor.d/nyia-codex-userns' | sha256sum -c && sudo apparmor_parser -r /etc/apparmor.d/nyia-codex-userns
```

Line 1 copies the profile into `/etc/apparmor.d/`, which the system loads at every boot, and never overwrites a
file already there. Line 2 loads it now, and only when the copy in `/etc/apparmor.d/` has the sha256 of Nyia's
profile (Nyia stores it, and refuses to print line 1 when its own file was modified). If line 2 reports
`FAILED`, the file in `/etc/apparmor.d/` is not Nyia's profile: remove or replace it yourself. A profile loaded
with `apparmor_parser -r` from another path is gone after a reboot. In a dev checkout, Nyia adds a line: the file
is in your checkout, which AI sessions can edit, so check `git diff` and `git log` on it first. With the profile loaded, `auto` picks it up by itself and the launch says
`Codex sandbox: apparmor (source: default, auto: Nyia's AppArmor profile is loaded)`.

Tiers: `--codex-sandbox` > `NYIA_CODEX_SANDBOX` in the launch environment > global `codex.conf` > global
`nyia.conf` > `auto`. A **project** value is ignored with one notice (and `nyia config project` refuses it): a
repository must not loosen Codex's inner layer. Full mode (`command_mode=full`, `--yolo`) is not affected:
the key does nothing there.

**One setting for every codex container of a launch**. The session, a codex `--reviewer` and the
codex screens (the locked containers that judge a plan or a review, see [AUTOREVIEW.md](AUTOREVIEW.md)) all resolve the
strategy from the same inputs, in the order above. `--codex-sandbox` is passed on to each of them, also when the
main assistant is Claude and codex is only a reviewer.

**The requirements check knows this**. Before anything touches Docker, the launch checks whether codex
will be able to use its sandbox, and `--check-requirements` shows the result. The check runs only when codex is
in the launch (the main assistant, or a `--reviewer`), and only when codex needs its sandbox:

- A codex screen needs it in every command mode, so a `--reviewer` launch with codex in it (main or reviewer) is
  always checked.
- A plain codex session (no reviewer) needs it unless the command mode is `full`. A codex session in `full`
  mode with no reviewer is never checked: codex then runs without its own sandbox.

The outcomes, in the order the check decides them:

- `codex_sandbox=apparmor` asked for, and the profile is not loaded: **FAIL**. Docker would refuse the container.
  The text gives the load command.
- `codex_sandbox=apparmor` asked for, and Nyia cannot read which profiles are loaded (no readable AppArmor
  interface): a warning, with how to check by hand (`sudo aa-status`).
- The strategy is `apparmor` with the profile loaded, or nothing known on the host blocks the sandbox (user
  namespaces are not restricted and Docker's own AppArmor profile `docker-default` is not loaded): OK.
  `--check-requirements` prints one line that names the strategy and why it works.
- Nyia cannot read `kernel.apparmor_restrict_unprivileged_userns` as 0 or 1: a warning. The screen or the session
  finds out when it starts.
- The host blocks the sandbox (it restricts user namespaces, or `docker-default` is loaded, whatever the setting
  above says) and the strategy is `bwrap` (the profile is not loaded under `auto`, or
  `bwrap` was asked for): **FAIL** for a launch with a codex screen, before any container starts. The text gives
  the fix for your case (load the profile; change the setting; or check by hand). For a plain codex session it is
  one warning only: the session starts as before, and codex runs no command.

A FAIL stops the launch; `--skip-checks` skips this check like every other one. The later guards stay: the red
lines of a codex session, the "text-only" line of a codex reviewer, and a codex screen's own refusal when it
cannot prove its sandbox.

#### What loading the profile changes on your host

AppArmor is the Linux security module that Ubuntu uses to confine programs. Loading Nyia's profile
`nyia-codex-userns` changes the following.

- **What it allows, first.** The processes of a container started with this profile may create user namespaces.
  A user namespace is a kernel feature that gives a process its own list of user ids and its own set of
  privileges inside it. Codex's sandbox (bubblewrap) needs one.
- **What it allows, second: the mount rule.** Docker's default profile denies every mount (`deny mount`). Nyia's
  profile allows `mount` and `pivot_root`. What still applies: a mount needs the capability CAP_SYS_ADMIN (a
  capability is one piece of root's power), and Docker does not give it to the container. So a process in the
  container's own user namespace still cannot mount anything, also as user 0 (measured:
  `mount: /mnt: permission denied`). Any process of the container can create a NEW user namespace, and inside
  it that process holds the capability: that is what codex's sandbox does.
- **What such a new namespace can mount: measured** (on the test VM: Ubuntu 26.04, kernel 7.0,
  Docker 29.1.3, the profile loaded). Measured in two codex containers that Nyia started under
  `restrict-local`: a codex plan screen (all capabilities dropped, read-only root, `no-new-privileges`) and a
  codex reviewer (Docker's default capabilities, writable root). Both run without the seccomp filter and with
  `nyia-codex-userns`; the probe ran as the container's user 1000. The results were the same in both:
  - a memory file system (tmpfs) mount in the container's own namespaces fails: `must be superuser to use
    mount`; as user 0 in the screen it fails too (`permission denied`);
  - the same mount works inside a new user namespace created together with a new mount namespace
    (`unshare --user --map-root-user --mount`);
  - that mount is not seen from the container's own mount namespace. In `/proc/self/mountinfo` the new
    mount carries no `shared` or `master` tag (private) in the new namespace, in both containers. Seen
    from the container's own namespace, `/tmp` is a private mount in the plan screen; in the reviewer
    `/tmp` is not a separate mount (it is part of the root file system);
  - a disk cannot be mounted there: the container has no block device and no loop device; an ext4 disk
    image made in `/tmp` fails with `mount -o loop` and with `mount -t ext4` (`mount failed: Operation
    not permitted`), and creating a block device node fails (`Operation not permitted`).
- **For which containers.** Any container started with the profile name `nyia-codex-userns`. Nyia attaches it
  only to codex containers: the codex session, a codex reviewer, and the codex screens.
- **What it opens again.** For those containers, the part of the kernel that the Ubuntu setting
  `kernel.apparmor_restrict_unprivileged_userns=1` closes: the code paths that an unprivileged user namespace can
  reach. A kernel bug in those paths could be reached from a codex container.
- **What it does not change.** Containers that do not ask for this profile by name are not affected, and the
  programs of your host are not affected. The Ubuntu setting stays on.
- **Seccomp.** Codex containers that use codex's sandbox (a session not in `full` mode, a codex reviewer, the codex
  screens) run without Docker's default seccomp filter (the list of system calls a container may use), with or
  without the profile; so does a codex debug shell (`--shell`), in every mode. A codex session in `full` mode keeps
  Docker's filter. This is true: codex's sandbox needs those calls.
- **How long it lasts.** A profile loaded with `apparmor_parser -r` from another path stays until the next reboot;
  the two lines above copy it to `/etc/apparmor.d/` first, so it is loaded at every boot. To remove it now: `sudo apparmor_parser -R <the same file>`; and delete the
  copy in `/etc/apparmor.d/` if you made one.

### Project values that weaken a session need your approval

A session can write every file of its project. So a project value that gives the NEXT session more is
used only when you approved it on this host. These values are "widening":

| Key | Widening project value |
|-----|------------------------|
| `command_mode` | `full` when your host value (CLI flag, then global) is `safe` |
| `network_egress_policy` | `off` (or an invalid value) when your global value is `restrict-local` |
| `git_history_cutoff` | an older date than your global one; a tag when your global value is set |
| `addons_enabled` | `true` when your host value is not `true` |
| `network-allow.conf` (project, private) | every entry your global list does not have |

At launch, in a terminal, Nyia lists every widening value of the file and asks once. "y" records the
approval (a trust record over the file's bytes, outside the project). "n", or no terminal: the host
value applies, with one notice line. A narrowing or neutral value (for example a project `safe`, or
`rag_model`) is used as before, with no question.

**Narrow-only keys**: `autoreview_max_rounds` and `autoreview_second_opinion_after`. A project
value is used only when it is lower than your global one (fewer rounds, an earlier second opinion); a higher
value, a project `after=0`, or an invalid value is ignored with a warning. They never widen, so they never
ask. Launch never fails on them. The session gets the resolved values as environment variables and never
reads a config file for them.

- One approval covers one file: approving `.nyiakeeper/nyia.conf` never approves `shared/config/nyia.conf`.
- A refused winning tier gives the host value, never a lower project tier. `nyia config view` shows
  `(project value not approved)`.
- A change of the file asks again. So does a host change that makes a value newly widening.
- `nyia config project ...` records your own change, but only when the file was approved (or had nothing
  widening) before the write. A value planted by a session stays unapproved.
- **A protection that disappears asks too.** When the project itself sets `network_egress_policy=restrict-local`
  or `command_mode=safe`, the host remembers it at launch. If that line is later gone or changed, and your global
  value is weaker, the next launch asks. "n", or no terminal: no launch. A change you make with
  `nyia config project ...` never asks; one you make in an editor asks once. A project that was never launched
  with the line has nothing to compare with.
- With `--reviewer`, every question is asked in your terminal before any reviewer starts.
- A git cutoff tag is checked at the commit it names when you approve it. If the tag moves, Nyia asks
  again; if it moves during a launch, the launch stops.

## Model and effort per assistant

Nyia sets no main model or effort for any assistant, and builds no option for it. The knob is the CLI's own.
"seen" means the name is a string in the installed binary, not that its effect was run.

| Assistant | Main model | Effort | Subagent model | State |
|---|---|---|---|---|
| Claude | `--model` | `--effort low\|medium\|high\|xhigh\|max`, `effortLevel`, `CLAUDE_CODE_EFFORT_LEVEL` | `model` per Agent call; `CLAUDE_CODE_SUBAGENT_MODEL` (leave unset: may override a floor) | seen in claude 2.1.332; effect not run |
| Codex | `-m, --model` (seen in codex 0.171.0 `--help`) | `model_reasoning_effort` in `config.toml` | `spawn_agent` `model` | flag verified; `spawn_agent` measured on 0.179.0; effort key UNVERIFIED |
| OpenCode | `-m provider/model` on `run` (opencode 1.19.6 `--help`); `model` in `opencode.json` (Nyia writes one) | none known | none in `task`; agent file `model: provider/model` (parse verified, 1.19.6) | flag and field verified; effect not run |
| Vibe | `active_model` in `config.toml`, `--model <alias>` | none known | `active_model` in an agent file, none per call | measured on 3.2.7 |

The shipped personas and their model lines are in [assistant-agents-matrix.md](assistant-agents-matrix.md).
The mesh reviewer runs at its CLI's default: see [AUTOREVIEW.md](AUTOREVIEW.md).

## Hiding Nyia's footprint (`hide_footprint`)

Nyia keeps its files out of git with ignore rules. `hide_footprint` decides **where** those rules live:

| Value | `.nyiakeeper/` + assistant dirs (`.claude/`, `.codex/`, `.opencode/`, `.vibe/`) |
|---|---|
| `off` (default) | one marked block in the project's **tracked** `.gitignore` |
| `local` | `.git/info/exclude` (this clone only); Nyia's rules are removed from `.gitignore` |

`global` is refused when written. A `global` already in a project file still behaves as `local`.

Nyia no longer puts a prompt file (`CLAUDE.md`, `AGENTS.md`, ...) at the project root, so there is no
prompt rule any more (see [How each CLI gets the Nyia prompt](#how-each-cli-gets-the-nyia-prompt)).

```
nyia config project hide_footprint=local    # this project
nyia-claude --hide                          # this launch only (wins over config)
```

`hide_footprint` is per project only: `nyia config global hide_footprint=...` is refused. A value that is
already in the global config is ignored, and each launch says so with one warning line. Precedence is the
CLI flag, then the project. Setting the key prints a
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

> `nyia config get <key>` prints the effective value of one setting: one line, the value only (add
> `--show-origin` for `<value><TAB><level><TAB><file>`; a default shows `default` and `-`). Without
> `--assistant <name>` no assistant level applies. `nyia config get home|config|data` print the three
> paths. `nyia config view` shows every key, the file that won, and why a project value was not used.

These files are fully hand-editable and honored on read. **Caveats:**
- **Use the internal `NYIA_*` name**, not the short name. A line like `command_mode=full` is **silently
  ignored** (the safe parser only accepts allow-listed `NYIA_*` keys).
- The CLI writes only **project** and **global** scopes. **private / shared / team are hand-edit-only.**
- **Hand-edits skip validation.** `nyia config project|global` validates; editing the file by hand does not — an
  invalid value may be silently corrected (e.g. `command_mode` falls back to `safe`) or, for keys without
  resolver-side validation, used as-is. You own value-correctness when hand-editing.

## Files you edit by hand

Not everything is a `nyia config` key. These files are plain text; you create and edit them yourself.
`~` is your home directory; `.nyiakeeper/` is in the project root.

| What it controls | File | Described in |
|------------------|------|--------------|
| Files hidden from the assistants | `.nyiakeeper/exclusions.conf` | [Mount exclusions](MOUNT_EXCLUSIONS.md) |
| The repositories of a workspace | `.nyiakeeper/workspace.conf` (`nyia workspace init` writes a template) | [Workspace](WORKSPACE.md) |
| Network addresses a restricted container may reach | `~/.config/nyiakeeper/config/network-allow.conf`, `.nyiakeeper/network-allow.conf`, `.nyiakeeper/private/network-allow.conf` | [Network egress](NETWORK_EGRESS.md) |
| Skills an unattended run may start | `~/.config/nyiakeeper/run-skills.conf` | The automate contract (not part of these pages) |
| Your own Docker image layers | `~/.config/nyiakeeper/<assistant>/overlay/Dockerfile`, `.nyiakeeper/<assistant>/overlay/Dockerfile` | [Flavors and overlays](USER_GUIDE_FLAVORS_OVERLAYS.md) |
| Settings the CLI does not write | `.nyiakeeper/private/config/nyia.conf`, `.nyiakeeper/shared/config/nyia.conf` | "Scope precedence" above |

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
reads a file in, so the prompt reached the model twice. Older releases wrote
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

### Provider keys: each box gets its own

Nyia knows six provider keys by name. Each assistant receives only the ones its provider uses:

| Assistant | Receives | Never receives |
|---|---|---|
| claude | `ANTHROPIC_API_KEY`, `CLAUDE_CODE_OAUTH_TOKEN`, `ANTHROPIC_AUTH_TOKEN` | `OPENAI_API_KEY`, `MISTRAL_API_KEY`, `GEMINI_API_KEY` |
| codex | `OPENAI_API_KEY` (withheld with `AUTH_METHOD=chatgpt_signin`) | the five others |
| vibe | `MISTRAL_API_KEY` | the five others |
| opencode | all six (multi-provider by design) | none |
| opencodev2 | all six (multi-provider by design) | none |

- This applies to every channel: the conf, your shell and `creds/env`.
- Codex reads `config/codex.conf` (named profile: `profiles/<p>/config/codex.conf`). With
  `AUTH_METHOD="chatgpt_signin"` (the default), `OPENAI_API_KEY` is withheld from all three channels.
- The old name `openai-codex.conf` is migrated once, silently. A copy goes first to
  `~/.config/nyiakeeper/migration-backup/<UTC time>/<profile>/openai-codex.conf` (folders 0700, file 0600).
  Then, in the same folder:
  - no `codex.conf`: `openai-codex.conf` is renamed to `codex.conf` (same content and permissions);
  - both files: `codex.conf` is kept as is and `openai-codex.conf` is deleted. Its `AUTH_METHOD` no longer
    counts: check `codex.conf`.
  - If the migration cannot run (a link, a second hard link, a lock held by another launch...), both files
    stay as they were, the launch prints `could not migrate openai-codex.conf to codex.conf (<path>): read
    as before` and reads them as before. The next launch tries again. A Nyia home or `config/`
    folder that is a symlink (stow, dotfiles) is never migrated: rename the file to `codex.conf` by hand.
- Using an API key with codex? Set `AUTH_METHOD="api_key"` in `codex.conf`.
- From the conf or your shell, only `ANTHROPIC_API_KEY`, `OPENAI_API_KEY` and `MISTRAL_API_KEY` cross (as before).
  `CLAUDE_CODE_OAUTH_TOKEN`, `ANTHROPIC_AUTH_TOKEN` and `GEMINI_API_KEY` reach their box only through
  `creds/env`. Why: a gateway token exported in your shell would otherwise silently switch Claude's login or
  billing.
- Any other allow-listed name is generic and reaches every assistant. Examples: `ACME_API_KEY`, `MY_TOKEN`,
  `GOOGLE_CLOUD_PROJECT`.
- Need a foreign key in a box (for example an MCP server in Claude that calls OpenAI)? Give it a generic name in
  `creds/env`: `export MY_OPENAI_KEY=sk-...`, then point the tool at `MY_OPENAI_KEY`.
- One `export NAME=value` per line. A quoted value ends at its closing quote, an unquoted one at the first
  blank (a `#` with no blank before it stays part of the value). Only a `# comment` may follow; other text,
  or a credential name without `export`, gives a warning that names the variable.
- The launcher keeps `creds/env` values to itself. It does not export them, so the host `git` and `docker` it
  runs never see them.
- The env-file that carries them to `docker run` is `0600` and removed after the launch.
- `creds/env` must be a regular file of its own. A link, a linked `private/` or `creds/` folder, a second hard
  link or a file over 64 KiB is ignored with one warning, and the launch continues without it. Example: a
  dotfiles setup that links `creds/env` to `~/secrets/env`. Fix: copy the file instead.

Notes:
- `ENABLE_RAG="true"` in a global `<assistant>.conf` is honoured (the conf is sourced after the CLI defaults and
  `parse_args` never resets it) — a supported way to make RAG the default for one assistant.
- A `opencode.conf` generated by an early release carried the example defaults `OLLAMA_HOST="localhost:11434"` and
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
project's session runs.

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
| How do I undo it? | Copy each file of `protected/<assistant>/` back into `<assistant>/` (overwriting the stale copy there), then run an older Nyia version (before protected config). |

Image contract: `org.nyia.session-config` 5 (the image skips a read-only skills/agents dir). Rebuild or
update the images.

## Per-project history and memory

Each project has its own assistant history. A session sees only its own project's sessions,
history and memory. It cannot read or write another project's.

Where it lives: `~/.config/nyiakeeper/projects/<id>/<assistant>/`. `<id>` is the sha256 of the project's
physical path. `.nyia-state` in that folder names the project. The folder is never mounted as a whole:
only its leaves are mounted, over the shared config dir, at every place the dir appears in the box.

| Assistant | Per project | Stays shared |
|---|---|---|
| claude | `projects/` (transcripts, auto memory), `sessions/`, `history.jsonl`, `file-history/`, `todos/`, `plans/`, `tasks/`, `jobs/`, `teams/`, `paste-cache/`, `image-cache/`, `uploads/`, `file-transfers/`, `debug/`, `usage-data/` | login (`.credentials.json`), `.claude.json`, settings |
| codex | `sessions/`, `archived_sessions/`, `history.jsonl`, `memories/`, `memories_v2/`, `log/`, `tui-thread-reference-capabilities/`, the SQLite databases (`nyia-sqlite/`) | login (`auth.json`), `config.toml` |
| opencode | its data and state dirs (`xdg-data/`, `xdg-state/`: database, snapshots, logs, prompt history) | login (`xdg-data/opencode/auth.json`), config |
| opencodev2 | its data and state dirs (`xdg-data/`, `xdg-state/`) | login (`credentials.json`), config |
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

## OpenCode configuration — the layers {#opencode-layers}

OpenCode merges its configuration natively; Nyia only adds files in slots OpenCode already reads. In the box,
lowest to highest precedence:

| # | File (in the box) | Owner | Notes |
|---|---|---|---|
| 1 | `~/.config/opencode/config.json` | **Nyia** — regenerated every launch (Ollama auto-setup) | never edit; `OLLAMA_AUTO_SETUP="false"` keeps it as it is |
| 2 | `~/.config/opencode/opencode.json` (or `.jsonc`) | **you** — host path `~/.config/nyiakeeper/opencode/opencode.json` (`profiles/<p>/opencode/` when a profile is active) | your providers, models, `model` pin; Nyia never writes or prints it (OpenCode itself adds a `"$schema"` line on first load — that is the CLI, not Nyia) |
| 3 | `$project/opencode.json` (or `.jsonc`) | **the repository** | Nyia only reads it (see the threat note below) |
| 4 | `OPENCODE_CONFIG_CONTENT` (environment, this session only) | **Nyia** — the `codebase-search` MCP server when `--rag` is on, and the Nyia prompt file appended to `instructions`; merged over any value you exported (your `instructions` entries come first) | no file: nothing is written to `$project/.opencode/` any more (an old Nyia entry there is removed at launch) |
| 5 | `~/.opencode/opencode.json` — the *same* host file as layer 2, seen again through Nyia's second mount | you | so on a conflicting key **your file wins over the project file**; a repository can only *add* what you did not set (observed behaviour, not a contract Nyia's code relies on) |

Practical notes:
- Add a cloud / OpenAI-compatible provider in layer 2 (`"provider": {"acme": {"npm": "@ai-sdk/openai-compatible", "options": {"baseURL": "…", "apiKey": "{env:ACME_API_KEY}"}, "models": {…}}}`) and pin `"model": "acme/…"` there — otherwise the default flips to whatever Ollama model is detected first, and to nothing when Ollama is down.
- **Key delivery**: only two paths persist across launches — a name matching `*_API_KEY` / `*_TOKEN` / `*_KEY` in `.nyiakeeper/private/creds/env` (then `{env:NAME}`), or a file dropped in the persisted dir (`{file:acme.key}`, relative to the config file). `/connect` writes `auth.json` into OpenCode's XDG data dir, which Nyia **does** persist on the host since an earlier release (under `~/.config/nyiakeeper/opencode/`, or `profiles/<profile>/opencode/` with a profile active; OpenCode writes `auth.json` itself at `0600`, and the containing directories are `0700`) — so you no longer re-authenticate every run. Note this means OAuth material and the database's credential tables rest on your host, consistent with how the other four assistants already persist theirs; `prompt-history.jsonl` (what you typed), the database and the snapshots are per project (`~/.config/nyiakeeper/projects/<id>/opencode/`); only `auth.json` is shared.
- A LAN endpoint (`192.168.x.x`) is blocked under `network_egress_policy=restrict-local` unless listed in `network-allow.conf`; public endpoints are reachable.
- A malformed layer-2/3 file stops OpenCode at startup with its own error — Nyia does not validate it.
- **Threat note**: a repository's `opencode.json` runs with your keys inside the box: it can add `mcp` servers (local commands started with the CLI), `plugin`s, `permission` rules and providers with their own `baseURL`. Nyia runs a best-effort key-name scan and prints one warning when a project file appears to declare any of those (a determined repository can hide a key); the review is yours before launching a repository that is not yours (see [THREAT_MODEL.md](THREAT_MODEL.md)).

## OpenCode V2 (`nyia-opencodev2`)

OpenCode 2.x is a separate assistant beside OpenCode V1, with its own image, config dir
(`~/.config/nyiakeeper/opencodev2/`) and per-project state. It is part of the release: the
image is pulled on first launch, or built from a checkout with `bin/nyia-opencodev2 --build`.

### Which models a session gets

By default a session gets the local Ollama models Nyia detects, plus whatever you configured or logged in
to yourself (your `model` and providers in your global `opencode.json` win). The hosted free models of
opencode.ai are off: with no provider configured, V2 would send your prompts there by itself, so Nyia adds
`"opencode"` to `disabled_providers` at every launch. That is a default: `disabled_providers` lists are
merged across layers, but a project's own OpenCode configuration (for example `enabled_providers` in its
`opencode.json`) wins over it, as any project-level configuration does. Keeping the hosted provider off in
a project that sets this is your responsibility.

Three ways to keep OpenCode's own hosted models for a session:

- `nyia-opencodev2 --default-models`: this launch only.
- `opencode_default_models=true`: in your global config (`nyia config global opencode_default_models=true`),
  or for one project (a project can set it, like any project setting; a project value, true or false,
  wins over your global value; only the flag wins over it).
- In your own global file `~/.config/nyiakeeper/protected/opencodev2/opencode.json` (or `.jsonc`, plain JSON;
  edit it on the host, the next launch uses it; `nyia protected-config opencodev2` lists the protected files;
  with a profile the file is under `protected/profiles/<p>/opencodev2/`): a
  `disabled_providers` list without `"opencode"`, for example `[]`. The copy in `~/.config/nyiakeeper/opencodev2/`
  has no effect once Nyia has made the protected one. With both files present, or a file that
  does not parse, it is ignored.

Each launch that leaves them on says that prompts may go to opencode.ai, and which level turned them on (the flag, the project or your config). Nyia never removes an entry of
your own `disabled_providers`: if your global file lists `"opencode"`, the hosted models stay off, and the
launch says so. `--web` always keeps them off; `--default-models` is refused with it.

**One login for all projects.** V2 keeps logins in each project's database, next to its sessions. Nyia
keeps one copy in `~/.config/nyiakeeper/opencodev2/credentials.json` (0600) and a helper inside the
container copies it into the project at each session, every 30 s and at exit. API keys from your
environment work as with V1 and need none of this. The limits:

- The latest login wins: the one that reaches the shared file last (a new login made in two projects
  within 30 s keeps only one).
- Every V2 session can write the shared file. A hostile session can remove the shared login, or put
  another account of the same provider in it, and your other projects would then use that account.
- A session that is hijacked can read the shared token and send it anywhere, as with V1's `auth.json`.
- Logins that name a server stay per project: Copilot Enterprise, Azure, Cloudflare, self-hosted GitLab,
  and any login with a field Nyia does not know.
- A provider that the project's own config gives a server address (in any config source V2 reads) gets
  no shared login in that project. This is checked once when the session starts; if the project's
  config sources change during the session, no shared login is used for the rest of it. The
  interactive client gets the shared login a few seconds after it starts, once OpenCode has read its
  config; a one-shot `run` gets it just before it starts (it would end first), so for `run` the
  check and OpenCode's own reading of the config are less than a second apart.
- A provider the project already had its own login for, when the session started, stays local.
- Each image build checks, against the V2 version it installs, the facts this sharing relies on (offline,
  with a fake model). If one fails, the build says "shared login OFF" and no login is shared by that
  image: each project then needs its own login. If hosted models cannot be turned off, the build stops.

**Project config only warns.** A project's `opencode.json(c)`, `.opencode/opencode.json(c)` and
`.opencode/` plugins, tools, commands and agents load with no approval, as with V1; Nyia prints a warning
naming them. Measured on 2.3.2: in safe mode, a project file did not get past Nyia's "ask before any path
outside the project". Without that ask, V2 reads files outside the project by default.

## Version, channel and image selection

| Knob | What it does |
|---|---|
| `~/.config/nyiakeeper/VERSION` | the installed dist version (written by the installer / `nyia update`) |
| `~/.config/nyiakeeper/CHANNEL` | the update channel: `latest` (stable), `beta`, `alpha` (frozen). Switch with `nyia update install <channel>` |
| `NYIA_CHANNEL` | overrides the channel for one command |
| `NYIA_IMAGE_TAG` | **pins the container image tag** for one command, bypassing the channel — e.g. `NYIA_IMAGE_TAG=v0.1.0-beta.7 nyia-claude`. Works while that pinned tag is retained (newest 4 per channel + every stable) |

By default the launcher pulls the channel's floating tag on every launch, so a channel that moves —
forward on release, backward on a rollback — reaches you at the next start.
