# Add-ons: host scripts for you and your team

An add-on is a small script that runs on **your machine** (the host), never inside an assistant session.
The typical use: a team script that diffs a workspace root against a member repository and copies the
difference over, with the same folder layout on both sides, because the member's git cannot be mounted.

Add-ons are **off by default**. They are discoverable (`nyia addon list`) but cannot run until you turn them on.

## Turn them on

| Where | How | Effect |
|---|---|---|
| All projects | `nyia config global addons_enabled=true` (global `nyia.conf`) | on everywhere |
| One project | `addons_enabled=true` in the project's `.nyiakeeper/nyia.conf` | on for that project, **after you approve it** at a terminal |

The project switch needs your approval because a session can write that file. Any value other than
`true` or `false` keeps add-ons off, with one warning.

## Where add-ons live

- **Own:** `~/.config/nyiakeeper/addons/<name>/`
- **Team:** `<team dir>/addons/<name>/` (the team dir is `team_dir` of your global config, see [Team Sharing](TEAM_SHARING.md))

Nothing else is read: not the project, not an environment variable. When an own and a team add-on share a
name, the **own** one wins; `nyia addon list` still shows the team one, marked as shadowed.

Each add-on is one folder, at most 2 levels deep, with at most 64 files and folders (256 KiB per file,
1 MiB in all). Names match `[A-Za-z0-9][A-Za-z0-9._-]{0,63}`.

```
~/.config/nyiakeeper/addons/sync-member/
  ADDON.md        the manifest (required)
  run             the entry point: executable, bash, sh or python3
  lib/helper.sh   optional files
```

### ADDON.md

A front matter block in the Agent Skills style, `key: value` lines only, then free Markdown (the add-on's doc):

```
---
name: sync-member
version: 1.2.0
description: Copy the changed files of the workspace root into one member repository
author: Your Team
license: MIT
entry: run
requires: git rsync
---
Usage notes here.
```

`name` (equal to the folder name), `version` ([Semantic Versioning 2.0.0](https://semver.org)) and
`description` (one line, at most 200 characters) are required. `entry` defaults to `run`. `requires` is
a list of commands; `nyia addon list` warns about each one missing on the host.

The first line of the entry file must be one of: `#!/bin/bash`, `#!/usr/bin/env bash`, `#!/bin/sh`,
`#!/usr/bin/env sh`, `#!/usr/bin/python3`, `#!/usr/bin/env python3`. Nyia starts that interpreter itself,
from `/usr/local/bin:/usr/bin:/bin`, never from your `PATH`.

Helper files sit next to the entry file. A shell add-on finds them through `$NYIA_ADDON_DIR`. A python
add-on runs with `-I`, which leaves its own folder out of `sys.path`, so it starts with
`sys.path.insert(0, os.environ["NYIA_ADDON_DIR"])` before it imports a helper. An entry file, or any
`.sh`, `.bash` or `.py` file, that holds a NUL byte is refused (the approval could not show it); other
binary helper files are shown by size and sha256 only.

## Commands

```
nyia addon list                  name, version, source, state (read-only, runs nothing)
nyia addon show <name>           the manifest and doc (read-only)
nyia addon run <name> [args...]  run it here, in the current directory
```

States: `disabled` (add-ons are off), `approved`, `new`, `changed`, `skipped: <reason>` (an invalid
manifest, a link, a bad name, ... a skip never fails the command).

## Approval: your own add-ons too

Every add-on, **own or team**, runs only after you approved its exact bytes:

1. Nyia reads the folder once into a private copy and hashes it (paths, modes, sizes, content).
2. A new or changed add-on is shown to you (version change, a warning when the bytes changed but the
   version did not, the diff against the last approved copy, or the whole text when new) and Nyia asks
   `[y/N]` **at a terminal**. No terminal, or "no": it does not run and the exit code is non-zero.
3. What runs is that private copy, so a file changed after your approval cannot run.
4. An approved, unchanged add-on needs no terminal.

Your own folder needs the same gate because a session can sometimes write there when a project sits at
your home directory; anything it wrote is shown before it runs.

## What an add-on gets

The add-on runs as a child process with a cleared environment (`/usr/bin/env -i`): `HOME`, `USER`,
`LOGNAME`, `LANG`, `LC_*`, `TERM`, `PATH=/usr/local/bin:/usr/bin:/bin`, and

- `NYIA_ADDON_DIR`: the folder it runs from (the private approved copy),
- `NYIA_PROJECT_ROOT`: the Nyia project of the current directory (the nearest folder holding `.nyiakeeper/`); empty when there is none, even inside a git repository,
- `NYIA_WORKSPACE_MEMBERS`: the member repositories (real paths, one per line), only when that project has
  a workspace that **you approved** ([Workspace Mode](WORKSPACE.md)).

Bash runs with `--noprofile --norc`, python with `-I`. The current directory and the arguments are yours;
the exit code of the add-on is the exit code of the command. There is **no sandbox**: an approved add-on
can do whatever you can do. That is the point, and the reason for the approval.

## Never reachable from a session

While add-ons are enabled, or once `~/.config/nyiakeeper/addon-trust/` exists, a launch is refused when a
mount source is equal to, inside, or above `~/.config/nyiakeeper/addons/` or `addon-trust/`, or when a
mount source lies below another writable mount and a link, or a path that resolves into those folders,
is on the way (a plain file such as `.git/config` below the project is fine). The message names the source and its
container path.

Known limits:

- A project at your home directory cannot be launched while add-ons are enabled (its mount would contain
  the add-on folders).
- Enabling add-ons while such a session already runs needs that session stopped first.
- A project at your home directory also exposes your global `nyia.conf`: a session could set
  `addons_enabled=true` or move the team dir. That is an existing limit. The approval records are plain
  files: a session that can write `~/.config/nyiakeeper` before `addon-trust/` exists could plant one, but
  such a session already controls your account (it can write `~/.bashrc`). Never launch a project at your
  home directory.
- A residual race: a session that is already running with a writable mount over a bind source's parent
  could swap a component between the launch check and Docker's own bind.
- A teammate can push code that runs on **your** host after **you** approve it. Read the diff. No tool can
  decide for you that the code is good.

## Example: sync a workspace root into a member repository

See the sync example in [Workspace Mode](WORKSPACE.md#sync-a-member-with-an-add-on).
