# CLI ve Ortam Değişkeni Referansı

English: [reference.md](reference.md)

stoke'un Windows scriptleri, WSL2 scriptleri, build sarmalayıcıları, çıkış kodları ve ortam değişkenleri için eksiksiz başvuru rehberi.

## Ortak Mutasyon Politikası ve Paylaşılan Ortam Değişkenleri

Sistemde değişiklik yapan tüm kurulum ve kaldırma scriptleri kitin ortak politikasını izler: önce kısa bir plan gösterir, ilk değişiklikten önce `[y/N]` sorar ve `--dry-run` / `--yes` bayraklarını destekler.

| Değişken | Geçerli Scriptler | Etkisi |
|---|---|---|
| `KIT_DRY_RUN=1` | Bash kurulum ve kaldırma scriptleri | `--dry-run` eşdeğeri: planlanan adımları yazdırır, dosya/paket/servis değiştirmeden çıkar. |
| `KIT_YES=1` | Bash kurulum ve kaldırma scriptleri | `--yes` eşdeğeri: katılımsız otomasyon için `[y/N]` onay sorusunu atlar. |
| `KIT_ALLOW_LINUX=1` | `setup-engine.sh`, `setup-nerdctl.sh`, `protect-distro.sh`, `doctor.sh`, `init-project.sh`, `verify.sh`, `teardown.sh` | WSL2 çekirdek kontrolünü (`uname -r` içinde `microsoft`) native Linux veya CI testleri için devre dışı bırakır. |
| `KIT_ALLOW_ROOT=1` | `setup-engine.sh`, `setup-nerdctl.sh`, `protect-distro.sh`, `teardown.sh` | `EUID=0` olarak çalıştırmaya izin verir (örn. CI veya root otomasyonu); belirli bir kullanıcının grup üyeliği için `SUDO_USER=<kullanıcı>` ile birlikte verilir. |
| `NO_COLOR=1` | Tüm bash scriptleri (`lib/common.sh`) | ANSI renk kaçış dizilerini kapatır (stderr/stdout TTY değilse otomatik kapanır). |

---

## Windows PowerShell Scriptleri

### `setup/setup-wsl.ps1`

Windows tarafı önyükleme scripti: WSL2'yi kurar/etkinleştirir, Ubuntu dağıtımını yükler, `%UserProfile%\.wslconfig` dosyasını yazar (mevcut dosya varsa zaman damgalı yedek alır) ve gerektiğinde WSL'ı yeniden başlatır.

**Kullanım**

```powershell
./setup/setup-wsl.ps1 [-Distro <string>] [-MemoryGB <int>] [-Processors <int>] [-SwapGB <int>] [-WslConfigPath <string>] [-SkipWslConfig] [-DryRun] [-Yes]
```

| Parametre | Varsayılan | Kısıtlar / Notlar |
|---|---|---|
| `-Distro` | `Ubuntu-22.04` | Boş olmayan geçerli WSL distro adı (örn. `Ubuntu-24.04`). |
| `-MemoryGB` | `6` | Tamsayı `1..512`; `.wslconfig` içinde `memory=<N>GB` değerini ayarlar. |
| `-Processors` | `4` | Tamsayı `1..128`; `.wslconfig` içinde `processors=<N>` değerini ayarlar. |
| `-SwapGB` | `2` | Tamsayı `0..256`; `.wslconfig` içinde `swap=<N>GB` değerini ayarlar. |
| `-WslConfigPath` | `$env:USERPROFILE\.wslconfig` | `.wslconfig` hedef yolu (boş olamaz). |
| `-SkipWslConfig` | `$false` | Switch; `.wslconfig` yazımını atlar. |
| `-DryRun` | `$false` | Switch; değişiklikleri önizler ve Yönetici yetkisi **olmadan** çalışır. |
| `-Yes` | `$false` | Switch; etkileşimli `[y/N]` onay sorusunu atlar. |

**Notlar**
- PowerShell `5.1+` ve (`-DryRun` hariç) Yönetici yetkisi gerektirir.
- İlk kez WSL kurulumunda Windows yeniden başlatması gerekirse, talimatı yazdırıp temiz biçimde sonlanır.

### `setup/windows-context.ps1`

WSL2 Docker Engine'i Windows-native araçlara (`docker.exe`, VS Code Docker paneli, Visual Studio) açan opt-in köprü: systemd drop-in (`/etc/systemd/system/docker.service.d/kit-tcp.conf`) ile `-H tcp://127.0.0.1:2375` ekler ve Windows tarafında `kit-wsl` Docker CLI context'i oluşturur.

