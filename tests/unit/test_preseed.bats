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
        --secrets "${TMP_DIR}/secrets.conf" \
        --fs ext4 \
        --output "$out" \
        --non-interactive
    [ "$status" -eq 0 ]
    [ -f "$out" ]
    grep -q "d-i passwd/user-password-crypted password \$6\$testsalt\$" "$out"
    grep -q "d-i partman-auto/method string regular" "$out"
    grep -q "d-i partman/default_filesystem string ext4" "$out"
    grep -q "d-i apt-setup/services-select multiselect security, updates, backports" "$out"
    ! grep -q "passwd/user-password password " "$out"
}

@test "preseed omits backports when --no-backports is passed" {
    local out="${TMP_DIR}/preseed-nobp.cfg"
    run bash "${REPO_ROOT}/debian-install.sh" preseed \
        --secrets "${TMP_DIR}/secrets.conf" \
        --no-backports \
        --output "$out" \
        --non-interactive
    [ "$status" -eq 0 ]
    grep -q "d-i apt-setup/services-select multiselect security, updates$" "$out"
}

@test "preseed supports btrfs + LUKS + LVM" {
    local out="${TMP_DIR}/preseed-btrfs-crypto.cfg"
    run bash "${REPO_ROOT}/debian-install.sh" preseed \
        --secrets "${TMP_DIR}/secrets.conf" \
        --fs btrfs \
        --luks \
        --lvm \
        --output "$out" \
        --non-interactive
    [ "$status" -eq 0 ]
    [ -f "$out" ]
    grep -q "d-i partman-auto/method string crypto" "$out"
    grep -q "d-i partman/default_filesystem string btrfs" "$out"
    grep -q "btrfs-progs" "$out"
}

@test "preseed supports xfs + desktop kde" {
    local out="${TMP_DIR}/preseed-xfs-kde.cfg"
    run bash "${REPO_ROOT}/debian-install.sh" preseed \
        --secrets "${TMP_DIR}/secrets.conf" \
        --fs xfs \
        --profiles base,desktop \
        --desktop kde \
        --output "$out" \
        --non-interactive
    [ "$status" -eq 0 ]
    [ -f "$out" ]
    grep -q "d-i partman/default_filesystem string xfs" "$out"
    grep -q "kde-desktop" "$out"
    grep -q "xfsprogs" "$out"
}
