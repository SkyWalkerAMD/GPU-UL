#requires -Version 5.1
# GuiSupport.ps1 - Pure helpers for the visual console: system theme + palettes, nvidia-smi telemetry
# poller (compiled C#, no PowerShell runspace on the worker thread), SM/TPC topology discovery from
# ssdiag logs, 5-step progress mapping, per-row status levels, log line levels, and UTF-8 log tailing.

function Get-GpuUlSystemTheme {
    param(
        [ValidateSet('', 'dark', 'light')]
        [string]$Override = ''
    )
    if ($Override) { return $Override }
    try {
        $v = (Get-ItemProperty -Path 'HKCU:\Software\Microsoft\Windows\CurrentVersion\Themes\Personalize' -Name 'AppsUseLightTheme' -ErrorAction Stop).AppsUseLightTheme
        if ($null -ne $v -and [int]$v -eq 0) { return 'dark' }
    } catch {}
    return 'light'
}

function Get-GpuUlThemePalette {
    param(
        [ValidateSet('dark', 'light')]
        [string]$Mode = 'light'
    )
    Add-Type -AssemblyName System.Drawing
    $c = { param($r, $g, $b) [System.Drawing.Color]::FromArgb($r, $g, $b) }

    # The header bar and the log console stay dark in both modes (terminal look, tuned log colors).
    $common = @{
        HeaderBack = (& $c 2 6 23)
        HeaderText = (& $c 248 250 252)
        HeaderSub  = (& $c 148 163 184)
        LogBack    = (& $c 2 6 23)
        LogInfo    = (& $c 226 232 240)
        LogErr     = (& $c 248 113 113)
        LogWarn    = (& $c 250 204 21)
        LogPass    = (& $c 74 222 128)
        LogCmd     = (& $c 96 165 250)
        LogMeta    = (& $c 148 163 184)
    }

    if ($Mode -eq 'dark') {
        $p = @{
            Mode         = 'dark'
            FormBack     = (& $c 15 23 42)
            Card         = (& $c 30 41 59)
            Border       = (& $c 51 65 85)
            Text         = (& $c 226 232 240)
            SubText      = (& $c 148 163 184)
            Accent       = (& $c 59 130 246)
            Ok           = (& $c 34 197 94)
            Warn         = (& $c 234 179 8)
            Err          = (& $c 239 68 68)
            Idle         = (& $c 100 116 139)
            Track        = (& $c 51 65 85)
            ButtonBack   = (& $c 30 41 59)
            ButtonBorder = (& $c 71 85 105)
            CellOn       = (& $c 34 197 94)
            CellOff      = (& $c 234 179 8)
            CellRec      = (& $c 249 115 22)
            CellDef      = (& $c 239 68 68)
            CellUnknown  = (& $c 71 85 105)
        }
    } else {
        $p = @{
            Mode         = 'light'
            FormBack     = (& $c 241 245 249)
            Card         = (& $c 255 255 255)
            Border       = (& $c 203 213 225)
            Text         = (& $c 15 23 42)
            SubText      = (& $c 71 85 105)
            Accent       = (& $c 37 99 235)
            Ok           = (& $c 22 163 74)
            Warn         = (& $c 202 138 4)
            Err          = (& $c 220 38 38)
            Idle         = (& $c 148 163 184)
            Track        = (& $c 226 232 240)
            ButtonBack   = (& $c 255 255 255)
            ButtonBorder = (& $c 203 213 225)
            CellOn       = (& $c 22 163 74)
            CellOff      = (& $c 234 179 8)
            CellRec      = (& $c 234 88 12)
            CellDef      = (& $c 220 38 38)
            CellUnknown  = (& $c 203 213 225)
        }
    }
    foreach ($k in $common.Keys) { $p[$k] = $common[$k] }
    return $p
}

