#!/usr/bin/env bash
# Keeps THIS distro's Docker engine independent from Docker Desktop's WSL
# integration ("injection").
#
# What Desktop's integration does to an integrated distro (all three shadow or
# hijack the kit's engine):
#   1. symlinks /usr/local/bin/docker{,-compose} -> /mnt/wsl/docker-desktop/...
#      (PATH: /usr/local/bin precedes /usr/bin, so it shadows docker-ce's CLI)
#   2. repoints /var/run/docker.sock at its shared socket
#      (so even our CLI talks to Desktop's engine)
#   3. installs a docker-desktop-proxy systemd unit to keep 1+2 in place
#
# Usage:
#   ./setup/protect-distro.sh check     # report who owns CLI + socket (default)
#   ./setup/protect-distro.sh fix       # remove Desktop artifacts, restore our
#                                       # socket, pin default context to it
#                                       # (root/sudo; reversible — see docs/migration.md)
# Exit codes: 0 = clean, 1 = Desktop artifacts detected / fix failed.
set -euo pipefail

KIT_LIB="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)/lib/common.sh"
# shellcheck source=lib/common.sh
source "$KIT_LIB"

kit_require_wsl2

info() { if _kit_color 1; then printf '\033[1;32m==> %s\033[0m\n' "$*"; else printf '==> %s\n' "$*"; fi; }
ok()   { if _kit_color 1; then printf '\033[1;32m  PASS  %s\033[0m\n' "$*"; else printf '  PASS  %s\n' "$*"; fi; }
bad()  { if _kit_color 2; then printf '\033[1;31m  FAIL  %s\033[0m\n' "$*" >&2; else printf '  FAIL  %s\033[0m\n' "$*" >&2; fi; }
warn() { if _kit_color 2; then printf '\033[1;33m  WARN  %s\033[0m\n' "$*" >&2; else printf '  WARN  %s\n' "$*" >&2; fi; }

usage() {
  cat <<'USAGE'
Usage: setup/protect-distro.sh [check|fix] [--dry-run] [--yes] [-h|--help]

  check       report who owns CLI, socket, units, and symlinks (default)
  fix         remove Desktop artifacts, mask proxy units, pin context 'kit-engine'
  --dry-run   print every change, execute nothing   (alias: KIT_DRY_RUN=1)
  --yes       no consent prompt - unattended runs   (alias: KIT_YES=1)
  -h, --help  this text
USAGE
}

KIT_DRY_RUN="${KIT_DRY_RUN:-0}"
KIT_YES="${KIT_YES:-0}"
MODE=""
for arg in "$@"; do
  case "$arg" in
    check|fix)
      if [[ -n "$MODE" ]]; then
        warn "Unexpected extra command: $arg"
        usage >&2
        exit 2
      fi
      MODE="$arg"
      ;;
    --dry-run) KIT_DRY_RUN=1 ;;
    --yes)     KIT_YES=1 ;;
    -h|--help) usage; exit 0 ;;
    *) warn "Unknown option: $arg"; usage >&2; exit 2 ;;
  esac
done
MODE="${MODE:-check}"
export KIT_DRY_RUN KIT_YES

SOCKET="${KIT_DOCKER_SOCKET:-/var/run/docker.sock}"
USR_LOCAL_BIN="${KIT_USR_LOCAL_BIN:-/usr/local/bin}"
SYSTEMD_DIRS_STR="${KIT_SYSTEMD_DIRS:-/etc/systemd/system:/lib/systemd/system}"
IFS=':' read -r -a SYSTEMD_DIRS <<< "$SYSTEMD_DIRS_STR"
ETC_SYSTEMD_DIR="${SYSTEMD_DIRS[0]:-/etc/systemd/system}"
DESKTOP_PATH_MARK="${KIT_DESKTOP_PATH_MARK:-/mnt/wsl/docker-desktop}"

failures=0
note_fail() { bad "$*"; failures=$((failures + 1)); }

