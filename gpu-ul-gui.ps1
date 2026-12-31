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
    $form.Size = New-Object System.Drawing.Size(920, 680)
    $form.MinimumSize = New-Object System.Drawing.Size(860, 620)
    $form.StartPosition = 'CenterScreen'
    $form.BackColor = [System.Drawing.Color]::FromArgb(248, 250, 252)
    $form.Font = New-Object System.Drawing.Font('Segoe UI', 9.5)

    # Top Header Panel
    $header = New-Object System.Windows.Forms.Panel
    $header.Dock = 'Top'
    $header.Height = 62
    $header.BackColor = [System.Drawing.Color]::FromArgb(15, 23, 42)
    $form.Controls.Add($header)

    $lblBrand = New-Object System.Windows.Forms.Label
    $lblBrand.Text = 'GPU-UL v0.2.0'
    $lblBrand.ForeColor = [System.Drawing.Color]::White
    $lblBrand.Font = New-Object System.Drawing.Font('Segoe UI', 14, [System.Drawing.FontStyle]::Bold)
    $lblBrand.Location = New-Object System.Drawing.Point(18, 16)
    $lblBrand.AutoSize = $true
    $header.Controls.Add($lblBrand)

    $lblBadge = New-Object System.Windows.Forms.Label
    $lblBadge.Text = '...'
    $lblBadge.ForeColor = [System.Drawing.Color]::White
    $lblBadge.BackColor = [System.Drawing.Color]::FromArgb(51, 65, 85)
    $lblBadge.Font = New-Object System.Drawing.Font('Segoe UI', 9, [System.Drawing.FontStyle]::Bold)
    $lblBadge.Location = New-Object System.Drawing.Point(185, 19)
    $lblBadge.Size = New-Object System.Drawing.Size(290, 25)
    $lblBadge.TextAlign = 'MiddleCenter'
    $header.Controls.Add($lblBadge)

    $btnLang = New-Object System.Windows.Forms.Button
    $btnLang.Size = New-Object System.Drawing.Size(110, 32)
    $btnLang.Location = New-Object System.Drawing.Point(665, 15)
    $btnLang.Anchor = 'Top, Right'
    $btnLang.FlatStyle = 'Flat'
    $btnLang.BackColor = [System.Drawing.Color]::FromArgb(30, 41, 59)
    $btnLang.ForeColor = [System.Drawing.Color]::White
    $header.Controls.Add($btnLang)

    $btnRefresh = New-Object System.Windows.Forms.Button
    $btnRefresh.Size = New-Object System.Drawing.Size(110, 32)
    $btnRefresh.Location = New-Object System.Drawing.Point(785, 15)
    $btnRefresh.Anchor = 'Top, Right'
    $btnRefresh.FlatStyle = 'Flat'
    $btnRefresh.BackColor = [System.Drawing.Color]::FromArgb(30, 41, 59)
    $btnRefresh.ForeColor = [System.Drawing.Color]::White
    $header.Controls.Add($btnRefresh)

    # Status Card GroupBox
    $grpStatus = New-Object System.Windows.Forms.GroupBox
    $grpStatus.Location = New-Object System.Drawing.Point(16, 74)
    $grpStatus.Size = New-Object System.Drawing.Size(872, 168)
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
        $lk.Size = New-Object System.Drawing.Size(150, 20)
        $lk.ForeColor = [System.Drawing.Color]::FromArgb(71, 85, 105)
        $lk.Font = New-Object System.Drawing.Font('Segoe UI', 9, [System.Drawing.FontStyle]::Bold)
        $grpStatus.Controls.Add($lk)
        $lblKeys[$k] = $lk

        $lv = New-Object System.Windows.Forms.Label
        $lv.Location = New-Object System.Drawing.Point(170, $y)
        $lv.Size = New-Object System.Drawing.Size(686, 20)
        $lv.Anchor = 'Top, Left, Right'
        $lv.ForeColor = [System.Drawing.Color]::FromArgb(15, 23, 42)
        $grpStatus.Controls.Add($lv)
        $lblVals[$k] = $lv
    }

    # Primary One-Click Action Bar
    $pnlPrimary = New-Object System.Windows.Forms.FlowLayoutPanel
    $pnlPrimary.Location = New-Object System.Drawing.Point(16, 252)
    $pnlPrimary.Size = New-Object System.Drawing.Size(872, 48)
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

    $btnSmart   = New-ActionButton -Width 218 -Red 22  -Green 163 -Blue 74
    $btnReboot  = New-ActionButton -Width 218 -Red 37  -Green 99  -Blue 235
    $btnUpgrade = New-ActionButton -Width 205 -Red 79  -Green 70  -Blue 229
    $btnVerify  = New-ActionButton -Width 200 -Red 13  -Green 148 -Blue 136
    [void]$pnlPrimary.Controls.Add($btnSmart)
    [void]$pnlPrimary.Controls.Add($btnReboot)
    [void]$pnlPrimary.Controls.Add($btnUpgrade)
    [void]$pnlPrimary.Controls.Add($btnVerify)

    # Secondary Controls Row
    $pnlSec = New-Object System.Windows.Forms.Panel
    $pnlSec.Location = New-Object System.Drawing.Point(16, 306)
    $pnlSec.Size = New-Object System.Drawing.Size(872, 42)
    $pnlSec.Anchor = 'Top, Left, Right'
    $form.Controls.Add($pnlSec)

    $btnWizard = New-Object System.Windows.Forms.Button
    $btnWizard.Location = New-Object System.Drawing.Point(0, 5)
    $btnWizard.Size = New-Object System.Drawing.Size(118, 30)
    $pnlSec.Controls.Add($btnWizard)

    $btnAutoTask = New-Object System.Windows.Forms.Button
    $btnAutoTask.Location = New-Object System.Drawing.Point(126, 5)
    $btnAutoTask.Size = New-Object System.Drawing.Size(156, 30)
    $pnlSec.Controls.Add($btnAutoTask)

    $btnShortcut = New-Object System.Windows.Forms.Button
    $btnShortcut.Location = New-Object System.Drawing.Point(290, 5)
    $btnShortcut.Size = New-Object System.Drawing.Size(140, 30)
    $pnlSec.Controls.Add($btnShortcut)

    $lblAutoRun = New-Object System.Windows.Forms.Label
    $lblAutoRun.Location = New-Object System.Drawing.Point(440, 11)
    $lblAutoRun.Size = New-Object System.Drawing.Size(118, 20)
    $lblAutoRun.TextAlign = 'MiddleRight'
    $pnlSec.Controls.Add($lblAutoRun)

    $cmbAutoRun = New-Object System.Windows.Forms.ComboBox
    $cmbAutoRun.Location = New-Object System.Drawing.Point(562, 7)
    $cmbAutoRun.Size = New-Object System.Drawing.Size(148, 26)
    $cmbAutoRun.DropDownStyle = 'DropDownList'
    $pnlSec.Controls.Add($cmbAutoRun)

    $btnApplyAR = New-Object System.Windows.Forms.Button
    $btnApplyAR.Location = New-Object System.Drawing.Point(716, 5)
    $btnApplyAR.Size = New-Object System.Drawing.Size(80, 30)
    $pnlSec.Controls.Add($btnApplyAR)

    $btnClear = New-Object System.Windows.Forms.Button
    $btnClear.Location = New-Object System.Drawing.Point(802, 5)
    $btnClear.Size = New-Object System.Drawing.Size(70, 30)
    $btnClear.Anchor = 'Top, Right'
    $pnlSec.Controls.Add($btnClear)

    # Live Output Log Box
    $grpLog = New-Object System.Windows.Forms.GroupBox
    $grpLog.Location = New-Object System.Drawing.Point(16, 354)
    $grpLog.Size = New-Object System.Drawing.Size(872, 274)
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
        Form        = $form
        LblBadge    = $lblBadge
        BtnLang     = $btnLang
        BtnRefresh  = $btnRefresh
        GrpStatus   = $grpStatus
        GrpLog      = $grpLog
        LblKeys     = $lblKeys
        LblVals     = $lblVals
        BtnSmart    = $btnSmart
        BtnReboot   = $btnReboot
        BtnUpgrade  = $btnUpgrade
        BtnVerify   = $btnVerify
        BtnWizard   = $btnWizard
        BtnAutoTask = $btnAutoTask
        BtnShortcut = $btnShortcut
        LblAutoRun  = $lblAutoRun
        CmbAutoRun  = $cmbAutoRun
        BtnApplyAR  = $btnApplyAR
        BtnClear    = $btnClear
        TxtLog      = $txtLog
    }
}

