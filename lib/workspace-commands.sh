#!/usr/bin/env bash
# SPDX-License-Identifier: AGPL-3.0-or-later OR Proprietary
# Copyright (c) 2024 Nyia Keeper Contributors

# `nyia workspace init|edit|status|help` (Plan 407). A workspace belongs to the project, not to an
# assistant: workspace.conf and its approval record are keyed by the project path only. This file is
# the UI; the logic stays in lib/workspace.sh (Plans 376, 391), so no rule is copied here.
# Sourced by BOTH dispatchers (bin/nyia and the generated runtime nyia).

_NYIA_WSC_DIR="$(dirname "${BASH_SOURCE[0]}")"

# _ws_cmd_need_libs — the libs the verbs call, from this file's own directory (dev tree: lib/,
# installed: lib/nyiakeeper/). A dispatcher may already have loaded them; then nothing is re-sourced.
_ws_cmd_need_libs() {
    local f
    declare -f validate_host_dir_arg >/dev/null 2>&1 || {
        f="$_NYIA_WSC_DIR/input-validation.sh"; [[ -f "$f" ]] && source "$f"; }
    # mount-exclusions.sh sources exclusions-cache-utils.sh and defines NYIA_MEMBER_MARKER. The marker
    # is checked, not a function: cache-utils can be loaded without it, and an empty marker would make
    # the member guard test "<project>/" (present) and refuse every project.
    [[ -n "${NYIA_MEMBER_MARKER:-}" ]] && declare -f nyia_safe_read_control_under >/dev/null 2>&1 || {
        f="$_NYIA_WSC_DIR/mount-exclusions.sh"; [[ -f "$f" ]] && source "$f"; }
    declare -f nyia_workspace_init >/dev/null 2>&1 || {
        f="$_NYIA_WSC_DIR/workspace.sh"; [[ -f "$f" ]] && source "$f"; }
    local fn
    for fn in validate_host_dir_arg nyia_safe_read_control_under nyia_workspace_init nyia_workspace_edit \
              nyia_member_refuse_direct refuse_project_containing_nyia_home; do
        declare -f "$fn" >/dev/null 2>&1 && continue
        echo "Error: the workspace library is not loaded ($fn missing)" >&2
        return 1
    done
    if [[ -z "${NYIA_MEMBER_MARKER:-}" || -z "${_NYIA_WS_CONF_REL:-}" ]]; then
        echo "Error: the workspace library is not loaded (mount-exclusions.sh or workspace.sh)" >&2
        return 1
    fi
}

