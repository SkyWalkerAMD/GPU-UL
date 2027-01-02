#requires -Version 5.1
# Media.ps1 - Upstream asset staging, FAT32/ESP safety guards, deployment, and read-only partition guide.

$script:GpuUlManagedIniKeys = @('i_know_what_i_am_doing', 'quadro')
$script:GpuUlRepeatableIniKeys = @('ignore_key', 'input_reset', 'gop_hide', 'rebar', 'rebar_place_at')
$script:GpuUlRemovedIniKeys = @('rebar_place', 'rebar_expand')
$script:GpuUlIniMarkerConflictMap = @{
    'i_know_what_i_am_doing' = @('i_know_what_i_am_doing.txt')
    'quadro'                 = @('tx-no-quadro.txt', 'tx-quadro.txt')
    'output'                 = @('tx-quiet.txt', 'tx-ultrafast.txt')
    'chain_target'           = @('chain-target.txt')
    'tpc_unlock'             = @('tx-tpc-unlock.txt')
    'tpc_lock'               = @('tx-tpc-lock.txt')
    'devid_swap'             = @('tx-devid-swap.txt')
    'rebar'                  = @('tx-rebar.txt', 'tx-rebar-read.txt', 'tx-rebar-scan.txt')
    'rebar_route'            = @('tx-rebar-ecam.txt')
    'gop_no_mirror'          = @('tx-gop-no-mirror.txt')
    'gop_no_reorder'         = @('tx-gop-no-reorder.txt')
    'gop_hide'               = @('tx-gop-hide.txt')
    'select_bdf'             = @('tx-select-bdf.txt')
    'low_staging'            = @('tx-low-staging.txt')
    'preserve_log'           = @('tx-preserve-log.txt')
    'sriov'                  = @('tx-sriov.txt')
    'msix'                   = @('tx-msix.txt')
}

function Assert-SafeTargetDirectory {
    param(
        [Parameter(Mandatory = $true)]
        [string]$TargetPath,
        [switch]$SkipFat32VolumeCheck
    )

    if (-not (Test-Path -LiteralPath $TargetPath -PathType Container)) {
        throw "Target directory does not exist: $TargetPath (plug in a FAT32 USB stick or run 'partition-guide' to create a 512 MB FAT32 NVUNLOCK volume, then update targetDrive in Setup Wizard)."
    }

    # Hard ESP guard: refuse ANY target containing the Windows Boot Manager binary
    $bootMgr = Join-Path $TargetPath 'EFI\Microsoft\Boot\bootmgfw.efi'
    if (Test-Path -LiteralPath $bootMgr) {
        throw "REFUSED: '$TargetPath' contains EFI\Microsoft\Boot\bootmgfw.efi (looks like a Windows system ESP). Never deploy to the system ESP."
    }

    if (-not $SkipFat32VolumeCheck) {
        if ($TargetPath -match '^([A-Za-z]):\\?$') {
            $letter = $matches[1].ToUpperInvariant()
            $vol = Get-Volume -DriveLetter $letter -ErrorAction Stop
            if ($vol.FileSystem -ne 'FAT32') {
                throw "REFUSED: Target '$TargetPath' uses $($vol.FileSystem), not FAT32. UEFI boot requires a FAT32 volume."
            }
        }
    }
}

