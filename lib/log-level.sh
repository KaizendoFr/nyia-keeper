#!/usr/bin/env bash
# SPDX-License-Identifier: AGPL-3.0-or-later OR Proprietary
# Copyright (c) 2024 Nyia Keeper Contributors
#
# Log levels for the HOST launcher output (Plan 453): critical (default) < warning < debug.
#
# CLASSIFICATION RULE: critical = the message stops a launch or a command, or it is a security notice
# (hidden or unreadable exclusions, trust notices, refusals, command_mode=full / egress warnings,
# credential visibility, the invalid log_level warning). A security notice or an error is NEVER filtered:
# it is printed through nyia_log_critical, which has no filter, or through print_error / print_warning /
# a raw `>&2` line (those keep printing at every level). Only a site that was DELIBERATELY moved to
# nyia_log_warning or nyia_log_debug is filtered. warning = deprecations, fallbacks, skipped optional
# features. debug = progress, diagnostics.
#
# The level only decides what is PRINTED, never what is decided (no `if [[ level ]]` around logic).
# The effective level lives in the UNEXPORTED shell variable NYIA_LOG_LEVEL_EFFECTIVE (set by the
# launcher's two-stage resolution; unset reads as critical). All output goes to stderr (stdout stays
# clean for machine use) with printf '%s' (no echo -e: messages can carry planted text).

# Guard against double-sourcing
if [[ -n "${_NYIA_LOG_LEVEL_LOADED:-}" ]]; then
    return 0 2>/dev/null || true
fi
_NYIA_LOG_LEVEL_LOADED=1

# validate_log_level <value> — 0 for exactly one of the three level names (case sensitive).
validate_log_level() {
    case "${1-}" in
        critical|warning|debug) return 0 ;;
    esac
    return 1
}

# _nyia_log_rank — print the current level as a number: critical 0, warning 1, debug 2.
# Unset, empty or any unknown value reads as critical.
_nyia_log_rank() {
    case "${NYIA_LOG_LEVEL_EFFECTIVE-}" in
        debug)   printf '%s' 2 ;;
        warning) printf '%s' 1 ;;
        *)       printf '%s' 0 ;;
    esac
}

# nyia_log_critical <message> — always printed. There is no filter here, by construction.
nyia_log_critical() {
    printf '%s\n' "${1-}" >&2
}

# nyia_log_warning <message> — printed at warning and debug.
nyia_log_warning() {
    local _rank
    _rank="$(_nyia_log_rank)"
    if [[ "$_rank" -ge 1 ]]; then
        printf '%s\n' "${1-}" >&2
    fi
    return 0
}

# nyia_log_debug <message> — printed at debug only.
nyia_log_debug() {
    local _rank
    _rank="$(_nyia_log_rank)"
    if [[ "$_rank" -ge 2 ]]; then
        printf '%s\n' "${1-}" >&2
    fi
    return 0
}

# The ONE warning for an invalid log_level value. Fixed text naming the key only, never the rejected
# value: it always prints, so an echoed typo could leak a secret (Plan 453 R18).
_NYIA_LOG_INVALID_TEXT="Warning: log_level is not critical, warning or debug; using critical"

# _nyia_log_env_level — print "level<TAB>source" for the environment tiers, or nothing when none applies:
# NYIA_DEBUG=true is debug (same rung as -v); else a non-empty NYIA_LOG_LEVEL. An empty NYIA_LOG_LEVEL is
# unset. An invalid value reads as critical with the source "env (invalid value)". Prints nothing else.
_nyia_log_env_level() {
    if [[ "${NYIA_DEBUG-}" == "true" ]]; then
        printf 'debug\tNYIA_DEBUG\n'
    elif [[ -n "${NYIA_LOG_LEVEL-}" ]]; then
        if validate_log_level "$NYIA_LOG_LEVEL"; then
            printf '%s\tenv\n' "$NYIA_LOG_LEVEL"
        else
            printf 'critical\tenv (invalid value)\n'
        fi
    fi
    return 0
}

# nyia_log_stage_a — stage A of the launcher's resolution (no file is read). Called ONCE, after the whole
# command line was parsed (so VERBOSE already knows a trailing -v). First clears any inherited
# NYIA_LOG_LEVEL_EFFECTIVE (R19). Then: -v or NYIA_DEBUG=true -> debug, final; else a set NYIA_LOG_LEVEL ->
# that level, final (an invalid one -> critical plus exactly one warning); else nothing is selected and
# stage B (after the project trust gate) fills the gap. The variable stays UNEXPORTED.
nyia_log_stage_a() {
    unset NYIA_LOG_LEVEL_EFFECTIVE
    local _r=""
    if [[ "${VERBOSE-}" == "true" ]]; then
        _r=$'debug\t-v'
    else
        _r="$(_nyia_log_env_level)"
    fi
    [[ -n "$_r" ]] || return 0
    NYIA_LOG_LEVEL_EFFECTIVE="${_r%%$'\t'*}"
    if [[ "$_r" == *"(invalid value)" ]]; then
        nyia_log_critical "$_NYIA_LOG_INVALID_TEXT"
    fi
    return 0
}
