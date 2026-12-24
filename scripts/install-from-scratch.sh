#!/usr/bin/env bash
# From-scratch Debian disk installer using debootstrap.
# Can be sourced by debian-install.sh or executed directly.
set -euo pipefail

_INSTALL_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
REPO_ROOT="${REPO_ROOT:-$_INSTALL_DIR}"

# shellcheck source=lib/common.sh
source "${REPO_ROOT}/lib/common.sh"
# shellcheck source=lib/config.sh
source "${REPO_ROOT}/lib/config.sh"
# shellcheck source=lib/storage.sh
source "${REPO_ROOT}/lib/storage.sh"
# shellcheck source=lib/bootloader.sh
source "${REPO_ROOT}/lib/bootloader.sh"

_configure_apt_sources() {
    local target="$TARGET_ROOT"
    local release="$DEBIAN_RELEASE"

    # Use DEB822 format for trixie/forky/sid/testing/unstable, classic or DEB822 for bookworm
    if [[ "$release" == "sid" || "$release" == "unstable" ]]; then
        cat <<EOF | write_file_content "${target}/etc/apt/sources.list.d/debian.sources" 0644
Types: deb
URIs: ${DEBIAN_MIRROR}
Suites: ${release}
Components: ${DEBIAN_COMPONENTS}
Signed-By: /usr/share/keyrings/debian-archive-keyring.gpg
EOF
    else
        cat <<EOF | write_file_content "${target}/etc/apt/sources.list.d/debian.sources" 0644
Types: deb
URIs: ${DEBIAN_MIRROR}
Suites: ${release} ${release}-updates
Components: ${DEBIAN_COMPONENTS}
Signed-By: /usr/share/keyrings/debian-archive-keyring.gpg

Types: deb
URIs: ${DEBIAN_SECURITY_MIRROR}
Suites: ${release}-security
Components: ${DEBIAN_COMPONENTS}
Signed-By: /usr/share/keyrings/debian-archive-keyring.gpg
EOF
    fi

    # Add Debian Backports repository for stable releases when enabled
    if [[ "${ENABLE_BACKPORTS:-true}" == "true" ]]; then
        case "$release" in
            trixie|stable)
                cat <<EOF | write_file_content "${target}/etc/apt/sources.list.d/debian-backports.sources" 0644
Types: deb
URIs: ${DEBIAN_MIRROR}
Suites: ${release}-backports
Components: ${DEBIAN_COMPONENTS}
Signed-By: /usr/share/keyrings/debian-archive-keyring.gpg
EOF
                ;;
            *)
                log_debug "Skipping backports repo for release '${release}' (only applicable to stable releases)."
                ;;
        esac
    fi

    # Clear legacy sources.list to prevent duplicate source warnings
    if [[ -f "${target}/etc/apt/sources.list" || "${DRY_RUN:-false}" == "true" ]]; then
        printf '# Replaced by /etc/apt/sources.list.d/debian.sources\n' \
            | write_file_content "${target}/etc/apt/sources.list" 0644
    fi
}

_mount_chroot_binds() {
    local target="$TARGET_ROOT"
    log_info "Mounting isolated virtual filesystems into ${target}..."
    run_cmd mount --types proc /proc "${target}/proc"
    run_cmd mount --rbind /sys "${target}/sys"
    run_cmd mount --make-rslave "${target}/sys"
    run_cmd mount --rbind /dev "${target}/dev"
    run_cmd mount --make-rslave "${target}/dev"
    # Mount a clean tmpfs at /run and bind only /run/udev so chroot never sees Live ISO's /run/systemd/system
    run_cmd mount -t tmpfs -o mode=0755,nosuid,nodev tmpfs "${target}/run"
    if [[ -d /run/udev || "${DRY_RUN:-false}" == "true" ]]; then
        run_cmd mkdir -p "${target}/run/udev"
        run_cmd mount --bind /run/udev "${target}/run/udev"
    fi
    if [[ -f /etc/resolv.conf ]]; then
        run_cmd cp -L /etc/resolv.conf "${target}/etc/resolv.conf"
    fi
    # Prevent package maintainer scripts from starting daemons inside the chroot
    cat <<'EOF' | write_file_content "${target}/usr/sbin/policy-rc.d" 0755
#!/bin/sh
exit 101
EOF
    register_cleanup "rm -f '${target}/usr/sbin/policy-rc.d' 2>/dev/null || true"
}

