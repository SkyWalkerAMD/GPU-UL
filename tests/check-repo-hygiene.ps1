#requires -Version 5.1
<#
.SYNOPSIS
  Repository hygiene and Windows PowerShell 5.1 compatibility gate for GPU-UL.
  Enforces: zero forbidden binaries/secrets, zero plaintext private keys, pure LF line endings,
  and strict Windows PowerShell 5.1 AST syntax with banned PS7-only construct detection.
#>
param(
    [string]$Root = '',
    [switch]$AllowLocalConfig
)

$ErrorActionPreference = 'Stop'
if (-not $Root) {
    $Root = Split-Path -Parent (Split-Path -Parent $MyInvocation.MyCommand.Path)
}
$Root = (Resolve-Path -LiteralPath $Root).Path

$skipDirs = @('.git', 'dist', 'work', 'logs', 'usbroot', 'inputs', 'backups', 'certs', '__pycache__')
$forbiddenExts = @('.bin', '.efi', '.exe', '.dll', '.sys', '.zip', '.tar', '.gz', '.xz', '.7z', '.pfx', '.p12', '.key', '.pem', '.crt', '.cer', '.der', '.auth', '.esl', '.log')
$forbiddenNames = @('PK', 'KEK', 'db', 'dbx')
$textExts = @('.ps1', '.psm1', '.psd1', '.cmd', '.md', '.json', '.yml', '.yaml', '.txt', '.gitattributes', '.gitignore')

# Construct secret markers dynamically so this script does not self-trigger
$secPrefix = '-----BEGIN '
$secretPatterns = @(
    ($secPrefix + 'PRIVATE KEY-----'),
    ($secPrefix + 'RSA PRIVATE KEY-----'),
    ($secPrefix + 'EC PRIVATE KEY-----'),
    ($secPrefix + 'ENCRYPTED PRIVATE KEY-----')
)

$failures = @()

function Get-RepoFilesRecursive {
    param([string]$DirPath)
    $items = Get-ChildItem -LiteralPath $DirPath -Force -ErrorAction Stop
    foreach ($it in $items) {
        if ($it.PSIsContainer) {
            if ($skipDirs -contains $it.Name -or $it.Name -like '_tmp-release-*') {
                continue
            }
            Get-RepoFilesRecursive -DirPath $it.FullName
        } else {
            $it
        }
    }
}

$allFiles = @(Get-RepoFilesRecursive -DirPath $Root)
if ($allFiles.Count -eq 0) {
    throw "No files found under $Root"
}

