#requires -Version 5.1
# OneClick.ps1 - Smart state machine, first-time auto-discovery, desktop shortcuts, and AutoRun updater.

function Get-GpuUlSystemDiscovery {
    param(
        [string]$RepoRoot = ''
    )

    # 1. Suggest a non-C: workRoot when available
    $fixedDrives = @(Get-Volume -ErrorAction SilentlyContinue |
        Where-Object { $_.DriveLetter -and $_.DriveType -eq 'Fixed' -and $_.FileSystem -in @('NTFS', 'ReFS') } |
        Sort-Object DriveLetter)
    $nonC = @($fixedDrives | Where-Object { $_.DriveLetter -ne 'C' })
    $suggestedWorkRoot = if ($nonC.Count -gt 0) {
        "$($nonC[0].DriveLetter):\nv-uefi-unlocker"
    } elseif ($RepoRoot) {
        Join-Path $RepoRoot 'work'
    } else {
        'D:\nv-uefi-unlocker'
    }

    # 2. Candidate FAT32 volumes (excluding any volume that looks like a Windows system ESP)
    $fat32Candidates = @()
    $fatVols = @(Get-Volume -ErrorAction SilentlyContinue |
        Where-Object { $_.DriveLetter -and $_.FileSystem -eq 'FAT32' } |
        Sort-Object DriveLetter)
    foreach ($v in $fatVols) {
        $rootPath = "$($v.DriveLetter):\"
        if (Test-Path -LiteralPath (Join-Path $rootPath 'EFI\Microsoft\Boot\bootmgfw.efi')) {
            continue
        }
        $fat32Candidates += [pscustomobject]@{
            DriveLetter = "$($v.DriveLetter):"
            Label       = [string]$v.FileSystemLabel
            SizeMB      = [math]::Round($v.Size / 1MB, 1)
            DriveType   = [string]$v.DriveType
        }
    }

    # 3. Detect NVIDIA GPU via WMI/CIM without requiring admin or pmxdrv
    $gpuName = ''
    $deviceId = ''
    $gpus = @(Get-CimInstance -ClassName Win32_VideoController -ErrorAction SilentlyContinue |
        Where-Object { $_.PNPDeviceID -match 'VEN_10DE' })
    if ($gpus.Count -gt 0) {
        $gpuName = [string]$gpus[0].Name
        if ($gpus[0].PNPDeviceID -match 'DEV_([0-9A-Fa-f]{4})') {
            $deviceId = $matches[1].ToLowerInvariant()
        }
    }

    # 4. Detect existing Route A CodeSigning certificate in Cert:\CurrentUser\My
    $existingCert = Get-ChildItem -Path 'Cert:\CurrentUser\My' -ErrorAction SilentlyContinue |
        Where-Object { $_.HasPrivateKey -and $_.Subject -match 'NVUU-SB' } |
        Sort-Object NotAfter -Descending |
        Select-Object -First 1

    return [pscustomobject]@{
        SuggestedWorkRoot = $suggestedWorkRoot
        Fat32Candidates   = $fat32Candidates
        GpuName           = $gpuName
        DeviceId          = $deviceId
        ExistingCertSubj  = if ($existingCert) { ($existingCert.Subject -replace '^CN=', '') } else { '' }
        ExistingCertThumb = if ($existingCert) { [string]$existingCert.Thumbprint } else { '' }
    }
}

