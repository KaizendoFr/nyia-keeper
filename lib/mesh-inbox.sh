#!/usr/bin/env bash
# SPDX-License-Identifier: AGPL-3.0-or-later OR Proprietary
# Copyright (c) 2024 Nyia Keeper Contributors
#
# Plan 369a: the REVIEWER's side of the split spool (see lib/reviewer-spool.sh for the layout).
#
# The reviewer's inbox is READ-ONLY to it; only the PLAN SCREEN of this reviewer writes there (Plan
# 439), and only after an `allow` or a `suspicious`. One inbox entry is ONE file carrying the exact
# bytes that were screened; it says nothing of the verdict:
#
#   inbox/<r>/<id>.json      {"schema":"nyia-inbox-1","id","from","to","kind":"plan-review","plan",
#                             "sha256","bytes_b64","screened_at","policy","detector","prompt_sha"}
#   verdicts/<sha>.<r>.json  {"sha256","verdict":"allow|suspicious|block","policy","detector",
#                             "prompt_sha","attempt","screened_at"}
#
# The reviewer:
#   - takes an entry it has not acked (it cannot delete or rename in its inbox);
#   - acks it by EXCLUSIVE create of acks/<r>/<id> BEFORE serving (at-most-once: a crash strands the
#     task, it is never served twice); the plan screen removes acked entries;
#   - reviews ONLY the entry's bytes, after checking sha256(bytes) == entry.sha256 and that its plan
#     screen's verdict for that sha is `allow` or `suspicious` under the detector identity this image
#     pins (R8: policy, detector, prompt digest; lib/mesh-sentinel.sh);
#   - publishes its progress as reviews/<r>/<id>.status: `state=<word> cause=<code>` (fixed words only);
#   - hands the review back through outbox/<r>/<id>/ (Plan 439 R15) and writes nothing into the project.
#
# A part of lib/mesh.sh (sourced by it, shipped with it). The load guard must not be settable from
# the environment — same rule and same reasoning as the other parts.
if [[ -n "${_NYIA_MESH_INBOX_SH_LOADED:-}" ]]; then
    if [[ -r "/proc/$$/environ" ]] && grep -qaz '^_NYIA_MESH_INBOX_SH_LOADED=' "/proc/$$/environ" 2>/dev/null; then
        printf 'ERROR: mesh inbox: _NYIA_MESH_INBOX_SH_LOADED arrived from the environment - refusing to skip load\n' >&2
        return 1
    fi
    return 0
fi
_NYIA_MESH_INBOX_SH_LOADED=1

readonly MIB_SCHEMA="nyia-inbox-1"
readonly MIB_ENTRY_MAX_BYTES=98304      # 64 KiB plan, base64 (~87 KiB) + fields
readonly MIB_PLAN_MAX_BYTES=65536       # = the sentinel's MAX_BYTES
readonly MIB_VERDICT_MAX_BYTES=4096
readonly MIB_SCAN_MAX=500               # inbox names looked at per scan, whatever the directory holds
# The status line's two closed word lists live in lib/mesh-sentinel.sh, shared with the review screen
# that relays them and with the session's MCP server (Plan 439 R6, R26).
# Plan 504 R3, R7: the life sign (worker.status) is written at once when its state changes, else every
# MIB_SIGN_SECONDS. While ONE entry is served a loop writes it, for at most MIB_SIGN_END_SECONDS: longer than
# the screening calls and the review call together may take, so a worker that hangs anywhere else falls silent.
# = mesh_mcp.py WORKER_STALE and lib/ps-commands.sh: a sign of 60 seconds or older means gone.
readonly MIB_SIGN_SECONDS=10
readonly MIB_SIGN_END_SECONDS=3600
readonly MIB_COPY_TRIES=3               # Plan 504 R5: tries to copy an entry before it is acked
readonly MIB_STATES="$MESH_STATUS_STATES"
readonly MIB_CAUSES="$MESH_STATUS_CAUSES"
readonly MIB_WORKER_EXITS="$MESH_WORKER_EXIT_CAUSES"
# An attached worker's restarts (Plan 381 R4). Fixed: never read from the environment.
readonly MIB_RESTART_PAUSE_SECONDS=2 MIB_FAST_RUN_SECONDS=60 MIB_FAST_RUNS_MAX=3

