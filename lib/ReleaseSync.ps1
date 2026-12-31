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
        'User-Agent' = 'GPU-UL/0.2.3 (PowerShell)'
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
    # Atomic download to unique .part temp file so interrupted runs never leave a partial target file
    $partPath = "$Destination.part.$PID.$([guid]::NewGuid().ToString('N').Substring(0, 8))"
    try {
        $curl = Get-Command curl.exe -ErrorAction SilentlyContinue
        if ($curl) {
            & $curl.Source -fLsS --retry 3 --connect-timeout 20 -o $partPath $Url
            if ($LASTEXITCODE -ne 0) {
                throw "curl.exe failed downloading $Url (exit $LASTEXITCODE)"
            }
        } else {
            [Net.ServicePointManager]::SecurityProtocol = [Net.SecurityProtocolType]::Tls12
            Invoke-WebRequest -Uri $Url -OutFile $partPath -UseBasicParsing -TimeoutSec 120
        }
        if (-not (Test-Path -LiteralPath $partPath -PathType Leaf)) {
            throw "Download completed without creating temp file: $partPath"
        }
        Move-Item -LiteralPath $partPath -Destination $Destination -Force
    } finally {
        if (Test-Path -LiteralPath $partPath -PathType Leaf) {
            Remove-Item -LiteralPath $partPath -Force -ErrorAction SilentlyContinue
        }
    }
}

function Invoke-VerifiedCachedDownload {
    param(
        [Parameter(Mandatory = $true)]
        [string]$Url,
        [Parameter(Mandatory = $true)]
        [string]$Destination,
        [Parameter(Mandatory = $true)]
        [string]$ExpectedSha256,
        [Parameter(Mandatory = $true)]
        [string]$DisplayName,
        [switch]$ForceDownload
    )

    if (-not $ForceDownload -and (Test-Path -LiteralPath $Destination -PathType Leaf)) {
        $existingSha = ''
        try {
            $existingSha = Get-FileSha256Lower -Path $Destination
        } catch {
            throw
        }
        if ($existingSha -eq $ExpectedSha256.Trim().ToLowerInvariant()) {
            Write-Host "[sync] OK cached SHA-256 $DisplayName = $existingSha"
            return $existingSha
        }
        Write-Warning "[sync] Cached $DisplayName SHA-256 mismatch (partial/corrupt file); re-downloading ..."
        Remove-Item -LiteralPath $Destination -Force -ErrorAction SilentlyContinue
    }

    Write-Host "[sync] Downloading $DisplayName ..."
    Invoke-CurlDownload -Url $Url -Destination $Destination
    $verifiedSha = Assert-FileSha256 -Path $Destination -ExpectedSha256 $ExpectedSha256
    Write-Host "[sync] OK SHA-256 $DisplayName = $verifiedSha"
    return $verifiedSha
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

    # 2. Download & verify bundle zip (atomic .part download + auto-recover corrupt cache)
    $zipPath = Join-Path $WorkRoot $zipAsset.name
    if (-not $expectedMap.ContainsKey($zipAsset.name)) {
        throw "SHA256SUMS file $($sumsAsset.name) has no entry for $($zipAsset.name)."
    }
    $zipSha = Invoke-VerifiedCachedDownload -Url $zipAsset.browser_download_url -Destination $zipPath -ExpectedSha256 $expectedMap[$zipAsset.name] -DisplayName $zipAsset.name -ForceDownload:$ForceDownload

    # 3. Download & verify ssdiag (if included in release)
    $ssdiagPath = ''
    $ssdiagSha = ''
    if ($ssdiagAsset) {
        $ssdiagPath = Join-Path $relDir $ssdiagAsset.name
        if (-not $expectedMap.ContainsKey($ssdiagAsset.name)) {
            throw "SHA256SUMS file $($sumsAsset.name) has no entry for $($ssdiagAsset.name)."
        }
        $ssdiagSha = Invoke-VerifiedCachedDownload -Url $ssdiagAsset.browser_download_url -Destination $ssdiagPath -ExpectedSha256 $expectedMap[$ssdiagAsset.name] -DisplayName $ssdiagAsset.name -ForceDownload:$ForceDownload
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
