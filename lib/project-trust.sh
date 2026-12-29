#!/usr/bin/env bash
# SPDX-License-Identifier: AGPL-3.0-or-later OR Proprietary
# Copyright (c) 2024 Nyia Keeper Contributors
#
# Plan 388: project files cannot weaken the next session.
# A container session can write every file of the project it mounts, so a value read from a project file
# that WIDENS what the next session may do (command mode, egress policy, network allowlist, history
# cutoff, `!` lines of exclusions.conf, the project overlay) is used only when this host approved it: a
# P3 trust record (lib/exclusions-cache-utils.sh) over the file's bytes and its widening set W. A
# narrowing or neutral value is used as today, with no record. The gate reads each file ONCE and the
# consumer uses those same bytes (R5b): settings through _NYIA_PT_TEXT (parse_config_file), the
# exclusions through a host-private snapshot, the overlay through a host-private copy.
# Plan 436: a project role file (.nyiakeeper/roles/<name>.md) becomes the role text of the next session's
# prompt, so it is gated the same way, over its whole bytes (nyia_pt_gate_role). Unlike the values above
# an unapproved one never stops a launch: the next role file in the lookup order is used.
#
# The classification (R1, decisions.md D-20261103-388-inventory):
#   WIDENING  NYIA_COMMAND_MODE=full over a safe baseline (levels 2-5); NYIA_NETWORK_EGRESS_POLICY=off
#             over restrict-local (.nyiakeeper/nyia.conf); NYIA_GIT_HISTORY_CUTOFF older than the host's
#             date, or a tag while the host sets one (nyia.conf); every network-allow.conf entry the global
#             list lacks; exclusions.conf `!` lines, removed, edited or moved approved lines; the overlay.
#   NARROWING the opposite values; a cutoff when the host sets none; plain exclusions patterns.
#   NEUTRAL   every other key (no security effect): see the decisions inventory.

if [[ -n "${_NYIA_PROJECT_TRUST_LOADED:-}" ]]; then
    return 0 2>/dev/null || true
fi
_NYIA_PROJECT_TRUST_LOADED=1

declare -f nyia_trust_record_check >/dev/null 2>&1 \
    || source "$(dirname "${BASH_SOURCE[0]}")/exclusions-cache-utils.sh" 2>/dev/null || true
# Plan 438 R10: the machine-log helper (trust events). Absent = events are skipped, the launch never depends on it.
declare -f nyia_host_event >/dev/null 2>&1 \
    || source "$(dirname "${BASH_SOURCE[0]}")/nyia-event.sh" 2>/dev/null || true
declare -f nyia_show_config_text >/dev/null 2>&1 \
    || nyia_show_config_text() { [[ -z "$1" ]] || printf '%s' '(unprintable value)'; }

# Per-launch state, keyed by the file path exactly as the resolvers build it ("$project/.nyiakeeper/...").
# WHY global (-g): the libs are sourced inside functions. Read-only in the $(...) subshells of the resolvers.
declare -gA _NYIA_PT_TEXT     # path -> the bytes the gate verified (what parse_config_file parses)
declare -gA _NYIA_PT_STATE    # path -> none | approved | refused
declare -gA _NYIA_PT_AW       # path -> the approved W (one entry per line)
declare -gA _NYIA_PT_TAGSHA   # "<project>|<tag>" -> the commit that tag named when this launch checked it
declare -gA _NYIA_PT_NOTICED  # path -> 1 once its notice was printed

# The assistants a cross-assistant file is checked for when no launch names them (`nyia config project`).
NYIA_PT_ASSISTANTS="claude codex opencode opencodev2 vibe"

# === SEAMS (tests override them) ===
# Plan 386: one shared test (lib/cli-parser.sh nyia_terminal_can_ask): an unattended run never prompts, terminal or not.
_nyia_pt_tty() { if declare -F nyia_terminal_can_ask >/dev/null 2>&1; then nyia_terminal_can_ask; else [[ -t 0 && -t 2 ]]; fi; }
_nyia_pt_hook() { :; }   # <phase> — a test replaces a file between a check and its use

# _nyia_pt_can_ask — 0 when this process may ask the user: a launch asked for it (_NYIA_PT_ASK), it is not
# a reviewer peer, no pre-flight already asked (its answers are final, R7), and there is a terminal.
_nyia_pt_can_ask() {
    [[ "${_NYIA_PT_ASK:-}" == 1 && "${NYIA_MESH_PEER:-}" != 1 && "${NYIA_388_PREFLIGHT_DONE:-}" != 1 ]] || return 1
    _nyia_pt_tty
}

# _nyia_pt_say <line> — one line to stderr, escaped (the text holds project-controlled bytes).
_nyia_pt_say() { printf 'Nyia Keeper: %s\n' "$1" >&2; }

# _nyia_pt_show <text> — every line of project-controlled text, escaped, indented.
_nyia_pt_show() {
    local line
    while IFS= read -r line || [[ -n "$line" ]]; do
        printf '    %s\n' "$(nyia_show_config_text "$line")" >&2
    done <<< "$1"
}

# _nyia_pt_ask <question> — 0 on yes. The caller checked _nyia_pt_can_ask.
_nyia_pt_ask() {
    local answer=""
    printf '%s [y/N] ' "$1" >&2
    IFS= read -r answer || answer=""
    case "$answer" in y|Y|yes|Yes|YES) return 0 ;; esac
    return 1
}

# _nyia_pt_name <kind> <rel> — the record name for one project file (P3 names: [A-Za-z0-9._-]).
_nyia_pt_name() {
    local h
    h="$(printf '%s' "$2" | nyia_sha256_stdin)" || return 1
    printf 'pt-%s-%s\n' "$1" "${h:0:24}"
}

# _nyia_pt_read <path> — REPLY = the bytes of a project file read ONCE, no-follow (Plan 376 P1). 2 = absent,
# 1 = refused (a link, a second hard link, oversized, unreadable): the caller treats it as not set.
_nyia_pt_read() {
    local out rc=0
    REPLY=""
    [[ -e "$1" || -L "$1" ]] || return 2
    out="$(nyia_safe_read_project_conf "$1"; rc=$?; printf x; exit "$rc")" || rc=$?
    (( rc == 0 )) || return 1
    REPLY="${out%x}"
}

# _nyia_pt_read_under <root> <rel> [cap] — the same for a file that is not a settings conf.
_nyia_pt_read_under() {
    local out rc=0
    REPLY=""
    [[ -e "$1/$2" || -L "$1/$2" ]] || return 2
    out="$(nyia_safe_read_control_under "$1" "$2" "${3:-65536}"; rc=$?; printf x; exit "$rc")" || rc=$?
    (( rc == 0 )) || return 1
    REPLY="${out%x}"
}

# === HOST-PRIVATE SIDE FILES (next to the P3 record) ===

# _nyia_pt_side_read <project> <name> — REPLY = the content of <name> in the trust dir. 1 = absent/unreadable.
_nyia_pt_side_read() {
    local path out rc=0
    REPLY=""
    path="$(_nyia_trust_path_peek "$1" "$2")" || return 1
    [[ -f "$path" && ! -L "$path" ]] || return 1
    out="$(nyia_safe_read_file "$path"; rc=$?; printf x; exit "$rc")" || rc=$?
    (( rc == 0 )) || return 1
    REPLY="${out%x}"
}

# _nyia_pt_side_write <project> <name>  (content on stdin) — temp + rename in the trust dir: a crash leaves
# the old file or the new one, never half of one.
_nyia_pt_side_write() {
    local path tmp
    path="$(_nyia_trust_path "$1" "$2")" || return 1
    tmp="$path.tmp-$$-$RANDOM"
    ( umask 077; nyia_safe_write_file "$tmp" "trust file $2" ) || { rm -f -- "$tmp"; return 1; }
    nyia_rename_nofollow "$tmp" "$path" || { rm -f -- "$tmp"; return 1; }
}

# _nyia_pt_payload <text> <W> — what a settings or allowlist record digests: the bytes, a NUL line, W.
_nyia_pt_payload() { printf '%s' "$1"; printf '\0\n'; printf '%s' "$2"; }

