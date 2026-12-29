---
name: nyia-show-decisions
description: Read the decision trail for a plan — every question and what was decided, and whether the user or the LLM decided it. Use when someone asks "what did we decide for plan N?", "why did we choose X?", or wants a who-decided/what-changed audit across plans. Read-only; never writes.
---

# show-decisions - Plan Decision Viewer

Surfaces the durable *why* behind a plan. Nyia records directional decisions in an
append-only `plans/NNN-slug/decisions.md` (written by make-a-plan, plan-review
respond, and user answers tied to a plan). This skill reads and explains that
trail — it **never writes**. Recording decisions is done by those other skills,
which append entries in the format below.

## What it reads

The files, directly — the host CLI is not available inside the container:

```
.nyiakeeper/plans/<N>-<slug>/decisions.md          # one plan
.nyiakeeper/plans/*/decisions.md                   # aggregate: every plan
.nyiakeeper/shared/plans/<N>-<slug>/decisions.md   # shared plans (private wins if both exist)
```

Entry format (one entry per decision, blank line between entries; see `docs/PLAN_FILE_CONTRACT.md`):

```
## D-<YYYYMMDD>-<HHMMSS>-<n> (<YYYY-MM-DD>) · decided-by: <user|llm|assistant-name>
Topic: <one line>
Question: <one line>
Options: <one line>
Decision: <one line>
Supersedes: <optional earlier id>
```

## How to run

1. **Resolve the target.** A number/plan-ref → that plan's `decisions.md` (per-plan dir
   `plans/<N>-*/decisions.md`; a legacy flat plan has none). No arg → every `decisions.md`
   under `plans/` (and `shared/plans/`).
2. **Parse the entries as written.** Split on `## D-` headers; take the id, the ISO date, and
   `decided-by` from the header, the fields from the following lines. Apply the user's filters
   by reading: `--by user|llm|<name>` matches `decided-by`; `--since YYYY-MM-DD` keeps entries
   whose header date is on/after it. A line that does not fit the format is reported as
   "malformed entry at <file>:<line>" — never silently dropped, never guessed.
3. **Add the LLM value.** Present the entries clearly (id, date, who, topic, decision), then help
   the user reason over them — answer "what did we decide about X", spot reversals
   (`Supersedes:`), summarize who decided what, or trace how a plan's direction evolved. This
   interpretation is the point of the skill over a raw dump.
4. **If there are none**, say so plainly (a plan may simply have no recorded decisions yet) —
   do not invent decisions or infer them from the plan prose.

## Pending list: `/nyia-show-decisions pending [run id]` (Plan 483)

The post-review list of an autonomous `/nyia-flow` run. Read-only, like the rest of this skill. It reads the
`decisions.md` of every plan (private plans first; a shared plan with the same directory name as a private
one is skipped), keeps the entries with the line `Review: pending` (and, when a run id is given, the line
`Run: <run id>`; the id must match `^[0-9]{8}T[0-9]{6}Z$`, else refuse), and prints ONE Markdown table row per
entry: plan, entry id, question, decision, undo, state.
- State `pending`, unless a LATER entry of the same plan has the topic `post-review <entry id>` and a
  decision that is exactly `ok` or `reversed`, written by `decided-by: user`: then that word. An entry by anyone
  else never closes. Closed entries stay in the list.
- A cell has `|` written as `&#124;` (a backslash is doubled first), no line break, tab, control character or terminal escape (every byte outside printable ASCII is shown as a space), and `?` when the entry has no such line.
- It is a view for the owner built from entries a session wrote: not a trusted record. It never writes: the
  owner closes an entry by saying so, and the closing entry is written outside this skill.

Run this block verbatim (written to a new private file with `mktemp`, then `source`d), at the repo root, and
call `nyia_post_review_list [run id]`:
```bash
# nyia-post-review: begin
nyia_post_review_rows() {   # <run id or empty> <decisions.md> -> the table rows of that file
    local -x LC_ALL=C
    P="$(basename -- "$(dirname -- "${2}")")" awk -v run="${1-}" '
    function cell(s,  o, i, c) {
        gsub(/[^ -~]/, " ", s)   # bytes only (LC_ALL=C): every control or non-ASCII byte becomes a space
        for (i = 1; i <= length(s); i++) { c = substr(s, i, 1); o = o (c == "\\" ? "\\\\" : (c == "|" ? "&#124;" : c)) }
        return (o == "" ? "?" : o)
    }
    function val(l, k) { return substr(l, length(k) + 3) }
    { sub(/\r$/, "") }
    /^## D-/ { n++; split($(0), h, " "); id[n] = h[2]; by[n] = $(0); sub(/^.*decided-by: /, "", by[n]); next }
    n == 0 { next }
    /^Topic: /    { topic[n] = val($(0), "Topic") }
    /^Question: / { q[n] = val($(0), "Question") }
    /^Decision: / { dec[n] = val($(0), "Decision") }
    /^Undo: /     { undo[n] = val($(0), "Undo") }
    /^Review: /   { rev[n] = val($(0), "Review") }
    /^Run: /      { rn[n] = val($(0), "Run") }
    END {
        for (i = 1; i <= n; i++) {
            if (rev[i] != "pending") continue
            if (run != "" && rn[i] != run) continue
            st = "pending"
            for (j = i + 1; j <= n; j++)
                if (topic[j] == "post-review " id[i] && (dec[j] == "ok" || dec[j] == "reversed") && by[j] == "user") st = dec[j]
            printf "| %s | %s | %s | %s | %s | %s |\n", cell(ENVIRON["P"]), cell(id[i]), cell(q[i]), cell(dec[i]), cell(undo[i]), st
        }
    }' "${2}"
}
nyia_post_review_list() {   # [run id] -> the whole table
    local -x LC_ALL=C
    local run="${1-}" d
    if [ -n "$run" ] && ! [[ "$run" =~ ^[0-9]{8}T[0-9]{6}Z$ ]]; then echo "refused: bad run id" >&2; return 2; fi
    echo '| plan | entry | question | decision | undo | state |'
    echo '|---|---|---|---|---|---|'
    for d in .nyiakeeper/plans/*/ .nyiakeeper/shared/plans/*/; do
        d="${d%/}"
        [ -d "$d" ] && [ ! -L "$d" ] || continue
        case "$d" in .nyiakeeper/shared/plans/*) [ -f ".nyiakeeper/plans/${d##*/}/plan.md" ] && continue ;; esac
        [ -f "$d/decisions.md" ] && [ ! -L "$d/decisions.md" ] || continue
        nyia_post_review_rows "$run" "$d/decisions.md"
    done
    return 0
}
# nyia-post-review: end
```

## Examples

- "What did we decide for 331?" → read `plans/331-*/decisions.md`, then summarize the key calls
  (e.g. per-plan directories, interactive migration, no SQLite) with who-decided.
- "Which calls did I personally make this month?" → all `decisions.md`, keep
  `decided-by: user` with a date ≥ the 1st, then group by plan.
- "Why don't we use whatsup for this?" → find the relevant entry and quote its Decision +
  rationale; if it was later reversed, show the `Supersedes:` link.

## Rules

- **Read-only.** This skill never edits `decisions.md` or any plan file. To record a decision,
  use make-a-plan / plan-review respond (they append in the format above).
- **No fabrication.** Only report decisions that are actually recorded; never present plan
  prose or your own inference as a logged decision.
- **Respect redaction.** Entries may contain `[REDACTED]` — never reconstruct or guess redacted
  values, and never echo a secret you happen to find in one.
