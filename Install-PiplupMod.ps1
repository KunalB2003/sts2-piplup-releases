#Requires -Version 5.1
<#
.SYNOPSIS
  PiplupMod installer for Slay the Spire 2 on Windows.

.DESCRIPTION
  Downloads the latest PiplupMod release directly from GitHub Releases and
  installs it into your Slay the Spire 2 mods folder automatically (no Y/N prompts).
  Works both as a local script and via a one-line PowerShell command:
    irm https://raw.githubusercontent.com/KunalB2003/sts2-piplup-releases/main/Install-PiplupMod.ps1 | iex

.EXAMPLE
  powershell -NoProfile -ExecutionPolicy Bypass -File .\Install-PiplupMod.ps1

.EXAMPLE
  .\Install-PiplupMod.ps1 -Version v0.10.2

.EXAMPLE
  .\Install-PiplupMod.ps1 -Local
#>
[CmdletBinding()]
param(
    [string]$Repo = "KunalB2003/sts2-piplup-releases",
    [string]$Version,
    [string]$DownloadsDir,
    [string]$ZipPath,
    [string]$Sts2Dir,
    [switch]$Local,
    [switch]$Force
)

Set-StrictMode -Version Latest
$ErrorActionPreference = "Stop"

# Ensure TLS 1.2 is enabled on Windows PowerShell 5.1 for GitHub HTTPS requests.
try {
    [Net.ServicePointManager]::SecurityProtocol = [Net.ServicePointManager]::SecurityProtocol -bor [Net.SecurityProtocolType]::Tls12
} catch {
    # Ignore on platforms where SecurityProtocol is managed by the OS.
}

$RequiredFiles = @("PiplupMod.dll", "PiplupMod.pck", "PiplupMod.json")
$CopyFiles = @("PiplupMod.dll", "PiplupMod.pdb", "PiplupMod.pck", "PiplupMod.json")

function Write-Banner {
    Write-Host "============================================================"
    Write-Host "  PiplupMod Installer for Slay the Spire 2 (Windows)"
    Write-Host "============================================================"
    Write-Host ""
}

function Get-TempDirectory {
    foreach ($candidate in @($env:TEMP, $env:TMP, $env:TMPDIR)) {
        if ($candidate -and (Test-Path -LiteralPath $candidate)) {
            return $candidate
        }
    }
    return [System.IO.Path]::GetTempPath()
}

function Get-DownloadsDirectory {
    param([string]$Override)

    if ($Override) {
        if (-not (Test-Path -LiteralPath $Override)) {
            throw "Downloads folder does not exist: $Override"
        }
        return (Resolve-Path -LiteralPath $Override).Path
    }

    try {
        $shell = New-Object -ComObject Shell.Application
        $known = $shell.NameSpace("shell:Downloads")
        if ($known -and $known.Self -and $known.Self.Path -and (Test-Path -LiteralPath $known.Self.Path)) {
            return $known.Self.Path
        }
    } catch {
        # Fall through to default profile path.
    }

    $fallback = Join-Path $env:USERPROFILE "Downloads"
    if (Test-Path -LiteralPath $fallback) {
        return $fallback
    }

    throw "Could not find your Downloads folder."
}

function Test-ModPayload {
    param([string]$Directory)

    if (-not $Directory -or -not (Test-Path -LiteralPath $Directory)) {
        return $false
    }

    foreach ($name in $RequiredFiles) {
        $path = Join-Path $Directory $name
        if (-not (Test-Path -LiteralPath $path)) {
            return $false
        }
        if ((Get-Item -LiteralPath $path).Length -le 0) {
            return $false
        }
    }
    return $true
}

function Find-ModPayloadInTree {
    param([string]$Root)

    if (Test-ModPayload $Root) {
        return $Root
    }

    $nested = Join-Path $Root "PiplupMod"
    if (Test-ModPayload $nested) {
        return $nested
    }

    $dll = Get-ChildItem -LiteralPath $Root -Recurse -Filter "PiplupMod.dll" -File -ErrorAction SilentlyContinue |
        Select-Object -First 1
    if ($dll -and (Test-ModPayload $dll.Directory.FullName)) {
        return $dll.Directory.FullName
    }

    return $null
}

