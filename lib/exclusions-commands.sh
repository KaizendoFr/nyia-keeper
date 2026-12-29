#!/usr/bin/env bash
# SPDX-License-Identifier: AGPL-3.0-or-later OR Proprietary
# Copyright (c) 2024 Nyia Keeper Contributors
# Exclusions subcommand implementations for nyia
# Provides commands for managing mount exclusions

# Source shared cache utilities first
# Keyed on a function the lib never exports: it exports get_exclusions_config_mtime, so a
# child bash would inherit that one alone and skip the rest (the safe writers).
# Plan 375: all host git goes through nyia_host_git (a sibling in both layouts).
declare -f nyia_host_git >/dev/null 2>&1 || source "$(dirname "${BASH_SOURCE[0]}")/host-git.sh" 2>/dev/null || true

if ! declare -f nyia_safe_write_under >/dev/null 2>&1; then
    source "$(dirname "${BASH_SOURCE[0]}")/exclusions-cache-utils.sh" 2>/dev/null || true
fi

# Standard bash 4.0+ associative arrays (no compatibility layer needed)

# Ensure mount-exclusions library is loaded
if ! declare -f get_exclusion_patterns >/dev/null 2>&1; then
    source "$(dirname "${BASH_SOURCE[0]}")/mount-exclusions.sh" 2>/dev/null || {
        echo "❌ Error: Could not load mount-exclusions library" >&2
        exit 1
    }
fi

# Plan 490: `nyia exclusions audit` (Gitleaks) lives in a sibling file, in every layout.
if ! declare -f exclusions_audit >/dev/null 2>&1 && ! source "$(dirname "${BASH_SOURCE[0]}")/exclusions-audit.sh" 2>/dev/null; then
    exclusions_audit() { echo "Error: nyia exclusions audit could not load its library (exclusions-audit.sh is missing or broken): reinstall Nyia Keeper" >&2; return 1; }
fi

# get_find_case_args comes from mount-exclusions.sh (Plan 373 N6): a copy here without
# the WSL2/NTFS branch overrode it for a whole launch (auto-init sources this file).

# Color functions if not already defined
if ! declare -f print_header >/dev/null 2>&1; then
    print_header() { printf '\033[1m%s\033[0m\n' "$1"; }
    print_success() { printf '\033[32m✅ %s\033[0m\n' "$1"; }
    declare -f print_warning >/dev/null 2>&1 || print_warning() { printf '⚠️  %s\n' "$1"; }
    print_error() { printf '\033[31m❌ %s\033[0m\n' "$1" >&2; }
    print_info() { printf '\033[37m📍 %s\033[0m\n' "$1"; }
fi

# Get project path with validation
get_project_path() {
    local path="${1:-$(pwd)}"
    [[ -d "$path" ]] || { echo "❌ Directory not found: $path" >&2; exit 1; }
    realpath "$path"
}

# === WORKSPACE DETECTION FOR EXCLUSION COMMANDS ===

# Source workspace library if available and not already loaded
if ! declare -f is_workspace >/dev/null 2>&1; then
    source "$(dirname "${BASH_SOURCE[0]}")/workspace.sh" 2>/dev/null || true
fi

# Returns workspace repos and modes for a project path, or empty if not workspace.
# Usage: get_workspace_repos_for_exclusions "$project_path"
# Sets: _WS_REPOS array, _WS_MODES array (empty if not workspace)
get_workspace_repos_for_exclusions() {
    local project_path="$1"
    _WS_REPOS=()
    _WS_MODES=()

    if ! declare -f is_workspace >/dev/null 2>&1; then
        return 0
    fi

    # Plan 376 R13: a read-only command never prompts; an unapproved conf is a plain project.
    if ! nyia_workspace_trusted "$project_path"; then
        return 0
    fi

    if declare -f parse_workspace_repos >/dev/null 2>&1; then
        mapfile -t _WS_REPOS < <(parse_workspace_repos "$project_path")
        mapfile -t _WS_MODES < <(parse_workspace_modes "$project_path")
    fi
}

# _exclusions_repo_conf <workspace root> <repo> — REPLY = the exclusions file a launch reads for that member (Plan 498 R6):
# in a consolidated workspace the one kept at the root, not a file the member may still hold. nyia_ws_load_consolidated
# must have run. A link is never read: REPLY is then a path that does not exist.
_exclusions_repo_conf() {
    local conf="$2/.nyiakeeper/exclusions.conf"
    if [[ "${NYIA_WS_CONSOLIDATED:-}" == true ]]; then
        if nyia_member_id "$2"; then conf="$1/.nyiakeeper/projects/$REPLY/exclusions.conf"; else conf=""; fi
    fi
    [[ ! -L "$conf" ]] || conf=""
    REPLY="$conf"
}

# === LIST: a rendering of the mount scan (Plan 373, R3/R5) ===
# `list` used to run its own, divergent scan and to WRITE the cache with it, so a launch
# within the TTL hid what `list` found, not what the mount scan finds (F2/F3). It now
# renders exclusion_preview_scan (the mount's scan, nothing written) for the root and
# for every workspace repo.

# exclusions_list [path] [--recreate] [--deep] [-h|--help] — what the next launch hides,
# root and workspace repos. --recreate first rebuilds the cache with the mount's own
# scan. --deep lists once what a deep scan (dependency dirs too) would hide; it writes
# nothing, so it cannot be combined with --recreate.
exclusions_list() {
    local project_path="" recreate=false deep=false
    while [[ $# -gt 0 ]]; do
        case "$1" in
            --recreate) recreate=true ;;
            --deep) deep=true ;;
            -h|--help) _exclusions_list_usage; return 0 ;;
            -*) print_error "Unknown option for 'exclusions list': $1"; _exclusions_list_usage >&2; return 1 ;;
            *) _exclusions_list_take_path "$1" || return 1 ;;
        esac
        shift
    done
    project_path=$(get_project_path "$project_path")
    _exclusions_list_deep_ok "$deep" "$recreate" || return 1
    local EXCLUSION_SCAN_MODE="${EXCLUSION_SCAN_MODE:-}"
    [[ "$deep" == true ]] && EXCLUSION_SCAN_MODE=deep
    if [[ "$recreate" == "true" ]]; then
        _exclusions_recreate_cache "$project_path" || return 1
    fi
    _exclusions_list_project "$project_path"
}

# _exclusions_list_deep_ok <deep> <recreate> — 1 (with the reason) for --deep --recreate:
# the cache follows the launch's scan mode, and --deep is a one-off look.
_exclusions_list_deep_ok() {
    [[ "$1" == true && "$2" == true ]] || return 0
    print_error "--deep and --recreate cannot be combined: the cache follows the launch's scan mode. To make launches deep, set $EXCL_DEEP_SCAN_KEY=true in $(exclusion_deep_scan_conf)"
    return 1
}

# _exclusions_list_take_path <arg> — sets the caller's project_path; a second path is
# an error (QA phase D: `list a b` listed `a` and dropped `b` without a word).
_exclusions_list_take_path() {
    if [[ -n "$project_path" ]]; then
        print_error "'exclusions list' takes one path; unexpected argument: $1"
        _exclusions_list_usage >&2
        return 1
    fi
    project_path="$1"
}

_exclusions_list_usage() {
    cat << 'USAGE'
Usage: nyia exclusions list [path] [--recreate | --deep]

Show what the next launch hides (root and every workspace repo).
Without --recreate, list never writes anything.
  --recreate   Rebuild .nyiakeeper/.excluded-files.cache now with the launch's own scan
               (the list the container reads; every launch scans and rewrites it).
               Like a launch, it also creates the missing control files
               (.nyiakeeper/exclusions.conf and .cache-meta)
  --deep       Also search inside dependency dirs (node_modules, vendor, .venv ...),
               once, and show what is found there. Launches do this only with
               NYIA_EXCLUSIONS_DEEP_SCAN=true in ~/.config/nyiakeeper/config/nyia.conf
               (host only; a fresh scan of a large node_modules takes 1-2 s more)
  -h, --help   Show this help
USAGE
}

