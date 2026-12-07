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
# Plan 420: the sentinel container's memory limit, MEASURED (decisions.md D-20261103-memory-limit):
# the model's need with the prompt cache off, plus 1 GiB headroom. Never below the need: a lower limit
# only OOM-kills the model. = SPOOL_SENTINEL_MEMORY in lib/reviewer-spool.sh (drift-tested). Each
# --reviewer session runs its own sentinel, so two sessions use twice this.
readonly MPG_SENTINEL_MEMORY="3g"
# Plan 420: the sentinel image's contract (LABEL org.nyia.sentinel-contract in docker/sentinel/Dockerfile).
# 1 = the prompt cache is off and the model is watched (restart once, then down). An image built before
# it has neither: under MPG_SENTINEL_MEMORY its prompt cache would get the model OOM-killed sooner, with
# the status still "up" (code review MF-1). Such an image is refused with the rebuild hint.
readonly MPG_SENTINEL_CONTRACT=1
readonly MPG_IMAGE_REPO="nyiakeeper-sentinel"     # the published package (Plan 372): <registry>/nyiakeeper-sentinel
# Exit codes of the host commands.
readonly MPG_RC_ALLOW=0 MPG_RC_BLOCK=10 MPG_RC_NONE=20

MPG_IMAGE_REF=""; MPG_IMAGE_ID=""
MPG_CAUSE=""; MPG_SCORE=""; MPG_TOKENS=""; MPG_MS=""; MPG_SHA=""; MPG_REF=""; MPG_PATH=""; MPG_VERDICT=""

_mpg_err()  { if declare -f _mesh_err >/dev/null 2>&1; then _mesh_err "$*"; else printf 'ERROR: %s\n' "$*" >&2; fi; }
_mpg_fail() { MPG_CAUSE="$1"; _mpg_err "plan gate: $1"; return 1; }

# The sentinel image NAME. Human/host configuration only (env of the HOST process), most explicit first:
#   1. NYIA_SENTINEL_IMAGE, verbatim (never pulled);
#   2. get_image_name sentinel, when the launcher library is loaded (Plan 372): a dev checkout gets
#      nyiakeeper/sentinel:latest exactly as before; an install gets
#      <registry>/nyiakeeper-sentinel:v<installed version> (the image released with it), or a channel
#      tag, by the same rules as the assistant images (Plan 346). The principal's --image /
#      NYIA_IMAGE_TAG are hidden from it: they name the SESSION's image, never the sentinel's;
#   3. MPG_IMAGE_DEFAULT (inside a container, where no sentinel is ever started).
mesh_plan_gate_image() {
    local img
    if [[ -n "${NYIA_SENTINEL_IMAGE:-}" ]]; then
        img="$NYIA_SENTINEL_IMAGE"
    elif declare -F get_image_name >/dev/null 2>&1; then
        img=$(NYIA_IMAGE_TAG="" DOCKER_IMAGE="" get_image_name sentinel 2>/dev/null) || img=""
    else
        img="$MPG_IMAGE_DEFAULT"
    fi
    [[ "$img" =~ ^[a-zA-Z0-9._/-]+(:[a-zA-Z0-9._-]+)?$ ]] || { _mpg_err "plan gate: invalid sentinel image reference${NYIA_SENTINEL_IMAGE:+ (NYIA_SENTINEL_IMAGE)}"; return 1; }
    printf '%s' "$img"
}

# _mpg_image_is_ours <ref> — 0 only for a ref this host may PULL: the configured registry's
# nyiakeeper-sentinel package with a release tag (v<semver>, alpha/beta family only) or a channel
# tag. A dev checkout has no registry, so nothing is ours there (it builds its sentinel).
# Deliberately not nyia_image_is_auto_pinned_ref: that one rejects channel tags and reads DOCKER_IMAGE.
_mpg_image_is_ours() {
    local -x LC_ALL=C
    local ref="$1" reg prefix tag     # C collation: [0-9]/[a-z] must mean ASCII only
    [[ "$ref" != *$'\n'* && "$ref" != *@* ]] || return 1
    declare -F get_docker_registry >/dev/null 2>&1 || return 1
    reg=$(get_docker_registry 2>/dev/null) || return 1
    [[ -n "$reg" ]] || return 1
    prefix="$reg/$MPG_IMAGE_REPO:"
    [[ "$ref" == "$prefix"* ]] || return 1
    tag="${ref#"$prefix"}"
    [[ "$tag" =~ ^(v[0-9]+\.[0-9]+\.[0-9]+(-(alpha|beta)\.[0-9]+)?|alpha|beta|latest|dev)$ ]]
}

