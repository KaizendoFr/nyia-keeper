# Git History Cutoff

Limit how much git history the assistant container can see. When a cutoff is set,
Nyia Keeper mounts a **protected, object-isolated shallow `.git`** over the real one,
so the assistant has recent history (to work effectively) but **cannot read commits
before the cutoff** — where un-rotated secrets may still live in old blobs.

> Threat model: an assistant that can run `git log -p`/`git cat-file` over full
> history can read secrets that were committed and later removed. The cutoff removes
> those objects from what the container can reach. Network egress is **not** part of
> this threat model (a user cannot exfiltrate by accident); see the egress policy
> feature for that.

## Quick start

```bash
# Set a cutoff date (anything before it is hidden from the assistant).
nyia config project git_history_cutoff=2025-01-01

# Launch as usual — the protected shallow .git is built and mounted automatically.
nyia-claude

# After the session, review what the assistant committed:
nyia git-history status
nyia git-history reconcile            # read-only review (diff vs your real branch)
nyia git-history reconcile --apply    # import into refs/nyia-shallow/<branch> (or refs/nyia-shallow-next/...)
```

## How it works

1. **Build** — before the container starts, nyia clones the repo with
   `git clone --no-local --shallow-since=<cutoff>` over `file://`. `--no-local` is
   load-bearing: a plain local clone would hardlink or set `objects/info/alternates`
   back to the full object store, re-exposing every object. The origin remote is then
   stripped so `git fetch --unshallow`/`--deepen` cannot recover pre-cutoff objects.
2. **Verify (fail-closed)** — the build is rejected unless it is genuinely isolated:
   no alternates, `.git/shallow` present, no remotes. On any failure the half-built copy
   is removed and **the launch is refused** — nyia never falls back to the full `.git`.
3. **Mount** — the shallow `.git` is layered over the container's project `.git`
   (`-v <shallow>/.git:<project>/.git:rw`). The working tree stays the real project;
   only history is truncated.
   Staged changes of your repository show as staged in the box. When your index holds content that the
   shallow does not have (a staged new or changed file, an unresolved merge), the box gets the index of its own
   HEAD instead, the launch says so in one line, and those changes show as unstaged there. Your own index is
   never written.
4. **In-container backstop** — the entrypoint asserts the mounted `.git` is shallow
   and alternate-free when a cutoff is active, and refuses to run otherwise.

The shallow lives on disk in Nyia's host-private run dir, outside the project
(`~/.config/nyiakeeper/run/git-shallow-<id>/` by default; `nyia git-history status` prints
the path). It is persisted, so a crash mid-session loses nothing. **Nyia never deletes a
shallow.** When a launch builds a new one, the old one is renamed to a sibling
(`git-shallow-<id>.moved-<time>-<random>`) and kept: a container that still runs on it
keeps writing there, and `status` and `reconcile` list and import those commits too. Only you remove a
moved folder (`rm -rf`), when no session uses it and you no longer need it. It used to be
`.nyiakeeper/git-shallow/`, but a running session can rename that directory and put a link
in its place, and Docker follows a linked mount source, so the next launch would have
mounted a host folder of the session's choosing. Reconcile pending commits before you
upgrade; an old `.nyiakeeper/git-shallow/` is no longer used and can be deleted.

### The oldest retained commit must already be secret-free

git stores each commit's **full tree**, so a commit still references the secret blob as
long as the file existed *at that commit*. The precise rule is: **the secret leaks if
any retained commit's tree still contains it** — equivalently, the *oldest retained*
commit must already be secret-free.

