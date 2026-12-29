#!/usr/bin/env bash
# SPDX-License-Identifier: AGPL-3.0-or-later OR Proprietary
# Copyright (c) 2024 Nyia Keeper Contributors
#
# Plan 313f: the `--reviewer` host launcher — the one-command front door to auto-review.
#
#   nyia-claude --reviewer codex [--reviewer …] [--reviewer-strict]
#
# launches the principal's interactive session PLUS one headless `--mesh-worker` peer per reviewer,
# all on the same project and spool, and tears the peers down when the principal's session ends.
#
# HOST-ONLY. This file is sourced by the host wrapper (bin/common-functions.sh) and is never mounted
# into a container; "the human is the only launcher" holds because every peer here comes from a FLAG
# the human typed — never from an envelope, a spool file, or anything on the project mount (R7).
#
# Shape (313f/decisions.md D-20261008-313F-CALL-SHAPE): each peer is the SIBLING WRAPPER
# (`bin/nyia-<reviewer> --mesh-worker …`) run as a background child of this process. One launch path
# means the peer gets the same credential gate, mounts, scrubbed view and its own per-launch signing
# key (one key per (run, reviewer) — 313g R1-V1). The launcher pins each peer's container NAME through
# a host-only env override so teardown stops exactly the names it chose. The registry is bash arrays
# in this process plus per-peer logs under an off-mount run dir — no `mesh/runs/`, no heartbeat-driven
# kill list (Round 1 review High #1: a peer must never choose what the host kills).

if [[ -n "${_NYIA_REVIEWER_LAUNCHER_LOADED:-}" ]]; then return 0; fi
_NYIA_REVIEWER_LAUNCHER_LOADED=1

# Plan 369a: the split spool layout (host-only sibling). Checkout first, then the installed copy.
if [[ -f "$(dirname "${BASH_SOURCE[0]}")/reviewer-spool.sh" ]]; then
    # shellcheck disable=SC1091
    source "$(dirname "${BASH_SOURCE[0]}")/reviewer-spool.sh" || return 1
elif [[ -f "$HOME/.local/lib/nyiakeeper/reviewer-spool.sh" ]]; then
    # shellcheck disable=SC1091
    source "$HOME/.local/lib/nyiakeeper/reviewer-spool.sh" || return 1
else
    printf 'ERROR: reviewer launcher: reviewer-spool.sh not found\n' >&2; return 1
fi

# V1 reviewer set = the CLIs the 313d sentinel can run. Any other peer would quarantine every task
# while looking launched (D-20261008-313F-CALL-POLICY).
readonly REVIEWER_V1_SET="claude codex"
# Env may only TIGHTEN these (clamped below); tests tighten them to seconds.
: "${REVIEWER_READY_TIMEOUT_SECONDS:=90}"; (( REVIEWER_READY_TIMEOUT_SECONDS > 90 )) && REVIEWER_READY_TIMEOUT_SECONDS=90
: "${REVIEWER_STOP_TIMEOUT_SECONDS:=15}";  (( REVIEWER_STOP_TIMEOUT_SECONDS > 15 ))  && REVIEWER_STOP_TIMEOUT_SECONDS=15
readonly REVIEWER_RC_STRICT_ABORT=3

