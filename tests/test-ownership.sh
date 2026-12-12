#!/usr/bin/env bash
# Ownership contract — setup-engine.sh snapshots the pre-install state into
# $KIT_STATE_DIR/ownership.env; teardown.sh reverses ONLY what the kit created.
#
# Scenarios are forced at the PATH level (dpkg-query / getent / id stubs):
#   fresh    - no docker-ce, no docker group, user not in it
#   existing - docker-ce installed, group present, user already a member
#
# The state dir is suite-stable so manifest persistence across re-runs and
# the engine->teardown handoff are tested for real (tee passes through).

set -u
HERE="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
source "$HERE/lib.sh"

ENGINE="$HERE/../setup/setup-engine.sh"
TEARDOWN="$HERE/../setup/teardown.sh"
WSL2_REL='5.15.167.4-microsoft-standard-WSL2'
REAL_TEE="$(command -v tee 2>/dev/null || echo tee)"
REAL_RM="$(command -v rm 2>/dev/null || echo rm)"
REAL_INSTALL="$(command -v install 2>/dev/null || echo install)"
VALID_GPG_FPR="fpr:::::::::9DC858229FC7DD38854AE2D88D81803C0EBFCD88:"

SUITE_STATE=$("$REAL_MKTEMP" -d)
SUITE_HOME=$("$REAL_MKTEMP" -d)
export KIT_STATE_DIR="$SUITE_STATE"
OWNERSHIP="$SUITE_STATE/ownership.env"

sudo_stub() {
  cat > "$SB_BIN/sudo" <<'EOF'
#!/usr/bin/env bash
printf '%s\n' "sudo $*" >> "$STUB_LOG"
exec "$@"
EOF
  "$REAL_CHMOD" +x "$SB_BIN/sudo"
}

# own_engine_run <fresh|existing> [args...]
own_engine_run() {
  local scenario="$1"; shift || true
  sandbox_new
  sandbox_path
  stub_cmd uname "$WSL2_REL"
  sudo_stub
  stub_cmd apt-get '' "${OWN_APT_RC-0}"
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
  cat > "$SB_BIN/install" <<EOF
#!/usr/bin/env bash
printf '%s\n' "install \$*" >> "\$STUB_LOG"
exec "$REAL_INSTALL" "\$@"
EOF
  "$REAL_CHMOD" +x "$SB_BIN/install"
  stub_cmd chmod ''
  stub_cmd dpkg 'amd64'
  stub_cmd systemctl 'running'
  stub_cmd groupadd ''
  stub_cmd usermod ''
  # tee passes through so the manifest is REALLY written (into the sandboxed
  # state dir); everything else stays canned.
  cat > "$SB_BIN/tee" <<EOF
#!/usr/bin/env bash
printf '%s\n' "tee \$*" >> "\$STUB_LOG"
exec "$REAL_TEE" "\$@"
EOF
  "$REAL_CHMOD" +x "$SB_BIN/tee"
  if [[ "$scenario" == existing ]]; then
    stub_cmd dpkg-query 'install ok installed' 0
    stub_cmd getent '' 0
    stub_cmd id 'kitrunner docker'
  else
    stub_cmd dpkg-query '' 1
    stub_cmd getent '' 1
    stub_cmd id 'kitrunner'
  fi
  local osrel aptdir
  osrel=$("$REAL_MKTEMP"); printf 'ID=ubuntu\nVERSION_CODENAME=jammy\n' > "$osrel"
  aptdir=$("$REAL_MKTEMP" -d)
  ENGINE_OUT="$( ( export KIT_OS_RELEASE_FILE="$osrel"
                   export KIT_APT_LIST="$aptdir/docker.list"
                   export KIT_APT_KEYRING="$aptdir/docker.asc"
                   export KIT_WSL_CONF="$aptdir/wsl.conf"
                   export SUDO_USER="${OWN_SUDO_USER-kitrunner}"
                   bash "$ENGINE" "$@" </dev/null ) 2>&1 3>&1 )"
  ENGINE_RC=$?
}

# own_teardown_run [args...] — consumes whatever manifest is in SUITE_STATE
own_teardown_run() {
  sandbox_new
  sandbox_path
  stub_cmd uname "$WSL2_REL"
  sudo_stub
  local c
  for c in systemctl apt-get docker gpasswd groupdel cp rmdir du; do stub_cmd "$c" ''; done
  stub_cmd dpkg-query 'install ok installed' 0
  stub_cmd getent 'docker:x:999:kitrunner' 0
  if [[ -n "${OWN_TD_DOCKER_MEMBERS+x}" ]]; then
    cat > "$SB_BIN/id" <<EOF
#!/usr/bin/env bash
printf '%s\n' "id \$*" >> "\$STUB_LOG"
case "\${1:-}" in
  -un)
    printf '%s\n' "${OWN_TD_SUDO_USER:-kitrunner}"
    ;;
  -nG)
    u="\${2:-${OWN_TD_SUDO_USER:-kitrunner}}"
    if [[ " ${OWN_TD_DOCKER_MEMBERS} " == *" \$u "* ]]; then
      printf '%s\n' "\$u docker"
    else
      printf '%s\n' "\$u"
    fi
    ;;
  *)
    printf '%s\n' "${OWN_TD_SUDO_USER:-kitrunner} docker"
    ;;
esac
EOF
    "$REAL_CHMOD" +x "$SB_BIN/id"
  else
    stub_cmd id 'kitrunner docker' 0
  fi
  # rm passes through so the ownership record is REALLY removed; every rm
  # target is sandboxed via the KIT_* seams below.
  cat > "$SB_BIN/rm" <<EOF
#!/usr/bin/env bash
printf '%s\n' "rm \$*" >> "\$STUB_LOG"
exec "$REAL_RM" "\$@"
EOF
  "$REAL_CHMOD" +x "$SB_BIN/rm"
  TD_OUT="$( ( export HOME="$SUITE_HOME"
              export KIT_WSLCONFIG="$SUITE_HOME/.wslconfig"
              export KIT_DOCKER_DATA_ROOT="$SUITE_HOME/docker-data"
              export KIT_TCP_DROPIN="$SUITE_HOME/kit-tcp.conf"
              export KIT_APT_LIST="${OWN_APT_LIST:-$SUITE_HOME/docker.list}"
              export KIT_APT_KEYRING="${OWN_APT_KEYRING:-$SUITE_HOME/docker.asc}"
              if [[ -n "${OWN_TD_SUDO_USER:-}" ]]; then
                export SUDO_USER="$OWN_TD_SUDO_USER"
                export USER="$OWN_TD_SUDO_USER"
              fi
              bash "$TEARDOWN" "$@" </dev/null ) 2>&1 3>&1 )"
  TD_RC=$?
}

manifest_has() { [[ -f "$OWNERSHIP" ]] && grep -q "^$1$" "$OWNERSHIP"; }

# --- dry-run writes no ownership record -----------------------------------------

own_engine_run fresh --dry-run
t "engine dry-run exits 0" assert_eq "0" "$ENGINE_RC"
t "engine dry-run writes no manifest" bash -c '[[ ! -f "$1" ]]' _ "$OWNERSHIP"

# --- fresh host: snapshot records absence, install proceeds ----------------------

