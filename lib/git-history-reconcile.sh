#!/usr/bin/env bash
# SPDX-License-Identifier: AGPL-3.0-or-later OR Proprietary
#
# Git history cutoff — Phase B (Plan 278b): lifecycle for the assistant's commits
# that land in the protected shallow `.git` (built by lib/git-history-cutoff.sh).
#
# The shallow preserves real SHAs, so new commits attach cleanly to real history —
# but bringing them back is ALWAYS an explicit, reviewed user action, NEVER
# automatic. This library powers `nyia git-history status|reconcile|rebuild`.
#
# Security/contract invariants:
#   - reconcile defaults to REVIEW (read-only). --apply imports into a NAMESPACED
#     ref (refs/nyia-shallow/<branch>), never force-updates real branches, never
#     auto-merges. --discard drops pending state only, never touches real history.
#   - rebuild refuses to run while commits are pending or the check could not run. Nothing here
#     deletes a shallow (Plan 450 R1): a shallow that is replaced is moved aside to a sibling.
#   - reconcile apply is serialized by a lock inside the shallow dir; rebuild and launch by a
#     per-shallow flock (nyia_gh_lock_acquire).

# Load guard.
# Plan 375: all host git goes through nyia_host_git (a sibling in both layouts).
declare -f nyia_host_git >/dev/null 2>&1 || source "$(dirname "${BASH_SOURCE[0]}")/host-git.sh" 2>/dev/null || true

if [[ -n "${_NYIA_GIT_HISTORY_RECONCILE_LOADED:-}" ]]; then
    return 0 2>/dev/null || true
fi
_NYIA_GIT_HISTORY_RECONCILE_LOADED=1
# Plan 415: the shallow's branch name is box-written; it reaches the terminal only through
# nyia_show_config_text. Lib missing -> the fixed marker, never the raw name.
declare -f nyia_show_config_text >/dev/null 2>&1 \
    || source "$(dirname "${BASH_SOURCE[0]}")/exclusions-cache-utils.sh" 2>/dev/null || true
declare -f nyia_show_config_text >/dev/null 2>&1 \
    || nyia_show_config_text() { [[ -z "$1" ]] || printf '%s' '(unprintable value)'; }

# On-disk location of the protected shallow: the host-private run dir (Plan 373 R3-MF1; it
# was .nyiakeeper/git-shallow, which a running session could rename and replace with a link
# that Docker then followed). Persisted (the first run-dir candidate is in the Nyia home),
# so a crash mid-session loses nothing. Empty + 1 when no private dir exists.
_git_history_shallow_dir() {
    declare -f nyia_git_shallow_dir >/dev/null 2>&1 \
        || source "$(dirname "${BASH_SOURCE[0]}")/exclusions-cache-utils.sh" 2>/dev/null || return 1
    nyia_git_shallow_dir "$1"
}

# === PRIVATE COPY + TIMED CHECK (Plan 450 R8) ===
# WHY: the shallow is written by the box. Host git never opens the live one: it runs on a private
# copy that has only regular files and directories and no pointer out of it, and every check runs in
# ONE child under `timeout -k` (a shell function cannot be passed to timeout, so the child sources this
# lib). A check that fails, is killed or times out is "unknown" (rc 3), never "nothing pending".

# _ghr_clean — drop terminal control bytes from every line printed from box-written text (R3): C0
# except tab, DEL, and the UTF-8 C1 range. Byte classes in the C locale; UTF-8 text above stays whole.
_ghr_clean() {
    local c0 c1
    c0="$(printf '[\001-\010\013-\037\177]')"
    c1="$(printf '\302[\200-\237]')"
    LC_ALL=C sed -e "s/$c0//g" -e "s/$c1//g"
}

# _ghr_lib_dir — absolute dir of this lib (the child sources its siblings from there).
_ghr_lib_dir() { (cd "$(dirname "${BASH_SOURCE[0]}")" && pwd); }

# _ghr_make_copy <shallow> <outdir> — <outdir>/.git = a copy of <shallow>/.git. rc 3 = unreadable or an
# entry that is neither a regular file nor a directory (link, FIFO, socket, device); rc 4 = a pointer
# out of the copy (alternates, commondir, a gitdir file, worktrees): the object store is not isolated.
_ghr_make_copy() {
    local src="$1/.git" out="$2" bad
    [[ -d "$src" && ! -L "$1" && ! -L "$src" ]] || return 3
    bad="$(find -P "$src" ! -type f ! -type d -print 2>/dev/null)" || return 3
    [[ -z "$bad" ]] || { echo "git-history: refusing to read a protected session with a special file or link in it" >&2; return 3; }
    cp -RP -- "$src" "$out/.git" 2>/dev/null || return 3
    # Re-check the COPY: an entry swapped between the scan and the copy cannot reach git.
    bad="$(find -P "$out/.git" ! -type f ! -type d -print 2>/dev/null)" || return 3
    [[ -z "$bad" ]] || return 3
    _ghr_copy_has_pointer "$out/.git" && { echo "git-history: the protected session points outside itself or holds replace refs/info/grafts (alternates, commondir, refs/replace, info/grafts); not reading it" >&2; return 4; }
    return 0
}

# _ghr_copy_has_pointer <gitdir> — 0 when the copy names a path outside itself. A shallow never needs
# an external alternate, a common dir or a linked worktree.
_ghr_copy_has_pointer() {
    local g="$1" f v
    for f in objects/info/alternates objects/info/http-alternates gitdir worktrees info/grafts; do
        [[ -e "$g/$f" || -L "$g/$f" ]] && return 0
    done
    # Nyia itself writes commondir = "./" into every shallow (MEASURED on the VM, 2026-12-05): that placeholder
    # means "this .git" and is allowed; any other value, a link or an unreadable file is a pointer.
    if [[ -e "$g/commondir" || -L "$g/commondir" ]]; then
        [[ -f "$g/commondir" && ! -L "$g/commondir" ]] || return 0
        v="$(_nyia_hg_read_value "$g" commondir 2>/dev/null)" || return 0
        _nyia_hg_is_placeholder "$v" || return 0
    fi
    # Replace refs (box-written) make git show one commit's content under another's sha (Plan 450 round 2).
    [[ -d "$g/refs/replace" ]] && [[ -n "$(find -P "$g/refs/replace" -type f -print 2>/dev/null | head -n 1)" ]] && return 0
    [[ -f "$g/packed-refs" ]] && grep -q 'refs/replace/' "$g/packed-refs" 2>/dev/null && return 0
    return 1
}

