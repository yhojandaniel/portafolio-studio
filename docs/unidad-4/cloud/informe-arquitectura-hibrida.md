# Informe — Arquitectura Híbrida (on-premise + nodo cloud)

Proyecto de Administración de Servidores. Dos capas que se complementan: un **core
on-premise** autónomo (funciona sin internet) y un **nodo cloud público** siempre en
línea. La conexión entre ambas es un **túnel SSH inverso** iniciado desde el host
local (resuelve el NAT doméstico).

```
        INTERNET (público, HTTPS)
              │
        ┌─────▼──────────────────────┐
        │  NODO CLOUD  (AWS us-east-1)│   Elastic IP ELASTIC_IP_DEL_NODO
        │  EC2 t3.micro · k3s         │   https://jhojandje.duckdns.org
        │  FastAPI + SQLite (fallback)│   self-healing, TLS Let's Encrypt
        └─────▲──────────────────────┘
              │  túnel SSH inverso (cifrado)
              │  el host LOCAL marca hacia la EC2 (NAT-friendly)
        ┌─────┴──────────────────────────────────────────┐
        │  CORE ON-PREMISE  (KVM/libvirt 10.0.50.0/24)    │  SIN internet: opera igual
        │  vm-infra (HAProxy HA) · vm-app1/app2 (FastAPI) │
        │  vm-db (PostgreSQL) · vm-nas (NFS + RAID1)      │
        └─────────────────────────────────────────────────┘
```

## 1. Hardware
**Core on-premise (host KVM único, virtualización con libvirt):**
| VM | vCPU | RAM | Disco | Rol |
|---|---|---|---|---|
| vm-infra | 2 | 4096 MB | 15 GB | HAProxy, DNS/DHCP, servicios base |
| vm-app1 | 2 | 2560 MB | 12 GB | App FastAPI (réplica 1) |
| vm-app2 | 2 | 2560 MB | 12 GB | App FastAPI (réplica 2) |
| vm-db | 2 | 2560 MB | 15 GB | PostgreSQL + backups |
| vm-nas | 1 | 1536 MB | 8 GB | NFS + RAID1 (2 discos espejo) |

**Nodo cloud:** AWS EC2 **t3.micro** (2 vCPU burstable, **1 GB RAM**), EBS **8 GB gp3**,
Elastic IP. RAM mínima → se añadió **2 GB de swap** para sostener k3s + build.

## 2. Software
**On-premise:** Ubuntu 22.04 · KVM/libvirt · HAProxy (balanceo leastconn + health
check) · FastAPI/uvicorn · PostgreSQL · NFS + mdadm (RAID1) · OpenLDAP · Samba · FTPS
· ufw + fail2ban · CA/TLS propia · Prometheus + Grafana.

**Cloud:** Ubuntu 22.04 · **k3s** (containerd, sin traefik/metrics/servicelb) · Docker
(solo build de imagen amd64 nativa) · FastAPI · **SQLite** (base mínima/fallback) ·
nginx (terminador TLS) · **certbot/Let's Encrypt** · **DuckDNS** (DNS dinámico).

**Enlace híbrido:** túnel SSH inverso (`ssh -R`) cifrado sobre el puerto 22 de la EC2.

## 3. Alcance
- Desplegar un sistema **de dos capas** que combine alta disponibilidad **on-premise**
  (redundancia activa: 2 apps + balanceador que expulsa la caída) con un **nodo cloud**
  público de **auto-recuperación** (k3s recrea el pod caído sin intervención) y TLS
  válido accesible desde internet.
- Integrar ambas capas mediante un canal cifrado para que el nodo cloud **consuma datos
  del core** on-premise (PostgreSQL de vm-db) cuando hay enlace.
- Demostrar dos modelos de resiliencia distintos y complementarios:
  redundancia+balanceo (on-prem) frente a orquestación+self-healing (cloud).

## 4. Limitaciones
- **NAT doméstico:** la LAN local no tiene IP pública entrante; el enlace debe
  **iniciarse desde el host local** hacia la EC2 (no al revés).
- **t3.micro (1 GB RAM):** obliga a swap y a **1 réplica** en el cluster cloud → hay un
  micro-corte (~7 s) al recrear el pod (medido: 4×502 durante el healing).
- **Sin réplica de datos real:** el cloud consume datos on-prem por el túnel, o cae a
  **SQLite local** como respaldo; no hay sincronización bidireccional.
- **Túnel no HA:** el `ssh -R` es un único canal; si cae, el cloud pierde el core (por
  diseño, degrada a SQLite).
- **Créditos AWS finitos:** el nodo cloud es **efímero** (se destruye tras la demo:
  `terminate` + liberar Elastic IP).
- **Alcance de la demo cloud:** base mínima (no se llevó PostgreSQL pesado ni el stack
  Prometheus completo a la nube).

## 5. Resiliencia a trabajar sin internet (demostrativo)
Tesis central: **el core on-premise es autónomo; el nodo cloud es la cara pública.**

**Escenario A — enlace y WAN activos (operación normal):**
- Cliente local entra por HAProxy → app1/app2 → PostgreSQL. HA por redundancia.
- Cliente público entra por HTTPS a la EC2 → k3s → app; con el túnel arriba, la app
  cloud lee los datos **reales** de vm-db.

**Escenario B — SIN internet (corte de WAN / se cae el túnel):**
- **Core on-premise sigue operando al 100%**: HAProxy + app1/app2 + PostgreSQL + NFS
  viven en `10.0.50.0/24`, sin ninguna dependencia de internet. → *continuidad
  operativa offline demostrada* (desconectar la WAN y mostrar que el sitio local
  sigue respondiendo).
- **Nodo cloud degrada con gracia**: pierde el túnel a vm-db pero k3s mantiene el pod
  vivo (self-healing) y responde con el **SQLite de respaldo** + contenido estático →
  sigue disponible públicamente, sin datos frescos.

**Conclusión para la exposición:** la arquitectura separa *continuidad operativa*
(garantizada on-premise, inmune a cortes de internet) de *disponibilidad pública*
(aportada por el nodo cloud). Ninguna capa es punto único de fallo para el rol de la
otra: sin internet se pierde el borde público, pero el negocio local sigue; sin el
host local se pierde el dato fresco, pero el sitio público sigue en pie.

---
### Cómo demostrarlo en vivo (guion corto)
1. Túnel arriba: `curl https://jhojandje.duckdns.org/api/clientes` → datos de vm-db.
2. "Corte de internet": matar el túnel SSH en el host local.
3. Mostrar core local intacto: `curl http://10.0.50.10/health` (HAProxy) sigue 200.
4. Mostrar cloud degradado-pero-vivo: `curl https://jhojandje.duckdns.org/health` → 200
   (SQLite fallback), `/api/clientes` responde con la base mínima.
