#requires -Version 5.1
# ReleaseSync.ps1 - Fetch and dual-layer SHA-256 verify upstream nv-uefi-unlocker releases,
# with automatic Windows System Proxy (WinINET) inheritance, live progress, and stall timeout.

function Get-SafeProxyDisplay {
    param([string]$ProxyUrl)
    if (-not $ProxyUrl) { return '' }
    try {
        $u = [Uri]$ProxyUrl
        if ($u.UserInfo) {
            return ("{0}://***@{1}:{2}" -f $u.Scheme, $u.Host, $u.Port)
        }
        return $u.AbsoluteUri.TrimEnd('/')
    } catch {
        return '(configured)'
    }
}

function Resolve-EffectiveProxyUri {
    param(
        [string]$ProbeUrl = 'https://github.com/physicsdolphin/nv-uefi-unlocker/releases',
        [string]$ExplicitProxy = ''
    )

    if ($ExplicitProxy -and $ExplicitProxy.Trim()) {
        return $ExplicitProxy.Trim()
    }
    foreach ($envName in @('HTTPS_PROXY', 'https_proxy', 'HTTP_PROXY', 'http_proxy', 'ALL_PROXY', 'all_proxy')) {
        $val = [Environment]::GetEnvironmentVariable($envName)
        if ($val -and $val.Trim()) {
            return $val.Trim()
        }
    }
    try {
        $targetUri = [Uri]$ProbeUrl
        $sysProxy = [System.Net.WebRequest]::GetSystemWebProxy()
        if ($null -ne $sysProxy -and (-not $sysProxy.IsBypassed($targetUri))) {
            $pUri = $sysProxy.GetProxy($targetUri)
            if ($null -ne $pUri -and $pUri.AbsoluteUri -ne $targetUri.AbsoluteUri) {
                return $pUri.AbsoluteUri.TrimEnd('/')
            }
        }
    } catch {}
    return ''
}

function Sync-WindowsSystemProxyEnv {
    param([string]$ExplicitProxy = '')
    $resolved = Resolve-EffectiveProxyUri -ExplicitProxy $ExplicitProxy
    if (-not $resolved) {
        return ''
    }
    if (-not $env:HTTPS_PROXY -and -not $env:https_proxy) {
        $env:HTTPS_PROXY = $resolved
    }
    if (-not $env:HTTP_PROXY -and -not $env:http_proxy) {
        $env:HTTP_PROXY = $resolved
    }
    Write-Host ("[net] Effective proxy: {0}" -f (Get-SafeProxyDisplay -ProxyUrl $resolved))
    return $resolved
}

function Initialize-GpuUlHttpDownloader {
    if ('GpuUl.HttpDownloader' -as [type]) {
        return
    }

    $csharp = @'
using System;
using System.Diagnostics;
using System.IO;
using System.Net;

namespace GpuUl
{
    public static class HttpDownloader
    {
        public static long DownloadFile(string url, string destinationPath, string proxyUrl, string userAgent, int connectTimeoutMs, int readTimeoutMs, string displayLabel)
        {
            ServicePointManager.SecurityProtocol = (SecurityProtocolType)3072 | SecurityProtocolType.Tls12;

            HttpWebRequest req = (HttpWebRequest)WebRequest.Create(url);
            req.Method = "GET";
            req.UserAgent = string.IsNullOrEmpty(userAgent) ? "GPU-UL/0.2.8 (PowerShell)" : userAgent;
            req.AllowAutoRedirect = true;
            req.MaximumAutomaticRedirections = 10;
            req.Timeout = connectTimeoutMs;
            req.ReadWriteTimeout = readTimeoutMs;

            Uri parsedUri = new Uri(url);
            if (parsedUri.IsLoopback)
            {
                req.Proxy = null;
            }
            else if (!string.IsNullOrEmpty(proxyUrl))
            {
                req.Proxy = new WebProxy(proxyUrl);
            }
            else
            {
                req.Proxy = WebRequest.GetSystemWebProxy();
                if (req.Proxy != null)
                {
                    req.Proxy.Credentials = CredentialCache.DefaultCredentials;
                }
            }

            using (HttpWebResponse resp = (HttpWebResponse)req.GetResponse())
            {
                int code = (int)resp.StatusCode;
                if (code < 200 || code >= 300)
                {
                    throw new WebException("HTTP status " + code + " for " + url);
                }

                long totalBytes = resp.ContentLength;
                long received = 0;
                byte[] buf = new byte[65536];
                Stopwatch sw = Stopwatch.StartNew();
                long lastLogMs = 0;

                using (Stream src = resp.GetResponseStream())
                using (FileStream dst = new FileStream(destinationPath, FileMode.Create, FileAccess.Write, FileShare.None))
                {
                    if (src.CanTimeout)
                    {
                        src.ReadTimeout = readTimeoutMs;
                    }
                    int n;
                    while ((n = src.Read(buf, 0, buf.Length)) > 0)
                    {
                        dst.Write(buf, 0, n);
                        received += n;
                        long elapsed = sw.ElapsedMilliseconds;
                        if (elapsed - lastLogMs >= 1000)
                        {
                            lastLogMs = elapsed;
                            double sec = Math.Max(elapsed / 1000.0, 0.001);
                            double mbDone = received / 1048576.0;
                            double mbps = mbDone / sec;
                            if (totalBytes > 0)
                            {
                                double mbTot = totalBytes / 1048576.0;
                                int pct = (int)Math.Min(100, (received * 100L) / totalBytes);
                                Console.WriteLine(string.Format("[sync]   {0}: {1:F2} / {2:F2} MB ({3}%, {4:F2} MB/s)", displayLabel, mbDone, mbTot, pct, mbps));
                            }
                            else
                            {
                                Console.WriteLine(string.Format("[sync]   {0}: {1:F2} MB ({2:F2} MB/s)", displayLabel, mbDone, mbps));
                            }
                        }
                    }
                    dst.Flush();
                }

                if (totalBytes > 0 && received != totalBytes)
                {
                    throw new IOException(string.Format("Truncated download for {0}: expected {1} bytes, got {2}", displayLabel, totalBytes, received));
                }
                return received;
            }
        }
    }
}
'@

    Add-Type -TypeDefinition $csharp -Language CSharp -IgnoreWarnings -WarningAction SilentlyContinue
}

