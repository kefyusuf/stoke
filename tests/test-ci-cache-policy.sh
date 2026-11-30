#!/usr/bin/env bash
# Static contract checks for the kit's cache access policy.
#
# Policy: the shared cache ref has ONE trusted writer (the default branch in
# CI, or the developer's own local registry). Untrusted builds (PRs / MRs)
# IMPORT only - a broken or malicious PR can never refresh the shared cache.
# The registry templates already enforce this; these checks pin it so a
# well-meaning edit cannot silently drop the guard. The gha variant must
# document GitHub's cache write restrictions (read-only triggers).

set -u
HERE="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
source "$HERE/lib.sh"

CI_DIR="$HERE/../ci"
WF_CI="$HERE/../.github/workflows/ci.yml"
GHA_REG="$CI_DIR/github-actions.yml"
GHA_NATIVE="$CI_DIR/github-actions-gha.yml"
GITLAB="$CI_DIR/gitlab-ci.yml"

# gha_job_block <file> <job> — a top-level job block under `jobs:`.
gha_job_block() {
  awk -v j="  $2:" '$0 == j { f=1; next } f && /^  [a-zA-Z0-9_-]+:/ { exit } f { print }' "$1"
}

# gha_step_block <file> <marker> — a GitHub Actions step: from the marker line
# to the next sibling step or next job.
gha_step_block() {
  awk -v m="$2" 'index($0, m) { f=1; next } f && (/^      - name:/ || /^  [a-zA-Z0-9_-]+:/) { exit } f { print }' "$1"
}

# gitlab_job_block <file> <job> — from a top-level job key to the next one.
gitlab_job_block() {
  awk -v j="$2:" '$0 == j { f=1; next } f && /^[a-z]/ { exit } f { print }' "$1"
}

gha_reg_txt="$(cat "$GHA_REG")"
gha_native_txt="$(cat "$GHA_NATIVE")"
pr_job="$(gha_job_block "$GHA_REG" "build-pr")"
main_job="$(gha_job_block "$GHA_REG" "build-main")"
gha_native_job="$(gha_job_block "$GHA_NATIVE" "build")"
pr_block="$(gha_step_block "$GHA_REG" "Build (PR")"
main_block="$(gha_step_block "$GHA_REG" "Build (main")"
mr_block="$(gitlab_job_block "$GITLAB" "build:merge-request")"
default_block="$(gitlab_job_block "$GITLAB" "build:default-branch")"

# --- registry backend (GitHub Actions): split jobs + least privilege -----------

t "github-actions sets top-level permissions: {}" \
  assert_contains "$gha_reg_txt" "permissions: {}"
t "build-pr job runs only on pull_request" \
  assert_contains "$pr_job" "if: github.event_name == 'pull_request'"
t "build-pr grants packages: read" assert_contains "$pr_job" "packages: read"
no_pr_packages_write() { [[ "$pr_job" != *"packages: write"* ]]; }
t "build-pr never grants packages: write" no_pr_packages_write
t "build-pr sets persist-credentials: false" \
  assert_contains "$pr_job" "persist-credentials: false"
t "build-pr logs in only for same-repo PRs" \
  assert_contains "$pr_job" "github.event.pull_request.head.repo.full_name == github.repository"
t "PR build imports the cache" assert_contains "$pr_block" "cache-from"
no_pr_export() { [[ "$pr_block" != *cache-to* ]]; }
t "PR build never exports the cache" no_pr_export
no_pr_push() { [[ "$pr_block" != *"push: true"* ]]; }
t "PR build never pushes images" no_pr_push

t "build-main job skips pull_request" \
  assert_contains "$main_job" "if: github.event_name != 'pull_request'"
t "build-main grants packages: write" assert_contains "$main_job" "packages: write"
t "build-main sets persist-credentials: false" \
  assert_contains "$main_job" "persist-credentials: false"
t "main build imports the cache" assert_contains "$main_block" "cache-from"
t "main build refreshes the shared cache (mode=max)" \
  assert_contains "$main_block" "cache-to"
t "main export uses mode=max" assert_contains "$main_block" "mode=max"

# --- registry backend (GitLab): same policy -------------------------------------

base_block="$(awk '/^\.build-base:/ { f=1; next } f && /^[a-z.]/ { exit } f { print }' "$GITLAB")"
gitlab_txt="$(cat "$GITLAB")"

t "MR build imports the cache" assert_contains "$mr_block" "cache-from"
no_mr_export() { [[ "$mr_block" != *cache-to* ]]; }
t "MR build never exports the cache" no_mr_export
no_mr_push() { [[ "$mr_block" != *--push* ]]; }
t "MR build never pushes images" no_mr_push
no_mr_write_creds() { [[ "$mr_block" != *CI_REGISTRY_PASSWORD* ]]; }
t "MR build does not use write-scoped CI_REGISTRY_PASSWORD" no_mr_write_creds
no_base_login() { [[ "$base_block" != *"docker login"* ]]; }
t "GitLab .build-base does not log in with write credentials" no_base_login
t "default-branch build authenticates before push/export" \
  assert_contains "$default_block" "docker login"
t "default-branch build refreshes the shared cache" \
  assert_contains "$default_block" "cache-to"

distinct_gitlab_digests() {
  local cli_digest dind_digest
  cli_digest="$(awk '/^[[:space:]]*image:/ { sub(/.*@/, "", $2); print $2; exit }' "$GITLAB")"
  dind_digest="$(awk '/dind@sha256:/ { sub(/.*@/, "", $0); gsub(/[[:space:]"\x27]+$/, "", $0); print; exit }' "$GITLAB")"
  [[ "$cli_digest" =~ ^sha256:[0-9a-f]{64}$ ]] || return 1
  [[ "$dind_digest" =~ ^sha256:[0-9a-f]{64}$ ]] || return 1
  [[ "$cli_digest" != "$dind_digest" ]]
}
t "GitLab CLI and DinD images use distinct verified digests" distinct_gitlab_digests
t "GitLab CI sets DOCKER_HOST for DinD TLS" assert_contains "$gitlab_txt" "DOCKER_HOST"
t "GitLab CI sets DOCKER_TLS_VERIFY" assert_contains "$gitlab_txt" "DOCKER_TLS_VERIFY"
t "GitLab CI sets DOCKER_CERT_PATH" assert_contains "$gitlab_txt" "DOCKER_CERT_PATH"
t "GitLab CI pins BuildKit builder image by digest" \
  assert_contains "$gitlab_txt" "moby/buildkit:buildx-stable-1@sha256:"
