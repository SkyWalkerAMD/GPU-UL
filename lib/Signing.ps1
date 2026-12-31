#requires -Version 5.1
# Signing.ps1 - Secure Boot Route A certificate management, EFI Authenticode signing,
# and pure-PowerShell/.NET independent PE32/PE32+ Authenticode SHA-256 + SignedCms verification.

function Get-OrCreateRouteACert {
    param(
        [Parameter(Mandatory = $true)]
        [string]$CertBackupDir,
        [string]$Subject = '',
        [string]$Thumbprint = '',
        [int]$ValidYears = 10
    )

    New-Item -ItemType Directory -Force -Path $CertBackupDir | Out-Null

    $cert = $null
    if ($Thumbprint) {
        $normThumb = $Thumbprint.Trim().ToUpperInvariant()
        $cert = Get-ChildItem -Path 'Cert:\CurrentUser\My' |
            Where-Object { $_.Thumbprint -eq $normThumb } |
            Select-Object -First 1
        if (-not $cert) {
            throw "Configured certificate thumbprint '$normThumb' not found in Cert:\CurrentUser\My."
        }
        Write-Host "[sign] Reusing enrolled certificate: $($cert.Subject) (Thumbprint=$($cert.Thumbprint))"
    } else {
        if (-not $Subject) {
            $stamp = Get-Date -Format 'yyyyMMdd'
            $Subject = "NVUU-SB-$stamp"
        }
        $cnMatch = if ($Subject -match '^CN=') { $Subject } else { "CN=$Subject" }
        $cert = Get-ChildItem -Path 'Cert:\CurrentUser\My' |
            Where-Object { $_.Subject -eq $cnMatch -and $_.HasPrivateKey } |
            Sort-Object NotAfter -Descending |
            Select-Object -First 1

        if ($cert) {
            Write-Host "[sign] Reusing existing certificate: $($cert.Subject) (Thumbprint=$($cert.Thumbprint))"
        } else {
            Write-Host "[sign] Creating per-machine RSA-3072 CodeSigning certificate: $cnMatch ($ValidYears years)"
            $cert = New-SelfSignedCertificate -Type CodeSigningCert `
                -Subject $cnMatch `
                -KeyAlgorithm RSA `
                -KeyLength 3072 `
                -HashAlgorithm SHA256 `
                -KeyExportPolicy Exportable `
                -CertStoreLocation 'Cert:\CurrentUser\My' `
                -NotAfter (Get-Date).AddYears($ValidYears)
            Write-Host "[sign] Created certificate Thumbprint=$($cert.Thumbprint)"
        }
    }

    $cerPath = Join-Path $CertBackupDir 'NVUU-SB.cer'
    Export-Certificate -Cert $cert -FilePath $cerPath -Type CERT -Force | Out-Null
    $cerSha = Get-FileSha256Lower -Path $cerPath

    return [pscustomobject]@{
        Certificate = $cert
        Subject     = $cert.Subject
        Thumbprint  = $cert.Thumbprint
        CerPath     = $cerPath
        CerSha256   = $cerSha
    }
}

function Get-PeAuthenticodeSha256 {
    param(
        [Parameter(Mandatory = $true)]
        [string]$Path
    )

    $bytes = [IO.File]::ReadAllBytes($Path)
    if ($bytes.Length -lt 0x40) { throw "Not a valid PE file (too short): $Path" }
    if ($bytes[0] -ne 0x4D -or $bytes[1] -ne 0x5A) { throw "Not a valid PE file (missing MZ): $Path" }

    $pe = [BitConverter]::ToUInt32($bytes, 0x3C)
    if (($pe + 24) -gt $bytes.Length) { throw "Not a valid PE file (bad e_lfanew): $Path" }
    if ($bytes[$pe] -ne 0x50 -or $bytes[$pe + 1] -ne 0x45 -or $bytes[$pe + 2] -ne 0 -or $bytes[$pe + 3] -ne 0) {
        throw "Not a valid PE file (missing PE signature): $Path"
    }

    $numSections = [BitConverter]::ToUInt16($bytes, $pe + 6)
    $optSize = [BitConverter]::ToUInt16($bytes, $pe + 20)
    $opt = $pe + 24
    if (($opt + $optSize) -gt $bytes.Length) { throw "PE optional header truncated: $Path" }

    $magic = [BitConverter]::ToUInt16($bytes, $opt)
    if ($magic -eq 0x20B) {
        $certDirOff = $opt + 112 + (4 * 8)
    } elseif ($magic -eq 0x10B) {
        $certDirOff = $opt + 96 + (4 * 8)
    } else {
        throw ("Unsupported PE optional header magic 0x{0:X}: {1}" -f $magic, $Path)
    }

    $checksumOff = $opt + 64
    $sizeOfHeaders = [BitConverter]::ToUInt32($bytes, $opt + 60)
    $certOff = [BitConverter]::ToUInt32($bytes, $certDirOff)
    $certSize = [BitConverter]::ToUInt32($bytes, $certDirOff + 4)

    $sha = [Security.Cryptography.SHA256]::Create()
    try {
        [void]$sha.TransformBlock($bytes, 0, [int]$checksumOff, $null, 0)
        [void]$sha.TransformBlock($bytes, [int]($checksumOff + 4), [int]($certDirOff - ($checksumOff + 4)), $null, 0)
        [void]$sha.TransformBlock($bytes, [int]($certDirOff + 8), [int]($sizeOfHeaders - ($certDirOff + 8)), $null, 0)

        $secOff = $opt + $optSize
        $sections = @()
        for ($i = 0; $i -lt $numSections; $i++) {
            $s = $secOff + ($i * 40)
            $rawSize = [BitConverter]::ToUInt32($bytes, $s + 16)
            $rawPtr = [BitConverter]::ToUInt32($bytes, $s + 20)
            if ($rawSize -gt 0) {
                $sections += [pscustomobject]@{ Ptr = [int]$rawPtr; Size = [int]$rawSize }
            }
        }
        $sections = $sections | Sort-Object Ptr

        $sumOfBytes = [int]$sizeOfHeaders
        foreach ($sec in $sections) {
            [void]$sha.TransformBlock($bytes, $sec.Ptr, $sec.Size, $null, 0)
            $sumOfBytes += $sec.Size
        }

        $tailLen = $bytes.Length - [int]$certSize - $sumOfBytes
        if ($tailLen -gt 0) {
            [void]$sha.TransformBlock($bytes, $sumOfBytes, $tailLen, $null, 0)
        }
        [void]$sha.TransformFinalBlock([byte[]]@(), 0, 0)
        $digestHex = ([BitConverter]::ToString($sha.Hash) -replace '-', '').ToLowerInvariant()
    } finally {
        $sha.Dispose()
    }

    return [pscustomobject]@{
        DigestSha256 = $digestHex
        CertOffset   = $certOff
        CertSize     = $certSize
        FileLength   = $bytes.Length
    }
}

function Test-EfiAuthenticodeSignature {
    param(
        [Parameter(Mandatory = $true)]
        [string]$EfiPath,
        [Parameter(Mandatory = $true)]
        [string]$CerPath
    )

    Add-Type -AssemblyName System.Security

    $peInfo = Get-PeAuthenticodeSha256 -Path $EfiPath
    if ($peInfo.CertOffset -eq 0 -or $peInfo.CertSize -le 8) {
        throw "PE file has no embedded Authenticode certificate table: $EfiPath"
    }

    $efiBytes = [IO.File]::ReadAllBytes($EfiPath)
    $cerBytes = [IO.File]::ReadAllBytes($CerPath)

    $dwLen = [BitConverter]::ToUInt32($efiBytes, [int]$peInfo.CertOffset)
    $wType = [BitConverter]::ToUInt16($efiBytes, [int]$peInfo.CertOffset + 6)
    if ($wType -ne 2) {
        throw "Unexpected WIN_CERTIFICATE type $wType (expected 2 = PKCS_SIGNED_DATA)."
    }

    $pkcs7 = New-Object byte[] ($dwLen - 8)
    [Array]::Copy($efiBytes, [int]$peInfo.CertOffset + 8, $pkcs7, 0, $pkcs7.Length)

    $cms = New-Object System.Security.Cryptography.Pkcs.SignedCms
    $cms.Decode($pkcs7)
    # Cryptographically verifies the PKCS#7 signature over SpcIndirectDataContent (verifySignatureOnly=$true)
    $cms.CheckSignature($true)

    if ($cms.Certificates.Count -lt 1) {
        throw "No signer certificate embedded in PKCS#7 signature."
    }

    $embeddedBase64 = [Convert]::ToBase64String($cms.Certificates[0].RawData)
    $expectedBase64 = [Convert]::ToBase64String($cerBytes)
    if ($embeddedBase64 -ne $expectedBase64) {
        throw "Embedded signer certificate does NOT match $CerPath byte-for-byte."
    }

    $spcHex = ([BitConverter]::ToString($cms.ContentInfo.Content) -replace '-', '').ToLowerInvariant()
    if ($spcHex -notmatch $peInfo.DigestSha256) {
        throw "PE Authenticode SHA-256 ($($peInfo.DigestSha256)) does NOT match embedded SpcIndirectDataContent (possible tampering)."
    }

    $winSig = Get-AuthenticodeSignature -LiteralPath $EfiPath
    if ($winSig.Status -eq 'HashMismatch' -or $winSig.Status -eq 'NotSigned') {
        throw "Windows Get-AuthenticodeSignature reported $($winSig.Status) for $EfiPath"
    }

    return [pscustomobject]@{
        Valid               = $true
        PeAuthenticodeSha256 = $peInfo.DigestSha256
        SignerSubject       = $cms.Certificates[0].Subject
        SignerThumbprint    = $cms.Certificates[0].Thumbprint
        WinVerifyStatus     = [string]$winSig.Status
    }
}

function Invoke-SignEfiRouteA {
    param(
        [Parameter(Mandatory = $true)]
        [string]$EfiPath,
        [Parameter(Mandatory = $true)]
        [string]$CertBackupDir,
        [string]$Subject = '',
        [string]$Thumbprint = '',
        [string]$CopyCerToDir = ''
    )

    if (-not (Test-Path -LiteralPath $EfiPath -PathType Leaf)) {
        throw "EFI binary not found: $EfiPath"
    }

    $certInfo = Get-OrCreateRouteACert -CertBackupDir $CertBackupDir -Subject $Subject -Thumbprint $Thumbprint
    $sigRes = Set-AuthenticodeSignature -FilePath $EfiPath -Certificate $certInfo.Certificate -HashAlgorithm SHA256
    if (-not $sigRes.SignerCertificate -or $sigRes.Status -eq 'HashMismatch' -or $sigRes.Status -eq 'NotSigned') {
        throw "Set-AuthenticodeSignature failed for $EfiPath (Status=$($sigRes.Status))"
    }

    $verify = Test-EfiAuthenticodeSignature -EfiPath $EfiPath -CerPath $certInfo.CerPath
    if ($CopyCerToDir) {
        Copy-Item -LiteralPath $certInfo.CerPath -Destination (Join-Path $CopyCerToDir 'NVUU-SB.cer') -Force
    }

    return [pscustomobject]@{
        EfiPath              = $EfiPath
        EfiSha256            = (Get-FileSha256Lower -Path $EfiPath)
        PeAuthenticodeSha256 = $verify.PeAuthenticodeSha256
        SignerSubject        = $verify.SignerSubject
        SignerThumbprint     = $verify.SignerThumbprint
        CerPath              = $certInfo.CerPath
        CerSha256            = $certInfo.CerSha256
    }
}
