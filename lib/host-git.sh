#!/usr/bin/env bash
# SPDX-License-Identifier: AGPL-3.0-or-later OR Proprietary
# Copyright (c) 2024 Nyia Keeper Contributors

# Plan 375: the ONE entry point for host git (primitive P4).
#
# WHY: the project, .git included, is mounted rw. A container can write .git/config, .git/hooks,
# or replace .git, and plain host git obeys all of it, so a raw `git status` at launch runs a
# program the container chose. tests/bats/test_host_git_guard.bats fails on any raw git call
# in bin/ or lib/ outside this file.
#
# Return codes: git's own, plus
#   128 no repository (nothing named .git above the path; a bare repo counts as none: a planted
#       HEAD + objects + refs must not turn a project directory into a repo)
#   3   refused: git was NOT run. NYIA_HG_REASON says why, NYIA_HG_KIND says refuse or skip.

# shellcheck source=/dev/null  # sibling library, resolved at run time
declare -f nyia_safe_read_control_under >/dev/null 2>&1 \
    || source "$(dirname "${BASH_SOURCE[0]}")/exclusions-cache-utils.sh"

# _nyia_hg_fail <refuse|skip> <message> — record why git will not run. Always returns 3. WHY the
# escape here: the message can name a planted path or config subsection, and every caller prints it.
_nyia_hg_fail() {
    local REPLY
    nyia_escape_text "$2"
    NYIA_HG_KIND="$1"
    NYIA_HG_REASON="$REPLY"
    return 3
}

# _nyia_hg_find_root <physical_dir> — the nearest directory holding a .git entry of any type.
# Same walk as git's discovery, minus the bare-repo branch.
_nyia_hg_find_root() {
    local d="$1"
    while :; do
        if [[ -e "$d/.git" || -L "$d/.git" ]]; then
            printf '%s\n' "$d"
            return 0
        fi
        [[ "$d" == "/" || -z "$d" ]] && return 128
        d="${d%/*}"
        [[ -n "$d" ]] || d="/"
    done
}

# _nyia_hg_read_value <root> <rel> — a one-line control file, no-follow, trailing newline gone.
_nyia_hg_read_value() {
    local v
    v="$(nyia_safe_read_under "$1" "$2")" || return 1
    printf '%s' "$v"
}

# _nyia_hg_is_placeholder <value> — the commondir values that mean "this .git itself": `./`, what
# the launch writes (Plan 425), and `.`, what beta.17 wrote. WHY not `.` alone any more: libgit2
# (nix) cannot open a repo whose commondir is `.` (MEASURED, Nix 2.35.4); `./` works in git and nix.
# The ONE place that decides, so the launch, the audit and hide_footprint never disagree.
_nyia_hg_is_placeholder() {
    [[ "$1" == "." || "$1" == "./" ]]
}

# _nyia_hg_check_commondir <gitdir> — a directory-form .git has no commondir, or the placeholder.
# MEASURED: a planted value made plain git read another repo's config and run its fsmonitor.
_nyia_hg_check_commondir() {
    local v
    [[ -e "$1/commondir" || -L "$1/commondir" ]] || return 0
    if ! v="$(_nyia_hg_read_value "$1" commondir)" || ! _nyia_hg_is_placeholder "$v"; then
        _nyia_hg_fail skip "$1/commondir routes git to another location. Nyia skips its git work there. Fix: delete $1/commondir if you did not create it, then launch again."
        return 3
    fi
}

# _nyia_hg_verify_worktree <root> <gitfile_target> — R4d: the target is <common>/worktrees/<name>
# of a plain .git, and its gitdir names this worktree. Prints the physical target.
_nyia_hg_verify_worktree() {
    local root="$1" target="$2" name common phys back
    [[ "$target" == /* ]] || target="$root/$target"
    name="${target##*/}"
    [[ "$target" == */.git/worktrees/"$name" && -n "$name" ]] || return 1
    common="${target%/worktrees/*}"
    [[ -d "$common" && ! -L "$common" && ! -L "$common/worktrees" && ! -L "$target" && -d "$target" ]] || return 1
    phys="$(nyia_physical_path "$common")" || return 1
    [[ "$(_nyia_hg_read_value "$phys" "worktrees/$name/commondir")" == "../.." ]] || return 1
    back="$(_nyia_hg_read_value "$phys" "worktrees/$name/gitdir")" || return 1
    [[ "$back" == /* ]] || back="$phys/worktrees/$name/$back"
    [[ "${back##*/}" == ".git" && "$(nyia_physical_path "${back%/*}")" == "$root" ]] || return 1
    printf '%s/worktrees/%s\n' "$phys" "$name"
}

# _nyia_hg_resolve_gitfile <root> — OWNER-3: a real worktree runs hardened; anything else (a
# planted gitdir: moved the HEAD of an unrelated repo, reproduced; a submodule) is skipped.
_nyia_hg_resolve_gitfile() {
    local root="$1" line target
    if line="$(_nyia_hg_read_value "$root" .git)" && [[ "$line" == "gitdir: "* ]]; then
        target="${line#gitdir: }"
        if NYIA_HG_GITDIR="$(_nyia_hg_verify_worktree "$root" "$target")"; then
            NYIA_HG_COMMON="${NYIA_HG_GITDIR%/worktrees/*}"
            return 0
        fi
    fi
    _nyia_hg_fail skip "$root/.git is a file that is not a verified git worktree link (a submodule, or a planted gitdir). Nyia skips its git work there. Fix: launch from the main checkout, or restore $root/.git."
}

# _nyia_hg_locate <dir> — sets NYIA_HG_ROOT, NYIA_HG_GITDIR, NYIA_HG_COMMON from physical paths.
_nyia_hg_locate() {
    local phys
    phys="$(nyia_physical_path "$1")" || return 128
    NYIA_HG_ROOT="$(_nyia_hg_find_root "$phys")" || return 128
    if [[ -L "$NYIA_HG_ROOT/.git" ]]; then
        _nyia_hg_fail refuse "Nyia refuses to start: $NYIA_HG_ROOT/.git is a symbolic link. A container could point it at another repository, and your git would run what that repository sets. Replace the link with the real .git directory, then launch again."
        return 3
    elif [[ -d "$NYIA_HG_ROOT/.git" ]]; then
        NYIA_HG_GITDIR="$NYIA_HG_ROOT/.git"
        NYIA_HG_COMMON="$NYIA_HG_GITDIR"
    elif [[ -f "$NYIA_HG_ROOT/.git" ]]; then
        _nyia_hg_resolve_gitfile "$NYIA_HG_ROOT" || return 3
    else
        _nyia_hg_fail skip "$NYIA_HG_ROOT/.git is neither a directory nor a file. Nyia skips its git work there. Fix: remove it or restore the repository."
        return 3
    fi
    _nyia_hg_check_commondir "$NYIA_HG_COMMON"
}

# The largest repo config inspected. WHY 1 MiB, not the control-file default of 64 KiB: a real
# config grows with remotes and branches, and an honest repo over the cap could not launch.
NYIA_HG_CONFIG_MAX=1048576

# _nyia_hg_config_keys <common> — sets NYIA_HG_KEYS: the key names of the repo config, read
# no-follow with a cap and parsed by git outside any repo. --no-includes because `--file -` does
# expand them: MEASURED, include.path=<FIFO> hung the launcher. Unexpanded, include.path stays a
# plain key for _nyia_hg_check_keys. No config file = no keys. A file git cannot parse is a
# refusal: nothing can be said about it.
_nyia_hg_config_keys() {
    local cfg rc=0 cf="$1/config"
    NYIA_HG_KEYS=""
    [[ -e "$cf" || -L "$cf" ]] || return 0
    cfg="$(nyia_safe_read_control_under "$1" config "$NYIA_HG_CONFIG_MAX")" || rc=$?
    if [[ "$rc" -eq 0 ]]; then
        NYIA_HG_KEYS="$(_nyia_hg_rawgit_outside config --file - --no-includes --name-only --list <<<"$cfg")" || rc=$?
    fi
    if [[ "$rc" -ne 0 ]]; then
        _nyia_hg_fail refuse "Nyia refuses to start: $cf could not be inspected (a link, a second hard link, unreadable, over $NYIA_HG_CONFIG_MAX bytes, or malformed). Your git may run what it sets. Fix $cf, or run git config --file $cf --list to see the error, then launch again."
        return 3
    fi
}

# _nyia_hg_refuse_key <file> <key> <why> <fix> — the owner's message: repo, file, key, fix.
_nyia_hg_refuse_key() {
    _nyia_hg_fail refuse "Nyia refuses to start: $1 sets $2. $3 $4 Then launch again."
}

# _nyia_hg_check_keys <common> — R3: keys no -c override can make safe. MEASURED: symlink,
# recursive and onbranch include routes all run code; worktreeConfig adds a second config file.
# Promisor keys count without extensions.partialClone: MEASURED on git 2.39, remote.<n>.promisor
# alone makes a missing object lazy-fetch and run that remote's uploadpack.
_nyia_hg_check_keys() {
    local -x LC_ALL=C
    local cf="$1/config" k has_partial=0 upload=""
    while IFS= read -r k; do
        case "$k" in
            include.path|includeif.*)
                _nyia_hg_refuse_key "$cf" "$k" "A container could change the included file, and your git would run what it sets." "Move this setting to ~/.gitconfig."; return 3 ;;
            extensions.worktreeconfig)
                _nyia_hg_refuse_key "$cf" "$k" "A container could write config.worktree, and your git would run what it sets." "Run git config --unset extensions.worktreeConfig in this repo."; return 3 ;;
            extensions.partialclone|remote.*.promisor|remote.*.partialclonefilter) has_partial=1 ;;
            remote.*.uploadpack) upload="$k" ;;
        esac
    done <<<"$NYIA_HG_KEYS"
    if [[ "$has_partial" == 1 && -n "$upload" ]]; then
        _nyia_hg_refuse_key "$cf" "$upload" "With a promisor remote, a missing object makes git fetch from that remote and run this program." "Remove this setting with git config --unset."
        return 3
    fi
}

