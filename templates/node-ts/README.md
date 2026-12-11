# Node.js/TypeScript template (prod + dev targets)

A runnable sample wired for the kit's shared-cache pattern. Copy this directory
into your project (or copy the Dockerfile + .dockerignore into an existing repo
that already has `package.json`/`pnpm-lock.yaml`).

## What's inside

| File | Role |
|---|---|
| `Dockerfile` | Stages: `runtime → base → deps` / `prod-deps` → `dev` / `build` → `prod`. Lockfile-first (`pnpm install --frozen-lockfile`), `/pnpm/store` cache mount, non-root `USER 1000:1000`, `CMD ["node", "dist/index.js"]`, `HEALTHCHECK` on `/healthz` |
| `docker-compose.yml` | `dev` service with bind mount + hot reload; `prod` under a profile |
| `.dockerignore` | Keeps `node_modules`/`dist`/`.git`/secrets out of the build context |
| `package.json`, `tsconfig.json`, `src/index.ts` | Minimal runnable sample with `SIGTERM`/`SIGINT` graceful shutdown and `/healthz` — replace with your real code |

## Local use (inside WSL, repo on ext4)

```bash
docker compose up dev                 # hot reload on 127.0.0.1:3000
docker compose --profile prod up prod # compiled image on 127.0.0.1:3001
```

Prod/dev builds share the dependency layers — switching targets doesn't re-install.

## Shared cache (local ⇄ CI)

```bash
# read-only local consumption of a shared CI cache (extra buildx args must follow '--'):
CACHE_MODE=ro CACHE_FROM_REF=ghcr.io/org/myapp:buildcache ../build.sh -- --target prod

# push image + refresh cache (from CI or a trusted maintainer machine):
CACHE_REF=ghcr.io/org/myapp:buildcache IMAGE=ghcr.io/org/myapp:latest PUSH=1 \
  ../build.sh -- --target prod
```

Or point the CI templates in [`ci/`](../../ci/) at this Dockerfile — the
`cache-from/to type=registry,mode=max` pattern works unchanged; BuildKit caches
all stages because of `mode=max`.

## Adapting to your project

1. Replace `src/`, `package.json`, `tsconfig.json` with your real code (keep
   `packageManager` in sync with `PNPM_VERSION=9.15.0` and `PNPM_SHA256` in the
   Dockerfile, which verifies the official npm tarball via `sha256sum -c` because
   Node >= 25 images no longer ship corepack).
2. Keep the order: manifest COPY → install → source COPY → build. That ordering
   *is* the cache strategy ([docs/cache-guide.md](../../docs/cache-guide.md)).
3. If you need extra runtime deps (native modules, openssl for Prisma, …), add
   them to the `runtime` stage, not the build stage.

Rust and Go variants follow the same skeleton — see [`templates/rust/`](../rust/README.md)
and [`templates/go/`](../go/README.md).
