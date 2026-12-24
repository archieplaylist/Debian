#!/usr/bin/env bash
# Interactive TUI wizard using whiptail with plain-text Bash fallback.

if [[ -n "${_DEBIAN_UI_LOADED:-}" ]]; then
    return 0
fi
readonly _DEBIAN_UI_LOADED=1

_has_whiptail() {
    command -v whiptail >/dev/null 2>&1 && [[ -t 0 && -t 1 ]]
}

_has_python_curses() {
    [[ -t 0 && -t 1 ]] \
        && command -v python3 >/dev/null 2>&1 \
        && [[ -f "${REPO_ROOT}/lib/wizard_tui.py" ]] \
        && python3 -c 'import curses' >/dev/null 2>&1
}

_run_wizard_curses() {
    local tmp_in tmp_out tmp_sec tmp_act
    tmp_in="$(mktemp -t debian-wizard-in.XXXXXX)"
    tmp_out="$(mktemp -t debian-wizard-out.XXXXXX)"
    tmp_sec="$(mktemp -t debian-wizard-sec.XXXXXX)"
    tmp_act="$(mktemp -t debian-wizard-act.XXXXXX)"
    chmod 600 "$tmp_sec"

    # Ensure temporary wizard files (including 0600 secrets) are always removed on crash or signal
    # shellcheck disable=SC2064
    trap "rm -f '${tmp_in}' '${tmp_out}' '${tmp_sec}' '${tmp_act}'" EXIT INT TERM

    save_config_file "$tmp_in" >/dev/null 2>&1 || save_config_file "$tmp_in"

    local rc=0
    python3 "${REPO_ROOT}/lib/wizard_tui.py" \
        --in-conf "$tmp_in" \
        --out-conf "$tmp_out" \
        --out-secrets "$tmp_sec" \
        --out-action "$tmp_act" \
        --hosts-dir "${REPO_ROOT}/hosts" \
        --dry-run "${DRY_RUN:-false}" || rc=$?

    WIZARD_NEXT_CMD="exit"
    if (( rc == 0 )) && [[ -s "$tmp_out" ]]; then
        _parse_kv_file "$tmp_out" "config"
        if [[ -s "$tmp_sec" ]]; then
            _parse_kv_file "$tmp_sec" "secrets"
            export USER_PASSWORD_HASH="${USER_PASSWORD_HASH:-}"
            export ROOT_PASSWORD_HASH="${ROOT_PASSWORD_HASH:-}"
            LUKS_PASSPHRASE="${LUKS_PASSPHRASE:-}"
        fi
        if [[ -f "$tmp_act" ]]; then
            local line
            while IFS= read -r line || [[ -n "$line" ]]; do
                case "$line" in
                    ACTION=*)  WIZARD_NEXT_CMD="${line#ACTION=}" ;;
                    DRY_RUN=*) DRY_RUN="${line#DRY_RUN=}"; export DRY_RUN ;;
                esac
            done < "$tmp_act"
        fi
    fi

    rm -f "$tmp_in" "$tmp_out" "$tmp_sec" "$tmp_act"
    trap - EXIT INT TERM
}

ui_input() {
    local title="$1"
    local prompt="$2"
    local default_val="${3:-}"
    local result=""

    if _has_whiptail; then
        result="$(whiptail --title "$title" --inputbox "$prompt" 10 68 "$default_val" 3>&1 1>&2 2>&3)" || return 1
    else
        if [[ -n "$default_val" ]]; then
            read -r -p "${prompt} [${default_val}]: " result
            [[ -z "$result" ]] && result="$default_val"
        else
            read -r -p "${prompt} " result
        fi
    fi
    printf '%s' "$result"
}

ui_yesno() {
    local title="$1"
    local prompt="$2"
    local default_yes="${3:-true}"

    if _has_whiptail; then
        if [[ "$default_yes" == "true" ]]; then
            whiptail --title "$title" --yesno "$prompt" 10 68
        else
            whiptail --title "$title" --defaultno --yesno "$prompt" 10 68
        fi
        return $?
    else
        local hint="y/N"
        [[ "$default_yes" == "true" ]] && hint="Y/n"
        local ans
        read -r -p "${prompt} [${hint}]: " ans
        if [[ -z "$ans" ]]; then
            [[ "$default_yes" == "true" ]]
            return $?
        fi
        [[ "$ans" =~ ^[Yy]([Ee][Ss])?$ ]]
    fi
}

