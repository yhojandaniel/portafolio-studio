# Unidad IV — Demo Cloud AWS (fase final)

Réplica del Portafolio en **AWS EC2 t3.micro + k3s**, foco en **self-healing**.
Contraparte cloud del HA on-premise (HAProxy + 2 VMs) de la Unidad IV.

> ⚠️ **NO EJECUTAR hasta la semana de exposición.** Cuenta de créditos finitos
> (~1 semana de vida útil). Cada hora encendida / Elastic IP suelta gasta saldo.
> Todo aquí está **preparado, sin correr**.

## Presupuesto y estimación
- **Presupuesto**: 10 USD → alarmas 50% = **$5**, 80% = **$8**.
- t3.micro us-east-1 ≈ **$0.0104/h** (~$0.25/día). EBS 8 GB gp3 ≈ $0.64/mes.
- Elastic IP: gratis mientras esté **asociada** a instancia corriendo;
  **$0.005/h si queda suelta** o la instancia parada → por eso se libera al terminar.
- Demo real (encender solo días de prueba) ≈ **$2–4 USD**.

## Orden de ejecución (el día de la demo)

| Paso | Archivo | Dónde | Qué hace |
|---|---|---|---|
| 1 | `00-billing-alarm.sh` | laptop (aws cli) | Alarmas billing 50%/80% + SNS email. **Confirma el correo.** |
| 1b | AWS Budgets (ver abajo) | consola | Budget de créditos (recomendado, complementa CloudWatch) |
| 2 | `01-provision-ec2.sh` | laptop | Key pair, SG (22 solo mi IP; 80/443), EC2 t3.micro, Elastic IP. Pasa `02` como user-data. |
| 3 | *(automático)* `02-userdata-setup.sh` | instancia (boot) | 2 GB swap + k3s mínimo + docker (build) |
| 4 | DuckDNS | navegador | Apunta subdominio a la Elastic IP que imprimió el paso 2 |
| 5 | Build + import imagen | instancia | Ver bloque abajo (sin buildx) |
| 6 | `03-k3s-deploy.yaml` | instancia | `kubectl apply -f` → Deployment 1 réplica + NodePort + liveness |
| 7 | `04-tls-duckdns-certbot.sh` | instancia | Let's Encrypt (certbot standalone) + nginx 443→30080 |
| 8 | `05-demo-self-healing.md` | instancia | Guion evidencia: matar pod, ver recreación, HTTPS sigue |
| 9 | `comparativa-onprem-vs-cloud.md` | exposición | Cuadro HAProxy vs k3s |
| 10 | `06-teardown.sh` | laptop | **TERMINA instancia + LIBERA Elastic IP** |

### Paso 5 — build imagen amd64 nativa e import a k3s (sin buildx, sin registry)
En la instancia, con la carpeta `app-cloud/` copiada (scp):
```bash
cd app-cloud
sudo docker build -t portafolio:cloud .
sudo docker save portafolio:cloud -o portafolio.tar
sudo k3s ctr images import portafolio.tar     # k3s usa containerd, no docker
sudo k3s ctr images ls | grep portafolio       # verifica
```
El Deployment usa `imagePullPolicy: Never` → no necesita registry.

Copiar archivos a la instancia:
```bash
scp -i portafolio-key.pem -r app-cloud 03-k3s-deploy.yaml 04-tls-duckdns-certbot.sh 05-demo-self-healing.md ubuntu@EIP:~
```

## 1b) AWS Budgets (recomendado además de CloudWatch)
CloudWatch billing alarms miran el gasto bruto. Para vigilar el **saldo de
créditos**, crea también un Budget de costos:
```bash
# Consola: Billing → Budgets → Create budget → Cost budget → 10 USD mensual,
# alertas al 50% y 80% del actual+previsto, email TU_CORREO@example.com.
```

## Seguridad (recordatorio)
- SSH (22) abierto **solo a tu IP** (`/32`). Si cambias de red, actualiza la regla.
- Puerto 6443 (API k3s) **cerrado** por defecto (`OPEN_6443=0` en `01`). Entras por SSH.
- La `.pem` de la key: `chmod 600`, no commitear (ya cubierto por `.gitignore` de `vms/`; verifica).

## Checklist de cierre (¡no olvidar!)
- [ ] `06-teardown.sh` ejecutado → instancia **terminated** (no solo stopped)
- [ ] Elastic IP **liberada** (release-address)
- [ ] Security Group borrado
- [ ] (opcional) key pair, alarmas y SNS borrados
- [ ] Consola AWS: nada en estado `running`, EC2 y EIP en cero

## Archivos
```
docs/unidad-4/cloud/
├── README.md                       (este runbook)
├── 00-billing-alarm.sh             billing 50/80% + SNS
├── 01-provision-ec2.sh             SG + EC2 t3.micro + Elastic IP
├── 02-userdata-setup.sh            swap 2G + k3s (user-data, boot)
├── 03-k3s-deploy.yaml              Deployment 1 réplica + NodePort + liveness
├── 04-tls-duckdns-certbot.sh       Let's Encrypt + nginx + DuckDNS
├── 05-demo-self-healing.md         guion de evidencia
├── 06-teardown.sh                  terminar + liberar EIP
├── comparativa-onprem-vs-cloud.md  cuadro para la exposición
└── app-cloud/                      variante SQLite del Portafolio (imagen amd64)
    ├── main.py
    ├── requirements.txt
    ├── Dockerfile
    └── static/index.html
```
