#!/usr/bin/env bash
# lib/plan-commands.sh — Plan 331b: the `nyia plans` command group + launch-time migration offer.
#
# Split of concerns:
#   - detect_plan_layout / mark_migration_asked  — PURE, unit-tested.
#   - plans_migrate                                                       — command entry (thin glue
#     over detect_plan_layout + execute_migration from plan-migration.sh).
# The launch path never migrates; the actual migration runs ONLY via
# the explicit `nyia plans migrate` command, so a concurrent auto-launch can never trigger a migration.

_pc_dir="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
[[ -n "${NYIA_PLAN_STATUSES:-}" ]]           || source "$_pc_dir/plan-resolution.sh"
[[ "$(type -t execute_migration)" == function ]] || source "$_pc_dir/plan-migration.sh"

NYIA_LAYOUT_MARKER=".layout-v2"      # written by execute_migration when zero legacy remnants remain
NYIA_MIGRATE_ASKED=".migrate-asked"  # durable nag-guard: we offered once, don't re-nag every launch

# detect_plan_layout <plans_dir> — print exactly one of: empty | new | legacy | mixed.
#   The marker wins (migration is "done" once .layout-v2 exists — the plan's launch rule).
#   Otherwise: flat NNN-*.md bodies + new-shape dirs → mixed; only flat → legacy; only dirs → new; neither → empty.
detect_plan_layout() {
    local dir="${1:-$NYIA_PLANS_DIR}" f d flat=0 dirs=0
    [[ -f "$dir/$NYIA_LAYOUT_MARKER" ]] && { printf 'new\n'; return 0; }
    for f in "$dir"/[0-9]*-*.md; do
        [[ -f "$f" ]] || continue
        case "$(basename "$f")" in plan-review-*|pair-review-*|code-review-*) continue ;; esac
        flat=1; break
    done
    for d in "$dir"/[0-9]*-*/; do
        [[ -d "$d" && -f "${d}plan.md" ]] && { dirs=1; break; }
    done
    if   [[ $flat -eq 1 && $dirs -eq 1 ]]; then printf 'mixed\n'
    elif [[ $flat -eq 1 ]];               then printf 'legacy\n'
    elif [[ $dirs -eq 1 ]];               then printf 'new\n'
    else                                       printf 'empty\n'
    fi
    return 0
}

# mark_migration_asked <plans_dir> — set the durable nag-guard (best-effort; a read-only dir must not fail launch).
mark_migration_asked() {
    local dir="${1:-$NYIA_PLANS_DIR}"
    : > "$dir/$NYIA_MIGRATE_ASKED" 2>/dev/null || true
}

# Plan 357: this lib's own folder, absolute, fixed ONCE when the file loads. Never recomputed at call
# time and never relative: a later cd into a project (or a CDPATH it controls) must not make the
# handler below source a footprint-policy.sh that belongs to the project.
_NYIA_PC_LIB_DIR="$(CDPATH='' cd -- "$(dirname -- "${BASH_SOURCE[0]}")" && pwd -P)" || _NYIA_PC_LIB_DIR=""

# _pc_ensure_ignore_rules <project> <rel-file>... — put Nyia's git ignore rules in force before the
# caller writes those files (Plan 357). Always returns 0 (warn and write). When the library cannot be
# loaded, ONE warning line says the rules were not checked, even outside git, and git is never called.
_pc_ensure_ignore_rules() {
    if ! declare -F nyia_ensure_ignore_rules >/dev/null 2>&1 \
       && [[ -n "$_NYIA_PC_LIB_DIR" && "$_NYIA_PC_LIB_DIR" == /* ]]; then
        # shellcheck source=lib/footprint-policy.sh
        source "$_NYIA_PC_LIB_DIR/footprint-policy.sh" >/dev/null 2>&1 || true
    fi
    if declare -F nyia_ensure_ignore_rules >/dev/null 2>&1; then
        nyia_ensure_ignore_rules "$@"
    else
        printf 'Nyia Keeper: git ignore rules not checked (library not loaded) for: %s\n' "${*:2}" >&2
    fi
    return 0
}

# _pc_ensure_migrate_rules <plans_dir> — Plan 357: ONE call before the first write, for both files the
#   migration leaves beside the plans: the backup archive, then the .migrate-asked marker.
_pc_ensure_migrate_rules() {
    local project
    case "${1%/}" in
        */.nyiakeeper/plans) project="${1%/.nyiakeeper/plans}" ;;
        .nyiakeeper/plans)   project="." ;;
        *) return 0 ;;
    esac
    [[ -n "$project" ]] || return 0
    _pc_ensure_ignore_rules "$project" \
        ".nyiakeeper/.plan-archive/plans-premigration-${NYIA_MIGRATION_ID:-$(date +%Y%m%d-%H%M%S)}.tgz" \
        ".nyiakeeper/plans/$NYIA_MIGRATE_ASKED"
}