$ui = Build-GpuUlGuiForm
$script:LastSnapshot = $null
$script:LastPlan = $null
$script:ActiveProcess = $null
$script:LogQueue = New-Object 'System.Collections.Concurrent.ConcurrentQueue[string]'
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
    $ui.BtnWizard.Text = Get-UiText 'WizardBtn'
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
    $ui.LblVals['Task'].Text = if ($Snap.AutoTaskInstalled) { Get-UiText 'InstalledReady' } else { Get-UiText 'NotInstalled' }
    $ui.BtnAutoTask.Text = if ($Snap.AutoTaskInstalled) { Get-UiText 'AutoTaskOn' } else { Get-UiText 'AutoTaskOff' }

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
    $snap = Get-GpuUlLiveSnapshot -RepoRoot $RepoRoot -ConfigPath $ConfigPath -IncludeFastCuda:(-not $SkipCuda)
    $plan = Resolve-OneClickPlan -Snapshot $snap
    $script:LastSnapshot = $snap
    $script:LastPlan = $plan
    Render-Snapshot -Snap $snap -Plan $plan
}

function Set-UiButtonsEnabled {
    param([bool]$Enabled)
    foreach ($b in @($ui.BtnSmart, $ui.BtnReboot, $ui.BtnUpgrade, $ui.BtnVerify, $ui.BtnWizard, $ui.BtnAutoTask, $ui.BtnShortcut, $ui.BtnApplyAR, $ui.BtnRefresh)) {
        $b.Enabled = $Enabled
    }
}

