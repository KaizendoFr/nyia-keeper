#!/usr/bin/env bash
# SPDX-License-Identifier: AGPL-3.0-or-later OR Proprietary
# Copyright (c) 2024 Nyia Keeper Contributors
#
# Plan 461: `nyia audit show|verify|status|stop`. Host only; sourced by BOTH dispatchers (bin/nyia and the
# generated runtime nyia), after common-functions.sh. `show` and `verify` run in the collector image on a COPY of
# the log, under the host lock, so they never change the volume and see a log that is not being written.
# Plan 493: the outside writer of the stream `automate` takes no lock: its socket is taken away for the copy.

_NYIA_AUDIT_CMD_DIR="$(dirname "${BASH_SOURCE[0]}")"
declare -f nyia_audit_with_lock >/dev/null 2>&1 || source "$_NYIA_AUDIT_CMD_DIR/audit-collector.sh"
declare -f nyia_audit_status_json >/dev/null 2>&1 || source "$_NYIA_AUDIT_CMD_DIR/contract-audit.sh"

_audit_err() { printf 'nyia audit: %s\n' "$*" >&2; }

audit_help() {
    cat <<'HELP'
Usage: nyia audit <command>

  show [--stream <keeper|automate>] [--launch <id>]
                         print the recorded events, newest last (one JSON object per line). keeper (default): what
                         this computer saw; automate: what an outside program said. --launch is for keeper only
  verify                 check BOTH sealed logs whole; one result per stream, exit 0 only when both are intact
  status [--json]        collector, log size, entries, last verify (--json: the contract form)
  stop                   stop the collector (history and key stay in the volume)

Settings: audit_log=off (nyia config global audit_log=off) turns the recording off; nyia-<assistant> --require-audit
refuses to launch when the audit is not ready. See docs/AUDIT_LOG.md.
HELP
}

# _audit_read_locked <show|verify> [keeper|automate] - one read run. Stdout = the run's output, rc = its status.
_audit_read_locked() {
    local state stream="${2:-keeper}"
    state="$(_nyia_audit_state)"
    # Plan 493: a stream that does not exist yet has no entries; that is not a failure.
    if [[ "$stream" == automate && "$state" == new ]]; then _audit_no_entries "$1"; return 0; fi
    case "$state" in ok|adopt) ;; no-image) _audit_err "$(_nyia_audit_missing_text)"; return 3 ;;
        refused) _audit_err "$(_nyia_audit_image_check "$(nyia_audit_image)")"; return "$_NYIA_AUDIT_RC_IMAGE" ;;
        new) _audit_err "no audit log yet (it starts with the next launch)"; return 3 ;;
        unread) _audit_err "the audit state could not be read; try again"; return 3 ;;
        *) _audit_err "audit state lost or changed (see docs/AUDIT_LOG.md)"; return 3 ;; esac
    [[ "$stream" != automate ]] || { _audit_read_automate_locked "$1"; return; }
    _nyia_audit_run_helper ro /usr/local/bin/audit-read.sh "$1"
}

# What the read script itself answers for a stream with no record: `#empty` for verify, nothing for show.
_audit_no_entries() { [[ "$1" != verify ]] || echo '#empty'; }

# Plan 493 R25: its writer takes no lock. A running collector is told to take the socket away and to drain (the
# writer keeps its records meanwhile), and the socket goes back on every way out. rc 2 = could not run.
_audit_read_automate_locked() {   # <show|verify>
    local state up
    state="$(_nyia_audit_auto_state)"
    case "$state" in ok|adopt) ;; new) _audit_no_entries "$1"; return 0 ;;
        unread) _audit_err "the audit state could not be read; try again"; return 3 ;;
        *) _audit_err "audit state lost or changed (see docs/AUDIT_LOG.md)"; return 3 ;; esac
    # `ps`, not `inspect`: an empty answer is "not running", a failure is "Docker did not say"
    up="$(_nyia_audit_docker ps -q --filter "name=^$NYIA_AUDIT_CONTAINER\$" 2>/dev/null)" \
        || { _audit_err "Docker did not answer; try again"; return 2; }
    if [[ -z "$up" ]]; then   # nothing writes: the files are read as they are
        _nyia_audit_run_helper ro /usr/local/bin/audit-read.sh "$1" automate
        return
    fi
    (   # its own shell: these traps end with it, and EXIT covers every way out, Ctrl-C included
        trap _nyia_audit_release EXIT; trap 'exit 130' INT; trap 'exit 143' TERM; trap 'exit 129' HUP
        _nyia_audit_release   # a read that was killed may have left the socket away
        _nyia_audit_hold || { _audit_err "the automate stream could not be held still; try again"; exit 2; }
        _nyia_audit_run_helper ro /usr/local/bin/audit-read.sh "$1" automate
    )
}

