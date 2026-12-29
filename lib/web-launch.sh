#!/usr/bin/env bash
# SPDX-License-Identifier: AGPL-3.0-or-later OR Proprietary
# Copyright (c) 2024 Nyia Keeper Contributors

# Plan 459: `nyia-claude --web` - the T3 Code web UI on the normal claude launch (loopback only).
#
# Host-side pieces, sourced by bin/common-functions.sh (checkout: lib/, installed: lib/nyiakeeper/):
#   1. the pinned T3 release record and the download-install function (sha256 BEFORE unpacking,
#      atomic publication under a mkdir lock, a done marker, reuse);
#   2. the per-launch managed-policy generator (the guard that keeps T3's own defaults - full access,
#      telemetry, update checks - from applying);
#   3. the host-only path layout under the Nyia home, with the component checks and the recheck;
#   4. the writable-alias refusal (runs on EVERY launch, plain ones too);
#   5. the port pick and the docker argument assembly.
#
# Launch flow (plan step 2):
#   (1) flag parse (lib/cli-parser.sh: --web)      (5) port pick and argument build
#   (2) gate: assistant, network mode, command mode   (6) recheck of the paths just before docker run
#   (3) download or reuse the T3 folder             (7) foreground `docker run`, --log-driver none
#   (4) state dir + policy dir created and checked    (8) exit: the policy dir is removed
#
# Layout under the Nyia home ($home, never mounted as a whole):
#   $home/t3/<VER>/                    the T3 release, installed by the host, mounted :ro at /opt/t3
#   $home/web/<project_hash>/state/    T3's own state, the only --web path the container writes (rw)
#   $home/web/<project_hash>/run.XXXXXX/policy.json   per launch, 0600, mounted :ro, removed at exit
#
# The assignments below are unconditional on purpose: a value in the caller's environment never wins
# over the pin (a bump is a reviewed commit plus the spike checks; no "latest", no auto-update).

# The no-follow reader of the settings seed. Missing: every read of an existing settings file fails (closed).
declare -f nyia_safe_read_control_under >/dev/null 2>&1 \
    || source "$(dirname "${BASH_SOURCE[0]}")/exclusions-cache-utils.sh" 2>/dev/null || true

# ---- the pinned release (R3): the ONE place ------------------------------------------------------
# Plan 463 R7: this record is the whole pin. To go back to 0.1.15 (owner answer R3-MF4: the pin stays 0.1.15
# and the release goes on when the claude rows fail on 0.1.16), put the three values below back in ONE commit:
#   VERSION="0.1.15"  SHA256="ea80913cdfb6c823614cac110dc86b32dc7a9fb3369cedacea029ef08414e7a4"  LINKED_KEY="0"
NYIA_WEB_T3_VERSION="0.1.16"
NYIA_WEB_T3_SHA256="f1ba7ef3a640126cfdffd328e2ddbc3d634aa251189889f10b2242a481d413ca"   # of the tarball, equals the release SHA256SUMS
# 1 = the policy also writes limits.linkedEnvironments=false (a key of 0.1.16 that 0.1.15 does not know).
NYIA_WEB_T3_LINKED_KEY="1"
NYIA_WEB_T3_URL_BASE="https://github.com/pingdotgg/t3code/releases/download"
# The terminal switch (R5, plan step 4). Read from the schema of v0.1.15 and v0.1.16: the policy has NO key
# that turns the built-in terminal off (limits holds maxRuntimeMode, clients, connect, webhookTasks,
# telemetry, browserCookieImport, previewTunnel, worktreeLayoutCommands, providers, updates), so the value
# is empty and the launcher REFUSES safe mode (fail closed). A bump that finds a key sets it to
# "limits.<name>" (the key is then written as false in safe mode).
NYIA_WEB_T3_TERMINAL_KEY=""

# Container-side names (fixed): T3 folder, policy file, state dir.
NYIA_WEB_C_T3_DIR="/opt/t3"
NYIA_WEB_C_POLICY="/etc/t3code/policy.json"
NYIA_WEB_C_STATE="/nyia-web/state"

# The image contract (owner decision D-20261211-230000-ep02): the image's own entrypoint starts T3 when it
# sees NYIA_WEB=1 (docker/shared/unified-entrypoint.sh). An older image would ignore that variable and start
# only the claude terminal UI, so --web refuses an image whose org.nyia.session-config label is below this.
#   7: plan 459, the entrypoint starts T3 detached on NYIA_WEB=1 (and refuses the launch on a bad value).
NYIA_WEB_SESSION_CONFIG_REQUIRED=7

# Results of nyia_web_prepare (read by run_docker_container).
NYIA_WEB_RUN_ARGS=()      # docker run options, placed before the image (the container command stays the normal one)
NYIA_WEB_RUN_DIR=""
NYIA_WEB_T3_DIR=""
NYIA_WEB_PORT=""