own_engine_run fresh --yes
t "fresh install exits 0" assert_eq "0" "$ENGINE_RC"
t "fresh install installs docker-ce" \
  assert_contains "$(sandbox_calls)" "apt-get install -y docker-ce"
t "manifest records docker-ce absent before install" manifest_has "DOCKER_CE_PRESENT=0"
t "manifest records docker group absent" manifest_has "GROUP_PRESENT=0"
t "manifest records user not in docker group" manifest_has "USER_IN_GROUP=0"
t "manifest records TARGET_USER atomically" manifest_has "TARGET_USER=kitrunner"
t "no ownership.env.tmp leftover after install" bash -c '[[ ! -e "$1" ]]' _ "${OWNERSHIP}.tmp"

# --- teardown consumes the fresh manifest: full reversal, then record cleanup ----

own_teardown_run --yes
t "teardown with fresh manifest exits 0" assert_eq "0" "$TD_RC"
t "kit-created group is deleted" assert_contains "$(sandbox_calls)" "groupdel docker"
t "kit-added membership is removed" assert_contains "$(sandbox_calls)" "gpasswd -d"
t "kit-installed packages are purged" \
  assert_contains "$(sandbox_calls)" "apt-get purge -y docker-ce"
t "teardown removes the ownership record" bash -c '[[ ! -f "$1" ]]' _ "$OWNERSHIP"

# --- existing host: reuse, no package mutations, ownership preserved -------------

own_engine_run existing --yes
t "existing-engine run exits 0" assert_eq "0" "$ENGINE_RC"
t "existing engine is reused (no docker-ce install)" \
  bash -c '! grep -q "apt-get install -y docker-ce" "$1"' _ "$STUB_LOG"
t "existing-engine run announces reuse" assert_contains "$ENGINE_OUT" "reusing it"
t "manifest records docker-ce pre-existing" manifest_has "DOCKER_CE_PRESENT=1"
t "manifest records group pre-existing" manifest_has "GROUP_PRESENT=1"
t "manifest records user already in group" manifest_has "USER_IN_GROUP=1"

own_teardown_run --yes
t "teardown keeps the pre-existing group" \
  bash -c '! grep -q "groupdel" "$1"' _ "$STUB_LOG"
t "teardown keeps the pre-existing membership" \
  bash -c '! grep -q "gpasswd" "$1"' _ "$STUB_LOG"
t "teardown keeps the pre-existing packages" \
  bash -c '! grep -q "apt-get purge" "$1"' _ "$STUB_LOG"
no_disable_docker() { ! grep -q "systemctl disable" "$STUB_LOG"; }
t "teardown keeps pre-existing docker service enabled" no_disable_docker

# --- re-run never overwrites the original snapshot --------------------------------

own_engine_run fresh --yes
t "re-run keeps the original manifest" manifest_has "DOCKER_CE_PRESENT=1"
t "re-run says it keeps the record" assert_contains "$ENGINE_OUT" "keeping"

# --- no manifest (unknown ownership): safe preservation default vs --force-legacy

"$REAL_RM" -f "$OWNERSHIP"
own_teardown_run --yes
t "manifest-less teardown warns about unknown ownership" assert_contains "$TD_OUT" "unknown"
no_legacy_purge() { [[ "$(sandbox_calls)" != *"groupdel"* && "$(sandbox_calls)" != *"apt-get purge"* ]]; }
t "manifest-less teardown preserves unknown system resources by default" no_legacy_purge

own_teardown_run --yes --force-legacy
t "manifest-less teardown with --force-legacy reverses fully" \
  assert_contains "$(sandbox_calls)" "groupdel docker"

# --- removed legacy packages are reported with a restore path ---------------------

cat > "$OWNERSHIP" <<'EOF'
KIT_OWNERSHIP_VERSION=1
DOCKER_CE_PRESENT=0
GROUP_PRESENT=0
USER_IN_GROUP=0
APT_REPO_PRESENT=0
LEGACY_PRESENT=docker.io containerd
WSLCONF_SYSTEMD=0
EOF
own_teardown_run --yes
t "teardown reports removed legacy packages" assert_contains "$TD_OUT" "docker.io"
t "teardown shows the restore command" assert_contains "$TD_OUT" "apt-get install docker.io"

# --- zero-mutation apt-get update failure must not leave a stale ownership record -

"$REAL_RM" -f "$OWNERSHIP"
OWN_APT_RC=1
own_engine_run fresh --yes
unset OWN_APT_RC
t "apt-get failure aborts setup-engine" bash -c '[[ "$1" -ne 0 ]]' _ "$ENGINE_RC"
t "failed setup before mutations leaves no stale ownership.env" bash -c '[[ ! -e "$1" ]]' _ "$OWNERSHIP"

# --- partial install (APT repo written, then docker-ce install fails) -------------

"$REAL_RM" -f "$OWNERSHIP"
sandbox_new
sandbox_path
stub_cmd uname "$WSL2_REL"
sudo_stub
cat > "$SB_BIN/apt-get" <<'EOF'
#!/usr/bin/env bash
printf '%s\n' "apt-get $*" >> "$STUB_LOG"
for a in "$@"; do
  if [[ "$a" == "docker-ce" ]]; then exit 1; fi
done
exit 0
EOF
"$REAL_CHMOD" +x "$SB_BIN/apt-get"
cat > "$SB_BIN/curl" <<'EOF'
#!/usr/bin/env bash
printf '%s\n' "curl $*" >> "$STUB_LOG"
out=""; prev=""
for a in "$@"; do
  if [[ "$prev" == "-o" ]]; then out="$a"; break; fi
  prev="$a"
done
if [[ -n "$out" ]]; then printf 'KEYDATA\n' > "$out"; fi
EOF
"$REAL_CHMOD" +x "$SB_BIN/curl"
stub_cmd gpg "$VALID_GPG_FPR"
cat > "$SB_BIN/install" <<EOF
#!/usr/bin/env bash
printf '%s\n' "install \$*" >> "\$STUB_LOG"
exec "$REAL_INSTALL" "\$@"
EOF
"$REAL_CHMOD" +x "$SB_BIN/install"
stub_cmd chmod ''
stub_cmd dpkg 'amd64'
stub_cmd systemctl 'running'
stub_cmd groupadd ''
stub_cmd usermod ''
cat > "$SB_BIN/tee" <<EOF
#!/usr/bin/env bash
printf '%s\n' "tee \$*" >> "\$STUB_LOG"
exec "$REAL_TEE" "\$@"
EOF
"$REAL_CHMOD" +x "$SB_BIN/tee"
stub_cmd dpkg-query '' 1
stub_cmd getent '' 1
stub_cmd id 'kitrunner'
partial_osrel=$("$REAL_MKTEMP"); printf 'ID=ubuntu\nVERSION_CODENAME=jammy\n' > "$partial_osrel"
partial_apt=$("$REAL_MKTEMP" -d)
ENGINE_OUT="$( ( export KIT_OS_RELEASE_FILE="$partial_osrel"
                 export KIT_APT_LIST="$partial_apt/docker.list"
                 export KIT_APT_KEYRING="$partial_apt/docker.asc"
                 export KIT_WSL_CONF="$partial_apt/wsl.conf"
                 export SUDO_USER=kitrunner
                 bash "$ENGINE" --yes </dev/null ) 2>&1 3>&1 )"
