#!/usr/bin/env bash
# SPDX-License-Identifier: AGPL-3.0-or-later OR Proprietary
# Copyright (c) 2024 Nyia Keeper Contributors
#
# Plan 369a: the mesh spool OUTSIDE the project, split by role (HOST-ONLY: never shipped into an image).
#
# Every container of an autoreview session used to mount the whole project read-write, spool included,
# so any of them could read or write any spool file (A2: "the gate gates nothing"). The spool now lives
# in the Nyia home, one directory per project, and each container mounts ONLY the directories of its
# role, with the mode of its role. The guarantee comes from Docker mount modes, not from which program
# (shell, MCP, model) writes a file:
#
#   host: <nyia home>/mesh/<project hash>/      container: /nyia/mesh/<same relative path>
#
#   directory        session   sentinel   reviewer <r>
#   requests/        rw        ro         -
#   inbox/<r>/       -         rw         ro  (its own only)
#   acks/<r>/        -         ro         rw  (its own only)
#   verdicts/        ro        rw         ro
#   reviews/<r>/     ro        -          rw  (its own only)
#   log/<role>/      rw own    rw own     rw own
#
# Container paths mirror host paths and no destination is a prefix of another (no ro-inside-rw trap).

[[ -n "${_NYIA_REVIEWER_SPOOL_LOADED:-}" ]] && return 0
_NYIA_REVIEWER_SPOOL_LOADED=1

readonly SPOOL_CONTAINER_ROOT="/nyia/mesh"
readonly SPOOL_PARTY_RE='^[a-z][a-z0-9-]{0,31}$'

_spool_err() { printf 'ERROR: %s\n' "$*" >&2; }

# Owner uid and permission bits of a path, without following a symlink. GNU stat, then BSD stat.
_spool_owner_mode() {   # <path> -> "uid mode" (mode in octal, e.g. 700)
    stat -c '%u %a' "$1" 2>/dev/null || stat -f '%u %Lp' "$1" 2>/dev/null
}

