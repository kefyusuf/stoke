#!/usr/bin/env bash
# Cache-aware buildx wrapper (Linux / WSL2). Windows twin: build.ps1.
#
# Usage (from your project root, Dockerfile in place):
#   ./build.sh                                        # local rw cache (CACHE_REF from .env or dir default)
#   CACHE_MODE=ro CACHE_FROM_REF=ghcr.io/org/app:buildcache ./build.sh
#   CACHE_FROM_REF=ghcr.io/org/app:buildcache ./build.sh  # read remote, write local CACHE_REF
#   ./build.sh -- --platform linux/arm64              # extra buildx args pass through
#   ./build.sh -- --target prod                       # (args WITHOUT `--` are rejected)
#   CACHE_REF=ghcr.io/org/app:buildcache PUSH=1 IMAGE=reg/app:1 ./build.sh
#
# Config precedence: explicit env  >  .env  >  defaults.
# .env is untrusted input: only the eight allowlisted keys are read and
# values are taken literally (surrounding quotes stripped) - never eval'd.
# Values are validated: CACHE_REF / CACHE_FROM_REF / CACHE_TO_REF must be
# plain OCI references (no commas or whitespace - embedded in BuildKit's
# comma-separated cache options), CACHE_MODE must be rw|ro|off, PUSH must
# be 0 or 1, DOCKERFILE/CONTEXT/IMAGE must not start with '-'.
# Default CACHE_REF is project-scoped: 127.0.0.1:5000/<dir>:buildcache
# (dir name lowercased and sanitized), so two projects never share one ref.
#
# Keys: CACHE_REF, CACHE_MODE, CACHE_FROM_REF, CACHE_TO_REF, IMAGE, PUSH, DOCKERFILE, CONTEXT
#
# Cache vs image push:
#   PUSH (0|1) controls ONLY whether the built image uses --load or --push.
#   CACHE_MODE (rw|ro|off) controls registry cache import/export independently:
#     rw  (default) -> --cache-from CACHE_FROM_REF (or CACHE_REF) + --cache-to CACHE_TO_REF (or CACHE_REF), mode=max
#     ro            -> --cache-from CACHE_FROM_REF (or CACHE_REF) only (no --cache-to)
#     off           -> no registry --cache-from / --cache-to flags
#   CACHE_TO_REF never inherits CACHE_FROM_REF (prevents accidental remote cache writes).
#
# Trust: in default rw mode this wrapper exports cache (mode=max). It is a
# trusted-local tool - run it only on checkouts you trust, with registry
# credentials you control. Use CACHE_MODE=ro when consuming a shared remote
# CI ref locally, and use the import-only PR pattern in ci/github-actions.yml.
set -euo pipefail

usage() {
  cat <<'USAGE'
Usage: build.sh [-h|--help] [-- <extra buildx args>]

Config (explicit env > .env > defaults):
  CACHE_REF       default 127.0.0.1:5000/<dir>:buildcache
  CACHE_MODE      rw (default) | ro (import-only) | off
  CACHE_FROM_REF  override import ref (defaults to CACHE_REF)
  CACHE_TO_REF    override export ref in rw mode (defaults to CACHE_REF)
  IMAGE           target image tag (-t); required when PUSH=1
  PUSH            0 (default, --load) | 1 (--push)
  DOCKERFILE      default Dockerfile
  CONTEXT         default .

Extra buildx args must follow `--`.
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
CACHE_MODE="${CACHE_MODE:-}"
CACHE_FROM_REF="${CACHE_FROM_REF:-}"
CACHE_TO_REF="${CACHE_TO_REF:-}"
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
      CACHE_REF)      : "${CACHE_REF:=$value}" ;;
      CACHE_MODE)     : "${CACHE_MODE:=$value}" ;;
      CACHE_FROM_REF) : "${CACHE_FROM_REF:=$value}" ;;
      CACHE_TO_REF)   : "${CACHE_TO_REF:=$value}" ;;
      IMAGE)          : "${IMAGE:=$value}" ;;
      PUSH)           : "${PUSH:=$value}" ;;
      DOCKERFILE)     : "${DOCKERFILE:=$value}" ;;
      CONTEXT)        : "${CONTEXT:=$value}" ;;
    esac
  done < <(grep -E '^[A-Za-z_][A-Za-z0-9_]*=' .env || true)
