#!/bin/bash
# Herdr compatibility, host side (Plan 484, part 1). Host only: never copied into an image, nothing of
# Herdr enters a container. Herdr (herdr.dev) shows the agent of a pane by looking at the foreground
# process, which is `docker` for a Nyia session; it names the agent when the docker client runs with
# HERDR_AGENT=<name> in its environment.
#
# Herdr is installed and updated by the user, outside Nyia. Nothing here runs `herdr`, so there is no
# program to trust: the layer is on when Herdr's own variables are present, and a convenience otherwise
# (an odd value means inactive, never a failure or a wait).
#
# The pieces:
#   nyia_herdr_active                              0 when HERDR_ENV=1 and HERDR_PANE_ID has Herdr's shape
#   nyia_herdr_agent_name <assistant>              prints the name Herdr knows, or nothing
#   nyia_herdr_run_client <name> <command...>      runs the client with HERDR_AGENT=<name> for it alone
#   nyia_herdr_app_dir                             prints the folder of the Herdr app (Plan 519)

# nyia_herdr_active - R1, the one activation rule. LC_ALL=C because a bracket
# range such as [0-9] can match other digits under a UTF-8 collation.
nyia_herdr_active() {
    local -x LC_ALL=C
    [[ "${HERDR_ENV:-}" == 1 ]] || return 1
    [[ "${HERDR_PANE_ID:-}" =~ ^w[0-9]{1,4}:p[0-9]{1,4}$ ]]
}

# nyia_herdr_app_dir - Plan 519 R4: where the Herdr APP (herdr-app, not the terminal program above) keeps
# its files. The same rule as its own app_dir() (src/mods.rs, 0.1.21): an empty variable counts as unset.
nyia_herdr_app_dir() {
    printf '%s\n' "${HERDR_APP_HOME:-${XDG_CONFIG_HOME:-${HOME:-}/.config}/herdr-app}"
}

# nyia_herdr_agent_name <assistant> - R2: the name Herdr knows. An assistant it does not know gets none.
nyia_herdr_agent_name() {
    case "${1:-}" in
        claude) echo claude ;;
        codex) echo codex ;;
        opencode|opencodev2) echo opencode ;;
        gemini) echo gemini ;;
        *) return 0 ;;
    esac
}

# nyia_herdr_run_client <name> <command...> - runs the command; with a name, HERDR_AGENT=<name> is in the
# environment of that command only (a prefix assignment: nothing is exported to the launcher, nothing
# becomes a docker argument). With no name it is exactly the plain command.
nyia_herdr_run_client() {
    local name="$1"
    shift
    if [[ -n "$name" ]]; then
        HERDR_AGENT="$name" "$@"
    else
        "$@"
    fi
}