function New-GpuUlConfigObject {
    param(
        [string]$WorkRoot = '',
        [string]$TargetDrive = '',
        [string]$Family = 'localhost',
        [string]$ReleaseChannel = 'prerelease',
        [string]$PinnedTag = '',
        [string]$TargetDeviceId = '',
        [int[]]$TargetGpcs = @(),
        [int]$ExpectedUnlockedSMs = 0,
        [string]$CertSubject = '',
        [string]$CertThumbprint = '',
        [int]$AutoRunSeconds = 0,
        [bool]$DisableQuadro = $false,
        [bool]$FixBlankStartMenu = $true,
        [string]$BootNextMatchHint = 'NVUNLOCK',
        [int]$AutoTaskDelaySeconds = 8,
        [string]$Ga102Payload = 'default'
    )

    if ($AutoRunSeconds -lt 0 -or $AutoRunSeconds -gt 30) {
        throw "AutoRunSeconds must be between 0 and 30 (got $AutoRunSeconds)."
    }

    $effGa102 = if ($Ga102Payload) { $Ga102Payload.Trim().ToLowerInvariant() } else { 'default' }
    if ($effGa102 -notin @('default', 'aon-all')) {
        throw "Ga102Payload must be 'default' or 'aon-all' (got '$Ga102Payload')."
    }

    return [ordered]@{
        workRoot             = $WorkRoot
        targetDrive          = $TargetDrive
        family               = $Family
        releaseChannel       = $ReleaseChannel
        pinnedTag            = $PinnedTag
        targetDeviceId       = $TargetDeviceId
        targetGpcs           = @($TargetGpcs)
        expectedUnlockedSMs  = $ExpectedUnlockedSMs
        secureBootRoute      = 'A'
        certSubject          = $CertSubject
        certThumbprint       = $CertThumbprint
        autoRunSeconds       = $AutoRunSeconds
        disableQuadro        = $DisableQuadro
        fixBlankStartMenu    = $FixBlankStartMenu
        bootNextMatchHint    = $BootNextMatchHint
        autoTaskDelaySeconds = $AutoTaskDelaySeconds
        ga102Payload         = $effGa102
    }
}

function Save-GpuUlLocalConfig {
    param(
        [Parameter(Mandatory = $true)]
        [string]$Path,
        [Parameter(Mandatory = $true)]
        $ConfigObject
    )

    $json = ($ConfigObject | ConvertTo-Json -Depth 5).Replace("`r`n", "`n") + "`n"
    Write-Utf8NoBom -Path $Path -Content $json
    return $Path
}

