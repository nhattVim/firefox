#!/bin/bash
# ==============================================================================
# Script: install.sh
# Description: Customization Toolkit for Firefox - Separately installs or
#              uninstalls custom CSS/user.js and AutoConfig (fx-autoconfig +
#              Second Sidebar) with multi-profile support.
# Author: nhattVim
# Language: English
# ==============================================================================

set -e

# Helper function to check if Firefox is running and warn the user
check_firefox_running() {
    local running=false
    if [[ "$OSTYPE" == "darwin"* ]]; then
        if pgrep -x "firefox" >/dev/null || pgrep -f "Firefox.app" >/dev/null; then
            running=true
        fi
    else
        if pgrep -x "firefox" >/dev/null || pgrep -x "firefox-bin" >/dev/null; then
            running=true
        fi
    fi

    if [ "$running" = true ]; then
        echo -e "\033[1;33m[WARNING] Firefox is currently running!\033[0m"
        echo -e "\033[1;33mPlease close Firefox completely to avoid locked files, caching issues, or write failures.\033[0m"
        read -p "Have you closed Firefox? (Y to continue, N to cancel): " choice </dev/tty
        if [[ ! "$choice" =~ ^[yY] ]]; then
            echo -e "\033[1;31mOperation cancelled by user.\033[0m"
            exit 1
        fi
    fi
}

# Helper function to check if utility is installed
check_requirements() {
    if ! command -v unzip >/dev/null 2>&1; then
        echo -e "\033[1;31m[ERROR] 'unzip' utility is not installed. Please install 'unzip' and try again.\033[0m" >&2
        exit 1
    fi
}

# Helper function to download repositories safely with checkout branches
download_github_repo() {
    local repo_url="$1"
    local out_file="$2"

    local api_url
    api_url=$(echo "$repo_url" | sed 's#https://github.com/#https://api.github.com/repos/#')

    local default_branch=""

    echo " -> Detecting default branch from GitHub API..."

    if command -v curl >/dev/null 2>&1; then
        default_branch=$(curl -fsSL "$api_url" 2>/dev/null | grep '"default_branch"' | cut -d '"' -f4 || true)
    elif command -v wget >/dev/null 2>&1; then
        default_branch=$(wget -qO- "$api_url" 2>/dev/null | grep '"default_branch"' | cut -d '"' -f4 || true)
    else
        echo -e "\033[1;31m[ERROR] Neither curl nor wget is installed.\033[0m" >&2
        exit 1
    fi

    # fallback if API fail
    if [[ -z "$default_branch" ]]; then
        echo " -> Could not detect default branch automatically. Falling back to main/master..."
        for branch in main master; do
            echo " -> Attempting branch '$branch'..."
            local zip_url="${repo_url}/archive/refs/heads/${branch}.zip"

            if command -v curl >/dev/null 2>&1; then
                if curl -fsSL -o "$out_file" "$zip_url"; then
                    return 0
                fi
            else
                if wget -q -O "$out_file" "$zip_url"; then
                    return 0
                fi
            fi
        done

        echo -e "\033[1;31m[ERROR] Failed to download repository.\033[0m" >&2
        exit 1
    fi

    echo " -> Default branch detected: $default_branch"

    local zip_url="${repo_url}/archive/refs/heads/${default_branch}.zip"

    if command -v curl >/dev/null 2>&1; then
        curl -fsSL -o "$out_file" "$zip_url"
    else
        wget -q -O "$out_file" "$zip_url"
    fi
}

# Helper function to auto-detect Firefox Installation Directory (silent on miss)
detect_firefox_install_dir_auto() {
    local ff_dir=""

    if [[ "$OSTYPE" == "darwin"* ]]; then
        local mac_path="/Applications/Firefox.app/Contents/Resources"
        if [[ -d "$mac_path" ]]; then
            ff_dir="$mac_path"
            echo " -> Detected Firefox directory on macOS: $ff_dir" >&2
        fi
    else
        local linux_paths=(
            "/usr/lib/firefox"
            "/usr/lib64/firefox"
            "/usr/share/firefox"
            "/opt/firefox"
            "/usr/local/lib/firefox"
        )
        for p in "${linux_paths[@]}"; do
            if [[ -d "$p" ]]; then
                ff_dir="$p"
                echo " -> Detected Firefox directory on Linux: $ff_dir" >&2
                break
            fi
        done
    fi

    echo "$ff_dir"
}

