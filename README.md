# Debian Installation Suite

A modular, strict-Bash (`set -euo pipefail`) suite for installing and provisioning **Debian 13 (`trixie`)** and newer (`forky`, `sid`) on `amd64` and `arm64` using a single shared configuration model.

## Features

- **From-Scratch Disk Installer (`debootstrap`)**: GPT partitioning, auto-detected UEFI (`GRUB-EFI` with configurable `ENABLE_SECURE_BOOT` signed shim) and Legacy BIOS (`GRUB-PC`, 1s fast timeout), `ext4` / `btrfs` (with `@`, `@home`, `@var-log`, `@snapshots`, plus dedicated `@swap` subvolume for swapfiles) / `xfs`, optional **LUKS2** full-disk encryption (with `discard,no-read-workqueue,no-write-workqueue` SSD flags and optional **TPM2** auto-unlock), optional **LVM**, optional **backports kernel**, isolated chroot execution (`tmpfs /run` + `/run/udev` + temporary `policy-rc.d`), and configurable swap (`zram`, `swapfile`, `partition`, or `none`).
- **Idempotent Post-Install Provisioning**: Composable role profiles:
  - `base`: Core CLI tools, Debian Backports repo (`<release>-backports` via DEB822, toggleable with `--no-backports`), `earlyoom`, `zram-tools` (100% bare metal / 25% VM), `sysctl` memory/VFS cache tuning, weekly `fstrim.timer` (`util-linux-extra`), `smartd` (bare metal), VM guest agents (`qemu-guest-agent`, plus `spice-vdagent` when `desktop` is enabled), `systemd-timesyncd`, `journald` cap (500M / 14d), and `tmpfiles` browser/thumbnail cache cleanup.
  - `server`: Hardened `openssh-server`, `ufw` firewall (staged cleanly in chroot and live hosts), `fail2ban`, `unattended-upgrades`, optional official **Docker CE (rootless)** or Podman.
  - `dev`: Build toolchain, VS Code (official Microsoft APT repo), Node.js 24 LTS (NodeSource), modern CLI (`ripgrep`, `fd-find`, `bat`, `fzf`, `jq`, `shellcheck`), Python3/pipx, optional official **Docker CE (rootless)** or Podman.
  - `desktop`: **GNOME**, **KDE Plasma** (`kde-standard`), or **XFCE**, latest **Firefox** (official Mozilla APT repo), PipeWire audio, `rtkit`, `power-profiles-daemon` & `thermald` (bare metal), optional laptop lid-switch tuning (`--laptop`), `pciutils` + auto/explicit GPU drivers & non-free firmware (`intel`, `amd`, `nvidia` with kernel headers & MOK guidance), AppImage runtime (`libfuse2t64` + `fuse3`), and **Flatpak + Flathub**.
  - `gaming`: 32-bit multiarch (`i386`, `amd64` only) Mesa/Vulkan (+ `nvidia-driver-libs:i386`), `gamemode` (`renice=-5` + `powerprofilesctl` hooks), `steam-installer`, `gamescope`, `mangohud`, `vm.max_map_count=1048576`, `split_lock_detect=off`, and low-latency 48kHz / 128-quantum PipeWire & WirePlumber configs.
  - `media`: `ffmpeg`, `mpv`, `vlc`, SHA-256-verified standalone `yt-dlp` binary from GitHub Releases (`/usr/local/bin/yt-dlp`), and the `/usr/local/bin/yt` convenience wrapper.
  - `office`: Full `libreoffice` suite with desktop environment integration (`libreoffice-gtk3` or `libreoffice-kf6`).
  - `work`: `chromium`, `dbeaver-ce` (official DBeaver APT repo), `filezilla`, and `remmina` (with RDP, VNC, and Secret plugins).