_configure_base_system() {
    local target="$TARGET_ROOT"
    log_info "Configuring hostname, locales, timezone, kernel, and user account in chroot..."

    printf '%s\n' "$HOSTNAME" | write_file_content "${target}/etc/hostname" 0644

    local fqdn="$HOSTNAME"
    [[ -n "${DOMAIN:-}" ]] && fqdn="${HOSTNAME}.${DOMAIN}"
    cat <<EOF | write_file_content "${target}/etc/hosts" 0644
127.0.0.1   localhost
127.0.1.1   ${fqdn} ${HOSTNAME}
::1         localhost ip6-localhost ip6-loopback
ff02::1     ip6-allnodes
ff02::2     ip6-allrouters
EOF

    run_cmd chroot "$target" env DEBIAN_FRONTEND=noninteractive LC_ALL=C.UTF-8 apt-get update

    local kernel_pkg="linux-image-${DEBIAN_ARCH}"
    local -a base_pkgs=(
        locales
        tzdata
        console-setup
        keyboard-configuration
        sudo
        ca-certificates
        systemd-sysv
        zstd
    )
    [[ "${FILESYSTEM:-ext4}" == "xfs" ]]   && base_pkgs+=(xfsprogs)
    [[ "${FILESYSTEM:-ext4}" == "btrfs" ]] && base_pkgs+=(btrfs-progs)
    if [[ "${USE_LUKS:-false}" == "true" && "${ENABLE_TPM2:-false}" == "true" ]]; then
        # Pre-install dracut so linux-image-* satisfies linux-initramfs-tool with dracut instead of initramfs-tools
        base_pkgs+=(dracut)
    fi

    local use_bp_kernel="false"
    if [[ "${USE_BACKPORTS_KERNEL:-false}" == "true" && "${ENABLE_BACKPORTS:-true}" == "true" ]]; then
        case "$DEBIAN_RELEASE" in
            trixie|stable) use_bp_kernel="true" ;;
        esac
    fi

    if [[ "$use_bp_kernel" != "true" ]]; then
        base_pkgs+=("$kernel_pkg" firmware-linux-free)
        if [[ "${DEBIAN_COMPONENTS}" == *"non-free-firmware"* ]]; then
            base_pkgs+=(firmware-linux)
        fi
    fi

    if is_profile_enabled "desktop"; then
        base_pkgs+=(network-manager)
    else
        base_pkgs+=(systemd-resolved)
    fi

    if is_profile_enabled "server" || [[ -n "${SSH_AUTHORIZED_KEYS:-}" ]]; then
        base_pkgs+=(openssh-server)
    fi

    run_cmd chroot "$target" env DEBIAN_FRONTEND=noninteractive LC_ALL=C.UTF-8 apt-get install -y "${base_pkgs[@]}"

    if [[ "$use_bp_kernel" == "true" ]]; then
        log_info "Installing newer kernel & firmware from ${DEBIAN_RELEASE}-backports..."
        local -a bp_pkgs=("$kernel_pkg" firmware-linux-free)
        if [[ "${DEBIAN_COMPONENTS}" == *"non-free-firmware"* ]]; then
            bp_pkgs+=(firmware-linux)
        fi
        run_cmd chroot "$target" env DEBIAN_FRONTEND=noninteractive LC_ALL=C.UTF-8 apt-get install -y -t "${DEBIAN_RELEASE}-backports" "${bp_pkgs[@]}"
    fi

    # Timezone, Locale & Keymap
    printf '%s\n' "$TIMEZONE" | write_file_content "${target}/etc/timezone" 0644
    run_cmd chroot "$target" ln -sf "/usr/share/zoneinfo/${TIMEZONE}" /etc/localtime
    run_cmd chroot "$target" env LC_ALL=C.UTF-8 dpkg-reconfigure -f noninteractive tzdata

    printf '%s UTF-8\n' "$LOCALE" | write_file_content "${target}/etc/locale.gen" 0644
    printf 'LANG=%s\n' "$LOCALE" | write_file_content "${target}/etc/default/locale" 0644
    run_cmd chroot "$target" locale-gen

    cat <<EOF | write_file_content "${target}/etc/default/keyboard" 0644
