# ==============================================================================
# Script: install.ps1
# Description: Customization Toolkit for Firefox - Separately installs or
#              uninstalls custom CSS/user.js and AutoConfig (fx-autoconfig +
#              Second Sidebar) with multi-profile support.
# Author: nhattVim
# Language: English
# ==============================================================================

$ErrorActionPreference = "Stop"

# Helper function to check if Firefox is running and warn the user
function Check-FirefoxRunning {
    if (Get-Process firefox -ErrorAction SilentlyContinue) {
        Write-Host "[WARNING] Firefox is currently running!" -ForegroundColor Yellow
        Write-Host "Please close Firefox completely to avoid locked files, caching issues, or write failures." -ForegroundColor Yellow
        $choice = Read-Host "Have you closed Firefox? (Y to continue, N to cancel)"
        if ($choice -notmatch "^[yY]") {
            Write-Host "Operation cancelled by user." -ForegroundColor Red
            exit
        }
    }
}

# Helper function to download repositories safely with fallback branches (main/master)
function Download-GitHubRepo {
    param (
        [string]$repoUrl,
        [string]$outFile
    )
    $branches = @("main", "master")
    $success = $false

    foreach ($branch in $branches) {
        $zipUrl = "$repoUrl/archive/refs/heads/$branch.zip"
        try {
            Write-Host " -> Attempting to download from branch '$branch'..." -ForegroundColor Gray
            [Net.ServicePointManager]::SecurityProtocol = [Net.SecurityProtocolType]::Tls12 -bor [Net.SecurityProtocolType]::Tls13
            Invoke-WebRequest -Uri $zipUrl -OutFile $outFile -ErrorAction Stop -TimeoutSec 30
            $success = $true
            break
        } catch {
            # Try the next branch
        }
    }

    if (-not $success) {
        throw "Failed to download from $repoUrl. Please check your network connection or Proxy!"
    }
}

# Helper function to auto-detect Firefox Installation Directory ($ffDir) without prompting
function Find-FirefoxInstallDirAuto {
    $ffDir = $null

    # 1. Detect from active process
    $ffProcess = Get-Process firefox -ErrorAction SilentlyContinue | Select-Object -First 1
    if ($ffProcess) {
        $ffPath = $ffProcess.Path
        if ($ffPath) {
            $ffDir = Split-Path -Path $ffPath
            Write-Host " -> Detected Firefox directory from active process: $ffDir" -ForegroundColor Green
        }
    }

    # 2. Detect from Registry
    if (-not $ffDir) {
        $regPaths = @(
            "HKCU:\SOFTWARE\Microsoft\Windows\CurrentVersion\App Paths\firefox.exe",
            "HKLM:\SOFTWARE\Microsoft\Windows\CurrentVersion\App Paths\firefox.exe"
        )
        foreach ($regPath in $regPaths) {
            if (Test-Path $regPath) {
                $ffPath = (Get-ItemProperty -Path $regPath -Name "(Default)" -ErrorAction SilentlyContinue)."(Default)"
                if ($ffPath) {
                    $ffDir = Split-Path -Path $ffPath
                    Write-Host " -> Detected Firefox directory from Registry: $ffDir" -ForegroundColor Green
                    break
                }
            }
        }
    }

    # 3. Check common installation directories (including Scoop)
    if (-not $ffDir) {
        $commonPaths = @(
            "$env:USERPROFILE\scoop\apps\firefox\current",
            "${env:ProgramFiles}\Mozilla Firefox",
            "${env:ProgramFiles(x86)}\Mozilla Firefox",
            "$env:LOCALAPPDATA\Mozilla Firefox"
        )
        foreach ($path in $commonPaths) {
            if (Test-Path "$path\firefox.exe") {
                $ffDir = $path
                Write-Host " -> Detected Firefox directory in common paths: $ffDir" -ForegroundColor Green
                break
            }
        }
    }

    return $ffDir
}

# Helper function to obtain Firefox Installation Directory (prompts if needed)
function Get-FirefoxInstallDir {
    param (
        [string]$ffDir
    )

    if (-not $ffDir) {
        $ffDir = Find-FirefoxInstallDirAuto
    }

    if (-not $ffDir) {
        Write-Host "[WARNING] Could not automatically locate Firefox installation folder." -ForegroundColor Yellow
        $ffDir = Read-Host "Please enter the Firefox installation path manually (where firefox.exe is located)"
        $ffDir = $ffDir.Trim('"').Trim("'")
        if (-not (Test-Path "$ffDir\firefox.exe")) {
            throw "firefox.exe not found at specified directory: $ffDir"
        }
    }

    return $ffDir
}