- **`preseed.cfg` Generator & ISO Remastering**: Renders validated Debian Installer preseed files from the same config (with encrypted swap under LUKS/LVM, GPT `biosgrub` + EFI, and offline ISO `late_command` handoff to `post-install`) and bakes `preseed.cfg` + sanitized suite into a hybrid BIOS+UEFI bootable Debian `netinst` ISO while preserving fallback GRUB entries.
- **`archinstall`-Style Interactive TUI Wizard & Dry-Run Mode**: Full-screen Python 3 stdlib `curses` dashboard (non-linear hub-and-spoke menu, live `lsblk` disk picker, searchable timezone selector, Space-toggleable profile checklist, optional masked password/LUKS entry, and Review & Run screen with dry-run toggle), with automatic `whiptail`/Bash fallback.
- **Security by Default**: Plaintext passwords are never stored in config files or `preseed.cfg`. Credentials use SHA-512 crypt hashes (`$6$...`), gitignored `config/secrets.conf`, environment variables, or runtime prompts.

---

## Quick Start

### 1. Clone & Prepare Configuration (Optional)

```bash
git clone <repo-url> debian
cd debian
chmod +x debian-install.sh
```

- **Interactive runs** (default): You don't need to create any config or secrets files up front — `install` and `preseed` will prompt you for your **username**, **user password**, and (if `--luks` is enabled) **LUKS2 passphrase**, or you can pass `--user <name>` on the CLI.
- **Custom config file** (recommended for repeatable builds or setting options like `CONTAINER_RUNTIME="docker"`, `TIMEZONE`, `HOSTNAME`, `SSH_AUTHORIZED_KEYS`):
  ```bash
  cp config/default.conf config/my-host.conf
  # Edit config/my-host.conf, then validate it:
  ./debian-install.sh validate -c config/my-host.conf
  ```
- **Secrets file** (only needed for `--non-interactive` / unattended runs — `config/secrets.conf` is gitignored):
  ```bash
  cp config/secrets.conf.example config/secrets.conf
  chmod 600 config/secrets.conf
  # Generate a SHA-512 crypt hash ($6$...) and paste into USER_PASSWORD_HASH:
  openssl passwd -6
  ```

---

### 2. Interactive Wizard or Host Presets (`--host`)

#### Option A: Interactive `archinstall`-Style TUI Wizard

Walks through host presets, release, backports, identity, profiles, desktop environment, container runtime (`docker` / `podman`), filesystem, LUKS2/TPM2, LVM, and swap, saves a reusable `.conf`, and can launch `install`, `post-install`, or `preseed` immediately:

```bash
./debian-install.sh wizard
```

#### Option B: Declarative Host Presets (`hosts/*.conf`)

Pick a pre-grouped host bundle with `--host <name>` (override any individual setting with `-c custom.conf` or CLI flags like `--desktop gnome` or `--fs xfs`):

| Host (`--host`) | Hostname | Profiles | Desktop | Key Defaults |
| :--- | :--- | :--- | :--- | :--- |
| `desktop` | `debdesks` | `base,desktop,dev,gaming,media,office` | `kde` | Rootless Docker CE, bare-metal SMART |
| `laptop` | `deblappys` | `base,desktop,dev,gaming,media,office` | `kde` | Backports kernel, laptop lid tuning, SMART |
| `vm` | `debvms` | `base,desktop,media` | `kde` | VM guest mode, LUKS2 enabled, no SMART |
| `work` | `central8` | `base,desktop,dev,media,office,work` | `kde` | Rootless Docker CE, work apps, bare-metal SMART |
| `server` | `debserver` | `base,server` | `none` | Headless SSH + UFW + fail2ban + unattended-upgrades |

```bash
# Install using a host preset from a Live ISO
sudo ./debian-install.sh install --host work --disk /dev/sda --fs xfs --luks --lvm

# Provision an existing machine using a host preset
sudo ./debian-install.sh post-install --host laptop --user "$USER"
```

---

### 3. From-Scratch Disk Installation (from a Debian Live ISO)

