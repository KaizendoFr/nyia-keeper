# Security model & its edges

What Nyia protects **by default**, where the edges are, and how you can **verify
it yourself**. The canonical policy and how to report a vulnerability live in
[`SECURITY.md`](https://github.com/KaizendoFr/nyia-keeper/blob/main/SECURITY.md).

## The boundary

Nyia runs each assistant in a **Docker container — not a VM**. A container shares the host kernel, so
a container escape means host access. If you need a hardware boundary (untrusted code, hostile
input), run microVM isolation (e.g. Docker Sandboxes) underneath — Nyia is the workflow / data-control
layer on top. See [How Nyia compares](COMPARISON.md).

## What's protected by default

- **The rest of your machine.** The agent sees your project, not your home dir, `~/.ssh`, or root
  filesystem — a bounded blast radius. See [Why Nyia](WHY.md).
- **Your secrets in the project.** Sensitive files are excluded from the mount and replaced with a
  read-only placeholder ([Mount Exclusions](MOUNT_EXCLUSIONS.md)). The default patterns are a
  **starting point** — review them and add your own private files before your first launch.
- **Your branches.** Nyia asks for a work branch when you launch on a protected branch. It checks once, at launch.
  ([Branch Management](BRANCH_MANAGEMENT.md)).

- **Your provider keys, one box at a time.** A Claude box receives Anthropic credentials only, a Vibe box
  Mistral only, a Codex box OpenAI only; OpenCode receives all of them. Other allow-listed `creds/env` names
  reach every box. A session that runs hostile code can take only the keys it was given
  ([Configuration](CONFIGURATION.md#provider-keys-each-box-gets-its-own)).
  - `creds/env` is read without following links. A container that plants `creds/env` (or `private/`) as a link
    to a host file gets a warning at the next launch, not the file's content.
  - The launcher does not export `creds/env` values, so host programs it starts do not inherit them.
  - Limit: the assistant config directory is shared by all your projects, so its stored logins are too.

- **No way up to root inside the box.** A session, a reviewer, the debug shell and a login run as your user, with
  `no-new-privileges` and no capability, so `su` or `mount` gives no right outside the box. A box holds at most 4096 processes and
  threads. Limit: a flaw in the kernel can bypass this; only a VM adds a second wall.

- **What the next session mounts.** `workspace.conf` is read-only in the container, and a new or changed
  conf needs your confirmation with its real paths shown ([Workspace](WORKSPACE.md)). The bind protects the
  mounted file. A conf recreated after an ancestor directory rename, or shipped by a clone, is caught by the
  confirmation. The refused-path list is a deny set: you are the check on anything else.

- **Assistant hooks a session plants.** Claude and Codex hooks run commands in later sessions, and the
  assistant's config is shared by all your projects. At launch, Nyia compares the hook settings with the ones
  you approved. New or changed hooks are shown, and need a yes. At session end, it warns. Your own hooks keep
  working once approved. Example: a session adds a `Stop` hook to `~/.claude/settings.json`; the next launch, in
  any project, shows the command and asks.
  - Checked: Claude's shared `settings.json`, and the project's `.claude/settings.json` and
    `.claude/settings.local.json`; Codex's shared and project `hooks.json` and `config.toml`.
  - This is detection, not prevention. A hook planted during a session can run in that session: Claude runs a
    new `UserPromptSubmit` hook at your next prompt.
  - Not checked: Vibe and OpenCode; a script an approved hook calls, so editing it does not ask; plugins, MCP
    servers, `statusLine`, `apiKeyHelper` and Codex's `notify`; hooks in Claude skills and agents; Codex
    `--profile` config files.
  - A launch with no terminal cannot ask. Example: `nyia-claude -p x 2>log`, or a fresh CI checkout with a
    committed hook, refuses to start. Approve once from a terminal first; a fresh CI home has no approval.

## The edges (know these)

- **Project settings cannot weaken the next session without you.** A session can write its
  project's files. A project value that gives the next session more (command mode `full`, egress `off`,
  an allowlist entry, an older history cutoff, a `!` line or removed line in `exclusions.conf`, the
  project overlay) is used only after you approved it in a terminal; the approval is a record on the
  host, over the file's exact bytes. Otherwise the host value applies, with one notice. Limits: a value
  you approve is then trusted until the file changes; a workspace member's own `nyia.conf` is only
  checked, never asked about (open the member as a project to approve it). Your personal overlay
  (`~/.config/nyiakeeper/<assistant>/overlay/Dockerfile`) has the same approval: every session can write it.
  A project's own `restrict-local` or `command_mode=safe` that a session deletes is noticed too: the next launch
  asks, or refuses without a terminal.

- **The chief-of-staff role sees a copy of each read-only member's todo, plans and notes.** In a
  consolidated workspace every member's `.nyiakeeper` is hidden. For this one role the host also copies a
  closed set of files of each `ro` member (`todo.md`, `<assistant>/context.md`, the `plan.md` of at most 20 open
  plans, 256 KiB a file, 1 MiB a member) into a private folder and mounts it read-only at `/nyia/members/<id>/`.
  The member's `.nyiakeeper`, credentials, exclusion files and assistant folders are never in it; a link, a
  second hard link or a special file is left out. No guard stops a project's own config from setting the role
  (it already chooses which members are mounted), and a member's files can never set the root's role. Why:
  without that reading the role cannot list your open actions. It is a deliberate, small opening for one role;
  the text it reads is data. It is a snapshot of the launch. Other roles get nothing. A reviewer container
  attached to such a session gets no copy either.

- **Codex's inner sandbox on restricted hosts.** With `kernel.apparmor_restrict_unprivileged_userns=1`
  Codex's bubblewrap cannot start, so safe-mode Codex runs no command (red lines at start and close). The opt-in
  profile `nyia-codex-userns` (root-loaded, `auto` uses it when present) is Docker's default profile plus
  `userns`, `mount` and `pivot_root`: the container may create a user namespace and mount inside it. Container-level
  mounts still fail (no `CAP_SYS_ADMIN`; measured). What it adds to the kernel surface is user namespaces, as on any
  host without that sysctl. A project file cannot select it. Nyia attaches it to three kinds of codex
  containers: the codex session, a codex reviewer and the codex screens, which all follow one setting.

- **Exclusion ≠ history redaction.** A secret already committed is recoverable from git history
  unless you enable [Git History Cutoff](GIT_HISTORY_CUTOFF.md).
- **Network is a separate, opt-in axis.** By default the container has ordinary network access; it can
  exfiltrate what's in the box and reach your LAN, host services, and cloud metadata. Turn on
  [restrict-local](NETWORK_EGRESS.md) (Linux) when that matters — but note it closes the **LAN/host**
  half only: public web egress stays open, so it does not stop exfiltration.
- **One assistant config dir is shared by every project.** `~/.config/nyiakeeper/<assistant>/` (or
  `profiles/<p>/<assistant>/`) is mounted read-write in every session of every project: login data and
  the CLI's own state are shared. Conversation history and memory are per project
  ([CONFIGURATION.md](CONFIGURATION.md#per-project-history-and-memory)). The files and dirs the CLI
  runs or reads as instructions at start (hooks, `settings.json`, `CLAUDE.md`, `AGENTS.md`, skills,
  agents, plugins, MCP-bearing configs: the list is in [CONFIGURATION.md](CONFIGURATION.md#protected-assistant-config))
  are read-only in sessions, at every path the dir is mounted at; you edit them on the host. Limits:
  - Still writable by sessions: files that mix login/state with
    executing settings: Claude `.claude.json` (its `mcpServers` run commands), Codex `config.toml`,
    Vibe `config.toml` and `.env`, OpenCode `config.json`. A session of one project can still add an MCP
    command there that another project's session starts.
  - CLI-written state that is sent as instructions: Claude's auto memory
    (`projects/<path>/memory/`) and Codex's `memories_1.sqlite`.
  - The list was measured on claude 2.1.316, codex-cli 0.166.0, opencode 1.19.5, vibe 3.0.4. Another
    version launches with the known paths protected and one warning; a new path of that version is
    writable until Nyia's list is updated.
  - The shell snapshots and session env files a running CLI sources (Claude `shell-snapshots/`,
    `session-env/`; Codex `shell_snapshots/`) are fresh for each launch, never shared.
- **Exclusions are patterns, not magic.** They can't know a custom-named secret is sensitive — you
  extend the list.
- **The assistant's own project config is repository content.** OpenCode reads `opencode.json` from
  the project (Claude, Codex and Vibe have equivalents): a repository can add MCP servers
  (local commands started with the CLI), plugins, permission rules and providers pointing at its own
  `baseURL` — with your keys, inside the box, and with ordinary egress. Nyia never writes those files,
  refuses to write through a repository-planted link in the project, and runs a best-effort key-name scan
  that warns once (a determined repository can hide a key); the review is yours (see
  [CONFIGURATION.md](CONFIGURATION.md#opencode-layers)).
  - In a workspace, this also applies to each member repository, `ro` ones included, unless the workspace
    sets `consolidated=true` (the template does). Measured with Vibe 3.0.4: Vibe loads a member's
    `.vibe/agents/` with no trust question, so a member can turn off Vibe's approval prompts for the
    session (an agent with `bypass_tool_permissions = true`) and add text to the system prompt. Not
    measured: a member's `.vibe/hooks.toml`, tools and skills, and the other assistants' member config.
    It stays inside the box. With `consolidated=true`, Nyia hides each member's assistant config
    (`.vibe`, `.claude`, `.codex`, `.opencode`, `.mcp.json`): see [WORKSPACE.md](WORKSPACE.md#consolidated-mode).
- **A remote MCP server you authenticate is a third party in the session.** `--mcp-auth`
  (see "OAuth MCP servers" in [CLI_REFERENCE.md](CLI_REFERENCE.md)) stores an OAuth
  grant, and the assistant then calls that server's tools; each call carries whatever the model puts in
  its arguments — potentially file contents, paths and excerpts of your conversation. Nyia does not sit
  in that path and cannot scope it, and the grant stands until you revoke it **at the server**. That is
  a trust decision about the operator — distinct from the planted-config bullet above, which is about a
  *repository* adding a server you did not choose.
- **Nyia's own scripts come from its installation.** The launcher never sources a script, or takes its firewall
  layer, from the folder you typed the command in. Releases up to beta.27 did: a project holding
  `docker/<assistant>/<assistant>-hooks.sh` ran that file on the host at launch, as you. A project overlay
  Dockerfile is still built, after you approve it. The Python it starts on the host ignores the current
  folder too (up to beta.27, `nyia mesh verify` ran a `hmac.py` of the project).
- **Your own git on the host.** Nyia's own host git calls ignore what the repository sets. Your git, your
  editor and your prompt do not, so the box must not be able to change what they run:
  - `.git/config`, `.git/hooks` and `.git/commondir` are read-only in the container, and `.git` cannot be
    renamed. Example: `git config core.fsmonitor /tmp/x` fails in the box.
  - When `.git/commondir` is absent, the launch writes it with `./` (meaning: this `.git`), so the box cannot
    plant one. The file stays after the session. Git and nix (libgit2) both open the repository with it.
    - beta.17 wrote `.`, which nix cannot open (`libgit2 error code = 6`). The next launch replaces
      it with `./` when the file is exactly `.` plus one newline, a regular file, and has one name (no hard
      link). The replacement is a new file renamed over the old one. If it fails, the launch warns and goes on.
    - `.` without a newline is accepted but not converted: nix still fails on it. Nyia never wrote that form.
    - Any other value is reported at launch, and Nyia's own git and `hide_footprint` skip that repository.
  - What git does in the container, measured:
    - Work, rc=0: `commit`, `checkout -b`, `push origin HEAD`, `fetch`, `pull --ff-only`, `tag`, `stash`,
      `rebase`, `gc`, `worktree add`, `worktree remove`, `git init` in a subfolder.
    - Report rc=0 but set no upstream, and print a config-write error: `push -u` (the push lands),
      `branch --set-upstream-to`, `checkout --track`, `checkout -b t origin/x`.
    - Partly work: `branch -m` gives rc=128 and a config error, the ref is renamed and HEAD follows.
      `branch -D` gives rc=0 and a warning, the ref is gone.
    - Fail: `git remote add` rc=128, `git config foo.bar 1` rc=4.
  - Launched directly in a host worktree or a submodule, git in the container fails with rc=128. Example: after
    `git worktree add ../wt` on the host, `cd ../wt && nyia-claude`, then `git status` in the box gives rc=128.
    A worktree does the same on beta.16.
  - What Nyia's own git calls switch off, whatever the repository says: hooks in `.git/hooks`, hooks set in the
    config (`hook.<name>.command`, git 2.54 and later), `core.fsmonitor`, pagers, editors, external diff and
    text conversion programs, filter programs, and entering a nested repository in `status`, `diff` and
    `checkout`, also when `.gitmodules` says `ignore = none`.
    - **Known limit:** filter programs are switched off by the names Nyia reads just before git runs; git has no
      switch for all of them. A second session running on the same project could add a name in that moment.
    - A hook event that a later git adds stays on in Nyia's calls until Nyia's list has it. The launch report
      still shows the setting.
  - A launch refuses `include.path` and `includeIf` in a repository config, `extensions.worktreeConfig`, and
    `remote.<n>.uploadpack` beside a promisor remote. Example: `Nyia refuses to start: /path/repo/.git/config
    sets include.path.` Move it to `~/.gitconfig`.
  - At launch, Nyia shows what your git can run in this repository, and asks once per change (no terminal:
    it refuses). Example: an executable `.git/hooks/post-merge`, or `hook.lint.command` in the config. It checks again at session end and warns
    before the prompt returns. **If you approve a setting that was already planted, it can still run.**
  - Git aliases in a repository config are shown in one line at launch, and never stop it. Git runs one only
    when you type that name. A repository alias overrides yours of the same name. Example: `alias.st` in
    `.git/config` runs on your `git st`, not on `git status`.
  - A repository seen through a parent folder that the session can write (a workspace member inside the root, for
    example) can be replaced as a whole. See the first limit under "Extensions of the Herdr app" below.
  - A running container started before this version keeps its old write access until it stops.
  - A hooks path or hook link pointing at project files stays writable, and the approval covers the path, not
    those files. Example: husky's `.husky/`. Review what a session changed there before you commit on the host.
  - The rest of `.git` stays writable. Example: a worktree the session creates. Each
    `.git/worktrees/<name>/commondir` must read `../..`: Nyia checks at launch and session end, reports any other
    value, and its own git does not run there; your git in that worktree would obey it until you remove it.
  - A nested repository and a submodule's config stay writable in the box, because the project folder must
    stay writable. For these Nyia detects; it does not prevent:
    - **A host editor running git on the root during a session can still run what the session planted.** The
      report comes at session end and at the next launch, after that run. Example: in the box, `git init x`,
      `git add x`, then `core.fsmonitor=/tmp/p` in `x/.git/config`. An editor polling `git status` on the root
      runs `/tmp/p`.
    - At launch and session end, Nyia follows each index entry of mode 160000, and nested ones, and reports
      what those repositories can run: config keys, hooks, attributes, alternates. It also reads
      `.git/modules/*/config`. Example: `/path/repo/x/.git/config: sets core.fsmonitor = ./check.sh`.
    - It checks at most 128 nested repositories. Over that is a finding, and the rest are not checked.
    - A path that leaves the repository is reported and not read. Example: an index entry `../x`, or a
      `x/.git` file naming another repository.
    - A nested repository the index does not name is not checked. The root's `git status` does not enter it,
      but git run inside it obeys it. Example: `sub/.git/config`, with a host editor open on `sub/`. `git init`
      in a project with no `.git` is the same until the next launch shows it.

- **Extensions of the Herdr app.** The Herdr app offers the mods in `.herdr/mods/` of a repository's main checkout.
  Once you accept one, it runs on your host as you. So in every repository that a session can write, `.herdr` is
  read-only, as `.git/config` is. It applies when the app's folder exists on the host
  (`HERDR_APP_HOME`, else `herdr-app` in `XDG_CONFIG_HOME` or `~/.config`), or when the repository has a `.herdr`.
  A missing `.herdr` is then created empty. A link, or a file with a second hard link, in `.herdr/mods` stops the launch.
  - Weaker where a repository is seen through a parent folder that the session can write: a workspace member inside the
    root, or a main checkout below a mounted folder. The session cannot write its `.herdr`, but it can rename the whole
    repository folder and make a new one at the old name, with its own `.git` and `.herdr` (measured). The same holds for
    `.git/config`. A repository you launch in directly does not have this limit. Fix: keep members
    outside the root, and add a main checkout itself as a member instead of the folder above it.
  - Not covered: a repository nested in the project that is not a workspace member, whether it is there at launch or made
    in the session (`git init sub`), and a project that has no `.git` at launch.
    Herdr offers their mods when a terminal on the host is in that folder.
  - Not judged: what is in `.herdr/mods` already, for example written by a session before this version, or before you
    installed Herdr. Read a mod before you accept it.
- **Agents and skills copied into the assistant's config dir.** At each launch Nyia copies your agents and
  skills (`~/.config/nyiakeeper/agents`, `skills`) and the team's into `~/.config/nyiakeeper/<assistant>/`,
  which the box can write. The box cannot make that copy write anywhere else:
  - A link at `agents/`, `skills/` or one item there is refused and left alone; nothing is written through
    it. The warning: `Not propagating <what>: <path> is a link or not a real directory/file inside the
    assistant's config dir`. The fix: `rm -- <path>` (it removes the link, not what it points to), then
    relaunch.
  - Every write, delete and rename acts from inside the checked directory and never follows a link, at any
    level. A link swapped in during the copy is at worst removed as an entry; what it points to is not
    touched.
  - A skill is copied into a new directory inside `skills/`, checked, then renamed into place: all or nothing.
  - Limit: a directory the box renames while the launcher is inside it still receives the file. That stays
    in the config dir (a rename cannot leave the mount).
  - A sub-directory of a skill is created from inside its checked parent, so a directory swapped for a link
    between two levels cannot place it elsewhere.
  - The team directory may sit inside a project the box can write. Each team file is read from the team
    directory without following a link below it (and never by opening a FIFO), so an item swapped for a
    link after the check is refused, not read. The team directory's own path is trusted.
  - Your own sources (`~/.config/nyiakeeper/agents`, `skills`) are host files the box cannot reach; a linked
    skill or agent there is followed, as before.
  - Add-ons ([ADDONS.md](ADDONS.md)) are host scripts, so they are the one team payload that
    executes. They are off by default; own and team add-ons run only after you approved their exact bytes at a
    terminal, from a private copy made in one no-follow read. The launcher refuses any mount that equals,
    contains or lies inside `~/.config/nyiakeeper/addons/` or `addon-trust/` (and a source that lies below a
    writable mount with a changed path). No sandbox: an approved add-on has your rights.

- **Daily backup of the assistant's config dir**. The first launch of a day copies the config
  dir's top-level files (`.credentials.json` included) into `~/.config/nyiakeeper/<assistant>/.backups/<date>/`
  and keeps the newest 7. The box can write `.backups`. The backup cannot write, read or delete anywhere else:

  | Planted by the box | Result |
  |--------------------|--------|
  | `.backups` = a link or a file | no backup; warning `Config backup skipped: <path> is a link or not a real directory`; fix `rm -- <path>` |
  | `.backups/<date>` = a link or a file | no backup today; same warning; the link is not followed |
  | a dated link or file inside `.backups` | never pruned, never followed |
  | a top-level link, FIFO or dir | not part of the backup |
  | a top-level file swapped for a link or FIFO during the copy | the backup of that day is dropped (retried next launch) |

  - The copy is built in a stage dir inside `.backups`, checked, then renamed to `<date>`: all or nothing.
  - Backups are `0700` dirs and `0600` files.
  - One backup at a time per config dir: a kernel lock in Nyia's host run dir (outside the box). It has no
    timeout break; a crashed launch releases it.
  - Limit: an empty `<date>` dir that appears just before the rename is replaced by the backup (inside the
    config dir). The backups stay readable by the box, like `.credentials.json` itself.
  - Limit: backups protect against corruption, not against a box. A box can still suppress or delete
    backups inside the auth dir: an empty `<date>` dir present before the launch counts as done, and it
    can delete `.backups` itself. Do not count on them as a restore point after a hostile session.
    Dirs dated after today are ignored by the prune (never counted, never deleted).
  - The lock is refused when it is a link or not a regular file (warning, no backup), and it is placed
    outside the mounted project (a project at `$HOME` included).

- **Consolidated workspace members ([Workspace](WORKSPACE.md)).** Their Nyia files and AI files are hidden from the session, and a planted symlink at one of those paths refuses the launch.
  - The session can delete an rw member's `.nyiakeeper-workspace-member`. A direct launch then works and creates `.nyiakeeper/` in the member. Example: `ls -a` in the member shows it.
  - The session can create a hidden name that was absent at launch, such as `.claude/` in an rw member. The next launch hides it, and it can be committed in that session.
  - A planted marker only causes a refusal; the message gives the fix.

- **Not independently audited.** It's a solo, beta-quality project — use at your own risk.

## Shared team content: a structural shield, not content review

A [team directory](TEAM_SHARING.md) lets you share skills, personas, and prompt overlays. Shared content
is a **trust decision** — the same as pointing any AI tool at a shared repo; a teammate can commit
whatever they like, and no tool can tell you in advance whether a prompt's *text* is well-intentioned.
That is the git-shared-repo + AI threat model, not something specific to Nyia.

What Nyia *does* enforce, today, is that the **propagation mechanism cannot be abused**: when it brings a
shared skill/agent/prompt into an assistant, it refuses any item that is a **symlink** (top-level or
nested), a **special file**, or uses a **traversal / unsafe name** — so a shared source cannot smuggle a
link like `steal → ~/.ssh/id_rsa` to read files off your host. Copies are per-item atomic and never
overwrite your own content, and execute bits are stripped from copied data files. These are **structural**
protections (extensions are not a security boundary); they do **not** judge whether the content itself is
safe. On-device content review of shared skills/prompts (a guard model) is planned next.

*(Out of scope: hardlinks — a shared **Git** repo cannot carry one, so the sharing mechanism can't
introduce a hardlink to a host file; and a sub-microsecond validate→copy race on a locally-writable team
dir, which already implies local code execution.)*

## What a launch enforces

- **Fail-closed.** If a protection can't be applied — the egress firewall can't be built, a shallow-git
  history cutoff can't be prepared — the launch is **refused**, not silently downgraded.
- **Safe-parsed config.** Team and project config is read as plain `key=value` — no shell expansion,
  no command execution.
- An **object-isolated shallow `.git`** for history cutoff, so old commits stay contained.

## Verify it yourself

Check it on your own machine:

```bash
nyia exclusions list            # what will be hidden from the agent in this project
nyia exclusions test            # the Docker mounts a launch would use
```

After launch, excluded files show a `FILE EXCLUDED FOR SECURITY` placeholder inside the container,
while normal files stay readable.
