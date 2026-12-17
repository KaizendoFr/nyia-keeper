#!/usr/bin/env bash
# SPDX-License-Identifier: AGPL-3.0-or-later OR Proprietary
# Copyright (c) 2024 Nyia Keeper Contributors

# shared.sh - Common utility functions for Nyia Keeper multi-provider system
# Shared across all providers: claude, codex, opencode, vibe

# Colors for output
RED='\033[0;31m'
GREEN='\033[0;32m'
YELLOW='\033[1;33m'
BLUE='\033[0;34m'
CYAN='\033[0;36m'
NC='\033[0m'

# Print functions with consistent formatting
print_status() {
    printf '%b🔧 %s%b\n' "${BLUE}" "$1" "${NC}"
}

print_info() {
    printf '%b📍 %s%b\n' "${BLUE}" "$1" "${NC}"
}

print_success() {
    printf '%b✅ %s%b\n' "${GREEN}" "$1" "${NC}"
}

print_warning() {
    printf '%b⚠️  %s%b\n' "${YELLOW}" "$1" "${NC}" >&2
}

print_error() {
    printf '%b❌ %s%b\n' "${RED}" "$1" "${NC}" >&2
}

# Platform detection and compatibility
get_platform() {
    case "$(uname -s)" in
        Darwin*) echo "macos" ;;
        Linux*) echo "linux" ;;
        *) echo "unknown" ;;
    esac
}

is_macos() {
    [[ "$(get_platform)" == "macos" ]]
}

is_linux() {
    [[ "$(get_platform)" == "linux" ]]
}

# --- WSL detection (Plan 291) ---
# Distinguishes WSL2 (supported) from WSL1 (unsupported — no Docker socket integration).
# Kernel markers: WSL2 = "...-microsoft-standard-WSL2" (or early-preview "...-microsoft-standard");
# WSL1 = "...-Microsoft". Test seams (_NYIA_PROC_VERSION) let BATS inject kernel strings.
_nyia_proc_version() { cat "${_NYIA_PROC_VERSION:-/proc/version}" 2>/dev/null; }
# A positive "this is WSL" signal, independent of the kernel string — so a Hyper-V/Azure
# native Linux guest that merely has "Microsoft" in /proc/version is NOT treated as WSL.
_nyia_has_wsl_signal() {
    [[ -n "${WSL_DISTRO_NAME:-}" ]] && return 0
    [[ -e /run/WSL ]] && return 0
    [[ -e /proc/sys/fs/binfmt_misc/WSLInterop ]] && return 0
    return 1
}

# is_wsl2 — true only for genuine WSL2. Cached.
_NYIA_IS_WSL2=""
is_wsl2() {
    if [[ -z "$_NYIA_IS_WSL2" ]]; then
        local pv; pv="$(_nyia_proc_version)"
        if [[ "$pv" == *microsoft-standard* || "$pv" == *WSL2* ]]; then
            _NYIA_IS_WSL2="true"                                    # explicit WSL2 kernel
        elif _nyia_has_wsl_signal && [[ "$pv" != *[Mm]icrosoft* ]]; then
            # WSL signal but no microsoft kernel string (custom kernel via .wslconfig, or a
            # test mock) → fail OPEN to WSL2 rather than mis-flag as WSL1.
            _NYIA_IS_WSL2="true"
        else
            _NYIA_IS_WSL2="false"                                  # WSL1, or not WSL at all
        fi
    fi
    [[ "$_NYIA_IS_WSL2" == "true" ]]
}

# is_wsl1 — true ONLY for genuine WSL1 (a positive WSL signal + a "microsoft" kernel that is
# NOT a WSL2 kernel). Defined POSITIVELY — never as `! is_wsl2` (that would false-reject a
# custom-kernel WSL2). Used to steer/reject WSL1 users toward WSL2.
is_wsl1() {
    _nyia_has_wsl_signal || return 1
    local pv; pv="$(_nyia_proc_version)"
    [[ "$pv" == *[Mm]icrosoft* ]] || return 1
    [[ "$pv" == *microsoft-standard* || "$pv" == *WSL2* ]] && return 1
    return 0
}

# Docker Desktop detection — true for macOS and WSL2
# Docker Desktop uses a Hyper-V VM, so --network host and --user mapping
# behave differently than native Linux Docker Engine
uses_docker_desktop() {
    is_macos || is_wsl2
}

