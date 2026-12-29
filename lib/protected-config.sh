#!/usr/bin/env bash
# SPDX-License-Identifier: AGPL-3.0-or-later OR Proprietary
# Copyright (c) 2024 Nyia Keeper Contributors
#
# Plan 389: a session cannot plant code in the per-assistant config dir that every other project's
# session loads. That dir ($nyia_home/<assistant>, or profiles/<p>/<assistant>) is mounted rw in every
# launch, for every project. The files and dirs the CLI runs or reads as instructions at start (the
# inventory below, measured on the VM: plans/389 decisions.md D-20261102-s1-inventory) come instead
# from a host-owned copy, $nyia_home/protected/<same path>, bound READ-ONLY at every alias of the dir.
# Login data, history and the CLI's own state stay rw. Files that mix both (OWNER-6) stay rw for now.
#
# WHY the copy lives outside the mounted dir (R2b): a source inside it could be renamed or replaced
# through a writable alias, and the next launch would bind the session's file.
# WHY the destinations are prepared on the host (R2e): a link planted at a destination, or at one of
# its parents, would move where Docker places the bind; a missing one would be created by Docker as root.
# Needs lib/exclusions-cache-utils.sh (Plan 373/405 no-follow helpers), loaded by the caller.

# Plan 415: box-controlled names (a settings path, a typed profile) reach the terminal only through
# nyia_show_config_text. Lib missing -> the fixed marker, never the raw text.
declare -f nyia_show_config_text >/dev/null 2>&1 \
    || source "$(dirname "${BASH_SOURCE[0]}")/exclusions-cache-utils.sh" 2>/dev/null || true
declare -f nyia_show_config_text >/dev/null 2>&1 \
    || nyia_show_config_text() { [[ -z "$1" ]] || printf '%s' '(unprintable value)'; }
# Plan 418: the per-project rows are a third class next to protected and shared (its lists only; the
# launcher sources it too, and refuses sessions without it).
declare -f nyia_pc_project_rels >/dev/null 2>&1 \
    || source "$(dirname "${BASH_SOURCE[0]}")/project-state.sh" 2>/dev/null || true

# The inventory key (OWNER-5): the CLI version the inventory was measured on. Another version launches
# with the known paths protected and one warning; the post-build smoke fails on a new path.
nyia_pc_inventory_version() {
    case "$1" in
        claude)   echo "2.1.316 (Claude Code)" ;;
        codex)    echo "codex-cli 0.166.0" ;;
        opencode) echo "1.19.5" ;;
        opencodev2) echo "opencode v2.3.2" ;;   # Plan 448: measured on 2.3.2 (reviews/measure-20261122.md)
        vibe)     echo "vibe 3.0.4" ;;
        *)        return 1 ;;
    esac
}

# nyia_pc_inventory <assistant> — protected rows, "<f|d> <rel>". Rows that wait for OWNER-6 (files that
# mix login/state with executing settings) are listed by nyia_pc_mixed, not here.
# Every row is TOP-LEVEL (S1, code review): a read-only bind protects its own path only. A session cannot
# rename a mountpoint of its own box (EBUSY), but it CAN rename an unprotected parent (VM, kernel 6.14):
# the bind of every other running session moves away with it, and the session's new dir is read at the
# old path. So claude's plugins/cache, plugins/marketplaces and plugin lists are protected as plugins/.
nyia_pc_inventory() {
    case "$1" in
        claude) printf '%s\n' "f settings.json" "f CLAUDE.md" "d hooks" "d rules" "d agents" "d skills" \
                    "d commands" "d output-styles" "d workflows" "d plugins" ;;
        codex)  printf '%s\n' "f .env" "f AGENTS.md" "f AGENTS.override.md" "f hooks.json" "f environments.toml" \
                    "d rules" "d skills" "d prompts" "d agents" "d plugins" ;;
        opencode) printf '%s\n' "f opencode.json" "f opencode.jsonc" "f AGENTS.md" "f package.json" "f .npmrc" \
                    "d plugin" "d plugins" "d tool" "d tools" "d agent" "d agents" "d command" "d commands" \
                    "d mode" "d modes" "d skill" "d skills" "d node_modules" ;;
        # opencodev2 (Plan 448 R10): V1's executing entries, the V2 binary reads the same global layout
        # (measured: debug config lists ~/.config/opencode as its directory source).
        opencodev2) printf '%s\n' "f opencode.json" "f opencode.jsonc" "f AGENTS.md" "f package.json" "f .npmrc" \
                    "d plugin" "d plugins" "d tool" "d tools" "d agent" "d agents" "d command" "d commands" \
                    "d mode" "d modes" "d skill" "d skills" "d node_modules" ;;
        vibe)   printf '%s\n' "f hooks.toml" "f AGENTS.md" "d agents" "d tools" "d skills" "d plugins" "d prompts" ;;
        *)      return 0 ;;
    esac
}

# nyia_pc_mixed <assistant> — files that execute AND hold CLI-written login/state (OWNER-6, open): rw.
nyia_pc_mixed() {
    case "$1" in
        claude)   echo ".claude.json" ;;
        codex)    echo "config.toml" ;;
        opencode|opencodev2) echo "config.json" ;;   # 448: V2's generated Ollama file (R11), as V1
        vibe)     printf '%s\n' "config.toml" ".env" ;;
    esac
}

# nyia_pc_state_patterns <assistant> — paths (shell patterns, relative) the CLI keeps as login or shared
# state: rw by design. Per-project sessions, history and memory are not here: Plan 418 binds them from
# the project's own folder (nyia_pc_project_rels, lib/project-state.sh). The post-build smoke
# (tests/e2e/config-surface-smoke.sh) fails on any path
# that is neither protected, mixed nor here.
nyia_pc_state_patterns() {
    case "$1" in
        claude) printf '%s\n' .credentials.json '.claude.json*' .config.json 'backups' 'backups/*' \
                    'statsig' 'statsig/*' 'cache' 'cache/*' 'telemetry' 'telemetry/*' \
                    '.last-cleanup' 'access-audit' 'bridge-spawn' 'daemon' 'daemon/*' 'daemon.log*' \
                    'dev-mods' 'dev-mods/*' 'dump-prompts' 'feedback-bundles' 'feedback/*' 'hfi-auth.json' \
                    'logs' 'logs/*' 'mcp-discovery-cache' 'mcp-discovery-cache/*' \
                    'mcp-needs-auth-cache.json' 'mcp-skill-archives' 'remote-control/*' \
                    'seed-admin' 'seed-admin/*' 'shares' 'shares/*' 'startup-perf' 'startup-perf/*' 'state' 'state/*' \
                    'themes' 'themes/*' 'traces' 'traces/*' \
                    'keybindings.json' 'ide' 'ide/*' ;;
        codex)  printf '%s\n' auth.json '*.sqlite*' \
                    'installation_id' '.sandbox_migration' 'thread-writer-locks' \
                    'thread-writer-locks/*' 'tmp' 'tmp/*' '.tmp' '.tmp/*' '.tmp*' 'version.json' \
                    'models_cache.json' '.claude-plugin/*' '.codex-plugin/*' \
                    '.cursor-plugin/*' 'skills/.claude-plugin/*' 'skills/.codex-plugin/*' 'skills/.cursor-plugin/*' \
                    'skills/.system/.claude-plugin/*' 'skills/.system/.codex-plugin/*' 'skills/.system/.cursor-plugin/*' \
                    '.personality_migration' 'she*' ;;
        # opencode: xdg-data and xdg-state are per project (Plan 418); only the login inside them is
        # shared (bound back from here). Measured on 1.19.5: downloaded LSP tools live in
        # ~/.cache/opencode/bin (not mounted), and a binary planted in xdg-data/opencode/bin was never
        # looked up (plans/389 D-20261103-review-s4).
        opencode) printf '%s\n' '.gitignore' 'xdg-data/opencode/auth.json' 'config' 'npm-shrinkwrap.json' \
                    'package-lock.json' 'yarn.lock' 'bun.lock' 'bun.lockb' ;;
        # opencodev2 (Plan 448 R9): the shared login file, its lock and the helper's temp files.
        opencodev2) printf '%s\n' '.gitignore' 'credentials.json' '.credentials.lock' '.credentials.json.*' 'config' \
                    'npm-shrinkwrap.json' 'package-lock.json' 'yarn.lock' 'bun.lock' 'bun.lockb' ;;
        vibe)   printf '%s\n' 'logs' 'logs/*' 'trusted_folders.toml' 'vibehistory' 'vibehistory/*' 'worktrees' 'worktrees/*' \
                    '*_cache.json' ;;
    esac
}

