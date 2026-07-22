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
NAS_SSH="sysadmin@10.0.50.40"
# vm-db solo acepta SSH desde vm-infra (ufw, Unidad III): se entra por salto.
DB_OPTS=(-J sysadmin@10.0.50.10 -o BatchMode=yes -o ConnectTimeout=6)
NAS_DIR="/srv/nas/nfs/portafolio"     # carpeta del portal dentro del export NFS
DB_USER="port_app"
DB_NAME="portafolio"

# empuja un JSON al nodo cloud (hostPath que monta el pod del fallback)
push_cloud() {   # push_cloud <archivo-destino>
    ssh -i "$KEY" -o StrictHostKeyChecking=no "ubuntu@$EIP" \
        "sudo mkdir -p /srv/portafolio-data && sudo tee /srv/portafolio-data/$1 >/dev/null"
}

pull_and_push() {
    # 1) extrae clientes como JSON desde vm-db (psql json_agg, local en la VM).
    #    to_jsonb(c) lleva todas las columnas: empresa, proyecto, estado, presupuesto…
    local json
    json=$(ssh "${DB_OPTS[@]}" "$DB_SSH" \
        "PGPASSWORD='$PGPASS_PORTAFOLIO' psql -h 127.0.0.1 -U $DB_USER -d $DB_NAME -Atc \
         \"SELECT COALESCE(json_agg(to_jsonb(c) ORDER BY c.id),'[]'::json) FROM clientes c\"")
    # 2) envuelve con timestamp y empuja al nodo cloud (el puente)
    local ts payload
    ts=$(date -u +%Y-%m-%dT%H:%M:%S+00:00)
    payload=$(jq -n --argjson c "$json" --arg t "$ts" '{synced_at:$t, clientes:$c}')
    echo "$payload" | push_cloud clientes.json
    echo "[$(date +%T)] sync OK: $(echo "$json" | jq 'length') registros -> https://jhojandje.duckdns.org"
}

# Inventario del NAS: nombre, tamaño y fecha de cada archivo del portal, más quién
# lo subió (metadatos que deja la app). El contenido NO viaja: el fallback solo
# muestra qué hay en la sede, coherente con el modelo single-writer.
pull_and_push_files() {
    local listing meta json ts payload
    # %Ts = mtime en epoch; jq lo pasa a ISO-8601 UTC (formatear en find deja
    # nanosegundos pegados al segundo y el navegador no puede parsearlo).
    listing=$(ssh -o BatchMode=yes -o ConnectTimeout=6 "$NAS_SSH" \
        "find $NAS_DIR -maxdepth 1 -type f ! -name '.*' -printf '%f\t%s\t%Ts\n' 2>/dev/null | sort")
    meta=$(ssh -o BatchMode=yes -o ConnectTimeout=6 "$NAS_SSH" \
        "cat $NAS_DIR/.portafolio-meta.json 2>/dev/null || echo '{}'")
    json=$(printf '%s' "$listing" | jq -R -s --argjson m "$meta" '
        split("\n") | map(select(length > 0) | split("\t")
        | {nombre:.[0], bytes:(.[1]|tonumber), modificado:(.[2]|tonumber|todate)})
        | map(. + {subido_por: ($m[.nombre].por // null)})')
    ts=$(date -u +%Y-%m-%dT%H:%M:%S+00:00)
    payload=$(jq -n --argjson a "$json" --arg t "$ts" '{synced_at:$t, archivos:$a}')
    echo "$payload" | push_cloud archivos.json
    echo "[$(date +%T)] inventario NAS: $(echo "$json" | jq 'length') archivos"
}

sync_todo() {
    pull_and_push
    pull_and_push_files || echo "[$(date +%T)] NAS no disponible (inventario sin actualizar)"
}

if [ "${1:-}" = "--loop" ]; then
    INT="${2:-30}"
    echo "Sync en bucle cada ${INT}s (Ctrl-C para simular corte de internet)."
    while true; do sync_todo || echo "[$(date +%T)] enlace caido (sede/red no disponible)"; sleep "$INT"; done
else
    sync_todo
fi