# NTFS path heuristic — checks if a path is on a Windows drive mount
# Assumes default WSL2 automount: /mnt/<single-letter>/ = Windows drive
# Limitation: could false-positive on custom /mnt/x/ mounts, but this
# matches the standard WSL2 configuration
is_ntfs_path() {
    [[ "${1:-}" == /mnt/[a-z]/* ]]
}

# Configuration
get_project_home() {
    # Get the base directory for the project
    local script_dir="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
    echo "$(cd "$script_dir/../.." && pwd)"
}

# Cross-platform sha256sum (macOS has shasum, Linux has sha256sum)
portable_sha256sum() {
    if command -v sha256sum >/dev/null 2>&1; then
        sha256sum
    elif command -v shasum >/dev/null 2>&1; then
        shasum -a 256
    else
        openssl dgst -sha256 | sed 's/^.* //'
    fi
}

# Generate project hash for data isolation
get_project_hash() {
    local project_path="$1"
    echo "$project_path" | portable_sha256sum | cut -d' ' -f1 | cut -c1-12
}

# Platform-aware realpath function
portable_realpath() {
    local path="$1"
    if command -v realpath >/dev/null 2>&1; then
        realpath "$path"
    elif command -v greadlink >/dev/null 2>&1; then
        # GNU coreutils via Homebrew
        greadlink -f "$path"
    elif command -v readlink >/dev/null 2>&1; then
        # BSD readlink (limited functionality)
        readlink -f "$path" 2>/dev/null || {
            # Fallback for macOS
            python3 -c "import os; print(os.path.realpath('$path'))" 2>/dev/null || \
            python -c "import os; print(os.path.realpath('$path'))" 2>/dev/null || \
            echo "$path"
        }
    else
        # Last resort - use cd
        echo "$(cd "$path" 2>/dev/null && pwd)" || echo "$path"
    fi
}

# Convert relative path to absolute path
resolve_absolute_path() {
    local path="$1"
    if [[ "$path" == /* ]]; then
        # Already absolute
        echo "$path"
    else
        # Convert relative to absolute using portable realpath
        portable_realpath "$path" || {
            print_error "Path does not exist: $path"
            exit 1
        }
    fi
}

# _shared_need_safe_writer — load the no-follow writers (lib/exclusions-cache-utils.sh)
# when this file is used on its own; the launcher has them already. Fails closed.
_shared_need_safe_writer() {
    declare -f nyia_safe_write_under >/dev/null 2>&1 && return 0
    local here c
    here="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
    for c in "$here/../../lib/exclusions-cache-utils.sh" "$HOME/.local/lib/nyiakeeper/exclusions-cache-utils.sh"; do
        # shellcheck source=/dev/null  # dev tree or installed copy, chosen at run time
        [[ -f "$c" ]] && source "$c" && declare -f nyia_safe_write_under >/dev/null 2>&1 && return 0
    done
    echo "Nyia Keeper: safe-writer library missing; not writing under .nyiakeeper/" >&2
    return 1
}

# _shared_is_absent <path> — nothing there, not even a dangling link (Plan 373 review
# SF-2: `[[ ! -f ]]` is true for a dangling link, and the write then CREATED its target).
_shared_is_absent() {
    [[ ! -e "$1" && ! -L "$1" ]]
}

# Initialize .nyiakeeper directory with unified context structure
# Plan 373 review SF-2: every level is created with the no-follow mkdir and every file
# with nyia_safe_write_under, so a planted link (todo.md, plans/) is never followed.
init_nyiakeeper_dir() {
    local project_path="$1"
    local nyia_dir="$project_path/.nyiakeeper"
    local needs_repair=false

    # MIGRATION-COMPAT: auto-migrate old project dir if it exists
    local _nyia_dev_migration_ran=""     # declared HERE so the environment can never pre-set it
    # In a SOURCE checkout both blocks run (the markers are comments). Without this guard the
    # migration ran a SECOND time with the INSTALLED release's code, right after the dev code — the
    # same "installed copy wins" defect as the shared.sh load order in bin/common-functions.sh.
    if [[ -z "${_nyia_dev_migration_ran:-}" ]]; then
        source "$HOME/.local/lib/nyiakeeper/migration-compat.sh" 2>/dev/null && \
            migrate_project_dir_if_needed "$project_path"
    fi

    _shared_need_safe_writer || return 1

    # Create directory if it doesn't exist
    if [[ ! -d "$nyia_dir" ]]; then
        print_status "Initializing Nyia Keeper project context directory..."
        nyia_safe_mkdir_control_dir "$nyia_dir" || return 1
        needs_repair=true
    else
        # Check if essential files are missing
        if [[ ! -f "$nyia_dir/todo.md" ]] || [[ ! -d "$nyia_dir/plans" ]]; then
            print_status "Repairing incomplete Nyia Keeper structure..."
            needs_repair=true
        fi
    fi
    
    # Create or repair structure
    if [[ "$needs_repair" == "true" ]]; then
        # Create plans directory structure
        local plans_sub
        for plans_sub in critical core platform integrations; do
            nyia_safe_mkdir_under "$project_path" ".nyiakeeper/plans/$plans_sub" || return 1
        done
        
        # Create kanban-style todo.md if missing
        if _shared_is_absent "$nyia_dir/todo.md"; then
            nyia_safe_write_under "$project_path" ".nyiakeeper/todo.md" << EOF || return 1
# Project Todo List

## 🔥 Doing
- [ ] Analyze project structure and architecture - Priority: High - Plan: plans/core/analysis.md

## 📋 Ready
- [ ] Review existing code for patterns and conventions - Priority: High
- [ ] Set up development workflow - Priority: Medium

## 🧊 Backlog  
- [ ] Consider additional AI integrations - Priority: Low

## ✅ Done
- [x] Initialize Nyia Keeper project structure - Completed: $(date +%Y-%m-%d)

## 🚧 Blocked
# No current blockers
EOF

            print_success "Created todo.md file"
        fi
        
        # Create plans README if missing
        if _shared_is_absent "$nyia_dir/plans/README.md"; then
            nyia_safe_write_under "$project_path" ".nyiakeeper/plans/README.md" << EOF || return 1
# Implementation Plans

## Directory Structure
- **critical/**: High-priority plans that must be completed first
- **core/**: Core functionality implementation plans
- **platform/**: Platform-specific compatibility plans  
- **integrations/**: Assistant integration and feature plans

## Plan Naming Convention
Plans should be numbered for clear sequencing: 01-task-name.md

## Plan Template
Each plan should include:
- **Context**: Why this is needed
- **Scope**: What will be implemented
- **Dependencies**: What must be completed first
- **Implementation**: Step-by-step approach
- **Testing**: How to verify completion
EOF
            print_success "Created plans/README.md file"
        fi
        
        print_success "Nyia Keeper context directory structure complete"
    fi
}

# Initialize provider-specific context directory (within .nyiakeeper/)
init_provider_context() {
    local project_path="$1"
    local provider="$2"
    local nyia_dir="$project_path/.nyiakeeper"
    local context_dir="$nyia_dir/$provider"

    # Ensure .nyiakeeper exists first
    init_nyiakeeper_dir "$project_path" || return 1

    # Plan 373 review SF-2: a linked (or dangling) provider dir is refused, never followed
    if [[ -L "$context_dir" ]]; then
        print_error "Refusing to use $context_dir: it is a symlink (remove it on the host)"
        return 1
    fi
    if [[ ! -d "$context_dir" ]]; then
        print_status "Initializing $provider context within .nyiakeeper/..."
        # Create the dir and its commands directory for provider-specific commands
        nyia_safe_mkdir_under "$project_path" ".nyiakeeper/$provider/commands" || return 1

        # Create provider-specific context file (no decisions.md or todo.md)
        nyia_safe_write_under "$project_path" ".nyiakeeper/$provider/context.md" << EOF || return 1
# Project: $(basename "$project_path") - $provider Context

## Architecture Understanding
- Framework: [To be detected]
- Key patterns: [To be analyzed]
- Main technologies: [To be identified]

## Project Structure
- Key directories: [Important folders]
- Main entry points: [Important files]

## Current Session Focus
- Working on: [Current feature/task]
- Last session: New project analysis

## Code Insights
- [Key architectural insights]
- [Important implementation details]
- [Technical debt observations]

## Session Bridge
- Provider: $provider
- Initialized: $(date +%Y-%m-%d)
- [Cross-session continuity information]
EOF

        print_success "$provider context directory initialized in .nyiakeeper/"
    fi
}

# Show help for common options
show_common_help() {
    cat << 'EOF'
Common Options:
  --help|-h                       Show help
  --build                         Build Docker image
  --status                        Show current project info
  --path /other/project           Work on different project
  --write                         Write mode - can modify code
  --base-branch <branch>          Write mode with specific base branch

Git Integration:
  - Read-only mode (default): No Git operations, pure consultation
  - Write mode (--write): Creates work branch for modifications
  - Interactive session: Always creates work branch, auto-cleanup on exit
  - Exit cleanup: Empty branch deleted, changes prompt to keep or delete
  - Interactive commands: /branch, /switch, /commit, /push
  - PR creation: Must be done outside container for security (use gh pr create)

Environment:
  Current directory is mounted to /workspace in container
  Project context is automatically managed in provider-specific directory
  Authentication and theme saved globally (setup once, use everywhere)
EOF
}

# Validate project path
validate_project_path() {
    local project_path="$1"
    
    if [[ ! -d "$project_path" ]]; then
        print_error "Project path does not exist: $project_path"
        exit 1
    fi
    
    return 0
}

# Get provider-specific data directory
get_provider_data_dir() {
    local provider="$1"
    local project_path="$2"
    local project_home="$3"
    
    local project_hash=$(get_project_hash "$project_path")
    echo "$project_home/data/$provider/$project_hash"
}

# Get provider-specific global directory
get_provider_global_dir() {
    local provider="$1"
    local project_home="$2"
    
    echo "$project_home/$provider"
}

# Check if running in container
is_in_container() {
    [[ -f /.dockerenv ]]
}

# Get container name for provider
get_container_name() {
    local provider="$1"
    local project_path="$2"
    
    local project_name=$(basename "$project_path" | sed 's/[^a-zA-Z0-9._-]/-/g' | tr '[:upper:]' '[:lower:]')
    echo "nyiakeeper-$provider-$project_name-$(date +%s)"
}

# Common argument parsing helpers
parse_common_args() {
    local -n args_ref=$1
    local -n write_mode_ref=$2
    local -n base_branch_ref=$3
    local -n project_path_ref=$4
    
    while [[ ${#args_ref[@]} -gt 0 ]]; do
        case "${args_ref[0]}" in
            --write)
                write_mode_ref="true"
                args_ref=("${args_ref[@]:1}")
                ;;
            --base-branch)
                base_branch_ref="${args_ref[1]}"
                args_ref=("${args_ref[@]:2}")
                ;;
            --path)
                project_path_ref=$(resolve_absolute_path "${args_ref[1]}")
                args_ref=("${args_ref[@]:2}")
                ;;
            --help|-h)
                return 1  # Signal caller to show help
                ;;
            *)
                break
                ;;
        esac
    done
    
    return 0
}

# Environment variable helpers
check_env_var() {
    local var_name="$1"
    local var_value="${!var_name}"
    
    if [[ -z "$var_value" ]]; then
        print_warning "Environment variable $var_name is not set"
        return 1
    fi
    
    return 0
}

# File system helpers
ensure_directory() {
    local dir="$1"
    
    if [[ ! -d "$dir" ]]; then
        mkdir -p "$dir" || {
            print_error "Failed to create directory: $dir"
            return 1
        }
    fi
    
    return 0
}

# Configuration helpers
load_provider_config() {
    local provider="$1"
    local config_file="$2"
    
    if [[ -f "$config_file" ]]; then
        # Source the config file if it's a shell script
        if [[ "$config_file" == *.sh ]]; then
            source "$config_file"
        fi
    fi
}

# Error handling
handle_error() {
    local exit_code="$1"
    local error_message="$2"
    
    print_error "$error_message"
    exit "$exit_code"
}

# Signal handlers
setup_signal_handlers() {
    trap 'handle_interrupt' INT TERM
}

handle_interrupt() {
    print_warning "Received interrupt signal, cleaning up..."
    exit 130
}

# Version and compatibility
check_bash_version() {
    if [[ ${BASH_VERSION%%.*} -lt 4 ]]; then
        print_error "This script requires Bash 4.0 or later. Current version: $BASH_VERSION"
        exit 1
    fi
}

# Initialize shared environment
init_shared_environment() {
    # Set up signal handlers
    setup_signal_handlers
    
    # Check bash version
    check_bash_version
    
    # Set default values
    export NYIA_DEBUG="${NYIA_DEBUG:-false}"
}

# Package manager detection and support
detect_package_manager() {
    if is_macos; then
        if command -v brew >/dev/null 2>&1; then
            echo "homebrew"
        elif command -v port >/dev/null 2>&1; then
            echo "macports"
        else
            echo "none"
        fi
    elif is_linux; then
        if command -v apt >/dev/null 2>&1; then
            echo "apt"
        elif command -v yum >/dev/null 2>&1; then
            echo "yum"
        elif command -v dnf >/dev/null 2>&1; then
            echo "dnf"
        elif command -v pacman >/dev/null 2>&1; then
            echo "pacman"
        else
            echo "none"
        fi
    else
        echo "unknown"
    fi
}

has_homebrew() {
    is_macos && command -v brew >/dev/null 2>&1
}

get_gnu_command() {
    local cmd="$1"
    if has_homebrew; then
        case "$cmd" in
            realpath) command -v greadlink >/dev/null 2>&1 && echo "greadlink -f" || echo "readlink -f" ;;
            sed) command -v gsed >/dev/null 2>&1 && echo "gsed" || echo "sed" ;;
            awk) command -v gawk >/dev/null 2>&1 && echo "gawk" || echo "awk" ;;
            grep) command -v ggrep >/dev/null 2>&1 && echo "ggrep" || echo "grep" ;;
            *) echo "$cmd" ;;
        esac
    else
        echo "$cmd"
    fi
}

# Debug helpers
debug_log() {
    if [[ "${NYIA_DEBUG:-false}" == "true" ]]; then
        # The original trigger. Also what the box uses: NYIA_DEBUG is forwarded into the container (Plan 340).
        printf '%b🐛 DEBUG: %s%b\n' "${CYAN}" "$1" "${NC}" >&2
    elif declare -f nyia_log_debug >/dev/null 2>&1; then
        # Plan 453: on the host, log_level=debug (or -v) opens it too. Same text, same stream.
        local _dl_msg
        printf -v _dl_msg '%b🐛 DEBUG: %s%b' "${CYAN}" "$1" "${NC}"
        nyia_log_debug "$_dl_msg"
    fi
}

# Performance helpers
time_command() {
    # date +%s.%N is GNU-only (%N not supported on macOS BSD date)
    local start_time=$(date +%s)
    "$@"
    local end_time=$(date +%s)
    local duration=$(( end_time - start_time ))
    debug_log "Command took ${duration}s: $*"
}

# === PROMPT GENERATION AND CONTEXT MANAGEMENT ===

# Create local context directory for assistant (common across all assistants)
create_local_context_dir() {
    local project_path="$1"
    local assistant_cli="$2"
    local assistant_name="$3"
    
    local nyia_dir="$project_path/.nyiakeeper"
    local context_dir="$nyia_dir/$assistant_cli"
    
    # Ensure base .nyiakeeper directory exists
    init_nyiakeeper_dir "$project_path" || return 1

    # Plan 373 review MF-1/SF-2: a linked (or dangling) assistant dir is refused here, so
    # the prompt write that follows never targets a host dir such as ~/.claude
    if [[ -L "$context_dir" ]]; then
        print_error "Refusing to use $context_dir: it is a symlink (remove it on the host)"
        return 1
    fi

    # Create assistant-specific context directory
    if [[ ! -d "$context_dir" ]]; then
        print_status "Creating $assistant_name local context directory..."
        # Create the dir and its commands directory for assistant-specific commands
        nyia_safe_mkdir_under "$project_path" ".nyiakeeper/$assistant_cli/commands" || return 1
        
        # Generate context.md using common template
        generate_context_template "$project_path" "$assistant_cli" "$assistant_name" \
            | nyia_safe_write_under "$project_path" ".nyiakeeper/$assistant_cli/context.md" || return 1
        
        print_success "$assistant_name local context initialized in .nyiakeeper/$assistant_cli/"
    fi
    
    return 0
}

# Generate standard context.md template (assistant-agnostic)
generate_context_template() {
    local project_path="$1"
    local assistant_cli="$2"
    local assistant_name="$3"
    
    local project_name=$(basename "$project_path")
    local timestamp=$(date +%Y-%m-%d)
    
    cat << EOF
# Project: $project_name - $assistant_name Context

## Architecture Understanding
- Framework: [To be detected during first analysis]
- Key patterns: [To be analyzed from codebase structure]
- Main technologies: [To be identified from dependencies]
- Build system: [To be determined from config files]

## Project Structure
- Key directories: [Important folders to be mapped]
- Main entry points: [Critical files to be identified]
- Configuration files: [Settings and config to be cataloged]
- Documentation: [README, docs/ to be reviewed]

## Current Session Focus
- Working on: [Current feature/task - update as you work]
- Priority: [High/Medium/Low - set based on ../todo.md]
- Dependencies: [Blocked by or blocking other tasks]

## Code Insights
- [Key architectural insights discovered during sessions]
- [Important implementation details and patterns]
- [Technical debt observations and recommendations]
- [Security considerations and findings]

## Development Workflow
- Testing approach: [How tests are run and organized]
- Deployment process: [How changes are deployed]
- Code review process: [How changes are reviewed]
- Branch strategy: [Git workflow and branch naming]

## Session Bridge
- Provider: $assistant_cli
- Initialized: $timestamp
- Last session: New project analysis
- Cross-session continuity: [Information for next session]
- Shared project coordination: See ../todo.md and ../plans/ for project-wide tasks

## Commands and Shortcuts
- [Custom commands specific to this assistant]
- [Frequently used operations]
- [Project-specific automation]
EOF
}

# Ensure complete assistant context (consistent for all assistants)
ensure_assistant_context() {
    local project_path="$1"
    local assistant_cli="$2"
    local assistant_name="$3"
    local prompt_content="$4"
    
    if declare -f print_status_debug >/dev/null 2>&1; then print_status_debug "Ensuring complete $assistant_name context setup..."; fi   # Plan 460 R10
    
    # Create local context directory for ALL assistants (including Codex)
    if ! create_local_context_dir "$project_path" "$assistant_cli" "$assistant_name"; then
        print_error "Failed to create local context directory for $assistant_name"
        return 1
    fi
    
    print_success "$assistant_name context setup complete"
    return 0
}

# Codex global deployment removed - now uses standard project-local approach

# Note: get_nyiakeeper_home() is defined in common-functions.sh

# === REGISTRY SUPPORT ===

# Get Docker registry for images (ghcr.io vs local)
get_docker_registry() {
    # Priority order:
    # 1. Developer testing override (force registry)
    # 2. Custom registry configuration  
    # 3. Development default (local) / Runtime default (registry)
    
    # Developer testing override - force registry instead of local
    if [[ "${NYIA_FORCE_REGISTRY:-}" == "true" ]]; then
        echo "${NYIA_REGISTRY:-ghcr.io/kaizendofr}"
        return
    fi
    
    # Backward compatibility (temporary - will be removed)
    if [[ "${NYIA_USE_GHCR:-}" == "true" ]]; then
        echo "${NYIA_REGISTRY:-ghcr.io/${NYIA_GITHUB_USER:-kaizendofr}}"
        return
    fi
    
    # Error if deprecated NYIA_USE_LOCAL is used
    if [[ "${NYIA_USE_LOCAL:-}" == "true" ]]; then
        echo "Error: NYIA_USE_LOCAL is deprecated. Use --image parameter instead." >&2
        echo "Example: nyia-claude --image my-custom:latest" >&2
        exit 1
    fi
    
    
    # Runtime default: always use registry - organization namespace
    echo "${NYIA_REGISTRY:-ghcr.io/kaizendofr}"
}

# Resolve the installed host VERSION (Plan 270).
# Single source of truth for the host's nyia version, reused by the compat-guard
# env-pass. Precedence: NYIA_VERSION env override -> installed VERSION state file.
# Echoes the raw version string, or empty when none is known (dev/source checkouts).
_resolve_host_version() {
    if [[ -n "${NYIA_VERSION:-}" ]]; then
        printf '%s' "$NYIA_VERSION"
        return
    fi

    local _config_root="${XDG_CONFIG_HOME:-$HOME/.config}/nyiakeeper"
    local _version_file="$_config_root/VERSION"
    if [[ -f "$_version_file" ]]; then
        tr -d '[:space:]' < "$_version_file" | head -1
        return
    fi

    printf '%s'
}

# Resolve the host channel (Plan 270 — single shared resolver, R4/H1).
# Precedence: NYIA_CHANNEL env -> CHANNEL state file -> infer from installed
# VERSION (matches CI tagging: *-alpha.* -> alpha). Echoes the channel, or empty
# when it cannot be determined. Reused by _get_runtime_image_tag() and the
# compat-guard env-pass so channel logic is defined in exactly one place.
_resolve_host_channel() {
    local channel="${NYIA_CHANNEL:-}"

    local _config_root="${XDG_CONFIG_HOME:-$HOME/.config}/nyiakeeper"

    # If no channel env var, read from state file.
    if [[ -z "$channel" ]]; then
        local _channel_file="$_config_root/CHANNEL"
        if [[ -f "$_channel_file" ]]; then
            channel=$(tr -d '[:space:]' < "$_channel_file" | head -1)
        fi
    fi

    # VERSION-based fallback (Plan 227): when no CHANNEL file exists, infer
    # channel from installed version. Matches CI tagging: *-alpha.* -> alpha.
    if [[ -z "$channel" ]]; then
        local _installed_ver
        _installed_ver=$(_resolve_host_version)
        if [[ "$_installed_ver" == *-alpha.* ]]; then
            channel="alpha"
        elif [[ "$_installed_ver" == *-beta.* ]]; then
            channel="beta"
        fi
    fi

    # Normalize case so channel matching stays consistent with the container-side
    # compat guard (docker/shared/version-compat.sh), which lowercases the channel.
    # Canonical channels are lowercase, so this is a no-op for the normal
    # alpha/beta/latest values; it only affects a mixed-case env var or CHANNEL
    # state file (e.g. NYIA_CHANNEL=Beta). Without it such a value would fall
    # through _get_runtime_image_tag's case to :latest while the guard treated the
    # host as beta — a resolver/guard divergence.
    channel="$(printf '%s' "$channel" | tr '[:upper:]' '[:lower:]')"

    # Plan 320: BETA is the default channel. When there is no explicit channel and the installed
    # version gave no alpha/beta signal, resolve BETA (auto-migrate legacy no-CHANNEL installs) rather
    # than falling through to latest. An alpha-version install still resolves alpha above (frozen
    # bridge), so host channel and image tag stay consistent — no compat mismatch.
    if [[ -z "$channel" ]]; then
        channel="beta"
    fi

    printf '%s' "$channel"
}

# Resolve the Docker image tag to use for runtime images.
# Channel model (Plan 192):
#   - NYIA_IMAGE_TAG env var: explicit override (highest priority)
#   - NYIA_CHANNEL=alpha     -> use :alpha tag (manually promoted channel)
#   - NYIA_CHANNEL=beta      -> use :beta tag (manually promoted channel)
#   - NYIA_CHANNEL=latest    -> use :latest tag (newest published)
#   - default                -> :latest (same as "latest" channel)
# This function does NOT apply to local dev builds (handled by get_docker_registry).
_get_runtime_image_tag() {
    # Explicit override wins (for testing or exact version pulls). An explicitly chosen image is
    # NEVER auto-replaced later: see resolve_or_fallback_nyia_image() (Plan 346, D-3470).
    if [[ -n "${NYIA_IMAGE_TAG:-}" ]]; then
        echo "$NYIA_IMAGE_TAG"
        return
    fi

    # Plan 346: bind the image to the INSTALLED dist version, so "go back to the version that
    # worked" returns its image too, and the dist/image pairing a user runs is the pairing CI built.
    # Uses the ONE canonical host-version resolver (_resolve_host_version: NYIA_VERSION, then the
    # XDG VERSION file) — a second reader could disagree and make the host advertise one version
    # while running another's image (plan review R-High-1).
    # nyia_version_at_or_after_epoch() also does the validation: empty, dev, latest, malformed and
    # unknown prerelease families all fall through to the channel tag below.
    # Only the registry branches of the callers use this value, so local/dev naming is untouched.
    # An explicitly exported NYIA_CHANNEL is a deliberate "run this channel's image" instruction
    # (the CHANNEL *file* is just persisted install state and does NOT suppress coupling). Honour it,
    # for the same reason an explicit --image/NYIA_IMAGE_TAG is never silently replaced: a user's
    # explicit choice must win over an inference. (Plan 346; caught by the coherence test.)
    local _host_version
    if [[ -z "${NYIA_CHANNEL:-}" ]]; then
        _host_version="$(_resolve_host_version 2>/dev/null)"
    else
        _host_version=""
    fi
    if nyia_version_at_or_after_epoch "$_host_version"; then
        # The VERSION file ships without a leading "v" in-repo and with one once installed;
        # the ghcr tag always carries it.
        echo "v${_host_version#v}"
        return
    fi

    # Shared resolver (Plan 270): channel logic lives in _resolve_host_channel().
    local channel
    channel=$(_resolve_host_channel)

    case "${channel:-beta}" in
        alpha)   echo "alpha" ;;
        beta)    echo "beta" ;;
        latest)  echo "latest" ;;
        *)       echo "beta" ;;  # Plan 320: unknown/no channel defaults to beta (was latest)
    esac
}

# Release-version policy (the pinning epoch + its validated ordering). Tiny and side-effect free;
# shared verbatim with lib/auto-update.sh so the constant cannot drift (Plan 346, D-3469).
if [[ -z "${_NYIA_VERSION_POLICY_LOADED:-}" ]]; then
    if [[ -f "${BASH_SOURCE[0]%/*}/version-policy.sh" ]]; then
        # shellcheck source=/dev/null
        source "${BASH_SOURCE[0]%/*}/version-policy.sh"
    else
        # Fail SAFE: with no policy module, never bind to a version — keep the channel tag.
        nyia_version_at_or_after_epoch() { return 1; }
    fi
fi

# Get full image name with registry prefix
get_image_name() {
    local assistant="$1"
    local registry=$(get_docker_registry)
    local image_tag
    image_tag=$(_get_runtime_image_tag)

    if [[ -n "$registry" ]]; then
        # Registry: keep nyiakeeper- prefix (matches GHCR naming)
        echo "${registry}/nyiakeeper-${assistant}:${image_tag}"
    else
        # Local: no prefix (clean names for dev)
        echo "nyiakeeper/${assistant}:latest"
    fi
}

# Check if an image reference points to a registry (not a local name)
# Registry references have a dot or colon in the first path segment (before first /)
# Examples: ghcr.io/org/image:tag (true), docker.io/library/nginx (true), localhost:5000/img (true)
# Local:    nyiakeeper/claude:latest (false), myimage:tag (false)
is_registry_image() {
    local image="$1"
    # No slash means no registry prefix (e.g., "ubuntu" or "myimage:tag")
    [[ "$image" != */* ]] && return 1
    local first_segment="${image%%/*}"
    # Registry references have a dot (ghcr.io, docker.io) or colon (localhost:5000)
    [[ "$first_segment" == *.* ]] || [[ "$first_segment" == *:* ]]
}