# _nyia_hg_filter_overrides — sets NYIA_HG_FILTER_ARGS: blanks every filter driver the repo
# config defines. Its names are unknown in advance, so no fixed list could cover them. A name
# `-c` cannot express (it splits at the first =) is refused rather than left armed.
_nyia_hg_filter_overrides() {
    local -x LC_ALL=C
    local k n
    NYIA_HG_FILTER_ARGS=()
    while IFS= read -r k; do
        [[ "$k" == filter.*.* ]] || continue
        n="${k#filter.}"; n="${n%.*}"
        if [[ ! "$n" =~ ^[A-Za-z0-9._-]+$ ]]; then
            _nyia_hg_refuse_key "$NYIA_HG_COMMON/config" "$k" "Nyia cannot neutralize a filter with this name, and git would run it." "Rename the filter or remove this setting."
            return 3
        fi
        NYIA_HG_FILTER_ARGS+=(-c "filter.$n.clean=" -c "filter.$n.smudge=" -c "filter.$n.process=" -c "filter.$n.required=false")
    done <<<"$NYIA_HG_KEYS"
}

# nyia_host_git_inspect <dir> — every check, no git run on the repo. 0 fine, 128 no repo, 3 refused.
nyia_host_git_inspect() {
    NYIA_HG_REASON=""; NYIA_HG_KIND=""
    _nyia_hg_locate "$1" || return $?
    _nyia_hg_config_keys "$NYIA_HG_COMMON" || return $?
    _nyia_hg_check_keys "$NYIA_HG_COMMON" || return $?
    _nyia_hg_filter_overrides
}

# _nyia_hg_scrub_env — drop every inherited variable that redirects git or names a program.
_nyia_hg_scrub_env() {
    local v
    unset GIT_DIR GIT_WORK_TREE GIT_COMMON_DIR GIT_INDEX_FILE GIT_OBJECT_DIRECTORY \
        GIT_ALTERNATE_OBJECT_DIRECTORIES GIT_CONFIG_COUNT GIT_CONFIG_PARAMETERS GIT_EXTERNAL_DIFF \
        GIT_SSH GIT_SSH_COMMAND GIT_ASKPASS GIT_PAGER GIT_EDITOR
    for v in "${!GIT_CONFIG_KEY_@}" "${!GIT_CONFIG_VALUE_@}"; do
        unset "$v"
    done
    # WHY file only: every remote transport runs a repo-named program (sshCommand, gitProxy,
    # ext::), and url.*.insteadOf can rewrite a plain path into one of them. MEASURED.
    export GIT_ALLOW_PROTOCOL=file GIT_TERMINAL_PROMPT=0
}

# _nyia_hg_rawgit_outside <git args...> — git with no repo in scope, from /.
_nyia_hg_rawgit_outside() {
    (
        _nyia_hg_scrub_env
        cd / || exit 128
        git "$@"
    )
}

# NYIA_HG_HOOK_EVENTS — every event of githooks(5). WHY a fixed list: git 2.54 and later also runs hooks
# from the config (hook.<name>.command + hook.<name>.event), which core.hooksPath does not stop. MEASURED
# with git 2.56.1: hook.<event>.enabled=false stops them, whatever their names, and wins over a `true` in
# the repository. Reading the names from the repository instead would leave a moment to add one (Plan 499
# R6b). An older git ignores the key. A new event in git's manual must be added here.
NYIA_HG_HOOK_EVENTS="applypatch-msg pre-applypatch post-applypatch pre-commit pre-merge-commit
    prepare-commit-msg commit-msg post-commit pre-rebase post-checkout post-merge pre-push pre-receive
    update proc-receive post-receive post-update reference-transaction receive-report push-to-checkout
    pre-auto-gc post-rewrite sendemail-validate fsmonitor-watchman p4-changelist p4-prepare-changelist
    p4-post-changelist p4-pre-submit post-index-change"

# _nyia_hg_run <git args...> — git with the fixed overrides, in the caller's cwd and env.
# diff/log/show get the flags that switch off per-path drivers (diff.<name>.command, textconv),
# whose names, like the filters', the repo config chooses.
# WHY --ignore-submodules and checkout -q (Plan 499 R5): a .gitmodules with `ignore = none` wins over
# -c diff.ignoreSubmodules=all; status, diff and the summary checkout prints then enter the nested
# repository and run the filter ITS config names. The command line wins over .gitmodules. The caller's own
# options come after these, so they win.
_nyia_hg_run() {
    local sub="$1" event IFS=$' \t\n'; shift
    local -a flags=() hooks_off=()
    case "$sub" in
        diff) flags=(--no-ext-diff --no-textconv --ignore-submodules=all) ;;
        log|show) flags=(--no-ext-diff --no-textconv) ;;
        status) flags=(--ignore-submodules=all) ;;
        checkout) flags=(-q) ;;
    esac
    for event in $NYIA_HG_HOOK_EVENTS; do hooks_off+=(-c "hook.$event.enabled=false"); done
    git --no-pager -c core.fsmonitor=false -c core.hooksPath=/dev/null -c core.pager=cat \
        -c core.editor=false -c core.askPass= -c diff.external= -c core.alternateRefsCommand= \
        -c log.showSignature=false -c gc.auto=0 -c maintenance.auto=false \
        -c submodule.recurse=false -c fetch.recurseSubmodules=false -c diff.ignoreSubmodules=all \
        "${hooks_off[@]}" "${NYIA_HG_FILTER_ARGS[@]}" "$sub" "${flags[@]}" "$@"
}

_nyia_hg_no_repo() {
    (
        NYIA_HG_FILTER_ARGS=()
        _nyia_hg_scrub_env
        cd / || exit 128
        _nyia_hg_run "$@"
    )
}

# nyia_host_git <dir> <git args...> | nyia_host_git --no-repo <git args...>
# Runs in a subshell: the pins and the scrubbed environment end with the call. --no-repo runs
# from / (the clone: a cwd repo's config must play no part), so its paths must be absolute.
nyia_host_git() {
    local dir="${1:-}"; shift || return 2
    if [[ "$dir" == "--no-repo" ]]; then
        _nyia_hg_no_repo "$@"
        return
    fi
    (
        nyia_host_git_inspect "$dir" || {
            rc=$?
            [[ -z "$NYIA_HG_REASON" ]] || printf '%s\n' "$NYIA_HG_REASON" >&2
            exit "$rc"
        }
        _nyia_hg_scrub_env
        cd -P -- "$dir" || exit 128
        export GIT_DIR="$NYIA_HG_GITDIR" GIT_WORK_TREE="$NYIA_HG_ROOT"
        _nyia_hg_run "$@"
    )
}

# === R3 FINGERPRINT: WHAT THIS REPO CAN MAKE GIT RUN ===
# WHY apart from the wrapper: the user also runs git in this repo, outside any wrapper, so they
# need to see what it can execute. The launch gate records it (R5).

# The largest file hashed. WHY 16 MiB, far above the config cap: a hook can be a compiled binary, and
# over the cap it only reads as "unreadable", a finding. The read goes to a temp, so without a cap a
# planted huge hook would fill the disk at every launch.
NYIA_GES_HASH_MAX=16777216

# _nyia_ges_hash_file <root> <rel> — sha256 of a file read no-follow, or "unreadable" (also over the
# cap). WHY a temp: `reader | hasher` hides the reader's status, and a failed read would hash to one
# constant. ulimit stops the reader near the cap; the size check makes the cap exact.
_nyia_ges_hash_file() {
    local tmp size out="unreadable"
    tmp="$(mktemp)" || { echo unreadable; return 0; }
    if ( ulimit -f $(( NYIA_GES_HASH_MAX / 1024 + 1 )); nyia_safe_read_under "$1" "$2" > "$tmp" ) 2>/dev/null \
        && size="$(wc -c < "$tmp")" && (( size <= NYIA_GES_HASH_MAX )); then
        out="$(nyia_sha256_stdin < "$tmp")" || out="unreadable"
    fi
    rm -f -- "$tmp"
    printf '%s\n' "$out"
}

# _nyia_ges_exec_key <key> — 0 when a config key names a program or reroutes what git reads.
_nyia_ges_exec_key() {
    case "$1" in
        core.fsmonitor|core.hookspath|core.sshcommand|core.pager|core.editor|core.askpass|core.gitproxy) return 0 ;;
        core.alternaterefscommand|core.worktree|diff.external|sequence.editor|gpg.program|gpg.*.program) return 0 ;;
        diff.*.command|diff.*.textconv|merge.*.driver|filter.*.clean|filter.*.smudge|filter.*.process) return 0 ;;
        credential.helper|credential.*.helper|pager.*|url.*.insteadof|url.*.pushinsteadof) return 0 ;;
        remote.*.uploadpack|remote.*.receivepack|remote.*.vcs|submodule.*.update|gc.recentobjectshook) return 0 ;;
        include.path|includeif.*|extensions.worktreeconfig|extensions.partialclone) return 0 ;;
        difftool.*.cmd|mergetool.*.cmd|man.*.cmd|browser.*.cmd|web.browser|uploadpack.packobjectshook) return 0 ;;
        gpg.ssh.defaultkeycommand|mergetool.*.path|difftool.*.path|trailer.*.cmd|trailer.*.command|imap.tunnel) return 0 ;;
        hook.*.command|interactive.difffilter|tar.*.command|guitool.*.cmd|browser.*.path|man.*.path) return 0 ;;
        sendemail.*cmd|sendemail.smtpserver|sendemail.*.smtpserver|instaweb.httpd|instaweb.browser) return 0 ;;
        lfs.customtransfer.*.path|lfs.extension.*.clean|lfs.extension.*.smudge) return 0 ;;
    esac
    return 1
}

# _nyia_ges_exec_value <key> <value> — keys harmless on their own, whose value opens a route to a
# program. MEASURED: protocol.ext.allow=always + remote.o.url=ext::<cmd> runs <cmd> on a plain fetch.
# `::` is git's <helper>::<address>, which runs git-remote-<helper>. Git reads the policy case-blind.
_nyia_ges_exec_value() {
    case "$1" in
        protocol.allow|protocol.*.allow)
            case "$2" in [Nn][Ee][Vv][Ee][Rr]) return 1 ;; esac
            return 0 ;;
        remote.*.url|remote.*.pushurl) [[ "$2" == *::* ]] ;;
        *) return 1 ;;
    esac
}