ENGINE_RC=$?
t "partial install exits non-zero when docker-ce fails" bash -c '[[ "$1" -ne 0 ]]' _ "$ENGINE_RC"
t "partial install records SETUP_STATE=partial" manifest_has "SETUP_STATE=partial"
t "partial install records MUTATED_APT_REPO=1" manifest_has "MUTATED_APT_REPO=1"
t "partial install records MUTATED_PACKAGES=0" manifest_has "MUTATED_PACKAGES=0"

OWN_APT_LIST="$partial_apt/docker.list" OWN_APT_KEYRING="$partial_apt/docker.asc" own_teardown_run --yes
t "teardown after partial install exits 0" assert_eq "0" "$TD_RC"
t "teardown after partial install removes APT files" bash -c '[[ ! -e "$1" && ! -e "$2" ]]' _ "$partial_apt/docker.list" "$partial_apt/docker.asc"
no_purge_partial() { [[ "$(sandbox_calls)" != *"apt-get purge"* && "$(sandbox_calls)" != *"groupdel"* ]]; }
t "teardown after partial install does not purge or delete group" no_purge_partial
t "teardown after partial install removes ownership record" bash -c '[[ ! -f "$1" ]]' _ "$OWNERSHIP"
"$REAL_RM" -rf "$partial_apt" "$partial_osrel"

# --- externally modified APT list is preserved and ownership record kept ----------

"$REAL_RM" -f "$OWNERSHIP"
ext_apt=$("$REAL_MKTEMP" -d)
printf 'deb [arch=amd64] https://example.com/custom jammy stable\n' > "$ext_apt/docker.list"
printf 'KEY\n' > "$ext_apt/docker.asc"
cat > "$OWNERSHIP" <<'EOF'
KIT_OWNERSHIP_VERSION=2
SETUP_STATE=completed
DOCKER_CE_PRESENT=0
GROUP_PRESENT=0
USER_IN_GROUP=0
APT_REPO_PRESENT=0
APT_LIST_PRESENT=0
APT_KEYRING_PRESENT=0
MUTATED_APT_REPO=1
MUTATED_PACKAGES=1
MUTATED_SERVICE=1
MUTATED_GROUP=1
MUTATED_USER_GROUP=1
APT_LIST_SHA256=0000000000000000000000000000000000000000000000000000000000000000
EOF
OWN_APT_LIST="$ext_apt/docker.list" OWN_APT_KEYRING="$ext_apt/docker.asc" own_teardown_run --yes
t "externally changed APT list warns" assert_contains "$TD_OUT" "externally"
t "externally changed APT list is preserved" bash -c '[[ -f "$1" ]]' _ "$ext_apt/docker.list"
t "ownership record retained when external resource preserved" bash -c '[[ -f "$1" ]]' _ "$OWNERSHIP"
"$REAL_RM" -rf "$ext_apt" "$OWNERSHIP"

# --- pre-existing subset (group pre-existing, docker-ce kit-installed) ------------

cat > "$OWNERSHIP" <<'EOF'
KIT_OWNERSHIP_VERSION=2
SETUP_STATE=completed
DOCKER_CE_PRESENT=0
GROUP_PRESENT=1
USER_IN_GROUP=0
APT_REPO_PRESENT=0
MUTATED_APT_REPO=1
MUTATED_PACKAGES=1
MUTATED_SERVICE=1
MUTATED_GROUP=0
MUTATED_USER_GROUP=1
TARGET_USER=kitrunner
EOF
own_teardown_run --yes
t "subset ownership purges kit-installed docker-ce" assert_contains "$(sandbox_calls)" "apt-get purge -y docker-ce"
no_groupdel_subset() { [[ "$(sandbox_calls)" != *"groupdel"* ]]; }
t "subset ownership preserves pre-existing docker group" no_groupdel_subset
t "subset ownership removes kit-added user membership" assert_contains "$(sandbox_calls)" "gpasswd -d"

# --- Issue #58: partial APT package failure tracking & ambiguity recovery -------

# Case 1: APT fails partway through after mutating some packages while a pre-existing package exists
"$REAL_RM" -f "$OWNERSHIP"
p58_apt="$("$REAL_MKTEMP" -d)"
p58_osrel="$("$REAL_MKTEMP")"
p58_pkgdb="$("$REAL_MKTEMP")"
p58_intent="$("$REAL_MKTEMP" -d)/intent-seen"
printf 'ID=ubuntu\nVERSION_CODENAME=jammy\n' > "$p58_osrel"
printf 'containerd.io=install ok installed\n' > "$p58_pkgdb"

sandbox_new
sandbox_path
stub_cmd uname "$WSL2_REL"
sudo_stub
cat > "$SB_BIN/apt-get" <<EOF
#!/usr/bin/env bash
printf '%s\n' "apt-get \$*" >> "\$STUB_LOG"
for a in "\$@"; do
  if [[ "\$a" == "docker-ce" ]]; then
    if [[ -f "$OWNERSHIP" ]] && grep -q '^PACKAGES_INTENT=1$' "$OWNERSHIP" && grep -q '^MUTATED_PACKAGES=1$' "$OWNERSHIP"; then
      printf 'yes\n' > "$p58_intent"
    fi
    printf 'docker-ce-cli=install ok installed\n' >> "$p58_pkgdb"
    printf 'docker-ce=install ok half-installed\n' >> "$p58_pkgdb"
    exit 1
  fi
done
exit 0
EOF
"$REAL_CHMOD" +x "$SB_BIN/apt-get"
cat > "$SB_BIN/curl" <<'EOF'
#!/usr/bin/env bash
printf '%s\n' "curl $*" >> "$STUB_LOG"
out=""; prev=""
for a in "$@"; do
  if [[ "$prev" == "-o" ]]; then out="$a"; break; fi
  prev="$a"
done
if [[ -n "$out" ]]; then printf 'KEYDATA\n' > "$out"; fi
EOF
"$REAL_CHMOD" +x "$SB_BIN/curl"
stub_cmd gpg "$VALID_GPG_FPR"
cat > "$SB_BIN/install" <<EOF
#!/usr/bin/env bash
printf '%s\n' "install \$*" >> "\$STUB_LOG"
exec "$REAL_INSTALL" "\$@"
EOF
"$REAL_CHMOD" +x "$SB_BIN/install"
stub_cmd chmod ''
stub_cmd dpkg 'amd64'
stub_cmd systemctl 'running'
stub_cmd groupadd ''
stub_cmd usermod ''
cat > "$SB_BIN/tee" <<EOF
#!/usr/bin/env bash
printf '%s\n' "tee \$*" >> "\$STUB_LOG"
exec "$REAL_TEE" "\$@"
EOF
"$REAL_CHMOD" +x "$SB_BIN/tee"
cat > "$SB_BIN/dpkg-query" <<EOF
#!/usr/bin/env bash
printf '%s\n' "dpkg-query \$*" >> "\$STUB_LOG"
pkg="\${*: -1}"
line="\$(grep -E "^\${pkg}=" "$p58_pkgdb" | tail -1 || true)"
if [[ -n "\$line" ]]; then
  printf '%s\n' "\${line#*=}"
  exit 0
