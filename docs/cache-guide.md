# Build cache guide

Türkçe: [cache-guide.tr.md](cache-guide.tr.md)

How the shared cache works, and how to wire it correctly for your project.

Reference: [Docker — cache storage backends](https://docs.docker.com/build/cache/backends).

## Prerequisite: Buildx builder driver

Registry cache export (`--cache-to type=registry,mode=max`) fails on Docker Engine's default `docker` driver. Before running `./build.sh`, create a host-networked `docker-container` builder (required so BuildKit can reach `127.0.0.1:5000`), or enable `"features": { "containerd-snapshotter": true }` in `/etc/docker/daemon.json`:

```bash
docker buildx create --name kit --driver docker-container --driver-opt network=host --use --bootstrap
```

## Mental model

BuildKit stores layers content-addressed: a layer's identity is a hash of its inputs
(base image + files copied + command). If nothing a step depends on changed, its cached
layer is reused — *if the cache is reachable*. This kit makes it reachable in two ways:

1. **Local store** — the daemon keeps cache on disk; second local build is fast.
2. **Shared registry ref** — `cache-from`/`cache-to type=registry` push/pull cache
   manifests to a Docker registry. Any machine that can reach the registry — your WSL2
   box, a CI runner, a teammate — warms or reuses the same cache. (`127.0.0.1:5000` is
   loopback-only for local testing on this machine; use GHCR/GitLab/Harbor for CI.)

`templates/build.sh` wraps this in one command (with explicit read/write modes):

```bash
./build.sh                                                              # local rw (CACHE_REF from .env)
CACHE_MODE=ro CACHE_FROM_REF=ghcr.io/org/myapp:buildcache ./build.sh    # read remote CI cache only (never exports)
CACHE_FROM_REF=ghcr.io/org/myapp:buildcache ./build.sh                  # import remote CI cache, export to local CACHE_REF
CACHE_REF=ghcr.io/org/myapp:buildcache IMAGE=ghcr.io/org/myapp:latest PUSH=1 ./build.sh # push image + export cache
```

- **`CACHE_MODE` (`rw` | `ro` | `off`):** `rw` (default) imports and exports `mode=max`; `ro` emits `--cache-from` only and never writes `--cache-to`; `off` omits both registry cache flags.
- **`CACHE_FROM_REF` / `CACHE_TO_REF`:** Separate import and export refs. `CACHE_TO_REF` defaults to `CACHE_REF` (never inherits `CACHE_FROM_REF`), so setting `CACHE_FROM_REF` alone never writes back to a shared remote ref.
- **`PUSH` (`0` | `1`) vs cache export:** `PUSH` controls only `--load` vs `--push` for the built image; `CACHE_MODE=ro` with `PUSH=1 IMAGE=...` still pushes the image without exporting cache.
- **Missing remote cache:** If the imported ref does not exist or is unreachable, BuildKit logs a warning and builds cold without failing the build.
- **Trace redaction:** Values passed via `--build-arg` and `--secret` are forwarded verbatim to `docker buildx`, while the printed `+ docker buildx ...` command trace redacts their values.

Equivalent raw command:

```bash
docker buildx build \
  --cache-from type=registry,ref="$CACHE_REF" \
  --cache-to   type=registry,ref="$CACHE_REF",mode=max \
  --push -t "$IMAGE" .
```

## `mode=min` vs `mode=max`

| | `mode=min` (default) | `mode=max` |
|---|---|---|
| Exports | layers of the **final stage** only | **all stages**, including intermediates |
| Multi-stage cross-machine reuse | mostly misses | full reuse |
| Cache size in registry | small | larger |
| Use when | single-stage Dockerfile | multi-stage (the common case) — **this kit's default** |

Source: [BuildKit — cache modes](https://crazymax.dev/buildkit/usage/cache/).

## Layer order beats everything

The cache is invalidated top-down from the first changed instruction. The classic miss:
`COPY . .` *before* `RUN <install dependencies>` — any source edit re-downloads and
re-installs all dependencies. The fix is a lockfile-first ordering:

```dockerfile
COPY package.json pnpm-lock.yaml ./     # cache key = manifests only
RUN --mount=type=cache,target=/pnpm/store \
    pnpm install --frozen-lockfile
COPY . .                                # source edits only invalidate from here
RUN pnpm build
```

`templates/Dockerfile` ships this skeleton with TODO markers for your real commands.

## Cache mounts vs layers

For anything that writes a large cache dir (package managers, compilers), prefer a
**cache mount** over baking the dir into a layer:

```dockerfile
RUN --mount=type=cache,target=/root/.cache \
    pip install -r requirements.txt
```

- The cache dir persists between builds **on the same builder** without bloating the image
  or the registry cache.
- Caveat: cache mounts are builder-local — they are *not* exported by `cache-to`. They
  speed up local rebuilds and self-hosted runners; cross-machine reuse still comes from
  the layer cache. Both mechanisms complement each other.

## Dependency stores

- Cache the **store**, not `node_modules`/`venv` — e.g. pnpm's store holds the packages
  and `node_modules` hard-links into it ([pnpm CI docs](https://pnpm.io/continuous-integration)).
- In CI without Docker, use the platform cache: `actions/setup-node` with `cache: pnpm`
  (GitHub), `cache:` with lockfile key (GitLab).

## Wiring CI

| File | Mechanism |
|---|---|
| [`ci/github-actions.yml`](../ci/github-actions.yml) | `type=registry` against GHCR — the platform-independent pattern; works for GitLab registry/others by swapping the ref |
| [`ci/github-actions-gha.yml`](../ci/github-actions-gha.yml) | `type=gha` — GitHub's built-in cache backend; no registry needed, but **GitHub-only** (10 GB per-repo cache quota, evicted LRU) |
| [`ci/gitlab-ci.yml`](../ci/gitlab-ci.yml) | `type=registry` against the GitLab container registry with docker:dind |

Local and CI **must share the same ref** for the handoff to work — that's the whole point.

## Cache trust policy

**Cache write access is a trust boundary.** BuildKit trusts the layers it imports:
content-addressing keys a layer by its *inputs*, not by who produced it. Anyone who
can write to the cache ref can export crafted layers that later builds will reuse.
"Who may `cache-to`?" matters as much as "who may push the image?".

The kit's policy — **one trusted writer per shared ref**:

| Context | Reads (`cache-from`) | Writes (`cache-to`) |
|---|---|---|
| Local dev (`CACHE_MODE=ro`) | yes (shared remote or local ref) | **no** (safe local consumption of CI cache) |
| Local dev (`CACHE_MODE=rw`, default) | yes (`CACHE_FROM_REF` or `CACHE_REF`) | yes — to local `127.0.0.1:5000` `CACHE_TO_REF`/`CACHE_REF` (never inherits `CACHE_FROM_REF`) |
| CI, default branch | yes | **yes — primary shared-ref writer** |
| CI, pull request / merge request | yes | **no** (registry backend) |

- **Writer contention, concurrency, & multi-arch/target scoping:** Writing the exact same mutable `:buildcache` tag from both developer laptops and CI `main` creates last-writer-wins churn, and mixing architectures or targets (`dev` vs `prod`) on one tag overwrites layers. Use `CACHE_MODE=ro CACHE_FROM_REF=...` (or split `CACHE_FROM_REF` with local `CACHE_TO_REF`) from laptops, keep CI's default branch as the remote writer, and suffix cache tags by arch/target (`:buildcache-amd64`, `:buildcache-arm64`, `:buildcache-prod`). Note: the shipped CI templates do **not** serialize concurrent default-branch runs out of the box — add GitHub workflow `concurrency:` (`cancel-in-progress: false`) or GitLab `resource_group` if rapid merges require serialized cache publication.
- `ci/github-actions.yml` and `ci/gitlab-ci.yml` implement the PR/MR read-only guard literally: the
  PR/MR job imports only; the default-branch job refreshes `:buildcache`. A broken
  or hostile PR can never poison the shared cache.
- Fork PRs additionally cannot even *read* a private GHCR cache manifest (their
  `GITHUB_TOKEN` is read-only and scoped to the fork) — they build cold.
- In default `rw` mode the wrappers export (`mode=max`): they are **trusted-local tools**. Run
  them only on checkouts you trust; never hand shared-ref write credentials to
  untrusted code. Any remote-registry qualification should be run as a separately authorized
  disposable test against a throwaway tag, leaving shared production cache tags and credentials untouched.

### GitHub-native cache (`type=gha`) is different

GitHub's cache service isolates writes per branch, so the gha template safely
exports on PRs too:

- A regular `pull_request` run (merge ref) reads the base/default-branch cache but
  writes only its **own branch scope** — it can never refresh the default branch's
  cache. Fork PRs get their own isolated scope.
- **Read-only triggers**: `issue_comment`, `pull_request_target`, and
  `pull_request` with `types: [closed]` run in the default-branch context with
  read-only cache access — `cache-to` fails there ("failed to reserve cache").
  Keep `cache-from`, omit `cache-to` (or set `ignore-error=true`), and let the
  default-branch push populate the cache.
- The **default scope is `buildkit`**: two images built in one repo overwrite each
  other's cache. Give each image its own `scope=<name>` (this repo's CI uses
  `scope=kit-<template>-<target>`).

Sources: [Docker — GHA cache backend](https://docs.docker.com/build/cache/backends/gha/),
[Docker — cache write restrictions](https://docs.docker.com/build/ci/github-actions/cache/#cache-write-restrictions).

## Cache hygiene

- The shared ref grows over time; periodically re-create it from a clean builder or point
  CI at a rotating ref (`buildcache-$(date +%Y-%m)`) and delete stale ones.
- Registry GC (`registry garbage-collect`) reclaims deleted-manifest space on self-hosted
  registries. The shipped [`cache-stack/docker-compose.registry.yml`](../cache-stack/docker-compose.registry.yml)
  enables `REGISTRY_STORAGE_DELETE_ENABLED=true`; reclaim orphaned `mode=max` blobs with:
  ```bash
  docker exec kit-cache-registry registry garbage-collect --delete-untagged /etc/distribution/config.yml
  ```
- Local prune when disk fills: `docker builder prune` (add `-f` in scripts, never in docs 🙂).

## Troubleshooting misses

| Symptom | Usual cause |
|---|---|
| CI always cold | `cache-from` ref differs from what local pushed; or registry auth missing |
| Local build slow again after edits | a step above the dependency install changes (see *Layer order*) |
| `mode=max` set but intermediates missing in CI | typo in `--cache-to` (it's the *export* side that decides) |
| Works locally, fails in CI push | the ref registry requires auth/login in that job |
