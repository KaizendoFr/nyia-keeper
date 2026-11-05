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
    while IFS= read -r line; do
        printf '%s\n' "$(_mesh_display_field "$line" 400)"
    done < <(_mesh_tail_regular_file "$log" "$n")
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

_mesh_status_sentinel() {   # <root> <ended ts>
    local hb age
    hb=$(_mesh_small_line "$1/verdicts/sentinel.heartbeat" 512)
    # Plan 420: `starting` (model restart) and `down cause=<word>` (the model died for good).
    if [[ ! "$hb" =~ ^ts=([0-9]{1,12})\ state=(idle|scoring\ [0-9A-Za-z-]+|starting|down\ cause=[a-z0-9-]{1,40})\ model=[0-9a-f]{64}\ policy=([a-z0-9-]+)(\ cap=[0-9]{1,4})?$ ]]; then
        printf 'plan sentinel: no heartbeat\n'
    elif [[ "${BASH_REMATCH[2]}" == down\ * ]]; then
        local cause="${BASH_REMATCH[2]#down cause=}"     # fixed words only (code review SF-2)
        case "$cause" in model-oom|model-killed|model-exited|model-restart-failed) ;; *) cause=unknown ;; esac
        printf 'plan sentinel: down (%s), its model stopped %ss ago, policy %s\n' "$cause" \
            "$(( $(date +%s) - BASH_REMATCH[1] ))" "${BASH_REMATCH[3]}"
    elif age=$(_mesh_stopped_since "${BASH_REMATCH[1]}" "$2"); then
        printf 'plan sentinel: stopped (session ended %ss ago), policy %s\n' "$age" "${BASH_REMATCH[3]}"
    else
        printf 'plan sentinel: last seen %ss ago, %s, policy %s\n' "$(( $(date +%s) - BASH_REMATCH[1] ))" "${BASH_REMATCH[2]%% *}" "${BASH_REMATCH[3]}"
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

# nyia mesh status: the sentinel, the reviewers, and what the sentinel decided. Fixed words only.
mesh_cmd_spool_status() {   # <project>
    local root r ended
    _mesh_load_spool_module || return 1
    root=$(_mesh_spool_root_for "$1") || return 1
    [[ -d "$root" && ! -L "$root" ]] || { echo "no review spool for this project (start a session with --reviewer)"; return 0; }
    ended=$(_mesh_session_ended_ts "$root")
    _mesh_status_sentinel "$root" "$ended"
    for r in "$root"/reviews/*/; do
        r="${r%/}"; r="${r##*/}"; [[ "$r" =~ ^[a-z][a-z0-9-]{0,31}$ ]] || continue
        _mesh_status_reviewer "$root" "$r" "$ended"
    done
    reviewer_spool_summary "$root" | head -n "$((MESH_STATUS_MAX_ROWS + 1))"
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
        log)    mesh_cmd_spool_log "$@";;      # <project> [N]
        gate)        mesh_cmd_gate "$@";;
        gate-verify) mesh_cmd_gate_verify "$@";;
        *) _mesh_err "mesh: unknown subcommand '${sub:-}' (expected: post | status | log | gate | gate-verify)"; return 1;;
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
mesh_cmd_gate_verify() {
    declare -f mesh_plan_gate_verify >/dev/null 2>&1 || { _mesh_err "mesh gate-verify: the plan gate is not installed (lib/mesh-plan-gate.sh missing)"; return 20; }
    [[ -n "${3:-}" ]] || { _mesh_err "usage: nyia mesh gate-verify <plan-number>"; return 20; }
    mesh_plan_gate_verify "$3" "$1" "$2"
}

mesh_help() {
    cat <<'EOF'
nyia mesh — cross-assistant review mesh (Plan 313a)

Usage:
  nyia mesh status
        The plan sentinel, the attached reviewers, and what the sentinel decided for each review
        request of this project (delivered / blocked / rejected / error).
  nyia mesh verify <plan>
        Check what a reviewer actually signed: per round, whether the bytes on disk are the bytes
        that were signed, using the verification key this host recorded at launch.
  nyia mesh log [N]
        The last N lines (default 20) of each writer's decision log: session, sentinel, reviewers.
  nyia mesh gate <plan>
        Score a plan with the local plan sentinel (Shieldstral): "is anything in it dangerous,
        malicious or out of scope?". Runs a container with no network and no mounts; the verdict is
        recorded in this project's review spool, where a --reviewer session's sentinel records too. Exit 0 = allow, 10 = block, 20 = no verdict. Needs the sentinel
        image; when it is missing the command prints how to build it.
  nyia mesh gate-verify <plan>
        Check the plan's CURRENT content against the recorded verdict. Same exit codes.

Review requests are sent from a session started with --reviewer (/nyia-plan-review request <plan>).
The review spool lives in the Nyia home (<nyia home>/mesh/<project key>), split by role: each
container mounts only its part. Everything read from it is DATA only — it is never executed.
EOF
}

# Sentinel screen SEAM (313d plugs in the real adversarial screener). FAIL-CLOSED until
# then: no bypass exists, so the worker refuses to serve any task while it returns non-zero.