# _nyia_pt_subset <W> <approved W> — 0 when every line of W is a line of the approved W.
_nyia_pt_subset() {
    local e
    while IFS= read -r e; do
        [[ -z "$e" ]] && continue
        grep -qxF -- "$e" <<< "$2" || return 1
    done <<< "$1"
    return 0
}

# _nyia_pt_verify <project> <name> <text> <W> — REPLY = none | approved | unapproved (R2-baseline steps 1-3);
# _NYIA_PT_LAST_AW = the approved W read from <name>.w.
_nyia_pt_verify() {
    local project="$1" name="$2" text="$3" w="$4" aw rc=0
    _NYIA_PT_LAST_AW=""
    if [[ -z "$w" ]]; then REPLY=none; return 0; fi
    _nyia_pt_side_read "$project" "$name.w" || { REPLY=unapproved; return 0; }
    aw="$REPLY"; REPLY=unapproved
    _nyia_pt_payload "$text" "$aw" | nyia_trust_record_check "$project" "$name" || rc=$?
    (( rc == 0 )) || return 0
    _nyia_pt_subset "$w" "$aw" || return 0
    _NYIA_PT_LAST_AW="$aw"
    REPLY=approved
}

# _nyia_pt_revoke <project> <name> — remove a record and its .w (rm never follows a link). WHY: once the
# file widens nothing, an old record would let a session restore the earlier (approved) bytes silently.
_nyia_pt_revoke() {
    local path
    path="$(_nyia_trust_path_peek "$1" "$2")" || return 0
    rm -f -- "$path" "$path.w" "$path.copy" 2>/dev/null || true
}

# _nyia_pt_approve <project> <name> <text> <W> — .w first, then the record (a crash between = mismatch).
_nyia_pt_approve() {
    printf '%s' "$4" | _nyia_pt_side_write "$1" "$2.w" || return 1
    _nyia_pt_payload "$3" "$4" | nyia_trust_record_put "$1" "$2"
}

# === BASELINES (R2a: the value with NO project tier) ===

# _nyia_pt_global_value <key> [assistant] — the host's value (CLI/host env excluded), "" when unset.
_nyia_pt_global_value() {
    local config_home="${NYIA_CONFIG_HOME:-${HOME}/.config/nyiakeeper/config}" v=""
    if [[ -n "${2:-}" && -f "$config_home/$2.conf" ]]; then
        v="$(_source_config_key "$config_home/$2.conf" "$1" 2>/dev/null)" || v=""
    fi
    if [[ -z "$v" && -f "$config_home/nyia.conf" ]]; then
        v="$(_source_config_key "$config_home/nyia.conf" "$1" 2>/dev/null)" || v=""
    fi
    printf '%s' "$v"
}

# nyia_pt_baseline <key> [assistant] — the value the launch would use with no project tier.
nyia_pt_baseline() {
    local v
    case "$1" in
        NYIA_COMMAND_MODE)
            v="${NYIA_COMMAND_MODE_CLI:-}"
            [[ -n "$v" ]] || v="$(_nyia_pt_global_value NYIA_COMMAND_MODE "${2:-}")"
            [[ "$v" == full ]] || v=safe
            ;;
        NYIA_NETWORK_EGRESS_POLICY)
            v="$(_nyia_pt_global_value NYIA_NETWORK_EGRESS_POLICY)"
            [[ "$v" == restrict-local ]] || v=off
            ;;
        NYIA_GIT_HISTORY_CUTOFF)
            v="$(_nyia_pt_global_value NYIA_GIT_HISTORY_CUTOFF)"
            ;;
        NYIA_ADDONS_ENABLED)
            v="$(_nyia_pt_global_value NYIA_ADDONS_ENABLED)"
            [[ "$v" == true ]] || v=false
            ;;
        *) v="" ;;
    esac
    printf '%s' "$v"
}

# _nyia_pt_is_date <v> — the cutoff date form the history code takes.
# A real calendar-shaped date in a bounded range only: git misreads `--shallow-since=9999-12-31` (or 2999-99-99)
# and keeps the WHOLE history, so such a value is never a date (code review MF1).
_nyia_pt_is_date() {
    local -x LC_ALL=C
    [[ "$1" =~ ^(19[7-9][0-9]|20[0-9][0-9])-(0[1-9]|1[0-2])-(0[1-9]|[12][0-9]|3[01])$ ]]
}
# _nyia_pt_date_shaped <v> — NNNN-NN-NN: never a tag name to us; invalid unless _nyia_pt_is_date.
_nyia_pt_date_shaped() { local -x LC_ALL=C; [[ "$1" =~ ^[0-9]{4}-[0-9]{2}-[0-9]{2}$ ]]; }

# _nyia_pt_ref_name_ok <v> — a plain ref name (no option, no revision syntax). LC_ALL=C: byte classes.
_nyia_pt_ref_name_ok() {
    local -x LC_ALL=C
    [[ "$1" =~ ^[A-Za-z0-9][A-Za-z0-9._/-]*$ && "$1" != *..* && "$1" != *.lock && "$1" != */ ]]
}

# nyia_pt_tag_sha <project> <tag> — the commit <tag> names, resolved ONCE per launch on the host (host-git
# hardening) and kept: the W entry, the approval and the history code all use this sha (R2a, round-5 MF1).
nyia_pt_tag_sha() {
    local key="$1|$2" sha
    if [[ -n "${_NYIA_PT_TAGSHA[$key]+x}" ]]; then
        [[ -n "${_NYIA_PT_TAGSHA[$key]}" ]] || return 1
        printf '%s\n' "${_NYIA_PT_TAGSHA[$key]}"; return 0
    fi
    _nyia_pt_ref_name_ok "$2" && declare -f nyia_host_git >/dev/null 2>&1 \
        && sha="$(nyia_host_git "$1" rev-parse --verify --quiet "$2^{commit}" 2>/dev/null)" \
        && [[ "$sha" =~ ^[0-9a-f]{40}([0-9a-f]{24})?$ ]] || sha=""
    _NYIA_PT_TAGSHA[$key]="$sha"
    [[ -n "$sha" ]] || return 1
    printf '%s\n' "$sha"
}

# nyia_pt_entry <key> <value> <project> [assistant] — the W entry of one project value: "" = not widening
# (narrowing or neutral: used with no record), "!" = refused whatever the record (invalid, unresolvable),
# else the canonical "KEY=VALUE" line the approval covers.
nyia_pt_entry() {
    local key="$1" v="$2" project="$3" a="${4:-}" base sha
    case "$key" in
        NYIA_COMMAND_MODE)
            base="$(nyia_pt_baseline NYIA_COMMAND_MODE "$a")"
            [[ "$v" == full && "$base" == safe ]] && printf 'NYIA_COMMAND_MODE=full'
            ;;   # an invalid value already falls back to safe (narrowing)
        NYIA_NETWORK_EGRESS_POLICY)
            base="$(nyia_pt_baseline NYIA_NETWORK_EGRESS_POLICY)"
            [[ "$base" == restrict-local ]] || return 0      # off is the built-in default: equal or narrower
            case "$v" in
                restrict-local) ;;
                off) printf 'NYIA_NETWORK_EGRESS_POLICY=off' ;;
                *) printf '!' ;;                               # an invalid value acts as off
            esac
            ;;
        NYIA_ADDONS_ENABLED)   # Plan 458 R15: host scripts become usable in this project
            base="$(nyia_pt_baseline NYIA_ADDONS_ENABLED)"
            [[ "$v" == true && "$base" != true ]] && printf 'NYIA_ADDONS_ENABLED=true'
            ;;
        NYIA_GIT_HISTORY_CUTOFF)
            base="$(nyia_pt_baseline NYIA_GIT_HISTORY_CUTOFF)"
            [[ -n "$base" && "$v" != "$base" ]] || return 0   # unset baseline: anything narrows; equal: neutral
            if _nyia_pt_is_date "$v"; then
                if ! _nyia_pt_is_date "$base" || [[ "$v" < "$base" ]]; then printf 'NYIA_GIT_HISTORY_CUTOFF=%s' "$v"; fi
            elif _nyia_pt_date_shaped "$v"; then
                printf '!'                                     # out of range: git would keep all history
            elif sha="$(nyia_pt_tag_sha "$project" "$v")"; then
                printf 'NYIA_GIT_HISTORY_CUTOFF=tag:%s@%s' "$v" "$sha"
            else
                printf '!'
            fi
            ;;
    esac
    return 0
}