function Get-OneClickStepIndex {
    param([string]$Stage = '')
    switch ($Stage) {
        'ReadOnlyScanOnly' { return [pscustomobject]@{ Current = 0; AllDone = $false; ReadOnly = $true } }
        'InitConfig'       { return [pscustomobject]@{ Current = 0; AllDone = $false; ReadOnly = $false } }
        'SyncAndDeploy'    { return [pscustomobject]@{ Current = 1; AllDone = $false; ReadOnly = $false } }
        'RebootToUnlock'   { return [pscustomobject]@{ Current = 2; AllDone = $false; ReadOnly = $false } }
        'UnlockNow'        { return [pscustomobject]@{ Current = 3; AllDone = $false; ReadOnly = $false } }
        'AlreadyUnlocked'  { return [pscustomobject]@{ Current = 4; AllDone = $true;  ReadOnly = $false } }
        default            { return [pscustomobject]@{ Current = -1; AllDone = $false; ReadOnly = $false } }
    }
}

function Get-GpuUlStatusLevels {
    param(
        [Parameter(Mandatory = $true)]
        $Snapshot
    )
    $has = { param($name) $Snapshot.PSObject.Properties.Match($name).Count -gt 0 }
    $isReadOnly = ((& $has 'IsReadOnlyGpu') -and [bool]$Snapshot.IsReadOnlyGpu)
    $isTuring = ((& $has 'IsTuringGpu') -and [bool]$Snapshot.IsTuringGpu)
    $isAmpere = ((& $has 'IsAmpereGpu') -and [bool]$Snapshot.IsAmpereGpu)

    $gpu = 'err'
    if ($isReadOnly) {
        $gpu = 'ok'
    } elseif ((& $has 'LiveGpuName') -and $Snapshot.LiveGpuName) {
        $gpu = 'ok'
        if ($Snapshot.ExpectedUnlockedSMs -gt 0 -and $Snapshot.LiveCudaSMs -gt 0 -and $Snapshot.LiveCudaSMs -lt $Snapshot.ExpectedUnlockedSMs) {
            $gpu = 'warn'
        }
    }

    $release = 'warn'
    if ($Snapshot.ActiveRelease) {
        $release = if ((& $has 'SsdiagName') -and $Snapshot.SsdiagName) { 'ok' } else { 'warn' }
    }

    $media = 'warn'
    if ($isReadOnly) {
        $media = 'idle'
    } elseif ($Snapshot.TargetDrive) {
        if ($Snapshot.TargetEfiExists) {
            $media = if ((& $has 'TargetEfiSigner') -and $Snapshot.TargetEfiSigner -and $Snapshot.TargetEfiSigner -ne '(unsigned)') { 'ok' } else { 'warn' }
        } else {
            $media = 'err'
        }
    }

    $audit = 'idle'
    if (-not $isReadOnly) {
        if ($Snapshot.LoaderLogPassed) {
            $audit = 'ok'
        } elseif ((& $has 'LoaderLogExists') -and $Snapshot.LoaderLogExists) {
            $audit = 'warn'
        }
    }

    $taskInstalled = ((& $has 'AutoTaskInstalled') -and [bool]$Snapshot.AutoTaskInstalled)
    $task = if ($isReadOnly) {
        'ok'
    } elseif ($isTuring -or $isAmpere) {
        if ($taskInstalled) { 'warn' } else { 'ok' }
    } else {
        if ($taskInstalled) { 'ok' } else { 'warn' }
    }

    return @{
        Gpu     = $gpu
        Release = $release
        Media   = $media
        Audit   = $audit
        Task    = $task
        Next    = 'accent'
    }
}

