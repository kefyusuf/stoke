#!/usr/bin/env bash
# Static contract checks for cache-stack compose files and mirror config.
set -u
HERE="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
source "$HERE/lib.sh"

STACK_DIR="$HERE/../cache-stack"
MIRROR_COMPOSE="$STACK_DIR/docker-compose.mirror.yml"
REG_COMPOSE="$STACK_DIR/docker-compose.registry.yml"
MIRROR_CFG="$STACK_DIR/config/mirror-config.yml"

mirror_txt="$(cat "$MIRROR_COMPOSE")"
reg_txt="$(cat "$REG_COMPOSE")"
cfg_txt="$(cat "$MIRROR_CFG")"

# --- image pinning & config path alignment -------------------------------------

t "mirror compose pins registry:3 by digest" \
  assert_contains "$mirror_txt" "registry:3@sha256:"
no_v2_mirror() { [[ "$mirror_txt" != *registry:2* ]]; }
t "mirror compose does not use legacy registry:2" no_v2_mirror

t "registry compose pins registry:3 by digest" \
  assert_contains "$reg_txt" "registry:3@sha256:"
no_v2_reg() { [[ "$reg_txt" != *registry:2* ]]; }
t "registry compose does not use legacy registry:2" no_v2_reg

t "mirror compose mounts config at registry:3 default path" \
  assert_contains "$mirror_txt" "./config/mirror-config.yml:/etc/distribution/config.yml:ro"

# --- mirror config -------------------------------------------------------------

t "mirror config defines proxy stanza" assert_contains "$cfg_txt" "proxy:"
t "mirror config targets Docker Hub" \
  assert_contains "$cfg_txt" "remoteurl: https://registry-1.docker.io"
t "mirror config sets proxy ttl" assert_contains "$cfg_txt" "ttl:"
t "mirror config uses inmemory blobdescriptor cache" \
  assert_contains "$cfg_txt" "blobdescriptor: inmemory"
t "mirror config sets X-Content-Type-Options header" \
  assert_contains "$cfg_txt" "X-Content-Type-Options:"
t "mirror config documents REGISTRY_PROXY_USERNAME" \
  assert_contains "$cfg_txt" "REGISTRY_PROXY_USERNAME"
t "mirror config documents REGISTRY_PROXY_PASSWORD" \
  assert_contains "$cfg_txt" "REGISTRY_PROXY_PASSWORD"

# --- cache registry delete & GC ------------------------------------------------

t "registry compose enables manifest deletion" \
  assert_contains "$reg_txt" 'REGISTRY_STORAGE_DELETE_ENABLED: "true"'
t "registry compose documents garbage-collect command" \
  assert_contains "$reg_txt" "registry garbage-collect --delete-untagged /etc/distribution/config.yml"

# --- loopback binding & CIS runtime hardening ----------------------------------

check_loopback_ports() {
  local f="$1"
  ! grep -Eq '0\.0\.0\.0:[0-9]+:[0-9]+|^[[:space:]]*-[[:space:]]*"?[0-9]+:[0-9]+"?' "$f"
}

t "mirror compose binds loopback only" check_loopback_ports "$MIRROR_COMPOSE"
t "mirror compose binds 127.0.0.1:5001:5000" \
  assert_contains "$mirror_txt" "127.0.0.1:5001:5000"
t "registry compose binds loopback only" check_loopback_ports "$REG_COMPOSE"
t "registry compose binds 127.0.0.1:5000:5000" \
  assert_contains "$reg_txt" "127.0.0.1:5000:5000"

for label_file in "mirror:$MIRROR_COMPOSE" "registry:$REG_COMPOSE"; do
  label="${label_file%%:*}"
  f="${label_file#*:}"
  txt="$(cat "$f")"
  t "$label compose sets read_only: true" assert_contains "$txt" "read_only: true"
  t "$label compose mounts /tmp tmpfs" assert_contains "$txt" "/tmp"
  t "$label compose sets cap_drop ALL" assert_contains "$txt" "cap_drop:"
  t "$label compose drops ALL capabilities" assert_contains "$txt" "- ALL"
  t "$label compose sets no-new-privileges:true" \
    assert_contains "$txt" "no-new-privileges:true"
  t "$label compose sets mem_limit" assert_contains "$txt" "mem_limit:"
  t "$label compose sets cpus" assert_contains "$txt" "cpus:"
  t "$label compose sets pids_limit" assert_contains "$txt" "pids_limit:"
  t "$label compose configures logging" assert_contains "$txt" "logging:"
  t "$label compose caps log max-size" assert_contains "$txt" "max-size:"
done

# --- safe daemon.json merge guidance -------------------------------------------

no_clobber_hint() {
  [[ "$mirror_txt" != *"templates/daemon-mirror.json -> /etc/docker/daemon.json"* ]]
}
t "mirror compose avoids overwrite hint for daemon.json" no_clobber_hint
t "mirror compose mentions jq merge or docs/registry-mirror.md" \
  assert_contains "$mirror_txt" "jq"
t "mirror compose points to docs/registry-mirror.md" \
  assert_contains "$mirror_txt" "docs/registry-mirror.md"

suite_done "cache-stack"
