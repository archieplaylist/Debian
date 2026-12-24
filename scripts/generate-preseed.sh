#!/usr/bin/env bash
# Generates and validates a Debian Installer preseed.cfg from shared config + secrets.
set -euo pipefail

_PRESEED_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
REPO_ROOT="${REPO_ROOT:-$_PRESEED_DIR}"

# shellcheck source=lib/common.sh
source "${REPO_ROOT}/lib/common.sh"
# shellcheck source=lib/config.sh
source "${REPO_ROOT}/lib/config.sh"

_build_account_block() {
    local block=""
    if [[ "${DISABLE_ROOT_LOGIN:-true}" == "true" ]]; then
        block+="d-i passwd/root-login boolean false"$'\n'
    else
        block+="d-i passwd/root-login boolean true"$'\n'
        block+="d-i passwd/root-password-crypted password ${ROOT_PASSWORD_HASH}"$'\n'
    fi

    block+="d-i passwd/user-fullname string ${USER_FULLNAME}"$'\n'
    block+="d-i passwd/username string ${USERNAME}"$'\n'
    block+="d-i passwd/user-password-crypted password ${USER_PASSWORD_HASH}"$'\n'
    block+="d-i passwd/user-default-groups string ${USER_GROUPS}"
    printf '%s' "$block"
}

_size_to_mb() {
    local raw="${1^^}"
    if [[ "$raw" =~ ^([0-9]+)G$ ]]; then
        printf '%d' $(( BASH_REMATCH[1] * 1024 ))
    elif [[ "$raw" =~ ^([0-9]+)M$ ]]; then
        printf '%d' "${BASH_REMATCH[1]}"
    else
        printf '1024'
    fi
}

_build_partman_block() {
    local method="regular"
    if [[ "${USE_LUKS:-false}" == "true" ]]; then
        method="crypto"
    elif [[ "${USE_LVM:-false}" == "true" ]]; then
        method="lvm"
    fi

    local disk_line=""
    if [[ -n "${TARGET_DISK:-}" ]]; then
        disk_line="d-i partman-auto/disk string ${TARGET_DISK}"$'\n'
    fi

    local lvm_flag=""
    if [[ "$method" == "lvm" || "$method" == "crypto" ]]; then
        lvm_flag="\$lvmok{ } "
    fi

    local efi_mb boot_mb swap_mb
    efi_mb="$(_size_to_mb "${EFI_PART_SIZE:-512M}")"
    boot_mb="$(_size_to_mb "${BOOT_PART_SIZE:-1G}")"
    swap_mb="$(_size_to_mb "${SWAP_SIZE:-4G}")"

    local swap_recipe=""
    if [[ "${SWAP_MODE:-zram}" == "partition" ]]; then
        swap_recipe="    ${swap_mb} ${swap_mb} ${swap_mb} linux-swap ${lvm_flag}method{ swap } format{ } . \\"
    fi

    local block=""
    block+="${disk_line}"
    block+="d-i partman-auto/method string ${method}"$'\n'
    block+="d-i partman/default_filesystem string ${FILESYSTEM}"$'\n'

    if [[ "$method" == "lvm" || "$method" == "crypto" ]]; then
        block+="d-i partman-lvm/device_remove_lvm boolean true"$'\n'
        block+="d-i partman-lvm/confirm boolean true"$'\n'
        block+="d-i partman-lvm/confirm_nooverwrite boolean true"$'\n'
        block+="d-i partman-auto-lvm/guided_size string max"$'\n'
        block+="d-i partman-auto-lvm/new_vg_name string ${LVM_VG_NAME}"$'\n'
    fi

    if [[ "$method" == "crypto" ]]; then
        block+="d-i partman-crypto/erase_data boolean false"$'\n'
        if [[ -n "${LUKS_PASSPHRASE:-}" && "${DRY_RUN:-false}" != "true" ]]; then
            log_warn "Embedding LUKS passphrase in preseed.cfg — protect '${PRESEED_OUTPUT}' with chmod 600 and delete after install!"
            block+="d-i partman-crypto/passphrase password ${LUKS_PASSPHRASE}"$'\n'
            block+="d-i partman-crypto/passphrase-again password ${LUKS_PASSPHRASE}"$'\n'
        else
            block+="# LUKS passphrase intentionally omitted — Debian Installer will prompt interactively at boot."$'\n'
        fi
    fi

    block+="d-i partman-md/device_remove_md boolean true"$'\n'
    block+="d-i partman-auto/choose_recipe select custom-recipe"$'\n'
    block+="d-i partman-auto/expert_recipe string \\"$'\n'
    block+="  custom-recipe :: \\"$'\n'
    block+="    1 1 1 free \\"$'\n'
    block+="      \$iflabel{ gpt } \$reusemethod{ } method{ biosgrub } . \\"$'\n'
    block+="    ${efi_mb} ${efi_mb} ${efi_mb} fat32 \\"$'\n'
    block+="      \$iflabel{ gpt } \$reusemethod{ } method{ efi } format{ } . \\"$'\n'
    block+="    ${boot_mb} ${boot_mb} ${boot_mb} ext4 \\"$'\n'
    block+="      \$primary{ } \$bootable{ } method{ format } format{ } \\"$'\n'
    block+="      use_filesystem{ } filesystem{ ext4 } mountpoint{ /boot } . \\"$'\n'
    if [[ -n "$swap_recipe" ]]; then
        block+="${swap_recipe}"$'\n'
    fi
    block+="    4096 10000 -1 ${FILESYSTEM} \\"$'\n'
    block+="      ${lvm_flag}method{ format } format{ } \\"$'\n'
    block+="      use_filesystem{ } filesystem{ ${FILESYSTEM} } mountpoint{ / } ."$'\n'

    if [[ "${SWAP_MODE:-zram}" != "partition" ]]; then
        block+="d-i partman-basicfilesystems/no_swap boolean false"$'\n'
    fi

    block+="d-i partman-partitioning/confirm_write_new_label boolean true"$'\n'
    block+="d-i partman/choose_partition select finish"$'\n'
    block+="d-i partman/confirm boolean true"$'\n'
    block+="d-i partman/confirm_nooverwrite boolean true"

    printf '%s' "$block"
}

