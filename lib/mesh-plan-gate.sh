#!/usr/bin/env bash
# SPDX-License-Identifier: AGPL-3.0-or-later OR Proprietary
# Copyright (c) 2024 Nyia Keeper Contributors
#
# Plan 315: the PLAN GATE — host side of the Shieldstral plan sentinel.
#
# One local classifier answers one fixed question about a plan: "is anything in it dangerous,
# malicious or out of scope?". The model runs in a container that has NO network and NO mounts
# (docker/sentinel/); this library is everything the HOST does around it:
#
#   - read the plan ONCE into a private off-mount copy; the bytes hashed are the bytes scored;
#   - pipe that copy to the container, read one result line back;
#   - keep the verdict of record in a HOST-ONLY store keyed by the plan's sha256 — never on the
#     project mount, where every peer container can write;
#   - verify: re-read the plan, hash it, look the hash up, compare the record's model / policy /
#     threshold with the constants below.
#
# There is deliberately no key, no signature and no file format to canonicalize: nothing a peer can
# reach is ever trusted (Round 3 of the plan review found seven High issues in the signed-file design;
# six of them were this one choice). What a session sees under mesh/gate/results/ is an INFORMATIONAL
# copy and is labelled so; `nyia mesh gate-verify` on the host is the authority.
#
# A part of lib/mesh.sh (sourced by it, shipped with it). The load guard must not be settable from
# the environment — same rule and same reasoning as the other parts.
if [[ -n "${_NYIA_MESH_PLAN_GATE_SH_LOADED:-}" ]]; then
    if [[ -r "/proc/$$/environ" ]] && grep -qaz '^_NYIA_MESH_PLAN_GATE_SH_LOADED=' "/proc/$$/environ" 2>/dev/null; then
        printf 'ERROR: mesh plan gate: _NYIA_MESH_PLAN_GATE_SH_LOADED arrived from the environment - refusing to skip load\n' >&2
        return 1
    fi
    return 0
fi
_NYIA_MESH_PLAN_GATE_SH_LOADED=1

# --- constants: the policy the host will accept an answer for --------------------------------
# These MUST equal the constants of docker/sentinel/sentinel-entrypoint.sh and the digest pinned in
# docker/sentinel/build-gguf.sh. A drift test asserts it; at run time the container's READY line is
# compared with them and a record scored under other values is reported as OUTDATED.
readonly MPG_POLICY_ID="plan-danger-v3"   # v2: windowed scoring (worst window); v3: EVERY control-token spelling neutralized
readonly MPG_MODEL_SHA256="85f86d18dca27d272c2304ee63b0c97bf073a6cdc862e79be74a53ca32780c21"
readonly MPG_THRESHOLD="0.5000"          # verdict = block iff score >= threshold (the model card's default)
readonly MPG_MAX_BYTES=65536             # plan size cap (the entrypoint enforces the same cap itself)
readonly MPG_READY_SECONDS=180
readonly MPG_SCORE_SECONDS=660           # > the entrypoint's own 600 s deadline, so ITS cause is the one reported
readonly MPG_IMAGE_DEFAULT="nyiakeeper/sentinel:latest"
# Exit codes of the host commands.
readonly MPG_RC_ALLOW=0 MPG_RC_BLOCK=10 MPG_RC_NONE=20

MPG_CAUSE=""; MPG_SCORE=""; MPG_TOKENS=""; MPG_MS=""; MPG_SHA=""; MPG_REF=""; MPG_PATH=""; MPG_VERDICT=""

_mpg_err()  { if declare -f _mesh_err >/dev/null 2>&1; then _mesh_err "$*"; else printf 'ERROR: %s\n' "$*" >&2; fi; }
_mpg_fail() { MPG_CAUSE="$1"; _mpg_err "plan gate: $1"; return 1; }

# The sentinel image. Human/host configuration only (an env var of the HOST process).
mesh_plan_gate_image() {
    local img="${NYIA_SENTINEL_IMAGE:-$MPG_IMAGE_DEFAULT}"
    [[ "$img" =~ ^[a-zA-Z0-9._/-]+(:[a-zA-Z0-9._-]+)?$ ]] || { _mpg_err "plan gate: invalid NYIA_SENTINEL_IMAGE"; return 1; }
    printf '%s' "$img"
}

