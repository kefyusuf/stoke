#!/usr/bin/env bash
# Removes what the kit's setup scripts installed — in reverse-safe order:
#   containers down -> contexts rm -> bridge drop-in rm -> services off ->
#   group out -> packages purge -> apt repo files rm -> optional .wslconfig restore
#
# Kit-wide mutation policy: --dry-run / KIT_DRY_RUN=1 previews every reversal
# without executing; --yes / KIT_YES=1 runs unattended.
#
# Ownership & safety:
#   - Uses /var/lib/stoke/ownership.env (v1 or v2) to reverse ONLY resources
#     created by stoke (including partial-install recovery).
#   - When ownership is unknown or unreadable, pre-existing/untracked system
#     packages, groups, and services are PRESERVED by default unless
#     --force-legacy is passed.
#   - Externally modified APT repo/keyring files are preserved and warned on.
#   - /var/lib/docker and %USERPROFILE%\.wslconfig stay untouched unless
#     --purge-data / --restore-wslconfig is explicitly passed.
set -euo pipefail

KIT_LIB="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)/lib/common.sh"
# shellcheck source=lib/common.sh
source "$KIT_LIB"

kit_require_wsl2

# --- flags ---------------------------------------------------------------------
usage() {
  cat <<'USAGE'
Usage: setup/teardown.sh [--dry-run] [--yes] [--purge-data] [--restore-wslconfig] [--force-legacy] [-h|--help]

  --dry-run             preview every reversal, change nothing (alias: KIT_DRY_RUN=1)
  --yes                 no consent prompt - unattended runs (alias: KIT_YES=1)
  --purge-data          ALSO delete the docker data root /var/lib/docker (image/layer data!)
  --restore-wslconfig   restore the newest %USERPROFILE%\.wslconfig.bak.* written by setup-wsl.ps1
  --force-legacy        opt in to full system package/group/service reversal when ownership is unknown
  -h, --help            this text

Default behavior: docker data root and .wslconfig are LEFT in place.
Resources that pre-existed the kit are kept (ownership record:
/var/lib/stoke/ownership.env, written by setup-engine.sh). When ownership is
unknown, only kit-namespaced artifacts (cache-stack, kit-engine, kit-tcp.conf)
are removed unless --force-legacy is passed.
The WSL distro itself (and your sources in ~/work) is never touched.
USAGE
}

KIT_DRY_RUN="${KIT_DRY_RUN:-0}"
KIT_YES="${KIT_YES:-0}"
PURGE_DATA=0
RESTORE_WSLCONFIG=0
FORCE_LEGACY=0
for arg in "$@"; do
  case "$arg" in
    --dry-run)            KIT_DRY_RUN=1 ;;
    --yes)                KIT_YES=1 ;;
    --purge-data)         PURGE_DATA=1 ;;
    --restore-wslconfig)  RESTORE_WSLCONFIG=1 ;;
    --force-legacy)       FORCE_LEGACY=1 ;;
    -h|--help)            usage; exit 0 ;;
    *) warn "Unknown option: $arg"; usage >&2; exit 2 ;;
  esac
done
export KIT_DRY_RUN KIT_YES

if [[ $EUID -eq 0 ]]; then
  if [[ "${KIT_ALLOW_ROOT:-0}" == "1" ]]; then
    info "Running as root (KIT_ALLOW_ROOT=1); sudo calls are no-ops; target user: ${SUDO_USER:-root}"
  else
    warn "Run this as your normal user (it uses sudo internally), not as root."
    warn "For unattended/automation runs: KIT_ALLOW_ROOT=1 SUDO_USER=<user> $0"
    exit 1
  fi
fi

REPO_ROOT=$(cd "$(dirname "$0")/.." && pwd)
cd "$REPO_ROOT"

TARGET_USER="${SUDO_USER:-${USER:-}}"
if [[ -z "$TARGET_USER" ]]; then
  TARGET_USER="$(id -un 2>/dev/null || true)"