# Registry (host memory only).
_RV_NAMES=(); _RV_PIDS=(); _RV_CLIS=(); _RV_STARTED=(); _RV_FAILED=()
_RV_RUNDIR=""; _RV_TORN=""
_RV_SCREENS_PENDING=""                  # Plan 515: 1 until every screen is ready; the teardown then keeps the logs
_RV_SESSION_NAME=""                     # Plan 482: the principal's container, stopped by name if the launcher is hung up
# Bounds given to an attached reviewer: the worker's own ceilings (lib/mesh.sh MESH_CEIL_*).
# The idle bound of ONE run may be tightened from the env (Plan 381: the VM check and the owner harness
# shorten it to see a restart). Digits only (read as decimal: 0099 is 99), never above the worker's
# ceiling, never below 60: under 60 s every run counts as fast and three fast runs end the reviewer
# (restart-loop), which would break "a reviewer lives as long as the session" on one typo.
: "${REVIEWER_PEER_IDLE_SECONDS:=3600}"
[[ "$REVIEWER_PEER_IDLE_SECONDS" =~ ^[0-9]{1,5}$ ]] && REVIEWER_PEER_IDLE_SECONDS=$((10#$REVIEWER_PEER_IDLE_SECONDS)) \
    || REVIEWER_PEER_IDLE_SECONDS=3600
(( REVIEWER_PEER_IDLE_SECONDS > 3600 )) && REVIEWER_PEER_IDLE_SECONDS=3600
(( REVIEWER_PEER_IDLE_SECONDS < 60 )) && REVIEWER_PEER_IDLE_SECONDS=60
readonly REVIEWER_PEER_MAX_MINUTES=120 REVIEWER_PEER_MAX_TASKS=20 REVIEWER_PEER_IDLE_SECONDS
_RV_SENT_NAME=""; _RV_SENT_PID=""      # the plan sentinel: one watch-mode container (Plan 369b)
_RV_SENT_PROJECT=""                     # the project it serves, for the end-of-session verdict summary

_rv_say()  { if declare -f print_status  >/dev/null 2>&1; then print_status  "$*"; else echo "==> $*"; fi; }
# Plan 460 R11: progress shown only at the debug level (the slow steps keep _rv_say).
_rv_say_debug() {
    if declare -f print_status_debug >/dev/null 2>&1; then print_status_debug "$*"
    elif declare -f nyia_log_debug >/dev/null 2>&1; then nyia_log_debug "==> $*"
    elif [[ "${NYIA_LOG_LEVEL_EFFECTIVE:-}" == debug ]]; then echo "==> $*" >&2; fi
}
# ALWAYS stderr. Code review MF-3 (2026-10-08): print_warning writes to STDOUT, and reviewer_validate_set
# is captured with $(…) — so a de-dup warning became fifteen bogus "reviewers" and the launch died on
# `nyia-⚠️`. The unit test missed it because print_warning is undefined under bats.
# `|| true`: a write to a dead terminal (closed pane) fails and must not end a teardown under `set -e`.
_rv_warn() { if declare -f print_warning >/dev/null 2>&1; then print_warning "$*" >&2 || true; else echo "WARNING: $*" >&2 || true; fi; return 0; }
_rv_err()  { if declare -f print_error   >/dev/null 2>&1; then print_error   "$*" >&2 || true; else echo "ERROR: $*" >&2 || true; fi; return 0; }

# Normalize + validate the reviewer list. Echoes the de-duplicated, ordered list on success.
# $1 = principal CLI, $2.. = reviewers as typed (`codex` or `nyia-codex`).
reviewer_validate_set() {
    local principal="$1"; shift
    local rv out=() seen=" " bad=0
    [[ "$principal" =~ ^[a-z][a-z0-9-]{0,31}$ ]] || { _rv_err "reviewer launcher: bad principal '$principal'"; return 1; }
    for rv in "$@"; do
        rv="${rv#nyia-}"
        if [[ ! "$rv" =~ ^[a-z][a-z0-9-]{0,31}$ ]]; then
            _rv_err "--reviewer: '$rv' is not an assistant name"; bad=1; continue
        fi
        if [[ " $REVIEWER_V1_SET " != *" $rv "* ]]; then
            _rv_err "--reviewer $rv: V1 reviewers are: $REVIEWER_V1_SET (the injection sentinel exists only for these)"; bad=1; continue
        fi
        if [[ "$rv" == "$principal" ]]; then
            _rv_err "--reviewer $rv: a reviewer must differ from the principal (no diversity, and the names would collide)"; bad=1; continue
        fi
        if [[ "$seen" == *" $rv "* ]]; then
            _rv_warn "--reviewer $rv given more than once — one worker per assistant type, collapsing"; continue
        fi
        seen+="$rv "; out+=("$rv")
    done
    (( bad == 0 )) || return 1
    (( ${#out[@]} > 0 )) || { _rv_err "--reviewer: no valid reviewer"; return 1; }
    printf '%s\n' "${out[*]}"
}

# The image a peer runs. If the principal runs `<anything/>claude:<tag>` or `nyiakeeper-claude:<tag>`,
# the peer runs the same ref with the reviewer substituted; otherwise "" (the peer resolves its own
# default). This is what keeps a dev checkout from silently reviewing with a stale published image.
reviewer_peer_image() {   # <principal> <reviewer> <principal image or "">
    local principal="$1" reviewer="$2" image="$3"
    [[ -n "$image" ]] || { printf ''; return 0; }
    if [[ "$image" =~ ^(.*/)?${principal}:([^/:]+)$ ]]; then
        printf '%s%s:%s' "${BASH_REMATCH[1]}" "$reviewer" "${BASH_REMATCH[2]}"
    elif [[ "$image" =~ ^(.*/)?nyiakeeper-${principal}:([^/:]+)$ ]]; then
        printf '%snyiakeeper-%s:%s' "${BASH_REMATCH[1]}" "$reviewer" "${BASH_REMATCH[2]}"
    else
        printf ''
    fi
}

# Look a reviewer up in a space-separated "<cli>=<value>" list (the parser's --reviewer-image /
# --reviewer-flavor pairs). Echoes the value, or nothing.
_rv_lookup() {   # <cli> <pairs>
    local cli="$1" pair
    for pair in $2; do
        [[ "$pair" == "$cli="* ]] && { printf '%s' "${pair#*=}"; return 0; }
    done
    return 0
}

# ---- Build identity (code review 2026-10-10, A3) -------------------------------------------------
# A mesh session is one protocol spoken by code in several places: this host process, the session's
# image and each reviewer's image. Nothing checked that they were built from the same source, and
# every failed live run of the week had that cause (an image two days older than the checkout, an
# answer format the host no longer read). The check compares CONTENT, not tags or labels: the host
# hashes its own copy of each mesh file and asks the image for the hash of the copy it carries.
#
# Compared: the mesh libraries, which both sides always have. In a source checkout also the
# image-only entry scripts (docker/shared/, incl. Plan 393 session-config.sh that mesh-mcp-config.sh
# uses, and Plan 439's screen watcher), which an installed runtime does not carry and so cannot
# vouch for. NOT compared: skills (the host seeds its own copy into the session, which outranks the
# image's) and the assistant CLI itself.
readonly REVIEWER_IDENTITY_LIBS="mesh.sh mesh-provenance.sh mesh-commands.sh mesh-plan-gate.sh mesh-sentinel.sh mesh-inbox.sh nyia-event.sh"
readonly REVIEWER_IDENTITY_IMAGE_ONLY="mesh-worker.sh mesh_mcp.py mesh-mcp-config.sh mesh-implement-hook.sh mesh-screen-watch.sh session-config.sh"
readonly REVIEWER_IDENTITY_IMAGE_DIR="/usr/local/share/nyia"

_rv_sha256_of() {   # <file> -> 64 hex chars, or rc 1
    local file="$1" hash rest
    if command -v sha256sum >/dev/null 2>&1; then
        read -r hash rest < <(sha256sum < "$file" 2>/dev/null)
    else
        read -r hash rest < <(shasum -a 256 < "$file" 2>/dev/null)
    fi
    [[ "$hash" =~ ^[0-9a-f]{64}$ ]] || return 1
    printf '%s' "$hash"
}

# One "<sha256> <file name>" line per mesh file this host can vouch for. A missing or unreadable
# library is an error, never an empty hash: two empty strings would compare equal.
_rv_host_identity_lines() {
    local lib_dir="${BASH_SOURCE[0]%/*}" name hash
    for name in $REVIEWER_IDENTITY_LIBS; do
        hash=$(_rv_sha256_of "$lib_dir/$name") \
            || { _rv_err "build identity: cannot hash the host's $lib_dir/$name"; return 1; }
        printf '%s %s\n' "$hash" "$name"
    done
    for name in $REVIEWER_IDENTITY_IMAGE_ONLY; do
        [[ -f "$lib_dir/../docker/shared/$name" ]] || continue
        hash=$(_rv_sha256_of "$lib_dir/../docker/shared/$name") \
            || { _rv_err "build identity: cannot hash the host's docker/shared/$name"; return 1; }
        printf '%s %s\n' "$hash" "$name"
    done
}

# What to do about a mismatch, true where it is printed: a checkout can rebuild, an install cannot.
_rv_identity_remedy() {   # <image>
    local lib_dir="${BASH_SOURCE[0]%/*}" root
    if [[ -f "$lib_dir/../docker/base/Dockerfile" ]] && root=$(cd "$lib_dir/.." 2>/dev/null && pwd -P); then
        printf 'rebuild it from this checkout (%s/bin/nyia-<assistant> --build, with the flags it was built with), or name an image built from this tree with --image / --reviewer-image' "$root"
    else
        printf 'use the image released with this nyia version (nyia update, then launch without --image), or rebuild a custom image on the current base'
    fi
}

# reviewer_image_identity_check <image> <who> — 0 when the image carries this host's mesh code.
# Fails CLOSED: an image that cannot be asked (not present, no sha256sum, a file missing) is refused
# with the same message as one that answers differently.
reviewer_image_identity_check() {
    local image="$1" who="${2:-container}" expected answer want name got
    local paths=() stale=()
    [[ -n "$image" ]] || { _rv_err "build identity: no image given for the $who"; return 1; }
    command -v docker >/dev/null 2>&1 || { _rv_err "build identity: docker not found"; return 1; }
    expected=$(_rv_host_identity_lines) || return 1
    while read -r want name; do paths+=("$REVIEWER_IDENTITY_IMAGE_DIR/$name"); done <<< "$expected"
    NYIA_LABEL_ARGS=(); declare -F nyia_container_label_args >/dev/null 2>&1 && nyia_container_label_args helper   # Plan 421
    # shellcheck disable=SC2046  # word splitting wanted: these functions print docker options
    answer=$(docker run --rm --network none $(nyia_local_only_pull_args 2>/dev/null) ${NYIA_LABEL_ARGS[@]+"${NYIA_LABEL_ARGS[@]}"} --entrypoint sha256sum "$image" "${paths[@]}" 2>/dev/null) || true
    while read -r want name; do
        got=$(awk -v path="$REVIEWER_IDENTITY_IMAGE_DIR/$name" '$2 == path || $2 == "*" path { print $1; exit }' <<< "$answer")
        [[ "$got" == "$want" ]] || stale+=("$name")
    done <<< "$expected"
    if (( ${#stale[@]} == 0 )); then
        _rv_say_debug "Build identity: the $who image $image carries this host's mesh code"
        return 0
    fi
    _rv_err "the $who image '$image' was not built from the code this nyia is running."
    _rv_err "  Different or missing in the image: ${stale[*]}"
    _rv_err "  A session started now would speak two versions of the review protocol. To fix: $(_rv_identity_remedy "$image")"
    return "$REVIEWER_RC_STRICT_ABORT"
}

_rv_load_mesh_lib() {
    local d="${BASH_SOURCE[0]%/*}"
    # Plan 438 R10: nyia_host_event picks its sink with nyia_host_run_dir (exclusions-cache-utils.sh). A launch
    # has it already (host-git.sh loads it); this covers a launcher sourced on its own. Missing = no events.
    declare -f nyia_host_run_dir >/dev/null 2>&1 || { [[ -f "$d/exclusions-cache-utils.sh" ]] && source "$d/exclusions-cache-utils.sh"; } 2>/dev/null || true
    declare -f _mesh_mkdir_confined >/dev/null 2>&1 && return 0
    # shellcheck disable=SC1090
    { [[ -f "$d/mesh.sh" ]] && source "$d/mesh.sh"; } \
        || { [[ -f "$HOME/.local/lib/nyiakeeper/mesh.sh" ]] && source "$HOME/.local/lib/nyiakeeper/mesh.sh"; } \
        || { _rv_err "reviewer launcher: lib/mesh.sh not found — cannot provision the spool"; return 1; }
}

_rv_container_running() {   # <name> -> 0 if docker reports Running=true
    [[ "$(docker inspect -f '{{.State.Running}}' "$1" 2>/dev/null)" == "true" ]]
}
_rv_container_exists() {    # <name> -> 0 if docker knows the name in ANY state (Created, Exited, …)
    docker inspect -f '{{.State.Status}}' "$1" >/dev/null 2>&1
}

# Plan 444 R4: the model of the first call of every screening made with one supplier, per supplier of
# this launch (the main assistant and every reviewer): `screen_model` of that supplier's GLOBAL
# <assistant>.conf, checked here, before any container starts. A value of another shape stops the
# launch with an error that names the key and the file. A project file that names the key gets one
# notice (the value is never printed) and changes nothing. No flag and no launch environment variable
# sets it: each container gets the resolved value, from the launcher, in NYIA_MESH_SCREEN_MODEL.
declare -gA _RV_SCREEN_MODELS=()
reviewer_resolve_screen_models() {   # <project> <main assistant> <reviewer...>
    local project="$1" a line val d
    local -A seen=()
    local -a sup=()
    shift
    _RV_SCREEN_MODELS=()
    if ! declare -F nyia_resolve_screen_model >/dev/null 2>&1; then
        d="${BASH_SOURCE[0]%/*}"
        # shellcheck disable=SC1091
        source "$d/command-policy.sh" 2>/dev/null || { _rv_err "reviewer launcher: lib/command-policy.sh not found"; return 1; }
    fi
    for a in "$@"; do
        [[ -n "$a" && -z "${seen[$a]:-}" ]] || continue
        seen["$a"]=1; sup+=("$a")
    done
    nyia_screen_model_project_notice "$project" ${sup[@]+"${sup[@]}"}
    for a in ${sup[@]+"${sup[@]}"}; do
        line=$(nyia_resolve_screen_model "$a")
        val="${line%%$'\t'*}"
        if [[ -n "$val" ]] && ! nyia_screen_model_value_ok "$val"; then
            _rv_err "screen_model in ${NYIA_CONFIG_HOME:-${HOME}/.config/nyiakeeper/config}/$a.conf is not a model id or alias (nor default) - nothing was started."
            _rv_err "  Fix it: nyia config global $a screen_model=<model id>   (or screen_model= to use the built-in small model)"
            return 1
        fi
        _RV_SCREEN_MODELS["$a"]="$val"
    done
    return 0
}

# _rv_on_exit - the EXIT handler while peers run: the teardown, then the handler that was there before (the role-copy
# cleanup, the audit catch-all) with the same status. The shell's exit status is unchanged.
_RV_EXIT_PREV=""
_rv_on_exit() {
    local _st=$?
    set +e
    reviewer_teardown
    if [[ -n "$_RV_EXIT_PREV" ]]; then
        (exit "$_st")
        eval "$_RV_EXIT_PREV"
    fi
    exit "$_st"
}

# _rv_exit_trap_install - the handler already on EXIT is kept and runs after the teardown. The environment wrappers
# (_nyia_env_*) are not kept: they are installed later and chain to this handler, so keeping one would loop.
_rv_exit_trap_install() {
    local cur="" _cmd=""
    cur="$(trap -p EXIT)"
    if [[ -n "$cur" ]]; then
        local -a _w=(); eval "_w=($cur)"; _cmd="${_w[2]:-}"
        case "$_cmd" in _rv_on_exit|_nyia_env_*) _cmd="" ;; esac
    fi
    _RV_EXIT_PREV="$_cmd"
    trap _rv_on_exit EXIT
}

# Launch the peers and gate on readiness. Sets the registry globals; returns 0 when the policy is
# satisfied, REVIEWER_RC_STRICT_ABORT when it is not (peers already torn down in that case).
# $1 principal CLI, $2 project path, $3 principal image ("" = default), $4 wrapper dir (bin/),
# $5 max-minutes for peers ("" = the worker's default), $6 strict (true/false), $7.. reviewers.
reviewer_launch_peers() {
    local principal="$1" project="$2" image="$3" wrapper_dir="$4" max_min="$5" strict="$6"; shift 6
    local reviewers=("$@") rv i name img wrapper pid
    command -v docker >/dev/null 2>&1 || { _rv_err "reviewer launcher: docker not found"; return 1; }
    # Load mesh.sh in THIS shell: the provisioning below runs in a command substitution, so a lib it
    # sources there is gone when it returns — and nyia_host_event below would silently be skipped.
    _rv_load_mesh_lib || return 1
    # Plan 369a: the spool lives in the Nyia home, split by role; every container launched from here
    # (peers, then the session) mounts only its own part. Exported so the wrappers inherit it.
    local root
    root=$(reviewer_spool_provision "$project" "${reviewers[@]}") || return 1
    export NYIA_MESH_SPOOL_ROOT="$root"
    rm -f "$root/session.ended"      # a previous session's end must not make this one look stopped
    # The request records persist across sessions: the teardown summary lists only the newer ones.
    _rv_write_spool_marker "$root" session.started
    _RV_RUNDIR=$(mktemp -d "${XDG_RUNTIME_DIR:-${TMPDIR:-/tmp}}/nyia-mesh-run.XXXXXX") \
        || { _rv_err "reviewer launcher: cannot create the run dir"; return 1; }
    chmod 0700 "$_RV_RUNDIR"
    # Stem clamped to 40 chars (code review SF-1): the full name must fit the override's shape or the
    # peer would run under a name teardown does not know. $RANDOM keeps two launches from the same
    # shell apart (and shrinks the window in which a stale same-named container could satisfy readiness).
    local stem; stem=$(basename "$project" | tr -c 'a-zA-Z0-9._\n-' '-' | tr '[:upper:]' '[:lower:]'); stem="${stem:0:40}"
    _RV_NAMES=(); _RV_PIDS=(); _RV_CLIS=(); _RV_STARTED=(); _RV_FAILED=(); _RV_TORN=""; _RV_SCREENS_PENDING=""
    # Traps go in BEFORE the first peer exists (code review MF-1: a Ctrl-C during the readiness wait
    # used to kill this process with no handler and orphan every peer). INT/TERM tear down and exit.
    # HUP too: closing the terminal window hangs up the whole foreground group. The principal's own
    # trap (cleanup_env_file) covers EXIT/INT/TERM/QUIT but not HUP, so without this a closed terminal
    # left the reviewer running until its own time bound.
    [[ -n "${REVIEWER_NO_EXIT_TRAP:-}" ]] || { trap '_rv_on_signal INT' INT; trap '_rv_on_signal TERM' TERM; trap '_rv_on_signal HUP' HUP; _rv_exit_trap_install; }
    for i in "${!reviewers[@]}"; do
        rv="${reviewers[$i]}"
        wrapper="$wrapper_dir/nyia-$rv"
        [[ -x "$wrapper" ]] || { _rv_err "reviewer launcher: no wrapper for '$rv' at $wrapper"; reviewer_teardown; return 1; }
        name="nyiakeeper-${rv}-reviewer-${stem}-$$-${RANDOM}-$i"
        # Which image the peer runs, most explicit first:
        #   1. --reviewer-image for this reviewer   -> the peer's own --image, verbatim
        #   2. --reviewer-flavor for this reviewer  -> the peer's own --flavor, verbatim
        #   3. the principal's --image, with the reviewer substituted (dev checkout convenience)
        #   4. nothing: the peer resolves its own default exactly as a hand-launched worker would
        # Plan 418 R6: the peer works on the principal's resolved project, not on its inherited cwd (a
        # --path from another cwd gave it another project: other mounts, another project folder).
        local args=(--mesh-worker) flv="" how=""
        [[ -n "$project" && -d "$project" ]] && args+=(--path "$project")
        img=$(_rv_lookup "$rv" "${REVIEWER_IMAGE_OVERRIDES:-}")
        flv=$(_rv_lookup "$rv" "${REVIEWER_FLAVOR_OVERRIDES:-}")
        if [[ -n "$img" ]]; then
            args+=(--image "$img"); how=", image $img"
        elif [[ -n "$flv" ]]; then
            args+=(--flavor "$flv"); how=", flavor $flv"
        else
            img=$(reviewer_peer_image "$principal" "$rv" "$image")
            [[ -n "$img" ]] && { args+=(--image "$img"); how=", image $img (follows the session's --image)"; }
        fi
        # An ATTACHED reviewer lives as long as the session, up to the worker's own ceilings: a
        # hand-launched worker's defaults (10 idle minutes, 60 minutes, 5 tasks) made a reviewer vanish
        # in the middle of a working session and the next request wait forever (2026-10-10 review MF-3).
        # The ceilings themselves are not raised here; the teardown is what ends an attached peer.
        args+=(--mesh-max-minutes "${max_min:-$REVIEWER_PEER_MAX_MINUTES}" --mesh-max-tasks "$REVIEWER_PEER_MAX_TASKS")
        # Plan 432: a codex peer follows the session's --codex-sandbox (the peer's own parser starts empty).
        [[ "$rv" == codex && -n "${NYIA_CODEX_SANDBOX_CLI:-}" ]] && args+=(--codex-sandbox "$NYIA_CODEX_SANDBOX_CLI")
        _rv_say "Launching reviewer peer: $rv (container $name${how:-, its default image})"
        [[ "$rv" == codex ]] && _rv_codex_attach_notice "$project"
        # The peer's stdin is /dev/null: it is headless, and its signing key travels on the CONTAINER's
        # stdin inside the wrapper, not on this one. Only host-set control vars cross; no spool content.
        # NYIA_MESH_REQUIRE_PROVENANCE: an attached reviewer signs or does not start (F7). The wrapper
        # refuses the launch if it cannot make or record the key, and forwards the variable so the
        # worker refuses to publish a round it could not sign.
        # Plan 444 R4: the reviewer's own supplier's screen model (its reader kind), set even when empty so
        # that a value in the host's environment never reaches the peer.
        NYIA_MESH_ENABLED=1 NYIA_MESH_PEER=1 NYIA_MESH_REQUIRE_PROVENANCE=1 NYIA_CONTAINER_NAME_OVERRIDE="$name" \
            MESH_IDLE_SECONDS="$REVIEWER_PEER_IDLE_SECONDS" NYIA_CODEX_SANDBOX="${NYIA_CODEX_SANDBOX_ENV:-}" \
            NYIA_MESH_SCREEN_MODEL="${_RV_SCREEN_MODELS[$rv]:-}" \
            "$wrapper" "${args[@]}" </dev/null >"$_RV_RUNDIR/peer-$rv.log" 2>&1 &
        pid=$!
        _RV_NAMES+=("$name"); _RV_PIDS+=("$pid"); _RV_CLIS+=("$rv")
    done
    _rv_wait_ready
    local n_req=${#reviewers[@]} n_ok=${#_RV_STARTED[@]}
    _rv_say_debug "Reviewers requested=[${reviewers[*]}] started=[${_RV_STARTED[*]:-}]"
    # Plan 438 R10: the launcher's own lines go to the host-only events log (never into a spool
    # directory a container can write); a failure to record never changes the launch.
    if declare -f nyia_host_event >/dev/null 2>&1; then
        nyia_host_event "$project" INFO mesh.launcher.reviewers "launcher: reviewers requested=[${reviewers[*]}] started=[${_RV_STARTED[*]:-}]" \
            component=mesh "project=${project##*/}" || true
    fi
    for rv in "${_RV_FAILED[@]:-}"; do
        [[ -n "$rv" ]] || continue
        _rv_err "reviewer peer '$rv' did not come up — its log: $_RV_RUNDIR/peer-$rv.log"
        tail -n 5 "$_RV_RUNDIR/peer-$rv.log" 2>/dev/null | _rv_log_lines >&2
    done
    # Policy (R3, D-20261008-313F-CALL-POLICY): N=1 is strict by nature; N>1 continues unless strict.
    if (( n_ok == 0 )) || { [[ "$strict" == "true" ]] && (( n_ok < n_req )); }; then
        _rv_err "reviewer launcher: $n_ok of $n_req reviewer(s) running — aborting the launch (strict)"
        reviewer_teardown
        return "$REVIEWER_RC_STRICT_ABORT"
    fi
    (( n_ok == n_req )) || _rv_warn "continuing with $n_ok of $n_req reviewers"
    # (The traps were installed before the launch loop. The principal's run_docker_container later
    # installs its own EXIT/INT/TERM trap, which CHAINS reviewer_teardown via cleanup_env_file.)
    return 0
}

# Plan 432 R9: never a silent non-working reviewer. On a host that blocks Codex's sandbox (strategy bwrap)
# a codex reviewer still reviews (it gets the plan text on stdin and needs no command), but any command
# it tries fails: say so when it attaches. The review itself is then marked reviewer-command-blocked.
_rv_load_command_policy() {
    declare -F nyia_codex_reviewer_commands_blocked >/dev/null 2>&1 && return 0
    local _cp; _cp="$(dirname "${BASH_SOURCE[0]}")/command-policy.sh"
    [[ -f "$_cp" ]] || _cp="$HOME/.local/lib/nyiakeeper/command-policy.sh"
    # shellcheck disable=SC1090
    [[ -f "$_cp" ]] && source "$_cp" 2>/dev/null
    declare -F nyia_codex_reviewer_commands_blocked >/dev/null 2>&1
}

_rv_codex_attach_notice() {   # <project>
    _rv_load_command_policy || return 0
    nyia_codex_reviewer_commands_blocked "${1-}" || return 0
    _rv_warn "codex reviewer: text-only on this host. It reviews the plan text it is sent and works without commands; a command it tries is blocked (the host blocks Codex's sandbox), and that review is marked reviewer-command-blocked. To let it run commands, install Nyia's AppArmor profile once (needs root, run by you):"
    nyia_codex_print_profile_fix    # Plan 460 R5: the commands themselves, not a pointer
}

# Plan 482 R2: from the first signal on, later ones are held. HUP and PIPE are IGNORED: a closed pane sends
# HUP twice, the second to the whole process group, and a caught HUP is reset to default in every child, so
# it killed the docker command the teardown was running (an inspect that "failed" skipped a screen). An
# ignore is inherited by the children. INT, TERM and QUIT stay a caught no-op. (A write to a dead
# terminal must not raise SIGPIPE either.)
_rv_hold_signals() { trap '' HUP PIPE; trap ':' INT TERM QUIT; }

# Plan 482 R3: the launch calls this right before it starts the principal's docker client. It answers 0 only
# for a launch that has --reviewer peers (the client is then started in the background and waited on, so a
# trapped signal is acted on at once) and records the container name for the teardown.
reviewer_session_note() {   # <container name>
    (( ${#_RV_NAMES[@]} > 0 )) || return 1
    _RV_SESSION_NAME="$1"
    return 0
}
# The client came back by itself: the container is gone with it (--rm), nothing to stop by name.
reviewer_session_done() { _RV_SESSION_NAME=""; }

# Stop the principal's container by name, bounded: a killed client does not stop its container. No
# `timeout` command: it cannot run a shell function (a stub) and macOS has none. Started FIRST but in the
# background (_rv_stop_session_start), reaped at the END of the teardown (_rv_stop_session_reap), so its
# 10-15 s do not delay the containers that have no client process (the screens, the peers): those are the
# ones nothing else ends.
_RV_STOP_PID=""
_rv_stop_session_start() {
    local n="$_RV_SESSION_NAME"
    [[ -n "$n" ]] || return 0
    _RV_SESSION_NAME=""
    docker stop -t 10 "$n" >/dev/null 2>&1 &
    _RV_STOP_PID=$!
}
_rv_stop_session_reap() {
    local p="$_RV_STOP_PID" t=0
    [[ -n "$p" ]] || return 0
    _RV_STOP_PID=""
    while kill -0 "$p" 2>/dev/null && (( t < 75 )); do sleep 0.2; t=$((t + 1)); done
    kill -0 "$p" 2>/dev/null && kill -KILL "$p" 2>/dev/null
    wait "$p" 2>/dev/null || true
    return 0
}

_rv_on_signal() {   # <SIGNAME>
    set +e   # the launcher runs under `set -e`: a failed write must not end the teardown
    _rv_hold_signals
    _rv_warn "reviewer launcher: $1 received — tearing the reviewer peers down"
    reviewer_teardown
    case "$1" in INT) exit 130 ;; HUP) exit 129 ;; *) exit 143 ;; esac
}

# Plan 315: attach the PLAN SENTINEL to the session. One container (no network, no mounts — see
# mesh_plan_gate_docker_argv) plus a relay subshell that owns its two pipes and serves gate requests
# from the spool. Launched with every --reviewer session (human-typed flag); kept OUT of the reviewer
# registry on purpose (it must never appear in NYIA_MESH_REVIEWERS — a session could then address a
# review request to it). Strict: not READY in time => the launch aborts, like a single reviewer.
# Readiness is read from a status file in the OFF-MOUNT run directory, written by the relay after it
# has seen the container's READY line on its own pipe — never from anything on the project mount.
# $1 = project path.
# Before anything is launched: is the plan sentinel available on this machine? One clear message if not.
reviewer_sentinel_preflight() {
    # Load the mesh library HERE: this runs before reviewer_launch_peers, which used to be the first
    # thing that loaded it. Without this line every --reviewer launch stopped with "library not
    # installed" on a real host — and passed in tests that had already loaded the library themselves.
    _rv_load_mesh_lib || return 1
    declare -f mesh_plan_gate_ensure_image >/dev/null 2>&1 \
        || { _rv_err "--reviewer: the plan gate library is not installed (the plan sentinel is part of autoreview)"; return 1; }
    command -v docker >/dev/null 2>&1 || { _rv_err "--reviewer: docker not found"; return 1; }
    # Plan 372: resolve ONCE (and pull, on an install). MPG_IMAGE_ID is what the sentinel launch runs
    # later, so a retag of the name in between changes nothing (MF-2). Called directly: its globals
    # and its cause must survive.
    mesh_plan_gate_ensure_image && return 0
    # The cause was printed by the gate library (MPG_CAUSE); say what it means for this launch.
    _rv_err "--reviewer: the plan sentinel is not available, and autoreview always runs with it - nothing was launched."
    return "$REVIEWER_RC_STRICT_ABORT"
}

reviewer_launch_sentinel() {   # <project> <principal CLI> <reviewers that came up...>
    local project="$1" from="$2" root="${NYIA_MESH_SPOOL_ROOT:-}" stem since t=0 out
    shift 2
    local -a argv
    [[ -n "$root" && -d "$root" ]] || { _rv_err "plan sentinel: no spool (the reviewers were not provisioned)"; return 1; }
    declare -f mesh_plan_gate_ensure_image >/dev/null 2>&1 || { _rv_err "plan sentinel: the plan gate library is not installed"; return 1; }
    # The image the PREFLIGHT checked, by ID (Plan 372 MF-2): never resolved again here.
    [[ "${MPG_IMAGE_ID:-}" =~ ^sha256:[0-9a-f]{64}$ ]] \
        || { _rv_err "plan sentinel: no checked image (the preflight did not run or failed)"; return "$REVIEWER_RC_STRICT_ABORT"; }
    _RV_SENT_PROJECT="$project"
    stem=$(basename "$project" | tr -c 'a-zA-Z0-9._\n-' '-' | tr '[:upper:]' '[:lower:]'); stem="${stem:0:40}"
    _RV_SENT_NAME="nyiakeeper-sentinel-${stem}-$$-${RANDOM}"
    mapfile -t argv < <(reviewer_spool_sentinel_argv "$_RV_SENT_NAME" "$MPG_IMAGE_ID" "$root" "$from" \
                            "$(date -u +%Y%m%dt%H%M%S)-$$-$RANDOM" "$@") \
        && (( ${#argv[@]} > 0 )) || { _rv_err "plan sentinel: could not build its launch"; return 1; }
    # Plan 421: the labels nyia ps / nyia restart select by, just before `<image> watch`.
    local _n=${#argv[@]}
    if (( _n >= 3 )) && [[ "${argv[0]}" == run && "${argv[_n-1]}" == watch ]] && declare -F nyia_container_label_args >/dev/null 2>&1; then
        nyia_container_label_args sentinel-watch "" "$project"
        argv=("${argv[@]:0:_n-2}" ${NYIA_LABEL_ARGS[@]+"${NYIA_LABEL_ARGS[@]}"} "${argv[@]:_n-2}")
    fi
    rm -f "$root/verdicts/sentinel.heartbeat"            # a previous session's must not count as ready
    rm -f "$root/verdicts/sentinel.health"               # Plan 420: nor its model restarts
    since=$(date +%s)
    _rv_say "Launching the plan sentinel (container $_RV_SENT_NAME, image ${MPG_IMAGE_REF:-$MPG_IMAGE_ID}, no network, spool requests read-only) — loading the model..."
    out=$(docker "${argv[@]}" 2>&1) || { _rv_err "plan sentinel: docker run failed: ${out:0:200}"; _RV_SENT_NAME=""; return "$REVIEWER_RC_STRICT_ABORT"; }
    # A DEADLINE in seconds (the poll interval is fractional; counting polls cut the budget by 5x).
    local deadline=$(( since + ${REVIEWER_SENTINEL_READY_SECONDS:-$(( MPG_READY_SECONDS + 15 ))} ))
    while (( $(date +%s) < deadline )); do
        reviewer_spool_sentinel_ready "$root" "$since" "$MPG_POLICY_ID" "$MPG_MODEL_SHA256" && break
        _rv_container_running "$_RV_SENT_NAME" || { t=-1; break; }
        sleep "${REVIEWER_POLL_SECONDS:-1}"
    done
    if reviewer_spool_sentinel_ready "$root" "$since" "$MPG_POLICY_ID" "$MPG_MODEL_SHA256"; then
        _rv_say_debug "Plan sentinel ready (policy $MPG_POLICY_ID)"
        declare -f nyia_host_event >/dev/null 2>&1 && { nyia_host_event "$project" INFO mesh.launcher.sentinel_attached "launcher: plan sentinel attached" component=mesh "project=${project##*/}" || true; }
        return 0
    fi
    _rv_err "the plan sentinel did not come up$( (( t == -1 )) && echo ' (its container exited)')"
    if (( t == -1 )); then
        local why; why=$(mesh_plan_gate_exit_cause "$(docker inspect -f '{{.State.ExitCode}}' "$_RV_SENT_NAME" 2>/dev/null)")
        [[ -n "$why" ]] && _rv_err "  $why"
    fi
    docker logs --tail 4 "$_RV_SENT_NAME" 2>&1 | _rv_log_lines >&2 || true
    _rv_err "reviewer launcher: the plan sentinel is part of autoreview and is not available — aborting the launch (strict)"
    reviewer_teardown
    return "$REVIEWER_RC_STRICT_ABORT"
}

# --- Plan 439: the two SCREENS (R1, R4, R5, R12) -----------------------------------------------
#
# Per --reviewer launch: one PLAN SCREEN per reviewer, built from that REVIEWER's image (its supplier
# judges what the session sends it), and ONE REVIEW SCREEN, built from the MAIN assistant's image
# (its supplier judges what comes back). Each goes through the reviewer peer's own launch path (the
# sibling wrapper with --mesh-worker); bin/common-functions.sh (_mesh_screen_launch) turns it into a
# detached, hardened container with no project mount. A main assistant with no screener arm gets the
# review screen in mode `pass` (R5): no CLI call, no login, no network. A REVIEWER with no screener arm
# is refused (its plan screen could not judge anything).
# Readiness = a fresh heartbeat `idle` that names the identity this host pins. While a screen runs,
# the launcher follows its Docker log into the host why store; the removal of a screen is always:
# stop and wait, drain the whole log, store, remove (reviewer_spool_screen_drain).

_RV_SCREENS=(); _RV_SCREEN_ROLES=(); _RV_FOLLOWERS=()
: "${REVIEWER_SCREEN_READY_SECONDS:=240}"; (( REVIEWER_SCREEN_READY_SECONDS > 240 )) && REVIEWER_SCREEN_READY_SECONDS=240

# Follow one screen's Docker log into the why store while it runs (R12). The final drain at teardown
# reads the whole log again; the store keeps one record per attempt.
_rv_follow_screen() {   # <root> <container name>
    ( exec </dev/null
      docker logs -f "$2" 2>/dev/null | while IFS= read -r _l; do
          [[ "$_l" == "$SPOOL_WHY_MARK "* ]] || continue
          printf '%s\n' "$_l" | reviewer_spool_why_store "$1" 2>/dev/null || true
      done ) &
    _RV_FOLLOWERS+=($!)
}

_rv_stop_followers() {
    local p
    for p in "${_RV_FOLLOWERS[@]:-}"; do
        [[ -n "$p" ]] || continue
        pkill -TERM -P "$p" 2>/dev/null; kill -TERM "$p" 2>/dev/null; wait "$p" 2>/dev/null
    done
    _RV_FOLLOWERS=()
}

# The identity a screen of <role> must report: "policy detector prompt". $1 role, $2 the assistant.
_rv_screen_identity() {
    case "$1" in
        plan:*) mesh_screen_identity plan "$2" ;;
        review) mesh_screen_identity review "$2" ;;
        pass)   mesh_screen_identity review none ;;
        *) return 1 ;;
    esac
}

# Start one screen through <assistant>'s wrapper. $1 role, $2 assistant, $3 project, $4 wrapper dir,
# $5 image ("" = the assistant's default), $6 root, $7 reviewers, $8 requester, $9 session id.
_rv_start_screen() {
    local role="$1" a="$2" project="$3" wrapper="$4/nyia-$2" img="$5" root="$6" stem name tag log rc=0 model=""
    local -a args=(--mesh-worker)
    [[ -x "$wrapper" ]] || { _rv_err "screen: no wrapper for '$a' at $wrapper"; return 1; }
    stem=$(basename "$project" | tr -c 'a-zA-Z0-9._\n-' '-' | tr '[:upper:]' '[:lower:]'); stem="${stem:0:40}"
    tag="${role/:/-}"
    name="nyiakeeper-screen-${tag}-${stem}-$$-${RANDOM}"
    log="$_RV_RUNDIR/screen-$tag.log"
    [[ -n "$project" && -d "$project" ]] && args+=(--path "$project")
    if [[ -n "$img" ]]; then args+=(--image "$img"); elif [[ -n "${_RV_SCREEN_FLAVOR:-}" ]]; then args+=(--flavor "$_RV_SCREEN_FLAVOR"); fi
    # Plan 442 R5: a codex screen follows the session's --codex-sandbox, as the codex peer does, so every
    # codex container of the launch (and the requirements check) resolves the same strategy.
    [[ "$a" == codex && -n "${NYIA_CODEX_SANDBOX_CLI:-}" ]] && args+=(--codex-sandbox "$NYIA_CODEX_SANDBOX_CLI")
    _RV_SCREENS+=("$name"); _RV_SCREEN_ROLES+=("$role")
    # Plan 444 R4: the screen model of the supplier that screens here (a plan screen: the reviewer's; the
    # review screen: the main assistant's; mode pass calls no model). Always set, so a value in the
    # host's environment never reaches the screen.
    [[ "$role" == pass ]] || model="${_RV_SCREEN_MODELS[$a]:-}"
    NYIA_MESH_SCREEN_MODEL="$model" NYIA_MESH_ENABLED=1 NYIA_MESH_PEER=1 NYIA_MESH_SCREEN_ROLE="$role" NYIA_MESH_SCREEN_REVIEWERS="$7" \
        NYIA_MESH_SCREEN_FROM="$8" NYIA_MESH_SCREEN_SESSION="$9" NYIA_MESH_SCREEN_LAUNCHER="$_RV_LAUNCHER_ID" \
        NYIA_CONTAINER_NAME_OVERRIDE="$name" NYIA_CODEX_SANDBOX="${NYIA_CODEX_SANDBOX_ENV:-}" \
        "$wrapper" "${args[@]}" </dev/null >"$log" 2>&1 || rc=$?
    if (( rc != 0 )) || ! _rv_container_exists "$name"; then
        _rv_err "screen '$role' ($a) did not start — its log: $log"
        tail -n 5 "$log" 2>/dev/null | _rv_log_lines >&2
        return 1
    fi
    _rv_follow_screen "$root" "$name"
}

# Plan 515: the screens did not all come up (a failure, or Ctrl-C while waiting). The teardown removes the containers,
# and used to remove the logs too, so the reason was lost. Add what each container printed to its log, cleaned first
# (control characters), then without the marked why lines. A container writes this text: say so in the file.
_rv_save_screen_output() {
    local i log
    [[ -n "$_RV_RUNDIR" && -d "$_RV_RUNDIR" ]] || return 0
    for i in "${!_RV_SCREENS[@]}"; do
        log="$_RV_RUNDIR/screen-${_RV_SCREEN_ROLES[$i]/:/-}.log"
        [[ ! -L "$log" ]] && _rv_container_exists "${_RV_SCREENS[$i]}" || continue
        { echo "--- output of the container (untrusted text) ---"
          docker logs --tail 200 "${_RV_SCREENS[$i]}" 2>&1 | _rv_log_lines | grep -v "^    $SPOOL_WHY_MARK "; } >> "$log" 2>/dev/null || true
    done
}

# $1 project, $2 principal CLI, $3 principal image ("" = default), $4 wrapper dir, $5.. the reviewers
# that came up. 0 = every screen is ready; REVIEWER_RC_STRICT_ABORT otherwise (all torn down).
reviewer_launch_screens() {
    local project="$1" principal="$2" image="$3" wrapper_dir="$4" root="${NYIA_MESH_SPOOL_ROOT:-}" r img mode since sid
    shift 4
    local -a reviewers=("$@")
    [[ -n "$root" && -d "$root" ]] || { _rv_err "screens: no spool (the reviewers were not provisioned)"; return 1; }
    _rv_load_mesh_lib || return 1
    declare -f mesh_screen_identity >/dev/null 2>&1 || { _rv_err "screens: the screen library is not installed"; return 1; }
    _RV_SCREENS_PENDING=1
    _RV_LAUNCHER_ID=$(reviewer_spool_launcher_id "$$") || { _rv_err "screens: cannot identify this launch"; return 1; }
    sid="$(date -u +%Y%m%dt%H%M%S)-$$-$RANDOM"
    # R12: what an earlier launch of this project left behind is collected first.
    reviewer_spool_collect_leftovers "$project" "$root" || _rv_warn "screens: a leftover screen container could not be collected (kept)"
    for r in "${reviewers[@]}"; do
        [[ " $MESH_SCREEN_ASSISTANTS " == *" $r "* ]] \
            || { _rv_err "screens: the reviewer '$r' has no screener arm, so no plan could be screened for it - refusing the launch"; reviewer_teardown; return "$REVIEWER_RC_STRICT_ABORT"; }
    done
    if [[ " $MESH_SCREEN_ASSISTANTS " == *" $principal "* ]]; then mode=review; else mode=pass; fi
    # R4 / R5: one notice each.
    [[ " ${reviewers[*]} " == *" $principal "* ]] && _rv_warn "cross-check: main and reviewer use the same supplier"
    [[ "$mode" == pass ]] && _rv_warn "review screen: $principal has no screener arm yet - reviews reach this session UNSCREENED (marked review_flag: unscreened)"
    rm -f "$root"/verdicts/screen-plan-*.heartbeat "$root/verdicts-review/screen-review.heartbeat"
    since=$(date +%s)
    for r in "${reviewers[@]}"; do
        # The reviewer's image, chosen exactly as for its peer (--reviewer-image, --reviewer-flavor, the
        # session's --image with the reviewer substituted, else its default).
        img=$(_rv_lookup "$r" "${REVIEWER_IMAGE_OVERRIDES:-}")
        _RV_SCREEN_FLAVOR=$(_rv_lookup "$r" "${REVIEWER_FLAVOR_OVERRIDES:-}")
        [[ -n "$img" || -n "$_RV_SCREEN_FLAVOR" ]] || img=$(reviewer_peer_image "$principal" "$r" "$image")
        _rv_say_debug "Launching the plan screen of $r (judged by $r's supplier, no project mount)"
        _rv_start_screen "plan:$r" "$r" "$project" "$wrapper_dir" "$img" "$root" "${reviewers[*]}" "$principal" "$sid" \
            || { reviewer_teardown; return "$REVIEWER_RC_STRICT_ABORT"; }
    done
    _RV_SCREEN_FLAVOR=""          # the session's --image is followed; otherwise its CLI's default image
    _rv_say_debug "Launching the review screen (judged by $principal's supplier$([[ "$mode" == pass ]] && echo ': none, mode pass'), no project mount)"
    _rv_start_screen "$mode" "$principal" "$project" "$wrapper_dir" "$image" "$root" "${reviewers[*]}" "$principal" "$sid" \
        || { reviewer_teardown; return "$REVIEWER_RC_STRICT_ABORT"; }
    _rv_wait_screens "$root" "$since" "$principal" || { reviewer_teardown; return "$REVIEWER_RC_STRICT_ABORT"; }
    _RV_SCREENS_PENDING=""
    declare -f nyia_host_event >/dev/null 2>&1 && { nyia_host_event "$project" INFO mesh.launcher.screens_attached "launcher: screens attached (plan: ${reviewers[*]}, review: $mode)" component=mesh "project=${project##*/}" || true; }
    return 0
}

# Log lines of a container, for the owner's terminal: colour codes out, then printable ASCII only, bounded and
# indented (Plan 504 R9). A container writes its own log, so its lines may hold any terminal control sequence.
_rv_log_lines() {
    local esc=$'\033'
    LC_ALL=C sed "s/${esc}\\[[0-9;]*m//g" | LC_ALL=C tr -cd '\n\040-\176' | LC_ALL=C cut -c1-512 | sed 's/^/    /'
}

# _rv_screen_unsafe_help <container> - why a codex screen refused, and the fix for THAT reason. The screen's probe
# has two parts: a control (can this container reach the supplier at all?) and codex's sandbox. Only the second one
# has to do with AppArmor. Found 2026-12-17: the AppArmor text was printed for every reason, three times in a row
# to an owner whose profile was installed. Matches the probe's own fixed words (mesh-screen-watch.sh), prints ours.
_rv_screen_unsafe_help() {
    local c="$1" log applied
    log=$(docker logs --tail 12 "$c" 2>&1) || log=""
    case "$log" in
        *"probe: the supplier host does not resolve here"*|*"probe: the control run outside the sandbox did not reach"*)
            _rv_err "  This is a network problem, not AppArmor: do not install the profile again."
            _rv_err "  A container on Docker's default network cannot reach api.openai.com (IPv4, port 443) from this computer."
            _rv_err "  The main session can still work: it uses the host's network, a screen does not."
            _rv_err "  Usual causes: a VPN, the DNS servers Docker gives its containers, or a firewall. Test it without Nyia:"
            _rv_err "    docker run --rm debian:stable-slim getent ahostsv4 api.openai.com"
            _rv_err "  It must print addresses. Try once with the VPN off, then relaunch."
            return 0 ;;
    esac
    applied=$(docker inspect --format '{{.AppArmorProfile}}' "$c" 2>/dev/null) || applied=""
    _rv_load_command_policy || return 0
    if [[ "$applied" == "$NYIA_CODEX_APPARMOR_PROFILE" ]]; then
        _rv_err "  Codex's sandbox did not pass its start check, and AppArmor is not the reason: Nyia's profile is in use."
        _rv_err "  Do not install it again. The screen's own reason is below; please report it."
    elif [[ "$(nyia_codex_profile_state)" == loaded ]]; then
        _rv_err "  Nyia's AppArmor profile is loaded, but this launch does not use it. Set codex_sandbox to auto and relaunch:"
        _rv_err "    nyia config global codex_sandbox=auto"
    else
        _rv_err "  a codex screen starts only when codex's sandbox runs its commands with no network; on this host it does not. Install Nyia's AppArmor profile once (needs root, run by you), then relaunch:"
        nyia_codex_print_profile_fix   # Plan 460 R5: the commands here too
    fi
}

# Every screen ready (fresh idle heartbeat of the pinned identity), or one is down / gone / late.
_rv_wait_screens() {   # <root> <since> <principal>
    local root="$1" since="$2" principal="$3" deadline i role a kind rv ident pol det ps st cause rest pending
    deadline=$(( since + REVIEWER_SCREEN_READY_SECONDS ))
    local -a ok=()
    while :; do
        pending=0
        for i in "${!_RV_SCREENS[@]}"; do
            [[ -n "${ok[$i]:-}" ]] && continue
            role="${_RV_SCREEN_ROLES[$i]}"
            if [[ "$role" == plan:* ]]; then kind=plan; rv="${role#plan:}"; a="$rv"; else kind=review; rv=""; a="$principal"; fi
            ident=$(_rv_screen_identity "$role" "$a") || { _rv_err "screens: no identity for $role"; return 1; }
            read -r pol det ps <<< "$ident"
            if reviewer_spool_screen_ready "$root" "$since" "$kind" "$rv" "$pol" "$det" "$ps"; then ok[$i]=1; continue; fi
            read -r st cause rest <<< "$(reviewer_spool_screen_state "$root" "$kind" "$rv")"
            if [[ "$st" == down ]]; then
                _rv_err "the $kind screen${rv:+ of $rv} is down ($cause)"
                [[ "$cause" != screen-unsafe ]] || _rv_screen_unsafe_help "${_RV_SCREENS[$i]}"
                docker logs --tail 8 "${_RV_SCREENS[$i]}" 2>&1 | grep -v "^$SPOOL_WHY_MARK " | _rv_log_lines >&2 || true
                return 1
            fi
            if ! _rv_container_running "${_RV_SCREENS[$i]}"; then
                _rv_err "the $kind screen${rv:+ of $rv} exited before it was ready"
                # Plan 441 R6: its own last words say why (e.g. the restrict-local firewall could not be
                # applied: "FATAL (egress firewall): ..."). Never a marked why line.
                docker logs --tail 4 "${_RV_SCREENS[$i]}" 2>&1 | grep -v "^$SPOOL_WHY_MARK " | _rv_log_lines >&2 || true
                return 1
            fi
            pending=1
        done
        (( pending == 0 )) && { _rv_say_debug "Screens ready (${#_RV_SCREENS[@]})"; return 0; }
        (( $(date +%s) < deadline )) || { _rv_err "screens: not ready after ${REVIEWER_SCREEN_READY_SECONDS}s"; return 1; }
        sleep "${REVIEWER_POLL_SECONDS:-1}"
    done
}

# Teardown of the screens (R12): followers first, then for each screen stop+wait, drain, store,
# remove. A screen whose reasons could not be stored is kept and reported.
_rv_teardown_screens() {
    local i name kept=0
    (( ${#_RV_SCREENS[@]} > 0 )) || return 0
    _rv_stop_followers
    for i in "${!_RV_SCREENS[@]}"; do
        name="${_RV_SCREENS[$i]}"
        _rv_container_exists "$name" || continue
        if [[ -n "${NYIA_MESH_SPOOL_ROOT:-}" ]] && reviewer_spool_screen_drain "$NYIA_MESH_SPOOL_ROOT" "$name"; then :; else
            kept=1; _rv_err "screen container kept (its reasons are not stored yet; the next launch or nyia mesh why collects it): $name"
        fi
    done
    _rv_say_debug "Screens torn down (${#_RV_SCREENS[@]})"
    [[ -n "${NYIA_MESH_SPOOL_ROOT:-}" ]] && { reviewer_spool_summary "$NYIA_MESH_SPOOL_ROOT" >&2 || true; }
    _RV_SCREENS=(); _RV_SCREEN_ROLES=()
    return "$kept"
}

# Readiness: each peer's container must report Running within the timeout. A peer whose wrapper
# process already exited (credential gate, branch gate, bad image) is failed immediately.
_rv_wait_ready() {
    local deadline=$(( $(date +%s) + REVIEWER_READY_TIMEOUT_SECONDS )) i pending
    local -a done_idx=()
    while :; do
        pending=0
        for i in "${!_RV_NAMES[@]}"; do
            [[ " ${done_idx[*]:-} " == *" $i "* ]] && continue
            if _rv_container_running "${_RV_NAMES[$i]}"; then
                _RV_STARTED+=("${_RV_CLIS[$i]}"); done_idx+=("$i"); continue
            fi
            if ! kill -0 "${_RV_PIDS[$i]}" 2>/dev/null; then
                _RV_FAILED+=("${_RV_CLIS[$i]}"); done_idx+=("$i"); continue
            fi
            pending=1
        done
        (( pending == 0 )) && return 0
        if (( $(date +%s) >= deadline )); then
            for i in "${!_RV_NAMES[@]}"; do
                [[ " ${done_idx[*]:-} " == *" $i "* ]] || _RV_FAILED+=("${_RV_CLIS[$i]}")
            done
            return 0
        fi
        sleep "${REVIEWER_POLL_SECONDS:-1}"
    done
}

# Idempotent teardown: stop exactly the names this process launched, kill on timeout, reap the child
# wrappers, report. Safe to call twice (trap + explicit) and from a signal handler.
# The peers cannot record their own end (teardown stops them first), so the host does, in the spool
# root, which no container mounts: `nyia mesh status` then says "stopped" instead of an old "up".
# tmp + rename: whatever is at the final path is replaced, never written through.
_rv_write_spool_marker() {   # <spool root or ""> <marker name>
    local root="$1" name="$2" tmp
    [[ -n "$root" && -d "$root" && ! -L "$root" ]] || return 0
    tmp=$(mktemp "$root/.$name.XXXXXX" 2>/dev/null) || return 0
    { printf 'ts=%s\n' "$(date +%s)" > "$tmp" && mv -f -T "$tmp" "$root/$name"; } 2>/dev/null || rm -f "$tmp"
}
_rv_mark_session_ended() { _rv_write_spool_marker "$1" session.ended; }

reviewer_teardown() {
    [[ -z "$_RV_TORN" ]] || return 0
    # Plan 482 R3: hold the signals for the WHOLE teardown, whoever called it. A hangup during the normal-end
    # teardown used to reach a handler that found _RV_TORN set, returned at once and exited 129: the screens
    # step was cut and two detached screens stayed. The previous traps are put back at the end; a call from a
    # handler saved the held state already, so restoring it keeps the hold (that shell is exiting anyway).
    local _rv_saved_traps
    _rv_saved_traps=$(trap -p HUP INT TERM QUIT PIPE)
    _rv_hold_signals
    _RV_TORN=1
    local i name pid rc failed=0 present=0
    # Plan 482 (owner, 2026-12-20): Ctrl-C is held while this runs; say so, or the silence looks like a hang.
    _rv_say "Stopping the reviewer and the screens. Ctrl-C does nothing until this ends." 2>/dev/null || true
    # Plan 482 R3: the principal's stop starts first (in the background) and is reaped last; the containers
    # without a client process (screens, sentinel, peers) are not held up by it.
    _rv_stop_session_start
    # Plan 439: the screens first (stop and wait, drain, store, remove).
    [[ -z "$_RV_SCREENS_PENDING" ]] || _rv_save_screen_output
    _rv_teardown_screens || { failed=1; present=1; }
    # The plan sentinel first: stop its container by the name THIS process chose, then its relay.
    if [[ -n "$_RV_SENT_NAME" ]]; then
        _rv_container_running "$_RV_SENT_NAME" && { docker stop -t 2 "$_RV_SENT_NAME" >/dev/null 2>&1 || true; }
        _rv_container_exists "$_RV_SENT_NAME" && { docker rm -f "$_RV_SENT_NAME" >/dev/null 2>&1 || true; }
        _rv_container_exists "$_RV_SENT_NAME" && { _rv_err "the plan sentinel container is still present after teardown: $_RV_SENT_NAME"; failed=1; present=1; }
        _rv_say_debug "Plan sentinel torn down"
        # What the sentinel decided, from the records only it can write (Plan 369b).
        [[ -n "${NYIA_MESH_SPOOL_ROOT:-}" ]] && { reviewer_spool_summary "$NYIA_MESH_SPOOL_ROOT" >&2 || true; }
        # Plan 420: its model died during the session (the TUI owns the terminal until now).
        [[ -n "${NYIA_MESH_SPOOL_ROOT:-}" ]] && { reviewer_spool_sentinel_notice "$NYIA_MESH_SPOOL_ROOT" "${SPOOL_SENTINEL_MEMORY:-}" >&2 || true; }
        _RV_SENT_PROJECT=""
        _RV_SENT_NAME=""; _RV_SENT_PID=""
    fi
    for i in "${!_RV_NAMES[@]}"; do
        name="${_RV_NAMES[$i]}"
        if _rv_container_running "$name"; then
            docker stop -t "$REVIEWER_STOP_TIMEOUT_SECONDS" "$name" >/dev/null 2>&1 || true
            _rv_container_running "$name" && { docker kill "$name" >/dev/null 2>&1 || true; }
        fi
        # A peer interrupted between `docker create` and start is left in state Created, which `--rm`
        # never collects and `stop` never touches (measured on the VM 2026-10-08: a Ctrl-C during the
        # readiness wait left `nyiakeeper-codex-reviewer-…  Created` behind). Remove by name, any state.
        _rv_container_exists "$name" && { docker rm -f "$name" >/dev/null 2>&1 || true; }
    done
    for i in "${!_RV_PIDS[@]}"; do
        pid="${_RV_PIDS[$i]}"
        [[ -n "$pid" ]] || continue
        kill -0 "$pid" 2>/dev/null && kill -TERM "$pid" 2>/dev/null
        # BOUNDED reap (code review SF-1): a wrapper that ignores TERM (stuck in a prompt, or in a
        # `docker run` whose container ignores signals) used to hold `wait` for up to its whole
        # max-minutes budget. Give it the stop timeout, then KILL.
        local _t=0
        while kill -0 "$pid" 2>/dev/null && (( _t < REVIEWER_STOP_TIMEOUT_SECONDS + 5 )); do sleep 1; _t=$((_t + 1)); done
        kill -0 "$pid" 2>/dev/null && kill -KILL "$pid" 2>/dev/null
        rc=0; wait "$pid" 2>/dev/null || rc=$?      # `|| rc=$?`: a stopped peer's 143 must not trip errexit
        # 0 = bounded run finished; 143/130 = we stopped it; anything else is a peer failure.
        case "$rc" in 0|130|137|143) ;; *) failed=1; _rv_warn "reviewer peer '${_RV_CLIS[$i]}' exited $rc — log: $_RV_RUNDIR/peer-${_RV_CLIS[$i]}.log" ;; esac
    done
    _rv_stop_session_reap
    if (( ${#_RV_NAMES[@]} > 0 )); then
        for i in "${!_RV_NAMES[@]}"; do
            _rv_container_exists "${_RV_NAMES[$i]}" && { _rv_err "reviewer peer container still present after teardown: ${_RV_NAMES[$i]}"; failed=1; present=1; }
        done
        _rv_say_debug "Reviewer peers torn down (${#_RV_NAMES[@]})"
    fi
    (( present == 0 )) && _rv_mark_session_ended "${NYIA_MESH_SPOOL_ROOT:-}"
    # Keep the per-peer logs unless EVERY peer both came up and ended cleanly. An interrupted launch
    # (Ctrl-C during the readiness wait, measured on the VM 2026-10-08) used to wipe the one file that
    # said why the peer never started.
    if [[ -z "$_RV_SCREENS_PENDING" ]] && (( failed == 0 )) && (( ${#_RV_STARTED[@]} == ${#_RV_NAMES[@]} )) \
       && [[ -n "$_RV_RUNDIR" && -d "$_RV_RUNDIR" && "$_RV_RUNDIR" == */nyia-mesh-run.* ]]; then
        rm -rf "${_RV_RUNDIR:?}"
    elif [[ -n "$_RV_RUNDIR" && -d "$_RV_RUNDIR" ]]; then
        _rv_warn "reviewer peer logs kept at $_RV_RUNDIR"
    fi
    trap - HUP INT TERM QUIT PIPE
    [[ -z "$_rv_saved_traps" ]] || eval "$_rv_saved_traps"
    return 0
}
