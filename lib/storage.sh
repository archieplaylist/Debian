#!/usr/bin/env bash
# Disk partitioning, LUKS2 encryption, LVM, filesystems (ext4/btrfs/xfs), swap, and mounting.

if [[ -n "${_DEBIAN_STORAGE_LOADED:-}" ]]; then
    return 0
fi
readonly _DEBIAN_STORAGE_LOADED=1

TARGET_ROOT="${TARGET_ROOT:-/mnt/debian}"

# Populated during partitioning
RESOLVED_BOOT_MODE=""
EFI_PART=""
BOOT_PART=""
SWAP_PART=""
ROOT_RAW_PART=""
ROOT_BLOCK_DEV=""
LUKS_UUID=""

# Return partition device path for disk + partition number (handles nvme/mmcblk/loop 'p' suffix)
part_path() {
    local disk="$1"
    local num="$2"
    if [[ "$disk" =~ [0-9]$ ]]; then
        printf '%sp%s' "$disk" "$num"
    else
        printf '%s%s' "$disk" "$num"
    fi
}

detect_boot_mode() {
    if [[ "${BOOT_MODE:-auto}" == "auto" ]]; then
        if [[ -d /sys/firmware/efi/efivars || -d /sys/firmware/efi ]]; then
            RESOLVED_BOOT_MODE="uefi"
        else
            RESOLVED_BOOT_MODE="bios"
        fi
    else
        RESOLVED_BOOT_MODE="$BOOT_MODE"
    fi
    log_info "Resolved boot mode: ${RESOLVED_BOOT_MODE}"
}

validate_target_disk() {
    local disk="${TARGET_DISK:-}"
    [[ -n "$disk" ]] || die "TARGET_DISK is not set."

    if [[ "${DRY_RUN:-false}" != "true" ]]; then
        [[ -b "$disk" ]] || die "Target disk is not a valid block device: $disk"
        # Canonicalize symlinks (e.g. /dev/disk/by-id/...) so part_path and safety checks match kernel names
        local resolved_disk
        resolved_disk="$(readlink -f "$disk" 2>/dev/null || printf '%s' "$disk")"
        if [[ -b "$resolved_disk" && "$resolved_disk" != "$disk" ]]; then
            log_info "Resolved target disk '${disk}' -> '${resolved_disk}'"
            TARGET_DISK="$resolved_disk"
            disk="$resolved_disk"
        fi
    fi

    # Safety check: refuse to wipe the disk hosting the current root filesystem (handles Btrfs subvols, LUKS, LVM)
    if command -v findmnt >/dev/null 2>&1 && command -v lsblk >/dev/null 2>&1; then
        local root_src
        root_src="$(findmnt -no SOURCE / 2>/dev/null || true)"
        root_src="${root_src%%\[*}"
        if [[ -n "$root_src" ]]; then
            if [[ "$root_src" == "$disk" || "$root_src" == "${disk}"* ]]; then
                die "SAFETY ABORT: Target disk '$disk' is currently mounted as /."
            fi
            local anc_path anc_type
            while read -r anc_path anc_type; do
                if [[ "$anc_type" == "disk" && "$anc_path" == "$disk" ]]; then
                    die "SAFETY ABORT: Target disk '$disk' hosts the currently running root filesystem ($root_src)."
                fi
            done < <(lsblk -s -no PATH,TYPE "$root_src" 2>/dev/null || true)
        fi
    fi

    if [[ "${DRY_RUN:-false}" != "true" ]] && command -v lsblk >/dev/null 2>&1; then
        local active_mnts
        active_mnts="$(lsblk -no MOUNTPOINT "$disk" 2>/dev/null | grep -v '^[[:space:]]*$' || true)"
        if [[ -n "$active_mnts" ]]; then
            die "SAFETY ABORT: Target disk '$disk' has active mountpoint(s) or swap: $(printf '%s' "$active_mnts" | tr '\n' ' '). Unmount/swapoff first."
        fi
        log_warn "Target disk layout ($disk):"
        lsblk -o NAME,SIZE,TYPE,FSTYPE,MOUNTPOINT,MODEL "$disk" >&2 || true
    fi

    if [[ "${AUTO_YES:-false}" != "true" && "${DRY_RUN:-false}" != "true" ]]; then
        if [[ "${NON_INTERACTIVE:-false}" == "true" ]]; then
            die "Refusing to wipe '$disk' in --non-interactive mode without --yes."
        fi
        local typed=""
        log_warn "ALL DATA ON ${disk} WILL BE PERMANENTLY DESTROYED!"
        read -r -p "Type the exact disk path (${disk}) to confirm: " typed
        if [[ "$typed" != "$disk" ]]; then
            die "Confirmation mismatch. Aborting disk wipe."
        fi
    fi
}

