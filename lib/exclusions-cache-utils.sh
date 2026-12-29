#!/usr/bin/env bash
# SPDX-License-Identifier: AGPL-3.0-or-later OR Proprietary
# Copyright (c) 2024 Nyia Keeper Contributors
# Cache utilities for exclusions system
# Writes the list of hidden paths that the container reads. A launch never takes its mounts from it (Plan 498 R1c).

# The exact last line of every cache body (Plan 373): a body without it is torn.
NYIA_CACHE_END_MARKER="# END"

# How many folder levels the exclusion scan looks at when EXCLUSION_MAX_DEPTH is not set: the one default for the scan, the
# search for nested projects and the audit.
# shellcheck disable=SC2034  # read by mount-exclusions.sh, project-trust.sh and exclusions-audit.sh
EXCLUSION_DEFAULT_MAX_DEPTH=12

# === SAFE HOST WRITES UNDER .nyiakeeper/ (Plan 373, R0) ===
# WHY: the project is mounted read-write into every container, so any path under
# .nyiakeeper/ may be a container-planted symlink, FIFO, dir or device node. A plain
# `>` follows a link and can overwrite a host file (N10: a symlinked cache turned the
# next launch into a write to ~/.bashrc). A temp file + rename is no better: the temp
# can be swapped between the two, and a rename detaches the containers' live binds
# (N12). So a body is streamed through ONE no-follow, non-blocking open, which
# rewrites an existing regular file in place (same inode) or creates an absent one.

# Probe once per process for a no-follow writer: GNU dd, else perl, else none.
_nyia_probe_nofollow_writer() {
    [[ -n "${_NYIA_NOFOLLOW_WRITER:-}" ]] && return 0
    if dd if=/dev/null of=/dev/null oflag=nofollow,nonblock status=none 2>/dev/null; then
        _NYIA_NOFOLLOW_WRITER="dd"
    elif perl -MFcntl -e 'exit(defined(&O_NOFOLLOW) ? 0 : 1)' 2>/dev/null; then
        _NYIA_NOFOLLOW_WRITER="perl"
    else
        _NYIA_NOFOLLOW_WRITER="none"
    fi
    return 0
}

# perl fallback (macOS ships perl, its dd has no oflag=nofollow). The fstat after the
# open also refuses a device node that raced in after the shell's pre-check.
_nyia_perl_nofollow_write() {
    perl -MFcntl -e '
        my $t = shift;
        sysopen(my $f, $t, O_WRONLY | O_CREAT | O_NOFOLLOW | O_NONBLOCK, 0666) or exit 1;
        -f $f or exit 1;
        truncate($f, 0) or exit 1;
        binmode STDIN; binmode $f;
        my $buf;
        while (1) {
            my $n = sysread(STDIN, $buf, 65536);
            defined $n or exit 1;          # a read error is a failure, not a short file
            last if $n == 0;
            my $off = 0;
            while ($off < $n) {
                my $w = syswrite($f, $buf, $n - $off, $off);
                defined $w or exit 1;
                $off += $w;
            }
        }
        close $f or exit 1;' "$1"
}

# nyia_safe_write_file <target> [label]  (body on stdin)
# Protects the LAST path component only: callers writing under a project use
# nyia_safe_write_under, which also refuses a linked parent. [label] names the file
# in messages (the pinned-dir writer opens "./name").
# Returns 0 on success, 1 when the target is unsafe or the open failed, 2 on usage
# error, 3 when no no-follow tool exists (the caller decides: skip or error).
nyia_safe_write_file() {
    local target="${1:-}" label="${2:-${1:-}}"
    [[ -n "$target" ]] || { echo "nyia_safe_write_file: missing target" >&2; return 2; }
    # The shell check gives a clear message; the open below is what closes the race.
    if [[ -L "$target" ]] || { [[ -e "$target" ]] && [[ ! -f "$target" ]]; }; then
        echo "Nyia Keeper: refusing to write $(nyia_show_config_text "$label"): it is a symlink or not a regular file" >&2
        return 1
    fi
    _nyia_nofollow_write "$target" "$label"
}

# _nyia_nofollow_write <target> <label>  (body on stdin) — the ONE open: no-follow
# (a link at the leaf -> ELOOP) and non-blocking (a FIFO -> ENXIO, never a hang).
# Assumption (documented): GNU dd has no post-open fstat, so a device node that races
# in after the shell check would be opened; that needs CAP_MKNOD in the container
# (the images run as `node`). The perl path refuses it with `-f` after the open.
_nyia_nofollow_write() {
    _nyia_probe_nofollow_writer
    case "$_NYIA_NOFOLLOW_WRITER" in
        dd)   dd of="$1" oflag=nofollow,nonblock status=none 2>/dev/null ;;
        perl) _nyia_perl_nofollow_write "$1" 2>/dev/null ;;
        *)    echo "Nyia Keeper: cannot write $2 safely: needs GNU dd (oflag=nofollow) or perl" >&2
              return 3 ;;
    esac || { echo "Nyia Keeper: refusing to write $2: the no-follow open failed" >&2; return 1; }
}

# === SAFE PATHS BELOW A PROJECT ROOT (Plan 373, phase-A review MF-1) ===
# WHY: O_NOFOLLOW guards only the last component. A container can replace any
# directory between the project root and the target with a link
# (.nyiakeeper/claude -> ~/.claude, VERIFIED), and the write then lands on the host.
# So a write under a project walks every component below the root (no link, must be
# a directory), then pins the parent as the working directory of a subshell, checks
# its physical path, and opens "./name" from there.

# _nyia_rel_path_is_clean <rel> — refuse empty, ".", ".." and absolute components.
_nyia_rel_path_is_clean() {
    case "/${1:-}/" in
        //|*//*|*/./*|*/../*) return 1 ;;
    esac
    return 0
}

# _nyia_check_root_and_rel <root> <rel> — usage checks shared by the *_under helpers.
_nyia_check_root_and_rel() {
    [[ -n "${1:-}" && -d "$1" ]] || { echo "Nyia Keeper: refusing to write under '$(nyia_show_config_text "${1:-}")': not a directory" >&2; return 1; }
    _nyia_rel_path_is_clean "${2:-}" || { echo "Nyia Keeper: refusing unsafe path '$(nyia_show_config_text "${2:-}")' under $(nyia_show_config_text "$1")" >&2; return 2; }
}

