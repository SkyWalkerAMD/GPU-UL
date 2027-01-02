#requires -Version 5.1
<#
.SYNOPSIS
  GPU-UL - Automated Windows orchestration toolkit for physicsdolphin/nv-uefi-unlocker
  (Release sync, Secure Boot Route A signing, FAT32/NVUNLOCK deployment, loader.log gate audit,
   Ada OVR SM unlock, zero-Python CUDA multi-SM verification, Scheduled Task, and one-shot BootNext).

.EXAMPLE
  .\gpu-ul.ps1 oneclick
  .\gpu-ul.ps1 gui
  .\gpu-ul.ps1 shortcut -ShortcutAction install
  .\gpu-ul.ps1 status
  .\gpu-ul.ps1 upgrade
  .\gpu-ul.ps1 audit
  .\gpu-ul.ps1 unlock
  .\gpu-ul.ps1 verify
  .\gpu-ul.ps1 auto-task -TaskAction install
  .\gpu-ul.ps1 reboot-to-unlock -Apply
#>
param(
    [Parameter(Position = 0)]
    [ValidateSet('status', 'sync', 'scan', 'build', 'sign', 'deploy', 'upgrade', 'audit', 'unlock', 'verify', 'auto-task', 'reboot-to-unlock', 'partition-guide', 'oneclick', 'gui', 'shortcut', 'setup', 'help')]
    [string]$Command = 'status',

    [string]$ConfigPath = '',
    [string]$WorkRoot = '',
    [string]$TargetDrive = '',
    [string]$Tag = '',
    [ValidateSet('', 'prerelease', 'stable')]
    [string]$Channel = '',
    [string]$Family = '',
    [string]$DeviceId = '',
    [int[]]$Gpc = @(),
    [int]$ExpectedSMs = 0,
    [string]$CertSubject = '',
    [string]$CertThumbprint = '',
    [int]$AutoRunSeconds = -1,
    [ValidateSet('', 'default', 'aon-all')]
    [string]$Ga102Payload = '',
    [switch]$DisableQuadro,
    [switch]$ForceDownload,
    [switch]$AutoSync,
    [switch]$SkipLoaderAudit,
    [switch]$AutoTask,
    [switch]$FixStartMenu,
    [ValidateSet('status', 'install', 'remove')]
    [string]$TaskAction = 'status',
    [int]$TaskDelaySeconds = -1,
    [string]$BootGuid = '',
    [string]$BootHint = '',
    [switch]$Apply,
    [switch]$RebootNow,
    [int]$RebootDelaySeconds = 5,
    [switch]$RebootUnlock,
    [switch]$RebuildOnly,
    [switch]$ConfirmPrompt,
    [switch]$SkipAutoTaskInstall,
    [ValidateSet('install', 'remove')]
    [string]$ShortcutAction = 'install',
    [string]$ShortcutDir = ''
)

$ErrorActionPreference = 'Stop'
$RepoRoot = Split-Path -Parent $MyInvocation.MyCommand.Path

. (Join-Path $RepoRoot 'lib\Common.ps1')
. (Join-Path $RepoRoot 'lib\Parsers.ps1')
. (Join-Path $RepoRoot 'lib\ReleaseSync.ps1')
. (Join-Path $RepoRoot 'lib\Signing.ps1')
. (Join-Path $RepoRoot 'lib\Media.ps1')
. (Join-Path $RepoRoot 'lib\CudaVerify.ps1')
. (Join-Path $RepoRoot 'lib\Automation.ps1')
. (Join-Path $RepoRoot 'lib\OneClick.ps1')

if ($Command -eq 'help') {
    Get-Help -Full $MyInvocation.MyCommand.Path
    exit 0
}

$cfg = Get-GpuUlConfig -RepoRoot $RepoRoot -ConfigPath $ConfigPath -WorkRootOverride $WorkRoot
$effWorkRoot = $cfg.workRoot
$effDrive = if ($TargetDrive) { $TargetDrive } else { $cfg.targetDrive }
$effTag = if ($Tag) { $Tag } else { $cfg.pinnedTag }
$effChannel = if ($Channel) { $Channel } else { $cfg.releaseChannel }
$effFamily = if ($Family) { $Family } else { $cfg.family }
$effDeviceId = if ($DeviceId) { $DeviceId } else { $cfg.targetDeviceId }
$effGpcs = if ($Gpc -and $Gpc.Count -gt 0) { $Gpc } else { @($cfg.targetGpcs) }
$effExpectedSMs = if ($ExpectedSMs -gt 0) { $ExpectedSMs } else { [int]$cfg.expectedUnlockedSMs }
$effCertSubject = if ($CertSubject) { $CertSubject } else { $cfg.certSubject }
$effCertThumb = if ($CertThumbprint) { $CertThumbprint } else { $cfg.certThumbprint }
$effAutoRun = if ($AutoRunSeconds -ge 0) { $AutoRunSeconds } else { [int]$cfg.autoRunSeconds }
$effGa102Payload = if ($Ga102Payload) { $Ga102Payload } elseif ($cfg.PSObject.Properties.Match('ga102Payload').Count -gt 0 -and $cfg.ga102Payload) { [string]$cfg.ga102Payload } else { 'default' }
$effDisableQuadro = $DisableQuadro.IsPresent -or [bool]$cfg.disableQuadro
$effFixStart = $FixStartMenu.IsPresent -or [bool]$cfg.fixBlankStartMenu
$effBootHint = if ($BootHint) { $BootHint } else { $cfg.bootNextMatchHint }
$effTaskDelay = if ($TaskDelaySeconds -ge 0) { $TaskDelaySeconds } else { [int]$cfg.autoTaskDelaySeconds }

$logDir = Join-Path $effWorkRoot 'logs'
$certDir = Join-Path $effWorkRoot 'certs'
$bakDir = Join-Path $effWorkRoot 'backups'
$usbDir = Join-Path $effWorkRoot 'usbroot'