Boot a **Debian Live ISO** with internet access, open a terminal, and identify your target disk first:

```bash
lsblk
```

> **Note:** On a Debian/Ubuntu Live ISO, `install` automatically installs any missing host packages (`debootstrap`, `gdisk`, `parted`, `dosfstools`, `e2fsprogs`, `xfsprogs`, `btrfs-progs`, `cryptsetup`, `lvm2`, `openssl`, etc.) via `apt-get`, configures signed **UEFI Secure Boot** (`shim-signed` + `grub-efi-*-signed`) automatically on UEFI systems, and asks you to type the exact disk path to confirm before wiping.

#### Preview with `--dry-run` first (makes no disk changes)

```bash
sudo ./debian-install.sh install \
  --disk /dev/sda \
  --user alice \
  --fs xfs --luks --lvm \
  --profiles base,desktop,dev,media,office,work \
  --desktop kde \
  --dry-run
```

#### Example A: Full KDE Workstation (XFS + LUKS2 + LVM)

```bash
sudo ./debian-install.sh install \
  --disk /dev/sda \
  --fs xfs --luks --lvm \
  --profiles base,desktop,dev,media,office,work \
  --desktop kde
```
*(Omit `--user` to be prompted interactively for your username, password, and LUKS2 passphrase.)*

#### Example B: Modern Laptop / Gaming Rig (Btrfs + LUKS2 + TPM2 + Backports Kernel)

```bash
sudo ./debian-install.sh install \
  --disk /dev/nvme0n1 \
  --user alice \
  --fs btrfs --luks --tpm2 --laptop --backports-kernel \
  --profiles base,desktop,dev,gaming,media \
  --desktop gnome
```

#### Example C: Install Using a Saved Config File (e.g. with Rootless Docker Enabled)

```bash
# In config/my-host.conf, set CONTAINER_RUNTIME="docker" (with 'dev' in PROFILES)
sudo ./debian-install.sh install -c config/my-host.conf --disk /dev/vda --log install.log
```
*(When `dev` + `CONTAINER_RUNTIME="docker"` is installed in chroot, official Docker CE is installed and a one-shot systemd user unit finishes `dockerd-rootless-setuptool.sh install` automatically on first boot.)*

---

### 4. Post-Install Provisioning on an Existing Debian System

Run idempotent role profiles on an already-installed Debian machine:

```bash
# 1. Preview all actions safely
sudo ./debian-install.sh post-install \
  --user "$USER" \
  --profiles base,dev,desktop,media,office,work \
  --desktop kde \
  --dry-run

# 2. Apply profiles
sudo ./debian-install.sh post-install \
  --user "$USER" \
  --profiles base,dev,desktop,media,office,work \
  --desktop kde

# Server example (SSH hardening, UFW, fail2ban, unattended-upgrades)
sudo ./debian-install.sh post-install -c config/my-server.conf --profiles base,server
```

---

### 5. Generate `preseed.cfg` & Remaster an Unattended Netinst ISO

```bash
# Generate and validate preseed.cfg (prompts for username/password if unset)
./debian-install.sh preseed \
  --user alice \
  --fs btrfs --luks --lvm \
  --profiles base,server \
  --output output/preseed.cfg

# Bake preseed.cfg into an official Debian netinst ISO (requires xorriso)
./debian-install.sh iso \
  --user alice \
  --iso-input ~/Downloads/debian-13.0.0-amd64-netinst.iso \
  --iso-output output/debian-unattended.iso
```

---

### Common CLI Flags Reference

