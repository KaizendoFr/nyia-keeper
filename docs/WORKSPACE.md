# Workspace Mode - Multi-Repository Support

Workspace mode allows a single Nyia Keeper session to work across multiple related repositories simultaneously.

## Quick Start

1. Add your repositories with `nyia workspace edit` (from the project directory, or with `--path <dir>`):
```bash
nyia workspace edit
```
```
# Paths to additional repositories: <path> <ro|rw>
~/projects/shared-library        rw
~/projects/api-client            rw
/data/reference-docs             ro
```

2. Run any assistant - workspace mode is auto-detected:
```bash
nyia-claude
```

## The File Is Always There

| Conf content                      | Mode           | Confirmation |
|-----------------------------------|----------------|--------------|
| Absent                            | normal         | none; the launch creates the template |
| Exact Nyia template               | normal         | none |
| Comments or `sync_branches=` only | normal         | once per change |
| At least one repository line      | workspace      | once per change |
| A line that does not parse        | launch refused | not asked |

- Created in the project root and in each rw repository.
- Bound read-only in every container. A session reads it and cannot write it.
- Shows as `??` in `git status`, like `exclusions.conf`. An untracked exact template does not count as an uncommitted change for Nyia.

## Confirmation

The launch prints the real paths, modes and other changed lines, then asks `y/N`.

| Situation                               | Result |
|-----------------------------------------|--------|
| Saved with `nyia workspace edit`        | no prompt |
| Hand edit, or a conf from a clone       | asks once |
| A listed symlink now points elsewhere   | asks once |
| Project folder moved                    | asks once |
| No terminal (CI, scripts)               | launch refused; run `nyia workspace edit` once in a terminal |
| Conf or repo path changes during launch | launch refused; run again |

`nyia exclusions` and `nyia git-history` never prompt: an unapproved conf means a plain project, with a notice.

A workspace belongs to the project, not to an assistant: the conf and its approval are the same for
every `nyia-<assistant>`. So the commands live in `nyia`. Each takes `--path <dir>` (default: the current
directory); `nyia --path <dir> workspace <command>` works too.

| Command                 | Effect |
|-------------------------|--------|
| `nyia workspace edit`   | Opens a private copy in `$VISUAL`, `$EDITOR` or `vi`, validates, writes in place, records approval. Needs a terminal. |
| `nyia workspace init`   | Writes the template, which sets `consolidated=true` and `sync_branches=false`. Accepts a comment-only file or a template Nyia wrote; refuses any other repository line or directive. |
| `nyia workspace status` | Read-only. Prints the mode (`none`, `template`, `workspace`), each repository with `ro`/`rw`, `consolidated`, and the approval (`approved`, `changed since approval`, `never approved`, `could not tell`). Never writes and never asks. Exit 1 only when the conf cannot be read or parsed. |

All three refuse the home directory (or a directory containing the Nyia home) and a consolidated
member, before anything is read or written.

## Configuration File Format

The `.nyiakeeper/workspace.conf` file uses a simple line-based format. Each line has a **path** followed by a mandatory **access mode** (`ro` or `rw`):

```
# Comments start with #

# Directives (optional, key=value format)
sync_branches=true

# Repository entries: <path> <ro|rw|rw+local>. A comment goes on its own line.
# Read-write: full git guards
~/projects/repo1                  rw
# Read-only: no git needed
~/projects/api-specs              ro
# Non-git dir OK for ro
/absolute/path/to/docs            ro
# Quoted paths supported
"~/projects/path with spaces"     rw

# Empty lines are ignored
```

### Access Modes