$timer = New-Object System.Windows.Forms.Timer
$timer.Interval = 100
$timer.Add_Tick({
    $line = $null
    while ($script:LogQueue.TryDequeue([ref]$line)) {
        Append-GuiLog $line
    }
    if ($null -ne $script:ActiveProcess -and $script:ActiveProcess.HasExited) {
        $rc = $script:ActiveProcess.ExitCode
        $script:ActiveProcess.Dispose()
        $script:ActiveProcess = $null
        $timer.Stop()
        while ($script:LogQueue.TryDequeue([ref]$line)) {
            Append-GuiLog $line
        }
        Append-GuiLog ("--- Done (exit={0}) ---" -f $rc)
        Set-UiButtonsEnabled -Enabled $true
        Refresh-GuiState
    }
})

function Start-GuiCliProcess {
    param(
        [Parameter(Mandatory = $true)]
        [string]$CliArguments,
        [switch]$RequireElevation
    )

    if ($null -ne $script:ActiveProcess) {
        [System.Windows.Forms.MessageBox]::Show((Get-UiText 'BusyMsg'), 'GPU-UL', 'OK', 'Information') | Out-Null
        return
    }

    $cfgArg = if ($ConfigPath) { " -ConfigPath `"$ConfigPath`"" } else { '' }
    $fullArgs = "-NoProfile -ExecutionPolicy Bypass -File `"$($script:CliPath)`" $CliArguments$cfgArg"

    if ($RequireElevation -and -not (Test-IsAdministrator)) {
        Append-GuiLog ("[UAC] Launching elevated command: gpu-ul.ps1 $CliArguments")
        try {
            $p = Start-Process -FilePath 'powershell.exe' -ArgumentList $fullArgs -Verb RunAs -PassThru -Wait
            Append-GuiLog ("[UAC] Elevated command exited with code $($p.ExitCode)")
        } catch {
            Append-GuiLog ("[UAC] Cancelled or failed: $($_.Exception.Message)")
        }
        Refresh-GuiState
        return
    }

    Append-GuiLog ("> gpu-ul.ps1 $CliArguments")
    Set-UiButtonsEnabled -Enabled $false

    $psi = New-Object System.Diagnostics.ProcessStartInfo
    $psi.FileName = 'powershell.exe'
    $psi.Arguments = $fullArgs
    $psi.WorkingDirectory = $RepoRoot
    $psi.UseShellExecute = $false
    $psi.CreateNoWindow = $true
    $psi.RedirectStandardOutput = $true
    $psi.RedirectStandardError = $true

    $proc = New-Object System.Diagnostics.Process
    $proc.StartInfo = $psi

    $outHandler = [System.Diagnostics.DataReceivedEventHandler]{
        param($sender, $e)
        if ($null -ne $e.Data) { $script:LogQueue.Enqueue($e.Data) }
    }
    $errHandler = [System.Diagnostics.DataReceivedEventHandler]{
        param($sender, $e)
        if ($null -ne $e.Data) { $script:LogQueue.Enqueue('[ERR] ' + $e.Data) }
    }
    $proc.add_OutputDataReceived($outHandler)
    $proc.add_ErrorDataReceived($errHandler)
    [void]$proc.Start()
    $proc.BeginOutputReadLine()
    $proc.BeginErrorReadLine()
    $script:ActiveProcess = $proc
    $timer.Start()
}

function Show-SetupWizardDialog {
    $disc = Get-GpuUlSystemDiscovery -RepoRoot $RepoRoot
    $curCfg = Get-GpuUlConfig -RepoRoot $RepoRoot -ConfigPath $ConfigPath

    $dlg = New-Object System.Windows.Forms.Form
    $dlg.Text = Get-UiText 'WizardTitle'
    $dlg.Size = New-Object System.Drawing.Size(520, 310)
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
        $y = 18 + ($i * 40)
        $l = New-Object System.Windows.Forms.Label
        $l.Text = $fields[$i].Label
        $l.Location = New-Object System.Drawing.Point(16, ($y + 4))
        $l.Size = New-Object System.Drawing.Size(210, 22)
        $dlg.Controls.Add($l)

        $tb = New-Object System.Windows.Forms.TextBox
        $tb.Text = $fields[$i].Val
        $tb.Location = New-Object System.Drawing.Point(230, $y)
        $tb.Size = New-Object System.Drawing.Size(260, 24)
        $dlg.Controls.Add($tb)
        $boxes[$fields[$i].Key] = $tb
    }

    $btnOk = New-Object System.Windows.Forms.Button
    $btnOk.Text = Get-UiText 'WizardSave'
    $btnOk.Location = New-Object System.Drawing.Point(250, 225)
    $btnOk.Size = New-Object System.Drawing.Size(145, 32)
    $btnOk.DialogResult = 'OK'
    $dlg.Controls.Add($btnOk)

    $btnCan = New-Object System.Windows.Forms.Button
    $btnCan.Text = Get-UiText 'WizardCancel'
    $btnCan.Location = New-Object System.Drawing.Point(405, 225)
    $btnCan.Size = New-Object System.Drawing.Size(85, 32)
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
$ui.BtnUpgrade.Add_Click({ Start-GuiCliProcess -CliArguments 'upgrade' })
$ui.BtnVerify.Add_Click({ Start-GuiCliProcess -CliArguments 'verify' })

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
        Start-GuiCliProcess -CliArguments "oneclick -RebuildOnly"
    } catch {
        Append-GuiLog "[config] ERROR: $($_.Exception.Message)"
        [System.Windows.Forms.MessageBox]::Show($_.Exception.Message, 'GPU-UL Error', 'OK', 'Error') | Out-Null
    }
})

