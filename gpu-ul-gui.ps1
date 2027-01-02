#requires -Version 5.1
<#
.SYNOPSIS
  GPU-UL Native Windows WinForms Visual Console (zero external dependencies; PS 5.1 & PS 7.x).
  Follows the Windows light/dark app theme, shows a 5-step progress bar, live nvidia-smi telemetry,
  an SM/TPC core map, color-coded status rows, and a color-coded log. Status refresh runs in a
  background runspace and elevated (UAC) tasks stream their output live, so the window never freezes.
.EXAMPLE
  .\gpu-ul-gui.ps1
  .\gpu-ul-gui.ps1 -Lang en -Theme dark
  .\gpu-ul-gui.ps1 -SmokeTest
  .\gpu-ul-gui.ps1 -SmokeTest -SnapshotDir D:\shots
#>
param(
    [ValidateSet('', 'zh', 'en')]
    [string]$Lang = '',
    [string]$ConfigPath = '',
    [ValidateSet('', 'dark', 'light')]
    [string]$Theme = '',
    [switch]$SmokeTest,
    [string]$SnapshotDir = ''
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
. (Join-Path $RepoRoot 'lib\GuiSupport.ps1')

Add-Type -AssemblyName System.Windows.Forms
Add-Type -AssemblyName System.Drawing
[System.Windows.Forms.Application]::EnableVisualStyles()
Initialize-GpuUlGuiNative

$script:CurrentLang = if ($Lang) {
    $Lang
} elseif ([Globalization.CultureInfo]::CurrentUICulture.Name -like 'zh*') {
    'zh'
} else {
    'en'
}

$script:GuiStrings = (Get-GpuUlI18nCatalog -LibDir (Join-Path $RepoRoot 'lib')).gui
$script:ThemeMode = Get-GpuUlSystemTheme -Override $Theme
$script:Palette = Get-GpuUlThemePalette -Mode $script:ThemeMode
$script:Sym = @{
    Dot   = [string][char]0x25CF
    Check = [string][char]0x2713
    Deg   = [string][char]0x00B0
    Sep   = ' ' + [char]0x00B7 + ' '
}
$script:Fonts = @{
    Base  = New-Object System.Drawing.Font('Segoe UI', 9.0)
    Bold  = New-Object System.Drawing.Font('Segoe UI', 9.0, [System.Drawing.FontStyle]::Bold)
    Title = New-Object System.Drawing.Font('Segoe UI', 9.75, [System.Drawing.FontStyle]::Bold)
    Small = New-Object System.Drawing.Font('Segoe UI', 8.25)
    Value = New-Object System.Drawing.Font('Segoe UI', 9.75, [System.Drawing.FontStyle]::Bold)
    Dot   = New-Object System.Drawing.Font('Segoe UI', 13.0)
    Brand = New-Object System.Drawing.Font('Segoe UI', 13.5, [System.Drawing.FontStyle]::Bold)
    Mono  = New-Object System.Drawing.Font('Consolas', 9.5)
}

$script:LastSnapshot = $null
$script:LastPlan = $null
$script:Topology = $null
$script:Telemetry = $null
$script:TelemetryState = 'waiting'
$script:TelemetryStamp = ''
$script:TelemetryError = ''
$script:TelemetrySeq = -1
$script:MaxGpuClk = 0.0
$script:MaxMemClk = 0.0
$script:TelHistory = New-GpuUlTelemetryHistory -MaxPoints 30
$script:TopoCells = @()
$script:TopoHoverKey = ''
$script:LogCollapsed = $false
$script:LogExpandedHeight = 0
$script:SplitReady = $false
$script:ActiveRunner = $null
$script:ActiveUac = $null
$script:BgJob = $null
$script:BgRunspace = $null
$script:RefreshPending = $false
$script:Poller = $null
$script:CliPath = Join-Path $RepoRoot 'gpu-ul.ps1'
$script:GuiCfg = Get-GpuUlConfig -RepoRoot $RepoRoot -ConfigPath $ConfigPath

function Get-UiText {
    param([string]$Key)
    $langObj = $script:GuiStrings.($script:CurrentLang)
    return [string]$langObj.($Key)
}

function Enable-GpuUlDoubleBuffer {
    param([System.Windows.Forms.Control]$Control)
    $flags = [System.Reflection.BindingFlags]'Instance, NonPublic'
    $styles = [System.Windows.Forms.ControlStyles]'OptimizedDoubleBuffer, AllPaintingInWmPaint, UserPaint, ResizeRedraw'
    $m = $Control.GetType().GetMethod('SetStyle', $flags)
    if ($m) { [void]$m.Invoke($Control, @($styles, $true)) }
}

function New-GpuUlTable {
    param([string[]]$Cols, [string[]]$Rows)
    $t = New-Object System.Windows.Forms.TableLayoutPanel
    $t.Dock = 'Fill'
    $t.Margin = New-Object System.Windows.Forms.Padding(0)
    $t.Padding = New-Object System.Windows.Forms.Padding(0)
    $t.ColumnCount = $Cols.Count
    $t.RowCount = $Rows.Count
    foreach ($spec in $Cols) {
        $parts = $spec.Split(':')
        $st = if ($parts[0] -eq 'P') { 'Percent' } elseif ($parts[0] -eq 'A') { 'Absolute' } else { 'AutoSize' }
        [void]$t.ColumnStyles.Add((New-Object System.Windows.Forms.ColumnStyle($st, [single]$parts[1])))
    }
    foreach ($spec in $Rows) {
        $parts = $spec.Split(':')
        $st = if ($parts[0] -eq 'P') { 'Percent' } elseif ($parts[0] -eq 'A') { 'Absolute' } else { 'AutoSize' }
        [void]$t.RowStyles.Add((New-Object System.Windows.Forms.RowStyle($st, [single]$parts[1])))
    }
    return $t
}

function New-GpuUlCard {
    param([int]$ExtraButtons = 0)
    $card = New-Object System.Windows.Forms.Panel
    $card.Dock = 'Fill'
    $card.Margin = New-Object System.Windows.Forms.Padding(6, 4, 6, 4)
    $card.Padding = New-Object System.Windows.Forms.Padding(1)
    Enable-GpuUlDoubleBuffer -Control $card
    $card.Add_Paint({
        param($s, $e)
        $pen = New-Object System.Drawing.Pen($script:Palette.Border)
        $e.Graphics.DrawRectangle($pen, 0, 0, $s.Width - 1, $s.Height - 1)
        $pen.Dispose()
    })

    $cols = @('P:100')
    for ($i = 0; $i -lt $ExtraButtons; $i++) { $cols += 'A:96' }
    $head = New-GpuUlTable -Cols $cols -Rows @('P:100')
    $head.Dock = 'Top'
    $head.Height = 32
    $head.Padding = New-Object System.Windows.Forms.Padding(10, 3, 6, 3)

    $title = New-Object System.Windows.Forms.Label
    $title.UseMnemonic = $false
    $title.Dock = 'Fill'
    $title.TextAlign = 'MiddleLeft'
    $title.Font = $script:Fonts.Title
    $title.AutoEllipsis = $true
    $head.Controls.Add($title, 0, 0)

    $buttons = @()
    for ($i = 0; $i -lt $ExtraButtons; $i++) {
        $b = New-Object System.Windows.Forms.Button
        $b.Dock = 'Fill'
        $b.Margin = New-Object System.Windows.Forms.Padding(4, 0, 0, 0)
        $b.FlatStyle = 'Flat'
        $b.Font = $script:Fonts.Small
        $head.Controls.Add($b, ($i + 1), 0)
        $buttons += $b
    }

    $body = New-Object System.Windows.Forms.Panel
    $body.Dock = 'Fill'
    $body.Padding = New-Object System.Windows.Forms.Padding(10, 2, 10, 8)

    $card.Controls.Add($head)
    $card.Controls.Add($body)
    $body.BringToFront()

    return [pscustomobject]@{ Card = $card; Head = $head; Title = $title; Body = $body; Buttons = $buttons }
}

function New-GpuUlPaintPanel {
    $p = New-Object System.Windows.Forms.Panel
    $p.Dock = 'Fill'
    $p.Margin = New-Object System.Windows.Forms.Padding(0)
    Enable-GpuUlDoubleBuffer -Control $p
    return $p
}

function Mix-GpuUlColor {
    param([System.Drawing.Color]$A, [System.Drawing.Color]$B, [double]$T)
    $r = [int]($A.R + ($B.R - $A.R) * $T)
    $g = [int]($A.G + ($B.G - $A.G) * $T)
    $bl = [int]($A.B + ($B.B - $A.B) * $T)
    return [System.Drawing.Color]::FromArgb($r, $g, $bl)
}

function Update-ActionButtonColor {
    param([System.Windows.Forms.Button]$Button)
    if ($null -eq $Button.Tag) { return }
    $base = [System.Drawing.Color]$Button.Tag
    if ($Button.Enabled) {
        $Button.BackColor = $base
        $Button.ForeColor = [System.Drawing.Color]::White
    } else {
        $Button.BackColor = Mix-GpuUlColor -A $base -B $script:Palette.FormBack -T 0.6
        $Button.ForeColor = Mix-GpuUlColor -A ([System.Drawing.Color]::White) -B $script:Palette.FormBack -T 0.35
    }
}

function New-ActionButton {
    param([int]$Width, [int]$Red, [int]$Green, [int]$Blue)
    $btn = New-Object System.Windows.Forms.Button
    $btn.UseMnemonic = $false
    $btn.Size = New-Object System.Drawing.Size($Width, 40)
    $btn.FlatStyle = 'Flat'
    $btn.FlatAppearance.BorderSize = 0
    $btn.Tag = [System.Drawing.Color]::FromArgb($Red, $Green, $Blue)
    $btn.BackColor = $btn.Tag
    $btn.ForeColor = [System.Drawing.Color]::White
    $btn.Margin = New-Object System.Windows.Forms.Padding(0, 4, 10, 4)
    $btn.Font = New-Object System.Drawing.Font('Segoe UI', 9.5, [System.Drawing.FontStyle]::Bold)
    $btn.Add_EnabledChanged({ param($s, $e) Update-ActionButtonColor -Button $s })
    return $btn
}

function New-ToolButton {
    param([int]$Width)
    $tb = New-Object System.Windows.Forms.Button
    $tb.UseMnemonic = $false
    $tb.Size = New-Object System.Drawing.Size($Width, 32)
    $tb.Margin = New-Object System.Windows.Forms.Padding(0, 5, 6, 5)
    $tb.FlatStyle = 'Flat'
    return $tb
}

function Build-GpuUlGuiForm {
    $form = New-Object System.Windows.Forms.Form
    $form.AutoScaleDimensions = New-Object System.Drawing.SizeF(96, 96)
    $form.AutoScaleMode = 'Dpi'
    $form.Font = $script:Fonts.Base
    $form.ClientSize = New-Object System.Drawing.Size(1120, 840)
    $form.MinimumSize = New-Object System.Drawing.Size(1000, 760)
    $form.StartPosition = 'CenterScreen'
    $tip = New-Object System.Windows.Forms.ToolTip
    $topoTip = New-Object System.Windows.Forms.ToolTip
    $topoTip.UseAnimation = $false
    $topoTip.UseFading = $false

    $root = New-GpuUlTable -Cols @('P:100') -Rows @('A:58', 'A:52', 'P:100')
    $root.Padding = New-Object System.Windows.Forms.Padding(0)
    $form.Controls.Add($root)

    # Row 0: header bar
    $header = New-GpuUlTable -Cols @('A:176', 'P:100', 'A:220', 'A:124', 'A:124') -Rows @('P:100')
    $header.Padding = New-Object System.Windows.Forms.Padding(14, 12, 14, 12)
    $root.Controls.Add($header, 0, 0)

    $lblBrand = New-Object System.Windows.Forms.Label
    $lblBrand.Text = 'GPU-UL v0.2.9'
    $lblBrand.Font = $script:Fonts.Brand
    $lblBrand.Dock = 'Fill'
    $lblBrand.TextAlign = 'MiddleLeft'
    $header.Controls.Add($lblBrand, 0, 0)

    $lblBadge = New-Object System.Windows.Forms.Label
    $lblBadge.UseMnemonic = $false
    $lblBadge.Text = '...'
    $lblBadge.ForeColor = [System.Drawing.Color]::White
    $lblBadge.Font = $script:Fonts.Bold
    $lblBadge.Dock = 'Fill'
    $lblBadge.Margin = New-Object System.Windows.Forms.Padding(0, 0, 18, 0)
    $lblBadge.TextAlign = 'MiddleCenter'
    $lblBadge.AutoEllipsis = $true
    $header.Controls.Add($lblBadge, 1, 0)

    $lblTheme = New-Object System.Windows.Forms.Label
    $lblTheme.Dock = 'Fill'
    $lblTheme.TextAlign = 'MiddleRight'
    $lblTheme.Font = $script:Fonts.Small
    $lblTheme.Margin = New-Object System.Windows.Forms.Padding(0, 0, 10, 0)
    $header.Controls.Add($lblTheme, 2, 0)

    $btnLang = New-Object System.Windows.Forms.Button
    $btnLang.Dock = 'Fill'
    $btnLang.FlatStyle = 'Flat'
    $btnLang.Margin = New-Object System.Windows.Forms.Padding(0, 0, 8, 0)
    $header.Controls.Add($btnLang, 3, 0)

    $btnRefresh = New-Object System.Windows.Forms.Button
    $btnRefresh.Dock = 'Fill'
    $btnRefresh.FlatStyle = 'Flat'
    $btnRefresh.Margin = New-Object System.Windows.Forms.Padding(0)
    $header.Controls.Add($btnRefresh, 4, 0)

    # Row 1: 5-step progress bar
    $stepCard = New-Object System.Windows.Forms.Panel
    $stepCard.Dock = 'Fill'
    $stepCard.Margin = New-Object System.Windows.Forms.Padding(14, 8, 14, 2)
    Enable-GpuUlDoubleBuffer -Control $stepCard
    $root.Controls.Add($stepCard, 0, 1)

    # Row 2: resizable split - upper dashboard (cards + actions) / lower collapsible log
    $split = New-Object System.Windows.Forms.SplitContainer
    $split.Dock = 'Fill'
    $split.Margin = New-Object System.Windows.Forms.Padding(0)
    $split.Orientation = 'Horizontal'
    $split.SplitterWidth = 8
    $split.FixedPanel = 'Panel2'
    $split.TabStop = $false
    Enable-GpuUlDoubleBuffer -Control $split
    $root.Controls.Add($split, 0, 2)

    $upper = New-GpuUlTable -Cols @('P:100') -Rows @('P:100', 'A:52', 'A:46')
    $split.Panel1.Controls.Add($upper)

    # Upper row 0: status + core map (left) and live telemetry (right)
    $middle = New-GpuUlTable -Cols @('P:57', 'P:43') -Rows @('P:100')
    $middle.Margin = New-Object System.Windows.Forms.Padding(8, 0, 8, 0)
    $upper.Controls.Add($middle, 0, 0)
    $leftCol = New-GpuUlTable -Cols @('P:100') -Rows @('P:42', 'P:58')
    $middle.Controls.Add($leftCol, 0, 0)

    $cardStatus = New-GpuUlCard
    $leftCol.Controls.Add($cardStatus.Card, 0, 0)
    $statusGrid = New-GpuUlTable -Cols @('A:20', 'A:150', 'P:100') -Rows @('P:16.66', 'P:16.66', 'P:16.66', 'P:16.66', 'P:16.66', 'P:16.7')
    $cardStatus.Body.Controls.Add($statusGrid)

    $rows = @('Gpu', 'Release', 'Media', 'Audit', 'Task', 'Next')
    $lblDots = @{}
    $lblKeys = @{}
    $lblVals = @{}
    for ($i = 0; $i -lt $rows.Count; $i++) {
        $k = $rows[$i]
        $ld = New-Object System.Windows.Forms.Label
        $ld.Text = $script:Sym.Dot
        $ld.Font = $script:Fonts.Dot
        $ld.Dock = 'Fill'
        $ld.TextAlign = 'MiddleLeft'
        $ld.Margin = New-Object System.Windows.Forms.Padding(0)
        $statusGrid.Controls.Add($ld, 0, $i)
        $lblDots[$k] = $ld

        $lk = New-Object System.Windows.Forms.Label
        $lk.UseMnemonic = $false
        $lk.Font = $script:Fonts.Bold
        $lk.Dock = 'Fill'
        $lk.TextAlign = 'MiddleLeft'
        $lk.AutoEllipsis = $true
        $lk.Margin = New-Object System.Windows.Forms.Padding(0)
        $statusGrid.Controls.Add($lk, 1, $i)
        $lblKeys[$k] = $lk

        $lv = New-Object System.Windows.Forms.Label
        $lv.UseMnemonic = $false
        $lv.Dock = 'Fill'
        $lv.TextAlign = 'MiddleLeft'
        $lv.AutoEllipsis = $true
        $lv.Margin = New-Object System.Windows.Forms.Padding(0)
        $statusGrid.Controls.Add($lv, 2, $i)
        $lblVals[$k] = $lv
    }

    $cardTopo = New-GpuUlCard -ExtraButtons 1
    $leftCol.Controls.Add($cardTopo.Card, 0, 1)
    $pnlTopo = New-GpuUlPaintPanel
    $cardTopo.Body.Controls.Add($pnlTopo)

    $cardTel = New-GpuUlCard
    $middle.Controls.Add($cardTel.Card, 1, 0)
    $pnlTel = New-GpuUlPaintPanel
    $cardTel.Body.Controls.Add($pnlTel)

    # Row 3: primary one-click actions
    $pnlPrimary = New-Object System.Windows.Forms.FlowLayoutPanel
    $pnlPrimary.Dock = 'Fill'
    $pnlPrimary.WrapContents = $false
    $pnlPrimary.Margin = New-Object System.Windows.Forms.Padding(8, 0, 8, 0)
    $pnlPrimary.Padding = New-Object System.Windows.Forms.Padding(6, 2, 0, 0)
    $upper.Controls.Add($pnlPrimary, 0, 1)

    $btnSmart   = New-ActionButton -Width 256 -Red 22  -Green 163 -Blue 74
    $btnReboot  = New-ActionButton -Width 214 -Red 37  -Green 99  -Blue 235
    $btnUpgrade = New-ActionButton -Width 204 -Red 79  -Green 70  -Blue 229
    $btnVerify  = New-ActionButton -Width 196 -Red 13  -Green 148 -Blue 136
    $btnStop    = New-ActionButton -Width 100 -Red 220 -Green 38  -Blue 38
    $btnStop.Enabled = $false
    foreach ($b in @($btnSmart, $btnReboot, $btnUpgrade, $btnVerify, $btnStop)) { [void]$pnlPrimary.Controls.Add($b) }

    # Row 4: tools
    $pnlSec = New-Object System.Windows.Forms.FlowLayoutPanel
    $pnlSec.Dock = 'Fill'
    $pnlSec.WrapContents = $false
    $pnlSec.Margin = New-Object System.Windows.Forms.Padding(8, 0, 8, 0)
    $pnlSec.Padding = New-Object System.Windows.Forms.Padding(6, 0, 0, 0)
    $upper.Controls.Add($pnlSec, 0, 2)

    $btnWizard    = New-ToolButton -Width 120
    $btnPartGuide = New-ToolButton -Width 120
    $btnAutoTask  = New-ToolButton -Width 150
    $btnShortcut  = New-ToolButton -Width 150
    $lblAutoRun = New-Object System.Windows.Forms.Label
    $lblAutoRun.Size = New-Object System.Drawing.Size(104, 32)
    $lblAutoRun.Margin = New-Object System.Windows.Forms.Padding(10, 5, 4, 5)
    $lblAutoRun.TextAlign = 'MiddleRight'
    $cmbAutoRun = New-Object System.Windows.Forms.ComboBox
    $cmbAutoRun.Size = New-Object System.Drawing.Size(196, 28)
    $cmbAutoRun.Margin = New-Object System.Windows.Forms.Padding(0, 9, 6, 4)
    $cmbAutoRun.DropDownStyle = 'DropDownList'
    $cmbAutoRun.FlatStyle = 'Flat'
    $cmbAutoRun.DrawMode = 'OwnerDrawFixed'
    $cmbAutoRun.Add_DrawItem({
        param($s, $e)
        if ($e.Index -lt 0) { return }
        $selected = (($e.State -band [System.Windows.Forms.DrawItemState]::Selected) -ne 0)
        $bg = if ($selected) { $script:Palette.Accent } else { $script:Palette.ButtonBack }
        $fg = if ($selected) { [System.Drawing.Color]::White } else { $script:Palette.Text }
        $br = New-Object System.Drawing.SolidBrush($bg)
        $e.Graphics.FillRectangle($br, $e.Bounds)
        $br.Dispose()
        $flags = [System.Windows.Forms.TextFormatFlags]'Left, VerticalCenter, SingleLine, EndEllipsis'
        [System.Windows.Forms.TextRenderer]::DrawText($e.Graphics, [string]$s.Items[$e.Index], $s.Font, $e.Bounds, $fg, $flags)
    })
    $btnApplyAR = New-ToolButton -Width 104
    foreach ($c in @($btnWizard, $btnPartGuide, $btnAutoTask, $btnShortcut, $lblAutoRun, $cmbAutoRun, $btnApplyAR)) { [void]$pnlSec.Controls.Add($c) }

    # Lower split panel: color-coded, collapsible log
    $cardLog = New-GpuUlCard -ExtraButtons 4
    $split.Panel2.Padding = New-Object System.Windows.Forms.Padding(14, 0, 14, 10)
    $split.Panel2.Controls.Add($cardLog.Card)
    $cardLog.Body.Padding = New-Object System.Windows.Forms.Padding(1)
    $txtLog = New-Object System.Windows.Forms.RichTextBox
    $txtLog.Dock = 'Fill'
    $txtLog.ReadOnly = $true
    $txtLog.BorderStyle = 'None'
    $txtLog.DetectUrls = $false
    $txtLog.WordWrap = $false
    $txtLog.ScrollBars = 'Both'
    $txtLog.Font = $script:Fonts.Mono
    $cardLog.Body.Controls.Add($txtLog)

    return [pscustomobject]@{
        Form         = $form
        Tip          = $tip
        TopoTip      = $topoTip
        Root         = $root
        Split        = $split
        Upper        = $upper
        Header       = $header
        LblBrand     = $lblBrand
        LblBadge     = $lblBadge
        LblTheme     = $lblTheme
        BtnLang      = $btnLang
        BtnRefresh   = $btnRefresh
        Stepper      = $stepCard
        Cards        = @($cardStatus, $cardTopo, $cardTel, $cardLog)
        CardStatus   = $cardStatus
        CardTopo     = $cardTopo
        CardTel      = $cardTel
        CardLog      = $cardLog
        LblDots      = $lblDots
        LblKeys      = $lblKeys
        LblVals      = $lblVals
        PnlTopo      = $pnlTopo
        PnlTel       = $pnlTel
        BtnScan      = $cardTopo.Buttons[0]
        FlowPanels   = @($pnlPrimary, $pnlSec, $middle, $leftCol, $root, $upper, $split, $split.Panel1, $split.Panel2)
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
        BtnCopyLog   = $cardLog.Buttons[0]
        BtnExportLog = $cardLog.Buttons[1]
        BtnClear     = $cardLog.Buttons[2]
        BtnToggleLog = $cardLog.Buttons[3]
        TxtLog       = $txtLog
    }
}

$ui = Build-GpuUlGuiForm

# ---------------------------------------------------------------------------------------------
# Custom painting (stepper, telemetry, core map)
# ---------------------------------------------------------------------------------------------

function Get-LevelColor {
    param([string]$Level)
    $p = $script:Palette
    switch ($Level) {
        'ok'     { return $p.Ok }
        'warn'   { return $p.Warn }
        'err'    { return $p.Err }
        'accent' { return $p.Accent }
        default  { return $p.Idle }
    }
}

function Get-RatioColor {
    param([double]$Ratio, [double]$WarnAt, [double]$ErrAt)
    if ($Ratio -ge $ErrAt) { return $script:Palette.Err }
    if ($Ratio -ge $WarnAt) { return $script:Palette.Warn }
    return $script:Palette.Ok
}

function Test-SnapshotTuring {
    return ($script:LastSnapshot -and ($script:LastSnapshot.PSObject.Properties.Match('IsTuringGpu').Count -gt 0) -and [bool]$script:LastSnapshot.IsTuringGpu)
}

function Test-SnapshotAmpere {
    return ($script:LastSnapshot -and ($script:LastSnapshot.PSObject.Properties.Match('IsAmpereGpu').Count -gt 0) -and [bool]$script:LastSnapshot.IsAmpereGpu)
}

function Test-SnapshotReadOnly {
    return ($script:LastSnapshot -and ($script:LastSnapshot.PSObject.Properties.Match('IsReadOnlyGpu').Count -gt 0) -and [bool]$script:LastSnapshot.IsReadOnlyGpu)
}

function Draw-GpuUlStepper {
    param([System.Drawing.Graphics]$Gfx, [int]$PanelWidth, [int]$PanelHeight)
    $p = $script:Palette
    $Gfx.Clear($p.Card)
    $pen = New-Object System.Drawing.Pen($p.Border)
    $Gfx.DrawRectangle($pen, 0, 0, $PanelWidth - 1, $PanelHeight - 1)
    $pen.Dispose()
    $Gfx.SmoothingMode = [System.Drawing.Drawing2D.SmoothingMode]::AntiAlias

    $unlockKey = if (Test-SnapshotTuring) {
        'StepUnlockTuring'
    } elseif (Test-SnapshotAmpere) {
        'StepUnlockAmpere'
    } else {
        'StepUnlock'
    }
    $labels = @((Get-UiText 'StepConfig'), (Get-UiText 'StepDeploy'), (Get-UiText 'StepReboot'), (Get-UiText $unlockKey), (Get-UiText 'StepVerify'))
    $stage = if ($script:LastPlan) { [string]$script:LastPlan.Stage } else { '' }
    $idx = Get-OneClickStepIndex -Stage $stage

    $scale = $Gfx.DpiX / 96.0
    $d = [int](22 * $scale)
    $cy = [int]($PanelHeight / 2)
    $seg = ($PanelWidth - 16 * $scale) / 5.0
    $center = [System.Windows.Forms.TextFormatFlags]'HorizontalCenter, VerticalCenter, SingleLine'
    $left = [System.Windows.Forms.TextFormatFlags]'Left, VerticalCenter, SingleLine, EndEllipsis'

    for ($i = 0; $i -lt 5; $i++) {
        $x0 = [int](8 * $scale + $seg * $i + 8 * $scale)
        $state = if ($idx.AllDone -or $i -lt $idx.Current) { 'done' } elseif ($i -eq $idx.Current) { 'cur' } else { 'todo' }
        $fill = switch ($state) { 'done' { $p.Ok } 'cur' { $p.Accent } default { $p.Track } }
        $br = New-Object System.Drawing.SolidBrush($fill)
        $circle = New-Object System.Drawing.Rectangle($x0, ($cy - [int]($d / 2)), $d, $d)
        $Gfx.FillEllipse($br, $circle)
        $br.Dispose()
        $glyph = if ($state -eq 'done') { $script:Sym.Check } else { [string]($i + 1) }
        $glyphColor = if ($state -eq 'todo') { $p.SubText } else { [System.Drawing.Color]::White }
        [System.Windows.Forms.TextRenderer]::DrawText($Gfx, $glyph, $script:Fonts.Bold, $circle, $glyphColor, $center)

        $font = if ($state -eq 'cur') { $script:Fonts.Bold } else { $script:Fonts.Base }
        $txtColor = if ($state -eq 'todo') { $p.SubText } else { $p.Text }
        $maxLabel = [int]($seg - $d - 30 * $scale)
        $size = [System.Windows.Forms.TextRenderer]::MeasureText($labels[$i], $font)
        $lw = [Math]::Min($size.Width, $maxLabel)
        $lx = $x0 + $d + [int](8 * $scale)
        $lrect = New-Object System.Drawing.Rectangle($lx, ($cy - [int]($size.Height / 2) - 1), $lw, ($size.Height + 2))
        [System.Windows.Forms.TextRenderer]::DrawText($Gfx, $labels[$i], $font, $lrect, $txtColor, $left)

        if ($i -lt 4) {
            $lineX1 = $lx + $lw + [int](8 * $scale)
            $lineX2 = [int](8 * $scale + $seg * ($i + 1) + 8 * $scale) - [int](8 * $scale)
            if ($lineX2 -gt $lineX1) {
                $lineColor = if ($idx.AllDone -or $i -lt $idx.Current) { $p.Ok } else { $p.Border }
                $lp = New-Object System.Drawing.Pen($lineColor, [single][Math]::Max(1.0, 2 * $scale))
                $Gfx.DrawLine($lp, $lineX1, $cy, $lineX2, $cy)
                $lp.Dispose()
            }
        }
    }
}

function Format-TelValue {
    param($Value, [string]$Fmt, [string]$Unit)
    if ($null -eq $Value) { return 'N/A' }
    return (($Fmt -f $Value) + $Unit)
}

function Draw-GpuUlTelemetry {
    param([System.Drawing.Graphics]$Gfx, [int]$PanelWidth, [int]$PanelHeight)
    $p = $script:Palette
    $Gfx.Clear($p.Card)
    $scale = $Gfx.DpiX / 96.0
    $leftFlags = [System.Windows.Forms.TextFormatFlags]'Left, VerticalCenter, SingleLine, EndEllipsis'
    $rightFlags = [System.Windows.Forms.TextFormatFlags]'Right, VerticalCenter, SingleLine'
    $centerFlags = [System.Windows.Forms.TextFormatFlags]'HorizontalCenter, VerticalCenter, WordBreak'

    $t = $script:Telemetry
    if ($null -eq $t) {
        $msgKey = switch ($script:TelemetryState) { 'unavailable' { 'TelUnavailable' } 'paused' { 'TelPaused' } default { 'TelWaiting' } }
        $msg = Get-UiText $msgKey
        if ($script:TelemetryError -and $script:TelemetryState -ne 'paused') { $msg = ((Get-UiText 'TelErrorFmt') -f $script:TelemetryError) }
        $r = New-Object System.Drawing.Rectangle(0, 0, $PanelWidth, $PanelHeight)
        [System.Windows.Forms.TextRenderer]::DrawText($Gfx, $msg, $script:Fonts.Base, $r, $p.SubText, $centerFlags)
        return
    }

    $headH = [int](24 * $scale)
    $headRect = New-Object System.Drawing.Rectangle(0, 0, $PanelWidth, $headH)
    [System.Windows.Forms.TextRenderer]::DrawText($Gfx, [string]$t.Name, $script:Fonts.Bold, $headRect, $p.Text, $leftFlags)
    $stampText = ''
    $stampColor = $p.SubText
    if ($script:TelemetryState -eq 'paused') {
        $stampText = Get-UiText 'TelPaused'
        $stampColor = $p.Warn
    } elseif ($script:TelemetryError) {
        $stampText = ((Get-UiText 'TelErrorFmt') -f $script:TelemetryError)
        $stampColor = $p.Warn
    } elseif ($script:TelemetryStamp) {
        $stampText = ((Get-UiText 'TelUpdatedFmt') -f $script:TelemetryStamp)
    }
    if ($stampText) {
        $nameW = [System.Windows.Forms.TextRenderer]::MeasureText([string]$t.Name, $script:Fonts.Bold).Width
        $stampRect = New-Object System.Drawing.Rectangle(($nameW + [int](12 * $scale)), 0, [Math]::Max(10, $PanelWidth - $nameW - [int](12 * $scale)), $headH)
        [System.Windows.Forms.TextRenderer]::DrawText($Gfx, $stampText, $script:Fonts.Small, $stampRect, $stampColor, ([System.Windows.Forms.TextFormatFlags]'Right, VerticalCenter, SingleLine, EndEllipsis'))
    }

    if ($null -ne $t.GpuClockMHz -and $t.GpuClockMHz -gt $script:MaxGpuClk) { $script:MaxGpuClk = [double]$t.GpuClockMHz }
    if ($null -ne $t.MemClockMHz -and $t.MemClockMHz -gt $script:MaxMemClk) { $script:MaxMemClk = [double]$t.MemClockMHz }

    $metrics = @()
    $tempRatio = if ($null -ne $t.TempC) { [double]$t.TempC / 100.0 } else { 0.0 }
    $metrics += @{ L = (Get-UiText 'TelTemp'); V = (Format-TelValue $t.TempC '{0:N0}' (' ' + $script:Sym.Deg + 'C')); R = $tempRatio; C = (Get-RatioColor $tempRatio 0.70 0.83); K = 'TempC'; Max = 100.0; Span = 10.0 }

    $pwrRatio = 0.0
    $pwrText = Format-TelValue $t.PowerW '{0:N0}' ' W'
    if ($null -ne $t.PowerW -and $null -ne $t.PowerLimitW -and $t.PowerLimitW -gt 0) {
        $pwrRatio = [double]$t.PowerW / [double]$t.PowerLimitW
        $pwrText = ('{0:N0} / {1:N0} W' -f $t.PowerW, $t.PowerLimitW)
    }
    $pwrMax = if ($null -ne $t.PowerLimitW -and $t.PowerLimitW -gt 0) { [double]$t.PowerLimitW } else { 450.0 }
    $metrics += @{ L = (Get-UiText 'TelPower'); V = $pwrText; R = $pwrRatio; C = (Get-RatioColor $pwrRatio 0.90 0.98); K = 'PowerW'; Max = $pwrMax; Span = 30.0 }

    $gRatio = if ($null -ne $t.GpuClockMHz -and $script:MaxGpuClk -gt 0) { [double]$t.GpuClockMHz / $script:MaxGpuClk } else { 0.0 }
    $metrics += @{ L = (Get-UiText 'TelGpuClk'); V = (Format-TelValue $t.GpuClockMHz '{0:N0}' ' MHz'); R = $gRatio; C = $p.Accent; K = 'GpuClockMHz'; Max = [Math]::Max(1.0, $script:MaxGpuClk); Span = 300.0 }

    $mRatio = if ($null -ne $t.MemClockMHz -and $script:MaxMemClk -gt 0) { [double]$t.MemClockMHz / $script:MaxMemClk } else { 0.0 }
    $metrics += @{ L = (Get-UiText 'TelMemClk'); V = (Format-TelValue $t.MemClockMHz '{0:N0}' ' MHz'); R = $mRatio; C = $p.Accent; K = 'MemClockMHz'; Max = [Math]::Max(1.0, $script:MaxMemClk); Span = 500.0 }

    $vRatio = 0.0
    $vText = 'N/A'
    if ($null -ne $t.VramUsedMiB -and $null -ne $t.VramTotalMiB -and $t.VramTotalMiB -gt 0) {
        $vRatio = [double]$t.VramUsedMiB / [double]$t.VramTotalMiB
        $vText = ('{0:N1} / {1:N1} GB' -f ($t.VramUsedMiB / 1024.0), ($t.VramTotalMiB / 1024.0))
    }
    $vramMax = if ($null -ne $t.VramTotalMiB -and $t.VramTotalMiB -gt 0) { [double]$t.VramTotalMiB } else { 1.0 }
    $metrics += @{ L = (Get-UiText 'TelVram'); V = $vText; R = $vRatio; C = (Get-RatioColor $vRatio 0.85 0.95); K = 'VramUsedMiB'; Max = $vramMax; Span = 512.0 }

    $uRatio = if ($null -ne $t.UtilPct) { [double]$t.UtilPct / 100.0 } else { 0.0 }
    $metrics += @{ L = (Get-UiText 'TelUtil'); V = (Format-TelValue $t.UtilPct '{0:N0}' ' %'); R = $uRatio; C = $p.Accent; K = 'UtilPct'; Max = 100.0; Span = 20.0 }

    $fRatio = if ($null -ne $t.FanPct) { [double]$t.FanPct / 100.0 } else { 0.0 }
    $metrics += @{ L = (Get-UiText 'TelFan'); V = (Format-TelValue $t.FanPct '{0:N0}' ' %'); R = $fRatio; C = $p.Accent; K = 'FanPct'; Max = 100.0; Span = 20.0 }

    $top = $headH + [int](4 * $scale)
    $rowH = [Math]::Max(20, [int](($PanelHeight - $top) / $metrics.Count))
    $textH = [int](18 * $scale)
    $barH = [Math]::Max(4, [int](6 * $scale))
    $valueW = [int](132 * $scale)
    $labelW = [int](92 * $scale)
    $sparkGap = [int](8 * $scale)
    $sparkX = $labelW + $sparkGap
    $sparkW = $PanelWidth - $valueW - $sparkGap - $sparkX
    $hist = $script:TelHistory
    $cap = if ($hist) { [int]$hist.MaxPoints } else { 30 }

    for ($i = 0; $i -lt $metrics.Count; $i++) {
        $m = $metrics[$i]
        $y = $top + $rowH * $i
        $lr = New-Object System.Drawing.Rectangle(0, $y, [Math]::Max(10, $labelW), $textH)
        [System.Windows.Forms.TextRenderer]::DrawText($Gfx, [string]$m.L, $script:Fonts.Base, $lr, $p.SubText, $leftFlags)
        $vr = New-Object System.Drawing.Rectangle(([Math]::Max(0, $PanelWidth - $valueW)), $y, $valueW, $textH)
        [System.Windows.Forms.TextRenderer]::DrawText($Gfx, [string]$m.V, $script:Fonts.Value, $vr, $p.Text, $rightFlags)

        # 60 s trend sparkline between the label and the value
        if ($hist -and $m.K -and $sparkW -ge [int](40 * $scale) -and $hist[$m.K].Count -ge 2) {
            $series = $hist[$m.K].ToArray()
            $rng = Get-GpuUlSeriesRange -Values $series -MinSpan ([double]$m.Span) -Floor 0 -Ceiling ([Math]::Max([double]$m.Max, 1.0))
            $pts = Get-GpuUlSparklinePoints -Values $series -Min $rng.Min -Max $rng.Max -X $sparkX -Y ($y + 2) -Width $sparkW -Height ($textH - 4) -Capacity $cap
            if ($pts.Length -ge 2) {
                $oldMode = $Gfx.SmoothingMode
                $Gfx.SmoothingMode = [System.Drawing.Drawing2D.SmoothingMode]::AntiAlias
                $poly = New-Object 'System.Collections.Generic.List[System.Drawing.PointF]'
                $baseY = [single]($y + $textH - 2)
                $poly.Add((New-Object System.Drawing.PointF($pts[0].X, $baseY)))
                foreach ($pt in $pts) { $poly.Add($pt) }
                $poly.Add((New-Object System.Drawing.PointF($pts[$pts.Length - 1].X, $baseY)))
                $areaBrush = New-Object System.Drawing.SolidBrush([System.Drawing.Color]::FromArgb(48, $m.C.R, $m.C.G, $m.C.B))
                $Gfx.FillPolygon($areaBrush, $poly.ToArray())
                $areaBrush.Dispose()
                $linePen = New-Object System.Drawing.Pen($m.C, [single][Math]::Max(1.0, 1.5 * $scale))
                $Gfx.DrawLines($linePen, $pts)
                $linePen.Dispose()
                $dotBrush = New-Object System.Drawing.SolidBrush($m.C)
                $last = $pts[$pts.Length - 1]
                $dr = [single](2.5 * $scale)
                $Gfx.FillEllipse($dotBrush, ($last.X - $dr), ($last.Y - $dr), (2 * $dr), (2 * $dr))
                $dotBrush.Dispose()
                $Gfx.SmoothingMode = $oldMode
            }
        }

        $by = $y + $textH + [int](3 * $scale)
        $trackBrush = New-Object System.Drawing.SolidBrush($p.Track)
        $Gfx.FillRectangle($trackBrush, 0, $by, $PanelWidth, $barH)
        $trackBrush.Dispose()
        $ratio = [Math]::Max(0.0, [Math]::Min(1.0, [double]$m.R))
        $fw = [int]($PanelWidth * $ratio)
        if ($fw -gt 0) {
            $fillBrush = New-Object System.Drawing.SolidBrush($m.C)
            $Gfx.FillRectangle($fillBrush, 0, $by, $fw, $barH)
            $fillBrush.Dispose()
        }
    }
}

function Get-CellColor {
    param([string]$Tag)
    $p = $script:Palette
    switch ($Tag) {
        'ON'    { return $p.CellOn }
        'OFF'   { return $p.CellOff }
        'REC'   { return $p.CellRec }
        'DEF'   { return $p.CellDef }
        default { return $p.CellUnknown }
    }
}

function Draw-GpuUlTopology {
    param([System.Drawing.Graphics]$Gfx, [int]$PanelWidth, [int]$PanelHeight)
    $p = $script:Palette
    $Gfx.Clear($p.Card)
    $scale = $Gfx.DpiX / 96.0
    $leftFlags = [System.Windows.Forms.TextFormatFlags]'Left, VerticalCenter, SingleLine, EndEllipsis'
    $centerFlags = [System.Windows.Forms.TextFormatFlags]'HorizontalCenter, VerticalCenter, SingleLine'

    $topo = $script:Topology
    $script:TopoCells = @()
    if ($null -eq $topo -or $null -eq $topo.Matrix -or @($topo.Matrix).Count -eq 0) {
        $r = New-Object System.Drawing.Rectangle(0, 0, $PanelWidth, $PanelHeight)
        [System.Windows.Forms.TextRenderer]::DrawText($Gfx, (Get-UiText 'TopoNone'), $script:Fonts.Base, $r, $p.SubText, ([System.Windows.Forms.TextFormatFlags]'HorizontalCenter, VerticalCenter, WordBreak'))
        return
    }

    $matrix = @($topo.Matrix)
    $sumH = [int](22 * $scale)
    $summary = ('{0}  {1}/{2} TPC = {3}/{4} SM' -f $topo.DieName, $topo.ActiveTpcs, $topo.FullDieTpcs, $topo.ActiveSms, $topo.FullDieSms).Trim()
    $sumW = [System.Windows.Forms.TextRenderer]::MeasureText($summary, $script:Fonts.Bold).Width
    $sr = New-Object System.Drawing.Rectangle(0, 0, [Math]::Min($sumW + 4, $PanelWidth), $sumH)
    [System.Windows.Forms.TextRenderer]::DrawText($Gfx, $summary, $script:Fonts.Bold, $sr, $p.Text, $leftFlags)
    $srcNote = if ($topo.IsCurrentBoot) { Get-UiText 'TopoCurrentBoot' } else { Get-UiText 'TopoStaleBoot' }
    $srcText = $script:Sym.Sep.TrimStart() + [string]$topo.Source + ' (' + $srcNote + ')'
    $srcColor = if ($topo.IsCurrentBoot) { $p.SubText } else { $p.Warn }
    $srcRect = New-Object System.Drawing.Rectangle(($sumW + [int](8 * $scale)), 0, [Math]::Max(10, $PanelWidth - $sumW - [int](8 * $scale)), $sumH)
    [System.Windows.Forms.TextRenderer]::DrawText($Gfx, $srcText, $script:Fonts.Small, $srcRect, $srcColor, $leftFlags)

    $legendH = [int](20 * $scale)
    $gridTop = $sumH + [int](4 * $scale)
    $gridBottom = $PanelHeight - $legendH - [int](4 * $scale)
    $labelH = [int](16 * $scale)
    $rowLabelW = [int](26 * $scale)
    $cols = $matrix.Count
    $maxTpc = 1
    foreach ($row in $matrix) { if (@($row.Tags).Count -gt $maxTpc) { $maxTpc = @($row.Tags).Count } }
    $gap = [Math]::Max(2, [int](3 * $scale))
    $cellW = [int][Math]::Min(56 * $scale, ($PanelWidth - $rowLabelW - $gap * ($cols - 1)) / [double]$cols)
    $cellH = [int][Math]::Min(26 * $scale, ($gridBottom - $gridTop - $labelH - $gap * ($maxTpc - 1)) / [double]$maxTpc)
    if ($cellW -lt 4 -or $cellH -lt 3) { return }
    $gridW = $cols * $cellW + ($cols - 1) * $gap
    $x0 = $rowLabelW + [int](($PanelWidth - $rowLabelW - $gridW) / 2)
    $showTagText = ($cellH -ge [int](14 * $scale) -and $cellW -ge [int](26 * $scale))
    $cells = New-Object 'System.Collections.Generic.List[object]'

    # TPC row labels (T0..Tn) on the left edge of the grid
    for ($ti = 0; $ti -lt $maxTpc; $ti++) {
        $ry = $gridTop + $labelH + $ti * ($cellH + $gap)
        $rr = New-Object System.Drawing.Rectangle(($x0 - $rowLabelW), $ry, ($rowLabelW - [int](4 * $scale)), $cellH)
        [System.Windows.Forms.TextRenderer]::DrawText($Gfx, ('T' + $ti), $script:Fonts.Small, $rr, $p.SubText, ([System.Windows.Forms.TextFormatFlags]'Right, VerticalCenter, SingleLine'))
    }

    for ($ci = 0; $ci -lt $cols; $ci++) {
        $row = $matrix[$ci]
        $x = $x0 + $ci * ($cellW + $gap)
        $lr = New-Object System.Drawing.Rectangle(($x - 6), $gridTop, ($cellW + 12), $labelH)
        [System.Windows.Forms.TextRenderer]::DrawText($Gfx, ('GPC' + $row.Gpc), $script:Fonts.Small, $lr, $p.SubText, $centerFlags)
        $tags = @($row.Tags)
        for ($ti = 0; $ti -lt $tags.Count; $ti++) {
            $y = $gridTop + $labelH + $ti * ($cellH + $gap)
            $tag = [string]$tags[$ti]
            $br = New-Object System.Drawing.SolidBrush((Get-CellColor -Tag $tag))
            $Gfx.FillRectangle($br, $x, $y, $cellW, $cellH)
            $br.Dispose()
            if ($showTagText -and $tag -ne 'ON') {
                $cr = New-Object System.Drawing.Rectangle($x, $y, $cellW, $cellH)
                [System.Windows.Forms.TextRenderer]::DrawText($Gfx, $tag, $script:Fonts.Small, $cr, [System.Drawing.Color]::White, $centerFlags)
            }
            if ($script:TopoHoverKey -eq ('{0}.{1}' -f $row.Gpc, $ti)) {
                $hp = New-Object System.Drawing.Pen($p.Text, [single][Math]::Max(2.0, 2 * $scale))
                $Gfx.DrawRectangle($hp, $x, $y, ($cellW - 1), ($cellH - 1))
                $hp.Dispose()
            }
            $cells.Add([pscustomobject]@{ X = $x; Y = $y; W = $cellW; H = $cellH; Gpc = [int]$row.Gpc; Tpc = $ti; Tag = $tag })
        }
    }
    $script:TopoCells = $cells.ToArray()

    $ly = $PanelHeight - $legendH
    $lx = 0
    $sw = [int](12 * $scale)
    foreach ($item in @(@('ON', 'LegendOn'), @('OFF', 'LegendOff'), @('REC', 'LegendRec'), @('DEF', 'LegendDef'))) {
        $br = New-Object System.Drawing.SolidBrush((Get-CellColor -Tag $item[0]))
        $Gfx.FillRectangle($br, $lx, ($ly + [int](($legendH - $sw) / 2)), $sw, $sw)
        $br.Dispose()
        $text = Get-UiText $item[1]
        $tw = [System.Windows.Forms.TextRenderer]::MeasureText($text, $script:Fonts.Small).Width
        $tr = New-Object System.Drawing.Rectangle(($lx + $sw + [int](4 * $scale)), $ly, ($tw + 4), $legendH)
        [System.Windows.Forms.TextRenderer]::DrawText($Gfx, $text, $script:Fonts.Small, $tr, $p.SubText, $leftFlags)
        $lx = $tr.Right + [int](14 * $scale)
    }
}

$ui.Stepper.Add_Paint({ param($s, $e) try { Draw-GpuUlStepper -Gfx $e.Graphics -PanelWidth $s.ClientSize.Width -PanelHeight $s.ClientSize.Height } catch {} })
$ui.PnlTel.Add_Paint({ param($s, $e) try { Draw-GpuUlTelemetry -Gfx $e.Graphics -PanelWidth $s.ClientSize.Width -PanelHeight $s.ClientSize.Height } catch {} })
$ui.PnlTopo.Add_Paint({ param($s, $e) try { Draw-GpuUlTopology -Gfx $e.Graphics -PanelWidth $s.ClientSize.Width -PanelHeight $s.ClientSize.Height } catch {} })

# Core map hover tooltip (GPCx.TPCy + meaning) and click-to-copy
function Get-GpuUlTopoTipText {
    param($Cell)
    $info = Get-GpuUlTpcTagInfo -Tag ([string]$Cell.Tag)
    $smPer = 2
    if ($script:Topology -and $script:Topology.PSObject.Properties.Match('SmPerTpc').Count -gt 0 -and [int]$script:Topology.SmPerTpc -gt 0) {
        $smPer = [int]$script:Topology.SmPerTpc
    }
    $lines = @(
        (Format-GpuUlTpcLabel -Gpc $Cell.Gpc -Tpc $Cell.Tpc -Tag $info.Tag),
        (Get-UiText $info.DescKey),
        ((Get-UiText 'TopoSmFmt') -f $smPer),
        (Get-UiText 'TopoClickCopy')
    )
    return ($lines -join "`n")
}

$ui.PnlTopo.Add_MouseMove({
    param($s, $e)
    $cell = Find-GpuUlTopoCell -Cells $script:TopoCells -X $e.X -Y $e.Y
    $key = if ($null -ne $cell) { ('{0}.{1}' -f $cell.Gpc, $cell.Tpc) } else { '' }
    if ($key -eq $script:TopoHoverKey) { return }
    $script:TopoHoverKey = $key
    if ($null -ne $cell) {
        $s.Cursor = [System.Windows.Forms.Cursors]::Hand
        try { $ui.TopoTip.Show((Get-GpuUlTopoTipText -Cell $cell), $s, ($e.X + 14), ($e.Y + 18), 10000) } catch {}
    } else {
        $s.Cursor = [System.Windows.Forms.Cursors]::Default
        try { $ui.TopoTip.Hide($s) } catch {}
    }
    $s.Invalidate()
})

$ui.PnlTopo.Add_MouseLeave({
    param($s, $e)
    if ($script:TopoHoverKey) {
        $script:TopoHoverKey = ''
        $s.Invalidate()
    }
    $s.Cursor = [System.Windows.Forms.Cursors]::Default
    try { $ui.TopoTip.Hide($s) } catch {}
})

$ui.PnlTopo.Add_MouseClick({
    param($s, $e)
    $cell = Find-GpuUlTopoCell -Cells $script:TopoCells -X $e.X -Y $e.Y
    if ($null -eq $cell) { return }
    $label = Format-GpuUlTpcLabel -Gpc $cell.Gpc -Tpc $cell.Tpc -Tag ([string]$cell.Tag)
    try {
        [System.Windows.Forms.Clipboard]::SetText($label)
        Append-GuiLog ((Get-UiText 'TopoCopiedFmt') -f $label)
    } catch {
        Append-GuiLog ('[gui] Clipboard error: ' + $_.Exception.Message)
    }
})

# Resizable / collapsible log panel
function Get-GpuUlLogCollapsedHeight {
    $split = $ui.Split
    return ([int]$ui.CardLog.Head.Height + [int]$split.Panel2.Padding.Vertical + 4)
}

function Update-GpuUlLogToggleText {
    $key = if ($script:LogCollapsed) { 'LogExpandBtn' } else { 'LogCollapseBtn' }
    $ui.BtnToggleLog.Text = Get-UiText $key
}

function Set-GpuUlLogCollapsed {
    param([bool]$Collapsed)
    $split = $ui.Split
    $scale = $ui.Form.DeviceDpi / 96.0
    if ($scale -le 0) { $scale = 1.0 }
    $collapsedH = Get-GpuUlLogCollapsedHeight
    if ($script:SplitReady -and $split.Height -gt 0) {
        if ($Collapsed) {
            if (-not $script:LogCollapsed -and $split.Panel2.Height -gt ($collapsedH + 8)) {
                $script:LogExpandedHeight = $split.Panel2.Height
            }
            $target = $collapsedH
        } else {
            $target = [Math]::Max([int]$script:LogExpandedHeight, [int](170 * $scale))
        }
        $dist = Get-GpuUlSplitDistance -TotalHeight $split.Height -SplitterWidth $split.SplitterWidth -BottomHeight $target -Panel1Min $split.Panel1MinSize -Panel2Min $split.Panel2MinSize
        try { $split.SplitterDistance = $dist } catch {}
    }
    $script:LogCollapsed = $Collapsed
    $ui.CardLog.Body.Visible = (-not $Collapsed)
    Update-GpuUlLogToggleText
}

function Initialize-GpuUlSplitLayout {
    $split = $ui.Split
    if ($split.Height -le 0) { return }
    $scale = $ui.Form.DeviceDpi / 96.0
    if ($scale -le 0) { $scale = 1.0 }
    $collapsedH = Get-GpuUlLogCollapsedHeight
    try {
        $split.Panel2MinSize = $collapsedH
        $split.Panel1MinSize = [Math]::Min([int](380 * $scale), [Math]::Max(0, $split.Height - $split.SplitterWidth - $collapsedH))
    } catch {}
    $script:SplitReady = $true
    if ($script:LogExpandedHeight -le 0) { $script:LogExpandedHeight = [int](190 * $scale) }
    Set-GpuUlLogCollapsed -Collapsed $script:LogCollapsed
}

$ui.Split.Add_SplitterMoved({
    param($s, $e)
    if (-not $script:SplitReady) { return }
    $collapsedH = Get-GpuUlLogCollapsedHeight
    $isCollapsed = ($s.Panel2.Height -le ($collapsedH + 6))
    if (-not $isCollapsed) { $script:LogExpandedHeight = $s.Panel2.Height }
    if ($isCollapsed -ne $script:LogCollapsed) {
        $script:LogCollapsed = $isCollapsed
        $ui.CardLog.Body.Visible = (-not $isCollapsed)
        Update-GpuUlLogToggleText
    }
})

$ui.Split.Add_Paint({
    param($s, $e)
    try {
        $r = $s.SplitterRectangle
        $cx = [int]($r.X + $r.Width / 2)
        $cy = [int]($r.Y + $r.Height / 2)
        $br = New-Object System.Drawing.SolidBrush($script:Palette.SubText)
        foreach ($dx in @(-12, 0, 12)) { $e.Graphics.FillEllipse($br, ($cx + $dx - 2), ($cy - 2), 4, 4) }
        $br.Dispose()
    } catch {}
})

function Invalidate-GpuUlVisuals {
    foreach ($c in @($ui.Stepper, $ui.PnlTel, $ui.PnlTopo)) { $c.Invalidate() }
}

# ---------------------------------------------------------------------------------------------
# Theme, localization, rendering
# ---------------------------------------------------------------------------------------------

function Set-ToolButtonTheme {
    param([System.Windows.Forms.Button]$Button)
    $p = $script:Palette
    $Button.FlatStyle = 'Flat'
    $Button.BackColor = $p.ButtonBack
    $Button.ForeColor = $p.Text
    $Button.FlatAppearance.BorderColor = $p.ButtonBorder
    $Button.FlatAppearance.BorderSize = 1
}

function Apply-GpuUlTheme {
    $p = $script:Palette
    $ui.Form.BackColor = $p.FormBack
    $ui.Form.ForeColor = $p.Text
    foreach ($fp in $ui.FlowPanels) { $fp.BackColor = $p.FormBack }

    $ui.Header.BackColor = $p.HeaderBack
    $ui.LblBrand.ForeColor = $p.HeaderText
    $ui.LblTheme.ForeColor = $p.HeaderSub
    foreach ($hb in @($ui.BtnLang, $ui.BtnRefresh)) {
        $hb.BackColor = [System.Drawing.Color]::FromArgb(30, 41, 59)
        $hb.ForeColor = [System.Drawing.Color]::White
        $hb.FlatAppearance.BorderColor = [System.Drawing.Color]::FromArgb(71, 85, 105)
    }

    foreach ($card in $ui.Cards) {
        $card.Card.BackColor = $p.Card
        $card.Head.BackColor = $p.Card
        $card.Body.BackColor = $p.Card
        $card.Title.ForeColor = $p.Text
        foreach ($b in $card.Buttons) { Set-ToolButtonTheme -Button $b }
        $card.Card.Invalidate()
    }
    foreach ($k in $ui.LblKeys.Keys) {
        $ui.LblKeys[$k].ForeColor = $p.SubText
        $ui.LblVals[$k].ForeColor = $p.Text
    }
    foreach ($c in @($ui.Stepper, $ui.PnlTel, $ui.PnlTopo)) { $c.BackColor = $p.Card }

    foreach ($b in @($ui.BtnWizard, $ui.BtnPartGuide, $ui.BtnAutoTask, $ui.BtnShortcut, $ui.BtnApplyAR)) { Set-ToolButtonTheme -Button $b }
    $ui.LblAutoRun.ForeColor = $p.Text
    $ui.CmbAutoRun.BackColor = $p.ButtonBack
    $ui.CmbAutoRun.ForeColor = $p.Text
    $ui.CmbAutoRun.Invalidate()
    $ui.Split.Invalidate()
    foreach ($ab in @($ui.BtnSmart, $ui.BtnReboot, $ui.BtnUpgrade, $ui.BtnVerify, $ui.BtnStop)) { Update-ActionButtonColor -Button $ab }

    $ui.CardLog.Body.BackColor = $p.LogBack
    $ui.TxtLog.BackColor = $p.LogBack
    $ui.TxtLog.ForeColor = $p.LogInfo

    $modeText = if ($script:ThemeMode -eq 'dark') { Get-UiText 'ThemeDark' } else { Get-UiText 'ThemeLight' }
    $ui.LblTheme.Text = ((Get-UiText 'ThemeFmt') -f $modeText)

    if ($ui.Form.IsHandleCreated) {
        [void][GpuUl.NativeTheme]::SetDarkTitleBar($ui.Form.Handle, ($script:ThemeMode -eq 'dark'))
    }
    if ($script:LastSnapshot -and $script:LastPlan) {
        Render-GpuUlSnapshot -Snap $script:LastSnapshot -Plan $script:LastPlan
    } else {
        foreach ($k in $ui.LblDots.Keys) { $ui.LblDots[$k].ForeColor = $p.Idle }
    }
    Invalidate-GpuUlVisuals
}

function Apply-GpuUlLocalization {
    $ui.Form.Text = Get-UiText 'WindowTitle'
    $ui.BtnLang.Text = Get-UiText 'LangToggle'
    $ui.BtnRefresh.Text = Get-UiText 'Refresh'
    $ui.CardStatus.Title.Text = Get-UiText 'StatusHeader'
    $ui.CardTopo.Title.Text = Get-UiText 'TopoHeader'
    $ui.CardTel.Title.Text = Get-UiText 'TelHeader'
    $ui.CardLog.Title.Text = Get-UiText 'LogHeader'
    $ui.BtnScan.Text = Get-UiText 'TopoScanBtn'
    $ui.BtnCopyLog.Text = Get-UiText 'CopyLogBtn'
    $ui.BtnExportLog.Text = Get-UiText 'ExportLogBtn'
    $ui.BtnClear.Text = Get-UiText 'ClearLogBtn'
    Update-GpuUlLogToggleText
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
    $ui.LblAutoRun.Text = Get-UiText 'AutoRunLabel'
    $ui.BtnApplyAR.Text = Get-UiText 'AutoRunApply'
    if (-not $script:LastPlan) { $ui.BtnSmart.Text = Get-UiText 'SmartBtn' }

    $prevIdx = $ui.CmbAutoRun.SelectedIndex
    $ui.CmbAutoRun.Items.Clear()
    [void]$ui.CmbAutoRun.Items.Add((Get-UiText 'AutoRunOpt0'))
    [void]$ui.CmbAutoRun.Items.Add((Get-UiText 'AutoRunOpt3'))
    [void]$ui.CmbAutoRun.Items.Add((Get-UiText 'AutoRunOpt5'))
    $ui.CmbAutoRun.SelectedIndex = if ($prevIdx -ge 0 -and $prevIdx -lt 3) { $prevIdx } else { 0 }

    $modeText = if ($script:ThemeMode -eq 'dark') { Get-UiText 'ThemeDark' } else { Get-UiText 'ThemeLight' }
    $ui.LblTheme.Text = ((Get-UiText 'ThemeFmt') -f $modeText)

    if ($script:LastSnapshot -and $script:LastPlan) {
        Render-GpuUlSnapshot -Snap $script:LastSnapshot -Plan $script:LastPlan
    }
    Invalidate-GpuUlVisuals
}

function Set-StatusRow {
    param([string]$Key, [string]$Text, [string]$Level)
    $ui.LblVals[$Key].Text = $Text
    $ui.Tip.SetToolTip($ui.LblVals[$Key], $Text)
    $ui.LblDots[$Key].ForeColor = Get-LevelColor -Level $Level
}

function Render-GpuUlSnapshot {
    param($Snap, $Plan)
    $levels = Get-GpuUlStatusLevels -Snapshot $Snap

    $gpuTxt = if ($Snap.LiveGpuName) { $Snap.LiveGpuName } else { '(none detected)' }
    if ($Snap.LiveDriverVersion) { $gpuTxt += " (Driver $($Snap.LiveDriverVersion))" }
    if ($Snap.LiveCudaSMs -gt 0) { $gpuTxt += " | $($Snap.LiveCudaSMs) SMs / $($Snap.LiveCudaCores) CUDA" }
    Set-StatusRow -Key 'Gpu' -Text $gpuTxt -Level $levels.Gpu

    $relTxt = if ($Snap.ActiveRelease) { $Snap.ActiveRelease } else { Get-UiText 'NotConfigured' }
    if ($Snap.SsdiagName) { $relTxt += "  |  $($Snap.SsdiagName)" }
    Set-StatusRow -Key 'Release' -Text $relTxt -Level $levels.Release

    $isReadOnly = [bool]($Snap.PSObject.Properties.Match('IsReadOnlyGpu').Count -gt 0 -and $Snap.IsReadOnlyGpu)
    $isTuring = [bool]($Snap.PSObject.Properties.Match('IsTuringGpu').Count -gt 0 -and $Snap.IsTuringGpu)
    $isAmpere = [bool]($Snap.PSObject.Properties.Match('IsAmpereGpu').Count -gt 0 -and $Snap.IsAmpereGpu)
    $busy = (Test-GpuUlTaskActive)

    $mediaTxt = if ($isReadOnly) {
        Get-UiText 'MediaReadOnlyMode'
    } elseif ($Snap.TargetDrive) {
        if ($Snap.TargetEfiExists) {
            "$($Snap.TargetDrive)\EFI\BOOT\BOOTX64.EFI  |  $($Snap.TargetEfiSigner)  |  SHA256=$($Snap.TargetEfiSha256)..."
        } else {
            "$($Snap.TargetDrive)\ (BOOTX64.EFI missing)"
        }
    } else {
        Get-UiText 'NotConfigured'
    }
    Set-StatusRow -Key 'Media' -Text $mediaTxt -Level $levels.Media

    $auditTxt = if ($isReadOnly) {
        'N/A (read-only)'
    } elseif ($Snap.LoaderLogExists) {
        $Snap.LoaderLogSummary
    } else {
        '(no loader.log on target)'
    }
    Set-StatusRow -Key 'Audit' -Text $auditTxt -Level $levels.Audit

    if ($isReadOnly) {
        Set-StatusRow -Key 'Task' -Text (Get-UiText 'TaskReadOnlyMode') -Level $levels.Task
        $ui.BtnAutoTask.Text = Get-UiText 'AutoTaskReadOnlyBtn'
        $ui.BtnAutoTask.Enabled = $false
        $ui.BtnReboot.Enabled = $false
        $ui.CmbAutoRun.Enabled = $false
        $ui.BtnApplyAR.Enabled = $false
    } elseif ($isTuring) {
        $ui.BtnReboot.Enabled = (-not $busy)
        $ui.CmbAutoRun.Enabled = (-not $busy)
        $ui.BtnApplyAR.Enabled = (-not $busy)
        if ($Snap.AutoTaskInstalled) {
            Set-StatusRow -Key 'Task' -Text (Get-UiText 'TaskTuringInstalledWarn') -Level $levels.Task
            $ui.BtnAutoTask.Text = Get-UiText 'AutoTaskOn'
            $ui.BtnAutoTask.Enabled = (-not $busy)
        } else {
            Set-StatusRow -Key 'Task' -Text (Get-UiText 'TaskTuringNotNeeded') -Level $levels.Task
            $ui.BtnAutoTask.Text = Get-UiText 'AutoTaskNotNeededBtn'
            $ui.BtnAutoTask.Enabled = $false
        }
    } elseif ($isAmpere) {
        $ui.BtnReboot.Enabled = (-not $busy)
        $ui.CmbAutoRun.Enabled = (-not $busy)
        $ui.BtnApplyAR.Enabled = (-not $busy)
        if ($Snap.AutoTaskInstalled) {
            Set-StatusRow -Key 'Task' -Text (Get-UiText 'TaskAmpereInstalledWarn') -Level $levels.Task
            $ui.BtnAutoTask.Text = Get-UiText 'AutoTaskOn'
            $ui.BtnAutoTask.Enabled = (-not $busy)
        } else {
            Set-StatusRow -Key 'Task' -Text (Get-UiText 'TaskAmpereNotNeeded') -Level $levels.Task
            $ui.BtnAutoTask.Text = Get-UiText 'AutoTaskNotNeededAmpereBtn'
            $ui.BtnAutoTask.Enabled = $false
        }
    } else {
        $ui.BtnReboot.Enabled = (-not $busy)
        $ui.CmbAutoRun.Enabled = (-not $busy)
        $ui.BtnApplyAR.Enabled = (-not $busy)
        $taskTxt = if ($Snap.AutoTaskInstalled) { Get-UiText 'InstalledReady' } else { Get-UiText 'NotInstalled' }
        Set-StatusRow -Key 'Task' -Text $taskTxt -Level $levels.Task
        $ui.BtnAutoTask.Text = if ($Snap.AutoTaskInstalled) { Get-UiText 'AutoTaskOn' } else { Get-UiText 'AutoTaskOff' }
        $ui.BtnAutoTask.Enabled = (-not $busy)
    }

    $planTitle = if ($script:CurrentLang -eq 'zh') { $Plan.TitleZh } else { $Plan.TitleEn }
    $planBtn = if ($script:CurrentLang -eq 'zh') { $Plan.ButtonZh } else { $Plan.ButtonEn }
    Set-StatusRow -Key 'Next' -Text $planTitle -Level $levels.Next
    $ui.BtnSmart.Text = $planBtn
    $ui.LblBadge.Text = $planTitle
    $ui.Tip.SetToolTip($ui.LblBadge, $planTitle)

    switch ($Plan.Stage) {
        'AlreadyUnlocked'  { $ui.LblBadge.BackColor = [System.Drawing.Color]::FromArgb(22, 163, 74) }
        'UnlockNow'        { $ui.LblBadge.BackColor = [System.Drawing.Color]::FromArgb(217, 119, 6) }
        'RebootToUnlock'   { $ui.LblBadge.BackColor = [System.Drawing.Color]::FromArgb(37, 99, 235) }
        'ReadOnlyScanOnly' { $ui.LblBadge.BackColor = [System.Drawing.Color]::FromArgb(71, 85, 105) }
        default            { $ui.LblBadge.BackColor = [System.Drawing.Color]::FromArgb(71, 85, 105) }
    }

    if ($Snap.AutoRunSeconds -eq 3) { $ui.CmbAutoRun.SelectedIndex = 1 }
    elseif ($Snap.AutoRunSeconds -ge 5) { $ui.CmbAutoRun.SelectedIndex = 2 }
    else { $ui.CmbAutoRun.SelectedIndex = 0 }

    $ui.Stepper.Invalidate()
}

# ---------------------------------------------------------------------------------------------
# Color-coded log
# ---------------------------------------------------------------------------------------------

function Append-GuiLog {
    param([string]$Line)
    if ($null -eq $Line) { return }
    $p = $script:Palette
    $rtb = $ui.TxtLog
    $color = switch (Get-LogLineLevel -Line $Line) {
        'err'   { $p.LogErr }
        'warn'  { $p.LogWarn }
        'pass'  { $p.LogPass }
        'cmd'   { $p.LogCmd }
        'meta'  { $p.LogMeta }
        default { $p.LogInfo }
    }
    $rtb.SelectionStart = $rtb.TextLength
    $rtb.SelectionLength = 0
    $rtb.SelectionColor = $color
    $rtb.AppendText($Line.Replace("`r", '') + "`n")
    if ($rtb.GetLineFromCharIndex($rtb.TextLength) -gt 6000) {
        $cut = $rtb.GetFirstCharIndexFromLine(1000)
        if ($cut -gt 0) {
            $rtb.ReadOnly = $false
            $rtb.Select(0, $cut)
            $rtb.SelectedText = ''
            $rtb.ReadOnly = $true
        }
    }
    $rtb.SelectionStart = $rtb.TextLength
    $rtb.ScrollToCaret()
}

# ---------------------------------------------------------------------------------------------
# Tasks (non-elevated runner + live-streamed UAC), background refresh, telemetry, theme watch
# ---------------------------------------------------------------------------------------------

function Test-GpuUlTaskActive {
    return ($null -ne $script:ActiveRunner -or $null -ne $script:ActiveUac)
}

function Set-UiButtonsEnabled {
    param([bool]$Enabled)
    foreach ($b in @($ui.BtnSmart, $ui.BtnReboot, $ui.BtnUpgrade, $ui.BtnVerify, $ui.BtnWizard, $ui.BtnPartGuide, $ui.BtnAutoTask, $ui.BtnShortcut, $ui.BtnApplyAR, $ui.BtnScan)) {
        $b.Enabled = $Enabled
    }
    $ui.CmbAutoRun.Enabled = $Enabled
    $ui.BtnRefresh.Enabled = ($Enabled -and $null -eq $script:BgJob)
    if ($Enabled) {
        if (Test-SnapshotReadOnly) {
            $ui.BtnReboot.Enabled = $false
            $ui.BtnAutoTask.Enabled = $false
            $ui.CmbAutoRun.Enabled = $false
            $ui.BtnApplyAR.Enabled = $false
        } elseif (((Test-SnapshotTuring) -or (Test-SnapshotAmpere)) -and (-not $script:LastSnapshot.AutoTaskInstalled)) {
            $ui.BtnAutoTask.Enabled = $false
        }
    }
    $ui.BtnStop.Enabled = ((-not $Enabled) -and $null -ne $script:ActiveRunner)
}

function Start-GpuUlBackgroundRefresh {
    param([switch]$SkipCuda)
    if ($null -ne $script:BgJob) {
        $script:RefreshPending = $true
        return
    }
    if ($null -eq $script:BgRunspace) {
        $iss = [System.Management.Automation.Runspaces.InitialSessionState]::CreateDefault()
        try { $iss.ExecutionPolicy = [Microsoft.PowerShell.ExecutionPolicy]::Bypass } catch {}
        $script:BgRunspace = [runspacefactory]::CreateRunspace($iss)
        $script:BgRunspace.Open()
    }
    $bgScript = @'
param($RepoRoot, $ConfigPath, $IncludeCuda)
$ErrorActionPreference = 'Stop'
try {
    if (-not (Get-Command Get-GpuUlLiveSnapshot -ErrorAction SilentlyContinue)) {
        foreach ($n in @('Common', 'Parsers', 'ReleaseSync', 'Signing', 'Media', 'CudaVerify', 'Automation', 'OneClick', 'GuiSupport')) {
            . (Join-Path $RepoRoot ('lib\' + $n + '.ps1'))
        }
    }
    $snap = Get-GpuUlLiveSnapshot -RepoRoot $RepoRoot -ConfigPath $ConfigPath -IncludeFastCuda:$IncludeCuda
    $plan = Resolve-OneClickPlan -Snapshot $snap
    $boot = $null
    try { $boot = (Get-CimInstance -ClassName Win32_OperatingSystem).LastBootUpTime } catch {}
    $topo = $null
    try { $topo = Get-GpuUlLatestTopology -LogDir (Join-Path ([string]$snap.WorkRoot) 'logs') -BootTime $boot } catch {}
    [pscustomobject]@{ Ok = $true; Snap = $snap; Plan = $plan; Topo = $topo; Error = '' }
} catch {
    [pscustomobject]@{ Ok = $false; Snap = $null; Plan = $null; Topo = $null; Error = $_.Exception.Message }
}
'@
    $ps = [powershell]::Create()
    $ps.Runspace = $script:BgRunspace
    [void]$ps.AddScript($bgScript).AddArgument($RepoRoot).AddArgument($ConfigPath).AddArgument([bool](-not $SkipCuda))
    $script:BgJob = [pscustomobject]@{ PS = $ps; Handle = $ps.BeginInvoke() }
    $ui.BtnRefresh.Enabled = $false
    if (-not $script:LastPlan) { $ui.LblBadge.Text = Get-UiText 'Refreshing' }
}

function Complete-GpuUlBackgroundRefresh {
    $job = $script:BgJob
    $res = $null
    try {
        $out = $job.PS.EndInvoke($job.Handle)
        if ($out -and $out.Count -gt 0) { $res = $out[0] }
    } catch {
        Append-GuiLog ('[refresh] ERROR: ' + $_.Exception.Message)
    } finally {
        try { $job.PS.Dispose() } catch {}
        $script:BgJob = $null
    }
    if ($res -and $res.Ok) {
        $script:LastSnapshot = $res.Snap
        $script:LastPlan = $res.Plan
        $script:Topology = $res.Topo
        Render-GpuUlSnapshot -Snap $res.Snap -Plan $res.Plan
        Invalidate-GpuUlVisuals
    } elseif ($res) {
        Append-GuiLog ('[refresh] ERROR: ' + $res.Error)
    }
    $ui.BtnRefresh.Enabled = (-not (Test-GpuUlTaskActive))
    if ($script:RefreshPending) {
        $script:RefreshPending = $false
        Start-GpuUlBackgroundRefresh
    }
}

function Complete-GpuUlTask {
    if ($null -ne $script:Poller) { $script:Poller.Paused = $false }
    Set-UiButtonsEnabled -Enabled $true
    Start-GpuUlBackgroundRefresh
}

function Start-GuiCliProcess {
    param(
        [Parameter(Mandatory = $true)]
        [string]$CliArguments,
        [switch]$RequireElevation
    )

    if (Test-GpuUlTaskActive) {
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
        [IO.File]::WriteAllText($uacLog, '')
        $wrapCode = @"
`$ErrorActionPreference = 'Continue'
`$enc = New-Object System.Text.UTF8Encoding(`$false)
& powershell.exe $fullArgs 2>&1 | ForEach-Object { [IO.File]::AppendAllText('$uacLog', ([string]`$_) + [char]10, `$enc) }
exit `$LASTEXITCODE
"@
        Write-Utf8NoBom -Path $uacWrapper -Content ($wrapCode.Replace("`r`n", "`n") + "`n")
        try {
            $proc = Start-Process -FilePath 'powershell.exe' -ArgumentList "-NoProfile -ExecutionPolicy Bypass -WindowStyle Hidden -File `"$uacWrapper`"" -Verb RunAs -PassThru
            $script:ActiveUac = [pscustomobject]@{ Process = $proc; Log = $uacLog; Wrapper = $uacWrapper; Offset = [long]0 }
            if ($null -ne $script:Poller) { $script:Poller.Paused = $true }
            Set-UiButtonsEnabled -Enabled $false
            if ($script:LogCollapsed) { Set-GpuUlLogCollapsed -Collapsed $false }
            Append-GuiLog (Get-UiText 'UacRunning')
        } catch {
            Append-GuiLog ("[UAC] Cancelled or failed: $($_.Exception.Message)")
            Remove-Item -LiteralPath $uacLog, $uacWrapper -Force -ErrorAction SilentlyContinue
        }
        return
    }

    Append-GuiLog ("> gpu-ul.ps1 $CliArguments")
    try {
        $runner = New-GpuUlAsyncProcessRunner
        $runner.Start('powershell.exe', $fullArgs, $RepoRoot)
        $script:ActiveRunner = $runner
        if ($null -ne $script:Poller) { $script:Poller.Paused = $true }
        Set-UiButtonsEnabled -Enabled $false
        if ($script:LogCollapsed) { Set-GpuUlLogCollapsed -Collapsed $false }
    } catch {
        Append-GuiLog ("[ERR] Failed to start process: " + $_.Exception.Message)
        $script:ActiveRunner = $null
        Set-UiButtonsEnabled -Enabled $true
    }
}

$taskTimer = New-Object System.Windows.Forms.Timer
$taskTimer.Interval = 120
$taskTimer.Add_Tick({
    if ($null -ne $script:ActiveRunner) {
        $line = $null
        $drained = 0
        while ($drained -lt 200 -and $script:ActiveRunner.Lines.TryDequeue([ref]$line)) {
            Append-GuiLog $line
            $drained++
        }
        if ($script:ActiveRunner.HasExited) {
            while ($script:ActiveRunner.Lines.TryDequeue([ref]$line)) { Append-GuiLog $line }
            $rc = $script:ActiveRunner.ExitCode
            try { $script:ActiveRunner.Dispose() } catch {}
            $script:ActiveRunner = $null
            Append-GuiLog ("--- Done (exit={0}) ---" -f $rc)
            Complete-GpuUlTask
        }
    }

    if ($null -ne $script:ActiveUac) {
        $u = $script:ActiveUac
        $tail = Read-GpuUlLogTail -Path $u.Log -Offset $u.Offset
        foreach ($l in @($tail.Lines)) { Append-GuiLog ([string]$l) }
        $u.Offset = $tail.Offset
        if ($u.Process.HasExited) {
            $tail = Read-GpuUlLogTail -Path $u.Log -Offset $u.Offset -Final
            foreach ($l in @($tail.Lines)) { Append-GuiLog ([string]$l) }
            $rc = -1
            try { $rc = $u.Process.ExitCode } catch {}
            Remove-Item -LiteralPath $u.Log, $u.Wrapper -Force -ErrorAction SilentlyContinue
            $script:ActiveUac = $null
            Append-GuiLog ("[UAC] Elevated command exited with code $rc")
            Append-GuiLog ("--- Done (exit={0}) ---" -f $rc)
            Complete-GpuUlTask
        }
    }

    if ($null -ne $script:BgJob -and $script:BgJob.Handle.IsCompleted) {
        Complete-GpuUlBackgroundRefresh
    }
})

$telTimer = New-Object System.Windows.Forms.Timer
$telTimer.Interval = 1000
$script:ThemeTick = 0
$telTimer.Add_Tick({
    $script:ThemeTick++
    if ($script:ThemeTick -ge 3) {
        $script:ThemeTick = 0
        $mode = Get-GpuUlSystemTheme -Override $Theme
        if ($mode -ne $script:ThemeMode) {
            $script:ThemeMode = $mode
            $script:Palette = Get-GpuUlThemePalette -Mode $mode
            Apply-GpuUlTheme
        }
    }

    $poller = $script:Poller
    if ($null -eq $poller) {
        if ($script:TelemetryState -ne 'unavailable') { $script:TelemetryState = 'unavailable'; $ui.PnlTel.Invalidate() }
        return
    }
    $newState = if ($poller.Paused -or $poller.MarkerPaused) { 'paused' } elseif ($null -ne $script:Telemetry) { 'live' } else { 'waiting' }
    $changed = ($newState -ne $script:TelemetryState)
    $script:TelemetryState = $newState
    $seq = $poller.Sequence
    if ($seq -ne $script:TelemetrySeq) {
        $script:TelemetrySeq = $seq
        $script:TelemetryError = [string]$poller.LastError
        $parsed = ConvertFrom-NvSmiTelemetry -Text ([string]$poller.LatestOutput) -PreferDeviceId ([string]$script:GuiCfg.targetDeviceId)
        if ($null -ne $parsed) {
            $script:Telemetry = $parsed
            Add-GpuUlTelemetrySample -History $script:TelHistory -Sample $parsed
            if ($script:TelemetryState -eq 'waiting') { $script:TelemetryState = 'live' }
        }
        $stampUtc = $poller.LastUpdateUtc
        if ($stampUtc -gt [DateTime]::MinValue) { $script:TelemetryStamp = $stampUtc.ToLocalTime().ToString('HH:mm:ss') }
        $changed = $true
    }
    if ($changed) { $ui.PnlTel.Invalidate() }
})

# ---------------------------------------------------------------------------------------------
# Setup wizard
# ---------------------------------------------------------------------------------------------

function Show-SetupWizardDialog {
    $disc = Get-GpuUlSystemDiscovery -RepoRoot $RepoRoot
    $curCfg = Get-GpuUlConfig -RepoRoot $RepoRoot -ConfigPath $ConfigPath

    $dlg = New-Object System.Windows.Forms.Form
    $dlg.AutoScaleDimensions = New-Object System.Drawing.SizeF(96, 96)
    $dlg.AutoScaleMode = 'Dpi'
    $dlg.Font = $script:Fonts.Base
    $dlg.Text = Get-UiText 'WizardTitle'
    $dlg.ClientSize = New-Object System.Drawing.Size(540, 358)
    $dlg.StartPosition = 'CenterParent'
    $dlg.FormBorderStyle = 'FixedDialog'
    $dlg.MaximizeBox = $false
    $dlg.MinimizeBox = $false

    $fields = @(
        @{ Key = 'Work';   Label = (Get-UiText 'WizardWork');   Val = $(if ($curCfg.workRoot) { $curCfg.workRoot } else { $disc.SuggestedWorkRoot }) },
        @{ Key = 'Drive';  Label = (Get-UiText 'WizardDrive');  Val = $(if ($curCfg.targetDrive) { $curCfg.targetDrive } elseif ($disc.Fat32Candidates.Count -gt 0) { $disc.Fat32Candidates[0].DriveLetter } else { 'Z:' }) },
        @{ Key = 'DevId';  Label = (Get-UiText 'WizardDevId');  Val = $(if ($curCfg.targetDeviceId) { $curCfg.targetDeviceId } else { $disc.DeviceId }) },
        @{ Key = 'ExpSm';  Label = (Get-UiText 'WizardExpSm');  Val = [string]$curCfg.expectedUnlockedSMs },
        @{ Key = 'Hint';   Label = (Get-UiText 'WizardHint');   Val = $(if ($curCfg.bootNextMatchHint) { $curCfg.bootNextMatchHint } else { 'NVUNLOCK' }) },
        @{ Key = 'PinTag'; Label = (Get-UiText 'WizardPinTag'); Val = [string]$curCfg.pinnedTag }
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
    $lblFat.Location = New-Object System.Drawing.Point(16, 250)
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
    $btnOk.Location = New-Object System.Drawing.Point(270, 306)
    $btnOk.Size = New-Object System.Drawing.Size(155, 34)
    $btnOk.DialogResult = 'OK'
    $dlg.Controls.Add($btnOk)

    $btnCan = New-Object System.Windows.Forms.Button
    $btnCan.Text = Get-UiText 'WizardCancel'
    $btnCan.Location = New-Object System.Drawing.Point(435, 306)
    $btnCan.Size = New-Object System.Drawing.Size(85, 34)
    $btnCan.DialogResult = 'Cancel'
    $dlg.Controls.Add($btnCan)
    $dlg.AcceptButton = $btnOk
    $dlg.CancelButton = $btnCan

    if ($dlg.ShowDialog($ui.Form) -eq 'OK') {
        $savePath = if ($ConfigPath) { $ConfigPath } else { Join-Path $RepoRoot 'config.local.json' }
        $expInt = 0
        [void][int]::TryParse($boxes['ExpSm'].Text.Trim(), [ref]$expInt)
        $curGa102 = if ($curCfg.PSObject.Properties.Match('ga102Payload').Count -gt 0 -and $curCfg.ga102Payload) { [string]$curCfg.ga102Payload } else { 'default' }
        $newObj = New-GpuUlConfigObject `
            -WorkRoot $boxes['Work'].Text.Trim() `
            -TargetDrive $boxes['Drive'].Text.Trim() `
            -Family $curCfg.family `
            -ReleaseChannel $curCfg.releaseChannel `
            -PinnedTag $boxes['PinTag'].Text.Trim() `
            -TargetDeviceId $boxes['DevId'].Text.Trim() `
            -TargetGpcs @($curCfg.targetGpcs) `
            -ExpectedUnlockedSMs $expInt `
            -CertSubject $(if ($curCfg.certSubject) { $curCfg.certSubject } else { $disc.ExistingCertSubj }) `
            -CertThumbprint $(if ($curCfg.certThumbprint) { $curCfg.certThumbprint } else { $disc.ExistingCertThumb }) `
            -AutoRunSeconds ([int]$curCfg.autoRunSeconds) `
            -DisableQuadro ([bool]$curCfg.disableQuadro) `
            -FixBlankStartMenu ([bool]$curCfg.fixBlankStartMenu) `
            -BootNextMatchHint $boxes['Hint'].Text.Trim() `
            -AutoTaskDelaySeconds ([int]$curCfg.autoTaskDelaySeconds) `
            -Ga102Payload $curGa102
        [void](Save-GpuUlLocalConfig -Path $savePath -ConfigObject $newObj)
        $script:GuiCfg = Get-GpuUlConfig -RepoRoot $RepoRoot -ConfigPath $ConfigPath
        Append-GuiLog "[wizard] Saved local config: $savePath"
        Start-GpuUlBackgroundRefresh
    }
    $dlg.Dispose()
}

# ---------------------------------------------------------------------------------------------
# Event wiring
# ---------------------------------------------------------------------------------------------

function Get-RebootPromptKey {
    if (Test-SnapshotTuring) { return 'ConfirmRebootTuring' }
    if (Test-SnapshotAmpere) { return 'ConfirmRebootAmpere' }
    return 'ConfirmReboot'
}

$ui.BtnLang.Add_Click({
    $script:CurrentLang = if ($script:CurrentLang -eq 'zh') { 'en' } else { 'zh' }
    Apply-GpuUlLocalization
})
$ui.BtnRefresh.Add_Click({ Start-GpuUlBackgroundRefresh })
$ui.BtnClear.Add_Click({ $ui.TxtLog.Clear() })
$ui.BtnToggleLog.Add_Click({ Set-GpuUlLogCollapsed -Collapsed (-not $script:LogCollapsed) })
$ui.BtnCopyLog.Add_Click({
    try {
        if ($ui.TxtLog.TextLength -gt 0) { [System.Windows.Forms.Clipboard]::SetText($ui.TxtLog.Text) }
        Append-GuiLog (Get-UiText 'LogCopied')
    } catch {
        Append-GuiLog ('[gui] Clipboard error: ' + $_.Exception.Message)
    }
})
$ui.BtnExportLog.Add_Click({
    $dlg = New-Object System.Windows.Forms.SaveFileDialog
    $dlg.Filter = 'Text (*.txt)|*.txt|All files (*.*)|*.*'
    $dlg.FileName = ('gpu-ul-log-{0}.txt' -f (Get-Date -Format 'yyyyMMdd-HHmmss'))
    $logDir = Join-Path ([string]$script:GuiCfg.workRoot) 'logs'
    if (Test-Path -LiteralPath $logDir -PathType Container) { $dlg.InitialDirectory = $logDir }
    try {
        if ($dlg.ShowDialog($ui.Form) -eq 'OK') {
            $body = $ui.TxtLog.Text.Replace("`r`n", "`n").Replace("`r", "`n")
            Write-Utf8NoBom -Path $dlg.FileName -Content ($body + "`n")
            Append-GuiLog ((Get-UiText 'LogExportedFmt') -f $dlg.FileName)
        }
    } catch {
        Append-GuiLog ('[gui] Export error: ' + $_.Exception.Message)
    } finally {
        $dlg.Dispose()
    }
})
$ui.BtnWizard.Add_Click({ Show-SetupWizardDialog })
$ui.BtnPartGuide.Add_Click({ Start-GuiCliProcess -CliArguments 'partition-guide' })
$ui.BtnUpgrade.Add_Click({
    if (Test-SnapshotReadOnly) {
        Start-GuiCliProcess -CliArguments 'sync'
    } else {
        Start-GuiCliProcess -CliArguments 'upgrade'
    }
})
$ui.BtnVerify.Add_Click({ Start-GuiCliProcess -CliArguments 'verify' })
$ui.BtnScan.Add_Click({ Start-GuiCliProcess -CliArguments 'scan -AutoSync' -RequireElevation })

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
    $ans = [System.Windows.Forms.MessageBox]::Show((Get-UiText (Get-RebootPromptKey)), 'GPU-UL', 'YesNo', 'Warning')
    if ($ans -ne 'Yes') { return }
    Start-GuiCliProcess -CliArguments 'oneclick -RebootUnlock' -RequireElevation
})

