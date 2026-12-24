#!/usr/bin/env bash
# Configuration loading, validation, and secret resolution.

if [[ -n "${_DEBIAN_CONFIG_LOADED:-}" ]]; then
    return 0
fi
readonly _DEBIAN_CONFIG_LOADED=1

# Known allowed configuration keys
readonly _VALID_CONFIG_KEYS=(
    DEBIAN_RELEASE DEBIAN_ARCH DEBIAN_MIRROR DEBIAN_SECURITY_MIRROR DEBIAN_COMPONENTS ENABLE_BACKPORTS USE_BACKPORTS_KERNEL
    HOSTNAME DOMAIN TIMEZONE LOCALE KEYMAP USERNAME USER_FULLNAME USER_GROUPS
    SSH_AUTHORIZED_KEYS DISABLE_ROOT_LOGIN SSH_PASSWORD_AUTH
    TARGET_DISK BOOT_MODE ENABLE_SECURE_BOOT FILESYSTEM BTRFS_SUBVOLUMES BTRFS_MOUNT_OPTS
    USE_LUKS LUKS_MAPPER_NAME ENABLE_TPM2 USE_LVM LVM_VG_NAME LVM_ROOT_SIZE
    SWAP_MODE ZRAM_PERCENT SWAP_SIZE EFI_PART_SIZE BOOT_PART_SIZE
    PROFILES DESKTOP_ENV INSTALL_FLATPAK GPU_DRIVER CONTAINER_RUNTIME
    IS_VM ENABLE_LAPTOP ENABLE_SMARTD RUN_POST_INSTALL_IN_CHROOT
    WORK_DATAFILE_UUID WORK_DATAFILE_MOUNT WORK_DATAFILE_FSTYPE WORK_DATAFILE_OPTS
    PRESEED_OUTPUT PRESEED_LATE_POST_INSTALL PRESEED_POST_INSTALL_URL
    ISO_INPUT ISO_OUTPUT
)

readonly _VALID_SECRET_KEYS=(
    USER_PASSWORD_HASH ROOT_PASSWORD_HASH LUKS_PASSPHRASE
)

_is_in_list() {
    local needle="$1"
    shift
    local item
    for item in "$@"; do
        if [[ "$item" == "$needle" ]]; then
            return 0
        fi
    done
    return 1
}