_audit_read() {   # <mode> [stream]; rc 9 = busy
    local rc=0
    nyia_audit_with_lock _audit_read_locked "$@" || rc=$?
    (( rc != 9 )) || _audit_err "the audit lock is busy; try again"
    return "$rc"
}

audit_cmd_show() {
    local launch="" stream=keeper prefix=NYK1 out rc=0
    while [[ $# -gt 0 ]]; do
        case "$1" in
            --launch) launch="${2:-}"
                [[ "$launch" =~ ^[A-Za-z0-9._:-]{1,64}$ ]] || { _audit_err "--launch needs a launch id (letters, digits . _ : -)"; return 2; }
                shift 2 ;;
            --stream) stream="${2:-}"
                [[ "$stream" == keeper || "$stream" == automate ]] || { _audit_err "--stream needs keeper or automate"; return 2; }
                shift 2 ;;
            *) _audit_err "show: unexpected argument"; return 2 ;;
        esac
    done
    [[ "$stream" == keeper || -z "$launch" ]] || { _audit_err "--launch is for the keeper stream only"; return 2; }
    [[ "$stream" != automate ]] || prefix=NYA1
    _audit_read_sure show "$stream" || rc=$?
    out="$_AUDIT_OUT"; _AUDIT_OUT=""
    (( rc != 3 && rc != 9 )) || return "$rc"
    (( rc != _NYIA_AUDIT_RC_IMAGE )) || return 1
    (( rc == 0 )) || { _audit_err "the log could not be read (exit $rc); try again"; return 2; }
    if [[ "$out" == '#WARNING'* ]]; then   # the read run says the log does not verify: its own first line
        _audit_err "WARNING: the $stream log does not verify; the records below may be incomplete or changed (run: nyia audit verify)"
        if [[ "$out" == *$'\n'* ]]; then out="${out#*$'\n'}"; else out=""; fi
        rc=1
    fi
    # The last gsub: record text may come from an outside program. tojson escapes the C0 controls; DEL, the C1
    # controls (a terminal obeys them too) and the direction overrides would pass raw: written as \uXXXX text.
    # The first sed: slogverify puts the record number, in hexadecimal, in front of each line.
    printf '%s\n' "$out" | sed 's/^[0-9a-f]*: //' | jq -rR --arg l "$launch" --arg p "$prefix" \
        'select(length > 0) | (try fromjson catch null) as $o
         | if ($o | type) != "object" then (if $l == "" then "unreadable record" else empty end)
           else ($o.MESSAGE | tostring | ltrimstr($p + " ") | try fromjson catch {raw: "unreadable"}) as $m
                | select($l == "" or $m.launch == $l) | "\($o.ISODATE) \($m | tojson)"
                  | gsub("(?<c>[\u007f-\u009f\u200e\u200f\u202a-\u202e\u2066-\u2069])"; (.c | explode[0]) as $n
                      | "\\u" + ([$n / 4096, ($n / 256) % 16, ($n / 16) % 16, $n % 16] | map(floor as $d | "0123456789abcdef"[$d:$d + 1]) | join(""))) end' 2>/dev/null
    return "$rc"
}