XKBMODEL="pc105"
XKBLAYOUT="${KEYMAP}"
XKBVARIANT=""
XKBOPTIONS=""
BACKSPACE="guess"
EOF
    printf 'KEYMAP=%s\n' "$KEYMAP" | write_file_content "${target}/etc/vconsole.conf" 0644

    # Networking (systemd-networkd DHCP fallback for non-desktop installs)
    if ! is_profile_enabled "desktop"; then
        cat <<'EOF' | write_file_content "${target}/etc/systemd/network/20-wired.network" 0644
[Match]
Name=en* eth*

[Network]
DHCP=yes
EOF
        run_cmd chroot "$target" systemctl enable systemd-networkd systemd-resolved
    else
        run_cmd chroot "$target" systemctl enable NetworkManager
    fi

    # User & passwords (hashed only)
    run_cmd chroot "$target" useradd -m -s /bin/bash -c "$USER_FULLNAME" -G "$USER_GROUPS" "$USERNAME"

    if [[ "${DRY_RUN:-false}" == "true" ]]; then
        log_info "[DRY-RUN] chroot ${target} chpasswd -e (for ${USERNAME})"
    else
        printf '%s:%s\n' "$USERNAME" "$USER_PASSWORD_HASH" | chroot "$target" chpasswd -e
    fi

    if [[ "${DISABLE_ROOT_LOGIN:-true}" == "true" ]]; then
        run_cmd chroot "$target" passwd -l root
    elif [[ -n "${ROOT_PASSWORD_HASH:-}" ]]; then
        if [[ "${DRY_RUN:-false}" == "true" ]]; then
            log_info "[DRY-RUN] chroot ${target} chpasswd -e (for root)"
        else
            printf 'root:%s\n' "$ROOT_PASSWORD_HASH" | chroot "$target" chpasswd -e
        fi
    fi

    # SSH authorized keys
    if [[ -n "${SSH_AUTHORIZED_KEYS:-}" ]]; then
        local ssh_dir="${target}/home/${USERNAME}/.ssh"
        run_cmd mkdir -p "$ssh_dir"
        printf '%s\n' "$SSH_AUTHORIZED_KEYS" | write_file_content "${ssh_dir}/authorized_keys" 0600
        local user_grp="$USERNAME"
        if [[ "${DRY_RUN:-false}" != "true" ]]; then
            user_grp="$(chroot "$target" id -gn "$USERNAME" 2>/dev/null || printf '%s' "$USERNAME")"
        fi
        run_cmd chroot "$target" chown -R "${USERNAME}:${user_grp}" "/home/${USERNAME}/.ssh"
        run_cmd chmod 700 "$ssh_dir"
    fi
}