> ⚠️ **Güvenlik uyarısı:** Loopback portu `127.0.0.1:2375` üzerinde **TLS veya kimlik doğrulaması yoktur**. Bu makinede loopback'e erişebilen herhangi bir işlem (WSL localhost yönlendirmesi üzerinden Windows işlemleri dahil) **root eşdeğerinde** tam daemon erişimi alır — bu, kullanıcı bazlı `docker` grubu üyeliğinden daha geniştir. Windows-native CLI erişimine gerçekten ihtiyacın yoksa WSL içi `docker` veya IDE'nin WSL Remote eklentisini tercih et. Asla `0.0.0.0` dinleme veya makine dışına yönlendirme.
>
> **Tek başına CLI lisans notu:** `windows-context.ps1` kullanmak Docker Desktop gerektirmez. Docker Desktop'ın ücretsiz sınırının üzerindeki ticari kuruluşlar (250+ çalışan veya 10M$+ yıllık ciro), Docker Desktop ile gelen ikili dosyayı yeniden kullanmak yerine açık kaynaklı tek başına `docker.exe` CLI ikili dosyasını kurmalıdır.

**Kullanım**

```powershell
# Köprü + kit-wsl context'i oluştur
./setup/windows-context.ps1 [-Distro <string>] [-SetDefault] [-DryRun] [-Yes]

# Her şeyi geri al (drop-in sil, docker'ı yeniden başlat, kit-wsl context'ini kaldır)
./setup/windows-context.ps1 -Undo [-Distro <string>] [-DryRun] [-Yes]
```

| Parametre | Varsayılan | Kısıtlar / Notlar |
|---|---|---|
| `-Distro` | `Ubuntu-22.04` | Regex doğrulamalı: `^[A-Za-z0-9][A-Za-z0-9._-]*$`. |
| `-SetDefault` | `$false` | Yalnızca `Bridge` kümesinde; `docker context use kit-wsl` çalıştırır. |
| `-Undo` | `$false` | Yalnızca `Undo` kümesinde; drop-in'i ve context'i temizler. |
| `-DryRun` | `$false` | WSL/Docker mutasyonu yapmadan planı önizler. |
| `-Yes` | `$false` | `[y/N]` onay sorusunu atlar. |

---

## WSL2 Kurulum, Koruma, Tanı ve Yaşam Döngüsü Scriptleri

### `setup/setup-engine.sh`

Ubuntu/Debian WSL2 içinde Docker'ın resmi APT deposundan Docker Engine CE, `docker-buildx-plugin` ve `docker-compose-plugin` kurar (imza anahtarı `9DC858229FC7DD38854AE2D88D81803C0EBFCD88` parmak iziyle doğrulanır), gerekirse `/etc/wsl.conf` içinde `systemd` açar, kullanıcıyı `docker` grubuna ekler ve `teardown.sh`'in yalnızca kitin gerçekten oluşturduğu kaynakları (yarıda kalmış kurulum kurtarma dahil) geri alabilmesi için `/var/lib/stoke/ownership.env` dosyasına kaynak bazlı ön-durum ve ilerleme (`SETUP_STATE=in_progress|partial|completed`, `MUTATED_*`, APT SHA-256 özetleri) yazar.

```bash
./setup/setup-engine.sh [--dry-run] [--yes] [-h|--help]
```

- **Çıkış kodları**: `0` başarı/dry-run/yardım; `1` önkoşul hatası (`KIT_ALLOW_LINUX=1` olmadan WSL2 dışı, Debian/Ubuntu dışı veya `KIT_ALLOW_ROOT=1` olmadan root); `2` bilinmeyen bayrak veya reddedilen onay.

### `setup/setup-nerdctl.sh`

Docker Engine yerine opsiyonel daha hafif alternatif (`containerd` + `nerdctl` + `buildkitd` + CNI eklentileri). Bkz. [nerdctl-variant.tr.md](nerdctl-variant.tr.md).

```bash
./setup/setup-nerdctl.sh [--dry-run] [--yes] [--allow-unverified] [-h|--help]
```

| Bayrak / Değişken | Notlar |
|---|---|
| `--allow-unverified` / `KIT_ALLOW_UNVERIFIED=1` | Eşleşen `*_SHA256` olmadan `*_VERSION` geçersiz kılmaya izin verir (güvensizdir, uyarır). Aksi halde fail-closed davranır. |
| `NERDCTL_VERSION`, `BUILDKIT_VERSION`, `CNI_VERSION` | Varsayılan sabitlenmiş sürümler (`v2.0.3`, `v0.17.3`, `v1.5.1`). |
| `NERDCTL_SHA256`, `BUILDKIT_SHA256`, `CNI_SHA256` | `--allow-unverified` olmadan sürüm değiştirildiğinde zorunlu SHA-256 sağlama toplamları. |

