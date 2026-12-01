#!/usr/bin/env bash
# Static contract checks for setup/windows-context.ps1. The real bridge path
# (drop-in + listener + Windows context + -Undo) is exercised on a Windows
# runner by .github/workflows/windows-e2e.yml; these pin the exact regression
# that shipped once: `-H fd` (bare) parses as a TCP host in docker/cli's
# opts.ParseHost - socket activation requires `-H fd://`.

set -u
HERE="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
source "$HERE/lib.sh"

PS1="$HERE/../setup/windows-context.ps1"
execstart="$(grep 'ExecStart=/usr/bin/dockerd' "$PS1" || true)"

t "drop-in uses fd:// socket activation" assert_contains "$execstart" "-H fd://"
# shellcheck disable=SC2016  # single quotes intentional: $1 expands in the inner shell
t "drop-in never uses bare -H fd (parses as tcp://fd:2375)" \
  bash -c '! grep -q -- "-H fd -H" "$1"' _ "$PS1"
t "TCP listener stays loopback-only" assert_contains "$execstart" "-H tcp://127.0.0.1:"
# shellcheck disable=SC2016  # literal PowerShell param declaration, no expansion wanted
t "-Undo switch exists" assert_contains "$(cat "$PS1")" '[switch]$Undo'

# Second shipped regression: with $ErrorActionPreference="Stop", 2>$null leaks
# native stderr into captured output - [bool](docker context inspect ... 2>$null)
# said "exists" for an absent context, so the bridge never created it and the
# -Undo assertion false-positived. Existence must be an exit-code check.
E2E="$HERE/../.github/workflows/windows-e2e.yml"

# shellcheck disable=SC2016  # literal PowerShell text, no expansion wanted
t "context existence check suppresses all streams (exit-code based)" \
  grep -Fq 'docker context inspect kit-wsl *>$null' "$PS1"
no_bool_truthiness() { ! grep -Fq '[bool](& docker' "$PS1"; }
t "no output-truthiness context check" no_bool_truthiness
# shellcheck disable=SC2016  # literal PowerShell text, no expansion wanted
t "e2e -Undo assertion is exit-code based" \
  grep -Fq 'if ($LASTEXITCODE -eq 0) { throw "kit-wsl context still present' "$E2E"
t "e2e bridge step fails fast when the context does not serve" \
  grep -Fq 'kit-wsl context does not serve the engine' "$E2E"

# --- Issue #21: windows-context.ps1 hardening contracts ------------------------

WSL_PS1="$HERE/../setup/setup-wsl.ps1"

t "windows-context declares #Requires -Version 5.1" \
  grep -Fq '#Requires -Version 5.1' "$PS1"
t "windows-context enables Set-StrictMode -Version Latest" \
  grep -Fq 'Set-StrictMode -Version Latest' "$PS1"
t "windows-context defines DefaultParameterSetName" \
  grep -Fq 'DefaultParameterSetName' "$PS1"
t "windows-context separates Undo and SetDefault parameter sets" \
  bash -c 'grep -q "ParameterSetName = .Bridge." "$1" && grep -q "ParameterSetName = .Undo." "$1"' _ "$PS1"
t "windows-context preserves --containerd flag in ExecStart" \
  assert_contains "$execstart" "--containerd=/run/containerd/containerd.sock"
t "windows-context checks daemon.json for conflicting hosts" \
  grep -Fq '/etc/docker/daemon.json' "$PS1"
t "windows-context consent plan warns UNAUTHENTICATED and root-equivalent" \
  bash -c 'grep -q "UNAUTHENTICATED" "$1" && grep -q "ROOT-EQUIVALENT" "$1"' _ "$PS1"
# shellcheck disable=SC2016
t "windows-context checks listener ExitCode and strict semver regex" \
  bash -c 'grep -qE "ExitCode -ne 0|LASTEXITCODE -ne 0" "$1" && grep -Fq "^\\d+\\.\\d+" "$1"' _ "$PS1"
# shellcheck disable=SC2016
no_loose_digit_probe() { ! grep -Fq "notmatch '[0-9]'" "$1"; }
t "windows-context drops loose [0-9] listener probe" \
  no_loose_digit_probe "$PS1"
# shellcheck disable=SC2016
t "windows-context checks LASTEXITCODE in Invoke-InDistro and context use" \
  bash -c '[[ "$(grep -c "\$LASTEXITCODE" "$1")" -ge 4 ]]' _ "$PS1"
# shellcheck disable=SC2016
no_dead_dryrun_branches() {
  local hits
  hits="$(grep -cE 'if \(-not \$DryRun\)|elseif \(\$DryRun\)|-and -not \$DryRun' "$1" || true)"
  [[ "$hits" -eq 0 ]] && [[ "$(grep -c 'if (\$DryRun)' "$1")" -eq 1 ]]
}
t "windows-context removes dead DryRun branches" \
  no_dead_dryrun_branches "$PS1"
no_hardcoded_port_hint() { ! awk '/# --- usage hints/,0' "$1" | grep -Fq '127.0.0.1:2375'; }
t "windows-context removes hardcoded 2375 in VS Code hint" \
  no_hardcoded_port_hint "$PS1"
has_try_finally() { grep -Fq 'try {' "$1" && grep -Fq 'finally {' "$1"; }
t "windows-context wraps EAP toggle in try/finally" \
  has_try_finally "$PS1"

# --- Issue #21: setup-wsl.ps1 lifecycle & validation contracts -----------------

t "setup-wsl declares #Requires -Version 5.1" \
  grep -Fq '#Requires -Version 5.1' "$WSL_PS1"
t "setup-wsl enables Set-StrictMode -Version Latest" \
  grep -Fq 'Set-StrictMode -Version Latest' "$WSL_PS1"
t "setup-wsl validates MemoryGB/Processors/SwapGB with ValidateRange" \
  bash -c '[[ "$(grep -c "\[ValidateRange(" "$1")" -ge 3 ]]' _ "$WSL_PS1"
# shellcheck disable=SC2016
t "setup-wsl allows -DryRun without Admin elevation" \
  bash -c 'awk "/# --- admin check/,/# --- consent/" "$1" | grep -Fq "if (-not \$DryRun)"' _ "$WSL_PS1"
t "setup-wsl checks real WSL state via wsl --status" \
  grep -Fq 'wsl --status' "$WSL_PS1"
t "setup-wsl returns immediately after first-install reboot warning" \
  bash -c 'awk "/REBOOT/,/WSL already installed/" "$1" | grep -qE "^\s*return\s*$"' _ "$WSL_PS1"
t "setup-wsl wraps EAP toggles in try/finally" \
  has_try_finally "$WSL_PS1"
t "setup-wsl uses -LiteralPath and millisecond backup timestamp" \
  bash -c 'grep -Fq "Test-Path -LiteralPath" "$1" && grep -Fq "Copy-Item -LiteralPath" "$1" && grep -Fq "Set-Content -LiteralPath" "$1" && grep -Fq "yyyyMMdd-HHmmss-fff" "$1"' _ "$WSL_PS1"
# shellcheck disable=SC2016
t "setup-wsl tracks needsShutdown before running wsl --shutdown" \
  grep -Fq '$needsShutdown' "$WSL_PS1"

suite_done "windows-context"
