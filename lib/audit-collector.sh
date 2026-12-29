#!/usr/bin/env bash
# SPDX-License-Identifier: AGPL-3.0-or-later OR Proprietary
# Copyright (c) 2024 Nyia Keeper Contributors
#
# Plan 461: the HOST side of the audit collector. ONE syslog-ng container per host (name below), ONE Docker
# named volume holding the keys, the sealing state and the logs. Plan 493: a second volume holds only the socket
# of the stream `automate`, for an outside writer. Host only: sourced by bin/common-functions.sh and
# by lib/audit-commands.sh; never in an image. Everything that touches Docker is bounded by `timeout`.
#
# What this file owns: the hardened run line, the one host lock, the marker that tells a lost state from a first
# install, the start / first initialisation / replacement of the collector, and the counters that prove a record
# was written (the readiness window). Records are built in lib/audit-record.sh; the commands are in
# lib/audit-commands.sh. The sender's exit code is never used as proof (R5): only the collector's counters are.

if [[ -n "${_NYIA_AUDIT_COLLECTOR_LOADED:-}" ]]; then return 0; fi
_NYIA_AUDIT_COLLECTOR_LOADED=1

NYIA_AUDIT_CONTAINER="nyiakeeper-audit"
NYIA_AUDIT_VOLUME="nyiakeeper-audit-data"
# Plan 493: the socket of the outside writer. No key, no log. Mounted only in the collector and in verify/show of that stream.
NYIA_AUDIT_AUTOMATE_VOLUME="nyiakeeper-audit-automate"
# Plan 512: our CI publishes the image with each release; this is the only place one is ever fetched from.
NYIA_AUDIT_REPO="ghcr.io/kaizendofr/nyiakeeper-audit"
# The number the image must carry in its label org.nyia.audit-contract (docker/audit/Dockerfile), or a higher one.
# Independent of the release version: raise both only when the host and the image must change together.
NYIA_AUDIT_CONTRACT=2
# Seconds. Plain variables, assigned at load: a test shortens them.
_NYIA_AUDIT_T_DOCKER=10; _NYIA_AUDIT_T_SEND=3; _NYIA_AUDIT_T_START=10; _NYIA_AUDIT_T_LOCK=20
# Plan 501: a read run copies and checks the whole log. It has its own, long bound.
_NYIA_AUDIT_T_READ=900
# Plan 493: audit-hold.sh waits at most 10 s for the stream to stand still; the bound here must be longer.
_NYIA_AUDIT_T_HOLD=20
_NYIA_AUDIT_POLL=0.5       # seconds between two looks at the counters (the bound itself is a wall-clock deadline)
# Plan 512: ONE limit for the whole fetch step of a launch: the wait for another launch's fetch, and the download.
_NYIA_AUDIT_T_FETCH=120
_NYIA_AUDIT_RC_LOST=10     # the state is not the one this host created
_NYIA_AUDIT_RC_IMAGE=12    # the image's contract number is refused (no exit code of docker/audit/audit-read.sh)
_NYIA_AUDIT_DEV_IMAGE=""   # set by a dev checkout only
_NYIA_AUDIT_DEV_REMEDY=""

_nyia_audit_dir() { local h; h="$(get_nyiakeeper_home)" || return 1; printf '%s/audit' "$h"; }

_nyia_audit_ref_ok() { local -x LC_ALL=C; [[ "$1" =~ ^[a-zA-Z0-9._/-]+(:[a-zA-Z0-9._-]+)?(@sha256:[0-9a-f]{64})?$ && "$1" != -* ]]; }

