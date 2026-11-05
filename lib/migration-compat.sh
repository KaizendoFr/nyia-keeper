#!/usr/bin/env bash
# SPDX-License-Identifier: AGPL-3.0-or-later OR Proprietary
# Copyright (c) 2024 Nyia Keeper Contributors
# MIGRATION-COMPAT: remove after v0.2.x
# Contains all "nyarlathotia" references for backward-compat migration.
# This file is excluded from the zero-reference verification gate.

# INTENTIONAL POLICY: Content rewrite updates all old-name references in
# migrated text files. This includes historical references (changelogs, plans).
# Acceptable because these are LLM-consumed files where the current name
# matters more than historical accuracy. Binary files are excluded via
# extension allowlist. Uses portable sed/grep (BSD + GNU compatible).
_migrate_file_contents() {
    local dir="$1"
    local count=0
    # Process substitution (not pipe) so count stays in current shell.
    # Bash + GNU/BSD compatible (not POSIX — uses process substitution + grep --include).
    # --include flags BEFORE path for portability/readability.
    # "|| true" on grep: exit code 1 on no matches is safe under pipefail.
    while IFS= read -r f; do
        # BSD+GNU portable: sed -i.bak + rm .bak
        sed -i.bak 's/NyarlathotIA/Nyia Keeper/g; s/NYARLATHOTIA/NYIAKEEPER/g; s/Nyarlathotia/Nyiakeeper/g; s/nyarlathotia/nyiakeeper/g' "$f"
        rm -f "$f.bak"
        count=$((count + 1))
    done < <(grep -rl --include='*.md' --include='*.conf' --include='*.json' \
        --include='*.yaml' --include='*.yml' --include='*.sh' --include='*.txt' \
        --exclude-dir='plans' \
        'nyarlathotia\|Nyarlathotia\|NyarlathotIA\|NYARLATHOTIA' \
        "$dir" 2>/dev/null || true)
    if [[ $count -gt 0 ]]; then
        echo "[MIGRATION] Updated content in $count file(s)" >&2
    fi
}

# Remove existing marker dir before mv, with safety guards.
# Marker is expendable — just a signal that migration happened.
_remove_marker_if_exists() {
    local marker="$1"
    # Safety: only delete if non-empty var, ends with expected suffix, and is a directory
    if [[ -n "$marker" && "$marker" == *".migrated-to-nyiakeeper" && -d "$marker" ]]; then
        rm -rf "$marker"
    fi
}

# Migrate config dir from old name to new name if needed.
# Called from get_nyiakeeper_home() in common-functions.sh.
# After migration, old dir is renamed to *.migrated-to-nyiakeeper as marker.
migrate_config_dir_if_needed() {
    local new_dir="$1"
    local old_dir="${new_dir/nyiakeeper/nyarlathotia}"
    local marker="${old_dir}.migrated-to-nyiakeeper"

    # No old dir (fresh install or already migrated) → nothing to do
    [[ -d "$old_dir" ]] || return 0

    echo "[MIGRATION] Migrating config: $old_dir -> $new_dir" >&2

    if [[ ! -d "$new_dir" ]]; then
        # New dir absent → rename old to new, then leave marker
        _remove_marker_if_exists "$marker"
        if mv "$old_dir" "$new_dir"; then
            mkdir "$marker"
            _migrate_file_contents "$new_dir"
            echo "[MIGRATION] Complete. Old config dir is now deprecated." >&2
        else
            echo "[MIGRATION] ERROR: Failed to move $old_dir -> $new_dir" >&2
        fi
    else
        # New dir exists (possibly empty skeleton) → merge old into new
        cp -a "$old_dir"/. "$new_dir"/
        _remove_marker_if_exists "$marker"
        if mv "$old_dir" "$marker"; then
            _migrate_file_contents "$new_dir"
            echo "[MIGRATION] Complete. Old config dir is now deprecated." >&2
        else
            echo "[MIGRATION] ERROR: Failed to rename $old_dir to marker" >&2
        fi
    fi
}

