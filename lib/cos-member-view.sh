#!/usr/bin/env bash
# SPDX-License-Identifier: AGPL-3.0-or-later OR Proprietary
# Copyright (c) 2024 Nyia Keeper Contributors

# Plan 496: a read-only COPY of a closed set of a read-only workspace member's Nyia files, for the
# chief-of-staff role only. Sourced by lib/workspace.sh (a sibling).
#
# WHY a copy: the member's .nyiakeeper folder stays hidden for every role (mount-exclusions.sh is not
# touched). The host reads the real files at launch, with the no-follow readers, into a private staging
# folder, and mounts that folder read-only at /nyia/members/<id>. Nothing of the member is opened in place.
#
# The closed set: todo.md, <assistant>/context.md, and plans/<plan>/plan.md of at most 20 open plans.
# The plan names come from the member's todo.md (the helper does the same); the host lists no directory.
# Rules: a failed FILE is left out and the member is still served; a failed member ROOT (the folder is a
# link or not a folder, no staging folder) gets no copy. Everything is staged first and mounted after.

_NYIA_COS_VIEW_DIR=""        # the newest private staging folder ("" = none)
_NYIA_COS_VIEW_DIRS=()       # every staging folder this process made: a second build (a reviewer peer) never removes the first
_NYIA_COS_USED=0             # bytes staged for the member being copied
_NYIA_COS_COPIED=0           # files staged for the member being copied
NYIA_COS_FILE_CAP=262144     # 256 KiB per file
NYIA_COS_TOTAL_CAP=1048576   # 1 MiB per member
NYIA_COS_MAX_PLANS=20
NYIA_COS_ASSISTANTS="claude codex opencode opencodev2 vibe"   # bin/common-functions.sh NYIA_KNOWN_ASSISTANTS

# nyia_cos_view_cleanup — remove every staging folder. Idempotent; called next to the session-end check in
# the launch's exit handlers (bin/common-functions.sh), never at the start of a build.
nyia_cos_view_cleanup() {
    local d
    for d in ${_NYIA_COS_VIEW_DIRS[@]+"${_NYIA_COS_VIEW_DIRS[@]}"}; do
        [[ -z "$d" || -L "$d" ]] || rm -rf -- "$d" 2>/dev/null
    done
    _NYIA_COS_VIEW_DIRS=(); _NYIA_COS_VIEW_DIR=""
    return 0
}

# _nyia_cos_say <id> <text> — one line per member (the id is validated; the text is ours).
_nyia_cos_say() { echo "  cos view $1: $2" >&2; }