# _nyia_walk_dirs <root> <rel_dir> <create:0|1> — visit each component of <rel_dir>
# below <root>. Each must be a real directory (not a link); create=1 makes an absent
# one first (one level at a time, never `mkdir -p`, which follows links).
_nyia_walk_dirs() {
    local cur="$1" rest="$2" create="$3" comp
    while [[ -n "$rest" ]]; do
        comp="${rest%%/*}"
        if [[ "$rest" == */* ]]; then rest="${rest#*/}"; else rest=""; fi
        cur="$cur/$comp"
        if [[ "$create" == 1 ]]; then
            nyia_safe_mkdir_control_dir "$cur" || return 1
        elif [[ -L "$cur" || ! -d "$cur" ]]; then
            echo "Nyia Keeper: refusing to use $(nyia_show_config_text "$cur"): it is a symlink, missing, or not a directory" >&2
            return 1
        fi
    done
}

# _nyia_write_in_pinned_dir <dir> <expected_physical_dir> <name> <label>  (stdin body)
# WHY a subshell + cd: once the working directory IS the checked directory, a later
# swap of a path component cannot redirect the open of "./name" (resolved from the
# working directory, not from the path). The physical path (external pwd = getcwd)
# is checked AFTER the cd, so a swap between the walk and the cd is refused.
# Residual race (documented, accepted): a checked directory that the container renames
# after the cd keeps receiving the write, but it is still inside the project mount (a
# rename cannot cross a bind mount: EXDEV), so the write never reaches a host file.
_nyia_write_in_pinned_dir() {
    (
        nyia_pinned_cd "$1" "$2" || {
            echo "Nyia Keeper: refusing to write $(nyia_show_config_text "$4"): a parent directory moved or is a link" >&2; exit 1; }
        nyia_safe_write_file "./$3" "$4"
    )
}

# nyia_pinned_cd <dir> <expected_physical_dir> — cd into <dir>, then refuse unless its
# physical path (external pwd = getcwd, not bash's remembered path) is <expected>.
# Call it in a subshell: from then on the working directory pins the checked dir.
nyia_pinned_cd() {
    cd -P -- "${1:-/nonexistent}" 2>/dev/null || return 1
    [[ "$(env pwd -P 2>/dev/null)" == "${2:-}" ]]
}

# nyia_physical_path <dir> — the physical path of an existing directory.
nyia_physical_path() {
    (cd -P -- "${1:-/nonexistent}" 2>/dev/null && env pwd -P)
}

# nyia_dirs_are_real_under <root> <rel_dir> — 0 when every component of <rel_dir>
# exists, is a directory and is not a link (read-only check).
nyia_dirs_are_real_under() {
    _nyia_check_root_and_rel "${1:-}" "${2:-}" || return $?
    _nyia_walk_dirs "$1" "$2" 0
}

# nyia_rename_nofollow <src> <dst> — rename(2), which never follows a link at <dst>
# (`mv src dir-link` would move INTO the link's target). GNU `mv -T`, else perl, else
# refuse (fail closed).
nyia_rename_nofollow() {
    mv -T -- "$1" "$2" 2>/dev/null && return 0
    perl -e 'rename($ARGV[0], $ARGV[1]) or exit 1' -- "$1" "$2" 2>/dev/null
}

# nyia_safe_write_under <root> <rel>  (body on stdin) — the write for every host file
# under a project: refuses a link or non-directory in ANY component of <rel>, and a
# link at the leaf. Same return codes as nyia_safe_write_file.
nyia_safe_write_under() {
    local root="${1:-}" rel="${2:-}" dir="" canon
    _nyia_check_root_and_rel "$root" "$rel" || return $?
    [[ "$rel" == */* ]] && dir="${rel%/*}"
    _nyia_walk_dirs "$root" "$dir" 0 || return 1
    canon="$(nyia_physical_path "$root")" || return 1
    _nyia_write_in_pinned_dir "$root${dir:+/$dir}" "$canon${dir:+/$dir}" "${rel##*/}" "$root/$rel"
}

# nyia_safe_mkdir_under <root> <rel_dir> — `mkdir -p` below <root> that never follows
# a link and refuses a non-directory at any level.
nyia_safe_mkdir_under() {
    _nyia_check_root_and_rel "${1:-}" "${2:-}" || return $?
    _nyia_walk_dirs "$1" "$2" 1
}

# nyia_safe_write_control_path <path>  (body on stdin) — nyia_safe_write_under for a
# caller that holds only the full path: the root is the part before the first
# ".nyiakeeper" component (the project). A path with no such component is split at
# its directory (leaf-only check). Parameter expansion only: a name may hold a newline.
nyia_safe_write_control_path() {
    local root rel
    _nyia_split_control_path "${1:-}"
    nyia_safe_write_under "${root:-/}" "$rel"
}

# nyia_safe_read_control_path <path> — the read of the same path: a regular file, no link at any level.
nyia_safe_read_control_path() {
    local root rel
    _nyia_split_control_path "${1:-}"
    nyia_safe_read_under "${root:-/}" "$rel"
}

# _nyia_split_control_path <path> — sets root and rel of the caller: the guarded project and the path below it.
_nyia_split_control_path() {
    local p="$1"
    case "$p" in
        .nyiakeeper/*)   root="."; rel="$p" ;;
        */.nyiakeeper/*) root="${p%%/.nyiakeeper/*}"; rel=".nyiakeeper/${p#*/.nyiakeeper/}" ;;
        */*)             root="${p%/*}"; rel="${p##*/}" ;;
        *)               root="."; rel="$p" ;;
    esac
}

# nyia_safe_read_file <path> — print a regular file's content, never following a link
# and never blocking on a FIFO (a planted FIFO would hang the launch). 1 = unsafe/unread.
nyia_safe_read_file() {
    local path="${1:-}"
    [[ -f "$path" && ! -L "$path" ]] || return 1
    _nyia_probe_nofollow_writer
    case "$_NYIA_NOFOLLOW_WRITER" in
        dd)   dd if="$path" iflag=nofollow,nonblock status=none 2>/dev/null ;;
        perl) perl -MFcntl -e 'sysopen(my $f, $ARGV[0], O_RDONLY | O_NOFOLLOW | O_NONBLOCK) or exit 1;
                  -f $f or exit 1; binmode $f; binmode STDOUT; print while <$f>;' "$path" 2>/dev/null ;;
        *)    return 1 ;;
    esac
}

# nyia_safe_mkdir_control_dir <dir> — create ONE directory level (no -p: the parent is
# the guarded project) and refuse a symlinked or non-directory result.
nyia_safe_mkdir_control_dir() {
    local dir="${1:-}"
    [[ -n "$dir" ]] || { echo "nyia_safe_mkdir_control_dir: missing dir" >&2; return 2; }
    if [[ ! -L "$dir" && ! -e "$dir" ]]; then
        mkdir -- "$dir" 2>/dev/null || true
    fi
    # Nothing there after mkdir: the parent refused it (QA SF-3: it is not a link).
    if [[ ! -L "$dir" && ! -e "$dir" ]]; then
        echo "Nyia Keeper: cannot create $(nyia_show_config_text "$dir") (its parent is not writable)" >&2
        return 1
    fi
    if [[ -L "$dir" || ! -d "$dir" ]]; then
        echo "Nyia Keeper: refusing to use $(nyia_show_config_text "$dir"): it is a symlink or not a directory" >&2
        return 1
    fi
}

# nyia_copy_control_file <src> <dst> — copy a regular, non-symlinked file through the
# safe writer (<dst> via nyia_safe_write_control_path: no linked parent either). A
# symlinked source would copy a host file into the project (readable by the
# container), so it is refused too. WHY the temp: the source is read ONCE through the
# no-follow, non-blocking reader (review SF-3: a check-then-`<` read could be swapped
# for a FIFO, a hang, or a link, a host-file leak). The host-private temp keeps a
# failed read from truncating <dst>, and stays binary-safe (the git index).
nyia_copy_control_file() {
    local src="$1" dst="$2" tmp rc=0
    if [[ -L "$src" || ! -f "$src" ]]; then
        echo "Nyia Keeper: refusing to copy $(nyia_show_config_text "$src"): it is a symlink or not a regular file" >&2
        return 1
    fi
    tmp="$(mktemp)" || return 1
    if nyia_safe_read_file "$src" > "$tmp"; then
        nyia_safe_write_control_path "$dst" < "$tmp" || rc=$?
    else
        echo "Nyia Keeper: refusing to copy $(nyia_show_config_text "$src"): it could not be read safely" >&2
        rc=1
    fi
    rm -f -- "$tmp"
    return "$rc"
}

# === SAFE TREE COPY BELOW A PROJECT ROOT (Plan 373 FINAL round 2, R2-MF1 + SF) ===
# WHY: `cp -a` writes through a leaf link that points to an existing file and copies a
# source link as a link (VERIFIED: the legacy merge wrote project content into a host
# file). Here every read and every write is pinned and no-follow at every component.

