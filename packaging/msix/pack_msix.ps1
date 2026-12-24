# Package a standalone Friedman-cli v2.1.0 Windows (x64 or arm64) bundle into
# an unsigned MSIX package (Store-ready; -Mode sideload is for CI smoke only).
#
# Usage:
#   pwsh -File packaging/msix/pack_msix.ps1 -Version 2.1.0 -Arch x64 -OutputPath build/frdc-v2.1.0-windows-x86_64-store.msix -Mode store
#   pwsh -File packaging/msix/pack_msix.ps1 -Version 2.1.0 -Arch arm64 -SkipPeCheck -OutputPath build/frdc-v2.1.0-windows-arm64-store.msix -Mode store

param(
    [string]$AppDir = "build\frdc",
    [Parameter(Mandatory = $true)]
    [string]$Version,
    [Parameter(Mandatory = $true)]
    [string]$OutputPath,
    [ValidateSet("store", "sideload")]
    [string]$Mode = "store",
    [ValidateSet("x64", "arm64")]
    [string]$Arch = "x64",
    [string]$MinVersion = "",
    [switch]$SkipPeCheck,
    [string]$IdentityName = "FriedmanJP.Friedman-cli",
    [string]$Publisher = "",
    [string]$PublisherDisplayName = "FriedmanJP",
    [string]$DisplayName = "Friedman-cli",
    [string]$Description = "Agent-native macroeconometric CLI and MCP runtime powered by MacroEconometricModels.jl"
)

$ErrorActionPreference = "Stop"

if (-not $MinVersion) {
    $MinVersion = if ($Arch -eq "arm64") { "10.0.22000.0" } else { "10.0.17763.0" }
}

# Normalize version to strict 4-part Major.Minor.Patch.0
$CleanVersion = $Version.Trim().TrimStart('v', 'V')
$CleanVersion = ($CleanVersion -split '[-+]')[0]
$Parts = $CleanVersion -split '\.'
if ($Parts.Count -eq 3) {
    $MsixVersion = "$($Parts[0]).$($Parts[1]).$($Parts[2]).0"
} elseif ($Parts.Count -eq 4) {
    $MsixVersion = "$($Parts[0]).$($Parts[1]).$($Parts[2]).$($Parts[3])"
} else {
    throw "Invalid version '$Version'. Expected Major.Minor.Patch (e.g. 2.1.0)."
}

if (-not $Publisher) {
    if ($Mode -eq "store") {
        $Publisher = "CN=B2EE8C32-50BC-46BC-B4B2-3BA1AB9A6ECB"
    } else {
        # Microsoft unsigned MSIX sideload publisher OID (CI Add-AppxPackage -AllowUnsigned smoke only)
        $Publisher = "CN=FriedmanJP, OID.2.25.311729368913984317654407730594956997722=1"
    }
}

$ResolvedAppDir = (Resolve-Path $AppDir).Path

# Verify required v2.1.0 runtime binaries, SQLite+FTS5 catalog, and all 22 MEMs TOMLs
$RequiredRuntimeFiles = @(
    "bin\frdc.exe",
    "bin\frdc-engine.exe",
    "lib\libfrdc_sqlite.dll",
    "share\frdc\cli_cache.bin",
    "share\frdc\frdc_search.sqlite",
    "share\mems\data\bea_io.toml",
    "share\mems\data\ddcg.toml",
    "share\mems\data\denmark.toml",
    "share\mems\data\frb_daily.toml",
    "share\mems\data\fred_md.toml",
    "share\mems\data\fred_qd.toml",
    "share\mems\data\gnp_hamilton.toml",
    "share\mems\data\grunfeld.toml",
    "share\mems\data\head_start_rd.toml",
    "share\mems\data\mp_shocks.toml",
    "share\mems\data\mpdta.toml",
    "share\mems\data\mroz.toml",
    "share\mems\data\nile.toml",
    "share\mems\data\nls_wages.toml",
    "share\mems\data\pwt.toml",
    "share\mems\data\stackloss.toml",
    "share\mems\data\us_counties.toml",
    "share\mems\data\us_nsa.toml",
    "share\mems\data\wiod_mrio.toml",
    "share\mems\data\wiot.toml",
    "share\mems\data\critical_values.toml",
    "share\mems\data\references.toml",
    "share\mems\assets\d3.v7.min.js",
    "share\mems\assets\fonts\DejaVuSans.ttf",
    "share\mems\assets\fonts\DejaVuSans-Bold.ttf"
)
foreach ($RelFile in $RequiredRuntimeFiles) {
    $FullPath = Join-Path $ResolvedAppDir $RelFile
    if (-not (Test-Path $FullPath) -or (Get-Item $FullPath).Length -eq 0) {
        throw "Standalone bundle check failed: missing or empty '$RelFile' in $ResolvedAppDir"
    }
}