partition_disk() {
    local disk="$TARGET_DISK"
    local part_num=1
    local need_sep_boot="false"

    if [[ "${USE_LUKS:-false}" == "true" || "${USE_LVM:-false}" == "true" ]]; then
        need_sep_boot="true"
    fi

    log_info "Partitioning ${disk} (GPT, boot=${RESOLVED_BOOT_MODE}, luks=${USE_LUKS}, lvm=${USE_LVM}, swap=${SWAP_MODE})..."

    run_cmd wipefs -a "$disk"
    run_cmd sgdisk --zap-all "$disk"

    if [[ "$RESOLVED_BOOT_MODE" == "uefi" ]]; then
        run_cmd sgdisk -n "${part_num}:0:+${EFI_PART_SIZE}" -t "${part_num}:ef00" -c "${part_num}:EFI" "$disk"
        EFI_PART="$(part_path "$disk" "$part_num")"
        part_num=$((part_num + 1))
    else
        # 1 MiB BIOS boot partition for GRUB-PC on GPT
        run_cmd sgdisk -n "${part_num}:0:+1M" -t "${part_num}:ef02" -c "${part_num}:BIOSBOOT" "$disk"
        part_num=$((part_num + 1))
    fi

    if [[ "$need_sep_boot" == "true" ]]; then
        run_cmd sgdisk -n "${part_num}:0:+${BOOT_PART_SIZE}" -t "${part_num}:8300" -c "${part_num}:BOOT" "$disk"
        BOOT_PART="$(part_path "$disk" "$part_num")"
        part_num=$((part_num + 1))
    fi

    if [[ "${SWAP_MODE:-zram}" == "partition" && "${USE_LVM:-false}" != "true" ]]; then
        run_cmd sgdisk -n "${part_num}:0:+${SWAP_SIZE}" -t "${part_num}:8200" -c "${part_num}:SWAP" "$disk"
        SWAP_PART="$(part_path "$disk" "$part_num")"
        part_num=$((part_num + 1))
    fi

    local root_type="8300"
    local root_label="ROOT"
    if [[ "${USE_LUKS:-false}" == "true" ]]; then
        root_type="8309"
        root_label="CRYPTROOT"
    elif [[ "${USE_LVM:-false}" == "true" ]]; then
        root_type="8e00"
        root_label="LVM"
    fi

    run_cmd sgdisk -n "${part_num}:0:0" -t "${part_num}:${root_type}" -c "${part_num}:${root_label}" "$disk"
    ROOT_RAW_PART="$(part_path "$disk" "$part_num")"

    run_cmd partprobe "$disk"
    if [[ "${DRY_RUN:-false}" != "true" ]]; then
        udevadm settle --timeout=10 || sleep 2
    fi

    log_ok "Partitioning complete: root=${ROOT_RAW_PART} boot=${BOOT_PART:-none} efi=${EFI_PART:-none} swap=${SWAP_PART:-none}"
}