# nyia_audit_image - the one image this Nyia uses: NYIA_AUDIT_IMAGE as written, else a checkout's own build, else
# the published image of the installed version. Never a channel tag: it moves, and could be another version's image.
nyia_audit_image() {
    local -x LC_ALL=C
    local v=""
    if [[ -n "${NYIA_AUDIT_IMAGE:-}" ]]; then
        if _nyia_audit_ref_ok "$NYIA_AUDIT_IMAGE"; then printf '%s' "$NYIA_AUDIT_IMAGE"; else printf 'nyiakeeper-audit:not-an-image-name'; fi
        return
    fi
    if [[ -n "$_NYIA_AUDIT_DEV_IMAGE" ]]; then printf '%s' "$_NYIA_AUDIT_DEV_IMAGE"; return; fi
    v="$(get_installed_version 2>/dev/null)" || v=""
    [[ "$v" =~ ^v[0-9]+\.[0-9]+\.[0-9]+(-(alpha|beta)\.[0-9]+)?$ ]] || v=unknown-version
    printf '%s:%s' "$NYIA_AUDIT_REPO" "$v"
}

# _nyia_audit_kind - who owns that reference decides what may happen to it: explicit (the user's NYIA_AUDIT_IMAGE,
# never fetched), dev (a checkout, built there), ours (the only one that is fetched), unknown (no release version).
_nyia_audit_kind() {
    if [[ -n "${NYIA_AUDIT_IMAGE:-}" ]]; then echo explicit
    elif [[ -n "$_NYIA_AUDIT_DEV_IMAGE" ]]; then echo dev
    elif [[ "$(nyia_audit_image)" == "$NYIA_AUDIT_REPO":v* ]]; then echo ours
    else echo unknown; fi
}

# _nyia_audit_remedy - what to do about an image that does not fit this Nyia.
_nyia_audit_remedy() {
    case "$(_nyia_audit_kind)" in
        explicit) printf 'NYIA_AUDIT_IMAGE names it: use a current image, or unset it' ;;
        dev) printf '%s' "$_NYIA_AUDIT_DEV_REMEDY" ;;
        *) printf 'run: nyia update' ;;
    esac
}

_nyia_audit_missing_text() {
    case "$(_nyia_audit_kind)" in
        explicit) printf 'NYIA_AUDIT_IMAGE=%s is not an image on this computer (it is never fetched)' "$NYIA_AUDIT_IMAGE" ;;
        dev) printf 'the audit image %s is not built here (%s)' "$(nyia_audit_image)" "$_NYIA_AUDIT_DEV_REMEDY" ;;
        ours) printf 'the audit image %s is not on this computer (the next launch fetches it)' "$(nyia_audit_image)" ;;
        *) printf 'the version of this Nyia is not known, so there is no audit image for it (run: nyia update)' ;;
    esac
}

# The same hardening for the collector, the read runs and the initialisation run (R1, R5-MF3). --pull=never:
# only _nyia_audit_fetch_locked fetches, by name; a run never does, and a missing image is "not ready".
# --user: the run does not depend on the USER line of an image that NYIA_AUDIT_IMAGE may replace.
# Plan 501: a read run of the log ($2 = disk) copies the log and its text, which outgrow any memory folder under
# --memory 128m: an anonymous volume, removed with the container by --rm. Its limit is 512m: the pages of the
# copy not yet on disk count in it, and at 128m the kernel killed cp on a 200 MB log (measured).
_nyia_audit_hardening() {
    local -a tmp=(--tmpfs '/tmp:size=4m,mode=1777'); local mem=128m
    [[ "${2:-}" != disk ]] || { tmp=(-v /tmp); mem=512m; }
    printf '%s\n' --pull=never --user 10001:10001 --read-only --cap-drop ALL --security-opt no-new-privileges --network none \
        --pids-limit 64 --memory "$mem" "${tmp[@]}" -v "$NYIA_AUDIT_VOLUME:/data${1:-}"
}

_nyia_audit_docker() { timeout "$_NYIA_AUDIT_T_DOCKER" docker "$@"; }

