#!/usr/bin/env bash
# S9 - verify.sh contract (setup/verify.sh)
#
# Verifies -h/--help (live/mutating disclosure & local-vs-remote scope),
# flag & port validation, invocation-scoped cleanup on early failure/SIGTERM,
# digest-pinned images, step-specific cache hit qualification, negative control,
# output correctness, non-fatal noisy timing, custom --builder preservation, and
# evidence documentation parity.

set -u
HERE="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
source "$HERE/lib.sh"

VERIFY="$HERE/../setup/verify.sh"
REPO_ROOT="$(cd "$HERE/.." && pwd)"
WSL2_REL='5.15.167.4-microsoft-standard-WSL2'
REAL_RM="$(command -v rm 2>/dev/null || echo rm)"
REAL_CAT="$(command -v cat 2>/dev/null || echo cat)"

v_run() {
  local work_tmp="$1"; shift
  sandbox_new
  sandbox_path
  stub_cmd uname "$WSL2_REL"
  local state_dir="$work_tmp/stub-state"
  mkdir -p "$state_dir"
  cat > "$SB_BIN/docker" <<EOF
#!/usr/bin/env bash
printf '%s\n' "docker \$*" >> "\$STUB_LOG"
STATE_DIR="$state_dir"
case "\${1:-}" in
  info) exit 0 ;;
  version) printf '29.9.3\n'; exit 0 ;;
  image)
    if [[ "\${2:-}" == "inspect" ]]; then
      exit "\${VERIFY_INSPECT_RC:-1}"
    fi
    exit 0
    ;;
  pull) exit 0 ;;
  run)
    if [[ "\${2:-}" == "-d" ]]; then
      exit 0
    fi
    if [[ "\${2:-}" == "--rm" ]]; then
      if [[ "\${VERIFY_BAD_OUT:-0}" == "1" ]]; then
        printf 'WRONG_MARKER\nSTOKE_VERIFY_STEP_OK\n'
      elif [[ -f "\$STATE_DIR/marker" ]]; then
        "$REAL_CAT" "\$STATE_DIR/marker"
        printf 'STOKE_VERIFY_STEP_OK\n'
      else
        printf 'STOKE_VERIFY_STEP_OK\n'
      fi
      exit 0
    fi
    exit 0
    ;;
  buildx)
    case "\${2:-}" in
      version) printf 'buildx v0.28.0\n'; exit 0 ;;
      create|rm) exit 0 ;;
      build)
        if [[ "\${VERIFY_BUILDX_RC:-0}" == "1" ]]; then
          exit 1
        fi
        if [[ "\${VERIFY_SEND_TERM:-0}" == "1" ]]; then
          kill -TERM "\$PPID"
          sleep 1
          exit 143
        fi
        builder=""
        has_cache_from=0
        has_cache_to=0
        ctx=""
        prev=""
        for a in "\$@"; do
          case "\$prev" in
            --builder) builder="\$a"; prev=""; continue ;;
            --cache-from) has_cache_from=1; prev=""; continue ;;
            --cache-to) has_cache_to=1; prev=""; continue ;;
            -t) prev=""; continue ;;
          esac
          case "\$a" in
            --builder|--cache-from|--cache-to|-t) prev="\$a" ;;
            --cache-from=*) has_cache_from=1 ;;
            --cache-to=*) has_cache_to=1 ;;
            -*) : ;;
            *) ctx="\$a" ;;
          esac
        done
        if [[ -n "\$ctx" && -f "\$ctx/marker" ]]; then
          "$REAL_CAT" "\$ctx/marker" > "\$STATE_DIR/marker"
        fi
        printf '#1 [internal] load build definition from Dockerfile\n'
        printf '#2 [internal] load metadata for docker.io/library/alpine:3.25\n'
        printf '#2 CACHED\n'
        printf '#4 [stage-0 2/3] COPY marker /marker\n'
        printf '#5 [stage-0 3/3] RUN set -eu; cat /marker > /out.txt; echo "STOKE_VERIFY_STEP_OK" >> /out.txt\n'
        if [[ "\$builder" == *"-ctrl-"* ]]; then
          if [[ "\${VERIFY_CTRL_CACHED:-0}" == "1" ]]; then
            printf '#5 CACHED\n'
          else
            printf '#5 DONE 0.4s\n'
          fi
        elif [[ "\$builder" == *"-b-"* || "\$has_cache_from" -eq 1 ]]; then
          if [[ "\${VERIFY_FAKE_META_ONLY:-0}" == "1" ]]; then
            printf '#5 DONE 0.4s\n'
          else
            printf '#5 CACHED\n'
          fi
        elif [[ "\$builder" == *"-a-"* || "\$has_cache_to" -eq 1 ]]; then
          printf '#5 DONE 0.5s\n'
        else
          count_file="\$STATE_DIR/local_builds"
          n=0
          [[ -f "\$count_file" ]] && n=\$("$REAL_CAT" "\$count_file")
          n=\$((n + 1))
          printf '%s' "\$n" > "\$count_file"
          if [[ "\$n" -eq 1 ]]; then
            printf '#5 DONE 0.5s\n'
          else
            printf '#5 CACHED\n'
          fi
        fi
        exit 0
        ;;
    esac
    ;;
  *) exit 0 ;;