_mib_err() { if declare -f _mesh_err >/dev/null 2>&1; then _mesh_err "$*"; else printf 'ERROR: %s\n' "$*" >&2; fi; }

# Copy a REGULAR file (never through a symlink, never a FIFO) of at most <max> bytes to <dest>.
# Open-then-prove: the descriptor is opened first, then proven to be the regular file the path names,
# and only the descriptor is read. Returns 2 when the path is not a regular file, 3 when over <max>.
_mib_read_regular() {   # <path> <max bytes> <dest>
    local path="$1" max="$2" dest="$3" rc=0 size
    [[ -L "$path" || -p "$path" || ! -f "$path" ]] && return 2
    {
        if [[ -L "$path" || ! -f /dev/fd/9 || ! "$path" -ef /dev/fd/9 ]]; then rc=2
        else head -c "$((max + 1))" <&9 > "$dest" || rc=1
        fi
    } 9< "$path" || rc=1
    (( rc == 0 )) || return "$rc"
    size=$(wc -c < "$dest") || return 1
    (( size <= max )) || return 3
}

# The first entry id in inbox/<r>/ that has no ack, by name order (ids start with a UTC timestamp).
# Dot-names (the sentinel's temporaries) and anything not shaped like an entry are skipped.
mesh_inbox_next() {   # <spool root> <reviewer>  -> prints an id, returns 1 when none
    local root="$1" r="$2" name id
    [[ "$r" =~ $MESH_PARTY_RE ]] || { _mib_err "mesh inbox: invalid reviewer: $r"; return 1; }
    while IFS= read -r name; do
        id="${name%.json}"
        [[ "$name" == "$id.json" && "$id" =~ $MESH_ID_RE ]] || continue
        [[ -e "$root/acks/$r/$id" || -L "$root/acks/$r/$id" ]] && continue
        printf '%s' "$id"; return 0
    done < <(LC_ALL=C find "$root/inbox/$r" -mindepth 1 -maxdepth 1 -type f -name '*.json' ! -name '.*' \
                 -printf '%f\n' 2>/dev/null | head -n "$MIB_SCAN_MAX" | LC_ALL=C sort)
    return 1
}

# Claim an entry: exclusive create of acks/<r>/<id> (noclobber = O_EXCL). Fails if anyone acked first.
mesh_inbox_ack() {   # <spool root> <reviewer> <id>
    local root="$1" r="$2" id="$3"
    [[ "$r" =~ $MESH_PARTY_RE && "$id" =~ $MESH_ID_RE ]] || { _mib_err "mesh inbox: bad ack target"; return 1; }
    ( set -C; : > "$root/acks/$r/$id" ) 2>/dev/null
}

# Publish one status line: reviews/<r>/<id>.status, written tmp + rename. The session does not mount
# this directory (R26): the review screen relays the line into status/<r>/, and only when it is of
# this exact shape with both words from the closed lists. No path travels here any more: where a
# review is, and whether it may be read, is the review screen's record.
mesh_status_write() {   # <spool root> <reviewer> <id> <state> <cause>
    local root="$1" r="$2" id="$3" state="$4" cause="$5" dir tmp
    [[ "$r" =~ $MESH_PARTY_RE && "$id" =~ $MESH_ID_RE ]] || { _mib_err "mesh status: bad target"; return 1; }
    [[ -n "$state" && -n "$cause" && "$state$cause" != *[[:space:]]* && " $MIB_STATES " == *" $state "* && " $MIB_CAUSES " == *" $cause "* ]] \
        || { _mib_err "mesh status: invalid state/cause: $state/$cause"; return 1; }
    dir="$root/reviews/$r"
    tmp=$(mktemp "$dir/.status.XXXXXX") || { _mib_err "mesh status: cannot write in $dir"; return 1; }
    printf 'state=%s cause=%s\n' "$state" "$cause" > "$tmp" && mv -f "$tmp" "$dir/$id.status" \
        || { rm -f "$tmp"; _mib_err "mesh status: cannot publish $id"; return 1; }
}