# _ghr_stash_entries <copy> — every stash entry (Plan 510 R5), one sha per line. WHY the log file too: `git
# reflog show` leaves out an entry whose object is gone and says nothing; from the file it makes the walk fail.
_ghr_stash_entries() {
    local copy="$1" file="$1/.git/logs/refs/stash" listed="" old new rest rc=0
    nyia_host_git "$copy" rev-parse -q --verify refs/stash >/dev/null 2>&1 || rc=$?
    if [[ "$rc" -eq 0 ]]; then
        listed="$(nyia_host_git "$copy" log -g --format=%H refs/stash -- 2>/dev/null)" || return 3
        listed+=$'\n'"$(nyia_host_git "$copy" rev-parse --verify refs/stash 2>/dev/null)" || return 3
    elif [[ "$rc" -ne 1 ]]; then
        return 3
    fi
    if [[ -e "$file" ]]; then
        [[ -r "$file" ]] || return 3
        while read -r old new rest || [[ -n "$old" ]]; do
            [[ "$new" =~ ^[0-9a-f]{40,64}$ ]] || return 3
            [[ "$new" =~ ^0+$ ]] || listed+=$'\n'"$new"
        done < "$file"
    fi
    printf '%s\n' "$listed" | awk 'NF && !seen[$0]++'
}

# _ghr_unreached <real_repo> <shas> — those that no ref of the real repository reaches (Plan 510 R6: an
# object that is there proves nothing, a failed import leaves it too). Two git calls, not one per commit.
_ghr_unreached() {
    local real="$1" shas="$2" answer sha kind have="" lost="" n=0
    [[ -n "$shas" ]] || return 0
    answer="$(printf '%s\n' "$shas" | nyia_host_git "$real" cat-file --batch-check='%(objectname) %(objecttype)' 2>/dev/null)" || return 3
    while read -r sha kind; do
        [[ -n "$sha" ]] || continue
        n=$((n + 1))
        if [[ "$kind" == commit ]]; then have+="$sha"$'\n'; else echo "$sha"; fi
    done <<< "$answer"
    [[ "$n" -eq "$(printf '%s\n' "$shas" | grep -c .)" ]] || return 3   # an answer cut short is no answer
    [[ -n "$have" ]] || return 0
    lost="$(printf '%s' "$have" | nyia_host_git "$real" rev-list --stdin --not --all 2>/dev/null)" || return 3
    [[ -z "$lost" ]] || printf '%s\n' "$lost"
}

# _ghr_pending_in_copy <real_repo> <copy> [detail file] — Plan 510 R5: the ONE list of what is pending: every
# commit that the copy's branches, HEAD or any stash entry reach and no ref of the real repository reaches,
# newest first, without the helper commits git makes for a stash. 3 = it cannot be worked out. The walk in
# the copy gets no name or id of the real repository: it ends at the shallow boundary.
# The detail file gets "kind<TAB>name<TAB>count<TAB>sha" lines: where the pending commits are.
_ghr_pending_in_copy() {
    local real="$1" copy="$2" detail="${3:-}" rc=0 stash all others parents unreached sha rest p
    local -x GIT_NO_REPLACE_OBJECTS=1   # box-written replace refs must not steer host git
    # A host git call that FAILS is unknown (3), never "nothing pending" (Plan 450 round 3, RV3-1).
    nyia_host_git_inspect "$copy" >/dev/null 2>&1 || return 3
    nyia_host_git "$copy" rev-parse --verify -q HEAD >/dev/null 2>&1 || rc=$?
    # A Nyia-built shallow always has a commit at HEAD: rc 1 means an unreadable or emptied branch ref
    # (the box wrote it), so it is unknown too, never "no commit" (Plan 450 round 4, RV4-1).
    [[ "$rc" -eq 0 ]] || return 3
    stash="$(_ghr_stash_entries "$copy")" || return 3
    all="$(printf '%s' "${stash:+$stash$'\n'}" | nyia_host_git "$copy" rev-list --stdin HEAD --all 2>/dev/null)" || return 3
    unreached="$(_ghr_unreached "$real" "$all")" || return 3
    local -A pending=() helper=()
    while IFS= read -r sha; do [[ -z "$sha" ]] || pending["$sha"]=1; done <<< "$unreached"
    if [[ -n "$stash" && -n "$unreached" ]]; then
        # Parents 2 and 3 of a stash entry hold its index and untracked files, unless a branch has them too.
        parents="$(printf '%s\n' "$stash" | nyia_host_git "$copy" rev-list --no-walk --parents --stdin 2>/dev/null)" || return 3
        others="$(nyia_host_git "$copy" rev-list HEAD --exclude=refs/stash --all 2>/dev/null)" || return 3
        while read -r _ _ rest; do
            for p in $rest; do helper["$p"]=1; done
        done <<< "$parents"
        while IFS= read -r sha; do [[ -z "$sha" ]] || unset "helper[$sha]"; done <<< "$others"
        for sha in ${helper[@]+"${!helper[@]}"}; do unset "pending[$sha]"; done
    fi
    while IFS= read -r sha; do
        [[ -n "$sha" && -n "${pending[$sha]+x}" ]] && echo "$sha"
    done <<< "$all"
    [[ -z "$detail" ]] || _ghr_pending_detail "$copy" "$stash" > "$detail" || return 3
    return 0
}

