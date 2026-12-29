---
name: nyia-run-plans
description: Execute multiple plans in parallel where safe. Reads plan metadata to detect conflicts, groups into parallel batches, and coordinates verification. Use when you have 2+ plans ready to implement.
---

# Run-Plans - Parallel Plan Executor

When invoked with plan references, do the following:

## A) Parse Arguments

- Accept plan numbers or file paths: `/nyia-run-plans 212 213 206`
- Resolve each to its plan file: `.nyiakeeper/plans/{N}-*/plan.md` first (per-plan layout; legacy flat `.nyiakeeper/plans/{N}-*.md` as fallback), then the same two shapes under `.nyiakeeper/shared/plans/`. Private wins if found in both.
- Read each plan completely

## B) Build Conflict Matrix

For each plan, extract the "Resources Modified" section.
If a plan has no "Resources Modified" section, read its Implementation Steps
and infer which resources (files, systems, documents) it touches.

Build a matrix:
- Plans that share NO resources → safe to run in parallel
- Plans that share resources → must be sequenced or analyzed for non-overlapping scope

Present the matrix to the user:

    Conflict Analysis:
      Plan 212: pipeline.yml, release.sh, promote-channel.sh
      Plan 213: cli-parser.sh, bin/nyia, preprocess-runtime.sh
      Plan 206: docker/shared/skills/ (new files only)

    Safe parallel groups:
      Group 1: [212, 213, 206] — no shared resources

    Conflicts detected: (none)

## C) Propose Execution Strategy

Based on conflict analysis, propose:

- **Parallel batches**: which plans run simultaneously
- **Sequenced plans**: which must run after others (and why)
- **Verification strategy**: run tests once after all plans, or per-batch
- **Isolation method**: one worktree per parallel plan, made with `git worktree add` (section E)

Get user approval before proceeding.

## D) Preflight

Before any execution:
1. Verify clean git state (`git status --porcelain -- . ':(exclude,glob).nyiakeeper/**/plans/*/reviews/.publish.lock'`
   prints nothing: no uncommitted changes)
2. Capture current branch name (restore point)
3. Confirm each plan has `Status: Ready` in its `plans/NNN-slug/plan.md` (`.nyiakeeper/todo.md` is the generated inventory; if stale, read the `Status:` lines directly)
4. If dirty worktree or uncommitted changes, STOP and ask user to commit or stash

## E) Execute

For each parallel batch:
1. Make one worktree per plan: `git worktree add -b <new branch> <folder>`. The files that Nyia hides are placeholders
   there: never edit them. Then launch one subagent per plan, told to work in that folder only, with its model named (see "Subagent model" below)
2. Each subagent: read the plan, implement all steps, commit in worktree
3. Wait for all subagents in the batch to complete
4. Present results — NEVER auto-merge without explicit user approval
5. On approval: merge each worktree branch, resolve conflicts if any
6. Run verification (tests, checks) once per batch. Subagents run only the test files their plan
   affects; the full suite runs once, here, after the merges, and never two full suites at once

### Subagent model (every launch names one)

Tag each plan's nature from its Roadmap line, title and Requirements: `security`, `architecture`, `tests` or `general`.
The floor and independence decide first; the tier rule only fills in below them.

| Plan nature | Persona (names the floor only: the subagent IMPLEMENTS, it never acts as a reviewer) | Models, in order (the first that the tool accepts; `security` and `architecture` also skip your own model, `tests` and `general` do not) |
|---|---|---|
| `security` | Security Reviewer | `fable`, then `opus` |
| `architecture` | Architect Reviewer | `opus`, then `fable` (never `sonnet`) |
| `tests`, `general` | none | `sonnet` |

- Claude: the Agent tool with `model` = the alias in the table. A call without `model` is never made.
- Codex: `spawn_agent` with `model` set to a name it accepts, same order. Nyia names no Codex id for `fable`/`opus`: for a `security` or `architecture` plan use a model the tool lists as top tier that is not your own; if none is offered or all are refused, take the stop path below. The `sonnet` row means its mid-tier model.
- OpenCode and Vibe: no model choice (the subagent runs your model, or there is no subagent tool): say so in the
  report and run those plans one at a time on the current branch instead.
- A `tests` or `general` plan whose proposed model is your own (a `sonnet` session): run it on `sonnet` anyway;
  independence only binds reviews, and an implementation never goes UP a tier to avoid your own model.
- A `security` or `architecture` plan when the session already runs the first model of its row: use the next one.
  A model the tool refuses: try the next one in the row, log `<model> refused, using <next>`, never launch without `model`.
- No allowed model left, or every attempt refused: do NOT launch that plan's subagent and do not lower the model.
  Report `plan <N>: no allowed model (<nature>), run /nyia-implement-plan <N> yourself` and go on with the other plans.

For sequenced plans:
1. Execute in order, one at a time on current branch
2. Verify after each before starting next

If a subagent fails mid-batch:
1. Stop remaining subagents in the batch
2. Report which plan failed and why
3. Preserve completed worktree branches for inspection (don't merge)
4. User decides: fix and retry, skip failed plan, or abort batch
5. NEVER leave merged partial results — all-or-nothing per batch

## F) Post-Execution

- Run final verification (full test suite or equivalent)
- Maintain each plan's `Status:` in its `plan.md` as you go — `Active` when it starts, `Done` when it
  completes, `Blocked` on a blocker. The `todo.md` inventory is GENERATED by the host from these fields; never hand-edit
  `todo.md`.
- Update context.md with batch execution summary
- Report results:

      Batch Execution Complete:
        Plan 212: committed (abc1234)
        Plan 213: committed (def5678)
        Plan 206: committed (ghi9012)
        Tests: 1038/1038 pass (baseline: 1032)

## G) Conflict Resolution

If conflicts are detected:
- **Non-overlapping scope** (same file, different sections): allow parallel with worktree isolation
- **Overlapping scope** (same file, same section): sequence — smaller plan first
- **Uncertain inference** (Resources Modified missing, steps ambiguous): **default to sequential**
- **Unclear after inference**: ask the user to decide

## H) Key Rules

- ALWAYS verify clean git state before execution (preflight)
- ALWAYS present conflict analysis before executing
- ALWAYS get user approval for execution strategy
- ALWAYS get user approval before merging to main
- NEVER run conflicting plans in parallel without worktree isolation
- NEVER auto-merge — all merges require explicit user approval
- Run verification ONCE per batch, not per plan (efficiency)
- If a subagent fails, stop the batch and report — don't continue blindly
- On partial failure, preserve worktree branches for inspection — never discard
