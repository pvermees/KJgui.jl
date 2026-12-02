<#
.SYNOPSIS
    KJgui desktop installer (Windows).

.DESCRIPTION
    Downloads the prebuilt release bundle (Julia, KJ, KJgui and their compiled
    caches in one relocatable folder), installs it under %LOCALAPPDATA% (no
    admin), puts a `kjgui` command on the user PATH, adds a Start Menu entry and
    starts the app. Re-run any time to update; it skips the download when you
    are already on the newest release.

    The app's Julia depot cache lives under %LOCALAPPDATA%\KJgui and is never
    touched by install/update/uninstall.

    Run it with:
        irm https://raw.githubusercontent.com/pvermees/KJgui.jl/main/install.ps1 | iex

    When piped through `iex`, options are taken from environment variables
    (the -Parameters only bind when you run the saved .ps1 directly):
        $env:KJGUI_RELEASE    release tag to install, or "latest" (default)
        $env:KJGUI_TARBALL    install a local *.tar.gz instead of downloading
        $env:KJGUI_NORUN=1    install/update only; do not start afterwards
        $env:KJGUI_FORCE=1    reinstall even if already up to date
        $env:KJGUI_UNINSTALL=1  remove the app, command and Start Menu entry

.PARAMETER NoRun
    Install/update only; do not start the app afterwards.
.PARAMETER Force
    Reinstall even if already on the latest version.
.PARAMETER Uninstall
    Remove the app, command and Start Menu entry (the depot cache is left intact).
#>
[CmdletBinding()]
param(
    [switch] $NoRun,
    [switch] $Force,
    [switch] $Uninstall
)

$ErrorActionPreference = 'Stop'
Set-StrictMode -Version Latest

# Piped through `iex`, param() switches don't bind; honour env fallbacks too.
if ($env:KJGUI_NORUN)     { $NoRun     = $true }
if ($env:KJGUI_FORCE)     { $Force     = $true }
if ($env:KJGUI_UNINSTALL) { $Uninstall = $true }

$Repo    = if ($env:KJGUI_REPO)    { $env:KJGUI_REPO }    else { 'pvermees/KJgui.jl' }
$Release = if ($env:KJGUI_RELEASE) { $env:KJGUI_RELEASE } else { 'latest' }

$AppName = 'kjgui'               # launcher inside the bundle (.bat) = command on PATH

$DataHome = $env:LOCALAPPDATA
# The install dir is DISTINCT from the app's depot cache (%LOCALAPPDATA%\KJgui),
# so replacing the app never throws that cache away.
$Prefix   = Join-Path $DataHome 'KJgui-app'
$BinDir   = Join-Path $DataHome 'KJgui-bin'
$Launcher = Join-Path $Prefix "bin\$AppName.bat"
$RelMark  = Join-Path $Prefix '.release'
$Shim     = Join-Path $BinDir "$AppName.cmd"
$Shortcut = Join-Path $env:APPDATA 'Microsoft\Windows\Start Menu\Programs\KJgui.lnk'

function Info($m) { Write-Host "==> $m" -ForegroundColor Cyan }
function Warn($m) { Write-Host "warning: $m" -ForegroundColor Yellow }
# `throw`, not `exit`: piped through `iex`, `exit` would close the user's
# PowerShell window before they can read the message.
function Die($m)  { throw "KJgui installer: $m" }

# Remove-Item in Windows PowerShell 5.1 fails on paths over 260 characters,
# which the bundle's deepest files come close to; rd with \\?\ does not. rd
# carries on past files it can't delete, so check that the folder is gone:
# an update must not move the new app into the remains of the old one.
function Remove-Tree($path) {
    if (-not (Test-Path -LiteralPath $path)) { return }
    cmd /c rd /s /q "\\?\$path"
    if (Test-Path -LiteralPath $path) {
        Die "could not remove $path completely. Close KJgui if it is running, then run this again."
    }
}