# _nyia_ges_module_worktree <gitdir> <key> <value> — 0 for the core.worktree git itself writes in
# .git/modules/<name>/config: exactly enough ../ to climb out to the root, then a path inside it. WHY
# exempt: every absorbed submodule has one, and a prompt per submodule would teach people to answer y.
_nyia_ges_module_worktree() {
    local rel v="$3"
    [[ "$2" == core.worktree && "$1" == "$NYIA_HG_ROOT"/* && "$1" == */.git/modules/* ]] || return 1
    rel="${1#"$NYIA_HG_ROOT"/}"
    while [[ -n "$rel" ]]; do
        [[ "$v" == ../* ]] || return 1
        v="${v#../}"
        case "$rel" in */*) rel="${rel#*/}" ;; *) rel="" ;; esac
    done
    [[ -n "$v" && "$v" != /* && "/$v/" != */../* ]]
}

# _nyia_ges_value_for_display <value> — one safe line for the prompt. WHY: the person approving must
# see what the key runs, and the value is written by the repository: controls and non-ASCII could
# redraw the terminal or disguise text, and a long value could push its payload off the line, so a
# cut says so. Only URL-safe characters count as a URL password, so masking cannot swallow a command.
NYIA_GES_VALUE_SHOWN=160
_nyia_ges_value_for_display() {
    local v
    v="$(printf '%s' "$1" | LC_ALL=C tr '\000-\037\177-\377' '?' \
        | LC_ALL=C sed -E 's#://[A-Za-z0-9._~%+-]+(:[A-Za-z0-9._~%+-]+)?@#://***@#g')"
    if (( ${#v} > NYIA_GES_VALUE_SHOWN )); then
        v="${v:0:NYIA_GES_VALUE_SHOWN}... [cut: ${#v} characters in all]"
    fi
    printf '%s' "$v"
}

# _nyia_ges_config_entries <common> — sets NYIA_GES_ENTRIES, NUL-free: one "key sha-of-value" line
# per entry, and NYIA_GES_HITS, each key with its value for display. WHY hashed: a value can hold a newline. Parsed like
# _nyia_hg_config_keys, never expanded.
_nyia_ges_config_entries() {
    local cfg e k v
    NYIA_GES_ENTRIES=""; NYIA_GES_HITS=""
    cfg="$(nyia_safe_read_control_under "$1" config "$NYIA_HG_CONFIG_MAX")" || return 1
    while IFS= read -r -d '' e; do
        k="${e%%$'\n'*}"; v=""
        [[ "$e" != *$'\n'* ]] || v="${e#*$'\n'}"
        ! _nyia_ges_module_worktree "$1" "$k" "$v" || continue
        # WHY out of the print: git runs an alias only when the user types that name, and it stops no
        # builtin. Gating on it would fail CI for a setting nothing there runs (D-20261101-alias).
        if [[ "$k" == alias.* ]]; then NYIA_GES_ALIASES+=("$k"); continue; fi
        _nyia_ges_exec_key "$k" || _nyia_ges_exec_value "$k" "$v" || continue
        NYIA_GES_HITS+="$k${v:+ = $(_nyia_ges_value_for_display "$v")}"$'\n'
        NYIA_GES_ENTRIES+="$k $(printf '%s' "$e" | nyia_sha256_stdin)"$'\n'
    done < <(_nyia_hg_rawgit_outside config --file - --no-includes --list -z <<<"$cfg")
}

# _nyia_ges_config <common> — manifest + findings for the repo config. Only entries that can run a
# program enter the print. WHY not the whole file: every `git push -u` on the host rewrites it, and
# a prompt per branch would teach people to answer y. An entry not on the list is shown by nothing.
_nyia_ges_config() {
    local k cf="$1/config"
    [[ -e "$cf" || -L "$cf" ]] || return 0
    if ! _nyia_hg_config_keys "$1" || ! _nyia_ges_config_entries "$1"; then
        _nyia_ges_add "config uninspectable"
        _nyia_ges_find "$cf: could not inspect (a link, unreadable, or malformed)"
        return 0
    fi
    _nyia_ges_add "$NYIA_GES_ENTRIES"
    while IFS= read -r k; do
        [[ -z "$k" ]] || _nyia_ges_find "$cf: sets $k"
    done <<<"$NYIA_GES_HITS"
}

# _nyia_ges_hooks <common> — every hook but *.sample: name, x bit, bytes. Only an executable one,
# or one that cannot be read, is a finding: git ignores the rest, but a later chmod must change the print.
_nyia_ges_hooks() {
    local h name x sum dir="$1/hooks"
    [[ -e "$dir" || -L "$dir" ]] || return 0
    if [[ -L "$dir" || ! -d "$dir" || ! -r "$dir" || ! -x "$dir" ]]; then
        _nyia_ges_add "hooks uninspectable"
        _nyia_ges_find "$dir: could not inspect"
        return 0
    fi
    for h in "$dir"/* "$dir"/.[!.]*; do
        [[ -e "$h" || -L "$h" ]] || continue
        name="${h##*/}"
        [[ "$name" == *.sample ]] && continue
        x="-"; [[ -x "$h" ]] && x="x"
        sum="$(_nyia_ges_hash_file "$1" "hooks/$name")"
        _nyia_ges_add "hook $name $x $sum"
        if [[ "$x" == x || "$sum" == unreadable ]]; then
            _nyia_ges_find "$dir/$name: a hook git would run"
        fi
    done
}

# _nyia_ges_control_file <common> <rel> <what> — one optional file: fingerprinted, and reported.
_nyia_ges_control_file() {
    [[ -e "$1/$2" || -L "$1/$2" ]] || return 0
    _nyia_ges_add "$2 $(_nyia_ges_hash_file "$1" "$2")"
    _nyia_ges_find "$1/$2: $3"
}

# _nyia_ges_routing <common> — R4e, R4g: commondir files that send git to another repo's config.
# WHY normal values stay out of the print: the launch writes `./` itself (R4e, Plan 425; `.` before), and `git worktree add`
# in a session writes `../..`. Neither is news.
_nyia_ges_routing() {
    local c w v
    c="$1/commondir"
    if [[ -e "$c" || -L "$c" ]]; then
        v="$(_nyia_hg_read_value "$1" commondir 2>/dev/null)" || v="unreadable"
        if ! _nyia_hg_is_placeholder "$v"; then
            _nyia_ges_add "commondir $(_nyia_ges_hash_file "$1" commondir)"
            _nyia_ges_find "$c: routes git to '$v'"
        fi
    fi
    for w in "$1"/worktrees/*; do
        [[ -e "$w/commondir" || -L "$w/commondir" ]] || continue
        v="$(_nyia_hg_read_value "$1" "worktrees/${w##*/}/commondir" 2>/dev/null)" || v="unreadable"
        if [[ "$v" != "../.." ]]; then
            _nyia_ges_add "worktree ${w##*/} $(_nyia_ges_hash_file "$1" "worktrees/${w##*/}/commondir")"
            _nyia_ges_find "$w/commondir: routes git to '$v', expected ../.."
        fi
    done
}

_nyia_ges_add() { NYIA_GES_MANIFEST+="$1"$'\n'; }
_nyia_ges_find() { NYIA_GES_FINDINGS+=("$1"); }

# _nyia_ges_locate <dir> — the .git type goes into the print even when git must not run there.
_nyia_ges_locate() {
    local rc=0 root
    nyia_host_git_inspect "$1" >/dev/null 2>&1 || rc=$?
    [[ "$rc" -ne 128 ]] || return 128
    root="${NYIA_HG_ROOT:-$1}"
    if [[ -L "$root/.git" ]]; then
        _nyia_ges_add "gittype link"
        _nyia_ges_find "$root/.git: a symbolic link"
        return 3
    elif [[ -f "$root/.git" ]]; then
        _nyia_ges_add "gittype file $(_nyia_ges_hash_file "$root" .git)"
        [[ -n "${NYIA_HG_COMMON:-}" && "$rc" -ne 3 ]] && return 0
        _nyia_ges_find "$root/.git: a file that is not a verified git worktree link"
        return 3
    fi
    _nyia_ges_add "gittype dir"
    NYIA_HG_COMMON="$root/.git"
}

# === R3: NESTED REPOSITORIES ===
# MEASURED on git 2.39: `git status` in the root runs the fsmonitor and post-index-change hook of a
# repo its index names as a gitlink, and of a gitlink inside that one. An untracked nested repo is
# not entered. So each gitlink's git directory has the same surface as the root's.

# WHY a bound: each nested repo costs a few processes, and the box can write the index. Over it is a
# finding. WHY 128: above any submodule count seen in practice, and still under a second or two.
NYIA_GES_GITLINK_MAX=128
# The largest index listing kept. WHY: the listing goes to a temp, and the box can write the index.
NYIA_GES_INDEX_LIST_MAX=268435456

# _nyia_ges_digest <text> — one line for the print. WHY: a path can hold a newline.
_nyia_ges_digest() { printf '%s' "$1" | nyia_sha256_stdin; }

# _nyia_ges_list_index <common> <gitdir> <worktree> — the hardened git, its checks and its pins, with
# the index of any git directory. WHY not nyia_host_git: a submodule's .git is a gitfile, which it skips.
_nyia_ges_list_index() {
    (
        NYIA_HG_COMMON="$1"
        _nyia_hg_config_keys "$1" && _nyia_hg_check_keys "$1" && _nyia_hg_check_commondir "$1" \
            && _nyia_hg_filter_overrides || exit 3
        _nyia_hg_scrub_env
        cd -P -- "$3" || exit 128
        export GIT_DIR="$2" GIT_WORK_TREE="$3"
        ulimit -f $(( NYIA_GES_INDEX_LIST_MAX / 1024 ))
        _nyia_hg_run ls-files -s -z
    )
}

# _nyia_ges_gitlink_records <listing> — only the mode 160000 records. WHY the NUL/newline swap: a path
# can hold a newline, and this filters a large index without a shell loop or GNU grep -z.
_nyia_ges_gitlink_records() {
    LC_ALL=C tr '\000\n' '\n\000' < "$1" | LC_ALL=C grep -a '^160000 ' | LC_ALL=C tr '\000\n' '\n\000'
}

# _nyia_ges_budget — count one nested repo. 1 over the bound, with one finding.
_nyia_ges_budget() {
    NYIA_GES_SCANNED=$(( NYIA_GES_SCANNED + 1 ))
    [[ "$NYIA_GES_SCANNED" -gt "$NYIA_GES_GITLINK_MAX" ]] || return 0
    if [[ -z "$NYIA_GES_OVER" ]]; then
        NYIA_GES_OVER=1
        _nyia_ges_add "nested over bound"
        _nyia_ges_find "$NYIA_HG_ROOT: more than $NYIA_GES_GITLINK_MAX nested repositories: the rest were not checked"
    fi
    return 1
}

# _nyia_ges_link_path_ok <worktree> <path> — an index entry is untrusted: the box can write the index,
# and git hands ../x over without complaint (MEASURED). 1 = do not read there. A missing directory
# is a submodule not checked out: nothing can run.
_nyia_ges_link_path_ok() {
    local at="$1/$2"
    case "/$2/" in
        */../*|*/./*|*//*|*/[.][Gg][Ii][Tt]/*)
            _nyia_ges_add "gitlink unsafe $(_nyia_ges_digest "$2")"
            _nyia_ges_find "$1: the index names an unsafe submodule path '$2'"
            return 1 ;;
    esac
    [[ -d "$at" || -L "$at" ]] || return 1
    [[ -d "$at" && "$(nyia_physical_path "$at")" == "$at" ]] && return 0
    _nyia_ges_add "gitlink link $(_nyia_ges_digest "$2")"
    _nyia_ges_find "$at: a link where the index names a submodule"
    return 1
}

# _nyia_ges_gitfile_target <dir> — sets REPLY to where <dir>/.git points. WHY only inside this repo:
# a real submodule's target is under .git/modules, and elsewhere is not the box's or Nyia's to read.
_nyia_ges_gitfile_target() {
    local line t phys
    if ! line="$(_nyia_hg_read_value "$1" .git)" || [[ "$line" != "gitdir: "* ]]; then
        _nyia_ges_add "gitfile unreadable $1"
        _nyia_ges_find "$1/.git: neither a directory nor a readable gitfile"
        return 1
    fi
    t="${line#gitdir: }"
    [[ "$t" == /* ]] || t="$1/$t"
    phys="$(nyia_physical_path "$t")" || phys=""
    if [[ -n "$phys" && ( "$phys" == "$NYIA_HG_ROOT"/* || "$phys" == "$NYIA_HG_COMMON"/* ) ]]; then
        REPLY="$phys"
        return 0
    fi
    _nyia_ges_add "gitfile outside $(_nyia_ges_digest "$1 $t")"
    _nyia_ges_find "$1/.git: points outside this repository ('$t'), and was not read"
    return 1
}

# _nyia_ges_link_gitdir <dir> — sets REPLY to the git directory of a checked out gitlink. 1 = none.
_nyia_ges_link_gitdir() {
    local g="$1/.git"
    if [[ -L "$g" ]]; then
        _nyia_ges_add "gitlink dotgit-link $1"
        _nyia_ges_find "$g: a symbolic link, and was not read"
        return 1
    fi
    [[ -e "$g" ]] || return 1
    if [[ -d "$g" ]]; then
        REPLY="$g"
        return 0
    fi
    _nyia_ges_gitfile_target "$1"
}

# _nyia_ges_nested_print <gitdir> — sets NYIA_GES_SUB: one digest of what this git directory can run,
# empty for nothing. WHY a digest per repo: the manifest is sorted, so a bare entry would not say which
# repo holds it. WHY an empty one adds no line: a healthy submodule must not change an approved print.
_nyia_ges_nested_print() {
    local NYIA_GES_MANIFEST=""
    _nyia_ges_gitdir_surface "$1"
    NYIA_GES_SUB=""
    [[ -z "${NYIA_GES_MANIFEST//$'\n'/}" ]] || NYIA_GES_SUB="$(LC_ALL=C sort <<<"$NYIA_GES_MANIFEST" | nyia_sha256_stdin)"
}

# _nyia_ges_nested <gitdir> — scan one nested git directory once. 1 = seen already: two routes reach
# a submodule, the gitlink and the .git/modules sweep, and one report is enough.
_nyia_ges_nested() {
    [[ "$NYIA_GES_SEEN" != *$'\n'"$1"$'\n'* ]] || return 1
    NYIA_GES_SEEN+="$1"$'\n'
    _nyia_ges_nested_print "$1"
    [[ -z "$NYIA_GES_SUB" ]] || _nyia_ges_add "nested $(_nyia_ges_digest "${1#"$NYIA_HG_ROOT"/}") $NYIA_GES_SUB"
}

# _nyia_ges_gitlink <worktree> <path> — one index entry, and the gitlinks of the repo it names.
_nyia_ges_gitlink() {
    _nyia_ges_budget || return 0
    _nyia_ges_link_path_ok "$1" "$2" || return 0
    _nyia_ges_link_gitdir "$1/$2" || return 0
    local g="$REPLY"
    _nyia_ges_nested "$g" || return 0
    _nyia_ges_gitlinks "$1/$2" "$g" "$g"
}

# _nyia_ges_index_files_ok <gitdir> <common> — 1, with one finding, when the index or a shared index part
# is not a regular file. WHY: git opens either one, and a FIFO would hang it (MEASURED for sharedindex.*,
# a split index). WHY this and not timeout(1): macOS does not ship it. WHY both dirs: a linked worktree.
_nyia_ges_index_files_ok() {
    local f
    for f in "$1/index" "$1"/sharedindex.* "$2"/sharedindex.*; do
        [[ -L "$f" || ( -e "$f" && ! -f "$f" ) ]] || continue
        _nyia_ges_add "index irregular $f"
        _nyia_ges_find "$f: not a regular file"
        return 1
    done
}

# _nyia_ges_gitlinks <worktree> <common> <gitdir> — every gitlink of this index. An unlistable index is
# a finding: nothing can be said about what it names.
_nyia_ges_gitlinks() {
    local tmp e i="$3/index"
    _nyia_ges_index_files_ok "$3" "$2" || return 0
    tmp="$(mktemp)" || tmp=""
    if [[ -z "$tmp" ]] || ! _nyia_ges_list_index "$2" "$3" "$1" >"$tmp" 2>/dev/null; then
        _nyia_ges_add "index unlisted $i"
        _nyia_ges_find "$i: could not list its submodule entries"
    else
        while [[ -z "$NYIA_GES_OVER" ]] && IFS= read -r -d '' e; do
            _nyia_ges_gitlink "$1" "${e#*$'\t'}" </dev/null
        done < <(_nyia_ges_gitlink_records "$tmp")
    fi
    [[ -z "$tmp" ]] || rm -f -- "$tmp"
}

# _nyia_ges_modules <common> — .git/modules: a module no gitlink names yet runs once the user's
# `git submodule update` brings it back. WHY HEAD: a branch called config is a file of that name too,
# and git treats a directory with no HEAD as no repo.
_nyia_ges_modules() {
    local f dir="$1/modules"
    [[ -e "$dir" || -L "$dir" ]] || return 0
    if [[ -L "$dir" || ! -d "$dir" ]]; then
        _nyia_ges_add "modules irregular"
        _nyia_ges_find "$dir: not a real directory"
        return 0
    fi
    while [[ -z "$NYIA_GES_OVER" ]] && IFS= read -r -d '' f; do
        [[ -e "${f%/config}/HEAD" ]] || continue
        [[ "$NYIA_GES_SEEN" != *$'\n'"${f%/config}"$'\n'* ]] || continue
        _nyia_ges_budget || break
        _nyia_ges_nested "${f%/config}" </dev/null || true
    done < <(find "$dir" -name config ! -type d -print0 2>/dev/null)
}

# _nyia_ges_gitdir_surface <gitdir> — what one git directory can make git run.
_nyia_ges_gitdir_surface() {
    _nyia_ges_config "$1"
    _nyia_ges_hooks "$1"
    _nyia_ges_control_file "$1" info/attributes "per-path attributes that can select a filter or diff driver"
    _nyia_ges_control_file "$1" objects/info/alternates "objects read from another location"
    _nyia_ges_routing "$1"
}

# nyia_git_exec_surface <dir> — sets NYIA_GES_FINGERPRINT and NYIA_GES_FINDINGS. The only git run on
# a repo is a hardened ls-files. 128 = no repo. "Could not inspect" is a finding, never a silent pass.
nyia_git_exec_surface() {
    NYIA_GES_MANIFEST=""; NYIA_GES_FINDINGS=(); NYIA_GES_FINGERPRINT=""
    NYIA_HG_ROOT=""; NYIA_HG_COMMON=""; NYIA_HG_GITDIR=""
    NYIA_GES_SEEN=$'\n'; NYIA_GES_SCANNED=0; NYIA_GES_OVER=""; NYIA_GES_ALIASES=()
    local rc=0 c
    _nyia_ges_locate "$1" || rc=$?
    [[ "$rc" -ne 128 ]] || return 128
    if [[ "$rc" -eq 0 ]]; then
        c="$NYIA_HG_COMMON"
        _nyia_ges_gitdir_surface "$c"
        _nyia_ges_gitlinks "$NYIA_HG_ROOT" "$c" "${NYIA_HG_GITDIR:-$c}"
        _nyia_ges_modules "$c"
    fi
    NYIA_GES_FINGERPRINT="$(LC_ALL=C sort <<<"$NYIA_GES_MANIFEST" | nyia_sha256_stdin)"
}

# nyia_git_exec_surface_warn <dir> — one stderr block, or nothing when there is nothing to show.
nyia_git_exec_surface_warn() {
    local f
    nyia_git_exec_surface "$1" || return 0
    [[ "${#NYIA_GES_FINDINGS[@]}" -gt 0 ]] || return 0
    {
        echo "Nyia Keeper: your own git can run what this repository sets. A container can write these:"
        for f in "${NYIA_GES_FINDINGS[@]}"; do
            printf '  %s\n' "$(nyia_show_config_text "$f")"
        done
        echo "If you did not set one of these, remove it before you run git in this repository."
    } >&2
}

# sanitize_git_finding <text> — a planted name must not write escape sequences to the terminal. A thin
# wrapper (Plan 415 R1): the shared nyia_show_config_text, so C1 and bidi controls are escaped too, not
# only C0 (the old `tr -d` kept them), and a missing escaper gives the fixed marker.
sanitize_git_finding() {
    nyia_show_config_text "$1"
}

# nyia_host_git_skipped <dir> — 0 when Nyia's branch handling must leave this repo alone.
nyia_host_git_skipped() {
    local rc=0
    ( nyia_host_git_inspect "$1" >/dev/null 2>&1 ) || rc=$?
    [[ "$rc" -eq 3 ]]
}

# nyia_git_launch_gate <repo> — the launch's answer to nyia_host_git_inspect, printed, since most
# call sites silence stderr. 1 = stop the launch. A skip warns once per repo and continues: Nyia's
# git stays out, and OWNER-3 keeps the launch. Everything else meets the trust record (R5).
nyia_git_launch_gate() {
    local rc=0
    nyia_host_git_inspect "$1" || rc=$?
    if [[ "$rc" -eq 3 && "$NYIA_HG_KIND" == "refuse" ]]; then
        print_error "$NYIA_HG_REASON"
        return 1
    fi
    [[ "$rc" -ne 128 ]] || return 0
    _NYIA_GSE_WAS_REPO+="$1"$'\n'   # the session end must not lose a repo whose .git vanished
    # First: Nyia's old hook is not something for the user to approve.
    [[ -z "${NYIA_HG_COMMON:-}" ]] || nyia_git_legacy_hook_cleanup "$NYIA_HG_COMMON"
    if [[ "$rc" -eq 3 ]]; then
        print_warning "$NYIA_HG_REASON"
        nyia_git_exec_surface_warn "$1"
        return 0
    fi
    nyia_git_trust_gate "$1"
}

# === R5: THE FINGERPRINT IS A TRUST RECORD ===
NYIA_GIT_TRUST_NAME="git-exec-surface"

# _nyia_gt_print_findings — the findings, a planted name unable to reach the terminal raw.
_nyia_gt_print_findings() {
    local f
    for f in "${NYIA_GES_FINDINGS[@]}"; do
        printf '  %s\n' "$(nyia_show_config_text "$f")" >&2
    done
}

# _nyia_gt_can_ask — both ends are a terminal. A seam for the tests.
# Plan 386: one shared test (lib/cli-parser.sh nyia_terminal_can_ask): an unattended run never prompts, terminal or not.
_nyia_gt_can_ask() { if declare -F nyia_terminal_can_ask >/dev/null 2>&1; then nyia_terminal_can_ask; else [[ -t 0 && -t 2 ]]; fi; }

# _nyia_gt_approve <repo> — OWNER-2 a: show, ask in a terminal, refuse without one.
_nyia_gt_approve() {
    local answer=""
    echo "Nyia Keeper: your own git can run what this repository sets, and this is new or changed since you last approved it:" >&2
    _nyia_gt_print_findings
    if ! _nyia_gt_can_ask; then
        nyia_refuse_no_terminal "the git settings of $1" "your own git would run what this repository sets (listed above); remove the settings you did not set" \
            "$(nyia_launch_command "${PROJECT_PATH:-$1}")"
        return $?
    fi
    printf 'Did you set these, and do you trust them? [y/N] ' >&2
    IFS= read -r answer || answer=""
    case "$answer" in y|Y|yes|YES|Yes) ;; *) echo "Refused: nothing was started. Remove what you did not set, then launch again." >&2; return 1 ;; esac
    nyia_trust_record_put "$1" "$NYIA_GIT_TRUST_NAME" <<<"$NYIA_GES_FINGERPRINT" && return 0
    echo "Nyia refuses to start: the approval could not be recorded." >&2
    return 1
}

# _nyia_gt_note_aliases <repo> — one line, each launch, never a stop. WHY shown at all: a repo alias
# overrides the user's ~/.gitconfig alias of that name, so a typed `git st` can run something new.
_nyia_gt_note_aliases() {
    local n="${#NYIA_GES_ALIASES[@]}" list extra=""
    [[ "$n" -gt 0 ]] || return 0
    list="${NYIA_GES_ALIASES[*]:0:5}"
    [[ "$n" -le 5 ]] || extra=" and $(( n - 5 )) more"
    printf 'Nyia Keeper: note: %s sets git aliases, which run only when you type them: %s%s\n' "$1" "$(nyia_show_config_text "$list")" "$extra" >&2
}

# nyia_git_trust_gate <repo> — R5. Equal = silent. WHY a repo with no finding records silently: nothing
# in it can run a program, and asking on every project would teach people to answer y.
nyia_git_trust_gate() {
    local rc=0
    nyia_git_exec_surface "$1" || return 0
    _nyia_gt_note_aliases "$1"
    nyia_trust_record_check "$1" "$NYIA_GIT_TRUST_NAME" <<<"$NYIA_GES_FINGERPRINT" || rc=$?
    [[ "$rc" -ne 0 ]] || return 0
    if [[ "${#NYIA_GES_FINDINGS[@]}" -eq 0 ]]; then
        nyia_trust_record_put "$1" "$NYIA_GIT_TRUST_NAME" <<<"$NYIA_GES_FINGERPRINT" || true
        return 0
    fi
    if [[ "$rc" -eq 3 ]]; then
        echo "Nyia refuses to start: the approval record for what $1 can run could not be checked." >&2
        _nyia_gt_print_findings
        return 1
    fi
    _nyia_gt_approve "$1"
}

# nyia_git_session_end_check <repo> — R5, R4g: tell the user before the prompt returns. The record
# stays as it was, so the next launch asks. No record on a repo the launch skipped: no news.
# Plan 383 R10: 0 ok, 1 changed (warned), 2 skipped (could not be compared), 128 not a git repo.
nyia_git_session_end_check() {
    local rc=0
    nyia_git_exec_surface "$1" || return 128
    nyia_trust_record_check "$1" "$NYIA_GIT_TRUST_NAME" <<<"$NYIA_GES_FINGERPRINT" || rc=$?
    [[ "$rc" -ne 0 ]] || return 0
    if [[ "${#NYIA_GES_FINDINGS[@]}" -eq 0 ]]; then
        nyia_trust_record_put "$1" "$NYIA_GIT_TRUST_NAME" <<<"$NYIA_GES_FINGERPRINT" || true
        return 0
    fi
    [[ "$rc" -ne 2 ]] || ! nyia_host_git_skipped "$1" || return 2
    {
        echo ""
        echo "Nyia Keeper: WARNING: during this session, $1 changed what your git can run:"
        _nyia_gt_print_findings
        echo "Do not run git there, and close editors that poll it, until you have checked this. The next launch will ask."
    } >&2
    return 1
}

# _nyia_gse_one <repo> — one repo's check, folded into the launch result: changed > skipped > ok.
# A directory that is no git repo was not checked: no line, no effect on the result. WHY the
# exception: a repo the launch gate saw as git and that is no repo now (its .git removed or broken
# during the session) could not be compared. Dropping it would let another clean repo read `ok`.
_nyia_gse_one() {
    local rc=0 word
    nyia_git_session_end_check "$1" || rc=$?
    if [[ "$rc" -eq 128 ]] && _nyia_gse_was_repo "$1"; then
        echo "Nyia Keeper: WARNING: $(nyia_show_config_text "$1") was a git repository at launch and is not one now. Check it before you run git there." >&2
        rc=2
    fi
    case "$rc" in 0) word=ok ;; 1) word=changed ;; 2) word=skipped ;; *) return 0 ;; esac
    _NYIA_GSE_LINES+="git-exec-surface $word $(nyia_launch_pct_encode "$1")"$'\n'
    case "$word:$_NYIA_GSE_RESULT" in
        changed:*|skipped:ok|skipped:|ok:) _NYIA_GSE_RESULT="$word" ;;
    esac
}

# _nyia_gse_was_repo <dir> — 0 when the launch gate saw <dir> as a git repo (exact path match).
_nyia_gse_was_repo() {
    local line
    while IFS= read -r line; do
        [[ -n "$line" && "$line" == "$1" ]] && return 0
    done <<<"$_NYIA_GSE_WAS_REPO"
    return 1
}

# nyia_git_session_end_checks <project> — the project and each rw workspace repo, then the launch's
# audit file (Plan 383 R10). Always 0: the audit never changes the launch's exit code.
nyia_git_session_end_checks() {
    local i
    _NYIA_GSE_RESULT=""; _NYIA_GSE_LINES=""
    _nyia_gse_one "$1"
    for i in "${!WORKSPACE_REPOS[@]}"; do
        [[ "${WORKSPACE_REPO_MODES[i]:-rw}" == ro ]] || _nyia_gse_one "${WORKSPACE_REPOS[i]}"
    done
    nyia_launch_status_finish "${_NYIA_GSE_RESULT:-skipped}" "$_NYIA_GSE_LINES"
    return 0
}

# === Plan 383 R10: THE PER-LAUNCH AUDIT FILE ===
# A driver cannot act on a stderr warning, so each launch also writes one status file it can read:
# <project state dir>/session-end/<id>.status. Host-owned (never the project mount), 0700 dir, 0600
# file, temp + ln/rename, no link followed. Format and meaning: docs/AUTOMATE_CONTRACT.md section 7.
NYIA_LAUNCH_ID=""; NYIA_LAUNCH_STATUS_FILE=""; NYIA_LAUNCH_STARTED=""
NYIA_LAUNCH_KEEP_DONE=50
_NYIA_GSE_RESULT=""; _NYIA_GSE_LINES=""; _NYIA_GSE_WAS_REPO=""

# nyia_launch_id_valid <id> — the C locale: under a UTF-8 collation [A-Za-z] also matches accented letters.
nyia_launch_id_valid() {
    local -x LC_ALL=C
    [[ "${1:-}" =~ ^[A-Za-z0-9._-]{1,64}$ ]]
}

# _nyia_launch_new_id — <UTC timestamp>-<8 random hex>. A seam for the collision tests.
_nyia_launch_new_id() {
    local hex
    hex="$(od -An -N4 -tx1 /dev/urandom 2>/dev/null | tr -d ' \n')"
    [[ "$hex" =~ ^[0-9a-f]{8}$ ]] || return 1
    printf '%s-%s\n' "$(date -u +%Y%m%dT%H%M%SZ)" "$hex"
}

# nyia_launch_pct_encode <text> — every byte outside [A-Za-z0-9._/-] as %XX (uppercase), so a line
# splits on single spaces whatever the path holds (space, newline, %, non-ASCII). Per byte: C locale.
nyia_launch_pct_encode() {
    local -x LC_ALL=C
    local s="$1" out="" c i
    for (( i = 0; i < ${#s}; i++ )); do
        c="${s:i:1}"
        if [[ "$c" == [A-Za-z0-9._/-] ]]; then out+="$c"; else printf -v c '%%%02X' "'$c"; out+="$c"; fi
    done
    printf '%s' "$out"
}

# _nyia_launch_status_dir <project> [avoid_dir]... — <state dir>/session-end, 0700, refused if a link.
_nyia_launch_status_dir() {
    local state
    declare -F nyia_project_state_dir >/dev/null 2>&1 || return 1
    state="$(nyia_project_state_dir "$@" 2>/dev/null)" || return 1
    _nyia_prepare_run_dir "$state/session-end" 2>/dev/null || return 1
    printf '%s/session-end\n' "$state"
}

# _nyia_launch_tmp <dir> <body> — a fresh 0600 file in <dir> holding <body>; prints its path. The
# name never ends in .status, so rotation and readers never see a half-written file.
_nyia_launch_tmp() {
    local tmp
    tmp="$(umask 077; mktemp "$1/.launch.XXXXXXXX.tmp" 2>/dev/null)" || return 1
    printf '%s' "$2" > "$tmp" 2>/dev/null || { rm -f "$tmp"; return 1; }
    printf '%s\n' "$tmp"
}

# _nyia_launch_try_reserve <dir> <id> — 0 reserved, 1 the name is taken, 2 nothing could be written.
# WHY the check before ln: `ln` into an existing directory would create the link INSIDE it.
_nyia_launch_try_reserve() {
    local f="$1/$2.status" tmp rc=0
    [[ ! -e "$f" && ! -L "$f" ]] || return 1
    tmp="$(_nyia_launch_tmp "$1" "state=running launch=$2 started=$NYIA_LAUNCH_STARTED pid=$$"$'\n')" || return 2
    ln -n "$tmp" "$f" 2>/dev/null || rc=1
    rm -f "$tmp"
    (( rc == 0 )) && return 0
    [[ -e "$f" || -L "$f" ]] && return 1
    return 2
}

# _nyia_launch_reserved <dir> — this launch owns <dir>/<id>.status; say where it is.
_nyia_launch_reserved() {
    NYIA_LAUNCH_STATUS_FILE="$1/$NYIA_LAUNCH_ID.status"
    # Plan 460 R10: details at debug; the no-audit warning below (with the id) stays at every level.
    if declare -f nyia_log_debug >/dev/null 2>&1; then
        nyia_log_debug "Nyia launch id: $NYIA_LAUNCH_ID"
        nyia_log_debug "Nyia launch audit: $NYIA_LAUNCH_STATUS_FILE"
    fi
}

# _nyia_launch_reserve_given <dir|""> — a caller-given id asked for an audit: no audit = no launch.
_nyia_launch_reserve_given() {
    local rc=0
    NYIA_LAUNCH_ID="$NYIA_LAUNCH_ID_CLI"
    nyia_launch_id_valid "$NYIA_LAUNCH_ID" || { echo "Nyia refuses to start: invalid --launch-id (allowed: A-Z a-z 0-9 . _ -, 1 to 64)" >&2; return 1; }
    if [[ -z "$1" ]]; then rc=2; else _nyia_launch_try_reserve "$1" "$NYIA_LAUNCH_ID" || rc=$?; fi
    case "$rc" in
        0) _nyia_launch_reserved "$1" ;;
        1) echo "Nyia refuses to start: launch id in use: $NYIA_LAUNCH_ID" >&2; return 1 ;;
        *) echo "Nyia refuses to start: the launch audit for --launch-id $NYIA_LAUNCH_ID cannot be written" >&2; return 1 ;;
    esac
}

# _nyia_launch_reserve_generated <dir|""> — a collision is retried (3 ids, then refuse); an unwritable
# dir is one warning and a launch with no audit file (the end step then writes nothing).
_nyia_launch_reserve_generated() {
    local i rc=2
    for i in 1 2 3; do
        NYIA_LAUNCH_ID="$(_nyia_launch_new_id)" || { rc=2; break; }
        [[ -n "$1" ]] || { rc=2; break; }
        rc=0; _nyia_launch_try_reserve "$1" "$NYIA_LAUNCH_ID" || rc=$?
        (( rc == 0 )) && { _nyia_launch_reserved "$1"; return 0; }
        (( rc == 1 )) || break
    done
    if (( rc == 1 )); then echo "Nyia refuses to start: 3 generated launch ids were all in use" >&2; return 1; fi
    echo "Nyia Keeper: warning: no launch audit file for this launch (the audit directory is not writable)" >&2
    [[ -z "$NYIA_LAUNCH_ID" ]] || echo "Nyia launch id: $NYIA_LAUNCH_ID" >&2
    return 0
}

# nyia_launch_reserve <project> [avoid_dir]... — before the container starts. 0 = go on, 1 = refuse.
# A caller-given id comes from --launch-id (NYIA_LAUNCH_ID_CLI, set by the parser, never exported).
nyia_launch_reserve() {
    local dir=""
    NYIA_LAUNCH_ID=""; NYIA_LAUNCH_STATUS_FILE=""; NYIA_LAUNCH_STARTED="$(date +%s)"
    dir="$(_nyia_launch_status_dir "$@")" || dir=""
    if [[ -n "${NYIA_LAUNCH_ID_CLI:-}" ]]; then _nyia_launch_reserve_given "$dir"; return; fi
    _nyia_launch_reserve_generated "$dir"
}

# _nyia_launch_flock <fd> <seconds> — flock(1), else perl on the same fd (macOS has no flock).
_nyia_launch_flock() {
    if type -P flock >/dev/null 2>&1; then flock -w "$2" "$1" 2>/dev/null; return; fi
    type -P perl >/dev/null 2>&1 || return 1
    perl -MFcntl=:flock -e 'open(my $f, ">&=", $ARGV[0]) or exit 1;
        for (0 .. $ARGV[1] * 10) { exit 0 if flock($f, LOCK_EX | LOCK_NB); select(undef, undef, undef, 0.1) } exit 1' "$1" "$2" 2>/dev/null
}

# _nyia_launch_locked <dir> <fn> [arg]... — <fn> holding the dir's lock: the rewrite and the rotation
# of every launch are serialized, so no rotation removes a file another launch is writing.
_nyia_launch_locked() {
    local dir="$1" fd rc=0
    shift
    [[ ! -L "$dir/.lock" ]] || return 1
    # The group, not exec, takes 2>/dev/null: on a bare exec it would silence the shell for good.
    { exec {fd}>>"$dir/.lock"; } 2>/dev/null || return 1
    _nyia_launch_flock "$fd" 10 || { exec {fd}>&-; return 1; }
    "$@" || rc=$?
    exec {fd}>&-
    return "$rc"
}

# _nyia_launch_is_ours <file> — still the exact line this launch reserved (a regular file, no link).
_nyia_launch_is_ours() {
    local first=""
    [[ -f "$1" && ! -L "$1" ]] || return 1
    IFS= read -r first < "$1" || return 1
    [[ "$first" == "state=running launch=$NYIA_LAUNCH_ID started=$NYIA_LAUNCH_STARTED pid=$$" ]]
}

# _nyia_launch_rewrite <result> <repo lines> — temp + rename over the file this launch reserved only.
_nyia_launch_rewrite() {
    local f="$NYIA_LAUNCH_STATUS_FILE" tmp body
    _nyia_launch_is_ours "$f" || return 1
    # Plan 386: an unattended run adds ONE line (contract section 7) between the first line and the repo lines.
    # The first line and the repo lines stay byte for byte as they were.
    body="state=done launch=$NYIA_LAUNCH_ID started=$NYIA_LAUNCH_STARTED finished=$(date +%s) result=$1"$'\n'"${NYIA_RUN_STATUS_LINE:+$NYIA_RUN_STATUS_LINE$'\n'}$2"
    # Plan 492: the result record of an unattended run, written BEFORE the status file turns done (a driver that sees done finds it), under the same lock.
    if declare -f nyia_run_write_result >/dev/null 2>&1; then
        nyia_run_write_result || echo "Nyia Keeper: warning: could not write the result record ${f%.status}.result (missing = not checked)" >&2
    fi
    tmp="$(_nyia_launch_tmp "${f%/*}" "$body")" || return 1
    mv -f "$tmp" "$f" 2>/dev/null || { rm -f "$tmp"; return 1; }
    _nyia_launch_rotate "${f%/*}"
}

# _nyia_launch_done_list <dir> — "<finished> <id>" for each well-formed done file named <id>.status.
_nyia_launch_done_list() {
    local -x LC_ALL=C
    local f line re='^state=done launch=([A-Za-z0-9._-]{1,64}) started=[0-9]+ finished=([0-9]+) '
    for f in "$1"/*.status "$1"/.*.status; do
        [[ -f "$f" && ! -L "$f" ]] || continue
        IFS= read -r line < "$f" || continue
        [[ "$line" =~ $re && "${f##*/}" == "${BASH_REMATCH[1]}.status" ]] || continue
        printf '%s %s\n' "${BASH_REMATCH[2]}" "${BASH_REMATCH[1]}"
    done
}