function Invoke-SyncStep {
    return Sync-UpstreamRelease -WorkRoot $effWorkRoot -Tag $effTag -Channel $effChannel -ForceDownload:$ForceDownload
}

function Invoke-BuildStep {
    param([string]$ResolvedTag = '')
    $useTag = if ($ResolvedTag) { $ResolvedTag } else { $effTag }
    return Build-StagedUsbRoot -WorkRoot $effWorkRoot -Tag $useTag -Family $effFamily -AutoRunSeconds $effAutoRun -DisableQuadro:$effDisableQuadro -Ga102Payload $effGa102Payload
}

function Invoke-SignStep {
    $efi = Join-Path $usbDir 'EFI\BOOT\BOOTX64.EFI'
    $res = Invoke-SignEfiRouteA -EfiPath $efi -CertBackupDir $certDir -Subject $effCertSubject -Thumbprint $effCertThumb -CopyCerToDir $usbDir
    Write-Host "[sign] Signed & verified: $($res.EfiPath)"
    Write-Host "       Signer              : $($res.SignerSubject) ($($res.SignerThumbprint))"
    Write-Host "       File SHA-256        : $($res.EfiSha256)"
    Write-Host "       PE Authenticode SHA : $($res.PeAuthenticodeSha256)"
    return $res
}

function Invoke-DeployStep {
    if (-not $effDrive) {
        throw "No target FAT32 drive configured. Pass -TargetDrive Z: (or set targetDrive in config.local.json)."
    }
    $letter = Normalize-DriveLetter -Drive $effDrive
    $dstRoot = "$letter`:\"
    $copied = @(Deploy-StagedToTarget -SourceRoot $usbDir -TargetPath $dstRoot -BackupDir $bakDir | ForEach-Object { $_ })
    Write-Host "[deploy] Verified $($copied.Count) files on $dstRoot :"
    foreach ($c in $copied) {
        Write-Host ("         OK  {0,-28} {1,10} B  {2}" -f $c.RelativePath, $c.Bytes, $c.Sha256.Substring(0, 16))
    }
    return $copied
}

function Invoke-AuditStep {
    if (-not $effDrive) {
        throw "No target FAT32 drive configured for loader.log audit. Pass -TargetDrive Z:."
    }
    $letter = Normalize-DriveLetter -Drive $effDrive
    $logPath = "$letter`:\loader.log"
    if (-not (Test-Path -LiteralPath $logPath -PathType Leaf)) {
        throw "loader.log not found at $logPath (UEFI loader did not execute or volume not mounted)."
    }
    $item = Get-Item -LiteralPath $logPath
    $bootTime = (Get-CimInstance -ClassName Win32_OperatingSystem).LastBootUpTime
    $text = Get-Content -LiteralPath $logPath -Raw -Encoding UTF8
    $res = Test-LoaderLog -Text $text -LogTimestamp $item.LastWriteTime -BootTimestamp $bootTime -RequireAdaThreeGates

    New-Item -ItemType Directory -Force -Path $logDir | Out-Null
    $arcName = ("loader-{0}.log" -f $item.LastWriteTime.ToString('yyyyMMdd-HHmmss'))
    Copy-Item -LiteralPath $logPath -Destination (Join-Path $logDir $arcName) -Force

    Write-Host "=== UEFI loader.log Gate Audit ==="
    Write-Host "  Log file     : $logPath ($($item.Length) B, $($item.LastWriteTime))"
    Write-Host "  Boot time    : $bootTime"
    Write-Host "  Version      : $($res.Version) | Family: $($res.Family)"
    Write-Host "  Archived     : $(Join-Path $logDir $arcName)"
    if ($res.PSObject.Properties.Match('IsTu11x').Count -gt 0 -and $res.IsTu11x) {
        Write-Host ("  Gates        : TU11X-GEN3 4-Gate + Fuse-Shadow + FLR = {0} CANARY={1}" -f $res.HandoffOk, $res.CanaryIntact)
    } elseif ($res.IsTuring) {
        Write-Host ("  Gates        : FEAT(0x409650)={0} SS={1} CANARY={2} QUADRO={3} HANDOFF(tu10x)={4}" -f $res.FeatPlmOpen, $res.SelectorsOk, $res.CanaryIntact, $res.QuadroActive, $res.HandoffOk)
    } elseif ($res.PSObject.Properties.Match('IsAmpere').Count -gt 0 -and $res.IsAmpere) {
        Write-Host ("  Gates        : FEAT={0} SS={1} CANARY={2} QUADRO={3} HANDOFF={4} AON42={5}" -f $res.FeatPlmOpen, $res.SelectorsOk, $res.CanaryIntact, $res.QuadroActive, $res.HandoffOk, $res.Ga102Aon42)
    } else {
        Write-Host ("  Gates        : FEAT={0} XVE={1} RECONF={2} MBOX={3} SS={4} CANARY={5} QUADRO={6} HANDOFF={7}" -f $res.FeatPlmOpen, $res.XvePlmOpen, $res.ReconfigPlm, $res.MailboxOk, $res.SelectorsOk, $res.CanaryIntact, $res.QuadroActive, $res.HandoffOk)
    }
    $optArms = @()
    foreach ($armDef in @(
        @('RebarStatus', 'REBAR'),
        @('RebarRoute', 'REBAR_ROUTE'),
        @('RebarCapStatus', 'REBAR_CAP'),
        @('EccStatus', 'ECC'),
        @('MsixStatus', 'MSIX'),
        @('SriovStatus', 'SRIOV'),
        @('DevidSwap', 'DEVID'),
        @('AcpiWidenStatus', 'ACPI_WIDEN')
    )) {
        $propName = $armDef[0]
        if ($res.PSObject.Properties.Match($propName).Count -gt 0) {
            $val = [string]$res.($propName)
            if ($val) {
                $optArms += ("{0}={1}" -f $armDef[1], $val)
            }
        }
    }
    if ($optArms.Count -gt 0) {
        Write-Host ("  Optional Arms: {0}" -f ($optArms -join ' | '))
    }
    if ($res.PSObject.Properties.Match('AlreadyUnlockedWarm').Count -gt 0 -and $res.AlreadyUnlockedWarm) {
        Write-Host "  Warm Boot    : Already unlocked on warm re-entry"
    }
    if ($res.Passed) {
        Write-Host "  VERDICT      : PASS (all UEFI gates green)"
    } else {
        Write-Warning "  VERDICT      : FAIL"
        foreach ($r in $res.FailureReasons) {
            Write-Warning "    - $r"
        }
    }
    return $res
}

