#!/bin/bash

# We don't use 'set -e' here because 'rm' might fail if a file is already gone, 
# and we want the script to continue to check other locations.

# Colors for better readability in the terminal
GREEN='\033[0;32m'
MAG='\033[0;35m'
YELLOW='\033[1;33m'
RED='\033[0;31m'
NC='\033[0m' # No Color

# Helper function for user confirmations
ask_confirm() {
    local message="$1"
    while true; do
        read -p "$(echo -e "${YELLOW}? $message (y/n): ${NC}")" choice
        case "$choice" in
            [YyJj]* ) return 0 ;;
            [Nn]* ) return 1 ;;
            * ) echo "Please answer with 'y' for Yes or 'n' for No." ;;
        esac
    done
}

echo -e "${MAG}========================================${NC}"
echo -e "${MAG}   sleephistory Uninstaller Started     ${NC}"
echo -e "${MAG}========================================${NC}\n"

# Use sudo only when it is actually needed (global files, non root)
if [ "$(id -u)" -eq 0 ]; then
    SUDO=""
else
    SUDO="sudo"
fi

# Variables to track what was uninstalled
LOCAL_UNINSTALLED=false
GLOBAL_UNINSTALLED=false
DATA_UNINSTALLED=false

# Resolves the home directory of the real user (needed when run with sudo)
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