# _nyia_launch_rotate <dir> — keep the newest NYIA_LAUNCH_KEEP_DONE done files (finished=, then the id in
# C byte order); a running file is never listed, so never removed. Runs under the lock.
_nyia_launch_rotate() {
    local -x LC_ALL=C
    local id
    _nyia_launch_done_list "$1" | sort -k1,1nr -k2,2r | tail -n +"$(( NYIA_LAUNCH_KEEP_DONE + 1 ))" \
        | while read -r _ id; do rm -f -- "$1/$id.status" "$1/$id.result"; done
    _nyia_launch_rotate_orphans "$1"
}

# _nyia_launch_rotate_orphans <dir> — remove a <launch id>.result that has no <launch id>.status (exact name shape only).
_nyia_launch_rotate_orphans() {
    local -x LC_ALL=C
    local f id
    for f in "$1"/*.result "$1"/.*.result; do
        [[ -f "$f" || -L "$f" ]] || continue
        id="${f##*/}"; id="${id%.result}"
        [[ "$id" =~ ^[A-Za-z0-9._-]{1,64}$ && "$id" != . && "$id" != .. ]] || continue
        [[ -e "$1/$id.status" || -L "$1/$id.status" ]] || rm -f -- "$f"
    done
}

# nyia_launch_status_finish <result> <repo lines> — the end of the launch. Nothing reserved: nothing
# written. A failure is one warning: the launch exit code never depends on the audit.
nyia_launch_status_finish() {
    [[ -n "$NYIA_LAUNCH_STATUS_FILE" ]] || return 0
    _nyia_launch_locked "${NYIA_LAUNCH_STATUS_FILE%/*}" _nyia_launch_rewrite "$1" "$2" \
        || echo "Nyia Keeper: warning: could not write the launch audit $NYIA_LAUNCH_STATUS_FILE (it stays state=running: not checked)" >&2
    return 0
}

