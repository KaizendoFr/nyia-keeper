---
name: nyia-implement-plan
description: Execute a single plan with runtime intelligence — pre-flight validation, per-step verification, regression detection, and checkpointing. Catches stale assumptions before coding and regressions at the step that introduced them. Use when implementing any plan.
---

# Implement-Plan - Runtime Plan Executor

Execute a plan with structured guardrails that a static plan file cannot provide:
pre-flight assumption checks, per-step verification with checkpointing, mid-run
regression detection, and a post-flight summary. Complements `/nyia-make-a-plan` (which
creates plans) and `/nyia-run-plans` (which orchestrates multiple plans in parallel).

Subagents (Plan 454): every subagent call names its model: `haiku` for a lookup, `sonnet` for reading or gathering; a floor in a persona file or skill table always wins.

## A) Parse & Load

Parse the arguments and load the plan:

```
/nyia-implement-plan <plan-ref>

plan-ref:
  Number (e.g., "228")     -> find the plan's directory .nyiakeeper/plans/228-*/plan.md (per-plan layout), then legacy flat .nyiakeeper/plans/228-*.md, then the same two shapes under .nyiakeeper/shared/plans/ (exclude plan-review-*, pair-review-* and code-review-* files). Private wins if found in both.
  File path                -> use directly
  Omitted                  -> the one plan with `Status: Active` (private or shared/plans/); none or several -> ask
```

1. **Resolve** plan-ref to an actual plan file (`{N}-{slug}/plan.md`; its `reviews/` and `decisions.md` sit beside it). Read it completely.
2. **Extract steps** from the `## Implementation Steps` section.
3. **Detect resume point**: identify which steps are already checked `[x]`. The first
   unchecked `[ ]` step is the resume point. If all steps are checked, inform the user
   the plan is already complete.
4. **Meta-plan detection**: if the plan contains a `## Subplans` table, inform the user
   this is a meta-plan and suggest executing each subplan individually
   (`/nyia-implement-plan {N}a`, `/nyia-implement-plan {N}b`, etc.). Do not attempt to execute
   a meta-plan directly.

## B) Pre-flight Validation

Before touching any code, validate readiness. Scale effort to plan size:
- **Small plans (< 5 steps)**: git state check + baseline tests only.
- **Larger plans (>= 5 steps)**: full pre-flight including assumption scanning.

### B1) Git State

