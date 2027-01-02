#requires -Version 5.1
# Parsers.ps1 - Pure, deterministic parsers for ssdiag output, UEFI loader.log, and bcdedit firmware entries.

function Resolve-SsdiagFamilyClassFallback {
    param(
        [string]$DeviceId = '',
        [string]$DieName = '',
        [string]$GpuName = '',
        [string]$GpuFamily = ''
    )

    $hasDevId = $false
    $devNum = 0
    if ($DeviceId -match '^(?:(?:0x)|(?:10de:))?([0-9a-fA-F]{4})$') {
        $hasDevId = $true
        $devNum = [Convert]::ToInt32($matches[1], 16)
    }

    $isTu11xDevId = $hasDevId -and (($devNum -ge 0x1F81 -and $devNum -le 0x1FFF) -or ($devNum -ge 0x2182 -and $devNum -le 0x21D1))
    $isTu11xHint = $isTu11xDevId -or ($DieName -match '^TU11') -or ($GpuFamily -match '(?i)\btu11\w*\b') -or ($GpuName -match '(?i)\b(?:GTX\s*16\d0|CMP\s*30HX)\b')

    $dieFam = ("$DieName $GpuFamily").Trim()
    if ($dieFam) {
        if ($dieFam -match '(?i)\b(?:AD10\w|ad10x|ada)\b') { return 'ada' }
        if ($dieFam -match '(?i)\b(?:GA10\w|ga10x|ga102|ampere)\b') { return 'ampere' }
        if ($dieFam -match '(?i)\b(?:TU11\w|tu11x)\b') { return 'turing-tu11x' }
        if ($dieFam -match '(?i)\b(?:TU10\w|tu10x)\b') { return 'turing-tu10x' }
        if ($dieFam -match '(?i)\bturing\b') {
            if ($isTu11xHint) { return 'turing-tu11x' }
            return 'turing-tu10x'
        }
        if ($dieFam -match '(?i)\b(?:GP10\w|gp10x|pascal)\b') { return 'pascal' }
        if ($dieFam -match '(?i)\b(?:GH10\w|hopper)\b') { return 'hopper' }
        if ($dieFam -match '(?i)\b(?:GB20\w|GB10\w|gb20x|gb10x|blackwell)\b') { return 'blackwell' }
        if ($dieFam -match '(?i)\b(?:GM20\w|GM10\w|maxwell)\b') { return 'maxwell' }
        if ($dieFam -match '(?i)\b(?:GV10\w|volta)\b') { return 'volta' }
    }

    if ($hasDevId) {
        if ($devNum -ge 0x1E02 -and $devNum -le 0x1F80) { return 'turing-tu10x' }
        if ($isTu11xDevId) { return 'turing-tu11x' }
        if (($devNum -ge 0x15F7 -and $devNum -le 0x15F9) -or ($devNum -ge 0x1B00 -and $devNum -le 0x1DFF)) { return 'pascal' }
        if (($devNum -ge 0x2080 -and $devNum -le 0x20FF) -or ($devNum -ge 0x2200 -and $devNum -le 0x22FF) -or ($devNum -ge 0x2400 -and $devNum -le 0x25FF)) { return 'ampere' }
        if ($devNum -ge 0x2600 -and $devNum -le 0x28FF) { return 'ada' }
        if ($devNum -ge 0x2300 -and $devNum -le 0x23FF) { return 'hopper' }
        if ($devNum -ge 0x2900 -and $devNum -le 0x2FFF) { return 'blackwell' }
    }

    if ($GpuName) {
        if ($GpuName -match '(?i)\b(?:RTX\s*50\d0|RTX\s*PRO\s*\d+\s*Blackwell|Blackwell|B[12]00|GB200)\b') { return 'blackwell' }
        if ($GpuName -match '(?i)\b(?:H100|H200|H800|GH200)\b') { return 'hopper' }
        if ($GpuName -match '(?i)\b(?:RTX\s*40\d0|L40S?|L4|L20|L2|RTX\s*\d000\s+(?:SFF\s+)?Ada)\b') { return 'ada' }
        if ($GpuName -match '(?i)\b(?:RTX\s*30\d0|RTX\s*A\d{3,4}|A100|A800|A6000|A5500|A5000|A4500|A4000|A2000|A40|A30|A16|A10[GM]?|A2)\b') { return 'ampere' }
        if ($GpuName -match '(?i)\b(?:GTX\s*16\d0|CMP\s*30HX)\b') { return 'turing-tu11x' }
        if ($GpuName -match '(?i)\b(?:RTX\s*20\d0|Quadro\s*RTX\s*[34568]000|TITAN\s*RTX|(?:Tesla\s*)?T4|CMP\s*[45]0HX)\b') { return 'turing-tu10x' }
        if ($GpuName -match '(?i)\b(?:GTX\s*10\d0|GT\s*1030|TITAN\s*Xp|TITAN\s*X(?=\s|$)|Quadro\s*(?:GP100|P\d{3,4})|Tesla\s*P\d+|P10[246]-|MX[123]\d0)\b') { return 'pascal' }
    }

    return ''
}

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
        FamilyClass          = ''
        InScope              = $true
        IsReadOnly           = $false
        IsTuring             = $false
        IsPascal             = $false
        IsAmpere             = $false
        IsAda                = $false
        VerdictFamily        = ''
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
        SmPerTpc             = 2
        StatGpcBad           = $false
        GrUnitTpcSum         = 0
        GrUnitTpcComparison  = ''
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
    $inScope = $true
    $inScopeExplicit = $false
    $smPerTpc = 0

    foreach ($line in $lines) {
        if (-not $result.SsdiagVersion -and $line -match 'ssdiag(?:\s+inventory)?\s+v([0-9][0-9A-Za-z._-]*)') {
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
        if ($line -match 'GPU\s+1\s+family:\s*(.+)$') {
            $famDesc = $matches[1].Trim()
            if ($famDesc -match '\bOUT-OF-SCOPE\b') {
                $inScope = $false
                $inScopeExplicit = $true
            } elseif ($famDesc -match '\bIN-SCOPE\b') {
                $inScope = $true
                $inScopeExplicit = $true
            }
            if (-not $result.GpuFamily -and $famDesc -match '^([^\s(]+)') {
                $famTok = $matches[1].Trim().ToLowerInvariant()
                if ($famTok -ne 'outside') {
                    $result.GpuFamily = $famTok
                }
            }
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
        if ($line -match 'PASCAL DIE\s+(GP10\w):') {
            $result.DieName = $matches[1]
        }
        if (-not $result.DieName -and $line -match 'total:.*\(\s*(GP10\w):') {
            $result.DieName = $matches[1]
        }
        if ($line -match '1\s+TPC\s*=\s*(\d+)\s+SM') {
            $smPerTpc = [int]$matches[1]
        }
        if ($line -match 'GR_UNIT_TPC') {
            if ($line -match 'GR_UNIT_TPC\s+sum=(\d+)') {
                $result.GrUnitTpcSum = [int]$matches[1]
            }
            if ($line -match '\((MATCH|SUM MATCH, PER-GPC MISMATCH|MISMATCH|SKIPPED)\)') {
                $result.GrUnitTpcComparison = $matches[1].ToUpperInvariant()
            }
        }
        if ($line -match 'STAT_GPC unreadable') {
            $result.StatGpcBad = $true
        }
        if ($line -match '^\s*total:\s*(\d+)/(\d+)\s+TPC\s+active\s*=\s*(\d+)/(\d+)\s+SM') {
            $result.ActiveTpcs = [int]$matches[1]
            $result.FullDieTpcs = [int]$matches[2]
            $result.ActiveSms = [int]$matches[3]
            $result.FullDieSms = [int]$matches[4]
        }

        # Parse per-GPC matrix rows: e.g. "  GPC1  [REC] [ ON] [ ON] [ ON] [ ON] [ ON]   5 TPC / 10 SM"
        # or PR #563 unreadable rows:     "  GPC2  [?? ] [?? ] [?? ] [?? ]   unreadable"
        if ($line -match '^\s*GPC(\d+)\s+((?:\[[ A-Z?]{2,3}\]\s*)+)\s+(?:\d+\s+TPC|unreadable)') {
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
    $result.VerdictFamily = $verdictFamily

    $famInput = if ($result.GpuFamily) { $result.GpuFamily } else { $verdictFamily }
    $familyClass = ''
    if (Get-Command Get-NvidiaGpuFamilyClass -ErrorAction SilentlyContinue) {
        $famRaw = Get-NvidiaGpuFamilyClass -DeviceId $result.DeviceIdSuffix -DieName $result.DieName -GpuName $result.GpuName -GpuFamily $famInput
        if ($famRaw -is [string]) {
            $familyClass = $famRaw.Trim().ToLowerInvariant()
        } elseif ($null -ne $famRaw -and $famRaw.PSObject.Properties.Match('FamilyClass').Count -gt 0) {
            $familyClass = ([string]$famRaw.FamilyClass).Trim().ToLowerInvariant()
        } elseif ($null -ne $famRaw -and $famRaw.PSObject.Properties.Match('Family').Count -gt 0) {
            $familyClass = ([string]$famRaw.Family).Trim().ToLowerInvariant()
        } elseif ($null -ne $famRaw) {
            $familyClass = ([string]$famRaw).Trim().ToLowerInvariant()
        }
    } else {
        $familyClass = Resolve-SsdiagFamilyClassFallback -DeviceId $result.DeviceIdSuffix -DieName $result.DieName -GpuName $result.GpuName -GpuFamily $famInput
    }
    if ($familyClass -eq 'unknown') { $familyClass = '' }
    if (-not $familyClass -and $verdictFamily) {
        if ($verdictFamily -match '^(pascal|gp10)') { $familyClass = 'pascal' }
        elseif ($verdictFamily -match '^tu11') { $familyClass = 'turing-tu11x' }
        elseif ($verdictFamily -match '^(turing|tu10)') { $familyClass = 'turing-tu10x' }
        elseif ($verdictFamily -match '^(ampere|ga10)') { $familyClass = 'ampere' }
        elseif ($verdictFamily -match '^(ada|ad10)') { $familyClass = 'ada' }
        elseif ($verdictFamily -match '^(hopper|gh10)') { $familyClass = 'hopper' }
        elseif ($verdictFamily -match '^(blackwell|gb[12]0)') { $familyClass = 'blackwell' }
        elseif ($verdictFamily -match '^(volta|gv10)') { $familyClass = 'volta' }
        elseif ($verdictFamily -match '^(maxwell|gm[12]0)') { $familyClass = 'maxwell' }
        else { $familyClass = $verdictFamily }
    }

    $isTuringHelper = $false
    if (Get-Command Test-NvidiaTuringGpu -ErrorAction SilentlyContinue) {
        $isTuringHelper = [bool](Test-NvidiaTuringGpu -DeviceId $result.DeviceIdSuffix -DieName $result.DieName -GpuName $result.GpuName -GpuFamily $famInput)
    }
    if (-not $familyClass -and $isTuringHelper) {
        $familyClass = if ($result.DieName -match '^TU11' -or $result.GpuFamily -match '^tu11') { 'turing-tu11x' } else { 'turing-tu10x' }
    }

    if ($verdictFamily -eq 'pascal' -or $familyClass -eq 'pascal') {
        $familyClass = 'pascal'
        $inScope = $false
        $result.IsReadOnly = $true
    } elseif (-not $inScopeExplicit -and $familyClass -in @('hopper', 'blackwell', 'volta', 'maxwell')) {
        $inScope = $false
        $result.IsReadOnly = $true
    }

    if (-not $inScope -or $result.Verdict -match 'read-only scan only|diagnosis only') {
        $result.IsReadOnly = $true
        $inScope = $false
    }

    $result.FamilyClass = $familyClass
    $result.InScope = $inScope
    $result.IsPascal = ($familyClass -eq 'pascal')
    $result.IsTuring = ($familyClass -in @('turing', 'turing-tu10x', 'turing-tu11x') -or $verdictFamily -match '^(turing|tu1[01]x?)$' -or ($isTuringHelper -and -not $result.IsPascal))
    $result.IsAmpere = ($familyClass -eq 'ampere')
    $result.IsAda = ($familyClass -eq 'ada')
    $result.GpuFamily = if ($result.GpuFamily) { $result.GpuFamily } elseif ($verdictFamily) { $verdictFamily } else { $result.FamilyClass }

    if ($result.IsTuring) {
        $result.FeatPlmOpen = $featTuringOpen
        $result.FeatPlmAddress = '0x00409650'
    } else {
        $result.FeatPlmOpen = ($featAmpAdaOpen -or ($featTuringOpen -and -not $result.DieName -and -not $result.GpuFamily))
        $result.FeatPlmAddress = if ($featTuringOpen -and -not $featAmpAdaOpen) { '0x00409650' } else { '0x00823804' }
    }

    if ($smPerTpc -le 0) {
        $smPerTpc = if ($result.DieName -match '^GP10[24678]') { 1 } else { 2 }
    }
    $result.SmPerTpc = $smPerTpc
    $result.CoresPerSm = if ($result.IsTuring -or $result.DieName -match '^(GP100|GA100|GV100)') { 64 } else { 128 }
    $result.RecoverableTpcs = $result.ReconfCuts.Count
    $result.RecoverableSms = $result.RecoverableTpcs * $result.SmPerTpc

    if ($result.IsReadOnly) {
        $result.TuringOffTpcs = 0
        $result.MaxOvrSms = $result.ActiveSms
        $result.MaxOvrCuda = $result.ActiveSms * $result.CoresPerSm
        $result.MaxUnlockSms = $result.ActiveSms
        $result.MaxUnlockCuda = $result.ActiveSms * $result.CoresPerSm
    } else {
        $result.TuringOffTpcs = if ($result.IsTuring) { $result.OffCuts.Count } else { 0 }
        if ($result.ActiveSms -gt 0) {
            $result.MaxOvrSms = $result.ActiveSms + $result.RecoverableSms
            $result.MaxOvrCuda = $result.MaxOvrSms * $result.CoresPerSm
            $unlockDeltaSms = if ($result.IsTuring) { $result.TuringOffTpcs * $result.SmPerTpc } else { $result.RecoverableSms }
            $result.MaxUnlockSms = $result.ActiveSms + $unlockDeltaSms
            $result.MaxUnlockCuda = $result.MaxUnlockSms * $result.CoresPerSm
        }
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

    # 4-family auto-detection (ad102, ga102, tu10x, tu11x, fallback ada/ampere)
    $detectedFamily = 'ada/ampere'
    if ($Text -match "TX:\s*device\s+10de:[0-9a-fA-F]{4}\s*->\s*asset family\s*'(ad102|ga102|tu10x|tu11x)'") {
        $detectedFamily = $matches[1].ToLowerInvariant()
    } elseif ($Text -match 'TU11X-GEN3|TX-TU11X:') {
        $detectedFamily = 'tu11x'
    } elseif ($Text -match 'POST-BOOT:\s*Ada gates') {
        $detectedFamily = 'ad102'
    } elseif ($Text -match '\(Turing 0x4096xx block\)|TX-tu10x:|HANDOFF-OUT:.*tu10x:unlock=true') {
        $detectedFamily = 'tu10x'
    } elseif ($Text -match 'fnv1a32=0xeac06958|ga102 aon-all') {
        $detectedFamily = 'ga102'
    }

    $isTu11x = ($detectedFamily -eq 'tu11x')
    $isTu10x = ($detectedFamily -eq 'tu10x')
    $isTuringLog = ($isTu10x -or $isTu11x)
    $isAmpereLog = ($detectedFamily -eq 'ga102')
    $isAdaLog = ($detectedFamily -eq 'ad102' -or $detectedFamily -eq 'ada/ampere')
    # Preserve Family='turing' for tu10x backward compatibility; expose tu11x/ga102/ad102/ada/ampere verbatim
    $family = if ($isTu10x) { 'turing' } else { $detectedFamily }

    $alreadyWarm = ($Text -match 'TX:\s*already unlocked\s*/\s*not cold\s*\(EALREADY\)')

    $timedOut = (
        $Text -match 'CONFIRM:\s*\d+s timeout' -or
        $Text -match 'ABORT to Windows,\s*NOTHING was unlocked' -or
        $Text -match 'CONFIRM:.*armed countdown\s*-\s*ABORT'
    )

    # Scoped fatal/abort markers only (avoids rc8 false positives on non-fatal ACPI-WIDEN/REBAR/ACPI-PATCH refusals)
    $stopped = (
        $Text -match '(?m)(?:loader::config:\s+INI-REFUSED:|FINAL:\s*\\tx\.ini refused|^\s*INI-REFUSED\b)' -or
        $Text -match 'TX:\s*transaction failed:' -or
        $Text -match 'TX:\s*refused\s*\(EBUSY' -or
        $Text -match 'TX:\s*REFUSED\s*-' -or
        $Text -match 'TX:\s*FINAL:\s*0 card\(s\) unlocked' -or
        $Text -match 'TX:\s*no transaction target' -or
        $Text -match 'TX:\s*(?:detach/claim failed|claim PLM transport read failed|aborted on warm/resume entry)' -or
        $Text -match 'TX-DRY-RUN:' -or
        $Text -match 'IDENTITY:.*-\s*REFUSED' -or
        $Text -match 'halting without chain-load' -or
        $Text -match '(?:REBAR|REBAR-PLACE|REBAR-CONFIG|REBAR-ECAM|REBAR-SCAN|POST-REBAR|POST-FLR REBAR_CAP|ACPI|ACPI-WIDEN):\s*CRITICAL\b' -or
        $Text -match '(?m)(?:^|:\s+)STOP(?:\b|:)' -or
        $Text -match 'CHAIN-BOUNDARY:\s*LoadImage FAILED' -or
        $Text -match 'POST-GOP:\s*(?:unlock NOT intact|TU11X-GEN3 unlock NOT intact|TU11X-GEN3.*open=false|Ada gates .*gates NOT intact)'
    )

    $hasFeatPlm = ($Text -match 'FEAT_PLM=0xffffffff' -or $Text -match 'tu10x:\s*plm=0xffffffff')
    $hasXvePlm = ($Text -match 'XVE_PLM(?:\(0x88ff4\))?=0xffffffff')
    $hasReconfigPlm = ($Text -match 'RECONFIG_PLM(?:\(0x8200d8\))?=0xffffffff')
    $hasMailbox = ($Text -match 'SEC2 MAILBOX0=0x67b00001')
    $hasSelectors = ($Text -match 'SELECTOR RESULT:\s*SS0=0x88888888\s+SS1=0x(?:0*8)\b' -or $Text -match 'tu10x:.*ss0=0x88888888\s+ss1=0x00000008')
    $hasCanary = ($Text -match 'CANARY=intact\(0x0164c0de/0x0165cafe\)' -or $Text -match 'CANARY-SET:.*readback ok')
    $hasAdaHandoff = ($Text -match 'HANDOFF-OUT:.*ss0_unlock=true\s+ss1_unlock=true\s+plm_open=true')
    $hasTuringHandoff = ($Text -match 'HANDOFF-OUT:.*tu10x:unlock=true')
    $hasTu11xBoot = ($Text -match 'POST-BOOT:\s*TU11X-GEN3 four-gate payload verified')
    $hasTu11xHost = ($Text -match 'TU11X-GEN3:\s*host fuse-shadow stage verified')
    $hasTu11xFlr = ($Text -match 'POST-FLR:\s*verified\s*\(.*TU11X-GEN3')
    $hasHandoff = if ($isTu11x) {
        ($hasTu11xBoot -and $hasTu11xHost -and $hasTu11xFlr)
    } elseif ($isTu10x) {
        $hasTuringHandoff
    } else {
        $hasAdaHandoff
    }
    $hasChain = ($Text -match 'CHAIN-BOUNDARY:\s*StartImage enter')
    $hasQuadro = (
        $Text -match 'SELECTOR RESULT:\s*QUADRO\s+0x(?:823808|409654)=0x03900888' -or
        $Text -match 'NO-FLR:\s*QUADRO=0x03900888' -or
        $Text -match 'POST-FLR:\s*QUADRO\s+ovr=0x03900888'
    )
    if ($Text -match 'QUADRO FAILED') {
        $hasQuadro = $false
    }

    # Informational non-fatal rc8 optional capability arms
    $ga102Aon42 = ($Text -match 'fnv1a32=0xeac06958' -or $Text -match 'WITNESS\s+0x1480=0xc0de7778')

    $rebarRoute = ''
    if ($Text -match 'REBAR-ROUTE-AUTO:\s*effective route\s+([A-Za-z0-9_]+(?:-[A-Za-z0-9_]+)*)') {
        $rebarRoute = $matches[1]
    } elseif ($Text -match 'REBAR-ROUTE-AUTO:\s*selected\s+([A-Za-z0-9_]+(?:-[A-Za-z0-9_]+)*)') {
        $rebarRoute = $matches[1]
    }

    $rebarStatus = ''
    if ($Text -match 'SELECTOR RESULT:\s*rebar pair written and readback-verified') {
        $rebarStatus = 'Verified'
    } elseif ($Text -match 'SELECTOR RESULT:\s*rebar pair SKIPPED') {
        $rebarStatus = 'Skipped'
    } elseif ($Text -match 'SELECTOR RESULT:\s*rebar pair FAILED') {
        $rebarStatus = 'Failed'
    }

    $rebarCapStatus = ''
    if ($Text -match 'POST-FLR REBAR_CAP:\s*OK') {
        $rebarCapStatus = 'OK'
    } elseif ($Text -match 'POST-FLR REBAR_CAP:\s*skipped') {
        $rebarCapStatus = 'Skipped'
    } elseif ($Text -match 'POST-FLR REBAR_CAP:\s*FAILED') {
        $rebarCapStatus = 'Failed'
    }

    $eccStatus = ''
    if ($Text -match 'POST-FLR ECC \[(sram|full)\]:\s*(OK|FAILED)') {
        $eccStatus = ($matches[1].ToLowerInvariant() + ':' + $matches[2].ToUpperInvariant())
    } elseif ($Text -match 'PRE-GFW ECC \[[^\]]+\]:\s*skipped') {
        $eccStatus = 'skipped'
    }

    $msixStatus = ''
    if ($Text -match 'POST-FLR MSIX:\s*(?:OK|already visible)') {
        $msixStatus = 'OK'
    } elseif ($Text -match 'POST-FLR MSIX:\s*skipped') {
        $msixStatus = 'Skipped'
    } elseif ($Text -match 'POST-FLR MSIX:\s*FAILED') {
        $msixStatus = 'Failed'
    }

    $sriovStatus = ''
    if ($Text -match 'POST-FLR SRIOV:\s*OK') {
        $sriovStatus = 'OK'
    } elseif ($Text -match 'POST-FLR SRIOV:\s*skipped') {
        $sriovStatus = 'Skipped'
    } elseif ($Text -match 'POST-FLR SRIOV:\s*FAILED') {
        $sriovStatus = 'Failed'
    }

    $devidSwap = ''
    if ($Text -match 'DEVID:\s*SUCCESS\s*-\s*card now reports\s+(10de:[0-9a-fA-F]{4})') {
        $devidSwap = $matches[1].ToLowerInvariant()
    } elseif ($Text -match 'DEVID:.*CHECK FAILED') {
        $devidSwap = 'FAILED'
    }

    $acpiWidenStatus = ''
    if ($Text -match 'ACPI-WIDEN:\s*(?:REFUSED|skipped)') {
        $acpiWidenStatus = 'Skipped'
    } elseif ($Text -match 'ACPI-WIDEN:.*(?:installed|verified|active)') {
        $acpiWidenStatus = 'OK'
    }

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
        $reasons += 'CONFIRM timed out or aborted with zero GPU writes.'
    }
    if ($stopped) {
        $reasons += 'Loader recorded a fatal transaction failure, abort, or REFUSED/CRITICAL gate.'
    }

    if ($alreadyWarm) {
        $reasons += 'GPU was already unlocked before UEFI entry (warm reboot / EALREADY); perform a full power-off if a fresh unlock is needed.'
    } elseif ($isTu11x) {
        if (-not $hasTu11xBoot) { $reasons += 'Missing TU11X-GEN3 POST-BOOT four-gate payload verification.' }
        if (-not $hasTu11xHost) { $reasons += 'Missing TU11X-GEN3 host fuse-shadow stage verification.' }
        if (-not $hasTu11xFlr) { $reasons += 'Missing TU11X-GEN3 POST-FLR verification.' }
    } elseif ($isTu10x) {
        if (-not $hasFeatPlm -and -not $hasTuringHandoff) { $reasons += 'Missing Turing FEAT_PLM=0xffffffff (0x409650).' }
        if (-not $hasSelectors) { $reasons += 'Missing Turing SELECTOR RESULT: SS0=0x88888888 SS1=0x8.' }
        if (-not $hasTuringHandoff) { $reasons += 'Missing Turing HANDOFF-OUT unlock confirmation (tu10x:unlock=true).' }
    } elseif ($isAmpereLog) {
        if (-not $hasFeatPlm) { $reasons += 'Missing Ampere FEAT_PLM=0xffffffff.' }
        if (-not $hasSelectors) { $reasons += 'Missing Ampere SELECTOR RESULT: SS0=0x88888888 SS1=0x8.' }
        if (-not $hasAdaHandoff) { $reasons += 'Missing Ampere HANDOFF-OUT unlock triad (ss0_unlock=true ss1_unlock=true plm_open=true).' }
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
        Passed              = ($reasons.Count -eq 0)
        Family              = $family
        IsTuring            = $isTuringLog
        IsTu11x             = $isTu11x
        IsAmpere            = $isAmpereLog
        IsAda               = $isAdaLog
        AlreadyUnlockedWarm = $alreadyWarm
        Version             = $version
        TimestampOk         = $timestampOk
        SkewSeconds         = $skewSeconds
        TimedOut            = $timedOut
        Stopped             = $stopped
        FeatPlmOpen         = $hasFeatPlm
        XvePlmOpen          = $hasXvePlm
        ReconfigPlm         = $hasReconfigPlm
        MailboxOk           = $hasMailbox
        SelectorsOk         = $hasSelectors
        CanaryIntact        = $hasCanary
        HandoffOk           = $hasHandoff
        ChainOk             = $hasChain
        QuadroActive        = $hasQuadro
        Ga102Aon42          = $ga102Aon42
        RebarRoute          = $rebarRoute
        RebarStatus         = $rebarStatus
        RebarCapStatus      = $rebarCapStatus
        EccStatus           = $eccStatus
        MsixStatus          = $msixStatus
        SriovStatus         = $sriovStatus
        DevidSwap           = $devidSwap
        AcpiWidenStatus     = $acpiWidenStatus
        FailureReasons      = $reasons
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
