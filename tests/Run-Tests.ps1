#requires -Version 5.1
<#
.SYNOPSIS
  Self-contained PowerShell 5.1 test suite for GPU-UL (Checks 01-08 + optional live CUDA Check 09).
#>
param(
    [switch]$RunLiveCuda
)

$ErrorActionPreference = 'Stop'
$RepoRoot = Split-Path -Parent (Split-Path -Parent $MyInvocation.MyCommand.Path)

. (Join-Path $RepoRoot 'lib\Common.ps1')
. (Join-Path $RepoRoot 'lib\Parsers.ps1')
. (Join-Path $RepoRoot 'lib\ReleaseSync.ps1')
. (Join-Path $RepoRoot 'lib\Signing.ps1')
. (Join-Path $RepoRoot 'lib\Media.ps1')
. (Join-Path $RepoRoot 'lib\CudaVerify.ps1')
. (Join-Path $RepoRoot 'lib\Automation.ps1')
. (Join-Path $RepoRoot 'lib\OneClick.ps1')
. (Join-Path $RepoRoot 'lib\GuiSupport.ps1')

$passed = 0
$failed = 0

function Invoke-TestCase {
    param(
        [string]$Name,
        [scriptblock]$Body
    )
    try {
        & $Body
        Write-Host ("  [PASS] {0}" -f $Name)
        $script:passed++
    } catch {
        Write-Host ("  [FAIL] {0}: {1}" -f $Name, $_.Exception.Message)
        $script:failed++
    }
}

function Assert-True {
    param([bool]$Cond, [string]$Msg)
    if (-not $Cond) { throw "Assertion failed: $Msg" }
}

function Assert-Equal {
    param($Actual, $Expected, [string]$Msg)
    if ($Actual -ne $Expected) {
        throw ("Assertion failed ({0}): expected='{1}' actual='{2}'" -f $Msg, $Expected, $Actual)
    }
}

function New-SyntheticPe32Plus {
    param([string]$OutPath)
    # Minimal valid PE32+ EFI application (DOS header + PE header + Optional Header 0x20B + 1 section .text)
    $fileAlign = 0x200
    $secAlign = 0x1000
    $hdrSize = 0x200
    $secRawSize = 0x200
    $buf = New-Object byte[] ($hdrSize + $secRawSize)

    # DOS header: "MZ" and e_lfanew = 0x80
    $buf[0] = 0x4D; $buf[1] = 0x5A
    [Array]::Copy([BitConverter]::GetBytes([uint32]0x80), 0, $buf, 0x3C, 4)

    # PE signature at 0x80
    $pe = 0x80
    $buf[$pe] = 0x50; $buf[$pe + 1] = 0x45; $buf[$pe + 2] = 0x00; $buf[$pe + 3] = 0x00
    # COFF FileHeader: Machine=AMD64 (0x8664), NumberOfSections=1, SizeOfOptionalHeader=0xF0, Characteristics=0x0022
    [Array]::Copy([BitConverter]::GetBytes([uint16]0x8664), 0, $buf, $pe + 4, 2)
    [Array]::Copy([BitConverter]::GetBytes([uint16]1), 0, $buf, $pe + 6, 2)
    [Array]::Copy([BitConverter]::GetBytes([uint16]0xF0), 0, $buf, $pe + 20, 2)
    [Array]::Copy([BitConverter]::GetBytes([uint16]0x0022), 0, $buf, $pe + 22, 2)

    # Optional Header (PE32+ magic 0x020B) at 0x98
    $opt = $pe + 24
    [Array]::Copy([BitConverter]::GetBytes([uint16]0x020B), 0, $buf, $opt + 0, 2)
    [Array]::Copy([BitConverter]::GetBytes([uint32]$secRawSize), 0, $buf, $opt + 4, 4)  # SizeOfCode
    [Array]::Copy([BitConverter]::GetBytes([uint32]0x1000), 0, $buf, $opt + 16, 4)      # AddressOfEntryPoint
    [Array]::Copy([BitConverter]::GetBytes([uint32]0x1000), 0, $buf, $opt + 20, 4)      # BaseOfCode
    [Array]::Copy([BitConverter]::GetBytes([uint64]0x140000000), 0, $buf, $opt + 24, 8) # ImageBase
    [Array]::Copy([BitConverter]::GetBytes([uint32]$secAlign), 0, $buf, $opt + 32, 4)   # SectionAlignment
    [Array]::Copy([BitConverter]::GetBytes([uint32]$fileAlign), 0, $buf, $opt + 36, 4)  # FileAlignment
    [Array]::Copy([BitConverter]::GetBytes([uint32]0x2000), 0, $buf, $opt + 56, 4)      # SizeOfImage
    [Array]::Copy([BitConverter]::GetBytes([uint32]$hdrSize), 0, $buf, $opt + 60, 4)    # SizeOfHeaders
    [Array]::Copy([BitConverter]::GetBytes([uint16]10), 0, $buf, $opt + 68, 2)          # Subsystem = EFI_APPLICATION (10)
    [Array]::Copy([BitConverter]::GetBytes([uint32]16), 0, $buf, $opt + 108, 4)         # NumberOfRvaAndSizes

    # Section Header (.text) at $opt + 0xF0 = 0x188
    $sec = $opt + 0xF0
    $secName = [Text.Encoding]::ASCII.GetBytes('.text')
    [Array]::Copy($secName, 0, $buf, $sec, $secName.Length)
    [Array]::Copy([BitConverter]::GetBytes([uint32]0x100), 0, $buf, $sec + 8, 4)        # VirtualSize
    [Array]::Copy([BitConverter]::GetBytes([uint32]0x1000), 0, $buf, $sec + 12, 4)      # VirtualAddress
    [Array]::Copy([BitConverter]::GetBytes([uint32]$secRawSize), 0, $buf, $sec + 16, 4) # SizeOfRawData
    [Array]::Copy([BitConverter]::GetBytes([uint32]$hdrSize), 0, $buf, $sec + 20, 4)    # PointerToRawData
    [Array]::Copy([BitConverter]::GetBytes([uint32]0x60000020), 0, $buf, $sec + 36, 4)  # Characteristics

    # Non-zero dummy code bytes in .text
    $buf[$hdrSize + 0] = 0x48
    $buf[$hdrSize + 1] = 0x31
    $buf[$hdrSize + 2] = 0xC0
    $buf[$hdrSize + 3] = 0xC3

    [IO.File]::WriteAllBytes($OutPath, $buf)
}

Write-Host "=== GPU-UL Test Suite (PowerShell $($PSVersionTable.PSVersion)) ==="

# Check 01: Repository hygiene & PS 5.1 AST compatibility gate
Invoke-TestCase 'Check 01 - Repo hygiene, pure LF, zero-secret, PS 5.1 AST' {
    & (Join-Path $RepoRoot 'tests\check-repo-hygiene.ps1') -Root $RepoRoot -AllowLocalConfig | Out-Null
    Assert-Equal $LASTEXITCODE 0 'check-repo-hygiene exit code'
}