function Build-StagedUsbRoot {
    param(
        [Parameter(Mandatory = $true)]
        [string]$WorkRoot,
        [string]$Tag = '',
        [string]$Family = 'localhost',
        [int]$AutoRunSeconds = 0,
        [switch]$DisableQuadro,
        [ValidateSet('default', 'aon-all')]
        [string]$Ga102Payload = 'default'
    )

    $relDir = Get-LatestReleaseDir -WorkRoot $WorkRoot -Tag $Tag
    $maker = Join-Path $relDir 'make-usbroot.ps1'
    if (-not (Test-Path -LiteralPath $maker -PathType Leaf)) {
        throw "Upstream maker script not found: $maker"
    }

    $usbDir = Join-Path $WorkRoot 'usbroot'
    $inputsDir = Join-Path $WorkRoot 'inputs'
    $bakDir = Join-Path $WorkRoot 'backups'
    New-Item -ItemType Directory -Force -Path $usbDir, $inputsDir, $bakDir | Out-Null

    # Clean stale managed config files and staged firmware/payload binaries from staging root
    $staleRootPatterns = @(
        'tx-ada-feat-only.txt',
        'tx-no-quadro.txt',
        'tx-quadro.txt',
        'tx.ini',
        'i_know_what_i_am_doing.txt',
        'v67-*.bin',
        'booter_load_*.bin',
        'gsp_boot_*.bin',
        'fwimage_*.bin',
        'fwsignature_*.bin',
        'scrubber_*.bin',
        'sec2_bl_*.bin',
        'gsp-gate.txt',
        'nvuu-stick.json'
    )
    foreach ($f in @(Get-ChildItem -LiteralPath $usbDir -File -ErrorAction SilentlyContinue)) {
        foreach ($pat in $staleRootPatterns) {
            if ($f.Name -like $pat) {
                Remove-Item -LiteralPath $f.FullName -Force
                break
            }
        }
    }

    if (Get-Command Sync-WindowsSystemProxyEnv -ErrorAction SilentlyContinue) {
        [void](Sync-WindowsSystemProxyEnv)
    }
    $autoRunArg = if ($AutoRunSeconds -gt 0) { [string]$AutoRunSeconds } else { 'off' }

    # Use hashtable splatting so PowerShell binds named parameters on make-usbroot.ps1
    # and never binds -Ga102Payload unless explicitly requesting aon-all.
    $makerParams = @{
        Family          = $Family
        Out             = $usbDir
        Work            = $inputsDir
        AutoRun         = $autoRunArg
        NoMarkerPrompt  = $true
        NoInstallPrompt = $true
    }
    if ($Ga102Payload -eq 'aon-all') {
        $makerCmd = Get-Command -Name $maker -ErrorAction Stop
        if (-not $makerCmd.Parameters.ContainsKey('Ga102Payload')) {
            throw "Upstream release $(Split-Path -Leaf $relDir) does not support -Ga102Payload aon-all (requires v2.3.0-rc8 or newer)."
        }
        $makerParams['Ga102Payload'] = 'aon-all'
    }

    $gaNote = if ($Ga102Payload -eq 'aon-all') { ", Ga102Payload=$Ga102Payload" } else { '' }
    Write-Host "[build] Running upstream make-usbroot.ps1 (Family=$Family, AutoRun=$autoRunArg$gaNote) ..."
    $global:LASTEXITCODE = 0
    & $maker @makerParams
    if ($LASTEXITCODE -and $LASTEXITCODE -ne 0) {
        throw "make-usbroot.ps1 failed with exit code $LASTEXITCODE"
    }

    # Always configure Quadro opt-out via tx.ini (never write legacy tx-no-quadro.txt)
    $txIniPath = Join-Path $usbDir 'tx.ini'
    if ($DisableQuadro) {
        $iniText = ''
        if (Test-Path -LiteralPath $txIniPath -PathType Leaf) {
            $rawIni = Get-Content -LiteralPath $txIniPath -Raw -Encoding UTF8
            if ($null -ne $rawIni) {
                $iniText = ([string]$rawIni).Replace("`r`n", "`n").Replace("`r", "`n")
            }
        }
        if ($iniText -match '(?mi)^\s*quadro(?:\s*=.*|\s*)$') {
            $iniText = [regex]::Replace($iniText, '(?mi)^\s*quadro(?:\s*=.*|\s*)$', 'quadro = false')
            $iniText = $iniText.TrimEnd("`n") + "`n"
        } else {
            $trimmedIni = $iniText.TrimEnd()
            $iniText = if ($trimmedIni) { "$trimmedIni`nquadro = false`n" } else { "quadro = false`n" }
        }
        Write-Utf8NoBom -Path $txIniPath -Content $iniText
        Write-Host "[build] Configured quadro = false in tx.ini"
    }

    $efiPath = Join-Path $usbDir 'EFI\BOOT\BOOTX64.EFI'
    if (-not (Test-Path -LiteralPath $efiPath -PathType Leaf)) {
        throw "Expected staged EFI missing after build: $efiPath"
    }
    $relName = Split-Path -Leaf $relDir
    Copy-Item -LiteralPath $efiPath -Destination (Join-Path $bakDir ("BOOTX64.EFI.$relName.unsigned")) -Force

    # Read nvuu-stick.json if present to populate Ga102Payload metadata
    $stickGa102Payload = if ($Ga102Payload -eq 'aon-all') { 'aon-all' } else { '' }
    $stickJsonPath = Join-Path $usbDir 'nvuu-stick.json'
    if (Test-Path -LiteralPath $stickJsonPath -PathType Leaf) {
        try {
            $rawStick = Get-Content -LiteralPath $stickJsonPath -Raw -Encoding UTF8
            if ($null -ne $rawStick -and $rawStick.Trim()) {
                $stickMeta = $rawStick | ConvertFrom-Json
                if ($null -ne $stickMeta) {
                    $gpProp = $stickMeta.PSObject.Properties['ga102_payload']
                    if ($null -eq $gpProp) {
                        $gpProp = $stickMeta.PSObject.Properties['ga102Payload']
                    }
                    if ($null -ne $gpProp) {
                        $stickGa102Payload = if ($null -ne $gpProp.Value) { [string]$gpProp.Value } else { '' }
                    }
                }
            }
        } catch {}
    }

    return [pscustomobject]@{
        ReleaseDir   = $relDir
        ReleaseTag   = $relName
        UsbRoot      = $usbDir
        EfiPath      = $efiPath
        EfiSha256    = (Get-FileSha256Lower -Path $efiPath)
        Ga102Payload = $stickGa102Payload
    }
}

