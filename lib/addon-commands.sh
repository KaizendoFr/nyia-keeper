#!/usr/bin/env bash
# SPDX-License-Identifier: AGPL-3.0-or-later OR Proprietary
# Copyright (c) 2024 Nyia Keeper Contributors
#
# `nyia addon list|show|run|help` (Plan 458). Host scripts, never in a box. The logic is lib/addons.sh.
# Sourced by BOTH dispatchers (bin/nyia and the generated runtime nyia).

_NYIA_ADC_DIR="$(dirname "${BASH_SOURCE[0]}")"
declare -f nyia_addon_scan >/dev/null 2>&1 || {
    [[ -f "$_NYIA_ADC_DIR/addons.sh" ]] && source "$_NYIA_ADC_DIR/addons.sh"
}
# The command path needs the config resolver, the Plan 388 gate and the workspace trust (each only when absent).
for _na_lib in command-policy.sh:parse_config_file project-trust.sh:_nyia_pt_ask workspace.sh:nyia_workspace_trusted; do
    declare -f "${_na_lib#*:}" >/dev/null 2>&1 && continue
    [[ -f "$_NYIA_ADC_DIR/${_na_lib%%:*}" ]] && source "$_NYIA_ADC_DIR/${_na_lib%%:*}"
done
unset _na_lib
declare -gA _NYIA_PT_TEXT _NYIA_PT_STATE _NYIA_PT_AW _NYIA_PT_TAGSHA _NYIA_PT_NOTICED 2>/dev/null || true

addon_help() {
    cat <<'EOF'
Nyia Keeper add-ons (host scripts: they run on THIS machine, never in a session)

Usage:
  nyia addon list                 Name, version, source, state of every add-on (read-only)
  nyia addon show <name>          The manifest and doc of one add-on (read-only)
  nyia addon run <name> [args...] Run an add-on here, in the current directory
  nyia addon help                 This help

Add-ons are OFF by default. Turn them on with addons_enabled=true in your global
config (nyia config global addons_enabled=true), or for one project in its nyia.conf
(that project value needs your approval at a terminal).

Own add-ons: ~/.config/nyiakeeper/addons/<name>/   Team add-ons: <team dir>/addons/<name>/
Each folder holds ADDON.md (manifest) and an executable `run` (bash, sh or python3).
A new or changed add-on, yours or a teammate's, is shown to you and runs only after you
approve it at a terminal. See docs/ADDONS.md.
EOF
}

# _addon_project — the project for the switch: --path, else the nearest folder up with .nyiakeeper.
_addon_project() { _nyia_addon_project_root 2>/dev/null || true; }

_addon_enabled_now() { nyia_addons_enabled "$(_addon_project)"; }

