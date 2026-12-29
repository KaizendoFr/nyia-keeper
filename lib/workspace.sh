#!/usr/bin/env bash
# SPDX-License-Identifier: AGPL-3.0-or-later OR Proprietary
# Copyright (c) 2024 Nyia Keeper Contributors

# Workspace mode functions for multi-repository support
# This module provides functions to detect, parse, and manage workspace configurations
# that allow a single Nyia Keeper session to work across multiple related repositories.

# Load guard — this module has `readonly` declarations, so re-sourcing (e.g. when a
# subcommand re-sources it alongside bin/nyia) would print "readonly variable" noise.
# Plan 375: all host git goes through nyia_host_git (a sibling in both layouts).
declare -f nyia_host_git >/dev/null 2>&1 || source "$(dirname "${BASH_SOURCE[0]}")/host-git.sh" 2>/dev/null || true
# Plan 410: fail closed when the escaper lib could not be loaded (never print the raw text).
declare -f nyia_show_config_text >/dev/null 2>&1 \
    || nyia_show_config_text() { [[ -z "$1" ]] || printf '%s' '(unprintable value)'; }

if [[ -n "${_NYIA_WORKSPACE_LOADED:-}" ]]; then
    return 0 2>/dev/null || true
fi
_NYIA_WORKSPACE_LOADED=1

# === THE CONF: ONE READ, NO-FOLLOW (Plan 376) ===
# The project is container-writable, so every read of this file goes through the P1 wrapper (a link,
# a second hard link, a FIFO or an oversized file is refused) and through _nyia_ws_read.

_NYIA_WS_CONF_REL=".nyiakeeper/workspace.conf"

# _nyia_ws_read_tmp <file> — sets _WS_R_TEXT and _WS_R_DIGEST from a private temp holding exact bytes
# (the printf x keeps trailing newlines). 2 = a NUL byte: a bash string cannot hold it, so what is
# parsed would differ from what is hashed. 3 = no digest.
_nyia_ws_read_tmp() {
    local size clean
    size="$(wc -c < "$1")" && clean="$(LC_ALL=C tr -d '\000' < "$1" | wc -c)" || return 3
    (( size == clean )) || return 2
    _WS_R_DIGEST="$(_nyia_trust_digest < "$1")" || return 3
    _WS_R_TEXT="$(cat -- "$1"; printf x)"
    _WS_R_TEXT="${_WS_R_TEXT%x}"
}

# _nyia_ws_read <project> — sets _WS_R_PRESENT, _WS_R_TEXT, _WS_R_DIGEST. 0 read or absent, 1 refused
# (R2: present but not safely readable), 2 a NUL byte, 3 no digest.
_nyia_ws_read() {
    local f="$1/$_NYIA_WS_CONF_REL" tmp rc=0
    _WS_R_PRESENT=false; _WS_R_TEXT=""; _WS_R_DIGEST=""
    [[ -e "$f" || -L "$f" ]] || return 0
    _WS_R_PRESENT=true
    tmp="$(mktemp)" || return 1
    nyia_safe_read_control_under "$1" "$_NYIA_WS_CONF_REL" > "$tmp" || rc=1
    if (( rc == 0 )); then _nyia_ws_read_tmp "$tmp" || rc=$?; fi
    rm -f -- "$tmp"
    return "$rc"
}

# _nyia_ws_conf_text <project> — the conf's text. In a launch, the snapshot: R4d, nothing rereads the
# file after it was approved. Elsewhere one safe read. 1 = refused; absent = empty.
_nyia_ws_conf_text() {
    if [[ "$1" == "${NYIA_WS_SNAP_PROJECT:-}" && -n "$1" ]]; then
        printf '%s' "$NYIA_WS_SNAP_TEXT"
        return 0
    fi
    _nyia_ws_read "$1" || return 1
    printf '%s' "$_WS_R_TEXT"
}

# === WORKSPACE DETECTION ===

