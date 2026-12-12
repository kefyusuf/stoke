#!/usr/bin/env bash
# S2/S3 CLI contract — setup/setup-engine.sh
#
# The flagship mutating script must honor the kit-wide mutation policy:
#   --dry-run / KIT_DRY_RUN=1   -> print every mutation, execute nothing, rc 0
#   default (non-TTY stdin)     -> consent gate aborts with 1, nothing executed
#   --yes / KIT_YES=1           -> full run under stubs, all mutations attempted
#   --help                      -> documents the contract, rc 0
#   unknown flag                -> rc 2
#
# All externals are stubbed; nothing outside the sandbox is touched.
# /etc/os-release is redirected via KIT_OS_RELEASE_FILE (a deliberate
# dependency-injection seam, also useful on exotic distros).

set -u
HERE="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
source "$HERE/lib.sh"

ENGINE="$HERE/../setup/setup-engine.sh"
WSL2_REL='5.15.167.4-microsoft-standard-WSL2'
OSREL=""

# engine_run <envspec> [args...] — sets ENGINE_OUT (stdout+stderr) and
# ENGINE_RC. Always stdin-closed so the consent gate takes the deterministic
# EOF path in non-interactive runs.
REAL_TEE="$(command -v tee 2>/dev/null || echo tee)"
REAL_RM="$(command -v rm 2>/dev/null || echo rm)"
REAL_INSTALL="$(command -v install 2>/dev/null || echo install)"
VALID_GPG_FPR="fpr:::::::::9DC858229FC7DD38854AE2D88D81803C0EBFCD88:"

engine_run() {
  local envspec="${1:-}"; shift || true
  sandbox_new
  sandbox_path
  stub_cmd uname "$WSL2_REL"
  # sudo must pass through to the other stubs (the script mutates via sudo).
  cat > "$SB_BIN/sudo" <<'EOF'
#!/usr/bin/env bash
printf '%s\n' "sudo $*" >> "$STUB_LOG"
exec "$@"
EOF
  "$REAL_CHMOD" +x "$SB_BIN/sudo"
  stub_cmd apt-get ''
  # curl stub creates -o target if specified so downstream gpg/install see a file.
  cat > "$SB_BIN/curl" <<'EOF'
#!/usr/bin/env bash
printf '%s\n' "curl $*" >> "$STUB_LOG"
out=""
prev=""
for a in "$@"; do
  if [[ "$prev" == "-o" ]]; then out="$a"; break; fi
  prev="$a"
done
if [[ -n "$out" ]]; then : > "$out"; fi
EOF
  "$REAL_CHMOD" +x "$SB_BIN/curl"
  stub_cmd gpg "${KIT_GPG_OUT-$VALID_GPG_FPR}"
  cat > "$SB_BIN/install" <<EOF
#!/usr/bin/env bash
printf '%s\n' "install \$*" >> "\$STUB_LOG"
exec "$REAL_INSTALL" "\$@"
EOF
  "$REAL_CHMOD" +x "$SB_BIN/install"
  stub_cmd chmod ''
  stub_cmd mv ''
  # tee passes through inside sandbox so wsl.conf / list writes can be inspected.
  cat > "$SB_BIN/tee" <<EOF
#!/usr/bin/env bash
printf '%s\n' "tee \$*" >> "\$STUB_LOG"
exec "$REAL_TEE" "\$@"
EOF
  "$REAL_CHMOD" +x "$SB_BIN/tee"
  cat > "$SB_BIN/mktemp" <<EOF
#!/usr/bin/env bash
printf '%s\n' "mktemp \$*" >> "\$STUB_LOG"
exec "$REAL_MKTEMP" "\$@"
EOF
  "$REAL_CHMOD" +x "$SB_BIN/mktemp"
  cat > "$SB_BIN/rm" <<EOF
#!/usr/bin/env bash
printf '%s\n' "rm \$*" >> "\$STUB_LOG"
exec "$REAL_RM" "\$@"
EOF
  "$REAL_CHMOD" +x "$SB_BIN/rm"
  stub_cmd dpkg 'amd64' "${KIT_DPKG_RC-0}"
  stub_cmd systemctl "${KIT_SYSTEMCTL_OUT-running}" "${KIT_SYSTEMCTL_RC-0}"
  stub_cmd groupadd ''
  stub_cmd usermod ''
  # ownership probes: force the "fresh host" scenario regardless of what the
  # real CI runner has installed (ubuntu-latest ships docker-ce)
  stub_cmd dpkg-query '' 1
  stub_cmd getent '' 1
  stub_cmd id 'kitrunner'
  OSREL="$("$REAL_MKTEMP")"
  printf '%s\n' "${KIT_OSREL_CONTENT-ID=ubuntu
VERSION_CODENAME=jammy}" > "$OSREL"
  WSLCONF="${SB_BIN%/bin}/wsl.conf"
  if [[ -n "${KIT_WSLCONF_CONTENT+x}" ]]; then
    printf '%s\n' "$KIT_WSLCONF_CONTENT" > "$WSLCONF"
  fi
  ENGINE_OUT="$( ( export KIT_OS_RELEASE_FILE="$OSREL"
                   export KIT_STATE_DIR="${SB_BIN%/bin}/state"
                   export KIT_APT_LIST="${SB_BIN%/bin}/docker.list"
                   export KIT_APT_KEYRING="${SB_BIN%/bin}/docker.asc"
                   export KIT_WSL_CONF="$WSLCONF"
                   if [[ -n "${KIT_RUN_CWD:-}" ]]; then cd "$KIT_RUN_CWD" || exit; fi
                   if [[ -n "${KIT_TEST_TMPDIR:-}" ]]; then export TMPDIR="$KIT_TEST_TMPDIR"; fi
                   if [[ -n "${envspec:-}" ]]; then export "${envspec%%=*}"="${envspec#*=}"; fi
                   bash "$ENGINE" "$@" </dev/null ) 2>&1 3>&1 )"
  ENGINE_RC=$?
}