# Wall-clock deadlines: a bound is in elapsed time, not in a count of polls that may each take 10 s.
_nyia_audit_now_ms() { local t="${EPOCHREALTIME:-}"; if [[ -n "$t" ]]; then t="${t/[.,]/}"; echo $(( t / 1000 )); else echo $(( SECONDS * 1000 )); fi; }
# _nyia_audit_left <deadline ms> - the seconds left (at least 0.2), for a `timeout`.
_nyia_audit_left() { local l=$(( $1 - $(_nyia_audit_now_ms) )); (( l < 200 )) && l=200; printf '%d.%03d' $(( l / 1000 )) $(( l % 1000 )); }

# _nyia_audit_run_helper <ro|rw> <entrypoint> [args] - one short-lived hardened run from the collector image.
_nyia_audit_run_helper() {
    local mode="$1" ep="$2" img disk="" secs="$_NYIA_AUDIT_T_DOCKER"; shift 2
    local -a hard=() bound=(); img="$(nyia_audit_image)"
    # Plan 501: --init, so that the TERM of the bound or a Ctrl-C ends the script (a shell as PID 1 ignores them)
    # and nothing stays running with its volume. --foreground: the terminal's Ctrl-C must reach the docker client.
    case "$ep ${1:-}" in *"/audit-read.sh verify"|*"/audit-read.sh show"|*"/audit-read.sh stat")
        disk=disk; secs="$_NYIA_AUDIT_T_READ"; bound=(--foreground -k 10); hard=(--init) ;;
    esac
    mapfile -t -O "${#hard[@]}" hard < <(_nyia_audit_hardening "$([[ "$mode" == ro ]] && echo :ro)" "$disk")
    # Plan 493: these two copy the automate log while its socket is away, and put it back themselves. stat never does.
    case "$ep ${1:-} ${2:-}" in *"/audit-read.sh verify automate"|*"/audit-read.sh show automate")
        hard+=(-v "$NYIA_AUDIT_AUTOMATE_VOLUME:/in/automate") ;;
    esac
    NYIA_LABEL_ARGS=(); declare -F nyia_container_label_args >/dev/null 2>&1 && nyia_container_label_args helper
    timeout ${bound[@]+"${bound[@]}"} "$secs" docker run --rm "${hard[@]}" ${NYIA_LABEL_ARGS[@]+"${NYIA_LABEL_ARGS[@]}"} --entrypoint "$ep" "$img" "$@" 2>/dev/null
}

# --- the host lock (R1, R5-MF4): ONE lock for start, initialisation, replacement, every send and every read ---

_nyia_audit_flock() {   # <fd> <seconds>
    if type -P flock >/dev/null 2>&1; then LC_ALL=C flock -w "$2" "$1" 2>/dev/null; return $?; fi   # never a bare `return`: in a trap it gives the status from before the trap
    perl -MFcntl=:flock -e 'open(my $f, ">&=", $ARGV[0]) or exit 1;
        for (0 .. $ARGV[1] * 10) { exit 0 if flock($f, LOCK_EX | LOCK_NB); select(undef, undef, undef, 0.1) } exit 1' "$1" "$2" 2>/dev/null
}

# nyia_audit_with_lock <function> [args] - run the function with the lock held, in THIS shell (its variables
# stay). rc 9 = the lock was not taken in time (nothing ran). The lock is never re-entered: a function run
# here calls only the _locked helpers below.
nyia_audit_with_lock() {
    local dir lock fd rc=0
    dir="$(_nyia_audit_dir)" || return 1
    [[ ! -L "$dir" ]] && ( umask 077; mkdir -p "$dir" ) 2>/dev/null && [[ -d "$dir" ]] || return 1
    lock="$dir/lock"
    [[ ! -L "$lock" ]] || return 1
    ( umask 077; : >> "$lock" ) 2>/dev/null || return 1
    exec {fd}>>"$lock" || return 1
    if _nyia_audit_flock "$fd" "$_NYIA_AUDIT_T_LOCK"; then "$@" || rc=$?; else rc=9; fi
    exec {fd}>&-
    return "$rc"
}

# --- the counters (R5): what the collector itself says it wrote ---

