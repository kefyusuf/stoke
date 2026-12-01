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
  B_OUT="$( ( cd "$dir"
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
printf 'EVIL=$(rm -rf /tmp/should-not-run)\nCACHE_REF=127.0.0.1:5000/delta:buildcache\n' > "$proj/.env"
b_run "$proj"
t "unknown .env keys ignored, values not eval'd" \
  assert_eq "0" "$(grep -c 'rm -rf' <<<"$(sandbox_calls)")"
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

suite_done "build-sh"