# Check 02: ssdiag GPCxTPC parser (1-REC, 2-REC, and post-unlock UNLOCKED)
Invoke-TestCase 'Check 02 - Parse-SsdiagOutput (stock 1-REC, 2-REC, and post-unlock)' {
    $stock1Rec = @"
===== ssdiag inventory v0.9.14 (read-only; no admin, no driver) =====
GPU 1: NVIDIA GeForce RTX 4080
GPU 1 PCI: 10de:2704 SUBSYS 10de165b BDF 01:00.0
GPU 1 VBIOS: 95.03.0e.00.01 (nvapi)
GPU 1 driver: 32.0.16.2147 (621.47), LEGACY mode
PLATFORM: core isolation (HVCI)       = ON
PLATFORM: Secure Boot                 = ON
PLATFORM: SDEV table (ACPI)             = absent
  0x823xxx amp/ada/gb  PLM       0x00823804= 0xffffff8f (closed (stock))
  ad1x 64g-bar1   AD1X_XVE_PLM           0x00088ff4= 0xffffff8f (closed (stock))
  0x008200d8=0xffffff8f  0x008200dc=0xffffff8f
  GR_UNIT_TPC sum=38 (readable 7/7 GPCs)  STATUS_OPT_TPC_GPC active=38/40 (MATCH)
  TPC die: AD103 (PMC_BOOT_0=0x193000a1)
  GPC0  [OFF] [ ON] [ ON] [ ON] [ ON] [ ON]   5 TPC / 10 SM
  GPC1  [REC] [ ON] [ ON] [ ON] [ ON] [ ON]   5 TPC / 10 SM
  GPC2  [ ON] [ ON] [ ON] [ ON] [ ON] [ ON]   6 TPC / 12 SM
  GPC3  [ ON] [ ON] [ ON] [ ON]               4 TPC / 8 SM
  GPC4  [ ON] [ ON] [ ON] [ ON] [ ON] [ ON]   6 TPC / 12 SM
  GPC5  [ ON] [ ON] [ ON] [ ON] [ ON] [ ON]   6 TPC / 12 SM
  GPC6  [ ON] [ ON] [ ON] [ ON] [ ON] [ ON]   6 TPC / 12 SM
  total: 38/40 TPC active = 76/80 SM
VERDICT [ada]: NOT_UNLOCKED
"@
    $p1 = Parse-SsdiagOutput -Text $stock1Rec
    Assert-Equal $p1.DeviceIdSuffix '2704' 'device suffix'
    Assert-Equal $p1.ActiveSms 76 'stock active SMs'
    Assert-Equal $p1.RecoverableTpcs 1 '1 REC cut'
    Assert-Equal $p1.MaxOvrSms 78 'max OVR SMs'
    Assert-Equal $p1.MaxOvrCuda 9984 'max OVR CUDA'
    Assert-Equal $p1.OffCuts.Count 1 '1 OFF cut'
    Assert-Equal $p1.RecommendedGpcArgs.Count 1 '1 recommended GPC'
    Assert-Equal $p1.RecommendedGpcArgs[0].Gpc 1 'GPC1'
    Assert-Equal $p1.RecommendedGpcArgs[0].MaskHex '0x1' 'mask 0x1'
    Assert-True (-not $p1.ReconfigPlmOpen) 'RECONFIG_PLM closed'

    $stock2Rec = $stock1Rec -replace 'GPC0  \[OFF\]', 'GPC0  [REC]'
    $p2 = Parse-SsdiagOutput -Text $stock2Rec
    Assert-Equal $p2.RecoverableTpcs 2 '2 REC cuts'
    Assert-Equal $p2.MaxOvrSms 80 '80 SM full die'
    Assert-Equal $p2.MaxOvrCuda 10240 '10240 CUDA full die'

    $postUnlock = @"
  CANARY_A/B (loader-written)  = 0x0164c0de/0x0165cafe -> intact
  0x823xxx amp/ada/gb  PLM       0x00823804= 0xffffffff (OPEN)
  ad1x 64g-bar1   AD1X_XVE_PLM           0x00088ff4= 0xffffffff (OPEN)
  0x008200d8=0xffffffff  0x008200dc=0xffffff8f
  QUADRO 0x00823808=0x03900888 [request: ...]  READOUT_0 0x00823814=0x00000300 [smooth=QUADRO] (QUADRO)
  GR_UNIT_TPC sum=39 (readable 7/7 GPCs)  STATUS_OPT_TPC_GPC active=39/40 (MATCH)
  GPC0  [OFF] [ ON] [ ON] [ ON] [ ON] [ ON]   5 TPC / 10 SM
  GPC1  [ ON] [ ON] [ ON] [ ON] [ ON] [ ON]   6 TPC / 12 SM
  total: 39/40 TPC active = 78/80 SM
VERDICT [ada]: UNLOCKED (override values live)
"@
    $p3 = Parse-SsdiagOutput -Text $postUnlock
    Assert-True $p3.FeatPlmOpen 'FEAT open'
    Assert-True $p3.XvePlmOpen 'XVE open'
    Assert-True $p3.ReconfigPlmOpen 'RECONFIG open'
    Assert-True $p3.QuadroActive 'Quadro active'
    Assert-True $p3.CanaryIntact 'Canary intact'
    Assert-Equal $p3.ActiveSms 78 'unlocked 78 SMs'
    Assert-Equal $p3.RecoverableTpcs 0 '0 remaining REC'
}

# Check 03: loader.log 5-gate auditor (valid, 30s timeout, stale timestamp, missing gate, STOP)
Invoke-TestCase 'Check 03 - Test-LoaderLog 5-gate audit & negative cases' {
    $now = Get-Date
    $goodLog = @"
[108ms] INFO : loader::logging: nv-uefi-unlocker v2.3.0-rc7
[2918ms] INFO : loader::keywait: CONFIRM: Enter pressed, proceeding
[4436ms] INFO : loader::tx_booter: POST-BOOT: SEC2 MAILBOX0=0x67b00001 WPR2_HI=0x3ff6e00
[4439ms] INFO : loader::tx_booter: POST-BOOT: Ada gates FEAT_PLM=0xffffffff XVE_PLM(0x88ff4)=0xffffffff RECONFIG_PLM(0x8200d8)=0xffffffff
[4442ms] INFO : loader::tx: SELECTOR RESULT: SS0=0x88888888 SS1=0x8
[4443ms] INFO : loader::tx: SELECTOR RESULT: QUADRO 0x823808=0x03900888
[7551ms] INFO : loader::tx_booter: POST-GOP: FEAT_PLM=0xffffffff SS0=0x88888888 SS1=0x8 READOUT_1=0x00000000 CANARY=intact(0x0164c0de/0x0165cafe)
[7585ms] INFO : loader::tx: HANDOFF-OUT: ga/ada:ss0_unlock=true ss1_unlock=true plm_open=true
[8519ms] INFO : loader::chainload: CHAIN-BOUNDARY: StartImage enter
"@
    $rOk = Test-LoaderLog -Text $goodLog -LogTimestamp $now.AddSeconds(-5) -BootTimestamp $now -RequireAdaThreeGates
    Assert-True $rOk.Passed 'good log passes'
    Assert-Equal $rOk.Version 'v2.3.0-rc7' 'version parsed'
    Assert-True $rOk.QuadroActive 'Quadro detected'

    $timeoutLog = "nv-uefi-unlocker v2.3.0-rc7`nCONFIRM: 30s timeout - ABORT to Windows, NOTHING was unlocked this boot"
    $rTo = Test-LoaderLog -Text $timeoutLog -LogTimestamp $now.AddSeconds(-5) -BootTimestamp $now -RequireAdaThreeGates
    Assert-True (-not $rTo.Passed) 'timeout log rejected'
    Assert-True $rTo.TimedOut 'timeout flagged'

    $rStale = Test-LoaderLog -Text $goodLog -LogTimestamp $now.AddHours(-3) -BootTimestamp $now -RequireAdaThreeGates
    Assert-True (-not $rStale.Passed) 'stale timestamp rejected'
    Assert-True (-not $rStale.TimestampOk) 'TimestampOk=False'

    $noReconf = $goodLog -replace 'RECONFIG_PLM\(0x8200d8\)=0xffffffff', 'RECONFIG_PLM(0x8200d8)=0xffffff8f'
    $rNoRc = Test-LoaderLog -Text $noReconf -LogTimestamp $now.AddSeconds(-5) -BootTimestamp $now -RequireAdaThreeGates
    Assert-True (-not $rNoRc.Passed) 'missing RECONFIG_PLM rejected'

    $stopLog = $goodLog + "`nTX: transaction failed: EIO"
    $rStop = Test-LoaderLog -Text $stopLog -LogTimestamp $now.AddSeconds(-5) -BootTimestamp $now -RequireAdaThreeGates
    Assert-True (-not $rStop.Passed) 'transaction failure rejected'
    Assert-True $rStop.Stopped 'Stopped=True'
}

