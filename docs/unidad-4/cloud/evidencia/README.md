# Evidencia — Demo Cloud AWS (self-healing k3s)

Desplegado el 2026-07-20. EC2 t3.micro us-east-1 + k3s + HTTPS Let's Encrypt.

## Recursos
- **URL**: https://jhojandje.duckdns.org  (HTTP 80 redirige a 443)
- Elastic IP: ELASTIC_IP_DEL_NODO
- Instancia: INSTANCE_ID · Security Group: SECURITY_GROUP_ID
- Cuenta: ID_DE_CUENTA_AWS (usuario USUARIO_AWS)

## Verificación stack (HTTPS 200)
- `GET /health` → `{"status":"ok","node":"portafolio-<pod>"}`
- `GET /api/clientes` → SQLite (Ana Torres, Luis Perez, Maria Gomez)
- Home `/` → 200 · redirect 80→443 → 301

## Demo self-healing (ver self-healing.log)
1. Estado: 1 pod `Running`.
2. `kubectl delete pod <pod>` → el Deployment crea otro pod (nombre distinto) solo.
3. Nuevo pod `0/1 → 1/1 Running` en ~9 s.
4. Probe HTTPS continuo (https-probe.log): **65× HTTP 200**, ventana ~7 s con
   `1×000 + 4×502` durante la recreación, luego 200 estable.

Interpretación: con 1 réplica hay un micro-corte al recrear; el control-plane de
k3s reconcilia el estado deseado sin intervención (self-healing). Escalar a 2
réplicas eliminaría el corte (trade-off costo).

## Archivos
- `self-healing.log` — snapshots kubectl (delete + recreación)
- `https-probe.log` — probe HTTPS 0.5s durante el corte
