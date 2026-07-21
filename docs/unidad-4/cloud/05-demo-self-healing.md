# Demo Self-Healing (k3s) — guion de evidencia

Objetivo: probar que Kubernetes recrea el pod solo y el sitio **sigue en HTTPS**
durante el proceso. Correr todo dentro de la instancia (ssh ubuntu@EIP).

Reemplaza `DOMINIO` por tu subdominio DuckDNS (ej. `portafolio-unheval.duckdns.org`).

## 0) Estado inicial
```bash
kubectl get pods -o wide
kubectl get svc portafolio
```
Captura: 1 pod `Running`, Service NodePort 30080.

## 1) Terminal A — monitor en vivo (dejar corriendo)
```bash
kubectl get pods -w
```

## 2) Terminal B — probe HTTPS continuo (dejar corriendo)
```bash
while true; do
  date +%T
  curl -s -o /dev/null -w "  HTTP %{http_code}\n" https://DOMINIO/health
  sleep 1
done
```

## 3) Terminal C — MATAR el pod
```bash
POD=$(kubectl get pod -l app=portafolio -o jsonpath='{.items[0].metadata.name}')
echo "Borrando $POD"
kubectl delete pod "$POD"
```

## 4) Evidencia a capturar
- **Terminal A**: el pod viejo pasa a `Terminating`, aparece uno NUEVO
  `ContainerCreating` -> `Running` (nombre distinto). => self-healing.
- **Terminal B**: puede haber 1-2 respuestas no-200 durante el corte; el sitio
  vuelve a `HTTP 200` en segundos sin intervención. Con readinessProbe el corte
  es mínimo.
- **Terminal C**: mensaje `pod ... deleted`.

## 5) Confirmación final
```bash
kubectl get pods -o wide          # nuevo pod Running, RESTARTS del Deployment
kubectl describe deploy portafolio | grep -A3 Events
curl -s https://DOMINIO/api/clientes | tee evidencia-api.json
```

## Notas para la exposición
- El Deployment mantiene el `replicas: 1` deseado: al perder el pod, el
  controlador crea otro para reconciliar estado real vs deseado.
- Diferencia clave vs on-premise: aquí NO hay un HAProxy vigilando; el propio
  orquestador (control-plane de k3s) hace el healing. La liveness probe además
  reinicia el contenedor si `/health` deja de responder aunque el proceso siga.
```
Archivos de evidencia sugeridos: capturas de las 3 terminales + evidencia-api.json.
```
