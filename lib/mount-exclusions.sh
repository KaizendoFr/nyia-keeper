#!/usr/bin/env bash
# SPDX-License-Identifier: AGPL-3.0-or-later OR Proprietary
# Copyright (c) 2024 Nyia Keeper Contributors
# Nyia Keeper Mount Exclusions Library - KISS Design
# Simple Docker overlay mounts to exclude sensitive files

# Fallback print functions
if ! declare -f print_verbose >/dev/null 2>&1; then
    # Plan 453: the launchers load cli-parser.sh first (its print_verbose follows the log level). This fallback
    # keeps its own text, on stderr (Plan 515: callers capture stdout); the level debug opens it as well as VERBOSE.
    print_verbose() { [[ "${VERBOSE:-false}" == "true" || "${NYIA_LOG_LEVEL_EFFECTIVE-}" == "debug" ]] && echo "🔍 $*" >&2; return 0; }
fi

# Source shared cache utilities
# Keyed on a function the lib never exports: it exports get_exclusions_config_mtime, so a
# child bash would inherit that one alone and skip the rest (the safe writers).
if ! declare -f nyia_safe_write_under >/dev/null 2>&1; then
    source "$(dirname "${BASH_SOURCE[0]}")/exclusions-cache-utils.sh" 2>/dev/null || true
fi
# Plan 388: the exclusions.conf gate and the nested-project discovery (lib/project-trust.sh).
declare -f nyia_pt_gate_exclusions >/dev/null 2>&1 \
    || source "$(dirname "${BASH_SOURCE[0]}")/project-trust.sh" 2>/dev/null || true
# Plan 410: fail closed when the escaper lib could not be loaded (never print the raw text).
declare -f nyia_show_config_text >/dev/null 2>&1 \
    || nyia_show_config_text() { [[ -z "$1" ]] || printf '%s' '(unprintable value)'; }

# Inline fallback if portable_sha256sum not yet defined (defensive for isolated sourcing)
if ! declare -f portable_sha256sum >/dev/null 2>&1; then
    portable_sha256sum() {
        if command -v sha256sum >/dev/null 2>&1; then sha256sum
        elif command -v shasum >/dev/null 2>&1; then shasum -a 256
        else openssl dgst -sha256 | sed 's/^.* //'; fi
    }
fi

# Platform-aware case sensitivity for file matching
# Optional argument: project path — used to detect NTFS mounts on WSL2
# is_ntfs_path fallback, same heuristic as bin/common/shared.sh (kept when already
# defined). WHY: the runtime `nyia exclusions` dispatcher sources only the exclusion libs,
# and a missing function here made `list --recreate` write a case-sensitive cache on a
# WSL2 NTFS project, which the next launch trusts (Plan 373 step 19).
if ! declare -F is_ntfs_path >/dev/null 2>&1; then
    is_ntfs_path() {
        [[ "${1:-}" == /mnt/[a-z]/* ]]
    }
fi

get_find_case_args() {
    local project_path="${1:-}"
    if [[ "$(uname -s)" == "Darwin" ]]; then
        # macOS: case-insensitive filesystem
        echo "-iname"
    elif [[ -n "$project_path" ]] && is_ntfs_path "$project_path"; then
        # WSL2 NTFS mount: case-insensitive filesystem
        echo "-iname"
    else
        # Native Linux: case-sensitive filesystem
        echo "-name"
    fi
}

# Feature control
ENABLE_MOUNT_EXCLUSIONS=${ENABLE_MOUNT_EXCLUSIONS:-true}

# Exclusion cache logic version — bump this when exclusion scan logic changes
EXCL_CACHE_VERSION="7"   # 6: Plan 373 matcher (`!` overrides live; upgrade notice);
                         # 7: dependency dirs (node_modules ...) matched by dir patterns

# Compute a cache key combining logic version + exclusions.conf content hash.
# Returns: "<version>:<cksum_output>" or "<version>:noconf" if no config file.
# The scan mode (std|deep) is part of the key: a cache from the other mode is rescanned.
compute_cache_key() {
    local project_path="${1:-$(pwd)}"
    local conf_file mode
    # Plan 388: the content the scan uses (the gate's snapshot, when set), not the in-project file.
    _exclusion_conf_file "$project_path"; conf_file="$REPLY"
    exclusion_scan_mode; mode="$REPLY"
    if [[ -f "$conf_file" ]]; then
        echo "${EXCL_CACHE_VERSION}:$mode:$(cksum "$conf_file" 2>/dev/null | cut -d' ' -f1-2)"
    else
        echo "${EXCL_CACHE_VERSION}:$mode:noconf"
    fi
}

# === DEEP SCAN (opt-in, owner 2026-10-19) ===
# By default the scan does not search inside the dependency dirs (_SCAN_PRUNE_EXPR). The
# deep scan does: NYIA_EXCLUSIONS_DEEP_SCAN=true in the HOST's global nyia.conf, or
# EXCLUSION_SCAN_MODE=deep set by a caller for one run (`nyia exclusions list --deep`).
# WHY only the global conf: a project's .nyiakeeper/nyia.conf is writable from the
# container, which could switch the deep scan off for the next launch.
EXCL_DEEP_SCAN_KEY="NYIA_EXCLUSIONS_DEEP_SCAN"

# exclusion_deep_scan_conf — the host conf that holds the setting (same path rule as
# lib/command-policy.sh).
exclusion_deep_scan_conf() {
    printf '%s/nyia.conf' "${NYIA_CONFIG_HOME:-${HOME}/.config/nyiakeeper/config}"
}

# exclusion_deep_scan_setting — REPLY = the raw value of the last setting line ("" when
# absent). A literal parse: the file is never sourced (a value is text, never run).
exclusion_deep_scan_setting() {
    local -x LC_ALL=C
    local line conf
    REPLY=""
    conf="$(exclusion_deep_scan_conf)"
    [[ -f "$conf" && -r "$conf" ]] || return 0
    while IFS= read -r line || [[ -n "$line" ]]; do
        [[ "$line" =~ ^[[:space:]]*(export[[:space:]]+)?NYIA_EXCLUSIONS_DEEP_SCAN=(.*)$ ]] || continue
        line="${BASH_REMATCH[2]}"; line="${line%"${line##*[![:space:]]}"}"
        [[ "$line" =~ ^\"(.*)\"$ || "$line" =~ ^\'(.*)\'$ ]] && line="${BASH_REMATCH[1]}"
        REPLY="$line"
    done < "$conf"
    return 0
}

# The dependency dir names (the same as _SCAN_PRUNE_EXPR).
EXCL_DEPENDENCY_DIRS=(node_modules vendor site-packages __pycache__ .venv venv target)

# exclusion_in_dependency_dir <rel> — 0 when a parent dir of <rel> is a dependency dir
# (what only a deep scan reaches).
exclusion_in_dependency_dir() {
    local d
    for d in "${EXCL_DEPENDENCY_DIRS[@]}"; do
        [[ "$1" == "$d/"* || "$1" == */"$d/"* ]] && return 0
    done
    return 1
}

# exclusion_scan_mode — REPLY = deep or std: EXCLUSION_SCAN_MODE when a caller set it,
# else the host setting (exactly "true" = deep; anything else = std).
exclusion_scan_mode() {
    if [[ "${EXCLUSION_SCAN_MODE:-}" == deep || "${EXCLUSION_SCAN_MODE:-}" == std ]]; then
        REPLY="$EXCLUSION_SCAN_MODE"; return 0
    fi
    exclusion_deep_scan_setting
    if [[ "$REPLY" == true ]]; then REPLY=deep; else REPLY=std; fi
}

# exclusion_deep_scan_notice — the launch's one line when the deep scan is on, or a
# warning for a value that is neither true nor false (then the scan stays std).
exclusion_deep_scan_notice() {
    exclusion_deep_scan_setting
    case "$REPLY" in
        true) echo "Nyia Keeper: deep exclusion scan on ($EXCL_DEEP_SCAN_KEY in $(exclusion_deep_scan_conf)): dependency dirs (node_modules ...) are searched too; a fresh scan of a large one takes 1-2 s more" >&2 ;;
        false|"") ;;
        *) echo "Nyia Keeper: Warning: $EXCL_DEEP_SCAN_KEY='$(nyia_show_config_text "$REPLY")' in $(nyia_show_config_text "$(exclusion_deep_scan_conf)") is not true or false; the deep scan stays off" >&2 ;;
    esac
}

# Stub (placeholder) sources, bind-mounted over every excluded path. Set by
# setup_explanation_files to paths in the host-private run dir (Plan 373, risk L3:
# under /tmp any local user could pre-plant them). The empty defaults only keep
# `set -u` callers working; every mount path runs _stub_setup_or_fail first, which
# sets them or refuses the mount.
NYIA_STUB_FILE="${NYIA_STUB_FILE:-}"
NYIA_STUB_DIR="${NYIA_STUB_DIR:-}"
# The stub over exclusions.conf and .cache-meta (Plan 373 step 9): its own source, so
# the cache writer never lists the control files as user exclusions.
NYIA_CONTROL_STUB_FILE="${NYIA_CONTROL_STUB_FILE:-}"

_excluded_file_explanation() {
    cat << 'EOF'
🔒 FILE EXCLUDED FOR SECURITY

This file was automatically excluded from the container mount because it may contain sensitive information (secrets, credentials, API keys, etc.).

This is a security feature to prevent accidental exposure of sensitive data to AI assistants.

To include this file:
- Use --disable-exclusions flag to disable all exclusions
- Or, on the host and with no session running, add an override in
  .nyiakeeper/exclusions.conf (inside the container it is a read-only placeholder):
    !filename.yaml          (keeps all files named filename.yaml)
    !path/to/specific.yaml  (keeps only that exact path)

Nyia Keeper Mount Exclusions System
EOF
}

# The control-file stub. Its first line carries the pre-commit hook marker ("FILE EXCLUDED
# FOR SECURITY"), so a stub staged by `git add -A` in the container is refused (R11).
_control_file_explanation() {
    cat << 'EOF'
🔒 FILE EXCLUDED FOR SECURITY: Nyia Keeper control file.
Hidden from this container. Edit .nyiakeeper/exclusions.conf on the host (your editor, or nyia exclusions lockdown) when no session is running.
EOF
}

_excluded_dir_explanation() {
    cat << 'EOF'
# 🔒 Directory Excluded for Security

This directory was automatically excluded from the container mount because it may contain sensitive information.

This is a security feature to prevent accidental exposure of sensitive data to AI assistants.

## To include this directory:
- Use `--disable-exclusions` flag to disable all exclusions
- Or add an override in `.nyiakeeper/exclusions.conf`:
    ```
    !dirname/          # keeps all directories named dirname
    !path/to/dirname/  # keeps only that exact path
    ```

---
*Nyia Keeper Mount Exclusions System*
EOF
}

# _write_stub_source <path> <body> — (re)write a stub source only when it differs.
_write_stub_source() {
    local path="$1" body="$2" rc=0
    if [[ -f "$path" && ! -L "$path" ]] && [[ "$(cat -- "$path" 2>/dev/null)" == "$body" ]]; then
        return 0
    fi
    printf '%s\n' "$body" | nyia_safe_write_file "$path" || rc=$?
    if (( rc == 3 )) && [[ ! -L "$path" ]] && { [[ ! -e "$path" ]] || [[ -f "$path" ]]; }; then
        # No no-follow tool on this host. The run dir is host-private (0700, ours,
        # never mounted whole), so no container can redirect a plain write there.
        printf '%s\n' "$body" > "$path" || return 1
        rc=0
    fi
    return "$rc"
}

# Create explanation files for excluded content (in the host-private run dir).
# Returns 1 when they cannot be created safely: the caller must not mount anything.
setup_explanation_files() {
    local run_dir
    run_dir="$(nyia_host_run_dir "$@")" || return 1
    NYIA_STUB_FILE="$run_dir/nyia-excluded-file.txt"
    NYIA_STUB_DIR="$run_dir/nyia-excluded-dir"
    NYIA_CONTROL_STUB_FILE="$run_dir/nyia-control-file.txt"
    _write_stub_source "$NYIA_STUB_FILE" "$(_excluded_file_explanation)" || return 1
    _write_stub_source "$NYIA_CONTROL_STUB_FILE" "$(_control_file_explanation)" || return 1
    nyia_safe_mkdir_control_dir "$NYIA_STUB_DIR" || return 1
    _write_stub_source "$NYIA_STUB_DIR/README.md" "$(_excluded_dir_explanation)" || return 1
}

# nyia_host_sink_launch_guard <mounted_dir>... — 1 (one line on stderr) when a directory this launch
# mounts equals or lies inside the events dir of ANY run-dir candidate (<run dir>/events): a session mounted
# there could write the host log. A project that CONTAINS it (a session at $HOME or at the Nyia home) is NOT
# refused: owner decision D-20261214-193000-mf1a, a known limit (docs/MESH.md, Machine logs); the Plan 369a
# gate already refuses $HOME and the Nyia home. Narrow on purpose: only the events dirs are guarded, the
# wider "project inside the host run dir" case is not. No config key; it runs before any `docker run`.
nyia_host_sink_launch_guard() {
    local c d ev r
    local -a mounted=()
    # A mounted directory that cannot be resolved is refused with its own, true reason (fail closed).
    for d in "$@"; do
        [[ -n "$d" ]] || continue
        if ! r="$(_nyia_canonical_path "$d")"; then
            echo "Nyia Keeper: refusing to launch: cannot resolve the mounted directory $(nyia_show_config_text "$d")" >&2
            return 1
        fi
        mounted+=("$r")
    done
    # EVERY run-dir candidate's events folder is tested, not only the one this launch resolves to: an older
    # log may sit in a fallback candidate (owner decision D-20261214-101500-mf1b, round 2 review). Each
    # candidate is resolved once. One that cannot be resolved (a parent this user cannot enter, such as
    # ~/.cache at mode 000) is skipped: refusing here would give a false reason for every launch, and a
    # mounted directory reached by the same path could not have resolved above. Known limit: a mounted
    # directory that reaches that folder by ANOTHER path (a link around the locked folder) is not detected;
    # only the user can build that on their own host, and the host writer skips such a candidate too.
    while IFS= read -r c; do
        ev="$(_nyia_canonical_path "$c/events")" || continue
        for r in ${mounted[@]+"${mounted[@]}"}; do
            if [[ "$r" == "$ev" || "$r" == "${ev%/}/"* ]]; then
                echo "Nyia Keeper: refusing to launch: a mounted directory is or lies inside the host log folder $(nyia_show_config_text "$c/events"); start the session elsewhere" >&2
                return 1
            fi
        done
    done < <(_nyia_run_dir_candidates)
    return 0
}

# _stub_setup_or_fail <mounted_dir>... — setup_explanation_files (stub sources outside
# every mounted dir), or an empty VOLUME_ARGS + error (fail closed: without a safe
# placeholder nothing may be mounted).
_stub_setup_or_fail() {
    # Plan 438 R10 (owner decision D-20261214-101500-mf1b): never mount the host events log folder.
    nyia_host_sink_launch_guard "$@" || { VOLUME_ARGS=(); return 1; }
    if ! setup_explanation_files "$@"; then
        VOLUME_ARGS=()
        echo "Nyia Keeper: cannot create the exclusion placeholders safely; refusing to mount the project" >&2
        return 1
    fi
}

# The header of a new .nyiakeeper/exclusions.conf (written by exclusions_init, and by
# every launch that finds no conf: Plan 373 step 9, the conf must exist to be stubbed).
_exclusions_conf_template() {
    cat << 'EOF'
# Nyia Keeper Mount Exclusions Configuration
# Project-specific patterns to exclude from Docker mounts.
# Edit this file on the HOST, when no session is running: containers see a placeholder.
#
# Pattern matching follows gitignore conventions:
#
#   .env                   # File named .env ANYWHERE in the tree (no path separator)
#   secrets/               # Any directory named 'secrets' anywhere
#   *.backup               # Matches by extension anywhere (glob)
#   config/database.yml    # ONLY at project root (has a path separator)
#   /notes.txt             # ONLY at project root (leading /)
#   /src/                  # ONLY root-level src/ (leading /)
#   **/private-logs/       # private-logs/ ANYWHERE, the root included (**/ prefix)
#   **/config/db.yml       # config/db.yml ANYWHERE, the root included
#
# Override exclusions with ! prefix (same rules apply):
#   !.env.example          # Keep visible anywhere
#   !config/database.yml   # Keep visible at root only
#   !**/fixtures/test.key  # Keep visible anywhere
#
# Key rules:
#   - No '/' in pattern  -> matches anywhere (by name)
#   - Contains '/'       -> anchored to project root
#   - Leading '/'        -> root-anchored
#   - '**/' prefix       -> anywhere, the root included
#   - Trailing '/'       -> directory only (without it: files only)
#   - '#' at line start  -> comment
#   - node_modules, vendor, .venv, target ... are not searched inside: a
#     file pattern never reaches a file in them; hide the dir (node_modules/)
#   - A '!' line cannot re-include a file inside an excluded directory
#     (as in gitignore): re-include the directory itself, e.g. !secrets/
#
# Note: Built-in security patterns (200+) are always applied first.
# This file adds project-specific exclusions. Check the result: nyia exclusions list

# Your project-specific exclusions:

EOF
}

# Classify a user exclusion pattern using gitignore-like semantics.
# Input:  raw line from exclusions.conf (already trimmed, not a comment)
# Output: prints "strategy:is_dir:is_negation:cleaned_pattern"
#   strategy:  "basename" (match anywhere) or "root-anchored" (root-level only)
#   is_dir:    "true" if trailing / was present (directory-only)
#   is_negation: "true" if ! prefix was present (override/force-include)
#   cleaned_pattern: pattern with prefixes/suffixes stripped. It may itself contain ':'
#     (Plan 373), so read it as "${classified#*:*:*:}", never "${classified##*:}".
#
# Classification rules (gitignore-compliant):
#   1. Strip ! prefix → negation flag
#   2. Strip trailing / → is_dir flag
#   3. **/ prefix → strip, strategy = "basename" (match anywhere; with a '/' left in
#      the cleaned pattern, e.g. **/a/b, it matches a/b at any depth, the root included)
#   4. Leading / → strip, strategy = "root-anchored"
#   5. Contains / → strategy = "root-anchored"
#   6. No / → strategy = "basename"
#
# Note: wildcard * can cross path segments in find -path (known divergence from
# pure gitignore FNM_PATHNAME). Acceptable for exclusion use cases.
classify_user_pattern() {
    _classify_user_pattern_into "$1"
    printf '%s\n' "$REPLY"
}

