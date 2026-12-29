# Roles

A Nyia session has exactly one **role**. The role is the part of the system prompt that says what kind
of work the assistant does. The default role is `dev`: software development, as before roles existed.

A role changes prompt text only. It changes no mount, no exclusion, no network rule and no command mode.

## Built-in roles

| Role | For |
|---|---|
| `dev` | Software development. The default. |
| `devops` | Infrastructure as code, pipelines, deployments. |
| `sysadmin` | Hosts, services, packages, users, storage. |
| `dba` | Schemas, queries, backup and restore, access rights. |
| `general` | A person who does not work in software: documents, notes, tables, plain language. |
| `chief-of-staff` | Your day: tasks, ideas, priorities, follow-up. See [Chief of staff](CHIEF_OF_STAFF.md). |

`devops`, `sysadmin` and `dba` add the rules of their trade: dry-run first, a rollback plan, change
windows, backups before a risky change, least privilege, no secrets in output. `general` and
`chief-of-staff` hold no development rule at all.

## Choose a role

```
nyia config project role=devops    # every launch of this project (the usual way)
nyia config global role=sysadmin   # every project of yours that sets nothing
nyia-claude --role dba             # this launch only
```

The first one that is set wins:

| Order | Where | Typical use |
|---|---|---|
| 1 | `--role <name>` | one launch; a driver that runs several roles on one project |
| 2 | project config (`.nyiakeeper/nyia.conf`) | the role of a project |
| 3 | project shared config (`.nyiakeeper/shared/config/nyia.conf`, committed) | the team's role name; a role file is not committed, so use a built-in name or a file each teammate has |
| 4 | global config | your own default |
| 5 | `dev` | nothing is set |

- `nyia-<assistant> --status` shows the role a launch would use, where its file comes from, and which
  of these selected it (`Selected by: project shared config`).
- `nyia config view` shows the configured role.
- A launch with another role than the built-in `dev` prints one line: `Role: dba (built-in)`; a name that came from the shared file also says so: `Role: dba (built-in, project shared config)`.
- An empty value removes a choice: `nyia config project role=`.
- `--role` applies to the session it is typed for. A `--reviewer` peer takes its role from the config.

## Where the role sits in the prompt

Nyia composes the prompt on the host, in a fixed order. A role fills one slot and nothing else.

| # | Layer | Written by |
|---|---|---|
| 1 | System constraints | Nyia, protected |
| 2 | Output style, emoji line, language line | Nyia, protected |
| 3 | Nyia core: plans, decisions, context, skills, file exclusions | Nyia, protected |
| 4 | **The role**: the line `# Session Role: <name>`, then one role file | Nyia, you, or the project |
| 5 | Your prompt overrides, team prompts, project prompts | you, the team, the project |
| 6 | Final system enforcement, composition info | Nyia, protected |

The composition info names the role and where its file came from: `- Role: dba (project)`.

## Write your own role

A role is **one markdown file** named `<name>.md`. A name has lower-case letters, digits and `-`,
starts with a letter and has 32 characters at most.

Nyia looks for the file of the selected name in three places. The first usable file wins.

| Order | Place | Path | Approval |
|---|---|---|---|
| 1 | project | `<project>/.nyiakeeper/roles/<name>.md` | needed, on each host (see below) |
| 2 | global | `~/.config/nyiakeeper/roles/<name>.md` (the Nyia home) | none: the file is yours |
| 3 | built-in | `docker/shared/system-prompts/roles/<name>.md` of the Nyia install | none |

### Change the dev role

1. Copy the built-in `dev.md`. In an installed Nyia it is
   `~/.local/docker/shared/system-prompts/roles/dev.md`.
2. Edit the copy.
3. Save it as `.nyiakeeper/roles/dev.md` for one project, or as `~/.config/nyiakeeper/roles/dev.md`
   for all your projects.

Your file replaces the built-in `dev` role text, all of it. It never replaces the Nyia core. The same
works for any other name: a file named `dba.md` replaces the built-in `dba` role, and a new name such
as `auditor.md` adds a role.

There is no syntax to remove one section of a role: to adapt a role, write the whole file.

### What a role file must be

