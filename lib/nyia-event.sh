#!/usr/bin/env bash
# SPDX-License-Identifier: AGPL-3.0-or-later OR Proprietary
# Copyright (c) 2024 Nyia Keeper Contributors
#
# Plan 438: ONE machine-log format (JSON Lines, OpenTelemetry field names) and ONE helper.
#
#   nyia_event <file> <severity> <event_name> <body> [key=value ...]
#
# One line per call, five top-level fields: timestamp, severity_text, event_name, body, attributes.
# The same file is the source of the mesh session log, the sentinel log and the host events log
# (nyia_host_event, R10). It is copied by scripts/preprocess-runtime.sh into docker/shared/ and
# dist/runtime/lib/, and both images COPY it, so no second copy can drift.
#
# What it does, in this order, ALL under one lock (R18):
#   (1) validate the sink and every generation path (refusal = nothing changed),
#   (2) close a cut line (an interrupted event write left no final newline),
#   (3) rotate when the sink is over the cap (R16), or create it complete (marker first) when the
#       state rule says so,
#   (4) append the line through the proven descriptor (R17).
#
# Return codes: 0 written, 1 cannot open/write/lock, 2 bad arguments, 3 no jq, 4 sink not a regular file.
# It never creates the sink's directory, never reads files or stdin for content, and builds every
# line with jq --arg (never string concatenation).
#
# WHAT THE SAFETY RULES ARE WORTH depends on who can write the sink's directory (R19): the host
# events directory is host-only, so they hold as written; the mesh and sentinel spool directories are
# mounted read-write into containers, so there they order the cooperating writers and nothing more.

if [[ -n "${_NYIA_EVENT_SH_LOADED:-}" ]]; then
    if [[ -r "/proc/$$/environ" ]] && grep -qaz '^_NYIA_EVENT_SH_LOADED=' "/proc/$$/environ" 2>/dev/null; then
        printf 'ERROR: nyia-event: _NYIA_EVENT_SH_LOADED arrived from the environment - refusing to skip load\n' >&2
        return 1
    fi
    return 0
fi
_NYIA_EVENT_SH_LOADED=1

# Rotation (R16): cap in bytes and generations kept. A test may lower the cap; a bad value is ignored.
NYIA_EVENT_MAX_BYTES="${NYIA_EVENT_MAX_BYTES:-5242880}"
NYIA_EVENT_KEEP="${NYIA_EVENT_KEEP:-2}"
[[ "$NYIA_EVENT_MAX_BYTES" =~ ^[1-9][0-9]{0,11}$ ]] || NYIA_EVENT_MAX_BYTES=5242880
[[ "$NYIA_EVENT_KEEP" =~ ^[1-9]$ ]] || NYIA_EVENT_KEEP=2

# nyia_append_regular_file <file> — append stdin to <file>, never THROUGH a link (R17).
# 1. before opening: the path is absent, or a regular file that is not a link (else rc 4, not opened:
#    a FIFO that is simply there cannot block the call);
# 2. open for append, then prove on the open descriptor that it is a regular file, the same file as the
#    path, and that the path is not a link (else rc 4, nothing written);
# 3. write through that descriptor only.
# rc: 0 appended, 1 cannot open or write, 4 not a regular file.
# Limits, stated and not coded around (R17): between check 1 and the open, a process that can write the
# directory can put a FIFO there or a dangling link (an EMPTY file is then created at its target).
# _nyia_event_fd9_proven <file> — the proof on the OPEN descriptor 9: not a link now, a regular file, and
# the same inode as <file>. The caller opened `9>> "$file"`; nothing is written when this fails.
_nyia_event_fd9_proven() {
    [[ ! -L "$1" && -f /dev/fd/9 && "$1" -ef /dev/fd/9 ]]
}

nyia_append_regular_file() {
    local file="$1" rc=0
    if [[ -L "$file" ]] || { [[ -e "$file" ]] && [[ ! -f "$file" ]]; }; then
        return 4
    fi
    {
        if ! _nyia_event_fd9_proven "$file"; then
            rc=4
        else
            cat >&9 || rc=1
        fi
    } 9>> "$file" 2>/dev/null || rc=1
    return "$rc"
}

