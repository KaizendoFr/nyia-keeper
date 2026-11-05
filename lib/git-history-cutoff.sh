#!/usr/bin/env bash
# SPDX-License-Identifier: AGPL-3.0-or-later OR Proprietary
#
# Git history cutoff (Plan 278a) — build a history-truncated, object-isolated
# shallow `.git` so the assistant container can use recent history but cannot
# read pre-cutoff commits (where un-rotated secrets may live). The mount that
# layers this over the project `.git` is the launch path's job; this library is
# the security-critical build + verification, fully testable with real git.
#
# Load guard.
# Plan 375: all host git goes through nyia_host_git (a sibling in both layouts).
declare -f nyia_host_git >/dev/null 2>&1 || source "$(dirname "${BASH_SOURCE[0]}")/host-git.sh" 2>/dev/null || true

if [[ -n "${_NYIA_GIT_HISTORY_CUTOFF_LOADED:-}" ]]; then
    return 0 2>/dev/null || true
fi
_NYIA_GIT_HISTORY_CUTOFF_LOADED=1

# build_protected_shallow_git <repo_path> <cutoff> <dest_dir> [tag_sha]
# Builds an object-isolated shallow clone of <repo_path>'s current branch since
# <cutoff> (date YYYY-MM-DD or tag) into <dest_dir>. FAIL-CLOSED: returns non-zero
# and removes <dest_dir> on any error or failed isolation check — callers MUST NOT
# fall back to the full `.git`.
# [tag_sha] (Plan 388): the commit the tag named when the launch checked (and the host approved) it. A
# container can move a tag, and `--shallow-exclude` takes a ref name only (git refuses a sha: "ambiguous
# deepen-not"), so the clone is then verified to hold no commit that <tag_sha> reaches; a tag moved in
# between fails the launch instead of exposing more history.
build_protected_shallow_git() {
    local repo_path="$1"
    local cutoff="$2"
    local dest="$3"
    local tag_sha="${4:-}"

    if [[ -z "$repo_path" || -z "$cutoff" || -z "$dest" ]]; then
        echo "build_protected_shallow_git: repo_path, cutoff and dest are required" >&2
        return 1
    fi
    # A `.git` directory (not a gitfile/submodule — unsupported in v1).
    if [[ ! -d "$repo_path/.git" ]]; then
        echo "build_protected_shallow_git: not a standard git repo (no .git dir): $repo_path" >&2
        return 1
    fi

    local branch
    branch=$(nyia_host_git "$repo_path" rev-parse --abbrev-ref HEAD 2>/dev/null) || {
        echo "build_protected_shallow_git: cannot resolve current branch" >&2
        return 1
    }

    # Date -> --shallow-since; anything else (a tag/ref) -> --shallow-exclude. Plan 388 review MF1: git
    # misreads an out-of-range date (9999-12-31, 2999-99-99) and keeps the WHOLE history: refuse it.
    local shallow_arg
    if [[ "$cutoff" =~ ^[0-9]{4}-[0-9]{2}-[0-9]{2}$ ]] \
        && ! _ghc_valid_date "$cutoff"; then
        echo "build_protected_shallow_git: '$cutoff' is not a date between 1970 and 2099; refusing" >&2
        return 1
    fi
    if [[ "$cutoff" =~ ^[0-9]{4}-[0-9]{2}-[0-9]{2}$ ]]; then
        shallow_arg="--shallow-since=$cutoff"
    else
        shallow_arg="--shallow-exclude=$cutoff"
    fi

    local abs_repo
    abs_repo="$(cd "$repo_path" && pwd)" || return 1
    _ghc_need_safe_writer || return 1

    # Plan 373 FINAL round 2: <dest> used to be .nyiakeeper/git-shallow, where a link planted
    # after the `rm` made `git clone` fill a host dir (VERIFIED). The launcher now passes a dir in
    # the host-private run dir (round 3); the clone is still built and verified in a temp dir and
    # copied in with the pinned no-follow writers, which refuse a link at any component.
    rm -rf -- "$dest"
    local tmp rc=0
    tmp="$(mktemp -d)" || { echo "build_protected_shallow_git: no temp dir" >&2; return 1; }
    _ghc_clone_isolated "$abs_repo" "$shallow_arg" "$branch" "$tmp/clone" \
        && { [[ -z "$tag_sha" ]] || _ghc_verify_tag_commit "$abs_repo" "$branch" "$tag_sha" "$tmp/clone"; } \
        && _ghc_place_shallow "$tmp" "$dest" || rc=1
    rm -rf -- "$tmp"
    return "$rc"
}

