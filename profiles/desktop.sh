#!/usr/bin/env bash
# Desktop profile: GNOME / KDE Plasma / XFCE, PipeWire audio, GPU drivers, and Flatpak + Flathub.

_detect_gpu_vendor() {
    if [[ "${GPU_DRIVER:-auto}" != "auto" ]]; then
        printf '%s' "$GPU_DRIVER"
        return 0
    fi
    if command -v lspci >/dev/null 2>&1; then
        local pci_info
        pci_info="$(lspci | grep -iE 'vga|3d|display' || true)"
        if grep -qi 'nvidia' <<< "$pci_info"; then
            printf 'nvidia'
            return 0
        elif grep -qiE 'amd|ati|radeon' <<< "$pci_info"; then
            printf 'amd'
            return 0
        elif grep -qi 'intel' <<< "$pci_info"; then
            printf 'intel'
            return 0
        fi
    fi
    printf 'none'
}

apply_profile_desktop() {
    local de="${DESKTOP_ENV:-gnome}"
    [[ "$de" == "none" ]] && de="gnome"

    log_info "Installing desktop environment: ${de}..."

    # Core audio, networking, realtime scheduling, virtual filesystems, fonts
    apt_install \
        network-manager \
        rtkit \
        gvfs \
        udisks2 \
        pipewire \
        pipewire-audio \
        pipewire-pulse \
        wireplumber \
        fonts-noto \
        fonts-dejavu \
        xdg-utils

    enable_service NetworkManager

    # Bare-metal power & thermal management (skipped inside VMs)
    if ! is_vm_guest; then
        log_info "Installing power-profiles-daemon for CPU governor management..."
        apt_install power-profiles-daemon
        enable_service power-profiles-daemon

        if [[ -r /proc/cpuinfo ]] && grep -qi 'GenuineIntel' /proc/cpuinfo; then
            log_info "Intel CPU detected — installing and enabling thermald..."
            apt_install thermald
            enable_service thermald
        fi
    fi

    # Laptop lid switch tuning (suspend on battery, ignore on AC power)
    if [[ "${ENABLE_LAPTOP:-false}" == "true" ]]; then
        log_info "Applying laptop lid-switch logind configuration..."
        cat <<'EOF' | write_file_content "/etc/systemd/logind.conf.d/99-laptop.conf" 0644
[Login]
HandleLidSwitch=suspend
HandleLidSwitchExternalPower=ignore
EOF
    fi

    local -a flatpak_de_pkgs=()
    case "$de" in
        gnome)
            apt_install_with_recommends gnome-core gdm3
            enable_service gdm3
            flatpak_de_pkgs=(gnome-software gnome-software-plugin-flatpak)
            ;;
        kde)
            apt_install_with_recommends kde-standard sddm
            enable_service sddm
            flatpak_de_pkgs=(plasma-discover plasma-discover-backend-flatpak)
            ;;
        xfce)
            apt_install_with_recommends xfce4 xfce4-goodies lightdm
            enable_service lightdm
            ;;
        *)
            die "Unsupported DESKTOP_ENV: $de"
            ;;
    esac

    # GPU drivers & non-free firmware
    local vendor
    vendor="$(_detect_gpu_vendor)"
    log_info "Configuring GPU drivers (resolved vendor: ${vendor})..."
    case "$vendor" in
        intel)
            apt_install mesa-vulkan-drivers intel-media-va-driver firmware-misc-nonfree
            ;;
        amd)
            apt_install mesa-vulkan-drivers libgl1-mesa-dri firmware-amd-graphics
            ;;
        nvidia)
            apt_install nvidia-driver firmware-misc-nonfree
            ;;
        none)
            log_info "Skipping GPU-specific driver installation."
            ;;
    esac

    # Flatpak + Flathub
    if [[ "${INSTALL_FLATPAK:-true}" == "true" ]]; then
        log_info "Installing Flatpak and configuring Flathub..."
        apt_install flatpak "${flatpak_de_pkgs[@]}"
        run_cmd flatpak remote-add --if-not-exists flathub https://dl.flathub.org/repo/flathub.flatpakrepo
    fi
}
