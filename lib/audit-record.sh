#!/usr/bin/env bash
# SPDX-License-Identifier: AGPL-3.0-or-later OR Proprietary
# Copyright (c) 2024 Nyia Keeper Contributors
#
# Plan 461: the records the HOST writes to the audit log, and the launch's audit state. Host only (sourced by
# bin/common-functions.sh after lib/audit-collector.sh). A session never writes: the host sends everything.
#
# One record = the fixed prefix "NYK1 " + one line of JSON built by jq from fixed fields in a FIXED key order
# (the same order docker/audit/syslog-ng.conf checks). Values are cut to the bounds the collector checks. A record
# over 1024 bytes is replaced by an `oversized` record (length and sha256 only). The audit never breaks a launch:
# one warning line, then the launch goes on (NYIA_AUDIT_STATE=failed); only --require-audit refuses (rc 76).

if [[ -n "${_NYIA_AUDIT_RECORD_LOADED:-}" ]]; then return 0; fi
_NYIA_AUDIT_RECORD_LOADED=1

NYIA_AUDIT_RC_REFUSED=76     # --require-audit and the audit is not ready (docs/AUTOMATE_CONTRACT.md, section 11)
declare -f nyia_audit_require_refuse >/dev/null 2>&1 || source "$(dirname "${BASH_SOURCE[0]}")/contract-audit.sh"
NYIA_AUDIT_STATE=""          # "" = not begun, ready | failed | off
NYIA_AUDIT_LAUNCH=""
NYIA_AUDIT_MAX_BYTES="${NYIA_AUDIT_MAX_BYTES:-1024}"   # a test may lower it; the sender and the collector cap at 1024
[[ "$NYIA_AUDIT_MAX_BYTES" =~ ^[1-9][0-9]{1,3}$ ]] && (( NYIA_AUDIT_MAX_BYTES <= 1024 )) || NYIA_AUDIT_MAX_BYTES=1024