# _classify_user_pattern_into <raw> — classify_user_pattern without a fork: sets REPLY.
_classify_user_pattern_into() {
    local raw="$1" is_negation="false" is_dir="false" strategy="basename"
    [[ "$raw" == "!"* ]] && { is_negation="true"; raw="${raw#!}"; }
    [[ "$raw" == */ ]] && { is_dir="true"; raw="${raw%/}"; }
    if [[ "$raw" == "**/"* ]]; then
        raw="${raw#\*\*/}"
    elif [[ "$raw" == "/"* ]]; then
        raw="${raw#/}"; strategy="root-anchored"
    elif [[ "$raw" == */* ]]; then
        strategy="root-anchored"
    fi
    REPLY="${strategy}:${is_dir}:${is_negation}:${raw}"
}

# _exclusion_trim <line> — sets REPLY to the line without leading/trailing whitespace
# (CR included, so a CRLF conf works). Pure bash (Plan 373 N8): the old `echo | xargs`
# dropped a line holding an apostrophe and ate backslashes.
_exclusion_trim() {
    local s="$1"
    s="${s#"${s%%[![:space:]]*}"}"
    REPLY="${s%"${s##*[![:space:]]}"}"
}

# _exclusion_unquote <pattern> — sets REPLY to <pattern> with its shell quotes removed,
# as dev's `echo "$line" | xargs` did (review MF-2: `"*.priv"` and `'*.priv'` must keep
# hiding *.priv). A matched "..." or '...' pair is dropped wherever it sits, its content
# kept literally. Deliberate differences from xargs (Plan 373 N8/R7): an unbalanced quote
# keeps the whole pattern literal (xargs dropped the line: `it's.key` hid nothing), and a
# backslash outside quotes is kept with the next char for the glob (so `\"` is a literal
# quote, never an opener). A leading `!` stays the override marker; a `!` that only
# appears once the quotes are gone (`"!x"`) was a literal name in dev, so it is escaped.
# A final unpaired backslash is dropped, as xargs did (security review R2: `foo\` hid
# `foo` in dev; kept, it is a broken glob that matches nothing).
_exclusion_unquote() {
    local s="$1" out="" q="" c bang="" i
    [[ "$s" == *[\"\']* || "$s" == *\\ ]] || { REPLY="$s"; return 0; }
    [[ "$s" == "!"* ]] && { bang="!"; s="${s#!}"; }
    for (( i = 0; i < ${#s}; i++ )); do
        c="${s:i:1}"
        if [[ -n "$q" ]]; then
            [[ "$c" == "$q" ]] && q="" || out+="$c"
        elif [[ "$c" == '"' || "$c" == "'" ]]; then q="$c"
        elif [[ "$c" == '\' ]]; then
            (( i + 1 < ${#s} )) && out+="$c${s:i+1:1}"; i=$((i + 1))
        else out+="$c"; fi
    done
    [[ -n "$q" ]] && { REPLY="$1"; return 0; }          # unbalanced: literal (N8)
    [[ -z "$bang" && "$out" == "!"* ]] && out="\\$out"   # "!x" = the name !x
    REPLY="$bang$out"
}

# Bounds on exclusions.conf (Plan 373 review MF-1). Every pattern becomes a find
# argument, and the kernel refuses one argument over 128 KiB (MAX_ARG_STRLEN) and an
# argv+env over ARG_MAX (2 MiB on Linux, 1 MiB on macOS); then find never runs. With
# these caps the largest find argv stays well under 1 MiB for a project path of normal
# length (about 2 copies of the 128 KiB of pattern text, plus 2 copies of the project
# path per pattern). A pattern longer than PATH_MAX (4096) matches no real path, and
# 1000 patterns is far beyond any hand-written conf; the count also bounds the pure-bash
# `!` matching (matched paths x overrides). Over a cap the launch is REFUSED, never
# truncated: a dropped positive line would hide less.
EXCLUSION_CONF_MAX_BYTES=131072
EXCLUSION_CONF_MAX_PATTERNS=1000
EXCLUSION_PATTERN_MAX_BYTES=4096

# _exclusion_conf_file <base> — REPLY = the exclusions.conf that governs <base>. WHY a dynamic scope pair
# and not an argument through every scan function: the scan has one caller that differs, a member of a
# consolidated workspace, whose conf is a private snapshot of projects/<id>/exclusions.conf (R4).
_exclusion_conf_file() {
    REPLY="$1/.nyiakeeper/exclusions.conf"
    if [[ -n "${_NYIA_EXCL_CONF_BASE:-}" && "$1" == "$_NYIA_EXCL_CONF_BASE" ]]; then REPLY="$_NYIA_EXCL_CONF_FILE"; fi
}

# exclusion_conf_check_limits <project> — 0 when the conf is within the bounds (or
# absent); else 1 with a "refusing to launch" message naming the bound.
exclusion_conf_check_limits() {
    local conf size
    _exclusion_conf_file "$1"; conf="$REPLY"
    [[ -f "$conf" ]] || return 0
    size="$(wc -c < "$conf" 2>/dev/null)"; size="${size//[[:space:]]/}"
    if [[ ! "$size" =~ ^[0-9]+$ ]] || (( size > ${EXCLUSION_CONF_MAX_BYTES:-131072} )); then
        _refuse_conf_limit "$conf" "it is ${size:-unreadable} bytes, the limit is ${EXCLUSION_CONF_MAX_BYTES:-131072}"
        return 1
    fi
    _exclusion_conf_patterns_within_limits "$conf"
}

# _exclusion_conf_patterns_within_limits <conf> — the per-pattern length (in BYTES:
# LC_ALL=C) and the pattern count, comments and blank lines not counted.
_exclusion_conf_patterns_within_limits() {
    local -x LC_ALL=C
    local line count=0 max_len="${EXCLUSION_PATTERN_MAX_BYTES:-4096}"
    local max_n="${EXCLUSION_CONF_MAX_PATTERNS:-1000}"
    while IFS= read -r line || [[ -n "$line" ]]; do
        _exclusion_trim "$line"
        [[ -z "$REPLY" || "$REPLY" == "#"* ]] && continue
        if (( ${#REPLY} > max_len )); then
            _refuse_conf_limit "$1" "a pattern is ${#REPLY} bytes long, the limit is $max_len"; return 1
        fi
        if (( ++count > max_n )); then
            _refuse_conf_limit "$1" "it has more than $max_n patterns"; return 1
        fi
    done < "$1"
    return 0
}

_refuse_conf_limit() {
    echo "Nyia Keeper: refusing to launch: $1 is too large to scan safely ($2); shorten it" >&2
}

# _exclusion_conf_lines <project> — the classified pattern lines of the project's
# exclusions.conf, one per line (comments, blank lines and empty patterns dropped).
_exclusion_conf_lines() {
    local conf line
    _exclusion_conf_file "$1"; conf="$REPLY"
    [[ -f "$conf" ]] || return 0
    while IFS= read -r line || [[ -n "$line" ]]; do
        _exclusion_trim "$line"
        [[ -z "$REPLY" || "$REPLY" == "#"* ]] && continue
        _exclusion_unquote "$REPLY"
        _classify_user_pattern_into "$REPLY"
        _git_internal_pattern "${REPLY#*:*:*:}" && continue   # Plan 473 R3 (warned by _warn_git_patterns)
        [[ -n "${REPLY#*:*:*:}" ]] && printf '%s\n' "$REPLY"
    done < "$conf"
    return 0
}

# _warn_git_patterns <project> — Plan 473 R3: one stderr line per conf pattern that names `.git` or
# something inside it. The scan never enters `.git`, so such a line hides nothing; saying so beats a
# silent no-op. Called once per launch, by the scan or by the cache read (not both).
_warn_git_patterns() {
    local conf line orig
    _exclusion_conf_file "$1"; conf="$REPLY"
    [[ -f "$conf" ]] || return 0
    while IFS= read -r line || [[ -n "$line" ]]; do
        _exclusion_trim "$line"; orig="$REPLY"
        [[ -z "$orig" || "$orig" == "#"* ]] && continue
        _exclusion_unquote "$orig"
        _classify_user_pattern_into "$REPLY"
        _git_internal_pattern "${REPLY#*:*:*:}" || continue
        nyia_display_safe "$orig"
        echo "Nyia Keeper: Warning: the pattern '$REPLY' in exclusions.conf names something inside .git, which is never scanned, so it hides nothing" >&2
    done < "$conf"
    return 0
}

# _exclusion_override_entries <project> — one "<classified>\0<line as written>\0" pair per
# `!` line of the conf, classified as _exclusion_conf_lines does (so a quoted "!x", a
# literal name, is not one). For messages only: the OD-1 warning and the upgrade notice
# name the line the user wrote, not its normalised form.
_exclusion_override_entries() {
    local conf line orig neg
    _exclusion_conf_file "$1"; conf="$REPLY"
    [[ -f "$conf" ]] || return 0
    while IFS= read -r line || [[ -n "$line" ]]; do
        _exclusion_trim "$line"; orig="$REPLY"
        [[ "$orig" == "!"* ]] || continue
        _exclusion_unquote "$orig"
        _classify_user_pattern_into "$REPLY"
        neg="${REPLY#*:*:}"; neg="${neg%%:*}"   # field 3 (a cleaned name may hold ':')
        [[ "$neg" == true && -n "${REPLY#*:*:*:}" ]] && printf '%s\0%s\0' "$REPLY" "$orig"
    done < "$conf"
    return 0
}

# _user_patterns <project> <is_dir> <is_negation> <kind> — the cleaned user patterns
# of one class. kind: "name" (no '/', for find -name), "path" (root-anchored cleaned,
# or "**/a/b" for a match-anywhere pattern that holds a '/'), "raw" (as written, minus
# the '!' and the trailing '/'; read back by is_path_overridden).
_user_patterns() {
    local want_dir="$2" want_neg="$3" kind="$4" c strategy is_dir neg cleaned
    while IFS= read -r c; do
        strategy="${c%%:*}"; is_dir="${c#*:}"; is_dir="${is_dir%%:*}"
        neg="${c#*:*:}"; neg="${neg%%:*}"; cleaned="${c#*:*:*:}"
        [[ "$is_dir" == "$want_dir" && "$neg" == "$want_neg" ]] || continue
        case "$kind" in
            name) [[ "$strategy" == basename && "$cleaned" != */* ]] && printf '%s\n' "$cleaned" ;;
            path) _user_path_form "$strategy" "$cleaned" ;;
            raw)  _user_raw_form "$strategy" "$cleaned" ;;
        esac
    done < <(_exclusion_conf_lines "$1")
    return 0
}

# _user_path_form <strategy> <cleaned> — the find -path form of a pattern that holds a
# '/' or is root-anchored (nothing for a plain basename: that one is a find -name).
# A root-anchored pattern with no '/' left keeps a leading '/' ("/x"), so the matcher
# still anchors it instead of taking it for a basename.
_user_path_form() {
    if [[ "$1" == root-anchored && "$2" != */* ]]; then
        printf '/%s\n' "$2"
    elif [[ "$1" == root-anchored ]]; then
        printf '%s\n' "$2"
    elif [[ "$2" == */* ]]; then
        printf '**/%s\n' "$2"
    fi
}

# _user_raw_form <strategy> <cleaned> — the override as is_path_overridden reads it.
_user_raw_form() {
    if [[ "$1" == root-anchored && "$2" != */* ]]; then
        printf '/%s\n' "$2"
    elif [[ "$1" == basename && "$2" == */* ]]; then
        printf '**/%s\n' "$2"
    else
        printf '%s\n' "$2"
    fi
}

# Get user-defined exclusion patterns from .nyiakeeper/exclusions.conf: the basename
# file patterns (no '/', match anywhere; '**/x' is one of them).
get_user_exclusion_patterns() {
    _user_patterns "${1:-$(pwd)}" false false name
}

# Get user-defined directory exclusion patterns (basename dir patterns, 'x/' or '**/x/').
get_user_exclusion_dirs() {
    _user_patterns "${1:-$(pwd)}" true false name
}

# Get user-defined file exclusion patterns that need `find -path`: root-anchored ones
# ('a/b' and '/a/b' print as "a/b"; '/x' prints as "/x") and match-anywhere ones that
# hold a '/' ('**/a/b', printed as is).
get_user_exclusion_file_paths() {
    _user_patterns "${1:-$(pwd)}" false false path
}

# Built-in (NON-OVERRIDABLE) file-path exclusions — SECURITY (Plan 314).
# The raw creds/env credential file is parsed HOST-SIDE and forwarded into the
# container as allow-listed env vars (bin/common-functions.sh get_creds_env_args);
# no in-container code reads the raw file, so stubbing it is safe defense-in-depth
# and stops an (untrusted-mesh) reviewer from reading raw secrets in-container.
# Anchored to the exact `env` files ONLY — deliberately NOT the private/ or creds/
# subtrees, because .nyiakeeper/private/network-allow.conf (read in-container by the
# egress firewall) and .nyiakeeper/cli-runner-access/id-runner (sidecar ssh key) are
# legitimate in-container reads that MUST stay visible. Non-overridable by design so
# an exclusions.conf `!` re-include cannot re-open the hole.
get_builtin_exclusion_file_paths() {
    echo ".nyiakeeper/private/creds/env"
    echo ".nyiakeeper/creds/env"
}

# ---- Plan 409 (R4, R4b): a planted entry at a stubbed creds/env path ---------------------------
# A box can plant a link (or a dir / FIFO / socket) at .nyiakeeper/private/creds/env or
# .nyiakeeper/creds/env. Following it (`[[ -e ]]`) made Docker bind the stub over a container path
# that is a symlink: runc "file exists" on EVERY later launch. Owner decision Q-409-1 (b): such an
# entry is RENAMED ASIDE on the host (the entry itself, never its target; one rename(2) in a pinned
# dir; nothing is ever deleted), one warning, and the launch continues. A linked or non-directory
# PARENT is never renamed nor written through: refused only when env resolves through it.

# nyia_creds_env_moved_name — REPLY = env.nyia-moved-<UTC>-<16 hex from /dev/urandom>. The 64-bit
# random part is the destination guarantee: rename(2) replaces an existing destination, and no other
# process knows the name before it exists (a pre-check catches an accidental clash).
nyia_creds_env_moved_name() {
    local ts hex
    ts=$(date -u +%Y%m%dT%H%M%SZ 2>/dev/null) || return 1
    hex=$(od -An -N8 -tx1 /dev/urandom 2>/dev/null) || return 1
    hex="${hex//[!0-9a-f]/}"
    [[ ${#hex} -eq 16 && "$ts" =~ ^[0-9]{8}T[0-9]{6}Z$ ]] || return 1
    REPLY="env.nyia-moved-$ts-$hex"
}

# _nyia_entry_kind <path> — REPLY = absent | regular | link | directory | special file.
# lstat-style tests only: never follows the entry, never opens it (a FIFO would block).
_nyia_entry_kind() {
    if [[ -L "$1" ]]; then REPLY="link"
    elif [[ ! -e "$1" ]]; then REPLY="absent"
    elif [[ -f "$1" ]]; then REPLY="regular"
    elif [[ -d "$1" ]]; then REPLY="directory"
    else REPLY="special file"; fi
}

_nyia_stub_shown() {   # <path> — REPLY = the path fit for the terminal (escaped)
    if declare -F nyia_escape_text >/dev/null 2>&1 && nyia_escape_text "$1"; then return 0; fi
    printf -v REPLY '%q' "$1"
}

# _nyia_stub_first_bad_parent <base> <rel_dir> — walk from <base>: 0 every component is a real dir;
# 1 the FIRST link / non-directory component is in REPLY (_NYIA_BAD_KIND = link|file); 2 a component
# is absent (nothing below it to hide).
_nyia_stub_first_bad_parent() {
    local cur="$1" rest="$2" comp
    while [[ -n "$rest" ]]; do
        comp="${rest%%/*}"
        if [[ "$rest" == */* ]]; then rest="${rest#*/}"; else rest=""; fi
        cur="$cur/$comp"
        if [[ -L "$cur" ]]; then REPLY="$cur"; _NYIA_BAD_KIND="link"; return 1
        elif [[ ! -e "$cur" ]]; then return 2
        elif [[ ! -d "$cur" ]]; then REPLY="$cur"; _NYIA_BAD_KIND="file"; return 1; fi
    done
    return 0
}

# _nyia_stub_move_aside <base> <rel_dir> — rename <base>/<rel_dir>/env aside, in a subshell pinned
# to that checked directory, on bare names. Prints the kind and the new name (2 lines) on success.
# Exit: 0 moved | 1 rename failed | 2 a REGULAR file was moved (source swap) | 3 pinned cd refused |
# 4 the new name exists | 5 env is now a regular file (not moved) | 6 env is now absent | 7 no name.
_nyia_stub_move_aside() {
    local dir="$1/$2" canon name
    # The expected physical dir is built from the ROOT's physical path plus the checked relative
    # components (as nyia_safe_write_under does): resolving "$dir" itself would follow a parent that
    # a running box swapped for a link after the walk, and the check would then prove nothing.
    canon=$(nyia_physical_path "$1") || return 3
    canon="$canon/$2"
    nyia_creds_env_moved_name || return 7
    name="$REPLY"
    (
        nyia_pinned_cd "$dir" "$canon" || exit 3
        _nyia_entry_kind ./env
        case "$REPLY" in regular) exit 5 ;; absent) exit 6 ;; esac
        printf '%s\n%s\n' "$REPLY" "$name"
        [[ ! -e "./$name" && ! -L "./$name" ]] || exit 4
        nyia_rename_nofollow ./env "./$name" || exit 1
        # rename(2) moves whatever is at env at that instant: classify what was moved, no follow.
        _nyia_entry_kind "./$name"
        [[ "$REPLY" == regular ]] && exit 2
        exit 0
    )
}

# Move notices are also kept in _NYIA_STUB_NOTICES (a string: survives a re-source of this lib), so a
# caller that ran the scan with stderr silenced (the first-run exclusions_init in the launcher) can
# print them once afterwards with nyia_stub_flush_notices.
_nyia_stub_notice() {
    echo "$1" >&2
    _NYIA_STUB_NOTICES="${_NYIA_STUB_NOTICES:-}$1"$'\n'
}
nyia_stub_flush_notices() {
    [[ -n "${_NYIA_STUB_NOTICES:-}" ]] && printf '%s' "$_NYIA_STUB_NOTICES" >&2
    _NYIA_STUB_NOTICES=""
    return 0
}

# _nyia_builtin_stub_decide <base> <rel> — 0 with _NYIA_STUB_DO=1 (stub it) or 0 (nothing to stub);
# 1 = refuse (one message on stderr; fail closed: no bind is handed to Docker over a link).
_nyia_builtin_stub_decide() {
    local base="$1" rel="$2" dir="${2%/*}" path="$1/$2" shown bad out rc kind name
    _NYIA_STUB_DO=0
    _nyia_stub_shown "$path"; shown="$REPLY"
    _nyia_stub_first_bad_parent "$base" "$dir"; rc=$?
    if (( rc == 2 )); then return 0; fi
    if (( rc == 1 )); then
        bad="$REPLY"
        # R4b: never renamed, never written through. Refused only in today's runc-failing case.
        [[ -e "$path" || -L "$path" ]] || return 0
        _nyia_stub_shown "$bad"
        if [[ "$_NYIA_BAD_KIND" == link ]]; then
            echo "Nyia Keeper: refusing to continue: $REPLY is a link, so $shown cannot be hidden from the assistant; remove that link on the host (the link itself, not its target)" >&2
        else
            echo "Nyia Keeper: refusing to continue: $REPLY is not a directory, so $shown cannot be hidden from the assistant; move it out of the way on the host" >&2
        fi
        return 1
    fi
    _nyia_entry_kind "$path"
    case "$REPLY" in
        absent) return 0 ;;
        regular) _NYIA_STUB_DO=1; return 0 ;;
    esac
    rc=0; out=$(_nyia_stub_move_aside "$base" "$dir") || rc=$?
    kind="${out%%$'\n'*}"; name="${out#*$'\n'}"; [[ "$out" == *$'\n'* ]] || name=""
    case "$rc" in
        0) _nyia_stub_notice "Nyia Keeper: moved aside a planted $kind at $shown -> $name (not a credentials file)" ;;
        5) _NYIA_STUB_DO=1; return 0 ;;
        6) return 0 ;;
        2)
            _nyia_stub_shown "$base/$dir/$name"
            echo "Nyia Keeper: refusing to continue: a regular file replaced the planted entry at $shown while it was being moved; it is kept intact as $REPLY: check it, then rename it back to $shown" >&2
            return 1 ;;
        4) echo "Nyia Keeper: cannot move aside the planted entry at $shown: the new name $name already exists; refusing to continue" >&2; return 1 ;;
        3) echo "Nyia Keeper: cannot move aside the planted entry at $shown: its directory moved or is a link; refusing to continue" >&2; return 1 ;;
        *) echo "Nyia Keeper: cannot move aside the planted entry at $shown (rename failed); refusing to continue" >&2; return 1 ;;
    esac
    # After the move, env itself once more with the normal rule (no second move, no loop).
    _nyia_entry_kind "$path"
    case "$REPLY" in
        absent) return 0 ;;
        regular) _NYIA_STUB_DO=1; return 0 ;;
    esac
    echo "Nyia Keeper: refusing to continue: a new $REPLY appeared at $shown after the planted entry was moved aside ($name); remove it on the host" >&2
    return 1
}

