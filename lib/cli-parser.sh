#!/usr/bin/env bash
# SPDX-License-Identifier: AGPL-3.0-or-later OR Proprietary
# Copyright (c) 2024 Nyia Keeper Contributors

# Nyia Keeper Centralized CLI Parser
# Single source of truth for all CLI argument parsing and help system

set -e

# macOS ships Bash 3.2 — auto-detect and re-exec under Homebrew Bash 5.x if needed
# This shim MUST fire before any Bash 4+ code is sourced (input-validation.sh → shared.sh)
if [ "${BASH_VERSINFO[0]}" -lt 4 ] && [ -z "${_NYIA_BASH_REEXEC:-}" ]; then
    for _brew_bash in /opt/homebrew/bin/bash /usr/local/bin/bash; do
        if [ -x "$_brew_bash" ]; then
            export _NYIA_BASH_REEXEC=1
            exec "$_brew_bash" "$0" "$@"
        fi
    done
    echo "Error: Bash 4.0+ required. Current version: ${BASH_VERSION}" >&2
    echo "Install modern Bash with: brew install bash" >&2
    exit 1
fi
unset _NYIA_BASH_REEXEC

# Standard bash 4.0+ features used throughout

# Load input validation functions for security
cli_parser_dir="$(dirname "$(realpath "${BASH_SOURCE[0]}")")"
if [[ -f "$cli_parser_dir/input-validation.sh" ]]; then
    source "$cli_parser_dir/input-validation.sh"
fi

# Plan 453: log levels. Same directory in the checkout and in the installed layout (siblings).
if [[ -f "$cli_parser_dir/log-level.sh" ]]; then
    source "$cli_parser_dir/log-level.sh"
fi

# === GLOBAL VARIABLES ===
# These are set by parse_args() and used by calling scripts

# Mode flags
export SHOW_HELP="false"
export SHOW_STATUS="false"
export SHOW_VERSION="false"
export NO_CACHE="false"
export VERBOSE="false"
export LOGIN_ONLY="false"
export CHECK_REQUIREMENTS="false"  # Moved outside DEV_BUILD - needed in runtime
export SKIP_CHECKS="false"
# Plan 313a: headless mesh-reviewer flags (empty bounds -> the worker uses its lib defaults).
export MESH_WORKER="false"
export MESH_MAX_TASKS=""
export MESH_MAX_MINUTES=""
# Plan 313f: re-initialised on every parse so a value inherited from a parent wrapper's environment
# (the principal launches peers as child processes) can never leak into a peer's own launch.
MESH_REVIEWERS=""
MESH_REVIEWER_STRICT="false"
MESH_REVIEWER_IMAGES=""      # space-separated <cli>=<image> pairs (--reviewer-image)
MESH_REVIEWER_FLAVORS=""     # space-separated <cli>=<flavor> pairs (--reviewer-flavor)
MESH_LAST_REVIEWER=""        # the --reviewer the next --reviewer-image/--reviewer-flavor binds to
export SHELL_MODE="false"
export WEB_MODE="false"   # Plan 459: --web (T3 Code web UI, nyia-claude and nyia-opencodev2)
export SET_API_KEY="false"
export SETUP_MODE="false"
export LIST_IMAGES="false"
export DOCKER_IMAGE=""
export FLAVOR=""
export BUILD_EGRESS=""
# Named authentication profile selected via --profile (Plan 286). Empty => no CLI
# override; resolve_active_profile then falls back to global config, then "default".
export NYIA_AUTH_PROFILE_CLI=""
export LIST_FLAVORS="false"

# Agent persona selection (Plan 149)
export NYIA_AGENT=""
export LIST_AGENTS="false"

# Skill listing (Plan 177)
export LIST_SKILLS="false"

# Workspace init (Plan 199)

# Command approval mode (Plan 145)
export NYIA_COMMAND_MODE_CLI=""
# Plan 432: Codex's sandbox strategy (auto|bwrap|apparmor). --codex-sandbox for this launch; the launch
# environment's NYIA_CODEX_SANDBOX is captured HERE, before the launcher sources the global assistant
# .conf (which may assign the same name), so the resolver can tell the two tiers apart.
export NYIA_CODEX_SANDBOX_CLI=""
NYIA_CODEX_SANDBOX_ENV="${NYIA_CODEX_SANDBOX_ENV-${NYIA_CODEX_SANDBOX-}}"

# Plan 488: --default-models (nyia-opencodev2): leave OpenCode's hosted free models as shipped for this launch.
export NYIA_OPENCODEV2_DEFAULT_MODELS_CLI=""

# Mount exclusions flags (simplified)
export DISABLE_EXCLUSIONS="false"

# Plan 356: --hide = hide_footprint=local for this launch (wins over config). Empty = use config.
export NYIA_HIDE_FOOTPRINT_CLI=""

# --force-old-image: start an image below the session-config contract for THIS launch. A CLI flag only:
# deliberately NOT exported (no child, reviewer peer or later launch inherits it) and with no config key
# (project config is container-writable, Plan 388). Read by nyia_image_session_capability.
NYIA_FORCE_OLD_IMAGE_CLI=""

# Plan 383 R10: --launch-id names this launch's audit file (session-end/<id>.status). Not exported: a
# reviewer peer or a later launch must not reuse it. Validated here; reserved by nyia_launch_reserve.
NYIA_LAUNCH_ID_CLI=""

# Plan 386: --run-skill <skill> <plan> and --run-timeout <minutes>, the unattended launch. A CLI flag only: no
# config key, no environment variable, not exported (a reviewer peer or a later launch never inherits it), and
# deliberately absent from --help and the completions. The BUILT-IN skill list is code, one readonly array. The
# user may replace it with run-skills.conf in the Nyia home (Plan 478, lib/contract-run.sh): the parser checks
# the SHAPE of the name only, the host checks decide what is allowed. Every refusal of this feature exits 73
# (docs/AUTOMATE_CONTRACT.md section 10).
NYIA_RUN_SKILL_CLI=""
NYIA_RUN_PLAN_CLI=""
NYIA_RUN_TIMEOUT_CLI=""
# WHY the attribute, not "is it set": an inherited NYIA_RUN_SKILLS (a plain string from the environment) must
# never be the list. Anything that is not our readonly array is dropped first; a second load keeps the array.
if [[ "$(declare -p NYIA_RUN_SKILLS 2>/dev/null)" != "declare -ar NYIA_RUN_SKILLS="* ]]; then
    unset NYIA_RUN_SKILLS 2>/dev/null || true
    readonly -a NYIA_RUN_SKILLS=(nyia-plan-autoreview nyia-flow nyia-implement-plan nyia-code-review nyia-make-a-plan)
fi

# nyia_run_skill_ok <skill> - exactly one of the built-in list, compared whole (no glob, no prefix).
nyia_run_skill_ok() {
    local s
    for s in "${NYIA_RUN_SKILLS[@]}"; do [[ "${1-}" == "$s" ]] && return 0; done
    return 1
}

# nyia_run_skill_shape_ok <skill> - ^[a-z][a-z0-9-]{0,63}$ in the C locale (the shape of a name in the list file
# and of a skill directory; no slash, no dot, so a name never leaves the skills directory).
nyia_run_skill_shape_ok() {
    local -x LC_ALL=C
    [[ "${1-}" =~ ^[a-z][a-z0-9-]{0,63}$ ]]
}

# nyia_run_plan_ok <plan> - ^[0-9]{1,6}[a-z]?$ in the C locale (under a UTF-8 collation [a-z] and [0-9]
# also match other scripts' letters and digits).
nyia_run_plan_ok() {
    local -x LC_ALL=C
    [[ "${1-}" =~ ^[0-9]{1,6}[a-z]?$ ]]
}

# nyia_run_timeout_ok <minutes> - an integer from 5 to 720, no sign, no leading zero.
nyia_run_timeout_ok() {
    local -x LC_ALL=C
    [[ "${1-}" =~ ^[1-9][0-9]{0,2}$ ]] && (( $1 >= 5 && $1 <= 720 ))
}

# nyia_terminal_can_ask - the ONE test every launch-time gate asks before it prompts. In an unattended
# run no gate may prompt, even when the caller has a terminal: the answer must come from an earlier
# approval, never from whoever happens to sit there.
nyia_terminal_can_ask() {
    [[ -z "${NYIA_RUN_SKILL_CLI:-}" && -t 0 && -t 2 ]]
}

# Plan 436: --role <name>, the role of THIS session (wins over the project and global `role` config).
# Not exported and reset on every parse: a reviewer peer or a later launch never inherits it. Only the
# presence of a value is checked here: the launcher checks the name and looks the role file up where the
# project is known, so a bad name can be answered with the role names (nyia_role_resolve).
NYIA_ROLE_CLI=""