fi
[[ -n "$TARGET_USER" ]] || { warn "Cannot determine the invoking user (SUDO_USER/USER/id all unavailable)."; exit 1; }

# setup-wsl.ps1 backs up %USERPROFILE%\.wslconfig (Windows side). Resolve that
# profile through WSL interop; fall back to $HOME when interop is unavailable.
kit_wslconfig_default() {
  local win_home=""
  if command -v cmd.exe >/dev/null 2>&1 && command -v wslpath >/dev/null 2>&1; then
    win_home="$(wslpath -u "$(cmd.exe /c 'echo %USERPROFILE%' 2>/dev/null | tr -d '\r')" 2>/dev/null || true)"
  fi
  printf '%s\n' "${win_home:+$win_home/.wslconfig}"
}
WSLCONFIG="${KIT_WSLCONFIG:-$(kit_wslconfig_default)}"
WSLCONFIG="${WSLCONFIG:-${HOME:-/root}/.wslconfig}"
DATA_ROOT="${KIT_DOCKER_DATA_ROOT:-/var/lib/docker}"
TCP_DROPIN="${KIT_TCP_DROPIN:-/etc/systemd/system/docker.service.d/kit-tcp.conf}"
STATE_DIR="${KIT_STATE_DIR:-/var/lib/stoke}"
OWNERSHIP="$STATE_DIR/ownership.env"
APT_LIST="${KIT_APT_LIST:-/etc/apt/sources.list.d/docker.list}"
APT_KEYRING="${KIT_APT_KEYRING:-/etc/apt/keyrings/docker.asc}"

# --- ownership: classify pre-existing, kit-owned, partial, and unknown ---------
OWNERSHIP_STATE="unknown"
OWNERSHIP_VER=""
SETUP_STATE=""

DOCKER_CE_PRESENT=0
PKG_DOCKER_CE_PRESENT=""
PKG_DOCKER_CE_CLI_PRESENT=""
PKG_CONTAINERD_IO_PRESENT=""
PKG_DOCKER_BUILDX_PRESENT=""
PKG_DOCKER_COMPOSE_PRESENT=""
SERVICE_DOCKER_ENABLED=""
GROUP_PRESENT=0
USER_IN_GROUP=0
APT_REPO_PRESENT=0
APT_LIST_PRESENT=""
APT_KEYRING_PRESENT=""
LEGACY_REMOVED=""
APT_LIST_SHA256=""
APT_KEYRING_SHA256=""

MUTATED_APT_REPO=""
MUTATED_APT_LIST=""
MUTATED_APT_KEYRING=""
MUTATED_PACKAGES=""
PACKAGES_INTENT=""
PACKAGES_STATE=""
MUTATED_SERVICE=""
MUTATED_GROUP=""
MUTATED_USER_GROUP=""
RECORDED_TARGET_USER=""
GROUP_MEMBER_USER=""
GROUP_MEMBER_SKIP_REASON=""

kit_valid_username() {
  local user="$1"
  [[ -n "$user" && "${#user}" -le 32 && "$user" =~ ^[a-zA-Z_][a-zA-Z0-9_.-]*\$?$ ]]
}

