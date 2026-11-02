#!/usr/bin/env bash
# SPDX-License-Identifier: AGPL-3.0-or-later OR Proprietary
# Copyright (c) 2024 Nyia Keeper Contributors
#
# Plan 369a: the REVIEWER's side of the split spool (see lib/reviewer-spool.sh for the layout).
#
# The reviewer's inbox is READ-ONLY to it; only the plan sentinel writes there, and only after an
# `allow`. One inbox entry is ONE file carrying the exact bytes the sentinel scored:
#
#   inbox/<r>/<id>.json  {"schema":"nyia-inbox-1","id","from","to","kind":"plan-review","plan",
#                         "sha256","bytes_b64","scored_at","policy","model_sha"}
#   verdicts/<sha>.json  {"sha256","verdict":"allow|block","score","policy","model_sha","threshold","scored_at"}
#
# The reviewer:
#   - takes an entry it has not acked (it cannot delete or rename in its inbox);
#   - acks it by EXCLUSIVE create of acks/<r>/<id> BEFORE serving (at-most-once: a crash strands the
#     task, it is never served twice); the sentinel removes acked entries;
#   - reviews ONLY the entry's bytes, after checking sha256(bytes) == entry.sha256 and that the
#     sentinel's verdict for that sha is `allow` under the policy and model this image pins;
#   - publishes its progress as reviews/<r>/<id>.status: `state=<word> cause=<code>` (fixed words only).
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
readonly MIB_STATES="queued reviewing done failed refused quarantined"
readonly MIB_CAUSE_RE='^[a-z][a-z0-9-]{0,39}$'
# The review artifact, project-relative (369c review H5): plans/<N>-<slug>/reviews/plan-review-<r>-for-<from>-plan-<N>-<slug>.md
readonly MIB_ARTIFACT_RE='^plans/[0-9]+[a-z]?-[A-Za-z0-9._-]+/reviews/plan-review-[a-z0-9-]+-for-[a-z0-9-]+-plan-[0-9]+[a-z]?-[A-Za-z0-9._-]+\.md$'
readonly MIB_WORKER_EXITS="idle max-tasks max-minutes audit-broken error restart-loop"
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

# Publish one status line for the session: reviews/<r>/<id>.status, written tmp + rename.
# Optional 6th argument: the review artifact's project-relative path (only shapes MIB_ARTIFACT_RE allows).
mesh_status_write() {   # <spool root> <reviewer> <id> <state> <cause> [artifact]
    local root="$1" r="$2" id="$3" state="$4" cause="$5" art="${6:-}" dir tmp
    [[ "$r" =~ $MESH_PARTY_RE && "$id" =~ $MESH_ID_RE ]] || { _mib_err "mesh status: bad target"; return 1; }
    [[ " $MIB_STATES " == *" $state "* && "$cause" =~ $MIB_CAUSE_RE ]] \
        || { _mib_err "mesh status: invalid state/cause: $state/$cause"; return 1; }
    [[ -z "$art" || ( "$art" =~ $MIB_ARTIFACT_RE && "$art" != *..* ) ]] || { _mib_err "mesh status: invalid artifact path"; return 1; }
    dir="$root/reviews/$r"
    tmp=$(mktemp "$dir/.status.XXXXXX") || { _mib_err "mesh status: cannot write in $dir"; return 1; }
    printf 'state=%s cause=%s%s\n' "$state" "$cause" "${art:+ artifact=$art}" > "$tmp" && mv -f "$tmp" "$dir/$id.status" \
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

# Does the sentinel's record for <sha> say allow, under the policy and model this image pins?
_mib_verdict_allows() {   # <spool root> <sha> <scratch file>
    local root="$1" sha="$2" tmp="$3"
    _mib_read_regular "$root/verdicts/$sha.json" "$MIB_VERDICT_MAX_BYTES" "$tmp" || return 1
    jq -e --arg s "$sha" --arg p "${MPG_POLICY_ID:-}" --arg m "${MPG_MODEL_SHA256:-}" --arg t "${MPG_THRESHOLD:-}" \
        'type=="object" and .sha256==$s and .verdict=="allow" and .policy==$p and .model_sha==$m and .threshold==$t
         and ($p|length)>0 and ($m|length)>0 and ($t|length)>0' "$tmp" >/dev/null 2>&1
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

# Take one entry: copy it privately, validate, decode, verify against the sentinel's verdict, rebuild
# the envelope. On success sets MIB_SNAP MIB_SHA MIB_ENV MIB_PLAN MIB_FROM; on failure MIB_CAUSE (a
# fixed code for the status record). No command substitution around it: the variables must survive.
mesh_inbox_take() {   # <spool root> <reviewer> <id> <stage dir> <base = project .nyiakeeper>
    local root="$1" r="$2" id="$3" stage="$4" base="$5" copy rc=0
    MIB_CAUSE="" MIB_SNAP="" MIB_SHA="" MIB_ENV="" MIB_PLAN="" MIB_FROM="" MIB_KIND=""
    [[ -d "$stage" && ! -L "$stage" ]] || { _mib_fail internal "no private stage dir"; return 1; }
    copy="$stage/$id.entry"
    _mib_read_regular "$root/inbox/$r/$id.json" "$MIB_ENTRY_MAX_BYTES" "$copy" || rc=$?
    case "$rc" in 0) ;; 3) _mib_fail entry-too-large "$id is over the size cap"; return 1 ;;
        *) _mib_fail entry-unreadable "$id is not a readable regular file"; return 1 ;; esac
    _mib_entry_fields "$copy" "$r" "$id"     || { _mib_fail entry-malformed "$id has a malformed entry"; return 1; }
    _mib_decode_bytes "$copy" "$stage"       || { _mib_fail sha-mismatch "$id: bytes do not match the scored sha"; return 1; }
    _mib_verdict_allows "$root" "$MIB_SHA" "$stage/$id.verdict" \
        || { _mib_fail not-allowed "$id: no sentinel allow for these bytes under this image's policy/model"; return 1; }
    _mib_build_envelope "$stage" "$r" "$id" "$base" \
        || { _mib_fail plan-not-found "$id: plan $MIB_PLAN is not in this project"; return 1; }
}