# _nyia_audit_counters [seconds] - "<written> <dropped> <malformed>" of the running collector, rc 1 when it
# cannot be asked. A destination that has not written yet has no counter line: that is 0.
_nyia_audit_counters() {
    local out
    out="$(timeout "${1:-$_NYIA_AUDIT_T_DOCKER}" docker exec "$NYIA_AUDIT_CONTAINER" syslog-ng-ctl stats --control=/tmp/syslog-ng.ctl 2>/dev/null)" || return 1
    [[ "$out" == *center* ]] || return 1
    # Plan 493: one line per month file, so they are added up. d_slog_auto and d_bad_auto (outside writer) never count.
    awk -F';' '$1=="dst.file"&&$2~/^d_slog#[0-9]+$/&&$5=="written"{w+=$6} $1=="dst.file"&&$2~/^d_slog#[0-9]+$/&&$5=="dropped"{d+=$6}
        $1=="dst.file"&&$2~/^d_bad#[0-9]+$/&&$5=="written"{b+=$6} END{print w+0, d+0, b+0}' <<< "$out"
}

# _nyia_audit_window_locked <record> - send ONE record and decide from the counters whether it was written:
# one more written, none dropped, no malformed one, within the bound. rc 0 = written.
_nyia_audit_window_locked() {
    local rec="$1" before after bw bd bb aw ad ab end
    end=$(( $(_nyia_audit_now_ms) + _NYIA_AUDIT_T_SEND * 1000 ))
    before="$(_nyia_audit_counters "$(_nyia_audit_left "$end")")" || return 1
    printf '%s' "$rec" | timeout "$(_nyia_audit_left "$end")" docker exec -i "$NYIA_AUDIT_CONTAINER" /usr/local/bin/audit-send.pl >/dev/null 2>&1 || true
    read -r bw bd bb <<< "$before"
    while :; do
        after="$(_nyia_audit_counters "$(_nyia_audit_left "$end")")" || return 1
        read -r aw ad ab <<< "$after"
        [[ "$aw" =~ ^[0-9]+$ && "$ad" =~ ^[0-9]+$ && "$ab" =~ ^[0-9]+$ ]] || return 1
        (( aw - bw == 1 && ad == bd && ab == bb )) && return 0
        (( $(_nyia_audit_now_ms) < end )) || return 1
        sleep "$_NYIA_AUDIT_POLL"
    done
}

# --- the state: marker file, volume, key (R5-MF5) ---

_nyia_audit_daemon_answers() { _nyia_audit_docker info --format '{{.ServerVersion}}' >/dev/null 2>&1; }

# _nyia_audit_volume_created - the creation time. rc 3 = Docker confirms there is no such volume (Plan 501:
# only that is an absence), rc 1 = it could not be asked.
_nyia_audit_volume_created() {
    local out
    if out="$(_nyia_audit_docker volume inspect -f '{{.CreatedAt}}' "$NYIA_AUDIT_VOLUME" 2>/dev/null)"; then
        [[ -n "$out" ]] || return 1
        printf '%s' "$out"; return 0
    fi
    out="$(_nyia_audit_docker volume inspect -f '{{.CreatedAt}}' "$NYIA_AUDIT_VOLUME" 2>&1)"
    [[ "${out,,}" == *"no such volume"* ]] && _nyia_audit_daemon_answers && return 3
    return 1
}
_nyia_audit_key_fp() { _nyia_audit_run_helper ro /usr/local/bin/audit-read.sh fingerprint; }

_nyia_audit_marker_read() {   # sets _MK_CREATED _MK_FP _MK_AFP (Plan 493, may be empty); rc 1 = no valid marker
    local f; f="$(_nyia_audit_dir)/marker"; _MK_CREATED=""; _MK_FP=""; _MK_AFP=""
    [[ -f "$f" && ! -L "$f" ]] || return 1
    _MK_CREATED="$(sed -n 's/^volume_created=//p' "$f" | head -n1)"; _MK_FP="$(sed -n 's/^key_fingerprint=//p' "$f" | head -n1)"
    [[ -n "$_MK_CREATED" && "$_MK_FP" =~ ^[0-9a-f]{64}$ ]] || { _MK_CREATED=""; _MK_FP=""; return 1; }
    # Not validated: a damaged value equals no fingerprint, so it reads as lost, never as "not recorded".
    _MK_AFP="$(sed -n 's/^automate_key_fingerprint=//p' "$f" | head -n1)"
}