function Find-LatestLocalDownload {
    param([string]$DownloadsDirectory)

    $candidates = @()

    Get-ChildItem -LiteralPath $DownloadsDirectory -File -ErrorAction SilentlyContinue |
        Where-Object {
            $_.Name -match '^PiplupMod.*\.zip$' -and
            $_.Name -notmatch '\.(crdownload|part|tmp)$'
        } |
        ForEach-Object {
            $candidates += [pscustomobject]@{
                Kind = "zip"
                Path = $_.FullName
                Time = $_.LastWriteTimeUtc
            }
        }

    Get-ChildItem -LiteralPath $DownloadsDirectory -Directory -ErrorAction SilentlyContinue |
        ForEach-Object {
            $payload = Find-ModPayloadInTree $_.FullName
            if ($payload) {
                $candidates += [pscustomobject]@{
                    Kind = "folder"
                    Path = $payload
                    Time = $_.LastWriteTimeUtc
                }
            }
        }

    $direct = Find-ModPayloadInTree $DownloadsDirectory
    if ($direct) {
        $stamp = Get-Item -LiteralPath (Join-Path $direct "PiplupMod.dll")
        $candidates += [pscustomobject]@{
            Kind = "folder"
            Path = $direct
            Time = $stamp.LastWriteTimeUtc
        }
    }

    if ($candidates.Count -eq 0) {
        return $null
    }

    return $candidates | Sort-Object Time -Descending | Select-Object -First 1
}

function Get-GitHubReleaseZip {
    param(
        [string]$Repository,
        [string]$Tag,
        [string]$TempRoot
    )

    $apiUrl = if ($Tag) {
        "https://api.github.com/repos/$Repository/releases/tags/$Tag"
    } else {
        "https://api.github.com/repos/$Repository/releases/latest"
    }

    $headers = @{
        "User-Agent" = "PiplupMod-Installer/2.0"
        "Accept"     = "application/vnd.github+json"
    }

    Write-Host "Checking GitHub Releases ($Repository)..."
    try {
        $release = Invoke-RestMethod -Uri $apiUrl -Headers $headers -UseBasicParsing
    } catch {
        throw "Could not query GitHub Releases at $apiUrl. Check your internet connection or try again later. ($($_.Exception.Message))"
    }

    $asset = $release.assets |
        Where-Object { $_.name -match '^PiplupMod.*\.zip$' } |
        Select-Object -First 1

    if (-not $asset) {
        throw "No PiplupMod .zip asset was found in release '$($release.tag_name)'."
    }

    $zipDest = Join-Path $TempRoot $asset.name
    Write-Host "Downloading $($asset.name) ($($release.tag_name))..."
    try {
        Invoke-WebRequest -Uri $asset.browser_download_url -Headers @{ "User-Agent" = "PiplupMod-Installer/2.0" } -OutFile $zipDest -UseBasicParsing
    } catch {
        throw "Failed to download $($asset.browser_download_url): $($_.Exception.Message)"
    }

    return [pscustomobject]@{
        ZipPath = $zipDest
        Tag     = $release.tag_name
        Name    = $asset.name
    }
}

function Expand-PiplupZip {
    param(
        [string]$ArchivePath,
        [string]$ExtractRoot
    )

    New-Item -ItemType Directory -Path $ExtractRoot -Force | Out-Null
    try {
        Expand-Archive -LiteralPath $ArchivePath -DestinationPath $ExtractRoot -Force
    } catch {
        throw "Could not extract '$ArchivePath': $($_.Exception.Message)"
    }

    $payload = Find-ModPayloadInTree $ExtractRoot
    if (-not $payload) {
        throw "Extracted '$ArchivePath', but it did not contain PiplupMod.dll, PiplupMod.pck, and PiplupMod.json."
    }

    return $payload
}

function Test-GameRunning {
    return [bool](Get-Process -Name "SlayTheSpire2" -ErrorAction SilentlyContinue)
}

function Get-RegistryValue {
    param(
        [string]$Path,
        [string]$Name
    )

    if (-not (Test-Path $Path)) {
        return $null
    }
    $props = Get-ItemProperty -Path $Path -ErrorAction SilentlyContinue
    if (-not $props) {
        return $null
    }
    $property = $props.PSObject.Properties[$Name]
    if ($property) {
        return $property.Value
    }
    return $null
}