# The reviewer's liveness for the session (369c review H4): reviews/<r>/worker.status, tmp + rename.
# up = polling; busy = serving one review (can take many minutes: the session allows a longer silence,
# code review S1); exit = stopped, with the cause.
mesh_worker_status_write() {   # <spool root> <reviewer> <up|busy|exit> <cause>
    local dir="$1/reviews/$2" tmp
    [[ "$2" =~ $MESH_PARTY_RE && ( "$3" == up || "$3" == busy || "$3" == exit ) && ( "$4" == none || " $MIB_WORKER_EXITS " == *" $4 "* ) ]] || return 1
    tmp=$(mktemp "$dir/.worker.XXXXXX") 2>/dev/null || return 1
    printf 'ts=%s state=%s cause=%s\n' "$(date +%s)" "$3" "$4" > "$tmp" && mv -f "$tmp" "$dir/worker.status" || { rm -f "$tmp"; return 1; }
}

# `up`, at most every MIB_SIGN_SECONDS (or at once after anything else was written: _MIB_UP_AT is then empty).
_mib_sign_up() {   # <spool root> <reviewer>
    [[ -n "${_MIB_UP_AT:-}" ]] && (( SECONDS >= _MIB_UP_AT && SECONDS - _MIB_UP_AT < MIB_SIGN_SECONDS )) && return 0
    mesh_worker_status_write "$1" "$2" up none && _MIB_UP_AT=$SECONDS
}

# The life sign while one entry is served: `busy` now, then every MIB_SIGN_SECONDS from a process of its own,
# until _mib_sign_busy_stop, the end of the worker's process, or the time limit. The wait is a `read` on a pipe
# nobody writes to: no `sleep` is left behind when the loop is killed.
_mib_sign_busy_start() {   # <spool root> <reviewer>
    local root="$1" r="$2" owner="$BASHPID" every="$MIB_SIGN_SECONDS" limit="$MIB_SIGN_END_SECONDS"
    # For the tests: shorter only, never longer.
    [[ "${MIB_SIGN_SECONDS_TEST:-}" =~ ^[1-9]$ ]] && every="$MIB_SIGN_SECONDS_TEST"
    [[ "${MIB_SIGN_END_SECONDS_TEST:-}" =~ ^[0-9]{1,3}$ ]] && limit="$MIB_SIGN_END_SECONDS_TEST"
    _MIB_UP_AT=""
    mesh_worker_status_write "$root" "$r" busy none || true
    (
        trap - TERM INT
        end=$((SECONDS + limit))
        exec {never}<> <(:) || exit 0
        while (( SECONDS < end )); do
            read -r -t "$every" -u "$never" _ || true
            (( SECONDS < end )) && kill -0 "$owner" 2>/dev/null || exit 0
            mesh_worker_status_write "$root" "$r" busy none || true
        done
    ) </dev/null >/dev/null 2>&1 &
    _MIB_SIGN_PID=$!
}
_mib_sign_busy_stop() {   # ends the loop of _mib_sign_busy_start, whether it still runs or not
    [[ -n "${_MIB_SIGN_PID:-}" ]] || return 0
    kill -KILL "$_MIB_SIGN_PID" 2>/dev/null || true
    wait "$_MIB_SIGN_PID" 2>/dev/null || true  # nothing it writes can come after the next `up` or `exit`
    _MIB_SIGN_PID=""
    return 0
}

# Does the record of THIS reviewer's plan screen for <sha> say the bytes were let through (allow, or
# suspicious: delivered with a flag the reviewer is not told), under the DETECTOR IDENTITY this image
# pins (Plan 439 R8)? The plan screen of reviewer <r> runs <r>'s own CLI, so the identity is
# plan policy + cli:<r> + the plan prompt's digest, all three from lib/mesh-sentinel.sh. A record of
# any other identity never matches: another policy, another detector, another prompt, and so every
# Shieldstral record (policy plan-danger-*, model_sha, threshold, no detector field).
_mib_verdict_allows() {   # <spool root> <sha> <scratch file> <reviewer>
    local root="$1" sha="$2" tmp="$3" r="${4:-}" ident policy detector prompt
    declare -f mesh_screen_identity >/dev/null 2>&1 || return 1
    ident=$(mesh_screen_identity plan "$r" 2>/dev/null) || return 1
    read -r policy detector prompt <<< "$ident"
    [[ -n "$policy" && "$detector" == "cli:$r" && "$prompt" =~ ^[0-9a-f]{64}$ ]] || return 1
    _mib_read_regular "$root/verdicts/$sha.$r.json" "$MIB_VERDICT_MAX_BYTES" "$tmp" || return 1
    jq -e --arg s "$sha" --arg p "$policy" --arg d "$detector" --arg ps "$prompt" \
        'type=="object" and .sha256==$s and (.verdict=="allow" or .verdict=="suspicious")
         and .policy==$p and .detector==$d and .prompt_sha==$ps' "$tmp" >/dev/null 2>&1
}