# Safely parse KEY="VALUE" or KEY=VALUE lines without executing arbitrary shell code.
_parse_kv_file() {
    local file="$1"
    local mode="${2:-config}" # config | secrets
    [[ -f "$file" ]] || die "Configuration file not found: $file"

    local line lineno=0
    while IFS= read -r line || [[ -n "$line" ]]; do
        lineno=$((lineno + 1))
        # Strip trailing CR if present
        line="${line%$'\r'}"
        # Trim leading whitespace
        line="${line#"${line%%[![:space:]]*}"}"
        # Skip empty lines and comments
        [[ -z "$line" || "$line" == \#* ]] && continue

        if [[ ! "$line" =~ ^([A-Za-z_][A-Za-z0-9_]*)=(.*)$ ]]; then
            die "Invalid syntax in $file line $lineno: $line"
        fi

        local key="${BASH_REMATCH[1]}"
        local val="${BASH_REMATCH[2]}"

        if [[ "$mode" == "config" ]]; then
            if _is_in_list "$key" "${_VALID_SECRET_KEYS[@]}"; then
                die "Security error: secret key '$key' found in config file $file (line $lineno). Put secrets in config/secrets.conf or environment variables instead."
            fi
            if ! _is_in_list "$key" "${_VALID_CONFIG_KEYS[@]}"; then
                log_warn "Unknown config key '$key' in $file (line $lineno) — ignoring."
                continue
            fi
        else
            if ! _is_in_list "$key" "${_VALID_SECRET_KEYS[@]}"; then
                log_warn "Unknown secret key '$key' in $file (line $lineno) — ignoring."
                continue
            fi
        fi

        # Strip inline comment when unquoted, or unwrap matching quotes with escape parity
        local dq_re='^"(([^"\\]|\\.)*)"[[:space:]]*(#.*)?$'
        local sq_re="^'([^']*)'[[:space:]]*(#.*)?$"
        if [[ "$val" =~ $dq_re ]]; then
            val="${BASH_REMATCH[1]}"
            val="${val//\\/$'\037'}"
            val="${val//$'\037'$'\037'/\\}"
            val="${val//$'\037'\"/\"}"
            val="${val//$'\037'/\\}"
        elif [[ "$val" =~ $sq_re ]]; then
            val="${BASH_REMATCH[1]}"
        else
            val="${val%%#*}"
            val="${val%"${val##*[![:space:]]}"}"
        fi

        printf -v "$key" '%s' "$val"
    done < "$file"
}

load_config() {
    local repo_root="$1"
    local user_config="${2:-}"
    local secrets_file="${3:-}"
    local host_name="${4:-}"

    # Snapshot any pre-set environment overrides for secrets
    local env_user_hash="${USER_PASSWORD_HASH:-}"
    local env_root_hash="${ROOT_PASSWORD_HASH:-}"
    local env_luks_pass="${LUKS_PASSPHRASE:-}"

    _parse_kv_file "${repo_root}/config/default.conf" "config"

    if [[ -n "$host_name" ]]; then
        local host_file="${repo_root}/hosts/${host_name}.conf"
        if [[ ! -f "$host_file" ]]; then
            local -a avail=()
            local hf
            for hf in "${repo_root}"/hosts/*.conf; do
                [[ -f "$hf" ]] && avail+=("$(basename "$hf" .conf)")
            done
            die "Unknown host preset '${host_name}' (not found: ${host_file}). Available hosts: ${avail[*]:-none}"
        fi
        log_debug "Loading host preset: $host_file"
        _parse_kv_file "$host_file" "config"
    fi

    if [[ -n "$user_config" ]]; then
        log_debug "Loading user config: $user_config"
        _parse_kv_file "$user_config" "config"
    fi

    # Load secrets: explicit file > default config/secrets.conf if present
    if [[ -n "$secrets_file" ]]; then
        log_debug "Loading secrets file: $secrets_file"
        _parse_kv_file "$secrets_file" "secrets"
    elif [[ -f "${repo_root}/config/secrets.conf" ]]; then
        log_debug "Loading default secrets file: ${repo_root}/config/secrets.conf"
        _parse_kv_file "${repo_root}/config/secrets.conf" "secrets"
    fi

    # Environment variables take precedence over files for secrets
    [[ -n "$env_user_hash" ]] && USER_PASSWORD_HASH="$env_user_hash"
    [[ -n "$env_root_hash" ]] && ROOT_PASSWORD_HASH="$env_root_hash"
    [[ -n "$env_luks_pass" ]] && LUKS_PASSPHRASE="$env_luks_pass"

    export USER_PASSWORD_HASH="${USER_PASSWORD_HASH:-}"
    export ROOT_PASSWORD_HASH="${ROOT_PASSWORD_HASH:-}"
    # Keep LUKS_PASSPHRASE unexported so child processes cannot read it from /proc/*/environ
    LUKS_PASSPHRASE="${LUKS_PASSPHRASE:-}"
}

validate_config() {
    local context="${1:-general}" # general | install | post-install | preseed | iso
    local errors=0

    case "${DEBIAN_RELEASE:-}" in
        trixie|forky|sid|stable|testing|unstable) ;;
        *)
            log_error "Unsupported DEBIAN_RELEASE: '${DEBIAN_RELEASE:-}' (expected: trixie, forky, sid, stable, testing, unstable)"
            errors=$((errors + 1))
            ;;
    esac

    case "${DEBIAN_ARCH:-}" in
        amd64|arm64) ;;
        *)
            log_error "Unsupported DEBIAN_ARCH: '${DEBIAN_ARCH:-}' (expected: amd64, arm64)"
            errors=$((errors + 1))
            ;;
    esac

    case "${BOOT_MODE:-}" in
        auto|uefi|bios) ;;
        *)
            log_error "Invalid BOOT_MODE: '${BOOT_MODE:-}' (expected: auto, uefi, bios)"
            errors=$((errors + 1))
            ;;
    esac

    case "${FILESYSTEM:-}" in
        ext4|btrfs|xfs) ;;
        *)
            log_error "Invalid FILESYSTEM: '${FILESYSTEM:-}' (expected: ext4, btrfs, xfs)"
            errors=$((errors + 1))
            ;;
    esac

    case "${SWAP_MODE:-}" in
        zram|swapfile|partition|none) ;;
        *)
            log_error "Invalid SWAP_MODE: '${SWAP_MODE:-}' (expected: zram, swapfile, partition, none)"
            errors=$((errors + 1))
            ;;
    esac

    case "${DESKTOP_ENV:-}" in
        none|gnome|kde|xfce) ;;
        *)
            log_error "Invalid DESKTOP_ENV: '${DESKTOP_ENV:-}' (expected: none, gnome, kde, xfce)"
            errors=$((errors + 1))
            ;;
    esac

    case "${GPU_DRIVER:-}" in
        auto|intel|amd|nvidia|none) ;;
        *)
            log_error "Invalid GPU_DRIVER: '${GPU_DRIVER:-}' (expected: auto, intel, amd, nvidia, none)"
            errors=$((errors + 1))
            ;;
    esac

    case "${CONTAINER_RUNTIME:-}" in
        none|docker|podman) ;;
        *)
            log_error "Invalid CONTAINER_RUNTIME: '${CONTAINER_RUNTIME:-}' (expected: none, docker, podman)"
            errors=$((errors + 1))
            ;;
    esac

    case "${IS_VM:-auto}" in
        auto|true|false) ;;
        *)
            log_error "Invalid IS_VM: '${IS_VM:-}' (expected: auto, true, false)"
            errors=$((errors + 1))
            ;;
    esac

    case "${ENABLE_SMARTD:-auto}" in
        auto|true|false) ;;
        *)
            log_error "Invalid ENABLE_SMARTD: '${ENABLE_SMARTD:-}' (expected: auto, true, false)"
            errors=$((errors + 1))
            ;;
    esac

    if [[ "${ZRAM_PERCENT:-auto}" != "auto" ]]; then
        if [[ ! "${ZRAM_PERCENT}" =~ ^[0-9]+$ ]] || (( ZRAM_PERCENT < 10 || ZRAM_PERCENT > 100 )); then
            log_error "Invalid ZRAM_PERCENT: '${ZRAM_PERCENT}' (expected: auto or integer 10..100)"
            errors=$((errors + 1))
        fi
    fi

    for bool_var in ENABLE_BACKPORTS USE_BACKPORTS_KERNEL ENABLE_SECURE_BOOT USE_LUKS ENABLE_TPM2 USE_LVM DISABLE_ROOT_LOGIN SSH_PASSWORD_AUTH INSTALL_FLATPAK ENABLE_LAPTOP RUN_POST_INSTALL_IN_CHROOT PRESEED_LATE_POST_INSTALL; do
        local bval="${!bool_var:-}"
        if [[ "$bval" != "true" && "$bval" != "false" ]]; then
            log_error "Invalid boolean for ${bool_var}: '${bval}' (expected: true or false)"
            errors=$((errors + 1))
        fi
    done

    # Strict format validation for config values interpolated into commands/configs
    local url_re='^https?://[^[:space:]'\''"]+$'
    local https_re='^https://[^[:space:]'\''"]+$'
    if [[ ! "${DEBIAN_MIRROR:-}" =~ $url_re ]]; then
        log_error "Invalid DEBIAN_MIRROR URL: '${DEBIAN_MIRROR:-}'"
        errors=$((errors + 1))
    fi
    if [[ ! "${DEBIAN_SECURITY_MIRROR:-}" =~ $url_re ]]; then
        log_error "Invalid DEBIAN_SECURITY_MIRROR URL: '${DEBIAN_SECURITY_MIRROR:-}'"
        errors=$((errors + 1))
    fi
    if [[ -n "${PRESEED_POST_INSTALL_URL:-}" && ! "${PRESEED_POST_INSTALL_URL}" =~ $https_re ]]; then
        log_error "Invalid PRESEED_POST_INSTALL_URL (must be https://...): '${PRESEED_POST_INSTALL_URL}'"
        errors=$((errors + 1))
    fi
    if [[ ! "${DEBIAN_COMPONENTS:-}" =~ ^[a-z0-9-]+([[:space:]]+[a-z0-9-]+)*$ ]]; then
        log_error "Invalid DEBIAN_COMPONENTS: '${DEBIAN_COMPONENTS:-}'"
        errors=$((errors + 1))
    fi
    if [[ ! "${LUKS_MAPPER_NAME:-}" =~ ^[A-Za-z0-9._-]+$ ]]; then
        log_error "Invalid LUKS_MAPPER_NAME: '${LUKS_MAPPER_NAME:-}'"
        errors=$((errors + 1))
    fi
    if [[ ! "${LVM_VG_NAME:-}" =~ ^[A-Za-z0-9._+-]+$ ]]; then
        log_error "Invalid LVM_VG_NAME: '${LVM_VG_NAME:-}'"
        errors=$((errors + 1))
    fi
    if [[ ! "${LVM_ROOT_SIZE:-}" =~ ^[0-9]+([KMGTPEkmgtpe]|%(FREE|VG|ORIGIN))?$ ]]; then
        log_error "Invalid LVM_ROOT_SIZE: '${LVM_ROOT_SIZE:-}'"
        errors=$((errors + 1))
    fi
    local sz_var
    for sz_var in EFI_PART_SIZE BOOT_PART_SIZE SWAP_SIZE; do
        if [[ ! "${!sz_var:-}" =~ ^[0-9]+[MGmg]$ ]]; then
            log_error "Invalid ${sz_var}: '${!sz_var:-}' (expected e.g. 512M, 1G, 4G)"
            errors=$((errors + 1))
        fi
    done
    if [[ ! "${TIMEZONE:-}" =~ ^[A-Za-z0-9_/+.-]+$ || "${TIMEZONE:-}" == *".."* ]]; then
        log_error "Invalid TIMEZONE: '${TIMEZONE:-}'"
        errors=$((errors + 1))
    fi
    if [[ ! "${LOCALE:-}" =~ ^[A-Za-z0-9_.@-]+$ ]]; then
        log_error "Invalid LOCALE: '${LOCALE:-}'"
        errors=$((errors + 1))
    fi
    if [[ ! "${KEYMAP:-}" =~ ^[A-Za-z0-9_+-]+$ ]]; then
        log_error "Invalid KEYMAP: '${KEYMAP:-}'"
        errors=$((errors + 1))
    fi
    if [[ -n "${DOMAIN:-}" && ! "${DOMAIN}" =~ ^[a-zA-Z0-9]([a-zA-Z0-9.-]{0,251}[a-zA-Z0-9])?$ ]]; then
        log_error "Invalid DOMAIN: '${DOMAIN}'"
        errors=$((errors + 1))
    fi
    if [[ -n "${USER_GROUPS:-}" && ! "${USER_GROUPS}" =~ ^[a-z_][a-z0-9_-]*(,[a-z_][a-z0-9_-]*)*$ ]]; then
        log_error "Invalid USER_GROUPS: '${USER_GROUPS}'"
        errors=$((errors + 1))
    fi
    if [[ -n "${WORK_DATAFILE_UUID:-}" && ! "${WORK_DATAFILE_UUID}" =~ ^[A-Fa-f0-9-]+$ ]]; then
        log_error "Invalid WORK_DATAFILE_UUID: '${WORK_DATAFILE_UUID}'"
        errors=$((errors + 1))
    fi
    local mnt_re='^/[^[:space:]'\''"$]+$'
    if [[ -n "${WORK_DATAFILE_MOUNT:-}" && ! "${WORK_DATAFILE_MOUNT}" =~ $mnt_re ]]; then
        log_error "Invalid WORK_DATAFILE_MOUNT: '${WORK_DATAFILE_MOUNT}'"
        errors=$((errors + 1))
    fi
    if [[ -n "${WORK_DATAFILE_FSTYPE:-}" && ! "${WORK_DATAFILE_FSTYPE}" =~ ^[a-z0-9]+$ ]]; then
        log_error "Invalid WORK_DATAFILE_FSTYPE: '${WORK_DATAFILE_FSTYPE}'"
        errors=$((errors + 1))
    fi
    if [[ -n "${WORK_DATAFILE_OPTS:-}" && ! "${WORK_DATAFILE_OPTS}" =~ ^[A-Za-z0-9_,=.+-]+$ ]]; then
        log_error "Invalid WORK_DATAFILE_OPTS: '${WORK_DATAFILE_OPTS}'"
        errors=$((errors + 1))
    fi

    # Validate profiles
    local IFS=','
    local p
    for p in ${PROFILES:-}; do
        p="${p// /}"
        case "$p" in
            base|server|dev|desktop|gaming|media|office|work) ;;
            "") ;;
            *)
                log_error "Unknown profile in PROFILES: '$p' (expected: base, server, dev, desktop, gaming, media, office, work)"
                errors=$((errors + 1))
                ;;
        esac
    done

    if [[ "${ENABLE_TPM2:-false}" == "true" && "${USE_LUKS:-false}" != "true" ]]; then
        log_error "ENABLE_TPM2=true requires USE_LUKS=true."
        errors=$((errors + 1))
    fi

    if is_profile_enabled "desktop" && [[ "${DESKTOP_ENV:-none}" == "none" ]]; then
        log_warn "Profile 'desktop' is enabled but DESKTOP_ENV=none; defaulting DESKTOP_ENV=gnome."
        DESKTOP_ENV="gnome"
    fi

    if [[ ! "${HOSTNAME:-}" =~ ^[a-zA-Z0-9]([a-zA-Z0-9-]{0,61}[a-zA-Z0-9])?$ ]]; then
        log_error "Invalid HOSTNAME: '${HOSTNAME:-}'"
        errors=$((errors + 1))
    fi

    if [[ -n "${USERNAME:-}" ]] && ! is_valid_username "${USERNAME}"; then
        log_error "Invalid USERNAME: '${USERNAME}' (must match ^[a-z_][a-z0-9_-]{0,31}\$ and cannot be 'root')"
        errors=$((errors + 1))
    fi

    # Validate password hash formats if supplied (prevent accidental plaintext)
    if [[ -n "${USER_PASSWORD_HASH:-}" && ! "${USER_PASSWORD_HASH}" =~ ^\$[56y]\$ ]]; then
        log_error "USER_PASSWORD_HASH does not look like a crypt hash (\$6\$... / \$y\$...). Never store plaintext passwords!"
        errors=$((errors + 1))
    fi
    if [[ -n "${ROOT_PASSWORD_HASH:-}" && ! "${ROOT_PASSWORD_HASH}" =~ ^\$[56y]\$ ]]; then
        log_error "ROOT_PASSWORD_HASH does not look like a crypt hash (\$6\$... / \$y\$...). Never store plaintext passwords!"
        errors=$((errors + 1))
    fi

    # Context-specific requirements
    if [[ "$context" == "install" ]]; then
        if [[ -z "${TARGET_DISK:-}" ]]; then
            log_error "TARGET_DISK is required for from-scratch installation (e.g., /dev/vda or /dev/nvme0n1)."
            errors=$((errors + 1))
        fi
    fi

    if [[ "$context" == "iso" ]]; then
        if [[ -z "${ISO_INPUT:-}" ]]; then
            log_error "ISO_INPUT is required for ISO remastering (path to Debian netinst ISO)."
            errors=$((errors + 1))
        fi
    fi

    if (( errors > 0 )); then
        die "Configuration validation failed with $errors error(s)."
    fi

    log_debug "Configuration validated successfully (context=$context)."
}

