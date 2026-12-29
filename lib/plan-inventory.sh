#!/usr/bin/env bash
# lib/plan-inventory.sh — Plan 331d: the GENERATED todo inventory.
#
# `todo.md` becomes a persisted, GENERATED file: one line per plan, Status DERIVED from each
# plans/NNN-*/plan.md `Status:` field (331a) — never hand-edited. A single generator entry point
# (write_todo_inventory, in-memory body + one no-follow write, Plan 373), deterministic ordering by plan number, a GENERATED
# header, and a stale check (a plan Status newer than todo.md). No lock: the same Status inputs
# always produce identical bytes, so last-writer-wins is safe (per the plan's Round-2 contract).

_pi_dir="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd 2>/dev/null)" || _pi_dir="."
[[ -n "${NYIA_PLAN_STATUSES:-}" ]] || source "$_pi_dir/plan-resolution.sh"
# Plan 373 R0: every write under .nyiakeeper/ goes through the no-follow writer.
{ declare -f nyia_safe_write_control_path >/dev/null 2>&1 && declare -f nyia_read_control_classified >/dev/null 2>&1; } || source "$_pi_dir/exclusions-cache-utils.sh"

NYIA_INVENTORY_HEADER="# Project Inventory — GENERATED, do not edit (regenerate: nyia todo)"

# _inventory_emit <key> <slug> <plan_file> — print "<sortkey>\t<key>\t<slug>\t<status>".
#   sortkey = 8-digit-zero-padded-number + letter suffix, so a plain byte sort orders 33 < 331 < 331a < 332
#   (version sort mis-ranks 331a before 331 because of the tab-vs-letter comparison).
_inventory_emit() {
    local key="$1" slug="$2" pf="$3" num letter status
    num="${key%%[!0-9]*}"; letter="${key:${#num}}"        # leading digits only (SF-1: a non-digit key like
    [[ "$num" =~ ^[0-9]+$ ]] || num=0                     #   12AB errored under 10#$num and dropped the row)
    status="$(read_plan_status "$pf" 2>/dev/null)" || true
    # 10#$num forces base-10: a leading-zero key like 08/09 is NOT a valid octal and would print as 0.
    printf '%08d%s\t%s\t%s\t%s\n' "$((10#$num))" "$letter" "$key" "$slug" "$status"
}

# _inventory_scan <plans_dir> — emit sortable "<sortkey>\t<key>\t<slug>\t<status>" per plan
#   (new-shape + legacy flat). Status derived via read_plan_status; review satellites excluded.
_inventory_scan() {
    local dir="${1:-$NYIA_PLANS_DIR}" d f base key slug
    for d in "$dir"/[0-9]*-*/; do                        # new-shape: plans/<key>-<slug>/plan.md
        [[ -d "$d" && -f "${d}plan.md" ]] || continue
        base="$(basename "${d%/}")"
        case "$base" in *$'\t'*|*$'\n'*) continue ;; esac   # 337 security review: a name must not forge rows
        key="${base%%-*}"; slug="${base#*-}"
        _inventory_emit "$key" "$slug" "${d}plan.md"
    done
    for f in "$dir"/[0-9]*-*.md; do                      # legacy flat: plans/<key>-<slug>.md
        [[ -f "$f" ]] || continue
        base="$(basename "$f")"
        case "$base" in *$'\t'*|*$'\n'*) continue ;; esac   # same guard as the migration planner
        case "$base" in plan-review-*|pair-review-*|code-review-*) continue ;; esac
        base="${base%.md}"; key="${base%%-*}"; slug="${base#*-}"
        _inventory_emit "$key" "$slug" "$f"
    done
}

# generate_todo_inventory <plans_dir> [tasks_file] — print the deterministic inventory to stdout.
generate_todo_inventory() {
    local dir="${1:-$NYIA_PLANS_DIR}" tasks="${2:-}" sorted line key slug status
    printf '%s\n\n' "$NYIA_INVENTORY_HEADER"
    printf '## Plans (by number)\n'
    sorted="$(_inventory_scan "$dir" | LC_ALL=C sort)"   # byte sort on the padded sortkey (33<331<331a<332)
    if [[ -n "$sorted" ]]; then
        local _sk REPLY
        while IFS=$'\t' read -r _sk key slug status; do
            [[ -n "$key" ]] || continue
            nyia_escape_text "$slug"   # a session names the folder: no escape code may reach the terminal
            printf -- '- %-5s %-42s · %s\n' "$key" "$REPLY" "$status"
        done <<<"$sorted"
    else
        printf -- '- (no plans)\n'
    fi
    _inventory_tasks_section "$tasks"
}

