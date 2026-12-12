#!/usr/bin/env bash
# Installs Docker Engine (docker-ce) + buildx + compose plugin inside WSL2.
# Target: Debian/Ubuntu distros with apt. Run as a normal user (asks sudo).
# Reference: https://docs.docker.com/engine/install/ubuntu/
#
# Kit-wide mutation policy:
#   ./setup/setup-engine.sh            # consent prompt before any change
#   --dry-run / KIT_DRY_RUN=1          # print every change, execute nothing
#   --yes     / KIT_YES=1              # unattended (no prompt)
set -euo pipefail

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
KIT_LIB="$SCRIPT_DIR/lib/common.sh"
# shellcheck source=lib/common.sh
source "$KIT_LIB"

kit_require_wsl2

# --- flags ---------------------------------------------------------------------
usage() {
  cat <<'USAGE'
Usage: setup/setup-engine.sh [--dry-run] [--yes] [-h|--help]

  --dry-run   print every change, execute nothing   (alias: KIT_DRY_RUN=1)
  --yes       no consent prompt - unattended runs   (alias: KIT_YES=1)
  -h, --help  this text

Other kit guards: refuses WSL1/non-WSL hosts (KIT_ALLOW_LINUX=1 override),
refuses /mnt/* working dirs, refuses root without KIT_ALLOW_ROOT=1 SUDO_USER=...
USAGE
}

KIT_DRY_RUN="${KIT_DRY_RUN:-0}"
KIT_YES="${KIT_YES:-0}"
for arg in "$@"; do
  case "$arg" in
    --dry-run) KIT_DRY_RUN=1 ;;
    --yes)     KIT_YES=1 ;;
    -h|--help) usage; exit 0 ;;
    *) warn "Unknown option: $arg"; usage >&2; exit 2 ;;
  esac
done
export KIT_DRY_RUN KIT_YES

if [[ $EUID -eq 0 || "${KIT_SIMULATE_ROOT:-0}" == "1" ]]; then
  # Automation escape hatch: KIT_ALLOW_ROOT=1 SUDO_USER=<user> ./setup-engine.sh
  if [[ "${KIT_ALLOW_ROOT:-0}" == "1" ]]; then
    info "Running as root (KIT_ALLOW_ROOT=1); sudo calls are no-ops; target user: ${SUDO_USER:-root}"
  else
    warn "Run this as your normal user (it uses sudo internally), not as root."
    warn "For unattended/automation runs: KIT_ALLOW_ROOT=1 SUDO_USER=<user> $0"
    exit 1
  fi
fi
command -v apt-get >/dev/null || { warn "This script targets Debian/Ubuntu (apt). Adapt docs/setup-wsl2.md for other distros."; exit 1; }

# ext4 guard: builds from /mnt/* are ~5x slower (9P). Fail loudly, don't just warn.
case "${KIT_PWD:-$PWD}" in
  /mnt/*) warn "You are running from ${KIT_PWD:-$PWD} (Windows drive). Clone the repo inside the distro, e.g. ~/work/, and re-run from there."; exit 1 ;;
esac

info "Detecting distro for Docker's official apt repository"
# ubuntu and debian have separate repo paths; a hard-coded ubuntu URL 404s on
# Debian (apt-get update would fail) - decide from os-release via allowlist.
OS_RELEASE_FILE="${KIT_OS_RELEASE_FILE:-/etc/os-release}"
ID=""
VERSION_CODENAME=""
while IFS='=' read -r key val; do
  val="${val%$'\r'}"
  case "$val" in
    \"*\") val="${val#\"}" ; val="${val%\"}" ;;
    \'*\') val="${val#\'}" ; val="${val%\'}" ;;
  esac
  case "$key" in
    ID)               ID="$val" ;;
    VERSION_CODENAME) VERSION_CODENAME="$val" ;;
  esac
done < "$OS_RELEASE_FILE"
case "${ID:-}" in
  ubuntu) DOCKER_REPO_PATH="linux/ubuntu" ;;
  debian) DOCKER_REPO_PATH="linux/debian" ;;
  *) warn "Unsupported distro: ${ID:-unknown}. This script supports Ubuntu and Debian."; exit 1 ;;
esac
if [[ -z "${VERSION_CODENAME:-}" || ! "$VERSION_CODENAME" =~ ^[a-z0-9][a-z0-9._-]*$ ]]; then
  warn "Invalid or missing VERSION_CODENAME in $OS_RELEASE_FILE - cannot pick the apt repo."
  exit 1
fi

TARGET_USER="${SUDO_USER:-${USER:-}}"
if [[ -z "$TARGET_USER" ]]; then
  TARGET_USER="$(id -un 2>/dev/null || true)"
fi
[[ -n "$TARGET_USER" ]] || { warn "Cannot determine the invoking user (SUDO_USER/USER/id all unavailable)."; exit 1; }

# --- ownership snapshot (read-only probes, before any mutation) ------------------
# Records what pre-existed and tracks mutation progress so teardown reverses
# ONLY what the kit actually created (including partial-install recovery).
STATE_DIR="${KIT_STATE_DIR:-/var/lib/stoke}"
OWNERSHIP="$STATE_DIR/ownership.env"
APT_LIST="${KIT_APT_LIST:-/etc/apt/sources.list.d/docker.list}"
APT_KEYRING="${KIT_APT_KEYRING:-/etc/apt/keyrings/docker.asc}"
WSL_CONF="${KIT_WSL_CONF:-/etc/wsl.conf}"
DOCKER_GPG_FPR="${KIT_DOCKER_GPG_FPR:-9DC858229FC7DD38854AE2D88D81803C0EBFCD88}"

kit_pkg_installed() {
  [[ "$(dpkg-query -W -f='${Status}' "$1" 2>/dev/null || true)" == *"install ok installed"* ]]
}

kit_pkg_state() {
  local pkg="$1" out rc
  if ! command -v dpkg-query >/dev/null 2>&1; then
    printf 'unknown\n'
    return 0
  fi
  if out="$(dpkg-query -W -f='${Status}' "$pkg" 2>&1)"; then
    rc=0
  else
    rc=$?
  fi
  if [[ "$rc" -eq 0 ]]; then
    case "$out" in
      ""|*"not-installed") printf 'absent\n' ;;
      *"installed"*|*"unpacked"*|*"half-configured"*|*"triggers-"*|*"config-files"*)
        printf 'present\n' ;;
      *) printf 'unknown\n' ;;
    esac
  elif [[ "$rc" -eq 1 && ( -z "$out" || "$out" == *"no packages found"* ) ]]; then
    printf 'absent\n'
  else
    printf 'unknown\n'
  fi
}

kit_wslconf_has_systemd() {
  grep -qsE '^[[:space:]]*systemd[[:space:]]*=[[:space:]]*true([[:space:]]*(#.*)?)?$' "$WSL_CONF" 2>/dev/null
}

kit_sha256() {
  local f="$1"
  if [[ -f "$f" ]] && command -v sha256sum >/dev/null 2>&1; then
    sha256sum "$f" | awk '{print $1}'
  fi
}

kit_gpg_fpr() {
  local file="$1"
  [[ -f "$file" && -r "$file" ]] || return 0
  command -v gpg >/dev/null 2>&1 || return 0
  gpg --batch --show-keys --with-colons "$file" 2>/dev/null | awk -F: '$1 == "fpr" { print $10; exit }' | tr '[:lower:]' '[:upper:]'
}

kit_apt_list_compatible() {
  local file="$1" arch="$2" repo_path="$3" codename="$4" keyring="$5"
  [[ -f "$file" && -r "$file" ]] || return 1
  local want1 want2 line trimmed active=0
  want1="deb [arch=$arch signed-by=$keyring] https://download.docker.com/$repo_path $codename stable"
  want2="deb [signed-by=$keyring arch=$arch] https://download.docker.com/$repo_path $codename stable"
  while IFS= read -r line || [[ -n "$line" ]]; do
    line="${line%$'\r'}"
    trimmed="$(printf '%s' "$line" | awk '{$1=$1; print}')"
    [[ -z "$trimmed" || "$trimmed" == \#* ]] && continue
    active=$((active + 1))
    if [[ "$trimmed" != "$want1" && "$trimmed" != "$want2" ]]; then
      return 1
    fi
  done < "$file"
  [[ "$active" -eq 1 ]]
}

PKG_DOCKER_CE_PRESENT=0; kit_pkg_installed docker-ce && PKG_DOCKER_CE_PRESENT=1
PKG_DOCKER_CE_CLI_PRESENT=0; kit_pkg_installed docker-ce-cli && PKG_DOCKER_CE_CLI_PRESENT=1
PKG_CONTAINERD_IO_PRESENT=0; kit_pkg_installed containerd.io && PKG_CONTAINERD_IO_PRESENT=1
PKG_DOCKER_BUILDX_PRESENT=0; kit_pkg_installed docker-buildx-plugin && PKG_DOCKER_BUILDX_PRESENT=1
PKG_DOCKER_COMPOSE_PRESENT=0; kit_pkg_installed docker-compose-plugin && PKG_DOCKER_COMPOSE_PRESENT=1
DOCKER_CE_PRESENT="$PKG_DOCKER_CE_PRESENT"

SERVICE_DOCKER_ENABLED=0
if command -v systemctl >/dev/null 2>&1 && systemctl is-enabled docker >/dev/null 2>&1; then
  SERVICE_DOCKER_ENABLED=1
fi

GROUP_PRESENT=0; getent group docker >/dev/null 2>&1 && GROUP_PRESENT=1
USER_IN_GROUP=0
[[ " $(id -nG "$TARGET_USER" 2>/dev/null || true) " == *" docker "* ]] && USER_IN_GROUP=1

APT_LIST_PRESENT=0; [[ -e "$APT_LIST" ]] && APT_LIST_PRESENT=1
APT_KEYRING_PRESENT=0; [[ -e "$APT_KEYRING" ]] && APT_KEYRING_PRESENT=1
APT_REPO_PRESENT=0
[[ "$APT_LIST_PRESENT" == 1 || "$APT_KEYRING_PRESENT" == 1 ]] && APT_REPO_PRESENT=1

CONTEXT_KIT_ENGINE_PRESENT=0
if command -v docker >/dev/null 2>&1 && docker context inspect kit-engine >/dev/null 2>&1; then
  CONTEXT_KIT_ENGINE_PRESENT=1
fi

LEGACY_PRESENT=""
for pkg in docker.io docker-doc docker-compose podman-docker containerd runc; do
  kit_pkg_installed "$pkg" && LEGACY_PRESENT="${LEGACY_PRESENT:+$LEGACY_PRESENT }$pkg"
done
WSLCONF_SYSTEMD=0; kit_wslconf_has_systemd && WSLCONF_SYSTEMD=1

# Progress flags for the current/resumed installation.
MUTATED_APT_REPO=0
MUTATED_APT_LIST=0
MUTATED_APT_KEYRING=0
MUTATED_PACKAGES=0
PACKAGES_INTENT=0
PACKAGES_STATE=""
MUTATED_WSLCONF=0
MUTATED_SERVICE=0
MUTATED_GROUP=0
MUTATED_USER_GROUP=0
APT_LIST_SHA256=""
APT_KEYRING_SHA256=""

PRE_OWNERSHIP_EXISTS=0
EXISTING_SETUP_STATE=""
if [[ -f "$OWNERSHIP" ]]; then
  PRE_OWNERSHIP_EXISTS=1
  while IFS='=' read -r k v; do
    v="${v%$'\r'}"
    case "$k" in
      SETUP_STATE) EXISTING_SETUP_STATE="$v" ;;
    esac
  done < "$OWNERSHIP"
  # If resuming from a partial install, retain the original pre-state snapshot
  # while continuing mutation tracking.
  if [[ "$EXISTING_SETUP_STATE" == "partial" || "$EXISTING_SETUP_STATE" == "in_progress" ]]; then
    while IFS='=' read -r k v; do
      v="${v%$'\r'}"
      case "$k" in
        DOCKER_CE_PRESENT)           DOCKER_CE_PRESENT="$v" ;;
        PKG_DOCKER_CE_PRESENT)       PKG_DOCKER_CE_PRESENT="$v" ;;
        PKG_DOCKER_CE_CLI_PRESENT)   PKG_DOCKER_CE_CLI_PRESENT="$v" ;;
        PKG_CONTAINERD_IO_PRESENT)   PKG_CONTAINERD_IO_PRESENT="$v" ;;
        PKG_DOCKER_BUILDX_PRESENT)   PKG_DOCKER_BUILDX_PRESENT="$v" ;;
        PKG_DOCKER_COMPOSE_PRESENT)  PKG_DOCKER_COMPOSE_PRESENT="$v" ;;
        SERVICE_DOCKER_ENABLED)      SERVICE_DOCKER_ENABLED="$v" ;;
        GROUP_PRESENT)               GROUP_PRESENT="$v" ;;
        USER_IN_GROUP)               USER_IN_GROUP="$v" ;;
        APT_REPO_PRESENT)            APT_REPO_PRESENT="$v" ;;
        APT_LIST_PRESENT)            APT_LIST_PRESENT="$v" ;;
        APT_KEYRING_PRESENT)         APT_KEYRING_PRESENT="$v" ;;
        CONTEXT_KIT_ENGINE_PRESENT)  CONTEXT_KIT_ENGINE_PRESENT="$v" ;;
        LEGACY_PRESENT)              LEGACY_PRESENT="$v" ;;
        WSLCONF_SYSTEMD)             WSLCONF_SYSTEMD="$v" ;;
        TARGET_USER)                 TARGET_USER="$v" ;;
        MUTATED_APT_REPO)            MUTATED_APT_REPO="$v" ;;
        MUTATED_APT_LIST)            MUTATED_APT_LIST="$v" ;;
        MUTATED_APT_KEYRING)         MUTATED_APT_KEYRING="$v" ;;
        MUTATED_PACKAGES)            MUTATED_PACKAGES="$v" ;;
        PACKAGES_INTENT)             PACKAGES_INTENT="$v" ;;
        PACKAGES_STATE)              PACKAGES_STATE="$v" ;;
        MUTATED_WSLCONF)             MUTATED_WSLCONF="$v" ;;
        MUTATED_SERVICE)             MUTATED_SERVICE="$v" ;;
        MUTATED_GROUP)               MUTATED_GROUP="$v" ;;
        MUTATED_USER_GROUP)          MUTATED_USER_GROUP="$v" ;;
        APT_LIST_SHA256)             APT_LIST_SHA256="$v" ;;
        APT_KEYRING_SHA256)          APT_KEYRING_SHA256="$v" ;;
      esac
    done < "$OWNERSHIP"
  fi
fi

OWNERSHIP_LOCKED=0
if [[ "$PRE_OWNERSHIP_EXISTS" == 1 && "$EXISTING_SETUP_STATE" != "partial" && "$EXISTING_SETUP_STATE" != "in_progress" ]]; then
  OWNERSHIP_LOCKED=1
fi

write_ownership_manifest() {
  local state="$1"
  [[ "$OWNERSHIP_LOCKED" == 1 ]] && return 0
  local manifest
  manifest="KIT_OWNERSHIP_VERSION=2
SETUP_STATE=$state
DOCKER_CE_PRESENT=$DOCKER_CE_PRESENT
PKG_DOCKER_CE_PRESENT=$PKG_DOCKER_CE_PRESENT
PKG_DOCKER_CE_CLI_PRESENT=$PKG_DOCKER_CE_CLI_PRESENT
PKG_CONTAINERD_IO_PRESENT=$PKG_CONTAINERD_IO_PRESENT
PKG_DOCKER_BUILDX_PRESENT=$PKG_DOCKER_BUILDX_PRESENT
PKG_DOCKER_COMPOSE_PRESENT=$PKG_DOCKER_COMPOSE_PRESENT
SERVICE_DOCKER_ENABLED=$SERVICE_DOCKER_ENABLED
GROUP_PRESENT=$GROUP_PRESENT
USER_IN_GROUP=$USER_IN_GROUP
APT_REPO_PRESENT=$APT_REPO_PRESENT
APT_LIST_PRESENT=$APT_LIST_PRESENT
APT_KEYRING_PRESENT=$APT_KEYRING_PRESENT
CONTEXT_KIT_ENGINE_PRESENT=$CONTEXT_KIT_ENGINE_PRESENT
LEGACY_PRESENT=$LEGACY_PRESENT
WSLCONF_SYSTEMD=$WSLCONF_SYSTEMD
TARGET_USER=$TARGET_USER
MUTATED_APT_REPO=$MUTATED_APT_REPO
MUTATED_APT_LIST=$MUTATED_APT_LIST
MUTATED_APT_KEYRING=$MUTATED_APT_KEYRING
MUTATED_PACKAGES=$MUTATED_PACKAGES
PACKAGES_INTENT=$PACKAGES_INTENT
PACKAGES_STATE=$PACKAGES_STATE
MUTATED_WSLCONF=$MUTATED_WSLCONF
MUTATED_SERVICE=$MUTATED_SERVICE
MUTATED_GROUP=$MUTATED_GROUP
MUTATED_USER_GROUP=$MUTATED_USER_GROUP
APT_LIST_SHA256=$APT_LIST_SHA256
APT_KEYRING_SHA256=$APT_KEYRING_SHA256"
  kit_run sudo install -m 0755 -d "$STATE_DIR"
  kit_run sudo tee "${OWNERSHIP}.tmp" > /dev/null <<< "$manifest"
  kit_run sudo mv -f "${OWNERSHIP}.tmp" "$OWNERSHIP"
}

stage_dir=""
cleanup_stage_dir=""
CONSENT_GRANTED=0
SETUP_FINISHED=0

reconcile_package_state() {
  local any_changed=0 any_ambiguous=0 st pair pkg pre
  local -a pairs=(
    "docker-ce:$PKG_DOCKER_CE_PRESENT"
    "docker-ce-cli:$PKG_DOCKER_CE_CLI_PRESENT"
    "containerd.io:$PKG_CONTAINERD_IO_PRESENT"
    "docker-buildx-plugin:$PKG_DOCKER_BUILDX_PRESENT"
    "docker-compose-plugin:$PKG_DOCKER_COMPOSE_PRESENT"
  )
  for pair in "${pairs[@]}"; do
    pkg="${pair%%:*}"
    pre="${pair#*:}"
    st="$(kit_pkg_state "$pkg")"
    if [[ "$st" == "unknown" ]]; then
      any_ambiguous=1
    elif [[ "$pre" != 1 && "$st" == "present" ]]; then
      any_changed=1
    fi
  done
  if [[ "$any_ambiguous" == 1 ]]; then
    MUTATED_PACKAGES=1
    PACKAGES_STATE="ambiguous"
  elif [[ "$any_changed" == 1 ]]; then
    MUTATED_PACKAGES=1
    PACKAGES_STATE="partial"
  else
    MUTATED_PACKAGES=0
    PACKAGES_STATE="clean"
  fi
}

on_exit() {
  local rc=$?
  if ! kit_is_dry_run && [[ -n "$cleanup_stage_dir" && -d "$cleanup_stage_dir" ]]; then
    rm -rf -- "$cleanup_stage_dir"
  fi
  if ! kit_is_dry_run && [[ "$CONSENT_GRANTED" == 1 && "$SETUP_FINISHED" != 1 && "$OWNERSHIP_LOCKED" != 1 ]]; then
    if [[ "$PACKAGES_INTENT" == 1 && "$PACKAGES_STATE" == "in_progress" ]]; then
      reconcile_package_state
    fi
    if [[ "$MUTATED_APT_REPO" == 1 || "$MUTATED_PACKAGES" == 1 || "$MUTATED_WSLCONF" == 1 || "$MUTATED_SERVICE" == 1 || "$MUTATED_GROUP" == 1 || "$MUTATED_USER_GROUP" == 1 ]]; then
      write_ownership_manifest "partial" >/dev/null 2>&1 || true
      warn "Setup failed mid-run (exit $rc); partial ownership saved in $OWNERSHIP (run setup/teardown.sh to reverse completed steps)."
    else
      if [[ "$PRE_OWNERSHIP_EXISTS" == 0 ]]; then
        sudo rm -f "$OWNERSHIP" "${OWNERSHIP}.tmp" 2>/dev/null || true
      fi
    fi
  fi
}
trap on_exit EXIT

# --- plan + consent ---------------------------------------------------------------
if [[ "$DOCKER_CE_PRESENT" == 1 ]]; then
  kit_consent "setup-engine plan (distro: $ID/$VERSION_CODENAME):
  - existing Docker Engine detected - REUSING it (no package changes)
  - ownership: record pre-install state in $OWNERSHIP (if no record yet)
  - systemd: enable docker.service (writes systemd=true into $WSL_CONF only if needed)
  - group: ensure 'docker' group and '$TARGET_USER' membership"
else
  kit_consent "setup-engine plan (distro: $ID/$VERSION_CODENAME):
  - apt: add Docker's official repo ($APT_KEYRING, $APT_LIST) with GPG fingerprint check
  - apt: remove conflicting legacy packages (docker.io, docker-doc, docker-compose, podman-docker, containerd, runc)
  - apt: install docker-ce, docker-ce-cli, containerd.io, docker-buildx-plugin, docker-compose-plugin
  - ownership: atomically track pre-install state and mutation progress in $OWNERSHIP
  - systemd: enable docker.service (writes systemd=true into $WSL_CONF only if needed)
  - group: create 'docker' and add '$TARGET_USER' to it"
fi
CONSENT_GRANTED=1

if [[ "$OWNERSHIP_LOCKED" == 1 ]]; then
  info "Ownership record exists ($OWNERSHIP) - keeping the original snapshot"
fi

if [[ "$DOCKER_CE_PRESENT" == 1 ]]; then
  info "Existing Docker Engine detected - reusing it (no package changes)"
else
  want_fpr="$(printf '%s' "$DOCKER_GPG_FPR" | tr '[:lower:]' '[:upper:]')"
  if [[ -e "$APT_LIST" ]]; then
    apt_arch="$(dpkg --print-architecture)"
    if ! kit_apt_list_compatible "$APT_LIST" "$apt_arch" "$DOCKER_REPO_PATH" "$VERSION_CODENAME" "$APT_KEYRING"; then
      warn "Pre-existing APT list ($APT_LIST) differs from expected Docker repository ($DOCKER_REPO_PATH $VERSION_CODENAME) - refusing to overwrite. Remove or align it and re-run."
      exit 1
    fi
  fi
  if [[ -e "$APT_KEYRING" ]] && command -v gpg >/dev/null 2>&1; then
    existing_fpr="$(kit_gpg_fpr "$APT_KEYRING")"
    if [[ "$existing_fpr" != "$want_fpr" ]]; then
      warn "Pre-existing APT keyring ($APT_KEYRING) does not match expected Docker GPG fingerprint ($want_fpr, got ${existing_fpr:-none}) - refusing to overwrite. Remove or align it and re-run."
      exit 1
    fi
  fi

  info "Installing prerequisites"
  kit_run sudo apt-get update
  kit_run sudo env DEBIAN_FRONTEND=noninteractive apt-get install -y ca-certificates curl gnupg

  info "Adding Docker's official apt repository ($ID / $VERSION_CODENAME)"
  if [[ -e "$APT_KEYRING" ]]; then
    if ! kit_is_dry_run; then
      existing_fpr="$(kit_gpg_fpr "$APT_KEYRING")"
      if [[ "$existing_fpr" != "$want_fpr" ]]; then
        warn "Pre-existing APT keyring ($APT_KEYRING) does not match expected Docker GPG fingerprint ($want_fpr, got ${existing_fpr:-none}) - refusing to overwrite. Remove or align it and re-run."
        exit 1
      fi
    fi
    info "Existing Docker APT keyring ($APT_KEYRING) matches expected fingerprint - reusing it"
  else
    if kit_is_dry_run; then
      dry_run_tmp="${TMPDIR:-/tmp}"
      stage_dir="${dry_run_tmp%/}/kit-engine-dry-run"
    else
      stage_dir="$(mktemp -d)"
      cleanup_stage_dir="$stage_dir"
    fi
    stage_key="$stage_dir/docker.asc"
    kit_run curl -fsSL "https://download.docker.com/$DOCKER_REPO_PATH/gpg" -o "$stage_key"
    if ! kit_is_dry_run; then
      got_fpr="$(kit_gpg_fpr "$stage_key")"
      if [[ "$got_fpr" != "$want_fpr" ]]; then
        warn "Docker GPG key fingerprint mismatch: expected $want_fpr, got ${got_fpr:-none} - aborting."
        exit 1
      fi
    fi
    kit_run sudo install -m 0755 -d "$(dirname "$APT_KEYRING")"
    kit_run sudo install -m 0644 "$stage_key" "${APT_KEYRING}.tmp"
    kit_run sudo mv -f "${APT_KEYRING}.tmp" "$APT_KEYRING"
    if ! kit_is_dry_run; then
      MUTATED_APT_KEYRING=1
      MUTATED_APT_REPO=1
      APT_KEYRING_SHA256="$(kit_sha256 "$APT_KEYRING")"
    fi
  fi

  if [[ -e "$APT_LIST" ]]; then
    info "Existing Docker APT list ($APT_LIST) matches expected repository - reusing it"
  else
    sources_line="deb [arch=$(dpkg --print-architecture) signed-by=$APT_KEYRING] https://download.docker.com/$DOCKER_REPO_PATH $VERSION_CODENAME stable"
    if [[ ! -d "$(dirname "$APT_LIST")" ]]; then
      kit_run sudo install -m 0755 -d "$(dirname "$APT_LIST")"
    fi
    # Herestring (not `echo |`) on purpose: in dry-run the consumer side of
    # kit_run does not read stdin, and a pipe producer would die of SIGPIPE.
    kit_run sudo tee "$APT_LIST" > /dev/null <<< "$sources_line"
    if ! kit_is_dry_run; then
      MUTATED_APT_LIST=1
      MUTATED_APT_REPO=1
      APT_LIST_SHA256="$(kit_sha256 "$APT_LIST")"
    fi
  fi

  if ! kit_is_dry_run && [[ "$MUTATED_APT_REPO" == 1 ]]; then
    write_ownership_manifest "in_progress"
  fi

  info "Removing conflicting legacy packages (if any)"
  for pkg in docker.io docker-doc docker-compose podman-docker containerd runc; do
    kit_run sudo env DEBIAN_FRONTEND=noninteractive apt-get remove -y "$pkg" 2>/dev/null || true
  done

  info "Refreshing apt lists (docker repo just added)"
  kit_run sudo apt-get update

  info "Installing Docker Engine + buildx + compose plugin"
  if ! kit_is_dry_run; then
    PACKAGES_INTENT=1
    MUTATED_PACKAGES=1
    PACKAGES_STATE="in_progress"
    write_ownership_manifest "in_progress"
  fi
  kit_run sudo env DEBIAN_FRONTEND=noninteractive apt-get install -y docker-ce docker-ce-cli containerd.io \
    docker-buildx-plugin docker-compose-plugin
  if ! kit_is_dry_run; then
    MUTATED_PACKAGES=1
    PACKAGES_STATE="installed"
    write_ownership_manifest "in_progress"
  fi
fi

# systemd: needed for the docker service to persist across WSL restarts.
# `systemctl is-system-running` exits 1 in `degraded` state too; judge by output.
systemd_state=""
if command -v systemctl >/dev/null 2>&1; then
  systemd_state="$(systemctl is-system-running 2>/dev/null || true)"
fi
if [[ "$systemd_state" != "running" && "$systemd_state" != "degraded" ]]; then
  if ! kit_wslconf_has_systemd; then
    info "Enabling systemd in $WSL_CONF (required for the docker service)"
    if grep -qsE '^[[:space:]]*\[boot\]([[:space:]]*(#.*)?)?$' "$WSL_CONF" 2>/dev/null; then
      updated_wslconf="$(awk '
        BEGIN { in_boot=0; done=0 }
        /^[[:space:]]*\[/ {
          if (in_boot && !done) { print "systemd=true"; done=1 }
          in_boot = ($0 ~ /^[[:space:]]*\[boot\]([[:space:]]*(#.*)?)?$/)
          print
          next
        }
        in_boot && /^[[:space:]]*systemd[[:space:]]*=/ {
          if (!done) { print "systemd=true"; done=1 }
          next
        }
        { print }
        END { if (in_boot && !done) print "systemd=true" }
      ' "$WSL_CONF")"
      kit_run sudo tee "$WSL_CONF" > /dev/null <<< "$updated_wslconf"
    else
      kit_run sudo tee -a "$WSL_CONF" > /dev/null <<< $'\n[boot]\nsystemd=true'
    fi
    if ! kit_is_dry_run; then MUTATED_WSLCONF=1; fi
    warn "systemd enabled - after this script finishes, run 'wsl --shutdown' from Windows and reopen this terminal."
  fi
fi

if [[ "$systemd_state" == "running" || "$systemd_state" == "degraded" ]]; then
  info "Enabling and starting the docker service"
  kit_run sudo systemctl enable --now docker
  if ! kit_is_dry_run && [[ "$SERVICE_DOCKER_ENABLED" == 0 ]]; then MUTATED_SERVICE=1; fi
else
  warn "systemd not active yet - after 'wsl --shutdown', run: sudo systemctl enable --now docker"
fi

info "Adding '$TARGET_USER' to the docker group"
kit_run sudo groupadd docker 2>/dev/null || true
if ! kit_is_dry_run && [[ "$GROUP_PRESENT" == 0 ]]; then MUTATED_GROUP=1; fi
kit_run sudo usermod -aG docker "$TARGET_USER"
if ! kit_is_dry_run && [[ "$USER_IN_GROUP" == 0 ]]; then MUTATED_USER_GROUP=1; fi

if kit_is_dry_run; then
  kit_dry_run_footer
  exit 0
fi

SETUP_FINISHED=1
write_ownership_manifest "completed"

info "Setup complete."
cat <<'NEXT'

Next steps:
  1. Apply the group membership:  log out & back in, or run:  newgrp docker
  2. Sanity check:                docker version && docker buildx version
  3. Shared cache registry:       docker compose -f cache-stack/docker-compose.registry.yml up -d
  4. Prove the cache loop:        ./setup/verify.sh
  5. Daily health report:         ./setup/doctor.sh
  6. Docker Desktop coexists?     Guard this distro:  ./setup/protect-distro.sh check
  7. Remove everything again:     ./setup/teardown.sh --dry-run first, then without it

NEXT

# Desktop coexistence auto-check (read-only, best-effort): catches the common
# case of Desktop's WSL integration being ON while we installed - the user
# learns immediately instead of on the first weird docker call.
if [[ -x "$SCRIPT_DIR/protect-distro.sh" ]]; then
  info "Docker Desktop coexistence check:"
  "$SCRIPT_DIR/protect-distro.sh" check || true
fi
