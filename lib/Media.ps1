#requires -Version 5.1
# Media.ps1 - Upstream asset staging, FAT32/ESP safety guards, deployment, and read-only partition guide.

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
        [switch]$DisableQuadro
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

    # Clean retired pre-rc6 marker from staging root
    foreach ($retired in @('tx-ada-feat-only.txt', 'tx-no-quadro.txt', 'tx.ini', 'i_know_what_i_am_doing.txt')) {
        $rp = Join-Path $usbDir $retired
        if (Test-Path -LiteralPath $rp) {
            Remove-Item -LiteralPath $rp -Force
        }
    }

    if (Get-Command Sync-WindowsSystemProxyEnv -ErrorAction SilentlyContinue) {
        [void](Sync-WindowsSystemProxyEnv)
    }
    $autoRunArg = if ($AutoRunSeconds -gt 0) { [string]$AutoRunSeconds } else { 'off' }
    Write-Host "[build] Running upstream make-usbroot.ps1 (Family=$Family, AutoRun=$autoRunArg) ..."
    & $maker -Family $Family -Out $usbDir -Work $inputsDir -AutoRun $autoRunArg -NoMarkerPrompt -NoInstallPrompt
    if ($LASTEXITCODE -and $LASTEXITCODE -ne 0) {
        throw "make-usbroot.ps1 failed with exit code $LASTEXITCODE"
    }

    # Handle optional Quadro opt-out cleanly without mixing tx.ini and legacy marker files
    $txIniPath = Join-Path $usbDir 'tx.ini'
    if ($DisableQuadro) {
        if (Test-Path -LiteralPath $txIniPath -PathType Leaf) {
            $iniText = Get-Content -LiteralPath $txIniPath -Raw -Encoding UTF8
            if ($iniText -notmatch '(?m)^\s*quadro\s*=') {
                $iniText = $iniText.TrimEnd() + "`nquadro = false`n"
                Write-Utf8NoBom -Path $txIniPath -Content $iniText
            }
            Write-Host "[build] Configured quadro = false in tx.ini"
        } else {
            [IO.File]::WriteAllBytes((Join-Path $usbDir 'tx-no-quadro.txt'), [byte[]]@())
            Write-Host "[build] Created empty marker tx-no-quadro.txt"
        }
    }

    $efiPath = Join-Path $usbDir 'EFI\BOOT\BOOTX64.EFI'
    if (-not (Test-Path -LiteralPath $efiPath -PathType Leaf)) {
        throw "Expected staged EFI missing after build: $efiPath"
    }
    $relName = Split-Path -Leaf $relDir
    Copy-Item -LiteralPath $efiPath -Destination (Join-Path $bakDir ("BOOTX64.EFI.$relName.unsigned")) -Force

    return [pscustomobject]@{
        ReleaseDir = $relDir
        ReleaseTag = $relName
        UsbRoot    = $usbDir
        EfiPath    = $efiPath
        EfiSha256  = (Get-FileSha256Lower -Path $efiPath)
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

    # Preserve user custom Turing/GPC tx.ini arms (e.g., tpc_unlock = all-off) across rebuild/deploy
    $preservedIniLines = @()
    $dstIniPath = Join-Path $TargetPath 'tx.ini'
    if (Test-Path -LiteralPath $dstIniPath -PathType Leaf) {
        foreach ($line in (Get-Content -LiteralPath $dstIniPath -Encoding UTF8)) {
            if ($line -match '^\s*(tpc_unlock|tpc_lock|gpc_unlock)\s*=') {
                $preservedIniLines += $line.Trim()
            }
        }
    }

    # Clean retired pre-rc6 marker and keep config files in sync with SourceRoot
    $retiredMarker = Join-Path $TargetPath 'tx-ada-feat-only.txt'
    if (Test-Path -LiteralPath $retiredMarker) {
        Remove-Item -LiteralPath $retiredMarker -Force
        Write-Host "[deploy] Removed retired marker $retiredMarker"
    }
    foreach ($cfgFile in @('tx.ini', 'i_know_what_i_am_doing.txt', 'tx-no-quadro.txt')) {
        $srcCfg = Join-Path $SourceRoot $cfgFile
        $dstCfg = Join-Path $TargetPath $cfgFile
        if (-not (Test-Path -LiteralPath $srcCfg) -and (Test-Path -LiteralPath $dstCfg)) {
            if ($cfgFile -eq 'tx.ini' -and $preservedIniLines.Count -gt 0) {
                continue
            }
            Remove-Item -LiteralPath $dstCfg -Force
            Write-Host "[deploy] Removed stale config $dstCfg"
        }
    }

    $srcFiles = @(Get-ChildItem -LiteralPath $SourceRoot -File -Recurse | Sort-Object FullName)
    $copied = @()
    foreach ($f in $srcFiles) {
        $rel = $f.FullName.Substring($SourceRoot.Length).TrimStart('\')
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

    # Re-apply preserved Turing/GPC tx.ini lines if SourceRoot overwrote tx.ini without them
    if ($preservedIniLines.Count -gt 0 -and (Test-Path -LiteralPath $dstIniPath -PathType Leaf)) {
        $curIni = Get-Content -LiteralPath $dstIniPath -Raw -Encoding UTF8
        $merged = $curIni.Replace("`r`n", "`n").TrimEnd()
        $addedAny = $false
        foreach ($pl in $preservedIniLines) {
            $keyTok = ($pl -split '=')[0].Trim()
            if ($merged -notmatch ("(?m)^\s*" + [regex]::Escape($keyTok) + "\s*=")) {
                $merged = if ($merged) { "$merged`n$pl" } else { $pl }
                $addedAny = $true
            }
        }
        if ($addedAny) {
            Write-Utf8NoBom -Path $dstIniPath -Content ($merged + "`n")
            Write-Host ("[deploy] Preserved custom tx.ini arm(s): " + ($preservedIniLines -join '; '))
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
