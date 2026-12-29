#!/usr/bin/env bash
# SPDX-License-Identifier: AGPL-3.0-or-later OR Proprietary
# Copyright (c) 2024 Nyia Keeper Contributors
#
# The mesh's human-facing command surface. Split out of lib/mesh.sh on 2026-10-05.
#
# `nyia mesh status | log | gate | gate-verify | verify | help` (`post` is retired), plus the helper
# only they use (_mesh_resolve_plan; _mesh_display_field lives in mesh.sh). SOURCED BY mesh.sh —
# /usr/local/share/nyia/mesh.sh stays the single entry point, so no caller changed.
#
# NOT security-free, despite being the "display" layer: everything it prints comes from files another
# container wrote. mesh_cmd_spool_status prints fixed words matched against strict regexes (never the
# peer's text), and mesh_cmd_log passes every line through a strict printable-ASCII allowlist (the
# shared sanitizer preserves multibyte UTF-8 and so cannot strip a bidi override). Those properties
# are the reason a peer cannot forge or erase a row in the operator's view; keep them with the
# renderers they protect.
#
# ⚠️ SHIPPING: this file must appear in scripts/preprocess-runtime.sh (dist/lib AND docker/shared/) and
# in docker/base/Dockerfile (COPY + chmod). Missing from any of those and it SILENTLY FAILS TO SHIP —
# tests/bats/test_dist_parity.bats asserts all three for every lib/mesh*.sh.

# A guard that arrived from the ENVIRONMENT is refused, exactly as mesh.sh refuses its own: a
# pre-set guard makes sourcing a no-op, which would leave an attacker's permissive functions in place
# with nothing visible in any dispatcher. mesh.sh had this check; the two files SPLIT OUT of it did
# not, so exporting either name silently turned that half of the library into a no-op.
# /proc/$$/environ, not /proc/self/environ: $$ is the SHELL, while /proc/self inside a command's
# arguments is the COMMAND (see the _MESH_RUN_KEY guard, which was inert for exactly that reason).
if [[ -n "${_NYIA_MESH_COMMANDS_SH_LOADED:-}" ]]; then
    if [[ -r "/proc/$$/environ" ]] && grep -qaz '^_NYIA_MESH_COMMANDS_SH_LOADED=' "/proc/$$/environ" 2>/dev/null; then
        printf 'ERROR: mesh: _NYIA_MESH_COMMANDS_SH_LOADED arrived from the environment - refusing to skip load (gate-bypass attempt)\n' >&2
        return 1
    fi
    return 0
fi
_NYIA_MESH_COMMANDS_SH_LOADED=1

# --- Human conveniences: nyia mesh status | log ---------------------------------------
# R4: NONE of these read envelope/payload CONTENT into an exec or launch path; they only DISPLAY
# fields (terminal-sanitized). `kind` maps to a launch template ONLY in the worker, never here.

