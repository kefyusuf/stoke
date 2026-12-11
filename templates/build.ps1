# Cache-aware buildx wrapper (Windows PowerShell). Linux twin: build.sh.
#
# Usage (from your project root, Dockerfile in place):
#   ./build.ps1                                       # local rw cache (CACHE_REF from .env or dir default)
#   ./build.ps1 -CacheMode ro -CacheFromRef ghcr.io/org/app:buildcache
#   ./build.ps1 -ExtraArgs '--platform','linux/arm64' # extra buildx args (array)
#   $env:CACHE_REF="ghcr.io/org/app:buildcache"; $env:PUSH="1"; ./build.ps1
#
# Config precedence: explicit parameter > explicit env > .env (allowlisted keys
# only, literal values, surrounding quotes stripped - never Invoke-Expression)
# > defaults. Values are validated: CACHE_REF / CACHE_FROM_REF / CACHE_TO_REF
# must be plain OCI references (no commas or whitespace - embedded in BuildKit's
# comma-separated cache options), CACHE_MODE must be rw|ro|off, PUSH must be
# 0 or 1, DOCKERFILE/CONTEXT/IMAGE must not start with '-'.
# Default CACHE_REF is project-scoped: 127.0.0.1:5000/<dir>:buildcache
# (dir name lowercased and sanitized).
#
# Keys: CACHE_REF, CACHE_MODE, CACHE_FROM_REF, CACHE_TO_REF, IMAGE, PUSH, DOCKERFILE, CONTEXT
#
# Cache vs image push:
#   PUSH (0|1) controls ONLY --load vs --push for the built image.
#   CACHE_MODE (rw|ro|off) controls cache import/export independently;
#   CACHE_MODE=ro omits --cache-to, and CACHE_TO_REF never inherits CACHE_FROM_REF.
#
# Trust: in default rw mode this wrapper exports cache (mode=max). It is a
# trusted-local tool - run it only on checkouts you trust, with registry
# credentials you control. Use CACHE_MODE=ro when consuming a shared remote
# CI ref locally, and use the import-only PR pattern in ci/github-actions.yml.
[CmdletBinding(PositionalBinding = $false)]
param(
    [string]$CacheRef,
    [string]$CacheMode,
    [string]$CacheFromRef,
    [string]$CacheToRef,
    [string]$Image,
    [string]$Push,
    [string]$Dockerfile,
    [string]$Context,
    [string[]]$ExtraArgs
)

$ErrorActionPreference = "Stop"

# Explicit parameter > explicit env (empty = unset).
$cfg = @{
    CACHE_REF      = $null
    CACHE_MODE     = $null
    CACHE_FROM_REF = $null
    CACHE_TO_REF   = $null
    IMAGE          = $null
    PUSH           = $null
    DOCKERFILE     = $null
    CONTEXT        = $null
}
$paramMap = @{
    CACHE_REF      = 'CacheRef'
    CACHE_MODE     = 'CacheMode'
    CACHE_FROM_REF = 'CacheFromRef'
    CACHE_TO_REF   = 'CacheToRef'
    IMAGE          = 'Image'
    PUSH           = 'Push'
    DOCKERFILE     = 'Dockerfile'
    CONTEXT        = 'Context'
}
$paramValues = @{
    CACHE_REF      = $CacheRef
    CACHE_MODE     = $CacheMode
    CACHE_FROM_REF = $CacheFromRef
    CACHE_TO_REF   = $CacheToRef
    IMAGE          = $Image
    PUSH           = $Push
    DOCKERFILE     = $Dockerfile
    CONTEXT        = $Context
}
foreach ($key in @($cfg.Keys)) {
    if ($PSBoundParameters.ContainsKey($paramMap[$key])) {
        $cfg[$key] = $paramValues[$key]
    } else {
        $envValue = [Environment]::GetEnvironmentVariable($key)
        if (-not [string]::IsNullOrEmpty($envValue)) { $cfg[$key] = $envValue }
    }
}

# .env (untrusted): allowlisted keys only, values taken literally.
if (Test-Path -LiteralPath .env) {
    Get-Content -LiteralPath .env | ForEach-Object {
        $parts = $_ -split '=', 2
        if ($parts.Count -eq 2 -and $parts[0].Trim() -match '^[A-Za-z_][A-Za-z0-9_]*$') {
            $k = $parts[0].Trim()
            $v = $parts[1].TrimEnd("`r")
            if ($v.Length -ge 2 -and (($v.StartsWith('"') -and $v.EndsWith('"')) -or ($v.StartsWith("'") -and $v.EndsWith("'")))) {
                $v = $v.Substring(1, $v.Length - 2)
            }
            if ($cfg.ContainsKey($k) -and [string]::IsNullOrEmpty($cfg[$k]) -and $v -ne '') {
                $cfg[$k] = $v
            }
        }
    }
}

# Defaults (applied AFTER .env so .env can actually configure these keys).
if ([string]::IsNullOrEmpty($cfg.CACHE_MODE)) { $cfg.CACHE_MODE = 'rw' }
if ([string]::IsNullOrEmpty($cfg.PUSH))       { $cfg.PUSH = '0' }
if ([string]::IsNullOrEmpty($cfg.DOCKERFILE)) { $cfg.DOCKERFILE = 'Dockerfile' }
if ([string]::IsNullOrEmpty($cfg.CONTEXT))    { $cfg.CONTEXT = '.' }
if ([string]::IsNullOrEmpty($cfg.CACHE_REF)) {
    $dirSlug = (Split-Path -Leaf (Get-Location)).ToLowerInvariant() -replace '[^a-z0-9._-]+', '-' -replace '^[^a-z0-9]+', ''
    if ([string]::IsNullOrEmpty($dirSlug)) { $dirSlug = 'app' }
    $cfg.CACHE_REF = "127.0.0.1:5000/${dirSlug}:buildcache"
}

