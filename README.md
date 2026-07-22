# Portafolio Studio — Plataforma híbrida on-premise + nube

> Laboratorio completo de **Administración de Servidores** (UNHEVAL, 2026-I): cinco servidores
> virtualizados con KVM que sostienen una aplicación real, con alta disponibilidad local y un
> nodo en la nube que la publica a internet sin renunciar a que la sede siga operando cuando
> el enlace se cae.

**Caso de negocio.** *Portafolio Studio* es un estudio con empleados presenciales y remotos.
Los presenciales trabajan contra la sede aunque no haya internet; los remotos entran por un
dominio público. Los datos son uno solo y nunca se duplican: **solo la sede escribe**.

---

## 1. Arquitectura

```
                          INTERNET
                              │
                 https://jhojandje.duckdns.org
                              │
        ┌─────────────────────┴─────────────────────┐
        │   NODO CLOUD  ·  EC2 t3.micro (us-east-1) │
        │   nginx (TLS Let's Encrypt)               │
        │     ├── primario ── túnel SSH ──┐         │
        │     └── respaldo  ── k3s: app solo lectura│
        └────────────────────────────────┼──────────┘
                                         │  (túnel inverso :18000)
════════════════════ SEDE ═══════════════╪══════════════════════════
                                         │
                          ┌──────────────┴───────────────┐
                          │  vm-infra  10.0.50.10        │
                          │  HAProxy (TLS con CA propia) │
                          │  bind9 · DHCP · LDAP · FTPS  │
                          │  Prometheus + Grafana        │
                          └───┬───────────────────┬──────┘
                              │                   │
                  ┌───────────┴──────┐   ┌────────┴─────────┐
                  │ vm-app1 .21      │   │ vm-app2 .22      │
                  │ FastAPI (Docker) │   │ FastAPI (Docker) │
                  └────┬────────┬────┘   └────┬────────┬────┘
                       │        └─────────────┼────┐   │
                       │                      │    │   │
              ┌────────┴────────┐      ┌──────┴────┴───┴──────┐
              │ vm-db  .30      │      │ vm-nas  .40          │
              │ PostgreSQL 14   │      │ RAID1 (md0) + NFS    │
              │ backups diarios │      │ + Samba              │
              └─────────────────┘      └──────────────────────┘

              red libvirt `portafolio-net` · 10.0.50.0/24 · bridge virbr-port
```

**Regla que gobierna todo el diseño — *single-writer*:**

| Estado del enlace | Empleado remoto | Empleado presencial | Escribe en BD/NAS |
|---|---|---|---|
| 🟢 Túnel arriba | Portal completo (lectura/escritura) | Portal completo | Solo la sede |
| 🔴 Túnel caído | Respaldo en **solo lectura**, con aviso de copia no sincronizada | **Sin cambios**, sigue operando | Solo la sede |
| 🟢 Reconexión | Vuelve a lectura/escritura, ya con lo creado offline | Sin cambios | Solo la sede |

Nunca hay dos verdades que reconciliar: el respaldo prefiere responder `503` antes que
aceptar una escritura que no podría fusionar.

---

## 2. Inventario de servidores

| VM | IP | Rol | Disco | Servicios |
|---|---|---|---|---|
| `vm-infra` | 10.0.50.10 | Frontal y servicios de red | 15 G | HAProxy, bind9, isc-dhcp-server, OpenLDAP, vsftpd (FTPS), Prometheus, Grafana |
| `vm-app1` | 10.0.50.21 | Aplicación | 12 G | FastAPI en Docker Compose |
| `vm-app2` | 10.0.50.22 | Aplicación | 12 G | FastAPI en Docker Compose |
| `vm-db` | 10.0.50.30 | Base de datos | 15 G | PostgreSQL 14, respaldos programados |
| `vm-nas` | 10.0.50.40 | Almacenamiento | 8 G + 2×2 G | RAID1 (mdadm), NFS, Samba |

Todas sobre Ubuntu 22.04, instaladas sin intervención con *autoinstall* (`configs/autoinstall/`).

---

## 3. Recorrido por las cuatro unidades