function Get-LogLineLevel {
    param([string]$Line = '')
    if ($null -eq $Line) { return 'info' }
    if ($Line -match '^--- Done \(exit=0\)') { return 'pass' }
    if ($Line -match '^--- Done') { return 'err' }
    if ($Line -match '^\[ERR\]' -or $Line -match '\bERROR\b' -or $Line -match '\bFAIL(ED|URE)?\b' -or $Line -match '\bREFUSED\b' -or $Line -match '\bCRITICAL\b') { return 'err' }
    if ($Line -match '^WARNING:' -or $Line -match '^\u8b66\u544a' -or $Line -match '\[WARN' -or $Line -match '\bWARN\b' -or $Line -match '\bSTALE\b' -or $Line -match 'NOT_UNLOCKED' -or $Line -match '^\[RETRY') { return 'warn' }
    if ($Line -match '\[PASS\]' -or $Line -match '\bPASS\b' -or $Line -match '^\s*OK\s' -or $Line -match '\bOK\b' -or $Line -match 'RACE-OK' -or $Line -match '\bUNLOCKED\b' -or $Line -match '\bCOMPLETE\b' -or $Line -match '\bSUCCESS\b') { return 'pass' }
    if ($Line -match '^>\s' -or $Line -match '^\[UAC\]' -or $Line -match '^===') { return 'cmd' }
    if ($Line -match '^\[(wizard|config|shortcut|refresh|gui)\]') { return 'meta' }
    return 'info'
}

function ConvertTo-GpuUlNullableDouble {
    param([string]$Text)
    if ($null -eq $Text) { return $null }
    $t = $Text.Trim()
    if (-not $t -or $t -match '^\[?N/A\]?$' -or $t -match '(?i)not supported|unknown|error') { return $null }
    $t = ($t -replace '[^0-9.\-]', '')
    $d = 0.0
    if ([double]::TryParse($t, [Globalization.NumberStyles]::Float, [Globalization.CultureInfo]::InvariantCulture, [ref]$d)) {
        return $d
    }
    return $null
}

function Get-GpuUlSmiQueryArguments {
    return '--query-gpu=pci.device_id,name,temperature.gpu,power.draw,power.limit,clocks.gr,clocks.mem,memory.used,memory.total,utilization.gpu,fan.speed --format=csv,noheader,nounits'
}

function ConvertFrom-NvSmiTelemetry {
    param(
        [string]$Text = '',
        [string]$PreferDeviceId = ''
    )
    $rows = @()
    foreach ($ln in ($Text -split "\r?\n")) {
        if (-not $ln.Trim()) { continue }
        $f = @($ln.Split(',') | ForEach-Object { $_.Trim() })
        if ($f.Count -lt 11) { continue }
        $dev = ''
        if ($f[0] -match '^0x([0-9a-fA-F]{4})([0-9a-fA-F]{4})$') {
            $dev = $matches[1].ToLowerInvariant()
        }
        $rows += [pscustomobject]@{
            Valid        = $true
            DeviceId     = $dev
            Name         = $f[1]
            TempC        = ConvertTo-GpuUlNullableDouble $f[2]
            PowerW       = ConvertTo-GpuUlNullableDouble $f[3]
            PowerLimitW  = ConvertTo-GpuUlNullableDouble $f[4]
            GpuClockMHz  = ConvertTo-GpuUlNullableDouble $f[5]
            MemClockMHz  = ConvertTo-GpuUlNullableDouble $f[6]
            VramUsedMiB  = ConvertTo-GpuUlNullableDouble $f[7]
            VramTotalMiB = ConvertTo-GpuUlNullableDouble $f[8]
            UtilPct      = ConvertTo-GpuUlNullableDouble $f[9]
            FanPct       = ConvertTo-GpuUlNullableDouble $f[10]
        }
    }
    if ($rows.Count -eq 0) { return $null }
    if ($PreferDeviceId) {
        $want = $PreferDeviceId.Trim().ToLowerInvariant() -replace '^10de:', ''
        foreach ($r in $rows) {
            if ($r.DeviceId -eq $want) { return $r }
        }
    }
    return $rows[0]
}

function Resolve-NvidiaSmiPath {
    $cmd = Get-Command nvidia-smi.exe -ErrorAction SilentlyContinue
    if ($cmd) { return $cmd.Source }
    foreach ($p in @(
        (Join-Path $env:SystemRoot 'System32\nvidia-smi.exe'),
        (Join-Path $env:ProgramFiles 'NVIDIA Corporation\NVSMI\nvidia-smi.exe')
    )) {
        if ($p -and (Test-Path -LiteralPath $p -PathType Leaf)) { return $p }
    }
    return ''
}