setup_encryption_and_lvm() {
    local current_dev="$ROOT_RAW_PART"

    if [[ "${USE_LUKS:-false}" == "true" ]]; then
        log_info "Configuring LUKS2 encryption on ${current_dev} (mapper: ${LUKS_MAPPER_NAME})..."
        if [[ "${DRY_RUN:-false}" == "true" ]]; then
            log_info "[DRY-RUN] cryptsetup luksFormat --type luks2 --pbkdf argon2id --batch-mode ${current_dev}"
            log_info "[DRY-RUN] cryptsetup open ${current_dev} ${LUKS_MAPPER_NAME}"
            LUKS_UUID="00000000-0000-0000-0000-000000000000"
        else
            printf '%s' "$LUKS_PASSPHRASE" | cryptsetup luksFormat --type luks2 --pbkdf argon2id --batch-mode "$current_dev" -
            printf '%s' "$LUKS_PASSPHRASE" | cryptsetup open "$current_dev" "$LUKS_MAPPER_NAME" -
            LUKS_UUID="$(blkid -s UUID -o value "$current_dev")"
            register_cleanup "cryptsetup close '${LUKS_MAPPER_NAME}' 2>/dev/null || true"
            if [[ "${ENABLE_TPM2:-false}" != "true" ]]; then
                unset LUKS_PASSPHRASE
            fi
        fi
        current_dev="/dev/mapper/${LUKS_MAPPER_NAME}"
    fi

    if [[ "${USE_LVM:-false}" == "true" ]]; then
        log_info "Configuring LVM on ${current_dev} (VG: ${LVM_VG_NAME})..."
        run_cmd pvcreate -ff -y "$current_dev"
        run_cmd vgcreate "$LVM_VG_NAME" "$current_dev"
        register_cleanup "vgchange -an '${LVM_VG_NAME}' 2>/dev/null || true"

        if [[ "${SWAP_MODE:-zram}" == "partition" ]]; then
            run_cmd lvcreate -L "$SWAP_SIZE" -n swap "$LVM_VG_NAME"
            SWAP_PART="/dev/${LVM_VG_NAME}/swap"
        fi

        if [[ "$LVM_ROOT_SIZE" == *%* ]]; then
            run_cmd lvcreate -l "$LVM_ROOT_SIZE" -n root "$LVM_VG_NAME"
        else
            run_cmd lvcreate -L "$LVM_ROOT_SIZE" -n root "$LVM_VG_NAME"
        fi
        current_dev="/dev/${LVM_VG_NAME}/root"
    fi

    ROOT_BLOCK_DEV="$current_dev"
    log_ok "Root block device ready: ${ROOT_BLOCK_DEV}"
}

