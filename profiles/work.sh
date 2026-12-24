#!/usr/bin/env bash
# Work profile: Chromium, DBeaver Community (official APT repo), FileZilla, and Remmina (RDP/VNC/Secret).

_install_dbeaver() {
    case "${DEBIAN_ARCH:-amd64}" in
        amd64|arm64) ;;
        *)
            log_warn "Skipping DBeaver CE installation on unsupported architecture: ${DEBIAN_ARCH}"
            return 0
            ;;
    esac

    log_info "Configuring official DBeaver APT repository and installing DBeaver Community..."
    apt_install ca-certificates curl gpg

    download_apt_key "https://dbeaver.io/debs/dbeaver.gpg.key" "/etc/apt/keyrings/dbeaver.gpg" "dearmor"

    cat <<'EOF' | write_file_content "/etc/apt/sources.list.d/dbeaver.sources" 0644
Types: deb
URIs: https://dbeaver.io/debs/dbeaver-ce
Suites: /
Signed-By: /etc/apt/keyrings/dbeaver.gpg
EOF

    unset _APT_UPDATED
    apt_install dbeaver-ce
}

_configure_work_datafile_mount() {
    local uuid="${WORK_DATAFILE_UUID:-}"
    [[ -n "$uuid" ]] || return 0

    local mnt="${WORK_DATAFILE_MOUNT:-/mnt/datafile}"
    local fstype="${WORK_DATAFILE_FSTYPE:-ext4}"
    local raw_opts="${WORK_DATAFILE_OPTS:-defaults,nofail,x-systemd.device-timeout=5s}"
    # Strip fstab-only userspace tokens (nofail, x-systemd.*) since systemd .mount handles them via unit directives
    local -a clean_opts=()
    local opt
    local IFS=','
    for opt in $raw_opts; do
        case "$opt" in
            ""|nofail|x-systemd.*) ;;
            *) clean_opts+=("$opt") ;;
        esac
    done
    local opts="defaults"
    if (( ${#clean_opts[@]} > 0 )); then
        opts="${clean_opts[*]}"
    fi

    local unit_name
    if command -v systemd-escape >/dev/null 2>&1; then
        unit_name="$(systemd-escape -p --suffix=mount "$mnt")"
    else
        local trimmed="${mnt#/}"
        trimmed="${trimmed%/}"
        unit_name="${trimmed//\//-}.mount"
    fi

    log_info "Configuring declarative systemd mount unit ${unit_name} (${mnt} -> UUID=${uuid})..."
    run_cmd mkdir -p "$mnt"

    cat <<EOF | write_file_content "/etc/systemd/system/${unit_name}" 0644
[Unit]
Description=Work Datafile Mount (${mnt})
DefaultDependencies=no
After=local-fs-pre.target
Conflicts=umount.target
Before=umount.target

[Mount]
What=/dev/disk/by-uuid/${uuid}
Where=${mnt}
Type=${fstype}
Options=${opts}
TimeoutSec=5s

[Install]
WantedBy=local-fs.target
EOF

    if [[ "${DRY_RUN:-false}" == "true" ]]; then
        log_info "[DRY-RUN] systemctl enable ${unit_name}"
        return 0
    fi

    if command -v systemctl >/dev/null 2>&1; then
        if is_live_systemd; then
            systemctl daemon-reload || true
            systemctl enable "$unit_name" || log_warn "Could not enable ${unit_name}."
            if [[ -e "/dev/disk/by-uuid/${uuid}" ]]; then
                systemctl start "$unit_name" || log_warn "Could not mount ${mnt} immediately."
            else
                log_info "Disk /dev/disk/by-uuid/${uuid} is not currently attached; ${unit_name} is enabled for boot (non-blocking)."
            fi
        else
            systemctl enable "$unit_name" 2>/dev/null || true
        fi
    fi
}

apply_profile_work() {
    log_info "Installing work packages (chromium, filezilla, remmina + RDP/VNC/secret plugins)..."
    apt_install \
        chromium \
        filezilla \
        remmina \
        remmina-plugin-rdp \
        remmina-plugin-vnc \
        remmina-plugin-secret

    _install_dbeaver
    _configure_work_datafile_mount
}
