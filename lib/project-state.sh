#!/usr/bin/env bash
# SPDX-License-Identifier: AGPL-3.0-or-later OR Proprietary
# Copyright (c) 2024 Nyia Keeper Contributors
#
# Plan 418: per-project assistant state. Each assistant keeps ONE config dir, shared by every project
# ($nyia_home/<assistant>, or profiles/<p>/<assistant>), mounted rw at every alias. Its sessions,
# history and memory used to be readable and writable from every project's box (claude's auto memory
# is sent to the model: a prompt injection across projects). They now come from a per-project folder,
# $nyia_home/projects/<sha256 of the project's physical path>/<assistant>/, bound over the shared dir
# at every alias, leaf by leaf. Login and the user's settings stay shared.
#
# WHY leaf binds, never the root or the assistant folder (R1): a rw-mounted parent of a bind source
# lets a box swap a leaf for a link before the next launch binds it (the Plan 373/375 host-escape
# class). The box sees only the leaves, and cannot rename a mountpoint (EBUSY).
# WHY one folder per project for every profile (owner decision 418-2): profiles stay credentials-only.
# Needs lib/exclusions-cache-utils.sh (no-follow helpers) and lib/protected-config.sh (destinations).

# --- the per-project root (R1, step 2) ----------------------------------------------------------

# _nyia_ps_home_default — the Nyia home when the caller did not name one.
_nyia_ps_home_default() {
    local h="${NYIAKEEPER_HOME:-${XDG_CONFIG_HOME:-$HOME/.config}/nyiakeeper}"
    printf '%s\n' "${h%/}"
}

# nyia_project_home <home> <project> [mounted_dir]... — prints <home>/projects/<key>, the project's
# state root (created 0700, projects/ too). Refused: a link or a non-dir at any level below <home>, a
# foreign owner, a root inside the project or any [mounted_dir] (a box could then write it), a ':' or
# ',' in the path (it reaches a docker -v spec). <home> itself may be a user's link (as for the
# protected store). Records the physical project path in <root>/.nyia-state (for humans and listings).
nyia_project_home() {
    local -x LC_ALL=C
    local home="${1%/}" project="$2" key root phys
    shift 2
    [[ -n "$home" && "$home" == /* ]] || { echo "Nyia Keeper: refusing to launch: no Nyia home for the project state" >&2; return 1; }
    key="$(_nyia_project_state_key "$project")" || return 1
    root="$home/projects/$key"
    if [[ "$root" =~ [:,[:cntrl:]] ]]; then
        echo "Nyia Keeper: refusing to launch: the project state dir $(nyia_show_config_text "$root") holds ':' or ','" >&2
        return 1
    fi
    if _nyia_path_is_inside "$root" "$project" "$@"; then
        echo "Nyia Keeper: refusing to launch: the Nyia home $(nyia_show_config_text "$home") is inside the mounted $(nyia_show_config_text "$project") (the project's history would be writable by its box); set NYIAKEEPER_HOME to a private dir outside it" >&2
        return 1
    fi
    [[ -d "$home" ]] || ( umask 077; mkdir -p -- "$home" ) 2>/dev/null
    ( umask 077; nyia_safe_mkdir_under "$home" "projects/$key" ) >/dev/null 2>&1
    if ! nyia_dirs_are_real_under "$home" "projects/$key" >/dev/null 2>&1 \
       || [[ ! -O "$home/projects" || ! -O "$root" ]]; then
        echo "Nyia Keeper: refusing to launch: the project state dir $(nyia_show_config_text "$root") is a link, not a directory, or not yours" >&2
        return 1
    fi
    chmod 700 "$home/projects" "$root" 2>/dev/null || true
    phys="$(nyia_physical_path "$project")" || return 1
    _nyia_ps_state_get "$root" path >/dev/null 2>&1 || _nyia_ps_state_set "$root" path "$phys" || {
        echo "Nyia Keeper: refusing to launch: cannot write $(nyia_show_config_text "$root/.nyia-state")" >&2; return 1; }
    printf '%s\n' "$root"
}

# .nyia-state — host-only, never mounted: "<key> TAB <value>" lines. Keys: path (the physical project
# path), b:<assistant dir rel> (Phase B mark, one per project and assistant dir). Written in place by
# the no-follow writer (nyia_safe_write_under); a link or a second hard link at it is refused.

# _nyia_ps_state_read <root> — the file (empty when absent). 1 = present but unsafe.
_nyia_ps_state_read() {
    [[ -e "$1/.nyia-state" || -L "$1/.nyia-state" ]] || return 0
    nyia_safe_read_control_under "$1" .nyia-state 1048576
}

# _nyia_ps_state_get <root> <key> — prints the value; 1 = no such key (or unreadable).
_nyia_ps_state_get() {
    local content line
    content="$(_nyia_ps_state_read "$1" 2>/dev/null)" || return 1
    while IFS= read -r line; do
        [[ "${line%%$'\t'*}" == "$2" && "$line" == *$'\t'* ]] || continue
        printf '%s\n' "${line#*$'\t'}"; return 0
    done <<< "$content"
    return 1
}

# _nyia_ps_state_set <root> <key> <value> — replace or add the line (a value holds no newline).
_nyia_ps_state_set() {
    local content line out=""
    [[ "$2" != *[$'\t\n']* && "$3" != *$'\n'* ]] || return 1
    content="$(_nyia_ps_state_read "$1")" || return 1
    while IFS= read -r line; do
        [[ -n "$line" && "${line%%$'\t'*}" != "$2" ]] && out+="$line"$'\n'
    done <<< "$content"
    out+="$2"$'\t'"$3"$'\n'
    printf '%s' "$out" | ( umask 077; nyia_safe_write_under "$1" .nyia-state ) 2>/dev/null
}

# --- what is per project (R2, step 3) -----------------------------------------------------------

# nyia_pc_project_rels <assistant> — the per-project paths of the shared dir, "<d|f> <rel>", all
# TOP-LEVEL (389 S1: a box can rename an unbound parent, and the binds of the other running boxes would
# move with it). Measured on the VM (plans/418 D-20261103-418-step1).
nyia_pc_project_rels() {
    case "$1" in
        claude) printf '%s\n' "d projects" "d sessions" "d file-history" "d todos" "d plans" "d tasks" "d jobs" \
                    "d teams" "d paste-cache" "d image-cache" "d uploads" "d file-transfers" "d debug" "d usage-data" \
                    "f history.jsonl" ;;
        codex)  printf '%s\n' "d sessions" "d archived_sessions" "d memories" "d memories_v2" "d log" \
                    "d tui-thread-reference-capabilities" "f history.jsonl" "d nyia-sqlite" ;;
        # XDG_DATA_HOME / XDG_STATE_HOME (docker/opencode/Dockerfile): the DB, snapshots, logs, prompt
        # history. Its login file inside comes back from the shared dir (nyia_ps_shared_files).
        opencode) printf '%s\n' "d xdg-data" "d xdg-state" ;;
        # opencodev2 (Plan 448 R9): the same two XDG trees, per project. Its login is NOT a file in
        # them (V2 keeps logins in the project database); the shared credentials.json sits at the top
        # of its global dir and the in-container helper syncs it (docker/opencodev2/credential-sync.py).
        opencodev2) printf '%s\n' "d xdg-data" "d xdg-state" ;;
        *)      return 0 ;;
    esac
}

# nyia_ps_shared_files <assistant> — login files that live INSIDE a per-project leaf: bound back from
# the shared dir over the leaf at every alias (R3: login stays shared). opencode writes auth.json in
# place (measured: same inode at login and logout), so the bind keeps one login for every project.
nyia_ps_shared_files() {
    case "$1" in
        opencode) echo xdg-data/opencode/auth.json ;;
    esac
}

# nyia_ps_mask_names <assistant> — shared top-level FILES no per-project bind covers that hold every
# project's data (codex's SQLite DBs of codex-cli 0.166, each with its -wal and -shm). Each is masked by
# a read-only empty file at every alias, whether it exists or not (R7): a legacy DB that a still-running
# old box creates later is hidden too. codex itself uses nyia-sqlite (CODEX_SQLITE_HOME + the wrapper).
nyia_ps_mask_names() {
    local n s
    case "$1" in
        codex)
            for n in state_5 logs_2 goals_1 memories_1 queue_1 thread_history_1; do
                for s in "" -wal -shm; do printf '%s\n' "$n.sqlite$s"; done
            done ;;
    esac
}

# nyia_ps_is_project_rel <assistant> <top> — 0 when <top> is a per-project path (for 389's lists).
nyia_ps_is_project_rel() {
    local r
    while read -r _ r; do [[ -n "$r" && "$r" == "$2" ]] && return 0; done < <(nyia_pc_project_rels "$1")
    return 1
}

# --- the launch API -----------------------------------------------------------------------------

# State for this process. NYIA_PS_ROWS: "<kind>TAB<rel>TAB<source>"; kind d/f = a rw bind of the leaf
# <source> at every alias, m = a read-only empty file (<source>) at every alias, s = a shared login file
# (<source> in the shared dir) bound rw over the leaf at every alias.
NYIA_PS_PREPARED=""; NYIA_PS_ROOT=""; NYIA_PS_ROWS=(); NYIA_PS_ARGS=()

# _nyia_ps_leaf_ok <d|f> <root> <rel> — the leaf is a real dir, or a regular file with ONE link, ours;
# every component from <root> down real (never followed). A dir's content is not walked: links a box
# planted inside its own leaf resolve in the box, and the host never follows them (R8).
_nyia_ps_leaf_ok() {
    local kind="$1" root="$2" rel="$3" p="$2/$3"
    [[ "$rel" == */* ]] && { nyia_dirs_are_real_under "$root" "${rel%/*}" >/dev/null 2>&1 || return 1; }
    [[ ! -L "$p" && -O "$p" ]] || return 1
    if [[ "$kind" == d ]]; then [[ -d "$p" ]]; else _nyia_pc_file_ok "$p"; fi
}

