#!/usr/bin/env bash
# SPDX-License-Identifier: AGPL-3.0-or-later OR Proprietary
# Copyright (c) 2024 Nyia Keeper Contributors
#
# Mechanism #7 — review provenance. Split out of lib/mesh.sh on 2026-10-05.
#
# WHY A SEPARATE FILE. mesh.sh had grown to 1276 lines / 43 functions against CLAUDE.md's "under 300
# lines" rule, and this is the cleanest seam in it: everything here is reachable through ONE contract
# (NYIA_MESH_RUN_KEY_FD names a descriptor holding the per-(run,reviewer) key), nothing else in mesh.sh
# depends on its internals, and it carries the densest test coverage in the family — so a regression
# surfaces immediately rather than quietly.
#
# It is SOURCED BY mesh.sh, not loaded directly by callers: /usr/local/share/nyia/mesh.sh remains the
# single entry point, so no caller changed. The functions here call mesh.sh's helpers (_mesh_err,
# _mesh_sha256, MESH_PARTY_RE) at runtime, so load order does not matter.
#
# ⚠️ SHIPPING. This file must appear in scripts/preprocess-runtime.sh (twice: dist/lib and
# docker/shared/), and in docker/base/Dockerfile (COPY + chmod). A lib file missing from any of those
# SILENTLY FAILS TO SHIP — the host suite sources the dev tree and stays green while a published image
# lacks it. tests/bats/test_dist_parity.bats asserts all three for every lib/mesh*.sh.

# A guard that arrived from the ENVIRONMENT is refused, exactly as mesh.sh refuses its own: a
# pre-set guard makes sourcing a no-op, which would leave an attacker's permissive functions in place
# with nothing visible in any dispatcher. mesh.sh had this check; the two files SPLIT OUT of it did
# not, so exporting either name silently turned that half of the library into a no-op.
# /proc/$$/environ, not /proc/self/environ: $$ is the SHELL, while /proc/self inside a command's
# arguments is the COMMAND (see the _MESH_RUN_KEY guard, which was inert for exactly that reason).
if [[ -n "${_NYIA_MESH_PROVENANCE_SH_LOADED:-}" ]]; then
    if [[ -r "/proc/$$/environ" ]] && grep -qaz '^_NYIA_MESH_PROVENANCE_SH_LOADED=' "/proc/$$/environ" 2>/dev/null; then
        printf 'ERROR: mesh: _NYIA_MESH_PROVENANCE_SH_LOADED arrived from the environment - refusing to skip load (gate-bypass attempt)\n' >&2
        return 1
    fi
    return 0
fi
_NYIA_MESH_PROVENANCE_SH_LOADED=1

