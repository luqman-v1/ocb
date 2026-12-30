# setup/ — reproducible deployment for a fresh server

Everything needed to stand up the bridge with **smooth egress rotation**:
one bridge process, three independent egresses (warp1 → warp2 → tor).
On a quota 429 the same client request walks to the next egress
in-process; the client only sees a 429 when every entry is spent and the
last-resort warp rotation also fails.

## Files

| File | Purpose |
|---|---|
| `docker-compose.yml` | Full stack: bridge + `warp` + `warp2` + `tor` + internal docker-socket-proxy for the rotator hop |
| `.env.example` | Copy to `.env` and edit (image tag, optional license, tor password) |
| `casaos/warp2/docker-compose.yml` | CasaOS app definition that gives `warp2` its own tile |
| `casaos/ocb-tor/docker-compose.yml` | CasaOS app definition for the tor tile |
| `register-casaos-tiles.sh` | Installs the CasaOS apps and recreates the containers from them so the tiles appear |
| `verify.sh` | Read-only checks: pool health, distinct exit IPs, one inference ping |

## Quick start (plain Docker host)

```bash
cp setup/docker-compose.yml docker-compose.yml
cp setup/.env.example .env        # edit TOR_PASSWORD / OCB_TAG
docker compose up -d
bash setup/verify.sh
```

Clients: base URL `http://127.0.0.1:20129/v1`, API key `public`.

## How rotation works

1. **Pool walk (normal case).** `priority-failover` burns warp1 first.
   A quota 429 parks warp1 for its `Retry-After` window and the *same*
   request retries through warp2, then tor. Capacity 429s (busy model)
   pass through untouched — no IP fixes those.
2. **Watchdog.** Every 60s the bridge trace-pings (`cdn-cgi/trace`, no
   inference allowance spent) every parked entry's exit IP. A changed
   address means a fresh allowance → the entry un-parks immediately.
   A `GET /v1/models` ping cannot prove quota either way, which is why
   the watchdog never uses one.
3. **Rotator (last resort).** When *every* entry is parked, the bridge
   restarts the preferred entry's tunnel (`warp` here) via the internal
   docker-socket-proxy and retries through it. The rotate command must
   target the first pool entry: the exit-IP probe and the retry both
   leave through it.

## Egress independence — verifying the IPs actually differ

Two WARP tunnels on one host usually get distinct IPv6 `/64`s (MASQUE)
but can share the pinned IPv4 egress. Check what upstream really sees:

```bash
for w in warp warp2 tor; do
  echo "== $w"
  docker compose exec -T $w sh -c \
    'curl -x http://127.0.0.1:1080 -s https://www.cloudflare.com/cdn-cgi/trace | grep -E "^(ip|warp)"' \
    || docker compose exec -T $w sh -c \
    'curl -x http://127.0.0.1:8118 -s https://www.cloudflare.com/cdn-cgi/trace | grep -E "^(ip|warp)"'
done
```

- Different `ip=` → allowances are independent. Done.
- Same IPv4 but different IPv6 → fine; upstream keys on the connection's
  address family actually used (IPv6 with MASQUE).
- Identical everywhere → warp2 adds no quota. Fixes, in order: drop any
  shared `WARP_LICENSE_KEY` from warp2 (fresh device), force MASQUE
  (`warp-cli tunnel protocol set MASQUE`), or point the third entry at a
  genuinely independent proxy (another host/VPS). Restarting does **not**
  rotate a pinned IPv4 egress.

## CasaOS tiles

CasaOS builds its app grid from the compose labels of running containers:
a tile appears only when the container was created from
`/var/lib/casaos/apps/<app_id>/docker-compose.yml` with an `x-casaos`
block (`store_app_id` = directory name). Containers created elsewhere
merge into that project's tile, and `docker run` containers show as
legacy tiles named by container ID.

```bash
bash setup/register-casaos-tiles.sh
```

This installs `setup/casaos/{warp2,ocb-tor}` as apps `warp2_casaos` /
`ocbtor_casaos`, recreates the containers from there (bind-mounted state
survives), and restarts `casaos-app-management`. The bridge itself can
stay in its own compose project — only the two tunnel containers move.
Note the data dirs the templates bind-mount (`/opt/ocb/warp2-data`,
`/opt/ocb/tor-data/{etc,lib}`); adjust to your layout before running.

Do **not** hand-edit `/var/lib/casaos/1/app_order.json` to fake a tile:
the service rewrites it from its own scan on restart.

## Upgrading the bridge

The image is the unit of deployment (`AUTO_UPDATE=0` in compose):

```bash
OCB_TAG=<version> docker compose pull bridge && docker compose up -d bridge
bun transport-fingerprint.js --check   # inside the image, before trusting a pull
```

## Rollback

The previous image tag stays pullable; `bridge-state` / `bridge-cache`
volumes are plain JSON under the volume mount. Pin `OCB_TAG` back and
`docker compose up -d bridge` to revert.
