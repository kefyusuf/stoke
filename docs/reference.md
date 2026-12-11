# CLI and Environment Variable Reference

Türkçe: [reference.tr.md](reference.tr.md)

Complete reference for stoke's Windows scripts, WSL2 scripts, build wrappers, exit codes, and environment variables.

## Common Policy & Shared Environment Variables

All system-mutating setup and teardown scripts follow the kit's mutation policy: show a concise plan, ask `[y/N]` before touching state, and support `--dry-run` / `--yes`.

| Variable | Applies to | Effect |
|---|---|---|
| `KIT_DRY_RUN=1` | Bash setup & teardown scripts | Equivalent to `--dry-run`: prints the planned steps and exits without modifying files, packages, or services. |
| `KIT_YES=1` | Bash setup & teardown scripts | Equivalent to `--yes`: skips the interactive `[y/N]` confirmation prompt for unattended automation. |
| `KIT_ALLOW_LINUX=1` | `setup-engine.sh`, `setup-nerdctl.sh`, `protect-distro.sh`, `doctor.sh`, `init-project.sh`, `verify.sh`, `teardown.sh` | Bypasses the WSL2 kernel check (`uname -r` matching `microsoft`) for testing on native Linux or CI runners. |
| `KIT_ALLOW_ROOT=1` | `setup-engine.sh`, `setup-nerdctl.sh`, `protect-distro.sh`, `teardown.sh` | Allows execution as `EUID=0` (e.g., CI or root automation); pair with `SUDO_USER=<user>` when installing Docker Engine or tearing down a specific user's group membership. |
| `NO_COLOR=1` | All bash scripts (`lib/common.sh`) | Disables ANSI color escape sequences (automatically disabled when stderr/stdout is not a TTY). |

---

## Windows PowerShell Scripts

### `setup/setup-wsl.ps1`

Windows-side bootstrap: installs/enables WSL2, installs the Ubuntu distro, writes `%UserProfile%\.wslconfig` (backing up any existing file with a timestamp), and restarts WSL when required.

**Syntax**

```powershell
./setup/setup-wsl.ps1 [-Distro <string>] [-MemoryGB <int>] [-Processors <int>] [-SwapGB <int>] [-WslConfigPath <string>] [-SkipWslConfig] [-DryRun] [-Yes]
```

| Parameter | Default | Constraints / Notes |
|---|---|---|
| `-Distro` | `Ubuntu-22.04` | Valid non-empty WSL distro name (e.g., `Ubuntu-24.04`). |
| `-MemoryGB` | `6` | Integer `1..512`; sets `memory=<N>GB` in `.wslconfig`. |
| `-Processors` | `4` | Integer `1..128`; sets `processors=<N>` in `.wslconfig`. |
| `-SwapGB` | `2` | Integer `0..256`; sets `swap=<N>GB` in `.wslconfig`. |
| `-WslConfigPath` | `$env:USERPROFILE\.wslconfig` | Non-empty target path for `.wslconfig`. |
| `-SkipWslConfig` | `$false` | Switch; skips writing `.wslconfig`. |
| `-DryRun` | `$false` | Switch; previews changes and runs **without** Administrator elevation. |
| `-Yes` | `$false` | Switch; skips the interactive `[y/N]` consent prompt. |

**Notes**
- Requires PowerShell `5.1+` and Administrator privileges (except with `-DryRun`).
- On first-time WSL installation that requires a Windows reboot, returns cleanly after printing reboot instructions.

### `setup/windows-context.ps1`

Opt-in bridge that exposes the WSL2 Docker Engine to Windows-native tools (`docker.exe`, VS Code Docker panel, Visual Studio) by adding `-H tcp://127.0.0.1:2375` via a systemd drop-in (`/etc/systemd/system/docker.service.d/kit-tcp.conf`) and creating a Windows `kit-wsl` Docker CLI context.

> ⚠️ **Security warning:** Loopback port `127.0.0.1:2375` has **no TLS or authentication**. Any process that can reach loopback on this machine (including Windows processes via WSL localhost forwarding) gets full **root-equivalent** daemon access—broader than per-user `docker` group membership. Prefer in-WSL `docker` or your IDE's WSL Remote extension when Windows-native CLI access is unnecessary. Never bind `0.0.0.0` or forward this port off-host.
>
> **Standalone CLI licensing note:** Using `windows-context.ps1` does not require Docker Desktop. Commercial organizations above Docker Desktop's free threshold (250+ employees or $10M+ annual revenue) should install the standalone open-source `docker.exe` CLI binary rather than reusing a binary bundled with Docker Desktop.

**Syntax**

```powershell
# Create bridge + kit-wsl context
./setup/windows-context.ps1 [-Distro <string>] [-SetDefault] [-DryRun] [-Yes]

# Reverse everything (remove drop-in, restart docker, remove kit-wsl context)
./setup/windows-context.ps1 -Undo [-Distro <string>] [-DryRun] [-Yes]
```