# _nyia_ps_make_leaf <root> <a> <d|f> <rel> — create the leaf no-follow (0700 dirs, 0600 files).
_nyia_ps_make_leaf() {
    local root="$1" a="$2" kind="$3" rel="$4"
    ( umask 077; nyia_safe_mkdir_under "$root" "$a" ) >/dev/null 2>&1 || return 1
    if [[ "$kind" == d ]]; then
        ( umask 077; nyia_safe_mkdir_under "$root" "$a/$rel" ) >/dev/null 2>&1 || return 1
    elif [[ ! -e "$root/$a/$rel" && ! -L "$root/$a/$rel" ]]; then
        : | ( umask 077; nyia_safe_write_under "$root" "$a/$rel" ) 2>/dev/null || return 1
    fi
    _nyia_ps_leaf_ok "$kind" "$root" "$a/$rel"
}

# nyia_ps_prepare <assistant> <auth_dir> <home> <project> — once per process: the project's root, the
# migration (R7, quiet; a failure is one warning and never stops the launch), then every leaf created
# and checked, and every alias destination prepared in the shared dir (389's _nyia_pc_fix_entry). Needs
# nyia_pc_prepare first (the mask placeholder lives in the protected store). 1 = do not launch: a
# per-project path is never left shared (R2b).
nyia_ps_prepare() {
    local a="$1" auth="${2%/}" home="${3%/}" project="$4" root kind rel ph backup rc=0
    shift 4
    [[ "$NYIA_PS_PREPARED" == "$a|$auth|$project" ]] && return 0
    NYIA_PS_PREPARED=""; NYIA_PS_ROOT=""; NYIA_PS_ROWS=()
    [[ -n "$(nyia_pc_project_rels "$a")$(nyia_ps_mask_names "$a")" || "$a" == vibe ]] \
        || { NYIA_PS_PREPARED="$a|$auth|$project"; return 0; }
    [[ -d "$auth" && ! -L "$auth" ]] || { echo "Nyia Keeper: refusing to launch: $auth is not a real directory" >&2; return 1; }
    root="$(nyia_project_home "$home" "$project" "$@")" || return 1
    declare -f nyia_ps_migrate >/dev/null 2>&1 && nyia_ps_migrate "$a" "$auth" "$home" "$root" "$project"
    # A wrong-type entry at a destination is moved aside as 389 does (never deleted, never followed).
    backup="$(_nyia_pc_backup_dir "$home" "${NYIA_PC_STORE:-$home/protected/$a}")"
    while read -r kind rel <&3; do
        [[ -n "$rel" ]] && _nyia_pc_rel_ok "$rel" || continue
        if ! _nyia_ps_make_leaf "$root" "$a" "$kind" "$rel"; then
            echo "Nyia Keeper: refusing to launch: the per-project $a path $(nyia_show_config_text "$root/$a/$rel") is a link, a hard link, not yours, or could not be created" >&2
            rc=1; break
        fi
        _NYIA_PC_H="$home" _nyia_pc_fix_entry "$auth" "$rel" "$kind" "$backup" || { rc=1; break; }
        NYIA_PS_ROWS+=("$kind"$'\t'"$rel"$'\t'"$root/$a/$rel")
    done 3< <(nyia_pc_project_rels "$a")
    if (( rc == 0 )); then
        while read -r rel <&3; do
            [[ -n "$rel" ]] && _nyia_pc_rel_ok "$rel" || continue
            ph="$(_nyia_pc_placeholder "${NYIA_PC_STORE:-}" f "$rel")" && [[ -n "${NYIA_PC_STORE:-}" ]] || { rc=1; break; }
            _NYIA_PC_H="$home" _nyia_pc_fix_entry "$auth" "$rel" f "$backup" || { rc=1; break; }
            NYIA_PS_ROWS+=("m"$'\t'"$rel"$'\t'"$ph")
        done 3< <(nyia_ps_mask_names "$a")
    fi
    if (( rc == 0 )); then
        while read -r rel <&3; do
            [[ -n "$rel" && "$rel" == */* ]] && _nyia_pc_rel_ok "$rel" || continue
            if ! _nyia_ps_shared_file_ready "$auth" "$rel"; then
                echo "Nyia Keeper: refusing to launch: the $a login file $(nyia_show_config_text "$auth/$rel") is a link, a hard link, not a plain file of yours, or below a link" >&2
                rc=1; break
            fi
            _NYIA_PC_H="$home" _nyia_pc_fix_entry "$root/$a/${rel%%/*}" "${rel#*/}" f "$backup" || { rc=1; break; }
            NYIA_PS_ROWS+=("s"$'\t'"$rel"$'\t'"$auth/$rel")
        done 3< <(nyia_ps_shared_files "$a")
    fi
    if (( rc == 0 )) && [[ "$a" == vibe ]]; then
        _nyia_ps_make_leaf "$root" vibe d data || rc=1
    fi
    (( rc == 0 )) || { echo "Nyia Keeper: refusing to launch: the per-project state of $a could not be prepared" >&2; return 1; }
    NYIA_PS_ROOT="$root"; NYIA_PS_PREPARED="$a|$auth|$project"
}

# _nyia_ps_shared_file_ready <auth> <rel> — the shared login file exists (created empty-valid when
# missing: a missing bind source would make Docker create a dir there) as a plain single-link file of
# ours below real dirs. Parents are walked no-follow.
_nyia_ps_shared_file_ready() {
    local auth="$1" rel="$2"
    ( umask 077; nyia_safe_mkdir_under "$auth" "${rel%/*}" ) >/dev/null 2>&1 || return 1
    if [[ ! -e "$auth/$rel" && ! -L "$auth/$rel" ]]; then
        _nyia_pc_empty_body "$rel" | ( umask 077; nyia_safe_write_under "$auth" "$rel" ) 2>/dev/null || return 1
    fi
    nyia_dirs_are_real_under "$auth" "${rel%/*}" >/dev/null 2>&1 && _nyia_pc_file_ok "$auth/$rel"
}

# nyia_ps_mount_args <assistant> <auth_dir> <alias>... — NYIA_PS_ARGS: each per-project leaf rw and each
# mask read-only, at EVERY alias (R2, R4). Empty unless nyia_ps_prepare ran for this dir.
nyia_ps_mount_args() {
    local a="$1" auth="${2%/}" al r _PK _PR _PS; shift 2
    NYIA_PS_ARGS=()
    [[ "$NYIA_PS_PREPARED" == "$a|$auth|"* && -n "$NYIA_PS_ROOT" ]] || return 0
    for al in "$@"; do
        for r in ${NYIA_PS_ROWS[@]+"${NYIA_PS_ROWS[@]}"}; do
            _nyia_pc_split "$r"
            if [[ "$_PK" == m ]]; then NYIA_PS_ARGS+=(-v "$_PS:$al/$_PR:ro")
            else NYIA_PS_ARGS+=(-v "$_PS:$al/$_PR:rw"); fi
        done
    done
    return 0
}

# nyia_ps_data_source <assistant> — vibe: the leaf bound at /data/vibe (R2), when prepared.
nyia_ps_data_source() {
    [[ "$1" == vibe && "$NYIA_PS_PREPARED" == "vibe|"* && -n "$NYIA_PS_ROOT" ]] || return 1
    printf '%s\n' "$NYIA_PS_ROOT/vibe/data"
}

# nyia_ps_recheck <auth_dir> [mounted_dir]... — the last check before `docker run`: the root is not
# inside any dir this launch mounts, every leaf is still real (no link, one hard link for a file), every
# destination still a real entry. 1 = abort the launch.
nyia_ps_recheck() {
    local auth="${1%/}" r d _PK _PR _PS; shift
    [[ -n "$NYIA_PS_ROOT" ]] || return 0
    if declare -f _nyia_collect_bind_sources >/dev/null 2>&1; then
        _nyia_collect_bind_sources
        for d in ${_NYIA_BIND_SOURCES[@]+"${_NYIA_BIND_SOURCES[@]}"} "$@"; do
            [[ -n "$d" ]] || continue
            if _nyia_path_is_inside "$NYIA_PS_ROOT" "$d"; then
                echo "Nyia Keeper: refusing to launch: the project state $NYIA_PS_ROOT is inside the mounted $d" >&2
                return 1
            fi
        done
    fi
    for r in ${NYIA_PS_ROWS[@]+"${NYIA_PS_ROWS[@]}"}; do
        _nyia_pc_split "$r"
        if [[ "$_PK" == m ]]; then
            _nyia_pc_file_ok "$_PS" && [[ ! -s "$_PS" ]] && _nyia_pc_dest_ok "$auth" "$_PR" f && continue
        elif [[ "$_PK" == s ]]; then
            nyia_dirs_are_real_under "$auth" "${_PR%/*}" >/dev/null 2>&1 && _nyia_pc_file_ok "$_PS" \
                && _nyia_pc_dest_ok "$NYIA_PS_ROOT/${NYIA_PS_PREPARED%%|*}" "$_PR" f && continue
        elif _nyia_ps_leaf_ok "$_PK" "$NYIA_PS_ROOT" "${_PS#"$NYIA_PS_ROOT/"}" \
             && _nyia_pc_dest_ok "$auth" "$_PR" "$_PK"; then
            continue
        fi
        echo "Nyia Keeper: refusing to launch: the per-project path $_PR changed since it was checked" >&2
        return 1
    done
    if [[ "$NYIA_PS_PREPARED" == vibe\|* ]]; then
        _nyia_ps_leaf_ok d "$NYIA_PS_ROOT" vibe/data || { echo "Nyia Keeper: refusing to launch: $NYIA_PS_ROOT/vibe/data changed since it was checked" >&2; return 1; }
    fi
    return 0
}

# --- migration (R7, step 5): quiet, backups kept, never blocks a launch -------------------------
# Phase A, once per assistant dir: the shared per-project paths (and the masked DB names) move by one
# rename each into $home/migration-backup/<UTC>-418/<assistant dir rel>/ (host-only, never mounted).
# Phase B, once per project and assistant dir: THIS project's slice is copied from that backup into the
# project's folder. Isolation never depends on either: the binds hide whatever is left in the shared dir.

_nyia_ps_note() { declare -F print_verbose >/dev/null 2>&1 && print_verbose "$*"; return 0; }
_nyia_ps_warn() { echo "Nyia Keeper: WARNING: $*" >&2; }

# _nyia_ps_dir_rel <home> <auth> — "claude" or "profiles-<p>-claude" (the auth dir below the home);
# 1 = the dir is not below the home (no migration: a launch test, an unusual layout).
_nyia_ps_dir_rel() {
    local rel="${2#"${1%/}/"}" LC_ALL=C
    [[ "$rel" != "$2" ]] || return 1
    case "$rel" in
        profiles/?*/?*) [[ "$rel" != */*/*/* ]] || return 1 ;;
        */*) return 1 ;;
    esac
    [[ "$rel" =~ ^[A-Za-z0-9._/-]+$ ]] || return 1
    printf '%s\n' "${rel//\//-}"
}

# _nyia_ps_busy [--legacy-only <home>] <path>... — 0 when a running Nyia container mounts one of the
# paths or something below it (or the check cannot tell: docker ps or inspect failed). Every Nyia
# container counts, of every profile: labelled ones (Plan 421) and legacy ones by the nyiakeeper- name
# prefix (an old Nyia sets no label). Paths are compared physically.
# --legacy-only (Phase A): a container that mounts anything from <home>/projects/ is a 418 box. It sees
# the shared per-project paths only under its own binds and masks, so it holds none of them open, and
# moving them cannot touch it (code review note: counting 418 boxes would defer the move for as long as
# any session runs, which can be weeks). Only a pre-418 box can have them open.
_nyia_ps_busy() {
    local ids lines line p c skip="" found
    local -a want=()
    if [[ "${1:-}" == --legacy-only ]]; then skip="$(_nyia_canonical_path "$2/projects")" || return 0; shift 2; fi
    for p in "$@"; do c="$(_nyia_canonical_path "$p")" || return 0; want+=("${c%/}"); done
    ids="$( { docker ps -q --no-trunc --filter label=org.nyia.owner=nyia-keeper && docker ps -q --no-trunc --filter name=nyiakeeper-; } 2>/dev/null)" || return 0
    ids="$(printf '%s\n' "$ids" | LC_ALL=C sort -u | grep -E '^[0-9a-f]{12,64}$')" || return 1   # none running
    # One line per container: its mount sources, TAB-separated.
    # shellcheck disable=SC2086  # ids are hex words
    lines="$(docker inspect --format '{{range .Mounts}}{{.Source}}{{"\t"}}{{end}}' $ids 2>/dev/null)" || return 0
    while IFS= read -r line; do
        found=1
        if [[ -n "$skip" && $'\t'"$line" == *$'\t'"$skip/"* ]]; then continue; fi
        while IFS= read -r -d $'\t' p || [[ -n "$p" ]]; do
            p="${p%$'\n'}"   # the here-string's own newline after the last source
            [[ -n "$p" ]] || continue
            for c in "${want[@]}"; do [[ "$p" == "$c" || "$p" == "$c/"* ]] && return 0; done
        done <<< "$line"
    done <<< "$lines"
    [[ -n "${found:-}" ]] || return 0    # containers listed but nothing inspected: cannot tell
    return 1
}

# _nyia_ps_progress_read <home> <dir rel> — Phase A's progress file (empty when absent; 1 = unsafe).
_nyia_ps_progress_read() {
    [[ -e "$1/migration-backup/.418-$2" || -L "$1/migration-backup/.418-$2" ]] || return 0
    nyia_safe_read_control_under "$1/migration-backup" ".418-$2" 1048576
}
_nyia_ps_progress_write() {   # <home> <dir rel> (body on stdin)
    ( umask 077; nyia_safe_mkdir_under "$1" migration-backup ) >/dev/null 2>&1 || return 1
    chmod 700 "$1/migration-backup" 2>/dev/null || true
    ( umask 077; nyia_safe_write_under "$1/migration-backup" ".418-$2" ) 2>/dev/null
}
# _nyia_ps_progress_field <content> <key> — the value of "<key> TAB <value>".
_nyia_ps_progress_field() {
    local line
    while IFS= read -r line; do
        [[ "${line%%$'\t'*}" == "$2" && "$line" == *$'\t'* ]] && { printf '%s\n' "${line#*$'\t'}"; return 0; }
    done <<< "$1"
    return 1
}

# _nyia_ps_mountpoint_left <path> — an empty real dir or a zero-length regular file (what bind
# preparation leaves): kept in place by a retry.
_nyia_ps_mountpoint_left() {
    [[ ! -L "$1" ]] || return 1
    if [[ -d "$1" ]]; then [[ -z "$(find -P "$1" -mindepth 1 -print -quit 2>/dev/null)" ]]
    else [[ -f "$1" && ! -s "$1" ]]; fi
}

# _nyia_ps_hold_path <auth> <shared rel> — where Phase A holds a login file (top level of the same dir,
# same filesystem) while the per-project dir around it moves into the backup.
_nyia_ps_hold_path() { printf '%s/.418-hold-%s\n' "$1" "${2//\//-}"; }

# _nyia_ps_restore_held <assistant> <auth> — a held login file goes back to its place (also after a
# crash between the hold and the restore). Never over an existing entry; never followed.
_nyia_ps_restore_held() {
    local a="$1" auth="$2" rel hold
    while read -r rel; do
        [[ -n "$rel" ]] || continue
        hold="$(_nyia_ps_hold_path "$auth" "$rel")"
        [[ -f "$hold" && ! -L "$hold" ]] || continue
        [[ ! -e "$auth/$rel" && ! -L "$auth/$rel" ]] || { _nyia_ps_warn "$hold was kept: $auth/$rel exists (check which login is current)"; continue; }
        ( umask 077; nyia_safe_mkdir_under "$auth" "${rel%/*}" ) >/dev/null 2>&1 \
            && nyia_rename_nofollow "$hold" "$auth/$rel" \
            || { _nyia_ps_warn "the $a login file is held at $hold (move it back to $auth/$rel)"; return 1; }
    done < <(nyia_ps_shared_files "$a")
    return 0
}

# _nyia_ps_hold_under <assistant> <auth> <top> — hold each login file below <top> before <top> moves.
_nyia_ps_hold_under() {
    local a="$1" auth="$2" top="$3" rel hold
    while read -r rel; do
        [[ -n "$rel" && "$rel" == "$top/"* ]] || continue
        [[ -e "$auth/$rel" || -L "$auth/$rel" ]] || continue
        nyia_dirs_are_real_under "$auth" "${rel%/*}" >/dev/null 2>&1 && _nyia_pc_file_ok "$auth/$rel" || return 1
        hold="$(_nyia_ps_hold_path "$auth" "$rel")"
        [[ ! -e "$hold" && ! -L "$hold" ]] || return 1
        nyia_rename_nofollow "$auth/$rel" "$hold" || return 1
    done < <(nyia_ps_shared_files "$a")
    return 0
}

# nyia_ps_phase_a <assistant> <auth> <home> <dir rel> — 0 complete (now or before), 1 deferred or failed
# (retried at a later launch). Per-path progress rows (pending/moved/absent) are written BEFORE the
# first rename; a retry handles pending rows only, never renames over a backup entry, and keeps a
# non-empty shared entry that collides as <rel>.418-collision-<n> (both kept, nothing overwritten).
nyia_ps_phase_a() {
    local a="$1" auth="${2%/}" home="${3%/}" drel="$4" prog backup rels rel state out line n kind
    prog="$(_nyia_ps_progress_read "$home" "$drel")" || { _nyia_ps_warn "the migration record $home/migration-backup/.418-$drel is a link or unreadable: per-project history import skipped"; return 1; }
    _nyia_ps_progress_field "$prog" complete >/dev/null && return 0
    rels="$( { nyia_pc_project_rels "$a" | sed 's/^[a-z] //'; nyia_ps_mask_names "$a"; } )"
    [[ -n "$rels" ]] || return 0
    if _nyia_ps_busy --legacy-only "$home" "$auth"; then
        _nyia_ps_note "Plan 418: another Nyia session uses $auth: moving its shared history is deferred"
        return 1
    fi
    if ! backup="$(_nyia_ps_progress_field "$prog" backup)"; then
        backup="$home/migration-backup/$(date -u +%Y%m%dT%H%M%SZ)-418/${auth#"$home/"}"
        prog="backup"$'\t'"$backup"$'\n'
        while IFS= read -r rel; do [[ -n "$rel" ]] && prog+="$rel"$'\t'"pending"$'\n'; done <<< "$rels"
        printf '%s' "$prog" | _nyia_ps_progress_write "$home" "$drel" || { _nyia_ps_warn "cannot write $home/migration-backup/.418-$drel: per-project history import skipped"; return 1; }
    fi
    [[ "$backup" == "$home/migration-backup/"?* && "$backup" != *..* ]] || return 1
    _nyia_ps_restore_held "$a" "$auth" || return 1
    ( umask 077; nyia_safe_mkdir_under "$home" "${backup#"$home/"}" ) >/dev/null 2>&1 || { _nyia_ps_warn "cannot create the backup $backup: per-project history import retried at the next launch"; return 1; }
    local -a rows=()
    local i
    while IFS= read -r line; do [[ -n "$line" ]] && rows+=("$line"); done <<< "$prog"
    n=0
    for i in "${!rows[@]}"; do
        line="${rows[$i]}"; rel="${line%%$'\t'*}"; state="${line#*$'\t'}"
        [[ "$rel" != backup && "$state" == pending ]] && _nyia_pc_rel_ok "$rel" && [[ "$rel" != */* ]] || continue
        if [[ -e "$backup/$rel" || -L "$backup/$rel" ]]; then
            # A crash between the rename and the row update: the backup holds it. Never renamed over.
            state=moved
            if [[ -e "$auth/$rel" || -L "$auth/$rel" ]] && ! _nyia_ps_mountpoint_left "$auth/$rel"; then
                kind=1; while [[ -e "$backup/$rel.418-collision-$kind" || -L "$backup/$rel.418-collision-$kind" ]]; do kind=$((kind + 1)); done
                _nyia_ps_hold_under "$a" "$auth" "$rel" && nyia_rename_nofollow "$auth/$rel" "$backup/$rel.418-collision-$kind" || state=pending
            fi
        elif [[ ! -e "$auth/$rel" && ! -L "$auth/$rel" ]]; then
            state=absent
        elif _nyia_ps_hold_under "$a" "$auth" "$rel" && nyia_rename_nofollow "$auth/$rel" "$backup/$rel"; then
            state=moved
        fi
        _nyia_ps_restore_held "$a" "$auth" || n=$((n + 1))
        [[ "$state" == pending ]] && n=$((n + 1))
        rows[$i]="$rel"$'\t'"$state"
        printf '%s\n' "${rows[@]}" | _nyia_ps_progress_write "$home" "$drel" >/dev/null 2>&1 || true
    done
    out="$(printf '%s\n' "${rows[@]}")"$'\n'
    (( n == 0 )) && out+="complete"$'\t'"$(date -u +%Y%m%dT%H%M%SZ)"$'\n'
    printf '%s' "$out" | _nyia_ps_progress_write "$home" "$drel" || { _nyia_ps_warn "cannot update $home/migration-backup/.418-$drel (retried at the next launch)"; return 1; }
    (( n == 0 )) || { _nyia_ps_warn "$n shared $a path(s) could not be moved into $backup (retried at the next launch; this project starts with empty $a history)"; return 1; }
    _nyia_ps_note "Plan 418: shared $a history moved to $backup"
    return 0
}

