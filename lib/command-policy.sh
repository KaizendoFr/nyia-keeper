#!/usr/bin/env bash
# SPDX-License-Identifier: AGPL-3.0-or-later OR Proprietary
# Copyright (c) 2024 Nyia Keeper Contributors
#
# Command Policy Module
# Resolves effective command mode (safe|full) across 6 precedence levels.
# Provides safe config parsing for project-level (untrusted) files.

# Guard against double-sourcing
if [[ -n "${_NYIA_COMMAND_POLICY_LOADED:-}" ]]; then
    return 0 2>/dev/null || true
fi
_NYIA_COMMAND_POLICY_LOADED=1
# Plan 376: project-side confs are read through the P1 wrapper.
declare -f nyia_safe_read_project_conf >/dev/null 2>&1 \
    || source "$(dirname "${BASH_SOURCE[0]}")/exclusions-cache-utils.sh" 2>/dev/null || true
# Plan 410: config keys/values reach the host terminal only through nyia_show_config_text. Lib missing ->
# fail closed to the fixed marker (never the raw text).
declare -f nyia_show_config_text >/dev/null 2>&1 \
    || nyia_show_config_text() { [[ -z "$1" ]] || printf '%s' '(unprintable value)'; }
# Plan 453: log levels (validate_log_level, nyia_log_critical, _nyia_log_env_level). Same directory in the
# checkout and in the installed layout. Missing -> the invalid-value warning still prints (raw stderr).
declare -f validate_log_level >/dev/null 2>&1 \
    || source "$(dirname "${BASH_SOURCE[0]}")/log-level.sh" 2>/dev/null || true
declare -f nyia_log_critical >/dev/null 2>&1 || nyia_log_critical() { printf '%s\n' "${1-}" >&2; }
# Plan 388: a widening value from a project file needs the host's approval (lib/project-trust.sh). The
# arrays are declared here too: parse_config_file indexes _NYIA_PT_TEXT by a path, which an undeclared
# (indexed) array would evaluate as arithmetic.
declare -gA _NYIA_PT_TEXT _NYIA_PT_STATE _NYIA_PT_AW _NYIA_PT_TAGSHA _NYIA_PT_NOTICED 2>/dev/null || true
declare -f _project_value_allowed >/dev/null 2>&1 \
    || source "$(dirname "${BASH_SOURCE[0]}")/project-trust.sh" 2>/dev/null || true
# No trust library = no widening value from a project file is honoured (fail closed).
declare -f _project_value_allowed >/dev/null 2>&1 || _project_value_allowed() {
    case "$1" in
        NYIA_COMMAND_MODE) [[ "$2" != full ]] ;;
        NYIA_NETWORK_EGRESS_POLICY) [[ "$2" == restrict-local ]] ;;
        NYIA_GIT_HISTORY_CUTOFF) return 1 ;;
        NYIA_ADDONS_ENABLED) [[ "$2" != true ]] ;;
        *) return 0 ;;
    esac
}

# _nyia_config_view_line <value> <source> — one `nyia config view` value, both parts escaped (Plan 410).
_nyia_config_view_line() {
    _NYIA_CFG_RAW_VALUE="$1"; _NYIA_CFG_RAW_SOURCE="$2"   # kept for `nyia config get`: one resolver, two outputs
    echo "$(nyia_show_config_text "$1") (source: $(nyia_show_config_text "$2"))"
}

# nyia_config_source_file <source label> [project path] — the file a source label of the resolvers
# stands for, or "-" when it is no file (default, env, command line, a derived value).
nyia_config_source_file() {
    _nyia_config_source_file_set "$@"
    echo "$_NYIA_CFG_FILE"
}

# Same, but sets _NYIA_CFG_FILE instead of printing (no subshell: `nyia config view` calls it per key).
_nyia_config_source_file_set() {
    local label="${1-}" project="${2:-}" config_home="${NYIA_CONFIG_HOME:-${HOME}/.config/nyiakeeper/config}"
    _NYIA_CFG_FILE="-"
    case "$label" in
        global) _NYIA_CFG_FILE="$config_home/nyia.conf" ;;
        global+[a-z]*) _NYIA_CFG_FILE="$config_home/${label#global+}.conf" ;;
        project-global|project) [[ -z "$project" ]] || _NYIA_CFG_FILE="$project/.nyiakeeper/nyia.conf" ;;
        project-private) [[ -z "$project" ]] || _NYIA_CFG_FILE="$project/.nyiakeeper/private/config/nyia.conf" ;;
        project-shared|"project shared config") [[ -z "$project" ]] || _NYIA_CFG_FILE="$project/.nyiakeeper/shared/config/nyia.conf" ;;
        project+[a-z]*) [[ -z "$project" ]] || _NYIA_CFG_FILE="$project/.nyiakeeper/${label#project+}.conf" ;;
    esac
}

# === USER-MANAGEABLE KEY ALLOWLIST ===
# Only these keys are exposed via `nyia config` and accepted by the safe parser.
# Internal keys (ASSISTANT_NAME, BASE_IMAGE_NAME, etc.) are NOT user-manageable.
readonly NYIA_USER_CONFIG_KEYS=(
    "NYIA_COMMAND_MODE"
    "NYIA_RAG_MODEL"
    "NYIA_TEAM_DIR"
    "NYIA_WORKSPACE_SYNC"
    "NYIA_WHATSUP_ENABLED"
    "NYIA_WHATSUP_AUTO_READ"
    "NYIA_AUTO_BRANCH"
    "NYIA_GIT_HISTORY_CUTOFF"
    "NYIA_NETWORK_EGRESS_POLICY"
    "NYIA_AUTH_PROFILE"
    "NYIA_HIDE_FOOTPRINT"
    "NYIA_OUTPUT_EMOJI"
    "NYIA_ADDONS_ENABLED"
    "NYIA_OPENCODE_DEFAULT_MODELS"
    "NYIA_LOG_LEVEL"
    "NYIA_LANGUAGE"
    "NYIA_DOCS_LANGUAGE"
    "NYIA_AUTOREVIEW_MAX_ROUNDS"
    "NYIA_AUTOREVIEW_SECOND_OPINION_AFTER"
    "NYIA_CODEX_SANDBOX"
    "NYIA_ROLE"
    "NYIA_FLAVOR"
    "NYIA_SCREEN_MODEL"
    "NYIA_AUDIT_LOG"
)

# === VALID VALUES ===
readonly NYIA_DEFAULT_COMMAND_MODE="safe"
readonly NYIA_DEFAULT_RAG_MODEL="nomic-embed-text"
readonly NYIA_DEFAULT_TEAM_DIR=""
readonly NYIA_DEFAULT_WORKSPACE_SYNC="false"
readonly NYIA_DEFAULT_WHATSUP_ENABLED="false"
readonly NYIA_DEFAULT_WHATSUP_AUTO_READ="never"
readonly NYIA_DEFAULT_AUTO_BRANCH="false"
readonly NYIA_DEFAULT_GIT_HISTORY_CUTOFF=""
readonly NYIA_DEFAULT_NETWORK_EGRESS_POLICY="off"
# Plan 356: keep Nyia's footprint out of the repository. An ENUM rather than a boolean because the rule
# SET differs per mode — `local` writes the repo's own .git/info/exclude, `global` writes the user's
# global excludes file (which also covers a fresh clone where Nyia never ran) — and because
# "hide_footprint=false" would read as a double negative.
# shellcheck disable=SC2034  # a test compares the help text with it
readonly NYIA_VALID_HIDE_FOOTPRINTS=("off" "local")   # "global" is not implemented: it is refused on write
readonly NYIA_DEFAULT_HIDE_FOOTPRINT="off"
readonly NYIA_DEFAULT_AUTH_PROFILE="default"
# Plan 394: Unicode emojis in chat replies. ASCII emoticons are always allowed.
readonly NYIA_DEFAULT_OUTPUT_EMOJI="off"
readonly NYIA_DEFAULT_OPENCODE_DEFAULT_MODELS="false"   # Plan 488: the hosted free models of opencode.ai stay off
readonly NYIA_DEFAULT_AUDIT_LOG="on"   # Plan 461: the audit log records host events unless switched off (global only)
readonly NYIA_DEFAULT_ADDONS_ENABLED="false"   # Plan 458 R15: add-ons are off until enabled
# Plan 453: how much the host launcher prints. critical < warning < debug, each includes the ones before it.
readonly NYIA_DEFAULT_LOG_LEVEL="critical"
# Plan 406: reply language and the language of Nyia's own project files. docs_language has no default:
# unset, it follows the effective language. The value only SELECTS a row of this closed table; the prompt
# gets the row's fixed English name, never the value (project config is untrusted, Plan 394 R6).
readonly NYIA_DEFAULT_LANGUAGE="en"
# Plan 398: autoreview's regular rounds (2..8) and the round after which a second opinion runs (0 = off, or
# 2..8; unset = the last regular round). A preference, not a security control: 8 is a sanity bound.
readonly NYIA_DEFAULT_AUTOREVIEW_MAX_ROUNDS="3"
# Plan 436: the role of a session (the one role slot of the composed prompt). The value only NAMES a role
# file; the launcher looks it up (project, global, built-in) and checks the file itself. NEUTRAL in the
# Plan 388 model: a project may set it with no record, because a project role FILE needs its own approval
# (lib/project-trust.sh nyia_pt_gate_role) and the built-in and global files are the host's.
readonly NYIA_DEFAULT_ROLE="dev"
readonly NYIA_LANGUAGE_TABLE=(
    "en|English" "fr|French" "de|German" "es|Spanish" "it|Italian" "pt|Portuguese"
    "pt-BR|Brazilian Portuguese" "nl|Dutch" "pl|Polish" "sv|Swedish" "da|Danish" "nb|Norwegian"
    "fi|Finnish" "cs|Czech" "sk|Slovak" "ro|Romanian" "hu|Hungarian" "el|Greek" "tr|Turkish"
    "ru|Russian" "uk|Ukrainian" "ar|Arabic" "he|Hebrew" "hi|Hindi" "ja|Japanese" "ko|Korean"
    "zh-Hans|Simplified Chinese" "zh-Hant|Traditional Chinese" "vi|Vietnamese" "id|Indonesian"
    "th|Thai" "ca|Catalan"
)

# nyia_language_canonical <value> — print the table's canonical code for VALUE, or fail (rc 1, no output).
# ASCII only, whatever the caller's locale: the character lists are spelled out (no ranges, which collate
# under UTF-8 locales) and LC_ALL=C is forced for the regex and the fold. Order (R4): shape check on the
# raw value, ASCII lower-casing, exact match against the lower-cased table codes, canonical spelling.
nyia_language_canonical() {
    local -x LC_ALL=C
    local raw="${1-}" low code row
    local letters='abcdefghijklmnopqrstuvwxyzABCDEFGHIJKLMNOPQRSTUVWXYZ' digits='0123456789'
    local shape="^[${letters}]{2,3}(-[${letters}${digits}]{2,8})?\$"
    (( ${#raw} <= 12 )) || return 1
    [[ "$raw" =~ $shape ]] || return 1
    low="$(printf '%s' "$raw" | LC_ALL=C tr 'ABCDEFGHIJKLMNOPQRSTUVWXYZ' 'abcdefghijklmnopqrstuvwxyz')"
    local -a codes=() lows=()
    for row in "${NYIA_LANGUAGE_TABLE[@]}"; do codes+=("${row%%|*}"); done
    mapfile -t lows < <(printf '%s\n' "${codes[@]}" | LC_ALL=C tr 'ABCDEFGHIJKLMNOPQRSTUVWXYZ' 'abcdefghijklmnopqrstuvwxyz')
    local i
    for i in "${!codes[@]}"; do
        if [[ "${lows[$i]}" == "$low" ]]; then
            printf '%s\n' "${codes[$i]}"
            return 0
        fi
    done
    return 1
}

# nyia_language_name <canonical code> — print the table's English name for an EXACT canonical code.
nyia_language_name() {
    local code="${1-}" row
    for row in "${NYIA_LANGUAGE_TABLE[@]}"; do
        if [[ "${row%%|*}" == "$code" ]]; then
            printf '%s\n' "${row#*|}"
            return 0
        fi
    done
    return 1
}

# === KEY NAME MAPPING ===
# Maps user-friendly short names to internal variable names
# Used by `nyia config` for user convenience
_map_config_key_name() {
    local key="$1"
    case "$key" in
        command_mode)  echo "NYIA_COMMAND_MODE" ;;
        rag_model)     echo "NYIA_RAG_MODEL" ;;
        team_dir)      echo "NYIA_TEAM_DIR" ;;
        workspace_sync) echo "NYIA_WORKSPACE_SYNC" ;;
        whatsup_enabled) echo "NYIA_WHATSUP_ENABLED" ;;
        whatsup_auto_read) echo "NYIA_WHATSUP_AUTO_READ" ;;
        auto_branch)       echo "NYIA_AUTO_BRANCH" ;;
        git_history_cutoff) echo "NYIA_GIT_HISTORY_CUTOFF" ;;
        network_egress_policy) echo "NYIA_NETWORK_EGRESS_POLICY" ;;
        auth_profile) echo "NYIA_AUTH_PROFILE" ;;
        hide_footprint) echo "NYIA_HIDE_FOOTPRINT" ;;
        output_emoji) echo "NYIA_OUTPUT_EMOJI" ;;
        addons_enabled) echo "NYIA_ADDONS_ENABLED" ;;
        opencode_default_models) echo "NYIA_OPENCODE_DEFAULT_MODELS" ;;
        log_level) echo "NYIA_LOG_LEVEL" ;;
        language) echo "NYIA_LANGUAGE" ;;
        docs_language) echo "NYIA_DOCS_LANGUAGE" ;;
        autoreview_max_rounds) echo "NYIA_AUTOREVIEW_MAX_ROUNDS" ;;
        autoreview_second_opinion_after) echo "NYIA_AUTOREVIEW_SECOND_OPINION_AFTER" ;;
        codex_sandbox) echo "NYIA_CODEX_SANDBOX" ;;
        role) echo "NYIA_ROLE" ;;
        flavor) echo "NYIA_FLAVOR" ;;
        screen_model) echo "NYIA_SCREEN_MODEL" ;;
        audit_log) echo "NYIA_AUDIT_LOG" ;;
        NYIA_COMMAND_MODE)  echo "NYIA_COMMAND_MODE" ;;
        NYIA_RAG_MODEL)     echo "NYIA_RAG_MODEL" ;;
        NYIA_TEAM_DIR)      echo "NYIA_TEAM_DIR" ;;
        NYIA_WORKSPACE_SYNC) echo "NYIA_WORKSPACE_SYNC" ;;
        NYIA_WHATSUP_ENABLED) echo "NYIA_WHATSUP_ENABLED" ;;
        NYIA_WHATSUP_AUTO_READ) echo "NYIA_WHATSUP_AUTO_READ" ;;
        NYIA_AUTO_BRANCH) echo "NYIA_AUTO_BRANCH" ;;
        NYIA_GIT_HISTORY_CUTOFF) echo "NYIA_GIT_HISTORY_CUTOFF" ;;
        NYIA_NETWORK_EGRESS_POLICY) echo "NYIA_NETWORK_EGRESS_POLICY" ;;
        NYIA_AUTH_PROFILE) echo "NYIA_AUTH_PROFILE" ;;
        NYIA_HIDE_FOOTPRINT) echo "NYIA_HIDE_FOOTPRINT" ;;
        NYIA_OUTPUT_EMOJI) echo "NYIA_OUTPUT_EMOJI" ;;
        NYIA_ADDONS_ENABLED) echo "NYIA_ADDONS_ENABLED" ;;
        NYIA_OPENCODE_DEFAULT_MODELS) echo "NYIA_OPENCODE_DEFAULT_MODELS" ;;
        NYIA_LOG_LEVEL) echo "NYIA_LOG_LEVEL" ;;
        NYIA_LANGUAGE) echo "NYIA_LANGUAGE" ;;
        NYIA_DOCS_LANGUAGE) echo "NYIA_DOCS_LANGUAGE" ;;
        NYIA_AUTOREVIEW_MAX_ROUNDS) echo "NYIA_AUTOREVIEW_MAX_ROUNDS" ;;
        NYIA_AUTOREVIEW_SECOND_OPINION_AFTER) echo "NYIA_AUTOREVIEW_SECOND_OPINION_AFTER" ;;
        NYIA_CODEX_SANDBOX) echo "NYIA_CODEX_SANDBOX" ;;
        NYIA_ROLE) echo "NYIA_ROLE" ;;
        NYIA_FLAVOR) echo "NYIA_FLAVOR" ;;
        NYIA_SCREEN_MODEL) echo "NYIA_SCREEN_MODEL" ;;
        NYIA_AUDIT_LOG) echo "NYIA_AUDIT_LOG" ;;
        *)             echo "" ;;
    esac
}

