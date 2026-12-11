# Security Policy

## Reporting a vulnerability

Please report security vulnerabilities privately via **GitHub Private Vulnerability Reporting**:

- Report URL: <https://github.com/kefyusuf/stoke/security/advisories/new>

Do not open a public issue, pull request, or discussion for security reports — several scripts in this kit perform system-level changes and require coordinated disclosure.

**Response & disclosure timeline:**
- **Acknowledgement:** within **72 hours** of report receipt.
- **Triage & status update:** within **7 days**.
- **Coordinated disclosure window:** **90 days** from receipt (or earlier once a fix and advisory are published).

## What this kit touches (review before running)

This kit is a set of **system-level automation scripts**. Before running anything, read it — that is the intended workflow, not paranoia:

| Script | What it changes | Privilege |
|---|---|---|
| `setup/setup-wsl.ps1` | Windows WSL features, Ubuntu distro install, `%UserProfile%\.wslconfig` (backs up existing) | Administrator (PowerShell; `-DryRun` works unprivileged) |
| `setup/setup-engine.sh` | Docker official APT repository + packages, optional `/etc/wsl.conf` `[boot] systemd=true`, `docker` group, `/var/lib/stoke/ownership.env` (v2 pre-state + progress manifest); reuses a pre-existing engine | sudo inside WSL2 |
| `setup/setup-nerdctl.sh` | Distro APT packages (`containerd` + prereqs), SHA-256-verified release tarballs (`nerdctl`, `buildkit`, `cni-plugins`) into `/usr/local`, systemd units | sudo inside WSL2 |
| `setup/protect-distro.sh` | `check` is read-only; `fix` removes Docker Desktop symlinks/context overrides and stops Desktop units | Read-only (`check`) / sudo inside WSL2 (live `fix`; `--dry-run` works unprivileged) |
| `setup/windows-context.ps1` | Distro systemd drop-in (`/etc/systemd/system/docker.service.d/kit-tcp.conf`) adding **unauthenticated** loopback-only `-H tcp://127.0.0.1:2375` + Windows `kit-wsl` CLI context; opt-in, `-Undo` reverses both | Normal user (Windows) / root in distro via `wsl -u root` |
| `setup/doctor.sh` | Read-only health check (daemon, buildx, context, systemd, CLI shadowing, registry/mirror, disk) | Normal user / `docker` group |
| `setup/init-project.sh` | Copies `templates/<stack>/` + `build.sh`/`build.ps1` + project-scoped `.env` into target dir on ext4 (refuses `/mnt/*`) | Normal user |
| `setup/verify.sh` | Live local verification: pulls/builds disposable images, runs a temporary loopback `registry:3` and disposable Buildx builders with negative control, and removes only invocation-created objects on exit/interrupt | `docker` group |
| `setup/teardown.sh` | Reverses `setup-engine.sh` (per-resource ownership & partial-install recovery), `cache-stack/*` containers, and `windows-context.ps1` drop-in + `kit-wsl` context; preserves unknown system resources by default (`--force-legacy` opts in); `/var/lib/docker` and `.wslconfig` only with `--purge-data` / `--restore-wslconfig` | sudo inside WSL2 |
| `cache-stack/*` | Local registry (`127.0.0.1:5000`) and pull-through mirror (`127.0.0.1:5001`) containers | `docker` group |

### What `setup/teardown.sh` does NOT reverse

To avoid breaking unrelated system state, `setup/teardown.sh` **does not** uninstall or revert:
- `setup/setup-nerdctl.sh` (`containerd`, `buildkitd`, `/usr/local/bin/{nerdctl,buildctl,buildkitd}`, CNI plugins)
- Windows WSL features, distros installed by `setup/setup-wsl.ps1`, or `%UserProfile%\.wslconfig` (unless `--restore-wslconfig` restores the `.wslconfig.bak.*` backup)
- `[boot] systemd=true` in `/etc/wsl.conf`
- Docker Desktop systemd masks created by `setup/protect-distro.sh fix`
- Image/volume data in `/var/lib/docker` (unless `--purge-data` is passed)

## Built-in hardening