# _inventory_tasks_section <tasks_file> — Plan 469: tasks.md is written by the container, so it is read
# through the no-follow reader (root = the project, rel = .nyiakeeper/tasks.md), never with cat. The
# reader runs first; its status 0 means accepted, an empty file included. A refused file (link, second
# hard link, non-regular, over 256 KiB, reader library not loaded) is left out with ONE warning on
# stderr; an absent one is silent. Trailing newlines are kept as they were with cat (the "x" guard).
_inventory_tasks_section() {
    local tasks="${1:-}" root rel body rc=0
    [[ -n "$tasks" ]] || return 0
    case "$tasks" in
        */.nyiakeeper/*) root="${tasks%/.nyiakeeper/*}"; rel=".nyiakeeper/${tasks##*/.nyiakeeper/}" ;;
        .nyiakeeper/*)   root="."; rel="$tasks" ;;
        */*)             root="${tasks%/*}"; rel="${tasks##*/}" ;;
        *)               root="."; rel="$tasks" ;;
    esac
    if declare -F nyia_read_control_classified >/dev/null 2>&1; then
        body="$(nyia_read_control_classified "$root" "$rel" 262144 2>/dev/null; rc=$?; printf x; exit "$rc")" || rc=$?
        body="${body%x}"
    elif [[ -e "$root/$rel" || -L "$root/$rel" ]]; then
        rc=1
    else
        rc=2
    fi
    case "$rc" in
        0) printf '\n## Tasks (tasks.md)\n'; printf '%s' "$body" | LC_ALL=C tr -d '\000-\010\013\014\016-\037\177' ;;   # no escape codes
        2) ;;
        *) printf "Skipped project file '%s': it must be a regular file of at most 256 KiB (no link, no second hard link)\n" "$rel" >&2 ;;
    esac
    return 0
}

# Plan 357: this lib's own folder, absolute, fixed ONCE when the file loads. Never recomputed at call
# time and never relative: a later cd into a project (or a CDPATH it controls) must not make the
# handler below source a footprint-policy.sh that belongs to the project.
_NYIA_TI_LIB_DIR="$(CDPATH='' cd -- "$(dirname -- "${BASH_SOURCE[0]}")" && pwd -P)" || _NYIA_TI_LIB_DIR=""

# _ti_ensure_ignore_rules <project> <rel-file>... — put Nyia's git ignore rules in force before the
# caller writes those files (Plan 357). Always returns 0 (warn and write). When the library cannot be
# loaded, ONE warning line says the rules were not checked, even outside git, and git is never called.
_ti_ensure_ignore_rules() {
    if ! declare -F nyia_ensure_ignore_rules >/dev/null 2>&1 \
       && [[ -n "$_NYIA_TI_LIB_DIR" && "$_NYIA_TI_LIB_DIR" == /* ]]; then
        # shellcheck source=lib/footprint-policy.sh
        source "$_NYIA_TI_LIB_DIR/footprint-policy.sh" >/dev/null 2>&1 || true
    fi
    if declare -F nyia_ensure_ignore_rules >/dev/null 2>&1; then
        nyia_ensure_ignore_rules "$@"
    else
        printf 'Nyia Keeper: git ignore rules not checked (library not loaded) for: %s\n' "${*:2}" >&2
    fi
    return 0
}

# write_todo_inventory <plans_dir> <out_file> [tasks_file] — generate in memory, then ONE no-follow write.
#   On generation failure the previous out_file is left intact (Round-3 contract).
#   Plan 373: no same-dir temp + rename: a container can swap the temp for a symlink between the two
#   (plan titles are the content), and a rename detaches live binds. The body is built in memory.
write_todo_inventory() {
    local dir="${1:-$NYIA_PLANS_DIR}" out="$2" tasks="${3:-}" body
    [[ -n "$out" ]] || return 2
    _todo_out_is_writable "$dir" "$out" || return 4
    _todo_ensure_rules "$out"
    # The trailing "x" keeps the body's final newline(s) through the command substitution.
    body="$(generate_todo_inventory "$dir" "$tasks" && printf x)" || return 1
    printf '%s' "${body%x}" | nyia_safe_write_control_path "$out" || return 1
}

# _todo_ensure_rules <out_file> — Plan 357: todo.md holds private plan titles. Only the project's own
#   <project>/.nyiakeeper/todo.md is covered: any other path is not Nyia's file, so no rule is written for it.
_todo_ensure_rules() {
    local project
    case "$1" in
        */.nyiakeeper/todo.md) project="${1%/.nyiakeeper/todo.md}" ;;
        .nyiakeeper/todo.md)   project="." ;;
        *) return 0 ;;
    esac
    [[ -n "$project" ]] || return 0
    _ti_ensure_ignore_rules "$project" .nyiakeeper/todo.md
}