# The local image ID of <ref> (sha256:<64 hex>), or rc 1. What every start site runs (MF-2): a name
# can be retagged between the check and the start, an ID cannot.
_mpg_image_id() {
    local id
    id=$(docker image inspect -f '{{.Id}}' "$1" 2>/dev/null) || return 1
    [[ "$id" =~ ^sha256:[0-9a-f]{64}$ ]] || return 1
    printf '%s' "$id"
}

# Pull <ref> with docker's own output on the terminal (stderr) AND in a private file, so a failure can
# be classified. rc 0 pulled · 2 definitive absence ("manifest unknown"…) · 1 anything else (sets
# MPG_PULL_ERROR). Same wording match as resolve_or_fallback_nyia_image (Plan 346): a bare "not found"
# also matches local faults, which must never look like "this version was never published".
_mpg_pull() {
    local ref="$1" log rc
    MPG_PULL_ERROR=""
    log=$(umask 077; mktemp "${XDG_RUNTIME_DIR:-${TMPDIR:-/tmp}}/nyia-sentinel-pull.XXXXXX") || { MPG_PULL_ERROR="cannot create a temporary file"; return 1; }
    docker pull "$ref" 2>&1 | tee "$log" >&2
    rc=${PIPESTATUS[0]}
    if (( rc == 0 )); then rm -f "$log"; return 0; fi
    if grep -qiE 'manifest unknown|manifest for [^ ]+ not found|no such manifest|repository name not known|name unknown' "$log"; then
        rm -f "$log"; return 2
    fi
    MPG_PULL_ERROR=$(tail -n 3 "$log" | tr '\n' ' ')
    rm -f "$log"
    return 1
}

# mesh_plan_gate_ensure_image — make the sentinel image present and set MPG_IMAGE_REF and MPG_IMAGE_ID.
# Call it DIRECTLY (never in $(…): the globals and MPG_CAUSE would be lost). Order:
#   cached -> its ID, no network · not ours -> refused with the build/update hint · Docker server not
#   amd64 -> refused · notice, then pull (streamed) · a :v ref definitively absent -> the channel tag,
#   with a warning (346) · a channel ref absent, or any other error -> refused, reported as itself.
mesh_plan_gate_ensure_image() {
    # Scoped, never a global unset: the session's --image is still needed after this preflight.
    local NYIA_IMAGE_TAG="" DOCKER_IMAGE=""
    local ref id arch channel prc kind crc=0 refresh=""
    MPG_IMAGE_REF=""; MPG_IMAGE_ID=""
    command -v docker >/dev/null 2>&1 || { _mpg_fail "docker not found"; return 1; }
    ref=$(mesh_plan_gate_image) || { MPG_CAUSE="invalid sentinel image reference"; return 1; }
    # Plan 422: who owns the ref decides what may happen to it. explicit = the human's NYIA_SENTINEL_IMAGE
    # (never pulled, never swapped); ours = this host's registry package (pulled, refreshed); local = a
    # source checkout's own build (never pulled: it is rebuilt).
    if [[ -n "${NYIA_SENTINEL_IMAGE:-}" ]]; then kind=explicit
    elif _mpg_image_is_ours "$ref"; then kind=ours
    else kind=local; fi
    if docker image inspect "$ref" >/dev/null 2>&1; then          # cached: no network at all
        id=$(_mpg_image_id "$ref") || { _mpg_fail "the sentinel image '$ref' has no valid image ID"; return 1; }
        mesh_plan_gate_image_current "$id" || crc=$?
        if (( crc == 0 )); then MPG_IMAGE_REF="$ref"; MPG_IMAGE_ID="$id"; return 0; fi
        # Plan 420 contract missing or older. Only OUR ref can be refreshed (a channel tag moves; a :v tag
        # can have been rebuilt). The stale image is never started, whatever the refresh does.
        [[ "$kind" == ours ]] || { _mpg_fail "$(mesh_plan_gate_image_problem "$ref" "$crc" "$kind")"; return 1; }
        refresh=1
    elif [[ "$kind" != ours ]]; then
        _mpg_fail "$(mesh_plan_gate_image_problem "$ref" 1 "$kind")"; return 1
    fi
    arch=$(docker version -f '{{.Server.Arch}}' 2>/dev/null) || arch=""
    [[ "$arch" == "amd64" ]] || { _mpg_fail "the plan sentinel needs an x86-64 (amd64) Docker host with AVX2; this Docker server is '${arch:-unknown}'"; return 1; }
    if [[ -n "$refresh" ]]; then
        printf 'The plan sentinel image %s on this machine is older than this Nyia version: fetching it again (about 2.3 GB)...\n' "$ref" >&2
    else
        printf 'Fetching the plan sentinel image %s (once per nyia version: about 2.3 GB to download, about 4.5 GB of free disk while it unpacks)...\n' "$ref" >&2
    fi
    prc=0; _mpg_pull "$ref" || prc=$?
    if (( prc == 2 )) && [[ "${ref##*:}" == v* ]]; then
        channel=$(_mpg_channel_ref "$ref")
        printf 'WARNING: %s is not published (pruned, or never built); falling back to the channel image %s - it may differ from your installed version.\n' \
            "$ref" "$channel" >&2
        ref="$channel"
        prc=0; _mpg_pull "$ref" || prc=$?
    fi
    case "$prc" in
        0) ;;
        2) _mpg_fail "the sentinel image '$ref' is not published (manifest unknown) - $(mesh_plan_gate_remedy)"; return 1 ;;
        *) _mpg_fail "the sentinel image '$ref' could not be pulled: ${MPG_PULL_ERROR:-no detail} (check the network or registry access and retry; else $(mesh_plan_gate_remedy))"; return 1 ;;
    esac
    id=$(_mpg_image_id "$ref") || { _mpg_fail "the pulled sentinel image '$ref' has no valid image ID"; return 1; }
    crc=0; mesh_plan_gate_image_current "$id" || crc=$?
    (( crc == 0 )) || { _mpg_fail "$(mesh_plan_gate_image_problem "$ref" 2 ours)"; return 1; }
    MPG_IMAGE_REF="$ref"; MPG_IMAGE_ID="$id"
}