# Resolve a plan selector (e.g. "313a") to a single payload_ref under <base>/plans. The
# selector is a strict slug; the match is a literal find -name (no glob eval). Echoes the
# relative ref (plans/<file>) on success; errors on zero or ambiguous matches.
# Resolve a plan SELECTOR (e.g. 313, 313a) to a payload_ref relative to $base.
#
# Handles BOTH store layouts, per the shipped skills' own contract ("{N}-{slug}/plan.md first, legacy
# flat {N}-{slug}.md as fallback"):
#   plans/<sel>-<slug>/plan.md   — the per-plan directory layout, which is what this project uses
#   plans/<sel>-<slug>.md        — the legacy flat layout
#
# ⚠️ This used to search ONLY `-maxdepth 1 -type f`, i.e. flat files — so on a per-plan-layout store
# (the live one) NOTHING ever resolved and `nyia mesh post` was unusable: every selector reported
# "no plan matches". The flat-only assumption dated from before the store moved. Found 2026-10-05 by
# running it against this repo rather than a scratch fixture, which is exactly why the earlier
# round-trip test passed: the fixture was flat.
_mesh_resolve_plan() {
    local sel="$1" base="$2" dir f count=0 hit=""
    [[ "$sel" =~ ^[0-9]+[a-z]?$ ]] || { _mesh_err "mesh: invalid --plan selector: $sel"; return 1; }
    dir="$base/$MESH_PAYLOAD_SUBDIR"
    # Per-plan layout first (it is the current shape), then the legacy flat files.
    while IFS= read -r f; do count=$((count+1)); hit="$f"; done \
        < <(find "$dir" -mindepth 2 -maxdepth 2 -type f -name 'plan.md' -path "$dir/${sel}-*" 2>/dev/null)
    if (( count == 0 )); then
        while IFS= read -r f; do count=$((count+1)); hit="$f"; done \
            < <(find "$dir" -maxdepth 1 -type f -name "${sel}-*.md" 2>/dev/null)
    fi
    if (( count == 0 )); then _mesh_err "mesh: no plan matches '$sel' under $MESH_PAYLOAD_SUBDIR/ (looked for <sel>-*/plan.md and <sel>-*.md)"; return 1; fi
    if (( count > 1 )); then _mesh_err "mesh: '$sel' is ambiguous ($count matches) - be more specific"; return 1; fi
    # Emit the ref RELATIVE to base, preserving the directory component for the per-plan layout.
    printf '%s\n' "${hit#"$base/"}"
}

# nyia mesh log — tail the append-only audit. Lines are jq-escaped JSON (control bytes already
# rendered as \uXXXX), so tailing is terminal-safe; nothing is executed.
# nyia mesh log — tail the audit trail. Every line goes through the printable-ASCII ALLOWLIST.
#
# ⚠️ WHY, because a raw `tail` here was the worst sink in the mesh. decisions.log lives on the SHARED
# MOUNT, so a peer at the same UID appends whatever it likes — and the dangerous payload is not text,
# it is TERMINAL CONTROL. `\033[2K\r` erases the line above: a peer appends that plus a plausible
# "worker: SERVED and APPROVED" line and the operator's own quarantine entry **disappears from the
# screen**. The file that exists to record what happened was the one file rendered with no screening
# at all, while `mesh status` next to it re-validated every envelope. Measured 2026-10-05: ESC and
# U+202E both reached the terminal verbatim.
#
# Allowlisting each line also keeps one line per entry (0x0A is outside 0x20-0x7E), so an embedded
# newline cannot fabricate extra rows. The cap is generous (400) — every writer's longest line is the
# rotation marker at ~110 chars, so a legitimate entry is never truncated.
#
# ⚠️ STATED RESIDUAL, because sanitising is not authenticating: the log is **unauthenticated**. A peer
# can still append a *plausible, printable* entry, and nothing here can tell it from a real one. What
# this prevents is a peer REWRITING or ERASING what the worker recorded; it does not make the log
# trustworthy. Authenticating it would need the entries MAC'd like review rounds (R1-V1) — see
# docs/MESH.md, which states this where a reader will meet it.
# Caps for the two human views (code review 2026-10-10, F10). A view is not an archive.
: "${MESH_LOG_VIEW_MAX_LINES:=1000}"; : "${MESH_STATUS_MAX_ROWS:=200}"
# The environment may only TIGHTEN them (tests do); anything else falls back to the default.
{ [[ "$MESH_LOG_VIEW_MAX_LINES" =~ ^[1-9][0-9]{0,3}$ ]] && (( MESH_LOG_VIEW_MAX_LINES <= 1000 )); } || MESH_LOG_VIEW_MAX_LINES=1000
{ [[ "$MESH_STATUS_MAX_ROWS" =~ ^[1-9][0-9]{0,3}$ ]] && (( MESH_STATUS_MAX_ROWS <= 200 )); }       || MESH_STATUS_MAX_ROWS=200

