#!/usr/bin/env bash
#
# redeploy-app.sh — Re-despliega la app tras EDITAR app-cloud/ (frontend o main.py).
# Personalización rápida: cambia static/index.html o los clientes en main.py y corre esto.
set -euo pipefail

cd "$(dirname "$0")"
[ -f cloud-state.env ] && source cloud-state.env
EIP="${EIP:?falta EIP (mira cloud-state.env)}"
KEY=./portafolio-key.pem
SSH="ssh -i $KEY -o StrictHostKeyChecking=no ubuntu@$EIP"

echo "==> subir app-cloud a la instancia"
scp -i "$KEY" -o StrictHostKeyChecking=no -q -r app-cloud "ubuntu@$EIP:~"

echo "==> rebuild + import + rollout"
$SSH 'bash -s' <<'REMOTE'
set -e
cd ~/app-cloud
sudo docker build -t portafolio:cloud . | tail -2
sudo docker save portafolio:cloud -o /tmp/portafolio.tar
sudo k3s ctr images import /tmp/portafolio.tar | tail -1
sudo k3s kubectl rollout restart deploy/portafolio
sudo k3s kubectl rollout status deploy/portafolio --timeout=120s
sudo k3s kubectl get pods -o wide
REMOTE
echo "==> listo: https://jhojandje.duckdns.org"