function Get-GpuUlLatestTopology {
    param(
        [Parameter(Mandatory = $true)]
        [string]$LogDir,
        [Nullable[DateTime]]$BootTime = $null,
        [int]$MaxCandidates = 8
    )
    if (-not (Test-Path -LiteralPath $LogDir -PathType Container)) { return $null }
    $files = @(Get-ChildItem -LiteralPath $LogDir -File -ErrorAction SilentlyContinue |
        Where-Object { $_.Name -match '^(scan|ovr-post|ovr-pre)-\d{8}-\d{6}\.txt$' } |
        Sort-Object LastWriteTime -Descending |
        Select-Object -First $MaxCandidates)
    foreach ($f in $files) {
        $text = ''
        try {
            $text = [IO.File]::ReadAllText($f.FullName, [Text.Encoding]::UTF8)
        } catch {
            continue
        }
        $parsed = Parse-SsdiagOutput -Text $text
        if ($parsed.GpcMatrix.Count -gt 0) {
            $isCurrent = $false
            if ($null -ne $BootTime) {
                $isCurrent = ($f.LastWriteTime -ge ([datetime]$BootTime))
            }
            return [pscustomobject]@{
                Source        = $f.Name
                Path          = $f.FullName
                Time          = $f.LastWriteTime
                IsCurrentBoot = $isCurrent
                DieName       = $parsed.DieName
                ActiveTpcs    = $parsed.ActiveTpcs
                FullDieTpcs   = $parsed.FullDieTpcs
                ActiveSms     = $parsed.ActiveSms
                FullDieSms    = $parsed.FullDieSms
                SmPerTpc      = $(if ($parsed.PSObject.Properties.Match('SmPerTpc').Count -gt 0 -and [int]$parsed.SmPerTpc -gt 0) { [int]$parsed.SmPerTpc } else { 2 })
                Matrix        = $parsed.GpcMatrix
            }
        }
    }
    return $null
}

$script:GpuUlTelemetryKeys = @('TempC', 'PowerW', 'GpuClockMHz', 'MemClockMHz', 'VramUsedMiB', 'UtilPct', 'FanPct')

function New-GpuUlTelemetryHistory {
    param([int]$MaxPoints = 30)
    $h = @{ MaxPoints = [Math]::Max(2, $MaxPoints) }
    foreach ($k in $script:GpuUlTelemetryKeys) {
        $h[$k] = New-Object 'System.Collections.Generic.List[double]'
    }
    return $h
}

function Add-GpuUlTelemetrySample {
    param(
        [Parameter(Mandatory = $true)]
        [hashtable]$History,
        [Parameter(Mandatory = $true)]
        $Sample
    )
    foreach ($k in $script:GpuUlTelemetryKeys) {
        $v = $null
        if ($Sample.PSObject.Properties.Match($k).Count -gt 0) { $v = $Sample.$k }
        $d = if ($null -eq $v) { [double]::NaN } else { [double]$v }
        $History[$k].Add($d)
        while ($History[$k].Count -gt [int]$History.MaxPoints) {
            $History[$k].RemoveAt(0)
        }
    }
}

function Get-GpuUlSparklinePoints {
    # Maps a value series onto a rectangle; new samples enter from the right edge so the
    # chart scrolls left. NaN samples (nvidia-smi N/A) are skipped.
    param(
        [double[]]$Values = @(),
        [double]$Min = 0.0,
        [double]$Max = 100.0,
        [single]$X = 0,
        [single]$Y = 0,
        [single]$Width = 100,
        [single]$Height = 10,
        [int]$Capacity = 0
    )
    Add-Type -AssemblyName System.Drawing
    $pts = New-Object 'System.Collections.Generic.List[System.Drawing.PointF]'
    $n = @($Values).Count
    if ($n -eq 0 -or $Width -le 0 -or $Height -le 0) {
        return ,($pts.ToArray())
    }
    $slots = if ($Capacity -gt 1) { [Math]::Max($Capacity, $n) } else { [Math]::Max(2, $n) }
    $step = [double]$Width / ($slots - 1)
    $offset = $slots - $n
    $range = $Max - $Min
    if ($range -le 0) { $range = 1.0 }
    for ($i = 0; $i -lt $n; $i++) {
        $v = [double]$Values[$i]
        if ([double]::IsNaN($v)) { continue }
        $ratio = ($v - $Min) / $range
        if ($ratio -lt 0) { $ratio = 0.0 }
        if ($ratio -gt 1) { $ratio = 1.0 }
        $px = [single]($X + ($offset + $i) * $step)
        $py = [single]($Y + $Height - $ratio * $Height)
        $pts.Add((New-Object System.Drawing.PointF($px, $py)))
    }
    return ,($pts.ToArray())
}

