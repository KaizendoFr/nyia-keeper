#!/usr/bin/env bash
# SPDX-License-Identifier: AGPL-3.0-or-later OR Proprietary
# Copyright (c) 2024 Nyia Keeper Contributors
# Input validation functions for security
# Prevents command injection and directory traversal attacks

# Source shared functions for error reporting
if ! declare -f print_error >/dev/null 2>&1; then
    source "$(dirname "${BASH_SOURCE[0]}")/../bin/common/shared.sh" 2>/dev/null || {
        # Fallback if shared.sh not available
        print_error() { echo "ERROR: $*" >&2; }
        print_info() { echo "INFO: $*" >&2; }
    }
fi

# Validate branch names (prevent command injection)
validate_branch_name() {
    local branch="$1"
    
    # Empty branch name
    if [[ -z "$branch" ]]; then
        print_error "Branch name cannot be empty"
        return 1
    fi
    
    # Allow: letters, numbers, slash, dash, underscore, dot
    # Block: semicolons, pipes, backticks, spaces, etc.
    if [[ "$branch" =~ ^[a-zA-Z0-9._/-]+$ ]]; then
        return 0
    else
        print_error "Invalid branch name: '$branch'"
        print_info "Branch names can only contain: a-z A-Z 0-9 . / _ -"
        print_info "Blocked characters: ; | \` & $ ( ) < > space"
        return 1
    fi
}

# _iv_escape <text> — REPLY = <text> safe for a terminal. A thin wrapper (Plan 415 R6): nyia_escape_text
# (exclusions-cache-utils.sh, same dir in both layouts) when it can be loaded, else the fixed marker of
# nyia_show_config_text. No private byte loop: one escaper, one set of rules.
_iv_escape() {
    if ! declare -f nyia_escape_text >/dev/null 2>&1; then
        local _iv_f; _iv_f="$(dirname "${BASH_SOURCE[0]}")/exclusions-cache-utils.sh"
        [[ -f "$_iv_f" ]] && source "$_iv_f" >/dev/null 2>&1
    fi
    if declare -f nyia_escape_text >/dev/null 2>&1 && nyia_escape_text "$1" && [[ -n "$REPLY" || -z "$1" ]]; then
        return 0
    fi
    REPLY='(unprintable value)'
}

# _iv_has_ctrl <text> — 0 when <text> holds a byte < 0x20 or 0x7f. LC_ALL=C: a byte range, never a
# collation range (a UTF-8 locale would match letters too, or miss bytes).
_iv_has_ctrl() {
    local -x LC_ALL=C
    [[ "$1" == *[$'\001'-$'\037'$'\177']* ]]
}

