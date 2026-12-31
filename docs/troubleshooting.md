# Troubleshooting & Recovery

## 1. Recovery Iron Law (Read First)

If you encounter any of the following:
- UEFI `STOP`, exception, hang, or unverified FLR;
- Windows OVR race does not print `RESULT=RACE-OK`, freezes, or yields Device Manager Code 43;

**NEVER retry in the same boot session.** `gpu-ul.ps1 unlock` enforces this via a per-boot lock file (`logs/ovr-boot-lock-<bootId>.json`).

Recovery procedure:
1. Perform a **full power-off** (cold power cycle, wait ~5–10 seconds for rails to discharge).
2. Power on normally into `Windows Boot Manager` (do not select the unlock boot entry).
3. Inspect `<TargetDrive>\loader.log` and `<WorkRoot>\logs\ovr-*.txt`.

---

## 2. Common Issues & Fixes

### Issue A: Selected UEFI Unlock Entry, Screen Flashed Back Immediately, No `loader.log`
- **Cause**: Secure Boot rejected `BOOTX64.EFI` (or `EFI\BOOT\BOOTX64.EFI` is missing).
- **Fix**:
  1. Run `.\gpu-ul.ps1 status` and confirm `Signer` matches your enrolled `NVUU-SB` certificate.
  2. Re-check BIOS `Secure Boot → Key Management → db` to confirm `NVUU-SB.cer` was appended (`Public Key Certificate`) and `Secure Boot Mode = Custom`.

### Issue B: `audit` Reports `CONFIRM: 30s timeout - ABORT to Windows, NOTHING was unlocked`
- **Cause**: Space or Enter was not pressed within 30 seconds at `PHASE: CONFIRM` (or a wireless/Bluetooth keyboard was not active in UEFI `ConIn`).
- **Fix**:
  - Reboot via one-time menu and press Space/Enter promptly, **or**
  - Switch to unattended 5-second countdown by setting `"autoRunSeconds": 5` in `config.local.json` and running `.\gpu-ul.ps1 build; .\gpu-ul.ps1 sign; .\gpu-ul.ps1 deploy`.

### Issue C: Windows Start Menu / Search Turns Blank After OVR Unlock
- **Cause**: Known benign side effect when `pnputil /disable-device` and `/enable-device` reload `nvlddmkm` on Windows 11.
- **Fix**: `gpu-ul.ps1 unlock` automatically restarts `StartMenuExperienceHost` and `SearchHost` when `"fixBlankStartMenu": true`. Manually:
  ```powershell
  Stop-Process -Name StartMenuExperienceHost, SearchHost -Force -ErrorAction SilentlyContinue
  ```

### Issue D: Windows Defender Flags `ssdiag-x86_64-windows-*.exe`
- **Cause**: `ssdiag` is an unsigned Rust binary embedding the Intel-signed `pmxdrv.sys` physical-memory transport driver (heuristic false positive; `BOOTX64.EFI` and `make-usbroot.ps1` are unaffected).
- **Fix**: Verify the binary's SHA-256 against official `SHA256SUMS.*` (`gpu-ul.ps1 sync` checks this automatically), then add your `workRoot` directory (e.g., `E:\nv-uefi-unlocker`) to Windows Defender exclusions.

### Issue E: `ssdiag` Refuses to Run Due to ACPI SDEV + VBS (`0x1EA` Guard)
- **Cause**: On systems that expose an ACPI `SDEV` table while VBS is active, direct PCI ECAM mapping triggers Windows bugcheck `0x1EA` (`SECURE_PCI_CONFIG_SPACE_ACCESS_VIOLATION`). `ssdiag` fails closed to protect the system.
- **Fix**: Check `ssdiag --inventory` (`SDEV table (ACPI) = absent` is safe). If `SDEV` is present, disable Enhanced Sign-in Security / Enhanced Windows Biometric Security in BIOS or disable VBS before running `ssdiag`.

### Issue F: `reboot-to-unlock` Cannot Match Firmware Entry
- **Cause**: Motherboard firmware exposes a generic description (such as `UEFI OS`) without the volume label.
- **Fix**: Run `.\gpu-ul.ps1 reboot-to-unlock` (dry-run) in an Administrator PowerShell to list all non-Windows firmware entries with their `{GUID}`, then pass `-BootGuid '{...}' -Apply`.
