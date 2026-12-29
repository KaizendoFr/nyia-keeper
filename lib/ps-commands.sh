#!/usr/bin/env bash
# SPDX-License-Identifier: AGPL-3.0-or-later OR Proprietary
# Copyright (c) 2024 Nyia Keeper Contributors

# `nyia ps`, `nyia web` and `nyia restart` (Plans 421, 459). Host only: plain `docker ps` / `docker inspect` /
# `docker restart`, nothing runs in a container. Sourced by BOTH dispatchers (bin/nyia and the
# generated runtime nyia), after common-functions.sh.
#
# Trust (R2b): labels are set by whoever holds the host Docker socket (boxes never get it), so they
# are trusted to SELECT, never to PRINT: every Docker-sourced value goes through nyia_show_config_text.
# `nyia restart` restarts only the plan sentinel in watch mode: the one role that survives a restart
# (a session or shell loses its terminal, a reviewer its stdin signing key, the gate its host FIFOs).

_NYIA_PSC_DIR="$(dirname "${BASH_SOURCE[0]}")"

# The inspect fields, tab-separated, each one JSON-encoded by Docker: a JSON string never holds a raw
# tab or newline, so a hostile label cannot add a field or a row. Order = _ps_inspect's field names.
_NYIA_PS_INSPECT_FORMAT='{{json .Id}}	{{json .Name}}	{{json .Config.Image}}	{{json .Image}}	{{json .State.Status}}	{{json .State.StartedAt}}	{{json (index .Config.Labels "org.nyia.owner")}}	{{json (index .Config.Labels "org.nyia.role")}}	{{json (index .Config.Labels "org.nyia.assistant")}}	{{json (index .Config.Labels "org.nyia.project")}}	{{json (index .Config.Labels "org.nyia.reviewer")}}'
_NYIA_PS_ROLES="session shell login reviewer screen-plan screen-review sentinel-watch sentinel-gate helper"
# = mesh_mcp.py WORKER_RE / WORKER_STALE (busy or not: the reviewer renews its life sign every 10 s)
_NYIA_PS_WORKER_RE='^ts=([0-9]{1,12}) state=(up|busy|exit) cause=([a-z-]{1,20})$'
_NYIA_PS_WORKER_STALE=60

_ps_err() { printf 'nyia %s: %s\n' "$_NYIA_PS_CMD" "$*" >&2; }
_ps_show() { nyia_show_config_text "$1"; }

# _ps_need_libs <restart?> — the functions the commands call, from this file's own directory (dev
# tree: lib/, installed: lib/nyiakeeper/). Already loaded ones are not re-sourced.
_ps_need_libs() {
    local f fn
    declare -f nyia_show_config_text >/dev/null 2>&1 && declare -f nyia_safe_read_under >/dev/null 2>&1 || {
        f="$_NYIA_PSC_DIR/exclusions-cache-utils.sh"; [[ -f "$f" ]] && source "$f"; }
    declare -f reviewer_spool_root >/dev/null 2>&1 || {
        f="$_NYIA_PSC_DIR/reviewer-spool.sh"; [[ -f "$f" ]] && source "$f"; }
    if [[ "${1:-}" == restart ]]; then
        declare -f mesh_plan_gate_image >/dev/null 2>&1 || {
            f="$_NYIA_PSC_DIR/mesh-plan-gate.sh"; [[ -f "$f" ]] && source "$f"; }
    fi
    for fn in nyia_show_config_text nyia_safe_read_under reviewer_spool_root nyia_known_assistant \
              ${1:+mesh_plan_gate_image}; do
        declare -f "$fn" >/dev/null 2>&1 && continue
        _ps_err "the library is not loaded ($fn missing)"
        return 1
    done
}