# nyia_pc_tmpfs_rels <assistant> — dirs the CLI writes while it runs and that need nothing from another
# session: a fresh empty tmpfs per launch at every alias, so nothing written there reaches another session.
# - top-level (S3, code review): the shell snapshot and the session env files a RUNNING CLI sources before
#   each shell command. Shared, session A could add code to session B's file and it ran in B's box
#   (VM-shown, plans/389 D-20261103-review-s3). Top-level, so a session cannot rename them away (S1).
# - inside a protected dir (its store copy holds the empty mountpoint): codex skills/.system (rewritten
#   at every start); claude plugins/store (built-in plugin usage state, written at every start) and the
#   claude.ai-synced plugins/skills (written when logged in).
# Mode 1777: a Docker tmpfs is owned by root; the session user (any uid) must be able to write it.
nyia_pc_tmpfs_rels() {
    case "$1" in
        claude) printf '%s\n' shell-snapshots session-env plugins/store plugins/synced skills/synced ;;
        codex)  printf '%s\n' shell_snapshots skills/.system ;;
    esac
}

# _nyia_pc_default_home — the Nyia home when the caller did not name one (get_nyiakeeper_home's rule).
_nyia_pc_default_home() {
    local h="${NYIAKEEPER_HOME:-${XDG_CONFIG_HOME:-$HOME/.config}/nyiakeeper}"
    printf '%s\n' "${h%/}"
}
NYIA_PC_HOME=""   # set by the launch (nyia_pc_launch_prepare): the home the auth dir was resolved from

# _nyia_pc_locate <auth_dir> [home] — sets _PC_BASE and _PC_STORE: the host-owned copy of that dir is
# <base>/protected/<path below base>. Derived from the HOME, never by parsing the path for "/profiles/"
# (a home may contain that word): <home>/<a> -> <home>/protected/<a>, <home>/profiles/<p>/<a> ->
# <home>/protected/profiles/<p>/<a>. A dir that is not below the home (launch tests, a caller that names
# no home) -> <parent>/protected/<name>, a sibling of the dir. 1 = no usable path.
_nyia_pc_locate() {
    local auth="${1%/}" home="${2:-${NYIA_PC_HOME:-$(_nyia_pc_default_home)}}" rest
    home="${home%/}"; _PC_BASE=""; _PC_STORE=""
    [[ "$auth" == /?* ]] || return 1
    if [[ -n "$home" && "$auth" == "$home/"?* ]]; then
        rest="${auth#"$home/"}"
        case "$rest" in
            */*/*/*)        rest="" ;;
            profiles/?*/?*) ;;
            */*)            rest="" ;;
        esac
        [[ -n "$rest" ]] && { _PC_BASE="$home"; _PC_STORE="$home/protected/$rest"; return 0; }
    fi
    _PC_BASE="${auth%/*}"; _PC_STORE="$_PC_BASE/protected/${auth##*/}"
    [[ -n "$_PC_BASE" ]]
}

# nyia_pc_store_for <auth_dir> [home] — the store path (see _nyia_pc_locate).
nyia_pc_store_for() {
    local _PC_BASE _PC_STORE
    _nyia_pc_locate "$@" || return 1
    printf '%s\n' "$_PC_STORE"
}

# _nyia_pc_rel_ok <rel> — a clean relative path of plain characters (it reaches a docker -v spec: no
# ':' or ','). A space is allowed (S2: a quoted hook path may hold one).
_nyia_pc_rel_ok() {
    local -x LC_ALL=C
    [[ "$1" =~ ^[A-Za-z0-9._][A-Za-z0-9._\ /-]*$ ]] || return 1
    _nyia_rel_path_is_clean "$1"
}

# _nyia_pc_split <row> — rows are "<kind>TAB<rel>TAB<source>" (a rel may hold a space): sets _PK _PR _PS.
_nyia_pc_split() {
    local x="${1#*$'\t'}"
    _PK="${1%%$'\t'*}"; _PR="${x%%$'\t'*}"; _PS="${x#*$'\t'}"
}

