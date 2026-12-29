#!/usr/bin/env bash
# SPDX-License-Identifier: AGPL-3.0-or-later OR Proprietary
# Copyright (c) 2024 Nyia Keeper Contributors
#
# Plan 386: the host side of an unattended launch (`nyia-claude|nyia-codex --reviewer <r> --run-skill <skill> <plan>`).
# One allowlisted skill runs on one plan in print mode; the host decides the outcome from the CLI's exit
# status and a timeout flag only, and writes it as ONE line in the launch's status file (docs/AUTOMATE_CONTRACT.md
# sections 7 and 10). Host only: sourced by bin/common-functions.sh, never in an image.
#
# Everything here is inert unless the parser set NYIA_RUN_SKILL_CLI (lib/cli-parser.sh). The state below is
# never exported: a reviewer peer or a later launch does not inherit it.

if [[ -n "${_NYIA_CONTRACT_RUN_LOADED:-}" ]]; then return 0; fi
_NYIA_CONTRACT_RUN_LOADED=1

# The exit codes (contract section 10) and the one code the BOX uses to say "I refuse to start the CLI".
# 79: neither Claude Code nor codex was seen to end with 79, so the host can tell the box's own refusal from a CLI failure.
NYIA_RUN_RC_FAILED=71
NYIA_RUN_RC_TIMEOUT=72
NYIA_RUN_RC_REFUSED=73
NYIA_RUN_RC_NOT_CLAUDE=74   # the principal is not claude or codex (the name is from contract 1)
# shellcheck disable=SC2034  # read by bin/common-functions.sh
NYIA_RUN_RC_PEERS_DOWN=75
NYIA_RUN_RC_BOX_REFUSED=79
NYIA_RUN_DEFAULT_MINUTES=180
# The bounds of the cut at expiry, in seconds (the contract numbers): `docker stop` 30, `kill` 15, `rm` 15, the
# look for the container 10, the kill-after of each 5, 2 s between the two looks, 5 s for the client to end
# after TERM (10 half-seconds). The launcher waits for the cleanup verdict longer than the sum of these bounds
# (_nyia_run_done_limit derives it; _NYIA_RUN_T_DONE, in half-seconds, only overrides it for a test). A startup
# phase stuck in one command gets _NYIA_RUN_T_GRACE seconds to react to the signal before its processes are ended.
# Plain variables, assigned at load (an inherited environment value is overwritten): a test shortens them.
_NYIA_RUN_T_STOP=30; _NYIA_RUN_T_KILL=15; _NYIA_RUN_T_RM=15; _NYIA_RUN_T_LOOK=10; _NYIA_RUN_T_AFTER=5
_NYIA_RUN_T_GAP=2; _NYIA_RUN_T_CLIENT=10; _NYIA_RUN_T_DONE=""; _NYIA_RUN_T_GRACE=3
_NYIA_RUN_T_TEARDOWN=60   # the startup teardown may run this long before its stuck commands are ended (below)
# The org.nyia.session-config label an image needs to know this feature (docker/base/Dockerfile): an older
# image would ignore NYIA_RUN_SKILL and start an interactive Claude with nobody at the terminal.
NYIA_RUN_SESSION_CONFIG_REQUIRED=8
# The skills the chain uses; their copy in the host-owned skills directory must equal the shipped one.
NYIA_RUN_CHAIN_SKILLS="nyia-flow nyia-plan-autoreview nyia-plan-review nyia-implement-plan nyia-code-review"
# Plan 478 R3: the user's list of skills an unattended run may start, one host-only file in the Nyia home.
NYIA_RUN_LIST_FILE="run-skills.conf"
NYIA_RUN_LIST_MAX_BYTES=8192
NYIA_RUN_LIST_MAX_NAMES=64
NYIA_RUN_INBOX_MAX_BYTES=65536

# Plan 477: the principal (claude or codex). Set by nyia_run_host_checks ONLY; assigned empty at load, so an
# inherited environment value is dropped, and empty matches nothing in the checks that read it.
NYIA_RUN_PRINCIPAL=""
NYIA_RUN_ACTIVE=""; NYIA_RUN_DEADLINE=""; NYIA_RUN_MINUTES=""; NYIA_RUN_DIR=""
NYIA_RUN_LAUNCHER=""; NYIA_RUN_WATCHER_PID=""; NYIA_RUN_STATUS_LINE=""
NYIA_RUN_TIMED_OUT=""; NYIA_RUN_CLEANUP="-"; NYIA_RUN_STARTED=""; NYIA_RUN_EXIT=""; NYIA_RUN_CLIENT_RC=""

_nyia_run_err() { echo "Nyia Keeper: refusing the unattended run: $*" >&2; }

# nyia_run_active - 0 when this launch is an unattended run.
nyia_run_active() { [[ -n "${NYIA_RUN_SKILL_CLI:-}" ]]; }

# A seam for the tests (a "minute" of a test lasts one second). Production: 60.
_nyia_run_minute_seconds() { echo 60; }

# --- host checks, before anything is reserved or started ---------------------------------------------

# nyia_run_install_root - the Nyia installation THIS launcher was loaded from: the resolved directory above
# the one that holds bin/common-functions.sh. Never a path from the project or the working directory.
nyia_run_install_root() {
    local d="${_nyia_cf_dir:-}"
    [[ -n "$d" && -d "$d/../docker/shared/skills" ]] || return 1
    (cd -P -- "$d/.." 2>/dev/null && pwd -P)
}

# nyia_run_install_ok <project> - the shipped skills must not live where the session can write: not in the
# project, not below it. (A dev checkout seeds the host-owned skills copy from its own files, so a session
# working on that checkout could change them and the comparison would pass against the changed files.)
nyia_run_install_ok() {
    local root
    root=$(nyia_run_install_root) || { _nyia_run_err "the Nyia installation this launcher runs from cannot be found"; return 1; }
    if _nyia_path_is_inside "$root" "$1"; then
        _nyia_run_err "the Nyia installation ($root) is the project or inside it; an unattended run on this project needs a Nyia installed outside it"
        return 1
    fi
}

# The parser (lib/cli-parser.sh) defines the shape test; a caller that loaded only this library gets the same one.
declare -f nyia_run_skill_shape_ok >/dev/null 2>&1 || nyia_run_skill_shape_ok() {
    local -x LC_ALL=C
    [[ "${1-}" =~ ^[a-z][a-z0-9-]{0,63}$ ]]
}

# --- the list of skills an unattended run may start (Plan 478 R3) -----------------------------------------------

# _nyia_run_owner_mode <path> - "uid mode" (octal) of a path, GNU or BSD stat.
_nyia_run_owner_mode() {
    stat -c '%u %a' "$1" 2>/dev/null || stat -f '%u %Lp' "$1" 2>/dev/null
}