$ui.BtnSmart.Add_Click({
    if (-not $script:LastPlan) {
        Start-GpuUlBackgroundRefresh
        return
    }
    switch ($script:LastPlan.Stage) {
        'ReadOnlyScanOnly' { Start-GuiCliProcess -CliArguments 'scan -AutoSync' -RequireElevation }
        'InitConfig'       { Show-SetupWizardDialog }
        'SyncAndDeploy'    { Start-GuiCliProcess -CliArguments 'upgrade' }
        'UnlockNow'        { Start-GuiCliProcess -CliArguments 'unlock' -RequireElevation }
        'AlreadyUnlocked'  { Start-GuiCliProcess -CliArguments 'verify' }
        'RebootToUnlock'   {
            $ans = [System.Windows.Forms.MessageBox]::Show((Get-UiText (Get-RebootPromptKey)), 'GPU-UL', 'YesNo', 'Warning')
            if ($ans -eq 'Yes') {
                Start-GuiCliProcess -CliArguments 'oneclick -RebootUnlock' -RequireElevation
            }
        }
    }
})

$ui.Form.Add_HandleCreated({
    [void][GpuUl.NativeTheme]::SetDarkTitleBar($ui.Form.Handle, ($script:ThemeMode -eq 'dark'))
})

$ui.Form.Add_FormClosing({
    if ($null -ne $script:ActiveRunner) {
        $script:ActiveRunner.Cancel()
        $script:ActiveRunner.Dispose()
        $script:ActiveRunner = $null
    }
    $taskTimer.Stop()
    $telTimer.Stop()
    if ($null -ne $script:Poller) { $script:Poller.Stop() }
})