esac
EOF
  "$REAL_CHMOD" +x "$SB_BIN/docker"

  if [[ "${VERIFY_NOISY_TIMING:-0}" == "1" ]]; then
    local date_seq="$state_dir/date_seq"
    cat > "$SB_BIN/date" <<EOF
#!/usr/bin/env bash
c=0
[[ -f "$date_seq" ]] && c=\$("$REAL_CAT" "$date_seq")
c=\$((c + 1))
printf '%s' "\$c" > "$date_seq"
# t0=1000, t1=1100 (cold=100ms), warm samples >= 250ms
case "\$c" in
  1) printf '1000\n' ;;
  2) printf '1100\n' ;;
  *) printf '%s\n' "\$(( 1100 + (c - 2) * 250 ))" ;;
esac
EOF
    "$REAL_CHMOD" +x "$SB_BIN/date"
  else
    local date_seq="$state_dir/date_seq"
    cat > "$SB_BIN/date" <<EOF
#!/usr/bin/env bash
c=0
[[ -f "$date_seq" ]] && c=\$("$REAL_CAT" "$date_seq")
c=\$((c + 1))
printf '%s' "\$c" > "$date_seq"
case "\$c" in
  1) printf '1000\n' ;;
  2) printf '1500\n' ;;
  *) printf '%s\n' "\$(( 1500 + (c - 2) * 50 ))" ;;
esac
EOF
    "$REAL_CHMOD" +x "$SB_BIN/date"
  fi

  V_OUT="$( ( export TMPDIR="$work_tmp"
              export TEMP="$work_tmp"
              export TMP="$work_tmp"
              export KIT_VERIFY_PORT="${KIT_VERIFY_PORT:-41234}"
              export KIT_VERIFY_SKIP_NET_WAIT=1
              bash "$VERIFY" "$@" </dev/null ) 2>&1 )"
  V_RC=$?
  "$REAL_RM" -rf "$state_dir"
}

tmp_work="$("$REAL_MKTEMP" -d)"

# --- flag surface ----------------------------------------------------------------

v_run "$tmp_work" --help
t "-h/--help exits 0" assert_eq "0" "$V_RC"
t "--help documents usage" assert_contains "$V_OUT" "Usage:"
no_readonly_claim() { [[ "$V_OUT" != *"read-only"* ]]; }
t "--help does not mislabel verify.sh as read-only" no_readonly_claim
t "--help discloses live build/pull/cleanup effects" assert_contains "$V_OUT" "disposable"
t "--help states local mechanism scope vs remote CI" assert_contains "$V_OUT" "remote"

v_run "$tmp_work" --bogus
t "unknown flag exits 2" assert_eq "2" "$V_RC"

v_run "$tmp_work" --runs 0
t "--runs 0 rejected with exit 1" assert_eq "1" "$V_RC"

v_run "$tmp_work" --runs abc
t "--runs abc rejected with exit 1" assert_eq "1" "$V_RC"

v_run "$tmp_work" --builder -bad
t "--builder starting with '-' rejected with exit 1" assert_eq "1" "$V_RC"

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
unset VERIFY_BUILDX_RC
leaked="$(ls -A "$leak_tmp" 2>/dev/null || true)"
t "early EXIT trap removes WORK dir even when Check 1 fails" assert_eq "" "$leaked"

# --- happy path: separated smoke, timing stats, negative control, honest scope ---

