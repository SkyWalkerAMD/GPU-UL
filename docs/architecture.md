# GPU-UL Architecture & Safety Invariants

## 1. End-to-End Lifecycle

`GPU-UL` automates the complete Windows host workflow around `physicsdolphin/nv-uefi-unlocker` without embedding any upstream binary, NVIDIA firmware blob, or machine secret in Git:

```text
[1. sync]     GitHub Releases API -> outer SHA256SUMS.* verify -> extract -> inner SHA256SUMS.txt verify
                  │
[2. scan]     ssdiag read-only scan -> Parse-SsdiagOutput -> classify [REC]/[OFF]/[DEF] & OVR ceiling
                  │
[3. build]    upstream make-usbroot.ps1 (-Work <non-C:>\inputs, -Out <workRoot>\usbroot)
                  │
[4. sign]     Route A RSA-3072 cert (Cert:\CurrentUser\My) -> Set-AuthenticodeSignature (SHA256)
              -> independent PE32+ Authenticode SHA-256 + .NET SignedCms cryptographic verify
                  │
[5. deploy]   ESP hard-guard -> backup old BOOTX64.EFI -> clean retired markers -> copy -> SHA-256 verify
                  │
[6. UEFI]     Motherboard one-time boot menu (or opt-in BootNext) -> BOOTX64.EFI opens FEAT/XVE/RECONFIG PLMs
              -> writes SS0/SS1 & Quadro -> FLR -> native GOP -> chainloads Windows Boot Manager
                  │
[7. audit]    Test-LoaderLog checks timestamp freshness + 5 critical gates + archives loader.log
                  │
[8. unlock]   Per-boot lock -> read-only RECONFIG_PLM check -> ssdiag --ovr-race --sync-wpr -> post readback
                  │
[9. verify]   Zero-Python nvcuda.dll P/Invoke -> verify MULTIPROCESSOR_COUNT, %nsmid, distinct %smid, 0 FMA errors
```

## 2. Hard Safety Invariants

1. **Zero Proprietary / Zero Secret Repository Hygiene**:
   - No `.bin`, `.efi`, `.exe`, `.zip`, `.pfx`, `.key`, `.cer`, BIOS key backups (`PK`/`KEK`/`db`/`dbx`), or machine-specific logs may ever enter Git or release source archives.
   - Enforced locally and in CI by `tests/check-repo-hygiene.ps1`.
2. **System ESP Protection**:
   - `Assert-SafeTargetDirectory` in `lib/Media.ps1` refuses any target containing `EFI\Microsoft\Boot\bootmgfw.efi`, preventing accidental modification of the Windows Boot Manager ESP.
   - Deployment also refuses any staging directory containing private key files (`.pfx`, `.p12`, `.key`).
3. **Never Modify Permanent Disk Partitions or BootOrder Silently**:
   - `partition-guide` is strictly read-only and prints example manual commands.
   - `reboot-to-unlock` uses `bcdedit /set {fwbootmgr} bootsequence <GUID>` (one-shot UEFI `BootNext`) only when `-Apply` is explicitly passed, and refuses any entry pointing to `bootmgfw.efi` or `Windows Boot Manager`. Permanent `displayorder` / `BootOrder` is never modified.
4. **Per-Boot Anti-Retry Discipline**:
   - Before executing any `ssdiag --ovr-race` write, `unlock` writes `logs/ovr-boot-lock-<bootId>.json` keyed to `Win32_OperatingSystem.LastBootUpTime`.
   - Any subsequent `unlock` invocation during the same boot session (manual or Scheduled Task) refuses to run and instructs the user to perform a full cold power-off first.
5. **Silent Zero-Write Normal Boot Behavior**:
   - When the optional Scheduled Task (`GPU-UL-AutoUnlock`) runs on a normal boot where the user did not run the UEFI loader, `RECONFIG_PLM (0x008200d8)` reads closed (`0xffffff8f`) and the task exits 0 immediately with zero GPU writes and zero display disruption.
