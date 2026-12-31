#!/usr/bin/env zsh
# SPDX-License-Identifier: AGPL-3.0-or-later OR Proprietary
# Copyright (c) 2024 Nyia Keeper Contributors
#
# Zsh completion for nyia CLI and nyia-* assistant commands.
# Uses compdef + compadd style (works on zsh 5.0+).
#
# Usage:
#   eval "$(nyia completions zsh)"
#   # or: source /path/to/nyia.zsh
#
# When adding new commands/flags, update the lists below.
# Runtime flags only — dev-only flags (--build, --dry-run, --dev,
# --base-image, --test-registry) are excluded.

_nyia() {
    local -a commands global_flags
    # Every key of nyia config (the same 22 as the help and the code; a test keeps them equal)
    local config_keys="command_mode rag_model team_dir workspace_sync whatsup_enabled whatsup_auto_read auto_branch git_history_cutoff network_egress_policy auth_profile hide_footprint output_emoji addons_enabled opencode_default_models log_level language docs_language autoreview_max_rounds autoreview_second_opinion_after codex_sandbox role flavor screen_model audit_log"
    commands=(
        'config:Show and set settings (view, get, project|global key=value)'
        'exclusions:Manage mount exclusions for security'
        'workspace:Multi-repository workspace of this project (init, edit, status)'
        'addon:Host add-ons: list, show and run team and own scripts'
        'herdr:Add your assistants to the menu of the Herdr app (setup)'
        'audit:The audit log: show, verify, status, stop'
        'protected-config:Config files of an assistant that are read-only in sessions'
        'profile:Manage per-assistant auth profiles'
        'git-history:Manage the git-history cutoff'
        'plans:Plan tracking (migrate, status, decisions, backfill)'
        'todo:Show the generated plan inventory'
        'update:Update management (status, list, check, install)'
        'list:List all available assistants'
        'status:Show global Nyia Keeper status'
        'ps:List Nyia running containers'
        'web:List the running web UIs and their address'
        'restart:Restart a plan sentinel container'
        'clean:Clean up old development images'
        'completions:Generate shell auto-completion scripts (bash, zsh)'
        'rollback:Rollback to previous version'
        'logo:Display Nyia Keeper ASCII art'
        'help:Show help information'
    )
    global_flags=(
        '--help:Show help information'
        '--verbose:Enable verbose output'
        '--version:Show installed version'
        '-V:Show installed version'
        '--path:Work on different project directory'
    )

    # Determine position (word index minus 1 for the command itself)
    if (( CURRENT == 2 )); then
        _describe 'command' commands
        _describe 'option' global_flags
        return
    fi

    # Subcommand dispatch
    local subcmd="${words[2]}"
    case "$subcmd" in
        config)
            if (( CURRENT == 3 )); then
                local -a config_cmds=(
                    'view:Show effective configuration'
                    'list:List configuration values'
                    'dump:Show all configuration'
                    'get:Get specific config value'
                    'project:Set project-level configuration'
                    'global:Set global configuration'
                    'help:Show config help'
                )
                _describe 'config command' config_cmds
            elif (( CURRENT >= 4 )); then
                case "${words[3]}" in
                    list)
                        compadd -- --show-origin
                        ;;
                    get)
                        compadd -- ${=config_keys} --assistant --show-origin
                        ;;
                    project|global)
                        # Keys, and (after key=) the values of a key that has a fixed list.
                        local _cur="${words[CURRENT]}" _key _vals=""
                        if [[ "$_cur" == *=* ]]; then
                            _key="${_cur%%=*}"
                            case "$_key" in
                                command_mode) _vals="safe full" ;;
                                network_egress_policy) _vals="off restrict-local" ;;
                                hide_footprint) _vals="off local" ;;
                                output_emoji) _vals="off on" ;;
                                audit_log) _vals="on off" ;;
                                log_level) _vals="critical warning debug" ;;
                                workspace_sync|whatsup_enabled|auto_branch|addons_enabled|opencode_default_models) _vals="true false" ;;
                                whatsup_auto_read) _vals="kickoff never" ;;
                                codex_sandbox) _vals="auto bwrap apparmor" ;;
                                role) _vals="dev devops sysadmin dba general chief-of-staff" ;;
                            esac
                            compadd -- ${(@)${=_vals}/#/${_key}=}
                        else
                            compadd -- --yes
                            compadd -S '=' -- ${=config_keys}
                        fi
                        ;;
                esac
            fi
            ;;
        exclusions)
            if (( CURRENT == 3 )); then
                local -a excl_cmds=(
                    'list:Show excluded files/patterns'
                    'test:Test if a file would be excluded'
                    'status:Check exclusion system status'
                    'patterns:Show active patterns'
                    'lockdown:Scan project, generate exclude-everything config'
                    'audit:Find secrets by content (Gitleaks), offer to hide those files'
                    'help:Show exclusions help'
                )
                _describe 'exclusions command' excl_cmds
            elif (( CURRENT >= 4 )); then
                case "${words[3]}" in
                    list)
                        compadd -- --recreate --deep --help
                        ;;
                    lockdown)
                        compadd -- --force --workspace
                        ;;
                    audit)
                        compadd -- --path --help
                        ;;
                esac
            fi
            ;;
        addon)
            # Plan 458: host add-ons; names for run and show come from `nyia addon list` (read-only).
            if (( CURRENT == 3 )); then
                compadd -- list show run help
            elif (( CURRENT == 4 )) && [[ "${words[3]}" == run || "${words[3]}" == show ]]; then
                compadd -- ${(f)"$(nyia addon list 2>/dev/null | cut -f1 | grep -E '^[A-Za-z0-9][A-Za-z0-9._-]*$')"}
            fi
            ;;
        herdr)
            # Plan 519: the menu of the Herdr app
            (( CURRENT == 3 )) && compadd -- setup help
            ;;
        audit)
            # Plan 461: the audit log
            if (( CURRENT == 3 )); then
                compadd -- show verify status stop help
            elif [[ "${words[3]}" == show && "${words[CURRENT-1]}" == --stream ]]; then
                compadd -- keeper automate
            elif [[ "${words[3]}" == show && "${words[CURRENT-1]}" != --launch ]]; then
                compadd -- --stream --launch
            fi
            ;;
        workspace)
            # Plan 407: this project's workspace (init, edit, status).
            if (( CURRENT == 3 )); then
                local -a ws_cmds=(
                    'init:Write the workspace.conf template'
                    'edit:Edit, validate and approve workspace.conf'
                    'status:Show mode, repositories and approval'
                    'help:Show workspace help'
                )
                _describe 'workspace command' ws_cmds
            elif (( CURRENT >= 4 )) && [[ "${words[CURRENT-1]}" != "--path" && "${words[3]}" != "help" ]]; then
                compadd -- --path
            fi
            ;;
        profile)
            if (( CURRENT == 3 )); then
                local -a profile_cmds=(
                    'list:List profiles (active marker + mode)'
                    'create:Create an auth-only profile or a --persona'
                    'help:Show profile help'
                )
                _describe 'profile command' profile_cmds
            elif (( CURRENT >= 4 )) && [[ "${words[3]}" == "create" ]]; then
                if [[ "${words[CURRENT-1]}" == "--from" ]]; then
                    compadd -- tech non-tech empty
                else
                    compadd -- --persona --from
                fi
            fi
            ;;
        git-history)
            if (( CURRENT == 3 )); then
                local -a gh_cmds=(
                    'status:Show the git-history cutoff state'
                    'reconcile:Reconcile the recorded cutoff with the repo'
                    'rebuild:Rebuild the cutoff record'
                    'help:Show git-history help'
                )
                _describe 'git-history command' gh_cmds
            elif (( CURRENT >= 4 )) && [[ "${words[3]}" == "reconcile" ]]; then
                compadd -- --apply --discard
            fi
            ;;
        plans)
            if (( CURRENT == 3 )); then
                compadd -- migrate status decisions help
            elif (( CURRENT >= 4 )) && [[ "${words[3]}" == "migrate" ]]; then
                compadd -- --dry-run --yes
            fi
            ;;
        todo)
            (( CURRENT == 3 )) && compadd -- --write --print
            ;;
        list)
            (( CURRENT == 3 )) && compadd -- --compact
            ;;
        help)
            (( CURRENT == 3 )) && compadd -- ${commands%%:*}
            ;;
        update)
            if (( CURRENT == 3 )); then
                local -a update_cmds=(
                    'status:Show version, channel, last check'
                    'list:Show channels and recent releases'
                    'check:Check for updates'
                    'install:Install update (channel or version)'
                    'rollback:Rollback to previous version'
                    'help:Show update help'
                )
                _describe 'update command' update_cmds
            elif (( CURRENT == 4 )) && [[ "${words[3]}" == "install" ]]; then
                # `nyia update install <channel>` — channel aliases.
                # "beta" is a peer of "alpha"/"latest"; offered even before the
                # first beta release (updater fails closed if the manifest has
                # no beta entry). A literal version tag is also valid.
                local -a channels=(
                    'latest:Stable channel (default)'
                    'alpha:Pre-release / early-adopter channel'
                    'beta:Pre-release channel (available once the first beta is cut)'
                )
                _describe 'channel' channels
            fi
            ;;
        completions)
            if (( CURRENT == 3 )); then
                local -a shells=(
                    'bash:Generate Bash completion script'
                    'zsh:Generate Zsh completion script'
                )
                _describe 'shell' shells
            fi
            ;;
    esac
}

