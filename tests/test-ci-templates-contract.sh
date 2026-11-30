#!/usr/bin/env bash
# Static contract checks for CI template matrix target, ci-ok allowlist,
# and templates/Dockerfile digest pinning & non-root USER.
set -u
HERE="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
source "$HERE/lib.sh"

CI_YML="$HERE/../.github/workflows/ci.yml"
GENERIC_DF="$HERE/../templates/Dockerfile"

# Extract a top-level job block under `jobs:` from .github/workflows/ci.yml.
ci_job_block() {
  awk -v j="  $2:" '$0 == j { f=1; next } f && /^  [a-zA-Z0-9_-]+:/ { exit } f { print }' "$1"
}

templates_job="$(ci_job_block "$CI_YML" "templates")"
generic_job="$(ci_job_block "$CI_YML" "generic-template")"
ci_ok_job="$(ci_job_block "$CI_YML" "ci-ok")"
df_txt="$(cat "$GENERIC_DF")"

# --- templates matrix target ---------------------------------------------------

t "templates job passes target: matrix.target to build-push-action" \
  assert_contains "$templates_job" "target: \${{ matrix.target }}"

# --- generic templates/Dockerfile CI job ---------------------------------------

t "ci.yml defines generic-template job" assert_contains "$(cat "$CI_YML")" "  generic-template:"
t "generic-template builds ./templates/Dockerfile" \
  assert_contains "$generic_job" "file: ./templates/Dockerfile"
t "generic-template smokes the built container" \
  assert_contains "$generic_job" "docker run --rm kit-generic:final"

# --- ci-ok merge gate allowlist ------------------------------------------------

t "ci-ok needs includes generic-template" \
  assert_contains "$ci_ok_job" "needs: [lint, secrets, templates, generic-template]"
t "ci-ok checks lint.result != success" \
  assert_contains "$ci_ok_job" "needs.lint.result != 'success'"
t "ci-ok checks secrets.result != success" \
  assert_contains "$ci_ok_job" "needs.secrets.result != 'success'"
t "ci-ok checks templates.result != success" \
  assert_contains "$ci_ok_job" "needs.templates.result != 'success'"
t "ci-ok checks generic-template.result != success" \
  assert_contains "$ci_ok_job" "needs.generic-template.result != 'success'"
no_denylist() { [[ "$ci_ok_job" != *"contains(needs.*.result, 'failure')"* ]]; }
t "ci-ok no longer uses failure denylist" no_denylist

# --- templates/Dockerfile pinning & non-root USER ------------------------------

all_alpine_pinned() {
  ! grep -Eq '^FROM alpine:[^@ ]+([[:space:]]|$)' "$GENERIC_DF"
}
t "templates/Dockerfile pins every FROM alpine stage by digest" all_alpine_pinned
t "templates/Dockerfile uses alpine:3.24@sha256" \
  assert_contains "$df_txt" "FROM alpine:3.24@sha256:"
t "templates/Dockerfile runs final stage as numeric non-root USER" \
  assert_contains "$df_txt" "USER 65534:65534"

suite_done "ci-templates-contract"