So a cutoff *date* is not enough on its own: if the secret was removed in commit `R`,
a cutoff that still retains an **intermediate** commit between the secret's
introduction and `R` will leak (that commit's tree holds the secret). Cut **at or after
`R`** so the oldest retained commit is the cleanup commit (or later) — not merely "some
date after the secret was added." When in doubt, choose a cutoff that excludes every
commit up to and including the last one that still contained the secret.

## The assistant's commits: review, reconcile, recover

Because the container writes to the shallow `.git`, the assistant's **new commits land
in the protected shallow, not your real repo**. They attach cleanly (SHAs match),
but importing them is always an **explicit, reviewed action — never automatic**.

| Command | What it does |
| --- | --- |
| `nyia git-history status` | Show the cutoff, every shallow (the current one and those moved aside), the pending commits (one line per branch, one for a detached HEAD, one with the number of stash entries) and the imports that are not yet merged into the real branch. It also prints how many set-aside folders there are and how much disk they use, and, for each one with nothing pending, the exact `rm -rf -- <path>` line you may run yourself (Nyia never runs it). In a workspace it prints `pending=`, `unknown=` and `imported-not-merged=` per repo. |
| `nyia git-history reconcile` | **Review (default, read-only):** list pending commits + `git diff` vs your real tip. No writes. |
| `nyia git-history reconcile --apply` | Import the pending commits of the **current branch** into `refs/nyia-shallow/<branch>` (namespaced, non-forced, one atomic ref write). Your real branches, working tree and stash are untouched; it prints a command you run yourself (see below), and names everything it did not import. |
| `nyia git-history reconcile --discard` | Set the protected sessions aside under a name the scans skip (`.discarded-...`). **Nothing is deleted**: you remove the folder yourself. The real repository is never modified. |
| `nyia git-history rebuild` | Rebuild the shallow — **only when nothing is pending and the pending check could run**. The old shallow is moved aside, not deleted. |

### What is pending

A commit of the protected session is **pending** while no ref of your repository (branch, tag, stash,
`refs/nyia-shallow*`) reaches it. That the object is already in your repository does not count. Pending
work is looked for on every branch of the session, on a detached HEAD, on its other refs and in **every
stash entry**. The helper commits Git makes for a stash are not counted. A commit on two branches counts on
each line and once in the total. A commit you took over by merge is no longer pending; one you cherry-picked
has a new id, so the original still is. The same holds for your own commits: if you amend or rebase a commit
that the session was built with, the old one shows as pending until the folder is removed.

Commits that nothing in the session reaches any more (after a `git reset`, or a detached HEAD that was left)
are not counted.

When the check cannot be done (a Git command fails, an object is missing, a ref is broken), the answer is
"unknown", never "nothing pending": no `rm` line is printed and the folder stays.

### Getting the other work back by hand

`--apply` imports the current branch only. For each other branch, a detached HEAD and each stash entry it
prints a command of this form, with the paths and names filled in:

```bash
GIT_NO_LAZY_FETCH=1 git -C <project> fetch --no-tags <folder>/.git <commit> && git -C <project> branch nyia-kept/<name> <commit>
git -C <project> stash apply <commit>     # only for a stash entry, when you want its changes
```

`<folder>` is the protected session, current or set aside; `nyia git-history status` prints it, and a launch
that sets aside a session with pending work says where it went. The folder was written by the box: use an up
to date Git.

`--apply` prints one command, pinned to the commit it imported. It rechecks when you run it:
nothing staged, you are on the same branch, HEAD is an ancestor of the import; only then it runs
`git reset --mixed <commit>`. If a check fails it runs nothing and says: commit or stash your work,
then run this command again. Known limit: a second git process that stages between the recheck and the
reset is not protected.

**A second `--apply`** (after a later session): when the import already in
`refs/nyia-shallow/<branch>` is merged into your branch, the new import replaces it. Otherwise the new
import goes to `refs/nyia-shallow-next/<branch>/<n>` and the old ref stays as it is. `status` lists every
import not yet merged ("imported, not merged"), not "Pending: none". A branch name that clashes with an
existing ref (`topic` and `topic/x`) makes `--apply` stop and name both refs; both imports stay.

The commands read the shallow on a private copy that holds only regular files and directories and
no pointer out of it (alternates, commondir). A shallow with a link, a FIFO or such a pointer is shown as
"pending unknown" and is left as it is; the check has a time limit. Text of the assistant's commits (subjects,
diffs) is printed with terminal control characters removed.

A shallow that holds a replace ref (`refs/replace`) or `info/grafts` is refused the same way: git could show
one commit's content under another's name. To get such commits back, look at the folder yourself (set aside by
Nyia, never deleted) with your own git, or ask the assistant to re-commit them without replace refs.

After each session, if pending commits exist, nyia prints a summary + the reconcile
command. It does **not** modify your real repo.

### Crash recovery (non-blocking)

If nyia or the assistant died mid-session, the shallow `.git` is intact on disk. On the
next launch nyia detects pending commits, **says so in one line**, and, when the cutoff is the same,
**reuses the existing shallow** (new commits stack on top). The box then does not see commits you made on
the host since. When the cutoff changed (or the shallow cannot be verified), the shallow is moved aside, a new
one is built, and the line names `nyia git-history reconcile`. Either way nothing is deleted.
A `rebuild` over pending commits is refused, never the launch itself.

The pending check walks the session's history since the cutoff, then asks your repository once which of
those commits its refs reach. That second step can walk history older than the cutoff, so its time grows with
the size of your repository, not only with the cutoff.

