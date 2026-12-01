# Build cache rehberi

English: [cache-guide.md](cache-guide.md)

Paylaşımlı cache nasıl çalışır ve projen için doğru nasıl kurulur.

Referans: [Docker — cache storage backends](https://docs.docker.com/build/cache/backends).

## Ön koşul: Buildx builder sürücüsü

Registry cache dışa aktarımı (`--cache-to type=registry,mode=max`), Docker Engine'in varsayılan `docker` sürücüsünde başarısız olur. `./build.sh` çalıştırmadan önce host ağlı bir `docker-container` builder oluştur (BuildKit'in `127.0.0.1:5000`'a erişebilmesi için gereklidir) veya `/etc/docker/daemon.json` içinde `"features": { "containerd-snapshotter": true }` ayarla:

```bash
docker buildx create --name kit --driver docker-container --driver-opt network=host --use --bootstrap
```

## Zihinsel model

BuildKit katmanları content-addressed tutar: bir katmanın kimliği, girdilerinin
(base imaj + kopyalanan dosyalar + komut) hash'idir. Bir adımın bağımlı olduğu hiçbir şey
değişmediyse katmanı cache'ten gelir — *cache erişilebilirse*. Bu kit erişilebilirliği iki
yolla sağlar:

1. **Yerel store** — daemon cache'i diskte tutar; ikinci yerel build hızlıdır.
2. **Paylaşımlı registry ref'i** — `cache-from`/`cache-to type=registry`, cache
   manifestlerini bir Docker registry'ye yazar/okur. Registry'ye ulaşabilen her makine —
   senin WSL2 makinen, bir CI runner'ı, bir ekip arkadaşı — aynı cache'i ısıtır veya
   yeniden kullanır. (`127.0.0.1:5000` yalnızca bu makinede yerel test içindir; CI için
   GHCR/GitLab/Harbor kullan.)

`templates/build.sh` bunu tek komutta sarar:

```bash
CACHE_REF=127.0.0.1:5000/myapp:buildcache ./build.sh                                   # yerel registry
CACHE_REF=ghcr.io/org/myapp:buildcache IMAGE=ghcr.io/org/myapp:latest PUSH=1 ./build.sh # CI ile paylaşımlı
```

Eşdeğer ham komut:

```bash
docker buildx build \
  --cache-from type=registry,ref="$CACHE_REF" \
  --cache-to   type=registry,ref="$CACHE_REF",mode=max \
  --push -t "$IMAGE" .
```

## `mode=min` ve `mode=max`

| | `mode=min` (varsayılan) | `mode=max` |
|---|---|---|
| Dışa aktarır | yalnızca **son stage'in** katmanları | **tüm stage'ler**, ara katmanlar dahil |
| Multi-stage makineler-arası yeniden kullanım | çoğunlukla ıskalar | tam yeniden kullanım |
| Registry'deki cache boyutu | küçük | daha büyük |
| Ne zaman | tek-stage Dockerfile | multi-stage (yaygın durum) — **bu kitin varsayılanı** |

Kaynak: [BuildKit — cache modes](https://crazymax.dev/buildkit/usage/cache/).

## Katman sırası her şeyden önemli

Cache, ilk değişen instruction'dan aşağı doğru geçersizleşir. Klasik ıskalama:
`RUN <bağımlılık kurulumu>`'ndan *önce* `COPY . .` — her kaynak değişikliği tüm
bağımlılıkları yeniden indirir ve kurar. Çözüm lockfile-önce sıralaması:

```dockerfile
COPY package.json pnpm-lock.yaml ./     # cache anahtarı = sadece manifest'ler
RUN --mount=type=cache,target=/pnpm/store \
    pnpm install --frozen-lockfile
COPY . .                                # kaynak değişikliği yalnızca buradan geçersizleştirir
RUN pnpm build
```

`templates/Dockerfile` bu iskeleti, gerçek komutların için TODO işaretleriyle gönderir.

## Cache mount'lar ve katmanlar

Büyük cache dizini yazan her şey (paket yöneticileri, derleyiciler) için dizini katmana
gömmek yerine **cache mount** tercih et:

```dockerfile
RUN --mount=type=cache,target=/root/.cache \
    pip install -r requirements.txt
```

- Cache dizini, imajı veya registry cache'ini şişirmeden **aynı builder'da** buildler
  arası kalır.
- Dikkat: cache mount'lar builder'a özgüdür — `cache-to` ile *dışa aktarılmaz*. Yerel
  yeniden build'leri ve self-hosted runner'ları hızlandırır; makineler-arası yeniden
  kullanım yine katman cache'inden gelir. İki mekanizma birbirini tamamlar.

## Bağımlılık store'ları

- `node_modules`/`venv`'yi değil **store'u** cache'le — örn. pnpm store paketleri tutar,
  `node_modules` içine hard link atar ([pnpm CI docs](https://pnpm.io/continuous-integration)).
- Docker'sız CI'da platform cache'ini kullan: GitHub'da `cache: pnpm` ile
  `actions/setup-node`; GitLab'da lockfile anahtarlı `cache:`.

## CI bağlantısı

| Dosya | Mekanizma |
|---|---|
| [`ci/github-actions.yml`](../ci/github-actions.yml) | GHCR'ye karşı `type=registry` — platform-bağımsız kalıp; ref'i değiştirerek GitLab registry vb. ile de çalışır |
| [`ci/github-actions-gha.yml`](../ci/github-actions-gha.yml) | `type=gha` — GitHub'ın dahili cache backend'i; registry gerekmez ama **yalnızca GitHub** (repo başına 10 GB kota, LRU temizlik) |
| [`ci/gitlab-ci.yml`](../ci/gitlab-ci.yml) | GitLab container registry'sine karşı docker:dind ile `type=registry` |

El sıkışmanın çalışması için yerel ve CI **aynı ref'i paylaşmalı** — zaten tüm nokta bu.

## Cache güven politikası

**Cache yazma erişimi bir güven sınırıdır.** BuildKit import ettiği katmanlara güvenir:
content-addressing bir katmanı *girdileriyle* anahtarlar, üretenle değil. Cache ref'ine
yazabilen herkes, sonraki build'lerin yeniden kullanacağı sahte katmanlar export edebilir.
"`cache-to` kimde?" sorusu, "imajı kim push'layabilir?" kadar önemlidir.

Kit'in politikası — **paylaşılan ref başına tek güvenilir yazar**:

| Bağlam | Okuma (`cache-from`) | Yazma (`cache-to`) |
|---|---|---|
| Yerel geliştirme (`build.sh` / `build.ps1`) | evet (yerel veya paylaşımlı ref) | evet — yerel `127.0.0.1:5000` ref'ine (dizüstü bilgisayarlardan uzak CI tag'ini ezmekten kaçının) |
| CI, default branch | evet | **evet — ekiplerde paylaşılan ref'in tek yazarı** |
| CI, pull request / merge request | evet | **hayır** (registry backend) |

- **Yazar çakışması ve çoklu mimari (`amd64` / `arm64`):** Hem geliştirici bilgisayarlarının hem de CI `main` dalının aynı değiştirilebilir `:buildcache` tag'ine yazması son-yazan-kazanır çalkantısı yaratır; iki farklı mimarinin tek tag'e yazması ise diğer mimarinin katmanlarını ezer. Yerel `build.sh` yazmalarını yerel `127.0.0.1:5000` üzerinde tutun (isteğe bağlı olarak salt-okunur CI ref'ini `--cache-from` olarak ekleyin), uzak `:buildcache` ref'inin tek yazarı olarak CI ana dalını bırakın ve çoklu mimari imajlarda tag'leri mimariye göre ayırın (`:buildcache-amd64`, `:buildcache-arm64`).
- `ci/github-actions.yml` ve `ci/gitlab-ci.yml` bunu birebir uygular: PR/MR job'ı
  yalnız import eder; `:buildcache`'i default-branch job'ı tazeler. Bozuk ya da
  kötü niyetli bir PR paylaşılan cache'i asla zehirleyemez.
- Fork PR'ları ayrıca özel bir GHCR cache manifest'ini *okuyamaz* bile
  (`GITHUB_TOKEN`'ları salt-okunur ve fork'a kapsamlıdır) — soğuk build alırlar.
- Wrapper'lar her zaman export eder (`mode=max`): onlar **güvenilir-yerel araçlardır**.
  Yalnız güvendiğiniz checkout'larda çalıştırın; paylaşılan ref'in yazma
  credential'ını asla güvenilmeyen koda vermeyin.

### GitHub-native cache (`type=gha`) farklıdır

GitHub'ın cache servisi yazmaları branch başına izole eder; bu yüzden gha şablonu
PR'larda da güvenle export eder:

- Normal bir `pull_request` koşusu (merge ref) base/default-branch cache'ini okur
  ama yalnız **kendi branch scope'una** yazar — default branch'in cache'ini asla
  tazeleyemez. Fork PR'ları kendi izole scope'larını alır.
- **Salt-okunur tetikleyiciler**: `issue_comment`, `pull_request_target` ve
  `types: [closed]` ile `pull_request`, default-branch bağlamında salt-okunur cache
  erişimiyle çalışır — `cache-to` orada başarısız olur ("failed to reserve cache").
  `cache-from`'u tutun, `cache-to`'yu çıkarın (ya da `ignore-error=true` ekleyin);
  cache'i default-branch push'u doldursun.
- **Default scope `buildkit`'tir**: aynı repoda iki imaj birbirinin cache'ini ezer.
  Her imaja kendi `scope=<ad>`ını verin (bu reponun CI'ı
  `scope=kit-<template>-<target>` kullanır).

Kaynaklar: [Docker — GHA cache backend](https://docs.docker.com/build/cache/backends/gha/),
[Docker — cache write restrictions](https://docs.docker.com/build/ci/github-actions/cache/#cache-write-restrictions).

## Cache hijyeni

- Paylaşımlı ref zamanla büyür; ara sıra temiz bir builder'dan yeniden oluştur veya CI'yi
  dönen ref'e yönlendir (`buildcache-$(date +%Y-%m)`) ve eskileri sil.
- Self-hosted registry'de silinen manifest alanını registry GC
  (`registry garbage-collect`) geri kazanır. Kitle gelen [`cache-stack/docker-compose.registry.yml`](../cache-stack/docker-compose.registry.yml)
  `REGISTRY_STORAGE_DELETE_ENABLED=true` ayarını açık tutar; sahipsiz kalan `mode=max` blob'larını temizlemek için:
  ```bash
  docker exec kit-cache-registry registry garbage-collect --delete-untagged /etc/distribution/config.yml
  ```
- Disk dolunca yerel temizlik: `docker builder prune`.

## Iskalama sorun giderme

| Belirti | Sık sebep |
|---|---|
| CI hep soğuk | Yerelin yazdığı ref ile CI'nin `cache-from` ref'i farklı; veya registry auth eksik |
| Kaynak değişince yerel build yeniden yavaşladı | Bağımlılık kurulumunun üstünde bir adım değişiyor (bkz. *Katman sırası*) |
| `mode=max` var ama ara stage'ler CI'de yok | `--cache-to`'daki yazım hatası (dışa aktarana *export* tarafı karar verir) |
| Yerelde çalışıyor, CI'de push başarısız | Ref registry'si o job'da auth/login istiyor |