# === KEY VALIDATION ===

# Check if a key is in the user-manageable allowlist
# Returns 0 if valid, 1 if not
is_valid_config_key() {
    local key="$1"
    local mapped
    mapped=$(_map_config_key_name "$key")
    [[ -n "$mapped" ]]
}

# Validate a command mode value
# Returns 0 if valid, 1 if not
validate_command_mode() {
    local mode="$1"
    case "$mode" in
        safe|full) return 0 ;;
        *) return 1 ;;
    esac
}

# Validate a config value for a given key
# Returns 0 if valid, 1 if not. Writes error to stderr.
validate_config_value() {
    local key="$1"
    local value="$2"
    local mapped
    mapped=$(_map_config_key_name "$key")

    # Plan 282 (codex H3): config values are written as KEY="value" and later
    # sourced, so reject shell metacharacters that could inject shell or break
    # round-tripping. No registered key needs these characters.
    case "$value" in
        *'"'*|*'`'*|*'$'*|*'\'*)
            echo "Error: value for '$(nyia_show_config_text "$key")' contains unsupported characters (one of: \" \` \$ \\)." >&2
            return 1
            ;;
    esac
    if [[ "$value" == *$'\n'* ]]; then
        echo "Error: value for '$(nyia_show_config_text "$key")' must not contain newlines." >&2
        return 1
    fi

    case "$mapped" in
        NYIA_COMMAND_MODE)
            if ! validate_command_mode "$value"; then
                echo "Error: Invalid command mode '$(nyia_show_config_text "$value")'. Valid values: safe, full" >&2
                return 1
            fi
            ;;
        NYIA_RAG_MODEL)
            # Any non-empty string is valid for model name
            if [[ -z "$value" ]]; then
                echo "Error: rag_model cannot be empty" >&2
                return 1
            fi
            ;;
        NYIA_TEAM_DIR)
            # An absolute directory path (the directory may not exist yet)
            if [[ -z "$value" ]]; then
                echo "Error: team_dir cannot be empty. Use 'nyia config global team_dir=' to unset." >&2
                return 1
            fi
            # A relative path would name a folder of whatever project the launch is typed in.
            if [[ "$value" != /* ]]; then
                echo "Error: team_dir must be an absolute path (start it with /), got '$(nyia_show_config_text "$value")'." >&2
                return 1
            fi
            ;;
        NYIA_WORKSPACE_SYNC)
            case "$value" in
                true|false) ;;
                *)
                    echo "Error: Invalid workspace_sync value '$(nyia_show_config_text "$value")'. Valid values: true, false" >&2
                    return 1
                    ;;
            esac
            ;;
        NYIA_WHATSUP_ENABLED)
            case "$value" in
                true|false) ;;
                *)
                    echo "Error: Invalid whatsup_enabled value '$(nyia_show_config_text "$value")'. Valid values: true, false" >&2
                    return 1
                    ;;
            esac
            ;;
        NYIA_WHATSUP_AUTO_READ)
            case "$value" in
                kickoff|never) ;;
                *)
                    echo "Error: Invalid whatsup_auto_read value '$(nyia_show_config_text "$value")'. Valid values: kickoff, never" >&2
                    return 1
                    ;;
            esac
            ;;
        NYIA_AUTO_BRANCH)
            case "$value" in
                true|false) ;;
                *)
                    echo "Error: Invalid auto_branch value '$(nyia_show_config_text "$value")'. Valid values: true, false" >&2
                    return 1
                    ;;
            esac
            ;;
        NYIA_GIT_HISTORY_CUTOFF)
            # Plan 278 v1: a date (YYYY-MM-DD) or a tag/ref — NOT a bare commit SHA
            # (git --shallow-exclude rejects bare SHAs; see plan review M2). Empty = unset.
            if [[ -n "$value" && "$value" =~ ^[0-9a-fA-F]{7,40}$ ]]; then
                echo "Error: git_history_cutoff must be a date (YYYY-MM-DD) or a tag, not a commit SHA." >&2
                return 1
            fi
            ;;
        NYIA_HIDE_FOOTPRINT)
            case "$value" in
                off|local) ;;
                *)
                    echo "Error: Invalid hide_footprint value '$(nyia_show_config_text "$value")'. Valid values: off, local" >&2
                    return 1
                    ;;
            esac
            ;;
        NYIA_ADDONS_ENABLED)
            case "$value" in
                true|false) ;;
                *)
                    echo "Error: Invalid addons_enabled value '$(nyia_show_config_text "$value")'. Valid values: true, false" >&2
                    return 1
                    ;;
            esac
            ;;
        NYIA_OPENCODE_DEFAULT_MODELS)
            case "$value" in
                true|false) ;;
                *)
                    echo "Error: Invalid opencode_default_models value '$(nyia_show_config_text "$value")'. Valid values: true, false" >&2
                    return 1
                    ;;
            esac
            ;;
        NYIA_OUTPUT_EMOJI)
            case "$value" in
                off|on) ;;
                *)
                    echo "Error: Invalid output_emoji value '$(nyia_show_config_text "$value")'. Valid values: off, on" >&2
                    return 1
                    ;;
            esac
            ;;
        NYIA_LOG_LEVEL)
            # Plan 453 R5/R18: the writer REFUSES a bad value (a typo is caught at write time). Fixed text:
            # the rejected value is never echoed.
            if ! validate_log_level "$value"; then
                echo "Error: Invalid log_level value. Valid values: critical, warning, debug" >&2
                return 1
            fi
            ;;
        NYIA_LANGUAGE|NYIA_DOCS_LANGUAGE)
            # The write path stores the canonical spelling (nyia_language_canonical), not the input.
            if ! nyia_language_canonical "$value" >/dev/null; then
                echo "Error: Invalid $(nyia_show_config_text "$key") value. Use a language code such as en, fr, de, es, it, pt, pt-BR, nl, ja, zh-Hans." >&2
                echo "Run 'nyia config --help' for the list." >&2
                return 1
            fi
            ;;
        NYIA_AUTOREVIEW_MAX_ROUNDS)
            # Empty = unset (back to the default).
            if [[ -n "$value" ]] && ! nyia_autoreview_value_ok rounds "$value"; then
                echo "Error: Invalid autoreview_max_rounds value '$(nyia_show_config_text "$value")'. Valid values: 2 to 8" >&2
                return 1
            fi
            ;;
        NYIA_AUTOREVIEW_SECOND_OPINION_AFTER)
            if [[ -n "$value" ]] && ! nyia_autoreview_value_ok after "$value"; then
                echo "Error: Invalid autoreview_second_opinion_after value '$(nyia_show_config_text "$value")'. Valid values: 0 (off) or 2 to 8" >&2
                return 1
            fi
            ;;
        NYIA_CODEX_SANDBOX)
            # Plan 432. Global scope only (the write path refuses a project scope).
            if ! nyia_codex_sandbox_value_ok "$value"; then
                echo "Error: Invalid codex_sandbox value '$(nyia_show_config_text "$value")'. Valid values: auto, bwrap, apparmor" >&2
                return 1
            fi
            ;;
        NYIA_AUDIT_LOG)
            # Plan 461. Global scope only (the write path refuses a project scope).
            if [[ "$value" != on && "$value" != off ]]; then
                echo "Error: Invalid audit_log value '$(nyia_show_config_text "$value")'. Valid values: on, off" >&2
                return 1
            fi
            ;;
        NYIA_SCREEN_MODEL)
            # Plan 444 R4. Global scope only, per assistant (the write path refuses the rest). Empty = unset.
            if [[ -n "$value" ]] && ! nyia_screen_model_value_ok "$value"; then
                echo "Error: Invalid screen_model value. Use a model id or alias (letters, digits, . _ : -, a letter or digit first, 64 characters at most), or default (no model argument). An empty value removes the setting." >&2
                return 1
            fi
            ;;
        NYIA_ROLE)
            # Plan 436 R8, R15. Empty = unset (the next tier, then dev). Only the name's shape is checked
            # here: the role file is looked up and checked at launch.
            if [[ -n "$value" ]] && ! nyia_role_value_ok "$value"; then
                echo "Error: Invalid role name. Use lower-case letters, digits and '-' (a letter first, 32 characters at most), such as dev, devops, sysadmin, dba, general, chief-of-staff." >&2
                return 1
            fi
            ;;
        NYIA_FLAVOR)
            # Plan 437 R4. Empty = unset. The write path accepts what --flavor accepts; a refused value
            # names the flavors that exist.
            if [[ -n "$value" ]] && ! nyia_flavor_value_ok "$value"; then
                echo "Error: Invalid flavor. Use a flavor of lib/flavors.list ($(nyia_flavor_names)), custom, or <flavor>-custom. An empty value removes the setting." >&2
                return 1
            fi
            ;;
        NYIA_NETWORK_EGRESS_POLICY)
            case "$value" in
                off|restrict-local) ;;
                *)
                    echo "Error: Invalid network_egress_policy value '$(nyia_show_config_text "$value")'. Valid values: off, restrict-local" >&2
                    return 1
                    ;;
            esac
            ;;
        NYIA_AUTH_PROFILE)
            # Profile name becomes a filesystem path + docker -v arg; strict slug only,
            # no traversal. (Plan 286) 'default' = the legacy/global creds.
            if [[ "$value" == "default" ]]; then :
            elif [[ "$value" == *".."* ]] || [[ ! "$value" =~ ^[A-Za-z0-9]([A-Za-z0-9._-]{0,62}[A-Za-z0-9])?$ ]]; then
                echo "Error: Invalid auth_profile '$(nyia_show_config_text "$value")'. Use letters, digits, . _ - (no '..', '/', ':' or spaces)." >&2
                return 1
            fi
            ;;
        *)
            echo "Error: Unknown config key '$(nyia_show_config_text "$key")'" >&2
            return 1
            ;;
    esac
    return 0
}

# === SAFE CONFIG PARSER ===
# Parses config files line-by-line for project-level (untrusted) files.
# NEVER uses source/eval. Rejects command substitution and invalid characters.
#
# Usage: parse_config_file <file_path> [key_filter]
# Sets variables in the caller's scope via nameref or prints KEY=VALUE lines.
# If key_filter is provided, only returns value for that specific key.
#
# Returns 0 on success, 1 on file not found/error.

parse_config_file() {
    local file_path="$1"
    local key_filter="${2:-}"

    # Plan 388 R5b: when the launch gate read this file, parse THOSE bytes (the ones it verified), never a
    # second read that a container could have changed in between.
    local _pcf_text
    if [[ -n "${_NYIA_PT_TEXT[$file_path]+x}" ]]; then
        _pcf_text="${_NYIA_PT_TEXT[$file_path]}"
    else
        if [[ ! -f "$file_path" ]]; then
            return 1
        fi

        if [[ ! -r "$file_path" ]]; then
            echo "Warning: Cannot read config file: $(nyia_show_config_text "$file_path")" >&2
            return 1
        fi

        # Plan 376 R2: every caller of this parser reads a project-side file; never through a planted link.
        _pcf_text="$(nyia_safe_read_project_conf "$file_path")" || return 1
    fi

    local line_num=0
    while IFS= read -r line || [[ -n "$line" ]]; do
        line_num=$((line_num + 1))

        # Skip empty lines and comments
        [[ -z "$line" ]] && continue
        [[ "$line" =~ ^[[:space:]]*# ]] && continue
        [[ "$line" =~ ^[[:space:]]*$ ]] && continue

        # Strip leading/trailing whitespace
        line="${line#"${line%%[![:space:]]*}"}"
        line="${line%"${line##*[![:space:]]}"}"

        # Must match KEY=VALUE or KEY="VALUE" pattern
        if [[ ! "$line" =~ ^[A-Z_][A-Z0-9_]*= ]]; then
            echo "Warning: Skipping malformed line $line_num in $(nyia_show_config_text "$file_path")" >&2
            continue
        fi

        local key="${line%%=*}"
        local value="${line#*=}"

        # Reject if key contains invalid characters
        if [[ ! "$key" =~ ^[A-Z_][A-Z0-9_]*$ ]]; then
            echo "Warning: Invalid key name '$(nyia_show_config_text "$key")' at line $line_num in $(nyia_show_config_text "$file_path")" >&2
            continue
        fi

        # SECURITY: Reject command substitution and backticks in values
        if [[ "$value" =~ \$\( || "$value" =~ \` || "$value" =~ \$\{ ]]; then
            echo "Warning: Rejected unsafe value for '$(nyia_show_config_text "$key")' at line $line_num in $(nyia_show_config_text "$file_path") (command substitution not allowed)" >&2
            continue
        fi

        # Strip surrounding quotes from value
        if [[ "$value" =~ ^\"(.*)\"$ ]]; then
            value="${BASH_REMATCH[1]}"
        elif [[ "$value" =~ ^\'(.*)\'$ ]]; then
            value="${BASH_REMATCH[1]}"
        fi

        # Check if key is in the user-manageable allowlist
        local is_allowed=false
        local k
        for k in "${NYIA_USER_CONFIG_KEYS[@]}"; do
            if [[ "$k" == "$key" ]]; then
                is_allowed=true
                break
            fi
        done

        if [[ "$is_allowed" != "true" ]]; then
            # Skip non-user-manageable keys silently (they may be internal keys)
            continue
        fi

        # If filtering for a specific key, check match
        if [[ -n "$key_filter" ]]; then
            if [[ "$key" == "$key_filter" ]]; then
                echo "$value"
                return 0
            fi
        else
            echo "${key}=${value}"
        fi
    done <<<"$_pcf_text"

    # If filtering and we got here, key was not found
    if [[ -n "$key_filter" ]]; then
        return 1
    fi

    return 0
}

# === 9-LEVEL RESOLVER ===
# Walks precedence levels 1-9 and returns the first defined NYIA_COMMAND_MODE.
# "Closest to code wins" — higher levels override lower ones.
#
# Levels (highest priority first):
#   1. CLI override (NYIA_COMMAND_MODE_CLI env var, set by cli-parser.sh)
#   2. Project + assistant (.nyiakeeper/{assistant}.conf) — safe parsed
#   3. Project private (.nyiakeeper/private/config/nyia.conf) — safe parsed
#   4. Project global (.nyiakeeper/nyia.conf) — safe parsed (write target for `nyia config project`)
#   5. Project shared (.nyiakeeper/shared/config/nyia.conf) — safe parsed
#   6. Global + assistant (~/.config/nyiakeeper/config/{assistant}.conf) — source OK
#   7. Global (~/.config/nyiakeeper/config/nyia.conf) — source OK
#   8. (Team config tier removed — Plan 328a: team_dir carries skills/agents/prompts only)
#   9. Default (safe)
#
# Arguments:
#   $1 - assistant name (e.g., "claude", "codex")
#   $2 - project path (optional, for levels 2-5)
#
# Outputs:
#   Prints the effective command mode to stdout.
#   Sets NYIA_COMMAND_MODE_SOURCE in the caller's environment.

resolve_command_mode() {
    local assistant_name="${1:-}"
    local project_path="${2:-}"
    local mode=""
    local source_label=""
    local config_home="${NYIA_CONFIG_HOME:-${HOME}/.config/nyiakeeper/config}"

    # Level 1: CLI override
    if [[ -n "${NYIA_COMMAND_MODE_CLI:-}" ]]; then
        mode="$NYIA_COMMAND_MODE_CLI"
        source_label="cli-override"
    fi

    # Levels 2-5: the project tiers, highest first. Plan 388 (R2a): only the tier the resolver CONSUMES is
    # compared with the baseline; a widening value without the host's approval is refused and the BASELINE
    # applies (levels 6-9), never a lower project tier, which could itself be planted.
    local _cm_refused=false
    if [[ -z "$mode" && -n "$project_path" ]]; then
        local _cm_f _cm_label _cm_val
        for _cm_label in "project+${assistant_name}" project-private project-global project-shared; do
            case "$_cm_label" in
                project+*)       [[ -n "$assistant_name" ]] || continue
                                 _cm_f="$project_path/.nyiakeeper/${assistant_name}.conf" ;;
                project-private) _cm_f="$project_path/.nyiakeeper/private/config/nyia.conf" ;;
                project-global)  _cm_f="$project_path/.nyiakeeper/nyia.conf" ;;
                project-shared)  _cm_f="$project_path/.nyiakeeper/shared/config/nyia.conf" ;;
            esac
            [[ -n "${_NYIA_PT_TEXT[$_cm_f]+x}" || -f "$_cm_f" ]] || continue
            _cm_val=$(parse_config_file "$_cm_f" "NYIA_COMMAND_MODE") && [[ -n "$_cm_val" ]] || continue
            if _project_value_allowed NYIA_COMMAND_MODE "$_cm_val" "$_cm_f" "$project_path" "$assistant_name"; then
                mode="$_cm_val"; source_label="$_cm_label"
            else
                _cm_refused=true
            fi
            break
        done
    fi

    # Level 6: Global + assistant (existing per-assistant .conf files — source OK)
    if [[ -z "$mode" && -n "$assistant_name" ]]; then
        local global_assistant_conf="$config_home/${assistant_name}.conf"
        if [[ -f "$global_assistant_conf" ]]; then
            # Global files are user-controlled; safe to source for the key we need
            local val
            val=$(_source_config_key "$global_assistant_conf" "NYIA_COMMAND_MODE") && {
                if [[ -n "$val" ]]; then
                    mode="$val"
                    source_label="global+${assistant_name}"
                fi
            }
        fi
    fi

    # Level 7: Global cross-assistant
    if [[ -z "$mode" ]]; then
        local global_conf="$config_home/nyia.conf"
        if [[ -f "$global_conf" ]]; then
            local val
            val=$(_source_config_key "$global_conf" "NYIA_COMMAND_MODE") && {
                if [[ -n "$val" ]]; then
                    mode="$val"
                    source_label="global"
                fi
            }
        fi
    fi

    # (Team config tier removed — Plan 328a: a shared team source must never
    # silently set command-mode. team_dir carries skills/agents/prompts only.)

    # Level 9: Default
    if [[ -z "$mode" ]]; then
        mode="$NYIA_DEFAULT_COMMAND_MODE"
        source_label="default"
    fi
    [[ "$_cm_refused" == true ]] && source_label="$source_label (project value not approved)"

    # Validate the resolved mode
    if ! validate_command_mode "$mode"; then
        echo "Warning: Invalid command mode '$(nyia_show_config_text "$mode")' from $(nyia_show_config_text "$source_label"), falling back to safe" >&2
        mode="safe"
        source_label="default(fallback)"
    fi

    # Output format: "mode<TAB>source" for subshell-safe parsing
    printf '%s\t%s\n' "$mode" "$source_label"
}

# Convenience: resolve and split into NYIA_COMMAND_MODE + NYIA_COMMAND_MODE_SOURCE globals.
# Must be called directly (not in a subshell) for the exports to persist.
resolve_and_export_command_mode() {
    local assistant_name="${1:-}"
    local project_path="${2:-}"
    local result
    result=$(resolve_command_mode "$assistant_name" "$project_path")
    export NYIA_COMMAND_MODE="${result%%	*}"
    export NYIA_COMMAND_MODE_SOURCE="${result#*	}"
}

# _nyia_egress_lines_ok <text> <regex prefix allowed before the key> — 0 when at most one line names the
# egress key, and it is exactly KEY=off|restrict-local (quoted or not) or empty. WHY one: of two lines the
# project reader takes the first and the global one the last.
_nyia_egress_lines_ok() {
    local line n=0 key=NYIA_NETWORK_EGRESS_POLICY v="(off|restrict-local)"
    local sets="^[[:space:]]*(export[[:space:]]+)?${key}([^A-Za-z0-9_]|$)"      # also KEY: x and KEY x, with no =
    local good="^[[:space:]]*${2}${key}=(\"${v}?\"|'${v}?'|${v})?[[:space:]]*$"
    while IFS= read -r line || [[ -n "$line" ]]; do
        [[ "$line" =~ $sets ]] || continue
        [[ "$line" =~ $good ]] && (( ++n == 1 )) || return 1
    done <<<"$1"
}

# nyia_egress_config_ok [project_path] — Plan 502 R2: 1 = do not launch. A mistyped policy (restrict_local,
# on, a comment the safe parser keeps as part of the value, `export` or blanks it skips) used to leave the
# network open with no word. The LINES are checked, so a value a reader drops is seen too; the global file is
# sourced by bash, so its effective value is checked as well. The value is never printed.
nyia_egress_config_ok() {
    local project="${1:-}" config_home="${NYIA_CONFIG_HOME:-${HOME}/.config/nyiakeeper/config}" f text v bad=""
    f="$config_home/nyia.conf"
    if [[ -f "$f" && -r "$f" ]]; then
        v="$(_source_config_key "$f" NYIA_NETWORK_EGRESS_POLICY)" || v=""
        if ! _nyia_egress_lines_ok "$(<"$f")" '(export[[:space:]]+)?' || [[ ! "$v" =~ ^(|off|restrict-local)$ ]]; then
            bad="$f"
        fi
    fi
    f="$project/.nyiakeeper/nyia.conf"
    if [[ -z "$bad" && -n "$project" ]] && [[ -n "${_NYIA_PT_TEXT[$f]+x}" || -f "$f" ]]; then
        # The same bytes the value is read from: the trust gate's, else the no-follow reader.
        if [[ -n "${_NYIA_PT_TEXT[$f]+x}" ]]; then text="${_NYIA_PT_TEXT[$f]}"
        else text="$(nyia_safe_read_project_conf "$f" 2>/dev/null)" || text=""; fi
        _nyia_egress_lines_ok "$text" "" || bad="$f"
    fi
    [[ -n "$bad" ]] || return 0
    echo "Error: NYIA_NETWORK_EGRESS_POLICY (network_egress_policy) in $(nyia_show_config_text "$bad") is not a valid value: not launching." >&2
    echo "  Write it once: off or restrict-local, alone on its line, with = and no comment after it." >&2
    return 1
}

# _resolve_project_egress_value <project> — the value in the project's own nyia.conf, "" when it sets none.
_resolve_project_egress_value() {
    local text line
    text="$(nyia_safe_read_project_conf "$1/.nyiakeeper/nyia.conf" 2>/dev/null)" || return 0
    while IFS= read -r line; do
        [[ "$line" =~ ^[[:space:]]*NYIA_NETWORK_EGRESS_POLICY=[\"\']?([a-z-]+) ]] && { printf '%s' "${BASH_REMATCH[1]}"; return 0; }
    done <<<"$text"
}

# _nyia_egress_no_lost_policy <assistant> <project> — 1 when a file that no launch reads for this key asks for restrict-local:
# an ASSISTANT file (`nyia config <scope> <assistant> network_egress_policy=restrict-local` wrote it and said "Set" until
# Plan 502), or the project's private or shared nyia.conf (other keys are read there). That user believes the network is
# restricted. Called only when the policy that counts is not restrict-local. The shared file is the team's: it does not
# stop a project whose own nyia.conf gives a value.
_nyia_egress_no_lost_policy() {
    local f text scope at
    for at in global project private shared; do
        scope=project; [[ "$at" != global ]] || scope=global
        [[ "$scope" == global || -n "$2" ]] || continue
        case "$at" in
            private|shared) f="$2/.nyiakeeper/$at/config/nyia.conf" ;;
            *) [[ -n "$1" ]] && f="$(get_config_target_file "$scope" "$1" "$2")" || continue ;;
        esac
        [[ -f "$f" ]] || continue
        [[ "$at" != shared || -z "$(_resolve_project_egress_value "$2")" ]] || continue
        if [[ "$scope" == global ]]; then text="$(cat -- "$f" 2>/dev/null)" || text=""
        else text="$(nyia_safe_read_project_conf "$f" 2>/dev/null)" || text=""; fi
        [[ $'\n'"$text" =~ $'\n'[[:space:]]*(export[[:space:]]+)?NYIA_NETWORK_EGRESS_POLICY[[:space:]]*=[[:space:]]*[\"\']?restrict-local ]] || continue
        echo "Error: $(nyia_show_config_text "$f") asks for network_egress_policy=restrict-local, but the policy is not read from that file: not launching with an open network." >&2
        echo "  Set it where it is read: nyia config $scope network_egress_policy=restrict-local. Then remove the line from that file." >&2   # 410-safe: scope is project|global
        return 1
    done
    return 0
}

# Convenience: resolve and export the effective network egress policy (Plan 280a).
# Sets NYIA_EFFECTIVE_EGRESS_POLICY (off|restrict-local) for the launch path to read.
# Must be called directly (not in a subshell) for the export to persist.
resolve_and_export_egress_policy() {
    local assistant_name="${1:-}"
    local project_path="${2:-}"
    local policy
    nyia_egress_config_ok "$project_path" || return 1   # Plan 502 R2: every caller refuses
    policy=$(resolve_config_value_raw "NYIA_NETWORK_EGRESS_POLICY" "$assistant_name" "$project_path")
    [[ "$policy" == restrict-local ]] || _nyia_egress_no_lost_policy "$assistant_name" "$project_path" || return 1
    export NYIA_EFFECTIVE_EGRESS_POLICY="${policy:-off}"
}

# Convenience: resolve and export NYIA_RAG_MODEL from config precedence.
# Must be called directly (not in a subshell) for the exports to persist.
resolve_and_export_rag_model() {
    local assistant_name="${1:-}"
    local project_path="${2:-}"
    local result
    result=$(_resolve_rag_model "$assistant_name" "$project_path")
    local model="${result%%	*}"
    if [[ -n "$model" ]]; then
        export NYIA_RAG_MODEL="$model"
        export NYIA_RAG_MODEL_SOURCE="${result#*	}"
    fi
}

# Get just the effective mode (for use in subshells / $())
get_effective_command_mode() {
    local result
    result=$(resolve_command_mode "$@")
    echo "${result%%	*}"
}

# Get just the source label (for use in subshells / $())
get_effective_command_mode_source() {
    local result
    result=$(resolve_command_mode "$@")
    echo "${result#*	}"
}

# === INTERNAL HELPERS ===

# nyia_check_global_config <assistant> — 1 = do not launch: a global config file exists and cannot be read
# as a whole. WHY: _source_config_key hides bash's error, so one missing quote dropped every setting below
# it, a host-wide restrict-local included, and the launch went on without a word.
nyia_check_global_config() {
    local config_home="${NYIA_CONFIG_HOME:-${HOME}/.config/nyiakeeper/config}" f err team
    for f in "$config_home/nyia.conf" "$config_home/${1:-nyia}.conf"; do
        [[ -e "$f" ]] || continue
        if [[ ! -f "$f" || ! -r "$f" ]]; then
            echo "Error: cannot read your global config file $f. Its settings (network, command mode, ...) would be ignored: not launching." >&2
            return 1
        fi
        if ! err="$("$BASH" -n -- "$f" 2>&1)"; then
            echo "Error: your global config file $f has a syntax error. Settings in it would be ignored: not launching." >&2
            echo "  $(nyia_show_config_text "${err%%$'\n'*}")" >&2
            echo "  Often a missing closing quote. Correct the file and launch again." >&2
            return 1
        fi
    done
    team="$(_source_config_key "$config_home/nyia.conf" NYIA_TEAM_DIR)" || team=""
    if [[ -n "$team" && "$team" != /* ]]; then
        echo "Warning: team_dir '$(nyia_show_config_text "$team")' is ignored: it must be an absolute path. Set it with: nyia config global team_dir=/path/to/team" >&2
    fi
    return 0
}

# Source a global config file and extract a specific key value.
# Used for levels 4-5 (user-controlled global files where source is safe).
_source_config_key() {
    local file_path="$1"
    local key_name="$2"

    if [[ ! -f "$file_path" || ! -r "$file_path" ]]; then
        return 1
    fi

    # Source in a subshell to avoid polluting the caller's environment
    (
        # Unset the target key first to detect if it gets set
        unset "$key_name"
        # shellcheck disable=SC1090
        source "$file_path" 2>/dev/null
        local val="${!key_name:-}"
        if [[ -n "$val" ]]; then
            echo "$val"
        else
            exit 1
        fi
    )
}

# === ASSISTANT MODE MAPPING ===
# Returns CLI flags for a given assistant and mode.
#
# Arguments:
#   $1 - assistant name (claude, codex, opencode, vibe)
#   $2 - effective mode (safe|full)
#
# Outputs:
#   Prints space-separated flags to stdout.
#   For assistants without a permissive flag, prints nothing and logs info to stderr.

build_assistant_mode_args() {
    local assistant="$1"
    local mode="$2"

    if [[ "$mode" == "safe" ]]; then
        # safe = no bypass flags, defer to assistant defaults
        return 0
    fi

    # full mode: per-assistant native flag mapping
    case "$assistant" in
        claude)
            echo "--dangerously-skip-permissions"
            ;;
        codex)
            echo "--yolo"
            ;;
        opencode)
            echo "Info: full mode requested but OpenCode has no permissive override flag; using assistant defaults" >&2
            ;;
        opencodev2)   # Plan 448 R7: approve what is not explicitly denied (mirrors base-entrypoint.sh)
            echo "--auto"
            ;;
        vibe)
            echo "Info: full mode requested but Vibe auto-approve profile not available; using assistant defaults" >&2
            ;;
        *)
            echo "Warning: Unknown assistant '$(nyia_show_config_text "$assistant")' for mode mapping" >&2
            ;;
    esac
}

# === CODEX SANDBOX STRATEGY (Plan 432) ===
# On hosts with kernel.apparmor_restrict_unprivileged_userns=1 (Ubuntu 24.04 and later) Codex's own
# sandbox (bubblewrap) cannot start inside Docker, so in safe mode Codex runs NO command. Two strategies:
#   bwrap    = Nyia's narrow seccomp filter (Plan 518) and Docker's default AppArmor profile (works on open hosts only);
#   apparmor = also --security-opt apparmor=nyia-codex-userns, a root-loaded profile (docker-default plus
#              userns and mounts in the sandbox's own namespace): Codex's sandbox works again.
#   auto     = apparmor when the profile is loaded (loading it = the user's opt-in with sudo), else bwrap.
#              Until 2026-12-17 auto also asked for the sysctl to be 1. Wrong: on any host where Docker uses
#              AppArmor, docker-default's "deny mount" alone stops bubblewrap ("Failed to make / slave"), with
#              the sysctl at 0 too (measured, Ubuntu 26.04, codex 0.166.0 and 0.177.4; found on the owner's host).
# The host decides, Docker applies: only `docker run` arguments change. Full mode is untouched (R4).
# Tiers (D-432 env precedence): --codex-sandbox > NYIA_CODEX_SANDBOX in the launch environment >
# global codex.conf > global nyia.conf > auto. A PROJECT file value is ignored with one notice: a
# repository must not loosen Codex's inner layer (R3).
readonly NYIA_CODEX_APPARMOR_PROFILE="nyia-codex-userns"
readonly NYIA_DEFAULT_CODEX_SANDBOX="auto"
readonly NYIA_USERNS_SYSCTL_NAME="kernel.apparmor_restrict_unprivileged_userns"

nyia_codex_sandbox_value_ok() { case "${1-}" in auto|bwrap|apparmor) return 0 ;; esac; return 1; }

# === OpenCode V2: hosted free models (Plan 488) ===
# ONE rule, on the host, from trusted sources only. It decides a single thing: does Nyia ADD its own denial
# of the hosted provider "opencode" for this launch? It never says the provider is available: the user's
# own global disabled_providers entries are always carried to the container, whatever any flag or key says.

# nyia_opencodev2_add_denial <flag 0|1> <project false|true|none> <user true|false> <optin 0|1> -> add | skip
# <project> is the project's own value (a project can set it like any project setting, no approval). <optin> is 1 when the
# user's global opencode.json has a disabled_providers list without "opencode".
nyia_opencodev2_add_denial() {
    if [[ "${1:-}" == 1 ]]; then echo skip; return 0; fi
    if [[ "${2:-}" == false ]]; then echo add; return 0; fi
    if [[ "${3:-}" == true || "${2:-}" == true || "${4:-}" == 1 ]]; then echo skip; return 0; fi
    echo add
}

# _nyia_oc2_list <root> <rel> -> sets _NYIA_OC2_L (the denied names that look like a provider id, as a JSON
# array) and _NYIA_OC2_FULL (1 when the file was a plain list of valid names). Returns 0 accepted, 2 absent,
# 1 refused or not a usable list.
_nyia_oc2_list() {
    local text rc=0
    _NYIA_OC2_L="[]"; _NYIA_OC2_FULL=0
    declare -f nyia_read_control_classified >/dev/null 2>&1 || return 1
    text="$(nyia_read_control_classified "$1" "$2" 1048576; rc=$?; printf x; exit "$rc")" || rc=$?
    [[ "$rc" -eq 0 ]] || return "$rc"
    text="${text%x}"
    _NYIA_OC2_L="$(jq -c 'if type == "object" and (.disabled_providers | type) == "array"
            and all(.disabled_providers[]; type == "string")
          then [.disabled_providers[] | select(test("^[A-Za-z0-9._-]{1,64}$"))] | .[:64]
          else error("no") end' <<< "$text" 2>/dev/null)" || { _NYIA_OC2_L="[]"; return 1; }
    jq -e --argjson l "$_NYIA_OC2_L" '(.disabled_providers | length) == ($l | length)' <<< "$text" >/dev/null 2>&1 \
        && _NYIA_OC2_FULL=1
    return 0
}

# nyia_opencodev2_global_state <root> <trusted 0|1> -> sets _NYIA_OC2_OPTIN (0|1), _NYIA_OC2_DENY (JSON array
# of the user's own denied providers, valid names only, both files merged) and _NYIA_OC2_BOTH (1 when
# opencode.json and opencode.jsonc both exist: the opt-in is then ignored). <root> is the host copy the
# session sees (the protected store); <trusted> is 0 when that is not a protected copy: no opt-in then.
nyia_opencodev2_global_state() {
    local root="$1" trusted="${2:-0}" f rc found=0 one="" union="[]"
    _NYIA_OC2_OPTIN=0; _NYIA_OC2_DENY="[]"; _NYIA_OC2_BOTH=0
    for f in opencode.json opencode.jsonc; do
        rc=0; _nyia_oc2_list "$root" "$f" || rc=$?
        [[ "$rc" -eq 2 ]] && continue
        found=$((found + 1))
        union="$(jq -cn --argjson a "$union" --argjson b "$_NYIA_OC2_L" '$a + ($b - $a)')"
        [[ "$rc" -eq 0 && "$_NYIA_OC2_FULL" -eq 1 ]] && one="$_NYIA_OC2_L" || one=""
    done
    _NYIA_OC2_DENY="$union"
    [[ "$found" -eq 2 ]] && { _NYIA_OC2_BOTH=1; return 0; }
    [[ "$trusted" == 1 && "$found" -eq 1 && -n "$one" ]] || return 0
    jq -e 'index("opencode") == null' <<< "$one" >/dev/null 2>&1 && _NYIA_OC2_OPTIN=1
    return 0
}

# _nyia_oc2_project_value <project> -> sets _NYIA_OC2_PROJ (false | true | none) and _NYIA_OC2_SRC. A project
# value (source project-global) simply applies, true or false.
_nyia_oc2_project_value() {
    local r v
    _NYIA_OC2_PROJ=none
    r="$(_resolve_whatsup_config NYIA_OPENCODE_DEFAULT_MODELS "$NYIA_DEFAULT_OPENCODE_DEFAULT_MODELS" "${1:-}")"
    v="${r%%	*}"; _NYIA_OC2_SRC="${r#*	}"
    [[ "$_NYIA_OC2_SRC" == project-global ]] || return 0
    [[ "$v" == true || "$v" == false ]] && _NYIA_OC2_PROJ="$v"
    return 0
}

# nyia_opencodev2_launch_policy <project> <root> <trusted 0|1> -> sets NYIA_OC2_ADD (1|0) and NYIA_OC2_DENY
# (JSON array) for the container, and prints the launch lines. A typed --default-models counts here
# (NYIA_OPENCODEV2_DEFAULT_MODELS_CLI=1).
nyia_opencodev2_launch_policy() {
    local flag=0 user why="" denied=0 res
    [[ "${NYIA_OPENCODEV2_DEFAULT_MODELS_CLI:-}" == 1 ]] && flag=1
    user="$(_nyia_pt_global_value NYIA_OPENCODE_DEFAULT_MODELS 2>/dev/null)"; [[ "$user" == true ]] || user=false
    _nyia_oc2_project_value "$1"
    nyia_opencodev2_global_state "$2" "${3:-0}"
    res="$(nyia_opencodev2_add_denial "$flag" "$_NYIA_OC2_PROJ" "$user" "$_NYIA_OC2_OPTIN")"
    NYIA_OC2_DENY="$_NYIA_OC2_DENY"
    [[ "$res" == add ]] && NYIA_OC2_ADD=1 || NYIA_OC2_ADD=0
    [[ "$_NYIA_OC2_BOTH" == 1 ]] && echo "Nyia Keeper: both opencode.json and opencode.jsonc are in your global OpenCode config: the hosted-models opt-in is ignored" >&2
    [[ "$NYIA_OC2_ADD" == 1 ]] && return 0
    jq -e 'index("opencode") != null' <<< "$NYIA_OC2_DENY" >/dev/null 2>&1 && denied=1
    if [[ "$flag" == 1 ]]; then why="--default-models"
    elif [[ "$_NYIA_OC2_PROJ" == true ]]; then why="opencode_default_models=true in this project"
    elif [[ "$user" == true ]]; then why="opencode_default_models=true in your config"
    else why="your global opencode.json"; fi
    if [[ "$denied" == 1 ]]; then
        echo "Nyia Keeper: hosted free models of opencode.ai stay OFF: your global opencode.json lists \"opencode\" in disabled_providers (Nyia never removes it; $why)" >&2
    else
        echo "Nyia Keeper: hosted free models of opencode.ai are ON ($why): prompts may go to opencode.ai" >&2
    fi
    return 0
}

# nyia_host_restricts_userns [sysctl file] — prints restricted | open | unknown.
# Missing file = open (an older kernel or no AppArmor). Exactly "0\n" = open, exactly "1\n" = restricted;
# anything else (unreadable, empty, garbage, "1" without its newline) = unknown, which the warnings treat
# as restricted and `auto` treats as "not proven": bwrap (R1).
nyia_host_restricts_userns() {
    local -x LC_ALL=C
    local f="${1:-${_NYIA_USERNS_SYSCTL_FILE:-/proc/sys/kernel/apparmor_restrict_unprivileged_userns}}" v=""
    if [[ ! -e "$f" && ! -L "$f" ]]; then echo open; return 0; fi
    { IFS= read -r -d '' -n 8 v < "$f"; } 2>/dev/null || true
    case "$v" in
        $'0\n') echo open ;;
        $'1\n') echo restricted ;;
        *)      echo unknown ;;
    esac
}

# nyia_codex_profile_state [apparmorfs profiles dir] — prints loaded | absent | unknown, without root.
# Measured (step 2): the kernel's profile list is root-only, but policy/profiles/<name>.<n>/name is
# readable by any user. unknown = no readable AppArmor interface (no AppArmor on this host, macOS,
# Docker Desktop): Docker is never asked, so "Docker unavailable" can never read as "absent".
# shellcheck disable=SC2120  # the argument is optional: only tests give one
nyia_codex_profile_state() {
    local d="${1:-${_NYIA_APPARMOR_POLICY_DIR:-/sys/kernel/security/apparmor/policy/profiles}}" f n
    [[ -d "$d" && -r "$d" && -x "$d" ]] || { echo unknown; return 0; }
    for f in "$d/$NYIA_CODEX_APPARMOR_PROFILE".*/name; do
        [[ -f "$f" && -r "$f" ]] || continue
        n=""; { IFS= read -r n < "$f"; } 2>/dev/null || true
        [[ "$n" == "$NYIA_CODEX_APPARMOR_PROFILE" ]] && { echo loaded; return 0; }
    done
    echo absent
}

# nyia_codex_host_state [sysctl file] — prints restricted | confined | open | unknown: what stops Codex's
# sandbox in a container started with Docker's default arguments.
#   restricted = the sysctl is 1;
#   confined   = it is not, but Docker's own profile docker-default is loaded: its "deny mount" stops
#                bubblewrap all the same (2026-12-17, see the strategy notes above);
#   open       = neither: nothing known blocks it (also when Docker has not loaded its profile yet: the
#                screen's own start check still catches that).
# Limit: the profile list says "loaded", not "used": a rootless Docker beside a normal one reads confined.
nyia_codex_host_state() {
    local host d="${_NYIA_APPARMOR_POLICY_DIR:-/sys/kernel/security/apparmor/policy/profiles}" f n
    host=$(nyia_host_restricts_userns "${1:-${_NYIA_USERNS_SYSCTL_FILE:-/proc/sys/kernel/apparmor_restrict_unprivileged_userns}}")
    [[ "$host" != restricted ]] || { echo restricted; return 0; }
    for f in "$d"/docker-default.*/name; do
        [[ -f "$f" && -r "$f" ]] || continue
        n=""; { IFS= read -r n < "$f"; } 2>/dev/null || true
        [[ "$n" == docker-default ]] && { echo confined; return 0; }
    done
    echo "$host"
}

# _nyia_codex_host_reason <host state> — why the sandbox is blocked, for the text in parentheses.
_nyia_codex_host_reason() {
    case "${1-}" in
        restricted) echo "$NYIA_USERNS_SYSCTL_NAME=1" ;;
        confined)   echo "Docker's default AppArmor profile forbids the mounts it needs" ;;
        *)          echo "$NYIA_USERNS_SYSCTL_NAME=unreadable" ;;
    esac
}

