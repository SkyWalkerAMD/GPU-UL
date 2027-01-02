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
        ga102Payload         = 'default'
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

function Get-GpuUlVersionSortKey {
    param(
        [string]$Text = ''
    )

    if ([string]::IsNullOrWhiteSpace($Text)) {
        return '0.'
    }

    $clean = $Text.Trim() -replace '(?i)(?:\.tar\.gz|\.(?:exe|zip|tgz|7z|bin|efi|txt|asc|sig|sha256))$', ''
    $m = [regex]::Match($clean, '(?i)(?:^|[^0-9])v?(\d+)\.(\d+)\.(\d+)(?:\.(\d+))?(?:-([0-9a-zA-Z][0-9a-zA-Z._-]*))?')
    if (-not $m.Success) {
        $m = [regex]::Match($clean, '(?i)(?:^|[^0-9])v?(\d+)\.(\d+)(?:-([0-9a-zA-Z][0-9a-zA-Z._-]*))?')
        if (-not $m.Success) {
            return ('0.' + $clean.ToLowerInvariant())
        }
        $majRaw = $m.Groups[1].Value
        $minRaw = $m.Groups[2].Value
        $patRaw = '0'
        $revRaw = '0'
        $suffix = if ($m.Groups[3].Success) { $m.Groups[3].Value } else { '' }
    } else {
        $majRaw = $m.Groups[1].Value
        $minRaw = $m.Groups[2].Value
        $patRaw = $m.Groups[3].Value
        $revRaw = if ($m.Groups[4].Success) { $m.Groups[4].Value } else { '0' }
        $suffix = if ($m.Groups[5].Success) { $m.Groups[5].Value } else { '' }
    }

    $normSeg = {
        param([string]$v)
        $t = $v.TrimStart('0')
        if (-not $t) { $t = '0' }
        return $t.PadLeft(10, '0')
    }

    $coreKey = "1.$(& $normSeg $majRaw).$(& $normSeg $minRaw).$(& $normSeg $patRaw).$(& $normSeg $revRaw)"
    $sufLower = $suffix.ToLowerInvariant()
    if (-not $sufLower) {
        return ($coreKey + '.1')
    }

    $tokens = New-Object System.Collections.Generic.List[string]
    foreach ($tm in [regex]::Matches($sufLower, '([a-z]+|[0-9]+)')) {
        $val = $tm.Value
        if ($val -match '^[0-9]+$') {
            $trimNum = $val.TrimStart('0')
            if (-not $trimNum) { $trimNum = '0' }
            $tokens.Add($trimNum.PadLeft(16, '0'))
        } else {
            $tokens.Add($val)
        }
    }
    $tokKey = ($tokens.ToArray() -join '.')

    if ($sufLower -match '^(?:fix|hotfix|patch)' -or $sufLower -match '^p(?:[0-9._-]|$)') {
        return ($coreKey + '.2.' + $tokKey)
    }

    $preRank = 0
    if ($sufLower -match '^rc') { $preRank = 5 }
    elseif ($sufLower -match '^pre') { $preRank = 4 }
    elseif ($sufLower -match '^beta') { $preRank = 3 }
    elseif ($sufLower -match '^alpha') { $preRank = 2 }
    elseif ($sufLower -match '^dev') { $preRank = 1 }

    return ("{0}.0.{1}.{2}" -f $coreKey, $preRank, $tokKey)
}

function Compare-GpuUlVersionTag {
    param(
        [string]$A = '',
        [string]$B = ''
    )

    $ka = Get-GpuUlVersionSortKey -Text $A
    $kb = Get-GpuUlVersionSortKey -Text $B
    $cmp = [StringComparer]::Ordinal.Compare($ka, $kb)
    if ($cmp -lt 0) { return -1 }
    if ($cmp -gt 0) { return 1 }
    return 0
}

