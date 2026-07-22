#!/usr/bin/env bash
#
# platform-tunnel.sh — Túnel de la PLATAFORMA (Modelo híbrido, puerta cloud -> sede).
#
# Publica la sede (HAProxy 10.0.50.10:8080) en el nodo cloud como 127.0.0.1:18000.
# nginx del cloud usa ese puerto como upstream PRIMARIO; si el túnel cae, hace
# failover automático al fallback k3s (solo lectura). El enlace se INICIA aquí
# (host KVM) hacia afuera -> NAT-friendly.
#
# Corre en el HOST KVM. Mantenlo vivo durante la demo (reconecta solo).
#
# Uso:
#   ./platform-tunnel.sh          # túnel persistente con reconexión
#   ./platform-tunnel.sh --once   # un solo intento (primer plano)
set -euo pipefail
cd "$(dirname "$0")"
# shellcheck disable=SC1091
source ./cloud-state.env      # EIP
KEY=./portafolio-key.pem
SEDE="10.0.50.10:8080"        # HAProxy frontend plano (web_plain)
CLOUD_PORT=18000              # puerto que nginx del cloud espera como primario

OPTS=(-i "$KEY" -o StrictHostKeyChecking=no -o ExitOnForwardFailure=yes
      -o ServerAliveInterval=15 -o ServerAliveCountMax=3
      -N -R "${CLOUD_PORT}:${SEDE}" "ubuntu@${EIP}")

# Antes de conectar, libera un listener zombi de :CLOUD_PORT en el EC2 (queda si un
# túnel anterior murió abruptamente y sshd aún no lo reapó). Evita el
# "remote port forwarding failed for listen port".
pre_clear(){
    ssh -i "$KEY" -o StrictHostKeyChecking=no -o ConnectTimeout=6 "ubuntu@${EIP}" \
        "sudo fuser -k ${CLOUD_PORT}/tcp >/dev/null 2>&1 || true" 2>/dev/null || true
}

if [ "${1:-}" = "--once" ]; then
    echo "Túnel sede($SEDE) -> cloud:$CLOUD_PORT (un intento). Ctrl-C = simular corte."
    pre_clear
    exec ssh "${OPTS[@]}"
fi

echo "Túnel PLATAFORMA activo: sede($SEDE) -> cloud($EIP):$CLOUD_PORT"
echo "Reconecta solo. Ctrl-C para simular 'sin internet' (cloud cae a fallback read-only)."
while true; do
    pre_clear
    ssh "${OPTS[@]}" || true
    echo "[$(date +%T)] túnel caído; reintento en 5s…"
    sleep 5 2>/dev/null || true
done