function Get-GpuUlLiveSnapshot {
    param(
        [Parameter(Mandatory = $true)]
        [string]$RepoRoot,
        [string]$ConfigPath = '',
        [string]$WorkRootOverride = '',
        [switch]$IncludeFastCuda
    )

    $effConfigPath = if ($ConfigPath) { $ConfigPath } else { Join-Path $RepoRoot 'config.local.json' }
    $configPresent = Test-Path -LiteralPath $effConfigPath -PathType Leaf
    $cfg = Get-GpuUlConfig -RepoRoot $RepoRoot -ConfigPath $ConfigPath -WorkRootOverride $WorkRootOverride

    $sb = (Get-ItemProperty -Path 'HKLM:\SYSTEM\CurrentControlSet\Control\SecureBoot\State' -ErrorAction SilentlyContinue).UEFISecureBootEnabled
    $activeRelease = ''
    try {
        $relDir = Get-LatestReleaseDir -WorkRoot $cfg.workRoot -Tag $cfg.pinnedTag
        $activeRelease = Split-Path -Leaf $relDir
    } catch {}

    $ssdiagName = ''
    try {
        $ss = Find-SsdiagExecutable -WorkRoot $cfg.workRoot -Tag $cfg.pinnedTag
        $ssdiagName = $ss.Name
    } catch {}

    $targetEfiExists = $false
    $targetEfiSigner = ''
    $targetEfiSha = ''
    $loaderLogExists = $false
    $loaderLogPassed = $false
    $loaderLogVersion = ''
    $loaderLogFamily = ''
    $loaderLogSummary = ''

    if ($cfg.targetDrive) {
        try {
            $letter = Normalize-DriveLetter -Drive $cfg.targetDrive
            $efiPath = "$letter`:\EFI\BOOT\BOOTX64.EFI"
            if (Test-Path -LiteralPath $efiPath -PathType Leaf) {
                $targetEfiExists = $true
                $sig = Get-AuthenticodeSignature -LiteralPath $efiPath
                $targetEfiSigner = if ($sig.SignerCertificate) { [string]$sig.SignerCertificate.Subject } else { '(unsigned)' }
                $targetEfiSha = (Get-FileSha256Lower -Path $efiPath).Substring(0, 16)
            }
            $logPath = "$letter`:\loader.log"
            if (Test-Path -LiteralPath $logPath -PathType Leaf) {
                $loaderLogExists = $true
                $item = Get-Item -LiteralPath $logPath
                $bootTime = (Get-CimInstance -ClassName Win32_OperatingSystem).LastBootUpTime
                $logText = Get-Content -LiteralPath $logPath -Raw -Encoding UTF8
                $audit = Test-LoaderLog -Text $logText -LogTimestamp $item.LastWriteTime -BootTimestamp $bootTime -RequireAdaThreeGates
                $loaderLogPassed = [bool]$audit.Passed
                $loaderLogVersion = [string]$audit.Version
                $loaderLogFamily = [string]$audit.Family
                if ($audit.Passed) {
                    $isTu11xLog = ($audit.Family -eq 'tu11x') -or ($audit.PSObject.Properties.Match('IsTu11x').Count -gt 0 -and [bool]$audit.IsTu11x)
                    $isTuringLog = ($audit.Family -eq 'turing') -or ($audit.PSObject.Properties.Match('IsTuring').Count -gt 0 -and [bool]$audit.IsTuring)
                    $isAmpereLog = ($audit.Family -eq 'ga102') -or ($audit.PSObject.Properties.Match('IsAmpere').Count -gt 0 -and [bool]$audit.IsAmpere)
                    if ($isTu11xLog) {
                        $loaderLogSummary = "PASS ($($audit.Version), TU11x)"
                    } elseif ($isTuringLog) {
                        $loaderLogSummary = "PASS ($($audit.Version), Turing)"
                    } elseif ($isAmpereLog) {
                        $loaderLogSummary = "PASS ($($audit.Version), Ampere)"
                    } else {
                        $loaderLogSummary = "PASS ($($audit.Version))"
                    }
                } else {
                    $loaderLogSummary = "STALE/FAIL ($($audit.FailureReasons[0]))"
                }
            }
        } catch {}
    }

    $taskInfo = Get-GpuUlAutoTaskStatus
    $liveGpuName = ''
    $liveDriver = ''
    $nvsmi = Get-Command nvidia-smi.exe -ErrorAction SilentlyContinue
    if ($nvsmi) {
        $lines = @(& $nvsmi.Source --query-gpu=name,driver_version --format=csv,noheader 2>&1)
        if ($lines.Count -gt 0 -and $lines[0] -match '^([^,]+),\s*(.+)$') {
            $liveGpuName = $matches[1].Trim()
            $liveDriver = $matches[2].Trim()
        }
    }

    $liveCudaSMs = 0
    $liveCudaCores = 0
    $liveComputeMajor = 0
    $liveComputeMinor = 0
    $raceActive = $false
    try {
        $raceActive = Test-Path -LiteralPath (Get-OvrRaceMarkerPath -LogDir (Join-Path ([string]$cfg.workRoot) 'logs')) -PathType Leaf
    } catch {}
    if ($IncludeFastCuda -and -not $raceActive) {
        try {
            $c = Invoke-CudaSmVerify -BlocksPerSm 4 -ThreadsPerBlock 64 -Iterations 16
            if ($c -and $c.SmCount -gt 0) {
                $liveCudaSMs = [int]$c.SmCount
                $liveCudaCores = [int]$c.CudaCores
                $liveComputeMajor = [int]$c.ComputeMajor
                $liveComputeMinor = [int]$c.ComputeMinor
                if (-not $liveGpuName) { $liveGpuName = [string]$c.DeviceName }
            }
        } catch {}
    }

    $famHintDie = ''
    $famHintFamily = ''
    switch ($loaderLogFamily) {
        'ad102'  { $famHintDie = 'AD102'; $famHintFamily = 'ad10x' }
        'ga102'  { $famHintDie = 'GA102'; $famHintFamily = 'ga10x' }
        'tu11x'  { $famHintFamily = 'tu11x' }
        'turing' { $famHintFamily = 'tu10x' }
    }
    $gpuClass = Get-NvidiaGpuFamilyClass `
        -DeviceId ([string]$cfg.targetDeviceId) `
        -GpuName $liveGpuName `
        -ComputeMajor $liveComputeMajor `
        -ComputeMinor $liveComputeMinor
    if ($gpuClass.FamilyClass -eq 'unknown' -and ($famHintDie -or $famHintFamily)) {
        $gpuClass = Get-NvidiaGpuFamilyClass -DieName $famHintDie -GpuFamily $famHintFamily
    }

    return [pscustomobject]@{
        ConfigPath          = $effConfigPath
        ConfigPresent       = $configPresent
        RepoRoot            = $RepoRoot
        WorkRoot            = [string]$cfg.workRoot
        TargetDrive         = [string]$cfg.targetDrive
        TargetDeviceId      = [string]$cfg.targetDeviceId
        ExpectedUnlockedSMs = [int]$cfg.expectedUnlockedSMs
        AutoRunSeconds      = [int]$cfg.autoRunSeconds
        IsAdmin             = (Test-IsAdministrator)
        GpuFamilyClass      = [string]$gpuClass.FamilyClass
        IsTuringGpu         = [bool]$gpuClass.IsTuring
        IsAmpereGpu         = [bool]$gpuClass.IsAmpere
        IsAdaGpu            = [bool]$gpuClass.IsAda
        IsPascalGpu         = [bool]$gpuClass.IsPascal
        IsReadOnlyGpu       = [bool]$gpuClass.IsReadOnly
        NeedsOsOvr          = [bool]$gpuClass.NeedsOsOvr
        SecureBoot          = $sb
        ActiveRelease       = $activeRelease
        SsdiagName          = $ssdiagName
        TargetEfiExists     = $targetEfiExists
        TargetEfiSigner     = $targetEfiSigner
        TargetEfiSha256     = $targetEfiSha
        LoaderLogExists     = $loaderLogExists
        LoaderLogPassed     = $loaderLogPassed
        LoaderLogVersion    = $loaderLogVersion
        LoaderLogFamily     = $loaderLogFamily
        LoaderLogSummary    = $loaderLogSummary
        AutoTaskInstalled   = [bool]$taskInfo.Installed
        AutoTaskState       = [string]$taskInfo.State
        LiveGpuName         = $liveGpuName
        LiveDriverVersion   = $liveDriver
        LiveCudaSMs         = $liveCudaSMs
        LiveCudaCores       = $liveCudaCores
    }
}

