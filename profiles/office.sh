#!/usr/bin/env bash
# Office profile: full LibreOffice suite with desktop environment integration.

apply_profile_office() {
    log_info "Installing LibreOffice suite..."
    local -a pkgs=(libreoffice)

    case "${DESKTOP_ENV:-none}" in
        gnome|xfce)
            pkgs+=(libreoffice-gtk3)
            ;;
        kde)
            pkgs+=(libreoffice-kf6)
            ;;
        none|"") ;;
    esac

    apt_install "${pkgs[@]}"
}
