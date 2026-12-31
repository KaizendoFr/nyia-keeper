#!/usr/bin/env bash
# SPDX-License-Identifier: AGPL-3.0-or-later OR Proprietary
# Copyright (c) 2024 Nyia Keeper Contributors

# Nyia Keeper - Common Functions for Multi-Assistant Infrastructure
# Shared utilities for all AI assistants in the Nyia Keeper ecosystem

set -e

# macOS ships Bash 3.2 — auto-detect and re-exec under Homebrew Bash 5.x if needed
if [ "${BASH_VERSINFO[0]}" -lt 4 ] && [ -z "${_NYIA_BASH_REEXEC:-}" ]; then
    for _brew_bash in /opt/homebrew/bin/bash /usr/local/bin/bash; do
        if [ -x "$_brew_bash" ]; then
            export _NYIA_BASH_REEXEC=1
            exec "$_brew_bash" "$0" "$@"
        fi
    done
    echo "Error: Bash 4.0+ required. Current version: ${BASH_VERSION}" >&2
    echo "Install modern Bash with: brew install bash" >&2
    exit 1
fi
unset _NYIA_BASH_REEXEC

# Standard bash 4.0+ features used throughout

# Plan 375: all host git goes through nyia_host_git. Missing library = no git at all, never raw
# git (status 3 is the wrapper's own "git was not run"). Candidate pair: dev tree, installed layout.
_nyia_hg_lib="$(dirname "${BASH_SOURCE[0]}")/../lib/host-git.sh"
[[ -f "$_nyia_hg_lib" ]] || _nyia_hg_lib="$(dirname "${BASH_SOURCE[0]}")/../lib/nyiakeeper/host-git.sh"
# shellcheck source=/dev/null
if ! source "$_nyia_hg_lib" 2>/dev/null; then
    echo "Nyia Keeper: $_nyia_hg_lib is missing; git operations are disabled. Reinstall Nyia Keeper." >&2
    nyia_host_git() { return 3; }
    nyia_host_git_skipped() { return 0; }
    nyia_git_launch_gate() { return 1; }
    nyia_git_protect_mounts() { return 1; }
fi
# Plan 415: host messages name box-controlled things (skills, branches) only through this helper. Its lib
# (exclusions-cache-utils.sh, loaded by host-git.sh) missing -> the fixed marker, never the raw name.
declare -f nyia_show_config_text >/dev/null 2>&1 \
    || nyia_show_config_text() { [[ -z "$1" ]] || printf '%s' '(unprintable value)'; }

# Plan 400: missing library = no launch, as above: the check on planted hooks must not vanish silently.
_nyia_aht_lib="$(dirname "${BASH_SOURCE[0]}")/../lib/assistant-hook-trust.sh"
[[ -f "$_nyia_aht_lib" ]] || _nyia_aht_lib="$(dirname "${BASH_SOURCE[0]}")/../lib/nyiakeeper/assistant-hook-trust.sh"
# shellcheck source=/dev/null
if ! source "$_nyia_aht_lib" 2>/dev/null; then
    echo "Nyia Keeper: $_nyia_aht_lib is missing; sessions are disabled. Reinstall Nyia Keeper." >&2
    nyia_assistant_hook_gate() { return 1; }
    nyia_assistant_hook_gate_shared() { return 1; }
    nyia_assistant_hook_session_end() { return 0; }
fi

# Plan 389: missing library = no launch, as above: the read-only binds of the executing config
# files must not vanish silently.
_nyia_pc_lib="$(dirname "${BASH_SOURCE[0]}")/../lib/protected-config.sh"
[[ -f "$_nyia_pc_lib" ]] || _nyia_pc_lib="$(dirname "${BASH_SOURCE[0]}")/../lib/nyiakeeper/protected-config.sh"
# shellcheck source=/dev/null
if ! source "$_nyia_pc_lib" 2>/dev/null; then
    echo "Nyia Keeper: $_nyia_pc_lib is missing; sessions are disabled. Reinstall Nyia Keeper." >&2
    nyia_pc_mount_args() { return 1; }
    nyia_pc_prepare() { return 1; }
    nyia_pc_recheck() { return 1; }
    nyia_pc_session_end() { return 0; }
    nyia_pc_version_check() { return 0; }
    nyia_pc_propagation_root() { printf '%s\n' "${2%/}"; }
    nyia_pc_install_shipped_agents() { return 0; }
fi

# Plan 458 R9: missing library = no session (the check that keeps add-ons out of every mount would vanish).
_nyia_ad_lib="$(dirname "${BASH_SOURCE[0]}")/../lib/addons.sh"
[[ -f "$_nyia_ad_lib" ]] || _nyia_ad_lib="$(dirname "${BASH_SOURCE[0]}")/../lib/nyiakeeper/addons.sh"
# shellcheck source=/dev/null
if ! source "$_nyia_ad_lib" 2>/dev/null; then
    echo "Nyia Keeper: $_nyia_ad_lib is missing; sessions are disabled. Reinstall Nyia Keeper." >&2
    nyia_addon_recheck() { return 1; }
fi

# Plan 459: the --web helpers (T3 Code). The alias check runs on EVERY launch, so a missing library
# disables sessions here too (a plain launch with a writable mount over the cached T3 could alter it).
_nyia_web_lib="$(dirname "${BASH_SOURCE[0]}")/../lib/web-launch.sh"
[[ -f "$_nyia_web_lib" ]] || _nyia_web_lib="$(dirname "${BASH_SOURCE[0]}")/../lib/nyiakeeper/web-launch.sh"
# shellcheck source=/dev/null
if ! source "$_nyia_web_lib" 2>/dev/null; then
    echo "Nyia Keeper: $_nyia_web_lib is missing; sessions are disabled. Reinstall Nyia Keeper." >&2
    nyia_web_alias_check() { return 1; }
    nyia_web_gate() { return 1; }
    nyia_web_gate_early() { return 1; }
    nyia_web_image_ok() { return 1; }
    nyia_web_cli_ok() { return 1; }
fi

# Plan 386: the host side of the unattended launch. Missing library = no session: a launch that was asked
# for --run-skill must not lose its checks silently (the parser sets the flag whether or not this loads).
_nyia_run_lib="$(dirname "${BASH_SOURCE[0]}")/../lib/contract-run.sh"
[[ -f "$_nyia_run_lib" ]] || _nyia_run_lib="$(dirname "${BASH_SOURCE[0]}")/../lib/nyiakeeper/contract-run.sh"
# shellcheck source=/dev/null
if ! source "$_nyia_run_lib" 2>/dev/null; then
    echo "Nyia Keeper: $_nyia_run_lib is missing; sessions are disabled. Reinstall Nyia Keeper." >&2
    nyia_run_host_checks() { return 73; }   # fail closed: the refusal code of this feature
    nyia_run_begin() { return 1; }
    nyia_run_guarded() { return 73; }
fi

# Plan 461: the audit log (host only). The audit never breaks a launch: a missing library = every call is a no-op,
# except --require-audit, which refuses (the user asked for a guaranteed audit).
_nyia_audit_missing=""
for _nyia_au_f in audit-collector.sh contract-audit.sh audit-record.sh; do
    _nyia_au_lib="$(dirname "${BASH_SOURCE[0]}")/../lib/$_nyia_au_f"
    [[ -f "$_nyia_au_lib" ]] || _nyia_au_lib="$(dirname "${BASH_SOURCE[0]}")/../lib/nyiakeeper/$_nyia_au_f"
    # shellcheck source=/dev/null
    source "$_nyia_au_lib" 2>/dev/null || _nyia_audit_missing=1
done
if [[ -n "$_nyia_audit_missing" ]]; then
    nyia_audit_begin() {
        [[ -z "${NYIA_REQUIRE_AUDIT:-}" ]] && return 0
        echo "Nyia Keeper: refusing to launch (--require-audit): an audit library is missing. Reinstall Nyia Keeper." >&2; return 76
    }
    nyia_audit_event() { return 0; }
    nyia_audit_session_start() { return 0; }
    nyia_audit_session_end() { return 0; }
    nyia_audit_refusal() { return 0; }
    nyia_audit_exit_refusal() { return 0; }
    nyia_audit_exit_trap_install() { return 0; }
fi
unset _nyia_au_f _nyia_au_lib

# Plan 484: Herdr compatibility (host only). The one library whose absence changes nothing: without it the
# layer is inactive and the launch is exactly the plain one.
_nyia_herdr_lib="$(dirname "${BASH_SOURCE[0]}")/../lib/herdr-compat.sh"
[[ -f "$_nyia_herdr_lib" ]] || _nyia_herdr_lib="$(dirname "${BASH_SOURCE[0]}")/../lib/nyiakeeper/herdr-compat.sh"
# shellcheck source=/dev/null
if ! source "$_nyia_herdr_lib" 2>/dev/null; then
    nyia_herdr_active() { return 1; }
    nyia_herdr_agent_name() { return 0; }
    nyia_herdr_run_client() { shift; "$@"; }
fi

# Plan 418: missing library = no session (a session would otherwise see every project's state).
_nyia_ps_lib="$(dirname "${BASH_SOURCE[0]}")/../lib/project-state.sh"
[[ -f "$_nyia_ps_lib" ]] || _nyia_ps_lib="$(dirname "${BASH_SOURCE[0]}")/../lib/nyiakeeper/project-state.sh"
# shellcheck source=/dev/null
if ! source "$_nyia_ps_lib" 2>/dev/null; then
    echo "Nyia Keeper: $_nyia_ps_lib is missing; sessions are disabled. Reinstall Nyia Keeper." >&2
    nyia_ps_prepare() { return 1; }
    nyia_ps_mount_args() { return 1; }
    nyia_ps_recheck() { return 1; }
    nyia_ps_data_source() { return 1; }
fi

# === MOUNT EXCLUSIONS INTEGRATION ===
# Load mount exclusions library if available

# A SOURCE CHECKOUT NEVER LOADS THE INSTALLED RELEASE'S LIBRARIES.
#
# The @DEV_BUILD / @RUNTIME_BUILD markers are comments: preprocess-runtime.sh strips one side for the
# shipped build, but in a source checkout BOTH blocks below execute. Every runtime block sources a
# file under ~/.local — the INSTALLED release. Two fixes were tried in order:
#   1. (1f713b6) source the installed copy FIRST so the checkout's copy, sourced last, wins. Right for
#      plain function files, WRONG for load-guarded ones: the installed version-policy.sh /
#      workspace.sh set their `_…_LOADED` guard and the checkout's copy then returns immediately —
#      the installed code wins after all (code review round 2, SF-3, reproduced).
#   2. (this) do not source the installed copies at all in a checkout. Order and guards stop mattering.
# "In a checkout" is decided from the FILESYSTEM next to this file — never from an environment
# variable, which a shipped build could inherit — using the same marker build_docker_image() uses.
# The assignment is unconditional, so a pre-set value in the environment is overwritten.
_NYIA_SOURCE_CHECKOUT=""
_nyia_cf_dir="$(dirname "$(realpath "${BASH_SOURCE[0]}" 2>/dev/null || echo "${BASH_SOURCE[0]}")")"
if [[ -f "$_nyia_cf_dir/../docker/base/Dockerfile" && -f "$_nyia_cf_dir/../scripts/preprocess-runtime.sh" ]]; then
    _NYIA_SOURCE_CHECKOUT=1
fi

# Runtime configuration (always present in dist)
if [[ -z "$_NYIA_SOURCE_CHECKOUT" ]]; then
_exclusions_lib="$HOME/.local/lib/nyiakeeper/mount-exclusions.sh"
if [[ -f "$_exclusions_lib" ]]; then
    source "$_exclusions_lib"
fi
_workspace_lib="$HOME/.local/lib/nyiakeeper/workspace.sh"
if [[ -f "$_workspace_lib" ]]; then
    source "$_workspace_lib"
fi
fi
# Runtime doesn't need mount-exclusions.conf - that's a dev feature

# Load shared utility functions (runtime path).
#
# ⚠️ ORDER IS LOAD-BEARING: this block must stay ABOVE the development override below. The build
# markers are comments, so in a SOURCE checkout both blocks run. This one used to sit AFTER the dev
# block, so on any machine that also had a released nyia installed, the installed
# ~/.local/bin/common/shared.sh was sourced LAST and silently replaced every dev function with the
# released one — the dev tree then defaulted to the published registry image pinned to the INSTALLED
# version (measured 2026-10-08: ghcr.io/…/nyiakeeper-codex:v0.1.0-beta.12 from a dev checkout), which
# is why `--image` was needed on every launch. Runtime first, dev second = the dev copy wins; this is
# the same order the mount-exclusions and input-validation pairs in this file already use.
if [[ -z "$_NYIA_SOURCE_CHECKOUT" && -f "$HOME/.local/bin/common/shared.sh" ]]; then
    source "$HOME/.local/bin/common/shared.sh"
fi

# Development override (removed in dist)

# Load input validation functions for security
if [[ -z "$_NYIA_SOURCE_CHECKOUT" && -f "$HOME/.local/lib/nyiakeeper/input-validation.sh" ]]; then
    source "$HOME/.local/lib/nyiakeeper/input-validation.sh"
fi

# Plan 453: the log level helper. cli-parser.sh loads it first in the launchers; this covers the runtime
# dispatcher and any caller that sources only this file. Candidate pair as for host-git.sh above, plus the
# installed layout. Missing everywhere -> stubs that keep every critical message and drop the rest (a launch
# never fails for a missing helper, and a security notice is never lost).
if ! declare -f nyia_log_debug >/dev/null 2>&1; then
    for _nyia_ll in "$_nyia_cf_dir/../lib/log-level.sh" "$_nyia_cf_dir/../lib/nyiakeeper/log-level.sh" \
        "$HOME/.local/lib/nyiakeeper/log-level.sh"; do
        if [[ -f "$_nyia_ll" ]]; then source "$_nyia_ll"; break; fi
    done
    unset _nyia_ll
fi
if ! declare -f nyia_log_debug >/dev/null 2>&1; then
    validate_log_level() { case "${1-}" in critical|warning|debug) return 0 ;; esac; return 1; }
    _nyia_log_rank() { printf '%s' 0; }
    nyia_log_critical() { printf '%s\n' "${1-}" >&2; }
    nyia_log_warning() { return 0; }
    nyia_log_debug() { return 0; }
fi
# Plan 455: the same promise for the debug masking helpers. A stub prints a fixed word and never its input,
# so a launch with no log-level.sh neither fails nor shows a value.
if ! declare -f nyia_debug_env_args >/dev/null 2>&1; then
    nyia_debug_env_args() { printf '%s' '<not shown>'; }
    nyia_debug_cmd_shape() { printf '%s' '<not shown>'; }
    nyia_debug_env_line() { printf '%s' '<not shown>'; }
fi

# Load auto-update library (runtime only — best-effort, never blocks)
_auto_update_lib="${BASH_SOURCE[0]%/*}/../lib/nyiakeeper/auto-update.sh"
[[ -f "$_auto_update_lib" ]] && source "$_auto_update_lib" 2>/dev/null || true

# Platform-aware Docker user mapping
get_docker_user_args() {
    # Under restrict-local the egress-hardened variant must START as root to apply
    # nftables, then setpriv-drop to the mapped user itself (Plan 280b). So we do NOT
    # pass --user here; the target uid:gid is handed to the entrypoint via env
    # (NYIA_TARGET_UID/NYIA_TARGET_GID) in the launch path instead.
    if [[ "${NYIA_EFFECTIVE_EGRESS_POLICY:-off}" == "restrict-local" ]] && ! uses_docker_desktop; then
        echo ""
        return
    fi
    if uses_docker_desktop; then
        # Docker Desktop (macOS + WSL2) handles file permissions differently
        echo ""
    else
        # On native Linux, preserve host user mapping
        echo "--user $(id -u):$(id -g)"
    fi
}

# The only capabilities the egress start needs once Docker drops them all (Plan 518 R1): apply nft, empty the
# bounding set, become the mapped user (uid, gid). The screens use the same four (_MESH_SCREEN_EGRESS_CAPS).
readonly NYIA_EGRESS_START_CAPS="NET_ADMIN SETPCAP SETUID SETGID"
# Processes and threads together. Highest count measured: 504 (14 test files at once); 4096 is eight times that.
readonly NYIA_SESSION_PIDS_LIMIT=4096

# get_egress_security_args — extra docker args required ONLY under restrict-local
# (Plan 280b): the capabilities of the egress start (all dropped before the session by the entrypoint)
# and disabling IPv6 in the container netns (the firewall is v4; fail-closed if v6
# can't be disabled is enforced in the entrypoint). Empty on the off path.
get_egress_security_args() {
    if [[ "${NYIA_EFFECTIVE_EGRESS_POLICY:-off}" == "restrict-local" ]]; then
        local c
        for c in $NYIA_EGRESS_START_CAPS; do printf -- '--cap-add=%s ' "$c"; done
        echo "--sysctl net.ipv6.conf.all.disable_ipv6=1"
    fi
}

# get_container_hardening_args — Plan 518 R1: the options of every container that runs an assistant or gives
# the user a shell (session, reviewer, debug shell, login). No setuid tool can give rights, no capability even
# for user 0, and a process flood stops at the limit. The screens and the audit collector carry their own.
get_container_hardening_args() {
    echo "--security-opt no-new-privileges --cap-drop ALL --pids-limit $NYIA_SESSION_PIDS_LIMIT"
}

# egress_variant_image_name <base_image> — the egress-hardened variant tag (Plan 280b).
# Convention: append "-egress" to the tag (e.g. nyiakeeper/claude:latest ->
# nyiakeeper/claude:latest-egress). Built from docker/egress/Dockerfile.
egress_variant_image_name() {
    echo "${1}-egress"
}

# _resolve_egress_docker_context — print the docker/ build context dir that contains
# egress/Dockerfile: `$script_dir/../docker`, in a checkout and in an installed release. Non-zero if
# absent. Never the current directory (Plan 499 R2): that is the project, which a session can write.
_resolve_egress_docker_context() {
    if [[ -n "${script_dir:-}" && -f "$script_dir/../docker/egress/Dockerfile" ]]; then
        echo "$script_dir/../docker"; return 0
    fi
    return 1
}

# Identity of a genuine egress-hardened image (Plan 283). The launch path checks THESE,
# never the spoofable "-egress" tag string, before granting NET_ADMIN.
readonly NYIA_EGRESS_INIT_PATH="/usr/local/bin/egress-firewall-init.sh"
readonly NYIA_EGRESS_MIN_FW_VERSION=3   # refuse a variant whose firewall predates fixes (2: Plan 388 host allowlist; 3: Plan 518 no capability left)

# Plan 393 R9 (D-dflt R9, shared with 392): the per-session config contract between this launcher and
# the image (session-config.sh, the exec chokepoint, staging, cleanup). The base image carries
# LABEL org.nyia.session-config=<int>; a launch refuses an image below this number (an old image would
# still write AI files into the project, or miss the session wiring).
#   1: plan 393, per-session config, staging and upgrade cleanup in the container.
#   2: plan 392, the image delivers the Nyia prompt itself; the host no longer links it at the root.
#   3: plan 375, the placeholder guard runs through the image's hooks path; the old entrypoint wrote it
#      into .git/hooks, which is now read-only, so an old image would commit placeholders unguarded.
#   4: plan 391, workspace members left the project's path: an old entrypoint would not find them, skip
#      their git protection, and start CLIs not allowed to work there.
#   5: plan 389, the shared config dir's skills/ and agents/ are read-only in the box: an old entrypoint
#      writes there at start under set -e, and the container ends.
#   6: plan 418, per-project state: an old codex image keeps its DBs in the shared dir (masked: read-only
#      and empty, so it fails), and an old vibe image writes session logs into the project's repo.
readonly NYIA_SESSION_CONFIG_REQUIRED=6

# NYIA_FORCE_OLD_IMAGE_CLI: set to "true" by --force-old-image (lib/cli-parser.sh) for ONE launch only.
# Parser-owned, reset on every parse, never exported, and never read from any config file: project config
# is container-writable (Plan 388), so a session could otherwise lower its own image contract next launch.

# _nyia_image_session_label <image> — the raw org.nyia.session-config label ("" when absent/unreadable).
_nyia_image_session_label() {
    local label
    label=$(docker image inspect --format '{{ index .Config.Labels "org.nyia.session-config" }}' "$1" 2>/dev/null) || label=""
    [[ "$label" == "<no value>" ]] && label=""
    printf '%s' "$label"
}

# _nyia_session_label_ok <label> <min> — a well-formed integer label at or above min.
_nyia_session_label_ok() {
    [[ "$1" =~ ^[0-9]{1,6}$ ]] && (( 10#$1 >= $2 ))
}

# nyia_image_session_capability <image> <min> [assistant] — 0 iff the image's org.nyia.session-config
# label is an integer >= min. Anything else (older, absent, malformed, inspect failure) refuses, naming
# the image that must be rebuilt. --force-old-image starts an integer-labelled old image anyway.
nyia_image_session_capability() {
    local image="$1" min="$2" assistant="${3:-}" label
    label=$(_nyia_image_session_label "$image")
    _nyia_session_label_ok "$label" "$min" && return 0
    if [[ "${NYIA_FORCE_OLD_IMAGE_CLI:-}" == "true" && "$label" =~ ^[0-9]{1,6}$ ]]; then
        _nyia_session_force_warning "$image" "$label" "$min"
        _nyia_session_fix_hint "$image" "$min" "$assistant" print_warning
        return 0
    fi
    print_error "Image '$image' is too old for this Nyia (session-config ${label:-none}, need >= $min)."
    _nyia_session_fix_hint "$image" "$min" "$assistant" print_error
    if [[ "${NYIA_FORCE_OLD_IMAGE_CLI:-}" == "true" ]]; then
        print_error "--force-old-image does not apply: the image has no valid session-config label (not a Nyia image, or unreadable)."
    else
        print_error "To start it anyway for this launch only, with the guards above missing: --force-old-image (see --help)."
    fi
    return 1
}

# _nyia_session_level_risk <level> — what an image BELOW <level> lacks (the table above, user-facing).
_nyia_session_level_risk() {
    case "$1" in
        1) echo "no per-session config: AI files are written into the project, no staging, no upgrade cleanup" ;;
        2) echo "the image does not deliver the Nyia prompt: the session starts without it" ;;
        3) echo "SECURITY: the placeholder guard does not run, so commits with placeholders are NOT blocked" ;;
        4) echo "SECURITY: workspace members are not found, their git protection is skipped, CLIs start where they are not allowed" ;;
        5) echo "the entrypoint writes to the read-only skills/ and agents/ dirs: the container can end at start" ;;
        6) echo "no per-project state: codex keeps its DBs in the masked shared dir (fails), vibe writes session logs into the repo" ;;
        *) echo "a guard this launcher requires (session-config level $1)" ;;
    esac
}

# _nyia_session_force_warning <image> <label> <min> — the loud notice of a forced launch: every level
# the image lacks, so the user sees exactly which guards this session runs without.
_nyia_session_force_warning() {
    local image="$1" label="$2" min="$3" lvl
    print_warning "FORCED by --force-old-image: starting '$image' (session-config $label, need >= $min)."
    print_warning "This session runs WITHOUT these guards:"
    for (( lvl = 10#$label + 1; lvl <= min; lvl++ )); do
        print_warning "  level $lvl: $(_nyia_session_level_risk "$lvl")"
    done
    print_warning "The flag applies to this launch only. Rebuild the image to get the guards back."
}

# _nyia_session_fix_hint <image> <min> <assistant> <printer> — the exact rebuild command(s). A custom
# overlay image records its base (org.nyia.custom-base-ref) and inherits that base's label, so rebuilding
# only the custom layer on an old base reproduces the old number: name the base when it is the culprit.
_nyia_session_fix_hint() {
    local image="$1" min="$2" assistant="$3" printer="$4" base
    base=$(_read_image_label "$image" "$NYIA_CUSTOM_BASE_REF_LABEL" 2>/dev/null) || base=""
    if [[ "$assistant" =~ ^[a-z][a-z0-9-]{0,30}$ ]] && _is_valid_custom_base_ref "$base"; then
        _nyia_custom_chain_hint "$min" "$assistant" "$base" "$printer"
        return 0
    fi
    "$printer" "Update it: nyia update,"
    "$printer" "and rebuild any overlay image built FROM an older one."
}

# _nyia_custom_chain_hint <min> <assistant> <base-ref> <printer> — custom image: is the base itself old?
_nyia_custom_chain_hint() {
    local min="$1" assistant="$2" base="$3" printer="$4" base_label flavor="" custom_cmd
    base_label=$(_nyia_image_session_label "$base")
    flavor=$(_nyia_base_ref_flavor "$base" "$assistant") || flavor=""
    custom_cmd="nyia-${assistant} --build-custom-image${flavor:+ --flavor $flavor} --no-cache"
    if _nyia_session_label_ok "$base_label" "$min"; then
        "$printer" "Its base $base is current (session-config $base_label): rebuild the custom image:"
        "$printer" "  $custom_cmd"
        return 0
    fi
    "$printer" "It is a custom image built FROM $base (session-config ${base_label:-none}): that base is the stale one."
    "$printer" "Rebuilding only the custom image keeps the old number. Rebuild the base first, then the custom image:"
    "$printer" "  $(_nyia_base_rebuild_cmd "$assistant" "$flavor")"
    "$printer" "  $custom_cmd"
}

# _nyia_base_ref_flavor <base-ref> <assistant> — the flavor a base ref names: "" for the assistant image
# (nyiakeeper/claude, ghcr.io/x/nyiakeeper-claude), "python" for ...claude-python. 1 = not a Nyia base.
_nyia_base_ref_flavor() {
    local name
    name=$(_image_ref_repository "$1"); name="${name##*/}"; name="${name#nyiakeeper-}"
    [[ "$name" == "$2" ]] && return 0
    [[ "$name" == "$2"-* ]] || return 1
    printf '%s' "${name#"$2"-}"
}

# _nyia_base_rebuild_cmd <assistant> <flavor> — refreshes the base a custom image is built FROM. Dev
# (local images): a NON --dev build, since --dev tags :dev-<branch> and never touches the :latest base.
_nyia_base_rebuild_cmd() {
    local assistant="$1" flavor="$2"
    if [[ -z "$(get_docker_registry 2>/dev/null)" ]]; then
        echo "nyia-${assistant} --build --no-cache${flavor:+ --flavor $flavor}   # no --dev: --dev never updates :latest"
    else
        echo "nyia update"
    fi
}

# is_egress_hardened_image <image> — true iff <image> carries the org.nyia.egress label,
# its entrypoint is the egress init, and its firewall-version >= the minimum. Returns
# non-zero (NOT hardened / cannot verify) otherwise — callers FAIL CLOSED on non-zero.
is_egress_hardened_image() {
    local fwver
    is_egress_image "$1" || return 1
    fwver=$(docker image inspect --format '{{ index .Config.Labels "org.nyia.egress-firewall-version" }}' "$1" 2>/dev/null) || return 1
    [[ "$fwver" =~ ^[0-9]+$ && "$fwver" -ge "$NYIA_EGRESS_MIN_FW_VERSION" ]]
}

# is_egress_image <image> — true for an egress variant of ANY firewall version (label and entrypoint only).
# The "cannot be selected directly" refusals use this one: an old variant is still an egress image.
is_egress_image() {
    local image="$1"
    command -v docker >/dev/null 2>&1 || return 1

    local label ep0 eplen
    label=$(docker image inspect --format '{{ index .Config.Labels "org.nyia.egress" }}' "$image" 2>/dev/null) || return 1
    [[ "$label" == "1" ]] || return 1

    # EXACT entrypoint match, not a substring (M1): a hostile image could embed the path
    # inside a sh -c wrapper and pass a substring check. Require a single-element vector
    # equal to the canonical init path.
    ep0=$(docker image inspect --format '{{ index .Config.Entrypoint 0 }}' "$image" 2>/dev/null) || return 1
    eplen=$(docker image inspect --format '{{ len .Config.Entrypoint }}' "$image" 2>/dev/null) || return 1
    [[ "$eplen" == "1" && "$ep0" == "$NYIA_EGRESS_INIT_PATH" ]] || return 1

    return 0
}

# _is_trusted_egress_source <image> — true iff the image is safe to grant NET_ADMIN to
# (M2). A remote image (registry host with a dot or :port before the first '/') must be
# the known nyiakeeper namespace; a LOCAL image (no registry host — e.g. nyiakeeper/...
# the user built themselves) is trusted. Blocks `--image evil.io/x` from escalating to
# NET_ADMIN via the -egress path.
readonly NYIA_TRUSTED_EGRESS_REGISTRY="ghcr.io/kaizendofr/"
_is_trusted_egress_source() {
    local image="$1"
    local first="${image%%/*}"
    # No registry host (first segment has no '.' and no ':') => local image => trusted.
    if [[ "$image" != */* ]] || [[ "$first" != *.* && "$first" != *:* ]]; then
        return 0
    fi
    [[ "$image" == "$NYIA_TRUSTED_EGRESS_REGISTRY"* ]]
}

# Platform-aware Docker network configuration
# Dedicated bridge network for the egress-restricted topology (Plan 280). Created on
# demand; the Phase-B firewall + the Phase-C sidecar attach to this same network.
readonly NYIA_EGRESS_BRIDGE_NAME="nyia-egress"

get_docker_network_args() {
    # restrict-local (Plan 280a): leave host networking for the container's OWN netns
    # — the prerequisite for the in-container egress firewall (Phase B). On native
    # Linux that means a dedicated bridge + host-gateway so host services (ollama)
    # stay reachable. On Docker Desktop the default is already a bridge.
    if [[ "${NYIA_EFFECTIVE_EGRESS_POLICY:-off}" == "restrict-local" ]]; then
        if uses_docker_desktop; then
            # Already a separate netns; host-gateway keeps host services reachable.
            echo "--add-host=host.docker.internal:host-gateway"
        else
            echo "--network $NYIA_EGRESS_BRIDGE_NAME --add-host=host.docker.internal:host-gateway"
        fi
        return
    fi

    if uses_docker_desktop; then
        # Docker Desktop (macOS + WSL2) doesn't support --network host
        # Use default bridge network
        echo ""
    else
        # On native Linux, use host networking for direct access
        echo "--network host"
    fi
}

# ensure_egress_bridge_network — create the dedicated bridge if missing (Plan 280a).
# Returns non-zero if the network cannot be ensured (caller fails closed).
ensure_egress_bridge_network() {
    command -v docker >/dev/null 2>&1 || return 1
    docker network inspect "$NYIA_EGRESS_BRIDGE_NAME" >/dev/null 2>&1 && return 0
    docker network create --driver bridge "$NYIA_EGRESS_BRIDGE_NAME" >/dev/null 2>&1
}

# _nyia_load_project_trust — load lib/command-policy.sh, which loads lib/project-trust.sh (Plan 388),
# from the dev tree or the installed layout. 1 = not available (the caller fails closed).
_nyia_load_project_trust() {
    declare -f nyia_pt_gate_settings >/dev/null 2>&1 && declare -f _source_config_key >/dev/null 2>&1 && return 0
    local _c
    for _c in "${script_dir:-.}/../lib/command-policy.sh" "$HOME/.local/lib/nyiakeeper/command-policy.sh"; do
        [[ -f "$_c" ]] || continue
        source "$_c"
        declare -f nyia_pt_gate_settings >/dev/null 2>&1 || source "${_c%/*}/project-trust.sh" 2>/dev/null || true
        break
    done
    declare -f nyia_pt_gate_settings >/dev/null 2>&1 && return 0
    print_error "Nyia Keeper: the project trust library (lib/project-trust.sh) is missing; refusing"
    return 1
}

# setup_egress_for_launch <assistant_cli> <project_path>
# Resolve + export the effective egress policy and, under restrict-local on native
# Linux, ensure the dedicated bridge exists. FAIL-CLOSED: returns non-zero if the
# bridge cannot be created so the caller refuses to launch (Plan 280a). Must be
# called (not in a subshell) before get_docker_network_args so the export persists.
setup_egress_for_launch() {
    local assistant_cli="$1"
    local project_path="$2"

    if ! declare -f resolve_and_export_egress_policy >/dev/null 2>&1; then
        local _pol_dev="$script_dir/../lib/command-policy.sh"
        local _pol_inst="$HOME/.local/lib/nyiakeeper/command-policy.sh"
        [[ -f "$_pol_dev" ]] && source "$_pol_dev"
        [[ ! -f "$_pol_dev" && -f "$_pol_inst" ]] && source "$_pol_inst"
    fi
    if ! declare -f resolve_and_export_egress_policy >/dev/null 2>&1; then
        export NYIA_EFFECTIVE_EGRESS_POLICY="off"   # can't resolve -> today's behavior
        return 0
    fi

    resolve_and_export_egress_policy "$assistant_cli" "$project_path" || return 1
    [[ "${NYIA_EFFECTIVE_EGRESS_POLICY:-off}" != "restrict-local" ]] && return 0

    print_verbose "network egress policy: restrict-local (assistant: $assistant_cli)"

    # v1 enforcement is native-Linux only. On Docker Desktop / WSL2 the host uid:gid
    # mapping differs and the firewall variant is unverified — refuse with a clear
    # message rather than start and FATAL deep in the entrypoint. (Plan 280 v1 scope.)
    if uses_docker_desktop; then
        print_error "network_egress_policy=restrict-local currently works on native Linux only."
        print_error "Docker Desktop / WSL2 support is a planned follow-up (the firewall must run"
        print_error "inside the Docker VM and is not yet validated there) — not a permanent limit."
        print_error "For now, set 'nyia config project network_egress_policy=off' to launch here."
        return 1
    fi

    if ! ensure_egress_bridge_network; then
        print_error "network egress: could not create the '$NYIA_EGRESS_BRIDGE_NAME' bridge."
        print_error "Refusing to launch under restrict-local (FAIL-CLOSED)."
        return 1
    fi
    # Plan 388: the firewall gets the allowlist the HOST built (global entries + the project entries
    # approved on this host); the egress image never reads the project lists itself.
    local _allow
    if ! _nyia_load_project_trust || ! _allow="$(nyia_pt_effective_allowlist "$project_path")"; then
        print_error "network egress: the allowlist could not be built (see above). Refusing to launch (FAIL-CLOSED)."
        return 1
    fi
    docker_env_args+=(-e "NYIA_EGRESS_ALLOWLIST=$_allow")
    # The variant entrypoint starts as root, applies nft, then setpriv-drops to this
    # uid:gid (we dropped --user above). docker_env_args is the caller's local array
    # (dynamic scope).
    docker_env_args+=(-e NYIA_TARGET_UID="$(id -u)")
    docker_env_args+=(-e NYIA_TARGET_GID="$(id -g)")
    # Tell the container entrypoint a firewall is expected (drives fail-closed there).
    docker_env_args+=(-e NYIA_EGRESS_POLICY="restrict-local")
    [[ "${ENABLE_RAG:-}" == "true" ]] && docker_env_args+=(-e NYIA_EGRESS_RAG="true")
    return 0
}

# === CONFIGURATION ===
ensure_directory_exists() {
    local dir="$1"
    if [[ ! -d "$dir" ]]; then
        mkdir -p "$dir" || {
            print_error "Cannot create directory: $dir"
            return 1
        }
    fi
}

# Generate commented config from example file
generate_commented_config() {
    local example_file="$1"
    local target_file="$2"
    
    if [[ ! -f "$example_file" ]]; then
        return 1
    fi
    
    # Read the example file and enhance with comments
    {
        echo "# Auto-generated config - customize as needed"
        echo "# Generated on $(date)"
        echo "# Based on: $(basename "$example_file")"
        echo ""
        
        while IFS= read -r line; do
            # Skip existing comment-only lines at the top
            if [[ "$line" =~ ^[[:space:]]*# ]] && [[ ! "$line" =~ ^#[[:space:]]*=== ]]; then
                echo "$line"
            elif [[ "$line" =~ ^[[:space:]]*$ ]]; then
                echo "$line"
            elif [[ "$line" =~ ^[[:space:]]*([A-Z_]+)= ]]; then
                # Add inline comment for config values
                local var_name; var_name="$(echo "$line" | sed 's/^[[:space:]]*\([A-Z_]*\)=.*/\1/')" || true
                case "$var_name" in
                    ASSISTANT_NAME)
                        echo "$line  # Assistant identifier"
                        ;;
                    BASE_IMAGE_NAME)
                        echo "$line  # Docker image name"
                        ;;
                    ALLOW_DEV_IMAGES)
                        echo "$line  # Enable branch-specific development images"
                        ;;
                    AUTH_METHOD)
                        echo "$line  # Authentication method (oauth2, api_key, etc.)"
                        ;;
                    *)
                        echo "$line"
                        ;;
                esac
            else
                echo "$line"
            fi
        done < "$example_file"
        
        echo ""
        echo "# === ADVANCED OPTIONS ==="
        echo "# Uncomment and modify these for custom setups:"
        echo "# CUSTOM_ENTRYPOINT=\"/custom/entrypoint.sh\""
        echo "# ADDITIONAL_ENV_VARS=\"KEY1=value1,KEY2=value2\""
        echo "# MEMORY_LIMIT=\"2g\""
        echo "# CPU_LIMIT=\"1.0\""
        echo ""
        echo "# For more options, see: $(basename "$example_file")"
        
    } > "$target_file"
}

# Validate assistant configuration file
validate_config() {
    local config_file="$1"
    local required_fields=("ASSISTANT_NAME" "ASSISTANT_CLI" "BASE_IMAGE_NAME" "DOCKERFILE_PATH" "CONTEXT_DIR_NAME")

    # Check if file exists and is readable
    [[ -f "$config_file" && -r "$config_file" ]] || return 1

    # Check for required fields
    for field in "${required_fields[@]}"; do
        if ! grep -q "^${field}=" "$config_file" 2>/dev/null; then
            return 1  # Missing required field
        fi
    done
    return 0  # Valid config
}

# Repair broken assistant configuration by adding missing required fields
repair_config() {
    local config_file="$1"
    local example_file="$2"
    local assistant_name="$3"

    echo "Repairing configuration: $(basename "$config_file")" >&2

    # Add missing required fields with defaults
    if ! grep -q "^ASSISTANT_NAME=" "$config_file" 2>/dev/null; then
        echo "ASSISTANT_NAME=\"$assistant_name\"" >> "$config_file"
        echo "  Added: ASSISTANT_NAME" >&2
    fi

    if ! grep -q "^ASSISTANT_CLI=" "$config_file" 2>/dev/null; then
        echo "ASSISTANT_CLI=\"$assistant_name\"" >> "$config_file"
        echo "  Added: ASSISTANT_CLI" >&2
    fi

    if ! grep -q "^BASE_IMAGE_NAME=" "$config_file" 2>/dev/null; then
        echo "BASE_IMAGE_NAME=\"nyiakeeper-$assistant_name\"" >> "$config_file"
        echo "  Added: BASE_IMAGE_NAME" >&2
    fi

    # Add other required fields from example
    for field in DOCKERFILE_PATH CONTEXT_DIR_NAME; do
        if ! grep -q "^${field}=" "$config_file" 2>/dev/null; then
            local value; value="$(grep "^${field}=" "$example_file" 2>/dev/null | head -1)" || true
            if [[ -n "$value" ]]; then
                echo "$value" >> "$config_file"
                echo "  Added: $field" >&2
            fi
        fi
    done
}

# comment_out_legacy_opencode_defaults <opencode.conf> — one-time, idempotent (Plan 340). Confs generated
# before Plan 340 carry the EXAMPLE defaults `OLLAMA_HOST="localhost:11434"` and
# `OLLAMA_DEFAULT_MODEL="llama3.2"` as ACTIVE lines. Now that these keys cross into the container they
# would be probed / warned about on every launch for users who never chose them (localhost is not
# reachable from a Docker Desktop box; llama3.2 is rarely installed). Only those two exact lines are
# commented out, with a note; any other value is the user's choice and stays. Returns 0 iff it changed
# the file.
comment_out_legacy_opencode_defaults() {
    local conf="$1"
    [[ -f "$conf" && -w "$conf" ]] || return 1
    grep -qE '^(OLLAMA_HOST="localhost:11434"|OLLAMA_DEFAULT_MODEL="llama3.2")[[:space:]]*(#.*)?$' "$conf" || return 1
    sed -i -E 's|^(OLLAMA_HOST="localhost:11434"[[:space:]]*(#.*)?)$|# \1   # commented out by Nyia (Plan 340): empty = auto-detect; uncomment to enforce|; s|^(OLLAMA_DEFAULT_MODEL="llama3.2"[[:space:]]*(#.*)?)$|# \1   # commented out by Nyia (Plan 340): empty = first detected model; uncomment to enforce|' "$conf"
    echo "ℹ️  $(basename "$conf"): the pre-installed OLLAMA_HOST / OLLAMA_DEFAULT_MODEL example defaults were commented out (they now reach the container — empty means auto-detect). Uncomment them to enforce those values." >&2
    return 0
}

# Strip assistant fields a prior buggy repair_config wrongly appended to a NON-assistant config
# (e.g. network-allow.conf) — those lines break the egress allowlist parser (proto host port). (Plan 300)
_strip_assistant_pollution() {
    local f="$1"
    [[ -f "$f" && -w "$f" ]] || return 0
    grep -qE '^(ASSISTANT_NAME|ASSISTANT_CLI|BASE_IMAGE_NAME|DOCKERFILE_PATH|CONTEXT_DIR_NAME)=' "$f" || return 0
    local tmp rc
    tmp="$(mktemp)" || return 0
    # grep -v exits 1 when EVERY line matched (all-pollution file -> empty result), which is still a
    # valid cleaned file; only exit >=2 is a real error. Written as an &&/|| list so `set -e` doesn't
    # abort on exit 1. (Plan 300 / code-review SF-2)
    grep -vE '^(ASSISTANT_NAME|ASSISTANT_CLI|BASE_IMAGE_NAME|DOCKERFILE_PATH|CONTEXT_DIR_NAME)=' "$f" > "$tmp" && rc=0 || rc=$?
    if [[ "$rc" -le 1 ]]; then
        mv "$tmp" "$f"
    else
        rm -f "$tmp"
    fi
}

# Auto-generate assistant config files from examples
generate_default_assistant_configs() {
    local user_config_dir="$1"
    local project_config_dir="$2"
    
    # Create config subdirectory
    local config_subdir="$user_config_dir/config"
    ensure_directory_exists "$config_subdir"
    # Plan 419: a hand-made legacy openai-codex.conf becomes codex.conf BEFORE codex.conf is generated
    # (silent; the launch reports a failure). While it still exists, codex.conf is not generated.
    local legacy_codex=""
    if [[ -e "$config_subdir/openai-codex.conf" || -L "$config_subdir/openai-codex.conf" ]]; then
        declare -f migrate_legacy_codex_conf >/dev/null 2>&1 \
            && migrate_legacy_codex_conf "$config_subdir" "$user_config_dir" default || :
        [[ -e "$config_subdir/openai-codex.conf" || -L "$config_subdir/openai-codex.conf" ]] && legacy_codex=1
    fi
    
    # Create assistant-specific directories (critical for Docker mount persistence)
    for conf_file in "$project_config_dir"/*.conf.example; do
        if [[ -f "$conf_file" ]]; then
            local assistant_name; assistant_name="$(basename "$conf_file" .conf.example)"
            # Skip non-assistant configs (nyia global, network-allow egress, …): an example is an
            # assistant config iff it declares ASSISTANT_CLI= (Plan 300).
            grep -qE '^ASSISTANT_CLI=' "$conf_file" || continue
            local assistant_dir="$user_config_dir/$assistant_name"
            ensure_directory_exists "$assistant_dir"
        fi
    done
    
    # Copy example files to user config directory
    for example_file in "$project_config_dir"/*.conf.example; do
        if [[ -f "$example_file" ]]; then
            local example_basename; example_basename="$(basename "$example_file")"
            local user_example="$config_subdir/$example_basename"
            
            # Always update example files (they might have changed)
            cp "$example_file" "$user_example"
            
            # Generate or repair .conf file
            local base_name; base_name="$(basename "$example_file" .conf.example)"
            local target_file="$config_subdir/${base_name}.conf"

            if [[ ! -f "$target_file" && "$base_name" == codex && -n "$legacy_codex" ]]; then
                :   # Plan 419: not generated while the legacy file exists (the launch reads it)
            elif [[ ! -f "$target_file" ]]; then
                # Generate new config
                generate_commented_config "$example_file" "$target_file"
                if [[ "$VERBOSE" == "true" ]]; then
                    print_info "Generated new config: ${base_name}.conf"
                fi
            elif ! grep -qE '^ASSISTANT_CLI=' "$example_file"; then
                # Non-assistant config (nyia global, network-allow egress): generated above if
                # missing, never assistant-validated/repaired. Strip any pollution a prior buggy
                # repair injected into network-allow.conf (breaks the egress parser). (Plan 300)
                [[ "$base_name" == "network-allow" ]] && _strip_assistant_pollution "$target_file"
            elif ! validate_config "$target_file"; then
                # Repair existing broken config
                repair_config "$target_file" "$example_file" "$base_name"
                [[ "$base_name" == "opencode" ]] && comment_out_legacy_opencode_defaults "$target_file"
            elif [[ "$base_name" == "opencode" ]] && comment_out_legacy_opencode_defaults "$target_file"; then
                :   # a valid conf that carried the pre-340 example defaults, now commented (once)
            else
                # Config exists and is valid - no action needed
                if [[ "$VERBOSE" == "true" ]]; then
                    print_verbose "Config valid: ${base_name}.conf"
                fi
            fi
        fi
    done
}

# Ensure prompts directory exists with templates
ensure_prompts_directory() {
    local nyia_home="$1"
    local prompts_dir="$nyia_home/prompts"

    # Always ensure directory exists
    ensure_directory_exists "$prompts_dir"

    # Generate templates if README is missing (indicates first setup)
    if [[ ! -f "$prompts_dir/README.md" ]]; then
        generate_user_prompts_templates "$prompts_dir"
    fi
}

# Ensure project-level prompts directory exists with templates.
# Plan 373 FINAL review MF2: this runs on EVERY launch and .nyiakeeper/prompts/ lies in
# the container-writable project, so it may be a planted link (a linked prompts/ made
# the host write six templates into a directory the container chose). The no-follow
# mkdir refuses a link at any level; the seeders write through the safe writer.
ensure_project_prompts_directory() {
    local project_path="$1"
    local project_prompts_dir="$project_path/.nyiakeeper/prompts"

    # Seed only when the README is truly absent (`! -f` is also true for a dangling link).
    if _shared_need_safe_writer \
       && nyia_safe_mkdir_under "$project_path" ".nyiakeeper/prompts" \
       && _shared_is_absent "$project_prompts_dir/README.md"; then
        generate_project_prompts_templates "$project_prompts_dir"
    fi

    # Auto-create shared/private structure for all projects (Plan 180). Independent of the
    # prompts dir: it guards its own writes (Plan 373 SF-2).
    init_shared_structure "$project_path" "quiet"
}

# Ensure Nyia private/session/runtime entries are in the project's .gitignore (Plan 248)
# Replaces the old single-entry ensure_private_in_gitignore (Plan 201).
#
# Contract: auto-ignore private, session, and runtime dirs.
# Explicitly NOT ignored (trackable): .nyiakeeper/shared/**, exclusions.conf,
# nyia.conf, {assistant}.conf, {assistant}/overlay/**.
#
# Only appends, never removes lines. Safe to call multiple times (dedup per entry).
# Creates .gitignore if it does not exist.
# NYIA_TEMP_GITIGNORE_MIGRATION — TEMPORARY self-heal (Plan 309; REMOVE-AFTER colleagues migrate).
# A legacy whole-directory `.nyiakeeper/` / `/.nyiakeeper/` line fully excludes the dir, and per git's
# "cannot re-include under a fully-excluded parent" rule it SILENTLY defeats the shared/ re-include.
# Rewrite that exact line to `/.nyiakeeper/*` so the re-includes work. Conservative: touches ONLY that
# line, removes nothing else, idempotent (won't match once already `/.nyiakeeper/*`).
migrate_legacy_nyia_gitignore() {
    local project_path="$1"
    local gitignore="$project_path/.gitignore"
    [[ -f "$gitignore" ]] || return 0
    if grep -qE '^/?\.nyiakeeper/$' "$gitignore" 2>/dev/null; then
        local tmp; tmp=$(mktemp) || return 0
        if sed -E 's#^/?\.nyiakeeper/$#/.nyiakeeper/*#' "$gitignore" > "$tmp" 2>/dev/null; then
            mv "$tmp" "$gitignore" && print_status "Repaired legacy '.nyiakeeper/' .gitignore rule -> '/.nyiakeeper/*' so shared/ can be committed"
        else
            rm -f "$tmp"
        fi
    fi
}

ensure_nyia_gitignore() {
    local project_path="$1"
    local gitignore="$project_path/.gitignore"

    # Self-heal a legacy whole-dir exclusion first so the re-includes below can take effect (Plan 309).
    # Guarded so partial sourcing (unit tests extracting only this fn) never crashes under set -e.
    declare -F migrate_legacy_nyia_gitignore >/dev/null 2>&1 && migrate_legacy_nyia_gitignore "$project_path"

    # Deny-all-contents + re-include ONLY the shareable team paths (Plan 309). Deny-all (rather than a
    # selective allow-list) so machine-specific junk under .nyiakeeper/ — caches, vector-db, assistant
    # config dirs, analysis/session notes — is never accidentally committed. Order matters: the deny-all
    # precedes its re-includes; the whatsup/.seen.json re-ignore follows the whatsup/ re-include.
    local entries=(
        "/.nyiakeeper/*"
        "!/.nyiakeeper/shared/"
        "!/.nyiakeeper/exclusions.conf"
        "!/.nyiakeeper/workspace.conf"
        "!/.nyiakeeper/whatsup/"
        "/.nyiakeeper/whatsup/.seen.json"
        # Assistant runtime dirs live OUTSIDE .nyiakeeper/ (credentials, session state) — ignore separately
        ".claude/"
        ".codex/"
        ".opencode/"
        ".vibe/"
    )

    for entry in "${entries[@]}"; do
        # Skip if already present (exact line match, dedup)
        if [[ -f "$gitignore" ]] && grep -qFx "$entry" "$gitignore" 2>/dev/null; then
            continue
        fi

        # Ensure file ends with newline before appending
        if [[ -f "$gitignore" ]] && [[ -s "$gitignore" ]]; then
            if [[ "$(tail -c 1 "$gitignore" 2>/dev/null | wc -l)" -eq 0 ]]; then
                printf '\n' >> "$gitignore"
            fi
        fi

        printf '%s\n' "$entry" >> "$gitignore"
    done
}

# Backward compat alias — old callers still work
ensure_private_in_gitignore() {
    ensure_nyia_gitignore "$@"
}

# Ensure .nyiakeeper/whatsup/.seen.json is listed in the project's .gitignore (Plan 258)
# Per-machine whatsup read state must never be committed. Committed news entries
# under .nyiakeeper/whatsup/entries/ are intentionally NOT ignored.
# Only appends, never removes lines. Safe to call multiple times (dedup check).
# Creates .gitignore if it does not exist.
ensure_whatsup_seen_in_gitignore() {
    local project_path="$1"
    local gitignore="$project_path/.gitignore"
    local entry=".nyiakeeper/whatsup/.seen.json"

    # Check if entry already present (exact line match)
    if [[ -f "$gitignore" ]]; then
        if grep -qFx "$entry" "$gitignore" 2>/dev/null; then
            return 0
        fi
    fi

    # Ensure file ends with newline before appending (avoid joining lines)
    if [[ -f "$gitignore" ]] && [[ -s "$gitignore" ]]; then
        if [[ "$(tail -c 1 "$gitignore" 2>/dev/null | wc -l)" -eq 0 ]]; then
            printf '\n' >> "$gitignore"
        fi
    fi

    printf '%s\n' "$entry" >> "$gitignore"
}

# Initialize .nyiakeeper/shared/ and .nyiakeeper/private/ project structure
# Auto-adds .nyiakeeper/private/ to .gitignore if not already present (Plan 201)
# Placeholder README of a shared subdir. Plan 393: skills and agents are staged inside the container
# for each session (docker/shared/session-stage.sh); prompts and config are still read at launch.
_shared_readme_text() {
    local subdir="$1"
    printf '# Shared %s\n\nPlace %s here to share them with your team via project git.\n' "${subdir^}" "$subdir"
    case "$subdir" in
        skills|agents) printf '%s\n' "They are staged for each session, never copied into the project;" \
                                     "vibe and codex get no shared agents." ;;
        *)             printf '%s\n' "These are propagated to each assistant at launch." ;;
    esac
}

# Usage: init_shared_structure <project_path> [quiet]
#   quiet mode: create dirs silently (used by auto-init in ensure_project_prompts_directory)
#   verbose mode (default): print summary and gitignore guidance
init_shared_structure() {
    local project_path="$1"
    local mode="${2:-verbose}"
    local shared_base="$project_path/.nyiakeeper/shared"
    local private_base="$project_path/.nyiakeeper/private"

    local created=0
    _shared_need_safe_writer || return 1

    # Plan 357 (R4): this runs BEFORE any content is created below, so no private file exists without its
    # ignore rule, not even for the length of one launch step.
    # Auto-add Nyia private/session/runtime entries to .gitignore (Plan 248)
    # Only runs when PROJECT_PATH is inside a git work tree — .gitignore has no meaning
    # outside git repos (Plan 236 invariant).
    # Plan 356: the hide_footprint mode decides WHERE the rules go (one write-once block in .gitignore,
    # or a translated block in .git/info/exclude). The legacy per-line writers stay as the fallback when
    # the policy lib cannot be loaded, so the protection never silently disappears.
    if nyia_host_git "$project_path" rev-parse --is-inside-work-tree &>/dev/null; then
        if _nyia_need_footprint_lib 2>/dev/null; then
            nyia_apply_gitignore_policy "$project_path"
        else
            ensure_nyia_gitignore "$project_path"
            # Per-machine whatsup read state — must not be committed (Plan 258)
            ensure_whatsup_seen_in_gitignore "$project_path"
        fi
    fi

    # Create shared directories with README placeholders. Plan 373 review SF-2: no-follow
    # mkdir per level and nyia_safe_write_under, so a linked shared/ or a dangling README
    # is refused instead of being created in its target.
    for subdir in skills agents prompts config; do
        local dir="$shared_base/$subdir"
        if [[ ! -d "$dir" || -L "$dir" ]]; then
            nyia_safe_mkdir_under "$project_path" ".nyiakeeper/shared/$subdir" || return 1
            created=$((created + 1))
        fi
        if _shared_is_absent "$dir/README.md"; then
            _shared_readme_text "$subdir" \
                | nyia_safe_write_under "$project_path" ".nyiakeeper/shared/$subdir/README.md" || return 1
        fi
    done

    # Create private directory (empty)
    if [[ ! -d "$private_base" || -L "$private_base" ]]; then
        nyia_safe_mkdir_under "$project_path" ".nyiakeeper/private" || return 1
        created=$((created + 1))
    fi

    # Create whatsup news entries directory (Plan 258)
    # Entries are committed (team news); .seen.json read state is gitignored.
    local whatsup_entries="$project_path/.nyiakeeper/whatsup/entries"
    if [[ ! -d "$whatsup_entries" || -L "$whatsup_entries" ]]; then
        nyia_safe_mkdir_under "$project_path" ".nyiakeeper/whatsup/entries" || return 1
        created=$((created + 1))
    fi

    # In quiet mode, skip all output (used by auto-init)
    if [[ "$mode" == "quiet" ]]; then
        return 0
    fi

    # Verbose mode: print summary and guidance
    if [[ $created -gt 0 ]]; then
        print_success "Created shared/private project structure"
    else
        print_info "Shared/private structure already exists"
    fi
    echo ""
    echo "  Shared (commit to git):"
    echo "    $shared_base/skills/    — shared skills (need SKILL.md)"
    echo "    $shared_base/agents/    — shared agents (all assistants)"
    echo "    $shared_base/prompts/   — shared prompt overlays"
    echo "    $shared_base/config/    — shared config (read-only)"
    echo ""
    echo "  Private (git-ignored):"
    echo "    $private_base/          — local credentials, context"
    echo ""
}

# Generate user prompts directory with templates and README
generate_user_prompts_templates() {
    local prompts_dir="$1"
    
    # Create README.md if it doesn't exist
    local readme_file="$prompts_dir/README.md"
    if [[ ! -f "$readme_file" ]]; then
        cat > "$readme_file" << 'EOF'
# Nyia Keeper User Prompt Customization

This directory allows you to customize the system prompts for all Nyia Keeper assistants.

## How It Works

Nyia Keeper uses a layered prompt system. Your custom prompts are merged with the system prompts in this order:

1. **Protected System Constraints** (cannot be overridden)
2. **Nyia Core, then the Session Role** (the core cannot be overridden; the role is one file, `dev` by
   default: choose another with `nyia config project role=<name>`, see docs/ROLES.md)
3. **Your Base Customizations** (`base-overrides.md`) ← YOU CUSTOMIZE HERE
4. **Assistant-Specific System Prompts** (claude, codex, etc.)
5. **Your Assistant Customizations** (`{assistant}-overrides.md`) ← YOU CUSTOMIZE HERE
6. **Project-Specific Overrides** (in project's `.nyiakeeper/prompts/`)
7. **Protected System Enforcement** (cannot be overridden)

## Available Customization Files

### Universal Customizations
- **`base-overrides.md`** - Customize behavior for ALL assistants
  - Communication style (tone, verbosity, explanation level)
  - Code quality preferences and standards
  - Development philosophy and approaches
  - Git workflow preferences

### Assistant-Specific Customizations
- **`claude-overrides.md`** - Customize Claude's behavior
- **`opencode-overrides.md`** - Customize OpenCode's behavior
- **`codex-overrides.md`** - Customize Codex's behavior

## Getting Started

1. **Copy an example file:**
   ```bash
   cp base-overrides.md.example base-overrides.md
   ```

2. **Edit the file with your preferences:**
   ```bash
   nano base-overrides.md
   ```

3. **Test your changes:**
   ```bash
   nyia-claude --verbose
   ```
   Look for "User Base Customizations" in the generated prompt.

## Example Customizations

### Change Communication Style
```markdown
# base-overrides.md
## Communication Preferences
- Use casual, friendly tone instead of professional
- Be more verbose with explanations
- Always ask clarifying questions before starting work
```

### Customize Code Standards
```markdown
# base-overrides.md
## Code Quality Standards
- Always use TypeScript instead of JavaScript
- Prefer functional programming patterns
- Include comprehensive JSDoc comments
- Write tests for every function
```

### Assistant-Specific Behavior
```markdown
# claude-overrides.md
## Claude-Specific Preferences
- Always create detailed architectural diagrams
- Focus on security analysis in code reviews
- Use formal language for documentation
```

## File Locations

- **User Global**: `~/.config/nyiakeeper/prompts/` (this directory)
- **Project Specific**: `{project}/.nyiakeeper/prompts/`
- **System Prompts**: `{nyiakeeper}/docker/shared/system-prompts/`
- **Your own roles**: `~/.config/nyiakeeper/roles/<name>.md` (a role replaces the built-in role text)

## Troubleshooting

### My changes aren't taking effect
1. Check file name matches exactly (case sensitive)
2. Ensure file has `.md` extension
3. Run with `--verbose` to see prompt composition
4. Regenerate prompt: remove `.nyiakeeper/{assistant}/ASSISTANT.md`

### Syntax errors in generated prompts
1. Use proper Markdown syntax
2. Test your Markdown in a preview tool
3. Avoid conflicting with system constraints

### Need help?
Check the role files in `docker/shared/system-prompts/roles/` for examples of proper syntax and structure.
EOF
        if [[ "$VERBOSE" == "true" ]]; then
            print_info "Generated prompts README: prompts/README.md"
        fi
    fi
    
    # Create example files if they don't exist
    create_prompt_example_file "$prompts_dir/base-overrides.md.example" "Universal Base" "all assistants"
    create_prompt_example_file "$prompts_dir/claude-overrides.md.example" "Claude" "Claude assistant"
    create_prompt_example_file "$prompts_dir/opencode-overrides.md.example" "OpenCode" "OpenCode assistant"
    create_prompt_example_file "$prompts_dir/codex-overrides.md.example" "Codex" "Codex assistant"
}

# Generate project-level prompts directory with templates and README
# Plan 373 FINAL review MF2: <prompts_dir> is under the project's .nyiakeeper/, so each
# file is written by the no-follow writer (parents checked from the project root) and only
# when nothing, not even a dangling link, holds its name.
generate_project_prompts_templates() {
    local prompts_dir="$1"

    # Create README.md if it doesn't exist
    local readme_file="$prompts_dir/README.md"
    if _shared_is_absent "$readme_file"; then
        nyia_safe_write_control_path "$readme_file" << 'EOF' || return 1
# Project-Level Prompt Customization

This directory allows you to customize prompts specifically for this project.

## How It Works

Project prompts override global prompts and are applied in this order:
1. Global prompts (`~/.config/nyiakeeper/prompts/`)
2. **Project prompts** (this directory) ← HIGHEST PRIORITY

## Available Files

### Project-Wide Customizations
- **`project-overrides.md`** - Custom behavior for ALL assistants in this project
  - Project-specific coding standards
  - Domain-specific terminology and approaches
  - Project workflow preferences

### Assistant-Specific Project Customizations
- **`claude-project.md`** - Claude customizations for this project
- **`opencode-project.md`** - OpenCode customizations for this project
- **`codex-project.md`** - Codex customizations for this project

## Quick Start

1. **Create project-wide overrides:**
   ```bash
   cp project-overrides.md.example project-overrides.md
   nano project-overrides.md
   ```

2. **Create assistant-specific overrides:**
   ```bash
   cp claude-project.md.example claude-project.md
   nano claude-project.md
   ```

## Examples

Common project customizations:
- Domain-specific language and terminology
- Project-specific coding standards and patterns
- Technology stack preferences (e.g., "use TypeScript", "prefer functional programming")
- Database and API conventions for this project

EOF
    fi

    # Create example files if they don't exist
    create_project_prompt_example_file "$prompts_dir/project-overrides.md.example" "Project" "all assistants in this project"
    create_project_prompt_example_file "$prompts_dir/claude-project.md.example" "Claude Project" "Claude assistant in this project"
    create_project_prompt_example_file "$prompts_dir/opencode-project.md.example" "OpenCode Project" "OpenCode assistant in this project"
    create_project_prompt_example_file "$prompts_dir/codex-project.md.example" "Codex Project" "Codex assistant in this project"
}

# Helper function to create individual project prompt example files
create_project_prompt_example_file() {
    local file_path="$1"
    local prompt_type="$2"
    local scope="$3"

    # Plan 373 FINAL review MF2: no-follow write, never through a planted link.
    if _shared_is_absent "$file_path"; then
        nyia_safe_write_control_path "$file_path" << EOF
# ${prompt_type} Customization

## Project-Specific Instructions for ${scope}

This file customizes prompts specifically for this project, overriding global settings.

### Project Context
- Project type: [e.g., Web application, Mobile app, Data science, etc.]
- Technology stack: [e.g., React, Python, Docker, etc.]
- Domain: [e.g., E-commerce, Healthcare, Finance, etc.]

### Code Quality Standards [CONFIGURABLE]
- Preferred patterns: [e.g., Repository pattern, MVC, Functional programming]
- Naming conventions: [e.g., camelCase, snake_case, specific prefixes]
- Documentation requirements: [e.g., JSDoc, Python docstrings, etc.]

### Project-Specific Behavior [CONFIGURABLE]
- Communication style: [e.g., Brief and direct, Detailed explanations, etc.]
- Error handling approach: [e.g., Comprehensive logging, User-friendly messages]
- Testing preferences: [e.g., Jest, pytest, specific test patterns]

### Domain Knowledge [CONFIGURABLE]
- Business terminology: [Define project-specific terms and concepts]
- API conventions: [REST patterns, GraphQL schema conventions, etc.]
- Database patterns: [ORM usage, query patterns, migration strategies]

### Example Customizations
\`\`\`markdown
- Always use TypeScript for new components
- Follow the repository pattern for data access
- Use Tailwind CSS for styling
- Prefer functional components over class components
- Include comprehensive error handling in all API calls
\`\`\`

EOF
    fi
}

# Helper function to create individual prompt example files
create_prompt_example_file() {
    local file_path="$1"
    local prompt_type="$2"
    local assistant_context="$3"
    
    if [[ ! -f "$file_path" ]]; then
        cat > "$file_path" << EOF
# ${prompt_type} Customizations

This file allows you to customize the behavior of ${assistant_context}.
To activate these customizations, copy this file and remove the \`.example\` extension.

## Example Customizations

### Communication Style
\`\`\`markdown
## My Communication Preferences
- Use casual, friendly tone
- Be more detailed in explanations
- Always confirm before making significant changes
\`\`\`

### Code Quality Standards
\`\`\`markdown
## My Code Standards
- Always use TypeScript over JavaScript
- Include comprehensive error handling
- Write unit tests for all functions
- Use meaningful variable names
\`\`\`

### Development Workflow
\`\`\`markdown
## My Workflow Preferences
- Always create feature branches
- Use conventional commit messages
- Run tests before committing
- Update documentation with code changes
\`\`\`

## Activation

1. Copy this file: \`cp $(basename "$file_path") ${file_path%.example}\`
2. Edit the new file with your preferences
3. Test with: \`nyia-${assistant_context%% *} --verbose\`

## Notes

- Use standard Markdown syntax
- Changes take effect on next assistant run
- See README.md for complete documentation
- Remove sections you don't want to customize
EOF
        if [[ "$VERBOSE" == "true" ]]; then
            print_info "Generated example: $(basename "$file_path")"
        fi
    fi
}

# Plan 369a R9 (owner decision 2026-10-14): refuse a project — or a workspace repository — that is the
# user's home directory, CONTAINS the Nyia Keeper home, or lies inside it. Mounting it would put every assistant's login
# folder and the whole mesh spool (<nyia home>/mesh) inside the container. Plain refusal, no override.
# Paths are compared after realpath, component-wise (".../nyiakeeper-work" does not contain
# ".../nyiakeeper"). $1 path, $2 what it is (for the message). Returns 0 when the path is acceptable.
# macOS (APFS default) and Windows filesystems are case-insensitive: path compares must fold case there.
_nyia_fs_case_insensitive() {
    case "$(uname -s 2>/dev/null)" in Darwin*|CYGWIN*|MINGW*|MSYS*) return 0 ;; *) return 1 ;; esac
}

refuse_project_containing_nyia_home() {
    local path="$1" what="${2:-project}" rpath rhome rnyia nyia_home
    if [[ -z "$path" ]] || ! rpath=$(realpath "$path" 2>/dev/null) || [[ ! -d "$rpath" ]]; then
        print_error "Cannot resolve the $what directory: ${path:-<empty>}"
        return 1
    fi
    rhome=$(realpath "$HOME" 2>/dev/null) || rhome="$HOME"
    nyia_home="${NYIAKEEPER_HOME:-$(get_nyiakeeper_home 2>/dev/null)}"
    rnyia=$(realpath "$nyia_home" 2>/dev/null) || rnyia="$nyia_home"
    local cpath="$rpath" chome="$rhome" cnyia="$rnyia"
    if _nyia_fs_case_insensitive; then   # APFS: realpath keeps the case the caller typed
        cpath=$(printf '%s' "$rpath" | tr '[:upper:]' '[:lower:]')
        chome=$(printf '%s' "$rhome" | tr '[:upper:]' '[:lower:]')
        cnyia=$(printf '%s' "$rnyia" | tr '[:upper:]' '[:lower:]')
    fi
    if [[ "$cpath" == "$chome" || "$chome" == "${cpath%/}/"* ]]; then
        # The home itself, or any directory above it (/home, /): both would mount the whole home.
        print_error "Refusing to run with your home directory (or a directory containing it) as the $what: $rpath"
    elif [[ -n "$cnyia" && ( "$cnyia" == "$cpath" || "$cnyia" == "${cpath%/}/"* ) ]]; then
        print_error "Refusing to run: the $what $rpath contains the Nyia Keeper home ($rnyia)"
    elif [[ -n "$cnyia" && "$cpath" == "${cnyia%/}/"* ]]; then
        # Inside the Nyia home = inside its data, login or mesh folders (Plan 369a review M1).
        print_error "Refusing to run: the $what $rpath lies inside the Nyia Keeper home ($rnyia)"
    else
        return 0
    fi
    print_info "Mounting it would expose every assistant's login folder and the review mesh to the container."
    print_info "Launch from the project's own directory instead."
    return 1
}

# MIGRATION-COMPAT: source migration helpers (lib/migration-compat.sh).
# Runtime first, dev LAST (the dev copy must win in a source checkout — see the shared.sh note).
_nyia_load_migration_compat() {
    [[ -n "${_NYIA_SOURCE_CHECKOUT:-}" ]] || source "$HOME/.local/lib/nyiakeeper/migration-compat.sh" 2>/dev/null
    return 0
}

get_nyiakeeper_home() {   # callers capture stdout: it carries the path and nothing else
    _nyia_load_migration_compat
    # 1. Environment variable override (highest priority)
    if [[ -n "$NYIAKEEPER_HOME" ]]; then
        ensure_directory_exists "$NYIAKEEPER_HOME" >&2
        
        # Auto-generate assistant configs for environment override too
        local project_config_dir="$script_dir/../config"
        if [[ -d "$project_config_dir" ]]; then
            generate_default_assistant_configs "$NYIAKEEPER_HOME" "$project_config_dir" >&2
        fi

        # Ensure prompts directory exists
        ensure_prompts_directory "$NYIAKEEPER_HOME" >&2

        echo "$NYIAKEEPER_HOME"
        return 0
    fi
    
    
    # 2. Platform-specific default (auto-create)
    local config_dir
    case "$(uname -s)" in
        Linux*)
            config_dir="${XDG_CONFIG_HOME:-$HOME/.config}/nyiakeeper"
            ;;
        Darwin*)
            config_dir="${XDG_CONFIG_HOME:-$HOME/.config}/nyiakeeper"
            ;;
        CYGWIN*|MINGW*|MSYS*)
            config_dir="${APPDATA:-$HOME/AppData/Roaming}/nyiakeeper"
            ;;
        *)
            # Unix fallback for unknown systems
            config_dir="$HOME/.config/nyiakeeper"
            ;;
    esac
    
    # MIGRATION-COMPAT: macOS Library → ~/.config migration (remove after v0.2.x)
    if [[ "$(uname -s)" == Darwin* ]] && declare -f migrate_macos_library_path &>/dev/null; then
        migrate_macos_library_path "$HOME/Library/Application Support/nyiakeeper" "$config_dir" >&2
    fi

    # MIGRATION-COMPAT: nyarlathotia → nyiakeeper rename migration
    if declare -f migrate_config_dir_if_needed &>/dev/null; then
        migrate_config_dir_if_needed "$config_dir" >&2
    fi

    ensure_directory_exists "$config_dir" >&2

    # Auto-generate assistant configs on first run or when examples are updated
    local project_config_dir="$script_dir/../config"
    if [[ -d "$project_config_dir" ]]; then
        generate_default_assistant_configs "$config_dir" "$project_config_dir" >&2
    fi

    # Ensure prompts directory exists
    ensure_prompts_directory "$config_dir" >&2

    echo "$config_dir"
    return 0
}

# === AUTHENTICATION PROFILES (Plan 286) ===
# A "profile" namespaces per-assistant authentication so a user can hold multiple
# accounts (e.g. two Claude logins). The DEFAULT profile is byte-for-byte today's
# behavior (no new dirs, no migration). Only auth is profiled; nyia config keys stay
# global.

# validate_profile_name <name> — strict, anchored, traversal-proof. The name becomes a
# filesystem path AND a docker -v mount arg, so reject anything unsafe. Returns non-zero
# (caller fails closed) on any invalid name.
validate_profile_name() {
    local name="$1"
    [[ -n "$name" ]] || return 1
    [[ "$name" == "." || "$name" == ".." ]] && return 1
    [[ "$name" == *".."* ]] && return 1          # defense in depth vs traversal
    # Must start AND end alphanumeric; interior may add . _ - ; length-capped. This also
    # rejects '/', ':', spaces, newlines, leading dots — all path/mount hazards.
    [[ "$name" =~ ^[A-Za-z0-9]([A-Za-z0-9._-]{0,62}[A-Za-z0-9])?$ ]] || return 1
    return 0
}

# resolve_active_profile — the active profile name: --profile flag > GLOBAL auth_profile
# config > "default". Config is read GLOBAL-only (empty project path) so a committed
# project/shared nyia.conf can NOT redirect another user's credentials. (Plan 286)
resolve_active_profile() {
    if [[ -n "${NYIA_AUTH_PROFILE_CLI:-}" ]]; then
        echo "$NYIA_AUTH_PROFILE_CLI"; return 0
    fi
    # resolve_config_value_raw lives in command-policy.sh, which is sourced on-demand
    # elsewhere. Lazily source it here (same probe pattern as the git-history mount) so
    # a globally-configured auth_profile is NOT silently ignored at login/launch time.
    if ! declare -f resolve_config_value_raw >/dev/null 2>&1; then
        local _pol_dev="$script_dir/../lib/command-policy.sh"
        local _pol_inst="$HOME/.local/lib/nyiakeeper/command-policy.sh"
        [[ -f "$_pol_dev" ]] && source "$_pol_dev"
        [[ ! -f "$_pol_dev" && -f "$_pol_inst" ]] && source "$_pol_inst"
    fi
    if declare -f resolve_config_value_raw >/dev/null 2>&1; then
        local p
        p="$(resolve_config_value_raw "NYIA_AUTH_PROFILE" "" "")"   # global-only (no project path)
        [[ -n "$p" ]] && { echo "$p"; return 0; }
    fi
    echo "default"
}

# resolve_assistant_auth_dir <nyia_home> <assistant> <profile>
# DEFAULT/empty profile => the LEGACY path "$home/$assistant" IMMEDIATELY (no validation,
# never "profiles/default") — guarantees BC. Named profile => validated, isolated path.
# FAIL-CLOSED: a bad profile name returns non-zero (caller must abort, never fall back).
resolve_assistant_auth_dir() {
    local home="$1" assistant="$2" profile="${3:-}"
    if [[ -z "$profile" || "$profile" == "default" ]]; then
        echo "$home/$assistant"
        return 0
    fi
    if ! validate_profile_name "$profile"; then
        print_error "Invalid auth profile name: '$profile'" >&2
        print_error "Use letters, digits, . _ - (no '..', '/', ':' or spaces)." >&2
        return 1
    fi
    echo "$home/profiles/$profile/$assistant"
    return 0
}

# resolve_assistant_config_file <nyia_home> <assistant> <profile>
# The per-assistant credential file (API key + AUTH_METHOD). Profiled too, so file-based
# API keys isolate per profile (default profile keeps the legacy global config path).
# (Plan 286 — shell-env keys remain global by nature; documented.)
resolve_assistant_config_file() {
    local home="$1" assistant="$2" profile="${3:-}"
    if [[ -z "$profile" || "$profile" == "default" ]]; then
        echo "$home/config/${assistant}.conf"
        return 0
    fi
    validate_profile_name "$profile" || { print_error "Invalid auth profile name: '$profile'" >&2; return 1; }
    echo "$home/profiles/$profile/config/${assistant}.conf"
    return 0
}

# resolve_profile_content_dir <nyia_home> <kind> <profile>
# PURE path helper: the content dir of <kind> (skills|agents|prompts) FOR A GIVEN
# profile. It does NOT decide mode — the caller does. Under the Plan 288 mode model it
# is consulted with the ACTIVE profile only in PERSONA mode (isolated content); in
# auth-only/default mode the source is the GLOBAL dir (see _profile_content_source_dir).
# DEFAULT/empty profile => legacy "$home/<kind>" IMMEDIATELY (BC guarantee).
# FAIL-CLOSED: bad profile name or unknown kind returns non-zero (caller must abort).
resolve_profile_content_dir() {
    local home="$1" kind="$2" profile="${3:-}"
    case "$kind" in
        skills|agents|prompts) ;;
        *)
            print_error "Unknown profile content kind: '$kind'" >&2
            return 1
            ;;
    esac
    if [[ -z "$profile" || "$profile" == "default" ]]; then
        echo "$home/$kind"
        return 0
    fi
    if ! validate_profile_name "$profile"; then
        print_error "Invalid auth profile name: '$profile'" >&2
        return 1
    fi
    echo "$home/profiles/$profile/$kind"
    return 0
}

# resolve_profile_template_dir <template>
# Path to a shipped persona content TEMPLATE (Plan 288b). Templates live at
# docker/shared/profile-templates/<template>/ and are packaged into dev, dist/runtime,
# AND the installed layout by ONE path: $script_dir/../docker/... (setup.sh puts the
# libs at ~/.local/bin and docker at ~/.local/docker, so this resolves everywhere —
# same single-path approach compose_project_prompt uses for system-prompts).
# FAIL-CLOSED: unknown template name or a missing dir returns non-zero.
resolve_profile_template_dir() {
    local template="${1:-}"
    case "$template" in
        non-tech) ;;   # allowlist — extend here as templates are added
        *)
            print_error "Unknown profile template: '$template'" >&2
            return 1
            ;;
    esac
    local sdir dir
    sdir="$(dirname "$(realpath "${BASH_SOURCE[0]}")")"
    dir="$sdir/../docker/shared/profile-templates/$template"
    if [[ ! -d "$dir" ]]; then
        print_error "Profile template '$template' not installed (looked in $dir)" >&2
        return 1
    fi
    echo "$dir"
    return 0
}

# resolve_profile_mode <nyia_home> <profile>
# The CONTENT mode of a profile (Plan 288): "auth" (auth-only — inherit the global/
# default user content LIVE) or "persona" (isolated — use the profile's OWN content).
# default/empty profile => "auth" (BC: the default profile is the global content).
# Named profile => read profiles/<name>/profile.conf for NYIA_PROFILE_MODE; missing
# file/key, empty, or any unknown value => "auth" (marker-absence means auth-only, so
# a profile created implicitly by `--profile X --login` is auth-only for free).
# SECURITY: the marker is PARSED with grep/sed, NEVER sourced — a persona dir may be
# seeded/shared/imported, so sourcing profile.conf would be launch-time code execution.
# FAIL-CLOSED: an invalid profile name returns non-zero (no mode, no path).
resolve_profile_mode() {
    local home="$1" profile="${2:-}"
    if [[ -z "$profile" || "$profile" == "default" ]]; then
        echo "auth"
        return 0
    fi
    if ! validate_profile_name "$profile"; then
        print_error "Invalid auth profile name: '$profile'" >&2
        return 1
    fi
    local conf="$home/profiles/$profile/profile.conf"
    local mode=""
    if [[ -f "$conf" ]]; then
        # Same safe key-read shape as resolve_team_dir — parse, do not source.
        mode=$(grep -E '^NYIA_PROFILE_MODE=' "$conf" 2>/dev/null | head -1 \
            | sed 's/^NYIA_PROFILE_MODE=//' | sed 's/^["'\'']//' | sed 's/["'\'']$//')
    fi
    if [[ "$mode" == "persona" ]]; then
        echo "persona"
    else
        echo "auth"
    fi
    return 0
}

# print_active_profile_banner <nyia_home> <profile>
# One-line "which account am I on" notice at launch/login (Plan 289). SILENT for the
# default/empty profile (BC — no output change for the common case); for a NAMED profile
# prints the profile + its mode to STDERR (a notice, keeps stdout clean).
# NON-FATAL: returns 0 on EVERY path (set -e is active in the launch functions), and the
# mode lookup is guarded so a failure just drops the mode tag — a banner must never abort
# a launch. Called ONLY from run_assistant and login_assistant (both after the auth-dir
# validation guard); do NOT add a third call site.
print_active_profile_banner() {
    local home="$1" profile="${2:-}"
    [[ -z "$profile" || "$profile" == "default" ]] && return 0
    local mode tag=""
    mode="$(resolve_profile_mode "$home" "$profile" 2>/dev/null || true)"
    # Map the internal mode to the user-facing label used by `nyia profile list`.
    case "$mode" in
        auth)    tag=" (auth-only)" ;;
        persona) tag=" (persona)" ;;
        *)       tag="" ;;   # resolution failed -> name only (non-fatal)
    esac
    # Cyan, single glyph, to stderr (never inside a $(...) capture).
    printf '\033[0;36m▶ Profile: %s%s\033[0m\n' "$profile" "$tag" >&2
    return 0
}

# _propagation_auth_dir <nyiakeeper_home> <assistant_cli>
# The per-assistant auth dir that actually gets MOUNTED for the active profile
# (Plan 286). User/team skills + agents must be propagated INTO this dir, else a
# named-profile session sees none of them (the default dir is not mounted). The
# source content stays global — only the TARGET follows the profile. Falls back to
# the legacy path if the resolver is unavailable (source-order safety). The active
# profile is already validated upstream before propagation runs, so this resolves.
_propagation_auth_dir() {
    local home="$1" assistant="$2"
    if declare -f resolve_assistant_auth_dir >/dev/null 2>&1 \
       && declare -f resolve_active_profile >/dev/null 2>&1; then
        local d
        if d="$(resolve_assistant_auth_dir "$home" "$assistant" "$(resolve_active_profile)")"; then
            echo "$d"
            return 0
        fi
    fi
    echo "$home/$assistant"
}

# _profile_content_source_dir <nyiakeeper_home> <kind>
# SOURCE dir for user content (skills|agents|prompts) under the active profile.
# Plan 288 MODE model (supersedes 287's isolated-only):
#   - default/empty profile => global $home/<kind> (BC, unchanged).
#   - named + mode=auth (the DEFAULT for named profiles, incl. `--profile X --login`)
#     => the GLOBAL $home/<kind> — content is INHERITED LIVE from the default profile.
#   - named + mode=persona (opt-in, set by `profile create --persona`, Plan 288b)
#     => the profile's OWN profiles/<name>/<kind> (287 isolated behavior).
# ANTI-LEAK: a rejected/failed mode or content resolution (e.g. a bad name) returns
# EMPTY (non-zero), NEVER global — so "invalid name" can't masquerade as auth→global
# and leak content into a mis-named profile (preserves 287's post-review hardening).
# Only mode=persona ever consults the profiles/ path; the resolver-not-loaded legacy
# fallback remains for source-order safety.
_profile_content_source_dir() {
    local home="$1" kind="$2"
    if declare -f resolve_active_profile >/dev/null 2>&1 \
       && declare -f resolve_profile_mode >/dev/null 2>&1 \
       && declare -f resolve_profile_content_dir >/dev/null 2>&1; then
        local profile mode
        profile="$(resolve_active_profile)"
        if ! mode="$(resolve_profile_mode "$home" "$profile")"; then
            return 1   # bad name -> EMPTY, never global (anti-leak)
        fi
        if [[ "$mode" == "persona" ]]; then
            local d
            if d="$(resolve_profile_content_dir "$home" "$kind" "$profile")"; then
                echo "$d"
                return 0
            fi
            return 1   # rejected profile in persona mode -> EMPTY (anti-leak)
        fi
        # mode=auth (or default): inherit the global content live.
        # resolve_profile_content_dir validates <kind> and returns $home/<kind>
        # for the auth/default case, so reuse it rather than hand-building the path.
        resolve_profile_content_dir "$home" "$kind" "default"
        return $?
    fi
    # Legacy fallback is only for source-order safety (resolvers not loaded yet).
    echo "$home/$kind"
}

# === CONFIG BACKUP (Plan 411) ===
# One backup per day of the auth dir's top-level regular files into <auth>/.backups/<YYYY-MM-DD>,
# keeping the newest 7. Protects against corruption (e.g. disk full during a session). Silent by
# default; never stops the launch (rc 0 always).
# WHY no-follow: the auth dir is mounted read-write into the box. CONFIRMED (Plan 411, dev a161dd6):
# a planted `.backups -> <host dir>` made the launch copy .credentials.json into <host dir>/<today>
# and `rm -rf` every dated entry of <host dir> but 7. B0: nothing outside the auth dir is created,
# changed or deleted, and no host file is read into it. Same model and helpers as Plan 405 below
# (pinned working dir, no-follow reads/writes, entry-only deletes and renames).
# All-or-nothing: the copy is built in a fresh .nyia-stage.* dir inside the pinned .backups, checked,
# then renamed to <today>. A refused source or a failed write aborts (stage deleted, retried next
# launch). Serialized by a kernel flock held for the whole run (no stale break: the kernel drops it
# when the holder exits, even on SIGKILL).

_BACKUP_KEEP=7
_BACKUP_WARNED=""
# _backup_refuse <path> — the one warning for a link or non-directory where a backup dir belongs.
_backup_refuse() {
    case "$_BACKUP_WARNED" in *"|$1|"*) return 0 ;; esac
    _BACKUP_WARNED="$_BACKUP_WARNED|$1|"
    print_warning "Config backup skipped: $1 is a link or not a real directory inside the assistant's config dir (a session can plant one there). Nothing was written or deleted through it. To restore backups, remove it: rm -- '$1'"
}

# _backup_lock_fd <fd> — take an exclusive flock(2) on <fd>, waiting at most ~2 s. flock(1) when
# installed (util-linux), else perl on the SAME inherited fd (macOS): a flock lock belongs to the open
# file description, so it stays held after perl exits while the caller keeps <fd> open. rc 1 = not
# taken or no tool (the caller skips the backup).
_backup_lock_fd() {
    if type -P flock >/dev/null 2>&1; then
        flock -w 2 "$1" 2>/dev/null
        return
    fi
    type -P perl >/dev/null 2>&1 || return 1
    # perl's flock is flock(2) on Linux and macOS (not fcntl emulation), so the lock outlives perl.
    perl -MFcntl=:flock -e 'open(my $f, ">&=", $ARGV[0]) or exit 1;
        for (1 .. 20) { exit 0 if flock($f, LOCK_EX | LOCK_NB); select(undef, undef, undef, 0.1) } exit 1' "$1" 2>/dev/null
}

# _backup_list_here <find tests...> — NUL-separated names of the working dir's direct entries
# matching <find tests> (find -P: nothing followed). Portable: no -printf.
_backup_list_here() { find -P . -mindepth 1 -maxdepth 1 "$@" -print0 2>/dev/null; }

# _backup_stage_complete_here <n> <name>... — the working dir (the stage) holds exactly <n> entries,
# each one of <name>... as a regular file (not a link). Run pinned in the stage.
_backup_stage_complete_here() {
    local want="$1" got=0 e; shift
    while IFS= read -r -d '' e; do got=$((got + 1)); done < <(_backup_list_here)
    [[ "$got" == "$want" ]] || return 1
    for e in "$@"; do [[ -f "./$e" && ! -L "./$e" ]] || return 1; done
}

# _backup_run <auth_dir> <lock_fd> — the whole backup. Called in a subshell that has <lock_fd> open on
# the lock file (host run dir); the lock is taken here and held until the subshell exits.
_backup_run() {
    local -x LC_ALL=C
    local root="$1" fd="$2" today stage name n done_today=0 rc=0
    local -a names=() dated=()
    if ! _backup_lock_fd "$fd"; then
        print_verbose "Config backup skipped this launch: another launch holds the backup lock (or no flock/perl)"
        return 0
    fi
    umask 077
    # .backups: one level, never followed; repaired to 0700 from inside it.
    if [[ -L "$root/.backups" ]] || { [[ -e "$root/.backups" ]] && [[ ! -d "$root/.backups" ]]; }; then
        _backup_refuse "$root/.backups"; return 0
    fi
    if ! nyia_safe_mkdir_under "$root" .backups >/dev/null 2>&1 \
       || ! _prop_in_pinned "$root" .backups chmod 700 . 2>/dev/null; then
        if [[ -e "$root/.backups" || -L "$root/.backups" ]]; then
            _backup_refuse "$root/.backups"
        else
            print_warning "Config backup skipped: could not create $root/.backups (is the config dir writable?)"
        fi
        return 0
    fi
    # Stale stages: under the lock no honest run has a live one. Real dirs only (a link is left).
    while IFS= read -r -d '' name; do
        _prop_delete_entry "$root" .backups "${name#./}" || true
    done < <(_prop_in_pinned "$root" .backups _backup_list_here -type d -name '.nyia-stage.*')

    today="$(date +%Y-%m-%d)"
    if [[ -e "$root/.backups/$today" || -L "$root/.backups/$today" ]]; then
        if nyia_dirs_are_real_under "$root" ".backups/$today" >/dev/null 2>&1; then
            print_verbose "Config backup already exists for today: $root/.backups/$today"
            done_today=1
        else
            _backup_refuse "$root/.backups/$today"; done_today=2
        fi
    fi

    if [[ "$done_today" == 0 ]]; then
        # Sources: regular files at listing time (a link, FIFO or dir is not part of the backup).
        while IFS= read -r -d '' name; do names+=("${name#./}"); done \
            < <(cd -P -- "$root" 2>/dev/null && _backup_list_here -type f)
        if (( ${#names[@]} == 0 )); then
            print_verbose "No config files to backup in $root"
        elif ! stage="$(_prop_in_pinned "$root" .backups _prop_mkstage_here)" \
             || [[ "$stage" != .nyia-stage.?* ]]; then
            print_warning "Config backup skipped: could not create a staging dir in $root/.backups"
        else
            for name in "${names[@]}"; do
                _prop_copy_nofollow "$root" ".backups/$stage/$name" "$root" "$name" 0 || { rc=1; break; }
            done
            if [[ "$rc" == 0 ]]; then
                _prop_in_pinned "$root" ".backups/$stage" _backup_stage_complete_here "${#names[@]}" "${names[@]}" || rc=1
            fi
            if [[ "$rc" != 0 ]]; then
                print_warning "Config backup skipped: a file of $root changed or could not be copied safely during the backup (retried next launch)"
            elif ! _prop_rename_entry "$root" .backups "$stage" "$today"; then
                rc=1
                if [[ -L "$root/.backups/$today" ]] || { [[ -e "$root/.backups/$today" ]] && [[ ! -d "$root/.backups/$today" ]]; }; then
                    _backup_refuse "$root/.backups/$today"
                elif [[ ! -d "$root/.backups/$today" ]]; then
                    print_warning "Config backup skipped: could not publish $root/.backups/$today (retried next launch)"
                fi
                # (a real non-empty dir there: another launch finished first, no warning)
            else
                print_verbose "Config backed up to $root/.backups/$today (${#names[@]} files)"
            fi
            [[ "$rc" == 0 ]] || _prop_delete_entry "$root" .backups "$stage" || true
        fi
    fi

    # Prune LAST: the newest $_BACKUP_KEEP real dated dirs stay, today's included. A dated link or
    # file is never listed, so never touched. A dir dated AFTER today is ignored (neither counted nor
    # deleted): seven planted 9999-* dirs would otherwise push today's backup straight out.
    while IFS= read -r -d '' name; do
        name="${name#./}"
        [[ "$name" =~ ^[0-9]{4}-[0-9]{2}-[0-9]{2}$ ]] || continue
        [[ "$today" < "$name" ]] || dated+=("$name")
    done < <(_prop_in_pinned "$root" .backups _backup_list_here -type d)
    n=0
    while IFS= read -r name; do
        [[ -n "$name" ]] || continue
        n=$((n + 1))
        (( n > _BACKUP_KEEP )) || continue
        if _prop_delete_entry "$root" .backups "$name"; then
            print_verbose "Pruned old config backup: $root/.backups/$name"
        else
            print_warning "Config backup: could not prune $root/.backups/$name (today's backup is kept)"
            break
        fi
    done < <(printf '%s\n' ${dated[@]+"${dated[@]}"} | sort -r)
    return 0
}

# backup_assistant_config <auth_dir> [mounted_dir]... — <mounted_dir>: the project (and workspace
# repos) the launch mounts. The lock's run dir is picked outside all of them, as nyia_cache_lock_path
# does: with a project at $HOME the first run-dir candidate is inside the box's view.
backup_assistant_config() {
    local config_dir="$1" run lockf fd phys m
    local -a mounted=()
    [[ -n "$config_dir" && -d "$config_dir" ]] || return 0
    shift
    for m in "$@"; do [[ -n "$m" ]] && mounted+=("$m"); done
    _prop_need_safe_lib "Config backup skipped: the no-follow write library (exclusions-cache-utils.sh) is missing" || return 0
    # The lock lives in the host-private run dir, outside every mounted dir: the box cannot reach it.
    if ! run="$(nyia_host_run_dir "$config_dir" ${mounted[@]+"${mounted[@]}"} 2>/dev/null)"; then
        print_verbose "Config backup skipped: no host-private run dir"
        return 0
    fi
    # Keyed on the PHYSICAL dir: a linked NYIAKEEPER_HOME or a `//` spelling gets the same lock
    # (two locks would let one run's stale-stage cleanup delete the other's live stage).
    phys="$(nyia_physical_path "$config_dir")" && [[ -n "$phys" ]] || return 0
    lockf="$run/backup-$(printf '%s' "$phys" | cksum | cut -d' ' -f1).lock"
    # Belt (the run dir is host-private): a link or non-regular file at the lock path is refused,
    # not followed (a link would create its target). The open is O_RDWR (`<>`), which never blocks
    # on a FIFO, unlike `>>`.
    if [[ -L "$lockf" ]] || { [[ -e "$lockf" ]] && [[ ! -f "$lockf" ]]; }; then
        print_warning "Config backup skipped: the backup lock $lockf is a link or not a regular file. Nothing was written through it. To restore backups, remove it: rm -- '$lockf'"
        return 0
    fi
    ( exec {fd}<>"$lockf" || exit 0; _backup_run "$config_dir" "$fd" ) || true
    return 0
}

# === PROPAGATION INTO THE AUTH DIR (Plan 405) ===
# WHY: the auth dir is mounted read-write into the box, so anything below it may be a link a
# session planted. VERIFIED on the VM (2026-11-02, planted from inside a real session):
# `agents -> <host dir>` and `skills -> <host dir>` made the next launch write every agent and
# skill there, and `skills -> <the global skills dir>` deleted a built-in from it. The auth dir
# itself is the mount point, which the box cannot replace, so it is the root: every mkdir, write,
# delete and rename below it walks each component without following a link and acts on "./name"
# from a pinned working directory (the Plan 373 helpers). The guarantee (C0): nothing OUTSIDE the
# auth dir is created, changed or deleted. A link found inside it is refused with a warning and
# left alone; one swapped in after the check is at worst removed or replaced as an entry
# (unlink and rename act on the entry, never on what it points to), never followed.
# Accepted residual race (Plan 373's model): a checked dir renamed after the pinned cd keeps
# receiving the write, still inside the same mount (a rename cannot cross it: EXDEV).

# _prop_need_safe_lib [warning] — load the no-follow helpers (dev tree, then the installed layout).
# Fails closed with [warning] (default: the propagation one; Plan 411 passes its own).
_prop_need_safe_lib() {
    if ! declare -f nyia_safe_write_under >/dev/null 2>&1; then
        local _xcu="$script_dir/../lib/exclusions-cache-utils.sh"
        [[ -f "$_xcu" ]] || _xcu="$script_dir/../lib/nyiakeeper/exclusions-cache-utils.sh"
        # shellcheck source=/dev/null  # dev tree or installed copy, chosen at run time
        source "$_xcu" 2>/dev/null || true
    fi
    declare -f nyia_safe_write_under >/dev/null 2>&1 && return 0
    print_warning "${1:-Skills and agents not propagated: the no-follow write library (exclusions-cache-utils.sh) is missing}"
    return 1
}

# _prop_refuse <path> <what> — the one warning for a refused item.
_PROP_WARNED=""
_prop_refuse() {
    case "$_PROP_WARNED" in *"|$1|"*) return 0 ;; esac
    _PROP_WARNED="$_PROP_WARNED|$1|"
    # The copy-paste rm hint only for a plain path: a box-made name may hold a quote or ';' (code review
    # Plan 415), and quoting it would add backslashes the display escape doubles.
    local -x LC_ALL=C
    local hint="remove it on the host (the name holds special characters: quote it yourself)"
    [[ "$1" =~ ^[A-Za-z0-9._/@+-]+$ ]] && hint="remove it: rm -- '$1'"   # 410-safe: plain path only
    print_warning "Not propagating $(nyia_show_config_text "$2"): $(nyia_show_config_text "$1") is a link or not a real directory/file inside the assistant's config dir (a session can plant one there). Nothing was written through it. To restore propagation, $hint"
}

# _prop_kind_dir <root> <kind> <what> — make sure <root>/<kind> is a real directory, creating one
# level (and the host-side root) when absent. A link or a non-directory there: one warning, rc 1.
_prop_kind_dir() {
    local root="$1" kind="$2"
    [[ -d "$root" ]] || mkdir -p -- "$root" 2>/dev/null || return 1
    if [[ -L "$root/$kind" ]] || { [[ -e "$root/$kind" ]] && [[ ! -d "$root/$kind" ]]; }; then
        _prop_refuse "$root/$kind" "$3"; return 1
    fi
    nyia_safe_mkdir_under "$root" "$kind" >/dev/null 2>&1 && return 0
    _prop_refuse "$root/$kind" "$3"
    return 1
}

# _prop_in_pinned <root> <rel_dir> <cmd...> — run <cmd> in a subshell whose working directory is
# <root>/<rel_dir>, after a no-follow walk of every component and a physical-path re-check.
_prop_in_pinned() {
    local root="$1" dir="$2" canon; shift 2
    nyia_dirs_are_real_under "$root" "$dir" >/dev/null 2>&1 || return 1
    canon="$(nyia_physical_path "$root")" || return 1
    ( nyia_pinned_cd "$root/$dir" "$canon/$dir" || exit 1; "$@" )
}

# _prop_delete_here <name> — delete ./<name> (a file, a link or a tree) from the working directory.
# find -P walks physically (fts: never descends a link, checks each dir it enters), unlike a
# path-based recursive rm.
_prop_delete_here() {
    [[ -e "./$1" || -L "./$1" ]] || return 0
    find -P "./$1" -depth -delete 2>/dev/null
}

# _prop_delete_entry <root> <rel_dir> <name> — delete <name> from the pinned <root>/<rel_dir>.
_prop_delete_entry() { _prop_in_pinned "$1" "$2" _prop_delete_here "$3"; }

# _prop_rename_entry <root> <rel_dir> <from> <to> — rename(2) ./<from> to ./<to> in the pinned dir.
_prop_rename_entry() { _prop_in_pinned "$1" "$2" nyia_rename_nofollow "./$3" "./$4"; }

# _prop_make_exec_here <name> — add x where r is set, on ./<name> opened without following a link
# (perl chmod on a handle = fchmod; chmod(1) would follow a link swapped in at the leaf).
_prop_make_exec_here() {
    perl -MFcntl -e 'sysopen(my $f, $ARGV[0], O_RDONLY | O_NOFOLLOW | O_NONBLOCK) or exit 1; -f $f or exit 1;
        my $m = (stat $f)[2] & 07777; chmod($m | (($m & 0444) >> 2), $f) or exit 1' "./$1" 2>/dev/null
}

# _prop_write_new <root> <rel> <src_file> <keep_exec:0|1> — write one file below <root> (no link
# followed at any component; Plan 373's nyia_safe_write_under). keep_exec=1 keeps an executable
# source executable, as `cp` did.
_prop_write_new() {
    local root="$1" rel="$2" src="$3"
    [[ -f "$src" ]] || return 1
    nyia_safe_write_under "$root" "$rel" < "$src" 2>/dev/null || return 1
    if [[ "$4" == 1 && -x "$src" && "$rel" == */* ]]; then
        _prop_in_pinned "$root" "${rel%/*}" _prop_make_exec_here "${rel##*/}" || true
    fi
    return 0
}

# _prop_copy_nofollow <root> <rel> <src_root> <src_rel> <keep_exec:0|1> — _prop_write_new for a
# source that may be box-writable (a team dir inside a mounted project, review SF2): the source is
# read from its pinned parent without following a link at any component below <src_root> and never
# blocking on a FIFO (nyia_safe_read_under), so a file swapped for a link after the check is refused,
# not read. pipefail: a refused read fails the copy (the caller removes the partial entry).
_prop_copy_nofollow() {
    local root="$1" rel="$2" sroot="$3" srel="$4"
    ( set -o pipefail; nyia_safe_read_under "$sroot" "$srel" | nyia_safe_write_under "$root" "$rel" ) 2>/dev/null || return 1
    if [[ "$5" == 1 && -x "$sroot/$srel" && "$rel" == */* ]]; then
        _prop_in_pinned "$root" "${rel%/*}" _prop_make_exec_here "${rel##*/}" || true
    fi
    return 0
}

# _prop_list_here — the entry list of the working dir as "d ./x" / "f ./x" lines, plus "? ./x" for
# anything else (a link, a FIFO, a device). find -P: nothing followed. Portable (no -printf).
_prop_list_here() {
    find -P . -mindepth 1 \( -type d -exec printf 'd %s\n' {} + \) -o \( -type f -exec printf 'f %s\n' {} + \) \
        -o -exec printf '? %s\n' {} + | LC_ALL=C sort
}

# _prop_stage_lists <dir> — _prop_list_here of <dir>, entered from its pinned parent: a link at
# <dir>'s own name is refused, not followed.
_prop_stage_lists() { _prop_in_pinned "${1%/*}" "${1##*/}" _prop_list_here 2>/dev/null; }

# _prop_tree_is_copy <copy> <src> <with_marker:0|1> — 0 when <copy> holds exactly the source's real
# dirs and regular files, with the same content, and nothing else (no link, no special file). The
# top-level .nyia-builtin marker is compared only when with_marker=1. Read-only.
_prop_tree_is_copy() {
    local copy="$1" src="$2" want got rel skip='^f \./\.nyia-builtin$' tmp rc=0
    [[ "$3" == 1 ]] && skip='^$'
    # The team mark (Plan 522) is Nyia's note, never content: not compared on either side.
    want="$(_prop_stage_lists "$src" | grep -v -e '^? ' -e "$skip" -e '^[df] \./\.nyia-team$' -e '^[df] \./\.nyia-team/')" || true
    got="$(_prop_stage_lists "$copy" | grep -v -e "$skip" -e '^f \./\.nyia-team$')" || true
    [[ -n "$got" && "$want" == "$got" ]] || return 1
    # Both sides are read with nyia_safe_read_file (no link at the leaf, never blocks on a FIFO): a
    # FIFO swapped in after the listing cannot hang the launch (review C1); a refused read = differ.
    tmp="$(mktemp)" || return 1
    while IFS= read -r rel; do
        [[ "$rel" == "f "* ]] || continue
        rel="${rel#f ./}"
        nyia_safe_read_file "$src/$rel" > "$tmp" || { rc=1; break; }
        ( set -o pipefail; nyia_safe_read_file "$copy/$rel" | cmp -s -- "$tmp" - ) || { rc=1; break; }
    done <<< "$got"
    rm -f -- "$tmp"
    return "$rc"
}

# _prop_stage_matches <root> <rel_dir> <stage> <src_dir> — the staged tree is the source's (marker
# aside: the caller decides it). Run before the publish.
_prop_stage_matches() { _prop_tree_is_copy "$1/$2/$3" "$4" 0; }

# _prop_mkstage_here — make a fresh stage dir (mode from the umask) here and print its name.
# mkdir never follows a link at the name (EEXIST): a name planted first only costs a retry.
_prop_mkstage_here() {
    local i n
    for i in 1 2 3 4 5 6 7 8; do
        n=".nyia-stage.$$.$RANDOM$RANDOM$i"
        mkdir -- "./$n" 2>/dev/null && { printf '%s' "$n"; return 0; }
    done
    return 1
}

# _prop_publish_stage <root> <stage> <name> — the staged skill takes its name. Plan 522: an old folder is
# renamed aside first and deleted last. Deleting it in place could stop halfway and leave a part of a
# skill without its mark, which the next launch would keep as the user's own.
_prop_publish_stage() {
    local root="$1" stage="$2" name="$3" old=""
    if [[ -e "$root/skills/$name" || -L "$root/skills/$name" ]]; then
        old=".nyia-stage.$$.$RANDOM$RANDOM.old"
        [[ ! -e "$root/skills/$old" && ! -L "$root/skills/$old" ]] || return 1
        _prop_rename_entry "$root" skills "$name" "$old" || return 1
    fi
    if _prop_rename_entry "$root" skills "$stage" "$name"; then
        [[ -z "$old" ]] || _prop_delete_entry "$root" skills "$old" || true
        return 0
    fi
    [[ -z "$old" ]] || _prop_rename_entry "$root" skills "$old" "$name" || true
    return 1
}

# _prop_install_skill <root> <name> <src_dir> <keep_exec:0|1> <marker:keep|drop|team|"line">
# All-or-nothing per skill: the tree is copied file by file (each write no-follow at every
# component) into a fresh stage dir made INSIDE the pinned skills dir, checked against the source,
# then the old target (absent, a marked built-in or a team copy: the caller decided) is set aside and the
# stage renamed into place (_prop_publish_stage), both from the pinned dir. Links and special files in the source are skipped
# (the old `cp -r` copied a link as a link). <marker>: keep = copy the source's .nyia-builtin,
# drop = never copy it, team = never copy it and write the team mark (.nyia-team, Plan 522), anything
# else = write it as .nyia-builtin. A .nyia-team of the source is never copied.
# rc 1, and the stage removed, on any refusal.
_prop_install_skill() {
    local root="$1" name="$2" src="${3%/}" keepx="$4" marker="$5" stage rel rc=0 sroot sname p
    [[ -d "$src" ]] || return 1
    # The source is listed and read pinned, nothing below <sroot> followed (review SF2: a team dir may
    # be box-writable). <sroot> = $6 (the team dir) when given, else <src>'s parent. A caller whose
    # source may legitimately be a link (a host dir) passes its physical path.
    sroot="${6:-${src%/*}}"; sroot="${sroot%/}"
    case "$src" in "$sroot"/?*) sname="${src#"$sroot"/}" ;; *) return 1 ;; esac
    stage="$(_prop_in_pinned "$root" skills _prop_mkstage_here)" || return 1
    case "$stage" in .nyia-stage.?*) ;; *) return 1 ;; esac
    while IFS= read -r -d '' rel; do
        rel="${rel#./}"
        [[ "$rel" == .nyia-builtin && "$marker" != keep ]] && continue
        [[ "$rel" == .nyia-team || "$rel" == .nyia-team/* ]] && continue
        if [[ -d "$src/$rel" && ! -L "$src/$rel" ]]; then
            # Review SF1: made from INSIDE its pinned parent (find lists a parent first), never by
            # full path: a stage swapped for a link between two levels cannot redirect it.
            p="skills/$stage"; [[ "$rel" == */* ]] && p="$p/${rel%/*}"
            _prop_in_pinned "$root" "$p" mkdir -- "./${rel##*/}" >/dev/null 2>&1 || { rc=1; break; }
        else
            _prop_copy_nofollow "$root" "skills/$stage/$rel" "$sroot" "$sname/$rel" "$keepx" || { rc=1; break; }
        fi
    done < <(_prop_in_pinned "$sroot" "$sname" find -P . -mindepth 1 \( -type d -o -type f \) -print0 2>/dev/null)
    if [[ "$rc" == 0 && "$marker" == team ]]; then
        echo "nyia-team" | nyia_safe_write_under "$root" "skills/$stage/.nyia-team" 2>/dev/null || rc=1
    elif [[ "$rc" == 0 && "$marker" != keep && "$marker" != drop ]]; then
        printf '%s\n' "$marker" | nyia_safe_write_under "$root" "skills/$stage/.nyia-builtin" 2>/dev/null || rc=1
    fi
    [[ "$rc" == 0 ]] && { _prop_stage_matches "$root" skills "$stage" "$src" || rc=1; }
    if [[ "$rc" == 0 ]]; then
        _prop_publish_stage "$root" "$stage" "$name" || rc=1
    fi
    [[ "$rc" == 0 ]] || _prop_delete_entry "$root" skills "$stage" || true
    return "$rc"
}


# === USER SKILL PROPAGATION ===

# Copy user skills from central directory to assistant's mounted config dir.
# Only copies directories containing SKILL.md (no-clobber: skips existing).
# Target is the host path mounted into container, so skills are visible in session.
# _skill_target_replaceable <dir> — Plan 337: a propagation target may be replaced iff it is absent, or it is
# a shipped built-in copy (carries the .nyia-builtin marker written at seeding time). Anything else — a
# user-authored skill, a team/shared override, a symlink — is user-owned and is never clobbered.
# ONE predicate for every layer (global → assistant, team → assistant, shared → assistant, image → box).
_skill_target_replaceable() {
    local t="$1"
    [[ -L "$t" ]] && return 1
    [[ ! -e "$t" ]] && return 0
    [[ -d "$t" && -f "$t/.nyia-builtin" ]]
}


propagate_user_skills() {
    local assistant_cli="$1"
    local nyiakeeper_home="$2"

    # Source per the active profile's MODE (Plan 288): global for auth-only, the
    # profile's own dir for a persona. Target is always the profile's mounted auth dir.
    local source_dir; source_dir="$(_profile_content_source_dir "$nyiakeeper_home" "skills")" || true
    local root; root="$(_propagation_auth_dir "$nyiakeeper_home" "$assistant_cli")" || true
    # Plan 389 R2d: a protected skills/ is written in its host-owned copy, never the shadowed rw path.
    declare -f nyia_pc_propagation_root >/dev/null 2>&1 && root="$(nyia_pc_propagation_root "$assistant_cli" "$root" skills)"
    local target_dir="$root/skills"
    _prop_need_safe_lib || return 0

    # Plan 338: an OLDER image re-seeds the old-named built-ins (kickoff, …) into the mounted assistant dir on
    # every launch until it is rebuilt/pulled — remove them again here (idempotent, silent when clean; a
    # user-authored copy under an old name is kept). Same rule and same lib as the installer.
    local _seed_lib="$script_dir/../lib/skill-seeding.sh"
    [[ -f "$_seed_lib" ]] || _seed_lib="$script_dir/../lib/nyiakeeper/skill-seeding.sh"   # installed layout
    if ! declare -F remove_stale_shipped_skills >/dev/null 2>&1 && [[ -f "$_seed_lib" ]]; then
        # shellcheck source=/dev/null
        source "$_seed_lib" 2>/dev/null || true
    fi
    if declare -F remove_stale_shipped_skills >/dev/null 2>&1; then
        remove_stale_shipped_skills "$nyiakeeper_home" "" 0 >&2 || true
    fi


    # Silent no-op if user hasn't created a skills directory
    if [[ ! -d "$source_dir" ]]; then
        return 0
    fi

    local copied=0
    local skipped=0
    local refreshed=0

    for skill_dir in "$source_dir"/*/; do
        # Skip if glob didn't match (no subdirectories)
        [[ -d "$skill_dir" ]] || continue

        local skill_name; skill_name="$(basename "$skill_dir")"

        # Only copy directories containing SKILL.md
        if [[ ! -f "$skill_dir/SKILL.md" ]]; then
            print_verbose "Skipping user skill '$(nyia_show_config_text "$skill_name")': no SKILL.md"
            continue
        fi

        # Plan 405: the skills dir and the target are box-writable; a link at either is refused.
        _prop_kind_dir "$root" skills "skills for $assistant_cli" || break
        if [[ -L "$target_dir/$skill_name" ]]; then
            _prop_refuse "$target_dir/$skill_name" "skill '$skill_name' for $assistant_cli"
            skipped=$((skipped + 1))
            continue
        fi
        # Plan 337: a shipped built-in (marker) is refreshed every launch; a user-owned target is never clobbered
        # Plan 522: a copy of the team's yields to the user's own version, never to a built-in one.
        if ! _skill_target_replaceable "$target_dir/$skill_name" \
           && ! { _prop_is_team_skill "$target_dir/$skill_name" && [[ ! -f "$skill_dir/.nyia-builtin" ]]; }; then
            print_verbose "User skill '$(nyia_show_config_text "$skill_name")' already exists at target (user-owned), skipping"
            skipped=$((skipped + 1))
            continue
        fi
        local _was=0 _sp
        [[ -e "$target_dir/$skill_name" ]] && ! _prop_is_team_skill "$target_dir/$skill_name" && _was=1
        # A host source (the global or profile dir): a linked skill dir is followed, as before 405.
        _sp="$(nyia_physical_path "$skill_dir")" || continue
        # A built-in already identical to the source (marker included) needs no rewrite.
        if (( _was == 1 )) && _prop_tree_is_copy "$target_dir/$skill_name" "$_sp" 1; then
            continue
        fi

        # Copy the skill into the assistant target (staged, no link followed, all-or-nothing)
        if ! _prop_install_skill "$root" "$skill_name" "$_sp" 1 keep; then
            print_warning "Skill '$(nyia_show_config_text "$skill_name")' not propagated to $assistant_cli: a path below $target_dir was refused (a link or not a directory) or the copy failed"
            continue
        fi
        (( _was == 0 )) || refreshed=$((refreshed + 1))
        print_verbose "Propagated user skill '$(nyia_show_config_text "$skill_name")' to $assistant_cli"
        copied=$((copied + 1))
    done

    if [[ $copied -gt 0 ]]; then
        print_verbose "Propagated $copied user skill(s) to $assistant_cli ($skipped already existed)"
    fi
    if [[ $refreshed -gt 0 ]]; then
        print_status "🔄 $refreshed built-in skill(s) refreshed for $assistant_cli"   # Plan 337: say what was replaced
    fi
}

# Propagate user agents from central $NYIAKEEPER_HOME/agents/ to
# the launching assistant's config agent directory (host-side, before Docker).
# Per-launch copy with no-clobber semantics.
# Skips Codex (config-based agents, not file-based).
propagate_user_agents() {
    local assistant_cli="$1"
    local nyiakeeper_home="$2"

    # Codex uses config-based agents, not file-based
    case "$assistant_cli" in
        codex) return 0 ;;
    esac

    # Source per the active profile's MODE (Plan 288): global for auth-only, the
    # profile's own dir for a persona. Target is always the profile's mounted auth dir.
    local source_dir; source_dir="$(_profile_content_source_dir "$nyiakeeper_home" "agents")" || true
    local root; root="$(_propagation_auth_dir "$nyiakeeper_home" "$assistant_cli")" || true
    # Plan 389 R2d: a protected agents/ is written in its host-owned copy, never the shadowed rw path.
    declare -f nyia_pc_propagation_root >/dev/null 2>&1 && root="$(nyia_pc_propagation_root "$assistant_cli" "$root" agents)"
    local target_dir="$root/agents"

    # Silent no-op if user hasn't created an agents directory
    if [[ ! -d "$source_dir" ]]; then
        return 0
    fi
    _prop_need_safe_lib || return 0

    local copied=0
    local skipped=0

    for agent_file in "$source_dir"/*; do
        # Skip if glob didn't match (empty directory)
        [[ -e "$agent_file" ]] || continue

        # Only copy regular files, skip dotfiles and directories
        local filename; filename="$(basename "$agent_file")"
        [[ "$filename" == .* ]] && continue
        [[ -f "$agent_file" ]] || continue

        # Plan 405: the agents dir and the target are box-writable; a link at either is refused.
        _prop_kind_dir "$root" agents "agents for $assistant_cli" || break
        if [[ -L "$target_dir/$filename" ]]; then
            _prop_refuse "$target_dir/$filename" "agent '$filename' for $assistant_cli"
            skipped=$((skipped + 1))
            continue
        fi
        # No-clobber: skip if target already exists, unless Nyia put it there (Plan 522)
        if [[ -e "$target_dir/$filename" ]]; then
            _prop_own_agent_wins "$assistant_cli" "$nyiakeeper_home" "$root" "$filename" "$agent_file" && continue
            print_verbose "User agent '$(nyia_show_config_text "$filename")' already exists at target, skipping"
            skipped=$((skipped + 1))
            continue
        fi

        # Plan 522: the team's copy was deleted but is still listed. Its line goes before the own version is
        # written, else the team step takes that file for an edited copy and replaces it.
        if [[ -n "$(_prop_team_agent_sha "$root" "$filename")" ]] \
            && ! _prop_team_list_set "$nyiakeeper_home" "$root" "$filename" ""; then
            print_warning "Agent '$(nyia_show_config_text "$filename")' not propagated to $assistant_cli: $(nyia_show_config_text "$target_dir")/.nyia-team could not be written"
            continue
        fi

        # Copy agent file to assistant target (no link followed at any component)
        if ! _prop_write_new "$root" "agents/$filename" "$agent_file" 0; then
            print_warning "Agent '$(nyia_show_config_text "$filename")' not propagated to $assistant_cli: a path below $target_dir was refused (a link or not a directory) or the copy failed"
            continue
        fi
        print_verbose "Propagated user agent '$(nyia_show_config_text "$filename")' to $assistant_cli"
        copied=$((copied + 1))
    done

    if [[ $copied -gt 0 ]]; then
        print_verbose "Propagated $copied user agent(s) to $assistant_cli ($skipped already existed)"
    fi
}

# === PROJECT-SHARED PROPAGATION (phase-A code review MF-2) ===
# WHY: both ends live in the rw project mount. A linked .<assistant> or .../skills sent
# container-authored skills into the host's ~/.claude/skills (VERIFIED: a skill there
# reaches the host's own assistant, or every project via the Nyia home); a linked source
# sent host files into the project. So every directory on both sides must be real (no
# link), the item is staged with `cp -RP` (links are copied as links, never followed)
# into a host-private temp and refused if it holds any link or special file, and each
# side is entered as a pinned working directory, so a swap mid-copy cannot redirect it.

# Resolve team directory from user config.
# Returns the validated path on stdout if available, empty string otherwise.
# Opportunistic: missing dir or empty dir → warning + return empty, never fatal.
resolve_team_dir() {
    local config_home="${NYIA_CONFIG_HOME:-${HOME}/.config/nyiakeeper/config}"
    local team_dir=""

    # Read NYIA_TEAM_DIR from global config
    local global_conf="$config_home/nyia.conf"
    if [[ -f "$global_conf" ]]; then
        team_dir=$(grep -E '^NYIA_TEAM_DIR=' "$global_conf" 2>/dev/null | head -1 | sed 's/^NYIA_TEAM_DIR=//' | sed 's/^["'\'']//' | sed 's/["'\'']$//')
    fi

    # Not configured → silent no-op
    if [[ -z "$team_dir" ]]; then
        return 0
    fi

    # Relative = a folder of the current project, which is not the team's (nyia_check_global_config warns once)
    if [[ "$team_dir" != /* ]]; then
        print_verbose "Team dir ignored, not an absolute path: $team_dir"
        return 0
    fi

    # Configured but dir doesn't exist → warning
    if [[ ! -d "$team_dir" ]]; then
        print_verbose "Team dir configured but does not exist: $team_dir"
        return 0
    fi

    # Dir exists but has no recognizable content → warning
    # (config dropped — Plan 328a: team source carries skills/agents/prompts only)
    local has_content=false
    for subdir in skills agents prompts addons; do
        if [[ -d "$team_dir/$subdir" ]]; then
            has_content=true
            break
        fi
    done

    if [[ "$has_content" != "true" ]]; then
        print_verbose "Team dir configured but has no content (no skills/agents/prompts/config subdirs): $team_dir"
        return 0
    fi

    echo "$team_dir"
}

# Propagate team skills from $NYIA_TEAM_DIR/skills/ to the assistant's
# global config skill directory ($NYIAKEEPER_HOME/$assistant/skills/).
# Called AFTER propagate_user_skills() so user skills win. A copy made here is refreshed at each launch
# (Plan 522, "TEAM COPIES" below); a skill Nyia did not put there is never overwritten.
# ============================================================================
# Team-source propagation shield (Plan 328b)
# ------------------------------------------------------------------------
# A shared team source is DATA read by the boxed assistant, not executed on the
# host — so the risk this shield closes is the *copy/read mechanism* being abused:
# a synced item that is a symlink (e.g. -> ~/.ssh/id_rsa) or a traversal path
# would exfiltrate host files into the agent's reach. Protections are STRUCTURAL
# (regular-file · no-symlink anywhere · no-special-file · safe-name), NOT by
# extension (extensions are not a security boundary). Content trust (a malicious
# prompt's text) is out of scope — that is the shared-repo+AI threat model, gated
# later by an on-device guard model. TOCTOU between validate and copy (Plan 405 review
# SF2: a team dir inside a box-mounted project is box-writable): the copy re-reads each
# file from the team dir without following a link at any component below it and never
# blocks on a FIFO, so an item swapped for a link after the check is refused at the read.
# The team dir path itself (the user's global config) is trusted.

# A team item name must be a plain, safe basename.
_is_safe_team_name() {   # <name> -> 0 if safe
    local n="$1"
    # Force C locale for the charset match: under a UTF-8 *collating* locale (e.g.
    # fr_FR.UTF-8) the range [A-Za-z] matches accented/unicode letters, which would
    # silently ACCEPT a non-ASCII name and defeat this ASCII-only policy. C = byte-wise.
    local -x LC_ALL=C
    [[ -n "$n" ]] || return 1
    [[ "$n" == "." || "$n" == ".." ]] && return 1
    [[ "$n" == *"/"* ]] && return 1
    [[ "$n" == *".."* ]] && return 1     # reject any ".." substring, not just a component
    [[ "$n" == -* ]] && return 1         # no leading dash
    [[ "$n" =~ ^[A-Za-z0-9._-]{1,255}$ ]] || return 1   # charset + bounded length
    return 0
}

# True (0) if the item's path OR any node in its subtree is a symlink or a
# special file (device/fifo/socket). Physical find (default -P) reports symlinks
# as type l WITHOUT following them.
_team_item_has_unsafe_node() {   # <path> -> 0 if an unsafe node exists
    [[ -n "$(find "$1" \( -type l -o -type b -o -type c -o -type p -o -type s \) -print -quit 2>/dev/null)" ]]
}

# === TEAM COPIES (Plan 522) ===
# The team folder is the source: what Nyia copied from it is made equal to it at each launch. A mark tells
# such a copy from an item the user put there, which is never overwritten. Skill: a file .nyia-team in its
# folder. Persona: a line "<sha256> <name>" in agents/.nyia-team; the sha256 is what Nyia wrote.

_prop_is_team_skill() { [[ -d "$1" && ! -L "$1" && -f "$1/.nyia-team" && ! -L "$1/.nyia-team" ]]; }

_prop_sha_under() { ( set -o pipefail; nyia_safe_read_under "$1" "$2" 2>/dev/null | nyia_sha256_stdin ); }

# _prop_team_list <root> — the valid lines of the persona list. A damaged line, a link or an unreadable
# list gives nothing: those personas count as the user's own.
_prop_team_list() {
    local -x LC_ALL=C
    local line name
    nyia_safe_read_under "$1" agents/.nyia-team 2>/dev/null | while IFS= read -r line || [[ -n "$line" ]]; do
        [[ "$line" =~ ^[0-9a-f]{64}\ [^\ ]+$ ]] || continue
        name="${line#* }"
        _is_safe_team_name "$name" && printf '%s\n' "$line"
    done
    return 0
}

# _prop_team_agent_sha <root> <name> — the sha256 Nyia recorded for that persona, or nothing.
_prop_team_agent_sha() {
    local line sha=""
    while IFS= read -r line; do
        [[ "${line#* }" == "$2" ]] && sha="${line%% *}"
    done < <(_prop_team_list "$1")
    printf '%s' "$sha"
}

# The new list is renamed into place: a stop or a full disk leaves the old one whole. A persona that lost its
# line would count as the user's own and never follow the team again.
_prop_team_list_write() {   # <root> <name> <sha, empty = remove the line>
    local line new=""
    while IFS= read -r line; do
        [[ -n "$line" && "${line#* }" != "$2" ]] && new+="$line"$'\n'
    done < <(_prop_team_list "$1")
    [[ -z "$3" ]] || new+="$3 $2"$'\n'
    printf '%s' "$new" | nyia_safe_write_under "$1" agents/.nyia-team.new 2>/dev/null \
        && _prop_rename_entry "$1" agents .nyia-team.new .nyia-team
}

# _prop_team_list_set <home> <root> <name> <sha or empty> — under a lock in the Nyia home (no session sees
# it): two launches at once would each write back the list without the other's line.
_prop_team_list_set() {
    if declare -f _nyia_launch_locked >/dev/null 2>&1; then
        _nyia_launch_locked "$1" _prop_team_list_write "$2" "$3" "$4"
    else
        _prop_team_list_write "$2" "$3" "$4"
    fi
}

_prop_shipped_agents_dir() { printf '%s\n' "$script_dir/../docker/shared/agents/${1/#opencodev2/opencode}"; }

# _prop_is_shipped_agent <assistant> <root> <name> — 0 when the persona there is, byte for byte, Nyia's.
_prop_is_shipped_agent() {
    local f; f="$(_prop_shipped_agents_dir "$1")/$3"
    [[ -f "$f" && ! -L "$f" ]] && nyia_safe_read_under "$2" "agents/$3" 2>/dev/null | cmp -s -- "$f" -
}

# _prop_save_agent <home> <root> <name> — copy the persona to the backup folder and print the path. WHY: a
# persona that is not what Nyia wrote may be an edit, or a new file of the user at the same name.
_prop_save_agent() {
    local dir; dir="protected-backup/team-$(date -u +%Y%m%dT%H%M%SZ)-$$/agents"
    ( umask 077; set -o pipefail
      nyia_safe_mkdir_under "$1" "$dir" && nyia_safe_read_under "$2" "agents/$3" | nyia_safe_write_under "$1" "$dir/$3" ) >/dev/null 2>&1 || return 1
    [[ "$(_prop_sha_under "$1" "$dir/$3")" == "$(_prop_sha_under "$2" "agents/$3")" ]] || return 1
    printf '%s\n' "$1/$dir/$3"
}

# _prop_save_if_edited <home> <root> <name> <recorded sha> — 0 = may be replaced; PROP_SAVED = where the
# old file went ("" when it is what Nyia wrote). 1 = it could not be saved: keep it (warned).
_prop_save_if_edited() {
    PROP_SAVED=""
    [[ "$(_prop_sha_under "$2" "agents/$3")" != "$4" ]] || return 0
    PROP_SAVED="$(_prop_save_agent "$1" "$2" "$3")" && return 0
    PROP_SAVED=""
    print_warning "Persona '$(nyia_show_config_text "$3")' is kept as it is: $(nyia_show_config_text "$2/agents/$3") was changed and could not be saved to $(nyia_show_config_text "$1")/protected-backup"
    return 1
}

# _prop_own_agent_wins <assistant> <home> <root> <name> <own file> — the user's own persona replaces the
# team's copy or an unchanged one of Nyia. 1 = nothing done, the file there stays. The list line goes last:
# after a stop before it, the next launch finds the own version in place and only removes the line.
_prop_own_agent_wins() {
    local home="$2" root="$3" name="$4" own="$5" sha
    sha="$(_prop_team_agent_sha "$root" "$name")"
    [[ -n "$sha" ]] || _prop_is_shipped_agent "$1" "$root" "$name" || return 1
    if ! nyia_safe_read_under "$root" "agents/$name" 2>/dev/null | cmp -s -- "$own" -; then
        PROP_SAVED=""
        [[ -z "$sha" ]] || _prop_save_if_edited "$home" "$root" "$name" "$sha" || return 1
        _prop_write_new "$root" "agents/$name" "$own" 0 || return 1
        [[ -z "$PROP_SAVED" ]] || print_warning "Persona '$(nyia_show_config_text "$name")': replaced by your own version. The earlier file is saved as $(nyia_show_config_text "$PROP_SAVED")"
    fi
    [[ -z "$sha" ]] || _prop_team_list_set "$home" "$root" "$name" "" || true
    return 0
}

# _prop_team_skill_same <copy> <team skill> — 0 when nothing is to be done. One diff for the usual case (a
# launch with no update), read-only; any other answer goes through the pinned compare, file by file.
_prop_team_skill_same() {
    local out; out="$(LC_ALL=C diff -rq --no-dereference -- "$1" "$2" 2>/dev/null)" || true
    [[ "$out" == "Only in $1: .nyia-team" ]] || _prop_tree_is_copy "$1" "$2" 0
}

# _prop_agent_sums <dir> — "<sha256> <name>" of each persona file in <dir>/agents, sorted.
_prop_agent_sums() {
    ( cd -P -- "$1/agents" 2>/dev/null \
        && find -P . -maxdepth 1 -type f ! -name '.*' -exec sha256sum {} + 2>/dev/null ) | sed 's|^\([0-9a-f]*\)  \./|\1 |' | LC_ALL=C sort -u
}

# _prop_team_agents_same <root> <team dir> — the names of the personas whose copy, list line and team file
# agree, one per line. Two hash runs for all of them: several processes per persona cost seconds at launch.
_prop_team_agents_same() {
    LC_ALL=C comm -12 <(_prop_agent_sums "$1") <(_prop_agent_sums "$2") \
        | LC_ALL=C comm -12 - <(_prop_team_list "$1" | LC_ALL=C sort -u) | cut -d' ' -f2-
}

_prop_warn_own() {   # <skill|persona> <name> <path> <the user's own folder>
    print_warning "Team $1 '$(nyia_show_config_text "$2")' is not used: $(nyia_show_config_text "$3") is your own version. To use the team's, remove yours there and in $(nyia_show_config_text "$4")"
}

_prop_warn_replaced() {   # <skill|persona> <name> <path> [<saved as>]
    print_warning "Team $1 '$(nyia_show_config_text "$2")': $(nyia_show_config_text "$3") replaced by the team's version${4:+. The earlier file is saved as $(nyia_show_config_text "$4")}"
}

_prop_warn_builtin() {   # <skill|persona> <name> <path>
    print_warning "Team $1 '$(nyia_show_config_text "$2")' ($(nyia_show_config_text "$3")) is used instead of the built-in one of Nyia"
}

# _prop_team_agent <assistant> <home> <root> <team dir> <name> <own dir> — one persona of the team, already
# checked by the shield. 0 = written, 1 = failed, 2 = nothing to do or kept. The source is read once, so
# the recorded sha256 is the one of the bytes written.
_prop_team_agent() {
    local home="$2" root="$3" name="$5" own="$6/$5" t="$3/agents/$5" tmp new sha saved="" replaced="" builtin="" rc=0
    [[ ! -f "$(_prop_shipped_agents_dir "$1")/$name" || -f "$own" ]] || builtin=1
    sha="$(_prop_team_agent_sha "$root" "$name")"
    if [[ -e "$t" && -z "$sha" ]] && { [[ -z "$builtin" ]] || ! _prop_is_shipped_agent "$1" "$root" "$name"; }; then
        _prop_warn_own persona "$name" "$t" "$6"; return 2
    fi
    tmp="$(mktemp)" || return 1
    if ! nyia_safe_read_under "$4" "agents/$name" > "$tmp" 2>/dev/null || ! new="$(nyia_sha256_stdin < "$tmp")"; then
        rm -f -- "$tmp"; return 1
    fi
    if [[ -e "$t" && "$(_prop_sha_under "$root" "agents/$name")" == "$new" ]]; then
        rc=2   # already the team's; the record is repaired after a stop between the two writes
        [[ "$sha" == "$new" ]] || _prop_team_list_set "$home" "$root" "$name" "$new" || true
    elif [[ -e "$t" && -n "$sha" ]] && ! _prop_save_if_edited "$home" "$root" "$name" "$sha"; then
        rm -f -- "$tmp"; return 2
    else
        [[ ! -e "$t" || -z "$sha" ]] || { replaced=1; saved="$PROP_SAVED"; }
        _prop_team_list_set "$home" "$root" "$name" "$new" && _prop_write_new "$root" "agents/$name" "$tmp" 0 || rc=1
        [[ -z "$replaced" || "$rc" != 0 ]] || _prop_warn_replaced persona "$name" "$t" "$saved"
    fi
    rm -f -- "$tmp"
    [[ -z "$builtin" || "$rc" == 1 ]] || _prop_warn_builtin persona "$name" "$t"
    return "$rc"
}

# Validate a team item before propagation. kind = dir | file.
# Refuses unsafe names, symlinks (top-level or nested), and special files —
# without dereferencing. Reason left in _TEAM_ITEM_REASON.
_TEAM_ITEM_REASON=""
_validate_safe_team_item() {   # <item_path> <kind:dir|file> -> 0 safe / 1 unsafe
    local item="$1" kind="$2" name
    name=$(basename "$item")
    _TEAM_ITEM_REASON=""
    if ! _is_safe_team_name "$name"; then _TEAM_ITEM_REASON="unsafe name"; return 1; fi
    if [[ -L "$item" ]]; then _TEAM_ITEM_REASON="symlink not allowed in a shared source"; return 1; fi
    case "$kind" in
        dir)  [[ -d "$item" ]] || { _TEAM_ITEM_REASON="not a directory"; return 1; } ;;
        file) [[ -f "$item" ]] || { _TEAM_ITEM_REASON="not a regular file"; return 1; } ;;
        *)    _TEAM_ITEM_REASON="unknown kind"; return 1 ;;
    esac
    if _team_item_has_unsafe_node "$item"; then
        _TEAM_ITEM_REASON="contains a symlink or special file"; return 1
    fi
    return 0
}

propagate_team_skills() {
    local assistant_cli="$1"
    local team_dir="${2%/}"
    local nyiakeeper_home="$3"

    local source_dir="$team_dir/skills"
    local root; root="$(_propagation_auth_dir "$nyiakeeper_home" "$assistant_cli")" || true
    # Plan 389 R2d: a protected skills/ is written in its host-owned copy, never the shadowed rw path.
    declare -f nyia_pc_propagation_root >/dev/null 2>&1 && root="$(nyia_pc_propagation_root "$assistant_cli" "$root" skills)"
    local target_dir="$root/skills"

    # Silent no-op if team skills directory doesn't exist
    if [[ ! -d "$source_dir" ]]; then
        return 0
    fi
    _prop_need_safe_lib || return 0

    local copied=0
    local skipped=0
    local own_dir; own_dir="$(_profile_content_source_dir "$nyiakeeper_home" "skills")" || true

    for skill_dir in "$source_dir"/*/; do
        # Skip if glob didn't match (no subdirectories)
        [[ -d "$skill_dir" ]] || continue
        skill_dir="${skill_dir%/}"   # strip trailing slash so -L / basename are honest

        local skill_name; skill_name="$(basename "$skill_dir")"

        # SHIELD (328b): refuse symlinks (top-level/nested), special files, unsafe names
        if ! _validate_safe_team_item "$skill_dir" dir; then
            print_warning "⚠ Skipped team skill '$(nyia_show_config_text "$skill_name")': $_TEAM_ITEM_REASON"
            continue
        fi

        # Only copy directories containing a real (non-symlink) SKILL.md
        if [[ ! -f "$skill_dir/SKILL.md" || -L "$skill_dir/SKILL.md" ]]; then
            print_verbose "Skipping team skill '$(nyia_show_config_text "$skill_name")': no SKILL.md"
            continue
        fi

        # Plan 405: the skills dir and the target are box-writable; a link at either is refused.
        _prop_kind_dir "$root" skills "team skills for $assistant_cli" || break
        if [[ -L "$target_dir/$skill_name" ]]; then
            _prop_refuse "$target_dir/$skill_name" "team skill '$skill_name' for $assistant_cli"
            skipped=$((skipped + 1))
            continue
        fi
        # Plan 522: a copy of the team's is made equal to the source; a built-in yields (Plan 337); anything
        # else is the user's own and stays.
        local _team=0 _t="$target_dir/$skill_name"
        _prop_is_team_skill "$_t" && _team=1
        if (( _team == 0 )) && ! _skill_target_replaceable "$_t"; then
            _prop_warn_own skill "$skill_name" "$_t" "$own_dir"
            skipped=$((skipped + 1))
            continue
        fi
        if (( _team == 0 )) || ! _prop_team_skill_same "$_t" "$skill_dir"; then
            # Staged, no link followed, all-or-nothing; files not executable (data, not programs); the
            # source's built-in marker is dropped, the team mark is written.
            if ! _prop_install_skill "$root" "$skill_name" "$skill_dir" 0 team "$team_dir"; then
                print_warning "⚠ Failed to propagate team skill '$(nyia_show_config_text "$skill_name")' (copy error)"
                continue
            fi
            (( _team == 0 )) || _prop_warn_replaced skill "$skill_name" "$_t"
            print_verbose "Propagated team skill '$(nyia_show_config_text "$skill_name")' to $assistant_cli"
            copied=$((copied + 1))
        fi
        [[ ! -f "$nyiakeeper_home/skills/$skill_name/.nyia-builtin" ]] || _prop_warn_builtin skill "$skill_name" "$_t"
    done

    if [[ $copied -gt 0 ]]; then
        print_verbose "Propagated $copied team skill(s) to $assistant_cli ($skipped already existed)"
    fi
}

# Propagate team agents from $NYIA_TEAM_DIR/agents/ to the assistant's
# global config agent directory ($NYIAKEEPER_HOME/$assistant/agents/).
# Universal: copies to ALL file-based assistants. Skips codex.
# Called AFTER propagate_user_agents() so user agents win. Same rule as the team skills (Plan 522).
propagate_team_agents() {
    local assistant_cli="$1"
    local team_dir="${2%/}"
    local nyiakeeper_home="$3"

    # Codex uses config-based agents, not file-based
    case "$assistant_cli" in
        codex) return 0 ;;
    esac

    local source_dir="$team_dir/agents"
    local root; root="$(_propagation_auth_dir "$nyiakeeper_home" "$assistant_cli")" || true
    # Plan 389 R2d: a protected agents/ is written in its host-owned copy, never the shadowed rw path.
    declare -f nyia_pc_propagation_root >/dev/null 2>&1 && root="$(nyia_pc_propagation_root "$assistant_cli" "$root" agents)"
    local target_dir="$root/agents"

    # Silent no-op if team agents directory doesn't exist
    if [[ ! -d "$source_dir" ]]; then
        return 0
    fi
    _prop_need_safe_lib || return 0

    local copied=0
    local skipped=0
    local own_dir; own_dir="$(_profile_content_source_dir "$nyiakeeper_home" "agents")" || true
    local shipped same; shipped="$(_prop_shipped_agents_dir "$assistant_cli")"
    same=$'\n'"$(_prop_team_agents_same "$root" "$team_dir")"$'\n'

    for agent_file in "$source_dir"/*; do
        # Skip only if the glob didn't match. A broken symlink still enters the body
        # and is refused by the validator below (with a warning), never dereferenced.
        [[ -e "$agent_file" || -L "$agent_file" ]] || continue

        local filename; filename="$(basename "$agent_file")"
        [[ "$filename" == .* ]] && continue

        # SHIELD (328b): any non-hidden REGULAR file (no extension filter — not a
        # security boundary); refuse symlinks/special files/unsafe names.
        if ! _validate_safe_team_item "$agent_file" file; then
            print_warning "⚠ Skipped team agent '$(nyia_show_config_text "$filename")': $_TEAM_ITEM_REASON"
            continue
        fi

        # Plan 405: the agents dir and the target are box-writable; a link at either is refused.
        _prop_kind_dir "$root" agents "team agents for $assistant_cli" || break
        if [[ -L "$target_dir/$filename" ]]; then
            _prop_refuse "$target_dir/$filename" "team agent '$filename' for $assistant_cli"
            skipped=$((skipped + 1))
            continue
        fi
        # Unchanged since the last launch, and no built-in of that name to warn about: done.
        if [[ "$same" == *$'\n'"$filename"$'\n'* && ! -L "$target_dir/$filename" && ! -f "$shipped/$filename" ]]; then
            skipped=$((skipped + 1)); continue
        fi

        # Plan 522: made equal to the team's version unless it is the user's own; not executable (data).
        local _rc=0
        _prop_team_agent "$assistant_cli" "$nyiakeeper_home" "$root" "$team_dir" "$filename" "$own_dir" || _rc=$?
        case "$_rc" in
            0) print_verbose "Propagated team agent '$(nyia_show_config_text "$filename")' to $assistant_cli"; copied=$((copied + 1)) ;;
            1) print_warning "⚠ Failed to propagate team agent '$(nyia_show_config_text "$filename")' (copy error)" ;;
            *) skipped=$((skipped + 1)) ;;
        esac
    done

    if [[ $copied -gt 0 ]]; then
        print_verbose "Propagated $copied team agent(s) to $assistant_cli ($skipped already existed)"
    fi
}


# === VERSION MANAGEMENT ===

# Get installed version from VERSION file
# Returns: version string (e.g., "v0.0.5-alpha" or "latest")
# Fallback: "latest" if file missing or corrupted
get_installed_version() {
    local nyia_home; nyia_home="$(get_nyiakeeper_home)" || true
    local version_file="$nyia_home/VERSION"

    # Priority 1: Environment variable override (for power users)
    if [[ -n "${NYIA_VERSION:-}" ]]; then
        print_verbose "Using version from NYIA_VERSION env: $NYIA_VERSION"
        echo "$NYIA_VERSION"
        return 0
    fi

    # Priority 2: VERSION file
    if [[ -f "$version_file" ]]; then
        local version; version="$(cat "$version_file" 2>/dev/null | tr -d '[:space:]' | head -1)" || true

        # Validate version format: vX.Y.Z, vX.Y.Z-pre.N, "latest", or "dev"
        if [[ -n "$version" && ( "$version" == "latest" || "$version" == "dev" || "$version" =~ ^v[0-9]+\.[0-9]+\.[0-9]+(-.+)?$ ) ]]; then
            print_verbose "Using installed version: $version"
            echo "$version"
            return 0
        else
            print_verbose "Invalid version in VERSION file: '$version'"
        fi
    else
        print_verbose "No VERSION file found at: $version_file"
    fi

    # Priority 3: Fallback — check lib dir (migration path for existing installs)
    local lib_version_file="$HOME/.local/lib/nyiakeeper/VERSION"
    if [[ -f "$lib_version_file" ]]; then
        local lib_version; lib_version="$(cat "$lib_version_file" 2>/dev/null | tr -d '[:space:]' | head -1)" || true
        if [[ -n "$lib_version" && ( "$lib_version" == "latest" || "$lib_version" == "dev" || "$lib_version" =~ ^v[0-9]+\.[0-9]+\.[0-9]+(-.+)?$ ) ]]; then
            print_verbose "Using version from lib dir fallback: $lib_version"
            echo "$lib_version"
            return 0
        fi
    fi

    # No version found anywhere — return empty string
    print_verbose "No valid VERSION file found, returning empty"
    echo ""
    return 0
}

# Write version to VERSION file
# Args: $1 = version string (e.g., "v0.0.5-alpha")
set_installed_version() {
    local version="$1"
    local nyia_home; nyia_home="$(get_nyiakeeper_home)" || true
    local version_file="$nyia_home/VERSION"

    if [[ -z "$version" ]]; then
        print_error "set_installed_version: version argument required"
        return 1
    fi

    # Validate version format: vX.Y.Z, vX.Y.Z-pre.N, "latest", or "dev"
    if [[ "$version" != "latest" && "$version" != "dev" && ! "$version" =~ ^v[0-9]+\.[0-9]+\.[0-9]+(-.+)?$ ]]; then
        print_warning "Unusual version format: $version (expected vX.Y.Z[-pre.N], 'latest', or 'dev')"
    fi

    echo "$version" > "$version_file" || {
        print_error "Failed to write VERSION file: $version_file"
        return 1
    }

    print_verbose "Set installed version to: $version"
    return 0
}

# === BRANCH DETECTION & DEV IMAGE SUPPORT ===

# Check if repository has at least one commit
# Returns 0 if commits exist, 1 if empty repo (unborn branch)
has_commits() {
    local project_path="${1:-$(pwd)}"
    nyia_host_git "$project_path" rev-parse HEAD >/dev/null 2>&1
}

# Prints the branch name, "HEAD" when no branch is checked out (detached HEAD), or "no-git".
get_current_branch() {
    local project_path="${1:-$(pwd)}" name
    # Plan 516: the branch first, "is this a repository" only when git fails (each git call re-checks the config).
    # On a detached HEAD --show-current prints nothing and succeeds. A HEAD that git cannot read stays empty.
    if ! name="$(nyia_host_git "$project_path" branch --show-current 2>/dev/null)"; then
        if ! nyia_host_git "$project_path" rev-parse --git-dir > /dev/null 2>&1; then
            echo "no-git"
            return 0
        fi
        name="HEAD"
    fi
    if [[ -z "$name" ]] && nyia_host_git "$project_path" rev-parse --verify --quiet HEAD >/dev/null 2>&1 \
        && ! nyia_host_git "$project_path" symbolic-ref -q HEAD >/dev/null 2>&1; then
        name="HEAD"
    fi
    printf '%s\n' "$name"
}

# _nyia_say_detached_head — the one message for a repository with no branch checked out.
_nyia_say_detached_head() {
    print_error "Cannot work on a detached HEAD: no branch is checked out"
    print_info "Check out a branch first: git checkout <branch-name>   (or keep these commits: git checkout -b <new-name>)"
}

sanitize_branch_name() {
    local branch="$1"
    local max_length=60  # Leave room for prefix
    
    # Convert to lowercase
    branch=$(echo "$branch" | tr '[:upper:]' '[:lower:]')
    
    # Replace invalid characters with dashes
    branch=$(echo "$branch" | sed 's/[^a-z0-9._-]/-/g')
    
    # Remove consecutive dashes/periods
    branch=$(echo "$branch" | sed 's/[-\.]\+/-/g')
    
    # Remove leading/trailing dashes or periods
    branch=$(echo "$branch" | sed 's/^[-\.]*//;s/[-\.]*$//')
    
    # Truncate if too long
    if [[ ${#branch} -gt $max_length ]]; then
        branch="${branch:0:$max_length}"
        # Ensure we don't end with a dash after truncation
        branch=$(echo "$branch" | sed 's/-*$//')
    fi
    
    # Fallback for empty or problematic names
    if [[ -z "$branch" || "$branch" =~ ^[0-9]+$ ]]; then
        branch="dev-$(date +%Y%m%d-%H%M%S)"
    fi
    
    echo "$branch"
}

get_target_image() {
    local base_name="$1"
    local dev_mode="$2"
    local build_mode="$3"
    

    # Runtime: Use registry image with installed version
    local assistant_name; assistant_name="$(basename "$base_name")"
    local registry; registry="$(get_docker_registry)" || true
    local version; version="$(get_installed_version)" || true

    print_verbose "Target image: ${registry}/${assistant_name}:${version}"
    echo "${registry}/${assistant_name}:${version}"
    return
}

find_best_image() {
    local base_name="$1"
    local prefer_dev="$2"

    # Runtime: Use registry-based image selection with installed version
    local assistant_name; assistant_name="$(basename "$base_name")"
    local registry; registry="$(get_docker_registry)" || true
    local version; version="$(get_installed_version)" || true

    print_verbose "Best image: ${registry}/${assistant_name}:${version}"
    echo "${registry}/${assistant_name}:${version}"
    return
}

# === OUTPUT & UI ===
# WHY printf %s, not echo -e: messages name paths and config values a container can plant, and these
# printers run after nyia_escape_text. echo -e turned its \xHH back into a raw terminal sequence.
# Plan 453: the coloured line of each printer is built in ONE place, so a site moved behind a log level
# prints exactly what it printed before (nyia_log_debug "$(_nyia_fmt_status "...")").
_nyia_fmt_status()  { printf '\033[0;34m🔧 %s\033[0m' "$1"; }
_nyia_fmt_info()    { printf '\033[0;37m📍 %s\033[0m' "$1"; }
_nyia_fmt_warning() { printf '\033[1;33m⚠️  %s\033[0m' "$1"; }

print_status() {
    _nyia_fmt_status "$1"; printf '\n'
}

# Plan 460 R12: forward the host's effective level to the container as NYIA_LOG_LEVEL. Only one of the three
# names ever crosses (validated here); anything else sends critical. Appends to the caller's docker_env_args.
nyia_forward_log_level() {
    local lvl="${NYIA_LOG_LEVEL_EFFECTIVE-}"
    case "$lvl" in critical|warning|debug) ;; *) lvl=critical ;; esac
    docker_env_args+=(-e "NYIA_LOG_LEVEL=$lvl")
}

# Plan 460 R10: a progress line moved to the debug level, exact text kept (Plan 453 R17). stderr, as every
# nyia_log_* line.
print_status_debug() {
    nyia_log_debug "$(_nyia_fmt_status "$1")"
}

print_success() {
    printf '\033[0;32m✅ %s\033[0m\n' "$1"
}

print_error() {
    printf '\033[0;31m❌ %s\033[0m\n' "$1" >&2
}

print_warning() {
    { _nyia_fmt_warning "$1"; printf '\n'; } >&2
}

print_fix() {
    printf '\033[0;36m💡 Fix: %s\033[0m\n' "$1"
}

print_info() {
    _nyia_fmt_info "$1"; printf '\n'
}

# Print a deprecation warning for legacy paths (non-verbose: always visible on stderr)
# Dedup: each deprecated path warns only once per session via associative array
print_deprecation() {
    local old_path="$1"
    local new_path="$2"

    # Lazy-init the dedup associative array on first call
    if ! declare -p _DEPRECATION_SHOWN &>/dev/null; then
        declare -gA _DEPRECATION_SHOWN
    fi

    # Dedup: only show once per path per session
    if [[ -n "${_DEPRECATION_SHOWN[$old_path]+x}" ]]; then
        return 0
    fi
    _DEPRECATION_SHOWN["$old_path"]=1

    printf '\033[33m⚠️  DEPRECATED: %s → use %s instead.\033[0m\n' "$old_path" "$new_path" >&2
    echo -e "\033[33m   Move the files to the new path by hand.\033[0m" >&2
}

# === PATH & PROJECT MANAGEMENT ===

get_project_hash() {
    local project_path="$1"
    echo "$project_path" | sha256sum | cut -d' ' -f1 | cut -c1-12
}

# === REQUIREMENTS CHECKING ===

check_git_available() {
    if ! command -v git >/dev/null 2>&1; then
        print_error "Git not available"
        print_fix "Install Git:"
        print_fix "  Ubuntu/Debian: sudo apt update && sudo apt install git"
        print_fix "  RHEL/CentOS: sudo yum install git"
        print_fix "  macOS: brew install git"
        return 1
    fi
    return 0
}

# check_git_repository [dir] / check_git_clean_state [dir] — dir = the project (default: the current
# directory). Plan 412: with --path the project is not the cwd, and the gate must look at the project.
check_git_repository() {
    local dir="${1:-$PWD}" rc=0
    nyia_host_git "$dir" rev-parse --git-dir >/dev/null 2>&1 || rc=$?
    # 3 = a repo Nyia will not run git in; the launch gate has already told the user why.
    [[ "$rc" -eq 3 ]] && return 0
    if [[ "$rc" -ne 0 ]]; then
        print_error "Not in a Git repository"
        print_warning "AI assistants can modify files - Git required for safety!"
        print_fix "Initialize Git repository:"
        print_fix "  git init"
        print_fix "  git add ."
        print_fix "  git commit -m 'Initial commit before AI assistance'"
        print_info "Or bypass with --skip-checks (you lose the Git safety net)."
        return 1
    fi
    return 0
}

# Plan 438 R15: jq and flock are prerequisites (the machine logs must not skip themselves, and their lock
# is flock). Checked first by the launch preflight, before docker or any container work. rc 1 = refuse.
check_machine_log_prerequisites() {
    if ! command -v jq >/dev/null 2>&1; then
        print_error "jq is required: install it (e.g. apt install jq)"
        return 1
    fi
    if ! command -v flock >/dev/null 2>&1; then
        print_error "flock is required: install it (e.g. apt install util-linux)"
        return 1
    fi
    return 0
}

check_docker_available() {
    check_machine_log_prerequisites || return 1
    # Steer WSL1 users (Plan 291). This is the real launch preflight (called by
    # check_requirements_fast → run_assistant), so a WSL1 user sees an actionable WSL2 message
    # before the opaque Docker failure. Non-fatal; real WSL2 / native Linux / macOS are
    # unaffected because is_wsl1 is a positive match. Reaches both editions via the library.
    if is_wsl1 2>/dev/null; then
        print_warning "WSL1 detected — Docker is unavailable on WSL1; Nyia Keeper requires WSL2."
        print_warning "Upgrade: 'wsl --set-version <distro> 2', then enable Docker Desktop WSL integration. See docs/WSL2_SETUP.md."
    fi
    if ! command -v docker >/dev/null 2>&1; then
        print_error "Docker not available"
        print_fix "Install Docker:"
        print_fix "  curl -fsSL https://get.docker.com -o get-docker.sh && sh get-docker.sh"
        print_fix "  Or visit: https://docs.docker.com/get-docker/"
        return 1
    fi
    return 0
}

check_docker_running() {
    if ! docker info >/dev/null 2>&1; then
        print_error "Cannot connect to the Docker daemon (not running, or permission denied)"
        print_fix "Start Docker daemon:"
        print_fix "  sudo systemctl start docker    # or: sudo service docker start"
        print_warning "If Docker IS running, your user may not be in the 'docker' group:"
        print_fix "  sudo usermod -aG docker \$USER"
        print_fix "  # then log out and back in (or run: newgrp docker)"
        return 1
    fi
    return 0
}

# Single Docker preflight (installed + daemon reachable), reusable by any entry point.
# CONTRACT (Plan 318): returns non-zero WITHOUT invoking docker when the CLI is absent
# (check_docker_available uses `command -v`); calls `docker info` exactly once (via
# check_docker_running) when the CLI is present; emits only the existing friendly messages and
# never exposes env/credential values; performs NO project checks (git/dir) — safe for both the
# run-path preflight and the project-agnostic login path.
ensure_docker_ready() {
    check_docker_available || return 1
    check_docker_running || return 1
    return 0
}

check_directory_permissions() {
    local project_path="$1"
    
    # Check if directory is readable
    if [[ ! -r "$project_path" ]]; then
        print_error "Project directory not readable: $project_path"
        print_fix "Fix permissions: chmod 755 '$project_path'"
        return 1
    fi
    
    # Check if directory is writable
    if [[ ! -w "$project_path" ]]; then
        print_error "Project directory not writable: $project_path"
        print_fix "Fix permissions:"
        print_fix "  chmod 755 '$project_path'"
        print_fix "  # Or if owned by root: sudo chown -R \$USER:\$USER '$project_path'"
        return 1
    fi
    
    return 0
}

check_user_mapping() {
    local uid; uid="$(id -u)"
    local gid; gid="$(id -g)"
    
    if [[ "$uid" -eq 0 ]]; then
        print_warning "Running as root user"
        print_warning "Recommended: Run as regular user for better security"
        print_info "Docker user mapping: $uid:$gid (root)"
    else
        print_verbose "Docker user mapping: $uid:$gid"
    fi
    
    return 0
}

check_git_clean_state() {
    local dir="${1:-$PWD}" out rc=0
    out="$(nyia_clean_state_status "$dir")" || rc=$?
    # A check that could not run says nothing, so it never reads as clean (Plan 375 R1).
    if [[ "$rc" -ne 0 ]]; then
        print_warning "Could not check for uncommitted changes in $dir (git status: $rc)"
        print_fix "Run git status there and commit your changes before AI assistance"
        return 0
    fi
    if [[ -n "$out" ]]; then
        print_warning "Uncommitted changes detected"
        print_info "Recommended: Commit changes before AI assistance"
        # Return 0 - this is a warning, not a blocker
    fi
    return 0
}

# Runtime-safe disk space check (available in both dev and runtime)
check_disk_space() {
    local project_path="$1"
    
    # Simple check that works in all environments
    if command -v df >/dev/null 2>&1; then
        local available_mb; available_mb="$(df "$project_path" 2>/dev/null | awk 'NR==2 {print int($4/1024)}' 2>/dev/null)" || true
        local min_required_mb=1024  # 1GB minimum
        
        if [[ -n "$available_mb" && "$available_mb" -lt "$min_required_mb" ]]; then
            print_warning "Low disk space: ${available_mb}MB available"
            print_info "Recommended: At least ${min_required_mb}MB for container operations"
            print_fix "Free up disk space or use different directory"
        fi
    fi
    
    return 0
}

# Note: check_disk_space() moved above to be runtime-safe

# Fast requirements check (< 200ms)
# Args: $1 = project_path, $2 = workspace_mode (true/false)
# In workspace mode, skip git repository check on the workspace root
# because workspace roots are not git repos — individual repos are
# already verified by verify_workspace_repos().
check_requirements_fast() {
    local project_path="${1:-$(pwd)}"
    local workspace_mode="${2:-false}"
    local exit_code=0

    print_status_debug "Checking system requirements..."

    # Plan 442 R5: the codex prerequisite comes first, so a launch that would be refused later stops
    # here before any docker call (the Docker probe below is one). $3 = detail: --check-requirements,
    # where a codex FAIL is recorded and every other check still runs, so the diagnostic shows them all.
    if ! _check_codex_prerequisite "$project_path" "${3:-}"; then
        [[ "${3:-}" == detail ]] || return 1
        exit_code=1
    fi

    # Critical checks that must pass
    check_git_available || exit_code=1
    # Skip git check only for workspace roots that are NOT git repos
    if [[ "$workspace_mode" != "true" ]] || [[ "${WORKSPACE_ROOT_IS_GIT:-false}" == "true" ]]; then
        check_git_repository "$project_path" || exit_code=1
    fi
    # Docker must be installed AND the daemon reachable (Plan 294). Without this, a
    # permission/daemon failure surfaces later as a misleading "image not found".
    # (Plan 318: same gate is shared with the login path via ensure_docker_ready.)
    ensure_docker_ready || exit_code=1
    check_directory_permissions "$project_path" || exit_code=1

    # Warnings (don't fail)
    if [[ "$workspace_mode" != "true" ]] || [[ "${WORKSPACE_ROOT_IS_GIT:-false}" == "true" ]]; then
        check_git_clean_state "$project_path"
    fi
    check_user_mapping
    check_disk_space "$project_path"

    return $exit_code
}

# _check_codex_prerequisite <project> [detail] — Plan 442 R5: the ordered codex rules of lib/command-policy.sh
# with this launch's own values (its assistant, its --reviewer list, its effective command mode). 1 = the
# launch would be refused later; a warning (2) lets it go on. Without the library the check is skipped:
# it only reports early what the later guards (which stay) refuse anyway.
_check_codex_prerequisite() {
    local project="$1" detail="${2:-}" mode="" rc=0
    _nyia_load_project_trust 2>/dev/null || return 0
    declare -F nyia_codex_requirement_check >/dev/null 2>&1 || return 0
    mode=$(get_effective_command_mode "${ASSISTANT_CLI:-}" "$project" 2>/dev/null) || mode=""
    nyia_codex_requirement_check "${ASSISTANT_CLI:-}" "$project" "$mode" "${MESH_REVIEWERS:-}" "$detail" || rc=$?
    _NYIA_CODEX_REQ_RC=$rc      # Plan 460 R6: check_requirements_full does not say "all satisfied" after 1 or 2
    (( rc != 1 ))
}

# Full requirements check (includes expensive operations)
# Args: $1 = project_path, $2 = workspace_mode (true/false)
check_requirements_full() {
    local project_path="${1:-$(pwd)}"
    local workspace_mode="${2:-false}"
    local exit_code=0

    print_status "Running comprehensive requirements check..."
    _NYIA_CODEX_REQ_RC=0

    # Run fast checks first (now includes the Docker daemon reachability check, Plan 294)
    check_requirements_fast "$project_path" "$workspace_mode" detail || exit_code=1

    if [[ $exit_code -eq 0 && "${_NYIA_CODEX_REQ_RC:-0}" == 2 ]]; then
        print_warning "Requirements: codex sandbox needs action (see above)"
    elif [[ $exit_code -eq 0 ]]; then
        print_success "All requirements satisfied ✓"
    else
        print_error "Requirements check failed"
        print_info "Fix the issues above and try again"
    fi
    
    return $exit_code
}

# Show requirements check results
# Args: $1 = project_path, $2 = workspace_mode (true/false)
show_requirements_check() {
    local project_path="${1:-$(pwd)}"
    local workspace_mode="${2:-false}"

    echo "=== Nyia Keeper Requirements Check ==="
    echo "Project: $(basename "$project_path")"
    echo "Path: $project_path"
    if [[ "$workspace_mode" == "true" ]]; then
        echo "Mode: workspace (git check on individual repos, not workspace root)"
    fi
    echo ""

    check_requirements_full "$project_path" "$workspace_mode"
    local result=$?
    
    echo ""
    if [[ $result -eq 0 && "${_NYIA_CODEX_REQ_RC:-0}" == 2 ]]; then
        echo "⚠️  Codex needs the action above before it can run commands; the other checks passed."
    elif [[ $result -eq 0 ]]; then
        echo "🎉 Ready to use AI assistants!"
    else
        echo "❌ Please fix the requirements above before proceeding"
        echo ""
        echo "💡 Quick fixes:"
        echo "   nyia-${ASSISTANT_CLI:-<assistant>} --check-requirements  # Run this check again"
        echo "   git init && git add . && git commit -m 'Initial'  # If no Git repo"
        echo "   sudo systemctl start docker  # If Docker not running"
    fi
    
    return $result
}

# === PROMPT COMPOSITION ===
# _output_emoji_line <project_path> — Plan 394 R6: print one of TWO FIXED lines. The config value only
# selects a line and never reaches the prompt: a session can write the project nyia.conf (review M4).
_output_emoji_line() {
    local project_path="$1" value=""
    if ! declare -f resolve_config_value_raw >/dev/null 2>&1; then
        local _pol_dev="$script_dir/../lib/command-policy.sh"
        local _pol_inst="$HOME/.local/lib/nyiakeeper/command-policy.sh"
        [[ -f "$_pol_dev" ]] && source "$_pol_dev"
        [[ ! -f "$_pol_dev" && -f "$_pol_inst" ]] && source "$_pol_inst"
    fi
    declare -f resolve_config_value_raw >/dev/null 2>&1 &&
        value="$(resolve_config_value_raw "NYIA_OUTPUT_EMOJI" "" "$project_path" 2>/dev/null)"
    case "$value" in
        on) echo "Emoji setting: Unicode emojis are on. Use them sparingly, and never as the only carrier of a fact." ;;
        off) echo "Emoji setting: Unicode emojis are off. ASCII emoticons such as ;) stay allowed." ;;
        *)
            print_warning "output_emoji in nyia.conf is not off or on; using off"
            echo "Emoji setting: Unicode emojis are off. ASCII emoticons such as ;) stay allowed."
            ;;
    esac
}

# _language_line_text <reply name> <docs name> — Plan 406: the ONE fixed language template. Both arguments
# are only ever English names from NYIA_LANGUAGE_TABLE (never a config value). The 300-byte budget of the
# longest table pair is tested (test_language_setting.bats).
_language_line_text() {
    printf "Language: reply in %s (or in the user's language if they write another). Nyia plans, decisions.md, context.md, checkpoint notes: %s. Always English: code, comments, identifiers, branch names, commit messages, field names, Status values, headings, MUST-FIX lines.\n" "$1" "$2"
}

# _language_line <project_path> — Plan 406 R5/R6: resolve language and docs_language ONCE each, map
# each value through the closed table, print the fixed line. An invalid value: one warning naming its
# key, English. docs_language that follows language reuses its result (no second warning).
_language_line() {
    local project_path="$1" r="" value="" source="" code="" lang="English" docs="English"
    if ! declare -f _resolve_language_config >/dev/null 2>&1; then
        local _pol_dev="$script_dir/../lib/command-policy.sh"
        local _pol_inst="$HOME/.local/lib/nyiakeeper/command-policy.sh"
        [[ -f "$_pol_dev" ]] && source "$_pol_dev"
        [[ ! -f "$_pol_dev" && -f "$_pol_inst" ]] && source "$_pol_inst"
    fi
    if ! declare -f _resolve_language_config >/dev/null 2>&1; then
        _language_line_text "$lang" "$docs"
        return 0
    fi
    r="$(_resolve_language_config NYIA_LANGUAGE "$project_path" 2>/dev/null)"
    value="${r%%$'\t'*}"
    if code="$(nyia_language_canonical "$value")"; then
        lang="$(nyia_language_name "$code")" || lang="English"
    else
        print_warning "language in nyia.conf is not a known language code; using English"
    fi
    docs="$lang"
    r="$(_resolve_language_config NYIA_DOCS_LANGUAGE "$project_path" 2>/dev/null)"
    value="${r%%$'\t'*}"; source="${r#*$'\t'}"
    if [[ "$source" != "language" ]]; then
        if code="$(nyia_language_canonical "$value")"; then
            docs="$(nyia_language_name "$code")" || docs="English"
        else
            print_warning "docs_language in nyia.conf is not a known language code; using English"
            docs="English"
        fi
    fi
    _language_line_text "$lang" "$docs"
}

# === ROLE OVERLAYS (Plan 436) ===
# The composed prompt has ONE role slot, between Nyia's protected core and the user layers
# (compose_project_prompt). A role is one markdown file: it fills that slot and nothing else.
# Every role file is read ONCE into a host-private copy (nyia_role_read). The content checks, the trust
# record, the approval diff and the composer all use that copy: never the source a second time, and
# never the bytes in a shell variable (command substitution drops final newlines, variables drop NULs).
NYIA_ROLE_MAX_BYTES=32768
# A role file with one of Nyia's protected titles as a heading is refused: the composed prompt holds each
# of them exactly once, where the composer puts it. Matched at any heading level, after leading blanks,
# ASCII case ignored. The titles are the first lines of protected/universal-prefix.md, universal-suffix.md,
# output-style.md and nyia-core.md, the footer's title and the role header (drift test: test_role_overlays.bats).
# Plan 441 R10: the titles alone, so the underline (setext) form can be checked too.
NYIA_ROLE_PROTECTED_TITLES_RE='(SYSTEM CONSTRAINTS|FINAL SYSTEM ENFORCEMENT|Prompt Composition Info|Output Style \[NYIA BASE BEHAVIOUR\]|Nyia Keeper Universal System Prompt - Configurable Base|Session Role:)'
NYIA_ROLE_PROTECTED_HEADING_RE="^[[:space:]]*#+[[:space:]]*$NYIA_ROLE_PROTECTED_TITLES_RE"
# Plan 441 R11: a changed line reaches the approval screen as "added:   <line>" (_nyia_pt_role_show_change:
# the diff marker and its blank, renamed by sed), so it carries 9 bytes in front of it.
_NYIA_ROLE_SHOW_PREFIX_BYTES=9
_NYIA_ROLE_TMP=""        # the ONE private directory (0700) of this process's role copies
_NYIA_ROLE_TMP_PID=""    # the process that made it: a subshell never reuses or removes its parent's
_NYIA_ROLE_SEQ=0
NYIA_ROLE_WHY=""         # why the last nyia_role_read refused a file

# _nyia_system_prompts_dir — Nyia's own prompt files (dev checkout or install), next to this file's bin/.
_nyia_system_prompts_dir() {
    printf '%s\n' "$(dirname "$(realpath "${BASH_SOURCE[0]}")")/../docker/shared/system-prompts"
}

# nyia_role_name_ok <name> — R8: ^[a-z][a-z0-9-]{0,31}$ on bytes. LC_ALL=C: under a UTF-8 collating
# locale [a-z] also matches accented letters. No "/" and no ".": a name is never a path.
nyia_role_name_ok() {
    local -x LC_ALL=C
    [[ "${1-}" =~ ^[a-z][a-z0-9-]{0,31}$ ]]
}

# _nyia_role_tmp — REPLY = this process's private directory for role copies, made on first use.
_nyia_role_tmp() {
    REPLY=""
    if [[ -z "$_NYIA_ROLE_TMP" || "$_NYIA_ROLE_TMP_PID" != "$BASHPID" || -L "$_NYIA_ROLE_TMP" || ! -d "$_NYIA_ROLE_TMP" ]]; then
        local d
        d="$(umask 077; mktemp -d)" && [[ -n "$d" && -d "$d" && ! -L "$d" ]] || return 1
        _NYIA_ROLE_TMP="$d"; _NYIA_ROLE_TMP_PID="$BASHPID"
    fi
    REPLY="$_NYIA_ROLE_TMP"
}

# nyia_role_cleanup — THE cleanup of the role copies (one owner, one path): the process that made the
# private directory removes it, with every copy in it. Idempotent. Called when the composition ends, when
# a resolution fails, after --status, and by the EXIT trap of a launch that stops in between.
nyia_role_cleanup() {
    if [[ -n "${_NYIA_ROLE_TMP:-}" && "${_NYIA_ROLE_TMP_PID:-}" == "$BASHPID" ]]; then
        rm -rf -- "$_NYIA_ROLE_TMP" 2>/dev/null || true
        _NYIA_ROLE_TMP=""; _NYIA_ROLE_TMP_PID=""
        NYIA_ROLE_FILE=""
    fi
    return 0
}

# _nyia_role_utf8_ok <file> — valid UTF-8, by iconv, else perl. No tool: refused (unchecked is not valid).
_nyia_role_utf8_ok() {
    if command -v iconv >/dev/null 2>&1; then
        iconv -f UTF-8 -t UTF-8 < "$1" >/dev/null 2>&1 && return 0
    elif command -v perl >/dev/null 2>&1; then
        perl -e 'binmode STDIN; local $/; my $d = <STDIN>; exit(utf8::decode($d) ? 0 : 1)' < "$1" 2>/dev/null && return 0
    else
        NYIA_ROLE_WHY="its encoding cannot be checked here (needs iconv or perl)"
        return 1
    fi
    NYIA_ROLE_WHY="it is not valid UTF-8"
    return 1
}

# _nyia_role_content_ok <copy> — the content phase of R9, on the private copy only: not empty, no NUL
# byte, valid UTF-8, no protected heading. 1 = refused (NYIA_ROLE_WHY).
# WHY these four: a NUL or a bad byte makes the image refuse the WHOLE prompt file (session-prompt.py),
# so one role file would drop Nyia's protected sections with it.
_nyia_role_content_ok() {
    local f="$1" size kept
    [[ -s "$f" ]] || { NYIA_ROLE_WHY="it is empty"; return 1; }
    # No pipeline status to trust here: a failed tr counts fewer bytes, which refuses the file.
    size="$(wc -c < "$f")" || { NYIA_ROLE_WHY="it is unreadable"; return 1; }
    kept="$(LC_ALL=C tr -d '\000' < "$f" | wc -c)"
    [[ "${size//[!0-9]/}" == "${kept//[!0-9]/}" ]] || { NYIA_ROLE_WHY="it holds a NUL byte"; return 1; }
    _nyia_role_utf8_ok "$f" || return 1
    if LC_ALL=C grep -i -q -E -- "$NYIA_ROLE_PROTECTED_HEADING_RE" "$f"; then
        NYIA_ROLE_WHY="it holds a heading reserved for Nyia's protected sections"
        return 1
    fi
    _nyia_role_lines_ok "$f" || return 1
    return 0
}

# _nyia_role_max_line_bytes — Plan 441 R11: the longest line, in bytes, the approval screen shows whole: the
# display limit of nyia_show_config_text (NYIA_SHOW_TEXT_MAX_BYTES, lib/exclusions-cache-utils.sh, the one
# constant) minus the diff prefix. 1 = the limit is not loaded (the caller refuses: fail closed).
_nyia_role_max_line_bytes() {
    [[ "${NYIA_SHOW_TEXT_MAX_BYTES:-}" =~ ^[0-9]+$ ]] || return 1
    (( NYIA_SHOW_TEXT_MAX_BYTES > _NYIA_ROLE_SHOW_PREFIX_BYTES )) || return 1
    printf '%s\n' "$(( NYIA_SHOW_TEXT_MAX_BYTES - _NYIA_ROLE_SHOW_PREFIX_BYTES ))"
}

# _nyia_role_lines_ok <copy> — one pass over the lines of the copy, in bytes (LC_ALL=C):
# R10 / Plan 442 R12: a protected title in the UNDERLINE form is refused like the `#` form. Markdown makes
# the WHOLE paragraph above an underline its heading, so the rule is per paragraph: the lines since the last
# blank line, or since the start of the file. Here a paragraph ends ONLY at a blank line (spaces and tabs,
# with an optional CR at its end for a CRLF file; a form feed or a vertical tab is not blank). Markdown also
# ends a paragraph at other lines (a list item, a `>` line, a fence, a `#` heading, a thematic break); the
# rule keeps the paragraph open there, so it refuses more than Markdown would. A protected title at the start
# of any line of a paragraph, followed inside it by an underline line (up to 3 leading spaces, then only `=`
# or only `-`, then blanks), refuses the file, naming the title's line. Any case (nocasematch). A file
# refused only for an unusual layout is the price of failing closed.
# Plan 442 (review round 2): Markdown also ends a line at a bare CR, which LF-split reading would miss; a
# CR left inside a line once its one trailing CR is removed refuses the file (this covers the `#` form too).
# R11: a line longer than the approval screen shows whole is refused, naming the line and its length, so
# no line of an approved role file is ever shown cut. 1 = refused (NYIA_ROLE_WHY).
_nyia_role_lines_ok() {
    local -x LC_ALL=C
    local f="$1" max line n=0 title=0 re ul='^( |  |   )?(=+|-+)[[:space:]]*$' nc why="" blank=$'^[ \t]*\r?$'
    max="$(_nyia_role_max_line_bytes)" || { NYIA_ROLE_WHY="the approval screen's line limit is not known here"; return 1; }
    re="^[[:space:]]*$NYIA_ROLE_PROTECTED_TITLES_RE"
    nc="$(shopt -p nocasematch)"
    shopt -s nocasematch
    while IFS= read -r line || [[ -n "$line" ]]; do
        n=$((n + 1))
        if (( ${#line} > max )); then
            why="line $n is ${#line} bytes long, over the $max bytes the approval screen shows whole (split the line)"; break
        fi
        [[ "${line%$'\r'}" == *$'\r'* ]] && { why="line $n holds a carriage return inside the line (Markdown reads it as a line break)"; break; }
        if [[ "$line" =~ $blank ]]; then title=0; continue; fi                # a blank line ends the paragraph
        if (( title )) && [[ "$line" =~ $ul ]]; then
            why="it holds a heading reserved for Nyia's protected sections (an underlined title at line $title)"; break
        fi
        if (( ! title )) && [[ "$line" =~ $re ]]; then title=$n; fi
    done < "$f"
    eval "$nc"
    [[ -z "$why" ]] || { NYIA_ROLE_WHY="$why"; return 1; }
    return 0
}

# nyia_role_read <built-in|global|project> <dir> <name> — R9: read ONE role file ONCE into a new
# host-private copy (0600) and check it. REPLY = the path of that copy, never the bytes.
# <dir> is the PROJECT for a project role: the path walked is .nyiakeeper/roles/<name>.md, so a link or a
# non-directory at .nyiakeeper or at roles is refused. For a global or built-in role it is the roles
# directory itself (host-owned).
# Source phase (nyia_safe_read_control_under, no check-then-read gap): the file is opened no-follow and
# non-blocking from the pinned parent directory, so a link or a FIFO swapped in after the path walk is
# refused, never followed, never waited on; a non-regular file, a second hard link and more than
# NYIA_ROLE_MAX_BYTES are refused. Content phase: _nyia_role_content_ok, on the copy.
# Returns 0 usable, 2 no file of that name there, 1 refused (NYIA_ROLE_WHY; the copy is removed).
nyia_role_read() {
    local source="${1:-}" dir="${2:-}" name="${3:-}" rel copy
    REPLY=""; NYIA_ROLE_WHY=""
    nyia_role_name_ok "$name" || { NYIA_ROLE_WHY="it is not a role name"; return 1; }
    case "$source" in
        project) rel=".nyiakeeper/roles/$name.md" ;;
        global|built-in) rel="$name.md" ;;
        *) NYIA_ROLE_WHY="unknown role source"; return 1 ;;
    esac
    [[ -n "$dir" ]] || return 2
    [[ -e "$dir/$rel" || -L "$dir/$rel" ]] || return 2
    if ! declare -f nyia_safe_read_control_under >/dev/null 2>&1; then
        _nyia_load_project_trust >/dev/null 2>&1 || true
        declare -f nyia_safe_read_control_under >/dev/null 2>&1 || { NYIA_ROLE_WHY="the safe reader is missing"; return 1; }
    fi
    _nyia_role_tmp || { NYIA_ROLE_WHY="no private temporary directory"; return 1; }
    _NYIA_ROLE_SEQ=$(( _NYIA_ROLE_SEQ + 1 ))
    copy="$REPLY/$_NYIA_ROLE_SEQ-$source-$name.md"; REPLY=""
    # File to file, through the no-follow writer. pipefail: a refused read fails the copy (without it the
    # writer's success would leave an empty file that looks like a read one).
    if ! ( umask 077; set -o pipefail
           nyia_safe_read_control_under "$dir" "$rel" "$NYIA_ROLE_MAX_BYTES" | nyia_safe_write_file "$copy" "role copy" ) 2>/dev/null; then
        rm -f -- "$copy"
        NYIA_ROLE_WHY="it is a link, not a regular file, has a second hard link, is over $(( NYIA_ROLE_MAX_BYTES / 1024 )) KiB or is unreadable"
        return 1
    fi
    if ! _nyia_role_content_ok "$copy"; then
        rm -f -- "$copy"
        return 1
    fi
    REPLY="$copy"
}

# The role resolved for this process (nyia_role_resolve). The composer reads these.
NYIA_ROLE_CLI="${NYIA_ROLE_CLI:-}"   # --role <name> (lib/cli-parser.sh); wins over every config
NYIA_ROLE_NAME=""            # the role
NYIA_ROLE_SOURCE=""          # where its file came from: built-in | global | project
NYIA_ROLE_FILE=""            # the verified host-private copy of that file (what the composer appends)
NYIA_ROLE_PROJECT=""         # the project it was resolved for
NYIA_ROLE_SELECTED_BY=""     # --role | project config | project shared config | global config | default
NYIA_ROLE_SKIPPED=""         # the role name whose project file was left out as not approved ("" = none)

# _nyia_role_global_dir — the user's own roles: <Nyia home>/roles (~/.config/nyiakeeper/roles).
_nyia_role_global_dir() { printf '%s/roles\n' "$(get_nyiakeeper_home)"; }

# _nyia_role_say <line> — one stderr line about a role file that is not used (the 388 notice style).
_nyia_role_say() { printf 'Nyia Keeper: %s\n' "$1" >&2; }

# _nyia_role_lookup <project> <name> <launch|check> — R6: the first USABLE file of that name wins: the
# project's .nyiakeeper/roles/<name>.md when this host approved its bytes, then the global one, then the
# built-in one. Sets NYIA_ROLE_SOURCE and NYIA_ROLE_FILE; 1 = no usable file.
# A refused file (R9) says why once and the lookup goes on. An unapproved or declined project file is
# "not usable" at its own level only (R14): its copy is removed at once and the lookup goes on too.
_nyia_role_lookup() {
    local project="$1" name="$2" mode="$3" rc=0 copy=""
    NYIA_ROLE_SOURCE=""; NYIA_ROLE_FILE=""
    nyia_role_read project "$project" "$name" || rc=$?
    copy="$REPLY"
    case "$rc" in
        0)  if nyia_pt_gate_role "$project" "$name" "$copy" "$mode"; then
                NYIA_ROLE_SOURCE="project"; NYIA_ROLE_FILE="$copy"
                return 0
            fi
            rm -f -- "$copy"
            [[ -n "$NYIA_ROLE_SKIPPED" ]] || NYIA_ROLE_SKIPPED="$name" ;;
        2)  [[ -d "$project" ]] && nyia_pt_gate_role "$project" "$name" "" "$mode" || true ;;   # gone: its record is revoked
        *)  _nyia_role_say "ignoring the project role file .nyiakeeper/roles/$name.md: $NYIA_ROLE_WHY" ;;
    esac
    rc=0; nyia_role_read global "$(_nyia_role_global_dir)" "$name" || rc=$?
    case "$rc" in
        0)  NYIA_ROLE_SOURCE="global"; NYIA_ROLE_FILE="$REPLY"; return 0 ;;
        1)  _nyia_role_say "ignoring the global role file roles/$name.md: $NYIA_ROLE_WHY" ;;
    esac
    rc=0; nyia_role_read built-in "$(_nyia_system_prompts_dir)/roles" "$name" || rc=$?
    case "$rc" in
        0)  NYIA_ROLE_SOURCE="built-in"; NYIA_ROLE_FILE="$REPLY"; return 0 ;;
        1)  _nyia_role_say "the built-in role file roles/$name.md cannot be used: $NYIA_ROLE_WHY" ;;
    esac
    return 1
}

# nyia_role_names <project> — the role names a session of this project could select: one
# "<name><TAB><where>" line each, sorted. From DIRECTORY ENTRIES only (*.md whose name passes R8): no role
# file is opened and nothing is asked. A project file with no record on this host reads "project, not
# approved" (a file changed since its approval still reads "project": a launch asks about it).
nyia_role_names() {
    local project="${1:-}" label dir f n where
    local -A where_of=()
    for label in project global built-in; do
        case "$label" in
            project)
                # The reader refuses a link at .nyiakeeper or roles: nothing is listed through one either.
                [[ -n "$project" ]] && declare -f nyia_dirs_are_real_under >/dev/null 2>&1 \
                    && nyia_dirs_are_real_under "$project" ".nyiakeeper/roles" 2>/dev/null || continue
                dir="$project/.nyiakeeper/roles" ;;
            global)   dir="$(_nyia_role_global_dir)" ;;
            built-in) dir="$(_nyia_system_prompts_dir)/roles" ;;
        esac
        [[ -d "$dir" ]] || continue
        for f in "$dir"/*.md; do
            [[ -e "$f" || -L "$f" ]] || continue
            n="${f##*/}"; n="${n%.md}"
            nyia_role_name_ok "$n" || continue
            where="$label"
            if [[ "$label" == project ]] && ! { declare -f nyia_pt_role_has_record >/dev/null 2>&1 && nyia_pt_role_has_record "$project" "$n"; }; then
                where="project, not approved"
            fi
            where_of[$n]="${where_of[$n]:+${where_of[$n]}; }$where"
        done
    done
    for n in "${!where_of[@]}"; do printf '%s\t%s\n' "$n" "${where_of[$n]}"; done | LC_ALL=C sort
}

# _nyia_role_print_names <project> — the list shown with a --role error (R14), 100 names at most.
_nyia_role_print_names() {
    local n where total=0
    echo "Roles this project can use:"
    while IFS=$'\t' read -r n where; do
        total=$(( total + 1 ))
        (( total <= 100 )) && printf '  %-16s (%s)\n' "$n" "$where"
    done < <(nyia_role_names "$1")
    (( total <= 100 )) || echo "  ... and $(( total - 100 )) more"
    echo "Use one with --role <name>, or for every launch: nyia config project role=<name>"
}

# nyia_role_resolve <project> [launch|check] — the role of a session (R14): the selector, then the lookup.
#   Selector, first match wins: --role > project config `role` > project shared config `role` > global
#   config `role` > dev.
#   Lookup for that name (R6):  project file (approved) > global file > built-in file.
# Sets NYIA_ROLE_NAME, NYIA_ROLE_SOURCE, NYIA_ROLE_FILE (the verified host-private copy, kept until
# nyia_role_cleanup), NYIA_ROLE_PROJECT and NYIA_ROLE_SELECTED_BY; prints "<name><TAB><source>".
# Call it DIRECTLY, never in $(...): the copy belongs to the calling process.
# No usable file for the selected name:
#   --role                 1, with the role names this project can use (an explicit choice is never
#                          replaced by another role);
#   a configured name      one warning, then dev (project > global > built-in, as any name);
#   dev itself             1: the install is broken (its built-in file is the last one looked at, so it is
#                          fatal only when it is the file that would be used).
# check (--status) asks nothing and writes nothing; launch may ask at a terminal when the caller set
# _NYIA_PT_ASK=1.
nyia_role_resolve() {
    local project="${1:-}" mode="${2:-launch}" name="" by="" r="" label="" default
    # A second resolution in the same process replaces the first: its copy goes (never a parent's copy).
    if [[ -n "${NYIA_ROLE_FILE:-}" && "${_NYIA_ROLE_TMP_PID:-}" == "$BASHPID" && "$NYIA_ROLE_FILE" == "$_NYIA_ROLE_TMP"/* ]]; then
        rm -f -- "$NYIA_ROLE_FILE"
    fi
    NYIA_ROLE_NAME=""; NYIA_ROLE_SOURCE=""; NYIA_ROLE_FILE=""; NYIA_ROLE_PROJECT=""
    NYIA_ROLE_SELECTED_BY=""; NYIA_ROLE_SKIPPED=""
    _nyia_load_project_trust || return 1
    if ! declare -f nyia_pt_gate_role >/dev/null 2>&1 || ! declare -f nyia_resolve_role_config >/dev/null 2>&1; then
        print_error "Nyia Keeper: the role support of lib/project-trust.sh and lib/command-policy.sh is missing (an older library was loaded); refusing"
        return 1
    fi
    default="${NYIA_DEFAULT_ROLE:-dev}"
    if [[ -n "${NYIA_ROLE_CLI:-}" ]]; then
        name="$NYIA_ROLE_CLI"; by="--role"
    else
        r="$(nyia_resolve_role_config "$project" 2>/dev/null)" || r=""
        name="${r%%$'\t'*}"; label="${r#*$'\t'}"
        case "$label" in
            project-global*) by="project config" ;;
            project-shared*) by="project shared config" ;;   # Plan 437 R15
            global*)         by="global config" ;;
            *)               name="" ;;
        esac
        [[ -n "$name" ]] || { name="$default"; by="default"; }
    fi
    NYIA_ROLE_SELECTED_BY="$by"

    local valid=true
    nyia_role_name_ok "$name" || valid=false
    if [[ "$valid" != true ]] || ! _nyia_role_lookup "$project" "$name" "$mode"; then
        if [[ "$by" == "--role" ]]; then
            if [[ "$valid" == true ]]; then
                print_error "No usable role file for --role $name."
            else
                print_error "--role: not a role name. Use lower-case letters, digits and '-' (a letter first, 32 characters at most)."
            fi
            _nyia_role_print_names "$project" >&2
            return 1
        fi
        if [[ "$valid" != true ]]; then
            print_warning "role in the $by is not a role name; using $default"
        elif [[ "$name" != "$default" ]]; then
            print_warning "role '$name' ($by) has no usable role file; using $default"
        fi
        if [[ "$valid" == true && "$name" == "$default" ]] || ! _nyia_role_lookup "$project" "$default" "$mode"; then
            print_error "No usable '$default' role file: this Nyia Keeper install is broken (docker/shared/system-prompts/roles/$default.md)"
            return 1
        fi
        name="$default"
    fi
    NYIA_ROLE_NAME="$name"; NYIA_ROLE_PROJECT="$project"
    printf '%s\t%s\n' "$NYIA_ROLE_NAME" "$NYIA_ROLE_SOURCE"
}

# --- A launch holds the resolved copy from nyia_role_launch_prepare to nyia_role_release ---
_NYIA_ROLE_TRAP_ON=""          # 1 while the EXIT handler below guards the copy
_NYIA_ROLE_TRAP_PREV=""        # `trap -p EXIT` as it was before
_NYIA_ROLE_TRAP_PREV_CMD=""    # the command of that handler

# _nyia_role_on_exit — EXIT handler while a launch holds a role copy: the copy goes, then the handler that
# was there before runs with the same status ($? restored for it). The shell's exit status is unchanged.
# set +e: the shell is ending, and errexit must not cut the handler short at `(exit "$_st")`.
_nyia_role_on_exit() {
    local _st=$?
    set +e
    nyia_role_cleanup
    if [[ -n "${_NYIA_ROLE_TRAP_PREV_CMD:-}" ]]; then
        (exit "$_st")
        eval "$_NYIA_ROLE_TRAP_PREV_CMD"
    fi
    exit "$_st"
}

# nyia_role_launch_prepare <project> — a launch resolves its role ONCE, here, before anything touches
# Docker: a bad --role stops the launch (1, with the role names), and the question about an unapproved
# project role file is asked now, in this terminal. The verified copy is then held until the prompt is
# composed (nyia_role_release in run_assistant). A launch can stop in between (a failed requirements
# check, a refused launch id, Ctrl-C at a later question): the EXIT handler removes the copy then.
nyia_role_launch_prepare() {
    local project="$1" prev=""
    local _NYIA_PT_ASK=1        # this resolution may ask; the caller's own setting is left as it is
    if [[ -z "$_NYIA_ROLE_TRAP_ON" ]]; then
        prev="$(trap -p EXIT)"
        _nyia_env_trap_cmd "$prev"
        if [[ "$REPLY" != "_nyia_role_on_exit" ]]; then
            _NYIA_ROLE_TRAP_PREV="$prev"; _NYIA_ROLE_TRAP_PREV_CMD="$REPLY"
        fi
        trap _nyia_role_on_exit EXIT
        _NYIA_ROLE_TRAP_ON=1
    fi
    if ! nyia_role_resolve "$project" launch >/dev/null; then
        nyia_role_release
        return 1
    fi
    if [[ "$NYIA_ROLE_NAME" == "${NYIA_DEFAULT_ROLE:-dev}" && "$NYIA_ROLE_SOURCE" == "built-in" ]]; then
        print_verbose "Role: $NYIA_ROLE_NAME ($NYIA_ROLE_SOURCE)"
    elif [[ "$NYIA_ROLE_SELECTED_BY" == "project shared config" ]]; then
        # Plan 437 R15: a name that came from the committed file says so (a teammate's commit can change it).
        print_status "Role: $NYIA_ROLE_NAME ($NYIA_ROLE_SOURCE, project shared config)"
    else
        print_status "Role: $NYIA_ROLE_NAME ($NYIA_ROLE_SOURCE)"
    fi
    return 0
}

# === FLAVOR DEFAULT (Plan 437) ===
NYIA_FLAVOR_DEFAULT_SOURCE=""   # project config | project shared config | global config, when FLAVOR came from nyia.conf

# nyia_apply_flavor_default <project> — once, right after the command line is parsed and before any code
# reads FLAVOR: when no --flavor and no --image was typed, FLAVOR takes the `flavor` of nyia.conf (project >
# project shared > global). So every path that reads FLAVOR (launch, --build, --build-custom-image, login,
# --status) sees it. Not in a reviewer peer: its flavor is --reviewer-flavor, never the project's choice.
# An invalid value gives ONE warning and no flavor: the next file is not tried, and the value is not echoed
# (it comes from an untrusted file). Never fails the launch.
nyia_apply_flavor_default() {
    local project="${1:-}" r val label by
    NYIA_FLAVOR_DEFAULT_SOURCE=""
    [[ -z "${FLAVOR:-}" && -z "${DOCKER_IMAGE:-}" ]] || return 0
    # A typed --base-image (dev builds) names the base itself and excludes a flavor: the key stays out.
    [[ -z "${BASE_IMAGE_OVERRIDE:-}" ]] || return 0
    [[ "${NYIA_MESH_PEER:-}" != "1" && "${MESH_WORKER:-}" != "true" ]] || return 0
    _nyia_load_project_trust >/dev/null 2>&1 || return 0
    declare -f nyia_resolve_flavor_config >/dev/null 2>&1 || return 0
    r="$(nyia_resolve_flavor_config "$project" 2>/dev/null)" || return 0
    val="${r%%$'\t'*}"; label="${r#*$'\t'}"
    [[ -n "$val" ]] || return 0
    case "$label" in
        project-global) by="project config" ;;
        project-shared) by="project shared config" ;;
        global)         by="global config" ;;
        *)              return 0 ;;
    esac
    if ! nyia_flavor_value_ok "$val"; then
        print_warning "flavor in the $by is not a flavor name; no flavor is used (nyia-<assistant> --list-flavors)"
        return 0
    fi
    FLAVOR="$val"; export FLAVOR
    NYIA_FLAVOR_DEFAULT_SOURCE="$by"
}

# nyia_flavor_default_note — the ONE launch line when the flavor came from nyia.conf (R3). Nothing for a
# typed --flavor or no flavor. A launch only: --status shows the image instead.
nyia_flavor_default_note() {
    [[ -n "${NYIA_FLAVOR_DEFAULT_SOURCE:-}" && -n "${FLAVOR:-}" ]] || return 0
    print_status "Flavor: $FLAVOR ($NYIA_FLAVOR_DEFAULT_SOURCE)"
}

# nyia_role_release — the composition is over, or the launch gave up: the copy goes, and the EXIT handler
# that was there before nyia_role_launch_prepare is put back (only while ours is still the one installed).
nyia_role_release() {
    nyia_role_cleanup
    [[ -n "$_NYIA_ROLE_TRAP_ON" ]] || return 0
    _NYIA_ROLE_TRAP_ON=""
    _nyia_env_trap_cmd "$(trap -p EXIT)"
    if [[ "$REPLY" == "_nyia_role_on_exit" ]]; then
        if [[ -n "$_NYIA_ROLE_TRAP_PREV" ]]; then eval "$_NYIA_ROLE_TRAP_PREV"; else trap - EXIT; fi
    fi
    _NYIA_ROLE_TRAP_PREV=""; _NYIA_ROLE_TRAP_PREV_CMD=""
    return 0
}

# nyia_role_status_lines <project> — R16, for --status: the role a launch from here would use, and where
# its file comes from. Read-only (check mode): nothing is asked, recorded or revoked, and the copies it
# made are removed before it returns.
nyia_role_status_lines() {
    local project="$1" rc=0
    nyia_role_resolve "$project" check >/dev/null || rc=$?
    if [[ -n "$NYIA_ROLE_SKIPPED" ]]; then
        echo "  Role: $NYIA_ROLE_SKIPPED (project, not approved: launch would skip it)"
        if (( rc == 0 )); then
            echo "  Fallback: $NYIA_ROLE_NAME ($NYIA_ROLE_SOURCE)"
        else
            echo "  Fallback: none (a launch would stop)"
        fi
        echo "  A launch from a terminal asks to approve .nyiakeeper/roles/$NYIA_ROLE_SKIPPED.md first."
    elif (( rc == 0 )); then
        echo "  Role: $NYIA_ROLE_NAME ($NYIA_ROLE_SOURCE)"
    else
        echo "  Role: none usable (a launch would stop: see the message above)"
    fi
    [[ -z "$NYIA_ROLE_SELECTED_BY" ]] || echo "  Selected by: $NYIA_ROLE_SELECTED_BY"
    echo "  Change it: nyia config project role=<name>, or --role <name> for one launch"
    nyia_role_cleanup
    return 0
}

# _nyia_read_project_prompt <project> <rel> — Plan 469: read one project prompt file (the container can
# write it) through the no-follow reader, never with cat. Sets _NYIA_PROMPT_BODY (command substitution
# strips trailing newlines, as the old `$(cat)` did). Returns 0 accepted (status 0 of the reader: an empty
# file included), 2 absent (silent), 1 refused (one warning naming the file, no content). The reader runs
# FIRST; the classification after a non-zero status only picks the message and whether the legacy file is
# tried, and never leads to another read. A reader that cannot be loaded refuses a file that is there.
# Limit: Bash has no descriptor-relative walk, so a path swapped during the classification can change a
# message or which of the two project files is tried; both are read through the reader and are equally
# untrusted.
_nyia_read_project_prompt() {
    local project="$1" rel="$2" rc
    _NYIA_PROMPT_BODY=""
    if ! declare -f nyia_read_control_classified >/dev/null 2>&1; then
        _nyia_load_project_trust >/dev/null 2>&1 || true
    fi
    if ! declare -f nyia_read_control_classified >/dev/null 2>&1; then
        # An older copy of the libraries can already be loaded (their own guards return early):
        # load the reader library itself.
        local _xcu
        for _xcu in "${script_dir:-.}/../lib/exclusions-cache-utils.sh" "${script_dir:-.}/../lib/nyiakeeper/exclusions-cache-utils.sh" "$HOME/.local/lib/nyiakeeper/exclusions-cache-utils.sh"; do
            [[ -f "$_xcu" ]] || continue
            source "$_xcu" >/dev/null 2>&1 || true
            break
        done
    fi
    if declare -f nyia_read_control_classified >/dev/null 2>&1; then
        rc=0   # errexit-safe: a non-zero status is an outcome here, not a failure
        _NYIA_PROMPT_BODY="$(nyia_read_control_classified "$project" "$rel" 262144 2>/dev/null)" || rc=$?
    elif [[ -e "$project/$rel" || -L "$project/$rel" ]]; then
        rc=1
    else
        rc=2
    fi
    if [[ "$rc" -eq 1 ]]; then
        _NYIA_PROMPT_BODY=""
        print_warning "⚠ Skipped project prompt '$rel': it must be a regular file of at most 256 KiB (no link, no second hard link)"
    fi
    return "$rc"
}

# _nyia_project_layer <project> <file> <heading> — sets _NYIA_LAYER to one project prompt section: the
# shared path first, the legacy path only when the shared file is ABSENT (a refused shared file is not
# absent: falling back would let a planted link choose which file is read).
_nyia_project_layer() {
    local project="$1" file="$2" heading="$3" rc=0
    _NYIA_LAYER=""
    _nyia_read_project_prompt "$project" ".nyiakeeper/shared/prompts/$file" || rc=$?
    if [[ "$rc" -eq 2 ]]; then
        rc=0
        _nyia_read_project_prompt "$project" ".nyiakeeper/prompts/$file" || rc=$?
        [[ "$rc" -ne 0 ]] || print_deprecation ".nyiakeeper/prompts/" ".nyiakeeper/shared/prompts/"
    fi
    [[ "$rc" -eq 0 ]] || return 0
    _NYIA_LAYER="$heading"$'\n'"$_NYIA_PROMPT_BODY"$'\n\n'
}

compose_project_prompt() {
    local assistant_type="$1"
    local project_path="$2"
    local nyia_home; nyia_home="$(get_nyiakeeper_home)" || true
    
    print_verbose "Composing prompt for $assistant_type"
    
    local final_prompt=""
    local script_dir; script_dir="$(dirname "$(realpath "${BASH_SOURCE[0]}")")"
    local nyia_prompts; nyia_prompts="$(_nyia_system_prompts_dir)" || true
    # User override source per the active profile's MODE (Plan 288): global for
    # auth-only, the profile's own dir for a persona. ORDERING CONTRACT:
    # NYIA_AUTH_PROFILE_CLI is exported by cli-parser.sh at launcher startup, before
    # any dispatch reaches generate_assistant_prompts/compose — so the active profile
    # is always resolved here. Only steps 3/5 below (user overrides) route through
    # this dir; the Nyia protected/base sections (1/2/4/8) and team/project sections
    # (5b/6/7) are profile-independent by design.
    local user_prompts; user_prompts="$(_profile_content_source_dir "$nyia_home" "prompts")" || true

    # 1. Protected prefix (security constraints)
    if [[ -f "$nyia_prompts/protected/universal-prefix.md" ]]; then
        final_prompt+="$(cat "$nyia_prompts/protected/universal-prefix.md")"$'\n\n'
    else
        print_error "Critical: Missing protected prefix"
        return 1
    fi

    # 1b. Output style (Plan 394): base behaviour, placed before every overridable section
    if [[ -f "$nyia_prompts/protected/output-style.md" ]]; then
        final_prompt+="$(cat "$nyia_prompts/protected/output-style.md")"$'\n'
        final_prompt+="$(_output_emoji_line "$project_path")"$'\n'
        final_prompt+="$(_language_line "$project_path")"$'\n\n'
    else
        print_error "Critical: Missing protected output style"
        return 1
    fi

    # 2a. Nyia core (Plan 436): what every role keeps. Protected: fatal if missing.
    if [[ -f "$nyia_prompts/protected/nyia-core.md" ]]; then
        final_prompt+="$(cat "$nyia_prompts/protected/nyia-core.md")"$'\n\n'
    else
        print_error "Critical: Missing protected Nyia core"
        return 1
    fi

    # 2b. Session role (Plan 436 R3-R5): exactly ONE role file fills this slot, and only this slot. The
    # order of the layers is fixed here, so no role, whoever chose it, can remove, move or replace
    # another layer. The role is appended as a FILE when the prompt is written out below: everything
    # composed so far is the head, the layers that follow are collected as the tail.
    local prompt_head="$final_prompt"
    final_prompt=""

    # 3. User global base overrides
    if [[ -f "$user_prompts/base-overrides.md" ]]; then
        final_prompt+="# User Base Customizations"$'\n'
        final_prompt+="$(cat "$user_prompts/base-overrides.md")"$'\n\n'
    fi

    # 4. Assistant-specific configurable
    if [[ -f "$nyia_prompts/configurable/${assistant_type}-system.md" ]]; then
        final_prompt+="$(cat "$nyia_prompts/configurable/${assistant_type}-system.md")"$'\n\n'
    fi

    # 5. User global assistant overrides
    if [[ -f "$user_prompts/${assistant_type}-overrides.md" ]]; then
        final_prompt+="# User ${assistant_type} Customizations"$'\n'
        final_prompt+="$(cat "$user_prompts/${assistant_type}-overrides.md")"$'\n\n'
    fi

    # 5b. Team prompts (between user and project — project is closer to code, wins via ordering)
    local team_dir
    team_dir=$(resolve_team_dir)
    # Defense-in-depth: the team-prompt filename embeds $assistant_type; it is fixed
    # by which launcher binary ran (not team/remote-controlled), but assert its shape
    # so it can never become a path-traversal seam if that ever changes.
    if [[ -n "$team_dir" && "$assistant_type" =~ ^[a-z][a-z0-9-]*$ ]]; then
        local team_prompts="$team_dir/prompts"
        # SHIELD (328b): team prompts are READ (cat) into the composed prompt, not
        # copied — so a symlinked prompt file/dir would exfiltrate a host file into
        # the prompt. Validate BEFORE any cat: the -L checks run first (they do not
        # dereference), so a symlink is skipped with no fallback read.
        if [[ -L "$team_prompts" ]]; then
            print_warning "⚠ Skipped team prompts: '$team_prompts' is a symlink"
        else
            local _team_po="$team_prompts/project-overrides.md"
            if [[ -L "$_team_po" ]]; then
                print_warning "⚠ Skipped team prompt 'project-overrides.md': symlink not allowed"
            elif [[ -f "$_team_po" ]]; then
                final_prompt+="# Team Global Overrides"$'\n'
                final_prompt+="$(cat "$_team_po")"$'\n\n'
            fi
            local _team_ap="$team_prompts/${assistant_type}-project.md"
            if [[ -L "$_team_ap" ]]; then
                print_warning "⚠ Skipped team prompt '${assistant_type}-project.md': symlink not allowed"
            elif [[ -f "$_team_ap" ]]; then
                final_prompt+="# Team ${assistant_type} Specific"$'\n'
                final_prompt+="$(cat "$_team_ap")"$'\n\n'
            fi
        fi
    fi

    # 6. Project global overrides (shared path first, legacy fallback; Plan 469: no-follow reads)
    _nyia_project_layer "$project_path" "project-overrides.md" "# Project Global Overrides"
    final_prompt+="$_NYIA_LAYER"

    # 7. Project assistant-specific (shared path first, legacy fallback)
    _nyia_project_layer "$project_path" "${assistant_type}-project.md" "# Project ${assistant_type} Specific"
    final_prompt+="$_NYIA_LAYER"

    # 7b. Workspace members (Plan 391 R18): they are outside the working directory now.
    if declare -f nyia_workspace_prompt_section >/dev/null 2>&1; then
        final_prompt+="$(nyia_workspace_prompt_section)"
    fi

    # 8. Protected suffix (enforcement)
    if [[ -f "$nyia_prompts/protected/universal-suffix.md" ]]; then
        final_prompt+="$(cat "$nyia_prompts/protected/universal-suffix.md")"$'\n\n'
    else
        print_error "Critical: Missing protected suffix"
        return 1
    fi
    
    # The role of this session (slot 2b). A launch resolved it before anything else and owns the copy
    # (nyia_role_launch_prepare). Any other caller gets it resolved here, with no question: a project role
    # file this host did not approve is skipped, and the copy is removed before this function returns.
    local role_owned=false
    if [[ -z "${NYIA_ROLE_FILE:-}" || "${NYIA_ROLE_PROJECT:-}" != "$project_path" || -L "$NYIA_ROLE_FILE" || ! -f "$NYIA_ROLE_FILE" ]]; then
        local _NYIA_PT_ASK=""
        role_owned=true
        nyia_role_resolve "$project_path" launch >/dev/null || { nyia_role_cleanup; return 1; }
    fi
    local role_file="$NYIA_ROLE_FILE" role_name="$NYIA_ROLE_NAME" role_source="$NYIA_ROLE_SOURCE"
    local role_bytes role_sep="" composed_bytes
    if ! nyia_role_name_ok "$role_name" || [[ ! -r "$role_file" ]] || ! role_bytes="$(wc -c < "$role_file")"; then
        print_error "Critical: the session role could not be read"
        [[ "$role_owned" != true ]] || nyia_role_cleanup
        return 1
    fi
    role_bytes="${role_bytes//[!0-9]/}"
    # R9: the role bytes go in as they are. ONE newline of the composer's own when the file does not end
    # with one, so the next layer starts on its own line (a separator, not part of the role).
    [[ -z "$(tail -c 1 -- "$role_file")" ]] || role_sep=$'\n'
    prompt_head+="# Session Role: $role_name"$'\n'

    # Add composition metadata (the sizes count the head, the role file and the tail so far)
    final_prompt+="# Prompt Composition Info"$'\n'
    final_prompt+="- Assistant: $assistant_type"$'\n'
    final_prompt+="- Role: $role_name ($role_source)"$'\n'
    final_prompt+="- Composed: $(date -Iseconds)"$'\n'
    composed_bytes=$(( $(printf '%s' "$prompt_head$final_prompt" | wc -c) + role_bytes + ${#role_sep} + 1 ))
    final_prompt+="- System Prompt: $(( composed_bytes < 10000 ? composed_bytes : 10000 )) chars"$'\n'
    final_prompt+="- User Prompt: 1 chars"$'\n'
    composed_bytes=$(( $(printf '%s' "$prompt_head$final_prompt" | wc -c) + role_bytes + ${#role_sep} + 1 ))
    final_prompt+="- Total Size: $composed_bytes chars"$'\n'

    # Head, the role file to file (never through a variable: its bytes stay exact), then the tail.
    printf '%s' "$prompt_head"
    cat -- "$role_file"
    printf '%s%s\n' "$role_sep" "$final_prompt"
    [[ "$role_owned" != true ]] || nyia_role_cleanup
    return 0
}

get_prompt_filename() {
    local assistant_cli="$1"
    case "$assistant_cli" in
        claude) echo "nyia-prompt.md" ;;   # Plan 396: claude auto-loads a nested CLAUDE.md (a second copy)
        codex) echo "AGENTS.md" ;;
        opencode|opencodev2) echo "OPENCODE.md" ;;   # 448: each in its own per-assistant dir
        vibe) echo "VIBE.md" ;;
        *) echo "$(echo "$assistant_cli" | tr '[:lower:]' '[:upper:]').md" ;;
    esac
}

# _nyia_need_footprint_lib — load lib/footprint-policy.sh (Plan 356) from the source tree or the
# installed copy. Fails when neither exists; callers then keep the legacy behaviour.
_nyia_need_footprint_lib() {
    declare -f nyia_apply_gitignore_policy >/dev/null 2>&1 && return 0
    local c
    for c in "${script_dir:-}/../lib/footprint-policy.sh" "$HOME/.local/lib/nyiakeeper/footprint-policy.sh"; do
        # shellcheck source=/dev/null  # dev tree or installed copy, chosen at run time
        [[ -f "$c" ]] && source "$c" && declare -f nyia_apply_gitignore_policy >/dev/null 2>&1 && return 0
    done
    return 1
}

# nyia_launch_prune_md_exclusion <project> — Plan 392 R2/R5d: no prompt name is added to the exclude
# file any more (no root link); an older launch's names go once their root link is gone (the container
# removes it, session-cleanup.sh). Also names, once per launch, the bare pre-356 prompt lines (report).
nyia_launch_prune_md_exclusion() {
    _nyia_need_footprint_lib 2>/dev/null || return 0
    nyia_prune_md_exclusion "$1" || true
    nyia_warn_legacy_md_lines "$1" || true
}


generate_assistant_prompts() {
    local assistant_name="$1"
    local assistant_cli="$2"
    local project_path="$3"
    
    print_status_debug "Generating prompts for $assistant_name"
    
    # Get correct prompt filename for this assistant
    local prompt_filename; prompt_filename="$(get_prompt_filename "$assistant_cli")" || true
    
    # Generate content using the common prompt sandwich function (unchanged)
    local prompt_content
    if ! prompt_content=$(compose_project_prompt "$assistant_cli" "$project_path"); then
        print_error "Failed to generate prompt for $assistant_name"
        return 1
    fi
    
    # Use common functions to ensure complete context setup
    if ! ensure_assistant_context "$project_path" "$assistant_cli" "$assistant_name" "$prompt_content"; then
        print_error "Failed to setup complete context for $assistant_name"
        return 1
    fi
    
    # Plan 392 R1: nothing at the project root. The image hands this file to the CLI per session
    # (docker/shared/session-config.sh nyia_session_prompt); the user's own CLAUDE.md/AGENTS.md is never
    # looked at here and still loads natively.

    # Write prompt content to the actual file location.
    # Plan 373 R0 + phase-A review MF-1: never through a container-planted link, at the
    # leaf OR at a parent (.nyiakeeper/<assistant> -> ~/.claude was VERIFIED to overwrite
    # the host's own CLAUDE.md). The prompt inlines container-writable project prompts,
    # so following a link here lets a container instruct the host's assistant.
    local prompt_rel=".nyiakeeper/$assistant_cli/$prompt_filename"
    local prompt_file="$project_path/$prompt_rel"
    # Dev tree: ../lib/; installed layout: ../lib/nyiakeeper/ (candidate pair).
    if ! declare -f nyia_safe_write_under >/dev/null 2>&1; then
        _nyia_xcu="$script_dir/../lib/exclusions-cache-utils.sh"
        [[ -f "$_nyia_xcu" ]] || _nyia_xcu="$script_dir/../lib/nyiakeeper/exclusions-cache-utils.sh"
        source "$_nyia_xcu"
    fi
    if ! printf '%s\n' "$prompt_content" | nyia_safe_write_under "$project_path" "$prompt_rel"; then
        print_error "Refusing to write $prompt_file (a symlink, or a symlinked or non-directory parent)"
        return 1
    fi
    
    local file_size; file_size="$(wc -c < "$prompt_file")" || true
    print_success "Generated $prompt_filename ($file_size chars)"
    [[ "$assistant_cli" == claude ]] && nyia_prune_legacy_claude_prompt "$project_path" "$prompt_content"

    local problem
    if ! problem=$(nyia_prompt_delivery_problem "$assistant_cli" "$prompt_file"); then
        print_warning "$assistant_name will start WITHOUT the Nyia prompt (and its rules) this session: $prompt_rel: $problem"
    fi
    return 0
}

# Plan 396: the claude prompt was .nyiakeeper/claude/CLAUDE.md, which claude also loads as a nested
# CLAUDE.md once it reads a file there (the prompt then reached the model twice). <project> <prompt text>:
# the old file goes only when it equals the prompt this launch just wrote, byte for byte except the one
# "- Composed: <date -Iseconds>" line compose_project_prompt stamps (each file must hold exactly one).
# The compare uses a private copy of <prompt text> (0600 in a 0700 mktemp dir), never the project's new
# file: that dir is container-writable, and a file swapped for a FIFO or a link would hang or redirect it.
# Anything else (edited, older settings, a link, a link or non-directory parent, not a regular file, a
# second hard link, unreadable) is kept, never read through a link, with one notice. Never fatal.
NYIA_COMPOSED_LINE_RE='- Composed: [0-9]{4}-[0-9]{2}-[0-9]{2}T[0-9]{2}:[0-9]{2}:[0-9]{2}([+-][0-9]{2}:?[0-9]{2}|Z)'
# _nyia_same_but_composed <a> <b>: 0 when both hold one stamp line and are identical without it.
_nyia_same_but_composed() {
    local a b rc=1
    [[ "$(LC_ALL=C grep -c -x -E -- "$NYIA_COMPOSED_LINE_RE" "$1")" == 1 ]] || return 1
    [[ "$(LC_ALL=C grep -c -x -E -- "$NYIA_COMPOSED_LINE_RE" "$2")" == 1 ]] || return 1
    a="$(mktemp)" || return 1; b="$(mktemp)" || { rm -f -- "$a"; return 1; }
    if LC_ALL=C grep -v -x -E -- "$NYIA_COMPOSED_LINE_RE" "$1" > "$a" \
        && LC_ALL=C grep -v -x -E -- "$NYIA_COMPOSED_LINE_RE" "$2" > "$b" && cmp -s -- "$a" "$b"; then rc=0; fi
    rm -f -- "$a" "$b"
    return "$rc"
}

nyia_prune_legacy_claude_prompt() {
    local project="$1" content="$2" rel=".nyiakeeper/claude/CLAUDE.md" old dir canon same=1
    old="$project/$rel"
    [[ -e "$old" || -L "$old" ]] || return 0
    if dir="$(mktemp -d)" && [[ -d "$dir" && ! -L "$dir" ]]; then
        # 256 KiB + 1: a larger old file cannot match a prompt the image accepts; refused = kept
        if ( umask 077; printf '%s\n' "$content" > "$dir/new" ) \
            && nyia_safe_read_control_under "$project" "$rel" 262145 > "$dir/old" 2>/dev/null \
            && { cmp -s -- "$dir/old" "$dir/new" || _nyia_same_but_composed "$dir/old" "$dir/new"; }; then same=0; fi
        rm -rf -- "$dir"
    fi
    if (( same == 0 )) && canon="$(nyia_physical_path "$project")" \
        && ( nyia_pinned_cd "$project/.nyiakeeper/claude" "$canon/.nyiakeeper/claude" \
             && [[ -f ./CLAUDE.md && ! -L ./CLAUDE.md ]] && rm -f -- ./CLAUDE.md ); then
        print_info "Removed the old Nyia prompt $rel (now .nyiakeeper/claude/nyia-prompt.md)"
        return 0
    fi
    print_warning "Kept $rel: it is not the prompt Nyia generates now (edited, older settings, or a link). Claude may load it as a nested CLAUDE.md, a second copy of the Nyia prompt. Delete it if you did not write it."
    return 0
}

# Plan 392 (review of part 2, SF3): the image refuses a prompt file it cannot use (session-config.sh
# _nyia_session_prompt_file, session-prompt.py) and the session then starts WITHOUT the Nyia prompt;
# its one stderr line is easy to miss once the TUI takes the screen. The same rules, checked on the
# host right after the write, so the user is told BEFORE the container starts. <cli> <file>: prints
# the reason and returns 1 when delivery would fail. Never fatal (the caller only warns).
nyia_prompt_delivery_problem() {
    local cli="$1" file="$2" size
    case "$cli" in claude|codex|opencode|opencodev2|vibe) ;; *) return 0 ;; esac
    if [[ -L "$file" || -L "${file%/*}" || -L "${file%/*/*}" ]]; then
        echo "it or a parent directory is a link"; return 1
    fi
    [[ -f "$file" ]] || { echo "missing or not a regular file"; return 1; }
    [[ "$cli" == vibe ]] && return 0                       # size and UTF-8: only the image checks them (vibe-hooks.sh)
    size=$(wc -c < "$file" 2>/dev/null | tr -d ' ')
    [[ "$size" =~ ^[0-9]+$ ]] || { echo "unreadable"; return 1; }
    (( size > 0 )) || { echo "empty"; return 1; }
    (( size <= 262144 )) || { echo "$((size / 1024)) KiB, over the 256 KiB limit"; return 1; }
    # codex: "developer_instructions=" + 2 quotes = 25 bytes before any escape; 120 KiB per argv word
    if [[ "$cli" == codex ]] && (( size + 25 > 122880 )); then echo "over 120 KiB once encoded for codex"; return 1; fi
    if command -v iconv >/dev/null 2>&1 && ! iconv -f UTF-8 -t UTF-8 < "$file" >/dev/null 2>&1; then
        echo "not valid UTF-8"; return 1
    fi
    return 0
}

# === DOCKER OPERATIONS ===

# _resolve_custom_base_id <base_image> — print the local image Id of the custom base,
# pulling it once when it is not present locally. Non-zero when it still cannot be read.
_resolve_custom_base_id() {
    local base_image="$1" base_id
    base_id=$(docker image inspect --format '{{.Id}}' "$base_image" 2>/dev/null) || base_id=""
    if [[ -z "$base_id" ]]; then
        nyia_refuse_short_pull "$base_image" && return 1
        # stdout is the Id: progress and pull output go to stderr
        print_info "Base image not present locally, pulling: $base_image" >&2
        docker pull "$base_image" >&2 || return 1
        base_id=$(docker image inspect --format '{{.Id}}' "$base_image" 2>/dev/null) || base_id=""
    fi
    _is_valid_image_id "$base_id" || return 1
    echo "$base_id"
}

# _custom_base_session_ok <base> <assistant> <flavor> — 0 iff the base carries a current session-config
# label. A custom build never refreshes its base, so an old base must be fixed first (by its own command).
_custom_base_session_ok() {
    local base="$1" assistant="$2" flavor="$3" label
    label=$(_nyia_image_session_label "$base")
    _nyia_session_label_ok "$label" "$NYIA_SESSION_CONFIG_REQUIRED" && return 0
    print_error "Base image $base is too old (session-config ${label:-none}, need >= $NYIA_SESSION_CONFIG_REQUIRED)."
    print_error "A custom image inherits it and would be refused at every launch, however often it is rebuilt."
    if _nyia_base_ref_flavor "$base" "$assistant" >/dev/null; then
        print_error "Rebuild the base first:  $(_nyia_base_rebuild_cmd "$assistant" "$flavor")"
    else
        print_error "Rebuild or update that base first (it is not a Nyia-named image)."
    fi
    print_error "Then retry:  nyia-${assistant} --build-custom-image${flavor:+ --flavor $flavor} --no-cache"
    return 1
}

# Custom image building for end-users (power user feature)
build_custom_image() {
    local assistant_name="$1"

    local base_image

    # Determine base image (priority: override > flavor > default). The rule lives in
    # resolve_custom_base_image (shared.sh, Plan 339) so the launch-time stale-base check
    # resolves exactly the same ref. It reuses the run-path image helpers, so the base
    # follows the same registry + channel-aware tag rules as normal selection (Plan 269).
    if ! base_image=$(resolve_custom_base_image "$assistant_name" "${FLAVOR:-}"); then
        print_error "Cannot determine the base image for custom image building"
        return 1
    fi
    if [[ -z "${BASE_IMAGE_OVERRIDE:-}" && -n "${FLAVOR:-}" ]]; then
        print_info "Using flavor '${FLAVOR}' as base"
    fi
    
    # Check for Docker
    if ! command -v docker >/dev/null 2>&1; then
        print_error "Docker is required for custom image building"
        print_info "Install Docker: https://docs.docker.com/get-docker/"
        return 1
    fi
    
    # Resolve project path for overlay detection and slug derivation
    if [[ -z "${PROJECT_PATH:-}" ]]; then
        print_error "PROJECT_PATH is not set. Cannot determine project scope for overlay image naming."
        return 1
    fi

    # Check for overlays
    local user_overlay="$HOME/.config/nyiakeeper/${assistant_name}/overlay/Dockerfile"
    local project_overlay="${PROJECT_PATH}/.nyiakeeper/${assistant_name}/overlay/Dockerfile"
    local has_user_overlay=false
    local has_project_overlay=false

    if [[ -f "$user_overlay" ]]; then
        print_info "Found user overlay: $user_overlay"
        has_user_overlay=true
    fi

    if [[ -f "$project_overlay" ]]; then
        print_info "Found project overlay: $project_overlay"
        has_project_overlay=true
    fi

    if [[ "$has_user_overlay" == "false" && "$has_project_overlay" == "false" ]]; then
        print_error "No overlay Dockerfile found for custom image"
        print_info ""
        print_info "Create an overlay at one of these locations:"
        print_info "  User:    $user_overlay"
        print_info "  Project: $project_overlay"
        print_info ""
        print_info "Example overlay Dockerfile:"
        print_info "  ARG BASE_IMAGE"
        print_info "  FROM \${BASE_IMAGE}"
        print_info "  RUN apt-get update && apt-get install -y your-tools"
        print_info ""
        print_info "Build options:"
        print_info "  nyia-${assistant_name} --build-custom-image                 # Base image"
        print_info "  nyia-${assistant_name} --build-custom-image --flavor python # Python flavor as base"
        return 1
    fi

    # Build custom image name via the shared helper (Plan 266) so build output and
    # `--flavor custom`/`--flavor <base>-custom` resolution always agree.
    # The helper appends the project slug only when the project overlay exists and
    # PROJECT_PATH is set, matching the previous inline logic.
    local custom_image_name
    custom_image_name=$(compute_custom_image_name "$assistant_name" "${FLAVOR:-}" "$PROJECT_PATH")

    print_info "Building custom image: $custom_image_name (base: $base_image)"

    # Record which base this image is built from (Plan 339): the launch compares the label
    # with the base's CURRENT Id and warns when it moved. A base we cannot read is pulled
    # first; still unreadable -> fail, never an unlabeled image (that would silently disable
    # the warning, D-3396).
    local base_id
    if ! base_id=$(_resolve_custom_base_id "$base_image"); then
        print_error "Cannot read the base image $base_image (not present locally and the pull failed)"
        print_info "Build or pull the base first, then retry --build-custom-image"
        return 1
    fi
    # The custom image inherits the base's session-config label: on an old base it would be refused
    # at every launch however often it is rebuilt. Refuse here, naming the base and its fix.
    _custom_base_session_ok "$base_image" "$assistant_name" "${FLAVOR:-}" || return 1

    # Plan 388 OWNER-4: the project overlay is container-writable, so it is used only with the host's
    # approval (a trust record over its bytes; the diff and a y/N question otherwise). The build reads a
    # host-private copy of the verified bytes, never the project file.
    # The user overlay too: its folder is mounted read-write in every session.
    local project_overlay_copy="" user_overlay_copy=""
    if [[ -f "$user_overlay" || -L "$user_overlay" ]]; then
        _nyia_load_project_trust || return 1
        nyia_pt_gate_user_overlay "$assistant_name" || return 1
        user_overlay_copy="$REPLY"
    fi
    if [[ -f "$project_overlay" || -L "$project_overlay" ]]; then
        _nyia_load_project_trust && nyia_pt_gate_overlay "$PROJECT_PATH" "$assistant_name" \
            || { rm -f -- "$user_overlay_copy"; return 1; }
        project_overlay_copy="$REPLY"
    fi

    # Create temporary Dockerfile that combines overlays (host-private: mktemp is 0600)
    local temp_dockerfile
    temp_dockerfile=$(mktemp "${TMPDIR:-/tmp}/nyia-custom-build.XXXXXX") || { rm -f -- "$project_overlay_copy" "$user_overlay_copy"; return 1; }
    
    # Start with base image
    echo "FROM $base_image" > "$temp_dockerfile"
    echo "" >> "$temp_dockerfile"
    
    # Apply user overlay if exists (the verified copy)
    if [[ -n "$user_overlay_copy" ]]; then
        print_info "Applying user overlay..."
        # Strip ARG BASE_IMAGE and FROM lines, keep everything else
        sed '/^ARG BASE_IMAGE/d; /^FROM/d' "$user_overlay_copy" >> "$temp_dockerfile"
        rm -f -- "$user_overlay_copy"
        echo "" >> "$temp_dockerfile"
    fi
    
    # Apply project overlay if exists (the verified copy)
    if [[ -n "$project_overlay_copy" ]]; then
        print_info "Applying project overlay..."
        # Strip ARG BASE_IMAGE and FROM lines, keep everything else
        sed '/^ARG BASE_IMAGE/d; /^FROM/d' "$project_overlay_copy" >> "$temp_dockerfile"
        rm -f -- "$project_overlay_copy"
    fi
    
    # Show what will be built
    print_info "Combined Dockerfile:"
    local _cdf_line
    while IFS= read -r _cdf_line || [[ -n "$_cdf_line" ]]; do
        printf '  %s\n' "$(nyia_show_config_text "$_cdf_line")"   # project text: escaped (Plan 410)
    done < "$temp_dockerfile"
    
    # Build the image
    local no_cache_flag=""
    [[ "${NO_CACHE:-false}" == "true" ]] && no_cache_flag="--no-cache"
    print_info "Building image (this may take a while)..."
    # Plan 388 R4b (D-20261103-no-context-all-overlays): the Dockerfile on stdin, NO build context, so no
    # file of the (container-writable) project reaches the build. A local COPY/ADD then fails (hint below).
    if docker build $no_cache_flag \
            --label "${NYIA_CUSTOM_BASE_REF_LABEL}=${base_image}" \
            --label "${NYIA_CUSTOM_BASE_ID_LABEL}=${base_id}" \
            -t "$custom_image_name" - < "$temp_dockerfile"; then
        print_success "Custom image built successfully: $custom_image_name"

        # Egress-hardened OUTERMOST layer (Plan 283): with --egress, wrap the overlay we
        # just built in the egress variant so restrict-local selects it. Egress MUST be on
        # top (its root-init runs first). FAIL-CLOSED: a failure here is a hard error.
        if [[ "${BUILD_EGRESS:-false}" == "true" ]]; then
            local egress_ctx egress_tag
            if ! egress_ctx=$(_resolve_egress_docker_context); then
                print_error "Egress build context not found (docker/egress/Dockerfile). Cannot harden the overlay."
                rm -f "$temp_dockerfile"; return 1
            fi
            egress_tag=$(egress_variant_image_name "$custom_image_name")
            print_info "Hardening overlay with the egress variant (outermost): $egress_tag"
            if docker build $no_cache_flag --build-arg BASE_IMAGE="$custom_image_name" \
                    -t "$egress_tag" -f "$egress_ctx/egress/Dockerfile" "$egress_ctx"; then
                print_success "Egress-hardened image built: $egress_tag"
                custom_image_name="$egress_tag"
            else
                print_error "Failed to build the egress-hardened layer (FAIL-CLOSED)."
                rm -f "$temp_dockerfile"; return 1
            fi
        fi

        print_info ""
        print_info "To use your custom image:"
        # Teach the custom pseudo-flavor shortcut (Plan 266); --image stays as fallback.
        local custom_flavor_shortcut
        if [[ -n "${FLAVOR:-}" ]]; then
            custom_flavor_shortcut="${FLAVOR}-custom"
        else
            custom_flavor_shortcut="custom"
        fi
        print_info "  nyia-${assistant_name} --flavor ${custom_flavor_shortcut}   # shortcut"
        print_info "  nyia-${assistant_name} --image $custom_image_name   # explicit fallback"
    else
        print_error "Failed to build custom image"
        declare -f nyia_pt_overlay_hint >/dev/null 2>&1 && nyia_pt_overlay_hint "$temp_dockerfile"
        rm -f "$temp_dockerfile"
        return 1
    fi
    
    # Cleanup
    rm -f "$temp_dockerfile"
    return 0
}



# Get environment variables from .creds/env file
# Arguments:
#   $1 - Project path (optional, defaults to current directory)
# Returns docker -e arguments for all exported variables
# _nyia_creds_warn <message> — both readers run at each launch, and the same file must not warn
# twice. A variable, not a file: get_creds_env_args runs in a subshell of the launcher that read first.
_nyia_creds_warn() {
    [[ "${_NYIA_CREDS_READ_ONCE:-}" == 1 ]] || print_warning "$1"
}

# _nyia_creds_line_text <name> <file> — the warning for a line not read as written. Never the value.
_nyia_creds_line_text() {
    printf '%s' "Check the $1 line in $2: only 'export NAME=value', then an optional # comment, is read."
}

# _nyia_creds_body <project> <rel> — sets NYIA_CREDS_BODY. 0 read, 1 absent, 2 refused and warned.
# WHY no-follow: a container can plant this path as a link, and the launcher would then read a host
# file and forward its credential-shaped lines into the box (Plan 342, reproduced).
_nyia_creds_body() {
    local f="$1/$2"
    NYIA_CREDS_BODY=""
    [[ -e "$f" || -L "$f" ]] || return 1
    if declare -f nyia_safe_read_control_under >/dev/null 2>&1 \
            && NYIA_CREDS_BODY="$(nyia_safe_read_control_under "$1" "$2" 2>/dev/null)"; then
        return 0
    fi
    _nyia_creds_warn "Ignoring $f: it is a link, has a linked parent, has a second hard link, or is over 64 KiB. Its credentials are not used. Fix: replace it with a regular file of its own in $1/.nyiakeeper/private/creds/env."
    return 2
}

# read_project_creds_env <project> — the ONE creds/env reader. Fills NYIA_CREDS_NAMES and
# NYIA_CREDS_VALUES (arrays, not stdout, so warnings and values stay apart and the guard above
# survives), and the NYIA_CREDS map (name → value) the launcher looks names up in. None of them is
# exported (Plan 342 R4): no host child (git, docker, the conf child) inherits a creds/env value.
# SECURITY (Plan 310): literal parse + allowlist; never `source`, no eval, no expansion.
read_project_creds_env() {
    # LC_ALL=C: the name regex must stay ASCII (a UTF-8 collating locale makes [A-Z] match É).
    local -x LC_ALL=C
    local project="$1" src=".nyiakeeper/private/creds/env" line name value rest
    NYIA_CREDS_NAMES=(); NYIA_CREDS_VALUES=()
    unset NYIA_CREDS; declare -gA NYIA_CREDS=()
    if ! _nyia_creds_body "$project" "$src"; then
        src=".nyiakeeper/creds/env"
        if ! _nyia_creds_body "$project" "$src"; then
            print_verbose "No credentials file found"
            _NYIA_CREDS_READ_ONCE=1
            return 0
        fi
        [[ "${_NYIA_CREDS_READ_ONCE:-}" == 1 ]] || print_deprecation ".nyiakeeper/creds/" ".nyiakeeper/private/creds/"
    fi
    while IFS= read -r line || [[ -n "$line" ]]; do
        line="${line%$'\r'}"        # tolerate CRLF (WSL2 / Windows editors)
        if [[ ! "$line" =~ ^[[:space:]]*export[[:space:]]+([A-Z_][A-Z0-9_]*)=(.*)$ ]]; then
            # A credential written without `export` is not read: say so (Plan 502 R6).
            if [[ "$line" =~ ^[[:space:]]*([A-Z_][A-Z0-9_]*)= ]] && is_allowed_creds_var "${BASH_REMATCH[1]}"; then
                _nyia_creds_warn "$(_nyia_creds_line_text "${BASH_REMATCH[1]}" "$project/$src")"
            fi
            continue
        fi
        name="${BASH_REMATCH[1]}"; value="${BASH_REMATCH[2]}"
        is_allowed_creds_var "$name" || { _nyia_creds_warn "Ignoring non-credential variable '${name}' from $project/$src (not passed to the container)"; continue; }
        # Plan 502 R6: a quoted value ends at its closing quote, an unquoted one at the first blank (so a
        # `#` with no blank before it stays part of the key). After it only a comment is expected.
        if [[ "$value" =~ ^\"([^\"]*)\"(.*)$ || "$value" =~ ^\'([^\']*)\'(.*)$ ]]; then
            value="${BASH_REMATCH[1]}"; rest="${BASH_REMATCH[2]}"
        else
            rest=""
            [[ "$value" != [\"\']* ]] || { value="${value:1}"; rest='"'; }   # no closing quote
            [[ ! "$value" =~ ^([^[:space:]]*)([[:space:]].*)$ ]] || { value="${BASH_REMATCH[1]}"; rest+="${BASH_REMATCH[2]}"; }
        fi
        rest="${rest#"${rest%%[![:space:]]*}"}"
        [[ -z "$rest" || "$rest" == '#'* ]] || _nyia_creds_warn "$(_nyia_creds_line_text "$name" "$project/$src")"
        NYIA_CREDS_NAMES+=("$name"); NYIA_CREDS_VALUES+=("$value"); NYIA_CREDS["$name"]="$value"
    done <<<"$NYIA_CREDS_BODY"
    _NYIA_CREDS_READ_ONCE=1
}

# nyia_cred_value <name> — a credential as the launcher sees it: creds/env (the private NYIA_CREDS
# map) first, then the user's own shell. Prints nothing when unset or when name is not a variable
# name. WHY the map check: on an indexed (non-assoc) array the subscript would be evaluated as
# arithmetic, so only a real associative NYIA_CREDS is consulted.
nyia_cred_value() {
    local -x LC_ALL=C
    local n="${1:-}"
    [[ "$n" =~ ^[A-Za-z_][A-Za-z0-9_]*$ ]] || return 0
    if [[ "$(declare -p NYIA_CREDS 2>/dev/null)" == "declare -A"* && -n "${NYIA_CREDS[$n]+x}" ]]; then
        printf '%s' "${NYIA_CREDS[$n]}"
        return 0
    fi
    printf '%s' "${!n:-}"
}

get_creds_env_args() {
    local project_path="${1:-$(pwd)}" i env_args=()
    read_project_creds_env "$project_path"
    for i in "${!NYIA_CREDS_NAMES[@]}"; do
        env_args+=(-e "${NYIA_CREDS_NAMES[i]}=${NYIA_CREDS_VALUES[i]}")
        print_verbose "Adding ${NYIA_CREDS_NAMES[i]} to container environment"
    done
    printf '%s\n' "${env_args[@]}"
}

# Create temporary environment file for Docker container
# ── Plan 340: documented, NON-SECRET <assistant>.conf settings that cross into the container ──────
# ONE owner for "which conf settings reach the box". Values come from the resolved GLOBAL conf only
# (never creds/env, never a project tier — project tiers are committable and OLLAMA_HOST redirects
# model/RAG traffic; same rule as NYIA_AUTH_PROFILE). Secrets never belong here: they travel through
# creds/env (is_allowed_creds_var) or the fixed key list inside create_docker_env_file.
# get_assistant_settings_keys <assistant> — space-separated allowlist; empty for assistants with none.
get_assistant_settings_keys() {
    case "${1:-}" in
        opencode|opencodev2) echo "OLLAMA_AUTO_SETUP ENABLE_OLLAMA OLLAMA_FILTER_TOOLS OLLAMA_HOST OLLAMA_DEFAULT_MODEL" ;;
        *)        echo "" ;;
    esac
}

# ── Plan 342: least-privilege provider keys ─────────────────────────────────────────────────────
# WHY: every box runs untrusted code, so it must not hold the keys of another assistant's provider.
# Only the well-known names below can be "foreign"; every other allow-listed name (ACME_API_KEY,
# MY_TOKEN, GOOGLE_*) is generic and reaches every assistant (Plan 332 custom keys keep working).
# get_well_known_provider_keys — the provider keys Nyia knows by name (Claude tokens: OWNER-1).
get_well_known_provider_keys() {
    echo "ANTHROPIC_API_KEY OPENAI_API_KEY MISTRAL_API_KEY GEMINI_API_KEY CLAUDE_CODE_OAUTH_TOKEN ANTHROPIC_AUTH_TOKEN"
}

# get_assistant_native_keys <assistant> — the well-known keys this assistant's provider uses.
# opencode is multi-provider by design. Unknown assistant → none (fail closed for well-known names).
get_assistant_native_keys() {
    case "${1:-}" in
        claude)   echo "ANTHROPIC_API_KEY CLAUDE_CODE_OAUTH_TOKEN ANTHROPIC_AUTH_TOKEN" ;;
        codex)    echo "OPENAI_API_KEY" ;;
        vibe)     echo "MISTRAL_API_KEY" ;;
        opencode|opencodev2) get_well_known_provider_keys ;;
        *)        echo "" ;;
    esac
}

# get_assistant_conf_shell_keys <assistant> — the native keys the env-file child may take from the
# conf or the HOST SHELL: native ∩ the pre-342 fixed list (ANTHROPIC/MISTRAL/OPENAI API keys). WHY:
# R3 keeps today's semantics. Host-shell ANTHROPIC_AUTH_TOKEN / CLAUDE_CODE_OAUTH_TOKEN /
# GEMINI_API_KEY never crossed before 342 (a gateway token exported on the host would silently switch
# Claude's auth or billing); they reach their own box through creds/env only. The full native list
# stays the basis of the foreign rule.
get_assistant_conf_shell_keys() {
    local k out=()
    for k in ANTHROPIC_API_KEY MISTRAL_API_KEY OPENAI_API_KEY; do
        _nyia_word_in "$k" "$(get_assistant_native_keys "${1:-}")" && out+=("$k")
    done
    echo "${out[*]}"
}

# _nyia_word_in <word> <list> — exact membership in a space-separated list (no substring match).
_nyia_word_in() {
    local w
    for w in $2; do [[ "$w" == "$1" ]] && return 0; done
    return 1
}

# is_foreign_provider_key <assistant> <name> — 0 iff name is well-known and not native to assistant.
is_foreign_provider_key() {
    [[ -n "${2:-}" ]] || return 1
    _nyia_word_in "$2" "$(get_well_known_provider_keys)" || return 1
    ! _nyia_word_in "$2" "$(get_assistant_native_keys "${1:-}")"
}

# validate_assistant_setting <key> <value> — 0 iff the value has the shape the in-box consumer expects.
#   booleans: true|false. OLLAMA_HOST: host[:port] — starts alphanumeric, ≤253 chars, no scheme, path,
#   user or space (the hooks build http://host:port from it), port 1-65535. OLLAMA_DEFAULT_MODEL: 1-128 chars of [A-Za-z0-9._:/-].
#   ASCII-only under LC_ALL=C (a UTF-8 collating locale over-matches [A-Za-z]). Unknown key → 1.
validate_assistant_setting() {
    local key="${1:-}" value="${2:-}" port
    local -x LC_ALL=C
    case "$key" in
        OLLAMA_AUTO_SETUP|ENABLE_OLLAMA|OLLAMA_FILTER_TOOLS)
            [[ "$value" =~ ^(true|false)$ ]] ;;
        OLLAMA_HOST)
            [[ "$value" =~ ^[A-Za-z0-9]([A-Za-z0-9.-]{0,252})?(:[0-9]{1,5})?$ ]] || return 1
            port="${value##*:}"
            [[ "$port" == "$value" ]] && return 0                 # no port given → default applies in-box
            (( 10#$port >= 1 && 10#$port <= 65535 )) ;;
        OLLAMA_DEFAULT_MODEL)
            [[ "$value" =~ ^[A-Za-z0-9._:/-]{1,128}$ ]] ;;
        *)  return 1 ;;
    esac
}

# append_validated_assistant_settings <scratch> <env_file> — the PARENT half of the settings path:
#   the conf-sourcing child (a function-less bash whose stdout IS the env-file) wrote its non-empty
#   candidates to <scratch>; validate each here, append the good ones, name the dropped ones on
#   STDERR (this function's caller returns the env-file path on stdout). Always returns 0.
append_validated_assistant_settings() {
    local scratch="${1:-}" env_file="${2:-}" line key value
    [[ -n "$scratch" && -f "$scratch" && -n "$env_file" ]] || return 0
    while IFS= read -r -d '' line; do                                     # NUL-separated records
        key="${line%%=*}"; value="${line#*=}"
        if validate_assistant_setting "$key" "$value"; then
            printf '%s=%s\n' "$key" "$value" >> "$env_file"
        else
            print_warning "Ignoring ${key} from the assistant config: value has an unexpected shape (see docs/CONFIGURATION.md)" >&2
        fi
    done < "$scratch"
    return 0
}

# ---- Plan 409 (R1, R1b): the LAUNCHER owns the secrets env-file ----------------------------------
# WHY a global and not a function local: when `set -e` exits the script from inside a function, the
# EXIT trap runs AFTER the function's locals are gone, so a cleanup keyed on a local removed nothing
# and the file holding the credentials stayed in TMPDIR (verified on bash 5.2). The launcher makes the
# file (nyia_env_file_alloc) with the traps already installed, keeps its path in _NYIA_ENV_FILE, and
# only then lets create_docker_env_file fill it.
_NYIA_ENV_FILE=""
_NYIA_ENV_WARNED=""
_NYIA_ENV_SIGNALED=""
_NYIA_ENV_SIGS="EXIT INT TERM HUP QUIT"

# nyia_env_file_cleanup — idempotent. Removes the file, then clears the global ONLY if the file is
# gone; when rm fails, the global keeps the path (a later retry, e.g. at EXIT, tries again) and ONE
# warning names the file (escaped) so the user can remove it.
nyia_env_file_cleanup() {
    [[ -n "${_NYIA_ENV_FILE:-}" ]] || return 0
    rm -f -- "$_NYIA_ENV_FILE" 2>/dev/null
    if [[ -e "$_NYIA_ENV_FILE" || -L "$_NYIA_ENV_FILE" ]]; then
        if [[ "$_NYIA_ENV_WARNED" != "$_NYIA_ENV_FILE" ]]; then
            _NYIA_ENV_WARNED="$_NYIA_ENV_FILE"
            local shown="$_NYIA_ENV_FILE"
            if declare -F nyia_escape_text >/dev/null 2>&1; then nyia_escape_text "$shown" && shown="$REPLY"
            else printf -v shown '%q' "$shown"; fi
            print_warning "Nyia Keeper: could not remove the secrets env-file $shown; remove it by hand" >&2
        fi
        return 1
    fi
    print_verbose "Cleaned up env file: $_NYIA_ENV_FILE"
    _NYIA_ENV_FILE=""
    return 0
}

# _nyia_env_trap_cmd <`trap -p SIG` output> — REPLY = the handler command ("" when none). The text is
# bash's own quoting of the handler (`trap -- 'cmd' SIG`), so splitting it with eval is exact.
_nyia_env_trap_cmd() {
    REPLY=""
    [[ -n "${1:-}" ]] || return 0
    local -a _w=()
    eval "_w=($1)"
    REPLY="${_w[2]:-}"
}

_nyia_env_own_handler() {   # <SIG> — REPLY = our wrapper's command for SIG
    if [[ "$1" == EXIT ]]; then REPLY="_nyia_env_on_exit"; else REPLY="_nyia_env_on_signal $1"; fi
}

# nyia_env_traps_install — install the wrappers on EXIT INT TERM HUP QUIT. The handler already there is
# saved (`trap -p`) unless it is our own wrapper (string compare), so a second launch in the same shell
# never saves or stacks the wrapper; it is chained after our cleanup and restored by
# nyia_env_traps_restore on a normal return.
# WHY the two readings: in a `( ... )` subshell bash resets the caught traps but `trap -p` still SHOWS
# the parent's handlers until the first trap is changed there. Chaining such a stale handler would run
# the parent's EXIT handler in the subshell (verified on bash 5.2). So: read all five, change one (our
# QUIT wrapper), read the other four again; if any differs, the first reading was stale and the second
# one is the truth (QUIT: only an ignored disposition survives a subshell, so keep it only if ignored).
nyia_env_traps_install() {
    local sig own cur first quit_first stale=0
    quit_first="$(trap -p QUIT)"
    local -a firsts=()
    for sig in EXIT INT TERM HUP; do firsts+=("$(trap -p "$sig")"); done
    _nyia_env_own_handler QUIT
    # shellcheck disable=SC2064  # the handler text is built now, on purpose
    trap "$REPLY" QUIT
    local i=0
    for sig in EXIT INT TERM HUP; do
        [[ "$(trap -p "$sig")" == "${firsts[$i]}" ]] || stale=1
        i=$(( i + 1 ))
    done
    if (( stale )); then
        _nyia_env_trap_cmd "$quit_first"
        [[ -z "$REPLY" && -n "$quit_first" ]] || quit_first=""
    fi
    for sig in $_NYIA_ENV_SIGS; do
        _nyia_env_own_handler "$sig"; own="$REPLY"
        if [[ "$sig" == QUIT ]]; then cur="$quit_first"; else cur="$(trap -p "$sig")"; fi
        _nyia_env_trap_cmd "$cur"
        if [[ "$REPLY" != "$own" ]]; then
            printf -v "_NYIA_ENV_PREV_$sig" '%s' "$REPLY"
            printf -v "_NYIA_ENV_SAVED_$sig" '%s' "$cur"
        fi
        # shellcheck disable=SC2064  # the handler text is built now, on purpose
        trap "$own" "$sig"
    done
    _NYIA_ENV_SIGNALED=""
}

# nyia_env_traps_restore — put back every handler saved by nyia_env_traps_install (none -> default).
nyia_env_traps_restore() {
    local sig saved_var
    for sig in $_NYIA_ENV_SIGS; do
        _nyia_env_own_handler "$sig"
        _nyia_env_trap_cmd "$(trap -p "$sig")"
        [[ "$REPLY" == "_nyia_env_"* ]] || continue     # not ours (never installed, or already restored)
        saved_var="_NYIA_ENV_SAVED_$sig"
        if [[ -n "${!saved_var:-}" ]]; then eval "${!saved_var}"; else trap - "$sig"; fi
        printf -v "_NYIA_ENV_PREV_$sig" '%s' ""
        printf -v "_NYIA_ENV_SAVED_$sig" '%s' ""
    done
}

# EXIT: save $? first, set +e (the shell is ending; errexit must not cut this short), cleanup, then the
# previous EXIT handler with $? still the saved status (its return ignored), then exit with the ORIGINAL
# status. A previous handler that calls `exit N` ends the shell with N (secrets already gone).
_nyia_env_on_exit() {
    local _st=$?
    set +e
    [[ -n "$_NYIA_ENV_SIGNALED" ]] && _st="$_NYIA_ENV_SIGNALED"
    nyia_env_file_cleanup
    # Plan 456 R3-MF1: the --reviewer peers go BEFORE the end check, so a path a peer wrote is still seen.
    declare -f reviewer_teardown >/dev/null 2>&1 && reviewer_teardown
    # Plan 452 R6: the end-of-session check of rw+local members (idempotent: once per launch).
    declare -F nyia_ws_rwl_post_session >/dev/null 2>&1 && nyia_ws_rwl_post_session
    declare -F nyia_cos_view_cleanup >/dev/null 2>&1 && nyia_cos_view_cleanup   # Plan 496: the chief-of-staff member copy
    if [[ -n "${_NYIA_ENV_PREV_EXIT:-}" ]]; then
        (exit "$_st")
        eval "$_NYIA_ENV_PREV_EXIT"
    fi
    exit "$_st"
}

# INT/TERM/HUP/QUIT: cleanup FIRST, the previous handler for that signal (its return ignored; an
# `exit N` in it ends the shell with N, overriding 128+signo), then STOP the launch: reset the trap and
# re-raise, so the status is 128+signo and nothing after the interrupted step runs.
_nyia_env_on_signal() {
    local sig="$1" prev_var="_NYIA_ENV_PREV_$1" n
    set +e
    # Plan 482 R2: later signals (a closed pane sends HUP twice, to the whole process group) must not cut
    # the cleanup. HUP and PIPE are IGNORED (the docker commands the cleanup starts inherit it, so a group
    # HUP does not kill them); INT, TERM and QUIT are a caught no-op. The re-raise below resets them.
    trap '' HUP PIPE; trap ':' INT TERM QUIT
    nyia_env_file_cleanup
    # Plan 456 R3-MF1: the peers go before the end check (see _nyia_env_on_exit).
    declare -f reviewer_teardown >/dev/null 2>&1 && reviewer_teardown
    # Plan 452 R6: an interrupted launch still names what appeared in its rw+local members.
    declare -F nyia_ws_rwl_post_session >/dev/null 2>&1 && nyia_ws_rwl_post_session
    declare -F nyia_cos_view_cleanup >/dev/null 2>&1 && nyia_cos_view_cleanup   # Plan 496: the chief-of-staff member copy
    # Plan 482 R5: the two steps that sit inline after the client are skipped on this path (both idempotent).
    declare -F nyia_web_cleanup >/dev/null 2>&1 && nyia_web_cleanup
    declare -F nyia_gh_lock_release >/dev/null 2>&1 && nyia_gh_lock_release
    [[ -n "${!prev_var:-}" ]] && eval "${!prev_var}"
    # Set only now: an `exit N` in the previous handler above must keep its N at EXIT.
    n=$(kill -l "$sig" 2>/dev/null) && _NYIA_ENV_SIGNALED=$(( 128 + n ))
    trap - "$sig"
    kill -s "$sig" "${BASHPID:-$$}"
    # Still here: bash ignores an untrapped SIGQUIT in every mode, so the re-raise is a no-op for QUIT.
    # Stop the launch anyway, with the same status a death by that signal would give.
    exit "${_NYIA_ENV_SIGNALED:-1}"
}

# nyia_env_file_alloc — install the traps, then make the env-file (0600, owner-checked) and record it
# in _NYIA_ENV_FILE. Residual window (documented): a signal between mktemp's return and the assignment
# leaves an EMPTY file (no secret has been written yet).
nyia_env_file_alloc() {
    # Also installed at the top of each launcher; a second call is a no-op by design (our own wrapper is
    # never saved), and it guarantees the traps are in even for a caller that skipped the first one.
    nyia_env_traps_install
    nyia_env_file_cleanup || true        # a previous launch's leftover, if any
    local f
    f=$(mktemp -t nyia-env.XXXXXX) || { print_error "Cannot create the secrets env-file"; return 1; }
    _NYIA_ENV_FILE="$f"
    chmod 600 "$f" || { nyia_env_file_cleanup; return 1; }
    if [[ ! -O "$f" || -L "$f" || ! -f "$f" ]]; then
        print_error "Security check failed: temp file not owned by current user"
        nyia_env_file_cleanup
        return 1
    fi
    return 0
}

# nyia_env_file_fill <project_path> <assistant> [no-project: true] — create_docker_env_file into the
# launcher's file. The creator must echo back that same path (the hand-off contract); anything else
# refuses the launch. With "true" as the third argument the project's creds/env is not read (Plan 488).
nyia_env_file_fill() {
    local out
    [[ -n "${_NYIA_ENV_FILE:-}" ]] || return 1
    out=$(create_docker_env_file "$1" "$2" "$_NYIA_ENV_FILE" "${3:-false}") || return 1
    [[ "$out" == "$_NYIA_ENV_FILE" ]] || { print_error "Secrets env-file hand-off mismatch"; return 1; }
    [[ -f "$_NYIA_ENV_FILE" && ! -L "$_NYIA_ENV_FILE" ]] || return 1
}

# create_docker_env_file <project_path> [assistant] [env_file] [no_project]
# With <env_file> (Plan 409: every launcher), fills that launcher-owned file; without it (tests, direct
# callers), makes its own as before. Echoes the file's path. no_project=true (Plan 488): the project's
# creds/env is not read; only the user's own global config child contributes.
create_docker_env_file() {
    local project_path="${1:-$(pwd)}"
    local assistant_name="${2:-}"
    local env_file="${3:-}"
    local no_project="${4:-false}"

    # Create temp file with secure permissions from start
    # Use system temp dir which should have sticky bit set for security
    [[ -n "$env_file" ]] || env_file=$(mktemp -t nyia-env.XXXXXX)

    # Owner read/write only (Plan 342 R6): `--env-file` is read by the docker CLI, which runs as
    # this user (client side), so no group needs it. mktemp already creates 0600; chmod stays as a
    # belt against a permissive umask or a future mktemp change.
    chmod 600 "$env_file"
    
    # Verify we own the file before writing secrets (defense in depth)
    if [[ ! -O "$env_file" ]]; then
        print_error "Security check failed: temp file not owned by current user"
        rm -f "$env_file" 2>/dev/null || true
        return 1
    fi
    
    # Fail-closed secrets hygiene (Plan 305): every caller invokes us via $(...), so this
    # EXIT trap is LOCAL to that command-substitution subshell and never collides with the
    # caller's own cleanup_env_file trap. The concrete orphan it closes is the explicit
    # `return 1` on the config-resolve failure below (after credentials are written) — an
    # explicit return fires EXIT even inside $(...), which previously left the secret-bearing
    # temp behind. NB: with default bash, `set -e` is INERT inside command substitution (no
    # `inherit_errexit` set anywhere here), so the later config-source / awk / mv failures do
    # NOT currently abort the subshell; the trap is nonetheless armed over every early-exit
    # path as defense-in-depth and would still hold if inherit_errexit were ever enabled.
    # $temp_script/$temp_sorted/$temp_gate are declared later; unset expands to empty here (no
    # set -u), so the trap is safe throughout. The trap covers a signal WHILE this function runs (its
    # locals are still visible then); every explicit `return 1` below removes its files itself, since
    # on `return` the locals are gone before the trap fires (Plan 340). Disarmed on the success path
    # just before we echo the name, so the caller keeps the file.
    trap 'rm -f "$env_file" "$temp_script" "$temp_sorted" "$settings_scratch" "$auth_marker" "$temp_gate" 2>/dev/null' EXIT

    print_verbose "Creating Docker environment file (secure): $env_file"
    
    # Add credentials from creds/env file (private path first, legacy fallback). Plan 342: the
    # shared reader decides what exists; a -f test here would follow a planted link.
    # get_creds_env_args prints its argv one element per line: "-e" then "VAR=value" (Plan 310
    # shape). Consume them as PAIRS — the previous single-line `-e VAR=value` regex matched
    # nothing, so creds/env credentials silently never reached the container (found by Plan 340).
    # Plan 342: a well-known key foreign to this assistant is dropped (named in a verbose note, never
    # its value); _cred_names keeps every name creds/env supplied, for the conf child below.
    local _flag _kv _cred_names=()
    while IFS= read -r _flag; do
        if [[ "$_flag" =~ ^-e[[:space:]]+(.+)$ ]]; then          # tolerate a one-line producer
            _kv="${BASH_REMATCH[1]}"
        elif [[ "$_flag" == "-e" ]] && IFS= read -r _kv; then
            :
        else
            continue
        fi
        _cred_names+=("${_kv%%=*}")
        if is_foreign_provider_key "$assistant_name" "${_kv%%=*}"; then
            print_verbose "Not forwarding ${_kv%%=*} from creds/env: it belongs to another assistant's provider"
            continue
        fi
        echo "$_kv" >> "$env_file"
        print_verbose "Added credential: ${_kv%%=*}"
    done < <([[ "$no_project" == "true" ]] || get_creds_env_args "$project_path")
    
    # Source config file to get variables like GOOGLE_CLOUD_PROJECT and the
    # file-based API key + AUTH_METHOD. This file is profiled (Plan 286): the
    # DEFAULT profile keeps the legacy "$nyia_home/config/<name>.conf" path, a
    # named profile isolates it under profiles/<p>/config/. Fails closed on a
    # bad profile name (never leaks another profile's key).
    local config_file=""
    local nyia_home; nyia_home="$(get_nyiakeeper_home)" || true
    local conf_basename
    if [[ -n "$assistant_name" ]]; then
        # One basename = the assistant name (Plan 408: codex reads codex.conf, the name the
        # installer writes; the legacy openai-codex.conf is handled below).
        conf_basename="$assistant_name"
    else
        # Fallback to basename detection (may not work in all contexts)
        conf_basename="$(basename "$0" .sh)"
    fi
    local active_profile
    active_profile="$(resolve_active_profile)"
    if ! config_file="$(resolve_assistant_config_file "$nyia_home" "$conf_basename" "$active_profile")"; then
        # Explicit shred: on `return` the function's locals are gone before the EXIT trap of the
        # enclosing $(...) subshell fires, so the trap sees empty names and would orphan the file —
        # which now carries creds/env credentials (Plan 340 code review, security).
        rm -f "$env_file" 2>/dev/null
        return 1
    fi
    # Plan 419: a hand-made legacy openai-codex.conf in the active profile is migrated to codex.conf
    # (silent). Only when that fails (it still exists) is it read as before (Plan 408): as a fallback
    # when codex.conf is absent; when both exist codex.conf wins for settings, but the chatgpt_signin
    # gate below honours EITHER file (fail closed). ONE warning, printed here only.
    local legacy_conf="" legacy_auth="" conf_auth=""
    if [[ "$conf_basename" == "codex" ]]; then
        legacy_conf="$(resolve_assistant_config_file "$nyia_home" "openai-codex" "$active_profile")" || legacy_conf=""
        if [[ -n "$legacy_conf" && ( -e "$legacy_conf" || -L "$legacy_conf" ) ]]; then
            declare -f migrate_legacy_codex_conf >/dev/null 2>&1 || _nyia_load_migration_compat
            declare -f migrate_legacy_codex_conf >/dev/null 2>&1 \
                && migrate_legacy_codex_conf "$(dirname "$legacy_conf")" "$nyia_home" "${active_profile:-default}" || :
            [[ -e "$legacy_conf" || -L "$legacy_conf" ]] \
                && print_warning "could not migrate openai-codex.conf to codex.conf ($(nyia_show_config_text "$legacy_conf")): read as before"
        fi
        if [[ -n "$legacy_conf" && -f "$legacy_conf" ]]; then
            if [[ -f "$config_file" ]]; then
                # Only its AUTH_METHOD matters here, sourced in a child as the conf child does.
                legacy_auth="$(bash -c 'source "$1" >/dev/null 2>&1; printf "%s" "${AUTH_METHOD:-}"' _ "$legacy_conf" 2>/dev/null)" || true
            else
                config_file="$legacy_conf"
            fi
        fi
    fi
    
    if [[ -f "$config_file" ]]; then
        print_verbose "Sourcing config file: $config_file"
        # Create temporary script to source config and export variables.
        # Plan 340: the allowlisted NON-SECRET settings for this assistant. The child unsets them
        # before sourcing (a host-shell `export OLLAMA_HOST=…` must never cross — conf only) and
        # writes its non-empty candidates to a scratch file; the parent validates them below.
        # Plan 408 (code review): without the marker the chatgpt_signin gate cannot decide, so a
        # failed mktemp refuses the launch (fail closed, as Plans 292/305) instead of going on.
        local temp_script="" settings_keys settings_scratch="" auth_marker=""
        settings_keys="$(get_assistant_settings_keys "$assistant_name")"
        if ! { temp_script=$(mktemp) && settings_scratch=$(mktemp) && auth_marker=$(mktemp); }; then
            # 0600 (mktemp default); settings_scratch holds unvalidated candidates
            print_error "Could not create a temp file to read $config_file: refusing to launch"
            rm -f "$env_file" "$temp_script" "$settings_scratch" "$auth_marker" 2>/dev/null
            return 1
        fi
        cat > "$temp_script" << 'EOF'
# $1 = conf file, $2 = allowlisted setting names (space-separated), $3 = scratch file for them
# (NUL-separated records), $4 = file receiving the effective AUTH_METHOD for the parent,
# $5 = the native keys this child may forward (Plan 342: get_assistant_conf_shell_keys, i.e. native ∩
# the pre-342 list; nothing else of the well-known set crosses from the conf or the host shell),
# $6 = names creds/env already supplied: their host-shell value must not override creds/env
# (precedence conf > creds/env > host shell, as when the launcher still exported creds/env)
for var_name in $2 $6; do unset "$var_name"; done
source "$1"
[[ -n "${4:-}" ]] && printf '%s' "${AUTH_METHOD:-}" > "$4"

# Debug: Show AUTH_METHOD value
# Plan 453: $7 = "debug" when the launcher's log level is debug (the child has no helper, only this flag).
if [[ "${VERBOSE:-}" == "true" ]] || [[ "${NYIA_DEBUG:-}" == "true" ]] || [[ "${7:-}" == "debug" ]]; then
    # Plan 455: only a value the launcher knows is shown; anything else (a typo, a pasted secret) is <other>.
    case "${AUTH_METHOD:-}" in
        api_key|chatgpt_signin|device_code|token_setup|multi_provider|openai|anthropic) auth_shown="$AUTH_METHOD" ;;
        *) auth_shown="<other>" ;;
    esac
    echo "# DEBUG: AUTH_METHOD=$auth_shown" >&2
fi

# Export important config variables: GOOGLE_CLOUD_PROJECT (generic, OWNER-2) and the keys in $5.
for var_name in GOOGLE_CLOUD_PROJECT $5; do
    [[ -n "${!var_name:-}" ]] || continue
    if [[ "$var_name" == "GOOGLE_CLOUD_PROJECT" && "${!var_name}" == "your-project-name" ]]; then
        continue
    fi
    # Only pass OPENAI_API_KEY if not using chatgpt_signin authentication (AUTH_METHOD from the conf)
    if [[ "$var_name" == "OPENAI_API_KEY" && "${AUTH_METHOD:-}" == "chatgpt_signin" ]]; then
        if [[ "${VERBOSE:-}" == "true" ]] || [[ "${NYIA_DEBUG:-}" == "true" ]] || [[ "${7:-}" == "debug" ]]; then
            echo "# DEBUG: NOT passing OPENAI_API_KEY (chatgpt_signin)" >&2
        fi
        continue
    fi
    echo "${var_name}=${!var_name}"
done

# Plan 340: non-secret settings → scratch file (NOT stdout: stdout is the env-file). Validation
# happens in the parent, which owns the functions and the stderr channel.
if [[ -n "${3:-}" ]]; then
    for var_name in $2; do
        if [[ -n "${!var_name:-}" ]]; then
            printf '%s=%s\0' "$var_name" "${!var_name}" >> "$3"      # NUL: a value may contain a newline
        fi
    done
fi
EOF
        bash "$temp_script" "$config_file" "$settings_keys" "$settings_scratch" "$auth_marker" \
            "$(get_assistant_conf_shell_keys "$assistant_name")" "${_cred_names[*]}" \
            "$([[ "$(_nyia_log_rank)" -ge 2 ]] && printf debug)" >> "$env_file"
        rm -f "$temp_script"
        append_validated_assistant_settings "$settings_scratch" "$env_file"
        rm -f "$settings_scratch"
        conf_auth="$(cat "$auth_marker" 2>/dev/null)" || conf_auth=""
        rm -f "$auth_marker"
    else
        print_verbose "Config file not found: $config_file"
    fi
    # The chatgpt_signin gate applies to EVERY channel (conf, host shell via the child, creds/env): a
    # Codex box that signs in with a ChatGPT subscription must not get OPENAI_API_KEY (billing would
    # silently switch to the API). One enforcement point, AFTER all channels were appended (Plan 408 R2b).
    if [[ "$conf_auth" == "chatgpt_signin" || "$legacy_auth" == "chatgpt_signin" ]]; then
        # Removes `NAME=value` and a bare `NAME` line (docker's --env-file takes a bare name's value
        # from the docker CLI's environment, i.e. the host shell), with or without leading blanks.
        # grep exit 1 = every line removed (still a valid result); >1, or a failed mktemp/mv, means
        # the key may still be there: refuse the launch (fail closed, Plan 408 code review).
        local temp_gate="" gate_rc=0
        if ! temp_gate=$(mktemp); then        # 0600 (mktemp default)
            print_error "Could not withhold OPENAI_API_KEY (AUTH_METHOD=chatgpt_signin): no temp file; refusing to launch"
            rm -f "$env_file" 2>/dev/null
            return 1
        fi
        LC_ALL=C grep -vE '^[[:space:]]*OPENAI_API_KEY(=|$)' "$env_file" > "$temp_gate" || gate_rc=$?
        if (( gate_rc > 1 )) || ! mv "$temp_gate" "$env_file"; then
            print_error "Could not withhold OPENAI_API_KEY (AUTH_METHOD=chatgpt_signin): refusing to launch"
            rm -f "$temp_gate" "$env_file" 2>/dev/null
            return 1
        fi
        chmod 600 "$env_file"
        print_verbose "Withheld OPENAI_API_KEY (AUTH_METHOD=chatgpt_signin)"
    fi
    
    # Deduplicate env vars: keep last occurrence of each key, preserve original order
    # Uses only POSIX awk features (no GNU tac) for macOS/BSD compatibility
    local temp_sorted
    temp_sorted="$(mktemp)" || {
        print_error "Cannot create a temporary file for the environment file; refusing to launch"
        rm -f "$env_file" 2>/dev/null
        return 1
    }
    chmod 600 "$temp_sorted"
    awk -F= '{key=$1; lines[NR]=$0; keys[NR]=key; last[key]=NR} END{for(i=1;i<=NR;i++) if(last[keys[i]]==i) print lines[i]}' "$env_file" > "$temp_sorted"
    if [[ $? -eq 0 && -s "$temp_sorted" ]]; then
        mv "$temp_sorted" "$env_file"
        chmod 600 "$env_file"
    else
        print_verbose "Warning: env dedup failed, keeping original env file"
        rm -f "$temp_sorted"
    fi
    
    if [[ "${NYIA_DEBUG:-false}" == "true" ]]; then
        print_verbose "Environment file contents:"
        while IFS= read -r line; do
            print_verbose "  $(nyia_debug_env_line "$line")"
        done < "$env_file"
    fi
    
    trap - EXIT   # success: hand the secrets file off to the caller (Plan 305)
    echo "$env_file"
}


# Check if assistant credentials are available
# Arguments:
#   $1 - CLI command name
#   $2 - Assistant config directory (e.g. ~/.nyiakeeper/assistant)
#   $3 - Directory name for credentials (e.g. .codex)
#   $4 - API key environment variable
check_credentials() {
    local cli="$1"
    local cfg_dir="$2"
    local dir_name="$3"
    local api_env="$4"

    print_verbose "== Credential check for $cli =="
    print_verbose "Looking in directory: $cfg_dir"
    print_verbose "Directory contents:"
    if [[ -d "$cfg_dir" ]]; then
        print_verbose "$(ls -la "$cfg_dir" 2>/dev/null || echo 'Directory listing failed')"
    else
        print_verbose "Directory does not exist"
    fi

    # Assistant-specific credential checking
    case "$cli" in
        claude)
            # Check for Claude credentials on the host in the Nyia Keeper config directory
            # These will be mounted into the container at ~/.claude/
            if [[ ! -f "$cfg_dir/.credentials.json" ]]; then
                print_verbose "Claude credentials not found: $cfg_dir/.credentials.json"
                return 1
            fi

            # Also check for config file (settings/preferences)
            if [[ ! -f "$cfg_dir/.claude.json" ]]; then
                print_warning "Claude configuration not found"
                print_info "Claude will create default settings on first use"
                print_verbose "Missing config file: $cfg_dir/.claude.json"
                # Don't fail, just warn
            fi

            print_verbose "Claude credentials found at $cfg_dir/.credentials.json"
            return 0
            ;;
        opencode|opencodev2)
            # No pre-flight credentials needed - handles auth internally
            print_verbose "No pre-flight credential check needed for $cli"
            return 0
            ;;
        codex)
            # Codex can work with env var OR auth.json (creds/env via the private map, Plan 342)
            if [[ -n "$(nyia_cred_value OPENAI_API_KEY)" ]]; then
                print_verbose "Found OPENAI_API_KEY"
                return 0
            elif [[ -f "$cfg_dir/auth.json" && -s "$cfg_dir/auth.json" ]]; then
                print_verbose "Found auth.json"
                return 0
            else
                print_verbose "No OPENAI_API_KEY or auth.json found"
                return 1
            fi
            ;;
        vibe)
            # Vibe requires MISTRAL_API_KEY
            # Check 1: creds/env (private map, Plan 342) or the environment (takes priority)
            if [[ -n "$(nyia_cred_value MISTRAL_API_KEY)" ]]; then
                print_verbose "Found MISTRAL_API_KEY in environment"
                return 0
            fi

            # Check 2: Config file fallback
            local vibe_config_file
            vibe_config_file="$(dirname "$cfg_dir")/config/vibe.conf"
            if [[ -f "$vibe_config_file" ]]; then
                local key_from_config
                key_from_config=$(grep '^MISTRAL_API_KEY=' "$vibe_config_file" 2>/dev/null | head -1 | cut -d'=' -f2- | tr -d '"' | tr -d "'" | xargs)
                if [[ -n "$key_from_config" ]]; then
                    export MISTRAL_API_KEY="$key_from_config"
                    print_verbose "Found MISTRAL_API_KEY in config file"
                    return 0
                fi
            fi

            print_verbose "No MISTRAL_API_KEY found in environment or config"
            return 1
            ;;
        *)
            # Fallback: use generic logic for unknown assistants
            print_verbose "Using generic credential check for unknown assistant: $cli"
            
            # Skip credential check if no API key is expected
            if [[ -z "$api_env" ]]; then
                print_verbose "No API key required for $cli"
                return 0
            fi

            # Check environment variable
            if [[ -n "$api_env" && -n "$(nyia_cred_value "$api_env")" ]]; then
                print_verbose "Found credentials in ${api_env}"
                return 0
            fi

            # Check auth files
            local auth_file="$cfg_dir/auth.json"
            local cfg_file="$cfg_dir/${dir_name}.json"
            if [[ -f "$auth_file" && -s "$auth_file" ]]; then
                print_verbose "Found credentials file $auth_file"
                return 0
            fi
            if [[ -f "$cfg_file" && -s "$cfg_file" ]]; then
                print_verbose "Found credentials file $cfg_file"
                return 0
            fi
            
            print_verbose "No credentials found for $cli"
            return 1
            ;;
    esac
}

# Plan 274: decide whether a provider's login CLI accepts the generic
# `--device-code` flag. Historically this flag was appended for any config with
# AUTH_METHOD=device_code, but no current provider's login command supports it
# (Claude uses token_setup `claude /quit`; Codex uses chatgpt_signin
# `--device-auth`). Returns 0 only for providers explicitly listed here.
provider_supports_device_code_flag() {
    local provider="$1"

    case "$provider" in
        # Add a provider here only if its login command accepts `--device-code`.
        *)
            return 1
            ;;
    esac
}

# Plan 358: gate `--mcp-auth` to native Linux.
#
# An OAuth-protected remote MCP server needs a browser, and the browser must reach the CLI's OAuth
# callback. OpenCode V1 binds that callback to 127.0.0.1:19876 ONLY (measured; V2 binds a RANDOM loopback
# port, path /callback, also measured), so on Docker Desktop
# (macOS / WSL2) it is unreachable: port forwarding targets the container's bridge IP, not its
# loopback — the same constraint already documented for codex at :5017-5020. And unlike codex there is
# no device-code fallback: MCP OAuth registers grant_types ["authorization_code","refresh_token"] only.
#
# On native Linux it simply works, because get_docker_network_args returns --network host and the
# container's loopback IS the host's (verified end to end against a mock authorization server).
#
# A relay (container-side 0.0.0.0 listener + a 127.0.0.1-published port) would make Docker Desktop work
# and is feasible — python3 is in the image and the node user can bind 0.0.0.0 — but Nyia's users are on
# Linux today, so it is deliberately not built. This refusal is the promise that it can be.
#
# All output goes to STDERR: the launch path captures stdout in $( ), which is exactly how Plan 348's
# diagnostics got swallowed.
nyia_mcp_auth_preflight() {
    local assistant_cli="${1:-}"
    local project_path="${2:-$(pwd)}"

    if ! nyia_mcp_auth_assistant_ok "$assistant_cli"; then
        print_error "--mcp-auth is implemented for opencode and opencodev2 only (requested: ${assistant_cli:-none})." >&2
        print_error "  Other assistants support MCP, but each CLI has its own OAuth callback and flow," >&2
        print_error "  so each needs its own verification. Ask if you need one and it can be added." >&2
        return 1
    fi

    nyia_mcp_auth_name_is_valid "${MCP_AUTH_NAME:-}" || return 1

    if uses_docker_desktop; then
        print_error "--mcp-auth requires native Linux; it is not supported on Docker Desktop (macOS / WSL2)." >&2
        print_error "  Why: OpenCode binds its OAuth callback to 127.0.0.1 inside the container, and" >&2
        print_error "  Docker port forwarding reaches the container's bridge address rather than its loopback," >&2
        print_error "  so your browser cannot deliver the authorization code. MCP OAuth also offers no" >&2
        print_error "  device-code flow, so the workaround used for 'codex --login' does not apply here." >&2
        print_error "  This is a deliberate scope choice, not a dead end — a port relay would solve it." >&2
        print_error "  If you need macOS or Windows support, please open an issue and it can be built." >&2
        return 1
    fi

    # The native-Linux promise above holds only while get_docker_network_args returns
    # --network host, and under restrict-local it returns the egress BRIDGE instead — at
    # which point the callback is unreachable for exactly the Docker Desktop reason.
    # run_debug_shell does refuse this case (fail-closed, :4178), but it refuses in the
    # debug shell's words: a user who typed --mcp-auth is told the "Debug shell is not
    # available", which reads as unrelated. Refuse here instead, in MCP-auth's own terms.
    # Read-only: resolving the policy must not create the bridge this path will never use.
    if ! declare -f resolve_and_export_egress_policy >/dev/null 2>&1; then
        local _pol_dev="$script_dir/../lib/command-policy.sh"
        local _pol_inst="$HOME/.local/lib/nyiakeeper/command-policy.sh"
        [[ -f "$_pol_dev" ]] && source "$_pol_dev"
        [[ ! -f "$_pol_dev" && -f "$_pol_inst" ]] && source "$_pol_inst"
    fi
    if declare -f resolve_and_export_egress_policy >/dev/null 2>&1; then
        resolve_and_export_egress_policy "$assistant_cli" "$project_path" || return 1
    fi
    if [[ "${NYIA_EFFECTIVE_EGRESS_POLICY:-off}" == "restrict-local" ]]; then
        print_error "--mcp-auth is not available while network_egress_policy=restrict-local." >&2
        print_error "  Why: under that policy the container joins the egress bridge instead of host" >&2
        print_error "  networking, so OpenCode's callback on 127.0.0.1 is inside the container" >&2
        print_error "  only and your browser cannot deliver the authorization code." >&2
        print_error "  Fix: set network_egress_policy=off for this project, run --mcp-auth once, then" >&2
        print_error "  turn the policy back on. The stored credential persists, so this is one-time." >&2
        return 1
    fi

    # Plan 382: the config advice runs later, from the --mcp-auth launch site, once the
    # profile-aware global config dir is resolved (it reads the global layer too).
    return 0
}

# The assistants --mcp-auth is built for. opencodev2 (Plan 488) takes a stricter path than opencode:
# see nyia_mcp_auth_is_v2.
nyia_mcp_auth_assistant_ok() {
    [[ "${1:-}" == opencode || "${1:-}" == opencodev2 ]]
}

nyia_mcp_auth_is_v2() {
    [[ "${1:-}" == opencodev2 ]]
}

# V2 `mcp auth` starts a background `opencode serve --service` in the container and records it in
# <XDG_STATE_HOME>/opencode/service.json (fields id, version, url, pid, password). Measured on V2 2.6.5
# (VM, 2026-12-21): a service.json planted in that directory makes a plain `mcp auth` contact the URL in it
# (even with a dead pid) instead of starting its own service, and the run goes through that service.
# `mcp auth --standalone` exists, starts no service, writes no state file and ignores a planted one.
# So the run gets --standalone AND a state directory no session can write (nyia_mcp_auth_state_args).
# The token lands in the DATA directory (opencode.db), not in the state. The name is already validated by
# nyia_mcp_auth_name_is_valid.
nyia_mcp_auth_v2_command() {
    printf '%s' "opencode mcp auth --standalone ${1:-}"
}

# The state directory the V2 auth run uses: an empty tmpfs of this run. Sets NYIA_MCP_AUTH_STATE_ARGS (the
# env value and the tmpfs) and drops the per-project state leaf from NYIA_CFG_MOUNT_ARGS (every alias),
# which sessions of the project write. The data leaf stays: it is the project's token store by design.
nyia_mcp_auth_state_args() {
    local -a keep=()
    local i n=${#NYIA_CFG_MOUNT_ARGS[@]}
    for ((i = 0; i < n; i++)); do
        if [[ "${NYIA_CFG_MOUNT_ARGS[i]}" == -v && "${NYIA_CFG_MOUNT_ARGS[i+1]:-}" =~ /xdg-state:(rw|ro)$ ]]; then
            i=$((i + 1)); continue
        fi
        keep+=("${NYIA_CFG_MOUNT_ARGS[i]}")
    done
    NYIA_CFG_MOUNT_ARGS=(${keep[@]+"${keep[@]}"})
    NYIA_MCP_AUTH_STATE_ARGS=(-e XDG_STATE_HOME=/tmp/nyia-auth-state --tmpfs "/tmp/nyia-auth-state:rw,mode=1777")
}

# A directory with no OpenCode config above it (the VM run used /tmp; no project config was visible there). The V2 auth run has
# no project mount, so /tmp of the image is empty and not inside a git work tree. The safety of the run
# does not rest on this directory: it rests on the missing project mount.
nyia_mcp_auth_workdir() {
    printf '%s' /tmp
}

# Plan 382 R3b: the server name reaches `bash -c "opencode mcp auth <name>"`, so only plain names pass.
# No name is valid (OpenCode then offers a picker). The first character is a letter or digit so a
# name is never read as an option (--help). LC_ALL=C: a UTF-8 collating locale makes [A-Za-z]
# match letters such as é.
nyia_mcp_auth_name_is_valid() {
    local -x LC_ALL=C
    local name="${1:-}"
    [[ -z "$name" || "$name" =~ ^[A-Za-z0-9][A-Za-z0-9._-]{0,63}$ ]] && return 0
    print_error "--mcp-auth: invalid MCP server name (letters, digits, '.', '_', '-'; starts with a letter or digit; at most 64)." >&2
    return 1
}

# Plan 358 step 9: the config lint never runs on this path.
#
# --mcp-auth goes through run_debug_shell, which replaces the entrypoint with bash — so provider_init,
# and with it warn_project_opencode_config, never executes. A config problem therefore reaches the user
# as OpenCode's own generic message with no hint from Nyia.
#
# These checks are ADVISORY: they print and return 0. Getting them wrong must never block a launch that
# would have worked, because the shapes below are heuristics (see _mcp_declares_remote).
# All output is STDERR — the launch path captures stdout in $( ).
MCP_OAUTH_CALLBACK_URI="http://127.0.0.1:19876/mcp/oauth/callback"

# The config layers OpenCode loads, in its own load order (read from its DEBUG log): the global layer
# (the mounted config dir; Plan 382) then the project's. The generated config.json is Nyia's own and
# is skipped. The container can write every one of these paths, so a layer is read only when it is a
# plain regular file in a non-link directory and at most _MCP_LAYER_MAX_BYTES: a planted link must not
# make the host read (and send to curl) some other file.
_MCP_LAYER_MAX_BYTES=262144
_mcp_config_layers() {
    local project_path="$1" global_dir="${2:-}" f files=()
    [[ -n "$global_dir" ]] && files+=("$global_dir/opencode.json" "$global_dir/opencode.jsonc")
    # An empty project path = no project layer (the V2 auth run has none): never expand it to /opencode.json.
    [[ -n "$project_path" ]] && files+=("$project_path/opencode.json" "$project_path/opencode.jsonc" \
            "$project_path/.opencode/opencode.json" "$project_path/.opencode/opencode.jsonc")
    for f in "${files[@]}"; do
        _mcp_layer_is_readable "$f" && printf '%s\n' "$f"
    done
    return 0
}

_mcp_layer_is_readable() {
    local f="$1" size
    # Only .opencode/ is checked as a directory: the project root or the global dir may legitimately
    # be reached through a link (a symlinked checkout), and the container cannot swap either.
    [[ -f "$f" && ! -L "$f" ]] || return 1
    [[ "$(basename "$(dirname "$f")")" != ".opencode" || ! -L "$(dirname "$f")" ]] || return 1
    size=$(wc -c <"$f" 2>/dev/null) || return 1
    [[ "$size" =~ ^[[:space:]]*[0-9]+[[:space:]]*$ ]] && (( size <= _MCP_LAYER_MAX_BYTES ))
}

# 0 = parses, 1 = does NOT parse, 2 = no tool available to judge (never report a problem on 2).
# jq is optional on the host (lib/auto-update.sh only uses it when present), so python3 is the
# fallback and "neither" is a real outcome rather than an error.
_mcp_json_parses() {
    local f="$1"
    if command -v jq >/dev/null 2>&1; then
        jq -e . "$f" >/dev/null 2>&1 && return 0 || return 1
    fi
    if command -v python3 >/dev/null 2>&1; then
        python3 -I -c 'import json,sys; json.load(open(sys.argv[1]))' "$f" >/dev/null 2>&1 \
            && return 0 || return 1
    fi
    return 2
}

# Best-effort key scan, in the spirit of warn_project_opencode_config: a remote MCP server is an
# object carrying "type": "remote". Deliberately not a parse — this must not disagree with OpenCode
# about valid-but-unusual formatting and warn about a config that actually works.
_mcp_declares_remote() {
    grep -qE '"type"[[:space:]]*:[[:space:]]*"remote"' "$1" 2>/dev/null
}

_mcp_declares_client_id() {
    grep -qE '"client[Ii]d"[[:space:]]*:' "$1" 2>/dev/null
}

# First remote server URL found across the layers; enough to fetch metadata from its origin.
_mcp_first_remote_url() {
    local f
    for f in "$@"; do
        _mcp_declares_remote "$f" || continue
        grep -oE '"url"[[:space:]]*:[[:space:]]*"https?://[^"]+"' "$f" 2>/dev/null \
            | head -1 | grep -oE 'https?://[^"]+' && return 0
    done
    return 1
}

# 0 = the authorization server advertises NO registration_endpoint (so a client id must be issued
# out of band), 1 = it does advertise one, 2 = could not tell (offline, no curl, no metadata).
# This is the check that would have replaced a multi-hour diagnosis with one printed line.
_mcp_as_lacks_dcr() {
    local url="$1" origin meta
    command -v curl >/dev/null 2>&1 || return 2
    origin=$(printf '%s' "$url" | grep -oE '^https?://[^/]+') || return 2
    [[ -n "$origin" ]] || return 2
    meta=$(curl -fsS --max-time 6 "$origin/.well-known/oauth-authorization-server" 2>/dev/null) || return 2
    [[ -n "$meta" ]] || return 2
    printf '%s' "$meta" | grep -q '"registration_endpoint"' && return 1
    return 0
}

# nyia_mcp_auth_config_preflight <project_path> [server_name] [global_config_dir]
nyia_mcp_auth_config_preflight() {
    local project_path="${1-$(pwd)}" server_name="${2:-}" global_dir="${3:-}"
    local layers=() f
    while IFS= read -r f; do [[ -n "$f" ]] && layers+=("$f"); done < <(_mcp_config_layers "$project_path" "$global_dir")

    # (a) LOUD: an unparseable layer is ignored silently by OpenCode, which looks exactly like
    # "nothing configured" — the single most misleading failure on this path.
    for f in "${layers[@]}"; do
        [[ "$f" == *.jsonc ]] && continue   # comments are legal there; a strict parse would cry wolf
        # `cmd; [[ $? -eq 1 ]]` is the shape that has aborted harnesses in this repo under errexit;
        # capture the status in a condition context instead.
        local parse_rc=0
        _mcp_json_parses "$f" || parse_rc=$?
        if [[ $parse_rc -eq 1 ]]; then
            print_error "$(basename "$f") is not valid JSON — OpenCode will IGNORE it silently." >&2
            print_error "  Path: $f" >&2
            print_error "  That looks identical to having configured nothing at all, so fix this first." >&2
        fi
    done

    # (b) No remote server declared anywhere in the project layers.
    local any_remote=false
    for f in "${layers[@]}"; do _mcp_declares_remote "$f" && any_remote=true; done
    if [[ "$any_remote" != "true" ]]; then
        _mcp_print_config_example "$server_name" "$global_dir" "$([[ -z "$project_path" ]] && echo global-only)" >&2
        return 0
    fi

    # (c) A remote server IS declared. If no clientId is set and the server offers no dynamic
    # registration, authentication cannot succeed and nothing in the flow will say why.
    local has_cid=false
    for f in "${layers[@]}"; do _mcp_declares_client_id "$f" && has_cid=true; done
    [[ "$has_cid" == "true" ]] && return 0

    local url; url=$(_mcp_first_remote_url "${layers[@]}") || return 0
    [[ -n "$url" ]] || return 0
    if _mcp_as_lacks_dcr "$url"; then   # 0 = no registration_endpoint advertised
        local url_origin; url_origin="$(printf '%s' "$url" | grep -oE '^https?://[^/]+')"
        print_warning "$(nyia_show_config_text "$url_origin") offers no dynamic client registration," >&2
        print_warning "  and your config sets no clientId — so this authentication cannot succeed yet." >&2
        print_warning "  Ask whoever operates that server for an OAuth client ID (and a client secret" >&2
        print_warning "  only if they say the client is confidential), and ask them to register this" >&2
        if [[ -z "$project_path" ]]; then
            print_warning "  redirect URI: http://127.0.0.1:<port>/callback (OpenCode V2 picks a random port each run)" >&2
        else
            print_warning "  redirect URI: $MCP_OAUTH_CALLBACK_URI" >&2
        fi
        print_warning "  Then add it under the server's \"oauth\" key. Continuing anyway." >&2
    fi
    return 0
}

# Plan 382 R3: OpenCode prints the URL only when it needs a login. With stored credentials it asks
# "Re-authenticate?" or refreshes silently, and a user expecting a URL reads that as broken.
# The launcher never reads the token store (V1: mcp-auth.json; V2: the database opencode.db) to tell which
# case applies.
nyia_mcp_auth_print_reauth_hint() {
    local name="${1:-<name>}" launcher="nyia-${2:-opencode}"
    print_status "OpenCode prints an authorization URL when the server needs a login — open it in your own browser." >&2
    print_status "  If it prints none, the server already has credentials: answer Yes to Re-authenticate, or run" >&2
    print_status "  'opencode mcp logout $name' in $launcher --shell, then retry." >&2
    return 0
}

# Measured on V2 2.6.5: servers live under the top-level key "mcp", either as "mcp.servers.<name>" (what
# `opencode mcp add` writes) or as the flat v1 form "mcp.<name>"; both load.
# 0 = the file defines <name>, 1 = it does not, 2 = cannot tell (no python3, or it does not parse).
# .jsonc: comments are stripped first (outside strings), trailing commas are not handled (-> 2).
_mcp_layer_defines_name() {
    local f="$1" name="$2"
    command -v python3 >/dev/null 2>&1 || return 2
    python3 -I - "$f" "$name" <<'PY'
import json, re, sys
f, name = sys.argv[1], sys.argv[2]
try:
    text = open(f, encoding="utf-8").read()
    if f.endswith(".jsonc"):
        text = re.sub(r'"(?:\\.|[^"\\])*"|//[^\n]*|/\*.*?\*/',
                      lambda m: m.group(0) if m.group(0).startswith('"') else "", text, flags=re.S)
    mcp = json.loads(text).get("mcp", {})
except Exception:
    sys.exit(2)
if not isinstance(mcp, dict):
    sys.exit(1)
servers = mcp.get("servers")
found = name in mcp or (isinstance(servers, dict) and name in servers)
sys.exit(0 if found else 1)
PY
}

# 0 = some file of the list defines the name.
_mcp_any_layer_defines_name() {
    local name="$1" f rc; shift
    for f in "$@"; do
        rc=0; _mcp_layer_defines_name "$f" "$name" || rc=$?
        [[ $rc -eq 0 ]] && return 0
    done
    return 1
}

# Plan 488 R1 (b): the V2 auth run loads the GLOBAL OpenCode config only. A name that only a project
# file defines would fail inside the box with a generic message; refuse it here, before the launch,
# with the line to add to the global file. The safety does not depend on this check (the run has no
# project mount); it only tells the user why. No name = nothing to check (OpenCode offers a picker).
# <global_dir> is the directory the box reads the global config from (nyia_mcp_auth_global_dir).
# nyia_mcp_auth_scope_preflight <project_path> <name> <global_dir>; 1 = refuse
nyia_mcp_auth_scope_preflight() {
    local project_path="$1" name="${2:-}" global_dir="${3:-}"
    [[ -n "$name" ]] || return 0
    local -a global_layers=() project_layers=()
    local f
    while IFS= read -r f; do [[ -n "$f" ]] && global_layers+=("$f"); done < <(_mcp_config_layers "" "$global_dir")
    _mcp_any_layer_defines_name "$name" ${global_layers[@]+"${global_layers[@]}"} && return 0
    while IFS= read -r f; do [[ -n "$f" ]] && project_layers+=("$f"); done < <(_mcp_config_layers "$project_path" "")
    _mcp_any_layer_defines_name "$name" ${project_layers[@]+"${project_layers[@]}"} || return 0
    print_error "--mcp-auth: the server '$name' is defined only in this project's OpenCode config." >&2
    print_error "  The authentication run reads your global config only, so it would not find it." >&2
    print_error "  Add it to $global_dir/opencode.json, under \"mcp\" (edit that file on the host;" >&2
    print_error "  'nyia protected-config opencodev2' lists the config files that are read-only in sessions):" >&2
    print_error "    \"$name\": { \"type\": \"remote\", \"url\": \"https://...\" }" >&2
    return 1
}

# Where the host reads the global opencode.json the box will see: the protected store when the dir was
# prepared for this launch (the box binds the store read-only over the shared dir), else the dir itself.
nyia_mcp_auth_global_dir() {
    local root=""
    declare -f nyia_pc_source_root >/dev/null 2>&1 && root="$(nyia_pc_source_root "$1" "$2" opencode.json 2>/dev/null)"
    printf '%s' "${root:-$2}"
}

# Plan 488 R1: the OpenCode V2 auth run, called from the --mcp-auth launch site. No project mount, no
# project config layer, no project creds/env (run_debug_shell, "no-project"); the token store (V2: the
# database opencode.db under the V2 data directory, ~/.local/share/opencode/) is the per-project state under
# the Nyia home, which this function never reads.
nyia_mcp_auth_run_v2() {
    local image="$1" project_path="$2" data_dir="$3" global_dir="$4" cname="$5" cfg_name="$6" assistant="$7"
    local read_dir; read_dir="$(nyia_mcp_auth_global_dir "$assistant" "$global_dir")"
    if ! nyia_mcp_auth_name_is_valid "${MCP_AUTH_NAME:-}"; then return 1; fi
    print_status "Authenticating an OAuth MCP server..."
    nyia_mcp_auth_scope_preflight "$project_path" "${MCP_AUTH_NAME:-}" "$read_dir" || return 1
    nyia_mcp_auth_config_preflight "" "${MCP_AUTH_NAME:-}" "$read_dir"
    nyia_mcp_auth_print_reauth_hint "${MCP_AUTH_NAME:-}" "$assistant"
    run_debug_shell "$image" "$project_path" "$data_dir" "$global_dir" "$cname" "$cfg_name" "$assistant" \
        "$(nyia_mcp_auth_v2_command "${MCP_AUTH_NAME:-}")" no-project
}

# The example MUST be a complete document. OpenCode's own hint prints a bare "mcp": {...} fragment,
# and pasting that literally is what produced an invalid config in the first place (Plan 358,
# D-20261004-UPSTREAM-HINT). `opencode mcp add --url` is offered first because it writes valid JSON
# and avoids hand-authoring altogether.
_mcp_print_config_example() {
    local name="${1:-my-server}" global_dir="${2:-}" scope="${3:-}"
    if [[ "$scope" == "global-only" ]]; then
        # The V2 auth run reads the global file only; writing it by hand is the sure way.
        print_warning "No remote MCP server is declared in your global OpenCode config ($global_dir/opencode.json)."
        print_warning "  This run reads that file only, never the project's. Edit it on the host ('nyia protected-config opencodev2'"
        print_warning "  lists the files that are read-only in sessions). Write it as a COMPLETE document:"
        _mcp_print_config_example_json "$name"
        return 0
    fi
    if [[ -n "$global_dir" ]]; then
        print_warning "No remote MCP server is declared in this project's OpenCode config or in your global one"
        print_warning "  ($global_dir/opencode.json)."
    else
        print_warning "No remote MCP server is declared in this project's OpenCode config."
    fi
    print_warning "  Easiest fix, inside the box — it writes valid JSON for you:"
    print_warning "    opencode mcp add --url https://example.com/mcp $name"
    print_warning "  Or write ./opencode.json as a COMPLETE document (not just the \"mcp\" fragment):"
    _mcp_print_config_example_json "$name"
}

# The complete example document, then the URL advice (shared by the project and the global-only texts).
_mcp_print_config_example_json() {
    local name="$1"
    print_warning '    {'
    print_warning '      "$schema": "https://opencode.ai/config.json",'
    print_warning '      "mcp": {'
    print_warning "        \"$name\": {"
    print_warning '          "type": "remote",'
    print_warning '          "url": "https://example.com/mcp",'
    print_warning '          "enabled": true'
    print_warning '        }'
    print_warning '      }'
    print_warning '    }'
    print_warning "  Check the URL first: a GET returning 405 with 'Allow: POST' is the MCP endpoint;"
    print_warning "  404 means the path is wrong. Some servers mount it at the origin, not at /mcp."
    return 0
}

# Plan 274: normalize a stale Claude AUTH_METHOD=device_code to the supported
# token_setup login mode. Older auto-generated claude.conf files (created when
# the example still defaulted to device_code) would otherwise append an
# unsupported `--device-code` flag to `claude /quit` and fail before reauth.
# Echoes the effective auth method; prints a one-time migration hint on stderr.
normalize_claude_auth_method() {
    local provider="$1"
    local auth_method="$2"

    if [[ "$provider" == "claude" && "$auth_method" == "device_code" ]]; then
        print_warning "⚠️  Claude config uses obsolete AUTH_METHOD=\"device_code\"; using the supported login flow instead." >&2
        print_info "   Update your claude.conf: set AUTH_METHOD=\"token_setup\" to silence this warning." >&2
        echo "token_setup"
        return 0
    fi

    echo "$auth_method"
}

# Plan 274: back up live Claude credential files before a forced reauth so a
# stale `.credentials.json` (e.g. one causing repeated 401s) can no longer be
# reported as "already authenticated". The contract:
# a 0700 timestamped backup dir, atomic move of known auth files, rollback on
# failure, and restore guidance. Never prints credential contents.
prepare_claude_force_login_backup() {
    local cfg_dir="$1"
    local -a known_auth_files=(".credentials.json")
    local has_auth_files=false
    local auth_file

    for auth_file in "${known_auth_files[@]}"; do
        if [[ -e "$cfg_dir/$auth_file" ]]; then
            has_auth_files=true
            break
        fi
    done

    if [[ "$has_auth_files" != "true" ]]; then
        print_verbose "No Claude auth files to move for force login"
        return 0
    fi

    local timestamp="${NYIA_CLAUDE_FORCE_BACKUP_TIMESTAMP:-$(date -u +%Y%m%dT%H%M%SZ)}"
    local backup_dir="$cfg_dir/force-login-backup-$timestamp"

    if [[ -e "$backup_dir" ]]; then
        print_error "Claude force-login backup already exists: $backup_dir"
        print_info "Choose a different backup timestamp or move the existing backup before retrying."
        return 1
    fi

    if ! mkdir -m 700 "$backup_dir"; then
        print_error "Failed to create Claude force-login backup directory: $backup_dir"
        return 1
    fi

    local -a moved_files=()
    for auth_file in "${known_auth_files[@]}"; do
        if [[ -e "$cfg_dir/$auth_file" ]]; then
            if mv "$cfg_dir/$auth_file" "$backup_dir/$auth_file"; then
                moved_files+=("$auth_file")
            else
                print_error "Failed to move Claude auth file for backup: $auth_file"
                local moved_file
                for moved_file in "${moved_files[@]}"; do
                    mv "$backup_dir/$moved_file" "$cfg_dir/$moved_file" 2>/dev/null || true
                done
                rmdir "$backup_dir" 2>/dev/null || true
                return 1
            fi
        fi
    done

    print_info "Moved stale Claude credentials to: $backup_dir"
    print_info "Restore with:"
    print_info "  mv \"$backup_dir\"/* \"$cfg_dir\"/"
    return 0
}

# Print appropriate message when credentials are missing
# Arguments:
#   $1 - assistant_cli (e.g., "claude", "codex")
#   $2 - context: "login" or "run" (default: "run")
print_credential_failure_message() {
    local assistant_cli="$1"
    local context="${2:-run}"

    # Capitalize first letter for display
    local display_name="${assistant_cli^}"

    if [[ "$context" == "login" ]]; then
        # User is already in login mode - guide them through the process
        print_info ""
        print_info "Starting $display_name authentication..."
        print_info "A browser window will open for you to log in."
    else
        # User tried to run without credentials - tell them to login first
        print_error "$display_name is not authenticated"
        print_info ""
        print_info "To authenticate, run:"
        print_info "  nyia-$assistant_cli --login"
    fi
}

generate_container_name() {
    local assistant_name="$1"
    local project_path="$2"
    # LC_ALL=C: under a French locale `a-z` also holds accented letters, and Docker refuses such a name (Plan 509 R7).
    # The process id: two launches of one project in the same second (R10). 60 characters: the longest name stays valid.
    local project_basename; project_basename="$(basename "$project_path" | LC_ALL=C sed 's/[^a-zA-Z0-9._-]/-/g' | LC_ALL=C tr '[:upper:]' '[:lower:]')" || true
    echo "nyiakeeper-${assistant_name}-${project_basename:0:60}-$(date +%s)-$$"
}

# === CONTAINER LABELS (Plan 421 R2) ===
# Every `docker run` Nyia starts carries these labels; `nyia ps` lists by org.nyia.owner, `nyia
# restart` selects by owner + role. The assistant names a label may carry (a fixed list).
NYIA_KNOWN_ASSISTANTS="claude codex opencode opencodev2 vibe"
nyia_known_assistant() { [[ "${1:-}" =~ ^[a-z][a-z0-9-]{0,39}$ && " $NYIA_KNOWN_ASSISTANTS " == *" $1 "* ]]; }

# nyia_container_label_args <role> [assistant] [project] [reviewer] — sets the array NYIA_LABEL_ARGS
# to the `--label k=v` words of one start (each value is ONE word: a path with spaces stays one
# argument). owner is always set; role is a constant of each start site. An empty value is not set;
# a value that fails validation is left out (one verbose line) and the launch goes on.
# project is stored as its physical path.
nyia_container_label_args() {
    local -x LC_ALL=C
    local role="${1:-}" assistant="${2:-}" project="${3:-}" reviewer="${4:-}" phys=""
    NYIA_LABEL_ARGS=(--label org.nyia.owner=nyia-keeper)
    case "$role" in
        session|shell|login|reviewer|screen-plan|screen-review|sentinel-watch|sentinel-gate|helper) NYIA_LABEL_ARGS+=(--label "org.nyia.role=$role") ;;
        *) _nyia_label_skip role ;;
    esac
    if [[ -n "$assistant" ]]; then
        if nyia_known_assistant "$assistant"; then NYIA_LABEL_ARGS+=(--label "org.nyia.assistant=$assistant"); else _nyia_label_skip assistant; fi
    fi
    if [[ -n "$project" ]]; then
        phys="$(cd -P -- "$project" 2>/dev/null && pwd -P)" || phys=""
        if [[ "$phys" == /* && ! "$phys" =~ [[:cntrl:]] && ${#phys} -le 4096 ]]; then
            NYIA_LABEL_ARGS+=(--label "org.nyia.project=$phys")
        else
            _nyia_label_skip project
        fi
    fi
    if [[ -n "$reviewer" ]]; then
        if nyia_known_assistant "$reviewer"; then NYIA_LABEL_ARGS+=(--label "org.nyia.reviewer=$reviewer"); else _nyia_label_skip reviewer; fi
    fi
    return 0
}
_nyia_label_skip() { declare -F print_verbose >/dev/null 2>&1 && print_verbose "container label org.nyia.$1 left out: invalid value"; return 0; }

# _gh_private_shallow_dir <repo> [avoid_dir]... — nyia_git_shallow_dir (the host-private run
# dir), loading the safe-path library first (dev tree, then the installed layout).
_gh_private_shallow_dir() {
    if ! declare -f nyia_git_shallow_dir >/dev/null 2>&1; then
        local _xcu="$script_dir/../lib/exclusions-cache-utils.sh"
        [[ -f "$_xcu" ]] || _xcu="$script_dir/../lib/nyiakeeper/exclusions-cache-utils.sh"
        # shellcheck source=/dev/null  # dev tree or installed copy, chosen at run time
        source "$_xcu" 2>/dev/null || true
    fi
    if ! declare -f nyia_git_shallow_dir >/dev/null 2>&1 || ! nyia_git_shallow_dir "$@"; then
        print_error "git history cutoff: no host-private dir for the protected .git. FAIL-CLOSED."
        return 1
    fi
}

# isolate_node_modules_tmpfs <container_path> — node flavor only: a container-only tmpfs
# over <container_path>/node_modules (prevents cross-platform native binary conflicts,
# linux/amd64 vs host arch; mode 1777 lets the node user, uid 1000, write). Any mount
# already at that destination is dropped first: a `node_modules/` exclusion puts a dir
# stub there, and Docker refuses two mounts at one path. The tmpfs hides the host dir
# just as well.
isolate_node_modules_tmpfs() {
    [[ "${FLAVOR:-}" == "node" ]] || return 0
    _volume_args_drop_destination "$1/node_modules"
    VOLUME_ARGS+=("--mount" "type=tmpfs,destination=$1/node_modules,tmpfs-mode=1777")
    print_verbose "Isolating node_modules with tmpfs mount (flavor: ${FLAVOR})"
}

# _nyia_cutoff_tag_sha <repo> <cutoff> — REPLY = "" for a date, else the commit the tag names, resolved
# ONCE per launch (Plan 388 R2a: the approval, the W entry and the shallow all use this sha; the
# settings gate may have resolved it already). 1 = the tag names no commit (refuse: fail closed).
_nyia_cutoff_tag_sha() {
    REPLY=""
    [[ "$2" =~ ^[0-9]{4}-[0-9]{2}-[0-9]{2}$ ]] && return 0
    declare -f nyia_pt_tag_sha >/dev/null 2>&1 || _nyia_load_project_trust || return 1
    if nyia_pt_tag_sha "$1" "$2" >/dev/null && [[ -n "${_NYIA_PT_TAGSHA["$1|$2"]:-}" ]]; then
        REPLY="${_NYIA_PT_TAGSHA["$1|$2"]}"; return 0
    fi
    print_error "git history cutoff: '$(nyia_show_config_text "$2")' names no commit in $1. Refusing to launch (FAIL-CLOSED)."
    return 1
}

# _nyia_cutoff_trust_gate <repo> <effective cutoff> — Plan 450 R9: removing or weakening a cutoff the host
# had at its last launch is widening; the launch asks before any mount (lib/project-trust.sh). 1 = refuse.
_nyia_cutoff_trust_gate() {
    if ! declare -f nyia_pt_gate_cutoff >/dev/null 2>&1 && ! _nyia_load_project_trust; then
        print_error "git history cutoff: the project-trust library could not be loaded; refusing to launch (FAIL-CLOSED)."
        return 1
    fi
    nyia_pt_gate_cutoff "$1" "$2"
}

# _nyia_cutoff_lock <shallow_dir> — Plan 450 R1: the per-shallow launch lock (released after docker run).
_nyia_cutoff_lock() {
    declare -f nyia_gh_lock_acquire >/dev/null 2>&1 || return 0
    nyia_gh_lock_acquire "$1" && return 0
    print_error "git history cutoff: another launch or rebuild holds this project's protected session. Try again in a moment."
    return 1
}

# _nyia_cutoff_unlock — release the launch lock on an error return between the acquire and `docker run`
# (idempotent; the success path releases after docker run). Always 0, so it never changes a return code.
_nyia_cutoff_unlock() {
    declare -F nyia_gh_lock_release >/dev/null 2>&1 && nyia_gh_lock_release
    return 0
}

# _nyia_cutoff_nested_refuse <root> <repo> <repo>... — Plan 450 R2 (Q4 = B): a repo with a cutoff that lies
# inside another mounted dir (the root, or another member) is reachable there with its REAL .git, so the
# launch is refused. Compared on resolved paths: a link cannot hide it. 1 = refuse.
_nyia_cutoff_nested_refuse() {
    local repo="$1" p o op
    shift
    p="$(nyia_physical_path "$repo")" || p=""
    for o in "$@"; do
        [[ "$o" != "$repo" ]] || continue
        op="$(nyia_physical_path "$o")" || op=""
        if [[ -z "$p" || -z "$op" ]]; then
            print_error "git history cutoff: cannot resolve the real path of $(nyia_show_config_text "$repo") or $(nyia_show_config_text "$o"). Refusing to launch (FAIL-CLOSED)."
            return 1
        fi
        [[ "$p" == "$op/"* ]] || continue
        print_error "git history cutoff: $(nyia_show_config_text "$repo") has a cutoff but lies inside $(nyia_show_config_text "$o"), which is mounted too: the box would see its real .git (full history) there."
        print_error "Refusing to launch. Move $(nyia_show_config_text "$repo") out of $(nyia_show_config_text "$o"), or remove its cutoff."
        return 1
    done
}

# _nyia_cutoff_no_library <file> — Plan 510 R8: a cutoff is set and the code that applies it is not there.
_nyia_cutoff_no_library() {
    print_error "git history cutoff: a cutoff is set, but lib/$1 is missing or could not be loaded. Refusing to launch (FAIL-CLOSED). Reinstall Nyia Keeper."
}

# _nyia_cutoff_written <dir>... — without the config reader: 0 when the global config file or one of these
# projects' writes a cutoff (or cannot be read).
_nyia_cutoff_written() {
    local f rc
    for f in "${NYIA_CONFIG_HOME:-$HOME/.config/nyiakeeper/config}/nyia.conf" "${@/%//.nyiakeeper/nyia.conf}"; do
        [[ -f "$f" ]] || continue
        rc=0
        grep -qiE "^[[:space:]]*(export[[:space:]]+)?(nyia_)?git_history_cutoff[[:space:]]*=[[:space:]]*[\"']?[^\"'[:space:]]" "$f" 2>/dev/null || rc=$?
        [[ "$rc" -eq 1 ]] || return 0
    done
    return 1
}

# _nyia_cutoff_warn_inner_repos <dir with a cutoff> <declared dir>... — Plan 510 R8a: a repository inside it
# that is not declared keeps its whole history in the box; say so, one line each. A warning only. The walk
# has the exclusion scan's depth limit and, unless that scan is deep, skips its dependency folders.
_nyia_cutoff_warn_inner_repos() {
    local base="$1" max="${EXCLUSION_MAX_DEPTH:-${EXCLUSION_DEFAULT_MAX_DEPTH:-12}}" found dir d rc="" mode=""
    shift
    local -a skip=() declared=()
    if declare -f exclusion_scan_mode >/dev/null 2>&1; then exclusion_scan_mode; mode="$REPLY"; fi
    [[ "$mode" == deep || -z "${_SCAN_PRUNE_EXPR[*]-}" ]] || skip=(-o \( \( -false "${_SCAN_PRUNE_EXPR[@]}" \))
    for d in "$base" "$@"; do declared+=("$(nyia_physical_path "$d")"); done
    while IFS= read -r -d '' found; do
        if [[ "$found" == rc=* ]]; then rc="${found#rc=}"; continue; fi
        [[ "$found" != "$base/.git" ]] || continue
        dir="$(nyia_physical_path "${found%/.git}")" || dir="${found%/.git}"
        for d in "${declared[@]}"; do [[ "$dir" != "$d" ]] || continue 2; done
        print_warning "git history cutoff: $(nyia_show_config_text "${found%/.git}") is a repository that is not a declared member: its full history is visible to the assistant."
    done < <(find "$base" -mindepth 1 -maxdepth "$max" \( -name .git -prune -print0 \) ${skip[@]+"${skip[@]}"} 2>/dev/null
             printf 'rc=%s\0' "$?")
    [[ "$rc" == 0 ]] || print_warning "git history cutoff: part of $(nyia_show_config_text "$base") could not be searched for other repositories; one there would show its full history."
}

# apply_git_history_cutoff_mount <project_path> <container_path> <assistant_cli>
# When the git_history_cutoff config key is set, build a protected shallow `.git`
# and append the over-mount to the global VOLUME_ARGS so the container sees only
# post-cutoff history. FAIL-CLOSED: if the cutoff is set but the shallow cannot be
# built/verified, return non-zero so the caller refuses to launch (never falls back
# to the full `.git`). No cutoff configured => no-op, returns 0. (Plan 278a)
apply_git_history_cutoff_mount() {
    local project_path="$1"
    local container_path="$2"
    local assistant_cli="$3"
    NYIA_PRIVATE_MOUNT_SOURCES=()   # global: read by nyia_check_private_mount_sources

    # Source the libs on demand (dev source tree → installed layout), same probing
    # pattern used for command-policy elsewhere in this file.
    local _gh_dev="$script_dir/../lib/git-history-cutoff.sh"
    local _gh_inst="$HOME/.local/lib/nyiakeeper/git-history-cutoff.sh"
    local _gh_lib=""
    [[ -f "$_gh_dev" ]] && _gh_lib="$_gh_dev"
    [[ -z "$_gh_lib" && -f "$_gh_inst" ]] && _gh_lib="$_gh_inst"
    # A missing lib stops the launch below, where a cutoff turns out to be set (Plan 510 R8).
    # shellcheck disable=SC1090
    [[ -z "$_gh_lib" ]] || source "$_gh_lib"

    # read_effective_config_value lives in command-policy.sh; source it if needed.
    if ! declare -f resolve_config_value_raw >/dev/null 2>&1; then
        local _pol_dev="$script_dir/../lib/command-policy.sh"
        local _pol_inst="$HOME/.local/lib/nyiakeeper/command-policy.sh"
        [[ -f "$_pol_dev" ]] && source "$_pol_dev"
        [[ ! -f "$_pol_dev" && -f "$_pol_inst" ]] && source "$_pol_inst"
    fi
    if ! declare -f resolve_config_value_raw >/dev/null 2>&1; then
        local -a _gh_dirs=("$project_path")
        if [[ "${WORKSPACE_MODE:-}" == "true" ]] && declare -f parse_workspace_repos >/dev/null 2>&1; then
            mapfile -t -O 1 _gh_dirs < <(parse_workspace_repos "$project_path")
        fi
        _nyia_cutoff_written "${_gh_dirs[@]}" || return 0
        _nyia_cutoff_no_library command-policy.sh
        return 1
    fi

    # Workspace mode: each member repo has its own cutoff — handle per repo (Plan 278c).
    # Plan 376: a launch decided in the gate; only a caller outside a launch asks the conf.
    if [[ "${WORKSPACE_MODE:-}" == "true" ]] || { [[ -z "${WORKSPACE_MODE:-}" ]] && nyia_workspace_trusted "$project_path"; }; then
        apply_git_history_cutoff_mounts_workspace "$project_path" "$container_path" "$assistant_cli"
        return $?
    fi

    local cutoff cutoff_sha
    # Plan 450 R9: the effective cutoff is resolved ONCE; this value is compared with the host's record,
    # then used for the build, the reuse and the mount, so a config change after the check has no effect.
    cutoff=$(resolve_config_value_raw "NYIA_GIT_HISTORY_CUTOFF" "$assistant_cli" "$project_path")
    _nyia_cutoff_trust_gate "$project_path" "$cutoff" || return $?
    [[ -z "$cutoff" ]] && return 0  # feature off — full history (today's behavior)
    declare -f prepare_git_history_cutoff_mount >/dev/null 2>&1 \
        || { _nyia_cutoff_no_library git-history-cutoff.sh; return 1; }
    _nyia_cutoff_tag_sha "$project_path" "$cutoff" || return 1
    cutoff_sha="$REPLY"

    # Plan 373 R3-MF1: the shallow is a bind source, and Docker follows a linked one; so it
    # lives in the host-private run dir, never in a dir a container can rename.
    local shallow_dir
    shallow_dir="$(_gh_private_shallow_dir "$project_path")" || return 1
    _nyia_cutoff_lock "$shallow_dir" || return 1
    local spec
    if ! spec=$(prepare_git_history_cutoff_mount "$project_path" "$container_path" "$cutoff" "$shallow_dir" "$cutoff_sha"); then
        print_error "git history cutoff: could not build protected shallow .git for cutoff '$cutoff'."
        print_error "Refusing to launch (would otherwise expose pre-cutoff history). FAIL-CLOSED."
        return 1
    fi
    if [[ -n "$spec" ]]; then
        nyia_git_bind_shallow "$spec" || return 1
        NYIA_PRIVATE_MOUNT_SOURCES+=("${spec%%:*}")   # re-checked right before docker run
        # Signal the container that a cutoff is expected. The entrypoint asserts the
        # mounted .git is actually shallow before running the assistant (defense in
        # depth — if the over-mount ever silently fails, the container refuses to run
        # with full history). docker_env_args is the caller's local array (dynamic
        # scope); both launch paths name it identically.
        docker_env_args+=(-e NYIA_GIT_HISTORY_CUTOFF_ACTIVE="true")
        print_verbose "git history cutoff active (cutoff: $cutoff) — protected .git over-mounted"
    fi
    _nyia_cutoff_warn_inner_repos "$project_path"
    return 0
}

# apply_git_history_cutoff_mounts_workspace <workspace_root> <container_path> <assistant_cli>
# Per-repo cutoff over-mounts for a workspace (Plan 278c). The ROOT mounts at
# <container_path>/.git; each git member at nyia_workspace_member_cpath's path + /.git. FAIL-CLOSED per repo: if any protected repo's
# shallow can't be built, the launch is refused (that repo cannot be mounted safely).
# Only the root sets the entrypoint backstop env (it asserts the root's .git only).
apply_git_history_cutoff_mounts_workspace() {
    local root="$1"
    local container_path="$2"
    local assistant_cli="$3"

    # workspace_git_repos lives in git-history-reconcile.sh; parse_* in workspace.sh.
    if ! declare -f workspace_git_repos >/dev/null 2>&1; then
        local _rc_dev="$script_dir/../lib/git-history-reconcile.sh"
        local _rc_inst="$HOME/.local/lib/nyiakeeper/git-history-reconcile.sh"
        [[ -f "$_rc_dev" ]] && source "$_rc_dev"
        [[ ! -f "$_rc_dev" && -f "$_rc_inst" ]] && source "$_rc_inst"
    fi
    if ! declare -f workspace_git_repos >/dev/null 2>&1; then
        # The repos cannot be listed: any cutoff of the root or a member stops the launch (Plan 510 R8).
        local -a _gh_dirs=("$root")
        ! declare -f parse_workspace_repos >/dev/null 2>&1 || mapfile -t -O 1 _gh_dirs < <(parse_workspace_repos "$root")
        local _gh_dir _gh_scope
        for _gh_dir in "${_gh_dirs[@]}"; do
            _gh_scope="$_gh_dir"
            [[ "${NYIA_WS_CONSOLIDATED:-}" != true ]] || _gh_scope="$root"
            [[ -z "$(resolve_config_value_raw "NYIA_GIT_HISTORY_CUTOFF" "$assistant_cli" "$_gh_scope")" ]] && continue
            _nyia_cutoff_no_library git-history-reconcile.sh
            return 1
        done
        return 0
    fi

    # The run dir must avoid EVERY repo of the workspace (each is mounted; R3-MF1).
    local repo wmode
    local -a ws_repos=()
    local -A ws_mode_of=()
    while IFS=$'\t' read -r repo wmode; do
        [[ -n "$repo" ]] || continue
        ws_repos+=("$repo"); ws_mode_of["$repo"]="$wmode"
    done < <(workspace_git_repos "$root")
    # R2: the nested check compares against EVERY mounted dir (the same list the mount builder uses), not
    # only the git repos: a cutoff member inside a plain-folder member shows its real .git there.
    local -a all_mounted=("$root") _ws_all=()
    if declare -f parse_workspace_repos >/dev/null 2>&1; then
        mapfile -t _ws_all < <(parse_workspace_repos "$root")
    fi
    local _wm
    for _wm in ${_ws_all[@]+"${_ws_all[@]}"} ${ws_repos[@]+"${ws_repos[@]}"}; do
        [[ -n "$_wm" ]] && all_mounted+=("$_wm")
    done
    local -a protected=()
    for repo in ${ws_repos[@]+"${ws_repos[@]}"}; do
        local cutoff
        # Plan 391 R13: a consolidated member has no config of its own; the root's setting applies.
        local cutoff_scope="$repo"
        [[ "${NYIA_WS_CONSOLIDATED:-}" != true ]] || cutoff_scope="$root"
        # Plan 388 review SF2: a member's own nyia.conf is gated HERE, in this shell (the root's was gated by
        # the launch): its tag is resolved once and the resolver below and _nyia_cutoff_tag_sha reuse it.
        if [[ "$cutoff_scope" != "$root" ]]; then
            { declare -f nyia_pt_gate_member_settings >/dev/null 2>&1 || _nyia_load_project_trust; } \
                && nyia_pt_gate_member_settings "$repo" || return 1
        fi
        cutoff=$(resolve_config_value_raw "NYIA_GIT_HISTORY_CUTOFF" "$assistant_cli" "$cutoff_scope")   # once (R9)
        _nyia_cutoff_trust_gate "$repo" "$cutoff" || return $?
        [[ -z "$cutoff" ]] && continue  # this repo is unprotected — full .git (intended)
        _nyia_cutoff_nested_refuse "$repo" ${all_mounted[@]+"${all_mounted[@]}"} || return 1
        protected+=("$repo")
        # Plan 450 R12: an ro member shows no .git at all (the mount builder masks it), so it has no shallow.
        [[ "${ws_mode_of[$repo]:-rw}" != ro ]] || continue
        declare -f prepare_git_history_cutoff_mount >/dev/null 2>&1 \
            || { _nyia_cutoff_no_library git-history-cutoff.sh; return 1; }
        _nyia_cutoff_tag_sha "$repo" "$cutoff" || return 1
        local cutoff_sha="$REPLY"

        # Container path for this repo: root at base; members at the one member path.
        local repo_container="$container_path"
        [[ "$repo" == "$root" ]] || repo_container="$(nyia_workspace_member_cpath "$repo")"

        local shallow_dir
        shallow_dir="$(_gh_private_shallow_dir "$repo" "$root" "${ws_repos[@]}")" || return 1
        _nyia_cutoff_lock "$shallow_dir" || return 1
        local spec
        if ! spec=$(prepare_git_history_cutoff_mount "$repo" "$repo_container" "$cutoff" "$shallow_dir" "$cutoff_sha"); then
            print_error "git history cutoff: could not build protected shallow .git for repo '$repo' (cutoff '$cutoff')."
            print_error "Refusing to launch the workspace (would expose pre-cutoff history). FAIL-CLOSED."
            return 1
        fi
        if [[ -n "$spec" ]]; then
            nyia_git_bind_shallow "$spec" || return 1
            NYIA_PRIVATE_MOUNT_SOURCES+=("${spec%%:*}")   # re-checked right before docker run
            print_verbose "git history cutoff active for $repo (cutoff: $cutoff)"
            # The entrypoint backstop only validates the root .git; set it for root only.
            [[ "$repo" == "$root" ]] && docker_env_args+=(-e NYIA_GIT_HISTORY_CUTOFF_ACTIVE="true")
        fi
    done
    for repo in ${protected[@]+"${protected[@]}"}; do
        _nyia_cutoff_warn_inner_repos "$repo" "${all_mounted[@]}"
    done
    return 0
}

# Run debug shell without git-entrypoint
# nyia_pc_launch_prepare <assistant> <auth dir> <nyia home> — Plan 389: the protected copy of the executing
# config (migration on the first launch, OWNER-4), then the shipped personas the image used to install into
# the shared dir, which is now read-only there (R2d). The store path is derived from <nyia home> (the home
# the auth dir was resolved from), never by parsing the auth path. 1 = do not launch.
nyia_pc_launch_prepare() {
    mkdir -p -- "$2" 2>/dev/null
    NYIA_PC_HOME="${3:-}"
    nyia_pc_prepare "$1" "$2" || return 1
    nyia_pc_install_shipped_agents "$1" "$2" "$script_dir/../docker/shared/agents"
    return 0
}

# nyia_shared_config_aliases <assistant> <session|shell|login> — every destination the shared
# per-assistant config dir is mounted at. ONE list (Plan 389 R2): the read-only binds of its executing
# paths are made at each of them, so none of them is a writable way around the others.
nyia_shared_config_aliases() {
    printf '%s\n' /nyia-global "/home/node/.$1" "/home/node/.config/$1"
    # codex: OpenAI CLI compatibility (session and --shell; login never had them)
    [[ "$1" == codex && "$2" != login ]] && printf '%s\n' /home/node/.openai /home/node/.config/openai
    # opencodev2 (Plan 448): the V2 binary is still named opencode and reads ~/.config/opencode
    [[ "$1" == opencodev2 ]] && printf '%s\n' /home/node/.config/opencode
    return 0
}

# nyia_shared_config_mount_args <assistant> <auth dir> <session|shell|login> [data dir] [project] — NYIA_CFG_MOUNT_ARGS:
# the dir rw at every alias, then the protected paths read-only at every alias (lib/protected-config.sh),
# then (session and shell) the project's own state over it at every alias (Plan 418, lib/project-state.sh;
# vibe: /data/vibe from the project folder, its destination prepared in [data dir]).
# 1 = do not launch (the protected config or the project state could not be prepared).
nyia_shared_config_mount_args() {
    local al src
    local -a aliases=()
    NYIA_CFG_MOUNT_ARGS=()
    [[ -e "$2" || -L "$2" ]] || mkdir -p -- "$2" 2>/dev/null
    while IFS= read -r al; do aliases+=("$al"); NYIA_CFG_MOUNT_ARGS+=(-v "$2:$al:rw"); done < <(nyia_shared_config_aliases "$1" "$3")
    nyia_pc_mount_args "$1" "$2" "${aliases[@]}" || return 1
    NYIA_CFG_MOUNT_ARGS+=(${NYIA_PC_ARGS[@]+"${NYIA_PC_ARGS[@]}"})
    [[ "$3" == login ]] && return 0
    # Plan 418 R2b: a session never starts on the shared state. run_assistant prepared it (migration
    # first); a direct caller with its project prepares here; otherwise refuse (fail closed).
    if [[ -n "${5:-}" && "${NYIA_PS_PREPARED:-}" != "$1|${2%/}|$5" ]]; then
        nyia_ps_prepare "$1" "$2" "${NYIA_PC_HOME:-$(_nyia_pc_default_home)}" "$5" || return 1
    fi
    if [[ "${NYIA_PS_PREPARED:-}" != "$1|${2%/}|"* ]]; then
        echo "Nyia Keeper: refusing to launch: the per-project state of $1 was not prepared" >&2
        return 1
    fi
    nyia_ps_mount_args "$1" "$2" "${aliases[@]}" || return 1
    NYIA_CFG_MOUNT_ARGS+=(${NYIA_PS_ARGS[@]+"${NYIA_PS_ARGS[@]}"})
    if src="$(nyia_ps_data_source "$1")"; then
        [[ -n "${4:-}" && -d "$4" && ! -L "$4" ]] || { echo "Nyia Keeper: refusing to launch: no project data dir for /data/vibe" >&2; return 1; }
        _NYIA_PC_H="${NYIA_PC_HOME:-}" _nyia_pc_fix_entry "$4" vibe d || return 1
        NYIA_CFG_MOUNT_ARGS+=(-v "$src:/data/vibe:rw")
    fi
    return 0
}

run_debug_shell() {
    local full_image_name="$1"
    local project_path="$2" 
    local project_data_dir="$3"
    local global_config_dir="$4"
    local container_name="$5"
    local config_dir_name="$6"
    local assistant_cli="$7"
    # Plan 358: when non-empty, run this command instead of an interactive shell. Reusing this
    # function rather than adding a fourth docker-run site keeps the mount set single-sourced — three
    # sites built mounts two different ways before Plan 353, and a fix applied to only some of them is
    # the classic partial-wiring failure.
    local shell_command="${8:-}"
    local -a shell_cmd_args=()
    [[ -n "$shell_command" ]] && shell_cmd_args=(-c "$shell_command")
    # Plan 488: "no-project" = the --mcp-auth run of OpenCode V2. No project mount, no project files, no
    # project-derived environment, a working directory outside any project. The per-project state
    # (token store) stays under the Nyia home, and the global config dir stays mounted.
    local no_project=false
    [[ "${9:-}" == "no-project" ]] && no_project=true
    nyia_assistant_hook_gate "$assistant_cli" "$global_config_dir" "$project_path" || return $?
    # Plan 388: the project settings gate (asks in a terminal; the answers hold for this launch).
    _NYIA_PT_ASK=1
    _nyia_load_project_trust && nyia_pt_gate_settings "$project_path" "$assistant_cli" || return $?
    # Plan 453 stage B: after the trust gate, only when stage A selected nothing.
    declare -f nyia_log_resolve_stage_b >/dev/null 2>&1 && nyia_log_resolve_stage_b "$project_path"

    print_verbose "Starting debug shell container $container_name"
    print_verbose "Image: $full_image_name"
    print_verbose "Bypassing git-entrypoint for direct shell access"

    # Secrets env-file cleanup — DEFINED EARLY so every bail-out below (egress refusal,
    # git-history cutoff, restrict-local) can call it; a no-op while env_file is empty
    # because [[ -f "" ]] is false. Plan 305: mirrors the Plan 292 hoist in
    # run_docker_container. Previously the def sat ~40 lines below its first call, and the
    # only reason no "command not found" surfaced was the `2>/dev/null || true` mask below.
    # Plan 409: the file's path lives in the launcher-level global _NYIA_ENV_FILE (never a local: a
    # set -e exit from inside this function runs the EXIT trap after the locals are gone), and the
    # chained EXIT/INT/TERM/HUP/QUIT wrappers are installed BEFORE the file exists.
    local env_file=""
    # Every explicit call (bail-outs, right after docker run) also restores the handlers that were there
    # before the launch (idempotent; the file is gone, so nothing is left for our wrappers to guard).
    cleanup_env_file() {
        nyia_env_file_cleanup || true
        declare -F nyia_ws_rwl_post_session >/dev/null 2>&1 && nyia_ws_rwl_post_session   # Plan 452 R6: a refused launch too
        declare -F nyia_cos_view_cleanup >/dev/null 2>&1 && nyia_cos_view_cleanup   # Plan 496: the chief-of-staff member copy
        nyia_env_traps_restore; return 0
    }
    nyia_env_traps_install

    # The debug shell overrides the entrypoint with bash, so the egress image's root-init
    # (which would drop privileges) never runs — an egress image here = a ROOT shell on
    # Docker Desktop. Refuse any egress-hardened image outright. (Plan 283 M4)
    if is_egress_image "$full_image_name"; then
        print_error "Debug shell cannot run an egress-hardened image (it would bypass the firewall + run as root)."
        cleanup_env_file
        return 1
    fi

    # Derive canonical container path for unique project identification (Plan 71)
    local container_path
    container_path=$(get_canonical_container_path "$project_path")
    print_verbose "Project mount: $project_path -> $container_path"
    # Plan 488: with no project mounted, the working directory is one that holds no project at all.
    [[ "$no_project" == "true" ]] && container_path="$(nyia_mcp_auth_workdir)"

    # Prepare environment variables
    local docker_env_args=()
    docker_env_args+=(-e NYIA_ASSISTANT_CLI="${assistant_cli}")
    docker_env_args+=(-e NYIA_PROVIDER="${assistant_cli}")
    [[ "$no_project" == "true" ]] || docker_env_args+=(-e NYIA_PROJECT_PATH="$container_path")

    # Terminal color support — pass host values with safe defaults
    docker_env_args+=(-e TERM="${TERM:-xterm-256color}")
    docker_env_args+=(-e COLORTERM="${COLORTERM:-truecolor}")

    # Plan 340: same NYIA_DEBUG forward as run_docker_container (only when on)
    if [[ "${NYIA_DEBUG:-false}" == "true" ]]; then
        docker_env_args+=(-e NYIA_DEBUG=true)
    fi
    nyia_forward_log_level   # Plan 460 R12

    # Pass workspace mode to container (for RAG disable, exclusions status)
    if [[ "$WORKSPACE_MODE" == "true" && "$no_project" != "true" ]]; then
        docker_env_args+=(-e NYIA_WORKSPACE_MODE="true")
        docker_env_args+=(-e NYIA_WORKSPACE_REPOS="$(printf '%s\n' "${WORKSPACE_REPOS[@]}")")
        docker_env_args+=(-e NYIA_WORKSPACE_MODES="$(printf '%s\n' "${WORKSPACE_REPO_MODES[@]}")")
        docker_env_args+=(-e NYIA_WORKSPACE_REPO_CPATHS="$(nyia_workspace_member_cpaths)")
        nyia_ws_consolidated_env_args
        docker_env_args+=(-e NYIA_WORKSPACE_ROOT_IS_GIT="${WORKSPACE_ROOT_IS_GIT:-false}")
    fi

    # Create environment file for Docker — fail-closed under set -e (Plan 305): a
    # `local env_file=$(…)` would MASK a create_docker_env_file failure (a local
    # assignment always returns 0). cleanup_env_file + trap are already defined at the
    # top of this function, so a bail-out here shreds any partial secrets temp.
    if ! nyia_env_file_alloc || ! nyia_env_file_fill "$project_path" "$assistant_cli" "$no_project"; then
        print_error "Failed to create secure environment file for debug shell"
        cleanup_env_file
        return 1
    fi
    env_file="$_NYIA_ENV_FILE"
    docker_env_args+=("--env-file" "$env_file")

    # Plan 488: the --mcp-auth run (no_project) has no project mount at all: no project files, no
    # git binds, no cutoff, no node_modules overlay.
    if [[ "$no_project" != "true" ]]; then
        # Get volume arguments (workspace mode or standard exclusions)
        if declare -f get_workspace_volume_args >/dev/null 2>&1; then
            # Plan 373: a refused scan (planted control-path symlink, unsafe root name) aborts the launch.
            if ! get_workspace_volume_args "$project_path" "$container_path"; then
                print_error "Refusing to launch: the project mounts could not be built safely (see above)"
                cleanup_env_file
                return 1
            fi
            if [[ "$WORKSPACE_MODE" == "true" ]]; then
                print_verbose "Using workspace mode volume mounting"
            else
                print_verbose "Using mount exclusions system"
            fi
            print_verbose "VOLUME_ARGS has ${#VOLUME_ARGS[@]} elements"
            if [[ "$VERBOSE" == "true" ]]; then
                for arg in "${VOLUME_ARGS[@]}"; do
                    print_verbose "  Volume arg: $arg"
                done
            fi
        elif declare -f create_volume_args >/dev/null 2>&1; then
            if ! create_volume_args "$project_path" "$container_path"; then
                print_error "Refusing to launch: the project mounts could not be built safely (see above)"
                cleanup_env_file
                return 1
            fi
            print_verbose "Using mount exclusions system (legacy path)"
            print_verbose "VOLUME_ARGS has ${#VOLUME_ARGS[@]} elements"
        else
            # Plan 373 R12: no exclusion lib = no protected mount. Never fall back to a bare
            # `-v project:rw` (every secret and control file would be mounted as is).
            print_error "Refusing to launch: the mount exclusion library is not loaded (lib/mount-exclusions.sh)"
            cleanup_env_file
            return 1
        fi

        # Plan 375 R4: .git, its config and hooks read-only in the box, wherever a mount shows them.
        if ! nyia_git_protect_mounts; then
            print_error "Refusing to launch: the .git mounts could not be built safely (see above)"
            cleanup_env_file
            return 1
        fi

        # Layer the protected shallow .git over the project's .git when a history
        # cutoff is configured (Plan 278a). FAIL-CLOSED: abort launch if it can't build.
        local _gh_rc=0
        apply_git_history_cutoff_mount "$project_path" "$container_path" "$assistant_cli" || _gh_rc=$?
        if (( _gh_rc != 0 )); then
            declare -F nyia_gh_lock_release >/dev/null 2>&1 && nyia_gh_lock_release   # Plan 450 R1
            cleanup_env_file
            return "$_gh_rc"
        fi

        # Isolate node_modules from host with tmpfs (node flavor; see the helper)
        isolate_node_modules_tmpfs "$container_path"
    else
        VOLUME_ARGS=()
    fi

    # Try to pull image if using registry.
    # Plan 346: when the ref is the immutable :v<version> tag we resolve cache-first and fall back to
    # the channel tag ONLY on a definitive absence (pruned pin, or an advisory flavor never built).
    # A moving channel tag keeps the unconditional pull so a promoted/rolled-back alias still reaches
    # users. An explicit --image / NYIA_IMAGE_TAG is never silently replaced (D-3470).
    if [[ "$full_image_name" == ghcr.io/* && "${_NYIA_EGRESS_ADOPTED:-0}" != "1" ]]; then
        if nyia_image_is_auto_pinned_ref "$full_image_name"; then
            local _img_rc=0
            resolve_or_fallback_nyia_image "$full_image_name" || _img_rc=$?
            if [[ "$_img_rc" -eq 10 ]]; then
                nyia_warn_image_fallback_once "$full_image_name" "$NYIA_RESOLVED_IMAGE"
                full_image_name="$NYIA_RESOLVED_IMAGE"
                print_status "Pulling image from registry: $full_image_name"
                docker pull "$full_image_name" 2>/dev/null || {
                    print_warning "Failed to pull $full_image_name - using local image if available"
                }
            elif [[ "$_img_rc" -ne 0 ]]; then
                print_warning "Could not fetch $full_image_name: ${NYIA_RESOLVE_ERROR:-(no detail)}"
                print_warning "Using the local image if one is available (not switching versions)."
            fi
        else
            print_status "Pulling image from registry: $full_image_name"
            docker pull "$full_image_name" 2>/dev/null || {
                print_warning "Failed to pull $full_image_name - using local image if available"
            }
        fi
    fi

    # The shared config dir at every alias, its executing paths read-only (Plan 389)
    if ! nyia_shared_config_mount_args "$assistant_cli" "$global_config_dir" shell "$project_data_dir" "$project_path"; then
        cleanup_env_file
        _nyia_cutoff_unlock
        return 1
    fi

    # Plan 488 R1 (c): the --mcp-auth run never uses state a session can write (see nyia_mcp_auth_v2_command).
    local -a NYIA_MCP_AUTH_STATE_ARGS=()
    [[ "$no_project" == "true" ]] && nyia_mcp_auth_state_args

    # Increase shared memory for Chromium-based testing tools
    local shm_args=()
    if [[ "${FLAVOR:-}" == "node" ]]; then
        shm_args=(--shm-size=2g)
    fi

    # The debug shell uses `--entrypoint bash`, which BYPASSES the firewall init —
    # so it cannot be hardened. Under restrict-local, refuse it (fail-closed) rather
    # than run a half-applied policy (NET_ADMIN with no nft). Plan 280b.
    if ! declare -f resolve_and_export_egress_policy >/dev/null 2>&1; then
        local _pol_dev="$script_dir/../lib/command-policy.sh"
        local _pol_inst="$HOME/.local/lib/nyiakeeper/command-policy.sh"
        [[ -f "$_pol_dev" ]] && source "$_pol_dev"
        [[ ! -f "$_pol_dev" && -f "$_pol_inst" ]] && source "$_pol_inst"
    fi
    if declare -f resolve_and_export_egress_policy >/dev/null 2>&1; then
        if ! resolve_and_export_egress_policy "$assistant_cli" "$project_path"; then
            cleanup_env_file
            _nyia_cutoff_unlock
            return 1
        fi
    fi
    # Codex runs commands in its own sandbox (bubblewrap), which needs system calls that Docker's filter
    # refuses: Nyia's narrow filter adds only those (Plan 518 R2). No filter file = no launch.
    local sandbox_security_args=() _seccomp_file
    if [[ "$assistant_cli" == "codex" ]]; then
        _seccomp_file=$(nyia_codex_seccomp_file) || { cleanup_env_file; _nyia_cutoff_unlock; return 1; }
        sandbox_security_args=(--security-opt "seccomp=$_seccomp_file")
    fi
    # Plan 432: the shell follows the session's Codex sandbox strategy (and prints its lines).
    if [[ "$assistant_cli" == "codex" ]] && declare -F nyia_codex_sandbox_prepare >/dev/null 2>&1; then
        if ! nyia_codex_sandbox_prepare codex "$project_path" "$(get_effective_command_mode codex "$project_path" 2>/dev/null)"; then
            cleanup_env_file
            _nyia_cutoff_unlock
            return 1
        fi
        [[ "${NYIA_CODEX_SANDBOX_STRATEGY:-}" == apparmor ]] \
            && sandbox_security_args+=(--security-opt "apparmor=${NYIA_CODEX_APPARMOR_PROFILE:-nyia-codex-userns}")
    fi
    if [[ "${NYIA_EFFECTIVE_EGRESS_POLICY:-off}" == "restrict-local" ]]; then
        print_error "Debug shell is not available under network_egress_policy=restrict-local"
        print_error "(it bypasses the egress firewall). Use the normal session, or set the"
        print_error "policy to 'off' for this project to debug."
        cleanup_env_file
        _nyia_cutoff_unlock
        return 1
    fi

    # Plan 393 R9: the debug shell runs the same image contract check as a session
    if ! nyia_image_session_capability "$full_image_name" "$NYIA_SESSION_CONFIG_REQUIRED" "$assistant_cli"; then
        cleanup_env_file
        _nyia_cutoff_unlock
        return 1
    fi

    # Plan 459 R12: no writable mount of this launch may contain the cached T3 folder or the web state.
    if ! nyia_web_alias_check "$(get_nyiakeeper_home)" "${VOLUME_ARGS[@]}" -v "$project_data_dir:/data:rw" \
            "${NYIA_CFG_MOUNT_ARGS[@]}"; then
        cleanup_env_file
        _nyia_cutoff_unlock
        return 1
    fi

    # Plan 373 R3-MF1: Docker resolves each bind source now; re-check them all (fail closed).
    if ! nyia_recheck_mount_sources "$project_data_dir" "$global_config_dir" \
       || ! nyia_pc_recheck "$global_config_dir" "$project_data_dir" "$global_config_dir" \
       || ! nyia_ps_recheck "$global_config_dir" "$project_data_dir" "$global_config_dir" \
       || ! nyia_addon_recheck "$project_path" "$project_data_dir" "$global_config_dir"; then
        cleanup_env_file
        _nyia_cutoff_unlock
        return 1
    fi

    # Plan 461 (am461, an461): --shell and --mcp-auth send the launch-start record before the container, with
    # the same rules as a session; --require-audit refuses (76) when it is not confirmed.
    local -a _dbg_data_mount=(-v "$project_data_dir":/data:rw)
    [[ "$no_project" == "true" ]] && _dbg_data_mount=()
    NYIA_AUDIT_NETWORK="${NYIA_EFFECTIVE_EGRESS_POLICY:-off}"; NYIA_AUDIT_COMMAND_MODE="${NYIA_COMMAND_MODE:-safe}"
    NYIA_AUDIT_REVIEWER=""; NYIA_AUDIT_SCREENS=""
    if ! nyia_audit_session_start "$assistant_cli" "$project_path" "$full_image_name" ${VOLUME_ARGS[@]+"${VOLUME_ARGS[@]}"} \
            ${_dbg_data_mount[@]+"${_dbg_data_mount[@]}"} ${NYIA_CFG_MOUNT_ARGS[@]+"${NYIA_CFG_MOUNT_ARGS[@]}"} \
            ${NYIA_MCP_AUTH_STATE_ARGS[@]+"${NYIA_MCP_AUTH_STATE_ARGS[@]}"}; then
        cleanup_env_file
        _nyia_cutoff_unlock
        return 76
    fi

    # Direct bash execution, no entrypoint
    nyia_container_label_args shell "$assistant_cli" "$project_path"   # Plan 421
    # Plan 450 R5-MF1: the history-cutoff lock is held until Docker lists this container (binds resolved).
    declare -F nyia_gh_lock_release_when_up >/dev/null 2>&1 && nyia_gh_lock_release_when_up "$container_name"
    local data_mount_args=(-v "$project_data_dir":/data:rw)
    [[ "$no_project" == "true" ]] && data_mount_args=()
    local _dbg_rc=0
    # shellcheck disable=SC2046  # word splitting wanted: these functions print docker options
    docker run -it --rm \
        $(get_docker_network_args) \
        $(get_docker_user_args) \
        $(get_container_hardening_args) \
        "${shm_args[@]}" \
        "${sandbox_security_args[@]}" \
        --entrypoint bash \
        -w "$container_path" \
        "${VOLUME_ARGS[@]}" \
        "${data_mount_args[@]+"${data_mount_args[@]}"}" \
        "${NYIA_CFG_MOUNT_ARGS[@]}" \
        ${NYIA_MCP_AUTH_STATE_ARGS[@]+"${NYIA_MCP_AUTH_STATE_ARGS[@]}"} \
        "${docker_env_args[@]}" \
        "${NYIA_LABEL_ARGS[@]}" \
        $(nyia_local_only_pull_args) \
        --name "$container_name" \
        "$full_image_name" "${shell_cmd_args[@]+"${shell_cmd_args[@]}"}" || _dbg_rc=$?
    nyia_audit_session_end "$_dbg_rc"   # Plan 461: the launch-end record
    declare -F nyia_gh_lock_release >/dev/null 2>&1 && nyia_gh_lock_release

    # Cleanup immediately after Docker run. WHY `|| true` on each: a shell ends with the code of its last command, so
    # every end check runs whatever that code is, and none of them replaces it (Plan 509 R12).
    cleanup_env_file || true   # Plan 452 R6: runs the rw+local end-of-session check too
    nyia_pc_session_end "$assistant_cli" "$global_config_dir" || true
    # Plan 375 R5: before the prompt returns. Each launch path, so --shell too.
    if declare -F nyia_git_session_end_checks >/dev/null 2>&1; then nyia_git_session_end_checks "$project_path" || true; fi
    if declare -F nyia_assistant_hook_session_end >/dev/null 2>&1; then nyia_assistant_hook_session_end "$project_path" || true; fi
    git_history_post_session_notice "$project_path" || true
    if declare -F nyia_codex_sandbox_close_notice >/dev/null 2>&1; then nyia_codex_sandbox_close_notice || true; fi   # Plan 432 R6
    nyia_env_traps_restore   # Plan 409: every handler that was there before the launch
    return "$_dbg_rc"
}

# git_history_post_session_notice <project_path>
# After the assistant exits, if the protected shallow holds un-reconciled commits,
# print a clear summary + the reconcile command. NEVER modifies the real repo —
# reconciliation is always an explicit, separate user action. (Plan 278b)
git_history_post_session_notice() {
    local project="$1"
    local rc_dev="$script_dir/../lib/git-history-reconcile.sh"
    local rc_inst="$HOME/.local/lib/nyiakeeper/git-history-reconcile.sh"
    local rc_lib=""
    [[ -f "$rc_dev" ]] && rc_lib="$rc_dev"
    [[ -z "$rc_lib" && -f "$rc_inst" ]] && rc_lib="$rc_inst"
    [[ -z "$rc_lib" ]] && return 0
    # shellcheck disable=SC1090
    source "$rc_lib"

    # Plan 450 R1/R8: every shallow of the project (the current one and those moved aside), each checked in a
    # timed child on a private copy. "unknown" = the check failed or timed out: said, never read as "none".
    local summary count unknown repo _m c u
    summary="$(git_history_pending_summary "$project" 2>/dev/null)" || return 0
    count="${summary%% *}"; unknown="${summary##* }"
    # Workspace: add every rw member (the launch folder is already counted).
    if declare -f workspace_git_repos >/dev/null 2>&1 && [[ "$count" =~ ^[0-9]+$ && "$unknown" =~ ^[0-9]+$ ]]; then
        while IFS=$'\t' read -r repo _m; do
            [[ "$_m" == rw && -n "$repo" && "$repo" != "$project" ]] || continue
            summary="$(git_history_pending_summary "$repo" 2>/dev/null)" || { unknown=$((unknown + 1)); continue; }
            c="${summary%% *}"; u="${summary##* }"
            [[ "$c" =~ ^[0-9]+$ && "$u" =~ ^[0-9]+$ ]] || { unknown=$((unknown + 1)); continue; }
            count=$((count + c)); unknown=$((unknown + u))
        done < <(workspace_git_repos "$project" 2>/dev/null)
    fi
    [[ "$count" =~ ^[0-9]+$ && "$unknown" =~ ^[0-9]+$ ]] || return 0
    [[ "$count" -gt 0 || "$unknown" -gt 0 ]] || return 0
    echo ""
    [[ "$count" -eq 0 ]] || print_warning "git history cutoff: $count un-reconciled commit(s) in the protected session."
    [[ "$unknown" -eq 0 ]] || print_warning "git history cutoff: $unknown protected session(s) could not be checked (failed or timed out); nothing was deleted."
    print_info "Review them:  nyia git-history reconcile"
    print_info "(Your real repository was not modified — reconcile is a deliberate step.)"
}

get_canonical_container_path() {
    # Derives a unique, reproducible container path from host project path
    # Format: /project/{sanitized-dirname}-{5char-hash}
    # Example: /home/user/myapp → /project/myapp-a3f2d
    local project_path="$1"

    # Get absolute path (resolves symlinks, relative paths)
    local full_path
    full_path=$(realpath "$project_path" 2>/dev/null || echo "$project_path")

    # LC_ALL=C: a locale that sorts accents inside `a-z` would keep them, and the image refuses such a path (Plan 509 R7).
    local -x LC_ALL=C

    # Extract last directory name
    local dir_name
    dir_name=$(basename "$full_path")

    # Sanitize: lowercase, spaces→hyphens, remove special chars, limit to 40 chars
    local sanitized
    sanitized=$(echo "$dir_name" | \
        tr '[:upper:]' '[:lower:]' | \
        tr '[:space:]_' '--' | \
        sed 's/[^a-z0-9-]//g' | \
        sed 's/-\+/-/g' | \
        sed 's/^-\|-$//g' | \
        cut -c1-40)

    # Handle edge case: empty sanitized name (all special chars)
    if [[ -z "$sanitized" ]]; then
        sanitized="project"
    fi

    # Generate 5-char hash from full absolute path (1M+ unique combinations)
    local hash
    hash=$(echo -n "$full_path" | sha256sum | cut -c1-5)

    # Return canonical path
    echo "/project/${sanitized}-${hash}"
}

# finish_container_session <project_path> <rc> — Plan 337: everything that must run AFTER the container
# returns, REGARDLESS of its exit code (under set -e a non-zero rc / Ctrl-C used to skip all of it).
# Plan 409 R1b: a signal that reaches the LAUNCHER (TERM, HUP, INT without a TTY) stops the launch
# instead, after the secrets are removed; the steps below are notices or regenerated on the next run:
# secrets cleanup, the git-history notice, and the plan-inventory regeneration (the session may have
# changed Status: lines; nyia never runs inside the box, so the host writes todo.md here). Returns <rc>
# so the launcher still exits with the container's status.
finish_container_session() {
    local project_path="$1" rc="${2:-0}"
    cleanup_env_file
    # Plan 375 R5: before the prompt returns. Each launch path, so --shell too.
    declare -F nyia_git_session_end_checks >/dev/null 2>&1 && nyia_git_session_end_checks "$project_path"
    declare -F nyia_assistant_hook_session_end >/dev/null 2>&1 && nyia_assistant_hook_session_end "$project_path"
    git_history_post_session_notice "$project_path"
    # Plan 432 R6: the red close line when Codex could not run commands (same predicate as the start line).
    declare -F nyia_codex_sandbox_close_notice >/dev/null 2>&1 && nyia_codex_sandbox_close_notice
    if declare -F refresh_todo_inventory_quiet >/dev/null 2>&1; then
        refresh_todo_inventory_quiet "$project_path" || true
    fi
    nyia_env_traps_restore   # Plan 409: every handler that was there before the launch
    return "$rc"
}

# --- Plan 346: version-coupled image resolution with a NARROW, explicit fallback ----------------
#
# The image is bound to the installed dist version (see _get_runtime_image_tag). A pinned tag can be
# legitimately absent — pruned by retention, or an ADVISORY flavor package that was never built — so
# there must be a fallback to the moving channel tag. That fallback is dangerous if applied broadly,
# hence the three rules below (plan review R-High-3/R-High-5, D-3470):
#
#   1. ELIGIBILITY — only an AUTO-RESOLVED Nyia registry ref carrying a :v<version> tag may fall
#      back. An explicit --image / NYIA_IMAGE_TAG choice, a digest ref, an untagged ref or a foreign
#      registry is returned untouched: a deliberate choice must fail as itself, never be silently
#      swapped for the current channel image.
#   2. CACHE FIRST — a locally present pinned image is used with no pull at all, so an offline user
#      holding a valid image is never switched.
#   3. DEFINITIVE ABSENCE ONLY — only "manifest unknown / not found" falls back. A timeout, an auth
#      failure or a dead Docker daemon is reported as itself; a transient fault must not quietly
#      defeat version coupling.
#
# Echoes the ref to use. Returns 0 = use it · 10 = fell back (channel ref echoed) · 1 = hard failure.
_nyia_channel_ref_for() {   # $1 = ghcr ref with a :v<version>[-egress] tag -> same repo, channel tag
    local ref="$1" repo tag suffix="" channel
    repo="${ref%:*}"; tag="${ref##*:}"
    [[ "$tag" == *-egress ]] && suffix="-egress"
    channel="$(_resolve_host_channel 2>/dev/null)"; channel="${channel:-beta}"
    printf '%s:%s%s\n' "$repo" "$channel" "$suffix"
}

nyia_image_is_auto_pinned_ref() {   # 0 only for an auto-resolved Nyia ref we may fall back FROM
    local ref="$1"
    [[ -n "${NYIA_IMAGE_TAG:-}" || -n "${DOCKER_IMAGE:-}" ]] && return 1   # explicit choice
    [[ "$ref" == *@* ]] && return 1                                        # digest ref
    [[ "$ref" == */* ]] || return 1                                        # no registry
    local last="${ref##*/}"
    [[ "$last" == *:* ]] || return 1                                       # untagged
    local tag="${ref##*:}"
    [[ "$tag" =~ ^v[0-9]+\.[0-9]+\.[0-9]+(-[a-z]+\.[0-9]+)?(-egress)?$ ]] || return 1
    # Must be OUR registry, not merely some registry hosting a repo named nyiakeeper-*.
    # (A foreign host would otherwise be handed our fallback logic — plan review R-Med-3.)
    local _reg; _reg="$(get_docker_registry 2>/dev/null)"
    [[ -n "$_reg" ]] || return 1
    [[ "$ref" == "${_reg}/nyiakeeper-"* ]] || return 1
    return 0
}

# Sets NYIA_RESOLVED_IMAGE (the ref to use) and NYIA_RESOLVE_ERROR (diagnostics on failure).
# Returns 0 = use it · 10 = fell back · 1 = hard failure.
# NOTE: globals, not stdout — a caller using $(...) would run this in a subshell, where any variable
# it set (the pull diagnostics) is discarded. That is how the transient-failure message silently
# became "(no detail)" in the first cut.
resolve_or_fallback_nyia_image() {
    local ref="$1" out rc
    NYIA_RESOLVED_IMAGE="$ref"; NYIA_RESOLVE_ERROR=""

    nyia_image_is_auto_pinned_ref "$ref" || return 0     # not ours to second-guess
    docker image inspect "$ref" >/dev/null 2>&1 && return 0   # cached: no pull, offline-safe

    out=$(docker pull "$ref" 2>&1); rc=$?
    if [[ "$rc" -eq 0 ]]; then
        return 0
    fi
    # DEFINITIVE absence only, and matched against registry-manifest wording specifically. A bare
    # "not found" also matches purely LOCAL faults — "docker: command not found", or Docker Desktop's
    # `exec: "docker-credential-desktop": executable file not found in $PATH` — and treating those as
    # "this version was pruned" is precisely the silent version switch this contract forbids.
    if grep -qiE 'manifest unknown|manifest for [^ ]+ not found|no such manifest|repository name not known|name unknown' <<<"$out"; then
        NYIA_RESOLVED_IMAGE="$(_nyia_channel_ref_for "$ref")"
        return 10
    fi
    NYIA_RESOLVE_ERROR="$out"
    return 1                                             # transient: caller reports, no silent switch
}

nyia_warn_image_fallback_once() {   # $1 = wanted ref, $2 = fallback ref
    [[ -n "${_NYIA_FALLBACK_WARNED:-}" ]] && return 0
    _NYIA_FALLBACK_WARNED=1
    print_warning "Image ${1} is not published (pruned, or never built for this variant)."
    print_warning "Falling back to the channel image ${2} — it may differ from your installed version."
}

# Generate one per-(run, reviewer) HMAC key for mechanism #7 (Plan 313f R10).
#
# Hex from a CSPRNG, never a timestamp or a PID: this key is the only thing standing between a peer
# and a forged review attributed to another reviewer, so a guessable one is worse than none (it would
# look like provenance while providing none). Printed on stdout for a command substitution; the CALLER
# is responsible for getting it onto a descriptor and dropping its own copy.
# Plan 381: was this worker started by the --reviewer launcher? NYIA_MESH_PEER is set only by
# lib/reviewer-launcher.sh, in this host process, for the peers it launches; exactly "1", nothing else.
_mesh_worker_is_attached_peer() { [[ "${NYIA_MESH_PEER:-}" == "1" ]]; }

# Plan 504 R8: the tmpfs that holds the private codex home of a judge (reviewer or screen), appended to
# <array name>; nothing for another assistant. = MESH_JUDGE_CODEX_DIR and mesh_judge_codex_home in
# lib/mesh-sentinel.sh, which refuses to start a codex judge without it.
_mesh_judge_codex_mount() {   # <assistant> <array name>
    local -n _jcm="$2"
    [[ "$1" != codex ]] || _jcm+=(--mount "type=tmpfs,destination=/home/node/.nyia-judge-codex,tmpfs-mode=1777,tmpfs-size=67108864")
}

# Plan 444 R4: NYIA_MESH_SCREEN_MODEL, set by the reviewer launcher on the wrapper of each container
# that screens (lib/reviewer-launcher.sh), crosses into an attached reviewer only. Appends
# `-e NYIA_MESH_SCREEN_MODEL=<value>` to docker_env_args when it is set; none when it is empty. A value
# of another shape refuses the launch (the launcher checked it; this is the second look). 1 = refuse.
_mesh_screen_model_ok() {
    local -x LC_ALL=C
    [[ "${1-}" =~ ^[A-Za-z0-9][A-Za-z0-9._:-]{0,63}$ ]]
}
_mesh_screen_model_env_args() {
    local m="${NYIA_MESH_SCREEN_MODEL:-}"
    _mesh_worker_is_attached_peer || return 0
    [[ -n "$m" ]] || return 0
    _mesh_screen_model_ok "$m" || { print_error "mesh: the screen model handed to this reviewer has another shape - refusing"; return 1; }
    docker_env_args+=(-e "NYIA_MESH_SCREEN_MODEL=$m")
}

_nyia_mesh_generate_run_key() {
    local k=""
    if command -v openssl >/dev/null 2>&1; then
        k=$(openssl rand -hex 32 2>/dev/null)
    fi
    if [[ ! "$k" =~ ^[0-9a-f]{64}$ ]] && [[ -r /dev/urandom ]]; then
        k=$(LC_ALL=C tr -dc 'a-f0-9' < /dev/urandom 2>/dev/null | head -c 64)
    fi
    [[ "$k" =~ ^[0-9a-f]{64}$ ]] || return 1
    printf '%s' "$k"
}

# Only a codex session that may use its bwrap sandbox needs Nyia's narrow seccomp filter in place of Docker's.
# Any mode but "full" gets it, so an unknown value never breaks safe mode.
# WHY a reviewer peer gets it in full mode too: it runs `codex exec --sandbox read-only`, which uses bwrap.
codex_session_needs_relaxed_seccomp() {   # <assistant> <command mode>
    [[ "$1" == "codex" && ( "$2" != "full" || "${NYIA_MESH_PEER:-}" == 1 ) ]]
}

# _nyia_opencodev2_env <project> <auth dir> — Plan 488: the host decides whether Nyia adds its denial of
# the hosted OpenCode models, and hands the container the result plus the user's own denied providers.
# Both names are fixed here: the creds/env allowlist drops them, and a missing value means "add the denial".
# Reads the protected copy the session sees; a copy that is not protected gives no opt-in.
_nyia_opencodev2_env() {
    local root trusted=0
    root="$(nyia_pc_source_root opencodev2 "$2" opencode.json 2>/dev/null)" || root="${2%/}"
    [[ "${root%/}" != "${2%/}" ]] && trusted=1
    nyia_opencodev2_launch_policy "$1" "$root" "$trusted"
    docker_env_args+=(-e "NYIA_OPENCODEV2_ADD_DENIAL=${NYIA_OC2_ADD}" -e "NYIA_OPENCODEV2_USER_DENY=${NYIA_OC2_DENY}")
}

run_docker_container() {
    local full_image_name="$1"
    local project_path="$2"
    local project_data_dir="$3"
    local global_config_dir="$4"
    local container_name="$5"
    local base_branch="$6"
    local config_dir_name="$7"
    local context_dir_name="$8"
    local assistant_cli="$9"
    nyia_assistant_hook_gate "$assistant_cli" "$global_config_dir" "$project_path" || return $?
    shift 9
    local container_args=("$@")
    # Plan 456 R1: a container name never carries over from an earlier launch.
    _NYIA_RWL_CONTAINER=""; _NYIA_RWL_CONTAINER_BAD=""

    # Derive canonical container path for unique project identification (Plan 71)
    local container_path
    container_path=$(get_canonical_container_path "$project_path")

    print_verbose "Running Docker container $container_name"
    print_verbose "Image: $full_image_name"
    print_verbose "Mount config dir: $global_config_dir -> /home/node/${config_dir_name}"
    print_verbose "Project mount: $project_path -> $container_path"

    # Build container command arguments
    local final_args=()
    
    if [[ -n "$base_branch" ]]; then
        final_args+=("--base-branch" "$base_branch")
    fi
    
    # Add remaining arguments
    final_args+=("${container_args[@]}")

    # Prepare environment variables
    local docker_env_args=()
    docker_env_args+=(-e NYIA_ASSISTANT_CLI="${assistant_cli}")
    docker_env_args+=(-e NYIA_PROVIDER="${assistant_cli}")
    docker_env_args+=(-e NYIA_PROJECT_PATH="$container_path")

    # Host<->container version/channel compatibility guard (Plan 270).
    # Pass the installed host version/channel so the entrypoint can compare them
    # against the image-baked /etc/nyia-version. Derived from the SINGLE shared
    # resolver in bin/common/shared.sh (no ad-hoc channel parsing here). Empty
    # values are fine — the in-container policy treats them as unknown (fail-open).
    if declare -f _resolve_host_version >/dev/null 2>&1; then
        docker_env_args+=(-e NYIA_HOST_VERSION="$(_resolve_host_version)")
    fi
    if declare -f _resolve_host_channel >/dev/null 2>&1; then
        docker_env_args+=(-e NYIA_HOST_CHANNEL="$(_resolve_host_channel)")
    fi

    # Terminal color support — pass host values with safe defaults
    docker_env_args+=(-e TERM="${TERM:-xterm-256color}")
    docker_env_args+=(-e COLORTERM="${COLORTERM:-truecolor}")

    # Pass agent persona selection to container (Plan 149)
    if [[ -n "${NYIA_AGENT:-}" ]]; then
        docker_env_args+=(-e NYIA_AGENT="${NYIA_AGENT}")
    fi

    # Secrets env-file cleanup (Plan 292): defined up-front so every bail-out below
    # (egress gates, git-history cutoff, config-dir check) can call it before the file
    # even exists -- a no-op while env_file is empty, since [[ -f "" ]] is false.
    # Plan 409: path in the global _NYIA_ENV_FILE, chained wrappers installed before the file exists.
    local env_file=""
    cleanup_env_file() {
        nyia_env_file_cleanup || true
        nyia_env_traps_restore   # Plan 409: explicit calls (bail-outs, session end) restore the old handlers
        # Plan 313f: the explicit (non-trap) paths still tear the --reviewer peers down here. On a
        # signal or EXIT the reviewer launcher's own handlers run CHAINED after our cleanup (Plan 409
        # R1b). Idempotent on the launcher's side; a no-op when nothing was launched.
        declare -f reviewer_teardown >/dev/null 2>&1 && reviewer_teardown
        # Plan 452 R6: a refused launch too. Plan 456 R3-MF1: after the peers are torn down, so a path a
        # peer wrote before then is named.
        declare -F nyia_ws_rwl_post_session >/dev/null 2>&1 && nyia_ws_rwl_post_session
        declare -F nyia_cos_view_cleanup >/dev/null 2>&1 && nyia_cos_view_cleanup   # Plan 496: the chief-of-staff member copy
        return 0
    }
    nyia_env_traps_install

    # Resolve and pass command approval mode to container (Plan 145)
    # Source command-policy on demand — candidate probing (dev source → installed layout)
    local _policy_lib=""
    local _candidate_dev="$script_dir/../lib/command-policy.sh"
    local _candidate_installed="$HOME/.local/lib/nyiakeeper/command-policy.sh"
    if [[ -f "$_candidate_dev" ]]; then
        _policy_lib="$_candidate_dev"
    elif [[ -f "$_candidate_installed" ]]; then
        _policy_lib="$_candidate_installed"
    fi
    if [[ -f "$_policy_lib" ]]; then
        source "$_policy_lib"
        # Plan 388: every project settings file read once, verified, asked about in a terminal (or ignored
        # with a notice); the resolvers below parse those same bytes.
        _NYIA_PT_ASK=1
        local _pt_rc=0
        _nyia_load_project_trust && nyia_pt_gate_settings "$project_path" "$assistant_cli" || _pt_rc=$?
        if (( _pt_rc != 0 )); then
            cleanup_env_file
            return "$_pt_rc"   # 77 when an approval is missing and nobody can be asked
        fi
        # Plan 453 stage B: after the trust gate, only when stage A selected nothing.
        declare -f nyia_log_resolve_stage_b >/dev/null 2>&1 && nyia_log_resolve_stage_b "$project_path"
        resolve_and_export_command_mode "$assistant_cli" "$project_path"
        docker_env_args+=(-e NYIA_COMMAND_MODE="${NYIA_COMMAND_MODE}")
        docker_env_args+=(-e NYIA_COMMAND_MODE_SOURCE="${NYIA_COMMAND_MODE_SOURCE}")
        # Full mode: also neutralize each CLI's OWN internal sandbox / trust gate — the Nyia
        # container already isolates, and "bypass approvals" vs "disable internal sandbox" are
        # separate layers each vendor says to set together when containerized (Plan 244). ENV-only
        # (ignored by CLIs/versions that don't use them → version-safe), and gated on full mode so
        # safe/ask keep the CLI's native prompts. Codex needs only --yolo (added by the entrypoint).
        if [[ "${NYIA_COMMAND_MODE:-}" == "full" ]]; then
            case "$assistant_cli" in
                claude) docker_env_args+=(-e IS_SANDBOX=1) ;;                    # allow bypass as root / skip the one-time accept dialog
            esac
        fi
        print_verbose "Command mode: ${NYIA_COMMAND_MODE} (source: ${NYIA_COMMAND_MODE_SOURCE})"
        [[ "$assistant_cli" == opencodev2 ]] && _nyia_opencodev2_env "$project_path" "$global_config_dir"
        # Plan 432: Codex's sandbox strategy (R7 line, red start line, R2 stop when the profile is missing).
        if declare -F nyia_codex_sandbox_prepare >/dev/null 2>&1 \
           && ! nyia_codex_sandbox_prepare "$assistant_cli" "$project_path" "${NYIA_COMMAND_MODE:-safe}"; then
            cleanup_env_file
            return 1
        fi

        # Plan 505: the box cannot read the global nyia.conf, so both team news settings are resolved here.
        local _wu
        _wu=$(_resolve_whatsup_config NYIA_WHATSUP_ENABLED "$NYIA_DEFAULT_WHATSUP_ENABLED" "$project_path")
        docker_env_args+=(-e "NYIA_WHATSUP_ENABLED=${_wu%%$'\t'*}")
        _wu=$(_resolve_whatsup_config NYIA_WHATSUP_AUTO_READ "$NYIA_DEFAULT_WHATSUP_AUTO_READ" "$project_path")
        docker_env_args+=(-e "NYIA_WHATSUP_AUTO_READ=${_wu%%$'\t'*}")

        # Resolve RAG model from config precedence (Plan 252)
        resolve_and_export_rag_model "$assistant_cli" "$project_path"
        if [[ -n "${NYIA_RAG_MODEL:-}" ]]; then
            print_verbose "RAG model: ${NYIA_RAG_MODEL} (source: ${NYIA_RAG_MODEL_SOURCE:-config})"
        fi
    fi

    # Resolve the network egress policy + ensure the bridge under restrict-local
    # (Plan 280a). FAIL-CLOSED: refuse to launch if the bridge can't be created.
    if ! setup_egress_for_launch "$assistant_cli" "$project_path"; then
        cleanup_env_file
        return 1
    fi

    # A user must not hand-select the egress variant directly: it bypasses the policy
    # machinery. Gate on IDENTITY, not the spoofable -egress tag suffix (M3) — a genuine
    # egress image re-tagged without the suffix would otherwise slip past. The variant is
    # chosen ONLY by the restrict-local block below. (Plan 283 H4/M3)
    if is_egress_image "$full_image_name"; then
        print_error "'$full_image_name' is an egress-hardened image and cannot be selected directly."
        print_error "Enable it via: nyia config project network_egress_policy=restrict-local"
        cleanup_env_file
        return 1
    fi

    # Plan 459: --web is refused here, before anything is downloaded or created: wrong assistant, a
    # network mode that is not the host loopback, or a mode the pinned T3 cannot enforce.
    local _web_on=false
    if [[ "${WEB_MODE:-false}" == "true" ]]; then
        _web_on=true
        # Plan 464: the list of assistants lives in lib/web-launch.sh
        if [[ "${WORKSPACE_MODE:-false}" == "true" ]] && ! nyia_web_workspace_ok "$assistant_cli"; then
            cleanup_env_file
            return 1
        fi
        if ! nyia_web_gate "$assistant_cli" "${NYIA_COMMAND_MODE:-safe}"; then
            cleanup_env_file
            return 1
        fi
    fi

    # Under restrict-local, launch the egress-hardened image variant (Plan 280b/283).
    # FAIL-CLOSED at every gate: pull the variant (end users), then verify it is a
    # GENUINE hardened image by IDENTITY (label + entrypoint, not the -egress tag), and
    # only then flip to it. NET_ADMIN is granted downstream only after this passes.
    if [[ "${NYIA_EFFECTIVE_EGRESS_POLICY:-off}" == "restrict-local" ]]; then
        local _egress_image
        _egress_image="$(egress_variant_image_name "$full_image_name")"

        # Trusted source (M2): restrict-local grants NET_ADMIN, so only allow the egress
        # variant of a trusted image — the nyiakeeper registry namespace or a local image
        # the user built. Blocks `--image evil.io/x` from escalating to NET_ADMIN.
        if ! _is_trusted_egress_source "$_egress_image"; then
            print_error "network egress: '$_egress_image' is not from a trusted source."
            print_error "Under restrict-local only nyiakeeper images (or locally-built ones) may run with NET_ADMIN."
            print_error "Refusing to launch (FAIL-CLOSED)."
            cleanup_env_file
            return 1
        fi

        # End-user pull: fetch the published variant BEFORE the presence check (the
        # generic pull later in this function runs too late). Registry images only.
        # Plan 344: pull UNCONDITIONALLY (not only when the image is absent locally). The floating
        # channel alias moves when a channel is promoted OR rolled back, and a user who already had
        # :beta-egress would otherwise keep the withdrawn image forever — the normal image path
        # already re-pulls on every launch, so egress must behave the same.
        if [[ "$_egress_image" == ghcr.io/* ]]; then
            if nyia_image_is_auto_pinned_ref "$_egress_image"; then
                # Plan 346: the ref is now :v<version>-egress. Immutable, so cache-first; and the
                # fallback must be handled HERE, before the trust + identity gates below, so those
                # gates still run on whatever we end up using. A generic fallback at the ordinary
                # pull site further down would never reach this path (plan review R-High-4).
                local _eg_rc=0 _eg_resolved
                resolve_or_fallback_nyia_image "$_egress_image" || _eg_rc=$?
                _eg_resolved="$NYIA_RESOLVED_IMAGE"
                if [[ "$_eg_rc" -eq 10 ]]; then
                    # Fell back to the channel tag. _nyia_channel_ref_for preserves the -egress
                    # suffix, but assert it: under restrict-local the ORDINARY image is never an
                    # acceptable substitute, and this is the last place to catch that.
                    if [[ "$_eg_resolved" != *-egress ]]; then
                        print_error "network egress: refusing a non-hardened fallback ('$_eg_resolved')."
                        print_error "Refusing to launch under restrict-local (FAIL-CLOSED)."
                        cleanup_env_file
                        return 1
                    fi
                    nyia_warn_image_fallback_once "$_egress_image" "$_eg_resolved"
                    _egress_image="$_eg_resolved"
                    if ! _is_trusted_egress_source "$_egress_image"; then
                        print_error "network egress: fallback '$_egress_image' is not from a trusted source."
                        print_error "Refusing to launch under restrict-local (FAIL-CLOSED)."
                        cleanup_env_file
                        return 1
                    fi
                    print_status "Pulling egress-hardened image: $_egress_image"
                    docker pull "$_egress_image" >/dev/null 2>&1 || true
                elif [[ "$_eg_rc" -ne 0 ]]; then
                    # Transient (timeout/auth/daemon): do NOT silently drop to the channel image.
                    print_error "network egress: could not fetch '$_egress_image'."
                    print_error "${NYIA_RESOLVE_ERROR:-(no detail)}"
                    print_error "Refusing to launch under restrict-local (FAIL-CLOSED)."
                    cleanup_env_file
                    return 1
                fi
            else
                # A moving channel tag: keep the Plan 344 UNCONDITIONAL pull, so a promoted or
                # rolled-back alias still reaches egress users on their next launch.
                print_status "Pulling egress-hardened image: $_egress_image"
                docker pull "$_egress_image" >/dev/null 2>&1 || true
            fi
        fi

        if ! docker image inspect "$_egress_image" >/dev/null 2>&1; then
            print_error "network egress: hardened image '$_egress_image' not available (pull failed or not published)."
            print_error "Check that this computer can reach the image registry, then run: nyia update"
            print_error "Your own overlay image: nyia-${assistant_cli} --build-custom-image --egress"
            print_error "Refusing to launch under restrict-local (FAIL-CLOSED)."
            cleanup_env_file
            return 1
        fi

        # Identity gate: a present-but-wrong image (no egress label, wrong entrypoint, or a
        # firewall older than the minimum) must NOT run with NET_ADMIN. Refuse it.
        if ! is_egress_hardened_image "$_egress_image"; then
            print_error "network egress: '$_egress_image' is not a genuine egress-hardened image"
            print_error "(missing org.nyia.egress label / wrong entrypoint / firewall too old)."
            is_egress_image "$_egress_image" \
                && print_error "Its firewall is older than this Nyia Keeper needs: run 'nyia update', or build your own image again with --egress."
            print_error "Refusing to launch under restrict-local (FAIL-CLOSED)."
            cleanup_env_file
            return 1
        fi

        full_image_name="$_egress_image"
        _NYIA_EGRESS_ADOPTED=1   # this ref passed the trust + identity gates; nothing downstream
                                 # may swap it, because those gates would not run again
        print_verbose "Using egress-hardened image: $full_image_name (identity verified)"
    fi

    # Pass work branch to container if set (for --work-branch support)
    if [[ -n "${NYIA_WORK_BRANCH:-}" ]]; then
        docker_env_args+=(-e NYIA_WORK_BRANCH="${NYIA_WORK_BRANCH}")
    fi

    # Pass RAG settings to container (Plan 66 - Opt-in RAG)
    if [[ -n "${ENABLE_RAG:-}" ]]; then
        docker_env_args+=(-e ENABLE_RAG="${ENABLE_RAG}")
    fi
    if [[ -n "${NYIA_RAG_VERBOSE:-}" ]]; then
        docker_env_args+=(-e NYIA_RAG_VERBOSE="${NYIA_RAG_VERBOSE}")
    fi
    if [[ -n "${NYIA_RAG_MODEL:-}" ]]; then
        docker_env_args+=(-e NYIA_RAG_MODEL="${NYIA_RAG_MODEL}")
    fi

    # Plan 398 R2: autoreview's rounds and second-opinion trigger, resolved here (a project can only
    # narrow them) because the skill reads env only, never a config file the container could write. A
    # reviewer worker runs no autoreview. Policy lib missing -> nothing exported -> the skill's built-ins.
    if [[ "${MESH_WORKER:-false}" != "true" ]] && declare -f nyia_autoreview_env_args >/dev/null 2>&1; then
        nyia_autoreview_env_args "$project_path"
    fi

    # Plan 340: NYIA_DEBUG is a launcher flag, not a conf setting — forward it only when ON (the host
    # always exports it, default false, bin/common/shared.sh) so the box's debug_log gate can open.
    if [[ "${NYIA_DEBUG:-false}" == "true" ]]; then
        docker_env_args+=(-e NYIA_DEBUG=true)
    fi
    nyia_forward_log_level   # Plan 460 R12

    # Pass workspace mode to container (for RAG disable, exclusions status)
    if [[ "$WORKSPACE_MODE" == "true" ]]; then
        docker_env_args+=(-e NYIA_WORKSPACE_MODE="true")
        docker_env_args+=(-e NYIA_WORKSPACE_REPOS="$(printf '%s\n' "${WORKSPACE_REPOS[@]}")")
        docker_env_args+=(-e NYIA_WORKSPACE_MODES="$(printf '%s\n' "${WORKSPACE_REPO_MODES[@]}")")
        docker_env_args+=(-e NYIA_WORKSPACE_REPO_CPATHS="$(nyia_workspace_member_cpaths)")
        nyia_ws_consolidated_env_args
        docker_env_args+=(-e NYIA_WORKSPACE_ROOT_IS_GIT="${WORKSPACE_ROOT_IS_GIT:-false}")
    fi

    # Create environment file for Docker (secrets). Fail-closed: under `set -e` a bare
    # env_file=$(...) would abort silently and `local env_file=$(...)` would MASK the
    # failure, so check explicitly, clean up, and refuse to launch on error (Plan 292).
    if ! nyia_env_file_alloc || ! nyia_env_file_fill "$project_path" "$assistant_cli"; then
        print_error "Failed to create secure environment file for launch"
        cleanup_env_file
        return 1
    fi
    env_file="$_NYIA_ENV_FILE"
    docker_env_args+=("--env-file" "$env_file")
    
    # Get volume arguments (workspace mode or standard exclusions)
    if declare -f get_workspace_volume_args >/dev/null 2>&1; then
        # Plan 373: a refused scan (planted control-path symlink, unsafe root name) aborts the launch.
        if ! get_workspace_volume_args "$project_path" "$container_path"; then
            print_error "Refusing to launch: the project mounts could not be built safely (see above)"
            cleanup_env_file
            return 1
        fi
        if [[ "$WORKSPACE_MODE" == "true" ]]; then
            print_verbose "Using workspace mode volume mounting"
        else
            print_verbose "Using mount exclusions system"
        fi
        print_verbose "VOLUME_ARGS has ${#VOLUME_ARGS[@]} elements"
        if [[ "$VERBOSE" == "true" ]]; then
            for arg in "${VOLUME_ARGS[@]}"; do
                print_verbose "  Volume arg: $arg"
            done
        fi
    elif declare -f create_volume_args >/dev/null 2>&1; then
        if ! create_volume_args "$project_path" "$container_path"; then
            print_error "Refusing to launch: the project mounts could not be built safely (see above)"
            cleanup_env_file
            return 1
        fi
        print_verbose "Using mount exclusions system (legacy path)"
        print_verbose "VOLUME_ARGS has ${#VOLUME_ARGS[@]} elements"
    else
        # Plan 373 R12: no exclusion lib = no protected mount. Never fall back to a bare
        # `-v project:rw` (every secret and control file would be mounted as is).
        print_error "Refusing to launch: the mount exclusion library is not loaded (lib/mount-exclusions.sh)"
        cleanup_env_file
        return 1
    fi

    # Plan 375 R4: .git, its config and hooks read-only in the box, wherever a mount shows them.
    if ! nyia_git_protect_mounts; then
        print_error "Refusing to launch: the .git mounts could not be built safely (see above)"
        cleanup_env_file
        return 1
    fi

    # Layer the protected shallow .git over the project's .git when a history
    # cutoff is configured (Plan 278a). FAIL-CLOSED: abort launch if it can't build.
    local _gh_rc=0
    apply_git_history_cutoff_mount "$project_path" "$container_path" "$assistant_cli" || _gh_rc=$?
    if (( _gh_rc != 0 )); then
        declare -F nyia_gh_lock_release >/dev/null 2>&1 && nyia_gh_lock_release   # Plan 450 R1
        cleanup_env_file
        _nyia_cutoff_unlock
        return "$_gh_rc"
    fi

    # Isolate node_modules from host with tmpfs (node flavor). Must appear AFTER
    # create_volume_args/get_workspace_volume_args: it replaces their mount there.
    isolate_node_modules_tmpfs "$container_path"

    print_verbose "Starting Docker container"
    # Plan 455: names only; the helper's result goes in a variable and only that variable is printed.
    local shown_env_args
    shown_env_args="$(nyia_debug_env_args "${docker_env_args[@]}")"
    print_verbose "Docker env args: $shown_env_args"

    # Verify mount source exists and is writable (critical for credential persistence)
    if [[ ! -d "$global_config_dir" ]]; then
        # Plan 453: a plain fallback (the directory is created), not a security notice: filtered by log_level.
        nyia_log_warning "$(_nyia_fmt_warning "Config directory missing, creating: $global_config_dir")"
        mkdir -p "$global_config_dir"
    fi
    if [[ ! -w "$global_config_dir" ]]; then
        print_error "Config directory not writable: $global_config_dir"
        print_info "Fix with: sudo chown -R $(id -u):$(id -g) $global_config_dir"
        cleanup_env_file  # secrets env-file already created above; shred before bailing (Plan 292)
        _nyia_cutoff_unlock
        return 1
    fi
    print_verbose "Mount verification: $global_config_dir -> /home/node/.${assistant_cli} (OK)"

    # Try to pull image if using registry.
    # Plan 346: when the ref is the immutable :v<version> tag we resolve cache-first and fall back to
    # the channel tag ONLY on a definitive absence (pruned pin, or an advisory flavor never built).
    # A moving channel tag keeps the unconditional pull so a promoted/rolled-back alias still reaches
    # users. An explicit --image / NYIA_IMAGE_TAG is never silently replaced (D-3470).
    if [[ "$full_image_name" == ghcr.io/* && "${_NYIA_EGRESS_ADOPTED:-0}" != "1" ]]; then
        if nyia_image_is_auto_pinned_ref "$full_image_name"; then
            local _img_rc=0
            resolve_or_fallback_nyia_image "$full_image_name" || _img_rc=$?
            if [[ "$_img_rc" -eq 10 ]]; then
                nyia_warn_image_fallback_once "$full_image_name" "$NYIA_RESOLVED_IMAGE"
                full_image_name="$NYIA_RESOLVED_IMAGE"
                print_status "Pulling image from registry: $full_image_name"
                docker pull "$full_image_name" 2>/dev/null || {
                    print_warning "Failed to pull $full_image_name - using local image if available"
                }
            elif [[ "$_img_rc" -ne 0 ]]; then
                print_warning "Could not fetch $full_image_name: ${NYIA_RESOLVE_ERROR:-(no detail)}"
                print_warning "Using the local image if one is available (not switching versions)."
            fi
        else
            print_status "Pulling image from registry: $full_image_name"
            docker pull "$full_image_name" 2>/dev/null || {
                print_warning "Failed to pull $full_image_name - using local image if available"
            }
        fi
    fi

    # The shared config dir at every alias, its executing paths read-only (Plan 389)
    if ! nyia_shared_config_mount_args "$assistant_cli" "$global_config_dir" session "$project_data_dir" "$project_path"; then
        cleanup_env_file
        _nyia_cutoff_unlock
        return 1
    fi

    # Increase shared memory for Chromium-based testing tools (Cypress, Playwright)
    # Docker defaults /dev/shm to 64MB — Chromium needs at least 1-2GB to avoid OOM crashes
    local shm_args=()
    if [[ "${FLAVOR:-}" == "node" ]]; then
        shm_args=(--shm-size=2g)
    fi

    # Codex runs commands in its own sandbox (bubblewrap), which needs system calls that Docker's filter
    # refuses: Nyia's narrow filter adds only those (Plan 518 R2). No filter file = no launch. Full mode
    # (--yolo) does not use bwrap, so it keeps Docker's own filter (Plan 400, measured on codex 0.166.0).
    local sandbox_security_args=() _seccomp_file
    if codex_session_needs_relaxed_seccomp "$assistant_cli" "${NYIA_COMMAND_MODE:-safe}"; then
        _seccomp_file=$(nyia_codex_seccomp_file) || { cleanup_env_file; _nyia_cutoff_unlock; return 1; }
        sandbox_security_args=(--security-opt "seccomp=$_seccomp_file")
        # Plan 432: the apparmor strategy (a codex session or reviewer peer) also gets the root-loaded profile.
        [[ "${NYIA_CODEX_SANDBOX_STRATEGY:-}" == apparmor ]] \
            && sandbox_security_args+=(--security-opt "apparmor=${NYIA_CODEX_APPARMOR_PROFILE:-nyia-codex-userns}")
    fi

    # E2E harness support (Plan 302b): forward an operator-set NYIA_E2E_EXEC into the container.
    # This is INERT on published images — they carry no hook that reads it (Plan 302b reverted the
    # 302a seam). It only does anything against a LOCAL test overlay (tests/e2e/overlay/) whose
    # provider shim reads it. Host-operator-ONLY: a project cannot set it (Plan 310's creds allowlist
    # rejects NYIA_*), so it stays unreachable by untrusted repos even on the overlay image.
    [[ -n "${NYIA_E2E_EXEC:-}" ]] && docker_env_args+=(-e NYIA_E2E_EXEC="$NYIA_E2E_EXEC")

    # Plan 313a: headless mesh reviewer — forward the worker flag + bounds on the NORMAL launch path so
    # unified-entrypoint.sh branches into mesh_inbox_worker_loop instead of the interactive session. nyia's
    # OWN fixed control vars (gated on the human-typed --mesh-worker; numeric-validated at parse), never
    # the untrusted creds/env passthrough.
    # Only allocate a TTY when one actually exists — a non-interactive harness / CI has none, and
    # `docker run -t` there fails with "the input device is not a TTY". Interactive use still gets -it.
    local tty_args=(-i)
    [[ -t 0 && -t 1 ]] && tty_args=(-it)

    # Plan 313f R8: --reviewer OWNS enablement. The single variable NYIA_MESH_ENABLED=1 reaches the
    # principal AND every peer it launches — resolved host-side (the launcher sets it in this process'
    # environment), never read from the project mount. 313b/313c key their behaviour on it.
    [[ "${NYIA_MESH_ENABLED:-}" == "1" ]] && docker_env_args+=(-e NYIA_MESH_ENABLED=1)
    # The reviewers that ACTUALLY came up, for the session's nyia-mesh MCP door (mesh-mcp-config.sh): it may
    # only address a peer named here. Set by launch_mesh_reviewers from the launcher's own registry —
    # host memory, never the mount — and shape-checked before it reaches the argv.
    if [[ "${NYIA_MESH_ENABLED:-}" == "1" && "${NYIA_MESH_REVIEWERS:-}" =~ ^[a-z][a-z0-9-]*(\ [a-z][a-z0-9-]*)*$ ]]; then
        docker_env_args+=(-e NYIA_MESH_REVIEWERS="$NYIA_MESH_REVIEWERS")
    fi
    # Plan 315: set by launch_mesh_reviewers only once the sentinel answered READY on its own pipe.
    [[ "${NYIA_MESH_ENABLED:-}" == "1" && "${NYIA_MESH_PLAN_SENTINEL:-}" == "1" ]] && docker_env_args+=(-e NYIA_MESH_PLAN_SENTINEL=1)

    # Plan 393 R9: the image that really runs (after the pull, egress and fallback selection). Checked
    # before the mesh block, so a refused reviewer launch never mints a signing key or opens its fd.
    if ! nyia_image_session_capability "$full_image_name" "$NYIA_SESSION_CONFIG_REQUIRED" "$assistant_cli"; then
        cleanup_env_file
        _nyia_cutoff_unlock
        return 1
    fi
    # Plan 386: an unattended run needs the resolved mode to be full, an image that knows the feature (the
    # label; --force-old-image never applies), and hands the box its two validated values.
    if [[ -n "${NYIA_RUN_SKILL_CLI:-}" ]]; then
        if ! nyia_run_command_mode_ok || ! nyia_run_image_ok "$full_image_name"; then
            cleanup_env_file
            _nyia_cutoff_unlock
            return 1
        fi
        docker_env_args+=(-e "NYIA_RUN_SKILL=$NYIA_RUN_SKILL_CLI" -e "NYIA_RUN_PLAN=$NYIA_RUN_PLAN_CLI")
    fi
    # Plan 389 OWNER-5: one warning when this CLI version is not the one the protected list was checked on.
    nyia_pc_version_check "$full_image_name" "$assistant_cli"

    # Plan 439 R1: a SCREEN container leaves the session path here: same image, credential gate,
    # login directory and secrets file as a peer, then its own hardened argv with no project at all.
    local _screen
    _screen=$(_mesh_screen_role) || { cleanup_env_file; _nyia_cutoff_unlock; return 1; }
    if [[ -n "$_screen" ]]; then
        _mesh_worker_image_identity_check "$full_image_name" "$assistant_cli" || { local _irc=$?; cleanup_env_file; _nyia_cutoff_unlock; return "$_irc"; }
        local _src=0 _w
        # Plan 441 R6: under restrict-local the screen's firewall gets this launch's host-built allowlist,
        # the one setup_egress_for_launch put in docker_env_args for a peer (absent = not set: refused).
        unset NYIA_SCREEN_EGRESS_ALLOWLIST
        for _w in ${docker_env_args[@]+"${docker_env_args[@]}"}; do
            if [[ "$_w" == NYIA_EGRESS_ALLOWLIST=* ]]; then NYIA_SCREEN_EGRESS_ALLOWLIST="${_w#NYIA_EGRESS_ALLOWLIST=}"; fi
        done
        _mesh_screen_launch "$_screen" "$full_image_name" "$assistant_cli" "$container_name" "$project_path" \
            "$container_path" "$global_config_dir" "$env_file" sandbox_security_args || _src=$?
        cleanup_env_file
        _nyia_cutoff_unlock
        return "$_src"
    fi

    local _mesh_stdin_fd=""
    if [[ "${MESH_WORKER:-false}" == "true" ]]; then
        # Build identity (A3): a worker whose image carries other mesh code than this host would sign
        # and file reviews in a format the host may not read. Refused here, before a key exists; an
        # attached reviewer's refusal reaches the human through the launcher's "did not come up" report.
        _mesh_worker_image_identity_check "$full_image_name" "$assistant_cli" || { local _irc=$?; _nyia_cutoff_unlock; return "$_irc"; }
        docker_env_args+=(-e NYIA_MESH_WORKER=1)
        _mesh_judge_codex_mount "$assistant_cli" docker_env_args
        [[ -n "${MESH_MAX_TASKS:-}" ]]   && docker_env_args+=(-e MESH_MAX_TASKS="${MESH_MAX_TASKS}")
        [[ -n "${MESH_MAX_MINUTES:-}" ]] && docker_env_args+=(-e MESH_MAX_MINUTES="${MESH_MAX_MINUTES}")
        # The idle bound, when the launcher (or the human) set one. Digits only; the worker clamps it
        # to its own ceiling, so this can lengthen the wait up to that ceiling and no further.
        [[ "${MESH_IDLE_SECONDS:-}" =~ ^[0-9]{1,5}$ ]] && docker_env_args+=(-e MESH_IDLE_SECONDS="${MESH_IDLE_SECONDS}")
        # Plan 381: an attached reviewer starts a new bounded run whenever one ends cleanly, so it lives as
        # long as the session; the launcher's teardown stops it. A hand-launched worker keeps one run.
        _mesh_worker_is_attached_peer && docker_env_args+=(-e NYIA_MESH_ATTACHED=1)
        # Plan 444 R4: an attached reviewer's screen model (its reader kind), as the launcher resolved it.
        _mesh_screen_model_env_args || { _nyia_cutoff_unlock; return 1; }

        # Mechanism #7's KEY CHANNEL (Plan 313f R10; 313f/decisions.md
        # D-20261005-KEY-CROSSES-ON-STDIN). The per-run signing key crosses into the container on its
        # STDIN, because that is the only channel that works: measured on the VM, an env var is
        # recoverable by any child via /proc/$PPID/environ, a bind mount is readable by every peer, a
        # fresh tmpfs is empty, and a docker secret needs Swarm. Only the FLAG travels in the
        # environment; the key itself never does.
        #
        # The key is produced by `printf` inside a process substitution — a bash BUILTIN, so the
        # subshell never execs and there is no argv for anyone to read. Verified by scanning every
        # readable /proc/*/cmdline and /proc/*/environ while the descriptor was open: zero hits.
        local _mesh_key _mesh_run_id
        if _mesh_key=$(_nyia_mesh_generate_run_key); then
            exec {_mesh_stdin_fd}< <(printf '%s\n' "$_mesh_key")
            # RECORD THE KEY SO A VERIFIER CAN EXIST (Plan 313f R10 + lib/mesh.sh keystore).
            #
            # Dropping our only copy here — which is what this did at first — made the signature
            # WRITE-ONLY: the container that signed was the only process that could ever verify, so a
            # human reading the artifact had no way to confirm provenance, which is the entire claim
            # mechanism #7 makes. The key goes to a 0600 file in a 0700 directory under
            # $XDG_RUNTIME_DIR (or TMPDIR), deliberately NOT on the project mount — that is the
            # untrusted surface every peer shares, and a key there is a key for everyone.
            _mesh_run_id="$(date -u +%Y%m%dT%H%M%SZ)-$$"
            # mesh.sh is not part of the normal launch path, so load it here — both layouts, matching
            # the convention used for input-validation.sh and migration-compat.sh above.
            if ! declare -f mesh_keystore_put >/dev/null 2>&1; then
                # shellcheck disable=SC1090
                source "$script_dir/../lib/mesh.sh" 2>/dev/null \
                    || source "$HOME/.local/lib/nyiakeeper/mesh.sh" 2>/dev/null || true
            fi
            if declare -f mesh_keystore_put >/dev/null 2>&1 \
               && mesh_keystore_put "$_mesh_run_id" "$assistant_cli" "$_mesh_key"; then
                docker_env_args+=(-e NYIA_MESH_RUN_ID="$_mesh_run_id")
            else
                _mesh_worker_key_failure "could not record the verification key — reviews would be signed but UNVERIFIABLE" \
                    || { exec {_mesh_stdin_fd}<&-; _nyia_cutoff_unlock; return 1; }
            fi
            _mesh_key=""                       # now drop our in-memory copy
            docker_env_args+=(-e NYIA_MESH_EXPECT_KEY=1)
            # Never -t here: a TTY would swallow the piped key, and a headless worker has no use for one.
            tty_args=(-i)
        else
            _mesh_worker_key_failure "could not generate a run key — the worker would run UNSIGNED" || { _nyia_cutoff_unlock; return 1; }
        fi
        # Reaches mesh.sh in the container, which then refuses to publish a round it could not sign.
        [[ "${NYIA_MESH_REQUIRE_PROVENANCE:-}" == "1" ]] && docker_env_args+=(-e NYIA_MESH_REQUIRE_PROVENANCE=1)
    fi

    # (tty_args is declared above the mesh block, which may force -i for the key channel.)

    # Plan 439 R23: a reviewer peer gets the project READ-ONLY (every bind of it), and its per-project
    # data directory read-only too: reviews go back through the spool, so it has nothing to write in
    # either, and neither is a way to place a file where the main session reads it.
    local _data_mode=rw
    if [[ "${MESH_WORKER:-false}" == "true" ]]; then
        if ! _mesh_readonly_binds VOLUME_ARGS; then
            print_error "mesh worker: the project mounts could not all be made read-only - refusing to start a reviewer that could write into the project"
            cleanup_env_file
            _nyia_cutoff_unlock
            return 1
        fi
        _data_mode=ro
    fi

    # Plan 369a: the split spool. Only when --reviewer provisioned it (host env, never the mount): this
    # container's role mounts, then a backstop over EVERY mount source of this launch.
    local -a _spool_args=()
    if [[ "${NYIA_MESH_ENABLED:-}" == "1" && -n "${NYIA_MESH_SPOOL_ROOT:-}" ]]; then
        _mesh_spool_role_args _spool_args "$assistant_cli" || { _nyia_cutoff_unlock; return 1; }
        # Plan 439 R3: the ROLE backstop. The spool binds of the final argv must be exactly the row of
        # this container's role, mode included, whatever built the other mounts.
        if [[ "${MESH_WORKER:-false}" == "true" ]]; then
            reviewer_spool_role_backstop "$NYIA_MESH_SPOOL_ROOT" reviewer "$assistant_cli" "$assistant_cli" \
                "${VOLUME_ARGS[@]}" -v "$project_data_dir:/data:$_data_mode" "${NYIA_CFG_MOUNT_ARGS[@]}" "${_spool_args[@]}" || { _nyia_cutoff_unlock; return 1; }
        else
            reviewer_spool_role_backstop "$NYIA_MESH_SPOOL_ROOT" session "" "${NYIA_MESH_REVIEWERS:-}" \
                "${VOLUME_ARGS[@]}" -v "$project_data_dir:/data:$_data_mode" "${NYIA_CFG_MOUNT_ARGS[@]}" "${_spool_args[@]}" || { _nyia_cutoff_unlock; return 1; }
        fi
    fi

    # Plan 459 R12: no writable mount of THIS launch (plain launches too) may contain the cached T3 folder or
    # the web state; then, for --web only, the T3 folder, state dir and policy are prepared and checked.
    local _web_home _web_hash
    _web_home="$(get_nyiakeeper_home)"
    if ! nyia_web_alias_check "$_web_home" "${VOLUME_ARGS[@]}" -v "$project_data_dir:/data:$_data_mode" \
            "${NYIA_CFG_MOUNT_ARGS[@]}" "${_spool_args[@]}"; then
        cleanup_env_file
        _nyia_cutoff_unlock
        return 1
    fi
    # Plan 386: the final mount list is known. The skills the session will load are compared with the shipped
    # ones in the directory that is mounted (one variable for both), and the Nyia installation is not inside
    # any writable mount.
    if [[ -n "${NYIA_RUN_SKILL_CLI:-}" ]]; then
        local _run_held
        if ! _run_held=$(nyia_run_skills_source "$global_config_dir") \
           || ! nyia_run_skills_verify "$global_config_dir" \
           || ! nyia_run_mount_ok "$_run_held" "${VOLUME_ARGS[@]}" -v "$project_data_dir:/data:$_data_mode" "${NYIA_CFG_MOUNT_ARGS[@]}" "${_spool_args[@]}" \
           || ! nyia_run_mounts_ok "${VOLUME_ARGS[@]}" -v "$project_data_dir:/data:$_data_mode" "${NYIA_CFG_MOUNT_ARGS[@]}" "${_spool_args[@]}"; then
            cleanup_env_file
            _nyia_cutoff_unlock
            return 1
        fi
    fi
    local -a _web_run_args=()
    if [[ "$_web_on" == "true" ]]; then
        # An image below the web contract would ignore NYIA_WEB and start claude without the UI: refuse first.
        if ! nyia_web_image_ok "$full_image_name"; then
            cleanup_env_file
            _nyia_cutoff_unlock
            return 1
        fi
        _web_hash="$(get_project_hash "$project_path")"
        # Plan 464 R2: the same member list as NYIA_WORKSPACE_REPO_CPATHS of the terminal launch
        local -a _web_members=()
        if [[ "${WORKSPACE_MODE:-false}" == "true" && ${#WORKSPACE_REPOS[@]} -gt 0 ]]; then
            mapfile -t _web_members < <(nyia_workspace_member_cpaths)
        fi
        if ! nyia_web_prepare "$_web_home" "$_web_hash" "${NYIA_COMMAND_MODE:-safe}" "$container_path" "" "$assistant_cli" \
                "${WORKSPACE_MODE:-false}" "${_web_members[@]}" \
           || ! _nyia_web_between_hook \
           || ! nyia_web_recheck "$_web_home" "$_web_hash"; then
            nyia_web_cleanup
            cleanup_env_file
            _nyia_cutoff_unlock
            return 1
        fi
        # The alias check again, now that the web mounts exist (they must not sit under a writable mount).
        if ! nyia_web_alias_check "$_web_home" "${VOLUME_ARGS[@]}" -v "$project_data_dir:/data:$_data_mode" \
                "${NYIA_CFG_MOUNT_ARGS[@]}" "${_spool_args[@]}"; then
            nyia_web_cleanup; cleanup_env_file; _nyia_cutoff_unlock
            return 1
        fi
        _web_run_args=("${NYIA_WEB_RUN_ARGS[@]}")
        print_status "Web UI: T3 Code ${NYIA_WEB_T3_VERSION} on http://127.0.0.1:${NYIA_WEB_PORT} (this computer only; \`nyia web\` shows it again). A browser you already paired opens that address directly. For a new browser, a one-time pairing link is printed next."
        print_info "--web runs the normal start-up and the ${assistant_cli} terminal session; T3 runs beside it in the same container and stops when ${assistant_cli} exits."
        print_info "Not signed in yet? Run a plain nyia-${assistant_cli} once and sign in, then start --web again."
    fi

    # Plan 373 R3-MF1: Docker resolves each bind source now; re-check them all (fail closed).
    if ! nyia_recheck_mount_sources "$project_data_dir" "$global_config_dir" \
       || ! nyia_pc_recheck "$global_config_dir" "$project_data_dir" "$global_config_dir" \
       || ! nyia_ps_recheck "$global_config_dir" "$project_data_dir" "$global_config_dir" \
       || ! nyia_addon_recheck "$project_path" "$project_data_dir" "$global_config_dir"; then
        nyia_audit_refusal mount-recheck   # Plan 461
        [[ "$_web_on" == "true" ]] && nyia_web_cleanup
        cleanup_env_file
        _nyia_cutoff_unlock
        return 1
    fi

    # Plan 461: the launch-start record, before the session starts; --require-audit refuses here when a mount
    # reaches the audit data. Any other audit trouble is one warning line and the launch goes on.
    if [[ "${MESH_WORKER:-false}" != "true" ]]; then
        # shellcheck disable=SC2034  # these four are read by lib/audit-record.sh
        { NYIA_AUDIT_NETWORK="${NYIA_EFFECTIVE_EGRESS_POLICY:-off}"; NYIA_AUDIT_COMMAND_MODE="${NYIA_COMMAND_MODE:-safe}"
          NYIA_AUDIT_REVIEWER="${MESH_REVIEWERS:+${MESH_REVIEWERS// /+}}"; NYIA_AUDIT_SCREENS="${NYIA_MESH_PLAN_SENTINEL:+on}"; }
        if ! nyia_audit_session_start "$assistant_cli" "$project_path" "$full_image_name" "${VOLUME_ARGS[@]}" \
                "${NYIA_CFG_MOUNT_ARGS[@]}" "${_spool_args[@]}" "${_web_run_args[@]}" -v "$project_data_dir":/data; then
            [[ "$_web_on" == "true" ]] && nyia_web_cleanup
            cleanup_env_file
            _nyia_cutoff_unlock
            return 76
        fi
    fi

    # Plan 386: every refusal is behind us. The principal phase of the deadline starts here (or the deadline
    # is over: teardown and exit 72); the container carries its launch-specific name.
    if [[ -n "${NYIA_RUN_SKILL_CLI:-}" ]]; then
        nyia_run_principal_begin "$container_name" || { nyia_audit_session_end 72; nyia_run_expire_startup; }
    fi
    local _drc=0                     # Plan 337: capture the container rc; post-session work must still run
    # Plan 421: a mesh worker is a reviewer (refused by nyia restart), anything else a session.
    if [[ "${MESH_WORKER:-false}" == "true" ]]; then
        nyia_container_label_args reviewer "$assistant_cli" "$project_path" "$assistant_cli"
    else
        nyia_container_label_args session "$assistant_cli" "$project_path"
    fi
    # Plan 456 R1: the end check asks Docker whether this container still exists (detach, killed client).
    declare -F nyia_ws_rwl_note_container >/dev/null 2>&1 && nyia_ws_rwl_note_container "$container_name"
    # Plan 450 R5-MF1: the history-cutoff lock is held until Docker lists this container (binds resolved).
    declare -F nyia_gh_lock_release_when_up >/dev/null 2>&1 && nyia_gh_lock_release_when_up "$container_name"
    # The argv is built once (Plan 386) so the unattended run can start the same client in the background and
    # know its pid; every other launch runs it in the foreground exactly as before.
    # shellcheck disable=SC2207  # word splitting wanted: these functions print docker options
    local -a _docker_run_cmd=(docker run "${tty_args[@]}" --rm \
        $(get_docker_network_args) \
        $(get_docker_user_args) \
        $(get_container_hardening_args) \
        $(get_egress_security_args) \
        "${shm_args[@]}" \
        "${sandbox_security_args[@]}" \
        -w "$container_path" \
        "${VOLUME_ARGS[@]}" \
        -v "$project_data_dir":/data:"$_data_mode" \
        "${NYIA_CFG_MOUNT_ARGS[@]}" \
        "${_spool_args[@]}" \
        "${_web_run_args[@]}" \
        "${docker_env_args[@]}" \
        "${NYIA_LABEL_ARGS[@]}" \
        $(nyia_local_only_pull_args) \
        --name "$container_name" \
        "$full_image_name" "${final_args[@]}")
    # Plan 484 R1/R2: under Herdr the docker client gets the agent's name in ITS environment (never a docker
    # argument). The unattended run is not interactive and a mesh worker is headless: both get none.
    local _herdr_name=""
    if [[ -z "${NYIA_RUN_SKILL_CLI:-}" && "${MESH_WORKER:-false}" != "true" ]] \
        && nyia_herdr_active; then
        _herdr_name=$(nyia_herdr_agent_name "$assistant_cli")
    fi
    if [[ -n "${NYIA_RUN_SKILL_CLI:-}" ]]; then
        "${_docker_run_cmd[@]}" <&"${_mesh_stdin_fd:-0}" &
        nyia_run_principal_wait "$!"
        _drc="$NYIA_RUN_CLIENT_RC"
    elif declare -F reviewer_session_note >/dev/null 2>&1 && reviewer_session_note "$container_name"; then
        # Plan 482: a --reviewer launch. Bash runs a trap only after a foreground command returns, so a HUP or
        # TERM to the launcher waited for the client (hours). In the background, `wait` returns at once on a
        # trapped signal and the teardown stops the container by name. Two facts of bash, both measured:
        # (1) a background job of a non-interactive shell gets /dev/null as stdin unless the redirect is on
        # the `( ... ) &` ITSELF (inside the subshell the copy comes from the already-replaced fd 0, and
        # `docker run -it` then dies with "the input device is not a TTY"); (2) `trap - INT QUIT` is
        # defensive (an async subshell starts with them at default; a plain `cmd &` would have them ignored).
        ( trap - INT QUIT; [[ -z "$_herdr_name" ]] || export HERDR_AGENT="$_herdr_name"; "${_docker_run_cmd[@]}" ) <&"${_mesh_stdin_fd:-0}" &
        local _rv_cpid=$!
        wait "$_rv_cpid" || _drc=$?
        # `wait` also returns when a trapped signal's handler came back (status 128+n): wait again while the client
        # runs. No recovery for a client that ended DURING the handler: bash itself loses that status at random
        # (measured: 5.3.9 answers 127, 5.2.15 answers -1). Every handler of this launch exits, so none is needed.
        while kill -0 "$_rv_cpid" 2>/dev/null; do
            _drc=0; wait "$_rv_cpid" || _drc=$?
        done
        reviewer_session_done
    else
        nyia_herdr_run_client "$_herdr_name" "${_docker_run_cmd[@]}" <&"${_mesh_stdin_fd:-0}" || _drc=$?
    fi
    [[ "${MESH_WORKER:-false}" == "true" ]] || nyia_audit_session_end "$_drc"   # Plan 461: the launch-end record
    [[ "$_web_on" == "true" ]] && nyia_web_cleanup
    declare -F nyia_gh_lock_release >/dev/null 2>&1 && nyia_gh_lock_release
    # Plan 409 R2: the secrets go right after docker run returns, before any session-end check.
    nyia_env_file_cleanup || true
    # Plan 456 R3-MF1: the --reviewer peers are torn down BEFORE the end check (idempotent: the callers and
    # the cleanup chain call it again), so a path a peer wrote before then is named.
    declare -f reviewer_teardown >/dev/null 2>&1 && reviewer_teardown
    declare -F nyia_ws_rwl_post_session >/dev/null 2>&1 && nyia_ws_rwl_post_session   # Plan 452 R6
    declare -F nyia_cos_view_cleanup >/dev/null 2>&1 && nyia_cos_view_cleanup   # Plan 496: the chief-of-staff member copy

    # Cleanup + inventory regen immediately after Docker run, whatever the rc (Plan 337)
    nyia_pc_session_end "$assistant_cli" "$global_config_dir"
    # Plan 386: the outcome word and the launcher's exit code come from the client's status and the timeout
    # flag only; the status line is set before finish_container_session writes the file.
    if [[ -n "${NYIA_RUN_SKILL_CLI:-}" ]]; then
        nyia_run_outcome "$_drc" "$project_path"
        _drc="$NYIA_RUN_EXIT"
        finish_container_session "$project_path" "$_drc" || _drc=$?
        nyia_run_end
        return "$_drc"
    fi
    finish_container_session "$project_path" "$_drc"
}

# Run interactive login using the assistant container
# Arguments:
#   $1 - Assistant CLI command
#   $2 - Base image name
#   $3 - Dockerfile path
#   $4 - Config directory name for credentials
#   $5 - Authentication method (e.g. device_code, chatgpt_signin)
#   $6 - Dev mode flag (true/false)
# Helper to set up API key for team plan users
# nyia_save_vibe_key <file> <key> — add the key to the config file, private (mode 600) before the key is in it.
nyia_save_vibe_key() {
    local file="$1" key="$2"
    if [[ -f "$file" ]]; then
        chmod 600 -- "$file" || return 1
        printf '\n# Added by nyia-vibe on %s\n' "$(date +%Y-%m-%d)" >> "$file" || return 1
    else
        ( umask 077; : > "$file" ) || return 1
    fi
    printf 'MISTRAL_API_KEY="%s"\n' "$key" >> "$file"
}

set_api_key_helper() {
    local assistant_name="$1"
    local assistant_cli="$2"
    
    echo "🔑 OpenAI API Key Setup for $assistant_name"
    echo ""
    echo "ℹ️  This helper extracts API key from your codex login for team plan users."
    echo ""
    
    # Check if already exported
    local existing_key; existing_key="$(nyia_cred_value OPENAI_API_KEY)"
    if [[ -n "$existing_key" ]]; then
        print_success "OPENAI_API_KEY is already set"
        return 0
    fi
    
    # Look for auth.json from codex login — same profile-resolved dir login wrote to.
    local nyia_home; nyia_home="$(get_nyiakeeper_home)" || true
    local active_profile auth_dir
    active_profile="$(resolve_active_profile)"
    if ! auth_dir="$(resolve_assistant_auth_dir "$nyia_home" "$assistant_cli" "$active_profile")"; then
        return 1
    fi
    local auth_file="$auth_dir/auth.json"

    if [[ ! -f "$auth_file" ]]; then
        print_error "No auth.json found. Please run: $assistant_name --login first"
        return 1
    fi
    
    print_status "Found auth.json, extracting API key..."
    
    # Extract API key from auth.json
    local api_key; api_key="$(grep -o '"OPENAI_API_KEY": "[^"]*"' "$auth_file" | cut -d'"' -f4)" || true
    
    if [[ -z "$api_key" ]]; then
        print_error "No OPENAI_API_KEY found in auth.json"
        print_info "Your account might be Plus/Pro (no API key needed)"
        print_info "Try running: $assistant_name \"test prompt\" directly"
        return 1
    fi
    
    if [[ ! "$api_key" =~ ^sk- ]]; then
        print_warning "The extracted key does not look like an API key (it does not start with sk-)"
    fi
    
    # WHY no export and no key on the screen: this helper ends before any launch, so it cannot set the key for the
    # user's shell, and a printed key stays in the terminal's history (Plan 509 R14).
    echo ""
    print_success "Your login holds an API key. Nothing is set yet."
    echo ""
    print_info "💡 To use it, add this line to ~/.bashrc or ~/.zshrc, then open a new terminal (the key itself is not shown):"
    printf '   export OPENAI_API_KEY="$(sed -n '"'"'s/.*"OPENAI_API_KEY"[[:space:]]*:[[:space:]]*"\([^"]*\)".*/\\1/p'"'"' %q)"\n' "$auth_file"
    if [[ "$assistant_cli" == "codex" ]]; then
        # Plan 408: under the default AUTH_METHOD="chatgpt_signin" the key is withheld from the box.
        local codex_conf; codex_conf="$(resolve_assistant_config_file "$nyia_home" codex "$active_profile")" || codex_conf="codex.conf"
        print_info "   and set AUTH_METHOD=\"api_key\" in $codex_conf: with the default chatgpt_signin the key is withheld from the box"
    fi
    echo ""
    print_warning "⚠️  BILLING: Team plan usage will be charged at API rates"
    print_info "📊 Monitor usage: https://platform.openai.com/usage"
    echo ""
    print_info "🧪 Test with: $assistant_name \"hello world\""
    
    return 0
}

# login_command_words <cli> — sets NYIA_LOGIN_WORDS to what the login container runs, one word per
# element (a help text is ONE word after echo). Plan 499 R3: the one place that knows it. It must not come
# from docker/<cli>/<cli>-hooks.sh: sourcing that on the host ran a file of the current directory.
login_command_words() {
    case "$1" in
        claude) NYIA_LOGIN_WORDS=(claude /quit) ;;
        # "codex login": the codex CLI has no "codex auth".
        codex) NYIA_LOGIN_WORDS=(codex login) ;;
        opencode) NYIA_LOGIN_WORDS=(echo "OpenCode configures automatically from environment variables (OPENAI_API_KEY, ANTHROPIC_API_KEY). Run opencode to start.") ;;
        opencodev2) NYIA_LOGIN_WORDS=(echo "OpenCode V2: API keys come from your environment (OPENAI_API_KEY, ANTHROPIC_API_KEY). For an account login, start nyia-opencodev2 in a project and run /connect (or opencode auth login): Nyia shares it with your other projects.") ;;
        vibe) NYIA_LOGIN_WORDS=(echo "Set MISTRAL_API_KEY environment variable. Get key at https://console.mistral.ai/api-keys") ;;
        *) NYIA_LOGIN_WORDS=(); print_error "No login command is known for assistant '$1'"; return 1 ;;
    esac
}

login_assistant() {
    local assistant_cli="$1"
    local base_image_name="$2"
    local dockerfile_path="$3"
    local config_dir_name="$4"
    local auth_method="$5"
    local shell_mode="${6:-false}"
    local docker_image="${7:-}"

    # Plan 318: Docker preflight parity. The --login path exits before check_requirements_fast
    # (run-path only), so guard here — BEFORE any docker call — or a missing CLI / dead daemon
    # surfaces as a raw "docker: command not found" + misleading "Failed to pull image" instead of
    # the friendly install/daemon message. Docker-ONLY (login stays project-agnostic: no git/dir
    # checks). --skip-checks bypasses (same escape hatch as run); a bypass never fakes success — a
    # later docker failure still surfaces non-zero.
    if [[ "${SKIP_CHECKS:-false}" != "true" ]] && ! ensure_docker_ready; then
        return 1
    fi

    local nyia_home; nyia_home="$(get_nyiakeeper_home)" || true
    # Resolve the auth dir through the active profile (Plan 286). DEFAULT profile
    # returns the legacy "$nyia_home/$assistant_cli" path unchanged (BC). A bad
    # profile name fails closed — never silently fall back to another account.
    local active_profile
    active_profile="$(resolve_active_profile)"
    local global_config_dir
    if ! global_config_dir="$(resolve_assistant_auth_dir "$nyia_home" "$assistant_cli" "$active_profile")"; then
        return 1
    fi
    # Plan 389: before the hook gate, which then reads the protected copy the login container will see.
    nyia_pc_launch_prepare "$assistant_cli" "$global_config_dir" "$nyia_home" || return 1
    nyia_assistant_hook_gate_shared "$assistant_cli" "$global_config_dir" || return $?
    # Show which profile/account this login targets (Plan 289; silent for default).
    print_active_profile_banner "$nyia_home" "$active_profile" || true
    mkdir -p "$global_config_dir"

    # Backup config before login (protects against corruption). The project (cwd or --path) is
    # passed so the lock lands in the same run dir as a launch from there (off that mount).
    backup_assistant_config "$global_config_dir" "${PROJECT_PATH:-}"

    # Propagate user skills and agents from central directory to assistant config
    propagate_user_skills "$assistant_cli" "$nyia_home"
    propagate_user_agents "$assistant_cli" "$nyia_home"

    # Propagate team skills and agents (team < user — the user's own version wins, Plan 522)
    local team_dir
    team_dir=$(resolve_team_dir)
    if [[ -n "$team_dir" ]]; then
        propagate_team_skills "$assistant_cli" "$team_dir" "$nyia_home"
        propagate_team_agents "$assistant_cli" "$team_dir" "$nyia_home"
    fi

    # Check if already authenticated (unless --force used).
    if [[ "${FORCE_LOGIN:-false}" != "true" ]]; then
        if [[ "$assistant_cli" == "claude" ]] && \
             check_credentials "$assistant_cli" "$global_config_dir" "$config_dir_name" "$API_KEY_ENV"; then
            # Plan 274: file presence is not proof of valid auth. Report the files
            # as found-but-unverified and steer 401 users to forced reauth instead
            # of claiming "already authenticated".
            print_info "🔎 Claude credential files found, but not verified."
            print_info "📁 Config directory: $global_config_dir"
            if [[ -f "$global_config_dir/.credentials.json" ]]; then
                print_info "📁 Credentials: Found (not verified)"
            fi
            echo ""
            print_info "💡 If Claude reports 'API Error: 401 Invalid authentication credentials',"
            print_info "   refresh your login with:"
            print_info "   nyia-claude --login --force"
            return 0
        elif check_credentials "$assistant_cli" "$global_config_dir" "$config_dir_name" "$API_KEY_ENV"; then
            print_success "✅ $assistant_cli is already authenticated"
            print_info "📁 Config directory: $global_config_dir"

            # Show file status
            if [[ -f "$global_config_dir/.credentials.json" ]]; then
                print_info "📁 Credentials: Found"
            fi
            if [[ -f "$global_config_dir/.claude.json" ]]; then
                print_info "📁 Settings: Found"
            fi

            echo ""
            print_info "💡 No login needed. To force re-authentication:"
            print_info "   nyia-$assistant_cli --login --force"
            return 0
        fi
    else
        print_info "🔄 Force login requested - proceeding with re-authentication"
        if [[ "$assistant_cli" == "claude" ]]; then
            if ! prepare_claude_force_login_backup "$global_config_dir"; then
                return 1
            fi
        fi
    fi

    # If credentials were missing (not force mode), show login start message
    if [[ "${FORCE_LOGIN:-false}" != "true" ]]; then
        print_credential_failure_message "$assistant_cli" "login"
    fi

    # Select Docker image to use
    local full_image_name
    if ! full_image_name=$(select_docker_image "$base_image_name" "$docker_image"); then
        print_error "Failed to select Docker image for login"
        exit 1
    fi

    # Login overrides the entrypoint with bash, so the egress root-init never runs — an
    # egress image here would be a ROOT shell on Docker Desktop. Refuse it. (Plan 283 M4)
    if is_egress_image "$full_image_name"; then
        print_error "Login cannot use an egress-hardened image (it would bypass the firewall + run as root)."
        exit 1
    fi

    # A local dev image (nyiakeeper/<name>:dev-<branch>) is only produced by @DEV_BUILD; it
    # can be stale relative to the current branch state, with no other signal that login is
    # running against it. Advisory only — never blocks, never changes which image is used, and
    # is naturally inert in the runtime edition, which resolves a registry ref rather than a local
    # dev image. (Until Plan 346 this comment claimed the runtime "always resolves a :<version>
    # tag" — it never did: the tag came from the CHANNEL. It does now, for installs at or after
    # NYIA_PINNING_EPOCH, but older installs still resolve the channel tag.)
    # Prints only the image tag, never a secret. (Plan 305 / 275 hygiene)
    if [[ "$full_image_name" == *:dev-* ]]; then
        print_warning "Login is using local dev image '$full_image_name' — it may be stale; rebuild with --build if auth behaves unexpectedly."
    fi

    # Check if the selected image exists (with registry pull retry on inspect failure)
    if ! docker image inspect "$full_image_name" >/dev/null 2>&1; then
        # Inspect failed — try pulling if it looks like a registry image (macOS Docker Desktop compat)
        if is_registry_image "$full_image_name"; then
            # Plan 346: this presence/pull block runs BEFORE run_docker_container and hard-exits
            # below, so the fallback has to happen HERE. Handling it only in run_docker_container
            # left it unreachable on the primary launch path — a pruned pinned image exited 1
            # instead of falling back (code review MF-1/MF-3).
            local _rf_rc=0
            resolve_or_fallback_nyia_image "$full_image_name" || _rf_rc=$?
            if [[ "$_rf_rc" -eq 10 ]]; then
                nyia_warn_image_fallback_once "$full_image_name" "$NYIA_RESOLVED_IMAGE"
                full_image_name="$NYIA_RESOLVED_IMAGE"
                print_status "Image not found locally, pulling from registry (this may take a few minutes)..."
                docker pull "$full_image_name" 2>/dev/null || true
            elif [[ "$_rf_rc" -ne 0 ]]; then
                print_warning "Could not fetch $full_image_name: ${NYIA_RESOLVE_ERROR:-(no detail)}"
            fi
        fi
    fi
    if ! docker image inspect "$full_image_name" >/dev/null 2>&1; then
        print_status "Image not found: $full_image_name"
        if nyia_selection_is_local_only; then
            # Plan 437 R4: a custom selection is a local image; it is never fetched.
            print_error "Custom image not found locally: $full_image_name"
            exit 1
        fi
        # A checkout runs the build above first: an image that is there now is not pulled over.
        if ! docker image inspect "$full_image_name" >/dev/null 2>&1; then
            nyia_refuse_short_pull "$full_image_name" && exit 1
            print_status "Pulling image from registry for login..."
            if ! docker pull "$full_image_name"; then
                print_error "Failed to pull image: $full_image_name"
                exit 1
            fi
        fi
    fi

    local -a login_cmd
    login_command_words "$assistant_cli" || return 1
    login_cmd=("${NYIA_LOGIN_WORDS[@]}")
    # Plan 455: the size only; no word of the command is printed.
    print_verbose "Login command: $(nyia_debug_cmd_shape "${login_cmd[@]}")"
    # Plan 274: normalize a stale Claude device_code config to a supported mode
    # before building the login command, so `claude /quit` never receives an
    # unsupported `--device-code` flag.
    auth_method="$(normalize_claude_auth_method "$assistant_cli" "$auth_method")"

    case "$auth_method" in
        device_code)
            # Plan 274: only append the generic --device-code flag for providers
            # whose login CLI actually supports it. No current provider does, so
            # this guards against stale configs producing unsupported commands.
            if provider_supports_device_code_flag "$assistant_cli"; then
                login_cmd+=("--device-code")
            else
                print_verbose "Skipping --device-code: not supported by $assistant_cli login command"
            fi
            ;;
        token_setup)
            # Claude setup-token doesn't require additional flags
            ;;
        chatgpt_signin)
            if uses_docker_desktop; then
                # Docker Desktop (macOS/WSL2): OAuth callback can't reach container.
                # Codex binds callback server to 127.0.0.1:1455 (loopback only).
                # Docker port forwarding routes to the container's bridge IP, not loopback.
                # --device-auth uses URL + code polling instead (no callback server needed).
                login_cmd+=("--device-auth")
                print_info "Using device code authentication (Docker Desktop detected)"
                print_info "Prerequisite: enable 'Device code login' in your ChatGPT security settings"
                print_info "  Personal: ChatGPT Settings > Security"
                print_info "  Workspace: Ask your admin to enable in workspace permissions"
                print_info "  Docs: https://developers.openai.com/codex/auth/"
            fi
            ;;

    esac

    print_status "Starting $assistant_cli authentication..."
    
    # Warning about account types and billing
    if [[ "$assistant_cli" == "codex" ]]; then
        echo ""
        print_warning "⚠️  IMPORTANT: After login, you may need to export the API key:"
        echo "   📱 Plus/Pro (individual): Login usually works directly (included in subscription)"
        echo "   🏢 Team Plan: Login works, but you need to export the API key afterward"
        echo ""
        print_info "💰 Team plan usage will consume tokens at standard API rates"
        print_info "📖 More info: https://platform.openai.com/docs/guides/rate-limits"
        echo ""
        print_info "🔧 If you get API key errors after login: nyia-codex --set-api-key"
        echo ""
    fi

    # Mount credential path for CLI to persist tokens
    mkdir -p "$global_config_dir"

    # The shared config dir at every alias, its executing paths read-only (Plan 389)
    nyia_shared_config_mount_args "$assistant_cli" "$global_config_dir" login || return 1
    nyia_pc_recheck "$global_config_dir" "$global_config_dir" || return 1
    # shellcheck disable=SC2207  # word splitting wanted: these functions print docker options
    local -a docker_opts=(
        $(get_docker_user_args)
        $(get_container_hardening_args)
        "${NYIA_CFG_MOUNT_ARGS[@]}"
        -e NYIA_ASSISTANT_CLI="$assistant_cli"
    )

    # NYIA_OPERATION_TYPE=auth: the hooks run inside the login container too.
    # Plan 340 makes it universal so opencode skips Ollama auto-setup
    # (which would otherwise regenerate the persisted config.json during a mere --login).
    docker_opts+=(-e NYIA_OPERATION_TYPE=auth)

    if [[ "$auth_method" == "chatgpt_signin" ]]; then
        if ! uses_docker_desktop; then
            # Native Linux: host networking for direct OAuth callback access
            # (Codex binds callback to 127.0.0.1, which works with shared network namespace)
            docker_opts+=(--network host)
        fi
        # Docker Desktop: no port forwarding needed — --device-auth uses polling
    fi

    if [[ "$shell_mode" == "true" ]]; then
        # Shell mode: debug shell in login container
        print_status "🐚 Debug shell mode in login container"
        print_status "You can manually run: ${login_cmd[*]}"
        
        nyia_container_label_args login "$assistant_cli"   # Plan 421: no project label at login
        # shellcheck disable=SC2046  # word splitting wanted: these functions print docker options
        docker run -it --rm \
            --entrypoint bash \
            $(nyia_local_only_pull_args) \
            "${docker_opts[@]}" "${NYIA_LABEL_ARGS[@]}" \
            "$full_image_name"
    else
        # Normal login mode
        if [[ "$assistant_cli" == "claude" ]]; then
            # For Claude, run with a special script that handles config preservation
            print_verbose "Starting Claude login with config watcher"

            # Create a wrapper script that will run inside container
            local wrapper_script
            wrapper_script="$(mktemp)" || {
                print_error "Cannot create a temporary file for the login script; login not started"
                return 1
            }

            # Build the login command string
            local login_cmd_str="${login_cmd[*]}"

            cat > "$wrapper_script" << EOF
#!/usr/bin/env bash
# Start config watcher in background - continuously monitors for changes
(
    timeout=300  # 5 minutes max
    elapsed=0
    config_file="/home/node/.claude.json"
    mount_file="/home/node/.claude/.claude.json"
    last_checksum=""
    file_found=false

    echo "Config watcher: Starting continuous monitoring..."

    while [[ \$elapsed -lt \$timeout ]]; do
        if [[ -f "\$config_file" && ! -L "\$config_file" ]]; then
            # Calculate file checksum to detect changes
            current_checksum=\$(md5sum "\$config_file" 2>/dev/null | cut -d' ' -f1)

            if [[ "\$current_checksum" != "\$last_checksum" ]]; then
                # File created or changed - copy it
                cp "\$config_file" "\$mount_file"
                last_checksum="\$current_checksum"

                if [[ "\$file_found" == "false" ]]; then
                    echo "Config watcher: Initial file captured"
                    file_found=true
                else
                    echo "Config watcher: File updated, copied again"
                fi
            fi
        fi

        sleep 0.5
        elapsed=\$((elapsed + 1))
    done

    echo "Config watcher: Timeout after \${timeout}s"
) &
watcher_pid=\$!

# Defensive trap: ensure watcher is cleaned up on any exit path (macOS hang fix)
trap 'kill \$watcher_pid 2>/dev/null || true; wait \$watcher_pid 2>/dev/null || true' EXIT INT TERM

# Run the actual login command (normal claude)
$login_cmd_str
login_exit=\$?

# Kill watcher and wait for it to avoid orphaned processes holding the TTY (macOS hang fix)
kill \$watcher_pid 2>/dev/null || true
wait \$watcher_pid 2>/dev/null || true

# Final copy to catch all updates
if [[ \$login_exit -eq 0 && -f "/home/node/.claude.json" && ! -L "/home/node/.claude.json" ]]; then
    cp "/home/node/.claude.json" "/home/node/.claude/.claude.json"
    echo "Final config preservation complete"
fi

exit \$login_exit
EOF
            chmod +x "$wrapper_script"

            # Run with wrapper script
            nyia_container_label_args login "$assistant_cli"   # Plan 421
            # shellcheck disable=SC2046  # word splitting wanted: these functions print docker options
            docker run -it --rm \
                $(nyia_local_only_pull_args) \
                "${docker_opts[@]}" "${NYIA_LABEL_ARGS[@]}" \
                -v "$wrapper_script":/tmp/login-wrapper.sh:ro \
                --entrypoint /tmp/login-wrapper.sh \
                "$full_image_name"
            local login_exit=$?

            # Cleanup wrapper script
            rm -f "$wrapper_script"

            if [[ $login_exit -eq 0 ]]; then
                print_success "Claude login completed with config preservation"
            fi
        else
            # Normal login for other assistants
            # A help text needs its own entrypoint: the image's one gives every word to the assistant's
            # CLI, so vibe got `echo Set MISTRAL...` as a prompt and refused it. MEASURED (Plan 499 R3).
            if [[ "${login_cmd[0]}" == echo ]]; then
                docker_opts+=(--entrypoint echo)
                login_cmd=("${login_cmd[@]:1}")
            fi
            nyia_container_label_args login "$assistant_cli"   # Plan 421
            # shellcheck disable=SC2046  # word splitting wanted: these functions print docker options
            docker run -it --rm \
                $(nyia_local_only_pull_args) \
                "${docker_opts[@]}" "${NYIA_LABEL_ARGS[@]}" \
                "$full_image_name" "${login_cmd[@]}"
        fi

        # Verify credentials persisted to host after login
        verify_credential_persistence "$assistant_cli" "$global_config_dir"
    fi
}

# Verify that credentials were persisted from container to host
verify_credential_persistence() {
    local assistant_cli="$1"
    local global_config_dir="$2"
    
    print_verbose "Verifying credential persistence for $assistant_cli"
    
    case "$assistant_cli" in
        claude)
            # Check for Claude credentials file
            if [[ -f "$global_config_dir/.credentials.json" ]]; then
                print_success "✅ Claude credentials saved to: $global_config_dir"
                print_verbose "Credentials file size: $(stat -c%s "$global_config_dir/.credentials.json" 2>/dev/null || echo 'unknown') bytes"

                # Also check for config file
                if [[ -f "$global_config_dir/.claude.json" ]]; then
                    print_success "✅ Claude configuration saved to: $global_config_dir/.claude.json"
                    print_verbose "Config file size: $(stat -c%s "$global_config_dir/.claude.json" 2>/dev/null || echo 'unknown') bytes"
                else
                    print_info "ℹ️  Claude configuration will be created on first use"
                fi

                return 0
            else
                print_warning "⚠️  Claude credentials not found on host after login"
                print_info "Expected location: $global_config_dir/.credentials.json"
                print_info "This may indicate a Docker mount issue"

                # Diagnostic information
                if [[ -d "$global_config_dir" ]]; then
                    print_verbose "Directory contents:"
                    ls -la "$global_config_dir" >&2
                else
                    print_error "Config directory doesn't exist: $global_config_dir"
                    print_info "Creating directory and retrying login may help"
                fi
                return 1
            fi
            ;;
        codex|opencode|opencodev2)
            # These handle their own persistence
            print_verbose "Credential persistence handled internally by $assistant_cli"
            return 0
            ;;
        *)
            print_verbose "No persistence verification for $assistant_cli"
            return 0
            ;;
    esac
}

# === PROJECT CONTEXT INITIALIZATION ===
init_project_context() {
    local project_path="$1"
    local context_dir_name="$2"
    local assistant_name="$3"
    local context_dir="$project_path/$context_dir_name"

    if [[ ! -d "$context_dir" ]]; then
        print_status "Initializing ${assistant_name} context directory..."
        mkdir -p "$context_dir"

        # Create initial context file
        cat > "$context_dir/context.md" << EOF
# Project: $(basename "$project_path")

## Architecture
- Framework: [To be detected]
- Key patterns: [To be analyzed]

## Project Structure
- Main files: [To be identified]

## Current Focus
- Status: New project analysis needed

## Important Notes
- Initial setup completed
EOF

        # Note: decisions.md and todo.md are no longer created here
        # Project-wide todo.md is in .nyiakeeper/todo.md
        # Decisions are tracked in context.md as insights

        print_success "${assistant_name} context directory initialized"
    fi
}

# === CLI PARSING REMOVED ===
# CLI argument parsing has been moved to lib/cli-parser.sh for centralization

# === IMAGE MANAGEMENT ===
list_assistant_images() {
    local base_image_name="$1"

    # Docker is required to list images. Route the "Docker absent" case through the
    # shared friendly-message helper (Plan 323) so the user gets one clear, actionable
    # message instead of a misleading "No images found" silent-empty result. Without
    # this gate, `docker images ... 2>/dev/null` swallows the error and the else-branch
    # below prints a build hint that makes no sense when Docker itself is missing.
    # ensure_docker_ready is the run/login preflight helper (CLI present AND daemon reachable),
    # so a daemon-down box also gets the friendly "Cannot connect to the Docker daemon" message
    # instead of a misleading "No images found" (Plan 323 review — daemon-down was in-scope).
    if ! ensure_docker_ready; then
        return 1
    fi

    # Strip nyiakeeper- prefix to match actual image names
    local clean_name="${base_image_name#nyiakeeper-}"
    local search_pattern="nyiakeeper/${clean_name}"
    # Plan 344: runtime users run REGISTRY images (ghcr.io/kaizendofr/nyiakeeper-<name>:<channel>),
    # which the local slash-form pattern never matches — they always saw "No images found".
    local registry_pattern="ghcr.io/*/nyiakeeper-${clean_name}"

    print_status "Available images for ${clean_name}:"

    if command -v docker >/dev/null && docker images --filter "reference=${search_pattern}*" --filter "reference=${registry_pattern}*" --format "table {{.Repository}}:{{.Tag}}\t{{.Size}}\t{{.CreatedAt}}" 2>/dev/null | tail -n +2 | grep -q . 2>/dev/null; then
        docker images --filter "reference=${search_pattern}*" --filter "reference=${registry_pattern}*" --format "table {{.Repository}}:{{.Tag}}\t{{.Size}}\t{{.CreatedAt}}"
    else
        print_info "No images found for ${clean_name}"
        print_info "The image is pulled at the first launch, or by: nyia update"
    fi
}

select_docker_image() {
    local base_image_name="$1"
    local docker_image="$2"

    # Use flavor-aware image resolution
    # Precedence: --image > --flavor > default
    local selected_image
    if selected_image=$(resolve_flavor_image "$base_image_name" "$FLAVOR" "$docker_image"); then
        # Check if it's a custom image (--image flag) vs flavor/default
        if [[ -n "$docker_image" ]]; then
            # Validate custom image name for security
            if ! validate_image_name "$docker_image"; then
                print_error "Invalid Docker image specification" >&2
                return 1
            fi
            nyia_log_debug "$(_nyia_fmt_status "Image selection: Using specified image: $selected_image")"
        elif [[ -n "$FLAVOR" ]]; then
            # Distinguish local custom pseudo-flavors (Plan 266) from registry flavors.
            if declare -f is_custom_pseudo_flavor >/dev/null && is_custom_pseudo_flavor "$FLAVOR" >/dev/null 2>&1; then
                nyia_log_debug "$(_nyia_fmt_status "Image selection: Using custom flavor '$FLAVOR': $selected_image")"
            else
                nyia_log_debug "$(_nyia_fmt_status "Image selection: Using flavor '$FLAVOR': $selected_image")"
            fi
        else
            nyia_log_debug "$(_nyia_fmt_status "Image selection: Using default image: $selected_image")"
        fi
        echo "$selected_image"
        return 0
    else
        print_error "Failed to resolve image with flavor support" >&2
        return 1
    fi
}

# List available flavors for an assistant
list_assistant_flavors() {
    local assistant_name="$1"
    local script_dir; script_dir="$(dirname "${BASH_SOURCE[0]}")"
    local flavors_file="$script_dir/../lib/flavors.list"
    if [[ ! -f "$flavors_file" ]]; then
        flavors_file="$script_dir/../lib/nyiakeeper/flavors.list"
    fi

    echo "Nyia Keeper ${assistant_name} - Available Flavors:"
    echo ""

    if [[ -f "$flavors_file" ]]; then
        while IFS='|' read -r name desc; do
            [[ -z "$name" ]] && continue
            printf "  %-12s - %s\n" "$name" "$desc"
        done < "$flavors_file"
    else
        # Fallback if file missing
        echo "  python, php, node, php-react, rust-tauri"
        echo ""
        echo "  (Run from installation directory for full descriptions)"
    fi

    echo ""
    echo "Custom local selectors (built with --build-custom-image):"
    echo "  custom          - local default-base custom overlay image"
    echo "  <flavor>-custom - local custom image built from <flavor> (e.g. php-custom, php-react-custom)"
    echo ""
    echo "Usage:"
    echo "  nyia-${assistant_name} --flavor python"
    echo "  nyia-${assistant_name} --flavor node"
    echo "  nyia-${assistant_name} --flavor php-custom    # local custom image"
    echo ""
    echo "Note: Registry flavors are pulled on first use; custom selectors are local-only"
    echo "      and must be built first with: nyia-${assistant_name} --build-custom-image [--flavor <base>]"
}

# === ASSISTANT EXECUTION ===
run_assistant() {
    local assistant_name="$1"
    local assistant_cli="$2"
    local base_image_name="$3"
    local dockerfile_path="$4"
    local context_dir_name="$5"
    local project_path="$6"
    local prompt="$7"
    local base_branch="$8"
    local shell_mode="${9:-false}"
    local docker_image="${10:-}"
    local work_branch="${11:-}"

    # Get Nyia Keeper home
    local nyiakeeper_home; nyiakeeper_home="$(get_nyiakeeper_home)" || true
    
    # Validate project path
    if [[ ! -d "$project_path" ]]; then
        print_error "Project path does not exist: $project_path"
        exit 1
    fi

    # Get project hash for data persistence
    local project_hash; project_hash="$(get_project_hash "$project_path")" || true
    local project_data_dir="$nyiakeeper_home/data/$project_hash"

    # Create data directory if needed
    mkdir -p "$project_data_dir"

    # Create assistant config directory - use CLI name for consistency with login.
    # Resolve through the active profile (Plan 286) so the launch mounts the SAME
    # auth dir that `login` wrote to. DEFAULT => legacy path (BC); bad name fails closed.
    local active_profile
    active_profile="$(resolve_active_profile)"
    local global_config_dir
    if ! global_config_dir="$(resolve_assistant_auth_dir "$nyiakeeper_home" "$assistant_cli" "$active_profile")"; then
        return 1
    fi
    # Show which profile/account this session uses (Plan 289; silent for default).
    # Banner lives ONLY here + login_assistant — do NOT add a third call site
    # (run_debug_shell / --shell / workspace all route through run_assistant).
    print_active_profile_banner "$nyiakeeper_home" "$active_profile" || true
    mkdir -p "$global_config_dir"

    # Container path for credentials (default: uses config value or assistant CLI)
    local config_dir_name="${CONFIG_DIR_NAME:-.$assistant_cli}"

    print_verbose "Assistant config dir: $global_config_dir"
    print_verbose "Config directory name: $config_dir_name"

    # Backup config before launch (protects against corruption). The mounted project (and
    # workspace repos) keep the backup lock off every mount.
    backup_assistant_config "$global_config_dir" "$project_path" ${WORKSPACE_REPOS[@]+"${WORKSPACE_REPOS[@]}"}

    # Plan 389: the protected copy of the executing config first; propagation then writes into it (R2d).
    nyia_pc_launch_prepare "$assistant_cli" "$global_config_dir" "$nyiakeeper_home" || return 1
    # Plan 418: this project's own sessions, history and memory (migration first, quiet), bound over the
    # shared dir at every alias. The workspace root is the project in workspace mode (R5).
    # shellcheck disable=SC2034  # read by lib/project-state.sh
    NYIA_PS_LEGACY_DATA_DIR="$project_data_dir"   # vibe's old per-project state, imported once
    nyia_ps_prepare "$assistant_cli" "$global_config_dir" "$nyiakeeper_home" "$project_path" \
        ${WORKSPACE_REPOS[@]+"${WORKSPACE_REPOS[@]}"} || return 1

    # Propagate user skills and agents from central directory to assistant config
    propagate_user_skills "$assistant_cli" "$nyiakeeper_home"
    propagate_user_agents "$assistant_cli" "$nyiakeeper_home"

    # Propagate team skills and agents (team < user — the user's own version wins, Plan 522)
    local team_dir
    team_dir=$(resolve_team_dir)
    if [[ -n "$team_dir" ]]; then
        propagate_team_skills "$assistant_cli" "$team_dir" "$nyiakeeper_home"
        propagate_team_agents "$assistant_cli" "$team_dir" "$nyiakeeper_home"
    fi

    # Plan 393: project-shared skills and agents are staged per session INSIDE the container
    # (docker/shared/session-stage.sh); nothing is copied into the project's .<cli>/ any more.

    # Plan 392: no root prompt link, so no prompt exclude rule; old rules pruned (R5d). Old root links
    # (incl. .nyarlathotia ones) are removed in the container, never here (R1, R5).
    nyia_launch_prune_md_exclusion "$project_path"

    # Generate assistant prompts before container start
    if ! generate_assistant_prompts "$assistant_name" "$assistant_cli" "$project_path"; then
        print_error "Failed to generate prompts for $assistant_name"
        exit 1      # the launch's role copy, if it holds one, goes with the EXIT handler (Plan 436)
    fi
    # Plan 436: the prompt is written, so the launch's copy of the role file goes now.
    nyia_role_release

    # Ensure credentials exist before launching container (skip for shell mode)
    if [[ "$shell_mode" != "true" ]] && ! check_credentials "$assistant_cli" "$global_config_dir" "$config_dir_name" "$API_KEY_ENV"; then
        # Vibe: offer interactive prompt to enter API key
        if [[ "$assistant_cli" == "vibe" ]]; then
            print_info "No Mistral API key found."
            print_info "Get your key at: https://console.mistral.ai/api-keys"
            echo ""
            read -rs -p "Enter your Mistral API key (hidden while you type; Enter alone cancels): " vibe_api_key || vibe_api_key=""
            echo ""
            if [[ -n "$vibe_api_key" ]]; then
                # Save to config file. global_config_dir is profile-resolved (Plan 286),
                # so the sibling config/ tracks the profile (default => $nyia_home/config,
                # named => profiles/<p>/config). Ensure that dir exists for a fresh profile.
                local vibe_config_file="$global_config_dir/../config/vibe.conf"
                mkdir -p "$(dirname "$vibe_config_file")"
                nyia_save_vibe_key "$vibe_config_file" "$vibe_api_key" || { print_error "The API key could not be saved in $vibe_config_file"; return 1; }
                export MISTRAL_API_KEY="$vibe_api_key"
                print_success "API key saved to config file"
                # Continue execution - don't return 1
            else
                print_warning "No API key provided. Cannot continue."
                return 1
            fi
        else
            # Other assistants: show error message and exit
            case "$assistant_cli" in
                codex)
                    print_warning "No credentials found for $assistant_name"
                    print_warning "Set OPENAI_API_KEY or run 'nyia-$assistant_name --login' to authenticate"
                    ;;
                *)
                    # Use helper function for consistent messaging
                    print_credential_failure_message "$assistant_cli" "run"
                    ;;
            esac
            return 1
        fi
    fi
    

    # Initialize project context
    init_project_context "$project_path" "$context_dir_name" "$assistant_name"

    # Select Docker image to use
    local full_image_name
    if ! full_image_name=$(select_docker_image "$base_image_name" "$docker_image"); then
        print_error "Failed to select Docker image"
        exit 1
    fi
    
    # Check if the selected image exists (with registry pull retry on inspect failure)
    if ! docker image inspect "$full_image_name" >/dev/null 2>&1; then
        # Inspect failed — try pulling if it looks like a registry image (macOS Docker Desktop compat)
        if is_registry_image "$full_image_name"; then
            # Plan 346: this presence/pull block runs BEFORE run_docker_container and hard-exits
            # below, so the fallback has to happen HERE. Handling it only in run_docker_container
            # left it unreachable on the primary launch path — a pruned pinned image exited 1
            # instead of falling back (code review MF-1/MF-3).
            local _rf_rc=0
            resolve_or_fallback_nyia_image "$full_image_name" || _rf_rc=$?
            if [[ "$_rf_rc" -eq 10 ]]; then
                nyia_warn_image_fallback_once "$full_image_name" "$NYIA_RESOLVED_IMAGE"
                full_image_name="$NYIA_RESOLVED_IMAGE"
                print_status "Image not found locally, pulling from registry (this may take a few minutes)..."
                docker pull "$full_image_name" 2>/dev/null || true
            elif [[ "$_rf_rc" -ne 0 ]]; then
                print_warning "Could not fetch $full_image_name: ${NYIA_RESOLVE_ERROR:-(no detail)}"
            fi
        fi
    fi
    if ! docker image inspect "$full_image_name" >/dev/null 2>&1; then
        print_error "Image not found: $full_image_name"

        # Show available images for reference (convert dash-form config name to slash-form)
        local _clean="${base_image_name#nyiakeeper-}"
        local _search="nyiakeeper/${_clean}"
        local _registry_search="ghcr.io/*/nyiakeeper-${_clean}"   # Plan 344: registry form too
        print_info "Available images:"
        if docker images --filter "reference=${_search}*" --filter "reference=${_registry_search}*" --format "  {{.Repository}}:{{.Tag}}" 2>/dev/null | head -10 | grep -q .; then
            docker images --filter "reference=${_search}*" --filter "reference=${_registry_search}*" --format "  {{.Repository}}:{{.Tag}}" 2>/dev/null | head -10
        else
            print_info "  No images found for ${_clean}"
        fi
        
        # Different behavior based on what caused the failure
        if [[ -n "$docker_image" ]]; then
            # User explicitly specified --image: try registry pull before giving up
            if is_registry_image "$full_image_name"; then
                print_status "Trying to pull explicit image from registry (this may take a few minutes)..."
                if docker pull "$full_image_name" 2>/dev/null; then
                    print_success "Image pulled: $full_image_name"
                    # Pull succeeded — skip error, continue to docker run below
                else
                    echo ""
                    print_error "Explicit image not found locally or in registry"
                    print_info "💡 Usage examples:"
                    print_info "  nyia-${assistant_cli} --image latest              # Use latest"
                    print_info "  nyia-${assistant_cli} --list-images               # List available"
                    print_info "  nyia-${assistant_cli}                             # Use default"
                    exit 1
                fi
            else
                echo ""
                print_error "Explicit image selection failed"
                print_info "💡 Usage examples:"
                print_info "  nyia-${assistant_cli} --image latest              # Use latest"
                print_info "  nyia-${assistant_cli} --list-images               # List available"
                print_info "  nyia-${assistant_cli}                             # Use default"
                exit 1
            fi
        elif [[ -n "$FLAVOR" ]]; then
            # User specified --flavor but image doesn't exist
            show_flavor_error "$assistant_cli" "$FLAVOR"
            exit 1
        else
            # No explicit image specified: normal user without image
            echo ""

            nyia_refuse_short_pull "$full_image_name" && exit 1
            print_status "Pulling image from registry..."
            if ! docker pull "$full_image_name"; then
                print_error "Failed to pull image: $full_image_name"
                print_info "💡 Contact administrator if registry access issues persist"
                exit 1
            fi
        fi
    else
        nyia_log_debug "$(printf '\033[0;32m✅ %s\033[0m' "Image found: $full_image_name")"   # Plan 460 R10
    fi

    # Generate container name. Plan 313f: the --reviewer launcher pins each PEER's name through a
    # host-only env override so its teardown stops exactly the names it chose. Validated to the same
    # shape generate_container_name produces; anything else is ignored, never trusted.
    local container_name
    if [[ -n "${NYIA_CONTAINER_NAME_OVERRIDE:-}" && "${NYIA_CONTAINER_NAME_OVERRIDE}" =~ ^nyiakeeper-[a-z0-9._-]{1,120}$ ]]; then
        container_name="$NYIA_CONTAINER_NAME_OVERRIDE"
    elif [[ "${NYIA_MESH_PEER:-}" == "1" ]]; then
        # A peer whose pinned name is unusable must not run under a name its launcher cannot stop.
        print_error "reviewer peer: the container name override is missing or malformed — refusing to start unnamed"
        exit 1
    else
        container_name=$(generate_container_name "$assistant_name" "$project_path")
    fi
    # --reviewer only makes sense with an interactive principal (code review SF-2): a prompt run ends
    # the moment the prompt completes (tearing the peers down mid-review) and a debug shell / MCP auth
    # has no review to serve. Refuse loudly rather than silently ignoring the flag.
    if [[ -n "${MESH_REVIEWERS:-}" ]] && { [[ -n "$prompt" ]] || [[ "$shell_mode" == "true" ]] || [[ "${MCP_AUTH_MODE:-false}" == "true" ]]; }; then
        print_error "--reviewer needs an interactive session: drop the prompt / --shell / --mcp-auth, or launch the reviewer by hand with nyia-<cli> --mesh-worker"
        exit 1
    fi

    # Show execution context
    local current_branch; current_branch="$(get_current_branch "$project_path")" || true
    print_status_debug "Starting $assistant_name for project: $(basename "$project_path")"
    print_status_debug "Branch: $(nyia_show_config_text "$current_branch")"
    print_status_debug "Using image: $full_image_name"
    print_status_debug "Project hash: $project_hash"
    print_status_debug "Assistant config: $global_config_dir"
    print_status_debug "Running as user: $(id -u):$(id -g) (mapped to node in container)"

    # Plan 459: the part of the --web gate that needs no resolved setting (assistant, pin, host tools,
    # workspace, image label) runs BEFORE the branch step, so a refused --web does not leave a work branch
    # behind. The refusals that need the trust gate (network mode, command mode, restrict-local) and the
    # alias, download and port steps still come later, in run_docker_container.
    if [[ "${WEB_MODE:-false}" == "true" && "$shell_mode" != "true" ]]; then
        if [[ "${WORKSPACE_MODE:-false}" == "true" ]]; then
            nyia_web_workspace_ok "$assistant_cli" || return 1
        fi
        nyia_web_gate_early "$assistant_cli" || return 1
        # An image below the web contract would start claude without the UI (the most common refusal, until
        # the image is rebuilt): refused here, too, with the image this launch resolved. run_docker_container
        # checks the image that really runs once more.
        nyia_web_image_ok "$full_image_name" || return 1
    fi

    # Handle branch creation/switching before running container.
    # OWNER-3 (Plan 375): a repo Nyia will not run git in skips this; the launch gate warned.
    # In workspace mode such a root already reads as not-a-repo (WORKSPACE_ROOT_IS_GIT).
    local _nyia_skip_branches=false
    if [[ "$WORKSPACE_MODE" != "true" ]] && nyia_host_git_skipped "$project_path"; then
        _nyia_skip_branches=true
    fi
    if [[ "$shell_mode" != "true" && "$_nyia_skip_branches" != "true" ]]; then

        # Plan 502 R3: auto_branch from the project or global nyia.conf, by the resolver `config view` uses
        # (nothing there: the value already in the shell stays). A reviewer or screen container
        # (--mesh-worker) shares the principal's tree: it never creates a branch.
        if [[ "${MESH_WORKER:-false}" == "true" ]]; then
            local NYIA_AUTO_BRANCH=false
        elif declare -f _resolve_whatsup_config >/dev/null 2>&1; then
            local _ab
            _ab=$(_resolve_whatsup_config NYIA_AUTO_BRANCH "$NYIA_DEFAULT_AUTO_BRANCH" "$project_path")
            [[ "${_ab#*	}" == default* ]] || local NYIA_AUTO_BRANCH="${_ab%%	*}"
        fi

        # Resolve workspace sync config: workspace.conf directive > global config > default (false)
        local _ws_sync_enabled="false"
        if [[ "$WORKSPACE_MODE" == "true" ]] && [[ ${#WORKSPACE_REPOS[@]} -gt 0 ]]; then
            if declare -f _resolve_workspace_sync_config >/dev/null 2>&1; then
                local _ws_sync_result
                _ws_sync_result=$(_resolve_workspace_sync_config "$project_path")
                _ws_sync_enabled="${_ws_sync_result%%	*}"
            fi
        fi

        # Only prepare rollback bookkeeping when sync is enabled (Plan 185)
        if [[ "$WORKSPACE_MODE" == "true" ]] && [[ ${#WORKSPACE_REPOS[@]} -gt 0 ]] && [[ "$_ws_sync_enabled" == "true" ]]; then
            capture_original_branches "$project_path"

            # Check if the target work branch exists BEFORE branch operations
            local target_branch="${work_branch:-}"
            if [[ -n "$target_branch" ]]; then
                if _nyia_branch_exists "$project_path" "$target_branch"; then
                    export MAIN_BRANCH_PRE_EXISTED=true
                else
                    export MAIN_BRANCH_PRE_EXISTED=false
                fi
            elif [[ "${NYIA_AUTO_BRANCH:-false}" == "true" ]]; then
                # Auto-generated branch will be new
                export MAIN_BRANCH_PRE_EXISTED=false
            else
                # Working on current branch — it always pre-exists
                export MAIN_BRANCH_PRE_EXISTED=true
            fi
        fi

        # Branch strategy: workspace vs non-workspace
        local current_work_branch
        if [[ "$WORKSPACE_MODE" != "true" ]]; then
            # --- Non-workspace: --work-branch > NYIA_AUTO_BRANCH > current branch ---
            if [[ -n "$work_branch" ]]; then
                # Explicit --work-branch: switch/create as before
                if ! create_assistant_branch "$assistant_name" "$project_path" "$base_branch" "$work_branch" "${CREATE_BRANCH:-false}"; then
                    print_error "Failed to create or switch to branch"
                    exit 1
                fi
            elif [[ "${NYIA_AUTO_BRANCH:-false}" == "true" ]]; then
                # Config-based auto-branch: old timestamped behavior
                if ! create_assistant_branch "$assistant_name" "$project_path" "$base_branch" "" "${CREATE_BRANCH:-false}"; then
                    print_error "Failed to create or switch to branch"
                    exit 1
                fi
            else
                # Default: work on current branch
                local current
                current=$(get_current_branch "$project_path")
                if [[ -z "$current" || "$current" == "no-git" ]]; then
                    print_error "Not in a git repository"
                    print_info "Initialize git first: git init && git add . && git commit -m 'init'"
                    exit 1
                fi
                if [[ "$current" == "HEAD" ]]; then
                    _nyia_say_detached_head
                    exit 1
                fi
                # Protected branch guard
                if is_protected_branch "$current" "$project_path"; then
                    prompt_branch_on_protected "$assistant_name" "$current" "$project_path"
                else
                    print_info "Working on current branch: $current"
                    export NYIA_WORK_BRANCH="$current"
                fi
            fi

            # Capture the current branch after branch operations for container
            current_work_branch=$(get_current_branch "$project_path")
            export NYIA_WORK_BRANCH="$current_work_branch"

            # Workspace branch handling (Plan 185: warn by default, sync when enabled)
            if [[ "$WORKSPACE_MODE" == "true" ]] && [[ ${#WORKSPACE_REPOS[@]} -gt 0 ]]; then
                if [[ "$_ws_sync_enabled" == "true" ]]; then
                    if ! sync_workspace_branches "$project_path" "$current_work_branch" "true"; then
                        print_error "Failed to sync branches across workspace repositories"
                        exit 1
                    fi
                else
                    warn_workspace_branch_mismatch "$current_work_branch"
                fi
            fi
        else
            # --- Workspace mode ---

            # If workspace root IS a git repo, apply branch safety to root
            if [[ "${WORKSPACE_ROOT_IS_GIT:-false}" == "true" ]]; then
                if [[ -n "$work_branch" ]]; then
                    if ! create_assistant_branch "$assistant_name" "$project_path" "$base_branch" "$work_branch" "${CREATE_BRANCH:-false}"; then
                        print_error "Failed to create or switch to branch"
                        exit 1
                    fi
                elif [[ "${NYIA_AUTO_BRANCH:-false}" == "true" ]]; then
                    if ! create_assistant_branch "$assistant_name" "$project_path" "$base_branch" "" "${CREATE_BRANCH:-false}"; then
                        print_error "Failed to create or switch to branch"
                        exit 1
                    fi
                else
                    local root_current
                    root_current=$(get_current_branch "$project_path")
                    if [[ -z "$root_current" || "$root_current" == "HEAD" ]]; then
                        print_error "Workspace root is in detached HEAD state"
                        print_info "Checkout a branch first: git checkout <branch-name>"
                        exit 1
                    fi
                    if is_protected_branch "$root_current" "$project_path"; then
                        prompt_branch_on_protected "$assistant_name" "$root_current" "$project_path"
                    else
                        print_info "Working on current branch (workspace root): $root_current"
                    fi
                fi
                current_work_branch=$(get_current_branch "$project_path")
                export NYIA_WORK_BRANCH="$current_work_branch"
            fi

            # Branch checks on each RW workspace repo
            # Git presence already validated by verify_workspace_repos() upstream
            local i
            for i in "${!WORKSPACE_REPOS[@]}"; do
                local repo="${WORKSPACE_REPOS[i]}"
                local mode="${WORKSPACE_REPO_MODES[i]:-rw}"

                # RO repos: skip entirely — read-only, no branch checks needed
                [[ "$mode" == "ro" ]] && continue
                # OWNER-3 (Plan 375): the launch gate warned about this repo.
                if nyia_host_git_skipped "$repo"; then continue; fi

                # Get branch (git guaranteed by verify_workspace_repos)
                local branch
                branch=$(get_current_branch "$repo")

                # Detached HEAD check (always, regardless of --work-branch)
                # Mode always rw here — RO repos skipped at top of loop
                if [[ -z "$branch" || "$branch" == "HEAD" ]]; then
                    print_error "Workspace repo '$(basename "$repo")' ($repo) is in detached HEAD state"
                    print_info "Checkout a branch first: cd '$repo' && git checkout <branch-name>"
                    exit 1
                fi

                # Protected branch check — ONLY when no --work-branch.
                # When --work-branch is specified, the sync block handles switching
                # all repos to the target branch. Prompting here would create a
                # contradiction: user picks a new branch via prompt, then sync
                # overwrites it with --work-branch.
                if [[ -z "$work_branch" ]]; then
                    if is_protected_branch "$branch" "$repo"; then
                        prompt_branch_on_protected "$assistant_name" "$branch" "$repo"
                    fi
                fi
            done

            # Set work branch for container metadata
            # Root-is-git already set NYIA_WORK_BRANCH above; non-git root uses sentinel
            if [[ "${WORKSPACE_ROOT_IS_GIT:-false}" != "true" ]]; then
                current_work_branch="${work_branch:-workspace}"
                export NYIA_WORK_BRANCH="$current_work_branch"
            fi

            # Workspace warn/sync (Plan 185) — only meaningful with --work-branch
            # Without --work-branch, each repo keeps its own branch — nothing to compare
            if [[ ${#WORKSPACE_REPOS[@]} -gt 0 ]] && [[ -n "$work_branch" ]]; then
                if [[ "$_ws_sync_enabled" == "true" ]]; then
                    if ! sync_workspace_branches "$project_path" "$current_work_branch" "true"; then
                        print_error "Failed to sync branches across workspace repositories"
                        exit 1
                    fi
                else
                    warn_workspace_branch_mismatch "$current_work_branch"
                fi
            elif [[ ${#WORKSPACE_REPOS[@]} -gt 0 ]]; then
                print_verbose "Workspace mode without --work-branch: skipping branch warn/sync (each repo keeps its own branch)"
            fi
        fi

    fi

    if [[ "${MCP_AUTH_MODE:-false}" == "true" ]] && nyia_mcp_auth_is_v2 "$assistant_cli"; then
        # Plan 488: OpenCode V2 takes the stricter path (global config only, no project, no project env).
        nyia_mcp_auth_run_v2 "$full_image_name" "$project_path" "$project_data_dir" "$global_config_dir" \
            "$container_name" "$config_dir_name" "$assistant_cli"
    elif [[ "${MCP_AUTH_MODE:-false}" == "true" ]]; then
        # Plan 358: OAuth an MCP server. The platform/assistant gate already ran in the launcher before
        # any container work, so reaching here means it is supported.
        # The name reaches bash -c below: checked again here, not only in the early gate.
        nyia_mcp_auth_name_is_valid "${MCP_AUTH_NAME:-}" || return 1
        print_status "Authenticating an OAuth MCP server..."
        nyia_mcp_auth_config_preflight "$project_path" "${MCP_AUTH_NAME:-}" "$global_config_dir"
        nyia_mcp_auth_print_reauth_hint "${MCP_AUTH_NAME:-}"
        run_debug_shell "$full_image_name" "$project_path" "$project_data_dir" "$global_config_dir" \
            "$container_name" "$config_dir_name" "$assistant_cli" \
            "opencode mcp auth ${MCP_AUTH_NAME:-}"
    elif [[ "$shell_mode" == "true" ]]; then
        # Shell mode - debug bash shell (bypass git-entrypoint)
        print_status "Starting debug shell..."
        print_status "🐚 Debug shell mode - direct container access, no git workflow"
        
        # Use a different container execution that bypasses git-entrypoint
        run_debug_shell "$full_image_name" "$project_path" "$project_data_dir" "$global_config_dir" "$container_name" "$config_dir_name" "$assistant_cli"
    elif [[ -n "${NYIA_RUN_SKILL_CLI:-}" ]]; then
        # Plan 386: the unattended run. The same peers and screens as the interactive --reviewer launch, then
        # the principal in print mode. Each refusal below finishes the reserved status file (outcome=refused) and
        # exits with its own code; a phase that starts after the deadline ends the launch with 72.
        local _run_rc=0
        MESH_REVIEWER_STRICT=true   # all peers and both screens up, or 75 (never a run with some of them)
        container_name="$(nyia_run_container_name "$container_name")"
        nyia_run_stage
        nyia_run_image_ok "$full_image_name" || nyia_run_refuse "$NYIA_RUN_RC_REFUSED" "the image cannot run a skill unattended"
        nyia_launch_preflight "$assistant_cli" "$project_path" "$nyiakeeper_home" "$active_profile" \
            || nyia_run_refuse "$NYIA_RUN_RC_REFUSED" "a launch question needs an earlier approval: approve once from a terminal first"
        nyia_run_stage
        nyia_assistant_hook_gate "$assistant_cli" "$global_config_dir" "$project_path" \
            || nyia_run_refuse "$NYIA_RUN_RC_REFUSED" "the assistant hooks need an earlier approval: approve once from a terminal first"
        nyia_run_skills_verify "$global_config_dir" || nyia_run_refuse "$NYIA_RUN_RC_REFUSED" "the skills check failed"
        nyia_run_stage
        launch_mesh_reviewers "$assistant_cli" "$project_path" "$full_image_name" || _run_rc=$?
        [[ "$_run_rc" -eq 0 ]] || nyia_run_refuse "$NYIA_RUN_RC_PEERS_DOWN" "a reviewer or a screen did not come up"
        export NYIA_MESH_ENABLED=1
        nyia_run_stage
        local _principal_rc=0
        run_docker_container "$full_image_name" "$project_path" "$project_data_dir" "$global_config_dir" "$container_name" "$base_branch" "$config_dir_name" "$context_dir_name" "$assistant_cli" "bash" || _principal_rc=$?
        # The principal never started (a check in run_docker_container refused it): a refusal, not a failure.
        [[ -n "$NYIA_RUN_STARTED" ]] || nyia_run_refuse "$NYIA_RUN_RC_REFUSED" "the session was not started (see above)"
        return "$_principal_rc"
    elif [[ -z "$prompt" ]]; then
        # Interactive mode (no prompt provided)
        print_status_debug "Starting interactive session..."
        print_status_debug "🎯 ${assistant_name} auth & theme saved globally (setup once, use everywhere!)"

        # Plan 313f: --reviewer launches the peers FIRST (after the branch logic above, so they land on
        # the same work branch), gates on their readiness, then hands the principal the TTY. The peers
        # are torn down when this session ends (cleanup_env_file chains reviewer_teardown).
        if [[ -n "${MESH_REVIEWERS:-}" ]]; then
            # Plan 388 R7: every launch-time question (Plan 389 for each reviewer assistant, the 388 gates)
            # is asked HERE, in the main terminal, before any reviewer starts; the answers are final.
            nyia_launch_preflight "$assistant_cli" "$project_path" "$nyiakeeper_home" "$active_profile" || exit $?
            # Plan 400: before the peers start, so a "no" does not throw them away.
            nyia_assistant_hook_gate "$assistant_cli" "$global_config_dir" "$project_path" || exit $?
            launch_mesh_reviewers "$assistant_cli" "$project_path" "$full_image_name" || exit $?
            export NYIA_MESH_ENABLED=1
        fi
        # Capture the principal's rc and RETURN it (code review MF-2: a bare `[[ … ]] && teardown` as
        # the last statement made every plain session exit 1 under set -e — the principal's rc wins).
        local _principal_rc=0
        run_docker_container "$full_image_name" "$project_path" "$project_data_dir" "$global_config_dir" "$container_name" "$base_branch" "$config_dir_name" "$context_dir_name" "$assistant_cli" "bash" || _principal_rc=$?
        if [[ -n "${MESH_REVIEWERS:-}" ]] && declare -f reviewer_teardown >/dev/null 2>&1; then reviewer_teardown; fi
        return "$_principal_rc"
    else
        # Direct prompt mode
        print_status "Running prompt: $prompt"
        
        run_docker_container "$full_image_name" "$project_path" "$project_data_dir" "$global_config_dir" "$container_name" "$base_branch" "$config_dir_name" "$context_dir_name" "$assistant_cli" "$assistant_cli" "$prompt"
    fi
}

# A --mesh-worker that cannot sign, or whose signature nobody could verify (code review 2026-10-10,
# F7). Launched by hand it still runs and says so. Attached by --reviewer, the launcher has set
# NYIA_MESH_REQUIRE_PROVENANCE=1 in this process' environment and the launch is refused: the human
# asked for a review they can verify, and a reviewer that quietly runs unsigned is not that.
# $1 = what failed. rc 0 = carry on (warned), rc 1 = refuse.
_mesh_worker_key_failure() {
    local what="$1"
    if [[ "${NYIA_MESH_REQUIRE_PROVENANCE:-}" == "1" ]]; then
        print_error "mesh worker: $what. Refusing to start: a reviewer attached with --reviewer must sign its reviews"
        return 1
    fi
    print_warning "mesh worker: $what"
    return 0
}

# Loads the host-only launcher library (both layouts) and runs its build-identity check for a
# --mesh-worker image. $1 image, $2 assistant CLI.
_mesh_worker_image_identity_check() {
    local image="$1" assistant_cli="$2" lib
    lib="$script_dir/../lib/reviewer-launcher.sh"
    [[ -f "$lib" ]] || lib="$HOME/.local/lib/nyiakeeper/reviewer-launcher.sh"
    [[ -f "$lib" ]] || { print_error "mesh worker: reviewer launcher library not found (needed for the build identity check)"; return 1; }
    # shellcheck disable=SC1090
    source "$lib" || return 1
    reviewer_image_identity_check "$image" "reviewer ($assistant_cli)"
}

# Plan 439 R23: a reviewer peer mounts the project READ-ONLY, all of it. Reviews travel through the
# spool, so a reviewer has nothing to write there, and a compromised reviewer cannot place a file where
# the main session reads it: cleared/<r>/ is the only way in. Rewrites, in place, every BIND of <array
# name> (the project root, workspace repos, the stubs over excluded paths, the .git protections, the
# history cut) to read-only, in every spelling Docker accepts; a tmpfs is left as it is (it is memory
# of that container, not the project). Then proves it: 1 = a bind could not be made read-only, and the
# caller refuses the launch (fail closed).
_mesh_readonly_binds() {   # <array name>
    local -n _arr="$1"
    local -a out=(); local w next="" spec src dst opts
    _mesh_ro_volume() {   # <src:dst[:opts]> -> the same bind, read-only
        IFS=: read -r src dst opts <<< "$1"
        [[ -n "$src" && -n "$dst" && "$dst" == /* ]] || return 1
        opts=",${opts},"; opts="${opts//,rw,/,}"; opts="${opts//,ro,/,}"; opts="${opts#,}"; opts="${opts%,}"
        printf '%s:%s:ro%s' "$src" "$dst" "${opts:+,$opts}"
    }
    _mesh_ro_mount() {    # <--mount spec> -> read-only when it is a bind
        local sp=",$1,"
        if [[ "$sp" == *,type=tmpfs,* ]]; then printf '%s' "$1"; return 0; fi
        [[ "$sp" == *,type=bind,* ]] || return 1                 # a volume or an unknown kind: not expected here
        sp="${sp//,readonly=false,/,}"; sp="${sp//,ro=false,/,}"
        if [[ "$sp" == *,readonly,* || "$sp" == *,ro,* || "$sp" == *,readonly=true,* || "$sp" == *,ro=true,* ]]; then
            sp="${sp#,}"; printf '%s' "${sp%,}"
        else
            sp="${sp#,}"; printf '%s,readonly' "${sp%,}"
        fi
    }
    for w in ${_arr[@]+"${_arr[@]}"}; do
        case "$next" in
            v)     spec=$(_mesh_ro_volume "$w") || return 1; out+=("$spec"); next=""; continue ;;
            mount) spec=$(_mesh_ro_mount "$w")  || return 1; out+=("$spec"); next=""; continue ;;
        esac
        case "$w" in
            -v|--volume)      next=v; out+=("$w") ;;
            --mount)          next=mount; out+=("$w") ;;
            --mount=*)        spec=$(_mesh_ro_mount "${w#--mount=}") || return 1; out+=("--mount=$spec") ;;
            -v=*|--volume=*)  spec=$(_mesh_ro_volume "${w#*=}") || return 1; out+=("${w%%=*}=$spec") ;;
            -v?*)             spec=$(_mesh_ro_volume "${w#-v}") || return 1; out+=("-v$spec") ;;
            *)                out+=("$w") ;;
        esac
    done
    [[ -z "$next" ]] || return 1
    _arr=(${out[@]+"${out[@]}"})
    _mesh_binds_are_readonly "$1"
}

# 0 when every bind of <array name> is read-only (tmpfs entries aside). The proof after the rewrite, and
# a check of its own for the tests.
_mesh_binds_are_readonly() {   # <array name>
    local -n _chk="$1"
    local w next="" sp
    for w in ${_chk[@]+"${_chk[@]}"}; do
        case "$next" in
            v)     [[ ",${w#*:*:}," == *,ro,* && "$w" == *:*:* ]] || return 1 ;;
            mount) sp=",$w,"; [[ "$sp" == *,type=tmpfs,* || "$sp" == *,readonly,* || "$sp" == *,ro,* || "$sp" == *,readonly=true,* || "$sp" == *,ro=true,* ]] || return 1 ;;
        esac
        next=""
        case "$w" in
            -v|--volume) next=v ;;
            --mount)     next=mount ;;
            --mount=*)   sp=",${w#--mount=},"; [[ "$sp" == *,type=tmpfs,* || "$sp" == *,readonly,* || "$sp" == *,ro,* || "$sp" == *,readonly=true,* || "$sp" == *,ro=true,* ]] || return 1 ;;
            -v=*|--volume=*) sp="${w#*=}"; [[ "$sp" == *:*:* && ",${sp#*:*:}," == *,ro,* ]] || return 1 ;;
            -v?*)        sp="${w#-v}"; [[ "$sp" == *:*:* && ",${sp#*:*:}," == *,ro,* ]] || return 1 ;;
        esac
    done
    [[ -z "$next" ]]
}

# --- Plan 439 R1: a SCREEN container ------------------------------------------------------------
#
# A screen is started by lib/reviewer-launcher.sh through the reviewer peer's own launch path (the
# assistant's wrapper with --mesh-worker: same image resolution, credential gate, login directory and
# secrets file), and differs from a peer only at the very end: NO project mount and no /data, a
# read-only root with a size-capped /tmp, no capability, no-new-privileges, a pids limit, only its
# role's spool directories, the login directory as for a login (no per-project state), and its labels.
# The container runs DETACHED: what it prints (the marked why lines, R12) is read from its Docker log
# by the launcher, never written to a file the wrapper keeps.

# Which screen this launch is, from the launcher's own variables (set by lib/reviewer-launcher.sh on
# the wrapper it starts; a project cannot set NYIA_* variables): plan:<reviewer> | review | pass, or
# nothing for every other launch. 1 = set where it cannot be (fail closed).
_mesh_screen_role() {
    local r="${NYIA_MESH_SCREEN_ROLE:-}"
    [[ -n "$r" ]] || return 0
    [[ "${MESH_WORKER:-false}" == "true" && "${NYIA_MESH_PEER:-}" == "1" && "${NYIA_MESH_ENABLED:-}" == "1" \
       && -n "${NYIA_MESH_SPOOL_ROOT:-}" ]] \
        || { print_error "mesh screen: NYIA_MESH_SCREEN_ROLE is set outside a --reviewer launch - refusing"; return 1; }
    [[ "$r" =~ ^(plan:[a-z][a-z0-9]{1,15}|review|pass)$ ]] || { print_error "mesh screen: unknown screen role - refusing"; return 1; }
    printf '%s' "$r"
}

# Plan 441 R3: THE list of the docker flags a screen argv may hold, kept beside _mesh_screen_argv, the
# one function that emits them (drift test: test_mesh_screens_launch.bats). Default deny: any other flag
# refuses the launch. One row per flag: <flag> <once|many> <value rule> (rules: _mesh_screen_value_ok).
# A `once` flag given twice refuses the launch. Every flag but -d and --read-only takes the next word.
_MESH_SCREEN_FLAGS=(
    "-d once none"
    "--name once name"
    "--read-only once none"
    "--tmpfs once tmp"
    "--cap-drop once all"
    "--security-opt many secopt"
    "--pids-limit once pids"
    "--log-driver once logdriver"
    "--log-opt many logopt"
    "--cap-add many cap"
    "--user once user"
    "--network once network"
    "--add-host once hostgw"
    "--sysctl once ipv6off"
    "--env-file once envfile"
    "-v many bind"
    "--mount many tmpfs"
    "-e many env"
    "--label many label"
    "--pull=never once none"
)
# The variables a screen may receive (-e NAME=value), and the three only the restrict-local start reads.
_MESH_SCREEN_ENV_NAMES="NYIA_MESH_SCREEN NYIA_ASSISTANT_CLI NYIA_SCREEN_REVIEWERS NYIA_SCREEN_FROM NYIA_SCREEN_SESSION NYIA_EGRESS_POLICY NYIA_SCREEN_REVIEWER NYIA_MESH_SCREEN_MODEL"
_MESH_SCREEN_EGRESS_ENV_NAMES="NYIA_TARGET_UID NYIA_TARGET_GID NYIA_EGRESS_ALLOWLIST"
# R6: the capabilities of the peers' egress start (apply nft, empty the bounding set,
# become the mapped user), and nothing else.
_MESH_SCREEN_EGRESS_CAPS="NET_ADMIN SETPCAP SETUID SETGID"

# 0 when <value> satisfies <rule> for a screen of <mode> under <policy> (R3, R6).
_mesh_screen_value_ok() {   # <rule> <value> <policy> <mode>
    local -x LC_ALL=C
    local rule="$1" v="$2" egress=0 f
    [[ "$3" == restrict-local ]] && egress=1
    [[ "$v" != *$'\n'* ]] || return 1
    case "$rule" in
        name)      [[ "$v" =~ ^[A-Za-z0-9][A-Za-z0-9_.-]{0,200}$ ]] ;;
        tmp)       [[ "$v" == "/tmp:rw,nosuid,nodev,size=256m,mode=1777" ]] ;;
        all)       [[ "$v" == ALL ]] ;;
        cap)       (( egress )) && [[ " $_MESH_SCREEN_EGRESS_CAPS " == *" $v "* ]] ;;
        # Plan 442 R14: the only AppArmor value is Nyia's codex profile (an unset or empty constant refuses).
        # Plan 518 R2: the only seccomp value is Nyia's codex filter file, never `unconfined`.
        secopt)    if [[ "$v" == seccomp=* ]]; then
                       f=$(nyia_codex_seccomp_file 2>/dev/null) && [[ -n "$f" && "$v" == "seccomp=$f" ]]
                       return
                   fi
                   [[ "$v" == no-new-privileges \
                      || ( -n "${NYIA_CODEX_APPARMOR_PROFILE:-}" && "$v" == "apparmor=$NYIA_CODEX_APPARMOR_PROFILE" ) ]] ;;
        pids)      [[ "$v" == 256 ]] ;;
        logdriver) [[ "$v" == json-file ]] ;;
        logopt)    [[ "$v" == max-size=20m || "$v" == max-file=5 ]] ;;
        user)      (( ! egress )) && [[ "$v" =~ ^[0-9]{1,10}:[0-9]{1,10}$ ]] ;;
        network)   if [[ "$4" == pass ]]; then [[ "$v" == none ]]
                   elif (( egress )); then [[ "$v" == "$NYIA_EGRESS_BRIDGE_NAME" ]]
                   else [[ "$v" == bridge ]]; fi ;;
        hostgw)    (( egress )) && [[ "$4" != pass && "$v" == host.docker.internal:host-gateway ]] ;;
        ipv6off)   (( egress )) && [[ "$v" == net.ipv6.conf.all.disable_ipv6=1 ]] ;;
        envfile)   [[ "$4" != pass && "$v" == /* ]] ;;
        # Plan 442 R13: <abs>:<abs>, or with :ro / :rw, nothing else. The FORM only: the paths are checked by
        # _mesh_screen_no_project (the source) and _mesh_screen_bad_dst (the target).
        bind)      [[ "$v" =~ ^/[^:]*:/[^:]*(:ro|:rw)?$ ]] ;;
        tmpfs)     [[ ",$v," == *,type=tmpfs,* ]] ;;            # its fields: _mesh_screen_no_project
        env)       [[ "$v" =~ ^([A-Z_]{1,40})= ]] || return 1
                   [[ " $_MESH_SCREEN_ENV_NAMES " == *" ${BASH_REMATCH[1]} "* ]] \
                       || { (( egress )) && [[ " $_MESH_SCREEN_EGRESS_ENV_NAMES " == *" ${BASH_REMATCH[1]} "* ]]; } ;;
        label)     [[ "$v" =~ ^org\.nyia\.(owner|role|assistant|project|reviewer|launcher)= ]] ;;
        *)         return 1 ;;
    esac
}

# R3: default deny over the WHOLE screen argv (`run` and its flags, then the image). Every flag is in
# _MESH_SCREEN_FLAGS, every value passes its rule, a `once` flag, an -e name, a --label key and a
# capability appear once, and the words after the flags are exactly <image>. R6 on top: under
# restrict-local exactly the four capabilities and no --user (the egress start becomes the mapped user
# itself); under any other policy no capability and a --user. 1 = refuse the launch.
_mesh_screen_flags_ok() {   # <policy> <mode> <image> <argv words: run ...>
    local policy="$1" mode="$2" image="$3" w row f once rule key i=0 n
    local -A seen=() keys=()
    shift 3
    [[ "${1:-}" == run ]] || return 1
    shift
    local -a words=("$@")
    n=${#words[@]}
    while (( i < n )); do
        w="${words[i]}"
        [[ "$w" == -* ]] || break
        rule=""
        for row in "${_MESH_SCREEN_FLAGS[@]}"; do
            read -r f once key <<< "$row"
            [[ "$w" == "$f" ]] && { rule="$key"; break; }
        done
        [[ -n "$rule" ]] || return 1                                       # not in the list
        if [[ "$once" == once ]]; then [[ -z "${seen[$w]:-}" ]] || return 1; fi
        seen["$w"]=1
        if [[ "$rule" == none ]]; then i=$((i + 1)); continue; fi
        (( i + 1 < n )) || return 1
        _mesh_screen_value_ok "$rule" "${words[i+1]}" "$policy" "$mode" || return 1
        case "$rule" in
            env)   key="e:${words[i+1]%%=*}" ;;
            label) key="l:${words[i+1]%%=*}" ;;
            cap)   key="c:${words[i+1]}" ;;
            secopt) key="s:${words[i+1]}" ;;
            *)     key="" ;;
        esac
        if [[ -n "$key" ]]; then [[ -z "${keys[$key]+x}" ]] || return 1; keys["$key"]="${words[i+1]#*=}"; fi
        i=$((i + 2))
    done
    # the positional words: the image, and nothing after it
    (( i == n - 1 )) && [[ "${words[i]}" == "$image" && -n "$image" ]] || return 1
    # the hardening every screen carries
    [[ -n "${seen[--read-only]:-}" && -n "${seen[--network]:-}" && -n "${seen[--pids-limit]:-}" \
       && "${keys[e:NYIA_MESH_SCREEN]:-}" == "$mode" ]] || return 1
    [[ -n "${seen[--cap-drop]:-}" && -n "${keys[s:no-new-privileges]+x}" ]] || return 1
    if [[ "$policy" == restrict-local ]]; then
        for f in $_MESH_SCREEN_EGRESS_CAPS; do [[ -n "${keys[c:$f]:-}" ]] || return 1; done
        [[ -z "${seen[--user]:-}" && -n "${seen[--sysctl]:-}" && "${keys[e:NYIA_TARGET_UID]:-}" =~ ^[0-9]{1,10}$ \
           && "${keys[e:NYIA_TARGET_GID]:-}" =~ ^[0-9]{1,10}$ && -n "${keys[e:NYIA_EGRESS_ALLOWLIST]+x}" \
           && "${keys[e:NYIA_EGRESS_POLICY]:-}" == restrict-local ]] || return 1
    else
        [[ -z "${seen[--cap-add]:-}" && -n "${seen[--user]:-}" && "${keys[e:NYIA_EGRESS_POLICY]:-}" != restrict-local ]] || return 1
    fi
}

# The screen's docker argv into SCREEN_ARGV (pure but for `id`; tests assert the real thing).
# $1 container name, $2 image, $3 role (plan:<r> | review | pass), $4 assistant CLI, $5 env file ("" =
# none), $6 project path (labels only: it is never mounted), $7 name of an array of extra security
# args (the codex sandbox's seccomp/AppArmor options, as for a peer). Reads NYIA_MESH_SPOOL_ROOT,
# NYIA_MESH_SCREEN_REVIEWERS, NYIA_MESH_SCREEN_FROM, NYIA_MESH_SCREEN_SESSION, NYIA_MESH_SCREEN_LAUNCHER
# and NYIA_CFG_MOUNT_ARGS (the login mounts; ignored in mode pass).
_mesh_screen_argv() {
    local name="$1" image="$2" role="$3" a="$4" envf="$5" project="$6" mode reviewer="" srole r
    local -n _sec="$7"
    local -a spool=()
    local root="${NYIA_MESH_SPOOL_ROOT:-}" reviewers="${NYIA_MESH_SCREEN_REVIEWERS:-}"
    mode="${role%%:*}"; [[ "$role" == plan:* ]] && reviewer="${role#plan:}"
    case "$mode" in plan) srole=screen-plan ;; review|pass) srole=screen-review ;; *) return 1 ;; esac
    [[ "$reviewers" =~ ^[a-z][a-z0-9]{1,15}(\ [a-z][a-z0-9]{1,15})*$ && "${NYIA_MESH_SCREEN_FROM:-}" =~ ^[a-z][a-z0-9]{1,15}$ \
       && "${NYIA_MESH_SCREEN_SESSION:-}" =~ ^[a-z0-9-]{1,40}$ && "${NYIA_MESH_SCREEN_LAUNCHER:-}" =~ ^[0-9]{1,10}\.[0-9]{1,20}$ ]] \
        || { print_error "mesh screen: bad launch settings"; return 1; }
    # shellcheck disable=SC2086
    mapfile -t spool < <(reviewer_spool_mount_args "$root" "$srole" "$reviewer" $reviewers)
    (( ${#spool[@]} > 0 )) || return 1
    local egress=0 allow="" w
    if [[ "${NYIA_EFFECTIVE_EGRESS_POLICY:-off}" == restrict-local ]]; then
        egress=1
        # The host-built allowlist of this launch (setup_egress_for_launch), as a peer gets it. Mode
        # pass has no network at all: an empty one (a host name could not even be resolved there).
        if [[ "$mode" != pass ]]; then
            [[ -n "${NYIA_SCREEN_EGRESS_ALLOWLIST+x}" ]] \
                || { print_error "mesh screen: restrict-local without the host-built allowlist - refusing"; return 1; }
            allow="$NYIA_SCREEN_EGRESS_ALLOWLIST"
        fi
        ! uses_docker_desktop || { print_error "mesh screen: restrict-local needs native Linux - refusing"; return 1; }
    fi
    SCREEN_ARGV=(run -d --name "$name"
        --read-only --tmpfs "/tmp:rw,nosuid,nodev,size=256m,mode=1777"
        --cap-drop ALL)
    # Plan 441 R6: under restrict-local the screen starts like a peer, through the egress image's own
    # start program (docker/shared/egress-firewall-init.sh, unchanged): as root, it applies the nft
    # firewall, then setpriv becomes the mapped user with the bounding, inheritable and
    # ambient sets empty. These four capabilities are exactly what that needs (apply
    # nft; drop a bounding capability; set uid; set gid), and the watcher checks it holds none
    # (msw_privileges_ok). So no --user here: the start program takes NYIA_TARGET_UID/GID.
    if (( egress )); then
        for w in $_MESH_SCREEN_EGRESS_CAPS; do SCREEN_ARGV+=(--cap-add "$w"); done
    fi
    SCREEN_ARGV+=(--security-opt no-new-privileges --pids-limit 256
        # R6-S1: the json-file driver with room to spare, so rotation cannot drop a marked line that
        # was not collected yet (the launcher follows the log while the screen runs).
        --log-driver json-file --log-opt max-size=20m --log-opt max-file=5)
    if (( egress )); then
        SCREEN_ARGV+=(-e "NYIA_TARGET_UID=$(id -u)" -e "NYIA_TARGET_GID=$(id -g)" -e "NYIA_EGRESS_ALLOWLIST=$allow")
        # the peers' own builders, unchanged; `--x=v` words split in two, the one spelling the guard reads
        # shellcheck disable=SC2046
        for w in $(get_egress_security_args); do
            [[ "$w" == --cap-add=* ]] && continue                     # NET_ADMIN is one of the four above
            if [[ "$w" == --*=* ]]; then SCREEN_ARGV+=("${w%%=*}" "${w#*=}"); else SCREEN_ARGV+=("$w"); fi
        done
    else
        SCREEN_ARGV+=(--user "$(id -u):$(id -g)")
    fi
    if [[ "$mode" == pass ]]; then
        # R5: no CLI call, so no network and no login.
        SCREEN_ARGV+=(--network none)
    else
        if (( egress )); then
            # the peers' network under restrict-local: the egress bridge (its firewall comes from the start)
            for w in $(get_docker_network_args); do
                if [[ "$w" == --*=* ]]; then SCREEN_ARGV+=("${w%%=*}" "${w#*=}"); else SCREEN_ARGV+=("$w"); fi
            done
        else
            # The model lives at the supplier (R2). Never the host's network namespace: the default bridge.
            SCREEN_ARGV+=(--network bridge)
        fi
        SCREEN_ARGV+=(${_sec[@]+"${_sec[@]}"} ${NYIA_CFG_MOUNT_ARGS[@]+"${NYIA_CFG_MOUNT_ARGS[@]}"})
        _mesh_judge_codex_mount "$a" SCREEN_ARGV
        [[ -n "$envf" ]] && SCREEN_ARGV+=(--env-file "$envf")
    fi
    SCREEN_ARGV+=("${spool[@]}"
        -e "NYIA_MESH_SCREEN=$mode" -e "NYIA_ASSISTANT_CLI=$a" -e "NYIA_SCREEN_REVIEWERS=$reviewers"
        -e "NYIA_SCREEN_FROM=$NYIA_MESH_SCREEN_FROM" -e "NYIA_SCREEN_SESSION=$NYIA_MESH_SCREEN_SESSION"
        -e "NYIA_EGRESS_POLICY=${NYIA_EFFECTIVE_EGRESS_POLICY:-off}")
    [[ -n "$reviewer" ]] && SCREEN_ARGV+=(-e "NYIA_SCREEN_REVIEWER=$reviewer")
    # Plan 444 R4: the screen model of the supplier that screens here (none in mode pass: no model runs).
    if [[ "$mode" != pass && -n "${NYIA_MESH_SCREEN_MODEL:-}" ]]; then
        _mesh_screen_model_ok "$NYIA_MESH_SCREEN_MODEL" || { print_error "mesh screen: the screen model has another shape - refusing"; return 1; }
        SCREEN_ARGV+=(-e "NYIA_MESH_SCREEN_MODEL=$NYIA_MESH_SCREEN_MODEL")
    fi
    nyia_container_label_args "$srole" "$a" "$project" "$reviewer"
    # Plan 437 R4: the screen runs the session's image; a custom selection is never pulled.
    nyia_selection_is_local_only && SCREEN_ARGV+=(--pull=never)
    SCREEN_ARGV+=("${NYIA_LABEL_ARGS[@]}" --label "org.nyia.launcher=$NYIA_MESH_SCREEN_LAUNCHER" "$image")
}

# Every mount of a screen argv: none may be the project, inside it, a parent of it or `/`, or land on
# /data or the project's container path. Binds come as `-v <src>:<dst>[:mode]` with an absolute source.
# The only `--mount` accepted is a tmpfs with no source (the protected config's per-launch dirs,
# lib/protected-config.sh nyia_pc_mount_args), at a destination outside those places; every other
# `--mount` (bind, volume, anything with a source), every `-vX` and `--volume=` spelling is refused.
# The spool's own row is checked by reviewer_spool_role_backstop; the flags by _mesh_screen_flags_ok.
# Plan 441 R1: a destination is cleaned as a STRING first (Docker cleans it the same way), so `/./data`,
# `//workspace` and `/x/../data` are the paths they name. Never realpath: a container path is not a
# host path, and resolving it would follow host links.
# shellcheck disable=SC2178,SC2179  # false alarm: "out" is an array in another function
_mesh_screen_clean_path() {   # <path> -> the cleaned path; 1 = not absolute, a `..` part, or a newline
    local p="$1" part out=""
    local -a parts=()
    [[ "$p" == /* && "$p" != *$'\n'* ]] || return 1
    IFS=/ read -r -a parts <<< "$p"
    for part in ${parts[@]+"${parts[@]}"}; do
        case "$part" in
            ""|.) ;;
            ..)   return 1 ;;
            *)    out+="/$part" ;;
        esac
    done
    printf '%s' "${out:-/}"
}
_mesh_screen_bad_dst() {   # <destination> <container path>
    local d c
    d=$(_mesh_screen_clean_path "$1") || return 0
    c=$(_mesh_screen_clean_path "$2") || return 0
    [[ "$c" != / ]] || return 0
    [[ "$d" == / || "$d" == /data || "$d" == /data/* || "$d" == "$c" || "$d" == "$c/"* || "$d" == /workspace* ]]
}
_mesh_screen_no_project() {   # <project path> <container path> <argv words...>
    local project="$1" cpath="$2" w next="" src dst cproj spec kv f
    shift 2
    cproj=$(realpath -m -- "$project" 2>/dev/null || printf '%s' "$project")
    for w in "$@"; do
        case "$next" in
            v)
                src="${w%%:*}"; dst="${w#*:}"; dst="${dst%%:*}"
                [[ "$src" == /* ]] || return 1          # a named volume, or no source at all
                src=$(realpath -m -- "$src" 2>/dev/null || printf '%s' "$src")
                # R2: the project, inside it, a parent of it (that holds it) or the root.
                [[ "$src" == / || "$src" == "$cproj" || "$src" == "$cproj/"* || "$cproj" == "$src/"* ]] && return 1
                _mesh_screen_bad_dst "$dst" "$cpath" && return 1 ;;
            mount)
                spec="$w"; dst=""; f=""
                IFS=, read -r -a kv <<< "$spec"
                for f in "${kv[@]}"; do
                    case "$f" in
                        type=tmpfs) ;;
                        destination=*|dst=*|target=*) [[ -z "$dst" ]] || return 1; dst="${f#*=}" ;;
                        tmpfs-mode=[0-7][0-7][0-7]|tmpfs-mode=[0-7][0-7][0-7][0-7]|tmpfs-size=[0-9]*) ;;
                        *) return 1 ;;          # a source, another type, readonly=false, anything unknown
                    esac
                done
                [[ ",$spec," == *,type=tmpfs,* && -n "$dst" ]] || return 1
                _mesh_screen_bad_dst "$dst" "$cpath" && return 1 ;;
        esac
        next=""
        case "$w" in
            -v|--volume) next=v ;;
            --mount)     next=mount ;;
            --mount=*)   next=""; _mesh_screen_no_project "$project" "$cpath" --mount "${w#--mount=}" || return 1 ;;
            -v?*|--volume=*) return 1 ;;
        esac
    done
    [[ -z "$next" ]]
}

# Start the screen (detached). 0 = started. The secrets file is removed once docker has read it.
_mesh_screen_launch() {   # <role> <image> <assistant> <container name> <project> <container path> <config dir> <env file> <sec array name>
    local role="$1" image="$2" a="$3" name="$4" project="$5" cpath="$6" cfg="$7" envf="$8" rc=0 srole reviewer=""
    [[ "$role" == plan:* ]] && reviewer="${role#plan:}"
    # Plan 441 R6: restrict-local grants the four start capabilities; the image must first pass the
    # peers' own checks: a trusted source, then a genuine egress-hardened image (label, entrypoint,
    # firewall version).
    if [[ "${NYIA_EFFECTIVE_EGRESS_POLICY:-off}" == restrict-local ]]; then
        _is_trusted_egress_source "$image" \
            || { print_error "mesh screen: '$image' is not from a trusted source; under restrict-local a screen starts only from a trusted egress image - refusing"; return 1; }
        is_egress_hardened_image "$image" \
            || { print_error "mesh screen: '$image' is not a genuine egress-hardened image, or its firewall is too old (run 'nyia update', or build your own image again with --egress) - refusing"; return 1; }
    fi
    if [[ "$role" != pass ]]; then
        nyia_shared_config_mount_args "$a" "$cfg" login || { print_error "mesh screen: the login directory could not be prepared"; return 1; }
    else
        NYIA_CFG_MOUNT_ARGS=(); envf=""
    fi
    _mesh_screen_argv "$name" "$image" "$role" "$a" "$envf" "$project" "$9" || return 1
    if [[ "$role" == plan:* ]]; then srole=screen-plan; else srole=screen-review; fi
    reviewer_spool_role_backstop "$NYIA_MESH_SPOOL_ROOT" "$srole" "$reviewer" "$NYIA_MESH_SCREEN_REVIEWERS" "${SCREEN_ARGV[@]}" || return 1
    _mesh_screen_no_project "$project" "$cpath" "${SCREEN_ARGV[@]}" \
        || { print_error "mesh screen: a project mount reached the screen's argv - refusing"; return 1; }
    # Plan 441 R3: default deny over every flag, value and positional word of the argv.
    _mesh_screen_flags_ok "${NYIA_EFFECTIVE_EGRESS_POLICY:-off}" "${role%%:*}" "$image" "${SCREEN_ARGV[@]}" \
        || { print_error "mesh screen: the screen's argv holds a flag or a value outside its fixed list - refusing"; return 1; }
    # Plan 441 R5: Docker resolves each bind source only now: the same last-moment recheck as a session.
    _mesh_screen_recheck_sources "$cfg" || return 1
    docker "${SCREEN_ARGV[@]}" >/dev/null || rc=$?
    return "$rc"
}

# Plan 441 R5: the Plan 373 last-moment recheck over the bind sources of SCREEN_ARGV (the login
# directory and the spool rows): each must still exist and not be a link, as for a session's mounts
# (nyia_recheck_mount_sources reads VOLUME_ARGS, so it gets the screen's binds), then the protected
# config recheck (nyia_pc_recheck) and the project state recheck (nyia_ps_recheck). Plan 442 R15: all
# three are mandatory: when any of them is not loaded, the screen is refused. 1 = refuse.
_mesh_screen_recheck_sources() {   # <config dir>
    local cfg="$1" i fn
    local -a VOLUME_ARGS=()
    for (( i = 0; i + 1 < ${#SCREEN_ARGV[@]}; i++ )); do
        [[ "${SCREEN_ARGV[i]}" == -v ]] && VOLUME_ARGS+=(-v "${SCREEN_ARGV[i+1]}")
    done
    for fn in nyia_recheck_mount_sources nyia_pc_recheck nyia_ps_recheck; do
        declare -f "$fn" >/dev/null 2>&1 \
            || { print_error "mesh screen: the recheck $fn is not loaded - refusing"; return 1; }
    done
    nyia_recheck_mount_sources "$cfg" || return 1
    nyia_pc_recheck "$cfg" "$cfg" || return 1
    nyia_ps_recheck "$cfg" "$cfg" || return 1
    return 0
}

# Plan 313f: resolve + launch the --reviewer peers. Thin glue over lib/reviewer-launcher.sh (host-only,
# both layouts). Refuses nonsensical combinations before anything starts.
# $1 principal CLI, $2 project path, $3 the principal's resolved image.
# Plan 369a: the role mounts of THIS container into <array name>: a --mesh-worker is the reviewer
# <assistant>, anything else is the session (it reads every attached reviewer's reviews).
_mesh_spool_role_args() {   # <array name> <assistant CLI>
    local -n _out="$1"; local a="$2"
    declare -f reviewer_spool_mount_args >/dev/null 2>&1 || {
        local lib="$script_dir/../lib/reviewer-spool.sh"
        [[ -f "$lib" ]] || lib="$HOME/.local/lib/nyiakeeper/reviewer-spool.sh"
        # shellcheck disable=SC1090
        source "$lib" 2>/dev/null || { print_error "mesh: reviewer-spool.sh not found"; return 1; }
    }
    if [[ "${MESH_WORKER:-false}" == "true" ]]; then
        mapfile -t _out < <(reviewer_spool_mount_args "$NYIA_MESH_SPOOL_ROOT" reviewer "$a" "$a")
    else
        # shellcheck disable=SC2086
        mapfile -t _out < <(reviewer_spool_mount_args "$NYIA_MESH_SPOOL_ROOT" session "" ${NYIA_MESH_REVIEWERS:-})
    fi
    (( ${#_out[@]} > 0 )) || { print_error "mesh: no spool mounts for this container - refusing"; return 1; }
}

# nyia_launch_preflight <principal> <project> <nyia home> <profile> — Plan 388 R7, with --reviewer only:
# each reviewer runs headless (</dev/null, output in peer-<rv>.log), so the questions its launch would
# meet are asked here first, in the main terminal: (a) Plan 389's first protected launch question for
# EACH reviewer assistant (the principal's was asked by run_assistant); (b) the 388 gates for every gated
# project file (settings for all the assistants of this launch, the allowlist under restrict-local, the
# exclusions.conf and every nested one). The answers are final: NYIA_388_PREFLIGHT_DONE=1 makes every
# later gate of this launch verify without asking (a "no" or a later change = the fallback + one notice).
nyia_launch_preflight() {
    local principal="$1" project="$2" home="$3" profile="$4" rv auth rel
    local -a rvs=()
    for rv in ${MESH_REVIEWERS:-}; do
        rv="${rv#nyia-}"
        [[ "$rv" =~ ^[a-z][a-z0-9-]{0,31}$ && "$rv" != "$principal" ]] || continue   # the launcher reports it
        [[ " ${rvs[*]-} " == *" $rv "* ]] && continue
        rvs+=("$rv")
    done
    for rv in ${rvs[@]+"${rvs[@]}"}; do
        auth="$(resolve_assistant_auth_dir "$home" "$rv" "$profile")" || return 1
        # A subshell: the principal's own protected-config state (NYIA_PC_*) must not change.
        ( nyia_pc_launch_prepare "$rv" "$auth" "$home" ) || { print_error "the reviewer $rv cannot start: its protected config could not be prepared (see above)"; return 1; }
    done
    _nyia_load_project_trust || return 1
    _NYIA_PT_ASK=1
    nyia_pt_gate_settings "$project" "$principal" ${rvs[@]+"${rvs[@]}"} || return $?
    nyia_egress_config_ok "$project" || return 1   # Plan 502 R2: before any peer starts
    if [[ "$(resolve_config_value_raw NYIA_NETWORK_EGRESS_POLICY "$principal" "$project" 2>/dev/null)" == restrict-local ]]; then
        nyia_pt_effective_allowlist "$project" >/dev/null || return 1
    fi
    # Review SF5: the control-path guard first (links, FIFOs, second hard links), as the mount does.
    local _guard=true
    declare -f nyia_control_path_guard >/dev/null 2>&1 || _guard=false
    if [[ "${ENABLE_MOUNT_EXCLUSIONS:-true}" == true ]]; then
        if [[ "$_guard" == true ]]; then nyia_control_path_guard "$project" || return 1; fi
        nyia_pt_gate_exclusions "$project" record || return 1
    fi
    while IFS= read -r -d '' rel <&3; do   # fd 3: the gate asks on stdin
        [[ -n "$rel" && -e "$project/$rel/.nyiakeeper/exclusions.conf" ]] || continue
        if [[ "$_guard" == true ]]; then nyia_control_path_guard "$project/$rel" || return 1; fi
        nyia_pt_gate_exclusions "$project/$rel" record || return 1
    done 3< <(nyia_pt_nested_nyia_dirs "$project")
    # Review SF1/SF2: a NON-consolidated workspace member's own nyia.conf (its cutoff; git members, as the
    # cutoff loop) and exclusions.conf, asked here like the root's (a consolidated member has neither).
    if [[ "${WORKSPACE_MODE:-}" == true ]]; then
        declare -f nyia_ws_load_consolidated >/dev/null 2>&1 && nyia_ws_load_consolidated "$project"
        if [[ "${NYIA_WS_CONSOLIDATED:-}" != true ]]; then
            local m
            for m in ${WORKSPACE_REPOS[@]+"${WORKSPACE_REPOS[@]}"}; do
                [[ -n "$m" ]] || continue
                if [[ -d "$m/.git" ]]; then nyia_pt_gate_member_settings "$m" || return 1; fi
                [[ "${ENABLE_MOUNT_EXCLUSIONS:-true}" == true && -e "$m/.nyiakeeper/exclusions.conf" ]] || continue
                if [[ "$_guard" == true ]]; then nyia_control_path_guard "$m" || return 1; fi
                nyia_pt_gate_exclusions "$m" record || return 1
            done
        fi
    fi
    export NYIA_388_PREFLIGHT_DONE=1
    return 0
}

launch_mesh_reviewers() {
    local principal="$1" project="$2" image="$3" lib set
    if [[ "${MESH_WORKER:-false}" == "true" ]]; then
        print_error "--reviewer cannot be combined with --mesh-worker (a worker does not own peers)"; return 1
    fi
    # Never let a value already exported in the user's shell reach the peers or the session: this
    # variable means "peers the launcher saw come up" and only the launcher may say so (review r2).
    unset NYIA_MESH_REVIEWERS NYIA_MESH_PLAN_SENTINEL
    lib="$script_dir/../lib/reviewer-launcher.sh"
    [[ -f "$lib" ]] || lib="$HOME/.local/lib/nyiakeeper/reviewer-launcher.sh"
    [[ -f "$lib" ]] || { print_error "reviewer launcher library not found"; return 1; }
    # shellcheck disable=SC1090
    source "$lib" || return 1
    # shellcheck disable=SC2086
    set=$(reviewer_validate_set "$principal" ${MESH_REVIEWERS}) || return 1
    # The image passed is the PRINCIPAL's only when the human chose one (--image); a registry default
    # resolves per peer inside the sibling wrapper.
    local chosen=""; [[ -n "${DOCKER_IMAGE:-}" ]] && chosen="$image"
    # An image/flavor given for a reviewer that is not in the validated set is a typo, not a no-op.
    local _pair
    for _pair in ${MESH_REVIEWER_IMAGES:-} ${MESH_REVIEWER_FLAVORS:-}; do
        [[ " $set " == *" ${_pair%%=*} "* ]] \
            || { print_error "--reviewer-image/--reviewer-flavor given for '${_pair%%=*}', which is not a launched reviewer"; return 1; }
    done
    # Plan 439 R21: the Shieldstral plan sentinel is no longer part of the review flow (no preflight, no
    # pull, no start): the two screens below take its place.
    # Build identity (A3): the session's image must carry the mesh code this host runs. Checked before
    # any reviewer starts; each reviewer's wrapper checks its own image the same way (worker path).
    # Plan 444 R4: each supplier's screen model, checked BEFORE any container starts (the identity check
    # below already runs one).
    # shellcheck disable=SC2086
    reviewer_resolve_screen_models "$project" "$principal" $set || return 1
    reviewer_image_identity_check "$image" "session ($principal)" || return $?
    # shellcheck disable=SC2086
    REVIEWER_IMAGE_OVERRIDES="${MESH_REVIEWER_IMAGES:-}" REVIEWER_FLAVOR_OVERRIDES="${MESH_REVIEWER_FLAVORS:-}" \
        reviewer_launch_peers "$principal" "$project" "$chosen" "$script_dir" "${MESH_MAX_MINUTES:-}" \
        "${MESH_REVIEWER_STRICT:-false}" $set || return $?
    # Exported AFTER the peers are launched (they must not inherit it) and from the launcher's own
    # list of peers that came up: this is what the session may address with /nyia-plan-review request.
    export NYIA_MESH_REVIEWERS="${_RV_STARTED[*]}"
    print_info "💡 In the session: /nyia-plan-review request <plan-number>  asks ${NYIA_MESH_REVIEWERS// /, } to review that plan"
    # Plan 439 R1: the SCREENS, with EVERY --reviewer session (no flag, no way to skip them): one plan
    # screen per reviewer (that reviewer's supplier) and one review screen (this session's supplier).
    # Started AFTER the reviewers (they must not inherit the variable below) and strict: no screens,
    # no session.
    REVIEWER_IMAGE_OVERRIDES="${MESH_REVIEWER_IMAGES:-}" REVIEWER_FLAVOR_OVERRIDES="${MESH_REVIEWER_FLAVORS:-}" \
        reviewer_launch_screens "$project" "$principal" "$chosen" "$script_dir" "${_RV_STARTED[@]}" || return $?
    export NYIA_MESH_PLAN_SENTINEL=1
    print_info "💡 Every plan sent for review is screened by the reviewer's supplier, and every review by this session's supplier, before the other side reads it. Why something was stopped or flagged: nyia mesh why"
}

# === INTELLIGENT BRANCH MANAGEMENT ===

# Get list of protected branches that should never be used as work branches
# Hardcoded minimum (main, master) + additive config (global + project) + dynamic detection
get_protected_branches() {
    local project_path="${1:-.}"
    local -a protected_branches=()

    # 1. Hardcoded minimum (cannot be removed)
    protected_branches=("main" "master")

    # 2. Read NYIA_PROTECTED_BRANCHES from both config files directly
    #    (bypasses standard precedence override — we want union, not override)
    local global_conf="${NYIA_CONFIG_HOME:-${HOME}/.config/nyiakeeper/config}/nyia.conf"
    local project_conf="${project_path}/.nyiakeeper/nyia.conf"
    local config_value
    for conf_file in "$global_conf" "$project_conf"; do
        if [[ -f "$conf_file" ]]; then
            # Plan 376 R2: the project's file is container-writable, so it is read no-follow.
            local _pb_text=""
            if [[ "$conf_file" == "$project_conf" ]]; then _pb_text="$(nyia_safe_read_project_conf "$conf_file")" || _pb_text=""
            else _pb_text="$(cat -- "$conf_file" 2>/dev/null)" || _pb_text=""
            fi
            config_value=$(grep -E '^NYIA_PROTECTED_BRANCHES=' <<<"$_pb_text" 2>/dev/null | tail -1 | cut -d= -f2- | tr -d '"' | tr -d "'" | sed 's/#.*//')
            if [[ -n "$config_value" ]]; then
                IFS=',' read -ra extra_branches <<< "$config_value"
                # Trim whitespace from each branch name
                for i in "${!extra_branches[@]}"; do
                    extra_branches[$i]=$(echo "${extra_branches[$i]}" | xargs)
                done
                protected_branches+=("${extra_branches[@]}")
            fi
        fi
    done

    # 3. Dynamic: git default branch
    local default_branch
    default_branch=$(nyia_host_git "$project_path" symbolic-ref refs/remotes/origin/HEAD 2>/dev/null | sed 's|refs/remotes/origin/||')
    [[ -n "$default_branch" ]] && protected_branches+=("$default_branch")

    # 4. Dynamic: GitHub API protected branches (if gh available)
    if command -v gh &>/dev/null; then
        local gh_protected
        gh_protected=$(gh api repos/:owner/:repo/branches --jq '.[] | select(.protected==true) | .name' 2>/dev/null || true)
        while IFS= read -r branch; do
            [[ -n "$branch" ]] && protected_branches+=("$branch")
        done <<< "$gh_protected"
    fi

    # Deduplicate and output
    printf '%s\n' "${protected_branches[@]}" | sort -u | grep -v '^$'
}

# Check if a branch is protected (hardcoded + config + dynamic)
is_protected_branch() {
    local branch="$1"
    local project_path="${2:-.}"
    get_protected_branches "$project_path" | grep -qxF -- "$branch"
}

# Resolve the branch name to switch to when on a protected branch.
# Pure logic, no TTY dependency — unit-testable.
resolve_branch_on_protected() {
    local assistant_name="$1"
    local user_input="$2"
    local default_name; default_name="${assistant_name}-$(date +%Y-%m-%d-%H%M%S)"
    echo "${user_input:-$default_name}"
}

# _nyia_branch_name_ok <name> — 0 when git accepts it as a branch name. A leading '-' is refused first: git would read it as
# an option, and a branch with such a name can exist. The refs/heads/ form also refuses '@{-1}'.
_nyia_branch_name_ok() {
    [[ -n "$1" && "$1" != -* && "$1" != HEAD ]] && nyia_host_git --no-repo check-ref-format "refs/heads/$1" 2>/dev/null
}

# _nyia_branch_exists <project> <name> — a local branch with exactly this name.
_nyia_branch_exists() {
    nyia_host_git "$1" show-ref --verify --quiet "refs/heads/$2" 2>/dev/null
}

# _nyia_checkout_branch <project> <name> — check out an EXISTING local branch (Plan 500). WHY not a plain
# `git checkout <name>`: git reads a text that is no branch as a path, and restores that path over unsaved edits. The final
# `--` says "not a path"; --no-guess says "no branch made from a remote one".
_nyia_checkout_branch() {
    _nyia_branch_name_ok "$2" && _nyia_branch_exists "$1" "$2" || return 1
    nyia_host_git "$1" checkout --no-guess "$2" --
}

# Switch to or create a branch. Returns 0 only when the project then is on that branch.
switch_to_branch() {
    local branch_name="$1"
    local project_path="$2"
    local now
    _nyia_branch_name_ok "$branch_name" || return 1
    if _nyia_branch_exists "$project_path" "$branch_name"; then
        _nyia_checkout_branch "$project_path" "$branch_name" 2>/dev/null || return 1
    else
        nyia_host_git "$project_path" checkout --no-track -b "$branch_name" 2>/dev/null || return 1
    fi
    now="$(get_current_branch "$project_path")"
    [[ "$now" == "$branch_name" ]] && return 0
    print_error "Asked for branch '$(nyia_show_config_text "$branch_name")', but the project is on '$(nyia_show_config_text "$now")'"
    return 1
}

# Prompt user for a branch name when on a protected branch.
# Interactive: reads from TTY, validates against protected list, switches.
# Non-interactive: prints error with suggested command, exits 1.
prompt_branch_on_protected() {
    local assistant_name="$1"
    local current_branch="$2"
    local project_path="$3"

    # Plan 265: identify the triggering repo in the canonical Plan 222 format
    # "basename (full_path)" so workspace-mode users know which RW repo to act on.
    local repo_label
    repo_label="$(basename "$project_path") ($project_path)"

    print_warning "You're on protected branch '$(nyia_show_config_text "$current_branch")' in $(nyia_show_config_text "$repo_label")."

    # Plan 386: an unattended run answers nothing here (the else branch refuses with the fix).
    if [[ -t 0 && -z "${NYIA_RUN_SKILL_CLI:-}" ]]; then
        local user_input default_name
        default_name=$(resolve_branch_on_protected "$assistant_name" "")
        read -r -p "Branch name [$default_name]: " user_input
        local branch_name
        branch_name=$(resolve_branch_on_protected "$assistant_name" "$user_input")
        # Validate the chosen branch is not itself protected
        if is_protected_branch "$branch_name" "$project_path"; then
            print_error "Branch '$(nyia_show_config_text "$branch_name")' is also protected. Choose a non-protected branch."
            exit 1
        fi
        if ! switch_to_branch "$branch_name" "$project_path"; then
            print_error "Cannot create or switch to branch '$(nyia_show_config_text "$branch_name")'"
            exit 1
        fi
        print_info "Switched to branch: $(nyia_show_config_text "$branch_name")"
        export NYIA_WORK_BRANCH="$branch_name"
    else
        local default_name
        default_name=$(resolve_branch_on_protected "$assistant_name" "")
        print_error "On protected branch '$(nyia_show_config_text "$current_branch")' in $(nyia_show_config_text "$repo_label") (non-interactive mode)"
        print_fix "Use: nyia-${assistant_name} --work-branch $default_name --create"
        exit 1
    fi
}

# Validate a work branch name for security and policy
validate_work_branch() {
    local branch_name="$1"
    local project_path="${2:-$(pwd)}"
    
    # Validate input format first
    if ! validate_branch_name "$branch_name" >/dev/null 2>&1; then
        print_error "Invalid work branch name format: '$(nyia_show_config_text "$branch_name")'"
        print_info "Work branch names can only contain: a-z A-Z 0-9 . / _ -"
        return 1
    fi
    if ! _nyia_branch_name_ok "$branch_name"; then
        print_error "Git does not accept this as a branch name: '$(nyia_show_config_text "$branch_name")'"
        return 1
    fi

    # Get list of protected branches
    local protected_branches
    protected_branches=$(get_protected_branches "$project_path" 2>/dev/null)
    
    # Check if branch is protected
    while IFS= read -r protected_branch; do
        if [[ -n "$protected_branch" && "$branch_name" == "$protected_branch" ]]; then
            print_error "Cannot use protected branch as work branch: '$(nyia_show_config_text "$branch_name")'"
            print_info "Protected branches detected:"
            while IFS= read -r _pb_line; do
                [[ -z "$_pb_line" ]] || echo "  - $(nyia_show_config_text "$_pb_line")"
            done <<< "$protected_branches"
            print_info "Use a feature branch name like: feature/$(nyia_show_config_text "$branch_name")"
            return 1
        fi
    done <<< "$protected_branches"
    
    return 0
}

# Check if branch exists locally, remotely, or not at all
check_branch_existence() {
    local branch_name="$1"
    local project_path="${2:-$(pwd)}"

    cd "$project_path" || return 3

    # Check local branches FIRST (no network needed)
    if _nyia_branch_exists "$PWD" "$branch_name"; then
        echo "local"
        return 0
    fi

    # Plan 375 OWNER-4: no host fetch. A fetch against a named remote runs the program in
    # remote.<name>.uploadpack, which the container can write; -c cannot blank it (git takes the
    # repo's value first, reproduced). The remote-tracking refs already present decide.

    # Check remote branches - handle both "origin/branch" and "branch" formats
    local clean_branch="$branch_name"
    if [[ "$branch_name" =~ ^origin/ ]]; then
        clean_branch="${branch_name#origin/}"
    fi

    # Look for the branch on any remote
    if nyia_host_git "$PWD" branch -r | grep -qE "(^|\s+)[^/]+/$clean_branch$"; then
        echo "remote"
        return 0
    fi

    # Branch doesn't exist anywhere
    echo "none"
    return 1
}

# Removed fuzzy matching - just show available branches

# Create or switch to work branch (FIXED - no more surprise branch creation!)
# Parameter 5 (create_mode): "true" to create branch if missing, "false" for switch-only
create_or_switch_work_branch() {
    local assistant_name="$1"
    local work_branch="$2"
    local base_branch="$3"
    local project_path="${4:-$(pwd)}"
    local create_mode="${5:-false}"

    cd "$project_path" || {
        print_error "Cannot access project path: $project_path"
        return 1
    }

    # Validate work branch first
    if ! validate_work_branch "$work_branch" "$project_path"; then
        return 1
    fi

    # 🔥 NEW: Check if branch actually exists before doing anything
    local existence_status
    existence_status=$(check_branch_existence "$work_branch" "$project_path")

    case "$existence_status" in
        "local")
            # Switch to existing local branch
            if [[ "$create_mode" == "true" ]]; then
                print_info "ℹ️  Branch '$work_branch' already exists locally, switching to it"
            else
                print_info "🔄 USING existing local branch: $work_branch"
            fi
            _nyia_checkout_branch "$PWD" "$work_branch" || {
                print_error "Failed to switch to existing branch: $work_branch"
                return 1
            }
            print_success "✅ Now using work branch: $work_branch"
            ;;
        "remote")
            # Checkout remote branch as local tracking branch
            if [[ "$create_mode" == "true" ]]; then
                print_info "ℹ️  Branch '$work_branch' exists on remote, checking out locally"
            else
                print_info "🌐 CHECKING OUT remote branch as local: $work_branch"
            fi
            local clean_branch="$work_branch"
            [[ "$work_branch" =~ ^origin/ ]] && clean_branch="${work_branch#origin/}"

            # Find the actual remote reference
            local remote_ref; remote_ref="$(nyia_host_git "$PWD" branch -r | grep -E "(^|\s+)[^/]+/$clean_branch$" | head -1 | sed 's/^[[:space:]]*//')" || true

            nyia_host_git "$PWD" checkout -b "$clean_branch" "$remote_ref" || {
                print_error "Failed to checkout remote branch: $remote_ref"
                return 1
            }
            print_success "✅ Created local tracking branch: $clean_branch from $remote_ref"
            ;;
        "none")
            # Branch doesn't exist - behavior depends on create_mode
            if [[ "$create_mode" == "true" ]]; then
                # Create mode: create the branch from base_branch
                print_info "🆕 Creating new branch: $work_branch from $(nyia_show_config_text "$base_branch")"
                nyia_host_git "$PWD" checkout -b "$work_branch" "$base_branch" || {
                    print_error "Failed to create branch: $work_branch from $(nyia_show_config_text "$base_branch")"
                    return 1
                }
                print_success "✅ Created and switched to new branch: $work_branch"
            else
                # Switch-only mode: error with helpful suggestions
                print_error "❌ Branch '$work_branch' does not exist locally or on remote"
                echo ""
                print_info "📍 Available local branches:"
                nyia_host_git "$PWD" branch | sed 's/^[* ]*/    /' | head -10
                echo ""
                print_info "🌐 Available remote branches:"
                nyia_host_git "$PWD" branch -r | sed 's/^[[:space:]]*/    /' | head -10
                echo ""
                print_info "💡 To CREATE this branch, use --create flag:"
                print_info "    nyia-$assistant_name --work-branch $work_branch --create"
                print_info "    nyia-$assistant_name --work-branch $work_branch --create --base-branch develop"
                echo ""
                print_info "💡 Or create a timestamped branch instead:"
                print_info "    nyia-$assistant_name --base-branch main     # Creates timestamped branch from main"
                print_info "    nyia-$assistant_name                        # Creates timestamped branch from current"
                echo ""
                print_error "🚫 STOPPED: Branch does not exist. Use --create or check spelling."
                return 1
            fi
            ;;
        *)
            print_error "Failed to check branch existence"
            return 1
            ;;
    esac

    return 0
}

# Enhanced branch creation that supports both timestamped and work branches
# Parameter 5 (create_mode): passed to create_or_switch_work_branch for --create flag
create_assistant_branch() {
    local assistant_name="$1"
    local project_path="$2"
    local base_branch="${3:-}"  # Optional base branch
    local work_branch="${4:-}"  # Optional work branch name
    local create_mode="${5:-false}"  # Optional create mode for --create flag

    cd "$project_path" || return 1

    # Check for empty repository (no commits yet)
    if ! has_commits "$project_path"; then
        print_error "Repository has no commits - cannot create branch"
        print_info "Please make an initial commit first: git commit --allow-empty -m 'Initial commit'"
        return 1
    fi

    # If base_branch is empty, use current branch
    if [[ -z "$base_branch" ]]; then
        base_branch=$(get_current_branch "$project_path")
        if [[ -z "$base_branch" ]] || [[ "$base_branch" == "no-git" ]]; then
            print_error "Cannot determine current branch"
            return 1
        fi
        if [[ "$base_branch" == HEAD ]]; then _nyia_say_detached_head; return 1; fi
    fi

    if [[ -n "$work_branch" ]]; then
        # Use specified work branch (with validation)
        # Pass create_mode to allow branch creation with --create flag
        if ! create_or_switch_work_branch "$assistant_name" "$work_branch" "$base_branch" "$project_path" "$create_mode"; then
            # STOP EXECUTION if work branch fails
            return 1
        fi
    else
        # Default behavior - create timestamped branch
        local timestamp; timestamp="$(date +%Y-%m-%d-%H%M%S)"
        local timestamped_branch="${assistant_name}-${timestamp}"
        
        print_info "Creating timestamped branch: $timestamped_branch from $(nyia_show_config_text "$base_branch")"
        nyia_host_git "$PWD" checkout -b "$timestamped_branch" "$base_branch" || {
            print_error "Failed to create timestamped branch"
            return 1
        }
        print_success "Created and switched to branch: $timestamped_branch"
    fi
    
    return 0
}

# === WORKSPACE BRANCH SYNCHRONIZATION (Plan 103) ===

# Warn about RW workspace repos on different branches than the work branch.
# Only prints if at least one RW repo differs. Returns 0 always (never fails).
# Arguments:
#   $1 - work branch name
# Globals Read:
#   WORKSPACE_REPOS - array of workspace repo paths
#   WORKSPACE_REPO_MODES - array of access modes (ro/rw)
warn_workspace_branch_mismatch() {
    local work_branch="$1"
    local mismatches=()

    local i
    for ((i=0; i<${#WORKSPACE_REPOS[@]}; i++)); do
        local repo="${WORKSPACE_REPOS[i]}"
        local mode="${WORKSPACE_REPO_MODES[i]:-rw}"

        # Skip RO repos
        [[ "$mode" == "ro" ]] && continue

        # Get current branch
        local repo_branch
        repo_branch=$(get_current_branch "$repo" 2>/dev/null) || continue

        if [[ "$repo_branch" != "$work_branch" ]]; then
            mismatches+=("  $(nyia_show_config_text "$(basename "$repo")") ($(nyia_show_config_text "$repo")) [$mode]: $(nyia_show_config_text "$repo_branch")")
        fi
    done

    if [[ ${#mismatches[@]} -gt 0 ]]; then
        print_warning "Workspace repos on different branches than '$work_branch':"
        local m
        for m in "${mismatches[@]}"; do
            echo "$m" >&2   # 410-safe: each part escaped when the line was built (Plan 415)
        done
        print_info "To auto-sync branches, set workspace_sync=true in config or workspace.conf"
    fi

    return 0
}

# Captures current branch for main project and all workspace repos
# Sets global associative array: ORIGINAL_BRANCHES[repo_path]=branch_name
# Arguments:
#   $1 - main_project_path
# Globals Read:
#   WORKSPACE_REPOS - array of workspace repo paths
# Globals Set:
#   ORIGINAL_BRANCHES - associative array (repo_path → branch_name)
# Returns:
#   0 - always (capture doesn't fail)
capture_original_branches() {
    local main_project="$1"

    # Declare global associative array
    declare -gA ORIGINAL_BRANCHES
    ORIGINAL_BRANCHES=()

    # Capture main project — skip workspace root only if it's NOT a git repo
    if [[ "$WORKSPACE_MODE" != "true" ]] || [[ "${WORKSPACE_ROOT_IS_GIT:-false}" == "true" ]]; then
        ORIGINAL_BRANCHES["$main_project"]=$(get_current_branch "$main_project")
        print_verbose "Captured original branch for main: $(nyia_show_config_text "${ORIGINAL_BRANCHES[$main_project]}")"
    else
        print_verbose "Workspace mode: skipping branch capture for workspace root (no git)"
    fi

    # Capture each workspace repo (skip RO repos — they don't get branch operations)
    local i
    for ((i=0; i<${#WORKSPACE_REPOS[@]}; i++)); do
        local repo="${WORKSPACE_REPOS[i]}"
        local mode="${WORKSPACE_REPO_MODES[i]:-rw}"
        if [[ "$mode" == "ro" ]]; then
            print_verbose "Skipping branch capture for RO repo: $repo"
            continue
        fi
        ORIGINAL_BRANCHES["$repo"]=$(get_current_branch "$repo")
        print_verbose "Captured original branch for $(nyia_show_config_text "$repo"): $(nyia_show_config_text "${ORIGINAL_BRANCHES[$repo]}")"
    done
}

# Rolls back all repos to their original branches and deletes work branch
# Arguments:
#   $1 - work_branch: the branch to delete
# Globals Read:
#   ORIGINAL_BRANCHES - associative array (repo_path → original_branch)
#   REPOS_WITH_NEW_BRANCH - array of repos where we created the branch
# Returns:
#   0 - rollback succeeded (or best effort)
#   1 - rollback had errors (but still attempted all)
rollback_all_branches() {
    local work_branch="$1"
    local rollback_errors=0
    local current_dir; current_dir="$(pwd)"

    print_warning "Rolling back branch '$work_branch' from all repositories..."

    # Rollback in reverse order (last created first)
    for ((i=${#REPOS_WITH_NEW_BRANCH[@]}-1; i>=0; i--)); do
        local repo="${REPOS_WITH_NEW_BRANCH[i]}"
        local original="${ORIGINAL_BRANCHES[$repo]}"

        print_verbose "Rolling back $(nyia_show_config_text "$repo") to $(nyia_show_config_text "$original")"

        if ! cd "$repo" 2>/dev/null; then
            print_warning "Cannot cd to $(nyia_show_config_text "$repo") for rollback"
            rollback_errors=$((rollback_errors + 1))
            continue
        fi

        # Switch back to original branch
        if [[ "$original" == -* ]] || ! nyia_host_git "$PWD" checkout --no-guess "$original" -- 2>/dev/null; then
            print_warning "Cannot checkout $(nyia_show_config_text "$original") in $(nyia_show_config_text "$repo")"
            rollback_errors=$((rollback_errors + 1))
        fi

        # Only delete the branch if WE created it (not if it already existed)
        if [[ "${BRANCH_WAS_CREATED[$repo]}" == "true" ]]; then
            if _nyia_branch_exists "$PWD" "$work_branch"; then
                if ! nyia_host_git "$PWD" branch -D "$work_branch" 2>/dev/null; then
                    print_warning "Cannot delete branch $work_branch in $repo"
                    rollback_errors=$((rollback_errors + 1))
                else
                    print_verbose "Deleted branch $work_branch from $repo"
                fi
            fi
        else
            print_verbose "Keeping existing branch $work_branch in $repo (not created by us)"
        fi
    done

    # Return to original directory
    cd "$current_dir"

    if [[ $rollback_errors -gt 0 ]]; then
        print_warning "Rollback completed with $rollback_errors errors"
        return 1
    fi

    print_verbose "Rollback completed successfully"
    return 0
}

# Synchronizes work branch across all workspace repositories
# If any repo fails, rolls back ALL repos (including main project) to original state
# Arguments:
#   $1 - main_project: path to main project
#   $2 - work_branch: the branch name to sync
#   $3 - create_mode: "true" to create if missing (default), "false" for switch-only
# Globals Read:
#   WORKSPACE_REPOS - array of workspace repo paths
# Returns:
#   0 - Success (all repos on same branch)
#   1 - Failure (all repos rolled back to original state)
sync_workspace_branches() {
    local main_project="$1"
    local work_branch="$2"
    local create_mode="${3:-true}"
    local current_dir; current_dir="$(pwd)"

    # Early exit if no workspace repos
    if [[ ${#WORKSPACE_REPOS[@]} -eq 0 ]]; then
        print_verbose "No workspace repos to sync"
        return 0
    fi

    print_verbose "Syncing branch '$work_branch' to ${#WORKSPACE_REPOS[@]} workspace repos"

    # ORIGINAL_BRANCHES should already be set by run_assistant() before create_assistant_branch()
    # This ensures we have the true original branches, not the work branch

    # Step 1: Track repos where we successfully create/switch branch
    declare -ga REPOS_WITH_NEW_BRANCH
    REPOS_WITH_NEW_BRANCH=()

    # Track which repos had branch CREATED vs just SWITCHED
    # Only delete branches we created, not existing ones!
    declare -gA BRANCH_WAS_CREATED
    BRANCH_WAS_CREATED=()

    # Main project already has the branch (created by create_assistant_branch)
    # Skip workspace root only if it's NOT a git repo
    if [[ "$WORKSPACE_MODE" != "true" ]] || [[ "${WORKSPACE_ROOT_IS_GIT:-false}" == "true" ]]; then
        # Use MAIN_BRANCH_PRE_EXISTED flag set by run_assistant before create_assistant_branch
        REPOS_WITH_NEW_BRANCH+=("$main_project")
        if [[ "${MAIN_BRANCH_PRE_EXISTED:-false}" == "true" ]]; then
            BRANCH_WAS_CREATED["$main_project"]=false  # Branch existed, don't delete
            print_verbose "Main project branch existed before, won't delete on rollback"
        else
            BRANCH_WAS_CREATED["$main_project"]=true   # We created it, safe to delete
            print_verbose "Main project branch was created, will delete on rollback"
        fi
    else
        print_verbose "Workspace mode: skipping workspace root in sync tracking (no git)"
    fi

    # Step 3: Create/switch branch on each RW workspace repo (skip RO)
    local ri
    for ((ri=0; ri<${#WORKSPACE_REPOS[@]}; ri++)); do
        local repo="${WORKSPACE_REPOS[ri]}"
        local repo_mode="${WORKSPACE_REPO_MODES[ri]:-rw}"
        if [[ "$repo_mode" == "ro" ]]; then
            print_verbose "Skipping branch sync for RO repo: $repo"
            continue
        fi
        print_verbose "Creating branch on workspace repo: $repo"

        if ! cd "$repo" 2>/dev/null; then
            print_error "Cannot access workspace repo: $repo"
            rollback_all_branches "$work_branch"
            cd "$current_dir"
            return 1
        fi

        # OWNER-3: a repo Nyia will not run git in keeps its branch; the launch gate warned.
        if nyia_host_git_skipped "$repo"; then
            print_verbose "Skipping branch sync for $repo: not a repo Nyia runs git in"
            continue
        fi

        # Check for uncommitted changes (would prevent checkout). A status that failed is not clean.
        local _ws_status _ws_rc=0
        _ws_status="$(nyia_clean_state_status "$PWD")" || _ws_rc=$?
        if [[ "$_ws_rc" -ne 0 || -n "$_ws_status" ]]; then
            print_error "Workspace repo has uncommitted changes: $repo"
            print_error "Please commit or stash changes before running"
            rollback_all_branches "$work_branch"
            cd "$current_dir"
            return 1
        fi

        # Get base branch for this repo (its current branch)
        local repo_base_branch; repo_base_branch="$(nyia_host_git "$PWD" branch --show-current)" || true

        # Check if branch already exists
        if _nyia_branch_exists "$PWD" "$work_branch"; then
            # Branch exists - switch to it (DO NOT delete on rollback!)
            if ! _nyia_checkout_branch "$PWD" "$work_branch" 2>/dev/null; then
                print_error "Cannot switch to existing branch '$work_branch' in $repo"
                rollback_all_branches "$work_branch"
                cd "$current_dir"
                return 1
            fi
            print_verbose "Switched to existing branch '$work_branch' in $repo"
            BRANCH_WAS_CREATED["$repo"]=false  # Existing branch, don't delete on rollback
        else
            # Branch doesn't exist - create it
            if [[ "$create_mode" != "true" ]]; then
                print_error "Branch '$work_branch' doesn't exist in $repo and create_mode is false"
                rollback_all_branches "$work_branch"
                cd "$current_dir"
                return 1
            fi

            if ! nyia_host_git "$PWD" checkout -b "$work_branch" 2>/dev/null; then
                print_error "Cannot create branch '$work_branch' in $repo"
                rollback_all_branches "$work_branch"
                cd "$current_dir"
                return 1
            fi
            print_verbose "Created branch '$work_branch' in $repo from $repo_base_branch"
            BRANCH_WAS_CREATED["$repo"]=true  # We created it, safe to delete on rollback
        fi

        # Track successful sync (both created and switched)
        REPOS_WITH_NEW_BRANCH+=("$repo")
    done

    # Return to original directory
    cd "$current_dir"

    print_status "Branch '$work_branch' synced to ${#WORKSPACE_REPOS[@]} workspace repos"
    return 0
}

# === HELP SYSTEM REMOVED ===
# Help system has been moved to lib/cli-parser.sh for centralization
