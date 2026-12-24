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
  post-install  Idempotent post-install provisioning (base, server, dev, desktop, gaming, media, office, work)
  preseed       Generate and validate a Debian Installer preseed.cfg
  iso           Remaster a Debian netinst ISO with an embedded preseed.cfg
  validate      Load and validate a configuration file without making changes
  help          Show this help message

Options:
      --host <name>              Load host preset from hosts/<name>.conf (desktop, laptop, vm, work, server)
  -c, --config <file>            Path to custom .conf file (overrides default.conf and --host)
  -s, --secrets <file>           Path to secrets.conf file (hashed passwords / LUKS passphrase)
  -n, --dry-run                  Print actions without modifying disks, packages, or system files
  -y, --yes                      Skip interactive confirmation prompts
      --non-interactive          Fail instead of prompting for missing input
  -v, --verbose                  Enable debug logging
      --log <file>               Write logs to <file>

Quick Overrides:
      --release <name>           Debian release (default: trixie; e.g., forky, sid)
      --arch <arch>              Target architecture: amd64 | arm64
      --backports / --no-backports
                                 Enable/disable Debian Backports repository
      --backports-kernel / --no-backports-kernel
                                 Enable/disable newer kernel & firmware from backports
      --hostname <name>          System hostname
      --timezone <tz>            System timezone (e.g., UTC, Asia/Jakarta)
      --locale <locale>          System locale (e.g., en_US.UTF-8)
      --keymap <keymap>          Keyboard layout (e.g., us)
      --user <name>              Primary username (prompted interactively if unset)
      --disk <device>            Target disk for 'install' (e.g., /dev/vda)
      --fs <type>                Root filesystem: ext4 | btrfs | xfs
      --boot-mode <mode>         Boot mode: auto | uefi | bios
      --secure-boot / --no-secure-boot
                                 Enable/disable signed UEFI Secure Boot (default: enabled)
      --luks / --no-luks         Enable/disable LUKS2 full-disk encryption
      --tpm2 / --no-tpm2         Enable/disable TPM2 LUKS2 auto-unlock (requires --luks)
      --lvm / --no-lvm           Enable/disable LVM
      --swap <mode>              Swap mode: zram | swapfile | partition | none
      --profiles <list>          Comma-separated profiles: base,server,dev,desktop,gaming,media,office,work
      --desktop <de>             Desktop environment: none | gnome | kde | xfce
      --gpu <vendor>             GPU driver: auto | intel | amd | nvidia | none
      --container-runtime <rt>   Container runtime: none | docker | podman
      --laptop / --no-laptop     Enable/disable laptop lid-switch tuning
      --vm / --no-vm             Enable/disable forced VM guest optimization mode
      --output <file>            Output path for preseed.cfg
      --preseed-file <file>      Use an existing preseed.cfg for 'iso' instead of regenerating
      --iso-input <file>         Input Debian netinst ISO path (for 'iso')
      --iso-output <file>        Output remastered ISO path (for 'iso')

Examples:
  ./debian-install.sh wizard
  ./debian-install.sh validate --host work
  ./debian-install.sh preseed --host server --user alice --output output/preseed.cfg
  sudo ./debian-install.sh post-install --host work --dry-run
  sudo ./debian-install.sh install --host laptop --disk /dev/nvme0n1 --dry-run
EOF
}