is_valid_username() {
    local name="${1:-}"
    [[ -n "$name" && "$name" != "root" && "$name" =~ ^[a-z_][a-z0-9_-]{0,31}$ ]]
}

# Ensure USERNAME is set (prompting interactively if unset) and default USER_FULLNAME to USERNAME.
resolve_user_identity() {
    if [[ -z "${USERNAME:-}" ]]; then
        if [[ "${DRY_RUN:-false}" == "true" ]]; then
            USERNAME="dryrun-user"
            log_warn "[DRY-RUN] USERNAME not set; using placeholder '${USERNAME}'."
        elif [[ "${NON_INTERACTIVE:-false}" == "true" ]]; then
            die "USERNAME is required in --non-interactive mode (set via --user or config file)."
        else
            local entered=""
            while true; do
                read -r -p "Enter primary username: " entered
                if is_valid_username "$entered"; then
                    USERNAME="$entered"
                    break
                fi
                log_warn "Invalid username '${entered}'. Use lowercase letters, digits, '_' or '-', starting with a letter or '_' (and not 'root')."
            done
        fi
    elif ! is_valid_username "${USERNAME}"; then
        die "Invalid USERNAME: '${USERNAME}' (must match ^[a-z_][a-z0-9_-]{0,31}\$ and cannot be 'root')."
    fi

    if [[ -z "${USER_FULLNAME:-}" ]]; then
        USER_FULLNAME="${USERNAME}"
    fi
}

