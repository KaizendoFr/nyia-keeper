#!/usr/bin/env bash
# SPDX-License-Identifier: AGPL-3.0-or-later OR Proprietary
# Copyright (c) 2024 Nyia Keeper Contributors
#
# Bash completion for nyia CLI and nyia-* assistant commands.
#
# Usage:
#   eval "$(nyia completions bash)"
#   # or: source /path/to/nyia.bash
#
# When adding new commands/flags, update the lists below.
# Runtime flags only — dev-only flags (--build, --dry-run, --dev,
# --base-image, --test-registry) are excluded.

_nyia() {
    local cur prev words cword
    _init_completion || return

    # Top-level subcommands
    local commands="config exclusions workspace addon herdr audit protected-config profile git-history plans todo update list status ps web restart clean completions rollback logo help"

    # Global flags
    local global_flags="--help --verbose --version -V --path"

    # Every key of nyia config (the same 22 as the help and the code; a test keeps them equal)
    local config_keys="command_mode rag_model team_dir workspace_sync whatsup_enabled whatsup_auto_read auto_branch git_history_cutoff network_egress_policy auth_profile hide_footprint output_emoji addons_enabled opencode_default_models log_level language docs_language autoreview_max_rounds autoreview_second_opinion_after codex_sandbox role flavor screen_model audit_log"

    case "$cword" in
        1)
            COMPREPLY=($(compgen -W "$commands $global_flags" -- "$cur"))
            return
            ;;
    esac

    # Subcommand dispatch
    local subcmd="${words[1]}"
    case "$subcmd" in
        config)
            if [[ "$cword" -eq 2 ]]; then
                COMPREPLY=($(compgen -W "view list dump get project global help" -- "$cur"))
            elif [[ "${words[2]}" == "get" ]]; then
                COMPREPLY=($(compgen -W "$config_keys --assistant --show-origin" -- "$cur"))
            elif [[ "$cword" -ge 3 ]]; then
                case "${words[2]}" in
                    list)
                        COMPREPLY=($(compgen -W "--show-origin" -- "$cur"))
                        ;;
                    project|global)
                        # A key with a fixed list of values is offered as key=value, and its values after the "="
                        # (bash splits key=value at the "="); every other key is offered as the bare name.
                        local _vals="" _k _k2 _v _val _cands=""
                        if [[ "$prev" == "=" ]]; then
                            _k="${words[cword-2]:-}"
                        else
                            _k=""
                        fi
                        for _k2 in $config_keys; do
                            case "$_k2" in
                                command_mode) _v="safe full" ;;
                                network_egress_policy) _v="off restrict-local" ;;
                                hide_footprint) _v="off local" ;;
                                output_emoji) _v="off on" ;;
                                audit_log) _v="on off" ;;
                                log_level) _v="critical warning debug" ;;
                                workspace_sync|whatsup_enabled|auto_branch|addons_enabled|opencode_default_models) _v="true false" ;;
                                whatsup_auto_read) _v="kickoff never" ;;
                                codex_sandbox) _v="auto bwrap apparmor" ;;
                                role) _v="dev devops sysadmin dba general chief-of-staff" ;;
                                *) _v="" ;;
                            esac
                            if [[ -z "$_v" ]]; then
                                _cands+=" $_k2"
                            else
                                for _val in $_v; do _cands+=" $_k2=$_val"; done
                                [[ "$_k2" == "$_k" ]] && _vals="$_v"
                            fi
                        done
                        if [[ "$prev" == "=" ]]; then
                            COMPREPLY=($(compgen -W "$_vals" -- "$cur"))
                        else
                            COMPREPLY=($(compgen -W "--yes $_cands" -- "$cur"))
                        fi
                        ;;
                esac
            fi
            ;;
        exclusions)
            if [[ "$cword" -eq 2 ]]; then
                COMPREPLY=($(compgen -W "list test status patterns lockdown audit help" -- "$cur"))
            elif [[ "$cword" -ge 3 ]]; then
                case "${words[2]}" in
                    list)
                        COMPREPLY=($(compgen -W "--recreate --deep --help" -- "$cur"))
                        ;;
                    lockdown)
                        COMPREPLY=($(compgen -W "--force --workspace" -- "$cur"))
                        ;;
                    audit)
                        COMPREPLY=($(compgen -W "--path --help" -- "$cur"))
                        ;;
                esac
            fi
            ;;
        addon)
            # Plan 458: host add-ons. The names for `run` and `show` come from `nyia addon list` (read-only).
            if [[ "$cword" -eq 2 ]]; then
                COMPREPLY=($(compgen -W "list show run help" -- "$cur"))
            elif [[ "$cword" -eq 3 && ( "${words[2]}" == run || "${words[2]}" == show ) ]]; then
                COMPREPLY=($(compgen -W "$(nyia addon list 2>/dev/null | cut -f1 | grep -E '^[A-Za-z0-9][A-Za-z0-9._-]*$')" -- "$cur"))
            fi
            ;;
        herdr)
            # Plan 519: the menu of the Herdr app
            [[ "$cword" -eq 2 ]] && COMPREPLY=($(compgen -W "setup help" -- "$cur"))
            ;;
        audit)
            # Plan 461: the audit log
            if [[ "$cword" -eq 2 ]]; then
                COMPREPLY=($(compgen -W "show verify status stop help" -- "$cur"))
            elif [[ "${words[2]}" == show && "$prev" == --stream ]]; then
                mapfile -t COMPREPLY < <(compgen -W "keeper automate" -- "$cur")
            elif [[ "${words[2]}" == show && "$prev" != --launch ]]; then
                mapfile -t COMPREPLY < <(compgen -W "--stream --launch" -- "$cur")
            fi
            ;;
        protected-config)
            # Plan 389: an assistant name
            [[ "$cword" -eq 2 ]] && COMPREPLY=($(compgen -W "claude codex opencode opencodev2 vibe" -- "$cur"))
            ;;
        workspace)
            # Plan 407: this project's workspace (init, edit, status).
            if [[ "$cword" -eq 2 ]]; then
                COMPREPLY=($(compgen -W "init edit status help" -- "$cur"))
            elif [[ "$cword" -ge 3 && "$prev" != "--path" && "${words[2]}" != "help" ]]; then
                COMPREPLY=($(compgen -W "--path" -- "$cur"))
            fi
            ;;
        profile)
            if [[ "$cword" -eq 2 ]]; then
                COMPREPLY=($(compgen -W "list create help" -- "$cur"))
            elif [[ "$cword" -ge 3 && "${words[2]}" == "create" ]]; then
                case "$prev" in
                    --from) COMPREPLY=($(compgen -W "tech non-tech empty" -- "$cur")) ;;
                    *)      COMPREPLY=($(compgen -W "--persona --from" -- "$cur")) ;;
                esac
            fi
            ;;
        git-history)
            if [[ "$cword" -eq 2 ]]; then
                COMPREPLY=($(compgen -W "status reconcile rebuild help" -- "$cur"))
            elif [[ "$cword" -ge 3 && "${words[2]}" == "reconcile" ]]; then
                COMPREPLY=($(compgen -W "--apply --discard" -- "$cur"))
            fi
            ;;
        plans)
            if [[ "$cword" -eq 2 ]]; then
                COMPREPLY=($(compgen -W "migrate status decisions help" -- "$cur"))
            elif [[ "$cword" -ge 3 && "${words[2]}" == "migrate" ]]; then
                COMPREPLY=($(compgen -W "--dry-run --yes" -- "$cur"))
            fi
            ;;
        todo)
            [[ "$cword" -eq 2 ]] && COMPREPLY=($(compgen -W "--write --print" -- "$cur"))
            ;;
        list)
            [[ "$cword" -eq 2 ]] && COMPREPLY=($(compgen -W "--compact" -- "$cur"))
            ;;
        help)
            [[ "$cword" -eq 2 ]] && COMPREPLY=($(compgen -W "$commands" -- "$cur"))
            ;;
        update)
            if [[ "$cword" -eq 2 ]]; then
                COMPREPLY=($(compgen -W "status list check install rollback help" -- "$cur"))
            elif [[ "$cword" -eq 3 && "${words[2]}" == "install" ]]; then
                # `nyia update install <channel>` — channel aliases.
                # "beta" is a peer of "alpha"/"latest"; it is offered here even
                # before the first beta release is cut (the updater fails closed
                # with a clear message when the manifest has no beta entry).
                # A literal version tag is also valid but is not statically completable.
                COMPREPLY=($(compgen -W "latest alpha beta" -- "$cur"))
            fi
            ;;
        completions)
            if [[ "$cword" -eq 2 ]]; then
                COMPREPLY=($(compgen -W "bash zsh" -- "$cur"))
            fi
            ;;
    esac
}