fi

# Defaults (applied AFTER .env so .env can actually configure these keys).
CACHE_MODE="${CACHE_MODE:-rw}"
PUSH="${PUSH:-0}"
DOCKERFILE="${DOCKERFILE:-Dockerfile}"
CONTEXT="${CONTEXT:-.}"
if [[ -z "$CACHE_REF" ]]; then
  dir_slug="$(basename "$PWD" | tr '[:upper:]' '[:lower:]' | sed -E 's/[^a-z0-9._-]+/-/g; s/^[^a-z0-9]+//')"
  [[ -n "$dir_slug" ]] || dir_slug="app"
  CACHE_REF="127.0.0.1:5000/${dir_slug}:buildcache"
fi

# --- validation (.env is untrusted) ------------------------------------------
OCI_REF_RE='^[A-Za-z0-9][A-Za-z0-9._:/@-]*$'
if [[ ! "$CACHE_REF" =~ $OCI_REF_RE ]]; then
  echo "Invalid CACHE_REF: '$CACHE_REF' (plain OCI reference only: no commas, spaces or option syntax)" >&2
  exit 1
fi
case "$CACHE_MODE" in
  rw|ro|off) : ;;
  *)
    echo "Invalid CACHE_MODE: '$CACHE_MODE' (must be rw, ro, or off)" >&2
    exit 1
    ;;
esac
if [[ "$CACHE_MODE" == "ro" && -n "$CACHE_TO_REF" ]]; then
  echo "Invalid cache config: CACHE_TO_REF cannot be set when CACHE_MODE=ro" >&2
  exit 1
fi
if [[ "$CACHE_MODE" == "off" && ( -n "$CACHE_FROM_REF" || -n "$CACHE_TO_REF" ) ]]; then
  echo "Invalid cache config: CACHE_FROM_REF/CACHE_TO_REF cannot be set when CACHE_MODE=off" >&2
  exit 1
fi
if [[ -n "$CACHE_FROM_REF" && ! "$CACHE_FROM_REF" =~ $OCI_REF_RE ]]; then
  echo "Invalid CACHE_FROM_REF: '$CACHE_FROM_REF' (plain OCI reference only: no commas, spaces or option syntax)" >&2
  exit 1
fi
if [[ -n "$CACHE_TO_REF" && ! "$CACHE_TO_REF" =~ $OCI_REF_RE ]]; then
  echo "Invalid CACHE_TO_REF: '$CACHE_TO_REF' (plain OCI reference only: no commas, spaces or option syntax)" >&2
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

effective_from="${CACHE_FROM_REF:-$CACHE_REF}"
effective_to="${CACHE_TO_REF:-$CACHE_REF}"

args=(build --file "$DOCKERFILE")
case "$CACHE_MODE" in
  rw)
    args+=("--cache-from=type=registry,ref=${effective_from}")
    args+=("--cache-to=type=registry,ref=${effective_to},mode=max")
    ;;
  ro)
    args+=("--cache-from=type=registry,ref=${effective_from}")
    ;;
  off)
    : # no registry cache flags
    ;;
esac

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

# Redact secret-bearing buildx argument values in printed traces only.
display_args=()
redact_next=""
for a in "${args[@]}"; do
  if [[ "$redact_next" == "build-arg" ]]; then
    if [[ "$a" == *=* ]]; then
      display_args+=("${a%%=*}=<redacted>")
    else
      display_args+=("<redacted>")
    fi
    redact_next=""
    continue
  elif [[ "$redact_next" == "secret" ]]; then
    display_args+=("<redacted>")
    redact_next=""
    continue
  fi
  case "$a" in
    --build-arg)
      display_args+=("$a")
      redact_next="build-arg"
      ;;
    --build-arg=*)
      rest="${a#--build-arg=}"
      if [[ "$rest" == *=* ]]; then
        display_args+=("--build-arg=${rest%%=*}=<redacted>")
      else
        display_args+=("--build-arg=<redacted>")
      fi
      ;;
    --secret)
      display_args+=("$a")
      redact_next="secret"
      ;;
    --secret=*)
      display_args+=("--secret=<redacted>")
      ;;
    *)
      display_args+=("$a")
      ;;
  esac
done

echo "+ docker buildx ${display_args[*]}"
exec docker buildx "${args[@]}"