# === THE LAST APPROVED CUTOFF (Plan 450 R9, owner decision Q5 = A) ===
# WHY: a session can delete or edit a project's nyia.conf, so the cutoff a project HAD is not in any file the
# box can write. The host keeps the last EFFECTIVE cutoff (project or global: whichever the launch used) as a
# trust record beside the others, in the host-private run dir. Removing it, or moving the date earlier,
# is widening: the next launch asks, before any mount. Any other change is recorded without a question.

# _nyia_pt_cutoff_canon <repo> <value> — prints the value as the record keeps it: a date as it is, a tag as
# "tag:<name>@<commit sha>" (the commit the host resolved ONCE). 1 = neither a valid date nor a resolvable tag.
_nyia_pt_cutoff_canon() {
    local sha
    if _nyia_pt_is_date "$2"; then printf '%s' "$2"; return 0; fi
    _nyia_pt_date_shaped "$2" && return 1                  # out of range: git would keep all history
    sha="$(nyia_pt_tag_sha "$1" "$2")" || return 1
    printf 'tag:%s@%s' "$2" "$sha"
}

# _nyia_pt_cutoff_weaker <last> <now> <valid> — 0 (= ask) unless <now> is PROVABLY not weaker than <last>
# ("" = none). Provable = nothing was recorded, or both are valid dates and <now> is the same or later.
# Anything else (date to tag, tag to date, tag to tag, an invalid value, a removal) cannot be compared.
_nyia_pt_cutoff_weaker() {
    [[ -n "$1" ]] || return 1
    [[ "$3" == 1 && -n "$2" ]] || return 0
    _nyia_pt_is_date "$1" && _nyia_pt_is_date "$2" && ! [[ "$2" < "$1" ]] && return 1
    return 0
}

# _nyia_pt_cutoff_last <project> <name> — REPLY = the recorded cutoff ("" = none recorded). 1 = no record
# (never launched with one): nothing to compare with. 2 = a record file is there but does not verify
# (unreadable, altered): the caller asks, it never overwrites it silently.
_nyia_pt_cutoff_last() {
    local aw rc=0
    REPLY=""
    _nyia_pt_side_read "$1" "$2.w" || {
        local pp; pp="$(_nyia_trust_path_peek "$1" "$2.w")" 2>/dev/null || return 1
        [[ -e "$pp" || -L "$pp" ]] && return 2
        return 1
    }
    aw="$REPLY"
    _nyia_pt_payload "cutoff" "$aw" | nyia_trust_record_check "$1" "$2" || rc=$?
    (( rc == 0 )) || return 2
    case "$aw" in set:*) REPLY="${aw#set:}" ;; *) REPLY="" ;; esac
}

# nyia_pt_gate_cutoff <repo> <effective cutoff> — 0 = go on (and the record now holds <cutoff>), 1 = refuse.
nyia_pt_gate_cutoff() {
    local repo="$1" now="$2" name last="" canon="" valid=1 rec="none" lrc=0
    name="$(_nyia_pt_name cutoff "$repo")" || { _nyia_pt_say "cannot name the git history cutoff record of $(nyia_show_config_text "$repo"); refusing to launch."; return 1; }
    if [[ -n "$now" ]]; then
        # Resolve a tag HERE, not in the $(...) below: the cache it fills must live in this shell, so the
        # launch's later tag check sees the sha that was recorded (resolved once per launch).
        _nyia_pt_is_date "$now" || nyia_pt_tag_sha "$repo" "$now" >/dev/null 2>&1 || true
        canon="$(_nyia_pt_cutoff_canon "$repo" "$now")" && rec="set:$canon" || valid=0
    fi
    _nyia_pt_cutoff_last "$repo" "$name" || lrc=$?
    # A parallel launch of the same project (a --reviewer launch starts the session, its screens and its
    # reviewer together) writes the value, then its MAC: read between the two, a sound record looks altered.
    # MEASURED in test_codex_requirement_check. Read again a few times before calling it altered.
    local tries=0
    while (( lrc == 2 && tries < 10 )); do
        sleep 0.2; tries=$((tries + 1)); lrc=0
        _nyia_pt_cutoff_last "$repo" "$name" || lrc=$?
    done
    case "$lrc" in
        0)
            last="$REPLY"
            [[ "$valid" -ne 1 || "$last" != "$canon" ]] || return 0
            if _nyia_pt_cutoff_weaker "$last" "$canon" "$valid"; then _nyia_pt_cutoff_confirm "$repo" "$last" "$now" || return $?; fi
            ;;
        2)
            _nyia_pt_say "the record of the git history cutoff of $(nyia_show_config_text "$repo") does not verify (altered or unreadable)."
            _nyia_pt_cutoff_confirm "$repo" "(unknown)" "$now" || return $?
            ;;
    esac
    # An invalid value is not recorded (the launch refuses it later, at the tag/date check).
    [[ "$valid" -eq 1 ]] || return 0
    # Not recorded yet (or an ok change): remember it. A write that fails must not block a launch that
    # weakens nothing, but it is said once.
    _nyia_pt_approve "$repo" "$name" cutoff "$rec" 2>/dev/null \
        || _nyia_pt_say "could not record the git history cutoff of $(nyia_show_config_text "$repo")"
    return 0
}

# _nyia_pt_cutoff_confirm <repo> <last> <now> — the question (or the refusal when nobody can answer).
_nyia_pt_cutoff_confirm() {
    local shown now="$3"
    shown="$(nyia_show_config_text "$1")"
    [[ -n "$now" ]] || now="(no cutoff)"
    _nyia_pt_say "the git history cutoff of $shown was $(nyia_show_config_text "$2") at your last launch and is now $(nyia_show_config_text "$now")."
    echo "  A container session can write the project config, so a weaker or removed cutoff needs your approval." >&2
    if _nyia_pt_can_ask; then
        _nyia_pt_ask "Launch with the weaker cutoff (more history visible to the box)?" && return 0
        _nyia_pt_say "not launching. Restore the cutoff, or answer y to accept the new one."
        return 1
    fi
    nyia_refuse_no_terminal "git_history_cutoff of $1" "more git history would be visible to the session; to refuse the change, put the old value back" \
        "$(nyia_launch_command "${PROJECT_PATH:-$1}")"
}

# === A PROJECT'S OWN PROTECTION THAT DISAPPEARS (audit 2026-12-23, GUARDS-1) ===
# WHY: a session can delete `network_egress_policy=restrict-local` or `command_mode=safe` from the project config.
# No widening VALUE is left to approve then: the weaker global value simply applies. So the host remembers, per
# project, that the project itself set the protection. The record is one host-private file; its presence says so.

_nyia_pt_kept_name() { _nyia_pt_name keep "$1|${2:-}"; }   # <key> [assistant]

# _nyia_pt_kept <project> <key> [assistant] — 0 when this host remembers that protection.
_nyia_pt_kept() {
    local name path
    name="$(_nyia_pt_kept_name "$2" "${3:-}")" && path="$(_nyia_trust_path_peek "$1" "$name")" || return 1
    [[ -e "$path" || -L "$path" ]]
}

_nyia_pt_forget() { local name; name="$(_nyia_pt_kept_name "$2" "${3:-}")" && _nyia_pt_revoke "$1" "$name"; }

# nyia_pt_gate_protection <ask|note> <project> [assistant]... — records the protections the project sets now. With
# "ask", one that was recorded and no longer applies is asked about: yes forgets it, "no" or no terminal = 1.
nyia_pt_gate_protection() {
    local mode="$1" project="$2" a
    shift 2
    _nyia_pt_protection_one "$mode" "$project" NYIA_NETWORK_EGRESS_POLICY "" || return $?
    for a in "$@"; do
        [[ -z "$a" ]] || _nyia_pt_protection_one "$mode" "$project" NYIA_COMMAND_MODE "$a" || return $?
    done
}