# Migrate project tracking dir from .nyarlathotia to .nyiakeeper if needed.
# Called from init_nyiakeeper_dir() in shared.sh, so it runs on EVERY launch.
# After migration, old dir is renamed to *.migrated-to-nyiakeeper as marker.
# Plan 373 FINAL round 2 (R2-MF1): a running session can create .nyarlathotia/ and plant
# links in .nyiakeeper/ (both are in the rw project), so nothing here follows a link:
# a linked dir is refused, the merge copies through the pinned no-follow writers, and an
# existing .nyiakeeper file is never overwritten (target wins, as for the macOS merge).
migrate_project_dir_if_needed() {
    local project_path="$1"
    local new_dir="$project_path/.nyiakeeper"
    local old_dir="$project_path/.nyarlathotia"
    local marker="${old_dir}.migrated-to-nyiakeeper"

    # No old dir (fresh install or already migrated) → nothing to do
    [[ -d "$old_dir" || -L "$old_dir" ]] || return 0
    _legacy_project_dirs_are_safe "$old_dir" "$new_dir" || return 0
    _legacy_need_safe_writer || return 0

    echo "[MIGRATION] Migrating project dir: .nyarlathotia/ -> .nyiakeeper/" >&2
    if [[ ! -e "$new_dir" ]]; then
        _legacy_project_rename "$project_path" "$old_dir" "$new_dir" "$marker"
    else
        _legacy_project_merge "$project_path" "$old_dir" "$marker"
    fi
    return 0
}

# _legacy_project_dirs_are_safe <old> <new> — refuse (warn, migrate nothing) when either dir
# is a link or <new> is not a directory: following one would copy a host dir into the project
# or write the project into a host dir.
_legacy_project_dirs_are_safe() {
    if [[ -L "$1" || -L "$2" ]] || { [[ -e "$2" ]] && [[ ! -d "$2" ]]; }; then
        echo "[MIGRATION] WARNING: $1 or $2 is a link or not a directory; not migrating it" >&2
        return 1
    fi
}

# _legacy_need_safe_writer — the no-follow writers live next to this file (lib/ in the dev
# tree, ~/.local/lib/nyiakeeper/ installed). Without them, do not migrate (fail closed).
_legacy_need_safe_writer() {
    declare -f nyia_copy_tree_under >/dev/null 2>&1 && return 0
    # shellcheck source=/dev/null  # sibling library, resolved at run time
    source "$(dirname "${BASH_SOURCE[0]}")/exclusions-cache-utils.sh" 2>/dev/null \
        && declare -f nyia_copy_tree_under >/dev/null 2>&1 && return 0
    echo "[MIGRATION] WARNING: safe-writer library missing; not migrating .nyarlathotia/" >&2
    return 1
}

# _legacy_project_rename <project> <old> <new> <marker> — <new> is absent: one rename(2),
# which never follows a link that races in at <new> (mv would move INTO its target).
_legacy_project_rename() {
    _remove_marker_if_exists "$4"
    if nyia_rename_nofollow "$2" "$3"; then
        mkdir -- "$4" 2>/dev/null || true
        _legacy_rewrite_contents "$1" ".nyiakeeper"
        echo "[MIGRATION] Complete. Old project dir is now deprecated." >&2
    else
        echo "[MIGRATION] ERROR: Failed to move $2 -> $3" >&2
    fi
}

# _legacy_project_merge <project> <old> <marker> — copy what .nyiakeeper/ lacks, then keep the
# old dir as the marker. A refused path stops the merge and leaves <old> for the user.
_legacy_project_merge() {
    if ! nyia_copy_tree_under "$1" ".nyarlathotia" "$1" ".nyiakeeper" 1; then
        echo "[MIGRATION] ERROR: could not merge $2 safely (a link or non-regular file); left in place" >&2
        return 0
    fi
    _remove_marker_if_exists "$3"
    if nyia_rename_nofollow "$2" "$3"; then
        _legacy_rewrite_contents "$1" ".nyiakeeper"
        echo "[MIGRATION] Complete. Old project dir is now deprecated (existing files were kept)." >&2
    else
        echo "[MIGRATION] ERROR: Failed to rename $2 to marker" >&2
    fi
}

# _legacy_rewrite_contents <project> <rel_dir> — the _migrate_file_contents rename, for a dir a
# session can write: `sed -i` follows a parent swapped for a link, so each candidate (grep -r
# does not follow links it meets) is read and rewritten through the pinned no-follow helpers.
_legacy_rewrite_contents() {
    local root="$1" base="$2" f rel count=0
    while IFS= read -r -d '' f; do
        rel="${f#"$root"/}"
        _legacy_rewrite_one "$root" "$rel" && count=$((count + 1))
    done < <(grep -rlZ --include='*.md' --include='*.conf' --include='*.json' \
        --include='*.yaml' --include='*.yml' --include='*.sh' --include='*.txt' \
        --exclude-dir='plans' \
        'nyarlathotia\|Nyarlathotia\|NyarlathotIA\|NYARLATHOTIA' "$root/$base" 2>/dev/null || true)
    [[ $count -gt 0 ]] && echo "[MIGRATION] Updated content in $count file(s)" >&2
    return 0
}