# Helper function to discover all Firefox profiles
function Get-FirefoxProfiles {
    param (
        [string]$ffDir
    )
    $profiles = @()

    # 1. Discover local portable profiles (Scoop, PortableApps, etc.)
    if ($ffDir) {
        $portablePaths = @(
            "$ffDir\profile",
            "$ffDir\Data\profile",
            "$ffDir\Data\Profiles"
        )
        foreach ($p in $portablePaths) {
            if (Test-Path $p) {
                $profiles += [PSCustomObject]@{
                    Name = "Local Portable / Scoop Profile"
                    Path = $p
                    IsDefault = $true
                }
            }
        }
    }

    # 2. Discover standard profiles from profiles.ini and installs.ini
    $firefoxDataDir = "$env:APPDATA\Mozilla\Firefox"
    $profilesIni = Join-Path $firefoxDataDir "profiles.ini"
    $installsIni = Join-Path $firefoxDataDir "installs.ini"

    $installDefaults = @()
    foreach ($iniFile in @($profilesIni, $installsIni)) {
        if (Test-Path $iniFile) {
            $secType = ""
            foreach ($rawLine in (Get-Content $iniFile)) {
                $line = $rawLine.Trim()
                if ($line -match "^\[Install.*\]$") {
                    $secType = "install"
                } elseif ($line -match "^\[.*\]$") {
                    $secType = "other"
                } elseif ($secType -eq "install" -and $line -match "^Default=(.+)$") {
                    $installDefaults += $Matches[1].Replace("/", "\")
                }
            }
        }
    }

    if (Test-Path $profilesIni) {
        $ini = Get-Content $profilesIni
        $sections = @()
        $current = @{}
        $inProfile = $false

        foreach ($rawLine in $ini) {
            $line = $rawLine.Trim()
            if ($line -match "^\[.*\]$") {
                if ($inProfile -and $current.Count -gt 0) {
                    $sections += [PSCustomObject]$current
                }
                $current = @{}
                $inProfile = ($line -match "^\[Profile.*\]$")
            } elseif ($inProfile -and $line -match "^[^=]+=") {
                $parts = $line.Split("=", 2)
                $current[$parts[0]] = $parts[1]
            }
        }
        if ($inProfile -and $current.Count -gt 0) {
            $sections += [PSCustomObject]$current
        }

        foreach ($sec in $sections) {
            if ($sec.Path) {
                $relPath = $sec.Path.Replace("/", "\")
                $fullPath = $null
                if ($sec.IsRelative -eq "1") {
                    $fullPath = Join-Path -Path $firefoxDataDir -ChildPath $relPath
                } else {
                    $fullPath = $relPath
                }

                if (Test-Path $fullPath) {
                    $isDef = $false
                    if ($installDefaults.Count -gt 0) {
                        foreach ($idef in $installDefaults) {
                            $idefFull = Join-Path -Path $firefoxDataDir -ChildPath $idef
                            if ($relPath -eq $idef -or $fullPath -eq $idef -or $fullPath -eq $idefFull) {
                                $isDef = $true
                                break
                            }
                        }
                    } else {
                        $isDef = ($sec.Default -eq "1")
                    }

                    $profiles += [PSCustomObject]@{
                        Name = $sec.Name
                        Path = $fullPath
                        IsDefault = $isDef
                    }
                }
            }
        }
    }

    # 3. Check raw profiles directory if profiles.ini parser found nothing
    if ($profiles.Count -eq 0) {
        $profilesFolder = "$env:APPDATA\Mozilla\Firefox\Profiles"
        if (Test-Path $profilesFolder) {
            $subDirs = Get-ChildItem -Path $profilesFolder -Directory
            foreach ($dir in $subDirs) {
                $profiles += [PSCustomObject]@{
                    Name = $dir.Name
                    Path = $dir.FullName
                    IsDefault = ($dir.Name -like "*.default*")
                }
            }
        }
    }

    return $profiles
}

# Helper function to check write permissions
function Test-WritePermission {
    param([string]$path)
    if (-not (Test-Path $path)) { return $false }
    try {
        $testFile = Join-Path $path "permtest_$([Guid]::NewGuid().Guid).tmp"
        [System.IO.File]::WriteAllText($testFile, "test")
        Remove-Item $testFile -ErrorAction SilentlyContinue
        return $true
    } catch {
        return $false
    }
}

# Helper function to prompt user to choose a profile
function Choose-Profile {
    param (
        [array]$profiles
    )

    Write-Host "`nDiscovered Firefox Profiles:" -ForegroundColor Yellow
    for ($i = 0; $i -lt $profiles.Count; $i++) {
        $p = $profiles[$i]
        $prefix = "[$($i+1)]"
        $defaultTag = if ($p.IsDefault) { " (Active Default)" } else { "" }
        Write-Host "  $prefix Profile '$($p.Name)'$defaultTag" -ForegroundColor Gray
        Write-Host "      Path: $($p.Path)" -ForegroundColor DarkGray
    }
    Write-Host "  [$($profiles.Count + 1)] Enter a custom profile path..." -ForegroundColor Gray

    $selection = $null
    while ($null -eq $selection) {
        $inputVal = Read-Host "`nSelect a profile folder (1-$($profiles.Count + 1))"
        if ($inputVal -match "^\d+$") {
            $index = [int]$inputVal - 1
            if ($index -ge 0 -and $index -lt $profiles.Count) {
                $selection = $profiles[$index].Path
            } elseif ($index -eq $profiles.Count) {
                $customPath = Read-Host "Please enter the custom profile path manually"
                $customPath = $customPath.Trim('"').Trim("'")
                if (Test-Path $customPath) {
                    $selection = $customPath
                } else {
                    Write-Host "[ERROR] Directory does not exist: $customPath" -ForegroundColor Red
                }
            }
        }
        if ($null -eq $selection) {
            Write-Host "Invalid selection. Please try again." -ForegroundColor Red
        }
    }

    Write-Host "`n-> Selected Profile Path: $selection" -ForegroundColor Green
    return $selection
}

# ==============================================================================
# MENU & DISPATCH
# ==============================================================================

Clear-Host
Write-Host "==========================================================" -ForegroundColor Cyan
Write-Host "        FIREFOX CUSTOMIZATION TOOLKIT (WINDOWS)           " -ForegroundColor Cyan
Write-Host "==========================================================" -ForegroundColor Cyan
Write-Host " 1. Install Customizations" -ForegroundColor Gray
Write-Host " 2. Uninstall Customizations" -ForegroundColor Gray
Write-Host " 3. Exit" -ForegroundColor Gray
Write-Host "==========================================================" -ForegroundColor Cyan

$menuChoice = $null
while ($menuChoice -notmatch "^[1-3]$") {
    $menuChoice = Read-Host "Enter your choice (1-3)"
}

if ($menuChoice -eq "3") {
    Write-Host "Exiting." -ForegroundColor Yellow
    exit
}

# Sub-selection: separate fx-autoconfig (+ Second Sidebar) and CSS (user.js + chrome)
$installCss = $false
$installAutoconfig = $false
$uninstallCss = $false
$uninstallAutoconfig = $false

if ($menuChoice -eq "1") {
    Write-Host "`n----------------------------------------------------------" -ForegroundColor Cyan
    Write-Host " Select what to install:" -ForegroundColor Yellow
    Write-Host "  1. Full Install (CSS & user.js + fx-autoconfig & Second Sidebar)" -ForegroundColor Gray
    Write-Host "  2. CSS & user.js only (Skip fx-autoconfig)" -ForegroundColor Gray
    Write-Host "  3. fx-autoconfig & Second Sidebar only (Skip CSS & user.js)" -ForegroundColor Gray
    Write-Host "  4. Cancel" -ForegroundColor Gray
    Write-Host "----------------------------------------------------------" -ForegroundColor Cyan

    $subChoice = $null
    while ($subChoice -notmatch "^[1-4]$") {
        $subChoice = Read-Host "Enter your choice (1-4)"
    }

    switch ($subChoice) {
        "1" { $installCss = $true; $installAutoconfig = $true }
        "2" { $installCss = $true }
        "3" { $installAutoconfig = $true }
        "4" {
            Write-Host "Operation cancelled." -ForegroundColor Yellow
            exit
        }
    }
} elseif ($menuChoice -eq "2") {
    Write-Host "`n----------------------------------------------------------" -ForegroundColor Cyan
    Write-Host " Select what to uninstall:" -ForegroundColor Yellow
    Write-Host "  1. Uninstall All (CSS & user.js + fx-autoconfig & Second Sidebar)" -ForegroundColor Gray
    Write-Host "  2. Uninstall CSS & user.js only" -ForegroundColor Gray
    Write-Host "  3. Uninstall fx-autoconfig & Second Sidebar only" -ForegroundColor Gray
    Write-Host "  4. Cancel" -ForegroundColor Gray
    Write-Host "----------------------------------------------------------" -ForegroundColor Cyan

    $subChoice = $null
    while ($subChoice -notmatch "^[1-4]$") {
        $subChoice = Read-Host "Enter your choice (1-4)"
    }

    switch ($subChoice) {
        "1" { $uninstallCss = $true; $uninstallAutoconfig = $true }
        "2" { $uninstallCss = $true }
        "3" { $uninstallAutoconfig = $true }
        "4" {
            Write-Host "Operation cancelled." -ForegroundColor Yellow
            exit
        }
    }
}

$needFfDir = ($installAutoconfig -or $uninstallAutoconfig)

# Warn user if Firefox is open
Check-FirefoxRunning

# Detect installation folder (only required when modifying fx-autoconfig)
$ffDir = Find-FirefoxInstallDirAuto
if ($ffDir) {
    $ffDir = $ffDir.TrimEnd('\')
}

if ($needFfDir) {
    $ffDir = Get-FirefoxInstallDir -ffDir $ffDir
    $ffDir = $ffDir.TrimEnd('\')

    # Check Admin permissions only when writing/deleting in $ffDir requires it
    $isAdmin = ([Security.Principal.WindowsPrincipal][Security.Principal.WindowsIdentity]::GetCurrent()).IsInRole([Security.Principal.WindowsBuiltInRole]::Administrator)
    if (-not $isAdmin -and -not (Test-WritePermission $ffDir)) {
        Write-Host "`n[INFO] Write access to Firefox installation directory ($ffDir) is protected." -ForegroundColor Yellow
        Write-Host "Self-elevating to Administrator..." -ForegroundColor Yellow
        Start-Sleep -Seconds 1

        $psArgs = "-NoProfile -ExecutionPolicy Bypass"
        if ($PSCommandPath) {
            $psArgs += " -File `"$PSCommandPath`""
        } else {
            # Running via iex
            $psArgs += " -Command `"irm https://raw.githubusercontent.com/nhattVim/firefox/refs/heads/main/install.ps1 | iex`""
        }
        Start-Process powershell -ArgumentList $psArgs -Verb RunAs
        exit
    }
}

# Detect and choose profile
$profiles = Get-FirefoxProfiles -ffDir $ffDir
if ($profiles.Count -eq 0) {
    Write-Host "[WARNING] No Firefox profiles discovered automatically." -ForegroundColor Yellow
    $profileDir = Read-Host "Please enter your profile path manually"
    $profileDir = $profileDir.Trim('"').Trim("'").TrimEnd('\')
    if (-not (Test-Path $profileDir)) {
        throw "Specified profile folder does not exist: $profileDir"
    }
} else {
    $profileDir = Choose-Profile -profiles $profiles
    $profileDir = $profileDir.TrimEnd('\')
}

$chromeDir = Join-Path -Path $profileDir -ChildPath "chrome"

# ------------------------------------------------------------------------------
# OPTION 1: INSTALL CUSTOMIZATIONS
# ------------------------------------------------------------------------------
if ($menuChoice -eq "1") {
    Write-Host "`n==========================================================" -ForegroundColor Cyan
    Write-Host "               PERFORMING INSTALLATION...                 " -ForegroundColor Cyan
    Write-Host "==========================================================" -ForegroundColor Cyan

    if (-not (Test-Path $chromeDir)) {
        New-Item -ItemType Directory -Path $chromeDir | Out-Null
    }

    $tempDir = Join-Path -Path $chromeDir -ChildPath "temp_install"
    if (Test-Path $tempDir) {
        Remove-Item -Path $tempDir -Recurse -Force
    }
    New-Item -ItemType Directory -Path $tempDir | Out-Null

    $totalSteps = 1 # Cleanup & cache clear
    if ($installAutoconfig) { $totalSteps += 2 } # fx-autoconfig + firefox-second-sidebar
    if ($installCss) { $totalSteps += 1 } # custom chrome & user.js
    $currentStep = 0

    # Download & Deploy fx-autoconfig + firefox-second-sidebar (if selected)
    if ($installAutoconfig) {
        $currentStep++
        Write-Host "`n[$currentStep/$totalSteps] Installing AutoConfig script loader (fx-autoconfig)..." -ForegroundColor Yellow
        $autoconfigZip = Join-Path -Path $tempDir -ChildPath "autoconfig.zip"
        $autoconfigExtract = Join-Path -Path $tempDir -ChildPath "autoconfig_extracted"

        try {
            Download-GitHubRepo -repoUrl "https://github.com/MrOtherGuy/fx-autoconfig" -outFile $autoconfigZip
            Expand-Archive -Path $autoconfigZip -DestinationPath $autoconfigExtract -Force
        } catch {
            Remove-Item -Path $tempDir -Recurse -Force
            throw "Failed to download or extract fx-autoconfig: $_"
        }

        $extractedRoot = Get-ChildItem -Path $autoconfigExtract -Directory | Select-Object -First 1
        $extractedPath = $extractedRoot.FullName

        Copy-Item -Path "$extractedPath\program\config.js" -Destination "$ffDir\config.js" -Force

        $prefDestDir = "$ffDir\defaults\pref"
        if (-not (Test-Path $prefDestDir)) {
            New-Item -ItemType Directory -Path $prefDestDir | Out-Null
        }
        Copy-Item -Path "$extractedPath\program\defaults\pref\config-prefs.js" -Destination "$prefDestDir\config-prefs.js" -Force

        $utilsDestDir = Join-Path -Path $chromeDir -ChildPath "utils"
        if (-not (Test-Path $utilsDestDir)) {
            New-Item -ItemType Directory -Path $utilsDestDir | Out-Null
        }
        Copy-Item -Path "$extractedPath\profile\chrome\utils\*" -Destination $utilsDestDir -Recurse -Force
        Write-Host "    -> Installed AutoConfig loader successfully." -ForegroundColor Green

        $currentStep++
        Write-Host "`n[$currentStep/$totalSteps] Installing firefox-second-sidebar..." -ForegroundColor Yellow
        $sidebarZip = Join-Path -Path $tempDir -ChildPath "sidebar.zip"
        $sidebarExtract = Join-Path -Path $tempDir -ChildPath "sidebar_extracted"

        try {
            Download-GitHubRepo -repoUrl "https://github.com/aminought/firefox-second-sidebar" -outFile $sidebarZip
            Expand-Archive -Path $sidebarZip -DestinationPath $sidebarExtract -Force
        } catch {
            Remove-Item -Path $tempDir -Recurse -Force
            throw "Failed to download or extract firefox-second-sidebar: $_"
        }

        $sidebarRoot = Get-ChildItem -Path $sidebarExtract -Directory | Select-Object -First 1
        $sidebarSrcPath = Join-Path -Path $sidebarRoot.FullName -ChildPath "src"

        $jsDestDir = Join-Path -Path $chromeDir -ChildPath "JS"
        if (-not (Test-Path $jsDestDir)) {
            New-Item -ItemType Directory -Path $jsDestDir | Out-Null
        }

        Copy-Item -Path "$sidebarSrcPath\second_sidebar.uc.mjs" -Destination "$jsDestDir\second_sidebar.uc.mjs" -Force
        Copy-Item -Path "$sidebarSrcPath\second_sidebar" -Destination $jsDestDir -Recurse -Force
        Write-Host "    -> Installed firefox-second-sidebar into chrome\JS\ successfully." -ForegroundColor Green
    }

    # Download & Deploy custom CSS and user.js (if selected)
    if ($installCss) {
        $currentStep++
        Write-Host "`n[$currentStep/$totalSteps] Fetching custom CSS chrome and user.js from nhattVim/firefox..." -ForegroundColor Yellow
        $nhattZip = Join-Path -Path $tempDir -ChildPath "nhatt.zip"
        $nhattExtract = Join-Path -Path $tempDir -ChildPath "nhatt_extracted"

        try {
            Download-GitHubRepo -repoUrl "https://github.com/nhattVim/firefox" -outFile $nhattZip
            Expand-Archive -Path $nhattZip -DestinationPath $nhattExtract -Force
        } catch {
            Remove-Item -Path $tempDir -Recurse -Force
            throw "Failed to download or extract from nhattVim/firefox: $_"
        }

        $nhattRoot = Get-ChildItem -Path $nhattExtract -Directory | Select-Object -First 1
        $nhattPath = $nhattRoot.FullName

        if (Test-Path "$nhattPath\src\user.js") {
            Copy-Item -Path "$nhattPath\src\user.js" -Destination "$profileDir\user.js" -Force
            Write-Host "    -> Deployed user.js to profile root folder." -ForegroundColor Green
        }

        if (Test-Path "$nhattPath\chrome") {
            Copy-Item -Path "$nhattPath\chrome\*" -Destination $chromeDir -Recurse -Force
            Write-Host "    -> Merged custom CSS chrome files into profile chrome directory." -ForegroundColor Green
        }
    }

    # Cleanup & Cache Clear
    $currentStep++
    Write-Host "`n[$currentStep/$totalSteps] Cleaning up temporary files and clearing startup cache..." -ForegroundColor Yellow
    Remove-Item -Path $tempDir -Recurse -Force
    Write-Host "    -> Cleaned up temp workspace." -ForegroundColor Green

    $startupCache = Join-Path $profileDir "startupCache"
    if (Test-Path $startupCache) {
        Remove-Item $startupCache -Recurse -Force -ErrorAction SilentlyContinue
        Write-Host "    -> Cleared Firefox startup cache automatically." -ForegroundColor Green
    }

    # SUCCESS MESSAGE
    Write-Host "`n==========================================================" -ForegroundColor Cyan
    Write-Host "            INSTALLATION COMPLETED SUCCESSFULLY!          " -ForegroundColor Green
    Write-Host "==========================================================" -ForegroundColor Cyan
    Write-Host "Next steps to activate your customizations:" -ForegroundColor Yellow
    Write-Host "1. Launch Firefox."
    if ($installAutoconfig) {
        Write-Host "2. Your persistent custom sidebar will be active immediately!"
        Write-Host "3. Click the '+' button in the sidebar dock to add Zalo, Messenger, etc."
    }
    if ($installCss) {
        Write-Host "-> Custom CSS styles and user.js settings have been applied."
    }
    Write-Host "==========================================================" -ForegroundColor Cyan

    if ($installCss) {
        $themeUrl = "https://addons.mozilla.org/en-US/firefox/addon/dark-nivgvrv/"
        Write-Host "Recommended Dark theme add-on:" -ForegroundColor Yellow
        Write-Host "  $themeUrl" -ForegroundColor Gray
        $openTheme = Read-Host "Open Firefox to install this Dark theme now? (y/N)"
        if ($openTheme -match "^[yY]") {
            $ffExe = if ($ffDir -and (Test-Path "$ffDir\firefox.exe")) { "$ffDir\firefox.exe" } else { $null }
            if ($ffExe) {
                Start-Process -FilePath $ffExe -ArgumentList @("-profile", "`"$profileDir`"", "`"$themeUrl`"")
            } else {
                Start-Process $themeUrl
            }
        }
    }
}

# ------------------------------------------------------------------------------
# OPTION 2: UNINSTALL CUSTOMIZATIONS
# ------------------------------------------------------------------------------
elseif ($menuChoice -eq "2") {
    Write-Host "`n==========================================================" -ForegroundColor Cyan
    Write-Host "              PERFORMING UNINSTALLATION...                " -ForegroundColor Cyan
    Write-Host "==========================================================" -ForegroundColor Cyan

    $totalSteps = 1 # Finalizing & cache clear
    if ($uninstallAutoconfig) { $totalSteps += 1 }
    if ($uninstallCss) { $totalSteps += 1 }
    $currentStep = 0

    # 1. Remove fx-autoconfig & Second Sidebar files (if selected)
    if ($uninstallAutoconfig) {
        $currentStep++
        Write-Host "`n[$currentStep/$totalSteps] Removing fx-autoconfig & Second Sidebar files..." -ForegroundColor Yellow

        $filesToRemove = @(
            "$ffDir\config.js",
            "$ffDir\defaults\pref\config-prefs.js"
        )
        foreach ($file in $filesToRemove) {
            if (Test-Path $file) {
                Remove-Item -Path $file -Force
                Write-Host "    -> Removed: $file" -ForegroundColor Gray
            }
        }

        $utilsDir = Join-Path -Path $chromeDir -ChildPath "utils"
        if (Test-Path $utilsDir) {
            Remove-Item -Path $utilsDir -Recurse -Force
            Write-Host "    -> Removed: $utilsDir" -ForegroundColor Gray
        }

        $jsDir = Join-Path -Path $chromeDir -ChildPath "JS"
        if (Test-Path $jsDir) {
            $jsFilesToRemove = @(
                "second_sidebar.uc.mjs"
            )
            foreach ($file in $jsFilesToRemove) {
                $filePath = Join-Path -Path $jsDir -ChildPath $file
                if (Test-Path $filePath) {
                    Remove-Item -Path $filePath -Force
                    Write-Host "    -> Removed: $filePath" -ForegroundColor Gray
                }
            }

            $sidebarDir = Join-Path -Path $jsDir -ChildPath "second_sidebar"
            if (Test-Path $sidebarDir) {
                Remove-Item -Path $sidebarDir -Recurse -Force
                Write-Host "    -> Removed: $sidebarDir" -ForegroundColor Gray
            }

            $jsContents = Get-ChildItem -Path $jsDir
            if ($null -eq $jsContents -or $jsContents.Count -eq 0) {
                Remove-Item -Path $jsDir -Force
                Write-Host "    -> Removed empty JS folder: $jsDir" -ForegroundColor Gray
            }
        }
    }

    # 2. Remove custom CSS & user.js files (if selected)
    if ($uninstallCss) {
        $currentStep++
        Write-Host "`n[$currentStep/$totalSteps] Removing custom CSS & user.js files..." -ForegroundColor Yellow

        $userJsFile = "$profileDir\user.js"
        if (Test-Path $userJsFile) {
            Remove-Item -Path $userJsFile -Force
            Write-Host "    -> Removed: $userJsFile" -ForegroundColor Gray
        }

        $componentsDir = Join-Path -Path $chromeDir -ChildPath "components"
        if (Test-Path $componentsDir) {
            Remove-Item -Path $componentsDir -Recurse -Force
            Write-Host "    -> Removed: $componentsDir" -ForegroundColor Gray
        }

        $iconsDir = Join-Path -Path $chromeDir -ChildPath "icons"
        if (Test-Path $iconsDir) {
            Remove-Item -Path $iconsDir -Recurse -Force
            Write-Host "    -> Removed: $iconsDir" -ForegroundColor Gray
        }

        $imgsDir = Join-Path -Path $chromeDir -ChildPath "imgs"
        if (Test-Path $imgsDir) {
            Remove-Item -Path $imgsDir -Recurse -Force
            Write-Host "    -> Removed: $imgsDir" -ForegroundColor Gray
        }

        $userChromeFile = Join-Path -Path $chromeDir -ChildPath "userChrome.css"
        if (Test-Path $userChromeFile) {
            Remove-Item -Path $userChromeFile -Force
            Write-Host "    -> Removed: $userChromeFile" -ForegroundColor Gray
        }
        $userContentFile = Join-Path -Path $chromeDir -ChildPath "userContent.css"
        if (Test-Path $userContentFile) {
            Remove-Item -Path $userContentFile -Force
            Write-Host "    -> Removed: $userContentFile" -ForegroundColor Gray
        }
    }

    # 3. Clear startup cache automatically
    $currentStep++
    Write-Host "`n[$currentStep/$totalSteps] Finalizing uninstallation..." -ForegroundColor Yellow
    $startupCache = Join-Path $profileDir "startupCache"
    if (Test-Path $startupCache) {
        Remove-Item $startupCache -Recurse -Force -ErrorAction SilentlyContinue
        Write-Host "    -> Cleared Firefox startup cache automatically." -ForegroundColor Green
    }
    Write-Host "    -> Selected customizations successfully removed." -ForegroundColor Green

    # SUCCESS MESSAGE
    Write-Host "`n==========================================================" -ForegroundColor Cyan
    Write-Host "           UNINSTALLATION COMPLETED SUCCESSFULLY!         " -ForegroundColor Green
    Write-Host "==========================================================" -ForegroundColor Cyan
    Write-Host "To apply changes:" -ForegroundColor Yellow
    Write-Host "1. Launch Firefox."
    if ($uninstallAutoconfig -and $uninstallCss) {
        Write-Host "2. Firefox is completely clean and restored to its original state."
    } elseif ($uninstallAutoconfig) {
        Write-Host "2. fx-autoconfig & Second Sidebar have been removed (CSS & user.js kept)."
    } elseif ($uninstallCss) {
        Write-Host "2. Custom CSS & user.js have been removed (fx-autoconfig & Second Sidebar kept)."
    }
    Write-Host "==========================================================" -ForegroundColor Cyan
}
