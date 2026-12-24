#!/usr/bin/env bash
# Shared logging, dry-run wrapper, cleanup stack, and system check helpers.

if [[ -n "${_DEBIAN_COMMON_LOADED:-}" ]]; then
    return 0
fi
readonly _DEBIAN_COMMON_LOADED=1

# Runtime flags (may be overridden by CLI)
DRY_RUN="${DRY_RUN:-false}"
VERBOSE="${VERBOSE:-false}"
NON_INTERACTIVE="${NON_INTERACTIVE:-false}"
AUTO_YES="${AUTO_YES:-false}"
LOG_FILE="${LOG_FILE:-}"

# Cleanup stack (LIFO)
declare -a _CLEANUP_CMDS=()
_HOST_APT_UPDATED="${_HOST_APT_UPDATED:-false}"

# ANSI color codes (disabled if stdout is not a TTY)
if [[ -t 1 ]]; then
    _CLR_RESET='\033[0m'
    _CLR_RED='\033[0;31m'
    _CLR_GREEN='\033[0;32m'
    _CLR_YELLOW='\033[0;33m'
    _CLR_BLUE='\033[0;34m'
    _CLR_GRAY='\033[0;90m'
else
    _CLR_RESET=''
    _CLR_RED=''
    _CLR_GREEN=''
    _CLR_YELLOW=''
    _CLR_BLUE=''
    _CLR_GRAY=''
fi

_log_write() {
    local level="$1"
    local color="$2"
    shift 2
    local ts
    ts="$(date '+%Y-%m-%d %H:%M:%S')"
    local msg="$*"

    printf '%b[%s] [%s]%b %s\n' "$color" "$ts" "$level" "$_CLR_RESET" "$msg" >&2
    if [[ -n "${LOG_FILE:-}" ]]; then
        printf '[%s] [%s] %s\n' "$ts" "$level" "$msg" >> "$LOG_FILE"
    fi
}

log_info()  { _log_write "INFO"  "$_CLR_BLUE"   "$*"; }
log_ok()    { _log_write "OK"    "$_CLR_GREEN"  "$*"; }
log_warn()  { _log_write "WARN"  "$_CLR_YELLOW" "$*"; }
log_error() { _log_write "ERROR" "$_CLR_RED"    "$*"; }
log_debug() {
    if [[ "${VERBOSE:-false}" == "true" ]]; then
        _log_write "DEBUG" "$_CLR_GRAY" "$*"
    fi
}

die() {
    log_error "$*"
    exit 1
}

init_logging() {
    if [[ -n "${LOG_FILE:-}" ]]; then
        local log_dir
        log_dir="$(dirname "$LOG_FILE")"
        mkdir -p "$log_dir"
        touch "$LOG_FILE"
        log_debug "Logging enabled to $LOG_FILE"
    fi
}

# Execute a command or print it when DRY_RUN=true
run_cmd() {
    if [[ "${DRY_RUN:-false}" == "true" ]]; then
        local formatted=""
        local arg
        for arg in "$@"; do
            formatted+=" $(printf '%q' "$arg")"
        done
        log_info "[DRY-RUN]${formatted}"
        return 0
    fi
    log_debug "Running: $*"
    "$@"
}

# Execute a shell snippet (for pipelines/redirections) or print it in DRY_RUN
run_shell() {
    local cmd_str="$1"
    if [[ "${DRY_RUN:-false}" == "true" ]]; then
        log_info "[DRY-RUN] bash -c $(printf '%q' "$cmd_str")"
        return 0
    fi
    log_debug "Running shell: $cmd_str"
    bash -euo pipefail -c "$cmd_str"
}

# Write content from stdin to a file, honoring DRY_RUN
write_file_content() {
    local dest="$1"
    local mode="${2:-0644}"
    local content
    content="$(cat)"

    if [[ "${DRY_RUN:-false}" == "true" ]]; then
        log_info "[DRY-RUN] write file $dest (mode $mode, ${#content} bytes)"
        return 0
    fi

    mkdir -p "$(dirname "$dest")"
    local tmp
    tmp="$(mktemp "${dest}.tmp.XXXXXX")"
    printf '%s\n' "$content" > "$tmp"
    chmod "$mode" "$tmp"
    mv -f "$tmp" "$dest"
    log_debug "Wrote $dest ($mode)"
}