_build_late_command_block() {
    local -a cmds=()

    if [[ -n "${SSH_AUTHORIZED_KEYS:-}" ]]; then
        local esc_key="${SSH_AUTHORIZED_KEYS//\'/\'\\\'\'}"
        cmds+=("in-target mkdir -p /home/${USERNAME}/.ssh")
        cmds+=("in-target sh -c 'printf \"%s\\n\" '\''${esc_key}'\'' > /home/${USERNAME}/.ssh/authorized_keys'")
        cmds+=("in-target chmod 700 /home/${USERNAME}/.ssh")
        cmds+=("in-target chmod 600 /home/${USERNAME}/.ssh/authorized_keys")
        cmds+=("in-target chown -R ${USERNAME}:${USERNAME} /home/${USERNAME}/.ssh")
    fi

    if [[ "${PRESEED_LATE_POST_INSTALL:-true}" == "true" ]]; then
        if [[ "${_ISO_EMBEDDED_SUITE:-false}" == "true" && -z "${PRESEED_POST_INSTALL_URL:-}" ]]; then
            cmds+=("cp -a /cdrom/debian-install /target/root/debian-install")
            cmds+=("in-target /root/debian-install/debian-install.sh post-install --config /root/debian-install/config/install-snapshot.conf --non-interactive --yes")
        elif [[ -n "${PRESEED_POST_INSTALL_URL:-}" ]]; then
            local esc_url="${PRESEED_POST_INSTALL_URL//\'/\'\\\'\'}"
            local esc_profs="${PROFILES//\'/\'\\\'\'}"
            cmds+=("in-target curl -fsSL '${esc_url}' -o /root/post-install-bundle.tar.gz")
            cmds+=("in-target mkdir -p /root/debian-install")
            cmds+=("in-target tar -xzf /root/post-install-bundle.tar.gz -C /root/debian-install")
            cmds+=("in-target /root/debian-install/debian-install.sh post-install --profiles '${esc_profs}' --non-interactive --yes")
        fi
    fi

    if (( ${#cmds[@]} == 0 )); then
        printf '# No late_command configured'
        return 0
    fi

    local joined=""
    local c
    for c in "${cmds[@]}"; do
        if [[ -z "$joined" ]]; then
            joined="$c"
        else
            joined="${joined}; ${c}"
        fi
    done

    printf 'd-i preseed/late_command string %s' "$joined"
}

run_generate_preseed() {
    local tmpl="${REPO_ROOT}/templates/preseed.cfg.tmpl"
    [[ -f "$tmpl" ]] || die "Preseed template not found: $tmpl"

    resolve_user_identity
    resolve_secrets "true" "false"

    # Parse mirror host and path from DEBIAN_MIRROR (e.g. http://deb.debian.org/debian)
    local mirror_no_proto="${DEBIAN_MIRROR#http://}"
    mirror_no_proto="${mirror_no_proto#https://}"
    local mirror_host="${mirror_no_proto%%/*}"
    local mirror_path="/${mirror_no_proto#*/}"
    [[ "$mirror_host" == "$mirror_no_proto" ]] && mirror_path="/debian"

    # Parse security mirror host from DEBIAN_SECURITY_MIRROR
    local sec_no_proto="${DEBIAN_SECURITY_MIRROR#http://}"
    sec_no_proto="${sec_no_proto#https://}"
    local security_host="${sec_no_proto%%/*}"
    [[ -z "$security_host" ]] && security_host="security.debian.org"

    local en_contrib="false" en_nonfree="false" en_nonfree_fw="false"
    local padded_comps=" ${DEBIAN_COMPONENTS} "
    [[ "$padded_comps" == *" contrib "* ]] && en_contrib="true"
    [[ "$padded_comps" == *" non-free "* ]] && en_nonfree="true"
    [[ "$padded_comps" == *" non-free-firmware "* ]] && en_nonfree_fw="true"

    local apt_services="security, updates"
    if [[ "${ENABLE_BACKPORTS:-true}" == "true" ]]; then
        case "$DEBIAN_RELEASE" in
            trixie|stable)
                apt_services="security, updates, backports"
                ;;
        esac
    fi

    local -a tasks=(standard)
    is_profile_enabled "server" && tasks+=(ssh-server)
    if is_profile_enabled "desktop"; then
        case "$DESKTOP_ENV" in
            gnome) tasks+=(desktop gnome-desktop) ;;
            kde)   tasks+=(desktop kde-desktop) ;;
            xfce)  tasks+=(desktop xfce-desktop) ;;
        esac
    fi
    local tasksel_list=""
    local task_item
    for task_item in "${tasks[@]}"; do
        tasksel_list+="${tasksel_list:+, }${task_item}"
    done

    local extra_pkgs="sudo curl ca-certificates git"
    is_profile_enabled "server" && extra_pkgs+=" openssh-server ufw fail2ban"
    [[ "$FILESYSTEM" == "btrfs" ]] && extra_pkgs+=" btrfs-progs"
    [[ "$FILESYSTEM" == "xfs" ]] && extra_pkgs+=" xfsprogs"

    local account_block partman_block late_block
    account_block="$(_build_account_block)"
    partman_block="$(_build_partman_block)"
    late_block="$(_build_late_command_block)"

    local content
    content="$(cat "$tmpl")"

    # Perform exact string replacements safely (disable Bash 5.2+ patsub_replacement so '&' / '\' stay literal)
    local _restore_patsub="false"
    if shopt -q patsub_replacement 2>/dev/null; then
        shopt -u patsub_replacement
        _restore_patsub="true"
    fi
    content="${content//\{\{DEBIAN_RELEASE\}\}/${DEBIAN_RELEASE}}"
    content="${content//\{\{FILESYSTEM\}\}/${FILESYSTEM}}"
    content="${content//\{\{USE_LUKS\}\}/${USE_LUKS}}"
    content="${content//\{\{USE_LVM\}\}/${USE_LVM}}"
    content="${content//\{\{LOCALE\}\}/${LOCALE}}"
    content="${content//\{\{KEYMAP\}\}/${KEYMAP}}"
    content="${content//\{\{HOSTNAME\}\}/${HOSTNAME}}"
    content="${content//\{\{DOMAIN\}\}/${DOMAIN}}"
    content="${content//\{\{MIRROR_HOST\}\}/${mirror_host}}"
    content="${content//\{\{MIRROR_PATH\}\}/${mirror_path}}"
    content="${content//\{\{SECURITY_MIRROR_HOST\}\}/${security_host}}"
    content="${content//\{\{TIMEZONE\}\}/${TIMEZONE}}"
    content="${content//\{\{ENABLE_NONFREE_FW\}\}/${en_nonfree_fw}}"
    content="${content//\{\{ENABLE_NONFREE\}\}/${en_nonfree}}"
    content="${content//\{\{ENABLE_CONTRIB\}\}/${en_contrib}}"
    content="${content//\{\{APT_SERVICES\}\}/${apt_services}}"
    content="${content//\{\{TASKSEL_LIST\}\}/${tasksel_list}}"
    content="${content//\{\{EXTRA_PACKAGES\}\}/${extra_pkgs}}"
    content="${content//\{\{ACCOUNT_BLOCK\}\}/${account_block}}"
    content="${content//\{\{PARTMAN_BLOCK\}\}/${partman_block}}"
    content="${content//\{\{LATE_COMMAND_BLOCK\}\}/${late_block}}"
    [[ "$_restore_patsub" == "true" ]] && shopt -s patsub_replacement

    log_info "Writing preseed configuration to ${PRESEED_OUTPUT}..."
    printf '%s\n' "$content" | write_file_content "$PRESEED_OUTPUT" 0600

    if [[ "${DRY_RUN:-false}" != "true" ]] && command -v debconf-set-selections >/dev/null 2>&1; then
        log_info "Validating preseed syntax with debconf-set-selections --checkonly..."
        if debconf-set-selections --checkonly "$PRESEED_OUTPUT"; then
            log_ok "Preseed syntax validated successfully."
        else
            die "Preseed validation failed for ${PRESEED_OUTPUT}."
        fi
    else
        log_debug "debconf-set-selections not available (or --dry-run); skipped debconf syntax check."
    fi

    log_ok "Preseed generated at ${PRESEED_OUTPUT}."
}

if [[ "${BASH_SOURCE[0]}" == "$0" ]]; then
    load_config "$REPO_ROOT"
    validate_config "preseed"
    run_generate_preseed
fi
