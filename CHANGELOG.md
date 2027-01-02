# Changelog

All notable changes to `GPU-UL` are documented in this file. Dates use Asia/Tokyo (JST, UTC+9).

## [0.2.9] - 2027-01-02

### Changed
- **Live telemetry trend sparklines (`gpu-ul-gui.ps1`)**: every GPU telemetry row (temperature, board power, core / memory clock, VRAM, load, fan) now shows a 60-second sparkline (30 samples at 2 s) between the label and the value, auto-scaled with a per-metric minimum span so small changes stay visible; the header notes the trend window.
- **Interactive SM / TPC core map (`gpu-ul-gui.ps1`)**: larger cells, `T0..Tn` TPC row labels, the cut tag printed inside non-active cells, a hover outline plus tooltip (`GPCx.TPCy`, tag meaning, SM per TPC), and click-to-copy of `GPCx.TPCy [TAG]` to the clipboard (logged in the console).
- **Resizable, collapsible log (`gpu-ul-gui.ps1`)**: the dashboard and the log now sit in a horizontal splitter with a dotted grip; the log can be dragged to any height or collapsed to its header bar with the new `Collapse` / `Expand Log` button, and it expands automatically whenever a task starts. The core map gets more vertical space (status 42% / core map 58%).

### Added
- **`lib/GuiSupport.ps1`**: `New-GpuUlTelemetryHistory`, `Add-GpuUlTelemetrySample`, `Get-GpuUlSparklinePoints`, `Get-GpuUlSeriesRange`, `Get-GpuUlTpcTagInfo`, `Format-GpuUlTpcLabel`, `Find-GpuUlTopoCell`, `Get-GpuUlSplitDistance`; `Get-GpuUlLatestTopology` now returns `SmPerTpc`.
- **Check 18 (`tests/Run-Tests.ps1`)** (mutation-verified) and an extended GUI smoke test covering sparkline history, core-map hit-testing/tooltips, and log collapse/expand (including a collapsed-layout screenshot with `-SnapshotDir`).

## [0.2.8] - 2027-01-02

### Fixed
- **SemVer Release & `ssdiag` Asset Ordering + Fresh Manifests (`lib/ReleaseSync.ps1`)**: Replaced lexicographic tag/asset comparison with numeric SemVer `Compare-GpuUlVersionTag` (handling multi-digit pre-release suffixes and `ssdiag` versions such as `0.9.16`) and forced always-fresh `SHA256SUMS.*` manifest downloads before outer/inner SHA-256 verification.
- **Scoped Fatal Patterns in `loader.log` Audit (`lib/Parsers.ps1`)**: Scoped fatal matching in `Test-LoaderLog` so benign `v2.3.0-rc8` advisory refusals (`ACPI-WIDEN: REFUSED`, `REBAR-ROUTE-AUTO: ... refused`, `REBAR-PLACE: REFUSED`, `ACPI-PATCH: INI-REFUSED`) never trigger false-negative failures while genuine `CONFIRM` timeouts, `STOP`, and fatal aborts still fail immediately.
- **Full `v2.3.0-rc8` `tx.ini` User Directive Preservation (`lib/Media.ps1`)**: Upgraded `tx.ini` generation to strip only stale GPU-UL-managed keys while preserving every non-managed directive verbatim — including rc8 options (`rebar_route = auto|config`, `rebar_realloc = auto`, `acpi_widen`, `devid_swap`, `ecc`, `msix`, `rebar_cap`, `sriov`), bare keys without `=`, and repeatable multi-line keys.