If you remove a project's cutoff, or move its date earlier, the next launch **asks you first**: a session can
write the project config, so a weaker cutoff needs your approval. It also asks for every change it cannot compare (date to tag, tag to date, tag to tag, a moved tag, an invalid value). It compares with the cutoff your host
saw at its last launch (kept outside the project).

### Non-fast-forward (real tip advanced on the host)

If you committed on the host after the shallow was built, `--apply` still imports the
assistant's commits under `refs/nyia-shallow/<branch>` without error. The two lines of
history diverge; you integrate them deliberately (merge/rebase/cherry-pick).

## Scope & precedence

`git_history_cutoff` is a standard `nyia config` key, so it follows normal precedence
(CLI override → project → global → team → default). Set it per project, globally, or
per assistant like any other key. Leave it unset (the default) for today's behavior:
full history, no shallow, no reconcile machinery engaged.

## Workspaces (multiple repos)

In workspace mode the cutoff is **per repo** — each member has its own history, its
own un-rotated-secret risk, and its own `git_history_cutoff` config.

- **Which repos** are considered: the workspace **root** (only if it is itself a git
  repo — it is not listed in `workspace.conf`) plus the **git member repos** from
  `workspace.conf`. Non-git RO members have no `.git` and are skipped.
- **`ro` folders show no `.git` at all** (every container path where the box sees the folder,
  also under the root mount). They would otherwise carry their whole history with no cutoff. So there is no
  `git log`, `git blame` or `git diff` in an `ro` folder. A `.git` file (worktree, submodule) is hidden too,
  and the gitdir it points to when that lies under a mounted path; a folder whose git directory cannot be hidden
  is refused with the reason.
- **A member inside the root folder with a cutoff is refused**: the root mount would show its real
  `.git`. The message says to move the member out of the root (or remove its cutoff).
- **Per-repo opt-in**: set `git_history_cutoff` inside (or targeting) each repo. Repos
  without a cutoff mount their full `.git` as usual. Heterogeneous workspaces (some
  protected, some not) are the normal case.
- **Read-protection vs reconcile**: the shallow mount (read-protection) applies to each
  **RW** git repo with a cutoff (an `ro` member has no `.git` in the box, so it has no shallow).
  **Reconcile** only applies to **RW** repos — RO repos take no AI commits. If one repo's apply
  fails, the run exits non-zero and names the repo.
- **Aggregated commands**:
  - `nyia git-history status` prints a per-repo table (cutoff, protected?, pending count).
  - `nyia git-history reconcile` iterates the RW repos (review by default); restrict with
    `nyia git-history reconcile --repo <path>`. `--apply`/`--discard` act per repo.
  - `nyia git-history rebuild` rebuilds per repo (each still refuses over pending work).
- **Per-repo fail-closed**: if a protected repo's shallow can't be built, the workspace
  launch is refused (that repo cannot be mounted safely) — it is never silently mounted
  with full history.
- **Backstop note**: the in-container entrypoint assertion validates the **root** repo's
  `.git` only. Members rely on the host-side fail-closed build (and the per-repo refusal).

## Safety guarantees

- **Fail-closed**: a cutoff that cannot be built/verified refuses the launch. So does a cutoff that is set
  while the library that applies it is missing (a damaged install).
- **No auto-merge / no auto-push**: reconcile is always explicit; imports are
  namespaced and non-forced; the real repo is only ever changed by *your* git commands.
- **No data loss**: Nyia never deletes a shallow (a replaced one is moved aside); a launch over pending
  commits keeps them; rebuild refuses to run over pending work or when the check could not run.
- **Known limits**: moved folders pile up until you remove them; a reused shallow does not show your newer
  host commits to the box; an `ro` member masks only its own top-level `.git`, so repos nested deeper inside it keep their history visible; the pending check is bounded by a timeout, and "unknown" is never read as "nothing pending".
- **Repositories inside the project**: the cutoff covers the project's own `.git`, and in a workspace the
  declared members. Another repository inside (a clone in a sub-folder, a linked worktree, a submodule) is not
  covered: the launch prints one warning line with its path and goes on. It is found when its `.git` lies at
  most 12 folder levels below the project (`EXCLUSION_MAX_DEPTH`). As in the exclusion scan, dependency
  folders (`node_modules`, `vendor`, `site-packages`, `__pycache__`, `.venv`, `venv`, `target`) are not
  searched unless the scan is in deep mode.
- **Out of scope**: remote/network handling (covered by the egress policy feature).