# _nyia_pc_never_protect <assistant> <top> — a top-level name that is login, history or CLI state (or
# Nyia's own): protecting it would break the CLI, so a reference into it is named, not protected.
_nyia_pc_never_protect() {
    local p
    case "$2" in .nyia*|.backups) return 0 ;; esac
    while IFS= read -r p; do
        [[ -n "$p" && "$p" != */* ]] || continue
        # shellcheck disable=SC2053  # globs on purpose
        [[ "$2" == $p ]] && return 0
    done < <(nyia_pc_mixed "$1"; nyia_pc_state_patterns "$1"; nyia_pc_tmpfs_rels "$1"
             declare -f nyia_pc_project_rels >/dev/null 2>&1 && nyia_pc_project_rels "$1" | sed 's/^[a-z] //')
    return 1
}

# nyia_pc_referenced <assistant> <store> [auth] — R1b: what a protected settings file names inside the
# config dir (a hook script, a plugin dir), as "<f|d> <top>": the TOP-LEVEL entry of each path (S1:
# `bin/run.sh` protects all of bin/, so renaming bin/ cannot swap the bind away; it also covers the
# script's siblings). The kind is the entry's real type (S2): a path below it, or a real dir in the store
# (then the auth dir; links are not followed) -> d, else f. A shell-quoted path ("..." or '...') is read
# whole, spaces included; an unquoted one ends at a space, a quote or a shell operator. A path inside
# login/state (projects/, ...) is not protected: it is named on stderr.
nyia_pc_referenced() {
    local -x LC_ALL=C
    local a="$1" store="$2" auth="${3:-}" f content rel top kind cli pre
    case "$a" in
        claude)   set -- settings.json; cli='\.claude|\.config/claude' ;;
        codex)    set -- hooks.json; cli='\.codex|\.openai|\.config/openai|\.config/codex' ;;
        opencode|opencodev2) set -- opencode.json opencode.jsonc; cli='\.config/opencode|\.opencode' ;;
        vibe)     set -- hooks.toml; cli='\.vibe|\.config/vibe' ;;
        *)        return 0 ;;
    esac
    pre="((~|\\\$HOME|\\\$\{HOME\}|/home/node)/($cli)|/nyia-global|\\\$\{?(CLAUDE_CONFIG_DIR|CODEX_HOME|VIBE_HOME)\}?)"
    for f in "$@"; do
        [[ -f "$store/$f" && ! -L "$store/$f" ]] || continue
        content="$(nyia_safe_read_control_under "$store" "$f" 1048576 2>/dev/null)" || continue
        {   # \"<path>\" (a shell double quote inside a JSON/TOML string), '<path>', then the unquoted rest
            grep -oE "\\\\\"$pre/[^\"\\\\]+" <<<"$content" | sed 's/^..//'
            grep -oE "'$pre/[^']+" <<<"$content" | sed 's/^.//'
            sed -E "s#\\\\\"$pre/[^\"\\\\]*##g; s#'$pre/[^']*##g" <<<"$content" \
                | grep -oE "$pre/[^\"'\\\\[:space:];|&<>()\`,]+"
        } | sed -E "s#^$pre/##"
    done | while IFS= read -r rel; do
        while [[ "$rel" == */ ]]; do rel="${rel%/}"; done
        [[ -n "$rel" ]] || continue
        top="${rel%%/*}"
        _nyia_pc_rel_ok "$top" || continue
        if _nyia_pc_never_protect "$a" "$top"; then
            echo "Nyia Keeper: WARNING: the protected $a settings run $(nyia_show_config_text "$rel"), which is inside $top (login, history or CLI state, writable by every session): it is not protected. Keep hook scripts in hooks/ (read-only in sessions)." >&2
            continue
        fi
        if [[ "$rel" == */* ]]; then kind=d
        elif [[ -d "$store/$top" && ! -L "$store/$top" ]]; then kind=d
        elif [[ -e "$store/$top" || -L "$store/$top" ]]; then kind=f
        elif [[ -n "$auth" && -d "$auth/$top" && ! -L "$auth/$top" ]]; then kind=d
        else kind=f
        fi
        printf '%s %s\n' "$kind" "$top"
    done | LC_ALL=C sort -u
}

# _nyia_pc_in_dir <root> <rel_dir|""> <cmd...> — <cmd> in a subshell pinned to <root>/<rel_dir> (or
# <root> itself): every component walked without following a link, the physical path re-checked.
_nyia_pc_in_dir() {
    local root="$1" dir="$2" canon; shift 2
    [[ -z "$dir" || "$dir" == . ]] || { _prop_in_pinned "$root" "$dir" "$@"; return; }
    canon="$(nyia_physical_path "$root")" || return 1
    ( nyia_pinned_cd "$root" "$canon" || exit 1; "$@" )
}
# _nyia_pc_delete <root> <dir> <name>
_nyia_pc_delete() {
    _nyia_pc_in_dir "$1" "$2" _prop_delete_here "$3";
}
# _nyia_pc_rename <root> <dir> <from> <to>
_nyia_pc_rename() {
    _nyia_pc_in_dir "$1" "$2" nyia_rename_nofollow "./$3" "./$4";
}

# --- validation (R2b) ---------------------------------------------------------------------------

# _nyia_pc_file_ok <path> — a regular file, not a link, ours, one hard link.
_nyia_pc_file_ok() {
    [[ -f "$1" && ! -L "$1" && -O "$1" ]] || return 1
    _nyia_single_link "$1"
}

# _nyia_pc_dir_ok <path> — a real dir, ours; below it nothing but real dirs and single-link regular
# files, all ours. find -P: nothing is followed. A find error fails (fail closed).
_nyia_pc_dir_ok() {
    local bad uid
    [[ -d "$1" && ! -L "$1" && -O "$1" ]] || return 1
    uid="$(id -u)" || return 1
    bad="$(find -P "$1" -mindepth 1 \( \( ! -type d ! -type f \) -o \( -type f -links +1 \) -o ! -user "$uid" \) \
        -print -quit 2>/dev/null)" || return 1
    [[ -z "$bad" ]]
}

# _nyia_pc_source_ok <f|d> <path>
_nyia_pc_source_ok() {
    if [[ "$1" == d ]]; then _nyia_pc_dir_ok "$2"; else _nyia_pc_file_ok "$2"; fi
}

# _nyia_pc_tree_list <dir> - "<d|f> <relative path>" for every entry below <dir>, sorted in the C locale.
# 1 on a link, a special file or a find error: for a comparison a link is a difference, never followed.
_nyia_pc_tree_list() {
    local rel out=""
    while IFS= read -r -d '' rel <&3; do
        rel="${rel#./}"
        if [[ -L "$1/$rel" ]]; then return 1
        elif [[ -d "$1/$rel" ]]; then out+="d $rel"$'\n'
        elif [[ -f "$1/$rel" ]]; then out+="f $rel"$'\n'
        else return 1; fi
    done 3< <(cd -P -- "$1" && find . -mindepth 1 -print0)
    printf '%s' "$out" | LC_ALL=C sort
}

# nyia_pc_skills_match <shipped dir> <held dir> <skill>... - Plan 386 R5: each named skill in the host-owned
# copy (<held dir>, the one the session sees read-only) equals the shipped one: the same entries, every
# file byte for byte, no link anywhere. The `.nyia-builtin` marker at the skill's top is the one entry
# ignored, and only as a name: its content is never trusted, a link there is a difference. 1 = differs, or
# a copy is missing, or anything could not be read (fail closed). Names the first skill that differs.
nyia_pc_skills_match() {
    local shipped="$1" held="$2" name rel kind a b
    shift 2
    _nyia_pc_dir_ok "$held" || { echo "Nyia Keeper: the skills copy $held is not a plain directory of yours" >&2; return 1; }
    for name in "$@"; do
        [[ -d "$shipped/$name" && ! -L "$shipped/$name" && -d "$held/$name" && ! -L "$held/$name" && ! -L "$held/$name/.nyia-builtin" ]] \
            || { echo "Nyia Keeper: the skill $name is missing or a link in $held" >&2; return 1; }
        a=$(_nyia_pc_tree_list "$shipped/$name") || { echo "Nyia Keeper: the shipped skill $name could not be read as plain files" >&2; return 1; }
        b=$(_nyia_pc_tree_list "$held/$name") \
            || { echo "Nyia Keeper: the skill $name in $held holds a link or a special file" >&2; return 1; }
        b=$(grep -vxF 'f .nyia-builtin' <<<"$b" || true)
        [[ "$a" == "$b" ]] || { echo "Nyia Keeper: the skill $name in $held has other files than the shipped copy" >&2; return 1; }
        while read -r kind rel; do
            [[ "$kind" == f ]] || continue
            cmp -s -- "$shipped/$name/$rel" "$held/$name/$rel" \
                || { echo "Nyia Keeper: the skill $name differs from the shipped copy in $rel" >&2; return 1; }
        done <<< "$a"
    done
    return 0
}

# _nyia_pc_empty_body <rel> — what an "empty" protected file holds (S6): {} for JSON (an empty file is
# invalid JSON: codex warned "failed to parse hooks config ... EOF" at every start), nothing otherwise.
_nyia_pc_empty_body() {
    case "$1" in *.json|*.jsonc) printf '{}' ;; esac
}

# _nyia_pc_placeholder <store> <f|d> [rel] — an empty host-owned dir, or file (the empty body of <rel>'s
# type), made fresh when not exactly that.
_nyia_pc_placeholder() {
    local root="$1/.nyia-placeholder" p name body
    nyia_safe_mkdir_under "$1" ".nyia-placeholder" >/dev/null 2>&1 || return 1
    if [[ "$2" == d ]]; then
        p="$root/empty-dir"
        if ! _nyia_pc_dir_ok "$p" || [[ -n "$(find -P "$p" -mindepth 1 -print -quit 2>/dev/null)" ]]; then
            _nyia_pc_delete "$1" ".nyia-placeholder" empty-dir || return 1
            nyia_safe_mkdir_under "$1" ".nyia-placeholder/empty-dir" >/dev/null 2>&1 || return 1
        fi
    else
        body="$(_nyia_pc_empty_body "${3:-}")"
        name=empty; [[ -n "$body" ]] && name=empty.json
        p="$root/$name"
        if ! _nyia_pc_file_ok "$p" || [[ "$(nyia_safe_read_file "$p" 2>/dev/null)" != "$body" ]]; then
            _nyia_pc_delete "$1" ".nyia-placeholder" "$name" || return 1
            printf '%s' "$body" | nyia_safe_write_under "$1" ".nyia-placeholder/$name" 2>/dev/null || return 1
        fi
    fi
    printf '%s\n' "$p"
}

# --- migration (R2c, OWNER-4) -------------------------------------------------------------------

# _nyia_pc_can_ask — a terminal on both ends (a seam for the tests).
# Plan 386: one shared test (lib/cli-parser.sh nyia_terminal_can_ask): an unattended run never prompts, terminal or not.
_nyia_pc_can_ask() { if declare -F nyia_terminal_can_ask >/dev/null 2>&1; then nyia_terminal_can_ask; else [[ -t 0 && -t 2 ]]; fi; }

# _nyia_pc_tree_digest <dir> — sha256 over "path size sha" lines of every regular file (sorted).
_nyia_pc_tree_digest() {
    ( cd -P -- "$1" 2>/dev/null || exit 1
      find -P . -type f -print 2>/dev/null | LC_ALL=C sort | while IFS= read -r f; do
          printf '%s %s\n' "$f" "$(nyia_safe_read_file "$f" | nyia_sha256_stdin)"
      done ) | nyia_sha256_stdin
}

# _nyia_pc_backup_dir <home> <store> — where moved-aside entries go: <home>/protected-backup/<UTC>-<pid>/<auth rel>.
_nyia_pc_backup_dir() {
    local home="$1" rel="${2#"$1/protected/"}" stamp
    stamp="$(date -u +%Y%m%dT%H%M%SZ)-$$"
    printf '%s/protected-backup/%s/%s\n' "$home" "$stamp" "$rel"
}

# _nyia_pc_move_aside <auth> <rel> <backup> — rename(2) the entry out of the shared dir (never
# followed: a link is moved as a link). The note names what was there.
_nyia_pc_move_aside() {
    local auth="$1" rel="$2" backup="$3" pdir="" name note home="$_NYIA_PC_H"
    [[ "$rel" == */* ]] && pdir="${rel%/*}"
    name="${rel##*/}"
    [[ -n "$home" && "$backup" == "$home/protected-backup/"* ]] || return 1
    ( umask 077; nyia_safe_mkdir_under "$home" "${backup#"$home"/}${pdir:+/$pdir}" ) >/dev/null 2>&1
    note="$rel"
    [[ -L "$auth/$rel" ]] && note="$rel -> $(readlink -- "$auth/$rel" 2>/dev/null)"
    if [[ -z "$pdir" ]] || nyia_dirs_are_real_under "$auth" "$pdir" >/dev/null 2>&1; then
        if nyia_rename_nofollow "$auth/$rel" "$backup/$rel" 2>/dev/null; then
            _nyia_pc_backup_note "$backup" "$note"
            return 0
        fi
    fi
    # Not movable (another filesystem, a linked parent): deleted as an entry, never followed.
    _nyia_pc_backup_note "$backup" "$note (not movable: deleted)"
    _nyia_pc_delete "$auth" "$pdir" "$name"
}