_nyia_audit_marker_write() {   # <volume created> <fingerprint> [automate fingerprint]
    local f tmp; f="$(_nyia_audit_dir)/marker"; tmp="$f.new.$$"
    { printf 'volume_created=%s\nkey_fingerprint=%s\n' "$1" "$2" && { [[ -z "${3:-}" ]] || printf 'automate_key_fingerprint=%s\n' "$3"; }; } > "$tmp" 2>/dev/null && mv -f -- "$tmp" "$f" 2>/dev/null || { rm -f -- "$tmp"; return 1; }
}

# _nyia_audit_image_check <image> - does the image fit this Nyia (R6)? rc 0 yes; 1 refused, the text says what was
# found and what to do; 2 Docker could not be asked. A refused image is never fetched again: the label would be the same.
_nyia_audit_image_check() {
    local -x LC_ALL=C
    local v found
    if ! v="$(_nyia_audit_docker image inspect -f '{{ index .Config.Labels "org.nyia.audit-contract" }}' "$1" 2>/dev/null)"; then
        _nyia_audit_docker image inspect "$1" >/dev/null 2>&1 || return 2
        v=""   # the image is here and has no labels at all
    fi
    [[ "$v" =~ ^[0-9]{1,4}$ ]] && (( 10#$v >= NYIA_AUDIT_CONTRACT )) && return 0
    found="its audit contract is '${v:0:40}'"; [[ -n "$v" && "$v" != "<no value>" ]] || found="it has no audit contract number"
    printf 'the audit image %s does not fit this Nyia: %s, this Nyia needs %s or higher (%s)' \
        "$(nyia_audit_image)" "${found//[^[:print:]]/?}" "$NYIA_AUDIT_CONTRACT" "$(_nyia_audit_remedy)"
    return 1
}

# _nyia_audit_state - prints new | adopt | ok | lost | no-image | refused | unread. A marker written at the first
# initialisation says what this host created; a volume that is gone, empty or holds another key is NEVER a first
# install. Plan 501: "lost" needs a confirmed absence (volume, or exit 3 = no key file) or another key; every
# other failure is "unread" and nothing is created or decided.
_nyia_audit_state() {
    local created fp vrc=0 frc=0 irc=0
    if ! _nyia_audit_docker image inspect "$(nyia_audit_image)" >/dev/null 2>&1; then   # no helper run without it
        _nyia_audit_daemon_answers && echo no-image || echo unread
        return
    fi
    _nyia_audit_image_check "$(nyia_audit_image)" >/dev/null || irc=$?   # before the first run that mounts the volume
    case "$irc" in 0) ;; 1) echo refused; return ;; *) echo unread; return ;; esac
    created="$(_nyia_audit_volume_created)" || vrc=$?
    (( vrc == 0 || vrc == 3 )) || { echo unread; return; }
    if _nyia_audit_marker_read; then
        (( vrc == 0 )) && [[ "$created" == "$_MK_CREATED" ]] || { echo lost; return; }
    else
        (( vrc == 0 )) || { echo new; return; }
    fi
    fp="$(_nyia_audit_key_fp)" || frc=$?
    if (( frc == 0 )) && [[ "$fp" =~ ^[0-9a-f]{64}$ ]]; then
        [[ -n "$_MK_FP" ]] || { echo adopt; return; }
        [[ "$fp" == "$_MK_FP" ]] && echo ok || echo lost
    elif (( frc == 3 )); then
        [[ -n "$_MK_FP" ]] && echo lost || echo new
    else
        echo unread
    fi
}