# _legacy_rewrite_one <root> <rel> — 0 when the file was rewritten.
_legacy_rewrite_one() {
    local tmp rc=1
    tmp="$(mktemp)" || return 1
    if nyia_safe_read_under "$1" "$2" > "$tmp" 2>/dev/null; then
        sed 's/NyarlathotIA/Nyia Keeper/g; s/NYARLATHOTIA/NYIAKEEPER/g; s/Nyarlathotia/Nyiakeeper/g; s/nyarlathotia/nyiakeeper/g' \
            "$tmp" | nyia_safe_write_under "$1" "$2" && rc=0
    fi
    rm -f -- "$tmp"
    return "$rc"
}

# Migrate macOS ~/Library/Application Support/nyiakeeper → ~/.config/nyiakeeper.
# OS-agnostic function: caller gates on Darwin and passes source/target paths.
# Rule: target wins — existing target files are never overwritten.
# Source files preserved in marker dir for manual reconciliation.
# MIGRATION-COMPAT: remove after v0.2.x
migrate_macos_library_path() {
    local source_dir="$1"
    local target_dir="$2"
    local marker="${source_dir}.migrated-from-library"

    # Already migrated (marker exists) or no source → nothing to do
    [[ -d "$marker" ]] && return 0
    [[ -d "$source_dir" ]] || return 0

    echo "[MIGRATION] Migrating macOS Library path: $source_dir -> $target_dir" >&2

    if [[ ! -d "$target_dir" ]]; then
        # Target absent → move source to target, leave marker
        mkdir -p "$(dirname "$target_dir")"
        if mv "$source_dir" "$target_dir"; then
            mkdir "$marker"
            echo "[MIGRATION] Complete. Old Library path migrated." >&2
        else
            echo "[MIGRATION] ERROR: Failed to move $source_dir -> $target_dir" >&2
        fi
    else
        # Both exist → merge with target-wins rule (file-level no-clobber)
        # Copy only files/dirs that don't exist at target
        if command -v rsync &>/dev/null; then
            rsync -a --ignore-existing "$source_dir/" "$target_dir/"
        else
            # Fallback: manual file-by-file copy
            find "$source_dir" -maxdepth 1 -mindepth 1 | while IFS= read -r item; do
                local name
                name=$(basename "$item")
                if [[ ! -e "$target_dir/$name" ]]; then
                    cp -a "$item" "$target_dir/$name"
                fi
            done
        fi
        if mv "$source_dir" "$marker"; then
            echo "[MIGRATION] Complete. Old Library path merged (target wins)." >&2
        else
            echo "[MIGRATION] ERROR: Failed to rename $source_dir to marker" >&2
        fi
    fi
}

# (Plan 392: repair_legacy_prompt_symlinks is gone; the container's session-cleanup.sh removes the old
# .nyarlathotia/<cli>/<NAME>.md root links, and the host no longer creates any root link.)

export -f _migrate_file_contents _remove_marker_if_exists \
    migrate_config_dir_if_needed migrate_project_dir_if_needed \
    _legacy_project_dirs_are_safe _legacy_need_safe_writer _legacy_project_rename \
    _legacy_project_merge _legacy_rewrite_contents _legacy_rewrite_one \
    migrate_macos_library_path

# === Plan 419: openai-codex.conf -> codex.conf, once, silently ===
# _nyia_mig_flock <fd> <seconds> — an exclusive flock(2) on <fd>: flock(1), else perl on the same fd
# (the method of _nyia_pc_flock, without its note: this migration never prints). rc 1 = not taken.
_nyia_mig_flock() {
    if type -P flock >/dev/null 2>&1; then
        flock -w "$2" "$1" 2>/dev/null
        return
    fi
    type -P perl >/dev/null 2>&1 || return 1
    perl -MFcntl=:flock -e 'open(my $f, ">&=", $ARGV[0]) or exit 1;
        for (0 .. $ARGV[1] * 10) { exit 0 if flock($f, LOCK_EX | LOCK_NB); select(undef, undef, undef, 0.1) } exit 1' "$1" "$2" 2>/dev/null
}

# _nyia_mig_regular_single <file> — a regular file, not a link, one hard link (find -links is POSIX).
_nyia_mig_regular_single() {
    [[ ! -L "$1" && -f "$1" ]] || return 1
    [[ -z "$(find "$1" -prune -links +1 -print 2>/dev/null)" ]] && [[ -n "$(find "$1" -prune -links 1 -print 2>/dev/null)" ]]
}