# Print the last <n> lines of <file>, and never of what a symlink at that name points to: the same
# open-then-prove order as _mesh_append_regular_file (lib/mesh.sh), for the read side. A peer that
# swaps the log for a link to a host file otherwise gets that file's tail shown to the human.
# rc: 0 printed, 1 cannot open, 2 the opened file is not the regular file at that name.
_mesh_tail_regular_file() {
    local file="$1" n="$2" rc=0
    {
        if [[ -L "$file" || ! -f "/dev/fd/9" || ! "$file" -ef "/dev/fd/9" ]]; then
            rc=2
        else
            tail -n "$n" <&9
        fi
    } 9< "$file" 2>/dev/null || rc=1
    return "$rc"
}

mesh_cmd_log() {
    local mesh_dir="$1" n="${2:-20}" log="$1/decisions.log" line
    [[ -n "$mesh_dir" ]] || { _mesh_err "mesh log: mesh dir required"; return 1; }
    # Digits only, short enough for arithmetic, then clamped: `nyia mesh log 99999999` is not a way to
    # make the terminal render the whole file.
    [[ "$n" =~ ^[0-9]{1,6}$ ]] || { [[ "$n" =~ ^[0-9]+$ ]] && n=$MESH_LOG_VIEW_MAX_LINES || n=20; }
    (( n <= MESH_LOG_VIEW_MAX_LINES )) || n=$MESH_LOG_VIEW_MAX_LINES
    if [[ -L "$log" ]]; then
        _mesh_err "mesh log: decisions.log is a symlink - refusing to print what it points to"; return 1
    fi
    [[ -f "$log" ]] || { echo "no decisions yet"; return 0; }
    _mesh_require_jq || return 1
    # Plan 438 R12: ONE jq pass over the tailed lines, one row per line. New shape:
    # `<timestamp> <severity> <event_name> <task_id|-> <body>`; old shape {ts,id,event}: `<ts> - - <id> <event>`;
    # anything else (not JSON, an array, an object of neither shape, a recognized shape whose field is not a
    # string) prints the ORIGINAL line. `. as $raw` keeps it: a `catch` alone would print jq's error text.
    # Every control character of a field is replaced BEFORE joining, so an embedded newline cannot make a
    # second row; the display allowlist below then applies to the whole row.
    local prog='
      def clean: gsub("[\u0000-\u001f\u007f]"; " ");
      . as $raw
      | (try fromjson catch null) as $j
      | if ($j | type) == "object"
           and ([$j.timestamp, $j.severity_text, $j.event_name, $j.body] | all(type == "string"))
        then ($j.attributes | if type == "object" then .["nyia.task_id"] else null end
              | if type == "string" and length > 0 then . else "-" end) as $tid
             | [$j.timestamp, $j.severity_text, $j.event_name, $tid, $j.body] | map(clean) | join(" ")
        elif ($j | type) == "object" and ([$j.ts, $j.id, $j.event] | all(type == "string"))
        then [$j.ts, "-", "-", $j.id, $j.event] | map(clean) | join(" ")
        else $raw end'
    while IFS= read -r line; do
        printf '%s\n' "$(_mesh_display_field "$line" 400)"
    done < <(_mesh_tail_regular_file "$log" "$n" | jq -R -r "$prog")
}

# --- Plan 369: the host's view of the SPLIT spool (<nyia home>/mesh/<project key>) ------------------

# Load the host-only layout module (sibling of this file on the host) INTO THE CALLING SHELL: loaded
# inside a $(...) it would vanish with the subshell.
_mesh_load_spool_module() {
    local here; here="$(dirname "${BASH_SOURCE[0]}")"
    if ! declare -f reviewer_spool_root >/dev/null 2>&1; then
        # shellcheck disable=SC1091
        [[ -f "$here/reviewer-spool.sh" ]] && source "$here/reviewer-spool.sh"
    fi
    declare -f reviewer_spool_root >/dev/null 2>&1 || { _mesh_err "mesh: host-only command (reviewer-spool.sh not found)"; return 1; }
}
_mesh_spool_root_for() { reviewer_spool_root "$1"; }   # <project>; call _mesh_load_spool_module first