# Prints the version of an installed binary (nothing if not determinable)
get_installed_version() {
    local bin="$1"
    local output

    if [ ! -x "$bin" ]; then
        return 1
    fi

    output=$("$bin" -v 2>/dev/null | head -n 1 || true)
    if [[ "$output" =~ sleephistory[[:space:]]+([0-9]+(\.[0-9]+)*) ]]; then
        printf '%s\n' "${BASH_REMATCH[1]}"
        return 0
    fi
    return 1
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

# Define paths (based on the real user's home, also when run with sudo)
USER_HOME=$(resolve_user_home)

LOCAL_BIN="$USER_HOME/.local/bin/sleephistory"
LOCAL_ICON="$USER_HOME/.local/share/icons/sleephistory.png"
LOCAL_DESKTOP="$USER_HOME/.local/share/applications/sleephistory.desktop"

GLOBAL_BIN="/usr/local/bin/sleephistory"
GLOBAL_ICON="/usr/share/pixmaps/sleephistory.png"
GLOBAL_DESKTOP="/usr/share/applications/sleephistory.desktop"

# ---------------------------------------------------------
# STEP 1: Check for Local Installation
# ---------------------------------------------------------
echo -e "${MAG}[1/3] Checking for LOCAL installation...${NC}"

LOCAL_FILES_FOUND=()
[ -f "$LOCAL_BIN" ] && LOCAL_FILES_FOUND+=("$LOCAL_BIN")
[ -f "$LOCAL_ICON" ] && LOCAL_FILES_FOUND+=("$LOCAL_ICON")
[ -f "$LOCAL_DESKTOP" ] && LOCAL_FILES_FOUND+=("$LOCAL_DESKTOP")

if [ ${#LOCAL_FILES_FOUND[@]} -gt 0 ]; then
    echo -e "${YELLOW}Found local installation files:${NC}"
    for file in "${LOCAL_FILES_FOUND[@]}"; do
        echo " - $file"
    done
    local_version=$(get_installed_version "$LOCAL_BIN" || true)
    if [ -n "$local_version" ]; then
        echo " - version: $local_version"
    fi
    echo ""
    
    if ask_confirm "Do you want to completely remove the LOCAL installation"; then
        echo -e "${GREEN}-> Removing local files...${NC}"
        for file in "${LOCAL_FILES_FOUND[@]}"; do
            rm -f "$file"
            echo "   Deleted: $file"
        done
        LOCAL_UNINSTALLED=true
        echo -e "${GREEN}-> Local installation successfully removed.${NC}\n"
    else
        echo -e "${YELLOW}-> Skipping local uninstallation.${NC}\n"
    fi
else
    echo -e "No local installation found.\n"
fi

# ---------------------------------------------------------
# STEP 2: Check for Global Installation
# ---------------------------------------------------------
echo -e "${MAG}[2/3] Checking for GLOBAL installation...${NC}"

GLOBAL_FILES_FOUND=()
[ -f "$GLOBAL_BIN" ] && GLOBAL_FILES_FOUND+=("$GLOBAL_BIN")
[ -f "$GLOBAL_ICON" ] && GLOBAL_FILES_FOUND+=("$GLOBAL_ICON")
[ -f "$GLOBAL_DESKTOP" ] && GLOBAL_FILES_FOUND+=("$GLOBAL_DESKTOP")

if [ ${#GLOBAL_FILES_FOUND[@]} -gt 0 ]; then
    echo -e "${YELLOW}Found global installation files:${NC}"
    for file in "${GLOBAL_FILES_FOUND[@]}"; do
        echo " - $file"
    done
    global_version=$(get_installed_version "$GLOBAL_BIN" || true)
    if [ -n "$global_version" ]; then
        echo " - version: $global_version"
    fi
    echo ""
    
    if [ -n "$SUDO" ]; then
        echo "Note: Removing global files requires root privileges (sudo)."
    fi
    if ask_confirm "Do you want to completely remove the GLOBAL installation"; then
        echo -e "${GREEN}-> Removing global files...${NC}"
        for file in "${GLOBAL_FILES_FOUND[@]}"; do
            if $SUDO rm -f -- "$file"; then
                echo "   Deleted: $file"
            else
                echo "   ERROR: Could not delete $file"
            fi
        done
        GLOBAL_UNINSTALLED=true
        echo -e "${GREEN}-> Global installation successfully removed.${NC}\n"
    else
        echo -e "${YELLOW}-> Skipping global uninstallation.${NC}\n"
    fi
else
    echo -e "No global installation found.\n"
fi

# ---------------------------------------------------------
# STEP 3: Remove persisted data directories
# ---------------------------------------------------------
echo -e "${MAG}[3/3] Checking for persisted data...${NC}"

OLD_CACHE_DIR="$USER_HOME/.cache/sleephistory"      # used by older versions
NEW_DATA_DIR=$(resolve_data_dir "$USER_HOME")       # current data directory

# 3a: old cache directory (only relevant for installations from older versions)
if [ -d "$OLD_CACHE_DIR" ]; then
    echo "Found old cache directory: '$OLD_CACHE_DIR'"
    echo "Note: it is no longer used by the current version."
    if ask_confirm "Do you want to remove the OLD cache directory"; then
        if safe_remove_dir "$OLD_CACHE_DIR" "$USER_HOME"; then
            echo -e "${GREEN}-> Old cache directory removed.${NC}"
            DATA_UNINSTALLED=true
        else
            echo -e "${YELLOW}Warning: Unexpected path, '$OLD_CACHE_DIR' was kept.${NC}"
        fi
    else
        echo -e "${YELLOW}-> Keeping old cache directory.${NC}\n"
    fi
else
    echo "No old cache directory found."
fi

# 3b: current data directory
if [ -d "$NEW_DATA_DIR" ]; then
    echo ""
    echo "Found data directory: '$NEW_DATA_DIR'"
    if [ -f "$NEW_DATA_DIR/DATA-README.txt" ]; then
        echo "It contains the sleephistory marker file 'DATA-README.txt'."
    else
        echo -e "${YELLOW}Warning: the marker file 'DATA-README.txt' is missing, make sure this is the right directory.${NC}"
    fi
    echo "Removing it means losing all persisted history (sleephistory has to re-parse the journal)."
    if ask_confirm "Do you want to remove the DATA directory"; then
        if safe_remove_dir "$NEW_DATA_DIR" "$USER_HOME"; then
            echo -e "${GREEN}-> Data directory removed.${NC}"
            DATA_UNINSTALLED=true
        else
            echo -e "${YELLOW}Warning: Unexpected path, '$NEW_DATA_DIR' was kept.${NC}"
        fi
    else
        echo -e "${YELLOW}-> Keeping data directory.${NC}\n"
    fi
else
    echo "No data directory found."
fi

echo ""

# ---------------------------------------------------------
# STEP 4: Cleanup and Exit
# ---------------------------------------------------------

if [ "$LOCAL_UNINSTALLED" = true ] || [ "$GLOBAL_UNINSTALLED" = true ] || [ "$DATA_UNINSTALLED" = true ]; then
    echo -e "${MAG}Running post-uninstall cleanup...${NC}"
    # Update desktop database if the command is available to remove the app from app launchers
    if command -v update-desktop-database &> /dev/null; then
        echo "Updating desktop database..."
        update-desktop-database "$USER_HOME/.local/share/applications" &> /dev/null || true
        $SUDO update-desktop-database "/usr/share/applications" &> /dev/null || true
    fi
    echo -e "\n${GREEN}Uninstallation complete. sleephistory has been removed.${NC}"
else
    echo -e "\n${YELLOW}No files were removed.${NC}"
fi

echo -e "${MAG}========================================${NC}"