# ---- the assistants (Plan 463 R1): one small table keyed by the assistant ------------------------------
# The three per-assistant inputs: the T3 driver id, the prompt file below the project, and the instance
# block. Everything else of a --web launch is the same mechanism.
nyia_web_cli_ok() { [[ "$1" == claude || "$1" == opencodev2 ]]; }
_nyia_web_cli_msg() { echo "--web is available for nyia-claude and nyia-opencodev2 only in this version"; }
# Plan 464 R1: the assistants whose --web works in a workspace launch. One list, read by both refusal sites; an
# assistant that is not in it keeps its refusal. Reset here on purpose: the environment never widens it.
NYIA_WEB_WORKSPACE_CLIS="claude opencodev2"
nyia_web_workspace_ok() {   # <cli> -> rc 0, or rc 1 with the refusal line
    case " $NYIA_WEB_WORKSPACE_CLIS " in *" $1 "*) return 0 ;; esac
    _nyia_web_err "--web does not support workspace launches in this version"
    return 1
}
# Plan 464 R2: a workspace member's container path, by the rule of the claude hook (provider_member_access's
# caller in docker/claude/claude-hooks.sh). No space and no control character, so each --add-dir= is one word.
_nyia_web_member_ok() {
    local -x LC_ALL=C
    local seg="${1#/workspace-repos/}"
    [[ "$1" =~ ^/workspace-repos/[A-Za-z0-9._-]+$ && "$seg" != . && "$seg" != .. ]]
}
# The launchArgs of a claude web launch: the prompt, one --add-dir per member, the model last (R16 fallback a).
_nyia_web_claude_args() {   # <prompt> <model> [member...]
    local args="--append-system-prompt-file=$1" model="$2" m
    shift 2
    for m in "$@"; do _nyia_web_member_ok "$m" || return 1; args+=" --add-dir=$m"; done
    [[ -z "$model" ]] || args+=" --model=$model"
    printf '%s\n' "$args"
}
# The permission a workspace launch gives opencode: the same object as provider_member_access in
# docker/opencodev2/opencodev2-hooks.sh (image-only; a test compares the two).
NYIA_WEB_OPENCODE_MEMBER_PERMISSION='{"external_directory":{"/workspace-repos/**":"allow"}}'
_nyia_web_driver() {
    case "$1" in claude) echo claudeAgent ;; opencodev2) echo opencode ;; *) return 1 ;; esac
}
# The prompt file of one assistant, relative to the project: the file a plain launch writes.
_nyia_web_prompt_rel() {
    case "$1" in
        claude) echo ".nyiakeeper/claude/nyia-prompt.md" ;;
        opencodev2) echo ".nyiakeeper/opencodev2/OPENCODE.md" ;;
        *) return 1 ;;
    esac
}
NYIA_WEB_OPENCODE_BIN="/usr/local/bin/opencode"   # the opencode of the image (measured, Plan 463 spike)

_nyia_web_err() {
    if declare -F print_error >/dev/null 2>&1; then print_error "$*"; else echo "Error: $*" >&2; fi
}
_nyia_web_info() {
    if declare -F print_info >/dev/null 2>&1; then print_info "$*"; else echo "$*" >&2; fi
}

# nyia_web_pins_ok - the shape of the pin: a version and 64 lower-case hex characters (drift guard).
nyia_web_pins_ok() {
    local -x LC_ALL=C
    [[ -n "$NYIA_WEB_T3_VERSION" && "$NYIA_WEB_T3_VERSION" =~ ^[0-9]+\.[0-9]+\.[0-9]+$ ]] || return 1
    [[ "$NYIA_WEB_T3_SHA256" =~ ^[0-9a-f]{64}$ ]] || return 1
    [[ "$NYIA_WEB_T3_LINKED_KEY" == 0 || "$NYIA_WEB_T3_LINKED_KEY" == 1 ]] || return 1
    [[ -z "$NYIA_WEB_T3_TERMINAL_KEY" || "$NYIA_WEB_T3_TERMINAL_KEY" =~ ^limits\.[A-Za-z][A-Za-z0-9]*$ ]]
}

nyia_web_t3_asset() { printf 't3-%s-linux-x64.tar.gz' "$NYIA_WEB_T3_VERSION"; }
nyia_web_t3_url() { printf '%s/v%s/%s' "$NYIA_WEB_T3_URL_BASE" "$NYIA_WEB_T3_VERSION" "$(nyia_web_t3_asset)"; }

# ---- the gate (R4, R5): before anything is downloaded or created -------------------------------------
# nyia_web_gate_early <assistant cli>: the part of the gate that needs no resolved launch setting (assistant,
# the pin, host tools). Run before the work-branch step, so a refused --web leaves no branch behind. The
# settings that need the trust gate (network mode, command mode) are in nyia_web_gate, later.
nyia_web_gate_early() {
    local cli="$1" t
    if ! nyia_web_cli_ok "$cli"; then
        _nyia_web_err "$(_nyia_web_cli_msg)"; return 1
    fi
    nyia_web_pins_ok || { _nyia_web_err "--web: the pinned T3 release record is malformed"; return 1; }
    for t in curl sha256sum tar jq; do
        command -v "$t" >/dev/null 2>&1 || { _nyia_web_err "--web needs '$t' on the host (not found)"; return 1; }
    done
    return 0
}

# nyia_web_image_ok <image>: the image must carry session-config >= NYIA_WEB_SESSION_CONFIG_REQUIRED.
# --force-old-image does NOT apply: an old image would silently start without the UI. One refusal line
# before anything is downloaded or created.
nyia_web_image_ok() {
    local image="$1" label
    label=$(_nyia_image_session_label "$image")
    _nyia_session_label_ok "$label" "$NYIA_WEB_SESSION_CONFIG_REQUIRED" && return 0
    _nyia_web_err "--web: image '$image' is too old (session-config ${label:-none}, need >= $NYIA_WEB_SESSION_CONFIG_REQUIRED): it would start without the web UI. Rebuild or update the image (nyia-<assistant> --build, or nyia update)"
    return 1
}

# $1 assistant cli, $2 command mode (safe|full). One line per refusal; rc 1 = refuse the launch.
nyia_web_gate() {
    local cli="$1" mode="$2"
    if ! nyia_web_cli_ok "$cli"; then
        _nyia_web_err "$(_nyia_web_cli_msg)"; return 1
    fi
    nyia_web_pins_ok || { _nyia_web_err "--web: the pinned T3 release record is malformed"; return 1; }
    if [[ "${NYIA_EFFECTIVE_EGRESS_POLICY:-off}" == "restrict-local" ]]; then
        _nyia_web_err "--web needs the default network mode in this version"; return 1
    fi
    if declare -F get_docker_network_args >/dev/null 2>&1 \
       && [[ "$(get_docker_network_args)" != "--network host" ]]; then
        _nyia_web_err "--web needs host networking (native Linux Docker) in this version"; return 1
    fi
    case "$mode" in
        full) ;;
        safe)
            if [[ -z "$NYIA_WEB_T3_TERMINAL_KEY" ]]; then
                _nyia_web_err "--web in safe mode is not available: this T3 release cannot switch its terminal off. Use --command-mode full"
                return 1
            fi ;;
        *) _nyia_web_err "--web: unknown command mode '$mode'"; return 1 ;;
    esac
    local t
    for t in curl sha256sum tar jq; do
        command -v "$t" >/dev/null 2>&1 || { _nyia_web_err "--web needs '$t' on the host (not found)"; return 1; }
    done
    return 0
}