# validate_launch_id_arg <id> — ^[A-Za-z0-9._-]{1,64}$ in the C locale (a UTF-8 collation lets
# [A-Za-z] match accented letters).
validate_launch_id_arg() {
    local -x LC_ALL=C
    [[ "${1:-}" =~ ^[A-Za-z0-9._-]{1,64}$ ]]
}

# === FLAVOR VALIDATION ===
# Validates flavor against lib/flavors.list

validate_flavor() {
    local flavor="$1"
    local script_dir="${SCRIPT_DIR:-$(dirname "${BASH_SOURCE[0]}")}"
    local flavors_file="$script_dir/flavors.list"

    # Empty flavor is invalid
    if [[ -z "$flavor" ]]; then
        echo "Error: Flavor name cannot be empty" >&2
        return 1
    fi

    # If file doesn't exist, allow any flavor (dev mode fallback)
    if [[ ! -f "$flavors_file" ]]; then
        return 0
    fi

    # Check if flavor exists in list (exact match at start of line)
    if grep -q "^${flavor}|" "$flavors_file"; then
        return 0
    fi

    # Accept custom pseudo-flavors (Plan 266): custom / <base>-custom.
    # Uses the SHARED helper from shared.sh so parser and resolver agree.
    # custom is NOT in flavors.list (dynamic local selector), so it is checked here.
    if declare -f validate_custom_pseudo_flavor >/dev/null \
        && declare -f is_custom_pseudo_flavor >/dev/null; then
        if is_custom_pseudo_flavor "$flavor" >/dev/null 2>&1; then
            if validate_custom_pseudo_flavor "$flavor"; then
                return 0
            fi
            echo "Error: Unknown custom flavor base in '$flavor'" >&2
            echo "" >&2
            echo "Custom flavors select a locally built overlay image:" >&2
            echo "  custom          # default-base custom image" >&2
            echo "  <base>-custom   # e.g. php-custom, php-react-custom" >&2
            echo "" >&2
            echo "The <base> must be a real flavor. Build one first with:" >&2
            echo "  --build-custom-image --flavor ${flavor%-custom}" >&2
            return 1
        fi
    fi

    # Flavor not found - show helpful error
    echo "Error: Unknown flavor '$flavor'" >&2
    echo "" >&2
    echo "Available flavors:" >&2
    while IFS='|' read -r name desc; do
        [[ -z "$name" ]] && continue
        printf "  %-12s - %s\n" "$name" "$desc" >&2
    done < "$flavors_file"
    echo "" >&2
    echo "For custom images, use --image instead of --flavor" >&2
    return 1
}

# Configuration
export PROJECT_PATH=""
export BASE_BRANCH=""
export WORK_BRANCH=""
export CREATE_BRANCH="false"
export BUILD_CUSTOM_IMAGE=""

# RAG control flags (Plan 66 - Opt-in, Plan 88 - Config-based model)
export ENABLE_RAG="false"
# NYIA_RAG_MODEL comes from config file, not hardcoded here

# Command and arguments
export COMMAND=""
export ASSISTANT_NAME=""
export USER_PROMPT=""
export REMAINING_ARGS=()

# Context
export SCRIPT_TYPE=""  # "dispatcher" or "assistant"

# === ARGUMENT DEFINITIONS ===
# Using functions for bash 3.2 compatibility (instead of associative arrays)

# Get description for global arguments
get_global_arg_desc() {
    case "$1" in
        "--help,-h") echo "Show help information" ;;
        "--verbose,-v") echo "Enable verbose output (log level debug)" ;;
        "--version,-V") echo "Show installed version and exit" ;;
        "--path") echo "Work on different project directory" ;;
        *) echo "" ;;
    esac
}

# Get all global arguments
get_global_args() {
    echo "--help,-h --verbose,-v --version,-V --path"
}

# Get description for assistant arguments
get_assistant_arg_desc() {
    case "$1" in
        "--egress") echo "Build the egress-hardened variant (use with --build-custom-image)" ;;
        "--image") echo "Select specific Docker image (tag or repo:tag)" ;;
        "--profile") echo "Use a named profile: a separate account that keeps your content (auth-only); personas get their own" ;;
        "--role") echo "Role of this session: dev (default), devops, sysadmin, dba, general, chief-of-staff or your own role file (docs/ROLES.md)" ;;
        "--flavor") echo "Select assistant flavor/variant (e.g., node, python, rust). Default from config: nyia config project|global flavor=<name>; this flag wins. custom and <flavor>-custom pick a local image and are never pulled" ;;
        "--list-flavors") echo "List available flavors for this assistant" ;;
        "--no-cache") echo "Force Docker rebuild without cache (use with --build-custom-image)" ;;
        "--status") echo "Show assistant status, configs, and overlays (path, approval)" ;;
        "--list-images") echo "List all available Docker images for this assistant" ;;
        "--base-branch") echo "Specify Git base branch to work from" ;;
        "--work-branch") echo "Reuse existing work branch for your work" ;;
        "--create") echo "Create work branch if it doesn't exist (use with --work-branch)" ;;
        "--launch-id") echo "Name this launch's end-of-session audit file (docs/AUTOMATE_CONTRACT.md)" ;;
        "--build-custom-image") echo "Build one image with your personal and project overlays (asks when one is new or changed)" ;;
        "--setup") echo "Interactive model/provider setup (OpenCode)" ;;
        "--login") echo "Authenticate using the assistant container" ;;
        "--force") echo "Force operation (bypass authentication checks with --login)" ;;
        "--check-requirements") echo "Check system requirements (Git, Docker, permissions)" ;;
        "--skip-checks") echo "Skip automatic requirements checking" ;;
        "--shell") echo "Start interactive bash shell in container" ;;
        "--mcp-auth") echo "Authenticate an OAuth MCP server (opencode and opencodev2, native Linux only)" ;;
        "--set-api-key") echo "Helper to set OpenAI API key for team plan users" ;;
        "--disable-exclusions") echo "Disable mount exclusions for this session" ;;
        "--web") echo "Start T3 Code (web UI) beside the session; claude and opencodev2 only, loopback only" ;;
        "--require-audit") echo "Refuse to launch unless the audit log is ready (exit 76; also when audit_log=off)" ;;
        "--hide") echo "Keep Nyia's ignore rules out of the tracked .gitignore for this launch (hide_footprint=local)" ;;
        "--force-old-image") echo "Start an image older than this Nyia needs, for this launch only (UNSAFE: names the missing guards)" ;;
        "--prompt,-p") echo "Start the session with this first prompt" ;;
        "--agent") echo "Select agent persona for this session (e.g., reviewer, planner)" ;;
        "--list-agents") echo "List available agent personas for this assistant" ;;
        "--list-skills") echo "List available skills for this assistant" ;;
        "--command-mode") echo "Set command approval mode for this session (safe or full)" ;;
        "--default-models") echo "Keep OpenCode's own hosted free models for this launch (prompts may go to opencode.ai; nyia-opencodev2 only)" ;;
        "--codex-sandbox") echo "Codex's own sandbox in safe mode: auto (default), bwrap or apparmor" ;;
        "--rag") echo "Enable RAG codebase search (requires Ollama + NYIA_RAG_MODEL in config)" ;;
        "--rag-verbose") echo "Enable verbose debug logging for RAG indexing" ;;
        *) echo "" ;;
    esac
}

# Get all assistant arguments (for iteration)
get_assistant_args() {
    echo "--image --profile --role --flavor --list-flavors --no-cache --status --list-images --base-branch --work-branch,-w --create --launch-id --build-custom-image --egress --setup --login --check-requirements --skip-checks --shell --mcp-auth --set-api-key --disable-exclusions --hide --default-models --web --force-old-image --require-audit --agent --list-agents --list-skills --rag --rag-verbose"
}

# Get description for dispatcher arguments
get_dispatcher_arg_desc() {
    case "$1" in
        "config") echo "Show and set settings (view, get, project|global key=value)" ;;
        "list") echo "List the assistants (--compact: one line each)" ;;
        "status") echo "Show global Nyia Keeper status" ;;
        "ps") echo "List the running Nyia containers" ;;
        "web") echo "List the running web UIs and their address" ;;
        "restart") echo "Restart a plan sentinel container" ;;
        "exclusions") echo "Manage mount exclusions for security" ;;
        "workspace") echo "This project's multi-repository workspace (init, edit, status)" ;;
        "addon") echo "Host add-ons: list, show and run scripts on this machine" ;;
        "herdr") echo "Add your assistants to the menu of the Herdr app (setup)" ;;
        "audit") echo "The audit log: show, verify, status, stop (one sealed log of what the host observed)" ;;
        "protected-config") echo "Config files of an assistant that are read-only in sessions" ;;
        "mesh") echo "Internal review plumbing used by auto-review (not listed in help)" ;;
        "profile") echo "Profiles: list, create (a separate account, or a persona)" ;;
        "plans") echo "The plan store: migrate, status, decisions" ;;
        "todo") echo "Print the plan inventory (--write saves it to .nyiakeeper/todo.md)" ;;
        "git-history") echo "Review/reconcile the assistant's commits under a history cutoff" ;;
        "update") echo "Update management (status, list, check, install)" ;;
        "rollback") echo "Rollback to previous version" ;;
        "completions") echo "Generate shell auto-completion scripts (bash, zsh)" ;;
        "logo") echo "Display Nyia Keeper ASCII art" ;;
        *) echo "" ;;
    esac
}

