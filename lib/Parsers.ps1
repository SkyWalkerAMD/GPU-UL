#requires -Version 5.1
# Parsers.ps1 - Pure, deterministic parsers for ssdiag output, UEFI loader.log, and bcdedit firmware entries.

function Parse-SsdiagOutput {
    param(
        [Parameter(Mandatory = $true)]
        [string]$Text
    )

    $lines = $Text -split "\r?\n"
    $result = [pscustomobject]@{
        SsdiagVersion        = ''
        GpuName              = ''
        GpuFamily            = ''
        IsTuring             = $false
        PciId                = ''
        DeviceIdSuffix       = ''
        Subsys               = ''
        Bdf                  = ''
        Vbios                = ''
        Driver               = ''
        SecureBoot           = ''
        Hvci                 = ''
        SdevTable            = ''
        FeatPlmOpen          = $false
        FeatPlmAddress       = '0x00823804'
        XvePlmOpen           = $false
        ReconfigPlmOpen      = $false
        QuadroActive         = $false
        CanaryIntact         = $false
        Verdict              = ''
        DieName              = ''
        ActiveTpcs           = 0
        FullDieTpcs          = 0
        ActiveSms            = 0
        FullDieSms           = 0
        GrUnitTpcSum         = 0
        ReconfCuts           = @()
        OffCuts              = @()
        DefCuts              = @()
        RecoverableTpcs      = 0
        RecoverableSms       = 0
        MaxOvrSms            = 0
        MaxOvrCuda           = 0
        CoresPerSm           = 128
        TuringOffTpcs        = 0
        MaxUnlockSms         = 0
        MaxUnlockCuda        = 0
        RecommendedGpcArgs   = @()
        GpcMatrix            = @()
    }

    $gpcRows = @{}

    $featAmpAdaOpen = $false
    $featTuringOpen = $false
    $verdictFamily = ''

    foreach ($line in $lines) {
        if (-not $result.SsdiagVersion -and $line -match 'ssdiag inventory v([0-9][0-9A-Za-z._-]*)') {
            $result.SsdiagVersion = $matches[1]
        }
        if (-not $result.GpuName -and $line -match '^\s*GPU\s+1:\s*(.+)$') {
            $result.GpuName = $matches[1].Trim()
        }
        if ($line -match 'GPU\s+1\s+PCI:\s*([0-9a-fA-F]{4}):([0-9a-fA-F]{4})\s+SUBSYS\s+([0-9a-fA-F]+)\s+BDF\s+([0-9a-fA-F:.]+)') {
            $result.PciId = ($matches[1] + ':' + $matches[2]).ToLowerInvariant()
            $result.DeviceIdSuffix = $matches[2].ToLowerInvariant()
            $result.Subsys = $matches[3].ToLowerInvariant()
            $result.Bdf = $matches[4]
        }
        if (-not $result.GpuFamily -and $line -match 'GPU\s+1\s+family:\s*([^\s(]+)') {
            $result.GpuFamily = $matches[1].Trim().ToLowerInvariant()
        }
        if ($line -match 'GPU\s+1\s+VBIOS:\s*([^\s(]+)') {
            $result.Vbios = $matches[1]
        }
        if ($line -match 'GPU\s+1\s+driver:\s*(.+)$') {
            $result.Driver = $matches[1].Trim()
        }
        if ($line -match 'PLATFORM:\s+Secure Boot\s*=\s*(\S+)') {
            $result.SecureBoot = $matches[1]
        }
        if ($line -match 'PLATFORM:\s+core isolation \(HVCI\)\s*=\s*(\S+)') {
            $result.Hvci = $matches[1]
        }
        if ($line -match 'PLATFORM:\s+SDEV table \(ACPI\)\s*=\s*(\S+)') {
            $result.SdevTable = $matches[1]
        }
        if ($line -match '0x00823804=\s*0xffffffff') {
            $featAmpAdaOpen = $true
        }
        if ($line -match '0x00409650=\s*0xffffffff') {
            $featTuringOpen = $true
        }
        if ($line -match '0x00088ff4=\s*0xffffffff') {
            $result.XvePlmOpen = $true
        }
        if ($line -match '0x008200d8=\s*0xffffffff') {
            $result.ReconfigPlmOpen = $true
        }
        if ($line -match 'READOUT_0\s+0x00(?:823814|409660)=0x[0-9a-fA-F]+\b.*\(QUADRO\)') {
            $result.QuadroActive = $true
        }
        if ($line -match 'CANARY_A/B.*->\s*intact' -or $line -match '^CANARY:\s*intact') {
            $result.CanaryIntact = $true
        }
        if ($line -match '^VERDICT\s+\[([^\]]+)\]:\s*(.+)$') {
            $verdictFamily = $matches[1].Trim().ToLowerInvariant()
            $result.Verdict = $matches[2].Trim()
        }
        if ($line -match 'TPC die:\s*(\S+)') {
            $result.DieName = $matches[1]
        }
        if ($line -match 'GR_UNIT_TPC\s+sum=(\d+)') {
            $result.GrUnitTpcSum = [int]$matches[1]
        }
        if ($line -match '^\s*total:\s*(\d+)/(\d+)\s+TPC\s+active\s*=\s*(\d+)/(\d+)\s+SM') {
            $result.ActiveTpcs = [int]$matches[1]
            $result.FullDieTpcs = [int]$matches[2]
            $result.ActiveSms = [int]$matches[3]
            $result.FullDieSms = [int]$matches[4]
        }

        # Parse per-GPC matrix rows: e.g. "  GPC1  [REC] [ ON] [ ON] [ ON] [ ON] [ ON]   5 TPC / 10 SM"
        if ($line -match '^\s*GPC(\d+)\s+((?:\[[ A-Z?]{2,3}\]\s*)+)\s+\d+\s+TPC') {
            $gpcIdx = [int]$matches[1]
            $cellBlock = $matches[2]
            $cellMatches = [regex]::Matches($cellBlock, '\[([ A-Z?]{2,3})\]')
            $rowTags = @()
            for ($tpcIdx = 0; $tpcIdx -lt $cellMatches.Count; $tpcIdx++) {
                $rowTags += $cellMatches[$tpcIdx].Groups[1].Value.Trim()
            }
            $gpcRows[$gpcIdx] = [pscustomobject]@{
                Gpc  = $gpcIdx
                Tags = $rowTags
            }
            for ($tpcIdx = 0; $tpcIdx -lt $cellMatches.Count; $tpcIdx++) {
                $tag = $cellMatches[$tpcIdx].Groups[1].Value.Trim()
                $loc = [pscustomobject]@{
                    Gpc  = $gpcIdx
                    Tpc  = $tpcIdx
                    Mask = (1 -shl $tpcIdx)
                    Name = ("GPC{0}.TPC{1}" -f $gpcIdx, $tpcIdx)
                    Tag  = $tag
                }
                if ($tag -eq 'REC') {
                    $result.ReconfCuts += $loc
                } elseif ($tag -eq 'OFF') {
                    $result.OffCuts += $loc
                } elseif ($tag -eq 'DEF') {
                    $result.DefCuts += $loc
                }
            }
        }
    }

    $result.GpcMatrix = @($gpcRows.Keys | Sort-Object | ForEach-Object { $gpcRows[$_] })

    $isTuring = (Test-NvidiaTuringGpu -DeviceId $result.DeviceIdSuffix -DieName $result.DieName -GpuName $result.GpuName -GpuFamily $result.GpuFamily) -or ($verdictFamily -eq 'turing')
    $result.IsTuring = $isTuring
    if ($isTuring) {
        $result.FeatPlmOpen = $featTuringOpen
        $result.FeatPlmAddress = '0x00409650'
    } else {
        $result.FeatPlmOpen = ($featAmpAdaOpen -or ($featTuringOpen -and -not $result.DieName -and -not $result.GpuFamily))
        $result.FeatPlmAddress = if ($featTuringOpen -and -not $featAmpAdaOpen) { '0x00409650' } else { '0x00823804' }
    }
    $result.CoresPerSm = if ($isTuring) { 64 } else { 128 }
    $result.RecoverableTpcs = $result.ReconfCuts.Count
    $result.RecoverableSms = $result.RecoverableTpcs * 2
    $result.TuringOffTpcs = if ($isTuring) { $result.OffCuts.Count } else { 0 }
    if ($result.ActiveSms -gt 0) {
        $result.MaxOvrSms = $result.ActiveSms + $result.RecoverableSms
        $result.MaxOvrCuda = $result.MaxOvrSms * $result.CoresPerSm
        $unlockDeltaSms = if ($isTuring) { $result.TuringOffTpcs * 2 } else { $result.RecoverableSms }
        $result.MaxUnlockSms = $result.ActiveSms + $unlockDeltaSms
        $result.MaxUnlockCuda = $result.MaxUnlockSms * $result.CoresPerSm
    }

    # Group plain [REC] cuts by GPC index to compute per-GPC bitmasks
    $gpcMap = @{}
    foreach ($c in $result.ReconfCuts) {
        if (-not $gpcMap.ContainsKey($c.Gpc)) {
            $gpcMap[$c.Gpc] = 0
        }
        $gpcMap[$c.Gpc] = $gpcMap[$c.Gpc] -bor $c.Mask
    }
    $orderedGpcs = $gpcMap.Keys | Sort-Object
    $gpcEntries = @()
    foreach ($g in $orderedGpcs) {
        $gpcEntries += [pscustomobject]@{
            Gpc     = [int]$g
            Mask    = [int]$gpcMap[$g]
            MaskHex = ("0x{0:x}" -f [int]$gpcMap[$g])
        }
    }
    $result.RecommendedGpcArgs = $gpcEntries

    return $result
}