# ---- host-only directories (R12) -------------------------------------------------------------------
# A real directory (not a link), owned by this user, not writable by group or others.
_nyia_web_dir_ok() {
    local d="$1" l
    [[ -d "$d" && ! -L "$d" && -O "$d" ]] || return 1
    l=$(LC_ALL=C ls -ld -- "$d" 2>/dev/null) || return 1
    [[ "${l:0:1}" == d && "${l:5:1}" != w && "${l:8:1}" != w ]]
}

# _nyia_web_chain <home> <rel> <create|check>: every component from the home down is checked as a real
# directory owned by the user and not group/other writable, BEFORE it is created (create) or only
# checked (check: the recheck right before docker run). rc 1 = refuse.
_nyia_web_chain() {
    local home="$1" rel="$2" op="$3" cur comp
    local -a parts
    [[ "$home" == /* && "$rel" != /* && "$rel" != *..* ]] || return 1
    while [[ "$home" == */ && "$home" != / ]]; do home="${home%/}"; done   # "link/" would pass the -L test
    # The Nyia home is ours (owner decision 2026-12-13): when it is a real directory of this user and only
    # its mode is too open, close it here instead of refusing. Never a parent (~/.config is not ours),
    # never a link, never another user's directory.
    if [[ -d "$home" && ! -L "$home" && -O "$home" ]] && ! _nyia_web_dir_ok "$home"; then
        chmod go-w -- "$home" 2>/dev/null || true
    fi
    if ! _nyia_web_dir_ok "$home"; then
        if [[ -L "$home" ]]; then _nyia_web_err "--web: refusing the Nyia home $home (a link)"
        elif [[ ! -d "$home" || ! -O "$home" ]]; then _nyia_web_err "--web: refusing the Nyia home $home (not a directory of this user)"
        else _nyia_web_err "--web: the Nyia home $home is writable by group or others and could not be fixed (try: chmod go-w \"$home\")"
        fi
        return 1
    fi
    cur="$home"
    IFS=/ read -r -a parts <<< "$rel"
    for comp in "${parts[@]}"; do
        [[ -n "$comp" && "$comp" != . ]] || return 1
        cur="$cur/$comp"
        if [[ -L "$cur" ]]; then
            _nyia_web_err "--web: refusing $cur (a link)"; return 1
        fi
        if [[ ! -e "$cur" ]]; then
            [[ "$op" == create ]] || { _nyia_web_err "--web: $cur is gone"; return 1; }
            mkdir -m 0700 -- "$cur" 2>/dev/null || [[ -d "$cur" ]] || { _nyia_web_err "--web: cannot create $cur"; return 1; }
        fi
        _nyia_web_dir_ok "$cur" || { _nyia_web_err "--web: refusing $cur (not a real directory of this user, or writable by group or others; fix with: chmod go-w \"$cur\")"; return 1; }
    done
    return 0
}

# ---- the T3 install (R2) ---------------------------------------------------------------------------
_nyia_web_marker_text() { printf 't3 %s %s\n' "$NYIA_WEB_T3_VERSION" "$NYIA_WEB_T3_SHA256"; }

# 0 when <dir> is a complete install of the pinned release: a real directory, no link, a marker with
# the exact text, and the t3 binary.
_nyia_web_t3_valid() {
    local d="$1" m="$1/.nyia-t3-ok"
    [[ -d "$d" && ! -L "$d" && -f "$m" && ! -L "$m" && -f "$d/t3" && -x "$d/t3" && ! -L "$d/t3" ]] || return 1
    [[ "$(cat -- "$m" 2>/dev/null)" == "$(_nyia_web_marker_text | tr -d '\n')" ]]
}

# The one place that touches the network (tests stub curl).
_nyia_web_fetch() {   # <url> <out file>
    curl --fail --silent --show-error --location --proto '=https' --proto-redir '=https' \
        --max-time 1800 --output "$2" "$1"
}

# _nyia_web_sweep <dir> <name pattern> - removes real directories (never links) of that name that are
# older than a day, directly below <dir>. Best effort.
_nyia_web_sweep() {
    local d
    [[ -d "$1" && ! -L "$1" ]] || return 0
    while IFS= read -r d; do
        [[ -n "$d" && "${d%/*}" == "${1%/}" ]] && _nyia_web_rm_tree "$d"
    done < <(find "$1" -mindepth 1 -maxdepth 1 -type d -name "$2" -mmin +1440 2>/dev/null)
    return 0
}

_nyia_web_rm_tree() { [[ -n "$1" && -d "$1" && ! -L "$1" ]] && rm -rf -- "$1"; return 0; }