_audit_record_verify() {   # <ok|failed> <stream>; keeper keeps the file name it had
    local d f; d="$(_nyia_audit_dir)" || return 0
    f="$d/last-verify"; [[ "$2" != automate ]] || f="$d/last-verify-automate"
    [[ -d "$d" && ! -L "$f" ]] && printf '%s %s\n' "$1" "$(date -u +%Y-%m-%dT%H:%M:%SZ)" > "$f" 2>/dev/null
    return 0
}

# Plan 501: the CLOSED list of slogverify messages that prove damage, measured with the real tool (syslog-ng 4.8,
# debian 13) on changed, cut, reordered, doubled and foreign lines and on a damaged seal file:
#   WARNING: Aggregated MAC mismatch. Log might be incomplete      (every cut, change, reorder, double; a bad, empty or deleted seal)
#   WARNING: Decryption not successful; entry=                     (changed line)
#   WARNING: Unable to recover; entry=                             (changed or removed line)
#   ERROR: Duplicate entry detected; entry=                        (doubled line, changed counter)
#   ERROR: Log claims to be past entry. ...                        (reordered lines)
#   WARNING: Log does not start with index 0; index=               (first lines removed)
#   ERROR: Cannot read log entry; =                                (foreign line; the MAC can still match)
#   ERROR: Nothing to verify                                       (empty log)
# NOT proof, also with exit 1: "ERROR: Cannot read from input file; error='Input/output error'", "ERROR: writing to
# output file; error='No space left on device'", "ERROR: Cannot open output file", and the line that follows every
# failure: "ERROR: There is a problem with log verification". A read error gives no MAC mismatch (measured).
_NYIA_AUDIT_DAMAGE='^\[SLOG\] (WARNING: (Aggregated MAC mismatch|Decryption not successful|Unable to recover|Log does not start with index 0)|ERROR: (Duplicate entry detected|Log claims to be past entry|Cannot read log entry|Nothing to verify))'

# _audit_read_sure <show|verify> <stream> - as _audit_read, with the output in _AUDIT_OUT (a log can be large: it is not copied
# once more). Damage of `automate` is said only when a second read finds it too. Its writer takes no lock: a collector that
# stands still for a moment (a slow disk) with a record not yet written looks drained, and a copy made then does not match
# its seal. Real damage is there again at the second read.
# verify: its messages are part of what the caller looks at
_audit_read_once() { if [[ "$1" == verify ]]; then _audit_read "$@" 2>&1; else _audit_read "$@"; fi; }
_audit_read_sure() {
    local rc=0
    _AUDIT_OUT="$(_audit_read_once "$@")" || rc=$?
    [[ "$2" == automate && $rc -eq 0 ]] || return "$rc"
    case "$1" in
        show) [[ "${_AUDIT_OUT:0:8}" == '#WARNING' ]] || return 0 ;;
        *) [[ "$_AUDIT_OUT" =~ '#slogverify rc='[1-9][0-9]*$ ]] || return 0 ;;   # some lines of messages only
    esac
    _AUDIT_OUT="$(_audit_read_once "$@")" || rc=$?
    return "$rc"
}