| Parameter | Default | Constraints / Notes |
|---|---|---|
| `-Distro` | `Ubuntu-22.04` | Regex validated: `^[A-Za-z0-9][A-Za-z0-9._-]*$`. |
| `-SetDefault` | `$false` | `Bridge` parameter set only; runs `docker context use kit-wsl`. |
| `-Undo` | `$false` | `Undo` parameter set only; reverses the drop-in and context. |
| `-DryRun` | `$false` | Previews changes without invoking mutating WSL/Docker commands. |
| `-Yes` | `$false` | Skips the `[y/N]` confirmation prompt. |

---

## WSL2 Setup, Guard, Diagnostics & Lifecycle Scripts

### `setup/setup-engine.sh`

Installs Docker Engine CE, `docker-buildx-plugin`, and `docker-compose-plugin` inside Ubuntu/Debian WSL2 using Docker's official APT repository (signing key verified by exact fingerprint `9DC858229FC7DD38854AE2D88D81803C0EBFCD88`), enables `systemd` in `/etc/wsl.conf` if needed, adds the user to the `docker` group, and atomically records pre-existing per-resource state plus mutation progress (`SETUP_STATE=in_progress|partial|completed`, `MUTATED_*`, and APT file SHA-256 digests) in `/var/lib/stoke/ownership.env` so `teardown.sh` reverses only what this script actually created (including partial-install recovery).

```bash
./setup/setup-engine.sh [--dry-run] [--yes] [-h|--help]
```

- **Exit codes**: `0` success/dry-run/help; `1` precondition failure (not WSL2 without `KIT_ALLOW_LINUX=1`, non-Debian/Ubuntu, or root without `KIT_ALLOW_ROOT=1`); `2` unknown flag or aborted consent.

### `setup/setup-nerdctl.sh`

Optional lighter alternative (`containerd` + `nerdctl` + `buildkitd` + CNI plugins) without Docker Engine. See [nerdctl-variant.md](nerdctl-variant.md).

```bash
./setup/setup-nerdctl.sh [--dry-run] [--yes] [--allow-unverified] [-h|--help]
```

| Flag / Variable | Notes |
|---|---|
| `--allow-unverified` / `KIT_ALLOW_UNVERIFIED=1` | Allows overriding `*_VERSION` without matching `*_SHA256` (insecure; warns). Otherwise fail-closed. |
| `NERDCTL_VERSION`, `BUILDKIT_VERSION`, `CNI_VERSION` | Default pinned versions (`v2.0.3`, `v0.17.3`, `v1.5.1`). |
| `NERDCTL_SHA256`, `BUILDKIT_SHA256`, `CNI_SHA256` | Required SHA-256 checksums whenever overriding a version without `--allow-unverified`. |

### `setup/protect-distro.sh`

Detects or cleans up Docker Desktop's WSL2 CLI/socket shadowing inside the distro (see [migration.md](migration.md)).

```bash
./setup/protect-distro.sh [check|fix] [--dry-run] [--yes] [-h|--help]
```

- `check` (default, read-only): returns `0` if clean, `1` if Docker Desktop symlinks/config/systemd artifacts exist.
- `fix`: requires root (`sudo`) for live runs; `--dry-run` works unprivileged. Removes Desktop symlinks, `~/.docker` context override (if pointing at Desktop), and stops any conflicting Desktop unit, exiting non-zero if artifacts still remain.
- `exit 2` on invalid action or unknown option.

### `setup/doctor.sh`

Read-only daily health report (never mutates, never prompts).

```bash
./setup/doctor.sh [-h|--help]
```

| Env / Output | Meaning |
|---|---|
| `KIT_DOCKER_CLI_PATH` | Optional override path to the `docker` CLI binary (useful for testing). |
| `OK` / `INFO` / `WARN` / `FAIL` | Prints section checks for daemon, `buildx`, active context, `systemd`, Desktop shadowing, cache registry, hub mirror, and disk usage. |
| **Exit codes** | `0` no blocking failures (`WARN` allowed); `1` one or more `FAIL` checks; `2` unknown flag. |

### `setup/init-project.sh`

Scaffolds a new project directory from `templates/<stack>/`, copies `templates/build.sh` + `templates/build.ps1`, and writes a project-scoped `.env` (`CACHE_REF=127.0.0.1:5000/<name>:buildcache`).

```bash
./setup/init-project.sh [--dry-run] [--yes] [-h|--help] [--] <stack> <name> [target-dir]
```

| Argument | Constraints |
|---|---|
| `<stack>` | One of `rust`, `go`, `node-ts`. |
| `<name>` | Lowercase OCI-safe project name: 2+ chars matching `^[a-z0-9][a-z0-9._-]*[a-z0-9]$` (or single `[a-z0-9]`). |
| `[target-dir]` | Defaults to `./<name>`. Refuses paths on `/mnt/*` (9P filesystem penalty) and refuses non-empty target directories. |

