#!/usr/bin/env bash
# Server profile: hardened SSH, UFW firewall, fail2ban, unattended-upgrades, optional containers.

apply_profile_server() {
    log_info "Installing server security & operations packages..."
    apt_install \
        openssh-server \
        ufw \
        fail2ban \
        apt-listchanges

    # SSH hardening drop-in
    local pass_auth="yes"
    if [[ "${SSH_PASSWORD_AUTH:-false}" == "false" && -n "${SSH_AUTHORIZED_KEYS:-}" ]]; then
        pass_auth="no"
    elif [[ "${SSH_PASSWORD_AUTH:-false}" == "false" ]]; then
        log_warn "SSH_PASSWORD_AUTH=false but SSH_AUTHORIZED_KEYS is empty; keeping PasswordAuthentication=yes to prevent lockout."
    fi

    cat <<EOF | write_file_content "/etc/ssh/sshd_config.d/99-hardening.conf" 0644
# Managed by Debian Installation Suite
PermitRootLogin no
PasswordAuthentication ${pass_auth}
PubkeyAuthentication yes
ChallengeResponseAuthentication no
X11Forwarding no
MaxAuthTries 4
ClientAliveInterval 300
ClientAliveCountMax 2
EOF
    enable_service ssh

    # UFW firewall defaults (allow SSH before enabling)
    log_info "Configuring UFW firewall rules..."
    run_cmd ufw default deny incoming
    run_cmd ufw default allow outgoing
    run_cmd ufw allow OpenSSH
    if [[ "${DRY_RUN:-false}" == "true" ]]; then
        log_info "[DRY-RUN] ufw --force enable"
    elif [[ -d /run/systemd/system ]]; then
        ufw --force enable || log_warn "UFW could not be enabled in this environment (e.g. container/chroot)."
    else
        log_debug "Skipping 'ufw --force enable' outside active systemd; rules are staged."
    fi

    # fail2ban sshd jail
    cat <<'EOF' | write_file_content "/etc/fail2ban/jail.d/sshd-local.conf" 0644
[sshd]
enabled = true
backend = systemd
maxretry = 5
bantime = 1h
findtime = 10m
EOF
    enable_service fail2ban

    # Unattended security upgrades
    cat <<'EOF' | write_file_content "/etc/apt/apt.conf.d/20auto-upgrades" 0644
APT::Periodic::Update-Package-Lists "1";
APT::Periodic::Unattended-Upgrade "1";
APT::Periodic::AutocleanInterval "7";
EOF

    # Optional container runtime
    _install_container_runtime_if_needed
}

_install_container_runtime_if_needed() {
    if [[ "${CONTAINER_RUNTIME:-none}" == "docker" ]] && is_profile_enabled "dev"; then
        log_info "Deferring Docker installation to dev profile (official Docker CE rootless)."
        return 0
    fi
    case "${CONTAINER_RUNTIME:-none}" in
        docker)
            log_info "Installing Docker Engine (docker.io)..."
            apt_install docker.io docker-compose
            enable_service docker
            if [[ -n "${USERNAME:-}" ]] && id -u "${USERNAME}" >/dev/null 2>&1; then
                run_cmd usermod -aG docker "${USERNAME}"
            fi
            ;;
        podman)
            log_info "Installing Podman..."
            apt_install podman podman-compose uidmap slirp4netns fuse-overlayfs
            ;;
        none|"") ;;
    esac
}