# The one fixed list of optional fields, in the order the collector's pattern wants them.
_NYIA_AUDIT_JQ='
def idv: tostring | gsub("[^A-Za-z0-9._:-]"; "_") | .[0:64];
def put($k; $t):
    if ($f[$k] // "") == "" then {}
    elif $t == "n" then {($k): ($f[$k] | tonumber)}
    elif $t == "h" then {($k): $f[$k]}
    else {($k): ($f[$k] | idv)} end;
{v: 1, stream: "keeper", launch: ($launch | idv), kind: $kind}
 + put("assistant"; "s") + put("image"; "h") + put("reviewer"; "s") + put("screens"; "s") + put("network"; "s")
 + put("command_mode"; "s") + put("mounts"; "n") + put("mounts_sha"; "h") + put("project"; "h") + put("exit"; "n")
 + put("duration"; "n") + put("reason"; "s") + put("verdict"; "s") + put("len"; "n") + put("sha"; "h")'

# nyia_audit_record <kind> [key=value ...] - the record line on stdout, or rc 1. An unknown key is ignored.
nyia_audit_record() {
    local kind="$1" kv rec; shift
    local -a args=()
    for kv in "$@"; do
        [[ "$kv" == *=* && "${kv%%=*}" =~ ^[a-z_]+$ && "${kv%%=*}" != launch && "${kv%%=*}" != kind ]] && args+=(--arg "${kv%%=*}" "${kv#*=}")
    done
    command -v jq >/dev/null 2>&1 || return 1
    # $f is the object of the key=value pairs: built from named arguments, then used by put().
    rec="$(jq -nc --arg launch "${NYIA_AUDIT_LAUNCH:-none}" --arg kind "$kind" ${args[@]+"${args[@]}"} \
        '$ARGS.named as $n | ($n | del(.launch, .kind)) as $f | '"$_NYIA_AUDIT_JQ" 2>/dev/null)" || return 1
    rec="NYK1 $rec"
    if (( ${#rec} > NYIA_AUDIT_MAX_BYTES )); then
        rec="NYK1 $(jq -nc --arg launch "${NYIA_AUDIT_LAUNCH:-none}" --arg len "${#rec}" --arg sha "$(printf '%s' "$rec" | sha256sum | cut -d' ' -f1)" \
            '{v: 1, stream: "keeper", launch: ($launch | gsub("[^A-Za-z0-9._:-]"; "_") | .[0:64]), kind: "oversized", len: ($len | tonumber), sha: $sha}')"
    fi
    printf '%s' "$rec"
}

_nyia_audit_warn() { printf 'Nyia Keeper: audit log: %s; this launch is not recorded.\n' "$(nyia_show_config_text "$1")" >&2; }

# nyia_audit_enabled - 0 unless audit_log=off in the GLOBAL Nyia config. A project file is never read (R5).
nyia_audit_enabled() {
    local v
    v="$(_nyia_pt_global_value NYIA_AUDIT_LOG 2>/dev/null)" || v=""
    [[ "$v" != off ]]
}

# nyia_audit_begin - once per launch, before anything else is reserved: the launch id, the collector, the probe.
# rc 0 = go on. rc 76 = --require-audit and the audit is not ready (the message is printed here).
nyia_audit_begin() {
    if [[ -n "$NYIA_AUDIT_STATE" ]]; then   # asked again (a second session of the same launch)
        [[ "$NYIA_AUDIT_STATE" == ready || -z "${NYIA_REQUIRE_AUDIT:-}" ]] || return "$NYIA_AUDIT_RC_REFUSED"
        return 0
    fi
    NYIA_AUDIT_LAUNCH="l$(date +%s)-$$-$RANDOM"   # defined here, on every record of this launch (R3)
    if ! nyia_audit_enabled; then
        NYIA_AUDIT_STATE=off; NYIA_AUDIT_WHY="audit_log is off in the global config"
    elif nyia_audit_ready; then
        NYIA_AUDIT_STATE=ready
        printf 'Nyia Keeper: audit log: launch id %s (nyia audit show --launch %s)\n' "$NYIA_AUDIT_LAUNCH" "$NYIA_AUDIT_LAUNCH" >&2
        return 0
    else
        NYIA_AUDIT_STATE=failed
    fi
    if [[ -n "${NYIA_REQUIRE_AUDIT:-}" ]]; then
        nyia_audit_require_refuse "$NYIA_AUDIT_WHY"; return $?
    fi
    [[ "$NYIA_AUDIT_STATE" == off ]] || _nyia_audit_warn "$NYIA_AUDIT_WHY"
    return 0
}

# nyia_audit_event <kind> [key=value ...] - record one event of this launch. Silent when the audit is off or
# failed; the first failed send is the one warning, and later events are skipped.
nyia_audit_event() {
    [[ "$NYIA_AUDIT_STATE" == ready ]] || return 0
    local rec
    rec="$(nyia_audit_record "$@")" || { _nyia_audit_warn "a record could not be built"; NYIA_AUDIT_STATE=failed; return 0; }
    if ! nyia_audit_send "$rec"; then
        _nyia_audit_warn "the collector did not confirm a record"; NYIA_AUDIT_STATE=failed
    fi
    return 0
}

# --- the session's facts (R3) ---

# _nyia_audit_mount_sources <docker args...> - the source of every -v/--volume/-v=/--volume= and bind --mount
# (also --mount=...), one per line. The comma list of --mount is split with read, never by glob expansion.
_nyia_audit_mount_sources() {
    local a prev="" v f
    local -a parts=()
    for a in "$@"; do
        v=""
        case "$prev" in -v|--volume) v="${a%%:*}" ;; esac
        case "$a" in -v=*|--volume=*) v="${a#*=}"; v="${v%%:*}" ;; esac
        if [[ "$prev" == --mount || "$a" == --mount=* ]]; then
            f="${a#--mount=}"; [[ "$prev" == --mount ]] && f="$a"
            IFS=, read -ra parts <<< "$f"
            for f in "${parts[@]}"; do [[ "$f" == source=* || "$f" == src=* ]] && v="${f#*=}"; done
        fi
        [[ -z "$v" ]] || printf '%s\n' "$v"
        prev="$a"
    done
}

# nyia_audit_exposed <docker args...> - rc 0 = exposed: a mount source is, contains or lies inside Docker's data root
# (resolved path, both directions), is an audit volume itself (data, or the socket of the
# outside writer: a session must never write that stream), or is / holds the Docker socket (through it a
# container can start its own audit run). rc 1 = not exposed. rc 2 = cannot tell: the data root could not be read.
nyia_audit_exposed() {
    local root="" src real sock unknown=0
    root="$(_nyia_audit_docker info --format '{{.DockerRootDir}}' 2>/dev/null)" || root=""
    if [[ "$root" == /* ]]; then root="$(realpath -m -- "$root" 2>/dev/null)" || unknown=1; else unknown=1; fi
    while IFS= read -r src; do
        [[ "$src" == "$NYIA_AUDIT_VOLUME" || "$src" == "$NYIA_AUDIT_AUTOMATE_VOLUME" ]] && return 0
        [[ "$src" == /* ]] || continue
        real="$(realpath -m -- "$src" 2>/dev/null)" || continue
        [[ "$real" == / ]] && return 0
        for sock in /run/docker.sock /var/run/docker.sock; do
            [[ "$real" == "$sock" || "$sock" == "$real"/* ]] && return 0
        done
        (( unknown )) && continue
        [[ "$real" == "$root" || "$real" == "$root"/* || "$root" == "$real"/* ]] && return 0
    done < <(_nyia_audit_mount_sources "$@")
    (( unknown )) && return 2
    return 1
}

# nyia_audit_session_start <assistant> <project> <image> <docker args...> - the exposure fact (R5-MF1) and the
# launch-start record. Returns 76 for --require-audit when a mount reaches the audit data, when that cannot be
# told, or when the launch-start record is not CONFIRMED by the collector (no session without its record).
nyia_audit_session_start() {
    local assistant="$1" project="$2" image="$3" img_id n sha ex=0; shift 3
    local -a _specs=()
    NYIA_AUDIT_STARTED="$(date +%s)"
    if [[ "$NYIA_AUDIT_STATE" != ready ]]; then   # the collector was lost since begin
        [[ -z "${NYIA_REQUIRE_AUDIT:-}" ]] || { nyia_audit_require_refuse "the audit is no longer ready"; return $?; }
        return 0
    fi
    nyia_audit_exposed "$@" || ex=$?
    if (( ex == 0 )); then
        printf 'Nyia Keeper: audit: this session can reach the audit data (a mount covers Docker'"'"'s storage or its socket).\n' >&2
        nyia_audit_event audit-exposed "assistant=$assistant"
        [[ -z "${NYIA_REQUIRE_AUDIT:-}" ]] || { nyia_audit_require_refuse "the audit data is reachable from this session"; return $?; }
    elif (( ex == 2 )); then
        printf 'Nyia Keeper: audit: the Docker data root could not be read, so it is unknown whether this session can reach the audit data.\n' >&2
        nyia_audit_event audit-exposed "assistant=$assistant" reason=state-unknown
        [[ -z "${NYIA_REQUIRE_AUDIT:-}" ]] || { nyia_audit_require_refuse "the Docker data root could not be read"; return $?; }
    fi
    img_id="$(_nyia_audit_docker image inspect -f '{{.Id}}' "$image" 2>/dev/null)"; img_id="${img_id#sha256:}"
    mapfile -t _specs < <(_nyia_audit_mount_sources "$@")
    n="${#_specs[@]}"; sha="$(printf '%s\n' "${_specs[@]}" | sha256sum | cut -d' ' -f1)"
    nyia_audit_event launch-start "assistant=$assistant" "image=$img_id" "network=${NYIA_AUDIT_NETWORK:-}" \
        "command_mode=${NYIA_AUDIT_COMMAND_MODE:-}" "reviewer=${NYIA_AUDIT_REVIEWER:-}" "screens=${NYIA_AUDIT_SCREENS:-}" \
        "mounts=$n" "mounts_sha=$sha" "project=$(printf '%s' "$project" | sha256sum | cut -d' ' -f1)"
    if [[ "$NYIA_AUDIT_STATE" == ready ]]; then NYIA_AUDIT_START_SENT=1; return 0; fi
    [[ -z "${NYIA_REQUIRE_AUDIT:-}" ]] || { nyia_audit_require_refuse "the launch-start record was not confirmed"; return $?; }
    return 0
}

# nyia_audit_session_end <exit code> - the launch-end record.
nyia_audit_session_end() {
    local rc="${1:-0}" t="${NYIA_AUDIT_STARTED:-}"
    [[ "$rc" =~ ^[0-9]{1,3}$ ]] || rc=1
    nyia_audit_event launch-end "exit=$rc" "duration=$(( t ? $(date +%s) - t : 0 ))"
}

# nyia_audit_refusal <reason> - a refusal the host decided, before or after the session container. Never fails.
nyia_audit_refusal() { NYIA_AUDIT_REFUSED=1; nyia_audit_event refusal "reason=$1"; }

# nyia_audit_exit_refusal <exit code> - the catch-all (decision am461). Run from the EXIT trap of a launch: when the
# launch ends before its launch-start record was sent and no refusal was recorded, one `refusal` record with a
# reason from a closed list (never free text) and the exit code. Never fails, never changes the exit code.
nyia_audit_exit_refusal() {
    local rc="${1:-1}" reason=pre-start
    [[ "$rc" != 0 ]] || return 0   # an exit 0 is not a refusal (a debug shell that ran and ended well)
    [[ "${NYIA_AUDIT_STATE:-}" == ready && -z "${NYIA_AUDIT_START_SENT:-}" && -z "${NYIA_AUDIT_REFUSED:-}" ]] || return 0
    [[ "$rc" =~ ^[0-9]{1,3}$ ]] || rc=1
    if (( rc == NYIA_AUDIT_RC_REFUSED )); then reason=require-audit
    elif (( rc > 128 )); then reason=interrupted; fi
    NYIA_AUDIT_REFUSED=1
    nyia_audit_event refusal "reason=$reason" "exit=$rc"
    return 0
}

# _nyia_audit_on_exit - the EXIT handler of a ready launch: the catch-all refusal, then the handler that was there
# before (the role-copy cleanup, for one) with the same status. The shell's exit status is unchanged.
_NYIA_AUDIT_EXIT_PREV=""
_nyia_audit_on_exit() {
    local _st=$?
    set +e
    nyia_audit_exit_refusal "$_st"
    if [[ -n "$_NYIA_AUDIT_EXIT_PREV" ]]; then
        (exit "$_st")
        eval "$_NYIA_AUDIT_EXIT_PREV"
    fi
    exit "$_st"
}

# nyia_audit_exit_trap_install - arm the catch-all on EXIT. The handler already there is kept and runs after it;
# a second call never chains the handler to itself.
nyia_audit_exit_trap_install() {
    local cur="" _cmd=""
    cur="$(trap -p EXIT)"
    if [[ -n "$cur" ]]; then
        local -a _w=(); eval "_w=($cur)"; _cmd="${_w[2]:-}"
        [[ "$_cmd" != "_nyia_audit_on_exit" ]] || _cmd="$_NYIA_AUDIT_EXIT_PREV"
    fi
    _NYIA_AUDIT_EXIT_PREV="$_cmd"
    trap _nyia_audit_on_exit EXIT
}