### Added
- **4-Family `loader.log` Auditor (`lib/Parsers.ps1`)**: Extended `Test-LoaderLog` to auto-detect and audit `ad102` (Ada 3-gate), `ga102` (1-write default and 42-write AON golden), `tu10x`, and `tu11x` UEFI logs.
- **Ampere GA102 42-Write AON Opt-In (`lib/Common.ps1`, `lib/ReleaseSync.ps1`, `lib/Media.ps1`, `gpu-ul.ps1`, `config.example.json`)**: Added `"ga102Payload": "default"` config key, `-Ga102Payload default|aon-all` CLI guard, and optional SHA-256-verified caching of `v67-ga102-aon42.bin` when shipped by upstream releases.
- **`ReadOnlyScanOnly` Stage & Non-OVR Family Routing (`lib/Common.ps1`, `lib/OneClick.ps1`, `lib/i18n.json`, `gpu-ul.ps1`, `gpu-ul-gui.ps1`)**: Detects out-of-scope Pascal (`GP10x`), Hopper, and Blackwell GPUs and routes them to `ReadOnlyScanOnly` (never prompting to deploy UEFI unlock media, install Auto-Task, or reboot); routes non-OVR Turing/Ampere GPUs directly to `AlreadyUnlocked` after a passing UEFI boot.
- **Setup Wizard `Pinned Release Tag` Field (`gpu-ul-gui.ps1`, `lib/i18n.json`)**: Added `Pinned Release Tag` to the visual Setup Wizard (leave blank to auto-track the latest upstream release).
- **Check 17 Regression & Mutation Tests (`tests/Run-Tests.ps1`)**: Verifies SemVer tag/asset ordering (`Compare-GpuUlVersionTag`), 4-family `loader.log` auditing + rc8 non-fatal refusal immunity + mutation failure checks, full rc8 `tx.ini` preservation (bare/repeatable keys + stale managed key stripping), `-Ga102Payload` guard, and `ReadOnlyScanOnly` / non-OVR routing.

### Changed
- Updated [`README.md`](README.md), [`README.zh-CN.md`](README.zh-CN.md), [`docs/architecture.md`](docs/architecture.md), [`docs/ada-ovr-sm-unlock.md`](docs/ada-ovr-sm-unlock.md), and [`config.example.json`](config.example.json) for `v2.3.0-rc8` + `ssdiag 0.9.16` compatibility, including the `ssdiag 0.9.16` GSP-RM `--sync-offset 0x1fa814` advisory and post-`RACE-OK` S3/re-init caution.

## [0.2.7] - 2027-01-01

### Changed
- **Redesigned Visual Console (`gpu-ul-gui.ps1`)**: Rebuilt on `TableLayoutPanel` cards with DPI-aware scaling (`AutoScaleDimensions` 96 DPI), auto-maximizing when the window does not fit the screen working area.
  - **Follows the Windows light/dark app theme** (`AppsUseLightTheme`, re-checked every 3 s) with matching DWM dark title bar; header and log console stay dark in both modes.
  - **5-step progress bar** (`Configure -> Deploy Media -> Reboot Unlock -> OS SM Unlock -> CUDA Verify`; Turing shows `UEFI SM Unlock`).
  - **Status rows with green / yellow / red dots**, `...` ellipsis for long paths, and full-text tooltips.
  - **SM / TPC core map**: GPC x TPC grid (ON / OFF / REC / DEF colors) from the newest `scan` / `ovr-post` log with die summary, current-boot vs. stale indicator, and a `Scan Cores` button.
  - **Live GPU telemetry card**: temperature, board power vs. limit, core / memory clocks, VRAM, load, and fan via `nvidia-smi` every 2 s with color bars.
  - **Color-coded log** (`RichTextBox`) with `Copy Log` / `Export Log` / `Clear Log`, auto-trimmed beyond 6,000 lines.
  - Disabled primary buttons are visibly dimmed; `&` in labels/buttons is no longer swallowed as a mnemonic.
- **No more UI freezes**: status refresh and the fast CUDA probe run in a background runspace; elevated (UAC) tasks stream their output live (UTF-8 tail, CJK-safe) instead of blocking the window with `Start-Process -Wait`.