# nyia_codex_profile_path — the shipped profile file: dev checkout (lib/../docker) or install
# (~/.local/lib/nyiakeeper/../../docker). Prints the expected install path when neither exists.
nyia_codex_profile_path() {
    local lib c
    lib="$(cd "$(dirname "${BASH_SOURCE[0]}")" 2>/dev/null && pwd)" || lib=""
    for c in "$lib/../docker/codex/apparmor/$NYIA_CODEX_APPARMOR_PROFILE" \
             "$lib/../../docker/codex/apparmor/$NYIA_CODEX_APPARMOR_PROFILE"; do
        [[ -n "$lib" && -f "$c" ]] && { realpath "$c" 2>/dev/null || echo "$c"; return 0; }
    done
    echo "$HOME/.local/docker/codex/apparmor/$NYIA_CODEX_APPARMOR_PROFILE"
}

# nyia_codex_seccomp_file — Plan 518 R2: prints the path of Nyia's system call filter for the codex containers
# that use codex's own sandbox (Docker's default list plus five calls: docker/codex/seccomp/README.md).
# From the install (or the dev checkout) only, never from the project. Missing, not a regular file or not
# readable: 1, with the reason and the fix. There is no fallback: a launch never runs without a filter.
nyia_codex_seccomp_file() {
    local lib c f=""
    lib="$(cd "$(dirname "${BASH_SOURCE[0]}")" 2>/dev/null && pwd)" || lib=""
    for c in "$lib/../docker/codex/seccomp/nyia-codex.json" "$lib/../../docker/codex/seccomp/nyia-codex.json"; do
        [[ -n "$lib" && ( -e "$c" || -L "$c" ) ]] && { f=$(realpath "$c" 2>/dev/null) || f="$c"; break; }
    done
    [[ -n "$f" && -f "$f" && -r "$f" ]] && { printf '%s\n' "$f"; return 0; }
    echo "Nyia Keeper: the system call filter for Codex is missing or cannot be read: ${f:-$HOME/.local/docker/codex/seccomp/nyia-codex.json}" >&2
    echo "  Nothing was launched. Install Nyia Keeper again to restore it." >&2
    return 1
}

