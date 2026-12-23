#!/usr/bin/env bash
# Unified CLI entrypoint for the Debian Installation Suite.
set -euo pipefail

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
export REPO_ROOT="$SCRIPT_DIR"

# shellcheck source=lib/common.sh
source "${REPO_ROOT}/lib/common.sh"
# shellcheck source=lib/config.sh
source "${REPO_ROOT}/lib/config.sh"
# shellcheck source=lib/ui.sh
source "${REPO_ROOT}/lib/ui.sh"

usage() {
    cat <<'EOF'
Debian Installation Suite

Usage:
  ./debian-install.sh <command> [options]

Commands:
  wizard        archinstall-style interactive TUI wizard (Python curses + whiptail/bash fallback)
  install       From-scratch disk installation via debootstrap (run from live ISO)
  post-install  Idempotent post-install provisioning (base, server, dev, desktop)
  preseed       Generate and validate a Debian Installer preseed.cfg
  iso           Remaster a Debian netinst ISO with an embedded preseed.cfg
  validate      Load and validate a configuration file without making changes
  help          Show this help message

Options:
      --host <name>          Load host preset from hosts/<name>.conf (desktop, laptop, vm, work, server)
  -c, --config <file>        Path to custom .conf file (overrides default.conf and --host)
  -s, --secrets <file>       Path to secrets.conf file (hashed passwords / LUKS passphrase)
  -n, --dry-run              Print actions without modifying disks, packages, or system files
  -y, --yes                  Skip interactive confirmation prompts
      --non-interactive      Fail instead of prompting for missing input
  -v, --verbose              Enable debug logging
      --log <file>           Write logs to <file>

Quick Overrides:
      --release <name>       Debian release (default: trixie; e.g., bookworm, forky, sid)
      --backports            Enable Debian Backports repository (default)
      --no-backports         Disable Debian Backports repository
      --backports-kernel     Install newer kernel & firmware from backports
      --disk <device>        Target disk for 'install' (e.g., /dev/vda)
      --user <name>          Primary username (prompted interactively if unset)
      --fs <type>            Root filesystem: ext4 | btrfs | xfs
      --boot-mode <mode>     Boot mode: auto | uefi | bios
      --luks                 Enable LUKS2 full-disk encryption
      --tpm2                 Enable TPM2 LUKS2 auto-unlock (requires --luks)
      --lvm                  Enable LVM
      --swap <mode>          Swap mode: zram | swapfile | partition | none
      --profiles <list>      Comma-separated profiles: base,server,dev,desktop,gaming,media,office,work
      --desktop <de>         Desktop environment: none | gnome | kde | xfce
      --laptop               Enable laptop lid-switch tuning
      --vm                   Force VM guest optimization mode
      --output <file>        Output path for preseed.cfg
      --iso-input <file>     Input Debian netinst ISO path (for 'iso')
      --iso-output <file>    Output remastered ISO path (for 'iso')

Examples:
  ./debian-install.sh wizard
  ./debian-install.sh validate --host work
  ./debian-install.sh preseed --host server --output output/preseed.cfg
  sudo ./debian-install.sh post-install --host work --dry-run
  sudo ./debian-install.sh install --host laptop --disk /dev/nvme0n1 --dry-run
EOF
}