### Added
- **`lib/GuiSupport.ps1`**: `Get-GpuUlSystemTheme`, `Get-GpuUlThemePalette`, `Get-OneClickStepIndex`, `Get-GpuUlStatusLevels`, `Get-LogLineLevel`, `ConvertFrom-NvSmiTelemetry`, `Get-GpuUlLatestTopology`, `Read-GpuUlLogTail`, and compiled C# `GpuUl.SmiPoller` / `GpuUl.NativeTheme`.
- **`Parse-SsdiagOutput` -> `GpcMatrix`** (`lib/Parsers.ps1`): full per-GPC TPC tag matrix (last occurrence wins).
- **OVR race timing guard**: `gpu-ul.ps1 unlock` now holds `<workRoot>\logs\ovr-race.inprogress` (`Get-OvrRaceMarkerPath`, `lib/Common.ps1`) during `--ovr-race`; telemetry polling and the snapshot CUDA probe back off while it exists.
- **Check 16 (`tests/Run-Tests.ps1`)** and an extended GUI smoke test (both palettes, every custom painter, color log, optional `-SnapshotDir` PNG export).

## [0.2.6] - 2026-12-31

### Fixed
- **Turing (`TU10x`/`TU11x`) `ssdiag` FEAT_PLM & Quadro Parsing (`lib/Parsers.ps1`, `gpu-ul.ps1`)**: Detects Turing GPUs across `ssdiag` family, die, and verdict lines; reads Turing `FEAT_PLM` from `0x00409650` (instead of Ampere/Ada `0x00823804`) and `READOUT_0` Quadro state from `0x00409660` (handling Turing bits `[7:6]` and ECC bits `[31:12]`); prints Turing-specific gate lines in `scan` instead of misleading Ada `XVE_PLM`/`RECONFIG_PLM` flags.
- **Turing `loader.log` Audit (`lib/Parsers.ps1`, `gpu-ul.ps1`)**: Auto-detects Turing (`tu10x`) `loader.log` entries (`(Turing 0x4096xx block)`, `TX-tu10x:`, `HANDOFF-OUT ... tu10x:unlock=true`, and `QUADRO 0x409654`) so `audit` and live GUI status pass without falsely requiring Ada-only `SEC2 MAILBOX0=0x67b00001`, `XVE_PLM(0x88ff4)`, or `RECONFIG_PLM(0x8200d8)` gates.
- **Turing-Aware One-Click State Machine & GUI Auto-Task Guidance (`lib/Common.ps1`, `lib/OneClick.ps1`, `lib/i18n.json`, `gpu-ul-gui.ps1`, `gpu-ul.ps1`)**:
  - Added `Test-NvidiaTuringGpu` (zero-admin detection via PCI ID `0x1E02..0x1FFF`/`0x2182..0x21D1`, CUDA `sm_75`, die `TU10x`/`TU11x`, or GPU name).
  - On Turing GPUs, UEFI-unlocked boots transition directly to `AlreadyUnlocked` (never prompting for OS-side Ada OVR), `oneclick -RebootUnlock` skips installing the Ada-only `GPU-UL-AutoUnlock` Scheduled Task, `unlock` exits cleanly with guidance, and the GUI disables installing the Ada Auto-Task (or offers one-click removal if previously installed).

### Added
- **Check 15 (`tests/Run-Tests.ps1`) & Extended GUI Smoke Check**: Verifies Turing vs Ada/Ampere GPU discrimination, `0x00409650` `FEAT_PLM` & `0x00409660` `QUADRO` `ssdiag` parsing, Turing `loader.log` pass/fail audit, Turing `AlreadyUnlocked` state-machine routing, and Turing GUI `BtnAutoTask` disable behavior.

## [0.2.5] - 2026-12-31

