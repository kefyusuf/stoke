#!/usr/bin/env bash
# Governance & repository hygiene contract tests (Issue #26):
# - SECURITY.md: direct advisory URL (Scorecard #4), SLAs, accurate script/privilege/
#   teardown/pinning claims, threat model, and end-user release verification
# - CODE_OF_CONDUCT.md: Contributor Covenant v2.1 Enforcement Guidelines, typo fix,
#   and non-security-advisory reporting path
# - CHANGELOG.md: Keep a Changelog 1.1.0 compare links and single "First public release."
# - docs/releasing*.md: no hazardous git push --force on tags
# - CONTRIBUTING.md & PR template: E2E triage updates and PSScriptAnalyzer checklist
# - .gitignore, .gitattributes, PSScriptAnalyzerSettings.psd1 hygiene

set -u
HERE="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
REPO_ROOT="$(cd "$HERE/.." && pwd)"
source "$HERE/lib.sh"

has_lit() { grep -qF -- "$2" "$1"; }
has_re()  { grep -qE -- "$2" "$1"; }
no_lit()  { ! grep -qF -- "$2" "$1"; }

# --- 1. SECURITY.md ----------------------------------------------------------
SEC="$REPO_ROOT/SECURITY.md"
t "SECURITY.md includes direct GitHub private vulnerability reporting URL" \
  has_lit "$SEC" "https://github.com/kefyusuf/stoke/security/advisories/new"
t "SECURITY.md states 72-hour acknowledgement SLA" \
  has_re "$SEC" "72[- ]hours?"
t "SECURITY.md states 90-day disclosure window" \
  has_re "$SEC" "90[- ]days?"
t "SECURITY.md touch table lists setup/doctor.sh" \
  has_lit "$SEC" "setup/doctor.sh"
t "SECURITY.md touch table lists setup/init-project.sh" \
  has_lit "$SEC" "setup/init-project.sh"
t "SECURITY.md touch table lists setup/verify.sh" \
  has_lit "$SEC" "setup/verify.sh"
t "SECURITY.md drops inaccurate Administrator (Windows) claim for windows-context.ps1" \
  no_lit "$SEC" "Administrator (Windows)"
t "SECURITY.md documents what teardown.sh does not reverse" \
  bash -c 'grep -qF "does NOT reverse" "$1" && grep -qF "setup/setup-nerdctl.sh" "$1" && grep -qF "setup/setup-wsl.ps1" "$1" && grep -qF "/etc/wsl.conf" "$1" && grep -qF "protect-distro.sh" "$1"' _ "$SEC"
t "SECURITY.md explains DNS-rebinding/SSRF threat on 127.0.0.1:2375" \
  has_re "$SEC" "(DNS[- ]rebinding|SSRF).*127\\.0\\.0\\.1:2375|127\\.0\\.0\\.1:2375.*(DNS[- ]rebinding|SSRF)"
t "SECURITY.md explains /mnt/c Windows host exposure and docker group root equivalence" \
  has_re "$SEC" "/mnt/c"
t "SECURITY.md explains docker group root-equivalence" \
  has_re "$SEC" "docker.*group.*root-equivalent|root-equivalent.*docker"
t "SECURITY.md explains local 127.0.0.1:5000 cache poisoning risk" \
  has_re "$SEC" "127\\.0\\.0\\.1:5000.*(poison|unauthenticated)|cache poison"
t "SECURITY.md documents sha256sum -c release verification" \
  has_lit "$SEC" "sha256sum -c"
t "SECURITY.md documents gh attestation verify" \
  has_lit "$SEC" "gh attestation verify"

# --- 2. CODE_OF_CONDUCT.md ---------------------------------------------------
COC="$REPO_ROOT/CODE_OF_CONDUCT.md"
t "CODE_OF_CONDUCT.md has Enforcement Guidelines section" \
  has_lit "$COC" "## Enforcement Guidelines"
t "CODE_OF_CONDUCT.md has tier 1. Correction" \
  has_lit "$COC" "### 1. Correction"
