#!/usr/bin/env bash
# Desktop profile: GNOME / KDE Plasma / XFCE, PipeWire audio, GPU drivers, latest Firefox, AppImage runtime, and Flatpak + Flathub.

_install_appimage_support() {
    log_info "Installing AppImage runtime support (FUSE 2 library + fuse3)..."
    local -a pkgs=(fuse3)

    if [[ "${DRY_RUN:-false}" == "true" ]]; then
        pkgs+=(libfuse2t64)
    else
        apt_update_once
        if apt-cache show libfuse2t64 >/dev/null 2>&1; then
            pkgs+=(libfuse2t64)
        else
            pkgs+=(libfuse2)
        fi
    fi

    apt_install "${pkgs[@]}"
}

_install_firefox_mozilla() {
    case "${DEBIAN_ARCH:-amd64}" in
        amd64|arm64|i386) ;;
        *)
            log_warn "Skipping Mozilla APT Firefox installation on unsupported architecture: ${DEBIAN_ARCH}"
            return 0
            ;;
    esac

    log_info "Configuring official Mozilla APT repository and installing latest Firefox..."
    apt_install ca-certificates curl gpg

    run_cmd install -m 0755 -d /etc/apt/keyrings
    if [[ "${DRY_RUN:-false}" == "true" ]]; then
        log_info "[DRY-RUN] curl -fsSL https://packages.mozilla.org/apt/repo-signing-key.gpg | gpg --dearmor --yes -o /etc/apt/keyrings/packages.mozilla.org.gpg"
    else
        curl -fsSL https://packages.mozilla.org/apt/repo-signing-key.gpg \
            | gpg --dearmor --yes -o /etc/apt/keyrings/packages.mozilla.org.gpg
        chmod a+r /etc/apt/keyrings/packages.mozilla.org.gpg
    fi

    cat <<'EOF' | write_file_content "/etc/apt/sources.list.d/mozilla.sources" 0644
Types: deb
URIs: https://packages.mozilla.org/apt
Suites: mozilla
Components: main
Signed-By: /etc/apt/keyrings/packages.mozilla.org.gpg
EOF

    cat <<'EOF' | write_file_content "/etc/apt/preferences.d/mozilla" 0644
Package: firefox*
Pin: origin packages.mozilla.org
Pin-Priority: 1000
EOF

    unset _APT_UPDATED
    apt_install firefox

    # Remove Debian's older firefox-esr if pulled in by desktop metapackages
    if [[ "${DRY_RUN:-false}" == "true" ]]; then
        log_info "[DRY-RUN] apt-get purge -y firefox-esr (if installed)"
    elif dpkg -s firefox-esr >/dev/null 2>&1; then
        log_info "Removing duplicate Debian firefox-esr package..."
        run_cmd env DEBIAN_FRONTEND=noninteractive apt-get purge -y firefox-esr
    fi
}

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
            apt_install gnome-core gdm3
            enable_service gdm3
            flatpak_de_pkgs=(gnome-software gnome-software-plugin-flatpak)
            ;;
        kde)
            apt_install kde-standard sddm
            enable_service sddm
            flatpak_de_pkgs=(plasma-discover plasma-discover-backend-flatpak)
            ;;
        xfce)
            apt_install xfce4 xfce4-goodies lightdm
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

    # Latest Firefox from Mozilla's official APT repository
    _install_firefox_mozilla

    # AppImage runtime support (libfuse2t64/libfuse2 + fuse3)
    _install_appimage_support

    # Flatpak + Flathub
    if [[ "${INSTALL_FLATPAK:-true}" == "true" ]]; then
        log_info "Installing Flatpak and configuring Flathub..."
        apt_install flatpak "${flatpak_de_pkgs[@]}"
        run_cmd flatpak remote-add --if-not-exists flathub https://dl.flathub.org/repo/flathub.flatpakrepo
    fi
}
