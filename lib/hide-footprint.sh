#!/bin/bash
# SPDX-License-Identifier: AGPL-3.0-or-later OR Proprietary
# Copyright (c) 2024 Nyia Keeper Contributors
#
# Plan 356 — primitives for keeping Nyia's footprint out of a repository.
#
# Nyia normally appends its ignore rules to the project's TRACKED .gitignore, which is the footprint a
# teammate actually sees. Hiding means putting equivalent rules somewhere non-versioned instead. The
# hard part is "equivalent": the two files anchor differently, and getting it wrong un-protects
# credentials rather than merely failing to hide.
#
# This file holds only the primitives (resolve / prefix / translate / read state / marker blocks).
# The policy that decides where the rules live is lib/footprint-policy.sh.

# Guard against double-sourcing (the launch path sources libs more than once).
# Plan 375: all host git goes through nyia_host_git (a sibling in both layouts).
declare -f nyia_host_git >/dev/null 2>&1 || source "$(dirname "${BASH_SOURCE[0]}")/host-git.sh" 2>/dev/null || true

[[ -n "${NYIA_HIDE_FOOTPRINT_LIB_LOADED:-}" ]] && return 0
NYIA_HIDE_FOOTPRINT_LIB_LOADED=1

# Marker lines of the block Nyia writes ONCE into the project's tracked .gitignore (R4d). The block's
# presence, not each line's, is the "already written" signal, so a line a user deletes stays deleted.
NYIA_GITIGNORE_BEGIN="# >>> nyia-keeper footprint (written once; edit freely, Nyia does not re-add removed lines) >>>"
# shellcheck disable=SC2034  # read by lib/footprint-policy.sh
NYIA_GITIGNORE_END="# <<< nyia-keeper footprint <<<"

# The root prompt names older Nyia linked into .nyiakeeper/<cli>/ (Plan 392: no longer created; kept to
# recognise leftovers). GEMINI.md is kept although the assistant was dropped (Plan 367).
NYIA_PROMPT_FILENAMES=("CLAUDE.md" "AGENTS.md" "OPENCODE.md" "VIBE.md" "GEMINI.md")

# nyia_resolve_exclude_file <path> — absolute path to the repo's local exclude file.
#
# Uses `--path-format=absolute` because the plain `--git-path` form returns a RELATIVE path, which
# breaks as soon as the caller's cwd differs from the repo root. `git -C` is used rather than a
# constructed "$path/.git/info/exclude" because in a worktree or submodule `.git` is a FILE, not a
# directory — the old check_git_exclusions() (removed by Plan 392) built the path by hand and therefore
# silently did nothing in those repos.
#
# Caveat worth knowing: in a worktree this resolves to the MAIN repository's shared exclude file, so a
# rule written here affects sibling worktrees too. That is git's design, not a bug here, but any caller
# that cares must account for it.
nyia_resolve_exclude_file() {
    local path="$1"
    [[ -n "$path" && -d "$path" ]] || return 1
    # A bare repo reports is-inside-work-tree=false but still exits 0, so test the VALUE, not just $?.
    local in_tree
    in_tree="$(nyia_host_git "$path" rev-parse --is-inside-work-tree 2>/dev/null)" || return 1
    [[ "$in_tree" == "true" ]] || return 1
    nyia_host_git "$path" rev-parse --path-format=absolute --git-path info/exclude 2>/dev/null
}