# Helper function to obtain Firefox Installation Directory (prompts if needed)
get_firefox_install_dir() {
    local ff_dir="$1"

    if [[ -z "$ff_dir" ]]; then
        ff_dir=$(detect_firefox_install_dir_auto)
    fi

    if [[ -z "$ff_dir" ]]; then
        echo -e "\033[1;33m[WARNING] Could not automatically locate Firefox installation folder.\033[0m" >&2
        read -p "Please enter the Firefox installation path manually (where config.js should be placed): " ff_dir </dev/tty
        ff_dir="${ff_dir%\"}"
        ff_dir="${ff_dir#\"}"
        ff_dir="${ff_dir%\'}"
        ff_dir="${ff_dir#\'}"
        ff_dir="${ff_dir%/}"
        if [[ -z "$ff_dir" || ! -d "$ff_dir" ]]; then
            echo -e "\033[1;31m[ERROR] Directory does not exist: $ff_dir\033[0m" >&2
            exit 1
        fi
    fi

    echo "$ff_dir"
}

# Helper function to check/create directory with sudo if necessary
mkdir_install_dir() {
    local dir="$1"
    if [[ -d "$dir" ]]; then
        return
    fi
    if [[ -w "$(dirname "$dir")" || -w "$dir" ]]; then
        mkdir -p "$dir"
    else
        echo " -> Creating directory $dir requires administrator privileges (sudo)..."
        sudo mkdir -p "$dir"
    fi
}

# Helper function to copy file with sudo if necessary
copy_to_install_dir() {
    local src="$1"
    local dest="$2"
    if [[ -w "$(dirname "$dest")" && ( ! -e "$dest" || -w "$dest" ) ]]; then
        cp -f "$src" "$dest"
    else
        echo " -> Copying to $dest requires administrator privileges (sudo)..."
        sudo cp -f "$src" "$dest"
    fi
}

# Helper function to remove file with sudo if necessary
remove_from_install_dir() {
    local file="$1"
    if [[ ! -f "$file" ]]; then
        return
    fi
    if [[ -w "$(dirname "$file")" ]]; then
        rm -f "$file"
    else
        echo " -> Removing $file requires administrator privileges (sudo)..."
        sudo rm -f "$file"
    fi
    echo "    -> Removed: $file"
}