function Merge-GpuUlTxIni {
    [CmdletBinding()]
    param(
        [string]$ExistingContent = '',
        [string]$StagedContent = '',
        [bool]$HasStagedIni = $false
    )

    $effectiveHasStaged = if ($PSBoundParameters.ContainsKey('HasStagedIni')) {
        $HasStagedIni
    } else {
        -not [string]::IsNullOrWhiteSpace($StagedContent)
    }

    $activeLinePattern = '^\s*([A-Za-z0-9_]+)(?:\s*=\s*(.*)|\s*[#;].*)?$'

    # Parse preserved user lines (non-blank, non-comment, non-managed) from existing tx.ini
    $preservedEntries = @()
    $removedKeysFound = @()
    $seenPreservedExact = New-Object System.Collections.Hashtable ([System.StringComparer]::OrdinalIgnoreCase)
    $seenPreservedNonRepeat = New-Object System.Collections.Hashtable ([System.StringComparer]::OrdinalIgnoreCase)

    if (-not [string]::IsNullOrEmpty($ExistingContent)) {
        $existNorm = $ExistingContent.Replace("`r`n", "`n").Replace("`r", "`n")
        foreach ($rawLine in ($existNorm -split "`n")) {
            $trimmed = $rawLine.Trim()
            if ($trimmed -eq '' -or $trimmed.StartsWith('#') -or $trimmed.StartsWith(';')) {
                continue
            }
            if ($trimmed -match $activeLinePattern) {
                $keyLower = $matches[1].ToLowerInvariant()
                if ($script:GpuUlManagedIniKeys -contains $keyLower) {
                    continue
                }
                if ($script:GpuUlRemovedIniKeys -contains $keyLower) {
                    if ($removedKeysFound -notcontains $keyLower) {
                        $removedKeysFound += $keyLower
                    }
                }
                if ($script:GpuUlRepeatableIniKeys -contains $keyLower) {
                    if (-not $seenPreservedExact.ContainsKey($trimmed)) {
                        $seenPreservedExact[$trimmed] = $true
                        $preservedEntries += [pscustomobject]@{ Key = $keyLower; Line = $trimmed }
                    }
                } else {
                    if (-not $seenPreservedNonRepeat.ContainsKey($keyLower)) {
                        $seenPreservedNonRepeat[$keyLower] = $true
                        $seenPreservedExact[$trimmed] = $true
                        $preservedEntries += [pscustomobject]@{ Key = $keyLower; Line = $trimmed }
                    }
                }
            }
        }
    }

    foreach ($rk in $removedKeysFound) {
        Write-Warning ("tx.ini contains removed key '{0}': renamed to 'rebar_realloc' in v2.3.0-rc8 and causes INI-REFUSED on rc8+ loaders. Update tx.ini to 'rebar_realloc' before booting." -f $rk)
    }

    $preservedLines = @($preservedEntries | ForEach-Object { $_.Line })
    $finalContent = ''
    $shouldWrite = $false
    $modified = $false
    $appendedLines = @()
    $strippedManagedOnly = $false

    if ($effectiveHasStaged) {
        $stagedNorm = if ($null -ne $StagedContent) {
            $StagedContent.Replace("`r`n", "`n").Replace("`r", "`n")
        } else {
            ''
        }
        $stagedKeys = New-Object System.Collections.Hashtable ([System.StringComparer]::OrdinalIgnoreCase)
        $stagedExact = New-Object System.Collections.Hashtable ([System.StringComparer]::OrdinalIgnoreCase)

        foreach ($rawLine in ($stagedNorm -split "`n")) {
            $trimmed = $rawLine.Trim()
            if ($trimmed -eq '' -or $trimmed.StartsWith('#') -or $trimmed.StartsWith(';')) {
                continue
            }
            if ($trimmed -match $activeLinePattern) {
                $keyLower = $matches[1].ToLowerInvariant()
                $stagedKeys[$keyLower] = $true
                $stagedExact[$trimmed] = $true
            }
        }

        foreach ($entry in $preservedEntries) {
            if ($script:GpuUlRepeatableIniKeys -contains $entry.Key) {
                if (-not $stagedExact.ContainsKey($entry.Line)) {
                    $stagedExact[$entry.Line] = $true
                    $appendedLines += $entry.Line
                }
            } else {
                if (-not $stagedKeys.ContainsKey($entry.Key)) {
                    $stagedKeys[$entry.Key] = $true
                    $appendedLines += $entry.Line
                }
            }
        }

        $baseText = $stagedNorm.TrimEnd("`n")
        if ($appendedLines.Count -gt 0) {
            $joinedAppend = $appendedLines -join "`n"
            $finalContent = if ($baseText) { "$baseText`n$joinedAppend`n" } else { "$joinedAppend`n" }
            $modified = $true
        } else {
            $finalContent = if ($baseText) { "$baseText`n" } else { '' }
        }
        $shouldWrite = $true
    } elseif ($preservedLines.Count -gt 0) {
        $finalContent = ($preservedLines -join "`n") + "`n"
        $shouldWrite = $true
        $modified = $true
        $appendedLines = @($preservedLines)
        $strippedManagedOnly = $true
    }

    $activeKeys = @()
    if (-not [string]::IsNullOrEmpty($finalContent)) {
        $seenActive = New-Object System.Collections.Hashtable ([System.StringComparer]::OrdinalIgnoreCase)
        foreach ($rawLine in ($finalContent -split "`n")) {
            $trimmed = $rawLine.Trim()
            if ($trimmed -eq '' -or $trimmed.StartsWith('#') -or $trimmed.StartsWith(';')) {
                continue
            }
            if ($trimmed -match $activeLinePattern) {
                $keyLower = $matches[1].ToLowerInvariant()
                if (-not $seenActive.ContainsKey($keyLower)) {
                    $seenActive[$keyLower] = $true
                    $activeKeys += $keyLower
                }
            }
        }
    }

    return [pscustomobject]@{
        Content             = $finalContent
        ShouldWrite         = $shouldWrite
        Modified            = $modified
        PreservedLines      = @($preservedLines)
        AppendedLines       = @($appendedLines)
        RemovedKeys         = @($removedKeysFound)
        ActiveKeys          = @($activeKeys)
        StrippedManagedOnly = $strippedManagedOnly
    }
}