# migrate_legacy_codex_conf <config_dir> <home> <profile> — Plan 419. A hand-made legacy
# <config_dir>/openai-codex.conf is backed up to <home>/migration-backup/<UTC>/<profile>/ (0700 dirs,
# 0600 copy, checked with cmp), then: codex.conf absent -> ONE rename(2) to codex.conf (same inode,
# mode kept); both present -> codex.conf kept, ONE unlink of the old file. Serialized by a flock on
# <home>/.migration.lock (5 s). No-follow, fail closed: any link, non-regular file, second hard link
# or failed step -> rc 1 with both files exactly as they were (a backup written so far may stay).
# rc 0 = migrated or nothing to do. It NEVER prints: the launch call site owns the one warning.
# Threat model (R0): these paths are host-only (no box mounts them); a same-uid writer outside Nyia
# is out of scope (it could write codex.conf directly).
migrate_legacy_codex_conf() {
    local cdir="${1:-}" home="${2:-}" profile="${3:-default}"
    [[ -e "$cdir/openai-codex.conf" || -L "$cdir/openai-codex.conf" ]] || return 0
    (
        LC_ALL=C
        umask 077
        old="$cdir/openai-codex.conf" new="$cdir/codex.conf" lock="$home/.migration.lock"
        [[ -n "$home" && "$profile" =~ ^[A-Za-z0-9._-]+$ && "$profile" != . && "$profile" != .. ]] || exit 1
        [[ ! -L "$home" && -d "$home" ]] || exit 1
        [[ ! -L "$lock" ]] && { [[ ! -e "$lock" ]] || [[ -f "$lock" ]]; } || exit 1
        { exec 9<>"$lock"; } 2>/dev/null || exit 1
        _nyia_mig_flock 9 5 || exit 1
        # Under the lock: another launch may have migrated meanwhile.
        [[ -e "$old" || -L "$old" ]] || exit 0
        [[ ! -L "$cdir" && -d "$cdir" ]] || exit 1
        _nyia_mig_regular_single "$old" || exit 1
        both=""
        if [[ -e "$new" || -L "$new" ]]; then
            _nyia_mig_regular_single "$new" || exit 1
            both=1
        fi
        # Backup first.
        bk="$home/migration-backup"
        if [[ -e "$bk" || -L "$bk" ]]; then
            [[ ! -L "$bk" && -d "$bk" && -O "$bk" ]] || exit 1
            chmod 700 "$bk" || exit 1
        else
            mkdir -m 700 "$bk" || exit 1
        fi
        ts="$(date -u +%Y%m%dT%H%M%SZ)" || exit 1
        [[ "$ts" =~ ^[0-9]{8}T[0-9]{6}Z$ ]] || exit 1
        dir=""
        for s in "" -2 -3 -4 -5 -6 -7 -8 -9; do
            [[ -L "$bk/$ts$s" ]] && exit 1             # a link is a failure, never the next suffix
            [[ -e "$bk/$ts$s" ]] && continue
            mkdir -m 700 "$bk/$ts$s" || exit 1
            dir="$bk/$ts$s"
            break
        done
        [[ -n "$dir" && ! -L "$dir" && -d "$dir" && -O "$dir" ]] || exit 1
        # From here a failure removes this attempt's <UTC> dir (made above, under the lock): a lasting
        # failure must not leave one more copy of a file that may hold an API key at every call.
        _fail() { rm -rf -- "$dir"; exit 1; }
        mkdir -m 700 "$dir/$profile" || _fail
        [[ ! -L "$dir/$profile" && -d "$dir/$profile" ]] || _fail
        copy="$dir/$profile/openai-codex.conf"
        cp -- "$old" "$copy" || _fail
        chmod 600 "$copy" || _fail
        cmp -s -- "$old" "$copy" || _fail
        # Then the ONE step that changes <config_dir>.
        if [[ -n "$both" ]]; then
            rm -f -- "$old" || _fail
            [[ ! -e "$old" && ! -L "$old" ]] || _fail
        elif declare -f nyia_rename_nofollow >/dev/null 2>&1; then
            nyia_rename_nofollow "$old" "$new" || _fail
        else
            mv -T -- "$old" "$new" 2>/dev/null \
                || perl -e 'rename($ARGV[0], $ARGV[1]) or exit 1' -- "$old" "$new" 2>/dev/null || _fail
        fi
        exit 0
    ) >/dev/null 2>&1
}
