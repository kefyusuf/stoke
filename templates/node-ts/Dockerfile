# syntax=docker/dockerfile:1
# Node.js/TypeScript template for stoke — prod + dev targets.
#
# Cache design (docs/cache-guide.md):
#   * lockfile-first COPY  -> the deps layer is the cache key; source edits never
#                             re-install dependencies (locally or in CI).
#   * pnpm store lives in a cache mount -> fast re-installs, slim image layers.
#
# Build:
#   docker buildx build --target prod -t myapp:prod .
#   docker buildx build --target dev  -t myapp:dev .
# Or via the kit's cache wrapper (shared local<->CI cache):
#   CACHE_REF=127.0.0.1:5000/myapp:buildcache DOCKERFILE=Dockerfile ../build.sh

# Pinned (supply-chain hardening): bump tag+digest together via
# `docker buildx imagetools inspect node:26-alpine`.
FROM node:26-alpine@sha256:6bd9ab43c0ec0190ca7b2d193906cb8b7edf6e7f4afa43ddeccd6452710bffb5 AS runtime
WORKDIR /app

FROM runtime AS base
ENV PNPM_HOME=/pnpm
ENV PATH="/pnpm:$PATH"
ARG PNPM_VERSION=9.15.0
ARG PNPM_SHA256=09a8fe31a34fda706354680619f4002f4ccef6dadff93240d24ef6c831f0fd28
# Node >= 25 images no longer ship corepack; install pnpm from the official
# npm registry tarball with SHA-256 verification (avoids unpinned npm CLI install).
# Keep PNPM_VERSION in sync with package.json "packageManager".
RUN set -eu; \
    wget -qO /tmp/pnpm.tgz "https://registry.npmjs.org/pnpm/-/pnpm-${PNPM_VERSION}.tgz"; \
    printf '%s  /tmp/pnpm.tgz\n' "${PNPM_SHA256}" > /tmp/pnpm.tgz.sha256; \
    sha256sum -c /tmp/pnpm.tgz.sha256; \
    mkdir -p /pnpm; \
    tar -xzf /tmp/pnpm.tgz -C /pnpm; \
    chmod +x /pnpm/package/bin/pnpm.cjs; \
    ln -sf /pnpm/package/bin/pnpm.cjs /pnpm/pnpm; \
    rm -f /tmp/pnpm.tgz /tmp/pnpm.tgz.sha256

# --- deps: lockfile-first = the shared cache key -------------------------------
FROM base AS deps
COPY package.json pnpm-lock.yaml ./
RUN --mount=type=cache,id=pnpm,target=/pnpm/store \
    pnpm install --frozen-lockfile

# --- prod-deps: separate production-only dependencies --------------------------
FROM base AS prod-deps
COPY package.json pnpm-lock.yaml ./
RUN --mount=type=cache,id=pnpm,target=/pnpm/store \
    pnpm install --frozen-lockfile --prod

# --- dev: hot-reload server; source usually comes from a bind mount ------------
FROM deps AS dev
ENV NODE_ENV=development
COPY . .
EXPOSE 3000
CMD ["pnpm", "dev"]

# --- build: compile TypeScript -> dist/ -----------------------------------------
FROM deps AS build
COPY . .
RUN --mount=type=cache,id=tsc,target=/app/node_modules/.cache \
    pnpm build

# --- prod: clean runtime + prod-only deps + compiled output, non-root ----------
FROM runtime AS prod
ENV NODE_ENV=production
COPY --from=prod-deps --chown=1000:1000 /app/node_modules ./node_modules
COPY --from=build --chown=1000:1000 /app/dist ./dist
COPY --chown=1000:1000 package.json ./
USER 1000:1000
EXPOSE 3000
CMD ["node", "dist/index.js"]
HEALTHCHECK --interval=30s --timeout=3s --start-period=10s --retries=3 \
  CMD wget -qO- "http://127.0.0.1:${PORT:-3000}/healthz" >/dev/null 2>&1 || exit 1
