#!/usr/bin/env bash
# Work profile: Chromium, DBeaver Community (official APT repo), FileZilla, and Remmina (RDP/VNC/Secret).

_install_dbeaver() {
    case "${DEBIAN_ARCH:-amd64}" in
        amd64|arm64) ;;
        *)
            log_warn "Skipping DBeaver CE installation on unsupported architecture: ${DEBIAN_ARCH}"
            return 0
            ;;
    esac

    log_info "Configuring official DBeaver APT repository and installing DBeaver Community..."
    apt_install ca-certificates curl gpg

    run_cmd install -m 0755 -d /etc/apt/keyrings
    if [[ "${DRY_RUN:-false}" == "true" ]]; then
        log_info "[DRY-RUN] curl -fsSL https://dbeaver.io/debs/dbeaver.gpg.key | gpg --dearmor --yes -o /etc/apt/keyrings/dbeaver.gpg"
    else
        curl -fsSL https://dbeaver.io/debs/dbeaver.gpg.key \
            | gpg --dearmor --yes -o /etc/apt/keyrings/dbeaver.gpg
        chmod a+r /etc/apt/keyrings/dbeaver.gpg
    fi

    cat <<'EOF' | write_file_content "/etc/apt/sources.list.d/dbeaver.sources" 0644
Types: deb
URIs: https://dbeaver.io/debs/dbeaver-ce
Suites: /
Signed-By: /etc/apt/keyrings/dbeaver.gpg
EOF

    unset _APT_UPDATED
    apt_install dbeaver-ce
}

apply_profile_work() {
    log_info "Installing work packages (chromium, filezilla, remmina + RDP/VNC/secret plugins)..."
    apt_install \
        chromium \
        filezilla \
        remmina \
        remmina-plugin-rdp \
        remmina-plugin-vnc \
        remmina-plugin-secret

    _install_dbeaver
}