# Get all dispatcher arguments (for iteration)
get_dispatcher_args() {
    echo "config list status ps web restart exclusions workspace addon herdr audit protected-config profile plans todo git-history update rollback completions logo"
}

# === HELP SYSTEM ===
show_dispatcher_help() {
    local script_name="$1"
    
    cat << EOF
Nyia Keeper Multi-Assistant Infrastructure =^•ᆺ•^= ~nya!

Usage:
  $script_name <command>                    # System management commands
  $script_name help <command>               # Help for one command (also: <command> --help)

Common tasks:
  nyia-claude                          # Start an assistant in this project (also nyia-codex ...)
  nyia-claude --login                  # Log in (once per assistant)
  $script_name config project key=value      # Set a value for this project
  $script_name exclusions lockdown     # Hide secrets from the assistants
  $script_name update                  # Update Nyia Keeper
  $script_name list                    # See which assistants are ready

Assistants: nyia-claude, nyia-codex, nyia-opencode, nyia-opencodev2, nyia-vibe

System Commands:
EOF
    
    for arg in $(get_dispatcher_args); do
        desc=$(get_dispatcher_arg_desc "$arg")
        printf "  %-20s # %s\n" "$arg" "$desc"
    done
    
    cat << EOF

Global Options:
EOF
    
    for arg in $(get_global_args); do
        desc=$(get_global_arg_desc "$arg")
        printf "  %-20s # %s\n" "$arg" "$desc"
    done
    
    cat << EOF

For assistant-specific help: nyia-<assistant> --help
EOF
}

# Helper function for prompt customization help section: a pointer, the details live in the docs.
show_prompt_customization_help() {
    local assistant_name="$1"

    cat << EOF

Prompt Customization:
  Add your own instructions for every assistant, or for ${assistant_name} only, in
  ~/.config/nyiakeeper/prompts/ (examples and a README are created there on first run).
  Read ~/.config/nyiakeeper/prompts/README.md first.
EOF
}

# True when an option exists for this assistant: some options belong to one or two assistants only.
_help_flag_applies() {
    local flag="$1" assistant="$2"
    case "$flag" in
        --setup) [[ "$assistant" == opencode ]] ;;
        --mcp-auth) [[ "$assistant" == opencode* ]] ;;
        --set-api-key|--codex-sandbox) [[ "$assistant" == codex ]] ;;
        --default-models) [[ "$assistant" == opencodev2 ]] ;;
        --web) [[ "$assistant" == claude || "$assistant" == opencodev2 ]] ;;
        *) return 0 ;;
    esac
}

show_assistant_help() {
    local assistant_name="$1"
    local thematic_alias="${2:-assistant}"
    
    # Source shared functions for development mode detection
    local script_dir; script_dir="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)" || true
    if [[ -f "$script_dir/../bin/common/shared.sh" ]]; then
        source "$script_dir/../bin/common/shared.sh"
    fi
    
    cat << EOF
Nyia Keeper ${assistant_name} Assistant - "I whisper in code. You commit in fear."

Usage:
  nyia-${assistant_name}                      # Interactive session
  nyia-${assistant_name} [options]            # Various operations

Quick Start:
  nyia-${assistant_name} --status             # Show configuration & overlays
  nyia-${assistant_name}                      # Start interactive session
  nyia-${assistant_name} --build-custom-image  # Build with your overlays (then: --flavor custom)
EOF

    if ! declare -f is_development_mode >/dev/null 2>&1; then
    cat << EOF

Power User Overlays (your own tools in the image):
  1. Write a Dockerfile at one of the two locations below, or at both
  2. nyia-${assistant_name} --build-custom-image   # builds one image with every overlay it finds
  3. nyia-${assistant_name} --flavor custom        # starts it; a launch without this uses no overlay

  Example overlay content:
    ARG BASE_IMAGE
    FROM \${BASE_IMAGE}
    USER root
    RUN apt-get update && apt-get install -y your-tools
    USER node
EOF
    fi
    cat << EOF

  Overlay locations (applied in order):
    1. Personal, for all your projects: ~/.config/nyiakeeper/${assistant_name}/overlay/Dockerfile
    2. Project, for this one only: ./.nyiakeeper/${assistant_name}/overlay/Dockerfile
  A session can write both files: Nyia shows a new or changed one and asks before it builds.
  See them: nyia-${assistant_name} --status shows which overlays exist, where, and if you approved them.

Operations:
  --shell                  # Interactive bash in container
  --login                  # Authenticate assistant
  --force                  # With --login: bypass the authentication check
  --prompt, -p <text>      # Start the session with this first prompt
  --status                 # Show current config, and your overlays: path and approval
  --list-images            # List the Docker images available for this assistant
EOF
    if _help_flag_applies --mcp-auth "$assistant_name"; then
        echo "  --mcp-auth [name]        # OAuth an MCP server (native Linux only)"
    fi
    cat << EOF
  Short forms: -i --image, -f --flavor, -s --status, -L --login, -a --agent, -li --list-images,
  -lf --list-flavors, -la --list-agents, -ls --list-skills.

Branch Strategy (default: work on current branch):
  -w, --work-branch <name> # Switch to specific work branch
  --create                 # Create work branch if it doesn't exist
  --launch-id <id>         # Name this launch's audit file (session-end/<id>.status)
  --base-branch <name>     # Specify Git base branch
  Protected branches (main, master + config) trigger an interactive prompt.
  Set NYIA_AUTO_BRANCH=true in config for old timestamped branch behavior.

Agent Personas:
  --agent <name>           # Select agent persona for this session
  --list-agents            # List available agent personas

Skills:
  --list-skills            # List available skills (project, shared, team, global)

Session Role:
  --role <name>            # Role: dev (default), devops, sysadmin, dba, general, chief-of-staff,
                           #   or your own role file (docs/ROLES.md). --status shows the role.
                           #   For every launch of a project: nyia config project role=<name>

Command Approval Mode:
  --command-mode <mode>    # Set mode: safe (default) or full
EOF
    if _help_flag_applies --codex-sandbox "$assistant_name"; then
        cat << EOF
  --codex-sandbox <s>      # Codex's sandbox in safe mode: auto (default), bwrap, apparmor
                           # apparmor needs Nyia's AppArmor profile, loaded once with sudo
EOF
    fi
    cat << EOF

Workspace Mode (Multi-Repository):
  Set up with: nyia workspace init | edit | status   (see: nyia workspace help)
  Create .nyiakeeper/workspace.conf with: <path> <ro|rw|rw+local> (one per line)
  RW repos: full git guards, branch sync; RO repos: read-only, no git needed
  Workspace is auto-detected; repos mounted at /workspace-repos/<name>-<hash>
  RAG disabled in workspace mode (multi-repo indexing not yet supported)

Flavors:
  --flavor <name>          # Select language flavor (e.g., python, node, rust-tauri)
  --flavor custom          # Select your locally built default-base custom image
  --flavor <base>-custom   # Select a local custom image (e.g. php-custom, php-react-custom)
  --list-flavors           # List available flavors for this assistant
  Default from config: nyia config project|global flavor=<name>.
  Order: --flavor > project > project shared > global. A custom flavor is never pulled.

Power User:
  --build-custom-image     # Build custom image with overlays
  --egress                 # Build the egress-hardened variant (with --build-custom-image)
  --no-cache               # Force rebuild without cache
EOF

    # Plan 460 R9a: the auto-review flags only. The --mesh-* flags stay parsed (the reviewer launcher and
    # the dev tools use them; get_assistant_arg_desc keeps their text) but are internal plumbing (Plan 457
    # owner decision), so --help does not list them. The reviewer names are the REVIEWER_V1_SET of
    # lib/reviewer-launcher.sh; tests/bats/test_help_doc_coherence.bats checks they agree.
    cat << EOF

Auto-review:
  --reviewer <cli>         # Attach a second assistant to review plans and code: codex | claude
                           #   (nyia-codex works too; repeatable). See docs/AUTOREVIEW.md
  --reviewer-image <ref>   # Image for the PRECEDING --reviewer (same meaning as --image)
  --reviewer-flavor <name> # Flavor for the PRECEDING --reviewer (same meaning as --flavor)
                           #   Default: the reviewer's own default image; with --image for the
                           #   session, the reviewer follows it (nyiakeeper/claude:X -> codex:X)
  --reviewer-strict        # Abort unless every --reviewer comes up (default: only with one)
EOF

    # Add prompt customization help
    show_prompt_customization_help "$assistant_name"

    cat << EOF

Configuration:
  --disable-exclusions     # Disable mount exclusions
  --hide                   # Hide Nyia's footprint: ignore rules in .git/info/exclude (this launch)
EOF
    if _help_flag_applies --web "$assistant_name"; then
        echo "  --web                    # Start T3 Code (web UI) beside the session (needs --command-mode full)"
    fi
    if _help_flag_applies --default-models "$assistant_name"; then
        echo "  --default-models         # Keep OpenCode's own hosted free models for this launch (prompts may go to opencode.ai)"
    fi
    cat << EOF
  --force-old-image        # UNSAFE, this launch only: start an image older than this Nyia needs
                           #   (session-config label too low). It prints the guards the image
                           #   lacks. Never set by config.
  --require-audit          # Refuse to launch unless the audit log is ready (exit 76; see nyia audit)
                           # Without a terminal, a launch that needs your approval ends with exit 77
                           # and prints the command to type once in a terminal
  --image <tag>           # Use specific image
  --profile <name>        # Named profile: separate account (auth-only keeps your content)
  --check-requirements    # Check system requirements
  --skip-checks           # Skip the automatic requirements check at launch
EOF
    if _help_flag_applies --setup "$assistant_name"; then
        echo "  --setup                  # Interactive model and provider setup"
    fi
    if _help_flag_applies --set-api-key "$assistant_name"; then
        echo "  --set-api-key            # Helper to set the OpenAI API key (team plan)"
    fi
    cat << EOF

RAG (Codebase Search):
  --rag                    # Enable RAG codebase search (requires Ollama + NYIA_RAG_MODEL config)
  --rag-verbose            # Enable verbose debug logging for RAG indexing
EOF


    cat << EOF

Global Options:
  --help, -h              # Show this help
  --version, -V           # Show installed version and exit
  --verbose, -v           # Verbose output (log_level debug)
  --path <dir>           # Work on different project

Log level (nyia config project log_level=<critical|warning|debug>; default critical):
  -v and NYIA_DEBUG=true switch on debug output at once, including the diagnostics before the
  project trust gate. A log_level in the project or global config applies after the trust gate;
  env NYIA_LOG_LEVEL beats it. Errors and security notices print at every level.

Examples:
  # Basic usage:
  nyia-${assistant_name}                        # Start interactive session
  nyia-${assistant_name} --status              # Check configuration
EOF

    if ! declare -f is_development_mode >/dev/null 2>&1; then
    echo ""
    echo "  # End-user examples:"
    local registry; registry="$(get_docker_registry)" || true
    cat << EOF
  cat > ~/.config/nyiakeeper/${assistant_name}/overlay/Dockerfile << 'OVERLAY'
FROM ${registry}/nyiakeeper-${assistant_name}:latest
RUN apt-get update && apt-get install -y your-tools
OVERLAY
  nyia-${assistant_name} --build-custom-image  # Build custom image
EOF
    fi

    cat << EOF

Environment:
  Project directory mounted to /workspace in container
  Authentication and settings saved globally
  Git integration automatic in write mode
  Overlay system provides runtime customization
EOF
}

