#!/bin/bash
# SPDX-License-Identifier: AGPL-3.0-or-later OR Proprietary
# Copyright (c) 2024 Nyia Keeper Contributors
#
# Plan 356 — where Nyia's ignore rules live, per hide_footprint mode.
#
#   off (default) -> ONE marked block in the project's tracked .gitignore, written once (R4d): a line the
#                    user deletes stays deleted. The generated prompt rule (CLAUDE.md, ...) stays per
#                    clone in .git/info/exclude, anchored to the project (D-20261002-NOIMPOSE).
#   local         -> everything in a marked block in .git/info/exclude, TRANSLATED to the project's
#                    position in the repo; Nyia's rules are removed from .gitignore, with an
#                    announcement, because .gitignore outranks info/exclude (R4b).
#   global        -> not implemented yet; behaves as local and says so (D-20261029 OWNER-2).
#
# Every write goes through the Plan 373 no-follow writers into a temp file, then an atomic rename:
# the project is container-writable, so .gitignore or .git/info may be a planted link.

# Plan 375: all host git goes through nyia_host_git (a sibling in both layouts).
declare -f nyia_host_git >/dev/null 2>&1 || source "$(dirname "${BASH_SOURCE[0]}")/host-git.sh" 2>/dev/null || true

[[ -n "${NYIA_FOOTPRINT_POLICY_LIB_LOADED:-}" ]] && return 0
NYIA_FOOTPRINT_POLICY_LIB_LOADED=1

_nyia_fp_dir="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
# shellcheck source=lib/hide-footprint.sh
source "$_nyia_fp_dir/hide-footprint.sh"
if ! declare -f nyia_safe_write_under >/dev/null 2>&1 && [[ -f "$_nyia_fp_dir/exclusions-cache-utils.sh" ]]; then
    # shellcheck source=lib/exclusions-cache-utils.sh
    source "$_nyia_fp_dir/exclusions-cache-utils.sh"
fi

_fp_say()  { if declare -f print_info >/dev/null 2>&1; then print_info "$*"; else echo "Nyia Keeper: $*"; fi; }
_fp_verbose() { if declare -f print_verbose >/dev/null 2>&1; then print_verbose "$*"; fi; return 0; }
_fp_warn() { if declare -f print_warning >/dev/null 2>&1; then print_warning "$*"; else echo "Nyia Keeper: $*" >&2; fi; }

# nyia_footprint_gitignore_entries — the default .gitignore rules, one per line. Must stay identical to
# ensure_nyia_gitignore's array in bin/common-functions.sh (the fallback when this lib is missing);
# a test compares the two.
nyia_footprint_gitignore_entries() {
    printf '%s\n' "/.nyiakeeper/*" "!/.nyiakeeper/shared/" "!/.nyiakeeper/exclusions.conf" \
        "!/.nyiakeeper/workspace.conf" "!/.nyiakeeper/whatsup/" "/.nyiakeeper/whatsup/.seen.json" \
        ".claude/" ".codex/" ".opencode/" ".vibe/"
}

# The load-bearing denies only (R4c): the re-includes exist solely for team sharing, which hide turns
# off, and the .seen.json re-ignore is already covered by the deny-all.
_fp_hide_denies() {
    nyia_footprint_gitignore_entries | awk '/^!/ { next } /^\/\.nyiakeeper\// && $0 != "/.nyiakeeper/*" { next } { print }'
}

# _fp_is_md_name <name> / _fp_has_cntrl <s> — byte-wise (LC_ALL=C) checks: under a UTF-8 collating
# locale [A-Za-z] also matches accented letters. "local" keeps LC_ALL from leaking to the caller.
_fp_is_md_name() { local -x LC_ALL=C; [[ "$1" =~ ^[A-Za-z0-9_-]+\.md$ ]]; }
_fp_has_cntrl()  { local -x LC_ALL=C; [[ "$1" =~ [[:cntrl:]] ]]; }

