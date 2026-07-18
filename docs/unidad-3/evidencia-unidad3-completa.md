# Evidencia Unidad III — TLS/CA, firewall, fail2ban, PostgreSQL, NFS/RAID, monitoreo

Fecha: 2026-07-18 (relojes de VMs en UTC)

## 1. CA propia y TLS en HAProxy

- CA raíz **RSA 4096** (`/etc/pki/CA/portafolio-ca.crt`, 3650 días,
  CN=Portafolio Root CA).
- Certificado de servidor `portafolio.local` (SAN: portafolio.local,
  app1/app2.portafolio.local, IP 10.0.50.10), firmado por la CA.
- HAProxy en vm-infra: frontend `:443 ssl` con el PEM combinado, redirect
  80→443, backend roundrobin a app1:8000/app2:8000. Backends: app demo
  (`portafolio.service`, systemd, usuario `svc-portafolio`).

```
$ openssl verify -CAfile portafolio-ca.crt portafolio.crt   → OK
$ curl --cacert portafolio-ca.crt https://portafolio.local/  (roundrobin)
Portafolio OK desde vm-app1
Portafolio OK desde vm-app2
$ openssl s_client -connect 10.0.50.10:443 -CAfile portafolio-ca.crt
Verify return code: 0 (ok)
TLSv1.3 / TLS_AES_256_GCM_SHA384
```

**Pendiente que requiere tu contraseña de sudo en el host** (no la tengo):
importar la CA como confiable en el host —
```bash
sudo cp <(cat) /usr/local/share/ca-certificates/portafolio-ca.crt   # contenido en configs/pki/
sudo update-ca-certificates
```
El .crt de la CA está en vm-infra:/etc/pki/CA/portafolio-ca.crt (cópialo primero).

## 2. Firewall ufw (política restrictiva, las 5 VMs)

`default deny incoming`. Reglas por VM (fragmento de la matriz de escaneo):

```
DESDE HOST (10.0.50.1):
  vm-db:22    BLOQUEADO      (solo 10.0.50.10)
  app1:8000   BLOQUEADO      (solo 10.0.50.10)
  app2:8000   BLOQUEADO
  infra:8404  ABIERTO        (stats solo host)
  infra:443   ABIERTO        (público)
  nas:445     ABIERTO        (red interna)
DESDE vm-infra (10.0.50.10):
  vm-db:22    ABIERTO        (bastión)
  app1:8000   ABIERTO        (backend)
```

Reglas core preservadas para no romper el lab: 53 (DNS), 67 (DHCP), 21+40000-40100
(FTPS), 389 (LDAP), 9100 (node_exporter desde infra), 2049/111 (NFS),
139/445 (Samba), 5432 (solo desde app1/app2). Gestión de vm-db vía **ProxyJump**
por vm-infra (coherente con "22 solo desde 10.0.50.10").

**Trampas encontradas:** reglas multipuerto de ufw (`port 2049,111`) requieren
`proto`; sin él la regla no se crea y NFS quedaba bloqueado.

## 3. fail2ban (las 5, jail sshd, maxretry 3, bantime 3600)

`/etc/fail2ban/jail.local`: `bantime=3600`, `findtime=600`, `maxretry=3`,
`mode=aggressive`, `backend=systemd`.

**Prueba real** (fuerza bruta controlada host→vm-app1 con llave inválida):

```
fail2ban.log:
  [sshd] Found 10.0.50.1 - 2026-07-18 13:53:43   (x4)
  [sshd] Ban 10.0.50.1

fail2ban-client status sshd:
  Currently failed: 1 | Total failed: 4
  Currently banned: 1 | Total banned: 1
  Banned IP list: 10.0.50.1
```

Nota técnica: con `PasswordAuthentication no`, el ataque por *contraseña* no
genera líneas que el filtro matchee (el cliente aborta en KEX). La prueba
válida usa **llave inválida contra usuario existente** → "Failed publickey" +
"Connection closed by authenticating user", que el modo aggressive sí detecta.
El host se desbaneó por el bastión sin tocar el hardening.

## 4. PostgreSQL 14 + backups (vm-db)

- PostgreSQL 14.23, base `portafolio`, rol dedicado `port_app`,
  `listen_addresses='localhost,10.0.50.30'`, pg_hba para app1/app2.
- `/usr/local/bin/backup-pg.sh`: `pg_dump | gzip`, rotación `find -mtime +7`,
  log en `/var/backups/postgresql/backup.log`. Cron: `0 2 * * *`.

**Restauración probada** (un backup sin restore no cuenta):

```
backup: portafolio-20260718-140027.sql.gz (4,0K)
restaura en base limpia 'portafolio_restore':
  RESTAURADA: filas=3 datos=[Ana,Beto,Carla]
  INTEGRIDAD: OK (datos idénticos al origen)
```

## 5. NAS: RAID1 + NFS + prueba de fallo + rsync (vm-nas)

RAID1 `md0` sobre vdb/vdc (ext4, montaje persistente en fstab con quota).
Export NFS `/srv/nas/nfs` a `10.0.50.0/24` (rw,sync,root_squash), montado
desde vm-db por **NFSv4.2** (solo puerto 2049, compatible con ufw).

**Prueba de fallo con /proc/mdstat en cada paso:**

```
PASO 1 (sano):       md0 : active raid1 vdc[1] vdb[0]  [2/2] [UU]
PASO 2 (--fail vdc): md0 : active raid1 vdc[1](F) vdb[0]  [2/1] [U_]
                     State: clean, degraded ; vdc faulty
  servicio en degradado:  lectura OK + escritura OK con 1 disco
PASO 3 (--remove/--add vdc):
                     recovery = 7.9% ... speed=83392K/sec
  tras resync:       md0 : active raid1 vdc[2] vdb[0]  [2/2] [UU]  State: clean
```

`rsync-nas.sh` (cron `0 3 * * *`) replica compartido/ y nfs/ a
`/var/backups/nas-rsync/`.

## 6. Monitoreo (Prometheus + Grafana por Docker Compose, vm-infra)

Stack en `/opt/monitoring` (versionado en `configs/monitoring/`):
Prometheus (9090) + Grafana (3000), `node_exporter` (9100) en las 5 VMs.

```
Prometheus targets up:
  vm-infra: up=1   vm-app1: up=1   vm-app2: up=1   vm-db: up=1   vm-nas: up=1

RAM % por nodo:   app1 15.0 | app2 15.4 | db 16.4 | infra 23.1 | nas 28.1
Disco / % nodo:   app1 52.8 | app2 52.7 | db 47.8 | infra 63.8 | nas 68.3

Grafana: db ok ; dashboard "Portafolio — Nodos (CPU/RAM/Disco)"
         (uid=portafolio-nodos) aprovisionado con datasource Prometheus.
```

Acceso Grafana: http://10.0.50.10:3000 (admin / CAMBIAR_ESTA_CLAVE).
**Trampa:** Prometheus corre en contenedor (IP 172.x); scrapear a
vm-infra:9100 exigió abrir 9100 en ufw también desde `172.16.0.0/12`.

## Estado final Unidad III

| Bloque | Estado |
|---|---|
| CA RSA4096 + TLS HAProxy | Operativo (falta importar CA en host: 1 cmd tuyo) |
| ufw restrictivo 5 VMs | Operativo, matriz verificada |
| fail2ban + ban probado | Operativo (Ban 10.0.50.1 capturado) |
| PostgreSQL + restore | Operativo, integridad verificada |
| RAID1 + NFS + failover + rsync | Operativo, degradado→resync capturado |
| Prometheus+Grafana+5 exporters | Operativo, 5/5 up, dashboard vivo |
