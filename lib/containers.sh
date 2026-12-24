#!/usr/bin/env bash
# Shared container runtime installer (official Docker CE in rootless mode, or Podman).
# Used by both server and dev profiles with idempotency guarding.

if [[ -n "${_DEBIAN_CONTAINERS_LOADED:-}" ]]; then
    return 0
fi
readonly _DEBIAN_CONTAINERS_LOADED=1

_CONTAINER_RUNTIME_APPLIED="${_CONTAINER_RUNTIME_APPLIED:-false}"

_install_docker_ce_rootless() {
    case "${DEBIAN_ARCH:-amd64}" in
        amd64|arm64) ;;
        *)
            log_warn "Skipping official Docker CE installation on unsupported architecture: ${DEBIAN_ARCH}"
            return 0
            ;;
    esac

    log_info "Installing Docker Engine from the official Docker APT repository (rootless mode)..."
    apt_install ca-certificates curl uidmap dbus-user-session slirp4netns

    # Remove conflicting unofficial Debian Docker packages if present
    local -a conflicts=(docker.io docker-doc docker-compose podman-docker containerd runc)
    local -a to_remove=()
    local pkg
    for pkg in "${conflicts[@]}"; do
        if dpkg -s "$pkg" >/dev/null 2>&1; then
            to_remove+=("$pkg")
        fi
    done
    if (( ${#to_remove[@]} > 0 )); then
        log_info "Removing conflicting package(s): ${to_remove[*]}"
        run_cmd env DEBIAN_FRONTEND=noninteractive apt-get remove -y "${to_remove[@]}"
    fi

    download_apt_key "https://download.docker.com/linux/debian/gpg" "/etc/apt/keyrings/docker.asc" "raw"

    local codename="${DEBIAN_RELEASE:-trixie}"
    if [[ -r /etc/os-release ]]; then
        local detected
        detected="$(awk -F= '/^VERSION_CODENAME=/{gsub(/"/,"",$2); print $2}' /etc/os-release || true)"
        [[ -n "$detected" ]] && codename="$detected"
    fi
    case "$codename" in
        trixie) ;;
        *)
            log_warn "Docker official repo does not publish suite '${codename}'; falling back to 'trixie'."
            codename="trixie"
            ;;
    esac

    local arch
    arch="$(dpkg --print-architecture 2>/dev/null || printf '%s' "${DEBIAN_ARCH:-amd64}")"

    cat <<EOF | write_file_content "/etc/apt/sources.list.d/docker.sources" 0644
Types: deb
URIs: https://download.docker.com/linux/debian
Suites: ${codename}
Components: stable
Architectures: ${arch}
Signed-By: /etc/apt/keyrings/docker.asc
EOF

    unset _APT_UPDATED
    apt_install \
        docker-ce \
        docker-ce-cli \
        containerd.io \
        docker-buildx-plugin \
        docker-compose-plugin \
        docker-ce-rootless-extras

    # Disable system-wide Docker daemon per official rootless documentation
    log_info "Disabling system-wide docker.service and docker.socket for rootless mode..."
    if [[ "${DRY_RUN:-false}" == "true" ]]; then
        log_info "[DRY-RUN] systemctl disable --now docker.service docker.socket && rm -f /var/run/docker.sock"
    elif command -v systemctl >/dev/null 2>&1; then
        if is_live_systemd; then
            systemctl disable --now docker.service docker.socket 2>/dev/null || true
        else
            systemctl disable docker.service docker.socket 2>/dev/null || true
        fi
        rm -f /var/run/docker.sock
    fi

    # Allow rootless containers to bind privileged ports (e.g. 80/443)
    log_info "Allowing unprivileged low-port binding (net.ipv4.ip_unprivileged_port_start = 0)..."
    cat <<'EOF' | write_file_content "/etc/sysctl.d/99-rootless-docker.conf" 0644
# Allow rootless Docker containers to bind privileged ports (e.g. 80/443)
net.ipv4.ip_unprivileged_port_start = 0
EOF
    apply_sysctl_live

    if [[ -z "${USERNAME:-}" ]]; then
        log_warn "Primary user is not set; pass --user <name> or run 'dockerd-rootless-setuptool.sh install' manually as your non-root user."
        return 0
    fi

    if [[ "${DRY_RUN:-false}" != "true" ]] && ! id -u "${USERNAME}" >/dev/null 2>&1; then
        log_warn "Primary user '${USERNAME}' not found; run 'dockerd-rootless-setuptool.sh install' manually as your non-root user."
        return 0
    fi

    # Ensure subordinate UID/GID ranges exist (>= 65536 IDs)
    if [[ "${DRY_RUN:-false}" != "true" ]]; then
        if ! grep -q "^${USERNAME}:" /etc/subuid 2>/dev/null; then
            run_cmd usermod --add-subuids 100000-165535 "${USERNAME}"
        fi
        if ! grep -q "^${USERNAME}:" /etc/subgid 2>/dev/null; then
            run_cmd usermod --add-subgids 100000-165535 "${USERNAME}"
        fi
    fi

    local user_home user_grp
    user_home="$(getent passwd "${USERNAME}" 2>/dev/null | cut -d: -f6 || true)"
    [[ -z "$user_home" ]] && user_home="/home/${USERNAME}"
    user_grp="$(resolve_user_group "${USERNAME}")"

    # Configure PATH and DOCKER_HOST for interactive shells (~/.bashrc)
    local bashrc="${user_home}/.bashrc"
    if [[ "${DRY_RUN:-false}" == "true" ]]; then
        log_info "[DRY-RUN] Configure DOCKER_HOST in ${bashrc} and ${user_home}/.config/environment.d/docker-rootless.conf"
    else
        if [[ ! -f "$bashrc" ]]; then
            touch "$bashrc"
        fi
        if ! grep -q 'DOCKER_HOST=' "$bashrc"; then
            cat <<'EOF' >> "$bashrc"