| Unidad | Contenido | Evidencia |
|---|---|---|
| **I — Preparación** | KVM/libvirt, red `portafolio-net`, autoinstall reproducible | `docs/unidad-1/fase-0-preparacion.md` |
| **II — Servicios y hardening** | SSH endurecido, usuarios y grupos con mínimo privilegio, Samba sobre RAID1, FTPS, OpenLDAP con cliente PAM/NSS, DNS y DHCP (DORA capturado) | `docs/unidad-2/` |
| **III — Seguridad y datos** | CA propia y TLS en HAProxy, `ufw` restrictivo en las 5 VM, fail2ban, PostgreSQL con respaldos, NAS RAID1 + NFS con prueba de fallo de disco, monitoreo Prometheus/Grafana | `docs/unidad-3/evidencia-unidad3-completa.md` |
| **IV — Alta disponibilidad y nube** | HAProxy balanceando app1/app2 con failover medido, nodo EC2 con k3s como respaldo, túnel inverso, sincronización puente, botón físico de corte | `docs/unidad-4/`, `docs/unidad-4/cloud/hybrid-runbook.md` |

---

## 4. La aplicación

FastAPI servida por los dos nodos tras HAProxy. Sesión con PBKDF2-HMAC-SHA256 (sal por
usuario) y cookie firmada HttpOnly, **idéntica en sede y nube** para que sobreviva al failover.

**Portal, dos vistas:**

- **`#/panel`** — indicadores, buscador y filtro sobre la cartera, alta de cliente, gestor de
  archivos del NAS.
- **`#/red`** — maqueta 3D de la topología, dibujada con motor propio sobre canvas: **sin CDN
  ni librerías externas**, porque la sede tiene que funcionar sin internet.

**Transferencia de archivos.** `app1` y `app2` montan el mismo export NFS del RAID1, así que
lo que sube un nodo lo sirve el otro. Tope de 50 MB, nombres saneados, sin sobrescritura y
escritura atómica. Con el enlace caído el remoto ve el *inventario* pero no puede subir.

**Nada en pantalla está simulado.** El estado del enlace se **mide**: un hilo consulta cada
5 s el `/health` de la puerta pública, que responde `site: sede` o `site: cloud` según quién
esté atendiendo. La copia del respaldo se declara *no sincronizada* a los 150 s en vez de
fingir que la sede sigue conectada.

**API** (todo requiere sesión salvo `/health` y `/metrics`):

```
POST   /api/login                 GET  /api/status      → nodo, BD, NAS, enlace, hardware
GET    /api/clientes              POST /api/clientes
GET    /api/archivos              POST /api/archivos    → sube al NAS
GET    /api/archivos/{nombre}     DELETE /api/archivos/{nombre}
GET    /health   (público)        GET  /metrics (Prometheus)
```

---

## 5. Resultados medidos

Pruebas ejecutadas en vivo el 2026-07-21. No son estimaciones.

| Prueba | Resultado |
|---|---|
| Carga durante el failover (`hey -z 60s -c 50`) | **3 448** respuestas `200` frente a **50** `503` en la ventana de detección |
| Corte abrupto de un nodo (`virsh destroy vm-app1`) | **1 sola petición fallida**; `app2` absorbe todo el tráfico en ~6 s |
| Reincorporación del nodo caído | automática a los **65–85 s** |
| Operación con un solo nodo | alta de cliente y listado del NAS correctos: la app no guarda estado |
| Failover de la puerta pública | **6,45 s** la primera petición, **0,45 s** las siguientes |
| Vuelta del túnel | **0,66 s** |
| Reparto de HAProxy con ambos nodos | ~4/4 y 6/4 sobre 8–10 peticiones |
| NAS compartido | 300 000 B subidos por `app2` y descargados por `app1`, idénticos byte a byte |

---

## 6. Botón físico de corte

Un Arduino Nano con un contacto entre `D2` y `GND`: mientras se mantiene cerrado, el túnel
sede↔nube queda caído. La conmutación se provoca con un gesto, no con un clic en una interfaz
que podría estar mintiendo.

| Modo | Qué hace | Conmutación |
|---|---|---|
| `limpio` | Termina el proceso `ssh` | < 1 s (conexión rechazada) |
| `mudo` | `SIGSTOP`: el canal queda abierto pero sin responder, como una caída real de WAN | ~6 s (vence el tiempo de espera) |

La placa está en el host y la aplicación corre en contenedores dentro de las VM, que no ven
sus dispositivos: `hw-agent.sh` publica su presencia en el NAS —el almacenamiento que ambos
lados ya comparten— con marca de tiempo, para que la app deje de darla por conectada si el
agente se detiene.

