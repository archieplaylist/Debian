#!/usr/bin/env bash
# Media profile: ffmpeg, mpv, VLC, and standalone yt-dlp from GitHub Releases.

_install_yt_dlp() {
    local asset="yt-dlp_linux"
    case "${DEBIAN_ARCH:-amd64}" in
        amd64) asset="yt-dlp_linux" ;;
        arm64) asset="yt-dlp_linux_aarch64" ;;
        *)     asset="yt-dlp" ;;
    esac

    local url="https://github.com/yt-dlp/yt-dlp/releases/latest/download/${asset}"
    local dest="/usr/local/bin/yt-dlp"

    log_info "Installing yt-dlp (${asset}) from GitHub Releases to ${dest}..."
    if [[ "${DRY_RUN:-false}" == "true" ]]; then
        log_info "[DRY-RUN] curl -fsSL ${url} -o ${dest} && chmod 0755 ${dest}"
        return 0
    fi

    mkdir -p /usr/local/bin
    local tmp
    tmp="$(mktemp /usr/local/bin/yt-dlp.tmp.XXXXXX)"
    if curl -fsSL "$url" -o "$tmp"; then
        chmod 0755 "$tmp"
        mv -f "$tmp" "$dest"
        log_ok "Installed yt-dlp to ${dest}."
    else
        rm -f "$tmp"
        die "Failed to download yt-dlp from ${url}."
    fi
}

apply_profile_media() {
    log_info "Installing media packages (ffmpeg, mpv, vlc)..."
    apt_install \
        ca-certificates \
        curl \
        ffmpeg \
        mpv \
        vlc

    _install_yt_dlp
}