| Mode | Mount | Git Required? | Branch Sync? | Use For |
|------|-------|---------------|--------------|---------|
| `rw` | Read-write | Yes (must be git repo) | When enabled | Repos you edit |
| `rw+local` | Read-write | Yes (must be git repo) | When enabled | A repo you edit here AND open alone as a local project ([details](#a-repo-that-is-also-a-local-project)) |
| `ro` | Read-only | No | No | Reference material, docs, specs |

### Directives
Directives use `key=value` format and control workspace behavior:

| Directive | Values | Default | Effect |
|-----------|--------|---------|--------|
| `sync_branches` | `true` / `false` | `false` | Auto-sync RW repo branches to work branch |
| `consolidated` | `true` / `false` | `false` (the template writes `true`) | The root holds the members' Nyia state ([Consolidated Mode](#consolidated-mode)). Another value refuses the launch |

Directives can appear anywhere in the file (before, after, or between repo entries).

### Parsing Rules
- **Unquoted paths**: last whitespace-delimited token is the mode; everything before it is the path
- **Quoted paths**: wrap the path in `"double quotes"`, mode follows after the closing quote
- **Directives**: `key=value` lines (only known directives like `sync_branches=` are intercepted)
- Mode is case-insensitive (`RO`, `ro`, `Ro` all work)
- Inline comments are NOT supported — use comment-only lines instead
- Old-format lines (path only, no `ro`/`rw`) produce a clear error
- Another mode (a typo such as `rw+locl`, or `ro+local`) refuses the launch

### Requirements
- Each path must be a valid directory
- **RW repos** must be git repositories (contains `.git/`)
- In each RW repo, `.git/config`, `.git/hooks` and `.git/commondir` are read-only in the container, also where the repo appears inside another mount. Example: `git remote add` fails there; see [THREAT_MODEL.md](THREAT_MODEL.md).
- **RO repos** just need to exist (git not required)
- The workspace cannot list itself (self-reference check)
- Symlinks are automatically resolved to canonical paths
- Paths are absolute after `~` expansion, with no `..`, control character, `,` or `:`

### Refused Paths
- `$HOME`, its ancestors, the Nyia home, and any directory containing or inside it
- The workspace root and its ancestors
- `~/.ssh`, `~/.gnupg`, `~/.aws`, `~/.config`, `~/.local`, `~/.docker`, `~/.kube`, `~/.password-store`, and anything below them
- The Nyia config home and run directories, and any directory containing them

## How It Works

### Container Mount Structure

When workspace mode is active:
```
/project/{workspace-hash}/           # Main workspace (your current directory)
/workspace-repos/                    # Additional repositories
    ├── shared-library-a1b2c3d4/     # RW repo (with hash suffix, :rw mount)
    ├── api-client-e5f6g7h8/         # RW repo (with hash suffix, :rw mount)
    └── reference-docs-i9j0k1l2/     # RO repo (with hash suffix, :ro mount)
```

The hash suffix prevents collisions when multiple repos have the same basename.

Each assistant is allowed these directories and finds them listed in its prompt. They are outside the working directory, so Claude Code does not load a member's nested `CLAUDE.md` or `.claude/` on its own. Old launches left an empty root-owned `repos/` in the workspace root; check that it holds only empty directories, then `sudo rm -r <root>/repos`.

### Consolidated Mode

One project holds the Nyia state of its read-write members. A member gets no Nyia files.

```
consolidated=true
/home/me/code/nyia-automate rw
/home/me/code/api-spec ro
```

| | `consolidated=true` | absent or `false` |
|---|---|---|
| Member state | `<root>/.nyiakeeper/projects/<id>/` | the member's own `.nyiakeeper/` |
| Plans | the root's | the member's |
| Files in an rw member | `.nyiakeeper-workspace-member` only | control files |
| Member mount | `/workspace-repos/<id>` | `/workspace-repos/<name>-<hash>` |
| Direct launch in an rw member | refused (allowed for `rw+local`) | allowed |

- **Id**: the directory name, lowercased, other characters as hyphens, 1 to 40 characters. An invalid id or two members with one id refuse the launch.
- **Nesting**: a member inside the root, the root inside a member, or a member inside a member refuses.
- **Marker**: `.nyiakeeper-workspace-member`, written at first launch in each rw member and excluded through `.git/info/exclude`. To leave: remove the member from the root's `workspace.conf` and delete the marker.
- **Hidden**: if present in a member, rw or ro, these are covered by a read-only placeholder, and the launch prints one line per member: `.nyiakeeper`, `.claude`, `.codex`, `.opencode`, `.vibe`, `.mcp.json`, `CLAUDE.md`, `AGENTS.md`, `OPENCODE.md`, `VIBE.md`, `GEMINI.md`. A team's `CLAUDE.md` is therefore not read in the session. A symlink at one of these paths refuses the launch.
- **Exclusions**: `<root>/.nyiakeeper/projects/<id>/exclusions.conf`, created at first launch, a placeholder in the box. A `!` line refuses the launch: a member's list can only hide more for now. A member's old `.nyiakeeper/exclusions.conf` no longer applies, and each launch says so (an `rw+local` member's own list does apply: see below). Nothing is moved or deleted.
- **Notes**: `<root>/.nyiakeeper/projects/<id>/context.md`.
- **Sharing**: the root's `.gitignore` shares `projects/*/exclusions.conf` and `projects/*/context.md`.
- **Git history cutoff**: the root's setting applies to members.
- **Git in the box**: placeholders and the marker stay out of `git add -A`, through a container-only `core.excludesFile` (the rules of a `core.excludesFile` of your own are kept). Tracked placeholders get skip-worktree, cleared at exit. After a crash clear them yourself: `git update-index --no-skip-worktree -- CLAUDE.md`.
- **Chief of staff**: with the `chief-of-staff` role, the box also gets a read-only copy of each `ro` member's `todo.md`, assistant `context.md` files and open `plan.md` files at `/nyia/members/<id>/`, made on the host at launch and removed at exit. The hidden placeholders above do not change. Any other role gets no copy. See [Chief of staff](CHIEF_OF_STAFF.md#your-other-projects).
- **ro member**: no marker, nothing written. It can still be opened as its own project, with its own state.

Direct launch in an rw member:
```
Nyia refuses to start: this project is a member of a consolidated workspace. Its Nyia state lives in the parent project.
To work on it, choose one:
  - In the workspace: launch from the parent project.
  - Here too (both ways): in the parent project run `nyia workspace edit`, change this project's mode from rw to rw+local, then delete .nyiakeeper-workspace-member here. First check .claude/, .mcp.json and CLAUDE.md here: workspace sessions could have written them.
  - Here only: remove this project from the parent's workspace.conf, then delete .nyiakeeper-workspace-member here.
```

### A Repo That Is Also a Local Project

In a consolidated workspace a plain `rw` member is refused as a local project (the marker). Mode
`rw+local` lets one repo be both: a member of this workspace, and a project you open alone (with or
without `--hide`). It is set per member, in the root's `workspace.conf`, on the host:

```
consolidated=true
/home/me/code/nyia-automate rw+local
/home/me/code/api-spec ro
```

Only you set it: `workspace.conf` is read-only in the box, and a changed file asks for your approval again
at the next launch. In a workspace that is not consolidated, `rw+local` is plain `rw` (its members are local
projects already).

What each launch uses:

| | Workspace launch (the root) | Local launch (the repo alone) |
|---|---|---|
| Nyia state | `<root>/.nyiakeeper/projects/<id>/` | the repo's own `.nyiakeeper/` |
| Exclusions | the root's `projects/<id>/exclusions.conf` AND the repo's own `.nyiakeeper/exclusions.conf` | the repo's own |
| The repo's `.nyiakeeper/` | hidden, read-only | used |

No state is moved or merged.

- **No marker**: an `rw+local` member gets no `.nyiakeeper-workspace-member`.
- **Exclusions union**: the repo's own list hides too in the workspace box, through the same approval
  check as at a local launch. It can only hide more: an approved `!` line refuses the workspace launch, an
  unapproved one is not used, and a removed approved line stays hidden until you approve the change. Each
  launch prints one warning line per member whose own list adds patterns, with the count:
  ```
  Warning: workspace member nyia-automate (rw+local): its own exclusions.conf adds 3 pattern(s) to what this session hides.
  ```
  `--verbose` lists each pattern and its file.
- **Pre-created folder**: when the repo has no `.nyiakeeper/`, the launch creates an EMPTY one on the
  host, so the box sees it read-only and cannot create one for your next local launch. No ignore rule is
  written: git does not show an empty folder. A link or a file at `.nyiakeeper` refuses the launch. The
  launch records the folder's device and inode (and, for a folder it created, that it is still empty) and
  checks them again right before `docker run`: a replaced folder stops the launch.
- **Other paths a session can create**: `.claude/`, `.codex/`, `.opencode/`, `.vibe/`, `.mcp.json`,
  `CLAUDE.md` and the other prompt files are hidden when they exist, but one that is absent at launch can
  be created by the workspace session, and your next local launch reads it (like any file a local session
  of that repo writes). After the session (also after Ctrl-C or a kill signal the launcher can catch), one
  warning line per member names those that appeared:
  ```
  Warning: /home/me/code/nyia-automate (rw+local member): CLAUDE.md appeared during this workspace session. A workspace session could have written them: check them before a local launch of this repo.
  ```
  The list is kept on the host, outside the box, until that check has warned you on a terminal. While it
  is kept (the workspace session still runs, its launcher was killed, or the warning went to a log or a
  closed terminal), each local launch of the repo looks at it: when one of those paths now exists, the
  launch stops once and names it; the launch after it goes on. Nyia never deletes them. Not covered (an
  accepted case): a file planted while a local session of the same repo is already running, and read by
  that session.
  Also kept: when the session's container still exists after the launcher's terminal went away (you
  detached with `ctrl-p ctrl-q`, the docker client was killed, or the terminal was closed), or Docker cannot
  say, the check does not run then and the list stays for the next launch. With `--reviewer`, the check runs
  after the reviewer peers are stopped, and a peer keeps no list of its own. A file the session rewrites
  after the one-time stop is not reported again for that repo: check it again yourself if the workspace
  session still runs. A failed rewrite of the list keeps the list whole, so the stop can come once more.
- **Old marker**: a member switched from `rw` to `rw+local` that still has the marker stops the launch.
  The message lists every one of the paths above that exists in the repo: while it was a plain `rw`
  member, earlier workspace sessions could write them. Check them, or move them away, then delete the
  marker. Nyia deletes nothing. A repo that is `rw+local` in one consolidated workspace and plain `rw` in
  another gets the marker from the second, and then this stop in the first: use `rw+local` in both.
- **Nested workspaces are not supported**: a workspace whose box would see the members of another
  workspace (an `rw+local` member that is itself a workspace root, for example). Its inner members get no
  protection from the outer launch.

**Known gap, for every mask** (owner decision): Nyia checks each hidden path on the host, then Docker mounts
it a few milliseconds later. A session already running with write access to the repo (a local session of
that repo, or another workspace that mounts it rw) could swap the path in that window. Measured with
Docker 29 and runc 1.4: a link there is resolved inside the container, so it gains nothing outside the box's
own mounts; the post-session check names a replaced `.nyiakeeper`. Such a session can already write the
repo's files directly; the approval of every widening value (Plan 388) is the defence for that.

### Branch Naming

Branch names follow the standard format: `{assistant}-{timestamp}`
- Example: `claude-2025-01-15-143025`

The same branch name is used across all **RW** repositories in the workspace. RO repos are not touched.

### Exclusions

Each repository can have its own exclusions:
```
repo1/.nyiakeeper/exclusions.conf   # Applied to repo1 mount
repo2/.nyiakeeper/exclusions.conf   # Applied to repo2 mount
workspace/.nyiakeeper/exclusions.conf  # Applied to main workspace
```

Built-in security exclusions (`.env`, `.key`, `.pem`, etc.) are applied to all mounts (both RO and RW). Edit each `exclusions.conf` on the host: inside the container it is a placeholder. Each launch creates `<repo>/.nyiakeeper/exclusions.conf` (commented header) in every RW repository that has none, so a session cannot plant one for the next launch; list a repository that is not for assistant work as RO, and nothing is written into it (unless it lies inside an RW mount, such as the workspace root: there it is writable for the assistant, so it gets the conf too). A created `.nyiakeeper/` is also added to the repository's `.git/info/exclude`. An RW repository whose directory you cannot write refuses the launch: make it writable, or list it as RO. Check the result with `nyia exclusions list`. For full details, see [MOUNT_EXCLUSIONS.md](MOUNT_EXCLUSIONS.md).

### History

A workspace has its own history. It does not see the history of its member projects. Open a project alone
to see its history. The workspace's history is keyed by the workspace root (Plan 418). A member's old vibe
session logs (`.nyiakeeper/vibe/logs`, `.vibe/logs`) are hidden from the workspace box; you can delete
them by hand.

## RO vs RW Behavior Summary

| Operation | RW repo | RO repo |
|-----------|---------|---------|
| Must be git repo | Yes | No |
| Docker mount mode | `:rw` | `:ro` |
| Branch sync | Yes | Skipped |
| Branch rollback | Yes | Skipped |
| Uncommitted changes check | Yes | Skipped |
| Exclusions applied | Yes | Yes |

## Limitations

### `rw+local` members: what the end-of-session check does not see
These are known limits, recorded on purpose (owner decision 2026-12-04):
- **A detached session.** After a detach (`ctrl-p ctrl-q`) the container keeps running and keeps its
  record. A new workspace launch of the same root clears the records it finds, that one included, so a
  file the detached session writes after that is not reported.
- **Ctrl-C while the reviewer peers stop.** The end check can run before every peer is gone. Peers mount
  the project read-only.
- **A hung Docker daemon.** The running-container check calls `docker ps` with no time limit, so a hung
  daemon holds the end of the session.
- **`--shell` sessions** do not run the running-container check.

### RAG (Codebase Search)
RAG is automatically disabled in workspace mode. Multi-repository indexing is not yet supported. You'll see a warning:
```
Warning: RAG disabled in workspace mode (multi-repo indexing not yet supported)
         Workspace contains 3 additional repositories
```

### Git Operations
- Git operations in the container target the main workspace only
- Each additional RW repo maintains its own git state
- Commits made by the assistant go to the workspace repo

### Branch Synchronization

By default, Nyia Keeper **warns** when RW workspace repos are on different branches but does **not** automatically sync them. This lets you intentionally work with repos on different branches.

#### Default Behavior (Warn Only)
When you start a workspace session, Nyia Keeper checks all RW repos. If any are on a different branch than the work branch, you'll see:
```
Warning: Workspace repos on different branches than 'feature/my-feature':
  shared-library (/home/user/projects/shared-library): main
  api-client (/home/user/projects/api-client): develop
To auto-sync branches, set workspace_sync=true in config or workspace.conf
```
No branches are changed. RO repos are always skipped.

#### Enabling Auto-Sync

To have Nyia Keeper automatically create/switch branches on all RW repos:

**Per-workspace** — add a directive to `workspace.conf`:
```
sync_branches=true

~/projects/shared-library     rw
~/projects/api-client         rw
```

**Globally** — set the config key:
```bash
nyia config global workspace_sync=true
```

Precedence: `workspace.conf` directive > global config > default (`false`).

To disable sync for a specific workspace even when global is true:
```
sync_branches=false
~/projects/repo rw
```

#### Atomic Rollback (Sync Mode Only)
When sync is enabled, if branch creation fails on any RW repository:
- All RW repositories are rolled back to their original branches
- The work branch is deleted from any repos where it was created
- You'll see an error message indicating which repo failed and why

Common failure reasons:
- Uncommitted changes in an RW workspace repo (commit or stash first)
- Inaccessible repository path
- Branch already exists with conflicts

#### Explicit Branch Names
Use `--work-branch` to specify the branch name:
```bash
nyia-claude --work-branch feature/my-feature
```
When sync is enabled, this branch will be created on all RW repos. When sync is disabled (default), you'll get a warning if repos differ. RO repos are always unaffected.

## Status Display

When workspace mode is active, the status display shows:
```
Git Status
  Branch: claude-2025-01-15-143025
  Commits: 42
  Changes: Clean working directory
  Mode: Workspace (3 repos: 2 rw, 1 ro)
```

## Use Cases

### Monorepo Alternative
Work on related packages without a monorepo structure:
```
# workspace.conf
~/packages/ui-components     rw
~/packages/api-client        rw
~/packages/shared-types      rw
```

### Cross-Project Refactoring
Make coordinated changes across multiple projects:
```
# workspace.conf
~/services/auth-service      rw
~/services/user-service      rw
~/libs/common-utils          rw
```

### Code + Reference Documentation
Edit code while referencing read-only docs/specs:
```
# workspace.conf
~/api-specs                  ro
~/company-wiki               ro
~/shared-types               ro
```

### Mixed: Editable + Reference
```
# workspace.conf
# This is what I'm working on
~/services/my-service        rw
# Just for reference
~/services/upstream-api      ro
# Read-only architecture docs
~/docs/architecture          ro
```

## Troubleshooting

### "Missing access mode (ro/rw) for: ..."
Your `workspace.conf` uses the old format (path only). Add `ro` or `rw` at the end of each line.

### "Workspace repo not found"
The specified path doesn't exist. Check the path in `workspace.conf`.

### "Workspace repo is not a git repository"
An RW directory exists but isn't a git repo. Either run `git init` or change it to `ro`.

### "Workspace cannot include itself"
Remove the current directory from `workspace.conf` - it's already the main workspace.

### Repos with Same Name
If you have multiple repos named `app/`:
```
~/project-a/app    →  /workspace-repos/app-a1b2c3d4/
~/project-b/app    →  /workspace-repos/app-e5f6g7h8/
```
The hash suffix ensures unique container paths.

### "Failed to sync branches across workspace repositories"
Branch synchronization failed on an RW repo. Common causes:
- **Uncommitted changes**: Commit or stash changes in the failing repo
- **Inaccessible repo**: Check the path exists and is readable
- **Permission issues**: Ensure you have write access to create branches

All RW repos will be rolled back to their original branches when this happens. RO repos are never affected.

## Workspace Root as a Project

The directory you launch Nyia from is the **workspace root** — the main workspace itself. You do not need a separate, empty directory to host a workspace.

**Starting from an existing repo is fully supported.** If the workspace root contains a `.git/` directory, Nyia automatically treats it as a full project — with branch safety (assistant branch creation, cleanup, and sync) — *alongside* the additional repos you list. Those additional repos are mounted under `/workspace-repos/<name>-<hash>`; the root project is the workspace root itself and is **not** placed there.

Because the root is already the main workspace, **do not list the root (current) directory in `workspace.conf`** — Nyia rejects it with an error. Listing only the *additional* repos is correct; "the root project is not under `/workspace-repos/`" is by design.

**A fresh, non-git root also works.** If the root has no `.git/`, it's treated as an orchestration directory only — branch operations are skipped for the root and applied solely to the workspace repos.

This is automatic — no extra flags needed. In short: launch from a repo *or* from a plain directory; either is valid.

## Unsupported: Subdirectories of Git Repositories

Adding a subdirectory of a git repository as a workspace entry (e.g., `~/monorepo/packages/my-service rw`) is not supported.

**Why**: Inside the Docker container, only the specified directory is mounted. The parent repository's `.git/` directory is not included, which means:
- `git status`, `git diff`, `git blame`, `git log` — all fail
- No assistant branch creation or cleanup (no safety net)
- The AI assistant loses all git context for that directory

**Workaround**: Mount the full repository and use nyia's exclusion system to control what the AI can access:
1. Add the full repo: `~/monorepo    rw`
2. On the host, create `~/monorepo/.nyiakeeper/exclusions.conf` and list the directories you don't want exposed (e.g., `other-packages/`, `infrastructure/`)
3. Edit it on the host only (inside the container it is a placeholder)
4. Verify: `nyia exclusions list ~/monorepo`

This gives you scoped access WITH full git functionality.

Alternatively, add the subdirectory as read-only if you don't need git operations:
```
~/monorepo/packages/my-service    ro
```

## Sync a member with an add-on

A member repository whose git cannot be mounted can be kept in step by a host script: an
[add-on](ADDONS.md) that compares the workspace root with a member and copies the differences, same
folder layout on both sides. `nyia addon run` hands it `NYIA_PROJECT_ROOT` and, for an approved workspace,
`NYIA_WORKSPACE_MEMBERS` (one real path per line).

```bash
#!/usr/bin/env bash
# ~/.config/nyiakeeper/addons/sync-member/run   (ADDON.md next to it, see ADDONS.md)
set -eu
member="${1:?usage: nyia addon run sync-member <member path>}"
printf '%s\n' "${NYIA_WORKSPACE_MEMBERS:-}" | grep -qxF -- "$member" || { echo "not a workspace member" >&2; exit 2; }
diff -rq "$NYIA_PROJECT_ROOT" "$member" --exclude=.git --exclude=.nyiakeeper || true   # review first
rsync -a --exclude=.git --exclude=.nyiakeeper "$NYIA_PROJECT_ROOT"/ "$member"/
```

## Best Practices

1. **Keep workspace.conf in version control** - Share the workspace setup with your team
2. **Use absolute or home-relative paths** - More reliable than relative paths
3. **Mark reference repos as `ro`** - Prevents accidental writes, skips git overhead
4. **Group related repos only** - Don't include unrelated projects
5. **Consider security** - Excluded files in one repo don't affect another
6. **Document the workspace** - Add comments explaining why each repo is included
