#!/bin/bash
# SPDX-License-Identifier: AGPL-3.0-or-later OR Proprietary
# Plan 400: a hook planted by a session in an assistant's config runs in the next session, in any
# project when the config is the shared one. Nyia fingerprints the hook settings on the host: new or
# changed hooks are shown and need a yes at launch; your own hooks keep working once approved.
# WHY not a lock: "nyia is a tool, not a user's prison" (D-20261015-369d-owner-answers).
# WHY these files are read no-follow on the host: the box can write them.

NYIA_AHT_FILE_MAX=1048576
NYIA_AHT_LINES_SHOWN=60
NYIA_AHT_LINE_WIDTH=160

# _nyia_aht_json_hooks — stdin JSON; prints the top-level "hooks" value. A key holding a backslash
# is printed too: "hooks" is the same key to a JSON parser. Status 3: not parseable.
_nyia_aht_json_hooks() {
    LC_ALL=C awk '
    BEGIN { RS = "\001" }
    { s = s $0 }
    END {
        n = length(s); d = 0; str = 0; val = 0; closed = 0
        for (i = 1; i <= n; i++) {
            c = substr(s, i, 1)
            if (str) {
                if (c == "\\") { i++; esc = 1; continue }
                if (c == "\"") { str = 0; if (d == 1 && !val) { key = substr(s, ks, i - ks); kesc = esc } }
                continue
            }
            if (c == "\"") { str = 1; ks = i + 1; esc = 0; continue }
            if (d == 0 && c !~ /[ \t\r\n{]/) exit_bad = 1
            if (d == 1 && c == ":" && !val) { val = 1; vs = i + 1; continue }
            if (d == 1 && val && (c == "," || c == "}")) { emit(); val = 0 }
            if (c == "{" || c == "[") d++
            if (c == "}" || c == "]") { d--; if (d < 0) exit_bad = 1; if (d == 0) closed = 1 }
            if (closed) break
        }
        if (exit_bad || str || !closed) exit 3
    }
    function emit() { if (key == "hooks" || kesc) print key ": " substr(s, vs, i - vs) }
    '
}

# _nyia_aht_toml_hooks — stdin TOML; prints the hook tables and top-level hook keys, not
# [hooks.state]. WHY not the state: it only says Codex already trusts a hook, and a new hook always
# changes the tables; Codex itself rewrites it when you pick "Trust all". WHY it tracks strings and
# arrays: a "[x]" line inside either is not a header, and a value can span lines. A header or
# top-level key holding a backslash is printed: "hooks" is the same name to a TOML parser.
_nyia_aht_toml_hooks() {
    LC_ALL=C awk '
    BEGIN { top = 1; ml = ""; depth = 0; q = sprintf("%c", 39); kept = 0 }
    function scan(l, n, i, c, t, str) {
        n = length(l); str = ""
        for (i = 1; i <= n; i++) {
            c = substr(l, i, 1); t = substr(l, i, 3)
            if (ml != "") { if (ml == "b" && c == "\\") { i++; continue }
                if ((ml == "b" && t == "\"\"\"") || (ml == "l" && t == q q q)) { ml = ""; i += 2 }
                continue }
            if (str != "") { if (str == "b" && c == "\\") { i++; continue }
                if ((str == "b" && c == "\"") || (str == "l" && c == q)) str = ""
                continue }
            if (t == "\"\"\"") { ml = "b"; i += 2; continue }
            if (t == q q q) { ml = "l"; i += 2; continue }
            if (c == "\"") { str = "b"; continue }
            if (c == q) { str = "l"; continue }
            if (c == "#") break
            if (c == "[" || c == "{") depth++
            if (c == "]" || c == "}") depth--
        }
    }
    {
        sub(/\r$/, "")
        if (ml != "" || depth > 0) { if (kept) print; scan($0); next }
        if ($0 ~ /^[ \t]*\[/) {
            h = $0; sub(/#.*$/, "", h); gsub(/[][ \t"]/, "", h); gsub(q, "", h); top = 0
            keep = (index(h, "\\") > 0 || ((h == "hooks" || h ~ /^hooks\./) && h !~ /^hooks\.state(\.|$)/))
            if (keep) print
            next
        }
        kept = keep || (top && ($0 ~ /^[ \t]*["\047]?hooks["\047]?[ \t]*[.=]/ || $0 ~ /^[^=]*\\[^=]*=/))
        if (kept) print
        scan($0)
    }
    '
}

# _nyia_aht_extract <root> <rel> <json|toml> — prints what this file sets, each line prefixed by
# nothing; one "could not inspect" line when it exists but cannot be read safely.
_nyia_aht_extract() {
    local content
    [[ -e "$1/$2" || -L "$1/$2" ]] || return 0
    if ! content="$(nyia_safe_read_control_under "$1" "$2" "$NYIA_AHT_FILE_MAX")"; then
        echo "could not inspect (a link, unreadable, or too large)"
        return 0
    fi
    [[ "$content" =~ [^[:space:]] ]] || return 0
    if [[ "$3" == json ]]; then
        _nyia_aht_json_hooks <<<"$content" || echo "could not inspect (not valid JSON)"
    else
        _nyia_aht_toml_hooks <<<"$content"
    fi
}

# _nyia_aht_sources <assistant> <global|project> — "rel kind" lines. Nothing for an assistant whose
# hooks were not measured.
_nyia_aht_sources() {
    case "$1:$2" in
        claude:global)  echo "settings.json json" ;;
        claude:project) printf '%s\n' ".claude/settings.json json" ".claude/settings.local.json json" ;;
        codex:global)   printf '%s\n' "hooks.json json" "config.toml toml" ;;
        codex:project)  printf '%s\n' ".codex/hooks.json json" ".codex/config.toml toml" ;;
    esac
}