# _exclusions_recreate_cache <project> — the launch's own scan, written by the launch's
# safe writer (in place). With exclusions disabled it still writes the real scan, and says
# launches are disabled. Workspace repos have no cache: the root only.
_exclusions_recreate_cache() {
    local -a VOLUME_ARGS=()
    local was_enabled="$ENABLE_MOUNT_EXCLUSIONS" files dirs
    local ENABLE_MOUNT_EXCLUSIONS=true
    if ! create_volume_args "$1" /workspace || [[ "$EXCLUSION_CACHE_WRITTEN" != "true" ]]; then
        print_error "Exclusions cache not rebuilt (see above); a launch rescans instead"
        return 1
    fi
    files="$(exclusion_hidden_paths /workspace | grep -c $'^file\t' || true)"
    dirs="$(exclusion_hidden_paths /workspace | grep -c $'^dir\t' || true)"
    echo "Rebuilt exclusions cache: $files files, $dirs dirs hidden -> .nyiakeeper/.excluded-files.cache"
    if [[ "$was_enabled" != "true" ]]; then
        echo "note: exclusions are disabled for launches of this project"
    fi
    echo ""
}

# _exclusions_list_project <project> — the full listing (header, root, repos, notes).
_exclusions_list_project() {
    local project_path="$1"
    print_workspace_info_header "$project_path"
    print_header "📋 Files excluded in: $project_path"
    echo "============================================="
    if [[ "$ENABLE_MOUNT_EXCLUSIONS" != "true" ]]; then
        print_info "Exclusions disabled - no files would be excluded"
        return 0
    fi
    _exclusions_list_root "$project_path" || return 1
    _exclusions_list_workspace_repos "$project_path" || return 1
    print_git_history_warning "$project_path"
}

# _exclusions_collect <base> <container_path> — preview-scan <base>. Sets _LIST_HIDDEN
# (sorted "kind<TAB>rel" lines), _LIST_FILES and _LIST_DIRS. 1 when a launch would be
# refused. VOLUME_ARGS is local: a caller's (a launch's) array is never touched.
_exclusions_collect() {
    local -a VOLUME_ARGS=()
    _LIST_HIDDEN="" _LIST_FILES=0 _LIST_DIRS=0
    exclusion_preview_scan "$1" "$2" || return 1
    _LIST_HIDDEN="$(exclusion_hidden_paths "$2" | LC_ALL=C sort -u)"
    _LIST_FILES="$(grep -c $'^file\t' <<< "$_LIST_HIDDEN" || true)"
    _LIST_DIRS="$(grep -c $'^dir\t' <<< "$_LIST_HIDDEN" || true)"
    _LIST_WARNINGS=("${EXCLUSION_OD1_WARNINGS[@]}")
    od1_more_line   # the capped rest (phase D SF2)
    [[ -z "$REPLY" ]] || _LIST_WARNINGS+=("$REPLY")
    return 0
}