# --- validation (.env is untrusted) ----------------------------------------
$ociRefPattern = '^[A-Za-z0-9][A-Za-z0-9._:/@-]*$'
if ($cfg.CACHE_REF -notmatch $ociRefPattern) {
    throw "Invalid CACHE_REF: '$($cfg.CACHE_REF)' (plain OCI reference only: no commas, spaces or option syntax)"
}
if ($cfg.CACHE_MODE -notin @('rw', 'ro', 'off')) {
    throw "Invalid CACHE_MODE: '$($cfg.CACHE_MODE)' (must be rw, ro, or off)"
}
if ($cfg.CACHE_MODE -eq 'ro' -and -not [string]::IsNullOrEmpty($cfg.CACHE_TO_REF)) {
    throw 'Invalid cache config: CACHE_TO_REF cannot be set when CACHE_MODE=ro'
}
if ($cfg.CACHE_MODE -eq 'off' -and (-not [string]::IsNullOrEmpty($cfg.CACHE_FROM_REF) -or -not [string]::IsNullOrEmpty($cfg.CACHE_TO_REF))) {
    throw 'Invalid cache config: CACHE_FROM_REF/CACHE_TO_REF cannot be set when CACHE_MODE=off'
}
if (-not [string]::IsNullOrEmpty($cfg.CACHE_FROM_REF) -and $cfg.CACHE_FROM_REF -notmatch $ociRefPattern) {
    throw "Invalid CACHE_FROM_REF: '$($cfg.CACHE_FROM_REF)' (plain OCI reference only: no commas, spaces or option syntax)"
}
if (-not [string]::IsNullOrEmpty($cfg.CACHE_TO_REF) -and $cfg.CACHE_TO_REF -notmatch $ociRefPattern) {
    throw "Invalid CACHE_TO_REF: '$($cfg.CACHE_TO_REF)' (plain OCI reference only: no commas, spaces or option syntax)"
}
if ($cfg.PUSH -ne '0' -and $cfg.PUSH -ne '1') {
    throw "Invalid PUSH: '$($cfg.PUSH)' (must be 0 or 1)"
}
foreach ($name in 'DOCKERFILE', 'CONTEXT', 'IMAGE') {
    if (-not [string]::IsNullOrEmpty($cfg[$name]) -and $cfg[$name].StartsWith('-')) {
        throw "Invalid ${name}: '$($cfg[$name])' (must not start with '-')"
    }
}

if (-not (Test-Path -LiteralPath $cfg.DOCKERFILE)) { throw "Dockerfile not found: $($cfg.DOCKERFILE)" }
if ($cfg.PUSH -eq '1' -and [string]::IsNullOrEmpty($cfg.IMAGE)) { throw "PUSH=1 requires IMAGE=<registry/image:tag>" }

$effectiveFrom = if ([string]::IsNullOrEmpty($cfg.CACHE_FROM_REF)) { $cfg.CACHE_REF } else { $cfg.CACHE_FROM_REF }
$effectiveTo   = if ([string]::IsNullOrEmpty($cfg.CACHE_TO_REF))   { $cfg.CACHE_REF } else { $cfg.CACHE_TO_REF }

$bxArgs = @("build", "--file", $cfg.DOCKERFILE)
switch ($cfg.CACHE_MODE) {
    'rw' {
        $bxArgs += "--cache-from=type=registry,ref=$effectiveFrom"
        $bxArgs += "--cache-to=type=registry,ref=$effectiveTo,mode=max"
    }
    'ro' {
        $bxArgs += "--cache-from=type=registry,ref=$effectiveFrom"
    }
    'off' { }
}

if ($cfg.PUSH -eq '1') {
    $bxArgs += "--push"
} else {
    $bxArgs += "--load"
}

if (-not [string]::IsNullOrEmpty($cfg.IMAGE)) { $bxArgs += @("-t", $cfg.IMAGE) }
if ($ExtraArgs) { $bxArgs += $ExtraArgs }
$bxArgs += $cfg.CONTEXT

# Redact secret-bearing buildx argument values in printed traces only.
$displayArgs = New-Object System.Collections.Generic.List[string]
$redactNext = ''
foreach ($a in $bxArgs) {
    if ($redactNext -eq 'build-arg') {
        if ($a -match '^([^=]+)=') {
            $displayArgs.Add("$($Matches[1])=<redacted>")
        } else {
            $displayArgs.Add('<redacted>')
        }
        $redactNext = ''
        continue
    } elseif ($redactNext -eq 'secret') {
        $displayArgs.Add('<redacted>')
        $redactNext = ''
        continue
    }
    if ($a -eq '--build-arg') {
        $displayArgs.Add($a)
        $redactNext = 'build-arg'
    } elseif ($a -like '--build-arg=*') {
        $rest = $a.Substring('--build-arg='.Length)
        if ($rest -match '^([^=]+)=') {
            $displayArgs.Add("--build-arg=$($Matches[1])=<redacted>")
        } else {
            $displayArgs.Add('--build-arg=<redacted>')
        }
    } elseif ($a -eq '--secret') {
        $displayArgs.Add($a)
        $redactNext = 'secret'
    } elseif ($a -like '--secret=*') {
        $displayArgs.Add('--secret=<redacted>')
    } else {
        $displayArgs.Add($a)
    }
}

Write-Host "+ docker buildx $($displayArgs -join ' ')"
& docker buildx @bxArgs
exit $LASTEXITCODE