# Plan 460 R4b: the sha256 of the shipped profile file. A bats drift guard fails when the file changes
# without this value. The fix lines are printed only when the file still has these bytes.
readonly NYIA_CODEX_PROFILE_SHA256="b895d2830bdfb4b527e48a65869b06fbe55188c579b0415dd78c061dac286787"
readonly NYIA_CODEX_PROFILE_SYSTEM_PATH="/etc/apparmor.d/$NYIA_CODEX_APPARMOR_PROFILE"

# _nyia_in_git_work_tree <file> — the file lies under a directory holding a .git entry (a dev checkout).
# Pure bash on purpose: running git in a container-writable checkout reads its .git/config on the host.
_nyia_in_git_work_tree() {
    local d
    d=$(dirname -- "${1-}")
    while [[ -n "$d" && "$d" != / && "$d" != . ]]; do
        [[ -e "$d/.git" || -L "$d/.git" ]] && return 0
        d=$(dirname -- "$d")
    done
    return 1
}

# nyia_codex_profile_fix_lines [indent] — Plan 460 R4/R4b: the copy-paste fix, on stdout. Nyia never runs
# sudo (owner decision D-20261210-150000-5956): it only prints. Line 1 copies with no-clobber into
# /etc/apparmor.d (loaded at boot); line 2 loads ONLY when that root-owned copy has Nyia's sha256.
nyia_codex_profile_fix_lines() {
    local in="${1-    }" src actual dst="$NYIA_CODEX_PROFILE_SYSTEM_PATH" sum="$NYIA_CODEX_PROFILE_SHA256"
    src=$(nyia_codex_profile_path)
    actual=$({ sha256sum < "$src"; } 2>/dev/null | cut -d' ' -f1) || actual=""   # braces: no shell error leaks
    if [[ "$actual" != "$sum" ]]; then
        printf '%s\n' "${in}Nyia's AppArmor profile was modified: do not copy it ($(printf '%q' "$src"))." \
                      "${in}Expected sha256 $sum, found ${actual:-none (unreadable)}. Reinstall Nyia to get the original file."
        return 0
    fi
    # Review S1 (+ round 2 zsh note): each command is alone on its line, its label on the line before, so a
    # pasted line runs as printed in bash and in zsh (no interactivecomments needed).
    printf '%sLine 1:\n%s  sudo cp -n %q %q\n' "$in" "$in" "$src" "$dst"
    printf "%sLine 2:\n%s  echo '%s  %s' | sha256sum -c && sudo apparmor_parser -r %q\n" "$in" "$in" "$sum" "$dst" "$dst"
    printf '%s\n' "${in}A profile loaded only with apparmor_parser from another path is gone after a reboot; line 1 keeps it in /etc/apparmor.d/, loaded at boot." \
                  "${in}If line 2 reports FAILED, $dst is not Nyia's profile: remove or replace it yourself (it would load at the next boot), then run lines 1 and 2 again." \
                  "${in}sha256 of Nyia's profile (to compare yourself): $sum"
}

# nyia_codex_profile_dev_note — the dev-checkout line (R4b), or nothing outside a checkout.
nyia_codex_profile_dev_note() {
    _nyia_in_git_work_tree "$(nyia_codex_profile_path)" || return 0
    echo "    This file is in your checkout, which AI sessions can edit: check git diff and git log on it before copying."
}

# nyia_codex_print_profile_fix [indent] — the fix block on stderr; the dev note in yellow on a terminal,
# never red and never stopping anything.
# shellcheck disable=SC2120  # the indent is optional
nyia_codex_print_profile_fix() {
    local note
    nyia_codex_profile_fix_lines "${1-    }" >&2
    note=$(nyia_codex_profile_dev_note)
    [[ -n "$note" ]] || return 0
    if [[ -t 2 ]]; then printf '\033[33m%s\033[0m\n' "$note" >&2; else printf '%s\n' "$note" >&2; fi
}