# _nyia_aht_snapshot <assistant> <scope> <root> — sets NYIA_AHT_SNAPSHOT: every file with hooks, its
# name then its settings. Empty = no hooks.
# Plan 389: a protected global file is read from its host-owned copy (what the session sees), under
# the same name, so an approval given before the protection still matches.
_nyia_aht_snapshot() {
    local rel kind found src
    NYIA_AHT_SNAPSHOT=""
    while read -r rel kind; do
        [[ -n "$rel" ]] || continue
        src="$3"
        if [[ "$2" == global ]] && declare -f nyia_pc_source_root >/dev/null 2>&1; then
            src="$(nyia_pc_source_root "$1" "$3" "$rel")" || src="$3"
        fi
        found="$(_nyia_aht_extract "$src" "$rel" "$kind")"
        [[ -n "$found" ]] && NYIA_AHT_SNAPSHOT+="$3/$rel:"$'\n'"$found"$'\n'
    done < <(_nyia_aht_sources "$1" "$2")
    return 0
}

# _nyia_aht_print_snapshot — one safe line per piece. WHY fold before the cut: compact JSON is one
# long line, and the command must be visible. Over the cap the prompt says so.
_nyia_aht_print_snapshot() {
    local line total=0
    while IFS= read -r line; do
        total=$((total + 1))
        (( total > NYIA_AHT_LINES_SHOWN )) && continue
        printf '  %s\n' "$(_nyia_ges_value_for_display "$line")" >&2
    done < <(printf '%s' "$NYIA_AHT_SNAPSHOT" | LC_ALL=C fold -b -w "$NYIA_AHT_LINE_WIDTH")
    (( total <= NYIA_AHT_LINES_SHOWN )) || echo "  ... and $((total - NYIA_AHT_LINES_SHOWN)) more lines: read the file before you answer." >&2
}

# _nyia_aht_can_ask — both ends are a terminal. A seam for the tests.
# Plan 386: one shared test (lib/cli-parser.sh nyia_terminal_can_ask): an unattended run never prompts, terminal or not.
_nyia_aht_can_ask() { if declare -F nyia_terminal_can_ask >/dev/null 2>&1; then nyia_terminal_can_ask; else [[ -t 0 && -t 2 ]]; fi; }

