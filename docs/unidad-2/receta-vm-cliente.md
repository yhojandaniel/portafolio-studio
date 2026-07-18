# Receta: recrear vm-cliente (prueba DHCP)

VM efímera para demostrar DORA. Ubuntu cloud image, 1G RAM, sin config de
red (cloud-init cae a DHCP en la primera NIC). La imagen base ya está en
`isos/jammy-server-cloudimg-amd64.img` y el seed en `vms/seed-vm-cliente.iso`
(si falta, ver nota al pie).

Desde la raíz del proyecto:

```bash
# 1. Disco fresco desde la imagen base (+resize a 5G)
qemu-img convert -O qcow2 isos/jammy-server-cloudimg-amd64.img vms/vm-cliente.qcow2 \
  && qemu-img resize -q vms/vm-cliente.qcow2 5G

# 2. Crear y arrancar (sin instalación: --import)
virt-install --connect qemu:///system --name vm-cliente \
  --memory 1024 --vcpus 1 --os-variant ubuntu22.04 \
  --disk "path=$PWD/vms/vm-cliente.qcow2,format=qcow2,bus=virtio" \
  --disk "path=$PWD/vms/seed-vm-cliente.iso,device=cdrom" \
  --network network=portafolio-net,model=virtio \
  --graphics none --console pty,target_type=serial \
  --import --noautoconsole
```

En ~1–2 min pide IP por DHCP (ver `journalctl -u isc-dhcp-server -f` en
vm-infra). Entrar: `ssh sysadmin@10.0.50.100` (o la IP que muestre el ACK).

Eliminar al terminar (libera 1G de RAM):

```bash
virsh -c qemu:///system destroy vm-cliente
virsh -c qemu:///system undefine vm-cliente
rm -f vms/vm-cliente.qcow2
ssh-keygen -R <ip-asignada>   # limpia known_hosts
```

Nota: si falta el seed, regenerarlo con `genisoimage -output
vms/seed-vm-cliente.iso -volid cidata -joliet -rock user-data meta-data`
donde `user-data` es un cloud-config mínimo (hostname vm-cliente, usuario
sysadmin con tu llave pública y sudo NOPASSWD) y `meta-data` lleva
`instance-id: vm-cliente-001` + `local-hostname: vm-cliente`. Sin archivo
`network-config`: esa ausencia es lo que fuerza el DHCP.