# resolve_codex_sandbox_strategy <project> <host state> <profile state>
# Prints "<effective>\t<requested>\t<source>". Notices (project value ignored, invalid value) on stderr.
resolve_codex_sandbox_strategy() {
    local project_path="${1:-}" host="${2:-unknown}" prof="${3:-unknown}"
    local config_home="${NYIA_CONFIG_HOME:-${HOME}/.config/nyiakeeper/config}"
    local req="" src="" val f label
    if [[ -n "${NYIA_CODEX_SANDBOX_CLI:-}" ]]; then
        req="$NYIA_CODEX_SANDBOX_CLI"; src="cli-override"
    elif [[ -n "${NYIA_CODEX_SANDBOX_ENV:-}" ]]; then
        req="$NYIA_CODEX_SANDBOX_ENV"; src="env"
    fi
    # R3: a project file never sets it. Say so once, without echoing the (untrusted) value.
    if [[ -n "$project_path" ]]; then
        for label in "project+codex:$project_path/.nyiakeeper/codex.conf" \
                     "project-private:$project_path/.nyiakeeper/private/config/nyia.conf" \
                     "project-global:$project_path/.nyiakeeper/nyia.conf" \
                     "project-shared:$project_path/.nyiakeeper/shared/config/nyia.conf"; do
            f="${label#*:}"
            [[ -n "${_NYIA_PT_TEXT[$f]+x}" || -f "$f" ]] || continue
            if val=$(parse_config_file "$f" NYIA_CODEX_SANDBOX 2>/dev/null) && [[ -n "$val" ]]; then
                echo "Nyia Keeper: codex_sandbox in $(nyia_show_config_text "${label%%:*}") config is ignored: only the command line, the environment and the global config choose Codex's sandbox." >&2
                break
            fi
        done
    fi
    if [[ -z "$req" ]] && val=$(_source_config_key "$config_home/codex.conf" NYIA_CODEX_SANDBOX); then
        req="$val"; src="global+codex"
    fi
    if [[ -z "$req" ]] && val=$(_source_config_key "$config_home/nyia.conf" NYIA_CODEX_SANDBOX); then
        req="$val"; src="global"
    fi
    if [[ -z "$req" ]]; then
        req="$NYIA_DEFAULT_CODEX_SANDBOX"; src="default"
    elif ! nyia_codex_sandbox_value_ok "$req"; then
        echo "Warning: invalid codex_sandbox '$(nyia_show_config_text "$req")' from $(nyia_show_config_text "$src"); using auto. Valid values: auto, bwrap, apparmor" >&2
        req="$NYIA_DEFAULT_CODEX_SANDBOX"; src="default(fallback)"
    fi
    local eff="$req"
    if [[ "$req" == auto ]]; then
        eff=bwrap
        [[ "$prof" == loaded ]] && eff=apparmor
    fi
    printf '%s\t%s\t%s\n' "$eff" "$req" "$src"
}

# nyia_codex_commands_blocked <assistant> <mode> <strategy> <host state> — the ONE predicate behind the
# red start line, the red close line and the reviewer attach line (they never disagree).
nyia_codex_commands_blocked() {
    [[ "${1-}" == codex && "${2-}" != full && "${3-}" == bwrap && "${4-}" != open ]]
}

# _nyia_red_lines <line>... — red (ANSI 31) on a terminal, else the same text with a WARNING: prefix.
_nyia_red_lines() {
    local l first=1
    for l in "$@"; do
        if [[ -t 2 ]]; then
            printf '\033[31m%s\033[0m\n' "$l" >&2
        elif (( first )); then
            printf 'WARNING: %s\n' "$l" >&2
        else
            printf '%s\n' "$l" >&2
        fi
        first=0
    done
}

# _nyia_codex_print_blocked_fixes — Fix 1 (the profile, R4) and Fix 2 with the boundary it changes (R6),
# on stderr, after a red header line.
_nyia_codex_print_blocked_fixes() {
    echo "  Fix 1 (keeps Codex's sandbox): install Nyia's AppArmor profile once (needs root, run by you), then relaunch:" >&2
    nyia_codex_print_profile_fix
    printf '%s\n' "  Fix 2: --command-mode full. Fix 2 is not a sandbox repair: it switches Codex to a different command policy." \
                  "  Codex then runs commands with no sandbox of its own and no per-command approval; only the Nyia container limits it." >&2
}

# nyia_codex_sandbox_prepare <assistant> <project> <mode> — at launch, before `docker run`.
# Sets NYIA_CODEX_SANDBOX_STRATEGY (bwrap|apparmor; empty = not applicable) and NYIA_CODEX_SANDBOX_BLOCKED
# (1 = codex runs no command this session). Prints the R7 line and, when blocked, the red start line.
# Returns 1 (launch stops) when apparmor is asked for explicitly and the profile is not loaded (R2).
# A reviewer peer always applies (its `codex exec --sandbox read-only` uses bwrap, whatever the mode).
nyia_codex_sandbox_prepare() {
    local assistant="${1-}" project="${2-}" mode="${3:-safe}" host prof eff req src note="" peer=0 sysf
    NYIA_CODEX_SANDBOX_STRATEGY=""; NYIA_CODEX_SANDBOX_BLOCKED=0
    [[ "$assistant" == codex ]] || return 0
    [[ "${NYIA_MESH_PEER:-}" == 1 || "${MESH_WORKER:-}" == true ]] && peer=1
    [[ "$mode" != full || "$peer" == 1 ]] || return 0
    sysf="${_NYIA_USERNS_SYSCTL_FILE:-/proc/sys/kernel/apparmor_restrict_unprivileged_userns}"
    host=$(nyia_codex_host_state "$sysf")
    [[ "$host" == unknown ]] && echo "Nyia Keeper: cannot read $(nyia_show_config_text "$sysf") as 0 or 1; treating the host as restricting user namespaces." >&2
    prof=$(nyia_codex_profile_state)
    IFS=$'\t' read -r eff req src < <(resolve_codex_sandbox_strategy "$project" "$host" "$prof")
    if [[ "$eff" == apparmor && "$prof" == absent ]]; then
        echo "Nyia Keeper: codex_sandbox=apparmor (source: $(nyia_show_config_text "$src")), but the AppArmor profile $NYIA_CODEX_APPARMOR_PROFILE is not loaded. Nothing was launched." >&2
        echo "  Install it once (needs root, run by you), then relaunch:" >&2
        nyia_codex_print_profile_fix
        echo "  Or use --codex-sandbox auto (Codex's sandbox then works only on a host without AppArmor)." >&2
        return 1
    fi
    [[ "$eff" == apparmor && "$prof" == unknown ]] \
        && echo "Nyia Keeper: cannot check whether the AppArmor profile $NYIA_CODEX_APPARMOR_PROFILE is loaded (no readable AppArmor interface here); Docker refuses to start the container if it is not." >&2
    [[ "$req" == auto && "$eff" == apparmor ]] && note=", auto: Nyia's AppArmor profile is loaded"
    # shellcheck disable=SC2034  # read by bin/common-functions.sh
    NYIA_CODEX_SANDBOX_STRATEGY="$eff"
    # Plan 460 R11: the strategy line is a detail (debug), except when auto chose apparmor (the user should
    # know the profile is in use); a blocked sandbox prints its red lines below anyway.
    local sbline; sbline="Codex sandbox: $eff (source: $(nyia_show_config_text "$src")$note)" || true
    if [[ -n "$note" ]] || ! declare -f nyia_log_debug >/dev/null 2>&1; then
        echo "$sbline" >&2
    else
        nyia_log_debug "$sbline"
    fi
    if nyia_codex_commands_blocked codex "$( (( peer )) && echo safe || echo "$mode")" "$eff" "$host"; then
        NYIA_CODEX_SANDBOX_BLOCKED=1
        (( peer )) && return 0      # a reviewer: R9's attach line and review cause, not the session lines
        _nyia_red_lines "Nyia Keeper: Codex cannot run commands on this host in safe mode: the host blocks Codex's sandbox ($(_nyia_codex_host_reason "$host"))."
        _nyia_codex_print_blocked_fixes
    fi
    return 0
}

# nyia_codex_reviewer_commands_blocked <project> — R9 attach line: would a codex REVIEWER peer launched now
# run no command? Resolved as the peer resolves it (assistant codex, reviewer = safe context), whoever the
# principal is. Quiet: the peer prints its own notices in its log.
nyia_codex_reviewer_commands_blocked() {
    local host prof eff req src
    host=$(nyia_codex_host_state)
    prof=$(nyia_codex_profile_state)
    IFS=$'\t' read -r eff req src < <(resolve_codex_sandbox_strategy "${1-}" "$host" "$prof" 2>/dev/null)
    nyia_codex_commands_blocked codex safe "${eff:-bwrap}" "$host"
}

# nyia_codex_sandbox_security_args <strategy> — the extra `docker run` arguments of a strategy.
nyia_codex_sandbox_security_args() {
    [[ "${1-}" == apparmor ]] && printf '%s\n' --security-opt "apparmor=$NYIA_CODEX_APPARMOR_PROFILE"
    return 0
}

# nyia_codex_sandbox_close_notice — R6: after the container exits, before the prompt returns.
nyia_codex_sandbox_close_notice() {
    [[ "${NYIA_CODEX_SANDBOX_BLOCKED:-0}" == 1 ]] || return 0
    [[ "${NYIA_MESH_PEER:-}" == 1 || "${MESH_WORKER:-}" == true ]] && return 0
    _nyia_red_lines "Nyia Keeper: Codex could not run commands in this session: the host blocks Codex's sandbox in safe mode."
    _nyia_codex_print_blocked_fixes
}

# === CODEX PREREQUISITE IN THE REQUIREMENTS CHECK (Plan 442 R5-R7) ===
# One ordered rule list, read before anything touches Docker. It uses only the predicates above and the
# resolver that every codex container of the launch uses (session, reviewer peer, screens), so it cannot
# disagree with the launch. It only reports earlier what a later guard refuses; it replaces none of them.

# nyia_codex_requirement_inputs <project> — "<host>\t<profile>\t<effective>\t<requested>\t<source>",
# resolved in THIS process with the launch's own inputs (flag, environment, global configs, auto).
nyia_codex_requirement_inputs() {
    local host prof eff req src
    host=$(nyia_codex_host_state)
    prof=$(nyia_codex_profile_state)
    IFS=$'\t' read -r eff req src < <(resolve_codex_sandbox_strategy "${1-}" "$host" "$prof" 2>/dev/null)
    printf '%s\t%s\t%s\t%s\t%s\n' "$host" "$prof" "${eff:-bwrap}" "${req:-auto}" "${src:-default}"
}

# _nyia_codex_req_way <assistant> <mode> <reviewers> — rules 2 and 3. Prints S (a codex screen: a
# --reviewer launch whose main assistant or one reviewer is codex, any mode) or P (a plain codex session,
# no reviewer, mode not full). Returns 1 when the launch needs codex's sandbox in neither way.
_nyia_codex_req_way() {
    local a="${1-}" mode="${2-}" w named=0
    local -a words=(); read -r -a words <<< "${3-}"
    for w in "${words[@]}"; do [[ "$w" == codex ]] && named=1; done
    if (( ${#words[@]} > 0 )); then
        [[ "$a" == codex || "$named" == 1 ]] || return 1
        echo S; return 0
    fi
    [[ "$a" == codex && "$mode" != full ]] || return 1
    echo P
}

# _nyia_codex_src_words <source label> — the fixed words for where the setting came from.
_nyia_codex_src_words() {
    case "${1-}" in
        cli-override) echo "--codex-sandbox" ;;
        env)          echo "NYIA_CODEX_SANDBOX in the environment" ;;
        global+codex) echo "codex_sandbox in the global codex.conf" ;;
        global)       echo "codex_sandbox in the global nyia.conf" ;;
        default*)     echo "the default" ;;
        *)            nyia_show_config_text "${1-}"; echo ;;
    esac
}

# nyia_codex_requirement_check <assistant> <project> <command mode> <reviewers> [detail]
# Prints its lines (problems on stderr; the OK line on stdout, only with "detail"). Returns 0 ok or
# nothing to check, 1 fail, 2 warning. The ORDERED rules of R5: the first that matches decides.
nyia_codex_requirement_check() {
    local a="${1-}" project="${2-}" mode="${3-}" detail="${5-}" way host prof eff req src
    [[ "${NYIA_MESH_PEER:-}" == 1 || "${MESH_WORKER:-}" == true ]] && return 0           # rule 1
    way=$(_nyia_codex_req_way "$a" "$mode" "${4-}") || return 0                          # rules 2, 3
    IFS=$'\t' read -r host prof eff req src < <(nyia_codex_requirement_inputs "$project")
    if [[ "$req" == apparmor && "$prof" == absent ]]; then                               # rule 4
        _nyia_codex_req_fail_profile "$src"; return 1
    fi
    if [[ "$req" == apparmor && "$prof" == unknown ]]; then                              # rule 5
        _nyia_codex_req_warn_unknown_profile "$src"; return 2
    fi
    if [[ "$host" == open || "$eff" == apparmor ]]; then                                 # rules 6, 7
        [[ "$detail" == detail ]] && _nyia_codex_req_ok "$eff"
        return 0
    fi
    if [[ "$host" == unknown ]]; then _nyia_codex_req_warn_host "$way"; return 2; fi     # rule 8
    if [[ "$way" == S ]]; then                                                           # rule 9
        _nyia_codex_req_fail_blocked "$req" "$prof" "$src" "$host"
        # Plan 460 R7b: codex is also the main CLI in safe mode: way S decides, one line says the rest.
        [[ "$a" == codex && "$mode" != full ]] && echo "  The codex session itself would also run no command in safe mode." >&2
        return 1
    fi
    _nyia_codex_req_error_way_p "$host"; return 2
}

# Plan 460 R6, way P: a plain codex session in safe mode on a host that blocks the sandbox. The launch
# goes on (rc 2).
_nyia_codex_req_error_way_p() {   # <host state>
    local l; l="Codex prerequisite: ERROR. This host blocks Codex's sandbox ($(_nyia_codex_host_reason "${1-}")): in safe mode Codex will run no command." || true
    if [[ -t 2 ]]; then printf '\033[31m%s\033[0m\n' "$l" >&2; else printf '%s\n' "$l" >&2; fi   # red on a terminal (R6)
    printf '%s\n' "  Nyia's AppArmor profile lets Codex's sandbox create its user namespace and its mounts inside the container." \
                  "  What it changes on your host: docs/CONFIGURATION.md, section \"Codex on hosts that restrict user namespaces\"." >&2
    _nyia_codex_print_blocked_fixes
}

_nyia_codex_req_ok() {   # <effective strategy>
    if [[ "${1-}" == apparmor ]]; then
        echo "Codex prerequisite: OK (codex sandbox strategy apparmor: the AppArmor profile $NYIA_CODEX_APPARMOR_PROFILE is loaded)."
    else
        echo "Codex prerequisite: OK (codex sandbox strategy bwrap: this host does not restrict user namespaces)."
    fi
}

_nyia_codex_req_check_by_hand() {
    echo "  Check by hand: run  sudo aa-status  and look for $NYIA_CODEX_APPARMOR_PROFILE. If it is not listed, install it once (needs root, run by you):" >&2
    nyia_codex_print_profile_fix
}

# Rule 4: apparmor asked for, profile absent.
_nyia_codex_req_fail_profile() {   # <source>
    {
        echo "Codex prerequisite: FAIL. codex_sandbox=apparmor (set by: $(_nyia_codex_src_words "${1-}")), but the AppArmor profile $NYIA_CODEX_APPARMOR_PROFILE is not loaded, so Docker would refuse the codex container."
        echo "  Install it once (needs root, run by you), then relaunch:"
        nyia_codex_print_profile_fix
    } >&2
}

_nyia_codex_req_warn_unknown_profile() {   # <source>
    {
        echo "Codex prerequisite: warning. codex_sandbox=apparmor (set by: $(_nyia_codex_src_words "${1-}")), but Nyia cannot check on this host whether the AppArmor profile $NYIA_CODEX_APPARMOR_PROFILE is loaded; Docker refuses the codex container if it is not."
        _nyia_codex_req_check_by_hand
    } >&2
}

_nyia_codex_req_warn_host() {   # <way S|P>
    local what="if Codex's sandbox is blocked here, a codex screen is refused when it starts."
    [[ "${1-}" == P ]] && what="if Codex's sandbox is blocked here, codex runs no command in this session."
    echo "Codex prerequisite: warning. Nyia cannot read $NYIA_USERNS_SYSCTL_NAME as 0 or 1; $what" >&2
}

# Rule 9, way S: a host that blocks the sandbox and the effective strategy bwrap. One complete fix per case.
_nyia_codex_req_fail_blocked() {   # <requested> <profile state> <source> <host state>
    local set; set="codex_sandbox=bwrap (set by: $(_nyia_codex_src_words "${3-}"))" || true
    {
        echo "Codex prerequisite: FAIL. This host blocks the sandbox that Codex needs ($(_nyia_codex_host_reason "${4-}")). A codex screen proves that sandbox when it starts, so this launch would be refused later."
        case "${1-}:${2-}" in
            bwrap:loaded) echo "  Fix: change $set to auto or apparmor (the profile is already loaded)." ;;
            bwrap:absent) echo "  Fix: change $set to auto or apparmor, AND install Nyia's AppArmor profile once (needs root, run by you):"
                          nyia_codex_print_profile_fix ;;
            bwrap:*)      echo "  Fix: change $set to apparmor."; _nyia_codex_req_check_by_hand ;;
            *:absent)     echo "  Fix: install Nyia's AppArmor profile once (needs root, run by you), then relaunch:"
                          nyia_codex_print_profile_fix ;;
            *)            echo "  Nyia cannot read the list of loaded AppArmor profiles on this host, so codex_sandbox=auto cannot choose the profile."
                          _nyia_codex_req_check_by_hand
                          echo "  Then launch with --codex-sandbox apparmor." ;;
        esac
        echo "  What the profile changes on your host: docs/CONFIGURATION.md, section \"Codex on hosts that restrict user namespaces\"."
    } >&2
}