# === ARGUMENT PARSING ===
parse_dispatcher_args() {
    while [[ $# -gt 0 ]]; do
        case $1 in
            --help|-h)
                SHOW_HELP="true"
                shift
                ;;
            --version|-V)
                SHOW_VERSION="true"
                return 0
                ;;
            --verbose|-v)
                export VERBOSE="true"
                shift
                ;;
            --path)
                # Plan 412: a host directory; the canonical path is kept, the raw value only for --verbose.
                _NYIA_PATH_ARG="${2-}"
                PROJECT_PATH="$(validate_host_dir_arg "${2-}")" || exit 1
                shift 2
                ;;
            exclusion)  COMMAND="exclusions";  shift; REMAINING_ARGS=("$@"); return 0 ;;   # singular aliases → canonical (334)
            plan)       COMMAND="plans";       shift; REMAINING_ARGS=("$@"); return 0 ;;
            completion) COMMAND="completions"; shift; REMAINING_ARGS=("$@"); return 0 ;;
            config|list|status|ps|web|restart|clean|exclusions|workspace|addon|herdr|audit|protected-config|mesh|profile|plans|todo|git-history|git-shallow|update|rollback|completions|logo|help)
                COMMAND="$1"
                shift
                REMAINING_ARGS=("$@")
                return 0
                ;;
            *)
                # First non-option argument should be the assistant name.
                if [[ -z "$ASSISTANT_NAME" ]]; then
                    if [[ "$1" == -* ]]; then
                        echo "Error: Option '$1' provided before assistant name" >&2
                        echo "Usage: $0 <assistant> [options]" >&2
                        exit 1
                    fi
                    ASSISTANT_NAME="$1"
                    shift
                    REMAINING_ARGS=("$@")
                    return 0
                else
                    echo "Error: Unknown dispatcher command: $1" >&2
                    exit 1
                fi
                ;;
        esac
    done
}