# _nyia_run_trusted_dir <dir> - owned by this user or by root, and no write for group or others.
_nyia_run_trusted_dir() {
    local om uid mode
    om=$(_nyia_run_owner_mode "$1") || return 1
    read -r uid mode <<<"$om"
    [[ "$uid" =~ ^[0-9]+$ && "$mode" =~ ^[0-7]+$ ]] || return 1
    [[ "$uid" == "$(id -u)" || "$uid" == 0 ]] || return 1
    (( (8#$mode & 8#022) == 0 ))
}

# nyia_run_list_load - fills NYIA_RUN_LIST (names) from run-skills.conf in the Nyia home, or with the built-in
# five when the file does not exist. Everything else that is not a clean read refuses (rc 1, the reason on stderr).
# _nyia_run_dir_refused <dir> - why the folder is refused, and the command that repairs it when only its mode is wrong.
_nyia_run_dir_refused() {
    local fix=""
    [[ ! -O "$1" ]] || printf -v fix '. To repair it, type: chmod go-w %q' "$1"
    _nyia_run_err "the directory $1 is not yours (or root's) or others can write in it; the list of skills cannot be trusted$fix"
}

# WHY fail closed (R3-MF1): the built-in list is the answer to ABSENCE only, and absence only counts when every
# existing directory from the user's home down to the Nyia home is the user's (or root's), is no link and is not
# writable by group or others: otherwise another account could be hiding or replacing the file. A file that
# exists and names nothing authorizes nothing. The Nyia home is host-only (docs/AUTOMATE_CONTRACT.md section 10).
nyia_run_list_load() {
    local -x LC_ALL=C
    local cfg home base rel comp cur file tmp line name rc=0 n=0 sz sz2 om fuid fmode
    local -a comps
    NYIA_RUN_LIST=()
    cfg="${NYIAKEEPER_HOME:-${XDG_CONFIG_HOME:-$HOME/.config}/nyiakeeper}"
    [[ "$cfg" == /* ]] || { _nyia_run_err "the Nyia home is not an absolute path"; return 1; }
    home=$(cd -P -- "$HOME" 2>/dev/null && pwd -P) || { _nyia_run_err "your home directory cannot be read"; return 1; }
    if [[ "$cfg" == "$HOME" || "$cfg" == "$HOME"/* ]]; then base="$home"; rel="${cfg#"$HOME"}"
    elif [[ "$cfg" == "$home" || "$cfg" == "$home"/* ]]; then base="$home"; rel="${cfg#"$home"}"
    else base=""; rel="$cfg"; fi
    rel="${rel#/}"
    cur="${base:-/}"
    _nyia_run_trusted_dir "$cur" || { _nyia_run_dir_refused "$cur"; return 1; }
    IFS=/ read -r -a comps <<<"$rel"
    for comp in ${comps[@]+"${comps[@]}"}; do
        [[ -n "$comp" && "$comp" != . ]] || continue
        [[ "$comp" != .. ]] || { _nyia_run_err "the Nyia home path holds '..'"; return 1; }
        cur="${cur%/}/$comp"
        [[ ! -L "$cur" ]] || { _nyia_run_err "$cur is a link; the list of skills cannot be trusted"; return 1; }
        if [[ ! -e "$cur" ]]; then NYIA_RUN_LIST=("${NYIA_RUN_SKILLS[@]}"); return 0; fi   # absent beneath safe parents
        [[ -d "$cur" ]] || { _nyia_run_err "$cur is not a directory"; return 1; }
        _nyia_run_trusted_dir "$cur" || { _nyia_run_dir_refused "$cur"; return 1; }
    done
    file="$cur/$NYIA_RUN_LIST_FILE"
    [[ ! -L "$file" ]] || { _nyia_run_err "$file is a link"; return 1; }
    if [[ ! -e "$file" ]]; then NYIA_RUN_LIST=("${NYIA_RUN_SKILLS[@]}"); return 0; fi
    [[ -f "$file" ]] || { _nyia_run_err "$file is not a regular file"; return 1; }
    om=$(_nyia_run_owner_mode "$file") || { _nyia_run_err "$file cannot be inspected"; return 1; }
    read -r fuid fmode <<<"$om"
    [[ "$fuid" == "$(id -u)" ]] || { _nyia_run_err "$file is not owned by you"; return 1; }
    if ! [[ "$fmode" =~ ^[0-7]+$ ]] || (( (8#$fmode & 8#022) != 0 )); then _nyia_run_err "$file is writable by group or others"; return 1; fi
    tmp=$(mktemp "${TMPDIR:-/tmp}/nyia-run-list.XXXXXX") || { _nyia_run_err "no temporary file"; return 1; }
    if ! nyia_safe_read_control_under "$cur" "$NYIA_RUN_LIST_FILE" "$NYIA_RUN_LIST_MAX_BYTES" > "$tmp" 2>/dev/null; then
        rm -f -- "$tmp"; _nyia_run_err "$file cannot be read safely (a link, a second hard link, over $NYIA_RUN_LIST_MAX_BYTES bytes, or unreadable)"; return 1
    fi
    sz=$(wc -c < "$tmp"); sz2=$(tr -d '\0' < "$tmp" | wc -c)
    if [[ "$sz" != "$sz2" ]]; then rm -f -- "$tmp"; _nyia_run_err "$file holds a NUL byte"; return 1; fi
    while IFS= read -r line || [[ -n "$line" ]]; do
        line="${line%%#*}"
        line="${line#"${line%%[! 	]*}"}"; line="${line%"${line##*[! 	]}"}"   # trim spaces and tabs only (a CR is not trimmed: it does not parse)
        [[ -n "$line" ]] || continue
        name="$line"
        if ! nyia_run_skill_shape_ok "$name"; then rc=1; _nyia_run_err "$file holds a line that is not a skill name (^[a-z][a-z0-9-]{0,63}\$)"; break; fi
        n=$((n + 1))
        if (( n > NYIA_RUN_LIST_MAX_NAMES )); then rc=1; _nyia_run_err "$file names more than $NYIA_RUN_LIST_MAX_NAMES skills"; break; fi
        NYIA_RUN_LIST+=("$name")
    done < "$tmp"
    rm -f -- "$tmp"
    [[ "$rc" -eq 0 ]] || { NYIA_RUN_LIST=(); return 1; }
    return 0
}

# nyia_run_skill_allowed <skill> - the list (the user's file, or the built-in five when there is none) names it.
nyia_run_skill_allowed() {
    local s
    nyia_run_list_load || return 1
    for s in ${NYIA_RUN_LIST[@]+"${NYIA_RUN_LIST[@]}"}; do [[ "$1" == "$s" ]] && return 0; done
    _nyia_run_err "the skill $1 is not in the list of skills an unattended run may start"
    return 1
}

# --- the inbox item of nyia-make-a-plan (Plan 478 R2) ------------------------------------------------------------

# nyia_run_inbox_ok <project> <id> - the item .nyiakeeper/inbox/<id>.md is a regular file of at most 64 KiB reached
# with no link at any component (the existing no-link reader), and no <id>.result.md exists yet. The host only
# CHECKS: the text goes through the reader to /dev/null, never into a prompt, a log or a status file, and the host
# never writes the result. The skill reads the item and writes the result inside the container.
nyia_run_inbox_ok() {
    local proj="$1" id="$2"
    nyia_safe_read_control_under "$proj" ".nyiakeeper/inbox/$id.md" "$NYIA_RUN_INBOX_MAX_BYTES" >/dev/null 2>&1 \
        || { _nyia_run_err "the inbox item .nyiakeeper/inbox/$id.md is missing, a link, not a regular file, or over $NYIA_RUN_INBOX_MAX_BYTES bytes"; return 1; }
    _nyia_path_absent "$proj" ".nyiakeeper/inbox/$id.result.md" \
        || { _nyia_run_err "the inbox item $id was already processed (a result file exists) or cannot be inspected; use a new id"; return 1; }
}

# nyia_run_mounts_ok <docker args...> - no writable mount of the launch contains the installation.
nyia_run_mounts_ok() {
    local root src
    root=$(nyia_run_install_root) || { _nyia_run_err "the Nyia installation this launcher runs from cannot be found"; return 1; }
    while IFS= read -r src; do
        [[ -n "$src" ]] || continue
        if _nyia_path_is_inside "$root" "$src"; then
            _nyia_run_err "the Nyia installation ($root) is inside the writable mount $src"
            return 1
        fi
    done < <(_nyia_web_writable_sources "$@")
}

# _nyia_run_load_mesh - the plan resolver lives in the mesh library (the one that refuses two matches).
_nyia_run_load_mesh() {
    declare -f _mesh_resolve_plan >/dev/null 2>&1 || source "${BASH_SOURCE[0]%/*}/mesh.sh" 2>/dev/null || true
    declare -f _mesh_resolve_plan >/dev/null 2>&1 || { _nyia_run_err "the mesh library is missing"; return 1; }
}

# nyia_run_plan_unique <project> - exactly one plan matches (the mesh resolver refuses two).
nyia_run_plan_unique() {
    _nyia_run_load_mesh || return 1
    _mesh_resolve_plan "$NYIA_RUN_PLAN_CLI" "$1/.nyiakeeper" >/dev/null || { _nyia_run_err "plan $NYIA_RUN_PLAN_CLI is missing or ambiguous"; return 1; }
}

# nyia_run_host_checks <assistant cli> <project> - the order is the contract: the principal is claude or codex
# (74), then the command mode on the command line, the installation, the list of skills, the plan or the inbox item
# (73). Returns the exit code to use.
nyia_run_host_checks() {
    nyia_run_active || return 0
    NYIA_RUN_PRINCIPAL=""
    case "$1" in
        claude|codex) NYIA_RUN_PRINCIPAL="$1" ;;
        *)  _nyia_run_err "only nyia-claude and nyia-codex can run a skill unattended"
            _nyia_run_record "$NYIA_RUN_RC_NOT_CLAUDE"
            return "$NYIA_RUN_RC_NOT_CLAUDE" ;;
    esac
    if [[ "${NYIA_COMMAND_MODE_CLI:-}" != full ]]; then
        _nyia_run_err "--command-mode full must be on the command line (no file can grant it)"
        return "$NYIA_RUN_RC_REFUSED"
    fi
    nyia_run_install_ok "$2" || return "$NYIA_RUN_RC_REFUSED"
    nyia_run_skill_allowed "$NYIA_RUN_SKILL_CLI" || return "$NYIA_RUN_RC_REFUSED"
    if [[ "$NYIA_RUN_SKILL_CLI" == nyia-make-a-plan ]]; then
        # Plan 478: the second value is an inbox id, not a plan number: no plan has to exist.
        nyia_run_inbox_ok "$2" "$NYIA_RUN_PLAN_CLI" || return "$NYIA_RUN_RC_REFUSED"
    else
        nyia_run_plan_unique "$2" || return "$NYIA_RUN_RC_REFUSED"
    fi
}

# nyia_run_image_ok <image> - the image knows this feature (the label), whatever --force-old-image would say.
nyia_run_image_ok() {
    local label
    label=$(_nyia_image_session_label "$1")
    _nyia_session_label_ok "$label" "$NYIA_RUN_SESSION_CONFIG_REQUIRED" && return 0
    _nyia_run_err "the image $1 is too old for an unattended run (session-config ${label:-none}, need >= $NYIA_RUN_SESSION_CONFIG_REQUIRED); rebuild or update it"
    return 1
}

# nyia_run_command_mode_ok - the resolved mode really is full (the CLI flag is level 1 and wins).
nyia_run_command_mode_ok() {
    [[ "${NYIA_COMMAND_MODE:-}" == full && "${NYIA_COMMAND_MODE_CLI:-}" == full ]] && return 0
    _nyia_run_err "the command mode is not full"
    return 1
}

# nyia_run_container_name <name> - the principal's launch-specific name: the usual one plus a short hash of the
# launch id, so a driver (and the watcher) can find exactly this container, and two launches never share one.
nyia_run_container_name() {
    local h
    h=$(printf '%s' "${NYIA_LAUNCH_ID:-$$-$RANDOM}" | sha256sum | cut -c1-10)
    printf '%s-run-%s' "$1" "$h"
}

# --- the shipped skills ----------------------------------------------------------------------------------

# nyia_run_skills_source <auth dir> - the directory the session's skills/ is bound from: the protected row of
# the prepared config (lib/protected-config.sh). A missing row, or a placeholder used because the real copy
# failed its checks, means protection is not in effect: rc 1.
nyia_run_skills_source() {
    local r _PK _PR _PS
    [[ -n "$NYIA_RUN_PRINCIPAL" ]] || return 1
    [[ "${NYIA_PC_PREPARED:-}" == "$NYIA_RUN_PRINCIPAL|${1%/}" && -n "${NYIA_PC_STORE:-}" ]] || return 1
    for r in ${NYIA_PC_ROWS[@]+"${NYIA_PC_ROWS[@]}"}; do
        _nyia_pc_split "$r"
        if [[ "$_PK" == d && "$_PR" == skills && "$_PS" == "$NYIA_PC_STORE/skills" ]]; then
            printf '%s\n' "$_PS"
            return 0
        fi
    done
    return 1
}

# nyia_run_skills_verify <auth dir> - the copy the session will see equals the shipped one, for each skill
# of the chain. The compared directory is the one the mount uses (same variable, see nyia_run_mount_ok).
nyia_run_skills_verify() {
    local root held
    root=$(nyia_run_install_root) || { _nyia_run_err "the Nyia installation this launcher runs from cannot be found"; return 1; }
    held=$(nyia_run_skills_source "$1") || { _nyia_run_err "the protected skills copy is not in effect"; return 1; }
    local extra=""
    # Plan 478 R4: a shipped skill that is run is compared like the chain's; a listed skill that is NOT shipped
    # must be a real directory of the host-owned copy (no comparison: the guarantee is "the files of the last
    # attended launch").
    if [[ -n "${NYIA_RUN_SKILL_CLI:-}" ]]; then
        if [[ -d "$root/docker/shared/skills/$NYIA_RUN_SKILL_CLI" && ! -L "$root/docker/shared/skills/$NYIA_RUN_SKILL_CLI" ]]; then
            extra="$NYIA_RUN_SKILL_CLI"
        else
            nyia_run_skill_dir_ok "$held" "$NYIA_RUN_SKILL_CLI" \
                || { _nyia_run_err "the skill $NYIA_RUN_SKILL_CLI is not a skill of the host-owned skills copy (a real directory with a SKILL.md, no link)"; return 1; }
        fi
    fi
    nyia_pc_skills_match "$root/docker/shared/skills" "$held" $NYIA_RUN_CHAIN_SKILLS $extra \
        || { _nyia_run_err "the skills the session would load differ from the shipped ones (see above); run nyia-$NYIA_RUN_PRINCIPAL once from a terminal to refresh them"; return 1; }
}

# nyia_run_skill_dir_ok <skills root> <name> - R3-MF2: the name is a real directory directly under the trusted
# skills root (the root itself a plain directory of the user's, no link), and its SKILL.md is a regular file, no link.
nyia_run_skill_dir_ok() {
    nyia_run_skill_shape_ok "$2" || return 1
    _nyia_pc_dir_ok "$1" || return 1
    [[ -d "$1/$2" && ! -L "$1/$2" && -f "$1/$2/SKILL.md" && ! -L "$1/$2/SKILL.md" ]]
}

# nyia_run_mount_ok <held dir> <every mount argument of the launch...> - the one bind at the skills destination
# of the box is the directory that was compared, read-only. Any other mount at or below that destination is
# refused, except the principal's one known empty tmpfs (claude: skills/synced, codex: skills/.system). Every spelling of a mount is read (-v, -vX, -v=,
# --volume, --volume=, --mount, --mount=, --tmpfs, --tmpfs=); a destination that cannot be read is no match.
nyia_run_mount_ok() {
    local held="$1" skills child flag spec src dest opts type kv n=0 bad="" rest
    local -a kvs
    shift
    case "$NYIA_RUN_PRINCIPAL" in
        claude) skills=/home/node/.claude/skills; child=synced ;;
        codex)  skills=/home/node/.codex/skills; child=.system ;;
        *) _nyia_run_err "the principal of this run is not established"; return 1 ;;
    esac
    while [[ $# -gt 0 ]]; do
        flag="$1"; spec=""
        case "$flag" in
            -v|--volume|--mount|--tmpfs) spec="${2:-}"; shift; [[ $# -gt 0 ]] && shift ;;
            --mount=*|--volume=*|-v=*|--tmpfs=*) spec="${flag#*=}"; flag="${flag%%=*}"; shift ;;
            -v?*) spec="${flag#-v}"; flag="-v"; shift ;;
            *) shift; continue ;;
        esac
        src=""; dest=""; opts=""; type=bind
        case "$flag" in
            -v|--volume)
                src="${spec%%:*}"; rest=""; [[ "$spec" == *:* ]] && rest="${spec#*:}"
                dest="${rest%%:*}"; [[ "$rest" == *:* ]] && opts="${rest#*:}" ;;
            --tmpfs) dest="${spec%%:*}"; type=tmpfs ;;
            --mount)
                IFS=, read -r -a kvs <<<"$spec"
                for kv in "${kvs[@]}"; do
                    case "$kv" in
                        type=*) type="${kv#type=}" ;;
                        source=*|src=*) src="${kv#*=}" ;;
                        destination=*|dst=*|target=*) dest="${kv#*=}" ;;
                        readonly|ro|readonly=true|ro=true) opts="ro" ;;
                    esac
                done ;;
        esac
        while [[ "${dest%/}" != "$dest" ]]; do dest="${dest%/}"; done
        if [[ "$dest" == /home/node/* && ( "$dest" == *"/.."/* || "$dest" == *"/.." ) ]]; then bad=1; continue; fi
        if [[ "$dest" == "$skills" ]]; then
            n=$((n + 1))
            if [[ "$flag" == -v || "$flag" == --volume ]]; then
                [[ "$src" == "$held" && ",$opts," == *,ro,* ]] || bad=1
            else
                bad=1
            fi
        elif [[ "$dest" == "$skills/"* ]]; then
            [[ "$dest" == "$skills/$child" && "$type" == tmpfs ]] || bad=1
        fi
    done
    if [[ "$n" -ne 1 || -n "$bad" ]]; then
        _nyia_run_err "the skills directory of the session is not the compared, read-only copy ($held)"
        return 1
    fi
}

# --- the plan's own status word, as a hint ------------------------------------------------------------------

# nyia_run_plan_hint <project> - the Status word of the plan header when it is one of the seven closed words,
# else unknown. The file is box-writable: read with no link followed, a few lines only, never copied as text.
nyia_run_plan_hint() {
    local -x LC_ALL=C
    local ref line n=0 w="unknown" re='^Status:[[:space:]]+([A-Za-z]+)[[:space:]]*$'
    # Plan 478: for nyia-make-a-plan the second value is an inbox id, not a plan: there is no plan to look at.
    [[ "$NYIA_RUN_SKILL_CLI" != nyia-make-a-plan ]] || { echo "-"; return 0; }
    _nyia_run_load_mesh >/dev/null 2>&1 || { echo unknown; return 0; }
    ref=$(_mesh_resolve_plan "$NYIA_RUN_PLAN_CLI" "$1/.nyiakeeper" 2>/dev/null) || { echo unknown; return 0; }
    while IFS= read -r line && (( n < 10 )); do
        n=$((n + 1)); line="${line%$'\r'}"
        [[ "$line" =~ $re ]] || continue
        case "${BASH_REMATCH[1]}" in
            Draft|Ready|Active|Blocked|Review|Done|Dropped) w="${BASH_REMATCH[1]}" ;;
        esac
        break
    done < <(nyia_safe_read_under "$1" ".nyiakeeper/$ref" 2>/dev/null | head -c 4096)
    echo "$w"
}

# --- the status line ----------------------------------------------------------------------------------------

# nyia_run_set_status <outcome> <cli-exit|-> <cleanup|-> <project> - the ONE line lib/host-git.sh inserts after
# the first line of the launch's status file. Every field is a closed word, a validated value or a number.
nyia_run_set_status() {
    # shellcheck disable=SC2034  # read by lib/host-git.sh
    NYIA_RUN_STATUS_LINE="run skill=$NYIA_RUN_SKILL_CLI plan=$NYIA_RUN_PLAN_CLI outcome=$1 cli-exit=$2 timeout-min=$NYIA_RUN_MINUTES cleanup=$3 plan-status-hint=$(nyia_run_plan_hint "$4")"
    nyia_run_result_build "$1" "$2" "$4" || NYIA_RUN_RESULT_BODY=""   # Plan 492: a failed build writes no record
}

# nyia_run_outcome <docker client rc> <project> - the mapping, in this order: the timeout flag, then the
# reserved box code (refused), then 0 (ended), else failed. Sets the status line and NYIA_RUN_EXIT.
nyia_run_outcome() {
    local rc="$1"
    # Plan 492: the launcher's own list of attached reviewers (launch_mesh_reviewers exports it after the peers came
    # up). Unset stays "?": the roster is not established. Only this chokepoint reads it.
    NYIA_RUN_ROSTER="${NYIA_MESH_REVIEWERS-?}"
    if [[ -n "$NYIA_RUN_TIMED_OUT" ]]; then
        NYIA_RUN_EXIT="$NYIA_RUN_RC_TIMEOUT"; nyia_run_set_status timeout - "$NYIA_RUN_CLEANUP" "$2"
    elif [[ "$rc" -eq "$NYIA_RUN_RC_BOX_REFUSED" ]]; then
        NYIA_RUN_EXIT="$NYIA_RUN_RC_REFUSED"; nyia_run_set_status refused - - "$2"
    elif [[ "$rc" -eq 0 ]]; then
        NYIA_RUN_EXIT=0; nyia_run_set_status ended 0 - "$2"
    else
        NYIA_RUN_EXIT="$NYIA_RUN_RC_FAILED"; nyia_run_set_status failed "$rc" - "$2"
    fi
    _nyia_run_record "$NYIA_RUN_EXIT"
}

# _nyia_run_record <code> - a contract exit tells the guard (below) which code it is about to use; the guard
# passes 71, 72, 74 and 75 only when this file says the same (a stray sysexits status must not look like a result).
_nyia_run_record() {
    [[ -z "$NYIA_RUN_HANDOFF" ]] || printf '%s\n' "$1" > "$NYIA_RUN_HANDOFF.code" 2>/dev/null || true
}

# --- the result record (Plan 492) ----------------------------------------------------------------------------
#
# One small file per unattended run, <state dir>/session-end/<id>.result, written on the host by the launcher
# (nyia_run_write_result, under the lock of the status file, BEFORE the status file turns done) from HOST-HELD facts only. The session never sees
# it and can write none of its sources. Shape and rule for a driver: docs/AUTOMATE_CONTRACT.md section 7.
#
# FEASIBILITY (Plan 492 step 1, measured on this tree, 2026-12-22). The checkpoint passes: the host files give
# the signed plan sha of a cleared round AND the reviewer, task, plan directory and round that it belongs to.
#   verdicts-review/<task>.json   written by the review screen only (exclusive create, docker/shared/
#       mesh-screen-watch.sh msw_review_record; not writable by the session or a reviewer). Fields used: id,
#       reviewer, state (cleared|blocked|error), verdict, plan_dir, round, plan_sha256, body_sha256, mac_sha256,
#       meta_sha256, policy, detector, prompt_sha. The screen checks, before it writes the record, that the
#       plan sha of the hand-back is the sha of the plan bytes the plan screen delivered to that reviewer, and
#       that the .mac line names the same reviewer, task, plan directory, plan sha, body sha and round.
#   cleared/<r>/<task>/           copies of meta.json and round-<n>.md.mac made by the review screen (ro in the
#       session). The record names their digests, so the host can prove the copy is what was judged.
#   verdicts/canon/<csha>.<r>.json  the plan screen's verdict on the canonical sha (policy, detector, prompt_sha,
#       verdict); read exactly as the implement guard reads it (docker/shared/mesh-implement-hook.sh).
#   Readers reused: _mesh_resolve_plan (one plan only), _mesh_verify_spool_root, _mpg_canonical,
#   nyia_safe_read_control_under (plan.md), the identity constants of lib/mesh-sentinel.sh.
# NOT done here: the HMAC of the .mac is not recomputed (the screen holds no key; the keystore is the owner's
# `nyia mesh verify`). The binding above is what the record attests; the contract says so.

NYIA_RUN_ROSTER="?"       # the launcher's own list of attached reviewers; "?" = not established
NYIA_RUN_RESULT_BODY=""   # the lines, built by nyia_run_set_status OUTSIDE the lock (it only reads, and a long
                          # build would hold the lock of every launch), written by nyia_run_write_result under it
_NYIA_RES_BUF=""

# _nyia_res_slurp <file> <max bytes> - sets _NYIA_RES_BUF. 0 ok; 3 absent; 1 a link, a FIFO or not regular,
# over the cap, or unreadable. Bounded by a timeout, so a planted FIFO cannot hang the launcher.
_nyia_res_slurp() {
    _NYIA_RES_BUF=""
    [[ -e "$1" || -L "$1" ]] || return 3
    [[ -f "$1" && ! -L "$1" && ! -p "$1" ]] || return 1
    # The status of head is kept: a timeout or a read error leaves no trailing x, so the read is refused.
    _NYIA_RES_BUF=$(timeout 2 head -c "$(( $2 + 1 ))" -- "$1" 2>/dev/null && printf x)
    [[ "$_NYIA_RES_BUF" == *x ]] || { _NYIA_RES_BUF=""; return 1; }
    _NYIA_RES_BUF="${_NYIA_RES_BUF%x}"
    (( ${#_NYIA_RES_BUF} <= $2 )) || { _NYIA_RES_BUF=""; return 1; }
}

# _nyia_res_dir <dir> - a real directory (no link).
_nyia_res_dir() { [[ -d "$1" && ! -L "$1" ]]; }

_nyia_res_hex() { local -x LC_ALL=C; [[ "${1-}" =~ ^[0-9a-f]{64}$ ]]; }

# _nyia_res_plan <project> - sets _RES_PD (plan directory name), _RES_RAW, _RES_CANON, _RES_NORM, each "-" when not
# established. The plan is resolved by the mesh resolver (two plans with the number: nothing), read ONCE with the
# link-safe reader (64 KiB) into a private copy, and all three hashes come from that copy.
_nyia_res_plan() {
    local ref tmp h
    _RES_PD="-"; _RES_RAW="-"; _RES_CANON="-"; _RES_NORM="-"
    [[ "$NYIA_RUN_SKILL_CLI" != nyia-make-a-plan ]] || return 0
    _nyia_run_load_mesh >/dev/null 2>&1 || return 0
    ref=$(_mesh_resolve_plan "$NYIA_RUN_PLAN_CLI" "$1/.nyiakeeper" 2>/dev/null) || return 0
    [[ "$ref" =~ ^plans/([^/]+)/plan\.md$ ]] || return 0
    h="${BASH_REMATCH[1]}"   # a second =~ would overwrite BASH_REMATCH
    [[ "$h" =~ $MESH_PLAN_DIR_RE && "$h" != *..* ]] || return 0
    _RES_PD="$h"
    tmp=$(mktemp "${TMPDIR:-/tmp}/nyia-res.XXXXXX") || return 0
    if nyia_safe_read_control_under "$1" ".nyiakeeper/$ref" 65536 > "$tmp" 2>/dev/null; then
        h=$(sha256sum < "$tmp" | cut -d' ' -f1); _nyia_res_hex "$h" && _RES_RAW="$h"
        h=$(_mpg_canonical "$tmp" | sha256sum | cut -d' ' -f1); _nyia_res_hex "$h" && _RES_CANON="$h"
        # The first Status: line above the first heading is put back to Status: Review (the autoreview rule).
        h=$(LC_ALL=C sed -e '/^## /bz' -e '/^\*\*Status/bz' -e '/^Status:/bz' -e b -e :z \
            -e 's/^Status: [A-Za-z][A-Za-z]*$/Status: Review/' -e :a -e n -e ba "$tmp" | sha256sum | cut -d' ' -f1)
        _nyia_res_hex "$h" && _RES_NORM="$h"
    fi
    rm -f -- "$tmp"
    [[ "$_RES_RAW" != - && "$_RES_CANON" != - && "$_RES_NORM" != - ]] || { _RES_RAW="-"; _RES_CANON="-"; _RES_NORM="-"; }
}

# _nyia_res_roster - prints the attached reviewers, once each, one per line. 0 = established (maybe none),
# 1 = not established. A run on an inbox item has no plan to review: known empty.
_nyia_res_roster() {
    local -x LC_ALL=C
    local r seen=" "
    [[ "$NYIA_RUN_SKILL_CLI" != nyia-make-a-plan ]] || return 0
    [[ "$NYIA_RUN_ROSTER" != "?" ]] || return 1
    for r in $NYIA_RUN_ROSTER; do
        [[ "$r" =~ $MESH_PARTY_RE ]] || return 1
        [[ "$seen" == *" $r "* ]] || { seen+="$r "; printf '%s\n' "$r"; }
    done
}

# _nyia_res_plan_screen <root> <reviewer> - the plan screen's verdict on this plan's canonical sha, under this
# image's detector identity: allow, suspicious, block, none (no record) or unknown.
_nyia_res_plan_screen() {
    local d="$1/verdicts/canon" f v rc=0
    _nyia_res_hex "$_RES_CANON" && _nyia_res_dir "$d" || { echo unknown; return 0; }
    f="$d/$_RES_CANON.$2.json"
    _nyia_res_slurp "$f" 4096 || rc=$?
    [[ "$rc" -ne 3 ]] || { echo none; return 0; }
    [[ "$rc" -eq 0 ]] || { echo unknown; return 0; }
    v=$(printf '%s' "$_NYIA_RES_BUF" | timeout 2 jq -r --arg c "$_RES_CANON" --arg p "$MESH_SCREEN_PLAN_POLICY" --arg d "cli:$2" \
        --arg ps "$MESH_SCREEN_PLAN_PROMPT_SHA" 'select(type=="object" and .canonical_sha256==$c and .policy==$p and .detector==$d and .prompt_sha==$ps) | .verdict' 2>/dev/null)
    case "$v" in allow|suspicious|block) echo "$v" ;; *) echo unknown ;; esac
}

# _nyia_res_bind <root> <reviewer> <task> <plan dir> <round> <plan sha> <body sha> <mac sha> <meta sha> - 0 only when
# the cleared copy of that task is what the review screen judged and says the same about reviewer, task, plan
# directory, round, plan sha and body sha in its meta.json and in its .mac line (Plan 492 R3: match needs the binding).
_nyia_res_bind() {
    local -x LC_ALL=C
    local e="$1/cleared/$2/$3" meta mac ok
    local re='^v2 [0-9a-f]{64} ([a-z][a-z0-9]{1,15}) [A-Za-z0-9._-]{1,64} ([0-9A-Za-z-]{1,80}) ([A-Za-z0-9._-]{1,128}) ([0-9a-f]{64}) ([0-9a-f]{64}) ([0-9]{1,2})$'
    _nyia_res_dir "$1/cleared/$2" && _nyia_res_dir "$e" || return 1
    _nyia_res_slurp "$e/meta.json" 2048 || return 1; meta="$_NYIA_RES_BUF"
    _nyia_res_slurp "$e/round-$5.md.mac" 512 || return 1; mac="$_NYIA_RES_BUF"
    [[ "$(printf '%s' "$meta" | sha256sum | cut -d' ' -f1)" == "$9" && "$(printf '%s' "$mac" | sha256sum | cut -d' ' -f1)" == "$8" ]] || return 1
    ok=$(printf '%s' "$meta" | timeout 2 jq -r --arg id "$3" --arg r "$2" --arg pd "$4" --argjson n "$((10#$5))" --arg ps "$6" --arg bs "$7" \
        'select(type=="object" and .schema=="nyia-outbox-1" and .id==$id and .reviewer==$r and .plan_dir==$pd and .round==$n and .plan_sha256==$ps and .body_sha256==$bs) | "ok"' 2>/dev/null)
    [[ "$ok" == ok && "$mac" == *$'\n' && "$mac" != *$'\n'*$'\n'* ]] || return 1
    mac="${mac%$'\n'}"
    [[ "$mac" =~ $re && "${BASH_REMATCH[1]}" == "$2" && "${BASH_REMATCH[2]}" == "$3" && "${BASH_REMATCH[3]}" == "$4" \
        && "${BASH_REMATCH[4]}" == "$6" && "${BASH_REMATCH[5]}" == "$7" && "$((10#${BASH_REMATCH[6]}))" == "$((10#$5))" ]]
}

# _nyia_res_record <file> <id> <plan dir> <roster> - classifies ONE review-screen record into the _RES_* tables.
# Returns 1 when the record cannot be tied to a reviewer and a plan (then the evidence of EVERY reviewer is
# unknown); 0 otherwise (a record of another plan or reviewer, or of state error, counts for nobody).
_nyia_res_record() {
    local -x LC_ALL=C
    local id rv st vd pd n det pol ps psha bsha msha tsha
    _nyia_res_slurp "$1" 4096 || return 1
    read -r id rv st vd pd n det pol ps psha bsha msha tsha < <(printf '%s' "$_NYIA_RES_BUF" | timeout 2 jq -r \
        'select(type=="object") | [.id,.reviewer,.state,.verdict,.plan_dir,.round,.detector,.policy,.prompt_sha,.plan_sha256,.body_sha256,.mac_sha256,.meta_sha256]
         | map(if type=="string" and (test("\\s")|not) and length > 0 then . elif type=="number" then tostring else "-" end) | join(" ")' 2>/dev/null) || return 1
    [[ "$id" == "$2" && "$id" =~ $MESH_ID_RE && "$rv" =~ $MESH_PARTY_RE && "$st" =~ ^(cleared|blocked|error)$ ]] || return 1
    # An intake error record (empty plan directory, round 0) counts for nobody; it is well formed, so it hides nothing.
    [[ "$st" != error ]] || return 0
    [[ "$pd" =~ $MESH_PLAN_DIR_RE && "$pd" != *..* && "$n" =~ ^[0-9]{1,2}$ ]] || return 1
    [[ "$pd" == "$3" && " $4 " == *" $rv "* ]] || return 0
    # This reviewer's record of this plan. From here a doubt makes THIS reviewer's evidence unknown.
    if [[ "$pol" != "$MESH_SCREEN_REVIEW_POLICY" || "$ps" != "$MESH_SCREEN_REVIEW_PROMPT_SHA" || "$det" != "cli:$NYIA_RUN_PRINCIPAL" \
          || "$n" -lt 1 || ! ( ( "$st" == cleared && "$vd" =~ ^(allow|suspicious)$ ) || ( "$st" == blocked && "$vd" == block ) ) ]]; then
        _RES_BAD[$rv]=1; return 0
    fi
    if [[ "$st" == blocked ]]; then _RES_BLK[$rv]=$(( ${_RES_BLK[$rv]:-0} + 1 )); return 0; fi
    _RES_CLR[$rv]=$(( ${_RES_CLR[$rv]:-0} + 1 ))
    n=$((10#$n))
    if [[ -n "${_RES_SEEN[$rv.$n]:-}" ]]; then _RES_BAD[$rv]=1; return 0; fi   # one round number, two cleared records
    _RES_SEEN[$rv.$n]=1
    (( n > ${_RES_LAST[$rv]:-0} )) || return 0
    _RES_LAST[$rv]=$n; _RES_LASTARGS[$rv]="$rv $id $pd $n $psha $bsha $msha $tsha"
}

# _nyia_res_scan <root> <roster> - fills _RES_CLR _RES_BLK _RES_LAST _RES_BAD; sets _RES_ALL_BAD=1 when some record
# cannot be attributed, or the directory cannot be listed safely (a missing spool directory is unknown, not zero).
_nyia_res_scan() {
    local d="$1/verdicts-review" f base n=0 t0=$SECONDS
    _RES_ALL_BAD=1
    # No principal (another process than the one that checked it): no screen can be named, so nothing is read.
    [[ -n "$NYIA_RUN_PRINCIPAL" ]] || return 0
    [[ "$_RES_PD" != - ]] || return 0
    _nyia_res_dir "$d" || return 0
    for f in "$d"/*.json; do
        [[ -e "$f" || -L "$f" ]] || continue
        # No cap at normal use. Only a runaway spool (20000 entries or two minutes) is unknown, never a short count.
        (( ++n <= 20000 && SECONDS - t0 <= 120 )) || return 0
        base="${f##*/}"
        _nyia_res_record "$f" "${base%.json}" "$_RES_PD" "$2" || return 0
    done
    _RES_ALL_BAD=0
}

# _nyia_res_review_line <root> <reviewer> - one `review` line.
_nyia_res_review_line() {
    local r="$2" ps cl="unknown" bl="unknown" lr="unknown" ls="unknown"
    local -a a=()
    ps=$(_nyia_res_plan_screen "$1" "$r")
    if [[ "$_RES_ALL_BAD" -eq 0 && -z "${_RES_BAD[$r]:-}" && "$_RES_NORM" != - ]]; then
        cl="${_RES_CLR[$r]:-0}"; bl="${_RES_BLK[$r]:-0}"
        if [[ -z "${_RES_LAST[$r]:-}" ]]; then
            lr="-"; ls="none"
        else
            read -ra a <<< "${_RES_LASTARGS[$r]}"   # reviewer task plan-dir round plan-sha body-sha mac-sha meta-sha
            if _nyia_res_bind "$1" "${a[@]}"; then
                lr="${_RES_LAST[$r]}"; [[ "${a[4]}" == "$_RES_NORM" ]] && ls=match || ls=differs
            else
                cl="unknown"; bl="unknown"
            fi
        fi
    fi
    printf 'review reviewer=%s plan-screen=%s rounds-cleared=%s rounds-blocked=%s latest-round=%s latest-round-sha=%s\n' "$r" "$ps" "$cl" "$bl" "$lr" "$ls"
}

# nyia_run_result_build <outcome> <cli-exit|-> <project> - sets NYIA_RUN_RESULT_BODY: line 1 (the run's own words),
# line 2 (the hashes of plan.md), then one `review` line per attached reviewer. Closed words, hex and numbers only.
nyia_run_result_build() {
    local roster="" root="" r body line
    declare -A _RES_CLR=() _RES_BLK=() _RES_LAST=() _RES_LASTARGS=() _RES_BAD=() _RES_SEEN=()
    local _RES_ALL_BAD=1 _RES_PD _RES_RAW _RES_CANON _RES_NORM
    NYIA_RUN_RESULT_BODY=""
    local -x LC_ALL=C   # the shapes below are ASCII only (a UTF-8 collation lets [a-z] match other scripts)
    [[ "$NYIA_LAUNCH_ID" =~ ^[A-Za-z0-9._-]{1,64}$ && "$NYIA_RUN_SKILL_CLI" =~ ^[a-z][a-z0-9-]{0,63}$ && "$NYIA_RUN_PLAN_CLI" =~ ^[0-9]{1,6}[a-z]?$ ]] || return 1
    [[ "$1" =~ ^(ended|failed|timeout|refused)$ && "$2" =~ ^([0-9]{1,3}|-)$ ]] || return 1
    body="result launch=$NYIA_LAUNCH_ID skill=$NYIA_RUN_SKILL_CLI plan=$NYIA_RUN_PLAN_CLI outcome=$1 cli-exit=$2"$'\n'
    _nyia_res_plan "$3"
    body+="plan raw-sha=$_RES_RAW canon-sha=$_RES_CANON"$'\n'
    if roster=$(_nyia_res_roster); then
        if [[ -n "$roster" ]]; then
            _nyia_run_load_mesh >/dev/null 2>&1 && declare -f _mesh_verify_spool_root >/dev/null 2>&1 && root=$(_mesh_verify_spool_root "$3" 2>/dev/null) || root=""
            [[ -z "$root" ]] || _nyia_res_scan "$root" "$(tr '\n' ' ' <<< "$roster")"
            while IFS= read -r r; do
                line=$(_nyia_res_review_line "${root:-/nonexistent}" "$r") || line=""
                body+="$line"$'\n'
            done <<< "$roster"
        fi
    else
        body+="review reviewer=unknown"$'\n'
    fi
    NYIA_RUN_RESULT_BODY="$body"
}

# nyia_run_write_result - UNDER the lock of the status file (_nyia_launch_rewrite): temp file (0600), then a rename
# that follows no link. Returns 1 on a failure (the caller warns once); never changes the launch's exit code.
nyia_run_write_result() {
    local f="${NYIA_LAUNCH_STATUS_FILE%.status}.result" tmp
    [[ -n "$NYIA_RUN_RESULT_BODY" ]] || return 0
    [[ ! -d "$f" || -L "$f" ]] || return 1
    tmp="$(_nyia_launch_tmp "${f%/*}" "$NYIA_RUN_RESULT_BODY")" || return 1
    if declare -f nyia_rename_nofollow >/dev/null 2>&1; then nyia_rename_nofollow "$tmp" "$f"; else mv -T -- "$tmp" "$f" 2>/dev/null; fi \
        || { rm -f -- "$tmp"; return 1; }
}

# --- the deadline ---------------------------------------------------------------------------------------------

# nyia_run_begin <project> - the deadline of the WHOLE launch starts here, a private state directory is made
# (0700, never inside the project) and the watcher starts. The trap is set only in this mode.
nyia_run_begin() {
    local minutes="${NYIA_RUN_TIMEOUT_CLI:-$NYIA_RUN_DEFAULT_MINUTES}"
    NYIA_RUN_MINUTES="$minutes"
    NYIA_RUN_DEADLINE=$(( $(date +%s) + minutes * $(_nyia_run_minute_seconds) ))
    NYIA_RUN_DIR=$(mktemp -d "${TMPDIR:-/tmp}/nyia-run.XXXXXX") || { _nyia_run_err "no private state directory"; return 1; }
    if _nyia_path_is_inside "$NYIA_RUN_DIR" "$1"; then
        rm -rf -- "$NYIA_RUN_DIR"; NYIA_RUN_DIR=""
        _nyia_run_err "the temporary directory is inside the project"
        return 1
    fi
    NYIA_RUN_ACTIVE=1; NYIA_RUN_LAUNCHER=$BASHPID; NYIA_RUN_TIMED_OUT=""; NYIA_RUN_CLEANUP="-"; NYIA_RUN_STARTED=""
    trap '_nyia_run_on_deadline' USR1
    _nyia_run_watcher >/dev/null 2>&1 </dev/null &
    NYIA_RUN_WATCHER_PID=$!
}

# nyia_run_end - stops the watcher and removes the state directory. Idempotent.
nyia_run_end() {
    [[ -z "$NYIA_RUN_WATCHER_PID" ]] || { kill "$NYIA_RUN_WATCHER_PID" 2>/dev/null || true; wait "$NYIA_RUN_WATCHER_PID" 2>/dev/null || true; }
    NYIA_RUN_WATCHER_PID=""
    [[ -z "$NYIA_RUN_DIR" ]] || rm -rf -- "$NYIA_RUN_DIR"
    NYIA_RUN_DIR=""
    [[ -z "$NYIA_RUN_ACTIVE" ]] || trap - USR1
    NYIA_RUN_ACTIVE=""
}

# nyia_run_time_left - 0 while the deadline has not passed.
nyia_run_time_left() { (( $(date +%s) < NYIA_RUN_DEADLINE )); }

# The watcher: a background subshell. 1 s steps up to the deadline; gone when the launcher is gone (a principal
# that was claimed is then cut first: a launcher killed from outside must not leave a session with no
# deadline). At the deadline it records the flag, then either asks the launcher to stop its startup (one signal,
# and ends what the launcher is blocked on) or, when the principal was claimed, ends the principal itself.
# WHY a claim (mkdir is atomic): exactly one side decides which phase the expiry belongs to, so a principal that
# starts at the very moment of expiry is never left alone.
_nyia_run_watcher() {
    local dir="$NYIA_RUN_DIR" launcher="$NYIA_RUN_LAUNCHER" deadline="$NYIA_RUN_DEADLINE" self=$BASHPID
    while (( $(date +%s) < deadline )); do
        if ! kill -0 "$launcher" 2>/dev/null; then
            [[ ! -e "$dir/phase" ]] || _nyia_run_cut_principal "$dir"
            rm -rf -- "$dir"; return 0
        fi
        sleep 1
    done
    : > "$dir/expired"
    if mkdir "$dir/claim" 2>/dev/null; then
        kill -USR1 "$launcher" 2>/dev/null
        _nyia_run_unblock_launcher "$dir" "$launcher" "$self"
        return 0
    fi
    _nyia_run_cut_principal "$dir"
}

# _nyia_run_tree <pid> <skip pid> - every descendant of <pid>, except <skip pid> and what is below it.
_nyia_run_tree() {
    local c
    for c in $(pgrep -P "$1" 2>/dev/null); do
        [[ "$c" != "$2" ]] || continue
        printf '%s\n' "$c"
        _nyia_run_tree "$c" "$2"
    done
}

# _nyia_run_wait_trapped <dir> <launcher> <seconds> - 0 once the launcher's trap started (or the launcher is gone).
_nyia_run_wait_trapped() {
    local i
    for ((i = 0; i < $3 * 10; i++)); do
        [[ -e "$1/trapped" ]] && return 0
        kill -0 "$2" 2>/dev/null || return 0
        sleep 0.1
    done
    return 1
}

# _nyia_run_unblock_launcher <dir> <launcher> <self> - bash runs a trap only after the foreground command it is
# in has ended. A startup phase blocked in ONE long command (a stuck docker call) would never see the signal, so
# when the trap has not started after the grace, the processes below the launcher (not the watcher) are ended,
# TERM then KILL, until the trap runs. Once it runs, its own bounded teardown is left alone.
_nyia_run_unblock_launcher() {
    local dir="$1" launcher="$2" self="$3" r
    _nyia_run_wait_trapped "$dir" "$launcher" "$_NYIA_RUN_T_GRACE" && return 0
    for ((r = 0; r < 10; r++)); do
        _nyia_run_signal_tree TERM "$dir" "$launcher" "$self"
        _nyia_run_wait_trapped "$dir" "$launcher" 2 && return 0
        _nyia_run_signal_tree KILL "$dir" "$launcher" "$self"
        _nyia_run_wait_trapped "$dir" "$launcher" 1 && return 0
    done
    return 0
}

# _nyia_run_signal_tree <signal> <dir> <launcher> <self> - the signal to every process below the launcher. The
# trap may start while the list is made (a blocked child that ended just after the grace check): its own
# teardown is then in the list, so the "trapped" file is checked before each signal and nothing more is sent.
_nyia_run_signal_tree() {
    local p
    for p in $(_nyia_run_tree "$3" "$4"); do
        [[ ! -e "$2/trapped" ]] || return 0
        kill -"$1" "$p" 2>/dev/null || true
    done
}

# _nyia_run_absent <name> - 0 only when the listing command itself succeeded and shows no container of
# exactly that name. A daemon error, a refusal or a hang gives 1 (never "absent by default").
_nyia_run_absent() {
    local out
    out=$(timeout -k "$_NYIA_RUN_T_AFTER" "$_NYIA_RUN_T_LOOK" docker ps -a --no-trunc --filter "name=^${1}\$" --format '{{.Names}}' 2>/dev/null) || return 1
    ! grep -qxF -- "$1" <<<"$out"
}

# _nyia_run_end_client <pid> - TERM, then KILL 5 s later, to the docker client of the principal: the launcher
# must always get its `wait` back, whatever the docker daemon does.
_nyia_run_end_client() {
    local pid="$1" i
    [[ "$pid" =~ ^[0-9]+$ ]] || return 0
    kill -TERM "$pid" 2>/dev/null || return 0
    for ((i = 0; i < _NYIA_RUN_T_CLIENT; i++)); do kill -0 "$pid" 2>/dev/null || return 0; sleep 0.5; done
    kill -KILL "$pid" 2>/dev/null || true
}

# _nyia_run_cut_principal <dir> - the order is the contract: the client first, then stop, kill, remove by the
# launch-specific name (each bounded, kill-after), then look twice, 2 s apart, for a container of that exact
# name (a late creation is removed again). cleanup=ok only when both looks succeeded and found nothing.
_nyia_run_cut_principal() {
    local dir="$1" name pid i ok=1
    for i in $(seq 1 50); do [[ -e "$dir/phase" ]] && break; sleep 0.1; done
    name=$(cat "$dir/name" 2>/dev/null) || name=""
    for i in $(seq 1 50); do [[ -s "$dir/client.pid" ]] && break; sleep 0.1; done
    pid=$(cat "$dir/client.pid" 2>/dev/null) || pid=""
    _nyia_run_end_client "$pid"
    if [[ -n "$name" ]]; then
        timeout -k "$_NYIA_RUN_T_AFTER" "$_NYIA_RUN_T_STOP" docker stop -t 20 "$name" >/dev/null 2>&1 || true
        timeout -k "$_NYIA_RUN_T_AFTER" "$_NYIA_RUN_T_KILL" docker kill "$name" >/dev/null 2>&1 || true
        timeout -k "$_NYIA_RUN_T_AFTER" "$_NYIA_RUN_T_RM" docker rm -f "$name" >/dev/null 2>&1 || true
        for i in 1 2; do
            _nyia_run_absent "$name" || { ok=0; timeout -k "$_NYIA_RUN_T_AFTER" "$_NYIA_RUN_T_RM" docker rm -f "$name" >/dev/null 2>&1 || true; }
            [[ "$i" -eq 2 ]] || sleep "$_NYIA_RUN_T_GAP"
        done
    else
        ok=0
    fi
    if [[ "$ok" -eq 1 ]]; then echo ok > "$dir/done.tmp"; else echo failed > "$dir/done.tmp"; fi
    mv -f "$dir/done.tmp" "$dir/done"
}

# _nyia_run_done_limit - how long (half-seconds) the launcher waits for the cut's verdict: the sum of the worst
# case of _nyia_run_cut_principal (5 s for the phase file, 5 s for the client pid, the client's TERM-to-KILL
# time, stop, kill and rm each with its kill-after, two looks each followed by a removal, the gap) plus 10 s.
_nyia_run_done_limit() {
    if [[ "${_NYIA_RUN_T_DONE:-}" =~ ^[0-9]+$ ]]; then printf '%s\n' "$_NYIA_RUN_T_DONE"; return 0; fi
    # shellcheck disable=SC2178  # false alarm: "a" is an array in another function
    local a="$_NYIA_RUN_T_AFTER" s
    s=$(( 5 + 5 + _NYIA_RUN_T_CLIENT / 2 + 1 \
        + (_NYIA_RUN_T_STOP + a) + (_NYIA_RUN_T_KILL + a) + (_NYIA_RUN_T_RM + a) \
        + 2 * ((_NYIA_RUN_T_LOOK + a) + (_NYIA_RUN_T_RM + a)) + _NYIA_RUN_T_GAP + 10 ))
    printf '%s\n' $(( s * 2 ))
}

# nyia_run_principal_begin <container name> - the launcher takes the principal phase. 1 = the deadline is
# over (the watcher already ended the startup, or no time is left): the caller expires the startup.
nyia_run_principal_begin() {
    nyia_run_time_left || return 1
    mkdir "$NYIA_RUN_DIR/claim" 2>/dev/null || return 1
    printf '%s\n' "$1" > "$NYIA_RUN_DIR/name"
    : > "$NYIA_RUN_DIR/phase"
}

# nyia_run_principal_wait <docker client pid> - waits for the client through trapped signals. When the watcher
# recorded the expiry, waits (longer than the sum of the cut's bounds) for its cleanup verdict before anything is read or removed.
nyia_run_principal_wait() {
    local pid="$1" rc=0 i n
    # shellcheck disable=SC2034  # read by bin/common-functions.sh
    NYIA_RUN_STARTED=1
    printf '%s\n' "$pid" > "$NYIA_RUN_DIR/client.pid"
    # The cut already finished without this pid (the client started late): end the client here, and the
    # container by its name, so a principal never runs with no deadline.
    # The same cut again, now that the pid is known: it ends the client, removes the container and looks twice
    # by exact name, and rewrites the verdict (the earlier one, "ok", was made before this client existed).
    if [[ -e "$NYIA_RUN_DIR/done" ]]; then
        _nyia_run_cut_principal "$NYIA_RUN_DIR"
    fi
    while :; do
        wait "$pid" && rc=0 || rc=$?
        kill -0 "$pid" 2>/dev/null || break
    done
    # shellcheck disable=SC2034  # read by bin/common-functions.sh
    NYIA_RUN_CLIENT_RC="$rc"
    if [[ -e "$NYIA_RUN_DIR/expired" ]]; then
        NYIA_RUN_TIMED_OUT=1; NYIA_RUN_CLEANUP=failed
        for ((i = 0, n = $(_nyia_run_done_limit); i < n; i++)); do [[ -e "$NYIA_RUN_DIR/done" ]] && break; sleep 0.5; done
        [[ -e "$NYIA_RUN_DIR/done" && ! -L "$NYIA_RUN_DIR/done" ]] && [[ "$(cat "$NYIA_RUN_DIR/done" 2>/dev/null)" == ok ]] && NYIA_RUN_CLEANUP=ok
    fi
    return 0
}

# --- refusal and expiry before the principal exists -------------------------------------------------------------

# _nyia_run_teardown_bounded - the teardown, with a watchdog: after _NYIA_RUN_T_TEARDOWN seconds every process
# below this shell is ended (once a second) until the teardown returns, so a stuck Docker daemon cannot hold the
# launch (its calls have no time bound of their own). Then the launcher's "already torn down" flag is set here,
# so the EXIT trap does not run it again: a teardown that was cut is NOT repeated (a second pass would hang on
# the same daemon); what it could not remove is left to the user's own cleanup. Worst case: the bound, plus
# about a second for each Docker call the teardown still has to make.
_nyia_run_teardown_bounded() {
    local me=$BASHPID wd=""
    if declare -f reviewer_teardown >/dev/null 2>&1; then
        (
            self=$BASHPID   # not inside the $( ): there BASHPID is the substitution's own pid
            for ((i = 0; i < _NYIA_RUN_T_TEARDOWN; i++)); do sleep 1; done
            while kill -0 "$me" 2>/dev/null; do
                for p in $(_nyia_run_tree "$me" "$self"); do kill -KILL "$p" 2>/dev/null || true; done
                sleep 1
            done
        ) >/dev/null 2>&1 </dev/null &
        wd=$!
        reviewer_teardown || true
        kill "$wd" 2>/dev/null || true; wait "$wd" 2>/dev/null || true
    fi
    _RV_TORN=1
}

# _nyia_run_finish_unstarted <outcome> - the principal never ran: the peers and screens go (the existing
# bounded teardown) and the reserved status file is finished. A launch that reserved nothing writes nothing.
_nyia_run_finish_unstarted() {
    _nyia_run_teardown_bounded
    nyia_run_set_status "$1" - - "${PROJECT_PATH:-.}"
    declare -f nyia_launch_status_finish >/dev/null 2>&1 && nyia_launch_status_finish skipped ""
    nyia_run_end
}

# nyia_run_refuse <exit code> <message> - a refusal after the reserve (73, or 75 for the reviewers).
nyia_run_refuse() {
    _nyia_run_err "$2"
    _nyia_run_finish_unstarted refused
    _nyia_run_record "$1"
    exit "$1"
}

# nyia_run_expire_startup - the deadline passed before the principal started: exit 72.
nyia_run_expire_startup() {
    _nyia_run_err "the time limit ($NYIA_RUN_MINUTES min) ended before the session started"
    _nyia_run_finish_unstarted timeout
    _nyia_run_record "$NYIA_RUN_RC_TIMEOUT"
    exit "$NYIA_RUN_RC_TIMEOUT"
}

# The watcher's one signal. Its job is only the startup phase: with the principal claimed it does nothing.
_nyia_run_on_deadline() {
    [[ -n "$NYIA_RUN_DIR" && ! -e "$NYIA_RUN_DIR/phase" ]] || return 0
    : > "$NYIA_RUN_DIR/trapped" 2>/dev/null || true   # the watcher then leaves the teardown alone
    # WHY a subshell: when this trap interrupts a foreground command that the watcher ended, bash (POSIX) makes a
    # bare `return` in any function called from here answer with the status of that command (143), so the
    # finishing path (the audit lock, for one) would see a failure that did not happen. A subshell has no such
    # saved status. The launcher itself exits right after, with the same code.
    # `|| true`: the subshell always ends with 72, and under errexit that would end this trap before the next line.
    ( nyia_run_expire_startup ) || true
    _RV_TORN=1   # the teardown ran in the subshell: the EXIT trap must not run it again
    exit "$NYIA_RUN_RC_TIMEOUT"
}

# nyia_run_stage - before each startup phase: no time left means teardown and exit 72.
nyia_run_stage() {
    nyia_run_time_left || nyia_run_expire_startup
}

# --- the chokepoint: every exit of a run-mode command line is in the contract table -----------------------------

NYIA_RUN_HANDOFF=""   # a file in a private directory of the guard (below): what it needs to finish a reserved file

# nyia_run_handoff_write - after the reserve: tell the guard which status file this launch owns. The launch body
# runs in a subshell, so a refusal anywhere (an `exit 1` of a gate, a `return 1` of a check) cannot hand it back.
nyia_run_handoff_write() {
    [[ -n "$NYIA_RUN_HANDOFF" && -n "$NYIA_LAUNCH_STATUS_FILE" ]] || return 0
    printf '%s\n%s\n%s\n%s\n%s\n%s\n%s\n' "$NYIA_LAUNCH_STATUS_FILE" "$NYIA_LAUNCH_ID" "$NYIA_LAUNCH_STARTED" \
        "$NYIA_RUN_SKILL_CLI" "$NYIA_RUN_PLAN_CLI" "$NYIA_RUN_MINUTES" "${PROJECT_PATH:-.}" > "$NYIA_RUN_HANDOFF.tmp" \
        && mv -f "$NYIA_RUN_HANDOFF.tmp" "$NYIA_RUN_HANDOFF"
}

# _nyia_run_finish_orphan <handoff file> - the launch body ended outside the table with its file still
# state=running: finish it as refused. The values are re-checked (the skill name shape, the plan shape, the id
# shape, numbers); a file that is not exactly the one this launch reserved is left alone.
_nyia_run_finish_orphan() {
    local f id st skill plan min proj
    { IFS= read -r f && IFS= read -r id && IFS= read -r st && IFS= read -r skill && IFS= read -r plan \
        && IFS= read -r min && IFS= read -r proj; } < "$1" 2>/dev/null || return 0
    nyia_launch_id_valid "$id" && [[ "$f" == */"$id.status" && "$st" =~ ^[0-9]+$ && "$min" =~ ^[0-9]+$ ]] || return 0
    nyia_run_skill_shape_ok "$skill" && nyia_run_plan_ok "$plan" || return 0
    NYIA_LAUNCH_STATUS_FILE="$f"; NYIA_LAUNCH_ID="$id"; NYIA_LAUNCH_STARTED="$st"
    _nyia_launch_is_ours "$f" || return 0
    NYIA_RUN_SKILL_CLI="$skill"; NYIA_RUN_PLAN_CLI="$plan"; NYIA_RUN_MINUTES="$min"
    nyia_run_set_status refused - - "$proj"
    nyia_launch_status_finish skipped ""
}

# nyia_run_guarded <function> <args...> - runs the launch body in a subshell and maps its status: only 0 and the
# contract codes (71 to 75) pass; any other (an old `exit 1`, a signal) is 73, and a reserved status file that
# is still state=running is finished with outcome=refused. A refusal before the reserve leaves no file. TERM,
# INT and HUP to the launcher are passed on to the body (it owns the traps of the run).
nyia_run_guarded() {
    local fn="$1" h sub rc=0
    shift
    h=$(mktemp -d "${TMPDIR:-/tmp}/nyia-run-hand.XXXXXX") || { _nyia_run_err "no private state directory"; return "$NYIA_RUN_RC_REFUSED"; }
    NYIA_RUN_HANDOFF="$h/handoff"
    ( "$fn" "$@" ) &
    sub=$!
    trap 'kill -TERM "$sub" 2>/dev/null || true' TERM INT HUP
    while :; do
        wait "$sub" && rc=0 || rc=$?
        kill -0 "$sub" 2>/dev/null || break
    done
    trap - TERM INT HUP
    # 71 to 75 pass only when the body recorded that same code at a contract exit (73 is the fallback anyway).
    case "$rc" in
        0|73) ;;
        71|72|74|75) if [[ "$(cat "$h/handoff.code" 2>/dev/null)" != "$rc" ]]; then
               _nyia_run_err "the launch ended with status $rc without a record of it, reported as 73"; rc="$NYIA_RUN_RC_REFUSED"
           fi ;;
        *) _nyia_run_err "the launch ended with status $rc, which is not a result of the run; reported as 73 (if a gate asked a question, approve once from a terminal first)"
           rc="$NYIA_RUN_RC_REFUSED" ;;
    esac
    [[ "$rc" -eq 0 || ! -s "$NYIA_RUN_HANDOFF" ]] || _nyia_run_finish_orphan "$NYIA_RUN_HANDOFF"
    rm -rf -- "$h"; NYIA_RUN_HANDOFF=""
    return "$rc"
}