- **WSL2 platform guard:** WSL-side scripts refuse to run on WSL1 or non-WSL Linux unless `KIT_ALLOW_LINUX=1` is explicitly set ([`setup/lib/common.sh`](setup/lib/common.sh)).
- **Mutation & consent policy:** Setup, guard, scaffolding, and teardown scripts (`setup-engine.sh`, `setup-nerdctl.sh`, `protect-distro.sh`, `init-project.sh`, `teardown.sh`, `setup-wsl.ps1`, `windows-context.ps1`) route mutations through `kit_run` (or PowerShell `-DryRun` guards), print a plan, ask `[y/N]` before the first change, and support `--dry-run` / `KIT_DRY_RUN=1` and `--yes` / `KIT_YES=1`. (`verify.sh` is a live benchmark by design; `doctor.sh` is strictly read-only.)
- **Ownership manifest & partial recovery:** `setup-engine.sh` probes per-resource pre-existing state (`DOCKER_CE_PRESENT`, individual `PKG_*_PRESENT`, `SERVICE_DOCKER_ENABLED`, `GROUP_PRESENT`, `USER_IN_GROUP`, `APT_LIST_PRESENT`, `APT_KEYRING_PRESENT`) before any mutation and atomically tracks mutation progress (`SETUP_STATE=in_progress|partial|completed`, `MUTATED_*`, and APT file SHA-256 digests) into `/var/lib/stoke/ownership.env` without ever overwriting an existing completed snapshot. `teardown.sh` parses that file via an allowlist (never sourced/eval'd), distinguishes pre-existing, kit-created, externally modified, already-absent, and unknown resources, preserves unknown system resources by default unless `--force-legacy` is passed, retains the manifest if any mandatory reversal fails (exiting non-zero instead of reporting completion), and keeps data deletion strictly opt-in (`--purge-data`).
- **APT & tarball integrity:** Docker Engine packages come from Docker's official signed APT repository after verifying the signing key fingerprint (`9DC858229FC7DD38854AE2D88D81803C0EBFCD88`). Base OS prerequisites and `setup-nerdctl.sh`'s `containerd` package come from your distro's signed APT repositories. Release tarballs downloaded by `setup-nerdctl.sh` are SHA-256 pinned per architecture; overriding `*_VERSION` fails closed unless matching `*_SHA256` checksums are supplied (or `--allow-unverified` / `KIT_ALLOW_UNVERIFIED=1` is explicitly passed). In `templates/node-ts/Dockerfile`, `pnpm@9.15.0` is downloaded from the npm registry tarball and verified with `sha256sum -c` (`PNPM_SHA256`).
- **Container image & workflow pinning:** Container image references in `templates/`, `cache-stack/`, `setup/verify.sh`, `ci/gitlab-ci.yml`, and `.github/workflows/` are digest-pinned (`@sha256:...`). GitHub Actions in `.github/workflows/` are commit-SHA pinned. Dependabot monitors `.github/workflows/` (`github-actions`), `templates/` (`docker`, `npm`, `cargo`, `gomod`), and `cache-stack/` (`docker-compose`); pins in `ci/gitlab-ci.yml`, `setup/verify.sh`, and `setup/setup-nerdctl.sh` are updated manually.
- **Automated tests & static analysis:** CI runs Bash contract unit suites (`tests/`), Pester PowerShell tests (`tests/powershell/`), Go unit + fuzz seed corpus tests (`cd templates/go && go test -v ./...`), `shellcheck`, `PSScriptAnalyzer`, `hadolint`, `actionlint`, `yamllint`, `gitleaks`, `CodeQL`, and `dependency-review`.

## Threat model & trust boundaries

Understand these local privilege boundaries before deploying the optional components:

1. **Loopback TCP bridge (`setup/windows-context.ps1`, `127.0.0.1:2375`):**
   Exposes an **unauthenticated** Docker Engine HTTP API on WSL loopback, forwarded to Windows localhost. Any local Windows or WSL process — and **malicious browser scripts via DNS rebinding or local SSRF** targeting `127.0.0.1:2375` — can send Docker API requests, run a privileged container mounting the distro root or `/mnt/c`, and escalate to **root inside WSL and read/write Windows user files via `/mnt/c`**. Keep this bridge disabled (`-Undo`) unless required by Windows-native tools, and never bind `0.0.0.0` or forward port `2375` off-host.
2. **`docker` group membership (`setup/setup-engine.sh`):**
   Membership in the `docker` group is **root-equivalent** inside the WSL distro (anyone able to communicate with `/var/run/docker.sock` can mount `/` or `/mnt/c` into a container). Only add trusted user accounts.
3. **Local build cache poisoning (`127.0.0.1:5000`) & CI shared cache:**
   The bundled `127.0.0.1:5000` registry is unauthenticated HTTP on loopback for single-host testing only. BuildKit trusts layers imported via `--cache-from`, so any local process able to push to `127.0.0.1:5000` could poison subsequent local builds. In CI/team environments, use an authenticated HTTPS registry with single-writer branch isolation (see [docs/cache-guide.md](docs/cache-guide.md#cache-trust-policy)); locally, consume shared remote CI caches read-only with `CACHE_MODE=ro CACHE_FROM_REF=...` (the build wrappers also redact `--build-arg` and `--secret` values in printed traces).

## Verifying releases

GitHub Releases are built from tags on `main` after verifying exact-commit green `ci-ok` check-runs and tag-to-commit identity, and include SHA-256 checksums plus keyless Sigstore OIDC build-provenance attestations (`attestation.intoto.jsonl`). Verify every downloaded release archive before running it:

```bash
gh release download v1.1.0 -R kefyusuf/stoke -p "*.tar.gz" -p "*.sha256" -p "*.intoto.jsonl"
sha256sum -c stoke-1.1.0.tar.gz.sha256
gh attestation verify stoke-1.1.0.tar.gz -R kefyusuf/stoke
```

See [docs/releasing.md](docs/releasing.md) for the revision-bound release evidence checklist, `GO / HOLD / PIVOT` decision gate, draft recovery, and maintainer signing workflow.

## Supported versions

| Version | Supported |
|---|---|
| latest tagged release | ✅ |
| `main` | ✅ (best effort) |
| older tags | ❌ upgrade |

## Scope

In scope: the scripts, Dockerfiles, CI templates, workflows, and documentation in this repository.
Out of scope: Docker Engine, BuildKit, WSL2, or Windows itself (report upstream to the respective vendor), and application code running *inside* containers built from the stack templates.