# THE single round enumerator. Echoes "<n> <path>" per round, ascending. Exit 0 = a well-formed
# set (possibly empty, possibly with gaps, each named on stderr: see Plan 439 below); 1 = the set is STRUCTURALLY broken and must not be trusted.
#
# ⚠️ WHY A DIRECTORY SCAN AND NOT A SEQUENTIAL WALK. Three places used to enumerate rounds with three
# different semantics, and two of them walked `while [[ -f round-$r.md ]]` — which stops at the first
# GAP. Measured: with rounds 1-3 signed, deleting round-1 made `mesh_verified_rounds` return
# **exit 0 with an EMPTY set**, bad=0, nothing on stderr. Its three-valued contract exists precisely
# to stop that conflation; an orchestrator reading "every round present verified, here are none"
# treats a suppressed MUST-FIX round as "no objections". The same walk was in the artifact assembly,
# so the human document silently held nothing after the gap while printing "each round signed".
# One `rm` by any peer, and no failure anywhere.
#
# Plan 439 (R15, R24): a GAP is no longer a failure. Round numbers are now CLAIMED before the review
# screen judges the review, so a review that is blocked, fails or is abandoned keeps its number and
# leaves a gap for good. The sequential walk's bug stays fixed: every round that exists is listed (never
# a silent truncation), and each absent number is NAMED on stderr (and as an ABSENT row by `nyia mesh
# verify`). What made a gap an attack is gone with R23: no reviewer can write or delete in the project;
# only the session's own publisher writes rounds/, and it never replaces one.
# Still a HARD failure: a stray file, a `.mac` with no
# `.md` beside it (the two renames are not atomic, so this is also what a crash mid-publish leaves),
# and a round number past the ceiling (the writer caps at MESH_ROUND_CEILING; a verifier that walks
# further just does the attacker's work — 150 planted files cost ~780ms of spawns before this).
_mesh_enumerate_rounds() {   # <rounds-dir>
    local rounds="$1" f base num max=0 bad=0 i
    local -a seen=()
    [[ -d "$rounds" ]] || return 0
    for f in "$rounds"/*; do
        [[ -e "$f" ]] || continue                      # unmatched glob
        base="$(basename "$f")"
        [[ "$base" == *.md.mac ]] && continue          # paired with its .md below
        if [[ ! "$base" =~ ^round-([0-9]{1,3})\.md$ ]]; then
            _mesh_err "mesh rounds: unexpected file in rounds/: $(_mesh_display_field "$base" 64) - refusing the set"
            bad=1; continue
        fi
        num=$((10#${BASH_REMATCH[1]}))
        if (( num < 1 || num > MESH_ROUND_CEILING )); then
            _mesh_err "mesh rounds: round $num is outside 1..${MESH_ROUND_CEILING} - refusing the set"
            bad=1; continue
        fi
        seen[$num]=1
        (( num > max )) && max=$num
    done
    for f in "$rounds"/*.md.mac; do
        [[ -e "$f" ]] || continue
        [[ -f "${f%.mac}" ]] \
            || { _mesh_err "mesh rounds: $(_mesh_display_field "$(basename "$f")" 64) has no .md beside it - refusing the set"; bad=1; }
    done
    for (( i=1; i<=max; i++ )); do
        [[ -n "${seen[$i]:-}" ]] \
            || _mesh_err "mesh rounds: round $i is absent (a review that was blocked, failed or abandoned keeps its number; or a deleted round)"
    done
    (( bad == 0 )) || return 1
    for (( i=1; i<=max; i++ )); do [[ -n "${seen[$i]:-}" ]] && printf '%s %s\n' "$i" "$rounds/round-${i}.md"; done
    return 0
}

# THE ONLY PLACE THAT ENUMERATES REVIEW ARTIFACTS (313g specs/R7.md cl.a + specs/R1-V1.md cl.5).
#
# Why a single entry point matters: convergence is recomputed from the artifacts, and the artifact
# path is FULLY PREDICTABLE — derived from envelope fields the attacker chose, on the shared mount. A
# peer that writes "no must-fix, approved" into the expected place is COUNTED unless the input set is
# MAC-verified first. "Recompute from the artifacts" is therefore only as trustworthy as the set, and
# any second enumerator anywhere in the codebase reintroduces the hole. 313e must call this and
# nothing else.
#
# Exit status is deliberately three-valued, because "no verified set" and "an empty verified set" are
# different facts and conflating them is how a forged convergence would slip through:
#   0 — every round present verified; their paths are on stdout (possibly none, if there are none)
#   1 — at least one round FAILED verification; the failures are named on stderr
#   2 — provenance is UNAVAILABLE (no key descriptor), so NO verified set can be produced at all
mesh_verified_rounds() {   # <reviews-dir>
    local reviews="$1" rounds="$1/rounds" n f bad=0 emitted=0
    [[ -n "$reviews" ]] || { _mesh_err "mesh verified-rounds: reviews dir required"; return 2; }
    if [[ -z "${NYIA_MESH_RUN_KEY_FD:-}" ]]; then
        _mesh_err "mesh verified-rounds: no run key - provenance unavailable, so there is NO verified set (an unsigned artifact is not a verified one)"
        return 2
    fi
    local listing
    # A structurally broken set is reported as a FAILURE, never as an empty success.
    listing=$(_mesh_enumerate_rounds "$rounds") \
        || { _mesh_err "mesh verified-rounds: the round set is structurally broken - refusing to produce a verified set"; return 1; }
    [[ -n "$listing" ]] || return 0
    while read -r n f; do
        [[ -n "$f" ]] || continue
        if mesh_verify_round "$f" >/dev/null 2>&1; then
            printf '%s\n' "$f"; emitted=$((emitted + 1))
        else
            _mesh_err "mesh verified-rounds: round $n FAILED verification - excluded from the set"
            bad=$((bad + 1))
        fi
    done <<< "$listing"
    (( bad == 0 )) || return 1
    return 0
}

# Plan 441 R9: what happened to a CLAIMED round number that has no round in the project. The claim
# round-claims/<plan dir>/<n> holds the task id that took the number (a reviewer writes it; no session
# mounts round-claims/); the review screen's record verdicts-review/<task>.json is written by that screen
# only. The record must name this plan directory and this round, so a claim pointing at another round's
# cleared task proves nothing. Prints BLOCKED, ABANDONED or DELETED, then a tab, then the task id.
_mesh_verify_claim_word() {   # <spool root> <plan dir> <n>
    local root="$1" pd="$2" n="$3" f tid="" rec line
    f="$root/round-claims/$pd/$n"
    if [[ -f "$f" && ! -L "$f" && ! -p "$f" ]]; then
        IFS= read -r tid < <(timeout 2 head -c 256 -- "$f" 2>/dev/null) || true
    fi
    [[ "$tid" =~ $MESH_ID_RE ]] || { printf 'ABANDONED\t-'; return 0; }
    rec="$root/verdicts-review/$tid.json"
    line=""
    if [[ -f "$rec" && ! -L "$rec" && ! -p "$rec" ]]; then
        line=$(timeout 2 head -c 4096 -- "$rec" 2>/dev/null | jq -r --arg id "$tid" --arg pd "$pd" --argjson n "$((10#$n))" \
            'select(type=="object" and .id==$id and .plan_dir==$pd and .round==$n) | "\(.state) \(.verdict)"' 2>/dev/null)
    fi
    case "$line" in
        "blocked block") printf 'BLOCKED\t%s' "$tid" ;;
        "cleared allow"|"cleared suspicious"|"cleared unscreened") printf 'DELETED\t%s' "$tid" ;;
        *) printf 'ABANDONED\t%s' "$tid" ;;
    esac
}

# The spool of the project behind <base> (host only: the spool library is not in any image), or nothing.
_mesh_verify_spool_root() {   # <base>
    local project root
    project="${1%/}"; project="${project%/.nyiakeeper}"
    declare -f reviewer_spool_root >/dev/null 2>&1 || _mesh_load_spool_module >/dev/null 2>&1 || return 1
    root=$(reviewer_spool_root "$project" 2>/dev/null) || return 1
    [[ -d "$root" && ! -L "$root" ]] || return 1
    printf '%s' "$root"
}

# `nyia mesh verify [<plan-selector>]` — let the HUMAN check what a reviewer actually signed.
#
# Without this the signatures were unfalsifiable in practice: only the container that produced a MAC
# could check it, so "provably came from the reviewer you asked for" was a claim the user had no way to
# test. This reads the verification key from the host keystore (never the project mount) and reports,
# per round, whether the bytes on disk are the bytes that were signed.
mesh_cmd_verify() {   # <base> <plan-selector|"">
    local base="$1" sel="${2:-}" ref reviews rounds r total=0 ok=0 bad=0 unver=0 stale=0 runs run dir who
    [[ -n "$base" ]] || { _mesh_err "mesh verify: base required"; return 1; }
    if [[ -n "$sel" ]]; then
        ref=$(_mesh_resolve_plan "$sel" "$base") || return 1
    else
        _mesh_err "mesh verify: a plan selector is required (e.g. nyia mesh verify 313a)"; return 1
    fi
    if [[ "$(basename "$ref")" == "plan.md" ]]; then
        reviews="$base/$(dirname "$ref")/reviews"
    else
        reviews="$base/$MESH_PAYLOAD_SUBDIR"
    fi
    rounds="$reviews/rounds"
    # Plan 441 R9: the claims of this plan in the spool (per-plan layout; host only). The highest claimed
    # number comes from them, so a deleted LAST round is seen too.
    local claims_dir="" pd="" _vroot="" _c _cb _maxclaim=0 deleted=0 absent=0 _vword _vtid _vdetail
    if [[ "$(basename "$ref")" == "plan.md" ]]; then
        pd="$(basename "$(dirname "$ref")")"
        if [[ "$pd" =~ $MESH_PLAN_DIR_RE && "$pd" != *..* ]] && _vroot=$(_mesh_verify_spool_root "$base"); then
            claims_dir="$_vroot/round-claims/$pd"
            [[ -d "$claims_dir" && ! -L "$claims_dir" ]] || claims_dir=""
        fi
    fi
    if [[ -n "$claims_dir" ]]; then
        for _c in "$claims_dir"/*; do
            _cb="${_c##*/}"
            if [[ "$_cb" =~ ^[0-9]{1,3}$ ]] && (( 10#$_cb > _maxclaim )); then _maxclaim=$((10#$_cb)); fi
        done
        (( _maxclaim > 0 )) || claims_dir=""
    fi
    if [[ ! -d "$rounds" && -z "$claims_dir" ]]; then
        printf 'no signed rounds for %s (nothing to verify)\n' "$sel"; return 0
    fi
    # One row for a number with no round in the project.
    _mesh_verify_gap() {   # <n>
        if [[ -z "$claims_dir" ]]; then
            absent=$((absent + 1))
            printf '%-10s %-9s %s\n' "round-$1" "ABSENT" "no round with this number (a blocked, failed or abandoned review keeps its number)"
            return 0
        fi
        if [[ ! -e "$claims_dir/$1" && ! -L "$claims_dir/$1" ]]; then
            absent=$((absent + 1))
            printf '%-10s %-9s %s\n' "round-$1" "ABSENT" "no round and no claim with this number in the spool"
            return 0
        fi
        IFS=$'\t' read -r _vword _vtid < <(_mesh_verify_claim_word "$_vroot" "$pd" "$1")
        case "$_vword" in
            BLOCKED) _vdetail="the review screen blocked this review (task $_vtid); the number stays used" ;;
            DELETED) _vdetail="the review screen CLEARED this review (task $_vtid), but its round file is not in the project: deleted, or never published"
                     deleted=$((deleted + 1)) ;;
            *)       _vword=ABANDONED; _vdetail="claimed (task ${_vtid:--}), but the review screen has no verdict for this round: it failed or was abandoned" ;;
        esac
        printf '%-10s %-9s %s\n' "round-$1" "$_vword" "$_vdetail"
    }

    # Try every key this host recorded, newest run first: the artifact names the reviewer, but not
    # which run produced it, and a plan may have been reviewed across several runs.
    local kroot="${XDG_RUNTIME_DIR:-${TMPDIR:-/tmp}}/nyia-mesh-keys"
    printf '%-10s %-9s %s\n' "ROUND" "RESULT" "DETAIL"
    # Same enumerator as mesh_verified_rounds and the artifact assembly. Before this there were three
    # with three semantics (a glob here, sequential walks there), so after a deleted round the HUMAN
    # saw rounds 2-3 as OK while the orchestrator's verified set was EMPTY — the two disagreeing about
    # what exists is exactly what R1-V1 cl.5 / R7 cl.a forbid.
    local _vlisting="" _vn
    if [[ -d "$rounds" ]] && ! _vlisting=$(_mesh_enumerate_rounds "$rounds"); then
        printf '%-10s %-9s %s\n' "-" "BROKEN" "the round set is structurally broken (stray file, orphaned .mac, or a number past the ceiling)"
        printf '\nRefusing to report per-round results for a set that is not complete.\n'
        return 1
    fi
    local _vprev=0 _vgap
    while read -r _vn r; do
        [[ -n "$r" && -f "$r" ]] || continue
        # Plan 439: a number between two rounds that has no round is shown, never skipped silently.
        for (( _vgap=_vprev+1; _vgap<_vn; _vgap++ )); do
            _mesh_verify_gap "$_vgap"
        done
        _vprev=$_vn
        total=$((total + 1))
        local verified="" macf="${r}.mac" round_stale=""
        if [[ ! -f "$macf" ]]; then
            printf '%-10s %-9s %s\n' "$(basename "$r" .md)" "UNSIGNED" "no .mac beside it"
            unver=$((unver + 1)); continue
        fi
        who=$(awk '{print $3}' "$macf" 2>/dev/null)
        [[ "$who" =~ $MESH_PARTY_RE ]] || who=""
        if [[ -n "$who" && -d "$kroot" ]]; then
            while IFS= read -r run; do
                [[ -r "$run/$who.key" ]] || continue
                # NOT in a command substitution or a pipeline: the stale flag is a variable of THIS shell.
                if mesh_keystore_open_fd "$(basename "$run")" "$who" 2>/dev/null \
                   && mesh_verify_round "$r" >/dev/null 2>&1; then
                    verified="$(basename "$run")"; round_stale="${_MESH_VERIFY_STALE:-}"; break
                fi
            done < <(find "$kroot" -mindepth 1 -maxdepth 1 -type d 2>/dev/null | sort -r)
        fi
        if [[ -n "$verified" && -n "$round_stale" ]]; then
            # Authentic, but about an EARLIER version of the plan: the reviewer never saw the plan as it
            # is now. Its own word, its own count — never folded into OK.
            printf '%-10s %-9s %s\n' "$(basename "$r" .md)" "STALE" "signed by $who (run $verified), but the plan has CHANGED since this review"
            ok=$((ok + 1)); stale=$((stale + 1))
        elif [[ -n "$verified" ]]; then
            printf '%-10s %-9s %s\n' "$(basename "$r" .md)" "OK" "signed by $who (run $verified)"
            ok=$((ok + 1))
        else
            printf '%-10s %-9s %s\n' "$(basename "$r" .md)" "FAILED" "no recorded key verifies this round"
            bad=$((bad + 1))
        fi
    done <<< "$_vlisting"
    # numbers past the last round that only the claims know of (a deleted LAST round)
    for (( _vgap=_vprev+1; _vgap<=_maxclaim; _vgap++ )); do
        _mesh_verify_gap "$_vgap"
    done
    printf '\n%s round(s): %s verified, %s failed, %s unsigned\n' "$total" "$ok" "$bad" "$unver"
    if (( absent > 0 )) && [[ -z "$claims_dir" ]]; then
        printf 'There is no claim data in the spool for this plan (older rounds, or reviews from another machine):\nan ABSENT number cannot be told blocked, abandoned or deleted.\n'
    fi
    if (( deleted > 0 )); then
        printf '%s round(s) DELETED: the review screen cleared them, but their files are not in the project.\n' "$deleted"
        printf 'A cleared review was removed from the project (or never published): verify fails.\n'
    fi
    (( stale == 0 )) || printf '%s verified round(s) are STALE: authentic, but written about an earlier version of the plan.\nThe plan as it is now has NOT been reviewed by them.\n' "$stale"
    if (( bad > 0 )); then
        printf 'A FAILED round means the bytes on disk are not the bytes that were signed, OR the key\n'
        printf 'that signed it is not on this host (keys live only for the session that created them).\n'
        return 1
    fi
    (( deleted == 0 )) || return 1
    (( unver == 0 )) || printf 'Unsigned rounds carry no provenance — do not read them as attributed.\n'
    return 0
}