# === CONFIG FILE WRITE HELPERS ===
# Used by `nyia config project|global [assistant] key=value`

# Determine the target config file path for a write operation.
# Arguments:
#   $1 - scope: "project" or "global"
#   $2 - assistant name (optional, empty string for cross-assistant)
#   $3 - project path (required for scope=project)
# Outputs: file path to stdout
get_config_target_file() {
    local scope="$1"
    local assistant="${2:-}"
    local project_path="${3:-}"
    local config_home="${NYIA_CONFIG_HOME:-${HOME}/.config/nyiakeeper/config}"

    case "$scope" in
        project)
            if [[ -z "$project_path" ]]; then
                echo "Error: Project path required for project scope" >&2
                return 1
            fi
            if [[ -n "$assistant" ]]; then
                echo "$project_path/.nyiakeeper/${assistant}.conf"
            else
                echo "$project_path/.nyiakeeper/nyia.conf"
            fi
            ;;
        global)
            if [[ -n "$assistant" ]]; then
                echo "$config_home/${assistant}.conf"
            else
                echo "$config_home/nyia.conf"
            fi
            ;;
        *)
            echo "Error: Invalid scope '$(nyia_show_config_text "$scope")'. Use 'project' or 'global'" >&2
            return 1
            ;;
    esac
}

# Write a key=value pair to a config file.
# Creates the file and parent directory if needed.
# Updates existing key if present, appends if not.
# Arguments:
#   $1 - file path
#   $2 - key (internal name, e.g., NYIA_COMMAND_MODE)
#   $3 - value
write_config_value() {
    local file_path="$1"
    local key="$2"
    local value="$3"

    # Create parent directory if needed
    local dir
    dir="$(dirname "$file_path")"
    if [[ ! -d "$dir" ]]; then
        mkdir -p "$dir"
    fi

    if [[ -f "$file_path" ]]; then
        # Check if key already exists in file. The network policy may stand there only once, in one form, or no launch
        # starts (_nyia_egress_lines_ok): so a line written by hand in another form is replaced, and a second one goes.
        local has="^${key}=" once=""
        if [[ "$key" == NYIA_NETWORK_EGRESS_POLICY ]]; then has="^[[:space:]]*(export[[:space:]]+)?${key}([^A-Za-z0-9_]|\$)"; once=1; fi
        if grep -qE "$has" "$file_path" 2>/dev/null; then
            # Update existing key — use safe line-by-line rewrite (no sed -i portability issues)
            local temp_file
            temp_file="$(mktemp)"
            while IFS= read -r line || [[ -n "$line" ]]; do
                if [[ "$line" =~ $has ]]; then
                    [[ "$once" == 2 ]] || echo "${key}=\"${value}\""
                    [[ -z "$once" ]] || once=2
                else
                    echo "$line"
                fi
            done < "$file_path" > "$temp_file"
            mv "$temp_file" "$file_path"
        else
            # Append new key
            echo "${key}=\"${value}\"" >> "$file_path"
        fi
    else
        # Create new file with header
        {
            echo "# Nyia Keeper Configuration"
            echo "# Generated by: nyia config"
            echo ""
            echo "${key}=\"${value}\""
        } > "$file_path"
    fi
}

# Read the effective value of a user-manageable key across all 6 levels.
# Arguments:
#   $1 - key (internal name, e.g., NYIA_COMMAND_MODE)
#   $2 - assistant name (optional)
#   $3 - project path (optional)
# Outputs: prints "value (source: label)" to stdout
read_effective_config_value() {
    local key="$1"
    local assistant_name="${2:-}"
    local project_path="${3:-}"

    case "$key" in
        NYIA_COMMAND_MODE)
            local result
            result=$(resolve_command_mode "$assistant_name" "$project_path")
            local mode="${result%%	*}"
            local src="${result#*	}"
            _nyia_config_view_line "$mode" "$src"
            ;;
        NYIA_RAG_MODEL)
            local result
            result=$(_resolve_rag_model "$assistant_name" "$project_path")
            local model="${result%%	*}"
            local src="${result#*	}"
            _nyia_config_view_line "$model" "$src"
            ;;
        NYIA_TEAM_DIR)
            local result
            result=$(_resolve_team_dir_config)
            local dir="${result%%	*}"
            local src="${result#*	}"
            if [[ -n "$dir" ]]; then
                _nyia_config_view_line "$dir" "$src"
            else
                echo "(not configured)"
            fi
            ;;
        NYIA_WORKSPACE_SYNC)
            local result
            result=$(_resolve_workspace_sync_config "$project_path")
            local val="${result%%	*}"
            local src="${result#*	}"
            _nyia_config_view_line "$val" "$src"
            ;;
        NYIA_WHATSUP_ENABLED)
            local result
            result=$(_resolve_whatsup_config "NYIA_WHATSUP_ENABLED" "$NYIA_DEFAULT_WHATSUP_ENABLED" "$project_path")
            local val="${result%%	*}"
            local src="${result#*	}"
            _nyia_config_view_line "$val" "$src"
            ;;
        NYIA_WHATSUP_AUTO_READ)
            local result
            result=$(_resolve_whatsup_config "NYIA_WHATSUP_AUTO_READ" "$NYIA_DEFAULT_WHATSUP_AUTO_READ" "$project_path")
            local val="${result%%	*}"
            local src="${result#*	}"
            _nyia_config_view_line "$val" "$src"
            ;;
        NYIA_AUTO_BRANCH)
            # Reuses the generic project-global -> global -> default scoped resolver.
            local result
            result=$(_resolve_whatsup_config "NYIA_AUTO_BRANCH" "$NYIA_DEFAULT_AUTO_BRANCH" "$project_path")
            local val="${result%%	*}"
            local src="${result#*	}"
            _nyia_config_view_line "$val" "$src"
            ;;
        NYIA_GIT_HISTORY_CUTOFF)
            local result
            result=$(_resolve_whatsup_config "NYIA_GIT_HISTORY_CUTOFF" "$NYIA_DEFAULT_GIT_HISTORY_CUTOFF" "$project_path")
            local val="${result%%	*}"
            local src="${result#*	}"
            if [[ -n "$val" ]]; then
                _nyia_config_view_line "$val" "$src"
            else
                echo "(not configured)"
            fi
            ;;
        NYIA_HIDE_FOOTPRINT)
            local result
            result=$(_resolve_whatsup_config "NYIA_HIDE_FOOTPRINT" "$NYIA_DEFAULT_HIDE_FOOTPRINT" "$project_path")
            local val="${result%%	*}"
            local src="${result#*	}"
            _nyia_config_view_line "$val" "$src"
            if [[ -n "$(nyia_global_hide_footprint_value)" ]]; then
                echo "  (a hide_footprint value in the global config is ignored: set it per project)"
            fi
            ;;
        NYIA_ADDONS_ENABLED)
            local result
            result=$(_resolve_whatsup_config "NYIA_ADDONS_ENABLED" "$NYIA_DEFAULT_ADDONS_ENABLED" "$project_path")
            local val="${result%%	*}"
            local src="${result#*	}"
            _nyia_config_view_line "$val" "$src"
            ;;
        NYIA_OPENCODE_DEFAULT_MODELS)
            local result
            result=$(_resolve_whatsup_config "NYIA_OPENCODE_DEFAULT_MODELS" "$NYIA_DEFAULT_OPENCODE_DEFAULT_MODELS" "$project_path")
            local val="${result%%	*}"
            local src="${result#*	}"
            _nyia_config_view_line "$val" "$src"
            ;;
        NYIA_OUTPUT_EMOJI)
            local result
            result=$(_resolve_whatsup_config "NYIA_OUTPUT_EMOJI" "$NYIA_DEFAULT_OUTPUT_EMOJI" "$project_path")
            local val="${result%%	*}"
            local src="${result#*	}"
            _nyia_config_view_line "$val" "$src"
            ;;
        NYIA_LOG_LEVEL)
            # Plan 453: the shared resolver the launcher uses (stage B), so a project file the launcher
            # rejects is skipped here too. The value is never echoed raw (an invalid one is a fixed text).
            local result
            result=$(_resolve_log_level_config "$project_path")
            local val="${result%%	*}"
            local src="${result#*	}"
            _nyia_config_view_line "$val" "$src"
            ;;
        NYIA_LANGUAGE|NYIA_DOCS_LANGUAGE)
            local result
            result=$(_resolve_language_config "$key" "$project_path")
            local val="${result%%	*}"
            local src="${result#*	}"
            if nyia_language_canonical "$val" >/dev/null; then
                _nyia_config_view_line "$val" "$src"
            else
                # Never echo an invalid value: it can come from a planted project file and carry
                # terminal escape sequences. A fixed marker only (Plan 406 review).
                echo "(invalid value) (source: $(nyia_show_config_text "$src"); not a known code, English is used)"
            fi
            ;;
        NYIA_NETWORK_EGRESS_POLICY)
            local result
            result=$(_resolve_whatsup_config "NYIA_NETWORK_EGRESS_POLICY" "$NYIA_DEFAULT_NETWORK_EGRESS_POLICY" "$project_path")
            local val="${result%%	*}"
            local src="${result#*	}"
            _nyia_config_view_line "$val" "$src"
            ;;
        NYIA_AUTOREVIEW_MAX_ROUNDS|NYIA_AUTOREVIEW_SECOND_OPINION_AFTER)
            # The launch values (narrow-only resolver); its warnings belong to the launch, not to view.
            local -a ar
            IFS=$'\t' read -r -a ar <<< "$(nyia_resolve_autoreview "$project_path" 2>/dev/null)"
            if [[ "$key" == NYIA_AUTOREVIEW_MAX_ROUNDS ]]; then
                _nyia_config_view_line "${ar[0]}" "${ar[2]}"
            elif [[ "${ar[1]}" == 0 ]]; then
                _nyia_config_view_line "0 (off)" "${ar[3]}"
            else
                _nyia_config_view_line "${ar[1]}" "${ar[3]}"
            fi
            ;;
        NYIA_CODEX_SANDBOX)
            # Plan 432: the REQUESTED value; `auto` is decided per launch (host sysctl + loaded profile).
            local -a cs
            IFS=$'\t' read -r -a cs <<< "$(NYIA_CODEX_SANDBOX_CLI="" resolve_codex_sandbox_strategy "$project_path" unknown unknown 2>/dev/null)"
            _nyia_config_view_line "${cs[1]:-auto}" "${cs[2]:-default}"
            ;;
        NYIA_AUTH_PROFILE)
            # GLOBAL-only (no project_path) — a committed project conf must not redirect creds.
            local result
            result=$(_resolve_whatsup_config "NYIA_AUTH_PROFILE" "$NYIA_DEFAULT_AUTH_PROFILE" "")
            local val="${result%%	*}"
            local src="${result#*	}"
            _nyia_config_view_line "$val" "$src"
            ;;
        NYIA_AUDIT_LOG)
            # Plan 461: GLOBAL only (no project_path): a project file cannot switch the audit off.
            local result
            result=$(_resolve_whatsup_config "NYIA_AUDIT_LOG" "$NYIA_DEFAULT_AUDIT_LOG" "")
            _nyia_config_view_line "${result%%	*}" "${result#*	}"
            ;;
        NYIA_SCREEN_MODEL)
            # Plan 444 R4: per assistant, global only. Without an assistant there is no single value.
            if [[ -z "$assistant_name" ]]; then
                echo "(per assistant: nyia config view claude, nyia config view codex)"
            else
                local result val src
                result=$(nyia_resolve_screen_model "$assistant_name")
                val="${result%%	*}"; src="${result#*	}"
                if [[ -z "$val" ]]; then
                    _nyia_config_view_line "(the built-in small model)" "default"
                elif nyia_screen_model_value_ok "$val"; then
                    _nyia_config_view_line "$val" "$src"
                else
                    echo "(invalid value) (source: $(nyia_show_config_text "$src"); a --reviewer launch stops on it)"
                fi
            fi
            ;;
        NYIA_ROLE)
            # Plan 436: the CONFIGURED role. A launch's --role and the place its role file came from are
            # per launch: `nyia-<assistant> --status` shows them.
            local result
            result=$(nyia_resolve_role_config "$project_path")
            local val="${result%%	*}"
            local src="${result#*	}"
            if [[ -z "$val" ]]; then
                _nyia_config_view_line "$NYIA_DEFAULT_ROLE" "default"
            elif nyia_role_value_ok "$val"; then
                _nyia_config_view_line "$val" "$(_nyia_launch_key_view_source "$src")"
            else
                # Never echo an invalid value: it can come from a planted project file.
                echo "(invalid value) (source: $(nyia_show_config_text "$src"); not a role name, $NYIA_DEFAULT_ROLE is used)"
            fi
            ;;
        NYIA_FLAVOR)
            # Plan 437 R3: the CONFIGURED flavor (a typed --flavor is per launch). Never echoed raw.
            local result
            result=$(nyia_resolve_flavor_config "$project_path")
            local val="${result%%	*}"
            local src="${result#*	}"
            if [[ -z "$val" ]]; then
                _nyia_config_view_line "(none)" "default"
            elif nyia_flavor_value_ok "$val"; then
                _nyia_config_view_line "$val" "$(_nyia_launch_key_view_source "$src")"
            else
                echo "(invalid value) (source: $(nyia_show_config_text "$src"); not a flavor, no flavor is used)"
            fi
            ;;
        *)
            echo "Error: Unknown key '$(nyia_show_config_text "$key")'" >&2
            return 1
            ;;
    esac
}

# resolve_config_value_raw <key> <assistant> <project_path>
# Returns ONLY the effective value (no "(source: ...)" suffix; empty string when
# unset). Unlike read_effective_config_value (which formats for `nyia config view`),
# this is for code that needs the bare value (launch decisions, etc.). Currently
# supports the scope-resolved keys used by the launch path (Plan 278/280).
resolve_config_value_raw() {
    local key="$1"
    local assistant_name="${2:-}"
    local project_path="${3:-}"
    local mapped
    mapped=$(_map_config_key_name "$key")
    case "$mapped" in
        NYIA_GIT_HISTORY_CUTOFF)
            local r
            r=$(_resolve_whatsup_config "NYIA_GIT_HISTORY_CUTOFF" "$NYIA_DEFAULT_GIT_HISTORY_CUTOFF" "$project_path")
            echo "${r%%	*}"
            ;;
        NYIA_HIDE_FOOTPRINT)
            local r
            r=$(_resolve_whatsup_config "NYIA_HIDE_FOOTPRINT" "$NYIA_DEFAULT_HIDE_FOOTPRINT" "$project_path")
            echo "${r%%	*}"
            ;;
        NYIA_ADDONS_ENABLED)
            local r
            r=$(_resolve_whatsup_config "NYIA_ADDONS_ENABLED" "$NYIA_DEFAULT_ADDONS_ENABLED" "$project_path")
            echo "${r%%	*}"
            ;;
        NYIA_AUDIT_LOG)
            local r
            r=$(_resolve_whatsup_config "NYIA_AUDIT_LOG" "$NYIA_DEFAULT_AUDIT_LOG" "")   # Plan 461: global only
            echo "${r%%	*}"
            ;;
        NYIA_OPENCODE_DEFAULT_MODELS)
            local r
            r=$(_resolve_whatsup_config "NYIA_OPENCODE_DEFAULT_MODELS" "$NYIA_DEFAULT_OPENCODE_DEFAULT_MODELS" "$project_path")
            echo "${r%%	*}"
            ;;
        NYIA_OUTPUT_EMOJI)
            local r
            r=$(_resolve_whatsup_config "NYIA_OUTPUT_EMOJI" "$NYIA_DEFAULT_OUTPUT_EMOJI" "$project_path")
            echo "${r%%	*}"
            ;;
        NYIA_LOG_LEVEL)
            local r
            r=$(_resolve_log_level_config "$project_path")
            echo "${r%%	*}"
            ;;
        NYIA_LANGUAGE|NYIA_DOCS_LANGUAGE)
            local r
            r=$(_resolve_language_config "$mapped" "$project_path")
            echo "${r%%	*}"
            ;;
        NYIA_NETWORK_EGRESS_POLICY)
            local r
            r=$(_resolve_whatsup_config "NYIA_NETWORK_EGRESS_POLICY" "$NYIA_DEFAULT_NETWORK_EGRESS_POLICY" "$project_path")
            echo "${r%%	*}"
            ;;
        NYIA_AUTH_PROFILE)
            # GLOBAL-only: ignore any project_path so a committed conf can't redirect creds.
            local r
            r=$(_resolve_whatsup_config "NYIA_AUTH_PROFILE" "$NYIA_DEFAULT_AUTH_PROFILE" "")
            echo "${r%%	*}"
            ;;
        *)
            echo "Error: resolve_config_value_raw: unsupported key '$(nyia_show_config_text "$key")'" >&2
            return 1
            ;;
    esac
}