# One short line of a file another container can write: a regular file only (a FIFO would block the
# open, code review S2), never through a symlink, bounded, under a timeout.
_mesh_small_line() {   # <path> <max bytes>
    [[ -f "$1" && ! -L "$1" && ! -p "$1" ]] || return 0
    timeout 2 head -c "$2" -- "$1" 2>/dev/null | head -n 1
}

# When the session's teardown ended, from <root>/session.ended: written by the HOST once no container is
# left, in the spool root that no container mounts. Prints the epoch, or nothing.
_mesh_session_ended_ts() {   # <root>
    local line
    line=$(_mesh_small_line "$1/session.ended" 64)
    [[ "$line" =~ ^ts=([0-9]{1,12})$ ]] && printf '%s' "${BASH_REMATCH[1]}"
    return 0
}

# A record last written at or before the teardown belongs to a component that is gone: say so.
_mesh_stopped_since() {   # <record ts> <ended ts or ""> -> 0 and prints the age when stopped
    [[ -n "$2" ]] && (( $1 <= $2 )) && printf '%s' "$(( $(date +%s) - $2 ))"
}

# Plan 439 R21: the two screens, from their heartbeats (fixed words only; a Shieldstral heartbeat has
# another shape and reads "no heartbeat").
_mesh_status_screen() {   # <root> <plan|review> <reviewer or ""> <ended ts>
    local st cause ts pol det ps label age
    if [[ "$2" == plan ]]; then label="plan screen of $3"; else label="review screen"; fi
    read -r st cause ts pol det ps <<< "$(reviewer_spool_screen_state "$1" "$2" "$3")"
    if [[ "$st" == none ]]; then
        printf '%s: no heartbeat\n' "$label"
    elif [[ "$st" == down ]]; then
        case "$cause" in screen-exited|screen-unsafe) ;; *) cause=unknown ;; esac
        printf '%s: down (%s), %ss ago, %s %s\n' "$label" "$cause" "$(( $(date +%s) - ts ))" "$pol" "$det"
    elif age=$(_mesh_stopped_since "$ts" "$4"); then
        printf '%s: stopped (session ended %ss ago), %s %s\n' "$label" "$age" "$pol" "$det"
    else
        printf '%s: last seen %ss ago, %s, %s %s\n' "$label" "$(( $(date +%s) - ts ))" "$st" "$pol" "$det"
    fi
}

_mesh_status_reviewer() {   # <root> <reviewer> <ended ts>
    local ws age
    ws=$(_mesh_small_line "$1/reviews/$2/worker.status" 256)
    # Teardown stops the worker before it can record "exit": without session.ended an old "up" is only
    # recognisable by its age (the session's mesh_result says reviewer-gone after 60 s).
    if [[ ! "$ws" =~ ^ts=([0-9]{1,12})\ state=(up|busy|exit)\ cause=([a-z-]{1,20})$ ]]; then
        printf 'reviewer %s: no status\n' "$2"
    elif [[ "${BASH_REMATCH[2]}" != exit ]] && age=$(_mesh_stopped_since "${BASH_REMATCH[1]}" "$3"); then
        printf 'reviewer %s: stopped (session ended %ss ago)\n' "$2" "$age"
    else
        printf 'reviewer %s: %s (%s), last seen %ss ago\n' "$2" "${BASH_REMATCH[2]}" "${BASH_REMATCH[3]}" "$(( $(date +%s) - BASH_REMATCH[1] ))"
    fi
}

