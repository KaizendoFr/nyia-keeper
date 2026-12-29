#!/usr/bin/env bash
# SPDX-License-Identifier: AGPL-3.0-or-later OR Proprietary
# Copyright (c) 2024 Nyia Keeper Contributors
# Plan 490: `nyia exclusions audit` - find secrets by CONTENT with Gitleaks (official image, pinned by
# digest), and offer to hide the files with findings in .nyiakeeper/exclusions.conf.
# A HOST helper: it never blocks a launch, never runs by itself, and the assistants never run it.
# Sourced by exclusions-commands.sh (a sibling in the dev tree, the dist tree and the installed layout).

# The ONE place of the pin. Release step: check it (RELEASING.md). A new pin = a new pull question.
NYIA_GITLEAKS_VERSION="v8.30.1"
NYIA_GITLEAKS_IMAGE="ghcr.io/gitleaks/gitleaks:v8.30.1@sha256:c00b6bd0aeb3071cbcb79009cb16a60dd9e0a7c60e2be9ab65d25e6bc8abbb7f"
NYIA_GITLEAKS_DOWNLOAD="about 25 MB"
# Our own "findings" exit code (Gitleaks' default 1 also means "path not found"). Measured, Plan 490 step 1.
NYIA_GITLEAKS_EXIT=42
# The built-in rules, forced by the environment: a project .gitleaks.toml loses against it (measured).
NYIA_GITLEAKS_CONFIG=$'[extend]\nuseDefault = true'
# History scan: EVERY ref (a non-empty --log-opts REPLACES Gitleaks' own scope, measured: a secret only on a second
# branch was missed), no textconv helper, no external diff, every file as text (a `-diff` attribute hid all findings).
NYIA_GITLEAKS_LOG_OPTS="--full-history --all --no-textconv --no-ext-diff --text"
# Replace refs and the grafts file are switched off. The graft path must NOT exist: /dev/null makes git print a hint
# on stderr and Gitleaks then reports a false clean (measured, measurements-fix1.md).
NYIA_GITLEAKS_GIT_ENV=(-e GIT_NO_REPLACE_OBJECTS=1 -e GIT_GRAFT_FILE=/nonexistent-graft)
# A scan report above this size fails the scan (the host shell would hold it in memory).
NYIA_GITLEAKS_MAX_BYTES=33554432

# Seams for the tests.
_ea_can_ask() { if declare -F nyia_terminal_can_ask >/dev/null 2>&1; then nyia_terminal_can_ask; else [[ -t 0 && -t 2 ]]; fi; }
_ea_run_editor() {
    local -a cmd=()
    read -r -a cmd <<<"${VISUAL:-${EDITOR:-vi}}"
    ( cd -- "$1" && "${cmd[@]}" "$2" )
}

_exclusions_audit_usage() {
    cat << 'USAGE'
Usage: nyia exclusions audit [path] [--path <dir>]

Find secrets by CONTENT with Gitleaks and offer to hide the files that hold them.
Gitleaks runs from its official image (pinned), with no network, the project read-only,
and its built-in rules only. Nothing is written without your answer: [A]dd all, [E]dit,
[D]iscard. The report never shows a secret value. This is a helper, not a guarantee.
USAGE
}

# _ea_err <text> — a fixed message; scanner and Docker error output is never shown.
_ea_err() { print_error "$1"; }

# _ea_say <text> — print text that may hold project-chosen bytes, escaped for the terminal.
_ea_say() { nyia_display_safe "$1"; printf '%s\n' "$REPLY"; }

# _ea_ready — jq and a working Docker.
_ea_ready() {
    command -v jq >/dev/null 2>&1 || { _ea_err "audit needs jq (the installer requires it): install jq and run again"; return 1; }
    if declare -F ensure_docker_ready >/dev/null 2>&1; then
        ensure_docker_ready
    else
        command -v docker >/dev/null 2>&1 && docker info >/dev/null 2>&1 \
            || { _ea_err "Docker is not available or not running"; return 1; }
    fi
}