function Test-LoaderLog {
    param(
        [Parameter(Mandatory = $true)]
        [string]$Text,
        [Nullable[DateTime]]$LogTimestamp = $null,
        [Nullable[DateTime]]$BootTimestamp = $null,
        [int]$MaxBootSkewSeconds = 600,
        [switch]$RequireAdaThreeGates
    )

    $reasons = @()
    $version = ''
    if ($Text -match 'nv-uefi-unlocker\s+(v[0-9][0-9A-Za-z._-]*)') {
        $version = $matches[1]
    }

    $isTuringLog = ($Text -match '\(Turing 0x4096xx block\)' -or $Text -match 'TX-tu10x:' -or $Text -match 'HANDOFF-OUT:.*tu10x:unlock=true')
    $family = if ($isTuringLog) { 'turing' } else { 'ada/ampere' }

    $timedOut = ($Text -match 'CONFIRM:\s*30s timeout' -or $Text -match 'ABORT to Windows,\s*NOTHING was unlocked')
    $stopped = ($Text -match 'TX:\s*transaction failed' -or $Text -match '\bSTOP\b' -or $Text -match 'INI-REFUSED' -or $Text -match '\bREFUSED\b')

    $hasFeatPlm = ($Text -match 'FEAT_PLM=0xffffffff' -or $Text -match 'tu10x:\s*plm=0xffffffff')
    $hasXvePlm = ($Text -match 'XVE_PLM(?:\(0x88ff4\))?=0xffffffff')
    $hasReconfigPlm = ($Text -match 'RECONFIG_PLM(?:\(0x8200d8\))?=0xffffffff')
    $hasMailbox = ($Text -match 'SEC2 MAILBOX0=0x67b00001')
    $hasSelectors = ($Text -match 'SELECTOR RESULT:\s*SS0=0x88888888\s+SS1=0x8\b' -or $Text -match 'tu10x:.*ss0=0x88888888\s+ss1=0x00000008')
    $hasCanary = ($Text -match 'CANARY=intact\(0x0164c0de/0x0165cafe\)' -or $Text -match 'CANARY-SET:.*readback ok')
    $hasAdaHandoff = ($Text -match 'HANDOFF-OUT:.*ss0_unlock=true\s+ss1_unlock=true\s+plm_open=true')
    $hasTuringHandoff = ($Text -match 'HANDOFF-OUT:.*tu10x:unlock=true')
    $hasHandoff = if ($isTuringLog) { $hasTuringHandoff } else { $hasAdaHandoff }
    $hasChain = ($Text -match 'CHAIN-BOUNDARY:\s*StartImage enter')
    $hasQuadro = ($Text -match 'SELECTOR RESULT:\s*QUADRO\s+0x(?:823808|409654)=0x03900888' -or $Text -match 'NO-FLR:\s*QUADRO=0x03900888')

    $timestampOk = $true
    $skewSeconds = $null
    if ($null -ne $LogTimestamp -and $null -ne $BootTimestamp) {
        $logDt = [datetime]$LogTimestamp
        $bootDt = [datetime]$BootTimestamp
        $skewSeconds = [math]::Abs(($bootDt - $logDt).TotalSeconds)
        if ($skewSeconds -gt $MaxBootSkewSeconds) {
            $timestampOk = $false
            $reasons += ("loader.log timestamp ({0}) is {1:N0}s away from system boot time ({2}); stale log from a previous boot." -f $logDt.ToString('yyyy-MM-dd HH:mm:ss'), $skewSeconds, $bootDt.ToString('yyyy-MM-dd HH:mm:ss'))
        }
    }

    if ($timedOut) {
        $reasons += 'CONFIRM timed out (30s) or aborted with zero GPU writes.'
    }
    if ($stopped) {
        $reasons += 'Loader recorded a transaction failure, STOP, or REFUSED gate.'
    }

    if ($isTuringLog) {
        if (-not $hasFeatPlm -and -not $hasTuringHandoff) { $reasons += 'Missing Turing FEAT_PLM=0xffffffff (0x409650).' }
        if (-not $hasSelectors) { $reasons += 'Missing Turing SELECTOR RESULT: SS0=0x88888888 SS1=0x8.' }
        if (-not $hasTuringHandoff) { $reasons += 'Missing Turing HANDOFF-OUT unlock confirmation (tu10x:unlock=true).' }
    } else {
        if (-not $hasFeatPlm) { $reasons += 'Missing FEAT_PLM=0xffffffff.' }
        if (-not $hasMailbox) { $reasons += 'Missing SEC2 MAILBOX0=0x67b00001.' }
        if (-not $hasSelectors) { $reasons += 'Missing SELECTOR RESULT: SS0=0x88888888 SS1=0x8.' }
        if ($RequireAdaThreeGates) {
            if (-not $hasXvePlm) { $reasons += 'Missing XVE_PLM=0xffffffff (v2.3.0-rc6+ 3-gate check).' }
            if (-not $hasReconfigPlm) { $reasons += 'Missing RECONFIG_PLM=0xffffffff (required for Ada OVR).' }
        }
        if (-not $hasHandoff) { $reasons += 'Missing HANDOFF-OUT unlock triad (ss0_unlock=true ss1_unlock=true plm_open=true).' }
    }

    return [pscustomobject]@{
        Passed         = ($reasons.Count -eq 0)
        Family         = $family
        IsTuring       = $isTuringLog
        Version        = $version
        TimestampOk    = $timestampOk
        SkewSeconds    = $skewSeconds
        TimedOut       = $timedOut
        Stopped        = $stopped
        FeatPlmOpen    = $hasFeatPlm
        XvePlmOpen     = $hasXvePlm
        ReconfigPlm    = $hasReconfigPlm
        MailboxOk      = $hasMailbox
        SelectorsOk    = $hasSelectors
        CanaryIntact   = $hasCanary
        HandoffOk      = $hasHandoff
        ChainOk        = $hasChain
        QuadroActive   = $hasQuadro
        FailureReasons = $reasons
    }
}