# --- gather current state ------------------------------------------------------
gather_state() {
  CLI_PATH=$(command -v docker 2>/dev/null || true)
  CLI_REAL=$(readlink -f "${CLI_PATH:-/nonexistent-docker}" 2>/dev/null || echo "n/a")
  SOCKET_LINK=$(readlink "$SOCKET" 2>/dev/null || true)
  local seen="" raw_units dir unit_path unit_name
  DESKTOP_UNITS=""
  for dir in "${SYSTEMD_DIRS[@]}"; do
    [[ -d "$dir" ]] || continue
    raw_units=$(find "$dir" -maxdepth 1 -name '*docker-desktop*' -not -type l 2>/dev/null || true)
    while IFS= read -r unit_path; do
      [[ -n "$unit_path" ]] || continue
      unit_name="$(basename "$unit_path")"
      if [[ "$(readlink "$ETC_SYSTEMD_DIR/$unit_name" 2>/dev/null || true)" == "/dev/null" ]]; then
        continue
      fi
      case $'\n'"$seen"$'\n' in
        *$'\n'"$unit_name"$'\n'*) continue ;;
      esac
      seen="${seen}${seen:+$'\n'}${unit_name}"
      DESKTOP_UNITS="${DESKTOP_UNITS}${DESKTOP_UNITS:+$'\n'}${unit_path}"
    done <<< "$raw_units"
  done
  DESKTOP_SYMLINKS=""
  if [ -d "$USR_LOCAL_BIN" ]; then
    DESKTOP_SYMLINKS=$(find "$USR_LOCAL_BIN" -maxdepth 1 \( -name 'docker' -o -name 'docker-compose' -o -name 'docker-credential-*' \) -type l \
      -exec sh -c 'readlink -f "$1" | grep -qF "$2"' _ {} "$DESKTOP_PATH_MARK" \; -print 2>/dev/null || true)
  fi
}
gather_state

report() {
  echo "  CLI          : ${CLI_PATH:-none} -> ${CLI_REAL}"
  echo "  socket       : ${SOCKET} ${SOCKET_LINK:+-> symlink: ${SOCKET_LINK}}"
  [ -z "$DESKTOP_UNITS" ]     || echo "  desktop units: $(printf '%s\n' "$DESKTOP_UNITS" | tr '\n' ' ')"
  [ -z "$DESKTOP_SYMLINKS" ]  || echo "  desktop symlinks: $(printf '%s\n' "$DESKTOP_SYMLINKS" | tr '\n' ' ')"
  [ -z "${DOCKER_HOST:-}" ]   || echo "  DOCKER_HOST  : ${DOCKER_HOST} (env override active)"
}

# --- check mode -----------------------------------------------------------------
check() {
  echo "--- distro docker ownership:"
  report
  if [ -z "$CLI_PATH" ]; then
    warn "no docker CLI found in PATH (engine not installed here?)"
  elif [[ "$CLI_REAL" == "$DESKTOP_PATH_MARK"* ]]; then
    note_fail "docker CLI is Docker Desktop's injected binary: $CLI_REAL"
  else
    ok "docker CLI belongs to this distro ($CLI_REAL)"
  fi
  if [[ "$SOCKET_LINK" == *"docker-desktop"* ]]; then
    note_fail "socket hijacked: $SOCKET -> $SOCKET_LINK"
  elif [ -z "$SOCKET_LINK" ] && [ -S "$SOCKET" ]; then
    ok "socket is a real local socket (ours)"
  elif [ -e "$SOCKET" ]; then
    warn "socket is neither ours nor visibly hijacked: $(stat -c '%A %N' "$SOCKET")"
  else
    warn "socket not present (engine not running?)"
  fi
  if [ -n "$DESKTOP_UNITS" ]; then
    note_fail "Desktop integration units present: $(printf '%s\n' "$DESKTOP_UNITS" | sed -e 's|.*/||' | tr '\n' ' ')"
  fi
  if [ -n "$DESKTOP_SYMLINKS" ]; then
    note_fail "Desktop CLI symlinks present: $(printf '%s\n' "$DESKTOP_SYMLINKS" | sed -e 's|.*/||' | tr '\n' ' ')"
  fi
  echo ""
  if [ "$failures" -eq 0 ]; then
    ok "distro is independent from Docker Desktop"
    if [ -n "$CLI_PATH" ] && [[ "$CLI_REAL" != "$DESKTOP_PATH_MARK"* ]]; then
      docker version --format '  server: {{.Server.Version}}' 2>/dev/null \
        || warn "  (daemon not reachable right now)"
    fi
    return 0
  fi
  bad "$failures injection signal(s) - run 'fix' to clean (see docs/migration.md)"
  return 1
}