# Get full image name for flavor images with dev mode support
# Used by build_docker_image() for consistent flavor tagging in BUILD phase
# @param assistant - assistant name (e.g., "claude", "codex")
# @param flavor - flavor name (e.g., "python", "node")
# @param dev_mode - "true" for branch-tagged image, "false" for :latest (default: false)
get_flavor_image_name() {
    local assistant="$1"
    local flavor="$2"
    local dev_mode="${3:-false}"

    local registry=$(get_docker_registry)
    local flavor_name="${assistant}-${flavor}"
    local image_tag
    image_tag=$(_get_runtime_image_tag)

    if [[ -n "$registry" ]]; then
        # Registry: use channel-aware tag (matches channel model, Plan 192)
        echo "${registry}/nyiakeeper-${flavor_name}:${image_tag}"
    elif [[ "$dev_mode" == "true" ]]; then
        # Dev mode: branch-tagged
        local branch=$(sanitize_branch_name "$(get_current_branch)")
        echo "nyiakeeper/${flavor_name}:dev-${branch}"
    else
        # Default local: latest tag
        echo "nyiakeeper/${flavor_name}:latest"
    fi
}

# Sanitize a project directory path into a Docker-safe slug
# Uses basename only (not full path) for readability.
# Two projects with the same basename will share a slug — this is a known limitation.
# @param path - directory path (required)
# @return Docker-safe slug: lowercase, alphanumeric + hyphens, max 30 chars
sanitize_project_slug() {
    local path="$1"

    if [[ -z "$path" ]]; then
        return 1
    fi

    # [a-z] also matches accented letters under a UTF-8 collating locale, and Docker
    # image names are ASCII only: force C for the sed and =~ classes below.
    local -x LC_ALL=C

    local slug
    slug=$(basename "$path")

    # Plan 351: map control bytes to a hyphen BEFORE the class passes below.
    # `sed` is line-oriented, so a newline never reaches s/[^a-z0-9-]/-/g and would
    # otherwise survive into the terminal diagnostics that interpolate this slug
    # (shared.sh :1244, :1250 and the project-scoping line below them).
    # MAP, do not delete: `tr -d` changes currently-accepted names — proj<TAB>after
    # goes from "proj-after" to "projafter" — which orphans any custom image already
    # built under the old name. Mapping is byte-identical for every control char
    # except LF, and makes LF behave like its siblings.
    # A bare '-' relies on tr padding SET2 with its last char. The '[-*]' form is a
    # GNU extension: uutils coreutils (Ubuntu's default tr) rejects it.
    slug=$(printf '%s' "$slug" | tr '\000-\037\177' '-')

    # Lowercase
    slug=$(echo "$slug" | tr '[:upper:]' '[:lower:]')

    # Replace non-alphanumeric with hyphens
    slug=$(echo "$slug" | sed 's/[^a-z0-9-]/-/g')

    # Collapse multiple hyphens
    slug=$(echo "$slug" | sed 's/--*/-/g')

    # Strip leading/trailing hyphens
    slug=$(echo "$slug" | sed 's/^-//; s/-$//')

    # Truncate to 30 chars
    slug="${slug:0:30}"

    # Strip trailing hyphen after truncation
    slug=$(echo "$slug" | sed 's/-$//')

    if [[ -z "$slug" ]]; then
        return 1
    fi

    # Plan 351: filter AND validate. The gate fails loudly if a future edit weakens
    # the filter above, instead of silently letting bad bytes reach the terminal.
    if [[ ! "$slug" =~ ^[a-z0-9][a-z0-9-]*$ ]]; then
        return 1
    fi

    echo "$slug"
}