# === SCREEN MODEL (Plan 444 R4) ===
#
# The model of the first call of a mesh screen of one supplier: `screen_model` in the GLOBAL
# <assistant>.conf only (nyia config global <assistant> screen_model=<value>). Values: a model id or
# alias, `default` (no model argument: the account's default model), or empty (unset: the screen
# engine's built-in small model). A project file never sets it: the launch says once that it is
# ignored, without the value. Read by a --reviewer launch only (lib/reviewer-launcher.sh), handed to
# each container that screens with that supplier as NYIA_MESH_SCREEN_MODEL. The shape is the screen
# engine's MESH_SCREEN_MODEL_RE (lib/mesh-sentinel.sh), kept equal by a test.
# shellcheck disable=SC2034  # read by lib/config-commands.sh
readonly NYIA_SCREEN_MODEL_ASSISTANTS="claude codex"

# nyia_screen_model_value_ok <value> — an id or alias of the engine's shape, or `default`. LC_ALL=C: under
# a UTF-8 collating locale [A-Za-z] also matches accented letters.
nyia_screen_model_value_ok() {
    local -x LC_ALL=C
    [[ "${1-}" =~ ^[A-Za-z0-9][A-Za-z0-9._:-]{0,63}$ ]]
}

# nyia_resolve_screen_model <assistant> — "<value>\t<source>" from the global <assistant>.conf only:
# source global+<assistant>, or "" with source default when unset. The value is RAW: the caller checks
# it (a --reviewer launch stops on another shape).
nyia_resolve_screen_model() {
    local a="${1-}" config_home="${NYIA_CONFIG_HOME:-${HOME}/.config/nyiakeeper/config}" val
    if [[ "$a" =~ ^[a-z][a-z0-9]{1,15}$ ]] && val=$(_source_config_key "$config_home/$a.conf" NYIA_SCREEN_MODEL); then
        printf '%s\t%s\n' "$val" "global+$a"
        return 0
    fi
    printf '\t%s\n' default
}

# nyia_screen_model_project_notice <project> <assistant...> — ONE notice on stderr when a project file
# names screen_model (a project+<assistant> file of the launch, the private, the project or the shared
# nyia.conf). The value is never printed. 0 always.
nyia_screen_model_project_notice() {
    local project="${1-}" a f val
    shift || true
    [[ -n "$project" ]] || return 0
    local -a files=()
    for a in "$@"; do files+=("$project/.nyiakeeper/$a.conf"); done
    files+=("$project/.nyiakeeper/private/config/nyia.conf" "$project/.nyiakeeper/nyia.conf" \
            "$project/.nyiakeeper/shared/config/nyia.conf")
    for f in "${files[@]}"; do
        [[ -n "${_NYIA_PT_TEXT[$f]+x}" || -f "$f" ]] || continue
        if val=$(parse_config_file "$f" NYIA_SCREEN_MODEL 2>/dev/null) && [[ -n "$val" ]]; then
            echo "Nyia Keeper: screen_model in a project file ($(nyia_show_config_text "${f#"$project"/}")) is ignored: only the global config of each assistant chooses the model of its screens." >&2
            return 0
        fi
    done
    return 0
}

# === ROLE (Plan 436) ===

# nyia_role_value_ok <name> — the role name rule (R8): ^[a-z][a-z0-9-]{0,31}$ on bytes. LC_ALL=C: under a
# UTF-8 collating locale [a-z] also matches accented letters. The launcher holds the same rule
# (bin/common-functions.sh nyia_role_name_ok): this library also loads without the launcher; one test runs
# a shared sample table through both.
nyia_role_value_ok() {
    local -x LC_ALL=C
    [[ "${1-}" =~ ^[a-z][a-z0-9-]{0,31}$ ]]
}

# nyia_resolve_role_config [project_path] — print "name<TAB>source" of the CONFIGURED role: the project's
# .nyiakeeper/nyia.conf (untrusted: safe parsed, read no-follow), then the global nyia.conf; "" with the
# source "default" when neither names one. The name is RAW: the caller checks it (nyia_role_value_ok).
# --role, the lookup of the role file and its checks belong to the launcher (nyia_role_resolve).
nyia_resolve_role_config() {
    _resolve_launch_key "NYIA_ROLE" "${1:-}"
}

# === FLAVOR (Plan 437) ===

# _resolve_launch_key <KEY> [project_path] — print "value<TAB>source" for a launch key (role, flavor) from
# three files, first non-empty wins (R1, R2): project-global (.nyiakeeper/nyia.conf), project-shared
# (.nyiakeeper/shared/config/nyia.conf, committed), global (user-controlled). "" with source "default" when
# none sets it. Never the private config file, <assistant>.conf or the environment. The two project files are
# untrusted: safe parser, no link followed (a link skips that tier). The value is RAW: the caller checks it,
# and an invalid winning value is NOT skipped for a lower tier. No trust record: both keys are NEUTRAL in
# the Plan 388 model (nyia_pt_entry has no entry for them).
_resolve_launch_key() {
    local key="$1" project_path="${2:-}" value="" source_label="" val f label
    local config_home="${NYIA_CONFIG_HOME:-${HOME}/.config/nyiakeeper/config}"
    case "$key" in NYIA_ROLE|NYIA_FLAVOR) ;; *) return 1 ;; esac

    if [[ -n "$project_path" ]]; then
        for label in project-global project-shared; do
            case "$label" in
                project-global) f="$project_path/.nyiakeeper/nyia.conf" ;;
                project-shared) f="$project_path/.nyiakeeper/shared/config/nyia.conf" ;;
            esac
            [[ -n "${_NYIA_PT_TEXT[$f]+x}" || -f "$f" ]] || continue
            val=$(parse_config_file "$f" "$key") && [[ -n "$val" ]] && {
                value="$val"; source_label="$label"; break
            }
            # The safe parser DROPS a line whose value holds $( ` or ${. That must not hand the choice to
            # the next file, for the flavor and for the role: the winning file named something, and it is
            # not usable. The placeholder fails both name rules, so every caller treats it as invalid.
            if _nyia_launch_key_unsafe_line "$f" "$key"; then
                value="(unsafe value)"; source_label="$label"; break
            fi
        done
    fi
    if [[ -z "$value" && -f "$config_home/nyia.conf" ]]; then
        val=$(_source_config_key "$config_home/nyia.conf" "$key") && [[ -n "$val" ]] && {
            value="$val"; source_label="global"
        }
    fi
    [[ -n "$value" ]] || source_label="default"
    printf '%s\t%s\n' "$value" "$source_label"
}

# _nyia_launch_key_view_source <label> — the source name `nyia config view` shows for a launch key. The
# shared tier gets the name the launch lines use (R15); the older labels stay as they were.
_nyia_launch_key_view_source() {
    if [[ "${1-}" == project-shared ]]; then printf '%s' "project shared config"; else printf '%s' "${1-}"; fi
}

