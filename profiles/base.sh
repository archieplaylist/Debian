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

apply_profile_base() {
    _configure_backports_repo

    log_info "Installing base CLI packages..."
    apt_install \
        ca-certificates \
        curl \
        wget \
        git \
        vim \
        tmux \
        htop \
        gnupg \
        sudo \
        bash-completion \
        unzip \
        less \
        procps \
        lsof

    # Configure systemd-timesyncd if systemd is present
    if [[ -d /etc/systemd ]]; then
        apt_install systemd-timesyncd
        enable_service systemd-timesyncd
    fi

    # Cap journald disk usage to 500M
    cat <<'EOF' | write_file_content "/etc/systemd/journald.conf.d/50-size.conf" 0644
[Journal]
SystemMaxUse=500M
MaxRetentionSec=1month
EOF

    # Configure zram swap if selected
    if [[ "${SWAP_MODE:-zram}" == "zram" ]]; then
        log_info "Configuring zram swap..."
        apt_install zram-tools
        cat <<'EOF' | write_file_content "/etc/default/zramswap" 0644
ALGO=zstd
PERCENT=50
PRIORITY=100
EOF
        enable_service zramswap
    fi
}