fi
printf 'dpkg-query: no packages found matching %s\n' "\$pkg" >&2
exit 1
EOF
"$REAL_CHMOD" +x "$SB_BIN/dpkg-query"
stub_cmd getent '' 1
stub_cmd id 'kitrunner'

ENGINE_OUT="$( ( export KIT_OS_RELEASE_FILE="$p58_osrel"
                 export KIT_APT_LIST="$p58_apt/docker.list"
                 export KIT_APT_KEYRING="$p58_apt/docker.asc"
                 export KIT_WSL_CONF="$p58_apt/wsl.conf"
                 export SUDO_USER=kitrunner
                 bash "$ENGINE" --yes </dev/null ) 2>&1 3>&1 )"
ENGINE_RC=$?

t "issue #58: partial apt failure exits non-zero" bash -c '[[ "$1" -ne 0 ]]' _ "$ENGINE_RC"
t "issue #58: records package intent before APT mutates packages" bash -c '[[ -f "$1" ]]' _ "$p58_intent"
t "issue #58: partial apt failure records SETUP_STATE=partial" manifest_has "SETUP_STATE=partial"
t "issue #58: partial apt failure records PACKAGES_INTENT=1" manifest_has "PACKAGES_INTENT=1"
t "issue #58: partial apt failure records MUTATED_PACKAGES=1" manifest_has "MUTATED_PACKAGES=1"
t "issue #58: partial apt failure records PACKAGES_STATE=partial" manifest_has "PACKAGES_STATE=partial"
t "issue #58: snapshot preserves pre-existing containerd.io" manifest_has "PKG_CONTAINERD_IO_PRESENT=1"
t "issue #58: snapshot records docker-ce absent" manifest_has "PKG_DOCKER_CE_PRESENT=0"
t "issue #58: snapshot records docker-ce-cli absent" manifest_has "PKG_DOCKER_CE_CLI_PRESENT=0"

sandbox_new
sandbox_path
stub_cmd uname "$WSL2_REL"
sudo_stub
for c in systemctl apt-get docker gpasswd groupdel cp rmdir du; do stub_cmd "$c" ''; done
cat > "$SB_BIN/dpkg-query" <<EOF
#!/usr/bin/env bash
printf '%s\n' "dpkg-query \$*" >> "\$STUB_LOG"
pkg="\${*: -1}"
line="\$(grep -E "^\${pkg}=" "$p58_pkgdb" | tail -1 || true)"
if [[ -n "\$line" ]]; then
  printf '%s\n' "\${line#*=}"
  exit 0
fi
printf 'dpkg-query: no packages found matching %s\n' "\$pkg" >&2
exit 1
EOF
"$REAL_CHMOD" +x "$SB_BIN/dpkg-query"
stub_cmd getent '' 1
stub_cmd id 'kitrunner'
cat > "$SB_BIN/rm" <<EOF
#!/usr/bin/env bash
printf '%s\n' "rm \$*" >> "\$STUB_LOG"
exec "$REAL_RM" "\$@"
EOF
"$REAL_CHMOD" +x "$SB_BIN/rm"
TD_OUT="$( ( export HOME="$SUITE_HOME"
            export KIT_WSLCONFIG="$SUITE_HOME/.wslconfig"
            export KIT_DOCKER_DATA_ROOT="$SUITE_HOME/docker-data"
            export KIT_TCP_DROPIN="$SUITE_HOME/kit-tcp.conf"
            export KIT_APT_LIST="$p58_apt/docker.list"
            export KIT_APT_KEYRING="$p58_apt/docker.asc"
            bash "$TEARDOWN" --yes </dev/null ) 2>&1 3>&1 )"
TD_RC=$?

t "issue #58: teardown after partial pkg mutation exits 0" assert_eq "0" "$TD_RC"
t "issue #58: teardown purges half-installed docker-ce and installed docker-ce-cli" \
  assert_contains "$(sandbox_calls)" "apt-get purge -y docker-ce docker-ce-cli"
p58_no_preexisting_purge() {
  local purge_lines
  purge_lines="$(grep 'apt-get purge' <<<"$(sandbox_calls)" || true)"
  [[ "$purge_lines" != *"containerd.io"* && "$purge_lines" != *"docker-buildx-plugin"* && "$purge_lines" != *"docker-compose-plugin"* ]]
}
t "issue #58: teardown preserves pre-existing containerd.io and absent plugins" p58_no_preexisting_purge
t "issue #58: teardown removes APT files after partial pkg failure" \
  bash -c '[[ ! -e "$1" && ! -e "$2" ]]' _ "$p58_apt/docker.list" "$p58_apt/docker.asc"
t "issue #58: teardown removes ownership record after clean partial recovery" \
  bash -c '[[ ! -f "$1" ]]' _ "$OWNERSHIP"
"$REAL_RM" -rf "$p58_apt" "$p58_osrel" "$p58_pkgdb" "$(dirname "$p58_intent")"

# Case 2: interrupted in_progress manifest (crash before on_exit reconciled)
cat > "$OWNERSHIP" <<'EOF'
KIT_OWNERSHIP_VERSION=2
SETUP_STATE=in_progress
DOCKER_CE_PRESENT=0
PKG_DOCKER_CE_PRESENT=0
PKG_DOCKER_CE_CLI_PRESENT=0
PKG_CONTAINERD_IO_PRESENT=1
PKG_DOCKER_BUILDX_PRESENT=0
PKG_DOCKER_COMPOSE_PRESENT=0
SERVICE_DOCKER_ENABLED=1
GROUP_PRESENT=1
USER_IN_GROUP=1
APT_REPO_PRESENT=1
APT_LIST_PRESENT=1
APT_KEYRING_PRESENT=1
MUTATED_APT_REPO=0
MUTATED_PACKAGES=1
PACKAGES_INTENT=1
PACKAGES_STATE=in_progress
MUTATED_SERVICE=0
MUTATED_GROUP=0
MUTATED_USER_GROUP=0
TARGET_USER=kitrunner
EOF
p58_pkgdb2="$("$REAL_MKTEMP")"
printf 'containerd.io=install ok installed\ndocker-ce-cli=install ok unpacked\n' > "$p58_pkgdb2"
sandbox_new
sandbox_path
stub_cmd uname "$WSL2_REL"
sudo_stub
for c in systemctl apt-get docker gpasswd groupdel cp rmdir du; do stub_cmd "$c" ''; done
cat > "$SB_BIN/dpkg-query" <<EOF
#!/usr/bin/env bash
printf '%s\n' "dpkg-query \$*" >> "\$STUB_LOG"
pkg="\${*: -1}"
line="\$(grep -E "^\${pkg}=" "$p58_pkgdb2" | tail -1 || true)"
if [[ -n "\$line" ]]; then
  printf '%s\n' "\${line#*=}"
  exit 0