- Run `git status`. Require a clean worktree (no uncommitted changes; a plan's `reviews/.publish.lock` is a
  reviewer's lock file and does not count).
- If dirty: show the status and ask the user to commit, stash, or explicitly confirm
  they want to proceed with a dirty worktree.

### B2) Assumption Check (best-effort, >= 5 steps only)

Scan the plan's Implementation Steps for **explicit file paths** and **function/variable
names**. For each reference found:
- Verify the file exists in the current codebase.
- Verify the function or variable exists in that file (grep for definition).
- Skip ambiguous or subjective references (e.g., "refactor the module").

If stale references are found, report them BEFORE any code changes:

```
Pre-flight: stale references detected
  - Step 3 references `handleAuth()` in `src/auth.js` — function not found
  - Step 5 references `config/routes.yaml` — file does not exist

Options:
  1. Update the plan to match current code, then re-run
  2. Proceed anyway (references may be created by earlier steps)
  3. Abort
```

Wait for user decision before proceeding.

### B3) Baseline Tests

- Identify the relevant test suite (from the plan's Testing Strategy section, or
  project conventions).
- Run the test suite and capture: total tests, pass count, failure list.
- Store this as the baseline for regression detection in Section D.
- If tests fail at baseline, warn the user — pre-existing failures will not be
  treated as regressions during execution.

### B4) Branch Suggestion

- Check the current branch. If on `dev`, `main`, or `master`, suggest creating a
  feature branch from the plan slug:
  ```
  You're on dev. Create branch feature/implement-{plan-slug}? [yes/no]
  ```
- If user accepts, create and switch to the branch.
- If user declines, proceed on the current branch.
- A separate worktree is wanted: `git worktree add -b <new branch> <folder>`. The files that Nyia hides are placeholders there.

### B5) Set Plan Status: Active

- Set the plan's `Status:` field to `Active` when implementation starts.
- **Keep the plan's Status accurate throughout**: `Active` while working, `Blocked` if you
  hit a blocker (C5), `Done` once all steps complete and verification passes (E). This rides
  the per-step plan update in C4 — no separate bookkeeping.
- `todo.md` is a generated inventory (written by the host at launch/exit) built from plan `Status:` fields — never
  hand-edit it.

## C) Step Execution Loop

Execute each unchecked step in order. This is NOT "do all steps at once" — it is a
controlled loop with verification and checkpointing.

For each unchecked step:

### C1) Announce

```
--- Step {N}/{total}: {step description} ---
```

### C2) Execute

Implement the step. Follow the plan's instructions for this specific step.

### C3) Verify

Check the expected outcome. Use what is concrete and verifiable:
- File exists or was created
- Function or class was added/modified (grep for it)
- Test passes
- Build succeeds
- Expected output matches

For subjective steps (e.g., "refactor for clarity"), skip automated verification —
proceed to checkpoint.

### C4) Checkpoint

**Write order: plan file first, then context.md.**

1. Mark the step `[x]` in the plan file (`## Implementation Steps`).
2. Update `.nyiakeeper/{assistant}/context.md` with progress:
   ```
   ## Current Session Focus
   - Working on: Plan {N} — {title}
   - Progress: Step {completed}/{total} complete
   - Last completed: Step {N} — {description}
   - Next: Step {N+1} — {description}
   ```

### C5) Stop on Failure

If verification fails:
1. **Do NOT proceed** to the next step.
2. Diagnose: what went wrong, which files are affected, what the expected vs actual
   outcome was.
3. Report to the user:
   ```
   Step {N} verification failed.
   Expected: {expected outcome}
   Actual: {what happened}

   Options:
     1. Fix the issue and retry this step
     2. Skip this step and continue (mark as skipped in plan)
     3. Abort execution (progress preserved — resume later)
   ```
4. Wait for user decision.
5. If this is a hard blocker (cannot proceed without external input), set the plan's
   `Status: Blocked` so the generated inventory reflects it.

### C6) Phase Boundary Tests

If the plan has logical phases or groups of steps, run the test suite after
completing each phase. Compare results to the baseline captured in B3.

## D) Regression Detection

Run tests after each phase boundary (C6) and at the end of execution. Compare
against the baseline from B3.

**Which tests, and when** (when the full suite takes more than a few minutes):
- **During the work** (after a step, at a phase boundary, after a fix): run only the affected test
  files: the ones you changed or added, and the ones that exercise the code you changed (search the
  tests for the changed function and file names). Say in one line which files you ran.
- **The full suite runs once**: at the end of execution, on the final commit, before the plan is
  reported complete. The baseline (B3) is one full run too. A fix made after that final run needs the
  affected files again, and one new full run only before a merge.
- **Never two full suites at the same time** on one machine: they slow each other down several times
  over. Before a full run, check that no other one is running (yours, a subagent's, another session's)
  and wait for it; tell each subagent you launch whether it may run the full suite.

**Source-pattern tests** (Plan 483 R6, every run): some tests pin the text of a source file and name it, so
"the tests that exercise the code" misses them. Before the code review, run the affected files PLUS the tracked
test files that contain the base name of a changed file. Use this block once per changed file (write it to a
new private file with `mktemp`, then `source` it, at the repo root). It lists only tracked files (NUL-delimited);
a file is read only when its real path equals the project root's real path joined with its listed name, so a
link (the file or any parent directory) is skipped and nothing outside the project is read. The name is passed
as a fixed string after `-e`, so a name that starts with a dash is never an option:
```bash
# nyia-source-tests: begin
nyia_source_pattern_tests() {   # <base name of a changed file> [<test dir, default tests>] -> NUL-delimited paths
    local -x LC_ALL=C
    local name="${1-}" dir="${2:-tests}" root f
    [ -n "$name" ] || { echo "nyia_source_pattern_tests: no name" >&2; return 2; }
    root=$(realpath -- "$(git rev-parse --show-toplevel)") || return 1
    (
        cd "$root" || exit 1
        git ls-files -z -- "$dir" | while IFS= read -r -d '' f; do
            [ "$(realpath -- "$f" 2>/dev/null)" = "$root/$f" ] || continue
            [ -f "$f" ] || continue
            grep -lZF -e "$name" -- "$f"
        done
        exit 0
    )
}
# nyia-source-tests: end
```
Limit: a test that pins a source line without naming its file is not found. The full suite (once, on the final
commit) is the net for it. Under `/nyia-flow` the full suite runs before a code-review PASS is accepted
(nyia-flow J.6).

If a previously-passing test now fails:

1. **STOP immediately** — do not execute further steps.
2. **Report** with specifics:
   ```
   Regression detected after Step {N}.

   Failing test: {test name}
   Status at baseline: PASS
   Status now: FAIL

   Most likely cause: changes in Step {N} to {files changed in that step}

   Options:
     1. Fix the regression now (stay on this step)
     2. Revert Step {N} changes and retry differently
     3. Continue with known regression (not recommended)
   ```
3. Wait for user decision before proceeding.

Pre-existing failures (tests that failed at baseline) are excluded from regression
detection — only newly-failing tests trigger a stop.

## E) Post-flight Report

If all steps completed and verification passed, set the plan's `Status: Done`. After all
steps are complete (or execution is stopped), output a structured summary:

```
## Implementation Report: Plan {N} — {title}

**Steps**: {completed}/{total} ({skipped} skipped)
**Tests**: baseline {X} pass -> now {Y} pass (+{new} new, {regressed} regressions)
**Files changed**: {list from git diff --name-only}
**Branch**: {current branch}

**Next actions**:
- [ ] Review changes: `/nyia-code-review {N}`
- [ ] Commit: `git add -p && git commit` (suggested message: {type}({scope}): {plan title})
- [ ] Confirm the plan's `Status: Done` (the host regenerates the `todo.md` inventory from it after the session — do not hand-edit todo.md)
- [ ] Next plan: {N+1} (if applicable)
```

Update `.nyiakeeper/{assistant}/context.md` with the final status.

## F) run-plans Compatibility Note

This section is documentation only — no changes to `/nyia-run-plans` are required.

`/nyia-run-plans` currently executes plans by reading steps and implementing them directly.
In a future iteration, `/nyia-run-plans` MAY delegate per-plan execution to
`/nyia-implement-plan` to gain pre-flight validation and regression detection for each
plan in a batch. The contract for that delegation:

- `/nyia-run-plans` resolves plan references and builds the conflict matrix (its job).
- `/nyia-implement-plan` handles single-plan execution with guardrails (its job).
- Integration point: `/nyia-run-plans` invokes `/nyia-implement-plan {N}` per plan instead of
  executing steps inline.

This is a natural extension, not a current requirement. No changes to `/nyia-run-plans`
are needed for `/nyia-implement-plan` to be useful standalone.
