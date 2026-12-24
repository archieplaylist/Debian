#!/usr/bin/env bash
# Media profile: ffmpeg, mpv, VLC, verified standalone yt-dlp, and /usr/local/bin/yt helper.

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

_install_yt_dlp() {
    local asset="yt-dlp_linux"
    case "${DEBIAN_ARCH:-amd64}" in
        amd64) asset="yt-dlp_linux" ;;
        arm64) asset="yt-dlp_linux_aarch64" ;;
        *)     asset="yt-dlp" ;;
    esac

    local base_url="https://github.com/yt-dlp/yt-dlp/releases/latest/download"
    local url="${base_url}/${asset}"
    local sums_url="${base_url}/SHA2-256SUMS"
    local dest="/usr/local/bin/yt-dlp"

    log_info "Installing yt-dlp (${asset}) from GitHub Releases with SHA-256 verification to ${dest}..."
    if [[ "${DRY_RUN:-false}" == "true" ]]; then
        log_info "[DRY-RUN] curl --retry 3 --retry-delay 2 -fsSL ${sums_url} && curl --retry 3 --retry-delay 2 -fsSL ${url} -o ${dest} && sha256sum --check && chmod 0755 ${dest}"
        return 0
    fi

    mkdir -p /usr/local/bin
    local tmp_dir
    tmp_dir="$(mktemp -d /tmp/yt-dlp-dl.XXXXXX)"
    local tmp_bin="${tmp_dir}/${asset}"
    local tmp_sums="${tmp_dir}/SHA2-256SUMS"

    if ! curl --retry 3 --retry-delay 2 -fsSL "$sums_url" -o "$tmp_sums"; then
        rm -rf "$tmp_dir"
        die "Failed to download yt-dlp SHA2-256SUMS from ${sums_url}."
    fi

    local expected_hash
    expected_hash="$(awk -v target="$asset" '$2 == target {print $1; exit}' "$tmp_sums")"
    if [[ -z "$expected_hash" ]]; then
        rm -rf "$tmp_dir"
        die "Could not find SHA-256 checksum for '${asset}' in ${sums_url}."
    fi

    if ! curl --retry 3 --retry-delay 2 -fsSL "$url" -o "$tmp_bin"; then
        rm -rf "$tmp_dir"
        die "Failed to download yt-dlp from ${url}."
    fi

    if ! printf '%s  %s\n' "$expected_hash" "$tmp_bin" | sha256sum --check --status -; then
        rm -rf "$tmp_dir"
        die "SHA-256 checksum verification failed for yt-dlp (${asset})!"
    fi

    chmod 0755 "$tmp_bin"
    mv -f "$tmp_bin" "$dest"
    rm -rf "$tmp_dir"
    log_ok "Installed verified yt-dlp to ${dest}."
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
    _install_yt_helper
}