# nyia_safe_read_under <root> <rel> — print a regular file below <root>. Refuses a link or a
# non-directory at any component and a link at the leaf; the read opens "./name" from the
# pinned parent, so a parent swapped for a link after the walk is refused (no host file leaks in).
nyia_safe_read_under() {
    local root="${1:-}" rel="${2:-}" dir="" canon
    _nyia_check_root_and_rel "$root" "$rel" || return $?
    [[ "$rel" == */* ]] && dir="${rel%/*}"
    _nyia_walk_dirs "$root" "$dir" 0 || return 1
    canon="$(nyia_physical_path "$root")" || return 1
    (
        nyia_pinned_cd "$root${dir:+/$dir}" "$canon${dir:+/$dir}" || exit 1
        nyia_safe_read_file "./${rel##*/}"
    )
}

# _nyia_single_link <file> — 0 when <file> has exactly one hard link. `find -links` is
# POSIX (GNU `stat -c %h` and BSD `stat -f %l` differ). A find error is "not single":
# fail closed.
_nyia_single_link() {
    local out
    out="$(find "$1" -prune -links +1 -print 2>/dev/null)" || return 1
    [[ -z "$out" ]]
}

# nyia_safe_read_control_under <root> <rel> [max_bytes] — P1 for a control file (Plan 342), default
# cap 64 KiB. nyia_safe_read_under, plus: a second hard link is refused (a link check passes it, and
# a container can write through the other name), and so is a size over the cap. Prints nothing
# unless everything passed: the caller never sees part of a refused file. WHY ulimit: the size is
# measured on the temp, so a huge planted file would first fill the disk. The reader dies near the cap.
nyia_safe_read_control_under() {
    local root="${1:-}" rel="${2:-}" max="${3:-65536}" tmp size rc=0
    tmp="$(mktemp)" || return 1
    ( ulimit -f $(( max / 1024 + 1 )); nyia_safe_read_under "$root" "$rel" > "$tmp" ) 2>/dev/null || rc=1
    if [[ "$rc" -eq 0 ]]; then
        size="$(wc -c < "$tmp")" || rc=1
        [[ "$rc" -eq 0 && "$size" -le "$max" ]] || rc=1
        _nyia_single_link "$root/$rel" || rc=1
    fi
    [[ "$rc" -ne 0 ]] || cat -- "$tmp"
    rm -f -- "$tmp"
    return "$rc"
}

# _nyia_path_absent <root> <rel> — 0 only when <rel> plainly does not exist below <root>: walking the
# components one by one, each tested with -L BEFORE -e, a missing component is met with no link before it.
# A link (dangling or not), a leaf that is not what a file read needs, or a component that cannot be
# inspected (parent not readable or not searchable) is NOT absent. It only picks a message and whether a
# fallback file is tried; it never reads content (Plan 469). Bash has no descriptor-relative walk: a path
# changed between this walk and the read can only change which message is shown, because the content
# only ever comes from the reader.
_nyia_path_absent() {
    local cur="${1:-}" rest="${2:-}" comp
    [[ -d "$cur" ]] || return 1
    while [[ -n "$rest" ]]; do
        comp="${rest%%/*}"
        if [[ "$rest" == */* ]]; then rest="${rest#*/}"; else rest=""; fi
        cur="$cur/$comp"
        [[ ! -L "$cur" ]] || return 1
        if [[ -e "$cur" ]]; then
            [[ -n "$rest" && -d "$cur" ]] || return 1
            continue
        fi
        [[ -r "${cur%/*}" && -x "${cur%/*}" ]] || return 1
        return 0
    done
    return 1
}

# nyia_read_control_classified <root> <rel> [max_bytes] — Plan 469: the reader above, with the outcome
# told apart. Returns 0 (accepted: the reader's own status, an empty file included; its bytes are printed),
# 2 (absent: nothing there, silent) or 1 (refused: something is there and was not accepted). The reader
# runs FIRST; classification happens only after a non-zero status and never leads to another read.
nyia_read_control_classified() {
    local root="${1:-}" rel="${2:-}" max="${3:-65536}"
    nyia_safe_read_control_under "$root" "$rel" "$max" 2>/dev/null && return 0
    _nyia_path_absent "$root" "$rel" && return 2
    return 1
}

# nyia_safe_read_project_conf <path> — P1 for a caller holding only the full path of a project-side
# conf. WHY the LAST .nyiakeeper component: only what is below the project is walked, and a project may
# itself live under some other .nyiakeeper dir. A refusal is "file absent" plus one verbose line (R2).
nyia_safe_read_project_conf() {
    local p="${1:-}" root rel
    case "$p" in
        .nyiakeeper/*)   root="."; rel="$p" ;;
        */.nyiakeeper/*) root="${p%/.nyiakeeper/*}"; rel=".nyiakeeper/${p##*/.nyiakeeper/}" ;;
        */*)             root="${p%/*}"; rel="${p##*/}" ;;
        *)               root="."; rel="$p" ;;
    esac
    nyia_safe_read_control_under "${root:-/}" "$rel" 2>/dev/null && return 0
    declare -f print_verbose >/dev/null 2>&1 \
        && print_verbose "Ignoring project config $p: a link, a second hard link, oversized or unreadable"
    return 1
}

# _nyia_copy_one_file <src_root> <src_rel> <dst_root> <dst_rel> — one pinned read into a
# host-private temp, one pinned no-follow write. A source others cannot read is written with
# umask 077 (cp -a kept modes; a credential must not become world-readable).
_nyia_copy_one_file() {
    local tmp rc=0 mask=022
    [[ -n "$(find "$1/$2" -prune -perm -004 2>/dev/null)" ]] || mask=077
    tmp="$(mktemp)" || return 1
    if nyia_safe_read_under "$1" "$2" > "$tmp"; then
        ( umask "$mask"; nyia_safe_write_under "$3" "$4" < "$tmp" ) || rc=1
    else
        echo "Nyia Keeper: refusing to copy $(nyia_show_config_text "$1/$2"): it could not be read safely" >&2
        rc=1
    fi
    rm -f -- "$tmp"
    return "$rc"
}

# nyia_copy_tree_under <src_root> <src_rel> <dst_root> <dst_rel> [noclobber]
# Copy the real directories and regular files below <src_root>/<src_rel>. Links, FIFOs and
# devices in the source are skipped, never followed (find -P). noclobber=1 keeps an existing
# destination entry, a link included (the merge must not replace a control file a session
# cannot edit). Stops at the first refused path: 1 (fail closed).
nyia_copy_tree_under() {
    local sr="$1" srel="$2" dr="$3" drel="$4" noclobber="${5:-0}" rel
    nyia_dirs_are_real_under "$sr" "$srel" || return 1
    nyia_safe_mkdir_under "$dr" "$drel" || return 1
    while IFS= read -r -d '' rel; do
        rel="${rel#./}"
        if [[ -d "$sr/$srel/$rel" && ! -L "$sr/$srel/$rel" ]]; then
            nyia_safe_mkdir_under "$dr" "$drel/$rel" || return 1
        elif [[ "$noclobber" == 1 ]] && [[ -e "$dr/$drel/$rel" || -L "$dr/$drel/$rel" ]]; then
            echo "Nyia Keeper: kept the existing $(nyia_show_config_text "$dr/$drel/$rel")" >&2
        else
            _nyia_copy_one_file "$sr" "$srel/$rel" "$dr" "$drel/$rel" || return 1
        fi
    done < <(cd -P -- "$sr/$srel" && find . -mindepth 1 \( -type d -o -type f \) -print0)
}

