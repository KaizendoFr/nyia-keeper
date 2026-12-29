#!/usr/bin/env bash
# SPDX-License-Identifier: AGPL-3.0-or-later OR Proprietary
# Copyright (c) 2024 Nyia Keeper Contributors

# Nyia Keeper Runtime Installer
# Real installer that copies all files and bootstraps the system
# This file is included inside the runtime tarball

set -e

# --- WSL1 guard (Plan 291) ---
# WSL1 lacks Docker socket integration → reject BEFORE writing any files, with a steer to
# WSL2. Positive match (real WSL signal + microsoft-not-WSL2 kernel) so custom-kernel WSL2 and
# Hyper-V/Azure native Linux are never false-rejected. Mirrors is_wsl1() in bin/common/shared.sh
# (kept inline so the bootstrapper has no sourcing dependency).
_nyia_is_wsl1() {
    [[ -n "${WSL_DISTRO_NAME:-}" || -e /run/WSL || -e /proc/sys/fs/binfmt_misc/WSLInterop ]] || return 1
    local pv; pv="$(cat /proc/version 2>/dev/null)"
    [[ "$pv" == *[Mm]icrosoft* ]] || return 1
    [[ "$pv" == *microsoft-standard* || "$pv" == *WSL2* ]] && return 1
    return 0
}
if _nyia_is_wsl1; then
    echo "❌ WSL1 is not supported (it lacks Docker socket integration)." >&2
    echo "" >&2
    echo "Install WSL2, then re-run this inside your WSL2 terminal:" >&2
    echo "  1. PowerShell (Admin):  wsl --install         (or: wsl --set-version <distro> 2)" >&2
    echo "  2. Docker Desktop -> Settings -> Resources -> WSL Integration -> enable your distro" >&2
    echo "  3. Reopen your WSL2 (Ubuntu) terminal and re-run this installer" >&2
    echo "" >&2
    echo "See: https://github.com/KaizendoFr/nyia-keeper/blob/main/docs/WSL2_SETUP.md" >&2
    exit 1
fi

# Installation paths
INSTALL_DIR="${HOME}/.local"
BIN_DIR="${INSTALL_DIR}/bin"
LIB_DIR="${INSTALL_DIR}/lib/nyiakeeper"
# Platform-aware config path (must match entry points in bin/nyia-*)
case "$(uname -s)" in
    Darwin*)
        CONFIG_DIR="${XDG_CONFIG_HOME:-$HOME/.config}/nyiakeeper/config"
        ;;
    *)
        CONFIG_DIR="${XDG_CONFIG_HOME:-$HOME/.config}/nyiakeeper/config"
        ;;
esac

echo "🔧 Installing Nyia Keeper runtime distribution..."