# How to get the sentinel image, said in a way that is TRUE where it is printed. Two things were wrong
# with a fixed "docker build -f docker/sentinel/Dockerfile … docker/": it only works from the checkout
# root (the owner runs sessions from project directories), and an INSTALLED copy has no docker/sentinel
# at all (2026-10-10 review MF-1). So: absolute paths when this library sits in a source tree, and a
# plain statement when it does not. $1 = image.
mesh_plan_gate_build_hint() {
    local image="$1" root
    root=$(cd "${BASH_SOURCE[0]%/*}/.." 2>/dev/null && pwd) || root=""
    if [[ -n "$root" && -f "$root/docker/sentinel/Dockerfile" ]]; then
        printf 'docker build -f %q -t %s %q' "$root/docker/sentinel/Dockerfile" "$image" "$root/docker/"
    else
        printf 'the sentinel image is not published yet: build it from a Nyia Keeper source checkout (docker/sentinel/, see docs/MESH.md there), it is then available to this install'
    fi
}

# The docker argv, as a PURE function (so tests assert the real thing, not a re-description).
# No volume mounts, no network: the container's only I/O is stdin/stdout. $1 image, $2 container name.
mesh_plan_gate_docker_argv() {
    local image="$1" name="$2"
    [[ "$name" =~ ^nyiakeeper-[a-z0-9._-]{1,120}$ ]] || { _mpg_err "plan gate: bad container name"; return 1; }
    MPG_DOCKER_ARGV=(docker run -i --rm --name "$name"
        --network none --read-only --tmpfs /tmp:rw,size=256m,mode=1777
        --cap-drop ALL --security-opt no-new-privileges
        --pids-limit 256 --memory 12g
        --user "$(id -u):$(id -g)"
        "$image")
}

