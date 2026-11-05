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
        *) return 0 ;;
    esac
}

# _nyia_config_view_line <value> <source> — one `nyia config view` value, both parts escaped (Plan 410).
_nyia_config_view_line() {
    echo "$(nyia_show_config_text "$1") (source: $(nyia_show_config_text "$2"))"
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
    "NYIA_LANGUAGE"
    "NYIA_DOCS_LANGUAGE"
)

# === VALID VALUES ===
readonly NYIA_VALID_COMMAND_MODES=("safe" "full")
readonly NYIA_DEFAULT_COMMAND_MODE="safe"
readonly NYIA_DEFAULT_RAG_MODEL="nomic-embed-text"
readonly NYIA_DEFAULT_TEAM_DIR=""
readonly NYIA_DEFAULT_WORKSPACE_SYNC="false"
readonly NYIA_DEFAULT_WHATSUP_ENABLED="false"
readonly NYIA_DEFAULT_WHATSUP_AUTO_READ="never"
readonly NYIA_DEFAULT_AUTO_BRANCH="false"
readonly NYIA_DEFAULT_GIT_HISTORY_CUTOFF=""
readonly NYIA_VALID_NETWORK_EGRESS_POLICIES=("off" "restrict-local")
readonly NYIA_DEFAULT_NETWORK_EGRESS_POLICY="off"
# Plan 356: keep Nyia's footprint out of the repository. An ENUM rather than a boolean because the rule
# SET differs per mode — `local` writes the repo's own .git/info/exclude, `global` writes the user's
# global excludes file (which also covers a fresh clone where Nyia never ran) — and because
# "hide_footprint=false" would read as a double negative.
readonly NYIA_VALID_HIDE_FOOTPRINTS=("off" "local" "global")
readonly NYIA_DEFAULT_HIDE_FOOTPRINT="off"
readonly NYIA_DEFAULT_AUTH_PROFILE="default"
# Plan 394: Unicode emojis in chat replies. ASCII emoticons are always allowed.
readonly NYIA_VALID_OUTPUT_EMOJIS=("off" "on")
readonly NYIA_DEFAULT_OUTPUT_EMOJI="off"
# Plan 406: reply language and the language of Nyia's own project files. docs_language has no default:
# unset, it follows the effective language. The value only SELECTS a row of this closed table; the prompt
# gets the row's fixed English name, never the value (project config is untrusted, Plan 394 R6).
readonly NYIA_DEFAULT_LANGUAGE="en"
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
        language) echo "NYIA_LANGUAGE" ;;
        docs_language) echo "NYIA_DOCS_LANGUAGE" ;;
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
        NYIA_LANGUAGE) echo "NYIA_LANGUAGE" ;;
        NYIA_DOCS_LANGUAGE) echo "NYIA_DOCS_LANGUAGE" ;;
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
            # Any non-empty string is valid (directory path)
            if [[ -z "$value" ]]; then
                echo "Error: team_dir cannot be empty. Use 'nyia config global team_dir=' to unset." >&2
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
                off|local|global) ;;
                *)
                    echo "Error: Invalid hide_footprint value '$(nyia_show_config_text "$value")'. Valid values: off, local, global" >&2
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
        NYIA_LANGUAGE|NYIA_DOCS_LANGUAGE)
            # The write path stores the canonical spelling (nyia_language_canonical), not the input.
            if ! nyia_language_canonical "$value" >/dev/null; then
                echo "Error: Invalid $(nyia_show_config_text "$key") value. Use a language code such as en, fr, de, es, it, pt, pt-BR, nl, ja, zh-Hans." >&2
                echo "Run 'nyia config --help' for the list." >&2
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

# Convenience: resolve and export the effective network egress policy (Plan 280a).
# Sets NYIA_EFFECTIVE_EGRESS_POLICY (off|restrict-local) for the launch path to read.
# Must be called directly (not in a subshell) for the export to persist.
resolve_and_export_egress_policy() {
    local assistant_name="${1:-}"
    local project_path="${2:-}"
    local policy
    policy=$(resolve_config_value_raw "NYIA_NETWORK_EGRESS_POLICY" "$assistant_name" "$project_path")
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
        vibe)
            echo "Info: full mode requested but Vibe auto-approve profile not available; using assistant defaults" >&2
            ;;
        *)
            echo "Warning: Unknown assistant '$(nyia_show_config_text "$assistant")' for mode mapping" >&2
            ;;
    esac
}

# nyia_codex_safe_mode_notice <assistant> <mode> [sysctl file] — Plan 400. Measured on Ubuntu 24.04:
# with this sysctl at 1, Codex's sandbox cannot start, so its plain commands fail. WHY only a message:
# Nyia never asks for a host config change, and turning the sandbox off also removes Codex's prompts.
nyia_codex_safe_mode_notice() {
    local assistant="$1" mode="$2" sysctl_file="${3:-/proc/sys/kernel/apparmor_restrict_unprivileged_userns}" value=""
    [[ "$assistant" == "codex" && "$mode" != "full" && -r "$sysctl_file" ]] || return 0
    IFS= read -r value < "$sysctl_file" || true
    [[ "$value" == "1" ]] || return 0
    cat >&2 <<'NOTICE'
Nyia Keeper: Codex's safe mode cannot run plain commands on this host.
  They fail with: bwrap: Failed to make / slave: Permission denied
  Cause: kernel.apparmor_restrict_unprivileged_userns=1 blocks Codex's own sandbox.
  A command that asks for more rights still prompts you, and runs outside the sandbox if you accept.
  To run commands with no prompts: --command-mode full. The Nyia container stays around the session.
NOTICE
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
        # Check if key already exists in file
        if grep -q "^${key}=" "$file_path" 2>/dev/null; then
            # Update existing key — use safe line-by-line rewrite (no sed -i portability issues)
            local temp_file
            temp_file="$(mktemp)"
            while IFS= read -r line || [[ -n "$line" ]]; do
                if [[ "$line" =~ ^${key}= ]]; then
                    echo "${key}=\"${value}\""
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
            ;;
        NYIA_OUTPUT_EMOJI)
            local result
            result=$(_resolve_whatsup_config "NYIA_OUTPUT_EMOJI" "$NYIA_DEFAULT_OUTPUT_EMOJI" "$project_path")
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
        NYIA_AUTH_PROFILE)
            # GLOBAL-only (no project_path) — a committed project conf must not redirect creds.
            local result
            result=$(_resolve_whatsup_config "NYIA_AUTH_PROFILE" "$NYIA_DEFAULT_AUTH_PROFILE" "")
            local val="${result%%	*}"
            local src="${result#*	}"
            _nyia_config_view_line "$val" "$src"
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
        NYIA_OUTPUT_EMOJI)
            local r
            r=$(_resolve_whatsup_config "NYIA_OUTPUT_EMOJI" "$NYIA_DEFAULT_OUTPUT_EMOJI" "$project_path")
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

    # Level 2: Global config (user-controlled — source OK)
    if [[ -z "$value" ]]; then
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