# _ea_ensure_image — the pinned image is on this machine, or the user agrees to pull it once (R3).
_ea_ensure_image() {
    docker image inspect "$NYIA_GITLEAKS_IMAGE" >/dev/null 2>&1 && return 0
    echo "Gitleaks $NYIA_GITLEAKS_VERSION is not on this machine yet."
    echo "  Image:    $NYIA_GITLEAKS_IMAGE"
    echo "  Download: $NYIA_GITLEAKS_DOWNLOAD, from ghcr.io (the publisher of Gitleaks)"
    if _ea_can_ask; then
        local answer=""
        printf 'Pull it now? [y/N] ' >&2
        IFS= read -r answer || answer=""
        case "$answer" in
            y|Y|yes|YES|Yes)
                docker pull "$NYIA_GITLEAKS_IMAGE" >/dev/null 2>&1 \
                    && docker image inspect "$NYIA_GITLEAKS_IMAGE" >/dev/null 2>&1 && return 0
                _ea_err "the pull failed: nothing was scanned"
                return 1 ;;
        esac
        echo "Nothing was pulled."
    else
        echo "No terminal to ask: nothing was pulled."
    fi
    echo "To pull it yourself, then run the audit again:"
    echo "  docker pull $NYIA_GITLEAKS_IMAGE"
    return 1
}

# _ea_ignore_state <project> — how the project's root .gitleaksignore looks: none | file | dir.
# Gitleaks reads <scan path>/.gitleaksignore and no flag turns that off (measured): it is hidden by a
# bind mount of /dev/null. A directory of that name is not read (measured), so no mount.
_ea_ignore_state() {
    local f="$1/.gitleaksignore"
    if [[ -L "$f" ]]; then echo file
    elif [[ -d "$f" ]]; then echo dir
    elif [[ -e "$f" ]]; then echo file
    else echo none; fi
}

# _ea_argv <dir|git|check> <project> <ignore_state> — sets _EA_ARGV (the whole docker call). `check` is the git
# pre-check of the history scan: the same container setup, with `git` as the program instead of Gitleaks.
_ea_argv() {
    local mode="$1" proj="$2"
    # Owner labels like every other Nyia start (inventory guard); absent when the helper is not loaded.
    NYIA_LABEL_ARGS=(); declare -F nyia_container_label_args >/dev/null 2>&1 && nyia_container_label_args helper
    _EA_ARGV=(docker run --rm --pull=never --network none --user "$(id -u):$(id -g)" "${NYIA_LABEL_ARGS[@]}"
        --cap-drop ALL --security-opt no-new-privileges --log-driver=none
        -v "$proj:/proj:ro")
    [[ "$3" == file ]] && _EA_ARGV+=(-v /dev/null:/proj/.gitleaksignore:ro)
    if [[ "$mode" != dir ]]; then
        # The project's own git config is replaced by an empty file; system and global ones are off.
        _EA_ARGV+=(-v /dev/null:/proj/.git/config:ro -e GIT_CONFIG_NOSYSTEM=1 -e GIT_CONFIG_GLOBAL=/dev/null
            "${NYIA_GITLEAKS_GIT_ENV[@]}")
    fi
    if [[ "$mode" == check ]]; then
        _EA_ARGV+=(--entrypoint git "$NYIA_GITLEAKS_IMAGE" -C /proj rev-list --objects --all --count)
        return 0
    fi
    _EA_ARGV+=(-e "GITLEAKS_CONFIG_TOML=$NYIA_GITLEAKS_CONFIG" "$NYIA_GITLEAKS_IMAGE" "$mode" /proj
        --redact --no-banner -f json -r - --exit-code "$NYIA_GITLEAKS_EXIT" --ignore-gitleaks-allow -i /nonexistent)
    # --log-level error: a clean history scan then writes nothing on stderr (measured), so any byte there is a git error
    [[ "$mode" == git ]] && _EA_ARGV+=(--log-level error "--log-opts=$NYIA_GITLEAKS_LOG_OPTS")
    return 0
}

# _ea_root_stamp <project> — modification and change time of the project folder, to the nanosecond. A file created
# and deleted in the root during a run changes it. GNU and uutils stat print the same text for `%y %z` (measured).
# 1 when stat fails or prints another shape (then the scan fails, and _ea_scan sets _EA_WHY).
_ea_root_stamp() {
    local s t='[0-9]{4}-[0-9]{2}-[0-9]{2} [0-9:]{8}\.[0-9]{9} [+-][0-9]{4}'
    s="$(stat -c '%y %z' -- "$1" 2>/dev/null)" || s=""
    [[ "$s" =~ ^$t\ $t$ ]] || return 1
    printf '%s' "$s"
}

