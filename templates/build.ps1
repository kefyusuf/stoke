# Cache-aware buildx wrapper (Windows PowerShell). Linux twin: build.sh.
#
# Usage (from your project root, Dockerfile in place):
#   ./build.ps1                                       # CACHE_REF from .env or dir default
#   ./build.ps1 -ExtraArgs '--platform','linux/arm64' # extra buildx args (array)
#   $env:CACHE_REF="ghcr.io/org/app:buildcache"; $env:PUSH="1"; ./build.ps1
#
# Config precedence: explicit parameter > explicit env > .env (allowlisted keys
# only, literal values, surrounding quotes stripped - never Invoke-Expression)
# > defaults. Values are validated: CACHE_REF must be a plain OCI reference
# (no commas or whitespace - it is embedded in BuildKit's comma-separated cache
# options), PUSH must be 0 or 1, DOCKERFILE/CONTEXT must not start with '-'.
# Default CACHE_REF is project-scoped: 127.0.0.1:5000/<dir>:buildcache
# (dir name lowercased and sanitized).
#
# Keys: CACHE_REF, IMAGE, PUSH, DOCKERFILE, CONTEXT
#
# Trust: this wrapper ALWAYS exports cache (mode=max). It is a trusted-local
# tool - run it only on checkouts you trust, with registry credentials you
# control. Never hand shared-ref write credentials to untrusted code; in CI,
# use the import-only PR pattern in ci/github-actions.yml.
[CmdletBinding(PositionalBinding = $false)]
param(
    [string]$CacheRef,
    [string]$Image,
    [string]$Push,
    [string]$Dockerfile,
    [string]$Context,
    [string[]]$ExtraArgs
)

$ErrorActionPreference = "Stop"

# Explicit parameter > explicit env (empty = unset).
$cfg = @{
    CACHE_REF  = $null
    IMAGE      = $null
    PUSH       = $null
    DOCKERFILE = $null
    CONTEXT    = $null
}
$paramMap = @{
    CACHE_REF  = 'CacheRef'
    IMAGE      = 'Image'
    PUSH       = 'Push'
    DOCKERFILE = 'Dockerfile'
    CONTEXT    = 'Context'
}
$paramValues = @{
    CACHE_REF  = $CacheRef
    IMAGE      = $Image
    PUSH       = $Push
    DOCKERFILE = $Dockerfile
    CONTEXT    = $Context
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
if ([string]::IsNullOrEmpty($cfg.PUSH))       { $cfg.PUSH = '0' }
if ([string]::IsNullOrEmpty($cfg.DOCKERFILE)) { $cfg.DOCKERFILE = 'Dockerfile' }
if ([string]::IsNullOrEmpty($cfg.CONTEXT))    { $cfg.CONTEXT = '.' }
if ([string]::IsNullOrEmpty($cfg.CACHE_REF)) {
    $dirSlug = (Split-Path -Leaf (Get-Location)).ToLowerInvariant() -replace '[^a-z0-9._-]+', '-' -replace '^[^a-z0-9]+', ''
    if ([string]::IsNullOrEmpty($dirSlug)) { $dirSlug = 'app' }
    $cfg.CACHE_REF = "127.0.0.1:5000/${dirSlug}:buildcache"
}

# --- validation (.env is untrusted) ----------------------------------------
if ($cfg.CACHE_REF -notmatch '^[A-Za-z0-9][A-Za-z0-9._:/@-]*$') {
    throw "Invalid CACHE_REF: '$($cfg.CACHE_REF)' (plain OCI reference only: no commas, spaces or option syntax)"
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

$bxArgs = @(
    "build",
    "--file", $cfg.DOCKERFILE,
    "--cache-from=type=registry,ref=$($cfg.CACHE_REF)",
    "--cache-to=type=registry,ref=$($cfg.CACHE_REF),mode=max"
)

if ($cfg.PUSH -eq '1') {
    $bxArgs += "--push"
} else {
    $bxArgs += "--load"
}

if (-not [string]::IsNullOrEmpty($cfg.IMAGE)) { $bxArgs += @("-t", $cfg.IMAGE) }
if ($ExtraArgs) { $bxArgs += $ExtraArgs }
$bxArgs += $cfg.CONTEXT

Write-Host "+ docker buildx $($bxArgs -join ' ')"
& docker buildx @bxArgs
exit $LASTEXITCODE