# Helper function to discover and choose Firefox Profile
choose_profile() {
    local ff_dir="$1"
    local firefox_data_dir=""
    local profiles_ini=""

    if [[ "$OSTYPE" == "darwin"* ]]; then
        firefox_data_dir="$HOME/Library/Application Support/Firefox"
    else
        # Linux standard & Flatpak support
        if [[ -d "$HOME/.mozilla/firefox" ]]; then
            firefox_data_dir="$HOME/.mozilla/firefox"
        elif [[ -d "$HOME/.config/mozilla/firefox" ]]; then
            firefox_data_dir="$HOME/.config/mozilla/firefox"
        elif [[ -d "$HOME/.var/app/org.mozilla.firefox/.mozilla/firefox" ]]; then
            firefox_data_dir="$HOME/.var/app/org.mozilla.firefox/.mozilla/firefox"
        fi
    fi

    if [[ -z "$firefox_data_dir" ]]; then
        echo -e "\033[1;33m[WARNING] Could not automatically locate Firefox profile folder.\033[0m" >&2
        read -p "Please enter your profile path manually: " profile_dir </dev/tty
        profile_dir="${profile_dir%\"}"
        profile_dir="${profile_dir#\"}"
        profile_dir="${profile_dir%\'}"
        profile_dir="${profile_dir#\'}"
        profile_dir="${profile_dir%/}"
        if [[ -z "$profile_dir" || ! -d "$profile_dir" ]]; then
            echo -e "\033[1;31m[ERROR] Directory does not exist: $profile_dir\033[0m" >&2
            exit 1
        fi
        echo "$profile_dir"
        return
    fi

    profiles_ini="$firefox_data_dir/profiles.ini"

    local names=()
    local paths=()
    local raw_paths=()
    local is_defaults=()
    local install_defaults=()

    # Helper to parse [Install*] Default=... from profiles.ini and installs.ini
    for ini_file in "$profiles_ini" "$firefox_data_dir/installs.ini"; do
        if [[ -f "$ini_file" ]]; then
            local sec_type=""
            while IFS= read -r line || [[ -n "$line" ]]; do
                line=$(printf '%s' "$line" | tr -d '\r' | sed 's/^[[:space:]]*//;s/[[:space:]]*$//')
                if [[ "$line" =~ ^\[Install.*\]$ ]]; then
                    sec_type="install"
                elif [[ "$line" =~ ^\[.*\]$ ]]; then
                    sec_type="other"
                elif [[ "$sec_type" == "install" && "$line" =~ ^Default= ]]; then
                    local def_val="${line#Default=}"
                    if [[ -n "$def_val" ]]; then
                        install_defaults+=("$def_val")
                    fi
                fi
            done <"$ini_file"
        fi
    done

    # 1. Discover local portable profiles
    if [[ -n "$ff_dir" ]]; then
        if [[ -d "$ff_dir/profile" ]]; then
            names+=("Local Portable / Scoop Profile")
            paths+=("$ff_dir/profile")
            raw_paths+=("")
            is_defaults+=("1")
        elif [[ -d "$ff_dir/Data/profile" ]]; then
            names+=("Local Portable / Scoop Profile")
            paths+=("$ff_dir/Data/profile")
            raw_paths+=("")
            is_defaults+=("1")
        fi
    fi

    # 2. Parse profiles.ini ([Profile*] sections)
    if [[ -f "$profiles_ini" ]]; then
        local in_profile=false
        local current_name=""
        local current_path=""
        local current_is_relative=""
        local current_default=""

        while IFS= read -r line || [[ -n "$line" ]]; do
            line=$(printf '%s' "$line" | tr -d '\r' | sed 's/^[[:space:]]*//;s/[[:space:]]*$//')
            if [[ "$line" =~ ^\[.*\]$ ]]; then
                if [[ "$in_profile" == true && -n "$current_name" && -n "$current_path" ]]; then
                    names+=("$current_name")
                    raw_paths+=("$current_path")
                    if [[ "$current_is_relative" == "1" ]]; then
                        paths+=("$firefox_data_dir/$current_path")
                    else
                        paths+=("$current_path")
                    fi
                    is_defaults+=("$current_default")
                fi
                if [[ "$line" =~ ^\[Profile.*\]$ ]]; then
                    in_profile=true
                else
                    in_profile=false
                fi
                current_name=""
                current_path=""
                current_is_relative=""
                current_default=""
            elif [[ "$in_profile" == true ]]; then
                if [[ "$line" =~ ^Name= ]]; then
                    current_name="${line#Name=}"
                elif [[ "$line" =~ ^Path= ]]; then
                    current_path="${line#Path=}"
                elif [[ "$line" =~ ^IsRelative= ]]; then
                    current_is_relative="${line#IsRelative=}"
                elif [[ "$line" =~ ^Default= ]]; then
                    current_default="${line#Default=}"
                fi
            fi
        done <"$profiles_ini"

        # Add last section
        if [[ "$in_profile" == true && -n "$current_name" && -n "$current_path" ]]; then
            names+=("$current_name")
            raw_paths+=("$current_path")
            if [[ "$current_is_relative" == "1" ]]; then
                paths+=("$firefox_data_dir/$current_path")
            else
                paths+=("$current_path")
            fi
            is_defaults+=("$current_default")
        fi
    fi

    # If [Install*] Default= exists, prefer it over legacy [Profile*] Default=1
    if [[ ${#install_defaults[@]} -gt 0 ]]; then
        for i in "${!paths[@]}"; do
            # Keep portable profile default flag untouched if raw_paths is empty
            if [[ -z "${raw_paths[$i]}" ]]; then
                continue
            fi
            is_defaults[$i]="0"
            for idef in "${install_defaults[@]}"; do
                if [[ "${raw_paths[$i]}" == "$idef" || "${paths[$i]}" == "$idef" || "${paths[$i]}" == "$firefox_data_dir/$idef" ]]; then
                    is_defaults[$i]="1"
                    break
                fi
            done
        done
    fi

    # 3. Fallback: Check Profiles directory directly if parsing profiles.ini yielded nothing
    if [[ ${#names[@]} -eq 0 ]]; then
        local profiles_folder="$firefox_data_dir/Profiles"
        if [[ -d "$profiles_folder" ]]; then
            for d in "$profiles_folder"/*; do
                if [[ -d "$d" ]]; then
                    local dirname
                    dirname=$(basename "$d")
                    names+=("$dirname")
                    paths+=("$d")
                    if [[ "$dirname" == *".default"* ]]; then
                        is_defaults+=("1")
                    else
                        is_defaults+=("0")
                    fi
                fi
            done
        fi
    fi

    if [[ ${#names[@]} -eq 0 ]]; then
        echo -e "\033[1;33m[WARNING] No Firefox profiles discovered automatically.\033[0m" >&2
        read -p "Please enter your profile path manually: " profile_dir </dev/tty
        profile_dir="${profile_dir%\"}"
        profile_dir="${profile_dir#\"}"
        profile_dir="${profile_dir%\'}"
        profile_dir="${profile_dir#\'}"
        profile_dir="${profile_dir%/}"
        if [[ -z "$profile_dir" || ! -d "$profile_dir" ]]; then
            echo -e "\033[1;31m[ERROR] Directory does not exist: $profile_dir\033[0m" >&2
            exit 1
        fi
        echo "$profile_dir"
        return
    fi

    echo -e "\nDiscovered Firefox Profiles:" >&2
    for i in "${!names[@]}"; do
        local def_tag=""
        if [[ "${is_defaults[$i]}" == "1" ]]; then
            def_tag=" (Active Default)"
        fi
        echo -e "  [$((i + 1))] Profile '${names[$i]}'$def_tag" >&2
        echo -e "      Path: ${paths[$i]}" >&2
    done
    echo -e "  [$((${#names[@]} + 1))] Enter a custom profile path..." >&2

    local selection=""
    while [[ -z "$selection" ]]; do
        read -p "Select a profile folder (1-$((${#names[@]} + 1))): " input_val </dev/tty
        if [[ "$input_val" =~ ^[0-9]+$ ]]; then
            local idx=$((input_val - 1))
            if [[ $idx -ge 0 && $idx -lt ${#names[@]} ]]; then
                selection="${paths[$idx]}"
            elif [[ $idx -eq ${#names[@]} ]]; then
                read -p "Please enter the custom profile path manually: " custom_path </dev/tty
                custom_path="${custom_path%\"}"
                custom_path="${custom_path#\"}"
                custom_path="${custom_path%\'}"
                custom_path="${custom_path#\'}"
                custom_path="${custom_path%/}"
                if [[ -d "$custom_path" ]]; then
                    selection="$custom_path"
                else
                    echo -e "\033[1;31m[ERROR] Directory does not exist: $custom_path\033[0m" >&2
                fi
            fi
        fi
        if [[ -z "$selection" ]]; then
            echo -e "\033[1;31mInvalid selection. Please try again.\033[0m" >&2
        fi
    done

    echo -e "\n-> Selected Profile Path: $selection" >&2
    echo "$selection"
}

# ==============================================================================
# MAIN PROGRAM
# ==============================================================================

clear
echo "=========================================================="
echo "        FIREFOX CUSTOMIZATION TOOLKIT (UNIX)              "
echo "=========================================================="
echo " 1. Install Customizations"
echo " 2. Uninstall Customizations"
echo " 3. Exit"
echo "=========================================================="

menu_choice=""
while [[ ! "$menu_choice" =~ ^[1-3]$ ]]; do
    read -p "Enter your choice (1-3): " menu_choice </dev/tty
done

if [ "$menu_choice" = "3" ]; then
    echo "Exiting."
    exit 0
fi

# Sub-selection: separate fx-autoconfig (+ Second Sidebar) and CSS (user.js + chrome)
install_css=false
install_autoconfig=false
uninstall_css=false
uninstall_autoconfig=false

if [ "$menu_choice" = "1" ]; then
    echo ""
    echo "----------------------------------------------------------"
    echo " Select what to install:"
    echo "  1. Full Install (CSS & user.js + fx-autoconfig & Second Sidebar)"
    echo "  2. CSS & user.js only (Skip fx-autoconfig)"
    echo "  3. fx-autoconfig & Second Sidebar only (Skip CSS & user.js)"
    echo "  4. Cancel"
    echo "----------------------------------------------------------"

    sub_choice=""
    while [[ ! "$sub_choice" =~ ^[1-4]$ ]]; do
        read -p "Enter your choice (1-4): " sub_choice </dev/tty
    done

    case "$sub_choice" in
        1)
            install_css=true
            install_autoconfig=true
            ;;
        2)
            install_css=true
            ;;
        3)
            install_autoconfig=true
            ;;
        4)
            echo "Operation cancelled."
            exit 0
            ;;
    esac
elif [ "$menu_choice" = "2" ]; then
    echo ""
    echo "----------------------------------------------------------"
    echo " Select what to uninstall:"
    echo "  1. Uninstall All (CSS & user.js + fx-autoconfig & Second Sidebar)"
    echo "  2. Uninstall CSS & user.js only"
    echo "  3. Uninstall fx-autoconfig & Second Sidebar only"
    echo "  4. Cancel"
    echo "----------------------------------------------------------"

    sub_choice=""
    while [[ ! "$sub_choice" =~ ^[1-4]$ ]]; do
        read -p "Enter your choice (1-4): " sub_choice </dev/tty
    done

    case "$sub_choice" in
        1)
            uninstall_css=true
            uninstall_autoconfig=true
            ;;
        2)
            uninstall_css=true
            ;;
        3)
            uninstall_autoconfig=true
            ;;
        4)
            echo "Operation cancelled."
            exit 0
            ;;
    esac
fi

# Requirements & processes check
if [ "$menu_choice" = "1" ]; then
    check_requirements
fi
check_firefox_running

# Detect Firefox installation directory (only strictly required for fx-autoconfig)
ffDir=$(detect_firefox_install_dir_auto)
ffDir="${ffDir%/}"

if [ "$install_autoconfig" = true ] || [ "$uninstall_autoconfig" = true ]; then
    ffDir=$(get_firefox_install_dir "$ffDir")
    ffDir="${ffDir%/}"
fi

# Detect and choose profile
profileDir=$(choose_profile "$ffDir")
profileDir="${profileDir%/}"
if [[ -z "$profileDir" || ! -d "$profileDir" ]]; then
    echo -e "\033[1;31m[ERROR] Invalid Firefox profile directory.\033[0m" >&2
    exit 1
fi
chromeDir="${profileDir}/chrome"

# ------------------------------------------------------------------------------
# OPTION 1: INSTALL CUSTOMIZATIONS
# ------------------------------------------------------------------------------
if [ "$menu_choice" = "1" ]; then
    echo -e "\n=========================================================="
    echo "               PERFORMING INSTALLATION...                 "
    echo "=========================================================="

    mkdir -p "$chromeDir"

    tempDir="${chromeDir}/temp_install"
    if [ -d "$tempDir" ]; then
        rm -rf "$tempDir"
    fi
    mkdir -p "$tempDir"

    total_steps=1 # Cleanup & cache clear
    if [ "$install_autoconfig" = true ]; then
        total_steps=$((total_steps + 2)) # fx-autoconfig + firefox-second-sidebar
    fi
    if [ "$install_css" = true ]; then
        total_steps=$((total_steps + 1)) # custom chrome & user.js
    fi
    current_step=0

    # Download & Deploy fx-autoconfig + firefox-second-sidebar (if selected)
    if [ "$install_autoconfig" = true ]; then
        current_step=$((current_step + 1))
        echo -e "\n[${current_step}/${total_steps}] Installing AutoConfig script loader (fx-autoconfig)..."
        autoconfigZip="${tempDir}/autoconfig.zip"
        autoconfigExtract="${tempDir}/autoconfig_extracted"
        mkdir -p "$autoconfigExtract"

        if ! download_github_repo "https://github.com/MrOtherGuy/fx-autoconfig" "$autoconfigZip"; then
            rm -rf "$tempDir"
            echo "[ERROR] Failed to download fx-autoconfig" >&2
            exit 1
        fi
        unzip -q -o "$autoconfigZip" -d "$autoconfigExtract"

        extractedRoot=$(find "$autoconfigExtract" -maxdepth 1 -mindepth 1 -type d | head -n 1)

        mkdir_install_dir "$ffDir/defaults/pref"
        copy_to_install_dir "$extractedRoot/program/config.js" "$ffDir/config.js"
        copy_to_install_dir "$extractedRoot/program/defaults/pref/config-prefs.js" "$ffDir/defaults/pref/config-prefs.js"

        mkdir -p "$chromeDir/utils"
        cp -rf "$extractedRoot"/profile/chrome/utils/* "$chromeDir/utils/"
        echo "    -> Installed AutoConfig loader successfully."

        current_step=$((current_step + 1))
        echo -e "\n[${current_step}/${total_steps}] Installing firefox-second-sidebar..."
        sidebarZip="${tempDir}/sidebar.zip"
        sidebarExtract="${tempDir}/sidebar_extracted"
        mkdir -p "$sidebarExtract"

        if ! download_github_repo "https://github.com/aminought/firefox-second-sidebar" "$sidebarZip"; then
            rm -rf "$tempDir"
            echo "[ERROR] Failed to download firefox-second-sidebar" >&2
            exit 1
        fi
        unzip -q -o "$sidebarZip" -d "$sidebarExtract"

        sidebarRoot=$(find "$sidebarExtract" -maxdepth 1 -mindepth 1 -type d | head -n 1)
        sidebarSrcPath="${sidebarRoot}/src"

        mkdir -p "$chromeDir/JS"
        cp -f "$sidebarSrcPath/second_sidebar.uc.mjs" "$chromeDir/JS/second_sidebar.uc.mjs"
        cp -rf "$sidebarSrcPath/second_sidebar" "$chromeDir/JS/"
        echo "    -> Installed firefox-second-sidebar into chrome/JS/ successfully."
    fi

    # Download & Deploy custom CSS and user.js (if selected)
    if [ "$install_css" = true ]; then
        current_step=$((current_step + 1))
        echo -e "\n[${current_step}/${total_steps}] Fetching custom CSS chrome and user.js from nhattVim/firefox..."
        nhattZip="${tempDir}/nhatt.zip"
        nhattExtract="${tempDir}/nhatt_extracted"
        mkdir -p "$nhattExtract"

        if ! download_github_repo "https://github.com/nhattVim/firefox" "$nhattZip"; then
            rm -rf "$tempDir"
            echo "[ERROR] Failed to download custom configurations from nhattVim/firefox" >&2
            exit 1
        fi
        unzip -q -o "$nhattZip" -d "$nhattExtract"

        nhattRoot=$(find "$nhattExtract" -maxdepth 1 -mindepth 1 -type d | head -n 1)

        if [ -f "$nhattRoot/src/user.js" ]; then
            cp -f "$nhattRoot/src/user.js" "$profileDir/user.js"
            echo "    -> Deployed user.js to profile root folder."
        fi

        if [ -d "$nhattRoot/chrome" ]; then
            cp -rf "$nhattRoot"/chrome/* "$chromeDir/"
            echo "    -> Merged custom CSS chrome files into profile chrome directory."
        fi
    fi

    # Cleanup & Cache Clear
    current_step=$((current_step + 1))
    echo -e "\n[${current_step}/${total_steps}] Cleaning up temporary installation files and clearing startup cache..."
    rm -rf "$tempDir"
    echo "    -> Cleaned up temp workspace."

    startupCache="${profileDir}/startupCache"
    if [ -d "$startupCache" ]; then
        rm -rf "$startupCache"
        echo "    -> Cleared Firefox startup cache automatically."
    fi

    # SUCCESS MESSAGE
    echo "=========================================================="
    echo -e "\033[1;32m         INSTALLATION COMPLETED SUCCESSFULLY!           \033[0m"
    echo "=========================================================="
    echo "Next steps to activate your customizations:"
    echo "1. Launch Firefox."
    if [ "$install_autoconfig" = true ]; then
        echo "2. Your persistent custom sidebar will be active immediately!"
        echo "3. Click the '+' button in the sidebar dock to add Zalo, Messenger, etc."
    fi
    if [ "$install_css" = true ]; then
        echo "-> Custom CSS styles and user.js settings have been applied."
    fi
    echo "=========================================================="

    if [ "$install_css" = true ]; then
        theme_url="https://addons.mozilla.org/en-US/firefox/addon/dark-nivgvrv/"
        echo "Recommended Dark theme add-on:"
        echo "  $theme_url"
        read -p "Open Firefox to install this Dark theme now? (y/N): " open_theme </dev/tty
        if [[ "$open_theme" =~ ^[yY] ]]; then
            if [[ "$OSTYPE" == "darwin"* ]]; then
                if [[ -n "$ffDir" && ! -d "$ffDir/../MacOS/firefox" && -x "$ffDir/../MacOS/firefox" ]]; then
                    nohup "$ffDir/../MacOS/firefox" --profile "$profileDir" "$theme_url" </dev/null >/dev/null 2>&1 &
                elif command -v open >/dev/null 2>&1; then
                    open -a Firefox "$theme_url" >/dev/null 2>&1 &
                fi
            else
                if [[ -n "$ffDir" && ! -d "$ffDir/firefox" && -x "$ffDir/firefox" ]]; then
                    nohup "$ffDir/firefox" --profile "$profileDir" "$theme_url" </dev/null >/dev/null 2>&1 &
                elif command -v firefox >/dev/null 2>&1; then
                    nohup firefox --profile "$profileDir" "$theme_url" </dev/null >/dev/null 2>&1 &
                elif command -v flatpak >/dev/null 2>&1 && flatpak info org.mozilla.firefox >/dev/null 2>&1; then
                    nohup flatpak run org.mozilla.firefox --profile "$profileDir" "$theme_url" </dev/null >/dev/null 2>&1 &
                elif command -v xdg-open >/dev/null 2>&1; then
                    nohup xdg-open "$theme_url" </dev/null >/dev/null 2>&1 &
                else
                    echo "Could not launch Firefox automatically. Please open the URL above in Firefox."
                fi
            fi
        fi
    fi
fi

# ------------------------------------------------------------------------------
# OPTION 2: UNINSTALL CUSTOMIZATIONS
# ------------------------------------------------------------------------------
if [ "$menu_choice" = "2" ]; then
    echo -e "\n=========================================================="
    echo "              PERFORMING UNINSTALLATION...                "
    echo "=========================================================="

    total_steps=1 # Finalizing & cache clear
    if [ "$uninstall_autoconfig" = true ]; then
        total_steps=$((total_steps + 1))
    fi
    if [ "$uninstall_css" = true ]; then
        total_steps=$((total_steps + 1))
    fi
    current_step=0

    # 1. Remove fx-autoconfig & Second Sidebar files (if selected)
    if [ "$uninstall_autoconfig" = true ]; then
        current_step=$((current_step + 1))
        echo -e "\n[${current_step}/${total_steps}] Removing fx-autoconfig & Second Sidebar files..."

        remove_from_install_dir "$ffDir/config.js"
        remove_from_install_dir "$ffDir/defaults/pref/config-prefs.js"

        if [ -d "$chromeDir/utils" ]; then
            rm -rf "$chromeDir/utils"
            echo "    -> Removed: $chromeDir/utils"
        fi

        jsDir="${chromeDir}/JS"
        if [ -d "$jsDir" ]; then
            if [ -f "$jsDir/second_sidebar.uc.mjs" ]; then
                rm -f "$jsDir/second_sidebar.uc.mjs"
                echo "    -> Removed: $jsDir/second_sidebar.uc.mjs"
            fi
            if [ -d "$jsDir/second_sidebar" ]; then
                rm -rf "$jsDir/second_sidebar"
                echo "    -> Removed: $jsDir/second_sidebar"
            fi

            if [ -z "$(ls -A "$jsDir")" ]; then
                rm -rf "$jsDir"
                echo "    -> Removed empty JS folder: $jsDir"
            fi
        fi
    fi

    # 2. Remove custom CSS & user.js files (if selected)
    if [ "$uninstall_css" = true ]; then
        current_step=$((current_step + 1))
        echo -e "\n[${current_step}/${total_steps}] Removing custom CSS & user.js files..."

        if [ -f "$profileDir/user.js" ]; then
            rm -f "$profileDir/user.js"
            echo "    -> Removed: $profileDir/user.js"
        fi

        if [ -d "$chromeDir/components" ]; then
            rm -rf "$chromeDir/components"
            echo "    -> Removed: $chromeDir/components"
        fi

        if [ -d "$chromeDir/icons" ]; then
            rm -rf "$chromeDir/icons"
            echo "    -> Removed: $chromeDir/icons"
        fi

        if [ -d "$chromeDir/imgs" ]; then
            rm -rf "$chromeDir/imgs"
            echo "    -> Removed: $chromeDir/imgs"
        fi

        if [ -f "$chromeDir/userChrome.css" ]; then
            rm -f "$chromeDir/userChrome.css"
            echo "    -> Removed: $chromeDir/userChrome.css"
        fi
        if [ -f "$chromeDir/userContent.css" ]; then
            rm -f "$chromeDir/userContent.css"
            echo "    -> Removed: $chromeDir/userContent.css"
        fi
    fi

    # 3. Clear startup cache automatically
    current_step=$((current_step + 1))
    echo -e "\n[${current_step}/${total_steps}] Finalizing uninstallation..."
    startupCache="${profileDir}/startupCache"
    if [ -d "$startupCache" ]; then
        rm -rf "$startupCache"
        echo "    -> Cleared Firefox startup cache automatically."
    fi
    echo "    -> Selected customizations successfully removed."

    # SUCCESS MESSAGE
    echo "=========================================================="
    echo -e "\033[1;32m           UNINSTALLATION COMPLETED SUCCESSFULLY!         \033[0m"
    echo "=========================================================="
    echo "To apply changes:"
    echo "1. Launch Firefox."
    if [ "$uninstall_autoconfig" = true ] && [ "$uninstall_css" = true ]; then
        echo "2. Firefox is completely clean and restored to its original state."
    elif [ "$uninstall_autoconfig" = true ]; then
        echo "2. fx-autoconfig & Second Sidebar have been removed (CSS & user.js kept)."
    elif [ "$uninstall_css" = true ]; then
        echo "2. Custom CSS & user.js have been removed (fx-autoconfig & Second Sidebar kept)."
    fi
    echo "=========================================================="
fi