parse_assistant_args() {
    while [[ $# -gt 0 ]]; do
        case $1 in
            --help|-h)
                SHOW_HELP="true"
                return 0
                ;;
            --version|-V)
                SHOW_VERSION="true"
                return 0
                ;;
            --verbose|-v)
                export VERBOSE="true"
                shift
                ;;
            --path)
                # Plan 412: a host directory; the canonical path is kept, the raw value only for --verbose.
                _NYIA_PATH_ARG="${2-}"
                PROJECT_PATH="$(validate_host_dir_arg "${2-}")" || exit 1
                shift 2
                ;;
            --egress)
                # Build the egress-hardened variant. Pairs with --build (dev) OR
                # --build-custom-image (end users). NOT dev-only — end users need it for
                # --build-custom-image. (Plan 283)
                export BUILD_EGRESS="true"
                shift
                ;;
            --image|-i)
                if [[ -n "$2" && "$2" != -* ]]; then     # reject a following flag as the value (parity with --agent)
                    export DOCKER_IMAGE="$2"
                    shift 2
                else
                    echo "Error: --image requires an argument" >&2
                    echo "Usage: --image <tag|repo:tag>" >&2
                    exit 1
                fi
                ;;
            --profile)
                # Named authentication profile (multiple accounts per assistant, Plan 286).
                # Strict slug, no traversal — it becomes a path + docker -v arg.
                if [[ -z "${2:-}" ]]; then
                    echo "Error: --profile requires a name" >&2
                    echo "Usage: --profile <name>   (letters, digits, . _ - ; no '..')" >&2
                    exit 1
                fi
                if [[ "$2" != "default" ]] && { [[ "$2" == *".."* ]] || ! [[ "$2" =~ ^[A-Za-z0-9]([A-Za-z0-9._-]{0,62}[A-Za-z0-9])?$ ]]; }; then
                    echo "Error: Invalid --profile '$2'. Use letters, digits, . _ - (no '..', '/', ':' or spaces)." >&2
                    exit 1
                fi
                export NYIA_AUTH_PROFILE_CLI="$2"
                shift 2
                ;;
            --role)
                # Plan 436: the role of this session (one launch). The usual way is the project's own
                # config: nyia config project role=<name>.
                if [[ -z "${2:-}" || "$2" == -* ]]; then
                    echo "Error: --role requires a role name" >&2
                    echo "Usage: --role <name>   (dev, devops, sysadmin, dba, general, chief-of-staff, or your own role file)" >&2
                    exit 1
                fi
                # shellcheck disable=SC2034  # read by bin/common-functions.sh
                NYIA_ROLE_CLI="$2"
                shift 2
                ;;
            --flavor|-f)
                if [[ -z "${2:-}" || "$2" == -* ]]; then     # reject empty OR a following flag (parity with --agent)
                    echo "Error: --flavor requires an argument" >&2
                    echo "Usage: --flavor <flavor-name>" >&2
                    echo "Run --list-flavors to see available flavors" >&2
                    exit 1
                fi
                if ! validate_flavor "$2"; then
                    exit 1
                fi
                export FLAVOR="$2"
                shift 2
                ;;
            --list-flavors|--list-flavor|--flavors-list|-lf)
                export LIST_FLAVORS="true"
                shift
                ;;
            --no-cache)
                export NO_CACHE="true"
                shift
                ;;
            --status|-s)
                SHOW_STATUS="true"
                shift
                ;;
            --list-images|--list-image|-li)
                LIST_IMAGES="true"
                shift
                ;;
            --login|-L)
                LOGIN_ONLY="true"
                # Check if next argument is --force
                if [[ "$2" == "--force" ]]; then
                    export FORCE_LOGIN="true"
                    shift 2
                else
                    shift
                fi
                ;;
            --force)
                # Can be used standalone or will be caught by --login above
                export FORCE_LOGIN="true"
                shift
                ;;
            --check-requirements)
                CHECK_REQUIREMENTS="true"
                shift
                ;;
            --skip-checks)
                SKIP_CHECKS="true"
                shift
                ;;
            # Plan 313a/313f: the mesh flags. Their @DEV_BUILD gate was lifted 2026-10-08
            # (313f/decisions.md D-20261008-313F-CALL-UNGATE) once the 313d sentinel landed — the gate's
            # stated reason was "a fail-closed mesh cannot do its job", and --reviewer cannot launch a
            # peer on an installed build while --mesh-worker is stripped from it.
            --mesh-worker)
                # Plan 313a: launch this container as a headless mesh reviewer (poll loop) instead of
                # the interactive TUI. The entrypoint branches on NYIA_MESH_WORKER.
                MESH_WORKER="true"
                shift
                ;;
            --mesh-max-tasks)
                if [[ ! "$2" =~ ^[1-9][0-9]*$ ]]; then
                    echo "Error: --mesh-max-tasks requires a positive integer" >&2; return 1
                fi
                MESH_MAX_TASKS="$2"
                shift 2
                ;;
            --mesh-max-minutes)
                if [[ ! "$2" =~ ^[1-9][0-9]*$ ]]; then
                    echo "Error: --mesh-max-minutes requires a positive integer" >&2; return 1
                fi
                MESH_MAX_MINUTES="$2"
                shift 2
                ;;
            --reviewer)
                # Plan 313f: repeatable. The VALUE is a human-typed assistant name — the only source a
                # peer launch may ever come from (R7). Accepts `codex` or `nyia-codex`; validated again
                # (V1 set, != principal, de-dup) by reviewer_validate_set at launch.
                if [[ -z "${2:-}" || "$2" == -* || ! "$2" =~ ^(nyia-)?[a-z][a-z0-9-]{0,31}$ ]]; then
                    echo "Error: --reviewer requires an assistant name (e.g. --reviewer codex)" >&2; return 1
                fi
                MESH_REVIEWERS="${MESH_REVIEWERS:+$MESH_REVIEWERS }${2#nyia-}"
                MESH_LAST_REVIEWER="${2#nyia-}"
                shift 2
                ;;
            --reviewer-image|--reviewer-flavor)
                # Plan 313f: the image (or flavor) of the reviewer named by the PRECEDING --reviewer.
                # Passed through verbatim to that peer's own --image / --flavor, so it means exactly
                # what it means on a normal launch (a tag, a repo:tag, a registry ref, a flavor, a
                # custom pseudo-flavor). Human-typed only, like every other input of the launcher.
                local _rv_opt="$1" _rv_val="${2:-}"
                if [[ -z "$MESH_LAST_REVIEWER" ]]; then
                    echo "Error: $_rv_opt must follow the --reviewer it applies to (e.g. --reviewer nyia-codex $_rv_opt <value>)" >&2; return 1
                fi
                if [[ -z "$_rv_val" || "$_rv_val" == -* ]]; then
                    echo "Error: $_rv_opt requires a value" >&2; return 1
                fi
                if [[ " $MESH_REVIEWER_IMAGES $MESH_REVIEWER_FLAVORS " == *" ${MESH_LAST_REVIEWER}="* ]]; then
                    echo "Error: reviewer '$MESH_LAST_REVIEWER' already has an image or flavor — give one of --reviewer-image / --reviewer-flavor, once" >&2; return 1
                fi
                if [[ "$_rv_opt" == "--reviewer-image" ]]; then
                    # Same charset validate_image_name accepts; the peer's own launch validates again.
                    if [[ ! "$_rv_val" =~ ^[a-zA-Z0-9._/-]+(:[a-zA-Z0-9._-]+)?$ ]]; then
                        echo "Error: --reviewer-image: invalid image reference: $_rv_val" >&2; return 1
                    fi
                    MESH_REVIEWER_IMAGES="${MESH_REVIEWER_IMAGES:+$MESH_REVIEWER_IMAGES }${MESH_LAST_REVIEWER}=${_rv_val}"
                else
                    # Charset first: validate_flavor greps the flavor list with the value as a PATTERN,
                    # so `.*` passed it, and the pairs are later iterated unquoted (code review r2 SF-6).
                    if [[ ! "$_rv_val" =~ ^[a-zA-Z0-9][a-zA-Z0-9._-]{0,63}$ ]]; then
                        echo "Error: --reviewer-flavor: invalid flavor name: $_rv_val" >&2; return 1
                    fi
                    validate_flavor "$_rv_val" || return 1
                    MESH_REVIEWER_FLAVORS="${MESH_REVIEWER_FLAVORS:+$MESH_REVIEWER_FLAVORS }${MESH_LAST_REVIEWER}=${_rv_val}"
                fi
                shift 2
                ;;
            --reviewer-strict)
                MESH_REVIEWER_STRICT="true"
                shift
                ;;
            --run-skill)
                # Plan 386/478: both values checked here for their shape (the skill's name, the plan number or
                # inbox id); the host checks then authorize the name against the built-in list or the user's
                # list. The prompt is built later from these two values only (never from other command-line text).
                if [[ $# -lt 3 ]] || ! nyia_run_skill_shape_ok "$2" || ! nyia_run_plan_ok "$3"; then
                    echo "Error: --run-skill needs a skill name (^[a-z][a-z0-9-]{0,63}$) and a plan number (^[0-9]{1,6}[a-z]?$)" >&2
                    exit 73
                fi
                NYIA_RUN_SKILL_CLI="$2"
                NYIA_RUN_PLAN_CLI="$3"
                shift 3
                ;;
            --run-timeout)
                if ! nyia_run_timeout_ok "${2-}"; then
                    echo "Error: --run-timeout needs a whole number of minutes from 5 to 720" >&2
                    exit 73
                fi
                NYIA_RUN_TIMEOUT_CLI="$2"
                shift 2
                ;;
            --shell)
                SHELL_MODE="true"
                shift
                ;;
            --mcp-auth)
                MCP_AUTH_MODE="true"
                # An optional server name; anything starting with - is the next flag, not a name.
                if [[ -n "${2:-}" && "${2:0:1}" != "-" ]]; then
                    # shellcheck disable=SC2034  # read by bin/common-functions.sh
                    MCP_AUTH_NAME="$2"
                    shift
                fi
                shift
                ;;
            --set-api-key)
                SET_API_KEY="true"
                shift
                ;;
            --setup)
                SETUP_MODE="true"
                shift
                ;;
            --disable-exclusions|--disable-exclusion)
                export DISABLE_EXCLUSIONS="true"
                export ENABLE_MOUNT_EXCLUSIONS="false"
                shift
                ;;
            --hide)
                export NYIA_HIDE_FOOTPRINT_CLI="local"
                shift
                ;;
            --default-models)
                export NYIA_OPENCODEV2_DEFAULT_MODELS_CLI=1
                shift
                ;;
            --web)
                export WEB_MODE="true"
                shift
                ;;
            --require-audit)
                NYIA_REQUIRE_AUDIT=1   # Plan 461: refuse to launch unless the audit log is ready
                shift
                ;;
            --force-old-image)
                NYIA_FORCE_OLD_IMAGE_CLI="true"
                shift
                ;;
            --base-branch)
                if [[ -n "$2" ]]; then
                    BASE_BRANCH="$2"
                    shift 2
                else
                    echo "Error: --base-branch requires an argument" >&2
                    echo "Usage: --base-branch <branch-name>" >&2
                    exit 1
                fi
                ;;
            --work-branch|-w)
                if [[ -n "$2" ]]; then
                    WORK_BRANCH="$2"
                    shift 2
                else
                    echo "Error: --work-branch requires an argument" >&2
                    echo "Usage: --work-branch <branch-name>" >&2
                    exit 1
                fi
                ;;
            --create)
                CREATE_BRANCH="true"
                shift
                ;;
            --launch-id)
                if ! validate_launch_id_arg "${2-}"; then
                    echo "Error: --launch-id requires an id of 1 to 64 characters from A-Z a-z 0-9 . _ -" >&2
                    exit 1
                fi
                NYIA_LAUNCH_ID_CLI="$2"
                shift 2
                ;;
            --build-custom-image)
                BUILD_CUSTOM_IMAGE="true"
                shift
                ;;
            --prompt|-p)
                if [[ -n "$2" ]]; then
                    USER_PROMPT="$2"
                    shift 2
                else
                    echo "Error: --prompt requires an argument" >&2
                    echo "Usage: --prompt \"Your prompt text\"" >&2
                    exit 1
                fi
                ;;
            --agent|-a)
                if [[ -z "${2:-}" || "$2" == -* ]]; then
                    echo "Error: --agent requires an agent name" >&2
                    echo "Usage: --agent <name>" >&2
                    echo "Run --list-agents to see available agents" >&2
                    exit 1
                fi
                if ! validate_agent_name "$2"; then
                    exit 1
                fi
                export NYIA_AGENT="$2"
                shift 2
                ;;
            --list-agents|--list-agent|-la)
                export LIST_AGENTS="true"
                shift
                ;;
            --list-skills|--list-skill|-ls)
                export LIST_SKILLS="true"
                shift
                ;;
            --workspace-init|--workspace-edit)
                # Plan 407 (beta, no compatibility): a workspace is the project's, not an assistant's.
                # Refused at parse time, before anything reads or writes the project.
                echo "Error: $1 moved to: nyia workspace ${1#--workspace-}" >&2
                exit 1
                ;;
            --command-mode)
                if [[ -z "${2:-}" || "$2" == -* ]]; then
                    echo "Error: --command-mode requires a value (safe or full)" >&2
                    exit 1
                fi
                case "$2" in
                    safe|full) ;;
                    *)
                        echo "Error: Invalid command mode '$2'. Valid values: safe, full" >&2
                        exit 1
                        ;;
                esac
                export NYIA_COMMAND_MODE_CLI="$2"
                shift 2
                ;;
            --codex-sandbox)
                if [[ -z "${2:-}" || "$2" == -* ]]; then
                    echo "Error: --codex-sandbox requires a value (auto, bwrap or apparmor)" >&2
                    exit 1
                fi
                case "$2" in
                    auto|bwrap|apparmor) ;;
                    *)
                        echo "Error: Invalid --codex-sandbox value. Valid values: auto, bwrap, apparmor" >&2
                        exit 1
                        ;;
                esac
                export NYIA_CODEX_SANDBOX_CLI="$2"
                shift 2
                ;;
            --rag)
                export ENABLE_RAG="true"
                shift
                ;;
            --rag-verbose)
                # Was advertised (help/completions/docs) but had no parse arm → "Unknown option" + exit.
                # Verbose implies RAG on; forward NYIA_RAG_VERBOSE so the indexer can honor it.
                export ENABLE_RAG="true"
                export NYIA_RAG_VERBOSE="true"
                shift
                ;;
            *)
                # Strict validation: reject unknown options
                if [[ "$1" == -* ]]; then
                    # Source shared functions for development mode detection
                    local script_dir; script_dir="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)" || true
                    if [[ -f "$script_dir/../bin/common/shared.sh" ]]; then
                        source "$script_dir/../bin/common/shared.sh"
                    fi
                    
                    echo "Error: Unknown option: $1" >&2
                    echo "" >&2
                    echo "Valid options:" >&2
                    echo "  --status             Show assistant status and available images" >&2
                    echo "  --login              Authenticate using the assistant container" >&2
                    echo "  --shell              Interactive shell in container" >&2
                    echo "  --check-requirements Check system requirements" >&2
                    echo "  --path <dir>         Work on different project directory" >&2
                    echo "  --verbose, -v        Enable verbose output" >&2
                    echo "  --command-mode <m>   Set command mode: safe (default) or full" >&2
                    echo "  --codex-sandbox <s>  Codex's sandbox in safe mode: auto, bwrap, apparmor" >&2
                    echo "  --role <name>        Role of this session: dev, devops, sysadmin, dba, general, chief-of-staff" >&2
                    echo "  --help, -h           Show help" >&2
                    
                    echo "" >&2
                    echo "Additional options:" >&2
                    echo "  --build-custom-image Build custom image with overlays" >&2
                    echo "  --no-cache           Force rebuild without cache (use with --build-custom-image)" >&2
                    echo "  --base-branch <name> Specify Git base branch" >&2
                    echo "  -w, --work-branch <name> Switch to specific work branch" >&2
                    echo "  --create             Create work branch if it doesn't exist" >&2
                    echo "" >&2
                    echo "Example: nyia-claude --build-custom-image --no-cache" >&2
                    
                    exit 1
                fi
                
                # Check if --help is in the remaining arguments
                local check_arg
                for check_arg in "$@"; do
                    if [[ "$check_arg" == "--help" || "$check_arg" == "-h" ]]; then
                        SHOW_HELP="true"
                        return
                    fi
                done
                
                # Check for common dispatcher commands used incorrectly
                if [[ "$1" == "exclusions" || "$1" == "mesh" || "$1" == "profile" || "$1" == "config" || "$1" == "list" || "$1" == "status" || "$1" == "clean" || "$1" == "workspace" || "$1" == "plans" || "$1" == "todo" || "$1" == "git-history" ]]; then
                    echo "Error: '$1' is a system command, not an assistant command" >&2
                    echo "" >&2
                    echo "For system commands, use the dispatcher:" >&2
                    echo "  nyia $1                    # Basic usage" >&2
                    echo "  nyia --path /path $1       # With custom path" >&2
                    echo "" >&2
                    echo "For assistant usage:" >&2
                    echo "  nyia-claude                       # Interactive mode" >&2
                    echo "  nyia-codex                        # Interactive mode" >&2
                    echo "  nyia-opencode --help              # Show assistant help" >&2
                    exit 1
                fi
                
                # An undashed token that matches a known flag is almost certainly a missing "--"
                # (e.g. `nyia-claude list-images` -> `--list-images`). Suggest it rather than
                # falling through to the generic "direct text prompt" rejection below.
                local _known _flag
                for _known in $(get_assistant_args); do
                    _flag="${_known%%,*}"
                    if [[ "--$1" == "$_flag" ]]; then
                        echo "Error: '$1' is not a command - did you mean '--$1'?" >&2
                        echo "" >&2
                        echo "Try:  nyia-${ASSISTANT_NAME:-<assistant>} --$1" >&2
                        echo "" >&2
                        exit 1
                    fi
                done

                # Reject direct text arguments - use interactive mode
                echo "Error: Direct text prompts not supported" >&2
                echo "" >&2
                echo "Bad:  nyia-claude 'help me'" >&2
                echo "Good: nyia-claude              # Interactive mode" >&2
                echo "" >&2
                exit 1
                ;;
        esac
    done
}