# Apply the built-in (non-overridable) file-path exclusions to VOLUME_ARGS.
# Runs on EVERY launch — deliberately INDEPENDENT of the exclusions cache and of
# exclusions.conf `!` overrides — so the raw creds/env file is ALWAYS stubbed, even
# when a user tries to re-include it. Idempotent: dedups against
# VOLUME_ARGS so a duplicate `-v` (which docker rejects) is never emitted.
# Plan 409: a planted link / non-regular entry is moved aside first (see above); returns 1 when the
# launch must be refused (every caller propagates it).
# $1 = filesystem base path, $2 = container path for that base.
apply_builtin_file_exclusions() {
    local base_path="$1"
    local container_path="$2"
    local placeholder="$NYIA_STUB_FILE"
    local rel spec a found refused=0
    while IFS= read -r rel; do
        [[ -z "$rel" ]] && continue
        # Only stub a real regular file (nothing to hide otherwise; mounting a placeholder over a
        # container path replaces what the container sees there). Never follows the leaf (Plan 409).
        _nyia_builtin_stub_decide "$base_path" "$rel" || { refused=1; continue; }
        [[ "$_NYIA_STUB_DO" == 1 ]] || continue
        spec="$placeholder:$container_path/$rel:ro"
        found=0
        for a in "${VOLUME_ARGS[@]}"; do
            [[ "$a" == "$spec" ]] && { found=1; break; }
        done
        [[ $found -eq 1 ]] && continue
        VOLUME_ARGS+=("-v" "$spec")
        print_verbose "Excluding file (built-in security): $rel"
    done < <(get_builtin_exclusion_file_paths)
    return "$refused"
}

# Get user-defined directory exclusion patterns that need `find -path` on `-type d`
# (same forms as get_user_exclusion_file_paths, trailing '/' stripped).
get_user_exclusion_dir_paths() {
    _user_patterns "${1:-$(pwd)}" true false path
}

# Get user-defined override patterns (files) from .nyiakeeper/exclusions.conf
# Lines starting with ! negate an exclusion — the file stays visible to the container.
# !filename      = basename match (matches any path ending in that name)
# !path/to/file  = exact relative path match
# Printed without the '!' (a root-anchored basename keeps its '/', '**/a/b' its '**/').
get_user_override_patterns() {
    _user_patterns "${1:-$(pwd)}" false true raw
}

# Get user-defined override patterns (directories) from .nyiakeeper/exclusions.conf
# Lines starting with ! and ending with / negate a directory exclusion.
# !dirname/       = basename match (any directory with that name)
# !path/to/dir/   = exact relative path match
get_user_override_dirs() {
    _user_patterns "${1:-$(pwd)}" true true raw
}

# Get common sensitive file patterns: the built-ins, then the user's basename patterns.
get_exclusion_patterns() {
    get_builtin_exclusion_patterns
    get_user_exclusion_patterns "${1:-$(pwd)}"
}

# The built-in sensitive file patterns, space-separated (none holds a space).
get_builtin_exclusion_patterns() {
    # Core secrets (but preserve .nyiakeeper/creds/ directory - assistants need those)
    # Exclude .env files at project root (security risk) but allow in subdirs
    echo ".env *.key *.pem *.pfx *.p12 *.ppk *secret* *password* id_rsa id_dsa id_ecdsa id_ed25519"
    # Dangerous .env variants anywhere in project
    echo ".env.* env.local .env.production .env.staging .env.development .env.test .env.backup"
    # Generic credentials (but not .nyiakeeper/creds/ directory)
    echo "credentials.json credentials.yaml credentials.xml credentials.txt auth.json"
    # OpenRC-style files (OpenStack, cloud providers) and broader credentials catch-all
    echo "openrc openrc.sh openrc-* *-openrc *-openrc.sh *credentials* *credential*"
    
    # === INFRASTRUCTURE AS CODE ===
    # Terraform
    echo "*.tfstate *.tfstate.* *.tfvars *.tfvars.json terraform.tfvars.* override.tf *_override.tf .terraformrc terraform.rc *.tfplan crash.log"
    # OpenTofu (Terraform fork)
    echo "*.tofu *.tofustate *.tofuvars"
    # Pulumi
    echo "Pulumi.*.yaml Pulumi.*.yml"
    # CloudFormation
    echo "*-parameters.json *-parameters.yaml"
    
    # === KUBERNETES & CONTAINER ORCHESTRATION ===
    # Kubernetes
    echo "kubeconfig *.kubeconfig *-kubeconfig.yaml *.kubeconfig.yml"
    # Rancher/RKE
    echo "*.rkestate cluster.rkestate rancher-cluster.yml cluster.yml"
    # K3s
    echo "k3s.yaml"
    # OpenShift
    echo "*.kubeconfig.json"
    
    # === CONFIGURATION MANAGEMENT ===
    # Ansible
    echo "*.vault vault_pass.txt .vault_pass hosts.ini hosts inventory inventory.ini inventory.yml group_vars/*/vault host_vars/*/vault"
    # Chef
    echo "*.pem knife.rb client.rb validation.pem encrypted_data_bag_secret"
    # Puppet
    echo "*.eyaml hieradata/**/*.eyaml"
    # SaltStack
    echo "master.pem minion.pem *.sls"
    
    # === CONTAINER & BUILD TOOLS ===
    # Docker
    echo ".dockercfg .docker/config.json docker-compose.prod.yml docker-compose.secrets.yml"
    # Podman
    echo "containers.conf auth.json"
    # Buildah
    echo ".buildah"
    
    # === PACKAGE MANAGERS & LANGUAGES ===
    # Node.js/NPM
    echo ".npmrc .yarnrc .yarnrc.yml"
    # Python
    echo ".pypirc pip.conf setup.cfg tox.ini .python-version"
    # Ruby
    echo ".gem/credentials config/database.yml config/secrets.yml config/credentials.yml.enc config/master.key"
    # Java/Maven/Gradle
    echo "*.p8 *.jks *.keystore *.truststore settings.xml gradle.properties"
    # Go
    echo ".netrc"
    # Rust
    echo ".cargo/credentials .cargo/config.toml"
    # PHP
    echo "auth.json .env.*.php .env.php"
    # .NET
    echo "appsettings.*.json appsettings.Production.json appsettings.Staging.json nuget.config"
    
    # === CI/CD ===
    # Jenkins
    echo "credentials.xml jenkins.yaml jenkins.yml"
    # GitHub Actions
    echo ".github/workflows/secrets.yml"
    # GitLab CI
    echo ".gitlab-ci-local-variables.yml"
    # CircleCI
    echo ".circleci/config.local.yml"
    # Travis CI — .travis.yml removed from defaults (CI config, not a secret; Plan 250)
    # ArgoCD
    echo "argocd-*.yaml"
    # Tekton
    echo "tekton-*.yaml"
    
    # === CLOUD PROVIDERS ===
    # AWS
    echo "credentials aws_access_key_id aws_secret_access_key *.pem"
    # Google Cloud
    echo "service-account*.json *-service-account.json gcloud.json application_default_credentials.json"
    # Azure
    echo "*.publishsettings *.azureProfile"
    # DigitalOcean
    echo "doctl.config"
    # Heroku
    echo ".netrc"
    
    # === MONITORING & LOGGING ===
    # Datadog
    echo "datadog.yaml datadog.yml"
    # New Relic
    echo "newrelic.yml newrelic.ini"
    # Prometheus
    echo "prometheus.yml"
    # Grafana
    echo "grafana.ini"
    
    # === MESSAGE QUEUES & DATABASES ===
    # Databases
    echo ".pgpass .my.cnf database.yml db.conf ormconfig.json ormconfig.js"
    # Redis
    echo "redis.conf"
    # RabbitMQ
    echo "rabbitmq.conf"
    # Kafka
    echo "kafka.properties"
    
    # === SECURITY TOOLS ===
    # Vault
    echo "*.hcl vault.json .vault-token"
    # Certificates
    echo "*.crt *.csr *.ca-bundle ca.crt server.crt client.crt *.cer *.der"
    # SSH
    echo "known_hosts authorized_keys"
    # VPN
    echo "*.ovpn wireguard.conf *.wg vpn.conf openvpn.conf"
    # Git-crypt
    echo ".git-crypt/**"
    
    # === WEB SERVERS ===
    # Nginx — nginx.conf removed from defaults (web-server config, not a secret; referenced
    # certs/keys stay excluded via *.pem/*.key/*.crt). sites-enabled/sites-available KEPT
    # (per-vhost configs can hold hardcoded proxy_pass creds). Plan 250.
    echo "sites-enabled/* sites-available/*"
    # Apache
    echo ".htaccess .htpasswd httpd.conf"
    
    # === GENERAL STATE FILES ===
    echo "*.state *.rkestate *.tfstate *.backup *.bak"
    
    # === LICENSES & MISC ===
    echo "*.license license.key license.txt"
}

# Get sensitive directory patterns: the built-ins, then the user's basename dir patterns.
get_exclusion_dirs() {
    get_builtin_exclusion_dirs
    get_user_exclusion_dirs "${1:-$(pwd)}"
}

# The built-in sensitive directory names, space-separated.
get_builtin_exclusion_dirs() {
    # === CLOUD PROVIDERS === (but NOT .nyiakeeper/creds/ - assistants need that)
    echo ".aws .gcloud .azure .digitalocean .linode .vultr"
    
    # === KUBERNETES & ORCHESTRATION ===
    echo ".kube .minikube .k3s .k0s .kind .rancher .openshift .okd"
    
    # === CONTAINER TOOLS ===
    echo ".docker .podman .buildah .containerd"
    
    # === CONFIGURATION MANAGEMENT ===
    echo ".ansible .chef .puppet .salt .vagrant"
    
    # === INFRASTRUCTURE AS CODE ===
    echo ".terraform .terragrunt .pulumi .cdktf"
    
    # === CI/CD ===
    echo ".jenkins .circleci .buildkite .drone"

    # === PACKAGE MANAGERS ===
    echo ".npm .yarn .pnpm .cargo .gem .pypi .nuget .m2 .ivy2 .sbt .gradle"

    # === SECURITY & CERTIFICATES ===
    echo ".ssh .gnupg .gpg .git-crypt"

    # === MONITORING ===
    echo ".datadog .newrelic .dynatrace"

    # === CLOUD FUNCTIONS ===
    echo ".serverless .netlify .vercel .amplify"

    # === ORCHESTRATION TOOLS ===
    echo ".helm .kustomize .skaffold .tilt .garden"

    # === SERVICE MESH ===
    echo ".istio .linkerd .consul"

    # === DATABASES ===
    echo ".mysql .postgresql .mongodb .redis .elasticsearch"

    # === MESSAGE QUEUES ===
    echo ".kafka .rabbitmq .nats"

    # === DEVELOPMENT TOOLS ===
    echo ".vscode-server"

    # === BACKUP & STATE ===
    echo ".backup .bak"

    # === INFRASTRUCTURE ===
    echo ".packer .kitchen .inspec"
}

# Bare-word directory patterns that are only safe near the project root.
# These match common security dir names but also match legitimate package
# names inside dependency trees (e.g., npm "private", "consul", "state").
# Scanned at depth 2 only (project root + 1 level) to avoid false positives.
# Note: "private" and bare "consul" removed — too many false positives.
get_shallow_exclusion_dirs() {
    # Security & certificates (bare-word variants)
    echo "vault certs certificates ssl tls pki"
    # Backup & state (bare-word variants)
    echo "backups backup state states"
    # Generic secrets (bare-word variants)
    echo "secrets credentials keys"
}

# Slash-containing directory patterns that need find -path instead of -name.
# find -name only matches the final component, so ".github/secrets" never matches.
# These use -path "*/$pattern" to match correctly.
get_exclusion_path_patterns() {
    echo ".github/secrets .gitlab/secrets .devcontainer/secrets .codespaces/secrets"
}

# === ONE MATCHER (Plan 373, R1/R2) ===
# A pattern reaches find (positive side) or exclusion_path_matches (`!` side) in one of
# three shapes, both sides agreeing:
#   no '/'       → basename match anywhere      (find -name; basename glob)
#   "**/a/b"     → a/b at any depth, root too    (-path R/a/b -o -path R/*/a/b; suffix glob)
#   "a/b", "/x"  → root-anchored                 (-path R/a/b, -path R/x; whole-path glob)

# exclusion_set_case_policy <case_flag> — the `!` side follows the scan's case policy:
# when the scan uses -iname, overrides match with nocasematch.
exclusion_set_case_policy() {
    if [[ "$1" == "-iname" ]]; then EXCLUSION_MATCH_NOCASE=true; else EXCLUSION_MATCH_NOCASE=false; fi
}

# compile_exclusion_patterns <raw_override>... — classify every override ONCE (no fork)
# into the global array EXCLUSION_COMPILED, for exclusion_matches_any.
compile_exclusion_patterns() {
    local p
    EXCLUSION_COMPILED=()
    for p in "$@"; do
        [[ -z "$p" ]] && continue
        _classify_user_pattern_into "!$p"
        [[ -n "${REPLY#*:*:*:}" ]] && EXCLUSION_COMPILED+=("$REPLY")
    done
    return 0
}

# _exclusion_globstar_forms <pattern> — EXCLUSION_FORMS = the pattern, plus one form for each way to read a "/**/" in it as
# a plain "/" (gitignore: a/**/b matches a/b too, Plan 498 R4). The first 4 are expanded; find and the matcher both use it.
_exclusion_globstar_forms() {
    local f i n=0 head
    EXCLUSION_FORMS=("$1")
    [[ "$1" == *"/**/"* ]] || return 0
    local -a done_forms=()
    # Each round expands the first "/**/" that is left ($'\x01' marks one that stays as it is).
    while (( n++ < 4 )); do
        done_forms=()
        for f in "${EXCLUSION_FORMS[@]}"; do
            if [[ "$f" == *"/**/"* ]]; then
                head="${f%%"/**/"*}"
                done_forms+=("$head"$'\x01'"${f#*"/**/"}" "$head/${f#*"/**/"}")
            else done_forms+=("$f"); fi
        done
        EXCLUSION_FORMS=("${done_forms[@]}")
    done
    for i in "${!EXCLUSION_FORMS[@]}"; do EXCLUSION_FORMS[i]="${EXCLUSION_FORMS[i]//$'\x01'//**/}"; done
}

# exclusion_path_matches <rel_path> <classified> — 0 when the classified pattern matches
# the relative path. Globs as in find: '*' crosses '/', a backslash escapes.
exclusion_path_matches() {
    local rel="$1" strategy="${2%%:*}" cleaned="${2#*:*:*:}" rc=1 restore=false
    [[ -z "$cleaned" || -z "$rel" ]] && return 1
    local -a EXCLUSION_FORMS=("$cleaned")
    [[ "$cleaned" == *"/**/"* ]] && _exclusion_globstar_forms "$cleaned"
    if [[ "${EXCLUSION_MATCH_NOCASE:-false}" == "true" ]] && ! shopt -q nocasematch; then
        shopt -s nocasematch; restore=true
    fi
    for cleaned in "${EXCLUSION_FORMS[@]}"; do
        # shellcheck disable=SC2053,SC2254  # the pattern side is a glob on purpose
        if [[ "$strategy" == "root-anchored" ]]; then
            [[ "$rel" == $cleaned ]] && rc=0
        elif [[ "$cleaned" == */* ]]; then
            { [[ "$rel" == $cleaned ]] || [[ "$rel" == */$cleaned ]]; } && rc=0
        else
            [[ "${rel##*/}" == $cleaned ]] && rc=0
        fi
    done
    [[ "$restore" == "true" ]] && shopt -u nocasematch
    return "$rc"
}

# exclusion_matches_any <rel_path> <classified>... — 0 when one of them matches.
exclusion_matches_any() {
    local rel="$1" c
    shift
    for c in "$@"; do
        exclusion_path_matches "$rel" "$c" && return 0
    done
    return 1
}

# _exclusion_glob_escape <path> — sets REPLY to <path> with find glob characters escaped,
# so a project path holding '*', '?', '[' or '\' is matched literally by -path.
_exclusion_glob_escape() {
    local s="${1//\\/\\\\}"
    s="${s//\*/\\*}"; s="${s//\?/\\?}"; s="${s//\[/\\[}"
    REPLY="$s"
}