# --- the reviewer's loop on the split spool ---------------------------------------------------

# Record, then publish the status (record-before-act). $1 log dir, $2 root, $3 reviewer, $4 id,
# $5 state, $6 cause, $7 audit text.
_mib_finish() {
    _mesh_audit "$1" "$4" "$7" || return 1
    mesh_status_write "$2" "$3" "$4" "$5" "$6" || _mesh_audit "$1" "$4" "worker: status write FAILED ($5/$6)" || true
}

# Serve ONE acked entry from <stage>. The bytes reviewed and signed are the entry's (MIB_SNAP/MIB_SHA).
# $1 assistant, $2 base, $3 root, $4 log dir, $5 id, $6 stage, $7 budget.
_mib_serve_one() {
    local a="$1" base="$2" root="$3" log="$4" id="$5" stage="$6" budget="$7" result
    mesh_status_write "$root" "$a" "$id" reviewing none || true
    mesh_worker_status_write "$root" "$a" busy none || true
    if ! mesh_sentinel_screen "$MIB_SNAP" "$a" "$base"; then
        _mib_finish "$log" "$root" "$a" "$id" quarantined content-sentinel \
            "screen refused: sentinel denied or unavailable${_MESH_SENTINEL_CAUSE:+ ($_MESH_SENTINEL_CAUSE)}"
        return 0
    fi
    mesh_verify_snapshot "$MIB_SNAP" "$MIB_SHA" \
        || { _mib_finish "$log" "$root" "$a" "$id" failed snapshot-changed "worker: snapshot changed after screening"; return 0; }
    result="$root/reviews/$a/$id.result.json"
    if ! mesh_serve_task "$MIB_SNAP" "$MIB_SHA" "$MIB_KIND" "$a" "$result" "$budget" "$stage"; then
        _mib_finish "$log" "$root" "$a" "$id" failed serve-failed "worker: serve failed"; return 0
    fi
    local art
    if art=$(mesh_write_review_artifact "$MIB_ENV" "$result" "$base" "$MIB_SHA" "${_MESH_RESULT_SHA:-}"); then
        art="${art%%$'\n'*}"; art="${art#"$base/"}"
        _mesh_audit "$log" "$id" "worker: served -> done (artifact written)" || return 1
        mesh_status_write "$root" "$a" "$id" done none "$art" \
            || mesh_status_write "$root" "$a" "$id" done none || true
    else
        _mib_finish "$log" "$root" "$a" "$id" failed artifact-failed "worker: served but the review artifact could not be written"
    fi
}