---

## 7. Estructura del repositorio

```
├── configs/
│   ├── autoinstall/          # instalación desatendida de las 5 VM
│   ├── portafolio-app/       # aplicación de la sede (FastAPI + Docker)
│   ├── scripts-vm/           # respaldo de PostgreSQL, datos de demostración
│   ├── monitoring/           # Prometheus + Grafana
│   ├── haproxy-final.cfg     # balanceo y TLS
│   └── portafolio-net.xml    # red libvirt
├── docs/
│   ├── unidad-1 … unidad-4/  # evidencias por unidad
│   ├── unidad-4/cloud/       # nodo EC2, túnel, sincronización, runbook
│   └── informe-tecnico-proyecto.docx
├── hardware/arduino-boton-tunel/
├── scripts/                  # crear VM, desplegar, NAS, datos, instantáneas
├── isos/  vms/  backups/     # no versionados (.gitignore)
└── README.md
```

---

## 8. Puesta en marcha

```bash
# 1 · crear la red y las cinco VM (solo la primera vez)
virsh net-define configs/portafolio-net.xml && virsh net-start portafolio-net
./scripts/create-vms.sh

# 2 · arrancar la plataforma
for v in vm-infra vm-db vm-nas vm-app1 vm-app2; do virsh start $v; done

# 3 · preparativos idempotentes
./scripts/setup-nas-app.sh        # monta el NFS del NAS en app1 y app2
./scripts/seed-demo-data.sh       # carga la cartera de clientes

# 4 · desplegar la aplicación en los dos nodos
./scripts/deploy-portafolio-app.sh
```

Portal de la sede: **https://10.0.50.10** (certificado de la CA propia del laboratorio).

Para la parte híbrida, cada comando en su propia terminal:

```bash
cd docs/unidad-4/cloud
./platform-tunnel.sh              # túnel sede → nube (Ctrl-C simula el corte)
./bridge-sync.sh --loop 30        # publica clientes e inventario del NAS
```

Guion completo de la demostración: **`docs/unidad-4/cloud/hybrid-runbook.md`**.

---

## 9. Notas de operación

- **`vm-db` solo acepta SSH desde `vm-infra`** (`ufw`, Unidad III). Todo acceso necesita salto:
  `ssh -J sysadmin@10.0.50.10 sysadmin@10.0.50.30`. Los scripts ya lo hacen.
- **No cortar el túnel con `pkill -f "ssh .*-R 18000"`**: el patrón coincide con la propia
  shell y la mata. Usar `Ctrl-C` o `pkill -f platform-tunnel.sh`.
- La carpeta del portal en el NAS debe ser `nobody:nogroup 2775` por el `root_squash` del export.
- **El nodo cloud fue eliminado el 2026-07-22** al terminar el curso: instancia terminada,
  Elastic IP liberada, grupo de seguridad borrado. El repositorio conserva todo lo necesario
  para reconstruirlo (`docs/unidad-4/cloud/01-provision-ec2.sh` en adelante).

> **Seguridad.** El repositorio no contiene ningún secreto real. Las contraseñas, el secreto
> de sesión, la cuenta de AWS y los identificadores de sus recursos aparecen como marcadores
> (`CAMBIAR_ESTA_CLAVE`, `GENERAR_CON_openssl_rand_hex_32`, `ID_DE_CUENTA_AWS`…) que hay que
> sustituir antes de desplegar. Las claves privadas y los secretos reales (`*.pem`,
> `secrets.env`, `cloud-state.env`) nunca se versionaron: están excluidos en `.gitignore`.
>
> Genera el secreto de sesión con `openssl rand -hex 32` y usa **el mismo valor en la sede y
> en la nube**: de eso depende que la sesión sobreviva al failover. Los clientes de
> `seed-clientes.sql` son ficticios, con correos en `example.com`.

---

## 10. Créditos

**Curso:** Administración de Servidores (3104) · Ciclo V · Semestre 2026-I
**Universidad Nacional Hermilio Valdizán** — Huánuco, Perú

**Autor:** Jara Eugenio, Yhojan Daniel

> El proyecto se desarrolló y se expuso en grupo. Los nombres del resto del equipo y
> del docente no se publican aquí por no ser datos míos.