$ui.BtnReboot.Add_Click({
    $ans = [System.Windows.Forms.MessageBox]::Show((Get-UiText 'ConfirmReboot'), 'GPU-UL', 'YesNo', 'Warning')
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
            $ans = [System.Windows.Forms.MessageBox]::Show((Get-UiText 'ConfirmReboot'), 'GPU-UL', 'YesNo', 'Warning')
            if ($ans -eq 'Yes') {
                Start-GuiCliProcess -CliArguments 'oneclick -RebootUnlock' -RequireElevation
            }
        }
    }
})

Apply-Localization
if ($SmokeTest) {
    # Headless verification for CI / automated tests (builds UI, binds snapshot, toggles EN/ZH, disposes)
    $mockSnap = [pscustomobject]@{
        ConfigPresent = $true; WorkRoot = 'E:\work'; TargetDrive = 'Z:'; ExpectedUnlockedSMs = 78
        AutoRunSeconds = 0; ActiveRelease = 'v2.3.0-rc7'; SsdiagName = 'ssdiag-0.9.14.exe'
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
    $ui.Form.Dispose()
    $timer.Dispose()
    if (-not $enTitle -or -not $zhTitle -or $enTitle -eq $zhTitle) {
        throw "GUI localization smoke test failed: en='$enTitle' zh='$zhTitle'"
    }
    Write-Output "[PASS] GPU-UL WinForms GUI smoke test passed (EN & ZH rendered and disposed cleanly)"
    exit 0
}

Refresh-GuiState
[void]$ui.Form.ShowDialog()
$timer.Dispose()
$ui.Form.Dispose()