# nyia_web_t3_install <home> - ensure $home/t3/<VER> holds the pinned release. Sets NYIA_WEB_T3_DIR.
# Wrong sha, a broken or interrupted download, no space: nothing is installed, rc 1.
nyia_web_t3_install() {
    local home="$1" root ver="$NYIA_WEB_T3_VERSION" target tmp asset got lock tries=0
    local -x LC_ALL=C
    NYIA_WEB_T3_DIR=""
    nyia_web_pins_ok || { _nyia_web_err "--web: the pinned T3 release record is malformed"; return 1; }
    _nyia_web_chain "$home" t3 create || return 1
    root="$home/t3"; target="$root/$ver"
    if [[ -e "$target" || -L "$target" ]]; then
        if _nyia_web_t3_valid "$target"; then NYIA_WEB_T3_DIR="$target"; return 0; fi
        _nyia_web_err "--web: $target exists but is not a complete T3 install (no valid marker). Remove it by hand and launch again"
        return 1
    fi
    # Leftovers of a launch that was interrupted (Ctrl-C during the download): old temp dirs, never mounted.
    _nyia_web_sweep "$root" '.dl.*'
    asset="$(nyia_web_t3_asset)"
    _nyia_web_info "First --web launch: downloading T3 Code $ver (about 190 MB) from GitHub, checked against a pinned sha256."
    tmp=$(mktemp -d "$root/.dl.XXXXXX") || { _nyia_web_err "--web: cannot create a temporary folder in $root"; return 1; }
    if ! _nyia_web_fetch "$(nyia_web_t3_url)" "$tmp/$asset"; then
        _nyia_web_rm_tree "$tmp"
        _nyia_web_err "--web: the T3 download failed (no network, or no space?). Nothing was installed"
        return 1
    fi
    got=$(sha256sum -- "$tmp/$asset" 2>/dev/null | cut -d' ' -f1)
    if [[ "$got" != "$NYIA_WEB_T3_SHA256" ]]; then
        _nyia_web_rm_tree "$tmp"
        _nyia_web_err "--web: the T3 download does not match the pinned sha256. Nothing was installed"
        return 1
    fi
    # The reason is shown (one printable line, capped): a silent failure here cost a debugging round.
    local why="" top="" src=""
    if ! mkdir -- "$tmp/x" 2>/dev/null; then
        why="cannot create $tmp/x"
    elif ! why=$(tar -xzf "$tmp/$asset" -C "$tmp/x" 2>&1 >/dev/null); then
        why="${why//$'\n'/; }"; why="${why:-tar failed with no message}"
    else
        # The real asset holds ONE top folder named like the asset (t3-<ver>-linux-x64/t3, measured on
        # 0.1.15); a flat archive (t3 at the root) is accepted too. The name comes from the pin, never
        # from the archive's content.
        why=""; top="${asset%.tar.gz}"
        if [[ -d "$tmp/x/$top" && ! -L "$tmp/x/$top" && -f "$tmp/x/$top/t3" && ! -L "$tmp/x/$top/t3" ]]; then
            src="$tmp/x/$top"
        elif [[ -f "$tmp/x/t3" && ! -L "$tmp/x/t3" ]]; then
            src="$tmp/x"
        else
            why="the archive has no t3 program at its root or in $top/"
        fi
    fi
    if [[ -n "$why" ]]; then
        _nyia_web_rm_tree "$tmp"
        why="${why//[^[:print:]]/?}"
        _nyia_web_err "--web: the T3 download could not be unpacked (${why:0:300}). Nothing was installed"
        return 1
    fi
    chmod u+x -- "$src/t3" 2>/dev/null || true
    chmod go-w -- "$src" 2>/dev/null || true        # tar applies the umask; the published folder is never group-writable
    rm -f -- "$tmp/$asset"
    # The marker name must be free: an archive that ships one (a file, or a link to write through) is refused.
    if [[ -e "$src/.nyia-t3-ok" || -L "$src/.nyia-t3-ok" ]]; then
        _nyia_web_rm_tree "$tmp"
        _nyia_web_err "--web: the T3 archive holds a file named .nyia-t3-ok. Nothing was installed"
        return 1
    fi
    _nyia_web_marker_text > "$src/.nyia-t3-ok" || { _nyia_web_rm_tree "$tmp"; _nyia_web_err "--web: cannot write the done marker"; return 1; }
    # Publication: one lock (mkdir is atomic on every coreutils, including uutils).
    lock="$root/.lock-$ver"
    until mkdir -- "$lock" 2>/dev/null; do
        tries=$((tries + 1))
        if [[ "$tries" -ge 20 ]]; then
            _nyia_web_rm_tree "$tmp"
            if [[ -n "$(find "$lock" -maxdepth 0 -mmin +10 2>/dev/null)" ]]; then
                _nyia_web_err "--web: $lock is older than 10 minutes (a launch that died?). Remove it by hand if no other launch runs"
            else
                _nyia_web_err "--web: another launch is installing T3 ($lock). Try again in a minute"
            fi
            return 1
        fi
        sleep 1
    done
    if [[ -e "$target" || -L "$target" ]]; then
        if _nyia_web_t3_valid "$target"; then
            NYIA_WEB_T3_DIR="$target"; rmdir -- "$lock"; _nyia_web_rm_tree "$tmp"; return 0
        fi
        rmdir -- "$lock"; _nyia_web_rm_tree "$tmp"
        _nyia_web_err "--web: $target exists but is not a complete T3 install (no valid marker). Remove it by hand and launch again"
        return 1
    fi
    if ! mv -- "$src" "$target"; then
        rmdir -- "$lock"; _nyia_web_rm_tree "$tmp"
        _nyia_web_err "--web: could not publish the T3 folder"
        return 1
    fi
    rmdir -- "$lock"; _nyia_web_rm_tree "$tmp"
    # What was published is checked once more, as every later launch checks it.
    if ! _nyia_web_t3_valid "$target"; then
        _nyia_web_err "--web: $target is not a complete T3 install after publication. Remove it by hand and launch again"
        return 1
    fi
    NYIA_WEB_T3_DIR="$target"
    return 0
}