# Development mode detection - only exists in development source
# Runtime distributions don't need this since features are preprocessed out


# === FLAVOR SYSTEM ===
# Validate flavor name format
validate_flavor_name() {
    local flavor="$1"
    
    # Check if flavor is empty
    if [[ -z "$flavor" ]]; then
        return 1
    fi
    
    # Validate flavor name against pattern: ^[a-z0-9]([a-z0-9-]*[a-z0-9])?$
    # - Must start with alphanumeric
    # - Can contain alphanumeric and hyphens
    # - Must end with alphanumeric (if more than one character)
    # - No consecutive hyphens, no leading/trailing hyphens
    if [[ "$flavor" =~ ^[a-z0-9]([a-z0-9-]*[a-z0-9])?$ ]] && [[ "$flavor" != *"--"* ]]; then
        return 0
    else
        return 1
    fi
}

# === CUSTOM PSEUDO-FLAVORS (Plan 266) ===
# Custom pseudo-flavors let users select a locally built custom overlay image
# through the familiar --flavor vocabulary instead of a long --image tag:
#   custom         -> default-base custom image
#   <base>-custom  -> custom image built from base flavor <base>
# They are LOCAL-only selectors and must never be rewritten to registry tags.

# Locate the flavors.list file shared across validators.
# Honors SCRIPT_DIR (used by lib/cli-parser.sh tests) first, then falls back to
# the project layout (lib/flavors.list, lib/nyiakeeper/flavors.list).
_locate_flavors_file() {
    local candidate
    local -a candidates=()

    [[ -n "${SCRIPT_DIR:-}" ]] && candidates+=("${SCRIPT_DIR}/flavors.list")

    local project_home
    project_home="$(get_project_home 2>/dev/null)" || project_home=""
    if [[ -n "$project_home" ]]; then
        candidates+=("${project_home}/lib/flavors.list")
        candidates+=("${project_home}/lib/nyiakeeper/flavors.list")
    fi

    for candidate in "${candidates[@]}"; do
        if [[ -f "$candidate" ]]; then
            echo "$candidate"
            return 0
        fi
    done

    return 1
}

