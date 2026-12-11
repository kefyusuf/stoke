#!/usr/bin/env bash
# S7 - build wrapper contract (templates/build.sh)
#
# The cache wrapper is the kit's daily-driver command, so its defaults
# must be project-aware:
#   CACHE_REF default = 127.0.0.1:5000/<dirname>:buildcache (no more shared
#   "myapp" ref across projects); .env can supply config (allowlisted keys,
#   parsed literally - never eval'd); explicit env beats .env; `--` passes
#   extra buildx args through verbatim.

set -u
HERE="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
source "$HERE/lib.sh"

BUILD="$HERE/../templates/build.sh"
B_ENV=""

# b_run <dir> [args...] — runs build.sh inside <dir> with a logging docker
# stub; sets B_OUT / B_RC. Optional single "VAR=val" via B_ENV global.
b_run() {
  local dir="$1"; shift
  sandbox_new
  sandbox_path
  stub_cmd docker ''
  B_OUT="$( ( cd "$dir" || exit
             for pair in ${B_ENV:-}; do export "${pair%%=*}"="${pair#*=}"; done
             bash "$BUILD" "$@" </dev/null ) 2>&1 )"
  B_RC=$?
}

# new_project <name> — fresh project dir with a minimal Dockerfile.
new_project() {
  local dir; dir="$("$REAL_MKTEMP" -d)/$1"
  mkdir -p "$dir"
  printf 'FROM scratch\n' > "$dir/Dockerfile"
  printf '%s' "$dir"
}

# --- defaults -----------------------------------------------------------------

proj="$(new_project proj-alpha)"
b_run "$proj"
t "default CACHE_REF derives from the project dir name" \
  assert_contains "$(sandbox_calls)" "ref=127.0.0.1:5000/proj-alpha:buildcache"
t "buildx build invoked" assert_contains "$(sandbox_calls)" "buildx"

# --- .env layer ------------------------------------------------------------------

proj="$(new_project proj-beta)"
printf 'CACHE_REF=127.0.0.1:5000/envfile:buildcache\n' > "$proj/.env"
b_run "$proj"
t ".env supplies CACHE_REF when env unset" \
  assert_contains "$(sandbox_calls)" "ref=127.0.0.1:5000/envfile:buildcache"

proj="$(new_project proj-gamma)"
printf 'CACHE_REF=127.0.0.1:5000/envfile2:buildcache\n' > "$proj/.env"
B_ENV="CACHE_REF=127.0.0.1:5000/explicit:buildcache"
b_run "$proj"
t "explicit env beats .env" \
  assert_contains "$(sandbox_calls)" "ref=127.0.0.1:5000/explicit:buildcache"
B_ENV=""

# .env is untrusted input: unknown keys are ignored, values never eval'd
proj="$(new_project proj-delta)"
printf 'EVIL=$(touch %s/pwned)\nCACHE_REF=127.0.0.1:5000/delta:buildcache\n' "$proj" > "$proj/.env"
b_run "$proj"
t "unknown .env keys ignored, values not eval'd" \
  bash -c '[[ ! -e "$1" ]]' _ "$proj/pwned"
t "allowlisted .env key still applied" \
  assert_contains "$(sandbox_calls)" "ref=127.0.0.1:5000/delta:buildcache"

# --- passthrough and validation ----------------------------------------------------

proj="$(new_project proj-eps)"
b_run "$proj" -- --platform linux/arm64
t "-- passes buildx args through verbatim" \
  assert_contains "$(sandbox_calls)" "--platform linux/arm64"

proj="$(new_project proj-zeta)"
b_run "$proj"
t "PUSH default is --load (no push)" \
  assert_contains "$(sandbox_calls)" "--load"

proj="$(new_project proj-eta)"
B_ENV="PUSH=1"
b_run "$proj"
t "PUSH=1 without IMAGE aborts" assert_eq "1" "$B_RC"
B_ENV=""

