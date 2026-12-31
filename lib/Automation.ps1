#requires -Version 5.1
# Automation.ps1 - Optional opt-in Scheduled Task auto-unlock and one-shot UEFI BootNext helper.

$script:GpuUlTaskName = 'GPU-UL-AutoUnlock'

function Get-GpuUlAutoTaskStatus {
    $task = Get-ScheduledTask -TaskName $script:GpuUlTaskName -ErrorAction SilentlyContinue
    if (-not $task) {
        return [pscustomobject]@{
            Installed = $false
            State     = 'NotInstalled'
            Action    = ''
        }
    }
    $act = ''
    if ($task.Actions -and $task.Actions.Count -gt 0) {
        $act = ("{0} {1}" -f $task.Actions[0].Execute, $task.Actions[0].Arguments).Trim()
    }
    return [pscustomobject]@{
        Installed = $true
        State     = [string]$task.State
        Action    = $act
    }
}

function Register-GpuUlAutoTask {
    param(
        [Parameter(Mandatory = $true)]
        [string]$RepoRoot,
        [int]$DelaySeconds = 8,
        [string]$ConfigPath = ''
    )

    Assert-Administrator -ActionName 'installing the GPU-UL auto-unlock Scheduled Task'

    $entry = Join-Path $RepoRoot 'gpu-ul.ps1'
    if (-not (Test-Path -LiteralPath $entry -PathType Leaf)) {
        throw "Entrypoint script not found: $entry"
    }

    $argList = "-NoProfile -NonInteractive -WindowStyle Hidden -ExecutionPolicy Bypass -File `"$entry`" unlock -AutoTask"
    if ($ConfigPath) {
        $argList = "$argList -ConfigPath `"$ConfigPath`""
    }

    $action = New-ScheduledTaskAction -Execute 'powershell.exe' -Argument $argList
    $trigger = New-ScheduledTaskTrigger -AtLogOn
    if ($DelaySeconds -gt 0) {
        $trigger.Delay = ("PT{0}S" -f $DelaySeconds)
    }
    $principal = New-ScheduledTaskPrincipal -UserId $env:USERNAME -LogonType Interactive -RunLevel Highest
    $settings = New-ScheduledTaskSettingsSet -AllowStartIfOnBatteries -DontStopIfGoingOnBatteries -ExecutionTimeLimit (New-TimeSpan -Minutes 3)

    Register-ScheduledTask -TaskName $script:GpuUlTaskName `
        -Action $action `
        -Trigger $trigger `
        -Principal $principal `
        -Settings $settings `
        -Description 'GPU-UL safe post-UEFI Ada OVR unlock (no-op on normal boots when RECONFIG_PLM is closed; single-shot per boot).' `
        -Force | Out-Null

    Write-Host "[auto-task] Installed Scheduled Task '$($script:GpuUlTaskName)' (AtLogOn +${DelaySeconds}s, Highest privileges)."
    Write-Host "[auto-task] Safety: On normal boots (RECONFIG_PLM closed), exits silently with zero GPU writes; per-boot lock prevents retries."
}

function Unregister-GpuUlAutoTask {
    Assert-Administrator -ActionName 'removing the GPU-UL auto-unlock Scheduled Task'
    $existing = Get-ScheduledTask -TaskName $script:GpuUlTaskName -ErrorAction SilentlyContinue
    if ($existing) {
        Unregister-ScheduledTask -TaskName $script:GpuUlTaskName -Confirm:$false
        Write-Host "[auto-task] Removed Scheduled Task '$($script:GpuUlTaskName)'."
    } else {
        Write-Host "[auto-task] Scheduled Task '$($script:GpuUlTaskName)' is not installed."
    }
}

function Select-FirmwareCopyTemplate {
    param(
        [Parameter(Mandatory = $true)]
        [object[]]$Entries
    )
    # Prefer an existing clean 101fffff firmware application entry with a GUID (avoids Windows BCD resumeobject/default baggage)
    foreach ($e in $Entries) {
        if ($e.Identifier -match '^\{[0-9a-fA-F-]{36}\}$' -and $e.Device -and $e.Path) {
            return $e
        }
    }
    foreach ($e in $Entries) {
        if ($e.Identifier -eq '{bootmgr}') {
            return $e
        }
    }
    return $null
}

function New-GpuUlFirmwareEntry {
    param(
        [Parameter(Mandatory = $true)]
        [object[]]$ExistingEntries,
        [Parameter(Mandatory = $true)]
        [string]$TargetDrive,
        [string]$Description = 'GPU-UL NVUNLOCK'
    )

    $letter = Normalize-DriveLetter -Drive $TargetDrive
    $efiPath = "$letter`:\EFI\BOOT\BOOTX64.EFI"
    if (-not (Test-Path -LiteralPath $efiPath -PathType Leaf)) {
        throw "Cannot register UEFI firmware entry: $efiPath does not exist. Run 'gpu-ul.ps1 upgrade' first."
    }

    $tpl = Select-FirmwareCopyTemplate -Entries $ExistingEntries
    if (-not $tpl) {
        throw "No suitable UEFI firmware application template found in bcdedit /enum firmware."
    }

    Write-Host "[bootnext] No existing firmware entry points to $efiPath; creating '$Description' from template $($tpl.Identifier) (permanent displayorder untouched) ..."
    $copyOut = (& bcdedit.exe /copy $tpl.Identifier /d $Description 2>&1) | Out-String
    if ($LASTEXITCODE -ne 0) {
        throw "bcdedit /copy $($tpl.Identifier) failed (exit $LASTEXITCODE): $copyOut"
    }
    if ($copyOut -notmatch '(\{[0-9a-fA-F-]{36}\})') {
        throw "Could not parse new firmware GUID from bcdedit /copy output: $copyOut"
    }
    $newGuid = $matches[1]

    & bcdedit.exe /set $newGuid device ("partition=$letter`:") | Out-Null
    if ($LASTEXITCODE -ne 0) {
        throw "bcdedit /set $newGuid device partition=$letter`: failed (exit $LASTEXITCODE)"
    }
    & bcdedit.exe /set $newGuid path '\EFI\BOOT\BOOTX64.EFI' | Out-Null
    if ($LASTEXITCODE -ne 0) {
        throw "bcdedit /set $newGuid path \EFI\BOOT\BOOTX64.EFI failed (exit $LASTEXITCODE)"
    }

    Write-Host "[bootnext] Created UEFI entry $newGuid -> partition=$letter`: \EFI\BOOT\BOOTX64.EFI"
    return [pscustomobject]@{
        Identifier  = $newGuid
        Description = $Description
        Device      = ("partition=$letter`:")
        Path        = '\EFI\BOOT\BOOTX64.EFI'
        Raw         = ''
    }
}