# Detect a custom pseudo-flavor and echo its base flavor.
#   custom         -> echoes ""   (returns 0)
#   <base>-custom  -> echoes "<base>" by stripping ONLY the trailing -custom (returns 0)
#   anything else  -> returns 1 (not a custom pseudo-flavor)
# Note: this strips only the trailing "-custom", so hyphenated bases such as
# php-react-custom correctly yield base "php-react".
is_custom_pseudo_flavor() {
    local flavor="$1"

    if [[ "$flavor" == "custom" ]]; then
        echo ""
        return 0
    fi

    if [[ "$flavor" == *-custom ]]; then
        # Strip exactly the trailing "-custom" suffix.
        echo "${flavor%-custom}"
        return 0
    fi

    return 1
}

# Validate a custom pseudo-flavor.
#   custom         -> always valid (default base)
#   <base>-custom  -> valid only when <base> is a real flavor in flavors.list
# Returns 1 (and is not treated as custom) for anything that is not a custom
# pseudo-flavor. A future real "custom" entry in flavors.list cannot collide
# because "custom" is handled here as the empty-base pseudo-flavor only.
validate_custom_pseudo_flavor() {
    local flavor="$1"
    local base

    if ! base=$(is_custom_pseudo_flavor "$flavor"); then
        return 1
    fi

    # Bare "custom" (empty base) is always valid.
    if [[ -z "$base" ]]; then
        return 0
    fi

    # <base>-custom: the full remainder must be a real flavor.
    local flavors_file
    if ! flavors_file=$(_locate_flavors_file); then
        # No flavors.list available (dev fallback): accept format-valid bases.
        validate_flavor_name "$base"
        return $?
    fi

    if grep -q "^${base}|" "$flavors_file"; then
        return 0
    fi

    return 1
}

