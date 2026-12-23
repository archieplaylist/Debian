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
            if [[ "${DRY_RUN:-false}" == "true" ]]; then
                pkgs+=(libreoffice-kf6)
            else
                apt_update_once
                if apt-cache show libreoffice-kf6 >/dev/null 2>&1; then
                    pkgs+=(libreoffice-kf6)
                elif apt-cache show libreoffice-kf5 >/dev/null 2>&1; then
                    pkgs+=(libreoffice-kf5)
                fi
            fi
            ;;
        none|"") ;;
    esac

    apt_install "${pkgs[@]}"
}
