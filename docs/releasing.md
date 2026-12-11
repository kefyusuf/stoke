# Releasing stoke

Türkçe: [releasing.tr.md](releasing.tr.md)

The release pipeline is automated: pushing a `v*` tag on `main` runs a pre-release
`verify` gate (`main` ancestry, **exact-commit green `ci-ok` check-run**, shell script
exec bits, `bash -n`, and `tests/run-tests.sh`), checks tag-to-commit identity, builds a
deterministic `git archive` source tarball, verifies its SHA-256 checksum, generates
**build-provenance attestations** (in-toto, signed by GitHub's Sigstore-backed OIDC
identity — no personal key to manage, no secrets in CI), refuses to overwrite any
existing published release, uploads all assets (including `.intoto.jsonl`) to a `--draft`
GitHub Release, and atomically publishes it once all checks and uploads succeed.

> **Important scope distinction:** A release attestation proves **archive provenance and
> tag-to-source integrity** for the exact tag commit; it does *not* by itself prove that
> every real Windows/WSL2 runtime scenario passed on that exact revision unless recorded
> in the checklist below.

## Revision-Bound Release Evidence Checklist

Before pushing a new `vX.Y.Z` tag, verify and record the exact target commit SHA (`<TAG_SHA>`) across these separate evidence layers (never infer exact-commit runtime support from `main` ancestry alone):

| Layer | Exact-commit or separate evidence | Required gate / reuse policy | Status for candidate `<TAG_SHA>` |
|---|---|---|---|
| 1. Archive integrity & provenance | Exact tag commit (`release.yml`) | Tag-to-commit check + `git archive` + `sha256sum -c` + `attest-build-provenance` | Automated on tag push |
| 2. Normal CI matrix (`ci-ok`, `CodeQL`, `dependency-review`) | Exact tag commit (`<TAG_SHA>`) | Reuse existing green CI run for `<TAG_SHA>` (verified by `release.yml` via check-runs API — no duplicated matrix) | Record run URL / `MISSING` |
| 3. Real Windows/WSL2 E2E (`windows-e2e.yml`) | Revision-tagged runtime evidence | Latest scheduled/manual green run on `Ubuntu-22.04` & `Ubuntu-24.04` (record run ID, SHA, date) | Record run ID & SHA / `MISSING` |
| 4. Independent consumer walkthrough | Bounded disposable host test | Clean install → local + shared cache → teardown reversal on independent Windows/WSL2 | Record date & outcome / `MISSING` |
| 5. Unresolved backlog & caveats | Tracked issues / security boundaries | Explicitly accept or resolve open P1/P2 findings, remote-registry qualification limits, and Scorecard non-code items | Review open issues before tagging |

### Supported stack versions (matrix snapshot)

- **Node.js / TypeScript:** `node:26-alpine` (digest-pinned), TypeScript `7.x`, `pnpm@9.15.0` (SHA-256-verified tarball)
- **Go:** `golang:1-alpine` (digest-pinned), Go `1.24+` (`scratch` prod stage)
- **Rust:** `rust:1-alpine` (digest-pinned), `alpine:3.24` prod stage
- **Cache stack:** `registry:3` (digest-pinned), read-only proxy mirror (`127.0.0.1:5001`) + local cache registry (`127.0.0.1:5000`)

## Release Readiness Decision Gate (`GO / HOLD / PIVOT`)

Maintainers decide **GO**, **HOLD**, or **PIVOT** before cutting a tag based on evidence — never release without checking:

- **GO:** Exact `<TAG_SHA>` has green `ci-ok`, `CodeQL`, and `dependency-review`; recent `windows-e2e.yml` passed on the target revision (or unchanged setup scripts with explicit revision note); bounded disposable independent Windows/WSL2 consumer walkthrough (install → cache → teardown) passed; open P1 issues resolved or explicitly accepted.
- **HOLD:** Any exact-commit CI failure, missing independent consumer walkthrough for setup/teardown/cache changes, or unaccepted P1 contract gap.
- **PIVOT:** Prioritize fixing installation, cache isolation, or reversal gaps and completing the bounded Windows/WSL2 consumer walkthrough ahead of adding any new language templates or runtime managers.

## The ritual (maintainer, ~10 minutes)

1. **Checklist & CHANGELOG**: complete the revision-bound evidence checklist above, move `[Unreleased]` to `[X.Y.Z] - today` in `CHANGELOG.md`, add the `[X.Y.Z]: .../releases/tag/vX.Y.Z` link line, commit via PR to `main`, and wait for green `ci-ok` on the exact release commit.
2. **Tag and push**:
   ```bash
   git tag vX.Y.Z <TAG_SHA>
   git push origin vX.Y.Z
   ```
3. **Watch**: `gh run watch` on the `release` workflow. After the `verify` gate
   passes, it builds the assets, creates a draft release, and publishes it with:
   - `stoke-X.Y.Z.tar.gz` (source tarball)
   - `stoke-X.Y.Z.tar.gz.sha256`
   - `attestation.intoto.jsonl` (build provenance)
   - auto-generated notes (`--generate-notes`; optionally edit the release notes afterward to include the curated section from `CHANGELOG.md`)
4. **Consumer verification (sanity-check locally)**:
   ```bash
   gh release download vX.Y.Z -R kefyusuf/stoke -p "*.tar.gz" -p "*.sha256" -p "*.intoto.jsonl"
   sha256sum -c stoke-X.Y.Z.tar.gz.sha256
   gh attestation verify stoke-X.Y.Z.tar.gz -R kefyusuf/stoke
   ```

## Recovering from an incomplete draft publication

If `release.yml` fails after creating a `--draft` release (before `--draft=false`):

1. Inspect the release state first — **never force-push or overwrite an already-published tag**:
   ```bash
   gh release view vX.Y.Z -R kefyusuf/stoke --json isDraft,tagName,assets
   ```
2. If `isDraft` is `true` and the underlying commit is good, either re-run the failed workflow job (`gh run rerun <run-id> --failed`, since `release.yml` automatically deletes an existing draft before recreating it) or delete the unpublished draft (`gh release delete vX.Y.Z -R kefyusuf/stoke --yes`) and re-run.
3. If the tag itself pointed to a broken commit and was **published**, never rewrite the tag — fix on `main` and cut a new patch tag (`vX.Y.(Z+1)`).

## Version discipline

Semver-ish: the kit is scripts + templates, so **breaking = a template or
setup contract change** (a flag renamed, a default changed, a cache-ref
format altered). Additions of new scripts/docs are minor. Fixes are patch.

## Optional hardening: a personally signed tag

The attestations above cover *artifacts*. If you also want the *tag itself*
personally signed (defense against repo compromise, not just provenance):

```bash
# one-time: an SSH signing key is the least-setup option
git config --global gpg.format ssh
git config --global user.signingkey ~/.ssh/id_ed25519.pub
# register the public key at github.com -> Settings -> SSH keys -> "Signing key"

git tag -s vX.Y.Z          # actually signs (SSH: -s uses user.signingkey)
git push origin vX.Y.Z     # push the new signed tag cleanly
```

Establish the habit from the next release on; never rewrite or force-push already
published tags (cut a new patch tag such as `vX.Y.(Z+1)` if a tag needs correction).

## What Scorecard sees

- `Signed-Releases`: satisfied by the `.intoto.jsonl` bundle on the release
- `Binary-Artifacts`: stays clean - only tarballs/checksums are attached,
  never built binaries