| Rule | Why |
|---|---|
| A regular file: not a link, and with one hard link | A link could point at a file outside the roles directory. |
| 32 KiB at most, not empty | One limit for every role. |
| Valid UTF-8, no NUL byte | The image refuses a prompt with a bad byte: every Nyia rule would be lost with it. |
| No heading that is one of Nyia's protected titles | Each protected section appears once, where Nyia puts it. |
| No carriage return inside a line | Markdown reads a lone carriage return as a line break, so it could hide a heading. One CR at the end of a line (a CRLF file) is fine. The message names the line. |
| No line longer than 503 bytes | The approval screen shows each line whole (its display limit, 512 bytes, minus the `added:` prefix of a change). The message names the line and its length. |

The protected titles are `SYSTEM CONSTRAINTS`, `FINAL SYSTEM ENFORCEMENT`, `Prompt Composition Info`,
`Output Style [NYIA BASE BEHAVIOUR]`, `Nyia Keeper Universal System Prompt - Configurable Base` and
`Session Role:`. A line that starts with `#` marks and one of these titles is refused, at any heading
level and in any letter case. So is the underlined form: one of these titles at the start of a line, then,
before the next blank line (a line of spaces and tabs only), a line of only `=` or only `-` (up to 3 leading
spaces). The same words inside a sentence are fine.

A file that breaks a rule is not used. Nyia says why in one line (`Nyia Keeper: ignoring the project
role file ...`) and goes on to the next place.

## Project role files need your approval

A session can write every file of the project it works in, `.nyiakeeper/roles/` included. Without a
check, an assistant could rewrite its own role for the next session. So Nyia uses a project role file
only when **you approved its exact bytes on this host**.

| Situation | What Nyia does |
|---|---|
| New or changed file, launch from a terminal | Shows the file, or the lines that changed since your last approval, and asks `Use this project role?` |
| You answer yes | Records the approval and uses the file. The next launches are silent. |
| You answer no | Does not use the file and records nothing. |
| New or changed file, no terminal (automation, a `--reviewer` peer) | Does not use the file and prints one notice. The launch goes on. |
| The file was deleted | Forgets the approval. The same content is asked about again later. |

- "Not used" means: Nyia goes on to the global file of that name, then the built-in one.
- The approval is kept outside the project, where no session can write. It is per host: a colleague
  approves on their own machine.
- A change made outside a session needs a new approval too, for example after `git pull`.
- `--status` never asks. It shows `Role: dba (project, not approved: launch would skip it)` and the
  role a launch would fall back to.
- This approval covers role files only. The project prompt files in `.nyiakeeper/shared/prompts/` are
  not approved this way today. A project prompt file must be a regular file of at most 256 KiB, not a
  link (and `.nyiakeeper/tasks.md` the same): a link, a second hard link or a larger file is skipped with
  a warning.

### Share a project role with your team

Nyia's ignore rules keep `.nyiakeeper/roles/` out of git, like most of `.nyiakeeper/`. To share a role
file, add it on purpose: `git add -f .nyiakeeper/roles/dev.md`. Each teammate then approves it on their
own host, once per version of the file.

## When no file can be used

| The name came from | Nyia does |
|---|---|
| `--role` | Stops (exit 1) before any container work and lists the role names you can use. An explicit choice is never replaced by another role. The same happens for a `--role` value that is not a role name. |
| project or global config | Prints one warning and uses `dev`. |
| nothing (`dev`), and no `dev` file is usable | Stops: the install is broken. |

The lookup order decides. A damaged built-in `dev.md` stops a launch only when it is the file that
would be used: with a usable project or global `dev.md`, that file is used and nothing stops.

## What a role can never change

- The order of the layers. It is fixed in code.
- The system constraints, the output style, the Nyia core and the final enforcement. A role cannot
  remove them, move them or stand in for them.
- What the session can reach: mounts, hidden files, the network, the command mode.

The prompt is advice to the model, not a wall. The walls are the container, the mount exclusions and
the network rules. They are the same for every role.

## One rule for your global roles directory

Keep `~/.config/nyiakeeper/roles/` outside every folder you mount into a session. Nyia does not check
this. A session that could write there could change a role with no approval.
