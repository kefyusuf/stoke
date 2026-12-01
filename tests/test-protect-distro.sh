#!/usr/bin/env bash
# S5 - protect-distro contract (setup/protect-distro.sh)
#
# Verifies flag parsing (--dry-run/--yes/-h), dry-run without root,
# KIT_ALLOW_ROOT enforcement, multi-dir systemd unit discovery, safe iteration
# without word-splitting, kit_run mutation routing, and non-zero exit if
# artifacts remain after fix.

set -u
export MSYS=winsymlinks:nativestrict
HERE="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
source "$HERE/lib.sh"

PROTECT="$HERE/../setup/protect-distro.sh"
WSL2_REL='5.15.167.4-microsoft-standard-WSL2'
REAL_RM="$(command -v rm 2>/dev/null || echo rm)"
REAL_LN="$(command -v ln 2>/dev/null || echo ln)"

pd_setup() {
  sandbox_new
  sandbox_path
  stub_cmd uname "$WSL2_REL"
  stub_cmd systemctl ''
  cat > "$SB_BIN/sudo" <<'EOF'
#!/usr/bin/env bash
while [[ "${1:-}" == -* ]]; do
  case "$1" in
    -u) shift 2 ;;
    *)  shift ;;
  esac
done
printf '%s\n' "sudo $*" >> "$STUB_LOG"
exec "$@"
EOF
  "$REAL_CHMOD" +x "$SB_BIN/sudo"
  stub_cmd docker ''
  PD_ROOT="$("$REAL_MKTEMP" -d)"
  PD_ETC="$PD_ROOT/etc/systemd/system"
  PD_LIB="$PD_ROOT/lib/systemd/system"
  PD_BIN="$PD_ROOT/usr/local/bin"
  PD_DESK="$PD_ROOT/mnt/wsl/docker-desktop"
  PD_SOCK="$PD_ROOT/docker.sock"
  mkdir -p "$PD_ETC" "$PD_LIB" "$PD_BIN" "$PD_DESK"
  printf '#!/usr/bin/env bash\nexit 0\n' > "$PD_DESK/docker"
  "$REAL_CHMOD" +x "$PD_DESK/docker"
}

pd_run() {
  local envspec="${1:-}"; shift || true
  PD_OUT="$( ( export KIT_DOCKER_SOCKET="$PD_SOCK"
               export KIT_USR_LOCAL_BIN="$PD_BIN"
               export KIT_SYSTEMD_DIRS="$PD_ETC:$PD_LIB"
               export KIT_DESKTOP_PATH_MARK="$PD_DESK"
               export KIT_SIMULATE_EUID="${PD_EUID-1000}"
               export SUDO_USER="${PD_SUDO_USER-kitrunner}"
               export PATH="$PD_BIN:$SB_BIN:$SANDBOX_ORIG_PATH"
               if [[ -n "$envspec" ]]; then export "${envspec%%=*}"="${envspec#*=}"; fi
               bash "$PROTECT" "$@" </dev/null ) 2>&1 3>&1 )"
  PD_RC=$?
}

# --- flag surface -----------------------------------------------------------------

pd_setup
pd_run "" -h
t "-h exits 0" assert_eq "0" "$PD_RC"
t "-h documents --dry-run" assert_contains "$PD_OUT" "--dry-run"

pd_run "" --bogus
t "unknown flag exits 2" assert_eq "2" "$PD_RC"

# --- dry-run without root (both flag orders) -------------------------------------

pd_setup
"$REAL_LN" -s "$PD_DESK/docker" "$PD_BIN/docker"
printf '[Unit]\nDescription=Desktop Proxy\n' > "$PD_LIB/docker-desktop-proxy.service"

PD_EUID=1000 pd_run "" fix --dry-run
t "fix --dry-run exits 0 without root" assert_eq "0" "$PD_RC"
t "fix --dry-run prints systemctl mask [DRY-RUN]" assert_contains "$PD_OUT" "[DRY-RUN] systemctl mask"
t "fix --dry-run prints rm [DRY-RUN]" assert_contains "$PD_OUT" "[DRY-RUN] rm -f --"
t "fix --dry-run executes zero mutations" \
  assert_eq "0" "$(grep -cE '^(systemctl mask|ln |rm )' <<<"$(sandbox_calls)" || true)"
t "fix --dry-run preserves unit file" bash -c '[[ -f "$1" ]]' _ "$PD_LIB/docker-desktop-proxy.service"
t "fix --dry-run preserves desktop symlink" bash -c '[[ -L "$1" ]]' _ "$PD_BIN/docker"

PD_EUID=1000 pd_run "" --dry-run fix
t "--dry-run fix (flag before subcommand) also exits 0 without root" assert_eq "0" "$PD_RC"

# --- root and KIT_ALLOW_ROOT guards ----------------------------------------------

PD_EUID=1000 pd_run "" fix --yes
t "fix without root exits 1" assert_eq "1" "$PD_RC"

PD_EUID=0 PD_SUDO_USER="" pd_run "KIT_ALLOW_ROOT=0" fix --yes
t "direct root without SUDO_USER and without KIT_ALLOW_ROOT exits 1" assert_eq "1" "$PD_RC"

pd_setup
PD_EUID=0 PD_SUDO_USER="" pd_run "KIT_ALLOW_ROOT=1" fix --yes
t "direct root with KIT_ALLOW_ROOT=1 proceeds and exits 0" assert_eq "0" "$PD_RC"

# --- /lib/systemd/system unit detection & masking check --------------------------

pd_setup
printf '[Unit]\nDescription=Desktop Proxy\n' > "$PD_LIB/docker-desktop.service"
pd_run "" check
t "check detects Desktop unit in second SYSTEMD dir (/lib/systemd/system)" assert_eq "1" "$PD_RC"

"$REAL_LN" -s /dev/null "$PD_ETC/docker-desktop.service"
pd_run "" check
t "masked unit in /etc/systemd/system suppresses /lib unit" assert_eq "0" "$PD_RC"

# --- fix routes through kit_run and returns non-zero when artifacts persist ------

pd_setup
"$REAL_LN" -s "$PD_DESK/docker" "$PD_BIN/docker"
# Stub rm as no-op so symlink intentionally persists after fix attempts removal.
stub_cmd rm ''
PD_EUID=0 PD_SUDO_USER="kitrunner" pd_run "" fix --yes
t "fix exits 1 if artifacts remain after fix" assert_eq "1" "$PD_RC"
t "fix called rm via kit_run" assert_contains "$(sandbox_calls)" "rm -f -- $PD_BIN/docker"

"$REAL_RM" -rf "$PD_ROOT"
suite_done "protect-distro"
