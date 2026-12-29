#!/usr/bin/env bash
# SPDX-License-Identifier: AGPL-3.0-or-later OR Proprietary
# Copyright (c) 2024 Nyia Keeper Contributors
#
# Plan 461: the part of the audit log that other tools rely on (docs/AUTOMATE_CONTRACT.md, section 11):
#   --require-audit      the launch is refused (exit 76) when the audit is not ready, also when audit_log=off
#   nyia audit status --json   one JSON object; its keys and types are fixed (below)
# Host only; shipped as lib/contract-run.sh is. Plan 493: two streams, `keeper` (the host) and `automate` (outside).

declare -f nyia_audit_with_lock >/dev/null 2>&1 || source "$(dirname "${BASH_SOURCE[0]}")/audit-collector.sh"

NYIA_AUDIT_WARN_BYTES=$((1024 * 1024 * 1024))

# nyia_audit_require_refuse <why> - print the refusal of --require-audit; rc 76.
nyia_audit_require_refuse() {
    printf 'Nyia Keeper: refusing to launch (--require-audit): %s.\n' "$(nyia_show_config_text "$1")" >&2
    return 76
}

# _audit_status_counts [stream] - sets _AS_C_BYTES _AS_C_ENTRIES _AS_C_MALFORMED. Never holds the writer: the
# numbers of the moment are enough.
_audit_status_counts() {
    local stat nl=$'\n'
    _AS_C_BYTES=""; _AS_C_ENTRIES=""; _AS_C_MALFORMED=""
    # Plan 501: one value per line, and each line stands alone: a run that ends early keeps the size.
    stat="$(_nyia_audit_run_helper ro /usr/local/bin/audit-read.sh stat "$@")" || true
    stat="$nl$stat$nl"
    [[ "$stat" =~ "$nl"bytes=([0-9]+)"$nl" ]] && _AS_C_BYTES="${BASH_REMATCH[1]}"
    [[ "$stat" =~ "$nl"entries=([0-9]+)"$nl" ]] && _AS_C_ENTRIES="${BASH_REMATCH[1]}"
    [[ "$stat" =~ "$nl"malformed=([0-9]+)"$nl" ]] && _AS_C_MALFORMED="${BASH_REMATCH[1]}"
    return 0
}

_audit_status_last() {   # <file> - sets _AS_C_LAST _AS_C_AT
    _AS_C_LAST="never"; _AS_C_AT=""
    [[ -f "$1" && ! -L "$1" ]] && read -r _AS_C_LAST _AS_C_AT < "$1"
    [[ "$_AS_C_LAST" =~ ^(ok|failed)$ ]] || { _AS_C_LAST="never"; _AS_C_AT=""; }
}

_audit_status_facts() {   # sets _AS_* (keeper) and _AS_A_* (automate)
    local img
    _AS_RUNNING=false; _AS_IMAGE=""; _AS_ENTRIES=""; _AS_BYTES=""; _AS_MALFORMED=""
    _AS_A_ENTRIES=""; _AS_A_BYTES=""; _AS_A_MALFORMED=""
    [[ "$(_nyia_audit_docker inspect -f '{{.State.Running}}' "$NYIA_AUDIT_CONTAINER" 2>/dev/null)" == true ]] && _AS_RUNNING=true
    img="$(_nyia_audit_docker inspect -f '{{.Image}}' "$NYIA_AUDIT_CONTAINER" 2>/dev/null)" && _AS_IMAGE="${img#sha256:}"
    _AS_STATE="$(_nyia_audit_state)"
    _AS_A_STATE="$_AS_STATE"   # no volume of this host to look into: the same word for both
    case "$_AS_STATE" in ok|adopt)
        _audit_status_counts
        _AS_BYTES="$_AS_C_BYTES"; _AS_ENTRIES="$_AS_C_ENTRIES"; _AS_MALFORMED="$_AS_C_MALFORMED"
        _AS_A_STATE="$(_nyia_audit_auto_state)"
        case "$_AS_A_STATE" in ok|adopt)
            _audit_status_counts automate
            _AS_A_BYTES="$_AS_C_BYTES"; _AS_A_ENTRIES="$_AS_C_ENTRIES"; _AS_A_MALFORMED="$_AS_C_MALFORMED" ;;
        esac ;;
    esac
    local d; d="$(_nyia_audit_dir)"
    _audit_status_last "$d/last-verify"; _AS_LAST="$_AS_C_LAST"; _AS_LAST_AT="$_AS_C_AT"
    _audit_status_last "$d/last-verify-automate"; _AS_A_LAST="$_AS_C_LAST"; _AS_A_LAST_AT="$_AS_C_AT"
}