# _nyia_ps_json_tool — jq, else python3, else nothing (1): the JSON slices then stay pending.
_nyia_ps_json_tool() {
    if command -v jq >/dev/null 2>&1; then echo jq; return 0; fi
    if command -v python3 >/dev/null 2>&1; then echo python3; return 0; fi
    return 1
}

# _nyia_ps_lines_where <tool> <field> <value...> — stdin JSON lines; prints (raw, unchanged) each line
# whose top-level string <field> equals one of the values. A line that does not parse is left out.
_nyia_ps_lines_where() {
    local tool="$1" field="$2"; shift 2
    if [[ "$tool" == jq ]]; then
        # -R: each line as a raw string, printed unchanged (jq -c would re-encode it).
        local vals; vals="$(printf '%s\n' "$@" | jq -R . | jq -sc .)" || return 1
        jq -rR --argjson v "$vals" --arg f "$field" \
            'select((try fromjson catch null) as $o | ($o | type) == "object" and ($o[$f] | type) == "string" and any($v[]; . == $o[$f]))'
        return
    fi
    python3 -I -c '
import json, sys
field = sys.argv[1]; vals = set(sys.argv[2:])
for raw in sys.stdin.buffer:
    line = raw.rstrip(b"\n")
    try:
        o = json.loads(line)
    except Exception:
        continue
    if isinstance(o, dict) and isinstance(o.get(field), str) and o[field] in vals:
        sys.stdout.buffer.write(line + b"\n")
' "$field" "$@"
}