proj="$(new_project proj-theta)"
B_ENV="PUSH=1 IMAGE=127.0.0.1:5000/proj-theta:latest"
b_run "$proj"
t "PUSH=1 with IMAGE pushes and tags" \
  assert_contains "$(sandbox_calls)" "--push"
B_ENV=""

# --- .env precedence for ALL keys (PUSH/DOCKERFILE/CONTEXT used to be dead) ---------

proj="$(new_project proj-iota)"
printf 'PUSH=1\nIMAGE=127.0.0.1:5000/iota:1\n' > "$proj/.env"
b_run "$proj"
t ".env PUSH=1 is honored" assert_contains "$(sandbox_calls)" "--push"

proj="$(new_project proj-kappa)"
printf 'PUSH=1\nIMAGE=127.0.0.1:5000/kappa:1\n' > "$proj/.env"
B_ENV="PUSH=0"
b_run "$proj"
t "explicit PUSH=0 overrides .env PUSH=1" assert_contains "$(sandbox_calls)" "--load"
B_ENV=""

proj="$(new_project proj-lambda)"
printf 'FROM scratch\n' > "$proj/Dockerfile.alt"
printf 'DOCKERFILE=Dockerfile.alt\nCONTEXT=src\n' > "$proj/.env"
b_run "$proj"
t ".env DOCKERFILE is honored" assert_contains "$(sandbox_calls)" "--file Dockerfile.alt"
t ".env CONTEXT is honored" assert_contains "$(sandbox_calls)" " src"

proj="$(new_project proj-mu)"
printf 'CACHE_REF="127.0.0.1:5000/quoted:buildcache"\n' > "$proj/.env"
b_run "$proj"
t ".env surrounding quotes are stripped" \
  assert_contains "$(sandbox_calls)" "ref=127.0.0.1:5000/quoted:buildcache,mode=max"

proj="$(new_project My_App)"
b_run "$proj"
t "default CACHE_REF is lowercased" \
  assert_contains "$(sandbox_calls)" "ref=127.0.0.1:5000/my_app:buildcache"

# --- validation: .env is untrusted ------------------------------------------------

proj="$(new_project proj-nu)"
printf 'CACHE_REF=x,type=local,dest=/tmp/out\n' > "$proj/.env"
b_run "$proj"
t "CACHE_REF with commas (option injection) is rejected" assert_eq "1" "$B_RC"
t "rejected CACHE_REF never reaches docker" assert_eq "" "$(sandbox_calls)"

proj="$(new_project proj-xi)"
printf 'PUSH=true\n' > "$proj/.env"
b_run "$proj"
t "PUSH other than 0/1 is rejected" assert_eq "1" "$B_RC"

proj="$(new_project proj-omicron)"
printf 'CONTEXT=--output=type=local\n' > "$proj/.env"
b_run "$proj"
t "CONTEXT starting with '-' is rejected" assert_eq "1" "$B_RC"

proj="$(new_project proj-pi)"
printf 'DOCKERFILE=-fDockerfile\n' > "$proj/.env"
b_run "$proj"
t "DOCKERFILE starting with '-' is rejected" assert_eq "1" "$B_RC"

# --- argument handling ----------------------------------------------------------------

proj="$(new_project proj-rho)"
b_run "$proj" --target prod
t "args without '--' are rejected (not silently dropped)" assert_eq "2" "$B_RC"
t "rejected args never reach docker" assert_eq "" "$(sandbox_calls)"

b_run "$proj" --help
t "--help exits 0" assert_eq "0" "$B_RC"
t "--help explains the -- passthrough" assert_contains "$B_OUT" "--"

# --- build.ps1 parity (static contract; real runs are covered by manual/Windows E2E) ---

PS1_TXT="$(cat "$HERE/../templates/build.ps1")"
t "build.ps1 disables positional binding" \
  assert_contains "$PS1_TXT" "PositionalBinding = \$false"
t "build.ps1 validates CACHE_REF against option injection" \
  assert_contains "$PS1_TXT" "Invalid CACHE_REF"