# plans_migrate <plans_dir> [--dry-run|--yes] — the `nyia plans migrate` command entry.
#   (no flag) interactive confirm; --dry-run prints the plan and changes nothing; --yes runs unattended.
plans_migrate() {
    local dir="${1:-$NYIA_PLANS_DIR}"; shift 2>/dev/null || true
    local mode="confirm"
    case "${1:-}" in
        --dry-run) mode="dry" ;;
        --yes|-y)  mode="yes" ;;
        "")        ;;
        *) printf 'unknown option: %s (use --dry-run or --yes)\n' "$1" >&2; return 2 ;;
    esac
    local layout; layout="$(detect_plan_layout "$dir")"
    case "$layout" in
        empty) printf 'No plans to migrate.\n'; return 0 ;;
        new)
            # Plan 336 (R5): `new` is what the detector says once every BODY is in a dir — it does NOT mean the
            # migration finalized (a partial run writes no marker, and letter-prefixed leftovers are invisible
            # to the detector). ONE rule: nothing to do iff .layout-v2 is present AND the planner has nothing
            # to move; otherwise finalize/route through the very same executor (backup → verify → markers).
            local _plan_lines _moves=0
            _plan_lines="$(plan_migration "$dir")" || { printf 'migration planner failed\n' >&2; return 1; }
            _moves="$(printf '%s\n' "$_plan_lines" | grep -c $'^MOVE\t')" || true   # grep -c exits 1 on zero matches
            if [[ "$mode" != "dry" && -f "$dir/$NYIA_LAYOUT_MARKER" && "$_moves" -eq 0 ]]; then   # --dry-run always shows the plan (orphans too)
                printf 'Plans already use the per-plan layout (.layout-v2 present). Nothing to do.\n'; return 0
            fi
            if [[ ! -f "$dir/$NYIA_LAYOUT_MARKER" ]]; then
                printf 'Per-plan layout found, but the migration was never finalized (.layout-v2 absent — an earlier run stopped early).\n'
            fi
            [[ "$_moves" -gt 0 ]] && printf '%s flat file(s) can still be routed into their plan dirs.\n' "$_moves"
            ;;
    esac
    if [[ "$mode" == "dry" ]]; then
        printf 'Dry run — the following would be migrated (no changes made):\n'
        plan_migration "$dir"
        return 0
    fi
    _pc_ensure_migrate_rules "$dir"
    if [[ "$mode" == "confirm" ]]; then
        if [[ "$layout" == "new" ]]; then
            printf 'Finalize the migration now (route the leftovers, write the layout markers)?\n'
        else
            printf 'Legacy plan layout detected — migrate to the new per-plan directory layout?\n'
        fi
        printf 'A full backup will be made first. [y/N] '
        local reply=""; IFS= read -r reply || reply=""
        mark_migration_asked "$dir"                          # asked once, whatever the answer
        case "$reply" in
            y|Y|yes|YES|Yes) ;;
            *) if [[ "$layout" == "new" ]]; then printf 'Skipped. Nothing changed (markers not written); re-run any time with: nyia plans migrate\n'
               else printf 'Skipped. Plans stay flat; re-offer any time with: nyia plans migrate\n'; fi; return 0 ;;
        esac
    fi
    execute_migration "$dir"
}