# Compute the LOCAL custom image name shared by build and resolution paths.
# Args: <assistant_name> [base_flavor] [project_path]
# Naming:
#   nyiakeeper/{assistant}[-{base}]-custom[-{project-slug}]:latest
# The project slug is appended ONLY when a project overlay exists for the
# assistant under project_path (matching build_custom_image() behavior). When
# project_path is empty/unset, the non-project name is returned (no malformed slug).
compute_custom_image_name() {
    local assistant_name="$1"
    local base_flavor="${2:-}"
    local project_path="${3:-}"

    local custom_image_name
    if [[ -n "$base_flavor" ]]; then
        custom_image_name="nyiakeeper/${assistant_name}-${base_flavor}-custom"
    else
        custom_image_name="nyiakeeper/${assistant_name}-custom"
    fi

    if [[ -n "$project_path" ]]; then
        local project_overlay="${project_path}/.nyiakeeper/${assistant_name}/overlay/Dockerfile"
        if [[ -f "$project_overlay" ]]; then
            local project_slug
            if project_slug=$(sanitize_project_slug "$project_path"); then
                custom_image_name="${custom_image_name}-${project_slug}"
            fi
        fi
    fi

    echo "${custom_image_name}:latest"
}

# === LOCAL-ONLY IMAGES (Plan 437 R4) ===
# A session whose image comes from a custom selector (--flavor custom | <f>-custom, typed or taken from
# nyia.conf) runs a LOCAL image the host built. Every container Nyia creates from it carries --pull=never,
# so a tag that disappears between the check and the run fails the run and can never be fetched from a
# registry. The mark is the SELECTION, not the image name: resolve_flavor_image runs inside $(...), so it
# cannot set a variable, and a name test would also catch a typed --image of the same name. Official
# flavors and plain launches are unchanged (they are pulled on first use, as before).
nyia_selection_is_local_only() {
    [[ -z "${DOCKER_IMAGE:-}" && -n "${FLAVOR:-}" ]] || return 1
    is_custom_pseudo_flavor "$FLAVOR" >/dev/null 2>&1
}

