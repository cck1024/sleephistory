#!/bin/bash

# Exit on error, treat unset variables as errors and fail on broken pipes
set -euo pipefail

# Colors for better readability in the terminal
GREEN='\033[0;32m'
MAG='\033[0;35m'
YELLOW='\033[1;33m'
RED='\033[0;31m'
NC='\033[0m' # No Color

# --- STATE -----------------------------------------------------------------
SUMMARY=()   # lines shown in the final summary
WARNINGS=()  # collected warnings (install continues)
TMP_FILES=() # temporary files, removed on exit

cleanup_tmp() {
    local file
    for file in ${TMP_FILES[@]+"${TMP_FILES[@]}"}; do
        rm -f -- "$file"
    done
}
trap cleanup_tmp EXIT

add_summary() { SUMMARY+=("$1"); }
add_warning() { WARNINGS+=("$1"); }

# --- HELPERS ---------------------------------------------------------------

# Asks for confirmation. The second argument is the default answer (y or n).
ask_confirm() {
    local message="$1"
    local default="${2:-n}"
    local hint="(y/n)"
    local choice

    # default answer is visible in the prompt
    if [ "$default" = "y" ]; then
        hint="(y/n) [Y]"
    fi

    if [ "$default" = "n" ]; then
        hint="(y/n) [N]"
    fi

    while true; do
        read -p "$(echo -e "${YELLOW}? $message $hint: ${NC}")" choice
        if [ -z "$choice" ]; then
            choice="$default"
        fi
        case "$choice" in
            [YyJj]) return 0 ;;
            [Nn])   return 1 ;;
            *) echo "Please answer with 'y' for Yes or 'n' for No." ;;
        esac
    done
}

# Resolves the home directory of the real user.
# When the installer is started with sudo, $HOME points to /root, so the
# invoking user must be resolved via SUDO_USER.
resolve_user_home() {
    if [ -n "${SUDO_USER:-}" ] && [ -n "${SUDO_UID:-}" ]; then
        local user_home
        user_home=$(getent passwd "$SUDO_USER" | cut -d: -f6 || true)
        if [ -n "$user_home" ]; then
            printf '%s\n' "$user_home"
            return 0
        fi
    fi
    printf '%s\n' "$HOME"
}

