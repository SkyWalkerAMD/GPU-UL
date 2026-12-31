#requires -Version 5.1
# ReleaseSync.ps1 - Fetch and dual-layer SHA-256 verify upstream nv-uefi-unlocker releases.

function Get-UpstreamReleaseMetadata {
    param(
        [string]$Repo = 'physicsdolphin/nv-uefi-unlocker',
        [string]$Tag = '',
        [ValidateSet('prerelease', 'stable')]
        [string]$Channel = 'prerelease'
    )

    [Net.ServicePointManager]::SecurityProtocol = [Net.SecurityProtocolType]::Tls12
    $headers = @{
        'User-Agent' = 'GPU-UL/0.2.2 (PowerShell)'
        'Accept'     = 'application/vnd.github+json'
    }

    if ($Tag) {
        $url = "https://api.github.com/repos/$Repo/releases/tags/$Tag"
        return Invoke-RestMethod -Uri $url -Headers $headers -TimeoutSec 30
    }

    if ($Channel -eq 'stable') {
        $url = "https://api.github.com/repos/$Repo/releases/latest"
        return Invoke-RestMethod -Uri $url -Headers $headers -TimeoutSec 30
    }

    $url = "https://api.github.com/repos/$Repo/releases?per_page=15"
    $list = Invoke-RestMethod -Uri $url -Headers $headers -TimeoutSec 30
    foreach ($rel in $list) {
        if ($rel.draft) { continue }
        # Skip single-purpose diagnostic prereleases that do not ship a full zip bundle
        $hasZip = $false
        foreach ($a in $rel.assets) {
            if ($a.name -match '^nv-uefi-unlocker-v.*\.zip$') {
                $hasZip = $true
                break
            }
        }
        if ($hasZip) {
            return $rel
        }
    }
    throw "No release containing nv-uefi-unlocker-v*.zip found in $Repo."
}

function Invoke-CurlDownload {
    param(
        [Parameter(Mandatory = $true)]
        [string]$Url,
        [Parameter(Mandatory = $true)]
        [string]$Destination
    )
    $parent = Split-Path -Parent $Destination
    if ($parent -and -not (Test-Path -LiteralPath $parent)) {
        New-Item -ItemType Directory -Force -Path $parent | Out-Null
    }
    $curl = Get-Command curl.exe -ErrorAction SilentlyContinue
    if ($curl) {
        & $curl.Source -fL --retry 3 --connect-timeout 20 -o $Destination $Url
        if ($LASTEXITCODE -ne 0) {
            throw "curl.exe failed downloading $Url (exit $LASTEXITCODE)"
        }
    } else {
        [Net.ServicePointManager]::SecurityProtocol = [Net.SecurityProtocolType]::Tls12
        Invoke-WebRequest -Uri $Url -OutFile $Destination -UseBasicParsing -TimeoutSec 120
    }
}

