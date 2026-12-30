#!/usr/bin/env bash
# verify.sh — read-only smoke checks for the triple-egress deployment.
# Spends exactly one tiny inference call (the bridge folds it internally).
# Usage: bash setup/verify.sh [port]     (default 20129)

set -u
PORT="${1:-20129}"
BASE="http://127.0.0.1:$PORT"
fail=0
note() { echo "== $*"; }
bad() { echo "FAIL: $*"; fail=1; }

note "health / pool"
HEALTH="$(curl -fsS --max-time 10 "$BASE/health")" || { bad "bridge not answering on $BASE"; exit 1; }
echo "$HEALTH" | python3 -c '
import json, sys
h = json.load(sys.stdin)
eg = h.get("egress") or {}
pool = (eg.get("proxy") or {}).get("pool") or eg.get("pool") or {}
print(" mode:", eg.get("mode") or (eg.get("proxy") or {}).get("mode"))
print(" pool:", {k: pool.get(k) for k in ("enabled", "ready", "cooling", "strategy")})
for e in pool.get("entries") or []:
    print("  -", e.get("label"), e.get("host"), e.get("state"))
r = eg.get("rotator") or {}
print(" rotator:", {k: r.get(k) for k in ("enabled", "provider", "rotations")})
' || bad "health JSON unparsable"

note "egress IPs (must differ per tunnel)"
for svc in warp warp2; do
  ip="$(docker compose exec -T "$svc" sh -c 'curl -x http://127.0.0.1:1080 -s --max-time 12 https://www.cloudflare.com/cdn-cgi/trace' 2>/dev/null | grep '^ip=' | cut -d= -f2)"
  echo " $svc: ${ip:-<unreachable>}"
done
tip="$(docker compose exec -T tor sh -c 'curl -x http://127.0.0.1:8118 -s --max-time 15 https://www.cloudflare.com/cdn-cgi/trace' 2>/dev/null | grep '^ip=' | cut -d= -f2)"
echo " tor: ${tip:-<unreachable>}"

note "inference ping (1 tiny streamed call)"
MODEL="$(curl -fsS --max-time 10 "$BASE/v1/models" | python3 -c 'import json,sys; d=json.load(sys.stdin); print((d.get("data") or [{}])[0].get("id", "big-pickle"))' 2>/dev/null || echo big-pickle)"
CODE="$(curl -s --max-time 90 -o /dev/null -w '%{http_code}' "$BASE/v1/chat/completions" \
  -H 'Content-Type: application/json' \
  -d "{\"model\":\"$MODEL\",\"stream\":true,\"max_tokens\":8,\"messages\":[{\"role\":\"user\",\"content\":\"Reply OK\"}]}")"
echo " model=$MODEL HTTP=$CODE"
[ "$CODE" = "200" ] || bad "inference ping returned HTTP $CODE"

if [ "$fail" = "0" ]; then echo "OK: deployment healthy"; else echo "SOME CHECKS FAILED (see above)"; exit 1; fi
