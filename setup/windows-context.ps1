<#
.SYNOPSIS
    Bridge the kit's WSL2 engine to Windows-side tools: PowerShell docker CLI,
    VS Code Docker panel, Visual Studio, any Windows IDE.

.DESCRIPTION
    The kit's engine runs inside the distro; Windows-side docker CLI (Desktop's
    binary is fine - a context is client-side) talks to it over a LOOPBACK-ONLY
    TCP listener:
      1. systemd drop-in adds -H tcp://127.0.0.1:2375 to dockerd (inside the
         distro, as root)
      2. docker context 'kit-wsl' on Windows points at tcp://127.0.0.1:2375
      3. usage: docker --context kit-wsl ps  |  $env:DOCKER_HOST=...  | VS Code
         settings: "docker.host": "tcp://127.0.0.1:2375"

    SECURITY: the listener binds 127.0.0.1 ONLY and is UNAUTHENTICATED. Any
    process that can reach the distro's loopback - including Windows processes
    via WSL localhost forwarding - gets full daemon access. That is BROADER
    than docker-group membership (which is per-user). Opt-in by design: prefer
    in-WSL docker or your IDE's WSL integration when you don't need
    Windows-native tools. Never expose it on 0.0.0.0; never forward it across
    machines.

    Kit mutation policy: -DryRun previews, -Yes unattended, -Undo reverses
    everything (drop-in + context).

.EXAMPLE
    ./setup/windows-context.ps1 -DryRun
    ./setup/windows-context.ps1                    # asks [y/N]
    ./setup/windows-context.ps1 -Yes -SetDefault
    ./setup/windows-context.ps1 -Undo
#>

#Requires -Version 5.1

[CmdletBinding(DefaultParameterSetName = 'Bridge')]
param(
    [Parameter()]
    [ValidatePattern('^[A-Za-z0-9][A-Za-z0-9._-]*$')]
    [string]$Distro = "Ubuntu-22.04",

    [Parameter(ParameterSetName = 'Bridge')]
    [switch]$SetDefault,

    [Parameter(ParameterSetName = 'Undo', Mandatory = $true)]
    [switch]$Undo,

    [Parameter()]
    [switch]$DryRun,

    [Parameter()]
    [switch]$Yes
)

Set-StrictMode -Version Latest
$ErrorActionPreference = "Stop"

$DropInDir = "/etc/systemd/system/docker.service.d"
$DropInFile = "$DropInDir/kit-tcp.conf"
$Port = 2375

# --- distro presence -------------------------------------------------------------

# With EAP=Stop, 2>$null leaks native stderr into captured output - relax EAP
# for the capture only (stdout must survive; *>$null would swallow it too).
$prevEap = $ErrorActionPreference
try {
    $ErrorActionPreference = "Continue"
    $distros = @((& wsl -l -q) 2>$null | ForEach-Object { ($_ -replace "\x00", "").Trim() } | Where-Object { $_ })
} finally {
    $ErrorActionPreference = $prevEap
}
if ($distros -notcontains $Distro) {
    throw "WSL distro '$Distro' not found (installed: $($distros -join ', '))."
}

# --- plan + consent ----------------------------------------------------------------

$defaultNote = if ($SetDefault) { "`n  - set Windows docker context 'kit-wsl' as default (-SetDefault)" } else { "" }
$plan = @"
Bridge plan (distro: $Distro):
  - verify /etc/docker/daemon.json has no conflicting "hosts" entry
  - systemd drop-in $DropInFile adds dockerd listener: tcp://127.0.0.1:$Port
  - restart docker inside the distro and verify daemon version response
  - Windows docker context 'kit-wsl' -> tcp://127.0.0.1:$Port$defaultNote

SECURITY WARNING: tcp://127.0.0.1:$Port is UNAUTHENTICATED and ROOT-EQUIVALENT.
  Any local Windows process (or browser DNS rebinding / SSRF reaching loopback)
  gains full root-level access to the Docker daemon. Prefer in-WSL tools when
  possible; revert anytime with: ./setup/windows-context.ps1 -Undo
"@
if ($Undo) {
    $plan = @"
Undo plan (distro: $Distro):
  - remove $DropInFile, reload systemd, restart docker
  - delete the Windows docker context 'kit-wsl' (if present)
"@
}
if ($DryRun) {
    Write-Host "DRY-RUN: no changes will be made." -ForegroundColor Yellow
    Write-Host $plan
    Write-Host "DRY-RUN complete - nothing was changed." -ForegroundColor Yellow
    return
}
Write-Host $plan -ForegroundColor Cyan
if (-not $Yes) {
    $answer = Read-Host -Prompt "Proceed? [y/N]"
    if ($answer -notmatch '^[yY]') {
        throw "Aborted - no changes were made. Unattended: -Yes. Preview: -DryRun."
    }
}

# --- helper --------------------------------------------------------------------------

function Invoke-InDistro {
    param(
        [Parameter(Mandatory = $true)]
        [string]$Bash,
        [switch]$PassThruOutput,
        [switch]$AllowFailure
    )
    $output = & wsl -d $Distro -u root -- bash -c $Bash
    $exitCode = $LASTEXITCODE
    if (-not $AllowFailure -and $exitCode -ne 0) {
        throw "Command failed inside distro '$Distro' (exit $exitCode): $Bash"
    }
    if ($PassThruOutput) {
        return [PSCustomObject]@{
            Output   = (@($output) -join "`n").Trim()
            ExitCode = $exitCode
        }
    }
}

