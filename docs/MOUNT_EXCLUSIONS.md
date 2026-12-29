# Mount Exclusions

Nyia Keeper hides sensitive files (API keys, certificates, cloud credentials) from the container using Docker overlay mounts — the agent sees a read-only placeholder, while the rest of your project stays fully visible. The built-in patterns below are a **starting point, not the finish line**: they catch the common cases, but only you know which files are sensitive in *your* project. **Review what Nyia will hide, and add your own private files before your first launch.**

> **Exclusion hides the *working* file, not old commits.** A secret that was ever committed is still
> recoverable from git history (`git show`, `git log -p`). To keep the container from reading old commits
> too, use [Git History Cutoff](GIT_HISTORY_CUTOFF.md).

## Default Patterns

The built-in exclusion list covers several categories of sensitive content:

**Cloud providers** -- `.aws/`, `.gcloud/`, `.azure/`, `.digitalocean/`, service account JSON files, AWS credential files, Azure publish settings, and more.

**SSH and certificates** -- `.ssh/`, `.gnupg/`, private keys (`*.pem`, `*.key`, `*.ppk`), certificates (`*.crt`, `*.csr`), and known-hosts files.

**Kubernetes and orchestration** -- `.kube/`, `.minikube/`, `.helm/`, kubeconfig files, and configs for K3s, Rancher, OpenShift, and Istio/Linkerd/Consul service meshes.

**Infrastructure as code** -- `.terraform/`, `.pulumi/`, Terraform state and variable files (`*.tfstate`, `*.tfvars`), and CloudFormation parameter files.

**CI/CD** -- `.jenkins/`, `.circleci/`, `.buildkite/`, GitHub Actions secrets, GitLab CI local variables, and ArgoCD/Tekton config files.

**Configuration management** -- `.ansible/`, `.chef/`, `.puppet/`, `.vagrant/`, Ansible vault files, Chef validation keys, and SaltStack configs.

**Package managers** -- `.npm/`, `.yarn/`, `.cargo/`, `.gem/`, `.m2/`, `.gradle/`, registry auth files (`.npmrc`, `.pypirc`), and language-specific credential stores. Package manager cache directories get writable tmpfs mounts so the container can use them without leaking data to the host.

**Environment and secrets files** -- `.env`, `.env.*`, `*secret*`, `*password*`, `credentials.json`, and similar patterns.

**Databases, message queues, and monitoring** -- connection configs for PostgreSQL, MySQL, Redis, Kafka, RabbitMQ, plus Datadog, New Relic, Prometheus, and Grafana configs.

**Shallow patterns** -- directories like `vault/`, `secrets/`, `credentials/`, `certs/`, and `backups/` are checked only at the project root and one level deep to avoid false positives inside dependency trees.

The full list is defined in `lib/mount-exclusions.sh` (functions `get_exclusion_patterns()`, `get_exclusion_dirs()`, `get_shallow_exclusion_dirs()`, and `get_exclusion_path_patterns()`).

> **Note:** the defaults exclude only genuinely sensitive files. Some ops-config filenames that merely *reference* secrets rather than contain them — `nginx.conf`, `config.yaml`, `.travis.yml`, `go.sum`, `ansible.cfg`, `docker-compose.override.yml` — are **not** excluded by default, so you can edit them normally; the certs/keys they reference stay excluded via `*.pem`/`*.key`/`*.crt`. If your project keeps a secret in one of these, re-add it with a custom exclusion (below).

## Custom Exclusions

