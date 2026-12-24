#!/usr/bin/env bash
# Gaming & low-latency audio profile (ported from archieplaylist/NixOS).
# Configures 32-bit Vulkan/Mesa, GameMode, Steam, gamescope, MangoHud,
# vm.max_map_count, split_lock_detect=off, and 48kHz/128-quantum PipeWire.

apply_profile_gaming() {
    local -a gaming_pkgs=(gamemode rtkit gamescope mangohud)

    if [[ "${DEBIAN_ARCH:-amd64}" == "amd64" ]]; then
        log_info "Configuring 32-bit (i386) multiarch for Steam/Wine/Proton..."
        run_cmd dpkg --add-architecture i386
        unset _APT_UPDATED
        local -a multiarch_pkgs=(libgl1-mesa-dri:i386 mesa-vulkan-drivers:i386)
        local is_nvidia="false"
        if [[ "${GPU_DRIVER:-auto}" == "nvidia" ]]; then
            is_nvidia="true"
        elif [[ "${GPU_DRIVER:-auto}" == "auto" ]] && command -v lspci >/dev/null 2>&1; then
            if lspci | grep -iE 'vga|3d|display' | grep -qi 'nvidia'; then
                is_nvidia="true"
            fi
        fi
        if [[ "$is_nvidia" == "true" ]]; then
            multiarch_pkgs+=(nvidia-driver-libs:i386)
        fi
        apt_install "${multiarch_pkgs[@]}"
        gaming_pkgs+=(steam-installer)
    else
        log_warn "Skipping i386 multiarch and steam-installer on architecture '${DEBIAN_ARCH:-arm64}' (amd64 only)."
    fi

    log_info "Installing gaming packages (${gaming_pkgs[*]})..."
    apt_install "${gaming_pkgs[@]}"

    # GameMode config: renice -5 + switch power-profiles-daemon to performance
    cat <<'EOF' | write_file_content "/etc/gamemode.ini" 0644
[general]
renice=-5

[custom]
start=powerprofilesctl set performance
end=powerprofilesctl set balanced
EOF

    if [[ -n "${USERNAME:-}" ]] && id -u "${USERNAME}" >/dev/null 2>&1; then
        if getent group gamemode >/dev/null 2>&1; then
            run_cmd usermod -aG gamemode "${USERNAME}"
        fi
        if getent group input >/dev/null 2>&1; then
            run_cmd usermod -aG input "${USERNAME}"
        fi
    fi

    # High vm.max_map_count for Steam/Proton/modern games
    log_info "Setting vm.max_map_count = 1048576..."
    cat <<'EOF' | write_file_content "/etc/sysctl.d/99-gaming.conf" 0644
# Required by many Proton/Wine and modern Linux games
vm.max_map_count = 1048576
EOF
    apply_sysctl_live

    # Disable split-lock detection penalty in GRUB (matches NixOS split_lock_detect=off)
    log_info "Adding split_lock_detect=off kernel parameter via GRUB drop-in..."
    cat <<'EOF' | write_file_content "/etc/default/grub.d/99-gaming.cfg" 0644
GRUB_CMDLINE_LINUX_DEFAULT="${GRUB_CMDLINE_LINUX_DEFAULT} split_lock_detect=off"
EOF
    if [[ "${DRY_RUN:-false}" == "true" ]]; then
        log_info "[DRY-RUN] update-grub"
    elif command -v update-grub >/dev/null 2>&1 && [[ -d /boot/grub ]]; then
        update-grub || log_warn "update-grub failed; run 'sudo update-grub' manually."
    fi

    # Low-latency 48kHz / 128-quantum PipeWire & WirePlumber drop-ins
    log_info "Configuring low-latency PipeWire & WirePlumber audio (48kHz / 128 quantum)..."
    cat <<'EOF' | write_file_content "/etc/pipewire/pipewire.conf.d/99-lowlatency.conf" 0644
context.properties = {
    default.clock.rate = 48000
    default.clock.quantum = 128
    default.clock.min-quantum = 64
    default.clock.max-quantum = 512
}
EOF

    cat <<'EOF' | write_file_content "/etc/wireplumber/wireplumber.conf.d/99-lowlatency.conf" 0644
monitor.alsa.rules = [
  {
    matches = [
      { node.name = "~alsa_output.*" }
    ]
    actions = {
      update-props = {
        api.alsa.period-size = 128
        api.alsa.headroom = 128
        session.suspend-timeout-seconds = 0
      }
    }
  }
]
EOF
}