# Plan 493: the stream `automate`, asked only when the volume is known to be this host's. Prints new | adopt | ok |
# lost | unread, by the rules above: only "no key file" (3) or another key is lost.
_nyia_audit_auto_state() {
    local fp frc=0
    _nyia_audit_marker_read || true
    fp="$(_nyia_audit_run_helper ro /usr/local/bin/audit-read.sh fingerprint automate)" || frc=$?
    if (( frc == 0 )) && [[ "$fp" =~ ^[0-9a-f]{64}$ ]]; then
        [[ -n "$_MK_AFP" ]] || { echo adopt; return; }
        [[ "$fp" == "$_MK_AFP" ]] && echo ok || echo lost
    elif (( frc == 3 )); then
        [[ -n "$_MK_AFP" ]] && echo lost || echo new
    else
        echo unread
    fi
}

# Plan 493: put the socket of the outside writer back (also after a read that was killed). Safe to repeat; with no
# running collector there is nothing to do, so a failure is not one.
_nyia_audit_release() { _nyia_audit_docker exec "$NYIA_AUDIT_CONTAINER" /usr/local/bin/audit-hold.sh release >/dev/null 2>&1 || true; }
# rc 0 = the socket is away and the stream stands still.
_nyia_audit_hold() { timeout "$_NYIA_AUDIT_T_HOLD" docker exec "$NYIA_AUDIT_CONTAINER" /usr/local/bin/audit-hold.sh hold >/dev/null 2>&1; }

# --- start, first initialisation, replacement ---

_nyia_audit_collector_up() { [[ "$(_nyia_audit_docker inspect -f '{{.State.Running}} {{.Image}}' "$NYIA_AUDIT_CONTAINER" 2>/dev/null)" == "true $1" ]] && _nyia_audit_counters >/dev/null; }

_nyia_audit_start_collector() {   # <image id>
    local -a hard=(); local end
    mapfile -t hard < <(_nyia_audit_hardening)
    _nyia_audit_docker rm -f "$NYIA_AUDIT_CONTAINER" >/dev/null 2>&1 || true
    NYIA_LABEL_ARGS=(); declare -F nyia_container_label_args >/dev/null 2>&1 && nyia_container_label_args helper
    # Plan 493: the outside writer works with no Nyia session, so the collector comes back with Docker.
    # `nyia audit stop` still stops it (docker stop wins over this policy).
    _nyia_audit_docker run -d --name "$NYIA_AUDIT_CONTAINER" "${hard[@]}" --restart unless-stopped -v "$NYIA_AUDIT_AUTOMATE_VOLUME:/in/automate" ${NYIA_LABEL_ARGS[@]+"${NYIA_LABEL_ARGS[@]}"} "$1" >/dev/null 2>&1 || return 1   # by ID: the image that nyia_audit_ensure_locked compared, also when its name moves meanwhile
    end=$(( $(_nyia_audit_now_ms) + _NYIA_AUDIT_T_START * 1000 ))
    while :; do
        _nyia_audit_counters "$(_nyia_audit_left "$end")" >/dev/null && return 0
        (( $(_nyia_audit_now_ms) < end )) || return 1
        sleep "$_NYIA_AUDIT_POLL"
    done
}