main() {
    if (( $# == 0 )); then
        usage
        exit 0
    fi

    local cmd="$1"
    shift

    if [[ "$cmd" == "-h" || "$cmd" == "--help" || "$cmd" == "help" ]]; then
        usage
        exit 0
    fi

    local host_name=""
    local user_config=""
    local secrets_file=""

    # Deferred CLI overrides (applied after config file load)
    local ov_release="" ov_backports="" ov_bp_kernel="" ov_disk="" ov_user="" ov_fs="" ov_boot="" ov_luks="" ov_tpm2="" ov_lvm=""
    local ov_swap="" ov_profiles="" ov_desktop="" ov_laptop="" ov_vm="" ov_preseed_out=""
    local ov_iso_in="" ov_iso_out=""

    while (( $# > 0 )); do
        case "$1" in
            --host)           host_name="${2:?Missing value for $1}"; shift 2 ;;
            -c|--config)      user_config="${2:?Missing value for $1}"; shift 2 ;;
            -s|--secrets)     secrets_file="${2:?Missing value for $1}"; shift 2 ;;
            -n|--dry-run)     DRY_RUN="true"; shift ;;
            -y|--yes)         AUTO_YES="true"; shift ;;
            --non-interactive) NON_INTERACTIVE="true"; shift ;;
            -v|--verbose)     VERBOSE="true"; shift ;;
            --log)            LOG_FILE="${2:?Missing value for $1}"; shift 2 ;;
            --release)        ov_release="${2:?Missing value for $1}"; shift 2 ;;
            --backports)      ov_backports="true"; shift ;;
            --no-backports)   ov_backports="false"; shift ;;
            --backports-kernel) ov_bp_kernel="true"; shift ;;
            --disk)           ov_disk="${2:?Missing value for $1}"; shift 2 ;;
            --user|--username) ov_user="${2:?Missing value for $1}"; shift 2 ;;
            --fs)             ov_fs="${2:?Missing value for $1}"; shift 2 ;;
            --boot-mode)      ov_boot="${2:?Missing value for $1}"; shift 2 ;;
            --luks)           ov_luks="true"; shift ;;
            --tpm2)           ov_tpm2="true"; shift ;;
            --lvm)            ov_lvm="true"; shift ;;
            --swap)           ov_swap="${2:?Missing value for $1}"; shift 2 ;;
            --profiles)       ov_profiles="${2:?Missing value for $1}"; shift 2 ;;
            --desktop)        ov_desktop="${2:?Missing value for $1}"; shift 2 ;;
            --laptop)         ov_laptop="true"; shift ;;
            --vm)             ov_vm="true"; shift ;;
            --output)         ov_preseed_out="${2:?Missing value for $1}"; shift 2 ;;
            --iso-input)      ov_iso_in="${2:?Missing value for $1}"; shift 2 ;;
            --iso-output)     ov_iso_out="${2:?Missing value for $1}"; shift 2 ;;
            -h|--help)        usage; exit 0 ;;
            *)                die "Unknown option: $1 (run './debian-install.sh help' for usage)" ;;
        esac
    done

    export DRY_RUN VERBOSE NON_INTERACTIVE AUTO_YES LOG_FILE
    init_logging

    load_config "$REPO_ROOT" "$user_config" "$secrets_file" "$host_name"

    # Apply CLI overrides
    [[ -n "$ov_release" ]]     && DEBIAN_RELEASE="$ov_release"
    [[ -n "$ov_backports" ]]   && ENABLE_BACKPORTS="$ov_backports"
    [[ -n "$ov_bp_kernel" ]]   && USE_BACKPORTS_KERNEL="$ov_bp_kernel"
    [[ -n "$ov_disk" ]]        && TARGET_DISK="$ov_disk"
    [[ -n "$ov_user" ]]        && USERNAME="$ov_user"
    [[ -n "$ov_fs" ]]          && FILESYSTEM="$ov_fs"
    [[ -n "$ov_boot" ]]        && BOOT_MODE="$ov_boot"
    [[ -n "$ov_luks" ]]        && USE_LUKS="$ov_luks"
    [[ -n "$ov_tpm2" ]]        && ENABLE_TPM2="$ov_tpm2"
    [[ -n "$ov_lvm" ]]         && USE_LVM="$ov_lvm"
    [[ -n "$ov_swap" ]]        && SWAP_MODE="$ov_swap"
    [[ -n "$ov_profiles" ]]    && PROFILES="$ov_profiles"
    [[ -n "$ov_desktop" ]]     && DESKTOP_ENV="$ov_desktop"
    [[ -n "$ov_laptop" ]]      && ENABLE_LAPTOP="$ov_laptop"
    [[ -n "$ov_vm" ]]          && IS_VM="$ov_vm"
    [[ -n "$ov_preseed_out" ]] && PRESEED_OUTPUT="$ov_preseed_out"
    [[ -n "$ov_iso_in" ]]      && ISO_INPUT="$ov_iso_in"
    [[ -n "$ov_iso_out" ]]     && ISO_OUTPUT="$ov_iso_out"

    if [[ "$cmd" == "wizard" ]]; then
        WIZARD_NEXT_CMD=""
        run_wizard
        if [[ "$WIZARD_NEXT_CMD" == "exit" || -z "$WIZARD_NEXT_CMD" ]]; then
            log_ok "Wizard finished."
            exit 0
        fi
        cmd="$WIZARD_NEXT_CMD"
    fi

    case "$cmd" in
        validate)
            validate_config "general"
            log_ok "Configuration is valid (release=${DEBIAN_RELEASE}, fs=${FILESYSTEM}, profiles=${PROFILES})."
            ;;
        install)
            validate_config "install"
            # shellcheck source=scripts/install-from-scratch.sh
            source "${REPO_ROOT}/scripts/install-from-scratch.sh"
            run_from_scratch_install
            ;;
        post-install)
            validate_config "post-install"
            # shellcheck source=scripts/post-install.sh
            source "${REPO_ROOT}/scripts/post-install.sh"
            run_post_install
            ;;
        preseed)
            validate_config "preseed"
            # shellcheck source=scripts/generate-preseed.sh
            source "${REPO_ROOT}/scripts/generate-preseed.sh"
            run_generate_preseed
            ;;
        iso)
            validate_config "iso"
            # shellcheck source=scripts/build-preseed-iso.sh
            source "${REPO_ROOT}/scripts/build-preseed-iso.sh"
            run_build_preseed_iso
            ;;
        *)
            die "Unknown command: '$cmd'. Run './debian-install.sh help' for usage."
            ;;
    esac
}

main "$@"