# Check 04: PE32+ Route A Authenticode signing + independent SignedCms verify + tamper rejection
Invoke-TestCase 'Check 04 - PE32+ Route A signing, SignedCms verify, and 1-byte tamper rejection' {
    $tmp = Join-Path ([IO.Path]::GetTempPath()) ("gpu-ul-sign-test-" + [guid]::NewGuid().ToString('N'))
    New-Item -ItemType Directory -Force -Path $tmp | Out-Null
    $testSubj = "GPU-UL-EPHEMERAL-TEST-" + [guid]::NewGuid().ToString('N').Substring(0, 8)
    $createdThumb = ''
    try {
        $efi = Join-Path $tmp 'TEST.EFI'
        New-SyntheticPe32Plus -OutPath $efi

        $signed = Invoke-SignEfiRouteA -EfiPath $efi -CertBackupDir $tmp -Subject $testSubj
        $createdThumb = $signed.SignerThumbprint
        Assert-True ($signed.PeAuthenticodeSha256 -match '^[0-9a-f]{64}$') 'valid PE Authenticode SHA-256'

        $vOk = Test-EfiAuthenticodeSignature -EfiPath $efi -CerPath $signed.CerPath
        Assert-True $vOk.Valid 'independent SignedCms verify passed'

        # Tamper 1 byte inside .text section and assert cryptographic verification FAILS
        $tampered = Join-Path $tmp 'TAMPERED.EFI'
        $b = [IO.File]::ReadAllBytes($efi)
        $b[0x200] = ($b[0x200] -bxor 0xFF)
        [IO.File]::WriteAllBytes($tampered, $b)

        $threw = $false
        try {
            [void](Test-EfiAuthenticodeSignature -EfiPath $tampered -CerPath $signed.CerPath)
        } catch {
            $threw = $true
        }
        Assert-True $threw 'tampered PE MUST fail Test-EfiAuthenticodeSignature'
    } finally {
        if ($createdThumb) {
            Remove-Item -LiteralPath ("Cert:\CurrentUser\My\$createdThumb") -Force -ErrorAction SilentlyContinue
        }
        Remove-Item -LiteralPath $tmp -Recurse -Force -ErrorAction SilentlyContinue
    }
}

# Check 05: ESP guard, private key refusal, retired marker cleanup, and SHA-256 deploy
Invoke-TestCase 'Check 05 - Media ESP hard-refusal, private-key guard, and safe deploy' {
    $tmp = Join-Path ([IO.Path]::GetTempPath()) ("gpu-ul-media-test-" + [guid]::NewGuid().ToString('N'))
    $espDir = Join-Path $tmp 'fake-esp'
    $srcDir = Join-Path $tmp 'src'
    $dstDir = Join-Path $tmp 'dst'
    $bakDir = Join-Path $tmp 'bak'
    New-Item -ItemType Directory -Force -Path (Join-Path $espDir 'EFI\Microsoft\Boot'), (Join-Path $srcDir 'EFI\BOOT'), (Join-Path $dstDir 'EFI\BOOT'), $bakDir | Out-Null
    try {
        # 5a. ESP hard refusal
        [IO.File]::WriteAllBytes((Join-Path $espDir 'EFI\Microsoft\Boot\bootmgfw.efi'), [byte[]]@(1, 2, 3))
        $espRefused = $false
        try {
            Assert-SafeTargetDirectory -TargetPath $espDir -SkipFat32VolumeCheck
        } catch {
            if ($_.Exception.Message -match 'REFUSED') { $espRefused = $true }
        }
        Assert-True $espRefused 'system ESP target MUST be refused'

        # 5b. Private key refusal in staging source
        [IO.File]::WriteAllBytes((Join-Path $srcDir 'EFI\BOOT\BOOTX64.EFI'), [byte[]]@(0x4D, 0x5A, 1, 2))
        [IO.File]::WriteAllBytes((Join-Path $srcDir 'secret.pfx'), [byte[]]@(9, 9, 9))
        $keyRefused = $false
        try {
            [void](Deploy-StagedToTarget -SourceRoot $srcDir -TargetPath $dstDir -BackupDir $bakDir -SkipFat32VolumeCheck)
        } catch {
            if ($_.Exception.Message -match 'private key') { $keyRefused = $true }
        }
        Assert-True $keyRefused 'staging directory with .pfx MUST be refused'
        Remove-Item -LiteralPath (Join-Path $srcDir 'secret.pfx') -Force

        # 5c. Clean deploy (multi-file): backs up old EFI, deletes retired tx-ada-feat-only.txt, preserves PK backup
        [IO.File]::WriteAllBytes((Join-Path $srcDir 'NVUU-SB.cer'), [byte[]]@(0x30, 0x82, 0x01, 0x02))
        [IO.File]::WriteAllBytes((Join-Path $dstDir 'EFI\BOOT\BOOTX64.EFI'), [byte[]]@(7, 7, 7, 7))
        [IO.File]::WriteAllBytes((Join-Path $dstDir 'tx-ada-feat-only.txt'), [byte[]]@())
        [IO.File]::WriteAllBytes((Join-Path $dstDir 'PK'), [byte[]]@(5, 5, 5))
        $copied = Deploy-StagedToTarget -SourceRoot $srcDir -TargetPath $dstDir -BackupDir $bakDir -SkipFat32VolumeCheck
        Assert-True ($copied -is [array]) 'Deploy-StagedToTarget returns array'
        Assert-Equal $copied.Count 2 '2 files copied'
        $flat = @($copied | ForEach-Object { $_ })
        Assert-Equal $flat.Count 2 'flattened count is 2'
        Assert-True ($flat[0].RelativePath -is [string] -and $flat[0].Sha256.Length -eq 64) 'item properties intact (no nested System.Object[])'
        Assert-True (-not (Test-Path -LiteralPath (Join-Path $dstDir 'tx-ada-feat-only.txt'))) 'retired marker deleted'
        Assert-True (Test-Path -LiteralPath (Join-Path $dstDir 'PK')) 'factory PK backup preserved'
        $baks = @(Get-ChildItem -LiteralPath $bakDir -Filter 'BOOTX64.EFI.target-bak-*.efi')
        Assert-Equal $baks.Count 1 'previous BOOTX64.EFI backed up'
    } finally {
        Remove-Item -LiteralPath $tmp -Recurse -Force -ErrorAction SilentlyContinue
    }
}

# Check 06: Per-boot anti-retry lock
Invoke-TestCase 'Check 06 - Per-boot anti-retry lock prevents duplicate OVR attempts' {
    $tmp = Join-Path ([IO.Path]::GetTempPath()) ("gpu-ul-lock-test-" + [guid]::NewGuid().ToString('N'))
    New-Item -ItemType Directory -Force -Path $tmp | Out-Null
    try {
        $bid = '20261231120000'
        Assert-True (-not (Test-BootLockPresent -LogDir $tmp -BootId $bid)) 'lock initially absent'
        $lp = New-BootLock -LogDir $tmp -BootId $bid -DeviceId '2704' -Status 'PASS'
        Assert-True (Test-BootLockPresent -LogDir $tmp -BootId $bid) 'lock present after write'
        $parsed = (Get-Content -LiteralPath $lp -Raw -Encoding UTF8) | ConvertFrom-Json
        Assert-Equal $parsed.bootId $bid 'bootId persisted'
        Assert-Equal $parsed.status 'PASS' 'status persisted'
    } finally {
        Remove-Item -LiteralPath $tmp -Recurse -Force -ErrorAction SilentlyContinue
    }
}

# Check 07: bcdedit firmware parser & BootNext selector
Invoke-TestCase 'Check 07 - Parse-BcdeditFirmware & Select-BootNextFirmwareEntry' {
    $sample = @"
Firmware Boot Manager
---------------------
identifier              {fwbootmgr}
displayorder            {bootmgr}
                        {11111111-1111-1111-1111-111111111111}
timeout                 1

Windows Boot Manager
--------------------
identifier              {bootmgr}
device                  partition=\Device\HarddiskVolume4
path                    \EFI\Microsoft\Boot\bootmgfw.efi
description             Windows Boot Manager

Firmware Application (101fffff)
-------------------------------
identifier              {11111111-1111-1111-1111-111111111111}
device                  partition=Z:
path                    \EFI\BOOT\BOOTX64.EFI
description             UEFI OS (NVME-DISK-01)

Firmware Application (101fffff)
-------------------------------
identifier              {22222222-2222-2222-2222-222222222222}
device                  partition=\Device\HarddiskVolume9
path                    \EFI\BOOT\BOOTX64.EFI
description             UEFI: Generic USB
"@
    $entries = Parse-BcdeditFirmware -Text $sample
    Assert-Equal $entries.Count 4 'parsed 4 firmware entries'

    $sel = Select-BootNextFirmwareEntry -Entries $entries -TargetDrive 'Z:' -MatchHint 'NVME-DISK'
    Assert-Equal $sel.Status 'Matched' 'uniquely matched Z:'
    Assert-Equal $sel.Selected.Identifier '{11111111-1111-1111-1111-111111111111}' 'selected Z: GUID'

    $amb = Select-BootNextFirmwareEntry -Entries $entries -TargetDrive '' -MatchHint ''
    Assert-Equal $amb.Status 'Ambiguous' 'ambiguous when two BOOTX64 entries tie'
}

