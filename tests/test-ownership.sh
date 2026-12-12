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
  stub_cmd id 'kitrunner docker' 0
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