# _ghc_valid_date <v> — a calendar-shaped date git reads correctly (LC_ALL=C: byte classes).
_ghc_valid_date() {
    local -x LC_ALL=C
    [[ "$1" =~ ^(19[7-9][0-9]|20[0-9][0-9])-(0[1-9]|1[0-2])-(0[1-9]|[12][0-9]|3[01])$ ]]
}

# _ghc_verify_tag_commit <repo> <branch> <sha> <clone> — 0 when every commit of the clone is one that
# <sha> does not reach (what --shallow-exclude=<sha> would give). 1 = the tag moved since it was checked.
_ghc_verify_tag_commit() {
    local -x LC_ALL=C
    local want got extra
    want="$(nyia_host_git "$1" rev-list "$2" "^$3" -- 2>/dev/null)" || { echo "build_protected_shallow_git: cannot list the history after $3" >&2; return 1; }
    got="$(nyia_host_git "$4" rev-list HEAD -- 2>/dev/null)" || { echo "build_protected_shallow_git: cannot list the shallow history" >&2; return 1; }
    extra="$(comm -23 <(printf '%s\n' "$got" | sort) <(printf '%s\n' "$want" | sort))"
    [[ -z "$extra" ]] && return 0
    echo "build_protected_shallow_git: the cutoff tag no longer names commit $3 (it moved during the launch); refusing" >&2
    return 1
}

# _ghc_need_safe_writer — the no-follow writers (lib/exclusions-cache-utils.sh, a sibling in
# both layouts). Missing = no shallow = the caller refuses the launch (fail closed).
_ghc_need_safe_writer() {
    declare -f nyia_copy_tree_under >/dev/null 2>&1 && return 0
    # shellcheck source=/dev/null  # sibling library, resolved at run time
    source "$(dirname "${BASH_SOURCE[0]}")/exclusions-cache-utils.sh" 2>/dev/null \
        && declare -f nyia_copy_tree_under >/dev/null 2>&1 && return 0
    echo "build_protected_shallow_git: safe-writer library missing; refusing" >&2
    return 1
}

# _ghc_clone_isolated <abs_repo> <shallow_arg> <branch> <out> — the shallow clone, its remotes
# stripped and its isolation verified, in <out> (host-private).
_ghc_clone_isolated() {
    # file:// + --no-local is LOAD-BEARING: a plain/local clone hardlinks or sets
    # objects/info/alternates back to the real store, re-exposing every object.
    if ! nyia_host_git --no-repo clone --quiet --no-local "$2" --branch "$3" "file://$1" "$4" 2>/dev/null; then
        echo "build_protected_shallow_git: shallow clone failed (${2#--shallow-*=})" >&2
        return 1
    fi
    # Strip the origin remote (and any file:// remotes) so `git fetch --unshallow`
    # / --deepen cannot recover pre-cutoff objects (review H1).
    local r
    for r in $(nyia_host_git "$4" remote 2>/dev/null); do
        nyia_host_git "$4" remote remove "$r" 2>/dev/null || true
    done
    verify_protected_shallow_git "$4" && return 0
    echo "build_protected_shallow_git: isolation verification failed; refusing." >&2
    return 1
}