_nyia_assistant() {
    local -a flags
    flags=(
        '--help:Show help information'
        '-h:Show help information'
        '--status:Show assistant status and configuration'
        '--login:Authenticate using the assistant container'
        '--force:Force operation (with --login)'
        '--shell:Start interactive bash shell in container'
        '--reviewer:Attach a second assistant that reviews your plans and code (codex|claude)'
        '--reviewer-strict:Abort unless every --reviewer peer comes up'
        '--reviewer-image:Image for the preceding --reviewer (same meaning as --image)'
        '--reviewer-flavor:Flavor for the preceding --reviewer (same meaning as --flavor)'
        '--mcp-auth:Authenticate an OAuth MCP server (opencode and opencodev2, native Linux only)'
        '--prompt:Start the session with this first prompt'
        '-p:Start the session with this first prompt'
        '--version:Show installed version'
        '-V:Show installed version'
        '--image:Select specific Docker image'
        '--profile:Named auth profile (multiple accounts per assistant)'
        '--role:Role of this session (dev, devops, sysadmin, dba, general, chief-of-staff or your own)'
        '--flavor:Select assistant flavor/variant'
        '--agent:Select agent persona for this session'
        '--command-mode:Set command approval mode (safe or full)'
        '--codex-sandbox:Codex sandbox in safe mode (auto, bwrap or apparmor)'
        '--list-images:List all available Docker images'
        '--list-flavors:List available flavors'
        '--list-agents:List available agent personas'
        '--list-skills:List available skills'
        '--check-requirements:Check system requirements'
        '--verbose:Enable verbose output'
        '-v:Enable verbose output'
        '--path:Work on different project directory'
        '--base-branch:Specify Git base branch'
        '--work-branch:Reuse existing work branch'
        '-w:Reuse existing work branch'
        '--create:Create work branch if it does not exist'
        '--launch-id:Name this launch audit file (session-end/<id>.status)'
        '--disable-exclusions:Disable mount exclusions for this session'
        '--hide:Keep Nyia ignore rules in .git/info/exclude for this launch (hide_footprint=local)'
        '--default-models:Keep OpenCode V2 hosted free models for this launch (nyia-opencodev2 only)'
        '--web:Start T3 Code (web UI) on this launch; claude and opencodev2 only, loopback only'
        '--force-old-image:UNSAFE - start an image older than this Nyia needs, this launch only'
        '--require-audit:Refuse to launch unless the audit log is ready (exit 76)'
        '--skip-checks:Skip automatic requirements checking'
        '--rag:Enable RAG codebase search'
        '--rag-verbose:Enable verbose debug logging for RAG'
        '--build-custom-image:Build custom Docker image with overlays'
        '--egress:Build/use the egress-filtered image variant'
        '--no-cache:Force Docker rebuild without cache'
        '--setup:Interactive model/provider setup'
        '--set-api-key:Helper to set API key'
    )

    # OpenCode V2 has no --setup: do not offer it there
    [[ "${words[1]:t}" == nyia-opencodev2 ]] && flags=("${(@)flags:#--setup:*}")

    # Handle value completion for specific flags
    case "${words[CURRENT-1]}" in
        --command-mode)
            compadd -- safe full
            return
            ;;
        --codex-sandbox)
            compadd -- auto bwrap apparmor
            return
            ;;
        --role)
            # The built-in roles; your own role files are not listed here
            compadd -- dev devops sysadmin dba general chief-of-staff
            return
            ;;
        --image|--profile|--flavor|--agent|--path|--base-branch|--work-branch|-w|--launch-id|--prompt|-p)
            # These take a value — no static completions
            return
            ;;
    esac

    _describe 'option' flags
}

# Register completions
compdef _nyia nyia

# Register for all known assistant commands
for _nyia_asst in nyia-claude nyia-codex nyia-opencode nyia-opencodev2 nyia-vibe; do
    compdef _nyia_assistant "$_nyia_asst"
done
unset _nyia_asst