| Flag | Description |
| :--- | :--- |
| `--host <name>` | Load host preset from `hosts/<name>.conf` (`desktop`, `laptop`, `vm`, `work`, `server`) |
| `-c, --config <file>` | Load custom `.conf` overrides (on top of `default.conf` and `--host`) |
| `-s, --secrets <file>` | Load secrets file (password hashes / LUKS passphrase) |
| `-n, --dry-run` | Print every planned command without modifying disks or packages |
| `-y, --yes` | Skip interactive confirmation prompts (e.g. disk wipe confirmation) |
| `--non-interactive` | Fail instead of prompting for missing input |
| `--log <file>` | Tee timestamped logs to `<file>` |
| `--release <name>` | Debian release (`trixie`, `forky`, `sid`) |
| `--arch <arch>` | Target architecture (`amd64` \| `arm64`) |
| `--backports-kernel` / `--no-backports-kernel` | Enable/disable newer Linux kernel & firmware from `<release>-backports` |
| `--hostname <name>` / `--timezone <tz>` | Override system hostname or timezone |
| `--locale <loc>` / `--keymap <km>` | Override system locale or keyboard layout |
| `--disk <device>` | Target block device for `install` (e.g. `/dev/sda`, `/dev/nvme0n1`) |
| `--user <name>` | Primary username (alias `--username`; defaults to `$SUDO_USER` in `post-install`, prompted otherwise) |
| `--fs <type>` | Root filesystem: `ext4` \| `btrfs` \| `xfs` |
| `--boot-mode <mode>` | Boot mode: `auto` \| `uefi` \| `bios` |
| `--secure-boot` / `--no-secure-boot` | Enable/disable signed UEFI Secure Boot (default: enabled) |
| `--luks` / `--no-luks` / `--tpm2` / `--no-tpm2` / `--lvm` / `--no-lvm` | Enable/disable LUKS2 encryption, TPM2 auto-unlock, and/or LVM |
| `--swap <mode>` | Swap mode: `zram` \| `swapfile` \| `partition` \| `none` |
| `--profiles <list>` | Comma-separated: `base,server,dev,desktop,gaming,media,office,work` |
| `--desktop <de>` | Desktop environment: `none` \| `gnome` \| `kde` \| `xfce` |
| `--gpu <vendor>` | GPU driver: `auto` \| `intel` \| `amd` \| `nvidia` \| `none` |
| `--container-runtime <rt>` | Container runtime: `none` \| `docker` (rootless CE) \| `podman` |
| `--laptop` / `--no-laptop` / `--vm` / `--no-vm` | Enable/disable laptop lid-switch tuning or forced VM guest optimizations |
| `--preseed-file <file>` | Use an existing `preseed.cfg` for `iso` instead of regenerating |

---

## Repository Structure

```text
.
├── debian-install.sh               # Unified CLI entrypoint
├── config/
│   ├── default.conf                # Default non-secret configuration
│   └── secrets.conf.example        # Template for gitignored config/secrets.conf
├── hosts/
│   ├── desktop.conf                # Bare-metal desktop workstation preset
│   ├── laptop.conf                 # Bare-metal laptop preset (backports kernel + lid tuning)
│   ├── vm.conf                     # VM guest preset (LUKS2 + VM agents)
│   ├── work.conf                   # Work workstation preset (dev + work + rootless Docker)
│   └── server.conf                 # Headless server preset
├── lib/
│   ├── common.sh                   # Logging, run_cmd (--dry-run), chroot/systemd guards, key downloads
│   ├── config.sh                   # Safe KV parser, strict validation, secret resolver
│   ├── containers.sh               # Shared official rootless Docker CE & Podman setup
│   ├── ui.sh                       # Wizard dispatcher + whiptail/Bash fallback
│   ├── wizard_tui.py               # archinstall-style Python 3 stdlib curses TUI
│   ├── storage.sh                  # sgdisk, LUKS2, LVM, ext4/btrfs(@swap)/xfs, swap, fstab
│   └── bootloader.sh               # GRUB-EFI (Secure Boot toggle) / GRUB-PC + initramfs/dracut setup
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
│   ├── gaming.sh
│   ├── media.sh
│   ├── office.sh
│   └── work.sh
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