# Hard GPL-3.0-only compliance gate: refuse to package any MSIX missing required notices
$RequiredLicenseFiles = @(
    "LICENSE",
    "SOURCE_OFFER.txt",
    "share\licenses\THIRD_PARTY_LICENSES.md",
    "share\licenses\sbom-licenses.json",
    "share\licenses\DATA_LICENSES.md"
)
foreach ($RelLic in $RequiredLicenseFiles) {
    $LicFull = Join-Path $ResolvedAppDir $RelLic
    if (-not (Test-Path $LicFull) -or (Get-Item $LicFull).Length -eq 0) {
        throw "GPL-3.0-only compliance gate failed: missing or empty required notice '$RelLic' in $ResolvedAppDir"
    }
}

function Get-PeMachine([string]$FilePath) {
    $Fs = [System.IO.File]::Open($FilePath, [System.IO.FileMode]::Open, [System.IO.FileAccess]::Read, [System.IO.FileShare]::Read)
    try {
        if ($Fs.Length -lt 64) {
            throw "PE validation failed: '$FilePath' is too small ($($Fs.Length) bytes)"
        }
        $Br = [System.IO.BinaryReader]::new($Fs)
        $Mz = $Br.ReadUInt16()
        if ($Mz -ne 0x5A4D) {
            throw "PE validation failed: '$FilePath' missing MZ header (got 0x$($Mz.ToString('X4')))"
        }
        $Fs.Seek(0x3C, [System.IO.SeekOrigin]::Begin) | Out-Null
        $PeOffset = $Br.ReadUInt32()
        if (([int64]$PeOffset + 6) -gt $Fs.Length) {
            throw "PE validation failed: '$FilePath' has truncated PE offset $PeOffset"
        }
        $Fs.Seek([int64]$PeOffset, [System.IO.SeekOrigin]::Begin) | Out-Null
        $PeSig = $Br.ReadUInt32()
        if ($PeSig -ne 0x00004550) {
            throw "PE validation failed: '$FilePath' missing PE signature (got 0x$($PeSig.ToString('X8')))"
        }
        return $Br.ReadUInt16()
    } finally {
        $Fs.Dispose()
    }
}

$ScriptDir = Split-Path -Parent $MyInvocation.MyCommand.Path
$TemplatePath = Join-Path $ScriptDir "AppxManifest.xml.in"
$AssetsSrc = Join-Path $ScriptDir "Assets"
if (-not (Test-Path $TemplatePath)) {
    throw "Manifest template not found: $TemplatePath"
}
if (-not (Test-Path $AssetsSrc)) {
    throw "MSIX visual assets directory not found: $AssetsSrc"
}

# Locate MakeAppx.exe (prefer native ARM64 tool on ARM64 hosts, falling back to x64)
$MakeAppx = $null
$Cmd = Get-Command "MakeAppx.exe" -ErrorAction SilentlyContinue
if ($Cmd) {
    $MakeAppx = $Cmd.Source
} else {
    $SdkRoots = @(
        "${env:ProgramFiles(x86)}\Windows Kits\10\bin",
        "${env:ProgramFiles}\Windows Kits\10\bin"
    )
    $ArchPatterns = if ($env:PROCESSOR_ARCHITECTURE -eq "ARM64") {
        @('\\arm64\\MakeAppx\.exe$', '\\x64\\MakeAppx\.exe$')
    } else {
        @('\\x64\\MakeAppx\.exe$', '\\arm64\\MakeAppx\.exe$')
    }
    foreach ($Root in $SdkRoots) {
        if (Test-Path $Root) {
            $AllFound = @(Get-ChildItem -Path $Root -Filter "MakeAppx.exe" -Recurse -ErrorAction SilentlyContinue)
            foreach ($Pat in $ArchPatterns) {
                $Found = $AllFound |
                    Where-Object { $_.FullName -match $Pat } |
                    Sort-Object { $_.FullName } -Descending |
                    Select-Object -First 1
                if ($Found) {
                    $MakeAppx = $Found.FullName
                    break
                }
            }
            if ($MakeAppx) {
                break
            }
        }
    }
}

if (-not $MakeAppx) {
    throw "MakeAppx.exe not found. Install Windows 10/11 SDK or add MakeAppx.exe to PATH."
}
Write-Host "Using MakeAppx: $MakeAppx"

function Escape-Xml([string]$Text) {
    return [System.Security.SecurityElement]::Escape($Text)
}

$ExpectedMachine = if ($Arch -eq "arm64") { [uint16]0xAA64 } else { [uint16]0x8664 }
$StageDir = Join-Path ([System.IO.Path]::GetTempPath()) ("frdc-msix-stage-" + [System.Guid]::NewGuid().ToString("N"))
New-Item -ItemType Directory -Path $StageDir -Force | Out-Null

