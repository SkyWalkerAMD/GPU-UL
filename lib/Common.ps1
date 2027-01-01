#requires -Version 5.1
# Common.ps1 - Shared configuration, SHA-256, privilege, and per-boot anti-retry helpers.

function Get-GpuUlDefaultConfig {
    return [pscustomobject]@{
        workRoot             = ''
        targetDrive          = ''
        family               = 'localhost'
        releaseChannel       = 'prerelease'
        pinnedTag            = ''
        targetDeviceId       = ''
        targetGpcs           = @()
        expectedUnlockedSMs  = 0
        secureBootRoute      = 'A'
        certSubject          = ''
        certThumbprint       = ''
        autoRunSeconds       = 0
        disableQuadro        = $false
        fixBlankStartMenu    = $true
        bootNextMatchHint    = 'NVUNLOCK'
        autoTaskDelaySeconds = 8
    }
}

function Get-GpuUlConfig {
    param(
        [Parameter(Mandatory = $true)]
        [string]$RepoRoot,
        [string]$ConfigPath = '',
        [string]$WorkRootOverride = ''
    )

    $cfg = Get-GpuUlDefaultConfig
    $candidates = @()
    if ($ConfigPath) {
        $candidates += $ConfigPath
    } else {
        $candidates += (Join-Path $RepoRoot 'config.local.json')
    }

    foreach ($p in $candidates) {
        if ($p -and (Test-Path -LiteralPath $p -PathType Leaf)) {
            $raw = Get-Content -LiteralPath $p -Raw -Encoding UTF8
            $obj = $raw | ConvertFrom-Json
            foreach ($prop in $obj.PSObject.Properties) {
                if ($cfg.PSObject.Properties.Match($prop.Name).Count -gt 0) {
                    $cfg.($prop.Name) = $prop.Value
                }
            }
        }
    }

    if ($WorkRootOverride) {
        $cfg.workRoot = $WorkRootOverride
    } elseif ($env:GPU_UL_WORK_ROOT) {
        $cfg.workRoot = $env:GPU_UL_WORK_ROOT
    } elseif (-not $cfg.workRoot) {
        $cfg.workRoot = Join-Path $RepoRoot 'work'
    }

    return $cfg
}

function Test-NvidiaTuringGpu {
    param(
        [string]$DeviceId = '',
        [string]$DieName = '',
        [string]$GpuName = '',
        [string]$GpuFamily = '',
        [int]$ComputeMajor = 0,
        [int]$ComputeMinor = 0
    )

    if ($ComputeMajor -eq 7 -and $ComputeMinor -eq 5) { return $true }
    if ($DieName -match '^TU1[01]') { return $true }
    if ($GpuFamily -match '^tu1[01]x') { return $true }
    if ($DeviceId -match '^(?:10de:)?([0-9a-fA-F]{4})$') {
        $dev = [Convert]::ToInt32($matches[1], 16)
        if (($dev -ge 0x1E02 -and $dev -le 0x1FFF) -or ($dev -ge 0x2182 -and $dev -le 0x21D1)) {
            return $true
        }
    }
    if ($GpuName -match '(?i)\b(RTX\s*20\d0|GTX\s*16\d0|Quadro\s*RTX\s*[34568]000|TITAN\s*RTX|Tesla\s*T4|CMP\s*[345]0HX)\b') {
        return $true
    }
    return $false
}

function Get-OvrRaceMarkerPath {
    param(
        [Parameter(Mandatory = $true)]
        [string]$LogDir
    )
    # Present only while the timing-critical Ada OVR race runs; GUI telemetry and CUDA probes back off.
    return (Join-Path $LogDir 'ovr-race.inprogress')
}

function Test-IsAdministrator {
    $identity = [Security.Principal.WindowsIdentity]::GetCurrent()
    $principal = New-Object Security.Principal.WindowsPrincipal($identity)
    return $principal.IsInRole([Security.Principal.WindowsBuiltInRole]::Administrator)
}

function Assert-Administrator {
    param([string]$ActionName = 'this operation')
    if (-not (Test-IsAdministrator)) {
        throw "Administrator privileges are required for $ActionName. Please run in an elevated PowerShell window."
    }
}

