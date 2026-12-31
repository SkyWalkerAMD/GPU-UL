#requires -Version 5.1
<#
.SYNOPSIS
  GPU-UL Native Windows WinForms Visual Console (zero external dependencies; PS 5.1 & PS 7.x).
.EXAMPLE
  .\gpu-ul-gui.ps1
  .\gpu-ul-gui.ps1 -Lang en
  .\gpu-ul-gui.ps1 -SmokeTest
#>
param(
    [ValidateSet('', 'zh', 'en')]
    [string]$Lang = '',
    [string]$ConfigPath = '',
    [switch]$SmokeTest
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

Add-Type -AssemblyName System.Windows.Forms
Add-Type -AssemblyName System.Drawing
[System.Windows.Forms.Application]::EnableVisualStyles()

$script:CurrentLang = if ($Lang) {
    $Lang
} elseif ([Globalization.CultureInfo]::CurrentUICulture.Name -like 'zh*') {
    'zh'
} else {
    'en'
}

$script:GuiStrings = (Get-GpuUlI18nCatalog -LibDir (Join-Path $RepoRoot 'lib')).gui

function Get-UiText {
    param([string]$Key)
    $langObj = $script:GuiStrings.($script:CurrentLang)
    return [string]$langObj.($Key)
}

function Build-GpuUlGuiForm {
    $form = New-Object System.Windows.Forms.Form
    $form.AutoScaleMode = 'Dpi'
    $form.ClientSize = New-Object System.Drawing.Size(1020, 680)
    $form.MinimumSize = New-Object System.Drawing.Size(980, 620)
    $form.StartPosition = 'CenterScreen'
    $form.BackColor = [System.Drawing.Color]::FromArgb(248, 250, 252)
    $form.Font = New-Object System.Drawing.Font('Segoe UI', 9.0)

    # Top Header Panel
    $header = New-Object System.Windows.Forms.Panel
    $header.Dock = 'Top'
    $header.Height = 62
    $header.BackColor = [System.Drawing.Color]::FromArgb(15, 23, 42)
    $form.Controls.Add($header)

    $lblBrand = New-Object System.Windows.Forms.Label
    $lblBrand.Text = 'GPU-UL v0.2.6'
    $lblBrand.ForeColor = [System.Drawing.Color]::White
    $lblBrand.Font = New-Object System.Drawing.Font('Segoe UI', 13.5, [System.Drawing.FontStyle]::Bold)
    $lblBrand.Location = New-Object System.Drawing.Point(18, 17)
    $lblBrand.AutoSize = $true
    $header.Controls.Add($lblBrand)

    $lblBadge = New-Object System.Windows.Forms.Label
    $lblBadge.Text = '...'
    $lblBadge.ForeColor = [System.Drawing.Color]::White
    $lblBadge.BackColor = [System.Drawing.Color]::FromArgb(51, 65, 85)
    $lblBadge.Font = New-Object System.Drawing.Font('Segoe UI', 9.0, [System.Drawing.FontStyle]::Bold)
    $lblBadge.Location = New-Object System.Drawing.Point(185, 18)
    $lblBadge.Size = New-Object System.Drawing.Size(340, 26)
    $lblBadge.TextAlign = 'MiddleCenter'
    $header.Controls.Add($lblBadge)

    $btnLang = New-Object System.Windows.Forms.Button
    $btnLang.Size = New-Object System.Drawing.Size(112, 32)
    $btnLang.Location = New-Object System.Drawing.Point(770, 15)
    $btnLang.Anchor = 'Top, Right'
    $btnLang.FlatStyle = 'Flat'
    $btnLang.FlatAppearance.BorderColor = [System.Drawing.Color]::FromArgb(100, 116, 139)
    $btnLang.BackColor = [System.Drawing.Color]::FromArgb(30, 41, 59)
    $btnLang.ForeColor = [System.Drawing.Color]::White
    $header.Controls.Add($btnLang)

    $btnRefresh = New-Object System.Windows.Forms.Button
    $btnRefresh.Size = New-Object System.Drawing.Size(112, 32)
    $btnRefresh.Location = New-Object System.Drawing.Point(892, 15)
    $btnRefresh.Anchor = 'Top, Right'
    $btnRefresh.FlatStyle = 'Flat'
    $btnRefresh.FlatAppearance.BorderColor = [System.Drawing.Color]::FromArgb(100, 116, 139)
    $btnRefresh.BackColor = [System.Drawing.Color]::FromArgb(51, 65, 85)
    $btnRefresh.ForeColor = [System.Drawing.Color]::White
    $header.Controls.Add($btnRefresh)

    # Status Card GroupBox
    $grpStatus = New-Object System.Windows.Forms.GroupBox
    $grpStatus.Location = New-Object System.Drawing.Point(16, 74)
    $grpStatus.Size = New-Object System.Drawing.Size(988, 168)
    $grpStatus.Anchor = 'Top, Left, Right'
    $grpStatus.BackColor = [System.Drawing.Color]::White
    $form.Controls.Add($grpStatus)

    $rows = @('Gpu', 'Release', 'Media', 'Audit', 'Task', 'Next')
    $lblKeys = @{}
    $lblVals = @{}
    for ($i = 0; $i -lt $rows.Count; $i++) {
        $k = $rows[$i]
        $y = 24 + ($i * 23)
        $lk = New-Object System.Windows.Forms.Label
        $lk.Location = New-Object System.Drawing.Point(14, $y)
        $lk.Size = New-Object System.Drawing.Size(156, 20)
        $lk.ForeColor = [System.Drawing.Color]::FromArgb(71, 85, 105)
        $lk.Font = New-Object System.Drawing.Font('Segoe UI', 9.0, [System.Drawing.FontStyle]::Bold)
        $grpStatus.Controls.Add($lk)
        $lblKeys[$k] = $lk

        $lv = New-Object System.Windows.Forms.Label
        $lv.Location = New-Object System.Drawing.Point(176, $y)
        $lv.Size = New-Object System.Drawing.Size(796, 20)
        $lv.Anchor = 'Top, Left, Right'
        $lv.ForeColor = [System.Drawing.Color]::FromArgb(15, 23, 42)
        $grpStatus.Controls.Add($lv)
        $lblVals[$k] = $lv
    }

    # Primary One-Click Action Bar
    $pnlPrimary = New-Object System.Windows.Forms.FlowLayoutPanel
    $pnlPrimary.Location = New-Object System.Drawing.Point(16, 250)
    $pnlPrimary.Size = New-Object System.Drawing.Size(988, 48)
    $pnlPrimary.Anchor = 'Top, Left, Right'
    $pnlPrimary.WrapContents = $false
    $form.Controls.Add($pnlPrimary)

    function New-ActionButton {
        param([int]$Width, [int]$Red, [int]$Green, [int]$Blue, [bool]$Bold = $true)
        $btn = New-Object System.Windows.Forms.Button
        $btn.Size = New-Object System.Drawing.Size($Width, 40)
        $btn.FlatStyle = 'Flat'
        $btn.FlatAppearance.BorderSize = 0
        $btn.BackColor = [System.Drawing.Color]::FromArgb($Red, $Green, $Blue)
        $btn.ForeColor = [System.Drawing.Color]::White
        $btn.Margin = New-Object System.Windows.Forms.Padding(0, 2, 10, 2)
        if ($Bold) {
            $btn.Font = New-Object System.Drawing.Font('Segoe UI', 9.5, [System.Drawing.FontStyle]::Bold)
        }
        return $btn
    }

    $btnSmart   = New-ActionButton -Width 244 -Red 22  -Green 163 -Blue 74
    $btnReboot  = New-ActionButton -Width 214 -Red 37  -Green 99  -Blue 235
    $btnUpgrade = New-ActionButton -Width 204 -Red 79  -Green 70  -Blue 229
    $btnVerify  = New-ActionButton -Width 196 -Red 13  -Green 148 -Blue 136
    $btnStop    = New-ActionButton -Width 82  -Red 220 -Green 38  -Blue 38
    $btnStop.Enabled = $false

    [void]$pnlPrimary.Controls.Add($btnSmart)
    [void]$pnlPrimary.Controls.Add($btnReboot)
    [void]$pnlPrimary.Controls.Add($btnUpgrade)
    [void]$pnlPrimary.Controls.Add($btnVerify)
    [void]$pnlPrimary.Controls.Add($btnStop)

    # Secondary Controls Row (FlowLayoutPanel avoids HiDPI wrap/clip issues)
    $pnlSec = New-Object System.Windows.Forms.FlowLayoutPanel
    $pnlSec.Location = New-Object System.Drawing.Point(16, 304)
    $pnlSec.Size = New-Object System.Drawing.Size(988, 42)
    $pnlSec.Anchor = 'Top, Left, Right'
    $pnlSec.WrapContents = $false
    $form.Controls.Add($pnlSec)

    function New-ToolButton {
        param([int]$Width)
        $tb = New-Object System.Windows.Forms.Button
        $tb.Size = New-Object System.Drawing.Size($Width, 32)
        $tb.Margin = New-Object System.Windows.Forms.Padding(0, 4, 6, 4)
        $tb.UseVisualStyleBackColor = $true
        return $tb
    }

    $btnWizard    = New-ToolButton -Width 112
    $btnPartGuide = New-ToolButton -Width 112
    $btnAutoTask  = New-ToolButton -Width 142
    $btnShortcut  = New-ToolButton -Width 136

    $lblAutoRun = New-Object System.Windows.Forms.Label
    $lblAutoRun.Size = New-Object System.Drawing.Size(88, 32)
    $lblAutoRun.Margin = New-Object System.Windows.Forms.Padding(4, 4, 2, 4)
    $lblAutoRun.TextAlign = 'MiddleRight'

    $cmbAutoRun = New-Object System.Windows.Forms.ComboBox
    $cmbAutoRun.Size = New-Object System.Drawing.Size(180, 28)
    $cmbAutoRun.Margin = New-Object System.Windows.Forms.Padding(0, 7, 6, 4)
    $cmbAutoRun.DropDownStyle = 'DropDownList'

    $btnApplyAR = New-ToolButton -Width 92
    $btnClear   = New-ToolButton -Width 82

    [void]$pnlSec.Controls.Add($btnWizard)
    [void]$pnlSec.Controls.Add($btnPartGuide)
    [void]$pnlSec.Controls.Add($btnAutoTask)
    [void]$pnlSec.Controls.Add($btnShortcut)
    [void]$pnlSec.Controls.Add($lblAutoRun)
    [void]$pnlSec.Controls.Add($cmbAutoRun)
    [void]$pnlSec.Controls.Add($btnApplyAR)
    [void]$pnlSec.Controls.Add($btnClear)

    # Live Output Log Box
    $grpLog = New-Object System.Windows.Forms.GroupBox
    $grpLog.Location = New-Object System.Drawing.Point(16, 352)
    $grpLog.Size = New-Object System.Drawing.Size(988, 312)
    $grpLog.Anchor = 'Top, Bottom, Left, Right'
    $form.Controls.Add($grpLog)

    $txtLog = New-Object System.Windows.Forms.TextBox
    $txtLog.Multiline = $true
    $txtLog.ReadOnly = $true
    $txtLog.ScrollBars = 'Both'
    $txtLog.WordWrap = $false
    $txtLog.Dock = 'Fill'
    $txtLog.BackColor = [System.Drawing.Color]::FromArgb(15, 23, 42)
    $txtLog.ForeColor = [System.Drawing.Color]::FromArgb(226, 232, 240)
    $txtLog.Font = New-Object System.Drawing.Font('Consolas', 9.5)
    $grpLog.Controls.Add($txtLog)

    return [pscustomobject]@{
        Form         = $form
        LblBadge     = $lblBadge
        BtnLang      = $btnLang
        BtnRefresh   = $btnRefresh
        GrpStatus    = $grpStatus
        GrpLog       = $grpLog
        LblKeys      = $lblKeys
        LblVals      = $lblVals
        BtnSmart     = $btnSmart
        BtnReboot    = $btnReboot
        BtnUpgrade   = $btnUpgrade
        BtnVerify    = $btnVerify
        BtnStop      = $btnStop
        BtnWizard    = $btnWizard
        BtnPartGuide = $btnPartGuide
        BtnAutoTask  = $btnAutoTask
        BtnShortcut  = $btnShortcut
        LblAutoRun   = $lblAutoRun
        CmbAutoRun   = $cmbAutoRun
        BtnApplyAR   = $btnApplyAR
        BtnClear     = $btnClear
        TxtLog       = $txtLog
    }
}

$ui = Build-GpuUlGuiForm
$script:LastSnapshot = $null
$script:LastPlan = $null
$script:ActiveRunner = $null
$script:CliPath = Join-Path $RepoRoot 'gpu-ul.ps1'

function Append-GuiLog {
    param([string]$Line)
    if ($null -eq $Line) { return }
    $ui.TxtLog.AppendText($Line + "`r`n")
    $ui.TxtLog.SelectionStart = $ui.TxtLog.TextLength
    $ui.TxtLog.ScrollToCaret()
}

function Apply-Localization {
    $ui.Form.Text = Get-UiText 'WindowTitle'
    $ui.BtnLang.Text = Get-UiText 'LangToggle'
    $ui.BtnRefresh.Text = Get-UiText 'Refresh'
    $ui.GrpStatus.Text = Get-UiText 'StatusHeader'
    $ui.GrpLog.Text = Get-UiText 'LogHeader'
    $ui.LblKeys['Gpu'].Text = Get-UiText 'LblGpu'
    $ui.LblKeys['Release'].Text = Get-UiText 'LblRelease'
    $ui.LblKeys['Media'].Text = Get-UiText 'LblMedia'
    $ui.LblKeys['Audit'].Text = Get-UiText 'LblAudit'
    $ui.LblKeys['Task'].Text = Get-UiText 'LblTask'
    $ui.LblKeys['Next'].Text = Get-UiText 'LblNext'
    $ui.BtnReboot.Text = Get-UiText 'RebootBtn'
    $ui.BtnUpgrade.Text = Get-UiText 'UpgradeBtn'
    $ui.BtnVerify.Text = Get-UiText 'VerifyBtn'
    $ui.BtnStop.Text = Get-UiText 'StopBtn'
    $ui.BtnWizard.Text = Get-UiText 'WizardBtn'
    $ui.BtnPartGuide.Text = Get-UiText 'PartGuideBtn'
    $ui.BtnShortcut.Text = Get-UiText 'ShortcutBtn'
    $ui.BtnClear.Text = Get-UiText 'ClearLogBtn'
    $ui.LblAutoRun.Text = Get-UiText 'AutoRunLabel'
    $ui.BtnApplyAR.Text = Get-UiText 'AutoRunApply'

    $prevIdx = $ui.CmbAutoRun.SelectedIndex
    $ui.CmbAutoRun.Items.Clear()
    [void]$ui.CmbAutoRun.Items.Add((Get-UiText 'AutoRunOpt0'))
    [void]$ui.CmbAutoRun.Items.Add((Get-UiText 'AutoRunOpt3'))
    [void]$ui.CmbAutoRun.Items.Add((Get-UiText 'AutoRunOpt5'))
    if ($prevIdx -ge 0 -and $prevIdx -lt 3) {
        $ui.CmbAutoRun.SelectedIndex = $prevIdx
    } else {
        $ui.CmbAutoRun.SelectedIndex = 0
    }

    if ($script:LastSnapshot -and $script:LastPlan) {
        Render-Snapshot -Snap $script:LastSnapshot -Plan $script:LastPlan
    }
}

function Render-Snapshot {
    param($Snap, $Plan)

    $gpuTxt = if ($Snap.LiveGpuName) { $Snap.LiveGpuName } else { '(none detected)' }
    if ($Snap.LiveDriverVersion) { $gpuTxt += " (Driver $($Snap.LiveDriverVersion))" }
    if ($Snap.LiveCudaSMs -gt 0) { $gpuTxt += " | $($Snap.LiveCudaSMs) SMs / $($Snap.LiveCudaCores) CUDA" }
    $ui.LblVals['Gpu'].Text = $gpuTxt

    $relTxt = if ($Snap.ActiveRelease) { $Snap.ActiveRelease } else { Get-UiText 'NotConfigured' }
    if ($Snap.SsdiagName) { $relTxt += "  |  $($Snap.SsdiagName)" }
    $ui.LblVals['Release'].Text = $relTxt

    $mediaTxt = if ($Snap.TargetDrive) {
        if ($Snap.TargetEfiExists) {
            "$($Snap.TargetDrive)\EFI\BOOT\BOOTX64.EFI  |  $($Snap.TargetEfiSigner)  |  SHA256=$($Snap.TargetEfiSha256)..."
        } else {
            "$($Snap.TargetDrive)\ (BOOTX64.EFI missing)"
        }
    } else {
        Get-UiText 'NotConfigured'
    }
    $ui.LblVals['Media'].Text = $mediaTxt

    $ui.LblVals['Audit'].Text = if ($Snap.LoaderLogExists) { $Snap.LoaderLogSummary } else { '(no loader.log on target)' }
    $isTuring = [bool]($Snap.PSObject.Properties.Match('IsTuringGpu').Count -gt 0 -and $Snap.IsTuringGpu)
    if ($isTuring) {
        if ($Snap.AutoTaskInstalled) {
            $ui.LblVals['Task'].Text = Get-UiText 'TaskTuringInstalledWarn'
            $ui.BtnAutoTask.Text = Get-UiText 'AutoTaskOn'
            $ui.BtnAutoTask.Enabled = ($null -eq $script:ActiveRunner)
        } else {
            $ui.LblVals['Task'].Text = Get-UiText 'TaskTuringNotNeeded'
            $ui.BtnAutoTask.Text = Get-UiText 'AutoTaskNotNeededBtn'
            $ui.BtnAutoTask.Enabled = $false
        }
    } else {
        $ui.LblVals['Task'].Text = if ($Snap.AutoTaskInstalled) { Get-UiText 'InstalledReady' } else { Get-UiText 'NotInstalled' }
        $ui.BtnAutoTask.Text = if ($Snap.AutoTaskInstalled) { Get-UiText 'AutoTaskOn' } else { Get-UiText 'AutoTaskOff' }
        $ui.BtnAutoTask.Enabled = ($null -eq $script:ActiveRunner)
    }

    $planTitle = if ($script:CurrentLang -eq 'zh') { $Plan.TitleZh } else { $Plan.TitleEn }
    $planBtn = if ($script:CurrentLang -eq 'zh') { $Plan.ButtonZh } else { $Plan.ButtonEn }
    $ui.LblVals['Next'].Text = $planTitle
    $ui.BtnSmart.Text = $planBtn
    $ui.LblBadge.Text = $planTitle

    switch ($Plan.Stage) {
        'AlreadyUnlocked' { $ui.LblBadge.BackColor = [System.Drawing.Color]::FromArgb(22, 163, 74) }
        'UnlockNow'       { $ui.LblBadge.BackColor = [System.Drawing.Color]::FromArgb(217, 119, 6) }
        'RebootToUnlock'  { $ui.LblBadge.BackColor = [System.Drawing.Color]::FromArgb(37, 99, 235) }
        default           { $ui.LblBadge.BackColor = [System.Drawing.Color]::FromArgb(100, 116, 139) }
    }

    if ($Snap.AutoRunSeconds -eq 3) { $ui.CmbAutoRun.SelectedIndex = 1 }
    elseif ($Snap.AutoRunSeconds -ge 5) { $ui.CmbAutoRun.SelectedIndex = 2 }
    else { $ui.CmbAutoRun.SelectedIndex = 0 }
}

function Refresh-GuiState {
    param([switch]$SkipCuda)
    try {
        $snap = Get-GpuUlLiveSnapshot -RepoRoot $RepoRoot -ConfigPath $ConfigPath -IncludeFastCuda:(-not $SkipCuda)
        $plan = Resolve-OneClickPlan -Snapshot $snap
        $script:LastSnapshot = $snap
        $script:LastPlan = $plan
        Render-Snapshot -Snap $snap -Plan $plan
    } catch {
        Append-GuiLog ("[refresh] ERROR: " + $_.Exception.Message)
    }
}

function Set-UiButtonsEnabled {
    param([bool]$Enabled)
    foreach ($b in @($ui.BtnSmart, $ui.BtnReboot, $ui.BtnUpgrade, $ui.BtnVerify, $ui.BtnWizard, $ui.BtnPartGuide, $ui.BtnAutoTask, $ui.BtnShortcut, $ui.BtnApplyAR, $ui.BtnRefresh)) {
        $b.Enabled = $Enabled
    }
    if ($Enabled -and $script:LastSnapshot -and ($script:LastSnapshot.PSObject.Properties.Match('IsTuringGpu').Count -gt 0) -and $script:LastSnapshot.IsTuringGpu -and (-not $script:LastSnapshot.AutoTaskInstalled)) {
        $ui.BtnAutoTask.Enabled = $false
    }
    $ui.BtnStop.Enabled = (-not $Enabled)
}

$timer = New-Object System.Windows.Forms.Timer
$timer.Interval = 80
$timer.Add_Tick({
    if ($null -eq $script:ActiveRunner) {
        $timer.Stop()
        Set-UiButtonsEnabled -Enabled $true
        return
    }

    $line = $null
    $drained = 0
    while ($drained -lt 100 -and $script:ActiveRunner.Lines.TryDequeue([ref]$line)) {
        Append-GuiLog $line
        $drained++
    }

    if ($script:ActiveRunner.HasExited) {
        $rc = $script:ActiveRunner.ExitCode
        while ($script:ActiveRunner.Lines.TryDequeue([ref]$line)) {
            Append-GuiLog $line
        }
        try {
            $script:ActiveRunner.Dispose()
        } catch {}
        $script:ActiveRunner = $null
        $timer.Stop()
        Append-GuiLog ("--- Done (exit={0}) ---" -f $rc)
        try {
            Refresh-GuiState
        } finally {
            Set-UiButtonsEnabled -Enabled $true
        }
    }
})

function Start-GuiCliProcess {
    param(
        [Parameter(Mandatory = $true)]
        [string]$CliArguments,
        [switch]$RequireElevation
    )

    if ($null -ne $script:ActiveRunner) {
        [System.Windows.Forms.MessageBox]::Show((Get-UiText 'BusyMsg'), 'GPU-UL', 'OK', 'Information') | Out-Null
        return
    }

    $cfgArg = if ($ConfigPath) { " -ConfigPath `"$ConfigPath`"" } else { '' }
    $fullArgs = "-NoProfile -ExecutionPolicy Bypass -File `"$($script:CliPath)`" $CliArguments$cfgArg"

    if ($RequireElevation -and -not (Test-IsAdministrator)) {
        Append-GuiLog ("[UAC] Launching elevated command: gpu-ul.ps1 $CliArguments")
        $uacId = [guid]::NewGuid().ToString('N')
        $uacLog = Join-Path ([IO.Path]::GetTempPath()) "gpu-ul-uac-$uacId.log"
        $uacWrapper = Join-Path ([IO.Path]::GetTempPath()) "gpu-ul-uac-$uacId.ps1"
        $wrapCode = @"
`$ErrorActionPreference = 'Continue'
& powershell.exe $fullArgs *>&1 | Tee-Object -FilePath '$uacLog'
exit `$LASTEXITCODE
"@
        Write-Utf8NoBom -Path $uacWrapper -Content ($wrapCode.Replace("`r`n", "`n") + "`n")
        try {
            $p = Start-Process -FilePath 'powershell.exe' -ArgumentList "-NoProfile -ExecutionPolicy Bypass -File `"$uacWrapper`"" -Verb RunAs -PassThru -Wait
            if (Test-Path -LiteralPath $uacLog -PathType Leaf) {
                $captured = Get-Content -LiteralPath $uacLog -Encoding Default -ErrorAction SilentlyContinue
                foreach ($cl in @($captured)) { Append-GuiLog ([string]$cl) }
            }
            Append-GuiLog ("[UAC] Elevated command exited with code $($p.ExitCode)")
        } catch {
            Append-GuiLog ("[UAC] Cancelled or failed: $($_.Exception.Message)")
        } finally {
            Remove-Item -LiteralPath $uacLog, $uacWrapper -Force -ErrorAction SilentlyContinue
        }
        Refresh-GuiState
        return
    }

    Append-GuiLog ("> gpu-ul.ps1 $CliArguments")
    Set-UiButtonsEnabled -Enabled $false
    try {
        $runner = New-GpuUlAsyncProcessRunner
        $runner.Start('powershell.exe', $fullArgs, $RepoRoot)
        $script:ActiveRunner = $runner
        $timer.Start()
    } catch {
        Append-GuiLog ("[ERR] Failed to start process: " + $_.Exception.Message)
        Set-UiButtonsEnabled -Enabled $true
    }
}

function Show-SetupWizardDialog {
    $disc = Get-GpuUlSystemDiscovery -RepoRoot $RepoRoot
    $curCfg = Get-GpuUlConfig -RepoRoot $RepoRoot -ConfigPath $ConfigPath

    $dlg = New-Object System.Windows.Forms.Form
    $dlg.AutoScaleMode = 'Dpi'
    $dlg.Text = Get-UiText 'WizardTitle'
    $dlg.ClientSize = New-Object System.Drawing.Size(540, 320)
    $dlg.StartPosition = 'CenterParent'
    $dlg.FormBorderStyle = 'FixedDialog'
    $dlg.MaximizeBox = $false
    $dlg.MinimizeBox = $false

    $fields = @(
        @{ Key = 'Work';  Label = (Get-UiText 'WizardWork');  Val = $(if ($curCfg.workRoot) { $curCfg.workRoot } else { $disc.SuggestedWorkRoot }) },
        @{ Key = 'Drive'; Label = (Get-UiText 'WizardDrive'); Val = $(if ($curCfg.targetDrive) { $curCfg.targetDrive } elseif ($disc.Fat32Candidates.Count -gt 0) { $disc.Fat32Candidates[0].DriveLetter } else { 'Z:' }) },
        @{ Key = 'DevId'; Label = (Get-UiText 'WizardDevId'); Val = $(if ($curCfg.targetDeviceId) { $curCfg.targetDeviceId } else { $disc.DeviceId }) },
        @{ Key = 'ExpSm'; Label = (Get-UiText 'WizardExpSm'); Val = [string]$curCfg.expectedUnlockedSMs },
        @{ Key = 'Hint';  Label = (Get-UiText 'WizardHint');  Val = $(if ($curCfg.bootNextMatchHint) { $curCfg.bootNextMatchHint } else { 'NVUNLOCK' }) }
    )

    $boxes = @{}
    for ($i = 0; $i -lt $fields.Count; $i++) {
        $y = 16 + ($i * 38)
        $l = New-Object System.Windows.Forms.Label
        $l.Text = $fields[$i].Label
        $l.Location = New-Object System.Drawing.Point(16, ($y + 4))
        $l.Size = New-Object System.Drawing.Size(215, 22)
        $dlg.Controls.Add($l)

        $tb = New-Object System.Windows.Forms.TextBox
        $tb.Text = $fields[$i].Val
        $tb.Location = New-Object System.Drawing.Point(236, $y)
        $tb.Size = New-Object System.Drawing.Size(284, 24)
        $dlg.Controls.Add($tb)
        $boxes[$fields[$i].Key] = $tb
    }

    $lblFat = New-Object System.Windows.Forms.Label
    $lblFat.Location = New-Object System.Drawing.Point(16, 212)
    $lblFat.Size = New-Object System.Drawing.Size(504, 42)
    $lblFat.ForeColor = if ($disc.Fat32Candidates.Count -gt 0) { [System.Drawing.Color]::FromArgb(22, 101, 52) } else { [System.Drawing.Color]::FromArgb(180, 83, 9) }
    if ($disc.Fat32Candidates.Count -gt 0) {
        $fatStr = ($disc.Fat32Candidates | ForEach-Object { "$($_.DriveLetter) [$($_.Label), $($_.SizeMB) MB]" }) -join ', '
        $lblFat.Text = (Get-UiText 'WizardFatFound') + $fatStr
    } else {
        $lblFat.Text = Get-UiText 'WizardFatNone'
    }
    $dlg.Controls.Add($lblFat)

    $btnOk = New-Object System.Windows.Forms.Button
    $btnOk.Text = Get-UiText 'WizardSave'
    $btnOk.Location = New-Object System.Drawing.Point(270, 268)
    $btnOk.Size = New-Object System.Drawing.Size(155, 34)
    $btnOk.DialogResult = 'OK'
    $dlg.Controls.Add($btnOk)

    $btnCan = New-Object System.Windows.Forms.Button
    $btnCan.Text = Get-UiText 'WizardCancel'
    $btnCan.Location = New-Object System.Drawing.Point(435, 268)
    $btnCan.Size = New-Object System.Drawing.Size(85, 34)
    $btnCan.DialogResult = 'Cancel'
    $dlg.Controls.Add($btnCan)
    $dlg.AcceptButton = $btnOk
    $dlg.CancelButton = $btnCan

    if ($dlg.ShowDialog($ui.Form) -eq 'OK') {
        $savePath = if ($ConfigPath) { $ConfigPath } else { Join-Path $RepoRoot 'config.local.json' }
        $expInt = 0
        [void][int]::TryParse($boxes['ExpSm'].Text.Trim(), [ref]$expInt)
        $newObj = New-GpuUlConfigObject `
            -WorkRoot $boxes['Work'].Text.Trim() `
            -TargetDrive $boxes['Drive'].Text.Trim() `
            -Family $curCfg.family `
            -ReleaseChannel $curCfg.releaseChannel `
            -PinnedTag $curCfg.pinnedTag `
            -TargetDeviceId $boxes['DevId'].Text.Trim() `
            -TargetGpcs @($curCfg.targetGpcs) `
            -ExpectedUnlockedSMs $expInt `
            -CertSubject $(if ($curCfg.certSubject) { $curCfg.certSubject } else { $disc.ExistingCertSubj }) `
            -CertThumbprint $(if ($curCfg.certThumbprint) { $curCfg.certThumbprint } else { $disc.ExistingCertThumb }) `
            -AutoRunSeconds ([int]$curCfg.autoRunSeconds) `
            -DisableQuadro ([bool]$curCfg.disableQuadro) `
            -FixBlankStartMenu ([bool]$curCfg.fixBlankStartMenu) `
            -BootNextMatchHint $boxes['Hint'].Text.Trim() `
            -AutoTaskDelaySeconds ([int]$curCfg.autoTaskDelaySeconds)
        [void](Save-GpuUlLocalConfig -Path $savePath -ConfigObject $newObj)
        Append-GuiLog "[wizard] Saved local config: $savePath"
        Refresh-GuiState
    }
    $dlg.Dispose()
}

# Wire Event Handlers
$ui.BtnLang.Add_Click({
    $script:CurrentLang = if ($script:CurrentLang -eq 'zh') { 'en' } else { 'zh' }
    Apply-Localization
})

$ui.BtnRefresh.Add_Click({ Refresh-GuiState })
$ui.BtnClear.Add_Click({ $ui.TxtLog.Clear() })
$ui.BtnWizard.Add_Click({ Show-SetupWizardDialog })
$ui.BtnPartGuide.Add_Click({ Start-GuiCliProcess -CliArguments 'partition-guide' })
$ui.BtnUpgrade.Add_Click({ Start-GuiCliProcess -CliArguments 'upgrade' })
$ui.BtnVerify.Add_Click({ Start-GuiCliProcess -CliArguments 'verify' })

$ui.BtnStop.Add_Click({
    if ($null -ne $script:ActiveRunner) {
        $script:ActiveRunner.Cancel()
        Append-GuiLog (Get-UiText 'StoppedMsg')
    }
})

$ui.BtnAutoTask.Add_Click({
    $act = if ($script:LastSnapshot -and $script:LastSnapshot.AutoTaskInstalled) { 'remove' } else { 'install' }
    Start-GuiCliProcess -CliArguments "auto-task -TaskAction $act" -RequireElevation
})

$ui.BtnShortcut.Add_Click({
    try {
        $made = Install-GpuUlDesktopShortcuts -RepoRoot $RepoRoot
        $names = ($made | ForEach-Object { "  - $($_.Path)" }) -join "`n"
        Append-GuiLog "[shortcut] Created desktop shortcuts:`n$names"
        [System.Windows.Forms.MessageBox]::Show(((Get-UiText 'ShortcutDone') + $names), 'GPU-UL', 'OK', 'Information') | Out-Null
    } catch {
        Append-GuiLog "[shortcut] ERROR: $($_.Exception.Message)"
        [System.Windows.Forms.MessageBox]::Show($_.Exception.Message, 'GPU-UL Error', 'OK', 'Error') | Out-Null
    }
})

$ui.BtnApplyAR.Add_Click({
    $sec = switch ($ui.CmbAutoRun.SelectedIndex) { 1 { 3 } 2 { 5 } default { 0 } }
    $ans = [System.Windows.Forms.MessageBox]::Show((Get-UiText 'ConfirmApplyAR'), 'GPU-UL', 'YesNo', 'Question')
    if ($ans -ne 'Yes') { return }
    try {
        $cfgFile = if ($ConfigPath) { $ConfigPath } else { Join-Path $RepoRoot 'config.local.json' }
        [void](Set-GpuUlAutoRunConfig -ConfigPath $cfgFile -AutoRunSeconds $sec)
        Append-GuiLog "[config] Set autoRunSeconds = $sec in $cfgFile; rebuilding, signing, and deploying..."
        Start-GuiCliProcess -CliArguments 'oneclick -RebuildOnly'
    } catch {
        Append-GuiLog "[config] ERROR: $($_.Exception.Message)"
        [System.Windows.Forms.MessageBox]::Show($_.Exception.Message, 'GPU-UL Error', 'OK', 'Error') | Out-Null
    }
})

$ui.BtnReboot.Add_Click({
    $isTuring = ($script:LastSnapshot -and ($script:LastSnapshot.PSObject.Properties.Match('IsTuringGpu').Count -gt 0) -and $script:LastSnapshot.IsTuringGpu)
    $promptKey = if ($isTuring) { 'ConfirmRebootTuring' } else { 'ConfirmReboot' }
    $ans = [System.Windows.Forms.MessageBox]::Show((Get-UiText $promptKey), 'GPU-UL', 'YesNo', 'Warning')
    if ($ans -ne 'Yes') { return }
    Start-GuiCliProcess -CliArguments 'oneclick -RebootUnlock' -RequireElevation
})

$ui.BtnSmart.Add_Click({
    if (-not $script:LastPlan) { Refresh-GuiState }
    switch ($script:LastPlan.Stage) {
        'InitConfig'      { Show-SetupWizardDialog }
        'SyncAndDeploy'   { Start-GuiCliProcess -CliArguments 'upgrade' }
        'UnlockNow'       { Start-GuiCliProcess -CliArguments 'unlock' -RequireElevation }
        'AlreadyUnlocked' { Start-GuiCliProcess -CliArguments 'verify' }
        'RebootToUnlock'  {
            $isTuring = ($script:LastSnapshot -and ($script:LastSnapshot.PSObject.Properties.Match('IsTuringGpu').Count -gt 0) -and $script:LastSnapshot.IsTuringGpu)
            $promptKey = if ($isTuring) { 'ConfirmRebootTuring' } else { 'ConfirmReboot' }
            $ans = [System.Windows.Forms.MessageBox]::Show((Get-UiText $promptKey), 'GPU-UL', 'YesNo', 'Warning')
            if ($ans -eq 'Yes') {
                Start-GuiCliProcess -CliArguments 'oneclick -RebootUnlock' -RequireElevation
            }
        }
    }
})

$ui.Form.Add_FormClosing({
    if ($null -ne $script:ActiveRunner) {
        $script:ActiveRunner.Cancel()
        $script:ActiveRunner.Dispose()
        $script:ActiveRunner = $null
    }
    $timer.Stop()
})

Apply-Localization
if ($SmokeTest) {
    $mockSnap = [pscustomobject]@{
        ConfigPresent = $true; WorkRoot = 'E:\work'; TargetDrive = 'Z:'; ExpectedUnlockedSMs = 78
        AutoRunSeconds = 0; IsTuringGpu = $false; ActiveRelease = 'v2.3.0-rc7'; SsdiagName = 'ssdiag-0.9.14.exe'
        TargetEfiExists = $true; TargetEfiSigner = 'CN=TEST'; TargetEfiSha256 = '0123456789abcdef'
        LoaderLogExists = $true; LoaderLogPassed = $true; LoaderLogSummary = 'PASS (v2.3.0-rc7)'
        AutoTaskInstalled = $true; LiveGpuName = 'NVIDIA GeForce RTX 4080'; LiveDriverVersion = '621.47'
        LiveCudaSMs = 78; LiveCudaCores = 9984
    }
    $mockPlan = Resolve-OneClickPlan -Snapshot $mockSnap
    $script:LastSnapshot = $mockSnap
    $script:LastPlan = $mockPlan
    $script:CurrentLang = 'en'
    Apply-Localization
    $enTitle = $ui.Form.Text
    $script:CurrentLang = 'zh'
    Apply-Localization
    $zhTitle = $ui.Form.Text

    $turingSnap = [pscustomobject]@{
        ConfigPresent = $true; WorkRoot = 'E:\work'; TargetDrive = 'Z:'; ExpectedUnlockedSMs = 0
        AutoRunSeconds = 0; IsTuringGpu = $true; ActiveRelease = 'v2.3.0-rc7'; SsdiagName = 'ssdiag-0.9.14.exe'
        TargetEfiExists = $true; TargetEfiSigner = 'CN=TEST'; TargetEfiSha256 = '0123456789abcdef'
        LoaderLogExists = $true; LoaderLogPassed = $true; LoaderLogSummary = 'PASS (v2.3.0-rc7, Turing)'
        AutoTaskInstalled = $false; LiveGpuName = 'NVIDIA GeForce RTX 2080'; LiveDriverVersion = '560.94'
        LiveCudaSMs = 48; LiveCudaCores = 3072
    }
    $turingPlan = Resolve-OneClickPlan -Snapshot $turingSnap
    Render-Snapshot -Snap $turingSnap -Plan $turingPlan
    $turingBtnDisabled = (-not $ui.BtnAutoTask.Enabled)

    $ui.Form.Dispose()
    $timer.Dispose()
    if (-not $enTitle -or -not $zhTitle -or $enTitle -eq $zhTitle) {
        throw "GUI localization smoke test failed: en='$enTitle' zh='$zhTitle'"
    }
    if (-not $turingBtnDisabled -or $turingPlan.Stage -ne 'AlreadyUnlocked') {
        throw "GUI Turing smoke check failed: Stage=$($turingPlan.Stage) BtnAutoTaskDisabled=$turingBtnDisabled"
    }
    Write-Output "[PASS] GPU-UL WinForms GUI smoke test passed (EN & ZH + Turing awareness verified)"
    exit 0
}

Refresh-GuiState
[void]$ui.Form.ShowDialog()
$timer.Dispose()
$ui.Form.Dispose()