t "GitLab CI passes --driver-opt for BuildKit builder" \
  assert_contains "$gitlab_txt" "--driver-opt"

t "docs/faq.md documents insecure-registries" \
  assert_contains "$(cat "$HERE/../docs/faq.md")" "insecure-registries"
t "docs/faq.tr.md documents insecure-registries" \
  assert_contains "$(cat "$HERE/../docs/faq.tr.md")" "insecure-registries"

# --- gha backend: platform isolation + permissions + scope + pin sync ----------

t "gha template sets top-level permissions: {}" \
  assert_contains "$gha_native_txt" "permissions: {}"
t "gha template job grants contents: read" \
  assert_contains "$gha_native_job" "contents: read"
t "gha template job grants actions: write" \
  assert_contains "$gha_native_job" "actions: write"
t "gha template sets persist-credentials: false" \
  assert_contains "$gha_native_job" "persist-credentials: false"
t "gha template keeps cache export (platform isolates PR writes)" \
  assert_contains "$gha_native_txt" "cache-to: type=gha"
t "gha template sets explicit scope in cache-from" \
  assert_contains "$gha_native_txt" "cache-from: type=gha,scope="
t "gha template sets explicit scope in cache-to" \
  assert_contains "$gha_native_txt" "cache-to: type=gha,mode=max,scope="
t "gha template documents read-only cache triggers" \
  assert_contains "$gha_native_txt" "pull_request_target"
t "gha template names the multi-image scope pitfall" \
  assert_contains "$gha_native_txt" "default scope"

action_pin_matches_ci() {
  local action="$1" file="$2" expected found
  expected="$(grep -oE "${action}@[0-9a-f]{40}" "$WF_CI" | head -n1 || true)"
  [[ -n "$expected" ]] || return 1
  found="$(grep -oE "${action}@[^[:space:]]+" "$file" | sort -u || true)"
  [[ "$found" == "$expected" ]]
}

login_pin_is_sha() {
  local found
  found="$(grep -oE 'docker/login-action@[^[:space:]]+' "$GHA_REG" | sort -u || true)"
  [[ "$found" =~ ^docker/login-action@[0-9a-f]{40}$ ]]
}

for act in "actions/checkout" "docker/setup-buildx-action" "docker/build-push-action"; do
  t "github-actions pins $act to match ci.yml" action_pin_matches_ci "$act" "$GHA_REG"
  t "github-actions-gha pins $act to match ci.yml" action_pin_matches_ci "$act" "$GHA_NATIVE"
done
t "github-actions pins docker/login-action by 40-char SHA" login_pin_is_sha

# --- wrappers: trusted-local tools, always export -------------------------------

t "build.sh declares its trust boundary" \
  assert_contains "$(cat "$HERE/../templates/build.sh")" "trusted-local"
t "build.ps1 declares its trust boundary" \
  assert_contains "$(cat "$HERE/../templates/build.ps1")" "trusted-local"

suite_done "ci-cache-policy"