fi
printf 'dpkg-query: no packages found matching %s\n' "\$pkg" >&2
exit 1
EOF
"$REAL_CHMOD" +x "$SB_BIN/dpkg-query"
stub_cmd getent '' 1
stub_cmd id 'kitrunner'
cat > "$SB_BIN/rm" <<EOF
#!/usr/bin/env bash
printf '%s\n' "rm \$*" >> "\$STUB_LOG"
exec "$REAL_RM" "\$@"
EOF
"$REAL_CHMOD" +x "$SB_BIN/rm"
TD_OUT="$( ( export HOME="$SUITE_HOME"
            export KIT_WSLCONFIG="$SUITE_HOME/.wslconfig"
            export KIT_DOCKER_DATA_ROOT="$SUITE_HOME/docker-data"
            export KIT_TCP_DROPIN="$SUITE_HOME/kit-tcp.conf"
            export KIT_APT_LIST="$SUITE_HOME/docker.list"
            export KIT_APT_KEYRING="$SUITE_HOME/docker.asc"
            bash "$TEARDOWN" --yes </dev/null ) 2>&1 3>&1 )"
TD_RC=$?
t "issue #58: in_progress recovery exits 0" assert_eq "0" "$TD_RC"
t "issue #58: in_progress recovery purges unpacked docker-ce-cli" \
  assert_contains "$(sandbox_calls)" "apt-get purge -y docker-ce-cli"
p58_no_containerd_purge() {
  local purge_lines
  purge_lines="$(grep 'apt-get purge' <<<"$(sandbox_calls)" || true)"
  [[ "$purge_lines" != *"containerd.io"* ]]
}
t "issue #58: in_progress recovery preserves pre-existing containerd.io" p58_no_containerd_purge
t "issue #58: in_progress recovery removes ownership record" bash -c '[[ ! -f "$1" ]]' _ "$OWNERSHIP"
"$REAL_RM" -f "$p58_pkgdb2"

# Case 3: ambiguous post-failure state (dpkg-query errors rc=2) preserves packages and retains record
"$REAL_RM" -f "$OWNERSHIP"
p58_apt3="$("$REAL_MKTEMP" -d)"
p58_osrel3="$("$REAL_MKTEMP")"
p58_break="$("$REAL_MKTEMP" -d)/break-dpkg"
printf 'ID=ubuntu\nVERSION_CODENAME=jammy\n' > "$p58_osrel3"

sandbox_new
sandbox_path
stub_cmd uname "$WSL2_REL"
sudo_stub
cat > "$SB_BIN/apt-get" <<EOF
#!/usr/bin/env bash
printf '%s\n' "apt-get \$*" >> "\$STUB_LOG"
for a in "\$@"; do
  if [[ "\$a" == "docker-ce" ]]; then
    printf 'broken\n' > "$p58_break"
    exit 1
  fi
done
exit 0
EOF
"$REAL_CHMOD" +x "$SB_BIN/apt-get"
cat > "$SB_BIN/curl" <<'EOF'
#!/usr/bin/env bash
printf '%s\n' "curl $*" >> "$STUB_LOG"
out=""; prev=""
for a in "$@"; do
  if [[ "$prev" == "-o" ]]; then out="$a"; break; fi
  prev="$a"
done
if [[ -n "$out" ]]; then printf 'KEYDATA\n' > "$out"; fi
EOF
"$REAL_CHMOD" +x "$SB_BIN/curl"
stub_cmd gpg "$VALID_GPG_FPR"
cat > "$SB_BIN/install" <<EOF
#!/usr/bin/env bash
printf '%s\n' "install \$*" >> "\$STUB_LOG"
exec "$REAL_INSTALL" "\$@"
EOF
"$REAL_CHMOD" +x "$SB_BIN/install"
stub_cmd chmod ''
stub_cmd dpkg 'amd64'
stub_cmd systemctl 'running'
stub_cmd groupadd ''
stub_cmd usermod ''
cat > "$SB_BIN/tee" <<EOF
#!/usr/bin/env bash
printf '%s\n' "tee \$*" >> "\$STUB_LOG"
exec "$REAL_TEE" "\$@"
EOF
"$REAL_CHMOD" +x "$SB_BIN/tee"
cat > "$SB_BIN/dpkg-query" <<EOF
#!/usr/bin/env bash
printf '%s\n' "dpkg-query \$*" >> "\$STUB_LOG"
if [[ -f "$p58_break" ]]; then
  printf 'dpkg-query: error: status db corrupt\n' >&2
  exit 2
fi
exit 1
EOF
"$REAL_CHMOD" +x "$SB_BIN/dpkg-query"
stub_cmd getent '' 1
stub_cmd id 'kitrunner'

ENGINE_OUT="$( ( export KIT_OS_RELEASE_FILE="$p58_osrel3"
                 export KIT_APT_LIST="$p58_apt3/docker.list"
                 export KIT_APT_KEYRING="$p58_apt3/docker.asc"
                 export KIT_WSL_CONF="$p58_apt3/wsl.conf"
                 export SUDO_USER=kitrunner
                 bash "$ENGINE" --yes </dev/null ) 2>&1 3>&1 )"
ENGINE_RC=$?
t "issue #58: ambiguous apt failure exits non-zero" bash -c '[[ "$1" -ne 0 ]]' _ "$ENGINE_RC"
t "issue #58: ambiguous apt failure records SETUP_STATE=partial" manifest_has "SETUP_STATE=partial"
t "issue #58: ambiguous apt failure records PACKAGES_INTENT=1" manifest_has "PACKAGES_INTENT=1"
t "issue #58: ambiguous apt failure records MUTATED_PACKAGES=1" manifest_has "MUTATED_PACKAGES=1"
t "issue #58: ambiguous apt failure records PACKAGES_STATE=ambiguous" manifest_has "PACKAGES_STATE=ambiguous"

sandbox_new
sandbox_path
stub_cmd uname "$WSL2_REL"
sudo_stub
for c in systemctl apt-get docker gpasswd groupdel cp rmdir du; do stub_cmd "$c" ''; done
cat > "$SB_BIN/dpkg-query" <<EOF
#!/usr/bin/env bash
printf '%s\n' "dpkg-query \$*" >> "\$STUB_LOG"
if [[ -f "$p58_break" ]]; then
  printf 'dpkg-query: error: status db corrupt\n' >&2
  exit 2
fi
exit 1
EOF
"$REAL_CHMOD" +x "$SB_BIN/dpkg-query"
stub_cmd getent '' 1
stub_cmd id 'kitrunner'
cat > "$SB_BIN/rm" <<EOF
#!/usr/bin/env bash
printf '%s\n' "rm \$*" >> "\$STUB_LOG"
exec "$REAL_RM" "\$@"
EOF
"$REAL_CHMOD" +x "$SB_BIN/rm"
TD_OUT="$( ( export HOME="$SUITE_HOME"
            export KIT_WSLCONFIG="$SUITE_HOME/.wslconfig"
            export KIT_DOCKER_DATA_ROOT="$SUITE_HOME/docker-data"
            export KIT_TCP_DROPIN="$SUITE_HOME/kit-tcp.conf"
            export KIT_APT_LIST="$p58_apt3/docker.list"
            export KIT_APT_KEYRING="$p58_apt3/docker.asc"
            bash "$TEARDOWN" --yes </dev/null ) 2>&1 3>&1 )"
TD_RC=$?
t "issue #58: ambiguous teardown exits 0 safely" assert_eq "0" "$TD_RC"
p58_no_purge() { [[ "$(sandbox_calls)" != *"apt-get purge"* ]]; }
t "issue #58: ambiguous teardown does not purge packages" p58_no_purge
t "issue #58: ambiguous teardown warns of ambiguous state" assert_contains "$TD_OUT" "ambiguous"
t "issue #58: ambiguous teardown retains ownership record" bash -c '[[ -f "$1" ]]' _ "$OWNERSHIP"
"$REAL_RM" -rf "$p58_apt3" "$p58_osrel3" "$(dirname "$p58_break")" "$OWNERSHIP"

