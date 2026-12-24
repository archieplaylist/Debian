#!/usr/bin/env bats

setup() {
    REPO_ROOT="$(cd "$(dirname "$BATS_TEST_FILENAME")/../.." && pwd)"
    TMP_DIR="$(mktemp -d)"
}

teardown() {
    rm -rf "$TMP_DIR"
}

@test "default config validates cleanly" {
    run bash "${REPO_ROOT}/debian-install.sh" validate
    [ "$status" -eq 0 ]
    [[ "$output" == *"Configuration is valid"* ]]
}

@test "invalid filesystem fails validation" {
    run bash "${REPO_ROOT}/debian-install.sh" validate --fs ntfs
    [ "$status" -ne 0 ]
    [[ "$output" == *"Invalid FILESYSTEM"* ]]
}

@test "invalid release fails validation" {
    run bash "${REPO_ROOT}/debian-install.sh" validate --release invalid-codename
    [ "$status" -ne 0 ]
    [[ "$output" == *"Unsupported DEBIAN_RELEASE"* ]]
}

@test "secret key inside regular config file is rejected" {
    cat > "${TMP_DIR}/bad.conf" <<'EOF'
USER_PASSWORD_HASH="$6$abc$xyz"
EOF
    run bash "${REPO_ROOT}/debian-install.sh" validate --config "${TMP_DIR}/bad.conf"
    [ "$status" -ne 0 ]
    [[ "$output" == *"Security error"* ]]
}

@test "plaintext password in secrets file is rejected" {
    cat > "${TMP_DIR}/bad.secrets" <<'EOF'
USER_PASSWORD_HASH="my-plaintext-password"
EOF
    run bash "${REPO_ROOT}/debian-install.sh" validate --secrets "${TMP_DIR}/bad.secrets"
    [ "$status" -ne 0 ]
    [[ "$output" == *"does not look like a crypt hash"* ]]
}

@test "valid SHA-512 hash in secrets file passes validation" {
    cat > "${TMP_DIR}/good.secrets" <<'EOF'
USER_PASSWORD_HASH="$6$saltsalt$0123456789abcdef0123456789abcdef"
EOF
    run bash "${REPO_ROOT}/debian-install.sh" validate --secrets "${TMP_DIR}/good.secrets"
    [ "$status" -eq 0 ]
}

@test "ENABLE_TPM2 without USE_LUKS fails validation" {
    run bash "${REPO_ROOT}/debian-install.sh" validate --tpm2
    [ "$status" -ne 0 ]
    [[ "$output" == *"ENABLE_TPM2=true requires USE_LUKS=true"* ]]
}

@test "ENABLE_TPM2 with USE_LUKS passes validation" {
    run bash "${REPO_ROOT}/debian-install.sh" validate --luks --tpm2 --profiles base,desktop,gaming
    [ "$status" -eq 0 ]
}

@test "bookworm release is rejected (Trixie+ only)" {
    run bash "${REPO_ROOT}/debian-install.sh" validate --release bookworm
    [ "$status" -ne 0 ]
    [[ "$output" == *"Unsupported DEBIAN_RELEASE"* ]]
}

@test "standalone i386 architecture is rejected" {
    run bash "${REPO_ROOT}/debian-install.sh" validate --arch i386
    [ "$status" -ne 0 ]
    [[ "$output" == *"Unsupported DEBIAN_ARCH"* ]]
}

@test "shell injection in mapper name, VG name, or URL is rejected" {
    cat > "${TMP_DIR}/inject.conf" <<'EOF'
LUKS_MAPPER_NAME="cryptroot'; rm -rf / #"
LVM_VG_NAME="vg0;evil"
PRESEED_POST_INSTALL_URL="http://insecure.example.com/bundle.tar.gz"
EOF
    run bash "${REPO_ROOT}/debian-install.sh" validate --config "${TMP_DIR}/inject.conf"
    [ "$status" -ne 0 ]
    [[ "$output" == *"Invalid LUKS_MAPPER_NAME"* ]]
    [[ "$output" == *"Invalid LVM_VG_NAME"* ]]
    [[ "$output" == *"Invalid PRESEED_POST_INSTALL_URL"* ]]
}

@test "KV parser handles inline comments with quotes and escaped values on round-trip" {
    cat > "${TMP_DIR}/quotes.conf" <<'EOF'
HOSTNAME="test-host" # comment with "quotes" inside
USER_FULLNAME="Alice \"Dev\" \\ Team" # trailing "note"
EOF
    run bash -euo pipefail -c "
        source '${REPO_ROOT}/lib/common.sh'
        source '${REPO_ROOT}/lib/config.sh'
        load_config '${REPO_ROOT}' '${TMP_DIR}/quotes.conf'
        [[ \"\$HOSTNAME\" == 'test-host' ]]
        [[ \"\$USER_FULLNAME\" == 'Alice \"Dev\" \\ Team' ]]
        save_config_file '${TMP_DIR}/saved.conf' >/dev/null
        HOSTNAME='' USER_FULLNAME=''
        load_config '${REPO_ROOT}' '${TMP_DIR}/saved.conf'
        [[ \"\$HOSTNAME\" == 'test-host' ]]
        [[ \"\$USER_FULLNAME\" == 'Alice \"Dev\" \\ Team' ]]
    "
    [ "$status" -eq 0 ]
}

@test "negative CLI overrides can disable host preset flags" {
    run bash -euo pipefail -c "
        source '${REPO_ROOT}/lib/common.sh'
        source '${REPO_ROOT}/lib/config.sh'
        bash '${REPO_ROOT}/debian-install.sh' validate --host vm --no-luks --no-vm --no-secure-boot
    "
    [ "$status" -eq 0 ]
}

@test "LUKS_PASSPHRASE is not exported into child process environment" {
    cat > "${TMP_DIR}/luks.secrets" <<'EOF'
USER_PASSWORD_HASH="$6$saltsalt$0123456789abcdef0123456789abcdef"
LUKS_PASSPHRASE="super-secret-passphrase"
EOF
    run bash -euo pipefail -c "
        source '${REPO_ROOT}/lib/common.sh'
        source '${REPO_ROOT}/lib/config.sh'
        load_config '${REPO_ROOT}' '' '${TMP_DIR}/luks.secrets'
        [[ \"\$LUKS_PASSPHRASE\" == 'super-secret-passphrase' ]]
        ! env | grep -q 'LUKS_PASSPHRASE='
    "
    [ "$status" -eq 0 ]
}