# --- flag surface ------------------------------------------------------------------

engine_run "" --bogus
t "unknown flag exits 2" assert_eq "2" "$ENGINE_RC"

engine_run "" --help
t "--help exits 0" assert_eq "0" "$ENGINE_RC"
t "--help documents dry-run" assert_contains "$ENGINE_OUT" "--dry-run"
t "--help documents unattended mode" assert_contains "$ENGINE_OUT" "KIT_YES"

# --- S2: dry-run contract ------------------------------------------------------------

engine_run "KIT_DRY_RUN=1"
t "dry-run exits 0" assert_eq "0" "$ENGINE_RC"
t "dry-run prints the apt install it would run" \
  assert_contains "$ENGINE_OUT" "[DRY-RUN] sudo env DEBIAN_FRONTEND=noninteractive apt-get install -y docker-ce"
t "dry-run prints the config file write it would do" \
  assert_contains "$ENGINE_OUT" "[DRY-RUN] sudo tee"
t "dry-run prints the group change it would do" \
  assert_contains "$ENGINE_OUT" "[DRY-RUN] sudo usermod"
t "dry-run announces completion with no changes" \
  assert_contains "$ENGINE_OUT" "DRY-RUN complete"
t "dry-run never prompts" \
  assert_contains "$(grep -c 'Proceed?' <<<"$ENGINE_OUT" || true)" "0"
t "dry-run executes zero mutations (stub log clean)" \
  assert_eq "0" "$(grep -cE 'apt-get (install|update|remove)|usermod|groupadd|sudo (curl|tee|chmod|install|mv|systemctl enable)' <<<"$(sandbox_calls)" || true)"

# --- S3: consent gate -----------------------------------------------------------------

engine_run ""
t "non-interactive without consent aborts" assert_eq "1" "$ENGINE_RC"
t "abort message says nothing was changed" assert_contains "$ENGINE_OUT" "no changes were made"
t "abort message names the override" assert_contains "$ENGINE_OUT" "KIT_YES"
t "aborted run executed zero mutations" \
  assert_eq "0" "$(grep -cE 'apt-get (install|update|remove)|usermod|groupadd|sudo (curl|tee|chmod|install|mv|systemctl enable)' <<<"$(sandbox_calls)" || true)"

