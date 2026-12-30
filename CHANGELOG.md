# Changelog

All notable changes to stoke. Format follows
[Keep a Changelog](https://keepachangelog.com/en/1.1.0/); versions are semver-ish
(the kit is scripts + templates, so "breaking" = a template/setup contract change).

## [Unreleased]

### Added

- Consolidated CLI & environment-variable reference ([docs/reference.md](docs/reference.md) and [docs/reference.tr.md](docs/reference.tr.md))
- CodeQL workflow (`actions`, `javascript-typescript`, `go`) and Dependabot coverage for `docker-compose` (`/cache-stack`), `npm`, `cargo`, and `gomod`
- Cross-platform Pester v5 PowerShell unit tests (`tests/powershell/PowerShellScripts.Tests.ps1`), doc-contract tests (`tests/test-docs-contract.sh`), and governance/hygiene contract tests (`tests/test-governance.sh`)
- `ci` hardening: `hadolint`, `actionlint`, `yamllint`, `docker compose config`, and explicit `deny-licenses` in `dependency-review.yml`
- Cache trust policy, documented and pinned: `docs/cache-guide.md` gains a
  "Cache trust policy" section (one trusted writer per shared ref; PR/MR
  import-only on the registry backend; GHA branch isolation, read-only
  triggers and the `buildkit` default-scope pitfall); the gha CI template
  carries the policy notes; build wrappers declare their trusted-local trust
  boundary; new `tests/test-ci-cache-policy.sh` guards the contracts
- Ownership manifest & lifecycle recovery: `setup-engine.sh` records v2
  per-resource pre-install state and mutation progress (`SETUP_STATE`,
  `PKG_*_PRESENT`, `MUTATED_*`, and APT SHA-256 digests) into
  `/var/lib/stoke/ownership.env` (never overwriting completed snapshots, and
  cleaning untouched manifests on zero-mutation failures) while reusing a
  pre-existing Docker Engine; `teardown.sh` reverses only kit-created resources
  (including partial installs), preserves unknown system resources by default
  unless `--force-legacy` is passed, preserves externally modified APT files,
  retains the manifest and exits `1` on failed mandatory reversals, and reports
  removed legacy packages with a restore command. Covered by `tests/test-ownership.sh`
  and `tests/test-teardown.sh`
- Wrapper read-only and split cache modes (`templates/build.sh`,
  `templates/build.ps1`): added `CACHE_MODE` (`rw` | `ro` | `off`),
  `CACHE_FROM_REF`, and `CACHE_TO_REF` (kept orthogonal to `PUSH`), plus
  `--build-arg` / `--secret` trace redaction, `.env` hints in `init-project.sh`,
  and concurrent default-branch writer notes in `ci/` templates (#45)
- Go template unit and native fuzz tests (`templates/go/main_test.go`:
  `TestParsePort` and `FuzzParsePort`), wired into `.github/workflows/ci.yml` (#48)
- CI: `ci-ok` aggregation job - one stable merge-gate check covering lint,
  secrets and the whole template matrix (matrix renames can't weaken the gate)
- CI: PSScriptAnalyzer lint for the PowerShell scripts (Write-Host excluded
  by design - colored console UI; settings in `PSScriptAnalyzerSettings.psd1`)

### Changed

- Hardened all shell scripts (`setup-engine.sh`, `setup-nerdctl.sh`, `protect-distro.sh`, `init-project.sh`, `doctor.sh`, `verify.sh`, `teardown.sh`), PowerShell scripts (`setup-wsl.ps1`, `windows-context.ps1`), build wrappers (`build.sh`, `build.ps1`), stack templates (`node-ts`, `rust`, `go`), and `cache-stack` compose configs
- Separated `setup/verify.sh` into step-specific functional smoke + output verification, base-image pre-pull + non-fatal timing characterization (`--runs`, `--skip-timing`, `min/median/max/spread`), and a negative-controlled loopback registry round trip with `RUN_ID`-scoped `EXIT`/`INT`/`TERM` cleanup and honest `LOCAL MECHANISM PASS` scope (#44)
- Documented the Buildx `docker-container` + `--driver-opt network=host` (or `containerd-snapshotter`) prerequisite across README, setup, cache, and FAQ docs
- Release workflow (`release.yml`) enforces a pre-release `verify` gate (including exact-commit green `ci-ok` check-run verification via `checks: read`, tag-to-commit identity, `sha256sum -c`, and published-release overwrite protection) and publishes atomically via `--draft` after build-provenance attestation; `docs/releasing*.md` now carry a revision-bound release evidence checklist and `GO / HOLD / PIVOT` decision gate (#47)
- Reconciled `SECURITY.md` (added direct private reporting URL, SLAs, threat model, and release verification commands), completed Contributor Covenant v2.1 Enforcement Guidelines in `CODE_OF_CONDUCT.md`, and updated repo/CI hygiene files
- Bumped pinned `rust:1-alpine` base digest in `templates/rust/Dockerfile` (#43)
- Bumped the digest-pinned `alpine` base from 3.24 to 3.25 in `templates/Dockerfile` and `templates/rust/Dockerfile` (#67)
- Aligned the `alpine` and `registry` pins in `setup/verify.sh` with `templates/` and `cache-stack/`, and added a contract test that keeps them equal, since Dependabot does not read that script (#80)

### Fixed

- Bumped `github/codeql-action` `init`, `analyze` and `upload-sarif` to 4.39.7 together and grouped them in `.github/dependabot.yml`; CodeQL rejects mixed versions, so the separate bumps could not pass (#73)
- Replaced unpinned `npm install -g pnpm@9.15.0` in `templates/node-ts/Dockerfile` with SHA-256-verified tarball installation (`PNPM_SHA256`, `sha256sum -c`), resolving OpenSSF Scorecard `PinnedDependenciesID` alert #19 (#48)
- Fixed `.env` precedence, input validation, and `--` arg handling in `templates/build.sh` and `templates/build.ps1`
- Fixed template healthchecks, graceful shutdown (`SIGTERM`/`SIGINT`), non-root numeric `USER`, and stale lockfiles
- Fixed EN/TR documentation drift, broken commands (`PUSH=1`, `/pnpm/store`, `sudo protect-distro.sh fix`), and evidence citations (`Resource Saver`, standalone CLI licensing)
- `windows-context.ps1`: context existence was checked via output truthiness
  of `docker context inspect ... 2>$null` - under `$ErrorActionPreference="Stop"`
  pwsh leaks native stderr into the captured output, so an ABSENT context read
  as "exists": the bridge never created it and `-Undo`'s e2e assertion
  false-positived (caught by the nightly windows-e2e). All context checks are
  now exit-code based (`*>$null` + `$LASTEXITCODE`); context creation failures
  throw; the e2e bridge step fails fast. Same-class `2>$null` captures in
  `setup-wsl.ps1` fixed too
- Windows bridge (`windows-context.ps1`): the drop-in used `-H fd`, which
  docker/cli parses as a TCP host - the real (non-DryRun) path never worked.
  Now `-H fd://`, and the nightly E2E exercises the real bridge + `-Undo`
- `teardown.sh --restore-wslconfig` looked in WSL `$HOME`; it now resolves
  `%USERPROFILE%` via WSL interop, where `setup-wsl.ps1` writes the backup
- `teardown.sh` now also reverses the windows-context bridge (kit-tcp.conf
  drop-in + Windows `kit-wsl` context), closing the "whole kit" reversal gap
- README/SECURITY: dry-run coverage and the loopback-TCP trust boundary are
  described as they actually are (no more "every script" / docker-group
  equivalence overclaims)
- Windows `build.ps1`: the default CACHE_REF collapsed to `127.0.0.1:5000/` -
  PowerShell parsed `$dir:buildcache` as a drive-qualified variable; now
  `${dir}:buildcache` (caught by the new analyzer lint)
- Executable bit on all shipped `.sh` scripts: a fresh clone can run
  `./setup/*.sh` / `./build.sh` as documented (CI now guards the bits)
- English README: one link caption was still Turkish
- gitleaks scan image is digest-pinned (was tag-only, unlike shellcheck)

## [1.1.0] - 2026-11-15

### Added

- Attested release pipeline: `v*` tags publish a source tarball + sha256
  checksums + in-toto build-provenance attestations (keyless, GitHub
  OIDC/Sigstore) - ritual in [docs/releasing.md](docs/releasing.md)
- dependency-review PR gate (fails on high-severity dependency changes)
- OpenSSF Scorecard workflow + README badge; least-privilege workflow
  tokens; digest-pinned shellcheck image
- CODEOWNERS, Discussions for Q&A, private vulnerability reporting,
  documented response expectations
- Nightly E2E triage SOP in CONTRIBUTING

### Fixed

- ci shellcheck invocation (the never-run workflow shipped a container
  pattern that could not resolve files inside the image)
- setup-engine.sh: apt lists refresh after adding the docker repo
  (caught by the first real windows-e2e run)
- node-ts template: pnpm via npm (Node >= 25 images dropped corepack)

## [1.0.0] - 2026-11-15

First public release.

### Added

- `setup/doctor.sh`: one-pass read-only health report (daemon, buildx,
  context, systemd, Desktop CLI shadowing, cache stack containers, mirror
  registration, disk usage). FAIL-grade problems exit 1; optional pieces
  warn. `setup-engine.sh` chains a best-effort protect-distro check.
- `setup/init-project.sh <stack> <name>`: project scaffolder - stack
  template + cache wrappers + project-scoped `.env`
  (`CACHE_REF=127.0.0.1:5000/<name>:buildcache`). Kit mutation policy
  applies (--dry-run / consent / --yes).
- Project-aware build wrappers: `build.sh`/`build.ps1` default
  `CACHE_REF` to `127.0.0.1:5000/<dir>:buildcache` (projects no longer
  share one "myapp" ref), read a allowlisted-literal `.env` layer
  (never eval'd), and pass extra buildx args through (`--` / `-ExtraArgs`).
- `setup/windows-context.ps1`: bridge the in-distro engine to Windows
  tools (loopback-only TCP listener + `kit-wsl` docker context, `-Undo`
  included); unblocks PowerShell CLI, VS Code Docker panel, Visual Studio.
- Kit-wide mutation policy (`setup/lib/common.sh`): every script supports
  `--dry-run`/`KIT_DRY_RUN=1` (preview, executes nothing) and
  `--yes`/`KIT_YES=1` (unattended); interactive runs print their plan and ask
  `[y/N]` before the first change
- WSL2 platform guard: all WSL-side scripts refuse WSL1 (with the conversion
  command) and non-WSL hosts; explicit `KIT_ALLOW_LINUX=1` override
- `setup/teardown.sh`: scripted, order-safe reversal of every kit mutation;
  `/var/lib/docker` and `.wslconfig` are only touched with explicit
  `--purge-data` / `--restore-wslconfig`; `wsl --unregister` deliberately not
  automated
- `tests/`: zero-dependency bash test harness; 71 unit tests covering the
  guard / dry-run / consent / teardown contracts, wired into CI
- CI: unit-test step, gitleaks full-history secret scan, `windows-e2e.yml`
  (nightly + on-demand real-WSL2 run on a Windows runner: setup -> verify ->
  teardown)

### Fixed

- `USER` unbound crash under `set -u` in minimal shells (SUDO_USER -> USER ->
  `id -un` fallback chain in all scripts)
- Dry-run notices were swallowed by call-site redirects (`> /dev/null`,
  `2>/dev/null || true`) — notices now go to fd 3
- SIGPIPE (rc 141) when piping into `kit_run ... tee` in dry-run mode; file
  writes use the herestring pattern (documented in the lib)

## [0.1.0] - 2026-11-05

Initial pre-public history.

### Added

- WSL2 + Docker Engine local setup (PowerShell + bash, no Docker Desktop):
  `setup/setup-wsl.ps1`, `setup/setup-engine.sh`, `.wslconfig.template`
- Optional lighter runtime: `setup/setup-nerdctl.sh` (containerd + nerdctl +
  BuildKit, sha256-pinned tarballs per architecture)
- Shared build cache: `templates/build.sh` / `build.ps1` wrapping
  `buildx --cache-from/to type=registry,mode=max` (local ⇄ CI warm each other)
- Local cache registry + Docker Hub pull-through mirror (`cache-stack/`, both
  healthchecked, digest-pinned)
- Stack templates with prod + dev targets, all CI-built and HTTP-smoked:
  `templates/node-ts/`, `templates/rust/`, `templates/go/`
- CI templates: GitHub Actions (registry + gha cache backends) and GitLab CI
- Distrowatch: `setup/protect-distro.sh` — detects and cleans Docker Desktop's
  WSL-integration injection; pins the default docker context to the kit engine
- Proof tooling: `setup/verify.sh` (cold/warm build timing + fresh-builder
  registry cache round trip) and `docs/evidence.md` with sourced claims +
  this kit's own measurements
- Bilingual docs (EN + TR): README, evidence, setup, cache guide, migration &
  coexistence, registry mirror, nerdctl variant, FAQ
- Repo CI (shellcheck, bash -n, YAML parse, link check, template build matrix
  with smoke) and Dependabot for pinned actions/images

### Notes

- Scripts perform system-level changes — review before running
  ([SECURITY.md](SECURITY.md))
- Docker Desktop can stay installed (idle or parallel) — see
  [docs/migration.md](docs/migration.md)

[Unreleased]: https://github.com/kefyusuf/stoke/compare/v1.1.0...HEAD
[1.1.0]: https://github.com/kefyusuf/stoke/compare/v1.0.0...v1.1.0
[1.0.0]: https://github.com/kefyusuf/stoke/compare/v0.1.0...v1.0.0
[0.1.0]: https://github.com/kefyusuf/stoke/releases/tag/v0.1.0
