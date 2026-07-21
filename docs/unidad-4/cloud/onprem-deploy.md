# Deploy on-premise unificado (app1/app2) + demo asíncrono sin internet

Despliega el mismo portal (con login y **alta de clientes**) en los nodos de la sede.
La versión on-prem lee y **escribe** directo en PostgreSQL (vm-db) → funciona sin internet.

Fuente: `configs/portafolio-app/` (main.py, static/, docker-compose.yml, Dockerfile).
Imagen nueva: `portafolio-app:2.0`. Acceso por HAProxy: **https://10.0.50.10**.

> El deploy lo corres tú (SSH a las VMs con credenciales; Claude no puede). El código ya
> está listo en el repo.

## 1) Actualizar app1 y app2
En **cada** VM (vm-app1 10.0.50.21, vm-app2 10.0.50.22), con la carpeta del proyecto
ya presente (o copiada por scp/git):

```bash
# copia configs/portafolio-app/ a la VM (si no tienes el repo allí), luego:
cd ~/portafolio-app            # carpeta con docker-compose.yml
docker compose up -d --build   # reconstruye portafolio-app:2.0 y reinicia
docker compose logs --tail=5
```

`SESSION_SECRET` ya viene fijo e **idéntico** en el compose (necesario para que HAProxy
balancee sesiones entre app1 y app2). `DATABASE_URL` apunta a vm-db.

## 2) Verificar (desde el host o cualquier equipo de la LAN)
```bash
curl -k https://10.0.50.10/health                 # 200 (público, lo usa HAProxy)
curl -k -I https://10.0.50.10/                    # 302 -> /login
# login y alta:
curl -k -c j.txt -X POST https://10.0.50.10/api/login \
  -H 'Content-Type: application/json' -d '{"username":"empleado","password":"studio2026"}'
curl -k -b j.txt https://10.0.50.10/api/clientes
curl -k -b j.txt -X POST https://10.0.50.10/api/clientes \
  -H 'Content-Type: application/json' -d '{"nombre":"Cliente Nuevo SAC"}'
```
Navegador: **https://10.0.50.10** (acepta el cert de la CA propia) → login
`empleado` / `studio2026` → agrega clientes.

> Entra siempre por HAProxy (`10.0.50.10`), no por `10.0.50.21:8000` directo: la cookie
> de sesión es `Secure` y requiere HTTPS (HAProxy termina el TLS).

## 3) Demo asíncrono + sin internet (el argumento del proyecto)
1. **Trabajo local (presencial):** en `https://10.0.50.10`, agrega 2-3 clientes.
   Se guardan en PostgreSQL de la sede. *No se usó internet.*
2. **Propagación al cloud:** en el host corre el puente
   `PATH=$HOME/.local/bin:$PATH ./bridge-sync.sh --loop 30`.
   En `https://jhojandje.duckdns.org` (nodo remoto) aparecen esos clientes.
3. **Corte de internet:** detén el sync (Ctrl-C) o desconecta la WAN.
   - La sede `https://10.0.50.10` **sigue funcionando**: los presenciales siguen
     agregando clientes (asincronismo: trabajan sin esperar al enlace).
   - El cloud queda con la última copia (datos que envejecen).
3. **Reconexión:** reanuda `bridge-sync.sh`. El cloud se pone al día con lo que se
   trabajó offline → los remotos ven los nuevos clientes.

Conclusión: el trabajo del equipo **no se detiene sin internet**; el enlace solo sincroniza
de forma asíncrona a los remotos cuando está disponible.

## Notas
- `/metrics` sigue público → Prometheus scrapea app1/app2 igual que antes.
- El failover HAProxy (Unidad IV) sigue válido: apaga app1 y app2 atiende.
- Usuarios demo: `empleado`/`studio2026`, `admin`/`studio-admin-2026`. En producción
  saldrían del directorio LDAP (variable `USERS_FILE` con el JSON del directorio).