# _nyia_cos_why <root> <rel> — a fixed reason word for a file the readers refused. Message only: it never
# leads to a read.
_nyia_cos_why() {
    local cur="$1" rest="$2" comp
    while [[ -n "$rest" ]]; do
        comp="${rest%%/*}"
        if [[ "$rest" == */* ]]; then rest="${rest#*/}"; else rest=""; fi
        cur="$cur/$comp"
        [[ ! -L "$cur" ]] || { echo "a link in the path"; return 0; }
        [[ -e "$cur" ]] || { echo "missing"; return 0; }
        [[ -z "$rest" || -d "$cur" ]] || { echo "a path part is not a folder"; return 0; }
    done
    [[ -f "$cur" ]] || { echo "not a regular file"; return 0; }
    [[ -n "$(find "$cur" -prune -links +1 -print 2>/dev/null)" ]] && { echo "a second hard link"; return 0; }
    [[ -z "$(find "$cur" -prune -size +"$NYIA_COS_FILE_CAP"c -print 2>/dev/null)" ]] || { echo "over the 256 KiB size cap"; return 0; }
    echo "cannot be read safely"
}

# _nyia_cos_keep_date <source> <copy> — give the copy the source's date. The date is read WITHOUT following
# a link (stat does not follow one; `touch -r` does): a file swapped for a link after the safe read must not
# give the date of another host file. A source that is a link by now fails.
_nyia_cos_keep_date() {
    local t
    [[ ! -L "$1" ]] || return 1
    t="$(stat -c %Y -- "$1" 2>/dev/null)" || return 1
    [[ "$t" =~ ^[0-9]+$ ]] || return 1
    touch -d "@$t" -- "$2" 2>/dev/null || TZ=UTC touch -t "$(TZ=UTC date -d "@$t" +%Y%m%d%H%M.%S 2>/dev/null)" -- "$2" 2>/dev/null
}

# _nyia_cos_put <stage> <id> <repo> <src_rel> <dst_rel> — stage one file. Returns 0 staged, 2 absent
# (silent), 1 left out (one line says why). The source is read through the single-link, size-capped reader;
# the write goes through the no-follow writer below the staging folder; the file keeps its date.
_nyia_cos_put() {
    local stage="$1" id="$2" repo="$3" src=".nyiakeeper/$4" dst="$5" tmp="$1/.in" rc=0 size dir
    nyia_read_control_classified "$repo" "$src" "$NYIA_COS_FILE_CAP" > "$tmp" 2>/dev/null || rc=$?
    [[ "$rc" -ne 2 ]] || return 2
    if [[ "$rc" -ne 0 ]]; then _nyia_cos_say "$id" "left out $dst ($(_nyia_cos_why "$repo" "$src"))"; return 1; fi
    size="$(wc -c < "$tmp")" || size=$(( NYIA_COS_TOTAL_CAP + 1 ))
    if (( _NYIA_COS_USED + size > NYIA_COS_TOTAL_CAP )); then
        _nyia_cos_say "$id" "left out $dst (over the 1 MiB total)"; return 1
    fi
    dir="${dst%/*}"
    if [[ "$dir" != "$dst" ]] && ! nyia_safe_mkdir_under "$stage" "$id/$dir" 2>/dev/null; then
        _nyia_cos_say "$id" "left out $dst (cannot stage)"; return 1
    fi
    if ! nyia_safe_write_under "$stage" "$id/$dst" < "$tmp" 2>/dev/null; then
        _nyia_cos_say "$id" "left out $dst (cannot stage)"; return 1
    fi
    if ! _nyia_cos_keep_date "$repo/$src" "$stage/$id/$dst"; then
        rm -f -- "$stage/$id/$dst"; _nyia_cos_say "$id" "left out $dst (changed during the copy)"; return 1
    fi
    _NYIA_COS_USED=$(( _NYIA_COS_USED + size )); _NYIA_COS_COPIED=$(( _NYIA_COS_COPIED + 1 ))
}

# _nyia_cos_plan_names <todo file> — the open plans' directory names, in the file's order, one per line.
# Same reading as the helper: the lines before "## Tasks (tasks.md)", "- <number> <slug> · <status> ...".
# A name that is not one safe path component is dropped here (it never becomes part of a host path).
_nyia_cos_plan_names() {
    local -x LC_ALL=C
    local line num slug status re='^-[[:space:]]+([^[:space:]]+)[[:space:]]+([^[:space:]]+)[[:space:]]+·[[:space:]]+(.*)$'
    while IFS= read -r line; do
        [[ "$line" =~ ^##\ Tasks\ \(tasks\.md\)[[:space:]]*$ ]] && break
        [[ "$line" =~ $re ]] || continue
        num="${BASH_REMATCH[1]}"; slug="${BASH_REMATCH[2]}"; status="${BASH_REMATCH[3]%%[[:space:]]*}"
        status="${status%%[.,:;]}"; status="${status,,}"
        case "$status" in active|review|blocked|ready) ;; *) continue ;; esac
        [[ "$num-$slug" =~ ^[A-Za-z0-9][A-Za-z0-9._-]{0,150}$ && "$num-$slug" != *..* ]] || continue
        printf '%s-%s\n' "$num" "$slug"
    done < "$1"
}

# _nyia_cos_copy_plans <stage> <id> <repo> — the plans of the staged todo.md, private home first.
_nyia_cos_copy_plans() {
    local stage="$1" id="$2" repo="$3" name home rc tried=0
    while IFS= read -r name; do
        if (( tried >= NYIA_COS_MAX_PLANS )); then
            _nyia_cos_say "$id" "left out the plans after the 20th"; return 0
        fi
        tried=$(( tried + 1 ))
        for home in plans shared/plans; do
            rc=0; _nyia_cos_put "$stage" "$id" "$repo" "$home/$name/plan.md" "plans/$name/plan.md" || rc=$?
            [[ "$rc" -eq 2 ]] || break
        done
    done < <(_nyia_cos_plan_names "$stage/$id/todo.md")
}

# _nyia_cos_copy_files <stage> <id> <repo> — todo.md, the notes files, then the plans (the order of the
# 1 MiB total).
_nyia_cos_copy_files() {
    local stage="$1" id="$2" repo="$3" a
    _NYIA_COS_USED=0; _NYIA_COS_COPIED=0
    _nyia_cos_put "$stage" "$id" "$repo" todo.md todo.md || true
    for a in $NYIA_COS_ASSISTANTS; do
        _nyia_cos_put "$stage" "$id" "$repo" "$a/context.md" "$a/context.md" || true
    done
    [[ ! -f "$stage/$id/todo.md" ]] || _nyia_cos_copy_plans "$stage" "$id" "$repo"
}

# _nyia_cos_status <stage> <id> <word> — the one fixed word the helper prints (closed list in
# docker/shared/nyia-cos-member-notes). Never text from the member.
_nyia_cos_status() {
    printf '%s\n' "$3" | nyia_safe_write_under "$1" "$2/status" 2>/dev/null
}

# _nyia_cos_member <stage> <id> <repo> — stage one member. 0 = a folder to mount exists for it.
_nyia_cos_member() {
    local stage="$1" id="$2" repo="$3" word
    [[ -e "$repo/.nyiakeeper" || -L "$repo/.nyiakeeper" ]] || return 1   # no Nyia folder: silent skip
    if [[ -e "$stage/$id" ]] || ! nyia_safe_mkdir_under "$stage" "$id" 2>/dev/null; then
        rm -rf -- "${stage:?}/$id"; _nyia_cos_say "$id" "no copy (cannot stage)"; return 1
    fi
    if ! nyia_dirs_are_real_under "$repo" ".nyiakeeper" 2>/dev/null; then
        if [[ -L "$repo/.nyiakeeper" ]]; then word=nyia-folder-is-a-link
        elif [[ -d "$repo/.nyiakeeper" ]]; then word=nyia-folder-unreadable
        else word=nyia-folder-not-a-folder; fi
        _nyia_cos_status "$stage" "$id" "$word" || { rm -rf -- "${stage:?}/$id"; return 1; }
        _nyia_cos_say "$id" "no copy ($word)"; return 0
    fi
    _nyia_cos_copy_files "$stage" "$id" "$repo"
    _nyia_cos_status "$stage" "$id" copied || { rm -rf -- "${stage:?}/$id"; _nyia_cos_say "$id" "no copy (cannot stage)"; return 1; }
    _nyia_cos_say "$id" "copied $_NYIA_COS_COPIED file(s)"
}

# _nyia_cos_stage_dir — creates the private staging folder; sets _NYIA_COS_VIEW_DIR (call it directly, not
# in $(...)). 1 when none can be made or its path could not be written in a mount spec.
_nyia_cos_stage_dir() {
    local d p
    d="$(mktemp -d "${TMPDIR:-/tmp}/nyia-cos-view.XXXXXX")" || return 1
    _NYIA_COS_VIEW_DIRS+=("$d")
    p="$(nyia_physical_path "$d")" || return 1
    if [[ "$p" == *[:,]* || "$p" == *$'\n'* ]]; then return 1; fi
    _NYIA_COS_VIEW_DIRS+=("$p")
    _NYIA_COS_VIEW_DIR="$p"
}

# nyia_cos_view_build <repos-array-name> <modes-array-name> — for the chief-of-staff role in a consolidated
# workspace: stage every read-only member, then append the read-only mounts to VOLUME_ARGS. Any other role
# changes nothing. Never fails the launch: a member that cannot be copied gets a line, and no mount.
nyia_cos_view_build() {
    local -n _cv_repos="$1" _cv_modes="$2"
    local i REPLY stage="" id
    local -a staged=()
    [[ "${NYIA_ROLE_NAME:-}" == chief-of-staff && "${NYIA_WS_CONSOLIDATED:-}" == true ]] || return 0
    # A reviewer peer resolves the same project role, but it reviews one plan: it gets no member copy.
    [[ "${NYIA_MESH_PEER:-}" != 1 && "${MESH_WORKER:-}" != true ]] || return 0
    for (( i = 0; i < ${#_cv_repos[@]}; i++ )); do
        [[ "${_cv_modes[i]:-rw}" == ro ]] || continue
        nyia_member_id "${_cv_repos[i]}" || continue
        id="$REPLY"
        if [[ -z "$stage" ]]; then
            _nyia_cos_stage_dir || { echo "  cos view: no copy (no private staging folder)" >&2; return 0; }
            stage="$_NYIA_COS_VIEW_DIR"
        fi
        _nyia_cos_member "$stage" "$id" "${_cv_repos[i]}" && staged+=("$id")
    done
    for id in ${staged[@]+"${staged[@]}"}; do
        VOLUME_ARGS+=("-v" "$stage/$id:/nyia/members/$id:ro")
    done
    return 0
}
