#!/usr/bin/env bash
# Contract tests for setup/setup-nerdctl.sh:
#   - flag surface (--dry-run, --yes, --allow-unverified, --help, unknown)
#   - dry-run zero mutations (including skipping mktemp -d)
#   - consent gate
#   - root guard + KIT_ALLOW_ROOT=1
#   - active docker conflict check
#   - fail-closed *_SHA256 verification for custom versions (and --allow-unverified opt-in)
#   - consented default install (--no-same-owner, DEBIAN_FRONTEND=noninteractive,
#     groupadd -f, containerd socket GID, buildkitd.service unit, systemctl enable)

set -u
HERE="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
source "$HERE/lib.sh"

NERDCTL="$HERE/../setup/setup-nerdctl.sh"
WSL2_REL='5.15.167.4-microsoft-standard-WSL2'
REAL_TEE="$(command -v tee 2>/dev/null || echo tee)"
REAL_MKDIR="$(command -v mkdir 2>/dev/null || echo mkdir)"

nerd_run() {
  local envspec="${1:-}"; shift || true
  PATH="$SANDBOX_ORIG_PATH"
  sandbox_new
  sandbox_path

  cat > "$SB_BIN/uname" <<EOF
#!/usr/bin/env bash
if [[ "\${1:-}" == "-m" ]]; then
  printf 'x86_64\n'
else
  printf '%s\n' "$WSL2_REL"
fi
EOF
  "$REAL_CHMOD" +x "$SB_BIN/uname"

  cat > "$SB_BIN/sudo" <<'EOF'
#!/usr/bin/env bash
printf '%s\n' "sudo $*" >> "$STUB_LOG"
exec "$@"
EOF
  "$REAL_CHMOD" +x "$SB_BIN/sudo"

  cat > "$SB_BIN/env" <<'EOF'
#!/usr/bin/env bash
printf '%s\n' "env $*" >> "$STUB_LOG"
while [[ $# -gt 0 && "$1" == *=* ]]; do
  shift
done
exec "$@"
EOF
  "$REAL_CHMOD" +x "$SB_BIN/env"

  cat > "$SB_BIN/systemctl" <<'EOF'
#!/usr/bin/env bash
printf '%s\n' "systemctl $*" >> "$STUB_LOG"
if [[ "${1:-}" == "is-active" && "${2:-}" == "docker" ]]; then
  exit "${STUB_DOCKER_ACTIVE_RC:-3}"
fi
exit 0
EOF
  "$REAL_CHMOD" +x "$SB_BIN/systemctl"

  cat > "$SB_BIN/sha256sum" <<'EOF'
#!/usr/bin/env bash
printf '%s\n' "sha256sum $*" >> "$STUB_LOG"
case "${1:-}" in
  *cni.tgz)      printf '77baa2f669980a82255ffa2f2717de823992480271ee778aa51a9c60ae89ff9b  %s\n' "$1" ;;
  *nerdctl.tgz)  printf '%s  %s\n' "${STUB_NERDCTL_SHA256:-95ff850688a73eace7453f19e74bf4cc8a1f3e458eeb97ef7a6b74de9825df16}" "$1" ;;
  *buildkit.tgz) printf '1ab54cc01fd2e174483070451921badc53cc463a4f2e2e980be7db99ca95c0d0  %s\n' "$1" ;;
  *)             printf '0000000000000000000000000000000000000000000000000000000000000000  %s\n' "$1" ;;
esac
EOF
  "$REAL_CHMOD" +x "$SB_BIN/sha256sum"

  cat > "$SB_BIN/tee" <<EOF
#!/usr/bin/env bash
printf '%s\n' "tee \$*" >> "\$STUB_LOG"
exec "$REAL_TEE" "\$@"
EOF
  "$REAL_CHMOD" +x "$SB_BIN/tee"

  local sb_root="${SB_BIN%/bin}"
  cat > "$SB_BIN/mkdir" <<EOF