_handoff_post_install() {
    local target="$TARGET_ROOT"
    local dest_repo="${target}/root/debian-install"

    log_info "Staging suite into target system at /root/debian-install..."
    run_cmd mkdir -p "$dest_repo"
    if [[ "${DRY_RUN:-false}" == "true" ]]; then
        log_info "[DRY-RUN] cp -a ${REPO_ROOT}/. ${dest_repo}/"
    else
        cp -a "${REPO_ROOT}/." "${dest_repo}/"
        rm -f "${dest_repo}/config/secrets.conf"
    fi

    if [[ "${RUN_POST_INSTALL_IN_CHROOT:-true}" == "true" ]]; then
        log_info "Running post-install profiles (${PROFILES}) inside chroot..."
        local conf_in_target="/root/debian-install/config/install-snapshot.conf"
        if [[ "${DRY_RUN:-false}" != "true" ]]; then
            save_config_file "${target}${conf_in_target}"
        fi
        run_cmd chroot "$target" /root/debian-install/debian-install.sh post-install \
            --config "$conf_in_target" \
            --non-interactive \
            --yes
    fi

    # Remove temporary chroot policy-rc.d before finalizing
    run_cmd rm -f "${target}/usr/sbin/policy-rc.d"

    # For non-desktop installs using systemd-resolved, link /etc/resolv.conf to stub-resolv.conf for boot
    if ! is_profile_enabled "desktop"; then
        run_cmd ln -sf /run/systemd/resolve/stub-resolv.conf "${target}/etc/resolv.conf"
    fi
}

run_from_scratch_install() {
    require_root
    setup_cleanup_trap

    detect_boot_mode

    local -a req_tools=(debootstrap sgdisk wipefs partprobe blkid chroot openssl)
    [[ "$RESOLVED_BOOT_MODE" == "uefi" ]] && req_tools+=(mkfs.fat)
    if [[ "${USE_LUKS:-false}" == "true" || "${USE_LVM:-false}" == "true" ]]; then
        req_tools+=(mkfs.ext4)
    fi
    [[ "${USE_LUKS:-false}" == "true" ]] && req_tools+=(cryptsetup)
    [[ "${USE_LVM:-false}" == "true" ]]  && req_tools+=(pvcreate vgcreate lvcreate)
    case "$FILESYSTEM" in
        ext4)  req_tools+=(mkfs.ext4) ;;
        btrfs) req_tools+=(mkfs.btrfs btrfs) ;;
        xfs)   req_tools+=(mkfs.xfs) ;;
    esac
    ensure_host_cmds "${req_tools[@]}"

    if [[ "${USE_LUKS:-false}" == "true" && "${ENABLE_TPM2:-false}" == "true" ]]; then
        ensure_optional_host_cmds systemd-cryptenroll
    fi

    if [[ "${DRY_RUN:-false}" != "true" && ! -f "/usr/share/debootstrap/scripts/${DEBIAN_RELEASE}" ]]; then
        die "debootstrap on this host does not have a script for '${DEBIAN_RELEASE}' (/usr/share/debootstrap/scripts/${DEBIAN_RELEASE} missing). Update debootstrap first."
    fi

    validate_target_disk
    resolve_user_identity
    resolve_secrets "true" "$USE_LUKS"

    partition_disk
    setup_encryption_and_lvm
    format_and_mount

    log_info "Bootstrapping Debian ${DEBIAN_RELEASE} (${DEBIAN_ARCH}) into ${TARGET_ROOT}..."
    local comps_csv="${DEBIAN_COMPONENTS// /,}"
    run_cmd debootstrap \
        --arch="$DEBIAN_ARCH" \
        --components="$comps_csv" \
        "$DEBIAN_RELEASE" \
        "$TARGET_ROOT" \
        "$DEBIAN_MIRROR"

    generate_fstab_and_crypttab
    _configure_apt_sources
    _mount_chroot_binds
    _configure_base_system
    install_bootloader
    enroll_tpm2_luks
    unset LUKS_PASSPHRASE
    _handoff_post_install

    log_ok "From-scratch Debian ${DEBIAN_RELEASE} installation complete! You may now reboot."
}

if [[ "${BASH_SOURCE[0]}" == "$0" ]]; then
    load_config "$REPO_ROOT"
    validate_config "install"
    run_from_scratch_install
fi
