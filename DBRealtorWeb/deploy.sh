#!/usr/bin/env bash
# deploy.sh — run on the server after git pull
set -euo pipefail

SCRIPT_DIR="$(cd "$(dirname "$0")" && pwd)"
cd "$SCRIPT_DIR"

echo "==> Pulling latest code"
git pull origin master

echo "==> Finding scraper Docker network"
# The scraper's compose project is in ../DBRealtor — get its network name
SCRAPER_NETWORK=$(docker network ls --format '{{.Name}}' | grep -E 'dbrealtor|sreality' | grep default | head -1)
if [[ -z "$SCRAPER_NETWORK" ]]; then
  echo "ERROR: Could not find scraper Docker network. Is the scraper running?"
  echo "       Run: cd ../DBRealtor && docker compose up -d db"
  exit 1
fi
echo "    Using network: $SCRAPER_NETWORK"

echo "==> Building images"
SCRAPER_NETWORK="$SCRAPER_NETWORK" docker compose -f docker-compose.prod.yml build

echo "==> Starting services"
SCRAPER_NETWORK="$SCRAPER_NETWORK" docker compose -f docker-compose.prod.yml up -d

echo "==> Waiting for HTTPS health check"
HEALTH_URL="https://dbrealtor.duckdns.org/health"
HEALTHY=false
for i in $(seq 1 30); do
  if curl -fsS "$HEALTH_URL" > /dev/null 2>&1; then
    HEALTHY=true
    echo "    Portal is healthy over HTTPS"
    break
  fi
  echo "    Attempt $i/30 — waiting for HTTPS certificate and backend..."
  sleep 2
done

if [[ "$HEALTHY" != true ]]; then
  echo "ERROR: HTTPS health check failed: $HEALTH_URL"
  SCRAPER_NETWORK="$SCRAPER_NETWORK" docker compose -f docker-compose.prod.yml \
    logs --tail=100 caddy portal-nginx portal-backend
  exit 1
fi

echo ""
echo "Done. Portal available at https://dbrealtor.duckdns.org"
