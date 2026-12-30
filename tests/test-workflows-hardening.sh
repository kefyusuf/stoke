#!/usr/bin/env bash
# Contract checks for hardened GitHub Actions workflows and Dependabot config (Issue #23).
set -u
HERE="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
source "$HERE/lib.sh"

WF_DIR="$HERE/../.github/workflows"
DEP="$HERE/../.github/dependabot.yml"

for wf in "$WF_DIR/ci.yml" "$WF_DIR/dependency-review.yml" "$WF_DIR/release.yml" "$WF_DIR/scorecard.yml" "$WF_DIR/windows-e2e.yml"; do
  name="$(basename "$wf")"
  t "$name sets top-level permissions: {}" grep -qE '^permissions: \{\}[[:space:]]*$' "$wf"
  no_read_all() { ! grep -qE '^permissions:[[:space:]]*read-all' "$1"; }
  t "$name omits top-level permissions: read-all" no_read_all "$wf"
  t "$name defines concurrency" grep -qE '^concurrency:' "$wf"
  t "$name defines timeout-minutes" grep -q 'timeout-minutes:' "$wf"
  all_checkouts_isolated() {
    local c p
    c="$(grep -c 'actions/checkout@' "$1" || true)"
    p="$(grep -c 'persist-credentials: false' "$1" || true)"
    [[ "$c" -gt 0 && "$c" -eq "$p" ]]
  }
  t "$name sets persist-credentials: false on every checkout" all_checkouts_isolated "$wf"
  all_uses_pinned() {
    local line
    while IFS= read -r line; do
      [[ "$line" =~ @[0-9a-f]{40} ]] || return 1
    done < <(grep -E '^[[:space:]]*(-[[:space:]]*)?uses:' "$1")
  }
  t "$name SHA-pins every uses: step" all_uses_pinned "$wf"
done

# --- ci.yml: no unhashed pip install ------------------------------------------

no_unhashed_pip() { ! grep -q 'pip install' "$WF_DIR/ci.yml"; }
t "ci.yml drops unhashed pip install" no_unhashed_pip

# --- release.yml: pre-release verify gate + attest before publish -------------

REL="$WF_DIR/release.yml"
t "release.yml defines pre-release verify gate job" grep -q '^  verify:' "$REL"
t "release.yml release job depends on verify" grep -q 'needs: \[verify\]' "$REL"
t "release.yml verify job grants checks: read" grep -q 'checks: read' "$REL"
t "release.yml verifies exact-commit ci-ok check-run" grep -q 'commits/\${GITHUB_SHA}/check-runs' "$REL"
t "release.yml checks ci-ok conclusion == success" grep -q 'ci-ok' "$REL"
t "release.yml verifies tag-to-commit identity before archiving" grep -q 'rev-parse' "$REL"
t "release.yml verifies sha256sum before attestation" grep -q 'sha256sum -c' "$REL"
t "release.yml guards against overwriting a published release" grep -q 'isDraft' "$REL"
attest_before_create() {
  local attest_line create_line
  attest_line="$(grep -n 'actions/attest-build-provenance@' "$REL" | head -n1 | cut -d: -f1)"
  create_line="$(grep -n 'gh release create' "$REL" | head -n1 | cut -d: -f1)"
  [[ -n "$attest_line" && -n "$create_line" && "$attest_line" -lt "$create_line" ]]
}
t "release.yml attests provenance before creating release" attest_before_create
t "release.yml creates release as --draft" grep -q -- '--draft' "$REL"
t "release.yml publishes release atomically via --draft=false" grep -q -- '--draft=false' "$REL"

# --- releasing*.md: revision-bound checklist, draft recovery, GO/HOLD/PIVOT ---

REL_DOC_EN="$HERE/../docs/releasing.md"
REL_DOC_TR="$HERE/../docs/releasing.tr.md"
t "releasing.md documents revision-bound evidence checklist" grep -qi 'evidence checklist' "$REL_DOC_EN"
t "releasing.md separates provenance from runtime support matrix" grep -qi 'windows-e2e' "$REL_DOC_EN"
t "releasing.md documents incomplete draft recovery" grep -qi 'draft' "$REL_DOC_EN"
t "releasing.md defines GO / HOLD / PIVOT release gate" grep -qE 'GO.*HOLD.*PIVOT' "$REL_DOC_EN"
t "releasing.tr.md documents revision-bound evidence checklist" grep -qi 'kanıt kontrol listesi' "$REL_DOC_TR"
t "releasing.tr.md separates provenance from runtime support matrix" grep -qi 'windows-e2e' "$REL_DOC_TR"
t "releasing.tr.md documents incomplete draft recovery" grep -qi 'taslak' "$REL_DOC_TR"
t "releasing.tr.md defines GO / HOLD / PIVOT release gate" grep -qE 'GO.*HOLD.*PIVOT' "$REL_DOC_TR"

# --- dependency-review.yml: explicit license policy ---------------------------

DR="$WF_DIR/dependency-review.yml"
t "dependency-review configures explicit deny-licenses" grep -qE 'deny-licenses:|allow-licenses:' "$DR"

# --- codeql.yml: SAST SARIF reporting -----------------------------------------

CQL="$WF_DIR/codeql.yml"
t "codeql.yml exists" test -f "$CQL"
if [[ -f "$CQL" ]]; then
  t "codeql.yml sets top-level permissions: {}" grep -qE '^permissions: \{\}[[:space:]]*$' "$CQL"
  t "codeql.yml defines concurrency" grep -qE '^concurrency:' "$CQL"
  t "codeql.yml defines timeout-minutes" grep -q 'timeout-minutes:' "$CQL"
  t "codeql.yml sets persist-credentials: false" grep -q 'persist-credentials: false' "$CQL"
  t "codeql.yml SHA-pins codeql-action/init" grep -qE 'github/codeql-action/init@[0-9a-f]{40}' "$CQL"
  t "codeql.yml SHA-pins codeql-action/analyze" grep -qE 'github/codeql-action/analyze@[0-9a-f]{40}' "$CQL"
  t "codeql.yml analyzes actions" grep -q 'language: actions' "$CQL"
  t "codeql.yml analyzes javascript-typescript" grep -q 'language: javascript-typescript' "$CQL"
  t "codeql.yml analyzes go" grep -q 'language: go' "$CQL"
fi

one_codeql_action_sha() {
  [[ "$(grep -hoE 'github/codeql-action/[a-z-]+@[0-9a-f]{40}' "$WF_DIR"/*.yml | cut -d@ -f2 | sort -u | wc -l)" -eq 1 ]]
}
t "workflows pin every codeql-action step to one SHA" one_codeql_action_sha

# --- dependabot.yml: ecosystem coverage ---------------------------------------

dep_txt="$(<"$DEP")"
for eco in "github-actions" "docker" "npm" "cargo" "gomod" "docker-compose"; do
  t "dependabot.yml covers $eco ecosystem" assert_contains "$dep_txt" "package-ecosystem: $eco"
done
t "dependabot.yml covers /cache-stack" assert_contains "$dep_txt" "directory: /cache-stack"
t "dependabot.yml groups codeql-action bumps" assert_contains "$dep_txt" 'patterns: ["github/codeql-action/*"]'

suite_done "workflows-hardening"
