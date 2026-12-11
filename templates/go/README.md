# Go template (prod + dev targets)

Runnable sample wired for the kit's shared-cache pattern. Copy this directory
into your project (or just the `Dockerfile` + `.dockerignore` into an existing
module that already has `go.mod`).

## What's inside

| File | Role |
|---|---|
| `Dockerfile` | `base → deps → dev/build → prod` — `go mod download && go mod verify` writes modules into the `deps` image layer (exported by `--cache-to mode=max`), `GOCACHE` uses a BuildKit cache mount, `TARGETOS`/`TARGETARCH` cross-arch support, `CGO_ENABLED=0`, `scratch` prod stage, `USER 65534:65534` |
| `docker-compose.yml` | `dev` with bind mount + persisted mod/build cache volumes; `prod` under a profile |
| `.dockerignore` | Keeps caches, `.git`, and secrets out of the context |
| `go.mod`, `main.go`, `main_test.go` | Minimal runnable sample (std-only HTTP with server timeouts, `/healthz`, `SIGTERM`/`SIGINT` graceful shutdown) plus `TestParsePort` unit tests and native Go fuzz test `FuzzParsePort` — replace with your real code |

## Local use (inside WSL, repo on ext4)

```bash
docker compose up dev                   # go run on 127.0.0.1:3000
docker compose --profile prod up prod   # scratch binary on 127.0.0.1:3001
go test -v ./...                        # unit tests + FuzzParsePort seed corpus
go test -fuzz=FuzzParsePort -fuzztime=5s .
```

## Shared cache (local ⇄ CI)

Point the CI templates in [`ci/`](../../ci/) at this Dockerfile —
`cache-from/to type=registry,mode=max` carries all stages between machines.

## Adapting to your project

1. Replace `main.go` with your code; add your `go.sum` (the Dockerfile's
   `go.sum*` glob tolerates modules without one, like this sample).
2. `USER 65534:65534` (nobody) in `scratch` — if you need a different uid, pass numeric
   IDs; `scratch` has no `/etc/passwd` for names.
3. Hot reload: uncomment the Air install in the dev stage and adjust the
   compose command.

Node/TS and Rust variants share the same skeleton — see `templates/node-ts/`,
`templates/rust/`.
