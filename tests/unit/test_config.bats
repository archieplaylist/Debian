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
