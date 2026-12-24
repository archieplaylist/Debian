#!/usr/bin/env bash
# E2E Docker test: runs post-install.sh twice inside a fresh debian:trixie container
# to verify package installation and idempotency.
set -euo pipefail

REPO_ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/../.." && pwd)"
IMAGE="${1:-debian:trixie}"
PROFILES="${2:-base,server,dev}"

command -v docker >/dev/null 2>&1 || { echo "Docker is required for this test." >&2; exit 1; }

echo "Testing post-install profiles (${PROFILES}) on ${IMAGE}..."
docker run --rm \
    -v "${REPO_ROOT}:/opt/debian-install:ro" \
    "$IMAGE" \
    bash -euo pipefail -c "
        cp -a /opt/debian-install /tmp/debian-install
        echo '--- First run ---'
        /tmp/debian-install/debian-install.sh post-install --profiles '${PROFILES}' --non-interactive --yes
        echo '--- Second run (idempotency check) ---'
        /tmp/debian-install/debian-install.sh post-install --profiles '${PROFILES}' --non-interactive --yes
        echo '--- Verifying key binaries & configs ---'
        command -v git curl tmux ufw fail2ban-client rg jq fd bat unattended-upgrade
        sshd -t
    "

echo "Docker E2E test passed!"