# _ps_json <field> — the text of one JSON string. Sets _PS_V. Returns 1 when the text held an escape
# (\", \\, \uXXXX...): _PS_V is then the escaped form, fit to SHOW but never to use as a path or name.
# null / not a string -> empty.
_ps_json() {
    local f="$1"
    _PS_V=""
    [[ "$f" == \"*\" && ${#f} -ge 2 ]] || return 0
    _PS_V="${f:1:${#f}-2}"
    [[ "$_PS_V" != *\\* ]]
}

# _ps_inspect <name or id> — one `docker inspect`; sets PS_ID PS_NAME PS_IMAGE PS_IMAGE_ID PS_STATE
# PS_STARTED PS_OWNER PS_ROLE PS_ASSISTANT PS_PROJECT PS_REVIEWER, and PS_PROJECT_OK=1 when the
# project label is a plain (escape-free) string. Returns 1 when Docker fails or the shape is wrong.
_ps_inspect() {
    local out f=() i
    PS_ID="" PS_NAME="" PS_IMAGE="" PS_IMAGE_ID="" PS_STATE="" PS_STARTED="" PS_OWNER="" PS_ROLE=""
    PS_ASSISTANT="" PS_PROJECT="" PS_REVIEWER="" PS_PROJECT_OK="" PS_REVIEWER_OK=""
    out="$(docker inspect --type container --format "$_NYIA_PS_INSPECT_FORMAT" "$1" 2>/dev/null)" || return 1
    [[ "$out" != *$'\n'* ]] || return 1
    IFS=$'\t' read -r -a f <<< "$out"
    (( ${#f[@]} == 11 )) || return 1
    _ps_json "${f[0]}"; PS_ID="$_PS_V"
    [[ "$PS_ID" =~ ^[0-9a-f]{64}$ ]] || { PS_ID=""; return 1; }
    _ps_json "${f[1]}"; PS_NAME="${_PS_V#/}"
    _ps_json "${f[2]}"; PS_IMAGE="$_PS_V"
    _ps_json "${f[3]}"; PS_IMAGE_ID="$_PS_V"
    _ps_json "${f[4]}"; PS_STATE="$_PS_V"
    _ps_json "${f[5]}"; PS_STARTED="$_PS_V"
    _ps_json "${f[6]}"; PS_OWNER="$_PS_V"
    _ps_json "${f[7]}"; PS_ROLE="$_PS_V"
    _ps_json "${f[8]}"; PS_ASSISTANT="$_PS_V"
    _ps_json "${f[9]}" && PS_PROJECT_OK=1; PS_PROJECT="$_PS_V"
    _ps_json "${f[10]}" && PS_REVIEWER_OK=1; PS_REVIEWER="$_PS_V"
    return 0
}

# _ps_epoch <RFC 3339 UTC time> — seconds since the epoch, in pure bash (no `date -d`: BSD and the
# uutils date differ). Returns 1 for anything but YYYY-MM-DDTHH:MM:SS[.frac]Z from year 2000 on.
_ps_epoch() {
    local re='^([0-9]{4})-([0-9]{2})-([0-9]{2})T([0-9]{2}):([0-9]{2}):([0-9]{2})(\.[0-9]{1,9})?Z$'
    [[ "$1" =~ $re ]] || return 1
    local y=$((10#${BASH_REMATCH[1]})) m=$((10#${BASH_REMATCH[2]})) d=$((10#${BASH_REMATCH[3]}))
    local H=$((10#${BASH_REMATCH[4]})) M=$((10#${BASH_REMATCH[5]})) S=$((10#${BASH_REMATCH[6]}))
    (( y >= 2000 && m >= 1 && m <= 12 && d >= 1 && d <= 31 && H < 24 && M < 60 && S < 61 )) || return 1
    # days from civil (H. Hinnant), y >= 2000 so the era is never negative
    (( m <= 2 )) && y=$((y - 1))
    local era=$((y / 400)) yoe doy doe mp
    yoe=$((y - era * 400))
    if (( m > 2 )); then mp=$((m - 3)); else mp=$((m + 9)); fi
    doy=$(( (153 * mp + 2) / 5 + d - 1 ))
    doe=$(( yoe * 365 + yoe / 4 - yoe / 100 + doy ))
    printf '%s' $(( (era * 146097 + doe - 719468) * 86400 + H * 3600 + M * 60 + S ))
}

# _ps_uptime <StartedAt> <now> — 42s, 17m, 1h02m, 2d07h; ? for an unreadable or future time.
_ps_uptime() {
    local t s
    t="$(_ps_epoch "$1")" || { printf '?'; return 0; }
    s=$(( $2 - t ))
    (( s >= 0 )) || { printf '?'; return 0; }
    if   (( s < 60 ));    then printf '%ds' "$s"
    elif (( s < 3600 ));  then printf '%dm' $((s / 60))
    elif (( s < 86400 )); then printf '%dh%02dm' $((s / 3600)) $((s % 3600 / 60))
    else printf '%dd%02dh' $((s / 86400)) $((s % 86400 / 3600)); fi
}

# _ps_role_word — the role column for the container just inspected.
_ps_role_word() {
    [[ "$PS_OWNER" == nyia-keeper ]] || { printf 'unlabelled'; return 0; }
    [[ " $_NYIA_PS_ROLES " == *" $PS_ROLE "* && -n "$PS_ROLE" ]] && { printf '%s' "$PS_ROLE"; return 0; }
    printf '?'
}

# _ps_assistant_word — a labelled container: its label when known, - when absent, ? otherwise. An
# unlabelled one: <a> of nyiakeeper-<a>-... when <a> is a known assistant, else ?.
_ps_assistant_word() {
    local a
    if [[ "$PS_OWNER" == nyia-keeper ]]; then
        [[ -z "$PS_ASSISTANT" ]] && { printf -- '-'; return 0; }
        nyia_known_assistant "$PS_ASSISTANT" && { printf '%s' "$PS_ASSISTANT"; return 0; }
        printf '?'; return 0
    fi
    a="${PS_NAME#nyiakeeper-}"; a="${a%%-*}"
    if [[ "$PS_NAME" == nyiakeeper-*-* ]] && nyia_known_assistant "$a"; then printf '%s' "$a"; else printf '?'; fi
}

# _ps_reviewer_key — "<project>|<reviewer>" when the container just inspected is a labelled reviewer
# whose labels are usable for a health lookup; empty otherwise.
_ps_reviewer_key() {
    [[ "$PS_OWNER" == nyia-keeper && "$PS_ROLE" == reviewer ]] || return 0
    [[ -n "$PS_REVIEWER_OK" && "$PS_REVIEWER" =~ ^[a-z][a-z0-9-]{0,39}$ ]] && nyia_known_assistant "$PS_REVIEWER" || return 0
    [[ -n "$PS_PROJECT_OK" && "$PS_PROJECT" == /* && -d "$PS_PROJECT" && "$PS_PROJECT" != *$'\n'* ]] || return 0
    printf '%s|%s' "$PS_PROJECT" "$PS_REVIEWER"
}

# _ps_reviewer_health <project> <reviewer> <now> — up / gone / unknown from the project's spool
# reviews/<r>/worker.status (container-writable: read no-follow at every component, first 512 bytes).
_ps_reviewer_health() {
    local root line ts
    root="$(reviewer_spool_root "$1" 2>/dev/null)" && [[ "$root" == /* && -d "$root" ]] || { printf 'unknown'; return 0; }
    line="$(nyia_safe_read_under "$root" "reviews/$2/worker.status" 2>/dev/null | head -c 512 | head -n 1)" || line=""
    [[ "$line" =~ $_NYIA_PS_WORKER_RE ]] || { printf 'unknown'; return 0; }
    ts=$((10#${BASH_REMATCH[1]}))
    case "${BASH_REMATCH[2]}" in
        exit) printf 'gone' ;;
        *)    if (( $3 - ts >= _NYIA_PS_WORKER_STALE )); then printf 'unknown'; else printf 'up'; fi ;;
    esac
}

# _ps_sentinel_health — Plan 420: the watch sentinel's MODEL health, from the heartbeat and
# verdicts/sentinel.health that only the sentinel writes in the project's spool (container-writable:
# read no-follow at every component, bounded, matched against the fixed words; = mesh_mcp.py
# HEARTBEAT_RE and its stale bounds). Prints model:up | model:scoring | model:starting |
# model:down(<cause>) | model:unknown (no fresh heartbeat), plus ",restarted" after the one restart.
# The one-shot gate has no spool, and an unusable project label selects nothing: docker:<state>.
_NYIA_PS_HB_RE='^ts=([0-9]{1,12}) state=(idle|scoring [0-9A-Za-z-]+|starting|down cause=(model-oom|model-killed|model-exited|model-restart-failed)) model=[0-9a-f]{64} policy=[a-z0-9-]+( cap=[0-9]{1,4})?$'
_NYIA_PS_HEALTH_RE='^restarts=[1-9][0-9]{0,2} cause=(model-oom|model-killed|model-exited|model-restart-failed)$'
_ps_sentinel_health() {
    local root hb hl age st out
    if [[ "$PS_OWNER" == nyia-keeper && "$PS_ROLE" == sentinel-watch && -n "$PS_PROJECT_OK" && "$PS_PROJECT" == /* \
          && -d "$PS_PROJECT" && "$PS_PROJECT" != *$'\n'* ]] \
       && root="$(reviewer_spool_root "$PS_PROJECT" 2>/dev/null)" && [[ "$root" == /* && -d "$root" ]]; then
        hb="$(nyia_safe_read_under "$root" verdicts/sentinel.heartbeat 2>/dev/null | head -c 512 | head -n 1)" || hb=""
        hl="$(nyia_safe_read_under "$root" verdicts/sentinel.health 2>/dev/null | head -c 128 | head -n 1)" || hl=""
        if [[ "$hb" =~ $_NYIA_PS_HB_RE ]]; then
            age=$(( $(date +%s) - 10#${BASH_REMATCH[1]} )); st="${BASH_REMATCH[2]%% *}"
            case "$st" in
                down)     out="model:down(${BASH_REMATCH[3]})" ;;
                scoring)  if (( age > 600 )); then out=model:unknown; else out=model:scoring; fi ;;
                starting) if (( age > 200 )); then out=model:unknown; else out=model:starting; fi ;;
                *)        if (( age > 30 ));  then out=model:unknown; else out=model:up; fi ;;
            esac
        else
            out=model:unknown
        fi
        [[ "$hl" =~ $_NYIA_PS_HEALTH_RE ]] && out+=",restarted"
        printf '%s' "$out"; return 0
    fi
    printf 'docker:%s' "${PS_STATE:-?}"
}

# _ps_screen_health — Plan 439: a screen's state from its heartbeat in the project's spool (read
# no-follow at every component, bounded, matched against the fixed shape; = mesh_mcp.py's stale
# bounds): up | screening | starting | down(<cause>) | unknown.
_NYIA_PS_SCREEN_HB_RE='^ts=([0-9]{1,12}) state=(idle|screening [0-9A-Za-z-]{1,80}|starting|down cause=(screen-exited|screen-unsafe)) policy=[a-z][a-z0-9-]{0,39} detector=(none|cli:[a-z][a-z0-9]{1,15}) prompt=[0-9a-f]{64}$'
_ps_screen_health() {
    local root rel hb age st
    [[ "$PS_OWNER" == nyia-keeper && -n "$PS_PROJECT_OK" && "$PS_PROJECT" == /* && -d "$PS_PROJECT" && "$PS_PROJECT" != *$'\n'* ]] \
        || { printf 'unknown'; return 0; }
    case "$PS_ROLE" in
        screen-plan)   [[ -n "$PS_REVIEWER_OK" && "$PS_REVIEWER" =~ ^[a-z][a-z0-9]{1,15}$ ]] || { printf 'unknown'; return 0; }
                       rel="verdicts/screen-plan-$PS_REVIEWER.heartbeat" ;;
        screen-review) rel="verdicts-review/screen-review.heartbeat" ;;
        *) printf 'unknown'; return 0 ;;
    esac
    root="$(reviewer_spool_root "$PS_PROJECT" 2>/dev/null)" && [[ "$root" == /* && -d "$root" ]] || { printf 'unknown'; return 0; }
    hb="$(nyia_safe_read_under "$root" "$rel" 2>/dev/null | head -c 512 | head -n 1)" || hb=""
    [[ "$hb" =~ $_NYIA_PS_SCREEN_HB_RE ]] || { printf 'unknown'; return 0; }
    age=$(( $(date +%s) - 10#${BASH_REMATCH[1]} )); st="${BASH_REMATCH[2]%% *}"
    case "$st" in
        down)      printf 'down(%s)' "${BASH_REMATCH[3]}" ;;
        screening) if (( age > 1500 )); then printf unknown; else printf screening; fi ;;
        starting)  if (( age > 200 )); then printf unknown; else printf starting; fi ;;
        *)         if (( age > 30 )); then printf unknown; else printf up; fi ;;
    esac
}

# _ps_discover — "<full ID> <name>" of Nyia's containers: the label query UNION the name-prefix query
# (anchored: the name must START with nyiakeeper-), deduplicated by ID. Either query failing fails all.
_ps_discover() {
    local by_label by_name id name seen=" "
    by_label="$(docker ps --no-trunc --filter "label=org.nyia.owner=nyia-keeper" --format '{{.ID}} {{.Names}}' 2>/dev/null)" || return 1
    by_name="$(docker ps --no-trunc --filter "name=nyiakeeper-" --format '{{.ID}} {{.Names}}' 2>/dev/null)" || return 1
    while read -r id name; do
        [[ "$id" =~ ^[0-9a-f]{64}$ && "$seen" != *" $id "* ]] || continue
        seen+="$id "; printf '%s %s\n' "$id" "$name"
    done <<< "$by_label"
    while read -r id name; do
        [[ "$id" =~ ^[0-9a-f]{64}$ && "$name" == nyiakeeper-* && "$seen" != *" $id "* ]] || continue
        seen+="$id "; printf '%s %s\n' "$id" "$name"
    done <<< "$by_name"
}

nyia_ps() {
    _NYIA_PS_CMD="ps"
    command -v docker >/dev/null 2>&1 || { _ps_err "docker not found"; return 1; }
    _ps_need_libs || return 1
    local ids id now i key role
    ids="$(_ps_discover)" || { _ps_err "cannot list containers (docker ps failed; is the Docker daemon running?)"; return 1; }
    [[ -n "$ids" ]] || { echo "No Nyia containers are running."; return 0; }
    now="$(date +%s)"
    # one inspect per container; the health of reviewers needs every row first (ambiguous peers)
    local -a c_id c_name c_role c_asst c_state c_health c_up c_image c_proj c_key
    local -A peers=()
    local dname
    while read -r id dname; do
        [[ -n "$id" ]] || continue
        if _ps_inspect "$id"; then
            c_id+=("${PS_ID:0:12}")
            c_name+=("$(_ps_show "$PS_NAME")")
            role="$(_ps_role_word)"; c_role+=("$role")
            c_asst+=("$(_ps_show "$(_ps_assistant_word)")")
            c_state+=("$(_ps_show "${PS_STATE:-?}")")
            c_up+=("$(_ps_uptime "$PS_STARTED" "$now")")
            c_image+=("$(_ps_show "${PS_IMAGE:-?}")")
            if [[ "$PS_OWNER" == nyia-keeper && -n "$PS_PROJECT" ]]; then c_proj+=("$(_ps_show "$PS_PROJECT")"); else c_proj+=("-"); fi
            key="$(_ps_reviewer_key)"
            c_key+=("$key")
            [[ -n "$key" ]] && peers["$key"]=$(( ${peers["$key"]:-0} + 1 ))
            case "$role" in
                sentinel-watch|sentinel-gate) c_health+=("$(_ps_show "$(_ps_sentinel_health)")") ;;
                screen-plan|screen-review) c_health+=("$(_ps_show "$(_ps_screen_health)")") ;;
                reviewer) c_health+=("unknown") ;;
                *)        c_health+=("-") ;;
            esac
        else
            # the container went away, or Docker failed: what discovery knew, ? for the rest
            c_id+=("${id:0:12}")
            if [[ -n "$dname" ]]; then c_name+=("$(_ps_show "${dname%%,*}")"); else c_name+=('?'); fi
            c_role+=('?'); c_asst+=('?'); c_state+=('?'); c_health+=('?'); c_up+=('?'); c_image+=('?'); c_proj+=('?'); c_key+=("")
        fi
    done <<< "$ids"
    for i in "${!c_id[@]}"; do
        key="${c_key[$i]}"
        [[ -n "$key" ]] || continue
        if (( ${peers["$key"]} > 1 )); then c_health[$i]=ambiguous
        else c_health[$i]="$(_ps_reviewer_health "${key%|*}" "${key##*|}" "$now")"; fi
    done
    # fixed columns: each as wide as its widest cell; the last one is not padded
    local -a hdr=(CONTAINER NAME ROLE ASSISTANT STATE HEALTH UPTIME IMAGE PROJECT) w=()
    local col n cell
    for col in 0 1 2 3 4 5 6 7; do w[$col]=${#hdr[$col]}; done
    for i in "${!c_id[@]}"; do
        n=0
        for cell in "${c_id[$i]}" "${c_name[$i]}" "${c_role[$i]}" "${c_asst[$i]}" "${c_state[$i]}" "${c_health[$i]}" "${c_up[$i]}" "${c_image[$i]}"; do
            (( ${#cell} > w[n] )) && w[$n]=${#cell}; n=$((n + 1))
        done
    done
    local fmt="%-${w[0]}s  %-${w[1]}s  %-${w[2]}s  %-${w[3]}s  %-${w[4]}s  %-${w[5]}s  %-${w[6]}s  %-${w[7]}s  %s\n"
    # shellcheck disable=SC2059
    printf "$fmt" "${hdr[@]}"
    for i in "${!c_id[@]}"; do
        # shellcheck disable=SC2059
        printf "$fmt" "${c_id[$i]}" "${c_name[$i]}" "${c_role[$i]}" "${c_asst[$i]}" "${c_state[$i]}" \
            "${c_health[$i]}" "${c_up[$i]}" "${c_image[$i]}" "${c_proj[$i]}"
    done
}

# nyia_web_list — the running --web sessions with their address (no secret: an unpaired browser gets T3's empty
# page). Selected by the owner label and org.nyia.web=<port>, which the launcher sets (lib/web-launch.sh).
# shellcheck disable=SC2178,SC2128  # false alarm: "w" is an array in another function
nyia_web_list() {
    _NYIA_PS_CMD=web
    command -v docker >/dev/null 2>&1 || { _ps_err "docker not found"; return 1; }
    _ps_need_libs || return 1
    local rows id port now i w=7 p
    local -a c_proj=() c_asst=() c_url=() c_up=()
    rows="$(docker ps --no-trunc --filter "label=org.nyia.owner=nyia-keeper" --filter "label=org.nyia.web" \
        --format '{{.ID}} {{.Label "org.nyia.web"}}' 2>/dev/null)" \
        || { _ps_err "cannot list containers (docker ps failed; is the Docker daemon running?)"; return 1; }
    now="$(date +%s)"
    while read -r id port; do
        [[ "$id" =~ ^[0-9a-f]{64}$ && "$port" =~ ^[1-9][0-9]{3,4}$ ]] && (( port <= 65535 )) || continue
        _ps_inspect "$id" || continue                    # it ended meanwhile
        p="$(_ps_show "${PS_PROJECT:-?}")"
        c_proj+=("$p"); (( ${#p} > w )) && w=${#p}
        c_asst+=("$(_ps_show "$(_ps_assistant_word)")")
        c_url+=("http://127.0.0.1:$port"); c_up+=("$(_ps_uptime "$PS_STARTED" "$now")")
    done <<< "$rows"
    if (( ${#c_proj[@]} == 0 )); then
        echo "No web UI is running. Start one in a project: nyia-claude --web --command-mode full"
        return 0
    fi
    printf "%-22s  %-${w}s  %-10s  %s\n" ADDRESS PROJECT ASSISTANT UPTIME
    for i in "${!c_proj[@]}"; do
        printf "%-22s  %-${w}s  %-10s  %s\n" "${c_url[$i]}" "${c_proj[$i]}" "${c_asst[$i]}" "${c_up[$i]}"
    done
    echo "Open an address in the browser you paired with that project. A new browser needs the link printed when the session started (once, 5 minutes): restart the session to get a new one."
}

# nyia_restart <name|id> — R3b, in this order: (1) inspect once, keep the full ID; (2) owner exactly
# nyia-keeper and role exactly sentinel-watch; (3) the container's image ID = the sentinel image ID
# this host would launch; (4) `docker restart <ID>`, never the name. 1 = nothing restarted, 2 = the
# restart itself failed: the daemon may or may not have done it.
nyia_restart() {
    _NYIA_PS_CMD=restart
    local arg="${1:-}" want img
    if [[ $# -ne 1 || ! "$arg" =~ ^[a-zA-Z0-9][a-zA-Z0-9_.-]{0,127}$ ]]; then
        _ps_err "usage: nyia restart <container name or ID, as nyia ps shows it>"
        return 1
    fi
    command -v docker >/dev/null 2>&1 || { _ps_err "docker not found"; return 1; }
    _ps_need_libs restart || return 1
    _ps_inspect "$arg" || { _ps_err "no such container, or Docker failed: $(_ps_show "$arg") (nothing restarted)"; return 1; }
    local who; who="$(_ps_show "$PS_NAME") (${PS_ID:0:12})"
    if [[ "$PS_OWNER" != nyia-keeper ]]; then
        if [[ -z "$PS_OWNER" && "$PS_NAME" == nyiakeeper-* ]]; then
            _ps_err "$who is unlabelled (an older Nyia, or not Nyia): not restarted"
        else
            _ps_err "$who is not a Nyia container (no org.nyia.owner=nyia-keeper label): not restarted"
        fi
        return 1
    fi
    case "$PS_ROLE" in
        sentinel-watch) ;;
        session|shell) _ps_err "$who is an interactive $PS_ROLE: a restart would end its terminal. Not restarted"; return 1 ;;
        login)         _ps_err "$who is an interactive login: not restarted"; return 1 ;;
        screen-plan|screen-review) _ps_err "$who is a screen of a --reviewer session: its teardown collects the reasons it printed; restart the session to get it back. Not restarted"; return 1 ;;
        reviewer)      _ps_err "$who is a reviewer peer: its signing key cannot be re-sent; restart the session to get the reviewer back. Not restarted"; return 1 ;;
        sentinel-gate) _ps_err "$who is a one-shot plan gate: not restarted (run the gate again)"; return 1 ;;
        helper)        _ps_err "$who is a short-lived helper: not restarted"; return 1 ;;
        *)             _ps_err "$who has an unknown role: not restarted"; return 1 ;;
    esac
    # An exited sentinel is left from a session whose teardown already ran: started again, nothing
    # would ever stop it (and nyia ps lists running containers only).
    case "$PS_STATE" in
        running|restarting) ;;
        *) _ps_err "$who is not running (state $(_ps_show "${PS_STATE:-?}")): left from an ended session, not restarted"; return 1 ;;
    esac
    img="$(mesh_plan_gate_image 2>/dev/null)" && [[ "$img" != -* ]] || { _ps_err "cannot resolve the plan sentinel image (NYIA_SENTINEL_IMAGE): nothing restarted"; return 1; }
    # Plan 422: the image this host starts, cache-only, through the same fallback as the launch (an
    # install whose :v image was pruned runs the channel image). Never pulled here.
    if declare -f mesh_plan_gate_local_image_id >/dev/null 2>&1; then
        want="$(mesh_plan_gate_local_image_id 2>/dev/null)" && img="${want#* }" && want="${want%% *}" || want=""
    else
        want="$(docker image inspect --format '{{.Id}}' "$img" 2>/dev/null)" || want=""
    fi
    [[ "$want" =~ ^sha256:[0-9a-f]{64}$ ]] \
        || { _ps_err "cannot read the image ID of $(_ps_show "$img") on this machine: nothing restarted"; return 1; }
    [[ "$PS_IMAGE_ID" == "$want" ]] \
        || { _ps_err "$who does not run the plan sentinel image $(_ps_show "$img") (an older build of it, or not the sentinel; start a new --reviewer session): not restarted"; return 1; }
    if ! docker restart "$PS_ID" >/dev/null 2>&1; then
        _ps_err "docker restart of $who failed: restart outcome unknown; check with nyia ps"
        return 2
    fi
    echo "Restarted the plan sentinel $who."
}

ps_help() {
    cat <<'EOF'
Nyia Keeper containers

Usage:
  nyia ps                      List Nyia's running containers
  nyia web                     List the running web UIs (--web sessions) and their address
  nyia restart <name|ID>       Restart a plan sentinel (watch mode); every other role is refused

Columns of nyia ps:
  CONTAINER  first 12 hex digits of the container ID (nyia restart accepts it)
  ROLE       session, shell, login, reviewer, screen-plan, screen-review, sentinel-watch,
             sentinel-gate, helper;
             unlabelled = a nyiakeeper- name without Nyia labels (an older Nyia, or not Nyia)
  HEALTH     reviewer: up, gone, unknown, ambiguous (several peers of one project and reviewer);
             screen: up, screening, starting, down(<cause>), unknown (from its heartbeat);
             sentinel: the Docker state (docker:running); others: -
  UPTIME     time since the container's latest start
EOF
}

handle_ps_command() {
    case "${1:-}" in
        help|--help|-h) ps_help; return 0 ;;
        "") nyia_ps ;;
        *) _NYIA_PS_CMD="ps"; _ps_err "takes no arguments (see nyia ps --help)"; return 1 ;;
    esac
}

handle_web_command() {
    case "${1:-}" in
        help|--help|-h) ps_help; return 0 ;;
        "") nyia_web_list ;;
        *) _NYIA_PS_CMD=web; _ps_err "takes no arguments (see nyia web --help)"; return 1 ;;
    esac
}

handle_restart_command() {
    case "${1:-}" in
        help|--help|-h) ps_help; return 0 ;;
    esac
    nyia_restart "$@"
}
