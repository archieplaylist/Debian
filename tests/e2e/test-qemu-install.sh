#!/usr/bin/env bash
# E2E QEMU harness: boots a remastered Debian preseed ISO into a fresh qcow2 disk.
# Usage: ./tests/e2e/test-qemu-install.sh <path-to-iso> [uefi|bios]
set -euo pipefail

ISO_PATH="${1:-./output/debian-unattended.iso}"
MODE="${2:-uefi}"
DISK_IMG="./output/qemu-test-disk.qcow2"
OVMF_CODE="${OVMF_CODE:-/usr/share/OVMF/OVMF_CODE.fd}"

command -v qemu-system-x86_64 >/dev/null 2>&1 || { echo "qemu-system-x86_64 is required." >&2; exit 1; }
command -v qemu-img >/dev/null 2>&1 || { echo "qemu-img is required." >&2; exit 1; }
[[ -f "$ISO_PATH" ]] || { echo "ISO not found: $ISO_PATH" >&2; exit 1; }

mkdir -p "$(dirname "$DISK_IMG")"
rm -f "$DISK_IMG"
qemu-img create -f qcow2 "$DISK_IMG" 20G

QEMU_ARGS=(
    -m 2048
    -smp 2
    -drive "file=${DISK_IMG},format=qcow2,if=virtio"
    -cdrom "$ISO_PATH"
    -boot d
    -netdev user,id=net0
    -device virtio-net-pci,netdev=net0
)

if [[ -e /dev/kvm && -r /dev/kvm && -w /dev/kvm ]]; then
    QEMU_ARGS+=(-enable-kvm -cpu host)
fi

if [[ "$MODE" == "uefi" ]]; then
    [[ -f "$OVMF_CODE" ]] || { echo "OVMF firmware not found at $OVMF_CODE (install ovmf)." >&2; exit 1; }
    QEMU_ARGS+=(-drive "if=pflash,format=raw,readonly=on,file=${OVMF_CODE}")
fi

echo "Launching QEMU (${MODE}) with ISO=${ISO_PATH}..."
exec qemu-system-x86_64 "${QEMU_ARGS[@]}"