# _nyia_aht_approve <record root> <record name> — show, ask in a terminal, refuse without one.
_nyia_aht_approve() {
    local answer=""
    echo "Nyia Keeper: these assistant hooks are new or changed since you last approved them. They run commands in your sessions:" >&2
    _nyia_aht_print_snapshot
    if ! _nyia_aht_can_ask; then
        nyia_refuse_no_terminal "the assistant hooks listed above" "they run commands in your sessions, and they are new or changed since you last approved them" \
            "$(nyia_launch_command "${PROJECT_PATH:-$PWD}")"
        return $?
    fi
    printf 'Did you set these, and do you trust them? [y/N] ' >&2
    IFS= read -r answer || answer=""
    case "$answer" in y|Y|yes|YES|Yes) ;; *) echo "Refused: nothing was started. Remove what you did not set, then launch again." >&2; return 1 ;; esac
    # WHY no record: the fingerprint of a file Nyia could not read says nothing about its next content.
    if [[ "$NYIA_AHT_SNAPSHOT" == *"could not inspect"* ]]; then
        echo "Nyia Keeper: a file could not be inspected, so this launch will ask again next time." >&2
        return 0
    fi
    nyia_trust_record_put "$1" "$2" <<<"$NYIA_AHT_SNAPSHOT" && return 0
    echo "Nyia refuses to start: the approval could not be recorded." >&2
    return 1
}

# _nyia_aht_gate_scope <assistant> <scope> <root> — equal = silent. No hooks = silent, nothing to run.
_nyia_aht_gate_scope() {
    local name="assistant-hooks-$2-$1" rc=0
    _nyia_aht_snapshot "$1" "$2" "$3"
    nyia_trust_record_check "$3" "$name" <<<"$NYIA_AHT_SNAPSHOT" || rc=$?
    [[ "$rc" -ne 0 ]] || return 0
    if [[ -z "$NYIA_AHT_SNAPSHOT" ]]; then
        nyia_trust_record_put "$3" "$name" <<<"$NYIA_AHT_SNAPSHOT" || true
        return 0
    fi
    if [[ "$rc" -eq 3 ]]; then
        echo "Nyia refuses to start: the approval record for these assistant hooks could not be checked:" >&2
        _nyia_aht_print_snapshot
        return 1
    fi
    _nyia_aht_approve "$3" "$name"
}

# nyia_assistant_hook_gate <assistant> <global config dir> <project> — before the container starts.
nyia_assistant_hook_gate() {
    # WHY not an attached reviewer: it has no terminal, runs its CLI with user config and hooks
    # ignored (docs/MESH.md), and its session asked nothing of the user.
    [[ "${NYIA_MESH_PEER:-}" != 1 ]] || return 0
    NYIA_AHT_ASSISTANT="$1"; NYIA_AHT_GLOBAL="$2"
    [[ -n "$(_nyia_aht_sources "$1" global)" ]] || return 0
    _nyia_aht_gate_scope "$1" global "$2" || return $?
    _nyia_aht_gate_scope "$1" project "$3"
}

# nyia_assistant_hook_gate_shared <assistant> <global config dir> — for the login container, which
# has no project but runs the CLI with the shared config.
nyia_assistant_hook_gate_shared() {
    [[ -n "$(_nyia_aht_sources "$1" global)" ]] || return 0
    _nyia_aht_gate_scope "$1" global "$2"
}

# _nyia_aht_end_scope <assistant> <scope> <root> — warn only: the record stays, so the next launch asks.
_nyia_aht_end_scope() {
    local name="assistant-hooks-$2-$1" rc=0
    _nyia_aht_snapshot "$1" "$2" "$3"
    nyia_trust_record_check "$3" "$name" <<<"$NYIA_AHT_SNAPSHOT" || rc=$?
    [[ "$rc" -ne 0 && -n "$NYIA_AHT_SNAPSHOT" ]] || return 0
    echo "" >&2
    echo "Nyia Keeper: WARNING: during this session, assistant hooks changed. The next launch will ask:" >&2
    _nyia_aht_print_snapshot
}

# nyia_assistant_hook_session_end <project> — after the session, using what the launch gate saw.
nyia_assistant_hook_session_end() {
    [[ -n "${NYIA_AHT_ASSISTANT:-}" && -n "$(_nyia_aht_sources "$NYIA_AHT_ASSISTANT" global)" ]] || return 0
    _nyia_aht_end_scope "$NYIA_AHT_ASSISTANT" global "$NYIA_AHT_GLOBAL" || true
    _nyia_aht_end_scope "$NYIA_AHT_ASSISTANT" project "$1" || true
}
