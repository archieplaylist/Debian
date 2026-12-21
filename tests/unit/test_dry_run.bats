#!/usr/bin/env bats

setup() {
    REPO_ROOT="$(cd "$(dirname "$BATS_TEST_FILENAME")/../.." && pwd)"
}

@test "from-scratch install --dry-run executes all stages cleanly for btrfs + luks + lvm" {
    run bash "${REPO_ROOT}/debian-install.sh" install \
        --disk /dev/vda \
        --fs btrfs \
        --luks \
        --lvm \
        --boot-mode uefi \
        --profiles base,server,dev \
        --dry-run \
        --yes
    [ "$status" -eq 0 ]
    [[ "$output" == *"sgdisk"* ]]
    [[ "$output" == *"cryptsetup luksFormat"* ]]
    [[ "$output" == *"vgcreate"* ]]
    [[ "$output" == *"mkfs.btrfs"* ]]
    [[ "$output" == *"debootstrap"* ]]
    [[ "$output" == *"grub-install"* ]]
}

@test "from-scratch install --dry-run works for legacy BIOS + xfs + swap partition" {
    run bash "${REPO_ROOT}/debian-install.sh" install \
        --disk /dev/sda \
        --fs xfs \
        --boot-mode bios \
        --swap partition \
        --dry-run \
        --yes
    [ "$status" -eq 0 ]
    [[ "$output" == *"BIOSBOOT"* ]]
    [[ "$output" == *"mkfs.xfs"* ]]
    [[ "$output" == *"grub-pc"* ]]
}

@test "post-install --dry-run runs all profiles including gaming and laptop optimizations" {
    run bash "${REPO_ROOT}/debian-install.sh" post-install \
        --profiles base,server,dev,desktop,gaming \
        --desktop gnome \
        --laptop \
        --dry-run \
        --yes
    [ "$status" -eq 0 ]
    [[ "$output" == *"Applying profile: base"* ]]
    [[ "$output" == *"earlyoom"* ]]
    [[ "$output" == *"99-debian-optimizations.conf"* ]]
    [[ "$output" == *"99-cache-cleanup.conf"* ]]
    [[ "$output" == *"Applying profile: desktop"* ]]
    [[ "$output" == *"99-laptop.conf"* ]]
    [[ "$output" == *"Applying profile: gaming"* ]]
    [[ "$output" == *"99-lowlatency.conf"* ]]
    [[ "$output" == *"gamemode.ini"* ]]
}

@test "install --dry-run supports --tpm2 and --backports-kernel" {
    run bash "${REPO_ROOT}/debian-install.sh" install \
        --disk /dev/vda \
        --luks \
        --tpm2 \
        --backports-kernel \
        --profiles base,gaming \
        --dry-run \
        --yes
    [ "$status" -eq 0 ]
    [[ "$output" == *"trixie-backports"* ]]
    [[ "$output" == *"systemd-cryptenroll"* ]]
    [[ "$output" == *"90-debian-install.cfg"* ]]
}

@test "iso builder --dry-run succeeds with dummy input path" {
    run bash "${REPO_ROOT}/debian-install.sh" iso \
        --iso-input /tmp/fake-debian-netinst.iso \
        --iso-output /tmp/out-unattended.iso \
        --dry-run \
        --yes
    [ "$status" -eq 0 ]
    [[ "$output" == *"xorriso"* ]]
}