t "build.ps1 validates PUSH is 0 or 1" assert_contains "$PS1_TXT" "must be 0 or 1"
t "build.ps1 rejects leading '-' in DOCKERFILE/CONTEXT" \
  assert_contains "$PS1_TXT" "must not start with '-'"
no_zero_sentinel() { [[ "$PS1_TXT" != *'$Push -eq "0"'* ]]; }
t "build.ps1 no longer uses the PUSH=0 sentinel hack" no_zero_sentinel
t "build.ps1 exposes CacheMode parameter" assert_contains "$PS1_TXT" '$CacheMode'
t "build.ps1 exposes CacheFromRef parameter" assert_contains "$PS1_TXT" '$CacheFromRef'
t "build.ps1 exposes CacheToRef parameter" assert_contains "$PS1_TXT" '$CacheToRef'
t "build.ps1 handles CACHE_MODE=ro" assert_contains "$PS1_TXT" 'CACHE_MODE=ro'

# --- Issue #45: explicit cache modes (rw | ro | off) + split refs + redaction --

no_cache_to() { [[ "$(sandbox_calls)" != *"--cache-to"* ]]; }
no_cache_from() { [[ "$(sandbox_calls)" != *"--cache-from"* ]]; }

proj="$(new_project proj-ro-ref)"
B_ENV="CACHE_MODE=ro CACHE_REF=ghcr.io/org/app:buildcache"
b_run "$proj"
t "CACHE_MODE=ro imports from CACHE_REF" \
  assert_contains "$(sandbox_calls)" "--cache-from=type=registry,ref=ghcr.io/org/app:buildcache"
t "CACHE_MODE=ro never emits --cache-to" no_cache_to
t "CACHE_MODE=ro defaults to --load when PUSH=0" \
  assert_contains "$(sandbox_calls)" "--load"
B_ENV=""

proj="$(new_project proj-ro-from)"
B_ENV="CACHE_MODE=ro CACHE_FROM_REF=ghcr.io/org/app:buildcache"
b_run "$proj"
t "CACHE_MODE=ro honors CACHE_FROM_REF" \
  assert_contains "$(sandbox_calls)" "--cache-from=type=registry,ref=ghcr.io/org/app:buildcache"
t "CACHE_MODE=ro with CACHE_FROM_REF never emits --cache-to" no_cache_to
B_ENV=""

proj="$(new_project proj-ro-push)"
B_ENV="CACHE_MODE=ro CACHE_FROM_REF=ghcr.io/org/app:buildcache PUSH=1 IMAGE=ghcr.io/org/app:sha1"
b_run "$proj"
t "PUSH=1 with CACHE_MODE=ro still pushes image" \
  assert_contains "$(sandbox_calls)" "--push"
t "PUSH=1 with CACHE_MODE=ro still emits no --cache-to" no_cache_to
B_ENV=""

proj="$(new_project proj-split-explicit)"
B_ENV="CACHE_FROM_REF=ghcr.io/org/app:buildcache CACHE_TO_REF=127.0.0.1:5000/local:buildcache"
b_run "$proj"
t "split refs: imports from CACHE_FROM_REF" \
  assert_contains "$(sandbox_calls)" "--cache-from=type=registry,ref=ghcr.io/org/app:buildcache"
t "split refs: exports to CACHE_TO_REF" \
  assert_contains "$(sandbox_calls)" "--cache-to=type=registry,ref=127.0.0.1:5000/local:buildcache,mode=max"
B_ENV=""

proj="$(new_project proj-split-safe)"
B_ENV="CACHE_FROM_REF=ghcr.io/org/app:buildcache"
b_run "$proj"
t "CACHE_FROM_REF alone imports from remote ref" \
  assert_contains "$(sandbox_calls)" "--cache-from=type=registry,ref=ghcr.io/org/app:buildcache"
t "CACHE_FROM_REF alone falls back --cache-to to local CACHE_REF (never remote ref)" \
  assert_contains "$(sandbox_calls)" "--cache-to=type=registry,ref=127.0.0.1:5000/proj-split-safe:buildcache,mode=max"
