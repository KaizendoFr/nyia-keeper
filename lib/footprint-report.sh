#!/bin/bash
# SPDX-License-Identifier: AGPL-3.0-or-later OR Proprietary
# Copyright (c) 2024 Nyia Keeper Contributors
#
# Plan 356 R11/R12 — "am I actually hidden?". Read-only: reports, never edits, never untracks.
# Sourced by lib/footprint-policy.sh (which provides _fp_* helpers and the hide-footprint primitives).
#
# nyia_footprint_report <project> [full]
#   default: problems only, and nothing at all when hide is off (no launch noise)
#   full   : also the mode and where each rule group lives (used by --verbose and the config preview)

# Plan 375: all host git goes through nyia_host_git (a sibling in both layouts).
declare -f nyia_host_git >/dev/null 2>&1 || source "$(dirname "${BASH_SOURCE[0]}")/host-git.sh" 2>/dev/null || true

[[ -n "${NYIA_FOOTPRINT_REPORT_LIB_LOADED:-}" ]] && return 0
NYIA_FOOTPRINT_REPORT_LIB_LOADED=1

# _fpr_list <lines> — first five, comma-separated, with a "+N more" tail.
_fpr_list() {
    local n; n="$(grep -c . <<< "$1")"
    # Names come from the container-writable tree: drop control bytes (terminal escape injection).
    printf '%s' "$(head -5 <<< "$1" | LC_ALL=C tr -d '\000-\011\013-\037\177' | paste -sd, - | sed 's/,/, /g')"
    [[ "$n" -gt 5 ]] && printf ' (+%s more)' "$((n - 5))"
    return 0
}

# _fpr_destinations <project> <mode> — where each rule group lives (full mode only).
_fpr_destinations() {
    local ex; ex="$(nyia_resolve_exclude_file "$1" 2>/dev/null)"
    if [[ "$2" == off ]]; then
        echo "  .nyiakeeper + assistant dirs: $1/.gitignore (tracked; Nyia's block is written once)"
    else
        echo "  .nyiakeeper + assistant dirs: $ex (this clone only)"
    fi
    echo "  generated prompt files (CLAUDE.md, ...): $ex (this clone only)"
    case "$ex" in
        "$(nyia_host_git "$1" rev-parse --path-format=absolute --git-dir 2>/dev/null)"/*) ;;
        *) echo "  note: this is a worktree; $ex is shared with the main checkout and every sibling worktree" ;;
    esac
}

# _fpr_legacy_md <project> — bare prompt lines Nyia wrote before Plan 356, outside any block (R4).
_fpr_legacy_md() {
    local ex content name out=""
    _fp_exclude_target "$1" 2>/dev/null || return 0     # never read another repo's file (redirects)
    ex="$_FP_XROOT/$_FP_XREL"
    content="$(_fp_read "$ex" 2>/dev/null)" || return 0
    for name in "${NYIA_PROMPT_FILENAMES[@]}"; do
        grep -qxF -- "$name" <<< "$content" && out+="$name"$'\n'
    done
    [[ -n "$out" ]] && echo "  unmarked legacy line(s) in $ex: $(_fpr_list "$out") - left as is (each hides that name at ANY depth in the repo; delete by hand if unwanted)"
    return 0
}

# nyia_warn_legacy_md_lines <project> — Plan 392 step 13: at every launch (any mode), ONE warning while
# bare pre-356 prompt lines are in the exclude file (they hide a user's CLAUDE.md at any depth). Report only.
nyia_warn_legacy_md_lines() {
    local out
    out="$(_fpr_legacy_md "$1")"
    [[ -n "$out" ]] && _fp_warn "${out#  }"
    return 0
}

# _fpr_team_evidence <project> — content that exists to be shared (R12): tracked team paths, or real
# files in shared/ beyond the README placeholders Nyia creates itself.
_fpr_team_evidence() {
    local p="$1" ev
    ev="$(nyia_host_git "$p" ls-files -- .nyiakeeper/shared .nyiakeeper/exclusions.conf .nyiakeeper/workspace.conf \
          .nyiakeeper/whatsup/entries 2>/dev/null)"
    if [[ -d "$p/.nyiakeeper/shared" && ! -L "$p/.nyiakeeper/shared" ]]; then
        ev+=$'\n'"$(find "$p/.nyiakeeper/shared" -type f ! -name README.md 2>/dev/null | sed "s#^$p/##" | LC_ALL=C sort)"
    fi
    ev="$(grep . <<< "$ev" | LC_ALL=C sort -u)"
    [[ -n "$ev" ]] && echo "  team sharing content exists: $(_fpr_list "$ev"). Under hide it stays out of git for you, so teammates do not receive new changes to it."
    return 0
}

nyia_footprint_report() {
    local p="$1" full="${2:-}" mode tracked
    _fp_in_worktree "$p" || return 0
    mode="$(nyia_hide_mode "$p" quiet)"
    [[ "$mode" == off && "$full" != full ]] && return 0
    [[ "$full" == full ]] && { echo "hide_footprint: $mode"; _fpr_destinations "$p" "$mode"; }
    if [[ "$mode" == local ]] && nyia_gitignore_block_present "$p"; then
        echo "  $p/.gitignore still carries Nyia rules - they outrank info/exclude, so hiding is not effective yet"
    fi
    tracked="$(nyia_tracked_footprint "$p")"
    if [[ -n "$tracked" ]]; then
        echo "  still tracked (an ignore rule cannot hide a tracked file): $(_fpr_list "$tracked")"
        echo "    untracking is your call, e.g. git rm --cached <path> (Nyia never does it)"
    fi
    _fpr_legacy_md "$p"
    [[ "$mode" == local ]] && _fpr_team_evidence "$p"
    return 0
}