function Get-UpstreamReleaseMetadata {
    param(
        [string]$Repo = 'physicsdolphin/nv-uefi-unlocker',
        [string]$Tag = '',
        [ValidateSet('prerelease', 'stable')]
        [string]$Channel = 'prerelease'
    )

    [Net.ServicePointManager]::SecurityProtocol = [Net.SecurityProtocolType]::Tls12
    $headers = @{
        'User-Agent' = 'GPU-UL/0.2.8 (PowerShell)'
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
    $bestRel = $null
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
        if (-not $hasZip) { continue }
        if ($null -eq $bestRel -or (Compare-GpuUlVersionTag -A ([string]$rel.tag_name) -B ([string]$bestRel.tag_name)) -gt 0) {
            $bestRel = $rel
        }
    }
    if ($null -ne $bestRel) {
        return $bestRel
    }
    throw "No release containing nv-uefi-unlocker-v*.zip found in $Repo."
}

function Invoke-CurlDownload {
    param(
        [Parameter(Mandatory = $true)]
        [string]$Url,
        [Parameter(Mandatory = $true)]
        [string]$Destination,
        [string]$ProxyUrl = '',
        [int]$MaxAttempts = 3
    )

    $parent = Split-Path -Parent $Destination
    if ($parent -and -not (Test-Path -LiteralPath $parent)) {
        New-Item -ItemType Directory -Force -Path $parent | Out-Null
    }

    $label = Split-Path -Leaf $Destination
    $effProxy = Resolve-EffectiveProxyUri -ProbeUrl $Url -ExplicitProxy $ProxyUrl
    $isSocks = ($effProxy -match '^socks')
    $partPath = "$Destination.part.$PID.$([guid]::NewGuid().ToString('N').Substring(0, 8))"
    $lastErr = $null

    try {
        for ($attempt = 1; $attempt -le $MaxAttempts; $attempt++) {
            if (Test-Path -LiteralPath $partPath -PathType Leaf) {
                Remove-Item -LiteralPath $partPath -Force -ErrorAction SilentlyContinue
            }

            try {
                if (-not $isSocks) {
                    Initialize-GpuUlHttpDownloader
                    $bytes = [GpuUl.HttpDownloader]::DownloadFile($Url, $partPath, $effProxy, 'GPU-UL/0.2.8 (PowerShell)', 20000, 25000, $label)
                    if ($bytes -le 0 -and (-not (Test-Path -LiteralPath $partPath -PathType Leaf))) {
                        throw "Empty download result for $label"
                    }
                    Move-Item -LiteralPath $partPath -Destination $Destination -Force
                    return
                }
            } catch {
                $lastErr = $_
                Write-Warning ("[sync] Attempt {0}/{1} (.NET HTTP) failed for {2}: {3}" -f $attempt, $MaxAttempts, $label, $_.Exception.Message)
            }

            # Fallback to curl.exe with explicit proxy + strict stall timeout (--speed-time 25)
            $curl = Get-Command curl.exe -ErrorAction SilentlyContinue
            if ($curl) {
                try {
                    $cArgs = @('-fLsS', '--connect-timeout', '20', '--speed-time', '25', '--speed-limit', '1024', '--max-time', '240')
                    if ($effProxy) {
                        $cArgs += @('--proxy', $effProxy)
                    }
                    $cArgs += @('-o', $partPath, $Url)
                    & $curl.Source @cArgs
                    if ($LASTEXITCODE -eq 0 -and (Test-Path -LiteralPath $partPath -PathType Leaf)) {
                        Move-Item -LiteralPath $partPath -Destination $Destination -Force
                        return
                    }
                    $lastErr = [System.Exception]::new("curl.exe exited with code $LASTEXITCODE")
                    Write-Warning ("[sync] Attempt {0}/{1} (curl) failed for {2} (exit {3})" -f $attempt, $MaxAttempts, $label, $LASTEXITCODE)
                } catch {
                    $lastErr = $_
                }
            }

            if ($attempt -lt $MaxAttempts) {
                Start-Sleep -Seconds (2 * $attempt)
            }
        }

        $msg = if ($lastErr) { $lastErr.Exception.Message } else { 'unknown download error' }
        throw ("Failed to download '$label' after $MaxAttempts attempts: $msg (check network/proxy connectivity to github.com and release-assets.githubusercontent.com).")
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
        $existingSha = Get-FileSha256Lower -Path $Destination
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
    [void](Sync-WindowsSystemProxyEnv)

    $rel = Get-UpstreamReleaseMetadata -Repo $Repo -Tag $Tag -Channel $Channel
    $resolvedTag = [string]$rel.tag_name
    Write-Host "[sync] Selected upstream release: $resolvedTag ($($rel.published_at))"

    $relDir = Join-Path $WorkRoot $resolvedTag
    New-Item -ItemType Directory -Force -Path $relDir | Out-Null

    $zipAsset = $null
    $ssdiagAsset = $null
    $sumsAsset = $null
    $ga102Aon42Asset = $null

    foreach ($a in $rel.assets) {
        if ($a.name -match '^nv-uefi-unlocker-v.*\.zip$') { $zipAsset = $a }
        elseif ($a.name -match '^ssdiag-x86_64-windows-.*\.exe$') {
            if (-not $ssdiagAsset -or (Compare-GpuUlVersionTag -A ([string]$a.name) -B ([string]$ssdiagAsset.name)) -gt 0) {
                $ssdiagAsset = $a
            }
        }
        elseif ($a.name -match '^SHA256SUMS\.' -and $a.name -notmatch '\.(asc|sig)$') { $sumsAsset = $a }
        elseif ($a.name -match '^v67-ga102-aon42\.bin$') { $ga102Aon42Asset = $a }
    }

    if (-not $zipAsset) { throw "Release $resolvedTag does not contain an nv-uefi-unlocker-v*.zip bundle." }
    if (-not $sumsAsset) { throw "Release $resolvedTag does not contain a SHA256SUMS.* file." }

    # 1. Always re-download SHA256SUMS (<1 KB) to avoid stale manifests on in-place release amendments
    $sumsPath = Join-Path $relDir $sumsAsset.name
    Write-Host "[sync] Downloading $($sumsAsset.name) ..."
    Invoke-CurlDownload -Url $sumsAsset.browser_download_url -Destination $sumsPath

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

    # 3b. Optionally download & verify v67-ga102-aon42.bin (if included and listed in SHA256SUMS)
    $ga102Aon42Path = ''
    $ga102Aon42Sha = ''
    if ($ga102Aon42Asset -and $expectedMap.ContainsKey($ga102Aon42Asset.name)) {
        $ga102Aon42Path = Join-Path $relDir $ga102Aon42Asset.name
        $ga102Aon42Sha = Invoke-VerifiedCachedDownload -Url $ga102Aon42Asset.browser_download_url -Destination $ga102Aon42Path -ExpectedSha256 $expectedMap[$ga102Aon42Asset.name] -DisplayName $ga102Aon42Asset.name -ForceDownload:$ForceDownload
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
        tag              = $resolvedTag
        publishedAt      = [string]$rel.published_at
        releaseDir       = $relDir
        zipFile          = $zipPath
        zipSha256        = $zipSha
        ssdiagFile       = $ssdiagPath
        ssdiagSha256     = $ssdiagSha
        ga102Aon42File   = $ga102Aon42Path
        ga102Aon42Sha256 = $ga102Aon42Sha
        syncedAt         = (Get-Date).ToString('o')
    } | ConvertTo-Json -Depth 4
    Write-Utf8NoBom -Path (Join-Path $WorkRoot 'active-release.json') -Content ($state + "`n")

    return [pscustomobject]@{
        Tag            = $resolvedTag
        ReleaseDir     = $relDir
        ZipPath        = $zipPath
        SsdiagPath     = $ssdiagPath
        Ga102Aon42Path = $ga102Aon42Path
    }
}
