#!/usr/bin/env bash
# Documentation contract tests (Issue #25):
# - EN/TR doc pairing and top-of-file language switcher links
# - Consolidated CLI & env-var Reference docs (docs/reference*.md)
# - Buildx driver + network=host / containerd-snapshotter prerequisite
# - Regression checks against stale/broken commands, typos, and scope claims

set -u
HERE="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
REPO_ROOT="$(cd "$HERE/.." && pwd)"
source "$HERE/lib.sh"

# Helper: check file contains literal string
file_has() {
  local file="$1" needle="$2"
  grep -qF -- "$needle" "$file"
}

# Helper: check file matches extended regex
file_has_re() {
  local file="$1" pattern="$2"
  grep -qE -- "$pattern" "$file"
}

# Helper: check first 10 lines contain needle
header_has() {
  local file="$1" needle="$2"
  head -n 10 "$file" | grep -qF -- "$needle"
}

# Helper: assert none of the doc files match literal needle
docs_forbid() {
  local needle="$1" f
  for f in "$REPO_ROOT"/README*.md "$REPO_ROOT"/docs/*.md "$REPO_ROOT"/templates/*/README.md; do
    [[ -f "$f" ]] || continue
    if grep -qF -- "$needle" "$f"; then
      printf '    forbidden string [%s] found in %s\n' "$needle" "$f"
      return 1
    fi
  done
  return 0
}

