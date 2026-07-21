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

## Notas
- El frontend `:8080` de HAProxy solo escucha en `10.0.50.10` (LAN/túnel), no expuesto a
  internet (el SG del cloud tampoco abre 8080).
- El self-healing k3s del fallback sigue demostrable (evidencia en `evidencia/`).
- Producción: los usuarios saldrían del directorio LDAP (`USERS_FILE`).