# ---------------------------------------------------------------------------------------------
# Smoke test (headless, deterministic) or interactive start
# ---------------------------------------------------------------------------------------------

Apply-GpuUlLocalization
Apply-GpuUlTheme

if ($SmokeTest) {
    $mockSnap = [pscustomobject]@{
        ConfigPresent = $true; WorkRoot = 'E:\work'; TargetDrive = 'Z:'; ExpectedUnlockedSMs = 78
        AutoRunSeconds = 3; IsTuringGpu = $false; IsAmpereGpu = $false; IsReadOnlyGpu = $false
        ActiveRelease = 'v2.3.0-rc8'; SsdiagName = 'ssdiag-x86_64-windows-0.9.16.exe'
        TargetEfiExists = $true; TargetEfiSigner = 'CN=NVUU-SB-TEST'; TargetEfiSha256 = '0123456789abcdef'
        LoaderLogExists = $true; LoaderLogPassed = $true; LoaderLogSummary = 'PASS (v2.3.0-rc8)'
        AutoTaskInstalled = $true; LiveGpuName = 'NVIDIA GeForce RTX 4080'; LiveDriverVersion = '621.47'
        LiveCudaSMs = 78; LiveCudaCores = 9984
    }
    $mockPlan = Resolve-OneClickPlan -Snapshot $mockSnap
    $script:LastSnapshot = $mockSnap
    $script:LastPlan = $mockPlan
    $script:Topology = [pscustomobject]@{
        Source = 'ovr-post-20270101-110439.txt'; Path = ''; Time = (Get-Date); IsCurrentBoot = $true
        DieName = 'AD103'; ActiveTpcs = 39; FullDieTpcs = 40; ActiveSms = 78; FullDieSms = 80
        Matrix = @(
            [pscustomobject]@{ Gpc = 0; Tags = @('OFF', 'ON', 'ON', 'ON', 'ON', 'ON') },
            [pscustomobject]@{ Gpc = 1; Tags = @('ON', 'ON', 'ON', 'ON', 'ON', 'ON') },
            [pscustomobject]@{ Gpc = 2; Tags = @('ON', 'ON', 'ON', 'ON', 'ON', 'ON') },
            [pscustomobject]@{ Gpc = 3; Tags = @('ON', 'ON', 'ON', 'ON') },
            [pscustomobject]@{ Gpc = 4; Tags = @('ON', 'ON', 'ON', 'ON', 'ON', 'ON') },
            [pscustomobject]@{ Gpc = 5; Tags = @('ON', 'ON', 'REC', 'ON', 'ON', 'ON') },
            [pscustomobject]@{ Gpc = 6; Tags = @('ON', 'ON', 'ON', 'ON', 'ON', 'DEF') }
        )
    }
    $script:Telemetry = ConvertFrom-NvSmiTelemetry -Text '0x270410DE, NVIDIA GeForce RTX 4080, 48, 118.40, 320.00, 2730, 11201, 2240, 16376, 37, 30'
    $script:TelemetryState = 'live'
    $script:TelemetryStamp = '11:05:08'
    $script:MaxGpuClk = 2805.0
    $script:MaxMemClk = 11201.0
    for ($si = 0; $si -lt 30; $si++) {
        $wave = [Math]::Sin($si / 4.0)
        $line = ('0x270410DE, NVIDIA GeForce RTX 4080, {0:F0}, {1:F1}, 320.00, {2:F0}, 11201, {3:F0}, 16376, {4:F0}, {5:F0}' -f (44 + 6 * $wave), (90 + 60 * [Math]::Abs($wave)), (2400 + 330 * $wave), (2100 + 200 * $wave), (20 + 30 * [Math]::Abs($wave)), (28 + 6 * $wave))
        Add-GpuUlTelemetrySample -History $script:TelHistory -Sample (ConvertFrom-NvSmiTelemetry -Text $line)
    }
    $histOk = ($script:TelHistory['TempC'].Count -eq 30)

    $script:CurrentLang = 'en'
    Apply-GpuUlLocalization
    $enTitle = $ui.Form.Text
    $script:CurrentLang = 'zh'
    Apply-GpuUlLocalization
    $zhTitle = $ui.Form.Text

    # Exercise every custom painter in both palettes on an off-screen bitmap (throws on any bug)
    $paintErrors = @()
    foreach ($mode in @('dark', 'light')) {
        $script:ThemeMode = $mode
        $script:Palette = Get-GpuUlThemePalette -Mode $mode
        Apply-GpuUlTheme
        $bmp = New-Object System.Drawing.Bitmap(640, 320)
        $gfx = [System.Drawing.Graphics]::FromImage($bmp)
        try {
            Draw-GpuUlStepper -Gfx $gfx -PanelWidth 640 -PanelHeight 44
            Draw-GpuUlTelemetry -Gfx $gfx -PanelWidth 420 -PanelHeight 300
            Draw-GpuUlTopology -Gfx $gfx -PanelWidth 600 -PanelHeight 220
        } catch {
            $paintErrors += ("{0}: {1}" -f $mode, $_.Exception.Message)
        } finally {
            $gfx.Dispose()
            $bmp.Dispose()
        }
    }
    $darkBack = (Get-GpuUlThemePalette -Mode 'dark').FormBack
    $lightBack = (Get-GpuUlThemePalette -Mode 'light').FormBack

    # Core map hit-testing + hover text
    $cellCount = @($script:TopoCells).Count
    $recCell = @($script:TopoCells | Where-Object { $_.Tag -eq 'REC' })[0]
    $hitCell = $null
    $recTip = ''
    if ($recCell) {
        $hitCell = Find-GpuUlTopoCell -Cells $script:TopoCells -X ($recCell.X + 1) -Y ($recCell.Y + 1)
        $recTip = Get-GpuUlTopoTipText -Cell $recCell
    }
    $topoOk = ($cellCount -eq 40 -and $null -ne $hitCell -and $hitCell.Gpc -eq 5 -and $hitCell.Tpc -eq 2 -and $recTip -match 'GPC5\.TPC2 \[REC\]')

    # Log collapse state (works before the form is shown; splitter geometry applied once shown).
    # Control.Visible reports effective visibility (false while the form is hidden), so the
    # pre-show check uses the collapse state and toggle caption only.
    Set-GpuUlLogCollapsed -Collapsed $true
    $collapseOk = ($script:LogCollapsed -and $ui.BtnToggleLog.Text -eq (Get-UiText 'LogExpandBtn'))
    Set-GpuUlLogCollapsed -Collapsed $false
    $collapseOk = ($collapseOk -and -not $script:LogCollapsed -and $ui.BtnToggleLog.Text -eq (Get-UiText 'LogCollapseBtn'))

    Append-GuiLog '[ERR] sample error line'
    Append-GuiLog '  [PASS] sample pass line'
    $logOk = ($ui.TxtLog.Text -match 'sample error line' -and $ui.TxtLog.Text -match 'sample pass line')

    $turingSnap = [pscustomobject]@{
        ConfigPresent = $true; WorkRoot = 'E:\work'; TargetDrive = 'Z:'; ExpectedUnlockedSMs = 0
        AutoRunSeconds = 0; IsTuringGpu = $true; IsAmpereGpu = $false; IsReadOnlyGpu = $false
        ActiveRelease = 'v2.3.0-rc8'; SsdiagName = 'ssdiag-x86_64-windows-0.9.16.exe'
        TargetEfiExists = $true; TargetEfiSigner = 'CN=TEST'; TargetEfiSha256 = '0123456789abcdef'
        LoaderLogExists = $true; LoaderLogPassed = $true; LoaderLogSummary = 'PASS (v2.3.0-rc8, Turing)'
        AutoTaskInstalled = $false; LiveGpuName = 'NVIDIA GeForce RTX 2080'; LiveDriverVersion = '560.94'
        LiveCudaSMs = 48; LiveCudaCores = 3072
    }
    $turingPlan = Resolve-OneClickPlan -Snapshot $turingSnap
    $script:LastSnapshot = $turingSnap
    $script:LastPlan = $turingPlan
    Render-GpuUlSnapshot -Snap $turingSnap -Plan $turingPlan
    $turingBtnDisabled = (-not $ui.BtnAutoTask.Enabled)
    $turingDotColor = $ui.LblDots['Task'].ForeColor

    $pascalSnap = [pscustomobject]@{
        ConfigPresent = $true; WorkRoot = 'E:\work'; TargetDrive = ''; ExpectedUnlockedSMs = 0
        AutoRunSeconds = 0; IsTuringGpu = $false; IsAmpereGpu = $false; IsReadOnlyGpu = $true
        ActiveRelease = 'v2.3.0-rc8'; SsdiagName = 'ssdiag-x86_64-windows-0.9.16.exe'
        TargetEfiExists = $false; TargetEfiSigner = ''; TargetEfiSha256 = ''
        LoaderLogExists = $false; LoaderLogPassed = $false; LoaderLogSummary = ''
        AutoTaskInstalled = $false; LiveGpuName = 'NVIDIA GeForce GTX 1080 Ti'; LiveDriverVersion = '560.94'
        LiveCudaSMs = 28; LiveCudaCores = 3584
    }
    $pascalPlan = Resolve-OneClickPlan -Snapshot $pascalSnap
    $script:LastSnapshot = $pascalSnap
    $script:LastPlan = $pascalPlan
    Render-GpuUlSnapshot -Snap $pascalSnap -Plan $pascalPlan
    $pascalRebootDisabled = (-not $ui.BtnReboot.Enabled)
    $pascalTaskDisabled = (-not $ui.BtnAutoTask.Enabled)
    $pascalAutoRunDisabled = (-not $ui.CmbAutoRun.Enabled -and -not $ui.BtnApplyAR.Enabled)

    if ($SnapshotDir) {
        New-Item -ItemType Directory -Force -Path $SnapshotDir | Out-Null
        $script:LastSnapshot = $mockSnap
        $script:LastPlan = $mockPlan
        $ui.TxtLog.Clear()
        foreach ($l in @('> gpu-ul.ps1 verify', '=== GPU-UL Independent CUDA Multi-SM Verification ===', '  CUDA SMs/Cores : 78 SMs (9984 CUDA cores)', 'WARNING: sample warning line', '[ERR] sample error line', '  VERDICT        : PASS', '--- Done (exit=0) ---')) { Append-GuiLog $l }
        $ui.Form.StartPosition = 'Manual'
        $ui.Form.Location = New-Object System.Drawing.Point(20, 20)
        $ui.Form.ShowInTaskbar = $false
        $ui.Form.Show()
        [System.Windows.Forms.Application]::DoEvents()
        Initialize-GpuUlSplitLayout
        $script:TopoHoverKey = '5.2'
        foreach ($mode in @('dark', 'light')) {
            $script:ThemeMode = $mode
            $script:Palette = Get-GpuUlThemePalette -Mode $mode
            Apply-GpuUlTheme
            [System.Windows.Forms.Application]::DoEvents()
            $shot = New-Object System.Drawing.Bitmap($ui.Form.Width, $ui.Form.Height)
            $ui.Form.DrawToBitmap($shot, (New-Object System.Drawing.Rectangle(0, 0, $ui.Form.Width, $ui.Form.Height)))
            $shot.Save((Join-Path $SnapshotDir ("gpu-ul-gui-$mode.png")), [System.Drawing.Imaging.ImageFormat]::Png)
            $shot.Dispose()
        }
        Set-GpuUlLogCollapsed -Collapsed $true
        [System.Windows.Forms.Application]::DoEvents()
        $shownCollapsedH = $ui.Split.Panel2.Height
        $expectedCollapsedH = Get-GpuUlLogCollapsedHeight
        $shot = New-Object System.Drawing.Bitmap($ui.Form.Width, $ui.Form.Height)
        $ui.Form.DrawToBitmap($shot, (New-Object System.Drawing.Rectangle(0, 0, $ui.Form.Width, $ui.Form.Height)))
        $shot.Save((Join-Path $SnapshotDir 'gpu-ul-gui-log-collapsed.png'), [System.Drawing.Imaging.ImageFormat]::Png)
        $shot.Dispose()
        if ($shownCollapsedH -gt ($expectedCollapsedH + 6) -or $ui.CardLog.Body.Visible) {
            Write-Host ("[smoke] collapsed Panel2={0} expected<={1} bodyVisible={2}" -f $shownCollapsedH, ($expectedCollapsedH + 6), $ui.CardLog.Body.Visible)
            $collapseOk = $false
        }
        Set-GpuUlLogCollapsed -Collapsed $false
        [System.Windows.Forms.Application]::DoEvents()
        if ($ui.Split.Panel2.Height -le ($expectedCollapsedH + 6) -or -not $ui.CardLog.Body.Visible) {
            Write-Host ("[smoke] expanded Panel2={0} bodyVisible={1}" -f $ui.Split.Panel2.Height, $ui.CardLog.Body.Visible)
            $collapseOk = $false
        }
        $ui.Form.Hide()
    }

    $ui.Form.Dispose()
    $taskTimer.Dispose()
    $telTimer.Dispose()

    if (-not $enTitle -or -not $zhTitle -or $enTitle -eq $zhTitle) {
        throw "GUI localization smoke test failed: en='$enTitle' zh='$zhTitle'"
    }
    if ($paintErrors.Count -gt 0) {
        throw ("GUI painter smoke test failed: " + ($paintErrors -join '; '))
    }
    if ($darkBack.ToArgb() -eq $lightBack.ToArgb()) {
        throw "GUI theme smoke test failed: dark and light palettes are identical"
    }
    if (-not $logOk) {
        throw "GUI color log smoke test failed"
    }
    if (-not $histOk) {
        throw "GUI telemetry history smoke test failed"
    }
    if (-not $topoOk) {
        throw "GUI core map hit-test smoke test failed: cells=$cellCount"
    }
    if (-not $collapseOk) {
        throw "GUI log collapse/expand smoke test failed"
    }
    if (-not $turingBtnDisabled -or $turingPlan.Stage -ne 'AlreadyUnlocked' -or $turingDotColor.ToArgb() -ne $script:Palette.Ok.ToArgb()) {
        throw "GUI Turing smoke check failed: Stage=$($turingPlan.Stage) BtnAutoTaskDisabled=$turingBtnDisabled"
    }
    if ($pascalPlan.Stage -ne 'ReadOnlyScanOnly' -or -not $pascalRebootDisabled -or -not $pascalTaskDisabled -or -not $pascalAutoRunDisabled) {
        throw "GUI Pascal ReadOnlyScanOnly smoke check failed: Stage=$($pascalPlan.Stage) BtnRebootDisabled=$pascalRebootDisabled BtnAutoTaskDisabled=$pascalTaskDisabled AutoRunDisabled=$pascalAutoRunDisabled"
    }
    Write-Output "[PASS] GPU-UL WinForms GUI smoke test passed (EN & ZH, dark & light painters, sparklines, core map hover, log splitter, color log, Turing & Pascal ReadOnly awareness)"
    exit 0
}