# _nyia_ps_rollouts_for <tool> <backup> <cpath> — "<rel path> TAB <session id>" of each codex rollout
# whose FIRST line is a session-meta record with a cwd exactly <cpath> (parsed, never pattern-matched).
# A malformed first line, another type, or a name with a tab or newline is left out (stays in the backup).
_nyia_ps_rollouts_for() {
    local tool="$1" b="$2" cpath="$3" d
    for d in sessions archived_sessions; do
        [[ -d "$b/$d" && ! -L "$b/$d" ]] || continue
        ( cd -P -- "$b" && find -P "$d" -type f -name '*.jsonl' -exec awk 'FNR == 1 { printf "%s\t%s\n", FILENAME, $0; nextfile }' {} + ) 2>/dev/null
    done | if [[ "$tool" == jq ]]; then
        jq -rR --arg c "$cpath" '(index("\t")) as $i | select($i != null)
            | (.[$i + 1:] | try fromjson catch null) as $o
            | select(($o | type) == "object" and $o.type == "session_meta" and ($o.payload | type) == "object"
                     and ($o.payload.cwd | type) == "string" and $o.payload.cwd == $c)
            | "\(.[:$i])\t\(if ($o.payload.id | type) == "string" then $o.payload.id else "" end)"' 2>/dev/null
    else
        python3 -I -c '
import json, sys
c = sys.argv[1]
for raw in sys.stdin.buffer:
    line = raw.rstrip(b"\n").decode("utf-8", "surrogateescape")
    path, sep, rec = line.partition("\t")
    if not sep:
        continue
    try:
        o = json.loads(rec)
        p = o["payload"] if o.get("type") == "session_meta" else None
    except Exception:
        continue
    if not isinstance(p, dict) or p.get("cwd") != c:
        continue
    i = p.get("id") if isinstance(p.get("id"), str) else ""
    sys.stdout.buffer.write((path + "\t" + i.replace("\t", "").replace("\n", "") + "\n").encode("utf-8", "surrogateescape"))
' "$cpath" 2>/dev/null
    fi
}

