#requires -Version 5.1
<#
.SYNOPSIS
  GPU-UL — Automated Windows orchestration toolkit for physicsdolphin/nv-uefi-unlocker
  (Release sync, Secure Boot Route A signing, FAT32/NVUNLOCK deployment, loader.log gate audit,
   Ada OVR SM unlock, zero-Python CUDA multi-SM verification, Scheduled Task, and one-shot BootNext).

.EXAMPLE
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
    [ValidateSet('status', 'sync', 'scan', 'build', 'sign', 'deploy', 'upgrade', 'audit', 'unlock', 'verify', 'auto-task', 'reboot-to-unlock', 'partition-guide', 'help')]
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
    [switch]$DisableQuadro,
    [switch]$ForceDownload,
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
    [int]$RebootDelaySeconds = 5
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
    return Build-StagedUsbRoot -WorkRoot $effWorkRoot -Tag $useTag -Family $effFamily -AutoRunSeconds $effAutoRun -DisableQuadro:$effDisableQuadro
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
    $copied = @(Deploy-StagedToTarget -SourceRoot $usbDir -TargetPath $dstRoot -BackupDir $bakDir)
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
    Write-Host "  Version      : $($res.Version)"
    Write-Host "  Archived     : $(Join-Path $logDir $arcName)"
    Write-Host ("  Gates        : FEAT={0} XVE={1} RECONF={2} MBOX={3} SS={4} CANARY={5} QUADRO={6} HANDOFF={7}" -f $res.FeatPlmOpen, $res.XvePlmOpen, $res.ReconfigPlm, $res.MailboxOk, $res.SelectorsOk, $res.CanaryIntact, $res.QuadroActive, $res.HandoffOk)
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
        $ss = Find-SsdiagExecutable -WorkRoot $effWorkRoot -Tag $effTag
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
        if ($parsed.ActiveSms -gt 0) {
            Write-Host ("  Gates         : FEAT_PLM={0} XVE_PLM={1} RECONFIG_PLM={2} QUADRO={3} CANARY={4}" -f $parsed.FeatPlmOpen, $parsed.XvePlmOpen, $parsed.ReconfigPlmOpen, $parsed.QuadroActive, $parsed.CanaryIntact)
            Write-Host ("  Current TPC/SM: {0}/{1} TPC = {2}/{3} SM (GR sum={4})" -f $parsed.ActiveTpcs, $parsed.FullDieTpcs, $parsed.ActiveSms, $parsed.FullDieSms, $parsed.GrUnitTpcSum)
            Write-Host ("  Cuts          : [REC]={0} ({1}) | [OFF]={2} ({3}) | [DEF]={4}" -f $parsed.ReconfCuts.Count, (($parsed.ReconfCuts | ForEach-Object { $_.Name }) -join ','), $parsed.OffCuts.Count, (($parsed.OffCuts | ForEach-Object { $_.Name }) -join ','), $parsed.DefCuts.Count)
            Write-Host ("  OVR Potential : up to {0} SM ({1} CUDA cores, +{2} SM)" -f $parsed.MaxOvrSms, $parsed.MaxOvrCuda, $parsed.RecoverableSms)
            Write-Host ("  Verdict       : {0}" -f $parsed.Verdict)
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

        Write-Host ("      GPU=$($preParsed.GpuName) ($($preParsed.PciId)) | FEAT=$($preParsed.FeatPlmOpen) XVE=$($preParsed.XvePlmOpen) RECONFIG=$($preParsed.ReconfigPlmOpen)")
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
        $raceText = (& $ss.Path @raceArgs 2>&1) | Out-String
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
}
