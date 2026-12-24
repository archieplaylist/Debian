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

    download_apt_key "https://deb.nodesource.com/gpgkey/nodesource-repo.gpg.key" "/etc/apt/keyrings/nodesource.gpg" "dearmor"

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

    download_apt_key "https://packages.microsoft.com/keys/microsoft.asc" "/etc/apt/keyrings/microsoft.gpg" "dearmor"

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

    # Container runtime (shared official rootless Docker CE or Podman)
    install_container_runtime
}
