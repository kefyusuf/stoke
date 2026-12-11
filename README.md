# stoke

> Lightweight local container setup for Windows: **Docker Engine inside WSL2** (no Docker Desktop) plus a **shared BuildKit layer cache** that your local builds and CI builds both use.

Türkçe README: [README.tr.md](README.tr.md)

[![License: MIT](https://img.shields.io/badge/License-MIT-blue.svg)](LICENSE)
[![ci](https://github.com/kefyusuf/stoke/actions/workflows/ci.yml/badge.svg)](https://github.com/kefyusuf/stoke/actions/workflows/ci.yml)
[![CodeQL](https://github.com/kefyusuf/stoke/actions/workflows/codeql.yml/badge.svg)](https://github.com/kefyusuf/stoke/actions/workflows/codeql.yml)
[![OpenSSF Scorecard](https://api.scorecard.dev/projects/github.com/kefyusuf/stoke/badge)](https://scorecard.dev/viewer/?uri=github.com/kefyusuf/stoke)

> ⚠️ **Review before running.** These scripts make system-level changes (Windows
> features, apt/systemd inside WSL, root-owned files). The intended workflow is
> read-then-run — [SECURITY.md](SECURITY.md) lists exactly what each script touches.
> Safety net built in: every setup, guard, scaffolding, and teardown script has
> `--dry-run` (preview, changes nothing), shows its plan and asks `[y/N]` before
> the first change, and `setup/teardown.sh` reverses Docker Engine, `cache-stack`,
> and the Windows bridge in ownership-aware order (while `/var/lib/docker`,
> `.wslconfig`, Windows WSL features/distros, and `setup-nerdctl.sh` stay opt-in or
> manual). (`verify.sh` is a live local verification script — it pulls/builds disposable images, runs a temporary loopback registry & builders, and removes only its own objects on exit/interrupt.)

## Why

| Problem | This kit |
|---|---|
| Docker Desktop can hold ~2–3 GB idle RAM without Resource Saver / active VM limits and runs GUI background services | Run plain Docker Engine inside WSL2 — community measurements show roughly **half the resource usage**, `.wslconfig` gives an official hard VM cap, and no Desktop background daemons run |
| Builds from `/mnt/c` are ~5× slower (9P filesystem boundary) | Keep sources in the WSL2 ext4 filesystem — nearly native Linux I/O |
| CI starts from a cold cache on every run | One BuildKit cache ref (`type=registry, mode=max`) via a CI-reachable registry: **CI's default branch warms `:buildcache`; PRs and devs import safely without poisoning** |
| Base images re-downloaded on every machine | Optional loopback pull-through mirror (`127.0.0.1:5001`) caches Docker Hub pulls for this host (see [docs/registry-mirror.md](docs/registry-mirror.md) for team-wide options) |
| Docker Desktop needs a paid license at 250+ employees or $10M+ revenue | Docker Engine is Apache-2.0 — nothing to license |

Full claim-by-claim citations: [docs/evidence.md](docs/evidence.md)

## Proof, captured (historical single-machine baseline, 2026-11-04)

<details>
<summary>Historical verify.sh run on a single host (WSL engine, 2026-11-04; cold build included base-image pull)</summary>

```text
  PASS  warm build: 1308 ms
  PASS  layer cache speedup: 7x (warm < cold)
  PASS  builder A exported cache to the registry (mode=max)
  PASS  builder B (fresh, empty store) hit CACHED layers via --cache-from registry
  PASS  => cross-machine cache reuse (local <-> CI) works on this machine

  ALL CHECKS PASSED - this machine is cache-ready.
```

> Note: current `setup/verify.sh` pre-pulls the base image, separates functional step-specific cache hits and output checks from timing characterization, runs a no-import negative control, and reports `LOCAL MECHANISM PASS` (remote registries and cross-machine CI runners require separate qualification).
</details>

<details>
<summary>All three templates, built and smoke-tested (prod containers over HTTP)</summary>

```text
--- node-ts prod: {"ok":true,"stack":"node-ts","time":"2026-11-04T16:54:16.714Z"}
--- rust  prod:   {"ok":true,"stack":"rust","epoch":1793812091}
--- go    prod:   {"ok":true,"stack":"go","time":"2026-11-04T17:08:23Z"}
```
</details>

## Architecture

```mermaid
flowchart LR
    subgraph Windows["Windows host"]
        WSL["WSL2 utility VM<br/>(.wslconfig caps RAM/CPU)"]
    end
    subgraph WSL2["WSL2 distro (ext4)"]
        SRC["~/work — project sources"]
        DE["Docker Engine + BuildKit"]
    end
    LREG[("Local cache registry<br/>(127.0.0.1:5000 — this host only)")]
    SREG[("Shared CI registry<br/>(GHCR / GitLab — HTTPS)")]
    CI["CI runners<br/>(GH Actions / GitLab)"]
    MIR["Pull-through mirror<br/>(127.0.0.1:5001 — this host only)"]
    DE <-->|"local testing"| LREG
    DE <-->|"cache-from / pull"| SREG
    CI <-->|"cache-from / cache-to"| SREG
    DE -->|"base images"| MIR --> HUB["Docker Hub"]
    SRC --- DE
```

For local smoke tests, `./build.sh` defaults to `127.0.0.1:5000/<app>:buildcache` (loopback only on this machine — CI runners cannot reach `127.0.0.1`). For **local ⇄ CI** sharing, consume your CI-reachable HTTPS registry ref read-only with `CACHE_MODE=ro CACHE_FROM_REF=<remote-ref>` (or set `CACHE_FROM_REF` while keeping local `CACHE_TO_REF` on `127.0.0.1:5000`) and let your CI default branch refresh `:buildcache` (see [docs/cache-guide.md](docs/cache-guide.md)). Likewise, the bundled registry mirror (`127.0.0.1:5001`) caches Docker Hub base images for **this host only**; team-wide sharing requires a TLS-enabled LAN host or Harbor proxy cache ([docs/registry-mirror.md](docs/registry-mirror.md)).

## Quickstart

Prerequisites: Windows 10 21H2+ or Windows 11, admin PowerShell, ~10 GB disk.

1. **Windows side** (admin PowerShell, from the repo root):
   ```powershell
   ./setup/setup-wsl.ps1            # installs WSL2 + Ubuntu-22.04 (or -Distro Ubuntu-24.04), writes .wslconfig, restarts WSL
   ```
   If script execution is blocked by policy:
   `powershell -ExecutionPolicy Bypass -File setup\setup-wsl.ps1`.
2. **Inside WSL** (open a terminal in your distro):
   ```bash
   mkdir -p ~/work && cd ~/work                        # ext4, NOT /mnt/c
   git clone https://github.com/kefyusuf/stoke.git && cd stoke
   ./setup/setup-engine.sh                             # docker-ce + buildx + compose plugin
   # shows its plan and asks [y/N] first (--dry-run previews, --yes skips the prompt);
   # log out and back in (or run `newgrp docker`) so the docker group applies
   ```
3. **Optional local cache registry + Buildx builder** (HTTP-free loopback setup — `127.0.0.0/8` is insecure-by-default):
   ```bash
   docker compose -f cache-stack/docker-compose.registry.yml up -d
   docker buildx create --name kit --driver docker-container --driver-opt network=host --use --bootstrap
   ```
   Why the builder? Docker Engine's default `docker` driver rejects `--cache-to type=registry,mode=max` unless you create a `docker-container` builder (with `--driver-opt network=host` so it can reach `127.0.0.1:5000`), or enable `"features": { "containerd-snapshotter": true }` in `/etc/docker/daemon.json` ([docs/setup-wsl2.md](docs/setup-wsl2.md#6-buildx-builder-for-registry-cache)).
4. **Build with cache**: scaffold a project in one command (copies the stack template,
   build wrappers and a project-scoped `.env`):
   ```bash
   ./setup/init-project.sh rust myapp    # stacks: rust | go | node-ts
   cd myapp && ./build.sh                # CACHE_REF already in .env
   ./build.sh -- --target prod           # pass extra buildx args after '--' (build.ps1: -ExtraArgs '--target','prod')
   CACHE_MODE=ro CACHE_FROM_REF=ghcr.io/org/myapp:buildcache ./build.sh # read-only shared CI cache
   ```
   or copy `templates/Dockerfile` + `templates/build.sh` manually.
5. **Prove it works**:
   ```bash
   ./setup/verify.sh      # step-specific cache smoke, median/spread timing stats, and negative-controlled loopback registry round trip
   ```
6. **Want out later?** The kit undoes itself:
   ```bash
   ./setup/teardown.sh --dry-run   # preview the reversal, change nothing
   ./setup/teardown.sh             # containers -> context -> services -> group -> packages -> repo files
   ```
   Pre-existing, externally modified, and unknown system resources are preserved by default (`--force-legacy` for pre-ownership installs); `/var/lib/docker` and `.wslconfig` are only touched with explicit
   `--purge-data` / `--restore-wslconfig`.

For CI, wire the same `CACHE_REF` into your pipeline — ready-made templates are in [`ci/`](ci/).

## Daily driver

| Command | What it does |
|---|---|
| `./setup/doctor.sh` | One-pass read-only health report: daemon, buildx, context, systemd, Desktop CLI shadowing, cache stack, mirror registration, disk |
| `./setup/init-project.sh <stack> <name>` | Scaffold a project: stack template + cache wrappers + project-scoped `.env` (`rust \| go \| node-ts`) |
| `./setup/windows-context.ps1` | Opt-in loopback bridge (`127.0.0.1:2375`) for Windows tools (PowerShell CLI, VS Code Docker panel); **unauthenticated & root-equivalent** to any host/WSL process — prefer in-WSL Docker or IDE WSL Remote if unneeded (`-Undo` reverses) |
| `./setup/verify.sh` | Live local check: step-specific cache smoke, timing characterization (median/spread), and loopback registry round trip with negative control |
| `./setup/protect-distro.sh check` | Who owns the CLI/socket when Docker Desktop coexists |
| `./setup/teardown.sh --dry-run` | Preview the full uninstall; run without the flag to apply |

> **Keeping Docker Desktop?** You don't have to uninstall it. Installed-but-idle or
> fully-parallel both work — checklist, port rules and rollback in
> [docs/migration.md](docs/migration.md).

## Security & Quality Guarantees

- **Supply-chain integrity & revision-bound releases:** Docker APT signing key fingerprint verification (`setup-engine.sh`), fail-closed per-arch SHA-256 tarball verification (`setup-nerdctl.sh`), SHA-256-verified `pnpm@9.15.0` tarball (`templates/node-ts/Dockerfile`), digest-pinned container images (`@sha256:...`), commit-SHA-pinned GitHub Actions, and exact-commit CI-gated releases with keyless Sigstore OIDC archive provenance (`gh attestation verify`; see [SECURITY.md](SECURITY.md) & [docs/releasing.md](docs/releasing.md) for runtime support matrix checks).
- **Hardened runtime templates & cache stack:** Non-root numeric `USER` (`1000:1000` / `65534:65534`), graceful `SIGTERM`/`SIGINT` shutdown, `/healthz` probes, HTTP timeouts, CIS-hardened Compose defaults (`read_only`, `cap_drop: ALL`, `no-new-privileges`, `pids_limit`, resource & log caps), and `registry:3` with garbage collection + read-only proxy mirror.
- **Automated verification in CI:** 19 Bash contract suites + Pester v5 PowerShell unit tests (`tests/powershell/`), `go test` (`TestParsePort` + native Go fuzz test `FuzzParsePort`), `shellcheck`, `PSScriptAnalyzer`, `hadolint`, `actionlint`, `yamllint`, `docker compose config`, `gitleaks`, `CodeQL`, `dependency-review`, real prod/dev template HTTP smoke tests, and nightly real-WSL2 E2E on `Ubuntu-22.04` and `Ubuntu-24.04`.

## Repo map

| Path | Purpose |
|---|---|
| `setup/setup-wsl.ps1` | Windows-side bootstrap: WSL2, distro, `.wslconfig` |
| `setup/.wslconfig.template` | Annotated memory/CPU/swap limits |
| `setup/lib/common.sh` | Shared bash helpers: colors, non-TTY handling, mutation policy (`--dry-run` / `--yes`), WSL2 guard |
| `setup/setup-engine.sh` | WSL-side Docker Engine + buildx + compose install (reuses an existing engine; records per-resource ownership & mutation progress) |
| `setup/setup-nerdctl.sh` | Optional lighter variant: containerd + nerdctl |
| `setup/protect-distro.sh` | Guard against Docker Desktop CLI/socket shadowing (`check` and `fix`) |
| `setup/verify.sh` | Live local verification: step-specific cache smoke, timing stats (median/spread), and negative-controlled loopback registry round trip |
| `setup/doctor.sh` | Daily read-only health report (FAIL/WARN/INFO lines) |
| `setup/init-project.sh` | Project scaffolder: stack template + wrappers + project-scoped `.env` |
| `setup/windows-context.ps1` | Opt-in Windows-side access via unauthenticated loopback TCP (`127.0.0.1:2375`, root-equivalent for local processes; `-Undo` reverses) |
| `setup/teardown.sh` | Reverses kit mutations in safe order; preserves pre-existing, externally modified, and unknown resources by default (`--force-legacy` for legacy installs; data/config deletes opt-in) |
| `cache-stack/` | `registry:3` (digest-pinned, read-only hardened, GC-enabled) + pull-through mirror (`127.0.0.1` only) |
| `templates/` | Generic multi-stage Dockerfile + cache-aware build wrappers (`CACHE_MODE=rw\|ro\|off`, split `CACHE_FROM_REF`/`CACHE_TO_REF`, `--build-arg`/`--secret` trace redaction) |
| `templates/node-ts/` | Runnable Node 26 + TypeScript 7 sample: prod + dev targets, SHA-256-verified `pnpm@9.15.0` tarball, `/pnpm/store` cache mount, `/healthz`, graceful shutdown, `USER 1000:1000`, CIS-hardened compose |
| `templates/rust/` | Runnable Rust sample: dummy-crate deps layer, `sharing=locked` cargo registry/git mounts, musl static binary, `ctrlc` graceful shutdown, `/healthz`, `USER 65534:65534`, CIS-hardened compose |
| `templates/go/` | Runnable Go sample: `deps`-layer module cache + `GOCACHE` mount, `TARGETOS`/`TARGETARCH`, `scratch` prod image, `/healthz`, graceful shutdown, `main_test.go` (`TestParsePort` + `FuzzParsePort`), `USER 65534:65534`, CIS-hardened compose |
| `ci/` | GitHub Actions (registry & gha cache) and GitLab CI templates |
| `tests/` | 19 Bash contract suites + Pester v5 PowerShell suite (`tests/powershell/`) covering guards, dry-run, consent, ownership, teardown, cache-policy, templates, workflows, docs, and governance |
| `docs/` | Evidence, CLI/env reference, deep-dive guides, FAQ |

## Documentation

- [docs/reference.md](docs/reference.md) — consolidated CLI flags, exit codes, and `KIT_*` / wrapper environment variables ([TR](docs/reference.tr.md))
- [docs/evidence.md](docs/evidence.md) — every claim with sources ([TR](docs/evidence.tr.md))
- [docs/setup-wsl2.md](docs/setup-wsl2.md) — manual WSL2 + Engine walkthrough ([TR](docs/setup-wsl2.tr.md))
- [docs/cache-guide.md](docs/cache-guide.md) — BuildKit cache backends, `mode=max`, cache mounts ([TR](docs/cache-guide.tr.md))
- [docs/registry-mirror.md](docs/registry-mirror.md) — pull-through mirror setup and its limits ([TR](docs/registry-mirror.tr.md))
- [docs/nerdctl-variant.md](docs/nerdctl-variant.md) — containerd + nerdctl alternative path ([TR](docs/nerdctl-variant.tr.md))
- [docs/migration.md](docs/migration.md) — living with Docker Desktop: installed-but-idle or fully parallel ([TR](docs/migration.tr.md))
- [docs/faq.md](docs/faq.md) — troubleshooting (VMMEM, permissions, cache misses…) ([TR](docs/faq.tr.md))
- [docs/releasing.md](docs/releasing.md) — the release ritual and artifact attestations ([TR](docs/releasing.tr.md))
- Governance & project history: [SECURITY.md](SECURITY.md) · [CHANGELOG.md](CHANGELOG.md) · [CONTRIBUTING.md](CONTRIBUTING.md)

## Requirements

- Windows 10 21H2+ / Windows 11 with virtualization enabled
- ~10 GB free disk for the distro + images
- A Docker registry reachable by both your machine and CI (GHCR, GitLab registry, or the included local one for testing)

## License

MIT — see [LICENSE](LICENSE).