# Where the HOST keeps verification keys — OFF the project mount (313f D-20261004-313F-STATE-OFF-MOUNT).
#
# WHY THIS EXISTS. Signing a review is useless if nobody can check it, and until now nobody could: the
# host generated the key, fed it to the container, and DROPPED ITS COPY — so the only process able to
# verify a MAC was the container that produced it. The worker's own assembly caught tampering between
# its rounds, but a human reading the artifact later had no way to confirm provenance, which is the
# entire claim mechanism #7 exists to make. R1-V1 cl.1 assigns the verification keys to the
# orchestrator; the orchestrator (313e) does not exist, and the launcher already has the key, so the
# launcher keeps it.
#
# NOT on the project mount: that is the untrusted surface every peer shares, and a key there is a key
# for everyone. $XDG_RUNTIME_DIR when the session has one (user-owned tmpfs, 0700 by convention);
# otherwise a 0700 directory under TMPDIR, created by us.
_mesh_keystore_dir() {   # <run_id> -> prints the directory, creating it 0700
    local run="$1" base
    [[ "$run" =~ ^[A-Za-z0-9._-]{1,64}$ ]] || { _mesh_err "mesh keystore: bad run id"; return 1; }
    # `.` and `..` pass the character class above and are path components, not names: `..` made this
    # function return 0, chmod 0700 the keystore's PARENT, and hand back a directory outside the
    # keystore (Plan 315 Round 3, observed). No caller passes one today; a verifier that ever trusted
    # a run id read from a file on the mount would have. A run id must start with an alphanumeric.
    [[ "$run" =~ ^[A-Za-z0-9] && "$run" != *..* ]] || { _mesh_err "mesh keystore: bad run id"; return 1; }
    base="${XDG_RUNTIME_DIR:-${TMPDIR:-/tmp}}/nyia-mesh-keys"
    # `mkdir -p` FOLLOWS a symlink planted at the target, and with XDG_RUNTIME_DIR unset this path is
    # predictable (/tmp/nyia-mesh-keys), so a local user can pre-create it as a link to a directory
    # they own. The key FILE stays 0600 via umask, so this is not disclosure — the risk is
    # REPLACEMENT, after which `nyia mesh verify` would print "OK  signed by <who>" under the
    # attacker's key. Refuse a symlink rather than merely not following it, and create with the mode
    # instead of chmod'ing afterwards (which leaves a window and whose failure was ignored).
    local p
    for p in "$base" "$base/$run"; do
        [[ -L "$p" ]] && { _mesh_err "mesh keystore: $p is a symlink - refusing"; return 1; }
    done
    if ! mkdir -p -m 0700 "$base" 2>/dev/null; then
        _mesh_err "mesh keystore: cannot create $base"; return 1
    fi
    [[ -L "$base" ]] && { _mesh_err "mesh keystore: $base became a symlink during creation - refusing"; return 1; }
    if ! mkdir -p -m 0700 "$base/$run" 2>/dev/null; then
        _mesh_err "mesh keystore: cannot create $base/$run"; return 1
    fi
    # Enforce the mode rather than hoping: a pre-existing directory keeps its old permissions, and
    # ignoring a chmod failure is how an unenforced 0700 looked enforced.
    if ! chmod 0700 "$base" "$base/$run" 2>/dev/null; then
        _mesh_err "mesh keystore: cannot enforce 0700 on $base/$run - refusing to store keys there"
        return 1
    fi
    printf '%s' "$base/$run"
}

