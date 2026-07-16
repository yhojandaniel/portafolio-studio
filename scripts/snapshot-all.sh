#!/usr/bin/env bash
#
# snapshot-all.sh — Crea un snapshot de las 5 VMs del laboratorio.
#
# Uso:
#   ./scripts/snapshot-all.sh [nombre] [descripcion]
#
# Ejemplos:
#   ./scripts/snapshot-all.sh                                # nombre automático con fecha
#   ./scripts/snapshot-all.sh pre-unidad2 "Antes de configurar bind9 y DHCP"
set -euo pipefail

CONNECT="qemu:///system"
VMS=(vm-infra vm-app1 vm-app2 vm-db vm-nas)

NAME="${1:-snap-$(date +%Y%m%d-%H%M)}"
DESC="${2:-Snapshot creado el $(date '+%Y-%m-%d %H:%M')}"

for vm in "${VMS[@]}"; do
    if ! virsh -c "$CONNECT" dominfo "$vm" >/dev/null 2>&1; then
        echo ">> $vm no existe, se omite."
        continue
    fi
    echo ">> Snapshot de $vm: $NAME"
    virsh -c "$CONNECT" snapshot-create-as "$vm" "$NAME" "$DESC" --atomic
done

echo
echo "Snapshots existentes:"
for vm in "${VMS[@]}"; do
    virsh -c "$CONNECT" dominfo "$vm" >/dev/null 2>&1 || continue
    echo "--- $vm"
    virsh -c "$CONNECT" snapshot-list "$vm"
done