# Resolve USERNAME for standalone post-install (falls back to SUDO_USER if unset)
resolve_post_install_user() {
    if [[ -z "${USERNAME:-}" && -n "${SUDO_USER:-}" ]] && is_valid_username "${SUDO_USER}"; then
        USERNAME="${SUDO_USER}"
        log_info "Using SUDO_USER '${USERNAME}' as target user for post-install."
    fi
    if [[ -n "${USERNAME:-}" && -z "${USER_FULLNAME:-}" ]]; then
        USER_FULLNAME="${USERNAME}"
    fi
}

# Hash a plaintext password in memory using openssl or mkpasswd
hash_password() {
    local plain="$1"
    if command -v openssl >/dev/null 2>&1; then
        printf '%s' "$plain" | openssl passwd -6 -stdin
    elif command -v mkpasswd >/dev/null 2>&1; then
        printf '%s' "$plain" | mkpasswd -m sha-512 --stdin
    else
        die "Cannot hash password: install openssl or whois (mkpasswd)."
    fi
}

# Ensure required secrets are present or prompt interactively
resolve_secrets() {
    local need_user_pass="${1:-true}"
    local need_luks="${2:-false}"

    if [[ "$need_user_pass" == "true" && -z "${USER_PASSWORD_HASH:-}" ]]; then
        if [[ "${DRY_RUN:-false}" == "true" ]]; then
            USER_PASSWORD_HASH='$6$dryrun$DryRunPlaceholderHashDoNotUseInProduction0000000000000000000000000000000000000'
            log_warn "[DRY-RUN] Using placeholder USER_PASSWORD_HASH."
        elif [[ "${NON_INTERACTIVE:-false}" == "true" ]]; then
            die "USER_PASSWORD_HASH is required in --non-interactive mode (set via config/secrets.conf or env)."
        else
            local p1 p2
            while true; do
                read -r -s -p "Enter password for user '${USERNAME}': " p1
                echo >&2
                read -r -s -p "Confirm password for user '${USERNAME}': " p2
                echo >&2
                if [[ -n "$p1" && "$p1" == "$p2" ]]; then
                    USER_PASSWORD_HASH="$(hash_password "$p1")"
                    unset p1 p2
                    break
                fi
                log_warn "Passwords did not match or were empty. Try again."
            done
        fi
    fi

    if [[ "${DISABLE_ROOT_LOGIN:-true}" == "false" && -z "${ROOT_PASSWORD_HASH:-}" && "$need_user_pass" == "true" ]]; then
        if [[ "${DRY_RUN:-false}" == "true" ]]; then
            ROOT_PASSWORD_HASH='$6$dryrun$DryRunPlaceholderHashDoNotUseInProduction0000000000000000000000000000000000000'
        elif [[ "${NON_INTERACTIVE:-false}" == "true" ]]; then
            die "ROOT_PASSWORD_HASH is required when DISABLE_ROOT_LOGIN=false in --non-interactive mode."
        else
            local r1 r2
            while true; do
                read -r -s -p "Enter password for root: " r1
                echo >&2
                read -r -s -p "Confirm password for root: " r2
                echo >&2
                if [[ -n "$r1" && "$r1" == "$r2" ]]; then
                    ROOT_PASSWORD_HASH="$(hash_password "$r1")"
                    unset r1 r2
                    break
                fi
                log_warn "Root passwords did not match or were empty. Try again."
            done
        fi
    fi

    if [[ "$need_luks" == "true" && "${USE_LUKS:-false}" == "true" && -z "${LUKS_PASSPHRASE:-}" ]]; then
        if [[ "${DRY_RUN:-false}" == "true" ]]; then
            LUKS_PASSPHRASE="dry-run-luks-passphrase"
            log_warn "[DRY-RUN] Using placeholder LUKS_PASSPHRASE."
        elif [[ "${NON_INTERACTIVE:-false}" == "true" ]]; then
            die "LUKS_PASSPHRASE is required when USE_LUKS=true in --non-interactive mode."
        else
            local l1 l2
            while true; do
                read -r -s -p "Enter LUKS2 disk encryption passphrase: " l1
                echo >&2
                read -r -s -p "Confirm LUKS2 disk encryption passphrase: " l2
                echo >&2
                if [[ -n "$l1" && "$l1" == "$l2" ]]; then
                    LUKS_PASSPHRASE="$l1"
                    unset l1 l2
                    break
                fi
                log_warn "LUKS passphrases did not match or were empty. Try again."
            done
        fi
    fi
}

