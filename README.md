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
| `gpu-ul.ps1 oneclick` | **Smart one-click state machine** — auto-detects stage (`InitConfig` → `SyncAndDeploy` → `RebootToUnlock` → `UnlockNow` → `AlreadyUnlocked`, plus `ReadOnlyScanOnly` for out-of-scope GPUs) | Prompts before NVRAM writes or reboots; never prompts UEFI deploy/reboot on Pascal (`GP10x`), Hopper, or Blackwell |
| `gpu-ul.ps1 shortcut` | Create/remove Desktop shortcuts (`GPU-UL Console.lnk` + UAC `GPU-UL One-Click Reboot Unlock.lnk`) | Reboot shortcut always previews matched firmware GUID and confirms before rebooting |
| `gpu-ul.ps1 setup` | Interactive first-time setup wizard (auto-detects non-`C:` work drive, FAT32 target, NVIDIA GPU DeviceID, and Route A cert) | Writes gitignored `config.local.json` only |
| `gpu-ul.ps1 sync` | Fetch upstream `nv-uefi-unlocker` + `ssdiag` (`-Tag`, `-Channel prerelease\|stable`) | SemVer tag/asset comparison, always-fresh `SHA256SUMS.*`, dual-layer SHA-256 verification, optional `v67-ga102-aon42.bin` cache |
| `gpu-ul.ps1 scan` | Run read-only `ssdiag` scan and parse `GPC×TPC` matrix (`[REC]`/`[OFF]`/`[DEF]`, max OVR SM/CUDA ceiling, Secure Boot / HVCI / SDEV) | Strictly read-only, zero GPU writes |
| `gpu-ul.ps1 build` | Invoke upstream `make-usbroot.ps1` non-interactively (`-Family`, `-Ga102Payload default\|aon-all`, `-AutoRunSeconds`, `-DisableQuadro`) | Preserves all non-managed `v2.3.0-rc8` `tx.ini` keys (bare & repeatable) and strips stale managed keys without mixing formats |
| `gpu-ul.ps1 sign` | Generate or reuse per-machine RSA-3072 CodeSigning cert (`Cert:\CurrentUser\My`), sign `BOOTX64.EFI`, export `NVUU-SB.cer` | Pure PowerShell/.NET independent PE32+ Authenticode SHA-256 + `SignedCms` signature check; private key never touches FAT32 media |
| `gpu-ul.ps1 deploy` | Deploy staged `usbroot\` to a FAT32 USB stick or internal `NVUNLOCK` partition | Hard-refuses any volume containing `EFI\Microsoft\Boot\bootmgfw.efi` (ESP guard), backs up old EFI, removes retired markers, verifies SHA-256 per file |
| `gpu-ul.ps1 upgrade` | **One-command upgrade**: `sync` → `build` → `sign` → `deploy` | Reuses your already-enrolled Route A certificate — **no need to re-enter BIOS on upgrades** |
| `gpu-ul.ps1 audit` | Verify `<TargetDrive>\loader.log` freshness vs `LastBootUpTime` across 4 families (`ad102` / `ga102` / `tu10x` / `tu11x`), archive log | Scoped fatal detection catches 30s `CONFIRM` timeout / `STOP` / fatal aborts while ignoring non-fatal rc8 `ACPI-WIDEN` / `REBAR-*` / `ACPI-PATCH` refusals |
| `gpu-ul.ps1 unlock` | Automated Windows Ada OVR unlock (`ssdiag --ovr-race --sync-wpr`) + post-unlock readback + CUDA SM verification + optional blank Start Menu fix | Pre-checks `RECONFIG_PLM=0xffffffff` read-only; per-boot anti-retry lock refuses same-boot retries after any attempt |
| `gpu-ul.ps1 verify` | Standalone zero-Python `nvcuda.dll` verification (`MULTIPROCESSOR_COUNT`, PTX `%nsmid`, 100% distinct `%smid` scheduling coverage, >1M-thread INT32 + FP32 FMA check) | Runs without Administrator privileges |
| `gpu-ul.ps1 auto-task` | Optional opt-in Windows Scheduled Task (`install` / `remove` / `status`) for automatic post-UEFI OVR unlock at logon | Exits silently in <1s with zero writes on normal boots when `RECONFIG_PLM` is closed |
| `gpu-ul.ps1 reboot-to-unlock` | Optional opt-in one-shot UEFI `BootNext` (`bcdedit /set {fwbootmgr} bootsequence`) | Dry-run by default (`-Apply` required); never modifies permanent `BootOrder` |
| `gpu-ul.ps1 partition-guide` | Read-only disk unallocated space inspection for creating an internal 512 MB `NVUNLOCK` FAT32 partition | Never creates, shrinks, or formats partitions automatically |

### `v2.3.0-rc8` & `ssdiag 0.9.16` Compatibility Highlights (`v0.2.8`)

- **Full `v2.3.0-rc8` `tx.ini` Preservation**: Rebuilding or changing UEFI auto-run timers preserves all non-managed directives verbatim — including `rebar_route = auto|config`, `rebar_realloc = auto`, `acpi_widen`, `devid_swap`, `ecc`, `msix`, `rebar_cap`, `sriov`, repeatable multi-line keys, and bare keys without `=` — while cleanly stripping only stale GPU-UL-managed keys.
- **Ampere GA102 42-Write AON Opt-In (`-Ga102Payload aon-all`)**: Defaults to `"ga102Payload": "default"` (standard 1-write GA102). Pass `-Ga102Payload aon-all` (or set `"ga102Payload": "aon-all"` in `config.local.json`) to opt into the upstream 42-write AON golden payload (`v67-ga102-aon42.bin`, automatically cached and SHA-256-verified during `sync` when present).
- **4-Family `loader.log` Audit & `ReadOnlyScanOnly` Guard**: `audit` supports `ad102`, `ga102` (1-write & 42-write AON), `tu10x`, and `tu11x` with scoped fatal matching (immune to non-fatal rc8 `ACPI-WIDEN: REFUSED` / `REBAR-ROUTE-AUTO: ... refused` / `REBAR-PLACE: REFUSED` / `ACPI-PATCH: INI-REFUSED`). Pascal (`GP10x`) and other out-of-scope GPUs (Hopper / Blackwell) route into **`ReadOnlyScanOnly`**, keeping read-only `scan` and CUDA `verify` available while never prompting to deploy UEFI unlock media or reboot.
- **Setup Wizard `Pinned Release Tag`**: Pin a specific upstream tag (e.g. `v2.3.0-rc8`) or leave blank to auto-track the latest upstream release.

---

## Quick Start (One-Click GUI or PowerShell 5.1 / 7.x CLI)

### Option A — One-Click Visual Console (Zero CLI Required)

#### 1. Three One-Click Entrypoints
| Entrypoint | Elevation | What It Does |
| --- | --- | --- |
| **`GPU-UL.cmd`** (repo root) | Standard (auto-UAC on demand) | Double-click with no args to launch the native Windows WinForms console; pass CLI args (e.g. `GPU-UL.cmd oneclick`) to forward directly to `gpu-ul.ps1`. |
| **`GPU-UL Console.lnk`** (Desktop) | Standard (auto-UAC on demand) | Created via **Desktop Shortcuts** (`.\gpu-ul.ps1 shortcut`). Opens the visual control panel without unnecessary UAC prompts on read-only checks. |
| **`GPU-UL One-Click Reboot Unlock.lnk`** (Desktop) | UAC (`SLDF_RUNAS_USER`) | Single-click daily unlock trigger: prompts UAC once → ensures `GPU-UL-AutoUnlock` task is installed → previews matched firmware GUID → confirms `[Y/N]` → arms one-shot UEFI `BootNext` (permanent `BootOrder` untouched) and reboots in 5s. |

#### 2. How the Green `Smart One-Click` Button Works (State Machine)
The primary green button (`gpu-ul.ps1 oneclick`) inspects your live config, detected GPU architecture, target FAT32 media, `loader.log` gates, and live CUDA SM count, then always displays **`Smart One-Click (<Action>)`** matching the exact next safe step:

| Detected Stage | Green Button Label | Automatic Action Performed |
| --- | --- | --- |
| `ReadOnlyScanOnly` | **`Smart One-Click (Scan)`** | Out-of-scope GPU detected (Pascal `GP10x`, Hopper, or Blackwell): runs read-only diagnostics only and **never prompts to deploy UEFI unlock media or reboot**. |
| `InitConfig` | **`Smart One-Click (Setup)`** | Opens the Setup Wizard (auto-detects non-`C:` work root, non-ESP FAT32 drives, NVIDIA GPU PCI Device ID, and any existing Route A cert) to save gitignored `config.local.json`. |
| `SyncAndDeploy` | **`Smart One-Click (Deploy)`** | Runs the full `sync` (dual-layer SHA-256) → `build` → `sign` (RSA-3072 Route A + independent `SignedCms` verify) → `deploy` (ESP guard + backup + per-file SHA-256 verify) pipeline. |
| `RebootToUnlock` | **`Smart One-Click (Reboot)`** | On a normal boot with signed media ready: asks confirmation, ensures `GPU-UL-AutoUnlock` Scheduled Task is enabled (Ada only), arms one-shot UEFI `BootNext`, and reboots in 5s. |
| `UnlockNow` | **`Smart One-Click (Unlock)`** | After UEFI unlock boot on Ada (`loader.log` fresh & gates green): elevates via UAC to run `audit` → Ada OVR `unlock` (read-only `RECONFIG_PLM` check + per-boot anti-retry lock) → independent CUDA verify → Start Menu recovery. |
| `AlreadyUnlocked` | **`Smart One-Click (Verify)`** | GPU is already unlocked on this boot (including Turing/Ampere UEFI-only unlocks): runs standalone zero-Python `nvcuda.dll` multi-SM compute verification without requiring Admin. |

#### 3. Visual Console Controls Reference
- **Layout (v0.2.9)**: The console follows the Windows **light/dark app theme automatically** (re-checked every 3 s, including the dark title bar) and is organized top-to-bottom as:
  - **Header**: brand, a colored **stage badge**, the active theme, **`Switch to EN` / `切换中文`**, and **`Refresh`**.
  - **5-step progress bar**: `Configure → Deploy Media → Reboot Unlock → OS SM Unlock → CUDA Verify` (Turing shows `UEFI SM Unlock`); finished steps turn green with a check mark and the current step is highlighted.
  - **Live System Status**: one row each for GPU & CUDA, release / `ssdiag`, unlock media / EFI signer, `loader.log`, Auto-Unlock task, and the recommended step, each with a **green / yellow / red status dot**. Long paths are shortened with `...` and the full text appears on mouse hover.
  - **SM / TPC Core Map**: a GPC × TPC grid from the newest `scan` / `ovr-post` log under `<workRoot>\logs` (green = active, yellow = fused OFF, orange = recoverable `[REC]`, red = protected `[DEF]`), with `T0..Tn` TPC row labels, the cut tag printed inside non-active cells, the die summary (e.g. `AD103 39/40 TPC = 78/80 SM`), and whether the data comes from **this boot** or an older one. **Hover** any cell to see `GPCx.TPCy`, what the tag means, and SM per TPC; **click** a cell to copy `GPCx.TPCy [TAG]` to the clipboard. **`Scan Cores`** runs an elevated `scan` to refresh it.
  - **Live GPU Telemetry**: `nvidia-smi` every 2 s on a background thread — GPU temperature, board power vs. power limit, core and memory clocks, VRAM used, GPU load, and fan speed, each with a color bar and a **60-second trend sparkline** (auto-scaled so small changes stay visible). Polling **pauses automatically** while any task runs and while the Ada OVR race marker `<workRoot>\logs\ovr-race.inprogress` exists, so it can never disturb the unlock timing.
- **Non-blocking by design**: status refresh (including the fast CUDA probe) runs in a background runspace, and elevated (UAC) tasks now stream their output **live** into the log instead of freezing the window until they finish.
- **Top Bar**: **`Switch to EN` / `切换中文`** (instant bilingual UI switch) · **`Refresh`** (re-reads GPU/CUDA SMs, release, EFI signer, `loader.log`, AutoTask status, and the core map in the background).
- **Primary Row**:
  - **`Smart One-Click (<Action>)`** (Green): Runs the state-machine step above.
  - **`One-Click Reboot Unlock`** (Blue): Confirms, ensures AutoTask is active, arms one-shot `BootNext`, and reboots in 5s.
  - **`One-Click Upgrade`** (Purple): Runs `sync → build → sign → deploy` reusing your enrolled BIOS `db` certificate (zero BIOS changes needed).
  - **`Verify CUDA SMs`** (Teal): Runs zero-Python `nvcuda.dll` verification (`MULTIPROCESSOR_COUNT`, `%nsmid`, 100% distinct `%smid`, 0 FMA errors).
  - **`Stop`** (Red): Cancels any active background task immediately and unlocks all buttons.
- **Tools Row**:
  - **`Setup Wizard`**: Edit `config.local.json` visually with live detected FAT32 volume hints and a **`Pinned Release Tag`** field (leave blank to auto-track the latest upstream release, or enter a specific tag such as `v2.3.0-rc8`).
  - **`Partition Guide`**: Read-only GPT disk scan printing an exact 1-line admin command to create a 512 MB FAT32 `NVUNLOCK` partition (never modifies disks automatically).
  - **`Enable / Disable Auto-Task`**: Installs or removes the `GPU-UL-AutoUnlock` logon Scheduled Task (exits silently with zero writes on normal boots).
  - **`Desktop Shortcuts`**: Generates `GPU-UL Console.lnk` and `GPU-UL One-Click Reboot Unlock.lnk` on your Desktop.
  - **`UEFI Timer (0s / 3s / 5s)` + `Apply & Sign`**: Switches UEFI `PHASE: CONFIRM` between manual `Enter` (`0s`, recommended) and auto-countdown (`3s`/`5s`), then rebuilds, re-signs, and deploys to your target drive.
- **Log Panel**: color-coded lines (red = `[ERR]` / `FAIL`, yellow = `WARNING` / `NOT_UNLOCKED`, green = `PASS` / `OK`, blue = commands) plus **`Copy Log`**, **`Export Log`** (UTF-8 `.txt`, defaults to `<workRoot>\logs`), **`Clear Log`**, and **`Collapse` / `Expand Log`**. Drag the dotted splitter above the log to resize it; collapsing shrinks it to its header bar so the dashboard cards get the space, and the log expands automatically whenever a task starts.

#### 4. Typical One-Click Flow
1. **First-time setup**: Double-click `GPU-UL.cmd` → click **Setup Wizard** (if no FAT32 drive exists yet, plug in a FAT32 USB stick or click **Partition Guide** to create `NVUNLOCK`) → click **`Smart One-Click (Deploy)`** → enroll `<TargetDrive>\NVUU-SB.cer` into BIOS Secure Boot `db` (`Append`, one-time only) → click **Desktop Shortcuts**.
2. **Daily unlock**: Double-click Desktop **`GPU-UL One-Click Reboot Unlock.lnk`** → press `Y` → press `Enter` once at `PHASE: CONFIRM` (or skip pressing anything if you enabled the `3s` UEFI timer) → Windows logs in and `GPU-UL-AutoUnlock` completes OVR unlock + CUDA verification automatically ~8s after logon.
3. **Future upstream updates**: Open `GPU-UL Console.lnk` → click **`One-Click Upgrade`** (no BIOS changes required).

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
  "ga102Payload": "default",
  "releaseChannel": "prerelease",
  "pinnedTag": "",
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