ui_menu() {
    local title="$1"
    local prompt="$2"
    shift 2
    # Remaining args: tag desc tag desc ...
    local result=""

    if _has_whiptail; then
        result="$(whiptail --title "$title" --menu "$prompt" 18 72 8 "$@" 3>&1 1>&2 2>&3)" || return 1
        printf '%s' "$result"
    else
        echo "" >&2
        echo "=== ${title}: ${prompt} ===" >&2
        local -a tags=()
        local idx=1
        while (( $# >= 2 )); do
            tags+=("$1")
            printf '  %d) %-14s - %s\n' "$idx" "$1" "$2" >&2
            shift 2
            idx=$((idx + 1))
        done
        local choice
        while true; do
            read -r -p "Select [1-${#tags[@]}] (default 1): " choice
            [[ -z "$choice" ]] && choice=1
            if [[ "$choice" =~ ^[0-9]+$ ]] && (( choice >= 1 && choice <= ${#tags[@]} )); then
                printf '%s' "${tags[$((choice - 1))]}"
                return 0
            fi
            echo "Invalid choice." >&2
        done
    fi
}

ui_checklist() {
    local title="$1"
    local prompt="$2"
    shift 2
    # Remaining args: tag desc ON|OFF ...
    local result=""

    if _has_whiptail; then
        result="$(whiptail --title "$title" --checklist "$prompt" 18 74 8 "$@" 3>&1 1>&2 2>&3)" || return 1
        # whiptail returns space-separated quoted tags: "base" "server"
        result="${result//\"/}"
        result="${result// /,}"
        printf '%s' "$result"
    else
        echo "" >&2
        echo "=== ${title}: ${prompt} ===" >&2
        local -a selected=()
        while (( $# >= 3 )); do
            local tag="$1" desc="$2" state="$3"
            shift 3
            local def_bool="false"
            [[ "$state" == "ON" ]] && def_bool="true"
            if ui_yesno "$title" "Enable ${tag} (${desc})?" "$def_bool"; then
                selected+=("$tag")
            fi
        done
        local IFS=','
        printf '%s' "${selected[*]}"
    fi
}

_run_wizard_legacy() {
    log_info "Starting Debian Installation Suite interactive wizard (whiptail/bash fallback)..."

    # Optional host preset selection
    local -a host_menu_items=("none" "Custom configuration (no host preset)")
    local hf hname
    for hf in "${REPO_ROOT}"/hosts/*.conf; do
        if [[ -f "$hf" ]]; then
            hname="$(basename "$hf" .conf)"
            host_menu_items+=("$hname" "Load hosts/${hname}.conf preset")
        fi
    done
    if (( ${#host_menu_items[@]} > 2 )); then
        local chosen_host
        chosen_host="$(ui_menu "Host Preset" "Optionally start from a host preset:" "${host_menu_items[@]}")"
        if [[ -n "$chosen_host" && "$chosen_host" != "none" ]]; then
            _parse_kv_file "${REPO_ROOT}/hosts/${chosen_host}.conf" "config"
        fi
    fi

    DEBIAN_RELEASE="$(ui_menu "Debian Release" "Choose target Debian release:" \
        "trixie"   "Debian 13 (stable - recommended)" \
        "forky"    "Debian testing" \
        "sid"      "Debian unstable")"

    if [[ "$DEBIAN_RELEASE" == "trixie" ]]; then
        if ui_yesno "Backports Repository" "Enable Debian Backports (${DEBIAN_RELEASE}-backports)?" "true"; then
            ENABLE_BACKPORTS="true"
            if ui_yesno "Backports Kernel" "Install newer Linux kernel & firmware from ${DEBIAN_RELEASE}-backports (recommended for newer laptops)?" "${USE_BACKPORTS_KERNEL:-false}"; then
                USE_BACKPORTS_KERNEL="true"
            else
                USE_BACKPORTS_KERNEL="false"
            fi
        else
            ENABLE_BACKPORTS="false"
            USE_BACKPORTS_KERNEL="false"
        fi
    else
        ENABLE_BACKPORTS="false"
        USE_BACKPORTS_KERNEL="false"
    fi

    HOSTNAME="$(ui_input "System Identity" "Hostname:" "$HOSTNAME")"
    while true; do
        USERNAME="$(ui_input "User Account" "Primary username (required):" "$USERNAME")"
        if is_valid_username "$USERNAME"; then
            break
        fi
        log_warn "Invalid username '${USERNAME}'. Use lowercase letters, digits, '_' or '-', starting with a letter or '_' (and not 'root')."
    done
    [[ -z "${USER_FULLNAME:-}" ]] && USER_FULLNAME="$USERNAME"
    TIMEZONE="$(ui_input "Localization" "Timezone (e.g. UTC, America/New_York, Asia/Jakarta):" "$TIMEZONE")"
    LOCALE="$(ui_input "Localization" "System locale:" "$LOCALE")"
    KEYMAP="$(ui_input "Localization" "Keyboard layout:" "$KEYMAP")"

    PROFILES="$(ui_checklist "System Profiles" "Select provisioning profiles to enable:" \
        "base"    "Core CLI tools, zram/sysctl, earlyoom, fstrim, journald" "ON" \
        "server"  "SSH hardening, UFW firewall, fail2ban, unattended-upgrades" "OFF" \
        "dev"     "Build tools, VS Code, Node.js, Python, rootless Docker/Podman" "OFF" \
        "desktop" "Desktop environment, PipeWire, GPU drivers, power, Flatpak" "OFF" \
        "gaming"  "GameMode, Steam, gamescope, low-latency PipeWire, i386 Vulkan" "OFF" \
        "media"   "ffmpeg, mpv, VLC, and yt-dlp (GitHub release)" "OFF" \
        "office"  "LibreOffice suite with desktop environment integration" "OFF" \
        "work"    "Chromium, DBeaver CE, FileZilla, Remmina (RDP/VNC)" "OFF")"
    [[ -z "$PROFILES" ]] && PROFILES="base"

    if is_profile_enabled "desktop"; then
        DESKTOP_ENV="$(ui_menu "Desktop Environment" "Choose desktop environment:" \
            "gnome" "GNOME (minimal gnome-core + GDM3)" \
            "kde"   "KDE Plasma (kde-standard + SDDM)" \
            "xfce"  "XFCE (lightweight xfce4 + LightDM)")"

        GPU_DRIVER="$(ui_menu "GPU Drivers" "Select GPU driver / firmware strategy:" \
            "auto"   "Auto-detect via lspci" \
            "intel"  "Intel graphics + VA-API" \
            "amd"    "AMD graphics + non-free firmware" \
            "nvidia" "NVIDIA proprietary driver" \
            "none"   "Skip GPU driver installation")"

        if ui_yesno "Flatpak" "Install Flatpak and configure Flathub?" "true"; then
            INSTALL_FLATPAK="true"
        else
            INSTALL_FLATPAK="false"
        fi

        if ui_yesno "Laptop Power" "Apply laptop lid-switch tuning (suspend on battery, ignore on AC)?" "false"; then
            ENABLE_LAPTOP="true"
        else
            ENABLE_LAPTOP="false"
        fi
    else
        DESKTOP_ENV="none"
    fi

    if is_profile_enabled "server" || is_profile_enabled "dev"; then
        CONTAINER_RUNTIME="$(ui_menu "Container Runtime" "Install a container runtime?" \
            "none"   "None" \
            "docker" "Docker CE (official repo, rootless mode)" \
            "podman" "Podman (rootless-capable)")"
    fi

    BOOT_MODE="$(ui_menu "Boot Firmware" "Firmware / bootloader mode:" \
        "auto" "Auto-detect UEFI vs Legacy BIOS (recommended)" \
        "uefi" "Force UEFI (GPT + GRUB-EFI)" \
        "bios" "Force Legacy BIOS (GPT + bios_grub + GRUB-PC)")"

    if [[ "$BOOT_MODE" != "bios" ]]; then
        if ui_yesno "UEFI Secure Boot" "Install signed shim + GRUB for UEFI Secure Boot?" "${ENABLE_SECURE_BOOT:-true}"; then
            ENABLE_SECURE_BOOT="true"
        else
            ENABLE_SECURE_BOOT="false"
        fi
    fi

    FILESYSTEM="$(ui_menu "Root Filesystem" "Choose root filesystem:" \
        "ext4"  "ext4 (simple, reliable default)" \
        "btrfs" "Btrfs with subvolumes (@, @home, @var-log, @snapshots)" \
        "xfs"   "XFS (high-performance journaling FS)")"

    if ui_yesno "Disk Encryption" "Enable LUKS2 full-disk encryption?" "false"; then
        USE_LUKS="true"
        if ui_yesno "TPM2 Auto-Unlock" "Enable TPM2 auto-unlock for LUKS2 (passphrase remains as fallback)?" "false"; then
            ENABLE_TPM2="true"
        else
            ENABLE_TPM2="false"
        fi
    else
        USE_LUKS="false"
        ENABLE_TPM2="false"
    fi

    if ui_yesno "LVM" "Use LVM (Logical Volume Manager)?" "false"; then
        USE_LVM="true"
    else
        USE_LVM="false"
    fi

    SWAP_MODE="$(ui_menu "Swap Strategy" "Choose swap configuration:" \
        "zram"      "Compressed RAM swap via zram-tools (recommended)" \
        "swapfile"  "Swap file on root filesystem" \
        "partition" "Dedicated swap partition" \
        "none"      "No swap")"

    if [[ "$SWAP_MODE" == "swapfile" || "$SWAP_MODE" == "partition" ]]; then
        SWAP_SIZE="$(ui_input "Swap Size" "Swap size (e.g. 2G, 4G, 8G):" "$SWAP_SIZE")"
    fi

    TARGET_DISK="$(ui_input "Target Disk (Optional)" "Target disk for from-scratch install (e.g. /dev/vda, leave empty if only generating preseed/post-install):" "$TARGET_DISK")"

    if ui_yesno "Save Configuration" "Save this configuration to a .conf file?" "true"; then
        local out_conf
        out_conf="$(ui_input "Save Path" "Path to save config file:" "./config/custom.conf")"
        save_config_file "$out_conf"
    fi

    local next_action
    next_action="$(ui_menu "Next Action" "What would you like to do now?" \
        "exit"         "Exit wizard (use saved config later)" \
        "preseed"      "Generate preseed.cfg now" \
        "post-install" "Run post-install provisioning on this machine" \
        "install"      "Run from-scratch disk installer now")"

    WIZARD_NEXT_CMD="$next_action"
}

run_wizard() {
    WIZARD_NEXT_CMD="exit"
    if _has_python_curses; then
        _run_wizard_curses
    else
        _run_wizard_legacy
    fi
}