function Test-NvidiaPascalGpu {
    param(
        [string]$DeviceId = '',
        [string]$DieName = '',
        [string]$GpuName = '',
        [string]$GpuFamily = '',
        [int]$ComputeMajor = 0,
        [int]$ComputeMinor = 0
    )

    if ($ComputeMajor -eq 6) { return $true }
    if ($DieName -match '^GP10[024678]') { return $true }
    if ($GpuFamily -match '^(pascal|gp10x)') { return $true }
    if ($DeviceId -match '^(?:(?:0x)|(?:10de:))?([0-9a-fA-F]{4})$') {
        $dev = [Convert]::ToInt32($matches[1], 16)
        if (($dev -ge 0x15F7 -and $dev -le 0x15F9) -or ($dev -ge 0x1B00 -and $dev -le 0x1DFF)) {
            return $true
        }
    }
    if ($GpuName -match '(?i)\b(?:GTX\s*10\d0|GT\s*1030|TITAN\s*Xp|TITAN\s*X(?=\s|$)|Quadro\s*(?:GP100|P\d{3,4})|Tesla\s*P\d+|P10[246]-|MX[123]\d0)\b') {
        return $true
    }
    return $false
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

function Get-NvidiaGpuFamilyClass {
    param(
        [string]$DeviceId = '',
        [string]$DieName = '',
        [string]$GpuName = '',
        [string]$GpuFamily = '',
        [int]$ComputeMajor = 0,
        [int]$ComputeMinor = 0
    )

    $hasDevId = $false
    $devNum = 0
    if ($DeviceId -match '^(?:(?:0x)|(?:10de:))?([0-9a-fA-F]{4})$') {
        $hasDevId = $true
        $devNum = [Convert]::ToInt32($matches[1], 16)
    }

    $isTu11xDevId = $hasDevId -and (($devNum -ge 0x1F81 -and $devNum -le 0x1FFF) -or ($devNum -ge 0x2182 -and $devNum -le 0x21D1))
    $isTu11xHint = $isTu11xDevId -or ($DieName -match '^TU11') -or ($GpuFamily -match '(?i)\btu11\w*\b') -or ($GpuName -match '(?i)\b(?:GTX\s*16\d0|CMP\s*30HX)\b')

    $familyClass = ''

    # 1. Compute capability priority
    if ($ComputeMajor -gt 0) {
        if ($ComputeMajor -eq 5) { $familyClass = 'maxwell' }
        elseif ($ComputeMajor -eq 6) { $familyClass = 'pascal' }
        elseif ($ComputeMajor -eq 7 -and ($ComputeMinor -eq 0 -or $ComputeMinor -eq 2)) { $familyClass = 'volta' }
        elseif ($ComputeMajor -eq 7 -and $ComputeMinor -eq 5) {
            if ($isTu11xHint) { $familyClass = 'turing-tu11x' } else { $familyClass = 'turing-tu10x' }
        }
        elseif ($ComputeMajor -eq 8 -and ($ComputeMinor -eq 0 -or $ComputeMinor -eq 6 -or $ComputeMinor -eq 7)) { $familyClass = 'ampere' }
        elseif ($ComputeMajor -eq 8 -and $ComputeMinor -eq 9) { $familyClass = 'ada' }
        elseif ($ComputeMajor -eq 9) { $familyClass = 'hopper' }
        elseif ($ComputeMajor -ge 10) { $familyClass = 'blackwell' }
    }

    # 2. DieName / GpuFamily priority
    if (-not $familyClass) {
        $dieFam = ("$DieName $GpuFamily").Trim()
        if ($dieFam) {
            if ($dieFam -match '(?i)\b(?:AD10\w|ad10x|ada)\b') { $familyClass = 'ada' }
            elseif ($dieFam -match '(?i)\b(?:GA10\w|ga10x|ga102|ampere)\b') { $familyClass = 'ampere' }
            elseif ($dieFam -match '(?i)\b(?:TU11\w|tu11x)\b') { $familyClass = 'turing-tu11x' }
            elseif ($dieFam -match '(?i)\b(?:TU10\w|tu10x)\b') { $familyClass = 'turing-tu10x' }
            elseif ($dieFam -match '(?i)\bturing\b') {
                if ($isTu11xHint) { $familyClass = 'turing-tu11x' } else { $familyClass = 'turing-tu10x' }
            }
            elseif ($dieFam -match '(?i)\b(?:GP10\w|gp10x|pascal)\b') { $familyClass = 'pascal' }
            elseif ($dieFam -match '(?i)\b(?:GH10\w|hopper)\b') { $familyClass = 'hopper' }
            elseif ($dieFam -match '(?i)\b(?:GB20\w|GB10\w|gb20x|gb10x|blackwell)\b') { $familyClass = 'blackwell' }
            elseif ($dieFam -match '(?i)\b(?:GM20\w|GM10\w|maxwell)\b') { $familyClass = 'maxwell' }
            elseif ($dieFam -match '(?i)\b(?:GV10\w|volta)\b') { $familyClass = 'volta' }
        }
    }

    # 3. PCI DeviceId priority
    if (-not $familyClass -and $hasDevId) {
        if ($devNum -ge 0x1E02 -and $devNum -le 0x1F80) { $familyClass = 'turing-tu10x' }
        elseif ($isTu11xDevId) { $familyClass = 'turing-tu11x' }
        elseif (($devNum -ge 0x15F7 -and $devNum -le 0x15F9) -or ($devNum -ge 0x1B00 -and $devNum -le 0x1DFF)) { $familyClass = 'pascal' }
        elseif (($devNum -ge 0x2080 -and $devNum -le 0x20FF) -or ($devNum -ge 0x2200 -and $devNum -le 0x22FF) -or ($devNum -ge 0x2400 -and $devNum -le 0x25FF)) { $familyClass = 'ampere' }
        elseif ($devNum -ge 0x2600 -and $devNum -le 0x28FF) { $familyClass = 'ada' }
        elseif ($devNum -ge 0x2300 -and $devNum -le 0x23FF) { $familyClass = 'hopper' }
        elseif ($devNum -ge 0x2900 -and $devNum -le 0x2FFF) { $familyClass = 'blackwell' }
    }

    # 4. GpuName priority
    if (-not $familyClass -and $GpuName) {
        if ($GpuName -match '(?i)\b(?:RTX\s*50\d0|RTX\s*PRO\s*\d+\s*Blackwell|Blackwell|B[12]00|GB200)\b') { $familyClass = 'blackwell' }
        elseif ($GpuName -match '(?i)\b(?:H100|H200|H800|GH200)\b') { $familyClass = 'hopper' }
        elseif ($GpuName -match '(?i)\b(?:RTX\s*40\d0|L40S?|L4|L20|L2|RTX\s*\d000\s+(?:SFF\s+)?Ada)\b') { $familyClass = 'ada' }
        elseif ($GpuName -match '(?i)\b(?:RTX\s*30\d0|RTX\s*A\d{3,4}|A100|A800|A6000|A5500|A5000|A4500|A4000|A2000|A40|A30|A16|A10[GM]?|A2)\b') { $familyClass = 'ampere' }
        elseif ($GpuName -match '(?i)\b(?:GTX\s*16\d0|CMP\s*30HX)\b') { $familyClass = 'turing-tu11x' }
        elseif ($GpuName -match '(?i)\b(?:RTX\s*20\d0|Quadro\s*RTX\s*[34568]000|TITAN\s*RTX|(?:Tesla\s*)?T4|CMP\s*[45]0HX)\b') { $familyClass = 'turing-tu10x' }
        elseif (Test-NvidiaPascalGpu -GpuName $GpuName) { $familyClass = 'pascal' }
    }

    # 5. Default unknown (never falsely blocks)
    if (-not $familyClass) {
        $familyClass = 'unknown'
    }

    $isReadOnly = ($familyClass -in @('pascal', 'hopper', 'blackwell', 'maxwell', 'volta'))
    return [pscustomobject]@{
        FamilyClass   = $familyClass
        InScope       = (-not $isReadOnly)
        IsReadOnly    = $isReadOnly
        IsTuring      = ($familyClass -in @('turing-tu10x', 'turing-tu11x'))
        IsTuringTu11x = ($familyClass -eq 'turing-tu11x')
        IsAmpere      = ($familyClass -eq 'ampere')
        IsAda         = ($familyClass -eq 'ada')
        IsPascal      = ($familyClass -eq 'pascal')
        NeedsOsOvr    = ($familyClass -in @('ada', 'unknown'))
    }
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
        Where-Object { $_.Name -match '^v[0-9]+\.' })
    if ($dirs.Count -gt 0) {
        $bestDir = $dirs[0]
        for ($i = 1; $i -lt $dirs.Count; $i++) {
            $cmp = Compare-GpuUlVersionTag -A $dirs[$i].Name -B $bestDir.Name
            if ($cmp -gt 0 -or ($cmp -eq 0 -and $dirs[$i].LastWriteTimeUtc -gt $bestDir.LastWriteTimeUtc)) {
                $bestDir = $dirs[$i]
            }
        }
        return $bestDir.FullName
    }
    throw "No synced nv-uefi-unlocker release found under '$WorkRoot'. Run 'gpu-ul.ps1 sync' first."
}