### `setup/protect-distro.sh`

Distro içinde Docker Desktop'ın WSL2 CLI/soket gölgelemesini tespit eder veya temizler (bkz. [migration.tr.md](migration.tr.md)).

```bash
./setup/protect-distro.sh [check|fix] [--dry-run] [--yes] [-h|--help]
```

- `check` (varsayılan, salt-okunur): temizse `0`, Docker Desktop sembolik bağlantıları/yapılandırması/systemd artıkları varsa `1` döner.
- `fix`: canlı çalıştırmada root (`sudo`) ister; `--dry-run` yetkisiz çalışır. Desktop symlink'lerini, Desktop'a işaret eden `~/.docker` context geçersiz kılmasını ve çakışan Desktop servisini temizler; artık kalırsa sıfır dışı kodla çıkar.
- Geçersiz eylem veya bilinmeyen bayrakta `exit 2`.

### `setup/doctor.sh`

Salt-okunur günlük sağlık raporu (asla değiştirmez, asla soru sormaz).

```bash
./setup/doctor.sh [-h|--help]
```

| Değişken / Çıktı | Anlamı |
|---|---|
| `KIT_DOCKER_CLI_PATH` | `docker` CLI ikili dosyası için opsiyonel yol geçersiz kılması (testler için kullanışlıdır). |
| `OK` / `INFO` / `WARN` / `FAIL` | Daemon, `buildx`, aktif context, `systemd`, Desktop gölgelemesi, cache registry, hub mirror ve disk kullanımı kontrolleri. |
| **Çıkış kodları** | `0` engelleyici hata yok (`WARN` olabilir); `1` en az bir `FAIL`; `2` bilinmeyen bayrak. |

### `setup/init-project.sh`

`templates/<stack>/` klasöründen yeni bir proje dizini oluşturur, `templates/build.sh` + `templates/build.ps1` dosyalarını kopyalar ve proje-özel `.env` (`CACHE_REF=127.0.0.1:5000/<ad>:buildcache`) yazar.

```bash
./setup/init-project.sh [--dry-run] [--yes] [-h|--help] [--] <stack> <ad> [hedef-dizin]
```

| Argüman | Kısıtlar |
|---|---|
| `<stack>` | `rust`, `go`, `node-ts` seçeneklerinden biri. |
| `<ad>` | Küçük harfli OCI uyumlu proje adı: 2+ karakter için `^[a-z0-9][a-z0-9._-]*[a-z0-9]$` (veya tek `[a-z0-9]`). |
| `[hedef-dizin]` | Varsayılan `./<ad>`. `/mnt/*` yollarını (9P dosya sistemi cezası) ve boş olmayan hedef dizinleri reddeder. |

### `setup/verify.sh`

