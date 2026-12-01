# stoke sürüm çıkarma rehberi

English: [releasing.md](releasing.md)

Release hattı otomatiktir: `main` üzerindeki bir `v*` tag'ini push etmek önce ön-yayın
`verify` kapısını çalıştırır (`main` soyu, script exec bitleri, `bash -n` ve
`tests/run-tests.sh`), deterministik `git archive` kaynak tarball'ını üretir, sha256
checksum'ları yazar, **build-provenance attestation'ları** oluşturur (in-toto; GitHub'ın
Sigstore tabanlı OIDC kimliğiyle imzalı — kişisel anahtar yok, CI'da secret yok), tüm
varlıkları (OpenSSF Scorecard'ın `Signed-Releases` kontrolünün aradığı `.intoto.jsonl`
paketi dahil) bir `--draft` GitHub Release'e yükler ve doğrulama tamamlanınca atomik
olarak yayımlar.

## Ritüel (maintainer, ~10 dakika)

1. **CHANGELOG**: `[Unreleased]`'ı `[X.Y.Z] - bugün` olarak taşı,
   `[X.Y.Z]: .../releases/tag/vX.Y.Z` link satırını ekle, commit'le.
2. **Tag'le ve ikisini birden push et**:
   ```bash
   git tag vX.Y.Z
   git push origin main vX.Y.Z
   ```
3. **İzle**: `release` workflow'unu `gh run watch` ile izle. `verify` kapısı geçtikten
   sonra varlıkları üretir, taslak release oluşturur ve şu asset'lerle yayımlar:
   - `stoke-X.Y.Z.tar.gz` (kaynak tarball)
   - `stoke-X.Y.Z.tar.gz.sha256`
   - `attestation.intoto.jsonl` (build provenance)
   - otomatik notlar (`--generate-notes`; dilersen yayım sonrası release açıklamasını `CHANGELOG.md`'deki derlenmiş bölümle güncelleyebilirsin)
4. **Lokalde sağlama yap**:
   ```bash
   gh release download vX.Y.Z -p "*.tar.gz" -p "*.sha256" -p "*.intoto.jsonl"
   sha256sum -c stoke-X.Y.Z.tar.gz.sha256
   gh attestation verify stoke-X.Y.Z.tar.gz -R kefyusuf/stoke
   ```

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