# _todo_out_is_writable <plans_dir> <out_file> — the two refusals of write_todo_inventory (rc 4 there).
_todo_out_is_writable() {
    local dir="$1" out="$2" first=""
    # 337 security review: this now fires automatically at launch/exit, on clones the user has not inspected.
    # Never write through a link: a symlinked todo.md (or a symlinked parent / plans dir) would carry
    # attacker-chosen content OUTSIDE the project. Refuse and name it (any linked parent: Plan 373 MF-1).
    if [[ -L "$out" || ( -e "$out" && ! -f "$out" ) || -L "$(dirname "$out")" || -L "${dir%/}" ]]; then
        printf 'refusing to write %s: it (or its directory) is a symlink/directory\n' "$out" >&2
        return 1
    fi
    # MF-1: NEVER clobber a hand-maintained file. Only (re)write a file that is absent or already generated
    # (first line == the GENERATED header). NYIA_TODO_FORCE=1 overrides. The live todo.md is gitignored, so
    # a blind overwrite of the pre-migration monolith would be unrecoverable.
    [[ -f "$out" && "${NYIA_TODO_FORCE:-0}" != "1" ]] || return 0
    IFS= read -r first < "$out" || first=""
    [[ "$first" == "$NYIA_INVENTORY_HEADER" ]] && return 0
    printf 'refusing to overwrite non-generated %s (archive it, or set NYIA_TODO_FORCE=1)\n' "$out" >&2
    return 1
}

# _plan_has_explicit_status <plan_file> — 0 iff the file carries an explicit valid `Status:` line OUTSIDE a
#   code fence. (read_plan_status defaults a MISSING field to Draft, which the G1 gate must NOT accept; and a
#   MF-2 fence-only `Status:` must not count — read_plan_status skips fenced lines, so the gate must too, else
#   the board could silently rot once the mandate is swapped.)
_plan_has_explicit_status() {
    local line in_fence=0 REPLY
    _plan_head_text "$1"
    while IFS= read -r line || [[ -n "$line" ]]; do
        case "$line" in '```'*) in_fence=$((1 - in_fence)); continue ;; esac
        [[ $in_fence -eq 1 ]] && continue
        [[ "$line" =~ ^Status:[[:space:]]+(Draft|Ready|Active|Blocked|Review|Done|Dropped)([[:space:]]|$) ]] && return 0
    done <<< "$REPLY"
    return 1
}

# (Removed 2026-08-25: _status_from_checkboxes — bash checkbox-guessing of plan status. FIELD-ONLY policy:
#  backfill ensures the Status field exists from the plan's real value or Draft; the accurate value is set by
#  the plan-touching skills as they work, not guessed here.)

# derive_plan_status <file> — the status to record for backfill: the plan's EXISTING value only —
#   canonical `Status:` > legacy-mapped `## Status:` (both via read_plan_status) > Draft when absent.
#   FIELD-ONLY (user 2026-08-25): bash NEVER guesses a value from checkbox progress — judging where a plan
#   actually stands is an LLM task, done continuously by the plan-touching skills, not a bash heuristic.
derive_plan_status() {
    read_plan_status "$1" 2>/dev/null
}