_nyia_pt_protection_one() {
    local mode="$1" project="$2" key="$3" a="$4" r value src strong=0 line name
    if [[ "$key" == NYIA_COMMAND_MODE ]]; then
        line="command_mode=safe"
        r="$(resolve_command_mode "$a" "$project")" || return 1
        value="${r%%$'\t'*}"; [[ "$value" == full ]] || strong=1
    else
        line="network_egress_policy=restrict-local"
        r="$(_resolve_whatsup_config "$key" off "$project")" || return 1
        value="${r%%$'\t'*}"; [[ "$value" != restrict-local ]] || strong=1
    fi
    src="${r#*$'\t'}"
    [[ "$src" != cli-override ]] || return 0      # typed for this launch: the project value does not matter
    if (( strong )); then
        [[ "$src" == project* ]] && ! _nyia_pt_kept "$project" "$key" "$a" || return 0
        name="$(_nyia_pt_kept_name "$key" "$a")" && printf '%s' "$line" | nyia_trust_record_put "$project" "$name" 2>/dev/null \
            || _nyia_pt_say "could not remember that this project sets $line: its removal would not be noticed."
        return 0
    fi
    [[ "$mode" == ask ]] && _nyia_pt_kept "$project" "$key" "$a" || return 0
    # A project value that is weaker than the global one is in use only because the user approved it (the settings
    # gate, just before): that answer covers this too, so it is never asked twice.
    if [[ "$src" == project* && -n "$(nyia_pt_entry "$key" "$value" "$project" "$a")" ]]; then
        _nyia_pt_forget "$project" "$key" "$a"; return 0
    fi
    _nyia_pt_say "this project had $line${a:+ for $a}. That protection is gone: the value is now $(nyia_show_config_text "$value") (source: $(nyia_show_config_text "$src"))."
    echo "  A container session can write the project config. To put it back: nyia config project $line" >&2
    if ! _nyia_pt_can_ask; then
        nyia_refuse_no_terminal "$project/.nyiakeeper/nyia.conf" "the project's own $line is gone; to put it back: nyia config project $line" \
            "$(nyia_launch_command "$project")"
        return $?
    fi
    if _nyia_pt_ask "Launch without $line?"; then
        _nyia_pt_forget "$project" "$key" "$a"
        return 0
    fi
    _nyia_pt_say "not launching. Put the line back, or answer y at the next launch."
    return 1
}

# _nyia_pt_protection_written <project> <rel> <key> <value> — `nyia config project` changed a value: the user's own
# act. What it switches off is forgotten (no question later), what it switches on is remembered at once.
_nyia_pt_protection_written() {
    local project="$1" rel="$2" key="$3" value="$4" a
    local -a as=()
    read -ra as <<< "$NYIA_PT_ASSISTANTS"
    for a in "${as[@]}"; do [[ "$rel" != ".nyiakeeper/$a.conf" ]] || as=("$a"); done
    case "$key=$value" in
        NYIA_NETWORK_EGRESS_POLICY=restrict-local|NYIA_COMMAND_MODE=safe) ;;
        NYIA_NETWORK_EGRESS_POLICY=*) _nyia_pt_forget "$project" "$key" ;;
        NYIA_COMMAND_MODE=*) for a in "${as[@]}"; do _nyia_pt_forget "$project" "$key" "$a"; done ;;
        *) return 0 ;;
    esac
    nyia_pt_gate_protection note "$project" "${as[@]}"
}

# === SETTINGS FILES (nyia.conf, <assistant>.conf, private/ and shared/config/nyia.conf) ===

# _nyia_pt_settings_keys <rel> — the keys a resolver reads from that file (the others are neutral there).
_nyia_pt_settings_keys() {
    case "$1" in
        .nyiakeeper/nyia.conf) echo "NYIA_COMMAND_MODE NYIA_NETWORK_EGRESS_POLICY NYIA_GIT_HISTORY_CUTOFF NYIA_ADDONS_ENABLED" ;;
        *) echo "NYIA_COMMAND_MODE" ;;
    esac
}

