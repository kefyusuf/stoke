<#
.SYNOPSIS
    Windows-side bootstrap for stoke: WSL2, a distro, and .wslconfig.

.DESCRIPTION
    - Installs WSL2 (without a distro) if missing, then installs $Distro.
    - Writes %UserProfile%\.wslconfig from the given limits (backs up an existing file).
    - Shuts WSL down so the new limits apply at next start.
    Run from an *administrator* PowerShell. Reboot if WSL installation asks for one.
    Kit-wide mutation policy: -DryRun previews every change without applying;
    -Yes skips the consent prompt for unattended runs.

.EXAMPLE
    ./setup/setup-wsl.ps1
    ./setup/setup-wsl.ps1 -DryRun
    ./setup/setup-wsl.ps1 -Yes -Distro Ubuntu-22.04 -MemoryGB 8 -Processors 6
#>

#Requires -Version 5.1

[CmdletBinding()]
param(
    [Parameter()]
    [ValidateNotNullOrEmpty()]
    [string]$Distro = "Ubuntu-22.04",

    [Parameter()]
    [ValidateRange(1, 512)]
    [int]$MemoryGB = 6,

    [Parameter()]
    [ValidateRange(1, 128)]
    [int]$Processors = 4,

    [Parameter()]
    [ValidateRange(0, 256)]
    [int]$SwapGB = 2,

    [Parameter()]
    [ValidateNotNullOrEmpty()]
    [string]$WslConfigPath = "$env:USERPROFILE\.wslconfig",

    [Parameter()]
    [switch]$SkipWslConfig,

    [Parameter()]
    [switch]$DryRun,

    [Parameter()]
    [switch]$Yes
)

Set-StrictMode -Version Latest
$ErrorActionPreference = "Stop"

# --- admin check -------------------------------------------------------------
if (-not $DryRun) {
    $principal = New-Object Security.Principal.WindowsPrincipal([Security.Principal.WindowsIdentity]::GetCurrent())
    if (-not $principal.IsInRole([Security.Principal.WindowsBuiltInRole]::Administrator)) {
        throw "Please run from an administrator PowerShell (WSL feature installation needs elevation)."
    }
}

# --- consent (kit-wide mutation policy) ----------------------------------------
$plan = "Plan: WSL2 bootstrap - Windows features, distro '$Distro', $WslConfigPath (backed up if present)."
if ($DryRun) {
    Write-Host "DRY-RUN: no changes will be made." -ForegroundColor Yellow
    Write-Host $plan
} else {
    Write-Host $plan -ForegroundColor Cyan
    if (-not $Yes) {
        $answer = Read-Host -Prompt "Proceed? [y/N]"
        if ($answer -notmatch '^[yY]') {
            throw "Aborted - no changes were made. Unattended: -Yes. Preview: -DryRun."
        }
    }
}

# --- WSL presence ------------------------------------------------------------
# Windows ships an inbox wsl.exe stub even when the WSL feature is not enabled,
# so check `wsl --status` exit code rather than Get-Command alone.
$wslCmd = Get-Command -Name wsl -ErrorAction SilentlyContinue
$wslInstalled = $false
if ($wslCmd) {
    $prevStatusEap = $ErrorActionPreference
    try {
        $ErrorActionPreference = "Continue"
        & wsl --status *>$null
        $wslInstalled = ($LASTEXITCODE -eq 0)
    } finally {
        $ErrorActionPreference = $prevStatusEap
    }
}

if (-not $wslInstalled) {
    if ($DryRun) {
        Write-Host "[DRY-RUN] wsl --install --no-distribution (reboot would be required before distro setup)" -ForegroundColor Yellow
    } else {
        Write-Host "WSL not active - installing WSL2 (no distro yet)..." -ForegroundColor Cyan
        & wsl --install --no-distribution
        if ($LASTEXITCODE -ne 0) { throw "wsl --install failed. A reboot is likely required - reboot and re-run this script." }
        Write-Warning "WSL was installed. REBOOT Windows, then re-run this script to install '$Distro' and write $WslConfigPath."
        return
    }
} else {
    Write-Host "WSL already installed." -ForegroundColor Green
}