function Deploy-StagedToTarget {
    param(
        [Parameter(Mandatory = $true)]
        [string]$SourceRoot,
        [Parameter(Mandatory = $true)]
        [string]$TargetPath,
        [Parameter(Mandatory = $true)]
        [string]$BackupDir,
        [switch]$SkipFat32VolumeCheck
    )

    if (-not (Test-Path -LiteralPath $SourceRoot -PathType Container)) {
        throw "Source staging root not found: $SourceRoot"
    }

    Assert-SafeTargetDirectory -TargetPath $TargetPath -SkipFat32VolumeCheck:$SkipFat32VolumeCheck

    # Never allow private keys into a bootable FAT32 target
    $forbiddenSecrets = @(Get-ChildItem -LiteralPath $SourceRoot -File -Recurse |
        Where-Object { $_.Extension -match '^\.(pfx|p12|key)$' })
    if ($forbiddenSecrets.Count -gt 0) {
        throw ("REFUSED: SourceRoot contains private key file(s): " + (($forbiddenSecrets | ForEach-Object { $_.Name }) -join ', '))
    }

    New-Item -ItemType Directory -Force -Path $BackupDir | Out-Null
    $dstEfi = Join-Path $TargetPath 'EFI\BOOT\BOOTX64.EFI'
    if (Test-Path -LiteralPath $dstEfi -PathType Leaf) {
        $stamp = Get-Date -Format 'yyyyMMdd-HHmmss'
        $bakName = "BOOTX64.EFI.target-bak-$stamp.efi"
        Copy-Item -LiteralPath $dstEfi -Destination (Join-Path $BackupDir $bakName) -Force
        Write-Host "[deploy] Backed up previous BOOTX64.EFI -> $(Join-Path $BackupDir $bakName)"
    }

    # Snapshot existing target tx.ini before copying so custom user arms survive deterministically
    $dstIniPath = Join-Path $TargetPath 'tx.ini'
    $existingIniText = ''
    if (Test-Path -LiteralPath $dstIniPath -PathType Leaf) {
        $rawExisting = Get-Content -LiteralPath $dstIniPath -Raw -Encoding UTF8
        if ($null -ne $rawExisting) {
            $existingIniText = [string]$rawExisting
        }
    }

    # Remove retired/managed legacy markers when not present in SourceRoot
    foreach ($legacyMarker in @('tx-ada-feat-only.txt', 'tx-no-quadro.txt', 'tx-quadro.txt', 'i_know_what_i_am_doing.txt')) {
        $srcMarker = Join-Path $SourceRoot $legacyMarker
        $dstMarker = Join-Path $TargetPath $legacyMarker
        if (-not (Test-Path -LiteralPath $srcMarker) -and (Test-Path -LiteralPath $dstMarker)) {
            Remove-Item -LiteralPath $dstMarker -Force
            Write-Host "[deploy] Removed retired/managed marker $dstMarker"
        }
    }

    $srcRootTrim = $SourceRoot.TrimEnd('\')
    $srcFiles = @(Get-ChildItem -LiteralPath $SourceRoot -File -Recurse | Sort-Object FullName)
    $copied = @()
    foreach ($f in $srcFiles) {
        $rel = $f.FullName.Substring($srcRootTrim.Length).TrimStart('\')
        $dst = Join-Path $TargetPath $rel
        $dstParent = Split-Path -Parent $dst
        if ($dstParent -and -not (Test-Path -LiteralPath $dstParent)) {
            New-Item -ItemType Directory -Force -Path $dstParent | Out-Null
        }
        Copy-Item -LiteralPath $f.FullName -Destination $dst -Force
        $hSrc = Get-FileSha256Lower -Path $f.FullName
        $hDst = Get-FileSha256Lower -Path $dst
        if ($hSrc -ne $hDst) {
            throw "Post-copy SHA-256 mismatch for '$rel': src=$hSrc dst=$hDst"
        }
        $copied += [pscustomobject]@{
            RelativePath = $rel
            Bytes        = (Get-Item -LiteralPath $dst).Length
            Sha256       = $hDst
        }
    }

    # Deterministically reconcile TargetPath\tx.ini after copying
    $srcIniPath = Join-Path $SourceRoot 'tx.ini'
    $hasStagedIni = Test-Path -LiteralPath $srcIniPath -PathType Leaf
    $stagedIniText = ''
    if ($hasStagedIni) {
        $rawStaged = Get-Content -LiteralPath $srcIniPath -Raw -Encoding UTF8
        if ($null -ne $rawStaged) {
            $stagedIniText = [string]$rawStaged
        }
    }

    $mergeRes = Merge-GpuUlTxIni -ExistingContent $existingIniText -StagedContent $stagedIniText -HasStagedIni:$hasStagedIni
    if ($hasStagedIni) {
        if ($mergeRes.Modified) {
            Write-Utf8NoBom -Path $dstIniPath -Content $mergeRes.Content
            for ($i = 0; $i -lt $copied.Count; $i++) {
                if ($copied[$i].RelativePath -ieq 'tx.ini') {
                    $copied[$i].Bytes = (Get-Item -LiteralPath $dstIniPath).Length
                    $copied[$i].Sha256 = Get-FileSha256Lower -Path $dstIniPath
                    break
                }
            }
            Write-Host ("[deploy] Preserved custom tx.ini arm(s): " + ($mergeRes.AppendedLines -join '; '))
        }
    } else {
        if ($mergeRes.ShouldWrite) {
            Write-Utf8NoBom -Path $dstIniPath -Content $mergeRes.Content
            Write-Host ("[deploy] Preserved custom tx.ini arm(s) (stripped stale managed keys): " + ($mergeRes.PreservedLines -join '; '))
        } elseif (Test-Path -LiteralPath $dstIniPath) {
            Remove-Item -LiteralPath $dstIniPath -Force
            Write-Host "[deploy] Removed stale config $dstIniPath"
        }
    }

    # Conflict safety warning: check for legacy marker files colliding with active keys in tx.ini
    if (Test-Path -LiteralPath $dstIniPath -PathType Leaf) {
        $conflicts = @()
        foreach ($activeKey in @($mergeRes.ActiveKeys)) {
            if ($script:GpuUlIniMarkerConflictMap.ContainsKey($activeKey)) {
                foreach ($markerFile in $script:GpuUlIniMarkerConflictMap[$activeKey]) {
                    $markerPath = Join-Path $TargetPath $markerFile
                    if (Test-Path -LiteralPath $markerPath -PathType Leaf) {
                        $conflicts += ("key '{0}' vs '{1}'" -f $activeKey, $markerFile)
                    }
                }
            }
        }
        if ($conflicts.Count -gt 0) {
            Write-Warning ("Conflicting legacy marker file(s) found on '{0}' alongside tx.ini ({1}). Mixing tx.ini keys with their legacy marker files causes INI-REFUSED at boot; remove the legacy marker file(s) before booting." -f $TargetPath, ($conflicts -join '; '))
        }
    }

    return ,$copied
}

function Show-UnallocatedDiskSpace {
    Write-Host "=== Local GPT Disks & Unallocated Space (Read-Only) ==="
    $disks = Get-Disk | Sort-Object Number
    $candidates = @()
    foreach ($d in $disks) {
        $totalGb = [math]::Round($d.Size / 1GB, 2)
        $allocGb = [math]::Round($d.AllocatedSize / 1GB, 2)
        $unallocGb = [math]::Round(($d.Size - $d.AllocatedSize) / 1GB, 2)
        Write-Host ("  Disk {0}: {1,-28} {2,-4} Total={3,7} GB  Unallocated={4,7} GB" -f $d.Number, $d.FriendlyName, $d.PartitionStyle, $totalGb, $unallocGb)
        if ($d.PartitionStyle -eq 'GPT' -and $unallocGb -ge 0.6) {
            $candidates += $d
        }
    }
    Write-Host ""
    Write-Host "Note: GPU-UL never creates, shrinks, or formats partitions automatically."
    if ($candidates.Count -gt 0) {
        $pick = ($candidates | Where-Object { -not $_.IsSystem } | Select-Object -First 1)
        if (-not $pick) { $pick = $candidates[0] }
        Write-Host "Example Administrator PowerShell command to create a 512 MB FAT32 NVUNLOCK partition on Disk $($pick.Number) (uses existing unallocated space, zero shrink):"
        Write-Host "  New-Partition -DiskNumber $($pick.Number) -Size 512MB -DriveLetter Z | Format-Volume -FileSystem FAT32 -NewFileSystemLabel 'NVUNLOCK' -Confirm:`$false"
    }
}
