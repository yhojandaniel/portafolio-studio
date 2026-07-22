#!/usr/bin/env bash
#
# hw-agent.sh — Publica en el NAS si el host tiene el Arduino conectado.
#
# El Arduino está enchufado al host de virtualización, mientras que la aplicación
# corre en contenedores dentro de vm-app1/vm-app2, que no ven los dispositivos del
# host. Este agente cierra ese hueco usando el almacenamiento que ambos ya
# comparten: escribe un pequeño informe en el NAS y la aplicación lo lee para
# encender en verde el nodo Arduino de la maqueta de red.
#
# El archivo empieza por punto, así que no aparece en el listado de archivos del
# portal. Lleva marca de tiempo: si el agente se detiene, la aplicación deja de dar
# por presente la placa en lugar de mostrarla conectada para siempre.
#
# Uso:
#   ./hw-agent.sh              # bucle, informa cada 10 s
#   ./hw-agent.sh --once       # un solo informe
set -euo pipefail

# El informe se escribe en el NAS a través del contenedor de la aplicación: el
# export usa root_squash, así que el usuario administrador de las VM no puede
# escribir en la carpeta (propiedad de nobody), pero el root del contenedor sí,
# porque queda mapeado precisamente a nobody. Evita pedir sudo en cada informe.
APP_SSH="${APP_SSH:-sysadmin@10.0.50.21}"
CONTENEDOR="${CONTENEDOR:-portafolio-app-portafolio-1}"
DESTINO="${DESTINO:-/data/files/.hardware.json}"
INTERVALO="${INTERVALO:-10}"

detectar() {
    # Primero un puerto serie real; si no, la presencia del adaptador en el bus USB
    # (por si el módulo aún no creó el dispositivo).
    local p
    p=$(ls /dev/ttyUSB* /dev/ttyACM* 2>/dev/null | head -1 || true)
    if [ -n "$p" ]; then
        echo "$p"
    elif lsusb 2>/dev/null | grep -qiE "1a86:7523|arduino|2341:|2a03:"; then
        echo "usb-sin-puerto"
    else
        echo ""
    fi
}

publicar() {
    local puerto="$1" presente="false"
    [ -n "$puerto" ] && [ "$puerto" != "usb-sin-puerto" ] && presente="true"
    printf '{"arduino":%s,"puerto":%s,"host":"%s","ts":%s}\n' \
        "$presente" \
        "$([ -n "$puerto" ] && printf '"%s"' "$puerto" || echo null)" \
        "$(hostname)" "$(date +%s)" \
    | ssh -o BatchMode=yes -o ConnectTimeout=6 "$APP_SSH" \
        "docker exec -i ${CONTENEDOR} sh -c 'cat > ${DESTINO}.tmp && mv ${DESTINO}.tmp ${DESTINO}'"
}

informe() {
    local puerto estado
    puerto="$(detectar)"
    if publicar "$puerto"; then
        estado="${puerto:-no detectado}"
        echo "[$(date +%T)] Arduino: ${estado}"
    else
        echo "[$(date +%T)] no se pudo publicar en el NAS (¿app1 accesible?)" >&2
    fi
}

if [ "${1:-}" = "--once" ]; then
    informe
else
    echo "Informando cada ${INTERVALO}s a ${APP_SSH} -> ${DESTINO} (Ctrl-C para salir)"
    while true; do informe || true; sleep "$INTERVALO"; done
fi