function Sync-UpstreamRelease {
    param(
        [Parameter(Mandatory = $true)]
        [string]$WorkRoot,
        [string]$Repo = 'physicsdolphin/nv-uefi-unlocker',
        [string]$Tag = '',
        [ValidateSet('prerelease', 'stable')]
        [string]$Channel = 'prerelease',
        [switch]$ForceDownload
    )

    New-Item -ItemType Directory -Force -Path $WorkRoot | Out-Null
    $rel = Get-UpstreamReleaseMetadata -Repo $Repo -Tag $Tag -Channel $Channel
    $resolvedTag = [string]$rel.tag_name
    Write-Host "[sync] Selected upstream release: $resolvedTag ($($rel.published_at))"

    $relDir = Join-Path $WorkRoot $resolvedTag
    New-Item -ItemType Directory -Force -Path $relDir | Out-Null

    $zipAsset = $null
    $ssdiagAsset = $null
    $sumsAsset = $null

    foreach ($a in $rel.assets) {
        if ($a.name -match '^nv-uefi-unlocker-v.*\.zip$') { $zipAsset = $a }
        elseif ($a.name -match '^ssdiag-x86_64-windows-.*\.exe$') {
            if (-not $ssdiagAsset -or $a.name -gt $ssdiagAsset.name) { $ssdiagAsset = $a }
        }
        elseif ($a.name -match '^SHA256SUMS\.') { $sumsAsset = $a }
    }

    if (-not $zipAsset) { throw "Release $resolvedTag does not contain an nv-uefi-unlocker-v*.zip bundle." }
    if (-not $sumsAsset) { throw "Release $resolvedTag does not contain a SHA256SUMS.* file." }

    # 1. Download SHA256SUMS first and parse expected digests
    $sumsPath = Join-Path $relDir $sumsAsset.name
    if ($ForceDownload -or -not (Test-Path -LiteralPath $sumsPath)) {
        Write-Host "[sync] Downloading $($sumsAsset.name) ..."
        Invoke-CurlDownload -Url $sumsAsset.browser_download_url -Destination $sumsPath
    }

    $expectedMap = @{}
    foreach ($line in (Get-Content -LiteralPath $sumsPath)) {
        if ($line -match '^([0-9a-fA-F]{64})\s+\*?(.+)$') {
            $expectedMap[$matches[2].Trim()] = $matches[1].ToLowerInvariant()
        }
    }

    # 2. Download & verify bundle zip
    $zipPath = Join-Path $WorkRoot $zipAsset.name
    if ($ForceDownload -or -not (Test-Path -LiteralPath $zipPath)) {
        Write-Host "[sync] Downloading $($zipAsset.name) ..."
        Invoke-CurlDownload -Url $zipAsset.browser_download_url -Destination $zipPath
    }
    if (-not $expectedMap.ContainsKey($zipAsset.name)) {
        throw "SHA256SUMS file $($sumsAsset.name) has no entry for $($zipAsset.name)."
    }
    $zipSha = Assert-FileSha256 -Path $zipPath -ExpectedSha256 $expectedMap[$zipAsset.name]
    Write-Host "[sync] OK SHA-256 $($zipAsset.name) = $zipSha"

    # 3. Download & verify ssdiag (if included in release)
    $ssdiagPath = ''
    $ssdiagSha = ''
    if ($ssdiagAsset) {
        $ssdiagPath = Join-Path $relDir $ssdiagAsset.name
        if ($ForceDownload -or -not (Test-Path -LiteralPath $ssdiagPath)) {
            Write-Host "[sync] Downloading $($ssdiagAsset.name) ..."
            Invoke-CurlDownload -Url $ssdiagAsset.browser_download_url -Destination $ssdiagPath
        }
        if (-not $expectedMap.ContainsKey($ssdiagAsset.name)) {
            throw "SHA256SUMS file $($sumsAsset.name) has no entry for $($ssdiagAsset.name)."
        }
        $ssdiagSha = Assert-FileSha256 -Path $ssdiagPath -ExpectedSha256 $expectedMap[$ssdiagAsset.name]
        Write-Host "[sync] OK SHA-256 $($ssdiagAsset.name) = $ssdiagSha"
    }

    # 4. Extract zip and verify every inner member against inner SHA256SUMS.txt
    Expand-Archive -LiteralPath $zipPath -DestinationPath $relDir -Force
    $innerSums = Join-Path $relDir 'SHA256SUMS.txt'
    if (-not (Test-Path -LiteralPath $innerSums)) {
        throw "Extracted bundle missing inner SHA256SUMS.txt in $relDir"
    }
    $verifiedCount = 0
    foreach ($line in (Get-Content -LiteralPath $innerSums)) {
        if ($line -match '^([0-9a-fA-F]{64})\s+\*?(.+)$') {
            $exp = $matches[1].ToLowerInvariant()
            $relMember = $matches[2].Trim()
            $memberPath = Join-Path $relDir $relMember
            [void](Assert-FileSha256 -Path $memberPath -ExpectedSha256 $exp)
            $verifiedCount++
        }
    }
    Write-Host "[sync] OK verified $verifiedCount inner members from SHA256SUMS.txt"

    # 5. Record active release state
    $state = [ordered]@{
        tag          = $resolvedTag
        publishedAt  = [string]$rel.published_at
        releaseDir   = $relDir
        zipFile      = $zipPath
        zipSha256    = $zipSha
        ssdiagFile   = $ssdiagPath
        ssdiagSha256 = $ssdiagSha
        syncedAt     = (Get-Date).ToString('o')
    } | ConvertTo-Json -Depth 4
    Write-Utf8NoBom -Path (Join-Path $WorkRoot 'active-release.json') -Content ($state + "`n")

    return [pscustomobject]@{
        Tag        = $resolvedTag
        ReleaseDir = $relDir
        ZipPath    = $zipPath
        SsdiagPath = $ssdiagPath
    }
}
