#!/usr/bin/env bash
#
# seed-demo-data.sh — Carga la cartera de clientes de demostración en vm-db.
#
# Copia configs/scripts-vm/seed-clientes.sql a vm-db y lo ejecuta: amplía la tabla
# `clientes` con los campos comerciales del portal y agrega 20 clientes de ejemplo.
# Es idempotente (no duplica filas ni pisa las altas hechas durante la demo).
#
# Corre en el HOST KVM. Toma PGPASS_PORTAFOLIO de docs/unidad-4/cloud/secrets.env
# (el mismo que usa bridge-sync.sh); si no está, pregunta la contraseña.
set -euo pipefail

BASE_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
SQL="$BASE_DIR/configs/scripts-vm/seed-clientes.sql"
SECRETS="$BASE_DIR/docs/unidad-4/cloud/secrets.env"
DB_SSH="sysadmin@10.0.50.30"
DB_USER="port_app"
DB_NAME="portafolio"
# El ufw de vm-db acepta SSH solo desde vm-infra (Unidad III), así que el host
# entra por salto: host -> vm-infra (10.0.50.10) -> vm-db.
JUMP="sysadmin@10.0.50.10"
SSH_OPTS=(-J "$JUMP" -o StrictHostKeyChecking=accept-new)

[ -f "$SQL" ] || { echo "ERROR: no existe $SQL" >&2; exit 1; }
# shellcheck disable=SC1090
[ -f "$SECRETS" ] && source "$SECRETS"
if [ -z "${PGPASS_PORTAFOLIO:-}" ]; then
    read -rsp "Contraseña de ${DB_USER}@${DB_NAME}: " PGPASS_PORTAFOLIO; echo
fi

echo "==> copiando seed a vm-db (salto por vm-infra)"
scp -q "${SSH_OPTS[@]}" "$SQL" "${DB_SSH}:/tmp/seed-clientes.sql"

echo "==> ejecutando seed como $DB_USER"
if ssh "${SSH_OPTS[@]}" "$DB_SSH" "PGPASSWORD='$PGPASS_PORTAFOLIO' psql -h 127.0.0.1 -U $DB_USER -d $DB_NAME -v ON_ERROR_STOP=1 -f /tmp/seed-clientes.sql"; then
    ssh "${SSH_OPTS[@]}" "$DB_SSH" "rm -f /tmp/seed-clientes.sql"
else
    # Si la tabla no es de port_app, el ALTER falla por permisos: se repite como
    # superusuario y se le devuelven los privilegios a la app.
    echo "!! el seed falló como $DB_USER (probable falta de permisos); reintento como postgres"
    ssh -t "${SSH_OPTS[@]}" "$DB_SSH" "sudo -u postgres psql -d $DB_NAME -v ON_ERROR_STOP=1 -f /tmp/seed-clientes.sql \
        && sudo -u postgres psql -d $DB_NAME -c 'GRANT SELECT, INSERT, UPDATE, DELETE ON clientes TO $DB_USER' \
        ; rm -f /tmp/seed-clientes.sql"
fi

echo
echo "Listo. Verifica en el portal: https://10.0.50.10  (empleado / studio2026)"