t "CODE_OF_CONDUCT.md has tier 2. Warning" \
  has_lit "$COC" "### 2. Warning"
t "CODE_OF_CONDUCT.md has tier 3. Temporary Ban" \
  has_lit "$COC" "### 3. Temporary Ban"
t "CODE_OF_CONDUCT.md has tier 4. Permanent Ban" \
  has_lit "$COC" "### 4. Permanent Ban"
t "CODE_OF_CONDUCT.md fixes 'coc of conduct' typo" \
  no_lit "$COC" "coc of conduct"
t "CODE_OF_CONDUCT.md uses 'code of conduct enforcement ladder'" \
  has_lit "$COC" "code of conduct enforcement ladder"
t "CODE_OF_CONDUCT.md separates conduct reporting from Security Advisories" \
  no_lit "$COC" "private security/conduct report"

# --- 3. CHANGELOG.md & releasing docs & CONTRIBUTING & PR template -----------
CL="$REPO_ROOT/CHANGELOG.md"
t "CHANGELOG.md brackets ## [0.1.0]" \
  has_lit "$CL" "## [0.1.0]"
t "CHANGELOG.md has [Unreleased] compare link" \
  has_lit "$CL" "[Unreleased]: https://github.com/kefyusuf/stoke/compare/v1.1.0...HEAD"
t "CHANGELOG.md has [1.1.0] compare link" \
  has_lit "$CL" "[1.1.0]: https://github.com/kefyusuf/stoke/compare/v1.0.0...v1.1.0"
t "CHANGELOG.md has [1.0.0] compare link" \
  has_lit "$CL" "[1.0.0]: https://github.com/kefyusuf/stoke/compare/v0.1.0...v1.0.0"
t "CHANGELOG.md has [0.1.0] tag link" \
  has_lit "$CL" "[0.1.0]: https://github.com/kefyusuf/stoke/releases/tag/v0.1.0"
t "CHANGELOG.md keeps 'First public release.' at most once" \
  bash -c '[ "$(grep -cF "First public release." "$1")" -le 1 ]' _ "$CL"

t "docs/releasing.md has no git push --force" \
  no_lit "$REPO_ROOT/docs/releasing.md" "git push --force"
t "docs/releasing.tr.md has no git push --force" \
  no_lit "$REPO_ROOT/docs/releasing.tr.md" "git push --force"

CONTRIB="$REPO_ROOT/CONTRIBUTING.md"
t "CONTRIBUTING.md E2E triage covers Ubuntu-24.04" \
  has_lit "$CONTRIB" "Ubuntu-24.04"
t "CONTRIBUTING.md E2E triage covers windows-context.ps1" \
  has_lit "$CONTRIB" "windows-context.ps1"

PR_TPL="$REPO_ROOT/.github/pull_request_template.md"
t "PR template includes PSScriptAnalyzer" \
  has_lit "$PR_TPL" "PSScriptAnalyzer"

# --- 4. Repository hygiene ---------------------------------------------------
GI="$REPO_ROOT/.gitignore"
for pat in ".env" "node_modules/" "target/" "dist/"; do
  t ".gitignore ignores $pat" has_lit "$GI" "$pat"
done

GA="$REPO_ROOT/.gitattributes"
for ext in "*.ts" "*.rs" "*.go" "*.toml" "*.mod" "*.lock" "*.dockerignore" ".dockerignore"; do
  t ".gitattributes enforces eol=lf on $ext" \
    has_re "$GA" "$(printf '%s' "$ext" | sed 's/[.*]/\\&/g').*eol=lf"
done

PS_SETTINGS="$REPO_ROOT/PSScriptAnalyzerSettings.psd1"
t "PSScriptAnalyzerSettings.psd1 ends with trailing newline" \
  bash -c '[[ "$(tail -c 1 "$1" | wc -l)" -eq 1 ]]' _ "$PS_SETTINGS"

suite_done "governance"