workspace_help() {
    cat <<'EOF'
Nyia Keeper workspace (this project's multi-repository mode)

A workspace mounts several repositories into one session. It is set in
<project>/.nyiakeeper/workspace.conf and is the same for every assistant.
Launches detect it on their own: run nyia-<assistant> as usual.

Usage:
  nyia workspace init   [--path <dir>]   Write the template (refuses a conf with settings)
  nyia workspace edit   [--path <dir>]   Edit in your editor, validate, record your approval
                                         (needs a terminal)
  nyia workspace status [--path <dir>]   Show mode, repositories and approval (read-only)
  nyia workspace help                    Show this help

Options:
  --path <dir>   The project (default: the current directory)

Repository lines: <path> <ro|rw|rw+local>
  rw+local   (consolidated=true only) an rw member you also open alone as a
             local project: no marker, its own exclusions.conf also hides here

Examples:
  nyia workspace init
  nyia workspace edit
  nyia workspace status --path ~/code/my-project

Details: docs/WORKSPACE.md
EOF
}

# _ws_cmd_physical <dir> — the physical path, or nothing.
_ws_cmd_physical() { ( cd -P -- "$1" 2>/dev/null && pwd -P ); }

# _ws_cmd_status <project> — read-only: never writes workspace.conf, never creates .nyiakeeper/ or a
# state dir, never prompts. 0 = full report (approval "could not tell" included), 1 = conf unreadable
# or not parseable.
_ws_cmd_status() {
    local project="$1" rc=0 i REPLY why
    nyia_escape_text "$project/$_NYIA_WS_CONF_REL"
    echo "workspace.conf: $REPLY"
    _nyia_ws_read "$project" || rc=$?
    if (( rc != 0 )); then
        why="is a link, has a second hard link, is not a regular file, is over 64 KiB, or cannot be read"
        [[ "$rc" != 2 ]] || why="contains a NUL byte"
        [[ "$rc" != 3 ]] || why="cannot be fingerprinted (no working sha256sum or shasum)"
        echo "Error: workspace.conf $why" >&2
        return 1
    fi
    if [[ "$_WS_R_PRESENT" != true ]]; then
        echo "mode: none (no workspace.conf: a plain project)"
        return 0
    fi
    if ! _nyia_ws_parse_text "$_WS_R_TEXT"; then
        echo "Error: workspace.conf has an invalid line (shown above). Fix it: nyia workspace edit" >&2
        return 1
    fi
    if (( ${#_WS_P_REPOS[@]} == 0 )); then
        if nyia_workspace_conf_is_template "$_WS_R_DIGEST"; then
            echo "mode: template (no repositories yet: a plain project)"
        else
            echo "mode: none (no repository lines: a plain project)"
        fi
        echo "Add repositories: nyia workspace edit"
        return 0
    fi
    echo "mode: workspace"
    echo "repositories:"
    for (( i = 0; i < ${#_WS_P_REPOS[@]}; i++ )); do
        nyia_escape_text "${_WS_P_REPOS[i]}"
        echo "  $(_nyia_ws_mode_label "$i") $REPLY"
    done
    echo "consolidated: $_WS_P_CONSOLIDATED"
    rc=0; _nyia_ws_approval_status "$project" "$_WS_R_DIGEST" || rc=$?
    case "$rc" in
        0) echo "approval: approved" ;;
        1) echo "approval: changed since approval (the next launch asks; or run: nyia workspace edit)" ;;
        2) echo "approval: never approved (the next launch asks; or run: nyia workspace edit)" ;;
        *) echo "approval: could not tell (the approval record could not be checked)" ;;
    esac
    return 0
}

# handle_workspace_command <verb> [--path <dir>] — every refusal is on stderr, exit status 1 (77: edit
# without a terminal), and
# comes before any read or write of the project.
handle_workspace_command() {
    local verb="${1:-}" path="" have_path=false project global="${PROJECT_PATH:-}" a b
    case "$verb" in
        ""|help|--help|-h) workspace_help; return 0 ;;
        init|edit|status) shift ;;
        *)
            printf 'Unknown workspace command: %s (see nyia workspace --help)\n' "$verb" >&2
            return 2
            ;;
    esac
    while (( $# > 0 )); do
        case "$1" in
            --path)
                if [[ "$have_path" == true ]]; then
                    echo "Error: --path given twice" >&2; return 1
                fi
                if [[ -z "${2:-}" || "$2" == -* ]]; then
                    echo "Error: --path needs a directory" >&2; return 1
                fi
                path="$2"; have_path=true; shift 2
                ;;
            --help|-h) workspace_help; return 0 ;;
            *) printf 'Error: unexpected argument: %s\n' "$1" >&2; return 1 ;;
        esac
    done
    _ws_cmd_need_libs || return 1
    if [[ "$have_path" == true ]]; then
        path="$(validate_host_dir_arg "$path")" || return 1   # Plan 412: canonical host dir
        if [[ -n "$global" ]]; then
            # nyia --path A workspace <verb> --path B: no silent precedence.
            a="$(_ws_cmd_physical "$global")"; b="$(_ws_cmd_physical "$path")"
            if [[ -z "$a" || -z "$b" || "$a" != "$b" ]]; then
                echo "Error: two different --path values" >&2; return 1
            fi
        fi
        project="$path"
    else
        project="${global:-$(pwd)}"
    fi
    [[ -d "$project" ]] || { printf 'Error: not a directory: %s\n' "$project" >&2; return 1; }
    project="$(_ws_cmd_physical "$project")" && [[ -n "$project" ]] || {
        echo "Error: cannot resolve the project directory" >&2; return 1; }

    # Plan 369a R9: never the home directory, or a directory containing the Nyia home.
    refuse_project_containing_nyia_home "$project" "project" || return 1   # guard:home
    # Plan 391 R6: a consolidated member is not a project (lstat only: safe before any read).
    nyia_member_refuse_direct "$project" || return 1   # guard:member

    case "$verb" in
        init)
            nyia_workspace_init "$project" || return 1
            echo "Created workspace configuration at: $project/$_NYIA_WS_CONF_REL"
            echo "Add your repositories with: nyia workspace edit"
            ;;
        edit) nyia_workspace_edit "$project" || return $? ;;
        status) _ws_cmd_status "$project" || return 1 ;;
    esac
}
