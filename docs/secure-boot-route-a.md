# Secure Boot Route A (`db → Append`) & Seamless Re-Signing

`GPU-UL` automates **Secure Boot Route A** (appending one per-machine self-signed certificate to the motherboard UEFI `db` Authorized Signatures database) so Secure Boot stays **ON** continuously without requiring `shim`/MOK or disabling Secure Boot.

## 1. Security Model

- **Per-machine trust**: `lib/Signing.ps1` creates a local RSA-3072 CodeSigning certificate (`KeyUsage=DigitalSignature`, `EKU=CodeSigning`, 10-year validity) in `Cert:\CurrentUser\My`.
- **Private key isolation**: The private key remains strictly inside the local Windows user certificate store (`Cert:\CurrentUser\My`). Only the public DER certificate (`NVUU-SB.cer`) is copied to the FAT32 boot media.
- **Independent cryptographic verification**: After `Set-AuthenticodeSignature -HashAlgorithm SHA256`, `Test-EfiAuthenticodeSignature` independently computes the canonical PE32/PE32+ Authenticode SHA-256 hash, decodes the embedded `WIN_CERTIFICATE` PKCS#7 structure, runs `SignedCms.CheckSignature($true)`, confirms the embedded signer certificate matches `NVUU-SB.cer` byte-for-byte, and verifies the computed PE digest matches `SpcIndirectDataContent`.

## 2. One-Time BIOS Enrollment (ASUS AMI Z790 / Generic AMI)

> **Before modifying Secure Boot variables**: Confirm BitLocker status (`manage-bde -status C:`). If BitLocker is enabled, suspend protection for 1 reboot (`Suspend-BitLocker -MountPoint C: -RebootCount 1`) and keep your recovery key handy.

1. Run `.\gpu-ul.ps1 build`, `.\gpu-ul.ps1 sign`, and `.\gpu-ul.ps1 deploy` so `<TargetDrive>\NVUU-SB.cer` and `<TargetDrive>\EFI\BOOT\BOOTX64.EFI` are staged and verified.
2. Record the printed `SignerThumbprint` in `config.local.json` under `"certThumbprint"`.
3. Reboot into UEFI BIOS (`Del` / `F2`, then `F7` Advanced Mode on ASUS boards):
   - Go to **`Boot → Secure Boot`**:
     - `OS Type`: **`Windows UEFI mode`**
     - `Secure Boot Mode`: **`Custom`**
   - Go to **`Key Management`**:
     - *(Recommended)* Run **`Save all Secure Boot variables`** to back up factory `PK`, `KEK`, `db`, and `dbx` onto your FAT32 volume.
     - Select **`Authorized Signatures (db) → Append`**.
     - **CRITICAL**: Choose **Append** only — **NEVER Delete, Clear, or Replace** the existing Microsoft keys, or Windows will not boot.
     - When prompted `Load from default?`, select **`No`** (load from file) → browse to your FAT32 volume → select **`NVUU-SB.cer`** → format **`Public Key Certificate`** → confirm **`Yes`** (`Success`).
4. Press `F10` to save and reboot.

## 3. Upgrading Upstream Releases Without Touching BIOS

Because UEFI firmware verifies `BOOTX64.EFI` against the public certificate enrolled in `db` (not a hardcoded file hash), future upgrades require **zero BIOS changes**:

```powershell
.\gpu-ul.ps1 upgrade
```

`upgrade` automatically downloads and SHA-256-verifies the new release, rebuilds assets, re-signs the new `BOOTX64.EFI` with the same enrolled `certThumbprint`, verifies the Authenticode signature cryptographically, and deploys it to your FAT32 target.

## 4. Rollback / Cleanup

- Removing the deployed FAT32 layout (or deleting the `NVUNLOCK` partition) immediately disables execution.
- To also remove the custom certificate from `db` later, use BIOS `Key Management → Restore Factory Keys` (or selectively remove the appended `NVUU-SB` entry from `db`).