function Get-GpuUlSeriesRange {
    # Auto-scales a sparkline to the recent data (so small trends stay visible) while keeping a
    # minimum vertical span and staying inside [Floor, Ceiling].
    param(
        [double[]]$Values = @(),
        [double]$MinSpan = 10.0,
        [double]$Floor = 0.0,
        [double]$Ceiling = [double]::MaxValue
    )
    $lo = [double]::NaN
    $hi = [double]::NaN
    foreach ($v in @($Values)) {
        $d = [double]$v
        if ([double]::IsNaN($d)) { continue }
        if ([double]::IsNaN($lo) -or $d -lt $lo) { $lo = $d }
        if ([double]::IsNaN($hi) -or $d -gt $hi) { $hi = $d }
    }
    if ([double]::IsNaN($lo)) {
        return [pscustomobject]@{ Min = $Floor; Max = [Math]::Min($Ceiling, $Floor + $MinSpan) }
    }
    $pad = ($hi - $lo) * 0.15
    $lo = $lo - $pad
    $hi = $hi + $pad
    if (($hi - $lo) -lt $MinSpan) {
        $mid = ($hi + $lo) / 2.0
        $lo = $mid - $MinSpan / 2.0
        $hi = $mid + $MinSpan / 2.0
    }
    if ($lo -lt $Floor) {
        $hi = $hi + ($Floor - $lo)
        $lo = $Floor
    }
    if ($hi -gt $Ceiling) {
        $lo = [Math]::Max($Floor, $lo - ($hi - $Ceiling))
        $hi = $Ceiling
    }
    return [pscustomobject]@{ Min = $lo; Max = $hi }
}

function Get-GpuUlTpcTagInfo {
    param([string]$Tag = '')
    $t = if ($Tag) { $Tag.Trim().ToUpperInvariant() } else { '' }
    switch ($t) {
        'ON'    { return [pscustomobject]@{ Tag = 'ON';  DescKey = 'TagDescOn';      Level = 'ok' } }
        'OFF'   { return [pscustomobject]@{ Tag = 'OFF'; DescKey = 'TagDescOff';     Level = 'warn' } }
        'REC'   { return [pscustomobject]@{ Tag = 'REC'; DescKey = 'TagDescRec';     Level = 'accent' } }
        'DEF'   { return [pscustomobject]@{ Tag = 'DEF'; DescKey = 'TagDescDef';     Level = 'err' } }
        default { return [pscustomobject]@{ Tag = $(if ($t) { $t } else { '??' }); DescKey = 'TagDescUnknown'; Level = 'idle' } }
    }
}

function Format-GpuUlTpcLabel {
    param([int]$Gpc, [int]$Tpc, [string]$Tag = '')
    if ($Tag) { return ('GPC{0}.TPC{1} [{2}]' -f $Gpc, $Tpc, $Tag) }
    return ('GPC{0}.TPC{1}' -f $Gpc, $Tpc)
}

function Find-GpuUlTopoCell {
    param(
        [object[]]$Cells = @(),
        [int]$X,
        [int]$Y
    )
    foreach ($c in @($Cells)) {
        if ($null -eq $c) { continue }
        if ($X -ge $c.X -and $X -lt ($c.X + $c.W) -and $Y -ge $c.Y -and $Y -lt ($c.Y + $c.H)) {
            return $c
        }
    }
    return $null
}