$script:Poller = New-GpuUlSmiPoller -IntervalMs 2000 -PauseMarkerPath (Get-OvrRaceMarkerPath -LogDir (Join-Path ([string]$script:GuiCfg.workRoot) 'logs'))
if ($null -ne $script:Poller) {
    $script:Poller.Start()
} else {
    $script:TelemetryState = 'unavailable'
}

$ui.Form.Add_Shown({
    $wa = [System.Windows.Forms.Screen]::FromControl($ui.Form).WorkingArea
    if ($ui.Form.Width -gt $wa.Width -or $ui.Form.Height -gt $wa.Height) {
        $ui.Form.WindowState = 'Maximized'
    }
    Initialize-GpuUlSplitLayout
    $taskTimer.Start()
    $telTimer.Start()
    Start-GpuUlBackgroundRefresh
})

[void]$ui.Form.ShowDialog()

$taskTimer.Dispose()
$telTimer.Dispose()
if ($null -ne $script:Poller) { $script:Poller.Stop() }
if ($null -ne $script:BgJob) {
    try { $script:BgJob.PS.Stop() } catch {}
    try { $script:BgJob.PS.Dispose() } catch {}
}
if ($null -ne $script:BgRunspace) {
    try { $script:BgRunspace.Close() } catch {}
    try { $script:BgRunspace.Dispose() } catch {}
}
$ui.Form.Dispose()