format_and_mount() {
    log_info "Formatting filesystems (root=${FILESYSTEM}) and mounting under ${TARGET_ROOT}..."

    if [[ -n "$EFI_PART" ]]; then
        run_cmd mkfs.fat -F 32 -n EFI "$EFI_PART"
    fi

    if [[ -n "$BOOT_PART" ]]; then
        run_cmd mkfs.ext4 -F -L BOOT "$BOOT_PART"
    fi

    if [[ -n "$SWAP_PART" ]]; then
        run_cmd mkswap -L SWAP "$SWAP_PART"
        run_cmd swapon "$SWAP_PART"
        register_cleanup "swapoff '${SWAP_PART}' 2>/dev/null || true"
    fi

    run_cmd mkdir -p "$TARGET_ROOT"

    case "$FILESYSTEM" in
        ext4)
            run_cmd mkfs.ext4 -F -L DEBIAN_ROOT "$ROOT_BLOCK_DEV"
            run_cmd mount "$ROOT_BLOCK_DEV" "$TARGET_ROOT"
            register_cleanup "umount -R '${TARGET_ROOT}' 2>/dev/null || true"
            ;;
        xfs)
            run_cmd mkfs.xfs -f -L DEBIAN_ROOT "$ROOT_BLOCK_DEV"
            run_cmd mount "$ROOT_BLOCK_DEV" "$TARGET_ROOT"
            register_cleanup "umount -R '${TARGET_ROOT}' 2>/dev/null || true"
            ;;
        btrfs)
            run_cmd mkfs.btrfs -f -L DEBIAN_ROOT "$ROOT_BLOCK_DEV"
            run_cmd mount "$ROOT_BLOCK_DEV" "$TARGET_ROOT"

            local entry subvol mnt
            for entry in $BTRFS_SUBVOLUMES; do
                subvol="${entry%%:*}"
                run_cmd btrfs subvolume create "${TARGET_ROOT}/${subvol}"
            done
            if [[ "${SWAP_MODE:-zram}" == "swapfile" ]]; then
                run_cmd btrfs subvolume create "${TARGET_ROOT}/@swap"
            fi
            run_cmd umount "$TARGET_ROOT"

            # Mount root subvolume first
            local root_subvol="@"
            for entry in $BTRFS_SUBVOLUMES; do
                subvol="${entry%%:*}"
                mnt="${entry#*:}"
                if [[ "$mnt" == "/" ]]; then
                    root_subvol="$subvol"
                    break
                fi
            done

            run_cmd mount -o "${BTRFS_MOUNT_OPTS},subvol=${root_subvol}" "$ROOT_BLOCK_DEV" "$TARGET_ROOT"
            register_cleanup "umount -R '${TARGET_ROOT}' 2>/dev/null || true"

            # Mount remaining subvolumes
            for entry in $BTRFS_SUBVOLUMES; do
                subvol="${entry%%:*}"
                mnt="${entry#*:}"
                [[ "$mnt" == "/" ]] && continue
                run_cmd mkdir -p "${TARGET_ROOT}${mnt}"
                run_cmd mount -o "${BTRFS_MOUNT_OPTS},subvol=${subvol}" "$ROOT_BLOCK_DEV" "${TARGET_ROOT}${mnt}"
            done
            if [[ "${SWAP_MODE:-zram}" == "swapfile" ]]; then
                run_cmd mkdir -p "${TARGET_ROOT}/swap"
                run_cmd mount -o "noatime,nodatacow,subvol=@swap" "$ROOT_BLOCK_DEV" "${TARGET_ROOT}/swap"
            fi
            ;;
        *)
            die "Unsupported filesystem: $FILESYSTEM"
            ;;
    esac

    if [[ -n "$BOOT_PART" ]]; then
        run_cmd mkdir -p "${TARGET_ROOT}/boot"
        run_cmd mount "$BOOT_PART" "${TARGET_ROOT}/boot"
    fi

    if [[ -n "$EFI_PART" ]]; then
        run_cmd mkdir -p "${TARGET_ROOT}/boot/efi"
        run_cmd mount "$EFI_PART" "${TARGET_ROOT}/boot/efi"
    fi

    if [[ "${SWAP_MODE:-zram}" == "swapfile" ]]; then
        log_info "Creating swapfile (${SWAP_SIZE})..."
        if [[ "$FILESYSTEM" == "btrfs" ]]; then
            run_cmd btrfs filesystem mkswapfile --size "$SWAP_SIZE" "${TARGET_ROOT}/swap/swapfile"
        else
            run_cmd fallocate -l "$SWAP_SIZE" "${TARGET_ROOT}/swapfile"
            run_cmd chmod 600 "${TARGET_ROOT}/swapfile"
            run_cmd mkswap "${TARGET_ROOT}/swapfile"
        fi
    fi

    log_ok "Filesystems formatted and mounted at ${TARGET_ROOT}."
}

_get_uuid() {
    local dev="$1"
    if [[ "${DRY_RUN:-false}" == "true" ]]; then
        printf '00000000-0000-0000-0000-000000000000'
        return 0
    fi
    blkid -s UUID -o value "$dev"
}