# _nyia_ps_stage_file <src_root> <src_rel> <stage> <dst_rel> — one regular file with ONE link (a link, a
# hard link, a FIFO in the backup is never copied) into the staging tree, no-follow.
_nyia_ps_stage_file() {
    [[ -f "$1/$2" && ! -L "$1/$2" ]] && _nyia_single_link "$1/$2" || { _nyia_ps_note "Plan 418: not imported (a link or a hard link): $1/$2"; return 0; }
    [[ "$4" == */* ]] && { ( umask 077; nyia_safe_mkdir_under "$3" "${4%/*}" ) >/dev/null 2>&1 || return 1; }
    _nyia_copy_one_file "$1" "$2" "$3" "$4" 2>/dev/null
}

# _nyia_ps_stage_tree <src_root> <src_rel> <stage> <dst_rel> — every real dir and single-link regular
# file below <src_rel> (find -P: nothing is followed; control characters in names are kept as they are).
_nyia_ps_stage_tree() {
    local sr="$1" srel="$2" st="$3" drel="$4" rel
    [[ -d "$sr/$srel" && ! -L "$sr/$srel" ]] || return 0
    nyia_dirs_are_real_under "$sr" "$srel" >/dev/null 2>&1 || return 1
    ( umask 077; nyia_safe_mkdir_under "$st" "$drel" ) >/dev/null 2>&1 || return 1
    while IFS= read -r -d '' rel; do
        rel="${rel#./}"
        if [[ -d "$sr/$srel/$rel" && ! -L "$sr/$srel/$rel" ]]; then
            ( umask 077; nyia_safe_mkdir_under "$st" "$drel/$rel" ) >/dev/null 2>&1 || return 1
        else
            _nyia_ps_stage_file "$sr" "$srel/$rel" "$st" "$drel/$rel" || return 1
        fi
    done < <(cd -P -- "$sr/$srel" && find -P . -mindepth 1 \( -type d -o -type f \) -print0)
}

# _nyia_ps_merge_lines <leaf_root> <rel> <new_lines_file> <stage> — the existing lines, then the new
# lines not already present (exact byte match per line), staged; moved over the leaf by the caller.
# FILENAME, not NR == FNR: with an empty first file, NR == FNR also holds for the second one.
_nyia_ps_merge_lines() {
    local root="$1" rel="$2" new="$3" st="$4" old
    old="$(mktemp)" || return 1
    if [[ -e "$root/$rel" || -L "$root/$rel" ]]; then
        _nyia_pc_file_ok "$root/$rel" && nyia_safe_read_under "$root" "$rel" > "$old" 2>/dev/null || { rm -f -- "$old"; return 1; }
        [[ ! -s "$old" || "$(tail -c 1 "$old" | od -An -c | tr -d ' ')" == '\n' ]] || printf '\n' >> "$old"
    fi
    { cat -- "$old"; awk -v oldf="$old" 'FILENAME == oldf { seen[$0] = 1; next } !($0 in seen) { seen[$0] = 1; print }' "$old" "$new"; } \
        | ( umask 077; nyia_safe_mkdir_under "$st" .nyia-418-merged && nyia_safe_write_under "$st" ".nyia-418-merged/$rel" ) 2>/dev/null
    local rc=$?
    rm -f -- "$old"
    return "$rc"
}

# _nyia_ps_install_stage <stage> <leaf_root> — move each staged file into the leaves by rename, never
# over an existing entry (a file already there is kept: a retry adds only what is missing; a file-vs-dir
# conflict keeps the existing entry, one verbose note). The merged history is the one exception: it is
# staged at the reserved .nyia-418-merged/ (no backup path can be there: every slice lies below a named
# sub-dir) and replaces <rel>. Review MF-1: a backup file's NAME never decides an overwrite.
_nyia_ps_install_stage() {
    local st="$1" root="$2" rel dst
    if [[ -f "$st/.nyia-418-merged/history.jsonl" && ! -L "$st/.nyia-418-merged/history.jsonl" ]]; then
        dst=history.jsonl
        [[ ! -L "$root/$dst" ]] && { [[ ! -e "$root/$dst" ]] || _nyia_pc_file_ok "$root/$dst"; } || return 1
        nyia_rename_nofollow "$st/.nyia-418-merged/history.jsonl" "$root/$dst" || return 1
    fi
    while IFS= read -r -d '' rel; do
        rel="${rel#./}"
        [[ "$rel" == .nyia-418-merged/* ]] && continue
        if [[ -e "$root/$rel" || -L "$root/$rel" ]]; then
            _nyia_ps_note "Plan 418: kept the existing $root/$rel (the backup copy stays in the backup)"
            continue
        fi
        if [[ "$rel" == */* ]]; then
            if ! nyia_safe_mkdir_under "$root" "${rel%/*}" >/dev/null 2>&1; then
                _nyia_ps_note "Plan 418: kept the existing entry on the way to $root/$rel"
                continue
            fi
        fi
        nyia_rename_nofollow "$st/$rel" "$root/$rel" || return 1
    done < <(cd -P -- "$st" && find -P . -type f -print0)
}