# _nyia_event_line <severity> <event_name> <body> [key=value ...] — the line, or rc 2/3.
_nyia_event_line() {
    local -x LC_ALL=C
    local sev="$1" name="$2" body="$3" kv k v
    local -a pos=()
    shift 3
    case "$sev" in INFO|WARN|ERROR) ;; *) return 2 ;; esac
    [[ "$name" =~ ^[a-z][a-z0-9_]*(\.[a-z][a-z0-9_]*){1,3}$ ]] || return 2
    for kv in "$@"; do
        [[ "$kv" == *=* ]] || return 2
        k="${kv%%=*}"; v="${kv#*=}"
        case "$k" in component|task_id|assistant|project|file) ;; *) return 2 ;; esac
        pos+=("nyia.$k" "$v")
    done
    command -v jq >/dev/null 2>&1 || return 3
    jq -acn --arg ts "$(date -u +%Y-%m-%dT%H:%M:%SZ)" --arg sev "$sev" --arg ev "$name" --arg body "$body" \
        '[$ARGS.positional as $p | range(0; $p | length; 2) | {key: $p[.], value: ($p[. + 1] | .[0:200])}] as $a
         | {timestamp: $ts, severity_text: $sev, event_name: $ev, body: ($body | .[0:300]),
            attributes: ($a | from_entries)}' --args -- "${pos[@]+"${pos[@]}"}" 2>/dev/null || return 3
}

# _nyia_event_path_ok <path> — 0 when the path is absent or a regular file that is not a link.
_nyia_event_path_ok() {
    [[ -L "$1" ]] && return 1
    [[ ! -e "$1" ]] && return 0
    [[ -f "$1" ]]
}

# _nyia_event_new_sink <sink> <body> [key=value ...] — create the sink COMPLETE: one log.rotated line
# in a new temp file of the same directory (mktemp, 0600), then an atomic rename. The sink is either
# absent or starts with a whole marker line; a half-written marker can only be in a temp file.
_nyia_event_new_sink() {
    local sink="$1" body="$2" tmp line
    shift 2
    line="$(_nyia_event_line WARN log.rotated "$body" "$@")" || return 1
    tmp="$(mktemp "${sink%/*}/.${sink##*/}.new.XXXXXX" 2>/dev/null)" || return 1
    if printf '%s\n' "$line" > "$tmp" 2>/dev/null && mv -f -- "$tmp" "$sink" 2>/dev/null; then
        return 0
    fi
    rm -f -- "$tmp" 2>/dev/null
    return 1
}

# nyia_event_rotate <sink> [key=value ...] — called by nyia_event under the lock, never alone.
# Past the cap: drop the oldest generation, shift the rest, move the sink to .1, create the new sink
# with its marker. Also repairs the state a stopped rotation leaves: sink absent or empty while .1
# exists = create it with its marker. rc 0 done or nothing to do, 1 failed.
nyia_event_rotate() {
    local sink="$1" sz i msg
    shift
    local keep="$NYIA_EVENT_KEEP"
    sz=0
    [[ -f "$sink" ]] && sz="$(wc -c < "$sink" 2>/dev/null | tr -d ' ')"
    [[ "$sz" =~ ^[0-9]+$ ]] || sz=0
    if (( sz > NYIA_EVENT_MAX_BYTES )); then
        rm -f -- "${sink}.${keep}" 2>/dev/null || return 1
        for (( i = keep - 1; i >= 1; i-- )); do
            if [[ -e "${sink}.${i}" ]]; then mv -f -- "${sink}.${i}" "${sink}.$((i + 1))" 2>/dev/null || return 1; fi
        done
        mv -f -- "$sink" "${sink}.1" 2>/dev/null || return 1
        msg="log rotated at ${sz} bytes; ${keep} generation(s) retained, older entries are gone"
        _nyia_event_new_sink "$sink" "$msg" "$@"
        return
    fi
    if [[ ! -s "$sink" && -e "${sink}.1" ]]; then
        msg="log recreated after a rotation; ${keep} generation(s) retained, older entries are gone"
        _nyia_event_new_sink "$sink" "$msg" "$@"
        return
    fi
    return 0
}