# _ghc_place_shallow <tmp> <dest> — copy <tmp>/clone to <dest> through the no-follow writers
# (root = the project when <dest> is under .nyiakeeper/, else its parent), then verify the
# placed copy. Any refusal removes <dest> (rm never follows a link) and fails.
# Docker resolves "<dest>/.git" again at `docker run` and follows a link, so <dest> must be in
# the host-private run dir (nyia_git_shallow_dir), and the launcher re-checks it right before
# `docker run` (nyia_recheck_mount_sources, Plan 373 R3-MF1).
_ghc_place_shallow() {
    local dest="${2%/}" root rel
    case "$dest" in
        */.nyiakeeper/*) root="${dest%%/.nyiakeeper/*}"; rel=".nyiakeeper/${dest#*/.nyiakeeper/}" ;;
        */*)             root="${dest%/*}"; rel="${dest##*/}" ;;
        *)               root="."; rel="$dest" ;;
    esac
    if nyia_copy_tree_under "$1" clone "${root:-/}" "$rel" 0 && verify_protected_shallow_git "$dest"; then
        return 0
    fi
    echo "build_protected_shallow_git: could not place the shallow at $dest safely; refusing." >&2
    rm -rf -- "$dest"
    return 1
}

# verify_protected_shallow_git <dest_dir>
# Asserts the built shallow is object-isolated: no alternates, no remotes, it IS
# shallow, and unshallow/deepen cannot recover objects. Returns non-zero if any
# check fails (used both at build time and as a live mount assertion).
verify_protected_shallow_git() {
    local dest="$1"
    local gitdir="$dest/.git"
    [[ -d "$gitdir" ]] || { echo "verify: no .git at $dest" >&2; return 1; }

    # 1. No alternates linking back to the real object store.
    if [[ -e "$gitdir/objects/info/alternates" ]]; then
        echo "verify: objects/info/alternates present (NOT isolated)" >&2
        return 1
    fi
    # 2. It must actually be shallow.
    if [[ ! -f "$gitdir/shallow" ]]; then
        echo "verify: not a shallow clone (.git/shallow missing)" >&2
        return 1
    fi
    # 3. No remotes. This is THE guarantee: with no remote configured, git
    #    fetch --unshallow/--deepen has no source and recovers nothing (it
    #    exits 0 as a harmless no-op — verified — but pulls back zero objects).
    if [[ -n "$(nyia_host_git "$dest" remote 2>/dev/null)" ]]; then
        echo "verify: a remote remains (unshallow could recover objects)" >&2
        return 1
    fi
    return 0
}

# _ghc_copy_index_safely <src> <dst> — binary-safe copy through the no-follow writer.
# Never fails the launch (the index copy was always best effort).
_ghc_copy_index_safely() {
    declare -f nyia_copy_control_file >/dev/null 2>&1 \
        || source "$(dirname "${BASH_SOURCE[0]}")/exclusions-cache-utils.sh" 2>/dev/null \
        || return 0
    nyia_copy_control_file "$1" "$2" 2>/dev/null || true
    return 0
}

# prepare_git_history_cutoff_mount <project_path> <container_path> <cutoff> <dest> [tag_sha]
# When <cutoff> is set, builds the protected shallow at <dest>, copies the real
# index (so uncommitted changes show), and prints the docker volume SPEC to layer
# the shallow `.git` over the container's `<container_path>/.git`. The caller does:
#     spec=$(prepare_git_history_cutoff_mount ...) || refuse-launch  # FAIL CLOSED
#     [[ -n "$spec" ]] && VOLUME_ARGS+=(-v "$spec")
# Empty cutoff => prints nothing, returns 0 (feature off). Build failure => non-zero.
prepare_git_history_cutoff_mount() {
    local project_path="$1"
    local container_path="$2"
    local cutoff="$3"
    local dest="$4"
    local tag_sha="${5:-}"   # Plan 388: the commit a tag cutoff was checked at

    [[ -z "$cutoff" ]] && return 0  # feature off — full history, today's behavior

    if ! build_protected_shallow_git "$project_path" "$cutoff" "$dest" "$tag_sha"; then
        return 1  # fail-closed: caller must refuse to launch with the full .git
    fi

    # Copy the real index so the working tree's uncommitted changes are tracked.
    # Plan 373 R0: best effort, but never through a symlink at either end: a planted
    # source link would copy a host file into the container-visible shallow, and a
    # destination link would overwrite a host file.
    if [[ -f "$project_path/.git/index" ]]; then
        _ghc_copy_index_safely "$project_path/.git/index" "$dest/.git/index"
    fi

    printf '%s\n' "$dest/.git:$container_path/.git:rw"
    return 0
}