# === MAIN PARSING FUNCTION ===
parse_args() {
    local script_type="$1"
    shift
    
    SCRIPT_TYPE="$script_type"
    local _pa_rc=0
    
    # Reset all variables to defaults
    export SHOW_HELP="false"
    export SHOW_STATUS="false"
    # Outside the dev block on purpose: the shipped edition reads these too, and a variable of the same name in the
    # user's environment (DEV_MODE is a common one) must have no effect (Plan 509 R10).
    export BUILD_IMAGE="false"
    export DEV_MODE="false"
    export BASE_IMAGE_OVERRIDE=""
    unset MCP_AUTH_MODE FORCE_LOGIN
    export NO_CACHE="false"
    export VERBOSE="false"
    export LOGIN_ONLY="false"
    export SKIP_CHECKS="false"
    export MESH_WORKER="false"
    export MESH_MAX_TASKS=""
    export MESH_MAX_MINUTES=""
    # Plan 313f: reset per PARSE, not only per file load. The file-level initialisation alone left
    # these set across two parses in one process — my own SF-3 fix claimed "re-initialised on every
    # parse" and was not; the test that says so now exists (test_mesh_flags.bats).
    MESH_REVIEWERS=""
    # shellcheck disable=SC2034  # read by bin/common-functions.sh
    MESH_REVIEWER_STRICT="false"
    MESH_REVIEWER_IMAGES=""; MESH_REVIEWER_FLAVORS=""; MESH_LAST_REVIEWER=""
    export SHELL_MODE="false"
    export WEB_MODE="false"
    export NYIA_OPENCODEV2_DEFAULT_MODELS_CLI=""
    export SET_API_KEY="false"
    export SETUP_MODE="false"
    export LIST_FLAVORS="false"
    export NYIA_AGENT=""
    export LIST_AGENTS="false"
    export LIST_SKILLS="false"
    export DISABLE_EXCLUSIONS="false"
    export NYIA_HIDE_FOOTPRINT_CLI=""
    NYIA_FORCE_OLD_IMAGE_CLI=""
    # shellcheck disable=SC2034  # read by bin/common-functions.sh
    NYIA_REQUIRE_AUDIT=""   # Plan 461
    # shellcheck disable=SC2034  # read by lib/host-git.sh
    NYIA_LAUNCH_ID_CLI=""
    NYIA_RUN_SKILL_CLI=""; NYIA_RUN_TIMEOUT_CLI=""   # Plan 386
    # shellcheck disable=SC2034  # read by lib/contract-run.sh
    NYIA_RUN_PLAN_CLI=""
    export PROJECT_PATH=""
    _NYIA_PATH_ARG=""
    export FLAVOR=""
    export BASE_BRANCH=""
        export COMMAND=""
    export ASSISTANT_NAME=""
    export USER_PROMPT=""
    REMAINING_ARGS=()
    
    case "$script_type" in
        "dispatcher")
            parse_dispatcher_args "$@" || _pa_rc=$?
            ;;
        "assistant")
            parse_assistant_args "$@" || _pa_rc=$?
            ;;
        *)
            echo "Error: Invalid script type: $script_type" >&2
            exit 1
            ;;
    esac
    # Plan 453 Approach 2, stage A: ONCE, after the WHOLE command line was parsed by the grammar above (so a
    # -v that is the value of an option, or that follows a prompt, never counts, and a trailing -v beats an
    # invalid NYIA_LOG_LEVEL with no premature warning). Config tiers are stage B, after the trust gate.
    nyia_log_stage_a
    return "$_pa_rc"   # the parser's own status (a bad flag value returns 1): stage A never masks it
}

