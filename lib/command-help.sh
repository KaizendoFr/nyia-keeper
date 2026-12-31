#!/usr/bin/env bash
# SPDX-License-Identifier: AGPL-3.0-or-later OR Proprietary
# Copyright (c) 2024 Nyia Keeper Contributors
#
# Help for the `nyia` commands: one early gate, shared by bin/nyia and the generated runtime nyia.
#
# The rule: a help request never acts. An argument that is exactly -h or --help anywhere before a
# "--", or "help" as the first argument, ends in help (stdout, exit 0) and nothing else runs. No
# option of nyia takes -h or --help as its value, so the scan needs no knowledge of the options.
#
# The gate does not source any command library. It either prints the help itself (simple commands)
# or returns 10 and sets NYIA_HELP_TARGET: the caller then runs that command with the one argument
# --help, which every delegated handler answers with its own usage text.

# Commands that `nyia help <command>` knows. Sentinel exists in a dev checkout only.
nyia_help_known_commands() {
    echo "config list status ps web restart clean exclusions workspace addon herdr audit protected-config mesh profile plans todo git-history update rollback completions logo"
}

# True when the arguments ask for help: -h or --help before any "--", or "help" first.
nyia_help_requested() {
    [[ "${1:-}" == "help" ]] && return 0
    local a
    for a in "$@"; do
        [[ "$a" == "--" ]] && return 1
        [[ "$a" == "-h" || "$a" == "--help" ]] && return 0
    done
    return 1
}

# Canonical name of a command word (the dispatcher accepts a few aliases).
nyia_help_canonical() {
    case "$1" in
        exclusion) echo "exclusions" ;;
        plan) echo "plans" ;;
        completion) echo "completions" ;;
        git-shallow) echo "git-history" ;;
        *) echo "$1" ;;
    esac
}

nyia_help_is_known() {
    local c
    for c in $(nyia_help_known_commands); do
        [[ "$c" == "$1" ]] && return 0
    done
    return 1
}

# One line and the command list, on stderr. Used for an unknown name after "help" or "--help".
nyia_help_unknown() {
    echo "Unknown command: $1" >&2
    echo "Commands: $(nyia_help_known_commands)" >&2
}

# Usage texts of the simple commands. Returns 1 when the command has no text here (delegated).
nyia_help_simple() {
    case "$1" in
        list) cat <<'EOF'
Usage: nyia list [--compact]

List the assistants and whether each one is configured.

Options:
  --compact       One line per assistant.

Examples:
  nyia list
  nyia list --compact
EOF
        ;;
        status) cat <<'EOF'
Usage: nyia status

Show the Nyia Keeper home, the configuration directory and the images on this machine.

Examples:
  nyia status
  nyia ps
EOF
        ;;
        rollback) cat <<'EOF'
Usage: nyia rollback

Go back to the version that was installed before the last update. Needs a terminal.

Examples:
  nyia rollback
  nyia update status
EOF
        ;;
        todo) cat <<'EOF'
Usage: nyia todo [--write]

Print the plan inventory of this project, built from the plan files.

Options:
  --write         Write the inventory to .nyiakeeper/todo.md instead of printing it.
  --path <dir>    Use another project (before the command: nyia --path <dir> todo).

Examples:
  nyia todo
  nyia todo --write
EOF
        ;;
        protected-config) cat <<'EOF'
Usage: nyia protected-config <assistant> [--profile <name>]

Show which config files of an assistant are read-only in sessions, and where to edit them.
The assistant is one of: claude, codex, opencode, opencodev2, vibe.

Options:
  --profile <name>   Look at that profile instead of the active one.

Examples:
  nyia protected-config claude
  nyia protected-config codex --profile work
EOF
        ;;
        git-history) cat <<'EOF'
Usage: nyia git-history <status|reconcile|rebuild>

Review the commits an assistant made under a history cutoff, and bring them in.

Subcommands:
  status                Show the cutoff, whether the clone is shallow, and pending commits.
  reconcile             Review the pending commits (read-only).
  reconcile --apply     Import the pending commits.
  rebuild               Rebuild the shallow history.

Examples:
  nyia git-history status
  nyia git-history reconcile
EOF
        ;;
        logo) cat <<'EOF'
Usage: nyia logo

Print the Nyia Keeper logo.

Examples:
  nyia logo
  nyia help
EOF
        ;;
        clean) nyia_help_clean ;;
        *) return 1 ;;
    esac
}

nyia_help_clean() {
    cat <<'EOF'
Usage: nyia clean

Remove dangling Nyia Keeper images to free disk space (asks first). Images in use stay.

Examples:
  nyia clean
  nyia status
EOF
}

# The gate. Arguments: <command-word> <show-help-flag> <the command's own arguments...>.
# <show-help-flag> is "true" when --help/-h came BEFORE the command word (nyia --help config).
# Returns: 0 help printed (caller exits 0) | 1 no help request (carry on) | 2 unknown name (message
# printed, caller exits 2) | 10 delegate: run NYIA_HELP_TARGET with the single argument --help, or
# print the top-level help when NYIA_HELP_TARGET is "help".
nyia_help_gate() {
    local cmd="${1:-}" show="${2:-false}"
    shift 2 2>/dev/null || true
    NYIA_HELP_TARGET=""
    local target=""
    if [[ "$cmd" == "help" ]]; then
        target="${1:-help}"
        [[ "$target" == "-h" || "$target" == "--help" || "$target" == "--" ]] && target="help"
    elif [[ "$show" == "true" ]]; then
        target="${cmd:-help}"
    elif [[ -n "$cmd" ]] && nyia_help_requested "$@"; then
        target="$cmd"   # a name the dispatcher does not know is reported below (exit 2), never run
    else
        return 1
    fi
    target="$(nyia_help_canonical "$target")"
    if [[ "$target" == "help" ]]; then
        NYIA_HELP_TARGET="help"
        return 10
    fi
    if ! nyia_help_is_known "$target"; then
        nyia_help_unknown "$target"
        return 2
    fi
    if nyia_help_simple "$target"; then
        return 0
    fi
    # shellcheck disable=SC2034  # read by bin/nyia
    NYIA_HELP_TARGET="$target"
    return 10
}

# The gate over the raw command line, called before anything else (before the argument parser and the
# home setup). Global flags before the command (-v, --verbose, -V, --version, --path <dir>) are skipped
# when finding the command word. A help request anywhere before "--" ends in help: the command's help,
# the top-level help when there is no command word, or one line plus the command list (exit 2) for a
# first word that is not a command. Returns what nyia_help_gate returns, or 1 for no help request.
nyia_help_gate_argv() {
    local -a orig=("$@")
    local cmd="" show="false"
    while [[ $# -gt 0 ]]; do
        case "$1" in
            -h|--help) shift ;;
            -v|--verbose|-V|--version) shift ;;
            --path) shift; [[ $# -gt 0 ]] && shift ;;
            *) break ;;
        esac
    done
    cmd="${1:-}"
    [[ $# -gt 0 ]] && shift
    if [[ "$cmd" != "help" ]]; then
        nyia_help_requested "${orig[@]}" || nyia_help_requested "$@" || return 1
        show="true"
    fi
    nyia_help_gate "$cmd" "$show" "$@"
}