# ---- the managed policy (R5, R6, R7, R9, R16) --------------------------------------------------------
# _nyia_web_opencode_config <container path of the prompt file> -> the OPENCODE_CONFIG_CONTENT of a web
# opencode instance (Plan 463 R3, R4), one line. Same shape as the plain launch's result: docker/shared/
# session-config.sh (image-only) appends the prompt file to `instructions`, the hook adds "opencode" to
# `disabled_providers`; a test compares this with those functions. The hook's file-name rule: a glob
# character in the file NAME matches nothing in OpenCode, so it is refused here too (rc 1).
_nyia_web_opencode_config() {
    local -x LC_ALL=C
    local f="$1" base="${1##*/}"
    [[ "$f" == /* ]] || return 1
    case "$base" in *[][*?{}!@+\\]*) return 1 ;; esac
    jq -cn --arg f "$f" '{disabled_providers: ["opencode"], instructions: [$f]}'
}

# _nyia_web_instance_json <cli> <prompt> <model> [workspace true|false] [member...] -> {"<driver>": {...}} on
# stdout, built with jq. claude: the launch arguments (prompt file, members, optional model); opencode:
# binaryPath and environment only (the policy has no launchArgs for opencode), so the prompt, the hosted-model
# block and the workspace permission travel in environment.
_nyia_web_instance_json() {
    local cli="$1" prompt="$2" model="$3" ws="${4:-false}" args cfg
    shift $(( $# < 4 ? $# : 4 ))
    [[ "$ws" == true || $# -eq 0 ]] || return 1          # members outside a workspace launch: a caller bug
    case "$cli" in
        claude)
            args=$(_nyia_web_claude_args "$prompt" "$model" "$@") || return 1
            jq -cn --arg a "$args" '{claudeAgent: {locked: true, launchArgs: $a}}' ;;
        opencodev2)
            cfg=$(_nyia_web_opencode_config "$prompt") || return 1
            if [[ "$ws" == true ]]; then
                cfg=$(jq -c --argjson p "$NYIA_WEB_OPENCODE_MEMBER_PERMISSION" '. + {permission: $p}' <<< "$cfg") || return 1
            fi
            jq -cn --arg b "$NYIA_WEB_OPENCODE_BIN" --arg c "$cfg" \
                '{opencode: {locked: true, binaryPath: $b, environment: [
                    {name: "OPENCODE_CONFIG_CONTENT", value: $c},
                    {name: "OPENCODE_DISABLE_AUTOUPDATE", value: "1"}]}}' ;;
        *) return 1 ;;
    esac
}

# nyia_web_policy_json <safe|full> <container path of the prompt file> [model] [cli] [workspace true|false]
# [member...]  ->  the JSON on stdout.
# cli defaults to claude. rc 2 = safe mode with no terminal key (the caller refuses the launch). Every
# string is checked against a strict pattern first; the instance block is built by jq.
nyia_web_policy_json() {
    local mode="$1" prompt="$2" model="${3:-}" cli="${4:-claude}" ws="${5:-false}" ceiling term_line="" link_line="" inst driver
    local -x LC_ALL=C
    shift $(( $# < 5 ? $# : 5 ))                         # "$@" is the member list from here
    case "$mode" in
        safe) ceiling="approval-required" ;;
        full) ceiling="full-access" ;;
        *) return 1 ;;
    esac
    driver=$(_nyia_web_driver "$cli") || return 1
    [[ "$prompt" =~ ^/[A-Za-z0-9._/-]+$ && "$prompt" != *..* ]] || return 1
    [[ -z "$model" || "$model" =~ ^[A-Za-z0-9][A-Za-z0-9._:-]*$ ]] || return 1
    if [[ "$mode" == safe ]]; then
        [[ -n "$NYIA_WEB_T3_TERMINAL_KEY" ]] || return 2
        [[ "$NYIA_WEB_T3_TERMINAL_KEY" =~ ^limits\.[A-Za-z][A-Za-z0-9]*$ ]] || return 1
        term_line=$(printf '    "%s": false,\n' "${NYIA_WEB_T3_TERMINAL_KEY#limits.}")
    fi
    [[ "$NYIA_WEB_T3_LINKED_KEY" != 1 ]] || link_line=$'    "linkedEnvironments": false,\n'
    inst=$(_nyia_web_instance_json "$cli" "$prompt" "$model" "$ws" "$@") || return 1
    cat <<EOF
{
  "schemaVersion": 1,
  "organization": "Nyia Keeper",
  "settings": {
    "enableProviderUpdateChecks": {"value": false, "locked": true},
    "enablePreviewTunnel": {"value": false, "locked": true},
    "enableAgentBrowserAccess": {"value": false, "locked": true},
    "mcpGatewayEnabled": {"value": false, "locked": true},
    "defaultRuntimeMode": {"value": "$ceiling", "locked": true}
  },
  "limits": {
${term_line}${link_line}    "maxRuntimeMode": "$ceiling",
    "clients": ["local-browser"],
    "connect": false,
    "telemetry": false,
    "webhookTasks": false,
    "browserCookieImport": false,
    "previewTunnel": false,
    "providers": {
      "allowedDrivers": ["$driver"],
      "instances": $inst
    },
    "updates": {"mode": "off"}
  }
}
EOF
}

# nyia_web_policy_verify <policy file> <cli> <prompt path> [model] [workspace true|false] [member...]
# Reads the written policy back with jq (Plan 463 R4)
# and refuses (rc 1, one line) when it does not hold exactly what this assistant needs. For opencode: the one
# driver, no launchArgs, the image's binary, and BOTH the config (hosted provider off, the prompt file named)
# and the auto-update switch in the environment. For claude: the one driver claudeAgent with its prompt file.
# Plan 464 R4: bound to THIS launch. claude's launchArgs are exactly the words built from the prompt, this
# launch's members and the model; opencode has exactly the workspace permission in a workspace launch, none else.
nyia_web_policy_verify() {
    local f="$1" cli="$2" prompt="$3" model="${4:-}" ws="${5:-false}" driver want perm=null
    shift $(( $# < 5 ? $# : 5 ))
    [[ "$ws" == true || $# -eq 0 ]] || { _nyia_web_err "--web: members outside a workspace launch"; return 1; }
    driver=$(_nyia_web_driver "$cli") || return 1
    [[ -f "$f" && ! -L "$f" ]] || { _nyia_web_err "--web: the policy file is missing or a link"; return 1; }
    if ! jq -e --arg d "$driver" '.limits.providers.allowedDrivers == [$d]' "$f" >/dev/null 2>&1; then
        _nyia_web_err "--web: the policy does not allow exactly the driver $driver"; return 1
    fi
    case "$cli" in
        claude)
            want=$(_nyia_web_claude_args "$prompt" "$model" "$@") \
                || { _nyia_web_err "--web: unexpected workspace member path"; return 1; }
            jq -e --arg w "$want" '.limits.providers.instances.claudeAgent
                | .locked == true and .launchArgs == $w' "$f" >/dev/null 2>&1 \
                || { _nyia_web_err "--web: the policy does not hold exactly the Nyia prompt and the workspace members for claude"; return 1; } ;;
        opencodev2)
            [[ "$ws" != true ]] || perm="$NYIA_WEB_OPENCODE_MEMBER_PERMISSION"
            jq -e --arg p "$prompt" --arg b "$NYIA_WEB_OPENCODE_BIN" --argjson perm "$perm" '.limits.providers.instances
                | (keys == ["opencode"]) and (.opencode as $o
                | $o.locked == true and $o.binaryPath == $b and ($o | has("launchArgs") | not)
                and (($o.environment | map(select(.name == "OPENCODE_DISABLE_AUTOUPDATE" and .value == "1")) | length) == 1)
                and (($o.environment | map(select(.name == "OPENCODE_CONFIG_CONTENT"))) as $c
                     | ($c | length) == 1
                     and ((try ($c[0].value | fromjson) catch null) as $cfg
                     | (if $perm == null then ($cfg | has("permission") | not) else $cfg.permission == $perm end)
                     and ($cfg.disabled_providers | type) == "array" and (($cfg.disabled_providers | index("opencode")) != null)
                     and ($cfg.instructions | type) == "array" and (($cfg.instructions | index($p)) != null))))' "$f" >/dev/null 2>&1 \
                || { _nyia_web_err "--web: the policy lacks the Nyia prompt, the hosted-model block or the exact workspace permission for opencode"; return 1; } ;;
    esac
    return 0
}

# ---- the writable-alias refusal (R12, R5-MF2): on EVERY launch ----------------------------------------
# The writable bind sources of a docker argument list (-v/--volume src:dst[:opts] in every spelling, and
# --mount type=bind,source=|src=...). A bind whose source cannot be read is printed as "/" (which the
# alias check always refuses): an unknown spelling fails closed, never open.
_nyia_web_writable_sources() {
    local flag spec opts s
    while [[ $# -gt 0 ]]; do
        flag="$1"; spec=""
        case "$flag" in
            -v|--volume|--mount) spec="${2:-}"; shift; [[ $# -gt 0 ]] && shift ;;
            --mount=*|--volume=*|-v=*) spec="${flag#*=}"; flag="${flag%%=*}"; shift ;;
            -v?*) spec="${flag#-v}"; flag="-v"; shift ;;
            *) shift; continue ;;
        esac
        if [[ "$flag" == --mount ]]; then
            [[ ",$spec," == *,type=bind,* ]] || continue
            [[ ",$spec," == *,readonly,* || ",$spec," == *,ro,* || ",$spec," == *,readonly=true,* || ",$spec," == *,ro=true,* ]] && continue
            if [[ ",$spec," == *,source=* ]]; then s="${spec#*source=}"
            elif [[ ",$spec," == *,src=* ]]; then s="${spec#*src=}"
            else s="/"; fi
            s="${s%%,*}"; printf '%s\n' "${s:-/}"
        else
            s="${spec%%:*}"; opts=""
            [[ "$spec" == *:*:* ]] && opts="${spec#*:*:}"
            [[ ",$opts," == *,ro,* ]] && continue
            printf '%s\n' "${s:-/}"
        fi
    done
}

# nyia_web_alias_check <home> <docker args...> - refuses (rc 1) when a writable mount source of this
# launch equals or contains the T3 folder root ($home/t3) or the web state root ($home/web), compared
# after resolving the paths. Runs on plain launches too: a plain launch with such a mount could alter the
# cached T3 or its marker, and the next --web launch would then run it.
nyia_web_alias_check() {
    local home="$1" src rs rt rw rh t; shift
    rh=$(realpath -- "$home" 2>/dev/null) || rh="$home"
    rt="$rh/t3"; rw="$rh/web"
    while IFS= read -r src; do
        [[ -n "$src" ]] || continue
        rs=$(realpath -- "$src" 2>/dev/null) || rs="$src"
        for t in "$rt" "$rw"; do
            if [[ "$rs" == "$t" || "$t" == "${rs%/}/"* || "$rs" == "$t/"* || "$rs" == "/" ]]; then
                echo "Nyia Keeper: refusing to launch: the writable mount $src contains the Nyia web folders ($t)" >&2
                return 1
            fi
        done
    done < <(_nyia_web_writable_sources "$@")
    return 0
}

# ---- port (R4) --------------------------------------------------------------------------------------
_nyia_web_port_busy() { ( exec 3<>"/dev/tcp/127.0.0.1/$1" ) 2>/dev/null; }

# nyia_web_fixed_port <project hash> - the same port at every launch of a project (owner 2026-12-17): T3's browser
# cookie is named after the port, so a paired browser stays paired for its 30 days (measured on T3 0.1.16, real
# Chromium). Computed, never stored. 20000-32767 stays below Linux's outgoing range (32768 and up).
nyia_web_fixed_port() {
    local crc _rest
    read -r crc _rest < <(printf '%s' "${1:-}" | cksum) || return 1
    [[ "$crc" =~ ^[0-9]{1,10}$ ]] || return 1
    printf '%s' $(( 20000 + crc % 12768 ))
}

# nyia_web_pick_port [project hash] - the project's fixed port when it is free, else a random one, with one line.
nyia_web_pick_port() {
    local p
    NYIA_WEB_PORT=""
    if [[ -n "${1:-}" ]] && p=$(nyia_web_fixed_port "$1"); then
        if ! _nyia_web_port_busy "$p"; then NYIA_WEB_PORT="$p"; return 0; fi
        _nyia_web_info "Web UI: this project's usual address, http://127.0.0.1:$p, is already in use (another web session of this project, or another program). This launch uses another address: pair again with its link."
    fi
    for _ in 1 2 3 4 5 6 7 8 9 10 11 12 13 14 15 16 17 18 19 20; do
        p=$((20000 + RANDOM % 30000))
        if ! _nyia_web_port_busy "$p"; then NYIA_WEB_PORT="$p"; return 0; fi
    done
    _nyia_web_err "--web: no free loopback port found (20 tries); close something and launch again"
    return 1
}

# ---- the T3 settings seed (Plan 463 R5) ------------------------------------------------------------------
# T3 enables only codex and claudeAgent by default; the opencode instance must be enabled in
# <state>/userdata/settings.json. The launcher does it on the HOST, before docker run. No file: it is CREATED,
# exclusively and 0600. A file that does not enable opencode (T3 wrote it during a `nyia-claude --web` launch of the
# same project, for example) gets that one key and keeps every other one: opencode is the only provider the policy
# of this launch allows, so a launch with it off is never useful (owner, 2026-12-16). A link, a non-regular file or
# text that is not one JSON object refuses the launch.
# The box can swap the name for a link to a host file between a check and a read, and what is read here is written
# back into the shared folder: so every read is ONE no-follow open, 1 MiB at most (review 2026-12-16, reproduced).
_nyia_web_seed_read() { nyia_safe_read_control_under . "$1" 1048576 2>/dev/null; }

_nyia_web_seed_existing() {   # <settings file, relative to the pinned folder> <folder, for the messages>
    local f="$1" d="$2" cur new now tmp
    if [[ -L "$f" || ! -f "$f" ]]; then
        _nyia_web_err "--web: refusing $d/$f (a link or not a regular file)"; return 1
    fi
    cur=$(_nyia_web_seed_read "$f") || { _nyia_web_err "--web: cannot read $d/$f (a link, a second hard link, over 1 MiB or unreadable)"; return 1; }
    if ! jq -es 'length == 1 and (.[0] | type) == "object"' <<< "$cur" >/dev/null 2>&1; then
        _nyia_web_err "--web: $d/$f is not a JSON object; fix or remove it and launch again"; return 1
    fi
    jq -e '.providerInstances.opencode | .enabled == true and .driver == "opencode"' <<< "$cur" >/dev/null 2>&1 && return 0
    new=$(jq -c '.providerInstances.opencode += {driver: "opencode", enabled: true}' <<< "$cur" 2>/dev/null) && [[ -n "$new" ]] \
        || { _nyia_web_err "--web: cannot enable OpenCode in $d/$f (unexpected content); fix or remove it and launch again"; return 1; }
    # The folder is writable from the box. The new file is created and written by ONE exclusive open (no mktemp and
    # then a second open, which a planted link could redirect), and `mv -T` replaces the name, never follows it.
    tmp=".settings.nyia.$$.$RANDOM"
    ( umask 077; set -o noclobber; printf '%s\n' "$new" > "$tmp" ) 2>/dev/null \
        || { _nyia_web_err "--web: cannot write in $d"; return 1; }
    # Another web session of this project may have saved a setting meanwhile: keep its change, stop this launch.
    # Best effort: a save in the instant between this check and the `mv` is lost.
    if ! now=$(_nyia_web_seed_read "$f") || [[ "$now" != "$cur" ]]; then
        rm -f -- "$tmp"; _nyia_web_err "--web: $d/$f changed while OpenCode was being enabled; launch again"; return 1
    fi
    mv -fT -- "$tmp" "$f" || { rm -f -- "$tmp"; _nyia_web_err "--web: cannot replace $d/$f"; return 1; }
    _nyia_web_info "OpenCode was off in this project's T3 settings: it is on now."
    return 0
}

# _nyia_web_seed_in_dir <folder> <json> - run in a subshell: it moves INTO the checked folder and works with
# the relative name only, so a folder swapped for a link after the move changes nothing (the working directory
# is one inode). The real path of the folder is computed from its PARENT before the move, and the real path of
# the working directory must equal it afterwards: a link, or a link flipped back and forth around the move,
# gives another real path and is refused (measured in code review round 2: the -L and -ef tests alone missed a flip).
_nyia_web_seed_in_dir() {
    local d="$1" json="$2" f="settings.json" want
    want="$(realpath -- "${d%/*}" 2>/dev/null)/${d##*/}"
    if ! cd -- "$d" 2>/dev/null || [[ "$(realpath -- . 2>/dev/null)" != "$want" ]]; then
        _nyia_web_err "--web: refusing $d (it changed while it was checked)"; return 1
    fi
    if [[ ! -e "$f" && ! -L "$f" ]]; then
        # noclobber: the shell creates the file with O_EXCL, so a file that appeared meanwhile is never overwritten
        if ( umask 077; set -o noclobber; printf '%s\n' "$json" > "$f" ) 2>/dev/null; then return 0; fi
    fi
    _nyia_web_seed_existing "$f" "$d"
}

# nyia_web_seed_settings <home> <project_hash> <cli> - opencodev2 only; rc 1 = refuse the launch.
nyia_web_seed_settings() {
    local home="$1" hash="$2" cli="$3" dir json
    local -x LC_ALL=C
    [[ "$cli" == opencodev2 ]] || return 0
    _nyia_web_chain "$home" "web/$hash/state/userdata" create || return 1
    dir="$home/web/$hash/state/userdata"
    # The JSON exists before any file does: a failing jq can never leave an empty settings file behind.
    json=$(jq -cn '{providerInstances: {opencode: {driver: "opencode", enabled: true}}}') \
        || { _nyia_web_err "--web: could not build the T3 settings (jq failed)"; return 1; }
    ( _nyia_web_seed_in_dir "$dir" "$json" )
}

# ---- assembly --------------------------------------------------------------------------------------
_nyia_web_between_hook() { return 0; }   # a seam for the recheck test

# nyia_web_prepare <home> <project_hash> <mode> <container_path> [model] [cli] [workspace true|false] [member...]
# Creates and checks the directories, installs T3, writes the per-launch policy, picks the port, and fills
# NYIA_WEB_RUN_ARGS. Call it directly (it fills globals, never under `run` or $(...)).
nyia_web_prepare() {
    local home="$1" hash="$2" mode="$3" cpath="$4" model="${5:-}" cli="${6:-claude}" ws="${7:-false}" base state rc=0 pol prompt m
    local -x LC_ALL=C
    shift $(( $# < 7 ? $# : 7 ))                         # "$@" is the member list from here
    NYIA_WEB_RUN_ARGS=(); NYIA_WEB_RUN_DIR=""; NYIA_WEB_PORT=""
    [[ "$hash" =~ ^[A-Za-z0-9]{1,64}$ ]] || { _nyia_web_err "--web: unexpected project hash"; return 1; }
    [[ "$cpath" =~ ^/project/[A-Za-z0-9._-]+$ ]] || { _nyia_web_err "--web: unexpected container path"; return 1; }
    nyia_web_cli_ok "$cli" || { _nyia_web_err "$(_nyia_web_cli_msg)"; return 1; }
    [[ "$ws" != true ]] || nyia_web_workspace_ok "$cli" || return 1
    for m in "$@"; do _nyia_web_member_ok "$m" || { _nyia_web_err "--web: unexpected workspace member path"; return 1; }; done
    nyia_web_install_and_dirs "$home" "$hash" || return 1
    nyia_web_seed_settings "$home" "$hash" "$cli" || return 1
    base="$home/web/$hash"; state="$base/state"
    # Old policy folders of launches that were killed. By directory age only: a session open for more than a
    # day keeps its policy (the bind mount holds the file), so this is never a recursive delete of live state.
    _nyia_web_sweep "$base" 'run.*'
    NYIA_WEB_RUN_DIR=$(mktemp -d "$base/run.XXXXXX") || { _nyia_web_err "--web: cannot create the policy folder"; return 1; }
    pol="$NYIA_WEB_RUN_DIR/policy.json"
    prompt="$cpath/$(_nyia_web_prompt_rel "$cli")"
    ( umask 077; nyia_web_policy_json "$mode" "$prompt" "$model" "$cli" "$ws" "$@" > "$pol" ) || rc=$?
    if [[ "$rc" -ne 0 ]]; then
        nyia_web_cleanup
        _nyia_web_err "--web: could not write the T3 policy (rc $rc)"
        return 1
    fi
    chmod 0600 -- "$pol"
    # Plan 463 R4: the written file is read back; a policy without the prompt or the hosted-model block never runs.
    nyia_web_policy_verify "$pol" "$cli" "$prompt" "$model" "$ws" "$@" || { nyia_web_cleanup; return 1; }
    nyia_web_pick_port "$hash" || { nyia_web_cleanup; return 1; }
    # shellcheck disable=SC2034  # read by bin/common-functions.sh
    NYIA_WEB_RUN_ARGS=(
        --log-driver none
        -v "$NYIA_WEB_T3_DIR:$NYIA_WEB_C_T3_DIR:ro"
        -v "$pol:$NYIA_WEB_C_POLICY:ro"
        -v "$state:$NYIA_WEB_C_STATE"
        -e T3CODE_TELEMETRY_ENABLED=false
        -e DO_NOT_TRACK=1
        -e T3CODE_NO_BROWSER=1
        -e NYIA_WEB=1
        -e "NYIA_WEB_PORT=$NYIA_WEB_PORT"
        --label "org.nyia.web=$NYIA_WEB_PORT"            # `nyia web` lists the running ones by it
    )
    # The project path reaches the entrypoint as NYIA_PROJECT_PATH (set by run_docker_container for every
    # launch, the same $cpath); the state dir and the T3 binary are fixed constants in the entrypoint.
    return 0
}

# Directories and the T3 folder (split out so the first check and the recheck read as two steps).
nyia_web_install_and_dirs() {   # <home> <hash>
    _nyia_web_chain "$1" "web/$2/state" create || return 1
    nyia_web_t3_install "$1" || return 1
}

# nyia_web_recheck <home> <hash> - immediately before docker run: the same component checks again, the T3
# folder still a valid install, the policy file still a regular file (no link). rc 1 = refuse.
nyia_web_recheck() {
    local home="$1" hash="$2" run
    _nyia_web_chain "$home" "web/$hash/state" check || return 1
    run="${NYIA_WEB_RUN_DIR##*/}"
    [[ "$NYIA_WEB_RUN_DIR" == "$home/web/$hash/$run" && "$run" == run.* ]] || { _nyia_web_err "--web: the policy folder moved"; return 1; }
    _nyia_web_chain "$home" "web/$hash/$run" check || return 1
    [[ -f "$NYIA_WEB_RUN_DIR/policy.json" && ! -L "$NYIA_WEB_RUN_DIR/policy.json" ]] \
        || { _nyia_web_err "--web: the policy file is gone or a link"; return 1; }
    _nyia_web_chain "$home" t3 check || return 1
    [[ "$NYIA_WEB_T3_DIR" == "$home/t3/$NYIA_WEB_T3_VERSION" ]] && _nyia_web_t3_valid "$NYIA_WEB_T3_DIR" \
        || { _nyia_web_err "--web: the T3 folder changed"; return 1; }
    return 0
}

# Removes the per-launch policy folder (never follows a link, never recurses).
nyia_web_cleanup() {
    local d="$NYIA_WEB_RUN_DIR"
    NYIA_WEB_RUN_DIR=""
    [[ -n "$d" && "${d##*/}" == run.* && -d "$d" && ! -L "$d" ]] || return 0
    rm -f -- "$d/policy.json"
    rmdir -- "$d" 2>/dev/null || true
    return 0
}
