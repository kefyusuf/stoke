# Registry pull-through mirror

English: [registry-mirror.md](registry-mirror.md)

Base image'lar (`alpine`, `node`, `python`, …) aksi halde her seferinde baştan
indirilir. Pull-through mirror yerel bir kopya tutar: ilk pull Docker Hub'dan getirir ve
önbelleğe alır; sonraki pull'lar buradan gelir. Paketteki compose dosyası
`127.0.0.1:5001` bağladığı için **yalnızca bu hosta** hizmet verir; geliştirici
makineleri ve CI runner'ları arasında ekip-geneli paylaşım için TLS açık bir LAN/bulut
sunucusuna mirror veya Harbor proxy cache kurmak gerekir.

Bu kitteki kurulum: proxy modunda resmi `registry:3` imajı. Referans:
[Docker — mirror the Docker Hub library](https://docs.docker.com/docker-hub/image-library/mirror/).

## Mirror'ı çalıştır

```bash
docker compose -f cache-stack/docker-compose.mirror.yml up -d
# 127.0.0.1:5001'de hizmet verir
```

Compose dosyası [`cache-stack/config/mirror-config.yml`](../cache-stack/config/mirror-config.yml)
dosyasını `/etc/distribution/config.yml` yoluna mount eder; proxy stanza'sı ve 7 günlük TTL (`ttl: 168h`) şudur:

```yaml
proxy:
  remoteurl: https://registry-1.docker.io
  ttl: 168h
```

Docker Hub'ın kimlik doğrulamasız pull limitlerine takılmamak için mirror container'ını başlatırken isteğe bağlı olarak `REGISTRY_PROXY_USERNAME` ve `REGISTRY_PROXY_PASSWORD` ortam değişkenlerini geçebilirsiniz.

## Docker daemon'ı ona yönlendir

WSL distrosu içinde mevcut `/etc/docker/daemon.json` ayarlarını ezmek yerine [`templates/daemon-mirror.json`](../templates/daemon-mirror.json) dosyasını mevcut yapılandırmayla birleştirin:

```bash
if [ -f /etc/docker/daemon.json ]; then
  jq -s '.[0] * .[1]' /etc/docker/daemon.json templates/daemon-mirror.json \
    | sudo tee /etc/docker/daemon.json.tmp >/dev/null \
    && sudo mv /etc/docker/daemon.json.tmp /etc/docker/daemon.json
else
  sudo cp templates/daemon-mirror.json /etc/docker/daemon.json
fi
```

Bu komut mevcut anahtarları koruyarak şunu ekler:

```json
{
  "registry-mirrors": ["http://127.0.0.1:5001"]
}
```

Sonra `sudo systemctl restart docker`. `docker pull alpine` artık mirror üzerinden geçer.

`127.0.0.0/8` üzerindeki `registry-mirrors` girdileri otomatik olarak insecure kabul
edilir — bu yerel deployment için TLS kurulumu gerekmez.

## Sınırlar — büyütmeden önce okuyun

[Resmi docs](https://docs.docker.com/docker-hub/image-library/mirror/)'tan:

1. **Read-only.** Pull-through cache'e push yapılamaz; yalnızca cache'lenmiş pull'lara
   hizmet verir. Kendi imajlarınız ve buildcache ref'i *ayrı* bir registry'de yaşar
   ([docker-compose.registry.yml](../cache-stack/docker-compose.registry.yml)) — kitin
   iki compose dosyası göndermesinin sebebi bu.
2. **Tek upstream.** Bir mirror tam olarak tek upstream registry'yi proxy'ler.
   `ghcr.io`, `quay.io` vb.'den gelen imajlar onu bypass eder.
3. **Yalnızca üzerinden geçenleri cache'ler** — bir ekip arkadaşı bir tag'i en az bir
   kez çekmeden mirror'da var olmaz.

Çoklu upstream, push-through veya ekip-geneli deployment gerekiyorsa
[Harbor proxy cache](https://goharbor.io/docs/main/administration/configure-proxy-cache/)
veya [rpardini/docker-registry-proxy](https://github.com/rpardini/docker-registry-proxy)'ye
geçin — kitin local-first tasarımının kapsamı dışındadır.

## Test etme

```bash
docker compose -f cache-stack/docker-compose.mirror.yml up -d
docker pull alpine:3.24                 # ilk pull: mirror üzerinden getirilir, cache'lenir
docker compose -f cache-stack/docker-compose.mirror.yml down
docker compose -f cache-stack/docker-compose.mirror.yml up -d
docker rmi alpine:3.24
time docker pull alpine:3.24            # ikinci pull: yerel diskten servis edilir
```