# nyia_audit_ensure_locked - the collector runs, from the current image, over this host's own state.
# Sets NYIA_AUDIT_WHY on a failure. rc 0 ok, 10 lost state, 1 anything else.
nyia_audit_ensure_locked() {
    local img_id state created fp
    NYIA_AUDIT_WHY=""
    img_id="$(_nyia_audit_docker image inspect -f '{{.Id}}' "$(nyia_audit_image)" 2>/dev/null)" \
        || { NYIA_AUDIT_WHY="$(_nyia_audit_missing_text)"
             _nyia_audit_daemon_answers || NYIA_AUDIT_WHY="the audit state could not be read (Docker did not answer); try again"
             return 1; }
    state="$(_nyia_audit_state)"
    case "$state" in
        no-image) NYIA_AUDIT_WHY="$(_nyia_audit_missing_text)"; return 1 ;;
        refused) NYIA_AUDIT_WHY="$(_nyia_audit_image_check "$img_id")" || true; return 1 ;;
        lost) NYIA_AUDIT_WHY="audit state lost or changed (the volume or its key is not the one this host created; see docs/AUDIT_LOG.md)"; return "$_NYIA_AUDIT_RC_LOST" ;;
        unread) NYIA_AUDIT_WHY="the audit state could not be read (Docker or the key did not answer); try again"; return 1 ;;
        new)  _nyia_audit_docker volume create "$NYIA_AUDIT_VOLUME" >/dev/null 2>&1 \
                  && fp="$(_nyia_audit_run_helper rw /usr/local/bin/audit-init.sh)" && [[ "$fp" =~ ^[0-9a-f]{64}$ ]] \
                  || { NYIA_AUDIT_WHY="the first initialisation of the audit volume failed"; return 1; }
              created="$(_nyia_audit_volume_created)"
              _nyia_audit_marker_write "$created" "$fp" || { NYIA_AUDIT_WHY="the audit marker file cannot be written"; return 1; } ;;
        adopt) created="$(_nyia_audit_volume_created)"; fp="$(_nyia_audit_key_fp)"
              _nyia_audit_marker_write "$created" "$fp" || { NYIA_AUDIT_WHY="the audit marker file cannot be written"; return 1; } ;;
    esac
    _nyia_audit_release
    _nyia_audit_ensure_automate_locked || return $?
    _nyia_audit_collector_up "$img_id" && return 0
    _nyia_audit_start_collector "$img_id" || { NYIA_AUDIT_WHY="the audit collector did not start within ${_NYIA_AUDIT_T_START} s"; return 1; }
}

# Plan 493: the key of the second stream, created once (also over `keeper` history) and recorded in the marker.
# A lost one stops the whole audit, as a lost `keeper` key does: it is one volume that somebody changed.
_nyia_audit_ensure_automate_locked() {
    local state fp="" irc=0 lost="audit state lost or changed (the key of the automate stream is not the one this host created; see docs/AUDIT_LOG.md)"
    state="$(_nyia_audit_auto_state)"
    case "$state" in
        ok) return 0 ;;
        lost) NYIA_AUDIT_WHY="$lost"; return "$_NYIA_AUDIT_RC_LOST" ;;
        adopt) fp="$(_nyia_audit_run_helper ro /usr/local/bin/audit-read.sh fingerprint automate)" || irc=$? ;;
        new) fp="$(_nyia_audit_run_helper rw /usr/local/bin/audit-init.sh automate)" || irc=$?
            # 4 = a file of the stream is there and its key is not: history, never a new key over it
            (( irc != 4 )) || { NYIA_AUDIT_WHY="$lost"; return "$_NYIA_AUDIT_RC_LOST"; } ;;
        *) NYIA_AUDIT_WHY="the audit state could not be read (Docker or the key did not answer); try again"; return 1 ;;
    esac
    (( irc == 0 )) && [[ "$fp" =~ ^[0-9a-f]{64}$ ]] || { NYIA_AUDIT_WHY="the initialisation of the automate audit stream failed"; return 1; }
    _nyia_audit_marker_read && _nyia_audit_marker_write "$_MK_CREATED" "$_MK_FP" "$fp" \
        || { NYIA_AUDIT_WHY="the audit marker file cannot be written"; return 1; }
}

# nyia_audit_probe_locked - ready only when a probe record is proven written (R5). Needs the launch id.
nyia_audit_probe_locked() { _nyia_audit_window_locked "$(nyia_audit_record probe)"; }