function Parse-BcdeditFirmware {
    param(
        [Parameter(Mandatory = $true)]
        [string]$Text
    )

    $entries = @()
    $blocks = $Text -split "(?:\r?\n){2,}"
    $skipKeys = @('displayorder', 'bootsequence', 'default', 'resumeobject', 'inherit', 'toolsdisplayorder')

    foreach ($block in $blocks) {
        $id = ''
        $lines = $block -split "\r?\n"
        foreach ($ln in $lines) {
            if ($ln -match '^\s*([^\s:]+)\s+(\{[0-9a-fA-F-]{36}\}|\{fwbootmgr\}|\{bootmgr\}|\{current\}|\{default\})\s*$') {
                $keyName = $matches[1].Trim().ToLowerInvariant()
                if ($skipKeys -notcontains $keyName) {
                    $id = $matches[2].Trim()
                    break
                }
            }
        }
        if (-not $id) {
            continue
        }

        $desc = ''
        $device = ''
        $path = ''
        if ($block -match '(?m)^\s*description\s+(.+)$') { $desc = $matches[1].Trim() }
        if ($block -match '(?m)^\s*device\s+(.+)$') { $device = $matches[1].Trim() }
        if ($block -match '(?m)^\s*path\s+(.+)$') { $path = $matches[1].Trim() }

        $entries += [pscustomobject]@{
            Identifier  = $id
            Description = $desc
            Device      = $device
            Path        = $path
            Raw         = $block.Trim()
        }
    }
    return ,$entries
}

