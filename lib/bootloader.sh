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
            pkgs+=(grub-efi-arm64 efibootmgr)
        else
            pkgs+=(grub-efi-amd64 efibootmgr)
        fi
    else
        pkgs+=(grub-pc)
    fi

    [[ "${USE_LUKS:-false}" == "true" ]] && pkgs+=(cryptsetup cryptsetup-initramfs)
    [[ "${USE_LVM:-false}" == "true" ]]  && pkgs+=(lvm2)
    [[ "${FILESYSTEM:-ext4}" == "btrfs" ]] && pkgs+=(btrfs-progs)
    [[ "${FILESYSTEM:-ext4}" == "xfs" ]]   && pkgs+=(xfsprogs)

    run_cmd chroot "$target" env DEBIAN_FRONTEND=noninteractive apt-get install -y --no-install-recommends "${pkgs[@]}"

    if [[ "$mode" == "uefi" ]]; then
        local grub_target="x86_64-efi"
        [[ "${DEBIAN_ARCH:-amd64}" == "arm64" ]] && grub_target="arm64-efi"
        run_cmd chroot "$target" grub-install \
            --target="$grub_target" \
            --efi-directory=/boot/efi \
            --bootloader-id=debian \
            --recheck \
            --removable
    else
        run_cmd chroot "$target" grub-install --target=i386-pc --recheck "$disk"
    fi

    run_cmd chroot "$target" update-initramfs -u -k all
    run_cmd chroot "$target" update-grub

    log_ok "Bootloader installed and initramfs updated."
}