# _nyia_event_locked <sink> <line> [key=value ...] — the critical section, order (1) to (4) above.
_nyia_event_locked() {
    local sink="$1" line="$2" i last
    shift 2
    # (1) validate first, change after: the sink and every generation path.
    _nyia_event_path_ok "$sink" || return 4
    for (( i = 1; i <= NYIA_EVENT_KEEP; i++ )); do
        _nyia_event_path_ok "${sink}.${i}" || return 4
    done
    # (2) close a cut line: a non-empty sink whose last byte is not a newline.
    if [[ -s "$sink" ]]; then
        last="$(tail -c 1 -- "$sink" 2>/dev/null | od -An -tx1 | tr -d ' \n')"
        if [[ "$last" != 0a ]]; then
            printf '\n' | nyia_append_regular_file "$sink" || return $?
        fi
    fi
    # (3) rotate, or create the sink complete.
    nyia_event_rotate "$sink" "$@" || return 1
    # (4) append.
    printf '%s\n' "$line" | nyia_append_regular_file "$sink"
}

# nyia_event <file> <severity> <event_name> <body> [key=value ...]
nyia_event() {
    local sink="${1:-}" line rc=0 dir wait="${NYIA_EVENT_LOCK_WAIT:-10}" a
    (( $# >= 4 )) || return 2
    [[ -n "$sink" ]] || return 2
    shift
    line="$(_nyia_event_line "$@")" || return $?
    [[ -n "$line" ]] || return 3
    shift 3   # severity, event_name, body: what is left is the attributes
    local -a mk=()
    for a in "$@"; do [[ "$a" == component=* ]] && mk+=("$a"); done   # the marker carries the component only
    dir="${sink%/*}"
    [[ "$sink" == */* ]] || dir="."
    [[ "$wait" =~ ^([1-9]|10)$ ]] || wait=10
    # The lock is the sink's PARENT DIRECTORY, opened read-only: its identity does not change when
    # rotation renames the sink, and opening it creates nothing.
    {
        if flock -w "$wait" 8 2>/dev/null; then
            _nyia_event_locked "$sink" "$line" ${mk[@]+"${mk[@]}"} || rc=$?
        else
            rc=1
        fi
    } 2>/dev/null 8< "$dir" || rc=1
    return "$rc"
}

# --- Host events (R10): one small function, unused inside the images ---------------------------------

# nyia_host_event <project> <severity> <event_name> <body> [key=value ...]
# The sink is <host run dir>/events/events.jsonl, with the run dir picked exactly as nyia_cache_lock_path
# picks it (nyia_host_run_dir <project> <mounted workspace dirs>: outside every mounted dir, 0700, a
# link or a foreign owner refused). Failure to record never changes the launch: the callers add `|| true`.
# It writes NOTHING (rc 1) when:
#   - the run dir or the events dir cannot be resolved or prepared;
#   - the events dir lies inside, or is, a mounted directory (R5-MF1);
#   - a directory it was given equals, contains or lies inside the events dir (owner decision
#     D-20261214-101500-mf1b: a session mounted there could write the log).
nyia_host_event() {
    local project="${1:-}" run dir d
    local -a given=()
    (( $# >= 4 )) || return 2
    shift
    declare -f nyia_host_run_dir >/dev/null 2>&1 && declare -f nyia_host_sink_is_exposed >/dev/null 2>&1 \
        && declare -f _nyia_prepare_run_dir >/dev/null 2>&1 || return 1
    [[ -n "$project" ]] || return 1
    given=("$project" ${_NYIA_WS_MOUNT_DIRS[@]+"${_NYIA_WS_MOUNT_DIRS[@]}"})
    run="$(nyia_host_run_dir "${given[@]}" 2>/dev/null)" || return 1
    dir="$run/events"
    _nyia_prepare_run_dir "$dir" 2>/dev/null || return 1
    nyia_host_sink_is_exposed "$dir" "${given[@]}" && return 1
    nyia_event "$dir/events.jsonl" "$@"
}