# nyia_project_prefix <path> — the project's location relative to the repo root, no leading or
# trailing slash. Empty when the project IS the repo root.
#
# This is the value the translation hinges on: .gitignore rules are relative to the project directory,
# while info/exclude rules are relative to the repo root, and $NYIA_PROJECT_PATH need not be the root.
nyia_project_prefix() {
    local path="$1"
    [[ -n "$path" && -d "$path" ]] || return 1
    local top abs
    top="$(nyia_host_git "$path" rev-parse --show-toplevel 2>/dev/null)" || return 1
    abs="$(cd "$path" 2>/dev/null && pwd -P)" || return 1
    top="$(cd "$top" 2>/dev/null && pwd -P)" || return 1
    if [[ "$abs" == "$top" ]]; then
        printf ''
        return 0
    fi
    case "$abs" in
        "$top"/*) printf '%s' "${abs#"$top"/}" ;;
        *) return 1 ;;                      # not inside the repo we resolved — refuse rather than guess
    esac
}

# nyia_translate_rule <rule> <prefix> — rewrite one .gitignore rule so it means the same thing in a
# repo-root-anchored file.
#
# Verified behaviour this reproduces (measured with real git, project at sub/proj):
#   /.nyiakeeper/*  in sub/proj/.gitignore  ignores sub/proj/.nyiakeeper/private/creds/env
#   the SAME line in .git/info/exclude      does NOT  <- the credential leak a naive copy causes
#
# Two rule shapes, two treatments:
#   * anchored ("/x")  — relative to the containing directory, so prefix it: "/<prefix>/x"
#   * unanchored ("x") — matches at ANY depth below the containing directory, so "**/" is required to
#     preserve that; a bare "/<prefix>/x" would match only depth 0 and silently stop ignoring nested
#     hits. ("**/" also matches zero directories, so depth 0 still works — measured.)
# Negations keep their leading "!", and comments/blanks pass through untouched. Emits a trailing
# newline: this is a line-oriented writer, and appending without one silently concatenates every rule
# onto a single line — a bug the unit tests could not see, because $() strips trailing newlines, and
# only the differential test caught.
nyia_translate_rule() {
    local rule="$1" prefix="${2:-}"
    # Comments and blank lines are not patterns.
    if [[ -z "$rule" || "$rule" == \#* ]]; then
        printf '%s\n' "$rule"
        return 0
    fi
    local neg=""
    if [[ "$rule" == '!'* ]]; then
        neg="!"
        rule="${rule#!}"
    fi
    # No prefix means the project is the repo root: anchoring is already correct, leave it alone.
    if [[ -z "$prefix" ]]; then
        printf '%s%s\n' "$neg" "$rule"
        return 0
    fi
    if [[ "$rule" == /* ]]; then
        printf '%s/%s%s\n' "$neg" "$prefix" "$rule"
    else
        printf '%s/%s/**/%s\n' "$neg" "$prefix" "$rule"
    fi
}

# nyia_gitignore_block_present <path> — 0 when the project's .gitignore still carries Nyia's rules.
#
# Needed because .gitignore OUTRANKS info/exclude (measured both directions), so leaving the tracked
# rules in place while adding an exclude produces a half-migration: it still leaks AND the new exclude
# is silently inert. A caller must be able to detect that state rather than report success.
# Also true for a marker-only block (an adopted project whose bare lines sit above it, R4d): the block
# alone still tells a teammate's Nyia "already written", so hide must see and remove it too.
nyia_gitignore_block_present() {
    local path="$1"
    local gi="$path/.gitignore"
    [[ -f "$gi" && ! -L "$gi" ]] || return 1
    grep -qxF -- "$NYIA_GITIGNORE_BEGIN" "$gi" 2>/dev/null && return 0
    LC_ALL=C grep -qE '^!?/?\.nyiakeeper' "$gi" 2>/dev/null
}

# nyia_tracked_footprint <path> — list Nyia paths that are already TRACKED in git.
#
# Exclude rules have no effect on a tracked file — measured live: a path present in both info/exclude
# and the index stays tracked, and the exclude line is inert. Untracking needs `git rm --cached`, which
# rewrites the index and stages a deletion; that is the user's call, never ours, so this reports and
# stops.
# The root prompt names are included (step 6b) only when Nyia's (Plan 392 step 13): a committed LINK
# (mode 120000) whose target (the blob) is under .nyiakeeper/ or .nyarlathotia/ is a dangling link for
# every teammate who clones (R5b). A user's own tracked CLAUDE.md/AGENTS.md is not Nyia's footprint.
# A literal pathspec under -C matches the project root only, never a CLAUDE.md deeper in the tree.
nyia_tracked_footprint() {
    local path="$1" name mode sha rest target
    nyia_host_git "$path" ls-files -- .nyiakeeper .claude .codex .gemini .opencode .vibe 2>/dev/null
    for name in "${NYIA_PROMPT_FILENAMES[@]}"; do
        read -r mode sha rest < <(nyia_host_git "$path" ls-files -s -- ":(literal)$name" 2>/dev/null) || continue
        [[ "$mode" == 120000 ]] || continue
        target="$(nyia_host_git "$path" cat-file blob "$sha" 2>/dev/null)" || continue
        [[ "$target" == .nyiakeeper/* || "$target" == .nyarlathotia/* ]] && printf '%s\n' "$name"
    done
    return 0
}

# === Marker blocks ================================================================================
# A block is the exact line <begin>, any lines, the exact line <end>. Every helper reads the file
# content on stdin and writes the new content on stdout, so the caller does ONE safe read and ONE
# atomic write. Never an open-ended range: a begin without its end would turn "delete the block" into
# "delete to end of file" — so anything but exactly one begin followed by exactly one end is
# "malformed", and the callers refuse to edit a malformed block.

# nyia_block_state <begin> <end>  (content on stdin) — prints none | ok | malformed.
nyia_block_state() {
    awk -v b="$1" -v e="$2" '
        $0 == b { nb++; if (ne > 0) bad = 1 }
        $0 == e { ne++; if (nb == 0) bad = 1 }
        END {
            if (nb == 0 && ne == 0) print "none"
            else if (nb == 1 && ne == 1 && !bad) print "ok"
            else print "malformed"
        }'
}

# nyia_block_body <begin> <end>  (content on stdin) — the lines strictly between the markers.
nyia_block_body() {
    awk -v b="$1" -v e="$2" '$0 == e { f = 0 } f { print } $0 == b { f = 1 }'
}

# nyia_block_put <begin> <end> <body-file>  (content on stdin) — replace a well-formed block's body in
# place, or append a new block at the end when there is none (awk also restores a missing final newline). Callers check the state
# first; this helper assumes "none" or "ok".
nyia_block_put() {
    awk -v b="$1" -v e="$2" -v bf="$3" '
        function emit(   l) { print b; while ((getline l < bf) > 0) print l; close(bf); print e }
        $0 == b { skip = 1; done = 1; emit(); next }
        skip && $0 == e { skip = 0; next }
        skip { next }
        { print }
        END { if (!done) emit() }'
}

# nyia_block_remove <begin> <end>  (content on stdin) — drop a well-formed block, markers included.
nyia_block_remove() {
    awk -v b="$1" -v e="$2" '$0 == b { skip = 1; next } skip && $0 == e { skip = 0; next } !skip'
}