# === R4: THE HOOK NYIA USED TO INSTALL ===

# sha256 of every pre-commit the image ever shipped: only an exact copy is Nyia's to delete.
NYIA_LEGACY_HOOK_SHA256=(2d2a57929ad1ba85507e3ec2f40835a73935d47ef76fdd08aa741ce978fb38d3)

# The exact block the old entrypoint appended to an existing hook.
_nyia_legacy_hook_block() {
    cat <<'BLOCK'

# Nyia Keeper exclusion placeholder guard (Plan 175) — appended at container startup
if [[ -f "/usr/local/share/nyia/git-hooks/pre-commit" ]]; then
    bash "/usr/local/share/nyia/git-hooks/pre-commit" || exit $?
fi
BLOCK
}

# _nyia_legacy_is_copy <common> — 0 when hooks/pre-commit is byte for byte a shipped copy.
_nyia_legacy_is_copy() {
    local sum known
    sum="$(_nyia_ges_hash_file "$1" hooks/pre-commit)"
    for known in "${NYIA_LEGACY_HOOK_SHA256[@]}"; do
        [[ "$sum" == "$known" ]] && return 0
    done
    return 1
}

# _nyia_legacy_copy_over <temp> — in place, in the pinned cwd. A seam for the tests.
_nyia_legacy_copy_over() { cat -- "$1" > ./pre-commit; }