# nyia_warn_global_hide_footprint — Plan 452 R10: hide_footprint is per project only; say once per process
# that a value in the GLOBAL config is ignored. Call it from the main shell (a $(...) subshell would lose
# the guard variable); nyia_hide_mode itself never warns about it.
nyia_warn_global_hide_footprint() {
    [[ "${_NYIA_FP_GLOBAL_WARNED:-}" == 1 ]] && return 0
    if ! declare -f nyia_global_hide_footprint_value >/dev/null 2>&1 && [[ -f "$_nyia_fp_dir/command-policy.sh" ]]; then
        # shellcheck source=lib/command-policy.sh
        source "$_nyia_fp_dir/command-policy.sh" 2>/dev/null || true
    fi
    declare -f nyia_global_hide_footprint_value >/dev/null 2>&1 || return 0
    [[ -n "$(nyia_global_hide_footprint_value)" ]] || return 0
    _NYIA_FP_GLOBAL_WARNED=1
    _fp_warn "hide_footprint in the global config is ignored: it is per project. Set it with: nyia config project hide_footprint=<off|local>"
}

# nyia_hide_mode <project> [quiet] — off | local. --hide (NYIA_HIDE_FOOTPRINT_CLI) wins over config.
nyia_hide_mode() {
    local project="$1" m="${NYIA_HIDE_FOOTPRINT_CLI:-}"
    if [[ -z "$m" ]]; then
        if ! declare -f resolve_config_value_raw >/dev/null 2>&1 && [[ -f "$_nyia_fp_dir/command-policy.sh" ]]; then
            # shellcheck source=lib/command-policy.sh
            source "$_nyia_fp_dir/command-policy.sh" 2>/dev/null || true
        fi
        if declare -f resolve_config_value_raw >/dev/null 2>&1; then
            m="$(resolve_config_value_raw "NYIA_HIDE_FOOTPRINT" "" "$project" 2>/dev/null)"
        fi
    fi
    case "$m" in
        local) echo local ;;
        global) [[ "${2:-}" == quiet ]] || \
                    _fp_warn "hide_footprint=global is not implemented yet; using local (.git/info/exclude of this clone)"
                echo local ;;
        *) echo off ;;
    esac
}

# _fp_in_worktree <path> — 0 inside a work tree (a bare repo prints "false" with exit 0: test the value).
_fp_in_worktree() {
    [[ -d "${1:-}" ]] || return 1
    [[ "$(nyia_host_git "$1" rev-parse --is-inside-work-tree 2>/dev/null)" == "true" ]]
}

# _fp_read <file> — content of a regular file, nothing when absent, failure for a link or non-file.
_fp_read() {
    [[ ! -e "$1" && ! -L "$1" ]] && return 0
    nyia_safe_read_file "$1"
}