### Fixed
- **Multilingual `bcdedit /enum firmware` Parsing (`lib/Parsers.ps1`)**: Generalized firmware entry parsing to support non-English localized Windows `bcdedit` identifier labels (e.g., Chinese `标识符`, Japanese, European locales) instead of matching English `identifier` only.
- **Automatic UEFI `BootNext` NVRAM Entry Creation (`lib/Automation.ps1`)**: When no existing firmware boot entry points to `<TargetDrive>\EFI\BOOT\BOOTX64.EFI` (common on newly created `NVUNLOCK` partitions), `reboot-to-unlock -Apply` and GUI **One-Click Reboot Unlock** automatically create a clean `GPU-UL NVUNLOCK` (`101fffff`) entry and arm one-shot `bootsequence` without altering permanent `displayorder` (`BootOrder`).
- **Elevated UAC Output Capture in GUI (`gpu-ul-gui.ps1`)**: Captures stdout/stderr from UAC-elevated commands back into the GUI dark log console so errors and progress never vanish when an elevated window closes.
- **Turing (`TU10x`/`TU11x`) Support & Deploy Summary Fix**: Preserves custom `tpc_unlock`/`tpc_lock`/`gpc_unlock` lines in `<TargetDrive>\tx.ini` across AutoRun rebuilds (`lib/Media.ps1`), displays accurate 64-CUDA/SM `[OFF]` unlock potential for Turing GPUs in `scan`, and fixes nested array display in `gpu-ul.ps1 deploy` summary logs.

### Added
- **Check 14 (`tests/Run-Tests.ps1`)**: Verifies localized Chinese `bcdedit` parsing + template selection, Turing TU104 46->48 SM (3072 CUDA) potential calculation, and `tx.ini` `tpc_unlock` preservation across rebuild/deploy.

## [0.2.4] - 2026-12-31

### Fixed
- **Automatic Windows System Proxy (WinINET) Inheritance**: Added `Resolve-EffectiveProxyUri` and `Sync-WindowsSystemProxyEnv` (`lib/ReleaseSync.ps1`), automatically detecting active Windows System Proxies (e.g., Clash / v2rayN / corporate proxy) when `HTTPS_PROXY`/`HTTP_PROXY` env vars are unset and propagating them to both `sync` downloads and upstream `make-usbroot.ps1` (`lib/Media.ps1`) — eliminating silent stalls on `release-assets.githubusercontent.com`.
- **Live Download Progress & Stall Timeout (`GpuUl.HttpDownloader`)**: Replaced silent unbounded `curl.exe -sS` calls with a native C# `HttpWebRequest` downloader (falling back to `curl.exe --proxy --speed-time 25 --speed-limit 1024` for SOCKS proxies) that logs live MB / % / speed every second, enforces a 25-second read-stall timeout with up to 3 automatic retries, and verifies exact `Content-Length` before atomic `.part` rename.

### Added
- **Check 13 (`tests/Run-Tests.ps1`)**: Verifies proxy credential redaction, explicit proxy precedence, and loopback `HttpDownloader` 128 KB atomic download + SHA-256 verification on both Windows PowerShell 5.1 and PowerShell 7.

## [0.2.3] - 2026-12-31

### Fixed
- **File-Lock & Partial-Download Resilience**:
  - Upgraded `Get-FileSha256Lower` (`lib/Common.ps1`) to open files with `FileShare.ReadWrite | FileShare.Delete` plus automatic backoff retries (up to 6 attempts), preventing `Get-FileHash` failures during Windows Defender / antivirus scans or concurrent read handles, and emitting an actionable error on genuine exclusive locks.
  - Made `Invoke-CurlDownload` (`lib/ReleaseSync.ps1`) atomic via unique `.part` temp files and `-sS` silent-progress mode, and added `Invoke-VerifiedCachedDownload` to automatically discard and re-download corrupted/partial cached archives instead of stalling on stale partial `.zip` files.
  - Upgraded `GpuUl.AsyncProcessRunner.Cancel()` (`lib/OneClick.ps1`) to terminate the entire child process tree via `taskkill.exe /PID <pid> /T /F`, ensuring stopping a GUI task never leaves an orphaned `curl.exe` holding a write lock.

### Added
- **Check 12 Regression Suite (`tests/Run-Tests.ps1`)**: Verifies concurrent `FileShare.ReadWrite` SHA-256 hashing, actionable exclusive-lock error reporting, and process-tree `Cancel()` termination on both Windows PowerShell 5.1 and PowerShell 7.

