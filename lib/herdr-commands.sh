#!/usr/bin/env bash
# SPDX-License-Identifier: AGPL-3.0-or-later OR Proprietary
# Copyright (c) 2024 Nyia Keeper Contributors
#
# `nyia herdr setup|help` (Plan 519): add the installed nyia-* launchers to the `+` menu of the Herdr app,
# in the user's own programs.json. Host only, run by the user only: no installer, update or launch calls it.
# The file belongs to the user and to Herdr, so the command only ADDS missing nyia-* entries, asks first,
# keeps a copy, and prints the entries to paste whenever it cannot prove that a rewrite loses nothing.
# Sourced by BOTH dispatchers (bin/nyia and the generated runtime nyia).

_NYIA_HDC_DIR="$(dirname "${BASH_SOURCE[0]}")"
for _hd_lib in exclusions-cache-utils.sh:nyia_rename_nofollow herdr-compat.sh:nyia_herdr_app_dir; do
    declare -f "${_hd_lib#*:}" >/dev/null 2>&1 && continue
    [[ -f "$_NYIA_HDC_DIR/${_hd_lib%%:*}" ]] && source "$_NYIA_HDC_DIR/${_hd_lib%%:*}"
done
unset _hd_lib

herdr_help() {
    cat <<'HELP'
Nyia Keeper in the Herdr app (https://herdr.dev)

Usage:
  nyia herdr setup    Add your installed assistants to the + menu of the Herdr app
  nyia herdr help     This help

setup shows the new entries and asks before it writes. It only adds missing nyia-* entries to
~/.config/herdr-app/programs.json: an entry that exists stays as it is, and a copy of the old
file is kept beside it. To renew an entry, delete it from that file and run setup again.
See docs/HERDR.md.
HELP
}

_nyia_hd_err() { echo "Nyia Keeper: $1" >&2; }
_nyia_hd_tty() { [[ -t 0 && -t 2 ]]; }   # a seam: tests answer through a pipe

# _nyia_hd_entries — R1g: {"nyia-claude": {...}, ...} for the launchers found in PATH. Herdr ships no icon
# for vibe, so that entry has none and Herdr draws its own. The OpenCode icon is one colour (tint).
_nyia_hd_entries() {
    local name found=()
    for name in nyia-claude nyia-codex nyia-opencode nyia-opencodev2 nyia-vibe; do
        type -P "$name" >/dev/null 2>&1 && found+=("$name")
    done
    jq -n '
        def entry($n; $icon; $tint):
            {name: $n} + (if $icon then {icon: "icons/\($icon).svg"} else {} end)
            + {run: [], tint: $tint, tile: "#14532d", color: "#ffffff"};
        {"nyia-claude": entry("Nyia Claude"; "claude"; false),
         "nyia-codex": entry("Nyia Codex"; "codex"; false),
         "nyia-opencode": entry("Nyia OpenCode"; "opencode"; true),
         "nyia-opencodev2": entry("Nyia OpenCode V2"; "opencode"; true),
         "nyia-vibe": entry("Nyia Vibe"; null; false)} as $all
        | reduce $ARGS.positional[] as $k ({}; .[$k] = ($all[$k] | .run = [$k]))' \
        --args ${found[@]+"${found[@]}"}
}

# _nyia_hd_shape <file> — R1d: "ok", or why the file is not a table that can be extended. `jq` reads several
# values in a row, so the count is checked.
_nyia_hd_shape() {
    local out
    out="$(jq -rs 'if length != 1 or (.[0] | type) != "object" then "it does not hold one JSON object"
        elif (.[0] | has("programs")) and (.[0].programs | type) != "object" then "its \"programs\" is not an object"
        else "ok" end' "$1" 2>/dev/null)" || out="it is not valid JSON"
    printf '%s\n' "$out"
}

# _nyia_hd_lossless <file> — 0 when `jq` gives back what the file says. The text without the white space
# outside strings must equal the compact output of jq: a duplicate key, a rewritten number or an escape that
# jq writes in another way makes them differ. Any number is refused too: Herdr's format has none, and some
# jq versions round large ones. No GNU sed (-z) means a difference, so the paste-only answer.
_nyia_hd_lossless() {
    jq -e '[.. | numbers] | length == 0' "$1" >/dev/null 2>&1 || return 1
    cmp -s -- <(LC_ALL=C sed -zE 's/("([^"\\]|\\.)*")|[ \t\r\n]+/\1/g' "$1" 2>/dev/null) \
              <(jq -c . "$1" 2>/dev/null | tr -d '\n')
}

_nyia_hd_paste() {   # <file as shown> <why> <entries>
    _nyia_hd_err "$1 is not changed: $2. Paste these entries into its \"programs\" yourself:"
    jq '{programs: .}' <<< "$3"
    return 1
}

# _nyia_hd_write <file> <snapshot or empty> <new text> — R1e, in a subshell so the trap removes the
# temporary file on every way out. The old file is replaced only when it is still the one that was read.
_nyia_hd_write() (
    f="$1" snap="$2" tmp=""
    trap '[[ -z "$tmp" ]] || rm -f -- "$tmp"' EXIT
    trap 'exit 1' INT TERM HUP
    tmp="$(mktemp "$f.nyia-XXXXXX")" || exit 1
    if [[ -n "$snap" ]]; then
        bak="$f.nyia-$(date -u +%Y%m%dT%H%M%SZ).bak"
        ( set -C; umask 077; : > "$bak" ) 2>/dev/null && cp -p -- "$f" "$bak" && cmp -s -- "$snap" "$bak" \
            || { _nyia_hd_err "no copy of the old file could be made, nothing is written"; exit 1; }
        cp -p -- "$f" "$tmp" || exit 1   # for the mode; the bytes come next
    fi
    printf '%s\n' "$3" > "$tmp" || exit 1
    if [[ -n "$snap" ]]; then [[ -f "$f" && ! -L "$f" ]] && cmp -s -- "$snap" "$f"; else [[ ! -e "$f" && ! -L "$f" ]]; fi \
        || { _nyia_hd_err "the file changed in the meantime, nothing is written: run the command again"; exit 1; }
    if [[ -n "$snap" ]]; then
        nyia_rename_nofollow "$tmp" "$f" || exit 1
        tmp=""
    else
        ln -- "$tmp" "$f" 2>/dev/null || exit 1   # a new name: fails when Herdr made the file just now
    fi
    [[ -z "$snap" ]] || echo "The old file is kept as $(nyia_show_config_text "$bak")"
)

# _nyia_hd_confirm <file as shown> <entries> — R1a: shown first, then asked; no terminal means no.
_nyia_hd_confirm() {
    local REPLY=""
    echo "New entries for $1:"
    jq . <<< "$2"
    _nyia_hd_tty || { _nyia_hd_err "nothing is written: run this in a terminal, it asks first"; return 1; }
    read -r -p "Add them? [y/N] " REPLY || true
    [[ "$REPLY" == [yY] || "$REPLY" == [yY][eE][sS] ]] || { echo "Nothing is written."; return 1; }
}

# _nyia_hd_merge <programs.json> <its name as shown> <entries> <snapshot path> — the snapshot is what every
# check reads, so a file edited during the question is noticed by _nyia_hd_write.
_nyia_hd_merge() {
    local f="$1" shown="$2" ours="$3" snap="$4" fresh="" why new text
    if [[ -L "$f" || ( -e "$f" && ! -f "$f" ) ]]; then
        _nyia_hd_paste "$shown" "it is a link or not a plain file" "$ours"; return 1
    elif [[ -e "$f" ]]; then
        cat -- "$f" > "$snap" 2>/dev/null || { _nyia_hd_err "cannot read $shown"; return 1; }
        why="$(_nyia_hd_shape "$snap")"
        [[ "$why" == ok ]] || { _nyia_hd_err "$shown is not changed: $why. Fix the file, then run the command again."; return 1; }
        _nyia_hd_lossless "$snap" \
            || { _nyia_hd_paste "$shown" "it holds a number, a key twice or another form that a rewrite would not keep" "$ours"; return 1; }
    else
        echo '{}' > "$snap"; fresh=1
    fi
    # The user's file is always read as a file: as an argument it could pass the system's size limit.
    new="$(jq --argjson ours "$ours" '(.programs // {}) as $have | $ours | with_entries(select(.key as $k | $have | has($k) | not))' "$snap")" \
        || { _nyia_hd_err "$shown is not changed: the entries could not be added"; return 1; }
    [[ "$new" != "{}" ]] || { echo "Nothing to add: $shown has an entry for each installed assistant."; return 0; }
    _nyia_hd_confirm "$shown" "$new" || return 1
    text="$(jq --argjson new "$new" '.programs = (.programs // {}) + $new' "$snap")" && [[ -n "$text" ]] \
        || { _nyia_hd_err "$shown is not changed: the entries could not be added"; return 1; }
    [[ -z "$fresh" ]] || snap=""
    _nyia_hd_write "$f" "$snap" "$text" || { _nyia_hd_err "$shown is not changed"; return 1; }
    echo "Added. The Herdr app shows the entries in its + menu within a minute."
}

_nyia_hd_setup() {
    local dir ours
    [[ $# -eq 0 ]] || { _nyia_hd_err "setup takes no argument (see nyia herdr --help)"; return 2; }
    command -v jq >/dev/null 2>&1 || { _nyia_hd_err "nyia herdr setup needs jq: install it and run the command again"; return 1; }
    dir="$(nyia_herdr_app_dir)"
    [[ -d "$dir" ]] || { _nyia_hd_err "Herdr app not found: no folder $(nyia_show_config_text "$dir"). Start the app once, then run this again."; return 1; }
    ours="$(_nyia_hd_entries)" && [[ -n "$ours" ]] || { _nyia_hd_err "the entries could not be built"; return 1; }
    [[ "$ours" != "{}" ]] || { _nyia_hd_err "no nyia-* launcher found in your PATH"; return 1; }
    (   # a subshell: its trap removes the copy of the user's file, also after Ctrl-C at the question
        hold="$(mktemp)" || exit 1
        trap 'rm -f -- "$hold"' EXIT
        trap 'exit 130' INT TERM HUP
        _nyia_hd_merge "$dir/programs.json" "$(nyia_show_config_text "$dir/programs.json")" "$ours" "$hold"
    )
}

handle_herdr_command() {
    local sub="${1:-help}"
    [[ $# -gt 0 ]] && shift
    case "$sub" in
        setup) _nyia_hd_setup "$@" ;;
        help|--help|-h) herdr_help ;;
        *) _nyia_hd_err "unknown herdr command: $(nyia_show_config_text "$sub") (see nyia herdr --help)"; return 2 ;;
    esac
}
