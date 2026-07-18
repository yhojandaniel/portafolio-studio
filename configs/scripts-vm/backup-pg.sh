#!/bin/bash
# backup-pg.sh — respaldo de la base portafolio con rotacion 7 dias
set -euo pipefail
BACKUP_DIR=/var/backups/postgresql
DB=portafolio
STAMP=$(date +%Y%m%d-%H%M%S)
FILE="$BACKUP_DIR/${DB}-${STAMP}.sql.gz"
mkdir -p "$BACKUP_DIR"
sudo -u postgres pg_dump "$DB" | gzip > "$FILE"
# rotacion: borra respaldos con mas de 7 dias
find "$BACKUP_DIR" -name "${DB}-*.sql.gz" -mtime +7 -delete
echo "$(date '+%F %T') backup OK: $FILE ($(du -h "$FILE" | cut -f1))" >> "$BACKUP_DIR/backup.log"