if [[ -f "$OWNERSHIP" ]]; then
  recognized=0
  while IFS='=' read -r key val; do
    val="${val%$'\r'}"
    case "$key" in
      KIT_OWNERSHIP_VERSION)       OWNERSHIP_VER="$val"; recognized=1 ;;
      SETUP_STATE)                 SETUP_STATE="$val"; recognized=1 ;;
      DOCKER_CE_PRESENT)           DOCKER_CE_PRESENT="$val"; recognized=1 ;;
      PKG_DOCKER_CE_PRESENT)       PKG_DOCKER_CE_PRESENT="$val" ;;
      PKG_DOCKER_CE_CLI_PRESENT)   PKG_DOCKER_CE_CLI_PRESENT="$val" ;;
      PKG_CONTAINERD_IO_PRESENT)   PKG_CONTAINERD_IO_PRESENT="$val" ;;
      PKG_DOCKER_BUILDX_PRESENT)   PKG_DOCKER_BUILDX_PRESENT="$val" ;;
      PKG_DOCKER_COMPOSE_PRESENT)  PKG_DOCKER_COMPOSE_PRESENT="$val" ;;
      SERVICE_DOCKER_ENABLED)      SERVICE_DOCKER_ENABLED="$val" ;;
      GROUP_PRESENT)               GROUP_PRESENT="$val"; recognized=1 ;;
      USER_IN_GROUP)               USER_IN_GROUP="$val"; recognized=1 ;;
      APT_REPO_PRESENT)            APT_REPO_PRESENT="$val"; recognized=1 ;;
      APT_LIST_PRESENT)            APT_LIST_PRESENT="$val" ;;
      APT_KEYRING_PRESENT)         APT_KEYRING_PRESENT="$val" ;;
      LEGACY_PRESENT)              LEGACY_REMOVED="$val" ;;
      APT_LIST_SHA256)             APT_LIST_SHA256="$val" ;;
      APT_KEYRING_SHA256)          APT_KEYRING_SHA256="$val" ;;
      MUTATED_APT_REPO)            MUTATED_APT_REPO="$val" ;;
      MUTATED_APT_LIST)            MUTATED_APT_LIST="$val" ;;
      MUTATED_APT_KEYRING)         MUTATED_APT_KEYRING="$val" ;;
      MUTATED_PACKAGES)            MUTATED_PACKAGES="$val" ;;
      PACKAGES_INTENT)             PACKAGES_INTENT="$val" ;;
      PACKAGES_STATE)              PACKAGES_STATE="$val" ;;
      MUTATED_SERVICE)             MUTATED_SERVICE="$val" ;;
      MUTATED_GROUP)               MUTATED_GROUP="$val" ;;
      MUTATED_USER_GROUP)          MUTATED_USER_GROUP="$val" ;;
      TARGET_USER)                 RECORDED_TARGET_USER="$val" ;;
    esac
  done < "$OWNERSHIP"
  if [[ "$recognized" == 1 && ( "$OWNERSHIP_VER" == "1" || "$OWNERSHIP_VER" == "2" || -z "$OWNERSHIP_VER" ) ]]; then
    OWNERSHIP_STATE="known"
  else
    OWNERSHIP_STATE="corrupt"
  fi
fi

OWN_DOCKER_CE=0; OWN_SERVICE=0; OWN_GROUP=0; OWN_USER=0; OWN_APT_LIST=0; OWN_APT_KEYRING=0
TARGET_PKGS=()
AMBIGUOUS_STATE=0
AMBIGUOUS_REASONS=()
record_ambiguous() {
  warn "Ambiguous ownership state ($1) — preserving affected resources and retaining $OWNERSHIP for recovery"
  AMBIGUOUS_STATE=$((AMBIGUOUS_STATE + 1))
  AMBIGUOUS_REASONS+=("$1")
}