function Get-FileSha256Lower {
    param(
        [Parameter(Mandatory = $true)]
        [string]$Path,
        [int]$MaxRetries = 6
    )
    if (-not (Test-Path -LiteralPath $Path -PathType Leaf)) {
        throw "File not found for SHA-256 verification: $Path"
    }

    $lastErr = $null
    for ($attempt = 1; $attempt -le $MaxRetries; $attempt++) {
        $fs = $null
        $sha = $null
        try {
            $share = [System.IO.FileShare]::ReadWrite -bor [System.IO.FileShare]::Delete
            $fs = New-Object System.IO.FileStream($Path, [System.IO.FileMode]::Open, [System.IO.FileAccess]::Read, $share)
            $sha = [System.Security.Cryptography.SHA256]::Create()
            $hashBytes = $sha.ComputeHash($fs)
            return ([BitConverter]::ToString($hashBytes) -replace '-', '').ToLowerInvariant()
        } catch [System.IO.IOException] {
            $lastErr = $_
            if ($attempt -lt $MaxRetries) {
                Start-Sleep -Milliseconds (250 * $attempt)
            }
        } finally {
            if ($null -ne $sha) { $sha.Dispose() }
            if ($null -ne $fs) { $fs.Dispose() }
        }
    }

    throw ("Unable to read '$Path' after $MaxRetries attempts (file locked by another process, e.g. leftover curl.exe, archive viewer, or antivirus scan): " + $lastErr.Exception.Message)
}

function Assert-FileSha256 {
    param(
        [Parameter(Mandatory = $true)]
        [string]$Path,
        [Parameter(Mandatory = $true)]
        [string]$ExpectedSha256
    )
    $expected = $ExpectedSha256.Trim().ToLowerInvariant()
    if ($expected -notmatch '^[0-9a-f]{64}$') {
        throw "Invalid expected SHA-256 format: $ExpectedSha256"
    }
    $actual = Get-FileSha256Lower -Path $Path
    if ($actual -ne $expected) {
        throw "SHA-256 mismatch for '$Path': expected=$expected actual=$actual"
    }
    return $actual
}

function Write-Utf8NoBom {
    param(
        [Parameter(Mandatory = $true)]
        [string]$Path,
        [Parameter(Mandatory = $true)]
        [string]$Content
    )
    $parent = Split-Path -Parent $Path
    if ($parent -and -not (Test-Path -LiteralPath $parent)) {
        New-Item -ItemType Directory -Force -Path $parent | Out-Null
    }
    $utf8NoBom = New-Object System.Text.UTF8Encoding($false)
    [IO.File]::WriteAllText($Path, $Content, $utf8NoBom)
}