# --- S2b: real (consented) run attempts every mutation -----------------------------------

engine_run "KIT_YES=1"
t "consented run exits 0" assert_eq "0" "$ENGINE_RC"
t "consented run calls apt-get install docker-ce" \
  assert_contains "$(sandbox_calls)" "apt-get install -y docker-ce"
t "consented run removes legacy packages" \
  assert_contains "$(sandbox_calls)" "apt-get remove -y docker.io"
t "consented run enables the docker service" \
  assert_contains "$(sandbox_calls)" "systemctl enable --now docker"
t "consented run adds the user to the docker group" \
  assert_contains "$(sandbox_calls)" "usermod -aG docker"
t "consented run reaches the end (Setup complete)" \
  assert_contains "$ENGINE_OUT" "Setup complete"

# --- Issue #20: dry-run SIGPIPE, degraded systemd, os-release, gpg, wsl.conf, cwd ---

KIT_SYSTEMCTL_OUT="offline"
KIT_SYSTEMCTL_RC=1
engine_run "KIT_DRY_RUN=1"
unset KIT_SYSTEMCTL_OUT KIT_SYSTEMCTL_RC
t "dry-run with inactive systemd does not SIGPIPE (exits 0)" assert_eq "0" "$ENGINE_RC"
t "dry-run with inactive systemd prints wsl.conf tee command" \
  assert_contains "$ENGINE_OUT" "[DRY-RUN] sudo tee -a"

KIT_SYSTEMCTL_OUT="offline"
KIT_SYSTEMCTL_RC=1
KIT_WSLCONF_CONTENT=$'[boot]\n# systemd=true'
engine_run "KIT_YES=1"
unset KIT_SYSTEMCTL_OUT KIT_SYSTEMCTL_RC KIT_WSLCONF_CONTENT
t "commented systemd=true still updates wsl.conf" \
  assert_eq "1" "$(grep -cE '^systemd=true$' "$WSLCONF" || true)"
t "existing [boot] header is not duplicated" \
  assert_eq "1" "$(grep -cE '^\[boot\]$' "$WSLCONF" || true)"

pwn_marker="$("$REAL_MKTEMP" -d)/pwned"
KIT_OSREL_CONTENT="ID=ubuntu
VERSION_CODENAME=\$(touch $pwn_marker)"
engine_run "KIT_DRY_RUN=1"
unset KIT_OSREL_CONTENT
t "crafted os-release rejected with non-zero exit" assert_eq "1" "$ENGINE_RC"
t "crafted os-release does not execute command substitution" \
  bash -c '[[ ! -e "$1" ]]' _ "$pwn_marker"
"$REAL_RM" -rf "$(dirname "$pwn_marker")"

KIT_SYSTEMCTL_OUT="degraded"
KIT_SYSTEMCTL_RC=1
engine_run "KIT_YES=1"
unset KIT_SYSTEMCTL_OUT KIT_SYSTEMCTL_RC
t "degraded systemd still runs systemctl enable --now docker" \
  assert_contains "$(sandbox_calls)" "systemctl enable --now docker"
t "degraded systemd does not write wsl.conf" \
  bash -c '[[ ! -f "$1" ]]' _ "$WSLCONF"

engine_run "KIT_YES=1"
t "curl runs without sudo" assert_contains "$(sandbox_calls)" "curl -fsSL"
t "curl is never invoked under sudo" \
  assert_eq "0" "$(grep -c 'sudo curl' <<<"$(sandbox_calls)" || true)"

