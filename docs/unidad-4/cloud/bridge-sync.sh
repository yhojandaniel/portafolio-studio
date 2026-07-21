#!/usr/bin/env bash
#
# bridge-sync.sh — PUENTE sede -> cloud (Opción B: sync por SSH+script).
#
# Extrae los clientes de la sede (PostgreSQL en vm-db) y los publica en el nodo
# cloud como /srv/portafolio-data/clientes.json. La app cloud entonces sirve datos
# REALES de la sede; si el sync se detiene, sigue con la última copia (cacheada).
#
# Se ejecuta en el HOST KVM (tiene ruta a 10.0.50.30 y la key de la EC2).
# El enlace se INICIA hacia afuera (NAT-friendly): el exterior nunca entra a la LAN.
#
# Uso:
#   ./bridge-sync.sh            # un sync puntual
#   ./bridge-sync.sh --loop 30  # sync continuo cada 30 s (para la demo)
#
# Para demostrar "sin internet": corta el bucle (Ctrl-C). La app cloud conserva la
# última copia y su antigüedad (age_seconds) empieza a crecer -> datos cacheados.
# Para volver a fallback puro (sede nunca provista):
#   ssh -i portafolio-key.pem ubuntu@<EIP> 'sudo rm -f /srv/portafolio-data/clientes.json'
set -euo pipefail
cd "$(dirname "$0")"
# shellcheck disable=SC1091
source ./cloud-state.env      # EIP
# shellcheck disable=SC1091
source ./secrets.env          # PGPASS_PORTAFOLIO
KEY=./portafolio-key.pem
DB_SSH="sysadmin@10.0.50.30"
DB_USER="port_app"
DB_NAME="portafolio"

pull_and_push() {
    # 1) extrae clientes como JSON desde vm-db (psql json_agg, local en la VM)
    local json
    json=$(ssh -o BatchMode=yes -o ConnectTimeout=6 "$DB_SSH" \
        "PGPASSWORD='$PGPASS_PORTAFOLIO' psql -h 127.0.0.1 -U $DB_USER -d $DB_NAME -Atc \
         \"SELECT COALESCE(json_agg(json_build_object('id',id,'nombre',nombre) ORDER BY id),'[]'::json) FROM clientes\"")
    # 2) envuelve con timestamp y empuja al nodo cloud (el puente)
    local ts payload
    ts=$(date -u +%Y-%m-%dT%H:%M:%S+00:00)
    payload=$(jq -n --argjson c "$json" --arg t "$ts" '{synced_at:$t, clientes:$c}')
    echo "$payload" | ssh -i "$KEY" -o StrictHostKeyChecking=no "ubuntu@$EIP" \
        'sudo mkdir -p /srv/portafolio-data && sudo tee /srv/portafolio-data/clientes.json >/dev/null'
    echo "[$(date +%T)] sync OK: $(echo "$json" | jq 'length') registros -> https://jhojandje.duckdns.org"
}

if [ "${1:-}" = "--loop" ]; then
    INT="${2:-30}"
    echo "Sync en bucle cada ${INT}s (Ctrl-C para simular corte de internet)."
    while true; do pull_and_push || echo "[$(date +%T)] enlace caido (sede/red no disponible)"; sleep "$INT"; done
else
    pull_and_push
fi
