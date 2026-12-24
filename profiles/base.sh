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
        bookworm|trixie|stable|oldstable)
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

_install_yt_helper() {
    log_info "Installing yt helper script to /usr/local/bin/yt..."
    cat <<'EOF' | write_file_content "/usr/local/bin/yt" 0755
#!/usr/bin/env bash
# yt — download video or audio from a URL with yt-dlp.
#   yt <url>     video: best mp4 video + m4a audio (<=1080p) into ~/Downloads
#   yt -a <url>  audio: m4a only, extracted into ~/Downloads
set -euo pipefail

usage() {
    cat <<'USAGE'
Usage:
  yt <url> [yt-dlp args...]     Download best MP4 video (<=1080p) + M4A audio to ~/Downloads
  yt -a <url> [yt-dlp args...]  Download M4A audio only to ~/Downloads
  yt -h | --help                Show this help message
USAGE
}

if [[ $# -eq 0 || "${1:-}" == "-h" || "${1:-}" == "--help" ]]; then
    usage
    exit 0
fi

if ! command -v yt-dlp >/dev/null 2>&1; then
    echo "yt: yt-dlp is not installed (enable the 'media' profile or install yt-dlp)." >&2
    exit 1
fi

if [[ "${1:-}" == "-a" ]]; then
    shift
    if [[ $# -eq 0 ]]; then
        usage >&2
        exit 1
    fi
    yt-dlp -f "bestaudio[ext=m4a]/bestaudio" -x --audio-format m4a -P "$HOME/Downloads" "$@"
else
    yt-dlp -f "bestvideo[height<=1080][ext=mp4]+bestaudio[ext=m4a]/best[height<=1080][ext=mp4]/best[height<=1080]" -P "$HOME/Downloads" "$@"
fi
EOF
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
		fastfetch

    _install_yt_helper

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

    # Periodic browser & thumbnail cache cleanup via systemd-tmpfiles
    cat <<'EOF' | write_file_content "/etc/tmpfiles.d/99-cache-cleanup.conf" 0644
e /home/*/.cache/mozilla/firefox/*/cache2 - - - 7d
e /home/*/.cache/chromium/*/Cache - - - 7d
e /home/*/.cache/thumbnails - - - 30d
EOF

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
        apt_install qemu-guest-agent spice-vdagent
        enable_service qemu-guest-agent
        enable_service spice-vdagentd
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
    if [[ "${DRY_RUN:-false}" == "true" ]]; then
        log_info "[DRY-RUN] sysctl --system"
    elif command -v sysctl >/dev/null 2>&1 && [[ -w /proc/sys/vm/swappiness ]]; then
        sysctl --system >/dev/null 2>&1 || log_warn "Could not reload sysctl immediately (may be in container/chroot)."
    fi

    # Optional newer kernel from Debian Backports
    if [[ "${USE_BACKPORTS_KERNEL:-false}" == "true" && "${ENABLE_BACKPORTS:-true}" == "true" ]]; then
        local codename="${DEBIAN_RELEASE:-trixie}"
        if [[ -r /etc/os-release ]]; then
            local detected
            detected="$(awk -F= '/^VERSION_CODENAME=/{gsub(/"/,"",$2); print $2}' /etc/os-release || true)"
            [[ -n "$detected" ]] && codename="$detected"
        fi
        case "$codename" in
            bookworm|trixie|stable|oldstable)
                log_info "Installing newer kernel from ${codename}-backports..."
                apt_update_once
                run_cmd env DEBIAN_FRONTEND=noninteractive apt-get install -y \
                    -t "${codename}-backports" "linux-image-${DEBIAN_ARCH}"
                ;;
        esac
    fi
}
