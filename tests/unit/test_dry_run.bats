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
        --disk /dev/vdb \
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

@test "iso builder --dry-run regenerates preseed and embeds suite for offline late_command" {
    run bash "${REPO_ROOT}/debian-install.sh" iso \
        --iso-input /tmp/fake-debian-netinst.iso \
        --iso-output /tmp/out-unattended.iso \
        --dry-run \
        --yes
    [ "$status" -eq 0 ]
    [[ "$output" == *"Generating fresh preseed.cfg"* ]]
    [[ "$output" == *"Stage sanitized suite + install-snapshot.conf"* ]]
    [[ "$output" == *"xorriso"* ]]
}

@test "install --dry-run uses dedicated @swap subvolume for btrfs swapfile and isolated /run" {
    run bash "${REPO_ROOT}/debian-install.sh" install \
        --disk /dev/vda \
        --fs btrfs \
        --swap swapfile \
        --boot-mode uefi \
        --no-secure-boot \
        --dry-run \
        --yes
    [ "$status" -eq 0 ]
    [[ "$output" == *"subvolume create"*"@swap"* ]]
    [[ "$output" == *"/swap/swapfile"* ]]
    [[ "$output" == *"tmpfs"*"/run"* ]]
    [[ "$output" == *"policy-rc.d"* ]]
    [[ "$output" != *"--uefi-secure-boot"* ]]
    [[ "$output" != *"shim-signed"* ]]
}

@test "post-install --dry-run server uses unattended-upgrades, ufw.conf, and rootless Docker CE" {
    run bash "${REPO_ROOT}/debian-install.sh" post-install \
        --user alice \
        --profiles base,server \
        --container-runtime docker \
        --dry-run \
        --yes
    [ "$status" -eq 0 ]
    [[ "$output" == *"unattended-upgrades"* ]]
    [[ "$output" == *"ENABLED=yes in /etc/ufw/ufw.conf"* ]]
    [[ "$output" == *"docker-ce-rootless-extras"* ]]
    [[ "$output" == *"99-rootless-docker.conf"* ]]
    [[ "$output" == *"docker-rootless.conf"* ]]
}

@test "post-install --dry-run media installs yt helper and verifies yt-dlp SHA-256" {
    run bash "${REPO_ROOT}/debian-install.sh" post-install \
        --profiles base,media \
        --dry-run \
        --yes
    [ "$status" -eq 0 ]
    [[ "$output" == *"SHA2-256SUMS"* ]]
    [[ "$output" == *"/usr/local/bin/yt"* ]]
}

@test "post-install --dry-run desktop installs pciutils and NVIDIA headers + MOK warning" {
    run bash "${REPO_ROOT}/debian-install.sh" post-install \
        --profiles base,desktop,gaming \
        --desktop kde \
        --gpu nvidia \
        --dry-run \
        --yes
    [ "$status" -eq 0 ]
    [[ "$output" == *"pciutils"* ]]
    [[ "$output" == *"linux-headers-amd64"* ]]
    [[ "$output" == *"mokutil"* ]]
    [[ "$output" == *"nvidia-driver-libs:i386"* ]]
    [[ "$output" == *"MOK enrollment"* ]]
}