try {
    Write-Host "Staging app bundle into $StageDir (mode=$Mode, arch=$Arch, min=$MinVersion, version=$MsixVersion)..."
    Copy-Item -Path (Join-Path $ResolvedAppDir "*") -Destination $StageDir -Recurse -Force
    Copy-Item -Path $AssetsSrc -Destination (Join-Path $StageDir "Assets") -Recurse -Force

    # Double-check staged runtime files and license notices before MakeAppx invocation
    foreach ($RelCheck in ($RequiredRuntimeFiles + $RequiredLicenseFiles)) {
        $StagedPath = Join-Path $StageDir $RelCheck
        if (-not (Test-Path $StagedPath) -or (Get-Item $StagedPath).Length -eq 0) {
            throw "Pre-pack staging check failed: missing '$RelCheck' in $StageDir"
        }
    }

    # Verify PE IMAGE_FILE_HEADER.Machine on bin\frdc.exe (and all .exe/.dll unless -SkipPeCheck)
    $WrapperPe = Join-Path $StageDir "bin\frdc.exe"
    $WrapperMachine = Get-PeMachine $WrapperPe
    if ($WrapperMachine -ne $ExpectedMachine) {
        throw "PE architecture mismatch for 'bin\frdc.exe': expected 0x$($ExpectedMachine.ToString('X4')) ($Arch), got 0x$($WrapperMachine.ToString('X4'))"
    }
    if (-not $SkipPeCheck) {
        $PeFiles = @(Get-ChildItem -Path $StageDir -Recurse -File | Where-Object { $_.Extension -in ".exe", ".dll" })
        foreach ($PeFile in $PeFiles) {
            $Machine = Get-PeMachine $PeFile.FullName
            if ($Machine -ne $ExpectedMachine) {
                $RelPe = $PeFile.FullName.Substring($StageDir.Length).TrimStart('\', '/')
                throw "PE architecture mismatch for '$RelPe': expected 0x$($ExpectedMachine.ToString('X4')) ($Arch), got 0x$($Machine.ToString('X4'))"
            }
        }
        Write-Host "Verified PE Machine=0x$($ExpectedMachine.ToString('X4')) across $($PeFiles.Count) .exe/.dll file(s)."
    } else {
        Write-Host "Verified bin\frdc.exe PE Machine=0x$($ExpectedMachine.ToString('X4')) (-SkipPeCheck: skipped remaining .exe/.dll files)."
    }

    $ManifestText = [System.IO.File]::ReadAllText($TemplatePath, [System.Text.Encoding]::UTF8)
    $ManifestText = $ManifestText.Replace("{{IDENTITY_NAME}}", (Escape-Xml $IdentityName))
    $ManifestText = $ManifestText.Replace("{{PUBLISHER}}", (Escape-Xml $Publisher))
    $ManifestText = $ManifestText.Replace("{{VERSION}}", (Escape-Xml $MsixVersion))
    $ManifestText = $ManifestText.Replace("{{PROCESSOR_ARCHITECTURE}}", (Escape-Xml $Arch))
    $ManifestText = $ManifestText.Replace("{{MIN_VERSION}}", (Escape-Xml $MinVersion))
    $ManifestText = $ManifestText.Replace("{{DISPLAY_NAME}}", (Escape-Xml $DisplayName))
    $ManifestText = $ManifestText.Replace("{{PUBLISHER_DISPLAY_NAME}}", (Escape-Xml $PublisherDisplayName))
    $ManifestText = $ManifestText.Replace("{{DESCRIPTION}}", (Escape-Xml $Description))

    if ($ManifestText -match '\{\{[^}]+\}\}') {
        throw "Unexpanded template token(s) remain in AppxManifest.xml: $($Matches[0])"
    }

    # Write UTF-8 without BOM so MakeAppx and Partner Center ingest cleanly
    $ManifestOut = Join-Path $StageDir "AppxManifest.xml"
    [System.IO.File]::WriteAllText($ManifestOut, $ManifestText, [System.Text.UTF8Encoding]::new($false))

    if ([System.IO.Path]::IsPathRooted($OutputPath)) {
        $ResolvedOut = [System.IO.Path]::GetFullPath($OutputPath)
    } else {
        $ResolvedOut = [System.IO.Path]::GetFullPath((Join-Path (Get-Location).Path $OutputPath))
    }
    $OutDir = Split-Path -Parent $ResolvedOut
    if ($OutDir -and -not (Test-Path $OutDir)) {
        New-Item -ItemType Directory -Path $OutDir -Force | Out-Null
    }
    if (Test-Path $ResolvedOut) {
        Remove-Item -Path $ResolvedOut -Force
    }

    & $MakeAppx pack /d $StageDir /p $ResolvedOut /o
    if ($LASTEXITCODE -ne 0) {
        throw "MakeAppx pack failed with exit code $LASTEXITCODE"
    }

    $SizeMB = [math]::Round((Get-Item $ResolvedOut).Length / 1MB, 2)
    Write-Host "Created MSIX package: $ResolvedOut ($SizeMB MB)"
} finally {
    if (Test-Path $StageDir) {
        Remove-Item -Path $StageDir -Recurse -Force -ErrorAction SilentlyContinue
    }
}