# nyia_local_only_pull_args — print the docker OPTION for a local-only selection, nothing otherwise. Used
# unquoted before the image argument: `docker run ... $(nyia_local_only_pull_args) ... "$image"`.
nyia_local_only_pull_args() {
    if nyia_selection_is_local_only; then printf '%s\n' "--pull=never"; fi
    return 0
}

# === CUSTOM IMAGE BASE TRACKING (Plan 339) ===
# A custom overlay image records the base it was built FROM in two labels, so a launch can
# tell the user when that base was refreshed underneath it (nyia update, a dev --build).
NYIA_CUSTOM_BASE_REF_LABEL="org.nyia.custom-base-ref"
NYIA_CUSTOM_BASE_ID_LABEL="org.nyia.custom-base-id"

# resolve_custom_base_image <assistant> [custom_base] — the base image a custom overlay is
# built FROM. Priority: BASE_IMAGE_OVERRIDE (dev) > flavor > default. The ONE place this
# rule lives, shared by build_custom_image and the launch-time check so they cannot disagree.
# Reuses the run-path image helpers so the base follows the same registry + channel-aware
# tag rules as normal image selection (Plan 269). Pure: prints the ref, nothing else.
resolve_custom_base_image() {
    local assistant_name="${1:-}"
    local custom_base="${2:-}"
    [[ -n "$assistant_name" ]] || return 1
    if [[ -n "$custom_base" ]]; then
        get_flavor_image_name "$assistant_name" "$custom_base" "false"
    else
        get_image_name "$assistant_name"
    fi
}

# _is_valid_custom_base_ref <ref> — a label value safe to pass to docker and to print:
# docker reference characters only, starting alphanumeric (never an option-like "-x").
# LC_ALL=C: under a UTF-8 collating locale [a-z] also matches accented letters.
_is_valid_custom_base_ref() {
    local -x LC_ALL=C
    [[ "${1:-}" =~ ^[A-Za-z0-9][A-Za-z0-9._/:@-]{0,254}$ ]]
}

# _is_valid_image_id <id> — exactly what `docker image inspect --format '{{.Id}}'` prints.
_is_valid_image_id() {
    local -x LC_ALL=C
    [[ "${1:-}" =~ ^sha256:[0-9a-f]{64}$ ]]
}

# _normalize_image_ref <ref> — an untagged ref means :latest, as docker reads it.
_normalize_image_ref() {
    local ref="$1"
    local last="${ref##*/}"
    if [[ "$last" != *:* && "$last" != *@* ]]; then
        ref="${ref}:latest"
    fi
    echo "$ref"
}

# _image_ref_repository <ref> — the ref without its tag or digest. Only a ':' in the LAST
# path component is a tag ("localhost:5000/x:1" -> "localhost:5000/x").
_image_ref_repository() {
    local ref="${1%%@*}"
    local last="${ref##*/}"
    if [[ "$last" == *:* ]]; then
        ref="${ref%:*}"
    fi
    echo "$ref"
}

# compare_custom_base_labels <label_ref> <label_id> <expected_ref> <current_id> — PURE.
# label_*: the custom image's labels; expected_ref: the base the launcher would use today;
# current_id: the CURRENT local Id of label_ref ("" when not present locally).
# Prints one of:
#   unlabeled   — no/empty/"<no value>"/malformed label (image predates Plan 339)
#   stale-id    — the labelled base ref now points to another image
#   stale-ref   — the launcher now uses another TAG of the same repository: the usual
#                 result of `nyia update` on a version-pinned install (Plan 346), or of a
#                 channel switch; the old tag may still be present with its old Id
#   ref-changed — the launcher now uses another repository/registry (soft hint)
#   unknown     — the labelled base is not present locally: nothing to compare
#   match       — up to date
compare_custom_base_labels() {
    local label_ref="${1:-}" label_id="${2:-}" expected_ref="${3:-}" current_id="${4:-}"
    if ! _is_valid_custom_base_ref "$label_ref" || ! _is_valid_image_id "$label_id"; then
        echo "unlabeled"; return 0
    fi
    if [[ -n "$current_id" && "$current_id" != "$label_id" ]]; then
        echo "stale-id"; return 0
    fi
    if [[ -n "$expected_ref" ]]; then
        local norm_label norm_expected
        norm_label=$(_normalize_image_ref "$label_ref")
        norm_expected=$(_normalize_image_ref "$expected_ref")
        if [[ "$norm_label" != "$norm_expected" ]]; then
            if [[ "$(_image_ref_repository "$norm_label")" == "$(_image_ref_repository "$norm_expected")" ]]; then
                echo "stale-ref"
            else
                echo "ref-changed"
            fi
            return 0
        fi
    fi
    if [[ -z "$current_id" ]]; then
        echo "unknown"; return 0
    fi
    echo "match"
}

# _read_image_label <image> <label> — the label value ("" when absent); non-zero when the
# image cannot be inspected.
_read_image_label() {
    local value
    value=$(docker image inspect --format "{{ index .Config.Labels \"$2\" }}" "$1" 2>/dev/null) || return 1
    [[ "$value" == "<no value>" ]] && value=""
    echo "$value"
}

# check_custom_image_base <custom_image> <assistant> [custom_base] — launch-time stale-base
# check for a custom pseudo-flavor image. Warns, never blocks: always returns 0. All output
# goes to stderr (the caller's stdout carries the image name). Only bash builtins + docker,
# so it costs two or three local inspects and stays silent when docker is missing.
check_custom_image_base() {
    local custom_image="${1:-}" assistant_name="${2:-}" custom_base="${3:-}"
    [[ -n "$custom_image" && -n "$assistant_name" ]] || return 0
    command -v docker >/dev/null 2>&1 || return 0

    local label_ref label_id expected_ref current_id=""
    label_ref=$(_read_image_label "$custom_image" "$NYIA_CUSTOM_BASE_REF_LABEL") || return 0
    label_id=$(_read_image_label "$custom_image" "$NYIA_CUSTOM_BASE_ID_LABEL") || return 0
    expected_ref=$(resolve_custom_base_image "$assistant_name" "$custom_base" 2>/dev/null) || expected_ref=""
    if _is_valid_custom_base_ref "$label_ref"; then
        current_id=$(docker image inspect --format '{{.Id}}' "$label_ref" 2>/dev/null) || current_id=""
        _is_valid_image_id "$current_id" || current_id=""
    fi

    local rebuild_cmd="nyia-${assistant_name} --build-custom-image"
    [[ -n "$custom_base" ]] && rebuild_cmd="${rebuild_cmd} --flavor ${custom_base}"

    case "$(compare_custom_base_labels "$label_ref" "$label_id" "$expected_ref" "$current_id")" in
        stale-id)
            {
                print_warning "Custom image ${custom_image} was built from an older base"
                print_warning "  base ${label_ref}: built on ${label_id:7:12}, now ${current_id:7:12}"
                print_warning "  rebuild it to get the updated base:  ${rebuild_cmd}"
                print_warning "  (launching the current custom image anyway)"
            } >&2 ;;
        stale-ref)
            # Neutral wording: an update and a channel switch both land here.
            {
                print_warning "Custom image ${custom_image} was built on a different base than this launcher uses"
                print_warning "  built on:       ${label_ref}"
                print_warning "  launcher uses:  ${expected_ref}"
                print_warning "  rebuild it to get the current base:  ${rebuild_cmd}"
                print_warning "  (launching the current custom image anyway)"
            } >&2 ;;
        ref-changed)
            print_status "Custom image ${custom_image} is based on ${label_ref}; this launcher now uses ${expected_ref}. To switch:  ${rebuild_cmd}" >&2 ;;
        unlabeled)
            print_status "Custom image ${custom_image} has no base record (built before base tracking); rebuild it once so base updates are detected:  ${rebuild_cmd}" >&2 ;;
    esac
    return 0
}