Canlı yerel doğrulama (yoksa sabitli imajları çeker, geçici imajlar derler, geçici loopback `registry:3` ve Buildx builder'ları oluşturur ve çıkışta/kesintide yalnızca kendi oluşturduğu nesneleri temizler): adım-bazlı cache isabeti + çıktı doğruluğunu kontrol eder, soğuk vs tekrarlı sıcak süreleri ölçer (gürültüde ölümcül değildir) ve içe aktarmasız negatif kontrol ile loopback registry döngüsünü doğrular (`LOCAL MECHANISM PASS`; uzak registry'ler ve makineler-arası CI runner'ları ayrıca doğrulanmalıdır).

```bash
./setup/verify.sh [--runs <N>] [--skip-timing] [--builder <name>] [-h|--help]
```

| Bayrak / Değişken | Notlar |
|---|---|
| `--runs <N>` / `KIT_VERIFY_RUNS` | Sıcak zamanlama yineleme sayısı (`1..20`; varsayılan `3`). |
| `--skip-timing` / `KIT_VERIFY_SKIP_TIMING=1` | Zamanlama karakterizasyonunu atlar (yalnızca işlevsel duman testi + registry döngüsü). |
| `--builder <name>` / `KIT_VERIFY_BUILDER` | Kontrol 1/2 için mevcut Buildx builder adı (temizlik tarafından asla silinmez). |
| `KIT_VERIFY_PORT` | Tek kullanımlık loopback registry portu (`1..65535`; varsayılan rastgele port). |
| `KIT_ALLOW_LINUX=1` | WSL2 dışı hostlarda (örn. native Linux veya Docker Desktop kurulu macOS/Windows) çalışmaya izin verir. |

### `setup/teardown.sh`

`setup-engine.sh` ve `windows-context.ps1` tarafından kurulanları `/var/lib/stoke/ownership.env` (v1/v2) kaydına göre kaynak bazında (yarıda kalmış kurulumlar dahil) ters güvenli sırayla geri alır. Sahiplik kaydı yoksa veya bozuksa sistem paketleri/grupları/servisleri varsayılan olarak korunur (`--force-legacy` verilmedikçe yalnızca kit-adlı kaynaklar temizlenir); dışarıdan değiştirilmiş APT dosyaları korunur; zorunlu bir geri alma adımı başarısız olursa kayıt kurtarma için saklanır, tamamlanma mesajı verilmez ve `exit 1` ile çıkar.

```bash
./setup/teardown.sh [--dry-run] [--yes] [--purge-data] [--restore-wslconfig] [--force-legacy] [-h|--help]
```

| Bayrak | Varsayılan | Etkisi |
|---|---|---|
| `--purge-data` | kapalı | Docker veri kökünü (`/var/lib/docker`) de siler. Bu bayrak olmadan imaj/volume verileri korunur. |
| `--restore-wslconfig` | kapalı | `setup-wsl.ps1` tarafından oluşturulan en yeni `%USERPROFILE%\.wslconfig.bak.*` yedeğini geri yükler. |
| `--force-legacy` | kapalı | `/var/lib/stoke/ownership.env` yokken veya bozukken tam sistem paketi/grup/servis geri alımını açar. |

---

## Build Sarmalayıcıları (`templates/build.sh` ve `templates/build.ps1`)

İki sarmalayıcı da BuildKit registry cache davranışını imaj `PUSH` (`0` = `--load`, `1` = `--push`) ayarından bağımsız olarak `CACHE_MODE` (`rw` | `ro` | `off`), `CACHE_FROM_REF` ve `CACHE_TO_REF` ile yönetir. Ekrana yazdırılan `+ docker buildx ...` izi `--build-arg` ve `--secret` değerlerini maskeler; `docker buildx`'e argümanlar ham haliyle iletilir.

**Yapılandırma öncelik sırası**
- `build.sh`: `açık ortam değişkeni` > `.env` (yalnızca izinli anahtarlar, literal değerler, asla `eval` edilmez) > `varsayılanlar`.
- `build.ps1`: `açık PowerShell parametresi` > `açık ortam değişkeni` > `.env` > `varsayılanlar`.

| Anahtar / Ortam Değişkeni | PS1 Parametresi | Varsayılan | Doğrulama / Notlar |
|---|---|---|---|
| `CACHE_REF` | `-CacheRef` | `127.0.0.1:5000/<dizin>:buildcache` | Küçük harfe çevrilmiş ve arındırılmış dizin adı; virgül veya boşluk içeremez (BuildKit'in virgülle ayrılmış CSV seçeneklerine gömülür). |
| `CACHE_MODE` | `-CacheMode` | `rw` | `rw` (import + `mode=max` export), `ro` (yalnızca import; `CACHE_TO_REF` ile yasak) veya `off` (cache bayrağı yok; `CACHE_FROM_REF`/`CACHE_TO_REF` ile yasak). |
| `CACHE_FROM_REF` | `-CacheFromRef` | `CACHE_REF` | Opsiyonel okuma ref'i (`rw`/`ro`); aynı düz OCI ref doğrulaması. |
| `CACHE_TO_REF` | `-CacheToRef` | `CACHE_REF` | Opsiyonel yazma ref'i (yalnızca `rw`; asla `CACHE_FROM_REF` miras almaz). |
| `IMAGE` | `-Image` | *(tanımsız)* | Opsiyonel hedef imaj etiketi (`-t "$IMAGE"`). **`PUSH=1` iken zorunludur**. |
| `PUSH` | `-Push` | `0` | `0` veya `1` olmalıdır. `1` `--push`, `0` `--load` ekler (`CACHE_MODE` ile bağımsızdır). |
| `DOCKERFILE` | `-Dockerfile` | `Dockerfile` | `-` ile başlayamaz. |
| `CONTEXT` | `-Context` | `.` | `-` ile başlayamaz. |

**Ek Buildx Argümanları**
- `build.sh`: `--` sonrasında verilmelidir; örn. `./build.sh -- --target prod --platform linux/amd64`. `--` olmadan verilen argümanlar `exit 2` ile reddedilir.
- `build.ps1`: `-ExtraArgs` ile verilir; örn. `./build.ps1 -ExtraArgs '--target','prod'`.