# The 346 channel ref for a :v<version> ref of ours: same repo, the host's channel (default beta).
_mpg_channel_ref() {
    local channel
    channel=$(_resolve_host_channel 2>/dev/null) || channel=""
    [[ "$channel" =~ ^(alpha|beta|latest)$ ]] || channel="beta"
    printf '%s:%s' "${1%:*}" "$channel"
}

# Plan 422: the image ID of the sentinel this host would start, from THIS machine only (no pull, no
# network): the resolved ref, else (an install's :v ref, not an explicit choice) the channel ref that
# mesh_plan_gate_ensure_image falls back to. Prints "<ID> <ref>"; rc 1 when neither is here.
mesh_plan_gate_local_image_id() {
    local NYIA_IMAGE_TAG="" DOCKER_IMAGE=""
    local ref id
    local ours=""
    ref=$(mesh_plan_gate_image) || return 1
    [[ -z "${NYIA_SENTINEL_IMAGE:-}" && "${ref##*:}" == v* ]] && _mpg_image_is_ours "$ref" && ours=1
    if id=$(_mpg_image_id "$ref"); then
        # A cached :v copy that is outdated is never started (ensure_image refreshes it, and may fall
        # back to the channel image): look at the channel image then (code review SF-2).
        if [[ -z "$ours" ]] || mesh_plan_gate_image_current "$ref"; then printf '%s %s' "$id" "$ref"; return 0; fi
    fi
    [[ -n "$ours" ]] || return 1
    ref=$(_mpg_channel_ref "$ref")
    id=$(_mpg_image_id "$ref") || return 1
    printf '%s %s' "$id" "$ref"
}

# Is this library in a source checkout (docker/sentinel/ beside it)? Prints the checkout root.
_mpg_checkout_root() {
    local root
    root=$(cd "${BASH_SOURCE[0]%/*}/.." 2>/dev/null && pwd) || return 1
    [[ -n "$root" && -f "$root/docker/sentinel/Dockerfile" ]] || return 1
    printf '%s' "$root"
}