# _nyia_audit_must_fetch - 0 when the image is ours and Docker confirms that it is not on this computer.
_nyia_audit_must_fetch() {
    [[ "$(_nyia_audit_kind)" == ours ]] || return 1
    ! _nyia_audit_docker image inspect "$(nyia_audit_image)" >/dev/null 2>&1 && _nyia_audit_daemon_answers
}

# _nyia_audit_fetch_locked <deadline ms> - fetch our image when it is missing, within what is left of the limit.
# Asked again under the lock: another launch may have fetched it meanwhile. rc 1 sets NYIA_AUDIT_WHY. The output goes
# to a file, not a pipe: a child of docker that outlives the limit would keep a pipe, and this launch, waiting.
_nyia_audit_fetch_locked() {
    local -x LC_ALL=C
    local ref left log why rc=0
    _nyia_audit_must_fetch || return 0
    ref="$(nyia_audit_image)"; left=$(( ($1 - $(_nyia_audit_now_ms)) / 1000 ))
    (( left >= 1 )) || { NYIA_AUDIT_WHY="the audit image was not fetched within ${_NYIA_AUDIT_T_FETCH} s (the next launch tries again)"; return 1; }
    log="$(mktemp 2>/dev/null)" || { NYIA_AUDIT_WHY="no temporary file for the fetch of the audit image"; return 1; }
    printf 'Nyia Keeper: audit log: fetching the audit image %s (once per Nyia version)...\n' "$ref" >&2
    (   # ${fd} is nyia_audit_with_lock's: a child of docker that outlives the limit must not keep the audit lock
        [[ -z "${fd:-}" ]] || exec {fd}>&-
        exec timeout --foreground -k 1 "$left" docker pull --quiet "$ref"
    ) >"$log" 2>&1 </dev/null || rc=$?
    why="$(tail -n 1 "$log")"; rm -f -- "$log"
    (( rc != 0 )) || return 0
    if (( rc == 124 || rc == 137 )); then why="not within ${_NYIA_AUDIT_T_FETCH} s"; fi
    why="${why#Error response from daemon: }"; (( ${#why} <= 160 )) || why="...${why: -160}"   # Docker says the cause last
    why="${why//[^[:print:]]/?}"   # part of it is the registry's own text: no control characters on this terminal
    NYIA_AUDIT_WHY="the audit image $ref could not be fetched: $why (the next launch tries again)"
    return 1
}

# nyia_audit_ready - ensure the collector and prove it with one probe, all under the lock. rc 0 ready.
# NYIA_AUDIT_WHY names the failure. A lock that was not taken in time is a failure too, never a hang.
nyia_audit_ready() {
    local rc=0 end busy="the audit lock is busy" _NYIA_AUDIT_T_LOCK="$_NYIA_AUDIT_T_LOCK"
    end=$(( $(_nyia_audit_now_ms) + _NYIA_AUDIT_T_FETCH * 1000 ))   # taken once, before the wait for the lock
    if _nyia_audit_must_fetch; then   # another launch may be fetching it under the lock: wait for that one
        _NYIA_AUDIT_T_LOCK="$(_nyia_audit_left "$end")"
        busy="another launch did not finish fetching the audit image within ${_NYIA_AUDIT_T_FETCH} s"
    fi
    nyia_audit_with_lock _nyia_audit_ready_locked "$end" || rc=$?
    (( rc == 9 )) && NYIA_AUDIT_WHY="$busy"
    [[ $rc -eq 0 || -n "${NYIA_AUDIT_WHY:-}" ]] || NYIA_AUDIT_WHY="the audit log is not available"
    return "$rc"
}
_nyia_audit_ready_locked() {   # <deadline ms of the fetch step>
    _nyia_audit_fetch_locked "$1" || return 1
    nyia_audit_ensure_locked || return $?
    nyia_audit_probe_locked || { NYIA_AUDIT_WHY="the collector did not show the probe record as written"; return 1; }
}

# nyia_audit_send <record> - one record, own lock window. rc 0 = proven written.
nyia_audit_send() { nyia_audit_with_lock _nyia_audit_window_locked "$1"; }