# Show helpful error message for missing flavors
show_flavor_error() {
    local assistant="$1"
    local flavor="$2"
    
    echo "" >&2
    echo "❌ Error: Flavor '$flavor' not found for assistant '$assistant'" >&2
    echo "" >&2
    echo "This could mean:" >&2
    echo "  • The flavor image hasn't been built yet" >&2
    echo "  • The flavor is not available in the registry" >&2
    echo "  • There was a network issue checking the registry" >&2
    echo "" >&2
    echo "Available options:" >&2
    echo "  1. Use a different flavor: nyia-$assistant --list-flavors" >&2
    echo "  2. Use default image: nyia-$assistant (without --flavor)" >&2
    echo "  3. Use custom image: nyia-$assistant --image your-image:tag" >&2
    echo "" >&2
    
    # Suggest similar flavors based on common typos
    case "$flavor" in
        nodejs|"node.js")
            echo "💡 Did you mean: --flavor node" >&2
            ;;
        python3)
            echo "💡 Did you mean: --flavor python or --flavor python311" >&2
            ;;
        nextjs*|next.js)
            echo "💡 Did you mean: --flavor nextjs" >&2
            ;;
        typescript|ts)
            echo "💡 Try: --flavor node (includes TypeScript support)" >&2
            ;;
        golang)
            echo "💡 Did you mean: --flavor go" >&2
            ;;
    esac
    echo "" >&2
}

# Resolve image name with flavor support
# Precedence: --image > --flavor > default
resolve_flavor_image() {
    local base_image_name="$1"
    local flavor="${2:-${FLAVOR:-}}"
    local docker_image="${3:-${DOCKER_IMAGE:-}}"
    
    # Extract assistant name from base image name
    local assistant_name=$(basename "$base_image_name" | sed 's/^nyiakeeper-//')
    
    # Precedence 1: Explicit --image flag (highest priority)
    if [[ -n "$docker_image" ]]; then
        echo "$docker_image"
        return 0
    fi
    
    # Precedence 2: --flavor flag
    if [[ -n "$flavor" ]]; then
        # Validate flavor name
        if ! validate_flavor_name "$flavor"; then
            print_error "Invalid flavor name: $flavor" >&2
            return 1
        fi

        # Custom pseudo-flavors (Plan 266) short-circuit BEFORE registry logic.
        # They are LOCAL custom overlay images, never registry/channel tags.
        local custom_base
        if custom_base=$(is_custom_pseudo_flavor "$flavor"); then
            if ! validate_custom_pseudo_flavor "$flavor"; then
                print_error "Unknown custom flavor base in '$flavor'" >&2
                print_error "Custom flavors must use a real base: 'custom' or '<base>-custom' (e.g. php-custom)" >&2
                return 1
            fi

            local custom_image
            custom_image=$(compute_custom_image_name "$assistant_name" "$custom_base" "${PROJECT_PATH:-}")

            # Verify the local custom image exists when Docker is available.
            # Missing/stale overlay or project-slug state must fail with actionable guidance.
            if command -v docker >/dev/null 2>&1; then
                if ! docker image inspect "$custom_image" >/dev/null 2>&1; then
                    local rebuild_base="${custom_base:-}"
                    print_error "Custom image not found locally: $custom_image" >&2
                    if [[ -n "$rebuild_base" ]]; then
                        print_error "Build it first:  nyia-${assistant_name} --build-custom-image --flavor ${rebuild_base}" >&2
                    else
                        print_error "Build it first:  nyia-${assistant_name} --build-custom-image" >&2
                    fi
                    print_error "Or run it explicitly:  nyia-${assistant_name} --image ${custom_image}" >&2
                    # Project-scoped naming (Plan 155): compute_custom_image_name only appends a
                    # project slug when THIS project has its own overlay Dockerfile, so an image
                    # built in another project directory carries a different tag. Mirror that exact
                    # condition — a resolvable slug alone does not mean a suffix was applied.
                    local _proj_overlay=""
                    local _proj_slug=""
                    if [[ -n "${PROJECT_PATH:-}" ]]; then
                        _proj_overlay="${PROJECT_PATH}/.nyiakeeper/${assistant_name}/overlay/Dockerfile"
                    fi
                    if [[ -n "$_proj_overlay" ]] && [[ -f "$_proj_overlay" ]] && _proj_slug=$(sanitize_project_slug "$PROJECT_PATH" 2>/dev/null) && [[ -n "$_proj_slug" ]]; then
                        print_error "Custom images are project-scoped: this name belongs to project '${_proj_slug}' — an image built in a different project directory uses a different tag" >&2
                    else
                        print_error "Custom images are project-scoped by overlay: this project has no overlay Dockerfile, so no project suffix was applied to the name above" >&2
                    fi
                    return 1
                fi
                # Plan 339: the image exists — tell the user if its base was refreshed since
                # it was built. Warn-only (always returns 0), stderr only.
                check_custom_image_base "$custom_image" "$assistant_name" "$custom_base"
            fi

            echo "$custom_image"
            return 0
        fi

        # Build flavor image name with registry support
        local registry=$(get_docker_registry)
        local image_tag
        image_tag=$(_get_runtime_image_tag)
        local flavor_image

        if [[ -n "$registry" ]]; then
            # Use registry with channel-aware tag (Plan 192)
            flavor_image="${registry}/nyiakeeper-${assistant_name}-${flavor}:${image_tag}"
        else
            # Local image with flavor
            flavor_image="nyiakeeper/${assistant_name}-${flavor}:latest"
        fi

        echo "$flavor_image"
        return 0
    fi
    
    # Precedence 3: Default image (lowest priority)
    # Use existing get_image_name function for consistency
    get_image_name "$assistant_name"
    return 0
}

# NOTE: Runtime builds get no is_development_mode function at all

# Initialize shared environment when sourced
if [[ "${BASH_SOURCE[0]}" != "${0}" ]]; then
    init_shared_environment
fi