KIT_GPG_OUT="fpr:::::::::0000000000000000000000000000000000000000:"
engine_run "KIT_YES=1"
unset KIT_GPG_OUT
t "GPG fingerprint mismatch aborts with exit 1" assert_eq "1" "$ENGINE_RC"
t "GPG fingerprint mismatch warns clearly" assert_contains "$ENGINE_OUT" "fingerprint mismatch"
t "GPG mismatch prevents docker-ce install" \
  assert_eq "0" "$(grep -c 'apt-get install -y docker-ce' <<<"$(sandbox_calls)" || true)"

outside_dir="$("$REAL_MKTEMP" -d)"
KIT_RUN_CWD="$outside_dir"
engine_run "KIT_YES=1"
unset KIT_RUN_CWD
t "protect-distro check runs even when invoked outside repo root" \
  assert_contains "$ENGINE_OUT" "Docker Desktop coexistence check:"
"$REAL_RM" -rf "$outside_dir"

# --- Issue #24: Debian, unsupported distro, /mnt/* guard, root simulation ---

KIT_OSREL_CONTENT=$'ID=debian\nVERSION_CODENAME=bookworm'
engine_run "KIT_YES=1"
unset KIT_OSREL_CONTENT
t "ID=debian selects linux/debian apt repo" \
  assert_contains "$(sandbox_calls)" "https://download.docker.com/linux/debian/gpg"

KIT_OSREL_CONTENT=$'ID=alpine\nVERSION_CODENAME=3.20'
engine_run "KIT_DRY_RUN=1"
unset KIT_OSREL_CONTENT
t "unsupported distro exits 1" assert_eq "1" "$ENGINE_RC"

KIT_PWD="/mnt/c/repo" engine_run "KIT_DRY_RUN=1"
t "/mnt/* working dir refused with exit 1" assert_eq "1" "$ENGINE_RC"

KIT_SIMULATE_ROOT=1 engine_run "KIT_ALLOW_ROOT=0" --dry-run
t "simulated root without KIT_ALLOW_ROOT refused with exit 1" assert_eq "1" "$ENGINE_RC"

KIT_SIMULATE_ROOT=1 engine_run "KIT_ALLOW_ROOT=1" --dry-run
t "simulated root with KIT_ALLOW_ROOT=1 permits dry-run (exit 0)" assert_eq "0" "$ENGINE_RC"

# --- stdin consent end-to-end (echo y | script) ---------------------------------------------

engine_out_y="$( ( sandbox_new; sandbox_path
                   stub_cmd uname "$WSL2_REL"
                   cat > "$SB_BIN/sudo" <<'EOF'
#!/usr/bin/env bash
printf '%s\n' "sudo $*" >> "$STUB_LOG"
exec "$@"
EOF
                   "$REAL_CHMOD" +x "$SB_BIN/sudo"
                   cat > "$SB_BIN/curl" <<'EOF'
#!/usr/bin/env bash
printf '%s\n' "curl $*" >> "$STUB_LOG"
out=""; prev=""
for a in "$@"; do
  if [[ "$prev" == "-o" ]]; then out="$a"; break; fi
  prev="$a"
done
if [[ -n "$out" ]]; then : > "$out"; fi
EOF
                   "$REAL_CHMOD" +x "$SB_BIN/curl"
                   stub_cmd gpg "$VALID_GPG_FPR"
                   stub_cmd apt-get ''; stub_cmd install ''; stub_cmd mv ''
                   stub_cmd chmod ''; stub_cmd tee ''; stub_cmd dpkg 'amd64'
                   stub_cmd systemctl 'running'; stub_cmd groupadd ''; stub_cmd usermod ''
                   stub_cmd dpkg-query '' 1; stub_cmd getent '' 1; stub_cmd id 'kitrunner'
                   OSREL="$("$REAL_MKTEMP")"; printf 'ID=ubuntu\nVERSION_CODENAME=jammy\n' > "$OSREL"
                   export KIT_OS_RELEASE_FILE="$OSREL"
                   export KIT_STATE_DIR="${SB_BIN%/bin}/state"
                   export KIT_APT_LIST="${SB_BIN%/bin}/docker.list"
                   export KIT_APT_KEYRING="${SB_BIN%/bin}/docker.asc"
                   export KIT_WSL_CONF="${SB_BIN%/bin}/wsl.conf"
                   printf 'y\n' | bash "$ENGINE" ) 2>&1 3>&1 )"