# === VALIDATION ===
# Plan 386 R1: --run-skill is a launch of its own. It needs --reviewer and shares the command line with no
# other mode: every flag that replaces the session, prints something, builds, logs in or lowers a guard
# is refused (exit 73), and --run-timeout means nothing without it.
_validate_run_skill_args() {
    local _rs_conflict=""
    if [[ -z "${NYIA_RUN_SKILL_CLI:-}" ]]; then
        if [[ -n "${NYIA_RUN_TIMEOUT_CLI:-}" ]]; then
            echo "Error: --run-timeout only applies to --run-skill" >&2
            exit 73
        fi
        return 0
    fi
    if [[ -z "${MESH_REVIEWERS:-}" ]]; then
        echo "Error: --run-skill needs an attached reviewer (--reviewer <cli>)" >&2
        exit 73
    fi
    [[ -n "$USER_PROMPT" ]] && _rs_conflict="--prompt"
    [[ "$SHELL_MODE" == "true" ]] && _rs_conflict="--shell"
    [[ "${MCP_AUTH_MODE:-false}" == "true" ]] && _rs_conflict="--mcp-auth"
    [[ "$DISABLE_EXCLUSIONS" == "true" ]] && _rs_conflict="--disable-exclusions"
    [[ "$MESH_WORKER" == "true" ]] && _rs_conflict="--mesh-worker"
    [[ "${WEB_MODE:-false}" == "true" ]] && _rs_conflict="--web"
    [[ "$LOGIN_ONLY" == "true" ]] && _rs_conflict="--login"
    [[ "$SET_API_KEY" == "true" ]] && _rs_conflict="--set-api-key"
    [[ "$SETUP_MODE" == "true" ]] && _rs_conflict="--setup"
    [[ "${BUILD_IMAGE:-false}" == "true" ]] && _rs_conflict="--build"
    [[ "${BUILD_CUSTOM_IMAGE:-false}" == "true" ]] && _rs_conflict="--build-custom-image"
    [[ "${DRY_RUN:-false}" == "true" ]] && _rs_conflict="--dry-run"
    [[ "${NYIA_FORCE_OLD_IMAGE_CLI:-}" == "true" ]] && _rs_conflict="--force-old-image"
    [[ "$SHOW_HELP" == "true" || "$SHOW_STATUS" == "true" || "$SHOW_VERSION" == "true" || "$LIST_IMAGES" == "true" \
       || "$LIST_FLAVORS" == "true" || "$LIST_AGENTS" == "true" || "$LIST_SKILLS" == "true" \
       || "${CHECK_REQUIREMENTS:-false}" == "true" ]] && _rs_conflict="an information flag"
    if [[ -n "$_rs_conflict" ]]; then
        echo "Error: --run-skill cannot be combined with $_rs_conflict" >&2
        exit 73
    fi
}