# How to get the sentinel image, said in a way that is TRUE where it is printed: absolute paths when
# this library sits in a source tree (sessions run from project directories), and the update path on
# an install, which has no docker/sentinel and gets the published image (Plan 372). $1 = image.
mesh_plan_gate_build_hint() {
    local image="$1" root
    if root=$(_mpg_checkout_root); then
        printf 'docker build -f %q -t %s %q' "$root/docker/sentinel/Dockerfile" "$image" "$root/docker/"
    else
        printf 'the plan sentinel image is published with each nyia release and pulled on first use: run nyia update, then start the session again (it needs an x86-64 machine with AVX2 and network access once)'
    fi
}

# 0 = <image> (a ref or an image ID) is present and carries at least MPG_SENTINEL_CONTRACT; 1 = not
# present; 2 = built before it (no label, or one that is not a small decimal number).
mesh_plan_gate_image_current() {   # <image>
    local -x LC_ALL=C
    local v
    v=$(docker image inspect --format '{{ index .Config.Labels "org.nyia.sentinel-contract" }}' "$1" 2>/dev/null) || return 1
    [[ "$v" =~ ^[0-9]{1,4}$ ]] && (( 10#$v >= MPG_SENTINEL_CONTRACT ))  || return 2
}

# One sentence for a refused image, true where it is printed. $1 image, $2 the rc of the check above
# (1 = not on this machine, 2 = older contract), $3 who owns the ref: ours | explicit | local (default:
# derived as mesh_plan_gate_ensure_image does).
mesh_plan_gate_image_problem() {
    local kind="${3:-}"
    if [[ -z "$kind" ]]; then
        if [[ -n "${NYIA_SENTINEL_IMAGE:-}" ]]; then kind=explicit
        elif _mpg_image_is_ours "$1"; then kind=ours; else kind=local; fi
    fi
    case "$kind:$2" in
        explicit:2) printf "NYIA_SENTINEL_IMAGE=%s has no or an older sentinel contract (built before this version: no prompt-cache fix, no model watch): pull or build a current image, or unset it" "$1" ;;
        explicit:*) printf "NYIA_SENTINEL_IMAGE=%s is not on this machine (it is never pulled): pull or build it, or unset it" "$1" ;;
        ours:2)     printf "the published sentinel image '%s' is older than this Nyia version (no prompt-cache fix, no model watch): run nyia update" "$1" ;;
        ours:*)     printf "the sentinel image '%s' is not on this machine - %s" "$1" "$(mesh_plan_gate_build_hint "$1")" ;;
        *:2)        printf "the sentinel image '%s' was built before this version (no prompt-cache fix, no model watch): rebuild it - %s" "$1" "$(mesh_plan_gate_build_hint "$1")" ;;
        *)          printf "the sentinel image '%s' is not built on this machine - %s" "$1" "$(mesh_plan_gate_build_hint "$1")" ;;
    esac
}

# What to do about a stale sentinel (another model, another policy, an old heartbeat format).
mesh_plan_gate_remedy() {
    local root
    if root=$(_mpg_checkout_root); then
        printf 'rebuild it from this checkout: %s' "$(mesh_plan_gate_build_hint "$(mesh_plan_gate_image 2>/dev/null || printf '%s' "$MPG_IMAGE_DEFAULT")")"
    else
        printf 'run nyia update: the sentinel image released with your nyia version is pulled automatically (or build it from a Nyia Keeper source checkout (docker/sentinel/) and set NYIA_SENTINEL_IMAGE)'
    fi
}

# The cause behind a sentinel's exit code or start-up ERROR word, when there is a known one. 132 /
# cpu-unsupported: the entrypoint saw its model server die of SIGILL — llama-server is built for x86-64
# with AVX2 (docker/sentinel/build-gguf.sh) and this CPU lacks it.
mesh_plan_gate_exit_cause() {
    case "${1:-}" in
        132|cpu-unsupported) printf 'this CPU lacks AVX2 (the plan sentinel needs x86-64 with AVX2)' ;;
    esac
    return 0
}

