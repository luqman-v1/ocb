#!/usr/bin/env bash
# register-casaos-tiles.sh — make warp2 / ocb-tor appear as CasaOS app tiles.
#
# CasaOS builds its app grid from the compose labels of RUNNING containers:
# an app tile exists only when the container was created from a compose
# file under /var/lib/casaos/apps/<app_id>/ (project name == app id, with an
# x-casaos block). A container started from elsewhere (e.g. /opt/ocb/compose)
# merges into that project's tile — or, with no compose labels at all
# (docker run), shows up as a legacy tile named by its container ID.
#
# This script, run from the repo checkout on the CasaOS host:
#   1. installs the two app composes from setup/casaos/ into
#      /var/lib/casaos/apps/{warp2_casaos,ocbtor_casaos}/
#   2. recreates the warp2 and ocb-tor containers FROM those app dirs, so
#      their compose labels point at the CasaOS apps (state bind mounts are
#      preserved, so tunnel/Tor state survives)
#   3. restarts casaos-app-management so it rescans
#
# WARNING: recreating warp2 drops its tunnel for ~20-30s while MASQUE
# reconnects. The bridge pool simply reports warp2 cooling meanwhile; no
# client request fails because of it. Run it when traffic is quiet.
#
# Usage:  bash setup/register-casaos-tiles.sh
#         (Warp2 data dir / tor data dirs can be overridden below.)

set -euo pipefail

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
APPS_SRC="$SCRIPT_DIR/casaos"
APPS_DST="/var/lib/casaos/apps"

WARP2_DATA="${WARP2_DATA:-/opt/ocb/warp2-data}"
TOR_DATA="${TOR_DATA:-/opt/ocb/tor-data}"

command -v docker >/dev/null || { echo "docker not found" >&2; exit 1; }
[ -d "$APPS_DST" ] || { echo "CasaOS app dir $APPS_DST not found — is this a CasaOS host?" >&2; exit 1; }

echo "== installing CasaOS app composes"
for app in warp2_casaos ocbtor_casaos; do
  src="$APPS_SRC/${app%_casaos}"
  [ -f "$src/docker-compose.yml" ] || { echo "missing $src/docker-compose.yml" >&2; exit 1; }
  mkdir -p "$APPS_DST/$app"
  cp "$src/docker-compose.yml" "$APPS_DST/$app/docker-compose.yml"
  chmod 600 "$APPS_DST/$app/docker-compose.yml"
done

# The casaos composes bind-mount host paths; make sure the host dirs exist
# and match what the templates expect (adjust the templates if your layout
# differs — compose config will fail loudly otherwise).
mkdir -p "$WARP2_DATA" "$TOR_DATA/etc" "$TOR_DATA/lib"

echo "== validating composes"
docker compose -f "$APPS_DST/warp2_casaos/docker-compose.yml" config -q
docker compose -f "$APPS_DST/ocbtor_casaos/docker-compose.yml" config -q

echo "== recreating warp2 from CasaOS app dir (tunnel drops ~20-30s)"
# Stop and remove the old container however it was created; the state dir
# bind mount carries the tunnel registration over.
docker rm -f warp2 >/dev/null 2>&1 || true
docker compose -f "$APPS_DST/warp2_casaos/docker-compose.yml" up -d

echo "== recreating ocb-tor from CasaOS app dir"
docker rm -f ocb-tor >/dev/null 2>&1 || true
docker compose -f "$APPS_DST/ocbtor_casaos/docker-compose.yml" up -d

echo "== restarting casaos-app-management"
systemctl restart casaos-app-management || \
  echo "WARN: systemctl restart failed; restart the CasaOS app-management service manually"

echo "== done. Refresh CasaOS (Ctrl+F5); tiles 'warp2' and 'ocb-tor' should appear."
echo "   warp2 labels now:"
docker inspect warp2 --format '{{index .Config.Labels "com.docker.compose.project"}} / {{index .Config.Labels "com.docker.compose.project.working_dir"}}' || true
