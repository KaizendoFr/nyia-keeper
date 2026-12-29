#!/usr/bin/env bash
# SPDX-License-Identifier: AGPL-3.0-or-later OR Proprietary
# Copyright (c) 2024 Nyia Keeper Contributors
#
# Plan 458: add-ons are HOST scripts (own: ~/.config/nyiakeeper/addons/, team: <team dir>/addons/).
# Nothing here runs a box. Threat model: an add-on folder may have been written by a session (the team
# dir can sit inside a mounted project) or by a teammate, so NO add-on runs before the host approved its
# exact bytes, and what runs is the private snapshot that was hashed, never the live file.
#   own/team folder --(one pinned read)--> private snapshot + digest --(compare)--> approval record
#   no match: show the change, ask at a terminal --> approved copy + record --> run the SNAPSHOT.
# The locations are fixed (no env var, config key or project file selects them). Libs are sourced by the
# dev bin/nyia and by the runtime dispatcher (lib/addon-commands.sh).

if [[ -n "${_NYIA_ADDONS_LOADED:-}" ]]; then
    return 0 2>/dev/null || true
fi
_NYIA_ADDONS_LOADED=1

# Only the no-follow helpers are loaded here. The command-path libs (config resolver, trust gate,
# workspace) are loaded by addon-commands.sh: this file is sourced by the LAUNCHER at load time, and
# sourcing command-policy.sh there would replace functions a caller already defined.
_NYIA_ADDONS_DIR="$(dirname "${BASH_SOURCE[0]}")"
declare -f nyia_safe_read_control_under >/dev/null 2>&1 \
    || { [[ -f "$_NYIA_ADDONS_DIR/exclusions-cache-utils.sh" ]] && source "$_NYIA_ADDONS_DIR/exclusions-cache-utils.sh"; }

# Fixed locations below the account home (R1) and the caps (R2, R8, R2-S1).
_NYIA_ADDON_OWN_REL=".config/nyiakeeper/addons"
_NYIA_ADDON_TRUST_REL=".config/nyiakeeper/addon-trust"
_NYIA_ADDON_MAX_FILE=262144
_NYIA_ADDON_MAX_TOTAL=1048576
_NYIA_ADDON_MAX_ENTRIES=64
_NYIA_ADDON_SYS_PATH="/usr/local/bin:/usr/bin:/bin"

# --- seams (a test replaces them; they are functions, never env) ---------------------------------

# _nyia_addon_home — the account's home from the account database (field 6, cut: no locale), never $HOME.
_nyia_addon_home() {
    local line h
    line="$(getent passwd "$(id -u)" 2>/dev/null)" || return 1
    h="$(printf '%s\n' "$line" | cut -d: -f6)"
    [[ "$h" == /* && -d "$h" ]] || return 1
    printf '%s\n' "$h"
}

# _nyia_addon_team_root — the team dir (NYIA_TEAM_DIR of the trusted GLOBAL nyia.conf), physical, or nothing.
_nyia_addon_team_root() {
    local t
    declare -f resolve_team_dir >/dev/null 2>&1 || return 1
    t="$(resolve_team_dir 2>/dev/null)" || return 1
    [[ -n "$t" ]] || return 1
    nyia_physical_path "$t"
}

# --- small checks ---------------------------------------------------------------------------------

# _nyia_addon_name_ok <name> — R2. LC_ALL=C: under a UTF-8 collating locale [A-Za-z] would match "é".
_nyia_addon_name_ok() {
    local -x LC_ALL=C
    [[ "$1" =~ ^[A-Za-z0-9][A-Za-z0-9._-]{0,63}$ ]]
}

# _nyia_addon_mode <path> — the octal mode (4 digits), from `ls -ld` (POSIX has no stat form; the first
# ten characters do not depend on the locale).
_nyia_addon_mode() {
    local -x LC_ALL=C
    local l s i v sp=0
    l="$(ls -ld -- "$1" 2>/dev/null)" || return 1
    s="${l:1:9}"
    [[ ${#s} -eq 9 ]] || return 1
    local oct=""
    for i in 0 3 6; do
        v=0
        [[ "${s:i:1}" == r ]] && v=$(( v + 4 ))
        [[ "${s:i+1:1}" == w ]] && v=$(( v + 2 ))
        case "${s:i+2:1}" in x) v=$(( v + 1 )) ;; s|t) v=$(( v + 1 )) ;; esac
        case "${s:i+2:1}" in s|S) [[ $i -eq 0 ]] && sp=$(( sp + 4 )) || sp=$(( sp + 2 )) ;; t|T) sp=$(( sp + 1 )) ;; esac
        oct+="$v"
    done
    printf '%s%s\n' "$sp" "$oct"
}

# _nyia_addon_trusted_owner <path> — 0 when owned by this user and not group/world writable (R8).
_nyia_addon_trusted_owner() {
    # A positive match is required: a vanished path prints nothing and must not read as "trusted".
    [[ -n "$(find "$1" -prune -user "$(id -u)" ! -perm -020 ! -perm -002 -print 2>/dev/null)" ]]
}

# nyia_addon_semver_ok <v> — Semantic Versioning 2.0.0 without lookaround: core, then prerelease, then build.
# A numeric prerelease identifier has no leading zero; a build identifier may (R13).
nyia_addon_semver_ok() {
    local -x LC_ALL=C
    local v="$1" core pre="" build="" id has_pre=0 has_build=0
    core="$v"
    [[ "$core" == *+* ]] && { has_build=1; build="${core#*+}"; core="${core%%+*}"; }
    [[ "$core" == *-* ]] && { has_pre=1; pre="${core#*-}"; core="${core%%-*}"; }
    [[ "$core" =~ ^(0|[1-9][0-9]*)\.(0|[1-9][0-9]*)\.(0|[1-9][0-9]*)$ ]] || return 1
    if (( has_pre )); then
        while IFS= read -r id; do
            [[ "$id" =~ ^(0|[1-9][0-9]*|[0-9]*[A-Za-z-][0-9A-Za-z-]*)$ ]] || return 1
        done < <(printf '%s\n' "${pre//./$'\n'}")
        [[ "$pre" != *..* && "$pre" != .* && "$pre" != *. ]] || return 1
    fi
    if (( has_build )); then
        [[ -n "$build" && "$build" != *..* && "$build" != .* && "$build" != *. ]] || return 1
        while IFS= read -r id; do
            [[ "$id" =~ ^[0-9A-Za-z-]+$ ]] || return 1
        done < <(printf '%s\n' "${build//./$'\n'}")
    fi
    return 0
}

# _nyia_addon_esc <text> — one value fit for the terminal (R2-MF4).
_nyia_addon_esc() { nyia_show_config_text "$1"; }

# _nyia_addon_esc_full <text> — like _nyia_addon_esc but EVERY byte is shown: nyia_show_config_text cuts at
# 512 bytes (RV-2), so the text goes through it in 512-byte pieces. Control characters stay escaped.
_nyia_addon_esc_full() {
    local -x LC_ALL=C
    local s="$1" out="" n="${NYIA_SHOW_TEXT_MAX_BYTES:-512}"
    while [[ -n "$s" ]]; do
        out+="$(nyia_show_config_text "${s:0:n}")"
        s="${s:n}"
    done
    printf '%s' "$out"
}

# --- one pinned walk: enumerate, check, read, digest (R2, R6, R8) -----------------------------------

_NYIA_ADDON_REASON=""     # why the last collect or manifest check refused
_NYIA_ADDON_RECS=""       # the sorted digest records of the last collect
_NYIA_ADDON_DIGEST=""     # sha256 over them

# _nyia_addon_chain_ok <root> <rel> <strict> — every component below <root> is a real directory; strict
# (own tree): also owned by this user and not group/world writable.
_nyia_addon_chain_ok() {
    local root="$1" rel="$2" strict="$3" cur="$1" comp rest="$2"
    nyia_dirs_are_real_under "$root" "$rel" >/dev/null 2>&1 || { _NYIA_ADDON_REASON="a link or not a directory on the way"; return 1; }
    [[ "$strict" == 1 ]] || return 0
    while [[ -n "$rest" ]]; do
        comp="${rest%%/*}"; [[ "$rest" == */* ]] && rest="${rest#*/}" || rest=""
        cur="$cur/$comp"
        _nyia_addon_trusted_owner "$cur" || { _NYIA_ADDON_REASON="a folder on the way is not yours or is group/world writable"; return 1; }
    done
}