# _plan_has_status_line <file> — 0 if ANY (canonical/legacy) status line exists (fence-aware).
_plan_has_status_line() {
    local line in_fence=0 REPLY
    _plan_head_text "$1"
    while IFS= read -r line || [[ -n "$line" ]]; do
        case "$line" in '```'*) in_fence=$((1 - in_fence)); continue ;; esac
        [[ $in_fence -eq 1 ]] && continue
        [[ "$line" =~ ^[[:space:]]*(#+[[:space:]]*)?(\*\*)?Status(\*\*)?:[[:space:]]*(.+)$ ]] && return 0
    done <<< "$REPLY"
    return 1
}

# _plan_write_checked <file> <body> — the in-place no-follow write, then a size check.
#   WHY: plan files have no undo (.nyiakeeper/ is gitignored) and the in-place rewrite replaced an atomic
#   rename (Plan 373), so a short write (ENOSPC, a kill mid-stream) must be loud, naming the file.
_plan_write_checked() {
    local f="$1" body="$2" want got
    printf '%s' "$body" | nyia_safe_write_control_path "$f" || return 1
    want="$(printf '%s' "$body" | wc -c)"
    got="$(wc -c < "$f" 2>/dev/null)" || got=0
    if (( want != got )); then
        printf 'ERROR: %s is incomplete after the Status rewrite (%s of %s bytes); restore it from a copy\n' \
            "$(nyia_show_config_text "$f")" "$(( got ))" "$(( want ))" >&2
        return 1
    fi
}

# backfill_plan_status <file> <apply:0|1> — if the file lacks a CANONICAL `Status: <enum>` line, derive one
#   and (apply=1) insert it right after the first line (atomic). Prints "<action>\t<status>\t<file>".
#   TEMPORARY migration aid — see the legacy-Status sunset in plan-resolution.sh.
backfill_plan_status() {
    local snap rc=0
    # One no-follow read of the whole file; everything below works on this private copy. WHY: a session that swaps
    # plan.md for a link between two reads got the text of a host file written into its project (Plan 509 R13).
    snap="$(mktemp)" || return 1
    if nyia_safe_read_control_path "$1" > "$snap" && _plan_is_text "$snap"; then
        _backfill_from_snapshot "$1" "${2:-0}" "$snap" || rc=$?
    else
        printf 'ERROR: %s was not read: it must be a regular text file, and no link\n' "$(nyia_show_config_text "$1")" >&2; rc=1
    fi
    rm -f -- "$snap"
    return "$rc"
}

# _plan_is_text <file> — 0 when the shell can hold every byte of it (a NUL byte would be lost in the rewrite).
_plan_is_text() {
    local -x LC_ALL=C
    local body; body="$(tr -d '\0' < "$1" | wc -c)" || return 1
    [[ "$(( body ))" == "$(( $(wc -c < "$1") ))" ]]
}

# _backfill_from_snapshot <file> <apply:0|1> <private copy> — the work of backfill_plan_status.
_backfill_from_snapshot() {
    local f="$1" apply="$2" src="$3" shown s tmp first second cr="" fix_line=0 i cand stamp_tok="" _PLAN_READ_WHOLE=1
    shown="$(nyia_show_config_text "$f")"
    # Plan 336 (R6): a PREVIOUS backfill may have stamped a non-enum token (`Status: the`, from a prose
    # line's first word) at line 1 or 2 — REPLACE that line instead of inserting a second Status. Only the
    # stamped shape qualifies: a single-token `^Status: X$` (CR-tolerant), invalid, on line 1–2, and not
    # inside a fence (line 1 is a fence opener). Prose `Status: …` lines are never touched.
    # Scanned BEFORE the explicit-status short-circuit (336 review): read_plan_status is first-match, so a
    # stamped invalid line wins over a valid `Status:` further down and must be repaired even then.
    { IFS= read -r first || true; IFS= read -r second || true; } < "$src"
    if [[ "${first%$'\r'}" != '```'* ]]; then
        for i in 1 2; do
            cand="$first"; [[ $i -eq 2 ]] && cand="$second"
            cr=""; [[ "$cand" == *$'\r' ]] && { cr=$'\r'; cand="${cand%$'\r'}"; }
            if [[ "$cand" =~ ^Status:[[:space:]]+([^[:space:]]+)$ ]] && ! validate_plan_status "${BASH_REMATCH[1]}"; then
                fix_line=$i; stamp_tok="${BASH_REMATCH[1]}"; break
            fi
        done
    fi
    if [[ "$fix_line" -eq 0 ]] && _plan_has_explicit_status "$src" 2>/dev/null; then printf 'skip\t-\t%s\n' "$shown"; return 0; fi
    if [[ "$fix_line" -gt 0 ]]; then
        # Derive from the file WITHOUT the stamped line: the next Status: line (the legacy original, or a
        # valid one someone added later) is the truth; the stamp itself carries no information.
        local view; view="$(mktemp)" || return 1
        sed "${fix_line}d" "$src" > "$view" 2>/dev/null || { rm -f "$view"; return 1; }
        if _plan_has_status_line "$view"; then
            s="$(derive_plan_status "$view")" || true
        else
            s="$(_map_legacy_status "$stamp_tok")"   # the stamp is the ONLY status information left — map it
        fi
        rm -f "$view"
    else
        s="$(derive_plan_status "$src")" || true       # 336: an invalid value yields Draft (rc 1) — never the raw word
    fi
    [[ -n "$s" ]] || s="Draft"
    if [[ "$apply" == "1" ]]; then
        # Plan 373 R0: the body is built in memory and written in place by ONE no-follow open (no temp
        # + rename: a container could swap the temp; a symlinked plan.md is refused, never followed).
        # The trailing "x" keeps the body's final newline(s) through the command substitution.
        if [[ "$fix_line" -gt 0 ]]; then
            # In-place: everything before the stamped line, the repaired line (CR preserved), everything after.
            tmp="$( { [[ $fix_line -eq 2 ]] && printf '%s\n' "$first"; printf 'Status: %s%s\n' "$s" "$cr"; tail -n +$(( fix_line + 1 )) "$src"; } && printf x)" || return 1
            if _plan_write_checked "$f" "${tmp%x}"; then
                printf 'fixed\t%s\t%s\n' "$s" "$shown"; return 0
            fi
            return 1
        fi
        # F1: `IFS= read` returns non-zero at EOF on a no-trailing-newline file even though it populated
        # $first — the old `&& printf` then DROPPED that line (data loss on a single-line stub). Emit it
        # whenever non-empty, independent of read's exit status; an empty file still gets no leading blank.
        tmp="$( { [[ -n "$first" ]] && printf '%s\n' "$first"; printf 'Status: %s\n' "$s"; tail -n +2 "$src"; } && printf x)" || return 1
        if _plan_write_checked "$f" "${tmp%x}"; then
            printf 'wrote\t%s\t%s\n' "$s" "$shown"; return 0
        fi
        return 1
    else
        if [[ "$fix_line" -gt 0 ]]; then printf 'would-fix\t%s\t%s\n' "$s" "$shown"; else printf 'would-write\t%s\t%s\n' "$s" "$shown"; fi
    fi
}

# plans_status_backfill <plans_dir> [--yes] — backfill a canonical Status into every plan that lacks one.
#   Default is a DRY RUN (prints the plan); --yes applies. Scans new-shape + legacy-flat plans.
plans_status_backfill() {
    local dir="${1:-$NYIA_PLANS_DIR}" apply=0 d f base n=0
    [[ "${2:-}" == "--yes" ]] && apply=1
    [[ "$apply" -eq 1 ]] && printf 'Backfilling canonical Status: into plans under %s\n' "$dir" \
                         || printf 'DRY RUN (add --yes to apply) — plans under %s\n' "$dir"
    for d in "$dir"/[0-9]*-*/; do
        [[ -d "$d" && -f "${d}plan.md" ]] || continue
        backfill_plan_status "${d}plan.md" "$apply"; n=$(( n + 1 ))
    done
    for f in "$dir"/[0-9]*-*.md; do
        [[ -f "$f" ]] || continue
        base="$(basename "$f")"
        case "$base" in plan-review-*|pair-review-*|code-review-*) continue ;; esac
        backfill_plan_status "$f" "$apply"; n=$(( n + 1 ))
    done
    printf '%s plan(s) scanned.\n' "$n"
}

# handle_todo_command [--write] — the `nyia todo` dispatcher. Defined HERE (a shipped lib) so BOTH the source
# bin/nyia and the generated runtime dispatcher source this lib and call it (source/runtime parity).
handle_todo_command() {
    local project="${PROJECT_PATH:-$(pwd)}"
    local plans_dir="$project/.nyiakeeper/plans"
    local tasks="$project/.nyiakeeper/tasks.md"
    local out="$project/.nyiakeeper/todo.md"
    export NYIA_PLANS_DIR="$plans_dir"
    case "${1:-}" in
        --write)
            if write_todo_inventory "$plans_dir" "$out" "$tasks"; then printf 'Regenerated %s\n' "$out"
            else printf 'Inventory generation failed; %s left unchanged\n' "$out" >&2; return 1; fi ;;
        ""|--print) generate_todo_inventory "$plans_dir" "$tasks" ;;
        *) printf 'Unknown todo option: %s (see nyia todo --help)\n' "$1" >&2; return 2 ;;
    esac
}