# _exclusion_expr_add <out_array> <root> <pattern> <name_flag> <path_flag> — append the
# find test for one pattern (shapes above) to <out_array>, joined with -o.
_exclusion_expr_add() {
    local p="$3" nf="$4" pf="$5" lead=""
    [[ -z "$p" ]] && return 0
    if [[ "$p" == *"/**/"* ]]; then   # one test per form (a leading "**/" is the any-depth marker, not a form)
        local -a EXCLUSION_FORMS=()
        [[ "$p" == "**/"* ]] && lead="**/"
        _exclusion_globstar_forms "${p#"$lead"}"
        if (( ${#EXCLUSION_FORMS[@]} > 1 )); then
            local f
            for f in "${EXCLUSION_FORMS[@]}"; do _exclusion_expr_add_one "$1" "$2" "$lead$f" "$nf" "$pf"; done
            return 0
        fi
    fi
    _exclusion_expr_add_one "$1" "$2" "$p" "$nf" "$pf"
}

# _exclusion_expr_add_one <out_array> <root> <pattern> <name_flag> <path_flag> — one form of one pattern.
_exclusion_expr_add_one() {
    local -n _xe_out="$1"
    local p="$3" nf="$4" pf="$5" er
    (( ${#_xe_out[@]} )) && _xe_out+=("-o")
    if [[ "$p" != */* ]]; then _xe_out+=("$nf" "$p"); return 0; fi
    _exclusion_glob_escape "$2"; er="$REPLY"
    if [[ "$p" == "**/"* ]]; then
        _xe_out+=("$pf" "$er/${p#\*\*/}" "-o" "$pf" "$er/*/${p#\*\*/}")
    elif [[ "$p" == /* ]]; then
        _xe_out+=("$pf" "$er$p")
    else
        _xe_out+=("$pf" "$er/$p")
    fi
}

# exclusion_build_find_expr <out_array> <root> <name_flag> <path_flag> — read one
# pattern per line on stdin into <out_array> (never split on spaces: a user pattern may
# hold one, Plan 373).
exclusion_build_find_expr() {
    local -n _xb_out="$1"
    local p
    _xb_out=()
    while IFS= read -r p; do
        _exclusion_expr_add "$1" "$2" "$p" "$3" "$4"
    done
}

# Pattern sources for the scan, ONE pattern per line. Built-ins never hold a space, so
# they are split on spaces; a built-in that holds a '/' is matched by path anywhere (R2,
# N4: find -name never matches a '/').
_exclusion_file_pattern_lines() {
    local p
    local -a words
    while read -ra words; do
        for p in "${words[@]}"; do
            if [[ "$p" == */* ]]; then printf '**/%s\n' "$p"; else printf '%s\n' "$p"; fi
        done
    done < <(get_builtin_exclusion_patterns)
    get_user_exclusion_patterns "$1"
}

_exclusion_dir_pattern_lines() {
    get_builtin_exclusion_dirs | tr ' ' '\n'
    get_user_exclusion_dirs "$1"
}

_exclusion_shallow_pattern_lines() {
    get_shallow_exclusion_dirs | tr ' ' '\n'
}

_exclusion_path_dir_pattern_lines() {
    local p
    local -a words
    while read -ra words; do
        for p in "${words[@]}"; do printf '**/%s\n' "$p"; done
    done < <(get_exclusion_path_patterns)
}

# Global array for volume arguments
declare -a VOLUME_ARGS

# Global cache for nyiakeeper home (avoid calling get_nyiakeeper_home for every file)
_NYIA_HOME_CACHE=""

# Check if path is a Nyia Keeper system path that should not be excluded
is_nyiakeeper_system_path() {
    local file_path="$1"
    local project_path="$2"

    # The name first (Plan 498, from Plan 468 option 1): only these folders can be system paths, and the two realpath calls
    # below ran for every hidden file. Same answer, nothing remembered.
    case "$file_path" in
        claude/*|codex/*|opencode/*|opencodev2/*|data/*|config/*|bin/*|lib/*|docker/*) ;;
        *) return 1 ;;
    esac

    # Get Nyia Keeper home (cached to avoid repeated calls)
    if [[ -z "$_NYIA_HOME_CACHE" ]]; then
        # Use platform-aware function if available, otherwise fall back to default
        if declare -f get_nyiakeeper_home >/dev/null 2>&1; then
            _NYIA_HOME_CACHE="${NYIAKEEPER_HOME:-$(get_nyiakeeper_home)}"
        else
            _NYIA_HOME_CACHE="${NYIAKEEPER_HOME:-$HOME/.config/nyiakeeper}"
        fi
    fi
    # 0 only when the project IS the Nyia Keeper home.
    [[ "$project_path" == "$_NYIA_HOME_CACHE" ]] || [[ "$(realpath "$project_path")" == "$(realpath "$_NYIA_HOME_CACHE")" ]]
}

# Check if path is under any excluded directory
# Usage: is_path_under_excluded_dir "rel/path/to/file" "${excluded_dirs[@]}"
is_path_under_excluded_dir() {
    local file_path="$1"
    shift
    local -a dirs=("$@")

    for dir in "${dirs[@]}"; do
        [[ -z "$dir" ]] && continue
        # Check if file_path starts with dir/
        if [[ "$file_path" == "$dir/"* ]]; then
            return 0  # True - file is under this directory
        fi
    done
    return 1  # False - not under any excluded directory
}

# === CONTROL PATH + NAME GUARDS (Plan 373, R0) ===

# nyia_control_path_guard <base> — refuse (1, with an error naming the path) when
# <base>/.nyiakeeper is a symlink or not a dir, or when the cache, meta or conf is a
# symlink, not a regular file, or has a second hard link. WHY: the project is
# container-writable; such a path was planted to redirect a host write or read, to hang
# the launch (a FIFO), or to keep a writable name for a control file (B2).
nyia_control_path_guard() {
    local base="$1" dir="$1/.nyiakeeper" f
    if [[ -L "$dir" ]] || { [[ -e "$dir" ]] && [[ ! -d "$dir" ]]; }; then
        echo "Nyia Keeper: refusing to launch: $dir is a symlink or not a directory (remove it on the host)" >&2
        return 1
    fi
    for f in .excluded-files.cache .cache-meta exclusions.conf workspace.conf; do
        _control_file_guard "$dir/$f" "$base" || return 1
    done
    return 0
}

# _control_file_guard <file> <base> — 0 when <file> is absent, or a regular file with
# exactly one name. Phase C review B2 (VM-verified): a hard link planted by a container
# BEFORE the upgrade is a second name for the same inode; the binds cover only the
# .nyiakeeper name, so writing through the link changes what the next launch hides. A
# container can no longer create one (EXDEV across the bind), so refusing is never a
# false alarm caused by Nyia. WHY refuse, not re-create on a fresh inode: the content
# may already have been rewritten through the link; the user must look at it.
_control_file_guard() {
    if [[ -L "$1" ]] || { [[ -e "$1" ]] && [[ ! -f "$1" ]]; }; then
        echo "Nyia Keeper: refusing to launch: $1 is a symlink or not a regular file (remove it on the host)" >&2
        return 1
    fi
    [[ -e "$1" ]] || return 0
    _nyia_single_link "$1" && return 0
    echo "Nyia Keeper: refusing to launch: $1 has a second hard link, a name that a container can write through. On the host, check its content, then remove the other name (find '$2' -samefile '$1') or replace the file with a copy of itself" >&2
    return 1
}

# _scan_name_ok <rel_path> <container_base> — the name guard used by every scan loop:
# 0 when the name is safe; otherwise its nearest safe ancestor is stubbed (or the scan
# is refused) and 1 tells the loop to skip it. One helper, not twelve pasted copies.
_scan_name_ok() {
    _exclusion_name_is_safe "$1" && return 0
    _stub_unsafe_name_ancestor "$1" "$2" || true
    return 1
}

# _volume_args_drop_under <container_dir> — remove every mount whose destination lies
# under <container_dir>/ (a ro dir stub cannot hold nested mountpoints).
_volume_args_drop_under() {
    local prefix="$1/" i dst
    local -a kept=()
    for (( i = 0; i < ${#VOLUME_ARGS[@]}; i++ )); do
        if [[ "${VOLUME_ARGS[i]}" == "-v" || "${VOLUME_ARGS[i]}" == "--mount" ]]; then
            _volume_arg_destination "${VOLUME_ARGS[i]}" "${VOLUME_ARGS[i+1]}"; dst="$REPLY"
            if [[ "$dst" == "$prefix"* ]]; then i=$((i + 1)); continue; fi
            kept+=("${VOLUME_ARGS[i]}" "${VOLUME_ARGS[i+1]}"); i=$((i + 1))
        else
            kept+=("${VOLUME_ARGS[i]}")
        fi
    done
    VOLUME_ARGS=("${kept[@]}")
}

# _stub_unsafe_name_ancestor <rel_path> <container_base> — the name-guard fallback.
# Stubs the nearest ancestor dir whose relative path is safe (dropping mounts already
# made inside it); uses the caller's scanned_excluded_dirs. With no safe ancestor (the
# name sits at the root, or every component is unsafe) the scan is REFUSED: the user
# renames or deletes the file. Either way the scan is uncacheable.
_stub_unsafe_name_ancestor() {
    local rel="$1" container_base="$2" anc="$1"
    # shellcheck disable=SC2034  # read by write_exclusions_cache (exclusions-cache-utils.sh)
    EXCLUSION_SCAN_UNCACHEABLE=true
    while [[ "$anc" == */* ]]; do
        anc="${anc%/*}"
        _exclusion_name_is_safe "$anc" || continue
        # "$anc/x": true when anc IS an excluded dir or lies under one (already hidden).
        is_path_under_excluded_dir "$anc/x" "${scanned_excluded_dirs[@]}" && return 0
        _volume_args_drop_under "$container_base/$anc"
        scanned_excluded_dirs+=("$anc")
        VOLUME_ARGS+=("-v" "$NYIA_STUB_DIR:$container_base/$anc:ro")
        print_verbose "Excluding directory (parent of an unsafe file name): $anc"
        return 0
    done
    _refuse_unsafe_name "$rel"
}

# _refuse_unsafe_name <rel_path> — mark the scan refused and name the file as typed
# (escaped only when it holds control characters).
_refuse_unsafe_name() {
    EXCLUSION_SCAN_REFUSED=true
    nyia_display_safe "$1"
    _exclusion_name_is_utf8 "$1" || REPLY="$(LC_ALL=C printf '%q' "$1")"
    echo "Nyia Keeper: refusing to launch: $REPLY has a control character, ',' or ':' in its name (or is not valid UTF-8) and no safe parent directory to hide instead; rename or delete it on the host" >&2
    return 1
}

# The UTF-8 bidi embedding/override/isolate controls (U+202A-202E, U+2066-2069): not
# [[:cntrl:]] bytes, but they reorder what the terminal shows (a name can pose as another).
_NYIA_BIDI_SEQS=($'\xe2\x80\xaa' $'\xe2\x80\xab' $'\xe2\x80\xac' $'\xe2\x80\xad' $'\xe2\x80\xae'
    $'\xe2\x81\xa6' $'\xe2\x81\xa7' $'\xe2\x81\xa8' $'\xe2\x81\xa9')

# nyia_display_safe <text> — REPLY = <text> fit for the host terminal (phase D SF1).
# WHY: file names and conf lines are container-controlled; raw, an ESC sequence moves
# the cursor, rewrites earlier lines or sets the title, and a newline fakes a line. Text
# holding a control byte (ESC, CR, LF, TAB, DEL...) or a bidi control is shown as a
# shell-quoted $'...' string (every such byte visible as an escape); other text as is.
nyia_display_safe() {
    local -x LC_ALL=C
    local seq
    REPLY="$1"
    if [[ ! "$1" =~ [[:cntrl:]] ]]; then
        for seq in "${_NYIA_BIDI_SEQS[@]}"; do [[ "$1" == *"$seq"* ]] && break; seq=""; done
        [[ -z "$seq" ]] && return 0
    fi
    REPLY="$(printf '%q' "$1")"
}

# === CONTROL FILES (Plan 373 step 9, R4, D-20261018-CONTROL-FILES-MODES) ===
# In every container, before any user pattern and whatever `!` says: `.nyiakeeper` is
# bound onto itself (a mount point cannot be renamed or removed, so the file binds below
# cannot be bypassed by `mv .nyiakeeper x`; N11), the state-dir cache (Plan 363) is bound
# read-only at the in-project path (the entrypoint reads it), and the conf and meta are stubbed (no container may read or
# plant what the next launch hides). The host rewrites these files in place only (same
# inode, nyia_safe_write_under), because a rename would detach the live binds (N12).
# workspace.conf (Plan 376) is the real file, bound read-only: readable on purpose (it is no secret to the
# session that mounts those repos), and a container must not choose what the next launch mounts.
NYIA_CONTROL_FILES=(exclusions.conf .cache-meta .excluded-files.cache workspace.conf)

# _is_control_file_rel <rel> — 0 for a control file of the scanned base: it gets its own
# mount, so the scan never stubs it (one mount per destination; the control mount wins).
_is_control_file_rel() {
    local f
    for f in "${NYIA_CONTROL_FILES[@]}"; do [[ "$1" == ".nyiakeeper/$f" ]] && return 0; done
    return 1
}

# nyia_ensure_control_files <base> <with_cache:true|false> — create `.nyiakeeper/` and
# any missing control file before the mounts: a bind needs an existing source and
# target (Docker would create a missing target as root), and a file the container could
# create itself would be config planted for the next launch. A missing conf gets the
# init header (never empty); the meta and cache are created empty. The path guard ran
# first, so nothing here is a link; every write is no-follow. 1 = refuse the launch.
nyia_ensure_control_files() {
    local base="$1" with_cache="$2" f
    nyia_safe_mkdir_control_dir "$base/.nyiakeeper" || return 1
    if [[ ! -e "$base/.nyiakeeper/exclusions.conf" ]]; then
        _exclusions_conf_template | _create_absent_control_file "$base" exclusions.conf || return 1
    fi
    # Plan 376 R0a: the read-only bind needs a source, or Docker would leave a root-owned one. An
    # existing file is never rewritten. The template has no repository line: normal mode (R0b, R1).
    if [[ ! -e "$base/.nyiakeeper/workspace.conf" ]]; then
        nyia_workspace_conf_template | _create_absent_control_file "$base" workspace.conf || return 1
    fi
    for f in .cache-meta .excluded-files.cache; do
        [[ "$f" == .excluded-files.cache && "$with_cache" != true ]] && continue
        [[ -e "$base/.nyiakeeper/$f" ]] && continue
        _create_absent_control_file "$base" "$f" < /dev/null || return 1
    done
}

# _create_absent_control_file <base> <name>  (body on stdin) — the no-follow writer; on a
# host with no no-follow tool (rc 3), an O_EXCL create (bash noclobber) in the pinned
# .nyiakeeper dir instead: it fails on a planted link or on any file that appeared at the
# name, and creating is all that is needed here. WHY not refuse: then a host without GNU
# dd or perl could never launch a new project (phase A keeps those hosts working).
# Residual (no-tool hosts only): a link to a non-regular file raced in after the check is
# opened by noclobber without O_EXCL; that needs a running pre-upgrade container.
_create_absent_control_file() {
    local rc=0 body dir="$1/.nyiakeeper"
    body="$(cat; printf x)"; body="${body%x}"
    printf '%s' "$body" | nyia_safe_write_under "$1" ".nyiakeeper/$2" 2>/dev/null || rc=$?
    (( rc == 3 )) || return "$rc"
    ( nyia_pinned_cd "$dir" "$(nyia_physical_path "$dir")" && set -C && printf '%s' "$body" > "./$2" ) 2>/dev/null
}

# _ensure_control_files_or_fail <base> <with_cache> — nyia_ensure_control_files, or an
# empty VOLUME_ARGS and an error (without them the control mounts cannot be made).
_ensure_control_files_or_fail() {
    nyia_ensure_control_files "$1" "$2" && return 0
    VOLUME_ARGS=()
    echo "Nyia Keeper: refusing to launch: cannot create the control files in $1/.nyiakeeper safely" >&2
    _explain_read_only_control_dir "$1"
    return 1
}

# _explain_read_only_control_dir <base> — the fix, when the dir to create in is read-only
# (QA SF-3). WHY no read-only fallback: mode bits do not stop the container, which runs
# as the owner (or with the owner's rights on Docker Desktop) and can `chmod u+w` the dir,
# then plant a conf that the next launch would honour. Nyia must own the files first.
_explain_read_only_control_dir() {
    local d="$1/.nyiakeeper"
    [[ -d "$d" ]] || d="$1"
    [[ -w "$d" ]] && return 0
    echo "  $d is read-only. Nyia must create its control files before a container starts (a container running as you could make the dir writable again and plant them). Run: chmod u+w '$d'" >&2
}

# apply_control_file_protections <base> <container_path> <root|repo> [self_mode] — the R4
# mounts. Any mount already aimed at one of these destinations is replaced. A repo has no
# cache, so it gets no cache bind. --mount (not -v) for the cache: it fails closed when the
# source is missing instead of creating it (a project path holding ',' fails too: L4).
# self_mode (default rw) is the mode of the mount the path lies in: a nested control dir
# reached through an ro mount (phase C review D) must not become writable by its bind.
apply_control_file_protections() {
    local base="$1" n="$2/.nyiakeeper" kind="$3" f src
    _volume_args_drop_destination "$n"
    for f in "${NYIA_CONTROL_FILES[@]}"; do _volume_args_drop_destination "$n/$f"; done
    VOLUME_ARGS+=("-v" "$base/.nyiakeeper:$n:${4:-rw}")
    VOLUME_ARGS+=("-v" "$NYIA_CONTROL_STUB_FILE:$n/exclusions.conf:ro")
    VOLUME_ARGS+=("-v" "$NYIA_CONTROL_STUB_FILE:$n/.cache-meta:ro")
    VOLUME_ARGS+=("--mount" "type=bind,source=$base/.nyiakeeper/workspace.conf,destination=$n/workspace.conf,readonly")
    [[ "$kind" == root ]] || return 0
    if ! src="$(_cache_mount_source "$base")"; then
        VOLUME_ARGS=()
        echo "Nyia Keeper: refusing to launch: no usable private cache file for $base" >&2
        return 1
    fi
    VOLUME_ARGS+=("--mount" "type=bind,source=$src,destination=$n/.excluded-files.cache,readonly")
}

# _cache_mount_source <project> — the state-dir cache, created empty when absent: --mount refuses
# a missing source, and a launch whose cache write was skipped must still start. Nothing but the
# host reaches the state dir, so a plain exclusive create is enough.
_cache_mount_source() {
    local f
    f="$(exclusions_cache_file "$1")" || return 1
    [[ ! -L "$f" ]] || return 1
    [[ -e "$f" ]] || ( umask 077; set -C; : > "$f" ) 2>/dev/null || return 1
    [[ -f "$f" ]] && printf '%s\n' "$f"
}

# _volume_arg_destination <-v|--mount> <spec> — sets REPLY to the mount's destination.
_volume_arg_destination() {
    REPLY="$2"
    if [[ "$1" == "--mount" ]]; then
        REPLY="${REPLY#*destination=}"; REPLY="${REPLY%%,*}"
    else
        REPLY="${REPLY#*:}"; REPLY="${REPLY%:*}"
    fi
}

# _volume_args_drop_destination <container_path> — remove every mount aimed exactly at it.
_volume_args_drop_destination() {
    local i
    local -a kept=()
    for (( i = 0; i < ${#VOLUME_ARGS[@]}; i++ )); do
        if [[ "${VOLUME_ARGS[i]}" == "-v" || "${VOLUME_ARGS[i]}" == "--mount" ]]; then
            _volume_arg_destination "${VOLUME_ARGS[i]}" "${VOLUME_ARGS[i+1]:-}"
            [[ "$REPLY" == "$1" ]] || kept+=("${VOLUME_ARGS[i]}" "${VOLUME_ARGS[i+1]:-}")
            i=$((i + 1))
        else
            kept+=("${VOLUME_ARGS[i]}")
        fi
    done
    VOLUME_ARGS=("${kept[@]}")
}

# Check if a directory exclusion pattern is a package-manager cache dir
# These get writable tmpfs mounts instead of read-only placeholders,
# so the container can use them (npm cache, cargo fetch, etc.) without
# leaking data to the host
is_package_manager_cache_pattern() {
    case "$1" in
        .npm|.yarn|.pnpm|.cargo|.gem|.pypi|.nuget|.m2|.ivy2|.sbt|.gradle)
            return 0 ;;
        *)
            return 1 ;;
    esac
}

# Check if a relative path is overridden by a user !pattern in exclusions.conf
# (the overrides as get_user_override_patterns/dirs print them, without the '!').
# Same classifier and matcher as the positive side (Plan 373 F1: the basename branch
# used to glob the RAW override, so every '!**/x' was dead).
# Returns 0 (true) if overridden, 1 (false) otherwise
is_path_overridden() {
    local rel_path="$1"
    shift
    compile_exclusion_patterns "$@"
    exclusion_matches_any "$rel_path" "${EXCLUSION_COMPILED[@]}"
}

# === THE SINGLE SCAN (Plan 373, R3) ===
# scan_exclusions is the one place that walks a project for exclusions: the root mount
# (create_volume_args) and every workspace repo (append_repo_volume_args) use it, so the
# two can no longer drift. It APPENDS to VOLUME_ARGS. Phase order matters: every dir
# phase runs before the file phases, so a file inside an excluded dir is never mounted
# on its own (OD-1: a `!` line cannot reach inside an excluded dir either).

# Dependency trees: never descended into (their names collide with sensitive patterns,
# and walking them is slow). Each one is still TESTED before the scan stops at it: the
# match test comes first and ends in -false, so the -prune branch runs for every entry
# (a dependency dir that a pattern names, `node_modules/`, used to hide nothing).
_SCAN_PRUNE_EXPR=( -false \) -o \( -name node_modules -o -name vendor -o -name site-packages
    -o -name __pycache__ -o -name .venv -o -name venv -o -name target \) -prune )

# _scan_find <base> <d|f> <maxdepth> <prune:true|false> <find test>... — NUL-separated
# matches. -mindepth 1: the base itself is never a match (a '**/' pattern matched it).
# The stream always ENDS with one "$_SCAN_FIND_RC_TAG=<status>" record (review MF-1):
# a find that could not run (E2BIG, exec failure, signal) must not read as "no match".
# A real match always starts with "<base>/", so it cannot be mistaken for the record.
_SCAN_FIND_RC_TAG="__NYIA_FIND_RC"
# Links are returned too (Plan 498): the reader hides their targets. scan_extra (scan_exclusions' local, may be unset) holds
# more start directories, all real paths under <base>; each one is tested itself too (-maxdepth 0).
_scan_find() {
    local base="$1" type="$2" depth="$3" prune="$4" rc=0 rc2=0
    shift 4
    if (( $# )); then
        local -a open=() close=()
        [[ "$prune" == "true" ]] && open=("(") close=("${_SCAN_PRUNE_EXPR[@]}")
        # Plan 473: a `.git` directory is never entered, in both scan modes. A branch, a tag or a
        # reflog is a file there, and a stub over it breaks git (and Docker cannot always mount it).
        find "$base" ${scan_extra[@]+"${scan_extra[@]}"} -mindepth 1 -maxdepth "$depth" \( -name .git -type d -prune \) -o \
            \( ${open[@]+"${open[@]}"} \( -type "$type" -o -type l \) \( "$@" \) -print0 \
            ${close[@]+"${close[@]}"} \) 2>/dev/null || rc=$?
        if [[ -n "${scan_extra[*]-}" && "${scan_extra_self:-true}" == true ]]; then
            find "${scan_extra[@]}" -maxdepth 0 -type "$type" \( "$@" \) -print0 2>/dev/null || rc2=$?
            (( rc2 > rc )) && rc=$rc2
        fi
    fi
    printf '%s=%s\0' "$_SCAN_FIND_RC_TAG" "$rc"
}

# _scan_check_find_status <status|""> — 1: find could not read part of the tree, so
# find_partial is set and _scan_hide_unreadable_dirs settles it after the phases (FINAL
# review MF1: this used to warn and mount what find could not read). A missing record or
# any other status: the phase did not run, so the scan is REFUSED (fail closed;
# find_failed and find_partial are scan_exclusions' locals; find_failed stops the phases).
_scan_check_find_status() {
    case "$1" in
        0) return 0 ;;
        1) find_partial=true; return 0 ;;
    esac
    EXCLUSION_SCAN_REFUSED=true
    find_failed=true
    echo "Nyia Keeper: refusing to launch: the exclusion scan of $base did not complete (find status ${1:-missing}), so nothing would be hidden; check .nyiakeeper/exclusions.conf" >&2
    return 1
}

# _scan_hide_unreadable_dirs — after a find status 1, hide as a whole (dir stub) every
# directory under <base> that the host cannot list or search.
# WHY not warn and go on: the session owns the files, so it can chmod a directory that
# holds a hidden file; the next scan could not look inside and mounted it as is, and the
# next session restored the mode and read the secret (VM-verified).
# WHY a stub and not a refusal: root-owned volume dirs (database data) are common in
# projects; the container cannot read them either, so the stub changes nothing for them.
# The test is the shell's -r/-x per dir: BSD find has no -readable.
_scan_hide_unreadable_dirs() {
    [[ "$find_partial" == true && "$find_failed" != true ]] || return 0
    local m rc="" found=0
    while IFS= read -r -d '' m; do
        if [[ "$m" == "$_SCAN_FIND_RC_TAG="* ]]; then rc="${m#*=}"; continue; fi
        [[ -L "$m" ]] && continue      # its target is in the list under its own path
        [[ -r "$m" && -x "$m" ]] && continue
        found=$((found + 1))
        _scan_add_unreadable_dir "${m#"$base"/}"
    done < <(_scan_find "$base" d "$max_depth" false -name '*')
    _scan_unreadable_verdict "$rc" "$found"
}

# _scan_add_unreadable_dir <rel> — hide one unreadable dir (scan_exclusions' scope). No
# `!` line applies: what lies inside is unknown, so nothing shows it is safe to mount.
_scan_add_unreadable_dir() {
    local rel="$1"
    is_path_under_excluded_dir "$rel/x" "${scanned_excluded_dirs[@]}" && return 0
    _scan_name_ok "$rel" "$cpath" || return 0
    _volume_args_drop_under "$cpath/$rel"
    scanned_excluded_dirs+=("$rel")
    VOLUME_ARGS+=("-v" "$NYIA_STUB_DIR:$cpath/$rel:ro")
    print_verbose "Excluding unreadable directory: $rel"
}

# _scan_unreadable_verdict <find status> <unreadable dirs found> — go on when the status 1
# is explained by at least one unreadable dir; else refuse (what find missed is unknown,
# e.g. a dir that changed during the scan). The scan is uncacheable either way: a cache
# hit would not see a mode the session changes back and forth.
_scan_unreadable_verdict() {
    # shellcheck disable=SC2034  # read by write_exclusions_cache (exclusions-cache-utils.sh)
    EXCLUSION_SCAN_UNCACHEABLE=true
    if [[ "$1" == 0 || "$1" == 1 ]] && (( $2 > 0 )); then
        echo "Nyia Keeper: hiding $2 director$( (( $2 == 1 )) && echo y || echo ies) under $base that the host cannot read (their content could not be checked for exclusions); --verbose lists them" >&2
        return 0
    fi
    EXCLUSION_SCAN_REFUSED=true
    find_failed=true
    echo "Nyia Keeper: refusing to launch: the exclusion scan of $base could not read part of the tree and found no unreadable directory to hide (did a directory change during the scan?); run the launch again" >&2
    return 1
}

# _scan_compile_overrides <base> — the base's `!` lines, classified once (file_ov, dir_ov
# are scan_exclusions' locals), and ov_cls/ov_src (classified -> line as written, for the
# OD-1 warning; indexed arrays: a conf line is never an array subscript).
_scan_compile_overrides() {
    local -a raw=()
    local c line
    mapfile -t raw < <(get_user_override_patterns "$1")
    compile_exclusion_patterns "${raw[@]}"
    file_ov=("${EXCLUSION_COMPILED[@]}")
    mapfile -t raw < <(get_user_override_dirs "$1")
    compile_exclusion_patterns "${raw[@]}"
    dir_ov=("${EXCLUSION_COMPILED[@]}")
    ov_cls=() ov_src=() EXCLUSION_OD1_WARNINGS=() EXCLUSION_OD1_MORE=0
    while IFS= read -r -d '' c && IFS= read -r -d '' line; do
        ov_cls+=("$c"); ov_src+=("$line")
    done < <(_exclusion_override_entries "$1")
}

# _scan_od1_blocked <rel> <file|dir> — OD-1 (D-20261018-OD1-GITIGNORE): <rel> lies inside
# an excluded dir, so a `!` line matching it cannot apply (as in gitignore). Called from
# the very ancestor test that blocks it, so the warning and the rule cannot disagree.
# Records one warning per line and path in EXCLUSION_OD1_WARNINGS (scan_exclusions' scope).
_scan_od1_blocked() {
    local rel="$1" c
    local -a ovs=("${file_ov[@]}")
    [[ "$2" == dir ]] && ovs=("${dir_ov[@]}")
    (( ${#ovs[@]} )) || return 0
    for c in "${ovs[@]}"; do
        exclusion_path_matches "$rel" "$c" || continue
        _scan_excluded_ancestor "$rel"
        [[ -n "$REPLY" ]] || continue
        _scan_od1_record "$rel" "$REPLY" "$c"
    done
    return 0
}

# _scan_excluded_ancestor <rel> — REPLY = the shortest excluded dir strictly above <rel>.
_scan_excluded_ancestor() {
    local d
    REPLY=""
    for d in "${scanned_excluded_dirs[@]}"; do
        [[ -n "$d" && "$1" == "$d/"* ]] || continue
        [[ -z "$REPLY" || ${#d} -lt ${#REPLY} ]] && REPLY="$d"
    done
    return 0
}

# _scan_override_source <classified> — the `!` line as written (ov_src), else rebuilt.
# Compared on strategy + cleaned: the compiled dir overrides lost their trailing '/'.
_scan_override_source() {
    local i want="${1%%:*}:${1#*:*:*:}"
    for (( i = 0; i < ${#ov_cls[@]}; i++ )); do
        [[ "${ov_cls[i]%%:*}:${ov_cls[i]#*:*:*:}" == "$want" ]] && { printf '%s' "${ov_src[i]}"; return 0; }
    done
    printf '!%s' "${1#*:*:*:}"
}

# At most this many OD-1 warnings are kept (and printed); the rest are only counted in
# EXCLUSION_OD1_MORE (phase D SF2: planted files must not flood or slow every launch).
EXCL_OD1_WARN_CAP=20

# _scan_od1_record <rel> <excluded parent> <classified line> — one warning per line and
# path. Dedup is one lookup in od1_seen (scan_exclusions' local): the old scan over every
# earlier message was quadratic. Past the cap only the count grows, so the message (a
# fork, two escapes) is built at most EXCL_OD1_WARN_CAP times. The path and the line are
# container-controlled, so both are escaped for the terminal (phase D SF1).
_scan_od1_record() {
    local key="$3"$'\x1f'"$1" shown_rel
    [[ -n "${od1_seen["$key"]+x}" ]] && return 0
    od1_seen["$key"]=1
    if (( ${#EXCLUSION_OD1_WARNINGS[@]} >= EXCL_OD1_WARN_CAP )); then
        EXCLUSION_OD1_MORE=$(( EXCLUSION_OD1_MORE + 1 ))
        return 0
    fi
    nyia_display_safe "$1"; shown_rel="$REPLY"
    nyia_display_safe "$(_scan_override_source "$3")"
    EXCLUSION_OD1_WARNINGS+=("'$REPLY' cannot apply to $shown_rel: its parent $2/ is excluded; use '!$2/' to re-include that directory")
}

# od1_more_line — the line that stands for the uncounted warnings ("" when none).
od1_more_line() {
    REPLY=""
    (( ${EXCLUSION_OD1_MORE:-0} > 0 )) || return 0
    REPLY="...and $EXCLUSION_OD1_MORE more '!' lines that cannot apply (same cause; run 'nyia exclusions list' after fixing the ones above)"
}

# print_od1_warnings_verbose — the verbose launch reports the OD-1 lines (`list` always).
print_od1_warnings_verbose() {
    local w
    for w in "${EXCLUSION_OD1_WARNINGS[@]}"; do print_verbose "Warning: $w"; done
    od1_more_line
    [[ -z "$REPLY" ]] || print_verbose "Warning: $REPLY"
    return 0
}

# _path_in_git_dir <rel> — 0 when <rel> lies inside a `.git` directory (a `.git` component that is
# not the last one) or is a directory named `.git`. Pure string test, so it also filters a path read
# from a cache written before Plan 473. A `.git` FILE (worktree pointer) is a last component of a
# file: _scan_add_file allows it.
_path_in_git_dir() {
    [[ "$1" == .git/* || "$1" == */.git/* ]]
}

# _git_internal_pattern <cleaned pattern> — 0 for a user pattern that names `.git` or something in it.
_git_internal_pattern() {
    [[ "$1" == .git || "$1" == .git/* || "$1" == */.git || "$1" == */.git/* ]]
}

# _scan_add_dir <rel> <tmpfs_ok> — hide one matched dir (scan_exclusions' scope). Dedup by
# destination: a dir already hidden (or inside a hidden one) is skipped; a dir found by a
# later phase ABOVE earlier mounts replaces them (a ro stub cannot hold mountpoints).
_scan_add_dir() {
    local rel="$1"
    _path_in_git_dir "$rel" && return 0
    [[ "${rel##*/}" == .git ]] && return 0
    if is_path_under_excluded_dir "$rel/x" "${scanned_excluded_dirs[@]}"; then
        _scan_od1_blocked "$rel" dir
        return 0
    fi
    is_nyiakeeper_system_path "$rel" "$base" 2>/dev/null && return 0
    [[ "$rel" == .nyiakeeper ]] && { _warn_nyiakeeper_dir_pattern; return 0; }
    if (( ${#dir_ov[@]} )) && exclusion_matches_any "$rel" "${dir_ov[@]}"; then
        nyia_display_safe "$rel"   # before the name guard: may hold control bytes
        print_verbose "Override: keeping directory visible: $REPLY"
        return 0
    fi
    _scan_name_ok "$rel" "$cpath" || return 0
    _volume_args_drop_under "$cpath/$rel"
    scanned_excluded_dirs+=("$rel")
    if [[ "$2" == "true" ]] && is_package_manager_cache_pattern "${rel##*/}"; then
        VOLUME_ARGS+=("--mount" "type=tmpfs,destination=$cpath/$rel,tmpfs-mode=1777")
    else
        VOLUME_ARGS+=("-v" "$NYIA_STUB_DIR:$cpath/$rel:ro")
    fi
    print_verbose "Excluding directory: $rel"
}

# _warn_nyiakeeper_dir_pattern — a pattern matched `.nyiakeeper/` itself: it stays
# self-bound (step 9; a stub there would also stop the entrypoint reading the cache),
# and what lies inside it is still scanned file by file. One warning per scan.
_warn_nyiakeeper_dir_pattern() {
    [[ "${nyia_dir_warned:-}" == true ]] && return 0
    nyia_dir_warned=true
    echo "Nyia Keeper: Warning: a pattern matches the .nyiakeeper/ directory of $base; it is ignored for that directory (its control files are protected anyway)" >&2
}

# _scan_add_file <rel> — hide one matched file (scan_exclusions' scope), once.
_scan_add_file() {
    local rel="$1"
    _path_in_git_dir "$rel" && return 0
    _is_control_file_rel "$rel" && return 0
    is_nyiakeeper_system_path "$rel" "$base" 2>/dev/null && return 0
    if is_path_under_excluded_dir "$rel" "${scanned_excluded_dirs[@]}"; then
        _scan_od1_blocked "$rel" file
        return 0
    fi
    [[ -n "${seen_excluded_files[$rel]+x}" ]] && return 0
    if (( ${#file_ov[@]} )) && exclusion_matches_any "$rel" "${file_ov[@]}"; then
        nyia_display_safe "$rel"   # before the name guard: may hold control bytes
        print_verbose "Override: keeping file visible: $REPLY"
        return 0
    fi
    _scan_name_ok "$rel" "$cpath" || return 0
    seen_excluded_files["$rel"]=1
    VOLUME_ARGS+=("-v" "$NYIA_STUB_FILE:$cpath/$rel:ro")
    print_verbose "Excluding file: $rel"
}

# _scan_dir_phase <maxdepth> <prune> <tmpfs_ok> <pattern source cmd>...
_scan_dir_phase() {
    local depth="$1" prune="$2" tmpfs_ok="$3" m rc=""
    shift 3
    [[ "$find_failed" == "true" ]] && return 0
    local -a expr=()
    exclusion_build_find_expr expr "$base" "$case_flag" "$path_flag" < <("$@")
    while IFS= read -r -d '' m; do
        if [[ "$m" == "$_SCAN_FIND_RC_TAG="* ]]; then rc="${m#*=}"; continue; fi
        if [[ -L "$m" ]]; then _scan_add_link "${m#"$base"/}" dir "$tmpfs_ok"
        else _scan_add_dir "${m#"$base"/}" "$tmpfs_ok"; fi
    done < <(_scan_find "$base" d "$depth" "$prune" "${expr[@]}")
    _scan_check_find_status "$rc" || true
}

# _scan_file_phase <pattern source cmd>...
_scan_file_phase() {
    local m rc=""
    [[ "$find_failed" == "true" ]] && return 0
    local -a expr=()
    exclusion_build_find_expr expr "$base" "$case_flag" "$path_flag" < <("$@")
    while IFS= read -r -d '' m; do
        if [[ "$m" == "$_SCAN_FIND_RC_TAG="* ]]; then rc="${m#*=}"; continue; fi
        if [[ -L "$m" ]]; then _scan_add_link "${m#"$base"/}" file false
        else _scan_add_file "${m#"$base"/}"; fi
    done < <(_scan_find "$base" f "$max_depth" "$prune" "${expr[@]}")
    _scan_check_find_status "$rc" || true
}

# === LINKS (Plan 498 R1, R1b) ===
# A box reads a hidden file through any link that leads to it, so the scan hides what links point to:
# - a link whose own name matches a pattern: its target is hidden (_scan_add_link);
# - a file below a directory link: patterns with a '/' are also written for the real path (_scan_link_patterns), and a target
#   that the normal scan does not reach (in a dependency folder, or deeper than the link is) is scanned from its real path.
# Nothing is ever opened or listed THROUGH a link on the host: a target is resolved once, compared with the project's real
# path, and used as a path of the project afterwards. Every limit refuses the launch: a partial list would show a file.
# State, all locals of scan_exclusions: link_path / link_real (relative; "" = the project itself) / link_kind (dir, file,
# none), link_index[link path], scan_extra (absolute), link_file_pats, link_dir_pats.
EXCLUSION_LINK_MAX_LINKS=5000
EXCLUSION_LINK_MAX_STARTS=2000
EXCLUSION_LINK_MAX_CHAIN=24      # a chain of links longer than this: its cost grows with the cube (160 took 110 s)
EXCLUSION_LINK_MAX_PATTERNS=2000

# _scan_resolve <absolute path>... — RESOLVED[i] = the real path of argument i, "" when there is none. One process for
# all of them; one each when that answer does not line up (a link loop, or a realpath without -z and -m).
_scan_resolve() {
    local p r
    local -a part=()
    RESOLVED=()
    while (( $# )); do
        mapfile -d '' -t part < <(realpath -z -m -- "${@:1:500}" 2>/dev/null)
        if (( ${#part[@]} != ( $# < 500 ? $# : 500 ) )); then
            part=()
            for p in "${@:1:500}"; do r="$(realpath -- "$p" 2>/dev/null && printf x)"; r="${r%x}"; part+=("${r%$'\n'}"); done
        fi
        RESOLVED+=("${part[@]}")
        shift "$(( $# < 500 ? $# : 500 ))"
    done
}

# _scan_links_refuse <what> — a limit of this section was passed: no launch, with the first links named.
_scan_links_refuse() {
    local i shown=""
    EXCLUSION_SCAN_REFUSED=true
    find_failed=true
    for i in "${!link_path[@]}"; do
        (( i < 3 )) || break
        nyia_display_safe "${link_path[i]}"; shown+="${shown:+, }$REPLY"
    done
    echo "Nyia Keeper: refusing to launch: $1 (links such as: $shown). Remove links from the project, or move the folder that holds them out of it" >&2
}

# _scan_links_find <start>... — NUL-separated links below the starts, then the status record of _scan_find.
_scan_links_find() {
    local rc=0 d
    local -a names=(-name .git)
    if [[ "$prune" == true ]]; then for d in "${EXCL_DEPENDENCY_DIRS[@]}"; do names+=(-o -name "$d"); done; fi
    find "$@" -mindepth 1 -maxdepth "$max_depth" \( -type d \( "${names[@]}" \) -prune \) -o -type l -print0 2>/dev/null || rc=$?
    printf '%s=%s\0' "$_SCAN_FIND_RC_TAG" "$rc"
}

# _scan_link_note <link> <real path> — record one link.
_scan_link_note() {
    local a="${1#"$base"/}" r="$2" kind=none
    [[ -n "${link_index["$a"]+x}" ]] && return 0
    if [[ "$r" == "$base_real" ]]; then r=""; kind=dir
    elif [[ "$r" == "$base_real"/* ]]; then
        r="${r#"$base_real"/}"
        if [[ -d "$base_real/$r" ]]; then kind=dir; elif [[ -f "$base_real/$r" ]]; then kind="file"; fi
    fi
    link_index["$a"]=${#link_path[@]}
    link_path+=("$a"); link_real+=("$r"); link_kind+=("$kind")
}

# _scan_short_depth <real path below the project> — REPLY = how many names the shortest path has that leads there, through
# links too; empty when no scan reaches it. start_depth[<folder>] is that number for each start (the project itself: 0).
# In a standard scan a dependency folder on the way is not entered; a start inside one is reached by its link.
_scan_short_depth() {
    local s="$base/$1" rest slashes n
    REPLY=""
    while :; do
        if [[ -n "${start_depth["$s"]+x}" ]]; then
            rest="$base/$1"; rest="${rest#"$s"}"         # empty, or /name/name
            if [[ "$prune" != true ]] || ! exclusion_in_dependency_dir "${rest#/}/"; then
                slashes="${rest//[!\/]/}"
                n="${start_depth["$s"]}"        # never start_depth[...] inside (( )): bash would run a $(...) in a name
                n=$(( n + ${#slashes} ))
                [[ -n "$REPLY" ]] && (( REPLY <= n )) || REPLY=$n
            fi
        fi
        [[ "$s" == "$base"/* ]] || return 0
        s="${s%/*}"
    done
}

# _scan_links_reach — a folder that a link reaches by a shorter path than any so far (or at all) becomes a start with that
# depth; repeated until nothing gets shorter, because a shorter path to a folder shortens the path to the links in it.
# WHY: `find` counts from the project, but the box counts from the link. New folders are added to new_starts.
_scan_links_reach() {
    local i n changed=true
    while [[ "$changed" == true ]]; do
        changed=false
        for i in "${!link_path[@]}"; do
            [[ "${link_kind[i]}" == dir && -n "${link_real[i]}" ]] || continue
            _path_in_git_dir "${link_real[i]}/" && continue
            _scan_short_depth "${link_path[i]}"; n="$REPLY"
            [[ -n "$n" ]] || continue
            _scan_short_depth "${link_real[i]}"
            [[ -z "$REPLY" ]] || (( n < REPLY )) || continue
            [[ -n "${start_depth["$base/${link_real[i]}"]+x}" ]] || new_starts+=("$base/${link_real[i]}")
            start_depth["$base/${link_real[i]}"]=$n; changed=true
        done
    done
}

# _scan_links_box_paths — a link made in the box can name the project by its path there (<cpath>/...), which the host does not
# have. Such a target is resolved again below the project. Changes RESOLVED.
_scan_links_box_paths() {
    local i
    local -a all=("${RESOLVED[@]}") at=() again=()
    for i in "${!all[@]}"; do
        [[ "${all[i]}" == "$cpath"/* && "${all[i]}" != "$base_real" && "${all[i]}" != "$base_real"/* ]] || continue
        at+=("$i"); again+=("$base/${all[i]#"$cpath"/}")
    done
    (( ${#at[@]} )) || return 0
    _scan_resolve "${again[@]}"
    for i in "${!at[@]}"; do all[at[i]]="${RESOLVED[i]:-}"; done
    RESOLVED=("${all[@]}")
}

# _scan_links_collect — every link of the project, also below the extra starts it leads to (a folder is a start once, so
# link loops end).
_scan_links_collect() {
    local m rc i round=0
    local -a starts=("$base") new_starts=() found=() RESOLVED=()
    base_real="$(realpath -- "$base" 2>/dev/null)" || base_real=""
    [[ -n "$base_real" ]] || { _scan_check_find_status "" || true; return 0; }
    start_depth["$base"]=0
    while (( ${#starts[@]} )); do
        if (( round++ > EXCLUSION_LINK_MAX_CHAIN )); then
            _scan_links_refuse "a chain of more than $EXCLUSION_LINK_MAX_CHAIN links, one behind the other"
            return 0
        fi
        found=() new_starts=() rc=""
        while IFS= read -r -d '' m; do
            if [[ "$m" == "$_SCAN_FIND_RC_TAG="* ]]; then rc="${m#*=}"; continue; fi
            found+=("$m")
        done < <(_scan_links_find "${starts[@]}")
        _scan_check_find_status "$rc" || return 0
        (( ${#found[@]} )) || break
        if (( ${#link_path[@]} + ${#found[@]} > EXCLUSION_LINK_MAX_LINKS )); then
            link_path+=("${found[@]:0:3}"); link_path=("${link_path[@]#"$base"/}")
            _scan_links_refuse "more than $EXCLUSION_LINK_MAX_LINKS links"
            return 0
        fi
        _scan_resolve "${found[@]}"
        _scan_links_box_paths
        for i in "${!found[@]}"; do _scan_link_note "${found[i]}" "${RESOLVED[i]:-}"; done
        _scan_links_reach
        scan_extra+=(${new_starts[@]+"${new_starts[@]}"})
        if (( ${#scan_extra[@]} > EXCLUSION_LINK_MAX_STARTS )); then
            _scan_links_refuse "more than $EXCLUSION_LINK_MAX_STARTS link targets need a scan of their own"
            return 0
        fi
        starts=(${new_starts[@]+"${new_starts[@]}"})
    done
}

# _scan_links_recheck — the extra starts still are real paths of the project (a running session can swap a folder for a
# link while find runs); else the scan is refused.
_scan_links_recheck() {
    local i
    local -a RESOLVED=()
    [[ "$find_failed" != true ]] && (( ${#scan_extra[@]} )) || return 0
    _scan_resolve "${scan_extra[@]}"
    for i in "${!scan_extra[@]}"; do
        [[ "${RESOLVED[i]:-}" == "$base_real/${scan_extra[i]#"$base"/}" ]] && continue
        _scan_links_refuse "a folder changed during the exclusion scan; run the launch again"
        return 0
    done
}

# _scan_pattern_splits <pattern> — SPLIT_HEAD[] / SPLIT_TAIL[]: every place where the first part of a path pattern can end
# at a folder. '*' and '?' cross '/' here (as in find -path), so a cut after them counts too. A head made only of '*' and
# '/' is left out: it says nothing about the link, and the rest then matches the real path without help.
_scan_pattern_splits() {
    local p="$1" i c head tail
    SPLIT_HEAD=() SPLIT_TAIL=()
    for (( i = 0; i < ${#p}; i++ )); do
        c="${p:i:1}"
        [[ "$c" == '\' ]] && { i=$((i + 1)); continue; }
        case "$c" in '/'|'?'|']') tail="${p:i+1}" ;; '*') tail="*${p:i+1}" ;; *) continue ;; esac
        head="${p:0:i+1}"
        [[ -n "$tail" && -n "${head//[*\/]/}" ]] || continue
        SPLIT_HEAD+=("$head"); SPLIT_TAIL+=("$tail")
    done
}

# _scan_link_patterns <out array> — patterns on stdin (the forms of the scan's pattern sources); appends "/<real path>/<rest>"
# for each way a pattern with a '/' reaches below a directory link. Repeats on its own results (a link behind a link).
_scan_link_patterns() {
    local -n _slp_out="$1"
    local p f g i k restore=false
    local -a queue=() forms=() dirs=() EXCLUSION_FORMS=() SPLIT_HEAD=() SPLIT_TAIL=()
    local -A seen=()
    for i in "${!link_path[@]}"; do [[ "${link_kind[i]}" == dir ]] && dirs+=("$i"); done
    (( ${#dirs[@]} )) || { cat >/dev/null; return 0; }
    while IFS= read -r p; do [[ "$p" == */* ]] && queue+=("$p"); done
    if [[ "${EXCLUSION_MATCH_NOCASE:-false}" == true ]] && ! shopt -q nocasematch; then shopt -s nocasematch; restore=true; fi
    for (( k = 0; k < ${#queue[@]}; k++ )); do
        p="${queue[k]}"
        if [[ "$p" == "**/"* ]]; then forms=("${p#\*\*/}" "*/${p#\*\*/}"); else forms=("${p#/}"); fi
        for f in "${forms[@]}"; do
            _exclusion_globstar_forms "$f"
            for g in "${EXCLUSION_FORMS[@]}"; do _scan_link_pattern_one "$g"; done
        done
        (( ${#queue[@]} <= EXCLUSION_LINK_MAX_PATTERNS )) || break
    done
    [[ "$restore" == true ]] && shopt -u nocasematch
    (( ${#_slp_out[@]} <= EXCLUSION_LINK_MAX_PATTERNS && ${#queue[@]} <= EXCLUSION_LINK_MAX_PATTERNS )) && return 0
    _scan_links_refuse "links and path patterns together give more than $EXCLUSION_LINK_MAX_PATTERNS rules"
}

# _scan_link_pattern_one <pattern> — the work of _scan_link_patterns (its scope) for one form.
_scan_link_pattern_one() {
    local i j new
    _scan_pattern_splits "$1"
    for j in "${!SPLIT_HEAD[@]}"; do
        for i in "${dirs[@]}"; do
            # shellcheck disable=SC2053  # the head is a glob on purpose
            [[ "${link_path[i]}/" == ${SPLIT_HEAD[j]} ]] || continue
            _exclusion_glob_escape "${link_real[i]}"
            new="/${REPLY:+$REPLY/}${SPLIT_TAIL[j]}"
            [[ -n "${seen["$new"]+x}" ]] && continue
            seen["$new"]=1; _slp_out+=("$new"); queue+=("$new")
            (( ${#queue[@]} <= EXCLUSION_LINK_MAX_PATTERNS )) || return 0
        done
    done
}

# _scan_add_link <link> <file|dir: the kind of the pattern> <tmpfs_ok> — hide the target of a link whose name matched
# (scan_exclusions' scope). What the TARGET is decides how it is hidden. A `!` line on the link's name keeps this link from
# hiding anything; a target that matches a pattern under its own name stays hidden.
_scan_add_link() {
    local a="$1" i r n
    local -a ovs=("${file_ov[@]}") new_starts=() RESOLVED=()
    [[ "$2" == dir ]] && ovs=("${dir_ov[@]}")
    if [[ -z "${link_index["$a"]+x}" ]]; then          # made after the links were listed
        _scan_resolve "$base/$a"; _scan_link_note "$base/$a" "${RESOLVED[0]:-}"
    fi
    i="${link_index["$a"]}"; r="${link_real[i]}"
    [[ "${link_kind[i]}" == none ]] && return 0        # broken, or outside the project: not mounted
    is_path_under_excluded_dir "$a" "${scanned_excluded_dirs[@]}" && return 0
    if (( ${#ovs[@]} )) && exclusion_matches_any "$a" "${ovs[@]}"; then return 0; fi
    nyia_display_safe "$a"; n="$REPLY"
    if [[ -z "$r" ]]; then
        echo "Nyia Keeper: Warning: the link $n matches an exclusion pattern but points to the whole project: ignored" >&2
        link_kind[i]=none                              # said once
        return 0
    fi
    if [[ "${link_kind[i]}" == dir ]]; then
        i=${#scanned_excluded_dirs[@]}
        _scan_add_dir "$r" "$3"
        (( ${#scanned_excluded_dirs[@]} > i )) || return 0
    else
        [[ -n "${seen_excluded_files["$r"]+x}" ]] && return 0
        _scan_add_file "$r"
        [[ -n "${seen_excluded_files["$r"]+x}" ]] || return 0
    fi
    nyia_display_safe "$r"
    echo "Nyia Keeper: the link $n matches an exclusion pattern, so its target $REPLY is hidden" >&2
}

# _scan_shallow_dir_phase — the bare-word folder names, near the top of the project only: at the root and one level below it,
# also when that level is a linked folder.
_scan_shallow_dir_phase() {
    local s scan_extra_self=false
    local -a scan_extra=()
    _scan_dir_phase 2 false false _exclusion_shallow_pattern_lines
    for s in "${!start_depth[@]}"; do
        if [[ "${start_depth["$s"]}" == 1 ]]; then scan_extra+=("$s"); fi
    done
    (( ${#scan_extra[@]} == 0 )) || _scan_dir_phase 1 false false _exclusion_shallow_pattern_lines
}

# scan_exclusions <base> <container_path> — append the placeholder/tmpfs mounts for every
# excluded path under <base>. The caller checks EXCLUSION_SCAN_REFUSED (name guard).
scan_exclusions() {
    local base="$1" cpath="$2" max_depth="${EXCLUSION_MAX_DEPTH:-$EXCLUSION_DEFAULT_MAX_DEPTH}" case_flag path_flag="-path"
    case_flag="$(get_find_case_args "$base")"
    [[ "$case_flag" == "-iname" ]] && path_flag="-ipath"   # same case policy for paths (Plan 303)
    exclusion_set_case_policy "$case_flag"                  # and for the `!` side
    local -a scanned_excluded_dirs=() file_ov=() dir_ov=() ov_cls=() ov_src=()
    local -A seen_excluded_files=() od1_seen=()
    local find_failed=false find_partial=false nyia_dir_warned=false prune=true
    exclusion_scan_mode; [[ "$REPLY" == deep ]] && prune=false   # deep: dependency dirs too
    EXCLUSION_OD1_WARNINGS=() EXCLUSION_OD1_MORE=0
    # Review MF-1: a conf over the bounds is refused before it reaches find.
    exclusion_conf_check_limits "$base" || { EXCLUSION_SCAN_REFUSED=true; return 0; }
    _scan_compile_overrides "$base"
    _warn_git_patterns "$base"
    local base_real=""
    local -a link_path=() link_real=() link_kind=() scan_extra=() link_file_pats=() link_dir_pats=()
    local -A link_index=() start_depth=()
    _scan_links_collect
    if [[ "$find_failed" != true ]] && (( ${#link_path[@]} )); then
        _scan_link_patterns link_file_pats < <(_exclusion_file_pattern_lines "$base"; get_user_exclusion_file_paths "$base")
        _scan_link_patterns link_dir_pats < <(_exclusion_path_dir_pattern_lines; get_user_exclusion_dir_paths "$base")
    fi
    _scan_dir_phase "$max_depth" "$prune" true _exclusion_dir_pattern_lines "$base"
    _scan_shallow_dir_phase   # bare words: shallow only
    _scan_dir_phase "$max_depth" false false _exclusion_path_dir_pattern_lines
    _scan_dir_phase "$max_depth" false false get_user_exclusion_dir_paths "$base"
    (( ${#link_dir_pats[@]} )) && _scan_dir_phase "$max_depth" "$prune" false printf '%s\n' "${link_dir_pats[@]}"
    _scan_file_phase _exclusion_file_pattern_lines "$base"
    _scan_file_phase get_user_exclusion_file_paths "$base"
    (( ${#link_file_pats[@]} )) && _scan_file_phase printf '%s\n' "${link_file_pats[@]}"
    _scan_links_recheck
    _scan_git_crypt_phase
    _scan_hide_unreadable_dirs || true   # MF1: after every phase, so it sees every status
}

# === GIT-CRYPT KEYS (Plan 514) ===
# In an unlocked repository git-crypt keeps its key as a plain file: <git folder>/git-crypt/keys/<name>. The scan above never
# enters a `.git`, so this step looks for that one folder: anywhere in each `.git` folder (submodules, linked worktrees), and
# elsewhere in the project. WHY so wide: a session cannot rename a mount, but it can rename a folder above one
# (.git/modules/sub, a nested .git), and the next launch must still find the key.

# _scan_git_crypt_phase — uses scan_exclusions' scope.
_scan_git_crypt_phase() {
    local m rc="" d
    local -a deps=()
    [[ "$find_failed" == true ]] && return 0
    if [[ "$prune" == true ]]; then for d in "${EXCL_DEPENDENCY_DIRS[@]}"; do deps+=(-name "$d" -o); done; fi
    while IFS= read -r -d '' m; do
        if [[ "$m" == "$_SCAN_FIND_RC_TAG="* ]]; then rc="${m#*=}"; continue; fi
        is_path_under_excluded_dir "${m#"$base"/}/x" "${scanned_excluded_dirs[@]}" && continue
        _nyia_dest_hidden "$cpath/${m#"$base"/}" && continue   # a read-only member's .git: a placeholder holds no mount
        if [[ "${m##*/}" == .git ]]; then _scan_git_crypt_of "$m" || return 0; else _scan_git_crypt_hide "$m" || return 0; fi
    done < <(r=0; find "$base" ${scan_extra[@]+"${scan_extra[@]}"} -mindepth 1 -maxdepth "$max_depth" -type d \
                 \( ${deps[@]+"${deps[@]}"} -false \) -prune -o -type d -name .git -prune -print0 -o -type d -name git-crypt -print0 2>/dev/null || r=$?
             printf '%s=%s\0' "$_SCAN_FIND_RC_TAG" "$r")
    _scan_check_find_status "$rc" || true
}

# _scan_git_crypt_of <.git folder> — hide its key folders. 1 = the launch is refused.
_scan_git_crypt_of() {
    local g="$1" k rc _
    local -a found=()
    for k in modules worktrees; do
        [[ ! -L "$g/$k" ]] || { _scan_git_crypt_refuse "$g/$k" "is a link. Remove it"; return 1; }
    done
    for _ in 1 2 3; do   # another session's git makes and removes files meanwhile: find then says 1, as for a folder it cannot read
        rc=1; found=()
        while IFS= read -r -d '' k; do
            if [[ "$k" == "$_SCAN_FIND_RC_TAG="* ]]; then rc="${k#*=}"; else found+=("$k"); fi
        done < <(r=0; find "$g" -mindepth 1 -name git-crypt \( -type d -o -type l \) -print0 2>/dev/null || r=$?
                 printf '%s=%s\0' "$_SCAN_FIND_RC_TAG" "$r")
        [[ "$rc" != 0 ]] || break
    done
    [[ "$rc" == 0 ]] || { _scan_git_crypt_refuse "$g" "holds a folder that cannot be read, so a git-crypt key in it could stay visible. Repair its permissions"; return 1; }
    for k in ${found[@]+"${found[@]}"}; do _scan_git_crypt_hide "$k" || return 1; done
}

# _scan_git_crypt_hide <git-crypt folder> — hidden as a whole, so that no part of it can be renamed. Without a keys folder it is
# something else (a submodule or a worktree of that name).
_scan_git_crypt_hide() {
    local rel="${1#"$base"/}"
    is_path_under_excluded_dir "$rel/x" "${scanned_excluded_dirs[@]}" && return 0   # found twice, or below a hidden one
    [[ ! -L "$1" && ! -L "$1/keys" ]] || { _scan_git_crypt_refuse "$1" "is a link, or holds one, so the git-crypt key behind it could stay visible. Remove it"; return 1; }
    [[ -d "$1/keys" ]] || return 0
    [[ "/$rel" == */refs/* || "/$rel" == */logs/* ]] && _git_crypt_only_refs "$1" && return 0
    # Not _scan_name_ok: its fallback hides the folder above, which can be .git itself, and the binds of .git drop that later.
    _exclusion_name_is_safe "$rel" || { _scan_git_crypt_refuse "$1" "holds a git-crypt key and its path has a control character, ',' or ':' (or is not valid UTF-8), so it cannot be hidden. Rename or remove it"; return 1; }
    _volume_args_drop_under "$cpath/$rel"
    scanned_excluded_dirs+=("$rel")
    VOLUME_ARGS+=("-v" "$NYIA_STUB_DIR:$cpath/$rel:ro")
    print_verbose "Excluding the git-crypt keys: $rel"
}

# _git_crypt_only_refs <folder> — 0 when it is what a branch named git-crypt/... makes below refs/ or logs/: plain files that all
# start with an object id, or `ref: refs/` (a remote's HEAD). A git-crypt key starts with a zero byte, so it never passes. Reads 40 bytes of each file.
_git_crypt_only_refs() {
    local f ok=0
    while IFS= read -r -d '' f; do
        [[ "$f" != "$_SCAN_FIND_RC_TAG=0" ]] || { ok=1; continue; }
        [[ -f "$f" && ! -L "$f" && "$(head -c 40 -- "$f" 2>/dev/null | LC_ALL=C grep -acxE '[0-9a-f]{40}|ref: refs/.*')" == 1 ]] || return 1
    done < <(find "$1" ! -type d -print0 2>/dev/null && printf '%s=0\0' "$_SCAN_FIND_RC_TAG")
    (( ok ))
}

_scan_git_crypt_refuse() {   # <path> <why, and what to do>
    EXCLUSION_SCAN_REFUSED=true
    find_failed=true
    nyia_display_safe "$1"
    echo "Nyia Keeper: refusing to launch: $REPLY $2, then launch again" >&2
}

# exclusion_hidden_paths <container_path> — one "file<TAB>rel" or "dir<TAB>rel" line per
# path VOLUME_ARGS hides under <container_path> (placeholder file, placeholder dir or
# tmpfs). The ONE reader of the scan's output (cache writer, `list`, `init` status), so
# they cannot drift. Line-safe: a name with a control char never reaches VOLUME_ARGS.
exclusion_hidden_paths() {
    local cpath="$1" i spec rel
    for (( i = 0; i < ${#VOLUME_ARGS[@]}; i++ )); do
        spec="${VOLUME_ARGS[i+1]:-}"
        if [[ "${VOLUME_ARGS[i]}" == "-v" && "$spec" == "$NYIA_STUB_FILE:$cpath/"* ]]; then
            rel="${spec#"$NYIA_STUB_FILE:$cpath/"}"; rel="${rel%:ro}"
            [[ -n "$rel" ]] && printf 'file\t%s\n' "$rel"
        elif [[ "${VOLUME_ARGS[i]}" == "-v" && "$spec" == "$NYIA_STUB_DIR:$cpath/"* ]]; then
            rel="${spec#"$NYIA_STUB_DIR:$cpath/"}"; rel="${rel%:ro}"
            [[ -n "$rel" ]] && printf 'dir\t%s\n' "$rel"
        elif [[ "${VOLUME_ARGS[i]}" == "--mount" && "$spec" == type=tmpfs,*"destination=$cpath/"* ]]; then
            rel="${spec#*destination="$cpath"/}"; rel="${rel%%,*}"
            [[ -n "$rel" ]] && printf 'dir\t%s\n' "$rel"
        fi
    done
    return 0
}

# volume_args_to_exclusion_lists <container_path> — the hidden paths of VOLUME_ARGS as the
# global sets excluded_files / excluded_dirs (+ empty system_*), for the cache writer.
volume_args_to_exclusion_lists() {
    local kind rel
    # shellcheck disable=SC2034  # read by _build_exclusions_cache_body (exclusions-cache-utils.sh)
    declare -gA excluded_files excluded_dirs system_files system_dirs
    excluded_files=() excluded_dirs=() system_files=() system_dirs=()
    while IFS=$'\t' read -r kind rel; do
        if [[ "$kind" == file ]]; then excluded_files["$rel"]=1; else excluded_dirs["$rel"]=1; fi
    done < <(exclusion_hidden_paths "$1")
    return 0
}

# exclusion_preview_scan <base> <container_path> — what a fresh launch would hide under
# <base>, in VOLUME_ARGS, with NOTHING written under <base> (Plan 373 R5: `list` and
# `init` never write the cache nor create control files; only the mount scan does).
# Same guard, scan and creds stub as the mount. 1 when a launch would be refused.
exclusion_preview_scan() {
    VOLUME_ARGS=()
    # shellcheck disable=SC2034  # read by write_exclusions_cache (exclusions-cache-utils.sh)
    EXCLUSION_SCAN_UNCACHEABLE=false
    EXCLUSION_SCAN_REFUSED=false
    nyia_control_path_guard "$1" || return 1
    _stub_setup_or_fail "$1" || return 1
    # Plan 388: what a launch would use (approved conf or fallback), checked without a write or a question.
    local _NYIA_EXCL_CONF_BASE="${_NYIA_EXCL_CONF_BASE:-}" _NYIA_EXCL_CONF_FILE="${_NYIA_EXCL_CONF_FILE:-}" _pv_tmp=""
    if [[ "$_NYIA_EXCL_CONF_BASE" != "$1" ]] && declare -f nyia_pt_gate_exclusions >/dev/null 2>&1; then
        nyia_pt_gate_exclusions "$1" check || return 1
        _NYIA_EXCL_CONF_BASE="$1"; _NYIA_EXCL_CONF_FILE="$REPLY"; _pv_tmp="$REPLY"
    fi
    scan_exclusions "$1" "$2"
    [[ -z "$_pv_tmp" ]] || rm -f -- "$_pv_tmp"
    if [[ "$EXCLUSION_SCAN_REFUSED" == "true" ]]; then
        VOLUME_ARGS=()
        return 1
    fi
    apply_builtin_file_exclusions "$1" "$2" || { VOLUME_ARGS=(); return 1; }
}

# Main function: populate volume arguments array with exclusions.
# create_volume_args <project> [container_path]. Every call scans (Plan 498 R1c): a list of up to 60 s ago was used
# before, and a link or a secret file made since then stayed readable.
create_volume_args() {
    local project_path="$1"
    local container_path="${2:-/workspace}"
    print_verbose "create_volume_args: $project_path -> $container_path (ENABLE_MOUNT_EXCLUSIONS=$ENABLE_MOUNT_EXCLUSIONS)"

    _root_mount_preflight "$project_path" || return 1
    VOLUME_ARGS=("-v" "$project_path:$container_path:rw")
    # Plan 388 R5b: the scan, the cache key and the cache all read the content the gate verified (a
    # host-private snapshot): the approved conf, or the most hiding fallback. Local: dynamic scope covers
    # every reader below; a caller's own pair for this base (a workspace member's snapshot) is kept.
    local _NYIA_EXCL_CONF_BASE="${_NYIA_EXCL_CONF_BASE:-}" _NYIA_EXCL_CONF_FILE="${_NYIA_EXCL_CONF_FILE:-}" _cva_snap=""
    if [[ "$ENABLE_MOUNT_EXCLUSIONS" == "true" && "$_NYIA_EXCL_CONF_BASE" != "$project_path" ]]; then
        if ! declare -f nyia_pt_gate_exclusions >/dev/null 2>&1 || ! nyia_pt_gate_exclusions "$project_path" launch; then
            VOLUME_ARGS=()
            echo "Nyia Keeper: refusing to launch: the exclusions of $project_path could not be checked" >&2
            return 1
        fi
        _NYIA_EXCL_CONF_BASE="$project_path"; _NYIA_EXCL_CONF_FILE="$REPLY"; _cva_snap="$REPLY"
    fi

    if [[ "$ENABLE_MOUNT_EXCLUSIONS" == "true" ]]; then
        [[ -n "${EXCLUSION_SCAN_MODE:-}" ]] || exclusion_deep_scan_notice   # once per launch
        _root_exclusion_mounts "$project_path" "$container_path" || return 1
    else
        print_verbose "Mount exclusions disabled: built-in and control-file protections only"
        # This launch writes a v6 header: tell about the now-live `!` lines first.
        read_exclusions_cache_snapshot "$project_path" >/dev/null 2>&1 || true
        exclusion_upgrade_notice "$project_path" "${NYIA_CACHE_SNAPSHOT_VERSION:-}"
        _write_control_only_cache "$project_path"
    fi

    # SECURITY (Plan 314): built-in creds/env stub — applied on every path (scan or
    # exclusions disabled), independent of any `!` override.
    apply_builtin_file_exclusions "$project_path" "$container_path" || { VOLUME_ARGS=(); return 1; }
    # Plan 388 OWNER-3: an undeclared nested project gets the root's control-file protections too.
    nyia_protect_undeclared_nested "$project_path" "$container_path" || return 1
    # Plan 373 R4: last, exclusions on or off, so it replaces any mount at its destinations.
    apply_control_file_protections "$project_path" "$container_path" root || return 1
    # The per-launch snapshot (Plan 388) is not mounted: drop it (a refused launch leaves it; swept later).
    [[ -z "$_cva_snap" ]] || rm -f -- "$_cva_snap"
    return 0
}

# nyia_protect_undeclared_nested <base> <container_path> — Plan 388 OWNER-3 (verifier f3): a dir below
# <base> holding its own .nyiakeeper/ is a project of its own, launched later on its own; through the
# outer mount its exclusions.conf was a plain writable file (`!.env` planted from the outer session
# un-hid .env at its next launch). Each such dir gets the control-file mounts at its path (as a nested
# workspace repo does, Plan 373), and its conf is checked against its own trust record (recorded when
# it only narrows; a widening change is asked about, or refused at its own launch). A dir already hidden
# by the scan is skipped. 1 (VOLUME_ARGS empty) = refuse the launch.
nyia_protect_undeclared_nested() {
    local base="$1" cpath="$2" rel p alias
    declare -f nyia_pt_nested_nyia_dirs >/dev/null 2>&1 || return 0
    while IFS= read -r -d '' rel <&3; do   # fd 3: the gate may ask on stdin
        [[ -n "$rel" ]] || continue
        if ! _exclusion_name_is_safe "$rel"; then
            _nyia_dest_hidden "$cpath/$rel" && continue
            VOLUME_ARGS=()
            nyia_display_safe "$rel"
            _exclusion_name_is_utf8 "$rel" || REPLY="$(LC_ALL=C printf '%q' "$rel")"
            echo "Nyia Keeper: refusing to launch: the nested project $REPLY has a control character, ',' or ':' in its path (or is not valid UTF-8); rename it on the host" >&2
            return 1
        fi
        p="$base/$rel"; alias="$cpath/$rel"
        _nyia_dest_hidden "$alias" && continue
        nyia_control_path_guard "$p" || { VOLUME_ARGS=(); return 1; }
        _ensure_control_files_or_fail "$p" false || return 1
        if ! nyia_pt_gate_exclusions "$p" record; then VOLUME_ARGS=(); return 1; fi
        apply_control_file_protections "$p" "$alias" repo rw
        print_verbose "Protected the control files of the nested project $rel"
    done 3< <(nyia_pt_nested_nyia_dirs "$base")
    return 0
}

# _nyia_dest_hidden <container_path> — 0 when a dir placeholder or a tmpfs is mounted at it or at one of
# its parents (same rule as workspace.sh _volume_dest_hidden, which this lib must not depend on).
_nyia_dest_hidden() {
    local i spec dst REPLY      # a yes/no question: the caller's REPLY stays as it is
    for (( i = 0; i < ${#VOLUME_ARGS[@]}; i++ )); do
        spec="${VOLUME_ARGS[i+1]:-}"
        [[ "${VOLUME_ARGS[i]}" == "-v" && "$spec" == "$NYIA_STUB_DIR:"* ]] \
            || [[ "${VOLUME_ARGS[i]}" == "--mount" && "$spec" == type=tmpfs,* ]] || continue
        _volume_arg_destination "${VOLUME_ARGS[i]}" "$spec"; dst="$REPLY"
        [[ "$1" == "$dst" || "$1" == "$dst/"* ]] && return 0
    done
    return 1
}

# _root_mount_preflight <project> — reset the scan globals, run the control-path guard
# and set up the stub sources. 1 (VOLUME_ARGS empty) when the launch must not go on.
_root_mount_preflight() {
    VOLUME_ARGS=()
    # shellcheck disable=SC2034  # read by write_exclusions_cache (exclusions-cache-utils.sh)
    EXCLUSION_SCAN_UNCACHEABLE=false
    EXCLUSION_SCAN_REFUSED=false
    EXCLUSION_CACHE_WRITTEN=false   # set by _write_scan_cache (read by list --recreate)
    # Plan 373: refuse planted symlinks/FIFOs among the control paths, exclusions on or off.
    nyia_control_path_guard "$1" || return 1
    # Review SF-1: the workspace root stays mounted while its repos are appended, so
    # their stub sources must avoid it too (append_repo_volume_args reads this).
    _NYIA_MOUNT_ROOT="$1"
    # Phase A R2 should-fix: in a workspace the stub sources must also avoid every repo
    # mounted after the root (build_workspace_volume_args sets _NYIA_WS_MOUNT_DIRS).
    _stub_setup_or_fail "$1" ${_NYIA_WS_MOUNT_DIRS[@]+"${_NYIA_WS_MOUNT_DIRS[@]}"} || return 1
    _NYIA_ROOT_STUB_FILE="$NYIA_STUB_FILE"
    _ensure_control_files_or_fail "$1" true
}

# _root_exclusion_mounts <project> <container_path> — scan, then write the list the container reads. The old list is read
# first, only for its version (the upgrade notice).
_root_exclusion_mounts() {
    local project_path="$1" container_path="$2"
    NYIA_CACHE_SNAPSHOT_VERSION=""
    read_exclusions_cache_snapshot "$project_path" >/dev/null 2>&1 || true
    exclusion_upgrade_notice "$project_path" "${NYIA_CACHE_SNAPSHOT_VERSION:-}"
    print_verbose "Scanning for excluded files"
    VOLUME_ARGS=("-v" "$project_path:$container_path:rw")
    scan_exclusions "$project_path" "$container_path"
    # Plan 373 name guard: an unsafe matched name with no safe parent refuses the launch.
    if [[ "$EXCLUSION_SCAN_REFUSED" == "true" ]]; then
        VOLUME_ARGS=()
        return 1
    fi
    print_od1_warnings_verbose
    _write_scan_cache "$project_path" "$container_path"
}

# exclusion_upgrade_notice <project> <cache header version> — Plan 373 step 16
# (D-20261018-111007): before v6 every `!**/x` override was dead (F1), so upgrading
# UN-HIDES what those lines name. One stderr block before `docker run`, when the cache was
# written by an older scan and the conf has `!` lines; it fires once, because the same
# launch writes a v6 header (a skipped write fires it again: accepted). No cache = no
# earlier behaviour = no notice.
exclusion_upgrade_notice() {
    local v="$2" c line
    local -a lines=()
    [[ "$v" =~ ^[0-9]+$ ]] && (( v < 6 )) || return 0
    exclusion_conf_check_limits "$1" 2>/dev/null || return 0   # the scan refuses it anyway
    while IFS= read -r -d '' c && IFS= read -r -d '' line; do
        nyia_display_safe "$line"; lines+=("$REPLY")   # a conf line: escaped (phase D SF1)
    done < <(_exclusion_override_entries "$1")
    (( ${#lines[@]} )) || return 0
    # QA FINAL: only this form changed ('!name', '!a/b' and '!/a/b' worked on dev); every line is
    # still listed, since telling about one too many is the safe side.
    echo "Nyia Keeper: this version applies '!' lines of the form '!**/...', which were ignored before, so some files may now become visible. Your '!' lines (check them with 'nyia exclusions list'):" >&2
    printf '  %s\n' "${lines[@]}" >&2
}

# _write_scan_cache <project> <container_path> — cache the scan's lists. A refused or
# skipped write (unsafe path, lock busy, no no-follow tool) is not a launch error: the
# next launch rescans.
_write_scan_cache() {
    declare -f write_exclusions_cache >/dev/null 2>&1 || return 0
    volume_args_to_exclusion_lists "$2"
    _exclusion_lists_add_control_files
    if write_exclusions_cache "$1"; then
        # shellcheck disable=SC2034  # read by exclusions list --recreate (exclusions-commands.sh)
        EXCLUSION_CACHE_WRITTEN=true
        print_verbose "Assistant exclusions cache updated"
    else
        print_verbose "Assistant exclusions cache not written; the next launch rescans"
    fi
    return 0
}

# _exclusion_lists_add_control_files — list the stubbed conf and meta in excluded_files
# (Plan 373 step 12, R11): the entrypoint then marks a TRACKED stub skip-worktree, so it
# never shows as modified in the container's `git status`. (An untracked one is refused
# at commit by the pre-commit hook: the stub's first line is its marker.)
_exclusion_lists_add_control_files() {
    excluded_files[".nyiakeeper/exclusions.conf"]=1
    excluded_files[".nyiakeeper/.cache-meta"]=1
}

# _write_control_only_cache <project> — exclusions disabled: a `nocache` body listing only
# the control files. WHY write at all: the readonly-bound cache is what the entrypoint
# reads, and a stale body from an earlier launch would mark files that are now mounted
# for real skip-worktree (hiding the assistant's edits from git status). `nocache` makes
# the next enabled launch rescan.
_write_control_only_cache() {
    declare -f write_exclusions_cache >/dev/null 2>&1 || return 0
    # shellcheck disable=SC2034  # read by write_exclusions_cache
    declare -gA excluded_files=() excluded_dirs=() system_files=() system_dirs=()
    _exclusion_lists_add_control_files
    # shellcheck disable=SC2034  # read by write_exclusions_cache (exclusions-cache-utils.sh)
    EXCLUSION_SCAN_UNCACHEABLE=true
    write_exclusions_cache "$1" || print_verbose "Exclusions cache not written; skip-worktree may be stale"
    return 0
}

# === WORKSPACE MODE SUPPORT ===

NYIA_WORKSPACE_MEMBERS_BASE=/workspace-repos

# Appends volume mounts for a repo WITHOUT clearing VOLUME_ARGS
# Unlike create_volume_args(), this ADDS to existing array; the exclusions come from the
# same scan_exclusions (Plan 373: one scan, no copy to drift). Repos have no cache.
# Usage: append_repo_volume_args "$repo_path" "$container_base_path" ["$mode"]
#   mode: "ro" or "rw" (default: "rw")
append_repo_volume_args() {
    local repo_path="$1"
    local container_base="$2"  # NYIA_WORKSPACE_MEMBERS_BASE in a launch
    local mount_mode="${3:-rw}"  # Access mode: ro or rw
    local container_subpath
    container_subpath="$(nyia_workspace_member_cpath "$repo_path" "$container_base")"
    print_verbose "Appending repo mount: $repo_path -> $container_subpath"
    _repo_mount_preflight "$repo_path" "$mount_mode" || return 1

    # Add base mount for this repo (does NOT clear VOLUME_ARGS)
    VOLUME_ARGS+=("-v" "$repo_path:$container_subpath:${mount_mode}")
    # Plan 450 R12: an ro folder shows no .git at all (its history has no cutoff).
    if [[ "$mount_mode" == ro ]]; then
        _nyia_ro_hide_git "$repo_path" "$container_subpath" || { VOLUME_ARGS=(); return 1; }
    fi
    if [[ "${NYIA_WS_CONSOLIDATED:-}" == true ]]; then
        _nyia_member_mounts "$repo_path" "$container_subpath" || { VOLUME_ARGS=(); return 1; }
        return 0
    fi
    _repo_exclusion_mounts "$repo_path" "$container_subpath" || return 1
    # Plan 418 R2d: the member's old vibe session logs are hidden from the workspace box.
    _nyia_member_hide_vibe_logs "$repo_path" "$container_subpath" "$mount_mode" || { VOLUME_ARGS=(); return 1; }

    # SECURITY (Plan 314): creds/env stub — a hard floor, exclusions on or off.
    apply_builtin_file_exclusions "$repo_path" "$container_subpath" || { VOLUME_ARGS=(); return 1; }
    # Plan 373 step 10 (R4): last, exclusions on or off, like the root.
    _repo_gets_control_files "$mount_mode" || return 0
    apply_control_file_protections "$repo_path" "$container_subpath" repo
}

# === RO FOLDERS SHOW NO .git (Plan 450 R12, owner 2026-11-25) ===
# WHY: an ro member used to carry its full .git: the whole history, old secrets included, with no cutoff.
# The boundary is "no readable git METADATA": the empty read-only placeholder is the accepted form (git
# sees no repository there), as for every hidden path. Accepted cost: no git log/blame/diff in ro folders.

# _nyia_ro_hide_git <repo> <dest> — mask <dest>/.git by its type (a dir gets an empty ro dir, a file an
# empty ro file), and the gitdir and commondir a .git FILE points to wherever they lie under a mounted path.
# 1 = refuse the mount (a link, an odd type, or a target that cannot be masked).
_nyia_ro_hide_git() {
    local repo="$1" dest="$2"
    [[ -e "$repo/.git" || -L "$repo/.git" ]] || return 0
    if [[ -L "$repo/.git" ]]; then
        _nyia_ro_refuse "$repo" ".git is a link"; return 1
    elif [[ -d "$repo/.git" ]]; then
        _volume_args_drop_destination "$dest/.git"
        VOLUME_ARGS+=("-v" "$NYIA_STUB_DIR:$dest/.git:ro")
    elif [[ -f "$repo/.git" ]]; then
        _volume_args_drop_destination "$dest/.git"
        VOLUME_ARGS+=("-v" "$NYIA_STUB_FILE:$dest/.git:ro")
        _nyia_ro_hide_gitdirs "$repo" || return 1
    else
        _nyia_ro_refuse "$repo" ".git is neither a directory nor a file"; return 1
    fi
}

_nyia_ro_refuse() {
    echo "Nyia Keeper: refusing to mount $(nyia_show_config_text "$1") read-only: $2, so its history cannot be hidden from the box. Mount it rw with a cutoff, or fix the folder." >&2
}

# _nyia_ro_gitdir_of <repo> — prints the physical gitdir a .git file names, then its commondir if any.
# The file is read no-follow with a size cap. 1 = unreadable or not a gitdir pointer.
_nyia_ro_gitdir_of() {
    local body gd cd_
    body="$(nyia_safe_read_control_under "$1" .git 4096 2>/dev/null)" || return 1
    [[ "$body" == "gitdir: "* ]] || return 1
    gd="${body#gitdir: }"; gd="${gd%%$'\n'*}"
    [[ "$gd" == /* ]] || gd="$1/$gd"
    gd="$(nyia_physical_path "$gd")" || return 1
    printf '%s\n' "$gd"
    if [[ -f "$gd/commondir" ]]; then
        cd_="$(head -n 1 "$gd/commondir" 2>/dev/null)"
        [[ "$cd_" == /* ]] || cd_="$gd/$cd_"
        cd_="$(nyia_physical_path "$cd_")" || return 1
        printf '%s\n' "$cd_"
    fi
}

# _nyia_ro_hide_gitdirs <repo> — mask the gitdir and commondir at every container path that shows them.
_nyia_ro_hide_gitdirs() {
    local t out
    local -a targets=()
    # A variable, not `mapfile < <(...)`: the producer's failure (gitdir resolves, commondir does not) must
    # not be lost, or the mount would go on with a half-masked repo (R12).
    out="$(_nyia_ro_gitdir_of "$1")" || { _nyia_ro_refuse "$1" "its .git file does not name a readable gitdir and commondir"; return 1; }
    mapfile -t targets <<< "$out"
    [[ -n "$out" && ${#targets[@]} -gt 0 ]] || { _nyia_ro_refuse "$1" "its .git file does not name a readable gitdir"; return 1; }
    for t in "${targets[@]}"; do
        _nyia_ro_mask_target "$1" "$t" || return 1
    done
}

# _nyia_ro_mounted — fills hosts[], cps[], modes[] (dynamic scope) with every mounted dir of this launch,
# physical paths; the repo alone when no workspace build is running.
_nyia_ro_mounted() {
    local i d p
    if [[ -n "${_NYIA_WS_MOUNT_DIRS+x}" ]]; then
        for i in "${!_NYIA_WS_MOUNT_DIRS[@]}"; do
            d="${_NYIA_WS_MOUNT_DIRS[i]}"; [[ -n "$d" ]] || continue
            p="$(nyia_physical_path "$d")" || return 1
            hosts+=("$p"); modes+=("${_NYIA_WS_MOUNT_MODES[i]:-rw}")
            if [[ "$i" -eq 0 ]]; then cps+=("${_NYIA_WS_ROOT_CP:-/workspace}"); else cps+=("$(nyia_workspace_member_cpath "$d")"); fi
        done
    fi
}

# _nyia_ro_mask_target <repo> <phys path> — one ro dir mask per container path that shows <phys path>.
# Refused when that path is, or lies in, the .git of an rw mounted dir: hiding it would hide that dir's own
# history too (no exception, R4-MF5). A path under an ro dir's .git is already masked. Not under any mount
# = not shown = nothing to do.
_nyia_ro_mask_target() {
    local repo="$1" t="$2" i rel alias
    local -a hosts=() cps=() modes=()
    _nyia_ro_mounted || { _nyia_ro_refuse "$repo" "a mounted path cannot be resolved"; return 1; }
    for i in "${!hosts[@]}"; do
        [[ "$t" == "${hosts[i]}/"* ]] || continue
        rel="${t#"${hosts[i]}"/}"
        if [[ "$rel" == .git || "$rel" == .git/* ]]; then
            [[ "${modes[i]}" == ro ]] && continue
            _nyia_ro_refuse "$repo" "its gitdir ($(nyia_show_config_text "$t")) is inside the .git of a mounted rw folder"; return 1
        fi
        alias="${cps[i]}/$rel"
        _volume_args_drop_destination "$alias"
        VOLUME_ARGS+=("-v" "$NYIA_STUB_DIR:$alias:ro")
    done
}

# _repo_gets_control_files <mode> — 0 for an rw repo: it gets the root's protections
# minus the cache bind (repos have no cache). Its .nyiakeeper/ and conf are created when
# absent (OWNER-1 option (a)), because a repo conf is honoured: a container could
# otherwise create one in a repo that had none, for the next launch to read. WHY an rw
# repo: it is one the assistant works in, so the standard conf belongs there like the
# root's. An ro repo is not written here: its own mount cannot be written from the
# container (one nested in an rw mount is, so protect_nested_control_dirs creates it).
_repo_gets_control_files() {
    [[ "$1" == rw && "${NYIA_WS_CONSOLIDATED:-}" != true ]]   # Plan 391 R5: a member gets none
}

# _repo_mount_preflight <repo> <mode> — the path guard, the stub sources (outside the
# root and every repo) and, for an rw repo, its missing .nyiakeeper/ and control files.
# 1 (VOLUME_ARGS empty) when the launch must not go on.
_repo_mount_preflight() {
    # Plan 373: refuse planted symlinks/FIFOs among the repo's control paths.
    nyia_control_path_guard "$1" || { VOLUME_ARGS=(); return 1; }
    EXCLUSION_SCAN_REFUSED=false
    _stub_setup_or_fail "$1" "${_NYIA_MOUNT_ROOT:-}" ${_NYIA_WS_MOUNT_DIRS[@]+"${_NYIA_WS_MOUNT_DIRS[@]}"} || return 1
    # The root's mounts already point at its stub sources: a repo that resolved others
    # would leave the root's inside a mounted dir (phase A R2). Same dirs, same answer,
    # so a difference means the host changed under us: refuse.
    if [[ -n "${_NYIA_WS_MOUNT_DIRS+x}" && "$NYIA_STUB_FILE" != "${_NYIA_ROOT_STUB_FILE:-}" ]]; then
        VOLUME_ARGS=()
        echo "Nyia Keeper: refusing to launch: the placeholder dir changed between the workspace root and $1" >&2
        return 1
    fi
    _repo_gets_control_files "$2" || return 0
    nyia_ensure_repo_control_files "$1"
}

# nyia_ensure_repo_control_files <repo> — _ensure_control_files_or_fail for a workspace
# repo (no cache); when this creates the repo's .nyiakeeper/, it is also git-ignored
# locally (nyia_repo_git_exclude_control_dir).
nyia_ensure_repo_control_files() {
    local created=false
    [[ -e "$1/.nyiakeeper" || -L "$1/.nyiakeeper" ]] || created=true
    _ensure_control_files_or_fail "$1" false || return 1
    [[ "$created" == true ]] && nyia_repo_git_exclude_control_dir "$1"
    return 0
}

# nyia_repo_git_exclude_control_dir <repo> — add `/.nyiakeeper/` to <repo>/.git/info/exclude
# (local, never committed), so the control files the launch just created do not show in
# `git status`, and `git add -A` does not stage the placeholder (the commit hook would
# refuse the commit). Best effort, never fails the launch. Skipped when .git is not a
# plain dir (a worktree or submodule `.git` file is not followed). No-follow at every
# step, and a second hard link is refused, like the control files. Git itself is not
# run: the repo's config is container-writable.
nyia_repo_git_exclude_control_dir() {
    _nyia_repo_git_exclude_line "$1" "/.nyiakeeper/" || print_verbose "Not adding /.nyiakeeper/ to $1/.git/info/exclude"
    return 0
}

# _nyia_repo_git_exclude_line <repo> <line> — the no-follow append. 1 = not written; the caller decides
# whether that matters.
_nyia_repo_git_exclude_line() {
    local repo="$1" f="$1/.git/info/exclude" body="" line="$2"
    [[ -d "$repo/.git" && ! -L "$repo/.git" ]] || return 1
    nyia_safe_mkdir_under "$repo" .git/info 2>/dev/null || return 1
    if [[ -e "$f" || -L "$f" ]]; then
        _nyia_single_link "$f" && body="$(nyia_safe_read_file "$f")" || return 1
    fi
    grep -qxF -- "$line" <<< "$body" && return 0
    printf '%s%s\n' "${body:+$body$'\n'}" "$line" | nyia_safe_write_under "$repo" .git/info/exclude 2>/dev/null
}

# nyia_workspace_member_cpath <repo> [base] — prints the member's mount point, the ONE rule for the
# mount builder, the nested guard, the git-history cutoff and (through NYIA_WORKSPACE_REPO_CPATHS) the
# entrypoint. WHY outside the project's container path: Docker creates a bind target under another
# bind on the HOST, root-owned and never cleaned (R18). The hash: same-basename repos never collide
# (Issue #10). Sanitised like get_canonical_container_path: `:`, `,` or a newline would split a spec.
nyia_workspace_member_cpath() {
    local name hash base="${2:-$NYIA_WORKSPACE_MEMBERS_BASE}" REPLY
    if [[ "${NYIA_WS_CONSOLIDATED:-}" == true ]] && nyia_member_id "$1"; then
        printf '%s/%s\n' "$base" "$REPLY"
        return 0
    fi
    hash="$(printf '%s' "$1" | portable_sha256sum | cut -c1-8)"
    name="$(printf '%s' "${1##*/}" | LC_ALL=C tr '[:upper:]\n' '[:lower:]-' | LC_ALL=C tr -s '[:space:]_' '-' \
        | LC_ALL=C sed 's/[^a-z0-9-]//g; s/-\{2,\}/-/g; s/^-//; s/-$//' | cut -c1-40)"
    printf '%s/%s-%s\n' "$base" "${name:-repo}" "$hash"
}

# === CONSOLIDATED MEMBERS (Plan 391) ===

# shellcheck disable=SC2034  # read by lib/workspace.sh
NYIA_MEMBER_MARKER=".nyiakeeper-workspace-member"

# nyia_member_id <real_path> — REPLY = the sanitised basename; 1 when that is not a valid id (empty, or
# over 40 characters). WHY refuse and not cut: a shortened id would point at another member's state.
nyia_member_id() {
    local -x LC_ALL=C
    local name="${1##*/}"
    name="${name,,}"
    name="${name//[^a-z0-9-]/-}"
    while [[ "$name" == *--* ]]; do name="${name//--/-}"; done
    name="${name#-}"; name="${name%-}"
    REPLY="$name"
    [[ "$name" =~ ^[a-z0-9][a-z0-9-]{0,39}$ ]]
}

# nyia_member_nyia_dir <root> <id> — P5: prints <root>/.nyiakeeper/projects/<id>, created no-follow. The
# root is container-writable, so a link anywhere on the way refuses.
nyia_member_nyia_dir() {
    local -x LC_ALL=C
    [[ "$2" =~ ^[a-z0-9][a-z0-9-]{0,39}$ ]] || return 1
    nyia_safe_mkdir_under "$1" ".nyiakeeper/projects/$2" || return 1
    printf '%s/.nyiakeeper/projects/%s\n' "$1" "$2"
}

# nyia_member_override_paths — P6: what a member must not bring into the session. WHY the prompt names
# from hide-footprint's list: one list, so a new assistant cannot be missed here.
nyia_member_override_paths() {
    if [[ -z "${NYIA_PROMPT_FILENAMES+x}" ]]; then
        # shellcheck source=lib/hide-footprint.sh
        source "$(dirname "${BASH_SOURCE[0]}")/hide-footprint.sh" || return 1
    fi
    printf '%s\n' .nyiakeeper .claude .codex .opencode .vibe .mcp.json "${NYIA_PROMPT_FILENAMES[@]}"
}

# _nyia_member_path_kind <path> — REPLY = absent, dir or file; 1 for anything else, a link included. WHY
# a link refuses: Docker resolves a bind destination, and a dangling one creates a host path (R7).
_nyia_member_path_kind() {
    REPLY=absent
    [[ -L "$1" ]] && return 1
    [[ -e "$1" ]] || return 0
    REPLY="file"; [[ -f "$1" ]] && return 0
    REPLY=dir; [[ -d "$1" ]]
}

# _nyia_member_conf_has_override <file> — 0 when a line is a `!` override. The classifier's own rule: a
# quoted "!x" is a literal name. Until Plan 388 a member conf may only hide more.
_nyia_member_conf_has_override() {
    local c line
    while IFS= read -r -d '' c && IFS= read -r -d '' line; do
        return 0
    done < <(_NYIA_EXCL_CONF_BASE=/nyia-member-check _NYIA_EXCL_CONF_FILE="$1" _exclusion_override_entries /nyia-member-check)
    return 1
}

# nyia_member_conf_read <root> <id> — prints a private temp holding the member's conf, read once through
# P1: what is checked is what is scanned. Absent = an empty temp. No write in the root. 1 = refused.
nyia_member_conf_read() {
    local rel=".nyiakeeper/projects/$2/exclusions.conf" tmp
    tmp="$(mktemp)" || return 1
    if [[ -e "$1/$rel" || -L "$1/$rel" ]] && ! nyia_safe_read_control_under "$1" "$rel" "$EXCLUSION_CONF_MAX_BYTES" >"$tmp"; then
        rm -f -- "$tmp"; return 1
    fi
    printf '%s\n' "$tmp"
}

# _nyia_member_conf_snapshot <root> <id> — nyia_member_conf_read, the file created first when absent:
# its stub needs a source (R18).
_nyia_member_conf_snapshot() {
    local rel=".nyiakeeper/projects/$2/exclusions.conf"
    nyia_member_nyia_dir "$1" "$2" >/dev/null || return 1
    if [[ ! -e "$1/$rel" && ! -L "$1/$rel" ]]; then
        _exclusions_conf_template | nyia_safe_write_under "$1" "$rel" || return 1
    fi
    nyia_member_conf_read "$1" "$2"
}

# _nyia_member_hide <repo> <cpath> — R7: a read-only placeholder over each P6 path that exists. 1 = a
# link or an odd type there. A dir placeholder drops what was mounted inside it: an ro stub holds none.
_nyia_member_hide() {
    local p kind REPLY
    while IFS= read -r p; do
        _nyia_member_path_kind "$1/$p" || { echo "Nyia Keeper: refusing to launch: $1/$p is a symlink or not a file or directory (remove it on the host)" >&2; return 1; }
        kind="$REPLY"
        [[ "$kind" != absent ]] || continue
        _volume_args_drop_destination "$2/$p"
        if [[ "$kind" == dir ]]; then
            _volume_args_drop_under "$2/$p"
            VOLUME_ARGS+=("-v" "$NYIA_STUB_DIR:$2/$p:ro")
        else
            VOLUME_ARGS+=("-v" "$NYIA_STUB_FILE:$2/$p:ro")
        fi
    done < <(nyia_member_override_paths)
}

# _nyia_member_hide_vibe_logs <repo> <cpath> [ro|rw] — Plan 418 R2d, for a member that is not consolidated (a
# consolidated one has its whole .nyiakeeper and .vibe hidden already): its OLD vibe session logs, never
# migrated (owner decision D-20261103-owner-418-5), get the read-only placeholder in the workspace box.
# <repo>/.nyiakeeper/vibe/logs is created first (no-follow) when <repo>/.nyiakeeper is a real dir, so a dir
# an old box creates there after the workspace started is hidden too. Not in an ro member: nothing is ever
# written into an ro repo (docs/WORKSPACE.md); there an existing dir is masked, a later one is a residual; .vibe/logs only when it exists (no
# supported Nyia creates it). A link or another type on the way refuses the launch (Docker resolves a
# bind destination). 1 = refuse.
_nyia_member_hide_vibe_logs() {
    local p pre comp rest kind REPLY
    if [[ "${3:-rw}" != ro ]] && _nyia_member_path_kind "$1/.nyiakeeper" && [[ "$REPLY" == dir ]]; then
        if ! nyia_safe_mkdir_under "$1" .nyiakeeper/vibe/logs >/dev/null 2>&1; then
            echo "Nyia Keeper: refusing to launch: cannot create $1/.nyiakeeper/vibe/logs (a symlink or a file on the way? remove it on the host)" >&2
            return 1
        fi
    fi
    for p in .nyiakeeper/vibe/logs .vibe/logs; do
        pre="$1"; rest="$p"; kind=absent
        while [[ -n "$rest" ]]; do
            comp="${rest%%/*}"; [[ "$rest" == */* ]] && rest="${rest#*/}" || rest=""
            pre="$pre/$comp"
            _nyia_member_path_kind "$pre" || { echo "Nyia Keeper: refusing to launch: $pre is a symlink or not a file or directory (remove it on the host)" >&2; return 1; }
            kind="$REPLY"
            [[ "$kind" == dir ]] && continue
            [[ "$kind" == absent ]] && break
            [[ -z "$rest" ]] || { kind=absent; break; }   # a file above the logs dir: nothing there to hide
            echo "Nyia Keeper: refusing to launch: $pre is not a directory (remove it on the host)" >&2
            return 1
        done
        [[ "$kind" == dir ]] || continue
        # Already hidden: the member's own exclusions put the placeholder over this dir or a parent. A
        # mount inside that read-only placeholder would need a mountpoint Docker cannot create.
        _nyia_stub_covers "$2/$p" && continue
        _volume_args_drop_destination "$2/$p"
        _volume_args_drop_under "$2/$p"
        VOLUME_ARGS+=("-v" "$NYIA_STUB_DIR:$2/$p:ro")
    done
    return 0
}

# _nyia_stub_covers <dest> — 0 when VOLUME_ARGS binds the dir placeholder at <dest> or at a parent of it.
_nyia_stub_covers() {
    local i d
    for (( i = 0; i + 1 < ${#VOLUME_ARGS[@]}; i++ )); do
        [[ "${VOLUME_ARGS[i]}" == -v && "${VOLUME_ARGS[i+1]}" == "$NYIA_STUB_DIR:"*":ro" ]] || continue
        d="${VOLUME_ARGS[i+1]#"$NYIA_STUB_DIR:"}"; d="${d%:ro}"
        [[ "$1" == "$d" || "$1" == "$d/"* ]] && return 0
    done
    return 1
}

# _nyia_member_mounts <repo> <cpath> — what follows the base mount of a consolidated member: exclusions
# from the root's copy, the creds floor, the hiding, and the stub over the root's copy. Reads the root
# and its container path from build_workspace_volume_args (dynamic scope).
# Plan 452: an `rw+local` member also gets its own exclusions (R4: the 388 gate's snapshot appended to the
# root's copy, so it can only hide more), the pre-created .nyiakeeper (R6) and its seal (lib/workspace.sh).
_nyia_member_mounts() {
    local id conf rc=0 REPLY local_member=false
    nyia_member_id "$1" || return 1
    id="$REPLY"
    if declare -f nyia_ws_member_is_local >/dev/null 2>&1 && nyia_ws_member_is_local "$1"; then local_member=true; fi
    conf="$(_nyia_member_conf_snapshot "$_NYIA_WS_ROOT" "$id")" || { echo "Nyia Keeper: refusing to launch: $_NYIA_WS_ROOT/.nyiakeeper/projects/$id/exclusions.conf is a link or cannot be read safely" >&2; return 1; }
    if _nyia_member_conf_has_override "$conf"; then
        echo "Nyia Keeper: refusing to launch: $_NYIA_WS_ROOT/.nyiakeeper/projects/$id/exclusions.conf has a '!' line, which a workspace member cannot use yet" >&2
        rc=1
    else
        if [[ "$local_member" == true ]]; then
            if nyia_ws_rwl_own_conf "$1" "$id"; then
                if [[ -n "$REPLY" ]]; then
                    nyia_ws_append_private "$conf" "$REPLY" || rc=1
                    rm -f -- "$REPLY"
                fi
            else
                rc=1
            fi
        fi
        if (( rc == 0 )); then
            local _NYIA_EXCL_CONF_BASE="$1" _NYIA_EXCL_CONF_FILE="$conf"
            _repo_exclusion_mounts "$1" "$2" || rc=1
        fi
    fi
    rm -f -- "$conf"
    (( rc == 0 )) || return 1
    apply_builtin_file_exclusions "$1" "$2" || return 1
    if [[ "$local_member" == true ]]; then nyia_ws_rwl_precreate "$1" || return 1; fi
    _nyia_member_hide "$1" "$2" || return 1
    if [[ "$local_member" == true ]]; then nyia_ws_rwl_seal "$1" "$2" || return 1; fi
    VOLUME_ARGS+=("-v" "$NYIA_CONTROL_STUB_FILE:$_NYIA_WS_ROOT_CP/.nyiakeeper/projects/$id/exclusions.conf:ro")
}

# nyia_workspace_member_cpaths — the launch's members, one path per line, in WORKSPACE_REPOS order.
nyia_workspace_member_cpaths() {
    local repo
    for repo in "${WORKSPACE_REPOS[@]}"; do nyia_workspace_member_cpath "$repo"; done
}

# _repo_exclusion_mounts <repo> <container_subpath> — scan the repo (when exclusions are
# on). 1 (VOLUME_ARGS emptied) when the scan refuses (name guard, find failure, bounds).
_repo_exclusion_mounts() {
    if [[ "$ENABLE_MOUNT_EXCLUSIONS" != "true" ]]; then
        print_verbose "Mount exclusions disabled, skipping repo exclusion scanning"
        return 0
    fi
    # Plan 388 SF1: a member's own exclusions.conf is container-writable like the root's (an rw member
    # through its mount, any member through a session in it), so it goes through the same gate: the scan
    # reads the host-private snapshot of what was verified (the approved conf, or the most hiding
    # fallback), and the record is the member's own (its P2 state dir). Local: the root's pair stays; a
    # caller's pair for this base is kept (a consolidated member: the host snapshot of projects/<id>/).
    local _NYIA_EXCL_CONF_BASE="${_NYIA_EXCL_CONF_BASE:-}" _NYIA_EXCL_CONF_FILE="${_NYIA_EXCL_CONF_FILE:-}" snap=""
    if [[ "$_NYIA_EXCL_CONF_BASE" != "$1" ]]; then
        if ! declare -f nyia_pt_gate_exclusions >/dev/null 2>&1 || ! nyia_pt_gate_exclusions "$1" launch; then
            VOLUME_ARGS=()
            nyia_display_safe "$1"
            echo "Nyia Keeper: refusing to launch: the exclusions of $REPLY could not be checked" >&2
            return 1
        fi
        _NYIA_EXCL_CONF_BASE="$1"; _NYIA_EXCL_CONF_FILE="$REPLY"; snap="$REPLY"
    fi
    scan_exclusions "$1" "$2"
    [[ -z "$snap" ]] || rm -f -- "$snap"   # not mounted: the scan was its only reader
    # Plan 373 name guard: an unsafe matched name at the repo root refuses the launch.
    if [[ "$EXCLUSION_SCAN_REFUSED" == "true" ]]; then
        VOLUME_ARGS=()
        return 1
    fi
    print_od1_warnings_verbose
    return 0
}