$contextExists = $false
$dockerCmd = Get-Command -Name docker -ErrorAction SilentlyContinue
if ($dockerCmd) {
    # Exit-code check, NOT output truthiness: with $ErrorActionPreference="Stop",
    # 2>$null leaks native stderr into the captured output (false "exists").
    & docker context inspect kit-wsl *>$null
    $contextExists = ($LASTEXITCODE -eq 0)
}

# --- undo ------------------------------------------------------------------------------

if ($Undo) {
    Write-Host "Removing systemd drop-in..." -ForegroundColor Cyan
    Invoke-InDistro -Bash "rm -f '$DropInFile' && systemctl daemon-reload && systemctl restart docker"
    if ($dockerCmd) {
        Write-Host "Removing docker context 'kit-wsl'..." -ForegroundColor Cyan
        & docker context rm -f kit-wsl *>$null
        if ($LASTEXITCODE -ne 0 -and $contextExists) {
            throw "docker context rm kit-wsl failed (exit $LASTEXITCODE)."
        }
    }
    Write-Host "Undo complete. Windows-side docker goes back to its previous context." -ForegroundColor Green
    return
}

# --- preflight + in-distro: systemd drop-in + restart ---------------------------------

$daemonCheck = Invoke-InDistro -Bash 'if [ -f /etc/docker/daemon.json ]; then if command -v python3 >/dev/null 2>&1; then python3 -c "import json; d=json.load(open(\"/etc/docker/daemon.json\")); print(\"CONFLICT\" if \"hosts\" in d else \"OK\")"; else grep -Eq "\"hosts\"[[:space:]]*:" /etc/docker/daemon.json && echo CONFLICT || echo OK; fi; fi' -PassThruOutput
if ($daemonCheck.Output -match 'CONFLICT') {
    throw "Conflicting 'hosts' key found in /etc/docker/daemon.json inside '$Distro'. Remove 'hosts' from /etc/docker/daemon.json before configuring the systemd ExecStart TCP listener."
}

Write-Host "Adding TCP listener to dockerd (loopback only)..." -ForegroundColor Cyan
Invoke-InDistro -Bash ("mkdir -p '$DropInDir' && cat > '$DropInFile' <<'EOF'" + "`n" +
    "[Service]" + "`n" +
    "ExecStart=" + "`n" +
    "ExecStart=/usr/bin/dockerd -H fd:// --containerd=/run/containerd/containerd.sock -H tcp://127.0.0.1:$Port" + "`n" +
    "EOF`n" +
    "systemctl daemon-reload && systemctl restart docker")

# --- verify listener -----------------------------------------------------------------------

Write-Host "Verifying the listener..." -ForegroundColor Cyan
$prevProbeEap = $ErrorActionPreference
try {
    $ErrorActionPreference = "Continue"
    $probe = Invoke-InDistro -Bash "docker -H tcp://127.0.0.1:$Port version --format '{{.Server.Version}}' 2>&1" -PassThruOutput -AllowFailure
} finally {
    $ErrorActionPreference = $prevProbeEap
}
if ($probe.ExitCode -ne 0 -or $probe.Output -notmatch '^\d+\.\d+') {
    throw "Listener verification failed (exit $($probe.ExitCode)): $($probe.Output) - check systemctl status docker inside the distro."
}
Write-Host "Listener up (server $($probe.Output))." -ForegroundColor Green

# --- Windows side: docker context -------------------------------------------------------------

if (-not $dockerCmd) {
    Write-Warning "No docker CLI on Windows - install one (or use Docker Desktop's CLI), then:"
    Write-Host "  docker context create kit-wsl --docker `"host=tcp://127.0.0.1:$Port`"" -ForegroundColor Yellow
} else {
    if ($contextExists) {
        Write-Host "docker context 'kit-wsl' already exists." -ForegroundColor Green
    } else {
        & docker context create kit-wsl --docker "host=tcp://127.0.0.1:$Port" *>$null
        if ($LASTEXITCODE -ne 0) { throw "docker context create kit-wsl failed (exit $LASTEXITCODE)." }
        Write-Host "docker context 'kit-wsl' created." -ForegroundColor Green
    }
    if ($SetDefault) {
        & docker context use kit-wsl *>$null
        if ($LASTEXITCODE -ne 0) { throw "docker context use kit-wsl failed (exit $LASTEXITCODE)." }
        Write-Host "Default context set to kit-wsl." -ForegroundColor Green
    }
}

# --- usage hints ---------------------------------------------------------------------------------

Write-Host ""
Write-Host "Done. Windows-side usage:" -ForegroundColor Green
Write-Host "  docker --context kit-wsl ps                        # one-off"
Write-Host "  `$env:DOCKER_HOST='tcp://127.0.0.1:$Port'           # per-session"
Write-Host "  VS Code settings: `"docker.host`": `"tcp://127.0.0.1:$Port`""
Write-Host "  Undo any time: ./setup/windows-context.ps1 -Undo"
