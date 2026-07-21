# Informe — Red Empresarial Híbrida

El proyecto modela la **red de una empresa** con dos ámbitos:

- **Sede on-premise** (`10.0.50.0/24`): la red corporativa completa. Aloja **todos**
  los servicios. Los **trabajadores presenciales** la usan directo por LAN.
- **Nodo cloud** (AWS, público, HTTPS): el **puente** de acceso seguro. Publica la
  aplicación de negocio hacia los **trabajadores remotos** sin exponer la LAN interna.

> Tesis: *todo el negocio vive y funciona en local (incluso sin internet); la nube solo
> es el puente que une al trabajador remoto con la sede.*

```
   TRABAJADOR REMOTO (internet)                 TRABAJADOR PRESENCIAL (oficina)
            │ HTTPS                                        │ LAN
            ▼                                              ▼
   ┌──────────────────┐                        ┌────────────────────────────────┐
   │  NODO CLOUD (AWS) │  puente / edge         │      SEDE ON-PREMISE            │
   │  k3s + TLS público│◄── túnel/sync SSH ────►│      red 10.0.50.0/24           │
   │  self-healing     │   (cifrado, sale local)│                                │
   └──────────────────┘                        │  vm-infra · vm-app1 · vm-app2  │
                                                │  vm-db · vm-nas                │
                                                └────────────────────────────────┘
```

## Catálogo de servicios del cluster (sede)

| # | Servicio | Software | VM | IP:puerto | Rol empresarial | Presencial | Remoto |
|---|---|---|---|---|---|:--:|:--:|
| 1 | **DNS interno** | bind9 | vm-infra | 10.0.50.10:53 | Resolución de nombres corporativa | ✔ | — |
| 2 | **DHCP** | isc-dhcp-server | vm-infra | 10.0.50.10:67 | Direccionamiento automático de equipos | ✔ | — |
| 3 | **Directorio / Identidad** | OpenLDAP | vm-infra | 10.0.50.10:389 | Login único (PAM/NSS), usuarios/grupos | ✔ | — |
| 4 | **Archivos compartidos** | Samba (SMB) | vm-nas | 10.0.50.40:445 | Unidad de red del personal (sobre RAID1) | ✔ | — |
| 5 | **Almacenamiento servidores** | NFS | vm-nas | 10.0.50.40:2049 | Volúmenes compartidos entre servidores | ✔ | — |
| 6 | **Transferencia cifrada** | vsftpd (FTPS) | vm-infra | 10.0.50.10:21/990 | Intercambio seguro de ficheros | ✔ | — |
| 7 | **Base de datos** | PostgreSQL 14 | vm-db | 10.0.50.30:5432 | Datos de negocio + backups | ✔ | (vía app) |
| 8 | **Balanceador / HA** | HAProxy | vm-infra | 10.0.50.10:80/443 | Publica la app interna, health-check, TLS | ✔ | — |
| 9 | **Aplicación de negocio** | FastAPI (×2) | vm-app1/2 | 10.0.50.21-22:8000 | Intranet corporativa (redundante) | ✔ | ✔ (por cloud) |
| 10 | **Observabilidad** | Prometheus + Grafana | vm-infra | 10.0.50.10:9090/3000 | Monitoreo y métricas | ✔ | — |
| 11 | **PKI / TLS interno** | CA propia (OpenSSL) | vm-infra | — | Certificados corporativos internos | ✔ | — |
| 12 | **Seguridad host/perímetro** | ufw + fail2ban + SSH hardening | las 5 VMs | 22 | Firewall, anti-fuerza-bruta, acceso por clave | ✔ | — |
| 13 | **Redundancia de disco** | mdadm RAID1 | vm-nas | — | Tolerancia a fallo de disco | ✔ | — |

Cobertura por dominio empresarial: **Identidad** (LDAP) · **Red** (DNS/DHCP) ·
**Archivos** (Samba/NFS/FTPS) · **Datos** (PostgreSQL) · **Aplicación+HA**
(HAProxy+FastAPI×2) · **Observabilidad** (Prometheus/Grafana) · **Seguridad**
(PKI, ufw, fail2ban) · **Almacenamiento redundante** (RAID1).

## Los dos perfiles de usuario

**Trabajador presencial (en la oficina):**
- Su equipo recibe IP por **DHCP**, resuelve nombres por **DNS** interno.
- Inicia sesión con su cuenta del **directorio LDAP**.
- Accede a sus carpetas por **Samba**, intercambia ficheros por **FTPS**.
- Usa la **intranet** (FastAPI) publicada por **HAProxy** con TLS interno.
- TI vigila todo con **Grafana**. → Nada de esto necesita internet.

**Trabajador remoto (desde casa):**
- Entra por **HTTPS público** al **nodo cloud** (`https://jhojandje.duckdns.org`).
- El cloud es el **puente**: reenvía/consume los datos de la sede por el **canal SSH
  cifrado** (túnel o sync), sin abrir la LAN al exterior.
- Ve la **misma aplicación de negocio** que el presencial, con auto-recuperación k3s.

## Por qué el cloud es "solo el puente" (y es lo correcto)
- Los servicios sensibles (LDAP, PostgreSQL, NFS, Samba) **nunca** se exponen a internet;
  se quedan en `10.0.50.0/24`.
- El cloud publica **únicamente la aplicación** y actúa de **DMZ / edge de acceso
  remoto**: patrón real de empresa (reverse-proxy público + LAN interna protegida).
- El enlace lo **inicia la sede** hacia el cloud (NAT-friendly): el exterior no puede
  entrar a la LAN por su cuenta.

## Resiliencia sin internet (continuidad del negocio)
- **Cae internet →** el puente cloud se pierde: los **remotos** quedan sin acceso, pero
  **toda la operación presencial sigue intacta** (DNS, DHCP, LDAP, archivos, BD, app,
  monitoreo viven en la LAN). *El negocio no se detiene.*
- **Cae la sede →** se pierde el dato fresco, pero el nodo cloud sigue en pie
  (self-healing) sirviendo su copia mínima. *La cara pública no cae.*
- Conclusión: **continuidad operativa garantizada on-premise; disponibilidad pública
  aportada por el edge cloud.** Ninguna capa es punto único de fallo del rol de la otra.
```
Nota de alcance: hoy el cloud publica la aplicación de negocio. Extender el puente a
más servicios (p. ej. escritorio remoto, correo) sería trabajo futuro; el patrón de
edge seguro ya queda demostrado.
```
