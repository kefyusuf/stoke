# Registry pull-through mirror

Türkçe: [registry-mirror.tr.md](registry-mirror.tr.md)

Base images (`alpine`, `node`, `python`, …) otherwise get re-downloaded from scratch. A
pull-through mirror keeps a local copy so the first pull fetches from Docker Hub and
caches it for subsequent pulls. Because the bundled compose file binds `127.0.0.1:5001`,
it serves **this host only**; team-wide sharing across laptops or CI runners requires
deploying a mirror or Harbor proxy cache on a TLS-enabled LAN/cloud host.

Setup used in this kit: the official `registry:3` image in proxy mode.
Reference: [Docker — mirror the Docker Hub library](https://docs.docker.com/docker-hub/image-library/mirror/).

## Run the mirror

```bash
docker compose -f cache-stack/docker-compose.mirror.yml up -d
# serves on 127.0.0.1:5001
```

The compose file mounts [`cache-stack/config/mirror-config.yml`](../cache-stack/config/mirror-config.yml) at `/etc/distribution/config.yml`,
which configures the proxy stanza and a 7-day cache TTL (`ttl: 168h`):

```yaml
proxy:
  remoteurl: https://registry-1.docker.io
  ttl: 168h
```

To avoid Docker Hub's unauthenticated pull rate limits, you can optionally pass `REGISTRY_PROXY_USERNAME` and `REGISTRY_PROXY_PASSWORD` in the environment when starting the mirror container.

## Point the Docker daemon at it

Merge [`templates/daemon-mirror.json`](../templates/daemon-mirror.json) into `/etc/docker/daemon.json` inside the WSL distro instead of overwriting existing daemon settings:

```bash
if [ -f /etc/docker/daemon.json ]; then
  jq -s '.[0] * .[1]' /etc/docker/daemon.json templates/daemon-mirror.json \
    | sudo tee /etc/docker/daemon.json.tmp >/dev/null \
    && sudo mv /etc/docker/daemon.json.tmp /etc/docker/daemon.json
else
  sudo cp templates/daemon-mirror.json /etc/docker/daemon.json
fi
```

This keeps existing keys intact while adding:

```json
{
  "registry-mirrors": ["http://127.0.0.1:5001"]
}
```

Then `sudo systemctl restart docker`. `docker pull alpine` now goes through the mirror.

`registry-mirrors` entries on `127.0.0.0/8` are treated as insecure automatically — no
TLS setup needed for this local-only deployment.

## Limits — read before scaling this up

From the [official docs](https://docs.docker.com/docker-hub/image-library/mirror/):

1. **Read-only.** You cannot push to a pull-through cache; it only serves cached pulls.
   Your own images and the buildcache ref live in a *separate* registry
   ([docker-compose.registry.yml](../cache-stack/docker-compose.registry.yml)) — that's
   why this kit ships two compose files.
2. **Single upstream.** One mirror proxies exactly one upstream registry. Images from
   `ghcr.io`, `quay.io` etc. bypass it.
3. **It only caches what flows through it** — a teammate must pull a tag at least once
   before it exists in the mirror.

If you need multi-upstream, push-through, or team-wide deployment, graduate to
[Harbor proxy cache](https://goharbor.io/docs/main/administration/configure-proxy-cache/)
or [rpardini/docker-registry-proxy](https://github.com/rpardini/docker-registry-proxy) —
out of scope for this kit's local-first design.

## Testing it

```bash
docker compose -f cache-stack/docker-compose.mirror.yml up -d
docker pull alpine:3.24                 # first pull: fetched via mirror, cached
docker compose -f cache-stack/docker-compose.mirror.yml down
docker compose -f cache-stack/docker-compose.mirror.yml up -d
docker rmi alpine:3.24
time docker pull alpine:3.24            # second pull: served from local disk
```
