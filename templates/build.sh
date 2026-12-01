#!/usr/bin/env bash
# Cache-aware buildx wrapper (Linux / WSL2). Windows twin: build.ps1.
#
# Usage (from your project root, Dockerfile in place):
#   ./build.sh                          # CACHE_REF from .env or dir-name default
#   ./build.sh -- --platform linux/arm64  # extra buildx args pass through
#   ./build.sh -- --target prod         # (args WITHOUT `--` are rejected)
#   CACHE_REF=ghcr.io/org/app:buildcache PUSH=1 IMAGE=reg/app:1 ./build.sh
#
# Config precedence: explicit env  >  .env  >  defaults.
# .env is untrusted input: only the five allowlisted keys are read and
# values are taken literally (surrounding quotes stripped) - never eval'd.
# Values are validated: CACHE_REF must be a plain OCI reference (no commas or
# whitespace - it is embedded in BuildKit's comma-separated cache options),
# PUSH must be 0 or 1, DOCKERFILE/CONTEXT must not start with '-'.
# Default CACHE_REF is project-scoped: 127.0.0.1:5000/<dir>:buildcache
# (dir name lowercased and sanitized), so two projects never share one ref.
#
# Keys: CACHE_REF, IMAGE, PUSH, DOCKERFILE, CONTEXT
#
# Trust: this wrapper ALWAYS exports cache (mode=max). It is a trusted-local
# tool - run it only on checkouts you trust, with registry credentials you
# control. Never hand shared-ref write credentials to untrusted code; in CI,
# use the import-only PR pattern in ci/github-actions.yml.
set -euo pipefail

usage() {
  cat <<'USAGE'
Usage: build.sh [-h|--help] [-- <extra buildx args>]

Config (explicit env > .env > defaults): CACHE_REF, IMAGE, PUSH (0|1),
DOCKERFILE, CONTEXT. Extra buildx args must follow `--`.
USAGE
}

# `--` passthrough: everything after it goes to buildx verbatim.
EXTRA_ARGS=()
if [[ $# -gt 0 ]]; then
  case "$1" in
    -h|--help) usage; exit 0 ;;
    --) shift; EXTRA_ARGS=("$@") ;;
    *)
      echo "Unexpected argument: $1 (extra buildx args must follow '--', e.g. ./build.sh -- --target prod)" >&2
      usage >&2
      exit 2
      ;;
  esac
fi

# Explicit environment first (empty = unset).
CACHE_REF="${CACHE_REF:-}"
IMAGE="${IMAGE:-}"
PUSH="${PUSH:-}"
DOCKERFILE="${DOCKERFILE:-}"
CONTEXT="${CONTEXT:-}"

strip_quotes() {
  local v="$1"
  if [[ ${#v} -ge 2 ]]; then
    case "$v" in
      \"*\") v="${v:1:${#v}-2}" ;;
      \'*\') v="${v:1:${#v}-2}" ;;
    esac
  fi
  printf '%s' "$v"
}

if [[ -f .env ]]; then
  while IFS='=' read -r key value; do
    [[ -n "$key" ]] || continue
    value="${value%$'\r'}"
    value="$(strip_quotes "$value")"
    case "$key" in
      CACHE_REF)  : "${CACHE_REF:=$value}" ;;
      IMAGE)      : "${IMAGE:=$value}" ;;
      PUSH)       : "${PUSH:=$value}" ;;
      DOCKERFILE) : "${DOCKERFILE:=$value}" ;;
      CONTEXT)    : "${CONTEXT:=$value}" ;;
    esac
  done < <(grep -E '^[A-Za-z_][A-Za-z0-9_]*=' .env || true)
fi

# Defaults (applied AFTER .env so .env can actually configure these keys).
PUSH="${PUSH:-0}"
DOCKERFILE="${DOCKERFILE:-Dockerfile}"
CONTEXT="${CONTEXT:-.}"
if [[ -z "$CACHE_REF" ]]; then
  dir_slug="$(basename "$PWD" | tr '[:upper:]' '[:lower:]' | sed -E 's/[^a-z0-9._-]+/-/g; s/^[^a-z0-9]+//')"
  [[ -n "$dir_slug" ]] || dir_slug="app"
  CACHE_REF="127.0.0.1:5000/${dir_slug}:buildcache"
fi

# --- validation (.env is untrusted) ------------------------------------------
if [[ ! "$CACHE_REF" =~ ^[A-Za-z0-9][A-Za-z0-9._:/@-]*$ ]]; then
  echo "Invalid CACHE_REF: '$CACHE_REF' (plain OCI reference only: no commas, spaces or option syntax)" >&2
  exit 1
fi
if [[ "$PUSH" != "0" && "$PUSH" != "1" ]]; then
  echo "Invalid PUSH: '$PUSH' (must be 0 or 1)" >&2
  exit 1
fi
if [[ "$DOCKERFILE" == -* ]]; then
  echo "Invalid DOCKERFILE: '$DOCKERFILE' (must not start with '-')" >&2
  exit 1
fi
if [[ "$CONTEXT" == -* ]]; then
  echo "Invalid CONTEXT: '$CONTEXT' (must not start with '-')" >&2
  exit 1
fi
if [[ -n "$IMAGE" && "$IMAGE" == -* ]]; then
  echo "Invalid IMAGE: '$IMAGE' (must not start with '-')" >&2
  exit 1
fi

[[ -f "$DOCKERFILE" ]] || { echo "Dockerfile not found: $DOCKERFILE" >&2; exit 1; }
[[ "$PUSH" == "1" && -z "$IMAGE" ]] && { echo "PUSH=1 requires IMAGE=<registry/image:tag>" >&2; exit 1; }

args=(build --file "$DOCKERFILE"
  "--cache-from=type=registry,ref=${CACHE_REF}"
  "--cache-to=type=registry,ref=${CACHE_REF},mode=max")

if [[ "$PUSH" == "1" ]]; then
  args+=("--push")
else
  args+=("--load")
fi
[[ -n "$IMAGE" ]] && args+=("-t" "$IMAGE")

if [[ ${#EXTRA_ARGS[@]} -gt 0 ]]; then
  args+=("${EXTRA_ARGS[@]}")
fi
args+=("$CONTEXT")

echo "+ docker buildx ${args[*]}"
exec docker buildx "${args[@]}"