# Mirrors the resolution used by the program itself (see JournalBackend.cpp):
# $XDG_DATA_HOME (if set and absolute) or $HOME/.local/share
resolve_data_dir() {
    local user_home="$1"
    local xdg="${XDG_DATA_HOME:-}"
    if [ -n "$xdg" ] && [[ "$xdg" == /* ]] && [ -z "${SUDO_USER:-}" ]; then
        printf '%s\n' "${xdg%/}/sleephistory"
    else
        printf '%s\n' "${user_home}/.local/share/sleephistory"
    fi
}

# Safely removes a directory.
# Refuses anything that is not a plain absolute path living directly inside
# the given home directory, so a broken variable can never turn into
# 'rm -rf /' or similar.
safe_remove_dir() {
    local target="$1"
    local home_dir="$2"

    [ -n "$target" ] || return 1        # empty variable
    [ "$target" != "/" ] || return 1    # filesystem root
    case "$target" in
        /*) ;;                          # must be absolute
        *) return 1 ;;
    esac
    case "$target" in
        *"/.."*) return 1 ;;            # no parent references inside the path
        *) ;;
    esac
    [ -d "$target" ] || return 1        # must be an existing directory
    case "$target" in
        "$home_dir"/*) ;;               # must live inside the user's home
        *) return 1 ;;
    esac

    rm -rf -- "$target"
}

# Installs a file atomically: copy to a temporary file first, then move it,
# so an interrupted copy can never leave a half written binary behind.
# Sudo is only used when requested (global scope) and not already root.
# Usage: install_file <source> <destination> <mode> <use_sudo: true|false>
install_file() {
    local src="$1"
    local dst="$2"
    local mode="$3"
    local prefix=""
    local tmp="${dst}.tmp.$$"

    if [ "$4" = "true" ]; then
        prefix="$SUDO"
    fi

    TMP_FILES+=("$tmp")
    $prefix install -D -m "$mode" "$src" "$tmp"
    $prefix mv -f -- "$tmp" "$dst"
}

# Warns (but does not abort) if journal access might not work.
check_requirements() {
    if ! command -v journalctl > /dev/null 2>&1; then
        add_warning "journalctl was not found, sleephistory will not be able to read the journal."
        return 0
    fi

    if [ "$(id -u)" -ne 0 ]; then
        if ! id -nG | tr ' ' '\n' | grep -qx -e 'systemd-journal' -e 'adm'; then
            add_warning "Your user is neither in group 'systemd-journal' nor 'adm', journalctl may not be readable."
        fi
    fi
}

# --- SETUP -----------------------------------------------------------------

# Sudo is only used for the global installation scope.
SUDO=""
if [ "$(id -u)" -ne 0 ]; then
    SUDO="sudo"
fi

# When running as root on behalf of another user, files installed into that
# user's home must not end up owned by root.
INSTALL_OWNER=""
if [ "$(id -u)" -eq 0 ] && [ -n "${SUDO_USER:-}" ]; then
    INSTALL_OWNER="$SUDO_USER"
fi

USER_HOME=$(resolve_user_home)

LOCAL_BIN_DIR="$USER_HOME/.local/bin"
LOCAL_ICON_DIR="$USER_HOME/.local/share/icons"
LOCAL_DESKTOP_DIR="$USER_HOME/.local/share/applications"

LOCAL_BIN="$LOCAL_BIN_DIR/sleephistory"
GLOBAL_BIN="/usr/local/bin/sleephistory"
LOCAL_ICON="$LOCAL_ICON_DIR/sleephistory.png"
GLOBAL_ICON="/usr/share/pixmaps/sleephistory.png"
LOCAL_DESKTOP="$LOCAL_DESKTOP_DIR/sleephistory.desktop"
GLOBAL_DESKTOP="/usr/share/applications/sleephistory.desktop"

OLD_CACHE_DIR="$USER_HOME/.cache/sleephistory"
NEW_DATA_DIR=$(resolve_data_dir "$USER_HOME")

echo -e "${MAG}========================================${NC}"
echo -e "${MAG}    sleephistory Installer Started      ${NC}"
echo -e "${MAG}========================================${NC}\n"

# ---------------------------------------------------------
# STEP 1: Detect existing installation and choose scopes
# ---------------------------------------------------------
echo -e "${MAG}[1/6] Detecting existing installation${NC}"

LOCAL_INSTALLED=false
GLOBAL_INSTALLED=false
[ -f "$LOCAL_BIN" ]  && LOCAL_INSTALLED=true
[ -f "$GLOBAL_BIN" ] && GLOBAL_INSTALLED=true

INSTALL_SCOPES=()

if [ "$LOCAL_INSTALLED" = false ] && [ "$GLOBAL_INSTALLED" = false ]; then
    # Nothing installed yet: ask once, including the "both" option
    echo ""
    echo "No existing installation found."
    echo "Where should sleephistory be installed?"
    echo "  1) Only for me (local)  [default]"
    echo "  2) All users (global)"
    echo "  3) Both (local + global)"
    read -p "Your choice (1/2/3) [1]: " scope_choice
    scope_choice="${scope_choice:-1}"

    case "$scope_choice" in
        1) INSTALL_SCOPES=(local) ;;
        2) INSTALL_SCOPES=(global) ;;
        3) INSTALL_SCOPES=(local global) ;;
        *)
            echo -e "${RED}Invalid input. Aborting.${NC}"
            exit 1
            ;;
    esac
else
    echo ""
    if [ "$LOCAL_INSTALLED" = true ]; then
        echo "  local:  $LOCAL_BIN"
    fi
    if [ "$GLOBAL_INSTALLED" = true ]; then
        echo "  global: $GLOBAL_BIN"
    fi
    echo ""

    if ask_confirm "Install (or update) sleephistory" y; then
        if [ "$LOCAL_INSTALLED" = true ]; then INSTALL_SCOPES+=(local); fi
        if [ "$GLOBAL_INSTALLED" = true ]; then INSTALL_SCOPES+=(global); fi
    fi

    # Offer the other scope, but only if exactly one was selected
    if [ "${#INSTALL_SCOPES[@]}" -eq 1 ]; then
        if [ "${INSTALL_SCOPES[0]}" = "local" ]; then
            if ask_confirm "Also install sleephistory globally (all users)" n; then
                INSTALL_SCOPES+=(global)
            fi
        else
            if ask_confirm "Also install sleephistory locally (only for you)" n; then
                INSTALL_SCOPES+=(local)
            fi
        fi
    fi
fi

if [ "${#INSTALL_SCOPES[@]}" -eq 0 ]; then
    echo -e "${YELLOW}-> No installation selected, nothing to do.${NC}"
    exit 0
fi

echo -e "${GREEN}-> Will install: ${INSTALL_SCOPES[*]}${NC}\n"

# ---------------------------------------------------------
# STEP 2: Select and prepare the application binary
# ---------------------------------------------------------
echo -e "${MAG}[2/6] Preparing the application file (Binary)${NC}"

echo "It is highly recommended to compile the program natively on your system,"
echo "as this generally provides better performance and system compatibility."
echo ""
echo "Please choose how you want to proceed:"
echo "  1) Run native-build.sh and create a fresh build  [default]"
echo "  2) Use existing native build (./native-build/sleephistory)"
echo "  3) Use precompiled binary (./sleephistory)"
read -p "Your choice (1/2/3) [1]: " build_choice
build_choice="${build_choice:-1}"

SELECTED_BIN=""

case "$build_choice" in
    1)
        if [ ! -f "./native-build.sh" ]; then
            echo -e "${RED}Error: native-build.sh not found!${NC}"
            exit 1
        fi
        echo -e "${GREEN}-> Running native-build.sh...${NC}"
        bash ./native-build.sh
        SELECTED_BIN="./native-build/sleephistory"
        ;;
    2)
        SELECTED_BIN="./native-build/sleephistory"
        echo -e "${GREEN}-> Using existing native build.${NC}"
        ;;
    3)
        SELECTED_BIN="./sleephistory"
        echo -e "${GREEN}-> Using precompiled binary.${NC}"
        ;;
    *)
        echo -e "${RED}Invalid input. Aborting.${NC}"
        exit 1
        ;;
esac

if [ ! -f "$SELECTED_BIN" ]; then
    echo -e "${RED}Error: The file '$SELECTED_BIN' does not exist. Please ensure it is present.${NC}"
    exit 1
fi

# Grant execution rights only if they are missing (non destructive, no question)
if [ ! -x "$SELECTED_BIN" ]; then
    chmod +x "$SELECTED_BIN"
    echo -e "${GREEN}-> Execution rights were missing and have been granted.${NC}\n"
fi

# ---------------------------------------------------------
# STEP 3: Verify assets
# ---------------------------------------------------------
echo -e "${MAG}[3/6] Checking assets (Icon & Desktop entry)${NC}"

ASSET_DIR="./assets"
FILE_ICON="$ASSET_DIR/sleephistory.png"
FILE_DESKTOP="$ASSET_DIR/sleephistory.desktop"

echo "Checking if the required files exist in the '$ASSET_DIR' folder..."

if [ ! -f "$FILE_ICON" ] || [ ! -f "$FILE_DESKTOP" ]; then
    echo -e "${RED}Error: Missing files in the '$ASSET_DIR' folder!${NC}"
    echo "Make sure that the following files exist:"
    echo " - $FILE_ICON"
    echo " - $FILE_DESKTOP"
    echo -e "${RED}Installation aborted.${NC}"
    exit 1
fi
echo -e "${GREEN}-> All assets found successfully.${NC}\n"

# ---------------------------------------------------------
# STEP 4: Check system requirements (warning only)
# ---------------------------------------------------------
echo -e "${MAG}[4/6] Checking system requirements${NC}"
WARNINGS_BEFORE=${#WARNINGS[@]}
check_requirements
if [ "${#WARNINGS[@]}" -eq "$WARNINGS_BEFORE" ]; then
    echo -e "${GREEN}-> No requirement problems found.${NC}"
else
    for warning in "${WARNINGS[@]}"; do
        echo -e "${YELLOW}Warning: $warning${NC}"
    done
    echo "The installation continues anyway."
fi
echo ""

# ---------------------------------------------------------
# STEP 5: Migrate old cache data to the new data directory
# ---------------------------------------------------------
# Older versions stored their (essential) data in ~/.cache/sleephistory, which
# cleanup tools may delete. The program now uses the XDG data directory instead.
echo -e "${MAG}[5/6] Migrating data (old cache -> data directory)${NC}"

MIGRATION_NOTE="nothing to do"

if [ ! -d "$OLD_CACHE_DIR" ]; then
    echo "No old cache directory found ('$OLD_CACHE_DIR'), nothing to migrate."
elif [ -d "$NEW_DATA_DIR" ] && [ -n "$(ls -A "$NEW_DATA_DIR" 2>/dev/null)" ]; then
    # The new directory already contains data: it takes precedence, the program
    # never reads the old directory anyway.
    echo "The new data directory '$NEW_DATA_DIR' already contains data."
    echo "It takes precedence, so the old directory '$OLD_CACHE_DIR' is left untouched."
    MIGRATION_NOTE="skipped (new directory already contains data)"
else
    echo "Found old cache directory: '$OLD_CACHE_DIR'"
    echo "It will be copied to the new data directory: '$NEW_DATA_DIR'"
    echo "The copy is verified afterwards, the old directory is only removed if"
    echo "everything was copied successfully."

    if ask_confirm "Should the data be migrated now" y; then
        echo -e "${GREEN}-> Creating '$NEW_DATA_DIR' and copying data...${NC}"
        mkdir -p "$NEW_DATA_DIR"

        if cp -a "$OLD_CACHE_DIR/." "$NEW_DATA_DIR/"; then
            # Verify the copy by comparing both directories recursively
            if diff -r "$OLD_CACHE_DIR" "$NEW_DATA_DIR" > /dev/null 2>&1; then
                echo -e "${GREEN}-> Copy completed and verified successfully.${NC}"
                MIGRATION_NOTE="migrated to $NEW_DATA_DIR"

                if ask_confirm "Delete the old directory '$OLD_CACHE_DIR' now" y; then
                    if safe_remove_dir "$OLD_CACHE_DIR" "$USER_HOME"; then
                        echo -e "${GREEN}-> Old cache directory removed.${NC}"
                    else
                        echo -e "${YELLOW}Warning: Could not remove '$OLD_CACHE_DIR' (unexpected path), it was kept.${NC}"
                    fi
                else
                    echo -e "${YELLOW}Note: The old directory '$OLD_CACHE_DIR' was kept and can be removed manually.${NC}"
                fi
            else
                echo -e "${RED}Verification failed: the copy does not match the old directory.${NC}"
                echo -e "${RED}The old directory '$OLD_CACHE_DIR' was kept, nothing was deleted.${NC}"
                MIGRATION_NOTE="FAILED (old directory kept)"
                add_warning "Data migration failed, the old directory was kept."
            fi
        else
            echo -e "${RED}Error: Copying the data failed. The old directory was kept.${NC}"
            MIGRATION_NOTE="FAILED (old directory kept)"
            add_warning "Data migration failed, the old directory was kept."
        fi
    else
        echo -e "${YELLOW}-> Migration skipped, the old directory was kept.${NC}"
        MIGRATION_NOTE="skipped by user"
    fi
fi
echo -e "${GREEN}-> Migration: $MIGRATION_NOTE${NC}\n"

# ---------------------------------------------------------
# STEP 6: Confirm and install
# ---------------------------------------------------------
echo -e "${MAG}[6/6] Installation${NC}"

# Show exactly what will happen for the selected scopes, then ask once more
# before anything is copied
if [ "${#INSTALL_SCOPES[@]}" -gt 0 ]; then
    echo ""
    for scope in "${INSTALL_SCOPES[@]}"; do
        if [ "$scope" = "local" ]; then
            echo -e "${YELLOW}Local installation (only for you):${NC}"
            echo "1. Ensure local target directories exist."
            echo "2. Copy '$SELECTED_BIN' to '$LOCAL_BIN_DIR/'"
            echo "3. Copy '$FILE_ICON' to '$LOCAL_ICON_DIR/'"
            echo "4. Copy '$FILE_DESKTOP' to '$LOCAL_DESKTOP_DIR/'"
            echo ""
        else
            echo -e "${YELLOW}Global installation (all users, root password may be requested):${NC}"
            echo "1. Copy '$SELECTED_BIN' to '/usr/local/bin/'"
            echo "2. Copy '$FILE_ICON' to '/usr/share/pixmaps/'"
            echo "3. Copy '$FILE_DESKTOP' to '/usr/share/applications/'"
            echo ""
        fi
    done

    if ! ask_confirm "Should the installation be carried out now" y; then
        echo -e "${RED}Installation aborted.${NC}"
        INSTALL_SCOPES=()
    fi
fi

if [ "${#INSTALL_SCOPES[@]}" -eq 0 ]; then
    echo "No installation was carried out, nothing was copied."
else
    for scope in "${INSTALL_SCOPES[@]}"; do
        if [ "$scope" = "local" ]; then
            echo -e "${GREEN}-> Installing locally (only for you)...${NC}"
            mkdir -p "$LOCAL_BIN_DIR" "$LOCAL_ICON_DIR" "$LOCAL_DESKTOP_DIR"
            install_file "$SELECTED_BIN"  "$LOCAL_BIN"    755  false
            install_file "$FILE_ICON"     "$LOCAL_ICON"   644  false
            install_file "$FILE_DESKTOP"  "$LOCAL_DESKTOP" 644 false
            add_summary "local:  $LOCAL_BIN"

            # Files installed as root on behalf of another user must not stay root owned
            if [ -n "$INSTALL_OWNER" ]; then
                chown "$INSTALL_OWNER" "$LOCAL_BIN" "$LOCAL_ICON" "$LOCAL_DESKTOP" > /dev/null 2>&1 || true
                chown "$INSTALL_OWNER" "$LOCAL_BIN_DIR" "$LOCAL_ICON_DIR" "$LOCAL_DESKTOP_DIR" > /dev/null 2>&1 || true
            fi

            # Refresh the desktop database so the app shows up in the launcher
            if command -v update-desktop-database > /dev/null 2>&1; then
                update-desktop-database "$LOCAL_DESKTOP_DIR" > /dev/null 2>&1 || true
            fi
        else
            echo -e "${GREEN}-> Installing globally (all users, root password may be requested)...${NC}"
            install_file "$SELECTED_BIN"  "$GLOBAL_BIN"    755  true
            install_file "$FILE_ICON"     "$GLOBAL_ICON"   644  true
            install_file "$FILE_DESKTOP"  "$GLOBAL_DESKTOP" 644 true
            add_summary "global: $GLOBAL_BIN"

            if command -v update-desktop-database > /dev/null 2>&1; then
                $SUDO update-desktop-database /usr/share/applications > /dev/null 2>&1 || true
            fi
        fi
    done
fi

# PATH hint for local installations (only a hint, nothing is changed)
if [[ "${INSTALL_SCOPES[*]}" == *local* ]]; then
    case ":${PATH}:" in
        *":$LOCAL_BIN_DIR:"*) ;;
        *)
            echo -e "${YELLOW}Note: '$LOCAL_BIN_DIR' is not in your PATH.${NC}"
            echo "Add this line to your ~/.bashrc (or ~/.profile) to start it from the terminal:"
            echo -e "  ${GREEN}export PATH=\"\$HOME/.local/bin:\$PATH\"${NC}"
            echo "Then restart your shell or run: source ~/.bashrc"
            ;;
    esac
fi

# ---------------------------------------------------------
# Summary
# ---------------------------------------------------------
echo ""
echo -e "${MAG}========================================${NC}"
echo -e "${MAG}            Summary                     ${NC}"
echo -e "${MAG}========================================${NC}"
echo "Binary used: $SELECTED_BIN"
echo "Migration:   $MIGRATION_NOTE"
if [ "${#SUMMARY[@]}" -gt 0 ]; then
    echo "Installed:"
    for line in "${SUMMARY[@]}"; do
        echo " - $line"
    done
else
    echo "Installed: nothing (installation was aborted or skipped)"
fi

if [ "${#WARNINGS[@]}" -gt 0 ]; then
    echo "Warnings:"
    for warning in "${WARNINGS[@]}"; do
        echo " - $warning"
    done
fi

echo -e "\n${MAG}Thank you for using sleephistory!${NC}"