foreach ($f in $allFiles) {
    $rel = $f.FullName.Substring($Root.Length).TrimStart('\')
    if ($AllowLocalConfig -and ($f.Name -eq 'config.local.json' -or $f.Name -like '*.local.json')) {
        continue
    }
    if ($f.Name -eq 'config.local.json' -or $f.Name -like '*.local.json') {
        $failures += "FORBIDDEN LOCAL CONFIG in tracked/staged tree: $rel"
        continue
    }

    $extLower = $f.Extension.ToLowerInvariant()
    if ($forbiddenExts -contains $extLower) {
        $failures += "FORBIDDEN BINARY/SECRET EXTENSION: $rel"
        continue
    }
    if ($forbiddenNames -contains $f.Name) {
        $failures += "FORBIDDEN BIOS KEY FILE: $rel"
        continue
    }

    $isText = ($textExts -contains $extLower) -or ($f.Name -in @('LICENSE', '.gitignore', '.gitattributes'))
    if ($isText) {
        $rawBytes = [IO.File]::ReadAllBytes($f.FullName)
        if ($rawBytes.Length -ge 3 -and $rawBytes[0] -eq 0xEF -and $rawBytes[1] -eq 0xBB -and $rawBytes[2] -eq 0xBF) {
            $failures += "UTF-8 BOM DETECTED (must be UTF-8 without BOM): $rel"
        }
        # Check pure LF (no CR bytes 0x0D)
        for ($i = 0; $i -lt $rawBytes.Length; $i++) {
            if ($rawBytes[$i] -eq 0x0D) {
                $failures += "CRLF DETECTED (must be pure LF): $rel"
                break
            }
        }

        # Enforce pure 7-bit ASCII in .ps1/.psm1/.cmd files so Windows PowerShell 5.1
        # never mis-decodes UTF-8 without BOM under non-UTF-8 system ANSI codepages (GBK/Shift-JIS).
        if ($extLower -in @('.ps1', '.psm1', '.cmd')) {
            for ($i = 0; $i -lt $rawBytes.Length; $i++) {
                if ($rawBytes[$i] -gt 0x7F) {
                    $failures += "NON-ASCII BYTE IN SCRIPT (breaks PS5.1 on GBK/Shift-JIS without BOM; put localized strings in lib/i18n.json): $rel"
                    break
                }
            }
        }

        $text = [Text.Encoding]::UTF8.GetString($rawBytes)
        foreach ($pat in $secretPatterns) {
            if ($text.IndexOf($pat, [StringComparison]::OrdinalIgnoreCase) -ge 0) {
                $failures += "SECRET MATERIAL DETECTED ($pat): $rel"
            }
        }
    }

    if ($extLower -eq '.ps1' -or $extLower -eq '.psm1') {
        $tokens = $null
        $parseErrors = $null
        $ast = [System.Management.Automation.Language.Parser]::ParseFile($f.FullName, [ref]$tokens, [ref]$parseErrors)
        if ($parseErrors -and $parseErrors.Count -gt 0) {
            foreach ($pe in $parseErrors) {
                $failures += ("PS5.1 PARSE ERROR in {0} line {1}: {2}" -f $rel, $pe.Extent.StartLineNumber, $pe.Message)
            }
            continue
        }

        # Check banned PS 6/7-only token kinds / text patterns in non-comment tokens
        foreach ($tok in $tokens) {
            if ($tok.Kind -eq 'Comment' -or $tok.Kind -eq 'StringLiteral' -or $tok.Kind -eq 'StringExpandable' -or $tok.Kind -eq 'HereStringLiteral' -or $tok.Kind -eq 'HereStringExpandable') {
                continue
            }
            if ($tok.Text -in @('&&', '||', '??', '??=', '?.')) {
                $failures += ("BANNED PS7 OPERATOR '{0}' in {1} line {2}" -f $tok.Text, $rel, $tok.Extent.StartLineNumber)
            }
        }

        # Check AST commands for banned PS7-only parameters
        $cmds = $ast.FindAll({ param($n) $n -is [System.Management.Automation.Language.CommandAst] }, $true)
        foreach ($c in $cmds) {
            $cmdName = $c.GetCommandName()
            if ($cmdName -ieq 'ConvertFrom-Json') {
                foreach ($el in $c.CommandElements) {
                    if ($el -is [System.Management.Automation.Language.CommandParameterAst] -and $el.ParameterName -ieq 'AsHashtable') {
                        $failures += ("BANNED PS7 PARAMETER 'ConvertFrom-Json -AsHashtable' in {0} line {1}" -f $rel, $el.Extent.StartLineNumber)
                    }
                }
            } elseif ($cmdName -ieq 'Join-Path') {
                $positional = 0
                foreach ($el in ($c.CommandElements | Select-Object -Skip 1)) {
                    if ($el -is [System.Management.Automation.Language.CommandParameterAst]) {
                        if ($el.ParameterName -ieq 'AdditionalChildPath') {
                            $failures += ("BANNED PS7 PARAMETER 'Join-Path -AdditionalChildPath' in {0} line {1}" -f $rel, $el.Extent.StartLineNumber)
                        }
                    } else {
                        $positional++
                    }
                }
                if ($positional -gt 2) {
                    $failures += ("BANNED PS7 MULTI-CHILD Join-Path ({0} positional args) in {1} line {2}" -f $positional, $rel, $c.Extent.StartLineNumber)
                }
            }
        }
    }
}

if ($failures.Count -gt 0) {
    Write-Host "HYGIENE CHECK FAILED ($($failures.Count) issue(s)):"
    foreach ($fail in $failures) {
        Write-Host "  [FAIL] $fail"
    }
    exit 1
}

Write-Host "[PASS] Hygiene & PS 5.1 AST gate passed ($($allFiles.Count) files scanned under $Root)"
exit 0