function Get-GpuUlI18nCatalog {
    param([string]$LibDir = '')
    if (-not $LibDir) {
        $LibDir = Split-Path -Parent $PSCommandPath
    }
    $path = Join-Path $LibDir 'i18n.json'
    if (-not (Test-Path -LiteralPath $path -PathType Leaf)) {
        throw "Localization catalog missing: $path"
    }
    return ((Get-Content -LiteralPath $path -Raw -Encoding UTF8) | ConvertFrom-Json)
}

function Resolve-OneClickPlan {
    param(
        [Parameter(Mandatory = $true)]
        $Snapshot
    )

    $i18n = (Get-GpuUlI18nCatalog).stages
    $isReadOnly = [bool]($Snapshot.PSObject.Properties.Match('IsReadOnlyGpu').Count -gt 0 -and $Snapshot.IsReadOnlyGpu)
    $isTuring = [bool]($Snapshot.PSObject.Properties.Match('IsTuringGpu').Count -gt 0 -and $Snapshot.IsTuringGpu)
    $isAmpere = [bool]($Snapshot.PSObject.Properties.Match('IsAmpereGpu').Count -gt 0 -and $Snapshot.IsAmpereGpu)

    if ($isReadOnly) {
        $s = $i18n.ReadOnlyScanOnly
        return [pscustomobject]@{
            Stage         = 'ReadOnlyScanOnly'
            TitleEn       = $s.TitleEn
            TitleZh       = $s.TitleZh
            DetailEn      = $s.DetailEn
            DetailZh      = $s.DetailZh
            ButtonEn      = $s.ButtonEn
            ButtonZh      = $s.ButtonZh
            RequiresAdmin = $true
        }
    }

    if (-not $Snapshot.ConfigPresent -or -not $Snapshot.TargetDrive) {
        $s = $i18n.InitConfig
        return [pscustomobject]@{
            Stage         = 'InitConfig'
            TitleEn       = $s.TitleEn
            TitleZh       = $s.TitleZh
            DetailEn      = $s.DetailEn
            DetailZh      = $s.DetailZh
            ButtonEn      = $s.ButtonEn
            ButtonZh      = $s.ButtonZh
            RequiresAdmin = $false
        }
    }

    if (-not $Snapshot.ActiveRelease -or -not $Snapshot.TargetEfiExists) {
        $s = $i18n.SyncAndDeploy
        return [pscustomobject]@{
            Stage         = 'SyncAndDeploy'
            TitleEn       = $s.TitleEn
            TitleZh       = $s.TitleZh
            DetailEn      = $s.DetailEn
            DetailZh      = $s.DetailZh
            ButtonEn      = $s.ButtonEn
            ButtonZh      = $s.ButtonZh
            RequiresAdmin = $false
        }
    }

    $uefiOnlyUnlock = ($isTuring -or $isAmpere)

    if ($Snapshot.LoaderLogPassed) {
        if ($uefiOnlyUnlock -or ($Snapshot.ExpectedUnlockedSMs -gt 0 -and $Snapshot.LiveCudaSMs -ge $Snapshot.ExpectedUnlockedSMs)) {
            $s = $i18n.AlreadyUnlocked
            $noCudaEn = if ($isAmpere -and $s.PSObject.Properties.Match('TitleEnNoCudaAmpere').Count -gt 0) { $s.TitleEnNoCudaAmpere } else { $s.TitleEnNoCuda }
            $noCudaZh = if ($isAmpere -and $s.PSObject.Properties.Match('TitleZhNoCudaAmpere').Count -gt 0) { $s.TitleZhNoCudaAmpere } else { $s.TitleZhNoCuda }
            $titleEn = if ($Snapshot.LiveCudaSMs -gt 0) { ($s.TitleEnFmt -f $Snapshot.LiveCudaSMs, $Snapshot.LiveCudaCores) } else { $noCudaEn }
            $titleZh = if ($Snapshot.LiveCudaSMs -gt 0) { ($s.TitleZhFmt -f $Snapshot.LiveCudaSMs, $Snapshot.LiveCudaCores) } else { $noCudaZh }
            $detEn = if ($uefiOnlyUnlock) {
                if ($s.PSObject.Properties.Match('DetailEnUefiDone').Count -gt 0) { $s.DetailEnUefiDone } else { $s.DetailEnTuring }
            } else {
                $s.DetailEn
            }
            $detZh = if ($uefiOnlyUnlock) {
                if ($s.PSObject.Properties.Match('DetailZhUefiDone').Count -gt 0) { $s.DetailZhUefiDone } else { $s.DetailZhTuring }
            } else {
                $s.DetailZh
            }
            return [pscustomobject]@{
                Stage         = 'AlreadyUnlocked'
                TitleEn       = $titleEn
                TitleZh       = $titleZh
                DetailEn      = $detEn
                DetailZh      = $detZh
                ButtonEn      = $s.ButtonEn
                ButtonZh      = $s.ButtonZh
                RequiresAdmin = $false
            }
        }

        $s = $i18n.UnlockNow
        return [pscustomobject]@{
            Stage         = 'UnlockNow'
            TitleEn       = $s.TitleEn
            TitleZh       = $s.TitleZh
            DetailEn      = $s.DetailEn
            DetailZh      = $s.DetailZh
            ButtonEn      = $s.ButtonEn
            ButtonZh      = $s.ButtonZh
            RequiresAdmin = $true
        }
    }

    $s = $i18n.RebootToUnlock
    $rebDetEn = if ($uefiOnlyUnlock) {
        if ($s.PSObject.Properties.Match('DetailEnNoAutoTask').Count -gt 0) { $s.DetailEnNoAutoTask } else { $s.DetailEnTuring }
    } else {
        $s.DetailEn
    }
    $rebDetZh = if ($uefiOnlyUnlock) {
        if ($s.PSObject.Properties.Match('DetailZhNoAutoTask').Count -gt 0) { $s.DetailZhNoAutoTask } else { $s.DetailZhTuring }
    } else {
        $s.DetailZh
    }
    return [pscustomobject]@{
        Stage         = 'RebootToUnlock'
        TitleEn       = $s.TitleEn
        TitleZh       = $s.TitleZh
        DetailEn      = $rebDetEn
        DetailZh      = $rebDetZh
        ButtonEn      = $s.ButtonEn
        ButtonZh      = $s.ButtonZh
        RequiresAdmin = $true
    }
}

