#!/usr/bin/env bash
#
# deploy-portafolio-app.sh — Distribuye configs/portafolio-app/ a app1/app2 y reconstruye.
#
# Corre en el HOST KVM (tiene ruta a la LAN 10.0.50.0/24 y la key SSH de las VMs).
# Copia el código, reconstruye la imagen portafolio-app:2.0 en cada nodo y verifica salud.
#
# Uso:
#   ./scripts/deploy-portafolio-app.sh              # a app1 y app2
#   ./scripts/deploy-portafolio-app.sh vm-app1      # solo un nodo
set -euo pipefail

BASE_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
SRC="$BASE_DIR/configs/portafolio-app"
SSH_USER="sysadmin"
DEST="/home/${SSH_USER}/portafolio-app"
declare -A NODES=( [vm-app1]=10.0.50.21 [vm-app2]=10.0.50.22 )

if [ "$#" -gt 0 ]; then TARGETS=("$@"); else TARGETS=(vm-app1 vm-app2); fi

[ -d "$SRC" ] || { echo "ERROR: no existe $SRC" >&2; exit 1; }

# Versiona el motor 3D en el HTML con su propio hash: sin esto el navegador puede
# seguir ejecutando una copia antigua tras un despliegue y la maqueta se ve
# desincronizada respecto al portal remoto.
if [ -f "$SRC/static/red3d.js" ]; then
    V=$(md5sum "$SRC/static/red3d.js" | cut -c1-8)
    sed -i -E "s|src=\"/static/red3d\.js(\?v=[^\"]*)?\"|src=\"/static/red3d.js?v=$V\"|" "$SRC/static/index.html"
    echo "==> motor 3D versionado como ?v=$V"
fi
if command -v rsync >/dev/null 2>&1; then COPY=rsync; else COPY=scp; fi
echo "==> Fuente: $SRC"
echo "==> Método de copia: $COPY"

# comando remoto de build (detecta docker compose v2 o docker-compose v1)
BUILD='cd '"$DEST"' && { docker compose version >/dev/null 2>&1 && docker compose up -d --build || docker-compose up -d --build; }'

for name in "${TARGETS[@]}"; do
    ip="${NODES[$name]:-}"
    [ -n "$ip" ] || { echo "!! nodo desconocido: $name (usa vm-app1 / vm-app2)"; continue; }
    echo "=================================================="
    echo "==> $name ($ip)"

    # 1) copiar código
    ssh -o StrictHostKeyChecking=accept-new "${SSH_USER}@${ip}" "mkdir -p '$DEST'"
    if [ "$COPY" = rsync ]; then
        rsync -az --delete --exclude '__pycache__' "$SRC/" "${SSH_USER}@${ip}:${DEST}/"
    else
        scp -q -r "$SRC/." "${SSH_USER}@${ip}:${DEST}/"
    fi
    echo "    código copiado a ${DEST}"

    # 2) reconstruir y levantar
    ssh "${SSH_USER}@${ip}" "$BUILD"
    ssh "${SSH_USER}@${ip}" "cd '$DEST' && (docker compose ps || docker-compose ps)"

    # 3) salud local en el nodo (/health es público). Se espera a que uvicorn abra el
    #    puerto: sin reintentos el primer curl da 000 y aborta el despliegue del otro nodo.
    ssh "${SSH_USER}@${ip}" '
for i in $(seq 1 20); do
    code=$(curl -s -o /dev/null -w "%{http_code}" http://127.0.0.1:8000/health || true)
    [ "$code" = "200" ] && break
    sleep 1
done
echo "    health local -> HTTP $code"'
done

echo "=================================================="
echo "==> Verificación por HAProxy (10.0.50.10):"
curl -sk -o /dev/null -w "    https://10.0.50.10/health -> HTTP %{http_code}\n" https://10.0.50.10/health || true
echo
echo "Listo. Navegador: https://10.0.50.10   (login: empleado / studio2026)"
echo "Si 'docker' da 'permission denied': en la VM -> sudo usermod -aG docker ${SSH_USER} && re-login."
