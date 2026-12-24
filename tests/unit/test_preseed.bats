#!/usr/bin/env bats

setup() {
    REPO_ROOT="$(cd "$(dirname "$BATS_TEST_FILENAME")/../.." && pwd)"
    TMP_DIR="$(mktemp -d)"
    cat > "${TMP_DIR}/secrets.conf" <<'EOF'
USER_PASSWORD_HASH="$6$testsalt$0123456789abcdef0123456789abcdef0123456789abcdef"
EOF
}

teardown() {
    rm -rf "$TMP_DIR"
}

@test "preseed generates valid ext4 config with crypted password and no plaintext" {
    local out="${TMP_DIR}/preseed-ext4.cfg"
    run bash "${REPO_ROOT}/debian-install.sh" preseed \
        --user testuser \
        --secrets "${TMP_DIR}/secrets.conf" \
        --fs ext4 \
        --output "$out" \
        --non-interactive
    [ "$status" -eq 0 ]
    [ -f "$out" ]
    grep -qF "d-i passwd/user-password-crypted password \$6\$testsalt\$" "$out"
    grep -q "d-i partman-auto/method string regular" "$out"
    grep -q "d-i partman/default_filesystem string ext4" "$out"
    grep -q "method{ biosgrub }" "$out"
    grep -q "d-i apt-setup/services-select multiselect security, updates, backports" "$out"
    grep -q "d-i apt-setup/security_host string security.debian.org" "$out"
    ! grep -q "passwd/user-password password " "$out"
}

@test "preseed omits backports when --no-backports is passed" {
    local out="${TMP_DIR}/preseed-nobp.cfg"
    run bash "${REPO_ROOT}/debian-install.sh" preseed \
        --user testuser \
        --secrets "${TMP_DIR}/secrets.conf" \
        --no-backports \
        --output "$out" \
        --non-interactive
    [ "$status" -eq 0 ]
    grep -q "d-i apt-setup/services-select multiselect security, updates$" "$out"
}

@test "preseed supports btrfs + LUKS + LVM with encrypted swap partition" {
    local out="${TMP_DIR}/preseed-btrfs-crypto.cfg"
    run bash "${REPO_ROOT}/debian-install.sh" preseed \
        --user testuser \
        --secrets "${TMP_DIR}/secrets.conf" \
        --fs btrfs \
        --luks \
        --lvm \
        --swap partition \
        --output "$out" \
        --non-interactive
    [ "$status" -eq 0 ]
    [ -f "$out" ]
    grep -q "d-i partman-auto/method string crypto" "$out"
    grep -q "d-i partman/default_filesystem string btrfs" "$out"
    grep -q '4096 4096 4096 linux-swap \$lvmok{ } method{ swap }' "$out"
    grep -q "btrfs-progs" "$out"
}

@test "preseed supports xfs + server + desktop kde preserving ssh-server" {
    local out="${TMP_DIR}/preseed-xfs-kde.cfg"
    run bash "${REPO_ROOT}/debian-install.sh" preseed \
        --user testuser \
        --secrets "${TMP_DIR}/secrets.conf" \
        --fs xfs \
        --profiles base,server,desktop \
        --desktop kde \
        --output "$out" \
        --non-interactive
    [ "$status" -eq 0 ]
    [ -f "$out" ]
    grep -q "d-i partman/default_filesystem string xfs" "$out"
    grep -q "tasksel tasksel/first multiselect standard, ssh-server, desktop, kde-desktop" "$out"
    grep -q "xfsprogs" "$out"
}

@test "preseed honors custom partition sizes and security mirror host" {
    cat > "${TMP_DIR}/custom.conf" <<'EOF'
EFI_PART_SIZE="256M"
BOOT_PART_SIZE="2G"
SWAP_SIZE="8G"
DEBIAN_SECURITY_MIRROR="https://mirror.example.org/debian-security"
EOF
    local out="${TMP_DIR}/preseed-custom.cfg"
    run bash "${REPO_ROOT}/debian-install.sh" preseed \
        --config "${TMP_DIR}/custom.conf" \
        --user testuser \
        --secrets "${TMP_DIR}/secrets.conf" \
        --swap partition \
        --output "$out" \
        --non-interactive
    [ "$status" -eq 0 ]
    grep -q "256 256 256 fat32" "$out"
    grep -q "2048 2048 2048 ext4" "$out"
    grep -q "8192 8192 8192 linux-swap" "$out"
    grep -q "d-i apt-setup/security_host string mirror.example.org" "$out"
}
