#!/usr/bin/env bash
# Developer Workstation profile: build tools, modern CLI, Neovim, Python, optional containers.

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
        neovim \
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

    # Install container runtime if not already handled by server profile
    if ! is_profile_enabled "server"; then
        case "${CONTAINER_RUNTIME:-none}" in
            docker)
                log_info "Installing Docker Engine (docker.io)..."
                apt_install docker.io docker-compose
                if command -v enable_service >/dev/null 2>&1; then
                    enable_service docker
                fi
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
    fi
}