_mib_fail() { MIB_CAUSE="$1"; _mib_err "mesh inbox: $2"; return 1; }

# Read and validate the entry's fields (fixed shape, no free text). Sets MIB_FROM MIB_KIND MIB_PLAN MIB_SHA.
_mib_entry_fields() {   # <entry copy> <reviewer> <id>
    local f="$1" r="$2" id="$3" line
    line=$(jq -r --arg sc "$MIB_SCHEMA" --arg id "$id" --arg to "$r" \
        'if type=="object" and .schema==$sc and .id==$id and .to==$to and .kind=="plan-review"
            and (.from|type)=="string" and (.plan|type)=="string" and (.sha256|type)=="string"
            and (.bytes_b64|type)=="string"
         then [.from,.kind,.plan,.sha256] | join(" ") else empty end' "$f" 2>/dev/null)
    read -r MIB_FROM MIB_KIND MIB_PLAN MIB_SHA <<< "$line"
    [[ "$MIB_FROM" =~ $MESH_PARTY_RE && "$MIB_PLAN" =~ ^[0-9]+[a-z]?$ && "$MIB_SHA" =~ ^[0-9a-f]{64}$ ]]
}

# Decode the scored bytes into <stage>/screened/<sha> (the location mesh_serve_task binds to) and prove
# they hash to the entry's sha. Never re-reads the inbox.
_mib_decode_bytes() {   # <entry copy> <stage>
    local f="$1" stage="$2" snap size
    mkdir -p "$stage/screened" || return 1
    snap="$stage/screened/$MIB_SHA"
    rm -f "$snap" || return 1                       # a previous take's 0444 copy
    jq -j '.bytes_b64' "$f" 2>/dev/null | base64 -d > "$snap" 2>/dev/null || return 1
    size=$(wc -c < "$snap") || return 1
    (( size > 0 && size <= MIB_PLAN_MAX_BYTES )) || return 1
    [[ "$(_mesh_sha256 "$snap")" == "$MIB_SHA" ]] || return 1
    chmod 0444 "$snap" 2>/dev/null || true
    MIB_SNAP="$snap"
}

# The envelope the existing serve + artifact code reads, rebuilt from validated fields only. Its
# payload_ref names the plan in THIS project (where the review artifact is filed); the bytes reviewed
# are the entry's, never that file's.
_mib_build_envelope() {   # <stage> <reviewer> <id> <base>
    local stage="$1" r="$2" id="$3" base="$4" ref
    ref=$(_mesh_resolve_plan "$MIB_PLAN" "$base" 2>/dev/null) || return 1
    MIB_ENV="$stage/$id.json"
    jq -n --arg s "$MESH_SCHEMA_VERSION" --arg id "$id" --arg f "$MIB_FROM" --arg t "$r" \
          --arg k "$MIB_KIND" --arg pr "$ref" \
          '{schema_version:$s,id:$id,from:$f,to:$t,kind:$k,title:"",rounds:1,status:"running",payload_ref:$pr}' \
          > "$MIB_ENV" || return 1
    mesh_validate_envelope "$MIB_ENV" "$base" >/dev/null 2>&1
}

# Take one entry: copy it privately, validate, decode, verify against the plan screen's verdict, rebuild
# the envelope. On success sets MIB_SNAP MIB_SHA MIB_ENV MIB_PLAN MIB_FROM; on failure MIB_CAUSE (a
# fixed code for the status record). No command substitution around it: the variables must survive.
mesh_inbox_take() {   # <spool root> <reviewer> <id> <stage dir> <base = project .nyiakeeper>
    local root="$1" r="$2" id="$3" stage="$4" base="$5" copy rc=0
    MIB_CAUSE="" MIB_SNAP="" MIB_SHA="" MIB_ENV="" MIB_PLAN="" MIB_FROM="" MIB_KIND=""
    [[ -d "$stage" && ! -L "$stage" ]] || { _mib_fail internal "no private stage dir"; return 1; }
    copy="$stage/$id.entry"
    # Already copied by _mib_copy_entry, before the ack? Then that copy is the entry.
    [[ -f "$copy" && ! -L "$copy" ]] || _mib_read_regular "$root/inbox/$r/$id.json" "$MIB_ENTRY_MAX_BYTES" "$copy" || rc=$?
    case "$rc" in 0) ;; 3) _mib_fail entry-too-large "$id is over the size cap"; return 1 ;;
        *) _mib_fail entry-unreadable "$id is not a readable regular file"; return 1 ;; esac
    _mib_entry_fields "$copy" "$r" "$id"     || { _mib_fail entry-malformed "$id has a malformed entry"; return 1; }
    _mib_decode_bytes "$copy" "$stage"       || { _mib_fail sha-mismatch "$id: bytes do not match the scored sha"; return 1; }
    _mib_verdict_allows "$root" "$MIB_SHA" "$stage/$id.verdict" "$r" \
        || { _mib_fail not-allowed "$id: no plan-screen verdict lets these bytes through under this image's detector identity"; return 1; }
    _mib_build_envelope "$stage" "$r" "$id" "$base" \
        || { _mib_fail plan-not-found "$id: plan $MIB_PLAN is not in this project"; return 1; }
}