### Documentation
- Expanded both [`README.md`](README.md) and [`README.zh-CN.md`](README.zh-CN.md) with a complete One-Click Guide covering all 3 entrypoints (`GPU-UL.cmd`, `GPU-UL Console.lnk`, `GPU-UL One-Click Reboot Unlock.lnk`), the 5-stage `Smart One-Click` state-machine table, a button-by-button Visual Console reference, and the first-time / daily / upgrade workflows.

## [0.2.2] - 2026-12-31

### Changed
- **Clearer Smart One-Click Button Label**: Retained the persistent **`一键智能执行 (<动作>)`** / **`Smart One-Click (<Action>)`** prefix across all 5 state-machine stages in `lib/i18n.json` (and widened the primary green button to `244px` in `gpu-ul-gui.ps1`) so the smart primary button is immediately distinguishable from `一键同步升级`.
- **Test Assertion Coverage**: Extended Check 10 in `tests/Run-Tests.ps1` to verify the Smart One-Click prefix across all 5 stages.

## [0.2.1] - 2026-12-31

### Fixed
- **Critical PowerShell 5.1 WinForms Async Stdout Deadlock**: Replaced PowerShell scriptblock `DataReceivedEventHandler` delegates in `gpu-ul-gui.ps1` with a compiled native C# `GpuUl.AsyncProcessRunner` (`lib/OneClick.ps1`), eliminating background-thread Runspace stalls that silently dropped child stdout and left GUI buttons permanently disabled on Windows PowerShell 5.1.
- **Child Stdin Hang Prevention & Error-Safe Button Restore**: Closed child `StandardInput` immediately on launch so sub-scripts never hang waiting for interactive input in hidden windows, and wrapped post-task `Refresh-GuiState` in `try/finally` so buttons always unlock cleanly.
- **High-DPI Layout Polish**: Switched `gpu-ul-gui.ps1` and the Setup Wizard to `AutoScaleMode = 'Dpi'`, widened the console (`1020x680`) and secondary `FlowLayoutPanel` controls so Chinese/English labels (`应用重签`, `UEFI 倒计时`, `刷新状态`) never wrap, clip, or lose contrast at 125%–150% DPI.

### Added
- **Stop Task & Partition Guide Buttons**: Added a live red **Stop / 停止任务** button to cancel long-running background tasks on demand, a **Partition Guide / 磁盘分区向导** button directly in the GUI, and live detected FAT32 volume hints inside the Setup Wizard.
- **Anti-Deadlock Regression Test (Check 11)**: Extended `tests/Run-Tests.ps1` Check 11 to stream 200 lines (~12 KB > 4 KB pipe buffer) through `GpuUl.AsyncProcessRunner` and assert 100% capture with zero hang on both Windows PowerShell 5.1 and PowerShell 7.

## [0.2.0] - 2026-12-31

### Added
- **One-Click Smart Engine (`lib/OneClick.ps1`)**:
  - `Get-GpuUlLiveSnapshot` & `Resolve-OneClickPlan`: Deterministic 5-stage state machine (`InitConfig` -> `SyncAndDeploy` -> `RebootToUnlock` -> `UnlockNow` -> `AlreadyUnlocked`) automatically identifying the next safe action without requiring users to memorize CLI subcommands.
  - `Get-GpuUlSystemDiscovery`, `New-GpuUlConfigObject`, `Save-GpuUlLocalConfig`, `Set-GpuUlAutoRunConfig`: Auto-detects non-`C:` fixed drives, non-ESP FAT32 unlock volumes, NVIDIA PCI Device IDs via CIM (no admin required), and existing Route A certificates.
  - `Install-GpuUlDesktopShortcuts` & `Remove-GpuUlDesktopShortcuts`: Creates `GPU-UL Console.lnk` (standard user, elevates on demand) and `GPU-UL One-Click Reboot Unlock.lnk` (official `SLDF_RUNAS_USER` UAC flag `0x20` at `.lnk` offset `0x15`).