function Find-SsdiagExecutable {
    param(
        [Parameter(Mandatory = $true)]
        [string]$WorkRoot,
        [string]$Tag = ''
    )

    $resolveExpectedSha = {
        param([string]$ReleaseDir, [string]$ExeName)
        $sumsFiles = @(Get-ChildItem -LiteralPath $ReleaseDir -Filter 'SHA256SUMS.*' -File -ErrorAction SilentlyContinue |
            Where-Object { $_.Name -notmatch '\.(asc|sig)$' })
        foreach ($sf in $sumsFiles) {
            foreach ($line in (Get-Content -LiteralPath $sf.FullName)) {
                if ($line -match '^([0-9a-fA-F]{64})\s+\*?(.+)$') {
                    if ($matches[2].Trim() -eq $ExeName) {
                        return $matches[1].ToLowerInvariant()
                    }
                }
            }
        }
        return ''
    }

    $selectBestSsdiag = {
        param([string]$ReleaseDir)
        $exes = @(Get-ChildItem -LiteralPath $ReleaseDir -Filter 'ssdiag-x86_64-windows-*.exe' -File -ErrorAction SilentlyContinue)
        if ($exes.Count -eq 0) { return $null }
        $best = $exes[0]
        for ($i = 1; $i -lt $exes.Count; $i++) {
            $cmp = Compare-GpuUlVersionTag -A $exes[$i].Name -B $best.Name
            if ($cmp -gt 0 -or ($cmp -eq 0 -and $exes[$i].LastWriteTimeUtc -gt $best.LastWriteTimeUtc)) {
                $best = $exes[$i]
            }
        }
        return $best
    }

    if ($Tag) {
        $exactDir = Get-LatestReleaseDir -WorkRoot $WorkRoot -Tag $Tag
        $exe = & $selectBestSsdiag $exactDir
        if ($exe) {
            $expectedSha = & $resolveExpectedSha $exactDir $exe.Name
            return [pscustomobject]@{
                Path           = $exe.FullName
                Name           = $exe.Name
                ReleaseDir     = $exactDir
                ExpectedSha256 = $expectedSha
            }
        }
        throw "No ssdiag-x86_64-windows-*.exe found for tag '$Tag' under '$exactDir'. Run 'gpu-ul.ps1 sync -Tag $Tag' first."
    }

    $resolvedDir = ''
    try {
        $resolvedDir = Get-LatestReleaseDir -WorkRoot $WorkRoot
    } catch {}

    $statePath = Join-Path $WorkRoot 'active-release.json'
    if ($resolvedDir -and (Test-Path -LiteralPath $statePath -PathType Leaf)) {
        try {
            $state = (Get-Content -LiteralPath $statePath -Raw -Encoding UTF8) | ConvertFrom-Json
            if ($state.PSObject.Properties.Match('ssdiagFile').Count -gt 0 -and $state.ssdiagFile) {
                $rawSsdiag = [string]$state.ssdiagFile
                $candPath = if ([IO.Path]::IsPathRooted($rawSsdiag)) { $rawSsdiag } else { Join-Path $resolvedDir $rawSsdiag }
                if (Test-Path -LiteralPath $candPath -PathType Leaf) {
                    $candFull = (Resolve-Path -LiteralPath $candPath).Path
                    $dirFull = (Resolve-Path -LiteralPath $resolvedDir).Path.TrimEnd('\')
                    $candParent = (Split-Path -Parent $candFull).TrimEnd('\')
                    if ($candParent -ieq $dirFull) {
                        $exeItem = Get-Item -LiteralPath $candFull
                        $expectedSha = & $resolveExpectedSha $dirFull $exeItem.Name
                        if (-not $expectedSha -and $state.PSObject.Properties.Match('ssdiagSha256').Count -gt 0 -and $state.ssdiagSha256) {
                            $expectedSha = ([string]$state.ssdiagSha256).Trim().ToLowerInvariant()
                        }
                        return [pscustomobject]@{
                            Path           = $exeItem.FullName
                            Name           = $exeItem.Name
                            ReleaseDir     = $dirFull
                            ExpectedSha256 = $expectedSha
                        }
                    }
                }
            }
        } catch {}
    }

    $searchDirs = @()
    if ($resolvedDir) {
        $searchDirs += $resolvedDir
    }

    if (Test-Path -LiteralPath $WorkRoot -PathType Container) {
        $extra = @(Get-ChildItem -LiteralPath $WorkRoot -Directory -ErrorAction SilentlyContinue |
            Where-Object { $_.Name -match '^v[0-9]+\.' } |
            Sort-Object -Property @{ Expression = { Get-GpuUlVersionSortKey -Text $_.Name }; Descending = $true }, @{ Expression = { $_.LastWriteTimeUtc }; Descending = $true } |
            ForEach-Object { $_.FullName })
        foreach ($d in $extra) {
            if ($searchDirs -notcontains $d) { $searchDirs += $d }
        }
    }

    foreach ($d in $searchDirs) {
        $exe = & $selectBestSsdiag $d
        if ($exe) {
            $expectedSha = & $resolveExpectedSha $d $exe.Name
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