# _nyia_legacy_rewrite <bytes> — pre-commit becomes <bytes>; the cwd is the pinned hooks dir. WHY a temp
# first, on the same disk: `>` truncates before it writes, so on a full disk the hook was lost. With
# the temp written, a failed write stops here and the hook is untouched. If the copy still fails, the
# rename needs no data blocks and the hook survives with a new inode.
_nyia_legacy_rewrite() {
    local tmp was_x=""
    [[ ! -x pre-commit ]] || was_x=1
    tmp="$(mktemp ./.nyia-strip.XXXXXX)" || return 1
    if ! ( printf '%s' "$1" > "$tmp" ) || [[ "$(wc -c < "$tmp")" -ne "${#1}" ]]; then
        rm -f -- "$tmp"
        return 1
    fi
    if _nyia_legacy_copy_over "$tmp" && cmp -s -- "$tmp" ./pre-commit; then
        rm -f -- "$tmp"
        return 0
    fi
    [[ -z "$was_x" ]] || chmod +x -- "$tmp"
    nyia_rename_nofollow "$tmp" ./pre-commit
}

# _nyia_legacy_strip_block <common> — remove the appended block, in place: the file keeps its inode
# and mode. WHY exact text: an edited block is no longer known to be ours, so the audit reports it.
# WHY the byte count: bash drops NUL, so a binary hook must not be rewritten from a variable.
_nyia_legacy_strip_block() {
    local -x LC_ALL=C
    local body block new phys dir="$1/hooks"
    body="$(nyia_safe_read_under "$1" hooks/pre-commit; printf x)"; body="${body%x}"
    block="$(_nyia_legacy_hook_block; printf x)"; block="${block%x}"
    [[ "$body" == *"$block"* && "${#body}" == "$(wc -c < "$dir/pre-commit")" ]] || return 0
    # WHY every copy: the old entrypoint appended one per launch (285 seen on a real hook).
    new="${body//"$block"/}"
    phys="$(nyia_physical_path "$dir")" || return 0
    ( nyia_pinned_cd "$dir" "$phys" && [[ ! -L pre-commit ]] && _nyia_legacy_rewrite "$new" ) 2>/dev/null \
        && echo "Nyia Keeper: removed its old placeholder guard from $dir/pre-commit; your hook is unchanged." >&2
    return 0
}

