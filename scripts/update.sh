#!/usr/bin/env bash
# Zieht neue Images (Pinchflat bringt yt-dlp mit) und startet geänderte Container neu.
set -euo pipefail
COMPOSE_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")/../compose" && pwd)"
echo "[update] $(date -Is)"
docker compose --project-directory "$COMPOSE_DIR" pull -q
docker compose --project-directory "$COMPOSE_DIR" up -d
docker image prune -f