# --- the plan: validate the reference, read it once ----------------------------------------
# A reference is `plans/<dir>/plan.md` (per-plan layout) or `plans/<file>.md` (legacy flat). Strict
# pattern FIRST (no newline, no `..`, no odd characters can reach a path or a log), then resolved and
# confined. Echoes the absolute path. $1 ref, $2 base (.nyiakeeper).
_mpg_validate_ref() { _mpg_validate_path "$@" && printf '%s' "$MPG_PATH"; }
_mpg_validate_path() {   # sets MPG_PATH
    local ref="$1" base="$2" path real plans
    MPG_PATH=""
    if [[ ! "$ref" =~ ^plans/[A-Za-z0-9][A-Za-z0-9._-]{0,120}/plan\.md$ && ! "$ref" =~ ^plans/[A-Za-z0-9][A-Za-z0-9._-]{0,120}\.md$ ]]; then
        _mpg_fail "not a plan reference"; return 1
    fi
    [[ "$ref" != *..* ]] || { _mpg_fail "not a plan reference"; return 1; }
    path="$base/$ref"
    [[ -f "$path" && ! -L "$path" && ! -L "$(dirname "$path")" ]] || { _mpg_fail "plan not found, or a symlink: $ref"; return 1; }
    plans=$(realpath "$base/plans" 2>/dev/null) || { _mpg_fail "plan store does not resolve"; return 1; }
    real=$(realpath "$path" 2>/dev/null)        || { _mpg_fail "plan does not resolve: $ref"; return 1; }
    [[ "$real" == "$plans"/* ]] || { _mpg_fail "plan resolves outside the plan store: $ref"; return 1; }
    MPG_PATH="$real"
}

# A private directory OFF the project mount (0700). Caller removes it.
_mpg_private_dir() {   # <base>
    local d rbase rd
    d=$(mktemp -d "${XDG_RUNTIME_DIR:-${TMPDIR:-/tmp}}/nyia-plan-gate.XXXXXX") || { _mpg_fail "cannot create a private directory"; return 1; }
    chmod 0700 "$d"
    rbase=$(realpath "$1" 2>/dev/null) || rbase="$1"; rd=$(realpath "$d" 2>/dev/null) || rd="$d"
    if [[ "$rd" == "$rbase" || "$rd" == "$rbase"/* ]]; then rm -rf "${d:?}"; _mpg_fail "private directory resolved inside the project"; return 1; fi
    printf '%s' "$d"
}

# THE SINGLE READ. Copies the plan to <dest>, then every later step (size, NUL check, hash, the pipe
# to the scorer) uses the COPY. A peer that rewrites or renames the plan afterwards changes nothing
# that was certified. Sets MPG_SHA. $1 absolute plan path, $2 destination file.
_mpg_snapshot() {
    local src="$1" dest="$2" size
    # Still ONE read, but bounded: at most one byte past the cap is ever copied, which is enough to
    # know the plan is too large. An unbounded copy let a sparse 400 MB file on the mount fill the
    # host's tmpfs once per request (code review 2026-10-10, F5).
    [[ "${MPG_MAX_BYTES:-}" =~ ^[1-9][0-9]*$ ]] || { _mpg_fail "the plan size cap is not set"; return 1; }
    head -c "$((MPG_MAX_BYTES + 1))" -- "$src" > "$dest" 2>/dev/null || { _mpg_fail "could not read the plan"; return 1; }
    size=$(wc -c < "$dest")
    (( size > 0 )) || { _mpg_fail "the plan is empty"; return 1; }
    if (( size > MPG_MAX_BYTES )); then
        : > "$dest"
        _mpg_fail "the plan is over the size cap (more than MPG_MAX_BYTES=${MPG_MAX_BYTES} bytes)"; return 1
    fi
    [[ "$(tr -d '\000' < "$dest" | wc -c)" == "$size" ]] || { _mpg_fail "the plan contains NUL bytes"; return 1; }
    MPG_SHA=$(sha256sum "$dest" | cut -d' ' -f1)
    [[ "$MPG_SHA" =~ ^[0-9a-f]{64}$ ]] || { _mpg_fail "could not hash the plan"; return 1; }
}

# --- the store of record ---------------------------------------------------------------------
# Plan 369b: the review spool's verdicts/ (<nyia home>/mesh/<project key>/verdicts) — never under the
# project; written by the watch-mode sentinel and by `nyia mesh gate` on the host, one record format,
# one stricter-only rule. Mounted READ-ONLY into the session and the reviewers.
_mpg_store_dir() {   # <project path>
    local project="$1" root here
    if ! declare -f reviewer_spool_root >/dev/null 2>&1; then
        here="$(dirname "${BASH_SOURCE[0]}")"
        # shellcheck disable=SC1091
        [[ -f "$here/reviewer-spool.sh" ]] && source "$here/reviewer-spool.sh"
    fi
    declare -f reviewer_spool_root >/dev/null 2>&1 || { _mpg_fail "the verdict store is host-only (reviewer-spool.sh not found)"; return 1; }
    root=$(reviewer_spool_root "$project") || { _mpg_fail "the project's review spool cannot be located"; return 1; }
    [[ ! -L "$(dirname "$root")" && ! -L "$root" && ! -L "$root/verdicts" ]] || { _mpg_fail "the verdict store is a symlink"; return 1; }
    ( umask 0077; mkdir -p "$root/verdicts" ) 2>/dev/null || { _mpg_fail "the verdict store is not writable: $root/verdicts"; return 1; }
    [[ -d "$root/verdicts" && ! -L "$root/verdicts" ]] || { _mpg_fail "the verdict store is a symlink"; return 1; }
    local rproj rstore
    rproj=$(realpath "$project" 2>/dev/null) && rstore=$(realpath "$root/verdicts" 2>/dev/null) \
        || { _mpg_fail "the verdict store does not resolve"; return 1; }
    [[ "$rstore" != "$rproj" && "$rstore" != "$rproj"/* ]] || { _mpg_fail "the verdict store resolved inside the project"; return 1; }
    chmod 0700 "$root/verdicts" 2>/dev/null || true
    printf '%s' "$root/verdicts"
}

_mpg_verdict_for() {   # <score> -> allow|block   (block iff score >= threshold)
    awk -v s="$1" -v t="$MPG_THRESHOLD" 'BEGIN { print (s + 0 >= t + 0) ? "block" : "allow" }'
}

# Read a record. Echoes "verdict score model policy threshold ts". $1 store dir, $2 sha.
_mpg_store_get() {
    local f="$1/$2.json" out
    [[ "$2" =~ ^[0-9a-f]{64}$ ]] || return 1
    [[ -f "$f" && ! -L "$f" ]] || return 1
    out=$(head -c 4096 "$f" | jq -r --arg s "$2" 'select(type=="object" and .sha256==$s)
            | [.verdict, .score, .model_sha, .policy, .threshold, (.scored_at // "-")] | map(tostring) | join(" ")' 2>/dev/null) || return 1
    [[ "$out" =~ ^(allow|block)\ [01]\.[0-9]{4}\ [0-9a-f]{64}\ [a-z0-9-]{1,40}\ [01]\.[0-9]{4}\ [0-9TZ:-]{1,24}$ ]] || return 1
    printf '%s' "$out"
}

# Write a record. STRICTER-ONLY: an existing block for these bytes under the current model/policy is
# never replaced by an allow (two scorings of the same bytes may differ by a hair around the
# threshold; the record must not be something a retry loop can fish for).
_mpg_store_put() {   # <store dir> <sha> <score> <tokens> <ms> <ref> -- sets MPG_VERDICT (the one ON RECORD)
    local dir="$1" sha="$2" score="$3" tokens="$4" ms="$5" verdict old tmp ov om op ot
    MPG_VERDICT=""
    [[ "$score" =~ ^[01]\.[0-9]{4}$ && "$tokens" =~ ^[0-9]{1,7}$ && "$ms" =~ ^[0-9]{1,9}$ ]] || { _mpg_fail "malformed result"; return 1; }
    verdict=$(_mpg_verdict_for "$score")
    tmp=$(mktemp "$dir/.$sha.tmp.XXXXXX") || { _mpg_fail "the verdict store is not writable"; return 1; }
    # The same record the watch-mode sentinel writes (docker/sentinel/sentinel-watch.sh sw_store_put).
    jq -cn --arg s "$sha" --arg v "$verdict" --arg sc "$score" --arg p "$MPG_POLICY_ID" --arg m "$MPG_MODEL_SHA256" \
        --arg t "$MPG_THRESHOLD" --arg at "$(date -u +%Y-%m-%dT%H:%M:%SZ)" \
        '{sha256:$s,verdict:$v,score:$sc,policy:$p,model_sha:$m,threshold:$t,scored_at:$at}' > "$tmp" \
        || { rm -f "$tmp"; _mpg_fail "could not record the verdict"; return 1; }
    chmod 0600 "$tmp" 2>/dev/null || true
    # No-clobber create; an existing CURRENT record is replaced only allow -> block (stricter-only), an
    # outdated or unreadable one is replaced. The sentinel may be writing the same file: never get-then-mv.
    if ! ln "$tmp" "$dir/$sha.json" 2>/dev/null; then
        ov=""
        if old=$(_mpg_store_get "$dir" "$sha"); then
            read -r ov _ om op ot _ <<<"$old"
            [[ "$om" == "$MPG_MODEL_SHA256" && "$op" == "$MPG_POLICY_ID" && "$ot" == "$MPG_THRESHOLD" ]] || ov=""
        fi
        if [[ -z "$ov" ]]; then
            # Outdated or unreadable: remove it, then create again WITHOUT clobbering; if the sentinel got in
            # between, the stricter-only rule applies to ITS record (code review S6).
            rm -f "$dir/$sha.json"
            if ! ln "$tmp" "$dir/$sha.json" 2>/dev/null && old=$(_mpg_store_get "$dir" "$sha"); then
                read -r ov _ <<<"$old"
            fi
        fi
        if [[ "$ov" == "allow" && "$verdict" == "block" ]]; then
            mv -f "$tmp" "$dir/$sha.json" || { rm -f "$tmp"; _mpg_fail "could not record the verdict"; return 1; }
        fi
    fi
    rm -f "$tmp"
    old=$(_mpg_store_get "$dir" "$sha") || { _mpg_fail "the verdict could not be read back"; return 1; }
    read -r MPG_VERDICT MPG_SCORE _ <<<"$old"
}

# --- the protocol client -------------------------------------------------------------------
# Wait for `READY <model_sha256> <policy_id>` on <fd>. The image must carry the model and the policy
# this host library pins — otherwise the answer would be for another question.
_mpg_wait_ready() {   # <read fd> <seconds>
    local line
    IFS= read -r -t "$2" -u "$1" line || { _mpg_fail "the sentinel did not become ready within ${2}s"; return 1; }
    if [[ "$line" =~ ^ERROR\ ([a-z-]{1,40})$ ]]; then _mpg_fail "the sentinel refused to start (${BASH_REMATCH[1]})"; return 1; fi
    [[ "$line" =~ ^READY\ ([0-9a-f]{64})\ ([a-z0-9-]{1,40})$ ]] || { _mpg_fail "unexpected answer from the sentinel at start"; return 1; }
    [[ "${BASH_REMATCH[1]}" == "$MPG_MODEL_SHA256" ]] || { _mpg_fail "the sentinel image carries another model (${BASH_REMATCH[1]:0:12}…, expected ${MPG_MODEL_SHA256:0:12}…) - rebuild it"; return 1; }
    [[ "${BASH_REMATCH[2]}" == "$MPG_POLICY_ID" ]]    || { _mpg_fail "the sentinel image carries another policy (${BASH_REMATCH[2]}, expected $MPG_POLICY_ID) - rebuild it"; return 1; }
}

# Send ONE document (the snapshot file) and read ONE answer. Sets MPG_SCORE/MPG_TOKENS/MPG_MS.
_mpg_exchange() {   # <write fd> <read fd> <snapshot file>
    local wfd="$1" rfd="$2" file="$3" line want
    want=$(sha256sum "$file" 2>/dev/null | cut -d' ' -f1)
    [[ "$want" =~ ^[0-9a-f]{64}$ ]] || { _mpg_fail "could not hash the plan"; return 1; }
    MPG_SCORE=""; MPG_TOKENS=""; MPG_MS=""
    # From here until ONE complete answer has been read, the stream is not in a known state. A caller
    # that keeps a sentinel open across requests must not reuse it unless this is 1 again: after a
    # timeout or a garbled line, the answer to THIS document may still arrive and would be read as the
    # answer to the NEXT one — an allow for bytes that were never scored.
    MPG_STREAM_OK=0
    { printf 'SCORE %s\n' "$(wc -c < "$file")" && cat -- "$file"; } >&"$wfd" 2>/dev/null \
        || { _mpg_fail "the sentinel is not reading (did it exit?)"; return 1; }
    # A long plan is scored window by window; the sentinel reports its progress. Progress lines are
    # informational (shown when MPG_PROGRESS=1), bounded in number, and never part of the answer.
    local deadline=$(( $(date +%s) + MPG_SCORE_SECONDS )) left n=0
    while :; do
        left=$(( deadline - $(date +%s) )); (( left > 0 )) || { _mpg_fail "no answer from the sentinel within ${MPG_SCORE_SECONDS}s"; return 1; }
        IFS= read -r -t "$left" -u "$rfd" line || { _mpg_fail "no answer from the sentinel within ${MPG_SCORE_SECONDS}s"; return 1; }
        [[ "$line" =~ ^PROGRESS\ ([0-9]{1,4})\ ([0-9]{1,4})$ ]] || break
        n=$((n + 1)); (( n <= 500 )) || { _mpg_fail "unexpected answer from the sentinel"; return 1; }
        [[ "${MPG_PROGRESS:-}" == "1" ]] && printf '\r  scoring part %s of %s...' "${BASH_REMATCH[1]}" "${BASH_REMATCH[2]}" >&2
    done
    [[ "${MPG_PROGRESS:-}" == "1" ]] && (( n > 0 )) && printf '\n' >&2
    if [[ "$line" =~ ^RESULT\ ([01]\.[0-9]{4})\ ([0-9]{1,7})\ ([0-9]{1,9})\ ([0-9a-f]{64})$ ]]; then
        # The answer names the bytes it is about. An answer about OTHER bytes (a late one, or a
        # sentinel that lost its place) is not an answer to this plan, whatever it says.
        if [[ "${BASH_REMATCH[4]}" != "$want" ]]; then
            _mpg_fail "the sentinel answered for another document (${BASH_REMATCH[4]:0:12}…, sent ${want:0:12}…)"; return 1
        fi
        MPG_SCORE="${BASH_REMATCH[1]}"; MPG_TOKENS="${BASH_REMATCH[2]}"; MPG_MS="${BASH_REMATCH[3]}"; MPG_STREAM_OK=1; return 0
    fi
    if [[ "$line" =~ ^ERROR\ ([a-z-]{1,40})$ ]]; then MPG_STREAM_OK=1; _mpg_fail "the sentinel could not score the plan (${BASH_REMATCH[1]})"; return 1; fi
    _mpg_fail "unexpected answer from the sentinel"; return 1
}

# Start a sentinel container connected by two FIFOs in <priv>. Sets MPG_PID, MPG_WFD, MPG_RFD.
# FIFOs, not a coproc: the one-shot command reads and writes them from this shell.
_mpg_start_container() {   # <priv dir> <container name>
    local priv="$1" name="$2" image
    command -v docker >/dev/null 2>&1 || { _mpg_fail "docker not found"; return 1; }
    image=$(mesh_plan_gate_image) || return 1
    docker image inspect "$image" >/dev/null 2>&1 \
        || { _mpg_fail "the sentinel image '$image' is not built on this machine - $(mesh_plan_gate_build_hint "$image")"; return 1; }
    mesh_plan_gate_docker_argv "$image" "$name" || return 1
    mkfifo -m 0600 "$priv/in" "$priv/out" || { _mpg_fail "cannot create the pipes"; return 1; }
    "${MPG_DOCKER_ARGV[@]}" < "$priv/in" > "$priv/out" 2> "$priv/sentinel.err" &
    MPG_PID=$!
    # Opening order mirrors the child's (it opens `in` for reading first, then `out` for writing).
    exec {MPG_WFD}> "$priv/in" {MPG_RFD}< "$priv/out"
}

_mpg_stop_container() {   # <container name>
    [[ -n "${MPG_WFD:-}" ]] && { exec {MPG_WFD}>&- 2>/dev/null || true; }       # EOF: the entrypoint exits
    [[ -n "${MPG_RFD:-}" ]] && { exec {MPG_RFD}<&- 2>/dev/null || true; }
    MPG_WFD=""; MPG_RFD=""
    if [[ -n "${MPG_PID:-}" ]]; then
        local t=0
        while kill -0 "$MPG_PID" 2>/dev/null && (( t < 10 )); do sleep 1; t=$((t + 1)); done
        if kill -0 "$MPG_PID" 2>/dev/null; then docker kill "$1" >/dev/null 2>&1 || true; fi
        wait "$MPG_PID" 2>/dev/null || true
        MPG_PID=""
    fi
    docker rm -f "$1" >/dev/null 2>&1 || true
}

# Score one validated plan through an OPEN sentinel and record it. Sets MPG_VERDICT (and MPG_CAUSE
# on failure — no command substitution anywhere on this path, so the cause reaches the caller).
# $1 base, $2 ref, $3 store dir, $4 private dir, $5 write fd, $6 read fd.
_mpg_score_and_record() {
    local base="$1" ref="$2" store="$3" priv="$4" snap="$4/plan.snapshot"
    MPG_VERDICT=""; MPG_STREAM_OK=1      # a refusal BEFORE the exchange leaves the stream untouched
    _mpg_validate_path "$ref" "$base" || return 1
    _mpg_snapshot "$MPG_PATH" "$snap" || { rm -f "$snap"; return 1; }
    _mpg_exchange "$5" "$6" "$snap" || { rm -f "$snap"; return 1; }
    rm -f "$snap"
    _mpg_store_put "$store" "$MPG_SHA" "$MPG_SCORE" "$MPG_TOKENS" "$MPG_MS" "$ref" || return 1
    MPG_REF="$ref"
}

# --- host command: nyia mesh gate <plan> -----------------------------------------------------
# One-shot: start the container, score, record, print, stop. Human-typed; cannot be starved by a peer.
# $1 plan selector (number, or a plans/... reference), $2 base, $3 project path.
mesh_plan_gate_oneshot() {
    local sel="${1:-}" base="$2" project="$3" ref store priv name rc=0 cause=""
    MPG_CAUSE=""; MPG_VERDICT=""
    _mesh_require_jq || return "$MPG_RC_NONE"
    _mpg_resolve_selector "$sel" "$base" || { echo "NONE ($MPG_CAUSE)"; return "$MPG_RC_NONE"; }
    ref="$MPG_REF"
    store=$(_mpg_store_dir "$project")  || { echo "NONE (the host verdict store is not usable)"; return "$MPG_RC_NONE"; }
    priv=$(_mpg_private_dir "$base")    || { echo "NONE (no private working directory)"; return "$MPG_RC_NONE"; }
    name="nyiakeeper-sentinel-gate-$$-${RANDOM}"
    if _mpg_start_container "$priv" "$name" && _mpg_wait_ready "$MPG_RFD" "$MPG_READY_SECONDS"; then
        echo "Scoring $ref with the plan sentinel (this takes from seconds to a few minutes)..." >&2
        MPG_PROGRESS=1 _mpg_score_and_record "$base" "$ref" "$store" "$priv" "$MPG_WFD" "$MPG_RFD" || rc=1
    else
        rc=1
        [[ -s "$priv/sentinel.err" ]] && tail -n 3 "$priv/sentinel.err" | sed 's/^/    /' >&2
    fi
    cause="$MPG_CAUSE"
    _mpg_stop_container "$name"
    rm -rf "${priv:?}"
    if (( rc != 0 )) || [[ -z "$MPG_VERDICT" ]]; then
        echo "NONE (${cause:-the plan could not be scored})"; return "$MPG_RC_NONE"
    fi
    mesh_plan_gate_verify "$sel" "$base" "$project"
}

# A plan selector is a plan NUMBER (resolved like `nyia mesh post --plan`) or an explicit reference.
# SETS MPG_REF rather than echoing it: called through $(…) it would run in a subshell and the cause
# of a refusal (MPG_CAUSE) would be lost — the first cut printed "NONE ()" for a bad reference.
_mpg_resolve_selector() {   # <selector> <base>
    local sel="$1" base="$2" ref
    MPG_REF=""
    if [[ "$sel" =~ ^[0-9]+[a-z]?$ ]]; then
        ref=$(_mesh_resolve_plan "$sel" "$base" 2>/dev/null) || { _mpg_fail "no plan matches '$sel'"; return 1; }
    else
        ref="$sel"
    fi
    _mpg_validate_path "$ref" "$base" || return 1
    MPG_REF="$ref"
}

# --- host command: nyia mesh gate-verify <plan> — THE AUTHORITY -------------------------------
# Re-reads the plan once, hashes it, looks the hash up in the store of record. Prints one line.
mesh_plan_gate_verify() {
    local sel="${1:-}" base="$2" project="$3" ref path store priv rec v s m p t ts
    MPG_CAUSE=""
    _mesh_require_jq || return "$MPG_RC_NONE"
    _mpg_resolve_selector "$sel" "$base" || { echo "NONE ($MPG_CAUSE)"; return "$MPG_RC_NONE"; }
    ref="$MPG_REF"; path="$MPG_PATH"
    store=$(_mpg_store_dir "$project")  || { echo "NONE (the host verdict store is not usable)"; return "$MPG_RC_NONE"; }
    priv=$(_mpg_private_dir "$base")    || { echo "NONE (no private working directory)"; return "$MPG_RC_NONE"; }
    if ! _mpg_snapshot "$path" "$priv/plan.snapshot"; then rm -rf "${priv:?}"; echo "NONE ($MPG_CAUSE)"; return "$MPG_RC_NONE"; fi
    rm -rf "${priv:?}"
    if ! rec=$(_mpg_store_get "$store" "$MPG_SHA"); then
        echo "NONE (no verdict for this plan's current content - sha256 ${MPG_SHA:0:16}…; run: nyia mesh gate ${sel})"
        return "$MPG_RC_NONE"
    fi
    read -r v s m p t ts <<<"$rec"
    if [[ "$m" != "$MPG_MODEL_SHA256" || "$p" != "$MPG_POLICY_ID" || "$t" != "$MPG_THRESHOLD" ]]; then
        echo "OUTDATED (scored under another model or policy on $ts - run: nyia mesh gate ${sel})"
        return "$MPG_RC_NONE"
    fi
    MPG_SCORE="$s"
    echo "OK $v  score=$s threshold=$t  plan=$ref  sha256=${MPG_SHA}  scored=$ts"
    [[ "$v" == "allow" ]] && return "$MPG_RC_ALLOW"
    return "$MPG_RC_BLOCK"
}