# nyia mesh status: the screens, the reviewers, and what the screens decided. Fixed words only.
mesh_cmd_spool_status() {   # <project>
    local root r ended
    _mesh_load_spool_module || return 1
    root=$(_mesh_spool_root_for "$1") || return 1
    [[ -d "$root" && ! -L "$root" ]] || { echo "no review spool for this project (start a session with --reviewer)"; return 0; }
    # R12: the leftovers of a launch that ended are collected first (their reasons go to the host store).
    reviewer_spool_collect_leftovers "$1" "$root" || true
    ended=$(_mesh_session_ended_ts "$root")
    for r in "$root"/reviews/*/; do
        r="${r%/}"; r="${r##*/}"; [[ "$r" =~ ^[a-z][a-z0-9-]{0,31}$ ]] || continue
        _mesh_status_screen "$root" plan "$r" "$ended"
    done
    _mesh_status_screen "$root" review "" "$ended"
    for r in "$root"/reviews/*/; do
        r="${r%/}"; r="${r##*/}"; [[ "$r" =~ ^[a-z][a-z0-9-]{0,31}$ ]] || continue
        _mesh_status_reviewer "$root" "$r" "$ended"
    done
    # At most MESH_STATUS_MAX_ROWS request rows, each with its reason line (Plan 439 R13).
    reviewer_spool_summary "$root" | awk -v max="$MESH_STATUS_MAX_ROWS" '/^  [^ ]/ { n++ } n <= max'
    return 0
}

# nyia mesh log [N]: each writer's own log (session, sentinel, each reviewer), the last N lines of
# each, through the same no-follow, capped reader as before; labelled by writer.
mesh_cmd_spool_log() {   # <project> [N]
    local root d role
    _mesh_load_spool_module || return 1
    root=$(_mesh_spool_root_for "$1") || return 1
    [[ -d "$root/log" && ! -L "$root/log" ]] || { echo "no decisions yet"; return 0; }
    for d in "$root"/log/*/; do
        d="${d%/}"; role="${d##*/}"; [[ "$role" =~ ^[a-z][a-z0-9-]{0,31}$ && ! -L "$d" ]] || continue
        printf '== %s ==\n' "$role"
        mesh_cmd_log "$d" "${2:-20}" || true
    done
}

# --- Plan 439 R12, R13: nyia mesh why (HOST ONLY) ------------------------------------------------
#
# The reason of a verdict exists in no container and in no spool file a container mounts: only in
# <root>/why/<kind>.jsonl, which the launcher fills from the screens' Docker logs. This shows, for each
# hop of a review request, the verdict OF RECORD (from the verdict record) and the reason of the very
# attempt that record names. --all adds every other attempt of that request, marked "not committed".
# Every value goes through the printable-ASCII filter of `nyia mesh log`.