register_cleanup() {
    _CLEANUP_CMDS+=("$1")
}

run_cleanups() {
    local idx
    for (( idx=${#_CLEANUP_CMDS[@]}-1; idx>=0; idx-- )); do
        local cmd="${_CLEANUP_CMDS[$idx]}"
        log_debug "Cleanup: $cmd"
        bash -c "$cmd" || true
    done
    _CLEANUP_CMDS=()
}

setup_cleanup_trap() {
    trap 'run_cleanups' EXIT INT TERM
}

require_root() {
    if [[ "${DRY_RUN:-false}" == "true" ]]; then
        if [[ "${EUID:-$(id -u)}" -ne 0 ]]; then
            log_warn "Not running as root (allowed because --dry-run is active)."
        fi
        return 0
    fi
    if [[ "${EUID:-$(id -u)}" -ne 0 ]]; then
        die "This operation must be run as root (use sudo)."
    fi
}

_cmd_to_debian_pkg() {
    case "$1" in
        debootstrap)              printf 'debootstrap' ;;
        sgdisk)                   printf 'gdisk' ;;
        partprobe)                printf 'parted' ;;
        wipefs|blkid|lsblk|findmnt|mkswap|swapon|swapoff|fallocate)
                                  printf 'util-linux' ;;
        chroot|sha256sum)         printf 'coreutils' ;;
        lspci)                    printf 'pciutils' ;;
        cryptsetup)               printf 'cryptsetup' ;;
        pvcreate|vgcreate|lvcreate|vgchange)
                                  printf 'lvm2' ;;
        mkfs.ext4)                printf 'e2fsprogs' ;;
        mkfs.btrfs|btrfs)         printf 'btrfs-progs' ;;
        mkfs.xfs)                 printf 'xfsprogs' ;;
        mkfs.fat)                 printf 'dosfstools' ;;
        openssl)                  printf 'openssl' ;;
        systemd-cryptenroll)      printf 'systemd-cryptsetup' ;;
        xorriso)                  printf 'xorriso' ;;
        cpio)                     printf 'cpio' ;;
        gzip|gunzip)              printf 'gzip' ;;
        whiptail)                 printf 'whiptail' ;;
        debconf-set-selections)   printf 'debconf-utils' ;;
        *)                        return 1 ;;
    esac
}

_array_contains() {
    local needle="$1"
    shift
    local item
    for item in "$@"; do
        [[ "$item" == "$needle" ]] && return 0
    done
    return 1
}