generate_fstab_and_crypttab() {
    log_info "Generating /etc/fstab (and /etc/crypttab if LUKS enabled)..."
    local root_uuid
    root_uuid="$(_get_uuid "$ROOT_BLOCK_DEV")"

    local fstab_lines="# /etc/fstab: static file system information (generated by debian-install)\n"
    fstab_lines+="# <file system> <mount point> <type> <options> <dump> <pass>\n"

    if [[ "$FILESYSTEM" == "btrfs" ]]; then
        local entry subvol mnt
        for entry in $BTRFS_SUBVOLUMES; do
            subvol="${entry%%:*}"
            mnt="${entry#*:}"
            fstab_lines+="UUID=${root_uuid}  ${mnt}  btrfs  ${BTRFS_MOUNT_OPTS},subvol=${subvol}  0  0\n"
        done
        if [[ "${SWAP_MODE:-zram}" == "swapfile" ]]; then
            fstab_lines+="UUID=${root_uuid}  /swap  btrfs  noatime,nodatacow,subvol=@swap  0  0\n"
        fi
    elif [[ "$FILESYSTEM" == "xfs" ]]; then
        fstab_lines+="UUID=${root_uuid}  /  xfs  defaults,noatime  0  0\n"
    else
        fstab_lines+="UUID=${root_uuid}  /  ${FILESYSTEM}  defaults,noatime  0  1\n"
    fi

    if [[ -n "$BOOT_PART" ]]; then
        local boot_uuid
        boot_uuid="$(_get_uuid "$BOOT_PART")"
        fstab_lines+="UUID=${boot_uuid}  /boot  ext4  defaults  0  2\n"
    fi

    if [[ -n "$EFI_PART" ]]; then
        local efi_uuid
        efi_uuid="$(_get_uuid "$EFI_PART")"
        fstab_lines+="UUID=${efi_uuid}  /boot/efi  vfat  umask=0077  0  1\n"
    fi

    if [[ -n "$SWAP_PART" ]]; then
        local swap_uuid
        swap_uuid="$(_get_uuid "$SWAP_PART")"
        fstab_lines+="UUID=${swap_uuid}  none  swap  sw  0  0\n"
    elif [[ "${SWAP_MODE:-zram}" == "swapfile" ]]; then
        if [[ "$FILESYSTEM" == "btrfs" ]]; then
            fstab_lines+="/swap/swapfile  none  swap  sw  0  0\n"
        else
            fstab_lines+="/swapfile  none  swap  sw  0  0\n"
        fi
    fi

    printf '%b' "$fstab_lines" | write_file_content "${TARGET_ROOT}/etc/fstab" 0644

    if [[ "${USE_LUKS:-false}" == "true" ]]; then
        local crypt_opts="luks,discard,no-read-workqueue,no-write-workqueue"
        if [[ "${ENABLE_TPM2:-false}" == "true" ]]; then
            crypt_opts+=",tpm2-device=auto"
        fi
        printf '%s UUID=%s none %s\n' "$LUKS_MAPPER_NAME" "$LUKS_UUID" "$crypt_opts" \
            | write_file_content "${TARGET_ROOT}/etc/crypttab" 0644
    fi
}

enroll_tpm2_luks() {
    [[ "${USE_LUKS:-false}" == "true" && "${ENABLE_TPM2:-false}" == "true" ]] || return 0

    if [[ "${DRY_RUN:-false}" == "true" ]]; then
        log_info "[DRY-RUN] systemd-cryptenroll --tpm2-device=auto --tpm2-pcrs=7 ${ROOT_RAW_PART}"
        return 0
    fi

    if [[ ! -e /dev/tpmrm0 ]]; then
        log_warn "ENABLE_TPM2=true but /dev/tpmrm0 not found; skipping TPM2 enrollment (passphrase unlock remains active)."
        unset LUKS_PASSPHRASE
        return 0
    fi

    log_info "Note: TPM2 PCR 7 binds to UEFI Secure Boot state. If Secure Boot changes after reboot, unlock with your passphrase and re-enroll."
    if command -v systemd-cryptenroll >/dev/null 2>&1; then
        log_info "Enrolling TPM2 auto-unlock (PCR 7) on ${ROOT_RAW_PART}..."
        PASSWORD="${LUKS_PASSPHRASE:-}" systemd-cryptenroll --tpm2-device=auto --tpm2-pcrs=7 "$ROOT_RAW_PART" \
            || log_warn "TPM2 enrollment failed; passphrase unlock remains active."
    elif [[ -x "${TARGET_ROOT}/usr/bin/systemd-cryptenroll" ]]; then
        log_info "Enrolling TPM2 auto-unlock (PCR 7) on ${ROOT_RAW_PART} via chroot..."
        chroot "$TARGET_ROOT" env PASSWORD="${LUKS_PASSPHRASE:-}" systemd-cryptenroll --tpm2-device=auto --tpm2-pcrs=7 "$ROOT_RAW_PART" \
            || log_warn "TPM2 enrollment failed; passphrase unlock remains active."
    else
        log_warn "systemd-cryptenroll not available; run 'sudo systemd-cryptenroll --tpm2-device=auto --tpm2-pcrs=7 ${ROOT_RAW_PART}' after first boot."
    fi
    unset LUKS_PASSPHRASE
}