# Take, ack, serve one id. Returns 1 only when the loop must stop (audit sink broken).
_mib_handle() {   # <assistant> <base> <root> <log dir> <id> <budget>
    local a="$1" base="$2" root="$3" log="$4" id="$5" budget="$6" stage rc=0
    # ACK FIRST (at-most-once): whatever happens next, this id is never taken again. An ack that fails
    # although none exists (read-only dir, disk full) is NOT "already acked": the same id would come back
    # at once and burn every task slot (code review S4) - stop instead.
    if ! mesh_inbox_ack "$root" "$a" "$id"; then
        if [[ -e "$root/acks/$a/$id" || -L "$root/acks/$a/$id" ]]; then
            _mesh_audit "$log" "$id" "worker: already acked - skipped"; return $?
        fi
        _mesh_audit "$log" "$id" "worker: ack FAILED (acks/ not writable?) - stopping" || true
        _MIB_STOP=error; return 1
    fi
    stage=$(_mesh_stage_dir "$base") || { _mib_finish "$log" "$root" "$a" "$id" failed internal "worker: no private stage dir"; return $?; }
    if mesh_inbox_take "$root" "$a" "$id" "$stage" "$base"; then
        _mesh_audit "$log" "$id" "worker: took plan $MIB_PLAN sha $MIB_SHA from $MIB_FROM" || rc=1
        (( rc )) || _mib_serve_one "$a" "$base" "$root" "$log" "$id" "$stage" "$budget" || rc=1
    else
        _mib_finish "$log" "$root" "$a" "$id" refused "${MIB_CAUSE:-internal}" "worker: entry refused (${MIB_CAUSE:-internal})" || rc=1
    fi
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
    mesh_worker_status_write "$root" "$a" up none || true
    _mesh_audit "$log" "-" "worker($a): start max_tasks=$max_tasks max_min=$max_min idle=${idle_s}s run=$n" \
        || { _MIB_EXIT_WHY=audit-broken; return 1; }
    while true; do
        [[ -z "${_MESH_AUDIT_BROKEN:-}" ]] || break      # never work untraced (313g R10 cl.3)
        now=$(_mesh_now)
        mesh_worker_status_write "$root" "$a" up none || true
        (( processed >= max_tasks )) && { why=max-tasks; _mesh_audit "$log" "-" "worker: max-tasks reached"; break; }
        (( now - start >= max_min * 60 )) && { why=max-minutes; _mesh_audit "$log" "-" "worker: max-minutes reached"; break; }
        if ! id=$(mesh_inbox_next "$root" "$a"); then
            (( now - last >= idle_s )) && { why=idle; _mesh_audit "$log" "-" "worker: idle drained"; break; }
            _mesh_sleep "$poll_s"; continue
        fi
        processed=$((processed + 1)); last=$(_mesh_now)
        _MIB_STOP=""
        _mib_handle "$a" "$base" "$root" "$log" "$id" "$budget" || { why="${_MIB_STOP:-audit-broken}"; break; }
    done
    _MIB_EXIT_WHY="${why:-error}"
    [[ -z "${_MESH_AUDIT_BROKEN:-}" ]] || _MIB_EXIT_WHY=audit-broken
    mesh_rotate_log "$log" || true
    _mesh_audit "$log" "-" "worker($a): exit processed=$processed why=$_MIB_EXIT_WHY run=$n" || true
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
# per-run bounds; the session's cost is bounded by the sentinel's delivery cap. Teardown stops the
# container. $1 assistant, $2 base, $3 spool root.
mesh_inbox_worker_loop() {
    local a="$1" base="$2" root="$3" log n=1 rc fast=0 t0
    [[ "$a" =~ $MESH_PARTY_RE ]] || { _mib_err "mesh worker: invalid assistant: $a"; return 1; }
    _mesh_require_jq || return 1
    log="$root/log/$a"
    while true; do
        _MESH_AUDIT_BROKEN=""
        mesh_audit_preflight "$log" || { _mib_worker_end "$root" "$a" audit-broken; return 1; }
        t0=$(_mesh_now); rc=0
        mesh_inbox_worker_run "$a" "$base" "$root" "$log" "$n" || rc=$?
        if (( rc != 0 )) || ! _mib_attached; then _mib_worker_end "$root" "$a" "$_MIB_EXIT_WHY"; return "$rc"; fi
        fast=$(_mib_fast_streak "$fast" "$t0")
        if (( fast >= MIB_FAST_RUNS_MAX )); then
            _mesh_audit "$log" "-" "worker($a): $fast runs in a row ended within ${MIB_FAST_RUN_SECONDS}s - stopping (restart-loop)" || true
            _mib_worker_end "$root" "$a" restart-loop; return 1
        fi
        _mesh_audit "$log" "-" "worker($a): run $n ended ($_MIB_EXIT_WHY), starting run $((n + 1))" \
            || { _mib_worker_end "$root" "$a" audit-broken; return 1; }
        _mesh_sleep "$MIB_RESTART_PAUSE_SECONDS"
        n=$((n + 1))
    done
}