# Record a reviewer's key so a later verifier can check what that reviewer signed.
mesh_keystore_put() {    # <run_id> <reviewer> <key>
    local run="$1" who="$2" key="$3" dir f
    [[ "$who" =~ $MESH_PARTY_RE ]] || { _mesh_err "mesh keystore: bad reviewer id"; return 1; }
    [[ "$key" =~ ^[0-9a-f]{64}$ ]] || { _mesh_err "mesh keystore: key is not 64 hex"; return 1; }
    dir=$(_mesh_keystore_dir "$run") || return 1
    f="$dir/$who.key"
    # Create with restrictive permissions BEFORE the bytes land — not after, which would leave a window.
    ( umask 0077; printf '%s\n' "$key" > "$f" ) || { _mesh_err "mesh keystore: write failed"; return 1; }
    chmod 0600 "$f" 2>/dev/null || true
}

# Open a stored key on a descriptor and export only its NUMBER, matching the worker-side contract.
# Printing the key would put it in a command substitution, i.e. in this shell's memory and any trace.
mesh_keystore_open_fd() {  # <run_id> <reviewer> -> sets NYIA_MESH_RUN_KEY_FD
    local run="$1" who="$2" dir f fd
    dir=$(_mesh_keystore_dir "$run") || return 1
    f="$dir/$who.key"
    [[ -r "$f" ]] || { _mesh_err "mesh keystore: no key for reviewer '$who' in run '$run'"; return 1; }
    # Close the descriptor this function opened LAST time. mesh_cmd_verify calls it once per
    # recorded run per round, and nothing ever closed one: measured, 40 opens leaked 40 descriptors,
    # so rounds x runs walks toward ulimit -n. Tracked here rather than in the caller because the
    # caller that leaks is not the one that opens.
    if [[ -n "${_MESH_KEYSTORE_FD:-}" ]]; then
        exec {_MESH_KEYSTORE_FD}<&- 2>/dev/null || true
        _MESH_KEYSTORE_FD=""
    fi
    exec {fd}< "$f" || { _mesh_err "mesh keystore: cannot open the key"; return 1; }
    _MESH_KEYSTORE_FD="$fd"
    NYIA_MESH_RUN_KEY_FD="$fd"
    _MESH_RUN_KEY=""        # force a re-read from this descriptor
}

