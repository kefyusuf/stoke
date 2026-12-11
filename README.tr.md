# stoke

> Windows için hafif konteyner kurulumu: Docker Desktop olmadan **WSL2 içinde Docker Engine** + yerel build'ler ile CI build'lerinin ortak kullandığı **paylaşımlı BuildKit katman cache'i**.

English README: [README.md](README.md)

[![License: MIT](https://img.shields.io/badge/License-MIT-blue.svg)](LICENSE)
[![ci](https://github.com/kefyusuf/stoke/actions/workflows/ci.yml/badge.svg)](https://github.com/kefyusuf/stoke/actions/workflows/ci.yml)
[![CodeQL](https://github.com/kefyusuf/stoke/actions/workflows/codeql.yml/badge.svg)](https://github.com/kefyusuf/stoke/actions/workflows/codeql.yml)
[![OpenSSF Scorecard](https://api.scorecard.dev/projects/github.com/kefyusuf/stoke/badge)](https://scorecard.dev/viewer/?uri=github.com/kefyusuf/stoke)

> ⚠️ **Çalıştırmadan önce okuyun.** Bu scriptler sistem düzeyinde değişiklik yapar
> (Windows özellikleri, WSL içi apt/systemd, root sahipli dosyalar). Amaçlanan akış
> oku-sonra-koştur — her scriptin neye dokunduğu: [SECURITY.md](SECURITY.md).
> Güvenlik ağı hazır: her kurulum, koruma, iskelet ve kaldırma scriptinde `--dry-run`
> var (önizleme, hiçbir şey değiştirmez), ilk değişiklikten önce planı gösterip
> `[y/N]` sorar ve `setup/teardown.sh` Docker Engine, `cache-stack` ve Windows
> köprüsünü sahiplik-duyarlı sırayla geri alır (`/var/lib/docker`, `.wslconfig`,
> Windows WSL özellikleri/distroları ve `setup-nerdctl.sh` ise opt-in veya manuel kalır).
> (`verify.sh` canlı bir yerel doğrulama scriptidir — geçici imajlar çeker/derler, geçici loopback registry ve builder'lar başlatır, çıkışta/kesintide yalnızca kendi oluşturduğu nesneleri temizler.)

## Neden

| Sorun | Bu kit |
|---|---|
| Docker Desktop, Resource Saver veya aktif VM sınırı olmadan boşta ~2–3 GB RAM tutabilir ve GUI arka plan servisleri çalıştırır | WSL2 içinde düz Docker Engine çalıştır — topluluk ölçümlerinde kaynak kullanımı yaklaşık **yarıya iniyor**, `.wslconfig` VM'e resmi üst sınır koyar ve Desktop arka plan servisleri çalışmaz |
| `/mnt/c` üzerinden build ~5x yavaş (9P dosya sistemi sınırı) | Kaynakları WSL2 ext4 dosya sisteminde tut — neredeyse native Linux I/O |
| CI her koşuda soğuk cache ile başlar | CI'nin eriştiği bir registry üzerinden paylaşılan tek BuildKit cache ref'i (`type=registry, mode=max`): **CI ana dalı `:buildcache`'i ısıtır; PR'lar ve geliştiriciler cache'i zehirlemeden güvenle okur** |
| Base image'lar her makinede yeniden indirilir | Opsiyonel loopback pull-through mirror (`127.0.0.1:5001`) Docker Hub pull'larını bu host için önbellekler (ekip geneli için [docs/registry-mirror.tr.md](docs/registry-mirror.tr.md)) |
| Docker Desktop 250+ çalışan veya 10M$+ ciroya lisans ister | Docker Engine Apache-2.0 — lisans derdi yok |

Tüm iddiaların kaynakları: [docs/evidence.tr.md](docs/evidence.tr.md)

## Kanıt — kaydedilmiş çıktılar (tarihsel tek-makine ölçümü, 2026-11-04)

<details>
<summary>Tek makinede tarihsel verify.sh koşusu (WSL motoru, 2026-11-04; soğuk build base-imaj çekmeyi içeriyordu)</summary>

```text
  PASS  warm build: 1308 ms
  PASS  layer cache speedup: 7x (warm < cold)
  PASS  builder A exported cache to the registry (mode=max)
  PASS  builder B (fresh, empty store) hit CACHED layers via --cache-from registry
  PASS  => cross-machine cache reuse (local <-> CI) works on this machine

  ALL CHECKS PASSED - this machine is cache-ready.
```

> Not: güncel `setup/verify.sh` base imajı önceden çeker, adım-bazlı işlevsel cache isabeti + çıktı doğrulamasını zamanlama karakterizasyonundan ayırır, içe aktarmasız negatif kontrol koşar ve `LOCAL MECHANISM PASS` raporlar (uzak registry ve makineler-arası CI ayrıca doğrulanmalıdır).
</details>

<details>
<summary>Üç şablonun tamamı: build edildi ve smoke testi geçti (prod konteynerleri HTTP)</summary>

```text
--- node-ts prod: {"ok":true,"stack":"node-ts","time":"2026-11-04T16:54:16.714Z"}
--- rust  prod:   {"ok":true,"stack":"rust","epoch":1793812091}
--- go    prod:   {"ok":true,"stack":"go","time":"2026-11-04T17:08:23Z"}
```
</details>

## Mimari

```mermaid
flowchart LR
    subgraph Windows["Windows host"]
        WSL["WSL2 utility VM<br/>(.wslconfig RAM/CPU sınırı)"]
    end
    subgraph WSL2["WSL2 distro (ext4)"]
        SRC["~/work — proje kaynakları"]
        DE["Docker Engine + BuildKit"]
    end
    LREG[("Yerel cache registry<br/>(127.0.0.1:5000 — sadece bu host)")]
    SREG[("Paylaşımlı CI registry<br/>(GHCR / GitLab — HTTPS)")]
    CI["CI runner'ları<br/>(GH Actions / GitLab)"]
    MIR["Pull-through mirror<br/>(127.0.0.1:5001 — sadece bu host)"]
    DE <-->|"yerel test"| LREG
    DE <-->|"cache-from / pull"| SREG
    CI <-->|"cache-from / cache-to"| SREG
    DE -->|"base image'lar"| MIR --> HUB["Docker Hub"]
    SRC --- DE
```

Yerel duman testleri için `./build.sh` varsayılan olarak `127.0.0.1:5000/<app>:buildcache` adresini kullanır (yalnızca bu makinede loopback; CI runner'ları `127.0.0.1`'e erişemez). **Yerel ⇄ CI** paylaşımı için CI'nin erişebildiği HTTPS registry ref'ini `CACHE_MODE=ro CACHE_FROM_REF=<uzak-ref>` ile salt-okunur tüket (veya `CACHE_FROM_REF` ile uzaktan okuyup `CACHE_TO_REF`'i yerel `127.0.0.1:5000` üzerinde tut) ve paylaşılan `:buildcache` tag'ini CI ana dalının tazelemesini sağla (bkz. [docs/cache-guide.tr.md](docs/cache-guide.tr.md)). Aynı şekilde, paketteki registry mirror (`127.0.0.1:5001`) Docker Hub base image'larını **yalnızca bu host için** önbellekler; ekip genelinde paylaşım için TLS açık bir LAN sunucusu veya Harbor proxy cache gerekir ([docs/registry-mirror.tr.md](docs/registry-mirror.tr.md)).

## Hızlı Kurulum

Ön koşullar: Windows 10 21H2+ veya Windows 11, yönetici PowerShell, ~10 GB disk.

1. **Windows tarafı** (yönetici PowerShell, repo kökünde):
   ```powershell
   ./setup/setup-wsl.ps1            # WSL2 + Ubuntu-22.04 kurar (veya -Distro Ubuntu-24.04), .wslconfig yazar, WSL'ı yeniden başlatır
   ```
   Script çalıştırma politikası engellerse:
   `powershell -ExecutionPolicy Bypass -File setup\setup-wsl.ps1`.
2. **WSL içinde** (distro terminalini aç):
   ```bash
   mkdir -p ~/work && cd ~/work                        # ext4, /mnt/c DEĞİL
   git clone https://github.com/kefyusuf/stoke.git && cd stoke
   ./setup/setup-engine.sh                             # docker-ce + buildx + compose plugin
   # önce planı gösterir, [y/N] sorar (--dry-run önizleme, --yes soru yok);
   # docker grubunun etkili olması için çık-gir yap (veya `newgrp docker`)
   ```
3. **Opsiyonel yerel cache registry'si + Buildx builder** (TLS gerektirmez — `127.0.0.0/8` varsayılan olarak insecure):
   ```bash
   docker compose -f cache-stack/docker-compose.registry.yml up -d
   docker buildx create --name kit --driver docker-container --driver-opt network=host --use --bootstrap
   ```
   Neden builder? Docker Engine'in varsayılan `docker` sürücüsü `--cache-to type=registry,mode=max` bayrağını reddeder; bunun için `--driver-opt network=host` ile bir `docker-container` builder oluşturman gerekir (`127.0.0.1:5000`'a erişebilmesi için) ya da `/etc/docker/daemon.json` içinde `"features": { "containerd-snapshotter": true }` açmalısın ([docs/setup-wsl2.tr.md](docs/setup-wsl2.tr.md#6-registry-cache-i%C3%A7in-buildx-builder)).
4. **Cache ile build**: tek komutla proje iskeleti (stack şablonu + build sarmalayıcıları + proje-özel `.env`):
   ```bash
   ./setup/init-project.sh rust myapp    # stack'ler: rust | go | node-ts
   cd myapp && ./build.sh                # CACHE_REF zaten .env'de
   ./build.sh -- --target prod           # ek buildx argümanları '--' sonrası (build.ps1: -ExtraArgs '--target','prod')
   CACHE_MODE=ro CACHE_FROM_REF=ghcr.io/org/myapp:buildcache ./build.sh # paylaşımlı CI cache'ini salt-okunur tüket
   ```
   ya da `templates/Dockerfile` + `templates/build.sh`'i elle kopyala.
5. **Çalıştığını kanıtla**:
   ```bash
   ./setup/verify.sh      # adım-bazlı cache duman testi, medyan/yayılım zamanlama istatistikleri ve negatif kontrollü loopback registry döngüsü
   ```
6. **Sonra çıkmak ister misin?** Kit kendini geri alır:
   ```bash
   ./setup/teardown.sh --dry-run   # geri alma planını önizle, hiçbir şey değişmez
   ./setup/teardown.sh             # konteynerler -> context -> servisler -> grup -> paketler -> repo dosyaları
   ```
   Önceden var olan, dışarıdan değiştirilmiş ve sahipliği bilinmeyen sistem kaynakları varsayılan olarak korunur (eski kurulumlar için `--force-legacy`); `/var/lib/docker` ve `.wslconfig`'e yalnızca açıkça `--purge-data` /
   `--restore-wslconfig` verirsen dokunur.

CI tarafı için aynı `CACHE_REF` değerini pipeline'a bağla — hazır şablonlar [`ci/`](ci/) klasöründe.

## Günlük kullanım

| Komut | Ne yapar |
|---|---|
| `./setup/doctor.sh` | Tek geçişlik salt-okunur sağlık raporu: daemon, buildx, context, systemd, Desktop CLI gölgesi, cache stack, mirror kaydı, disk |
| `./setup/init-project.sh <stack> <ad>` | Proje iskeleti: stack şablonu + sarmalayıcılar + proje-özel `.env` (`rust \| go \| node-ts`) |
| `./setup/windows-context.ps1` | Windows araçları için opt-in loopback köprüsü (`127.0.0.1:2375`); hosttaki/WSL'deki tüm işlemler için **kimlik doğrulamasız ve root eşdeğer** — gerekmedikçe WSL içi Docker veya IDE WSL Remote tercih et (`-Undo` geri alır) |
| `./setup/verify.sh` | Canlı yerel kontrol: adım-bazlı cache duman testi, zamanlama karakterizasyonu (medyan/yayılım) ve negatif kontrollü loopback registry döngüsü |
| `./setup/protect-distro.sh check` | Desktop paralel çalışırken CLI/soket sahibi kim? |
| `./setup/teardown.sh --dry-run` | Tam kaldırmanın önizlemesi; uygulamak için flag'siz çalıştır |

> **Docker Desktop kalsın mı?** Kaldırmak zorunda değilsin. Kurulu-ama-kapalı veya tam
> paralel ikisi de çalışır — kontrol listesi, port kuralları ve geri dönüş:
> [docs/migration.tr.md](docs/migration.tr.md).

## Güvenlik ve Kalite Garantileri

- **Tedarik zinciri bütünlüğü ve revizyona bağlı sürümler:** Docker APT imza anahtarı parmak izi doğrulaması (`setup-engine.sh`), fail-closed mimari bazlı SHA-256 tarball doğrulaması (`setup-nerdctl.sh`), SHA-256 doğrulamalı `pnpm@9.15.0` tarball'ı (`templates/node-ts/Dockerfile`), digest sabitli konteyner imajları (`@sha256:...`), commit-SHA sabitli GitHub Actions ve tam-commit CI kapılı release hattıyla anahtarsız Sigstore OIDC arşiv provenance attestation'ları (`gh attestation verify`; çalışma zamanı destek matrisi kontrolleri için bkz. [SECURITY.md](SECURITY.md) & [docs/releasing.tr.md](docs/releasing.tr.md)).
- **Sertleştirilmiş şablonlar ve cache stack:** Root-olmayan sayısal `USER` (`1000:1000` / `65534:65534`), `SIGTERM`/`SIGINT` ile düzgün kapanma, `/healthz` uçları, HTTP zaman aşımları, CIS uyumlu Compose varsayılanları (`read_only`, `cap_drop: ALL`, `no-new-privileges`, `pids_limit`, kaynak/log sınırları) ve çöp toplamalı `registry:3` + salt-okunur proxy mirror.
- **CI'da otomatik doğrulama:** 19 Bash sözleşme test seti + Pester v5 PowerShell testleri (`tests/powershell/`), `go test` (`TestParsePort` + yerleşik Go fuzz testi `FuzzParsePort`), `shellcheck`, `PSScriptAnalyzer`, `hadolint`, `actionlint`, `yamllint`, `docker compose config`, `gitleaks`, `CodeQL`, `dependency-review`, prod/dev şablon HTTP duman testleri ve `Ubuntu-22.04` / `Ubuntu-24.04` üzerinde gecelik gerçek WSL2 E2E testleri.

## Repo haritası

| Yol | Amaç |
|---|---|
| `setup/setup-wsl.ps1` | Windows tarafı: WSL2, distro, `.wslconfig` |
| `setup/.wslconfig.template` | Yorumlu RAM/CPU/swap sınırları |
| `setup/lib/common.sh` | Ortak bash yardımcıları: renkler, non-TTY uyumu, mutasyon politikası (`--dry-run` / `--yes`), WSL2 kontrolü |
| `setup/setup-engine.sh` | WSL içi Docker Engine + buildx + compose kurulumu (mevcut motoru yeniden kullanır; kaynak bazlı sahiplik ve mutasyon ilerlemesi tutar) |
| `setup/setup-nerdctl.sh` | Opsiyonel daha hafif varyant: containerd + nerdctl |
| `setup/protect-distro.sh` | Docker Desktop CLI/soket gölgelemesine karşı koruma (`check` ve `fix`) |
| `setup/verify.sh` | Canlı yerel doğrulama: adım-bazlı cache duman testi, zamanlama istatistikleri (medyan/yayılım) ve negatif kontrollü loopback registry döngüsü |
| `setup/doctor.sh` | Günlük salt-okunur sağlık raporu (FAIL/WARN/INFO satırları) |
| `setup/init-project.sh` | Proje iskeletleyici: stack şablonu + sarmalayıcılar + proje-özel `.env` |
| `setup/windows-context.ps1` | Kit motoruna opt-in Windows erişimi (kimlik doğrulamasız loopback TCP `127.0.0.1:2375`, yerel işlemler için root eşdeğer; `-Undo` geri alır) |
| `setup/teardown.sh` | Kit mutasyonlarını güvenli sırayla geri alır; önceden var olan, dışarıdan değişmiş ve sahipliği bilinmeyen kaynakları varsayılan olarak korur (eski kurulumlar için `--force-legacy`; veri/config silme opt-in) |
| `cache-stack/` | `registry:3` (digest sabitli, read-only sertleştirilmiş, GC açık) + pull-through mirror (yalnızca `127.0.0.1`) |
| `templates/` | Genel multi-stage Dockerfile + cache uyumlu build sarmalayıcıları (`CACHE_MODE=rw\|ro\|off`, ayrık `CACHE_FROM_REF`/`CACHE_TO_REF`, `--build-arg`/`--secret` çıktı maskelemesi) |
| `templates/node-ts/` | Çalışan Node 26 + TypeScript 7 örneği: prod + dev target'lar, SHA-256 doğrulamalı `pnpm@9.15.0` tarball'ı, `/pnpm/store` cache mount, `/healthz`, düzgün kapanma, `USER 1000:1000`, CIS sertleştirilmiş compose |
| `templates/rust/` | Çalışan Rust örneği: dummy-crate deps katmanı, `sharing=locked` cargo registry/git mount'ları, musl statik binary, `ctrlc` kapanma, `/healthz`, `USER 65534:65534`, CIS sertleştirilmiş compose |
| `templates/go/` | Çalışan Go örneği: `deps`-katmanı modül önbelleği + `GOCACHE` mount, `TARGETOS`/`TARGETARCH`, `scratch` prod imajı, `/healthz`, düzgün kapanma, `main_test.go` (`TestParsePort` + `FuzzParsePort`), `USER 65534:65534`, CIS sertleştirilmiş compose |
| `ci/` | GitHub Actions (registry ve gha cache) ve GitLab CI şablonları |
| `tests/` | 19 Bash sözleşme seti + Pester v5 PowerShell seti (`tests/powershell/`): guard, dry-run, onay, sahiplik, teardown, cache-politikası, şablon, workflow, doküman ve yönetişim testleri |
| `docs/` | Kanıtlar, CLI/ortam değişkeni referansı, derinlemesine rehberler, SSS |

## Dokümantasyon

- [docs/reference.tr.md](docs/reference.tr.md) — birleştirilmiş CLI bayrakları, çıkış kodları ve `KIT_*` / wrapper ortam değişkenleri ([EN](docs/reference.md))
- [docs/evidence.tr.md](docs/evidence.tr.md) — kaynaklı iddialar tablosu ([EN](docs/evidence.md))
- [docs/setup-wsl2.tr.md](docs/setup-wsl2.tr.md) — WSL2 + Engine manuel kurulum ([EN](docs/setup-wsl2.md))
- [docs/cache-guide.tr.md](docs/cache-guide.tr.md) — BuildKit cache backend'leri, `mode=max`, cache mount'lar ([EN](docs/cache-guide.md))
- [docs/registry-mirror.tr.md](docs/registry-mirror.tr.md) — pull-through mirror kurulumu ve sınırları ([EN](docs/registry-mirror.md))
- [docs/nerdctl-variant.tr.md](docs/nerdctl-variant.tr.md) — containerd + nerdctl alternatif yolu ([EN](docs/nerdctl-variant.md))
- [docs/migration.tr.md](docs/migration.tr.md) — Docker Desktop ile bir arada yaşama: kurulu-ama-kapalı veya tam paralel ([EN](docs/migration.md))
- [docs/faq.tr.md](docs/faq.tr.md) — sorun giderme (VMMEM, izinler, cache ıskalamalar…) ([EN](docs/faq.md))
- [docs/releasing.tr.md](docs/releasing.tr.md) — sürüm çıkarma ritüeli ve artifact attestation'lar ([EN](docs/releasing.md))
- Yönetişim ve proje geçmişi: [SECURITY.md](SECURITY.md) · [CHANGELOG.md](CHANGELOG.md) · [CONTRIBUTING.md](CONTRIBUTING.md)

## Gereksinimler

- Sanallaştırma açık Windows 10 21H2+ / Windows 11
- Distro + imajlar için ~10 GB boş disk
- Makinen ve CI'nin erişebildiği bir Docker registry (GHCR, GitLab registry veya test için dahili olan)

## Lisans

MIT — bkz. [LICENSE](LICENSE).
