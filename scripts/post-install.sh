#!/usr/bin/env bash
# Idempotent post-install provisioning runner.
# Executes enabled profiles in dependency order: base -> server -> dev -> desktop.
set -euo pipefail

_POST_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
REPO_ROOT="${REPO_ROOT:-$_POST_DIR}"

# shellcheck source=lib/common.sh
source "${REPO_ROOT}/lib/common.sh"
# shellcheck source=lib/config.sh
source "${REPO_ROOT}/lib/config.sh"

apt_update_once() {
    if [[ -n "${_APT_UPDATED:-}" ]]; then
        return 0
    fi
    log_info "Updating APT package index..."
    run_cmd env DEBIAN_FRONTEND=noninteractive apt-get update
    _APT_UPDATED=1
}

apt_install() {
    apt_update_once
    run_cmd env DEBIAN_FRONTEND=noninteractive apt-get install -y --no-install-recommends "$@"
}

apt_install_with_recommends() {
    apt_update_once
    run_cmd env DEBIAN_FRONTEND=noninteractive apt-get install -y "$@"
}

# Enable a systemd unit safely (works in live systems, chroots, and containers)
enable_service() {
    local svc="$1"
    if [[ "${DRY_RUN:-false}" == "true" ]]; then
        log_info "[DRY-RUN] systemctl enable ${svc}"
        return 0
    fi
    if command -v systemctl >/dev/null 2>&1; then
        if [[ -d /run/systemd/system ]]; then
            systemctl enable --now "$svc" || log_warn "Could not start service '${svc}' immediately."
        else
            systemctl enable "$svc" 2>/dev/null || log_debug "Skipped systemctl enable for '${svc}' (no active systemd)."
        fi
    fi
}

run_post_install() {
    require_root
    require_cmds apt-get dpkg

    log_info "Starting post-install provisioning (profiles: ${PROFILES})..."

    local -a ordered_profiles=(base server dev desktop gaming media office work)
    local profile
    for profile in "${ordered_profiles[@]}"; do
        if is_profile_enabled "$profile"; then
            local profile_script="${REPO_ROOT}/profiles/${profile}.sh"
            [[ -f "$profile_script" ]] || die "Profile script missing: $profile_script"
            log_info "=== Applying profile: ${profile} ==="
            # shellcheck source=/dev/null
            source "$profile_script"
            "apply_profile_${profile}"
            log_ok "Profile '${profile}' applied."
        fi
    done

    log_ok "Post-install provisioning complete."
}

if [[ "${BASH_SOURCE[0]}" == "$0" ]]; then
    load_config "$REPO_ROOT"
    validate_config "post-install"
    run_post_install
fi