# --- Mechanism #7: per-(run,reviewer) HMAC provenance (313g specs/R1-V1.md) --------------------
#
# KEY CUSTODY. The key is read ONCE from a file descriptor whose number arrives in
# NYIA_MESH_RUN_KEY_FD, into a NON-EXPORTED shell variable. It is never an env var holding the key
# itself and never an argument, because both are readable by a same-UID observer:
# /proc/<pid>/environ records the environment AT EXEC and survives a later `unset`, and
# /proc/<pid>/cmdline exposes argv. On the Codex worker this matters concretely --
# `codex exec --sandbox read-only` grants FULL DISK READ, so /proc is readable by the very model the
# key is being withheld from. 313f generates the key and supplies the descriptor (its R10).
# DROP any inherited value at load, and with it the export attribute.
#
# Two distinct holes this closes, both found by a failing test rather than by reading:
#  1. If _MESH_RUN_KEY already exists in the ENVIRONMENT, a plain assignment keeps its export
#     attribute — so the key would be inherited by every child this worker spawns, including the LLM.
#  2. Worse: the load path short-circuits when the variable is already set, so an attacker who
#     exports _MESH_RUN_KEY=<known> gets the worker to SIGN WITH A KEY THE ATTACKER KNOWS. That is not
#     a failed verification, it is a forgery capability — they can then mint MACs for that reviewer.
# So an inherited value is never a key: it is dropped unconditionally before anything reads it.
unset -v _MESH_RUN_KEY 2>/dev/null || true
_MESH_RUN_KEY=""            # non-exported by construction, having just been unset
_mesh_load_run_key() {
    # Never honour a value that could have come from the environment: re-drop, then read from the fd.
    # ⚠️ /proc/$$/environ, NOT /proc/self/environ. `grep` is a CHILD, so /proc/self resolved to
    # GREP's own environ — which no longer carries the variable, because the unconditional `unset -v`
    # at load already removed it from what children inherit. This check therefore COULD NOT FIRE for
    # the attack it was written for (measured: silent, while /proc/$$/environ plainly contained the
    # inherited key). `$$` is the SHELL's pid, and its environ is frozen AT EXEC, so it still shows
    # an inherited value after the unset — which is exactly the evidence wanted.
    # The hazard was never the inert check; it was this file's claim that the hole is "closed twice
    # over", which would let a later cleanup drop the real `unset` as redundant and reopen it with a
    # green guard.
    if [[ -r "/proc/$$/environ" ]] && grep -qaz '^_MESH_RUN_KEY=' "/proc/$$/environ" 2>/dev/null; then
        unset -v _MESH_RUN_KEY 2>/dev/null || true
        _MESH_RUN_KEY=""
        _mesh_err "mesh sign: _MESH_RUN_KEY arrived from the environment - discarded (keys come from the descriptor only)"
    fi
    [[ -z "$_MESH_RUN_KEY" ]] || return 0
    local fd="${NYIA_MESH_RUN_KEY_FD:-}"
    [[ -n "$fd" ]] || { _mesh_err "mesh sign: no NYIA_MESH_RUN_KEY_FD - no key, no provenance"; return 1; }
    [[ "$fd" =~ ^[0-9]+$ ]] || { _mesh_err "mesh sign: NYIA_MESH_RUN_KEY_FD is not a descriptor number"; return 1; }
    [[ -r "/proc/self/fd/$fd" ]] || { _mesh_err "mesh sign: descriptor $fd is not readable"; return 1; }
    unset -v _MESH_RUN_KEY 2>/dev/null || true      # clears any export attribute before we assign
    _MESH_RUN_KEY="$(tr -d '\r\n' < "/proc/self/fd/$fd")" \
        || { _mesh_err "mesh sign: could not read the run key"; return 1; }
    [[ ${#_MESH_RUN_KEY} -ge 32 ]] \
        || { _MESH_RUN_KEY=""; _mesh_err "mesh sign: run key is too short (need >= 32 chars)"; return 1; }
    return 0
}

# HMAC-SHA256 of stdin under the loaded run key.
#
# ⚠️ THE KEY GOES ON A DESCRIPTOR, NEVER IN ARGV. This used to be
#   openssl dgst -sha256 -hmac "$_MESH_RUN_KEY"
# which put the key in `/proc/<pid>/cmdline` of a child — a direct violation of R1-V1 cl.2 ("never in
# any command line"), in a threat model that explicitly GRANTS the peer /proc read, and with
# `codex exec --sandbox read-only` handing it to the very model the key is withheld from. Proven by
# holding an openssl process open and reading its cmdline. One sign plus one verify per round, and
# every artifact write re-verifies every round, so a single task opened many windows.
# `-macopt hexkey:` is NOT a fix — same argv exposure. Nor is `set -x` safe on the old form.
#
# So: CODE in argv, KEY on fd 3, MESSAGE on stdin. The descriptor is fed by a process substitution
# running bash's `printf` BUILTIN — a fork, not an exec — so the key never becomes any process's
# argv, and it is a non-exported variable so it is in no process's environ either.
#
# The switch from openssl to python3 was gated on KNOWN-VECTOR EQUALITY first (short key, long key,
# multi-line message, non-ASCII message, symbols): all agreed with openssl's digests, so previously
# signed rounds still verify. `python3` is present in nyiakeeper/base:latest (verified).
_mesh_hmac_stdin() {
    local out kfd
    command -v python3 >/dev/null 2>&1 || { _mesh_err "mesh sign: python3 not available - cannot HMAC without putting the key in argv"; return 1; }
    [[ -n "$_MESH_RUN_KEY" ]] || { _mesh_err "mesh sign: no run key loaded"; return 1; }
    exec {kfd}< <(printf '%s' "$_MESH_RUN_KEY")
    # -I: without it Python looks for modules in the current directory first, so a hmac.py in the project ran
    # here, on the host, and could read the key.
    out=$(python3 -I -c 'import hmac, hashlib, os, sys
key = os.read(3, 65536)
sys.stdout.write(hmac.new(key, sys.stdin.buffer.read(), hashlib.sha256).hexdigest())' 3<&"$kfd" 2>/dev/null)
    exec {kfd}<&-
    [[ "$out" =~ ^[0-9a-f]{64}$ ]] || { _mesh_err "mesh sign: hmac produced no digest"; return 1; }
    printf '%s' "$out"
}

# The CANONICAL binding. Newline-delimited labelled fields, every value from a constrained charset
# (party regex / task-id regex / lowercase hex / digits) so no value can contain a newline and forge
# a field. Covering the ARTIFACT BYTES is the whole point: without that term a valid MAC for a given
# (reviewer, run, task, plan) is valid for ANY body, and the MAC sits on the untrusted mount where any
# peer can lift it onto a substituted review. `round` is included as well -- beyond R1-V1's field list
# -- so two legitimately signed rounds of the same task cannot be reordered or swapped.
# The plan a round belongs to, derived from the round's OWN LOCATION. Both signing and verification
# call this, so neither side can be told a different story about where the round lives.
#
# ⚠️ WHY IDENTITY AND NOT JUST THE DIGEST. The MAC bound the plan's content digest but no plan
# IDENTITY, so `cp round-1.md round-1.md.mac` into another plan's rounds/ verified clean — that plan
# gaining a signed, attributed APPROVE written about a different one. One cp, no key, no race.
#
# Layout: <base>/plans/<plan-dir>/reviews/rounds/round-N.md  ->  identity = <plan-dir>.
# The LEGACY FLAT layout has no identity to bind: there, `reviews` IS <base>/plans, so rounds land in
# <base>/plans/rounds shared by EVERY plan — two plans' round-1.md are literally the same file. That
# shape cannot carry per-plan provenance at all, so it is refused rather than silently unverifiable.
_mesh_round_plan_identity() {   # <round-file> -> prints the plan identity, or fails
    local f="$1" rounds reviews plandir
    rounds=$(dirname "$f"); reviews=$(dirname "$rounds"); plandir=$(dirname "$reviews")
    [[ "$(basename "$rounds")" == "rounds" ]] \
        || { _mesh_err "mesh identity: round is not under a rounds/ directory - refusing"; return 1; }
    if [[ "$(basename "$reviews")" != "reviews" ]]; then
        _mesh_err "mesh identity: rounds/ is not under a per-plan reviews/ directory (legacy flat layout shares one rounds/ across all plans, so a round cannot be bound to a plan) - refusing"
        return 1
    fi
    local id; id=$(basename "$plandir")
    [[ "$id" =~ ^[A-Za-z0-9._-]{1,128}$ ]] \
        || { _mesh_err "mesh identity: unusable plan directory name - refusing"; return 1; }
    printf '%s' "$id"
}

_mesh_mac_input() {  # <reviewer> <run_id> <task_id> <plan_id> <plan_sha> <body_sha> <round>
    local reviewer="$1" run="$2" task="$3" plan_id="$4" plan_sha="$5" body_sha="$6" round="$7"
    [[ "$reviewer" =~ $MESH_PARTY_RE ]]   || { _mesh_err "mesh sign: bad reviewer id"; return 1; }
    [[ "$run"  =~ ^[A-Za-z0-9._-]{1,64}$ ]] || { _mesh_err "mesh sign: bad run id"; return 1; }
    [[ "$task" =~ ^[A-Za-z0-9._-]{1,128}$ ]] || { _mesh_err "mesh sign: bad task id"; return 1; }
    [[ "$plan_id" =~ ^[A-Za-z0-9._-]{1,128}$ ]] || { _mesh_err "mesh sign: bad plan identity"; return 1; }
    [[ "$plan_sha" =~ ^[0-9a-f]{64}$ ]]   || { _mesh_err "mesh sign: bad plan digest"; return 1; }
    [[ "$body_sha" =~ ^[0-9a-f]{64}$ ]]   || { _mesh_err "mesh sign: bad body digest"; return 1; }
    [[ "$round" =~ ^[0-9]{1,3}$ ]]        || { _mesh_err "mesh sign: bad round"; return 1; }
    printf 'nyia-mesh-mac-v2\nreviewer=%s\nrun=%s\ntask=%s\nplanid=%s\nplan=%s\nbody=%s\nround=%s\n' \
        "$reviewer" "$run" "$task" "$plan_id" "$plan_sha" "$body_sha" "$round"
}

# The ONLY way to turn fields into a MAC. Both signing and verifying go through here.
#
# ⚠️ WHY THIS EXISTS — it closes a COMPLETE MAC BYPASS. Both call sites used to be the pipeline
#   mac=$(_mesh_mac_input ... | _mesh_hmac_stdin)
# and a pipeline's exit status is its LAST stage's. So _mesh_mac_input's `return 1` on a rejected
# field was DISCARDED, and because its printf is the last statement it had printed NOTHING — openssl
# then HMAC'd EMPTY STDIN. Every rejected field tuple collapsed to one constant C = HMAC(key, ""),
# on the verifying side as well as the signing side. With C, a peer forges a .mac carrying any
# invalid field plus an arbitrary body and plan digest, and verification RETURNS 0. Measured: a
# forged round with an attacker-authored body and an all-f plan digest verified clean.
#
# This is the PIPELINE sibling of the known "set -e is inert inside $(...)" trap, and nothing
# upstream rescued it: bin/nyia runs `set -e` with NO pipefail. The worker entrypoint happens to set
# pipefail, which masked the SIGNING half — a security primitive must never depend on a caller's
# shell options.
#
# It is one function rather than two guards because fixing one call site and missing the other is
# exactly how this class of defect recurs here (see specs/R5.md on "every sink").
_mesh_mac_compute() {  # <reviewer> <run_id> <task_id> <plan_id> <plan_sha> <body_sha> <round>
    local canonical
    canonical=$(_mesh_mac_input "$@") || return 1
    # Belt and braces: never hash empty input even if a future edit loses the status check above.
    [[ -n "$canonical" ]] || { _mesh_err "mesh mac: canonical input is empty - refusing to HMAC it"; return 1; }
    printf '%s\n' "$canonical" | _mesh_hmac_stdin
}

# Sign a round file. Produces "<file>.mac" holding the hex MAC plus the bound fields, so a verifier
# never has to guess what was covered.
mesh_sign_round() {  # <round-file> <reviewer> <run_id> <task_id> <plan_sha> <round> [<plan_id>]
    local f="$1" reviewer="$2" run="$3" task="$4" plan_sha="$5" round="$6" plan_id="${7:-}"
    local body_sha mac tmp
    _mesh_load_run_key || return 1
    # The plan identity is PASSED IN by the signer, because the bytes are signed OFF-MOUNT (see
    # _mesh_stage_dir) where the path carries no plan identity. The VERIFIER derives it from the
    # published location instead — and that asymmetry is the point: the verifier is the side that
    # must not be fooled, so if a signer claims the wrong plan the round simply fails to verify where
    # it lands. Fail-closed either way.
    # When no identity is given, fall back to deriving it from the file's own location, which keeps
    # direct callers working for a file already sitting in its plan's rounds/ directory.
    [[ -n "$plan_id" ]] || plan_id=$(_mesh_round_plan_identity "$f") || return 1
    body_sha=$(_mesh_sha256 "$f") || return 1
    mac=$(_mesh_mac_compute "$reviewer" "$run" "$task" "$plan_id" "$plan_sha" "$body_sha" "$round") || return 1
    tmp="$(mktemp "$(dirname "$f")/.mac.XXXXXX")" || return 1
    if ! printf 'v2 %s %s %s %s %s %s %s %s\n' "$mac" "$reviewer" "$run" "$task" "$plan_id" "$plan_sha" "$body_sha" "$round" > "$tmp"; then
        rm -f "$tmp"; _mesh_err "mesh sign: could not write the mac"; return 1
    fi
    mv -f "$tmp" "${f}.mac" || { rm -f "$tmp"; return 1; }
}

# Verify a round file against its .mac. ABSENCE IS NOT A PASS.
mesh_verify_round() {  # <round-file>
    local f="$1" macf="${1}.mac" ver mac reviewer run task mac_plan_id plan_sha body_sha round now expect
    local want_plan_id plan_file cur_plan_sha
    _MESH_VERIFY_STALE=""
    _mesh_load_run_key || return 1
    [[ -f "$macf" ]] || { _mesh_err "mesh verify: no mac for $(basename "$f") - refusing (absence is not a pass)"; return 1; }
    read -r ver mac reviewer run task mac_plan_id plan_sha body_sha round < "$macf" 2>/dev/null \
        || { _mesh_err "mesh verify: unreadable mac file"; return 1; }
    [[ "$ver" == "v2" ]] \
        || { _mesh_err "mesh verify: unsupported mac version: $(_mesh_display_field "$ver" 32) (v2 binds the plan identity; v1 could not detect a round copied between plans)"; return 1; }
    # BIND THE ROUND TO ITS PLAN. The .mac travels with the file, so without this one `cp` moved a
    # signed, attributed APPROVE into another plan's rounds/ and it verified clean (measured).
    # The expected identity comes from the round's own LOCATION, derived the same way at both ends.
    want_plan_id=$(_mesh_round_plan_identity "$f") || return 1
    [[ "$mac_plan_id" == "$want_plan_id" ]] \
        || { _mesh_err "mesh verify: REPLAY - this round is signed for plan '$(_mesh_display_field "$mac_plan_id" 64)' but sits under '$(_mesh_display_field "$want_plan_id" 64)'"; return 1; }
    # BIND THE ROUND TO ITS POSITION. `round` was a MAC input but was never compared to anything, and
    # the `.mac` travels WITH the file — so exchanging the round-1 and round-2 pairs left both
    # verifying, with round-1.md containing "Round 2: APPROVE" and its own .mac recording round=2
    # (measured). A peer thereby promotes a later APPROVE over an earlier MUST-FIX round using two
    # renames and no key. The FILENAME is the only statement of position a verifier can trust.
    local want_round
    [[ "$(basename "$f")" =~ ^round-([0-9]{1,3})\.md$ ]] \
        || { _mesh_err "mesh verify: not a round filename: $(_mesh_display_field "$(basename "$f")" 64) - refusing"; return 1; }
    want_round="${BASH_REMATCH[1]}"
    [[ "$round" == "$want_round" ]] \
        || { _mesh_err "mesh verify: round mismatch - file is round $want_round, mac says $(_mesh_display_field "$round" 8) (rounds swapped?)"; return 1; }
    now=$(_mesh_sha256 "$f") || return 1
    [[ "$now" == "$body_sha" ]] \
        || { _mesh_err "mesh verify: artifact bytes do not match the signed digest - substituted body"; return 1; }
    expect=$(_mesh_mac_compute "$reviewer" "$run" "$task" "$mac_plan_id" "$plan_sha" "$body_sha" "$round") || return 1
    [[ "$expect" == "$mac" ]] || { _mesh_err "mesh verify: MAC mismatch - not signed by this run's key"; return 1; }
    # STALE is reported, NOT refused. With the identity matching, a plan-digest mismatch means a valid
    # signature over an EARLIER REVISION of this same plan — which is what happens every time the
    # author edits the plan in response to the review. Refusing it would delete the review document's
    # own history: an outage dressed as a control. Say so and let the reader judge.
    # The state is ALSO set in _MESH_VERIFY_STALE: the stderr line alone was invisible to the one reader
    # who needs it — `nyia mesh verify` calls this with stderr discarded and printed a plain OK for a
    # round that covers other plan bytes (2026-10-10 review F3).
    _MESH_VERIFY_STALE=""
    plan_file="$(dirname "$(dirname "$(dirname "$f")")")/plan.md"
    if [[ -f "$plan_file" ]]; then
        cur_plan_sha=$(_mesh_sha256 "$plan_file" 2>/dev/null) || cur_plan_sha=""
        if [[ -n "$cur_plan_sha" && "$cur_plan_sha" != "$plan_sha" ]]; then
            _MESH_VERIFY_STALE=1
            _mesh_err "mesh verify: STALE - signature is valid, but it covers an EARLIER revision of this plan (plan has changed since the review)"
        fi
    fi
    return 0
}