# Rootless Docker environment
export PATH=/usr/bin:$PATH
export DOCKER_HOST="unix://${XDG_RUNTIME_DIR:-/run/user/$(id -u)}/docker.sock"
EOF
            chown "${USERNAME}:${user_grp}" "$bashrc"
        fi

        # Configure DOCKER_HOST for GUI apps (VS Code) and systemd user services
        local env_dir="${user_home}/.config/environment.d"
        mkdir -p "$env_dir"
        cat <<'EOF' | write_file_content "${env_dir}/docker-rootless.conf" 0644
DOCKER_HOST=unix://${XDG_RUNTIME_DIR}/docker.sock
EOF
        chown -R "${USERNAME}:${user_grp}" "${user_home}/.config"
    fi

    if [[ "${DRY_RUN:-false}" == "true" ]]; then
        log_info "[DRY-RUN] loginctl enable-linger ${USERNAME}"
        log_info "[DRY-RUN] Run dockerd-rootless-setuptool.sh install as ${USERNAME}"
        return 0
    fi

    # Enable systemd user lingering and run rootless setup immediately if live systemd is active
    if is_live_systemd && command -v loginctl >/dev/null 2>&1; then
        loginctl enable-linger "${USERNAME}" || log_warn "Could not enable linger for ${USERNAME}."
        local uid
        uid="$(id -u "${USERNAME}")"
        local runtime_dir="/run/user/${uid}"

        if [[ -S "${runtime_dir}/bus" ]]; then
            log_info "Running dockerd-rootless-setuptool.sh install for ${USERNAME}..."
            if su - "${USERNAME}" -c "export XDG_RUNTIME_DIR='${runtime_dir}' DBUS_SESSION_BUS_ADDRESS='unix:path=${runtime_dir}/bus' PATH=/usr/bin:\$PATH; dockerd-rootless-setuptool.sh install"; then
                su - "${USERNAME}" -c "export XDG_RUNTIME_DIR='${runtime_dir}' DBUS_SESSION_BUS_ADDRESS='unix:path=${runtime_dir}/bus'; systemctl --user enable --now docker.service" || true
                log_ok "Rootless Docker configured for ${USERNAME}."
                return 0
            else
                log_warn "dockerd-rootless-setuptool.sh install failed; staging first-login user service fallback."
            fi
        fi
    else
        # Chroot / container: enable lingering via file and stage one-shot first-login setup
        mkdir -p /var/lib/systemd/linger
        touch "/var/lib/systemd/linger/${USERNAME}"
        chmod 0644 "/var/lib/systemd/linger/${USERNAME}"
    fi

    # One-shot systemd user unit to run dockerd-rootless-setuptool.sh install on first login/boot
    log_info "Staging first-boot systemd user service for rootless Docker setup..."
    cat <<'EOF' | write_file_content "/etc/systemd/user/docker-rootless-setup.service" 0644
[Unit]
Description=One-time Rootless Docker Setup
ConditionUser=!root
ConditionPathExists=!%h/.config/systemd/user/docker.service
After=default.target

[Service]
Type=oneshot
Environment=PATH=/usr/bin:/bin
ExecStart=/usr/bin/dockerd-rootless-setuptool.sh install
ExecStartPost=-/usr/bin/systemctl --user enable --now docker.service

[Install]
WantedBy=default.target
EOF
    mkdir -p /etc/systemd/user/default.target.wants
    ln -sf /etc/systemd/user/docker-rootless-setup.service \
        /etc/systemd/user/default.target.wants/docker-rootless-setup.service
}

install_container_runtime() {
    if [[ "${_CONTAINER_RUNTIME_APPLIED}" == "true" ]]; then
        log_debug "Container runtime already configured in this run; skipping."
        return 0
    fi

    case "${CONTAINER_RUNTIME:-none}" in
        docker)
            _install_docker_ce_rootless
            _CONTAINER_RUNTIME_APPLIED="true"
            ;;
        podman)
            log_info "Installing Podman..."
            apt_install podman podman-compose uidmap slirp4netns fuse-overlayfs
            _CONTAINER_RUNTIME_APPLIED="true"
            ;;
        none|"") ;;
    esac
}