B_ENV=""

proj="$(new_project proj-off)"
B_ENV="CACHE_MODE=off"
b_run "$proj"
t "CACHE_MODE=off omits --cache-from" no_cache_from
t "CACHE_MODE=off omits --cache-to" no_cache_to
B_ENV=""

proj="$(new_project proj-env-ro)"
printf 'CACHE_MODE=ro\nCACHE_FROM_REF=ghcr.io/org/env:buildcache\n' > "$proj/.env"
b_run "$proj"
t ".env CACHE_MODE=ro and CACHE_FROM_REF honored" \
  assert_contains "$(sandbox_calls)" "--cache-from=type=registry,ref=ghcr.io/org/env:buildcache"
t ".env CACHE_MODE=ro emits no --cache-to" no_cache_to

B_ENV="CACHE_MODE=rw"
b_run "$proj"
t "explicit CACHE_MODE=rw overrides .env CACHE_MODE=ro" \
  assert_contains "$(sandbox_calls)" "--cache-to=type=registry,ref=127.0.0.1:5000/proj-env-ro:buildcache,mode=max"
B_ENV=""

# Invalid combinations rejected before invoking docker
proj="$(new_project proj-bad-mode)"
B_ENV="CACHE_MODE=invalid"
b_run "$proj"
t "invalid CACHE_MODE rejected with exit 1" assert_eq "1" "$B_RC"
t "invalid CACHE_MODE never invokes docker" assert_eq "" "$(sandbox_calls)"
B_ENV=""

proj="$(new_project proj-ro-to)"
B_ENV="CACHE_MODE=ro CACHE_TO_REF=127.0.0.1:5000/nope:buildcache"
b_run "$proj"
t "CACHE_MODE=ro with CACHE_TO_REF rejected with exit 1" assert_eq "1" "$B_RC"
t "CACHE_MODE=ro + CACHE_TO_REF never invokes docker" assert_eq "" "$(sandbox_calls)"
B_ENV=""

proj="$(new_project proj-off-from)"
B_ENV="CACHE_MODE=off CACHE_FROM_REF=ghcr.io/org/app:buildcache"
b_run "$proj"
t "CACHE_MODE=off with CACHE_FROM_REF rejected with exit 1" assert_eq "1" "$B_RC"
t "CACHE_MODE=off + CACHE_FROM_REF never invokes docker" assert_eq "" "$(sandbox_calls)"
B_ENV=""

proj="$(new_project proj-bad-from-comma)"
B_ENV="CACHE_FROM_REF=x,type=local"
b_run "$proj"
t "CACHE_FROM_REF option injection rejected" assert_eq "1" "$B_RC"
t "rejected CACHE_FROM_REF never invokes docker" assert_eq "" "$(sandbox_calls)"
B_ENV=""

proj="$(new_project proj-bad-to-comma)"
B_ENV="CACHE_TO_REF=x,type=local"
b_run "$proj"
t "CACHE_TO_REF option injection rejected" assert_eq "1" "$B_RC"
t "rejected CACHE_TO_REF never invokes docker" assert_eq "" "$(sandbox_calls)"
B_ENV=""

# Secret-bearing buildx args passed verbatim to docker, redacted from printed trace
proj="$(new_project proj-redact)"
b_run "$proj" -- --build-arg API_TOKEN=supersecret --build-arg=OTHER=hiddenval --secret id=tok,src=/tmp/secretfile
t "verbatim --build-arg passed to docker" \
  assert_contains "$(sandbox_calls)" "API_TOKEN=supersecret"
t "verbatim --secret passed to docker" \
  assert_contains "$(sandbox_calls)" "id=tok,src=/tmp/secretfile"
no_secret_in_trace() { [[ "$B_OUT" != *"supersecret"* && "$B_OUT" != *"hiddenval"* && "$B_OUT" != *"/tmp/secretfile"* ]]; }
t "printed docker trace redacts --build-arg and --secret values" no_secret_in_trace

suite_done "build-sh"
