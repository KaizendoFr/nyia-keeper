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
    local commands="config exclusions workspace addon protected-config mesh profile git-history plans todo update list status ps restart clean completions rollback logo help"

    # Global flags
    local global_flags="--help --verbose --version --path"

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
            elif [[ "$cword" -ge 3 ]]; then
                case "${words[2]}" in
                    list)
                        COMPREPLY=($(compgen -W "--show-origin" -- "$cur"))
                        ;;
                    project|global)
                        # Plan 453: log_level and its three values (bash splits log_level=debug at the "=").
                        if [[ "$prev" == "=" && "${words[cword-2]:-}" == "log_level" ]]; then
                            COMPREPLY=($(compgen -W "critical warning debug" -- "$cur"))
                        else
                            COMPREPLY=($(compgen -W "--yes log_level=critical log_level=warning log_level=debug" -- "$cur"))
                        fi
                        ;;
                esac
            fi
            ;;
        mesh)
            # Plan 313a: cross-assistant review mesh (host-side conveniences only).
            if [[ "$cword" -eq 2 ]]; then
                COMPREPLY=($(compgen -W "post status log why verify gate gate-verify help" -- "$cur"))
            elif [[ "$cword" -ge 3 && "${words[2]}" == "why" ]]; then
                COMPREPLY=($(compgen -W "--plan --last --all" -- "$cur"))
            elif [[ "$cword" -eq 3 && "${words[2]}" == "gate-verify" ]]; then
                COMPREPLY=($(compgen -W "--canonical" -- "$cur"))
            fi
            ;;
        exclusions)
            if [[ "$cword" -eq 2 ]]; then
                COMPREPLY=($(compgen -W "list test status patterns lockdown help" -- "$cur"))
            elif [[ "$cword" -ge 3 ]]; then
                case "${words[2]}" in
                    list)
                        COMPREPLY=($(compgen -W "--recreate --deep --help" -- "$cur"))
                        ;;
                    lockdown)
                        COMPREPLY=($(compgen -W "--force --workspace" -- "$cur"))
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
        protected-config)
            # Plan 389: an assistant name
            [[ "$cword" -eq 2 ]] && COMPREPLY=($(compgen -W "claude codex opencode vibe" -- "$cur"))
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
        --mesh-worker
        --mesh-max-tasks
        --mesh-max-minutes
        --mcp-auth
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
        --force-old-image
        --skip-checks
        --rag --rag-verbose
        --build-custom-image --egress --no-cache
        --setup --set-api-key
    "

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
            COMPREPLY=($(compgen -W "dev devops sysadmin dba general" -- "$cur"))
            return
            ;;
        --image|--profile|--flavor|--agent|--path|--base-branch|--work-branch|-w|--launch-id)
            # These take a value — no static completions, let shell default
            return
            ;;
    esac

    COMPREPLY=($(compgen -W "$flags" -- "$cur"))
}

# Register completions
complete -F _nyia nyia

# Register for all known assistant commands
for _nyia_asst in nyia-claude nyia-codex nyia-opencode nyia-vibe; do
    complete -F _nyia_assistant "$_nyia_asst"
done
unset _nyia_asst
# Plan 448 R13: OpenCode V2 is a dev-checkout assistant for now; registered only where its launcher exists.
if command -v nyia-opencodev2 >/dev/null 2>&1; then complete -F _nyia_assistant nyia-opencodev2; fi
