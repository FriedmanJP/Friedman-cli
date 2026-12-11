# Friedman-cli (frdc) v2.0.0 standalone installer for Windows (x86_64, zero Julia required)
# Tip: For a Microsoft-signed, auto-updated Windows install, use Microsoft Store:
#   winget install 9NBBQSNP6W44 --source msstore
#
# Usage:
#   irm https://raw.githubusercontent.com/FriedmanJP/Friedman-cli/master/install.ps1 | iex
#
# Specific version (set env var before piping):
#   $env:FRDC_VERSION = "2.0.0"; irm https://raw.githubusercontent.com/FriedmanJP/Friedman-cli/master/install.ps1 | iex

$ErrorActionPreference = "Stop"

$Repo = "FriedmanJP/Friedman-cli"
$InstallDir = Join-Path $env:USERPROFILE ".frdc"
$BinDir = Join-Path $InstallDir "bin"

# --- Resolve release version ---
$Version = if ($env:FRDC_VERSION) { $env:FRDC_VERSION.Trim().TrimStart('v', 'V') } else { "" }
if (-not $Version) {
    Write-Host "Fetching latest release..."
    try {
        $Release = Invoke-RestMethod -Uri "https://api.github.com/repos/$Repo/releases/latest"
        $Version = $Release.tag_name -replace '^v', ''
    } catch {
        Write-Host "Error: Failed to fetch latest release from GitHub API." -ForegroundColor Red
        Write-Host 'You may be rate-limited. Try setting $env:FRDC_VERSION = "2.0.0" before running.' -ForegroundColor Yellow
        exit 1
    }
}

if (-not $Version) {
    Write-Host "Error: Could not determine version." -ForegroundColor Red
    exit 1
}

Write-Host "Installing standalone Friedman-cli (frdc) v$Version (zero Julia required)..."

# --- Download archive ---
$ArchiveName = "frdc-v$Version-windows-x86_64.zip"
$DownloadUrl = "https://github.com/$Repo/releases/download/v$Version/$ArchiveName"

$TmpDir = Join-Path ([System.IO.Path]::GetTempPath()) "frdc-install-$(Get-Random)"
New-Item -ItemType Directory -Path $TmpDir -Force | Out-Null

try {
    $ArchivePath = Join-Path $TmpDir $ArchiveName
    Write-Host "Downloading $ArchiveName..."
    Invoke-WebRequest -Uri $DownloadUrl -OutFile $ArchivePath -ErrorAction Stop

    # --- Verify SHA-256 checksum ---
    $ChecksumUrl = "https://github.com/$Repo/releases/download/v$Version/SHA256SUMS.txt"
    $ChecksumPath = Join-Path $TmpDir "SHA256SUMS.txt"
    Write-Host "Verifying SHA-256 checksum..."
    try {
        Invoke-WebRequest -Uri $ChecksumUrl -OutFile $ChecksumPath -ErrorAction Stop
        $ChecksumContent = Get-Content $ChecksumPath
        $ExpectedLine = $ChecksumContent | Where-Object { $_ -match [regex]::Escape($ArchiveName) } | Select-Object -First 1
        if ($ExpectedLine) {
            $ExpectedHash = ($ExpectedLine -split '\s+')[0].ToUpper()
            $ActualHash = (Get-FileHash -Path $ArchivePath -Algorithm SHA256).Hash.ToUpper()
            if ($ExpectedHash -ne $ActualHash) {
                Write-Host "Error: Checksum verification failed! The download may be corrupted." -ForegroundColor Red
                Write-Host "  Expected: $ExpectedHash" -ForegroundColor Red
                Write-Host "  Got:      $ActualHash" -ForegroundColor Red
                exit 1
            }
            Write-Host "Checksum verified." -ForegroundColor Green
        } else {
            Write-Host "Warning: $ArchiveName not listed in SHA256SUMS.txt; skipping verification." -ForegroundColor Yellow
        }
    } catch {
        Write-Host "Warning: Could not download SHA256SUMS.txt; skipping verification." -ForegroundColor Yellow
    }

    # --- Stop any running resident daemon before upgrading ---
    $ExistingExe = Join-Path $BinDir "frdc.exe"
    if (Test-Path $ExistingExe) {
        try {
            & $ExistingExe daemon stop 2>$null | Out-Null
        } catch {
            # Ignore if no daemon is running
        }
    }

    # --- Extract and install ---
    Write-Host "Installing to $InstallDir..."
    $ExtractDir = Join-Path $TmpDir "extract"
    Expand-Archive -Path $ArchivePath -DestinationPath $ExtractDir -Force

    $Extracted = Join-Path $ExtractDir "frdc"
    if (-not (Test-Path $Extracted)) {
        $Extracted = $ExtractDir
    }

    $ExtractedWrapper = Join-Path $Extracted "bin\frdc.exe"
    $ExtractedEngine = Join-Path $Extracted "bin\frdc-engine.exe"
    if (-not (Test-Path $ExtractedWrapper) -or -not (Test-Path $ExtractedEngine)) {
        throw "Archive missing required bin\frdc.exe or bin\frdc-engine.exe executable."
    }

    if (Test-Path $InstallDir) {
        Remove-Item -Path $InstallDir -Recurse -Force
    }
    Move-Item -Path $Extracted -Destination $InstallDir

    # --- Add to user PATH ---
    $CurrentPath = [System.Environment]::GetEnvironmentVariable("PATH", "User")
    $PathEntries = if ($CurrentPath) { $CurrentPath -split ';' } else { @() }
    if ($PathEntries -notcontains $BinDir) {
        $NewPath = if ($CurrentPath) { "$BinDir;$CurrentPath" } else { $BinDir }
        [System.Environment]::SetEnvironmentVariable("PATH", $NewPath, "User")
        $env:PATH = "$BinDir;$env:PATH"
        Write-Host "Added $BinDir to user PATH."
    }

    # --- Verify ---
    $FrdcExe = Join-Path $BinDir "frdc.exe"
    Write-Host ""
    & $FrdcExe --version --format text
    Write-Host "Friedman-cli (frdc) installed successfully!" -ForegroundColor Green

    Write-Host ""
    Write-Host "Tip: For Microsoft-signed updates via Microsoft Store / winget, use:" -ForegroundColor Cyan
    Write-Host "  winget install 9NBBQSNP6W44 --source msstore" -ForegroundColor Cyan
    Write-Host ""
    Write-Host "To uninstall:"
    Write-Host "  & '$FrdcExe' daemon stop"
    Write-Host "  Remove-Item -Recurse -Force '$InstallDir'"
    Write-Host "  Then remove '$BinDir' from your user PATH in System Settings > Environment Variables"

} catch {
    Write-Host "Error: Failed to download or install: $_" -ForegroundColor Red
    Write-Host "Check that version v$Version exists at:" -ForegroundColor Yellow
    Write-Host "  https://github.com/$Repo/releases" -ForegroundColor Yellow
    exit 1
} finally {
    Remove-Item -Path $TmpDir -Recurse -Force -ErrorAction SilentlyContinue
}
