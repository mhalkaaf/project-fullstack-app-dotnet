#!/usr/bin/env bash
# Dump the OrderFlow database to a compressed file and keep the last N days.
# Connects to PostgreSQL directly (not through PgBouncer), as pg_dump needs a
# session. Run from the repository root, or via cron (see docs/deployment.md):
#
#   deploy/backup-postgres.sh [backup-dir] [days-to-keep]
set -euo pipefail

cd "$(dirname "$0")/.."

BACKUP_DIR="${1:-$HOME/orderflow-backups}"
KEEP_DAYS="${2:-7}"
COMPOSE=(docker compose -f compose.yaml -f compose.prod.yaml --env-file .env.production)

mkdir -p "$BACKUP_DIR"
chmod 700 "$BACKUP_DIR"

file="$BACKUP_DIR/orderflow-$(date -u +%Y%m%dT%H%M%SZ).sql.gz"
tmp="$file.partial"

# Credentials come from the container's own environment, not from this script.
"${COMPOSE[@]}" exec -T postgres sh -c 'pg_dump -U "$POSTGRES_USER" -d "$POSTGRES_DB" --no-owner --clean --if-exists' \
  | gzip -9 > "$tmp"
mv "$tmp" "$file"
chmod 600 "$file"

find "$BACKUP_DIR" -name 'orderflow-*.sql.gz' -type f -mtime +"$KEEP_DAYS" -delete

echo "Backup written: $file ($(du -h "$file" | cut -f1))"
