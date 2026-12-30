#!/usr/bin/env bash
# Functional local cache smoke, timing characterization, and loopback
# registry round-trip check for stoke.
#
# What it tests on your machine:
#   1. Functional local layer cache + output correctness (step-specific CACHED
#      verification on a disposable builder + marker verification in container).
#   2. Timing characterization (optional, non-fatal on noisy hosts): base image
#      pre-pull state, cold build vs repeated warm build median and spread.
#   3. Cross-builder loopback registry cache round trip: Builder A exports
#      (--cache-to mode=max), fresh Builder CTRL builds without --cache-from as a
#      negative control, and fresh Builder B imports (--cache-from) and verifies
#      both the target step CACHED state and output correctness.
#
# Scope: proves the local BuildKit registry-cache mechanism on this host only.
# Authenticated remote registries and independent cross-machine/CI runners must
# be qualified separately.
#
# Run inside WSL from the repo root:  ./setup/verify.sh
# (On a Windows host with Docker Desktop:  KIT_ALLOW_LINUX=1 ./setup/verify.sh)
set -euo pipefail

REPO_ROOT=$(cd "$(dirname "$0")/.." && pwd)
cd "$REPO_ROOT"

KIT_LIB="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)/lib/common.sh"
# shellcheck source=lib/common.sh
source "$KIT_LIB"

kit_require_wsl2

info() { if _kit_color 1; then printf '\033[1;34m==> %s\033[0m\n' "$*"; else printf '==> %s\n' "$*"; fi; }
ok()   { if _kit_color 1; then printf '\033[1;32m  PASS  %s\033[0m\n' "$*"; else printf '  PASS  %s\n' "$*"; fi; }
bad()  { if _kit_color 2; then printf '\033[1;31m  FAIL  %s\033[0m\n' "$*" >&2; else printf '  FAIL  %s\n' "$*" >&2; fi; }
warn() { if _kit_color 2; then printf '\033[1;33m  WARN  %s\033[0m\n' "$*" >&2; else printf '  WARN  %s\n' "$*" >&2; fi; }

usage() {
  cat <<'USAGE'
Usage: setup/verify.sh [--runs <N>] [--skip-timing] [--builder <name>] [-h|--help]

Live mutating local verification: pulls pinned alpine/registry images if
absent, builds disposable test images, runs a temporary loopback registry:3
container, creates disposable Buildx docker-container builders, and cleans up
only resources created by this invocation on exit or interrupt.

Checks:
  1. Functional local layer cache + output correctness (step-specific CACHED)
  2. Timing characterization (cold vs repeated warm median/spread; non-fatal)
  3. Cross-builder loopback registry cache round trip with no-import control

Scope: proves the local BuildKit mechanism on this machine only. Authenticated
remote registries and independent cross-machine/CI runners require separate
qualification.

Options:
  --runs <N>        number of warm timing builds (1..20; default 3; env KIT_VERIFY_RUNS)
  --skip-timing     skip timing characterization (env KIT_VERIFY_SKIP_TIMING=1)
  --builder <name>  use an existing Buildx builder for Check 1/2 (never removed)
  -h, --help        this text

Env vars:
  KIT_VERIFY_PORT          loopback port for throwaway registry (1..65535; default random)
  KIT_VERIFY_RUNS          warm timing iterations (1..20; default 3)
  KIT_VERIFY_SKIP_TIMING   skip timing characterization (1)
  KIT_VERIFY_BUILDER       existing Buildx builder name for Check 1/2
  KIT_ALLOW_LINUX          allow running outside WSL2 (1)
USAGE
}

RUNS="${KIT_VERIFY_RUNS:-3}"
SKIP_TIMING="${KIT_VERIFY_SKIP_TIMING:-0}"
CUSTOM_BUILDER="${KIT_VERIFY_BUILDER:-}"

