#!/usr/bin/env bash
# Base profile: essential CLI utilities, time sync, journald size cap, optional zram swap.

_configure_backports_repo() {
    [[ "${ENABLE_BACKPORTS:-true}" == "true" ]] || return 0

    local codename="${DEBIAN_RELEASE:-trixie}"
    if [[ -r /etc/os-release ]]; then
        local detected
        detected="$(awk -F= '/^VERSION_CODENAME=/{gsub(/"/,"",$2); print $2}' /etc/os-release || true)"
        [[ -n "$detected" ]] && codename="$detected"
    fi

    case "$codename" in
        trixie|stable)
            log_info "Enabling Debian Backports repository (${codename}-backports)..."
            cat <<EOF | write_file_content "/etc/apt/sources.list.d/debian-backports.sources" 0644
Types: deb
URIs: ${DEBIAN_MIRROR}
Suites: ${codename}-backports
Components: ${DEBIAN_COMPONENTS}
Signed-By: /usr/share/keyrings/debian-archive-keyring.gpg
EOF
            # Force apt-get update to pick up the new backports repo
            unset _APT_UPDATED
            ;;
        *)
            log_debug "Skipping backports repo for codename '${codename}'."
            ;;
    esac
}

apply_profile_base() {
    _configure_backports_repo

    log_info "Installing base CLI packages..."
    apt_install \
        ca-certificates \
        curl \
        wget \
        git \
        tmux \
        htop \
        gnupg \
        sudo \
        bash-completion \
        unzip \
        less \
        procps \
        lsof \
        util-linux-extra \
        fastfetch

    # Configure systemd-timesyncd if systemd is present
    if [[ -d /etc/systemd ]]; then
        apt_install systemd-timesyncd
        enable_service systemd-timesyncd
    fi

    # Cap journald disk usage (500M max, 1G keep free, 14-day retention)
    cat <<'EOF' | write_file_content "/etc/systemd/journald.conf.d/50-size.conf" 0644
[Journal]
SystemMaxUse=500M
SystemKeepFree=1G
MaxRetentionSec=14day
EOF
    if [[ "${DRY_RUN:-false}" != "true" ]] && is_live_systemd && command -v systemctl >/dev/null 2>&1; then
        systemctl try-reload-or-restart systemd-journald 2>/dev/null || true
    fi

    # Periodic browser & thumbnail cache cleanup via systemd-tmpfiles
    cat <<'EOF' | write_file_content "/etc/tmpfiles.d/99-cache-cleanup.conf" 0644
e /home/*/.cache/mozilla/firefox/*/cache2 - - - 7d
e /home/*/.cache/chromium/*/Cache - - - 7d
e /home/*/.cache/thumbnails - - - 30d
EOF
    if [[ "${DRY_RUN:-false}" != "true" ]] && is_live_systemd && command -v systemd-tmpfiles >/dev/null 2>&1; then
        systemd-tmpfiles --create /etc/tmpfiles.d/99-cache-cleanup.conf 2>/dev/null || true
    fi

    # Early OOM killer (prevents system freeze before kernel OOM triggers)
    log_info "Installing and enabling earlyoom..."
    apt_install earlyoom
    enable_service earlyoom

    # Weekly SSD TRIM timer
    enable_service fstrim.timer

    # Resolve VM guest vs bare metal
    local vm_mode="false"
    if is_vm_guest; then
        vm_mode="true"
        log_info "VM guest environment detected — applying VM-friendly defaults..."
        apt_install qemu-guest-agent
        enable_service qemu-guest-agent
        if is_profile_enabled "desktop"; then
            apt_install spice-vdagent
            enable_service spice-vdagentd
        fi
    fi

    # SMART disk health monitoring on bare metal
    if [[ "${ENABLE_SMARTD:-auto}" == "true" ]] || [[ "${ENABLE_SMARTD:-auto}" == "auto" && "$vm_mode" == "false" ]]; then
        log_info "Installing and enabling smartmontools (smartd)..."
        apt_install smartmontools
        enable_service smartd
    fi

    # Configure zram swap (100% bare metal / 25% VM by default)
    if [[ "${SWAP_MODE:-zram}" == "zram" ]]; then
        local zram_pct="${ZRAM_PERCENT:-auto}"
        if [[ "$zram_pct" == "auto" ]]; then
            if [[ "$vm_mode" == "true" ]]; then
                zram_pct=25
            else
                zram_pct=100
            fi
        fi
        log_info "Configuring zram swap (zstd, ${zram_pct}% RAM)..."
        apt_install zram-tools
        cat <<EOF | write_file_content "/etc/default/zramswap" 0644
ALGO=zstd
PERCENT=${zram_pct}
PRIORITY=100
EOF
        enable_service zramswap
    fi

    # Kernel VM & VFS cache sysctl tuning (from archieplaylist/NixOS)
    local swappiness=10
    [[ "${SWAP_MODE:-zram}" == "zram" ]] && swappiness=180
    log_info "Applying sysctl memory & cache optimizations (vm.swappiness=${swappiness})..."
    cat <<EOF | write_file_content "/etc/sysctl.d/99-debian-optimizations.conf" 0644
# Memory & zram swap tuning
vm.page-cluster = 0
vm.swappiness = ${swappiness}
vm.watermark_boost_factor = 0
vm.watermark_scale_factor = 125
vm.vfs_cache_pressure = 50
EOF
    apply_sysctl_live

    # Optional newer kernel & firmware from Debian Backports
    if [[ "${USE_BACKPORTS_KERNEL:-false}" == "true" && "${ENABLE_BACKPORTS:-true}" == "true" ]]; then
        local codename="${DEBIAN_RELEASE:-trixie}"
        if [[ -r /etc/os-release ]]; then
            local detected
            detected="$(awk -F= '/^VERSION_CODENAME=/{gsub(/"/,"",$2); print $2}' /etc/os-release || true)"
            [[ -n "$detected" ]] && codename="$detected"
        fi
        case "$codename" in
            trixie|stable)
                log_info "Installing newer kernel & firmware from ${codename}-backports..."
                apt_update_once
                local -a bp_pkgs=("linux-image-${DEBIAN_ARCH}" firmware-linux-free)
                if [[ "${DEBIAN_COMPONENTS}" == *"non-free-firmware"* ]]; then
                    bp_pkgs+=(firmware-linux)
                fi
                run_cmd env DEBIAN_FRONTEND=noninteractive apt-get install -y \
                    -t "${codename}-backports" "${bp_pkgs[@]}"
                ;;
        esac
    fi
}