### `setup/verify.sh`

Live local verification (pulls pinned images if absent, builds disposable images, runs a temporary loopback `registry:3` and disposable Buildx builders, and removes only invocation-created objects on exit/interrupt): verifies functional step-specific cache hits + output correctness, characterizes cold vs repeated warm timing (non-fatal on noise), and runs a cross-builder loopback registry round trip against a no-import negative control (`LOCAL MECHANISM PASS`; remote registries and cross-machine CI runners require separate qualification).

```bash
./setup/verify.sh [--runs <N>] [--skip-timing] [--builder <name>] [-h|--help]
```

| Flag / Variable | Notes |
|---|---|
| `--runs <N>` / `KIT_VERIFY_RUNS` | Warm timing iterations (`1..20`; default `3`). |
| `--skip-timing` / `KIT_VERIFY_SKIP_TIMING=1` | Skip timing characterization (runs functional smoke + registry round trip only). |
| `--builder <name>` / `KIT_VERIFY_BUILDER` | Optional pre-existing Buildx builder for Check 1/2 (never removed by cleanup). |
| `KIT_VERIFY_PORT` | Throwaway loopback registry port (`1..65535`; defaults to a random port). |
| `KIT_ALLOW_LINUX=1` | Allows running on non-WSL2 hosts (e.g., native Linux or macOS/Windows with Docker Desktop). |

### `setup/teardown.sh`

Reverses what `setup-engine.sh` and `windows-context.ps1` installed in reverse-safe order, respecting `/var/lib/stoke/ownership.env` (v1/v2) per resource (including partial installs). Unknown/missing ownership preserves system packages, groups, and services by default (cleaning only kit-namespaced resources) unless `--force-legacy` is passed; externally modified APT files are preserved; failed mandatory reversals retain the manifest for recovery and exit `1` without claiming completion.

```bash
./setup/teardown.sh [--dry-run] [--yes] [--purge-data] [--restore-wslconfig] [--force-legacy] [-h|--help]
```

| Flag | Default | Effect |
|---|---|---|
| `--purge-data` | off | Also deletes Docker data root (`/var/lib/docker`). Without this flag, image/volume data is preserved. |
| `--restore-wslconfig` | off | Restores the newest `%USERPROFILE%\.wslconfig.bak.*` backup created by `setup-wsl.ps1`. |
| `--force-legacy` | off | Opts in to full package/group/service reversal when `/var/lib/stoke/ownership.env` is absent or corrupt. |

---

## Build Wrappers (`templates/build.sh` & `templates/build.ps1`)

Both wrappers configure BuildKit registry caching via `CACHE_MODE` (`rw` | `ro` | `off`), `CACHE_FROM_REF`, and `CACHE_TO_REF`, independently of image `PUSH` (`0` = `--load`, `1` = `--push`). Printed `+ docker buildx ...` command traces redact `--build-arg` and `--secret` values while forwarding all arguments verbatim to `docker buildx`.

**Configuration precedence**
- `build.sh`: `explicit environment variable` > `.env` (allowlisted keys only, literal values, never `eval`'d) > `defaults`.
- `build.ps1`: `explicit PowerShell parameter` > `explicit environment variable` > `.env` > `defaults`.

| Key / Env Var | PS1 Parameter | Default | Validation / Notes |
|---|---|---|---|
| `CACHE_REF` | `-CacheRef` | `127.0.0.1:5000/<dir>:buildcache` | Lowercased sanitized dir slug; no commas or whitespace (embedded in BuildKit comma-separated CSV flags). |
| `CACHE_MODE` | `-CacheMode` | `rw` | `rw` (import + export `mode=max`), `ro` (import-only; rejects `CACHE_TO_REF`), or `off` (no cache flags; rejects `CACHE_FROM_REF`/`CACHE_TO_REF`). |
| `CACHE_FROM_REF` | `-CacheFromRef` | `CACHE_REF` | Optional import ref override (`rw`/`ro`); same plain OCI ref validation. |
| `CACHE_TO_REF` | `-CacheToRef` | `CACHE_REF` | Optional export ref override (`rw` only; never inherits `CACHE_FROM_REF`). |
| `IMAGE` | `-Image` | *(unset)* | Optional target image tag (`-t "$IMAGE"`). **Required when `PUSH=1`**. |
| `PUSH` | `-Push` | `0` | Must be `0` or `1`. `1` adds `--push`; `0` adds `--load` (independent of `CACHE_MODE`). |
| `DOCKERFILE` | `-Dockerfile` | `Dockerfile` | Must not start with `-`. |
| `CONTEXT` | `-Context` | `.` | Must not start with `-`. |

**Extra Buildx Arguments**
- `build.sh`: must follow `--`, e.g., `./build.sh -- --target prod --platform linux/amd64`. Arguments without `--` fail with exit `2`.
- `build.ps1`: pass via `-ExtraArgs`, e.g., `./build.ps1 -ExtraArgs '--target','prod'`.