function Select-BootNextFirmwareEntry {
    param(
        [Parameter(Mandatory = $true)]
        [object[]]$Entries,
        [string]$TargetDrive = '',
        [string]$MatchHint = ''
    )

    # Filter out {fwbootmgr}, {bootmgr}, and any Windows Boot Manager entry
    $candidates = @()
    foreach ($e in $Entries) {
        if ($e.Identifier -eq '{fwbootmgr}' -or $e.Identifier -eq '{bootmgr}') { continue }
        if ($e.Path -match 'bootmgfw\.efi') { continue }
        if ($e.Description -match 'Windows Boot Manager') { continue }
        $candidates += $e
    }

    $matched = @()
    foreach ($c in $candidates) {
        $score = 0
        if ($TargetDrive) {
            $drv = $TargetDrive.Trim().TrimEnd('\').ToUpperInvariant()
            if ($drv -notmatch ':$') { $drv = "$drv`:" }
            if ($c.Device -match ("partition=" + [regex]::Escape($drv))) {
                $score += 10
            }
        }
        if ($c.Path -match '(?i)\\EFI\\BOOT\\BOOTX64\.EFI$') {
            $score += 5
        }
        if ($MatchHint -and ($c.Description -match [regex]::Escape($MatchHint) -or $c.Device -match [regex]::Escape($MatchHint))) {
            $score += 4
        }
        if ($score -ge 5) {
            $matched += [pscustomobject]@{
                Entry = $c
                Score = $score
            }
        }
    }

    if ($matched.Count -eq 0) {
        return [pscustomobject]@{
            Status     = 'NotFound'
            Selected   = $null
            Candidates = $candidates
            Message    = "No non-Windows UEFI firmware entry matched TargetDrive='$TargetDrive' Hint='$MatchHint'."
        }
    }

    $sorted = @($matched | Sort-Object Score -Descending)
    $topScore = $sorted[0].Score
    $tied = @($sorted | Where-Object { $_.Score -eq $topScore })
    if ($tied.Count -gt 1) {
        return [pscustomobject]@{
            Status     = 'Ambiguous'
            Selected   = $null
            Candidates = @($tied | ForEach-Object { $_.Entry })
            Message    = "Multiple firmware entries tied at score $topScore. Pass -BootGuid explicitly."
        }
    }

    return [pscustomobject]@{
        Status     = 'Matched'
        Selected   = $sorted[0].Entry
        Candidates = @($sorted | ForEach-Object { $_.Entry })
        Message    = ("Matched {0} ({1} | {2} | {3})" -f $sorted[0].Entry.Identifier, $sorted[0].Entry.Description, $sorted[0].Entry.Device, $sorted[0].Entry.Path)
    }
}