# <nyia home>/mesh/<project hash>, from the same key as the project's data dir (get_project_hash).
# Prints the path; does not create anything. $1 project path.
reviewer_spool_root() {
    local project="$1" home key
    [[ -n "$project" && -d "$project" ]] || { _spool_err "spool: no project directory: ${project:-<empty>}"; return 1; }
    home="${NYIAKEEPER_HOME:-}"
    [[ -n "$home" ]] || { declare -f get_nyiakeeper_home >/dev/null 2>&1 && home=$(get_nyiakeeper_home 2>/dev/null); }
    [[ "$home" == /* ]] || { _spool_err "spool: the Nyia home is not an absolute path: ${home:-<unset>}"; return 1; }
    declare -f get_project_hash >/dev/null 2>&1 || { _spool_err "spool: get_project_hash is not loaded"; return 1; }
    key=$(get_project_hash "$project")
    [[ "$key" =~ ^[0-9a-f]{12}$ ]] || { _spool_err "spool: bad project key"; return 1; }
    printf '%s/mesh/%s' "${home%/}" "$key"
}

# Create ONE spool directory (and nothing above the spool root), then prove it is ours: a real
# directory, not a symlink, owned by this user, mode 0700. A directory Docker auto-created as root, or
# one a sudo run left behind, is refused by name rather than used. $1 path.
_spool_mkdir_owned() {
    local dir="$1" om
    [[ -L "$dir" ]] && { _spool_err "spool: $dir is a symlink - refusing"; return 1; }
    ( umask 0077; mkdir -p "$dir" ) 2>/dev/null || { _spool_err "spool: cannot create $dir"; return 1; }
    [[ -d "$dir" && ! -L "$dir" ]] || { _spool_err "spool: $dir is not a directory - refusing"; return 1; }
    chmod 0700 "$dir" 2>/dev/null || true
    om=$(_spool_owner_mode "$dir") || { _spool_err "spool: cannot stat $dir"; return 1; }
    [[ "$om" == "$(id -u) 700" ]] || { _spool_err "spool: $dir must be owned by you with mode 0700 (found: $om) - fix or remove it"; return 1; }
}

# Validate a reviewer list: names only (they become path components), no duplicates, at least one.
_spool_check_reviewers() {   # <reviewer>...
    local r seen=" "
    (( $# > 0 )) || { _spool_err "spool: no reviewer"; return 1; }
    for r in "$@"; do
        [[ "$r" =~ $SPOOL_PARTY_RE && "$r" != "session" && "$r" != "sentinel" ]] \
            || { _spool_err "spool: invalid reviewer name: $r"; return 1; }
        [[ "$seen" != *" $r "* ]] || { _spool_err "spool: reviewer listed twice: $r"; return 1; }
        seen+="$r "
    done
}

# Create the whole tree before any container exists (no symlink component anywhere, R6). Prints the
# root. $1 project path, $2.. reviewers.
reviewer_spool_provision() {
    local project="$1" root r d; shift
    _spool_check_reviewers "$@" || return 1
    root=$(reviewer_spool_root "$project") || return 1
    _spool_mkdir_owned "$(dirname "$root")" || return 1
    for d in "" /requests /verdicts /verdicts/requests /verdicts/canon /inbox /acks /reviews /log /log/session /log/sentinel; do
        _spool_mkdir_owned "$root$d" || return 1
    done
    for r in "$@"; do
        for d in "inbox/$r" "acks/$r" "reviews/$r" "log/$r"; do _spool_mkdir_owned "$root/$d" || return 1; done
    done
    printf '%s' "$root"
}

# One `-v` spec per line: <host>:<container>:<mode>. Pure (prints only), so tests assert the real argv.
_spool_mount() { printf -- '-v\n%s:%s:%s\n' "$1/$2" "$SPOOL_CONTAINER_ROOT/$2" "$3"; }

# The mounts of one role. $1 root, $2 role (session|sentinel|reviewer), $3 the reviewer (role reviewer
# only, else ""), $4.. every attached reviewer. Prints argv words one per line (use mapfile).
reviewer_spool_mount_args() {
    local root="$1" role="$2" me="$3" r; shift 3
    [[ "$root" == /* && "$root" != *$'\n'* && "$root" != *:* ]] || { _spool_err "spool: bad root"; return 1; }
    _spool_check_reviewers "$@" || return 1
    case "$role" in
        session)
            _spool_mount "$root" requests rw; _spool_mount "$root" verdicts ro; _spool_mount "$root" log/session rw
            for r in "$@"; do _spool_mount "$root" "reviews/$r" ro; done ;;
        sentinel)
            _spool_mount "$root" requests ro; _spool_mount "$root" verdicts rw; _spool_mount "$root" log/sentinel rw
            for r in "$@"; do _spool_mount "$root" "inbox/$r" rw; _spool_mount "$root" "acks/$r" ro; done ;;
        reviewer)
            [[ " $* " == *" $me "* ]] || { _spool_err "spool: '$me' is not an attached reviewer"; return 1; }
            _spool_mount "$root" "inbox/$me" ro; _spool_mount "$root" "acks/$me" rw
            _spool_mount "$root" "reviews/$me" rw; _spool_mount "$root" verdicts ro; _spool_mount "$root" "log/$me" rw ;;
        *) _spool_err "spool: unknown role: $role"; return 1 ;;
    esac
}

# Canonical form of a path (symlinks resolved, also for a path that does not exist yet): the backstop
# compares canonical paths on both sides (code review S3). GNU realpath -m, else plain realpath.
_spool_canon() { realpath -m -- "$1" 2>/dev/null || realpath "$1" 2>/dev/null || printf '%s' "$1"; }

# Is $2 the same path as, or inside, $1? Component-wise (/a/bc is not inside /a/b).
_spool_path_within() { [[ "$2" == "$1" || "$2" == "${1%/}/"* ]]; }

# Check one bind source/destination pair against the spool root. Only the role mounts built above may
# reach into the spool, and only at their mirrored container path.
_spool_check_bind() {   # <root> <source> <destination>
    local root="$1" src="${2%/}" dst="${3%/}"
    [[ -n "$src" && "$src" == /* ]] || return 0              # named volumes, tmpfs: not a host path
    src=$(_spool_canon "$src")
    if _spool_path_within "$src" "$root" && [[ "$src" != "$root"/* ]]; then
        _spool_err "spool: a mount source ($src) contains the review mesh ($root) - refusing"; return 1
    fi
    if [[ "$src" == "$root"/* && "$dst" != "$SPOOL_CONTAINER_ROOT/${src#"$root"/}" ]]; then
        _spool_err "spool: $src may only be mounted at $SPOOL_CONTAINER_ROOT/${src#"$root"/} - refusing"; return 1
    fi
}

# One --mount spec: type=…,source=…,target=… in any order and any of Docker's key spellings.
_spool_check_mount_spec() {   # <root> <spec>
    local src="" dst="" kv; local -a spec
    IFS=, read -ra spec <<< "$2"
    for kv in "${spec[@]}"; do
        case "$kv" in source=*|src=*) src="${kv#*=}" ;; destination=*|dst=*|target=*) dst="${kv#*=}" ;; esac
    done
    _spool_check_bind "$1" "$src" "$dst"
}

# Backstop over the FINAL docker argv (review M1.3): whatever built a mount — project, workspace repo,
# git-history cutoff, credentials, a future feature — no source may contain the spool root, and a source
# inside it must be one of the role mounts at its mirrored path. $1 root, $2.. the argv words.
reviewer_spool_argv_backstop() {
    local root="${1%/}" w next="" spec src dst kv; shift
    [[ "$root" == /* ]] || { _spool_err "spool: backstop needs an absolute root"; return 1; }
    root=$(_spool_canon "$root")
    for w in "$@"; do
        case "$next" in
            v) IFS=: read -r src dst _ <<< "$w"; _spool_check_bind "$root" "$src" "$dst" || return 1 ;;
            mount) _spool_check_mount_spec "$root" "$w" || return 1 ;;
        esac
        next=""
        # Every spelling Docker accepts: `-v X`, `--volume X`, `-v=X`, `--volume=X`, attached `-vX`,
        # `--mount X`, `--mount=X` (code review S3: the attached forms slipped through).
        case "$w" in -v|--volume) next=v ;; --mount) next=mount ;;
            --mount=*) _spool_check_mount_spec "$root" "${w#--mount=}" || return 1 ;;
            -v=*|--volume=*) IFS=: read -r src dst _ <<< "${w#*=}"; _spool_check_bind "$root" "$src" "$dst" || return 1 ;;
            -v?*) IFS=: read -r src dst _ <<< "${w#-v}"; _spool_check_bind "$root" "$src" "$dst" || return 1 ;;
        esac
    done
}

# --- the plan sentinel in watch mode (Plan 369b) ----------------------------------------------

# Plan 420: the watch sentinel's memory limit. = MPG_SENTINEL_MEMORY in lib/mesh-plan-gate.sh (the
# one-shot gate runs the same model): one value, drift-tested. Measured, see that constant.
readonly SPOOL_SENTINEL_MEMORY="3g"

# The sentinel container's argv, as a PURE function (tests assert the real thing). Same hardening as
# the one-shot (no network, read-only root, no capabilities, this user), plus ONLY the sentinel's role
# mounts and the launcher's settings; `watch` selects the mode. $1 name, $2 image, $3 root, $4 the
# requesting assistant, $5 this session's id, $6.. the reviewers that came
# up. One word per line.
reviewer_spool_sentinel_argv() {
    local name="$1" image="$2" root="$3" from="$4" session="$5"; shift 5
    # $2 is an image ID (Plan 372 MF-2): the image the preflight checked, never a name to re-resolve.
    [[ "$name" =~ ^[a-zA-Z0-9][a-zA-Z0-9_.-]{0,127}$ && "$image" =~ ^sha256:[0-9a-f]{64}$ && "$from" =~ $SPOOL_PARTY_RE \
       && "$session" =~ ^[a-z0-9-]{1,40}$ ]] || { _spool_err "spool: bad sentinel launch settings"; return 1; }
    printf '%s\n' run -d --init --name "$name" --network none --read-only --tmpfs /tmp:rw,size=256m,mode=1777 \
        --cap-drop ALL --security-opt no-new-privileges --pids-limit 256 --memory "$SPOOL_SENTINEL_MEMORY" --user "$(id -u):$(id -g)" \
        -e "NYIA_SENTINEL_REVIEWERS=$*" -e "NYIA_SENTINEL_FROM=$from" -e "NYIA_SENTINEL_SESSION=$session"
    reviewer_spool_mount_args "$root" sentinel "" "$@" || return 1
    printf '%s\n' "$image" watch
}

# Ready = a heartbeat written AFTER <since> (epoch) naming the policy and model this host pins. The
# heartbeat is in verdicts/, which only the sentinel can write. A trailing cap=<n> comes from an image
# built before D-20261031-no-session-limits: accepted, its value ignored. $1 root, $2 since, $3 policy, $4 model.
reviewer_spool_sentinel_ready() {
    local hb="$1/verdicts/sentinel.heartbeat" line ts
    [[ -f "$hb" && ! -L "$hb" ]] || return 1
    line=$(head -c 512 "$hb" 2>/dev/null | head -n 1)
    [[ "$line" =~ ^ts=([0-9]{1,12})\ state=.*\ model=([0-9a-f]{64})\ policy=([a-z0-9-]+)(\ cap=[0-9]{1,4})?$ ]] || return 1
    [[ "$line" != *" state=down "* ]] || return 1          # Plan 420: a sentinel whose model died is not ready
    ts="${BASH_REMATCH[1]}"
    (( ts >= $2 )) && [[ "${BASH_REMATCH[2]}" == "$4" && "${BASH_REMATCH[3]}" == "$3" ]]
}

# One line of a sentinel-written file: no symlink, no FIFO, at most <max> bytes, within 2 s (the same
# rules as _mesh_small_line). The caller matches it against a strict pattern before using any of it.
_spool_small_line() {   # <path> <max bytes>
    [[ -f "$1" && ! -L "$1" && ! -p "$1" ]] || return 0
    timeout 2 head -c "$2" -- "$1" 2>/dev/null | head -n 1
}

# Plan 420: what the sentinel's model went through, in plain words.
_spool_model_said() {   # <cause> <memory limit>
    case "$1" in
        model-oom)            printf 'ran out of memory (limit %s)' "$2" ;;
        model-killed)         printf 'was killed' ;;
        model-restart-failed) printf 'could not be restarted' ;;
        *)                    printf 'exited unexpectedly' ;;
    esac
}

# Plan 420: ONE line at session end when the sentinel's model died, naming the cause and the memory
# limit; nothing for a healthy session. From the last heartbeat (`state=down cause=<w>`: the LATEST
# death, the sentinel stopped) and verdicts/sentinel.health (`restarts=<n> cause=<w>`: the FIRST death,
# restarted). Both are sentinel-written: only fixed words and digits are ever printed. $1 root, $2 limit.
reviewer_spool_sentinel_notice() {
    local root="$1" limit="$2" hb hl down="" first="" restarts=0 words='(model-oom|model-killed|model-exited|model-restart-failed)'
    [[ "$limit" =~ ^[1-9][0-9]?g$ ]] || limit="?"
    hb=$(_spool_small_line "$root/verdicts/sentinel.heartbeat" 512)
    hl=$(_spool_small_line "$root/verdicts/sentinel.health" 128)
    [[ "$hb" =~ ^ts=[0-9]{1,12}\ state=down\ cause=$words\ model=[0-9a-f]{64}\ policy=[a-z0-9-]+$ ]] && down="${BASH_REMATCH[1]}"
    [[ "$hl" =~ ^restarts=([0-9]{1,3})\ cause=$words$ ]] && { restarts="${BASH_REMATCH[1]}"; first="${BASH_REMATCH[2]}"; }
    if [[ -n "$down" ]]; then
        if [[ "$down" == model-restart-failed && -n "$first" ]]; then
            printf 'Plan sentinel: its model %s and could not be restarted; review requests after that were not scored.\n' \
                "$(_spool_model_said "$first" "$limit")"
        elif [[ -n "$first" && "$first" != "$down" ]]; then
            printf 'Plan sentinel: its model %s and stopped (earlier it %s and was restarted); review requests after that were not scored.\n' \
                "$(_spool_model_said "$down" "$limit")" "$(_spool_model_said "$first" "$limit")"
        else
            printf 'Plan sentinel: its model %s%s and stopped; review requests after that were not scored.\n' \
                "$(_spool_model_said "$down" "$limit")" "$( (( restarts > 0 )) && printf ' again')"
        fi
    elif (( restarts > 0 )) && [[ -n "$first" ]]; then
        printf 'Plan sentinel: its model %s once and was restarted; reviews kept being scored.\n' "$(_spool_model_said "$first" "$limit")"
    fi
    return 0
}

# What the sentinel decided this session, from the records only it can write. Fixed vocabulary only.
# The records persist across sessions (only rejections rotate), so the list is bounded by
# <root>/session.started, written by the launcher in the spool root no container mounts. Without a
# readable marker (a link counts as none) every record is listed, and the heading does not say "this session".
reviewer_spool_summary() {   # <root>
    local f n=0 line marker="$1/session.started" scope="this session"
    [[ -f "$marker" && ! -L "$marker" ]] || { marker=""; scope="recorded requests"; }
    for f in "$1"/verdicts/requests/*.json; do
        [[ -f "$f" && ! -L "$f" ]] || continue
        [[ -z "$marker" || "$f" -nt "$marker" ]] || continue
        line=$(head -c 2048 "$f" | jq -r '"\(.id) \(.state) \(.cause) \(.sha256[0:12])"' 2>/dev/null) || continue
        [[ "$line" =~ ^[0-9A-Za-z-]+\ (delivered|blocked|rejected|error)\ [a-z0-9-]+\ [0-9a-f]{0,12}$ ]] || continue
        (( n++ == 0 )) && printf 'Plan sentinel, %s (request state cause plan-sha):\n' "$scope"
        printf '  %s\n' "$line"
    done
    (( n > 0 )) || printf 'Plan sentinel, %s: no review request.\n' "$scope"
}