# --- distro ------------------------------------------------------------------
# wsl -l -q outputs UTF-16 on some builds -> strip null chars defensively.
# With EAP=Stop, 2>$null leaks native stderr into captured output - relax EAP
# for the capture only (stdout must survive; *>$null would swallow it too).
$needsShutdown = $false
$installed = $null
if ($wslInstalled) {
    $prevListEap = $ErrorActionPreference
    try {
        $ErrorActionPreference = "Continue"
        $distros = @((& wsl -l -q) 2>$null | ForEach-Object { ($_ -replace "\x00", "").Trim() } | Where-Object { $_ })
    } finally {
        $ErrorActionPreference = $prevListEap
    }
    $installed = $distros | Where-Object { $_ -eq $Distro }
}

if (-not $installed) {
    $needsShutdown = $true
    if ($DryRun) {
        Write-Host "[DRY-RUN] wsl --install -d $Distro --no-launch" -ForegroundColor Yellow
    } else {
        Write-Host "Installing distro '$Distro' (no launch)..." -ForegroundColor Cyan
        & wsl --install -d $Distro --no-launch
        if ($LASTEXITCODE -ne 0) {
            Write-Host "Available distros:" -ForegroundColor Yellow
            & wsl --list --online
            throw "wsl --install -d $Distro failed. Pick a distro from the list above."
        }
    }
} else {
    Write-Host "Distro '$Distro' already installed." -ForegroundColor Green
}

# --- .wslconfig ---------------------------------------------------------------
if ($SkipWslConfig) {
    Write-Host "Skipping .wslconfig (-SkipWslConfig)." -ForegroundColor Yellow
} elseif ($DryRun) {
    $needsShutdown = $true
    Write-Host "[DRY-RUN] would back up (if present) and write $WslConfigPath (memory=${MemoryGB}GB, processors=$Processors, swap=${SwapGB}GB, autoMemoryReclaim=gradual, sparseVhd=true)" -ForegroundColor Yellow
} else {
    $needsShutdown = $true
    if (Test-Path -LiteralPath $WslConfigPath) {
        $stamp = Get-Date -Format 'yyyyMMdd-HHmmss-fff'
        $backup = "$WslConfigPath.bak.$stamp"
        $suffix = 1
        while (Test-Path -LiteralPath $backup) {
            $backup = "$WslConfigPath.bak.$stamp-$suffix"
            $suffix++
        }
        Copy-Item -LiteralPath $WslConfigPath -Destination $backup
        Write-Host "Existing .wslconfig backed up to $backup" -ForegroundColor Yellow
    }

    $content = @"
[wsl2]
# Hard cap for the WSL2 utility VM (Task Manager shows it as "VMMEM").
# Rule of thumb: 1/3 - 1/2 of host RAM. See setup/.wslconfig.template for notes.
memory=${MemoryGB}GB
processors=$Processors
swap=${SwapGB}GB

[experimental]
# Return idle cached memory to Windows (WSL 2.0+).
autoMemoryReclaim=gradual
# Shrink the ext4 virtual disk after deletions (WSL 2.0+).
sparseVhd=true
"@
    Set-Content -LiteralPath $WslConfigPath -Value $content -Encoding ASCII
    Write-Host "Wrote $WslConfigPath" -ForegroundColor Green
}

# --- apply --------------------------------------------------------------------
if (-not $needsShutdown) {
    Write-Host "No WSL config or distro changes requiring restart - skipping wsl --shutdown." -ForegroundColor Green
} elseif ($DryRun) {
    Write-Host "[DRY-RUN] wsl --shutdown (to apply settings at next start)" -ForegroundColor Yellow
} else {
    Write-Host "Shutting down WSL so settings apply at next start..." -ForegroundColor Cyan
    & wsl --shutdown *>$null
    if ($LASTEXITCODE -ne 0) {
        Write-Warning "wsl --shutdown returned exit code $LASTEXITCODE."
    }
}

if ($DryRun) {
    Write-Host "DRY-RUN complete - nothing was changed." -ForegroundColor Yellow
    return
}

Write-Host ""
Write-Host "Done. Next steps:" -ForegroundColor Green
Write-Host "  1. Open the '$Distro' terminal (Start menu or: wsl -d $Distro)"
Write-Host "  2. Clone this repo INSIDE the distro (e.g. ~/work/stoke), NOT under /mnt/c"
Write-Host "  3. ./setup/setup-engine.sh"