_require_arg() {
    local flag="$1"
    local argc="$2"
    if (( argc < 2 )); then
        die "Missing value for option: ${flag}"
    fi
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
    PRESEED_FILE_OVERRIDE=""

    # Deferred CLI overrides (applied after config file load)
    local ov_release="" ov_arch="" ov_backports="" ov_bp_kernel="" ov_hostname="" ov_timezone=""
    local ov_locale="" ov_keymap="" ov_disk="" ov_user="" ov_fs="" ov_boot="" ov_secure_boot=""
    local ov_luks="" ov_tpm2="" ov_lvm="" ov_swap="" ov_profiles="" ov_desktop="" ov_gpu=""
    local ov_ctr="" ov_laptop="" ov_vm="" ov_preseed_out="" ov_iso_in="" ov_iso_out=""

    while (( $# > 0 )); do
        case "$1" in
            --host)                _require_arg "$1" $#; host_name="$2"; shift 2 ;;
            -c|--config)           _require_arg "$1" $#; user_config="$2"; shift 2 ;;
            -s|--secrets)          _require_arg "$1" $#; secrets_file="$2"; shift 2 ;;
            -n|--dry-run)          DRY_RUN="true"; shift ;;
            -y|--yes)              AUTO_YES="true"; shift ;;
            --non-interactive)     NON_INTERACTIVE="true"; shift ;;
            -v|--verbose)          VERBOSE="true"; shift ;;
            --log)                 _require_arg "$1" $#; LOG_FILE="$2"; shift 2 ;;
            --release)             _require_arg "$1" $#; ov_release="$2"; shift 2 ;;
            --arch)                _require_arg "$1" $#; ov_arch="$2"; shift 2 ;;
            --backports)           ov_backports="true"; shift ;;
            --no-backports)        ov_backports="false"; shift ;;
            --backports-kernel)    ov_bp_kernel="true"; shift ;;
            --no-backports-kernel) ov_bp_kernel="false"; shift ;;
            --hostname)            _require_arg "$1" $#; ov_hostname="$2"; shift 2 ;;
            --timezone)            _require_arg "$1" $#; ov_timezone="$2"; shift 2 ;;
            --locale)              _require_arg "$1" $#; ov_locale="$2"; shift 2 ;;
            --keymap)              _require_arg "$1" $#; ov_keymap="$2"; shift 2 ;;
            --disk)                _require_arg "$1" $#; ov_disk="$2"; shift 2 ;;
            --user|--username)     _require_arg "$1" $#; ov_user="$2"; shift 2 ;;
            --fs)                  _require_arg "$1" $#; ov_fs="$2"; shift 2 ;;
            --boot-mode)           _require_arg "$1" $#; ov_boot="$2"; shift 2 ;;
            --secure-boot)         ov_secure_boot="true"; shift ;;
            --no-secure-boot)      ov_secure_boot="false"; shift ;;
            --luks)                ov_luks="true"; shift ;;
            --no-luks)             ov_luks="false"; shift ;;
            --tpm2)                ov_tpm2="true"; shift ;;
            --no-tpm2)             ov_tpm2="false"; shift ;;
            --lvm)                 ov_lvm="true"; shift ;;
            --no-lvm)              ov_lvm="false"; shift ;;
            --swap)                _require_arg "$1" $#; ov_swap="$2"; shift 2 ;;
            --profiles)            _require_arg "$1" $#; ov_profiles="$2"; shift 2 ;;
            --desktop)             _require_arg "$1" $#; ov_desktop="$2"; shift 2 ;;
            --gpu)                 _require_arg "$1" $#; ov_gpu="$2"; shift 2 ;;
            --container-runtime)   _require_arg "$1" $#; ov_ctr="$2"; shift 2 ;;
            --laptop)              ov_laptop="true"; shift ;;
            --no-laptop)           ov_laptop="false"; shift ;;
            --vm)                  ov_vm="true"; shift ;;
            --no-vm)               ov_vm="false"; shift ;;
            --output)              _require_arg "$1" $#; ov_preseed_out="$2"; shift 2 ;;
            --preseed-file)        _require_arg "$1" $#; PRESEED_FILE_OVERRIDE="$2"; shift 2 ;;
            --iso-input)           _require_arg "$1" $#; ov_iso_in="$2"; shift 2 ;;
            --iso-output)          _require_arg "$1" $#; ov_iso_out="$2"; shift 2 ;;
            -h|--help)             usage; exit 0 ;;
            *)                     die "Unknown option: $1 (run './debian-install.sh help' for usage)" ;;
        esac
    done

    export DRY_RUN VERBOSE NON_INTERACTIVE AUTO_YES LOG_FILE PRESEED_FILE_OVERRIDE
    init_logging

    load_config "$REPO_ROOT" "$user_config" "$secrets_file" "$host_name"

    # Apply CLI overrides
    [[ -n "$ov_release" ]]     && DEBIAN_RELEASE="$ov_release"
    [[ -n "$ov_arch" ]]        && DEBIAN_ARCH="$ov_arch"
    [[ -n "$ov_backports" ]]   && ENABLE_BACKPORTS="$ov_backports"
    [[ -n "$ov_bp_kernel" ]]   && USE_BACKPORTS_KERNEL="$ov_bp_kernel"
    [[ -n "$ov_hostname" ]]    && HOSTNAME="$ov_hostname"
    [[ -n "$ov_timezone" ]]    && TIMEZONE="$ov_timezone"
    [[ -n "$ov_locale" ]]      && LOCALE="$ov_locale"
    [[ -n "$ov_keymap" ]]      && KEYMAP="$ov_keymap"
    [[ -n "$ov_disk" ]]        && TARGET_DISK="$ov_disk"
    [[ -n "$ov_user" ]]        && USERNAME="$ov_user"
    [[ -n "$ov_fs" ]]          && FILESYSTEM="$ov_fs"
    [[ -n "$ov_boot" ]]        && BOOT_MODE="$ov_boot"
    [[ -n "$ov_secure_boot" ]] && ENABLE_SECURE_BOOT="$ov_secure_boot"
    if [[ -n "$ov_luks" ]]; then
        USE_LUKS="$ov_luks"
        if [[ "$ov_luks" == "false" && -z "$ov_tpm2" ]]; then
            ENABLE_TPM2="false"
        fi
    fi
    [[ -n "$ov_tpm2" ]]        && ENABLE_TPM2="$ov_tpm2"
    [[ -n "$ov_lvm" ]]         && USE_LVM="$ov_lvm"
    [[ -n "$ov_swap" ]]        && SWAP_MODE="$ov_swap"
    [[ -n "$ov_profiles" ]]    && PROFILES="$ov_profiles"
    [[ -n "$ov_desktop" ]]     && DESKTOP_ENV="$ov_desktop"
    [[ -n "$ov_gpu" ]]         && GPU_DRIVER="$ov_gpu"
    [[ -n "$ov_ctr" ]]         && CONTAINER_RUNTIME="$ov_ctr"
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
