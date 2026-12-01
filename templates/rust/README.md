# Rust template (prod + dev targets)

Runnable sample wired for the kit's shared-cache pattern. Copy this directory
into your project (or just the `Dockerfile` + `.dockerignore` into an existing
crate that already has `Cargo.toml`/`Cargo.lock`).

## What's inside

| File | Role |
|---|---|
| `Dockerfile` | `base → deps (dummy crate) → dev/build → prod` — compiled deps stay in the image layer (`mode=max` exports them), `cargo-registry`/`cargo-git` use `sharing=locked` cache mounts, `cargo build --release --locked`, musl static binary, `USER 65534:65534` on `alpine:3.24` with `/healthz` |
| `docker-compose.yml` | `dev` with bind mount + persisted target/registry volumes; `prod` under a profile |
| `.dockerignore` | Keeps `target/`, `.git`, and secrets out of the context |
| `Cargo.toml`, `Cargo.lock`, `src/main.rs` | Minimal runnable demo using `tiny_http` + `ctrlc` graceful shutdown (`[profile.release] strip = true`) — demo-only HTTP server; swap `tiny_http` for `axum`/`hyper`/`actix-web` in production |

## Why the dummy crate matters

The `deps` stage compiles your **dependency graph** into the image layer against a
`fn main() {}` stub (using `sharing=locked` mounts only for `cargo-registry` and
`cargo-git`). Because compiled target artifacts stay in the `deps` image layer rather
than a cache mount, the real `build` stage reuses them locally and `--cache-to
type=registry,mode=max` exports those layers between machines — Rust's biggest
build-time win is exactly here.

## Local use (inside WSL, repo on ext4)

```bash
docker compose up dev                   # cargo run on 127.0.0.1:3000
docker compose --profile prod up prod   # static binary on 127.0.0.1:3001
```

## Shared cache (local ⇄ CI)

Point the CI templates in [`ci/`](../../ci/) at this Dockerfile —
`cache-from/to type=registry,mode=max` works unchanged across all stages.

## Adapting to your project

1. Replace `src/` and `Cargo.toml` deps; keep `[[bin]] name = "app"` in sync
   with the `COPY --from=build` path in the prod stage.
2. Keep the dummy-crate deps stage — it *is* the cache strategy for Rust.
3. Hot reload: uncomment the `cargo-watch` line in the dev stage, change the
   compose dev command accordingly.

Node/TS and Go variants share the same skeleton — see `templates/node-ts/`,
`templates/go/`.