# _ghr_pending_detail <copy> <stash shas> — called by _ghr_pending_in_copy (its `pending` set is in scope).
# A ref whose tip is not pending has nothing pending: a real ref that reaches it reaches all before it.
_ghr_pending_detail() {
    local copy="$1" stash="$2" refs ref tip peeled head="" rc=0 sha
    head="$(nyia_host_git "$copy" symbolic-ref -q HEAD 2>/dev/null)" || rc=$?
    [[ "$rc" -le 1 ]] || return 3
    if [[ -z "$head" ]]; then
        tip="$(nyia_host_git "$copy" rev-parse --verify HEAD 2>/dev/null)" || return 3
        _ghr_detail_line "$copy" detached HEAD "$tip" || return 3
    fi
    refs="$(nyia_host_git "$copy" for-each-ref --format='%(refname) %(objectname) %(*objectname)' 2>/dev/null)" || return 3
    while read -r ref tip peeled; do
        [[ -n "$ref" && "$ref" != refs/stash ]] || continue
        if [[ "$ref" == refs/heads/* ]]; then _ghr_detail_line "$copy" branch "${ref#refs/heads/}" "$tip" || return 3
        else _ghr_detail_line "$copy" other "$ref" "${peeled:-$tip}" || return 3; fi
    done <<< "$refs"
    while IFS= read -r sha; do
        [[ -n "$sha" && -n "${pending[$sha]+x}" ]] && printf 'stash\t-\t1\t%s\n' "$sha"
    done <<< "$stash"
    return 0
}

_ghr_detail_line() {   # <copy> <kind> <name> <tip> — one line, only when the tip is pending
    local list sha n=0
    [[ -n "${pending[$4]+x}" ]] || return 0
    list="$(nyia_host_git "$1" rev-list "$4" 2>/dev/null)" || return 3
    while IFS= read -r sha; do [[ -n "$sha" && -n "${pending[$sha]+x}" ]] && n=$((n + 1)); done <<< "$list"
    printf '%s\t%s\t%s\t%s\n' "$2" "$3" "$n" "$4"
}

# _ghr_print_detail <detail file> — Plan 510 R5: one line per branch, one for a detached HEAD, one with the
# number of stash entries. Names are box-written: shown escaped.
_ghr_print_detail() {
    local kind name n sha stashes=0
    while IFS=$'\t' read -r kind name n sha; do
        case "$kind" in
            branch) echo "    on branch $(nyia_show_config_text "$name"): $n commit(s)" ;;
            detached) echo "    on a detached HEAD: $n commit(s)" ;;
            other) echo "    on $(nyia_show_config_text "$name"): $n commit(s)" ;;
            stash) stashes=$((stashes + 1)) ;;
        esac
    done < "$1"
    [[ "$stashes" -eq 0 ]] || echo "    stash entries: $stashes"
}

# _ghr_scan_child <real> <shallow> <copy dir> [detail file] — runs in the timed child: copy, isolation check, pending SHAs.
# The copy dir is made (and removed) by the parent: a child killed by the timeout leaves nothing behind.
_ghr_scan_child() {
    local copy="$3" rc=0
    [[ -d "$copy" ]] || return 3
    _ghr_make_copy "$2" "$copy" || return $?
    verify_protected_shallow_git "$copy" >/dev/null 2>&1 || return 4
    _ghr_pending_in_copy "$1" "$copy" "${4:-}" || rc=3
    return "$rc"
}

# _ghr_run_timed <function> <args...> — the function in a child shell under timeout -k, its stdout kept.
# Any failure, kill or timeout other than the function's own 0/3/4 counts as 3 (unknown).
_ghr_run_timed() {
    local t="${NYIA_GHR_CHECK_TIMEOUT:-20}" lib rc=0 tmo
    lib="$(_ghr_lib_dir)"
    tmo="$(command -v timeout || command -v gtimeout)" || tmo=""
    # R8: no timeout tool = no bound = no check: unknown (3), never an unbounded run.
    [[ -n "$tmo" ]] || { echo "git-history: neither timeout nor gtimeout found; the check cannot be bounded, so it is not run" >&2; return 3; }
    "$tmo" -k 2 "$t" bash -c 'unset _NYIA_GIT_HISTORY_CUTOFF_LOADED _NYIA_GIT_HISTORY_RECONCILE_LOADED; source "$1/host-git.sh"; source "$1/git-history-cutoff.sh"; source "$1/git-history-reconcile.sh"; shift; "$@"' _ "$lib" "$@" || rc=$?
    case "$rc" in 0|3|4) return "$rc" ;; *) return 3 ;; esac
}

# _ghr_scan <real_repo> <shallow_dir> [detail file] — prints the pending SHAs (newest first). rc 0 = checked, 3 = unknown
# (nothing may be assumed: keep the shallow, authorize no rebuild), 4 = not isolated. No shallow = 0.
_ghr_scan() {
    [[ -d "$2/.git" || -L "$2/.git" ]] || return 0
    local tmp rc=0
    tmp="$(mktemp -d)" || return 3
    _ghr_run_timed _ghr_scan_child "$1" "$2" "$tmp" "${3:-}" || rc=$?
    rm -rf -- "$tmp"
    return "$rc"
}

# detect_pending_shallow_commits <real_repo> <shallow_dir>
# Prints (newest-first) the assistant's un-reconciled commits (see _ghr_pending_in_copy). Prints nothing when
# there is no shallow, nothing is pending, or the shallow cannot be read safely (callers that must tell those
# apart use _ghr_scan).
detect_pending_shallow_commits() {
    _ghr_scan "$1" "$2" || true
}

# _ghr_shallows <project> — the current shallow, then every shallow moved aside next to it (Plan 450 R1):
# a moved one may still be written by a container that was running on it, so it is scanned too.
_ghr_shallows() {
    local base d
    base="$(_git_history_shallow_dir "$1")" || return 1
    [[ -d "$base/.git" ]] && printf '%s\n' "$base"
    for d in "$base".moved-*; do
        [[ "$d" != *.discarded-* ]] || continue   # a discarded dir is set aside for good (R1)
        [[ -d "$d/.git" ]] && printf '%s\n' "$d"
    done
    return 0
}

# git_history_pending_summary <project> — "<count> <unknown-count>" over every shallow of the project.
git_history_pending_summary() {
    local s out rc n=0 u=0 list
    list="$(_ghr_shallows "$1")" || { echo "0 1"; return 0; }   # cannot list = unknown, never "nothing"
    while IFS= read -r s; do
        [[ -n "$s" ]] || continue
        rc=0; out="$(_ghr_scan "$1" "$s")" || rc=$?
        if [[ "$rc" -ne 0 ]]; then u=$((u + 1)); elif [[ -n "$out" ]]; then n=$((n + $(printf '%s\n' "$out" | grep -c .))); fi
    done <<< "$list"
    echo "$n $u"
}

# _git_history_lock <shallow_dir>  -> prints lock path on success, non-zero if held.
# Records the holder PID so a lock left by a killed process (which the RETURN trap
# can't release) is reclaimed on the next run instead of wedging the feature.
_git_history_lock() {
    local shallow="$1"
    mkdir -p "$shallow" 2>/dev/null || true
    local lockdir="$shallow/.reconcile.lock"
    if ! mkdir "$lockdir" 2>/dev/null; then
        local oldpid=""
        [[ -f "$lockdir/pid" ]] && oldpid="$(cat "$lockdir/pid" 2>/dev/null)"
        if [[ -n "$oldpid" ]] && ! kill -0 "$oldpid" 2>/dev/null; then
            # Holder is dead — reclaim the stale lock.
            rm -rf "$lockdir"
            mkdir "$lockdir" 2>/dev/null || {
                echo "git-history: could not reclaim stale lock ($lockdir)" >&2; return 1; }
        else
            echo "git-history: another reconcile/rebuild is in progress ($lockdir)" >&2
            echo "  (if no other run is active, remove it: rmdir '$lockdir')" >&2
            return 1
        fi
    fi
    echo "$$" > "$lockdir/pid" 2>/dev/null || true
    echo "$lockdir"
}
# Remove the lock dir (and its pid file). rm -rf because it may contain pid.
_git_history_unlock() { [[ -n "$1" ]] && rm -rf "$1" 2>/dev/null || true; }

# _git_history_is_marked_member <repo> — a member of a consolidated workspace: its own config is hidden and
# does not apply (Plan 391 R13), and the marker does not name the parent. lstat only, as at launch.
_git_history_is_marked_member() {
    local f="$1/${NYIA_MEMBER_MARKER:-.nyiakeeper-workspace-member}"
    [[ -e "$f" || -L "$f" ]]
}

# _ghr_imports <project> — every import ref not yet in the real branch it came from (Plan 450 R5), one
# "<ref>" per line: refs/nyia-shallow/<branch> and each refs/nyia-shallow-next/<branch>/<n>.
_ghr_imports() {
    local ref branch
    while IFS= read -r ref; do
        [[ -n "$ref" ]] || continue
        branch="${ref#refs/nyia-shallow/}"
        [[ "$ref" != refs/nyia-shallow-next/* ]] || { branch="${ref#refs/nyia-shallow-next/}"; branch="${branch%/*}"; }
        nyia_host_git "$1" merge-base --is-ancestor "$ref" "refs/heads/$branch" >/dev/null 2>&1 || printf '%s\n' "$ref"
    done < <(nyia_host_git "$1" for-each-ref --format='%(refname)' refs/nyia-shallow refs/nyia-shallow-next 2>/dev/null)
}

# _ghr_status_shallow <project> <shallow> <label> — one shallow's lines. Sets _GHR_OPEN=1 when something
# is pending or unknown (the caller's "none" line depends on it).
_ghr_status_shallow() {
    local out rc=0 count detail
    detail="$(mktemp)" || detail=""   # no detail file = no lines per branch; the check itself still runs
    out="$(_ghr_scan "$1" "$2" "$detail")" || rc=$?
    echo "  $3 $2"
    if [[ "$rc" -ne 0 ]]; then
        echo "  Pending: unknown (the check failed, timed out or the session is not isolated; nothing is deleted or rebuilt)"
        _GHR_OPEN=1
    elif [[ -n "$out" ]]; then
        count=$(printf '%s\n' "$out" | grep -c .)
        echo "  Pending: $count un-reconciled commit(s) in the protected session"
        [[ -z "$detail" ]] || _ghr_print_detail "$detail"
        echo "  Review:  nyia git-history reconcile"
        _GHR_OPEN=1
    elif [[ "$3" == Moved:* ]]; then
        _ghr_rm_hint "$2" "$1"
    fi
    rm -f -- "$detail"
}

# _ghr_all_in_real <dir> <real_repo> — 0 only when the check ran and nothing in <dir> is pending; anything
# unclear = 1 (no rm line).
_ghr_all_in_real() {
    local out
    [[ -n "$2" && -d "$1/.git" ]] || return 1
    out="$(_ghr_scan "$2" "$1" 2>/dev/null)" || return 1
    [[ -z "$out" ]]
}

# _ghr_rm_hint <dir> <real_repo> — the exact command the USER may run to free a set-aside dir that holds nothing
# pending. Nyia only prints it, never runs it (Plan 450 R1: nothing is deleted by Nyia). The path is quoted
# with %q: it is built from names a project controls.
_ghr_rm_hint() {
    local q
    # Only when nothing in it is pending (Plan 510 R6).
    _ghr_all_in_real "$1" "${2:-}" || return 0
    printf -v q '%q' "$1"
    printf '  Nothing pending here. If no session still uses it, you can free the space yourself: rm -rf -- %s\n' "$q" | _ghr_clean
}

# _ghr_aside_dirs <project> — every dir Nyia set aside next to the current shallow (moved by a build or a
# launch, or discarded). Never the current shallow.
_ghr_aside_dirs() {
    local base d
    base="$(_git_history_shallow_dir "$1")" || return 1
    for d in "$base".moved-* "$base".discarded-*; do
        [[ -d "$d" && ! -L "$d" ]] && printf '%s\n' "$d"
    done
    return 0
}

# _ghr_aside_report <project> — how many set-aside dirs there are and how much disk they hold; for the
# discarded ones the rm line too (when nothing is pending in them). The moved ones print theirs above.
_ghr_aside_report() {
    local d n=0 kb=0 sz out rc
    local -a disc=()
    while IFS= read -r d; do
        [[ -n "$d" ]] || continue
        n=$((n + 1))
        sz="$(du -sk -- "$d" 2>/dev/null | awk '{print $1}')"
        [[ "$sz" =~ ^[0-9]+$ ]] && kb=$((kb + sz))
        [[ "$d" == *.discarded-* ]] && disc+=("$d")
    done < <(_ghr_aside_dirs "$1")
    [[ "$n" -gt 0 ]] || return 0
    echo "  Set aside: $n dir(s), $kb KiB in total (moved by a launch or rebuild, or discarded; Nyia never deletes them)"
    for d in ${disc[@]+"${disc[@]}"}; do
        rc=0; out="$(_ghr_scan "$1" "$d")" || rc=$?
        if [[ "$rc" -ne 0 ]]; then echo "  Discarded $d: could not be checked, kept"
        elif [[ -n "$out" ]]; then echo "  Discarded $d: still holds commits that no ref of the real repository reaches, kept"
        else _ghr_rm_hint "$d" "$1"; fi
    done
}

# git_history_status <project_path>
# Reports the configured cutoff, every shallow (current and moved aside) with its pending commits, and the
# imports that are not yet in the real branch (Plan 450 R5). Read-only.
git_history_status() {
    local project="$1"
    local shallow
    shallow="$(_git_history_shallow_dir "$project")" || return 1

    local cutoff=""
    if declare -f resolve_config_value_raw >/dev/null 2>&1 && ! _git_history_is_marked_member "$project"; then
        cutoff=$(resolve_config_value_raw "NYIA_GIT_HISTORY_CUTOFF" "" "$project")
    fi

    echo "Git history cutoff status:"
    if _git_history_is_marked_member "$project"; then
        echo "  Cutoff:  set by the parent workspace (run: nyia git-history status, in the parent)"
    elif [[ -z "$cutoff" ]]; then
        echo "  Cutoff:  (not configured)"
        echo "  Set one: nyia config project git_history_cutoff=YYYY-MM-DD"
    else
        echo "  Cutoff:  $cutoff"
    fi

    local -a all=()
    mapfile -t all < <(_ghr_shallows "$project")
    local s label ref _GHR_OPEN=0
    [[ ${#all[@]} -gt 0 ]] || echo "  Shallow: (none built yet — created on next launch)"
    for s in ${all[@]+"${all[@]}"}; do
        label="Shallow:"; [[ "$s" == "$shallow" ]] || label="Moved:  "
        _ghr_status_shallow "$project" "$s" "$label"
    done
    while IFS= read -r ref; do
        [[ -n "$ref" ]] || continue
        _GHR_OPEN=1
        echo "  Pending: imported, not merged: $(nyia_show_config_text "$ref") ($(nyia_host_git "$project" rev-parse --short "$ref" 2>/dev/null)); merge it or use the command reconcile --apply printed"
    done < <(_ghr_imports "$project")
    if [[ "$_GHR_OPEN" -eq 0 && ${#all[@]} -gt 0 ]]; then
        echo "  Pending: none (no un-reconciled assistant commits)"
    fi
    _ghr_aside_report "$project"
    return 0
}

# _git_history_review <project> <shallow> <branch> <pending> [copy [label]] — review one shallow. Host git
# runs on a private copy (the one reconcile already made, else its own), never on the live shallow.
_git_history_review() {
    local project="$1" shallow="$2" pending="$4" copy="${5:-}" label="${6:-}" own=0 rc=0
    if [[ -z "$copy" ]]; then
        copy="$(mktemp -d)" || return 1
        own=1
        _ghr_run_timed _ghr_make_copy "$shallow" "$copy" >/dev/null \
            || { rm -rf -- "$copy"; echo "git-history: cannot read the protected session at $shallow safely" >&2; return 1; }
    fi
    _ghr_review_one "$project" "$label" "$copy" "$pending" || rc=$?
    [[ "$own" -eq 0 ]] || rm -rf -- "$copy"
    return "$rc"
}

# _ghr_review_one <project> <label> <copy>  — list the copy's pending commits and the diff, control
# characters stripped from every line (R3).
_ghr_review_one() {
    local project="$1" label="$2" copy="$3" pending="$4" branch real_tip
    local -x GIT_NO_REPLACE_OBJECTS=1
    branch="$(nyia_host_git "$copy" rev-parse --abbrev-ref HEAD 2>/dev/null)" || branch="HEAD"
    echo "Pending commits in the protected session $label (branch: $(nyia_show_config_text "$branch")):"
    # --no-walk: list ONLY the pending SHAs, not their ancestors (which include the
    # real tip). $pending stays unquoted so each SHA is a separate rev.
    nyia_host_git "$copy" log --oneline --no-decorate --no-walk $pending 2>/dev/null | _ghr_clean | sed 's/^/  /'
    echo ""
    real_tip=$(nyia_host_git "$project" rev-parse --verify -q "refs/heads/$branch" 2>/dev/null)
    if [[ -n "$real_tip" ]]; then
        echo "Diff vs real $(nyia_show_config_text "$branch") ($real_tip):"
        # A changed submodule pointer must show (the wrapper hides submodules by default). `dirty` compares
        # commits only, so git never enters the nested repository (Plan 499 R5).
        { nyia_host_git "$copy" diff --submodule=short --ignore-submodules=dirty "${real_tip}..HEAD" 2>/dev/null | _ghr_clean; [[ "${PIPESTATUS[0]}" -eq 0 ]]; } \
            || echo "  (real tip not in shallow — history diverged on the host)"
    fi
    echo ""
}

# _ghr_ref_conflict <project> <newref> — prints an existing ref that git would refuse next to <newref>
# (one is a path prefix of the other: branch "topic" and "topic/1"). 0 = there is one.
_ghr_ref_conflict() {
    local ref
    while IFS= read -r ref; do
        [[ -n "$ref" ]] || continue
        if [[ "$2" == "$ref/"* || "$ref" == "$2/"* ]]; then printf '%s\n' "$ref"; return 0; fi
    done < <(nyia_host_git "$1" for-each-ref --format='%(refname)' refs/nyia-shallow refs/nyia-shallow-next 2>/dev/null)
    return 1
}

# _ghr_import_target <project> <branch> <new_sha> — prints "<ref> <old sha or empty>" naming where the
# import goes (Q3 + its namespace amendment): refs/nyia-shallow/<branch> when absent or already merged
# (replaced, with the old value as the expected one), else the next free refs/nyia-shallow-next/<branch>/<n>.
_ghr_import_target() {
    local p="$1" b="$2" base cur n
    base="refs/nyia-shallow/$b"
    cur="$(nyia_host_git "$p" rev-parse --verify -q "$base" 2>/dev/null)" || cur=""
    if [[ -z "$cur" ]] || nyia_host_git "$p" merge-base --is-ancestor "$cur" "refs/heads/$b" >/dev/null 2>&1; then
        printf '%s %s\n' "$base" "$cur"
        return 0
    fi
    n=1
    while nyia_host_git "$p" rev-parse --verify -q "refs/nyia-shallow-next/$b/$n" >/dev/null 2>&1; do n=$((n + 1)); done
    printf 'refs/nyia-shallow-next/%s/%s \n' "$b" "$n"
}

# _ghr_next_step <project> <branch> <ref> <sha> — what to do with the import. The command pins the
# import commit it was checked against (R5-MF4: not the ref name, which can move) and rechecks when it
# RUNS: nothing staged, on <branch>, HEAD an ancestor of the import; only then git reset --mixed.
# Known limit: a second git process that stages between the recheck and the reset is not protected.
_ghr_next_step() {
    local p="$1" b="$2" ref="$3" sha="$4" qp qb
    printf -v qp '%q' "$p"; printf -v qb '%q' "$b"
    echo "Your working tree and HEAD were not touched. To move the branch onto the import (it rechecks first, then runs nothing unless it is safe):"
    {
        printf '  cd %s && if git diff --cached --quiet && [ "$(git symbolic-ref --short -q HEAD)" = %s ] && git merge-base --is-ancestor HEAD %s; then git reset --mixed %s; else echo "not run: commit or stash your work, then run this command again"; fi\n' "$qp" "$qb" "$sha" "$sha"
    } | _ghr_clean
    echo "Or integrate it your way:"
    # SC-R4: the ref name is box-written and git allows $ ( ) ; & in it, so it is shell-quoted (${@Q} writes
    # control characters as $'\..' escapes, never raw); _ghr_clean strips anything left over.
    local qr="${ref@Q}"
    printf '  git merge %s\n' "$qr" | _ghr_clean
    echo "  git cherry-pick <sha>   # individual commits"
}

# _ghr_by_hand <project> <shallow> <detail file> — Plan 510 R5a: what the apply did not import, each with the
# command that brings it over into a new branch nyia-kept/... (a ref must reach it to count as imported).
# Names and paths are box- or project-controlled: %q for the shell. GIT_NO_LAZY_FETCH: the folder is
# box-written; its upload-pack must not fetch a missing object with a program its config names.
_ghr_by_hand() {
    local kind name n sha qp qd qn head=0 new what
    printf -v qp '%q' "$1"; printf -v qd '%q' "$2/.git"
    while IFS=$'\t' read -r kind name n sha; do
        case "$kind" in
            branch) what="branch $(nyia_show_config_text "$name") ($n commit(s))"; new="nyia-kept/$name-${sha:0:12}" ;;
            detached) what="detached HEAD ($n commit(s))"; new="nyia-kept/detached-${sha:0:12}" ;;
            other) what="$(nyia_show_config_text "$name") ($n commit(s))"; new="nyia-kept/ref-${sha:0:12}" ;;
            stash) what="stash entry ${sha:0:12}"; new="nyia-kept/stash-${sha:0:12}" ;;
            *) continue ;;
        esac
        [[ "$head" -eq 1 ]] || { echo ""; echo "Not imported, still pending. To bring each one over by hand:"; head=1; }
        printf -v qn '%q' "$new"
        echo "  $what"
        printf '    GIT_NO_LAZY_FETCH=1 git -C %s fetch --no-tags %s %s && git -C %s branch %s %s\n' \
            "$qp" "$qd" "$sha" "$qp" "$qn" "$sha" | _ghr_clean
        [[ "$kind" != stash ]] || printf '    then, to take the stashed changes: git -C %s stash apply %s\n' "$qp" "$sha" | _ghr_clean
    done < "$3"
}

# _ghr_apply_one <project> <copy> <label> — import the copy's HEAD. 0 = imported, 1 = failed (said why).
_ghr_apply_one() {
    local p="$1" copy="$2" label="$3" branch new target old ref conflict
    local -x GIT_NO_REPLACE_OBJECTS=1
    branch="$(nyia_host_git "$copy" rev-parse --abbrev-ref HEAD 2>/dev/null)" || { echo "git-history: cannot resolve shallow branch" >&2; return 1; }
    new="$(nyia_host_git "$copy" rev-parse --verify -q HEAD 2>/dev/null)" || { echo "git-history: the protected session has no commit" >&2; return 1; }
    target="$(_ghr_import_target "$p" "$branch" "$new")"
    ref="${target%% *}"; old="${target#* }"
    if conflict="$(_ghr_ref_conflict "$p" "$ref")"; then
        echo "git-history: cannot import into $(nyia_show_config_text "$ref"): it clashes with the existing $(nyia_show_config_text "$conflict") (a ref cannot be both a name and a folder). Both imports stay; rename or delete the old ref yourself, then run this again." >&2
        return 1
    fi
    # Objects first (no FETCH_HEAD: the user's own fetches are not disturbed), then ONE atomic ref write:
    # create-only (zero old value) for a new ref, the expected old value for a replacement. A failed
    # update is reported, never retried blindly (another apply may have taken the number).
    # git's own stderr is kept (R4: never hidden), stripped of control bytes, and printed under our message.
    local err
    if ! err="$(nyia_host_git "$p" fetch --quiet --no-tags --no-write-fetch-head "$copy/.git" HEAD 2>&1 >/dev/null)"; then
        echo "git-history: import failed (could not fetch the objects of $label)" >&2
        [[ -z "$err" ]] || printf '%s\n' "$err" | _ghr_clean | sed 's/^/  git: /' >&2
        return 1
    fi
    if ! err="$(nyia_host_git "$p" update-ref "$ref" "$new" "$old" 2>&1 >/dev/null)"; then
        echo "git-history: import failed: $(nyia_show_config_text "$ref") changed or exists (run the apply again)" >&2
        [[ -z "$err" ]] || printf '%s\n' "$err" | _ghr_clean | sed 's/^/  git: /' >&2
        return 1
    fi
    echo "Imported the protected session into $(nyia_show_config_text "$ref") (real branches untouched)."
    echo ""
    _ghr_next_step "$p" "$branch" "$ref" "$new"
}

# git_history_reconcile <project_path> <mode>   mode: review|apply|discard
# Default (review) is READ-ONLY. apply imports under refs/nyia-shallow/<branch> (or the -next namespace);
# discard moves the shallows aside (never deletes). Every shallow of the project is covered: the current
# one and those moved aside (Plan 450 R1). Host git runs on a private copy (R8).
git_history_reconcile() {
    local project="$1"
    local mode="${2:-review}"
    local -a all=()
    local s rc=0 shallow
    shallow="$(_git_history_shallow_dir "$project")" || return 1
    mapfile -t all < <(_ghr_shallows "$project")
    if [[ ${#all[@]} -eq 0 ]]; then
        echo "git-history: nothing to reconcile (no protected shallow at $shallow)" >&2
        return 0
    fi
    case "$mode" in
        review|apply) ;;
        discard) _git_history_discard "$project" "${all[@]}"; return $? ;;
        *) echo "git-history: unknown reconcile mode: $mode" >&2; return 1 ;;
    esac
    local any=0
    for s in "${all[@]}"; do
        _ghr_reconcile_one "$project" "$s" "$mode" "$shallow" || rc=1
        [[ "${_GHR_FOUND:-0}" -eq 1 ]] && any=1
    done
    if [[ "$any" -eq 0 && "$rc" -eq 0 ]]; then
        [[ "$mode" == review ]] && echo "No pending commits — the protected session matches the real repo." \
            || echo "No pending commits to apply."
    fi
    return "$rc"
}

# _ghr_reconcile_one <project> <shallow> <mode> <current shallow> — one shallow; sets _GHR_FOUND=1 when it
# had pending commits.
_ghr_reconcile_one() {
    local project="$1" s="$2" mode="$3" current="$4" copy rc=0 pending label=""
    local -x GIT_NO_REPLACE_OBJECTS=1
    _GHR_FOUND=0
    [[ "$s" == "$current" ]] || label="(moved aside: $s)"
    copy="$(mktemp -d)" || return 1
    if ! _ghr_run_timed _ghr_make_copy "$s" "$copy" >/dev/null; then
        echo "git-history: cannot read the protected session at $s safely (a special file or link in it, a pointer out of it, or a timeout); it was left as it is." >&2
        rm -rf -- "$copy"; return 1
    fi
    local branch
    branch="$(nyia_host_git "$copy" rev-parse --abbrev-ref HEAD 2>/dev/null)" || {
        # The wrapper ran in a subshell, so its reason is gone: ask again, here. Empty = git's own failure.
        nyia_host_git_inspect "$copy" >/dev/null 2>&1 || true
        echo "git-history: cannot resolve shallow branch${NYIA_HG_REASON:+: $NYIA_HG_REASON}" >&2
        rm -rf -- "$copy"; return 1; }
    local detail="$copy/pending-detail"
    pending="$(_ghr_pending_in_copy "$project" "$copy" "$detail")" || {
        _ghr_unknown "$s"; rm -rf -- "$copy"; return 1; }
    if [[ -n "$pending" ]]; then
        _GHR_FOUND=1
        if [[ "$mode" == review ]]; then
            _git_history_review "$project" "$s" "$branch" "$pending" "$copy" "$label"
            echo "Where they are:"
            _ghr_print_detail "$detail"
            echo "To import the current branch (non-destructive):  nyia git-history reconcile --apply"
            echo "To set them aside:            nyia git-history reconcile --discard   (kept on disk, never deleted)"
        else
            local lock
            lock="$(_git_history_lock "$s")" || { rm -rf -- "$copy"; return 1; }
            # Only the current branch is imported; a detached HEAD is not one (R5a).
            if grep -qF -- "branch"$'\t'"$branch"$'\t' "$detail"; then
                _ghr_apply_one "$project" "$copy" "$s" || rc=1
            else
                echo "Nothing to import from the current branch of the protected session $s."
            fi
            # Asked again after the import: what a ref now reaches is no longer pending.
            if pending="$(_ghr_pending_in_copy "$project" "$copy" "$detail")"; then
                _ghr_by_hand "$project" "$s" "$detail"
            else
                _ghr_unknown "$s"; rc=1
            fi
            _git_history_unlock "$lock"
        fi
    fi
    rm -rf -- "$copy"
    return "$rc"
}

_ghr_unknown() {   # <shallow>
    echo "git-history: could not check the protected session at $1 for pending commits (unknown, not none); it was left as it is." >&2
}

# Discard = move every shallow aside under a name the scans skip. Plan 450 R1: Nyia never deletes one, so
# this is the owner's way to say "not these": the dirs stay for the owner to remove. Real repo untouched.
_git_history_discard() {
    local project="$1" s moved
    shift
    declare -f _ghc_move_aside >/dev/null 2>&1 || source "$(_ghr_lib_dir)/git-history-cutoff.sh" 2>/dev/null
    local base; base="$(_git_history_shallow_dir "$project")" || return 1
    for s in "$@"; do
        moved="$(_ghc_move_aside "$s" discarded "$base")" || { echo "git-history: could not set $s aside" >&2; return 1; }
        echo "Set aside: $moved (kept; Nyia never deletes it — remove it yourself when you no longer need it)."
    done
    echo "The protected session is set aside. The real repository was not modified."
}

# git_history_rebuild <project_path> [workspace_root]
# Refresh the shallow ONLY when nothing is pending and the check could tell (Plan 450 R8: unknown = no
# rebuild). The old shallow is moved aside by the build, never deleted (R1), under the same per-shallow
# lock as a launch (R5-MF1). With a workspace root, the cutoff is scoped as the mounts scope it.
# The build below skips the R9 gate on purpose: the next launch gates before any mount, so a weaker shallow is never mounted unasked.
git_history_rebuild() {
    local project="$1" ws_root="${2:-}"
    if [[ -z "$ws_root" ]] && _git_history_is_marked_member "$project"; then
        echo "git-history: this repository is a member of a consolidated workspace; run the rebuild in the parent project." >&2
        return 1
    fi
    local shallow
    shallow="$(_git_history_shallow_dir "$project")" || return 1
    declare -f build_protected_shallow_git >/dev/null 2>&1 \
        || source "$(_ghr_lib_dir)/git-history-cutoff.sh" 2>/dev/null || true

    nyia_gh_lock_acquire "$shallow" || { echo "git-history: another launch or rebuild holds the lock for this project; try again." >&2; return 1; }
    local pending rc=0
    pending="$(_ghr_scan "$project" "$shallow")" || rc=$?
    if [[ "$rc" -ne 0 ]]; then
        nyia_gh_lock_release
        echo "git-history: refusing to rebuild — the pending check could not run (failed, timed out or not isolated). Nothing was changed." >&2
        return 1
    fi
    if [[ -n "$pending" ]]; then
        nyia_gh_lock_release
        echo "git-history: refusing to rebuild — un-reconciled commits are pending." >&2
        echo "Run 'nyia git-history reconcile' (review/apply/discard) first." >&2
        return 1
    fi
    local cutoff=""
    if [[ -n "$ws_root" ]]; then
        cutoff="$(_git_history_ws_cutoff "$ws_root" "$project")"
    elif declare -f resolve_config_value_raw >/dev/null 2>&1; then
        cutoff=$(resolve_config_value_raw "NYIA_GIT_HISTORY_CUTOFF" "" "$project")
    fi
    if [[ -z "$cutoff" ]]; then
        echo "git-history: no cutoff configured; nothing to rebuild." >&2
        echo "Set one: nyia config project git_history_cutoff=YYYY-MM-DD" >&2
        nyia_gh_lock_release
        return 1
    fi

    if declare -f build_protected_shallow_git >/dev/null 2>&1 \
            && build_protected_shallow_git "$project" "$cutoff" "$shallow"; then
        nyia_gh_lock_release
        echo "Rebuilt the protected shallow (cutoff: $cutoff). The old one was moved aside, not deleted."
        return 0
    fi
    nyia_gh_lock_release
    echo "git-history: rebuild failed." >&2
    return 1
}

# === WORKSPACE (multi-repo) SUPPORT (Plan 278c) ===
# The cutoff feature is per-repo: each member repo has its own history, its own
# cutoff config, and its own protected shallow. These helpers iterate the workspace
# members and aggregate/route the single-repo operations above.

# workspace_git_repos <workspace_root>
# Prints one TAB-separated line per cutoff-candidate repo: "<repo_path>\t<rw|ro>".
# The ROOT is included (mode rw) IFF it is itself a git repo (it is NOT listed in
# workspace.conf). Member repos come from parse_workspace_repos(); only those that
# are git repos are emitted (RO non-git dirs have no .git and no history to protect).
workspace_git_repos() {
    local root="$1"
    if [[ -d "$root/.git" ]]; then
        printf '%s\trw\n' "$root"
    fi
    declare -f parse_workspace_repos >/dev/null 2>&1 || return 0

    local -a _repos=() _modes=()
    mapfile -t _repos < <(parse_workspace_repos "$root")
    if declare -f parse_workspace_modes >/dev/null 2>&1; then
        mapfile -t _modes < <(parse_workspace_modes "$root")
    fi
    local i
    for i in "${!_repos[@]}"; do
        local rp="${_repos[$i]}"
        [[ -z "$rp" || ! -d "$rp/.git" ]] && continue
        printf '%s\t%s\n' "$rp" "${_modes[$i]:-ro}"
    done
}

# _git_history_ws_cutoff <workspace_root> <repo> — the setting that applies to this repo, scoped as the
# mounts scope it (Plan 391 R13, apply_git_history_cutoff_mounts_workspace): the root's when consolidated.
_git_history_ws_cutoff() {
    declare -f resolve_config_value_raw >/dev/null 2>&1 || return 0
    local scope="$2"
    [[ "${NYIA_WS_CONSOLIDATED:-}" != true ]] || scope="$1"
    resolve_config_value_raw "NYIA_GIT_HISTORY_CUTOFF" "" "$scope"
}

# git_history_workspace_status <workspace_root> — per-repo aggregated table.
git_history_workspace_status() {
    local root="$1" NYIA_WS_CONSOLIDATED=false
    # This command does not go through the launch gate. local: the caller's value stays as it was.
    declare -f nyia_ws_load_consolidated >/dev/null 2>&1 && nyia_ws_load_consolidated "$root"
    echo "Git history cutoff — workspace status:"
    local repo mode
    while IFS=$'\t' read -r repo mode; do
        [[ -z "$repo" ]] && continue
        local cutoff="none" protected="no" c
        c="$(_git_history_ws_cutoff "$root" "$repo")"
        [[ -n "$c" ]] && cutoff="$c"
        local shallow
        shallow="$(_git_history_shallow_dir "$repo")" || shallow="/nonexistent"
        [[ -d "$shallow/.git" ]] && protected="yes"
        # Plan 450 R1/R5/R8: the current shallow AND the moved ones, an unknown check apart from none, and
        # the imports not yet merged: the same three numbers git-history status gives for one project.
        local summary pending_count unknown_count imports
        summary="$(git_history_pending_summary "$repo")" || summary="0 1"
        pending_count="${summary%% *}"; unknown_count="${summary##* }"
        imports="$(_ghr_imports "$repo" | grep -c .)" || imports=0
        printf '  %-24s mode=%-2s cutoff=%-12s protected=%-3s pending=%s unknown=%s imported-not-merged=%s\n' \
            "$(basename "$repo")" "$mode" "$cutoff" "$protected" "$pending_count" "$unknown_count" "$imports"
    done < <(workspace_git_repos "$root")
}

# git_history_workspace_reconcile <workspace_root> <mode> [selector_path]
# Iterates RW repos (RO repos take no AI commits, nothing to reconcile). An optional
# selector restricts to one repo path. Per-repo review is the default mode.
git_history_workspace_reconcile() {
    local root="$1" mode="${2:-review}" selector="${3:-}"
    local repo wmode found=0 failed=0
    while IFS=$'\t' read -r repo wmode; do
        [[ -z "$repo" ]] && continue
        [[ "$wmode" != "rw" ]] && continue
        [[ -n "$selector" && "$repo" != "$selector" ]] && continue
        found=1
        echo "=== $repo ==="
        # Plan 450 R7: one repo's failure must not hide behind the next one's success.
        git_history_reconcile "$repo" "$mode" || { echo "git-history: reconcile failed for $repo" >&2; failed=1; }
        echo ""
    done < <(workspace_git_repos "$root")
    if [[ "$found" -eq 0 ]]; then
        echo "git-history: no matching RW workspace repo to reconcile." >&2
        return 1
    fi
    return "$failed"
}

# git_history_workspace_rebuild <workspace_root> [selector_path] — per-repo rebuild.
git_history_workspace_rebuild() {
    local root="$1" selector="${2:-}" NYIA_WS_CONSOLIDATED=false
    # Same as the status above: this command does not go through the launch gate.
    declare -f nyia_ws_load_consolidated >/dev/null 2>&1 && nyia_ws_load_consolidated "$root"
    local repo wmode
    while IFS=$'\t' read -r repo wmode; do
        [[ -z "$repo" || "$wmode" != "rw" ]] && continue
        [[ -n "$selector" && "$repo" != "$selector" ]] && continue
        echo "=== $repo ==="
        git_history_rebuild "$repo" "$root" || true   # per-repo; one failure does not abort others
    done < <(workspace_git_repos "$root")
}

# _git_history_is_workspace <path> — true if the path is a workspace root.
# Plan 376: the file always exists, and a planted conf must not widen what this reports or rebuilds.
_git_history_is_workspace() {
    declare -f nyia_workspace_trusted >/dev/null 2>&1 \
        || source "$(dirname "${BASH_SOURCE[0]}")/workspace.sh" 2>/dev/null || return 1
    nyia_workspace_trusted "$1"
}

# nyia_git_history_command <project_path> <args...>
# Dispatcher entry: status | reconcile [--apply|--discard] [--repo P] | rebuild.
# Auto-detects workspace mode (an approved workspace.conf) and aggregates per-repo.
nyia_git_history_command() {
    local project="$1"; shift
    local action="${1:-status}"; shift 2>/dev/null || true
    local is_ws="false"
    _git_history_is_workspace "$project" && is_ws="true"

    case "$action" in
        status)
            if [[ "$is_ws" == "true" ]]; then git_history_workspace_status "$project"
            else git_history_status "$project"; fi
            ;;
        reconcile)
            local mode="review" selector=""
            while [[ $# -gt 0 ]]; do
                case "$1" in
                    --apply) mode="apply" ;;
                    --discard) mode="discard" ;;
                    --repo) shift; selector="$1" ;;
                    *) echo "git-history: unknown reconcile flag: $1" >&2; return 1 ;;
                esac
                shift
            done
            if [[ "$is_ws" == "true" ]]; then
                git_history_workspace_reconcile "$project" "$mode" "$selector"
            else
                git_history_reconcile "$project" "$mode"
            fi
            ;;
        rebuild)
            local selector=""
            [[ "${1:-}" == "--repo" ]] && { shift; selector="$1"; }
            if [[ "$is_ws" == "true" ]]; then git_history_workspace_rebuild "$project" "$selector"
            else git_history_rebuild "$project"; fi
            ;;
        help|--help|-h)
            echo "Usage: nyia git-history <status|reconcile|rebuild>"
            echo "  status                    Show cutoff, shallow, and pending commits"
            echo "  reconcile                 Review pending commits (read-only, default)"
            echo "  reconcile --apply         Import pending commits into refs/nyia-shallow/<branch>"
            echo "  reconcile --discard       Drop the protected session (real repo untouched)"
            echo "  rebuild                   Rebuild the shallow (only when nothing pending)"
            echo ""
            echo "In a workspace, status aggregates all member repos and reconcile/rebuild"
            echo "iterate the RW repos; restrict with: reconcile --repo <path>"
            ;;
        *) echo "git-history: unknown action: $action" >&2; return 1 ;;
    esac
}