function Set-ShortcutRunAsFlag {
    param(
        [Parameter(Mandatory = $true)]
        [string]$LnkPath
    )
    $bytes = [IO.File]::ReadAllBytes($LnkPath)
    if ($bytes.Length -lt 0x16) {
        throw "Shortcut file too short to patch RunAs flag: $LnkPath"
    }
    # Official Shell Link Header LinkFlags byte at offset 0x15: bit 5 (0x20) = RunAsUser
    $bytes[0x15] = ($bytes[0x15] -bor 0x20)
    [IO.File]::WriteAllBytes($LnkPath, $bytes)
}

function Install-GpuUlDesktopShortcuts {
    param(
        [Parameter(Mandatory = $true)]
        [string]$RepoRoot,
        [string]$OutDir = ''
    )

    if (-not $OutDir) {
        $OutDir = [Environment]::GetFolderPath('Desktop')
    }
    New-Item -ItemType Directory -Force -Path $OutDir | Out-Null

    $guiScript = Join-Path $RepoRoot 'gpu-ul-gui.ps1'
    $cliScript = Join-Path $RepoRoot 'gpu-ul.ps1'
    if (-not (Test-Path -LiteralPath $guiScript -PathType Leaf)) {
        throw "GUI script not found: $guiScript"
    }
    if (-not (Test-Path -LiteralPath $cliScript -PathType Leaf)) {
        throw "CLI script not found: $cliScript"
    }

    $wsh = New-Object -ComObject WScript.Shell
    $created = @()

    # 1. GUI Console shortcut (launches non-elevated; elevates on demand)
    $consoleLnk = Join-Path $OutDir 'GPU-UL Console.lnk'
    $s1 = $wsh.CreateShortcut($consoleLnk)
    $s1.TargetPath = 'powershell.exe'
    $s1.Arguments = "-NoProfile -ExecutionPolicy Bypass -WindowStyle Hidden -File `"$guiScript`""
    $s1.WorkingDirectory = $RepoRoot
    $s1.IconLocation = 'shell32.dll,21'
    $s1.Description = 'GPU-UL Visual Control Panel (Status, One-Click Unlock, Upgrade, CUDA Verify)'
    $s1.Save()
    $created += [pscustomobject]@{
        Name  = 'GPU-UL Console.lnk'
        Path  = $consoleLnk
        RunAs = $false
    }

    # 2. One-Click Reboot to Unlock shortcut (UAC RunAs enabled)
    $rebootLnk = Join-Path $OutDir 'GPU-UL One-Click Reboot Unlock.lnk'
    $s2 = $wsh.CreateShortcut($rebootLnk)
    $s2.TargetPath = 'powershell.exe'
    $s2.Arguments = "-NoProfile -ExecutionPolicy Bypass -File `"$cliScript`" oneclick -RebootUnlock -ConfirmPrompt"
    $s2.WorkingDirectory = $RepoRoot
    $s2.IconLocation = 'shell32.dll,238'
    $s2.Description = 'GPU-UL One-Click UEFI BootNext Reboot to Unlock (auto-ensures AutoTask; preserves permanent BootOrder)'
    $s2.Save()
    Set-ShortcutRunAsFlag -LnkPath $rebootLnk
    $created += [pscustomobject]@{
        Name  = 'GPU-UL One-Click Reboot Unlock.lnk'
        Path  = $rebootLnk
        RunAs = $true
    }

    return ,$created
}