# --- the reviewer's loop on the split spool ---------------------------------------------------

# Record, then publish the status (record-before-act). $1 log dir, $2 root, $3 reviewer, $4 id,
# $5 state, $6 cause, $7 audit text.
_mib_finish() {
    local sev=INFO
    [[ "$5" == done ]] || sev=WARN
    _mesh_audit "$1" "$4" "$sev" mesh.task.finished "$7" || return 1
    mesh_status_write "$2" "$3" "$4" "$5" "$6" || _mesh_audit "$1" "$4" ERROR mesh.task.status_write_failed "worker: status write FAILED ($5/$6)" || true
}

# Serve ONE acked entry from <stage>. The bytes reviewed and signed are the entry's (MIB_SNAP/MIB_SHA).
# $1 assistant, $2 base, $3 root, $4 log dir, $5 id, $6 stage, $7 budget.
_mib_serve_one() {
    local a="$1" base="$2" root="$3" log="$4" id="$5" stage="$6" budget="$7" result
    mesh_status_write "$root" "$a" "$id" reviewing none || true
    if ! mesh_sentinel_screen "$MIB_SNAP" "$a" "$base" "${_MIB_SCREEN_MODEL:-}"; then
        _mib_finish "$log" "$root" "$a" "$id" quarantined content-sentinel \
            "screen refused: sentinel denied or unavailable${_MESH_SENTINEL_CAUSE:+ ($_MESH_SENTINEL_CAUSE)}"
        return 0
    fi
    mesh_verify_snapshot "$MIB_SNAP" "$MIB_SHA" \
        || { _mib_finish "$log" "$root" "$a" "$id" failed snapshot-changed "worker: snapshot changed after screening"; return 0; }
    # Plan 439 R14: the CLI's raw output lives in results/<r>/, which no other container mounts.
    result="$root/results/$a/$id.result.json"
    if ! mesh_serve_task "$MIB_SNAP" "$MIB_SHA" "$MIB_KIND" "$a" "$result" "$budget" "$stage"; then
        _mib_finish "$log" "$root" "$a" "$id" failed serve-failed "worker: serve failed"; return 0
    fi
    local round cause=none
    # Plan 439 R15: handed back through the outbox, never written into the project. The status
    # `screening` says the review now waits for the review screen.
    if round=$(mesh_write_review_outbox "$MIB_ENV" "$result" "$base" "$MIB_SHA" "${_MESH_RESULT_SHA:-}" "$root"); then
        _mesh_audit "$log" "$id" INFO mesh.task.served "worker: served -> screening (round ${round%%$'\n'*} handed to the review screen)" || return 1
        # Plan 432 R9: delivered, but never as a clean review when a command it tried was blocked.
        if [[ "$a" == codex ]] && mesh_codex_command_blocked "$result" "${_MESH_SERVE_ERR:-}"; then
            cause=reviewer-command-blocked
            _mesh_audit "$log" "$id" WARN mesh.task.command_blocked "worker: the review tried a command the host blocked (cause=$cause)" || return 1
        fi
        mesh_status_write "$root" "$a" "$id" screening "$cause" || true
    else
        _mib_finish "$log" "$root" "$a" "$id" failed artifact-failed "worker: served but the review could not be handed back"
    fi
}