_collect_missing_cmds() {
    local -n _out_missing="$1"
    shift
    _out_missing=()
    local cmd
    for cmd in "$@"; do
        if ! command -v "$cmd" >/dev/null 2>&1; then
            if (( ${#_out_missing[@]} == 0 )) || ! _array_contains "$cmd" "${_out_missing[@]}"; then
                _out_missing+=("$cmd")
            fi
        fi
    done
}

_resolve_debian_pkgs() {
    local -n _out_pkgs="$1"
    shift
    _out_pkgs=()
    local cmd pkg
    for cmd in "$@"; do
        if pkg="$(_cmd_to_debian_pkg "$cmd")"; then
            if (( ${#_out_pkgs[@]} == 0 )) || ! _array_contains "$pkg" "${_out_pkgs[@]}"; then
                _out_pkgs+=("$pkg")
            fi
        fi
    done
}

require_cmds() {
    local -a missing=()
    _collect_missing_cmds missing "$@"

    if (( ${#missing[@]} > 0 )); then
        if [[ "${DRY_RUN:-false}" == "true" ]]; then
            log_warn "Missing commands (ignored in --dry-run): ${missing[*]}"
            return 0
        fi
        local -a pkgs=()
        _resolve_debian_pkgs pkgs "${missing[@]}"
        if (( ${#pkgs[@]} > 0 )); then
            die "Missing required command(s): ${missing[*]} (install on Debian/Ubuntu: sudo apt-get update && sudo apt-get install -y ${pkgs[*]})"
        fi
        die "Missing required command(s): ${missing[*]}"
    fi
}

# Ensure required host commands exist, auto-installing missing Debian packages via apt-get when available.
ensure_host_cmds() {
    local -a missing=()
    _collect_missing_cmds missing "$@"
    (( ${#missing[@]} == 0 )) && return 0

    local -a pkgs=()
    _resolve_debian_pkgs pkgs "${missing[@]}"

    if [[ "${DRY_RUN:-false}" == "true" ]]; then
        if (( ${#pkgs[@]} > 0 )); then
            log_info "Missing host command(s): ${missing[*]}; would install package(s): ${pkgs[*]}"
            if [[ "${_HOST_APT_UPDATED}" != "true" ]]; then
                run_cmd env DEBIAN_FRONTEND=noninteractive apt-get update
                _HOST_APT_UPDATED="true"
            fi
            run_cmd env DEBIAN_FRONTEND=noninteractive apt-get install -y --no-install-recommends "${pkgs[@]}"
        else
            log_warn "Missing commands (ignored in --dry-run): ${missing[*]}"
        fi
        return 0
    fi

    if command -v apt-get >/dev/null 2>&1 && (( ${#pkgs[@]} > 0 )); then
        log_info "Missing host command(s): ${missing[*]}; installing package(s): ${pkgs[*]}"
        if [[ "${_HOST_APT_UPDATED}" != "true" ]]; then
            if ! env DEBIAN_FRONTEND=noninteractive apt-get update; then
                die "Failed to run 'apt-get update' while installing missing host package(s): ${pkgs[*]}. Check network/APT sources or install manually."
            fi
            _HOST_APT_UPDATED="true"
        fi
        if ! env DEBIAN_FRONTEND=noninteractive apt-get install -y --no-install-recommends "${pkgs[@]}"; then
            die "Failed to install required host package(s): ${pkgs[*]}. Check network/APT sources or install manually: apt-get install -y ${pkgs[*]}"
        fi
    fi

    require_cmds "$@"
}

# Best-effort auto-install for optional host commands (warns instead of aborting if unavailable).
ensure_optional_host_cmds() {
    local -a missing=()
    _collect_missing_cmds missing "$@"
    (( ${#missing[@]} == 0 )) && return 0

    local -a pkgs=()
    _resolve_debian_pkgs pkgs "${missing[@]}"
    if (( ${#pkgs[@]} == 0 )); then
        log_warn "Optional host command(s) not found: ${missing[*]} (continuing)."
        return 0
    fi

    if [[ "${DRY_RUN:-false}" == "true" ]]; then
        log_info "Optional host command(s) missing: ${missing[*]}; would install package(s): ${pkgs[*]}"
        if [[ "${_HOST_APT_UPDATED}" != "true" ]]; then
            run_cmd env DEBIAN_FRONTEND=noninteractive apt-get update
            _HOST_APT_UPDATED="true"
        fi
        run_cmd env DEBIAN_FRONTEND=noninteractive apt-get install -y --no-install-recommends "${pkgs[@]}"
        return 0
    fi

    if ! command -v apt-get >/dev/null 2>&1; then
        log_warn "Optional host command(s) not found: ${missing[*]} (package(s): ${pkgs[*]}); continuing."
        return 0
    fi

    if [[ "${_HOST_APT_UPDATED}" != "true" ]]; then
        if ! env DEBIAN_FRONTEND=noninteractive apt-get update; then
            log_warn "Failed to run 'apt-get update' for optional host package(s): ${pkgs[*]}; continuing."
            return 0
        fi
        _HOST_APT_UPDATED="true"
    fi

    local -a avail_pkgs=()
    local pkg
    for pkg in "${pkgs[@]}"; do
        if apt-cache show "$pkg" >/dev/null 2>&1; then
            avail_pkgs+=("$pkg")
        else
            log_warn "Optional host package '${pkg}' is not available in APT; skipping."
        fi
    done

    if (( ${#avail_pkgs[@]} > 0 )); then
        log_info "Installing optional host package(s): ${avail_pkgs[*]}"
        if ! env DEBIAN_FRONTEND=noninteractive apt-get install -y --no-install-recommends "${avail_pkgs[@]}"; then
            log_warn "Failed to install optional host package(s): ${avail_pkgs[*]}; continuing."
        fi
    fi
}

is_chroot() {
    if command -v ischroot >/dev/null 2>&1; then
        local rc=0
        ischroot || rc=$?
        if (( rc == 0 )); then
            return 0
        elif (( rc == 1 )); then
            return 1
        fi
    fi
    if [[ -r /proc/1/root && -r / ]]; then
        local root_id proc1_id
        root_id="$(stat -c '%d:%i' / 2>/dev/null || true)"
        proc1_id="$(stat -c '%d:%i' /proc/1/root 2>/dev/null || true)"
        if [[ -n "$root_id" && -n "$proc1_id" && "$root_id" != "$proc1_id" ]]; then
            return 0
        fi
    fi
    return 1
}

is_live_systemd() {
    [[ -d /run/systemd/system ]] && ! is_chroot
}

apply_sysctl_live() {
    if [[ "${DRY_RUN:-false}" == "true" ]]; then
        log_info "[DRY-RUN] sysctl --system"
        return 0
    fi
    if is_chroot; then
        log_debug "Skipping 'sysctl --system' inside chroot (will apply on boot)."
        return 0
    fi
    if command -v sysctl >/dev/null 2>&1 && [[ -w /proc/sys/vm/swappiness ]]; then
        sysctl --system >/dev/null 2>&1 || log_warn "Could not reload sysctl immediately (may be in container)."
    fi
}

resolve_user_group() {
    local user="$1"
    id -gn "$user" 2>/dev/null || printf '%s' "$user"
}

# Download an APT signing key with retries and atomic placement (honoring DRY_RUN).
# Usage: download_apt_key <url> <dest> [dearmor|raw]
download_apt_key() {
    local url="$1"
    local dest="$2"
    local mode="${3:-dearmor}"

    run_cmd install -m 0755 -d "$(dirname "$dest")"
    if [[ "${DRY_RUN:-false}" == "true" ]]; then
        if [[ "$mode" == "dearmor" ]]; then
            log_info "[DRY-RUN] curl --retry 3 --retry-delay 2 -fsSL ${url} | gpg --dearmor --yes -o ${dest}"
        else
            log_info "[DRY-RUN] curl --retry 3 --retry-delay 2 -fsSL ${url} -o ${dest}"
        fi
        return 0
    fi

    local tmp
    tmp="$(mktemp "${dest}.tmp.XXXXXX")"
    if [[ "$mode" == "dearmor" ]]; then
        if ! curl --retry 3 --retry-delay 2 -fsSL "$url" | gpg --dearmor --yes -o "$tmp"; then
            rm -f "$tmp"
            die "Failed to download or dearmor APT key from ${url}"
        fi
    else
        if ! curl --retry 3 --retry-delay 2 -fsSL "$url" -o "$tmp"; then
            rm -f "$tmp"
            die "Failed to download APT key from ${url}"
        fi
    fi
    chmod 0644 "$tmp"
    mv -f "$tmp" "$dest"
}

is_profile_enabled() {
    local target="$1"
    local IFS=','
    local p
    for p in ${PROFILES:-}; do
        if [[ "${p// /}" == "$target" ]]; then
            return 0
        fi
    done
    return 1
}

is_vm_guest() {
    case "${IS_VM:-auto}" in
        true)  return 0 ;;
        false) return 1 ;;
        auto)
            if command -v systemd-detect-virt >/dev/null 2>&1; then
                systemd-detect-virt --vm --quiet 2>/dev/null
                return $?
            fi
            return 1
            ;;
        *) return 1 ;;
    esac
}

confirm_action() {
    local prompt="$1"
    if [[ "${AUTO_YES:-false}" == "true" ]] || [[ "${DRY_RUN:-false}" == "true" ]]; then
        return 0
    fi
    if [[ "${NON_INTERACTIVE:-false}" == "true" ]]; then
        die "Confirmation required ('$prompt') but --non-interactive is set without --yes."
    fi
    local reply
    read -r -p "${prompt} [y/N]: " reply
    [[ "$reply" =~ ^[Yy]([Ee][Ss])?$ ]]
}