6. **Strict Windows PowerShell 5.1 Compatibility**:
   - All `.ps1` files avoid PowerShell 6/7-only syntax (`&&`, `||`, `??`, `?.`, ternary, `ConvertFrom-Json -AsHashtable`, multi-child `Join-Path`) so the Scheduled Task and CLI run natively on inbox `powershell.exe` 5.1 as well as PowerShell 7.x.

## 3. Configuration Precedence

Configuration is loaded in `lib/Common.ps1` in increasing priority:
1. Built-in safe defaults (`Get-GpuUlDefaultConfig`)
2. `config.local.json` (gitignored, or `-ConfigPath <file>`)
3. Environment variable `GPU_UL_WORK_ROOT` (for `workRoot`)
4. Explicit CLI parameters passed to `gpu-ul.ps1`

## 4. One-Click State Machine & Native Visual Console (`v0.2.0+`)

`lib/OneClick.ps1` exposes `Get-GpuUlLiveSnapshot` and `Resolve-OneClickPlan`, providing a deterministic state machine shared by both the CLI (`gpu-ul.ps1 oneclick`) and the native Windows WinForms console (`gpu-ul-gui.ps1`, double-clicked via `GPU-UL.cmd`):

| Stage | Condition | Recommended Action |
| --- | --- | --- |
| `ReadOnlyScanOnly` | Detected GPU is out-of-scope (`GP10x` Pascal, Hopper, or Blackwell) | Read-only `scan` / `verify` only; never prompts to deploy UEFI unlock media, install Auto-Task, or reboot |
| `InitConfig` | `config.local.json` absent or `targetDrive` unset | Run Setup Wizard (auto-discovers non-`C:` work root, FAT32 volumes, GPU Device ID) |
| `SyncAndDeploy` | No synced release or `<TargetDrive>\EFI\BOOT\BOOTX64.EFI` missing | Run full `sync -> build -> sign -> deploy` |
| `UnlockNow` | Ada GPU with fresh `<TargetDrive>\loader.log` passing gates and live SMs < expected | Run elevated `audit -> unlock -> verify` |
| `AlreadyUnlocked` | Fresh `loader.log` passed on non-OVR family (`tu10x`/`tu11x`/`ga102`), or Ada live CUDA SMs >= expected | Run standalone zero-Python `nvcuda.dll` verification |
| `RebootToUnlock` | Signed media ready on a normal boot | Ensure AutoTask ready (Ada only), preview matched firmware GUID, confirm, arm one-shot `BootNext` |

Desktop shortcuts (`gpu-ul.ps1 shortcut`) create `GPU-UL Console.lnk` (non-elevated; elevates via UAC on demand) and `GPU-UL One-Click Reboot Unlock.lnk` (with Shell Link Header `SLDF_RUNAS_USER` bit `0x20` at offset `0x15` and interactive confirmation before rebooting).

## 5. Visual Console Internals (`v0.2.7`)

`gpu-ul-gui.ps1` keeps every blocking operation off the WinForms UI thread:

| Concern | Mechanism | Notes |
| --- | --- | --- |
| Status snapshot + fast CUDA probe + core map | Dedicated background runspace (`[powershell]::BeginInvoke`) polled by a 120 ms UI timer | The runspace dot-sources `lib/*.ps1` once; results are rendered on the UI thread only |
| Live telemetry | Compiled C# `GpuUl.SmiPoller` thread running `nvidia-smi --query-gpu=... --format=csv,noheader,nounits` every 2 s | No PowerShell code on the worker thread (avoids the PS 5.1 runspace-affinity deadlock class); 8 s hard timeout per call |
| Elevated (UAC) tasks | Hidden elevated wrapper appends child output to a temp UTF-8 log; the UI timer tails it with `Read-GpuUlLogTail` (complete lines only, CJK-safe) | Replaces the previous blocking `Start-Process -Wait` |
| Theme | `Get-GpuUlSystemTheme` reads `HKCU\...\Themes\Personalize\AppsUseLightTheme` every 3 s; `Get-GpuUlThemePalette` returns a dark or light palette; `GpuUl.NativeTheme` sets the DWM dark title bar | Header and log console stay dark in both modes |

