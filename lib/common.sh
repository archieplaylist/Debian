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

require_cmds() {
    local missing=()
    local cmd
    for cmd in "$@"; do
        if ! command -v "$cmd" >/dev/null 2>&1; then
            missing+=("$cmd")
        fi
    done

    if (( ${#missing[@]} > 0 )); then
        if [[ "${DRY_RUN:-false}" == "true" ]]; then
            log_warn "Missing commands (ignored in --dry-run): ${missing[*]}"
            return 0
        fi
        die "Missing required command(s): ${missing[*]}"
    fi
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