# --- fix mode --------------------------------------------------------------------
fix() {
  local effective_uid="${KIT_SIMULATE_EUID:-$EUID}"
  if ! kit_is_dry_run; then
    if [[ "$effective_uid" -ne 0 ]]; then
      warn "fix needs root: run with sudo, or as root with KIT_ALLOW_ROOT=1 SUDO_USER=<user>"
      exit 1
    fi
    if [[ -z "${SUDO_USER:-}" && "${KIT_ALLOW_ROOT:-0}" != "1" ]]; then
      warn "Run with sudo from your normal user, or set KIT_ALLOW_ROOT=1 SUDO_USER=<user>."
      exit 1
    fi
  fi
  TARGET_USER="${SUDO_USER:-${USER:-}}"
  if [[ -z "$TARGET_USER" ]]; then
    TARGET_USER="$(id -un 2>/dev/null || true)"
  fi
  [[ -n "$TARGET_USER" ]] || { warn "Cannot determine the invoking user (SUDO_USER/USER/id all unavailable)."; exit 1; }

  kit_consent "protect-distro 'fix' plan:
  - mask Desktop proxy systemd units (reversible: systemctl unmask)
  - remove Desktop CLI symlinks from $USR_LOCAL_BIN
  - restart docker.socket/docker to restore the local socket
  - pin default docker context 'kit-engine' to $SOCKET for $TARGET_USER
Reversible - full checklist in docs/migration.md."

  if [ -n "$DESKTOP_UNITS" ]; then
    local u unit_name mask_path
    while IFS= read -r u; do
      [[ -n "$u" ]] || continue
      unit_name="$(basename "$u")"
      mask_path="$ETC_SYSTEMD_DIR/$unit_name"
      info "neutralizing $unit_name (blocks Desktop from restarting its proxy)"
      kit_run systemctl mask --now --force "$unit_name" >/dev/null 2>&1 || true
      # Some systemd builds refuse to overwrite an existing unit file even with
      # --force - explicitly mask in the override directory when still unmasked.
      if [ -f "$mask_path" ] && [ ! -L "$mask_path" ]; then
        kit_run rm -f -- "$mask_path"
        kit_run ln -s /dev/null "$mask_path"
        kit_run systemctl daemon-reload 2>/dev/null || true
      elif [ ! -e "$mask_path" ] && [ ! -L "$mask_path" ]; then
        kit_run ln -s /dev/null "$mask_path"
        kit_run systemctl daemon-reload 2>/dev/null || true
      fi
      if ! kit_is_dry_run; then
        if [ "$(readlink "$mask_path" 2>/dev/null || true)" = "/dev/null" ]; then
          ok "$unit_name masked (-> /dev/null)"
        else
          warn "could not neutralize $unit_name (Desktop may restart its proxy)"
        fi
      fi
    done <<< "$DESKTOP_UNITS"
    kit_run systemctl daemon-reload 2>/dev/null || true
  fi

  if [ -n "$DESKTOP_SYMLINKS" ]; then
    info "removing Desktop CLI symlinks"
    while IFS= read -r f; do
      [[ -n "$f" ]] || continue
      kit_run rm -f -- "$f"
    done <<< "$DESKTOP_SYMLINKS"
  fi

  if [[ "$SOCKET_LINK" == *"docker-desktop"* ]]; then
    info "restoring local socket via our docker.socket"
    kit_run systemctl restart docker.socket docker 2>/dev/null || kit_run systemctl restart docker || true
  fi

  # Belt & suspenders: pin the default docker CONTEXT to the local socket for
  # the target user, so even a re-injected Desktop CLI talks to OUR engine
  # (contexts are client-side and shared across CLI binaries).
  if [ -S "$SOCKET" ] && [ -n "$TARGET_USER" ] && [ "$TARGET_USER" != "root" ]; then
    if sudo -u "$TARGET_USER" -H docker context inspect kit-engine >/dev/null 2>&1; then
      info "context 'kit-engine' already exists for $TARGET_USER"
    else
      info "creating context 'kit-engine' (pinned to $SOCKET) for $TARGET_USER"
      kit_run sudo -u "$TARGET_USER" -H docker context create kit-engine --docker "host=unix://${SOCKET}" >/dev/null
    fi
    kit_run sudo -u "$TARGET_USER" -H docker context use kit-engine >/dev/null
    ok "default context pinned to the kit engine for $TARGET_USER"
  fi

  if kit_is_dry_run; then
    kit_dry_run_footer
    return 0
  fi

  # Re-evaluate state and propagate non-zero exit if injection signals persist.
  gather_state
  failures=0
  echo ""
  local rc=0
  check || rc=$?
  info "Note: 'fix' is reversible — if you WANT Desktop's engine in this distro,"
  info "re-enable WSL Integration in Desktop settings and: systemctl unmask <unit>."
  return "$rc"
}

case "$MODE" in
  check) check ;;
  fix)   fix ;;
esac