# nyia_audit_status [--json]. JSON keys: contract (number), running (bool), state (string: ok, new, adopt, lost, no-image, unread),
# image (string or null), log_bytes, entries, malformed (number or null), over_1gb (bool),
# last_verify (string: ok, failed, never), last_verify_at (string or null). These are those of `keeper`.
# automate (object, Plan 493): state, log_bytes, entries, malformed, last_verify, last_verify_at, the same types.
nyia_audit_status() {
    local json=false rc=0
    [[ "${1:-}" == --json ]] && { json=true; shift; }
    [[ $# -eq 0 ]] || { echo "nyia audit status: unexpected argument" >&2; return 2; }
    nyia_audit_with_lock _audit_status_facts || rc=$?
    (( rc == 0 )) || { echo "nyia audit status: the audit lock is busy; try again" >&2; return 2; }
    if [[ "$_AS_STATE" == refused ]]; then   # Plan 512: the image is not one this Nyia may read the log with
        printf 'nyia audit status: %s\n' "$(_nyia_audit_image_check "$(nyia_audit_image)")" >&2; return 1
    fi
    local over=false; (( ${_AS_BYTES:-0} + ${_AS_A_BYTES:-0} > NYIA_AUDIT_WARN_BYTES )) && over=true   # both together
    if [[ "$json" == true ]]; then
        jq -nc --argjson running "$_AS_RUNNING" --arg state "$_AS_STATE" --arg image "$_AS_IMAGE" --arg bytes "$_AS_BYTES" \
            --arg entries "$_AS_ENTRIES" --arg malformed "$_AS_MALFORMED" --argjson over "$over" --arg last "$_AS_LAST" --arg at "$_AS_LAST_AT" \
            --arg astate "$_AS_A_STATE" --arg abytes "$_AS_A_BYTES" --arg aentries "$_AS_A_ENTRIES" --arg amalformed "$_AS_A_MALFORMED" \
            --arg alast "$_AS_A_LAST" --arg aat "$_AS_A_LAST_AT" \
            'def num: if . == "" then null else tonumber end;
             {contract: 2, running: $running, state: $state, image: (if $image == "" then null else $image end),
              log_bytes: (if $bytes == "" then null else ($bytes | tonumber) end),
              entries: (if $entries == "" then null else ($entries | tonumber) end),
              malformed: (if $malformed == "" then null else ($malformed | tonumber) end),
              over_1gb: $over, last_verify: $last, last_verify_at: (if $at == "" then null else $at end),
              automate: {state: $astate, log_bytes: ($abytes | num), entries: ($aentries | num), malformed: ($amalformed | num),
                         last_verify: $alast, last_verify_at: (if $aat == "" then null else $aat end)}}'
        return 0
    fi
    echo "audit collector: $([[ "$_AS_RUNNING" == true ]] && echo running || echo "not running")${_AS_IMAGE:+ (image ${_AS_IMAGE:0:12})}"
    echo "audit state:     $_AS_STATE"
    echo "log:             ${_AS_BYTES:-unknown} bytes, ${_AS_ENTRIES:-unknown} entries, ${_AS_MALFORMED:-unknown} malformed"
    echo "last verify:     $_AS_LAST${_AS_LAST_AT:+ ($_AS_LAST_AT)}"
    echo "automate state:  $_AS_A_STATE"
    echo "automate log:    ${_AS_A_BYTES:-unknown} bytes, ${_AS_A_ENTRIES:-unknown} entries, ${_AS_A_MALFORMED:-unknown} malformed"
    echo "automate verify: $_AS_A_LAST${_AS_A_LAST_AT:+ ($_AS_A_LAST_AT)}"
    [[ "$over" == true ]] && echo "WARNING: the logs are over 1 GB together; nothing is deleted (docs/AUDIT_LOG.md)."
    return 0
}