t "piped 'y' consents and completes" assert_contains "$engine_out_y" "Setup complete"

# --- Issue #57: dry-run exit cleanup is strictly read-only ---

dry_tmp="$("$REAL_MKTEMP" -d)"
mkdir -p "$dry_tmp/kit-engine-dry-run"
printf 'keep\n' > "$dry_tmp/kit-engine-dry-run/keep.txt"
KIT_TEST_TMPDIR="$dry_tmp" engine_run "KIT_DRY_RUN=1"
t "issue #57: dry-run exits 0 with pre-existing dry-run dir" assert_eq "0" "$ENGINE_RC"
t "issue #57: dry-run preview path uses TMPDIR staging path" \
  assert_contains "$ENGINE_OUT" "$dry_tmp/kit-engine-dry-run/docker.asc"
t "issue #57: dry-run preserves pre-existing staging file" \
  bash -c '[[ -f "$1" && "$(cat "$1")" == "keep" ]]' _ "$dry_tmp/kit-engine-dry-run/keep.txt"
t "issue #57: dry-run invokes rm zero times" \
  assert_eq "0" "$(grep -c '^rm ' <<<"$(sandbox_calls)" || true)"
t "issue #57: dry-run invokes mktemp zero times" \
  assert_eq "0" "$(grep -c '^mktemp ' <<<"$(sandbox_calls)" || true)"
t "issue #57: dry-run does not create state dir" \
  bash -c '[[ ! -e "$1" ]]' _ "${SB_BIN%/bin}/state"
"$REAL_RM" -rf "$dry_tmp"

dry_tmp="$("$REAL_MKTEMP" -d)"
mkdir -p "$dry_tmp/kit-engine-dry-run"
printf 'keep\n' > "$dry_tmp/kit-engine-dry-run/keep.txt"
KIT_DPKG_RC=1
KIT_TEST_TMPDIR="$dry_tmp" engine_run "KIT_DRY_RUN=1"
unset KIT_DPKG_RC
t "issue #57: failing dry-run exits non-zero" \
  bash -c '[[ "$1" -ne 0 ]]' _ "$ENGINE_RC"
t "issue #57: failing dry-run preserves pre-existing staging file" \
  bash -c '[[ -f "$1" ]]' _ "$dry_tmp/kit-engine-dry-run/keep.txt"
t "issue #57: failing dry-run invokes rm zero times" \
  assert_eq "0" "$(grep -c '^rm ' <<<"$(sandbox_calls)" || true)"
"$REAL_RM" -rf "$dry_tmp"

real_tmp="$("$REAL_MKTEMP" -d)"
KIT_TEST_TMPDIR="$real_tmp" engine_run "KIT_YES=1"
t "issue #57: consented run exits 0" assert_eq "0" "$ENGINE_RC"
t "issue #57: consented run invokes mktemp once" \
  assert_eq "1" "$(grep -c '^mktemp ' <<<"$(sandbox_calls)" || true)"
t "issue #57: consented run cleans up staging dir on success" \
  bash -c '[[ -z "$(ls -A "$1")" ]]' _ "$real_tmp"

KIT_GPG_OUT="fpr:::::::::0000000000000000000000000000000000000000:"
KIT_TEST_TMPDIR="$real_tmp" engine_run "KIT_YES=1"
unset KIT_GPG_OUT
t "issue #57: consented GPG mismatch exits 1" assert_eq "1" "$ENGINE_RC"
t "issue #57: consented GPG mismatch invoked mktemp once" \
  assert_eq "1" "$(grep -c '^mktemp ' <<<"$(sandbox_calls)" || true)"
t "issue #57: consented run cleans up staging dir on failure" \
  bash -c '[[ -z "$(ls -A "$1")" ]]' _ "$real_tmp"
"$REAL_RM" -rf "$real_tmp"

suite_done "setup-engine"