# _nyia_ps_unstage <assistant folder> — remove a staging dir left by a failed import (as an entry, never
# followed). Absent = nothing to do.
_nyia_ps_unstage() {
    [[ -e "$1/.staging-418" || -L "$1/.staging-418" ]] || return 0
    _nyia_pc_delete "$1" "" .staging-418 2>/dev/null || true
}

# _nyia_ps_claude_key <container path> — claude's project dir name: every non-alphanumeric -> '-'.
_nyia_ps_claude_key() { local -x LC_ALL=C; printf '%s\n' "${1//[^A-Za-z0-9]/-}"; }

# _nyia_ps_slice <assistant> <backup> <stage> <cpath> — copy this project's slice into <stage> (laid out
# as the leaves). 0 = complete, 2 = partial (a slice needs a JSON tool that is missing: retried later),
# 1 = failed.
_nyia_ps_slice() {
    local a="$1" b="$2" st="$3" cpath="$4" key f sid tool="" rc=0 rel lines
    local -a sids=()
    tool="$(_nyia_ps_json_tool)" || tool=""
    case "$a" in
        claude)
            key="$(_nyia_ps_claude_key "$cpath")"
            [[ -d "$b/projects/$key" && ! -L "$b/projects/$key" && -d "$b/projects" && ! -L "$b/projects" ]] || return 0
            _nyia_ps_stage_tree "$b" "projects/$key" "$st" "projects/$key" || return 1
            for f in "$b/projects/$key"/*.jsonl; do
                [[ -f "$f" && ! -L "$f" ]] || continue
                sid="${f##*/}"; sid="${sid%.jsonl}"
                [[ "$sid" =~ ^[0-9a-fA-F-]{8,64}$ ]] && sids+=("$sid")
            done
            for sid in ${sids[@]+"${sids[@]}"}; do
                [[ -d "$b/file-history" && ! -L "$b/file-history" ]] && { _nyia_ps_stage_tree "$b" "file-history/$sid" "$st" "file-history/$sid" || return 1; }
                if [[ -d "$b/todos" && ! -L "$b/todos" ]]; then
                    for f in "$b/todos/$sid"-*; do
                        [[ -f "$f" && ! -L "$f" ]] || continue
                        _nyia_ps_stage_file "$b" "todos/${f##*/}" "$st" "todos/${f##*/}" || return 1
                    done
                fi
            done
            if [[ -f "$b/history.jsonl" && ! -L "$b/history.jsonl" ]]; then
                if [[ -z "$tool" ]]; then rc=2
                else
                    lines="$(mktemp)" || return 1
                    nyia_safe_read_under "$b" history.jsonl 2>/dev/null | _nyia_ps_lines_where "$tool" project "$cpath" > "$lines" || { rm -f -- "$lines"; return 1; }
                    _NYIA_PS_LINES="$lines"
                fi
            fi ;;
        codex)
            [[ -n "$tool" ]] || return 2
            # Review SF-2: one pass for every rollout's first line (awk, nextfile) and one parser run,
            # not a reader and a parser per file. The backup is host-only (never mounted): no box can
            # swap a file under it while this runs.
            local path id
            while IFS=$'\t' read -r path id; do
                [[ "$path" == sessions/* || "$path" == archived_sessions/* ]] && _nyia_rel_path_is_clean "$path" || continue
                [[ -f "$b/$path" && ! -L "$b/$path" ]] || continue
                _nyia_ps_stage_file "$b" "$path" "$st" "$path" || return 1
                [[ -n "$id" ]] && sids+=("$id")
            done < <(_nyia_ps_rollouts_for "$tool" "$b" "$cpath")
            if (( ${#sids[@]} )) && [[ -f "$b/history.jsonl" && ! -L "$b/history.jsonl" ]]; then
                lines="$(mktemp)" || return 1
                nyia_safe_read_under "$b" history.jsonl 2>/dev/null | _nyia_ps_lines_where "$tool" session_id "${sids[@]}" > "$lines" || { rm -f -- "$lines"; return 1; }
                _NYIA_PS_LINES="$lines"
            fi ;;
    esac
    return "$rc"
}

# nyia_ps_phase_b <assistant> <auth> <home> <dir rel> <root> <project> — once per project and assistant
# dir, after Phase A is complete: the slice is staged in <root>/<assistant>/.staging-418 (never mounted)
# and moved into the leaves; the mark b:<dir rel> is set only after everything moved. A failure removes
# the staging dir, sets no mark, and is retried (files already in place are kept, none duplicated).
nyia_ps_phase_b() {
    local a="$1" auth="${2%/}" home="${3%/}" drel="$4" root="$5" project="$6" prog backup st cpath rc lf
    _nyia_ps_state_get "$root" "b:$drel" >/dev/null 2>&1 && return 0
    case "$a" in
        opencode|opencodev2) _nyia_ps_state_set "$root" "b:$drel" "fresh $(date -u +%Y%m%dT%H%M%SZ)"; return 0 ;;   # 418-3; 448: new, nothing to move
    esac
    prog="$(_nyia_ps_progress_read "$home" "$drel")" || return 1
    _nyia_ps_progress_field "$prog" complete >/dev/null || return 1    # Phase A first (R7)
    backup="$(_nyia_ps_progress_field "$prog" backup)" || return 1
    [[ "$backup" == "$home/migration-backup/"?* && -d "$backup" && ! -L "$backup" ]] || return 1
    if _nyia_ps_busy "$root/$a"; then
        _nyia_ps_note "Plan 418: a session of this project uses its $a folder: the history import is deferred"
        return 1
    fi
    cpath="$(get_canonical_container_path "$project")" || return 1
    st="$root/$a/.staging-418"
    ( umask 077; nyia_safe_mkdir_under "$root" "$a" ) >/dev/null 2>&1 || return 1
    _nyia_ps_unstage "$root/$a"
    ( umask 077; nyia_safe_mkdir_under "$root/$a" .staging-418 ) >/dev/null 2>&1 || return 1
    rc=0; _NYIA_PS_LINES=""; _nyia_ps_slice "$a" "$backup" "$st" "$cpath" || rc=$?
    lf="$_NYIA_PS_LINES"; _NYIA_PS_LINES=""
    if (( rc != 1 )) && [[ -n "$lf" && -s "$lf" ]]; then
        _nyia_ps_merge_lines "$root/$a" history.jsonl "$lf" "$st" || rc=1
    fi
    [[ -z "$lf" ]] || rm -f -- "$lf"
    (( rc == 1 )) || _nyia_ps_install_stage "$st" "$root/$a" || rc=1
    _nyia_ps_unstage "$root/$a"
    case "$rc" in
        0) _nyia_ps_state_set "$root" "b:$drel" "imported $(date -u +%Y%m%dT%H%M%SZ)" || return 1
           _nyia_ps_note "Plan 418: this project's $a history imported from $backup" ;;
        2) _nyia_ps_note "Plan 418: no jq or python3 on the host: this project's $a history import is pending (retried at the next launch)"
           return 1 ;;
        *) _nyia_ps_warn "this project's $a history could not be imported from $backup (the backup is intact; retried at the next launch)"
           return 1 ;;
    esac
}

# nyia_ps_vibe_import <root> <legacy data dir> — vibe was already per project, in data/<hash>/vibe (rw
# at /data in the box): copied once into <root>/vibe/data; the old dir stays as the backup.
nyia_ps_vibe_import() {
    local root="$1" old="${2%/}" st rc=0
    _nyia_ps_state_get "$root" b:vibe-data >/dev/null 2>&1 && return 0
    # No old data dir named (a direct caller): nothing is marked, the next full launch imports.
    [[ -n "$old" ]] || return 0
    if [[ -d "$old/vibe" && ! -L "$old/vibe" ]]; then
        st="$root/vibe/.staging-418"
        ( umask 077; nyia_safe_mkdir_under "$root" vibe ) >/dev/null 2>&1 || return 1
        _nyia_ps_unstage "$root/vibe"
        ( umask 077; nyia_safe_mkdir_under "$root/vibe" .staging-418 ) >/dev/null 2>&1 || return 1
        _nyia_ps_stage_tree "$old" vibe "$st" data && _nyia_ps_install_stage "$st" "$root/vibe" || rc=1
        _nyia_ps_unstage "$root/vibe"
        (( rc == 0 )) || { _nyia_ps_warn "vibe's project state could not be copied from $old/vibe (kept there; retried at the next launch)"; return 1; }
    fi
    _nyia_ps_state_set "$root" b:vibe-data "imported $(date -u +%Y%m%dT%H%M%SZ)"
}

# _nyia_ps_lock_file <dir> <name> — an flock on <dir>/<name> held by this process (389's rules: a link
# or non-file at the lock path is refused). Sets _NYIA_PS_LOCK_FD.
_NYIA_PS_LOCK_FD=""
_nyia_ps_lock_file() {
    local f="$1/$2" fd w="${NYIA_PC_LOCK_WAIT:-60}"
    [[ "$w" =~ ^[0-9]+$ ]] || w=60
    if [[ -L "$f" ]] || { [[ -e "$f" ]] && [[ ! -f "$f" ]]; }; then return 1; fi
    { exec {fd}<>"$f"; } 2>/dev/null || return 1
    _nyia_pc_flock "$fd" "$w" || { exec {fd}>&-; return 1; }
    _NYIA_PS_LOCK_FD="$fd"
}

# nyia_ps_migrate <assistant> <auth> <home> <root> <project> — the whole migration of this launch,
# under the per-project lock, then the 389 per-assistant lock (always in that order). Quiet; never
# fails the launch (the binds isolate whatever it leaves).
nyia_ps_migrate() {
    local a="$1" auth="${2%/}" home="${3%/}" root="$4" project="$5" drel pfd
    [[ "${NYIA_PS_NO_MIGRATION:-}" == 1 ]] && return 0
    _nyia_ps_lock_file "$root" .nyia-state.lock || { _nyia_ps_note "Plan 418: the project lock is busy: migration deferred"; return 0; }
    pfd="$_NYIA_PS_LOCK_FD"
    if [[ "$a" == vibe ]]; then
        nyia_ps_vibe_import "$root" "${NYIA_PS_LEGACY_DATA_DIR:-}" || true
    elif drel="$(_nyia_ps_dir_rel "$home" "$auth")" && [[ -n "${NYIA_PC_STORE:-}" ]] && _nyia_pc_lock "$NYIA_PC_STORE" 2>/dev/null; then
        nyia_ps_phase_a "$a" "$auth" "$home" "$drel" && nyia_ps_phase_b "$a" "$auth" "$home" "$drel" "$root" "$project" || true
        _nyia_pc_unlock
    fi
    exec {pfd}>&-
    return 0
}