# Outbox housekeeping (R24), by NAME only. At the reviewer's start an entry without its `ready` marker
# is what a killed hand-back left: the review screen ignores it for ever, so it is removed (its round
# claim stays used). An entry whose review verdict is on record has been copied by the review screen
# and is removed too. $1 root, $2 reviewer, $3 "start" (also remove unfinished entries) or "".
_mib_outbox_sweep() {
    local root="$1" r="$2" start="${3:-}" d id
    for d in "$root/outbox/$r"/*/; do
        d="${d%/}"; id="${d##*/}"
        [[ -d "$d" && ! -L "$d" && "$id" =~ $MESH_ID_RE ]] || continue
        if [[ -f "$root/verdicts-review/$id.json" && ! -L "$root/verdicts-review/$id.json" ]] \
           || { [[ -n "$start" ]] && [[ ! -e "$d/ready" && ! -L "$d/ready" ]]; }; then
            rm -rf "${d:?}"
        fi
    done
    return 0
}

# Plan 504 R5: copy the entry into the private stage directory BEFORE the ack. The plan screen removes an
# acked entry at any moment, so a copy made after the ack could find nothing, and an acked id is never taken
# again. 0 = copied; 1 = not (no partial copy is left; mesh_inbox_take then names the cause); 2 = the entry is gone.
_mib_copy_entry() {   # <root> <reviewer> <id> <stage>
    local src="$1/inbox/$2/$3.json" copy="$4/$3.entry" try rc
    for (( try = 1; try <= MIB_COPY_TRIES; try++ )); do
        rc=0; _mib_read_regular "$src" "$MIB_ENTRY_MAX_BYTES" "$copy" || rc=$?
        (( rc != 0 )) || return 0
        rm -f "$copy"
        [[ -e "$src" || -L "$src" ]] || return 2
        (( rc != 3 )) || return 1                                  # over the size cap: final
        (( try == MIB_COPY_TRIES )) || _mesh_sleep 1
    done
    return 1
}

# Copy, ack, serve one id. Returns 1 only when the loop must stop (audit sink broken).
# Logs a codex login that was renewed while this entry was served (lib/mesh.sh, _mesh_login_watch).
_mib_login_note() {   # <log dir> <id>
    local note="${_MESH_LOGIN_NOTE:-}"; _MESH_LOGIN_NOTE=""
    case "$note" in
        alone)    _mesh_audit "$1" "$2" INFO mesh.login.renewed "worker: $MESH_LOGIN_ALONE_TEXT" ;;
        together) _mesh_audit "$1" "$2" WARN mesh.login.renewed_together "worker: $MESH_LOGIN_TOGETHER_TEXT" ;;
    esac
}
_mib_handle() {   # <assistant> <base> <root> <log dir> <id> <budget>
    local a="$1" base="$2" root="$3" log="$4" id="$5" budget="$6" stage="" rc=0
    if stage=$(_mesh_stage_dir "$base"); then
        _mib_copy_entry "$root" "$a" "$id" "$stage" || rc=$?
        if (( rc == 2 )); then rm -rf "${stage:?}"; return 0; fi   # removed meanwhile: nothing to serve
        rc=0
    else
        stage=""
    fi
    # ACK BEFORE SERVING (at-most-once): whatever happens next, this id is never taken again. An ack that fails
    # although none exists (read-only dir, disk full) is NOT "already acked": the same id would come back
    # at once and burn every task slot (code review S4) - stop instead.
    if ! mesh_inbox_ack "$root" "$a" "$id"; then
        [[ -z "$stage" ]] || rm -rf "${stage:?}"
        if [[ -e "$root/acks/$a/$id" || -L "$root/acks/$a/$id" ]]; then
            _mesh_audit "$log" "$id" INFO mesh.task.already_acked "worker: already acked - skipped"; return $?
        fi
        _mesh_audit "$log" "$id" ERROR mesh.task.ack_failed "worker: ack FAILED (acks/ not writable?) - stopping" || true
        _MIB_STOP=error; return 1
    fi
    [[ -n "$stage" ]] || { _mib_finish "$log" "$root" "$a" "$id" failed internal "worker: no private stage dir"; return $?; }
    _mib_sign_busy_start "$root" "$a"
    if mesh_inbox_take "$root" "$a" "$id" "$stage" "$base"; then
        _mesh_audit "$log" "$id" INFO mesh.task.taken "worker: took plan $MIB_PLAN sha $MIB_SHA from $MIB_FROM" || rc=1
        (( rc )) || _mib_serve_one "$a" "$base" "$root" "$log" "$id" "$stage" "$budget" || rc=1
    else
        _mib_finish "$log" "$root" "$a" "$id" refused "${MIB_CAUSE:-internal}" "worker: entry refused (${MIB_CAUSE:-internal})" || rc=1
    fi
    _mib_sign_busy_stop
    _mib_login_note "$log" "$id" || rc=1
    rm -rf "${stage:?}"
    return "$rc"
}