- **Native Windows Visual Console (`gpu-ul-gui.ps1`) & Double-Click Launcher (`GPU-UL.cmd`)**:
  - Zero-dependency WinForms GUI running identically on Windows PowerShell 5.1 and PowerShell 7.x, featuring live status cards, instant Chinese/English (`中文 / EN`) switching, non-blocking live streaming log console (`ConcurrentQueue` + `Timer`), on-demand UAC elevation for admin actions, interactive Setup Wizard dialog, UEFI `autoRunSeconds` (`0s / 3s / 5s`) selector, AutoTask toggle, and Desktop shortcut generator.
  - Pure-LF `GPU-UL.cmd` double-click entrypoint launching the GUI with no args or forwarding CLI arguments directly to `gpu-ul.ps1`.
  - New CLI commands in `gpu-ul.ps1`: `oneclick` (`-RebootUnlock`, `-RebuildOnly`, `-ConfirmPrompt`), `gui`, `shortcut`, and `setup`.
- **Expanded Tests & Hygiene Gates**:
  - Added `lib/i18n.json` (UTF-8 no-BOM localization catalog) and enforced pure 7-bit ASCII across `.ps1`/`.psm1`/`.cmd` scripts in `tests/check-repo-hygiene.ps1` so Windows PowerShell 5.1 never mis-parses scripts on GBK/Shift-JIS ANSI locales.
  - Added Check 10 (`Resolve-OneClickPlan` 5-stage transitions, `Set-GpuUlAutoRunConfig`, Desktop `.lnk` creation + `SLDF_RUNAS_USER` binary flag check + removal) and Check 11 (`gpu-ul-gui.ps1 -SmokeTest` headless WinForms + EN/ZH localization render/dispose check) to `tests/Run-Tests.ps1`.
  - Extended `tests/check-repo-hygiene.ps1` pure-LF / UTF-8 no-BOM / zero-secret guard to `.cmd` launchers.

### Changed
- Updated `release.ps1` root allowlist to include `GPU-UL.cmd` and `gpu-ul-gui.ps1`, bumped `User-Agent` in `lib/ReleaseSync.ps1` to `GPU-UL/0.2.0`, and refreshed `README.md`, `README.zh-CN.md`, and `docs/architecture.md`.

## [0.1.1] - 2026-12-31

### Added
- **Bilingual Documentation**: Added complete Simplified Chinese README ([`README.zh-CN.md`](README.zh-CN.md)) paired with [`README.md`](README.md), with top language switchers and CI / License badges.

### Changed
- **CI Runner Modernization**: Upgraded `.github/workflows/ci.yml` from `actions/checkout@v4` (Node.js 20) to `actions/checkout@v7` (native Node.js 24) to eliminate GitHub Actions Node 20 deprecation warnings.
- **Release Packager & User-Agent**: Included `README.zh-CN.md` in `release.ps1` root file allowlist and updated the GitHub API `User-Agent` header in `lib/ReleaseSync.ps1` to `GPU-UL/0.1.1`.

## [0.1.0] - 2026-12-31