# _nyia_launch_key_unsafe_line <file> <key> — 0 when the (project) file has a KEY= line whose value the safe
# parser refuses (command substitution, backtick, ${). Same read as the parser: the gate's bytes, else the
# no-follow reader.
_nyia_launch_key_unsafe_line() {
    local f="$1" key="$2" text line
    if [[ -n "${_NYIA_PT_TEXT[$f]+x}" ]]; then text="${_NYIA_PT_TEXT[$f]}"; else text="$(nyia_safe_read_project_conf "$f" 2>/dev/null)" || return 1; fi
    while IFS= read -r line || [[ -n "$line" ]]; do
        line="${line#"${line%%[![:space:]]*}"}"
        [[ "$line" == "$key="* ]] || continue
        [[ "${line#*=}" =~ \$\(|\`|\$\{ ]] && return 0
    done <<<"$text"
    return 1
}

# nyia_flavor_names — the flavors of lib/flavors.list on one line, for messages. Empty when no list.
nyia_flavor_names() {
    local f names="" n
    f="$(dirname "${BASH_SOURCE[0]}")/flavors.list"
    [[ -f "$f" ]] || return 0
    while IFS='|' read -r n _; do
        [[ -n "$n" ]] && names+="${names:+, }$n"
    done < "$f"
    printf '%s' "$names"
}

# nyia_flavor_value_ok <value> — what --flavor accepts (validate_flavor, lib/cli-parser.sh), checked WITHOUT
# the parser library and without printing: the shape first, because a value read from a project file is
# untrusted text and the list lookup puts it into a grep pattern. LC_ALL=C: under a UTF-8 collating locale
# [a-z] also matches accented letters. Names: lib/flavors.list, `custom`, or <listed flavor>-custom. With no
# list file (dev fallback) any shape-valid name is accepted, as validate_flavor does.
nyia_flavor_value_ok() {
    local -x LC_ALL=C
    local v="${1-}" base list
    [[ "$v" =~ ^[a-z0-9][a-z0-9-]{0,63}$ ]] || return 1
    list="$(dirname "${BASH_SOURCE[0]}")/flavors.list"
    [[ -f "$list" ]] || return 0
    [[ "$v" == custom ]] && return 0
    grep -q -- "^${v}|" "$list" && return 0
    [[ "$v" == *-custom ]] || return 1
    base="${v%-custom}"
    grep -q -- "^${base}|" "$list"
}

# nyia_resolve_flavor_config [project_path] — print "name<TAB>source" of the CONFIGURED flavor (same tiers as
# the role). The name is RAW: the caller checks it with nyia_flavor_value_ok.
nyia_resolve_flavor_config() {
    _resolve_launch_key "NYIA_FLAVOR" "${1:-}"
}

# Simple resolver for NYIA_TEAM_DIR (global-only — team dir is a user preference, not per-project)
_resolve_team_dir_config() {
    local dir=""
    local source_label=""
    local config_home="${NYIA_CONFIG_HOME:-${HOME}/.config/nyiakeeper/config}"

    # Only global config (team dir is a user-level setting, not project-level)
    local f="$config_home/nyia.conf"
    if [[ -f "$f" ]]; then
        local val
        val=$(_source_config_key "$f" "NYIA_TEAM_DIR") && {
            [[ -n "$val" ]] && dir="$val" && source_label="global"
        }
    fi

    if [[ -z "$dir" ]]; then
        dir="$NYIA_DEFAULT_TEAM_DIR"
        source_label="default"
    fi

    printf '%s\t%s\n' "$dir" "$source_label"
}


# The "Team Directory" section of `nyia status`, shared by the dev and the installed dispatcher.
nyia_show_team_status() {
    local team_result
    team_result=$(_resolve_team_dir_config)
    local team_path="${team_result%%$'\t'*}"
    echo "Team Directory:"
    if [[ -n "$team_path" ]]; then
        echo "  Path: $team_path"
        if [[ -d "$team_path" ]]; then
            local skill_count=0 agent_count=0 prompt_count=0
            [[ -d "$team_path/skills" ]] && skill_count=$(find "$team_path/skills" -mindepth 1 -maxdepth 1 -type d 2>/dev/null | wc -l)
            [[ -d "$team_path/agents" ]] && agent_count=$(find "$team_path/agents" -mindepth 1 -maxdepth 1 -type f ! -name '.*' 2>/dev/null | wc -l)
            [[ -d "$team_path/prompts" ]] && prompt_count=$(find "$team_path/prompts" -mindepth 1 -maxdepth 1 -type f ! -name '.*' 2>/dev/null | wc -l)
            echo "  Status: Available"
            echo "  Skills: $skill_count, Agents: $agent_count, Prompts: $prompt_count"
        else
            echo "  Status: Directory not found"
        fi
    else
        echo "  Not configured (use: nyia config global team_dir=/path/to/shared)"
    fi
    echo ""
}

# Unified resolver for NYIA_WORKSPACE_SYNC
# Precedence: workspace.conf directive > global config > default (false)
# Used by both runtime behavior AND `nyia config view` to ensure they agree.
# Arguments:
#   $1 - project path (optional — needed to read workspace.conf directive)
_resolve_workspace_sync_config() {
    local project_path="${1:-}"
    local sync=""
    local source_label=""
    local config_home="${NYIA_CONFIG_HOME:-${HOME}/.config/nyiakeeper/config}"

    # Level 1: workspace.conf directive (closest to code wins). Plan 376: one parser, one safe read.
    if [[ -z "$sync" && -n "$project_path" ]]; then
        declare -f parse_workspace_sync_directive >/dev/null 2>&1 \
            || source "$(dirname "${BASH_SOURCE[0]}")/workspace.sh" 2>/dev/null || true
        if declare -f parse_workspace_sync_directive >/dev/null 2>&1; then
            sync="$(parse_workspace_sync_directive "$project_path")"
            [[ -z "$sync" ]] || source_label="workspace.conf"
        fi
    fi

    # Level 2: Global config
    if [[ -z "$sync" ]]; then
        local f="$config_home/nyia.conf"
        if [[ -f "$f" ]]; then
            local val
            val=$(_source_config_key "$f" "NYIA_WORKSPACE_SYNC") && {
                [[ -n "$val" ]] && sync="$val" && source_label="global"
            }
        fi
    fi

    # Level 3: Default
    if [[ -z "$sync" ]]; then
        sync="$NYIA_DEFAULT_WORKSPACE_SYNC"
        source_label="default"
    fi

    # Validate
    case "$sync" in
        true|false) ;;
        *)
            echo "Warning: Invalid workspace_sync '$(nyia_show_config_text "$sync")' from $(nyia_show_config_text "$source_label"), falling back to false" >&2
            sync="false"
            source_label="default(fallback)"
            ;;
    esac

    printf '%s\t%s\n' "$sync" "$source_label"
}

# nyia_global_hide_footprint_value — the (ignored) hide_footprint value in the GLOBAL nyia.conf, or nothing.
# Plan 452 R10: the key is per project only, so this is read for the warning and `nyia config view` alone.
nyia_global_hide_footprint_value() {
    local f="${NYIA_CONFIG_HOME:-${HOME}/.config/nyiakeeper/config}/nyia.conf"
    [[ -f "$f" ]] || return 0
    _source_config_key "$f" "NYIA_HIDE_FOOTPRINT" 2>/dev/null || true
}

# Unified resolver for whatsup config keys (Plan 258)
# Precedence: project .nyiakeeper/nyia.conf (safe parsed) > global config > default.
# Used by /nyia-kickoff and /nyia-checkpoint hooks and by `nyia config view`.
# Arguments:
#   $1 - internal key name (NYIA_WHATSUP_ENABLED | NYIA_WHATSUP_AUTO_READ)
#   $2 - default value to fall back to
#   $3 - project path (optional — needed to read project config)
_resolve_whatsup_config() {
    local key="$1"
    local default_value="$2"
    local project_path="${3:-}"
    local value=""
    local source_label=""
    local config_home="${NYIA_CONFIG_HOME:-${HOME}/.config/nyiakeeper/config}"

    # Level 1: Project global config (untrusted — safe parsed). Plan 388: a widening value (egress off, an
    # older cutoff) needs the host's approval, else the baseline (levels 2-3) applies.
    local _wc_refused=false
    if [[ -z "$value" && -n "$project_path" ]]; then
        local f="$project_path/.nyiakeeper/nyia.conf"
        if [[ -n "${_NYIA_PT_TEXT[$f]+x}" || -f "$f" ]]; then
            local val
            val=$(parse_config_file "$f" "$key") && [[ -n "$val" ]] && {
                if _project_value_allowed "$key" "$val" "$f" "$project_path"; then
                    value="$val"; source_label="project-global"
                else
                    _wc_refused=true
                fi
            }
        fi
    fi

    # Level 2: Global config (user-controlled — source OK). Plan 452 R10: hide_footprint is per project
    # only; a value in the global file is ignored here (the launch says so once: nyia_warn_global_hide_footprint).
    if [[ -z "$value" && "$key" != "NYIA_HIDE_FOOTPRINT" ]]; then
        local f="$config_home/nyia.conf"
        if [[ -f "$f" ]]; then
            local val
            val=$(_source_config_key "$f" "$key") && {
                [[ -n "$val" ]] && value="$val" && source_label="global"
            }
        fi
    fi

    # Level 3: Default
    if [[ -z "$value" ]]; then
        value="$default_value"
        source_label="default"
    fi
    [[ "$_wc_refused" == true ]] && source_label="$source_label (project value not approved)"

    printf '%s\t%s\n' "$value" "$source_label"
}

# _resolve_language_config <NYIA_LANGUAGE|NYIA_DOCS_LANGUAGE> [project_path] — Plan 406 R7.
# Prints "value<TAB>source". Precedence: project-private > project (.nyiakeeper/nyia.conf) > project-shared
# (the committed team file) > global > default. No team-source tier (Plan 328a). The three project files
# are untrusted: safe parser, no-follow read (Plan 376). An empty value is unset. The value is RAW: callers
# validate it with nyia_language_canonical (an invalid winning tier is not skipped to a lower tier).
# NYIA_DOCS_LANGUAGE unset everywhere follows the effective NYIA_LANGUAGE, with source "language".
# Kept apart from _resolve_whatsup_config: adding the shared tier there would change 6 other keys.
_resolve_language_config() {
    local key="$1" project_path="${2:-}" value="" source_label="" val f label
    local config_home="${NYIA_CONFIG_HOME:-${HOME}/.config/nyiakeeper/config}"
    case "$key" in NYIA_LANGUAGE|NYIA_DOCS_LANGUAGE) ;; *) return 1 ;; esac

    if [[ -n "$project_path" ]]; then
        for label in project-private project-global project-shared; do
            case "$label" in
                project-private) f="$project_path/.nyiakeeper/private/config/nyia.conf" ;;
                project-global)  f="$project_path/.nyiakeeper/nyia.conf" ;;
                project-shared)  f="$project_path/.nyiakeeper/shared/config/nyia.conf" ;;
            esac
            [[ -f "$f" ]] || continue
            val=$(parse_config_file "$f" "$key") && [[ -n "$val" ]] && {
                value="$val"; source_label="$label"; break
            }
        done
    fi

    if [[ -z "$value" && -f "$config_home/nyia.conf" ]]; then
        val=$(_source_config_key "$config_home/nyia.conf" "$key") && [[ -n "$val" ]] && {
            value="$val"; source_label="global"
        }
    fi

    if [[ -z "$value" ]]; then
        if [[ "$key" == "NYIA_DOCS_LANGUAGE" ]]; then
            local r; r=$(_resolve_language_config NYIA_LANGUAGE "$project_path")
            value="${r%%	*}"; source_label="language"
        else
            value="$NYIA_DEFAULT_LANGUAGE"; source_label="default"
        fi
    fi
    printf '%s\t%s\n' "$value" "$source_label"
}

# === LOG LEVEL (Plan 453) ===

# _nyia_log_project_file_ok <file> <project> — 0 when the trust gate accepts this project file. The launcher's
# gate (nyia_pt_gate_settings) left its verdict in _NYIA_PT_STATE: "refused" = skip. With no gate in this
# process (`nyia config list`) the SAME verdict is computed now, never asked: a file whose read is refused
# (a link, a second hard link, oversized) or whose widening values are not approved is skipped, so the
# list and the launcher agree on which tier applies.
_nyia_log_project_file_ok() {
    local f="$1" project="$2" state="${_NYIA_PT_STATE[$1]:-}" rel text name w
    local -a as=()
    if [[ -z "$state" ]]; then
        declare -f _nyia_pt_read >/dev/null 2>&1 || return 1       # no trust library: fail closed (skip)
        _nyia_pt_read "$f" || return 1
        text="$REPLY"
        rel="${f#"$project"/}"
        name="$(_nyia_pt_name cfg "$rel")" || return 1
        read -ra as <<< "$NYIA_PT_ASSISTANTS"
        w="$(nyia_pt_settings_w "$project" "$rel" "$text" "${as[@]}")"
        _nyia_pt_verify "$project" "$name" "$text" "$w"
        state="$REPLY"
    fi
    [[ "$state" != "refused" && "$state" != "unapproved" ]]
}

# _resolve_log_level_config [project_path] — print "value<TAB>source". Tiers, highest first: NYIA_DEBUG=true
# or a non-empty NYIA_LOG_LEVEL (the launcher's stage A, via _nyia_log_env_level: an invalid env value is
# FINAL and reads critical), then project-private, project-global, global, default critical. The project
# SHARED file is NEVER read (R4): it is committed, and a teammate or a repo could lower the level and bury
# your warnings. A project file the trust gate rejected (read refused, or state refused) is skipped, and the
# next lower tier applies. Both project files go through the safe parser (the bytes the gate verified when
# it ran). An invalid winning tier is final: critical, source "<tier> (invalid value)", never the value.
_resolve_log_level_config() {
    local project_path="${1:-}" r f label val
    local config_home="${NYIA_CONFIG_HOME:-${HOME}/.config/nyiakeeper/config}"
    r="$(_nyia_log_env_level)"
    if [[ -n "$r" ]]; then
        printf '%s\n' "$r"
        return 0
    fi
    if [[ -n "$project_path" ]]; then
        for label in project-private project-global; do
            case "$label" in
                project-private) f="$project_path/.nyiakeeper/private/config/nyia.conf" ;;
                project-global)  f="$project_path/.nyiakeeper/nyia.conf" ;;
            esac
            [[ -n "${_NYIA_PT_TEXT[$f]+x}" || -f "$f" ]] || continue
            _nyia_log_project_file_ok "$f" "$project_path" || continue
            val="$(parse_config_file "$f" NYIA_LOG_LEVEL 2>/dev/null)" || continue
            [[ -n "$val" ]] || continue
            if validate_log_level "$val"; then
                printf '%s\t%s\n' "$val" "$label"
            else
                printf 'critical\t%s (invalid value)\n' "$label"
            fi
            return 0
        done
    fi
    if [[ -f "$config_home/nyia.conf" ]]; then
        val="$(_source_config_key "$config_home/nyia.conf" NYIA_LOG_LEVEL 2>/dev/null)" || val=""
        if [[ -n "$val" ]]; then
            if validate_log_level "$val"; then
                printf '%s\t%s\n' "$val" global
            else
                printf 'critical\tglobal (invalid value)\n'
            fi
            return 0
        fi
    fi
    printf '%s\t%s\n' "$NYIA_DEFAULT_LOG_LEVEL" default
}

# nyia_log_resolve_stage_b <project_path> — stage B of the launcher's resolution (Plan 453 Approach 2).
# Runs AFTER the project trust gate and only when stage A selected nothing (NYIA_LOG_LEVEL_EFFECTIVE is
# unset): walks the config tiers once, sets the UNEXPORTED NYIA_LOG_LEVEL_EFFECTIVE, and prints the ONE
# invalid-value warning when the winning tier is invalid. Never changes a decision, only what is printed.
nyia_log_resolve_stage_b() {
    [[ -z "${NYIA_LOG_LEVEL_EFFECTIVE+x}" ]] || return 0
    local r
    r="$(_resolve_log_level_config "${1:-}")"
    NYIA_LOG_LEVEL_EFFECTIVE="${r%%	*}"
    if [[ "$r" == *"(invalid value)" ]]; then
        nyia_log_critical "$_NYIA_LOG_INVALID_TEXT"
    fi
    return 0
}

# === AUTOREVIEW BOUNDS (Plan 398) ===
# The skill reads only the env the host exports at launch (R2): a container can write the project files,
# so it never reads a config file itself. Project config can only NARROW (R3): fewer rounds, an earlier
# opinion. Turning the opinion off is a global-only choice: arbitration (R4 b) needs the opinion, and
# enabling it again from a project would be a relaxation. Launch never fails on a bad value: it warns.

# nyia_autoreview_value_ok <rounds|after> <value> — 0 when VALUE is one allowed digit. A glob over a
# spelled-out set under LC_ALL=C: no ranges (they collate under UTF-8), no arithmetic on input (08, 1e3,
# -1, $(id) and huge numbers are simply not in the set).
nyia_autoreview_value_ok() {
    local -x LC_ALL=C
    case "$1:${2-}" in
        rounds:[2345678]|after:[02345678]) return 0 ;;
    esac
    return 1
}

# _nyia_ar_files <key> <project_path> — print "global<TAB>project" raw values ("" = unset). The global file
# is the user's own (sourced, as everywhere); the project file goes through the safe parser.
_nyia_ar_files() {
    local key="$1" p="${2:-}" g="" v=""
    local config_home="${NYIA_CONFIG_HOME:-${HOME}/.config/nyiakeeper/config}"
    g="$(_source_config_key "$config_home/nyia.conf" "$key" 2>/dev/null)" || g=""
    if [[ -n "$p" ]]; then
        v="$(parse_config_file "$p/.nyiakeeper/nyia.conf" "$key" 2>/dev/null)" || v=""
    fi
    printf '%s\t%s\n' "$g" "$v"
}

# _nyia_ar_warn <text> — one launch warning. Fixed text only: a value from a project file never reaches
# the terminal (it could carry escape sequences).
_nyia_ar_warn() { echo "Warning: autoreview: $1" >&2; }

# _nyia_ar_rounds <global> <project> — print "N<TAB>source".
_nyia_ar_rounds() {
    local g="$1" p="$2" n="$NYIA_DEFAULT_AUTOREVIEW_MAX_ROUNDS" s="default"
    if [[ -n "$g" ]]; then
        if nyia_autoreview_value_ok rounds "$g"; then n="$g"; s="global"
        else _nyia_ar_warn "autoreview_max_rounds in the global config is not 2 to 8; using $n"; fi
    fi
    if [[ -n "$p" ]]; then
        if ! nyia_autoreview_value_ok rounds "$p"; then
            _nyia_ar_warn "autoreview_max_rounds in the project config is not 2 to 8; ignored"
        elif (( p < n )); then n="$p"; s="project-global"
        elif (( p > n )); then
            _nyia_ar_warn "autoreview_max_rounds in the project config is higher than $n; a project can only lower it"
        fi
    fi
    printf '%s\t%s\n' "$n" "$s"
}

# _nyia_ar_after <N> <global> <project> — print "after<TAB>source" (0 = off).
_nyia_ar_after() {
    local n="$1" g="$2" p="$3" a="$1" s="max rounds"
    if [[ -n "$g" ]]; then
        if nyia_autoreview_value_ok after "$g"; then a="$g"; s="global"
        else _nyia_ar_warn "autoreview_second_opinion_after in the global config is not 0 or 2 to 8; ignored"; fi
    fi
    if [[ -n "$p" ]]; then
        if ! nyia_autoreview_value_ok after "$p"; then
            _nyia_ar_warn "autoreview_second_opinion_after in the project config is not 0 or 2 to 8; ignored"
        elif [[ "$p" == 0 ]]; then _nyia_ar_warn "a project cannot turn the second opinion off (global only); ignored"
        elif [[ "$a" == 0 ]]; then _nyia_ar_warn "the second opinion is off globally; the project value is ignored"
        elif (( p < a )); then a="$p"; s="project-global"
        elif (( p > a )); then _nyia_ar_warn "autoreview_second_opinion_after in the project config is later than $a; a project can only ask earlier"
        fi
    fi
    if [[ "$a" != 0 ]] && (( a > n )); then a="$n"; s="max rounds"; fi
    printf '%s\t%s\n' "$a" "$s"
}

# nyia_resolve_autoreview [project_path] — print "N<TAB>after<TAB>N-source<TAB>after-source". Both values
# are always valid (2..8, and 0 or 2..N): the launch exports them as they are.
nyia_resolve_autoreview() {
    local p="${1:-}" fr fa r a
    fr="$(_nyia_ar_files NYIA_AUTOREVIEW_MAX_ROUNDS "$p")"
    fa="$(_nyia_ar_files NYIA_AUTOREVIEW_SECOND_OPINION_AFTER "$p")"
    r="$(_nyia_ar_rounds "${fr%%	*}" "${fr#*	}")"
    a="$(_nyia_ar_after "${r%%	*}" "${fa%%	*}" "${fa#*	}")"
    printf '%s\t%s\t%s\t%s\n' "${r%%	*}" "${a%%	*}" "${r#*	}" "${a#*	}"
}

# nyia_autoreview_env_args <project_path> — append both values to the caller's docker_env_args (dynamic
# scope; call it directly, never through `run`). The shape is checked again before the argv: a resolver
# bug must not put anything else on the docker command line.
nyia_autoreview_env_args() {
    local -x LC_ALL=C
    local r; r="$(nyia_resolve_autoreview "${1:-}")"
    local n="${r%%	*}" rest="${r#*	}"; local a="${rest%%	*}"
    nyia_autoreview_value_ok rounds "$n" && nyia_autoreview_value_ok after "$a" || return 0
    docker_env_args+=(-e "NYIA_AUTOREVIEW_MAX_ROUNDS=$n" -e "NYIA_AUTOREVIEW_SECOND_OPINION_AFTER=$a")
}

# Resolver for NYIA_RAG_MODEL (same 9-level pattern as command_mode)
_resolve_rag_model() {
    local assistant_name="${1:-}"
    local project_path="${2:-}"
    local model=""
    local source_label=""
    local config_home="${NYIA_CONFIG_HOME:-${HOME}/.config/nyiakeeper/config}"

    # Level 2: Project + assistant
    if [[ -z "$model" && -n "$assistant_name" && -n "$project_path" ]]; then
        local f="$project_path/.nyiakeeper/${assistant_name}.conf"
        if [[ -f "$f" ]]; then
            local val
            val=$(parse_config_file "$f" "NYIA_RAG_MODEL") && {
                [[ -n "$val" ]] && model="$val" && source_label="project+${assistant_name}"
            }
        fi
    fi

    # Level 3: Project private config
    if [[ -z "$model" && -n "$project_path" ]]; then
        local f="$project_path/.nyiakeeper/private/config/nyia.conf"
        if [[ -f "$f" ]]; then
            local val
            val=$(parse_config_file "$f" "NYIA_RAG_MODEL") && {
                [[ -n "$val" ]] && model="$val" && source_label="project-private"
            }
        fi
    fi

    # Level 4: Project global
    if [[ -z "$model" && -n "$project_path" ]]; then
        local f="$project_path/.nyiakeeper/nyia.conf"
        if [[ -f "$f" ]]; then
            local val
            val=$(parse_config_file "$f" "NYIA_RAG_MODEL") && {
                [[ -n "$val" ]] && model="$val" && source_label="project-global"
            }
        fi
    fi

    # Level 5: Project shared config
    if [[ -z "$model" && -n "$project_path" ]]; then
        local f="$project_path/.nyiakeeper/shared/config/nyia.conf"
        if [[ -f "$f" ]]; then
            local val
            val=$(parse_config_file "$f" "NYIA_RAG_MODEL") && {
                [[ -n "$val" ]] && model="$val" && source_label="project-shared"
            }
        fi
    fi

    # Level 6: Global + assistant
    if [[ -z "$model" && -n "$assistant_name" ]]; then
        local f="$config_home/${assistant_name}.conf"
        if [[ -f "$f" ]]; then
            local val
            val=$(_source_config_key "$f" "NYIA_RAG_MODEL") && {
                [[ -n "$val" ]] && model="$val" && source_label="global+${assistant_name}"
            }
        fi
    fi

    # Level 7: Global
    if [[ -z "$model" ]]; then
        local f="$config_home/nyia.conf"
        if [[ -f "$f" ]]; then
            local val
            val=$(_source_config_key "$f" "NYIA_RAG_MODEL") && {
                [[ -n "$val" ]] && model="$val" && source_label="global"
            }
        fi
    fi

    # (Team config tier removed — Plan 328a: a shared team source must never
    # silently set the RAG model. team_dir carries skills/agents/prompts only.)

    # Level 9: Default
    if [[ -z "$model" ]]; then
        model="$NYIA_DEFAULT_RAG_MODEL"
        source_label="default"
    fi

    printf '%s\t%s\n' "$model" "$source_label"
}