if [[ "$OWNERSHIP_STATE" == "known" ]]; then
  [[ -n "$SETUP_STATE" ]] || SETUP_STATE="completed"
  is_partial=0
  if [[ "$SETUP_STATE" == "partial" || "$SETUP_STATE" == "in_progress" ]]; then
    is_partial=1
  fi

  pkg_reversal_needed=0
  if [[ "$DOCKER_CE_PRESENT" != 1 ]]; then
    if [[ "$is_partial" == 0 ]]; then
      pkg_reversal_needed=1
    elif [[ "$MUTATED_PACKAGES" == 1 ]] || [[ "$PACKAGES_INTENT" == 1 && "$PACKAGES_STATE" != "clean" ]]; then
      pkg_reversal_needed=1
    fi
  fi
  if [[ "$pkg_reversal_needed" == 1 ]]; then
    if [[ "$is_partial" == 1 && "$PACKAGES_STATE" == "ambiguous" && "$FORCE_LEGACY" != "1" ]]; then
      record_ambiguous "packages:setup-ambiguous"
    else
      OWN_DOCKER_CE=1
      pkg_pairs=(
        "docker-ce:$PKG_DOCKER_CE_PRESENT"
        "docker-ce-cli:$PKG_DOCKER_CE_CLI_PRESENT"
        "containerd.io:$PKG_CONTAINERD_IO_PRESENT"
        "docker-buildx-plugin:$PKG_DOCKER_BUILDX_PRESENT"
        "docker-compose-plugin:$PKG_DOCKER_COMPOSE_PRESENT"
      )
      for pair in "${pkg_pairs[@]}"; do
        pkg_name="${pair%%:*}"
        pkg_pre="${pair#*:}"
        if [[ "$is_partial" == 1 ]]; then
          if [[ "$pkg_pre" == "0" ]]; then
            TARGET_PKGS+=("$pkg_name")
          elif [[ "$pkg_pre" != "1" ]]; then
            if [[ "$FORCE_LEGACY" == "1" ]]; then
              TARGET_PKGS+=("$pkg_name")
            else
              record_ambiguous "pkg-snapshot:$pkg_name"
            fi
          fi
        else
          [[ "${pkg_pre:-0}" != 1 ]] && TARGET_PKGS+=("$pkg_name")
        fi
      done
    fi
  fi

  if [[ "${SERVICE_DOCKER_ENABLED:-$DOCKER_CE_PRESENT}" != 1 ]] && { [[ "$is_partial" == 0 ]] || [[ "$MUTATED_SERVICE" == 1 ]]; }; then
    OWN_SERVICE=1
  fi

  if [[ "$GROUP_PRESENT" != 1 ]] && { [[ "$is_partial" == 0 ]] || [[ "$MUTATED_GROUP" == 1 ]]; }; then
    OWN_GROUP=1
  fi

  if [[ "$USER_IN_GROUP" != 1 ]] && { [[ "$is_partial" == 0 ]] || [[ "$MUTATED_USER_GROUP" == 1 ]]; }; then
    if [[ -z "$RECORDED_TARGET_USER" ]]; then
      GROUP_MEMBER_SKIP_REASON="missing TARGET_USER in ownership record"
    elif ! kit_valid_username "$RECORDED_TARGET_USER"; then
      GROUP_MEMBER_SKIP_REASON="invalid TARGET_USER '$RECORDED_TARGET_USER' in ownership record"
    else
      OWN_USER=1
      GROUP_MEMBER_USER="$RECORDED_TARGET_USER"
    fi
    if [[ -n "$GROUP_MEMBER_SKIP_REASON" ]]; then
      if [[ "$FORCE_LEGACY" == "1" ]] && kit_valid_username "$TARGET_USER"; then
        warn "Ownership record has $GROUP_MEMBER_SKIP_REASON ($OWNERSHIP) — LEGACY FORCE REVERSAL enabled via --force-legacy, targeting caller '$TARGET_USER'"
        OWN_USER=1
        GROUP_MEMBER_USER="$TARGET_USER"
        GROUP_MEMBER_SKIP_REASON=""
      else
        warn "Preserving docker group membership: $GROUP_MEMBER_SKIP_REASON ($OWNERSHIP)"
      fi
    fi
  fi

  if [[ "$is_partial" == 0 || "${MUTATED_APT_LIST:-$MUTATED_APT_REPO}" == 1 ]]; then
    [[ "${APT_LIST_PRESENT:-$APT_REPO_PRESENT}" != 1 ]] && OWN_APT_LIST=1
  fi
  if [[ "$is_partial" == 0 || "${MUTATED_APT_KEYRING:-$MUTATED_APT_REPO}" == 1 ]]; then
    [[ "${APT_KEYRING_PRESENT:-$APT_REPO_PRESENT}" != 1 ]] && OWN_APT_KEYRING=1
  fi