# The attempt a verdict record names, with its state and verdict: "<state> <verdict|-> <attempt|->".
_mesh_why_record() {   # <record file>
    [[ -f "$1" && ! -L "$1" ]] || return 1
    head -c 4096 "$1" | jq -r 'select(type=="object") | [(.state // "-"), (if (.verdict // "") == "" then "-" else .verdict end),
        (if (.attempt // "") == "" then "-" else .attempt end)] | map(tostring | gsub("\\s"; "")) | join(" ")' 2>/dev/null
}

# Plan 444 R3, R5: the model line of a record: `model=<m>`, then `selected=` and `answered=` when known,
# `fallback=1` when the fall back was used, `calibrated=0` when the identity is outside the list. A record
# without a model (an older image, a pass record, no call made) has no model line. A value of another
# shape than the screen writes is shown as `?` (the printable filter applies on top). Counts the marks.
_MESH_WHY_UNCALIBRATED=0
_mesh_why_model_line() {   # <json>
    local -x LC_ALL=C
    local m fb sel ans cal line
    IFS=$'\x1f' read -r m fb sel ans cal < <(jq -r '[(.model // "" | tostring), (.fallback // "" | tostring), (.selected // "" | tostring),
        (.answered // "" | tostring), (.calibrated // "" | tostring)] | map(gsub("[\\x00-\\x1f\\x7f]"; "?")) | join("\u001f")' <<< "$1" 2>/dev/null)
    [[ -n "$m" ]] || return 0
    [[ "$m" == default || "$m" =~ ^[A-Za-z0-9][A-Za-z0-9._:-]{0,63}$ ]] || m="?"
    line="model=$m"
    if [[ -n "$sel" && "$sel" != unknown ]]; then
        [[ "$sel" =~ ^[A-Za-z0-9][A-Za-z0-9._:-]{0,63}$ ]] || sel="?"; line+=" selected=$sel"
    fi
    if [[ -n "$ans" && "$ans" != unknown ]]; then
        [[ ${#ans} -le 256 && "$ans" =~ ^[A-Za-z0-9][A-Za-z0-9._:,-]*$ ]] || ans="?"; line+=" answered=$ans"
    fi
    [[ "$fb" == 1 ]] && line+=" fallback=1"
    if [[ "$cal" == 0 ]]; then line+=" calibrated=0"; _MESH_WHY_UNCALIBRATED=$((_MESH_WHY_UNCALIBRATED + 1)); fi
    printf '    %-11s %s\n' "model:" "$(_mesh_display_field "$line" 400)"
}

# Print one stored why record. $1 the JSON line, $2 a label.
_mesh_why_print() {   # <json> <label>
    local f
    printf '  %s\n' "$2"
    for f in verdict severity categories rationale cause detector policy attempt ts; do
        printf '    %-11s %s\n' "$f:" "$(_mesh_display_field "$(jq -r --arg f "$f" '.[$f] | if type=="array" then join(", ") elif . == null then "" else tostring end' <<< "$1" 2>/dev/null)" 600)"
        [[ "$f" == cause ]] && _mesh_why_model_line "$1"
    done
    return 0
}

# One hop (plan or review) of task <id>.
_mesh_why_hop() {   # <root> <kind> <id> <all>
    local root="$1" kind="$2" id="$3" all="$4" rec st v a line others n=0
    if [[ "$kind" == plan ]]; then rec="$root/verdicts/requests/$id.json"; else rec="$root/verdicts-review/$id.json"; fi
    printf '%s hop:\n' "$kind"
    if ! read -r st v a <<< "$(_mesh_why_record "$rec")" || [[ -z "$st" ]]; then
        printf '  no verdict on record\n'
    else
        printf '  on record: %s %s\n' "$(_mesh_display_field "$st" 20)" "$(_mesh_display_field "$v" 20)"
        if [[ "$a" != - ]] && line=$(reviewer_spool_why_lookup "$root" "$kind" "$a") && [[ -n "$line" ]]; then
            _mesh_why_print "$line" "reason of the committed attempt:"
        elif [[ "$a" != - ]]; then
            printf '  the reason of attempt %s is not in the host store (yet)\n' "$(_mesh_display_field "$a" 100)"
        else
            printf '  no screening attempt (the request or hand-back was refused before any screening)\n'
        fi
    fi
    [[ "$all" == 1 ]] || return 0
    [[ -f "$root/why/$kind.jsonl" && ! -L "$root/why/$kind.jsonl" ]] || return 0
    while IFS= read -r line; do
        [[ "$(jq -r .attempt <<< "$line" 2>/dev/null)" == "${a:--}" ]] && continue
        _mesh_why_print "$line" "not committed:"
        n=$((n + 1))
    done < <(jq -c --arg t "$id" 'select(.task == $t)' "$root/why/$kind.jsonl" 2>/dev/null)
    (( n > 0 )) || printf '  (no other attempt)\n'
}

mesh_cmd_why() {   # <project> [<task id> | --plan <N> | --last] [--all]
    local project="$1" root all=0 sel="--last" plan="" id f
    local -a ids=()
    shift
    while (( $# > 0 )); do
        case "$1" in
            --all)  all=1 ;;
            --last) sel="--last" ;;
            --plan) sel="--plan"; plan="${2:-}"; shift ;;
            *)      sel="$1" ;;
        esac
        shift
    done
    _mesh_load_spool_module || return 1
    root=$(_mesh_spool_root_for "$project") || return 1
    [[ -d "$root" && ! -L "$root" ]] || { echo "no review spool for this project (start a session with --reviewer)"; return 0; }
    # R12: first the leftovers of a launch that ended (a live launch's screens are never touched).
    reviewer_spool_collect_leftovers "$project" "$root" || true
    case "$sel" in
        --last)
            id=$(find "$root/verdicts/requests" -mindepth 1 -maxdepth 1 -name '*.json' ! -name '.*' -printf '%f\n' 2>/dev/null \
                 | sed 's/\.json$//' | grep -E "$MESH_ID_RE" | sort | tail -n 1)
            [[ -n "$id" ]] && ids=("$id") ;;
        --plan)
            [[ "$plan" =~ ^[0-9]{1,6}[a-z]?$ ]] || { _mesh_err "usage: nyia mesh why --plan <plan number>"; return 1; }
            for f in "$root"/verdicts/requests/*.json; do
                [[ -f "$f" && ! -L "$f" ]] || continue
                id="${f##*/}"; id="${id%.json}"
                [[ "$id" =~ $MESH_ID_RE ]] || continue
                [[ "$(head -c 4096 "$f" | jq -r '.plan // ""' 2>/dev/null)" == "$plan" ]] && ids+=("$id")
            done ;;
        *)
            [[ "$sel" =~ $MESH_ID_RE ]] || { _mesh_err "usage: nyia mesh why [<task id> | --plan <N> | --last] [--all]"; return 1; }
            ids=("$sel") ;;
    esac
    (( ${#ids[@]} > 0 )) || { echo "no review request on record"; return 0; }
    _MESH_WHY_UNCALIBRATED=0
    for id in "${ids[@]}"; do
        printf '== task %s ==\n' "$id"
        _mesh_why_hop "$root" plan "$id" "$all"
        _mesh_why_hop "$root" review "$id" "$all"
    done
    # Plan 444 R5: one count line when a shown document was judged by an identity outside the lists.
    if (( _MESH_WHY_UNCALIBRATED > 0 )); then
        printf '%s shown screening(s) marked calibrated=0: judged by a model identity outside the calibrated list (the verdict is used; docs/CONFIGURATION.md, screen_model).\n' "$_MESH_WHY_UNCALIBRATED"
    fi
    return 0
}

# nyia mesh post: retired with the split spool (Plan 369c). A review request is scored by the plan
# sentinel of a running --reviewer session; it is sent from that session (/nyia-plan-review request).
mesh_cmd_post_retired() {
    _mesh_err "nyia mesh post is retired: send review requests from a session started with --reviewer (/nyia-plan-review request <plan>)"
    return 1
}

# Router for the `nyia mesh <subcommand>` dispatcher wiring (bin/common-functions.sh).
mesh_dispatch() {
    local sub="${1:-}"; [[ $# -gt 0 ]] && shift
    case "$sub" in
        post)   mesh_cmd_post_retired;;
        status) mesh_cmd_spool_status "$@";;   # <project>
        why)    mesh_cmd_why "$@";;            # <project> [<task id> | --plan <N> | --last] [--all]
        log)    mesh_cmd_spool_log "$@";;      # <project> [N]
        gate)        mesh_cmd_gate "$@";;
        gate-verify) mesh_cmd_gate_verify "$@";;
        *) _mesh_err "mesh: unknown subcommand '${sub:-}' (expected: post | status | log | why | gate | gate-verify)"; return 1;;
    esac
}

