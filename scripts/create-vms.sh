#!/usr/bin/env bash
#
# create-vms.sh — Crea las VMs del laboratorio con autoinstall (subiquity/cloud-init NoCloud).
#
# Uso:
#   ./scripts/create-vms.sh              # crea las 5 VMs
#   ./scripts/create-vms.sh vm-infra     # crea solo las VMs indicadas
#
# Requisitos: virt-install, qemu-img, genisoimage, red 'portafolio-net' activa,
#             ISO en isos/ y archivos en configs/autoinstall/<vm>/.
set -euo pipefail

BASE_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
ISO="$BASE_DIR/isos/ubuntu-22.04.5-live-server-amd64.iso"
VMS_DIR="$BASE_DIR/vms"
AUTO_DIR="$BASE_DIR/configs/autoinstall"
NETWORK="portafolio-net"
CONNECT="qemu:///system"

ALL_VMS=(vm-infra vm-app1 vm-app2 vm-db vm-nas)
declare -A RAM=(  [vm-infra]=4096 [vm-app1]=2560 [vm-app2]=2560 [vm-db]=2560 [vm-nas]=1536 )
declare -A VCPU=( [vm-infra]=2    [vm-app1]=2    [vm-app2]=2    [vm-db]=2    [vm-nas]=1    )
declare -A DISK=( [vm-infra]=15   [vm-app1]=12   [vm-app2]=12   [vm-db]=15   [vm-nas]=8    )

VMS=("${@:-${ALL_VMS[@]}}")

# --- Comprobaciones previas -------------------------------------------------
[ -f "$ISO" ] || { echo "ERROR: falta la ISO: $ISO" >&2; exit 1; }
virsh -c "$CONNECT" net-info "$NETWORK" >/dev/null 2>&1 \
    || { echo "ERROR: la red '$NETWORK' no existe. Ejecuta: virsh net-define configs/portafolio-net.xml && virsh net-start $NETWORK" >&2; exit 1; }

# qemu corre como usuario 'libvirt-qemu': necesita atravesar los directorios
# hasta los discos/ISO (el home suele estar en 700/750).
dir="$VMS_DIR"
while [ "$dir" != "/" ]; do
    setfacl -m u:libvirt-qemu:x "$dir" 2>/dev/null || true
    dir="$(dirname "$dir")"
done
setfacl -m u:libvirt-qemu:rx "$VMS_DIR" "$BASE_DIR/isos" 2>/dev/null || true

# --- Creación ----------------------------------------------------------------
for vm in "${VMS[@]}"; do
    if virsh -c "$CONNECT" dominfo "$vm" >/dev/null 2>&1; then
        echo ">> $vm ya existe, se omite."
        continue
    fi
    [ -f "$AUTO_DIR/$vm/user-data" ] || { echo "ERROR: falta $AUTO_DIR/$vm/user-data" >&2; exit 1; }

    echo ">> Creando disco principal de $vm (${DISK[$vm]}G)..."
    qemu-img create -f qcow2 "$VMS_DIR/$vm.qcow2" "${DISK[$vm]}G"

    echo ">> Generando seed cloud-init de $vm..."
    genisoimage -quiet -output "$VMS_DIR/seed-$vm.iso" -volid cidata -joliet -rock \
        "$AUTO_DIR/$vm/user-data" "$AUTO_DIR/$vm/meta-data"

    EXTRA_DISKS=()
    if [ "$vm" = "vm-nas" ]; then
        for n in 1 2; do
            qemu-img create -f qcow2 "$VMS_DIR/vm-nas-raid$n.qcow2" 2G
            EXTRA_DISKS+=(--disk "path=$VMS_DIR/vm-nas-raid$n.qcow2,format=qcow2,bus=virtio")
        done
    fi

    echo ">> Lanzando instalación desatendida de $vm..."
    virt-install \
        --connect "$CONNECT" \
        --name "$vm" \
        --memory "${RAM[$vm]}" \
        --vcpus "${VCPU[$vm]}" \
        --os-variant ubuntu22.04 \
        --disk "path=$VMS_DIR/$vm.qcow2,format=qcow2,bus=virtio" \
        "${EXTRA_DISKS[@]}" \
        --disk "path=$VMS_DIR/seed-$vm.iso,device=cdrom" \
        --network "network=$NETWORK,model=virtio" \
        --location "$ISO,kernel=casper/vmlinuz,initrd=casper/initrd" \
        --extra-args 'autoinstall ds=nocloud console=ttyS0,115200n8' \
        --graphics none \
        --console pty,target_type=serial \
        --noautoconsole \
        --wait -1

    echo ">> $vm instalada y arrancada."
done

echo
echo "Instalaciones lanzadas. Seguimiento:"
echo "  virsh -c $CONNECT list --all"
echo "  virsh -c $CONNECT console <vm>   (salir: Ctrl+])"