Timing safety: `gpu-ul.ps1 unlock` creates `<workRoot>\logs\ovr-race.inprogress` (via `Get-OvrRaceMarkerPath`) for the duration of the `--ovr-race` call and always removes it in `finally`. While the marker exists, `GpuUl.SmiPoller` skips polling and `Get-GpuUlLiveSnapshot` skips the CUDA probe, so neither can touch the GPU during the driver-enable window. The GUI additionally pauses telemetry whenever any task it launched is running.

The SM / TPC core map comes from `Get-GpuUlLatestTopology`, which scans the newest `scan-*.txt` / `ovr-post-*.txt` / `ovr-pre-*.txt` logs, takes the first one that contains a GPC x TPC matrix (`Parse-SsdiagOutput` -> `GpcMatrix`), and flags whether it was written after `LastBootUpTime` (current boot) or is stale.

## 6. Upstream `v2.3.0-rc8` & `ssdiag 0.9.16` Architecture (`v0.2.8`)

1. **SemVer Release Sync & GA102 Payload Guard (`lib/ReleaseSync.ps1`, `lib/Media.ps1`)**:
   - `Compare-GpuUlVersionTag` compares upstream release tags and versioned `ssdiag` assets by numeric SemVer components (including pre-release suffixes such as `rc8` vs `rc10` and `0.9.16` vs `0.9.9`) instead of lexicographic string order.
   - `SHA256SUMS.*` manifests are always fetched fresh before outer and inner SHA-256 verification so cached manifests never mask upstream changes.
   - When an upstream release ships `v67-ga102-aon42.bin`, `sync` optionally caches and SHA-256-verifies it alongside the release bundle.
   - `build` enforces `-Ga102Payload default|aon-all` (persisted via `"ga102Payload": "default"` in config): `"default"` stays on the standard 1-write GA102 payload, while `"aon-all"` checks that the synced upstream `make-usbroot.ps1` exposes `-Ga102Payload` (rc8+) and delegates generation of the 42-write AON golden payload to it (standalone `v67-ga102-aon42.bin` caching and SHA-256 verification occur during `sync`).
2. **4-Family `loader.log` Auditor & Scoped Fatal Patterns (`lib/Parsers.ps1`)**:
   - `Test-LoaderLog` auto-detects and audits all four upstream UEFI loader families: `ad102` (Ada 3-gate), `ga102` (both 1-write default and 42-write AON golden), `tu10x`, and `tu11x`.
   - Fatal error matching is scoped to true abort, halt, and `CONFIRM` timeout lines rather than matching any `REFUSED` substring, keeping audits immune to non-fatal `v2.3.0-rc8` advisory lines (`ACPI-WIDEN: REFUSED`, `REBAR-ROUTE-AUTO: ... refused`, `REBAR-PLACE: REFUSED`, `ACPI-PATCH: INI-REFUSED`).
3. **Full `v2.3.0-rc8` `tx.ini` Non-Managed Key Preservation (`lib/Media.ps1`)**:
   - Rebuilding staged or deployed `tx.ini` strips only stale GPU-UL-managed keys (`i_know_what_i_am_doing`, `quadro`) and preserves all non-managed user directives intact: standard key-value rc8 options (`rebar_route`, `rebar_realloc`, `acpi_widen`, `devid_swap`, `ecc`, `msix`, `rebar_cap`, `sriov`), bare flag keys without `=`, and repeatable multi-occurrence keys.
4. **Out-of-Scope `ReadOnlyScanOnly` Stage & Non-OVR Family Routing (`lib/Common.ps1`, `lib/OneClick.ps1`, `gpu-ul-gui.ps1`)**:
   - Out-of-scope architectures — Pascal (`GP10x`), Hopper (`GH100`), and Blackwell (`GB10x`/`GB20x`) — enter `ReadOnlyScanOnly`, restricting orchestration to read-only `scan` and `verify` without prompting to deploy UEFI unlock media or reboot.
   - Supported non-OVR families — Turing (`TU10x`/`TU11x`) and Ampere (`GA10x`) — do not use the Windows-side Ada OVR race; a fresh passing UEFI `loader.log` transitions directly to `AlreadyUnlocked`, and `oneclick` / GUI skip the Ada-only `GPU-UL-AutoUnlock` logon task.