function Get-GpuUlSplitDistance {
    # Pure clamp used by the resizable log splitter: returns the SplitterDistance that gives the
    # bottom (log) panel the requested height while honoring both panel minimums.
    param(
        [int]$TotalHeight,
        [int]$SplitterWidth,
        [int]$BottomHeight,
        [int]$Panel1Min,
        [int]$Panel2Min
    )
    $maxDist = $TotalHeight - $SplitterWidth - $Panel2Min
    $dist = $TotalHeight - $SplitterWidth - [Math]::Max($BottomHeight, $Panel2Min)
    if ($dist -gt $maxDist) { $dist = $maxDist }
    if ($dist -lt $Panel1Min) { $dist = $Panel1Min }
    if ($dist -gt $maxDist) { $dist = [Math]::Max(0, $maxDist) }
    return [int]$dist
}

function Read-GpuUlLogTail {
    param(
        [Parameter(Mandatory = $true)]
        [string]$Path,
        [long]$Offset = 0,
        [switch]$Final
    )
    $result = [pscustomobject]@{ Lines = @(); Offset = $Offset }
    if (-not (Test-Path -LiteralPath $Path -PathType Leaf)) { return $result }
    $fs = $null
    $buf = $null
    try {
        $share = [IO.FileShare]::ReadWrite -bor [IO.FileShare]::Delete
        $fs = New-Object IO.FileStream($Path, [IO.FileMode]::Open, [IO.FileAccess]::Read, $share)
        if ($fs.Length -le $Offset) { return $result }
        [void]$fs.Seek($Offset, [IO.SeekOrigin]::Begin)
        $len = [int]($fs.Length - $Offset)
        $buf = New-Object byte[] $len
        $read = 0
        while ($read -lt $len) {
            $n = $fs.Read($buf, $read, $len - $read)
            if ($n -le 0) { break }
            $read += $n
        }
        $len = $read
    } catch {
        return $result
    } finally {
        if ($null -ne $fs) { $fs.Dispose() }
    }
    if ($len -le 0) { return $result }

    $cut = $len
    if (-not $Final) {
        $cut = 0
        for ($i = $len - 1; $i -ge 0; $i--) {
            if ($buf[$i] -eq 10) { $cut = $i + 1; break }
        }
    }
    if ($cut -le 0) { return $result }

    $text = [Text.Encoding]::UTF8.GetString($buf, 0, $cut)
    $lines = @($text -split "\r?\n")
    if ($lines.Count -gt 0 -and $lines[$lines.Count - 1] -eq '') {
        if ($lines.Count -eq 1) { $lines = @() } else { $lines = $lines[0..($lines.Count - 2)] }
    }
    $result.Lines = $lines
    $result.Offset = $Offset + $cut
    return $result
}