_quote_kv_val() {
    local v="$1"
    v="${v//\\/\\\\}"
    v="${v//\"/\\\"}"
    printf '"%s"' "$v"
}

# Export current non-secret configuration to a reusable .conf file
save_config_file() {
    local dest="$1"
    mkdir -p "$(dirname "$dest")"
    {
        printf '# Generated by Debian Installation Suite on %s\n' "$(date -u '+%Y-%m-%dT%H:%M:%SZ')"
        printf '# Secrets are intentionally excluded.\n\n'

        printf '# --- Release & APT ---\n'
        local k
        for k in DEBIAN_RELEASE DEBIAN_ARCH DEBIAN_MIRROR DEBIAN_SECURITY_MIRROR DEBIAN_COMPONENTS ENABLE_BACKPORTS USE_BACKPORTS_KERNEL; do
            printf '%s=%s\n' "$k" "$(_quote_kv_val "${!k:-}")"
        done

        printf '\n# --- System Identity & Access ---\n'
        for k in HOSTNAME DOMAIN TIMEZONE LOCALE KEYMAP USERNAME USER_FULLNAME USER_GROUPS SSH_AUTHORIZED_KEYS DISABLE_ROOT_LOGIN SSH_PASSWORD_AUTH; do
            printf '%s=%s\n' "$k" "$(_quote_kv_val "${!k:-}")"
        done

        printf '\n# --- Storage & Boot ---\n'
        for k in TARGET_DISK BOOT_MODE ENABLE_SECURE_BOOT FILESYSTEM BTRFS_SUBVOLUMES BTRFS_MOUNT_OPTS USE_LUKS LUKS_MAPPER_NAME ENABLE_TPM2 USE_LVM LVM_VG_NAME LVM_ROOT_SIZE SWAP_MODE ZRAM_PERCENT SWAP_SIZE EFI_PART_SIZE BOOT_PART_SIZE; do
            printf '%s=%s\n' "$k" "$(_quote_kv_val "${!k:-}")"
        done

        printf '\n# --- Profiles & Provisioning ---\n'
        for k in PROFILES DESKTOP_ENV INSTALL_FLATPAK GPU_DRIVER CONTAINER_RUNTIME IS_VM ENABLE_LAPTOP ENABLE_SMARTD RUN_POST_INSTALL_IN_CHROOT; do
            printf '%s=%s\n' "$k" "$(_quote_kv_val "${!k:-}")"
        done

        printf '\n# --- Work Profile Optional Mount ---\n'
        for k in WORK_DATAFILE_UUID WORK_DATAFILE_MOUNT WORK_DATAFILE_FSTYPE WORK_DATAFILE_OPTS; do
            printf '%s=%s\n' "$k" "$(_quote_kv_val "${!k:-}")"
        done

        printf '\n# --- Preseed & ISO ---\n'
        for k in PRESEED_OUTPUT PRESEED_LATE_POST_INSTALL PRESEED_POST_INSTALL_URL ISO_INPUT ISO_OUTPUT; do
            printf '%s=%s\n' "$k" "$(_quote_kv_val "${!k:-}")"
        done
    } > "$dest"
    log_ok "Saved configuration to $dest"
}