# Case 4: partial manifest with missing PKG_*_PRESENT snapshot fields
cat > "$OWNERSHIP" <<'EOF'
KIT_OWNERSHIP_VERSION=2
SETUP_STATE=partial
DOCKER_CE_PRESENT=0
GROUP_PRESENT=1
USER_IN_GROUP=1
SERVICE_DOCKER_ENABLED=1
APT_REPO_PRESENT=1
MUTATED_PACKAGES=1
PACKAGES_INTENT=1
PACKAGES_STATE=partial
TARGET_USER=kitrunner
EOF
own_teardown_run --yes
t "issue #58: missing snapshot fields exits 0 safely" assert_eq "0" "$TD_RC"
t "issue #58: missing snapshot fields does not purge packages" p58_no_purge
t "issue #58: missing snapshot fields warns of ambiguous state" assert_contains "$TD_OUT" "ambiguous"
t "issue #58: missing snapshot fields retains ownership record" bash -c '[[ -f "$1" ]]' _ "$OWNERSHIP"
"$REAL_RM" -f "$OWNERSHIP"

# --- Issue #59: recorded Docker group member during teardown --------------------

"$REAL_RM" -f "$OWNERSHIP"
OWN_SUDO_USER=alice own_engine_run fresh --yes
OWN_TD_SUDO_USER=bob OWN_TD_DOCKER_MEMBERS="alice bob" own_teardown_run --yes
t "issue #59: different setup/teardown callers exit 0" assert_eq "0" "$TD_RC"
t "issue #59: removes recorded setup user alice from docker group" \
  assert_contains "$(sandbox_calls)" "gpasswd -d alice docker"
no_bob_removal() { [[ "$(sandbox_calls)" != *"gpasswd -d bob docker"* ]]; }
t "issue #59: does not remove teardown caller bob from docker group" no_bob_removal
t "issue #59: checks id -nG for recorded user alice" \
  assert_contains "$(sandbox_calls)" "id -nG alice"

cat > "$OWNERSHIP" <<'EOF'
KIT_OWNERSHIP_VERSION=2
SETUP_STATE=completed
DOCKER_CE_PRESENT=0
GROUP_PRESENT=1
USER_IN_GROUP=0
APT_REPO_PRESENT=0
MUTATED_GROUP=0
MUTATED_USER_GROUP=1
TARGET_USER=alice
EOF
OWN_TD_SUDO_USER=bob OWN_TD_DOCKER_MEMBERS="bob" own_teardown_run --yes
t "issue #59: absent recorded user exits 0" assert_eq "0" "$TD_RC"
no_any_gpasswd() { [[ "$(sandbox_calls)" != *"gpasswd -d"* ]]; }
t "issue #59: does not call gpasswd when recorded user already absent" no_any_gpasswd
t "issue #59: reports recorded user alice already absent" \
  assert_contains "$TD_OUT" "User 'alice' already absent from docker group"

cat > "$OWNERSHIP" <<'EOF'
KIT_OWNERSHIP_VERSION=2
SETUP_STATE=completed
DOCKER_CE_PRESENT=0
GROUP_PRESENT=1
USER_IN_GROUP=0
APT_REPO_PRESENT=0
MUTATED_GROUP=0
MUTATED_USER_GROUP=1
TARGET_USER=alice
EOF
OWN_TD_SUDO_USER=bob OWN_TD_DOCKER_MEMBERS="alice bob" own_teardown_run --dry-run
t "issue #59: dry-run exits 0" assert_eq "0" "$TD_RC"
t "issue #59: dry-run previews gpasswd -d alice docker" \
  assert_contains "$TD_OUT" "[DRY-RUN] sudo gpasswd -d alice docker"
no_bob_dry_removal() { [[ "$TD_OUT" != *"gpasswd -d bob docker"* ]]; }
t "issue #59: dry-run does not preview bob removal" no_bob_dry_removal

cat > "$OWNERSHIP" <<'EOF'
KIT_OWNERSHIP_VERSION=2
SETUP_STATE=completed
DOCKER_CE_PRESENT=1
GROUP_PRESENT=1
USER_IN_GROUP=0
APT_REPO_PRESENT=1
MUTATED_USER_GROUP=1
EOF
OWN_TD_SUDO_USER=bob OWN_TD_DOCKER_MEMBERS="bob" own_teardown_run --yes
t "issue #59: missing TARGET_USER exits 0 safely" assert_eq "0" "$TD_RC"
t "issue #59: missing TARGET_USER preserves membership" no_any_gpasswd
t "issue #59: missing TARGET_USER mentions TARGET_USER" assert_contains "$TD_OUT" "TARGET_USER"
t "issue #59: missing TARGET_USER reports preservation" \
  assert_contains "$TD_OUT" "Preserving docker group membership"

cat > "$OWNERSHIP" <<'EOF'
KIT_OWNERSHIP_VERSION=2
SETUP_STATE=completed
DOCKER_CE_PRESENT=1
GROUP_PRESENT=1
USER_IN_GROUP=0
APT_REPO_PRESENT=1
MUTATED_USER_GROUP=1
TARGET_USER=-bad;user
EOF
OWN_TD_SUDO_USER=bob OWN_TD_DOCKER_MEMBERS="bob" own_teardown_run --yes
t "issue #59: invalid TARGET_USER exits 0 safely" assert_eq "0" "$TD_RC"
t "issue #59: invalid TARGET_USER preserves membership" no_any_gpasswd
t "issue #59: invalid TARGET_USER reports invalid TARGET_USER" \
  assert_contains "$TD_OUT" "invalid TARGET_USER"
t "issue #59: invalid TARGET_USER reports preservation" \
  assert_contains "$TD_OUT" "Preserving docker group membership"

printf 'GARBAGE=1\n' > "$OWNERSHIP"
OWN_TD_SUDO_USER=bob OWN_TD_DOCKER_MEMBERS="bob" own_teardown_run --yes
t "issue #59: corrupt ownership exits 0 safely" assert_eq "0" "$TD_RC"
t "issue #59: corrupt ownership preserves membership" no_any_gpasswd
t "issue #59: corrupt ownership reports corrupt state" assert_contains "$TD_OUT" "corrupt"
"$REAL_RM" -f "$OWNERSHIP"

# --- Issue #56: preserve pre-existing Docker APT config & mixed ownership -------