# Check 08: Config loader precedence
Invoke-TestCase 'Check 08 - Get-GpuUlConfig precedence (defaults < file < env < override)' {
    $tmp = Join-Path ([IO.Path]::GetTempPath()) ("gpu-ul-cfg-test-" + [guid]::NewGuid().ToString('N'))
    New-Item -ItemType Directory -Force -Path $tmp | Out-Null
    $oldEnv = $env:GPU_UL_WORK_ROOT
    try {
        $cfgFile = Join-Path $tmp 'cfg.json'
        Write-Utf8NoBom -Path $cfgFile -Content '{"workRoot":"D:\\from-file","targetDrive":"Z:","autoRunSeconds":5}'
        $env:GPU_UL_WORK_ROOT = 'E:\from-env'
        $c1 = Get-GpuUlConfig -RepoRoot $RepoRoot -ConfigPath $cfgFile
        Assert-Equal $c1.workRoot 'E:\from-env' 'env overrides file'
        Assert-Equal $c1.targetDrive 'Z:' 'file targetDrive loaded'
        Assert-Equal $c1.autoRunSeconds 5 'file autoRunSeconds loaded'

        $c2 = Get-GpuUlConfig -RepoRoot $RepoRoot -ConfigPath $cfgFile -WorkRootOverride 'F:\from-cli'
        Assert-Equal $c2.workRoot 'F:\from-cli' 'CLI override wins'
    } finally {
        $env:GPU_UL_WORK_ROOT = $oldEnv
        Remove-Item -LiteralPath $tmp -Recurse -Force -ErrorAction SilentlyContinue
    }
}

# Check 10: One-Click state machine, config writer, and desktop shortcuts (.lnk + RunAs flag)
Invoke-TestCase 'Check 10 - OneClick state machine, AutoRun config, and Desktop shortcuts' {
    $s1 = [pscustomobject]@{ ConfigPresent = $false; TargetDrive = ''; ActiveRelease = ''; TargetEfiExists = $false; LoaderLogPassed = $false; ExpectedUnlockedSMs = 0; LiveCudaSMs = 0; LiveCudaCores = 0 }
    $p1 = Resolve-OneClickPlan -Snapshot $s1
    Assert-Equal $p1.Stage 'InitConfig' 'missing config -> InitConfig'
    Assert-True ($p1.ButtonEn -like 'Smart One-Click (*)') 'InitConfig EN prefix'

    $s2 = [pscustomobject]@{ ConfigPresent = $true; TargetDrive = 'Z:'; ActiveRelease = 'v2.3.0-rc7'; TargetEfiExists = $false; LoaderLogPassed = $false; ExpectedUnlockedSMs = 78; LiveCudaSMs = 76; LiveCudaCores = 9728 }
    $p2 = Resolve-OneClickPlan -Snapshot $s2
    Assert-Equal $p2.Stage 'SyncAndDeploy' 'missing EFI -> SyncAndDeploy'
    Assert-True ($p2.ButtonEn -like 'Smart One-Click (*)') 'SyncAndDeploy EN prefix'

    $s3 = [pscustomobject]@{ ConfigPresent = $true; TargetDrive = 'Z:'; ActiveRelease = 'v2.3.0-rc7'; TargetEfiExists = $true; LoaderLogPassed = $false; ExpectedUnlockedSMs = 78; LiveCudaSMs = 76; LiveCudaCores = 9728 }
    $p3 = Resolve-OneClickPlan -Snapshot $s3
    Assert-Equal $p3.Stage 'RebootToUnlock' 'normal boot -> RebootToUnlock'
    Assert-True ($p3.ButtonEn -like 'Smart One-Click (*)') 'RebootToUnlock EN prefix'

    $s4 = [pscustomobject]@{ ConfigPresent = $true; TargetDrive = 'Z:'; ActiveRelease = 'v2.3.0-rc7'; TargetEfiExists = $true; LoaderLogPassed = $true; ExpectedUnlockedSMs = 78; LiveCudaSMs = 76; LiveCudaCores = 9728 }
    $p4 = Resolve-OneClickPlan -Snapshot $s4
    Assert-Equal $p4.Stage 'UnlockNow' 'UEFI unlocked + stock SMs -> UnlockNow'
    Assert-True ($p4.ButtonEn -like 'Smart One-Click (*)') 'UnlockNow EN prefix'

    $s5 = [pscustomobject]@{ ConfigPresent = $true; TargetDrive = 'Z:'; ActiveRelease = 'v2.3.0-rc7'; TargetEfiExists = $true; LoaderLogPassed = $true; ExpectedUnlockedSMs = 78; LiveCudaSMs = 78; LiveCudaCores = 9984 }
    $p5 = Resolve-OneClickPlan -Snapshot $s5
    Assert-Equal $p5.Stage 'AlreadyUnlocked' 'UEFI unlocked + expanded SMs -> AlreadyUnlocked'
    Assert-True ($p5.ButtonEn -like 'Smart One-Click (*)') 'AlreadyUnlocked EN prefix'
    foreach ($pl in @($p1, $p2, $p3, $p4, $p5)) {
        Assert-True ($pl.ButtonZh -match '\(.*\)$' -and $pl.ButtonZh.Length -ge 8) 'ZH Smart One-Click prefix + action'
    }

    $tmp = Join-Path ([IO.Path]::GetTempPath()) ("gpu-ul-oneclick-test-" + [guid]::NewGuid().ToString('N'))
    New-Item -ItemType Directory -Force -Path $tmp | Out-Null
    try {
        # Config writer + AutoRunSeconds update
        $cfgFile = Join-Path $tmp 'local.json'
        $obj = New-GpuUlConfigObject -WorkRoot 'E:\work' -TargetDrive 'Z:' -AutoRunSeconds 0
        [void](Save-GpuUlLocalConfig -Path $cfgFile -ConfigObject $obj)
        [void](Set-GpuUlAutoRunConfig -ConfigPath $cfgFile -AutoRunSeconds 3)
        $reloaded = (Get-Content -LiteralPath $cfgFile -Raw -Encoding UTF8) | ConvertFrom-Json
        Assert-Equal $reloaded.autoRunSeconds 3 'autoRunSeconds updated to 3'

        # Desktop shortcuts creation, SLDF_RUNAS_USER byte check, and removal
        $made = Install-GpuUlDesktopShortcuts -RepoRoot $RepoRoot -OutDir $tmp
        Assert-True ($made -is [array]) 'Install-GpuUlDesktopShortcuts returns array'
        Assert-Equal $made.Count 2 '2 shortcuts created'

        $consoleBytes = [IO.File]::ReadAllBytes($made[0].Path)
        $rebootBytes = [IO.File]::ReadAllBytes($made[1].Path)
        Assert-True (($consoleBytes[0x15] -band 0x20) -eq 0) 'Console shortcut must NOT force RunAs'
        Assert-True (($rebootBytes[0x15] -band 0x20) -eq 0x20) 'Reboot Unlock shortcut MUST set RunAs flag (0x20)'

        $removed = Remove-GpuUlDesktopShortcuts -OutDir $tmp
        Assert-Equal $removed.Count 2 '2 shortcuts removed cleanly'
        Assert-True (-not (Test-Path -LiteralPath $made[0].Path)) 'Console shortcut deleted'
        Assert-True (-not (Test-Path -LiteralPath $made[1].Path)) 'Reboot shortcut deleted'
    } finally {
        Remove-Item -LiteralPath $tmp -Recurse -Force -ErrorAction SilentlyContinue
    }
}