# _nyia_pt_text_value <text> <key> — the value parse_config_file would return for <key> (its first line).
_nyia_pt_text_value() {
    local line k v
    while IFS= read -r line || [[ -n "$line" ]]; do
        line="${line#"${line%%[![:space:]]*}"}"; line="${line%"${line##*[![:space:]]}"}"
        [[ "$line" == "$2="* ]] || continue
        v="${line#*=}"
        [[ "$v" =~ \$\( || "$v" =~ \` || "$v" =~ \$\{ ]] && continue   # the parser rejects these lines
        if [[ "$v" =~ ^\"(.*)\"$ ]]; then v="${BASH_REMATCH[1]}"; elif [[ "$v" =~ ^\'(.*)\'$ ]]; then v="${BASH_REMATCH[1]}"; fi
        k="$v"; printf '%s' "$k"; return 0
    done <<< "$1"
    return 1
}

# nyia_pt_settings_w <project> <rel> <text> <assistant>... — canonical W (sorted, unique) of one settings
# file: every value in it that widens against the current baseline, consumed now or shadowed (R2-scope).
# <assistant>.conf is checked for its own assistant only.
nyia_pt_settings_w() {
    local project="$1" rel="$2" text="$3" key v a e
    shift 3
    local -a as=("$@")
    case "$rel" in
        .nyiakeeper/nyia.conf|.nyiakeeper/private/config/nyia.conf|.nyiakeeper/shared/config/nyia.conf) ;;
        .nyiakeeper/*.conf) a="${rel#.nyiakeeper/}"; as=("${a%.conf}") ;;
    esac
    (( ${#as[@]} )) || as=("")
    {
        for key in $(_nyia_pt_settings_keys "$rel"); do
            v="$(_nyia_pt_text_value "$text" "$key")" || continue
            [[ -n "$v" ]] || continue
            for a in "${as[@]}"; do
                e="$(nyia_pt_entry "$key" "$v" "$project" "$a")"
                [[ -n "$e" && "$e" != "!" ]] && printf '%s\n' "$e"
            done
        done
    } | LC_ALL=C sort -u
}

# nyia_pt_settings_rels <assistant>... — every settings file a launch of these assistants reads.
nyia_pt_settings_rels() {
    local a
    for a in "$@"; do [[ -n "$a" ]] && printf '.nyiakeeper/%s.conf\n' "$a"; done
    printf '%s\n' .nyiakeeper/private/config/nyia.conf .nyiakeeper/nyia.conf .nyiakeeper/shared/config/nyia.conf
}

# _nyia_pt_event <event_name> <project> <path> — ALSO record the notice as one machine-log event in the
# host events log (Plan 438 R10). The body is a FIXED sentence: the stderr notice shows the project's
# config values, so its text is never reused. Attributes: the project directory's base name and the path
# relative to the project. Never fatal, never changes the launch.
_nyia_pt_event() {
    local rel="${3#"$2"/}" body
    declare -f nyia_host_event >/dev/null 2>&1 || return 0
    case "$1" in
        trust.file.unsafe) body="a project file was ignored: it is a link, a second hard link, oversized or unreadable" ;;
        *)                 body="a project setting or file was not used: it is not approved on this host" ;;
    esac
    nyia_host_event "$2" WARN "$1" "$body" component=trust "project=${2##*/}" "file=$rel" 2>/dev/null || true
}

# _nyia_pt_notice <path> <line> [<event_name> <project>] — one notice per file per process; with an event
# name and the project, the notice is also recorded as an event (once per notice, like the notice).
_nyia_pt_notice() {
    [[ -n "${_NYIA_PT_NOTICED[$1]+x}" ]] && return 0
    _NYIA_PT_NOTICED[$1]=1
    _nyia_pt_say "$2"
    [[ -n "${3:-}" && -n "${4:-}" ]] && _nyia_pt_event "$3" "$4" "$1"
    return 0
}

# _nyia_pt_list_w <W> <assistant> — the prompt's list: each entry with the host value it overrides.
_nyia_pt_list_w() {
    local e k
    while IFS= read -r e; do
        [[ -n "$e" ]] || continue
        k="${e%%=*}"
        printf '    %s   (host value: %s)\n' "$(nyia_show_config_text "$e")" \
            "$(nyia_show_config_text "$(nyia_pt_baseline "$k" "$2")")" >&2
    done <<< "$1"
}

# nyia_pt_gate_settings <project> <assistant>... — the gate for every settings file of a launch (the first
# assistant is this process's). Reads each file once, caches its bytes and verdict, asks when it may (TTY
# approve -> record; no -> the baseline), else ignores the unapproved values with one notice.
nyia_pt_gate_settings() {
    local project="$1" rel
    shift
    # fd 3: the questions below read the user's answers on stdin.
    while IFS= read -r rel <&3; do
        _nyia_pt_gate_settings_file "$project" "$rel" "$@" || return 1
    done 3< <(nyia_pt_settings_rels "$@")
    nyia_pt_gate_protection ask "$project" "$@"
}

# nyia_pt_gate_member_settings <repo> — the gate for a NON-consolidated workspace member's own
# .nyiakeeper/nyia.conf, the one settings file a member's resolver reads (its git history cutoff; the
# command mode and egress come from the root). Review SF2: run in the launch shell, so a cutoff tag is
# resolved ONCE per repo here and the resolver hook, the W entry and the history code all use that commit
# (the shallow build refuses a tag that moved after it). Asks in a terminal, as for the root (OWNER-1).
nyia_pt_gate_member_settings() {
    local _NYIA_PT_LABEL="$1/.nyiakeeper/nyia.conf"   # the question names the member, not only the rel
    _nyia_pt_gate_settings_file "$1" .nyiakeeper/nyia.conf
}

# _nyia_pt_gate_settings_file <project> <rel> <assistant>... — one settings file: read once, cache its bytes
# and verdict; ask when it may (TTY approve -> record; no -> the baseline), else ignore with one notice.
_nyia_pt_gate_settings_file() {
    local project="$1" rel="$2" path name w state shown
    shift 2
    local -a as=("$@")
    path="$project/$rel"
    shown="$(nyia_show_config_text "${_NYIA_PT_LABEL:-$rel}")"
    _nyia_pt_hook "settings-before-read:$rel"
    if ! _nyia_pt_read "$path"; then
        unset '_NYIA_PT_TEXT[$path]' '_NYIA_PT_STATE[$path]' '_NYIA_PT_AW[$path]'
        [[ -e "$path" || -L "$path" ]] || return 0
        _NYIA_PT_TEXT[$path]=""; _NYIA_PT_STATE[$path]=none; _NYIA_PT_AW[$path]=""   # refused = not set
        return 0
    fi
    local text="$REPLY" cv
    name="$(_nyia_pt_name cfg "$rel")" || return 1
    # A tag cutoff is resolved here, in THIS shell, so W, the resolver hook and the history code all see
    # the one commit (nyia_pt_settings_w runs in a subshell, which would lose the cache).
    if [[ "$rel" == .nyiakeeper/nyia.conf ]] && cv="$(_nyia_pt_text_value "$text" NYIA_GIT_HISTORY_CUTOFF)" \
        && [[ -n "$cv" ]] && ! _nyia_pt_is_date "$cv"; then
        nyia_pt_tag_sha "$project" "$cv" >/dev/null || true
    fi
    w="$(nyia_pt_settings_w "$project" "$rel" "$text" "${as[@]}")"
    _nyia_pt_verify "$project" "$name" "$text" "$w"; state="$REPLY"
    local aw="$_NYIA_PT_LAST_AW"
    # Nothing in the file widens for ANY assistant (not only this launch's): the host's latest state wins,
    # so an old approval is revoked (a peer of another assistant must not revoke what the principal needs).
    if [[ "$state" == none && -z "$(read -ra _all <<< "$NYIA_PT_ASSISTANTS"; nyia_pt_settings_w "$project" "$rel" "$text" "${_all[@]}")" ]]; then
        _nyia_pt_revoke "$project" "$name"
    fi
    if [[ "$state" == unapproved ]] && _nyia_pt_can_ask; then
        _nyia_pt_say "$shown sets values that weaken the protection of your sessions."
        echo "  A container session can write this file. Approve only values you set yourself:" >&2
        _nyia_pt_list_w "$w" "${as[0]:-}"
        if _nyia_pt_ask "Use these values from $shown?" && _nyia_pt_approve "$project" "$name" "$text" "$w"; then
            state=approved; aw="$w"
        else
            state=refused
            _NYIA_PT_NOTICED[$path]=1
            _nyia_pt_say "not using them: the host values apply."
        fi
    elif [[ "$state" == unapproved ]]; then
        state=refused
        _nyia_pt_notice "$path" "ignoring $(nyia_show_config_text "$(tr '\n' ' ' <<< "$w")")from $shown: not approved on this host, the host values apply (launch in a terminal to approve)" trust.config.ignored "$project"
    elif [[ "$state" == approved ]]; then
        _nyia_pt_say "using $(nyia_show_config_text "$(tr '\n' ' ' <<< "$w")")from $shown (approved on this host)"
    fi
    _NYIA_PT_TEXT[$path]="$text"; _NYIA_PT_STATE[$path]="$state"; _NYIA_PT_AW[$path]="$aw"
    return 0
}

# _project_value_allowed <key> <value> <file> <project> [assistant] — THE resolver hook (R2a): 0 = use this
# project value. A narrowing or neutral value always passes; a widening one only when its file is approved
# and the approval covers it. No gate in this process (a host command, `nyia config view`): verified now,
# never asked.
_project_value_allowed() {
    local key="$1" value="$2" file="$3" project="$4" a="${5:-}" e state aw rel
    e="$(nyia_pt_entry "$key" "$value" "$project" "$a")"
    [[ -z "$e" ]] && return 0
    [[ "$e" == "!" ]] && return 1
    state="${_NYIA_PT_STATE[$file]:-}"
    aw="${_NYIA_PT_AW[$file]:-}"
    if [[ -z "$state" ]]; then
        rel="${file#"$project"/}"
        _nyia_pt_read "$file" || return 1
        local text="$REPLY" name w
        name="$(_nyia_pt_name cfg "$rel")" || return 1
        w="$(nyia_pt_settings_w "$project" "$rel" "$text" "$a")"
        _nyia_pt_verify "$project" "$name" "$text" "$w"; state="$REPLY"; aw="$_NYIA_PT_LAST_AW"
    fi
    [[ "$state" == approved ]] && grep -qxF -- "$e" <<< "$aw"
}

# === `nyia config project` WRITES (R5) ===

# nyia_pt_write_project_conf <project> <rel> <key> <value> — the race-safe host write: ONE no-follow read,
# the new content built in memory, a temp in the same dir renamed into place (pinned), then the record of
# exactly the bytes written, ONLY when the file was trusted before the write (no laundering of a value a
# container planted). 1 = not written.
nyia_pt_write_project_conf() {
    local project="$1" rel="$2" key="$3" value="$4" old="" new line found=false trusted=false rc=0
    local path="$project/$rel" dir="${rel%/*}" name w_old w_new canon tmp
    local -a as=()
    read -ra as <<< "$NYIA_PT_ASSISTANTS"
    name="$(_nyia_pt_name cfg "$rel")" || return 1
    _nyia_pt_read "$path" || rc=$?
    case "$rc" in
        0) old="$REPLY" ;;
        2) trusted=true ;;
        *) echo "Error: refusing to write $(nyia_show_config_text "$path"): it is a link, a second hard link or unreadable" >&2; return 1 ;;
    esac
    if [[ "$trusted" != true ]]; then
        w_old="$(nyia_pt_settings_w "$project" "$rel" "$old" "${as[@]}")"
        _nyia_pt_verify "$project" "$name" "$old" "$w_old"
        [[ "$REPLY" == unapproved ]] || trusted=true
    fi
    if [[ "$rc" -eq 2 ]]; then
        new="# Nyia Keeper Configuration"$'\n'"# Generated by: nyia config"$'\n\n'"${key}=\"${value}\""$'\n'
    else
        new=""
        while IFS= read -r line || [[ -n "$line" ]]; do
            if [[ "$found" == false && "$line" == "${key}="* ]]; then line="${key}=\"${value}\""; found=true; fi
            new+="$line"$'\n'
        done <<< "${old%$'\n'}"
        [[ -z "$old" ]] && new=""
        [[ "$found" == true ]] || new+="${key}=\"${value}\""$'\n'
    fi
    nyia_safe_mkdir_under "$project" "$dir" 2>/dev/null || { echo "Error: cannot create $(nyia_show_config_text "$project/$dir") safely" >&2; return 1; }
    tmp="$dir/.nyia-conf-$$-$RANDOM$RANDOM.tmp"
    _nyia_pt_hook "write-after-read"
    printf '%s' "$new" | nyia_safe_write_under "$project" "$tmp" || return 1
    canon="$(nyia_physical_path "$project")" || { rm -f -- "${project:?}/$tmp"; return 1; }
    if ! ( nyia_pinned_cd "$project/$dir" "$canon/$dir" && nyia_rename_nofollow "./${tmp##*/}" "./${rel##*/}" ); then
        rm -f -- "${project:?}/$tmp"
        echo "Error: could not replace $(nyia_show_config_text "$path") safely" >&2
        return 1
    fi
    _nyia_pt_hook "write-after-rename"
    if [[ "$trusted" == true ]]; then
        w_new="$(nyia_pt_settings_w "$project" "$rel" "$new" "${as[@]}")"
        if [[ -n "$w_new" ]]; then
            _nyia_pt_approve "$project" "$name" "$new" "$w_new" \
                || echo "Warning: the change was written but not recorded; the next launch asks about it" >&2
        else
            _nyia_pt_revoke "$project" "$name"   # code review MF2: the old bytes must not stay approved
        fi
    else
        echo "Note: $(nyia_show_config_text "$rel") had values not approved on this host; they stay unapproved, and the next launch in a terminal asks about them." >&2
    fi
    _nyia_pt_protection_written "$project" "$rel" "$key" "$value" || true   # the file is written: never an error now
    return 0
}

# === NETWORK ALLOWLIST (R2-payload row 2) ===

# _nyia_pt_allow_canon <text> <label> — "proto:host:port" per validated entry (host lower-case), in order.
# 1 = a malformed entry (the caller refuses the launch, as the firewall init did before).
_nyia_pt_allow_canon() {
    local out p h n
    out="$(_egress_parse_list "$1" "$2")" || return 1
    while IFS=' ' read -r p h n; do
        [[ -n "$p" ]] || continue
        printf '%s:%s:%s\n' "$p" "$(printf '%s' "$h" | tr '[:upper:]' '[:lower:]')" "$n"
    done <<< "$out"
}

# nyia_pt_effective_allowlist <project> — the allowlist the firewall gets: the global entries, plus the
# entries of each project list that are approved (or already global). Prints "proto:host:port,..."
# (validated, no spaces). 1 = refuse the launch (a malformed list, as before).
nyia_pt_effective_allowlist() {
    local project="$1" config_home="${NYIA_CONFIG_HOME:-${HOME}/.config/nyiakeeper/config}"
    local g="" rel path text e w name state out="" rc
    if ! declare -f _egress_parse_list >/dev/null 2>&1; then
        source "$(dirname "${BASH_SOURCE[0]}")/egress-firewall.sh" 2>/dev/null || true
    fi
    declare -f _egress_parse_list >/dev/null 2>&1 || { _nyia_pt_say "refusing to launch: the egress allowlist library is missing"; return 1; }
    if [[ -f "$config_home/network-allow.conf" ]]; then
        g="$(_nyia_pt_allow_canon "$(cat -- "$config_home/network-allow.conf")" "$config_home/network-allow.conf")" || return 1
    fi
    out="$g"
    for rel in .nyiakeeper/network-allow.conf .nyiakeeper/private/network-allow.conf; do
        path="$project/$rel"
        rc=0; _nyia_pt_read_under "$project" "$rel" || rc=$?
        (( rc == 2 )) && continue
        (( rc == 0 )) || { _nyia_pt_notice "$path" "ignoring $(nyia_show_config_text "$rel"): a link, a second hard link, oversized or unreadable" trust.file.unsafe "$project"; continue; }
        text="$REPLY"
        local mine
        mine="$(_nyia_pt_allow_canon "$text" "$path")" || return 1
        w="$(while IFS= read -r e; do [[ -n "$e" ]] && ! grep -qxF -- "$e" <<< "$g" && printf '%s\n' "$e"; done <<< "$mine" | LC_ALL=C sort -u)"
        name="$(_nyia_pt_name allow "$rel")" || return 1
        _nyia_pt_verify "$project" "$name" "$text" "$w"; state="$REPLY"
        [[ "$state" == none ]] && _nyia_pt_revoke "$project" "$name"   # nothing beyond the global list now
        if [[ "$state" == unapproved ]] && _nyia_pt_can_ask; then
            _nyia_pt_say "$rel opens these local network destinations to your session (a container session can write this file):"
            _nyia_pt_show "$w"
            if _nyia_pt_ask "Allow them?" && _nyia_pt_approve "$project" "$name" "$text" "$w"; then
                state=approved
            else
                _nyia_pt_say "not opening them."
                _NYIA_PT_NOTICED[$path]=1
            fi
        elif [[ "$state" == unapproved ]]; then
            _nyia_pt_notice "$path" "ignoring the entries of $(nyia_show_config_text "$rel") that the global list lacks: not approved on this host (launch in a terminal to approve)" trust.config.ignored "$project"
        fi
        [[ "$state" == unapproved ]] && continue
        out+="${out:+$'\n'}$mine"
    done
    printf '%s' "$out" | LC_ALL=C sort -u | tr '\n' ',' | sed 's/,$//'
}

# === exclusions.conf (R2a sequence rule, R2-payload row 3) ===

# _nyia_pt_excl_lines <text> — the pattern lines, trimmed, in order (comments and blank lines dropped).
_nyia_pt_excl_lines() {
    local line
    while IFS= read -r line || [[ -n "$line" ]]; do
        line="${line#"${line%%[![:space:]]*}"}"; line="${line%"${line##*[![:space:]]}"}"
        [[ -z "$line" || "$line" == "#"* ]] && continue
        printf '%s\n' "$line"
    done <<< "$1"
}

# nyia_pt_excl_compare <approved lines> <new lines> — NARROWING (0) when the approved lines appear in the new
# file in the same order, unchanged, and every other line is a plain pattern. _NYIA_PT_ADDED = the added
# lines, _NYIA_PT_ADDED_PLAIN = the added plain ones.
nyia_pt_excl_compare() {
    local -a a=() n=() a0=()
    local i j=0 rc=0 l
    _NYIA_PT_ADDED=""; _NYIA_PT_ADDED_PLAIN=""; _NYIA_PT_KEPT=""
    [[ -n "$1" ]] && mapfile -t a0 <<< "$1"
    [[ -n "$2" ]] && mapfile -t n <<< "$2"
    # Removing an approved `!` line only hides more (an override only ever un-hides): narrowing (code review
    # MF3). Those lines are dropped from the approved sequence before the order check.
    for l in ${a0[@]+"${a0[@]}"}; do
        [[ "$l" == "!"* ]] && ! printf '%s\n' ${n[@]+"${n[@]}"} | grep -qxF -- "$l" && continue
        a+=("$l"); _NYIA_PT_KEPT+="$l"$'\n'
    done
    for (( i = 0; i < ${#n[@]}; i++ )); do
        if (( j < ${#a[@]} )) && [[ "${n[i]}" == "${a[j]}" ]]; then j=$((j + 1)); continue; fi
        _NYIA_PT_ADDED+="${n[i]}"$'\n'
        if [[ "${n[i]}" == "!"* ]]; then rc=1; else _NYIA_PT_ADDED_PLAIN+="${n[i]}"$'\n'; fi
    done
    (( j == ${#a[@]} )) || rc=1
    return "$rc"
}

# nyia_pt_gate_exclusions <base> [launch|record|check] — the gate for <base>/.nyiakeeper/exclusions.conf.
#   launch: REPLY = a host-private snapshot of the content the scan must use (approved, or the most hiding
#           fallback); auto-records a narrowing change; may ask.
#   record: the same decision for a nested project's conf (recorded for its own launches), no snapshot.
#   check:  no write, no question (`nyia exclusions list`): REPLY = the snapshot content's file.
# 1 = refuse (the conf cannot be read safely).
nyia_pt_gate_exclusions() {
    local base="$1" mode="${2:-launch}" rel=".nyiakeeper/exclusions.conf" name text copy="" pair=none rc=0
    local n a effective approve=false
    REPLY=""
    _nyia_pt_hook "excl-before-read:$base"
    _nyia_pt_read_under "$base" "$rel" $(( ${EXCLUSION_CONF_MAX_BYTES:-131072} + 1 )) || rc=$?
    _nyia_probe_nofollow_writer
    if (( rc == 1 )) && [[ "$_NYIA_NOFOLLOW_WRITER" == none && -f "$base/$rel" && ! -L "$base/$rel" ]]; then
        # A host with no no-follow tool (Plan 373 phase A keeps it working): the control-path guard already
        # refused a link, a FIFO and a second hard link here; read it as the scan did before.
        local _raw
        _raw="$(cat -- "$base/$rel"; printf x)" && { REPLY="${_raw%x}"; rc=0; }
    fi
    if (( rc == 1 )); then
        _nyia_pt_say "refusing to launch: $(nyia_show_config_text "$base/$rel") cannot be read safely"
        return 1
    fi
    text="$REPLY"
    name="$(_nyia_pt_name excl "$rel")" || return 1
    local crc=0 rrc=0
    _nyia_pt_side_read "$base" "$name.copy" || crc=1
    copy="$REPLY"
    if (( crc == 0 )); then
        printf '%s' "$copy" | nyia_trust_record_check "$base" "$name" || rrc=$?
        if (( rrc == 0 )); then pair=verified; else pair=broken; fi
    else
        printf '' | nyia_trust_record_check "$base" "$name" >/dev/null 2>&1 || rrc=$?
        (( rrc == 2 )) || pair=broken   # a record with no copy (or unreadable): a half is missing
    fi
    n="$(_nyia_pt_excl_lines "$text")"
    a=""; [[ "$pair" == verified ]] && a="$(_nyia_pt_excl_lines "$copy")"
    if [[ "$pair" != broken ]] && nyia_pt_excl_compare "$a" "$n"; then
        effective="$text"
        [[ "$pair" == verified && "$copy" == "$text" ]] || approve=true
    else
        nyia_pt_excl_compare "$a" "$n" || true
        local shown; shown="$(nyia_show_config_text "$base/$rel")" || true
        if [[ "$mode" != check ]] && _nyia_pt_can_ask; then
            _nyia_pt_say "$shown changed in a way that shows more files to your sessions."
            if [[ "$pair" == broken ]]; then
                echo "  Its approved copy on this host is missing or does not match its record. Its '!' lines:" >&2
                _nyia_pt_show "$(grep '^!' <<< "$n")"
            elif [[ -z "$a" ]]; then
                echo "  It has '!' lines (they make hidden files visible) that this host never approved:" >&2
                _nyia_pt_show "$(grep '^!' <<< "$n")"
            else
                echo "  A container session can write this file. Changes since your last approval:" >&2
                _nyia_pt_show "$(diff <(printf '%s\n' "$a") <(printf '%s\n' "$n") | grep '^[<>]' | sed 's/^</removed:/; s/^>/added:  /')"
            fi
            if _nyia_pt_ask "Use the file as it is now?"; then effective="$text"; approve=true; fi
        fi
        if [[ "$approve" != true ]]; then
            # Confidentiality first: the most hiding of the two (R2a).
            if [[ "$pair" == verified ]]; then
                effective="$_NYIA_PT_KEPT$_NYIA_PT_ADDED_PLAIN"
            else
                effective="$(grep -v '^!' <<< "$n")"
            fi
            [[ "$mode" == check ]] || _nyia_pt_notice "$base/$rel" "not using the '!' lines, removed or moved lines of $shown: not approved on this host, the previous approved content (or the plain patterns) apply (launch in a terminal to approve)" trust.config.ignored "$base"
        fi
    fi
    if [[ "$approve" == true && "$mode" != check ]]; then
        # Copy first (temp + rename), then the record: a crash between leaves a mismatch, never approval.
        if printf '%s' "$text" | _nyia_pt_side_write "$base" "$name.copy"; then
            printf '%s' "$text" | nyia_trust_record_put "$base" "$name" || print_verbose "exclusions approval not recorded for $base"
        fi
    fi
    [[ "$mode" == record ]] && return 0
    _nyia_pt_excl_snapshot "$base" "$effective" "$mode"
}

# nyia_pt_record_exclusions <base> <bytes> — a HOST command (`nyia exclusions lockdown`) just wrote these
# bytes: record them as approved (R5's rule for the user's own change). Copy first, then the record.
nyia_pt_record_exclusions() {
    local name
    name="$(_nyia_pt_name excl .nyiakeeper/exclusions.conf)" || return 1
    printf '%s' "$2" | _nyia_pt_side_write "$1" "$name.copy" || return 1
    printf '%s' "$2" | nyia_trust_record_put "$1" "$name"
}

# _nyia_pt_excl_snapshot <base> <content> <mode> — REPLY = a host-private file holding <content>, one per
# launch (review SF4: a principal and its peers scan at the same time). The caller removes it.
_nyia_pt_excl_snapshot() {
    local f
    if [[ "$3" == check ]]; then
        f="$(mktemp)" || return 1
        printf '%s' "$2" > "$f" || return 1
    elif local _sn="excl-effective.$$.$RANDOM$RANDOM.conf" _td \
        && { _td="$(_nyia_trust_path "$1" x 2>/dev/null)" && find "${_td%/x}" -maxdepth 1 -name 'excl-effective.*.conf' \
                -mmin +60 -exec rm -f {} + 2>/dev/null; true; } \
        && printf '%s' "$2" | _nyia_pt_side_write "$1" "$_sn" 2>/dev/null \
        && f="$(_nyia_trust_path "$1" "$_sn")"; then
        :
    else
        # No usable state dir or no no-follow writer: a private temp keeps the launch going (the cache is
        # skipped the same way); the content is what was verified.
        f="$(mktemp)" || return 1
        printf '%s' "$2" > "$f" || return 1
    fi
    REPLY="$f"
}

# nyia_pt_nested_nyia_dirs <base> — every undeclared nested project below <base> (a dir holding its own
# .nyiakeeper/), as a path relative to <base>, NUL-terminated. The dependency dirs are not entered (as the
# standard scan). OWNER-3: their control files get the root's protections in-container.
nyia_pt_nested_nyia_dirs() {
    local base="$1" m depth
    depth=$(( ${EXCLUSION_MAX_DEPTH:-${EXCLUSION_DEFAULT_MAX_DEPTH:-99}} + 1 ))     # no constant loaded: look deeper, never less
    while IFS= read -r -d '' m; do
        m="${m#"$base"/}"
        [[ "$m" == */.nyiakeeper ]] || continue
        printf '%s\0' "${m%/.nyiakeeper}"
    done < <(find "$base" -mindepth 2 -maxdepth "$depth" \( -name node_modules -o -name vendor -o -name site-packages \
        -o -name __pycache__ -o -name .venv -o -name venv -o -name target -o -name .git \) -prune \
        -o -type d -name .nyiakeeper -print0 -prune 2>/dev/null)
}

# === OVERLAYS, project and user (OWNER-4, R4b) ===

# nyia_pt_gate_overlay <project> <assistant> — REPLY = a host-private copy of the verified project overlay
# Dockerfile (the build reads only that copy). An unapproved one shows the diff against the last approved
# copy (or the whole file) and asks; no terminal or "no" = 1 (not built).
nyia_pt_gate_overlay() {
    local rel=".nyiakeeper/$2/overlay/Dockerfile"
    _nyia_pt_gate_overlay_file "$1" "$rel" "$rel" "the project overlay" "this project overlay"
}

# nyia_pt_gate_user_overlay <assistant> — the same for the user's own overlay, used by every project. WHY: its
# folder is the assistant's shared config folder, which every session can write (audit 2026-12-23, PATHS-1).
# The record is kept for that folder, in the same host-only state dir as a project's.
# shellcheck disable=SC2088  # the ~ is text shown to the user, not a path to open
nyia_pt_gate_user_overlay() {
    _nyia_pt_gate_overlay_file "$HOME/.config/nyiakeeper/$1" overlay/Dockerfile \
        "~/.config/nyiakeeper/$1/overlay/Dockerfile" "your personal overlay" "this personal overlay, for all your projects"
}

# _nyia_pt_gate_overlay_file <base> <rel> <shown path> <what> <question> — the gate of both overlays.
_nyia_pt_gate_overlay_file() {
    local base="$1" rel="$2" shown="$3" what="$4" ask="$5" name text rc=0 copy="" tmp
    REPLY=""
    _nyia_pt_read_under "$base" "$rel" 1048576 || rc=$?
    (( rc == 0 )) || { _nyia_pt_say "cannot read $what $(nyia_show_config_text "$base/$rel") safely (a link, a second hard link, over 1 MiB or unreadable)"; return 1; }
    text="$REPLY"
    name="$(_nyia_pt_name overlay "$rel")" || return 1
    rc=0; printf '%s' "$text" | nyia_trust_record_check "$base" "$name" || rc=$?
    _nyia_pt_hook "overlay-after-check"
    if (( rc != 0 )); then
        _nyia_pt_say "$what $shown is not approved on this host. A container session can write it; its RUN steps run when the image builds."
        local crc=0
        _nyia_pt_side_read "$base" "$name.copy" || crc=1
        copy="$REPLY"
        if (( crc == 0 )) && printf '%s' "$copy" | nyia_trust_record_check "$base" "$name" 2>/dev/null; then :; else copy=""; crc=1; fi
        if (( crc == 0 )); then
            echo "  Changes since your last approval:" >&2
            _nyia_pt_show "$(diff <(printf '%s' "$copy") <(printf '%s' "$text") | grep '^[<>]' | sed 's/^</removed:/; s/^>/added:  /')"
        else
            echo "  The whole file:" >&2
            _nyia_pt_show "$text"
        fi
        _NYIA_PT_ASK=1
        if ! { _nyia_pt_can_ask && _nyia_pt_ask "Build with $ask?"; }; then
            _nyia_pt_say "not building: $what is not approved (run the build in a terminal to approve it)."
            return 1
        fi
        printf '%s' "$text" | _nyia_pt_side_write "$base" "$name.copy" \
            && printf '%s' "$text" | nyia_trust_record_put "$base" "$name" \
            || { _nyia_pt_say "could not record the approval; not building."; return 1; }
    fi
    tmp="$(mktemp)" || return 1
    printf '%s' "$text" > "$tmp" || { rm -f -- "$tmp"; return 1; }
    REPLY="$tmp"
}

# nyia_pt_overlay_state <assistant> [project] — REPLY = the approval of the personal overlay, or of the project's
# with <project>, in words for --status. Reads only: nothing is asked, recorded or built.
nyia_pt_overlay_state() {
    local base="$HOME/.config/nyiakeeper/$1" rel=overlay/Dockerfile name text rc=0
    [[ -z "${2:-}" ]] || { base="$2"; rel=".nyiakeeper/$1/overlay/Dockerfile"; }
    _nyia_pt_read_under "$base" "$rel" 1048576 \
        || { REPLY="refused (a link, a second hard link, over 1 MiB or unreadable): a build stops"; return 0; }
    text="$REPLY"
    name="$(_nyia_pt_name overlay "$rel")" || return 1
    printf '%s' "$text" | nyia_trust_record_check "$base" "$name" 2>/dev/null || rc=$?
    case "$rc" in
        0) REPLY="approved" ;;
        1) REPLY="changed since your approval (the next build asks)" ;;
        *) REPLY="not approved (the next build asks)" ;;
    esac
}

# === PROJECT ROLE FILES (Plan 436 R10-R12) ===

# _nyia_pt_role_name <role> — the record name of the project role file .nyiakeeper/roles/<role>.md.
_nyia_pt_role_name() { _nyia_pt_name role ".nyiakeeper/roles/$1.md"; }

# nyia_pt_role_has_record <project> <role> — 0 when this host holds a record for that project role file.
# Looks at the record's own path only: the role file is not opened and nothing is created.
nyia_pt_role_has_record() {
    local name path
    name="$(_nyia_pt_role_name "$2")" || return 1
    path="$(_nyia_trust_path_peek "$1" "$name")" || return 1
    [[ -f "$path" && ! -L "$path" ]]
}

# _nyia_pt_role_show_change <project> <record name> <copy> — what the user is asked to approve: the lines
# that changed since the last approved copy when that copy still matches its record, else the whole file.
_nyia_pt_role_show_change() {
    local project="$1" name="$2" file="$3" old_path old=""
    if old_path="$(_nyia_trust_path_peek "$project" "$name.copy")" && old="$(mktemp)" \
        && nyia_safe_read_file "$old_path" > "$old" 2>/dev/null \
        && nyia_trust_record_check "$project" "$name" < "$old" 2>/dev/null; then
        echo "  Changes since your last approval:" >&2
        _nyia_pt_show "$(diff -- "$old" "$file" | grep '^[<>]' | sed 's/^</removed:/; s/^>/added:  /')"
    else
        echo "  The whole file:" >&2
        _nyia_pt_show "$(cat -- "$file")"
    fi
    [[ -z "$old" ]] || rm -f -- "$old"
}

# nyia_pt_gate_role <project> <role> <copy> [launch|check] — the gate for the project role file
# .nyiakeeper/roles/<role>.md. A session can write that file, and it would become the role of the NEXT
# session: it is used only when this host approved its exact bytes (the record, plus a host-private copy
# of the approved bytes for the next diff).
# <copy> = the host-private copy the launcher made in its ONE read of the file (nyia_role_read). The
# record, the diff and the composer all use those bytes; the source is never opened here. "" = the file is
# gone: its record is revoked, so a later restore of the old bytes is asked again (as _nyia_pt_revoke).
# Unapproved (new or changed): at a terminal, the change is shown and "Use this project role?" is asked;
# "no" or no terminal = not used, with one notice. NEVER fatal, unlike the overlay gate: 1 = not usable at
# the project level, and the caller goes on to the global, then the built-in role of that name.
# check (--status): no question, no notice, no write.
nyia_pt_gate_role() {
    local project="$1" role="$2" file="${3:-}" mode="${4:-launch}"
    local rel=".nyiakeeper/roles/$2.md" name rc=0 shown
    name="$(_nyia_pt_role_name "$role")" || return 1
    if [[ -z "$file" ]]; then
        [[ "$mode" == check ]] || _nyia_pt_revoke "$project" "$name"
        return 1
    fi
    [[ -f "$file" && ! -L "$file" ]] || return 1
    nyia_trust_record_check "$project" "$name" < "$file" || rc=$?
    _nyia_pt_hook "role-after-check:$role"
    (( rc == 0 )) && return 0
    [[ "$mode" == check ]] && return 1
    shown="$(nyia_show_config_text "$rel")"
    if ! _nyia_pt_can_ask; then
        _nyia_pt_notice "$project/$rel" "not using the project role file $shown: not approved on this host (launch in a terminal to approve it)" trust.config.ignored "$project"
        return 1
    fi
    _nyia_pt_say "the project role file $shown is not approved on this host. A container session can write it, and it sets the role of your next sessions in this project."
    _nyia_pt_role_show_change "$project" "$name" "$file"
    _NYIA_PT_NOTICED[$project/$rel]=1
    if ! _nyia_pt_ask "Use this project role?"; then
        _nyia_pt_say "not using it."
        return 1
    fi
    # Copy first (temp + rename), then the record: a crash between leaves a mismatch, never an approval.
    if _nyia_pt_side_write "$project" "$name.copy" < "$file" && nyia_trust_record_put "$project" "$name" < "$file"; then
        return 0
    fi
    _nyia_pt_say "could not record the approval; not using the project role file."
    return 1
}

# nyia_pt_overlay_hint <dockerfile> — the one hint line when a failed overlay build has a local COPY/ADD
# (no build context since Plan 388; COPY --from=<image> and remote ADD URLs still work).
nyia_pt_overlay_hint() {
    local -x LC_ALL=C
    grep -Eiq '^[[:space:]]*(COPY|ADD)[[:space:]]' "$1" 2>/dev/null || return 0
    grep -Ei '^[[:space:]]*(COPY|ADD)[[:space:]]' "$1" | grep -Eiv -- '--from=|[[:space:]](https?|git)://' | grep -q . || return 0
    echo "Nyia Keeper: overlays are built without a build context (Plan 388): COPY/ADD of local files is not supported; download in a RUN step instead (COPY --from=<image> and remote ADD URLs still work)" >&2
}