validate_args() {
    _validate_run_skill_args
    # Validate and normalize paths if provided
    if [[ -n "$PROJECT_PATH" ]]; then
        # Plan 412: the same validator as the parser, again on the value it produced (idempotent) or
        # on a PROJECT_PATH set another way; the canonical path is what every later guard sees.
        local original_path="${_NYIA_PATH_ARG:-$PROJECT_PATH}" REPLY _np_raw
        PROJECT_PATH="$(validate_host_dir_arg "$PROJECT_PATH")" || exit 1

        # Show conversion for transparency (only if verbose)
        if [[ "$VERBOSE" == "true" && "$original_path" != "$PROJECT_PATH" ]]; then
            _iv_escape "$original_path"; _np_raw="$REPLY"; _iv_escape "$PROJECT_PATH"
            echo "🔧 Normalized path: $_np_raw → $REPLY" >&2
        fi

        # Export the normalized path
        export PROJECT_PATH
    fi


    # Info-only flags bypass build validation (they exit before any build runs)
    if [[ "$LIST_FLAVORS" == "true" || "$SHOW_STATUS" == "true" || "$LIST_IMAGES" == "true" || "$SHOW_HELP" == "true" || "$LIST_AGENTS" == "true" || "$LIST_SKILLS" == "true" ]]; then
        return 0
    fi

    # Validate build + no-cache combination
    if [[ "$NO_CACHE" == "true" ]]; then
        local has_build_flag=false
        [[ "$BUILD_CUSTOM_IMAGE" == "true" ]] && has_build_flag=true
        if [[ "$has_build_flag" == "false" ]]; then
            local build_options="--build-custom-image"
            echo "Error: --no-cache requires $build_options" >&2
            exit 1
        fi
    fi
    
    # Plan 459: --web is a plain interactive launch with another front end. Nothing that replaces the
    # session (a prompt, a shell, a login, a build, a reviewer peer) can share it.
    if [[ "${WEB_MODE:-false}" == "true" ]]; then
        local _web_conflict=""
        [[ "$SHELL_MODE" == "true" ]] && _web_conflict="--shell"
        [[ -n "$USER_PROMPT" ]] && _web_conflict="--prompt"
        [[ "$LOGIN_ONLY" == "true" ]] && _web_conflict="--login"
        [[ "${BUILD_IMAGE:-false}" == "true" ]] && _web_conflict="--build"
        [[ "${BUILD_CUSTOM_IMAGE:-false}" == "true" ]] && _web_conflict="--build-custom-image"
        [[ "$MESH_WORKER" == "true" ]] && _web_conflict="--mesh-worker"
        [[ -n "$MESH_REVIEWERS" ]] && _web_conflict="--reviewer"
        [[ "${MCP_AUTH_MODE:-false}" == "true" ]] && _web_conflict="--mcp-auth"
        [[ "$SET_API_KEY" == "true" ]] && _web_conflict="--set-api-key"
        [[ "$SETUP_MODE" == "true" ]] && _web_conflict="--setup"
        [[ "${NYIA_OPENCODEV2_DEFAULT_MODELS_CLI:-}" == 1 ]] && _web_conflict="--default-models"
        # Flags that shape the claude TERMINAL session only: T3 starts its own claude from the policy, which
        # carries neither the persona nor the RAG server, so the UI would silently lack them. Refused, never
        # ignored. (--base-branch without --work-branch ran in the container's start-up, which --web now runs
        # like a plain launch: it is no longer refused.)
        [[ -n "${NYIA_AGENT:-}" ]] && _web_conflict="--agent"
        [[ "${ENABLE_RAG:-false}" == "true" ]] && _web_conflict="--rag"
        if [[ -n "$_web_conflict" ]]; then
            echo "Error: --web cannot be combined with $_web_conflict" >&2
            exit 1
        fi
    fi

    # Validate dev mode (only with build)
    if [[ "$DEV_MODE" == "true" && "$BUILD_IMAGE" != "true" ]]; then
        echo "Error: --dev can only be used with --build" >&2
        exit 1
    fi
    
    # Validate image parameter
    if [[ -n "$DOCKER_IMAGE" && "$BUILD_IMAGE" == "true" ]]; then
        echo "Error: --image cannot be used with --build (build creates specific images)" >&2
        exit 1
    fi

    # Validate --create requires --work-branch
    if [[ "$CREATE_BRANCH" == "true" && -z "$WORK_BRANCH" ]]; then
        echo "Error: --create requires --work-branch" >&2
        echo "" >&2
        echo "The --create flag explicitly creates a branch if it doesn't exist." >&2
        echo "Usage: nyia-assistant --work-branch feature/my-branch --create" >&2
        echo "" >&2
        echo "Without --create, --work-branch only switches to existing branches" >&2
        echo "(this prevents accidental branch creation from typos)." >&2
        exit 1
    fi

    # New validation: For assistant mode, require explicit -p flag for prompts
    # No validation needed for dispatcher mode (it handles subcommands)
    if [[ "$SCRIPT_TYPE" == "assistant" && ${#REMAINING_ARGS[@]} -gt 0 && -z "$USER_PROMPT" ]]; then
        # Check if there are any remaining args that look like prompts
        local has_non_option_args=false
        for arg in "${REMAINING_ARGS[@]}"; do
            if [[ "$arg" != --* ]]; then
                has_non_option_args=true
                break
            fi
        done
        
        if [[ "$has_non_option_args" == "true" ]]; then
            echo "Error: Direct text prompts not supported" >&2
            echo "" >&2
            echo "Bad:  nyia-claude 'help me'" >&2
            echo "Good: nyia-claude              # Interactive mode" >&2
            echo "" >&2
            exit 1
        fi
    fi
    
    # Validate flavor parameter
    if [[ -n "$FLAVOR" ]]; then
        # Source the validation function if not already available
        local script_dir; script_dir="$(dirname "$(realpath "${BASH_SOURCE[0]}")")"
        if [[ -f "$script_dir/../bin/common/shared.sh" ]] && ! declare -f validate_flavor_name >/dev/null; then
            source "$script_dir/../bin/common/shared.sh"
        fi
        
        # Validate flavor name format
        if declare -f validate_flavor_name >/dev/null && ! validate_flavor_name "$FLAVOR"; then
            echo "Error: Invalid flavor name '$FLAVOR'" >&2
            echo "" >&2
            echo "Flavor names must:" >&2
            echo "  - Start and end with alphanumeric characters" >&2
            echo "  - Contain only lowercase letters, numbers, and hyphens" >&2
            echo "  - Not have consecutive hyphens" >&2
            echo "" >&2
            echo "Valid examples: node, python, node18, php81, nextjs" >&2
            echo "Invalid examples: Node, python_3, -node, php-, node--js" >&2
            exit 1
        fi
    fi
    
    # Validate conflicting image selection flags
    if [[ -n "$FLAVOR" && -n "$DOCKER_IMAGE" ]]; then
        echo "Error: Cannot use both --flavor and --image flags together" >&2
        echo "" >&2
        echo "Choose one approach:" >&2
        echo "  --flavor node           # Use flavor system" >&2
        echo "  --image custom:tag      # Use specific image" >&2
        exit 1
    fi

    # --egress only affects a BUILD; alone it does nothing and (security-framed flag) a
    # silent no-op is the wrong failure mode. Warn, naming the run-time enforcement path.
    # (Plan 283 S1 — outside @DEV_BUILD so runtime users see it too.)
    if [[ "${BUILD_EGRESS:-}" == "true" && "${BUILD_IMAGE:-false}" != "true" && "${BUILD_CUSTOM_IMAGE:-false}" != "true" ]]; then
        echo "Warning: --egress has no effect without --build-custom-image." >&2
        echo "  To enforce egress at run time: nyia config project network_egress_policy=restrict-local" >&2
    fi

    # Reject building a custom image whose base is itself a custom pseudo-flavor (Plan 266).
    # Build-time --flavor must name a REAL base flavor (e.g. php), not custom/<base>-custom.
    if [[ "$BUILD_CUSTOM_IMAGE" == "true" && -n "$FLAVOR" ]] \
        && declare -f is_custom_pseudo_flavor >/dev/null \
        && is_custom_pseudo_flavor "$FLAVOR" >/dev/null 2>&1; then
        echo "Error: --build-custom-image --flavor '$FLAVOR' is not allowed" >&2
        # Plan 437: the selector may come from nyia.conf, not from the command line; say so, with the way out.
        if [[ -n "${NYIA_FLAVOR_DEFAULT_SOURCE:-}" ]]; then
            if [[ "$FLAVOR" == custom ]]; then
                echo "  (flavor 'custom' was not typed: it comes from the $NYIA_FLAVOR_DEFAULT_SOURCE, see nyia config view; remove it there for the build, then set it back)" >&2
            else
                echo "  (flavor '$FLAVOR' was not typed: it comes from the $NYIA_FLAVOR_DEFAULT_SOURCE, see nyia config view; type --flavor ${FLAVOR%-custom} to build)" >&2
            fi
        fi
        echo "" >&2
        echo "Custom pseudo-flavors (custom, <base>-custom) are run-time selectors, not build bases." >&2
        if [[ "$FLAVOR" == custom ]]; then
            # bare `custom` has no base flavor: its image is built with no --flavor at all
            echo "Build with no flavor, then select the result:" >&2
            echo "  nyia --build-custom-image   # build" >&2
        else
            echo "Use a real base flavor to build, then select the result:" >&2
            echo "  nyia --build-custom-image --flavor ${FLAVOR%-custom}   # build" >&2
        fi
        echo "  nyia --flavor $FLAVOR   # run the built custom image" >&2
        exit 1
    fi

}

# === UTILITY FUNCTIONS ===
show_help() {
    local script_name="$1"
    local assistant_name="$2"
    local thematic_alias="$3"
    
    case "$SCRIPT_TYPE" in
        "dispatcher")
            show_dispatcher_help "$script_name"
            ;;
        "assistant")
            show_assistant_help "$assistant_name" "$thematic_alias"
            ;;
        *)
            echo "Error: Cannot show help for unknown script type: $SCRIPT_TYPE" >&2
            exit 1
            ;;
    esac
}

print_verbose() {
    nyia_log_debug "🔧 $*"
}

# === DEBUGGING ===
debug_args() {
    # Print-only gate: below debug nothing is built, so an unset variable below cannot matter (set -u safe).
    [[ "$(_nyia_log_rank)" -ge 2 ]] || return 0
    nyia_log_debug "=== CLI Parser Debug ==="
    nyia_log_debug "SCRIPT_TYPE: $SCRIPT_TYPE"
    nyia_log_debug "SHOW_HELP: $SHOW_HELP"
    nyia_log_debug "SHOW_STATUS: $SHOW_STATUS"
    nyia_log_debug "BUILD_IMAGE: $BUILD_IMAGE"
    nyia_log_debug "DEV_MODE: $DEV_MODE"
    nyia_log_debug "NO_CACHE: $NO_CACHE"
    nyia_log_debug "LOGIN_ONLY: $LOGIN_ONLY"
    nyia_log_debug "DOCKER_IMAGE: $DOCKER_IMAGE"
    nyia_log_debug "LIST_IMAGES: $LIST_IMAGES"
    nyia_log_debug "PROJECT_PATH: $PROJECT_PATH"
    nyia_log_debug "COMMAND: $COMMAND"
    nyia_log_debug "ASSISTANT_NAME: $ASSISTANT_NAME"
    # Plan 455: the prompt and the raw arguments can hold a secret: print their size only.
    if [[ -n "${USER_PROMPT-}" ]]; then
        nyia_log_debug "USER_PROMPT: set (${#USER_PROMPT} chars)"
    else
        nyia_log_debug "USER_PROMPT: unset"
    fi
    nyia_log_debug "NYIA_AGENT: $NYIA_AGENT"
    nyia_log_debug "LIST_AGENTS: $LIST_AGENTS"
    nyia_log_debug "LIST_SKILLS: $LIST_SKILLS"
    nyia_log_debug "NYIA_COMMAND_MODE_CLI: $NYIA_COMMAND_MODE_CLI"
    nyia_log_debug "NYIA_CODEX_SANDBOX_CLI: $NYIA_CODEX_SANDBOX_CLI"
    nyia_log_debug "NYIA_OPENCODEV2_DEFAULT_MODELS_CLI: $NYIA_OPENCODEV2_DEFAULT_MODELS_CLI"
    nyia_log_debug "ENABLE_RAG: $ENABLE_RAG"
    nyia_log_debug "NYIA_RAG_MODEL: ${NYIA_RAG_MODEL:-<from config>}"
    nyia_log_debug "REMAINING_ARGS: ${#REMAINING_ARGS[@]} args"
    nyia_log_debug "======================"
}

# === MAIN ENTRY POINT ===
# Usage: source lib/cli-parser.sh && parse_args "dispatcher|assistant" "$@"
# This file is meant to be sourced, not executed directly
if [[ "${BASH_SOURCE[0]}" == "${0}" ]]; then
    echo "Error: cli-parser.sh should be sourced, not executed directly" >&2
    echo "Usage: source lib/cli-parser.sh && parse_args 'dispatcher' \"\$@\"" >&2
    exit 1
fi