# Check 11: WinForms GUI headless smoke test + native C# AsyncProcessRunner >10KB pipe streaming (anti-deadlock)
Invoke-TestCase 'Check 11 - WinForms GUI smoke test & C# AsyncProcessRunner non-deadlocking stream' {
    $psExe = (Get-Process -Id $PID).Path
    $guiOut = (& $psExe -NoProfile -ExecutionPolicy Bypass -File (Join-Path $RepoRoot 'gpu-ul-gui.ps1') -SmokeTest 2>&1) | Out-String
    Assert-Equal $LASTEXITCODE 0 ("gpu-ul-gui.ps1 -SmokeTest exit code: $guiOut")
    Assert-True ($guiOut -match '\[PASS\] GPU-UL WinForms GUI smoke test passed') 'GUI smoke pass banner'

    # Regression test for PS 5.1 DataReceivedEventHandler Runspace deadlock:
    # Stream 200 lines (~12 KB > 4 KB Windows pipe buffer) and verify 100% drained with zero hang.
    $runner = New-GpuUlAsyncProcessRunner
    try {
        $payload = '-NoProfile -Command "1..200 | ForEach-Object { Write-Host (''LINE-'' + $_ + ''-'' + (''x'' * 50)) }"'
        $runner.Start('powershell.exe', $payload, $RepoRoot)
        $done = $runner.WaitForExitDrain(10000)
        Assert-True $done 'AsyncProcessRunner drained >10KB stdout without deadlocking'
        Assert-Equal $runner.ExitCode 0 'child process exit code 0'
        Assert-Equal $runner.Lines.Count 200 'all 200 stdout lines captured on PS 5.1 & PS 7'
    } finally {
        $runner.Dispose()
    }
}

# Check 12: Share-safe SHA-256 (concurrent FileShare.ReadWrite handle) + Cancel() process-tree termination
Invoke-TestCase 'Check 12 - Share-safe SHA-256 under concurrent handle & Cancel() tree kill' {
    $tmp = Join-Path ([IO.Path]::GetTempPath()) ("gpu-ul-lockhash-test-" + [guid]::NewGuid().ToString('N'))
    New-Item -ItemType Directory -Force -Path $tmp | Out-Null
    $fsHold = $null
    $runner = $null
    try {
        # 12a. Open file with ReadWrite share (simulating Defender/AV scan) and verify Get-FileSha256Lower succeeds
        $f = Join-Path $tmp 'sample.bin'
        [IO.File]::WriteAllBytes($f, [byte[]]@(0x47, 0x50, 0x55, 0x55, 0x4C))
        $expected = (Get-FileHash -LiteralPath $f -Algorithm SHA256).Hash.ToLowerInvariant()
        $fsHold = New-Object System.IO.FileStream($f, [System.IO.FileMode]::Open, [System.IO.FileAccess]::ReadWrite, [System.IO.FileShare]::ReadWrite)
        $actual = Get-FileSha256Lower -Path $f
        Assert-Equal $actual $expected 'Get-FileSha256Lower succeeds while another handle holds FileShare.ReadWrite'
        $fsHold.Dispose()
        $fsHold = $null

        # 12b. Exclusive lock (FileShare.None) MUST fail cleanly with actionable message after retries
        $fsHold = New-Object System.IO.FileStream($f, [System.IO.FileMode]::Open, [System.IO.FileAccess]::ReadWrite, [System.IO.FileShare]::None)
        $caughtLock = $false
        try {
            [void](Get-FileSha256Lower -Path $f -MaxRetries 2)
        } catch {
            if ($_.Exception.Message -match 'locked by another process') { $caughtLock = $true }
        }
        Assert-True $caughtLock 'exclusive file lock reports actionable error after retries'
        $fsHold.Dispose()
        $fsHold = $null

        # 12c. Cancel() terminates sleeping child cleanly
        $runner = New-GpuUlAsyncProcessRunner
        $runner.Start('powershell.exe', '-NoProfile -Command "Start-Sleep -Seconds 30"', $RepoRoot)
        Start-Sleep -Milliseconds 300
        Assert-True (-not $runner.HasExited) 'child process initially alive'
        $runner.Cancel()
        $exited = $runner.WaitForExitDrain(4000)
        Assert-True ($exited -and $runner.HasExited) 'Cancel() terminated process tree'
    } finally {
        if ($null -ne $fsHold) { $fsHold.Dispose() }
        if ($null -ne $runner) { $runner.Dispose() }
        Remove-Item -LiteralPath $tmp -Recurse -Force -ErrorAction SilentlyContinue
    }
}

# Check 13: WinINET proxy resolution, credential redaction, and atomic HttpDownloader via loopback
Invoke-TestCase 'Check 13 - Proxy resolution/redaction & atomic HttpDownloader loopback test' {
    $masked = Get-SafeProxyDisplay -ProxyUrl 'http://alice:secret123@127.0.0.1:7897'
    Assert-Equal $masked 'http://***@127.0.0.1:7897' 'proxy credentials redacted'
    $explicit = Resolve-EffectiveProxyUri -ExplicitProxy 'http://127.0.0.1:7890'
    Assert-Equal $explicit 'http://127.0.0.1:7890' 'explicit proxy takes precedence'

    # Zero-privilege local loopback TCP HTTP/1.1 server (works without admin on PS 5.1, PS 7, and CI)
    $tmp = Join-Path ([IO.Path]::GetTempPath()) ("gpu-ul-dl-test-" + [guid]::NewGuid().ToString('N'))
    New-Item -ItemType Directory -Force -Path $tmp | Out-Null
    $tcp = New-Object System.Net.Sockets.TcpListener([System.Net.IPAddress]::Loopback, 0)
    $tcp.Start()
    $port = ([System.Net.IPEndPoint]$tcp.LocalEndpoint).Port

    $payloadBytes = New-Object byte[] 131072
    for ($i = 0; $i -lt $payloadBytes.Length; $i++) { $payloadBytes[$i] = [byte]($i % 251) }
    $sha = [Security.Cryptography.SHA256]::Create()
    $expHash = ([BitConverter]::ToString($sha.ComputeHash($payloadBytes)) -replace '-', '').ToLowerInvariant()
    $sha.Dispose()

    $rs = [runspacefactory]::CreateRunspace()
    $rs.Open()
    $psJob = [powershell]::Create()
    $psJob.Runspace = $rs
    [void]$psJob.AddScript({
        param($server, $body)
        try {
            $client = $server.AcceptTcpClient()
            try {
                $stream = $client.GetStream()
                $stream.ReadTimeout = 3000
                $rbuf = New-Object byte[] 2048
                [void]$stream.Read($rbuf, 0, $rbuf.Length)
                $hdr = [Text.Encoding]::ASCII.GetBytes("HTTP/1.1 200 OK`r`nContent-Length: $($body.Length)`r`nConnection: close`r`n`r`n")
                $stream.Write($hdr, 0, $hdr.Length)
                $stream.Write($body, 0, $body.Length)
                $stream.Flush()
            } finally {
                $client.Close()
            }
        } catch {}
    }).AddArgument($tcp).AddArgument($payloadBytes)
    $handle = $psJob.BeginInvoke()

    try {
        $dst = Join-Path $tmp 'blob.bin'
        Invoke-CurlDownload -Url "http://127.0.0.1:$port/blob.bin" -Destination $dst -MaxAttempts 1
        Assert-Equal (Get-Item -LiteralPath $dst).Length 131072 'downloaded 128 KB loopback payload'
        $gotSha = Get-FileSha256Lower -Path $dst
        Assert-Equal $gotSha $expHash 'downloaded loopback SHA-256 matches'
        $leftoverParts = @(Get-ChildItem -LiteralPath $tmp -Filter '*.part.*')
        Assert-Equal $leftoverParts.Count 0 'zero leftover .part files'
    } finally {
        try { $tcp.Stop() } catch {}
        try { $psJob.EndInvoke($handle) | Out-Null } catch {}
        $psJob.Dispose()
        $rs.Close()
        $rs.Dispose()
        Remove-Item -LiteralPath $tmp -Recurse -Force -ErrorAction SilentlyContinue
    }
}