# nyia_git_legacy_hook_cleanup <common> — R4: the guard moved to the image, so what the old
# entrypoint left in .git/hooks is removed once. Any other pre-commit stays, and the audit shows it.
# Never fails a launch: a hook left in place is only reported.
nyia_git_legacy_hook_cleanup() {
    local f="$1/hooks/pre-commit"
    [[ -f "$f" && ! -L "$f" && ! -L "$1/hooks" ]] || return 0
    _nyia_single_link "$f" || return 0
    if _nyia_legacy_is_copy "$1"; then
        rm -f -- "$f" && echo "Nyia Keeper: removed its old placeholder hook from $f." >&2
        return 0
    fi
    _nyia_legacy_strip_block "$1"
}

# === R4, R4a, R4e, R4f: .git READ-ONLY IN THE BOX ===
# WHY binds: detection is too late, an editor polling `git status` on the host can run a planted
# setting during the session. A read-only bind removes the writer.

# _nyia_gb_refuse <message> — the launch stops; empty VOLUME_ARGS, as the other mount refusals do.
_nyia_gb_refuse() {
    VOLUME_ARGS=()
    echo "Nyia Keeper: refusing to launch: $1" >&2
    return 1
}

# _nyia_gb_hooks_single_link <gitdir> — R4f for each hook: a second name for a hook's inode is
# writable through the rw .git. A linked hook is left to the audit: it can point at a project file.
_nyia_gb_hooks_single_link() {
    local h
    for h in "$1"/hooks/* "$1"/hooks/.[!.]*; do
        [[ -f "$h" && ! -L "$h" ]] || continue
        _nyia_single_link "$h" || { _nyia_gb_refuse "$h has a second hard link, a name that a container can write through. Check it, then remove the other name (find '$1' -samefile '$h')."; return 1; }
    done
}

# _nyia_gb_swap_placeholder — Plan 425 R2, in a subshell whose cwd is the pinned .git: commondir
# `.` + newline becomes `./` + newline. WHY a temp + rename, never a write in place: a name that
# is not ours (a hard link) keeps its bytes, and a failed write leaves the old file whole. WHY
# re-check here: the checks before the cd ran on a path a container can swap. Two launches racing
# rename the same bytes: the result is the same. The traps remove the temp on failure or a signal.
# WHY an exclusive create (noclobber = O_CREAT|O_EXCL) under umask 022, a no-follow write, no chmod: the temp lives
# in a .git a running box can write; a link it plants at the temp name would make a plain `>` or
# chmod act on the link's target (code review MF-1). O_EXCL refuses an existing name, link or not.
_nyia_gb_swap_placeholder() {
    local tmp="" name
    trap '[[ -z "$tmp" ]] || rm -f -- "$tmp"' EXIT
    trap 'exit 1' INT TERM HUP XFSZ
    [[ -f commondir && ! -L commondir ]] && _nyia_single_link commondir || exit 0
    cmp -s -- <(printf '.\n') <(nyia_safe_read_file ./commondir) || exit 0
    name="$(_nyia_gb_tmp_name)" || exit 1
    ( set -C; umask 022; : > "./$name" ) 2>/dev/null || exit 1   # exclusive create: the name is ours
    tmp="./$name"                                                  # so the trap may unlink it
    printf './\n' | nyia_safe_write_file "$tmp" 2>/dev/null || exit 1   # no-follow if swapped meanwhile
    [[ -f "$tmp" && ! -L "$tmp" ]] && cmp -s -- <(printf './\n') "$tmp" || exit 1
    nyia_rename_nofollow "$tmp" ./commondir || exit 1
    tmp=""
}

# _nyia_gb_tmp_name — a fresh temp name for the swap (a seam: tests plant a link at a known name).
_nyia_gb_tmp_name() {
    printf '.nyia-commondir.%s.%s%s' "$BASHPID" "$RANDOM" "$RANDOM"   # BASHPID: distinct per subshell
}

# _nyia_gb_migrate_placeholder <gitdir> — R2: only the exact bytes Nyia beta.17 wrote, in a
# regular single-link file. Never fails a launch: `.` is still safe for git, only nix breaks on it.
_nyia_gb_migrate_placeholder() {
    local g="$1" phys
    [[ -f "$g/commondir" && ! -L "$g/commondir" ]] || return 0
    phys="$(nyia_physical_path "$g")" || return 0
    ( nyia_pinned_cd "$g" "$phys" && _nyia_gb_swap_placeholder ) 2>/dev/null && return 0
    echo "Nyia Keeper: could not replace $g/commondir ('.', written by an older Nyia) with './'. Git still works; nix (libgit2) cannot open this repository until the file holds './'. Check that $g is writable, then launch again." >&2
    return 0
}

# _nyia_gb_prepare <gitdir> — what the binds need, before the box starts: Docker must find each
# source, and a commondir absent at launch could be planted in a running session (R4e, MEASURED).
_nyia_gb_prepare() {
    local g="$1" f
    [[ -d "$g" && ! -L "$g" ]] || { _nyia_gb_refuse "$g is not a real directory."; return 1; }
    nyia_safe_mkdir_under "$g" hooks 2>/dev/null || { _nyia_gb_refuse "cannot create $g/hooks safely. Make $g writable and a real directory."; return 1; }
    [[ -e "$g/config" || -L "$g/config" ]] || : | nyia_safe_write_under "$g" config 2>/dev/null
    [[ -e "$g/commondir" || -L "$g/commondir" ]] || printf './\n' | nyia_safe_write_under "$g" commondir 2>/dev/null
    _nyia_gb_migrate_placeholder "$g"
    for f in config commondir; do
        [[ -f "$g/$f" ]] || { _nyia_gb_refuse "cannot create $g/$f safely. Make $g writable."; return 1; }
        _control_file_guard "$g/$f" "$g" || { VOLUME_ARGS=(); return 1; }
    done
    _nyia_gb_hooks_single_link "$g"
}

# _nyia_gb_mountable <host path> <dest> — no comma in either. WHY: a comma starts a new field of --mount and
# Docker keeps the last value of a repeated field, so a path named in a worktree's .git file (a session can
# write it) could mount any folder of the host (MEASURED). Such a path never mounted as meant.
_nyia_gb_mountable() {
    [[ "$1$2" != *,* ]] || { _nyia_gb_refuse "$(nyia_show_config_text "$1") has a comma in its path, which Docker reads as another mount option. Rename the folder. If you do not know this path, check the .git files of your worktrees."; return 1; }
}

# _nyia_gb_ro_binds <gitdir> <dest> — --mount, not -v: it fails when a source is missing instead of
# creating it. Mount points cannot be renamed or replaced from inside (373 N11).
_nyia_gb_ro_binds() {
    local n
    for n in config hooks commondir; do
        _volume_args_drop_destination "$2/$n"
        VOLUME_ARGS+=(--mount "type=bind,source=$1/$n,destination=$2/$n,readonly")
    done
}

# _nyia_gb_bind_dir <gitdir> <dest> — .git bound onto itself, so it cannot be renamed away.
_nyia_gb_bind_dir() {
    _nyia_gb_mountable "$1" "$2" || return 1
    _nyia_gb_prepare "$1" || return 1
    _volume_args_drop_destination "$2"
    VOLUME_ARGS+=(--mount "type=bind,source=$1,destination=$2")
    _nyia_gb_ro_binds "$1" "$2"
}

# _nyia_gb_rw_alias <host dir> — sets REPLY to its path in the box through rw mount <index in $2>.
# 1 when the dir is not under that mount. rw_p/rw_d come from nyia_git_protect_mounts.
_nyia_gb_rw_alias() {
    if [[ "$1" == "${rw_p[$2]}" ]]; then
        REPLY="${rw_d[$2]}"
    elif [[ "$1" == "${rw_p[$2]}/"* ]]; then
        REPLY="${rw_d[$2]}/${1#"${rw_p[$2]}"/}"
    else
        return 1
    fi
}

# _nyia_gb_hidden <dest> — a stub already hides it: a read-only stub cannot hold mount points.
_nyia_gb_hidden() {
    declare -f _volume_dest_hidden >/dev/null 2>&1 && _volume_dest_hidden "$1"
}

# === Plan 519: .herdr READ-ONLY IN THE BOX ===
# WHY: the Herdr app offers the extensions of .herdr/mods in a repository's main checkout. After one click
# they run on the host with the user's rights, so a session must not be able to write them.

# _nyia_gb_herdr_wanted <repo> — R4: the project has .herdr, or the app's folder is on this host. When the
# rule cannot be loaded the answer is yes: protecting costs an empty folder, not protecting costs the host.
_nyia_gb_herdr_wanted() {
    [[ -e "$1/.herdr" || -L "$1/.herdr" ]] && return 0
    declare -f nyia_herdr_app_dir >/dev/null 2>&1 \
        || source "$(dirname "${BASH_SOURCE[0]}")/herdr-compat.sh" 2>/dev/null || true
    declare -f nyia_herdr_app_dir >/dev/null 2>&1 || return 0
    [[ -d "$(nyia_herdr_app_dir)" ]]
}

# _nyia_gb_herdr_prepare <repo> — R5, R6: a real .herdr folder, and below .herdr/mods no link and no file
# with a second name: through either, a session could change bytes that the app reads.
_nyia_gb_herdr_prepare() {
    local h="$1/.herdr" m="$1/.herdr/mods" bad sh sr
    sh="$(nyia_show_config_text "$h")"; sr="$(nyia_show_config_text "$1")"   # a path may come from a .git file
    [[ -e "$h" || -L "$h" ]] || nyia_safe_mkdir_under "$1" .herdr 2>/dev/null || true
    [[ -d "$h" && ! -L "$h" ]] || { _nyia_gb_refuse "$sh is not a real directory, or cannot be created. The Herdr app runs extensions from it on this computer. Remove the link or file at that name, or make $sr writable."; return 1; }
    [[ -e "$m" || -L "$m" ]] || return 0
    [[ -d "$m" && ! -L "$m" ]] || { _nyia_gb_refuse "$sh/mods is a link or not a directory. Check it, then remove it."; return 1; }
    bad="$(find "$m" \( -type l -o -type f -links +1 \) -print 2>/dev/null)" \
        || { _nyia_gb_refuse "$sh/mods cannot be read completely. Fix its permissions, or remove it."; return 1; }
    [[ -z "$bad" ]] || { _nyia_gb_refuse "$(nyia_show_config_text "${bad%%$'\n'*}") is a link or has a second hard link, a name that a session can write through. Check it, then replace it with a plain file or remove it."; return 1; }
}

# _nyia_gb_herdr_protect <repo> <physical> — R3, R8: .herdr bound read-only onto itself at every view
# through an rw mount. A bind, not a placeholder: a committed .herdr stays readable.
_nyia_gb_herdr_protect() {
    local i dest prepared=""
    _nyia_gb_herdr_wanted "$1" || return 0
    for i in "${!rw_p[@]}"; do
        _nyia_gb_rw_alias "$2" "$i" || continue
        dest="$REPLY/.herdr"
        _nyia_gb_hidden "$dest" && continue
        _nyia_gb_mountable "$1" "$dest" || return 1
        [[ -n "$prepared" ]] || _nyia_gb_herdr_prepare "$1" || return 1
        prepared=1
        _volume_args_drop_destination "$dest"
        VOLUME_ARGS+=(--mount "type=bind,source=$1/.herdr,destination=$dest,readonly")
    done
}

# _nyia_gb_worktree_common <repo> — a verified worktree: its common .git gets the same binds at
# each place a mount shows it. Outside every mount the box cannot reach it, so nothing to bind.
_nyia_gb_worktree_common() {
    local i common dest
    nyia_host_git_inspect "$1" >/dev/null 2>&1
    common="${NYIA_HG_COMMON:-}"
    [[ -n "$common" && "${NYIA_HG_KIND:-}" != skip && "$common" != "$1/.git" ]] || return 0
    common="$(nyia_physical_path "$common")" || return 0
    # Plan 519 R7: the Herdr app reads the main checkout, also from a linked worktree.
    [[ "$common" != */.git ]] || _nyia_gb_herdr_protect "${common%/.git}" "${common%/.git}" || return 1
    for i in "${!rw_p[@]}"; do
        _nyia_gb_rw_alias "$common" "$i" || continue
        dest="$REPLY"
        _nyia_gb_hidden "$dest" && continue
        _nyia_gb_bind_dir "$common" "$dest" || return 1
    done
}