function Find-Sts2Directory {
    $regKeys = @(
        "HKLM:\SOFTWARE\Microsoft\Windows\CurrentVersion\Uninstall\Steam App 2868840",
        "HKLM:\SOFTWARE\WOW6432Node\Microsoft\Windows\CurrentVersion\Uninstall\Steam App 2868840"
    )
    foreach ($key in $regKeys) {
        $installLocation = Get-RegistryValue -Path $key -Name "InstallLocation"
        if ($installLocation -and (Test-Path -LiteralPath $installLocation)) {
            return $installLocation
        }
    }

    $steamPaths = @()
    $steamPath = Get-RegistryValue -Path "HKCU:\Software\Valve\Steam" -Name "SteamPath"
    if ($steamPath) { $steamPaths += $steamPath }
    $steamInstall = Get-RegistryValue -Path "HKLM:\SOFTWARE\WOW6432Node\Valve\Steam" -Name "InstallPath"
    if ($steamInstall) { $steamPaths += $steamInstall }

    $libraries = New-Object System.Collections.Generic.List[string]
    foreach ($steam in $steamPaths) {
        $libraries.Add($steam)
        $vdf = Join-Path $steam "steamapps\libraryfolders.vdf"
        if (Test-Path -LiteralPath $vdf) {
            foreach ($match in [regex]::Matches((Get-Content -LiteralPath $vdf -Raw), '"path"\s+"([^"]+)"')) {
                $libraries.Add(($match.Groups[1].Value -replace '\\\\', '\'))
            }
        }
    }

    foreach ($library in ($libraries | Select-Object -Unique)) {
        $candidate = Join-Path $library "steamapps\common\Slay the Spire 2"
        if (Test-Path -LiteralPath $candidate) {
            return $candidate
        }
    }

    foreach ($drive in (Get-PSDrive -PSProvider FileSystem | Where-Object { $_.Root -match '^[A-Z]:\\$' })) {
        foreach ($sub in @(
            "Program Files (x86)\Steam\steamapps\common\Slay the Spire 2",
            "Program Files\Steam\steamapps\common\Slay the Spire 2",
            "SteamLibrary\steamapps\common\Slay the Spire 2",
            "Games\Steam\steamapps\common\Slay the Spire 2",
            "Steam\steamapps\common\Slay the Spire 2"
        )) {
            $candidate = Join-Path $drive.Root $sub
            if (Test-Path -LiteralPath $candidate) {
                return $candidate
            }
        }
    }

    return $null
}

function Resolve-Sts2Directory {
    param([string]$Override)

    if ($Override) {
        $cleaned = $Override.Trim().Trim('"')
        if (-not (Test-Path -LiteralPath $cleaned)) {
            throw "Slay the Spire 2 folder does not exist: $cleaned"
        }
        return (Resolve-Path -LiteralPath $cleaned).Path
    }

    Write-Host "Searching for your Slay the Spire 2 installation..."
    $detected = Find-Sts2Directory
    if ($detected) {
        Write-Host "Found Slay the Spire 2 at: $detected"
        return $detected
    }

    while ($true) {
        Write-Host ""
        Write-Host "Could not auto-detect Slay the Spire 2."
        Write-Host "Drag-and-drop your `"Slay the Spire 2`" folder here (or paste the path), then press Enter."
        Write-Host "Leave blank and press Enter to cancel."
        Write-Host ""
        $inputPath = Read-Host "Slay the Spire 2 folder path"
        if ([string]::IsNullOrWhiteSpace($inputPath)) {
            throw "Cancelled."
        }
        $inputPath = $inputPath.Trim().Trim('"')
        if (Test-Path -LiteralPath $inputPath) {
            return (Resolve-Path -LiteralPath $inputPath).Path
        }
        Write-Host "[ERROR] Folder does not exist: $inputPath"
    }
}

function Install-Payload {
    param(
        [string]$PayloadDir,
        [string]$GameDir
    )

    $modsDir = Join-Path $GameDir "mods"
    $destDir = Join-Path $modsDir "PiplupMod"
    $baseLibMissing = -not (Test-Path -LiteralPath (Join-Path $modsDir "BaseLib\BaseLib.dll"))

    if ($baseLibMissing) {
        Write-Host ""
        Write-Host "============================================================"
        Write-Host "  [WARNING] BaseLib was NOT found in:"
        Write-Host "    $(Join-Path $modsDir 'BaseLib')"
        Write-Host "  PiplupMod requires BaseLib to load properly in Slay the Spire 2."
        Write-Host "============================================================"
    }

    Write-Host ""
    Write-Host "Installing PiplupMod to:"
    Write-Host "  $destDir"
    New-Item -ItemType Directory -Path $destDir -Force | Out-Null

    foreach ($name in $CopyFiles) {
        $source = Join-Path $PayloadDir $name
        if (-not (Test-Path -LiteralPath $source)) {
            if ($name -eq "PiplupMod.pdb") {
                continue
            }
            throw "Missing required file: $source"
        }
        $target = Join-Path $destDir $name
        Copy-Item -LiteralPath $source -Destination $target -Force
        Unblock-File -LiteralPath $target -ErrorAction SilentlyContinue
        Write-Host "  [OK] $name"
    }

    Write-Host ""
    Write-Host "============================================================"
    Write-Host "  PiplupMod installed successfully!"
    if ($baseLibMissing) {
        Write-Host "  [WARNING] BaseLib is missing. Install BaseLib into mods\BaseLib"
        Write-Host "  before launching Slay the Spire 2."
    } else {
        Write-Host "  BaseLib detected in mods\BaseLib."
    }
    Write-Host "  Launch Slay the Spire 2 from Steam to play!"
    Write-Host "============================================================"
}

$tempRoot = Join-Path (Get-TempDirectory) ("PiplupModInstall_" + [guid]::NewGuid().ToString("N"))
try {
    Write-Banner

    if ((Test-GameRunning) -and (-not $Force)) {
        throw "Slay the Spire 2 is currently running. Please close the game so mod files are not locked, then run this installer again."
    }

    $gameDir = Resolve-Sts2Directory $Sts2Dir

    $payloadDir = $null
    $sourceLabel = $null

    if ($ZipPath) {
        if (-not (Test-Path -LiteralPath $ZipPath)) {
            throw "Zip file does not exist: $ZipPath"
        }
        $resolvedZip = (Resolve-Path -LiteralPath $ZipPath).Path
        Write-Host "Using local zip: $resolvedZip"
        $payloadDir = Expand-PiplupZip -ArchivePath $resolvedZip -ExtractRoot (Join-Path $tempRoot "extract")
        $sourceLabel = $resolvedZip
    } elseif ($Local -or $DownloadsDir) {
        $downloads = Get-DownloadsDirectory $DownloadsDir
        Write-Host "Looking in Downloads: $downloads"
        $latest = Find-LatestLocalDownload $downloads
        if (-not $latest) {
            throw "No PiplupMod zip or extracted folder found in Downloads."
        }
        Write-Host "Using latest local download: $($latest.Path)"
        if ($latest.Kind -eq "zip") {
            $payloadDir = Expand-PiplupZip -ArchivePath $latest.Path -ExtractRoot (Join-Path $tempRoot "extract")
        } else {
            $payloadDir = $latest.Path
        }
        $sourceLabel = $latest.Path
    } else {
        New-Item -ItemType Directory -Path $tempRoot -Force | Out-Null
        $downloaded = Get-GitHubReleaseZip -Repository $Repo -Tag $Version -TempRoot $tempRoot
        $payloadDir = Expand-PiplupZip -ArchivePath $downloaded.ZipPath -ExtractRoot (Join-Path $tempRoot "extract")
        $sourceLabel = "GitHub Release $($downloaded.Tag) ($($downloaded.Name))"
    }

    Write-Host "Source: $sourceLabel"
    Install-Payload -PayloadDir $payloadDir -GameDir $gameDir
} catch {
    Write-Host ""
    Write-Host "[ERROR] $($_.Exception.Message)" -ForegroundColor Red
    if ($MyInvocation.InvocationName -ne '.' -and $MyInvocation.MyCommand.Path) {
        exit 1
    }
} finally {
    if (Test-Path -LiteralPath $tempRoot) {
        Remove-Item -LiteralPath $tempRoot -Recurse -Force -ErrorAction SilentlyContinue
    }
}