# Check 14: Localized Chinese bcdedit parsing, Turing TU104 [OFF] potential, and tx.ini tpc_unlock preservation
Invoke-TestCase 'Check 14 - Localized bcdedit parser, Turing 64-core/SM potential, and tx.ini preservation' {
    # 14a. Localized bcdedit output (e.g., zh-CN non-English identifier label)
    $locKey = [char]0x6807 + [char]0x8BC6 + [char]0x7B26
    $cnBcd = @"
Firmware Boot Manager
---------------------
$locKey                  {fwbootmgr}
displayorder            {bootmgr}
                        {bf5a6b01-020e-11f2-b6ac-806e6f6e6963}
                        {12345678-1111-2222-3333-444444444444}
timeout                 1

Firmware Application (101fffff)
-------------------------------
$locKey                  {bf5a6b01-020e-11f2-b6ac-806e6f6e6963}
device                  partition=\Device\HarddiskVolume7
path                    \EFI\MICROSOFT\BOOT\BOOTMGFW.EFI
description             Windows Boot Manager

Firmware Application (101fffff)
-------------------------------
$locKey                  {12345678-1111-2222-3333-444444444444}
device                  partition=Z:
path                    \EFI\BOOT\BOOTX64.EFI
description             GPU-UL NVUNLOCK
"@
    $cnEntries = Parse-BcdeditFirmware -Text $cnBcd
    Assert-Equal $cnEntries.Count 3 'parsed all 3 localized bcdedit entries'
    $cnSel = Select-BootNextFirmwareEntry -Entries $cnEntries -TargetDrive 'Z:' -MatchHint 'NVUNLOCK'
    Assert-Equal $cnSel.Status 'Matched' 'matched Z: under zh-CN bcdedit'
    Assert-Equal $cnSel.Selected.Identifier '{12345678-1111-2222-3333-444444444444}' 'selected GPU-UL NVUNLOCK GUID'
    $tpl = Select-FirmwareCopyTemplate -Entries $cnEntries
    Assert-Equal $tpl.Identifier '{bf5a6b01-020e-11f2-b6ac-806e6f6e6963}' 'picked clean 101fffff copy template'

    # 14b. Turing TU104 1-[OFF] scan potential (64 CUDA/SM: 46 -> 48 SM / 3072 CUDA)
    $tu104 = @"
  TPC die: TU104 (PMC_BOOT_0=0x164000a1)
  GPC0  [OFF] [ ON] [ ON] [ ON]   3 TPC / 6 SM
  GPC1  [ ON] [ ON] [ ON] [ ON]   4 TPC / 8 SM
  total: 23/24 TPC active = 46/48 SM
"@
    $pt = Parse-SsdiagOutput -Text $tu104
    Assert-Equal $pt.CoresPerSm 64 'Turing uses 64 CUDA cores per SM'
    Assert-Equal $pt.TuringOffTpcs 1 'Turing 1 healthy [OFF]'
    Assert-Equal $pt.MaxUnlockSms 48 'TU104 unlocks to 48 SM'
    Assert-Equal $pt.MaxUnlockCuda 3072 'TU104 unlocks to 3072 CUDA'

    # 14c. Deploy-StagedToTarget preserves existing tpc_unlock = all-off when updating tx.ini with AutoRun
    $tmp = Join-Path ([IO.Path]::GetTempPath()) ("gpu-ul-txini-test-" + [guid]::NewGuid().ToString('N'))
    $src = Join-Path $tmp 'src'
    $dst = Join-Path $tmp 'dst'
    $bak = Join-Path $tmp 'bak'
    New-Item -ItemType Directory -Force -Path $src, $dst, $bak | Out-Null
    try {
        Write-Utf8NoBom -Path (Join-Path $dst 'tx.ini') -Content "tpc_unlock = all-off`n"
        Write-Utf8NoBom -Path (Join-Path $src 'tx.ini') -Content "i_know_what_i_am_doing = 3`n"
        [void](Deploy-StagedToTarget -SourceRoot $src -TargetPath $dst -BackupDir $bak -SkipFat32VolumeCheck)
        $merged = Get-Content -LiteralPath (Join-Path $dst 'tx.ini') -Raw -Encoding UTF8
        Assert-True ($merged -match 'i_know_what_i_am_doing = 3') 'new AutoRun written to tx.ini'
        Assert-True ($merged -match 'tpc_unlock = all-off') 'existing tpc_unlock preserved in tx.ini'
    } finally {
        Remove-Item -LiteralPath $tmp -Recurse -Force -ErrorAction SilentlyContinue
    }
}