# _nyia_pc_backup_note <backup> <line> — append one line to the backup's note (no-follow write).
_nyia_pc_backup_note() {
    local old=""
    old="$(nyia_safe_read_file "$1/.nyia-moved-aside" 2>/dev/null)" || old=""
    printf '%s%s\n' "${old:+$old$'\n'}" "$2" | ( umask 077; nyia_safe_write_file "$1/.nyia-moved-aside" ) 2>/dev/null || true
}

# _nyia_pc_migrate_one <assistant> <auth> <store> <f|d> <rel> <backup> — first protected launch for
# this path. Prints the manifest state: placeholder | accepted | moved.
_nyia_pc_migrate_one() {
    local a="$1" auth="$2" store="$3" kind="$4" rel="$5" backup="$6" tmp sum size answer="" stage pdir=""
    local p="$auth/$rel"
    [[ "$rel" == */* ]] && pdir="${rel%/*}"
    [[ -n "$pdir" ]] && { nyia_safe_mkdir_under "$store" "$pdir" >/dev/null 2>&1 || return 1; }
    if [[ ! -e "$p" && ! -L "$p" ]]; then
        echo placeholder; return 0
    fi
    # Plan 388 R7: an attached reviewer (no terminal, its output in peer-<rv>.log) never decides this and
    # never moves a file aside: the launcher asked in the main terminal first. Still undecided here = the
    # file changed after that question: refuse to start (the launcher reports a peer that did not come up).
    if [[ "${NYIA_MESH_PEER:-}" == 1 ]]; then
        echo "Nyia Keeper: refusing to start this reviewer: $p needs its first protected launch decision, which a reviewer cannot ask. Launch nyia-$a once in a terminal, then retry." >&2
        return 1
    fi
    if [[ "$kind" == f ]] && _nyia_pc_file_ok "$p"; then
        # The bytes shown are the bytes kept: read once, hashed, then written from the same temp.
        tmp="$(mktemp)" || return 1
        if nyia_safe_read_under "$auth" "$rel" > "$tmp" 2>/dev/null; then
            sum="$(nyia_sha256_stdin < "$tmp")"; size="$(wc -c < "$tmp" | tr -d ' ')"
            echo "Nyia Keeper: $p was writable by every session until now ($size bytes, sha256 $sum)." >&2
            if _nyia_pc_can_ask; then
                printf 'Keep it as your %s setting (it becomes read-only in sessions)? [y/N] ' "$a" >&2
                IFS= read -r answer || answer=""
            fi
            case "$answer" in
                y|Y|yes|YES|Yes)
                    if ( umask 077; nyia_safe_write_under "$store" "$rel" < "$tmp" ) 2>/dev/null; then
                        rm -f -- "$tmp"; echo accepted; return 0
                    fi ;;
            esac
        fi
        rm -f -- "$tmp"
    elif [[ "$kind" == d ]] && _nyia_pc_dir_ok "$p"; then
        stage=".nyia-stage-$$-${RANDOM}${RANDOM}"
        if nyia_copy_tree_under "$auth" "$rel" "$store" "${pdir:+$pdir/}$stage" >/dev/null 2>&1; then
            size="$(find -P "$store/${pdir:+$pdir/}$stage" -type f | wc -l | tr -d ' ')"
            sum="$(_nyia_pc_tree_digest "$store/${pdir:+$pdir/}$stage")"
            echo "Nyia Keeper: $p/ was writable by every session until now ($size files, tree sha256 $sum)." >&2
            if _nyia_pc_can_ask; then
                printf 'Keep it as your %s %s/ (it becomes read-only in sessions)? [y/N] ' "$a" "$rel" >&2
                IFS= read -r answer || answer=""
            fi
            case "$answer" in
                y|Y|yes|YES|Yes)
                    _nyia_pc_delete "$store" "$pdir" "${rel##*/}" 2>/dev/null
                    if _nyia_pc_rename "$store" "$pdir" "$stage" "${rel##*/}"; then echo accepted; return 0; fi ;;
            esac
        fi
        _nyia_pc_delete "$store" "$pdir" "$stage" 2>/dev/null
    fi
    # Not accepted, no terminal, or not a plain file/dir (a link, a FIFO, a hard link): moved aside.
    _nyia_pc_move_aside "$auth" "$rel" "$backup" || return 1
    echo "Nyia Keeper: moved $p aside to $backup/$rel (restore it on the host after checking it)." >&2
    echo moved
}

# --- destinations (R2e) -------------------------------------------------------------------------

# _nyia_pc_fix_entry <root> <rel> <f|d> [backup] — make <root>/<rel> a real entry of that kind. A link
# is removed as an entry (never followed). A real entry of the wrong type is moved to [backup] when given
# (S2: a user's folder is never deleted to make room for a file), else removed. Parents are fixed first.
_nyia_pc_fix_entry() {
    local root="$1" rel="$2" kind="$3" backup="${4:-}" cur="" comp rest="$2" p
    while [[ "$rest" == */* ]]; do
        comp="${rest%%/*}"; rest="${rest#*/}"
        p="$root/${cur:+$cur/}$comp"
        if [[ -L "$p" ]] || { [[ -e "$p" ]] && [[ ! -d "$p" ]]; }; then
            _nyia_pc_clear_entry "$root" "$cur" "$comp" "$backup" || return 1
        fi
        nyia_safe_mkdir_under "$root" "${cur:+$cur/}$comp" >/dev/null 2>&1 || return 1
        cur="${cur:+$cur/}$comp"
    done
    p="$root/$rel"
    if [[ -L "$p" ]] || { [[ "$kind" == d && -e "$p" && ! -d "$p" ]]; } || { [[ "$kind" == f && -e "$p" && ! -f "$p" ]]; }; then
        _nyia_pc_clear_entry "$root" "$cur" "${rel##*/}" "$backup" || return 1
    fi
    if [[ "$kind" == d ]]; then
        nyia_safe_mkdir_under "$root" "$rel" >/dev/null 2>&1 || return 1
    elif [[ ! -e "$p" ]]; then
        _nyia_pc_empty_body "$rel" | nyia_safe_write_under "$root" "$rel" 2>/dev/null || return 1
    fi
}

# _nyia_pc_clear_entry <root> <dir> <name> <backup|""> — a link: deleted as an entry, named. A real entry:
# moved aside to <backup> (rename(2), never followed) when given, else deleted as an entry.
_nyia_pc_clear_entry() {
    local p="$1/${2:+$2/}$3"
    if [[ ! -L "$p" && -n "$4" ]]; then
        _nyia_pc_move_aside "$1" "${2:+$2/}$3" "$4" || return 1
        echo "Nyia Keeper: moved $p aside to $4/${2:+$2/}$3 (the wrong type where a protected config path is mounted)." >&2
        return 0
    fi
    _nyia_pc_note_removed "$p"
    _nyia_pc_delete "$1" "$2" "$3"
}

_nyia_pc_note_removed() {
    local what="$1"
    [[ -L "$1" ]] && what="$1 -> $(readlink -- "$1" 2>/dev/null)"
    echo "Nyia Keeper: removed $what (a link or the wrong type where a protected config path is mounted)." >&2
}

# _nyia_pc_dest_ok <root> <rel> <f|d> — the re-check form: no change, 0 when already right.
_nyia_pc_dest_ok() {
    local root="$1" rel="$2"
    if [[ "$rel" == */* ]]; then nyia_dirs_are_real_under "$root" "${rel%/*}" >/dev/null 2>&1 || return 1; fi
    [[ ! -L "$root/$rel" ]] || return 1
    if [[ "$3" == d ]]; then [[ -d "$root/$rel" ]]; else [[ -f "$root/$rel" ]]; fi
}

# --- manifest + lock ----------------------------------------------------------------------------

# _nyia_pc_manifest_has <store> <kind> <rel>
_nyia_pc_manifest_has() {
    local m
    m="$(nyia_safe_read_file "$1/.nyia-protected" 2>/dev/null)" || return 1
    grep -qxE -- "$2 $(printf '%s' "$3" | sed 's/[.[\*^$]/\\&/g') [a-z]+" <<<"$m"
}

# _nyia_pc_manifest_add <store> <kind> <rel> <state>
_nyia_pc_manifest_add() {
    local m=""
    m="$(nyia_safe_read_file "$1/.nyia-protected" 2>/dev/null)" || m=""
    printf '%s%s %s %s\n' "${m:+$m$'\n'}" "$2" "$3" "$4" | ( umask 077; nyia_safe_write_file "$1/.nyia-protected" ) 2>/dev/null
}

# _nyia_pc_flock <fd> <seconds> — an exclusive flock(2) on <fd> (flock(1), else perl on the same fd, as
# the Plan 411 backup lock does). rc 1 = not taken in time. No tool at all: 0 with a note (the lock only
# serializes two first launches; the checks themselves do not depend on it).
_nyia_pc_flock() {
    if type -P flock >/dev/null 2>&1; then
        flock -w "$2" "$1" 2>/dev/null
        return
    fi
    if ! type -P perl >/dev/null 2>&1; then
        echo "Nyia Keeper: no flock or perl: the protected config is prepared without a lock" >&2
        return 0
    fi
    perl -MFcntl=:flock -e 'open(my $f, ">&=", $ARGV[0]) or exit 1;
        for (0 .. $ARGV[1] * 10) { exit 0 if flock($f, LOCK_EX | LOCK_NB); select(undef, undef, undef, 0.1) } exit 1' "$1" "$2" 2>/dev/null
}

# _nyia_pc_lock <store> — one launch at a time prepares a store (two first launches would both migrate).
# S5 (code review): a kernel flock on an fd held by this process, not a lock dir: it is released when
# the process ends, however it ends (Ctrl-C at the first-launch prompt, SIGKILL), so there is no stale
# lock and no lock is ever broken by age. A launch left at its prompt keeps the lock: another one waits
# NYIA_PC_LOCK_WAIT seconds (60), then refuses. A link or non-file at the lock path: refused, not followed.
_NYIA_PC_LOCK_FD=""
_nyia_pc_lock() {
    local lockf="$1/.nyia-lock" fd w="${NYIA_PC_LOCK_WAIT:-60}"
    [[ "$w" =~ ^[0-9]+$ ]] || w=60
    if [[ -L "$lockf" ]] || { [[ -e "$lockf" ]] && [[ ! -f "$lockf" ]]; }; then
        echo "Nyia Keeper: refusing to launch: the lock $lockf is a link or not a regular file (remove it on the host)" >&2
        return 1
    fi
    { exec {fd}<>"$lockf"; } 2>/dev/null || { echo "Nyia Keeper: refusing to launch: cannot open the lock $lockf" >&2; return 1; }
    if ! _nyia_pc_flock "$fd" "$w"; then
        exec {fd}>&-
        echo "Nyia Keeper: another launch is preparing $1 (it may be waiting for an answer at its prompt); try again" >&2
        return 1
    fi
    _NYIA_PC_LOCK_FD="$fd"
}
_nyia_pc_unlock() {
    [[ -n "$_NYIA_PC_LOCK_FD" ]] && exec {_NYIA_PC_LOCK_FD}>&-
    _NYIA_PC_LOCK_FD=""
}

# --- the launch API -----------------------------------------------------------------------------

# State for this process. NYIA_PC_ROWS: "<kind>TAB<rel>TAB<source>" per path of the prepared dir; kind
# f/d = a read-only bind of <source>, t = a fresh tmpfs per launch (source "-").
NYIA_PC_PREPARED=""; NYIA_PC_STORE=""; NYIA_PC_ROWS=(); NYIA_PC_ARGS=(); _NYIA_PC_H=""

# nyia_pc_store_ok <store> <home> — the store root: real dirs from <home> down, ours, no ':' or ',' (docker -v).
nyia_pc_store_ok() {
    local -x LC_ALL=C
    local store="$1" home="${2%/}"
    [[ -n "$home" && "$store" == "$home/protected/"?* && ! "$store" =~ [:,[:cntrl:]] ]] || return 1
    nyia_dirs_are_real_under "$home" "${store#"$home/"}" >/dev/null 2>&1 && [[ -O "$store" ]]
}

# nyia_pc_prepare <assistant> <auth_dir> — once per process and dir: store created (0700), each row
# migrated on its first protected launch (OWNER-4), validated (R2b; a failure binds an empty
# placeholder, one warning), its destination prepared in the auth dir (R2e). 1 = do not launch.
nyia_pc_prepare() {
    local a="$1" auth="${2%/}" home store kind rel state backup rows line t rc=0
    [[ "$NYIA_PC_PREPARED" == "$a|$auth" ]] && return 0
    NYIA_PC_ROWS=(); NYIA_PC_STORE=""; NYIA_PC_PREPARED=""
    [[ -n "$(nyia_pc_inventory "$a")" ]] || { NYIA_PC_PREPARED="$a|$auth"; return 0; }
    declare -f nyia_safe_write_under >/dev/null 2>&1 && declare -f _prop_delete_entry >/dev/null 2>&1 || {
        echo "Nyia Keeper: refusing to launch: the no-follow helpers for the protected config are missing" >&2; return 1; }
    [[ -d "$auth" && ! -L "$auth" ]] || { echo "Nyia Keeper: refusing to launch: $auth is not a real directory" >&2; return 1; }
    local _PC_BASE _PC_STORE
    _nyia_pc_locate "$auth" || { echo "Nyia Keeper: refusing to launch: no protected config path for $auth" >&2; return 1; }
    home="$_PC_BASE"; store="$_PC_STORE"
    ( umask 077; nyia_safe_mkdir_under "$home" "${store#"$home/"}" ) >/dev/null 2>&1
    if ! nyia_pc_store_ok "$store" "$home"; then
        echo "Nyia Keeper: refusing to launch: the protected config dir $store is a link, not yours, or not a plain path" >&2
        return 1
    fi
    chmod 700 "$store" 2>/dev/null || true
    _nyia_pc_lock "$store" || return 1
    _NYIA_PC_H="$home"
    backup="$(_nyia_pc_backup_dir "$home" "$store")"
    rows="$(nyia_pc_inventory "$a")"
    while read -r kind rel <&3; do
        [[ -n "$rel" ]] && _nyia_pc_rel_ok "$rel" || continue
        _nyia_pc_store_row "$a" "$auth" "$store" "$kind" "$rel" "$backup" || { rc=1; break; }
        while read -r line; do
            [[ -n "$line" ]] || continue
            [[ "$kind" == d ]] && nyia_safe_mkdir_under "$store" "$rel/$line" >/dev/null 2>&1   # tmpfs mountpoint
        done < <(nyia_pc_tmpfs_rels "$a" | sed -n "s#^$rel/##p")
        _nyia_pc_add_row "$a" "$auth" "$store" "$kind" "$rel" "$backup" || { rc=1; break; }
    done 3<<< "$rows"
    if (( rc == 0 )); then
        # R1b: the scripts the protected settings name, re-derived at every launch (a host edit may add one).
        while read -r kind rel <&3; do
            [[ -n "$rel" ]] || continue
            _nyia_pc_covered "$rel" && continue
            _nyia_pc_store_row "$a" "$auth" "$store" "$kind" "$rel" "$backup" || { rc=1; break; }
            _nyia_pc_add_row "$a" "$auth" "$store" "$kind" "$rel" "$backup" || { rc=1; break; }
        done 3< <(nyia_pc_referenced "$a" "$store" "$auth")
    fi
    if (( rc == 0 )); then
        # S3: the top-level per-launch dirs (a real dir in the auth dir is their mountpoint).
        while read -r t <&3; do
            [[ -n "$t" && "$t" != */* ]] && _nyia_pc_rel_ok "$t" || continue
            _nyia_pc_fix_entry "$auth" "$t" d "$backup" || { rc=1; break; }
            NYIA_PC_ROWS+=("t"$'\t'"$t"$'\t'"-")
        done 3< <(nyia_pc_tmpfs_rels "$a")
    fi
    _nyia_pc_unlock
    (( rc == 0 )) || { echo "Nyia Keeper: refusing to launch: the protected config of $a could not be prepared" >&2; return 1; }
    NYIA_PC_STORE="$store"; NYIA_PC_PREPARED="$a|$auth"
}

# _nyia_pc_store_row <assistant> <auth> <store> <kind> <rel> <backup> — the store copy of one row: the
# first protected launch migrates it (OWNER-4); a missing one is made empty.
_nyia_pc_store_row() {
    local a="$1" auth="$2" store="$3" kind="$4" rel="$5" backup="$6" state
    if ! _nyia_pc_manifest_has "$store" "$kind" "$rel"; then
        state="$(_nyia_pc_migrate_one "$a" "$auth" "$store" "$kind" "$rel" "$backup")" || return 1
        [[ "$state" == accepted ]] || _nyia_pc_fix_entry "$store" "$rel" "$kind" "$backup.store" || return 1
        _nyia_pc_manifest_add "$store" "$kind" "$rel" "$state" || return 1
    fi
    [[ -e "$store/$rel" || -L "$store/$rel" ]] || _nyia_pc_fix_entry "$store" "$rel" "$kind" 2>/dev/null || true
    return 0
}

# _nyia_pc_covered <rel> — already a row, or below a protected dir row.
_nyia_pc_covered() {
    local r _PK _PR _PS
    for r in ${NYIA_PC_ROWS[@]+"${NYIA_PC_ROWS[@]}"}; do
        _nyia_pc_split "$r"
        [[ "$1" == "$_PR" ]] && return 0
        [[ "$_PK" == d && "$1" == "$_PR/"* ]] && return 0
    done
    return 1
}

# _nyia_pc_add_row <assistant> <auth> <store> <kind> <rel> — validate the source (R2b), prepare the
# destination (R2e), record "<kind> <rel> <source>".
_nyia_pc_add_row() {
    local a="$1" auth="$2" store="$3" kind="$4" rel="$5" backup="${6:-}" src="$3/$5"
    if ! _nyia_pc_source_ok "$kind" "$src"; then
        echo "Nyia Keeper: WARNING: $src is not a plain $( [[ $kind == d ]] && echo directory || echo file ) of yours (a link, a hard link, a special file or another owner below it): an empty one is used this session." >&2
        src="$(_nyia_pc_placeholder "$store" "$kind" "$rel")" || return 1
    fi
    _nyia_pc_fix_entry "$auth" "$rel" "$kind" "$backup" || return 1
    NYIA_PC_ROWS+=("$kind"$'\t'"$rel"$'\t'"$src")
}

# nyia_pc_mount_args <assistant> <auth_dir> <alias>... — NYIA_PC_ARGS: one read-only bind per protected
# path at EVERY alias (R2), and the per-launch tmpfs dirs. Prepares first when not done for this dir.
nyia_pc_mount_args() {
    local a="$1" auth="${2%/}" al r t _PK _PR _PS; shift 2
    NYIA_PC_ARGS=()
    nyia_pc_prepare "$a" "$auth" || return 1
    for al in "$@"; do
        for r in ${NYIA_PC_ROWS[@]+"${NYIA_PC_ROWS[@]}"}; do
            _nyia_pc_split "$r"
            if [[ "$_PK" == t ]]; then
                NYIA_PC_ARGS+=(--mount "type=tmpfs,destination=$al/$_PR,tmpfs-mode=1777")
                continue
            fi
            NYIA_PC_ARGS+=(-v "$_PS:$al/$_PR:ro")
            # A tmpfs inside a protected dir needs its mountpoint, which only the store copy holds.
            if [[ "$_PK" == d && "$_PS" == "$NYIA_PC_STORE/$_PR" ]]; then
                while read -r t; do
                    [[ -n "$t" && "$t" == "$_PR/"* ]] && NYIA_PC_ARGS+=(--mount "type=tmpfs,destination=$al/$t,tmpfs-mode=1777")
                done < <(nyia_pc_tmpfs_rels "$a")
            fi
        done
    done
    return 0
}

# nyia_pc_recheck <auth_dir> [mounted_dir]... — the last check before `docker run` (Plan 373 R3 style):
# every source still valid, every destination still a real entry under real dirs, and the store not
# inside any dir this launch mounts (VOLUME_ARGS sources and the extra dirs). 1 = abort the launch.
nyia_pc_recheck() {
    local auth="${1%/}" r d _PK _PR _PS; shift
    [[ ${#NYIA_PC_ROWS[@]} -gt 0 ]] || return 0
    if declare -f _nyia_collect_bind_sources >/dev/null 2>&1; then
        _nyia_collect_bind_sources
        for d in ${_NYIA_BIND_SOURCES[@]+"${_NYIA_BIND_SOURCES[@]}"} "$@"; do
            [[ -n "$d" ]] || continue
            if _nyia_path_is_inside "$NYIA_PC_STORE" "$d"; then
                echo "Nyia Keeper: refusing to launch: the protected config $NYIA_PC_STORE is inside the mounted $d" >&2
                return 1
            fi
        done
    fi
    for r in "${NYIA_PC_ROWS[@]}"; do
        _nyia_pc_split "$r"
        if [[ "$_PK" == t ]]; then
            _nyia_pc_dest_ok "$auth" "$_PR" d && continue
        elif _nyia_pc_source_ok "$_PK" "$_PS" && _nyia_pc_dest_ok "$auth" "$_PR" "$_PK"; then
            continue
        fi
        echo "Nyia Keeper: refusing to launch: the protected config path $_PR changed since it was checked" >&2
        return 1
    done
}

# nyia_pc_source_root <assistant> <auth_dir> <rel> — where the host reads <rel> from: the store when
# the path is protected for the prepared dir (the Plan 400 hook gate reads what the session will see).
nyia_pc_source_root() {
    local r _PK _PR _PS
    if [[ "$NYIA_PC_PREPARED" == "$1|${2%/}" ]]; then
        for r in ${NYIA_PC_ROWS[@]+"${NYIA_PC_ROWS[@]}"}; do
            _nyia_pc_split "$r"
            [[ "$_PK" != t && "$_PR" == "$3" ]] && { printf '%s\n' "$NYIA_PC_STORE"; return 0; }
        done
    fi
    printf '%s\n' "${2%/}"
}

# nyia_pc_propagation_root <assistant> <auth_dir> <kind dir> — R2d: Nyia's own writes into a protected
# dir (skills/, agents/) go to the store, never to the shadowed rw path.
nyia_pc_propagation_root() {
    local store
    if nyia_pc_inventory "$1" | grep -qxF "d $3" && store="$(nyia_pc_store_for "$2")" \
       && [[ -d "$store" && ! -L "$store" ]] && _nyia_pc_manifest_has "$store" d "$3"; then
        printf '%s\n' "$store"; return 0
    fi
    printf '%s\n' "${2%/}"
}

# nyia_pc_session_end <assistant> <auth_dir> — R3: a CLI that tried to save a protected file leaves
# its temp file next to it in the rw dir (atomic save: write a temp, rename over the target; the
# rename fails on a read-only bind). Named once, then removed.
nyia_pc_session_end() {
    local a="$1" auth="${2%/}" r rel d b f found="" _PK _PR _PS
    [[ "$NYIA_PC_PREPARED" == "$a|$auth" ]] || return 0
    for r in ${NYIA_PC_ROWS[@]+"${NYIA_PC_ROWS[@]}"}; do
        _nyia_pc_split "$r"
        [[ "$_PK" == f ]] || continue
        rel="$_PR"; d=""; [[ "$rel" == */* ]] && d="${rel%/*}"; b="${rel##*/}"
        for f in "$auth/$rel".tmp* "$auth/${d:+$d/}.$b".*; do
            [[ -f "$f" && ! -L "$f" ]] || continue
            found+="  $rel"$'\n'
            _nyia_pc_delete "$auth" "$d" "${f##*/}" 2>/dev/null || true
            break
        done
    done
    [[ -n "$found" ]] || return 0
    printf '%s\n%s%s\n' "Nyia Keeper: the assistant tried to change protected config during this session (refused, read-only):" \
        "$found" "Edit it on the host: $NYIA_PC_STORE (nyia protected-config $a)." >&2
}

# nyia_pc_version_check <image> <assistant> — OWNER-5: the image's CLI version vs the inventory key.
# Read once per image id (cached in the host run dir); another version: one warning per version.
nyia_pc_version_check() {
    local img="$1" a="$2" want id run cache v seen
    want="$(nyia_pc_inventory_version "$a")" || return 0
    id="$(docker image inspect --format '{{.Id}}' "$img" 2>/dev/null)" || return 0
    id="${id#sha256:}"; [[ "$id" =~ ^[0-9a-f]{12,64}$ ]] || return 0
    run="$(nyia_host_run_dir 2>/dev/null)" || return 0
    cache="$run/cli-version-$id"
    if [[ -f "$cache" && ! -L "$cache" ]]; then
        v="$(nyia_safe_read_file "$cache" 2>/dev/null | head -1)"
    else
        NYIA_LABEL_ARGS=(); declare -F nyia_container_label_args >/dev/null 2>&1 && nyia_container_label_args helper "$a"   # Plan 421
        # shellcheck disable=SC2046  # word splitting wanted: these functions print docker options
        v="$(docker run --rm --network none $(nyia_local_only_pull_args 2>/dev/null) ${NYIA_LABEL_ARGS[@]+"${NYIA_LABEL_ARGS[@]}"} --entrypoint "$a" "$img" --version 2>/dev/null | head -1 | tr -d '\r')"
        [[ -n "$v" ]] && printf '%s\n' "$v" | nyia_safe_write_file "$cache" 2>/dev/null
    fi
    [[ "$v" == "$want" ]] && return 0
    seen="$run/cli-version-warned-$a-$(printf '%s' "$v" | nyia_sha256_stdin | cut -c1-16)"
    [[ -e "$seen" ]] && return 0
    : > "$seen" 2>/dev/null
    echo "Nyia Keeper: the protected-config list was checked on $a $want; this image runs ${v:-an unreadable version}. Known paths are protected; a new path of this version is not, until Nyia is updated." >&2
}

# nyia_pc_report <assistant> <auth_dir> — for `nyia protected-config`: what is protected, from where.
nyia_pc_report() {
    local a="$1" auth="${2%/}" store kind rel state rows home
    home="$(_nyia_pc_default_home)"
    store="$(nyia_pc_store_for "$auth")" || return 1
    echo "Protected config of $a (read-only in every session; edit these files on the host):"
    echo "  store: $store"
    printf '  %-34s %-5s %s\n' PATH KIND STATE
    while read -r kind rel; do
        [[ -n "$rel" ]] || continue
        state="not yet set up (next launch)"
        if [[ -L "$store/$rel" ]]; then state="a link: an empty one is used"
        elif [[ "$kind" == f && -s "$store/$rel" ]]; then state="$(wc -c < "$store/$rel" | tr -d ' ') bytes"
        elif [[ "$kind" == f && -f "$store/$rel" ]]; then state="empty"
        elif [[ "$kind" == d && -d "$store/$rel" ]]; then state="$(find -P "$store/$rel" -type f | wc -l | tr -d ' ') files"
        fi
        printf '  %-34s %-5s %s\n' "$rel" "$( [[ $kind == d ]] && echo dir || echo file )" "$state"
    done < <(nyia_pc_inventory "$a"; [[ -d "$store" ]] && nyia_pc_referenced "$a" "$store" "$auth" 2>/dev/null)
    rows="$(nyia_pc_tmpfs_rels "$a" | tr '\n' ' ')"
    [[ -n "$rows" ]] && echo "Fresh and empty at each launch (never shared between sessions): $rows"
    echo "Still writable by sessions (OWNER-6, open): $(nyia_pc_mixed "$a" | tr '\n' ' ')"
    echo "Sessions, history and memory: per project, in ${home:-~/.config/nyiakeeper}/projects/<id>/$a/ (Plan 418)"
}

# nyia_pc_install_shipped_agents <assistant> <auth_dir> <shipped agents base> — the image used to copy its
# shipped personas into the shared agents/ dir at every start (install_agents); that dir is read-only in
# the box now, so the host does it, with the same rules: an absent file is copied, an existing one is
# kept, except (vibe, Plan 403) a file byte-identical to an old shipped persona, which is replaced.
nyia_pc_install_shipped_agents() {
    local a="$1" store src="$3/${1/#opencodev2/opencode}" list="" f name sha   # 448: V2 takes V1's personas
    store="$(nyia_pc_propagation_root "$a" "$2" agents)"
    [[ "$store" != "${2%/}" && -d "$src" ]] || return 0
    [[ "$a" == vibe && -f "$3/vibe-legacy.sha256" ]] && list="$3/vibe-legacy.sha256"
    nyia_safe_mkdir_under "$store" agents >/dev/null 2>&1 || return 0
    for f in "$src"/*; do
        [[ -f "$f" && ! -L "$f" ]] || continue
        name="${f##*/}"
        if [[ ! -e "$store/agents/$name" && ! -L "$store/agents/$name" ]]; then
            ( umask 022; nyia_safe_write_under "$store" "agents/$name" < "$f" ) 2>/dev/null || true
        elif [[ -n "$list" && -f "$store/agents/$name" && ! -L "$store/agents/$name" ]]; then
            sha="$(nyia_safe_read_file "$store/agents/$name" | nyia_sha256_stdin)" || continue
            grep -qxF -- "$sha  $name" "$list" 2>/dev/null || continue
            ( umask 022; nyia_safe_write_under "$store" "agents/$name" < "$f" ) 2>/dev/null || true
        fi
    done
    return 0
}

# handle_protected_config_command <assistant> [--profile <name>] — `nyia protected-config`: prints
# which config paths of <assistant> are protected and where their host-owned copy is (R3: edit there).
# The profile is the one a launch would use: --profile, else the global auth_profile, else default.
handle_protected_config_command() {
    local -x LC_ALL=C
    local a="${1:-}" profile="" home auth d="${BASH_SOURCE[0]%/*}"
    shift || true
    [[ "${1:-}" == --profile && -n "${2:-}" ]] && profile="$2"
    case "$a" in
        claude|codex|opencode|opencodev2|vibe) ;;
        *) echo "Unknown or missing assistant (see nyia protected-config --help)" >&2; return 2 ;;
    esac
    if [[ -z "$profile" ]]; then
        profile="${NYIA_AUTH_PROFILE_CLI:-}"
        if [[ -z "$profile" ]]; then
            # shellcheck source=/dev/null
            declare -f resolve_config_value_raw >/dev/null 2>&1 || source "$d/command-policy.sh" 2>/dev/null || true
            declare -f resolve_config_value_raw >/dev/null 2>&1 \
                && profile="$(resolve_config_value_raw NYIA_AUTH_PROFILE "" "" 2>/dev/null)"
        fi
    fi
    [[ -z "$profile" || "$profile" =~ ^[A-Za-z0-9._-]+$ && "$profile" != *..* ]] || { echo "Invalid profile name: $(nyia_show_config_text "$profile")" >&2; return 2; }
    if ! declare -f nyia_safe_read_control_under >/dev/null 2>&1; then
        # shellcheck source=/dev/null
        source "$d/exclusions-cache-utils.sh" 2>/dev/null || { echo "exclusions-cache-utils.sh not found" >&2; return 1; }
    fi
    home="$(_nyia_pc_default_home)"
    auth="$home/$a"; [[ -n "$profile" && "$profile" != default ]] && auth="$home/profiles/$profile/$a"
    echo "Profile: ${profile:-default}"
    nyia_pc_report "$a" "$auth"
}
