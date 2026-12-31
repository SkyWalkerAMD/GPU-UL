# GPU-UL

[![CI](https://github.com/SkyWalkerAMD/GPU-UL/actions/workflows/ci.yml/badge.svg)](https://github.com/SkyWalkerAMD/GPU-UL/actions/workflows/ci.yml)
[![License: MIT](https://img.shields.io/badge/License-MIT-blue.svg)](LICENSE)

**English** | [简体中文](README.zh-CN.md)

**Automated Windows orchestration toolkit for [`physicsdolphin/nv-uefi-unlocker`](https://github.com/physicsdolphin/nv-uefi-unlocker)** — covering upstream release sync with dual-layer SHA-256 verification, Secure Boot Route A self-signing and independent cryptographic verification, safe FAT32 / internal `NVUNLOCK` partition deployment, UEFI `loader.log` 5-gate auditing, Ada OVR SM/TPC unlocking, zero-Python CUDA multi-SM compute verification, and optional post-boot automation.

> **Upstream Credit & Scope**: All GPU pre-driver unlock logic, payloads, and `ssdiag` diagnostics come from [`physicsdolphin/nv-uefi-unlocker`](https://github.com/physicsdolphin/nv-uefi-unlocker) (GPL-2.0). This repository contains **zero proprietary NVIDIA firmware, zero upstream binaries, zero certificates/private keys, and zero personal hardware logs** — everything is fetched directly from official GitHub Releases at runtime and verified against `SHA256SUMS`.

---

## Core Capabilities

| Command | Purpose | Safety Guardrails |
| --- | --- | --- |
| **`GPU-UL.cmd`** / `gpu-ul.ps1 gui` | **Double-click native Windows visual console** (EN/ZH toggle, live status card, one-click buttons, non-blocking log viewer, setup wizard) | Zero external dependencies (WinForms built into Windows); elevates via UAC only when needed |
| `gpu-ul.ps1 oneclick` | **Smart one-click state machine** — auto-detects stage (`InitConfig` → `SyncAndDeploy` → `RebootToUnlock` → `UnlockNow` → `AlreadyUnlocked`) | Prompts before NVRAM writes or reboots; reuses all safety gates |
| `gpu-ul.ps1 shortcut` | Create/remove Desktop shortcuts (`GPU-UL Console.lnk` + UAC `GPU-UL One-Click Reboot Unlock.lnk`) | Reboot shortcut always previews matched firmware GUID and confirms before rebooting |
| `gpu-ul.ps1 setup` | Interactive first-time setup wizard (auto-detects non-`C:` work drive, FAT32 target, NVIDIA GPU DeviceID, and Route A cert) | Writes gitignored `config.local.json` only |
| `gpu-ul.ps1 sync` | Fetch upstream `nv-uefi-unlocker` + `ssdiag` (`-Tag`, `-Channel prerelease\|stable`) | Dual-layer SHA-256 verification (outer `SHA256SUMS.*` + inner `SHA256SUMS.txt`) |
| `gpu-ul.ps1 scan` | Run read-only `ssdiag` scan and parse `GPC×TPC` matrix (`[REC]`/`[OFF]`/`[DEF]`, max OVR SM/CUDA ceiling, Secure Boot / HVCI / SDEV) | Strictly read-only, zero GPU writes |
| `gpu-ul.ps1 build` | Invoke upstream `make-usbroot.ps1` non-interactively (`-Family`, `-AutoRunSeconds`, `-DisableQuadro`) | Cleanly handles `tx.ini` vs markers without mixing formats |
| `gpu-ul.ps1 sign` | Generate or reuse per-machine RSA-3072 CodeSigning cert (`Cert:\CurrentUser\My`), sign `BOOTX64.EFI`, export `NVUU-SB.cer` | Pure PowerShell/.NET independent PE32+ Authenticode SHA-256 + `SignedCms` signature check; private key never touches FAT32 media |
| `gpu-ul.ps1 deploy` | Deploy staged `usbroot\` to a FAT32 USB stick or internal `NVUNLOCK` partition | Hard-refuses any volume containing `EFI\Microsoft\Boot\bootmgfw.efi` (ESP guard), backs up old EFI, removes retired markers, verifies SHA-256 per file |
| `gpu-ul.ps1 upgrade` | **One-command upgrade**: `sync` → `build` → `sign` → `deploy` | Reuses your already-enrolled Route A certificate — **no need to re-enter BIOS on upgrades** |
| `gpu-ul.ps1 audit` | Verify `<TargetDrive>\loader.log` freshness vs `LastBootUpTime` and all 5 UEFI gates (`FEAT_PLM`, `XVE_PLM`, `RECONFIG_PLM`, `MAILBOX0=0x67b00001`, `SS0/SS1`, `CANARY`, `HANDOFF-OUT`), archive log | Detects 30s `CONFIRM` timeout, `STOP`, `REFUSED`, or stale logs immediately |
| `gpu-ul.ps1 unlock` | Automated Windows Ada OVR unlock (`ssdiag --ovr-race --sync-wpr`) + post-unlock readback + CUDA SM verification + optional blank Start Menu fix | Pre-checks `RECONFIG_PLM=0xffffffff` read-only; per-boot anti-retry lock refuses same-boot retries after any attempt |
| `gpu-ul.ps1 verify` | Standalone zero-Python `nvcuda.dll` verification (`MULTIPROCESSOR_COUNT`, PTX `%nsmid`, 100% distinct `%smid` scheduling coverage, >1M-thread INT32 + FP32 FMA check) | Runs without Administrator privileges |
| `gpu-ul.ps1 auto-task` | Optional opt-in Windows Scheduled Task (`install` / `remove` / `status`) for automatic post-UEFI OVR unlock at logon | Exits silently in <1s with zero writes on normal boots when `RECONFIG_PLM` is closed |
| `gpu-ul.ps1 reboot-to-unlock` | Optional opt-in one-shot UEFI `BootNext` (`bcdedit /set {fwbootmgr} bootsequence`) | Dry-run by default (`-Apply` required); never modifies permanent `BootOrder` |
| `gpu-ul.ps1 partition-guide` | Read-only disk unallocated space inspection for creating an internal 512 MB `NVUNLOCK` FAT32 partition | Never creates, shrinks, or formats partitions automatically |

---

## Quick Start (One-Click GUI or PowerShell 5.1 / 7.x CLI)

### Option A — One-Click Visual Console (Zero CLI Required)
1. **Double-click `GPU-UL.cmd`** in the repository root (opens the native Windows WinForms console with instant **EN / 中文** switching).
2. Click **Setup Wizard** (auto-detects non-`C:` work folder, FAT32 drive, and NVIDIA GPU Device ID) → click **Smart One-Click** (guides you step-by-step from sync/sign/deploy → reboot unlock → CUDA verification).
3. Click **Desktop Shortcuts** (or run `.\gpu-ul.ps1 shortcut`) to place **`GPU-UL Console.lnk`** and **`GPU-UL One-Click Reboot Unlock.lnk`** on your Desktop for single-click daily use.

### Option B — CLI Workflow (Windows PowerShell 5.1 & 7.x)

### 1. Create Local Config (Never Committed)
Copy `config.example.json` to `config.local.json` (gitignored) and set a non-`C:` work directory and target FAT32 drive:

```powershell
Copy-Item .\config.example.json .\config.local.json
```

Example `config.local.json`:
```json
{
  "workRoot": "E:\\nv-uefi-unlocker",
  "targetDrive": "Z:",
  "family": "localhost",
  "releaseChannel": "prerelease",
  "targetDeviceId": "2704",
  "expectedUnlockedSMs": 78,
  "certSubject": "NVUU-SB-LOCAL",
  "certThumbprint": "",
  "autoRunSeconds": 0,
  "disableQuadro": false,
  "fixBlankStartMenu": true,
  "bootNextMatchHint": "NVUNLOCK",
  "autoTaskDelaySeconds": 8
}
```

### 2. Sync, Scan, Build, Sign & Deploy
```powershell
# 1. Fetch latest upstream release & verify SHA-256
.\gpu-ul.ps1 sync

# 2. (Administrator) Read-only GPU scan to see [REC] / [OFF] / [DEF] cuts
.\gpu-ul.ps1 scan

# 3. Build assets, sign BOOTX64.EFI (Route A), and deploy to FAT32 target
.\gpu-ul.ps1 build
.\gpu-ul.ps1 sign
.\gpu-ul.ps1 deploy
```

> **First-Time Secure Boot Route A Enrollment**: Copy your certificate thumbprint into `config.local.json` (`certThumbprint`), then enroll `<TargetDrive>\NVUU-SB.cer` into BIOS **`Secure Boot → Key Management → Authorized Signatures (db) → Append`** (never delete/replace factory Microsoft keys). See [docs/secure-boot-route-a.md](docs/secure-boot-route-a.md).

### 3. Boot UEFI Unlock Media & Unlock SMs in Windows
1. Reboot → press motherboard one-time boot menu key (e.g., ASUS **`F8`**) → select your FAT32 USB stick or `NVUNLOCK` disk → press **Space/Enter** on `PHASE: CONFIRM` (or use `-AutoRunSeconds 5` for unattended countdown).
2. Back in Windows (Administrator PowerShell):
   ```powershell
   .\gpu-ul.ps1 audit
   .\gpu-ul.ps1 unlock
   ```
3. Standalone CUDA verification (no admin required):
   ```powershell
   .\gpu-ul.ps1 verify
   ```

### 4. Seamless Future Upgrades (Zero BIOS Changes)
Whenever a new upstream `nv-uefi-unlocker` release ships, run one command:
```powershell
.\gpu-ul.ps1 upgrade
```
Because `sign` reuses your enrolled `certThumbprint`, your motherboard's Secure Boot `db` already trusts the newly signed `BOOTX64.EFI`.

---

## Optional Daily Automation (Opt-In)

1. **Unattended UEFI Confirmation**: Set `"autoRunSeconds": 5` in `config.local.json` and run `.\gpu-ul.ps1 build; .\gpu-ul.ps1 sign; .\gpu-ul.ps1 deploy` (writes `i_know_what_i_am_doing = 5` to `tx.ini`; pressing any key during the 5s countdown still aborts safely).
2. **Automatic Post-UEFI OVR Unlock at Logon**:
   ```powershell
   .\gpu-ul.ps1 auto-task -TaskAction install
   ```
   - On normal boots (without UEFI unlock): `RECONFIG_PLM` is closed → exits silently in <1s with zero writes.
   - On UEFI-unlocked boots: executes OVR unlock once, verifies all SMs via CUDA, and writes a per-boot lock file preventing retries.
3. **One-Shot UEFI `BootNext` Reboot** (leaves permanent `BootOrder` untouched):
   ```powershell
   # Preview matched firmware entry first (dry run)
   .\gpu-ul.ps1 reboot-to-unlock

   # Arm one-shot BootNext and reboot
   .\gpu-ul.ps1 reboot-to-unlock -Apply -RebootNow
   ```

---

## Testing & Verification

Run the self-contained test and hygiene suite (Windows PowerShell 5.1 & 7.x, no external modules required):

```powershell
.\tests\Run-Tests.ps1
# Include live CUDA multi-SM verification on a machine with an NVIDIA GPU:
.\tests\Run-Tests.ps1 -RunLiveCuda
```

---

## Documentation

- [Architecture & Safety Invariants](docs/architecture.md)
- [Secure Boot Route A & Seamless Re-Signing](docs/secure-boot-route-a.md)
- [Ada OVR SM Unlock & CUDA Verification](docs/ada-ovr-sm-unlock.md)
- [Troubleshooting & Cold Power-Off Recovery](docs/troubleshooting.md)
- [Changelog](CHANGELOG.md)

## License

MIT License — see [LICENSE](LICENSE). Upstream `nv-uefi-unlocker` remains under its own GPL-2.0 license.
