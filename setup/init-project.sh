#!/usr/bin/env bash
# Project scaffolder: copies a stack template + the cache-aware build
# wrappers into a fresh project dir and writes a project-scoped .env, so
# two projects never share one cache ref by accident.
#
# Usage: setup/init-project.sh <stack> <name> [target-dir]
#   stacks: rust | go | node-ts
#
# Kit mutation policy applies: --dry-run previews, consent gate before
# creation, --yes / KIT_YES=1 unattended.
set -euo pipefail

KIT_LIB="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)/lib/common.sh"
# shellcheck source=lib/common.sh
source "$KIT_LIB"

kit_require_wsl2

usage() {
  cat <<'USAGE'
Usage: setup/init-project.sh <stack> <name> [target-dir]

  stack:  rust | go | node-ts
  name:   project name (lowercase OCI-safe: [a-z0-9][a-z0-9._-]*[a-z0-9])
          used verbatim in .env: CACHE_REF=127.0.0.1:5000/<name>:buildcache

Copies templates/<stack>/ + templates/build.sh + build.ps1 into the
target dir and writes .env there.
USAGE
}

KIT_ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"

KIT_DRY_RUN="${KIT_DRY_RUN:-0}"
KIT_YES="${KIT_YES:-0}"
POSITIONAL=()
end_opts=0
for arg in "$@"; do
  if [[ "$end_opts" -eq 0 ]]; then
    case "$arg" in
      --dry-run) KIT_DRY_RUN=1; continue ;;
      --yes)     KIT_YES=1; continue ;;
      -h|--help) usage; exit 0 ;;
      --)        end_opts=1; continue ;;
      -*)        warn "Unknown option: $arg"; usage >&2; exit 2 ;;
    esac
  fi
  POSITIONAL+=("$arg")
done
export KIT_DRY_RUN KIT_YES
if [[ ${#POSITIONAL[@]} -gt 3 ]]; then
  warn "Too many arguments."
  usage >&2
  exit 2
fi

stack="${POSITIONAL[0]:-}"
name="${POSITIONAL[1]:-}"
target="${POSITIONAL[2]:-./${name:-}}"
if [[ -z "$stack" || -z "$name" ]]; then
  warn "Both <stack> and <name> are required."
  usage >&2
  exit 2
fi
case "$stack" in
  rust|go|node-ts) : ;;
  *) warn "Unknown stack: $stack"; usage >&2; exit 2 ;;
esac
if [[ ! "$name" =~ ^[a-z0-9]([a-z0-9._-]*[a-z0-9])?$ || "$name" == *".."* ]]; then
  warn "Invalid project name: $name (use lowercase [a-z0-9][a-z0-9._-]*[a-z0-9], no '..' - it goes into the registry ref)"
  usage >&2
  exit 2
fi
if [[ ! -d "$KIT_ROOT/templates/$stack" ]]; then
  warn "Template dir missing: $KIT_ROOT/templates/$stack"
  exit 1
fi

if [[ "$target" == /* ]]; then
  abs_target="$target"
else
  abs_target="$PWD/$target"
fi
if command -v realpath >/dev/null 2>&1; then
  abs_target="$(realpath -m -- "$abs_target" 2>/dev/null || printf '%s' "$abs_target")"
fi
case "$abs_target" in
  /mnt/*)
    if [[ "${KIT_ALLOW_MNT:-0}" == "1" ]]; then
      warn "Target path is on a Windows mount ($abs_target); builds will be slower than Linux ext4."
    else
      warn "Refusing target on Windows mount ($abs_target) - use Linux ext4 (e.g. ~/work/) or override with KIT_ALLOW_MNT=1."
      exit 1
    fi
    ;;
esac

# Refuse to clobber: target must not exist or must be empty.
if [[ -e "$target" && -n "$(ls -A "$target" 2>/dev/null || true)" ]]; then
  warn "Refusing: target exists and is not empty: $target"
  exit 1
fi

kit_consent "init-project plan ($stack -> $target):
  - create $target
  - copy templates/$stack (Dockerfile, compose, sources, .dockerignore, README)
  - copy templates/build.sh + templates/build.ps1 (cache-aware wrappers)
  - write .env: CACHE_REF=127.0.0.1:5000/$name:buildcache
                IMAGE=127.0.0.1:5000/$name:latest"

kit_run mkdir -p -- "$target"
kit_run cp -r -- "$KIT_ROOT/templates/$stack/." "$target/"
kit_run cp -- "$KIT_ROOT/templates/build.sh" "$KIT_ROOT/templates/build.ps1" "$target/"
# Herestring (not a pipe) - dry-run's kit_run does not read stdin.
kit_run tee -- "$target/.env" > /dev/null <<< "CACHE_REF=127.0.0.1:5000/$name:buildcache
IMAGE=127.0.0.1:5000/$name:latest
# Consume a shared remote CI cache read-only locally (never writes to remote ref):
# CACHE_MODE=ro
# CACHE_FROM_REF=ghcr.io/org/$name:buildcache"
kit_run chmod +x -- "$target/build.sh"

if kit_is_dry_run; then
  kit_dry_run_footer
  exit 0
fi

info "Project '$name' ($stack) initialized at $target"
cat <<'NEXT'

Next steps:
  1. cd into the project
  2. ./build.sh            # cache-aware build; CACHE_REF already in .env
  3. docker compose up dev   # dev server (prod check: docker compose --profile prod up prod)
  4. ./setup/doctor.sh (from the kit) for the daily health report

NEXT
