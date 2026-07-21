# Cuadro comparativo — On-Premise (HAProxy) vs Cloud (k3s)

Portafolio desplegado de dos formas dentro del mismo proyecto.

| Dimensión | On-Premise · Unidad IV (local KVM) | Cloud · Unidad IV (AWS) |
|---|---|---|
| **Plataforma** | libvirt/KVM, red `portafolio-net` (10.0.50.0/24) | AWS EC2 t3.micro, us-east-1 |
| **Balanceo de carga** | HAProxy `leastconn`, 2 backends (app1/app2) | Service de k3s (NodePort); 1 réplica en la demo |
| **Alta disponibilidad** | Redundancia activa: 2 VMs app; HAProxy saca la caída | Self-healing: control-plane recrea el pod caído |
| **Detección de fallos** | `option httpchk GET /health`, inter 3s fall 3 | livenessProbe GET /health, period 5s fail 3 |
| **Recuperación** | Manual/externa: reiniciar la VM app caída | Automática: Deployment reconcilia `replicas` |
| **Escalado** | Añadir VM + línea `server` en HAProxy (manual) | `kubectl scale --replicas=N` (declarativo) |
| **Base de datos** | PostgreSQL dedicado (vm-db) + backups | SQLite embebido (demo mínima, sin BD pesada) |
| **TLS** | CA propia, cert en HAProxy (`haproxy-portafolio.pem`) | Let's Encrypt (certbot) + nginx, dominio DuckDNS |
| **Red / exposición** | LAN privada, IP fija libvirt | Elastic IP pública, Security Group (22/80/443) |
| **Almacenamiento** | qcow2 + NFS/RAID1 (vm-nas) | EBS gp3 8 GB; emptyDir efímero para el pod |
| **Observabilidad** | Prometheus + Grafana (stack local) | `kubectl get/describe`, logs (stack mínimo) |
| **Costo** | Hardware propio, 0 costo marginal | Por hora: ~$0.0104/h t3.micro + EIP si suelta |
| **Arranque** | autoinstall subiquity (ISO) | cloud-init user-data (swap + k3s) |
| **Gestión** | Imperativa (scripts, virsh, ssh) | Declarativa (YAML, estado deseado) |

## Lectura para la exposición
- **On-prem**: la HA la da la *redundancia* (2 apps) y un balanceador externo
  que expulsa lo caído. Recuperar la instancia caída es tarea del operador.
- **Cloud**: la HA la da el *orquestador*. Con 1 sola réplica ya hay tolerancia
  a fallo del pod porque el control-plane reconcilia el estado deseado. Escalar
  y actualizar es declarativo.
- **Trade-off**: on-prem = control total y costo fijo; cloud = elasticidad y
  automatización, pagando por hora y dependiendo del proveedor.