# _exclusions_print_od1_warnings — the `!` lines the scan could not apply (OD-1), always.
_exclusions_print_od1_warnings() {
    local w
    (( ${#_LIST_WARNINGS[@]} )) || return 0
    echo ""
    for w in "${_LIST_WARNINGS[@]}"; do echo "  ⚠️  Warning: $w"; done   # escaped by the scan
}

# _exclusions_print_hidden <kind> <icon> <suffix> [all|out|in] — the _LIST_HIDDEN paths of
# one kind; out/in: only those outside / inside a dependency dir (the deep scan's part).
_exclusions_print_hidden() {
    local kind rel where="${4:-all}"
    while IFS=$'\t' read -r kind rel; do
        [[ "$kind" == "$1" ]] || continue
        if [[ "$where" != all ]]; then
            if exclusion_in_dependency_dir "$rel"; then [[ "$where" == in ]] || continue
            else [[ "$where" == out ]] || continue; fi
        fi
        nyia_display_safe "$rel"   # passed the name guard; bidi controls still escaped
        printf '  %s %s%s\n' "$2" "$REPLY" "$3"
    done <<< "$_LIST_HIDDEN"
    return 0
}

# _exclusions_print_deep_part — in a deep scan, the paths found inside dependency dirs,
# labelled, and whether launches hide them (only with the host setting on).
_exclusions_print_deep_part() {
    exclusion_scan_mode; [[ "$REPLY" == deep ]] || return 0
    echo "Found inside dependency directories (deep scan):"
    local found
    found="$(_exclusions_print_hidden file "🔒" "" in; _exclusions_print_hidden dir "📁" "/" in)"
    if [[ -n "$found" ]]; then printf '%s\n' "$found"; else echo "  (none found)"; fi
    if EXCLUSION_SCAN_MODE="" exclusion_scan_mode && [[ "$REPLY" == deep ]]; then
        echo "  Launches hide these too ($EXCL_DEEP_SCAN_KEY=true in $(exclusion_deep_scan_conf))."
    else
        echo "  Launches do NOT hide these. To hide them at every launch, set $EXCL_DEEP_SCAN_KEY=true in $(exclusion_deep_scan_conf) (host only; 1-2 s more on a large node_modules), or hide the dependency dir itself (node_modules/)."
    fi
    echo ""
}

# _exclusions_list_root <project> — the root section and its summary.
_exclusions_list_root() {
    if ! _exclusions_collect "$1" /workspace; then
        print_error "A launch would be refused: the project mounts could not be built safely (see above)"
        return 1
    fi
    local where=all
    exclusion_scan_mode; [[ "$REPLY" == deep ]] && where=out
    echo "Files that will be excluded:"
    if (( _LIST_FILES )); then _exclusions_print_hidden file "🔒" "" "$where"; else echo "  (none found)"; fi
    echo ""
    echo "Directories that will be excluded:"
    if (( _LIST_DIRS )); then _exclusions_print_hidden dir "📁" "/" "$where"; else echo "  (none found)"; fi
    echo ""
    _exclusions_print_deep_part
    if (( _LIST_FILES + _LIST_DIRS == 0 )); then
        print_info "No sensitive files/directories found in this project"
    else
        print_info "Excluded: $_LIST_FILES files, $_LIST_DIRS directories"
    fi
    _exclusions_print_od1_warnings
    _LIST_ROOT_FILES="$_LIST_FILES" _LIST_ROOT_DIRS="$_LIST_DIRS" _LIST_ROOT_HIDDEN="$_LIST_HIDDEN"
}

# _exclusions_refuse_member <project> — Plan 391 R5, R6: these commands write .nyiakeeper/ into the
# project, and a consolidated member takes no Nyia file.
_exclusions_refuse_member() {
    declare -f nyia_member_refuse_direct >/dev/null 2>&1 || return 0
    nyia_member_refuse_direct "$1"
}

# _exclusions_list_workspace_repos <project> — one section per workspace repo (repos are
# scanned whatever their mode, as at launch), then the workspace totals.
_exclusions_list_workspace_repos() {
    local _WS_REPOS _WS_MODES ri files=0 dirs=0
    get_workspace_repos_for_exclusions "$1"
    [[ ${#_WS_REPOS[@]} -gt 0 ]] || return 0
    nyia_ws_load_consolidated "$1"
    for ((ri=0; ri<${#_WS_REPOS[@]}; ri++)); do
        [[ -d "${_WS_REPOS[ri]}" ]] || continue
        _exclusions_list_member "$1" "${_WS_REPOS[ri]}" "${_WS_MODES[ri]:-rw}" || return 1
        files=$((files + _LIST_FILES)); dirs=$((dirs + _LIST_DIRS))
    done
    echo ""
    echo "============================================="
    print_info "Workspace total: root + ${#_WS_REPOS[@]} repos"
    _exclusions_root_outside_repos "$1"
    print_info "  Root (outside the repos): $REPLY"
    print_info "  Repos: $files files, $dirs directories"
}

# _exclusions_root_outside_repos <project> — REPLY = "<n> files, <m> directories" of the
# root's hidden paths that lie outside every repo inside the root (QA FINAL: the root
# scan also walks a repo inside it, so its paths were counted under Root AND Repos).
# _WS_REPOS is the caller's (dynamic scope). Physical paths: a repo given through a link.
_exclusions_root_outside_repos() {
    local root r p kind rel f=0 d=0
    local -a inner=()
    root="$(nyia_physical_path "$1")" || root="$1"
    for r in "${_WS_REPOS[@]}"; do
        p="$(nyia_physical_path "$r")" || continue
        [[ "$p" == "$root/"* ]] && inner+=("${p#"$root"/}")
    done
    while IFS=$'\t' read -r kind rel; do
        [[ -n "$kind" ]] || continue
        _rel_in_any_dir "$rel" ${inner[@]+"${inner[@]}"} && continue
        if [[ "$kind" == file ]]; then f=$((f + 1)); else d=$((d + 1)); fi
    done <<< "$_LIST_ROOT_HIDDEN"
    REPLY="$f files, $d directories"
}

# _rel_in_any_dir <rel> <dir>... — 0 when <rel> is one of the dirs or lies under one.
_rel_in_any_dir() {
    local rel="$1" dir
    shift
    for dir in "$@"; do
        [[ "$rel" == "$dir" || "$rel" == "$dir/"* ]] && return 0
    done
    return 1
}

# _exclusions_list_repo <repo> <mode> — one repo section.
_exclusions_list_member() {
    if [[ "$NYIA_WS_CONSOLIDATED" != true ]]; then _exclusions_list_repo "$2" "$3"; return; fi
    local _NYIA_EXCL_CONF_BASE="$2" _NYIA_EXCL_CONF_FILE rc=0 REPLY
    nyia_member_id "$2" && _NYIA_EXCL_CONF_FILE="$(nyia_member_conf_read "$1" "$REPLY")" || { print_error "A launch would be refused: the exclusions of $2 in $1 cannot be read safely"; return 1; }
    _exclusions_list_repo "$2" "$3" || rc=1
    rm -f -- "$_NYIA_EXCL_CONF_FILE"
    return "$rc"
}

_exclusions_list_repo() {
    echo ""
    echo "============================================="
    print_header "  Repo: $(basename "$1") ($1) [$2]"
    echo "============================================="
    if ! _exclusions_collect "$1" /nyia-list-repo; then
        print_error "A launch would be refused: the mounts of $1 could not be built safely (see above)"
        return 1
    fi
    if (( _LIST_FILES + _LIST_DIRS == 0 )); then
        echo "  (no excluded files found)"
    else
        local where=all
        exclusion_scan_mode; [[ "$REPLY" == deep ]] && where=out
        _exclusions_print_hidden file "🔒" "" "$where"
        _exclusions_print_hidden dir "📁" "/" "$where"
        _exclusions_print_deep_part
        print_info "  Repo excluded: $_LIST_FILES files, $_LIST_DIRS directories"
    fi
    _exclusions_print_od1_warnings
}

# _exclusions_scan_counts <project> — _LIST_FILES / _LIST_DIRS of the mount scan, for the
# init status (it used to read the container-writable cache body or run a 5-pattern
# quick scan). A refused scan counts 0, with a warning.
_exclusions_scan_counts() {
    _exclusions_collect "$1" /workspace && return 0
    _LIST_FILES=0 _LIST_DIRS=0
    print_error "A launch would be refused: the project mounts could not be built safely (see above)"
    return 0
}

# Test exclusions and show Docker volume arguments
exclusions_test() {
    local project_path
    project_path=$(get_project_path "$1")

    print_workspace_info_header "$project_path"

    print_header "🧪 Testing exclusions for: $project_path"
    echo "=============================================="
    
    if [[ "$ENABLE_MOUNT_EXCLUSIONS" != "true" ]]; then
        print_info "Exclusions disabled - all files would be mounted normally"
        echo ""
        echo "Would use simple mount:"
        echo "  -v $project_path:/workspace:rw"
        return 0
    fi
    
    # Show what would happen
    echo "Docker volume arguments that would be generated:"
    echo ""
    
    # Create volume args to test. A refused scan is what a launch would hit (QA SF-3):
    # say so and fail, never print an empty list as a success.
    if ! create_volume_args "$project_path" "/workspace"; then
        print_error "A launch would be refused: the project mounts could not be built safely (see above)"
        return 1
    fi
    
    if [[ ${#VOLUME_ARGS[@]} -gt 0 ]]; then
        local i=0
        while [[ $i -lt ${#VOLUME_ARGS[@]} ]]; do
            if [[ "${VOLUME_ARGS[$i]}" == "-v" ]]; then
                local mount_arg="${VOLUME_ARGS[$((i+1))]}"
                if [[ "$mount_arg" == *"/nyia-excluded-"* ]]; then
                    echo "  -v $(nyia_show_config_text "$mount_arg")  # 🔒 EXCLUDED"
                else
                    echo "  -v $(nyia_show_config_text "$mount_arg")"
                fi
                i=$((i + 2))
            else
                echo "  $(nyia_show_config_text "${VOLUME_ARGS[$i]}")"
                i=$((i + 1))
            fi
        done
    else
        echo "  No volume arguments generated"
    fi
    
    echo ""
    print_success "Test complete - sensitive files would be replaced with explanations"

    # Workspace mode: also test workspace volume args
    local _WS_REPOS _WS_MODES
    get_workspace_repos_for_exclusions "$project_path"
    if [[ ${#_WS_REPOS[@]} -gt 0 ]] && declare -f build_workspace_volume_args >/dev/null 2>&1; then
        echo ""
        print_header "🧪 Workspace volume arguments (full workspace simulation)"
        echo "============================================================"
        echo ""

        # Reset VOLUME_ARGS and call the workspace builder (matches launch-time flow)
        VOLUME_ARGS=()
        if ! build_workspace_volume_args "$project_path" "/workspace" _WS_REPOS _WS_MODES; then
            print_error "A launch would be refused: the workspace mounts could not be built safely (see above)"
            return 1
        fi

        if [[ ${#VOLUME_ARGS[@]} -gt 0 ]]; then
            local i=0
            while [[ $i -lt ${#VOLUME_ARGS[@]} ]]; do
                if [[ "${VOLUME_ARGS[$i]}" == "-v" ]]; then
                    local mount_arg="${VOLUME_ARGS[$((i+1))]}"
                    if [[ "$mount_arg" == *"/nyia-excluded-"* ]]; then
                        echo "  -v $(nyia_show_config_text "$mount_arg")  # 🔒 EXCLUDED"
                    elif [[ "$mount_arg" == *"tmpfs"* ]] || [[ "${VOLUME_ARGS[$i]}" == "--tmpfs" ]]; then
                        echo "  -v $(nyia_show_config_text "$mount_arg")  # tmpfs"
                    else
                        echo "  -v $(nyia_show_config_text "$mount_arg")"
                    fi
                    i=$((i + 2))
                elif [[ "${VOLUME_ARGS[$i]}" == "--tmpfs" ]]; then
                    echo "  --tmpfs $(nyia_show_config_text "${VOLUME_ARGS[$((i+1))]}")"
                    i=$((i + 2))
                else
                    echo "  $(nyia_show_config_text "${VOLUME_ARGS[$i]}")"
                    i=$((i + 1))
                fi
            done
        else
            echo "  No workspace volume arguments generated"
        fi
        echo ""
        print_success "Workspace test complete"
    fi

    print_git_history_warning "$project_path"
}

# Show exclusions status
exclusions_status() {
    local project_path
    project_path=$(get_project_path "$1")

    print_workspace_info_header "$project_path"

    print_header "🔍 Mount Exclusions Status"
    echo "=========================="
    echo ""
    echo "Global Settings:"
    echo "  Feature enabled: ${ENABLE_MOUNT_EXCLUSIONS:-true}"
    echo "  Config file: $(get_nyiakeeper_home)/config/mount-exclusions.conf"
    echo ""
    
    echo "Current Status:"
    if [[ "$ENABLE_MOUNT_EXCLUSIONS" != "true" ]]; then
        echo "  🔴 DISABLED - No files will be excluded"
    else
        echo "  🟢 ENABLED - Sensitive files will be excluded"
    fi
    echo ""
    
    echo "Project Path: $project_path"
    local project_exclusions="$project_path/.nyiakeeper/exclusions.conf"
    if [[ -f "$project_exclusions" ]]; then
        echo "  📄 Has project-specific exclusions: $project_exclusions"
    else
        echo "  📍 Using global exclusion patterns only"
    fi
    echo ""
    
    echo "To disable temporarily:"
    echo "  ENABLE_MOUNT_EXCLUSIONS=false nyia-claude \"your prompt\""
    echo "  Or use: nyia-claude --disable-exclusions \"your prompt\""

    # Workspace mode: show per-repo config status
    local _WS_REPOS _WS_MODES
    get_workspace_repos_for_exclusions "$project_path"
    if [[ ${#_WS_REPOS[@]} -gt 0 ]]; then
        echo ""
        echo "Workspace Repositories:"
        nyia_ws_load_consolidated "$project_path"
        local ri
        for ((ri=0; ri<${#_WS_REPOS[@]}; ri++)); do
            local repo="${_WS_REPOS[ri]}"
            local mode="${_WS_MODES[ri]:-rw}"
            local repo_name
            repo_name=$(basename "$repo")
            local repo_conf REPLY
            _exclusions_repo_conf "$project_path" "$repo"; repo_conf="$REPLY"
            if [[ -f "$repo_conf" ]]; then
                local pat_count
                pat_count=$(grep -v '^#' "$repo_conf" 2>/dev/null | grep -v '^[[:space:]]*$' | grep -v '^[[:space:]]*!' | wc -l)
                local ovr_count
                ovr_count=$(grep -v '^#' "$repo_conf" 2>/dev/null | grep -v '^[[:space:]]*$' | grep -c '^[[:space:]]*!' || true)
                echo "  📄 $repo_name ($repo) [$mode] — $pat_count patterns, $ovr_count overrides"
            else
                echo "  📍 $repo_name ($repo) [$mode] — no exclusions.conf (built-in only)"
            fi
        done
    fi

    print_git_history_warning "$project_path"
}

# _exclusions_print_bullets — one "  • <line>" per stdin line. The lists include the
# user's conf lines (container-writable before the upgrade), escaped (phase D SF1).
_exclusions_print_bullets() {
    local line
    while IFS= read -r line; do
        [[ -n "$line" ]] || continue
        nyia_display_safe "$line"
        printf '  • %s\n' "$REPLY"
    done
    return 0
}

# Show all exclusion patterns
exclusions_patterns() {
    local project_path
    project_path=$(get_project_path "${1:-}")

    print_workspace_info_header "$project_path"
    print_header "🔍 Exclusion Patterns"
    echo "==============================="
    echo ""
    echo "Built-in file patterns (match anywhere; one with a '/' matches that path at any depth):"
    _exclusions_print_bullets < <(get_exclusion_patterns "$project_path" | tr ' ' '\n' | sort)
    echo ""
    echo "Built-in directory patterns (match anywhere):"
    _exclusions_print_bullets < <(get_exclusion_dirs "$project_path" | tr ' ' '\n' | sort)

    # Show user-defined patterns with anchoring info using the classifier
    local exclusions_file="$project_path/.nyiakeeper/exclusions.conf"
    if [[ -f "$exclusions_file" ]]; then
        local has_user_patterns="false"
        local has_user_overrides="false"
        # Arrays, printed with printf '%s': `echo -e` turned a literal `\e[...` in a conf
        # line into a real ESC (phase D SF1). Each line is also escaped for the terminal.
        local -a user_lines=() override_lines=()

        while IFS= read -r line; do
            [[ -z "$line" ]] && continue
            [[ "$line" =~ ^[[:space:]]*# ]] && continue
            _exclusion_trim "$line"; _exclusion_unquote "$REPLY"; line="$REPLY"   # Plan 373 N8, MF-2
            [[ -z "$line" ]] && continue

            local classified
            classified=$(classify_user_pattern "$line")
            local strategy="${classified%%:*}"
            local rest="${classified#*:}"
            local is_dir="${rest%%:*}"
            rest="${rest#*:}"
            local is_negation="${rest%%:*}"
            local cleaned="${rest#*:}"

            # Build display suffix
            local dir_suffix=""
            [[ "$is_dir" == "true" ]] && dir_suffix="/"
            local anchor_label=""
            if [[ "$strategy" == "root-anchored" ]]; then
                # Check if user explicitly anchored with leading /
                local raw_no_neg="$line"
                [[ "$raw_no_neg" == "!"* ]] && raw_no_neg="${raw_no_neg#!}"
                [[ "$raw_no_neg" == */ ]] && raw_no_neg="${raw_no_neg%/}"
                if [[ "$raw_no_neg" == "/"* ]]; then
                    anchor_label="root-anchored"
                else
                    # Implicitly root-anchored because it contains /
                    anchor_label="root-anchored — use **/${cleaned}${dir_suffix} to match anywhere"
                fi
            else
                anchor_label="anywhere"
            fi

            nyia_display_safe "${cleaned}${dir_suffix}"
            if [[ "$is_negation" == "true" ]]; then
                has_user_overrides="true"
                override_lines+=("  • !${REPLY} (${anchor_label/"$cleaned"/"$REPLY"})")
            else
                has_user_patterns="true"
                user_lines+=("  • ${REPLY} (${anchor_label/"$cleaned"/"$REPLY"})")
            fi
        done < "$exclusions_file"

        if [[ "$has_user_patterns" == "true" ]]; then
            echo ""
            echo "User-defined patterns (from exclusions.conf):"
            printf '%s\n' "${user_lines[@]}" | sort
        fi

        if [[ "$has_user_overrides" == "true" ]]; then
            echo ""
            echo "User-defined overrides (force-include):"
            printf '%s\n' "${override_lines[@]}" | sort
        fi
    fi

    # Workspace mode: show per-repo user patterns
    local _WS_REPOS _WS_MODES
    get_workspace_repos_for_exclusions "$project_path"
    if [[ ${#_WS_REPOS[@]} -gt 0 ]]; then
        nyia_ws_load_consolidated "$project_path"
        local ri
        for ((ri=0; ri<${#_WS_REPOS[@]}; ri++)); do
            local repo="${_WS_REPOS[ri]}"
            local mode="${_WS_MODES[ri]:-rw}"
            local repo_name
            repo_name=$(basename "$repo")
            local repo_conf REPLY
            _exclusions_repo_conf "$project_path" "$repo"; repo_conf="$REPLY"
            if [[ -f "$repo_conf" ]]; then
                echo ""
                echo "Repo: $repo_name ($repo) [$mode] — user patterns:"
                while IFS= read -r line; do
                    [[ -z "$line" ]] && continue
                    [[ "$line" =~ ^[[:space:]]*# ]] && continue
                    _exclusion_trim "$line"; _exclusion_unquote "$REPLY"; line="$REPLY"   # Plan 373 N8, MF-2
                    [[ -z "$line" ]] && continue
                    local classified
                    classified=$(classify_user_pattern "$line")
                    local strategy="${classified%%:*}"
                    local anchor_label="anywhere"
                    [[ "$strategy" == "root-anchored" ]] && anchor_label="root-anchored"
                    nyia_display_safe "$line"   # a repo conf line: escaped (phase D SF1)
                    echo "  • $REPLY ($anchor_label)"
                done < "$repo_conf"
            fi
        done
    fi

    echo ""
    print_info "Built-in patterns are hardcoded for security"
    print_info "Pattern rules: no '/' = anywhere, contains '/' = root-anchored, '**/' prefix = anywhere (root included)"
    print_info "To override: use .nyiakeeper/exclusions.conf with ! prefix"

    print_git_history_warning "$project_path"
}

# Initialize project-specific exclusions config
exclusions_init() {
    local project_path=""
    local force_mode="false"
    local all_mode="false"

    # Parse arguments
    while [[ $# -gt 0 ]]; do
        case "$1" in
            --force)
                force_mode="true"
                shift
                ;;
            --all)
                all_mode="true"
                shift
                ;;
            *)
                if [[ -z "$project_path" ]]; then
                    project_path="$1"
                fi
                shift
                ;;
        esac
    done

    # Get validated project path
    project_path=$(get_project_path "$project_path")
    _exclusions_refuse_member "$project_path" || return 1

    # Workspace --all mode: init all repos that lack exclusions.conf
    if [[ "$all_mode" == "true" ]]; then
        local _WS_REPOS _WS_MODES
        get_workspace_repos_for_exclusions "$project_path"
        if [[ ${#_WS_REPOS[@]} -eq 0 ]]; then
            print_info "Not a workspace — use 'nyia exclusions init' without --all"
            return 0
        fi
        # Init root if needed
        exclusions_init "$project_path"
        nyia_ws_load_consolidated "$project_path"
        if [[ "$NYIA_WS_CONSOLIDATED" == true ]]; then
            print_info "Consolidated workspace: members keep their exclusions in .nyiakeeper/projects/<id>/, created at launch."
            return 0
        fi
        # Init each repo
        local ri
        for ((ri=0; ri<${#_WS_REPOS[@]}; ri++)); do
            local repo="${_WS_REPOS[ri]}"
            [[ ! -d "$repo" ]] && continue
            echo ""
            exclusions_init "$repo"
        done
        return 0
    fi

    # Workspace summary mode: no explicit path, workspace detected, show status table
    local _WS_REPOS _WS_MODES
    get_workspace_repos_for_exclusions "$project_path"
    if [[ ${#_WS_REPOS[@]} -gt 0 ]] && [[ -f "$project_path/.nyiakeeper/exclusions.conf" ]] && [[ "$force_mode" != "true" ]]; then
        print_info "Workspace exclusions summary:"
        echo ""
        echo "  Root: $project_path"
        local root_conf="$project_path/.nyiakeeper/exclusions.conf"
        local root_pats
        root_pats=$(grep -v '^#' "$root_conf" 2>/dev/null | grep -v '^[[:space:]]*$' | grep -v '^[[:space:]]*!' | wc -l)
        echo "    📄 exclusions.conf — $root_pats patterns"
        echo ""
        local ri
        for ((ri=0; ri<${#_WS_REPOS[@]}; ri++)); do
            local repo="${_WS_REPOS[ri]}"
            local mode="${_WS_MODES[ri]:-rw}"
            local repo_name
            repo_name=$(basename "$repo")
            local repo_conf REPLY
            _exclusions_repo_conf "$project_path" "$repo"; repo_conf="$REPLY"
            if [[ -f "$repo_conf" ]]; then
                local pat_count
                pat_count=$(grep -v '^#' "$repo_conf" 2>/dev/null | grep -v '^[[:space:]]*$' | grep -v '^[[:space:]]*!' | wc -l)
                echo "  📄 $repo_name ($repo) [$mode] — $pat_count patterns"
            else
                echo "  📍 $repo_name ($repo) [$mode] — no config (built-in only)"
            fi
        done
        echo ""
        echo "Use 'nyia exclusions init <repo-path>' to init a specific repo"
        echo "Use 'nyia exclusions init --all' to init all repos at once"
        return 0
    fi
    local nyia_dir="$project_path/.nyiakeeper"
    local exclusions_file="$nyia_dir/exclusions.conf"
    
    # If file exists and not forcing, show status (Git/Terraform style)
    if [[ -f "$exclusions_file" ]] && [[ "$force_mode" != "true" ]]; then
        print_info "Exclusions already initialized"
        echo "Current config: .nyiakeeper/exclusions.conf"
        
        # Count user-defined patterns (exclude ! override lines from pattern count)
        local user_pattern_count; user_pattern_count="$(grep -v '^#' "$exclusions_file" 2>/dev/null | grep -v '^[[:space:]]*$' | grep -v '^[[:space:]]*!' | wc -l)" || true
        local user_override_count; user_override_count="$(grep -v '^#' "$exclusions_file" 2>/dev/null | grep -v '^[[:space:]]*$' | grep -c '^[[:space:]]*!' || true)" || true
        if [[ "$user_override_count" -gt 0 ]]; then
            echo "User-defined patterns: $user_pattern_count (+$user_override_count overrides)"
        else
            echo "User-defined patterns: $user_pattern_count"
        fi
        
        # Show what the next launch actually hides
        echo ""
        echo "Current exclusion status:"
        
        # The mount scan itself (Plan 373 R3), never the cache body or a quick scan.
        _exclusions_scan_counts "$project_path"
        if [[ $_LIST_FILES -gt 0 || $_LIST_DIRS -gt 0 ]]; then
            print_success "Currently protecting $_LIST_FILES sensitive files, $_LIST_DIRS directories"
        else
            print_info "No common sensitive files detected - your project looks secure!"
            echo "System actively scans for 200+ sensitive file patterns"
        fi
        
        echo ""
        echo "Use 'nyia exclusions init --force' to recreate with fresh template"
        echo "Use 'nyia exclusions list' to see all protected files"
        return 0
    fi
    
    # If forcing and file exists, back it up first. (The old "before" count only fed the
    # "Added ..." line, which --force never prints: removed with the quick scan, Plan 373.)
    if [[ -f "$exclusions_file" ]] && [[ "$force_mode" == "true" ]]; then
        local backup_file="${exclusions_file}.backup"
        nyia_copy_control_file "$exclusions_file" "$backup_file" || {
            print_error "Cannot back up $exclusions_file safely; nothing was changed"
            return 1
        }
        print_info "⚠️  Backing up existing config to $(basename "$backup_file")"
    fi
    
    print_header "🚀 Initializing project exclusions"
    echo "=================================="
    echo "Project: $project_path"
    echo ""
    
    # Create .nyiakeeper directory if needed (never through a planted symlink)
    if [[ -L "$nyia_dir" || ! -d "$nyia_dir" ]]; then
        nyia_safe_mkdir_control_dir "$nyia_dir" || return 1
        print_success "Created .nyiakeeper directory"
    fi
    
    # Create exclusions.conf (always if forcing or doesn't exist)
    if [[ ! -f "$exclusions_file" ]] || [[ "$force_mode" == "true" ]]; then
        _exclusions_conf_template | nyia_safe_write_under "$project_path" ".nyiakeeper/exclusions.conf" || {
            print_error "Cannot write $exclusions_file safely"
            return 1
        }
        if [[ "$force_mode" == "true" ]]; then
            print_success "Created fresh exclusions config: .nyiakeeper/exclusions.conf"
        else
            print_success "Created exclusions config: .nyiakeeper/exclusions.conf"
        fi
        
        # Show immediate value: what the next launch hides
        echo ""
        echo "Scanning project for sensitive files..."
        
        # The mount scan itself (Plan 373 R3): what the next launch hides.
        _exclusions_scan_counts "$project_path"
        local excluded_files="$_LIST_FILES" excluded_dirs="$_LIST_DIRS"
        local added_files="$_LIST_FILES" added_dirs="$_LIST_DIRS"
        
        if [[ $excluded_files -gt 0 || $excluded_dirs -gt 0 ]]; then
            print_success "🛡️  Now protecting $excluded_files sensitive files, $excluded_dirs directories"
            echo "Run 'nyia exclusions list' to see all protected files"
        else
            print_info "No common sensitive files detected - your project looks secure!"
            echo "The system protects against 200+ sensitive file patterns automatically"
        fi
        
        # Show what was added (delta) - only for first-time init, not --force
        if [[ "$force_mode" != "true" ]]; then
            if [[ $added_files -gt 0 || $added_dirs -gt 0 ]]; then
                local added_msg=""
                if [[ $added_files -gt 0 && $added_dirs -gt 0 ]]; then
                    added_msg="Added $added_files files, $added_dirs directories to protection"
                elif [[ $added_files -gt 0 ]]; then
                    if [[ $added_files -eq 1 ]]; then
                        added_msg="Added 1 file to protection"
                    else
                        added_msg="Added $added_files files to protection"
                    fi
                elif [[ $added_dirs -gt 0 ]]; then
                    if [[ $added_dirs -eq 1 ]]; then
                        added_msg="Added 1 directory to protection"
                    else
                        added_msg="Added $added_dirs directories to protection"
                    fi
                fi
                echo "$added_msg"
            fi
        fi
        
        echo ""
        echo "Next steps:"
        echo "  1. Run 'nyia exclusions list' to see all protected files"
        echo "  2. Edit .nyiakeeper/exclusions.conf to add project-specific patterns"
        echo "  3. Run 'nyia exclusions test' to verify exclusions work"
    fi
}

# === LOCKDOWN COMMAND ===

# Directories to skip during lockdown scan (infrastructure, not project content)
_LOCKDOWN_SKIP_DIRS=(".git" ".nyiakeeper" "node_modules" "__pycache__" ".venv" ".tox")

# Known-safe directories (auto-whitelisted with !)
_LOCKDOWN_SAFE_DIRS=(
    # Source
    "src" "lib" "app" "cmd" "pkg" "internal"
    # Tests
    "tests" "test" "spec" "__tests__"
    # Docs
    "docs" "doc"
    # Config dirs
    "scripts" "bin" "tools"
)

# Known-safe files (auto-whitelisted with !)
_LOCKDOWN_SAFE_FILES=(
    "README.md" "README.rst" "README.txt" "readme.md"
    "LICENSE" "LICENSE.md" "LICENSE.txt" "license"
    "CHANGELOG.md" "CHANGES.md"
    "Makefile" "Dockerfile"
    "docker-compose.yml" "docker-compose.yaml"
    ".gitignore" ".dockerignore" ".editorconfig"
    "package.json" "package-lock.json"
    "Cargo.toml" "Cargo.lock"
    "go.mod" "go.sum"
    "pyproject.toml" "setup.py" "setup.cfg" "requirements.txt"
    "Gemfile" "Gemfile.lock"
    "tsconfig.json" "webpack.config.js" "vite.config.ts" "vite.config.js"
    "composer.json" "composer.lock"
)

# Check if an entry is in the skip list
_is_lockdown_skip() {
    local name="$1"
    local skip
    for skip in "${_LOCKDOWN_SKIP_DIRS[@]}"; do
        [[ "$name" == "$skip" ]] && return 0
    done
    return 1
}

# Check if a directory name is in the safe whitelist
_is_safe_dir() {
    local name="$1"
    local safe
    for safe in "${_LOCKDOWN_SAFE_DIRS[@]}"; do
        [[ "$name" == "$safe" ]] && return 0
    done
    return 1
}

# Check if a file name is in the safe whitelist (case-insensitive for README/LICENSE)
_is_safe_file() {
    local name="$1"
    local name_lower
    name_lower=$(echo "$name" | tr '[:upper:]' '[:lower:]')
    local safe safe_lower
    for safe in "${_LOCKDOWN_SAFE_FILES[@]}"; do
        safe_lower=$(echo "$safe" | tr '[:upper:]' '[:lower:]')
        [[ "$name_lower" == "$safe_lower" ]] && return 0
    done
    return 1
}

# Scan project root for lockdown (depth 1 only)
# Sets: _LOCKDOWN_DIRS, _LOCKDOWN_FILES arrays
scan_project_for_lockdown() {
    local project_path="$1"
    _LOCKDOWN_DIRS=()
    _LOCKDOWN_FILES=()

    local project_name
    project_name=$(basename "$project_path")
    echo "Scanning $project_name..."

    local entry name
    for entry in "$project_path"/*; do
        [[ -e "$entry" ]] || continue
        name=$(basename "$entry")
        if [[ -d "$entry" ]]; then
            _is_lockdown_skip "$name" && continue
            _LOCKDOWN_DIRS+=("$name")
        elif [[ -f "$entry" ]]; then
            _LOCKDOWN_FILES+=("$name")
        fi
    done

    # Also check dotfiles at root (except skip list); `..odd` starts with two dots
    for entry in "$project_path"/.[!.]* "$project_path"/..?*; do
        [[ -e "$entry" ]] || continue
        name=$(basename "$entry")
        if [[ -d "$entry" ]]; then
            _is_lockdown_skip "$name" && continue
            _LOCKDOWN_DIRS+=("$name")
        elif [[ -f "$entry" ]]; then
            _LOCKDOWN_FILES+=("$name")
        fi
    done

    echo "  Found ${#_LOCKDOWN_DIRS[@]} directories, ${#_LOCKDOWN_FILES[@]} files"
}

# Check workspace gate for write commands
# Returns 0 if allowed to proceed, 1 if blocked
check_workspace_gate() {
    local project_path="$1"
    local workspace_flag="${2:-false}"

    local _WS_REPOS _WS_MODES
    get_workspace_repos_for_exclusions "$project_path"

    # Not a workspace — always allow
    [[ ${#_WS_REPOS[@]} -eq 0 ]] && return 0

    # Workspace with --workspace flag — allow
    [[ "$workspace_flag" == "true" ]] && return 0

    # Workspace without flag — block with helpful message
    local repo_count=${#_WS_REPOS[@]}
    echo ""
    echo "  Workspace detected with $repo_count repos:"
    local ri
    for ((ri=0; ri<${#_WS_REPOS[@]}; ri++)); do
        local repo_name
        repo_name=$(basename "${_WS_REPOS[ri]}")
        local mode="${_WS_MODES[ri]:-rw}"
        echo "    - $repo_name (${_WS_REPOS[ri]}) [$mode]"
    done
    echo ""
    echo "  Add --workspace to lockdown all RW repos, or specify a single repo path:"
    echo "    nyia exclusions lockdown --workspace"
    echo "    nyia exclusions lockdown <repo-path>"
    echo ""
    return 1
}

# Print workspace info header for read commands
print_workspace_info_header() {
    local project_path="$1"

    local _WS_REPOS _WS_MODES
    get_workspace_repos_for_exclusions "$project_path"

    [[ ${#_WS_REPOS[@]} -eq 0 ]] && return 0

    echo "Workspace: ${#_WS_REPOS[@]} repos"
    local ri
    for ((ri=0; ri<${#_WS_REPOS[@]}; ri++)); do
        echo "  $(basename "${_WS_REPOS[ri]}") (${_WS_REPOS[ri]}) [${_WS_MODES[ri]:-rw}]"
    done
}

# _lockdown_line <name> — REPLY = the line that hides exactly that top-level name; 1 when none can (a control character, a
# comma, a colon or bad UTF-8: a launch refuses such a name by itself once a pattern matches it). A name that ends in a
# space needs `[ ]`: the reader trims a plain one.
_lockdown_line() {
    local name="$1" tail=""
    _exclusion_name_is_safe "$name" || return 1
    while [[ "$name" == *" " ]]; do name="${name% }"; tail+="[ ]"; done
    _ea_line_for "$name" || return 1
    REPLY+="$tail"
}

# _lockdown_keep_hidden <project> <config> — REPLY = <config>, plus one line for each path that was hidden before (_EA_HF,
# _EA_HD) and that the new file would show, for example a pattern of the file that --force replaces.
_lockdown_keep_hidden() {
    local project_path="$1" config="$2" rel kind more="" tmp rc=0
    local -A was_f=() was_d=()
    for rel in "${!_EA_HF[@]}"; do was_f["$rel"]=1; done
    for rel in "${!_EA_HD[@]}"; do was_d["$rel"]=1; done
    tmp="$(mktemp)" && printf '%s' "$config" > "$tmp" || { rm -f -- "$tmp"; return 1; }
    _NYIA_EXCL_CONF_BASE="$project_path" _NYIA_EXCL_CONF_FILE="$tmp" _ea_load_hidden "$project_path" || rc=1
    rm -f -- "$tmp"
    (( rc == 0 )) || return 1
    while IFS=$'\t' read -r kind rel; do
        [[ -n "$rel" ]] || continue
        _ea_is_hidden "$rel" && continue
        [[ "$kind" == file || -z "${_EA_HD["$rel"]+x}" ]] || continue
        if _lockdown_line "$rel"; then
            [[ "$kind" == dir ]] && REPLY+="/"
            more+="$REPLY"$'\n'
        fi
    done < <(for rel in "${!was_d[@]}"; do printf 'dir\t%s\n' "$rel"; done | LC_ALL=C sort
             for rel in "${!was_f[@]}"; do printf 'file\t%s\n' "$rel"; done | LC_ALL=C sort)
    [[ -z "$more" ]] || config+=$'\n# Hidden before this lockdown, so still hidden\n'"$more"
    REPLY="$config"
}

# Generate lockdown exclusions.conf for a single project
_generate_lockdown_config() {
    local project_path="$1"
    local force_mode="${2:-false}"
    local nyia_dir="$project_path/.nyiakeeper"
    local exclusions_file="$nyia_dir/exclusions.conf"

    _exclusions_refuse_member "$project_path" || return 1
    # What is hidden today, read before anything is written: lockdown never makes a hidden path visible (Plan 498 R5).
    if [[ ! -f "$exclusions_file" || "$force_mode" == "true" ]] && ! _ea_load_hidden "$project_path"; then
        print_error "Cannot read what is hidden in $project_path today (see above); nothing was changed"
        return 1
    fi
    # Ensure .nyiakeeper dir exists (never through a planted symlink)
    nyia_safe_mkdir_control_dir "$nyia_dir" || return 1

    # Backup existing file if --force
    if [[ -f "$exclusions_file" ]] && [[ "$force_mode" == "true" ]]; then
        local backup; backup="$exclusions_file.bak.$(date +%Y%m%d%H%M%S)"
        nyia_copy_control_file "$exclusions_file" "$backup" || {
            print_error "Cannot back up $exclusions_file safely; nothing was changed"
            return 1
        }
        print_info "Backed up existing config to $(basename "$backup")"
    elif [[ -f "$exclusions_file" ]] && [[ "$force_mode" != "true" ]]; then
        print_info "Config already exists: .nyiakeeper/exclusions.conf (use --force to overwrite)"
        return 0
    fi

    # Scan project
    scan_project_for_lockdown "$project_path"

    # Build the config file
    local config=""
    local today
    today=$(date +%Y-%m-%d)

    # Header
    config+="# Nyia Keeper Exclusions — Generated by: nyia exclusions lockdown
# Date: $today
#
# IMPORTANT: Mount exclusions protect the filesystem inside the container,
# but files committed to git history remain accessible via git commands
# (git show, git log -p, git cat-file, etc.).
# See: docs/MOUNT_EXCLUSIONS.md — Git History Protection
#
# .git/ is mounted read-write for git operations.
# Git history of excluded files may still be accessible.
#
# Review the ! overrides below and remove any that should stay excluded.
"

    # Section 1: Excluded directories
    config+="
# Excluded directories
"
    local dir REPLY
    local -a kept=()
    for dir in "${_LOCKDOWN_DIRS[@]}"; do
        if _lockdown_line "$dir"; then config+="$REPLY/"$'\n'; else kept+=("$dir/"); fi
    done

    # Section 2: Excluded files
    config+="
# Excluded files
"
    local file
    for file in "${_LOCKDOWN_FILES[@]}"; do
        if _lockdown_line "$file"; then config+="$REPLY"$'\n'; else kept+=("$file"); fi
    done

    # Section 3: Auto-whitelisted safe entries
    config+="
# Auto-whitelisted (safe for AI access)
# Review these overrides — remove any line to keep that entry excluded.
"
    local whitelist_count=0

    for dir in "${_LOCKDOWN_DIRS[@]}"; do
        if _is_safe_dir "$dir" && [[ -z "${_EA_HD["$dir"]+x}" ]]; then
            config+="!/$dir/
"
            whitelist_count=$((whitelist_count + 1))
        fi
    done

    for file in "${_LOCKDOWN_FILES[@]}"; do
        if _is_safe_file "$file" && [[ -z "${_EA_HF["$file"]+x}" ]]; then
            config+="!/$file
"
            whitelist_count=$((whitelist_count + 1))
        fi
    done

    if ! _lockdown_keep_hidden "$project_path" "$config"; then
        print_error "Cannot check the new exclusions of $project_path (see above); nothing was changed"
        return 1
    fi
    config="$REPLY"

    # Write the config
    printf '%s' "$config" | nyia_safe_write_under "$project_path" ".nyiakeeper/exclusions.conf" || {
        print_error "Cannot write $exclusions_file safely"
        return 1
    }
    # Plan 388: the user's own host command wrote these bytes (its `!` lines included): approved on this host.
    if declare -f nyia_pt_record_exclusions >/dev/null 2>&1; then
        nyia_pt_record_exclusions "$project_path" "$config" \
            || print_warning "The new exclusions.conf is not recorded as approved: the next launch asks about its '!' lines"
    fi

    # Print summary
    local project_name
    project_name=$(basename "$project_path")

    echo ""
    print_success "Lockdown complete for $project_name"
    local n_dirs=${#_LOCKDOWN_DIRS[@]} n_files=${#_LOCKDOWN_FILES[@]}
    for file in "${kept[@]}"; do if [[ "$file" == */ ]]; then n_dirs=$((n_dirs - 1)); else n_files=$((n_files - 1)); fi; done
    echo "  $n_dirs directories excluded, $n_files files excluded"
    if (( ${#kept[@]} )); then
        print_warning "Not in the list, so still visible (a comma, a colon, a control character or bad UTF-8 in the name; rename them):"
        for file in "${kept[@]}"; do nyia_display_safe "$file"; printf '    %s\n' "$REPLY"; done
    fi
    echo "  $whitelist_count entries auto-whitelisted (review ! overrides in .nyiakeeper/exclusions.conf)"
    echo "  Run 'nyia exclusions list' to see what's actually excluded"
}

# Main lockdown command
exclusions_lockdown() {
    local project_path=""
    local force_mode="false"
    local workspace_flag="false"

    # Parse arguments
    while [[ $# -gt 0 ]]; do
        case "$1" in
            --force)
                force_mode="true"
                shift
                ;;
            --workspace)
                workspace_flag="true"
                shift
                ;;
            *)
                if [[ -z "$project_path" ]]; then
                    project_path="$1"
                fi
                shift
                ;;
        esac
    done

    # Get validated project path
    project_path=$(get_project_path "$project_path")

    # Workspace gate check
    if ! check_workspace_gate "$project_path" "$workspace_flag"; then
        return 1
    fi

    # Workspace mode: iterate RW repos
    local _WS_REPOS _WS_MODES
    get_workspace_repos_for_exclusions "$project_path"
    if [[ ${#_WS_REPOS[@]} -gt 0 ]] && [[ "$workspace_flag" == "true" ]]; then
        # Lockdown root project
        _generate_lockdown_config "$project_path" "$force_mode"

        nyia_ws_load_consolidated "$project_path"
        if [[ "$NYIA_WS_CONSOLIDATED" == true ]]; then
            print_info "Consolidated workspace: edit each member's list in .nyiakeeper/projects/<id>/exclusions.conf."
            return 0
        fi
        # Lockdown each RW repo
        local ri
        for ((ri=0; ri<${#_WS_REPOS[@]}; ri++)); do
            local repo="${_WS_REPOS[ri]}"
            local mode="${_WS_MODES[ri]:-rw}"
            local repo_name
            repo_name=$(basename "$repo")

            [[ ! -d "$repo" ]] && continue

            if [[ "$mode" == "ro" ]]; then
                echo ""
                print_info "Skipping $repo_name ($repo) [ro]"
                continue
            fi

            echo ""
            _generate_lockdown_config "$repo" "$force_mode"
        done
        return 0
    fi

    # Single project mode
    _generate_lockdown_config "$project_path" "$force_mode"
}

# Print git history warning footer for git-backed projects
print_git_history_warning() {
    local project_path="$1"
    if nyia_host_git "$project_path" rev-parse --git-dir >/dev/null 2>&1; then
        echo ""
        echo "Note: Files in git history may still be accessible via git commands."
        echo "See: docs/MOUNT_EXCLUSIONS.md"
    fi
}

# Show help for exclusions commands
exclusions_help() {
    cat << 'EOF'
Nyia Keeper Mount Exclusions Management

Security feature that prevents sensitive files from being exposed to AI assistants
by replacing them with explanation files in Docker containers.

Usage:
  nyia exclusions <command> [path]           # Specify path as command argument
  nyia --path <path> exclusions <command>    # Specify path as global option

Commands:
  list [path] [--recreate]
                          Show files/dirs that would be excluded (per-repo in workspace);
                          --recreate rebuilds the exclusions cache with the launch's scan
                          (and creates the missing control files, like a launch)
  test [path]             Test exclusions and show Docker volume mounts
  status [path]           Show exclusion status for project (per-repo in workspace)
  patterns [path]         Show all exclusion patterns with anchoring info
  lockdown [path] [opts]  Generate exclude-everything config from project scan
  audit [path]            Find secrets by content (Gitleaks) and offer to hide those files
  help                    Show this help message

Options:
  [path]              Project path (defaults to current directory)
  --path <path>       Project path as global option (before 'exclusions')
  --force             For lockdown: overwrite existing config (backs up first)
  --workspace         For lockdown: apply to all RW workspace repos

Examples:
  # Single project:
  nyia exclusions list              # List excluded files in current dir
  nyia exclusions list --recreate   # Rebuild the exclusions cache now, then list
  nyia exclusions list --deep       # Also show what is inside node_modules, vendor ...
  nyia exclusions status            # Check current project status
  nyia exclusions patterns          # Show patterns with anchoring info
  nyia exclusions lockdown          # Scan project, generate exclude-everything config
  nyia exclusions lockdown --force  # Overwrite existing config (backs up first)
  nyia exclusions audit             # Gitleaks: files with secrets inside, then [A]dd all / [E]dit / [D]iscard

  # Specify project path:
  nyia exclusions list ~/project
  nyia exclusions lockdown ~/project
  nyia --path ~/code/my-project exclusions status

  # Workspace mode (auto-detected from workspace.conf):
  nyia exclusions list              # Shows root + per-repo sections
  nyia exclusions status            # Shows per-repo config status
  nyia exclusions patterns          # Shows per-repo patterns
  nyia exclusions lockdown --workspace  # Lockdown all RW repos (skips RO)

Note: Built-in patterns auto-protect common sensitive files on every run.
      Use 'lockdown' when you want to exclude everything and whitelist manually.

Custom Exclusions:
  Add patterns to .nyiakeeper/exclusions.conf in your project. Edit it on the
  host, when no session is running: containers see a placeholder instead.
  Pattern matching follows gitignore conventions:

    .env.local              # Basename: matches anywhere in tree
    secrets/                # Basename dir: any 'secrets/' anywhere
    *.backup                # Glob: by extension anywhere
    config/database.yml     # Root-anchored: only at project root (has /)
    /src/                   # Root-anchored: explicit leading /
    /notes.txt              # Root-anchored file: explicit leading /
    **/private-logs/        # Explicit anywhere (root included): **/ prefix

  Override automatic exclusions with ! prefix (force-include):

    !.env.example           # Keep visible despite auto-exclusion
    !.aws/                  # Keep directory visible

  A '!' line cannot re-include a file inside an excluded directory (as in
  gitignore); 'list' warns about such a line. Re-include the directory: !secrets/

  Run 'nyia exclusions lockdown' to generate an exclude-everything config.
  Run 'nyia exclusions patterns' to see active patterns with anchoring info.
  See: docs/MOUNT_EXCLUSIONS.md for full documentation.

To disable exclusions temporarily:
  ENABLE_MOUNT_EXCLUSIONS=false nyia-claude "your prompt"
  Or use: nyia-claude --disable-exclusions "your prompt"

To disable globally:
  Edit $(get_nyiakeeper_home)/config/mount-exclusions.conf
  Set: ENABLE_MOUNT_EXCLUSIONS=false

EOF
}

# === DISPATCHER FUNCTION FOR RUNTIME ===
# This function is expected by the runtime dispatcher
handle_exclusions_command() {
    local subcommand="${1:-help}"
    shift || true
    
    case "$subcommand" in
        list)
            exclusions_list "$@"
            ;;
        test)
            exclusions_test "$@"
            ;;
        status)
            exclusions_status "$@"
            ;;
        patterns|pattern)
            exclusions_patterns "$@"
            ;;
        lockdown)
            exclusions_lockdown "$@"
            ;;
        audit)
            exclusions_audit "$@"
            ;;
        help|--help|-h)
            exclusions_help
            ;;
        *)
            print_error "Unknown exclusions command: $subcommand (see nyia exclusions --help)"
            exit 2
            ;;
    esac
}