function Initialize-GpuUlGuiNative {
    if ('GpuUl.SmiPoller' -as [type]) {
        return
    }

    $csharp = @'
using System;
using System.Diagnostics;
using System.IO;
using System.Runtime.InteropServices;
using System.Threading;
using System.Threading.Tasks;

namespace GpuUl
{
    public sealed class SmiPoller : IDisposable
    {
        private readonly object _lock = new object();
        private Thread _thread;
        private volatile bool _stop;
        private volatile bool _paused;
        private volatile bool _markerPaused;
        private string _latest = "";
        private string _error = "";
        private long _sequence;
        private DateTime _stampUtc = DateTime.MinValue;

        public string FileName { get; private set; }
        public string Arguments { get; private set; }
        public int IntervalMs { get; private set; }
        public string PauseMarkerPath { get; private set; }

        public SmiPoller(string fileName, string arguments, int intervalMs, string pauseMarkerPath)
        {
            FileName = fileName;
            Arguments = arguments;
            IntervalMs = Math.Max(250, intervalMs);
            PauseMarkerPath = pauseMarkerPath ?? "";
        }

        public bool Paused { get { return _paused; } set { _paused = value; } }
        public bool MarkerPaused { get { return _markerPaused; } }
        public long Sequence { get { lock (_lock) { return _sequence; } } }
        public string LatestOutput { get { lock (_lock) { return _latest; } } }
        public string LastError { get { lock (_lock) { return _error; } } }
        public DateTime LastUpdateUtc { get { lock (_lock) { return _stampUtc; } } }

        public void Start()
        {
            if (_thread != null) return;
            _stop = false;
            _thread = new Thread(Loop);
            _thread.IsBackground = true;
            _thread.Name = "GpuUl.SmiPoller";
            _thread.Start();
        }

        public void Stop()
        {
            _stop = true;
        }

        private void Loop()
        {
            while (!_stop)
            {
                bool marker = false;
                try { marker = PauseMarkerPath.Length > 0 && File.Exists(PauseMarkerPath); } catch { }
                _markerPaused = marker;
                if (!_paused && !marker)
                {
                    RunOnce();
                }
                int slept = 0;
                while (!_stop && slept < IntervalMs)
                {
                    Thread.Sleep(100);
                    slept += 100;
                }
            }
        }

        private void RunOnce()
        {
            try
            {
                ProcessStartInfo psi = new ProcessStartInfo();
                psi.FileName = FileName;
                psi.Arguments = Arguments;
                psi.UseShellExecute = false;
                psi.CreateNoWindow = true;
                psi.RedirectStandardOutput = true;
                psi.RedirectStandardError = true;
                using (Process p = Process.Start(psi))
                {
                    Task<string> tOut = p.StandardOutput.ReadToEndAsync();
                    Task<string> tErr = p.StandardError.ReadToEndAsync();
                    if (!p.WaitForExit(8000))
                    {
                        try { p.Kill(); } catch { }
                        lock (_lock) { _error = "timeout (8s)"; _sequence++; _stampUtc = DateTime.UtcNow; }
                        return;
                    }
                    tOut.Wait(2000);
                    tErr.Wait(2000);
                    string o = tOut.IsCompleted ? tOut.Result : "";
                    string e = tErr.IsCompleted ? tErr.Result : "";
                    lock (_lock)
                    {
                        if (p.ExitCode == 0 && o.Trim().Length > 0)
                        {
                            _latest = o;
                            _error = "";
                        }
                        else
                        {
                            string first = (e + " " + o).Trim();
                            int nl = first.IndexOf('\n');
                            if (nl > 0) first = first.Substring(0, nl).Trim();
                            _error = "exit " + p.ExitCode + (first.Length > 0 ? ": " + first : "");
                        }
                        _stampUtc = DateTime.UtcNow;
                        _sequence++;
                    }
                }
            }
            catch (Exception ex)
            {
                lock (_lock) { _error = ex.Message; _stampUtc = DateTime.UtcNow; _sequence++; }
            }
        }

        public void Dispose()
        {
            Stop();
        }
    }

    public static class NativeTheme
    {
        [DllImport("dwmapi.dll", PreserveSig = true)]
        private static extern int DwmSetWindowAttribute(IntPtr hwnd, int attr, ref int attrValue, int attrSize);

        public static bool SetDarkTitleBar(IntPtr hwnd, bool dark)
        {
            try
            {
                int v = dark ? 1 : 0;
                int hr = DwmSetWindowAttribute(hwnd, 20, ref v, 4);
                if (hr != 0) hr = DwmSetWindowAttribute(hwnd, 19, ref v, 4);
                return hr == 0;
            }
            catch
            {
                return false;
            }
        }
    }
}
'@

    Add-Type -TypeDefinition $csharp -Language CSharp -IgnoreWarnings -WarningAction SilentlyContinue
}

function New-GpuUlSmiPoller {
    param(
        [string]$FileName = '',
        [string]$Arguments = '',
        [int]$IntervalMs = 2000,
        [string]$PauseMarkerPath = ''
    )
    Initialize-GpuUlGuiNative
    if (-not $FileName) { $FileName = Resolve-NvidiaSmiPath }
    if (-not $FileName) { return $null }
    if (-not $Arguments) { $Arguments = Get-GpuUlSmiQueryArguments }
    return (New-Object GpuUl.SmiPoller($FileName, $Arguments, $IntervalMs, $PauseMarkerPath))
}