function Normalize-DriveLetter {
    param(
        [Parameter(Mandatory = $true)]
        [string]$Drive
    )
    $letter = $Drive.Trim().TrimEnd('\').TrimEnd(':').ToUpperInvariant()
    if ($letter -notmatch '^[A-Z]$') {
        throw "Invalid drive letter '$Drive' (expected a single drive letter such as Z: or G:)."
    }
    return $letter
}

function Get-CurrentBootId {
    $os = Get-CimInstance -ClassName Win32_OperatingSystem
    $dt = $os.LastBootUpTime
    if ($dt -is [DateTime]) {
        return $dt.ToUniversalTime().ToString('yyyyMMddHHmmss')
    }
    return ([DateTime]::Parse([string]$dt)).ToUniversalTime().ToString('yyyyMMddHHmmss')
}

function Get-BootLockPath {
    param(
        [Parameter(Mandatory = $true)]
        [string]$LogDir,
        [Parameter(Mandatory = $true)]
        [string]$BootId
    )
    return (Join-Path $LogDir ("ovr-boot-lock-$BootId.json"))
}

function Test-BootLockPresent {
    param(
        [Parameter(Mandatory = $true)]
        [string]$LogDir,
        [Parameter(Mandatory = $true)]
        [string]$BootId
    )
    $lockPath = Get-BootLockPath -LogDir $LogDir -BootId $BootId
    return (Test-Path -LiteralPath $lockPath -PathType Leaf)
}

function New-BootLock {
    param(
        [Parameter(Mandatory = $true)]
        [string]$LogDir,
        [Parameter(Mandatory = $true)]
        [string]$BootId,
        [string]$DeviceId = '',
        [string]$Status = 'IN_PROGRESS',
        [string]$Detail = ''
    )
    if (-not (Test-Path -LiteralPath $LogDir)) {
        New-Item -ItemType Directory -Force -Path $LogDir | Out-Null
    }
    $lockPath = Get-BootLockPath -LogDir $LogDir -BootId $BootId
    $payload = [ordered]@{
        bootId    = $BootId
        deviceId  = $DeviceId
        status    = $Status
        detail    = $Detail
        timestamp = (Get-Date).ToString('o')
    } | ConvertTo-Json -Depth 4
    Write-Utf8NoBom -Path $lockPath -Content ($payload + "`n")
    return $lockPath
}

function Get-LatestReleaseDir {
    param(
        [Parameter(Mandatory = $true)]
        [string]$WorkRoot,
        [string]$Tag = ''
    )
    if ($Tag) {
        $exact = Join-Path $WorkRoot $Tag
        if (-not (Test-Path -LiteralPath $exact -PathType Container)) {
            throw "Release directory not found for tag '$Tag': $exact (run 'gpu-ul.ps1 sync -Tag $Tag' first)."
        }
        return $exact
    }

    $statePath = Join-Path $WorkRoot 'active-release.json'
    if (Test-Path -LiteralPath $statePath -PathType Leaf) {
        $state = (Get-Content -LiteralPath $statePath -Raw -Encoding UTF8) | ConvertFrom-Json
        if ($state.tag) {
            $dir = Join-Path $WorkRoot $state.tag
            if (Test-Path -LiteralPath $dir -PathType Container) {
                return $dir
            }
        }
    }

    $dirs = @(Get-ChildItem -LiteralPath $WorkRoot -Directory -ErrorAction SilentlyContinue |
        Where-Object { $_.Name -match '^v[0-9]+\.' } |
        Sort-Object LastWriteTime -Descending)
    if ($dirs.Count -gt 0) {
        return $dirs[0].FullName
    }
    throw "No synced nv-uefi-unlocker release found under '$WorkRoot'. Run 'gpu-ul.ps1 sync' first."
}

function Find-SsdiagExecutable {
    param(
        [Parameter(Mandatory = $true)]
        [string]$WorkRoot,
        [string]$Tag = ''
    )
    $searchDirs = @()
    try {
        $searchDirs += (Get-LatestReleaseDir -WorkRoot $WorkRoot -Tag $Tag)
    } catch {}

    if (Test-Path -LiteralPath $WorkRoot -PathType Container) {
        $extra = Get-ChildItem -LiteralPath $WorkRoot -Directory -ErrorAction SilentlyContinue |
            Where-Object { $_.Name -match '^v[0-9]+\.' } |
            Sort-Object LastWriteTime -Descending |
            ForEach-Object { $_.FullName }
        foreach ($d in $extra) {
            if ($searchDirs -notcontains $d) { $searchDirs += $d }
        }
    }

    foreach ($d in $searchDirs) {
        $exe = Get-ChildItem -LiteralPath $d -Filter 'ssdiag-x86_64-windows-*.exe' -File -ErrorAction SilentlyContinue |
            Sort-Object Name -Descending |
            Select-Object -First 1
        if ($exe) {
            $sumsFile = Get-ChildItem -LiteralPath $d -Filter 'SHA256SUMS.*' -File -ErrorAction SilentlyContinue | Select-Object -First 1
            $expectedSha = ''
            if ($sumsFile) {
                foreach ($line in (Get-Content -LiteralPath $sumsFile.FullName)) {
                    if ($line -match '^([0-9a-fA-F]{64})\s+\*?(.+)$') {
                        if ($matches[2].Trim() -eq $exe.Name) {
                            $expectedSha = $matches[1].ToLowerInvariant()
                            break
                        }
                    }
                }
            }
            return [pscustomobject]@{
                Path           = $exe.FullName
                Name           = $exe.Name
                ReleaseDir     = $d
                ExpectedSha256 = $expectedSha
            }
        }
    }

    throw "No ssdiag-x86_64-windows-*.exe found under '$WorkRoot'. Run 'gpu-ul.ps1 sync' first."
}