# _nyia_addon_entry_ok <rel> — a name inside the add-on: safe characters, at most 2 levels (R2).
_nyia_addon_entry_ok() {
    local rest="$1" comp depth=0
    while [[ -n "$rest" ]]; do
        comp="${rest%%/*}"; [[ "$rest" == */* ]] && rest="${rest#*/}" || rest=""
        depth=$(( depth + 1 ))
        _nyia_addon_name_ok "$comp" || { _NYIA_ADDON_REASON="a file name is not allowed: $(_nyia_addon_esc "$comp")"; return 1; }
    done
    (( depth <= 2 )) || { _NYIA_ADDON_REASON="deeper than 2 levels"; return 1; }
}

# _nyia_addon_record <dest> <rel> <kind> <path> — append the digest record of one entry to _NYIA_ADDON_RECS.
# WHY TAB, not NUL: a variable cannot hold NUL, and every name was checked above (no TAB or newline).
_nyia_addon_record() {
    local dest="$1" rel="$2" kind="$3" path="$4" mode size="0" sha="-"
    mode="$(_nyia_addon_mode "$path")" || { _NYIA_ADDON_REASON="unreadable mode"; return 1; }
    if [[ "$kind" == f ]]; then
        read -r size < <(wc -c < "$dest/$rel") || return 1
        sha="$(nyia_sha256_stdin < "$dest/$rel")" || { _NYIA_ADDON_REASON="no sha256 tool"; return 1; }
    fi
    _NYIA_ADDON_RECS+="$rel"$'\t'"$mode"$'\t'"$size"$'\t'"$sha"$'\n'
}

# _nyia_addon_collect <root> <rel> <dest> <strict> — copy the folder <root>/<rel> into the private <dest>
# in ONE pinned pass (each file through nyia_safe_read_control_under: no link on the way, one hard link,
# capped) and set _NYIA_ADDON_DIGEST. 1 = refused, reason in _NYIA_ADDON_REASON.
_nyia_addon_collect() {
    local root="$1" rel="$2" dest="$3" strict="$4" p path kind mode n=0 total=0 sz
    _NYIA_ADDON_REASON=""; _NYIA_ADDON_RECS=""; _NYIA_ADDON_DIGEST=""
    _nyia_addon_chain_ok "$root" "$rel" "$strict" || return 1
    [[ "$strict" == 1 ]] && ! _nyia_addon_trusted_owner "$root/$rel" \
        && { _NYIA_ADDON_REASON="not yours or group/world writable"; return 1; }
    while IFS= read -r -d '' p; do
        p="${p#./}"
        n=$(( n + 1 ))
        (( n <= _NYIA_ADDON_MAX_ENTRIES )) || { _NYIA_ADDON_REASON="more than $_NYIA_ADDON_MAX_ENTRIES files and folders"; return 1; }
        _nyia_addon_entry_ok "$p" || return 1
        path="$root/$rel/$p"
        if [[ -L "$path" ]]; then _NYIA_ADDON_REASON="a link inside"; return 1
        elif [[ -d "$path" ]]; then kind=d
        elif [[ -f "$path" ]]; then kind=f
        else _NYIA_ADDON_REASON="a special file inside"; return 1
        fi
        if [[ "$strict" == 1 ]] && ! _nyia_addon_trusted_owner "$path"; then
            _NYIA_ADDON_REASON="not yours or group/world writable inside"; return 1
        fi
        if [[ "$kind" == d ]]; then
            mkdir -p -- "$dest/$p" || return 1
        else
            [[ "$p" == */* ]] && mkdir -p -- "$dest/${p%/*}"
            nyia_safe_read_control_under "$root" "$rel/$p" "$_NYIA_ADDON_MAX_FILE" > "$dest/$p" 2>/dev/null \
                || { _NYIA_ADDON_REASON="a file is a link, has a second hard link, is too big or unreadable"; return 1; }
            read -r sz < <(wc -c < "$dest/$p"); total=$(( total + sz ))
            (( total <= _NYIA_ADDON_MAX_TOTAL )) || { _NYIA_ADDON_REASON="over the size cap"; return 1; }
        fi
        _nyia_addon_record "$dest" "$p" "$kind" "$path" || return 1
    done < <(cd -P -- "$root/$rel" 2>/dev/null && find -P . -mindepth 1 -maxdepth 3 -print0)
    [[ -f "$dest/ADDON.md" ]] || { _NYIA_ADDON_REASON="no ADDON.md"; return 1; }
    _NYIA_ADDON_RECS="$(printf '%s' "$_NYIA_ADDON_RECS" | LC_ALL=C sort)"
    # The snapshot gets the source's modes (children before their folder), so what is stored as the approved
    # copy hashes back to the record, and the executable bit is the one that was approved.
    while IFS=$'\t' read -r p mode _; do
        chmod "$mode" "$dest/$p" || { _NYIA_ADDON_REASON="mode could not be kept"; return 1; }
    done < <(printf '%s\n' "$_NYIA_ADDON_RECS" | LC_ALL=C sort -r)
    _NYIA_ADDON_DIGEST="$(printf '%s\n' "$_NYIA_ADDON_RECS" | nyia_sha256_stdin)" || { _NYIA_ADDON_REASON="no sha256 tool"; return 1; }
}

# --- manifest (R13) ------------------------------------------------------------------------------------

_NYIA_AM_NAME=""; _NYIA_AM_VERSION=""; _NYIA_AM_DESC=""; _NYIA_AM_AUTHOR=""; _NYIA_AM_LICENSE=""
_NYIA_AM_ENTRY=""; _NYIA_AM_REQUIRES=""; _NYIA_AM_DOC=""

# _nyia_addon_manifest <dir> <name> — parse <dir>/ADDON.md (a private snapshot) in pure Bash. 1 = invalid.
_nyia_addon_manifest() {
    local dir="$1" name="$2" line k v state=0 seen=" "
    _NYIA_AM_NAME=""; _NYIA_AM_VERSION=""; _NYIA_AM_DESC=""; _NYIA_AM_AUTHOR=""; _NYIA_AM_LICENSE=""
    _NYIA_AM_ENTRY="run"; _NYIA_AM_REQUIRES=""; _NYIA_AM_DOC=""
    while IFS= read -r line || [[ -n "$line" ]]; do
        if (( state == 0 )); then
            [[ "$line" == "---" ]] || { _NYIA_ADDON_REASON="ADDON.md has no front matter"; return 1; }
            state=1; continue
        elif (( state == 1 )); then
            [[ "$line" == "---" ]] && { state=2; continue; }
            [[ -z "$line" ]] && continue
            [[ "$line" =~ ^([a-z]+):[[:space:]]*(.*)$ ]] || { _NYIA_ADDON_REASON="ADDON.md front matter line is not key: value"; return 1; }
            k="${BASH_REMATCH[1]}"; v="${BASH_REMATCH[2]}"; v="${v%"${v##*[![:space:]]}"}"
            [[ "$seen" == *" $k "* ]] && { _NYIA_ADDON_REASON="ADDON.md repeats $k"; return 1; }
            seen+="$k "
            case "$k" in
                name) _NYIA_AM_NAME="$v" ;; version) _NYIA_AM_VERSION="$v" ;; description) _NYIA_AM_DESC="$v" ;;
                author) _NYIA_AM_AUTHOR="$v" ;; license) _NYIA_AM_LICENSE="$v" ;;
                entry) _NYIA_AM_ENTRY="$v" ;; requires) _NYIA_AM_REQUIRES="$v" ;;
            esac
        else
            _NYIA_AM_DOC+="$line"$'\n'
        fi
    done < "$dir/ADDON.md"
    (( state == 2 )) || { _NYIA_ADDON_REASON="ADDON.md front matter is not closed"; return 1; }
    [[ "$_NYIA_AM_NAME" == "$name" ]] || { _NYIA_ADDON_REASON="ADDON.md name is not the folder name"; return 1; }
    nyia_addon_semver_ok "$_NYIA_AM_VERSION" || { _NYIA_ADDON_REASON="version is not Semantic Versioning 2.0.0"; return 1; }
    [[ -n "$_NYIA_AM_DESC" && ${#_NYIA_AM_DESC} -le 200 ]] || { _NYIA_ADDON_REASON="description is missing or over 200 characters"; return 1; }
    _nyia_addon_entry_file "$dir" || return 1
}

# _nyia_addon_entry_file <dir> — the ONE entry rule (scan, approval, run): the manifest entry is a regular
# executable file of the snapshot within the depth limit, never a link; its first line is on the interpreter
# list (R5, R3-S1). Sets _NYIA_AI_NAME to bash, sh or python3.
_nyia_addon_entry_file() {
    local dir="$1" e="$_NYIA_AM_ENTRY" first
    _nyia_addon_entry_ok "$e" || { _NYIA_ADDON_REASON="entry is not a plain file name"; return 1; }
    [[ -f "$dir/$e" && ! -L "$dir/$e" && -x "$dir/$e" ]] || { _NYIA_ADDON_REASON="entry $e is not an executable file"; return 1; }
    # RV-3: what the interpreter reads as text is shown in full, so a NUL byte (which hides it) refuses the add-on.
    _nyia_addon_is_text "$dir/$e" || { _NYIA_ADDON_REASON="entry is not a text file (it holds a NUL byte)"; return 1; }
    local f
    while IFS= read -r f; do
        _nyia_addon_is_text "$dir/${f#./}" || { _NYIA_ADDON_REASON="a script file holds a NUL byte: $(_nyia_addon_esc "${f#./}")"; return 1; }
    done < <(cd "$dir" && find . -type f \( -name '*.sh' -o -name '*.bash' -o -name '*.py' \) | LC_ALL=C sort)
    IFS= read -r first < "$dir/$e" || true
    case "$first" in
        "#!/bin/bash"|"#!/usr/bin/env bash") _NYIA_AI_NAME=bash ;;
        "#!/bin/sh"|"#!/usr/bin/env sh") _NYIA_AI_NAME="sh" ;;
        "#!/usr/bin/python3"|"#!/usr/bin/env python3") _NYIA_AI_NAME=python3 ;;
        *) _NYIA_ADDON_REASON="entry starts with an interpreter line that is not allowed"; return 1 ;;
    esac
}

# --- approval records (R6, R8): <home>/.config/nyiakeeper/addon-trust/<src>-<name>.{record,base/} ------

_nyia_addon_trust_rel() { printf '%s/%s-%s\n' "$_NYIA_ADDON_TRUST_REL" "$1" "$2"; }

# _nyia_addon_recorded <home> <src> <name> — REPLY = the approved digest, 1 when none (or malformed).
_nyia_addon_recorded() {
    local out
    REPLY=""
    out="$(nyia_safe_read_control_under "$1" "$(_nyia_addon_trust_rel "$2" "$3").record" 256 2>/dev/null; printf x)" || return 1
    out="${out%x}"; out="${out%$'\n'}"
    [[ "$out" =~ ^[0-9a-f]{64}$ ]] || return 1
    REPLY="$out"
}

# --- scan (R1-R4) --------------------------------------------------------------------------------------

_NYIA_ADDON_TMP=""
# _nyia_addon_tmp [home] — the working dir of a scan. With <home> (a run: what runs and what is stored) it is a
# private 0700 dir under addon-trust/, made with the no-follow helpers (RV-4); without it (list, show: nothing
# runs) a plain mktemp dir, so a read-only command never creates addon-trust/.
_nyia_addon_tmp() {
    local home="${1:-}" rel
    [[ -n "$_NYIA_ADDON_TMP" && -d "$_NYIA_ADDON_TMP" ]] && return 0
    if [[ -z "$home" ]]; then
        _NYIA_ADDON_TMP="$(mktemp -d)" || return 1
        chmod 700 "$_NYIA_ADDON_TMP"
        return 0
    fi
    rel="$_NYIA_ADDON_TRUST_REL/work.$$.$RANDOM$RANDOM$RANDOM"
    [[ ! -e "$home/$rel" && ! -L "$home/$rel" ]] || return 1
    ( umask 077; nyia_safe_mkdir_under "$home" "$rel" ) || return 1
    nyia_dirs_are_real_under "$home" "$rel" >/dev/null 2>&1 || return 1
    chmod 700 "$home/$rel" || return 1
    _NYIA_ADDON_TMP="$home/$rel"
}
nyia_addon_cleanup() {
    if [[ -n "$_NYIA_ADDON_TMP" && -d "$_NYIA_ADDON_TMP" ]]; then
        chmod -R u+rwx -- "$_NYIA_ADDON_TMP" 2>/dev/null   # a source folder may have been r-x
        rm -rf -- "$_NYIA_ADDON_TMP"
    fi
    _NYIA_ADDON_TMP=""
}

_AD_NAME=(); _AD_SRC=(); _AD_OK=(); _AD_REASON=(); _AD_VER=(); _AD_DIR=(); _AD_DIGEST=(); _AD_STATE=()
# shellcheck disable=SC2034  # INDEX and the _AD_* rows are the scan's outputs, read by addon-commands.sh
_AD_DESC=(); _AD_REQ=(); _AD_SHADOW=(); _AD_ENTRY=(); _AD_INTERP=(); _AD_NOTE=()

# _nyia_addon_push <src> <name> <ok> <reason> — one result row.
_nyia_addon_push() {
    _AD_SRC+=("$1"); _AD_NAME+=("$2"); _AD_OK+=("$3"); _AD_REASON+=("$4"); _AD_VER+=(""); _AD_DIR+=(""); _AD_DIGEST+=("")
    _AD_STATE+=("skipped"); _AD_DESC+=(""); _AD_REQ+=(""); _AD_SHADOW+=(""); _AD_ENTRY+=(""); _AD_INTERP+=(""); _AD_NOTE+=("")
}

# _nyia_addon_load_one <src> <root> <addons_rel> <name> <strict> <home> — scan one folder into a row.
_nyia_addon_load_one() {
    local src="$1" root="$2" arel="$3" name="$4" strict="$5" home="$6" i dest st
    _nyia_addon_push "$src" "$name" 0 ""
    i=$(( ${#_AD_NAME[@]} - 1 ))
    if ! _nyia_addon_name_ok "$name"; then _AD_REASON[i]="the name is not allowed"; return 0; fi
    if [[ -L "$root/$arel/$name" || ! -d "$root/$arel/$name" ]]; then _AD_REASON[i]="not a real folder"; return 0; fi
    dest="$_NYIA_ADDON_TMP/$src-$name"; mkdir -m 700 -- "$dest" || return 1
    if ! _nyia_addon_collect "$root" "$arel/$name" "$dest" "$strict" || ! _nyia_addon_manifest "$dest" "$name"; then
        _AD_REASON[i]="$_NYIA_ADDON_REASON"; return 0
    fi
    _AD_OK[i]=1; _AD_DIR[i]="$dest"; _AD_DIGEST[i]="$_NYIA_ADDON_DIGEST"; _AD_VER[i]="$_NYIA_AM_VERSION"
    _AD_DESC[i]="$_NYIA_AM_DESC"; _AD_REQ[i]="$_NYIA_AM_REQUIRES"; _AD_ENTRY[i]="$_NYIA_AM_ENTRY"; _AD_INTERP[i]="$_NYIA_AI_NAME"
    if _nyia_addon_recorded "$home" "$src" "$name"; then
        [[ "$REPLY" == "$_NYIA_ADDON_DIGEST" ]] && st=approved || st=changed
    else
        st=new
    fi
    _AD_STATE[i]="$st"
}

# _nyia_addon_scan_source <src> <root> <addons_rel> <strict> <home> — every folder of one source.
_nyia_addon_scan_source() {
    local src="$1" root="$2" arel="$3" strict="$4" home="$5" p
    [[ -e "$root/$arel" || -L "$root/$arel" ]] || return 0
    if ! _nyia_addon_chain_ok "$root" "$arel" "$strict"; then
        _nyia_addon_push "$src" "(addons)" 0 "$_NYIA_ADDON_REASON"; return 0
    fi
    while IFS= read -r -d '' p; do
        _nyia_addon_load_one "$src" "$root" "$arel" "${p##*/}" "$strict" "$home" || return 1
    done < <(find -P "$root/$arel" -mindepth 1 -maxdepth 1 -print0 2>/dev/null | LC_ALL=C sort -z)
}

# nyia_addon_scan <enabled:0|1> [run:0|1] — fill the _AD_* rows: own first, then team; own shadows team (R3).
# Read-only. <enabled>=0 shows every valid add-on as `disabled` (R15); `skipped` wins over it (R6-MF4).
nyia_addon_scan() {
    local enabled="${1:-0}" runmode="${2:-0}" home team i j
    _AD_NAME=(); _AD_SRC=(); _AD_OK=(); _AD_REASON=(); _AD_VER=(); _AD_DIR=(); _AD_DIGEST=(); _AD_STATE=()
    _AD_DESC=(); _AD_REQ=(); _AD_SHADOW=(); _AD_ENTRY=(); _AD_INTERP=(); _AD_NOTE=()
    home="$(_nyia_addon_home)" || { echo "Nyia Keeper: cannot find your home directory in the account database" >&2; return 1; }
    if [[ "$runmode" == 1 ]]; then _nyia_addon_tmp "$home" || { echo "Nyia Keeper: cannot make the private working folder under addon-trust/" >&2; return 1; }
    else _nyia_addon_tmp || return 1
    fi
    _nyia_addon_scan_source own "$home" "$_NYIA_ADDON_OWN_REL" 1 "$home" || return 1
    if team="$(_nyia_addon_team_root)"; then
        _nyia_addon_scan_source team "$team" addons 0 "$home" || return 1
    fi
    for (( i = 0; i < ${#_AD_NAME[@]}; i++ )); do
        [[ "${_AD_SRC[i]}" == team ]] || continue
        for (( j = 0; j < ${#_AD_NAME[@]}; j++ )); do
            [[ "${_AD_SRC[j]}" == own && "${_AD_NAME[j]}" == "${_AD_NAME[i]}" ]] && _AD_SHADOW[i]=1
        done
    done
    for (( i = 0; i < ${#_AD_NAME[@]}; i++ )); do
        [[ "${_AD_OK[i]}" == 1 && "$enabled" != 1 ]] && _AD_STATE[i]=disabled
    done
    return 0
}

# nyia_addon_find <name> — INDEX = the row that wins for <name> (own first). 1 = none.
nyia_addon_find() {
    local i
    INDEX=""
    for (( i = 0; i < ${#_AD_NAME[@]}; i++ )); do
        [[ "${_AD_NAME[i]}" == "$1" && "${_AD_SRC[i]}" == own ]] && { INDEX="$i"; return 0; }
    done
    for (( i = 0; i < ${#_AD_NAME[@]}; i++ )); do
        # shellcheck disable=SC2034  # the caller reads INDEX
        [[ "${_AD_NAME[i]}" == "$1" && "${_AD_SRC[i]}" == team ]] && { INDEX="$i"; return 0; }
    done
    return 1
}

# --- the switch (R15) -------------------------------------------------------------------------------

# nyia_addons_enabled [project] — 0 when add-ons are on: the global nyia.conf, or this project's nyia.conf
# after the Plan 388 gate approved it (the resolver applies _project_value_allowed). Never asks.
nyia_addons_enabled() {
    local v
    # No resolver = we cannot tell: the caller (the launcher check) then refuses, never "off".
    declare -f resolve_config_value_raw >/dev/null 2>&1 || { echo "Nyia Keeper: the config resolver is not loaded" >&2; return 2; }
    v="$(resolve_config_value_raw NYIA_ADDONS_ENABLED "" "${1:-}" 2>/dev/null)" || return 1
    case "$v" in
        true) return 0 ;;
        ""|false) return 1 ;;
        *) echo "Nyia Keeper: addons_enabled is '$(nyia_show_config_text "$v")', not true or false: add-ons stay off" >&2; return 1 ;;
    esac
}

# --- approval gate (R6, R14) -----------------------------------------------------------------------

# _nyia_addon_baseline <home> <src> <name> <digest> — REPLY = a private dir with the last approved copy, only
# when it hashes to the approval record (R5-MF4). 1 = none: the candidate is then shown as new, in full.
_nyia_addon_baseline() {
    local home="$1" src="$2" name="$3" d
    REPLY=""
    _nyia_addon_recorded "$home" "$src" "$name" || return 1
    d="$_NYIA_ADDON_TMP/base-$src-$name"; mkdir -m 700 -- "$d" 2>/dev/null || return 1
    _nyia_addon_collect "$home" "$(_nyia_addon_trust_rel "$src" "$name").base" "$d" 0 || return 1
    [[ "$_NYIA_ADDON_DIGEST" == "$REPLY" ]] || return 1
    REPLY="$d"
}

# _nyia_addon_is_text <file> — no NUL byte.
_nyia_addon_is_text() {
    local a b
    read -r a < <(wc -c < "$1"); read -r b < <(tr -d '\000' < "$1" | wc -c)
    [[ "$a" == "$b" ]]
}

# _nyia_addon_show_file <dir> <base or ""> <rel> — one changed file, every line escaped. A non-text file is
# shown by path, size and sha256 only (R1-MF4).
_nyia_addon_show_file() {
    local dir="$1" base="$2" rel="$3" line sz sha
    if ! _nyia_addon_is_text "$dir/$rel"; then
        read -r sz < <(wc -c < "$dir/$rel"); sha="$(nyia_sha256_stdin < "$dir/$rel")"
        printf '  %s (not text: %s bytes, sha256 %s)\n' "$(_nyia_addon_esc "$rel")" "$sz" "$sha" >&2; return 0
    fi
    if [[ -n "$base" && -f "$base/$rel" ]]; then
        cmp -s -- "$base/$rel" "$dir/$rel" && return 0
        printf '  changed: %s\n' "$(_nyia_addon_esc "$rel")" >&2
        while IFS= read -r line; do printf '    %s\n' "$(_nyia_addon_esc_full "$line")" >&2; done \
            < <(diff -u -- "$base/$rel" "$dir/$rel" | tail -n +3)
    else
        printf '  new: %s\n' "$(_nyia_addon_esc "$rel")" >&2
        while IFS= read -r line || [[ -n "$line" ]]; do printf '    + %s\n' "$(_nyia_addon_esc_full "$line")" >&2; done < "$dir/$rel"
    fi
}

# _nyia_addon_show_modes <dir> <base> — one `mode: <path> <old> -> <new>` line per file or folder whose mode
# changed (the digest covers modes, so a chmod alone must not look like "nothing changed").
_nyia_addon_show_modes() {
    local dir="$1" base="$2" f om nm
    while IFS= read -r f; do
        f="${f#./}"
        [[ -e "$dir/$f" || -d "$dir/$f" ]] || continue
        om="$(_nyia_addon_mode "$base/$f")" || continue
        nm="$(_nyia_addon_mode "$dir/$f")" || continue
        [[ "$om" == "$nm" ]] || printf '  mode: %s %s -> %s\n' "$(_nyia_addon_esc "$f")" "$om" "$nm" >&2
    done < <(cd "$base" && find . -mindepth 1 | LC_ALL=C sort)
    while IFS= read -r f; do
        f="${f#./}"
        [[ -d "$base/$f" ]] || printf '  new folder: %s\n' "$(_nyia_addon_esc "$f")" >&2
    done < <(cd "$dir" && find . -mindepth 1 -type d | LC_ALL=C sort)
    while IFS= read -r f; do
        f="${f#./}"
        [[ -d "$dir/$f" ]] || printf '  removed folder: %s\n' "$(_nyia_addon_esc "$f")" >&2
    done < <(cd "$base" && find . -mindepth 1 -type d | LC_ALL=C sort)
}

# _nyia_addon_show_change <i> <base or ""> — version line, a warning when bytes changed under the same
# version (R14), then every file.
_nyia_addon_show_change() {
    local i="$1" base="$2" dir="${_AD_DIR[$1]}" f oldv=""
    if [[ -n "$base" && -f "$base/ADDON.md" ]]; then
        oldv="$(sed -n 's/^version:[[:space:]]*//p' "$base/ADDON.md" | head -n 1)"
        printf '  version: %s -> %s\n' "$(_nyia_addon_esc "$oldv")" "$(_nyia_addon_esc "${_AD_VER[i]}")" >&2
        [[ "$oldv" == "${_AD_VER[i]}" ]] && echo "  WARNING: the bytes changed but the version did not." >&2
        for f in $(cd "$base" && find . -type f | LC_ALL=C sort); do
            [[ -f "$dir/${f#./}" ]] || printf '  removed: %s\n' "$(_nyia_addon_esc "${f#./}")" >&2
        done
        _nyia_addon_show_modes "$dir" "$base"
    else
        printf '  version: %s (no approved copy to compare with: shown in full)\n' "$(_nyia_addon_esc "${_AD_VER[i]}")" >&2
    fi
    while IFS= read -r f; do
        _nyia_addon_show_file "$dir" "$base" "${f#./}"
    done < <(cd "$dir" && find . -type f | LC_ALL=C sort)
}

# _nyia_addon_store <home> <i> — the approved copy first, then the record (a crash leaves a mismatch,
# never an approval). Every write goes through the pinned no-follow writers rooted at the home.
_nyia_addon_store() {
    local home="$1" i="$2" src="${_AD_SRC[$2]}" name="${_AD_NAME[$2]}" rel dir="${_AD_DIR[$2]}" f
    rel="$(_nyia_addon_trust_rel "$src" "$name")"
    (
        umask 077
        nyia_safe_mkdir_under "$home" "$_NYIA_ADDON_TRUST_REL" || exit 1
        nyia_dirs_are_real_under "$home" "$_NYIA_ADDON_TRUST_REL" >/dev/null 2>&1 || exit 1
        chmod -R u+rwx -- "${home:?}/$rel.base" 2>/dev/null
        rm -rf -- "${home:?}/$rel.base" "${home:?}/$rel.record"
        nyia_safe_mkdir_under "$home" "$rel.base" || exit 1
        while IFS= read -r f; do
            f="${f#./}"
            if [[ -d "$dir/$f" ]]; then nyia_safe_mkdir_under "$home" "$rel.base/$f" || exit 1
            else nyia_safe_write_under "$home" "$rel.base/$f" < "$dir/$f" || exit 1
            fi
        done < <(cd "$dir" && find . -mindepth 1 | LC_ALL=C sort)
        # The modes go on last and are the recorded ones, so the copy hashes to the record (R5-MF4).
        while IFS= read -r f; do
            f="${f#./}"
            chmod "$(_nyia_addon_mode "$dir/$f")" "$home/$rel.base/$f" || exit 1
        done < <(cd "$dir" && find . -mindepth 1 | LC_ALL=C sort)
        printf '%s\n' "${_AD_DIGEST[$i]}" | nyia_safe_write_under "$home" "$rel.record" || exit 1
    )
}

# nyia_addon_gate <i> — 0 when row <i> may run: approved bytes, or approved just now at a terminal.
# No terminal, or "no": not run (R6). A terminal is needed only when approval is.
nyia_addon_gate() {
    local i="$1" home src name base=""
    [[ "${_AD_STATE[$i]}" == approved ]] && return 0
    src="${_AD_SRC[$i]}"; name="${_AD_NAME[$i]}"
    if [[ "${NYIA_MESH_PEER:-}" == 1 ]] || ! _nyia_pt_tty; then
        echo "Nyia Keeper: add-on $(_nyia_addon_esc "$name") is ${_AD_STATE[$i]} and needs your approval: run it in a terminal. Not run." >&2
        return 1
    fi
    home="$(_nyia_addon_home)" || return 1
    if _nyia_addon_baseline "$home" "$src" "$name"; then base="$REPLY"; fi
    echo "Nyia Keeper: $src add-on $(_nyia_addon_esc "$name") is ${_AD_STATE[$i]}. It will run on THIS machine with your rights." >&2
    _nyia_addon_show_change "$i" "$base"
    if _nyia_pt_ask "Approve and run $(_nyia_addon_esc "$name") ${_AD_VER[$i]}?" && _nyia_addon_store "$home" "$i"; then
        _AD_STATE[i]=approved; return 0
    fi
    echo "Nyia Keeper: not approved. Not run." >&2
    return 1
}

# --- run (R5) ------------------------------------------------------------------------------------------

# _nyia_addon_project_root — the Nyia project of the cwd: the nearest folder up from it with .nyiakeeper.
_nyia_addon_project_root() {
    local d="${PROJECT_PATH:-$PWD}"
    while [[ -n "$d" && "$d" != / ]]; do
        [[ -d "$d/.nyiakeeper" ]] && { printf '%s\n' "$d"; return 0; }
        d="${d%/*}"
    done
    return 1
}

# _nyia_addon_interp <name> — REPLY = absolute path of the interpreter from the FIXED system PATH.
_nyia_addon_interp() {
    local d
    REPLY=""
    while IFS= read -r d; do
        [[ -x "$d/$1" && ! -d "$d/$1" ]] && { REPLY="$d/$1"; return 0; }
    done < <(printf '%s\n' "${_NYIA_ADDON_SYS_PATH//:/$'\n'}")
    return 1
}

# nyia_addon_run_row <i> [args...] — run the SNAPSHOT of row <i> as a child with a cleared environment.
# Returns the add-on's exit code.
nyia_addon_run_row() {
    local i="$1" interp dir proj members="" r name; shift
    local -a envv opts=()
    dir="${_AD_DIR[$i]}"
    _nyia_addon_interp "${_AD_INTERP[$i]}" || { echo "Nyia Keeper: no ${_AD_INTERP[$i]} in $_NYIA_ADDON_SYS_PATH. Not run." >&2; return 1; }
    interp="$REPLY"
    [[ -x /usr/bin/env ]] || { echo "Nyia Keeper: /usr/bin/env is missing. Not run." >&2; return 1; }
    case "${_AD_INTERP[$i]}" in bash) opts=(--noprofile --norc) ;; python3) opts=(-I) ;; esac
    envv=("HOME=${HOME:-}" "USER=${USER:-}" "LOGNAME=${LOGNAME:-}" "LANG=${LANG:-C}" "PATH=$_NYIA_ADDON_SYS_PATH" "NYIA_ADDON_DIR=$dir")
    [[ -n "${TERM:-}" ]] && envv+=("TERM=$TERM")
    while IFS='=' read -r name r; do
        [[ "$name" == LC_* ]] && envv+=("$name=$r")
    done < <(env)
    if proj="$(_nyia_addon_project_root)"; then
        envv+=("NYIA_PROJECT_ROOT=$proj")
        if nyia_workspace_trusted "$proj" 2>/dev/null && (( ${#_WS_P_REPOS[@]} )); then
            printf -v members '%s\n' "${_WS_P_REPOS[@]}"
            envv+=("NYIA_WORKSPACE_MEMBERS=${members%$'\n'}")
        fi
    fi
    /usr/bin/env -i "${envv[@]}" "$interp" ${opts[@]+"${opts[@]}"} "$dir/${_AD_ENTRY[$i]}" "$@"
}

# --- R9: never reachable from a box (the launcher check) ---------------------------------------------
# WHY: a session that could write addons/ or addon-trust/ could plant what the host later runs. The
# launcher refuses, on RESOLVED paths and on the exact source strings that go into `docker run -v`, any
# bind source equal to, inside, or an ancestor of those two dirs. Active once add-ons are enabled for the
# launch OR addon-trust/ exists (R6-MF1), so disabling the switch does not reopen the door.

# _nyia_addon_overlap <a> <b> — 0 when two canonical paths are equal or one contains the other. Text only: the caller
# resolves each path once (109 mounts took 10 s when every pair was resolved again, Plan 509 R11).
_nyia_addon_overlap() { [[ "$1" == "$2" || "$1" == "${2%/}/"* || "$2" == "${1%/}/"* ]]; }

# _nyia_addon_spec_dest <flag> <spec> — REPLY = the container destination of one bind, for the message.
_nyia_addon_spec_dest() {
    local rest
    if [[ "$1" == -v ]]; then
        rest="${2#*:}"; [[ "$rest" == "$2" ]] && { REPLY="(unknown)"; return; }
        REPLY="${rest%%:*}"
    else
        rest="${2#*destination=}"; [[ "$rest" == "$2" ]] && rest="${2#*target=}"
        REPLY="${rest%%,*}"
    fi
}

# _nyia_addon_bind_rows — one "source<TAB>destination<TAB>mode" row per bind of VOLUME_ARGS and
# NYIA_CFG_MOUNT_ARGS and the spool args (_spool_args of the caller: dynamic scope) = the argv `docker run` receives.
_nyia_addon_bind_rows() {
    # shellcheck disable=SC2154  # _spool_args is a local of the caller (found by shellcheck 0.11, not by 0.9)
    local -a all=(${VOLUME_ARGS[@]+"${VOLUME_ARGS[@]}"} ${NYIA_CFG_MOUNT_ARGS[@]+"${NYIA_CFG_MOUNT_ARGS[@]}"} ${_spool_args[@]+"${_spool_args[@]}"})
    local i flag spec src mode REPLY
    for (( i = 0; i + 1 < ${#all[@]}; i++ )); do
        flag="${all[i]}"; spec="${all[i+1]}"; mode=rw
        case "$flag" in
            -v) src="${spec%%:*}"; [[ "$spec" == *:ro || "$spec" == *:ro,* || "$spec" == *:*:ro* ]] && mode=ro ;;
            --mount) [[ ",$spec," == *",type=bind,"* && "$spec" == *source=* ]] || continue
                     src="${spec#*source=}"; src="${src%%,*}"
                     [[ ",$spec," == *",readonly,"* || ",$spec," == *",ro,"* || ",$spec," == *",ro=true,"* ]] && mode=ro ;;
            *) continue ;;
        esac
        [[ "$src" == /* ]] || continue   # a named volume is no host path: never resolve it against the cwd
        _nyia_addon_spec_dest "$flag" "$spec"
        printf '%s\t%s\t%s\n' "$src" "$REPLY" "$mode"
    done
}

# _nyia_addon_resolve_below <rw_source> <source> — prints the physical path of <source>, which lies below the
# rw bind <rw_source>. 1 = refuse: the leaf or a component below <rw_source> is a link. A file is resolved
# through its parent dir (cd -P + basename), a folder through cd -P; a missing leaf through its parent.
_nyia_addon_resolve_below() {
    local base="${1%/}" src="$2" rest comp cur parent phys
    rest="${src#"$base"/}"; cur="$base"
    while [[ -n "$rest" ]]; do
        comp="${rest%%/*}"; [[ "$rest" == */* ]] && rest="${rest#*/}" || rest=""
        [[ -n "$comp" ]] || continue
        cur="$cur/$comp"
        [[ -L "$cur" ]] && return 1
        [[ -e "$cur" ]] || break
    done
    if [[ -d "$src" ]]; then
        phys="$(nyia_physical_path "$src")" || return 1
    else
        parent="${src%/*}"; [[ -n "$parent" ]] || parent=/
        parent="$(_nyia_canonical_path "$parent")" || return 1
        phys="${parent%/}/${src##*/}"
    fi
    printf '%s\n' "$phys"
}

# nyia_addon_recheck <project> [extra_source]... — 0 to go on; 1 = refuse the launch (fail closed).
nyia_addon_recheck() {
    local project="$1" home row src dest mode p rsrc phys real; shift
    local -a rows=() prot=() rprot=() rw_src=()
    declare -f resolve_config_value_raw >/dev/null 2>&1 \
        || { echo "Nyia Keeper: refusing to launch: the add-on switch cannot be read (config resolver not loaded)" >&2; return 1; }
    home="$(_nyia_addon_home)" || home=""
    if [[ -z "$home" ]]; then
        nyia_addons_enabled "$project" && { echo "Nyia Keeper: refusing to launch: add-ons are enabled but the home directory is unknown" >&2; return 1; }
        return 0
    fi
    [[ -e "$home/$_NYIA_ADDON_TRUST_REL" || -L "$home/$_NYIA_ADDON_TRUST_REL" ]] || nyia_addons_enabled "$project" || return 0
    prot=("$home/$_NYIA_ADDON_OWN_REL" "$home/$_NYIA_ADDON_TRUST_REL")
    for p in "${prot[@]}"; do
        real="$(_nyia_canonical_path "$p")" \
            || { echo "Nyia Keeper: refusing to launch: the add-on folder $p cannot be resolved" >&2; return 1; }
        rprot+=("$real")
    done
    mapfile -t rows < <(_nyia_addon_bind_rows; for p in "$@"; do [[ -n "$p" ]] && printf '%s\t(config)\trw\n' "$p"; done)
    # The writable sources, read from the rows once: with 109 mounts the loop below compares 12,000 pairs.
    for row in "${rows[@]}"; do
        IFS=$'\t' read -r src dest mode <<< "$row"
        if [[ "$mode" == rw ]]; then rw_src+=("$src"); fi
    done
    for row in "${rows[@]}"; do
        IFS=$'\t' read -r src dest mode <<< "$row"
        real="$(_nyia_canonical_path "$src")" || real=/          # not resolvable: refused below, as an ancestor of everything
        for p in "${!prot[@]}"; do
            if _nyia_addon_overlap "$real" "${rprot[p]}"; then
                echo "Nyia Keeper: refusing to launch: the mount source $src (container path $dest) is, contains or lies inside the add-on folder ${prot[p]}. Add-ons must never be reachable from a session." >&2
                return 1
            fi
        done
        # R6-MF2 (decision mf2, option b): a source below another WRITABLE bind could be redirected by a session
        # that swaps a component. Walk it without following links, then resolve it and test the real path.
        for rsrc in ${rw_src[@]+"${rw_src[@]}"}; do
            [[ "$rsrc" != "$src" && "$src" == "${rsrc%/}/"* ]] || continue
            if ! phys="$(_nyia_addon_resolve_below "$rsrc" "$src")"; then
                echo "Nyia Keeper: refusing to launch: the mount source $src (container path $dest) lies below the writable mount $rsrc and a link or an unresolvable component is on the way." >&2
                return 1
            fi
            for p in "${!prot[@]}"; do
                if _nyia_addon_overlap "$phys" "${rprot[p]}"; then
                    echo "Nyia Keeper: refusing to launch: the mount source $src (container path $dest) resolves to $phys, which is, contains or lies inside the add-on folder ${prot[p]}." >&2
                    return 1
                fi
            done
        done
    done
    return 0
}