switch ($Command) {
    'status' {
        Write-Host "=== GPU-UL Status ==="
        Write-Host "  RepoRoot      : $RepoRoot"
        Write-Host "  WorkRoot      : $effWorkRoot"
        Write-Host "  TargetDrive   : $effDrive"
        Write-Host "  IsAdmin       : $(Test-IsAdministrator)"
        $sb = (Get-ItemProperty -Path 'HKLM:\SYSTEM\CurrentControlSet\Control\SecureBoot\State' -ErrorAction SilentlyContinue).UEFISecureBootEnabled
        Write-Host "  SecureBoot    : $sb"
        try {
            $relDir = Get-LatestReleaseDir -WorkRoot $effWorkRoot -Tag $effTag
            Write-Host "  ActiveRelease : $(Split-Path -Leaf $relDir)"
        } catch {
            Write-Host "  ActiveRelease : (none synced)"
        }
        try {
            $ss = Find-SsdiagExecutable -WorkRoot $effWorkRoot -Tag $effTag
            Write-Host "  ssdiag        : $($ss.Name)"
        } catch {
            Write-Host "  ssdiag        : (none found)"
        }
        if ($effDrive) {
            $letter = Normalize-DriveLetter -Drive $effDrive
            $zEfi = "$letter`:\EFI\BOOT\BOOTX64.EFI"
            if (Test-Path -LiteralPath $zEfi) {
                $sig = Get-AuthenticodeSignature -LiteralPath $zEfi
                Write-Host "  Target EFI    : $zEfi (Signer=$($sig.SignerCertificate.Subject), SHA256=$((Get-FileSha256Lower -Path $zEfi).Substring(0,16))...)"
            } else {
                Write-Host "  Target EFI    : $zEfi (not present)"
            }
        }
        $taskInfo = Get-GpuUlAutoTaskStatus
        Write-Host "  AutoTask      : Installed=$($taskInfo.Installed) State=$($taskInfo.State)"
        $nvsmi = Get-Command nvidia-smi.exe -ErrorAction SilentlyContinue
        if ($nvsmi) {
            $gpuLines = @(& $nvsmi.Source --query-gpu=name,driver_version,pci.bus_id,temperature.gpu,power.limit --format=csv,noheader 2>&1)
            if ($gpuLines.Count -gt 0) {
                Write-Host "  Live GPU      : $($gpuLines[0])"
            }
        }
    }

    'sync' {
        [void](Invoke-SyncStep)
    }

    'scan' {
        try {
            $ss = Find-SsdiagExecutable -WorkRoot $effWorkRoot -Tag $effTag
        } catch {
            if ($AutoSync) {
                Write-Host "[scan] ssdiag not synced yet; running upstream sync first ..."
                [void](Invoke-SyncStep)
                $ss = Find-SsdiagExecutable -WorkRoot $effWorkRoot -Tag $effTag
            } else {
                throw
            }
        }
        if ($ss.ExpectedSha256) {
            [void](Assert-FileSha256 -Path $ss.Path -ExpectedSha256 $ss.ExpectedSha256)
        }
        New-Item -ItemType Directory -Force -Path $logDir | Out-Null
        $stamp = Get-Date -Format 'yyyyMMdd-HHmmss'
        $scanLog = Join-Path $logDir "scan-$stamp.txt"

        if (Test-IsAdministrator) {
            $argsList = @()
            if ($effDeviceId) { $argsList += @('--select', $effDeviceId) }
            $raw = (& $ss.Path @argsList 2>&1) | Out-String
        } else {
            Write-Warning "Running without Administrator privileges: performing --inventory only (run elevated for full TPC/SM register scan)."
            $raw = (& $ss.Path --inventory 2>&1) | Out-String
        }

        Write-Utf8NoBom -Path $scanLog -Content $raw
        $parsed = Parse-SsdiagOutput -Text $raw

        Write-Host "=== GPU-UL Scan Summary ($($ss.Name)) ==="
        Write-Host "  Log saved     : $scanLog"
        Write-Host "  GPU           : $($parsed.GpuName) ($($parsed.PciId) SUBSYS $($parsed.Subsys) BDF $($parsed.Bdf))"
        Write-Host "  Driver / VBIOS: $($parsed.Driver) | VBIOS $($parsed.Vbios)"
        Write-Host "  Platform      : SecureBoot=$($parsed.SecureBoot) HVCI=$($parsed.Hvci) SDEV=$($parsed.SdevTable)"
        $scanIsReadOnly = ($parsed.PSObject.Properties.Match('IsReadOnly').Count -gt 0 -and [bool]$parsed.IsReadOnly)
        $scanIsAmpere = ($parsed.PSObject.Properties.Match('IsAmpere').Count -gt 0 -and [bool]$parsed.IsAmpere)
        $scanFamClass = if ($parsed.PSObject.Properties.Match('FamilyClass').Count -gt 0 -and $parsed.FamilyClass) { [string]$parsed.FamilyClass } else { 'unknown' }
        $scanGrComp = if ($parsed.PSObject.Properties.Match('GrUnitTpcComparison').Count -gt 0) { [string]$parsed.GrUnitTpcComparison } else { '' }
        $scanGrExtra = if ($scanGrComp -and $scanGrComp -ne 'MATCH') { ", $scanGrComp" } else { '' }
        $scanStatGpcBad = ($parsed.PSObject.Properties.Match('StatGpcBad').Count -gt 0 -and [bool]$parsed.StatGpcBad)

        if ($scanIsReadOnly) {
            Write-Host ("  Mode          : READ-ONLY DIAGNOSIS ({0}, no UEFI unlock track)" -f $scanFamClass)
            if ($parsed.ActiveSms -gt 0) {
                Write-Host ("  Current TPC/SM: {0}/{1} TPC = {2}/{3} SM (GR sum={4}{5})" -f $parsed.ActiveTpcs, $parsed.FullDieTpcs, $parsed.ActiveSms, $parsed.FullDieSms, $parsed.GrUnitTpcSum, $scanGrExtra)
                Write-Host ("  Cuts          : [REC]={0} ({1}) | [OFF]={2} ({3}) | [DEF]={4}" -f $parsed.ReconfCuts.Count, (($parsed.ReconfCuts | ForEach-Object { $_.Name }) -join ','), $parsed.OffCuts.Count, (($parsed.OffCuts | ForEach-Object { $_.Name }) -join ','), $parsed.DefCuts.Count)
            }
            if ($parsed.Verdict) {
                Write-Host ("  Verdict       : {0}" -f $parsed.Verdict)
            }
        } elseif ($parsed.ActiveSms -gt 0) {
            if ($parsed.IsTuring) {
                Write-Host ("  Gates         : FEAT_PLM({0})={1} QUADRO={2} CANARY={3}" -f $parsed.FeatPlmAddress, $parsed.FeatPlmOpen, $parsed.QuadroActive, $parsed.CanaryIntact)
                Write-Host ("  Current TPC/SM: {0}/{1} TPC = {2}/{3} SM (GR sum={4}{5})" -f $parsed.ActiveTpcs, $parsed.FullDieTpcs, $parsed.ActiveSms, $parsed.FullDieSms, $parsed.GrUnitTpcSum, $scanGrExtra)
                Write-Host ("  Cuts          : [REC]={0} ({1}) | [OFF]={2} ({3}) | [DEF]={4}" -f $parsed.ReconfCuts.Count, (($parsed.ReconfCuts | ForEach-Object { $_.Name }) -join ','), $parsed.OffCuts.Count, (($parsed.OffCuts | ForEach-Object { $_.Name }) -join ','), $parsed.DefCuts.Count)
                Write-Host ("  Turing Unlock : up to {0} SM ({1} CUDA cores, +{2} SM via tx.ini tpc_unlock = all-off)" -f $parsed.MaxUnlockSms, $parsed.MaxUnlockCuda, ($parsed.TuringOffTpcs * 2))
                Write-Host ("  Verdict       : {0}" -f $parsed.Verdict)
            } elseif ($scanIsAmpere) {
                Write-Host ("  Gates         : FEAT_PLM={0} QUADRO={1} CANARY={2}" -f $parsed.FeatPlmOpen, $parsed.QuadroActive, $parsed.CanaryIntact)
                Write-Host ("  Current TPC/SM: {0}/{1} TPC = {2}/{3} SM (GR sum={4}{5})" -f $parsed.ActiveTpcs, $parsed.FullDieTpcs, $parsed.ActiveSms, $parsed.FullDieSms, $parsed.GrUnitTpcSum, $scanGrExtra)
                Write-Host ("  Cuts          : [REC]={0} ({1}) | [OFF]={2} ({3}) | [DEF]={4}" -f $parsed.ReconfCuts.Count, (($parsed.ReconfCuts | ForEach-Object { $_.Name }) -join ','), $parsed.OffCuts.Count, (($parsed.OffCuts | ForEach-Object { $_.Name }) -join ','), $parsed.DefCuts.Count)
                $ampState = if ($parsed.FeatPlmOpen) { 'active' } else { 'available via UEFI boot' }
                Write-Host ("  Ampere Unlock : UEFI FEAT/Quadro {0} ({1} SM; optional GA102 AON42 arms via tx.ini)" -f $ampState, $parsed.ActiveSms)
                Write-Host ("  Verdict       : {0}" -f $parsed.Verdict)
            } else {
                Write-Host ("  Gates         : FEAT_PLM={0} XVE_PLM={1} RECONFIG_PLM={2} QUADRO={3} CANARY={4}" -f $parsed.FeatPlmOpen, $parsed.XvePlmOpen, $parsed.ReconfigPlmOpen, $parsed.QuadroActive, $parsed.CanaryIntact)
                Write-Host ("  Current TPC/SM: {0}/{1} TPC = {2}/{3} SM (GR sum={4}{5})" -f $parsed.ActiveTpcs, $parsed.FullDieTpcs, $parsed.ActiveSms, $parsed.FullDieSms, $parsed.GrUnitTpcSum, $scanGrExtra)
                Write-Host ("  Cuts          : [REC]={0} ({1}) | [OFF]={2} ({3}) | [DEF]={4}" -f $parsed.ReconfCuts.Count, (($parsed.ReconfCuts | ForEach-Object { $_.Name }) -join ','), $parsed.OffCuts.Count, (($parsed.OffCuts | ForEach-Object { $_.Name }) -join ','), $parsed.DefCuts.Count)
                Write-Host ("  OVR Potential : up to {0} SM ({1} CUDA cores, +{2} SM)" -f $parsed.MaxOvrSms, $parsed.MaxOvrCuda, $parsed.RecoverableSms)
                Write-Host ("  Verdict       : {0}" -f $parsed.Verdict)
            }
        } elseif ($parsed.Verdict) {
            Write-Host ("  Verdict       : {0}" -f $parsed.Verdict)
        }
        if ($scanStatGpcBad) {
            Write-Warning "STAT_GPC register reported unreadable/0xbadfxxxx in ssdiag output; check driver/power state or GSP-RM mode before attempting unlock."
        }
    }

    'build' {
        [void](Invoke-BuildStep)
    }

    'sign' {
        [void](Invoke-SignStep)
    }

    'deploy' {
        [void](Invoke-DeployStep)
    }

    'upgrade' {
        Write-Host "=== GPU-UL Full Upgrade Pipeline (sync -> build -> sign -> deploy) ==="
        $syncRes = Invoke-SyncStep
        [void](Invoke-BuildStep -ResolvedTag $syncRes.Tag)
        [void](Invoke-SignStep)
        [void](Invoke-DeployStep)
        Write-Host "=== UPGRADE COMPLETE ($($syncRes.Tag)) ==="
    }

    'audit' {
        $res = Invoke-AuditStep
        if (-not $res.Passed) { exit 1 }
    }

    'verify' {
        Write-Host "=== GPU-UL Independent CUDA Multi-SM Verification ==="
        $res = Invoke-CudaSmVerify -ExpectedSmCount $effExpectedSMs
        Write-Host ("  Device         : {0} (sm_{1}{2})" -f $res.DeviceName, $res.ComputeMajor, $res.ComputeMinor)
        Write-Host ("  CUDA SMs/Cores : {0} SMs ({1} CUDA cores)" -f $res.SmCount, $res.CudaCores)
        Write-Host ("  PTX Coverage   : %nsmid={0}, distinct %smid={1} ({2}..{3})" -f $res.PtxNSmid, $res.DistinctSmids, $res.MinSmid, $res.MaxSmid)
        Write-Host ("  Compute Check  : {0:N0} threads ({1}x{2}) | errors={3} | {4} ms" -f $res.TotalThreads, $res.BlockCount, $res.ThreadsPerBlock, $res.ErrorCount, $res.ElapsedMs)
        Write-Host ("  VERDICT        : {0}" -f ($(if ($res.Passed) { 'PASS' } else { 'FAIL' })))
        if (-not $res.Passed) { exit 1 }
    }

    'unlock' {
        Assert-Administrator -ActionName 'OS-side Ada OVR SM unlock'
        New-Item -ItemType Directory -Force -Path $logDir | Out-Null

        $bootId = Get-CurrentBootId
        if (Test-BootLockPresent -LogDir $logDir -BootId $bootId) {
            $msg = "Per-boot anti-retry lock already exists for boot $bootId ($(Get-BootLockPath -LogDir $logDir -BootId $bootId)). Refusing to retry OVR in the same boot session. Cold power-off first."
            if ($AutoTask) {
                Write-Host "[unlock] $msg"
                exit 0
            }
            throw $msg
        }

        if (-not $SkipLoaderAudit -and $effDrive) {
            $letter = Normalize-DriveLetter -Drive $effDrive
            if (Test-Path -LiteralPath "$letter`:\loader.log") {
                $auditRes = Invoke-AuditStep
                if (-not $auditRes.Passed) {
                    if ($AutoTask) {
                        Write-Host "[unlock] AutoTask: loader.log gate not active for this boot; exiting cleanly with zero writes."
                        exit 0
                    }
                    throw "UEFI loader.log gate audit failed. Aborting with zero GPU writes (pass -SkipLoaderAudit only if booting from another media)."
                }
            }
        }

        $ss = Find-SsdiagExecutable -WorkRoot $effWorkRoot -Tag $effTag
        if ($ss.ExpectedSha256) {
            [void](Assert-FileSha256 -Path $ss.Path -ExpectedSha256 $ss.ExpectedSha256)
        }

        $stamp = Get-Date -Format 'yyyyMMdd-HHmmss'
        $preLog = Join-Path $logDir "ovr-pre-$stamp.txt"
        $raceLog = Join-Path $logDir "ovr-race-$stamp.txt"
        $postLog = Join-Path $logDir "ovr-post-$stamp.txt"

        Write-Host "[1/4] Read-only pre-check via $($ss.Name) ..."
        $preArgs = @()
        if ($effDeviceId) { $preArgs += @('--select', $effDeviceId) }
        $preText = (& $ss.Path @preArgs 2>&1) | Out-String
        Write-Utf8NoBom -Path $preLog -Content $preText
        $preParsed = Parse-SsdiagOutput -Text $preText

        $preIsReadOnly = ($preParsed.PSObject.Properties.Match('IsReadOnly').Count -gt 0 -and [bool]$preParsed.IsReadOnly)
        $preIsAmpere = ($preParsed.PSObject.Properties.Match('IsAmpere').Count -gt 0 -and [bool]$preParsed.IsAmpere)
        $preFamClass = if ($preParsed.PSObject.Properties.Match('FamilyClass').Count -gt 0 -and $preParsed.FamilyClass) { [string]$preParsed.FamilyClass } else { 'unknown' }

        if ($preIsReadOnly) {
            Write-Host ("      GPU=$($preParsed.GpuName) ($($preParsed.PciId)) | Family=$preFamClass (READ-ONLY)")
            Write-Host "[unlock] Read-only GPU detected ($preFamClass / $($preParsed.DieName)): out of nv-uefi-unlocker unlock scope. Exiting with zero GPU writes and zero boot lock."
            exit 0
        }
        if ($preParsed.IsTuring) {
            Write-Host ("      GPU=$($preParsed.GpuName) ($($preParsed.PciId)) | FEAT=$($preParsed.FeatPlmOpen) QUADRO=$($preParsed.QuadroActive)")
            Write-Host "[unlock] Turing GPU detected ($($preParsed.DieName)): TPC/SM unlock completes directly in UEFI via tx.ini (tpc_unlock = all-off); OS-side Ada OVR race is not needed."
            exit 0
        }
        if ($preIsAmpere) {
            Write-Host ("      GPU=$($preParsed.GpuName) ($($preParsed.PciId)) | FEAT=$($preParsed.FeatPlmOpen) QUADRO=$($preParsed.QuadroActive)")
            Write-Host "[unlock] Ampere GPU detected ($($preParsed.DieName)): unlock completes directly in UEFI (no OS-side Ada OVR race is needed). Exiting cleanly with zero GPU writes."
            exit 0
        }

        Write-Host ("      GPU=$($preParsed.GpuName) ($($preParsed.PciId)) | FEAT=$($preParsed.FeatPlmOpen) XVE=$($preParsed.XvePlmOpen) RECONFIG=$($preParsed.ReconfigPlmOpen)")
        if ($preParsed.Driver -match 'EnableGpuFirmware\s*=\s*1|GSP firmware mode') {
            Write-Warning "GSP-RM mode detected ($($preParsed.Driver)): ssdiag 0.9.16 uses '--sync-offset 0x1fa814' if Legacy 0x1fa818 sync times out."
        }
        if (-not $preParsed.ReconfigPlmOpen) {
            if ($AutoTask) {
                Write-Host "[unlock] AutoTask: RECONFIG_PLM is closed (normal boot); exiting silently with zero writes."
                exit 0
            }
            throw "RECONFIG_PLM (0x008200d8) is CLOSED! Boot the UEFI unlock media first. Zero GPU writes performed."
        }

        $selDev = if ($effDeviceId) { $effDeviceId } else { $preParsed.DeviceIdSuffix }
        if (-not $selDev) {
            throw "Could not determine target PCI device ID suffix from ssdiag output. Pass -DeviceId (e.g. 2704)."
        }

        if ($preParsed.RecoverableTpcs -eq 0) {
            Write-Host "[unlock] 0 remaining plain [REC] cuts detected (already unlocked or no recoverable [REC] cuts). Skipping OVR race."
            exit 0
        }

        # Arm per-boot anti-retry lock BEFORE performing any GPU write
        [void](New-BootLock -LogDir $logDir -BootId $bootId -DeviceId $selDev -Status 'STARTED' -Detail "pre=$preLog")

        $raceArgs = @('--ovr-race', '--sync-wpr', '--select', $selDev)
        if ($effGpcs -and $effGpcs.Count -gt 0) {
            foreach ($g in $effGpcs) {
                $raceArgs += @('--gpc', [string]$g)
            }
        }

        Write-Host "[2/4] Running Ada OVR sandwich: $($ss.Name) $($raceArgs -join ' ')"
        $raceMarker = Get-OvrRaceMarkerPath -LogDir $logDir
        Write-Utf8NoBom -Path $raceMarker -Content ("pid={0} boot={1} started={2}`n" -f $PID, $bootId, (Get-Date).ToString('o'))
        try {
            $raceText = (& $ss.Path @raceArgs 2>&1) | Out-String
        } finally {
            Remove-Item -LiteralPath $raceMarker -Force -ErrorAction SilentlyContinue
        }
        Write-Utf8NoBom -Path $raceLog -Content $raceText
        Write-Host $raceText

        if ($raceText -notmatch 'RESULT=RACE-OK') {
            [void](New-BootLock -LogDir $logDir -BootId $bootId -DeviceId $selDev -Status 'FAILED' -Detail "race=$raceLog")
            throw "OVR race did NOT report RESULT=RACE-OK! Do NOT retry in this boot session. Fully power off first and inspect $raceLog."
        }

        Write-Host "[3/4] Post-unlock read-only verification ..."
        $postText = (& $ss.Path @preArgs 2>&1) | Out-String
        Write-Utf8NoBom -Path $postLog -Content $postText
        $postParsed = Parse-SsdiagOutput -Text $postText
        Write-Host ("      Active TPC/SM : {0}/{1} TPC = {2}/{3} SM (GR sum={4})" -f $postParsed.ActiveTpcs, $postParsed.FullDieTpcs, $postParsed.ActiveSms, $postParsed.FullDieSms, $postParsed.GrUnitTpcSum)
        Write-Host ("      Verdict       : {0} | CANARY={1} | QUADRO={2}" -f $postParsed.Verdict, $postParsed.CanaryIntact, $postParsed.QuadroActive)

        Write-Host "[4/4] Independent CUDA live multi-SM compute verification ..."
        $targetSmExpect = if ($effExpectedSMs -gt 0) { $effExpectedSMs } else { $postParsed.ActiveSms }
        $cudaRes = Invoke-CudaSmVerify -ExpectedSmCount $targetSmExpect
        Write-Host ("      CUDA SMs={0} ({1} cores) | %nsmid={2} | distinct %smid={3} | errors={4} | {5} ms | PASS={6}" -f $cudaRes.SmCount, $cudaRes.CudaCores, $cudaRes.PtxNSmid, $cudaRes.DistinctSmids, $cudaRes.ErrorCount, $cudaRes.ElapsedMs, $cudaRes.Passed)

        [void](New-BootLock -LogDir $logDir -BootId $bootId -DeviceId $selDev -Status ($(if ($cudaRes.Passed) { 'PASS' } else { 'CUDA_MISMATCH' })) -Detail "post=$postLog sm=$($cudaRes.SmCount)")

        if ($effFixStart) {
            Stop-Process -Name StartMenuExperienceHost, SearchHost -Force -ErrorAction SilentlyContinue
        }
        if (-not $cudaRes.Passed) {
            throw "Post-unlock CUDA verification did not match expected SM count ($targetSmExpect) or reported compute errors."
        }
    }

    'auto-task' {
        switch ($TaskAction) {
            'status' {
                $st = Get-GpuUlAutoTaskStatus
                Write-Host ("AutoTask Installed=$($st.Installed) State=$($st.State)")
                if ($st.Action) { Write-Host ("Action: $($st.Action)") }
            }
            'install' {
                Register-GpuUlAutoTask -RepoRoot $RepoRoot -DelaySeconds $effTaskDelay -ConfigPath $ConfigPath
            }
            'remove' {
                Unregister-GpuUlAutoTask
            }
        }
    }

    'reboot-to-unlock' {
        [void](Invoke-RebootToUnlock -TargetDrive $effDrive -MatchHint $effBootHint -BootGuid $BootGuid -Apply:$Apply -RebootNow:$RebootNow -RebootDelaySeconds $RebootDelaySeconds)
    }

    'partition-guide' {
        Show-UnallocatedDiskSpace
    }

    'gui' {
        $guiScript = Join-Path $RepoRoot 'gpu-ul-gui.ps1'
        $guiArgs = @('-NoProfile', '-ExecutionPolicy', 'Bypass', '-File', $guiScript)
        if ($ConfigPath) { $guiArgs += @('-ConfigPath', $ConfigPath) }
        & powershell.exe @guiArgs
    }

    'shortcut' {
        if ($ShortcutAction -eq 'remove') {
            $removed = Remove-GpuUlDesktopShortcuts -OutDir $ShortcutDir
            if ($removed.Count -eq 0) {
                Write-Host "[shortcut] No GPU-UL shortcuts found to remove."
            } else {
                foreach ($r in $removed) { Write-Host "[shortcut] Removed: $r" }
            }
        } else {
            $made = Install-GpuUlDesktopShortcuts -RepoRoot $RepoRoot -OutDir $ShortcutDir
            foreach ($m in $made) {
                Write-Host ("[shortcut] Created: {0} (RunAs={1})" -f $m.Path, $m.RunAs)
            }
        }
    }

    'setup' {
        $disc = Get-GpuUlSystemDiscovery -RepoRoot $RepoRoot
        $savePath = if ($ConfigPath) { $ConfigPath } else { Join-Path $RepoRoot 'config.local.json' }
        Write-Host "=== GPU-UL Interactive First-Time Setup Wizard ==="
        Write-Host "  Detected GPU      : $(if ($disc.GpuName) { "$($disc.GpuName) (DEV $($disc.DeviceId))" } else { '(none)' })"
        if ($disc.Fat32Candidates.Count -gt 0) {
            Write-Host ("  Candidate FAT32   : " + (($disc.Fat32Candidates | ForEach-Object { "$($_.DriveLetter) [$($_.Label), $($_.SizeMB) MB]" }) -join ', '))
        } else {
            Write-Host "  Candidate FAT32   : (none found; run 'gpu-ul.ps1 partition-guide' to create a 512 MB NVUNLOCK volume)"
        }

        $defWork = if ($cfg.workRoot -and $cfg.workRoot -ne (Join-Path $RepoRoot 'work')) { $cfg.workRoot } else { $disc.SuggestedWorkRoot }
        $defDrive = if ($cfg.targetDrive) { $cfg.targetDrive } elseif ($disc.Fat32Candidates.Count -gt 0) { $disc.Fat32Candidates[0].DriveLetter } else { 'Z:' }
        $defDev = if ($cfg.targetDeviceId) { $cfg.targetDeviceId } else { $disc.DeviceId }

        $inWork = Read-Host "Work directory (default: $defWork)"
        if (-not $inWork.Trim()) { $inWork = $defWork }
        $inDrive = Read-Host "Target FAT32 drive (default: $defDrive)"
        if (-not $inDrive.Trim()) { $inDrive = $defDrive }
        $inDev = Read-Host "GPU PCI Device ID suffix (default: $defDev)"
        if (-not $inDev.Trim()) { $inDev = $defDev }
        $inExp = Read-Host "Expected unlocked SM count, 0=auto (default: $($cfg.expectedUnlockedSMs))"
        $expInt = [int]$cfg.expectedUnlockedSMs
        if ($inExp.Trim()) { [void][int]::TryParse($inExp.Trim(), [ref]$expInt) }

        $newObj = New-GpuUlConfigObject `
            -WorkRoot $inWork.Trim() `
            -TargetDrive $inDrive.Trim() `
            -Family $effFamily `
            -ReleaseChannel $effChannel `
            -PinnedTag $effTag `
            -TargetDeviceId $inDev.Trim() `
            -TargetGpcs $effGpcs `
            -ExpectedUnlockedSMs $expInt `
            -CertSubject $(if ($effCertSubject) { $effCertSubject } else { $disc.ExistingCertSubj }) `
            -CertThumbprint $(if ($effCertThumb) { $effCertThumb } else { $disc.ExistingCertThumb }) `
            -AutoRunSeconds $effAutoRun `
            -DisableQuadro $effDisableQuadro `
            -FixBlankStartMenu $effFixStart `
            -BootNextMatchHint $effBootHint `
            -AutoTaskDelaySeconds $effTaskDelay `
            -Ga102Payload $effGa102Payload

        [void](Save-GpuUlLocalConfig -Path $savePath -ConfigObject $newObj)
        Write-Host "[setup] Saved local config: $savePath"
    }

    'oneclick' {
        if ($RebuildOnly) {
            Write-Host "=== GPU-UL One-Click Rebuild (build -> sign -> deploy) ==="
            [void](Invoke-BuildStep)
            [void](Invoke-SignStep)
            [void](Invoke-DeployStep)
            Write-Host "=== REBUILD COMPLETE ==="
            break
        }

        if ($RebootUnlock) {
            Assert-Administrator -ActionName 'one-click UEFI BootNext reboot unlock'
            $discQuick = Get-GpuUlSystemDiscovery -RepoRoot $RepoRoot
            $cls = Get-NvidiaGpuFamilyClass -DeviceId $(if ($effDeviceId) { $effDeviceId } else { $discQuick.DeviceId }) -GpuName $discQuick.GpuName
            if ($cls.IsReadOnly) {
                throw "REFUSED: Detected $($cls.FamilyClass) GPU (read-only scan only in nv-uefi-unlocker; no UEFI unlock track). Zero NVRAM changes made."
            }
            if (-not $SkipAutoTaskInstall) {
                if ($cls.IsTuring -or $cls.IsAmpere) {
                    Write-Host "[oneclick] $($cls.FamilyClass) GPU detected: unlock completes in UEFI; skipping Ada OS-side GPU-UL-AutoUnlock task install."
                } else {
                    $tStatus = Get-GpuUlAutoTaskStatus
                    if (-not $tStatus.Installed) {
                        Write-Host "[oneclick] Auto-unlock task not installed; installing GPU-UL-AutoUnlock first ..."
                        Register-GpuUlAutoTask -RepoRoot $RepoRoot -DelaySeconds $effTaskDelay -ConfigPath $ConfigPath
                    } else {
                        Write-Host "[oneclick] Auto-unlock task already active ($($tStatus.State))."
                    }
                }
            }

            $matched = Invoke-RebootToUnlock -TargetDrive $effDrive -MatchHint $effBootHint -BootGuid $BootGuid
            $targetGuid = if ($matched.AutoCreate) { '' } else { $matched.Identifier }
            if ($ConfirmPrompt) {
                Write-Host ""
                $label = if ($targetGuid) { $targetGuid } else { "auto-create GPU-UL NVUNLOCK -> $effDrive\EFI\BOOT\BOOTX64.EFI" }
                $ans = Read-Host "Arm one-shot BootNext ($label) and reboot in $RebootDelaySeconds s? [Y/N]"
                if ($ans -notmatch '^[Yy]') {
                    Write-Host "[oneclick] Cancelled by user. Zero NVRAM changes made."
                    break
                }
            }
            [void](Invoke-RebootToUnlock -TargetDrive $effDrive -MatchHint $effBootHint -BootGuid $targetGuid -Apply -RebootNow -RebootDelaySeconds $RebootDelaySeconds)
            break
        }

        $snap = Get-GpuUlLiveSnapshot -RepoRoot $RepoRoot -ConfigPath $ConfigPath -WorkRootOverride $WorkRoot -IncludeFastCuda
        $plan = Resolve-OneClickPlan -Snapshot $snap
        Write-Host "=== GPU-UL Smart One-Click ==="
        Write-Host "  Stage      : $($plan.Stage)"
        Write-Host "  Status     : $($plan.TitleEn)"
        Write-Host "  Next Action: $($plan.DetailEn)"
        Write-Host ""

        switch ($plan.Stage) {
            'ReadOnlyScanOnly' {
                Write-Host "[oneclick] Read-only GPU architecture detected; running elevated read-only scan (auto-syncing ssdiag if missing) ..."
                $argsArr = @('-NoProfile', '-ExecutionPolicy', 'Bypass', '-File', $MyInvocation.MyCommand.Path, 'scan', '-AutoSync')
                if ($ConfigPath) { $argsArr += @('-ConfigPath', $ConfigPath) }
                if (Test-IsAdministrator) {
                    & powershell.exe @argsArr
                    if ($LASTEXITCODE -ne 0) { exit $LASTEXITCODE }
                } else {
                    $p = Start-Process -FilePath 'powershell.exe' -ArgumentList $argsArr -Verb RunAs -PassThru -Wait
                    if ($p.ExitCode -ne 0) { exit $p.ExitCode }
                }
            }
            'InitConfig' {
                Write-Host "[oneclick] Launching interactive setup wizard ..."
                & $MyInvocation.MyCommand.Path setup -ConfigPath $ConfigPath
            }
            'SyncAndDeploy' {
                Write-Host "[oneclick] Running full sync -> build -> sign -> deploy ..."
                $syncRes = Invoke-SyncStep
                [void](Invoke-BuildStep -ResolvedTag $syncRes.Tag)
                [void](Invoke-SignStep)
                [void](Invoke-DeployStep)
            }
            'AlreadyUnlocked' {
                Write-Host "[oneclick] Already unlocked; running independent CUDA verification ..."
                $res = Invoke-CudaSmVerify -ExpectedSmCount $effExpectedSMs
                Write-Host ("  CUDA SMs={0} ({1} cores) | distinct %smid={2} | errors={3} | {4} ms | PASS={5}" -f $res.SmCount, $res.CudaCores, $res.DistinctSmids, $res.ErrorCount, $res.ElapsedMs, $res.Passed)
                if (-not $res.Passed) { exit 1 }
            }
            'UnlockNow' {
                Write-Host "[oneclick] Triggering audit + Ada OVR unlock ..."
                $argsArr = @('-NoProfile', '-ExecutionPolicy', 'Bypass', '-File', $MyInvocation.MyCommand.Path, 'unlock')
                if ($ConfigPath) { $argsArr += @('-ConfigPath', $ConfigPath) }
                if (Test-IsAdministrator) {
                    & powershell.exe @argsArr
                    if ($LASTEXITCODE -ne 0) { exit $LASTEXITCODE }
                } else {
                    $p = Start-Process -FilePath 'powershell.exe' -ArgumentList $argsArr -Verb RunAs -PassThru -Wait
                    if ($p.ExitCode -ne 0) { exit $p.ExitCode }
                }
            }
            'RebootToUnlock' {
                $ans = Read-Host "Launch one-click BootNext reboot to unlock now? [Y/N]"
                if ($ans -match '^[Yy]') {
                    $argsArr = @('-NoProfile', '-ExecutionPolicy', 'Bypass', '-File', $MyInvocation.MyCommand.Path, 'oneclick', '-RebootUnlock')
                    if ($ConfigPath) { $argsArr += @('-ConfigPath', $ConfigPath) }
                    if (Test-IsAdministrator) {
                        & powershell.exe @argsArr
                        if ($LASTEXITCODE -ne 0) { exit $LASTEXITCODE }
                    } else {
                        $p = Start-Process -FilePath 'powershell.exe' -ArgumentList $argsArr -Verb RunAs -PassThru -Wait
                        if ($p.ExitCode -ne 0) { exit $p.ExitCode }
                    }
                } else {
                    Write-Host "[oneclick] Skipped reboot."
                }
            }
        }
    }
}