# Is this worker launcher-attached? Exactly "1", set by the host only for a --reviewer peer (Plan 381).
_mib_attached() { [[ "${NYIA_MESH_ATTACHED:-}" == "1" ]]; }

# ONE bounded run: tasks, minutes and idle time exactly like the old loop; reads only the read-only
# inbox; writes only its acks, its reviews and its log. It never writes the TERMINAL status line: it
# sets _MIB_EXIT_WHY and returns 0 only for a bounded end (idle, max-tasks, max-minutes) whose last
# audit line was written, so the caller decides what worker.status says (Plan 381 R1, R3).
mesh_inbox_worker_run() {   # <assistant> <base> <root> <log dir> <run number>
    local a="$1" base="$2" root="$3" log="$4" n="$5" max_tasks max_min idle_s poll_s budget start now last id processed=0 why=""
    _MIB_EXIT_WHY=error
    max_tasks=$(_mesh_clamp_int "${MESH_MAX_TASKS:-5}"      5   "$MESH_CEIL_MAX_TASKS")
    max_min=$(_mesh_clamp_int   "${MESH_MAX_MINUTES:-60}"   60  "$MESH_CEIL_MAX_MINUTES")
    idle_s=$(_mesh_clamp_int    "${MESH_IDLE_SECONDS:-600}" 600 "$MESH_CEIL_IDLE_SECONDS")
    poll_s=$(_mesh_clamp_int    "${MESH_POLL_SECONDS:-2}"   2   60)
    budget=$(_mesh_clamp_int    "${MESH_BUDGET_USD:-2}"     2   "$MESH_CEIL_BUDGET_USD")
    # 0 minutes would end every attached run at once and trip the restart-loop guard (Plan 381 R4).
    _mib_attached && (( max_min < 1 )) && max_min=1
    start=$(_mesh_now); last=$start
    _MIB_UP_AT=""; _mib_sign_up "$root" "$a" || true
    _mesh_audit "$log" "-" INFO mesh.worker.start "worker($a): start max_tasks=$max_tasks max_min=$max_min idle=${idle_s}s run=$n" \
        || { _MIB_EXIT_WHY=audit-broken; return 1; }
    while true; do
        [[ -z "${_MESH_AUDIT_BROKEN:-}" ]] || break      # never work untraced (313g R10 cl.3)
        now=$(_mesh_now)
        _mib_sign_up "$root" "$a" || true
        (( processed >= max_tasks )) && { why=max-tasks; _mesh_audit "$log" "-" INFO mesh.worker.stop "worker: max-tasks reached"; break; }
        (( now - start >= max_min * 60 )) && { why=max-minutes; _mesh_audit "$log" "-" INFO mesh.worker.stop "worker: max-minutes reached"; break; }
        if ! id=$(mesh_inbox_next "$root" "$a"); then
            (( now - last >= idle_s )) && { why=idle; _mesh_audit "$log" "-" INFO mesh.worker.stop "worker: idle drained"; break; }
            _mesh_sleep "$poll_s"; continue
        fi
        processed=$((processed + 1)); last=$(_mesh_now)
        _MIB_STOP=""
        _mib_handle "$a" "$base" "$root" "$log" "$id" "$budget" || { why="${_MIB_STOP:-audit-broken}"; break; }
        _mib_outbox_sweep "$root" "$a"
    done
    _MIB_EXIT_WHY="${why:-error}"
    [[ -z "${_MESH_AUDIT_BROKEN:-}" ]] || _MIB_EXIT_WHY=audit-broken
    _mesh_audit "$log" "-" INFO mesh.worker.exit "worker($a): exit processed=$processed why=$_MIB_EXIT_WHY run=$n" || true
    [[ -z "${_MESH_AUDIT_BROKEN:-}" ]] || { _MIB_EXIT_WHY=audit-broken; _mesh_err "mesh worker: this run was UNAUDITABLE"; return 1; }
    case "$_MIB_EXIT_WHY" in idle|max-tasks|max-minutes) return 0 ;; esac
    return 1
}