# validate_host_dir_arg <value> — the --path value of nyia, nyia-<assistant>, the runtime nyia and
# `nyia workspace` (Plan 412). The value is a HOST directory: absolute or relative, `..` allowed (the
# canonical form removes it). Refused, one message each on stderr (value escaped): empty, starting with
# `-` (an option taken for a path), a control byte, missing, not a directory, not readable+searchable,
# not canonicalisable, or a canonical form holding a control byte (a clean link to a dirty name).
# Success: stdout = the canonical path, nothing else (no newline); callers use it, never the raw value.
# The home / Nyia-home refusal is NOT here: it stays at launch and in workspace, on this canonical path.
validate_host_dir_arg() {
    local raw="${1-}" canon REPLY
    if [[ -z "$raw" ]]; then
        print_error "Invalid or unsafe path: --path needs a directory"
        return 1
    fi
    _iv_escape "$raw"
    if [[ "$raw" == -* ]]; then
        print_error "Invalid or unsafe path '$REPLY': looks like an option, not a directory (use ./$REPLY)"
        return 1
    fi
    if _iv_has_ctrl "$raw"; then
        print_error "Invalid or unsafe path '$REPLY': contains a control character"
        return 1
    fi
    if [[ ! -e "$raw" ]]; then
        print_error "Invalid or unsafe path '$REPLY': does not exist"
        return 1
    fi
    if [[ ! -d "$raw" ]]; then
        print_error "Invalid or unsafe path '$REPLY': not a directory"
        return 1
    fi
    if [[ ! -r "$raw" || ! -x "$raw" ]]; then
        print_error "Invalid or unsafe path '$REPLY': not readable and searchable by you"
        return 1
    fi
    # The sentinel keeps a trailing newline of the name (a bare $(...) would drop it) and realpath's
    # failure status (`&&`).
    canon="$(realpath -- "$raw" 2>/dev/null && printf x)" || canon=""
    canon="${canon%x}"; canon="${canon%$'\n'}"
    if [[ "$canon" != /* ]]; then
        print_error "Invalid or unsafe path '$REPLY': cannot resolve its canonical path"
        return 1
    fi
    if _iv_has_ctrl "$canon"; then
        _iv_escape "$canon"
        print_error "Invalid or unsafe path: resolves to a name with a control character: '$REPLY'"
        return 1
    fi
    printf '%s' "$canon"
}

# Validate Docker image names (prevent registry attacks)
validate_image_name() {
    local image="$1"
    
    # Empty image name
    if [[ -z "$image" ]]; then
        print_error "Image name cannot be empty"
        return 1
    fi
    
    # Basic format validation: [registry/]name[:tag]
    # Allow: letters, numbers, dots, slashes, dashes, colons, underscores
    # Block: spaces, semicolons, pipes, backticks, parentheses
    if [[ "$image" =~ ^[a-zA-Z0-9._/-]+:[a-zA-Z0-9._-]+$ ]]; then
        # Has tag - check for dangerous patterns
        if [[ "$image" == *";"* || "$image" == *"|"* || "$image" == *"\`"* || "$image" == *" "* ]]; then
            print_error "Image name contains dangerous characters: '$image'"
            return 1
        fi
        return 0
    elif [[ "$image" =~ ^[a-zA-Z0-9._/-]+$ ]]; then
        # No tag specified - that's okay for local images
        if [[ "$image" == *";"* || "$image" == *"|"* || "$image" == *"\`"* || "$image" == *" "* ]]; then
            print_error "Image name contains dangerous characters: '$image'"
            return 1
        fi
        return 0
    else
        print_error "Invalid image name format: '$image'"
        print_info "Expected format: [registry/]name[:tag]"
        print_info "Example: nyiakeeper/claude:latest"
        return 1
    fi
}

# Validate agent persona names (prevent injection, enforce naming policy)
validate_agent_name() {
    local name="$1"

    # Empty name
    if [[ -z "$name" ]]; then
        print_error "Agent name cannot be empty"
        return 1
    fi

    # Length check (1-64 chars, aligned with Agent Skills spec)
    if [[ ${#name} -gt 64 ]]; then
        print_error "Agent name too long: '${name:0:20}...' (max 64 characters)"
        return 1
    fi

    # Allow: lowercase letters, numbers, hyphens (same as Agent Skills spec)
    # Must start and end with alphanumeric
    if [[ "$name" =~ ^[a-z0-9]([a-z0-9-]*[a-z0-9])?$ ]]; then
        return 0
    else
        print_error "Invalid agent name: '$name'"
        print_info "Agent names must contain only lowercase letters, numbers, and hyphens"
        print_info "Must start and end with a letter or number"
        print_info "Examples: reviewer, my-planner, code-review-v2"
        return 1
    fi
}

# Sanitize branch name for safe usage
sanitize_branch_name() {
    local branch="$1"
    # Replace any non-safe characters with dashes
    echo "$branch" | sed 's/[^a-zA-Z0-9._/-]/-/g'
}

# Strip control chars (C0 range + DEL) and cap length for safe terminal display
# of values sourced from user .conf files (Plan 35). Multibyte UTF-8 (bytes
# >= 0x80) is left intact so legitimate names survive; only injection vectors
# (ESC 0x1b, CR, LF, BS, BEL, DEL, ...) are removed.
sanitize_terminal_field() {
    local s="$1" max="${2:-64}"
    s=$(printf '%s' "$s" | LC_ALL=C tr -d '\000-\037\177')
    printf '%s' "${s:0:$max}"
}

# ALLOWLIST for variable names accepted from a project's .nyiakeeper/creds/env (Plan 310).
# creds/env is attacker-controllable for nyia's core "open an untrusted repo" use case, so we
# DEFAULT-DENY: only credential-shaped names may reach the host launcher env or the container.
# This structurally excludes every exec/loader/interpreter/control vector (LD_*, NODE_OPTIONS,
# PATH, HOME, BASH_ENV, GCONV_PATH, GIT_SSH_COMMAND, NYIA_*, ...) — none of which are *_KEY/
# *_TOKEN/*_API_KEY shaped — rather than chasing an unwinnable denylist. Returns 0 if allowed.
is_allowed_creds_var() {
    case "$1" in
        NYIA_RUN_*) return 1 ;;   # Plan 386: the unattended-run values come from the launcher's own flags, never a file
        *_API_KEY|*_TOKEN|*_KEY) return 0 ;;
        GOOGLE_CLOUD_PROJECT|GOOGLE_APPLICATION_CREDENTIALS) return 0 ;;
        *) return 1 ;;
    esac
}

# Export functions so they can be used after sourcing
export -f validate_branch_name
export -f validate_host_dir_arg _iv_escape _iv_has_ctrl
export -f validate_image_name
export -f validate_agent_name
export -f sanitize_branch_name
export -f sanitize_terminal_field
export -f is_allowed_creds_var