# maybe_offer_plan_migration <project_path> [is_tty] — launch GATE for a legacy plan store. Interactive only;
# never crashes the launch (call it in a condition context so set -e is suppressed). It PROMPTS every launch
# while the store is legacy (no nag-guard — migration is required), and STOPS the launch unless the store is
# migrated or the user explicitly insists on starting on the old layout.
#   RETURN: 0 = proceed with the launch ; NYIA_MIGRATION_RELAUNCH (20) = STOP the launch (either the store was
#   migrated → re-run for the new layout, OR the user declined and did NOT confirm "start anyway"). Prints its
#   own messages. Non-TTY / CI → warn + proceed (never block automation); new/empty layout → proceed silently.
NYIA_MIGRATION_RELAUNCH=20
maybe_offer_plan_migration() {
    local project="${1:-$PWD}" tty="${2:-}" launcher="${3:-}" dir layout reply="" confirm=""
    local launch_hint="${launcher:-nyia-<assistant>}"           # concrete when the caller passes it
    dir="$project/.nyiakeeper/plans"
    [[ -d "$dir" ]] || return 0
    if [[ -z "$tty" ]]; then { [[ -t 0 ]] && tty=1; } || tty=0; fi
    layout="$(detect_plan_layout "$dir")"
    case "$layout" in legacy|mixed) ;; *) return 0 ;; esac      # already migrated / empty → proceed
    if [[ "$tty" != "1" ]]; then
        printf 'note: plans are on the OLD flat layout — run `nyia plans migrate` (non-interactive launch, not migrating now).\n' >&2
        return 0                                                # CI / non-TTY → never block automation
    fi
    printf '\n════════════════════════════════════════════════════════════════════\n' >&2
    printf '  Nyia Keeper changed its plan layout (one folder per plan).\n' >&2
    printf '  Your plans are still on the OLD flat layout — the assistant skills\n' >&2
    printf '  expect the new one and will not work correctly until you migrate.\n' >&2
    printf '════════════════════════════════════════════════════════════════════\n' >&2
    printf 'Migrate now? A full backup is made first. [Y/n] ' >&2
    IFS= read -r reply || reply=""
    case "$reply" in
        n|N|no|NO|No)
            printf '\nStarting on the OLD layout is NOT recommended — the skills may misbehave.\n' >&2
            printf 'Start anyway, without migrating? [y/N] ' >&2
            IFS= read -r confirm || confirm=""
            case "$confirm" in
                y|Y|yes|YES|Yes) printf 'Proceeding on the old layout (you were warned).\n' >&2; return 0 ;;
                *)  printf '\nStopped — your plans are untouched. When you are ready:\n' >&2
                    printf '  • Migrate manually:  nyia plans migrate\n' >&2
                    printf '  • Or run %s again and choose Migrate.\n' "$launch_hint" >&2
                    return "$NYIA_MIGRATION_RELAUNCH" ;;
            esac ;;
        *)  # default (Enter) or an explicit yes → migrate, then CONTINUE the launch on the new layout. The
            # assistant prompt is composed in run_assistant AFTER this gate, so it reflects the migrated layout
            # — no restart needed. Only a PARTIAL/failed migration stops (so the user resolves before starting).
            local _erc=0
            execute_migration "$dir" >&2 || _erc=$?
            if [[ "$_erc" -eq 0 ]]; then
                if [[ -f "$dir/migration-notes.md" ]]; then   # Plan 336 (M6): orphans/fallback routes are not "complete, all moved"
                    printf '\nMigration complete — see %s for what was routed by fallback or left flat — starting %s on the new layout.\n' "$dir/migration-notes.md" "$launch_hint" >&2
                else
                    printf '\nMigration complete — starting %s on the new layout.\n' "$launch_hint" >&2
                fi
                return 0
            fi
            printf '\nMigration did not fully complete (some files were left flat; a full backup was made).\n' >&2
            printf 'Resolve, then re-run: nyia plans migrate\n' >&2
            return "$NYIA_MIGRATION_RELAUNCH" ;;
    esac
}