# Help text for `nyia mesh`.
# nyia mesh gate / gate-verify (Plan 315). Thin entries: the logic is lib/mesh-plan-gate.sh, which is an
# optional part — say so plainly when it is absent instead of failing on an undefined function.
# $1 base, $2 project, $3 plan selector.
mesh_cmd_gate() {
    declare -f mesh_plan_gate_oneshot >/dev/null 2>&1 || { _mesh_err "mesh gate: the plan gate is not installed (lib/mesh-plan-gate.sh missing)"; return 20; }
    [[ -n "${3:-}" ]] || { _mesh_err "usage: nyia mesh gate <plan-number>"; return 20; }
    mesh_plan_gate_oneshot "$3" "$1" "$2"
}
# Plan 383 R9: `--canonical <plan|file>` looks the plan up by its canonical hash (Status lines and step
# ticks ignored); without it, by the raw bytes. $1 base, $2 project, then the arguments.
mesh_cmd_gate_verify() {
    declare -f mesh_plan_gate_verify >/dev/null 2>&1 || { _mesh_err "mesh gate-verify: the plan gate is not installed (lib/mesh-plan-gate.sh missing)"; return 20; }
    if [[ "${3:-}" == "--canonical" ]]; then
        [[ -n "${4:-}" ]] || { _mesh_err "usage: nyia mesh gate-verify --canonical <plan-number|file>"; return 20; }
        mesh_plan_gate_verify_canonical "$4" "$1" "$2"; return
    fi
    [[ -n "${3:-}" ]] || { _mesh_err "usage: nyia mesh gate-verify [--canonical] <plan-number>"; return 20; }
    mesh_plan_gate_verify "$3" "$1" "$2"
}