_nyia_assistant() {
    local cur prev words cword
    _init_completion || return

    # Runtime assistant flags only (no dev-only flags)
    local flags="
        --help -h
        --status
        --login --force
        --shell
        --reviewer
        --reviewer-strict
        --reviewer-image
        --reviewer-flavor
        --mcp-auth
        --prompt -p
        --version -V
        --image
        --profile
        --role
        --flavor
        --agent
        --command-mode
        --codex-sandbox
        --list-images --list-flavors --list-agents --list-skills
        --check-requirements
        --verbose -v
        --path
        --base-branch
        --work-branch -w
        --create
        --launch-id
        --disable-exclusions
        --hide
        --default-models
        --web
        --force-old-image
        --require-audit
        --skip-checks
        --rag --rag-verbose
        --build-custom-image --egress --no-cache
        --setup --set-api-key
    "

    # OpenCode V2 has no --setup: do not offer it there
    [[ "${words[0]##*/}" == nyia-opencodev2 ]] && flags="${flags/--setup/}"

    # Suggest values for flags that take arguments
    case "$prev" in
        --command-mode)
            COMPREPLY=($(compgen -W "safe full" -- "$cur"))
            return
            ;;
        --codex-sandbox)
            COMPREPLY=($(compgen -W "auto bwrap apparmor" -- "$cur"))
            return
            ;;
        --role)
            # The built-in roles; your own role files are not listed here
            COMPREPLY=($(compgen -W "dev devops sysadmin dba general chief-of-staff" -- "$cur"))
            return
            ;;
        --image|--profile|--flavor|--agent|--path|--base-branch|--work-branch|-w|--launch-id|--prompt|-p)
            # These take a value — no static completions, let shell default
            return
            ;;
    esac

    COMPREPLY=($(compgen -W "$flags" -- "$cur"))
}

# Register completions
complete -F _nyia nyia

# Register for all known assistant commands
for _nyia_asst in nyia-claude nyia-codex nyia-opencode nyia-opencodev2 nyia-vibe; do
    complete -F _nyia_assistant "$_nyia_asst"
done
unset _nyia_asst