# Ubuntu's default umask (0002) makes new folders writable by the group, and an unattended run refuses such a Nyia home.
# Only what this installer creates: a stricter umask stays, an existing folder keeps its mode (Plan 509 R9).
umask "$(printf '%04o' "$(( 8#$(umask) | 8#022 ))")"

# Create all necessary directories
mkdir -p "$BIN_DIR" "$LIB_DIR" "$CONFIG_DIR"

# Copy binaries
if [[ -d bin ]]; then
    # Copy beside the target, then rename: during `nyia update` bash is still reading the old `nyia` by offset, and
    # an overwrite in place made it run pieces of the new file.
    find bin -type f | while IFS= read -r _src; do
        _dst="$BIN_DIR/${_src#bin/}"
        mkdir -p "$(dirname "$_dst")"
        cp "$_src" "$_dst.nyia-install-$$" || { rm -f "$_dst.nyia-install-$$"; exit 1; }
        case "${_src#bin/}" in nyia*) chmod +x "$_dst.nyia-install-$$" ;; esac
        mv -f "$_dst.nyia-install-$$" "$_dst" || { rm -f "$_dst.nyia-install-$$"; exit 1; }
    done
    echo "✅ Installed commands to $BIN_DIR"
else
    echo "❌ Error: bin directory not found"
    exit 1
fi

# Copy libraries
if [[ -d lib ]]; then
    cp -r lib/* "$LIB_DIR/"
    echo "✅ Installed libraries to $LIB_DIR"
else
    echo "❌ Error: lib directory not found"
    exit 1
fi

# Copy system prompts and docker assets (CRITICAL for runtime)
if [[ -d docker ]]; then
    cp -r docker "$INSTALL_DIR/"
    echo "✅ Installed system prompts to $INSTALL_DIR/docker"
else
    echo "⚠️  Warning: docker directory not found, system prompts may not work"
fi

# Copy and initialize configuration files
if [[ -d config ]]; then
    # Plan 419 (VM case H): a hand-made legacy openai-codex.conf becomes codex.conf BEFORE the defaults
    # are generated — the launch-time migration (same function: no-follow, under its lock, silent).
    # While the old file still exists (a migration failed, or the lib is missing), codex.conf is NOT
    # generated: the next launch would keep those defaults and delete the hand-made file.
    _legacy_codex="$CONFIG_DIR/openai-codex.conf"
    if [[ -e "$_legacy_codex" || -L "$_legacy_codex" ]] && [[ -f lib/migration-compat.sh ]]; then
        # shellcheck source=/dev/null
        source lib/migration-compat.sh \
            && migrate_legacy_codex_conf "$CONFIG_DIR" "${XDG_CONFIG_HOME:-$HOME/.config}/nyiakeeper" default || :
    fi
    for conf_example in config/*.conf.example; do
        if [[ -f "$conf_example" ]]; then
            basename_conf=$(basename "$conf_example" .example)
            target_conf="$CONFIG_DIR/$basename_conf"

            if [[ "$basename_conf" == codex.conf ]] && [[ -e "$_legacy_codex" || -L "$_legacy_codex" ]]; then
                echo "ℹ️  Config kept: openai-codex.conf (codex.conf not created; it is read as before)"
            elif [[ ! -f "$target_conf" ]]; then
                cp "$conf_example" "$target_conf"
                echo "✅ Created config: $basename_conf"
            else
                echo "ℹ️  Config exists: $basename_conf (skipped)"
            fi
        fi
    done
else
    echo "⚠️  Warning: config directory not found"
fi

# Copy VERSION file for upgrade detection
if [[ -f "VERSION" ]]; then
    # Primary: config dir (canonical location read by get_installed_version)
    _config_root="${XDG_CONFIG_HOME:-$HOME/.config}/nyiakeeper"
    mkdir -p "$_config_root"
    cp "VERSION" "$_config_root/VERSION"
    # Secondary: lib dir (backward compat for existing installs)
    cp "VERSION" "$LIB_DIR/VERSION"
    echo "✅ Installed version: $(cat VERSION)"
fi

# Persist channel selection (Plan 192).
# The public installer (public-install.sh) writes CHANNEL before calling setup.sh.
# If NYIA_CHANNEL is set directly, honour it here too.
# If neither is set, the CHANNEL file is left absent (defaults to "latest").
if [[ -n "${NYIA_CHANNEL:-}" ]]; then
    _config_root="${XDG_CONFIG_HOME:-$HOME/.config}/nyiakeeper"
    mkdir -p "$_config_root"
    echo "$NYIA_CHANNEL" > "$_config_root/CHANNEL"
    echo "✅ Update channel: $NYIA_CHANNEL"
fi

# Seed built-in skills to global raw source (Plan 193)
# These become visible to --list-skills and get propagated to assistants at launch
_nyia_home="${XDG_CONFIG_HOME:-$HOME/.config}/nyiakeeper"
if [[ -d "docker/shared/skills" ]]; then
    # Plan 337: shipped built-ins are Nyia-owned — refreshed on every install/upgrade (marker written), stale
    # propagated copies pruned only when they are byte-identical to the previous shipped copy, user-owned copies
    # kept and named. Logic lives in lib/skill-seeding.sh (unit-tested); this script only wires it.
    if [[ -f lib/skill-seeding.sh ]]; then
        # shellcheck source=/dev/null
        source lib/skill-seeding.sh
        seed_builtin_skills "docker/shared/skills" "$_nyia_home" "$(cat VERSION 2>/dev/null || echo unknown)" "${NYIA_TEAM_DIR:-}"
    else
        echo "⚠️  lib/skill-seeding.sh not found — built-in skills not seeded" >&2
    fi
    # Old-named shipped skills (Plan 237/338 rename map) are removed by seed_builtin_skills itself — one owner.
fi

# Cross-platform sed in-place (BSD sed on macOS requires '' backup arg)
sed_inplace() {
    if [[ "$(uname)" == "Darwin" ]]; then
        sed -i '' "$@"
    else
        sed -i "$@"
    fi
}

# Fix paths in assistant-template.sh for installed layout
if [[ -f "$BIN_DIR/assistant-template.sh" ]]; then
    # Fix cli-parser.sh path
    sed_inplace 's|source "\$script_dir/\.\./lib/cli-parser\.sh"|source "\$HOME/.local/lib/nyiakeeper/cli-parser.sh"|' "$BIN_DIR/assistant-template.sh"
    # Fix exclusions-commands.sh path
    sed_inplace 's|local exclusions_lib="\$script_dir/\.\./lib/exclusions-commands\.sh"|local exclusions_lib="\$HOME/.local/lib/nyiakeeper/exclusions-commands.sh"|' "$BIN_DIR/assistant-template.sh"
    # Fix mount-exclusions.sh path
    sed_inplace 's|local mount_exclusions_lib="\$script_dir/\.\./lib/mount-exclusions\.sh"|local mount_exclusions_lib="\$HOME/.local/lib/nyiakeeper/mount-exclusions.sh"|' "$BIN_DIR/assistant-template.sh"

    # Also fix paths in main nyia script
    sed_inplace 's|exclusions_lib="\$script_dir_real/\.\./lib/exclusions-commands\.sh"|exclusions_lib="\$HOME/.local/lib/nyiakeeper/exclusions-commands.sh"|' "$BIN_DIR/nyia"
    sed_inplace 's|mount_exclusions_lib="\$script_dir_real/\.\./lib/mount-exclusions\.sh"|mount_exclusions_lib="\$HOME/.local/lib/nyiakeeper/mount-exclusions.sh"|' "$BIN_DIR/nyia"
    # Fix config-commands.sh path (Plan 282)
    sed_inplace 's|_cc="\$script_dir/\.\./lib/config-commands\.sh"|_cc="\$HOME/.local/lib/nyiakeeper/config-commands.sh"|' "$BIN_DIR/nyia"
    echo "✅ Updated paths for installed layout"
fi

# Fix shared.sh path in input-validation.sh for installed layout
if [[ -f "$LIB_DIR/input-validation.sh" ]]; then
    sed_inplace 's|source "\$(dirname "\${BASH_SOURCE\[0\]}")/../bin/common/shared\.sh"|source "$HOME/.local/bin/common/shared.sh"|' "$LIB_DIR/input-validation.sh"
    echo "✅ Fixed shared.sh path in input-validation.sh"
fi

# Check and update PATH
if ! echo "$PATH" | grep -q "$BIN_DIR"; then
    echo ""
    echo "📝 Add this to your shell profile (.bashrc, .zshrc, etc.):"
    echo "   export PATH=\"\$HOME/.local/bin:\$PATH\""
fi

echo ""
echo "✅ Installation complete!"
echo ""
echo "Installation summary:"
echo "  Commands: $BIN_DIR"
echo "  Libraries: $LIB_DIR"
echo "  System prompts: $INSTALL_DIR/docker"
echo "  Configuration: $CONFIG_DIR"
echo "  Skills: $_nyia_home/skills"
echo ""
echo "To enable shell auto-completion:"
echo "  Bash: echo 'eval \"\$(nyia completions bash)\"' >> ~/.bashrc"
echo "  Zsh:  echo 'eval \"\$(nyia completions zsh)\"' >> ~/.zshrc"