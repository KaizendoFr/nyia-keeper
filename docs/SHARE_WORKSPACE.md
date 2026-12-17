# Share a workspace with your team

A workspace root is a normal git repository. Commit its Nyia files, and a teammate who clones it gets the
same workspace: the same member repositories, exclusions, skills, agents and prompts.

## What travels with the workspace repo
Nyia's ignore rules keep these files committable:

| What | File |
|---|---|
| Member repositories and their mode (`ro`, `rw`, `rw+local`) | `.nyiakeeper/workspace.conf` |
| Exclusions of the root | `.nyiakeeper/exclusions.conf` |
| Exclusions and notes per member (consolidated mode) | `.nyiakeeper/projects/<id>/exclusions.conf`, `context.md` |
| Skills, agents, prompts and plans for the team | `.nyiakeeper/shared/` |
| The team's launch choices: `flavor=` and `role=` (hand-edited) | `.nyiakeeper/shared/config/nyia.conf` |

What does **not** travel, on purpose:

| What | Why |
|---|---|
| `.nyiakeeper/nyia.conf` (your settings) | personal: each person chooses for themselves |
| Logins and tokens | never shared |
| MCP servers | Nyia does not manage them; a repository's own `.mcp.json` travels with that repository |

Plans belong to the workspace, not to its members: in consolidated mode they live in the root's
`.nyiakeeper/plans/`, which stays private. Share a plan with the team by moving it to
`.nyiakeeper/shared/plans/` (`/nyia-share`).

## One purpose per workspace
You can keep several workspaces over the same repositories, one per purpose (for example "billing" and
"auth" across the same three repos). Each workspace root holds its own plans, notes and per-member
exclusions, so the contexts stay apart. Rules:
- Every workspace that lists the same `rw` member must be consolidated: a repository marked by a
  consolidated workspace is refused by a workspace that is not.
- To also open a member alone as its own project, give it mode `rw+local` ([Workspace Mode](WORKSPACE.md)).

For skills and prompts shared across several projects, use a team directory ([Team Sharing](TEAM_SHARING.md)).

## Set it up (the workspace owner)
1. Use paths under your home folder in `workspace.conf`, with one layout for the whole team, for example
   `~/projects/<repo>`. Every teammate clones the members to the same place.
2. Commit `.nyiakeeper/workspace.conf`, `.nyiakeeper/exclusions.conf`, `.nyiakeeper/projects/` and
   `.nyiakeeper/shared/`.
3. Write the clone commands of the member repositories in the workspace repo's README.

## Use it (a teammate)
1. Clone the workspace repository.
2. Clone each member repository to the path listed in `.nyiakeeper/workspace.conf`.
3. Run `nyia workspace status`: it lists each repository and whether the file is approved.
4. Launch, for example `nyia-claude`. A `workspace.conf` that came from a clone **asks once** for your
   approval ([Workspace Mode](WORKSPACE.md)). Read it before you answer: it decides which folders the
   assistant sees.

A member missing on disk stops the launch with `Workspace repo not found: <path>`: clone it there, then launch again.

## Known limits
- Paths are the same for everyone: a teammate with another folder layout edits `workspace.conf` with
  `nyia workspace edit`, and must not commit that change.
- Launch choices: `flavor` and `role` travel in `.nyiakeeper/shared/config/nyia.conf`; your own
  `.nyiakeeper/nyia.conf` and `--flavor` / `--role` win over it (see [Configuration](CONFIGURATION.md#launch-defaults-flavor-role)).
  A role name travels, but a project role file does not: each person needs the role file, or a built-in name.
  `--reviewer` is not shared yet: each person types it.