function Invoke-RebootToUnlock {
    param(
        [string]$TargetDrive = '',
        [string]$MatchHint = 'NVUNLOCK',
        [string]$BootGuid = '',
        [switch]$Apply,
        [switch]$RebootNow,
        [int]$RebootDelaySeconds = 5
    )

    Assert-Administrator -ActionName 'inspecting or setting UEFI BootNext (bcdedit /enum firmware)'

    $bcdRaw = (& bcdedit.exe /enum firmware 2>&1) | Out-String
    if ($LASTEXITCODE -ne 0) {
        throw "bcdedit /enum firmware failed (exit $LASTEXITCODE): $bcdRaw"
    }

    $entries = Parse-BcdeditFirmware -Text $bcdRaw
    $selected = $null

    if ($BootGuid) {
        $selected = $entries | Where-Object { $_.Identifier -ieq $BootGuid } | Select-Object -First 1
        if (-not $selected) {
            throw "Firmware boot entry '$BootGuid' not found in bcdedit /enum firmware."
        }
        if ($selected.Path -match 'bootmgfw\.efi' -or $selected.Description -match 'Windows Boot Manager') {
            throw "REFUSED: '$BootGuid' points to Windows Boot Manager, not the unlock loader."
        }
    } else {
        $matchRes = Select-BootNextFirmwareEntry -Entries $entries -TargetDrive $TargetDrive -MatchHint $MatchHint
        if ($matchRes.Status -eq 'Matched') {
            $selected = $matchRes.Selected
        } elseif ($matchRes.Status -eq 'NotFound' -and $TargetDrive -and $Apply) {
            $selected = New-GpuUlFirmwareEntry -ExistingEntries $entries -TargetDrive $TargetDrive
        } elseif ($matchRes.Status -eq 'NotFound' -and $TargetDrive) {
            $letter = Normalize-DriveLetter -Drive $TargetDrive
            Write-Host "[bootnext] No existing firmware entry matched partition=$letter`: yet."
            Write-Host "[bootnext] DRY RUN: Re-run with -Apply to auto-create a safe 'GPU-UL NVUNLOCK' entry for $letter`:\EFI\BOOT\BOOTX64.EFI and arm one-shot BootNext (permanent BootOrder untouched)."
            return [pscustomobject]@{
                Identifier  = '(auto-create on -Apply)'
                Description = 'GPU-UL NVUNLOCK'
                Device      = ("partition=$letter`:")
                Path        = '\EFI\BOOT\BOOTX64.EFI'
                AutoCreate  = $true
            }
        } else {
            Write-Warning $matchRes.Message
            if ($matchRes.Candidates -and $matchRes.Candidates.Count -gt 0) {
                Write-Host "Available non-Windows firmware entries:"
                foreach ($c in $matchRes.Candidates) {
                    Write-Host ("  {0}  desc='{1}'  dev='{2}'  path='{3}'" -f $c.Identifier, $c.Description, $c.Device, $c.Path)
                }
            }
            throw "Could not uniquely identify the unlock firmware entry. Re-run with -BootGuid '{...}'."
        }
    }

    Write-Host "[bootnext] Matched firmware entry:"
    Write-Host "           Identifier  : $($selected.Identifier)"
    Write-Host "           Description : $($selected.Description)"
    Write-Host "           Device      : $($selected.Device)"
    Write-Host "           Path        : $($selected.Path)"

    if (-not $Apply) {
        Write-Host ""
        Write-Host "[bootnext] DRY RUN only (no NVRAM changes made)."
        Write-Host "           To arm one-shot UEFI BootNext (leaves default BootOrder untouched), re-run with -Apply (and optionally -RebootNow)."
        return $selected
    }

    & bcdedit.exe /set '{fwbootmgr}' bootsequence $selected.Identifier
    if ($LASTEXITCODE -ne 0) {
        throw "bcdedit /set {fwbootmgr} bootsequence $($selected.Identifier) failed (exit $LASTEXITCODE)"
    }
    Write-Host "[bootnext] One-shot BootNext armed -> $($selected.Identifier) (permanent BootOrder untouched)."

    if ($RebootNow) {
        Write-Host "[bootnext] Rebooting in $RebootDelaySeconds seconds ..."
        & shutdown.exe /r /t $RebootDelaySeconds /c "GPU-UL one-shot UEFI unlock reboot"
    } else {
        Write-Host "[bootnext] Next reboot will boot $($selected.Identifier) once, then revert to default Windows Boot Manager."
    }

    return $selected
}
