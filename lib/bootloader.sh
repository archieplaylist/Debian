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

    log_info "Installing GRUB bootloader (mode=${mode}, arch=${DEBIAN_ARCH}, luks=${USE_LUKS}, lvm=${USE_LVM})..."

    local -a pkgs=()
    if [[ "$mode" == "uefi" ]]; then
        if [[ "${DEBIAN_ARCH:-amd64}" == "arm64" ]]; then
            pkgs+=(grub-efi-arm64 grub-efi-arm64-signed shim-signed efibootmgr)
        else
            pkgs+=(grub-efi-amd64 grub-efi-amd64-signed shim-signed efibootmgr)
        fi
    else
        pkgs+=(grub-pc)
    fi

    [[ "${USE_LUKS:-false}" == "true" ]] && pkgs+=(cryptsetup cryptsetup-initramfs)
    [[ "${ENABLE_TPM2:-false}" == "true" ]] && pkgs+=(systemd-cryptsetup tpm2-tools)
    [[ "${USE_LVM:-false}" == "true" ]]  && pkgs+=(lvm2)
    [[ "${FILESYSTEM:-ext4}" == "btrfs" ]] && pkgs+=(btrfs-progs)
    [[ "${FILESYSTEM:-ext4}" == "xfs" ]]   && pkgs+=(xfsprogs)

    run_cmd chroot "$target" env DEBIAN_FRONTEND=noninteractive apt-get install -y --no-install-recommends "${pkgs[@]}"

    # Fast GRUB boot timeout (1s) + optional gaming kernel params
    local grub_extra="GRUB_TIMEOUT=1"$'\n'
    if is_profile_enabled "gaming"; then
        grub_extra+='GRUB_CMDLINE_LINUX_DEFAULT="${GRUB_CMDLINE_LINUX_DEFAULT} split_lock_detect=off"'$'\n'
    fi
    printf '%s' "$grub_extra" | write_file_content "${target}/etc/default/grub.d/90-debian-install.cfg" 0644

    if [[ "$mode" == "uefi" ]]; then
        local grub_target="x86_64-efi"
        [[ "${DEBIAN_ARCH:-amd64}" == "arm64" ]] && grub_target="arm64-efi"
        # Install signed shim + GRUB to both NVRAM entry (EFI/debian) and fallback path (EFI/BOOT/BOOTX64.EFI)
        run_cmd chroot "$target" grub-install \
            --target="$grub_target" \
            --efi-directory=/boot/efi \
            --bootloader-id=debian \
            --uefi-secure-boot \
            --recheck \
            --force-extra-removable
    else
        run_cmd chroot "$target" grub-install --target=i386-pc --recheck "$disk"
    fi

    run_cmd chroot "$target" update-initramfs -u -k all
    run_cmd chroot "$target" update-grub

    log_ok "Bootloader installed and initramfs updated."
}