# _addon_list — R4: read-only, never runs add-on code.
_addon_list() {
    local i enabled=0 state any=0 c
    local -a _reqs
    _addon_enabled_now && enabled=1
    nyia_addon_scan "$enabled" || return 1
    for (( i = 0; i < ${#_AD_NAME[@]}; i++ )); do
        any=1
        state="${_AD_STATE[i]}"
        if [[ "${_AD_OK[i]}" != 1 ]]; then
            printf '%s\t-\t%s\tskipped: %s\n' "$(_nyia_addon_esc "${_AD_NAME[i]}")" "${_AD_SRC[i]}" "$(_nyia_addon_esc "${_AD_REASON[i]}")"
            continue
        fi
        [[ -n "${_AD_SHADOW[i]}" ]] && state="$state (shadowed by an own add-on)"
        printf '%s\t%s\t%s\t%s\n' "$(_nyia_addon_esc "${_AD_NAME[i]}")" "$(_nyia_addon_esc "${_AD_VER[i]}")" "${_AD_SRC[i]}" "$state"
        read -ra _reqs <<< "${_AD_REQ[i]}"   # no glob expansion of a manifest value
        for c in ${_reqs[@]+"${_reqs[@]}"}; do
            command -v "$c" >/dev/null 2>&1 || printf '  warning: needs %s, which is not on this host\n' "$(_nyia_addon_esc "$c")"
        done
    done
    (( any )) || echo "No add-ons. Own add-ons go in ~/.config/nyiakeeper/addons/<name>/ (see: nyia addon help)."
    (( enabled )) || echo "Add-ons are disabled. Enable: nyia config global addons_enabled=true"
    return 0
}

_addon_show() {
    local i j line
    [[ -n "${1:-}" ]] || { echo "Usage: nyia addon show <name>" >&2; return 2; }
    nyia_addon_scan 0 || return 1
    nyia_addon_find "$1" || { echo "Nyia Keeper: no such add-on: $(_nyia_addon_esc "$1")" >&2; return 1; }
    i="$INDEX"
    if [[ "${_AD_OK[i]}" != 1 ]]; then
        echo "skipped: $(_nyia_addon_esc "${_AD_REASON[i]}")"; return 1
    fi
    _nyia_addon_manifest "${_AD_DIR[i]}" "${_AD_NAME[i]}" || return 1
    printf 'name: %s\nversion: %s\nsource: %s\ndescription: %s\n' "$(_nyia_addon_esc "$_NYIA_AM_NAME")" \
        "$(_nyia_addon_esc "$_NYIA_AM_VERSION")" "${_AD_SRC[i]}" "$(_nyia_addon_esc "$_NYIA_AM_DESC")"
    [[ -n "$_NYIA_AM_AUTHOR" ]] && printf 'author: %s\n' "$(_nyia_addon_esc "$_NYIA_AM_AUTHOR")"
    [[ -n "$_NYIA_AM_LICENSE" ]] && printf 'license: %s\n' "$(_nyia_addon_esc "$_NYIA_AM_LICENSE")"
    printf 'entry: %s\n' "$(_nyia_addon_esc "$_NYIA_AM_ENTRY")"
    [[ -n "$_NYIA_AM_REQUIRES" ]] && printf 'requires: %s\n' "$(_nyia_addon_esc "$_NYIA_AM_REQUIRES")"
    [[ "${_AD_SRC[i]}" == own ]] && for (( j = 0; j < ${#_AD_NAME[@]}; j++ )); do
        [[ "${_AD_SRC[j]}" == team && "${_AD_NAME[j]}" == "$1" ]] && echo "shadowed: the team add-on of the same name is not used"
    done
    echo
    while IFS= read -r line || [[ -n "$line" ]]; do printf '%s\n' "$(_nyia_addon_esc "$line")"; done <<< "$_NYIA_AM_DOC"
}

_addon_run() {
    local i name="${1:-}" proj rc
    [[ -n "$name" ]] || { echo "Usage: nyia addon run <name> [args...]" >&2; return 2; }
    shift
    proj="$(_addon_project)"
    # A project nyia.conf that turns add-ons on goes through the Plan 388 gate first (it may ask, at a
    # terminal). In THIS shell: the gate caches the verified bytes the resolver then reads.
    if [[ -n "$proj" && -f "$proj/.nyiakeeper/nyia.conf" ]] && declare -f _nyia_pt_gate_settings_file >/dev/null 2>&1; then
        _NYIA_PT_ASK=1 _nyia_pt_gate_settings_file "$proj" .nyiakeeper/nyia.conf || true
    fi
    if ! _addon_enabled_now; then
        echo "Nyia Keeper: add-ons are disabled. Enable them with addons_enabled=true in your global config (nyia config global addons_enabled=true), or in this project's nyia.conf (needs your approval)." >&2
        return 1
    fi
    nyia_addon_scan 1 1 || return 1
    nyia_addon_find "$name" || { echo "Nyia Keeper: no such add-on: $(_nyia_addon_esc "$name")" >&2; return 1; }
    i="$INDEX"
    [[ "${_AD_OK[i]}" == 1 ]] || { echo "Nyia Keeper: add-on $(_nyia_addon_esc "$name") is skipped: $(_nyia_addon_esc "${_AD_REASON[i]}")" >&2; return 1; }
    nyia_addon_gate "$i" || return 1
    nyia_addon_run_row "$i" "$@"
    rc=$?
    return "$rc"
}

handle_addon_command() {
    local sub="${1:-help}" rc=0
    [[ $# -gt 0 ]] && shift
    declare -f nyia_addon_scan >/dev/null 2>&1 || { echo "Error: the add-on library is not loaded" >&2; return 1; }
    trap 'nyia_addon_cleanup' EXIT
    case "$sub" in
        list) _addon_list || rc=$? ;;
        show) _addon_show "$@" || rc=$? ;;
        run)  _addon_run "$@" || rc=$? ;;
        help|--help|-h) addon_help ;;
        *) echo "Unknown add-on command: $(_nyia_addon_esc "$sub") (see nyia addon --help)" >&2; rc=2 ;;
    esac
    nyia_addon_cleanup
    return "$rc"
}