while [[ $# -gt 0 ]]; do
  case "$1" in
    --runs)
      [[ $# -ge 2 ]] || { warn "--runs requires a numeric argument"; usage >&2; exit 2; }
      RUNS="$2"; shift 2 ;;
    --runs=*)
      RUNS="${1#--runs=}"; shift ;;
    --skip-timing)
      SKIP_TIMING=1; shift ;;
    --builder)
      [[ $# -ge 2 ]] || { warn "--builder requires a builder name"; usage >&2; exit 2; }
      CUSTOM_BUILDER="$2"; shift 2 ;;
    --builder=*)
      CUSTOM_BUILDER="${1#--builder=}"; shift ;;
    -h|--help)
      usage; exit 0 ;;
    *)
      warn "Unknown option: $1"; usage >&2; exit 2 ;;
  esac
done

case "$RUNS" in
  ''|*[!0-9]*) bad "KIT_VERIFY_RUNS / --runs must be an integer (1-20), got: '$RUNS'"; exit 1 ;;
esac
if (( 10#$RUNS < 1 || 10#$RUNS > 20 )); then
  bad "KIT_VERIFY_RUNS / --runs out of range (1-20): '$RUNS'"
  exit 1
fi

if [[ -n "$CUSTOM_BUILDER" && ! "$CUSTOM_BUILDER" =~ ^[A-Za-z0-9][A-Za-z0-9._-]*$ ]]; then
  bad "Invalid builder name: '$CUSTOM_BUILDER'"
  exit 1
fi

# Dependabot does not read this script: keep both pins equal to templates/Dockerfile
# and cache-stack/docker-compose.registry.yml (tests/test-verify.sh enforces it).
VERIFY_ALPINE_IMAGE="alpine:3.25@sha256:69447917796609cfd4bc55d0e4989e311549510ca3c5ee4eb768e25dce5f78bc"
VERIFY_REGISTRY_IMAGE="registry:3@sha256:b16f50434f3fc0f545c4b340b166b0d80f229c027859729bff1407396d006586"
STEP_MARKER="STOKE_VERIFY_STEP_OK"

FAILURES=0
fail() { bad "$*"; FAILURES=$((FAILURES + 1)); }

PORT="${KIT_VERIFY_PORT:-$(( (RANDOM % 20000) + 30000 ))}"
# Guard: KIT_VERIFY_PORT is operator input flowing into a docker arg — keep it a valid port.
case "$PORT" in
  ''|*[!0-9]*) fail "KIT_VERIFY_PORT must be a numeric port (1-65535), got: '$PORT'"; exit 1 ;;
esac
if (( 10#$PORT < 1 || 10#$PORT > 65535 )); then
  fail "KIT_VERIFY_PORT out of range (1-65535): '$PORT'"
  exit 1
fi

RUN_RAND="$(head -c 4 /dev/urandom 2>/dev/null | od -An -tx1 2>/dev/null | tr -d ' \n' || true)"
[[ -n "$RUN_RAND" ]] || RUN_RAND="$RANDOM"
RUN_ID="$$-${RUN_RAND}"

WORK=""
REG_NAME="kit-verify-registry-${RUN_ID}"
BUILDER_LOCAL="kit-verify-local-${RUN_ID}"
BUILDER_A="kit-verify-a-${RUN_ID}"
BUILDER_CTRL="kit-verify-ctrl-${RUN_ID}"
BUILDER_B="kit-verify-b-${RUN_ID}"
LOCAL_TAG="kit-verify-local:${RUN_ID}"
CTRL_TAG="kit-verify-ctrl:${RUN_ID}"
IMPORT_TAG="kit-verify-import:${RUN_ID}"
CACHE_REF="127.0.0.1:${PORT}/kit-verify-${RUN_ID}:cache"

CREATED_LOCAL_BUILDER=0
CREATED_BUILDER_A=0
CREATED_BUILDER_CTRL=0
CREATED_BUILDER_B=0
CREATED_REG=0
CREATED_LOCAL_IMG=0
CREATED_CTRL_IMG=0
CREATED_IMPORT_IMG=0
CLEANED=0

cleanup() {
  [[ "$CLEANED" -eq 1 ]] && return 0
  CLEANED=1
  [[ "$CREATED_LOCAL_BUILDER" -eq 1 ]] && { docker buildx rm "$BUILDER_LOCAL" >/dev/null 2>&1 || true; }
  [[ "$CREATED_BUILDER_A" -eq 1 ]]     && { docker buildx rm "$BUILDER_A" >/dev/null 2>&1 || true; }
  [[ "$CREATED_BUILDER_CTRL" -eq 1 ]]  && { docker buildx rm "$BUILDER_CTRL" >/dev/null 2>&1 || true; }
  [[ "$CREATED_BUILDER_B" -eq 1 ]]     && { docker buildx rm "$BUILDER_B" >/dev/null 2>&1 || true; }
  [[ "$CREATED_REG" -eq 1 ]]           && { docker rm -f "$REG_NAME" >/dev/null 2>&1 || true; }
  [[ "$CREATED_LOCAL_IMG" -eq 1 ]]     && { docker rmi "$LOCAL_TAG" >/dev/null 2>&1 || true; }
  [[ "$CREATED_CTRL_IMG" -eq 1 ]]      && { docker rmi "$CTRL_TAG" >/dev/null 2>&1 || true; }
  [[ "$CREATED_IMPORT_IMG" -eq 1 ]]    && { docker rmi "$IMPORT_TAG" >/dev/null 2>&1 || true; }
  if [[ -n "$WORK" ]]; then rm -rf -- "$WORK"; fi
}
trap cleanup EXIT
trap 'cleanup; exit 130' INT
trap 'cleanup; exit 143' TERM

# Step-specific BuildKit --progress=plain log check: finds the step number `#N`
# matching <step_marker>, then requires `#N CACHED` in the same log (avoids
# false positives from unrelated `#2 [internal] ... CACHED` lines).
step_was_cached() {
  local log_file="$1" marker="$2" step_id
  step_id="$(awk -v m="$marker" '/^#[0-9]+[[:space:]]/ && index($0, m) { print $1; exit }' "$log_file" || true)"
  [[ -n "$step_id" ]] || return 1
  grep -qE "^${step_id}[[:space:]]+CACHED([[:space:]]|$)" "$log_file"
}

verify_container_output() {
  local image_tag="$1" expected_marker="$2" label="$3" out=""
  if ! out="$(docker run --rm "$image_tag" cat /out.txt 2>&1)"; then
    fail "$label: container output check failed ($out)"
    return 1
  fi
  if [[ "$out" == *"$expected_marker"* && "$out" == *"$STEP_MARKER"* ]]; then
    ok "$label: output verified ($STEP_MARKER + fixture marker)"
    return 0
  fi
  fail "$label: output mismatch (expected fixture marker + $STEP_MARKER, got: $out)"
  return 1
}

wait_for_registry() {
  [[ "${KIT_VERIFY_SKIP_NET_WAIT:-0}" == "1" ]] && return 0
  local ready=0
  for _ in $(seq 1 40); do
    if (exec 3<>"/dev/tcp/127.0.0.1/${PORT}") 2>/dev/null; then ready=1; break; fi
    sleep 0.25
  done
  [ "$ready" -eq 1 ]
}

# --- 0. environment & structured metadata ------------------------------------
info "Checking environment"

command -v docker >/dev/null || { fail "docker not found. Run setup/setup-engine.sh first."; exit 1; }
docker info >/dev/null 2>&1 || { fail "docker daemon unreachable (permission denied? see docs/faq.md)."; exit 1; }
ok "docker daemon reachable"

docker buildx version >/dev/null 2>&1 || { fail "buildx plugin missing (docker-buildx-plugin)."; exit 1; }
docker_ver="$(docker version --format '{{.Server.Version}}' 2>/dev/null || echo unknown)"
buildx_ver="$(docker buildx version | awk '{print $2}')"
fixture_rev="$(git rev-parse --short HEAD 2>/dev/null || echo unknown)"
host_plat="$(uname -m 2>/dev/null || echo unknown)"
ok "buildx present: ${buildx_ver} (docker=${docker_ver}, arch=${host_plat}, fixture_rev=${fixture_rev})"

case "$PWD" in
  /mnt/*) warn "Running from a Windows mount ($PWD). Builds will be slow - move the repo into the distro filesystem." ;;
  *)      ok "Repo lives on the Linux (ext4) filesystem" ;;
esac

if docker image inspect "$VERIFY_ALPINE_IMAGE" >/dev/null 2>&1; then
  base_pull_state="pre-cached"
else
  info "Pre-pulling pinned base image so cold build timing excludes network pull"
  docker pull "$VERIFY_ALPINE_IMAGE" >/dev/null 2>&1 || { fail "failed to pre-pull $VERIFY_ALPINE_IMAGE"; exit 1; }
  base_pull_state="pulled-in-setup"
fi

if [[ -n "$CUSTOM_BUILDER" ]]; then
  LOCAL_BUILDER="$CUSTOM_BUILDER"
else
  docker buildx create --name "$BUILDER_LOCAL" --driver docker-container --driver-opt network=host >/dev/null 2>&1 \
    || { fail "failed to create disposable local builder $BUILDER_LOCAL"; exit 1; }
  CREATED_LOCAL_BUILDER=1
  LOCAL_BUILDER="$BUILDER_LOCAL"
fi
info "Metadata: builder=${LOCAL_BUILDER} base_image=${base_pull_state} runs=${RUNS} skip_timing=${SKIP_TIMING}"

# --- 1. functional local layer cache + output correctness --------------------
info "Check 1/3: functional local layer cache + output correctness"

WORK=$(mktemp -d)
MARKER=$(head -c 16 /dev/urandom | od -An -tx1 | tr -d ' \n')
cat > "$WORK/Dockerfile" <<EOF
# syntax=docker/dockerfile:1
FROM ${VERIFY_ALPINE_IMAGE}
COPY marker /marker
RUN set -eu; cat /marker > /out.txt; echo "${STEP_MARKER}" >> /out.txt
FROM ${VERIFY_ALPINE_IMAGE}
COPY --from=0 /out.txt /out.txt
EOF
echo "$MARKER" > "$WORK/marker"

t() { date +%s%3N; }

t0=$(t)
docker buildx build --builder "$LOCAL_BUILDER" --progress=plain --load -t "$LOCAL_TAG" "$WORK" > "$WORK/local-cold.log" 2>&1 \
  || { fail "cold build failed"; tail -20 "$WORK/local-cold.log" || true; exit 1; }
t1=$(t)
CREATED_LOCAL_IMG=1
cold_ms=$((t1 - t0))

if step_was_cached "$WORK/local-cold.log" "$STEP_MARKER"; then
  fail "cold build unexpectedly reported $STEP_MARKER as CACHED"
else
  ok "cold build executed target step ($STEP_MARKER)"
fi
verify_container_output "$LOCAL_TAG" "$MARKER" "local cold build"

t2=$(t)
docker buildx build --builder "$LOCAL_BUILDER" --progress=plain --load -t "$LOCAL_TAG" "$WORK" > "$WORK/local-warm.log" 2>&1 \
  || { fail "warm build failed"; tail -20 "$WORK/local-warm.log" || true; exit 1; }
t3=$(t)
warm1_ms=$((t3 - t2))

if step_was_cached "$WORK/local-warm.log" "$STEP_MARKER"; then
  ok "warm build hit CACHED on target step ($STEP_MARKER)"
else
  fail "warm build did NOT hit CACHED on target step ($STEP_MARKER)"
  tail -30 "$WORK/local-warm.log" || true
fi
verify_container_output "$LOCAL_TAG" "$MARKER" "local warm build"

# --- 2. timing characterization (non-fatal on noisy hosts) -------------------
if [[ "$SKIP_TIMING" == "1" ]]; then
  info "Check 2/3: timing characterization skipped (--skip-timing)"
else
  info "Check 2/3: timing characterization (cold vs ${RUNS} warm runs; non-fatal on noise)"
  warm_samples=("$warm1_ms")
  for (( i = 2; i <= RUNS; i++ )); do
    ts=$(t)
    docker buildx build --builder "$LOCAL_BUILDER" --progress=plain --load -t "$LOCAL_TAG" "$WORK" > "$WORK/local-warm-${i}.log" 2>&1 \
      || { fail "warm timing run $i failed"; exit 1; }
    te=$(t)
    warm_samples+=("$((te - ts))")
  done

  sorted=()
  while IFS= read -r line; do
    sorted+=("$line")
  done < <(printf '%s\n' "${warm_samples[@]}" | sort -n)

  n="${#sorted[@]}"
  warm_min="${sorted[0]}"
  warm_max="${sorted[$((n - 1))]}"
  warm_median="${sorted[$((n / 2))]}"
  warm_spread="$((warm_max - warm_min))"
  info "Timing (ms): cold=${cold_ms} warm_samples=[${warm_samples[*]}] min=${warm_min} median=${warm_median} max=${warm_max} spread=${warm_spread}"

  if [[ "$warm_median" -lt "$cold_ms" ]]; then
    ok "layer cache timing: warm median (${warm_median} ms) < cold (${cold_ms} ms), spread=${warm_spread} ms"
  else
    warn "timing noisy (warm median ${warm_median} ms >= cold ${cold_ms} ms) — does not invalidate functional cache PASS"
  fi
fi

# --- 3. shared-registry cache round trip + no-import negative control --------
info "Check 3/3: loopback registry cache round trip (with no-import negative control)"

docker run -d --name "$REG_NAME" -p "127.0.0.1:${PORT}:5000" "$VERIFY_REGISTRY_IMAGE" >/dev/null
CREATED_REG=1
info "Throwaway registry on 127.0.0.1:${PORT} ($REG_NAME)"

wait_for_registry || { fail "throwaway registry never became reachable on ${PORT}"; exit 1; }

docker buildx create --name "$BUILDER_A" --driver docker-container --driver-opt network=host >/dev/null
CREATED_BUILDER_A=1
docker buildx build \
  --builder "$BUILDER_A" \
  --progress=plain \
  --cache-to "type=registry,ref=${CACHE_REF},mode=max" \
  "$WORK" > "$WORK/a.log" 2>&1 \
  || { fail "builder A: cache export failed (log kept below)"; tail -20 "$WORK/a.log" || true; exit 1; }
ok "builder A exported cache to loopback registry (mode=max)"

# Negative control: fresh builder WITHOUT --cache-from MUST rebuild target step.
docker buildx create --name "$BUILDER_CTRL" --driver docker-container --driver-opt network=host >/dev/null
CREATED_BUILDER_CTRL=1
docker buildx build \
  --builder "$BUILDER_CTRL" \
  --progress=plain \
  --load -t "$CTRL_TAG" \
  "$WORK" > "$WORK/ctrl.log" 2>&1 \
  || { fail "builder CTRL (negative control): build failed"; tail -20 "$WORK/ctrl.log" || true; exit 1; }
CREATED_CTRL_IMG=1
if step_was_cached "$WORK/ctrl.log" "$STEP_MARKER"; then
  fail "negative control (no --cache-from) unexpectedly reported $STEP_MARKER as CACHED"
else
  ok "negative control (no --cache-from) rebuilt target step ($STEP_MARKER) cold"
fi

# Importer: fresh builder WITH --cache-from MUST hit CACHED on target step and match output.
docker buildx create --name "$BUILDER_B" --driver docker-container --driver-opt network=host >/dev/null
CREATED_BUILDER_B=1
docker buildx build \
  --builder "$BUILDER_B" \
  --progress=plain \
  --cache-from "type=registry,ref=${CACHE_REF}" \
  --load -t "$IMPORT_TAG" \
  "$WORK" > "$WORK/b.log" 2>&1 \
  || { fail "builder B: cache import failed (log kept below)"; tail -20 "$WORK/b.log" || true; exit 1; }
CREATED_IMPORT_IMG=1

if step_was_cached "$WORK/b.log" "$STEP_MARKER"; then
  ok "builder B (fresh, empty store) hit CACHED on target step ($STEP_MARKER) via --cache-from"
  verify_container_output "$IMPORT_TAG" "$MARKER" "builder B cache import"
else
  fail "builder B did NOT hit CACHED on target step ($STEP_MARKER) - registry cache round trip broken"
  tail -30 "$WORK/b.log" || true
fi

# --- summary -----------------------------------------------------------------
echo ""
if [ "$FAILURES" -eq 0 ]; then
  info "LOCAL MECHANISM PASS - local layer cache and loopback registry cache round trip verified on this host."
  info "Scope note: Authenticated remote registries and independent cross-machine/CI runners must be qualified separately."
else
  info "$FAILURES check(s) failed - see docs/faq.md."
  exit 1
fi