# handle_plans_command <subcommand> [args…] — the `nyia plans` dispatcher. Defined HERE (a shipped lib) so
# BOTH the source bin/nyia and the generated runtime dispatcher source this lib and call it (mirrors
# handle_profile_command in profile-commands.sh) — avoiding the source/runtime parity gap. Operates on the
# current project's plan store; decisions lazy-sources the sibling plan-decisions.sh.
handle_plans_command() {
    local project="${PROJECT_PATH:-$(pwd)}"
    local plans_dir="$project/.nyiakeeper/plans"
    local subcommand="${1:-help}"; shift 2>/dev/null || true
    case "$subcommand" in
        migrate) plans_migrate "$plans_dir" "$@" ;;
        status)
            local _lay; _lay="$(detect_plan_layout "$plans_dir")"
            printf 'Plan layout: %s\n  (%s)\n' "$_lay" "$plans_dir"
            # Plan 336 (R5): the launch never nags on `new`, so this is the user's only signal that a
            # migration stopped early (no .layout-v2) — say so, and point at the finalize command.
            if [[ "$_lay" == "new" && ! -f "$plans_dir/$NYIA_LAYOUT_MARKER" ]]; then
                printf '  not finalized — .layout-v2 absent (an earlier migration stopped early); run `nyia plans migrate` to finish.\n'
            fi
            if [[ -f "$plans_dir/migration-notes.md" ]]; then   # `if`, not `&&`: a bare && as the arm's last command would return 1
                printf '  notes: %s (reviews routed by fallback / left flat)\n' "$plans_dir/migration-notes.md"
            fi
            # Plan 337: name the directories the migrator/inventory ignore (nested trees, empty numbered dirs, links)
            if [[ "$(type -t list_non_plan_dirs)" == function ]]; then
                local _nd _ndc=0
                while IFS= read -r _nd; do [[ -n "$_nd" ]] || continue; [[ $_ndc -eq 0 ]] && printf '  untouched (not a plan directory):\n'; printf '    - %s/\n' "$(nyia_show_config_text "$_nd")"; _ndc=$(( _ndc + 1 )); done < <(list_non_plan_dirs "$plans_dir")
            fi
            # Detector (331b fold): on an already-migrated store, flag plans missing an explicit Status field
            # so the user knows to run status-backfill (migrating projects get it auto during `migrate`).
            if [[ "$_lay" == "new" ]]; then
                [[ "$(type -t _plan_has_explicit_status)" == function ]] || source "$_pc_dir/plan-inventory.sh" 2>/dev/null || true
                if [[ "$(type -t _plan_has_explicit_status)" == function ]]; then
                    local _un=0 _p
                    for _p in "$plans_dir"/[0-9]*-*/plan.md; do   # new-shape bodies only (satellites live in reviews/)
                        [[ -f "$_p" ]] || continue
                        _plan_has_explicit_status "$_p" 2>/dev/null || _un=$(( _un + 1 ))
                    done
                    if [[ "$_un" -gt 0 ]]; then   # `if`, not `&&` (336): as the arm's last command a false && returned 1 → `nyia plans status` exit 1
                        printf '\n%s plan(s) lack an explicit Status: field — run `nyia plans status-backfill` to add one.\n' "$_un"
                    fi
                fi
            fi ;;
        decisions)
            [[ "$(type -t show_decisions)" == function ]] || source "$_pc_dir/plan-decisions.sh" \
                || { printf 'decisions library not found\n' >&2; return 1; }
            NYIA_PLANS_DIR="$plans_dir" show_decisions "$@" ;;
        decision)
            # Plan 337: the host has no WRITE surface for decisions any more. The contract is the file format
            # (docs/PLAN_FILE_CONTRACT.md) — skills append entries inside the container, humans use an editor.
            printf 'removed: `nyia plans decision add` — append an entry to <plan-dir>/decisions.md instead (format: docs/PLAN_FILE_CONTRACT.md)\n' >&2
            return 2 ;;
        status-backfill)
            [[ "$(type -t plans_status_backfill)" == function ]] || source "$_pc_dir/plan-inventory.sh" \
                || { printf 'inventory library not found\n' >&2; return 1; }
            NYIA_PLANS_DIR="$plans_dir" plans_status_backfill "$plans_dir" "$@" ;;
        todo)   # alias for the top-level `nyia todo` (the generated inventory) — discoverable under `plans`
            [[ "$(type -t handle_todo_command)" == function ]] || source "$_pc_dir/plan-inventory.sh" \
                || { printf 'inventory library not found\n' >&2; return 1; }
            handle_todo_command "$@" ;;
        help|--help|-h)
            printf 'Usage: nyia plans <command>\n\n'
            printf '  migrate [--dry-run|--yes]         Migrate flat plans/NNN-*.md to per-plan dirs, or finish a\n'
            printf '                                    migration that stopped early (full backup first)\n'
            printf '  status                            Show the plan layout (empty|new|legacy|mixed) and whether\n'
            printf '                                    the migration is finished\n'
            printf '  todo [--write]                    The generated plan inventory (alias of `nyia todo`)\n'
            printf '  status-backfill [--yes]           Write a Status: line into plans without one (dry run by default)\n'
            printf '  decisions [N] [--by X] [--since]  Show recorded decisions for plan N (or all plans)\n'
            ;;
        *) printf 'Unknown plans command: %s (see nyia plans --help)\n' "$subcommand" >&2; return 2 ;;
    esac
}

