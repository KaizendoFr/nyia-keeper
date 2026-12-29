# Autoreview: a second assistant reviews your plan and your code

Autoreview lets one assistant write and another one review, with no one typing between the rounds.
You start a session with a reviewer attached. Then two commands do the work.

## Start a session with a reviewer

```bash
nyia-claude --reviewer codex      # Claude writes, Codex reviews
nyia-codex --reviewer claude      # the other way round
```

The reviewer is chosen when the session starts. It cannot be added later. Without `--reviewer` the two
commands below stop at once and tell you so. See [CLI_REFERENCE.md](CLI_REFERENCE.md) for the flag.

Every plan and every review is also read by a safety check before it moves. A plan that the check blocks
is never sent to the reviewer, and a review that it blocks never reaches you. The reason stays on your
machine: run `nyia mesh why <task id>` there to read it.

## `/nyia-plan-autoreview N`: review the plan

(In Codex, type `$nyia-plan-autoreview N`.)

The assistant sends plan N to the reviewer, reads the answer, decides each point itself, fixes the plan
and sends it again. It stops in one of two ways:

- **Ready.** From the second round on, a round with no critical item ends the loop. Otherwise the last
  round ends it: 3 rounds by default, then Ready. What is still open goes to
  `reviews/implementer-notes.md`, with the assistant's answer to each point. The implementation reads those
  notes, and the code review checks them in the real code.
- **Review (stopped).** It tells you why and what is open. It stops for you only when:
  - a safety check blocks or flags the plan or a review;
  - its own answer would expose a secret, open access your project does not allow, or break one of your
    `Critical here` lines;
  - the plan cannot be built and it has no fix to propose;
  - something technical failed (no reviewer, no answer, the plan changed).

The assistant answers the other questions itself, with the answer it would recommend to you. The report
lists those answers first, under `Decided for you:`, so you can reverse one. A point that was answered is
closed: the reviewer is told not to raise it again, unless the fix is missing or a new real case appears.

It never implements anything.

## What counts as critical

A point is critical only when it shows a concrete case where the plan, built as written:

1. exposes a secret, or lets someone see or do what your project's `Trust model` does not allow;
2. loses or corrupts your data;
3. cannot be built;
4. breaks one of your project's own `Critical here` lines.

Everything else is a detail, and goes to the notes.

**Your own list.** You can add up to 8 lines at the end of `.nyiakeeper/review-context.md` (its format is in
[PLAN_FILE_CONTRACT.md](PLAN_FILE_CONTRACT.md), section 6), one case per line:

```
Critical here: a customer file leaves this machine
```

Start with none and build the list along the way. When you reversed one of the assistant's decisions, or
when the code review found real harm in a point classed as a detail, the report may propose one new line
under `Critical here?`. It is added only if you say yes.

## `/nyia-flow N`: from a Draft plan to reviewed code

(In Codex, type `$nyia-flow N`.)

One command runs the whole chain, with no question in between: plan autoreview, then the implementation,
then a code review by two agents (the assistant's own check and a second reviewer on another model), then
the fixes the review asks for. It ends when the plan is Done with a passing review, or it stops and
names the one step to take. It never pushes, merges or releases. Run `/nyia-flow N` again after an
interruption: it resumes where it stopped.

## How many rounds

A plan gets 3 review rounds in total, counted across all runs. Re-running does not start the count again.
Set the number with `autoreview_max_rounds` (2 to 8, in your Nyia config; a project can only lower it).
See [CONFIGURATION.md](CONFIGURATION.md).

The code review has its own limit: 3 rounds, and a 4th only when round 3 still has a critical item.

## What you decide

Some things only you can decide. The assistant never writes these for you. You write them in the
plan's `decisions.md` as an entry with `decided-by: user`:

| You want | What you write | What it does |
|---|---|---|
| More rounds | `Topic: autoreview budget`, `Decision: grant 2 rounds` | The plan gets 2 more review rounds. Open points stay open: the next run applies the accepted fixes and reviews again. |
| To skip the rest of the review | An entry whose Decision sets the plan Ready, then you set `Status: Ready` | The plan is Ready now, with the open points listed in your entry. No further review round runs. |

A question that stopped the run stays open until you answer it in a `decided-by: user` entry. Granting
rounds alone does not close it.

Example: round 3 stops because the only answer would open a new network route. Write your decision and
grant 1 round, and the next run applies it and asks the reviewer once more. Or set Ready by hand.

Before each round the assistant also copies your `decided-by: user` entries into a short "Owner decisions"
section of the plan, so the reviewer knows what you already decided and does not raise it again. You never
write that section yourself: it is rebuilt from `decisions.md` every time.

## Known limits

- A real problem found in the last round is checked in the code, not in the plan. Read the report's
  `Open must-fix:` list when the plan matters a lot, or grant a round.
- Autoreview is a helper, not a guarantee. Both the safety checks and the reviewers are assistants, and
  they can be wrong.
- Any session can write a `decided-by: user` entry. Nothing proves that you wrote it. Read the entries
  before you rely on them.
- If the assistant cannot find the plan's `decisions.md`, the "Owner decisions" section says there are no
  owner decisions, without a warning.
- A hand-written section that only looks like "Owner decisions" (other capitals, extra spaces, inside a
  code block) is not replaced.
- Run one autoreview per plan at a time. Two at once are not supported.
- The reviewer answers in about 10 minutes at most. After that the run stops, and you run it again.
- The reviewer sees only the plan. It does not see earlier rounds.
