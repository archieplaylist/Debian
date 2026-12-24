#!/usr/bin/env bash
# Server profile: hardened SSH, UFW firewall, fail2ban, unattended-upgrades, optional rootless containers.

apply_profile_server() {
    log_info "Installing server security & operations packages..."
    apt_install \
        openssh-server \
        ufw \
        fail2ban \
        unattended-upgrades \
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
KbdInteractiveAuthentication no
X11Forwarding no
MaxAuthTries 4
ClientAliveInterval 300
ClientAliveCountMax 2
EOF
    enable_service ssh

    # UFW firewall defaults (allow SSH before enabling; stage cleanly for chroot/offline boots)
    log_info "Configuring UFW firewall rules..."
    run_cmd ufw default deny incoming
    run_cmd ufw default allow outgoing
    run_cmd ufw allow OpenSSH
    if [[ "${DRY_RUN:-false}" == "true" ]]; then
        log_info "[DRY-RUN] Set ENABLED=yes in /etc/ufw/ufw.conf"
        log_info "[DRY-RUN] ufw --force enable"
    else
        if [[ -f /etc/ufw/ufw.conf ]]; then
            if grep -q '^ENABLED=' /etc/ufw/ufw.conf; then
                sed -i 's/^ENABLED=.*/ENABLED=yes/' /etc/ufw/ufw.conf
            else
                printf 'ENABLED=yes\n' >> /etc/ufw/ufw.conf
            fi
        fi
        if is_live_systemd; then
            ufw --force enable || log_warn "UFW could not be enabled in this environment (e.g. container)."
        else
            log_debug "Skipping 'ufw --force enable' outside live systemd; ENABLED=yes and ufw.service are staged for boot."
        fi
    fi
    enable_service ufw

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

    # Optional container runtime (shared official rootless Docker CE or Podman)
    install_container_runtime
}