### Added
- **Unified PowerShell 5.1 CLI (`gpu-ul.ps1`)**: Single entrypoint supporting `status`, `sync`, `scan`, `build`, `sign`, `deploy`, `upgrade`, `audit`, `unlock`, `verify`, `auto-task`, `reboot-to-unlock`, and `partition-guide`, strictly compatible with both Windows PowerShell 5.1 and PowerShell 7.x.
- **Upstream Release Sync (`lib/ReleaseSync.ps1`)**: Queries `physicsdolphin/nv-uefi-unlocker` GitHub Releases (`-Tag`, `-Channel prerelease|stable`), downloads bundle `.zip`, `ssdiag-x86_64-windows-*.exe`, and `SHA256SUMS.*`, enforces dual-layer SHA-256 verification (outer manifest + inner `SHA256SUMS.txt`), and tracks active release metadata in `active-release.json`.
- **Secure Boot Route A Signing & Independent Verification (`lib/Signing.ps1`)**: Creates or reuses per-machine RSA-3072 CodeSigning certificates in `Cert:\CurrentUser\My`, exports DER `NVUU-SB.cer`, signs `BOOTX64.EFI` with SHA-256 Authenticode, and independently computes the canonical PE32/PE32+ Authenticode SHA-256 digest in pure PowerShell/.NET, validating cryptographic integrity via `System.Security.Cryptography.Pkcs.SignedCms.CheckSignature($true)` and exact signer-cert equality.
- **Safe Media Staging & Deployment (`lib/Media.ps1`)**: Non-interactive wrapper around upstream `make-usbroot.ps1` supporting `-AutoRunSeconds` and `-DisableQuadro` without mixing `tx.ini` and legacy markers; enforces hard ESP refusal (`EFI\Microsoft\Boot\bootmgfw.efi`), private-key upload refusal, automatic backup of previous `BOOTX64.EFI`, cleanup of retired pre-rc6 `\tx-ada-feat-only.txt`, post-copy per-file SHA-256 verification, and read-only GPT unallocated-space inspection (`partition-guide`).
- **Deterministic Parsers (`lib/Parsers.ps1`)**:
  - `Parse-SsdiagOutput`: Parses `ssdiag` 0.9.x output (`FEAT_PLM`/`XVE_PLM`/`RECONFIG_PLM`/`QUADRO`/`CANARY`/`VERDICT` and full `GPC×TPC` matrix) to classify `[REC]`, `[OFF]`, and `[DEF]` cuts and compute maximum OVR SM/CUDA potential.
  - `Test-LoaderLog`: Audits UEFI `loader.log` timestamp freshness against `LastBootUpTime`, detects 30-second `CONFIRM` timeout / `STOP` / `REFUSED`, and checks all 5 Ada three-gate criteria (`FEAT_PLM`, `XVE_PLM`, `RECONFIG_PLM`, `SEC2 MAILBOX0=0x67b00001`, `SS0/SS1`, `CANARY`, `HANDOFF-OUT`).
  - `Parse-BcdeditFirmware` & `Select-BootNextFirmwareEntry`: Safely locates non-Windows UEFI boot entries for one-shot `BootNext` while filtering out `{fwbootmgr}`, `{bootmgr}`, and `bootmgfw.efi`.
- **Zero-Python CUDA Multi-SM Verification (`lib/CudaVerify.ps1`)**: Inline C# P/Invoke over `nvcuda.dll` that queries `MULTIPROCESSOR_COUNT`, dynamically emits PTX matching device compute capability (`sm_75`/`sm_80`/`sm_86`/`sm_89`/`sm_90`), schedules `SM * 64` blocks × 256 threads, and validates `%nsmid`, 100% distinct `%smid` scheduling coverage, and zero errors on a 1,024-iteration deterministic INT32 + FP32 FMA compute loop.
- **Opt-In Daily Automation (`lib/Automation.ps1`)**:
  - Windows Scheduled Task (`GPU-UL-AutoUnlock`) with per-boot anti-retry lock (`ovr-boot-lock-<bootId>.json`) and zero-write silent exit on normal boots when `RECONFIG_PLM` is closed.
  - One-shot UEFI `BootNext` helper (`reboot-to-unlock`) defaulting to dry-run preview and preserving permanent `BootOrder`.
- **Documentation, Tests, Release & CI**:
  - Detailed durable documentation under `docs/` (`architecture.md`, `secure-boot-route-a.md`, `ada-ovr-sm-unlock.md`, `troubleshooting.md`).
  - Self-contained PowerShell 5.1 test suite (`tests/Run-Tests.ps1`) and repository hygiene guard (`tests/check-repo-hygiene.ps1`) covering Checks 01–08 plus optional live CUDA Check 09 (PS 5.1 AST & banned PS7 syntax, pure LF / UTF-8 no-BOM, zero-secret/zero-binary hygiene, parser unit tests, live synthetic PE32+ sign/verify/tamper-rejection test, ESP guard, anti-retry boot lock, and `bcdedit` selection).
  - `release.ps1` pure-LF source packager and `.github/workflows/ci.yml` running Checks 01–08 on Windows PowerShell 5.1 and PowerShell 7.
