# Fase 0 — Preparación del laboratorio

Curso: Administración de Servidores — UNHEVAL 2026-1
Host: Ubuntu 22.04, virtualización con KVM/libvirt.
Fecha: 2026-07-15

## 1. Verificación de KVM/libvirt

Comprobado que el host soporta virtualización por hardware y que libvirt está
operativo:

```bash
egrep -c '(vmx|svm)' /proc/cpuinfo   # > 0: extensiones de virtualización presentes
kvm-ok                                # "KVM acceleration can be used"
systemctl status libvirtd             # active (running)
virsh -c qemu:///system list --all
```

[CAPTURA] Salida de `kvm-ok` y `systemctl status libvirtd`.

## 2. Estructura del repositorio

```
proyecto-servidores/
├── isos/          # ISOs de instalación (excluido de git)
├── vms/           # discos qcow2 y seeds cloud-init (excluido de git)
├── configs/       # XML de red y autoinstall
│   └── autoinstall/<vm>/{user-data,meta-data}
├── scripts/       # create-vms.sh, snapshot-all.sh
├── backups/       # respaldos (excluido de git)
└── docs/unidad-{1,2,3,4}/
```

Repositorio git inicializado; `.gitignore` excluye `isos/`, `vms/`, `backups/`,
`*.qcow2`, `*.iso` y los `user-data` reales (contienen hash de contraseña;
se versionan solo los `user-data.example`).

[CAPTURA] `git log --oneline` y `tree -L 2` del proyecto.

## 3. Red libvirt `portafolio-net`

Red NAT dedicada del laboratorio, **sin DHCP de libvirt**: el servicio DHCP lo
dará `isc-dhcp-server` en `vm-infra` más adelante.

`configs/portafolio-net.xml`:

```xml
<network>
  <name>portafolio-net</name>
  <forward mode="nat"/>
  <bridge name="virbr-port" stp="on" delay="0"/>
  <ip address="10.0.50.1" netmask="255.255.255.0"/>
</network>
```

Definición y arranque:

```bash
virsh -c qemu:///system net-define configs/portafolio-net.xml
virsh -c qemu:///system net-autostart portafolio-net
virsh -c qemu:///system net-start portafolio-net
virsh -c qemu:///system net-list --all
```

[CAPTURA] `virsh net-list --all` mostrando `portafolio-net` active/autostart, y
`ip addr show virbr-port` con 10.0.50.1/24.

## 4. Descarga y verificación de la ISO

```bash
cd isos/
wget https://releases.ubuntu.com/22.04.5/ubuntu-22.04.5-live-server-amd64.iso
wget https://releases.ubuntu.com/22.04.5/SHA256SUMS
sha256sum -c --ignore-missing SHA256SUMS
```

Resultado obtenido:

```
ubuntu-22.04.5-live-server-amd64.iso: OK
```

[CAPTURA] Salida del `sha256sum -c` con el "OK".

## 5. Autoinstall (subiquity / cloud-init NoCloud)

Instalación desatendida por VM en `configs/autoinstall/<vm>/`:

- `user-data`: locale `es_PE.UTF-8`, teclado latam, usuario `sysadmin`
  (hash SHA-512), OpenSSH con llave pública autorizada, red estática por
  netplan (gateway 10.0.50.1, DNS temporal 8.8.8.8 hasta desplegar bind9 en
  vm-infra), `qemu-guest-agent`; `vm-nas` añade `mdadm` para el RAID1.
- `meta-data`: instance-id y hostname.

Plan de VMs (todas en `portafolio-net`):

| VM       | RAM (MB) | vCPU | Disco | IP          | Rol previsto                        |
|----------|----------|------|-------|-------------|-------------------------------------|
| vm-infra | 4096     | 2    | 15 GB | 10.0.50.10  | bind9, dhcp, haproxy, monitoreo     |
| vm-app1  | 2560     | 2    | 12 GB | 10.0.50.21  | docker / aplicaciones               |
| vm-app2  | 2560     | 2    | 12 GB | 10.0.50.22  | docker / aplicaciones               |
| vm-db    | 2560     | 2    | 15 GB | 10.0.50.30  | postgresql + backups                |
| vm-nas   | 1536     | 1    | 8 GB  | 10.0.50.40  | NAS; +2 discos de 2 GB (RAID1 mdadm)|

Creación (Fase 1, pendiente): `scripts/create-vms.sh` — genera qcow2, seed ISO
`cidata` y lanza `virt-install` con arranque directo de kernel y flag
`autoinstall`. Snapshots: `scripts/snapshot-all.sh`.

[CAPTURA] Contenido de un `user-data.example` y listado de
`configs/autoinstall/`.