# Count a run that ended within MIB_FAST_RUN_SECONDS; prints the new streak (0 after a slow run).
_mib_fast_streak() {   # <streak> <run start epoch>
    if (( $(_mesh_now) - $2 < MIB_FAST_RUN_SECONDS )); then echo $(( $1 + 1 )); else echo 0; fi
}

# End the worker: the ONE place the terminal status line is written, after the decision (Plan 381 R3).
_mib_worker_end() {   # <root> <assistant> <why>   (always 0: the caller returns its own code)
    mesh_worker_status_write "$1" "$2" exit "$3" || true
}

# The worker: one bounded run, or, for a launcher-attached reviewer, a new bounded run each time one
# ends cleanly, so the reviewer lives as long as the session that launched it (Plan 381; the owner's
# rule: "a reviewer must not die while the base nyia assistant is running"). Each run keeps the full
# per-run bounds; there is no limit per session (the provider account is the bound). Teardown stops the
# container. $1 assistant, $2 base, $3 spool root.
mesh_inbox_worker_loop() {
    local a="$1" base="$2" root="$3" log n=1 rc fast=0 t0
    [[ "$a" =~ $MESH_PARTY_RE ]] || { _mib_err "mesh worker: invalid assistant: $a"; return 1; }
    _mesh_require_jq || return 1
    log="$root/log/$a"
    # Plan 444 R4: the screen model of this reviewer's supplier, read ONCE, passed to the reader gate.
    _MIB_SCREEN_MODEL="${NYIA_MESH_SCREEN_MODEL:-}"
    _mib_outbox_sweep "$root" "$a" start
    while true; do
        _MESH_AUDIT_BROKEN=""
        mesh_audit_preflight "$log" || { _mib_worker_end "$root" "$a" audit-broken; return 1; }
        t0=$(_mesh_now); rc=0
        mesh_inbox_worker_run "$a" "$base" "$root" "$log" "$n" || rc=$?
        if (( rc != 0 )) || ! _mib_attached; then _mib_worker_end "$root" "$a" "$_MIB_EXIT_WHY"; return "$rc"; fi
        fast=$(_mib_fast_streak "$fast" "$t0")
        if (( fast >= MIB_FAST_RUNS_MAX )); then
            _mesh_audit "$log" "-" ERROR mesh.worker.restart_loop "worker($a): $fast runs in a row ended within ${MIB_FAST_RUN_SECONDS}s - stopping (restart-loop)" || true
            _mib_worker_end "$root" "$a" restart-loop; return 1
        fi
        _mesh_audit "$log" "-" INFO mesh.worker.restart "worker($a): run $n ended ($_MIB_EXIT_WHY), starting run $((n + 1))" \
            || { _mib_worker_end "$root" "$a" audit-broken; return 1; }
        _mesh_sleep "$MIB_RESTART_PAUSE_SECONDS"
        n=$((n + 1))
    done
}