function Remove-GpuUlDesktopShortcuts {
    param(
        [string]$OutDir = ''
    )
    if (-not $OutDir) {
        $OutDir = [Environment]::GetFolderPath('Desktop')
    }
    $removed = @()
    foreach ($name in @('GPU-UL Console.lnk', 'GPU-UL One-Click Reboot Unlock.lnk')) {
        $p = Join-Path $OutDir $name
        if (Test-Path -LiteralPath $p -PathType Leaf) {
            Remove-Item -LiteralPath $p -Force
            $removed += $p
        }
    }
    return ,$removed
}

function Set-GpuUlAutoRunConfig {
    param(
        [Parameter(Mandatory = $true)]
        [string]$ConfigPath,
        [Parameter(Mandatory = $true)]
        [int]$AutoRunSeconds
    )
    if ($AutoRunSeconds -lt 0 -or $AutoRunSeconds -gt 30) {
        throw "AutoRunSeconds must be in range 0..30 (got $AutoRunSeconds)."
    }
    if (-not (Test-Path -LiteralPath $ConfigPath -PathType Leaf)) {
        throw "Config file not found: $ConfigPath (run setup first)."
    }
    $obj = (Get-Content -LiteralPath $ConfigPath -Raw -Encoding UTF8) | ConvertFrom-Json
    if ($obj.PSObject.Properties.Match('autoRunSeconds').Count -gt 0) {
        $obj.autoRunSeconds = $AutoRunSeconds
    } else {
        $obj | Add-Member -MemberType NoteProperty -Name 'autoRunSeconds' -Value $AutoRunSeconds
    }
    [void](Save-GpuUlLocalConfig -Path $ConfigPath -ConfigObject $obj)
    return $AutoRunSeconds
}

