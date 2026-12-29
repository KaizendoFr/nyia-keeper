#!/usr/bin/env bash
# SPDX-License-Identifier: AGPL-3.0-or-later OR Proprietary
# Copyright (c) 2024 Nyia Keeper Contributors

# Nyia Keeper Assistant Template
# Generic wrapper for all AI assistants - source this with ASSISTANT_CONFIG set

set -e

# Plan 453 R19: an inherited level never counts (the effective level is launcher-local, never exported).
unset NYIA_LOG_LEVEL_EFFECTIVE

# Source centralized CLI parser and common functions
script_dir="$(dirname "$(realpath "$0")")"
source "$script_dir/../lib/cli-parser.sh"
source "$script_dir/common-functions.sh"

# Ensure NYIAKEEPER_HOME is set (wrappers export it, but guard for direct invocation)
if [[ -z "${NYIAKEEPER_HOME:-}" ]]; then
    NYIAKEEPER_HOME="$(get_nyiakeeper_home)" || true; export NYIAKEEPER_HOME
fi

# Load assistant configuration
if [[ -z "$ASSISTANT_CONFIG" ]]; then
    print_error "ASSISTANT_CONFIG not set"
    exit 1
fi

# Resolve relative paths
if [[ "$ASSISTANT_CONFIG" != /* ]]; then
    ASSISTANT_CONFIG="$script_dir/$ASSISTANT_CONFIG"
fi

if [[ ! -f "$ASSISTANT_CONFIG" ]]; then
    # Docker-style fallback: check default location if user-specified path fails
    assistant_name=$(basename "$ASSISTANT_CONFIG" .conf)
    nyia_home=$(get_nyiakeeper_home 2>/dev/null)
    default_config="$nyia_home/config/${assistant_name}.conf"
    
    # Plan 419: codex.conf is not generated while a legacy openai-codex.conf could not be migrated;
    # read the legacy file as before (the launch prints the one "could not migrate" warning).
    legacy_codex_config="$(dirname "$ASSISTANT_CONFIG")/openai-codex.conf"
    if [[ "$assistant_name" == codex && -f "$legacy_codex_config" ]]; then
        ASSISTANT_CONFIG="$legacy_codex_config"
    elif [[ -f "$default_config" ]]; then
        print_info "Configuration not found at: $ASSISTANT_CONFIG"
        print_info "Using default configuration: $default_config"
        ASSISTANT_CONFIG="$default_config"
    else
        print_error "Assistant configuration file not found: $ASSISTANT_CONFIG"
        if [[ -n "$nyia_home" && -d "$nyia_home/config" ]]; then
            print_info "Default configuration directory: $nyia_home/config"
            print_info "Available configurations:"
            if ls "$nyia_home/config"/*.conf 2>/dev/null; then
                ls "$nyia_home/config"/*.conf | sed 's/^/  /'
            else
                print_info "  No configuration files found in default location"
                
                # Check for example files that can be used
                if ls "$nyia_home/config"/*.conf.example 2>/dev/null; then
                    print_info ""
                    print_info "  Example configuration files found:"
                    ls "$nyia_home/config"/*.conf.example | sed 's/^/    /'
                    print_info ""
                    print_info "  To fix, copy the example to create your config:"
                    print_info "    cp $nyia_home/config/${assistant_name}.conf.example $nyia_home/config/${assistant_name}.conf"
                    print_info "    Then edit the file to add your settings"
                else
                    print_info "  Configuration templates may not have been installed properly"
                    print_info "  Please reinstall or contact support"
                fi
            fi
        fi
        exit 1
    fi
fi

source "$ASSISTANT_CONFIG"

# Validate required configuration variables
for var in ASSISTANT_NAME ASSISTANT_CLI BASE_IMAGE_NAME DOCKERFILE_PATH CONTEXT_DIR_NAME; do
    if [[ -z "${!var}" ]]; then
        print_error "Required configuration variable not set: $var"
        exit 1
    fi
done

# Assistant-specific directories are created by get_nyiakeeper_home() -> generate_default_assistant_configs()

# === MAIN EXECUTION ===
main() {
    # Store assistant name from config BEFORE parsing (CLI parser resets variables)
    config_assistant_name="$ASSISTANT_NAME"
    
    # Parse arguments using centralized parser
    parse_args "assistant" "$@"
    # Plan 437: the `flavor` of nyia.conf fills FLAVOR when the command line left it empty. Before
    # validate_args, so a configured selector meets the same checks as a typed --flavor.
    nyia_apply_flavor_default "${PROJECT_PATH:-$(pwd)}"
    validate_args
    debug_args

    # Startup update check (runtime only — never blocks assistant launch)
    # Plan 320: one-time alpha EOL notice (interactive only — the durable marker means once ever).
    # Gate on stderr (fd 2), where the notice is written, so a stderr redirect suppresses+preserves it.
    if [[ -t 2 ]]; then
        type _maybe_show_alpha_eol_notice &>/dev/null && _maybe_show_alpha_eol_notice || true
    fi
    # Plan 386: never in an unattended run (the update offer reads /dev/tty).
    if [[ -z "${NYIA_RUN_SKILL_CLI:-}" ]]; then
        type check_for_updates_if_due &>/dev/null && check_for_updates_if_due || true
    fi

    # Set project path if not provided
    if [[ -z "$PROJECT_PATH" ]]; then
        PROJECT_PATH=$(pwd)
        # The mount checks refuse a project folder that is itself a link: use the real one (Plan 509 R8). Only then: a
        # link higher up always worked, and the project's data folder is named after this path (get_project_hash).
        if [[ -L "$PROJECT_PATH" ]]; then PROJECT_PATH=$(pwd -P) || PROJECT_PATH=$(pwd); fi
    fi

    # === INFO-ONLY EXITS (Plan 187: no project-level side effects) ===
    # These must exit before auto-init to avoid creating .nyiakeeper/ in CWD

    # Handle help
    if [[ "$SHOW_HELP" == "true" ]]; then
        show_help "$(basename "$0")" "$config_assistant_name" ""
        exit 0
    fi

    # Handle version
    if [[ "$SHOW_VERSION" == "true" ]]; then
        local version; version="$(get_installed_version)" || true
        echo "Nyia Keeper version: $version"
        exit 0
    fi

    # Handle requirements check
    if [[ "$CHECK_REQUIREMENTS" == "true" ]]; then
        # Detect workspace mode early for requirements check
        local _ws_mode=false
        if declare -f nyia_workspace_trusted >/dev/null 2>&1 && nyia_workspace_trusted "$PROJECT_PATH"; then
            _ws_mode=true
        fi
        show_requirements_check "$PROJECT_PATH" "$_ws_mode"
        exit $?
    fi

    # Handle status mode (info-only, takes priority over build)
    if [[ "$SHOW_STATUS" == "true" ]]; then
        show_assistant_status
        exit 0
    fi

    # Handle list images mode (info-only, takes priority over build)
    if [[ "$LIST_IMAGES" == "true" ]]; then
        list_assistant_images "$BASE_IMAGE_NAME"
        exit 0
    fi

    # Handle list flavors mode (info-only, takes priority over build)
    if [[ "$LIST_FLAVORS" == "true" ]]; then
        list_assistant_flavors "$config_assistant_name"
        exit 0
    fi

    # Handle list agents mode (info-only, host-side resolution) - Plan 149, updated Plan 201
    if [[ "$LIST_AGENTS" == "true" ]]; then
        local agent_lib="$script_dir/../lib/agent-resolution.sh"
        if [[ ! -f "$agent_lib" ]]; then
            agent_lib="$script_dir/../lib/nyiakeeper/agent-resolution.sh"
        fi
        if [[ -f "$agent_lib" ]]; then
            source "$agent_lib"
            local nyiakeeper_home
            nyiakeeper_home=$(get_nyiakeeper_home)
            local team_dir=""
            if declare -f resolve_team_dir >/dev/null 2>&1; then
                team_dir=$(resolve_team_dir 2>/dev/null) || true
            fi
            list_agents "$ASSISTANT_CLI" "$PROJECT_PATH" "$nyiakeeper_home" "$team_dir"
        else
            echo "Agent resolution library not found" >&2
        fi
        exit 0
    fi

    # Handle list skills mode (info-only, host-side resolution) - Plan 177
    if [[ "$LIST_SKILLS" == "true" ]]; then
        local skill_lib="$script_dir/../lib/skill-resolution.sh"
        if [[ ! -f "$skill_lib" ]]; then
            skill_lib="$script_dir/../lib/nyiakeeper/skill-resolution.sh"
        fi
        if [[ -f "$skill_lib" ]]; then
            source "$skill_lib"
            local nyiakeeper_home
            nyiakeeper_home=$(get_nyiakeeper_home)
            local team_dir=""
            if declare -f resolve_team_dir >/dev/null 2>&1; then
                team_dir=$(resolve_team_dir 2>/dev/null) || true
            fi
            list_skills "$ASSISTANT_CLI" "$PROJECT_PATH" "$nyiakeeper_home" "$team_dir"
        else
            echo "Skill resolution library not found" >&2
        fi
        exit 0
    fi

    # A global config file that cannot be read as a whole stops here, before any of its settings is used
    # (73 = refused, for an unattended run).
    if ! _nyia_load_project_trust || ! nyia_check_global_config "$config_assistant_name"; then
        [[ -n "${NYIA_RUN_SKILL_CLI:-}" ]] && exit 73
        exit 1
    fi

    # Plan 386: the unattended run. The host checks come first (74 not claude or codex, 73 refused), before anything is
    # reserved or started, so a refusal leaves no status file. From here on no gate may prompt: the launcher's
    # own stdin is /dev/null and every gate's terminal test (nyia_terminal_can_ask) says no. The deadline of the
    # whole launch starts in nyia_run_begin.
    if [[ -n "${NYIA_RUN_SKILL_CLI:-}" ]]; then
        exec </dev/null
        nyia_run_host_checks "$ASSISTANT_CLI" "$PROJECT_PATH" || exit $?
        nyia_run_begin "$PROJECT_PATH" || exit 73
    fi

    # Plan 369a R9: never as a project the home directory, or a directory containing the Nyia home.
    # Placed before the first step that writes into the project (auto-init).
    refuse_project_containing_nyia_home "$PROJECT_PATH" "project" || exit 1

    # Plan 391 R6: a consolidated member is not a project. Before anything can write into it.
    if declare -f nyia_member_refuse_direct >/dev/null 2>&1; then
        nyia_member_refuse_direct "$PROJECT_PATH" || exit 1
    fi
    # Plan 452 R6: an rw+local member whose last workspace session did not finish its end check.
    if declare -f nyia_ws_rwl_pending_check >/dev/null 2>&1; then
        nyia_ws_rwl_pending_check "$PROJECT_PATH" || exit 1
    fi

    # Workspace init and edit moved to `nyia workspace` (Plan 407); the parser refuses the old flags.

    # === END INFO-ONLY EXITS ===

    # Plan 459/463: --web (T3 Code) is for the claude and opencodev2 launches only in this version; refused
    # before any side effect (the table is lib/web-launch.sh nyia_web_cli_ok).
    if [[ "${WEB_MODE:-false}" == "true" ]] && ! nyia_web_cli_ok "$ASSISTANT_CLI"; then
        print_error "--web is available for nyia-claude and nyia-opencodev2 only in this version"
        exit 1
    fi

    # Plan 488: --default-models is for nyia-opencodev2 only; a silent ignore would let a user think the
    # hosted models were switched on.
    if [[ "${NYIA_OPENCODEV2_DEFAULT_MODELS_CLI:-}" == 1 && "$ASSISTANT_CLI" != opencodev2 ]]; then
        print_error "--default-models is for nyia-opencodev2 only"
        exit 1
    fi

    # Workspace mode detection (multi-repository support)
    WORKSPACE_MODE=false
    WORKSPACE_REPOS=()
    WORKSPACE_REPO_MODES=()
    # Plan 376: read once, parse, confine and approve; refuses the launch rather than dropping repos.
    # WHY a hard stop on a missing lib: a launch that cannot read the conf would mount the plain project.
    if ! declare -f nyia_workspace_gate >/dev/null 2>&1; then
        print_error "The workspace library is not loaded (lib/workspace.sh)"
        exit 1
    fi
    nyia_workspace_gate "$PROJECT_PATH" || exit $?   # 77: an approval is missing and nobody can be asked
    if [[ "$WORKSPACE_MODE" == "true" ]]; then
        # Plan 369a R9: every repository is mounted too (read-only ones included), so same refusal.
        local _ws_repo
        for _ws_repo in "${WORKSPACE_REPOS[@]}"; do
            refuse_project_containing_nyia_home "$_ws_repo" "workspace repository" || exit 1
        done

        # Count RO/RW for status display
        # Note: use $((var + 1)) not ((var++)) — the latter returns exit 1
        # when var=0 (bash arithmetic: 0 is falsy), which kills set -e scripts
        local rw_count=0 ro_count=0
        for m in "${WORKSPACE_REPO_MODES[@]}"; do
            if [[ "$m" == "rw" ]]; then
                rw_count=$((rw_count + 1))
            else
                ro_count=$((ro_count + 1))
            fi
        done
        print_status "Workspace mode: ${#WORKSPACE_REPOS[@]} repositories ($rw_count rw, $ro_count ro)"
        local _ws_i
        for ((_ws_i=0; _ws_i<${#WORKSPACE_REPOS[@]}; _ws_i++)); do
            echo "  $(basename "${WORKSPACE_REPOS[_ws_i]}") (${WORKSPACE_REPOS[_ws_i]}) [${WORKSPACE_REPO_MODES[_ws_i]:-rw}]" >&2
        done
    fi

    # Detect if workspace root is itself a git repository
    WORKSPACE_ROOT_IS_GIT=false
    if [[ "$WORKSPACE_MODE" == "true" ]] && nyia_host_git "$PROJECT_PATH" rev-parse --git-dir >/dev/null 2>&1; then
        WORKSPACE_ROOT_IS_GIT=true
        print_verbose "Workspace root is a git repository — branch safety enabled for root"
    fi
    export WORKSPACE_MODE WORKSPACE_REPOS WORKSPACE_REPO_MODES WORKSPACE_ROOT_IS_GIT

    # Plan 375 R3: before anything else runs git here. Not behind --skip-checks: this is about what
    # host git would execute, not about the user's preferences. RO repos: the box cannot write them.
    nyia_git_launch_gate "$PROJECT_PATH" || exit $?
    for _ws_i in "${!WORKSPACE_REPOS[@]}"; do
        [[ "${WORKSPACE_REPO_MODES[_ws_i]:-rw}" == "ro" ]] && continue
        nyia_git_launch_gate "${WORKSPACE_REPOS[_ws_i]}" || exit $?
    done

    # Auto-initialize project prompts directory (Git-style behavior)
    ensure_project_prompts_directory "$PROJECT_PATH"

    # Auto-initialize exclusions system on first run (Git-style behavior)
    # Only if exclusions are enabled and config doesn't exist
    if [[ "$ENABLE_MOUNT_EXCLUSIONS" == "true" ]] || [[ -z "$ENABLE_MOUNT_EXCLUSIONS" ]]; then
        if [[ ! -f "$PROJECT_PATH/.nyiakeeper/exclusions.conf" ]]; then
            # Load exclusions library to get init function
            local exclusions_lib="$script_dir/../lib/exclusions-commands.sh"
            if [[ -f "$exclusions_lib" ]]; then
                source "$exclusions_lib"

                # Call full exclusions initialization (silent mode)
                local old_verbose="$VERBOSE"
                export VERBOSE="false"
                exclusions_init "$PROJECT_PATH" >/dev/null 2>&1
                export VERBOSE="$old_verbose"
                # Plan 409: the silenced scan may have moved a planted creds/env entry aside; say so once.
                declare -F nyia_stub_flush_notices >/dev/null 2>&1 && nyia_stub_flush_notices

                nyia_log_debug "$(_nyia_fmt_info "Auto-initialized exclusions system: .nyiakeeper/exclusions.conf")"
            else
                print_error "Failed to load exclusions library: $exclusions_lib"
                exit 1
            fi
        fi
    fi

    # SECURITY CHECKPOINT: Verify exclusions system is loaded when enabled
    if [[ "$ENABLE_MOUNT_EXCLUSIONS" == "true" ]] || [[ -z "$ENABLE_MOUNT_EXCLUSIONS" ]]; then
        # Load mount exclusions library if not already loaded
        local mount_exclusions_lib="$script_dir/../lib/mount-exclusions.sh"
        if ! declare -f create_volume_args >/dev/null 2>&1; then
            if [[ -f "$mount_exclusions_lib" ]]; then
                source "$mount_exclusions_lib"
            fi
        fi

        # Final verification - exclusions must work when enabled
        if ! declare -f create_volume_args >/dev/null 2>&1; then
            print_error "SECURITY ERROR: Mount exclusions enabled but system failed to load"
            print_error "This would expose sensitive files (.env, credentials) to AI assistants"
            print_error ""
            print_error "To fix:"
            print_error "  1. Restart and try again"
            print_error "  2. Use --disable-exclusions flag (NOT RECOMMENDED for security)"
            exit 1
        fi
        print_verbose "✅ Mount exclusions verified and active"
    fi

    # Show warning when exclusions explicitly disabled
    if [[ "$DISABLE_EXCLUSIONS" == "true" ]]; then
        print_warning() { printf '\033[33m⚠️  %s\033[0m\n' "$1" >&2; }
        print_warning "SECURITY RISK: Mount exclusions disabled"
        print_warning "Sensitive files (.env, credentials, keys) are exposed to AI"
        print_warning "Only use this in trusted environments"
        echo ""
    fi

    # Use explicit prompt from -p/--prompt flag or interactive mode
    local prompt="$USER_PROMPT"

    
    # Handle custom image build (end-user power feature)
    if [[ "$BUILD_CUSTOM_IMAGE" == "true" ]]; then
        build_custom_image "$config_assistant_name"
        exit $?
    fi

    # Handle API key setup mode
    # NB: this runs (and exits) BEFORE read_project_creds_env below, so the helper's nyia_cred_value
    # sees the host shell only, never creds/env (same as before Plan 342).
    if [[ "$SET_API_KEY" == "true" ]]; then
        set_api_key_helper "$config_assistant_name" "$ASSISTANT_CLI"
        exit $?
    fi

    # Handle interactive setup mode (OpenCode model selection)
    # Plan 358: gate --mcp-auth before any container work, so an unsupported platform fails fast with
    # an explanation rather than part-way through a launch.
    if [[ "${MCP_AUTH_MODE:-false}" == "true" ]]; then
        if ! nyia_mcp_auth_preflight "$ASSISTANT_CLI" "$PROJECT_PATH"; then
            exit 1
        fi
    fi

    if [[ "$SETUP_MODE" == "true" ]]; then
        if [[ "$ASSISTANT_CLI" == "opencode" ]]; then
            "$NYIAKEEPER_HOME/bin/opencode-setup.sh"
            exit $?
        elif [[ "$ASSISTANT_CLI" == "opencodev2" ]]; then
            print_error "--setup is not available for opencodev2."
            exit 1
        else
            print_error "Interactive setup is only available for OpenCode assistant"
            exit 1
        fi
    fi


    # Load credentials if available (private path first, legacy fallback).
    # SECURITY (Plan 310): NEVER `source` this file — it lives in the (untrusted) project and a
    # `source` would execute arbitrary shell ON THE HOST. Instead parse `export NAME=value` lines
    # literally and export only credential-allowlisted names (is_allowed_creds_var). No eval, no
    # value expansion, so `$(cmd)` / backticks / `;cmd` in the file never run.
    # Plan 342: read no-follow by the one shared reader (a planted link is refused and treated as absent).
    # The values stay in the launcher-private NYIA_CREDS map, NOT exported: check_credentials reads
    # them through nyia_cred_value, and the env-file reads the file itself, so no host process the
    # launcher starts (git, docker, hooks) inherits a project-chosen secret.
    read_project_creds_env "$PROJECT_PATH"
    
    # Handle login mode
    if [[ "$LOGIN_ONLY" == "true" ]]; then
        # Note: DEV_MODE removed as dead code (--dev requires --build, never reaches login)
        login_assistant "$ASSISTANT_CLI" "$BASE_IMAGE_NAME" "$DOCKERFILE_PATH" "$CONFIG_DIR_NAME" "$AUTH_METHOD" "$SHELL_MODE" "$DOCKER_IMAGE"
        exit $?
    fi
    
    # Plan 438 R15: jq and flock, once at start, before any code that can write a log line, and NOT behind
    # --skip-checks (the logs would skip themselves). Nothing has touched docker yet.
    check_machine_log_prerequisites || exit 1

    # Plan 436: the role of this session, resolved once and before anything touches Docker. A bad --role
    # stops here (exit 1, with the role names this project can use); an unapproved project role file is
    # asked about now. The verified copy is kept until the prompt is composed (run_assistant).
    nyia_role_launch_prepare "$PROJECT_PATH" || exit 1
    nyia_flavor_default_note

    # Run requirements check before execution (unless skipped)
    if [[ "$SKIP_CHECKS" != "true" ]]; then
        if ! check_requirements_fast "$PROJECT_PATH" "$WORKSPACE_MODE"; then
            print_error "Requirements check failed. Fix issues above or use --skip-checks to bypass"
            print_info "Run '$config_assistant_name --check-requirements' for detailed diagnostics"
            exit 1
        fi
    fi
    
    
    # Plan 331b: migration GATE for a legacy plan store, right before launching. Interactive only. It PROMPTS
    # while the store is legacy and STOPS the launch unless the store is migrated or the user explicitly insists
    # on the old layout — running the new skills against an un-migrated store is broken. The helper prints its
    # own messages; a RELAUNCH return means "stop cleanly here" (never crashes the launch).
    local _plans_lib="$script_dir/../lib/plan-commands.sh"
    [[ -f "$_plans_lib" ]] || _plans_lib="$script_dir/../lib/nyiakeeper/plan-commands.sh"
    [[ -f "$_plans_lib" ]] && { source "$_plans_lib" 2>/dev/null || true; }
    if [[ -t 0 && -z "${NYIA_RUN_SKILL_CLI:-}" ]]; then
        # Plan 331f: a once-ever heads-up that the plan layout changed — the preamble to the first migration
        # prompt. Durable marker in the config home; best-effort (never fails the launch). Lives in auto-update.sh.
        type _maybe_show_layout_change_notice &>/dev/null && _maybe_show_layout_change_notice || true
        if type maybe_offer_plan_migration &>/dev/null; then
            local _mrc=0
            maybe_offer_plan_migration "$PROJECT_PATH" "" "${config_assistant_name:+nyia-$config_assistant_name}" || _mrc=$?
            [[ "$_mrc" -eq "${NYIA_MIGRATION_RELAUNCH:-20}" ]] && exit 0
        fi
    fi
    # Plan 337: the HOST regenerates the plan inventory (todo.md) before the session — `nyia` never runs inside
    # the container, so skills only read it. Best-effort, one hint line at most, never blocks the launch.
    type refresh_todo_inventory_quiet &>/dev/null && { refresh_todo_inventory_quiet "$PROJECT_PATH" --hint || true; }

    # Plan 383 R10: reserve this launch's audit file (session-end/<id>.status) just before the container,
    # after every pre-launch exit, so a build or a refused launch leaves no state=running file. A taken or
    # unwritable caller-given --launch-id refuses the launch. A reviewer peer is part of its principal's launch.
    if [[ "${MESH_WORKER:-false}" != "true" ]]; then
        # Plan 461: the audit log. Ready, or one warning and the launch goes on; --require-audit refuses (76;
        # an unattended run keeps its own refusal code 73). Before the reservation: a refusal leaves no state file.
        _nyia_au_rc=0; nyia_audit_begin || _nyia_au_rc=$?
        if (( _nyia_au_rc != 0 )); then [[ -n "${NYIA_RUN_SKILL_CLI:-}" ]] && exit 73; exit "$_nyia_au_rc"; fi
        [[ "${NYIA_AUDIT_STATE:-}" != ready ]] || nyia_audit_exit_trap_install   # am461: the catch-all refusal, chained before the role cleanup; the reviewer launcher and nyia_env_traps_install chain it too
        nyia_launch_reserve "$PROJECT_PATH" ${WORKSPACE_REPOS[@]+"${WORKSPACE_REPOS[@]}"} || exit 1
        # Plan 386: tell the guard (nyia_run_guarded, below) which file this launch owns.
        [[ -z "${NYIA_RUN_SKILL_CLI:-}" ]] || nyia_run_handoff_write
    fi

    # Execute assistant using abstracted functions
    # Note: DEV_MODE removed as dead code (--dev requires --build, never reaches RUN)
    run_assistant "$config_assistant_name" "$ASSISTANT_CLI" "$BASE_IMAGE_NAME" "$DOCKERFILE_PATH" "$CONTEXT_DIR_NAME" "$PROJECT_PATH" "$prompt" "$BASE_BRANCH" "$SHELL_MODE" "$DOCKER_IMAGE" "$WORK_BRANCH"
}

# === STATUS DISPLAY ===
show_assistant_status() {
    local nyiakeeper_home; nyiakeeper_home="$(get_nyiakeeper_home)" || true
    
    echo "Nyia Keeper ${config_assistant_name} Status:"
    echo "  Project: $(basename "$PROJECT_PATH")"
    echo "  Path: $PROJECT_PATH"
    echo "  Branch: $(nyia_show_config_text "$(get_current_branch)")"
    
    if [[ "$DEV_MODE" == "true" ]]; then
        echo "  Mode: Development"
        local dev_image; dev_image="$(get_target_image "$BASE_IMAGE_NAME" "true" "true")" || true
        echo "  Target image: $dev_image"
        # Try to find what would actually be used
        local selected_image; selected_image="$(find_best_image "$BASE_IMAGE_NAME" "true" 2>/dev/null || echo "No suitable image found")"
    else
        echo "  Mode: Production (default)"
        local prod_image; prod_image="$(get_target_image "$BASE_IMAGE_NAME" "false" "true")" || true
        echo "  Target image: $prod_image"
        # Try to find what would actually be used
        local selected_image; selected_image="$(find_best_image "$BASE_IMAGE_NAME" "false" 2>/dev/null || echo "No suitable image found")"
    fi
    
    # Plan 437: a flavor (typed or from nyia.conf) names its own image; no `Flavor:` line here, only the image.
    if [[ -n "${FLAVOR:-}" && -z "${DOCKER_IMAGE:-}" ]]; then
        selected_image=$(resolve_flavor_image "$BASE_IMAGE_NAME" "$FLAVOR" "" 2>/dev/null || echo "No suitable image found")
    fi
    echo "  Selected image: $selected_image"
    echo "  Context dir: $PROJECT_PATH/$CONTEXT_DIR_NAME"
    
    # Show available images (convert dash-form config name to slash-form)
    local _clean="${BASE_IMAGE_NAME#nyiakeeper-}"
    local _search="nyiakeeper/${_clean}"
    local _registry_search="ghcr.io/*/nyiakeeper-${_clean}"   # Plan 344: runtime users run registry images
    echo "  Available images:"
    if command -v docker >/dev/null && docker images --filter "reference=${_search}*" --filter "reference=${_registry_search}*" --format "table {{.Repository}}:{{.Tag}}\t{{.Size}}\t{{.CreatedAt}}" 2>/dev/null | tail -n +2 | grep -q . 2>/dev/null; then
        docker images --filter "reference=${_search}*" --filter "reference=${_registry_search}*" --format "    {{.Repository}}:{{.Tag}} ({{.Size}}, {{.CreatedAt}})" 2>/dev/null
    else
        echo "    No images found - run nyia-${config_assistant_name} --build-custom-image to create custom overlay"
    fi
    
    # Show command approval mode (Plan 145)
    echo ""
    echo "=== Command Approval Mode ==="
    local _policy_lib=""
    _policy_lib="$HOME/.local/lib/nyiakeeper/command-policy.sh"
    if [[ -f "$_policy_lib" ]]; then
        source "$_policy_lib"
        local _mode_result
        _mode_result=$(resolve_command_mode "$config_assistant_name" "$PROJECT_PATH")
        local _eff_mode="${_mode_result%%	*}"
        local _eff_source="${_mode_result#*	}"
        echo "  Effective mode: $_eff_mode"
        echo "  Source: $_eff_source"
        echo "  Manage: nyia config view $config_assistant_name"
    else
        echo "  (command-policy module not found)"
    fi

    # Show Docker overlays
    echo ""
    echo "=== Docker Overlays ==="
    # Extract just assistant name (remove nyiakeeper- prefix if present) 
    local assistant_name; assistant_name="$(basename "$BASE_IMAGE_NAME" | cut -d: -f1 | sed 's/^nyiakeeper-//')" || true
    
    # Check user overlay
    local user_overlay="$HOME/.config/nyiakeeper/$assistant_name/overlay/Dockerfile"
    if [[ -f "$user_overlay" ]]; then
        echo "  User overlay: FOUND"
        echo "    Path: $user_overlay"
        declare -f nyia_pt_overlay_state >/dev/null 2>&1 && nyia_pt_overlay_state "$assistant_name" && echo "    Approval: $REPLY"
    else
        echo "  User overlay: Not configured"
        echo "    Create at: ~/.config/nyiakeeper/$assistant_name/overlay/Dockerfile"
    fi
    
    # Check project overlay
    local project_overlay="$PROJECT_PATH/.nyiakeeper/$assistant_name/overlay/Dockerfile"
    if [[ -f "$project_overlay" ]]; then
        echo "  Project overlay: FOUND"
        echo "    Path: $project_overlay"
        declare -f nyia_pt_overlay_state >/dev/null 2>&1 && nyia_pt_overlay_state "$assistant_name" "$PROJECT_PATH" && echo "    Approval: $REPLY"
    else
        echo "  Project overlay: Not configured"
        echo "    Create at: .nyiakeeper/$assistant_name/overlay/Dockerfile"
    fi
    
    # Plan 436 R16: the role a launch from here would use, and where its file comes from. Read-only:
    # nothing is asked, recorded or revoked.
    echo ""
    echo "=== Session Role ==="
    nyia_role_status_lines "$PROJECT_PATH"

    # Show prompt customization status
    echo ""
    echo "=== Prompt Customization ==="
    echo "  Directory: ~/.config/nyiakeeper/prompts/"

    # Check for active overrides
    local prompts_dir="$nyiakeeper_home/prompts"
    local active_count=0

    if [[ -f "$prompts_dir/base-overrides.md" ]]; then
        echo "  ✓ Global base overrides active"
        ((active_count++)) || true
    fi

    if [[ -f "$prompts_dir/${config_assistant_name}-overrides.md" ]]; then
        echo "  ✓ ${config_assistant_name}-specific overrides active"
        ((active_count++)) || true
    fi

    # Project prompt files: the same classification as the launch (Plan 469). A linked or oversized file is
    # skipped there, so it is not "active" here. The helper reads through the no-follow reader; the
    # content is never printed, and its own warning is replaced by the status line.
    local _pf _label _rc
    for _pf in "project-overrides.md|Project overrides" "${config_assistant_name}-project.md|Project ${config_assistant_name}-specific overrides"; do
        _label="${_pf#*|}"
        _rc=0
        _nyia_read_project_prompt "$PROJECT_PATH" ".nyiakeeper/shared/prompts/${_pf%%|*}" >/dev/null 2>&1 || _rc=$?
        if [[ "$_rc" -eq 2 ]]; then
            _rc=0
            _nyia_read_project_prompt "$PROJECT_PATH" ".nyiakeeper/prompts/${_pf%%|*}" >/dev/null 2>&1 || _rc=$?
            [[ "$_rc" -eq 2 ]] && continue
            [[ "$_rc" -ne 0 ]] || print_deprecation ".nyiakeeper/prompts/" ".nyiakeeper/shared/prompts/"
        fi
        if [[ "$_rc" -eq 0 ]]; then
            echo "  ✓ $_label active"
            ((active_count++)) || true
        else
            echo "  ✗ $_label skipped (not a regular file of at most 256 KiB, or a link)"
        fi
    done

    if [[ $active_count -eq 0 ]]; then
        echo "  No active customizations (using defaults)"
        echo "  See: nyia-${config_assistant_name} --help for activation instructions"
    fi

    echo ""
    echo "=== Overlay Documentation ==="
    echo "Create custom Dockerfile at overlay location:"
    local registry; registry="$(get_docker_registry)" || true
    echo "  FROM ${registry}/nyiakeeper-${assistant_name}:latest"
    echo "  RUN apt-get update && apt-get install -y your-tools"
    echo ""
    echo "Then build: nyia-$assistant_name --build-custom-image"
}

# Plan 386: a command line with --run-skill runs under the guard: every exit is 0 or 71 to 75, whatever refuses
# (the parser, a gate, a check), and a reserved status file is never left state=running. The scan is on the raw
# words, before the parser can refuse anything.
_nyia_run_cl=""
for _nyia_a in "$@"; do
    case "$_nyia_a" in --run-skill|--run-skill=*) _nyia_run_cl=1 ;; esac
done
if [[ -n "$_nyia_run_cl" ]]; then
    _nyia_run_rc=0
    nyia_run_guarded main "$@" || _nyia_run_rc=$?
    exit "$_nyia_run_rc"
fi
main "$@"