happy_tmp="$("$REAL_MKTEMP" -d)"
v_run "$happy_tmp" --runs 3
t "happy run exits 0" assert_eq "0" "$V_RC"
t "happy run logs metadata header (Buildx + fixture revision)" assert_contains "$V_OUT" "fixture_rev="
t "happy run pre-pulls base image before timing" assert_contains "$(sandbox_calls)" "docker pull"
t "happy run runs no-import negative control builder" assert_contains "$(sandbox_calls)" "kit-verify-ctrl-"
t "happy run reports median and spread timing" assert_contains "$V_OUT" "median="
t "happy run checks functional step hit and output correctness" assert_contains "$V_OUT" "STOKE_VERIFY_STEP_OK"
t "happy run prints honest LOCAL MECHANISM PASS verdict" assert_contains "$V_OUT" "LOCAL MECHANISM PASS"
t "happy run disclaims remote/CI runner qualification" assert_contains "$V_OUT" "Authenticated remote registries"
t "happy run cleans up work dir" assert_eq "" "$(ls -A "$happy_tmp" 2>/dev/null || true)"
"$REAL_RM" -rf "$happy_tmp"

# --- false-positive rejection, negative control failure, output mismatch ---------

VERIFY_FAKE_META_ONLY=1 v_run "$tmp_work" --skip-timing
unset VERIFY_FAKE_META_ONLY
t "generic #2 CACHED without target step CACHED fails (exit 1)" assert_eq "1" "$V_RC"

VERIFY_CTRL_CACHED=1 v_run "$tmp_work" --skip-timing
unset VERIFY_CTRL_CACHED
t "negative control hitting CACHED without --cache-from fails (exit 1)" assert_eq "1" "$V_RC"

VERIFY_BAD_OUT=1 v_run "$tmp_work" --skip-timing
unset VERIFY_BAD_OUT
t "output marker mismatch fails (exit 1)" assert_eq "1" "$V_RC"

# --- noisy timing is non-fatal when functional cache passes ----------------------

VERIFY_NOISY_TIMING=1 v_run "$tmp_work" --runs 2
unset VERIFY_NOISY_TIMING
t "noisy timing (warm >= cold) still exits 0 when functional cache passes" assert_eq "0" "$V_RC"
t "noisy timing emits WARN without failing" assert_contains "$V_OUT" "WARN"

# --- custom --builder preserved (never deleted by cleanup) -----------------------

v_run "$tmp_work" --builder existing-user-builder --skip-timing
t "custom --builder run exits 0" assert_eq "0" "$V_RC"
no_rm_custom_builder() { [[ "$(sandbox_calls)" != *"buildx rm existing-user-builder"* ]]; }
t "cleanup never deletes pre-existing --builder" no_rm_custom_builder

# --- SIGTERM interruption cleans WORK dir ----------------------------------------

term_tmp="$("$REAL_MKTEMP" -d)"
VERIFY_SEND_TERM=1 v_run "$term_tmp" --skip-timing
unset VERIFY_SEND_TERM
t "SIGTERM exits non-zero" bash -c '[[ "$1" -ne 0 ]]' _ "$V_RC"
t "SIGTERM cleanup removes WORK dir" assert_eq "" "$(ls -A "$term_tmp" 2>/dev/null || true)"
"$REAL_RM" -rf "$term_tmp"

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

# Dependabot bumps the templates and cache-stack but cannot see verify.sh.
template_alpine="$(awk '/^FROM alpine:/ { print $2; exit }' "$REPO_ROOT/templates/Dockerfile")"
stack_registry="$(awk '/^[[:space:]]*image:/ { print $2; exit }' "$REPO_ROOT/cache-stack/docker-compose.registry.yml")"
t "verify.sh alpine pin matches templates/Dockerfile" \
  grep -qxF "VERIFY_ALPINE_IMAGE=\"$template_alpine\"" "$VERIFY"
t "verify.sh registry pin matches cache-stack" \
  grep -qxF "VERIFY_REGISTRY_IMAGE=\"$stack_registry\"" "$VERIFY"

# --- docs contract for historical evidence vs live cross-machine proof -----------

ev_en="$(<"$REPO_ROOT/docs/evidence.md")"
ev_tr="$(<"$REPO_ROOT/docs/evidence.tr.md")"
t "evidence.md labels 2026-11-04 metrics as historical" assert_contains "$ev_en" "historical"
t "evidence.md notes negative control and cross-machine separation" assert_contains "$ev_en" "negative control"
t "evidence.tr.md labels 2026-11-04 metrics as historical (tarihsel)" assert_contains "$ev_tr" "tarihsel"
t "evidence.tr.md notes negative control (negatif kontrol)" assert_contains "$ev_tr" "negatif kontrol"

"$REAL_RM" -rf "$tmp_work" "$leak_tmp"
suite_done "verify"
