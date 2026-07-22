#!/usr/bin/env bash
#
# setup-nas-app.sh — Conecta la app del portal con el NAS (vm-nas) por NFS.
#
# Prepara el directorio compartido en el NAS y lo monta en app1 y app2, de modo que
# los dos nodos vean los MISMOS archivos: lo que sube un empleado por HAProxy queda
# en el RAID1 de vm-nas y se descarga igual por el otro nodo o desde el portal remoto.
#
#   vm-nas   10.0.50.40  export /srv/nas/nfs   (RAID1 md0)
#   app1/2   montan      /srv/nas              -> compose usa /srv/nas/portafolio
#
# Corre en el HOST KVM. Pide la contraseña de sudo de cada VM (sesión interactiva).
#
# Uso:
#   ./scripts/setup-nas-app.sh              # nas + app1 + app2
#   ./scripts/setup-nas-app.sh vm-app1      # solo un nodo de app (el NAS ya listo)
set -euo pipefail

SSH_USER="sysadmin"
NAS_IP="10.0.50.40"
EXPORT="/srv/nas/nfs"
MOUNT="/srv/nas"
SUBDIR="portafolio"
declare -A NODES=( [vm-app1]=10.0.50.21 [vm-app2]=10.0.50.22 )

if [ "$#" -gt 0 ]; then TARGETS=("$@"); else TARGETS=(vm-app1 vm-app2); fi

run_remote() {   # run_remote <ip> <etiqueta> <script>
    local ip="$1" tag="$2" script="$3" tmp
    tmp="/tmp/${tag}-$$.sh"
    printf '%s\n' "$script" | ssh -o StrictHostKeyChecking=accept-new "${SSH_USER}@${ip}" "cat > $tmp"
    # se propaga el código de salida del bloque remoto (no el del rm)
    ssh -t "${SSH_USER}@${ip}" "sudo bash $tmp; rc=\$?; rm -f $tmp; exit \$rc"
}

# ---- 1) NAS: carpeta del portal dentro del export -------------------------
# root_squash mapea al root del contenedor a nobody:nogroup, así que la carpeta
# debe pertenecer a nobody:nogroup para que la app pueda escribir.
# Sin este paso los montajes de app1/app2 quedan sin destino donde escribir, así
# que un fallo aquí (p. ej. sudo rechazado) aborta el script.
echo "==> vm-nas ($NAS_IP): preparando ${EXPORT}/${SUBDIR}"
if ! run_remote "$NAS_IP" nas-setup "
set -e
mkdir -p ${EXPORT}/${SUBDIR}
chown nobody:nogroup ${EXPORT}/${SUBDIR}
chmod 2775 ${EXPORT}/${SUBDIR}
exportfs -ra || true
ls -ld ${EXPORT}/${SUBDIR}
"; then
    echo
    echo "!! No se pudo preparar el NAS (¿contraseña de sudo en vm-nas?)." >&2
    echo "   Reset sin reiniciar la VM:  virsh set-user-password vm-nas ${SSH_USER} '<nueva>'" >&2
    exit 1
fi

# ---- 2) app1/app2: nfs-common + montaje persistente -----------------------
FSTAB_LINE="${NAS_IP}:${EXPORT}  ${MOUNT}  nfs4  defaults,_netdev,vers=4.2,soft,timeo=50,retrans=2  0  0"
for name in "${TARGETS[@]}"; do
    ip="${NODES[$name]:-}"
    [ -n "$ip" ] || { echo "!! nodo desconocido: $name (usa vm-app1 / vm-app2)"; continue; }
    echo "=================================================="
    echo "==> $name ($ip): montando NFS ${NAS_IP}:${EXPORT} en ${MOUNT}"
    run_remote "$ip" nas-mount "
set -e
command -v mount.nfs4 >/dev/null || DEBIAN_FRONTEND=noninteractive apt-get install -y nfs-common >/dev/null
mkdir -p ${MOUNT}
grep -q '^${NAS_IP}:${EXPORT}' /etc/fstab || echo '${FSTAB_LINE}' >> /etc/fstab
mountpoint -q ${MOUNT} || mount ${MOUNT}
findmnt -no SOURCE,TARGET,FSTYPE ${MOUNT}
# prueba real de escritura desde el nodo (lo mismo que hará el contenedor)
su -s /bin/bash -c 'touch ${MOUNT}/${SUBDIR}/.probe-${name} && rm -f ${MOUNT}/${SUBDIR}/.probe-${name}' nobody \
  && echo '    escritura NFS: OK' || echo '    !! escritura NFS FALLÓ (revisa root_squash/permisos)'
"
done

echo "=================================================="
echo "NAS listo. Ahora redespliega la app para que tome el volumen:"
echo "  ./scripts/deploy-portafolio-app.sh"
