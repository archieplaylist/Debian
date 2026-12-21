#!/usr/bin/env bash
# Runs BATS unit tests if bats is installed, otherwise executes an equivalent pure-Bash test suite.
set -euo pipefail

REPO_ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"

if command -v bats >/dev/null 2>&1; then
    exec bats "${REPO_ROOT}/tests/unit/"
fi

echo "[INFO] bats not found — running built-in Bash unit test runner..."
TMP_DIR="$(mktemp -d)"
trap 'rm -rf "$TMP_DIR"' EXIT

cd "$REPO_ROOT"

echo "[TEST] 1. Default config validation"
./debian-install.sh validate

echo "[TEST] 2. Invalid filesystem rejected"
if ./debian-install.sh validate --fs ntfs 2>/dev/null; then
    echo "[FAIL] Expected invalid filesystem to fail" >&2
    exit 1
fi

echo "[TEST] 3. Invalid release rejected"
if ./debian-install.sh validate --release invalid-codename 2>/dev/null; then
    echo "[FAIL] Expected invalid release to fail" >&2
    exit 1
fi

echo "[TEST] 4. Secret key inside regular config rejected"
printf 'USER_PASSWORD_HASH="$6$abc$xyz"\n' > "$TMP_DIR/bad.conf"
if ./debian-install.sh validate --config "$TMP_DIR/bad.conf" 2>/dev/null; then
    echo "[FAIL] Expected secret in regular config to fail" >&2
    exit 1
fi

echo "[TEST] 5. Plaintext password in secrets file rejected"
printf 'USER_PASSWORD_HASH="plaintext123"\n' > "$TMP_DIR/bad.secrets"
if ./debian-install.sh validate --secrets "$TMP_DIR/bad.secrets" 2>/dev/null; then
    echo "[FAIL] Expected plaintext password to fail" >&2
    exit 1
fi

echo "[TEST] 6. Preseed generation (ext4, btrfs+luks+lvm, xfs+kde)"
printf 'USER_PASSWORD_HASH="$6$testsalt$0123456789abcdef0123456789abcdef"\n' > "$TMP_DIR/secrets.conf"

./debian-install.sh preseed --secrets "$TMP_DIR/secrets.conf" --fs ext4 --output "$TMP_DIR/p-ext4.cfg" --non-interactive
grep -q 'd-i passwd/user-password-crypted password \$6\$testsalt\$' "$TMP_DIR/p-ext4.cfg"
grep -q 'd-i partman-auto/method string regular' "$TMP_DIR/p-ext4.cfg"
grep -q 'd-i apt-setup/services-select multiselect security, updates, backports' "$TMP_DIR/p-ext4.cfg"
! grep -q 'passwd/user-password password ' "$TMP_DIR/p-ext4.cfg"

./debian-install.sh preseed --secrets "$TMP_DIR/secrets.conf" --no-backports --output "$TMP_DIR/p-nobp.cfg" --non-interactive
grep -q 'd-i apt-setup/services-select multiselect security, updates$' "$TMP_DIR/p-nobp.cfg"

./debian-install.sh preseed --secrets "$TMP_DIR/secrets.conf" --fs btrfs --luks --lvm --output "$TMP_DIR/p-btrfs.cfg" --non-interactive
grep -q 'd-i partman-auto/method string crypto' "$TMP_DIR/p-btrfs.cfg"
grep -q 'd-i partman/default_filesystem string btrfs' "$TMP_DIR/p-btrfs.cfg"
grep -q 'btrfs-progs' "$TMP_DIR/p-btrfs.cfg"

./debian-install.sh preseed --secrets "$TMP_DIR/secrets.conf" --fs xfs --profiles base,desktop --desktop kde --output "$TMP_DIR/p-xfs.cfg" --non-interactive
grep -q 'd-i partman/default_filesystem string xfs' "$TMP_DIR/p-xfs.cfg"
grep -q 'kde-desktop' "$TMP_DIR/p-xfs.cfg"
grep -q 'xfsprogs' "$TMP_DIR/p-xfs.cfg"

echo "[TEST] 7. Dry-run: from-scratch install (UEFI + btrfs + LUKS + LVM)"
./debian-install.sh install --disk /dev/vda --fs btrfs --luks --lvm --boot-mode uefi --profiles base,server,dev --dry-run --yes

echo "[TEST] 8. Dry-run: from-scratch install (BIOS + xfs + swap partition)"
./debian-install.sh install --disk /dev/sda --fs xfs --boot-mode bios --swap partition --dry-run --yes

echo "[TEST] 9. Dry-run: post-install (all 5 profiles + laptop optimizations)"
./debian-install.sh post-install --profiles base,server,dev,desktop,gaming --desktop gnome --laptop --dry-run --yes

echo "[TEST] 10. Dry-run: ISO remastering"
./debian-install.sh iso --iso-input /tmp/fake-netinst.iso --iso-output "$TMP_DIR/out.iso" --dry-run --yes

echo "[TEST] 11. Validation: --tpm2 requires --luks"
if ./debian-install.sh validate --tpm2 2>/dev/null; then
    echo "[FAIL] Expected --tpm2 without --luks to fail" >&2
    exit 1
fi

echo "[TEST] 12. Dry-run: install with --luks --tpm2 --backports-kernel --vm"
./debian-install.sh install --disk /dev/vda --luks --tpm2 --backports-kernel --vm --profiles base,gaming --dry-run --yes

echo "ALL 12 UNIT & DRY-RUN TESTS PASSED!"
