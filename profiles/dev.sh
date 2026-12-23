#!/usr/bin/env bash
# Developer Workstation profile: build tools, modern CLI, VS Code, Node.js, Python, and rootless Docker CE / Podman.

_install_nodejs() {
    case "${DEBIAN_ARCH:-amd64}" in
        amd64|arm64) ;;
        *)
            log_warn "Skipping NodeSource Node.js installation on unsupported architecture: ${DEBIAN_ARCH}"
            return 0
            ;;
    esac

    local node_major="24"
    log_info "Configuring NodeSource APT repository and installing Node.js ${node_major}.x LTS..."
    apt_install ca-certificates curl gpg

    run_cmd install -m 0755 -d /etc/apt/keyrings
    if [[ "${DRY_RUN:-false}" == "true" ]]; then
        log_info "[DRY-RUN] curl -fsSL https://deb.nodesource.com/gpgkey/nodesource-repo.gpg.key | gpg --dearmor --yes -o /etc/apt/keyrings/nodesource.gpg"
    else
        curl -fsSL https://deb.nodesource.com/gpgkey/nodesource-repo.gpg.key \
            | gpg --dearmor --yes -o /etc/apt/keyrings/nodesource.gpg
        chmod a+r /etc/apt/keyrings/nodesource.gpg
    fi

    cat <<EOF | write_file_content "/etc/apt/sources.list.d/nodesource.sources" 0644
Types: deb
URIs: https://deb.nodesource.com/node_${node_major}.x
Suites: nodistro
Components: main
Signed-By: /etc/apt/keyrings/nodesource.gpg
EOF

    unset _APT_UPDATED
    apt_install nodejs
}

_install_vscode() {
    case "${DEBIAN_ARCH:-amd64}" in
        amd64|arm64) ;;
        *)
            log_warn "Skipping VS Code installation on unsupported architecture: ${DEBIAN_ARCH}"
            return 0
            ;;
    esac

    log_info "Configuring Microsoft APT repository and installing Visual Studio Code..."
    apt_install ca-certificates curl gpg

    run_cmd install -m 0755 -d /etc/apt/keyrings
    if [[ "${DRY_RUN:-false}" == "true" ]]; then
        log_info "[DRY-RUN] curl -fsSL https://packages.microsoft.com/keys/microsoft.asc | gpg --dearmor --yes -o /etc/apt/keyrings/microsoft.gpg"
    else
        curl -fsSL https://packages.microsoft.com/keys/microsoft.asc \
            | gpg --dearmor --yes -o /etc/apt/keyrings/microsoft.gpg
        chmod a+r /etc/apt/keyrings/microsoft.gpg
    fi

    cat <<'EOF' | write_file_content "/etc/apt/sources.list.d/vscode.sources" 0644
Types: deb
URIs: https://packages.microsoft.com/repos/code
Suites: stable
Components: main
Architectures: amd64 arm64 armhf
Signed-By: /etc/apt/keyrings/microsoft.gpg
EOF

    unset _APT_UPDATED
    apt_install code
}

_install_docker_ce_rootless() {
    log_info "Installing Docker Engine from the official Docker APT repository..."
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

    run_cmd install -m 0755 -d /etc/apt/keyrings
    run_cmd curl -fsSL https://download.docker.com/linux/debian/gpg -o /etc/apt/keyrings/docker.asc
    run_cmd chmod a+r /etc/apt/keyrings/docker.asc

    local codename="${DEBIAN_RELEASE:-trixie}"
    if [[ -r /etc/os-release ]]; then
        local detected
        detected="$(awk -F= '/^VERSION_CODENAME=/{gsub(/"/,"",$2); print $2}' /etc/os-release || true)"
        [[ -n "$detected" ]] && codename="$detected"
    fi
    case "$codename" in
        bookworm|trixie) ;;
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
        if [[ -d /run/systemd/system ]]; then
            systemctl disable --now docker.service docker.socket 2>/dev/null || true
        else
            systemctl disable docker.service docker.socket 2>/dev/null || true
        fi
        rm -f /var/run/docker.sock
    fi

    if [[ -z "${USERNAME:-}" ]] || ! id -u "${USERNAME}" >/dev/null 2>&1; then
        log_warn "Primary user '${USERNAME:-}' not found; run 'dockerd-rootless-setuptool.sh install' manually as your non-root user."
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

    # Configure PATH and DOCKER_HOST for interactive shells
    local user_home
    user_home="$(getent passwd "${USERNAME}" | cut -d: -f6 || printf '/home/%s' "${USERNAME}")"
    local bashrc="${user_home}/.bashrc"
    if [[ "${DRY_RUN:-false}" == "true" ]]; then
        log_info "[DRY-RUN] Configure DOCKER_HOST in ${bashrc}"
    elif [[ -f "$bashrc" ]] && ! grep -q 'DOCKER_HOST=' "$bashrc"; then
        cat <<'EOF' >> "$bashrc"

# Rootless Docker environment
export PATH=/usr/bin:$PATH
export DOCKER_HOST="unix://${XDG_RUNTIME_DIR:-/run/user/$(id -u)}/docker.sock"
EOF
        chown "${USERNAME}:${USERNAME}" "$bashrc"
    fi

    if [[ "${DRY_RUN:-false}" == "true" ]]; then
        log_info "[DRY-RUN] loginctl enable-linger ${USERNAME}"
        log_info "[DRY-RUN] Run dockerd-rootless-setuptool.sh install as ${USERNAME}"
        return 0
    fi

    # Enable systemd user lingering and run rootless setup immediately if systemd is active
    if [[ -d /run/systemd/system ]] && command -v loginctl >/dev/null 2>&1; then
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

apply_profile_dev() {
    log_info "Installing developer workstation packages..."
    apt_install \
        build-essential \
        cmake \
        pkg-config \
        gdb \
        make \
        ripgrep \
        fd-find \
        jq \
        fzf \
        bat \
        tree \
        shellcheck \
        python3 \
        python3-venv \
        python3-pip \
        pipx

    # Convenience symlinks for Debian's batcat / fdfind names
    if [[ -x /usr/bin/batcat && ! -e /usr/local/bin/bat ]]; then
        run_cmd ln -sf /usr/bin/batcat /usr/local/bin/bat
    fi
    if [[ -x /usr/bin/fdfind && ! -e /usr/local/bin/fd ]]; then
        run_cmd ln -sf /usr/bin/fdfind /usr/local/bin/fd
    fi

    # Install Node.js LTS from official NodeSource APT repository
    _install_nodejs

    # Install Visual Studio Code from official Microsoft APT repository
    _install_vscode

    # Container runtime: dev uses official Docker CE in rootless mode
    case "${CONTAINER_RUNTIME:-none}" in
        docker)
            _install_docker_ce_rootless
            ;;
        podman)
            if ! is_profile_enabled "server"; then
                log_info "Installing Podman..."
                apt_install podman podman-compose uidmap slirp4netns fuse-overlayfs
            fi
            ;;
        none|"") ;;
    esac
}
