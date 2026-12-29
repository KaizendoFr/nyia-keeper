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
# Plan 439 (R3): the flow is symmetric. A plan crosses from the session to the reviewer through the
# PLAN SCREEN of that reviewer; a review crosses back through the one REVIEW SCREEN. Each crossing is
# writer -> a directory the reader cannot see -> screen -> a directory the reader can see.
#
#   directory          session   plan screen <r>   reviewer <r>   review screen
#   requests/          rw        ro                -              -
#   inbox/<r>/         -         rw                ro             -
#   acks/<r>/          -         ro                rw             -
#   outbox/<r>/        -         -                 rw             ro      review body, mac, meta
#   cleared/<r>/       ro        -                 -              rw      reviews the main may read
#   verdicts/          ro        rw                ro             ro      plan verdicts, plan heartbeats
#   verdicts-review/   ro        -                 ro             rw      review verdicts, its heartbeat
#   round-claims/      -         -                 rw             -       one exclusive claim per round
#   reviews/<r>/       -         -                 rw             ro      the reviewer's own status lines
#   status/<r>/        ro        -                 -              rw      status words, relayed (R26)
#   results/<r>/       -         -                 rw             -       the reviewer CLI's raw output
#   log/<role>/        rw own    rw own            rw own         rw own
#   why/               -         -                 -              -       HOST ONLY: reasons (R12)
#
# So every spool file the session can read was written by a screen container, a reviewer has no
# directory in common with the session, and the reasons of a verdict are in no container at all.
# The `sentinel` role below is the Shieldstral watch container of Plans 369b/420: not part of the
# review flow since Plan 439 (R21), kept for the component's own use and tests.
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
        # session, sentinel and screen-* name log directories of other roles.
        [[ "$r" =~ $SPOOL_PARTY_RE && "$r" != "session" && "$r" != "sentinel" && "$r" != screen-* ]] \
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
    for d in "" /requests /verdicts /verdicts/requests /verdicts/canon /verdicts-review /inbox /acks /outbox /cleared \
             /status /results /round-claims /reviews /why /log /log/session /log/sentinel /log/screen-review; do
        _spool_mkdir_owned "$root$d" || return 1
    done
    for r in "$@"; do
        for d in "inbox/$r" "acks/$r" "outbox/$r" "cleared/$r" "status/$r" "results/$r" "reviews/$r" "log/$r" "log/screen-plan-$r"; do
            _spool_mkdir_owned "$root/$d" || return 1
        done
    done
    printf '%s' "$root"
}

# One `-v` spec per line: <host>:<container>:<mode>. Pure (prints only), so tests assert the real argv.
_spool_mount() { printf -- '-v\n%s:%s:%s\n' "$1/$2" "$SPOOL_CONTAINER_ROOT/$2" "$3"; }

