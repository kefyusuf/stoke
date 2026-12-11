#!/usr/bin/env bash
# Contract checks for hardened Go, Node-TS, and Rust stack templates (Issue #22):
#   - PID 1 signal handling + graceful shutdown (+ init: true in Compose)
#   - Numeric non-root USER across all prod Dockerfiles
#   - HTTP timeouts + PORT validation + /healthz + X-Content-Type-Options: nosniff
#   - Baseline CIS Compose hardening + .dockerignore hygiene + lockfile safety

set -u
HERE="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
source "$HERE/lib.sh"

TPL="$HERE/../templates"

# --- Go stack -----------------------------------------------------------------

go_df="$(<"$TPL/go/Dockerfile")"
go_main="$(<"$TPL/go/main.go")"
go_di="$(<"$TPL/go/.dockerignore")"
go_cmp="$(<"$TPL/go/docker-compose.yml")"

t "go Dockerfile runs go mod verify" assert_contains "$go_df" "go mod verify"
t "go Dockerfile declares ARG TARGETOS" assert_contains "$go_df" "ARG TARGETOS"
t "go Dockerfile declares ARG TARGETARCH" assert_contains "$go_df" "ARG TARGETARCH"
t "go Dockerfile uses numeric USER 65534:65534" assert_contains "$go_df" "USER 65534:65534"

no_eol_go_mod() { ! grep -q '^go 1\.22' "$TPL/go/go.mod"; }
t "go.mod is not on EOL go 1.22" no_eol_go_mod
t "go.mod uses go 1.24+" bash -c 'grep -qE "^go 1\.(2[4-9]|[3-9][0-9])" "$1"' _ "$TPL/go/go.mod"

t "go main.go handles SIGTERM" assert_contains "$go_main" "SIGTERM"
t "go main.go calls Shutdown" assert_contains "$go_main" ".Shutdown("
t "go main.go routes GET /{\$}" assert_contains "$go_main" 'GET /{$}'
t "go main.go routes GET /healthz" assert_contains "$go_main" 'GET /healthz'
t "go main.go sets X-Content-Type-Options: nosniff" assert_contains "$go_main" "X-Content-Type-Options"
t "go main.go validates PORT" assert_contains "$go_main" "Atoi"
t "go main_test.go exists" test -f "$TPL/go/main_test.go"
go_test_exists_and_fuzz() {
  [[ -f "$TPL/go/main_test.go" ]] && grep -qE 'func FuzzParsePort\(f \*testing\.F\)' "$TPL/go/main_test.go"
}
t "go main_test.go defines native Go fuzz test FuzzParsePort" go_test_exists_and_fuzz

no_go_target_ignore() { ! grep -q '^target/' "$TPL/go/.dockerignore"; }
t "go .dockerignore removes copy-pasted target/" no_go_target_ignore
for pat in ".env.*" "Dockerfile*" "docker-compose*.yml" "README.md" "*.key" "*.pem"; do
  t "go .dockerignore excludes $pat" assert_contains "$go_di" "$pat"
done

for key in "init: true" "read_only: true" "cap_drop" "ALL" "no-new-privileges:true" "mem_limit" "pids_limit" "logging" "restart:"; do
  t "go compose sets $key" assert_contains "$go_cmp" "$key"
done

# --- Node-TS stack ------------------------------------------------------------

nts_df="$(<"$TPL/node-ts/Dockerfile")"
nts_ts="$(<"$TPL/node-ts/src/index.ts")"
nts_tsconfig="$(<"$TPL/node-ts/tsconfig.json")"
nts_di="$(<"$TPL/node-ts/.dockerignore")"
nts_cmp="$(<"$TPL/node-ts/docker-compose.yml")"

t "node-ts Dockerfile runs node dist/index.js directly" assert_contains "$nts_df" 'CMD ["node", "dist/index.js"]'
no_pnpm_cmd() { ! grep -q 'CMD \["pnpm", "start"\]' "$TPL/node-ts/Dockerfile"; }
t "node-ts Dockerfile does not run pnpm start as PID 1" no_pnpm_cmd
t "node-ts Dockerfile uses numeric USER 1000:1000" assert_contains "$nts_df" "USER 1000:1000"
no_user_node() { ! grep -qE '^USER node([[:space:]]|$)' "$TPL/node-ts/Dockerfile"; }
t "node-ts Dockerfile drops symbolic USER node" no_user_node
t "node-ts prod inherits clean runtime stage" assert_contains "$nts_df" "FROM runtime AS prod"
t "node-ts Dockerfile verifies pnpm tarball with sha256sum -c" assert_contains "$nts_df" "sha256sum -c"
t "node-ts Dockerfile declares 64-hex PNPM_SHA256" bash -c 'grep -qE "^ARG PNPM_SHA256=[0-9a-f]{64}$" "$1"' _ "$TPL/node-ts/Dockerfile"
no_npm_install() { ! grep -qE '(^|[^[:alnum:]_])npm install' "$TPL/node-ts/Dockerfile"; }
t "node-ts Dockerfile drops unpinned npm install" no_npm_install
t "node-ts HEALTHCHECK probes /healthz" assert_contains "$nts_df" "/healthz"