# _nyia_gb_protect_repo <repo> <physical> — every view of its .git through an rw mount. No .git =
# no bind: Docker must not create one in a project that is not a repo.
_nyia_gb_protect_repo() {
    local h="$1/.git" i dest
    [[ -e "$h" || -L "$h" ]] || return 0
    [[ -d "$h" || -f "$h" ]] && [[ ! -L "$h" ]] || { _nyia_gb_refuse "$h is a link or not a file or directory. Restore the real .git."; return 1; }
    _nyia_gb_herdr_protect "$1" "$2" || return 1
    for i in "${!rw_p[@]}"; do
        _nyia_gb_rw_alias "$2" "$i" || continue
        dest="$REPLY/.git"
        _nyia_gb_hidden "$dest" && continue
        if [[ -d "$h" ]]; then
            _nyia_gb_bind_dir "$h" "$dest" || return 1
        else
            _nyia_gb_mountable "$h" "$dest" || return 1
            _control_file_guard "$h" "$1" || { VOLUME_ARGS=(); return 1; }
            _volume_args_drop_destination "$dest"
            VOLUME_ARGS+=(--mount "type=bind,source=$h,destination=$dest,readonly")
        fi
    done
    [[ ! -f "$h" ]] || _nyia_gb_worktree_common "$1"
}

# _nyia_gb_collect_mounts — from VOLUME_ARGS: dirs[] every mounted dir, rw_p[]/rw_d[] the rw ones.
_nyia_gb_collect_mounts() {
    local i spec src phys
    for (( i = 0; i + 1 < ${#VOLUME_ARGS[@]}; i++ )); do
        [[ "${VOLUME_ARGS[i]}" == "-v" ]] || continue
        spec="${VOLUME_ARGS[i+1]}"; src="${spec%%:*}"
        [[ -d "$src" && ! -L "$src" ]] || continue
        phys="$(nyia_physical_path "$src")" || continue
        dirs+=("$src")
        [[ "$spec" == *:rw ]] || continue
        _volume_arg_destination -v "$spec"
        rw_p+=("$phys"); rw_d+=("$REPLY")
    done
}

# nyia_git_protect_mounts — R4: run once every project mount is known, on all launch paths, because
# a repo inside another mount (a member in the root) is reachable at both places. 1 = no launch.
nyia_git_protect_mounts() {
    local -a dirs=() rw_p=() rw_d=()
    local d phys
    _nyia_gb_collect_mounts
    for d in ${dirs[@]+"${dirs[@]}"}; do
        phys="$(nyia_physical_path "$d")" || continue
        _nyia_gb_protect_repo "$d" "$phys" || return 1
    done
}

# nyia_git_bind_shallow <spec> — R4a, cutoff mode: <source>:<dest>:rw replaces every bind on <dest>,
# and all its sources lie in the shallow. The host writes hooks/ and commondir there.
nyia_git_bind_shallow() {
    local src="${1%%:*}" dest
    _volume_arg_destination -v "$1"; dest="$REPLY"
    _volume_args_drop_under "$dest"
    _volume_args_drop_destination "$dest"
    _nyia_gb_prepare "$src" || return 1
    VOLUME_ARGS+=(-v "$1")
    _nyia_gb_ro_binds "$src" "$dest"
}