#!/usr/bin/env bash
printf '%s\n' "mkdir \$*" >> "\$STUB_LOG"
for a in "\$@"; do
  if [[ "\$a" == "$sb_root"* || "\$a" == /tmp/* ]]; then
    exec "$REAL_MKDIR" "\$@"
  fi
done
exit 0
EOF
  "$REAL_CHMOD" +x "$SB_BIN/mkdir"

  cat > "$SB_BIN/mktemp" <<EOF
#!/usr/bin/env bash
printf '%s\n' "mktemp \$*" >> "\$STUB_LOG"
exec "$REAL_MKTEMP" "\$@"
EOF
  "$REAL_CHMOD" +x "$SB_BIN/mktemp"

  stub_cmd apt-get ''
  stub_cmd curl ''
  stub_cmd tar ''
  stub_cmd groupadd ''
  stub_cmd usermod ''
  stub_cmd getent 'containerd:x:998:'

  printf '[boot]\nsystemd=true\n' > "$sb_root/wsl.conf"

  NERD_OUT="$( ( export KIT_WSL_CONF="$sb_root/wsl.conf"
                 export KIT_BUILDKIT_UNIT="$sb_root/buildkitd.service"
                 export KIT_CONTAINERD_CONF="$sb_root/containerd/config.toml"
                 local_spec=""
                 for local_spec in $envspec; do
                   export "${local_spec%%=*}"="${local_spec#*=}"
                 done
                 bash "$NERDCTL" "$@" </dev/null ) 2>&1 3>&1 )"
  NERD_RC=$?
  NERD_ROOT="$sb_root"
  PATH="$SANDBOX_ORIG_PATH"
}

# --- flag surface ---------------------------------------------------------------

nerd_run "" --bogus
t "unknown flag exits 2" assert_eq "2" "$NERD_RC"

nerd_run "" --help
t "--help exits 0" assert_eq "0" "$NERD_RC"
t "--help documents --dry-run" assert_contains "$NERD_OUT" "--dry-run"
t "--help documents --yes" assert_contains "$NERD_OUT" "--yes"
t "--help documents --allow-unverified" assert_contains "$NERD_OUT" "--allow-unverified"
t "--help documents *_SHA256" assert_contains "$NERD_OUT" "*_SHA256"
t "--help documents KIT_ALLOW_ROOT" assert_contains "$NERD_OUT" "KIT_ALLOW_ROOT"

# --- dry-run & consent ----------------------------------------------------------

nerd_run "KIT_DRY_RUN=1"
t "dry-run exits 0" assert_eq "0" "$NERD_RC"
t "dry-run prints [DRY-RUN] lines" assert_contains "$NERD_OUT" "[DRY-RUN]"
t "dry-run announces completion" assert_contains "$NERD_OUT" "DRY-RUN complete"
no_dry_mutations() {
  ! grep -qE '^(apt-get|curl|tar|tee|groupadd|usermod|mktemp|systemctl enable|systemctl daemon-reload)' <<<"$(sandbox_calls)"
}
t "dry-run executes zero mutations and skips mktemp" no_dry_mutations

nerd_run ""
t "non-interactive without consent aborts with 1" assert_eq "1" "$NERD_RC"
t "abort message says nothing was changed" assert_contains "$NERD_OUT" "no changes were made"
t "aborted run executes zero mutations" no_dry_mutations

# --- root guard & KIT_ALLOW_ROOT=1 ----------------------------------------------

nerd_run "KIT_SIMULATE_ROOT=1" --dry-run
t "simulated root without KIT_ALLOW_ROOT aborts with 1" assert_eq "1" "$NERD_RC"

nerd_run "KIT_SIMULATE_ROOT=1 KIT_ALLOW_ROOT=1" --dry-run
t "KIT_ALLOW_ROOT=1 permits root dry-run" assert_eq "0" "$NERD_RC"

# --- active docker conflict -----------------------------------------------------

nerd_run "STUB_DOCKER_ACTIVE_RC=0 KIT_YES=1"
t "active docker service aborts with 1" assert_eq "1" "$NERD_RC"

# --- fail-closed *_SHA256 checksum verification ---------------------------------

nerd_run "NERDCTL_VERSION=v9.9.9 KIT_YES=1"
t "custom version without NERDCTL_SHA256 fails closed (rc=1)" assert_eq "1" "$NERD_RC"
no_fetch_on_missing_pin() {
  ! grep -qE '^(curl|tar)' <<<"$(sandbox_calls)"
}
t "custom version without sha256 makes zero curl/tar calls" no_fetch_on_missing_pin

nerd_run "NERDCTL_VERSION=v9.9.9 NERDCTL_SHA256=not-hex KIT_YES=1"
t "malformed NERDCTL_SHA256 rejected with rc=1" assert_eq "1" "$NERD_RC"

VALID_SHA='aaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaa'
nerd_run "NERDCTL_VERSION=v9.9.9 NERDCTL_SHA256=$VALID_SHA KIT_YES=1"
t "mismatched custom NERDCTL_SHA256 aborts with rc=1" assert_eq "1" "$NERD_RC"
t "mismatched checksum reports MISMATCH" assert_contains "$NERD_OUT" "MISMATCH"
no_tar_on_mismatch() {
  ! grep -qE '^tar .*nerdctl\.tgz' <<<"$(sandbox_calls)"
}
t "mismatched checksum never runs nerdctl tar" no_tar_on_mismatch

nerd_run "NERDCTL_VERSION=v9.9.9 NERDCTL_SHA256=$VALID_SHA STUB_NERDCTL_SHA256=$VALID_SHA KIT_YES=1"
t "matching custom NERDCTL_SHA256 succeeds (rc=0)" assert_eq "0" "$NERD_RC"
t "custom version tar uses --no-same-owner" \
  assert_contains "$(sandbox_calls)" "tar --no-same-owner -C /usr/local/bin -xzf"

nerd_run "NERDCTL_VERSION=v9.9.9 KIT_YES=1" --allow-unverified
t "--allow-unverified permits custom version without sha256" assert_eq "0" "$NERD_RC"
t "--allow-unverified emits skipping warning" assert_contains "$NERD_OUT" "SKIPPING checksum"

# --- consented default install --------------------------------------------------

nerd_run "KIT_YES=1"
t "consented default install exits 0" assert_eq "0" "$NERD_RC"
t "apt-get install uses DEBIAN_FRONTEND=noninteractive" \
  assert_contains "$(sandbox_calls)" "DEBIAN_FRONTEND=noninteractive apt-get install -y containerd curl"
t "CNI tar uses --no-same-owner" \
  assert_contains "$(sandbox_calls)" "tar --no-same-owner -C /opt/cni/bin -xzf"
t "nerdctl tar uses --no-same-owner" \
  assert_contains "$(sandbox_calls)" "tar --no-same-owner -C /usr/local/bin -xzf"
t "buildkit tar uses --no-same-owner and explicit bin paths" \
  assert_contains "$(sandbox_calls)" "tar --no-same-owner -C /usr/local -xzf"
t "buildkit tar extracts bin/buildkitd bin/buildctl" \
  assert_contains "$(sandbox_calls)" "bin/buildkitd bin/buildctl"
t "uses groupadd -f containerd" \
  assert_contains "$(sandbox_calls)" "groupadd -f containerd"
t "adds user to containerd group" \
  assert_contains "$(sandbox_calls)" "usermod -aG containerd"
t "writes buildkitd.service unit" \
  assert_contains "$(cat "$NERD_ROOT/buildkitd.service")" "ExecStart=/usr/local/bin/buildkitd"
t "configures containerd socket gid in config.toml" \
  assert_contains "$(cat "$NERD_ROOT/containerd/config.toml")" "gid = 998"
t "runs systemctl daemon-reload" \
  assert_contains "$(sandbox_calls)" "systemctl daemon-reload"
t "enables containerd service" \
  assert_contains "$(sandbox_calls)" "systemctl enable --now containerd"
t "enables buildkitd service" \
  assert_contains "$(sandbox_calls)" "systemctl enable --now buildkitd"

suite_done "setup-nerdctl"
