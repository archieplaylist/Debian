#!/usr/bin/env bash
# Remasters an official Debian netinst ISO to embed preseed.cfg into initrd.gz
# and configure zero-touch BIOS + UEFI boot menus.
set -euo pipefail

_ISO_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
REPO_ROOT="${REPO_ROOT:-$_ISO_DIR}"

# shellcheck source=lib/common.sh
source "${REPO_ROOT}/lib/common.sh"
# shellcheck source=lib/config.sh
source "${REPO_ROOT}/lib/config.sh"
# shellcheck source=scripts/generate-preseed.sh
source "${REPO_ROOT}/scripts/generate-preseed.sh"

run_build_preseed_iso() {
    require_cmds xorriso cpio gzip gunzip md5sum find

    if [[ "${DEBIAN_ARCH:-amd64}" != "amd64" ]]; then
        die "ISO remastering currently supports amd64 Debian netinst ISOs only (got DEBIAN_ARCH=${DEBIAN_ARCH})."
    fi

    [[ -f "$ISO_INPUT" || "${DRY_RUN:-false}" == "true" ]] || die "Input ISO not found: $ISO_INPUT"

    local embed_suite="false"
    if [[ "${PRESEED_LATE_POST_INSTALL:-true}" == "true" && -z "${PRESEED_POST_INSTALL_URL:-}" ]]; then
        embed_suite="true"
    fi

    local preseed_src="${PRESEED_OUTPUT}"
    if [[ -n "${PRESEED_FILE_OVERRIDE:-}" ]]; then
        [[ -f "$PRESEED_FILE_OVERRIDE" || "${DRY_RUN:-false}" == "true" ]] \
            || die "Specified --preseed-file not found: ${PRESEED_FILE_OVERRIDE}"
        preseed_src="$PRESEED_FILE_OVERRIDE"
        log_info "Using explicit preseed file: ${preseed_src}"
    else
        log_info "Generating fresh preseed.cfg from active configuration..."
        _ISO_EMBEDDED_SUITE="$embed_suite" run_generate_preseed
        preseed_src="$PRESEED_OUTPUT"
    fi

    setup_cleanup_trap

    local workdir
    if [[ "${DRY_RUN:-false}" == "true" ]]; then
        workdir="/tmp/debian-iso-dryrun"
    else
        workdir="$(mktemp -d -t debian-iso.XXXXXX)"
        register_cleanup "rm -rf '${workdir}'"
    fi

    local iso_dir="${workdir}/iso"
    local mbr_img="${workdir}/isohdpfx.bin"
    local initrd_gz="${iso_dir}/install.amd/initrd.gz"

    log_info "Extracting source ISO (${ISO_INPUT})..."
    run_cmd mkdir -p "$iso_dir"
    run_cmd xorriso -osirrox on -indev "$ISO_INPUT" -extract / "$iso_dir"
    run_cmd chmod -R u+w "$iso_dir"

    # Extract MBR template from the original hybrid ISO for BIOS bootability
    log_info "Extracting hybrid MBR template from source ISO..."
    run_cmd dd if="$ISO_INPUT" bs=1 count=432 of="$mbr_img" status=none

    # Embed sanitized installation suite into ISO for offline late_command post-install
    if [[ "$embed_suite" == "true" && -z "${PRESEED_FILE_OVERRIDE:-}" ]]; then
        local iso_suite_dir="${iso_dir}/debian-install"
        log_info "Embedding Debian Installation Suite into ISO (/cdrom/debian-install) for offline post-install..."
        if [[ "${DRY_RUN:-false}" == "true" ]]; then
            log_info "[DRY-RUN] Stage sanitized suite + install-snapshot.conf into ${iso_suite_dir}"
        else
            mkdir -p "$iso_suite_dir"
            local item
            for item in debian-install.sh config hosts lib profiles scripts templates; do
                if [[ -e "${REPO_ROOT}/${item}" ]]; then
                    cp -a "${REPO_ROOT}/${item}" "${iso_suite_dir}/"
                fi
            done
            rm -f "${iso_suite_dir}/config/secrets.conf"
            save_config_file "${iso_suite_dir}/config/install-snapshot.conf"
        fi
    fi

    # Inject preseed.cfg into initrd.gz
    log_info "Injecting ${preseed_src} into initrd.gz..."
    if [[ "${DRY_RUN:-false}" == "true" ]]; then
        log_info "[DRY-RUN] gunzip ${initrd_gz} && echo preseed.cfg | cpio -H newc -o -A -F ${initrd_gz%.gz} && gzip ${initrd_gz%.gz}"
    else
        [[ -f "$initrd_gz" ]] || die "Expected initrd not found at ${initrd_gz} (is this an amd64 Debian netinst ISO?)"
        local initrd_tmp="${workdir}/initrd_inject"
        mkdir -p "$initrd_tmp"
        cp "$preseed_src" "${initrd_tmp}/preseed.cfg"
        gunzip "$initrd_gz"
        (
            cd "$initrd_tmp"
            printf 'preseed.cfg\n' | cpio -H newc -o -A -F "${initrd_gz%.gz}"
        )
        gzip -9 "${initrd_gz%.gz}"
    fi

    # Patch ISOLINUX (BIOS) boot menu for automated boot
    local isolinux_cfg="${iso_dir}/isolinux/isolinux.cfg"
    if [[ -f "$isolinux_cfg" || "${DRY_RUN:-false}" == "true" ]]; then
        log_info "Configuring ISOLINUX automated boot entry..."
        cat <<'EOF' | write_file_content "${iso_dir}/isolinux/txt.cfg" 0644
default auto-install
label auto-install
    menu label ^Automated Debian Install (Preseed)
    kernel /install.amd/vmlinuz
    append auto=true priority=critical vga=788 initrd=/install.amd/initrd.gz --- quiet
EOF
        cat <<'EOF' | write_file_content "${iso_dir}/isolinux/isolinux.cfg" 0644
path
include txt.cfg
default auto-install
prompt 0
timeout 30
EOF
    fi

    # Patch GRUB (UEFI) boot menu: prepend automated default while preserving existing entries (e.g. Rescue)
    local grub_cfg="${iso_dir}/boot/grub/grub.cfg"
    if [[ -f "$grub_cfg" || "${DRY_RUN:-false}" == "true" ]]; then
        log_info "Configuring GRUB UEFI automated boot entry (preserving existing fallback entries)..."
        local existing_grub=""
        if [[ "${DRY_RUN:-false}" != "true" && -f "$grub_cfg" ]]; then
            existing_grub="$(sed -E '/^[[:space:]]*set[[:space:]]+(default|timeout)=/d' "$grub_cfg")"
        fi
        {
            cat <<'EOF'
set default="0"
set timeout=3

menuentry "Automated Debian Install (Preseed)" {
    set background_color=black
    linux  /install.amd/vmlinuz auto=true priority=critical vga=788 --- quiet
    initrd /install.amd/initrd.gz
}
EOF
            if [[ -n "$existing_grub" ]]; then
                printf '\n# --- Original Debian Netinst GRUB Entries ---\n%s\n' "$existing_grub"
            fi
        } | write_file_content "$grub_cfg" 0644
    fi

    # Regenerate md5sum.txt
    log_info "Regenerating md5sum.txt..."
    if [[ "${DRY_RUN:-false}" == "true" ]]; then
        log_info "[DRY-RUN] (cd ${iso_dir} && find -follow -type f ! -name md5sum.txt -print0 | xargs -0 md5sum > md5sum.txt)"
    else
        (
            cd "$iso_dir"
            chmod u+w md5sum.txt 2>/dev/null || true
            find . -follow -type f ! -name md5sum.txt ! -path './isolinux/*' -print0 \
                | xargs -0 md5sum > md5sum.txt
        )
    fi

    # Repack hybrid BIOS + UEFI ISO
    log_info "Building remastered hybrid ISO at ${ISO_OUTPUT}..."
    run_cmd mkdir -p "$(dirname "$ISO_OUTPUT")"
    run_cmd xorriso -as mkisofs \
        -r -V "DEBIAN_PRESEED" \
        -o "$ISO_OUTPUT" \
        -J -joliet-long \
        -isohybrid-mbr "$mbr_img" \
        -b isolinux/isolinux.bin \
        -c isolinux/boot.cat \
        -boot-load-size 4 -boot-info-table -no-emul-boot \
        -eltorito-alt-boot \
        -e boot/grub/efi.img \
        -no-emul-boot -isohybrid-gpt-basdat \
        "$iso_dir"

    if [[ -n "${LUKS_PASSPHRASE:-}" && "${USE_LUKS:-false}" == "true" ]]; then
        log_warn "LUKS passphrase was embedded in the ISO's initrd.gz; restricting '${ISO_OUTPUT}' to mode 0600."
        run_cmd chmod 0600 "$ISO_OUTPUT"
    fi

    log_ok "Remastered unattended ISO created at ${ISO_OUTPUT}."
}

if [[ "${BASH_SOURCE[0]}" == "$0" ]]; then
    load_config "$REPO_ROOT"
    validate_config "iso"
    run_build_preseed_iso
fi
