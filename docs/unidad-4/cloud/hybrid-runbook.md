# Runbook — Plataforma híbrida (una sola plataforma, single-writer)

Arquitectura final. **Una sola app** (on-premise, fuente de verdad). El nodo cloud es
una **puerta** con failover: proxya a la sede cuando hay enlace, o sirve un **fallback
read-only** cuando no. Regla anti-colisión: **solo la sede escribe**.

```
Presencial → HAProxy 10.0.50.10 (TLS interna) → app1/app2 → PostgreSQL   [R/W]
Remoto → https://jhojandje.duckdns.org → nginx(cloud, TLS pública)
             ├─ enlace UP  → túnel → HAProxy 10.0.50.10:8080 → app1/app2 → PostgreSQL  [R/W]
             └─ enlace DOWN→ fallback k3s (self-healing) sirviendo copia sincronizada   [solo lectura]
```

## Por qué no hay colisión de datos
- **Único escritor:** solo PostgreSQL de la sede acepta escrituras (presencial siempre;
  remoto solo cuando el túnel está arriba → escribe en la MISMA BD).
- El **fallback nunca escribe** (read-only). Al reconectar solo refresca su copia →
  no hay dos verdades que fusionar, no hay split-brain.

## Estado ya configurado por Claude (cloud)
- nginx del cloud = puerta con `upstream {túnel 18000 primario; k3s 30080 backup}` +
  `proxy_next_upstream` (failover automático).
- App fallback en k3s (read-only) con `SESSION_SECRET` **idéntico** al on-prem
  (`SECRETO_DE_SESION`) → la sesión sobrevive al failover.

## Lo que corres tú (sede + host)
0. **Preparativos de una sola vez** (dejan lista la demo; son idempotentes):
   ```
   ./scripts/setup-nas-app.sh      # NFS de vm-nas montado en app1/app2 (archivos)
   ./scripts/seed-demo-data.sh     # 20 clientes detallados en PostgreSQL
   ```
1. **Desplegar la app 2.0 en la sede** (app1/app2):
   ```
   ./scripts/deploy-portafolio-app.sh
   ```
2. **Aplicar HAProxy con el frontend plano :8080** en vm-infra:
   ```
   scp configs/haproxy-final.cfg sysadmin@10.0.50.10:/tmp/
   ssh sysadmin@10.0.50.10 'sudo cp /tmp/haproxy-final.cfg /etc/haproxy/haproxy.cfg && sudo systemctl reload haproxy'
   ```
3. **Levantar el túnel de la plataforma** (host KVM, dejar corriendo):
   ```
   cd docs/unidad-4/cloud && PATH=$HOME/.local/bin:$PATH ./platform-tunnel.sh
   ```
4. **(Opcional) sync del fallback** — mantiene fresca la copia read-only para cuando el
   túnel caiga (host KVM, otra terminal):
   ```
   PATH=$HOME/.local/bin:$PATH ./bridge-sync.sh --loop 30
   ```

## Acceso
- **Presencial / host:** https://10.0.50.10 — login `empleado`/`studio2026` — R/W.
- **Remoto:** https://jhojandje.duckdns.org — misma app, misma sesión — R/W con enlace,
  solo lectura si el enlace cae.

## Demo (cierra toda la narrativa)
1. **Misma plataforma:** desde el remoto agrega un cliente → aparece en el presencial
   (misma BD). Al revés también.
2. **Sin internet (single-writer):** Ctrl-C en `platform-tunnel.sh`.
   - Remoto → la puerta hace failover al **fallback read-only** (puede consultar, no
     editar; el intento de alta se rechaza). *No corrompe datos.*
   - Presencial → **sigue R/W** normal en la sede. El trabajo local no se detiene.
3. **Reconexión:** reanuda el túnel → remoto vuelve a R/W sobre la BD real, ya con los
   registros que el presencial creó offline. *Trabajo asíncrono, sin colisión.*
4. **Transferencia de archivos (usabilidad + NAS + HA):** desde el remoto sube un
   archivo → viaja por la puerta y el túnel hasta el NAS de la sede; el presencial lo
   descarga al instante. Repite la descarga forzando el otro nodo (para HAProxy) para
   mostrar que app1 y app2 comparten el mismo almacenamiento NFS/RAID1.
   Con el túnel caído, el remoto ve el **inventario** del NAS pero la subida se rechaza
   con el mensaje de solo lectura: la misma regla single-writer que con la BD.

## Transferencia de archivos (NAS por NFS)
El portal sube y descarga archivos contra el **NAS de la sede** (`vm-nas`, RAID1),
compartido por NFS y montado en los dos nodos de aplicación:

```
Portal (sede o remoto) → HAProxy → app1/app2 → /srv/nas/portafolio (NFS vm-nas → md0 RAID1)
```

- app1 y app2 montan el **mismo** export (`10.0.50.40:/srv/nas/nfs`), así que un archivo
  subido por un nodo se descarga desde el otro: la HA no rompe la transferencia.
- Límite de subida 50 MB (`MAX_UPLOAD_MB`); la puerta nginx del cloud acepta 64 MB
  (`nginx-platform.conf`, ya aplicado — el default de 1 MB daba 413).
- Nombres saneados (sin rutas ni ocultos), sin sobrescribir: si el nombre existe se
  guarda con sufijo de tiempo. Se registra quién subió cada archivo y desde qué nodo.
- **Single-writer también aquí:** solo la sede escribe en el NAS. Con el enlace caído
  el fallback cloud muestra el *inventario* sincronizado (nombre, tamaño, autor, fecha)
  en **solo lectura**; el contenido nunca se duplica fuera de la sede.
- `bridge-sync.sh` publica ese inventario (`archivos.json`) junto con los clientes.

Endpoints: `GET/POST /api/archivos`, `GET /api/archivos/{nombre}` (descarga),
`DELETE /api/archivos/{nombre}` — todos requieren sesión.

## Datos de demostración
`configs/scripts-vm/seed-clientes.sql` amplía `clientes` con campos comerciales
(empresa, contacto, correo, teléfono, ciudad, proyecto, estado, presupuesto, creado)
y carga **20 clientes** de ejemplo. Idempotente: no duplica ni pisa las altas hechas
en vivo durante la demo. Se corre con `./scripts/seed-demo-data.sh`.

## Notas
- El frontend `:8080` de HAProxy solo escucha en `10.0.50.10` (LAN/túnel), no expuesto a
  internet (el SG del cloud tampoco abre 8080).
- El self-healing k3s del fallback sigue demostrable (evidencia en `evidencia/`).
- Producción: los usuarios saldrían del directorio LDAP (`USERS_FILE`).