# _ea_git_precheck <project> — 0 only when git itself works on the repository in the hardened container: exit 0 and
# nothing but a number on stdout+stderr. Gitleaks exits 0 with [] when git fails (measured), so this is the guard.
_ea_git_precheck() {
    local proj="$1" state out rc=0
    state="$(_ea_ignore_state "$proj")"
    _ea_argv check "$proj" "$state"
    out="$("${_EA_ARGV[@]}" 2>&1 | head -c 4096; exit "${PIPESTATUS[0]}")" || rc=$?
    (( rc == 0 )) && [[ "$out" =~ ^[0-9]+$ ]]
}

# _ea_scan <dir|git> <project> — runs one scan. 0 = SUCCEEDED, with _EA_OUT = the report (exactly one JSON
# list that agrees with the exit code). Anything else FAILED, nothing printed (R2): the caller prints its
# own fixed message. Docker's and Gitleaks' error output goes to /dev/null, never to the screen or a file.
_ea_scan() {
    local -x LC_ALL=C
    local mode="$1" proj="$2" state rc=0 n types stamp
    _EA_WHY=""
    state="$(_ea_ignore_state "$proj")"
    stamp="$(_ea_root_stamp "$proj")" || { _EA_WHY="stat cannot print the folder's change time to the nanosecond here"; return 1; }
    _ea_argv "$mode" "$proj" "$state"
    # the PIPESTATUS of the pipeline is the docker exit code; head caps the report at one byte over the limit.
    # The history scan keeps its stderr in the same capped variable (never printed, never stored): with
    # --log-level error a clean scan writes nothing there (measured), so anything there is not a JSON list and fails.
    if [[ "$mode" == git ]]; then
        _EA_OUT="$("${_EA_ARGV[@]}" 2>&1 | head -c "$((NYIA_GITLEAKS_MAX_BYTES + 1))"; exit "${PIPESTATUS[0]}")" || rc=$?
    else
        _EA_OUT="$("${_EA_ARGV[@]}" 2>/dev/null | head -c "$((NYIA_GITLEAKS_MAX_BYTES + 1))"; exit "${PIPESTATUS[0]}")" || rc=$?
    fi
    (( ${#_EA_OUT} <= NYIA_GITLEAKS_MAX_BYTES )) || { _EA_OUT=""; return 1; }
    # the project must not have gained an ignore file between the check and the run (also one created and deleted)
    [[ "$(_ea_ignore_state "$proj")" == "$state" ]] || return 1
    [[ "$(_ea_root_stamp "$proj")" == "$stamp" ]] || return 1
    types="$(printf '%s' "$_EA_OUT" | jq -r 'type' 2>/dev/null)" || return 1
    [[ "$types" == array ]] || return 1   # empty output, one non-list, or several documents: failed
    n="$(printf '%s' "$_EA_OUT" | jq 'length' 2>/dev/null)" || return 1
    [[ "$n" =~ ^[0-9]+$ ]] || return 1
    if (( n == 0 )); then (( rc == 0 )); else (( rc == NYIA_GITLEAKS_EXIT )); fi
}

# jq: a usable `dir` record has typed fields and no control character in the file or the rule name (R2).
_EA_JQ_DIR_OK='def bad: explode | any(. < 32 or (. >= 127 and . <= 159));
  def ok: (type=="object") and ((.File|type)=="string") and ((.RuleID|type)=="string") and ((.StartLine|type)=="number")
          and ((.File|length)>0) and ((.RuleID|length)>0) and ((.File|bad)|not) and ((.RuleID|bad)|not);'

# _ea_parse_dir — from _EA_OUT: _EA_FILES (lines "count<TAB>rules<TAB>/proj/path"); 1 when a record is unreadable.
_ea_parse_dir() {
    local bad rows
    bad="$(printf '%s' "$_EA_OUT" | jq -r "$_EA_JQ_DIR_OK"'[.[] | select(ok|not)] | length' 2>/dev/null)" || return 1
    [[ "$bad" =~ ^[0-9]+$ ]] || return 1
    if (( bad > 0 )); then _EA_UNREADABLE="$bad"; return 1; fi
    rows="$(printf '%s' "$_EA_OUT" | jq -r "$_EA_JQ_DIR_OK"'group_by(.File) | map({f: .[0].File, n: length, r: (map(.RuleID) | unique | join(","))}) | .[] | "\(.n)\t\(.r)\t\(.f)"' 2>/dev/null)" || return 1
    _EA_FILES=()
    [[ -z "$rows" ]] || mapfile -t _EA_FILES <<<"$rows"
    return 0
}

# _ea_rel_of <container path> <project> — sets REPLY to the project-relative path, or 1: the path must start
# with /proj/, hold no empty, `.` or `..` component, name an existing file under the project, and no
# component (the file, every folder above it) may be a link (R2, Approach).
_ea_rel_of() {
    local f="$1" proj="$2" rel comp
    [[ "$f" == /proj/?* ]] || return 1
    rel="${f#/proj/}"
    [[ "$rel" != */ ]] || return 1
    local -a parts=()
    IFS=/ read -r -a parts <<<"$rel"
    for comp in "${parts[@]}"; do
        [[ -n "$comp" && "$comp" != . && "$comp" != .. ]] || return 1
    done
    if [[ "$rel" == */* ]]; then nyia_dirs_are_real_under "$proj" "${rel%/*}" || return 1; fi
    [[ -f "$proj/$rel" && ! -L "$proj/$rel" ]] || return 1
    REPLY="$rel"
}

# _ea_line_for <rel> — sets REPLY to the root-anchored exclusions.conf line hiding exactly that file, or 1 when
# no safe line exists (a name ending in white space is trimmed by the conf reader). Glob characters and
# quotes get a backslash; the leading `/` keeps `!` and `#` literal. Measured with the real scan (tests).
_ea_line_for() {
    local rel="$1" out="" c i
    [[ "$rel" != *[[:space:]] ]] || return 1
    for (( i = 0; i < ${#rel}; i++ )); do
        c="${rel:i:1}"
        case "$c" in
            '\'|'*'|'?'|'['|']'|'"'|"'") out+="\\$c" ;;
            *) out+="$c" ;;
        esac
    done
    REPLY="/$out"
}

# _ea_load_hidden <project> — which paths the next launch already hides (the scan `nyia exclusions list` uses).
_ea_load_hidden() {
    local kind rel
    declare -gA _EA_HF=() _EA_HD=()
    _exclusions_collect "$1" /workspace || return 1
    while IFS=$'\t' read -r kind rel; do
        [[ -n "$rel" ]] || continue
        if [[ "$kind" == file ]]; then _EA_HF["$rel"]=1; else _EA_HD["$rel"]=1; fi
    done <<<"$_LIST_HIDDEN"
    return 0
}

# _ea_is_hidden <rel> — the file itself, or a folder above it, is hidden already.
_ea_is_hidden() {
    local rel="$1" dir
    [[ -n "${_EA_HF[$rel]:-}" ]] && return 0
    dir="${rel%/*}"
    while [[ "$rel" == */* ]]; do
        [[ -n "${_EA_HD[$dir]:-}" ]] && return 0
        [[ "$dir" == */* ]] || break
        dir="${dir%/*}"
    done
    return 1
}

# _ea_classify <project> — fills _EA_TABLE (rows "rel<TAB>rules<TAB>count"), _EA_HIDDEN (already hidden), _EA_DEEP,
# _EA_NOLINE and _EA_LINES (proposals) from _EA_FILES. Prints nothing: 1 = a path was refused, the scan FAILED.
_ea_classify() {
    local proj="$1" row n rules f rel line max="${EXCLUSION_MAX_DEPTH:-$EXCLUSION_DEFAULT_MAX_DEPTH}" parts
    _EA_TABLE=() _EA_HIDDEN=() _EA_DEEP=() _EA_NOLINE=() _EA_LINES=()
    for row in "${_EA_FILES[@]}"; do
        IFS=$'\t' read -r n rules f <<<"$row"
        _ea_rel_of "$f" "$proj" || return 1
        rel="$REPLY"
        _EA_TABLE+=("$rel"$'\t'"$rules"$'\t'"$n")
        parts="${rel//[^\/]/}"
        if _ea_is_hidden "$rel"; then _EA_HIDDEN+=("$rel")
        elif (( ${#parts} + 1 > max )); then _EA_DEEP+=("$rel")
        elif _ea_line_for "$rel" && { line="$REPLY"; _ea_check_line "$line"; }; then _EA_LINES+=("$line")
        else _EA_NOLINE+=("$rel"); fi
    done
    return 0
}

# _ea_print_apart <title> <rel>... — a list of files that get no line, with the reason.
_ea_print_apart() {
    local title="$1" rel; shift
    (( $# )) || return 0
    echo ""; echo "$title"
    for rel in "$@"; do _ea_say "  $rel"; done
}

# _ea_git_shape <project> — 0 = a plain .git (a folder with its own config and HEAD, no commondir), 1 = not plain,
# 2 = .git/commondir exists (git would read another folder, which cannot be confined). Checked before and after the scan.
_ea_git_shape() {
    local state="$1/.git"
    if [[ -L "$state" || ! -d "$state" || -L "$state/config" || ! -f "$state/config" || -L "$state/HEAD" || ! -f "$state/HEAD" ]]; then
        return 1
    fi
    [[ -e "$state/commondir" || -L "$state/commondir" ]] && return 2
    return 0
}

# _ea_history_failed — the one failure line of the history scan, with the cause when it is known.
_ea_history_failed() { echo "Git history: the history scan failed${_EA_WHY:+ ($_EA_WHY)}."; }

# _ea_history_line <project> — the Q2 line. Never writes. A failed history scan does not change the rest.
_ea_history_line() {
    local proj="$1" row n date state="$1/.git"
    _ea_git_shape "$proj"
    case $? in
        1) echo "Git history: not checked (this folder is not a plain git repository)."; return 0 ;;
        2) echo "Git history: not checked (its .git points to another git folder, which cannot be confined)."; return 0 ;;
    esac
    if ! _ea_git_precheck "$proj" || ! _ea_scan git "$proj"; then _ea_history_failed; return 0; fi
    # a .git that changed during the scan (a running session can write it): the result is not trusted
    if ! _ea_git_shape "$proj"; then _ea_history_failed; return 0; fi
    row="$(printf '%s' "$_EA_OUT" | jq -r 'def okd: (type=="object") and ((.Date|type)=="string") and (.Date|test("^[0-9]{4}-[0-9]{2}-[0-9]{2}"));
        if all(.[]; okd) then (if length==0 then "0\t" else "\(length)\t\(map(.Date[0:10]) | max)" end) else "BAD" end' 2>/dev/null)" || row="BAD"
    if [[ "$row" == BAD ]]; then _ea_history_failed; return 0; fi
    IFS=$'\t' read -r n date <<<"$row"
    [[ "$n" =~ ^[0-9]+$ ]] || { _ea_history_failed; return 0; }
    local partial=""
    [[ -f "$state/shallow" ]] && partial=" (a shallow clone: the history is partial)"
    if (( n == 0 )); then
        echo "Git history: the git history holds no finding$partial."
    else
        echo "Git history: the git history holds $n findings (current files included)$partial. The newest is in a commit of $date: consider git_history_cutoff (see docs/MOUNT_EXCLUSIONS.md)."
    fi
}

# _ea_check_line <line> — 0 for a plain pattern an edit may keep: no `!` line, no `.git` line, no control
# character, not over the pattern limit. Sets REPLY to the reason on failure.
_ea_check_line() {
    local -x LC_ALL=C
    local raw="$1"
    if [[ "$raw" =~ [[:cntrl:]] ]]; then REPLY="it holds a control character"; return 1; fi
    (( ${#raw} <= ${EXCLUSION_PATTERN_MAX_BYTES:-4096} )) || { REPLY="it is too long"; return 1; }
    _exclusion_trim "$raw"; _exclusion_unquote "$REPLY"
    _classify_user_pattern_into "$REPLY"
    local neg="${REPLY#*:*:}"; neg="${neg%%:*}"
    if [[ "$neg" == true ]]; then REPLY="it is a '!' line (an audit only adds hiding lines)"; return 1; fi
    if _git_internal_pattern "${REPLY#*:*:*:}"; then REPLY="it names .git, which is never scanned"; return 1; fi
    [[ -n "${REPLY#*:*:*:}" ]] || { REPLY="it is empty"; return 1; }
    return 0
}

# The temp dir of an edit is removed at every exit, and on INT, TERM and HUP (then the signal is raised again).
_ea_edit_clean() { trap - INT TERM HUP; [[ -z "${_EA_TMPDIR:-}" ]] || rm -rf -- "$_EA_TMPDIR"; _EA_TMPDIR=""; }
_ea_edit_signal() { _ea_edit_clean; kill -s "$1" "$BASHPID"; }

# _ea_edit <project> — the proposals open in $VISUAL / $EDITOR (a private temp file). Sets _EA_LINES from what
# is left. One bad line rejects the whole edit, and the line is named (R2-S2). 1 = nothing to write.
_ea_edit() {
    local dir file line rc=0 size
    local -a kept=()
    dir="$(mktemp -d)" || return 1
    _EA_TMPDIR="$dir"
    trap '_ea_edit_signal INT' INT; trap '_ea_edit_signal TERM' TERM; trap '_ea_edit_signal HUP' HUP
    file="$dir/exclusions-audit.conf"
    printf '%s\n' "${_EA_LINES[@]}" > "$file" || { _ea_edit_clean; return 1; }
    chmod 600 "$file" 2>/dev/null || true
    if ! _ea_run_editor "$dir" "$file"; then
        _ea_err "the editor failed: nothing was written"; _ea_edit_clean; return 1
    fi
    if [[ -L "$file" || ! -f "$file" ]]; then
        _ea_err "the edited file is gone or is not a plain file: nothing was written"; _ea_edit_clean; return 1
    fi
    size="$(wc -c < "$file" 2>/dev/null)" || size=999999
    if ! [[ "$size" =~ ^[0-9]+$ ]] || (( size > 65536 )); then
        _ea_err "the edited file is too large: nothing was written"; _ea_edit_clean; return 1
    fi
    while IFS= read -r line || [[ -n "$line" ]]; do
        _exclusion_trim "$line"
        [[ -z "$REPLY" || "$REPLY" == "#"* ]] && continue
        if ! _ea_check_line "$REPLY"; then
            local why="$REPLY"
            _ea_err "refused, $why. The edit is rejected as a whole: nothing was written. The line:"
            _ea_say "  $line"
            _ea_edit_clean; return 1
        fi
        kept+=("$line")
    done < "$file"
    _ea_edit_clean
    (( ${#kept[@]} )) || { echo "The edited list is empty: nothing was written."; return 1; }
    _EA_LINES=("${kept[@]}")
    echo "Lines to write:"
    for line in "${_EA_LINES[@]}"; do _ea_say "  $line"; done
}

# _ea_write <project> — the block of _EA_LINES into .nyiakeeper/exclusions.conf: a backup first, the safe writer
# of `lockdown`, a comment line with the command and the date. A plain pattern needs no approval at launch
# (Plan 388), so nothing is recorded as approved: the user's older lines stay as they were.
_ea_write() {
    local proj="$1" conf="$1/.nyiakeeper/exclusions.conf" tmp rc=0 existing="" line new today
    local -a add=()
    _exclusions_refuse_member "$proj" || return 1
    nyia_safe_mkdir_control_dir "$proj/.nyiakeeper" || return 1
    tmp="$(mktemp)" || return 1
    nyia_read_control_classified "$proj" .nyiakeeper/exclusions.conf "${EXCLUSION_CONF_MAX_BYTES:-131072}" > "$tmp" || rc=$?
    if (( rc == 1 )); then
        rm -f -- "$tmp"; _ea_err "cannot read .nyiakeeper/exclusions.conf safely: nothing was written"; return 1
    fi
    if (( rc == 0 )); then
        existing="$(cat -- "$tmp"; printf x)"; existing="${existing%x}"
        nyia_copy_control_file "$conf" "$conf.bak.$(date +%Y%m%d%H%M%S)" || {
            rm -f -- "$tmp"; _ea_err "cannot back up exclusions.conf safely: nothing was written"; return 1; }
    fi
    rm -f -- "$tmp"
    for line in "${_EA_LINES[@]}"; do
        grep -qxF -- "$line" <<<"$existing" || add+=("$line")   # already written: not twice
    done
    if (( ${#add[@]} == 0 )); then echo "Every line is in exclusions.conf already: nothing to add."; return 0; fi
    today="$(date +%Y-%m-%d)"
    new="$existing"
    [[ -z "$new" || "$new" == *$'\n' ]] || new+=$'\n'
    [[ -z "$new" ]] || new+=$'\n'
    new+="# Added by: nyia exclusions audit ($today). Gitleaks found secrets in these files."$'\n'
    for line in "${add[@]}"; do new+="$line"$'\n'; done
    tmp="$(mktemp)" || return 1
    printf '%s' "$new" > "$tmp"
    if (( ${#new} > ${EXCLUSION_CONF_MAX_BYTES:-131072} )) || ! _exclusion_conf_patterns_within_limits "$tmp" 2>/dev/null; then
        rm -f -- "$tmp"; _ea_err "exclusions.conf would pass its size or pattern limit (a launch would refuse it): nothing was written"; return 1
    fi
    rm -f -- "$tmp"
    printf '%s' "$new" | nyia_safe_write_under "$proj" .nyiakeeper/exclusions.conf || {
        _ea_err "cannot write $conf safely"; return 1; }
    print_success "${#add[@]} line(s) added to .nyiakeeper/exclusions.conf (they apply at the next launch)"
}

# _ea_choose <project> — R4: show the lines, ask once, act.
_ea_choose() {
    local proj="$1" line answer=""
    echo ""
    echo "Lines proposed for exclusions.conf (one per file):"
    for line in "${_EA_LINES[@]}"; do _ea_say "  $line"; done
    echo ""
    echo "Hiding a file hides ALL of it from the assistant. For a code file, the better fix is to move"
    echo "the secret out of the file (an environment variable or a secrets file)."
    if ! _ea_can_ask; then echo "No terminal to ask: nothing was written. The lines above are ready to paste."; return 0; fi
    printf '[A]dd all, [E]dit, [D]iscard? ' >&2
    IFS= read -r answer || answer=""
    case "$answer" in
        a|A) _ea_write "$proj" ;;
        e|E) if _ea_edit "$proj"; then _ea_write "$proj"; fi ;;
        *) echo "Discarded: nothing was written. The lines above are ready to paste." ;;
    esac
}

# exclusions_audit [path] [--path <dir>]
exclusions_audit() {
    local project_path=""
    while [[ $# -gt 0 ]]; do
        case "$1" in
            -h|--help) _exclusions_audit_usage; return 0 ;;
            --path) [[ $# -ge 2 ]] || { _ea_err "--path needs a directory"; return 1; }; project_path="$2"; shift ;;
            -*) _ea_err "Unknown option for 'exclusions audit': $1"; _exclusions_audit_usage >&2; return 1 ;;
            *) [[ -z "$project_path" ]] || { _ea_err "'exclusions audit' takes one path"; return 1; }; project_path="$1" ;;
        esac
        shift
    done
    project_path=$(get_project_path "$project_path") || return 1
    if [[ "$project_path" == *[:[:cntrl:]]* ]]; then
        _ea_err "this folder name cannot be mounted safely (a colon or a control character): nothing was scanned"; return 1
    fi
    _ea_ready || return 1
    _ea_ensure_image || return 1
    nyia_display_safe "$project_path"
    print_header "Gitleaks audit: $REPLY"
    echo "Built-in Gitleaks rules only ($NYIA_GITLEAKS_VERSION). No network, project read-only. No secret value is shown."
    if ! _ea_scan dir "$project_path"; then _ea_err "the scan failed${_EA_WHY:+ ($_EA_WHY)}: nothing was proposed or written"; return 1; fi
    _EA_UNREADABLE=0
    if ! _ea_parse_dir; then
        (( ${_EA_UNREADABLE:-0} > 0 )) && echo "unreadable records: $_EA_UNREADABLE"
        _ea_err "the scan failed: nothing was proposed or written"; return 1
    fi
    _ea_load_hidden "$project_path" || { _ea_err "the scan failed (the current exclusions could not be read): nothing was proposed or written"; return 1; }
    echo ""
    if (( ${#_EA_FILES[@]} == 0 )); then
        echo "No finding in the current files."
    else
        _ea_classify "$project_path" || { _ea_err "the scan failed (a reported path was refused): nothing was proposed or written"; return 1; }
        echo "Files with findings (path  [rules] xcount):"
        local trow trel trules tn
        for trow in "${_EA_TABLE[@]}"; do
            IFS=$'\t' read -r trel trules tn <<<"$trow"
            _ea_say "  $trel  [$trules] x$tn"
        done
        _ea_print_apart "Already hidden by your exclusions (nothing to add):" "${_EA_HIDDEN[@]}"
        _ea_print_apart "Too deep, not added (a file line stops at ${EXCLUSION_MAX_DEPTH:-$EXCLUSION_DEFAULT_MAX_DEPTH} folder levels): hide a parent folder by hand." "${_EA_DEEP[@]}"
        _ea_print_apart "No safe line for these names, not added:" "${_EA_NOLINE[@]}"
    fi
    echo ""
    _ea_history_line "$project_path"
    if (( ${#_EA_LINES[@]} )); then _ea_choose "$project_path"; else echo ""; echo "Nothing to add."; fi
    return 0
}