# refresh_todo_inventory_quiet <project_path> [--hint] — Plan 337: the HOST regenerates .nyiakeeper/todo.md
#   at launch (right after the migration gate) and after the container exits. `nyia` never runs inside the
#   container, so this is the only writer of the inventory besides `nyia todo --write`.
#   Best-effort by contract: ALWAYS returns 0, prints at most one line, never prompts.
#     - legacy/mixed store → nothing (that is the migration gate's business);  empty store → nothing;
#     - a hand-written (non-GENERATED) todo.md is never overwritten (write_todo_inventory's guard, rc 4) —
#       with --hint (launch only) one stderr line says so; after-exit calls stay silent.
#   Gated on the LAYOUT, not on .migration-verified: a project that started on the per-plan layout never
#   gets the marker and is exactly the store this must serve.
refresh_todo_inventory_quiet() {
    local project="${1:-$PWD}" hint="${2:-}" plans out tasks layout rc=0
    plans="$project/.nyiakeeper/plans"
    [[ -d "$plans" ]] || return 0
    # 337 security review: never follow a symlinked .nyiakeeper / plans / todo.md out of the project
    [[ -L "$project/.nyiakeeper" || -L "$plans" || -L "$project/.nyiakeeper/todo.md" ]] && return 0
    layout="$(detect_plan_layout "$plans" 2>/dev/null)" || return 0
    case "$layout" in legacy|mixed|empty) return 0 ;; esac
    [[ "$(type -t write_todo_inventory)" == function ]] || source "$_pc_dir/plan-inventory.sh" 2>/dev/null || return 0
    out="$project/.nyiakeeper/todo.md"; tasks="$project/.nyiakeeper/tasks.md"
    # Plan 469: stderr is kept apart so the one "Skipped project file" line (a refused tasks.md) is shown;
    # every other message stays silent, as before.
    local err
    err="$(NYIA_PLANS_DIR="$plans" write_todo_inventory "$plans" "$out" "$tasks" 2>&1 >/dev/null)" || rc=$?
    [[ "$err" != *"Skipped project file"* ]] || printf '%s\n' "$err" | grep -F "Skipped project file" >&2 || true
    if [[ "$rc" -eq 4 && "$hint" == "--hint" ]]; then
        printf 'note: .nyiakeeper/todo.md is hand-written — not regenerated (archive it, or NYIA_TODO_FORCE=1 nyia todo --write)\n' >&2
    fi
    return 0
}