# Check 15: Turing (TU10x/TU11x) FEAT_PLM (0x409650), Quadro (0x409660), loader.log audit, and OneClick awareness
Invoke-TestCase 'Check 15 - Turing FEAT_PLM (0x409650), loader.log tu10x audit, and OneClick Turing state' {
    # 15a. Test-NvidiaTuringGpu discrimination
    Assert-True (Test-NvidiaTuringGpu -DeviceId '1e82') '1e82 (RTX 2080) is Turing'
    Assert-True (Test-NvidiaTuringGpu -DeviceId '2184') '2184 (GTX 1660) is Turing'
    Assert-True (Test-NvidiaTuringGpu -ComputeMajor 7 -ComputeMinor 5) 'sm_75 is Turing'
    Assert-True (Test-NvidiaTuringGpu -DieName 'TU104') 'TU104 is Turing'
    Assert-True (-not (Test-NvidiaTuringGpu -DeviceId '2704' -DieName 'AD103' -GpuName 'NVIDIA GeForce RTX 4080' -ComputeMajor 8 -ComputeMinor 9)) 'RTX 4080 is NOT Turing'
    Assert-True (-not (Test-NvidiaTuringGpu -DeviceId '2520' -DieName 'GA106' -GpuName 'NVIDIA GeForce RTX 3060 Laptop GPU' -ComputeMajor 8 -ComputeMinor 6)) 'RTX 3060 Laptop is NOT Turing'

    # 15b. Turing ssdiag unlocked output (0x00409650 OPEN, 0x00823804 badf5040, Quadro 0x00409660=0x000003c0)
    $turingScan = @"
===== ssdiag inventory v0.9.14 (read-only; no admin, no driver) =====
GPU 1: NVIDIA GeForce RTX 2080
GPU 1 PCI: 10de:1e82 SUBSYS 37c11458 BDF 01:00.0
GPU 1 family: tu10x (Turing) - IN-SCOPE (unlock transaction family)
CANARY_A/B (loader-written)  = 0x0164c0de/0x0165cafe -> intact
  turing 0x4096xx      PLM       0x00409650= 0xffffffff (OPEN)
  0x823xxx amp/ada/gb  PLM       0x00823804= 0xbadf5040 (closed (non-standard))
  QUADRO 0x00409654=0x03900888 [request: smooth=QUADRO(ovr=ON)]  READOUT_0 0x00409660=0x000003c0 [smooth=QUADRO] (QUADRO)
  GR_UNIT_TPC sum=24 (readable 6/6 GPCs)  STATUS_OPT_TPC_GPC active=24/24 (MATCH)
  TPC die: TU104 (PMC_BOOT_0=0x164000a1)
  total: 24/24 TPC active = 48/48 SM
VERDICT [turing]: UNLOCKED (override values live)
"@
    $tp = Parse-SsdiagOutput -Text $turingScan
    Assert-True $tp.IsTuring 'Turing scan detected'
    Assert-True $tp.FeatPlmOpen 'Turing FEAT_PLM (0x00409650) open'
    Assert-Equal $tp.FeatPlmAddress '0x00409650' 'Turing FEAT_PLM address'
    Assert-True $tp.QuadroActive 'Turing QUADRO readout (0x00409660) detected'
    Assert-True $tp.CanaryIntact 'Turing Canary intact'
    Assert-Equal $tp.ActiveSms 48 'TU104 48 SMs unlocked'
    Assert-Equal $tp.MaxUnlockCuda 3072 'TU104 3072 CUDA'

    # 15c. Turing loader.log audit (passes without Ada MAILBOX0/XVE_PLM/RECONFIG_PLM; fails on missing tu10x:unlock=true or timeout)
    $now = Get-Date
    $turingLog = @"
[108ms] INFO : loader::logging: nv-uefi-unlocker v2.3.0-rc7
[2400ms] INFO : loader::keywait: CONFIRM: Enter pressed, proceeding
[3100ms] INFO : loader::tx_booter: POST-BOOT: FEAT_PLM=0xffffffff SS0=0x88888888 SS1=0x8 (Turing 0x4096xx block)
[3101ms] INFO : loader::tx_booter: POST-BOOT: SEC2 MAILBOX0=0x00000000 WPR2_HI=0x0
[3110ms] INFO : loader::tx: SELECTOR RESULT: SS0=0x88888888 SS1=0x8
[3112ms] INFO : loader::tx: SELECTOR RESULT: QUADRO 0x409654=0x03900888 (was 0x00100080) READOUT_0 0x409660=0x000002f3->0x000003c0
[3120ms] INFO : loader::tx: TX-tu10x: FLR skipped (Turing FEAT PLM does not survive FLR)
[5200ms] INFO : loader::tx_booter: POST-GOP: FEAT_PLM=0xffffffff SS0=0x88888888 SS1=0x8 READOUT_1=0x00000000 WPR2_LO=0x1ffffe00 WPR2_HI=0x0 CANARY=intact(0x0164c0de/0x0165cafe)
[5250ms] INFO : loader::tx: HANDOFF-OUT: ss0=0xbadf5040 ss1=0xbadf5040 readout1=0xbadf5040 feat_plm=0xbadf5040 | tu10x: plm=0xffffffff ss0=0x88888888 ss1=0x00000008 readout=0x00000000 | tu10x:unlock=true ga/ada:ss0_unlock=false ss1_unlock=false plm_open=false
[5900ms] INFO : loader::chainload: CHAIN-BOUNDARY: StartImage enter
"@
    $tOk = Test-LoaderLog -Text $turingLog -LogTimestamp $now.AddSeconds(-5) -BootTimestamp $now -RequireAdaThreeGates
    Assert-True $tOk.Passed ('Turing loader.log passes even with -RequireAdaThreeGates: ' + ($tOk.FailureReasons -join '; '))
    Assert-True $tOk.IsTuring 'Turing log family detected'
    Assert-Equal $tOk.Family 'turing' 'Family=turing'
    Assert-True $tOk.QuadroActive 'Turing loader.log Quadro detected'

    $tFail = $turingLog -replace 'tu10x:unlock=true', 'tu10x:unlock=false'
    $tBad = Test-LoaderLog -Text $tFail -LogTimestamp $now.AddSeconds(-5) -BootTimestamp $now -RequireAdaThreeGates
    Assert-True (-not $tBad.Passed) 'Turing log with tu10x:unlock=false MUST fail'

    # 15d. Turing OneClick state machine skips UnlockNow (Ada OVR) straight to AlreadyUnlocked
    $sTuUnlocked = [pscustomobject]@{
        ConfigPresent = $true; TargetDrive = 'Z:'; ActiveRelease = 'v2.3.0-rc7'; TargetEfiExists = $true
        LoaderLogPassed = $true; ExpectedUnlockedSMs = 0; IsTuringGpu = $true; LiveCudaSMs = 48; LiveCudaCores = 3072
    }
    $pTu = Resolve-OneClickPlan -Snapshot $sTuUnlocked
    Assert-Equal $pTu.Stage 'AlreadyUnlocked' 'Turing UEFI unlocked skips Ada UnlockNow -> AlreadyUnlocked'
    Assert-True ($pTu.TitleEn -match '48 SMs / 3072 CUDA') 'Turing AlreadyUnlocked title shows 48 SMs / 3072 CUDA'
}