# _nyia_ws_trim <line> — REPLY = the line without surrounding whitespace (a CR included: CRLF files).
_nyia_ws_trim() {
    REPLY="${1#"${1%%[![:space:]]*}"}"
    REPLY="${REPLY%"${REPLY##*[![:space:]]}"}"
}

# _nyia_ws_line_is_active <line> — R0b, the ONE classifier: 0 for a repository line (not blank, not a
# comment, not a known directive). REPLY = the trimmed line.
_nyia_ws_line_is_active() {
    _nyia_ws_trim "$1"
    [[ -n "$REPLY" && "$REPLY" != \#* ]] || return 1
    ! _is_workspace_directive "$REPLY"
}

# _nyia_ws_has_repo_line <text> — 0 when at least one line is active.
_nyia_ws_has_repo_line() {
    local line
    while IFS= read -r line || [[ -n "$line" ]]; do
        _nyia_ws_line_is_active "$line" && return 0
    done <<<"$1"
    return 1
}

# Returns 0 if the conf has at least one repository line (R0b). The file always exists (R0a), so
# existence says nothing: a comment-only or directive-only conf is a normal project. A refused read
# is not a workspace here; the launch refuses it in nyia_workspace_gate (R2).
# Usage: is_workspace [project_path]
is_workspace() {
    local text
    text="$(_nyia_ws_conf_text "${1:-$(pwd)}")" || return 1
    _nyia_ws_has_repo_line "$text"
}

# === WORKSPACE DIRECTIVES ===

# Known workspace.conf directive prefixes (key=value lines)
# Only these prefixes are intercepted as directives; all other lines
# are passed to the repo parser (including paths containing '=').
# Defensive: only declare if unset. The load guard above stops a re-source of THIS
# copy, but a STALE installed copy (no guard) sourced first in the same shell would set
# this readonly, then this copy's naked re-declaration would abort under `set -e`
# (seen in dual-install: ~/.local/lib + dev both sourced). Guarding the declaration
# makes the lib idempotent regardless of which/how many copies are sourced. (Plan 283)
if [[ -z "${_WORKSPACE_DIRECTIVE_PREFIXES+x}" ]]; then
    readonly _WORKSPACE_DIRECTIVE_PREFIXES=("sync_branches" "consolidated")
fi

# Internal: Check if a trimmed line is a known workspace.conf directive
# Returns 0 if directive, 1 if not
_is_workspace_directive() {
    local line="$1"
    local prefix
    for prefix in "${_WORKSPACE_DIRECTIVE_PREFIXES[@]}"; do
        if [[ "$line" =~ ^${prefix}= ]]; then
            return 0
        fi
    done
    return 1
}

# Parse the sync_branches directive from workspace.conf
# Returns: "true" or "false" on stdout (empty if not set)
# Warns on empty or invalid values
parse_workspace_sync_directive() {
    local text line found_value="" REPLY
    text="$(_nyia_ws_conf_text "$1")" || return 0
    while IFS= read -r line || [[ -n "$line" ]]; do
        _nyia_ws_trim "$line"; line="$REPLY"
        if [[ "$line" =~ ^sync_branches= ]]; then
            found_value="${line#sync_branches=}"
            if [[ "$found_value" =~ ^\"(.*)\"$ || "$found_value" =~ ^\'(.*)\'$ ]]; then
                found_value="${BASH_REMATCH[1]}"
            fi
        fi
    done <<<"$text"
    case "$found_value" in
        "") ;;
        true|false) echo "$found_value" ;;
        *)
            echo "Warning: Invalid value '$(nyia_show_config_text "$found_value")' for sync_branches in workspace.conf, ignoring" >&2
            ;;
    esac
}

# === WORKSPACE PARSING ===

# Internal: Extract path and mode from a workspace.conf line
# Handles quoted paths ("path with spaces" rw) and unquoted (path rw)
# Sets variables: _ws_path, _ws_mode (ro or rw), _ws_local (true for `rw+local`, Plan 452 R1)
# Returns 1 with error message on stderr if line is malformed
_parse_workspace_line() {
    local line="$1" REPLY shown
    nyia_escape_text "$2"; shown="$REPLY"   # R4e: the line is untrusted text
    _ws_path=""
    _ws_mode=""
    _ws_local=false

    if [[ "$line" == \"* ]]; then
        # Quoted path: extract between first and last quote
        local after_quote="${line#\"}"
        if [[ "$after_quote" != *\"* ]]; then
            echo "ERROR: Unclosed quote in workspace.conf: $shown" >&2
            return 1
        fi
        _ws_path="${after_quote%%\"*}"
        _nyia_ws_trim "${after_quote#*\"}"; _ws_mode="$REPLY"
    elif [[ "$line" == *[[:space:]]* ]]; then
        # Unquoted path: last whitespace-delimited token is mode
        _ws_mode="${line##*[[:space:]]}"
        _nyia_ws_trim "${line%[[:space:]]*}"; _ws_path="$REPLY"
    else
        _ws_path="$line"   # single token = missing mode
    fi

    # Validate mode
    if [[ -z "$_ws_mode" ]]; then
        echo "ERROR: Missing access mode (ro/rw) for: $shown. Add 'ro' or 'rw' at end of line." >&2
        return 1
    fi
    _ws_mode="${_ws_mode,,}"
    # Plan 452 R1: `rw+local` is an rw member plus a flag; everything that reads the mode sees `rw`.
    if [[ "$_ws_mode" == "rw+local" ]]; then _ws_mode=rw; _ws_local=true; fi
    if [[ "$_ws_mode" != "ro" && "$_ws_mode" != "rw" ]]; then
        nyia_escape_text "$_ws_mode"
        echo "ERROR: Invalid access mode '$REPLY' for: $shown. Use 'ro', 'rw' or 'rw+local'." >&2
        return 1
    fi
    return 0
}

# _nyia_ws_expand_path <path> — sets _WS_E_LEX (`~` expanded) and REPLY (the real path). WHY a path
# with `..`, a relative one or a missing dir stays unresolved: confinement refuses it as written.
# WHY only `~` and `~/`: `~other` would otherwise become "$HOMEother".
_nyia_ws_expand_path() {
    local r
    _WS_E_LEX="$1"
    # shellcheck disable=SC2088  # a literal ~ is what we look for
    case "$1" in
        "~"|"~/"*) _WS_E_LEX="$HOME${1#\~}" ;;
    esac
    REPLY="$_WS_E_LEX"
    case "/$_WS_E_LEX/" in */../*) return 0 ;; esac
    if [[ "$_WS_E_LEX" == /* && -d "$_WS_E_LEX" ]] && r="$(nyia_physical_path "$_WS_E_LEX")"; then
        REPLY="$r"
    fi
}

# _nyia_ws_parse_consolidated <text> — sets _WS_P_CONSOLIDATED from the last directive (Plan 391 R1).
# WHY a bad value refuses: reading it as false would put state and control files in the members.
_nyia_ws_parse_consolidated() {
    local line v="" REPLY
    _WS_P_CONSOLIDATED=false
    while IFS= read -r line || [[ -n "$line" ]]; do
        _nyia_ws_trim "$line"
        [[ "$REPLY" == consolidated=* ]] && v="${REPLY#consolidated=}"
    done <<<"$1"
    if [[ "$v" =~ ^\"(.*)\"$ || "$v" =~ ^\'(.*)\'$ ]]; then v="${BASH_REMATCH[1]}"; fi
    case "$v" in
        ""|false) ;;
        true) _WS_P_CONSOLIDATED=true ;;
        *) nyia_escape_text "$v"; echo "ERROR: Invalid value '$REPLY' for consolidated in workspace.conf. Use true or false." >&2; return 1 ;;
    esac
}

# _nyia_ws_parse_text <text> — the ONE parse. Sets _WS_P_REPOS (real paths), _WS_P_LEXICAL (as written,
# `~` expanded), _WS_P_MODES and _WS_P_LOCAL (Plan 452: true for `rw+local`), in file order. R0c: 1 on
# the first bad line, shown on stderr; a caller treats that as a refusal, never as fewer repos.
_nyia_ws_parse_text() {
    local line trimmed REPLY
    _WS_P_REPOS=(); _WS_P_LEXICAL=(); _WS_P_MODES=(); _WS_P_LOCAL=()
    while IFS= read -r line || [[ -n "$line" ]]; do
        _nyia_ws_line_is_active "$line" || continue
        trimmed="$REPLY"
        _parse_workspace_line "$trimmed" "$line" || return 1
        _nyia_ws_expand_path "$_ws_path"
        _WS_P_REPOS+=("$REPLY"); _WS_P_LEXICAL+=("$_WS_E_LEX"); _WS_P_MODES+=("$_ws_mode"); _WS_P_LOCAL+=("$_ws_local")
    done <<<"$1"
    _nyia_ws_parse_consolidated "$1" || return 1
    (( ${#_WS_P_REPOS[@]} > 0 )) || _WS_P_CONSOLIDATED=false   # R1: no repo line = normal mode
}

# Reads workspace.conf, expands paths, returns array (one path per line)
# Format: <path> <ro|rw>  or  "<path with spaces>" <ro|rw>
# Usage: mapfile -t repos < <(parse_workspace_repos "$PROJECT_PATH")
parse_workspace_repos() {
    local text
    text="$(_nyia_ws_conf_text "$1")" || return 1
    _nyia_ws_parse_text "$text" || return 1
    (( ${#_WS_P_REPOS[@]} == 0 )) || printf '%s\n' "${_WS_P_REPOS[@]}"
}

# Reads workspace.conf, returns mode per line (ro or rw) in same order as parse_workspace_repos
# Usage: mapfile -t modes < <(parse_workspace_modes "$PROJECT_PATH")
parse_workspace_modes() {
    local text
    text="$(_nyia_ws_conf_text "$1")" || return 1
    _nyia_ws_parse_text "$text" || return 1
    (( ${#_WS_P_MODES[@]} == 0 )) || printf '%s\n' "${_WS_P_MODES[@]}"
}

# === CONFINEMENT (Plan 376 R5, OWNER-1) ===
# A deny set, not the boundary: the boundary is the user seeing real paths before they mount.

# _nyia_ws_err <text> — one error line, untrusted text escaped (R4e). WHY printf and no printer: this
# is the last step before the terminal, so what it prints cannot depend on which print_error is loaded.
_nyia_ws_err() {
    local REPLY
    nyia_escape_text "$1"
    printf 'ERROR: %s\n' "$REPLY" >&2
}

# _nyia_ws_path_is_clean <repo> — absolute, no `..`, nothing that a mount spec or a cache line splits on.
_nyia_ws_path_is_clean() {
    [[ "$1" == /* ]] || { _nyia_ws_err "Workspace repo must be an absolute path: $1"; return 1; }
    case "/$1/" in
        */../*) _nyia_ws_err "Workspace repo must not contain '..': $1"; return 1 ;;
    esac
    _exclusion_name_is_safe "$1" && return 0
    _nyia_ws_err "Workspace repo has a control character, ',' or ':' in its path: $1"
    return 1
}

# _nyia_ws_real_not_denied <workspace> <real> — the OWNER-1 additions. WHY the run dirs and config home
# are checked both ways: a repo holding one would let the session rewrite the trust records.
_nyia_ws_real_not_denied() {
    local real="$2" ws sub d config_home="${NYIA_CONFIG_HOME:-$HOME/.config/nyiakeeper/config}"
    ws="$(_nyia_canonical_path "$1")" || return 1
    if [[ "$real" != "$ws" ]] && _nyia_path_is_inside "$ws" "$real"; then
        _nyia_ws_err "Workspace repo refused: $real contains the workspace root"; return 1
    fi
    for sub in .ssh .gnupg .aws .config .local .docker .kube .password-store; do
        [[ -n "${HOME:-}" ]] || break
        if _nyia_path_is_inside "$real" "$HOME/$sub"; then
            _nyia_ws_err "Workspace repo refused: $real is or lies in ~/$sub"; return 1
        fi
    done
    while IFS= read -r d; do
        if _nyia_path_is_inside "$real" "$d" || _nyia_path_is_inside "$d" "$real"; then
            _nyia_ws_err "Workspace repo refused: $real overlaps Nyia's private directory $d"; return 1
        fi
    done < <(printf '%s\n' "$config_home"; _nyia_run_dir_candidates)
}

# _nyia_ws_repo_confined <workspace> <repo> — R5. The existing home/Nyia-home refusal goes first.
_nyia_ws_repo_confined() {
    local real
    _nyia_ws_path_is_clean "$2" || return 1
    real="$(_nyia_canonical_path "$2")" || { _nyia_ws_err "Workspace repo cannot be resolved: $2"; return 1; }
    if declare -f refuse_project_containing_nyia_home >/dev/null 2>&1; then
        refuse_project_containing_nyia_home "$real" "workspace repository" || return 1
    fi
    _nyia_ws_real_not_denied "$1" "$real"
}

# === WORKSPACE VERIFICATION ===

# _nyia_ws_not_git_hint <repo> — what to do about an rw entry with no .git. WHY the walk and not
# `git rev-parse`: this runs before the user has approved the conf, so a planted path must not make
# the host run git in that directory.
_nyia_ws_not_git_hint() {
    local parent
    parent="$(_nyia_hg_find_root "$(nyia_physical_path "$1" 2>/dev/null || printf '%s' "$1")")" || parent=""
    if [[ -n "$parent" ]]; then _nyia_ws_subdir_hint "$parent" "$1"; return 0; fi
    echo "Initialize git first: cd '$1' && git init && git add . && git commit -m 'init'" >&2
}

# _nyia_ws_subdir_hint <parent_repo> <entry>
_nyia_ws_subdir_hint() {
    cat >&2 <<HINT

This directory is inside a git repository at: $1

Subdirectories of git repos are not supported as workspace entries because
the AI assistant needs .git/ access for status, diff, blame, and branch
operations. Without it, git is completely non-functional inside the container.

Workarounds:
  1. Add the full repository and use exclusions to scope AI access:
       $1    rw
     Then, on the host, edit $1/.nyiakeeper/exclusions.conf to exclude dirs.
     Run 'nyia exclusions list $1' to see what gets excluded.
  2. Add the subdirectory as read-only (no git needed for RO):
       $2    ro
HINT
}

# _nyia_ws_verify_one <workspace> <canonical_workspace> <repo> <mode> — R5 goes before anything else
# prints or tests this path.
_nyia_ws_verify_one() {
    local canonical_repo
    _nyia_ws_repo_confined "$1" "$3" || return 1
    canonical_repo=$(realpath "$3" 2>/dev/null || echo "$3")
    if [[ "$canonical_repo" == "$2" ]]; then
        _nyia_ws_err "Workspace cannot include itself: $3"; return 1   # Issue #8
    fi
    [[ -d "$3" ]] || { _nyia_ws_err "Workspace repo not found: $3"; return 1; }
    # Only an exact "ro" skips the git check: an unknown mode fails closed, like the other git steps.
    if [[ "$4" != ro && ! -d "$3/.git" ]]; then   # RO repos don't need git
        _nyia_ws_err "Workspace repo is not a git repository: $3"
        _nyia_ws_not_git_hint "$3"
        return 1
    fi
}

# Verify all repos exist; RW repos must be git repos, RO repos just need to exist
# Usage: verify_workspace_repos "$workspace_path" repos_array modes_array
#   repos_array and modes_array are passed by name (declare -n)
verify_workspace_repos() {
    local workspace_path="$1" canonical_workspace i
    local -n _verify_repos="${2:-_empty_arr}"
    local -n _verify_modes="${3:-_empty_arr}"
    canonical_workspace=$(realpath "$workspace_path" 2>/dev/null || echo "$workspace_path")
    for ((i=0; i<${#_verify_repos[@]}; i++)); do
        [[ -n "${_verify_repos[i]}" ]] || continue
        _nyia_ws_verify_one "$workspace_path" "$canonical_workspace" "${_verify_repos[i]}" "${_verify_modes[i]:-rw}" || return 1
    done
}

# === VOLUME ARGS BUILDING ===

# Builds complete VOLUME_ARGS for workspace mode
# Calls create_volume_args for workspace, then appends repos with their access modes
# Usage: build_workspace_volume_args "$workspace_path" "$container_path" repos_array modes_array
build_workspace_volume_args() {
    local workspace_path="$1"
    local container_path="$2"
    local -n _build_repos="${3:-_empty_arr}"
    local -n _build_modes="${4:-_empty_arr}"
    # Plan 373 (phase A R2): every dir this build mounts, read by the mount libs through
    # dynamic scope so the stub sources are placed outside all of them.
    local -a _NYIA_WS_MOUNT_DIRS=("$workspace_path" "${_build_repos[@]}")
    local -a _NYIA_WS_MOUNT_MODES=(rw ${_build_modes[@]+"${_build_modes[@]}"})   # Plan 450 R12: same indexes
    local _NYIA_WS_ROOT="$workspace_path" _NYIA_WS_ROOT_CP="$container_path"   # read by _nyia_member_mounts
    nyia_ws_load_consolidated "$workspace_path"

    # Step 1: Mount workspace with its exclusions (clears VOLUME_ARGS)
    # Plan 373 R12: no mount lib = no protected mount; never fall back to a bare rw mount.
    _require_mount_libs || return 1
    create_volume_args "$workspace_path" "$container_path" || return 1   # Plan 373: refusal aborts

    # Step 2: Append each repo with its mode (does NOT clear VOLUME_ARGS)
    if declare -f append_repo_volume_args >/dev/null 2>&1; then
        local i
        for ((i=0; i<${#_build_repos[@]}; i++)); do
            local repo="${_build_repos[i]}"
            local mode="${_build_modes[i]:-rw}"
            [[ -z "$repo" ]] && continue
            append_repo_volume_args "$repo" "$NYIA_WORKSPACE_MEMBERS_BASE" "$mode" || return 1
        done
        # Step 3 (Plan 373, phase C review C/D): a control dir nested in another mount.
        # Inside this block: it needs the same mount lib (whose absence is refused above).
        protect_nested_control_dirs "$workspace_path" "$container_path" _build_repos _build_modes || return 1
        # Plan 496: the chief-of-staff role only; a no-op for every other role.
        if declare -f nyia_cos_view_build >/dev/null 2>&1; then nyia_cos_view_build _build_repos _build_modes || return 1; fi
    fi
}

# nyia_workspace_prompt_section — the members for the generated prompt. Container paths only: the box
# has no use for a host path, and the prompt lives in the project. Empty for a plain project. The
# name comes from the sanitised path: a repo's basename is not text for a system prompt.
nyia_workspace_prompt_section() {
    local i c name
    [[ "${WORKSPACE_MODE:-}" == true ]] || return 0
    printf '# Workspace repositories\nRepositories mounted in this session, outside the working directory:\n'
    for (( i = 0; i < ${#WORKSPACE_REPOS[@]}; i++ )); do
        c="$(nyia_workspace_member_cpath "${WORKSPACE_REPOS[i]}")"
        name="${c##*/}"
        [[ "${NYIA_WS_CONSOLIDATED:-}" == true ]] || name="${name%-*}"
        printf -- '- %s → %s [%s]\n' "$name" "$c" "${WORKSPACE_REPO_MODES[i]:-rw}"
        [[ "${NYIA_WS_CONSOLIDATED:-}" != true ]] || printf '  Notes for it: .nyiakeeper/projects/%s/context.md\n' "$name"
    done
    printf '\n\n'
}

# protect_nested_control_dirs <ws> <container> <repos-name> <modes-name> — phase C review
# C/D (VM-verified): a repo inside the workspace root is ALSO reachable through the root
# mount, and a root inside a repo through the repo mount; there its control files were
# plain files, so a container rewrote what the next launch hides. Every mounted dir that
# lies (physically) inside another mounted dir gets the control mounts at that path too.
# 1 (VOLUME_ARGS empty) when a path cannot be resolved or a control file not created.
protect_nested_control_dirs() {
    local -n _pn_repos="$3" _pn_modes="$4"
    local -a host=("$1") cpath=("$2") mode=(rw) kind=(root) phys=()
    local i j
    for (( i = 0; i < ${#_pn_repos[@]}; i++ )); do
        [[ -n "${_pn_repos[i]}" ]] || continue
        host+=("${_pn_repos[i]}"); cpath+=("$(nyia_workspace_member_cpath "${_pn_repos[i]}")"); mode+=("${_pn_modes[i]:-rw}"); kind+=(repo)
    done
    _nested_physical_paths || return 1
    for (( i = 0; i < ${#host[@]}; i++ )); do
        for (( j = 0; j < ${#host[@]}; j++ )); do
            (( i == j )) || _protect_nested_pair "$i" "$j" || return 1
        done
    done
}

# _nested_physical_paths — fill the caller's phys[] from host[] (dynamic scope). WHY
# physical: a dir given through a symlink must still be seen inside its real parent.
_nested_physical_paths() {
    local h p
    for h in "${host[@]}"; do
        p="$(nyia_physical_path "$h")"
        if [[ -z "$p" ]]; then
            VOLUME_ARGS=()
            echo "Nyia Keeper: refusing to launch: cannot resolve the real path of $h" >&2
            return 1
        fi
        phys+=("$p")
    done
}

# _protect_nested_pair <outer> <inner> — indexes into the caller's arrays. Nothing to do
# when inner is not inside outer, or sits under a dir the outer mount already hides (a
# ro dir stub cannot hold mount points). Inner's own exclusions are mirrored at the
# outer path. Its control files too, when it has a .nyiakeeper/ or the outer mount is
# rw (_nested_needs_control_dir). A link there was refused by the repo's path guard;
# the no-follow mkdir refuses a late one. The protections use the OUTER mount's mode.
_protect_nested_pair() {
    local o="$1" n="$2" alias
    [[ "${phys[n]}" == "${phys[o]}/"* ]] || return 0
    alias="${cpath[o]}/${phys[n]#"${phys[o]}"/}"
    _volume_dest_hidden "$alias" && return 0
    mirror_nested_exclusions "${cpath[n]}" "$alias"
    # Plan 450 R12: an ro repo's .git mask (added with its own mount) is a placeholder, so the mirror above
    # repeats it at this alias; the gitdir masks already cover every mounted alias. Tested, not repeated here.
    _nested_needs_control_dir "${host[n]}" "${mode[o]}" || return 0
    if [[ "${kind[n]}" == root ]]; then
        _ensure_control_files_or_fail "${host[n]}" true || return 1
    else
        nyia_ensure_repo_control_files "${host[n]}" || return 1
    fi
    apply_control_file_protections "${host[n]}" "$alias" "${kind[n]}" "${mode[o]}"
}

# _nested_needs_control_dir <inner host dir> <outer mode> — 0 when the inner dir gets its
# control files at the outer path: it has a .nyiakeeper/ (or a planted name there), or
# the outer mount is rw. WHY create them under an rw outer mount (owner, 2026-10-19): an
# ro repo reached that way is writable for the assistant, which could create its
# .nyiakeeper/ and conf for the next launch (OWNER-1 option (a)). Skipped (with a verbose
# note) when the host user can neither write nor chmod the dir: the container runs with
# that user's rights, so it cannot plant there either (ro media, another owner). A dir
# the user owns but cannot write is NOT skipped: the container could `chmod u+w` it.
_nested_needs_control_dir() {
    [[ -e "$1/.nyiakeeper" || -L "$1/.nyiakeeper" ]] && return 0
    [[ "$2" == rw ]] || return 1
    [[ -w "$1" || -O "$1" ]] && return 0
    print_verbose "Not creating $1/.nyiakeeper: the host cannot write that dir, so no container can plant there"
    return 1
}

# mirror_nested_exclusions <inner container path> <alias> — the nested-exclusion fix:
# each scan reads only its own base's conf, so a dir mounted inside another mount was
# reachable at the outer path with only the OUTER's patterns (VM: a nested repo's
# customer-data/ PII readable at /workspace/app/...). Every placeholder or tmpfs mount of
# the inner dir (its own scan, cached or fresh, and its creds stub) is repeated at the
# alias. Mounts of a deeper mounted dir are left to that dir's own pair (cpath[] =
# protect_nested_control_dirs' local). One pass, hash lookups: no O(n^2) on many stubs.
mirror_nested_exclusions() {
    local from="$1" to="$2" i dst
    local -a todo=()
    local -A mnt_dests=() mnt_hiding=()
    for (( i = 0; i < ${#VOLUME_ARGS[@]}; i++ )); do
        [[ "${VOLUME_ARGS[i]}" == -v || "${VOLUME_ARGS[i]}" == --mount ]] || continue
        _volume_arg_destination "${VOLUME_ARGS[i]}" "${VOLUME_ARGS[i+1]:-}"; dst="$REPLY"
        mnt_dests["$dst"]=1
        _mount_hides_dir "${VOLUME_ARGS[i]}" "${VOLUME_ARGS[i+1]:-}" && mnt_hiding["$dst"]=1
        _mount_is_placeholder "${VOLUME_ARGS[i]}" "${VOLUME_ARGS[i+1]:-}" || continue
        [[ "$dst" == "$from/"* ]] && _nested_mount_owner_is "$dst" "$from" \
            && todo+=("${VOLUME_ARGS[i]}" "${VOLUME_ARGS[i+1]}" "$dst")
        i=$((i + 1))
    done
    for (( i = 0; i < ${#todo[@]}; i += 3 )); do
        _mirror_one_mount "${todo[i]}" "${todo[i+1]}" "${todo[i+2]}" "$to${todo[i+2]#"$from"}"
    done
}

# _mount_is_placeholder <flag> <spec> — a file/dir placeholder or a tmpfs (what a scan
# adds to hide a path; never a control stub or a bind of real content).
_mount_is_placeholder() {
    [[ "$1" == -v && ( "$2" == "$NYIA_STUB_FILE:"* || "$2" == "$NYIA_STUB_DIR:"* ) ]] \
        || [[ "$1" == --mount && "$2" == type=tmpfs,* ]]
}

# _mount_hides_dir <flag> <spec> — a dir placeholder or a tmpfs: it hides a whole tree.
_mount_hides_dir() {
    [[ "$1" == -v && "$2" == "$NYIA_STUB_DIR:"* ]] || [[ "$1" == --mount && "$2" == type=tmpfs,* ]]
}

# _nested_mount_owner_is <dst> <cpath> — 0 when <cpath> is the deepest mounted dir that
# holds <dst> (cpath[] from protect_nested_control_dirs).
_nested_mount_owner_is() {
    local c best=""
    for c in "${cpath[@]}"; do
        [[ "$1" == "$c/"* && ${#c} -gt ${#best} ]] && best="$c"
    done
    [[ "$best" == "$2" ]]
}

# _mirror_one_mount <flag> <spec> <old dst> <new dst> — add the mount at <new dst>
# unless it is already there or under a hidden dir (mnt_* of the caller). A dir
# placeholder drops what was mounted inside it first (a ro stub cannot hold mounts).
_mirror_one_mount() {
    local flag="$1" spec="$2" new="$4" up rest
    [[ -n "${mnt_dests["$new"]+x}" ]] && return 0
    up="$new"
    while [[ "$up" == */* && -n "${up%/*}" ]]; do
        up="${up%/*}"
        [[ -n "${mnt_hiding["$up"]+x}" ]] && return 0
    done
    if [[ "$flag" == -v ]]; then
        spec="${spec%%:*}:$new:ro"
    else
        rest="${spec#*destination=}"; spec="${spec%%destination=*}destination=$new${rest#"$3"}"
    fi
    _mount_hides_dir "$flag" "$spec" && { _volume_args_drop_under "$new"; mnt_hiding["$new"]=1; }
    mnt_dests["$new"]=1
    VOLUME_ARGS+=("$flag" "$spec")
}

# _volume_dest_hidden <container_path> — 0 when a dir stub or tmpfs is mounted at it or
# at one of its parents (the path is already hidden). A yes/no question: the caller's REPLY stays as it is.
_volume_dest_hidden() {
    local i spec REPLY
    for (( i = 0; i < ${#VOLUME_ARGS[@]}; i++ )); do
        spec="${VOLUME_ARGS[i+1]:-}"
        [[ "${VOLUME_ARGS[i]}" == "-v" && "$spec" == "$NYIA_STUB_DIR:"* ]] \
            || [[ "${VOLUME_ARGS[i]}" == "--mount" && "$spec" == type=tmpfs,* ]] || continue
        _volume_arg_destination "${VOLUME_ARGS[i]}" "$spec"
        [[ "$1" == "$REPLY" || "$1" == "$REPLY/"* ]] && return 0
    done
    return 1
}

# Shared helper called by run_docker_container() and run_debug_shell()
# Abstracts the workspace vs normal mode volume mounting decision
# Usage: get_workspace_volume_args "$project_path" "$container_path"
get_workspace_volume_args() {
    local project_path="$1"
    local container_path="$2"

    if [[ "$WORKSPACE_MODE" == "true" ]] && declare -f build_workspace_volume_args >/dev/null 2>&1; then
        build_workspace_volume_args "$project_path" "$container_path" WORKSPACE_REPOS WORKSPACE_REPO_MODES || return 1
    else
        _require_mount_libs || return 1   # Plan 373 R12: fail closed, no bare rw mount
        create_volume_args "$project_path" "$container_path" || return 1
    fi
}

# _require_mount_libs — 0 when the mount exclusion lib is loaded; otherwise an empty
# VOLUME_ARGS and an error. WHY: a bare `-v project:rw` would mount every secret and the
# control files unprotected (Plan 373 R12).
_require_mount_libs() {
    declare -f create_volume_args >/dev/null 2>&1 && return 0
    VOLUME_ARGS=()
    echo "Nyia Keeper: refusing to launch: the mount exclusion library is not loaded (lib/mount-exclusions.sh)" >&2
    return 1
}

# === CONSOLIDATED MODE (Plan 391) ===
# The conf is read and approved through the 376 gate; these run on its parse.

# nyia_ws_load_consolidated <project> — NYIA_WS_CONSOLIDATED for a builder that did not go through the
# gate (a listing). A conf that does not parse is no workspace there.
nyia_ws_load_consolidated() {
    local text
    NYIA_WS_CONSOLIDATED=false
    text="$(_nyia_ws_conf_text "$1")" || return 0
    _nyia_ws_has_repo_line "$text" || return 0
    _nyia_ws_parse_consolidated "$text" 2>/dev/null && NYIA_WS_CONSOLIDATED="$_WS_P_CONSOLIDATED"
    return 0
}

# _nyia_ws_check_nesting <root> <i> — physical paths: a member inside the root or inside another member
# would be reachable with the other's mount, and the guard for that writes control files in it.
_nyia_ws_check_nesting() {
    local real="${_WS_P_REPOS[$2]}" j rroot
    rroot="$(nyia_physical_path "$1")" || return 1
    real="$(nyia_physical_path "$real")" || return 1
    if [[ "$real/" == "$rroot/"* ]]; then
        _nyia_ws_err "Consolidated workspace refused: $real lies inside the root $rroot"; return 1
    fi
    if [[ "$rroot/" == "$real/"* ]]; then
        _nyia_ws_err "Consolidated workspace refused: the root $rroot lies inside $real"; return 1
    fi
    for (( j = 0; j < ${#_WS_P_REPOS[@]}; j++ )); do
        (( j != $2 )) || continue
        if [[ "$real/" == "$(nyia_physical_path "${_WS_P_REPOS[j]}")/"* ]]; then
            _nyia_ws_err "Consolidated workspace refused: $real lies inside ${_WS_P_REPOS[j]}"; return 1
        fi
    done
}

# _nyia_ws_check_member_paths <repo> — R5, R7: no link where a placeholder or the marker goes; an rw
# member's .git is checked by the caller.
_nyia_ws_check_member_paths() {
    local p REPLY
    while IFS= read -r p; do
        _nyia_member_path_kind "$1/$p" && continue
        _nyia_ws_err "Consolidated workspace refused: $1/$p is a symlink or not a file or directory. Remove it, then launch again."
        return 1
    done < <(nyia_member_override_paths; printf '%s\n' "$NYIA_MEMBER_MARKER")
}

# _nyia_ws_check_member_dir <root> <id> — no link or file on the way to the member's state. WHY here too:
# the mount build refuses one anyway, but only after approval and the marker; and with no conf behind the
# link, the conf check below sees "absent" and lets it through. lstat only.
_nyia_ws_check_member_dir() {
    local p
    for p in "$1/.nyiakeeper/projects" "$1/.nyiakeeper/projects/$2"; do
        [[ -L "$p" || ( -e "$p" && ! -d "$p" ) ]] || continue
        _nyia_ws_err "Consolidated workspace refused: $p is a link or not a directory. Remove it, then launch again."
        return 1
    done
}

# _nyia_ws_check_member_conf <root> <id> — R4: a read-only look. An absent conf is fine: the mount build
# creates it. Refusing here keeps a planted `!` from ever reaching a question to the user.
_nyia_ws_check_member_conf() {
    local rel=".nyiakeeper/projects/$2/exclusions.conf" tmp rc=0
    if ! tmp="$(nyia_member_conf_read "$1" "$2")"; then
        _nyia_ws_err "Consolidated workspace refused: $1/$rel is a link or cannot be read safely."
        return 1
    fi
    if _nyia_member_conf_has_override "$tmp"; then
        _nyia_ws_err "Consolidated workspace refused: $1/$rel has a '!' line. A member's exclusions can only hide more, for now. Remove the line, then launch again."
        rc=1
    fi
    rm -f -- "$tmp"
    return "$rc"
}

# _nyia_ws_consolidated_check <root> — R2, R4, R5, R7 on the last parse. Nothing is written.
_nyia_ws_consolidated_check() {
    local i id REPLY
    local -A seen=()
    for (( i = 0; i < ${#_WS_P_REPOS[@]}; i++ )); do
        if ! nyia_member_id "${_WS_P_REPOS[i]}"; then
            _nyia_ws_err "Consolidated workspace refused: the name of ${_WS_P_REPOS[i]} gives no valid member id (1 to 40 letters, digits or hyphens). Rename the directory."
            return 1
        fi
        id="$REPLY"
        if [[ -n "${seen[$id]+x}" ]]; then
            _nyia_ws_err "Consolidated workspace refused: ${seen[$id]} and ${_WS_P_REPOS[i]} both give the member id $id. Rename one."
            return 1
        fi
        seen["$id"]="${_WS_P_REPOS[i]}"
        _nyia_ws_check_nesting "$1" "$i" || return 1
        _nyia_ws_check_member_paths "${_WS_P_REPOS[i]}" || return 1
        if [[ "${_WS_P_LOCAL[i]:-false}" == true ]]; then
            _nyia_ws_rwl_old_marker "${_WS_P_REPOS[i]}" || return 1
            _nyia_ws_rwl_check_dir "${_WS_P_REPOS[i]}" || return 1
        fi
        _nyia_ws_check_member_dir "$1" "$id" || return 1
        _nyia_ws_check_member_conf "$1" "$id" || return 1
    done
}

# _nyia_ws_check_stale_markers — on the last parse of a workspace that is NOT consolidated. WHY refuse:
# an rw member gets Nyia's control files in this mode, and the marker would then refuse the direct launch
# with a message that is no longer true. An ro member takes no write. lstat only; nothing is written.
_nyia_ws_check_stale_markers() {
    local i
    for (( i = 0; i < ${#_WS_P_REPOS[@]}; i++ )); do
        [[ "${_WS_P_MODES[i]}" == rw ]] || continue
        [[ -e "${_WS_P_REPOS[i]}/$NYIA_MEMBER_MARKER" || -L "${_WS_P_REPOS[i]}/$NYIA_MEMBER_MARKER" ]] || continue
        _nyia_ws_err "Nyia refuses to start: ${_WS_P_REPOS[i]} holds $NYIA_MEMBER_MARKER but this workspace is not consolidated. Delete that file, or set consolidated=true."
        return 1
    done
}

# nyia_member_mark <repo> — R5: the marker (no-follow, kept as it is once there) and its one line in
# .git/info/exclude. 1 refuses: an unmarked rw member could be opened directly and fill with Nyia files.
nyia_member_mark() {
    local f="$1/$NYIA_MEMBER_MARKER"
    if [[ ! -d "$1/.git" || -L "$1/.git" ]]; then
        _nyia_ws_err "Consolidated workspace refused: $1/.git is not a plain directory."
        return 1
    fi
    if [[ ! -e "$f" && ! -L "$f" ]]; then
        printf '# Written by Nyia Keeper: this repository is a member of a consolidated workspace.\n' \
            | nyia_safe_write_under "$1" "$NYIA_MEMBER_MARKER" \
            || { _nyia_ws_err "Consolidated workspace refused: cannot write $f."; return 1; }
    fi
    _nyia_repo_git_exclude_line "$1" "/$NYIA_MEMBER_MARKER" \
        || { _nyia_ws_err "Consolidated workspace refused: cannot update $1/.git/info/exclude."; return 1; }
}

# _nyia_ws_report_member <root> <repo> <mode> — R7, R8: one line saying what this session hides, and one
# more when the member's own exclusions stopped applying.
_nyia_ws_report_member() {
    local id p REPLY hidden="" shown
    nyia_member_id "$2"; id="$REPLY"
    while IFS= read -r p; do
        [[ -e "$2/$p" ]] && hidden+="${hidden:+, }$p"
    done < <(nyia_member_override_paths)
    echo "  $id [$3]: hidden from the assistant: ${hidden:-nothing}" >&2
    [[ "$3" != rw+local ]] || return 0   # Plan 452 R5: its own list applies (the union), so no "no longer applies"
    [[ -f "$2/.nyiakeeper/exclusions.conf" ]] || return 0
    nyia_escape_text "$2/.nyiakeeper/exclusions.conf"; shown="$REPLY"
    nyia_escape_text "$1/.nyiakeeper/projects/$id/exclusions.conf"
    echo "  $id: $shown no longer applies. Use $REPLY." >&2
}

# _nyia_ws_consolidated_apply <root> — after approval, before the mounts: mark the rw members, say what
# is hidden, share the root's member files. 1 refuses the launch.
_nyia_ws_consolidated_apply() {
    local i
    for (( i = 0; i < ${#WORKSPACE_REPOS[@]}; i++ )); do
        [[ "${WORKSPACE_REPO_MODES[i]}" == rw ]] || continue
        nyia_ws_member_is_local "${WORKSPACE_REPOS[i]}" && continue   # Plan 452 R2: no marker
        nyia_member_mark "${WORKSPACE_REPOS[i]}" || return 1
    done
    echo "Consolidated workspace: Nyia state of these repositories lives in this project." >&2
    for (( i = 0; i < ${#WORKSPACE_REPOS[@]}; i++ )); do
        if nyia_ws_member_is_local "${WORKSPACE_REPOS[i]}"; then
            _nyia_ws_report_member "$1" "${WORKSPACE_REPOS[i]}" rw+local
        else
            _nyia_ws_report_member "$1" "${WORKSPACE_REPOS[i]}" "${WORKSPACE_REPO_MODES[i]}"
        fi
    done
    declare -f nyia_consolidated_gitignore >/dev/null 2>&1 || _nyia_need_footprint_lib 2>/dev/null || return 0
    nyia_consolidated_gitignore "$1" || true
}

# nyia_member_refuse_direct <project> — R6: lstat only, no read and no write, so it is safe first.
nyia_member_refuse_direct() {
    [[ -e "$1/$NYIA_MEMBER_MARKER" || -L "$1/$NYIA_MEMBER_MARKER" ]] || return 0
    printf '%s\n' "Nyia refuses to start: this project is a member of a consolidated workspace. Its Nyia state lives in the parent project.
To work on it, choose one:
  - In the workspace: launch from the parent project.
  - Here too (both ways): in the parent project run \`nyia workspace edit\`, change this project's mode from rw to rw+local, then delete .nyiakeeper-workspace-member here. First check .claude/, .mcp.json and CLAUDE.md here: workspace sessions could have written them.
  - Here only: remove this project from the parent's workspace.conf, then delete .nyiakeeper-workspace-member here." >&2
    return 1
}

# === rw+local MEMBERS (Plan 452) ===
# A consolidated member that is also opened alone as a local project. It is an rw member everywhere,
# except: no marker (R2), its own exclusions.conf also hides in the workspace box (R4, R5), an empty
# .nyiakeeper/ is pre-created on the host and must stay the masked dir until the mount (R6), the
# override paths that were absent at launch are named after the session (R6, owner D-20261130-150100-q1q2
# A + B), and an old marker stops the launch (R7). Owner-accepted gap (q1q2): the window between the last
# host check and Docker's mount, for every by-path mask (docs/WORKSPACE.md).

declare -gA NYIA_WS_LOCAL=()        # real repo path -> true, set by the gate, consolidated only
declare -gA _NYIA_RWL_IDENT=()      # real repo path -> dev:inode of the pre-created/masked .nyiakeeper
declare -gA _NYIA_RWL_ABSENT=()     # real repo path -> override paths absent at launch (one per line)
declare -gA _NYIA_RWL_RECORD=()     # real repo path -> this launcher's host-private pending record
declare -gA _NYIA_RWL_MERGED=()     # real repo path -> older records of the same root it merged (one per line)
declare -gA _NYIA_RWL_EMPTY=()      # real repo path -> true when this launch pre-created its .nyiakeeper
_NYIA_RWL_PENDING_PREFIX="rw-local-pending-"
# Plan 456 R1: the session container of this launch (set just before `docker run` by run_docker_container).
# Three states: both empty = the launch never reached `docker run`; _BAD=true = the name was unusable;
# a name = the end check asks Docker whether that container still exists.
_NYIA_RWL_CONTAINER=""
_NYIA_RWL_CONTAINER_BAD=""

# nyia_ws_rwl_note_container <name> — Plan 456 R1: remember the container name for the end check, or mark
# it unusable (it goes into a docker filter, so only a plain name is accepted). ASCII only (LC_ALL=C).
nyia_ws_rwl_note_container() {
    local -x LC_ALL=C
    _NYIA_RWL_CONTAINER=""; _NYIA_RWL_CONTAINER_BAD=""
    if [[ "${1:-}" =~ ^[A-Za-z0-9][A-Za-z0-9_.-]*$ ]]; then _NYIA_RWL_CONTAINER="$1"; else _NYIA_RWL_CONTAINER_BAD=true; fi
}

# _nyia_ws_rwl_peer — Plan 456 R4: this process is a launcher's own --reviewer peer (the pair of variables
# the reviewer launcher sets for its peers; a worker started by hand has no NYIA_MESH_PEER).
_nyia_ws_rwl_peer() { [[ "${MESH_WORKER:-false}" == true && "${NYIA_MESH_PEER:-}" == 1 ]]; }

# nyia_ws_member_is_local <repo> — 0 for an `rw+local` member of the consolidated workspace being launched.
nyia_ws_member_is_local() {
    [[ "${NYIA_WS_CONSOLIDATED:-}" == true && -n "${1:-}" && "${NYIA_WS_LOCAL["$1"]:-}" == true ]]
}

# _nyia_ws_rwl_old_marker <repo> — R7: a member switched from rw to rw+local still holds the marker. Stop,
# and name every override path that exists: earlier workspace sessions could have written them (G2), and
# the first local launch would read them. Nyia deletes nothing (the user's own data may be there).
_nyia_ws_rwl_old_marker() {
    local p found="" REPLY
    [[ -e "$1/$NYIA_MEMBER_MARKER" || -L "$1/$NYIA_MEMBER_MARKER" ]] || return 0
    while IFS= read -r p; do
        if [[ -e "$1/$p" || -L "$1/$p" ]]; then found+="${found:+, }$p"; fi
    done < <(nyia_member_override_paths)
    _nyia_ws_err "Nyia refuses to start: $1 is an rw+local member but still holds $NYIA_MEMBER_MARKER from when it was a plain rw member."
    if [[ -n "$found" ]]; then
        _nyia_ws_err "  Earlier workspace sessions could have written these paths in it: $found. A local launch reads them: check them, or move them away, BEFORE you delete the marker."
    fi
    _nyia_ws_err "  Then delete $1/$NYIA_MEMBER_MARKER and launch again. Nyia deletes nothing here."
    return 1
}

# _nyia_ws_rwl_check_dir <repo> — R6 at the gate: the mask over .nyiakeeper needs it absent (it is then
# pre-created) or a real directory. A link is refused by _nyia_ws_check_member_paths already; a file here.
_nyia_ws_rwl_check_dir() {
    [[ -e "$1/.nyiakeeper" && ! -L "$1/.nyiakeeper" && ! -d "$1/.nyiakeeper" ]] || return 0
    _nyia_ws_err "Consolidated workspace refused: $1/.nyiakeeper is not a directory (rw+local member: it must be a folder, or absent). Remove it, then launch again."
    return 1
}

# _nyia_ws_count_patterns <file> — the pattern lines (no blank line, no comment) of an exclusions list.
_nyia_ws_count_patterns() {
    local line n=0 REPLY
    while IFS= read -r line || [[ -n "$line" ]]; do
        _nyia_ws_trim "$line"
        [[ -z "$REPLY" || "$REPLY" == "#"* ]] || n=$((n + 1))
    done < "$1"
    printf '%s\n' "$n"
}

# nyia_ws_rwl_own_conf <repo> <id> — R4: REPLY = a private file holding the member's own exclusions as the
# 388 gate verified them (approved, or the most hiding fallback), or "" when exclusions are off. Only the
# gate reads the member's file: the caller scans this snapshot. A `!` line refuses (it would hide less).
# R5: one warning line naming the member and the count; the patterns in verbose mode. 1 = refuse.
nyia_ws_rwl_own_conf() {
    local snap n line shown
    REPLY=""
    [[ "${ENABLE_MOUNT_EXCLUSIONS:-}" == true ]] || return 0
    nyia_escape_text "$1/.nyiakeeper/exclusions.conf"; shown="$REPLY"
    if ! declare -f nyia_pt_gate_exclusions >/dev/null 2>&1 || ! nyia_pt_gate_exclusions "$1" launch || [[ ! -f "$REPLY" ]]; then
        printf 'Nyia Keeper: refusing to launch: the exclusions of the rw+local member %s could not be checked (%s)\n' "$2" "$shown" >&2
        return 1
    fi
    snap="$REPLY"
    if _nyia_member_conf_has_override "$snap"; then
        rm -f -- "$snap"
        printf "Nyia Keeper: refusing to launch: %s has a '!' line. In a workspace a member's own list can only hide more. Remove the line, then launch again.\n" "$shown" >&2
        return 1
    fi
    n="$(_nyia_ws_count_patterns "$snap")"
    if (( n > 0 )); then
        printf 'Warning: workspace member %s (rw+local): its own exclusions.conf adds %s pattern(s) to what this session hides.\n' "$2" "$n" >&2
        if [[ "${VERBOSE:-}" == true ]]; then
            while IFS= read -r line || [[ -n "$line" ]]; do
                _nyia_ws_trim "$line"
                [[ -z "$REPLY" || "$REPLY" == "#"* ]] && continue
                nyia_escape_text "$REPLY"
                printf '  %s hides: %s (from %s)\n' "$2" "$REPLY" "$shown" >&2
            done < "$snap"
        fi
    fi
    REPLY="$snap"
}

# nyia_ws_rwl_precreate <repo> — R6, before the member's masks are built: an absent .nyiakeeper/ becomes
# an EMPTY dir (no-follow), so the box gets the read-only mask over it and cannot plant one. No ignore
# rule: git does not show an empty dir. A link or another type is refused by _nyia_member_hide after this.
nyia_ws_rwl_precreate() {
    local REPLY
    _nyia_member_path_kind "$1/.nyiakeeper" || return 0   # refused, with its message, by _nyia_member_hide
    [[ "$REPLY" == absent ]] || return 0
    if nyia_safe_mkdir_under "$1" .nyiakeeper >/dev/null 2>&1; then _NYIA_RWL_EMPTY["$1"]=true; return 0; fi
    nyia_escape_text "$1/.nyiakeeper"
    printf 'Nyia Keeper: refusing to launch: cannot create %s (a link or a file on the way? remove it on the host)\n' "$REPLY" >&2
    return 1
}

# _nyia_ws_dir_identity <path> — REPLY = "<device>:<inode>" of a real directory (lstat); 1 otherwise.
_nyia_ws_dir_identity() {
    local -x LC_ALL=C
    local id
    REPLY=""
    [[ -d "$1" && ! -L "$1" ]] || return 1
    id="$(stat -c '%d:%i' -- "$1" 2>/dev/null)" || id="$(stat -f '%d:%i' -- "$1" 2>/dev/null)" || return 1
    [[ "$id" =~ ^[0-9]+:[0-9]+$ && -d "$1" && ! -L "$1" ]] || return 1
    REPLY="$id"
}

# _nyia_ws_rwl_same_dir <repo> — the masked .nyiakeeper is still the dir that was sealed: same device and
# inode, and still empty when this launch pre-created it (a new dir can get the old inode back).
_nyia_ws_rwl_same_dir() {
    local REPLY e
    _nyia_ws_dir_identity "$1/.nyiakeeper" && [[ "$REPLY" == "${_NYIA_RWL_IDENT["$1"]:-}" ]] || return 1
    [[ "${_NYIA_RWL_EMPTY["$1"]:-}" == true ]] || return 0
    e="$(ls -A -- "$1/.nyiakeeper" 2>/dev/null)" || return 1
    [[ -z "$e" ]]
}

# _nyia_ws_has_dir_mask <dest> — VOLUME_ARGS binds the read-only dir placeholder exactly at <dest>.
_nyia_ws_has_dir_mask() {
    local i
    for (( i = 0; i + 1 < ${#VOLUME_ARGS[@]}; i++ )); do
        [[ "${VOLUME_ARGS[i]}" == -v && "${VOLUME_ARGS[i+1]}" == "$NYIA_STUB_DIR:$1:ro" ]] && return 0
    done
    return 1
}

# _nyia_ws_rwl_record_path <repo> — REPLY = the prefix of this root's pending records for the member, in the
# member's host-private state dir (never mounted): rw-local-pending-<16 hex of the root>. . A record is
# <prefix><random>.<launcher pid> (Plan 456: the random part is unique, so a reused pid never overwrites an
# earlier record). One file per launch: a member can be in several workspaces, and one root can run several
# launchers at once, so a launcher that ends never removes the record of one still running.
_nyia_ws_rwl_record_path() {
    local state key phys
    state="$(nyia_project_state_dir "$1" ${_NYIA_WS_MOUNT_DIRS[@]+"${_NYIA_WS_MOUNT_DIRS[@]}"})" || return 1
    phys="$(nyia_physical_path "${_NYIA_WS_ROOT:-}")" && [[ -n "$phys" ]] || return 1
    key="$(printf '%s' "$phys" | nyia_sha256_stdin)" || return 1
    [[ "$key" =~ ^[0-9a-f]{64}$ ]] || return 1
    REPLY="$state/$_NYIA_RWL_PENDING_PREFIX${key:0:16}."
}

# _nyia_ws_rwl_read_record <file> — the record's entries that are override path names, one per line.
# Any other line is dropped: the file is host-private, but a name read back must never become a path.
_nyia_ws_rwl_read_record() {
    local line
    local -A ok=()
    [[ -f "$1" && ! -L "$1" ]] || return 0
    while IFS= read -r line; do ok["x$line"]=1; done < <(nyia_member_override_paths)
    while IFS= read -r line || [[ -n "$line" ]]; do
        [[ -n "${ok["x$line"]+x}" ]] && printf '%s\n' "$line"
    done < "$1"
    return 0
}

# _nyia_ws_write_private <file> <text> — temp + rename in the file's own dir, a host-private state dir
# (never mounted; nyia_project_state_dir made it 0700 and checked its owner).
_nyia_ws_write_private() {
    local tmp
    tmp="$(mktemp "${1%/*}/.rwl.XXXXXX")" || return 1
    if { [[ -z "$2" ]] || printf '%s\n' "$2"; } > "$tmp" && mv -f -- "$tmp" "$1"; then return 0; fi
    rm -f -- "$tmp"
    return 1
}

# nyia_ws_append_private <dst> <src> — append <src> to <dst> on lines of its own. Both are private temps
# of this launch (the member's snapshot and the gate's snapshot), never a project path.
nyia_ws_append_private() {
    [[ -f "$2" ]] || return 1
    { printf '\n' && cat -- "$2" && printf '\n'; } >> "$1"
}

# nyia_ws_rwl_seal <repo> <cpath> — R6, after _nyia_member_hide: the mask over .nyiakeeper is mandatory
# (a real dir, masked; else refuse), its device and inode are kept for the last check before `docker run`,
# and the override paths absent now are kept, in memory and in the host-private record, for the check
# after the session (or the next local launch, when that check never ran). 1 = refuse.
nyia_ws_rwl_seal() {
    local p list="" f old merged pre ph REPLY shown
    nyia_escape_text "$1/.nyiakeeper"; shown="$REPLY"
    if ! _nyia_ws_dir_identity "$1/.nyiakeeper" || ! _nyia_ws_has_dir_mask "$2/.nyiakeeper"; then
        printf 'Nyia Keeper: refusing to launch: %s is not a plain directory under a read-only mask (rw+local member). Remove what is there on the host, then launch again.\n' "$shown" >&2
        return 1
    fi
    _nyia_ws_dir_identity "$1/.nyiakeeper" || return 1
    _NYIA_RWL_IDENT["$1"]="$REPLY"
    # Plan 456 R4: a --reviewer peer keeps no record. The main launcher's record, made from the same paths at
    # its own launch, is the one record of the session; the main end check runs after the peers are gone.
    ! _nyia_ws_rwl_peer || return 0
    while IFS= read -r p; do
        [[ "$p" != .nyiakeeper ]] || continue
        if [[ ! -e "$1/$p" && ! -L "$1/$p" ]]; then list+="$p"$'\n'; fi
    done < <(nyia_member_override_paths)
    if ! _nyia_ws_rwl_record_path "$1"; then
        printf 'Nyia Keeper: refusing to launch: no host-private state dir for the rw+local member %s\n' "$shown" >&2
        return 1
    fi
    pre="$REPLY"
    # Older records of this root (a killed launcher, one still running, or one of this very pid) stay where
    # they are; their paths are watched by this launch too, so a plant they could not report yet is named at
    # this end check. Only files named <prefix><random>.<pid> count (not another launch's placeholder).
    merged=""
    for old in "$pre"*; do
        [[ -f "$old" && ! -L "$old" && "${old##*.}" =~ ^[0-9]+$ ]] && merged+="$old"$'\n'
    done
    # Plan 456: the name is made unique by mktemp (O_EXCL), so nothing is ever overwritten.
    if ! ph="$(mktemp "${pre}XXXXXX")" || [[ -e "$ph.$$" || -L "$ph.$$" ]]; then
        [[ -z "${ph:-}" ]] || rm -f -- "$ph"
        echo "Nyia Keeper: refusing to launch: cannot write the rw+local record" >&2
        return 1
    fi
    f="$ph.$$"
    if ! list="$( { printf '%s' "$list"; while IFS= read -r old; do [[ -z "$old" ]] || _nyia_ws_rwl_read_record "$old"; done <<<"$merged"; } | LC_ALL=C sort -u)" \
        || ! _nyia_ws_write_private "$f" "$list"; then
        rm -f -- "$ph"
        echo "Nyia Keeper: refusing to launch: cannot write the rw+local record" >&2
        return 1
    fi
    rm -f -- "$ph"
    _NYIA_RWL_MERGED["$1"]="$merged"
    _NYIA_RWL_ABSENT["$1"]="$list"
    _NYIA_RWL_RECORD["$1"]="$f"
}

# nyia_ws_rwl_recheck — R6, from nyia_workspace_snapshot_recheck (the Plan 373 last check before
# `docker run`): each masked .nyiakeeper is still the same real directory. 1 = refuse (fail closed).
nyia_ws_rwl_recheck() {
    local repo REPLY
    for repo in "${!_NYIA_RWL_IDENT[@]}"; do
        _nyia_ws_rwl_same_dir "$repo" && continue
        _nyia_ws_err "Nyia refuses to start: $repo/.nyiakeeper changed during launch (rw+local member: it must stay the masked folder). Check it, then launch again."
        return 1
    done
}

# _nyia_ws_rwl_can_tell — the warning reaches a person: stderr is a terminal. A seam for the tests.
_nyia_ws_rwl_can_tell() { [[ -t 2 ]]; }

# _nyia_ws_rwl_pid_of <record> — the launcher pid in the record's name, or 1 when it has none.
_nyia_ws_rwl_pid_of() {
    local -x LC_ALL=C
    REPLY="${1##*.}"
    [[ "$REPLY" =~ ^[0-9]+$ ]]
}

# nyia_ws_rwl_post_session — R6, after the session (normal end, a refused launch, INT/TERM/HUP/QUIT, or
# EXIT): a replaced .nyiakeeper, and override paths that appeared, are named in one warning line per member.
# The record goes only when nothing appeared, or the warning was written to a terminal; otherwise it stays
# for the next local launch (a closed terminal, a log nobody reads). Older records it merged go too when
# their launcher is gone (their paths were checked here). Idempotent: it forgets what it checked, so the
# EXIT trap after a normal end prints nothing twice.
nyia_ws_rwl_post_session() {
    local repo p now="" told old REPLY
    local -A repos=()
    for repo in "${!_NYIA_RWL_IDENT[@]}" "${!_NYIA_RWL_RECORD[@]}"; do repos["$repo"]=1; done
    # Plan 456 R1: the session's container may still exist (detach with ctrl-p ctrl-q, a killed docker client, a
    # closed terminal), or Docker cannot say: the session may still run, so nothing is checked or removed here.
    # The records stay for the next local launch or workspace launch, as a killed launcher's do.
    if (( ${#repos[@]} > 0 )) && _nyia_ws_rwl_container_may_live; then
        _nyia_ws_rwl_forget
        return 0
    fi
    for repo in "${!repos[@]}"; do
        told=true
        if [[ -n "${_NYIA_RWL_IDENT["$repo"]+x}" ]] && ! _nyia_ws_rwl_same_dir "$repo"; then
            nyia_escape_text "$repo/.nyiakeeper"
            printf 'Warning: %s was replaced or written during this workspace session (rw+local member). Check it before a local launch of this repo.\n' "$REPLY" >&2
        fi
        now=""
        while IFS= read -r p; do
            [[ -n "$p" ]] || continue
            if [[ -e "$repo/$p" || -L "$repo/$p" ]]; then now+="${now:+, }$p"; fi
        done <<<"${_NYIA_RWL_ABSENT["$repo"]:-}"
        if [[ -n "$now" ]]; then
            nyia_escape_text "$repo"
            if ! printf 'Warning: %s (rw+local member): %s appeared during this workspace session. A workspace session could have written them: check them before a local launch of this repo.\n' "$REPLY" "$now" >&2 \
                || ! _nyia_ws_rwl_can_tell; then
                told=false
            fi
        fi
        [[ "$told" == true ]] || continue   # the record stays: the next local launch stops once
        [[ -z "${_NYIA_RWL_RECORD["$repo"]:-}" ]] || rm -f -- "${_NYIA_RWL_RECORD["$repo"]}"
        while IFS= read -r old; do
            [[ -n "$old" ]] && _nyia_ws_rwl_pid_of "$old" || continue
            # an older record of THIS pid is a dead launcher's too (the pid was reused): kill -0 would say alive
            [[ "$REPLY" == "$$" ]] || ! kill -0 "$REPLY" 2>/dev/null || continue
            rm -f -- "$old"
        done <<<"${_NYIA_RWL_MERGED["$repo"]:-}"
    done
    _nyia_ws_rwl_forget
    return 0
}

# _nyia_ws_rwl_forget — the launch's in-memory state, container names included (a name never carries into a
# later launch).
_nyia_ws_rwl_forget() {
    _NYIA_RWL_IDENT=(); _NYIA_RWL_ABSENT=(); _NYIA_RWL_RECORD=(); _NYIA_RWL_MERGED=(); _NYIA_RWL_EMPTY=()
    _NYIA_RWL_CONTAINER=""; _NYIA_RWL_CONTAINER_BAD=""
}

# _nyia_ws_rwl_container_may_live — Plan 456 R1: 0 when the session container of this launch still exists
# or cannot be told (an unusable name, docker missing or failing); 1 when the launch never reached
# `docker run`, or Docker answered that no such container exists. The dots of the name are escaped (the
# filter is a regular expression).
_nyia_ws_rwl_container_may_live() {
    local out name
    [[ "$_NYIA_RWL_CONTAINER_BAD" != true ]] || return 0
    [[ -n "$_NYIA_RWL_CONTAINER" ]] || return 1
    name="${_NYIA_RWL_CONTAINER//./\\.}"
    out="$(docker ps -aq --filter "name=^${name}\$" 2>/dev/null)" || return 0
    [[ -n "$out" ]]
}

# nyia_ws_rwl_pending_check <project> — R6 (R5-MF2), at a local launch, before its container starts: a
# record still present means a workspace session's end check has not run yet (still running) or never ran
# (killed), or its warning reached no terminal. When one of its paths now exists the launch stops ONCE,
# naming them, and those names leave the record (removed when empty); a record with nothing found stays as
# it is, so a later plant still stops a later local launch. Every run dir candidate is looked in (the
# workspace launch avoided its own mounts, so it may have used another one); nothing is created. 1 = stop.
nyia_ws_rwl_pending_check() {
    local key run d f p found="" left hit REPLY
    key="$(_nyia_project_state_key "$1" 2>/dev/null)" || return 0
    while IFS= read -r run; do
        d="$run/project-$key"
        _nyia_private_dir_status "$run" && _nyia_private_dir_status "$d" || continue
        for f in "$d/$_NYIA_RWL_PENDING_PREFIX"*; do
            [[ -f "$f" && ! -L "$f" ]] || continue
            left=""; hit=false
            while IFS= read -r p; do
                if [[ -e "$1/$p" || -L "$1/$p" ]]; then
                    hit=true
                    [[ ", $found, " == *", $p, "* ]] || found+="${found:+, }$p"
                else
                    left+="$p"$'\n'
                fi
            done < <(_nyia_ws_rwl_read_record "$f")
            [[ "$hit" == true ]] || continue   # nothing planted (yet): the record stays as it is
            if [[ -z "$left" ]]; then rm -f -- "$f"; else _nyia_ws_write_private "$f" "${left%$'\n'}" || true; fi   # Plan 456 R2: a failed rewrite keeps the old record (atomic: untouched)
        done
    done < <(_nyia_run_dir_candidates)
    [[ -n "$found" ]] || return 0
    _nyia_ws_err "Nyia refuses to start (once): $found appeared in this repo during a workspace session (rw+local member) whose end-of-session check has not run, did not finish, or reached no terminal. A workspace session could have written them. Check them, then launch again: the next launch goes on."
    return 1
}

# nyia_ws_consolidated_env_args — for both env sites (dynamic docker_env_args). Nothing in other modes.
nyia_ws_consolidated_env_args() {
    [[ "${NYIA_WS_CONSOLIDATED:-}" == true ]] || return 0
    docker_env_args+=(-e NYIA_WORKSPACE_CONSOLIDATED=true)
    docker_env_args+=(-e NYIA_WORKSPACE_HIDDEN_PATHS="$(nyia_member_override_paths)")
}

# === THE FINGERPRINT GATE (Plan 376 R4, R4c, R4d) ===
# A read-only bind stops an edit during a session. This catches what a bind cannot: a conf in a new
# subfolder, one shipped by a clone, one planted before the upgrade.

_NYIA_WS_TRUST_NAME="workspace-conf"

# nyia_workspace_trust_payload <conf_digest> — R4c: the ONLY producer of what gets recorded, from the
# last parse. Holding the resolved paths means a symlink retargeted later changes the record, so it
# asks again with identical conf bytes. Paths use nyia_escape_text: one entry per line, injective.
nyia_workspace_trust_payload() {
    local i REPLY
    printf 'workspace-trust-v1\n%s\n' "$1"
    for (( i = 0; i < ${#_WS_P_REPOS[@]}; i++ )); do
        nyia_escape_text "${_WS_P_REPOS[i]}"
        printf '%s %s\n' "$(_nyia_ws_mode_label "$i")" "$REPLY"
    done
}

# _nyia_ws_mode_label <i> — the mode of the last parse's line <i> as the user wrote it: ro, rw or rw+local.
_nyia_ws_mode_label() {
    if [[ "${_WS_P_LOCAL[$1]:-false}" == true ]]; then printf 'rw+local'; else printf '%s' "${_WS_P_MODES[$1]}"; fi
}

# _nyia_ws_approval_status <project> <digest> — 0 exact template or matching record, 1 differs,
# 2 no record, 3 could not tell. Uses the last parse.
_nyia_ws_approval_status() {
    local payload rc=0
    nyia_workspace_conf_is_template "$2" && return 0
    payload="$(nyia_workspace_trust_payload "$2")" || return 3
    nyia_trust_record_check "$1" "$_NYIA_WS_TRUST_NAME" <<<"$payload" || rc=$?
    return "$rc"
}

# _nyia_ws_record <project> <digest> — record the last parse as approved.
_nyia_ws_record() {
    local payload
    payload="$(nyia_workspace_trust_payload "$2")" || return 3
    nyia_trust_record_put "$1" "$_NYIA_WS_TRUST_NAME" <<<"$payload"
}

# nyia_workspace_approve <project> — record the conf as it is now (no prompt: the caller has asked).
nyia_workspace_approve() {
    _nyia_ws_read "$1" || return 1
    _nyia_ws_parse_text "$_WS_R_TEXT" || return 1
    _nyia_ws_record "$1" "$_WS_R_DIGEST"
}

# _nyia_ws_show_other_lines <text> — every line that is neither a repository (those are shown resolved)
# nor a line of the template, escaped: a planted comment is what the user is asked about too.
_nyia_ws_show_other_lines() {
    local line REPLY
    local -A tmpl=()
    while IFS= read -r line; do tmpl["x$line"]=1; done < <(nyia_workspace_conf_template)
    while IFS= read -r line || [[ -n "$line" ]]; do
        _nyia_ws_line_is_active "$line" && continue
        [[ -n "$REPLY" && -z "${tmpl["x$line"]+x}" ]] || continue
        nyia_escape_text "$line"
        echo "  line: $REPLY" >&2
    done <<<"$1"
}

# _nyia_ws_show_for_approval <project> <text> — the resolved list and the other lines, escaped.
_nyia_ws_show_for_approval() {
    local i REPLY
    nyia_escape_text "$1/$_NYIA_WS_CONF_REL"
    echo "Nyia Keeper: $REPLY is new or changed since you last approved it. A container could have written it." >&2
    echo "  It says the next session mounts:" >&2
    for (( i = 0; i < ${#_WS_P_REPOS[@]}; i++ )); do
        nyia_escape_text "${_WS_P_REPOS[i]}"
        echo "  $(_nyia_ws_mode_label "$i") $REPLY" >&2
    done
    (( ${#_WS_P_REPOS[@]} > 0 )) || echo "  (no repositories)" >&2
    # Plan 460 R1: claude sessions mark these repositories trusted in Claude's settings (no prompt per launch).
    (( ${#_WS_P_REPOS[@]} == 0 )) || echo "  Claude will also trust these repositories (saved in Claude's global settings)." >&2
    # Shown explicitly: the template's own directive lines are not listed below.
    (( ${#_WS_P_REPOS[@]} == 0 )) || echo "  consolidated=$_WS_P_CONSOLIDATED" >&2
    _nyia_ws_show_other_lines "$2"
}

# _nyia_ws_can_ask — both ends are a terminal. A seam for the tests.
# Plan 386: one shared test (lib/cli-parser.sh nyia_terminal_can_ask): an unattended run never prompts, terminal or not.
_nyia_ws_can_ask() { if declare -F nyia_terminal_can_ask >/dev/null 2>&1; then nyia_terminal_can_ask; else [[ -t 0 && -t 2 ]]; fi; }

# _nyia_ws_confirm <question> — y or yes, anything else is no.
_nyia_ws_confirm() {
    local answer=""
    printf '%s [y/N] ' "$1" >&2
    IFS= read -r answer || return 1
    case "$answer" in y|Y|yes|YES|Yes) return 0 ;; esac
    return 1
}

# _nyia_ws_ask_approval <project> <digest> <text> — OWNER-2: no terminal refuses, with the one-time fix.
_nyia_ws_ask_approval() {
    _nyia_ws_show_for_approval "$1" "$3"
    if ! _nyia_ws_can_ask; then
        nyia_refuse_no_terminal "$1/$_NYIA_WS_CONF_REL" "it decides which folders a session can reach, and it is new or changed since you last approved it" \
            "$(printf 'cd %q && nyia workspace edit' "$1")"
        return $?
    fi
    _nyia_ws_confirm "Use this workspace.conf?" || { _nyia_ws_err "Refused: nothing was mounted. Check or fix: nyia workspace edit"; return 1; }
    _nyia_ws_record "$1" "$2" && return 0
    _nyia_ws_err "Nyia refuses to start: the approval could not be recorded."
    return 1
}

# _nyia_ws_refuse_read <status> <project> — R2, R4d: a conf the launch cannot read refuses the launch;
# ignoring it would silently drop the user's repos.
_nyia_ws_refuse_read() {
    local why="is a link, has a second hard link, is not a regular file, is over 64 KiB, or cannot be read"
    [[ "$1" != 2 ]] || why="contains a NUL byte"
    [[ "$1" != 3 ]] || why="cannot be fingerprinted (no working sha256sum or shasum)"
    _nyia_ws_err "Nyia refuses to start: $2/$_NYIA_WS_CONF_REL $why. Fix it on the host, then launch again."
}

# _nyia_ws_decide <project> — read, parse, confine, approve; every path that is not 0 refuses.
_nyia_ws_decide() {
    local rc=0
    _nyia_ws_read "$1" || rc=$?
    (( rc == 0 )) || { _nyia_ws_refuse_read "$rc" "$1"; return 1; }
    [[ "$_WS_R_PRESENT" == true ]] || { _WS_P_REPOS=(); _WS_P_LEXICAL=(); _WS_P_MODES=(); _WS_P_LOCAL=(); return 0; }
    _nyia_ws_parse_text "$_WS_R_TEXT" || return 1
    verify_workspace_repos "$1" _WS_P_REPOS _WS_P_MODES || return 1
    if [[ "$_WS_P_CONSOLIDATED" == true ]]; then _nyia_ws_consolidated_check "$1" || return 1
    else _nyia_ws_check_stale_markers || return 1; fi
    _nyia_ws_approval_status "$1" "$_WS_R_DIGEST" || rc=$?
    case "$rc" in
        0) return 0 ;;
        1|2) _nyia_ws_ask_approval "$1" "$_WS_R_DIGEST" "$_WS_R_TEXT" ;;
        *) _nyia_ws_err "Nyia refuses to start: the approval record for this workspace.conf could not be checked."; return 1 ;;
    esac
}

# nyia_workspace_gate <project> — the launch's one decision, before any branch handling. Sets
# WORKSPACE_MODE, WORKSPACE_REPOS, WORKSPACE_REPO_MODES and the snapshot (R4d): from here on no consumer
# reads the file. 1 = refuse the launch.
nyia_workspace_gate() {
    NYIA_WS_SNAP_PROJECT=""
    WORKSPACE_MODE=false; WORKSPACE_REPOS=(); WORKSPACE_REPO_MODES=()
    NYIA_WS_CONSOLIDATED=false; _WS_P_CONSOLIDATED=false
    NYIA_WS_LOCAL=()
    _nyia_ws_decide "$1" || return $?
    NYIA_WS_SNAP_PRESENT="$_WS_R_PRESENT"; NYIA_WS_SNAP_TEXT="$_WS_R_TEXT"; NYIA_WS_SNAP_DIGEST="$_WS_R_DIGEST"
    NYIA_WS_SNAP_REPOS=(${_WS_P_REPOS[@]+"${_WS_P_REPOS[@]}"})
    NYIA_WS_SNAP_LEXICAL=(${_WS_P_LEXICAL[@]+"${_WS_P_LEXICAL[@]}"})
    NYIA_WS_SNAP_PROJECT="$1"
    if (( ${#_WS_P_REPOS[@]} > 0 )); then
        WORKSPACE_MODE=true
        WORKSPACE_REPOS=("${_WS_P_REPOS[@]}"); WORKSPACE_REPO_MODES=("${_WS_P_MODES[@]}")
    fi
    NYIA_WS_CONSOLIDATED="$_WS_P_CONSOLIDATED"
    # Plan 452 R1: the flag counts only in a consolidated workspace; elsewhere `rw+local` is plain `rw`.
    local i
    if [[ "$NYIA_WS_CONSOLIDATED" == true ]]; then
        for (( i = 0; i < ${#_WS_P_REPOS[@]}; i++ )); do
            if [[ "${_WS_P_LOCAL[i]:-false}" == true && "${_WS_P_MODES[i]}" == rw ]]; then NYIA_WS_LOCAL["${_WS_P_REPOS[i]}"]=true; fi
        done
    fi
    [[ "$NYIA_WS_CONSOLIDATED" != true ]] || _nyia_ws_consolidated_apply "$1"
}

# _nyia_ws_file_matches_snapshot — the conf on disk is what was approved. Absent at the snapshot: the
# mount step may have created the template since, which is the only other acceptable state.
# Decision (376, identity): bytes are compared, not the inode. Trust covers bytes and real paths, so an
# identical-byte replacement changes nothing that was approved; the P1 reread refuses a link or a
# second name, and any write after `docker run` meets the gate at the next launch.
_nyia_ws_file_matches_snapshot() {
    _nyia_ws_read "$NYIA_WS_SNAP_PROJECT" || return 1
    if [[ "$NYIA_WS_SNAP_PRESENT" == true ]]; then
        [[ "$_WS_R_PRESENT" == true && "$_WS_R_DIGEST" == "$NYIA_WS_SNAP_DIGEST" ]]
    else
        [[ "$_WS_R_PRESENT" == false ]] || nyia_workspace_conf_is_template "$_WS_R_DIGEST"
    fi
}

# nyia_workspace_snapshot_recheck — R4d, the last check before `docker run` (from
# nyia_recheck_mount_sources): the file and each repo's real path are still what was approved.
nyia_workspace_snapshot_recheck() {
    local i p real
    [[ -n "${NYIA_WS_SNAP_PROJECT:-}" ]] || return 0
    _nyia_ws_file_matches_snapshot || {
        _nyia_ws_err "Nyia refuses to start: workspace.conf changed during launch. Run again."; return 1; }
    for (( i = 0; i < ${#NYIA_WS_SNAP_REPOS[@]}; i++ )); do
        real="${NYIA_WS_SNAP_REPOS[i]}"
        p="$(nyia_physical_path "${NYIA_WS_SNAP_LEXICAL[i]}")" || p=""
        [[ "$p" == "$real" && "$(nyia_physical_path "$real")" == "$real" ]] && continue
        _nyia_ws_err "Nyia refuses to start: the workspace repo $real changed during launch. Run again."
        return 1
    done
    # R7: a link planted after the mounts were built, by a session still running, would redirect a bind.
    [[ "${NYIA_WS_CONSOLIDATED:-}" == true ]] || return 0
    for (( i = 0; i < ${#NYIA_WS_SNAP_REPOS[@]}; i++ )); do
        _nyia_ws_check_member_paths "${NYIA_WS_SNAP_REPOS[i]}" || return 1
    done
    nyia_ws_rwl_recheck   # Plan 452 R6: each pre-created .nyiakeeper is still the dir that was masked
}

# nyia_workspace_trusted <project> — for read-only commands (exclusions listing, git history): 0 when
# the conf is an approved workspace. They never prompt: an unapproved conf is a plain project, plus a
# notice (a planted conf must not steer what they read or report).
nyia_workspace_trusted() {
    local rc=0
    _nyia_ws_read "$1" || rc=$?
    if (( rc == 0 )); then
        [[ "$_WS_R_PRESENT" == true ]] || return 1
        _nyia_ws_has_repo_line "$_WS_R_TEXT" || return 1
        _nyia_ws_parse_text "$_WS_R_TEXT" 2>/dev/null || rc=1
    fi
    if (( rc == 0 )); then _nyia_ws_approval_status "$1" "$_WS_R_DIGEST" || rc=$?; fi
    (( rc != 0 )) || return 0
    _nyia_ws_err "Notice: $1/$_NYIA_WS_CONF_REL is not approved or not readable, so this is treated as a plain project. Approve it: nyia workspace edit"
    return 1
}

# === nyia workspace init AND edit (Plan 376 R4a, R4b; command moved by Plan 407) ===

# _nyia_ws_only_comments <text> — 0 when every line is blank or a comment. Stricter than R0b's rule: a
# directive is the user's setting, and init would erase it.
_nyia_ws_only_comments() {
    local line REPLY
    while IFS= read -r line || [[ -n "$line" ]]; do
        _nyia_ws_trim "$line"
        [[ -z "$REPLY" || "$REPLY" == \#* ]] || return 1
    done <<<"$1"
}

# nyia_workspace_init <project> — R4b. Rewrites a comment-only conf in place (same inode: a running
# session's bind stays attached); the written template is exempt, so no record is needed.
nyia_workspace_init() {
    local rc=0
    _nyia_ws_read "$1" || rc=$?
    (( rc == 0 )) || { _nyia_ws_refuse_read "$rc" "$1"; return 1; }
    # A shipped template (the launch writes one in every project) holds directives but no setting of
    # the user's: init may replace it, e.g. an old template by the current one.
    if ! _nyia_ws_only_comments "$_WS_R_TEXT" && ! nyia_workspace_conf_is_template "$_WS_R_DIGEST"; then
        _nyia_ws_err "$1/$_NYIA_WS_CONF_REL already has settings. Change them with: nyia workspace edit"
        return 1
    fi
    nyia_safe_mkdir_control_dir "$1/.nyiakeeper" || return 1
    nyia_workspace_conf_template | nyia_safe_write_under "$1" "$_NYIA_WS_CONF_REL"
}

# _nyia_ws_edit_precheck <project> — before a host editor parses the file (vim modelines): a conf that
# fails R4 is shown escaped and needs a y. Read errors stop here.
_nyia_ws_edit_precheck() {
    local rc=0 line REPLY
    _nyia_ws_read "$1" || rc=$?
    (( rc == 0 )) || { _nyia_ws_refuse_read "$rc" "$1"; return 1; }
    if _nyia_ws_parse_text "$_WS_R_TEXT" 2>/dev/null; then
        rc=0; _nyia_ws_approval_status "$1" "$_WS_R_DIGEST" || rc=$?
        (( rc == 0 )) && return 0
    fi
    echo "Nyia Keeper: this workspace.conf is not approved. An editor reads it as it opens. Its content:" >&2
    while IFS= read -r line || [[ -n "$line" ]]; do
        nyia_escape_text "$line"
        echo "  $REPLY" >&2
    done <<<"$_WS_R_TEXT"
    _nyia_ws_confirm "Open it in your editor?"
}

# _nyia_ws_run_editor <dir> <file> — the editor from the user's environment, never project config, and
# run from the private dir: an .exrc or .editorconfig in the project is planted text too.
_nyia_ws_run_editor() {
    local -a cmd=()
    read -r -a cmd <<<"${VISUAL:-${EDITOR:-vi}}"
    ( cd -- "$1" && "${cmd[@]}" "$2" )
}

# _nyia_ws_validate_edit <project> <file> — R0c and R5 on the edited copy; sets _WS_R_*, _WS_P_*.
_nyia_ws_validate_edit() {
    local rc=0 size
    size="$(wc -c < "$2")" || return 1
    (( size <= 65536 )) || { _nyia_ws_err "workspace.conf is over 64 KiB"; return 1; }
    _nyia_ws_read_tmp "$2" || rc=$?
    (( rc == 0 )) || { _nyia_ws_err "workspace.conf contains a NUL byte or cannot be fingerprinted"; return 1; }
    _nyia_ws_parse_text "$_WS_R_TEXT" || return 1
    verify_workspace_repos "$1" _WS_P_REPOS _WS_P_MODES || return 1
    [[ "$_WS_P_CONSOLIDATED" != true ]] || _nyia_ws_consolidated_check "$1"
}

# _nyia_ws_save_edit <project> <file> <original_digest> — in place (same inode, N12), then the record.
# WHY recheck the file: someone may have written it while the editor was open, and nothing was approved
# against that content. On success _WS_R_* holds the edit again for the record.
_nyia_ws_save_edit() {
    _nyia_ws_read "$1" || { _nyia_ws_err "workspace.conf can no longer be read safely; nothing written."; return 1; }
    if [[ "$_WS_R_DIGEST" != "$3" ]]; then
        _nyia_ws_err "workspace.conf changed while you were editing; nothing written. Run nyia workspace edit again."
        return 1
    fi
    _nyia_ws_validate_edit "$1" "$2" || return 1
    nyia_safe_write_under "$1" "$_NYIA_WS_CONF_REL" < "$2" || return 1
    _nyia_ws_record "$1" "$_WS_R_DIGEST" && return 0
    _nyia_ws_err "workspace.conf was saved, but the approval could not be recorded: the next launch asks."
    return 1
}

# _nyia_ws_approve_unchanged <project> <digest> — the editor closed with no change. A launch without a terminal sends the
# user here to approve the file, so one that is not approved is shown and asked about (Plan 509 R16). WHY the second read:
# only the bytes that were shown may be recorded.
_nyia_ws_approve_unchanged() {
    local rc=0
    _nyia_ws_read "$1" && [[ "$_WS_R_DIGEST" == "$2" ]] || { _nyia_ws_err "workspace.conf changed while the editor was open; nothing approved. Run the command again."; return 1; }
    _nyia_ws_approval_status "$1" "$2" || rc=$?
    if (( rc == 0 )); then echo "No change; nothing written." >&2; return 0; fi
    _nyia_ws_parse_text "$_WS_R_TEXT" || return 1
    _nyia_ws_show_for_approval "$1" "$_WS_R_TEXT"
    _nyia_ws_confirm "Approve this file as it is?" || { echo "Not approved; nothing written." >&2; return 1; }
    _nyia_ws_record "$1" "$2" || { _nyia_ws_err "The approval could not be recorded."; return 1; }
    echo "Approved." >&2
}

# _nyia_ws_edit_loop <project> <dir> <file> <original_digest> — edit, validate, offer a re-edit or abort.
# WHY the check after the editor: a save may rename or delete the private copy, or leave a link there;
# none of those is an edit Nyia can read, and a bare redirect would only show a shell error.
_nyia_ws_edit_loop() {
    local now
    while :; do
        if ! _nyia_ws_run_editor "$2" "$3" || [[ -L "$3" || ! -f "$3" ]]; then
            _nyia_ws_err "The editor failed; nothing written."
            return 1
        fi
        now="$(_nyia_trust_digest < "$3")" || return 1
        if [[ "$now" == "$4" ]]; then _nyia_ws_approve_unchanged "$1" "$4"; return $?; fi
        _nyia_ws_validate_edit "$1" "$3" && break
        _nyia_ws_confirm "Edit again? (no = abort, nothing written)" || return 1
    done
    _nyia_ws_save_edit "$1" "$3" "$4"
}

# nyia_workspace_edit <project> — R4a: a private copy in the state dir, so the session's read-only bind
# is not disturbed and the file changes only once it is valid.
nyia_workspace_edit() {
    local project="$1" state tmp rc=0 digest
    if ! _nyia_ws_can_ask; then
        _nyia_ws_err "nyia workspace edit needs a terminal. Nothing was changed."
        return "$NYIA_RC_APPROVAL_MISSING"
    fi
    nyia_safe_mkdir_control_dir "$project/.nyiakeeper" || return 1
    if [[ ! -e "$project/$_NYIA_WS_CONF_REL" && ! -L "$project/$_NYIA_WS_CONF_REL" ]]; then
        nyia_workspace_conf_template | nyia_safe_write_under "$project" "$_NYIA_WS_CONF_REL" || return 1
    fi
    _nyia_ws_edit_precheck "$project" || return 1
    digest="$_WS_R_DIGEST"
    state="$(nyia_project_state_dir "$project")" || return 1
    tmp="$(mktemp "$state/workspace-edit.XXXXXX")" || return 1
    printf '%s' "$_WS_R_TEXT" | nyia_safe_write_file "$tmp" "private copy" || { rm -f -- "$tmp"; return 1; }
    _nyia_ws_edit_loop "$project" "$state" "$tmp" "$digest" || rc=$?
    rm -f -- "$tmp"
    return "$rc"
}

# === THE CLEAN-STATE CHECK (Plan 376) ===

# nyia_clean_state_status <repo> — `git status --porcelain`, minus an untracked workspace.conf that is
# exactly the template. WHY: Nyia creates that file itself at every first launch, so counting it would
# make a clean repo look dirty and make branch sync refuse a member repo at the next launch. Any other
# content stays visible: then it is the user's, or a planted conf.
nyia_clean_state_status() {
    local out line kept="" rc=0
    out="$(nyia_host_git "$1" status --porcelain 2>/dev/null)" || return $?
    _nyia_ws_read "$1" || rc=$?
    if (( rc != 0 )) || [[ "$_WS_R_PRESENT" != true ]] || ! nyia_workspace_conf_is_template "$_WS_R_DIGEST"; then
        printf '%s' "$out"
        return 0
    fi
    while IFS= read -r line; do
        [[ "$line" == "?? .nyiakeeper/workspace.conf" ]] || kept+="$line"$'\n'
    done <<<"$out"
    printf '%s' "${kept%$'\n'}"
}

# Plan 496: the chief-of-staff role's read-only copy of the members' Nyia files (a sibling lib).
declare -f nyia_cos_view_build >/dev/null 2>&1 || source "$(dirname "${BASH_SOURCE[0]}")/cos-member-view.sh" 2>/dev/null || true