Add your own patterns to `.nyiakeeper/exclusions.conf` at the root of your project. Edit this file **on the host** (your editor), when no session is running: inside the container it is a placeholder (see [Control files](#control-files)).

```
# Match anywhere in the tree (no '/' in the pattern)
*.secret
my-local-config.json
my-secrets/

# Root-anchored (the pattern contains a '/')
config/database.yml
docs/internal/

# Root-anchored with a leading '/'
/top-level-notes.txt
/src/sensitive.key

# Anywhere, at any depth including the root ('**/' prefix)
**/private-logs/
**/config/database.yml
```

Every launch creates this file (with a commented header) when it is missing. It is safe to commit (the generated `.gitignore` rule re-includes it) or to leave untracked.

Lockdown mode generates an exclude-everything config that you then whitelist:

```bash
nyia exclusions lockdown              # Scan project, generate exclude-everything config
nyia exclusions lockdown --force      # Overwrite existing config (backs up first)
nyia exclusions lockdown --workspace  # Apply to all RW workspace repos
```

Lockdown writes one root-anchored line per top-level entry (`/src/`, `/customer-data.csv`). Run it again when you add top-level files or directories: a new entry is not covered.

## Pattern Matching Rules

The forms below work both as an exclusion and, with a `!` prefix, as an override:

| Pattern | Kind | Matches |
|---|---|---|
| `.env` | file, anywhere | a file named `.env` at any depth, the root included |
| `secrets/` | dir, anywhere | a directory named `secrets` at any depth |
| `*.backup`, `key?.txt`, `[ab].pem` | file glob, anywhere | by name, at any depth |
| `config/database.yml` | file, root-anchored | only `<root>/config/database.yml` |
| `docs/internal/` | dir, root-anchored | only `<root>/docs/internal/` |
| `/notes.txt` | file, root-anchored | only `<root>/notes.txt` |
| `/src/` | dir, root-anchored | only `<root>/src/` |
| `**/token.txt` | file, anywhere | `token.txt` at any depth, the root included |
| `**/private-logs/` | dir, anywhere | `private-logs/` at any depth, the root included |
| `**/config/database.yml` | file, anywhere | `config/database.yml` at the root and under any directory |
| `**/a/b/` | dir, anywhere | `a/b/` at the root and under any directory |

**Key rules:**

- **No `/`** (or only a trailing `/`): matches by name, anywhere.
- **Contains `/`** (not just trailing): anchored to the project root.
- **Leading `/`**: root-anchored.
- **`**/` prefix**: anywhere, the root included.
- **Trailing `/`**: directories only. Without it, a pattern matches **files only**: `secrets` (no slash) does not hide a directory named `secrets` (unlike gitignore).
- **`#` at line start**: comment. Leading and trailing spaces and a Windows line ending are ignored.

**Wildcards:** `*`, `?` and `[...]` work. `*` can cross `/` (unlike gitignore). For most configs this makes no difference.

**Depth:** the scan goes 12 levels deep. A file inside 12 or more nested directories is not found by a file pattern. Exclude one of its parent directories instead, or set `EXCLUSION_MAX_DEPTH` in the host environment.

**Links:** what a link points to is hidden too, when it is inside the project. Three cases:

- **The link's own name matches.** With `.env -> envs/production`, the file `envs/production` is hidden, at any depth and also in a dependency directory. The launch prints one line that names the link and the target. A `!` line on the link's name (`!/.env`) keeps that link from hiding anything.
- **A file below a linked directory matches by its path.** With `config -> vendor/config` and the line `config/prod.key`, the file `vendor/config/prod.key` is hidden.
- **The target is a place the scan does not reach by itself** (in a dependency directory, or much deeper than the link). It is scanned for this link.

To show such a file again, write the `!` line with its real path (`!vendor/config/prod.key`). A project with thousands of such links refuses to launch, with a message that names some of them, and never hides only a part.

`**` in the middle of a pattern also stands for nothing: `a/**/b` matches `a/b`, `a/x/b` and `a/x/y/b`.

**Quotes:** as in earlier versions, a matching pair of quotes is removed (`"my notes.txt"` is the name `my notes.txt`). So a name that really contains a pair of quotes or apostrophes, such as `it's a 'test'.key`, cannot be written as is: it becomes `its a test.key` and the file stays visible. Escape each quote with a backslash (`it\'s a \'test\'.key`) or use a glob (`it?s*.key`). A single, unpaired apostrophe (`it's.key`) is kept as written.

**Dependency directories** (`node_modules`, `vendor`, `site-packages`, `__pycache__`, `.venv`, `venv`, `target`) are not searched inside. A directory pattern that names one hides it like any other directory: `node_modules/` and `**/vendor/` hide every such directory the scan reaches (5 levels deep), and `/vendor/` only the one at the root. What is **inside** a dependency directory is mostly not checked: a file pattern never hides a file in it (`node_modules/pkg/.env` stays visible), and a name-only directory pattern (`private-logs/`) never hides a directory in it. Path forms (`/node_modules/pkg/`) still work there. To keep a secret there out of the container, hide the dependency directory itself. With the `node` flavor, Nyia already replaces `<root>/node_modules` with an empty container-only directory.

**Deep scan (opt-in).** To see what is inside the dependency directories, run `nyia exclusions list --deep`: it searches them once, with every pattern, and lists what it finds there under its own heading ("Found inside dependency directories"). It writes nothing, and it does not change what launches hide. To make every launch search them too, set this on the **host**, in `~/.config/nyiakeeper/config/nyia.conf`:

```
NYIA_EXCLUSIONS_DEEP_SCAN=true
```

Only this global file counts: the project's `.nyiakeeper/nyia.conf` is ignored for this setting, because a session can write it. The file is read as text, never run. With the setting on, a launch prints one line saying so. It costs time on every fresh scan: on a test project with about 50,000 files in `node_modules`, a fresh scan took 1.3 to 2 seconds longer (GNU find; more with a long project path). The cache records the scan mode, so a cache made in the other mode is not reused: the launch scans again.

**Built-in patterns that contain a `/`** (`.gem/credentials`, `group_vars/*/vault`, ...) match that path at any depth, the root included.

**Case:** on macOS and on Windows (WSL2) projects, matching ignores case, for exclusions and `!` overrides alike. On Linux it is case-sensitive.

## Override Patterns

To keep visible a file or directory that is hidden by default, prefix the pattern with `!`:

```
# Keep .aws/ visible (overrides the built-in exclusion)
!.aws/

# Keep a specific key file visible, anywhere
!deploy-key.pem

# Root-anchored: only <root>/config/credentials.json
!config/credentials.json

# Anywhere, the root included
!**/fixtures/test.key
```

Overrides follow the **same rules** as exclusions (table above).

### A file inside an excluded directory cannot be re-included

As in gitignore, a `!` line cannot make a file visible when one of its parent directories is excluded. The directory is replaced as a whole, so its files never reach the container. `nyia exclusions list` (and a launch with `--verbose`) prints a warning for such a line:

```
'!**/secrets.nix' cannot apply to secrets/secrets.nix: its parent secrets/ is excluded; use '!secrets/' to re-include that directory
```

Example: with `secrets/secrets.nix` and `docs/secrets-setup.md` in a project, this config makes `docs/secrets-setup.md` visible but not `secrets/secrets.nix`, because `secrets/` is a built-in excluded directory:

```
!**/secrets.nix
!**/secrets-setup.md
```

Add the directory override to make `secrets/secrets.nix` visible too:

```
!**/secrets.nix
!**/secrets-setup.md
!secrets/
```

Keep the `!**/secrets.nix` line: `secrets.nix` also matches the built-in file pattern `*secret*`. With `!secrets/`, the directory is no longer hidden as a whole, so its files are checked one by one: a file that matches a built-in or user pattern (another `*secret*` file, a `*.key`) stays hidden, and **every other file in `secrets/` becomes visible**. Check the result with `nyia exclusions list`.

A `!` line committed in a shared `exclusions.conf` applies to everyone who pulls it. Review changes to that file like code.

## Built-in security exclusions (non-overridable)

A small set of raw secret files is **always** stubbed inside the container and **cannot** be
force-included with `!`:

- `.nyiakeeper/private/creds/env` (and the legacy `.nyiakeeper/creds/env`)

These hold credentials that Nyia parses **on the host** and forwards into the container as
allow-listed environment variables — no in-container code reads the raw file — so stubbing it is
safe defense-in-depth and prevents the raw credential file from being read inside the container
(for example by an automated reviewer). The stub applies on **every** launch: even with
`--disable-exclusions` / `ENABLE_MOUNT_EXCLUSIONS=false`, on cache hits, and regardless of
`exclusions.conf` (a `!` re-include does not un-stub it). Files that Nyia genuinely reads
in-container — `.nyiakeeper/private/network-allow.conf` (egress firewall) and
`.nyiakeeper/cli-runner-access/id-runner` (sidecar SSH key) — are deliberately **not** stubbed.
_(Plan 314.)_

## Control files

`exclusions.conf` and [the cache](#the-cache) decide what the next launch hides. In a project's own session (session, reviewer or worker, exclusions on or off), no container can change them:

- **`.excluded-files.cache`** is the cache from the run dir, mounted **read-only** at this path. Nyia's container startup reads it to keep the placeholders out of `git status`.
- **`exclusions.conf`** and **`.cache-meta`** are replaced by a placeholder that says the file is hidden. An assistant cannot read or edit your exclusions; **edit `exclusions.conf` on the host**, when no session is running.
- **`.nyiakeeper/`** is mounted onto itself, so a container cannot rename it to get around the mounts above. Other files in `.nyiakeeper/` (plans, context) stay writable.
- A `!` line cannot remove these protections.

Every launch creates `.nyiakeeper/`, `exclusions.conf` (with its commented header), the cache and `.cache-meta` when they are missing, **even with exclusions disabled**. The conf is safe to commit or to leave untracked. The cache and `.cache-meta` are covered by the generated `/.nyiakeeper/*` ignore rule (in `.gitignore`, or in `.git/info/exclude` with `hide_footprint=local`; see [Configuration](CONFIGURATION.md#hiding-nyias-footprint-hide_footprint)).

A directory the host cannot read (for example after `chmod 000`, or a root-owned database volume) is **hidden from the container as a whole**: Nyia cannot check what is inside it. The launch says how many such directories it hid (`--verbose` names them). A `!` line does not re-include one: make it readable on the host.

A launch is **refused** (with a message that says what to fix) when, on the host:

- `.nyiakeeper` or one of the three control files is a symbolic link, or not a regular file or directory. This applies even with `--disable-exclusions`. Replace the link on the host.
- a control file has a second hard link. Check its content, then remove the other name (the message gives the `find ... -samefile` command).
- the project directory or `.nyiakeeper/` is read-only and a control file is missing. Nyia must create the files before a container starts. Run `chmod u+w` on it.
- a file name contains a newline, another control character, `,` or `:` directly at the project root. The same name deeper in the tree is hidden by replacing its parent directory. Rename or delete it.
- the scan could not read part of the tree and found no unreadable directory that explains it (for example, a directory changed during the scan). Run the launch again.

### Changes to `exclusions.conf` need your approval (Plan 388)

A `git checkout` of a session's commit, or a session of an outer project, can change a conf. So Nyia
keeps the last approved content on the host (outside the project) and compares at each launch:

- Only new plain patterns (more hidden files): used, and recorded as approved. No question.
- A new `!` line, a removed, changed or moved line: asked once, in a terminal. "y" uses the file and
  records it. "n", or no terminal: the approved lines plus the new plain patterns apply (the `!` lines
  and removals are ignored), with one notice line. With no approved copy yet, every `!` line is ignored.
- `nyia exclusions list` shows what a launch would hide. It asks nothing and records nothing.

A directory inside the project that has its own `.nyiakeeper/` (a nested project you also open on its
own) gets the same control-file protections in the session. Its conf is checked the same way, for its
own launches.

## Workspace Mode

In [workspace mode](WORKSPACE.md), each repository can have its own `exclusions.conf`:

```
repo1/.nyiakeeper/exclusions.conf    # Applied to repo1 mount
repo2/.nyiakeeper/exclusions.conf    # Applied to repo2 mount
workspace/.nyiakeeper/exclusions.conf  # Applied to main workspace
```

The same built-in patterns apply to every repository independently. Both read-only (`ro`) and read-write (`rw`) mounts receive exclusions. When one mounted directory sits inside another, its exclusions also apply on the path through the outer mount.

Every `rw` repository gets the same [control-file](#control-files) protection as the workspace root (its conf and `.cache-meta` are placeholders; repositories have no cache). When an `rw` repository has no `.nyiakeeper/`, the launch creates it with `exclusions.conf` (commented header) and `.cache-meta`, before any container starts, even with exclusions disabled. Why: a repository's own conf is applied, so a session could otherwise create one for the next launch. An `rw` repository is one the assistant works in, so the standard conf belongs there, as at the root. A repository that is not for assistant work should be listed read-only (`ro`) in `workspace.conf`: Nyia writes nothing into an `ro` repository, unless it lies inside an `rw` mount (for example inside the workspace root). There the assistant can write to it through the outer mount, so it gets the same conf and protection (unless the outer mount hides it, or you can neither write nor change the permissions of that directory, so no session can either). When the launch creates a repository's `.nyiakeeper/`, it also adds `/.nyiakeeper/` to that repository's `.git/info/exclude` (local, never committed), so `git status` stays clean and `git add -A && git commit` works in the container. It does not run git for this, skips a repository whose `.git` is a file (a worktree or submodule), and writes nothing through a link. The launch is refused when a repository's `.nyiakeeper` is a symbolic link or not a directory, when a control file in it has a second hard link, or when an `rw` repository's directory is not writable for you (make it writable, or list it `ro`).

## CLI Options

### Disable for one session

Pass the `--disable-exclusions` flag to bypass all exclusions for a single session:

```bash
nyia-claude --disable-exclusions
```

The container will see every file in your project, including secrets. Use this only when you explicitly need the assistant to access excluded content.

### Disable via environment variable

Set the `ENABLE_MOUNT_EXCLUSIONS` environment variable to `false`:

```bash
ENABLE_MOUNT_EXCLUSIONS=false nyia-claude
```

This has the same effect as `--disable-exclusions`.

## Troubleshooting

### Why is my file hidden?

Run with `--verbose` to see every file and directory that gets excluded:

```bash
nyia-claude --verbose
```

The output will show lines like:

```
Excluding file: path/to/my-file.pem
Excluding directory: .aws
Override: keeping file visible: deploy-key.pem
```

Look for your file in the exclusion output to understand which pattern matched it. The verbose launch also prints the warning for a `!` line that cannot apply (see [above](#a-file-inside-an-excluded-directory-cannot-be-re-included)).

### How do I check what is excluded?

```bash
nyia exclusions list             # What the next launch hides (per repo in a workspace), and '!' lines that cannot apply
nyia exclusions list --recreate  # Rebuild the cache now with the launch's own scan, then list
nyia exclusions list --deep      # Also search inside node_modules, vendor, .venv ... (once, writes nothing)
nyia exclusions patterns         # Every pattern, with its anchoring
nyia exclusions status           # Whether exclusions are enabled, and the config files
```

`nyia exclusions list` runs the same scan as a launch and never changes the cache.

### A file I need is being excluded

1. Check which pattern matched it (use `--verbose` or `nyia exclusions list`).
2. Add an override to `.nyiakeeper/exclusions.conf` on the host:
   ```
   !the-file-i-need.json
   ```
   If the file is inside an excluded directory, override the directory (`!dir/`), see [above](#a-file-inside-an-excluded-directory-cannot-be-re-included).
3. Start a new session: the file is visible in the container.

### The cache

A launch saves its scan in Nyia's host-private run dir, outside every mounted directory: `~/.config/nyiakeeper/run/project-<sha256 of the project path>/excluded-files.cache` by default, with its `cache-meta` beside it. No container can reach it, including one that mounts this project as a workspace repository or inside a larger project.

`.nyiakeeper/.excluded-files.cache` and `.nyiakeeper/.cache-meta` are copies with the same content. The first is where the container sees the cache (read-only). Nyia never decides anything from them, so editing them changes nothing. 
Every launch scans the project again; the saved list is never used to decide what to hide. So a secret file or a link made a second ago is seen. A project's `exclusions.conf` is still read from the project: a session with write access to a member or nested project's `.nyiakeeper/` can change that conf for the next launch. `nyia exclusions list --recreate` writes the list now, without a launch.

## Security Model

Mount exclusions protect the filesystem inside the container by replacing excluded files with placeholder stubs. Understanding what they protect — and what they don't — is important for managing secrets effectively.

### What exclusions protect

Files that are **not in git** and should not be: `.env` files listed in `.gitignore`, local credential files, private configs that were never committed. For these files, the protection is effective:

| Layer | What it does | Protects against |
|-------|-------------|-----------------|
| Placeholder stubs | Replaces real files with empty stubs in the container | AI reading file content |
| Control files | The cache lives outside the project and is mounted read-only, the conf and `.cache-meta` are stubs, `.nyiakeeper/` cannot be renamed | A session changing what the next launch hides |
| Host launch checks | Refuses a symlinked, hard-linked or oddly named control file; host writes under `.nyiakeeper/` (launch, `nyia plans migrate`) refuse a planted link, with one exception (see Known limits) | A session planting files for the host to trust or overwrite |
| Skip-worktree | Hides placeholders from `git status` and `git add` | Accidental staging of stubs |
| Pre-commit guard | The image runs it before the repository's own pre-commit hook (nothing is written to `.git/hooks`). Refuses a commit that holds placeholder text, or that changes, deletes or renames a file on the session's list of hidden files. A new placeholder that `git add -A` staged is left out of the commit, with one line | **Accidental** commit of a stub, or of the deletion of a hidden file (advisory, see below) |
| System prompt | Instructs AI not to access excluded paths or their git history | AI curiosity |

The AI never sees the real content of a hidden file.

During a merge, cherry-pick or rebase, a hidden file may take the other side's version: that is real content from git. The guard covers the member repositories of a workspace too.

Nyia writes the names it hides from `git status` in `.git/nyia-skip-worktree` and undoes exactly those at exit. A `skip-worktree` flag you set yourself stays. After a crash, the next session of the project undoes them. Flags left by a crashed session of beta.27 or older are not on that list: `git ls-files -v | grep '^S'` shows them, `git update-index --no-skip-worktree <file>` clears one.

The pre-commit guard is **advisory**: it stops accidents, not a hostile session. Inside the container, `git commit --no-verify` or `git -c core.hooksPath=...` gets around it. The real guarantee is on the host: the launch checks and the mounts, which nothing inside the container can change.

### What exclusions don't protect

**What Nyia takes care of, and what it does not:**

| Where the secret is | Nyia's part |
|---|---|
| In a local file that git does not track | Nyia hides it. This is the supported case |
| In a file that git tracks | Nyia hides the copy in the project folder, and helps to avoid accidents (skip-worktree, pre-commit guard, placeholders in git worktrees). The content stays readable in `.git`: this is a limit, not a bug |
| In a file that git-crypt encrypts | Nyia hides the copy in the project folder and the key in `.git/git-crypt`. In `.git` the content is encrypted |
| In git history | Yours to clean: rewrite the history, change the secret, or set a [Git History Cutoff](GIT_HISTORY_CUTOFF.md) |

Files that were **ever committed to git history**. The `.git/` directory is mounted read-write inside the container (required for branch operations, commits, pushes, etc.), except its `config`, `hooks` and `commondir`, which are read-only. If a sensitive file was committed even once, the AI can access the original content through many git commands:

```bash
git show HEAD:.env          # Shows committed content
git checkout -- .env        # Restores real file, replacing placeholder
git restore .env            # Same as above
git log -p -- .env          # Shows full diff history with content
git reset --hard            # Restores all files from last commit
```

This is a **fundamental limitation** of any system that mounts `.git/` read-write. Blocking individual git commands is impractical — git has too many ways to surface file content (`checkout`, `restore`, `reset`, `merge`, `rebase`, `cherry-pick`, `stash pop`, etc.), and blocking them would break normal git workflow.

### A committed `exclusions.conf` and branch switches

Inside the container, `.nyiakeeper/exclusions.conf` is a read-only placeholder, so no session can change what the next launch hides. If your team **commits** that file and another branch changes it, then inside the container `git checkout <branch>` (or a `git pull` that touches the file) stops with:

```
error: Your local changes to the following files would be overwritten by checkout:
	.nyiakeeper/exclusions.conf
```

`git stash` does not help ("No local changes to save"). This is expected: to switch to such a branch, exit the session and switch that branch on the host, then start a new session. Branches that do not change the file switch normally.

### The `.git/` folder, and finding secrets by content

Nyia never scans a folder named `.git`, at any depth. It is git's own database. A branch, a tag or a log is a file there, and a placeholder over it breaks git in the container.

Hiding parts of `.git/` protects nothing. Committed content sits in the object store, whatever the file name is. A pattern in `exclusions.conf` that names `.git` or something inside it is ignored, with one warning line.

Hiding works by file NAME only. It does not find a password or a token written inside a code file or a configuration file.

[Gitleaks](https://github.com/gitleaks/gitleaks) finds secrets by content, in files and in git history. It is a good way to audit an existing repository BEFORE you open it with any LLM tool, Nyia or not.

`nyia exclusions audit` runs Gitleaks for you and offers to hide the files it flags:

```bash
nyia exclusions audit            # the project in the current folder (or: audit <path>)
```

- Gitleaks runs from its official image (`ghcr.io/gitleaks/gitleaks`, pinned by version and digest in Nyia's source). Nyia does not ship it. The first run asks once before it pulls the image (about 25 MB); with no terminal, or an answer other than `y`, nothing is pulled and the manual `docker pull` line is shown.
- The scan has no network, mounts the project read-only, and runs as your user with all capabilities dropped. Only the built-in Gitleaks rules are used: a `.gitleaks.toml`, a `.gitleaksignore` or a `gitleaks:allow` comment in the project cannot hide a finding.
- It lists, per file, the path, the rule names and the number of findings. It never shows a secret value or the matched line, and it never prints or saves the scanner's own error output. A scan that fails is reported as failed, never as clean.
- It then shows one root-anchored line per file that is not hidden yet and asks once: `[A]dd all`, `[E]dit` (the lines open in your `$VISUAL` or `$EDITOR`) or `[D]iscard`. Add all writes one marked block at the end of `.nyiakeeper/exclusions.conf`, after a backup (`exclusions.conf.bak.<time>`). A new plain line needs no approval at launch; it applies at the next launch. A second run proposes only the files that are not hidden yet.
- Hiding a file hides ALL of it from the assistant. For a code file, the better fix is to move the secret out of the file.
- A file more than 5 folders deep cannot be hidden by a file line. It is listed apart: hide a parent folder by hand.
- A last line reports the git history: how many findings it holds (current files included) and the date of the newest one. If the history holds secrets, think about `git_history_cutoff` (below). Nothing is written for it.
- Known limits: it is a helper, not a guarantee (Gitleaks misses secrets); it audits the project folder only, not each repository of a workspace; the publisher says Gitleaks is feature complete and moves to a successor. Run it on the host, with no session running.

Old history may hold secrets while the recent history is clean. Then set a history cutoff, so the assistant sees only the clean part: see [Git History Cutoff](GIT_HISTORY_CUTOFF.md) (key `git_history_cutoff`). Choose a date at or after the commit that removed the last secret.

### User responsibility for git history

If a secret was committed to git, you have several options:

- **Rewrite history**: Tools like `git filter-repo` or `BFG Repo-Cleaner` can permanently remove sensitive files from all commits.
- **Git-level encryption** (for example git-crypt): `.git` then holds the file encrypted, and `git show HEAD:.env` returns encrypted data. **This is not full coverage in an unlocked repository**: git-crypt keeps its key as a plain file in `.git/git-crypt/keys/`, and a session can read `.git`. With that key it can decrypt the file. To keep it out of reach, lock the repository (`git-crypt lock`) before you start a session. The image does not contain git-crypt, so in a session a new worktree, or a switch to a branch that changes an encrypted file, stops with `smudge filter git-crypt failed`.
- **Rotate secrets**: If a secret was exposed in git history, consider it compromised and rotate it regardless of other mitigations.

### Best practice

Avoid committing sensitive files to git in the first place. Use `.gitignore` alongside mount exclusions — this way, exclusions protect the working-tree copy and there is no git history to worry about.

### Known limits

- **A git worktree made in a session holds placeholders; other copies made by git hold the real files.** With `git worktree add`, or an assistant's own worktree option, each hidden file is a placeholder that names its git object. Git keeps the real content through merge, rebase, stash, switch and commit. Git refuses an edited placeholder and an open conflict in a hidden file, with the command to use. New content that a session writes in place of a placeholder and never commits can be lost in a conflict (`git checkout -m`, `git stash pop`). What this does not cover:
  - `git show`, `git clone` and `git archive`: the content stays in `.git`, and they give the real files;
  - a file that exists only on another branch: it is not on the list of hidden files, so it is written;
  - a path where the project's own `.gitattributes` sets a `filter` (`* -filter`, git-lfs, git-crypt): that one wins;
  - a submodule checked out inside a worktree; a worktree made in a `--shell` container; a worktree that was there before the session.
  A test that reads a hidden file fails in a worktree, as it does in the main folder. The filter prevents accidents: a session that wants to read `.git` can.
- **git-crypt.** In an unlocked repository git-crypt keeps its key as a plain file in `.git/git-crypt/keys`. When exclusions are on, each launch hides every folder named `git-crypt` that has a `keys` folder: anywhere in a `.git` folder (submodules too), and elsewhere in the project and the workspace members. Outside `.git` it looks as deep as the scan for hidden files, and with the same dependency folders left out. A session that moves a repository to a place outside that range makes the next launch show its key (see the limit on moved files below). A key that appears while a session runs (you type `git-crypt unlock` on your computer) is readable until the next launch: stop the sessions of that project first. So in a session `git-crypt` finds no key. A git command that must do so for a file stops with an error: a checkout that changes it, `git add` of a new version, `git worktree add`, and `git status` when git wants to compare that file again. This is so even when you add the `git-crypt` program to your image. Do that work on the host. Your files on the host do not change. A launch stops, with the path, when it cannot read a part of a `.git` folder, or finds a link in place of `modules`, `worktrees` or `git-crypt`, or finds a key below a folder name that Docker cannot mount (with `:` or `,`). A key you exported to another place is a file like any other: add its name to your exclusions. The decrypted files themselves are hidden only if a pattern names them.
- **Editing a hidden file on the host while a session runs.** Most editors, `git pull`, `git checkout` and `mv` save a file by replacing it (a rename). A running session then sees the **new** content of that file: a rotated secret, an edited `.env`, or `exclusions.conf` (which that session can then also edit for the next launch). Edit secrets and `exclusions.conf` only when no session is running, or restart the sessions afterwards.
- **The project-root `.gitignore` upkeep no longer follows a link a session planted:** a linked `.gitignore`, or a linked `.git/info` directory, is refused and left untouched. The one exception is the fallback writer used only when Nyia's `footprint-policy.sh` library is missing from the install. The legacy `.nyarlathotia/` migration and the git-history cutoff re-clone no longer do. The migration runs on every launch, because a session can create `.nyarlathotia/`. It refuses a linked directory, skips links inside it, copies only the files `.nyiakeeper/` does not already have, and does not keep executable bits; a file others cannot read is copied private. The git-history cutoff shallow is no longer in the project at all (see below).
- **Docker resolves each mount source when the container starts, and follows a link.** So the git-history cutoff shallow is kept in Nyia's host-private run dir, which no container can see, and every launch re-checks its mount sources right before `docker run`. A source must still exist and not be a link. A source inside another mounted directory (the `.nyiakeeper/` self-bind, the cache, a workspace repository inside the root) must have no link below that directory. Otherwise the launch is refused. The re-check narrows the window but does not close it: a session that swaps a source in the fraction of a second between the check and Docker reading it can still win. The re-check cannot see directories that only another running container mounts: for example, a project inside a workspace root that a session is using. Do not launch a project while a session of an enclosing workspace runs.
- **A session can move a hidden file to a place where the scan does not look**, and the next launch shows it: into a dependency directory (`vendor/`, `node_modules/`; the deep scan does look there), into `.git/`, or deeper than 12 levels. A linked directory that itself lies inside a dependency directory is found only when another link leads there. A path that goes through a link and then up (`link/../other`) is not followed. When that matters, hide the directory at the top level of the project: that one cannot be moved from the container.
- **A name that matches a pattern and is not valid UTF-8** (`cl\351.key` from an old Windows archive) cannot be hidden by Docker. The launch hides its parent directory, or refuses to start when the file is at the project root. Rename it on the host.
- **A committed `exclusions.conf`** can stop `git checkout` inside the container (see [above](#a-committed-exclusionsconf-and-branch-switches)).
- **Read-only projects** do not launch until Nyia can create its control files (see [Control files](#control-files)).
- **A project path that contains `,`** cannot be launched (the read-only cache mount refuses it).
- **Names with paired quotes** need escaping in `exclusions.conf` (see [Pattern Matching Rules](#pattern-matching-rules)).
- **Speed.** Each excluded directory adds work for every file checked. A project with a very large number of excluded directories (for example, planted by a session) launches slowly.
- **Workspace repositories**: a tracked file that is hidden in a workspace repository shows as modified in that repository's `git status` (the hook refuses to commit it). `nyia exclusions list` shows each mounted directory at its own mount only, not on the path through an outer mount.

### What happens on upgrade

- The first launch rewrites the list of hidden paths (format v7).
- If your `exclusions.conf` has `!` lines, that launch prints a one-time notice: `!**/` overrides used to be ignored, and **now take effect**. Check them with `nyia exclusions list`: they may make files visible that were hidden before.
- A directory pattern that names a dependency directory (`node_modules/`, `**/vendor/`) now hides it; before, it hid nothing. Each `rw` workspace repository (and each `ro` one inside an `rw` mount) gets a `.nyiakeeper/exclusions.conf` when it has none.
- Patterns with a leading `/`, `**/` patterns at the project root, `**/a/b` patterns, lockdown configs and the built-in patterns that contain a `/` now hide what they say. Before, they hid less (lockdown configs hid nothing).
- Restart running sessions: a session started before the upgrade does not have the new control-file protections. Update the image too: the git protection of workspace repositories is part of the image.