t "node-ts sets headersTimeout" assert_contains "$nts_ts" "headersTimeout"
t "node-ts sets requestTimeout" assert_contains "$nts_ts" "requestTimeout"
t "node-ts sets keepAliveTimeout" assert_contains "$nts_ts" "keepAliveTimeout"
t "node-ts attaches server error handler" assert_contains "$nts_ts" 'server.on("error"'
t "node-ts handles SIGTERM" assert_contains "$nts_ts" "SIGTERM"
t "node-ts handles SIGINT" assert_contains "$nts_ts" "SIGINT"
t "node-ts calls server.close" assert_contains "$nts_ts" "server.close"
t "node-ts handles /healthz" assert_contains "$nts_ts" "/healthz"
t "node-ts sets x-content-type-options nosniff" assert_contains "$nts_ts" "x-content-type-options"
t "node-ts validates PORT strictly" assert_contains "$nts_ts" "Number.isInteger"

t "node-ts tsconfig enables incremental" assert_contains "$nts_tsconfig" '"incremental": true'
t "node-ts tsconfig sets tsBuildInfoFile" assert_contains "$nts_tsconfig" '"tsBuildInfoFile"'
t "node-ts tsconfig enables forceConsistentCasingInFileNames" assert_contains "$nts_tsconfig" '"forceConsistentCasingInFileNames": true'
t "node-ts package.json aligns @types/node with Node 26" bash -c 'grep -qE "\"@types/node\": \"\\^2[56]" "$1"' _ "$TPL/node-ts/package.json"

for pat in ".env.*" "Dockerfile*" "docker-compose*.yml" "README.md" "*.key" "*.pem"; do
  t "node-ts .dockerignore excludes $pat" assert_contains "$nts_di" "$pat"
done
for key in "init: true" "read_only: true" "cap_drop" "ALL" "no-new-privileges:true" "mem_limit" "pids_limit" "logging" "restart:"; do
  t "node-ts compose sets $key" assert_contains "$nts_cmp" "$key"
done

# --- Rust stack ---------------------------------------------------------------

rs_df="$(<"$TPL/rust/Dockerfile")"
rs_toml="$(<"$TPL/rust/Cargo.toml")"
rs_main="$(<"$TPL/rust/src/main.rs")"
rs_di="$(<"$TPL/rust/.dockerignore")"
rs_cmp="$(<"$TPL/rust/docker-compose.yml")"

t "rust Dockerfile uses numeric USER 65534:65534" assert_contains "$rs_df" "USER 65534:65534"
no_user_nobody() { ! grep -qE '^USER nobody([[:space:]]|$)' "$TPL/rust/Dockerfile"; }
t "rust Dockerfile drops symbolic USER nobody" no_user_nobody
t "rust Dockerfile builds with cargo build --release --locked" assert_contains "$rs_df" "cargo build --release --locked"
t "rust Dockerfile uses sharing=locked on cargo cache mounts" assert_contains "$rs_df" "sharing=locked"
t "rust dev stage declares EXPOSE 3000" bash -c 'awk "/AS dev/,/AS build/" "$1" | grep -q "EXPOSE 3000"' _ "$TPL/rust/Dockerfile"
no_stale_alpine_comment() { ! grep -Fq 'alpine:3.20' "$TPL/rust/Dockerfile"; }
t "rust Dockerfile removes stale alpine:3.20 comment" no_stale_alpine_comment
t "rust HEALTHCHECK probes /healthz" assert_contains "$rs_df" "/healthz"

t "rust Cargo.toml defines [profile.release]" assert_contains "$rs_toml" "[profile.release]"
t "rust Cargo.toml enables strip = true" assert_contains "$rs_toml" "strip = true"
t "rust Cargo.toml includes ctrlc termination" assert_contains "$rs_toml" "ctrlc"
t "rust Cargo.toml documents tiny_http as demo-only" assert_contains "$rs_toml" "demo-only"

t "rust main.rs calls unblock() on shutdown signal" assert_contains "$rs_main" "unblock"
t "rust main.rs handles /healthz" assert_contains "$rs_main" "/healthz"
t "rust main.rs sets X-Content-Type-Options" assert_contains "$rs_main" "X-Content-Type-Options"
t "rust main.rs validates PORT (non-zero)" assert_contains "$rs_main" "1..="

for pat in ".env.*" "Dockerfile*" "docker-compose*.yml" "README.md" "*.key" "*.pem"; do
  t "rust .dockerignore excludes $pat" assert_contains "$rs_di" "$pat"
done
for key in "init: true" "read_only: true" "cap_drop" "ALL" "no-new-privileges:true" "mem_limit" "pids_limit" "logging" "restart:"; do
  t "rust compose sets $key" assert_contains "$rs_cmp" "$key"
done

suite_done "templates-hardening"