# The docker argv, as a PURE function (so tests assert the real thing, not a re-description).
# No volume mounts, no network: the container's only I/O is stdin/stdout. $1 image ID
# (sha256:<64 hex>, from mesh_plan_gate_ensure_image — never a name, MF-2), $2 container name,
# $3 the project (optional: the org.nyia.project label, Plan 421).
mesh_plan_gate_docker_argv() {
    local image="$1" name="$2" project="${3:-}"
    [[ "$image" =~ ^sha256:[0-9a-f]{64}$ ]] || { _mpg_err "plan gate: the sentinel must be started by image ID"; return 1; }
    [[ "$name" =~ ^nyiakeeper-[a-z0-9._-]{1,120}$ ]] || { _mpg_err "plan gate: bad container name"; return 1; }
    NYIA_LABEL_ARGS=()
    declare -F nyia_container_label_args >/dev/null 2>&1 && nyia_container_label_args sentinel-gate "" "$project"
    MPG_DOCKER_ARGV=(docker run -i --rm --name "$name"
        --network none --read-only --tmpfs /tmp:rw,size=256m,mode=1777
        --cap-drop ALL --security-opt no-new-privileges
        --pids-limit 256 --memory "$MPG_SENTINEL_MEMORY"
        --user "$(id -u):$(id -g)"
        ${NYIA_LABEL_ARGS[@]+"${NYIA_LABEL_ARGS[@]}"}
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
    if [[ "$line" =~ ^ERROR\ ([a-z-]{1,40})$ ]]; then
        local why; why=$(mesh_plan_gate_exit_cause "${BASH_REMATCH[1]}")
        _mpg_fail "${why:-the sentinel refused to start (${BASH_REMATCH[1]})}"; return 1
    fi
    [[ "$line" =~ ^READY\ ([0-9a-f]{64})\ ([a-z0-9-]{1,40})$ ]] || { _mpg_fail "unexpected answer from the sentinel at start"; return 1; }
    local got_model="${BASH_REMATCH[1]}" got_policy="${BASH_REMATCH[2]}"
    [[ "$got_model" == "$MPG_MODEL_SHA256" ]] || { _mpg_fail "the sentinel image carries another model (${got_model:0:12}…, expected ${MPG_MODEL_SHA256:0:12}…) - $(mesh_plan_gate_remedy)"; return 1; }
    [[ "$got_policy" == "$MPG_POLICY_ID" ]]   || { _mpg_fail "the sentinel image carries another policy ($got_policy, expected $MPG_POLICY_ID) - $(mesh_plan_gate_remedy)"; return 1; }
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
_mpg_start_container() {   # <priv dir> <container name> [project]
    local priv="$1" name="$2" project="${3:-}"
    # The one-shot resolves (and pulls, on an install) by itself, checks the contract, then runs by ID (MF-2).
    mesh_plan_gate_ensure_image || return 1
    mesh_plan_gate_docker_argv "$MPG_IMAGE_ID" "$name" "$project" || return 1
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
    if _mpg_start_container "$priv" "$name" "$project" && _mpg_wait_ready "$MPG_RFD" "$MPG_READY_SECONDS"; then
        echo "Scoring $ref with the plan sentinel (this takes from seconds to a few minutes)..." >&2
        MPG_PROGRESS=1 _mpg_score_and_record "$base" "$ref" "$store" "$priv" "$MPG_WFD" "$MPG_RFD" || rc=1
    else
        rc=1
        [[ -s "$priv/sentinel.err" ]] && tail -n 3 "$priv/sentinel.err" | sed 's/^/    /' >&2
        # A container that EXITED may say why (Plan 372: 132 = SIGILL, a CPU without AVX2). Its pipe
        # closing can be seen a moment before the shell has reaped it, so give it two seconds.
        if [[ -n "${MPG_PID:-}" ]]; then
            local crc=0 why i
            for i in 1 2 3 4 5 6 7 8 9 10; do kill -0 "$MPG_PID" 2>/dev/null || break; sleep 0.2; done
            if ! kill -0 "$MPG_PID" 2>/dev/null; then
                wait "$MPG_PID" 2>/dev/null || crc=$?; MPG_PID=""
                why=$(mesh_plan_gate_exit_cause "$crc"); [[ -n "$why" ]] && MPG_CAUSE="$why"
            fi
        fi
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

# --- host command: nyia mesh gate-verify --canonical <plan|file> (Plan 383 R9) ----------------
# The raw mode hashes every byte, so the implement skill's own edits (Status, ticked steps) void the
# verdict. The canonical mode uses the implement guard's canonical form and the record the watch-mode
# sentinel writes under it (verdicts/canon/<csha>.json, sw_canon_put). Same words, same exit codes.

# THE canonical form. Byte-identical copy of docker/shared/mesh-implement-hook.sh nyia_plan_canonical
# (and docker/sentinel/sentinel-watch.sh sw_canonical): drift-tested.
_mpg_canonical() {
    LC_ALL=C sed -E -e '/^Status:[[:space:]]/d' \
        -e 's/^([[:space:]]*([0-9]+[a-z]?[.)]|[-*+])[[:space:]]+)\[[xX~]\]/\1[ ]/' "$1"
}

# A plan number or plans/... reference resolves as in the raw mode; anything else must be a regular
# file, not a symlink (a driver's own snapshot). Reading it is harmless: only its hash is looked up.
_mpg_canonical_source() {   # <selector> <base> -- sets MPG_PATH
    MPG_PATH=""
    if [[ "$1" =~ ^[0-9]+[a-z]?$ || "$1" == plans/* ]]; then _mpg_resolve_selector "$1" "$2"; return; fi
    [[ -n "$1" && "$1" != *$'\n'* ]] || { _mpg_fail "not a plan reference or a file"; return 1; }
    [[ -f "$1" && ! -L "$1" ]] || { _mpg_fail "not a regular file, or a symlink"; return 1; }
    MPG_PATH="$1"
}

# Read a canonical record. Echoes "verdict model policy threshold". $1 store dir, $2 canonical sha.
_mpg_canon_get() {
    local d="$1/canon" f="$1/canon/$2.json" out
    [[ "$2" =~ ^[0-9a-f]{64}$ ]] || return 1
    [[ -d "$d" && ! -L "$d" && -f "$f" && ! -L "$f" ]] || return 1
    out=$(head -c 4096 "$f" | jq -r --arg c "$2" 'select(type=="object" and .canonical_sha256==$c)
            | [.verdict, .model_sha, .policy, .threshold] | map(tostring) | join(" ")' 2>/dev/null) || return 1
    [[ "$out" =~ ^(allow|block)\ [0-9a-f]{64}\ [a-z0-9-]{1,40}\ [01]\.[0-9]{4}$ ]] || return 1
    printf '%s' "$out"
}

# ONE read into a private copy, then the canonical hash of the copy. Sets MPG_CSHA. $1 path, $2 base.
_mpg_canonical_sha() {
    local priv
    MPG_CSHA=""
    priv=$(_mpg_private_dir "$2") || { MPG_CAUSE="no private working directory"; return 1; }
    if ! _mpg_snapshot "$1" "$priv/plan.snapshot"; then rm -rf "${priv:?}"; return 1; fi
    MPG_CSHA=$(_mpg_canonical "$priv/plan.snapshot" | sha256sum | cut -d' ' -f1)
    rm -rf "${priv:?}"
    [[ "$MPG_CSHA" =~ ^[0-9a-f]{64}$ ]] || { MPG_CAUSE="could not hash the plan"; return 1; }
}

mesh_plan_gate_verify_canonical() {
    local sel="${1:-}" base="$2" project="$3" store rec v m p t
    MPG_CAUSE=""
    _mesh_require_jq || return "$MPG_RC_NONE"
    _mpg_canonical_source "$sel" "$base" || { echo "NONE ($MPG_CAUSE)"; return "$MPG_RC_NONE"; }
    store=$(_mpg_store_dir "$project") || { echo "NONE (the host verdict store is not usable)"; return "$MPG_RC_NONE"; }
    _mpg_canonical_sha "$MPG_PATH" "$base" || { echo "NONE ($MPG_CAUSE)"; return "$MPG_RC_NONE"; }
    if ! rec=$(_mpg_canon_get "$store" "$MPG_CSHA"); then
        echo "NONE (no canonical verdict for this content - canonical sha256 ${MPG_CSHA:0:16}…; the watch-mode sentinel writes it when it scores a review request)"
        return "$MPG_RC_NONE"
    fi
    read -r v m p t <<<"$rec"
    if [[ "$m" != "$MPG_MODEL_SHA256" || "$p" != "$MPG_POLICY_ID" || "$t" != "$MPG_THRESHOLD" ]]; then
        echo "OUTDATED (scored under another model or policy - send it for review again)"; return "$MPG_RC_NONE"
    fi
    echo "OK $v  threshold=$t  canonical_sha256=${MPG_CSHA}"
    [[ "$v" == "allow" ]] && return "$MPG_RC_ALLOW"
    return "$MPG_RC_BLOCK"
}
