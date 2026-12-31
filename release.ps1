#requires -Version 5.1
<#
.SYNOPSIS
  Build a clean, pure-LF source archive and verify tests/hygiene for GPU-UL.
.EXAMPLE
  .\release.ps1 -Version 0.1.0
#>
param(
    [Parameter(Mandatory = $true)]
    [string]$Version,
    [string]$OutDir = '',
    [string]$Suffix = ''
)

$ErrorActionPreference = 'Stop'

if ($Version -notmatch '^[0-9]+\.[0-9]+\.[0-9]+(?:-[0-9A-Za-z.-]+)?$') {
    throw "Invalid SemVer version: $Version"
}

$RepoRoot = Split-Path -Parent $MyInvocation.MyCommand.Path
if (-not $OutDir) {
    $OutDir = Join-Path $RepoRoot 'dist'
}
New-Item -ItemType Directory -Force -Path $OutDir | Out-Null

$psExe = (Get-Process -Id $PID).Path

# 1. Run full test and hygiene gate
Write-Host "[release] Running tests\Run-Tests.ps1 ..."
& $psExe -NoProfile -ExecutionPolicy Bypass -File (Join-Path $RepoRoot 'tests\Run-Tests.ps1')
if ($LASTEXITCODE -ne 0) {
    throw "Test suite failed (exit $LASTEXITCODE); aborting release."
}

# 2. Compute Asia/Tokyo (JST) date stamp
$tz = [TimeZoneInfo]::FindSystemTimeZoneById('Tokyo Standard Time')
$jstDate = [TimeZoneInfo]::ConvertTimeFromUtc([DateTime]::UtcNow, $tz).ToString('yyyyMMdd')
$archiveName = "GPU-UL-$Version-$jstDate$Suffix-src.tar.gz"
$archivePath = Join-Path $OutDir $archiveName

# 3. Stage clean pure-LF copy of tracked source files
$stageBase = Join-Path ([IO.Path]::GetTempPath()) ("gpu-ul-stage-" + [guid]::NewGuid().ToString('N'))
$stageRoot = Join-Path $stageBase "GPU-UL-$Version"
New-Item -ItemType Directory -Force -Path $stageRoot | Out-Null

$allowDirs = @('.github', 'docs', 'lib', 'tests')
$allowRootFiles = @('.gitattributes', '.gitignore', 'CHANGELOG.md', 'GPU-UL.cmd', 'LICENSE', 'README.md', 'README.zh-CN.md', 'config.example.json', 'gpu-ul-gui.ps1', 'gpu-ul.ps1', 'release.ps1')

try {
    foreach ($rf in $allowRootFiles) {
        $src = Join-Path $RepoRoot $rf
        if (-not (Test-Path -LiteralPath $src -PathType Leaf)) {
            throw "Required root file missing: $src"
        }
        Copy-Item -LiteralPath $src -Destination (Join-Path $stageRoot $rf) -Force
    }
    foreach ($d in $allowDirs) {
        $srcDir = Join-Path $RepoRoot $d
        if (-not (Test-Path -LiteralPath $srcDir -PathType Container)) {
            throw "Required directory missing: $srcDir"
        }
        Copy-Item -LiteralPath $srcDir -Destination (Join-Path $stageRoot $d) -Recurse -Force
    }

    # Verify every staged file is pure LF and zero forbidden files exist
    & $psExe -NoProfile -ExecutionPolicy Bypass -File (Join-Path $RepoRoot 'tests\check-repo-hygiene.ps1') -Root $stageRoot
    if ($LASTEXITCODE -ne 0) {
        throw "Staged release hygiene check failed!"
    }

    if (Test-Path -LiteralPath $archivePath) {
        Remove-Item -LiteralPath $archivePath -Force
    }
    & tar.exe -czf $archivePath -C $stageBase "GPU-UL-$Version"
    if ($LASTEXITCODE -ne 0) {
        throw "tar.exe failed with exit code $LASTEXITCODE"
    }

    $sha = (Get-FileHash -LiteralPath $archivePath -Algorithm SHA256).Hash.ToLowerInvariant()
    $size = (Get-Item -LiteralPath $archivePath).Length
    $shaFile = "$archivePath.sha256"
    $utf8NoBom = New-Object System.Text.UTF8Encoding($false)
    [IO.File]::WriteAllText($shaFile, "$sha  $archiveName`n", $utf8NoBom)

    Write-Host ""
    Write-Host "[release] Built: $archivePath"
    Write-Host "[release] Size : $size bytes"
    Write-Host "[release] SHA256: $sha"
} finally {
    if (Test-Path -LiteralPath $stageBase) {
        Remove-Item -LiteralPath $stageBase -Recurse -Force -ErrorAction SilentlyContinue
    }
}