# The mounts of one role (the table at the top of this file, row by row). $1 root, $2 role (session |
# reviewer | screen-plan | screen-review | sentinel), $3 the reviewer (roles reviewer and screen-plan:
# the reviewer itself, the reviewer the plan screen serves; else ""), $4.. every attached reviewer.
# Prints argv words one per line (use mapfile).
reviewer_spool_mount_args() {
    local root="$1" role="$2" me="$3" r; shift 3
    [[ "$root" == /* && "$root" != *$'\n'* && "$root" != *:* ]] || { _spool_err "spool: bad root"; return 1; }
    _spool_check_reviewers "$@" || return 1
    case "$role" in
        session)
            # R26: no reviews/<r>/ any more. Everything read here was written by a screen container.
            _spool_mount "$root" requests rw; _spool_mount "$root" verdicts ro; _spool_mount "$root" verdicts-review ro
            _spool_mount "$root" log/session rw
            for r in "$@"; do _spool_mount "$root" "cleared/$r" ro; _spool_mount "$root" "status/$r" ro; done ;;
        reviewer)
            [[ " $* " == *" $me "* ]] || { _spool_err "spool: '$me' is not an attached reviewer"; return 1; }
            _spool_mount "$root" "inbox/$me" ro; _spool_mount "$root" "acks/$me" rw
            _spool_mount "$root" "outbox/$me" rw; _spool_mount "$root" "reviews/$me" rw; _spool_mount "$root" "results/$me" rw
            _spool_mount "$root" round-claims rw
            _spool_mount "$root" verdicts ro; _spool_mount "$root" verdicts-review ro; _spool_mount "$root" "log/$me" rw ;;
        screen-plan)
            # One per reviewer: the ONLY writer of that reviewer's inbox.
            [[ " $* " == *" $me "* ]] || { _spool_err "spool: '$me' is not an attached reviewer"; return 1; }
            _spool_mount "$root" requests ro; _spool_mount "$root" verdicts rw
            _spool_mount "$root" "inbox/$me" rw; _spool_mount "$root" "acks/$me" ro
            _spool_mount "$root" "log/screen-plan-$me" rw ;;
        screen-review)
            # One in all: the ONLY writer of cleared/ and status/, for every reviewer.
            _spool_mount "$root" verdicts ro; _spool_mount "$root" verdicts-review rw; _spool_mount "$root" log/screen-review rw
            for r in "$@"; do
                _spool_mount "$root" "outbox/$r" ro; _spool_mount "$root" "cleared/$r" rw
                _spool_mount "$root" "reviews/$r" ro; _spool_mount "$root" "status/$r" rw
            done ;;
        sentinel)
            _spool_mount "$root" requests ro; _spool_mount "$root" verdicts rw; _spool_mount "$root" log/sentinel rw
            for r in "$@"; do _spool_mount "$root" "inbox/$r" rw; _spool_mount "$root" "acks/$r" ro; done ;;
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
    # Plan 439 R12: the reasons of a verdict are host-only. why/ is a mount of NO role, at any path.
    if _spool_path_within "$root/why" "$src"; then
        _spool_err "spool: $src is the host-only why store and is never mounted in a container - refusing"; return 1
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

# One "<source>|<destination>|<mode>" line per bind of the argv whose source lies inside the spool
# (canonical paths; mode ro or rw, rw when none is given). Same spellings as the backstop above.
# 0 when container path <dst> is the spool root or under it, compared after a string clean (repeated
# slashes and `.` parts dropped). A `..` part answers 0: such a destination is refused, never resolved.
_spool_dst_in_container_spool() {   # <dst>
    local part out=""
    local -a parts=()
    [[ "$1" == /* ]] || return 1
    [[ "$1" != *$'\n'* ]] || return 0
    IFS=/ read -r -a parts <<< "$1"
    for part in ${parts[@]+"${parts[@]}"}; do
        case "$part" in ""|.) ;; ..) return 0 ;; *) out+="/$part" ;; esac
    done
    _spool_path_within "$SPOOL_CONTAINER_ROOT" "${out:-/}"
}
_spool_argv_spool_binds() {   # <canonical root> <argv words...>
    local root="$1" w next="" src dst mode kv ro; local -a spec; shift
    _spool_bind_line() {   # <src> <dst> <mode words>
        local s="${1%/}" d="${2%/}" m=rw
        # Plan 441 R4: anything that lands on the container spool root (the destination cleaned as a
        # string; a `..` part counts as landing there) must come from the host spool. A foreign
        # source, a named volume or a tmpfs there gets a line no role row holds, so the role
        # comparison refuses it.
        if _spool_dst_in_container_spool "$2"; then
            if [[ -z "$s" || "$s" != /* ]] || ! _spool_path_within "$root" "$(_spool_canon "$s")"; then
                printf 'foreign:%s|%s|%s\n' "${1:-<none>}" "$2" "$3"; return 0
            fi
        fi
        [[ -n "$s" && "$s" == /* ]] || return 0
        s=$(_spool_canon "$s")
        [[ "$s" == "$root" || "$s" == "$root"/* ]] || return 0
        [[ ",$3," == *,ro,* || ",$3," == *,readonly,* ]] && m=ro
        printf '%s|%s|%s\n' "$s" "$d" "$m"
    }
    _spool_mount_line() {   # <--mount spec>
        src=""; dst=""; ro=""
        IFS=, read -ra spec <<< "$1"
        for kv in "${spec[@]}"; do
            case "$kv" in source=*|src=*) src="${kv#*=}" ;; destination=*|dst=*|target=*) dst="${kv#*=}" ;;
                readonly|ro|readonly=true|ro=true) ro=ro ;; esac
        done
        _spool_bind_line "$src" "$dst" "$ro"
    }
    for w in "$@"; do
        case "$next" in
            v) IFS=: read -r src dst mode <<< "$w"; _spool_bind_line "$src" "$dst" "$mode" ;;
            mount) _spool_mount_line "$w" ;;
        esac
        next=""
        case "$w" in -v|--volume) next=v ;; --mount) next=mount ;;
            --mount=*) _spool_mount_line "${w#--mount=}" ;;
            -v=*|--volume=*) IFS=: read -r src dst mode <<< "${w#*=}"; _spool_bind_line "$src" "$dst" "$mode" ;;
            -v?*) IFS=: read -r src dst mode <<< "${w#-v}"; _spool_bind_line "$src" "$dst" "$mode" ;;
        esac
    done
}

# Plan 439 (R3): the ROLE backstop over the final docker argv. The generic backstop above says where a
# spool directory may be mounted; this one says WHICH directories a container of this role may have,
# and in which mode: the set of spool binds in the argv must equal the role's row of the table, mode
# included. A mount added by any other code path (a wider mode, another role's directory, the whole
# spool, why/) refuses the launch. $1 root, $2 role, $3 the reviewer ("" where the role has none),
# $4 the attached reviewers (one word list), $5.. the argv words.
reviewer_spool_role_backstop() {
    local root="${1%/}" role="$2" me="$3" reviewers="$4" croot want have; shift 4
    [[ "$root" == /* ]] || { _spool_err "spool: backstop needs an absolute root"; return 1; }
    reviewer_spool_argv_backstop "$root" "$@" || return 1
    croot=$(_spool_canon "$root")
    # shellcheck disable=SC2086
    want=$(reviewer_spool_mount_args "$croot" "$role" "$me" $reviewers | grep -v '^-v$' \
           | awk -F: '{ print $1 "|" $2 "|" $3 }' | LC_ALL=C sort) || return 1
    [[ -n "$want" ]] || { _spool_err "spool: role '$role' has no mounts - refusing"; return 1; }
    have=$(_spool_argv_spool_binds "$croot" "$@" | LC_ALL=C sort)
    if [[ "$have" != "$want" ]]; then
        _spool_err "spool: the mounts of this $role container are not exactly the ones of its role - refusing"
        diff <(printf '%s\n' "$want") <(printf '%s\n' "$have") 2>/dev/null | grep '^[<>]' | head -n 12 \
            | sed -e 's/^</  missing: /' -e 's/^>/  not allowed: /' >&2
        return 1
    fi
}

# --- the two screens (Plan 439): heartbeat and readiness ---------------------------------------

# One line of a container-written file: no symlink, no FIFO, at most <max> bytes, within 2 s. The
# caller matches it against a strict pattern before using any of it.
_spool_small_line() {   # <path> <max bytes>
    [[ -f "$1" && ! -L "$1" && ! -p "$1" ]] || return 0
    timeout 2 head -c "$2" -- "$1" 2>/dev/null | head -n 1
}

# ts=<epoch> state=<idle | screening <id> | starting | down cause=<word>> policy=<id> detector=<cli:a|none> prompt=<64 hex>
# (written by docker/shared/mesh-screen-watch.sh, msw_heartbeat)
readonly SPOOL_SCREEN_HB_RE='^ts=([0-9]{1,12}) state=(idle|screening [0-9A-Za-z-]{1,80}|starting|down cause=([a-z][a-z-]{0,23})) policy=([a-z][a-z0-9-]{0,39}) detector=(none|cli:[a-z][a-z0-9]{1,15}) prompt=([0-9a-f]{64})$'

# The heartbeat file of a screen. Each is in a directory only that screen role can write: a plan
# screen's in verdicts/, the review screen's in verdicts-review/. $1 root, $2 plan|review, $3 reviewer
# (plan only).
reviewer_spool_screen_heartbeat_file() {
    case "$2" in
        plan)   [[ "${3:-}" =~ $SPOOL_PARTY_RE ]] || return 1
                printf '%s/verdicts/screen-plan-%s.heartbeat' "$1" "$3" ;;
        review) printf '%s/verdicts-review/screen-review.heartbeat' "$1" ;;
        *) return 1 ;;
    esac
}

# The state a screen reports, in fixed words: "<idle|screening|starting|down|none> <cause|-> <ts|0>
# <policy|-> <detector|-> <prompt|->". `none` = no readable heartbeat of the expected shape (a heartbeat
# of the Shieldstral sentinel has another shape and reads as none).
reviewer_spool_screen_state() {   # <root> <plan|review> [reviewer]
    local f line state cause="-"
    f=$(reviewer_spool_screen_heartbeat_file "$1" "$2" "${3:-}") || { printf 'none - 0 - - -'; return 0; }
    line=$(_spool_small_line "$f" 512)
    [[ "$line" =~ $SPOOL_SCREEN_HB_RE ]] || { printf 'none - 0 - - -'; return 0; }
    state="${BASH_REMATCH[2]%% *}"
    [[ "$state" != down ]] || cause="${BASH_REMATCH[3]}"
    printf '%s %s %s %s %s %s' "$state" "$cause" "${BASH_REMATCH[1]}" "${BASH_REMATCH[4]}" "${BASH_REMATCH[5]}" "${BASH_REMATCH[6]}"
}

# Ready = a heartbeat written AFTER <since> (epoch) that says idle and names the DETECTOR IDENTITY this
# host pins (R8): policy, detector and prompt digest, all three. `starting` (a codex screen still
# proving its sandbox), `down`, a stale heartbeat, another identity: not ready.
# $1 root, $2 since, $3 plan|review, $4 reviewer (plan only, else ""), $5 policy, $6 detector, $7 prompt digest.
reviewer_spool_screen_ready() {
    local st cause ts pol det ps
    [[ -n "${5:-}" && -n "${6:-}" && "${7:-}" =~ ^[0-9a-f]{64}$ && "${2:-}" =~ ^[0-9]{1,12}$ ]] || return 1
    read -r st cause ts pol det ps <<< "$(reviewer_spool_screen_state "$1" "$3" "${4:-}")"
    [[ "$st" == idle ]] && (( ts >= $2 )) && [[ "$pol" == "$5" && "$det" == "$6" && "$ps" == "$7" ]]
}

# --- the Shieldstral plan sentinel in watch mode (Plan 369b; not part of the review flow, Plan 439 R21) ---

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

# What the screens decided this session, from the records only they can write. Fixed vocabulary only
# (R13): per request its plan-hop state and verdict, its review-hop state and verdict, and where the
# reason is. The records persist across sessions (only rejections rotate), so the list is bounded by
# <root>/session.started, written by the launcher in the spool root no container mounts. Without a
# readable marker (a link counts as none) every record is listed, and the heading does not say "this session".
# _spool_audit_screens <request line> <review line> - the two verdicts of one request as `screen` events of the
# launch audit (Plan 461). A no-op outside a launch whose audit is ready. Words only, never a reason.
_spool_audit_screens() {
    declare -F nyia_audit_event >/dev/null 2>&1 || return 0
    declare -gA _SPOOL_AUDITED   # the summary runs more than once per teardown: one record per verdict pair
    [[ -z "${_SPOOL_AUDITED[$1|$2]:-}" ]] || return 0
    _SPOOL_AUDITED["$1|$2"]=1
    local pv="${1##*plan=}" rv="${2#review=}"
    case "$pv" in allow) pv=pass ;; suspicious) pv=flag ;; block) pv=block ;; *) pv=skipped ;; esac
    case "${rv%%/*}" in cleared) rv=pass ;; blocked) rv=block ;; error) rv=error ;; *) rv=skipped ;; esac
    nyia_audit_event screen reason=plan "verdict=$pv"
    nyia_audit_event screen reason=review "verdict=$rv"
    return 0
}

reviewer_spool_summary() {   # <root>
    local f n=0 line rline id marker="$1/session.started" scope="this session"
    [[ -f "$marker" && ! -L "$marker" ]] || { marker=""; scope="recorded requests"; }
    for f in "$1"/verdicts/requests/*.json; do
        [[ -f "$f" && ! -L "$f" ]] || continue
        [[ -z "$marker" || "$f" -nt "$marker" ]] || continue
        line=$(head -c 2048 "$f" | jq -r '"\(.id) \(.state) \(.cause) \((.sha256 // "")[0:12]) plan=\(if (.verdict // "") == "" then "-" else .verdict end)"' 2>/dev/null) || continue
        [[ "$line" =~ ^([0-9A-Za-z-]+)\ (delivered|blocked|rejected|error)\ [a-z0-9-]+\ [0-9a-f]{0,12}\ plan=(allow|suspicious|block|-)$ ]] || continue
        id="${BASH_REMATCH[1]}"
        rline="review=-"
        if [[ -f "$1/verdicts-review/$id.json" && ! -L "$1/verdicts-review/$id.json" ]]; then
            rline=$(head -c 4096 "$1/verdicts-review/$id.json" | jq -r '"review=\(.state)/\(if (.verdict // "") == "" then .cause else .verdict end)"' 2>/dev/null)
            [[ "$rline" =~ ^review=(cleared|blocked|error)/[a-z0-9-]{1,40}$ ]] || rline="review=invalid"
        fi
        _spool_audit_screens "$line" "$rline"   # Plan 461: the verdicts the host just read, into the audit log
        (( n++ == 0 )) && printf 'Screens, %s (request state cause plan-sha plan-verdict review-state/verdict):\n' "$scope"
        printf '  %s %s\n' "$line" "$rline"
        [[ "$line" == *" delivered none "*" plan=allow" && ( "$rline" == review=- || "$rline" == review=cleared/allow ) ]] \
            || printf '    reason: nyia mesh why %s\n' "$id"
    done
    (( n > 0 )) || printf 'Screens, %s: no review request.\n' "$scope"
}

# --- Plan 439 R12: the WHY STORE (host only) ------------------------------------------------------
#
# A screen writes the reason of a verdict (categories, rationale) to NO file: it prints ONE marked line
# on its container's standard output. The host reads the Docker log (no container can) and keeps the
# marked lines in <root>/why/<kind>.jsonl, a directory mounted in no container at all. One record per
# attempt id (task id . generation . counter): a line read twice is stored once.

readonly SPOOL_WHY_MARK="NYIA-WHY-1"
# How long a drain waits for a screen to stop and exit. The environment may only shorten it (tests).
: "${SPOOL_DRAIN_WAIT_SECONDS:=30}"
[[ "$SPOOL_DRAIN_WAIT_SECONDS" =~ ^[0-9]{1,2}$ ]] && (( SPOOL_DRAIN_WAIT_SECONDS >= 1 && SPOOL_DRAIN_WAIT_SECONDS <= 30 )) \
    || SPOOL_DRAIN_WAIT_SECONDS=30
readonly SPOOL_WHY_LINE_MAX=16384
readonly SPOOL_WHY_ATTEMPT_RE='^[0-9]{8}T[0-9]{6}Z-[a-z][a-z0-9]{1,15}-[0-9a-f]{6,}\.[0-9a-f]{12}\.[0-9]{1,6}$'

# Store the marked lines read on stdin (a screen's Docker log). Lines without the marker, too long,
# not a JSON object of a known kind or without a well-formed attempt id are ignored. Durable: each
# kind's file is rebuilt in a temporary file of why/ and renamed over the old one, under a lock.
# 0 = everything read was stored (or there was nothing); 1 = the store could not be written.
reviewer_spool_why_store() {   # <root>
    local dir="$1/why" line json kind attempt f tmp rc=0
    local -a plan_lines=() review_lines=()
    [[ -d "$dir" && ! -L "$dir" ]] || { _spool_err "why store: no why/ directory in the spool"; cat >/dev/null; return 1; }
    while IFS= read -r line || [[ -n "$line" ]]; do
        [[ "$line" == "$SPOOL_WHY_MARK "* ]] || continue
        (( ${#line} <= SPOOL_WHY_LINE_MAX )) || continue
        json=$(jq -c 'select(type=="object" and (.kind=="plan" or .kind=="review") and (.attempt|type)=="string")' \
               <<< "${line#"$SPOOL_WHY_MARK "}" 2>/dev/null) || continue
        [[ -n "$json" && "$json" != *$'\n'* ]] || continue
        kind=$(jq -r .kind <<< "$json"); attempt=$(jq -r .attempt <<< "$json")
        [[ "$attempt" =~ $SPOOL_WHY_ATTEMPT_RE ]] || continue
        if [[ "$kind" == plan ]]; then plan_lines+=("$json"); else review_lines+=("$json"); fi
    done
    (( ${#plan_lines[@]} + ${#review_lines[@]} > 0 )) || return 0
    (
        flock -w 30 9 || exit 1
        for kind in plan review; do
            local -a _new=()
            if [[ "$kind" == plan ]]; then _new=(${plan_lines[@]+"${plan_lines[@]}"}); else _new=(${review_lines[@]+"${review_lines[@]}"}); fi
            (( ${#_new[@]} > 0 )) || continue
            f="$dir/$kind.jsonl"
            [[ ! -L "$f" && ( ! -e "$f" || -f "$f" ) ]] || exit 1
            tmp=$(mktemp "$dir/.$kind.XXXXXX") || exit 1
            [[ -f "$f" ]] && { cat -- "$f" > "$tmp" || { rm -f "$tmp"; exit 1; }; }
            for json in "${_new[@]}"; do
                attempt=$(jq -r .attempt <<< "$json")
                grep -qF "\"attempt\":\"$attempt\"" "$tmp" 2>/dev/null && continue
                printf '%s\n' "$json" >> "$tmp" || { rm -f "$tmp"; exit 1; }
            done
            chmod 0600 "$tmp"; sync "$tmp" 2>/dev/null || true
            mv -f -T "$tmp" "$f" || { rm -f "$tmp"; exit 1; }
        done
    ) 9> "$dir/.lock" || rc=1
    return "$rc"
}

# The why records of one attempt id, of <kind>: the stored JSON line, or nothing.
reviewer_spool_why_lookup() {   # <root> <kind> <attempt>
    local f="$1/why/$2.jsonl"
    [[ "$3" =~ $SPOOL_WHY_ATTEMPT_RE && -f "$f" && ! -L "$f" ]] || return 1
    grep -F "\"attempt\":\"$3\"" "$f" 2>/dev/null | head -n 1
}

# --- Plan 439 R12: removing a screen container, and leftovers of a launch that ended ---------------
#
# One sequence for every removal, at teardown and for a leftover alike: stop the container and wait
# until it has exited; read its WHOLE retained output; store the marked lines durably; only then
# remove it. Nothing is read from a running container here, so an attempt that ends during the
# teardown cannot be missed. When the store fails the container is KEPT (the next launch, `nyia mesh
# why` or `nyia mesh status` collects it again).

# The start time of process <pid> in clock ticks (field 22 of /proc/<pid>/stat), or 1.
_spool_proc_start() {   # <pid>
    local line
    [[ "$1" =~ ^[0-9]{1,10}$ ]] || return 1
    { IFS= read -r line < "/proc/$1/stat"; } 2>/dev/null || return 1
    line="${line##*) }"
    # shellcheck disable=SC2086
    set -- $line
    [[ "${20:-}" =~ ^[0-9]+$ ]] || return 1
    printf '%s' "${20}"
}

# "<pid>.<start ticks>" of a process (default: this shell's): the label a screen container carries so
# that another command can tell whether the launch that owns it is still alive (a reused pid has
# another start time).
reviewer_spool_launcher_id() {   # [pid]
    local pid="${1:-$$}" st
    st=$(_spool_proc_start "$pid") || return 1
    printf '%s.%s' "$pid" "$st"
}

reviewer_spool_launcher_alive() {   # <launcher id>
    local pid st
    [[ "${1:-}" =~ ^([0-9]{1,10})\.([0-9]{1,20})$ ]] || return 1
    pid="${BASH_REMATCH[1]}"; st="${BASH_REMATCH[2]}"
    [[ "$(_spool_proc_start "$pid" 2>/dev/null)" == "$st" ]]
}

# Stop, wait, drain, store, remove ONE screen container. 0 = removed; 1 = kept (the store failed).
reviewer_spool_screen_drain() {   # <root> <container name>
    local root="$1" name="$2" tmp rc=0
    [[ "$name" =~ ^[A-Za-z0-9][A-Za-z0-9_.-]{0,127}$ ]] || return 1
    # Bounded (code review round 1): a daemon hiccup or a container stuck in removal must not hang
    # teardown, `nyia mesh why` or `nyia mesh status`. Not exited in time: kept, collected later.
    # (through bash -c so an exported docker() function, as in the tests, is what runs)
    timeout "$SPOOL_DRAIN_WAIT_SECONDS" bash -c 'docker stop -t 10 "$1"' _ "$name" >/dev/null 2>&1 || true
    if ! timeout -k 2 "$SPOOL_DRAIN_WAIT_SECONDS" bash -c 'docker wait "$1"' _ "$name" >/dev/null 2>&1; then
        _spool_err "why store: $name did not exit in ${SPOOL_DRAIN_WAIT_SECONDS}s - container kept, collected later"
        return 1
    fi
    tmp=$(mktemp "$root/why/.drain.XXXXXX" 2>/dev/null) || { _spool_err "why store: cannot drain $name (no why/ directory) - container kept"; return 1; }
    chmod 0600 "$tmp"
    # The output to a file FIRST, its status checked: a pipeline would hide a failed read.
    docker logs "$name" > "$tmp" 2>/dev/null || rc=1
    if (( rc == 0 )) && reviewer_spool_why_store "$root" < "$tmp"; then
        rm -f "$tmp"
        docker rm -f "$name" >/dev/null 2>&1 || true
        return 0
    fi
    rm -f "$tmp"
    _spool_err "why store: the reasons of $name could not be stored - the container is kept, collected again later"
    return 1
}

# Every screen container of <project> whose launch has ENDED (its launcher process is gone): drained
# and removed. A screen of a live launch is never touched. Found by its labels.
reviewer_spool_collect_leftovers() {   # <project> <root>
    local phys name role launcher rc=0
    command -v docker >/dev/null 2>&1 || return 0
    [[ -d "$2/why" && ! -L "$2/why" ]] || return 0
    phys="$(cd -P -- "$1" 2>/dev/null && pwd -P)" || return 0
    while read -r name role launcher; do
        case "$role" in screen-plan|screen-review) ;; *) continue ;; esac
        reviewer_spool_launcher_alive "$launcher" && continue
        reviewer_spool_screen_drain "$2" "$name" || rc=1
    done < <(docker ps -a --filter label=org.nyia.owner=nyia-keeper --filter "label=org.nyia.project=$phys" \
                 --format '{{.Names}} {{.Label "org.nyia.role"}} {{.Label "org.nyia.launcher"}}' 2>/dev/null)
    return "$rc"
}