function Initialize-GpuUlAsyncProcessRunner {
    if ('GpuUl.AsyncProcessRunner' -as [type]) {
        return
    }

    $csharp = @'
using System;
using System.Collections.Concurrent;
using System.Diagnostics;

namespace GpuUl
{
    public sealed class AsyncProcessRunner : IDisposable
    {
        private Process _proc;
        public ConcurrentQueue<string> Lines { get; private set; }
        public bool HasExited { get { return _proc == null || _proc.HasExited; } }
        public int ExitCode { get { return (_proc != null && _proc.HasExited) ? _proc.ExitCode : -1; } }

        public AsyncProcessRunner()
        {
            Lines = new ConcurrentQueue<string>();
        }

        public void Start(string fileName, string arguments, string workingDirectory)
        {
            ProcessStartInfo psi = new ProcessStartInfo();
            psi.FileName = fileName;
            psi.Arguments = arguments;
            psi.WorkingDirectory = workingDirectory;
            psi.UseShellExecute = false;
            psi.CreateNoWindow = true;
            psi.RedirectStandardOutput = true;
            psi.RedirectStandardError = true;
            psi.RedirectStandardInput = true;

            _proc = new Process();
            _proc.StartInfo = psi;
            _proc.OutputDataReceived += OnOutput;
            _proc.ErrorDataReceived += OnError;
            _proc.Start();
            try { _proc.StandardInput.Close(); } catch { }
            _proc.BeginOutputReadLine();
            _proc.BeginErrorReadLine();
        }

        private void OnOutput(object sender, DataReceivedEventArgs e)
        {
            if (e.Data != null) Lines.Enqueue(e.Data);
        }

        private void OnError(object sender, DataReceivedEventArgs e)
        {
            if (e.Data != null) Lines.Enqueue("[ERR] " + e.Data);
        }

        public bool WaitForExitDrain(int timeoutMs)
        {
            if (_proc == null) return true;
            if (_proc.WaitForExit(timeoutMs))
            {
                _proc.WaitForExit();
                return true;
            }
            return false;
        }

        public void Cancel()
        {
            try
            {
                if (_proc != null && !_proc.HasExited)
                {
                    int pid = _proc.Id;
                    try
                    {
                        ProcessStartInfo tk = new ProcessStartInfo();
                        tk.FileName = "taskkill.exe";
                        tk.Arguments = "/PID " + pid + " /T /F";
                        tk.UseShellExecute = false;
                        tk.CreateNoWindow = true;
                        using (Process killer = Process.Start(tk))
                        {
                            if (killer != null) killer.WaitForExit(3000);
                        }
                    }
                    catch { }
                    try
                    {
                        if (!_proc.HasExited) _proc.Kill();
                    }
                    catch { }
                }
            }
            catch { }
        }

        public void Dispose()
        {
            if (_proc != null)
            {
                try { _proc.Dispose(); } catch { }
                _proc = null;
            }
        }
    }
}
'@

    Add-Type -TypeDefinition $csharp -Language CSharp
}

function New-GpuUlAsyncProcessRunner {
    Initialize-GpuUlAsyncProcessRunner
    return (New-Object GpuUl.AsyncProcessRunner)
}