p56_setup_sandbox() {
  sandbox_new
  sandbox_path
  stub_cmd uname "$WSL2_REL"
  sudo_stub
  stub_cmd apt-get ''
  cat > "$SB_BIN/curl" <<'EOF'
#!/usr/bin/env bash
printf '%s\n' "curl $*" >> "$STUB_LOG"
out=""; prev=""
for a in "$@"; do
  if [[ "$prev" == "-o" ]]; then out="$a"; break; fi
  prev="$a"
done
if [[ -n "$out" ]]; then printf 'VALID_KEY\n' > "$out"; fi
EOF
  "$REAL_CHMOD" +x "$SB_BIN/curl"
  cat > "$SB_BIN/gpg" <<EOF
#!/usr/bin/env bash
printf '%s\n' "gpg \$*" >> "\$STUB_LOG"
target="\${*: -1}"
if [[ -f "\$target" ]] && grep -q 'VALID_KEY' "\$target"; then
  printf '%s\n' "$VALID_GPG_FPR"
elif [[ -f "\$target" ]] && grep -q 'OTHER_KEY' "\$target"; then
  printf '%s\n' "fpr:::::::::1111111111111111111111111111111111111111:"
fi
EOF
  "$REAL_CHMOD" +x "$SB_BIN/gpg"
  cat > "$SB_BIN/install" <<EOF
#!/usr/bin/env bash
printf '%s\n' "install \$*" >> "\$STUB_LOG"
exec "$REAL_INSTALL" "\$@"
EOF
  "$REAL_CHMOD" +x "$SB_BIN/install"
  stub_cmd chmod ''
  stub_cmd dpkg 'amd64'
  stub_cmd systemctl 'running'
  stub_cmd groupadd ''
  stub_cmd usermod ''
  cat > "$SB_BIN/tee" <<EOF
#!/usr/bin/env bash
printf '%s\n' "tee \$*" >> "\$STUB_LOG"
exec "$REAL_TEE" "\$@"
EOF
  "$REAL_CHMOD" +x "$SB_BIN/tee"
  stub_cmd dpkg-query '' 1
  stub_cmd getent '' 1
  stub_cmd id 'kitrunner'
}

p56_run_engine() {
  local osrel="$1" aptdir="$2"
  ENGINE_OUT="$( ( export KIT_OS_RELEASE_FILE="$osrel"
                   export KIT_APT_LIST="$aptdir/docker.list"
                   export KIT_APT_KEYRING="$aptdir/docker.asc"
                   export KIT_WSL_CONF="$aptdir/wsl.conf"
                   export SUDO_USER=kitrunner
                   bash "$ENGINE" --yes </dev/null ) 2>&1 3>&1 )"
  ENGINE_RC=$?
}

p56_osrel="$("$REAL_MKTEMP")"
printf 'ID=ubuntu\nVERSION_CODENAME=jammy\n' > "$p56_osrel"

# Case 1: Both pre-existing & compatible (APT_KEYRING + APT_LIST)
"$REAL_RM" -f "$OWNERSHIP"
p56_apt1="$("$REAL_MKTEMP" -d)"
printf '# custom-keyring-header\nVALID_KEY\n' > "$p56_apt1/docker.asc"
printf '# custom-list-header\ndeb [arch=amd64 signed-by=%s/docker.asc] https://download.docker.com/linux/ubuntu jammy stable\n' "$p56_apt1" > "$p56_apt1/docker.list"
p56_setup_sandbox
p56_run_engine "$p56_osrel" "$p56_apt1"
t "issue #56 case 1: compatible pre-existing APT config exits 0" assert_eq "0" "$ENGINE_RC"
t "issue #56 case 1: compatible pre-existing keyring skips curl" \
  assert_eq "0" "$(grep -c '^curl ' <<<"$(sandbox_calls)" || true)"
t "issue #56 case 1: compatible pre-existing list is not overwritten via tee" \
  assert_eq "0" "$(grep -c "tee $p56_apt1/docker.list" <<<"$(sandbox_calls)" || true)"
t "issue #56 case 1: pre-existing keyring content preserved" \
  bash -c 'grep -q "# custom-keyring-header" "$1"' _ "$p56_apt1/docker.asc"
t "issue #56 case 1: pre-existing list content preserved" \
  bash -c 'grep -q "# custom-list-header" "$1"' _ "$p56_apt1/docker.list"
t "issue #56 case 1: manifest records APT_LIST_PRESENT=1" manifest_has "APT_LIST_PRESENT=1"
t "issue #56 case 1: manifest records APT_KEYRING_PRESENT=1" manifest_has "APT_KEYRING_PRESENT=1"
t "issue #56 case 1: manifest records MUTATED_APT_REPO=0" manifest_has "MUTATED_APT_REPO=0"
t "issue #56 case 1: manifest records MUTATED_APT_LIST=0" manifest_has "MUTATED_APT_LIST=0"
t "issue #56 case 1: manifest records MUTATED_APT_KEYRING=0" manifest_has "MUTATED_APT_KEYRING=0"

OWN_APT_LIST="$p56_apt1/docker.list" OWN_APT_KEYRING="$p56_apt1/docker.asc" own_teardown_run --yes
t "issue #56 case 1: teardown exits 0" assert_eq "0" "$TD_RC"
t "issue #56 case 1: teardown preserves pre-existing keyring" \
  bash -c '[[ -f "$1" ]] && grep -q "# custom-keyring-header" "$1"' _ "$p56_apt1/docker.asc"
t "issue #56 case 1: teardown preserves pre-existing list" \
  bash -c '[[ -f "$1" ]] && grep -q "# custom-list-header" "$1"' _ "$p56_apt1/docker.list"
t "issue #56 case 1: teardown purges docker-ce" \
  assert_contains "$(sandbox_calls)" "apt-get purge -y docker-ce"
t "issue #56 case 1: teardown removes ownership record" \
  bash -c '[[ ! -f "$1" ]]' _ "$OWNERSHIP"
"$REAL_RM" -rf "$p56_apt1"

# Case 2: Mixed ownership A (pre-existing compatible APT_KEYRING, absent APT_LIST)
"$REAL_RM" -f "$OWNERSHIP"
p56_apt2="$("$REAL_MKTEMP" -d)"
printf '# pre-keyring\nVALID_KEY\n' > "$p56_apt2/docker.asc"
p56_setup_sandbox
p56_run_engine "$p56_osrel" "$p56_apt2"
t "issue #56 case 2: mixed A setup exits 0" assert_eq "0" "$ENGINE_RC"
t "issue #56 case 2: mixed A skips curl for pre-existing keyring" \
  assert_eq "0" "$(grep -c '^curl ' <<<"$(sandbox_calls)" || true)"
t "issue #56 case 2: mixed A preserves pre-existing keyring" \
  bash -c 'grep -q "# pre-keyring" "$1"' _ "$p56_apt2/docker.asc"
t "issue #56 case 2: mixed A creates docker.list" \
  bash -c '[[ -f "$1" ]] && grep -q "https://download.docker.com/linux/ubuntu jammy stable" "$1"' _ "$p56_apt2/docker.list"
t "issue #56 case 2: manifest records APT_KEYRING_PRESENT=1" manifest_has "APT_KEYRING_PRESENT=1"
t "issue #56 case 2: manifest records APT_LIST_PRESENT=0" manifest_has "APT_LIST_PRESENT=0"
t "issue #56 case 2: manifest records MUTATED_APT_KEYRING=0" manifest_has "MUTATED_APT_KEYRING=0"
t "issue #56 case 2: manifest records MUTATED_APT_LIST=1" manifest_has "MUTATED_APT_LIST=1"
t "issue #56 case 2: manifest records MUTATED_APT_REPO=1" manifest_has "MUTATED_APT_REPO=1"

