#!/usr/bin/env bash
# S9 - verify.sh contract (setup/verify.sh)
#
# Verifies -h/--help, unknown flag rejection, KIT_VERIFY_PORT validation
# (1..65535), early trap cleanup on Test 1 failure, and digest-pinned images.

set -u
HERE="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
source "$HERE/lib.sh"

VERIFY="$HERE/../setup/verify.sh"
WSL2_REL='5.15.167.4-microsoft-standard-WSL2'
REAL_RM="$(command -v rm 2>/dev/null || echo rm)"

v_run() {
  local work_tmp="$1"; shift
  sandbox_new
  sandbox_path
  stub_cmd uname "$WSL2_REL"
  cat > "$SB_BIN/docker" <<'EOF'
#!/usr/bin/env bash
case "${1:-}" in
  info)   exit 0 ;;
  buildx) if [[ "${2:-}" == "version" ]]; then printf 'buildx v0.28.0\n'; exit 0; fi
          exit "${VERIFY_BUILDX_RC:-1}" ;;
  *)      exit 0 ;;
esac
EOF
  "$REAL_CHMOD" +x "$SB_BIN/docker"
  V_OUT="$( ( export TMPDIR="$work_tmp"
              export TEMP="$work_tmp"
              export TMP="$work_tmp"
              bash "$VERIFY" "$@" </dev/null ) 2>&1 )"
  V_RC=$?
}

tmp_work="$("$REAL_MKTEMP" -d)"

# --- flag surface ----------------------------------------------------------------

v_run "$tmp_work" --help
t "-h/--help exits 0" assert_eq "0" "$V_RC"
t "--help documents usage" assert_contains "$V_OUT" "Usage:"

v_run "$tmp_work" --bogus
t "unknown flag exits 2" assert_eq "2" "$V_RC"

# --- port validation -------------------------------------------------------------

KIT_VERIFY_PORT=0 v_run "$tmp_work"
t "KIT_VERIFY_PORT=0 rejected (exit 1)" assert_eq "1" "$V_RC"
t "KIT_VERIFY_PORT=0 rejected early by port guard" assert_contains "$V_OUT" "KIT_VERIFY_PORT"

KIT_VERIFY_PORT=65536 v_run "$tmp_work"
t "KIT_VERIFY_PORT=65536 rejected (exit 1)" assert_eq "1" "$V_RC"
t "KIT_VERIFY_PORT=65536 rejected early by port guard" assert_contains "$V_OUT" "KIT_VERIFY_PORT"

KIT_VERIFY_PORT=abc v_run "$tmp_work"
t "KIT_VERIFY_PORT=abc rejected (exit 1)" assert_eq "1" "$V_RC"
t "KIT_VERIFY_PORT=abc rejected early by port guard" assert_contains "$V_OUT" "KIT_VERIFY_PORT"

# --- early trap cleans WORK on Test 1 failure ------------------------------------

leak_tmp="$("$REAL_MKTEMP" -d)"
VERIFY_BUILDX_RC=1 v_run "$leak_tmp"
leaked="$(ls -A "$leak_tmp" 2>/dev/null || true)"
t "early EXIT trap removes WORK dir even when Test 1 fails" assert_eq "" "$leaked"

# --- digest-pinned images contract -----------------------------------------------

verify_src="$(<"$VERIFY")"
has_pinned_alpine() { grep -qE 'alpine:[^@]+@sha256:[0-9a-f]{64}' <<<"$verify_src"; }
has_pinned_registry() { grep -qE 'registry:[^@]+@sha256:[0-9a-f]{64}' <<<"$verify_src"; }
no_unpinned_alpine() { ! grep -qE 'alpine:3\.20($|[[:space:]])' <<<"$verify_src"; }
no_unpinned_registry() { ! grep -qE 'registry:2($|[[:space:]])' <<<"$verify_src"; }

t "verify.sh pins alpine image by @sha256 digest" has_pinned_alpine
t "verify.sh pins registry image by @sha256 digest" has_pinned_registry
t "verify.sh has no unpinned alpine:3.20" no_unpinned_alpine
t "verify.sh has no unpinned registry:2" no_unpinned_registry

"$REAL_RM" -rf "$tmp_work" "$leak_tmp"
suite_done "verify"