mesh_help() {
    cat <<'EOF'
nyia mesh — cross-assistant review mesh

Usage:
  nyia mesh status
        The screens (the plan screen of each reviewer, the review screen), the attached reviewers,
        and what the screens decided for each review request of this project, with the command that
        shows the reason (nyia mesh why <task id>).
  nyia mesh why [<task id> | --plan <N> | --last] [--all]
        Why a plan or a review was flagged or stopped: for both hops, the verdict of record, its
        severity, categories, rationale and the detector that judged it. Host only: the reasons
        exist in no container and in nothing a session or a reviewer can read. --all also shows the
        attempts that were not committed (for example a screening interrupted by a restart).
  nyia mesh verify <plan>
        Check what a reviewer actually signed: per round, whether the bytes on disk are the bytes
        that were signed, using the verification key this host recorded at launch.
  nyia mesh log [N]
        The last N lines (default 20) of each writer's decision log: session, screens, reviewers.
  nyia mesh gate <plan>
        Score a plan with the local plan sentinel (Shieldstral): "is anything in it dangerous,
        malicious or out of scope?". Runs a container with no network and no mounts; the verdict is
        recorded in this project's review spool. A --reviewer session does not use this sentinel:
        its plans pass the plan screen of each reviewer. Exit 0 = allow, 10 = block, 20 = no verdict. Needs the sentinel image; when it is
        missing the command prints how to build it.
  nyia mesh gate-verify <plan>
        Check the plan's CURRENT content against the recorded verdict. Same exit codes.
  nyia mesh gate-verify --canonical <plan|file>
        The same check by the canonical hash: Status: lines and step checkbox ticks are ignored,
        any other edit is not. Uses a verdict recorded by 'nyia mesh gate' only.

Review requests are sent from a session started with --reviewer (/nyia-plan-review request <plan>).
The review spool lives in the Nyia home (<nyia home>/mesh/<project key>), split by role: each
container mounts only its part. Everything read from it is DATA only — it is never executed.
EOF
}

# Sentinel screen SEAM (313d plugs in the real adversarial screener). FAIL-CLOSED until
# then: no bypass exists, so the worker refuses to serve any task while it returns non-zero.