# _nyia_canonical_path <path> — the physical path of <path>, which may not exist yet
# (resolved from its deepest existing ancestor).
_nyia_canonical_path() {
    local p="$1" tail=""
    while [[ ! -d "$p" ]]; do
        [[ "$p" == */* ]] || { p="."; break; }
        tail="/${p##*/}$tail"
        p="${p%/*}"
        [[ -n "$p" ]] || p="/"
    done
    p="$(nyia_physical_path "$p")" || return 1
    printf '%s%s\n' "${p%/}" "$tail"
}

# _nyia_path_is_inside <path> <dir>... — 0 when <path> is one of the dirs or below it.
# An unresolvable path counts as inside (fail closed).
_nyia_path_is_inside() {
    local c d g
    c="$(_nyia_canonical_path "$1")" || return 0
    shift
    for g in "$@"; do
        [[ -n "$g" ]] || continue
        d="$(_nyia_canonical_path "$g")" || return 0
        [[ "$c" == "$d" || "$c" == "${d%/}/"* ]] && return 0
    done
    return 1
}

# _nyia_prepare_run_dir <dir> — create it 0700 and refuse a link or a foreign owner.
_nyia_prepare_run_dir() {
    local run="$1"
    if [[ ! -d "$run" ]]; then
        (umask 077 && mkdir -p -- "$run") 2>/dev/null || true
    fi
    if [[ -L "$run" || ! -d "$run" || ! -O "$run" ]]; then
        echo "Nyia Keeper: host run dir $run is missing, a symlink, or not owned by you" >&2
        return 1
    fi
    chmod 700 "$run" 2>/dev/null || true
}

# nyia_host_run_dir [mounted_dir]... — the host-private run dir (0700) that holds the
# stub sources and the cache locks, printed on success. It must not lie inside any
# directory being mounted (review SF-1, VERIFIED: NYIAKEEPER_HOME = the project put
# the stub sources in the container's view, where a swap for a link turns every
# "stub" bind into a bind of the link's target). WHY relocate rather than refuse: a
# project at $HOME or a Nyia home inside the project is supported; the first
# candidate outside every mounted dir wins, and only when none is left is it refused.
# WHY $HOME first, not $XDG_RUNTIME_DIR: the stub sources are bind-mount sources, and
# Docker Desktop shares paths under $HOME by default; the $TMPDIR fallback is where
# the stubs lived before Plan 373.
nyia_host_run_dir() {
    local run
    while IFS= read -r run; do
        _nyia_path_is_inside "$run" "$@" && continue
        # An unusable candidate (unwritable HOME, a planted link, a foreign owner) is
        # skipped, not fatal: the next one is checked the same way (QA SF-2: before
        # Plan 373 the stubs were in /tmp and an odd HOME never blocked a launch).
        _nyia_prepare_run_dir "$run" 2>/dev/null || continue
        printf '%s\n' "$run"
        return 0
    done < <(_nyia_run_dir_candidates)
    echo "Nyia Keeper: no usable host run dir outside the mounted directories ($*); set NYIAKEEPER_HOME to a private dir outside them" >&2
    return 1
}

# nyia_host_sink_is_exposed <events dir> <dir>... — 0 when any <dir> equals, contains or lies inside the
# host events dir (<host run dir>/events, Plan 438 R10). Resolved paths, links followed; an unresolvable
# path counts as exposed (fail closed). One caller, owner decision D-20261214-101500-mf1b: nyia_host_event
# writes nothing while a directory it was given is, contains or lies inside it. (The launch refusal is
# nyia_host_sink_launch_guard in lib/mount-exclusions.sh, which compares the paths itself.)
nyia_host_sink_is_exposed() {
    local sink="$1" d
    shift
    for d in "$@"; do
        [[ -n "$d" ]] || continue
        _nyia_path_is_inside "$sink" "$d" && return 0
        _nyia_path_is_inside "$d" "$sink" && return 0
    done
    return 1
}

# _exclusion_name_is_safe <rel_path> — 0 when the path can be cached and bind-mounted.
# The cache is line- and comma-separated and ':' splits a docker -v spec, so a control
# char (newline, CR, ...), ',' or ':' is unsafe (N10: a newline injected a cache line).
# LC_ALL=C: character classes must not depend on the user's locale.
# A name that is not valid UTF-8 is unsafe too (Plan 498 R3): Docker rewrites its bytes, so the placeholder would land beside
# the real file.
_exclusion_name_is_safe() {
    local -x LC_ALL=C
    [[ ! "$1" =~ [[:cntrl:],:] ]] || return 1
    _exclusion_name_is_utf8 "$1"
}

# _exclusion_name_is_utf8 <text> — 0 when every byte belongs to a well-formed UTF-8 sequence (RFC 3629 table 3-7).
_exclusion_name_is_utf8() {
    local -x LC_ALL=C
    [[ "$1" == *[$'\x80'-$'\xff']* ]] || return 0
    local t=$'[\x80-\xbf]' re
    re=$'^([^\x80-\xff]|[\xc2-\xdf]'"$t"$'|\xe0[\xa0-\xbf]'"$t"$'|[\xe1-\xec\xee\xef]'"$t$t"$'|\xed[\x80-\x9f]'"$t"
    re+=$'|\xf0[\x90-\xbf]'"$t$t"$'|[\xf1-\xf3]'"$t$t$t"$'|\xf4[\x80-\x8f]'"$t$t"')*$'
    [[ "$1" =~ $re ]]
}

# === ESCAPING UNTRUSTED TEXT (Plan 376 R4e, R4c) ===

# _nyia_utf8_keep_len <text> <index> — sets _NYIA_UTF8_LEN to the byte length of the valid, printable
# UTF-8 sequence at <index>, or 0. Run under LC_ALL=C (byte offsets). Well-formed per RFC 3629 table 3-7
# (Plan 415 R5): the second byte after E0 is A0-BF, after ED 80-9F, after F0 90-BF, after F4 80-8F, so
# overlong forms (e0 82 9b = an overlong C1 CSI), surrogates and code points over U+10FFFF are refused.
# Refused although valid: C1 controls (8-bit CSI on some terminals), bidi and line-separator controls
# (U+061C included), which reorder or fake what is shown.
_nyia_utf8_keep_len() {
    local -x LC_ALL=C
    local s="$1" i="$2" lead k x hex="" lo=128 hi=191
    _NYIA_UTF8_LEN=0
    printf -v lead '%d' "'${s:i:1}"; lead=$(( lead & 255 ))
    if (( lead >= 0xC2 && lead <= 0xDF )); then k=2
    elif (( lead >= 0xE0 && lead <= 0xEF )); then k=3
    elif (( lead >= 0xF0 && lead <= 0xF4 )); then k=4
    else return 0; fi
    case "$lead" in 224) lo=160 ;; 237) hi=159 ;; 240) lo=144 ;; 244) hi=143 ;; esac
    for (( x = 0; x < k; x++ )); do
        [[ -n "${s:i+x:1}" ]] || return 0
        printf -v lead '%d' "'${s:i+x:1}"; lead=$(( lead & 255 ))
        (( x == 0 || (lead & 0xC0) == 0x80 )) || return 0
        (( x != 1 || (lead >= lo && lead <= hi) )) || return 0
        printf -v hex '%s%02x' "$hex" "$lead"
    done
    case "$hex" in
        c28?|c29?|d89c|e2808e|e2808f|e280a8|e280a9|e280a[a-e]|e281a[6-9]|efbbbf) return 0 ;;
    esac
    _NYIA_UTF8_LEN="$k"
}