else
  if [[ "$FORCE_LEGACY" == "1" ]]; then
    warn "Ownership state is $OWNERSHIP_STATE ($OWNERSHIP) — LEGACY FORCE REVERSAL enabled via --force-legacy"
    OWN_DOCKER_CE=1; OWN_SERVICE=1; OWN_GROUP=1; OWN_APT_LIST=1; OWN_APT_KEYRING=1
    if kit_valid_username "$TARGET_USER"; then
      OWN_USER=1
      GROUP_MEMBER_USER="$TARGET_USER"
    else
      warn "Preserving docker group membership: invalid caller username '$TARGET_USER'"
    fi
    TARGET_PKGS=(docker-ce docker-ce-cli containerd.io docker-buildx-plugin docker-compose-plugin)
  else
    warn "No valid ownership record at $OWNERSHIP (state: $OWNERSHIP_STATE) — unknown system resources preserved; cleaning kit-namespaced artifacts only (pass --force-legacy to reverse all)"
  fi
fi

# --- validate opt-in destructive flags before consent ---------------------------
if [[ "$PURGE_DATA" == "1" ]]; then
  if [[ "$DATA_ROOT" != /* || -z "${DATA_ROOT//\//}" || "$DATA_ROOT" == *"/.." || "$DATA_ROOT" == *"/../"* ]]; then
    warn "Refusing --purge-data on unsafe DATA_ROOT: '$DATA_ROOT' (must be an absolute, non-root path)"
    exit 1
  fi
fi

# --- plan + consent ---------------------------------------------------------------
plan="teardown plan (user: $TARGET_USER, ownership: $OWNERSHIP_STATE${SETUP_STATE:+/$SETUP_STATE}):"
if [[ "$FORCE_LEGACY" == "1" && "$OWNERSHIP_STATE" != "known" ]]; then
  plan+=$'\n'"  - LEGACY FORCE REVERSAL (--force-legacy): reversing system packages, group, and service without ownership record"
fi
if [[ "$OWN_USER" == 1 ]]; then
  group_plan="remove $GROUP_MEMBER_USER from docker, delete the group (only if kit-owned)"
elif [[ -n "$GROUP_MEMBER_SKIP_REASON" ]]; then
  group_plan="preserve docker group membership ($GROUP_MEMBER_SKIP_REASON), delete the group (only if kit-owned)"
else
  group_plan="remove $TARGET_USER from docker, delete the group (only if kit-owned)"
fi
plan+=$'\n'"  - containers: compose down for cache-stack (registry + mirror)
  - docker: remove context 'kit-engine'
  - bridge: remove kit-tcp.conf drop-in + Windows 'kit-wsl' context (if present)
  - systemd: disable docker + docker.socket (only if kit-owned)
  - group: $group_plan
  - apt: purge kit-installed docker packages (only if kit-owned)
  - files: remove $APT_LIST + $APT_KEYRING (only if kit-owned and unmodified)"
if [[ "$PURGE_DATA" == "1" ]]; then
  plan+=$'\n'"  - DATA PURGE (--purge-data): DELETE $DATA_ROOT (all images/layers/volumes!)"
fi
if [[ "$RESTORE_WSLCONFIG" == "1" ]]; then
  plan+=$'\n'"  - .wslconfig (--restore-wslconfig): restore newest backup over $WSLCONFIG"
fi
kept_items=()
[[ "$PURGE_DATA" == "0" ]] && kept_items+=("docker data root")
[[ "$RESTORE_WSLCONFIG" == "0" ]] && kept_items+=(".wslconfig")
kept_items+=("wsl.conf systemd=true")
kept_joined=""
for item in "${kept_items[@]}"; do
  kept_joined="${kept_joined:+$kept_joined, }$item"
done
plan+=$'\n'"  KEPT: $kept_joined"
kit_consent "$plan"

FAILURES=0
FAILED_STEPS=()
SKIPPED_EXTERNAL=0
record_failure() {
  warn "Mandatory teardown step failed: $1"
  FAILURES=$((FAILURES + 1))
  FAILED_STEPS+=("$1")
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

kit_file_unmodified() {
  local file="$1" expected_sha="$2"
  [[ "$FORCE_LEGACY" == "1" || -z "$expected_sha" ]] && return 0
  command -v sha256sum >/dev/null 2>&1 || return 0
  local actual_sha
  actual_sha="$(sha256sum "$file" 2>/dev/null | awk '{print $1}' || true)"
  [[ -z "$actual_sha" || "$actual_sha" == "$expected_sha" ]]
}

# 1. containers (needs a reachable engine; harmless if already gone)
if command -v docker >/dev/null 2>&1 && docker info >/dev/null 2>&1; then
  kit_run docker compose -f cache-stack/docker-compose.registry.yml down 2>/dev/null || true
  kit_run docker compose -f cache-stack/docker-compose.mirror.yml down 2>/dev/null || true
else
  info "docker unreachable - skipping container cleanup (nothing should be running)"
fi

# 2. the kit's pinned client context
if command -v docker >/dev/null 2>&1; then
  if [[ $EUID -eq 0 && "$TARGET_USER" != "root" ]]; then
    if sudo -u "$TARGET_USER" docker context inspect kit-engine >/dev/null 2>&1; then
      kit_run sudo -u "$TARGET_USER" docker context rm -f kit-engine || record_failure "context:kit-engine"
    fi
  else
    if docker context inspect kit-engine >/dev/null 2>&1; then
      kit_run docker context rm -f kit-engine || record_failure "context:kit-engine"
    fi
  fi
fi

# 2b. windows-context bridge remnants, only if the bridge was applied.
BRIDGE_REMOVED=0
if [[ -f "$TCP_DROPIN" ]]; then
  BRIDGE_REMOVED=1
  kit_run sudo rm -f "$TCP_DROPIN" || record_failure "bridge:dropin"
  kit_run sudo systemctl daemon-reload || record_failure "bridge:daemon-reload"
  if command -v docker.exe >/dev/null 2>&1; then
    kit_run docker.exe context rm -f kit-wsl 2>/dev/null || true
  else
    warn "Windows-side context 'kit-wsl' may remain - run setup/windows-context.ps1 -Undo on Windows"
  fi
fi

# 3. services (only disable when kit-owned)
if [[ "$OWN_SERVICE" == 1 ]]; then
  kit_run sudo systemctl disable --now docker docker.socket || record_failure "service:docker"
else
  if [[ "$BRIDGE_REMOVED" == 1 && "$DOCKER_CE_PRESENT" == 1 ]]; then
    kit_run sudo systemctl restart docker 2>/dev/null || true
  fi
  if [[ "$OWNERSHIP_STATE" == "known" && "$DOCKER_CE_PRESENT" == 1 ]]; then
    info "Docker Engine pre-existed the kit - keeping docker service enabled"
  fi
fi

# 4. group membership + group (only what the kit created)
if [[ "$OWN_USER" == 1 ]]; then
  user_in_group_now=1
  if command -v id >/dev/null 2>&1; then
    groups_now="$(id -nG "$GROUP_MEMBER_USER" 2>/dev/null || true)"
    if [[ -n "$groups_now" && " $groups_now " != *" docker "* ]]; then
      user_in_group_now=0
    fi
  fi
  if [[ "$user_in_group_now" == 1 ]]; then
    kit_run sudo gpasswd -d "$GROUP_MEMBER_USER" docker || record_failure "group:membership"
  else
    info "User '$GROUP_MEMBER_USER' already absent from docker group"
  fi
fi

if [[ "$OWN_GROUP" == 1 ]]; then
  group_present_now=1
  if command -v getent >/dev/null 2>&1; then
    if ! getent group docker >/dev/null 2>&1; then
      group_present_now=0
    fi
  fi
  if [[ "$group_present_now" == 1 ]]; then
    kit_run sudo groupdel docker || record_failure "group:docker"
  else
    info "Group 'docker' already absent"
  fi
fi

# 5. packages (only kit-installed subset)
if [[ "$OWN_DOCKER_CE" == 1 && ${#TARGET_PKGS[@]} -gt 0 ]]; then
  pkgs_to_purge=()
  for p in "${TARGET_PKGS[@]}"; do
    pkg_st="$(kit_pkg_state "$p")"
    case "$pkg_st" in
      present)
        pkgs_to_purge+=("$p")
        ;;
      absent)
        ;;
      *)
        if [[ "$FORCE_LEGACY" == "1" ]]; then
          pkgs_to_purge+=("$p")
        else
          record_ambiguous "pkg-live:$p"
        fi
        ;;
    esac
  done
  if [[ ${#pkgs_to_purge[@]} -gt 0 ]]; then
    kit_run sudo apt-get purge -y "${pkgs_to_purge[@]}" || record_failure "apt:purge"
  elif [[ "$AMBIGUOUS_STATE" == 0 ]]; then
    info "Kit-installed Docker packages already absent - skipping purge"
  fi
elif [[ "$OWNERSHIP_STATE" == "known" && "$DOCKER_CE_PRESENT" == 1 ]]; then
  info "Docker Engine pre-existed the kit - keeping the packages"
fi

# 6. apt repo + keyring (only if kit-added and unmodified)
apt_files_removed=0
if [[ "$OWN_APT_LIST" == 1 ]]; then
  if [[ -f "$APT_LIST" ]] || kit_is_dry_run; then
    if [[ -f "$APT_LIST" ]] && ! kit_file_unmodified "$APT_LIST" "$APT_LIST_SHA256"; then
      warn "APT list was externally modified ($APT_LIST) — preserving file"
      SKIPPED_EXTERNAL=$((SKIPPED_EXTERNAL + 1))
    else
      if kit_run sudo rm -f "$APT_LIST"; then
        apt_files_removed=1
      else
        record_failure "apt:list"
      fi
    fi
  fi
fi
if [[ "$OWN_APT_KEYRING" == 1 ]]; then
  if [[ -f "$APT_KEYRING" ]] || kit_is_dry_run; then
    if [[ -f "$APT_KEYRING" ]] && ! kit_file_unmodified "$APT_KEYRING" "$APT_KEYRING_SHA256"; then
      warn "APT keyring was externally modified ($APT_KEYRING) — preserving file"
      SKIPPED_EXTERNAL=$((SKIPPED_EXTERNAL + 1))
    else
      if kit_run sudo rm -f "$APT_KEYRING"; then
        apt_files_removed=1
      else
        record_failure "apt:keyring"
      fi
    fi
  fi
fi
if [[ "$apt_files_removed" == 1 ]]; then
  kit_run sudo apt-get update 2>/dev/null || true
fi
if [[ -n "$LEGACY_REMOVED" ]]; then
  info "Setup removed pre-existing legacy packages: $LEGACY_REMOVED"
  info "Restore them manually if needed: sudo apt-get install $LEGACY_REMOVED"
fi

# 7. optional: .wslconfig restore
if [[ "$RESTORE_WSLCONFIG" == "1" ]]; then
  # ls over find on purpose: backup names are kit-generated (timestamp suffix)
  # and the glob keeps this readable. shellcheck: SC2012 accepted.
  # shellcheck disable=SC2012
  newest="$(ls -1 "$WSLCONFIG".bak.* 2>/dev/null | sort | tail -1 || true)"
  if [[ -n "$newest" ]]; then
    if kit_run cp "$newest" "$WSLCONFIG"; then
      if ! kit_is_dry_run; then
        info "Restored $WSLCONFIG from $(basename "$newest")"
        warn "Run 'wsl --shutdown' from Windows PowerShell so the restored .wslconfig takes effect."
      fi
    else
      record_failure "wslconfig:restore"
    fi
  else
    warn "$WSLCONFIG: no backup found - leaving the file as is"
  fi
else
  info "Keeping $WSLCONFIG - pass --restore-wslconfig to restore the pre-kit backup"
fi

# 8. optional: docker data root
if [[ -d "$DATA_ROOT" ]]; then
  size="$( (du -sh "$DATA_ROOT" 2>/dev/null || true) | awk '{print $1}' )"
  if [[ "$PURGE_DATA" == "1" ]]; then
    kit_run sudo rm -rf -- "$DATA_ROOT" || record_failure "data:purge"
  else
    info "Keeping $DATA_ROOT (${size:-size unknown}) - pass --purge-data to remove it too"
  fi
else
  info "No docker data root at $DATA_ROOT - nothing to clean there"
fi

# 9. reports (left-in-place artifacts)
if grep -qs 'systemd=true' /etc/wsl.conf 2>/dev/null; then
  info "Note: /etc/wsl.conf still has systemd=true - left in place (harmless)"
fi
shopt -s nullglob
masked_units=()
for u in /etc/systemd/system/docker-desktop*; do
  if [[ -L "$u" && "$(readlink "$u" 2>/dev/null || true)" == "/dev/null" ]]; then
    masked_units+=("$u")
  fi
done
shopt -u nullglob
if [[ ${#masked_units[@]} -gt 0 ]]; then
  info "Note: protect-distro.sh masked unit(s) remain: ${masked_units[*]} (remove symlinks manually if restoring Docker Desktop integration)"
fi
for f in /usr/local/bin/nerdctl /usr/local/bin/buildctl /usr/local/bin/buildkitd; do
  if [[ -e "$f" ]]; then
    warn "nerdctl-variant artifact still present: $f (remove manually - teardown reverses only the Docker Engine path)"
  fi
done

if kit_is_dry_run; then
  kit_dry_run_footer
  exit 0
fi

# 10. ownership manifest update / cleanup & explicit outcome reporting
if [[ "$FAILURES" -gt 0 ]]; then
  if [[ "$OWNERSHIP_STATE" == "known" && -f "$OWNERSHIP" ]]; then
    filtered="$(grep -vE '^TEARDOWN_(STATE|FAILED_STEPS)=' "$OWNERSHIP" || true)"
    updated="${filtered}"$'\n'"TEARDOWN_STATE=partial"$'\n'"TEARDOWN_FAILED_STEPS=${FAILED_STEPS[*]}"
    sudo tee "${OWNERSHIP}.tmp" > /dev/null <<< "$updated" || true
    sudo mv -f "${OWNERSHIP}.tmp" "$OWNERSHIP" || true
  fi
  warn "Teardown incomplete: $FAILURES mandatory step(s) failed (${FAILED_STEPS[*]}). Ownership record kept at $OWNERSHIP for recovery."
  exit 1
fi

if [[ "$SKIPPED_EXTERNAL" -gt 0 || "$AMBIGUOUS_STATE" -gt 0 ]]; then
  if [[ "$SKIPPED_EXTERNAL" -gt 0 ]]; then
    warn "Teardown preserved $SKIPPED_EXTERNAL externally modified resource(s); ownership record retained at $OWNERSHIP."
  fi
  if [[ "$AMBIGUOUS_STATE" -gt 0 ]]; then
    warn "Teardown encountered $AMBIGUOUS_STATE ambiguous resource state(s) (${AMBIGUOUS_REASONS[*]}); ownership record retained at $OWNERSHIP for recovery."
  fi
  exit 0
fi

if [[ "$OWNERSHIP_STATE" == "known" && ( "$OWN_DOCKER_CE" == 1 || "$SETUP_STATE" == "partial" || "$SETUP_STATE" == "in_progress" ) ]]; then
  kit_run sudo rm -f "$OWNERSHIP"
  kit_run sudo rmdir "$STATE_DIR" 2>/dev/null || true
fi

if [[ "$OWNERSHIP_STATE" != "known" && "$FORCE_LEGACY" == "0" ]]; then
  info "Kit-namespaced teardown finished; unknown system resources were preserved (--force-legacy to reverse all)."
  exit 0
fi

info "Teardown complete. The distro itself (and your sources in ~/work) is untouched."
info "Nuclear option (deletes the whole distro) is NOT automated: wsl --unregister <distro> - only if you truly mean it."