# Windows can't delete the files of a running program: stop before touching
# the install instead of leaving half of it behind.
function Assert-NotRunning {
    $running = @(Get-Process -ErrorAction SilentlyContinue |
        Where-Object { $_.Path -and $_.Path.StartsWith("$Prefix\", [StringComparison]::OrdinalIgnoreCase) })
    if ($running.Count -gt 0) {
        Die "KJgui is running (process $($running.Id -join ', ')). Close its window, then run this again."
    }
}

# ── Uninstall ─────────────────────────────────────────────────────────────────
if ($Uninstall) {
    Assert-NotRunning
    Info "Removing KJgui from $Prefix"
    Remove-Tree $Prefix
    Remove-Item -Force -ErrorAction SilentlyContinue $Shim, $Shortcut
    Write-Host "Done. (The depot cache under $DataHome\KJgui was left intact.)"
    return
}

# ── Platform detection ────────────────────────────────────────────────────────
$archRaw = $env:PROCESSOR_ARCHITECTURE
switch ($archRaw) {
    'AMD64' { $arch = 'x86_64' }
    'x86'   { $arch = 'x86_64' }   # 32-bit shell on a 64-bit OS
    default { Die "unsupported architecture: $archRaw (only x86_64 Windows bundles are published)" }
}
$asset = "kjgui-windows-$arch.tar.gz"

if (-not (Get-Command tar.exe -ErrorAction SilentlyContinue)) {
    Die "tar.exe not found. Windows 10 (1803+) and 11 ship it; otherwise install it and re-run."
}

# Resolve the newest release tag via the GitHub API (tokenless, version-free).
function Resolve-LatestTag {
    try {
        $r = Invoke-RestMethod -UseBasicParsing -Headers @{ 'User-Agent' = 'kjgui-installer' } `
             -Uri "https://api.github.com/repos/$Repo/releases/latest"
        return $r.tag_name
    } catch { return $null }
}

# ── Resolve target version + URL ──────────────────────────────────────────────
if ($env:KJGUI_TARBALL) {
    $targetTag = 'local'
} elseif ($Release -eq 'latest') {
    $targetTag = Resolve-LatestTag
    $url = "https://github.com/$Repo/releases/latest/download/$asset"
} else {
    $targetTag = $Release
    $url = "https://github.com/$Repo/releases/download/$Release/$asset"
}

# ── Already up to date? ───────────────────────────────────────────────────────
$installedTag = if (Test-Path $RelMark) { (Get-Content $RelMark -Raw).Trim() } else { '' }

if (-not $Force -and (Test-Path $Launcher) -and $targetTag -and $targetTag -ne 'local' -and $installedTag -eq $targetTag) {
    Info "KJgui $installedTag is already up to date."
} else {
    Assert-NotRunning
    # Unpacked next to the install dir, without the archive's top folder: the
    # staged paths are only 4 characters longer than the installed ones.
    $stage   = "$Prefix.new"
    $tarball = Join-Path $DataHome 'kjgui-download.tar.gz'
    Remove-Tree $stage
    Remove-Item -Force -ErrorAction SilentlyContinue $tarball

    try {
        if ($env:KJGUI_TARBALL) {
            Info "Using local bundle: $($env:KJGUI_TARBALL)"
            if (-not (Test-Path $env:KJGUI_TARBALL)) { Die "no such file: $($env:KJGUI_TARBALL)" }
            Copy-Item $env:KJGUI_TARBALL $tarball
        } else {
            if ($installedTag) {
                Info "Updating KJgui $installedTag -> $targetTag (windows-$arch)"
            } else {
                Info "Downloading KJgui $targetTag (windows-$arch)"
            }
            # curl.exe ships with Windows 10 (1803+) like tar.exe. Windows
            # PowerShell's Invoke-WebRequest with its progress bar takes ~8x
            # longer for the bundle.
            if (Get-Command curl.exe -ErrorAction SilentlyContinue) {
                curl.exe -fL --progress-bar -o $tarball $url
                if ($LASTEXITCODE -ne 0) { Die "download failed: $url" }
            } else {
                $ProgressPreference = 'SilentlyContinue'
                Invoke-WebRequest -UseBasicParsing -Uri $url -OutFile $tarball
            }
        }

        Info "Extracting"
        New-Item -ItemType Directory -Force -Path $stage | Out-Null
        tar.exe -xzf $tarball -C $stage --strip-components=1
        if ($LASTEXITCODE -ne 0) { Die "extraction failed (corrupt download?)" }
        if (-not (Test-Path (Join-Path $stage "bin\$AppName.bat"))) {
            Die "bundle is missing bin\$AppName.bat, aborting"
        }

        Info "Installing to $Prefix"
        Set-Content -Path (Join-Path $stage '.release') -Value $targetTag -NoNewline
        Remove-Tree $Prefix
        Move-Item $stage $Prefix
    }
    finally {
        Remove-Tree $stage
        Remove-Item -Force -ErrorAction SilentlyContinue $tarball
    }

    # ── Command on PATH ───────────────────────────────────────────────────────
    New-Item -ItemType Directory -Force -Path $BinDir | Out-Null
    Set-Content -Path $Shim -Value "@echo off`r`n`"$Launcher`" %*`r`n" -Encoding ascii

    # ── Start Menu entry ──────────────────────────────────────────────────────
    try {
        $lnk = (New-Object -ComObject WScript.Shell).CreateShortcut($Shortcut)
        $lnk.TargetPath = $Launcher
        $lnk.WorkingDirectory = $env:USERPROFILE
        $lnk.Description = 'KJgui: LA-ICP-MS data reduction'
        $lnk.Save()
    } catch { Warn "could not create the Start Menu entry: $_" }

    Info "Installed KJgui $targetTag, command: $AppName"
}

# ── Ensure BinDir is on the user PATH for future shells ────────────────────────
$userPath = [Environment]::GetEnvironmentVariable('Path', 'User')
if (-not $userPath) { $userPath = '' }
if (($userPath -split ';') -notcontains $BinDir) {
    $newPath = if ($userPath) { "$userPath;$BinDir" } else { $BinDir }
    [Environment]::SetEnvironmentVariable('Path', $newPath, 'User')
    Warn "added $BinDir to your user PATH; open a new terminal to use '$AppName'."
}
# Make it usable in THIS session too.
if (($env:Path -split ';') -notcontains $BinDir) { $env:Path = "$env:Path;$BinDir" }

# ── Launch ────────────────────────────────────────────────────────────────────
if (-not $NoRun) {
    Info "Starting KJgui (close its window to quit)."
    & $Launcher
} else {
    Write-Host ""
    Write-Host "Start it any time with:  $AppName [data folder]"
}