# Check 16: Visual console helpers - GPC matrix, nvidia-smi telemetry, topology discovery, log levels, steps, theme, tail, poller
Invoke-TestCase 'Check 16 - GUI helpers: GPC matrix, telemetry, topology, log levels, steps, theme, log tail, SmiPoller' {
    # 16a. GPC x TPC matrix parsing (last occurrence wins, uneven GPC widths preserved)
    $scan = @"
  TPC die: AD103 (PMC_BOOT_0=0x193000a1)
  GPC0  [OFF] [ ON] [ ON] [ ON] [ ON] [ ON]   5 TPC / 10 SM
  GPC1  [REC] [ ON] [ ON] [ ON] [ ON] [ ON]   5 TPC / 10 SM
  GPC2  [ ON] [ ON] [ ON] [ ON] [ ON] [ ON]   6 TPC / 12 SM
  GPC3  [ ON] [ ON] [ ON] [ ON]               4 TPC / 8 SM
  GPC4  [ ON] [ ON] [ ON] [ ON] [ ON] [DEF]   5 TPC / 10 SM
  GPC5  [ ON] [ ON] [ ON] [ ON] [ ON] [ ON]   6 TPC / 12 SM
  GPC6  [ ON] [ ON] [ ON] [ ON] [ ON] [ ON]   6 TPC / 12 SM
  total: 37/40 TPC active = 74/80 SM
"@
    $pm = Parse-SsdiagOutput -Text $scan
    Assert-Equal @($pm.GpcMatrix).Count 7 '7 GPC rows parsed'
    Assert-Equal @($pm.GpcMatrix[3].Tags).Count 4 'GPC3 has 4 TPC cells'
    Assert-Equal $pm.GpcMatrix[1].Tags[0] 'REC' 'GPC1.TPC0 = REC'
    Assert-Equal $pm.GpcMatrix[0].Tags[0] 'OFF' 'GPC0.TPC0 = OFF'
    Assert-Equal $pm.GpcMatrix[4].Tags[5] 'DEF' 'GPC4.TPC5 = DEF'
    Assert-Equal $pm.GpcMatrix[2].Tags[0] 'ON' 'ON tag trimmed'

    # 16b. nvidia-smi telemetry (multi-GPU preference, N/A handling)
    $smi = "0x1E8210DE, NVIDIA GeForce RTX 2080, 40, 35.10, 225.00, 300, 405, 512, 8192, 2, [N/A]`n0x270410DE, NVIDIA GeForce RTX 4080, 48, 118.40, 320.00, 2730, 11201, 2240, 16376, 37, 30"
    $t1 = ConvertFrom-NvSmiTelemetry -Text $smi -PreferDeviceId '2704'
    Assert-Equal $t1.Name 'NVIDIA GeForce RTX 4080' 'preferred device 2704 selected'
    Assert-Equal $t1.TempC 48 'temp parsed'
    Assert-Equal $t1.PowerLimitW 320 'power limit parsed'
    Assert-Equal $t1.VramTotalMiB 16376 'vram total parsed'
    $t2 = ConvertFrom-NvSmiTelemetry -Text $smi
    Assert-Equal $t2.DeviceId '1e82' 'default = first GPU'
    Assert-True ($null -eq $t2.FanPct) '[N/A] fan -> null'
    Assert-True ($null -eq (ConvertFrom-NvSmiTelemetry -Text 'garbage')) 'garbage -> null'

    # 16c. Log line levels
    Assert-Equal (Get-LogLineLevel -Line '[ERR] boom') 'err' 'ERR line'
    Assert-Equal (Get-LogLineLevel -Line '  VERDICT        : FAIL') 'err' 'FAIL line'
    Assert-Equal (Get-LogLineLevel -Line 'WARNING: Running without Administrator privileges') 'warn' 'WARNING line'
    Assert-Equal (Get-LogLineLevel -Line '  Verdict       : NOT_UNLOCKED') 'warn' 'NOT_UNLOCKED is warn, not pass'
    Assert-Equal (Get-LogLineLevel -Line '  [PASS] Check 01') 'pass' 'PASS line'
    Assert-Equal (Get-LogLineLevel -Line 'Compute Check  : 786,432 threads | errors=0 | 0.81 ms') 'info' 'errors=0 is not an error'
    Assert-Equal (Get-LogLineLevel -Line '> gpu-ul.ps1 upgrade') 'cmd' 'command echo'
    Assert-Equal (Get-LogLineLevel -Line '--- Done (exit=0) ---') 'pass' 'Done exit 0'
    Assert-Equal (Get-LogLineLevel -Line '--- Done (exit=1) ---') 'err' 'Done exit 1'

    # 16d. 5-step mapping and status levels
    Assert-Equal (Get-OneClickStepIndex -Stage 'InitConfig').Current 0 'InitConfig = step 0'
    Assert-Equal (Get-OneClickStepIndex -Stage 'RebootToUnlock').Current 2 'RebootToUnlock = step 2'
    Assert-True (Get-OneClickStepIndex -Stage 'AlreadyUnlocked').AllDone 'AlreadyUnlocked = all done'
    $snap = [pscustomobject]@{
        LiveGpuName = 'NVIDIA GeForce RTX 4080'; ExpectedUnlockedSMs = 78; LiveCudaSMs = 76; ActiveRelease = 'v2.3.0-rc7'; SsdiagName = 'ssdiag.exe'
        TargetDrive = 'Z:'; TargetEfiExists = $false; TargetEfiSigner = ''; LoaderLogPassed = $false; LoaderLogExists = $true
        AutoTaskInstalled = $false; IsTuringGpu = $false
    }
    $lv = Get-GpuUlStatusLevels -Snapshot $snap
    Assert-Equal $lv.Gpu 'warn' '76 < 78 expected SMs -> warn'
    Assert-Equal $lv.Release 'ok' 'release ok'
    Assert-Equal $lv.Media 'err' 'missing EFI -> err'
    Assert-Equal $lv.Audit 'warn' 'stale loader.log -> warn'
    Assert-Equal $lv.Task 'warn' 'Ada without AutoTask -> warn'
    $snap.IsTuringGpu = $true
    Assert-Equal (Get-GpuUlStatusLevels -Snapshot $snap).Task 'ok' 'Turing without AutoTask -> ok'

    # 16e. Theme palettes
    $dark = Get-GpuUlThemePalette -Mode 'dark'
    $light = Get-GpuUlThemePalette -Mode 'light'
    foreach ($k in @('FormBack', 'Card', 'Border', 'Text', 'SubText', 'Accent', 'Ok', 'Warn', 'Err', 'Track', 'LogBack', 'CellOn', 'CellOff', 'CellRec', 'CellDef')) {
        Assert-True ($dark.ContainsKey($k) -and $light.ContainsKey($k)) "palette key $k present"
    }
    Assert-True ($dark.FormBack.ToArgb() -ne $light.FormBack.ToArgb()) 'dark/light backgrounds differ'
    Assert-True ((Get-GpuUlSystemTheme) -in @('dark', 'light')) 'system theme resolves to dark|light'
    Assert-Equal (Get-GpuUlSystemTheme -Override 'dark') 'dark' 'override wins'

    $tmp = Join-Path ([IO.Path]::GetTempPath()) ('gpu-ul-gui-test-' + [guid]::NewGuid().ToString('N'))
    New-Item -ItemType Directory -Force -Path $tmp | Out-Null
    $poller = $null
    try {
        # 16f. Topology discovery picks newest log WITH a matrix; boot-time freshness flag
        $older = Join-Path $tmp 'ovr-post-20270101-090000.txt'
        $newer = Join-Path $tmp 'scan-20270101-100000.txt'
        Write-Utf8NoBom -Path $older -Content $scan
        Write-Utf8NoBom -Path $newer -Content "===== ssdiag inventory v0.9.14 =====`nGPU 1: NVIDIA GeForce RTX 4080`n"
        (Get-Item -LiteralPath $older).LastWriteTime = (Get-Date '2027-01-01 09:00:00')
        (Get-Item -LiteralPath $newer).LastWriteTime = (Get-Date '2027-01-01 10:00:00')
        $topo = Get-GpuUlLatestTopology -LogDir $tmp -BootTime (Get-Date '2027-01-01 08:30:00')
        Assert-Equal $topo.Source 'ovr-post-20270101-090000.txt' 'inventory-only scan skipped, matrix log chosen'
        Assert-True $topo.IsCurrentBoot 'log after boot = current'
        Assert-Equal $topo.ActiveSms 74 'topology SM total'
        $topoStale = Get-GpuUlLatestTopology -LogDir $tmp -BootTime (Get-Date '2027-01-01 09:30:00')
        Assert-True (-not $topoStale.IsCurrentBoot) 'log before boot = stale'

        # 16g. UTF-8 log tail returns only complete lines until -Final
        $tailFile = Join-Path $tmp 'uac.log'
        $enc = New-Object System.Text.UTF8Encoding($false)
        [IO.File]::WriteAllText($tailFile, "line-one`nline-tw", $enc)
        $r1 = Read-GpuUlLogTail -Path $tailFile -Offset 0
        Assert-Equal @($r1.Lines).Count 1 'one complete line'
        Assert-Equal $r1.Lines[0] 'line-one' 'first line content'
        [IO.File]::AppendAllText($tailFile, "o`n" + [char]0x5B8C + [char]0x6210 + "`ntail", $enc)
        $r2 = Read-GpuUlLogTail -Path $tailFile -Offset $r1.Offset
        Assert-Equal @($r2.Lines).Count 2 'two more complete lines'
        Assert-Equal $r2.Lines[0] 'line-two' 'split line rejoined'
        Assert-Equal $r2.Lines[1] ([string][char]0x5B8C + [char]0x6210) 'UTF-8 CJK line intact'
        $r3 = Read-GpuUlLogTail -Path $tailFile -Offset $r2.Offset -Final
        Assert-Equal $r3.Lines[0] 'tail' 'final partial line flushed'

        # 16h. SmiPoller background thread + pause marker (cmd.exe stands in for nvidia-smi)
        $marker = Join-Path $tmp 'ovr-race.inprogress'
        $poller = New-GpuUlSmiPoller -FileName 'cmd.exe' -Arguments '/c echo 0x270410DE, NVIDIA GeForce RTX 4080, 45, 100.0, 320.0, 2730, 11201, 1024, 16376, 5, 30' -IntervalMs 250 -PauseMarkerPath $marker
        $poller.Start()
        $deadline = (Get-Date).AddSeconds(8)
        while ($poller.Sequence -lt 1 -and (Get-Date) -lt $deadline) { Start-Sleep -Milliseconds 100 }
        Assert-True ($poller.Sequence -ge 1) 'poller produced output'
        $tp = ConvertFrom-NvSmiTelemetry -Text $poller.LatestOutput
        Assert-Equal $tp.GpuClockMHz 2730 'poller output parses'
        [IO.File]::WriteAllText($marker, 'race')
        Start-Sleep -Milliseconds 700
        $seqAtPause = $poller.Sequence
        Start-Sleep -Milliseconds 900
        Assert-True $poller.MarkerPaused 'pause marker detected'
        Assert-Equal $poller.Sequence $seqAtPause 'no polling while OVR race marker exists'
    } finally {
        if ($null -ne $poller) { $poller.Stop() }
        Remove-Item -LiteralPath $tmp -Recurse -Force -ErrorAction SilentlyContinue
    }
}

# Check 09 (optional): Live CUDA multi-SM verification
if ($RunLiveCuda) {
    Invoke-TestCase 'Check 09 - Live zero-Python nvcuda.dll multi-SM compute check' {
        $cuda = Invoke-CudaSmVerify
        Assert-True $cuda.Passed 'CUDA multi-SM verify passed'
        Assert-Equal $cuda.DistinctSmids $cuda.SmCount '100% distinct SM coverage'
        Assert-Equal $cuda.ErrorCount 0 'zero compute errors'
        Write-Host ("         Live CUDA: {0} | {1} SMs ({2} cores) | distinct %smid={3} | {4} ms" -f $cuda.DeviceName, $cuda.SmCount, $cuda.CudaCores, $cuda.DistinctSmids, $cuda.ElapsedMs)
    }
}

Write-Host ""
Write-Host ("=== Summary: {0} passed, {1} failed ===" -f $passed, $failed)
if ($failed -gt 0) { exit 1 }
exit 0
