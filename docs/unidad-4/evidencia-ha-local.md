# Evidencia Unidad IV — HA local (HAProxy + failover)

Fecha: 2026-07-18

## 1. Portafolio en app1 y app2 (Docker Compose)

App FastAPI (`configs/portafolio-app/`) desplegada en `/opt/portafolio` de
vm-app1 y vm-app2, contenedor `portafolio-app:1.0` (restart: unless-stopped):

- `GET /health` → 200 `{"status":"ok","node":...}`
- `GET /api/clientes` → consulta PostgreSQL de vm-db (10.0.50.30, base
  portafolio) vía `DATABASE_URL`, devuelve las filas reales.
- `GET /metrics` → 200, instrumentado con prometheus-fastapi-instrumentator.
- Frontend estático servido por FastAPI (StaticFiles en `/`).

Ambos nodos verificados **por separado antes de balancear**:

```
.21: {"status":"ok"} [health:200] ; /api/clientes → Ana,Beto,Carla ; metrics:200
.22: {"status":"ok"} [health:200] ; /api/clientes → Ana,Beto,Carla ; metrics:200
```

**Trampas resueltas:**
- Contenedor (172.x) no resuelve por bind9 (ACL 10.0.50.0/24) → `daemon.json`
  con `dns: [1.1.1.1, 10.0.50.10]` para build y runtime.
- Rol `port_app` sin privilegios sobre la tabla → `GRANT SELECT,INSERT,...`
  + `ALTER DEFAULT PRIVILEGES`.

## 2. HAProxy final (vm-infra) — `configs/haproxy-final.cfg`

```
frontend web
    bind :80
    bind :443 ssl crt /etc/pki/portafolio/haproxy-portafolio.pem
    http-request redirect scheme https unless { ssl_fc }
    default_backend app_pool

backend app_pool
    balance leastconn
    option httpchk GET /health
    http-check expect status 200
    server app1 10.0.50.21:8000 check inter 3s fall 3 rise 2
    server app2 10.0.50.22:8000 check inter 3s fall 3 rise 2

listen stats
    bind 10.0.50.10:8404
    stats uri /stats
```

Verificado: redirect 80→443 (302), balanceo leastconn alternando app1/app2,
TLS con CA propia (SAN incluye IP 10.0.50.10).

## 3. Prueba de failover (evidencia estrella)

Carga desde el host con `hey` (compilado en contenedor Go; los mirrors
públicos estaban gateados). CA confiada vía `SSL_CERT_FILE` sin tocar el
trust del host.

**Nota metodológica:** se usó `-z 60s -c 50` (duración) en vez de `-n 2000`
porque 2000 peticiones se completan en ~5 s y no solaparían la ventana de
detección del shutdown grácil — sin solape no hay errores que medir. La
duración garantiza que la carga cruce el fallo. Endpoint real:
`https://portafolio.local/api/clientes` (consulta a la BD).

### Secuencia temporal

```
11:16:28  carga iniciada (hey -z 60s -c 50)
11:16:34  virsh shutdown vm-app1
11:16:37  app1 = UP 2/3   (primer health check fallido detectado)
11:16:54  app1 = DOWN     (tras fall 3 × inter 3s)
          → app2 absorbe todo el tráfico, backend sigue UP
11:19:36  virsh start vm-app1
11:20:31  app1 = UP       (reincorporación automática, rise 2)
```

### Número REAL de errores (reporte hey)

```
Total:            60.67 secs
Requests/sec:     57.66
Status code distribution:
  [200]  3448 responses
  [503]    50 responses     ← errores reales durante el failover
```

**50 peticiones fallaron con HTTP 503** durante la ventana de detección
(~9 s: `fall 3 × inter 3s`). Es el comportamiento esperado y defendible:
mientras HAProxy aún no marca app1 como DOWN, `leastconn` sigue enviándole
una fracción del tráfico, que app1 (apagándose) rechaza → 503. Una vez
detectado el fallo, cero errores: los 3448 restantes fueron 200 servidos por
app2. Sin la HA, el 100% habría fallado.

### Estado en HAProxy stats durante el fallo

```
app1: DOWN (chk 1 1)
app2: UP
BACKEND: UP        ← el servicio nunca cayó
```

CSV completo de stats: no se adjunta binario; `configs/haproxy-final.cfg`
tiene la config. Reporte hey íntegro: `hey-report-failover.txt`.

### Tiempo de detección real

- **Detección de caída:** ventana de `fall 3 × inter 3s = 9 s` desde el primer
  check fallido hasta marcar DOWN (observado ~20 s totales porque el shutdown
  ACPI grácil tarda en dejar de aceptar conexiones antes de que empiecen a
  fallar los checks).
- **Reincorporación:** ~55 s (dominado por el arranque de la VM + Docker +
  contenedor; los health checks `rise 2` añaden ~6 s finales).

## 4. Prometheus scrapea /metrics de las apps

Job `portafolio-app` añadido a `configs/monitoring/prometheus.yml`:

```
up{job="portafolio-app"}:  vm-app1=1  vm-app2=1
```

## Estado final Unidad IV (HA local)

| Componente | Estado |
|---|---|
| App FastAPI app1/app2 (health/api/metrics) | Operativo, DB real |
| HAProxy leastconn + TLS + httpchk /health | Operativo |
| Failover app1 (50×503, resto servido por app2) | Demostrado |
| Reincorporación automática app1 | Demostrada (~55 s) |
| Prometheus scrape de app metrics | Operativo (2/2 up) |