# nyia_escape_text <text> — REPLY = <text> safe for a terminal and for one line of a record.
# Format: backslash becomes \\, any other unsafe byte \xHH (lower-case hex); printable ASCII and valid
# printable UTF-8 stay as they are. WHY our own, not printf %q: its output varies with the bash version
# and locale, and a trust record must hash the same forever. Injective: every escape starts with a
# backslash and a literal backslash is always doubled, so two distinct texts never give one result.
nyia_escape_text() {
    local -x LC_ALL=C
    local s="$1" out="" i=0 b
    if [[ ! "$s" =~ [^[:print:]] && "$s" != *\\* ]]; then REPLY="$s"; return 0; fi
    while (( i < ${#s} )); do
        printf -v b '%d' "'${s:i:1}"; b=$(( b & 255 ))
        if (( b == 92 )); then out+='\\'
        elif (( b >= 32 && b < 127 )); then out+="${s:i:1}"
        else
            _nyia_utf8_keep_len "$s" "$i"
            if (( _NYIA_UTF8_LEN > 0 )); then
                out+="${s:i:_NYIA_UTF8_LEN}"; i=$(( i + _NYIA_UTF8_LEN )); continue
            fi
            printf -v out '%s\\x%02x' "$out" "$b"
        fi
        i=$(( i + 1 ))
    done
    REPLY="$out"
}

# nyia_show_config_text <text> — prints <text> fit for the host terminal (Plan 410), no newline added.
# THE chokepoint for every host print of a config key, value, source label or config path, and of a
# box-controlled name (Plan 415: skill, agent, branch, plan or file name, settings path): a project
# nyia.conf is container-writable, so a value can carry ESC/OSC/CSI, CR, C1 or bidi controls. Valid text
# comes back byte for byte (scripts parsing `nyia config view` keep working). Fails closed: escaper
# missing, failing, or empty for a non-empty input -> the fixed marker, never the raw text.
# Callers use it in a command substitution: echo "x = $(nyia_show_config_text "$val")".
# Length cap: only the first NYIA_SHOW_TEXT_MAX_BYTES (512) bytes are escaped and shown, then " ...(N bytes)". The escaper is
# quadratic (60 KB of ESC took about a minute, on every launch warning); the cap lives HERE, not in
# nyia_escape_text, whose output is hashed into trust records and must not change. A cut inside a
# multibyte character shows the cut lead byte as \xHH.
# The display limit, in bytes. ONE constant: the role file check reads it (Plan 441 R11, a role line that
# would be cut here is refused instead), drift-tested in tests/bats/test_role_trust.bats.
NYIA_SHOW_TEXT_MAX_BYTES=512
nyia_show_config_text() {
    local -x LC_ALL=C
    local REPLY="" s="$1" more=""
    [[ -z "$s" ]] && return 0
    if (( ${#s} > NYIA_SHOW_TEXT_MAX_BYTES )); then more=" ...(${#s} bytes)"; s="${s:0:NYIA_SHOW_TEXT_MAX_BYTES}"; fi
    if declare -f nyia_escape_text >/dev/null 2>&1 && nyia_escape_text "$s" && [[ -n "$REPLY" ]]; then
        printf '%s%s' "$REPLY" "$more"
    else
        printf '%s' '(unprintable value)'
    fi
}

# nyia_refuse_no_terminal <file or folder> <why> <command> — a launch needs an approval and nobody can give it: one message
# with what, why and the command, and one code of its own (docs/AUTOMATE_CONTRACT.md section 11). An unattended run still
# ends with 73: its guard maps every refusal. <command> holds paths quoted with %q (Plan 509 R15).
NYIA_RC_APPROVAL_MISSING=77
nyia_refuse_no_terminal() {
    printf 'Nyia refuses to start: an approval is missing, and there is no terminal to ask (exit %s).\n' "$NYIA_RC_APPROVAL_MISSING" >&2
    printf '  What: %s\n  Why:  %s\n  Type this once in a terminal and answer the question: %s\n' "$(nyia_show_config_text "$1")" "$2" "$3" >&2
    return "$NYIA_RC_APPROVAL_MISSING"
}

# nyia_launch_command <project> — the command that starts this session again, for that message.
nyia_launch_command() { printf 'cd %q && nyia-%s' "$1" "${ASSISTANT_CLI:-claude}"; }

# === PER-PROJECT HOST-PRIVATE STATE (Plan 363, primitive P2) ===

# nyia_sha256_stdin — sha256 of stdin. A missing tool is a failure, never a constant.
nyia_sha256_stdin() {
    local out
    if command -v sha256sum >/dev/null 2>&1; then
        out="$(sha256sum)" || return 1
    elif command -v shasum >/dev/null 2>&1; then
        out="$(shasum -a 256)" || return 1
    else
        return 1
    fi
    printf '%s\n' "${out%% *}"
}

# _nyia_project_state_key <project> — the sha256 naming that project's state dir.
_nyia_project_state_key() {
    local -x LC_ALL=C
    local project="$1" phys key
    [[ -n "$project" && -d "$project" ]] || { echo "nyia_project_state_dir: not a directory: $project" >&2; return 1; }
    phys="$(nyia_physical_path "$project")" || return 1
    key="$(printf '%s' "$phys" | nyia_sha256_stdin)" || return 1
    [[ "$key" =~ ^[0-9a-f]{64}$ ]] || { echo "Nyia Keeper: no usable sha256 tool (sha256sum or shasum)" >&2; return 1; }
    printf '%s\n' "$key"
}

# nyia_project_state_dir <project> [avoid_dir]... — prints <run dir>/project-<key>, created 0700,
# refused if a link or foreign-owned. WHY off the project: a container can write anything it has
# mounted, so state that a later launch trusts cannot live on any mount. WHY sha256, unlike the
# shallow's cksum: nested-project and member paths are names a container can create, and CRC32
# collisions are cheap to build. The run dir avoids <project> and each [avoid_dir].
nyia_project_state_dir() {
    local key run
    key="$(_nyia_project_state_key "${1:-}")" || return 1
    run="$(nyia_host_run_dir "$@")" || return 1
    _nyia_prepare_run_dir "$run/project-$key" || return 1
    printf '%s/project-%s\n' "$run" "$key"
}

# === P3: TRUST RECORD (Plan 376 R3) ===
# WHY a record, on top of the read-only bind: a bind cannot cover a conf in a new subfolder, one
# shipped by a clone, or one planted before the upgrade. Generic: it hashes the bytes it is given.
# Status: 0 match, 1 differs, 2 no record, 3 could not tell (never read as a match by any caller).

# _nyia_trust_digest — the sha256 of stdin, shape-checked: a broken tool must not yield "" as a value
# that two calls would agree on.
_nyia_trust_digest() {
    local -x LC_ALL=C
    local d
    d="$(nyia_sha256_stdin)" || return 3
    [[ "$d" =~ ^[0-9a-f]{64}$ ]] || return 3
    printf '%s\n' "$d"
}

# _nyia_private_dir_status <dir> — no creation. 0 usable, 2 absent, 3 a link, a file or foreign-owned.
_nyia_private_dir_status() {
    [[ -e "$1" || -L "$1" ]] || return 2
    [[ ! -L "$1" && -d "$1" && -O "$1" ]] || return 3
}

# _nyia_could_mkdir <dir> — its nearest existing ancestor is a directory this user can write.
_nyia_could_mkdir() {
    local d="$1"
    while [[ ! -e "$d" && "$d" == */* && -n "${d%/*}" ]]; do d="${d%/*}"; done
    [[ -d "$d" && -w "$d" ]]
}

# _nyia_run_dir_peek [avoid_dir]... — the run dir nyia_host_run_dir would pick, created by nobody. 2 = it does not
# exist yet, so nothing can be recorded in it. Same order and same skips as the real pick, so a check
# looks exactly where a put wrote.
_nyia_run_dir_peek() {
    local run rc
    while IFS= read -r run; do
        # Plan 388: the same skip as nyia_host_run_dir (a candidate inside [avoid_dir]..., e.g. a Nyia home
        # inside the project): else a check looked in another run dir than the put wrote to.
        (( $# )) && _nyia_path_is_inside "$run" "$@" && continue
        rc=0; _nyia_private_dir_status "$run" || rc=$?
        (( rc == 0 )) && { printf '%s\n' "$run"; return 0; }
        if (( rc == 2 )) && _nyia_could_mkdir "$run"; then return 2; fi
    done < <(_nyia_run_dir_candidates)
    return 3
}

# _nyia_trust_path_peek <project> <name> — the record's path, for a check. WHY apart from
# _nyia_trust_path: a question must not change the disk. 2 = a directory on the way is absent.
_nyia_trust_path_peek() {
    local -x LC_ALL=C
    local key run rc=0
    [[ "${2:-}" =~ ^[A-Za-z0-9][A-Za-z0-9._-]*$ ]] || return 3
    key="$(_nyia_project_state_key "$1")" || return 3
    run="$(_nyia_run_dir_peek "$1" ${_NYIA_WS_MOUNT_DIRS[@]+"${_NYIA_WS_MOUNT_DIRS[@]}"})" || return $?
    _nyia_private_dir_status "$run/project-$key" || return $?
    _nyia_private_dir_status "$run/project-$key/trust" || return $?
    printf '%s/project-%s/trust/%s\n' "$run" "$key" "$2"
}

# _nyia_trust_path <project> <name> — the record's path, its dir created 0700 (a link is refused).
# WHY no avoid dirs for the state dir: the record must not move with what the conf lists.
_nyia_trust_path() {
    local -x LC_ALL=C
    local state
    [[ "${2:-}" =~ ^[A-Za-z0-9][A-Za-z0-9._-]*$ ]] || return 3
    # Plan 388: while a workspace is mounted (_NYIA_WS_MOUNT_DIRS, dynamic scope), the record must not lie
    # in ANY mounted dir (a Nyia home inside a repo): a session could forge it there.
    state="$(nyia_project_state_dir "$1" ${_NYIA_WS_MOUNT_DIRS[@]+"${_NYIA_WS_MOUNT_DIRS[@]}"})" || return 3
    _nyia_prepare_run_dir "$state/trust" || return 3
    printf '%s/trust/%s\n' "$state" "$2"
}

# nyia_trust_record_put <project> <name>  (bytes on stdin) — 0 stored, 3 not stored.
nyia_trust_record_put() {
    local digest path
    digest="$(_nyia_trust_digest)" || return 3
    path="$(_nyia_trust_path "$1" "$2")" || return 3
    ( umask 077; nyia_safe_write_file "$path" "trust record $2" <<<"$digest" ) || return 3
}

# nyia_trust_record_check <project> <name>  (bytes on stdin) — see the status list above.
nyia_trust_record_check() {
    local -x LC_ALL=C
    local digest path rec
    digest="$(_nyia_trust_digest)" || return 3
    path="$(_nyia_trust_path_peek "$1" "$2")" || return $?
    [[ -e "$path" || -L "$path" ]] || return 2
    rec="$(nyia_safe_read_file "$path")" || return 3
    [[ "$rec" =~ ^[0-9a-f]{64}$ ]] || return 3
    [[ "$rec" == "$digest" ]] || return 1
}

# === THE WORKSPACE CONF TEMPLATE (Plan 376 R0a, R4) ===

# nyia_workspace_conf_template — the exact bytes Nyia writes. Here, not in workspace.sh, because the mount
# lib creates the file and may be loaded alone.
nyia_workspace_conf_template() {
    cat <<'WORKSPACE_TEMPLATE'
# Nyia Keeper Workspace Configuration
# =====================================
# A workspace lets you mount multiple repositories into a single container.
# Each line defines one repository: PATH MODE
#
# PATH  = absolute path to the repository on your host
# MODE  = rw (read-write, requires git) or ro (read-only)
#
# YOU MUST EDIT THESE PATHS to match your actual repositories!
# The examples below are placeholders and WILL NOT WORK as-is.
#
# Examples:
# /home/user/projects/my-api rw
# /home/user/projects/shared-libs ro

# --- Directives: one per line, key=value, no comment on the same line ---
# consolidated=true: this project holds the Nyia state of its rw repositories;
#   they only get a .nyiakeeper-workspace-member marker file.
# consolidated=false: each rw repository gets its own .nyiakeeper/ folder.
consolidated=true
# sync_branches=true: rw repositories follow this project's work branch.
sync_branches=false

# --- Edit below: add your repositories ---
# /path/to/your/main-project rw
# /path/to/your/dependency ro
WORKSPACE_TEMPLATE
}

# The digest of every template Nyia has shipped. R4: only these exact bytes skip the fingerprint gate, so
# when the template changes, ADD the new digest and keep the old one: confs already on disk still hold it.
_NYIA_WS_TEMPLATE_DIGESTS=(
    8f680f061b51ba8a4ea5ed5d05d7b7d3519342a289a5451b2dc0208a6f047f90
    e3691a4e346b7c4d30b4f38f6a66ea4706ca2b6f1fe91e1879ee69a854160c29
)

# nyia_workspace_conf_is_template <digest> — 0 when <digest> is a shipped template's.
nyia_workspace_conf_is_template() {
    local d
    for d in "${_NYIA_WS_TEMPLATE_DIGESTS[@]}"; do [[ "$1" == "$d" ]] && return 0; done
    return 1
}

# === THE CUTOFF SHALLOW: A HOST-PRIVATE MOUNT SOURCE (Plan 373 FINAL round 3, R3-MF1) ===
# WHY: Docker follows a symlinked bind source to its target (VERIFIED, Docker 29). The
# shallow `.git` lived in .nyiakeeper/git-shallow, which a running session can rename and
# replace with a link before the next launch's `docker run`: that container then got a host
# dir the session chose, rw, as /workspace/.git. The run dir is 0700, ours, and outside every
# mounted dir, so no container can rename anything in it.

# nyia_git_shallow_dir <repo> [avoid_dir]... — the shallow's path in the run dir, keyed by the
# repo's physical path. The run dir avoids <repo> and each [avoid_dir] (a workspace's repos).
# The host commands (status, reconcile) pass the repo alone: they find the same dir unless a
# Nyia home sits inside another workspace repo (then they report nothing pending: fail safe).
nyia_git_shallow_dir() {
    local repo="${1:-}" phys run
    [[ -n "$repo" && -d "$repo" ]] || { echo "nyia_git_shallow_dir: not a directory: $repo" >&2; return 1; }
    phys="$(nyia_physical_path "$repo")" || return 1
    run="$(nyia_host_run_dir "$@")" || return 1
    printf '%s/git-shallow-%s\n' "$run" "$(printf '%s' "$phys" | cksum | cut -d' ' -f1)"
}

# nyia_recheck_mount_sources — the last check before `docker run` (Plan 373 R3). Docker resolves
# each bind source only now and follows a link, so every source must still exist (Docker would
# create a missing one) and not be a link. A source nested in another bind source of this launch
# (the self-bind, the cache, a repo inside the workspace root: a running session sees the parent
# rw and can rename it) must have no link below that parent. Each private source must also pass
# nyia_check_private_mount_sources. 1 = refuse the launch (fail closed).
# [extra_src]... are the launcher's own config sources (Nyia data and auth dirs, mounted outside
# VOLUME_ARGS): checked only when nested in a VOLUME_ARGS source (a Nyia home inside the
# project), since only then could a container have made them a link; a user's own link is kept.
# Residual (documented): a dir that only ANOTHER running container mounts is not known here.
nyia_recheck_mount_sources() {
    local s
    _nyia_collect_bind_sources
    for s in ${_NYIA_BIND_SOURCES[@]+"${_NYIA_BIND_SOURCES[@]}"}; do
        _nyia_bind_source_ok "$s" || { _nyia_refuse_source "$s"; return 1; }
    done
    for s in "$@"; do
        _nyia_is_nested_source "$s" || continue      # outside every mounted dir: the user's own
        _nyia_bind_source_ok "$s" || { _nyia_refuse_source "$s"; return 1; }
    done
    nyia_check_private_mount_sources || return 1
    # Plan 376 R4d: only a launch that went through the gate has a snapshot.
    if declare -f nyia_workspace_snapshot_recheck >/dev/null 2>&1; then
        nyia_workspace_snapshot_recheck || return 1
    fi
}

_nyia_refuse_source() {
    echo "Nyia Keeper: refusing to launch: the mount source $1 is gone, is a link, or moved" >&2
}

# _nyia_is_nested_source <src> — 0 when another collected bind source contains <src>.
_nyia_is_nested_source() {
    local r
    for r in ${_NYIA_BIND_SOURCES[@]+"${_NYIA_BIND_SOURCES[@]}"}; do
        [[ "$r" != "$1" && "$1" == "${r%/}/"* ]] && return 0
    done
    return 1
}

# _nyia_collect_bind_sources — the distinct bind sources of VOLUME_ARGS (-v and --mount
# type=bind) into the global _NYIA_BIND_SOURCES (an array: `$(...)` would drop it).
_nyia_collect_bind_sources() {
    local i flag spec s seen=$'\n'
    _NYIA_BIND_SOURCES=()
    for (( i = 0; i + 1 < ${#VOLUME_ARGS[@]}; i++ )); do
        flag="${VOLUME_ARGS[$i]}"; spec="${VOLUME_ARGS[$((i + 1))]}"
        case "$flag" in
            -v) s="${spec%%:*}" ;;
            --mount) [[ ",$spec," == *",type=bind,"* && "$spec" == *source=* ]] || continue
                     s="${spec#*source=}"; s="${s%%,*}" ;;
            *) continue ;;
        esac
        [[ "$seen" == *$'\n'"$s"$'\n'* ]] && continue
        seen+="$s"$'\n'; _NYIA_BIND_SOURCES+=("$s")
    done
}

# _nyia_bind_source_ok <src> — exists, is not a link, and below every other bind source that
# contains it textually (all are built from physical paths) no component is a link.
_nyia_bind_source_ok() {
    local s="$1" r rel
    [[ ! -L "$s" ]] && [[ -d "$s" || -f "$s" ]] || return 1
    for r in "${_NYIA_BIND_SOURCES[@]}"; do
        [[ "$r" != "$s" && "$s" == "${r%/}/"* ]] || continue
        rel="${s#"${r%/}"/}"
        [[ "$rel" == */* ]] || continue
        nyia_dirs_are_real_under "$r" "${rel%/*}" 2>/dev/null || return 1
    done
    return 0
}

# nyia_check_private_mount_sources — run right before `docker run`, after every mount is
# known. Each source in NYIA_PRIVATE_MOUNT_SOURCES ("<run>/git-shallow-<key>/.git") must still
# be a real directory in one of our run dirs, with no link below the run dir, and must not lie
# inside another -v source of VOLUME_ARGS. 1 = refuse the launch (fail closed).
nyia_check_private_mount_sources() {
    local src
    for src in ${NYIA_PRIVATE_MOUNT_SOURCES[@]+"${NYIA_PRIVATE_MOUNT_SOURCES[@]}"}; do
        _nyia_private_source_ok "$src" && _nyia_source_not_nested "$src" && continue
        echo "Nyia Keeper: refusing to launch: the mount source $src is not a private directory (a link, moved, or inside a mounted dir)" >&2
        return 1
    done
    return 0
}

# _nyia_private_source_ok <src> — <src> is <run>/git-shallow-*/.git, <run> is a run-dir
# candidate (real, ours), and every component below it is a real directory, physically.
_nyia_private_source_ok() {
    local src="$1" shallow run name
    [[ "$src" == */.git ]] || return 1
    shallow="${src%/.git}"; run="${shallow%/*}"; name="${shallow##*/}"
    [[ "$name" == git-shallow-* && -d "$run" && ! -L "$run" && -O "$run" ]] || return 1
    _nyia_is_run_dir_candidate "$run" || return 1
    nyia_dirs_are_real_under "$run" "$name/.git" 2>/dev/null || return 1
    [[ "$(nyia_physical_path "$src")" == "$(nyia_physical_path "$run")/$name/.git" ]]
}

# _nyia_run_dir_candidates — the run dirs nyia_host_run_dir picks from, in order.
_nyia_run_dir_candidates() {
    printf '%s\n' "${NYIAKEEPER_HOME:-${XDG_CONFIG_HOME:-$HOME/.config}/nyiakeeper}/run" \
        "${XDG_CACHE_HOME:-$HOME/.cache}/nyiakeeper/run" "${TMPDIR:-/tmp}/nyiakeeper-run-$(id -u)"
}

_nyia_is_run_dir_candidate() {
    local c
    while IFS= read -r c; do [[ "$c" == "$1" ]] && return 0; done < <(_nyia_run_dir_candidates)
    return 1
}

# _nyia_source_not_nested <src> — no other -v source of VOLUME_ARGS contains <src> (a mounted
# parent would let that container rename the source). File sources cannot contain it, and each
# directory source is resolved once (the stub dir repeats hundreds of times).
_nyia_source_not_nested() {
    local i s seen=$'\n'
    for (( i = 0; i + 1 < ${#VOLUME_ARGS[@]}; i++ )); do
        [[ "${VOLUME_ARGS[$i]}" == "-v" ]] || continue
        s="${VOLUME_ARGS[$((i + 1))]%%:*}"
        [[ "$s" == "$1" || ! -d "$s" || "$seen" == *$'\n'"$s"$'\n'* ]] && continue
        seen+="$s"$'\n'
        _nyia_path_is_inside "$1" "$s" && return 1
    done
    return 0
}

# nyia_cache_lock_path <project> — the lock dir for one project's cache (in the run dir,
# keyed by a hash of the project path, so a container cannot pre-plant it).
# In a workspace build the run dir also avoids every repo (_NYIA_WS_MOUNT_DIRS, set by
# build_workspace_volume_args): a lock under a mounted repo could be pre-planted.
nyia_cache_lock_path() {
    local run key
    run="$(nyia_host_run_dir "$1" ${_NYIA_WS_MOUNT_DIRS[@]+"${_NYIA_WS_MOUNT_DIRS[@]}"})" || return 1
    key="$(printf '%s' "$1" | cksum | cut -d' ' -f1)"
    printf '%s/cache-lock-%s\n' "$run" "$key"
}

_nyia_lock_age() {
    local m
    m="$(stat -c %Y "$1" 2>/dev/null || stat -f %m "$1" 2>/dev/null)" || { echo 0; return; }
    echo $(( $(date +%s) - m ))
}

# nyia_cache_lock_acquire <lock_dir> — mkdir lock; wait at most ~2 s, then give up
# (the caller skips the cache write and the next launch rescans: fail safe). A lock
# older than 10 s belongs to a dead writer and is broken.
nyia_cache_lock_acquire() {
    local lock="$1" tries=0
    until mkdir -- "$lock" 2>/dev/null; do
        if (( $(_nyia_lock_age "$lock") > 10 )); then
            rmdir -- "$lock" 2>/dev/null || true
        fi
        (( tries++ >= 20 )) && return 1
        sleep 0.1
    done
    return 0
}

# Get exclusions config modification time
get_exclusions_config_mtime() {
    local project_path="$1"
    local conf_file="$project_path/.nyiakeeper/exclusions.conf"

    if [[ -f "$conf_file" ]]; then
        stat -c %Y "$conf_file" 2>/dev/null || stat -f %m "$conf_file" 2>/dev/null || echo 0
    else
        echo 0
    fi
}

# exclusions_cache_file <project> / exclusions_cache_meta_file <project> — the authoritative cache
# and meta (Plan 363 R2). WHY off the project: a workspace session or an outer project's session
# can write a member's or nested project's .nyiakeeper, whose own launch would trust it. The
# in-project files are a copy no host code decides from. Same avoid dirs as the lock.
exclusions_cache_file() {
    local d
    d="$(nyia_project_state_dir "$1" ${_NYIA_WS_MOUNT_DIRS[@]+"${_NYIA_WS_MOUNT_DIRS[@]}"})" || return 1
    printf '%s/excluded-files.cache\n' "$d"
}
exclusions_cache_meta_file() {
    local d
    d="$(nyia_project_state_dir "$1" ${_NYIA_WS_MOUNT_DIRS[@]+"${_NYIA_WS_MOUNT_DIRS[@]}"})" || return 1
    printf '%s/cache-meta\n' "$d"
}

# read_exclusions_cache_snapshot <project> — read the list of the last launch, for the upgrade notice.
# Sets NYIA_CACHE_SNAPSHOT (body) and NYIA_CACHE_SNAPSHOT_VERSION (header version,
# set even when the body is invalid: exclusion_upgrade_notice reads it, Plan 373 step
# 16, D-20261018-111007). Returns 1 when absent or unsafe.
read_exclusions_cache_snapshot() {
    local cache_file
    NYIA_CACHE_SNAPSHOT=""
    NYIA_CACHE_SNAPSHOT_VERSION=""
    cache_file="$(exclusions_cache_file "$1")" || return 1
    NYIA_CACHE_SNAPSHOT="$(nyia_safe_read_file "$cache_file")" || { NYIA_CACHE_SNAPSHOT=""; return 1; }
    local first="${NYIA_CACHE_SNAPSHOT%%$'\n'*}"
    if [[ "$first" == "# EXCL_CACHE_V="* ]]; then
        NYIA_CACHE_SNAPSHOT_VERSION="${first#\# EXCL_CACHE_V=}"
        NYIA_CACHE_SNAPSHOT_VERSION="${NYIA_CACHE_SNAPSHOT_VERSION%%:*}"
    fi
    return 0
}

# _join_csv <item>... — comma-joined arguments (the cache list format).
_join_csv() {
    local IFS=","
    printf '%s' "$*"
}

# _build_exclusions_cache_body <project> — the full body, in memory, ending in # END.
# The excluded_*/system_* arrays are the caller's scan arrays (dynamic scope).
# shellcheck disable=SC2154
_build_exclusions_cache_body() {
    local project_path="$1"
    # The key says for which conf and scan mode the list was written (Plan 224). An uncacheable scan
    # (Plan 373: an unsafe name was hidden through its parent) gets a key that never
    # matches compute_cache_key; the body stays readable for
    # the entrypoint's skip-worktree (it only reads the excluded_*/system_* keys).
    if [[ "${EXCLUSION_SCAN_UNCACHEABLE:-false}" == "true" ]]; then
        echo "# EXCL_CACHE_V=${EXCL_CACHE_VERSION:-0}:nocache"
    elif declare -f compute_cache_key >/dev/null 2>&1; then
        echo "# EXCL_CACHE_V=$(compute_cache_key "$project_path")"
    fi
    echo "excluded_files=$(_join_csv "${!excluded_files[@]}")"
    echo "excluded_dirs=$(_join_csv "${!excluded_dirs[@]}")"
    echo "system_files=$(_join_csv "${!system_files[@]}")"
    echo "system_dirs=$(_join_csv "${!system_dirs[@]}")"
    echo "$NYIA_CACHE_END_MARKER"
}

# _write_cache_pair <root> <cache_rel> <meta_rel> <body> <meta> — both files, in place, no-follow.
_write_cache_pair() {
    printf '%s\n' "$4" | nyia_safe_write_under "$1" "$2" || return 1
    printf '%s\n' "$5" | nyia_safe_write_under "$1" "$3"
}

# Plan 357: this lib's own folder, absolute, fixed ONCE when the file loads. Never recomputed at call
# time and never relative: a later cd into a project (or a CDPATH it controls) must not make the
# handler below source a footprint-policy.sh that belongs to the project.
_NYIA_ECU_LIB_DIR="$(CDPATH='' cd -- "$(dirname -- "${BASH_SOURCE[0]}")" && pwd -P)" || _NYIA_ECU_LIB_DIR=""

# _ecu_ensure_ignore_rules <project> <rel-file>... — put Nyia's git ignore rules in force before the
# caller writes those files (Plan 357). Always returns 0 (warn and write). When the library cannot be
# loaded, ONE warning line says the rules were not checked, even outside git, and git is never called.
_ecu_ensure_ignore_rules() {
    if ! declare -F nyia_ensure_ignore_rules >/dev/null 2>&1 \
       && [[ -n "$_NYIA_ECU_LIB_DIR" && "$_NYIA_ECU_LIB_DIR" == /* ]]; then
        # shellcheck source=lib/footprint-policy.sh
        source "$_NYIA_ECU_LIB_DIR/footprint-policy.sh" >/dev/null 2>&1 || true
    fi
    if declare -F nyia_ensure_ignore_rules >/dev/null 2>&1; then
        nyia_ensure_ignore_rules "$@"
    else
        printf 'Nyia Keeper: git ignore rules not checked (library not loaded) for: %s\n' "${*:2}" >&2
    fi
    return 0
}

# Write exclusions to cache (from the global excluded_files/excluded_dirs/system_*
# associative arrays). Never follows a link, never renames (a rename would detach the live ro
# bind), serialised by a lock outside the project. The state dir first: it is what a launch
# trusts. Then the in-project copy, the bind's mountpoint and what old images read. Any refusal
# returns 1 (the caller reports "not written"); a good state-dir copy stays valid.
write_exclusions_cache() {
    local project_path="$1"
    local nyia_dir="$project_path/.nyiakeeper"
    # Plan 357: the cache lists where the secrets are, so its ignore rule comes before the first write.
    _ecu_ensure_ignore_rules "$project_path" .nyiakeeper/.excluded-files.cache .nyiakeeper/.cache-meta
    nyia_safe_mkdir_control_dir "$nyia_dir" || return 1

    local body meta state lock rc=0
    state="$(nyia_project_state_dir "$project_path" ${_NYIA_WS_MOUNT_DIRS[@]+"${_NYIA_WS_MOUNT_DIRS[@]}"})" || return 1
    body="$(_build_exclusions_cache_body "$project_path")"
    lock="$(nyia_cache_lock_path "$project_path")" || return 1
    if ! nyia_cache_lock_acquire "$lock"; then
        echo "Nyia Keeper: exclusions cache busy; not written (the next launch rescans)" >&2
        return 1
    fi
    # Store config modification time for change detection
    meta="$(get_exclusions_config_mtime "$project_path")"
    _write_cache_pair "$state" excluded-files.cache cache-meta "$body" "$meta" || rc=1
    _write_cache_pair "$project_path" .nyiakeeper/.excluded-files.cache .nyiakeeper/.cache-meta "$body" "$meta" || rc=1
    rmdir -- "$lock" 2>/dev/null || true
    return "$rc"
}

# Export functions so they can be used after sourcing
export -f get_exclusions_config_mtime
export -f write_exclusions_cache
