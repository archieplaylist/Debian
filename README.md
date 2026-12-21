# Debian Installation Suite

A modular, strict-Bash (`set -euo pipefail`) suite for installing and provisioning **Debian 13 (`trixie`)** (with configurable release overrides for `bookworm`, `forky`, and `sid`) using a single shared configuration model.

## Features

- **From-Scratch Disk Installer (`debootstrap`)**: GPT partitioning, auto-detected UEFI (`GRUB-EFI`) and Legacy BIOS (`GRUB-PC`, 1s fast timeout), `ext4` / `btrfs` (with `@`, `@home`, `@var-log`, `@snapshots` subvolumes) / `xfs`, optional **LUKS2** full-disk encryption (with `discard,no-read-workqueue,no-write-workqueue` SSD flags and optional **TPM2** auto-unlock), optional **LVM**, optional **backports kernel**, and configurable swap (`zram`, `swapfile`, `partition`, or `none`).
- **Idempotent Post-Install Provisioning**: Composable role profiles:
  - `base`: Core CLI tools, Debian Backports repo (`<release>-backports` via DEB822, toggleable with `--no-backports`), `earlyoom`, `zram-tools` (100% bare metal / 25% VM), `sysctl` memory/VFS cache tuning, weekly `fstrim.timer`, `smartd` (bare metal), VM guest agents (`qemu-guest-agent`/`spice-vdagent`), `systemd-timesyncd`, `journald` cap (500M / 14d), and `tmpfiles` browser/thumbnail cache cleanup.
  - `server`: Hardened `openssh-server`, `ufw` firewall, `fail2ban`, `unattended-upgrades`, optional Docker/Podman.
  - `dev`: Build toolchain, Neovim, modern CLI (`ripgrep`, `fd-find`, `bat`, `fzf`, `jq`, `shellcheck`), Python3/pipx, optional Docker/Podman.
  - `desktop`: Minimal **GNOME**, **KDE Plasma**, or **XFCE**, PipeWire audio, `rtkit`, `power-profiles-daemon` & `thermald` (bare metal), optional laptop lid-switch tuning (`--laptop`), auto/explicit GPU drivers & non-free firmware (`intel`, `amd`, `nvidia`), and **Flatpak + Flathub**.
  - `gaming`: 32-bit multiarch (`i386`) Mesa/Vulkan, `gamemode` (`renice=-5` + `powerprofilesctl` hooks), `steam-installer`, `gamescope`, `mangohud`, `vm.max_map_count=1048576`, `split_lock_detect=off`, and low-latency 48kHz / 128-quantum PipeWire & WirePlumber configs.
- **`preseed.cfg` Generator & ISO Remastering**: Renders validated Debian Installer preseed files from the same config (with optional `late_command` handoff to `post-install`) and can bake `preseed.cfg` into a hybrid BIOS+UEFI bootable Debian `netinst` ISO.
- **Interactive TUI Wizard & Dry-Run Mode**: `whiptail` wizard (with plain-text Bash fallback) that exports reusable `.conf` files, plus `--dry-run` across every destructive workflow.
- **Security by Default**: Plaintext passwords are never stored in config files or `preseed.cfg`. Credentials use SHA-512 crypt hashes (`$6$...`), gitignored `config/secrets.conf`, environment variables, or runtime prompts.

---

## Quick Start

### 1. Prepare Secrets (Optional for Interactive Runs)

```bash
cp config/secrets.conf.example config/secrets.conf
chmod 600 config/secrets.conf
# Generate a SHA-512 hash and paste into USER_PASSWORD_HASH:
openssl passwd -6
```

### 2. Interactive Wizard

```bash
./debian-install.sh wizard
```

### 3. Generate a `preseed.cfg` (or Remaster a Netinst ISO)

```bash
# Generate preseed.cfg
./debian-install.sh preseed --fs btrfs --luks --lvm --profiles base,server --output output/preseed.cfg

# Bake preseed.cfg into an official Debian netinst ISO
./debian-install.sh iso \
  --iso-input ~/Downloads/debian-13.0.0-amd64-netinst.iso \
  --iso-output output/debian-unattended.iso
```

### 4. Run Post-Install Provisioning on an Existing Debian Machine

```bash
# Preview changes safely
sudo ./debian-install.sh post-install --profiles base,server,dev --dry-run

# Apply profiles
sudo ./debian-install.sh post-install --profiles base,server,dev
```

### 5. From-Scratch Disk Installation (from a Live ISO)

```bash
# Dry-run first to inspect every command
sudo ./debian-install.sh install --disk /dev/vda --fs btrfs --luks --lvm --profiles base,desktop --desktop gnome --dry-run

# Run installation (prompts for disk confirmation unless --yes is passed)
sudo ./debian-install.sh install --disk /dev/vda --fs btrfs --luks --lvm --profiles base,desktop --desktop gnome
```

---

## Repository Structure

```text
.
├── debian-install.sh               # Unified CLI entrypoint
├── config/
│   ├── default.conf                # Default non-secret configuration
│   └── secrets.conf.example        # Template for gitignored config/secrets.conf
├── lib/
│   ├── common.sh                   # Logging, run_cmd (--dry-run), cleanup traps
│   ├── config.sh                   # Safe KV parser, validation, secret resolver
│   ├── ui.sh                       # whiptail TUI wizard + Bash fallback
│   ├── storage.sh                  # sgdisk, LUKS2, LVM, ext4/btrfs/xfs, swap, fstab
│   └── bootloader.sh               # GRUB-EFI / GRUB-PC + initramfs setup
├── scripts/
│   ├── install-from-scratch.sh     # End-to-end debootstrap installer
│   ├── post-install.sh             # Idempotent profile runner
│   ├── generate-preseed.sh         # preseed.cfg renderer & debconf validator
│   └── build-preseed-iso.sh        # Hybrid BIOS+UEFI netinst ISO remastering
├── profiles/
│   ├── base.sh
│   ├── server.sh
│   ├── dev.sh
│   ├── desktop.sh
│   └── gaming.sh
├── templates/
│   └── preseed.cfg.tmpl
└── tests/
    ├── lint.sh                     # bash -n, CRLF check, shellcheck
    ├── unit/                       # BATS unit tests
    └── e2e/                        # Docker & QEMU end-to-end harnesses
```

---

## Testing & Verification

```bash
# Syntax, CRLF, and ShellCheck linting
./tests/lint.sh

# Unit tests (requires bats)
bats tests/unit/

# Container E2E idempotency test (requires Docker)
./tests/e2e/test-docker-postinstall.sh debian:trixie base,server,dev

# VM E2E test (requires QEMU + OVMF)
./tests/e2e/test-qemu-install.sh output/debian-unattended.iso uefi
```