OWN_APT_LIST="$p56_apt2/docker.list" OWN_APT_KEYRING="$p56_apt2/docker.asc" own_teardown_run --yes
t "issue #56 case 2: mixed A teardown exits 0" assert_eq "0" "$TD_RC"
t "issue #56 case 2: mixed A teardown removes Stoke-created docker.list" \
  bash -c '[[ ! -e "$1" ]]' _ "$p56_apt2/docker.list"
t "issue #56 case 2: mixed A teardown preserves pre-existing keyring" \
  bash -c '[[ -f "$1" ]] && grep -q "# pre-keyring" "$1"' _ "$p56_apt2/docker.asc"
"$REAL_RM" -rf "$p56_apt2"

# Case 3: Mixed ownership B (pre-existing compatible APT_LIST, absent APT_KEYRING)
"$REAL_RM" -f "$OWNERSHIP"
p56_apt3="$("$REAL_MKTEMP" -d)"
printf '# pre-list\ndeb [signed-by=%s/docker.asc arch=amd64] https://download.docker.com/linux/ubuntu jammy stable\n' "$p56_apt3" > "$p56_apt3/docker.list"
p56_setup_sandbox
p56_run_engine "$p56_osrel" "$p56_apt3"
t "issue #56 case 3: mixed B setup exits 0" assert_eq "0" "$ENGINE_RC"
t "issue #56 case 3: mixed B preserves pre-existing docker.list" \
  bash -c 'grep -q "# pre-list" "$1"' _ "$p56_apt3/docker.list"
t "issue #56 case 3: mixed B creates docker.asc" \
  bash -c '[[ -f "$1" ]]' _ "$p56_apt3/docker.asc"
t "issue #56 case 3: manifest records APT_LIST_PRESENT=1" manifest_has "APT_LIST_PRESENT=1"
t "issue #56 case 3: manifest records APT_KEYRING_PRESENT=0" manifest_has "APT_KEYRING_PRESENT=0"
t "issue #56 case 3: manifest records MUTATED_APT_LIST=0" manifest_has "MUTATED_APT_LIST=0"
t "issue #56 case 3: manifest records MUTATED_APT_KEYRING=1" manifest_has "MUTATED_APT_KEYRING=1"
t "issue #56 case 3: manifest records MUTATED_APT_REPO=1" manifest_has "MUTATED_APT_REPO=1"

OWN_APT_LIST="$p56_apt3/docker.list" OWN_APT_KEYRING="$p56_apt3/docker.asc" own_teardown_run --yes
t "issue #56 case 3: mixed B teardown exits 0" assert_eq "0" "$TD_RC"
t "issue #56 case 3: mixed B teardown removes Stoke-created docker.asc" \
  bash -c '[[ ! -e "$1" ]]' _ "$p56_apt3/docker.asc"
t "issue #56 case 3: mixed B teardown preserves pre-existing docker.list" \
  bash -c '[[ -f "$1" ]] && grep -q "# pre-list" "$1"' _ "$p56_apt3/docker.list"
"$REAL_RM" -rf "$p56_apt3"

# Case 4: Pre-existing incompatible APT_KEYRING refused loudly
"$REAL_RM" -f "$OWNERSHIP"
p56_apt4="$("$REAL_MKTEMP" -d)"
printf '# foreign-key\nOTHER_KEY\n' > "$p56_apt4/docker.asc"
p56_setup_sandbox
p56_run_engine "$p56_osrel" "$p56_apt4"
t "issue #56 case 4: incompatible keyring exits 1" assert_eq "1" "$ENGINE_RC"
t "issue #56 case 4: incompatible keyring refuses to overwrite" \
  assert_contains "$ENGINE_OUT" "refusing to overwrite"
t "issue #56 case 4: incompatible keyring left untouched" \
  bash -c 'grep -q "# foreign-key" "$1"' _ "$p56_apt4/docker.asc"
t "issue #56 case 4: docker.list not created on refusal" \
  bash -c '[[ ! -e "$1" ]]' _ "$p56_apt4/docker.list"
t "issue #56 case 4: docker-ce install not invoked" \
  assert_eq "0" "$(grep -c 'apt-get install -y docker-ce' <<<"$(sandbox_calls)" || true)"
t "issue #56 case 4: ownership record not created" \
  bash -c '[[ ! -e "$1" ]]' _ "$OWNERSHIP"
"$REAL_RM" -rf "$p56_apt4"

# Case 5: Pre-existing incompatible APT_LIST refused loudly before touching keyring
"$REAL_RM" -f "$OWNERSHIP"
p56_apt5="$("$REAL_MKTEMP" -d)"
printf 'deb [arch=amd64 signed-by=/etc/apt/keyrings/custom.asc] https://mirror.example.com/docker jammy stable\n' > "$p56_apt5/docker.list"
p56_setup_sandbox
p56_run_engine "$p56_osrel" "$p56_apt5"
t "issue #56 case 5: incompatible list exits 1" assert_eq "1" "$ENGINE_RC"
t "issue #56 case 5: incompatible list refuses to overwrite" \
  assert_contains "$ENGINE_OUT" "refusing to overwrite"
t "issue #56 case 5: incompatible list left untouched" \
  bash -c 'grep -q "mirror.example.com" "$1"' _ "$p56_apt5/docker.list"
t "issue #56 case 5: docker.asc not created on refusal" \
  bash -c '[[ ! -e "$1" ]]' _ "$p56_apt5/docker.asc"
t "issue #56 case 5: curl never invoked" \
  assert_eq "0" "$(grep -c '^curl ' <<<"$(sandbox_calls)" || true)"
t "issue #56 case 5: docker-ce install never invoked" \
  assert_eq "0" "$(grep -c 'apt-get install -y docker-ce' <<<"$(sandbox_calls)" || true)"
t "issue #56 case 5: ownership record not created" \
  bash -c '[[ ! -e "$1" ]]' _ "$OWNERSHIP"
"$REAL_RM" -rf "$p56_apt5"

# Case 6: Mixed ownership A + externally modified Stoke-created APT_LIST
"$REAL_RM" -f "$OWNERSHIP"
p56_apt6="$("$REAL_MKTEMP" -d)"
printf '# pre-keyring\nVALID_KEY\n' > "$p56_apt6/docker.asc"
p56_setup_sandbox
p56_run_engine "$p56_osrel" "$p56_apt6"
printf '# user edit\n' >> "$p56_apt6/docker.list"
OWN_APT_LIST="$p56_apt6/docker.list" OWN_APT_KEYRING="$p56_apt6/docker.asc" own_teardown_run --yes
t "issue #56 case 6: teardown exits 0" assert_eq "0" "$TD_RC"
t "issue #56 case 6: warns on externally modified list" assert_contains "$TD_OUT" "externally"
t "issue #56 case 6: preserves pre-existing keyring" \
  bash -c '[[ -f "$1" ]] && grep -q "# pre-keyring" "$1"' _ "$p56_apt6/docker.asc"
t "issue #56 case 6: preserves externally modified list" \
  bash -c '[[ -f "$1" ]] && grep -q "# user edit" "$1"' _ "$p56_apt6/docker.list"
t "issue #56 case 6: retains ownership record" \
  bash -c '[[ -f "$1" ]]' _ "$OWNERSHIP"
"$REAL_RM" -rf "$p56_apt6" "$p56_osrel" "$OWNERSHIP"

suite_done "ownership"