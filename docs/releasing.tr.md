# stoke sürüm çıkarma rehberi

English: [releasing.md](releasing.md)

Release hattı otomatiktir: `main` üzerindeki bir `v*` tag'ini push etmek önce ön-yayın
`verify` kapısını çalıştırır (`main` soyu, **tam hedef commit üzerinde yeşil `ci-ok` check-run'ı**,
script exec bitleri, `bash -n` ve `tests/run-tests.sh`), tag-commit kimliğini doğrular,
deterministik `git archive` kaynak tarball'ını üretir, SHA-256 checksum'ını doğrular,
**build-provenance attestation'ları** oluşturur (in-toto; GitHub'ın Sigstore tabanlı OIDC
kimliğiyle imzalı — kişisel anahtar yok, CI'da secret yok), yayımlanmış mevcut bir release'in
üzerine yazmayı reddeder, tüm varlıkları (`.intoto.jsonl` dahil) bir `--draft` GitHub
Release'e yükler ve doğrulama tamamlanınca atomik olarak yayımlar.

> **Önemli kapsam ayrımı:** Bir release attestation'ı ilgili tag commit'i için **arşiv
> kökenini (provenance) ve kaynak bütünlüğünü** kanıtlar; aşağıdaki kontrol listesinde ayrıca
> kaydedilmedikçe gerçek Windows/WSL2 çalışma zamanı matrisinin o revizyonda geçtiğini tek
> başına kanıtlamaz.

## Revizyona Bağlı Sürüm Kanıt Kontrol Listesi

Yeni bir `vX.Y.Z` tag'i push etmeden önce hedef commit SHA'sını (`<TAG_SHA>`) aşağıdaki ayrı kanıt katmanlarında doğrulayıp kaydedin (yalnızca `main` soyundan tam revizyon desteği çıkarımı yapmayın):

| Katman | Tam commit veya ayrı kanıt | Gerekli kapı / yeniden kullanım politikası | `<TAG_SHA>` adayı durumu |
|---|---|---|---|
| 1. Arşiv bütünlüğü ve provenance | Tam tag commit'i (`release.yml`) | Tag-commit eşleşmesi + `git archive` + `sha256sum -c` + `attest-build-provenance` | Tag push'ta otomatik |
| 2. Normal CI matrisi (`ci-ok`, `CodeQL`, `dependency-review`) | Tam tag commit'i (`<TAG_SHA>`) | `<TAG_SHA>` için mevcut yeşil CI koşusunu yeniden kullan (`release.yml` check-runs API ile doğrular; pahalı matrisi tekrarlamaz) | Run URL'si yaz / `MISSING` |
| 3. Gerçek Windows/WSL2 E2E (`windows-e2e.yml`) | Revizyon etiketli runtime kanıtı | `Ubuntu-22.04` & `Ubuntu-24.04` üzerinde en son zamanlanmış/manuel yeşil koşu (run ID, SHA, tarih kaydet) | Run ID & SHA yaz / `MISSING` |
| 4. Bağımsız tüketici turu (walkthrough) | Sınırlı tek kullanımlık host testi | Bağımsız Windows/WSL2 üzerinde temiz kurulum → yerel + paylaşımlı cache → teardown geri alımı | Tarih & sonuç yaz / `MISSING` |
| 5. Çözülmemiş işler ve sınırlar | Açık issue'lar / güvenlik sınırları | Açık P1/P2 bulgularını, uzak registry doğrulama sınırlarını ve Scorecard kod-dışı maddelerini açıkça kabul et veya çöz | Tag öncesi açık issue'ları incele |

### Desteklenen stack sürümleri (matris özeti)

- **Node.js / TypeScript:** `node:26-alpine` (digest sabitli), TypeScript `7.x`, `pnpm@9.15.0` (SHA-256 doğrulamalı tarball)
- **Go:** `golang:1-alpine` (digest sabitli), Go `1.24+` (`scratch` prod aşaması)
- **Rust:** `rust:1-alpine` (digest sabitli), `alpine:3.24` prod aşaması
- **Cache stack:** `registry:3` (digest sabitli), salt-okunur proxy mirror (`127.0.0.1:5001`) + yerel cache registry (`127.0.0.1:5000`)

## Sürüm Hazırlık Karar Kapısı (`GO / HOLD / PIVOT`)

Tag kesmeden önce yalnızca gerçek kanıta dayanarak **GO**, **HOLD** veya **PIVOT** kararı verilir:

- **GO:** Tam `<TAG_SHA>` üzerinde yeşil `ci-ok`, `CodeQL` ve `dependency-review` var; güncel `windows-e2e.yml` hedef revizyonda geçti (veya kurulum scriptleri değişmediyse açık revizyon notuyla); sınırlı tek kullanımlık bağımsız Windows/WSL2 tüketici turu (kurulum → cache → teardown) geçti; açık P1 issue'lar çözüldü veya açıkça kabul edildi.
- **HOLD:** Tam commit üzerinde herhangi bir CI hatası, kurulum/teardown/cache değişiklikleri için eksik bağımsız tüketici turu veya kabul edilmemiş P1 sözleşme açığı varsa.
- **PIVOT:** Yeni dil şablonları veya ek çalışma zamanı yöneticileri eklemek yerine önce kurulum, cache izolasyonu ve geri alma açıklarını kapatmaya ve sınırlı Windows/WSL2 tüketici turunu tamamlamaya öncelik ver.

## Ritüel (maintainer, ~10 dakika)

1. **Kontrol listesi ve CHANGELOG**: yukarıdaki revizyona bağlı kanıt kontrol listesini tamamla, `CHANGELOG.md`'de `[Unreleased]`'ı `[X.Y.Z] - bugün` olarak taşı, `[X.Y.Z]: .../releases/tag/vX.Y.Z` link satırını ekle, `main`'e PR ile merge et ve tam release commit'inde yeşil `ci-ok` bekle.
2. **Tag'le ve push et**:
   ```bash
   git tag vX.Y.Z <TAG_SHA>
   git push origin vX.Y.Z
   ```
3. **İzle**: `release` workflow'unu `gh run watch` ile izle. `verify` kapısı geçtikten
   sonra varlıkları üretir, taslak release oluşturur ve şu asset'lerle yayımlar:
   - `stoke-X.Y.Z.tar.gz` (kaynak tarball)
   - `stoke-X.Y.Z.tar.gz.sha256`
   - `attestation.intoto.jsonl` (build provenance)
   - otomatik notlar (`--generate-notes`; dilersen yayım sonrası release açıklamasını `CHANGELOG.md`'deki derlenmiş bölümle güncelleyebilirsin)
4. **Tüketici doğrulaması (lokalde sağlama)**:
   ```bash
   gh release download vX.Y.Z -R kefyusuf/stoke -p "*.tar.gz" -p "*.sha256" -p "*.intoto.jsonl"
   sha256sum -c stoke-X.Y.Z.tar.gz.sha256
   gh attestation verify stoke-X.Y.Z.tar.gz -R kefyusuf/stoke
   ```

## Yarım kalmış taslak (draft) yayından kurtarma

`release.yml` bir `--draft` release oluşturduktan sonra (`--draft=false` öncesinde) başarısız olursa:

1. Önce release durumunu incele — **yayımlanmış bir tag'i asla force-push etme veya üzerine yazma**:
   ```bash
   gh release view vX.Y.Z -R kefyusuf/stoke --json isDraft,tagName,assets
   ```
2. `isDraft` değeri `true` ve alttaki commit sağlamsa ya başarısız workflow job'ını yeniden çalıştır (`gh run rerun <run-id> --failed` — `release.yml` yeniden oluşturmadan önce mevcut taslağı temizler) ya da yayımlanmamış taslağı silip (`gh release delete vX.Y.Z -R kefyusuf/stoke --yes`) yeniden çalıştır.
3. Tag hatalı bir commit'i gösteriyorsa ve **yayımlandıysa**, tag'i asla yeniden yazma — `main` üzerinde düzeltip yeni bir patch tag'i (`vX.Y.(Z+1)`) çıkar.

## Sürüm disiplini

Semver-benzeri: kit script + şablondan oluşur, dolayısıyla **breaking =
template veya kurulum sözleşmesi değişikliği** (yeniden adlandırılan flag,
değişen default, bozulan cache-ref formatı). Yeni script/dokümantasyon ekleme
minor, düzeltmeler patch'tir.

## Opsiyonel sertleştirme: kişisel imzalı tag

Yukarıdaki attestation'lar *artifact'leri* kapsar. *Tag'in kendisini* de
kişisel olarak imzalamak istersen (yalnızca provenance değil, repo
ele geçirilmesine karşı da savunma):

```bash
# tek seferlik: SSH imza anahtarı en az kurulumlu seçenek
git config --global gpg.format ssh
git config --global user.signingkey ~/.ssh/id_ed25519.pub
# public key'i github.com -> Settings -> SSH keys -> "Signing key" olarak kaydet

git tag -s vX.Y.Z          # imzalar (SSH: -s, user.signingkey'i kullanır)
git push origin vX.Y.Z     # yeni imzalı tag'i temizce push et
```

Alışkanlığı bir sonraki sürümden itibaren edin; yayımlanmış tag'leri asla yeniden
yazma veya force-push yapma (düzeltme gerekirse `vX.Y.(Z+1)` gibi yeni patch tag'i aç).

## Scorecard ne görür

- `Signed-Releases`: release üzerindeki `.intoto.jsonl` paketi karşılar
- `Binary-Artifacts`: temiz kalır — release'e yalnızca tarball/checksum
  eklenir, derlenmiş binary asla