# --- 1. EN/TR pairing and header language switchers --------------------------
check_en_tr_pairs() {
  local f base pair
  for f in "$REPO_ROOT"/docs/*.md; do
    [[ -f "$f" ]] || continue
    base="$(basename "$f")"
    if [[ "$base" == *.tr.md ]]; then
      pair="${base%.tr.md}.md"
    else
      pair="${base%.md}.tr.md"
    fi
    if [[ ! -f "$REPO_ROOT/docs/$pair" ]]; then
      printf '    missing counterpart docs/%s for docs/%s\n' "$pair" "$base"
      return 1
    fi
    if ! header_has "$f" "$pair"; then
      printf '    docs/%s missing top-10-line switcher link to %s\n' "$base" "$pair"
      return 1
    fi
  done
  return 0
}
t "every docs/*.md has EN/TR pair and top switcher link" check_en_tr_pairs

# --- 2. Consolidated CLI & env-var Reference ---------------------------------
check_reference_doc() {
  local f="$1" tok
  [[ -f "$f" ]] || { printf '    missing %s\n' "$f"; return 1; }
  for tok in \
    setup-wsl.ps1 setup-engine.sh setup-nerdctl.sh protect-distro.sh \
    windows-context.ps1 doctor.sh init-project.sh verify.sh teardown.sh \
    build.sh build.ps1 \
    KIT_DRY_RUN KIT_YES KIT_ALLOW_LINUX KIT_ALLOW_ROOT KIT_VERIFY_PORT \
    CACHE_REF IMAGE PUSH; do
    if ! file_has "$f" "$tok"; then
      printf '    %s missing token: %s\n' "$f" "$tok"
      return 1
    fi
  done
  return 0
}
t "docs/reference.md exists with all CLIs & env vars" check_reference_doc "$REPO_ROOT/docs/reference.md"
t "docs/reference.tr.md exists with all CLIs & env vars" check_reference_doc "$REPO_ROOT/docs/reference.tr.md"
t "README.md links docs/reference.md" file_has "$REPO_ROOT/README.md" "docs/reference.md"
t "README.tr.md links docs/reference.tr.md" file_has "$REPO_ROOT/README.tr.md" "docs/reference.tr.md"

# --- 3. Buildx driver prerequisite documented --------------------------------
for doc in \
  "$REPO_ROOT/README.md" \
  "$REPO_ROOT/README.tr.md" \
  "$REPO_ROOT/docs/setup-wsl2.md" \
  "$REPO_ROOT/docs/setup-wsl2.tr.md" \
  "$REPO_ROOT/docs/cache-guide.md" \
  "$REPO_ROOT/docs/cache-guide.tr.md"; do
  rel="${doc#"$REPO_ROOT/"}"
  t "$rel documents docker-container Buildx driver" file_has "$doc" "docker-container"
  t "$rel documents network=host driver-opt" file_has "$doc" "network=host"
  t "$rel mentions containerd-snapshotter alternative" file_has "$doc" "containerd-snapshotter"
done

# --- 4. Regression guards against stale/broken patterns ----------------------
t "no /root/.local-share-pnpm typo" docs_forbid "/root/.local-share-pnpm"
t "no EOL goharbor.io/docs/2.1.0 link" docs_forbid "goharbor.io/docs/2.1.0"
t "no 'misteriously' typo" docs_forbid "misteriously"
t "no 'kılıınmış' typo" docs_forbid "kılıınmış"
t "no 'corepack prepare' stale step" docs_forbid "corepack prepare"
t "no '../build.sh --target' missing '--'" docs_forbid "../build.sh --target"
t "no 'docker-compose.yaml' wrong extension" docs_forbid "docker-compose.yaml"
t "no '<this-repo>' placeholder" docs_forbid "<this-repo>"
t "no '<bu-repo>' placeholder" docs_forbid "<bu-repo>"
t "no 'GOMODCACHE/GOCACHE mounts' inaccuracy" docs_forbid "GOMODCACHE/GOCACHE mounts"
t "node-ts README no stale 'added next'" bash -c '! grep -qF "added next" "$1"' _ "$REPO_ROOT/templates/node-ts/README.md"
t "registry-mirror.md updated past alpine:3.20" bash -c '! grep -qF "alpine:3.20" "$1"' _ "$REPO_ROOT/docs/registry-mirror.md"
t "registry-mirror.tr.md updated past alpine:3.20" bash -c '! grep -qF "alpine:3.20" "$1"' _ "$REPO_ROOT/docs/registry-mirror.tr.md"
t "rust README clarifies target artifacts stay in image layer" file_has_re "$REPO_ROOT/templates/rust/README.md" "(image layer|layer cache)"
t "rust README does not claim cargo-target is a cache mount" bash -c '! grep -qE "cargo-target.*cache mount|cache mounts.*cargo-target" "$1"' _ "$REPO_ROOT/templates/rust/README.md"

# Migration sudo check
for mig in "$REPO_ROOT/docs/migration.md" "$REPO_ROOT/docs/migration.tr.md"; do
  rel="${mig#"$REPO_ROOT/"}"
  t "$rel uses sudo with protect-distro.sh fix" file_has "$mig" "sudo ./setup/protect-distro.sh fix"
done

# cache-guide PUSH=1 includes IMAGE=
for cg in "$REPO_ROOT/docs/cache-guide.md" "$REPO_ROOT/docs/cache-guide.tr.md"; do
  rel="${cg#"$REPO_ROOT/"}"
  t "$rel pairs PUSH=1 with IMAGE=" file_has_re "$cg" "IMAGE=.*PUSH=1|PUSH=1.*IMAGE="
done

# evidence.tr.md links TR nerdctl-variant
t "docs/evidence.tr.md links nerdctl-variant.tr.md" file_has "$REPO_ROOT/docs/evidence.tr.md" "nerdctl-variant.tr.md"
t "docs/evidence.tr.md does not link EN nerdctl-variant.md" bash -c '! grep -qF "(nerdctl-variant.md)" "$1"' _ "$REPO_ROOT/docs/evidence.tr.md"

# evidence*.md qualifies Resource Saver and standalone CLI licensing
for ev in "$REPO_ROOT/docs/evidence.md" "$REPO_ROOT/docs/evidence.tr.md"; do
  rel="${ev#"$REPO_ROOT/"}"
  t "$rel mentions Resource Saver" file_has "$ev" "Resource Saver"
  t "$rel notes standalone Docker CLI licensing" file_has_re "$ev" "(standalone|tek başına).*CLI|CLI.*(licensing|lisans)"
done

# README repo map & windows-context security caveat
for rm in "$REPO_ROOT/README.md" "$REPO_ROOT/README.tr.md"; do
  rel="${rm#"$REPO_ROOT/"}"
  t "$rel repo map lists protect-distro.sh" file_has "$rm" "protect-distro.sh"
  t "$rel repo map lists lib/common.sh" file_has "$rm" "lib/common.sh"
  t "$rel warns on windows-context.ps1 loopback TCP risk" file_has_re "$rm" "windows-context\.ps1.*(unauthenticated|kimlik doğrulama|root-equivalent|root eşdeğer)"
done

# --- 5. Current-state sync guards (Issue #54) --------------------------------
t "no stale 'npm install -g pnpm' in docs" docs_forbid "npm install -g pnpm"
no_dup_fixed() {
  local count
  count="$(awk '/^## \[Unreleased\]/,/^## \[1\.1\.0\]/' "$REPO_ROOT/CHANGELOG.md" | grep -c '^### Fixed$' || true)"
  [[ "$count" -le 1 ]]
}
t "CHANGELOG.md has no duplicate ### Fixed under [Unreleased]" no_dup_fixed
t "templates/go/README.md documents main_test.go and FuzzParsePort" \
  bash -c 'grep -qF "main_test.go" "$1" && grep -qF "FuzzParsePort" "$1"' _ "$REPO_ROOT/templates/go/README.md"
t "README.md documents CACHE_MODE=ro and FuzzParsePort" \
  bash -c 'grep -qF "CACHE_MODE=ro" "$1" && grep -qF "FuzzParsePort" "$1"' _ "$REPO_ROOT/README.md"
t "README.tr.md documents CACHE_MODE=ro and FuzzParsePort" \
  bash -c 'grep -qF "CACHE_MODE=ro" "$1" && grep -qF "FuzzParsePort" "$1"' _ "$REPO_ROOT/README.tr.md"

suite_done "docs-contract"