# _fp_write_atomic <root> <rel> <src> — no-follow write of <src> to a temp beside <root>/<rel>, then
# rename(2) over it. Refuses a link or non-file at the target (rename would replace a link silently).
_fp_write_atomic() {
    local root="$1" rel="$2" src="$3" dir="" tmp t
    if [[ -L "$root/$rel" ]] || { [[ -e "$root/$rel" ]] && [[ ! -f "$root/$rel" ]]; }; then
        _fp_warn "refusing to write $root/$rel: it is a symlink or not a regular file"
        return 1
    fi
    [[ "$rel" == */* ]] && dir="${rel%/*}/"
    # A fresh O_EXCL temp (mktemp), never a predictable name: the safe writer truncates an EXISTING
    # regular file in place, so a planted hard link at a guessable name would be written through.
    # The parent chain is checked first so mktemp itself never creates a file through a link.
    if [[ -n "$dir" ]] && ! nyia_dirs_are_real_under "$root" "${dir%/}"; then
        _fp_warn "refusing to write $root/$rel: a parent is a symlink or not a directory"; return 1
    fi
    t="$(mktemp "$root/${dir}.${rel##*/}.nyia-tmp.XXXXXXXX")" || return 1
    tmp="${t#"$root/"}"
    if ! nyia_safe_write_under "$root" "$tmp" < "$src"; then
        rm -f -- "${root:?}/$tmp"; return 1
    fi
    nyia_rename_nofollow "$root/$tmp" "$root/$rel" || { rm -f -- "${root:?}/$tmp"; return 1; }
}

# _fp_content_to <file> <content> — write content (plus the newline $() stripped) to a temp file;
# _fp_emit <content> does the same to stdout, for the stdin-driven block helpers.
_fp_content_to() {
    if [[ -n "$2" ]]; then printf '%s\n' "$2" > "$1"; else : > "$1"; fi
}
_fp_emit() { [[ -n "$1" ]] && printf '%s\n' "$1"; return 0; }

# _fp_prefix <project> — repo-relative prefix, glob-escaped; refuses control characters (a newline in
# a directory name would otherwise inject a rule into the exclude file).
_fp_prefix() {
    local p
    p="$(nyia_project_prefix "$1")" || return 1
    if _fp_has_cntrl "$p"; then
        _fp_warn "not hiding: the project path holds a control character"; return 1
    fi
    printf '%s' "$p" | LC_ALL=C sed -e 's/[][\\*?]/\\&/g'
}

# _fp_exclude_markers <prefix> — sets _FP_B/_FP_E, keyed per project so two projects in one repo (or
# sibling worktrees sharing one exclude file) never overwrite each other's block.
_fp_exclude_markers() {
    _FP_B="# >>> nyia-keeper footprint: /${1} >>>"
    _FP_E="# <<< nyia-keeper footprint: /${1} <<<"
}

# _fp_exclude_target <project> — sets _FP_XROOT/_FP_XREL so <root>/<rel> is the exclude file.
# Every answer git gives about WHERE the git dir is can be redirected from inside the container (a
# gitfile, a linked .git, a planted commondir, core.worktree), so the root is anchored to the
# project's own tree: the nearest .git above the project must be a real directory of the work tree's
# top, with no redirection, and git must agree. A linked worktree or a submodule (a gitfile) is
# indistinguishable from a planted one and is skipped (Plan 375 OWNER-3 default; dev skipped it too).
_fp_exclude_target() {
    local proj top d common ex out
    local -a ans
    proj="$(nyia_physical_path "$1")" || return 1
    # Plan 516: the four questions in ONE git call, because each call re-checks the repo's config first.
    # Git's status is tested before the split, and a path with a line break gives more than four lines: refused.
    # --git-path canonicalizes THROUGH a planted .git/info link; --git-common-dir does not (compared below).
    out="$(nyia_host_git "$proj" rev-parse --is-inside-work-tree --show-toplevel \
        --path-format=absolute --git-common-dir --git-path info/exclude 2>/dev/null)" || return 1
    mapfile -t ans <<< "$out"
    [[ "${#ans[@]}" -eq 4 && "${ans[0]}" == true ]] || return 1
    common="${ans[2]}"; ex="${ans[3]}"
    top="$(nyia_physical_path "${ans[1]}")" || return 1
    [[ "$proj" == "$top" || "$proj" == "$top"/* ]] || return 1
    d="$proj"
    while [[ "$d" != "$top" && ! -e "$d/.git" && ! -L "$d/.git" ]]; do d="${d%/*}"; done
    [[ "$d" == "$top" ]] || return 1
    [[ -d "$top/.git" && ! -L "$top/.git" ]] || return 1
    # Plan 425: the launch leaves the placeholder in every repo it binds; anything else redirects.
    [[ ! -e "$top/.git/commondir" && ! -L "$top/.git/commondir" ]] \
        || _nyia_hg_is_placeholder "$(_nyia_hg_read_value "$top/.git" commondir 2>/dev/null)" || return 1
    [[ "$(nyia_physical_path "$common")" == "$top/.git" ]] || return 1
    [[ "$ex" == "$common/info/exclude" ]] || return 1
    _FP_XROOT="$top"; _FP_XREL=".git/info/exclude"
}

# _fp_md_names_in <body> <prefix> — the prompt filenames an exclude block body already carries.
_fp_md_names_in() {
    local line name
    while IFS= read -r line; do
        if [[ -n "$2" ]]; then name="${line#"/$2/"}"; else name="${line#/}"; fi
        [[ "$name" != "$line" ]] && _fp_is_md_name "$name" && printf '%s\n' "$name"
    done <<< "$1"
    return 0
}

# _fp_exclude_body <mode> <prefix> <md names...> — the block body Nyia wants (sorted, stable).
_fp_exclude_body() {
    local mode="$1" prefix="$2" r; shift 2
    if [[ "$mode" == local ]]; then
        while IFS= read -r r; do nyia_translate_rule "$r" "$prefix"; done < <(_fp_hide_denies)
    fi
    for r in $(printf '%s\n' "$@" | LC_ALL=C sort -u); do nyia_translate_rule "/$r" "$prefix"; done
}

# nyia_sync_exclude_block <project> <mode> [md] — make the project's info/exclude block match the
# mode (+ every prompt file seen); rewrite only when it differs; drop it when empty. 1 = refused.
nyia_sync_exclude_block() {
    local project="$1" mode="$2" md="${3:-}" prefix content state body names new tmp rc=0
    prefix="$(_fp_prefix "$project")" || return 1
    if ! _fp_exclude_target "$project"; then
        local why="hide_footprint: $project: .git is a link, a gitfile (linked worktree, submodule) or redirected; not writing its exclude file"
        if [[ "$mode" == local ]]; then _fp_warn "$why"; else _fp_verbose "$why"; fi
        return 1
    fi
    _fp_exclude_markers "$prefix"
    content="$(_fp_read "$_FP_XROOT/$_FP_XREL")" || { _fp_warn "refusing to read $_FP_XROOT/$_FP_XREL"; return 1; }
    state="$(_fp_emit "$content" | nyia_block_state "$_FP_B" "$_FP_E")"
    [[ "$state" == malformed ]] && { _fp_warn "malformed Nyia block in $_FP_XROOT/$_FP_XREL; not editing it"; return 1; }
    names="$(_fp_md_names_in "$(_fp_emit "$content" | nyia_block_body "$_FP_B" "$_FP_E")" "$prefix")"
    # shellcheck disable=SC2086  # names are validated [A-Za-z0-9_-]+.md, word splitting is the intent
    body="$(_fp_exclude_body "$mode" "$prefix" $names $md)"
    tmp="$(mktemp)" || return 1
    if [[ -z "$body" ]]; then
        [[ "$state" == ok ]] || { rm -f "$tmp"; return 0; }
        new="$(_fp_emit "$content" | nyia_block_remove "$_FP_B" "$_FP_E")"
    else
        _fp_content_to "$tmp" "$body"
        new="$(_fp_emit "$content" | nyia_block_put "$_FP_B" "$_FP_E" "$tmp")"
    fi
    if [[ "$new" != "$content" ]]; then
        _fp_content_to "$tmp" "$new"
        nyia_safe_mkdir_under "$_FP_XROOT" "${_FP_XREL%/exclude}" && _fp_write_atomic "$_FP_XROOT" "$_FP_XREL" "$tmp" || rc=1
    fi
    rm -f "$tmp"; return "$rc"
}

# nyia_apply_md_exclusion <project> <prompt filename> — the prompt rule, in every mode, with no
# question asked (R7b: the old [Y/n] prompt returned on every launch after a "n").
nyia_apply_md_exclusion() {
    local project="$1" md="$2"
    if ! _fp_is_md_name "$md"; then
        _fp_warn "refusing an invalid prompt filename"; return 2
    fi
    _fp_in_worktree "$project" || return 0
    nyia_sync_exclude_block "$project" "$(nyia_hide_mode "$project" quiet)" "$md"
}

# _fp_prompt_cli <NAME.md> — the CLI dir an older Nyia linked that name from (GEMINI.md: dropped CLI).
_fp_prompt_cli() {
    case "$1" in
        CLAUDE.md) echo claude ;; AGENTS.md) echo codex ;; OPENCODE.md) echo opencode ;; VIBE.md) echo vibe ;;
        *) local n="${1%.md}"; echo "${n,,}" ;;
    esac
}

# _fp_root_link_is_nyias <project> <NAME.md> — lstat + readlink only (never followed, never read): the
# root path is EXACTLY an older Nyia's link, .nyiakeeper/<cli>/<NAME> or .nyarlathotia/<cli>/<NAME>.
_fp_root_link_is_nyias() {
    local path="$1/$2" cli t
    [[ -L "$path" ]] || return 1
    cli="$(_fp_prompt_cli "$2")"
    t="$(readlink -- "$path")" || return 1
    [[ "$t" == ".nyiakeeper/$cli/$2" || "$t" == ".nyarlathotia/$cli/$2" ]]
}

# _fp_prune_md_body <body> <project> <prefix> — the block body minus every prompt-name line whose root
# path is no longer an exact Nyia link. Every other line (the local denies) is kept as is.
_fp_prune_md_body() {
    local line name out=""
    while IFS= read -r line; do
        name="$(_fp_md_names_in "$line" "$3")"
        [[ -n "$name" ]] && ! _fp_root_link_is_nyias "$2" "$name" && continue
        out+="$line"$'\n'
    done <<< "$1"
    printf '%s' "${out%$'\n'}"
}

# nyia_prune_md_exclusion <project> — Plan 392 R5d: drop a prompt name from this project's exclude block
# once its root path is no longer an exact Nyia link (until then the rule keeps a leftover link out of
# `git add -A`; the container removes the link during a session). Only md lines change, in any mode:
# local denies stay, a block left empty is removed, lines outside it are untouched, a malformed block
# or a redirected .git is never edited. Never adds a name (R2).
nyia_prune_md_exclusion() {
    local project="$1" prefix content body new tmp rc=0
    _fp_in_worktree "$project" || return 0
    prefix="$(_fp_prefix "$project" 2>/dev/null)" && _fp_exclude_target "$project" || return 0
    _fp_exclude_markers "$prefix"
    content="$(_fp_read "$_FP_XROOT/$_FP_XREL")" || return 0
    [[ "$(_fp_emit "$content" | nyia_block_state "$_FP_B" "$_FP_E")" == ok ]] || return 0
    body="$(_fp_emit "$content" | nyia_block_body "$_FP_B" "$_FP_E")"
    new="$(_fp_prune_md_body "$body" "$project" "$prefix")"
    [[ "$new" == "$body" ]] && return 0
    tmp="$(mktemp)" || return 1
    if [[ -z "$new" ]]; then
        new="$(_fp_emit "$content" | nyia_block_remove "$_FP_B" "$_FP_E")"
    else
        _fp_content_to "$tmp" "$new"
        new="$(_fp_emit "$content" | nyia_block_put "$_FP_B" "$_FP_E" "$tmp")"
    fi
    _fp_content_to "$tmp" "$new"
    _fp_write_atomic "$_FP_XROOT" "$_FP_XREL" "$tmp" || rc=1
    rm -f "$tmp"; return "$rc"
}

# _fp_decided_by <project> <gitignore|exclude> — does that file decide the credential probe?
_fp_decided_by() {
    local out
    out="$(nyia_host_git "$1" check-ignore -v -- .nyiakeeper/private/.nyia-hide-probe 2>/dev/null)" || return 1
    out="${out%%:*}"
    case "$2" in
        exclude) [[ "$out" == *info/exclude ]] ;;
        gitignore) [[ "$out" == *.gitignore ]] ;;
    esac
}

# The root of a consolidated workspace (Plan 391 R11): its member state is shared like the rest.
NYIA_CONSOLIDATED_BEGIN="# >>> nyia-keeper consolidated workspace >>>"
NYIA_CONSOLIDATED_END="# <<< nyia-keeper consolidated workspace <<<"
nyia_footprint_consolidated_entries() {
    printf '%s\n' "!/.nyiakeeper/projects/" "/.nyiakeeper/projects/*/*" \
        "!/.nyiakeeper/projects/*/exclusions.conf" "!/.nyiakeeper/projects/*/context.md"
}

# nyia_consolidated_gitignore <root> — the block, in its own markers, after every other rule. Under
# hide_footprint it goes: a .gitignore re-include outranks info/exclude, so it would un-hide these files.
nyia_consolidated_gitignore() {
    local content new tmp body rc=0
    _fp_in_worktree "$1" || return 0
    content="$(_fp_read "$1/.gitignore")" || return 1
    if [[ "$(nyia_hide_mode "$1")" == off ]]; then
        grep -qxF -- "$NYIA_CONSOLIDATED_BEGIN" <<<"$content" && return 0
        body="$(mktemp)" || return 1
        nyia_footprint_consolidated_entries >"$body"
        new="$(_fp_emit "$content" | nyia_block_put "$NYIA_CONSOLIDATED_BEGIN" "$NYIA_CONSOLIDATED_END" "$body")"
        rm -f "$body"
    else
        grep -qxF -- "$NYIA_CONSOLIDATED_BEGIN" <<<"$content" || return 0
        new="$(_fp_emit "$content" | nyia_block_remove "$NYIA_CONSOLIDATED_BEGIN" "$NYIA_CONSOLIDATED_END")"
    fi
    tmp="$(mktemp)" || return 1
    _fp_content_to "$tmp" "$new"
    _fp_write_atomic "$1" ".gitignore" "$tmp" || rc=1
    rm -f "$tmp"
    return "$rc"
}

# nyia_ensure_gitignore_block <project> — off mode, write ONCE (R4d): with a begin marker present,
# well-formed or not, never touch the file again. Without one, append a block holding only the
# entries not already present as exact lines (adopts today's bare lines: no duplicate, no reorder).
nyia_ensure_gitignore_block() {
    local project="$1" content e missing=() tmp body new rc=0
    content="$(_fp_read "$project/.gitignore")" || { _fp_warn "refusing to read $project/.gitignore: symlink or not a file"; return 1; }
    grep -qxF -- "$NYIA_GITIGNORE_BEGIN" <<< "$content" && return 0
    while IFS= read -r e; do
        grep -qxF -- "$e" <<< "$content" || missing+=("$e")
    done < <(nyia_footprint_gitignore_entries)
    tmp="$(mktemp)" || return 1; body="$(mktemp)" || { rm -f "$tmp"; return 1; }
    if [[ ${#missing[@]} -gt 0 ]]; then printf '%s\n' "${missing[@]}" > "$body"
    else echo "# (every entry was already present above this block)" > "$body"; fi
    new="$(_fp_emit "$content" | nyia_block_put "$NYIA_GITIGNORE_BEGIN" "$NYIA_GITIGNORE_END" "$body")"
    _fp_content_to "$tmp" "$new"
    _fp_write_atomic "$project" ".gitignore" "$tmp" || rc=1
    rm -f "$tmp" "$body"; return "$rc"
}

# _fp_strip_nyia_lines — (stdin -> stdout) drop the bare lines that are unambiguously Nyia's: the
# .nyiakeeper entries plus their legacy spellings. Bare assistant dirs are KEPT (D-20261029): a user
# may have written them, and removing one would let a teammate commit that dir's credentials.
_fp_strip_nyia_lines() {
    local drop; drop="$(mktemp)" || return 1
    { nyia_footprint_gitignore_entries | grep 'nyiakeeper'
      printf '%s\n' "/.nyiakeeper/" ".nyiakeeper/" ".nyiakeeper/whatsup/.seen.json"; } > "$drop"
    awk 'NR == FNR { d[$0] = 1; next } !($0 in d)' "$drop" -
    rm -f "$drop"
}

# _fp_kept_dir_lines <content> — the bare assistant-dir lines left in .gitignore (reported).
_fp_kept_dir_lines() {
    grep -xF -f <(nyia_footprint_gitignore_entries | grep -v 'nyiakeeper') <<< "$1" | tr '\n' ' '
    return 0
}

# _fp_announce_removal <project> <kept> — the tracked change is never silent (R4b).
_fp_announce_removal() {
    if nyia_host_git "$1" ls-files --error-unmatch -- .gitignore >/dev/null 2>&1; then
        _fp_say "hide_footprint: removed Nyia's rules from $1/.gitignore. It is a TRACKED file: commit .gitignore so teammates stop seeing them."
    else
        _fp_say "hide_footprint: removed Nyia's rules from $1/.gitignore (they now live in .git/info/exclude)."
    fi
    [[ -n "$2" ]] && _fp_say "hide_footprint: kept bare lines that may be yours: $2- delete them by hand to hide them too."
    return 0
}

# nyia_remove_gitignore_footprint <project> — hide mode: remove Nyia's rules from .gitignore AFTER the
# exclude block exists, then require info/exclude to decide the credential probe, else restore.
nyia_remove_gitignore_footprint() {
    local project="$1" gi="$1/.gitignore" content state new tmp old
    [[ -e "$gi" || -L "$gi" ]] || return 0
    content="$(_fp_read "$gi")" || { _fp_warn "refusing to read $gi: symlink or not a file"; return 1; }
    state="$(_fp_emit "$content" | nyia_block_state "$NYIA_GITIGNORE_BEGIN" "$NYIA_GITIGNORE_END")"
    if [[ "$state" == malformed ]]; then
        _fp_warn "hide_footprint: the Nyia block in $gi is malformed (unpaired markers); not editing it. Fix or remove it by hand to finish hiding."
        return 1
    fi
    new="$(_fp_emit "$content" | { if [[ "$state" == ok ]]; then nyia_block_remove "$NYIA_GITIGNORE_BEGIN" "$NYIA_GITIGNORE_END"; else cat; fi; } | _fp_strip_nyia_lines)"
    [[ "$new" == "$content" ]] && return 0
    tmp="$(mktemp)" && old="$(mktemp)" || return 1
    _fp_content_to "$tmp" "$new"; _fp_content_to "$old" "$content"
    _fp_write_atomic "$project" ".gitignore" "$tmp" || { rm -f "$tmp" "$old"; return 1; }
    if ! _fp_decided_by "$project" exclude; then
        _fp_write_atomic "$project" ".gitignore" "$old"
        _fp_warn "hide_footprint: restored $gi - a rule left in it would un-ignore .nyiakeeper/private/, so hiding was NOT applied."
        rm -f "$tmp" "$old"; return 1
    fi
    rm -f "$tmp" "$old"
    _fp_announce_removal "$project" "$(_fp_kept_dir_lines "$new")"
}

# _fp_has_exclude_block <project> — 0 when this project's marked block (any state) is in info/exclude.
_fp_has_exclude_block() {
    local prefix content
    prefix="$(_fp_prefix "$1" 2>/dev/null)" && _fp_exclude_target "$1" || return 1
    _fp_exclude_markers "$prefix"
    content="$(_fp_read "$_FP_XROOT/$_FP_XREL")" || return 1
    [[ "$(_fp_emit "$content" | nyia_block_state "$_FP_B" "$_FP_E")" != none ]]
}

# nyia_apply_gitignore_policy <project> — the launch call site (init_shared_structure).
nyia_apply_gitignore_policy() {
    local project="$1" mode
    nyia_warn_global_hide_footprint
    _fp_in_worktree "$project" || return 0
    mode="$(nyia_hide_mode "$project")"
    # Plan 309 self-heal stays reachable in every mode (it only rewrites a legacy whole-dir line).
    declare -F migrate_legacy_nyia_gitignore >/dev/null 2>&1 && migrate_legacy_nyia_gitignore "$project"
    if [[ "$mode" == off ]]; then
        nyia_ensure_gitignore_block "$project" || return 0
        # Reverse a previous hide: destination (.gitignore) verified first, then the exclude denies go.
        # Only when this project has an exclude block: the default path then runs no index-reading git.
        _fp_has_exclude_block "$project" && _fp_decided_by "$project" gitignore && nyia_sync_exclude_block "$project" off
        return 0
    fi
    if ! nyia_sync_exclude_block "$project" local; then
        _fp_warn "hide_footprint: could not write the local exclude file; Nyia's .gitignore rules are left in place."
        return 0
    fi
    nyia_remove_gitignore_footprint "$project" || true
    nyia_footprint_report "$project" "$([[ "${VERBOSE:-false}" == true ]] && echo full)"
    return 0
}

# _fp_unignored <project> <rel>... — print each project-relative path git does not ignore, one per line.
# A git error (anything but "ignored") counts as not ignored: the warning is the safe side.
_fp_unignored() {
    local project="$1" f; shift
    for f in "$@"; do
        nyia_host_git "$project" check-ignore -q -- "$f" >/dev/null 2>&1 || printf '%s\n' "$f"
    done
}

# nyia_ensure_ignore_rules <project> <rel-file>... — Plan 357: a `nyia` subcommand is about to write
# private files (todo.md, the exclusions cache, the migration backup). Put Nyia's rules in force first (the
# launch writer, report and diagnostics silenced), then check each file with git. Files still not ignored
# are named on ONE stderr line. Always returns 0: warn and write, never refuse (D-20261218-224600-d357).
# Outside a git work tree it does nothing: .gitignore has no meaning there.
nyia_ensure_ignore_rules() {
    local project="$1" bad; shift
    _fp_in_worktree "$project" || return 0
    nyia_apply_gitignore_policy "$project" >/dev/null 2>&1 || true
    bad="$(_fp_unignored "$project" "$@" | paste -sd' ' -)"
    [[ -z "$bad" ]] || printf 'Nyia Keeper: not ignored by git (add them to .gitignore): %s\n' "$bad" >&2
    return 0
}

# shellcheck source=lib/footprint-report.sh
source "$_nyia_fp_dir/footprint-report.sh"