# _audit_verify_stream <keeper|automate> - one stream's result. rc 0 intact or empty, 1 damaged, 2 could not run.
_audit_verify_stream() {
    local stream="$1" out rc=0 n last sv="" damage line name="" show="nyia audit show"
    [[ "$stream" == keeper ]] || { name=" $stream"; show="nyia audit show --stream $stream"; }
    _audit_read_sure verify "$stream" || rc=$?
    out="$_AUDIT_OUT"
    if (( rc == _NYIA_AUDIT_RC_IMAGE )); then printf '%s\n' "$out" >&2; return "$rc"; fi   # nothing was read or decided
    if [[ "$stream" == automate && $rc -eq 0 && "$out" == '#empty' ]]; then
        echo "audit verify$name: no entries yet"
        return 0
    fi
    last="${out##*$'\n'}"   # the read script's closing line: slogverify ended, with this code
    [[ $rc -eq 0 && "$last" =~ ^'#slogverify rc='([0-9]+)$ ]] && sv="${BASH_REMATCH[1]}"
    if [[ "$sv" == 0 && "$out" == *"Log contains all expected log messages"* ]]; then
        n="$(sed -n "s/.*Number of lines in file; number='\([0-9]*\)'.*/\1/p" <<< "$out" | head -n1)"
        _audit_record_verify ok "$stream"
        echo "audit verify$name: OK (${n:-?} entries; the whole log is intact)"
        return 0
    fi
    # FAILED needs one of the messages above: it is proof on its own, also when the rest could not be read.
    damage="$(grep -E -m1 -- "$_NYIA_AUDIT_DAMAGE" <<< "$out")" || damage=""
    if [[ -n "$damage" && "$sv" != 0 ]]; then
        _audit_record_verify failed "$stream"
        # R8: said for somebody who has never seen this log.
        echo "audit verify$name: FAILED: the audit log does not match its seal: the log or the seal was changed, cut or deleted."
        echo "  This is not a problem with reading the log. Your sessions still work."
        echo "  Where: the Docker volume $NYIA_AUDIT_VOLUME"
        echo "  What to do: keep the volume, look at the records with: $show, then read docs/AUDIT_LOG.md"
        echo "  Detail: $(nyia_show_config_text "$damage")"
        if [[ -z "$sv" ]] || (( sv >= 126 )) || grep -q -e 'from input file' -e 'to output file' <<< "$out"; then
            echo "  In addition, the log could not be read to its end, more records may be affected"
        fi
        return 1
    fi
    while IFS= read -r line; do printf '%s\n' "$(nyia_show_config_text "$line")" >&2; done \
        < <(grep -m3 -e '^nyia audit:' -e ' ERROR: ' -e 'No space left' <<< "$out")
    # The read script is part of the image: one from before this Nyia ends with no closing line.
    [[ $rc -ne 0 || -n "$sv" ]] || _audit_err "the audit image may be older than this Nyia ($(_nyia_audit_remedy))"
    _audit_err "verify$name could not run (exit ${sv:-$rc}); nothing was decided about the log, try again"
    return 2
}

audit_cmd_verify() {
    local k=0 a=0
    [[ $# -eq 0 ]] || { _audit_err "verify: unexpected argument"; return 2; }
    _audit_verify_stream keeper || k=$?
    (( k != _NYIA_AUDIT_RC_IMAGE )) || return 1   # one image for both: said once
    _audit_verify_stream automate || a=$?
    (( a != _NYIA_AUDIT_RC_IMAGE )) || return 1
    # The worst of the two: proof of damage (1) over "could not run" (2) over OK.
    (( k != 1 && a != 1 )) || return 1
    (( k == 0 && a == 0 )) || return 2
}

audit_cmd_stop() {
    nyia_audit_with_lock _audit_stop_locked
}
_audit_stop_locked() {
    _nyia_audit_docker inspect "$NYIA_AUDIT_CONTAINER" >/dev/null 2>&1 || { echo "audit collector: not running"; return 0; }
    _nyia_audit_docker stop -t 10 "$NYIA_AUDIT_CONTAINER" >/dev/null 2>&1 || true
    _nyia_audit_docker rm -f "$NYIA_AUDIT_CONTAINER" >/dev/null 2>&1 || { _audit_err "could not remove the collector container"; return 1; }
    echo "audit collector: stopped (the log and the key stay in the volume $NYIA_AUDIT_VOLUME)"
}

handle_audit_command() {
    local sub="${1:-help}"; shift || true
    declare -f nyia_show_config_text >/dev/null 2>&1 || nyia_show_config_text() { printf '%s' "$1"; }
    case "$sub" in
        show)    audit_cmd_show "$@" ;;
        verify)  audit_cmd_verify "$@" ;;
        status)  nyia_audit_status "$@" ;;
        stop)    audit_cmd_stop "$@" ;;
        help|-h|--help) audit_help ;;
        *) _audit_err "unknown command: $(nyia_show_config_text "$sub")"; audit_help >&2; return 2 ;;
    esac
}
