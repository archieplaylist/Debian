#!/usr/bin/env bash
# Bootloader installation (UEFI GRUB-EFI and Legacy BIOS GRUB-PC) inside chroot.

if [[ -n "${_DEBIAN_BOOTLOADER_LOADED:-}" ]]; then
    return 0
fi
readonly _DEBIAN_BOOTLOADER_LOADED=1

install_bootloader() {
    local target="${TARGET_ROOT:-/mnt/debian}"
    local mode="${RESOLVED_BOOT_MODE:-uefi}"
    local disk="${TARGET_DISK}"

    log_info "Installing GRUB bootloader (mode=${mode}, arch=${DEBIAN_ARCH}, secure_boot=${ENABLE_SECURE_BOOT:-true}, luks=${USE_LUKS}, lvm=${USE_LVM})..."

    local -a pkgs=()
    if [[ "$mode" == "uefi" ]]; then
        local efi_arch="amd64"
        [[ "${DEBIAN_ARCH:-amd64}" == "arm64" ]] && efi_arch="arm64"
        if [[ "${ENABLE_SECURE_BOOT:-true}" == "true" ]]; then
            pkgs+=("grub-efi-${efi_arch}" "grub-efi-${efi_arch}-signed" shim-signed efibootmgr)
        else
            pkgs+=("grub-efi-${efi_arch}" efibootmgr)
        fi
    else
        pkgs+=(grub-pc)
    fi

    local use_dracut_tpm2="false"
    if [[ "${USE_LUKS:-false}" == "true" && "${ENABLE_TPM2:-false}" == "true" ]]; then
        use_dracut_tpm2="true"
        pkgs+=(cryptsetup dracut systemd-cryptsetup tpm2-tools initramfs-tools-)
    elif [[ "${USE_LUKS:-false}" == "true" ]]; then
        pkgs+=(cryptsetup cryptsetup-initramfs)
    fi
    [[ "${USE_LVM:-false}" == "true" ]]  && pkgs+=(lvm2)
    [[ "${FILESYSTEM:-ext4}" == "btrfs" ]] && pkgs+=(btrfs-progs)
    [[ "${FILESYSTEM:-ext4}" == "xfs" ]]   && pkgs+=(xfsprogs)

    run_cmd chroot "$target" env DEBIAN_FRONTEND=noninteractive apt-get install -y "${pkgs[@]}"

    # Configure dracut for systemd-cryptsetup + TPM2 LUKS2 auto-unlock
    if [[ "$use_dracut_tpm2" == "true" ]]; then
        log_info "Configuring dracut for TPM2 LUKS2 auto-unlock..."
        local dracut_mods="systemd systemd-cryptsetup crypt tpm2-tss"
        [[ "${USE_LVM:-false}" == "true" ]] && dracut_mods+=" lvm"
        cat <<EOF | write_file_content "${target}/etc/dracut.conf.d/90-tpm2.conf" 0644
hostonly="yes"
add_dracutmodules+=" ${dracut_mods} "
install_items+=" /etc/crypttab "
EOF
    fi

    # Fast GRUB boot timeout (1s) + optional dracut/gaming kernel params
    local grub_extra="GRUB_TIMEOUT=1"$'\n'
    if [[ "$use_dracut_tpm2" == "true" ]]; then
        local dracut_cmdline="rd.luks=1 rd.auto"
        [[ -n "${LUKS_UUID:-}" ]] && dracut_cmdline+=" rd.luks.uuid=${LUKS_UUID}"
        grub_extra+="GRUB_CMDLINE_LINUX=\"\${GRUB_CMDLINE_LINUX} ${dracut_cmdline}\""$'\n'
    fi
    if is_profile_enabled "gaming" && [[ "${RUN_POST_INSTALL_IN_CHROOT:-true}" != "true" ]]; then
        grub_extra+='GRUB_CMDLINE_LINUX_DEFAULT="${GRUB_CMDLINE_LINUX_DEFAULT} split_lock_detect=off"'$'\n'
    fi
    printf '%s' "$grub_extra" | write_file_content "${target}/etc/default/grub.d/90-debian-install.cfg" 0644

    if [[ "$mode" == "uefi" ]]; then
        local grub_target="x86_64-efi"
        [[ "${DEBIAN_ARCH:-amd64}" == "arm64" ]] && grub_target="arm64-efi"
        local -a grub_install_args=(
            --target="$grub_target"
            --efi-directory=/boot/efi
            --bootloader-id=debian
            --recheck
            --force-extra-removable
        )
        if [[ "${ENABLE_SECURE_BOOT:-true}" == "true" ]]; then
            grub_install_args+=(--uefi-secure-boot)
        fi
        # Install GRUB (with signed shim when Secure Boot is enabled) to NVRAM + removable fallback path
        run_cmd chroot "$target" grub-install "${grub_install_args[@]}"
    else
        run_cmd chroot "$target" grub-install --target=i386-pc --recheck "$disk"
    fi

    if [[ "$use_dracut_tpm2" == "true" ]]; then
        # Write Debian-named /boot/initrd.img-<kver> directly so GRUB (10_linux) never picks a stale initramfs-tools image
        run_cmd chroot "$target" bash -c '
            shopt -s nullglob
            rm -f /boot/initramfs-*.img
            for kdir in /lib/modules/*; do
                kver="$(basename "$kdir")"
                dracut --force "/boot/initrd.img-${kver}" "$kver"
            done
        '
    else
        run_cmd chroot "$target" update-initramfs -u -k all
    fi
    run_cmd chroot "$target" update-grub

    log_ok "Bootloader installed and initramfs updated."
}
