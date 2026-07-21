#!/bin/bash
#
# 02-userdata-setup.sh — user-data (cloud-init) que corre como ROOT al primer arranque.
# Se pasa a la instancia con: run-instances --user-data file://02-userdata-setup.sh
#
# Hace 2 cosas CRÍTICAS en una t3.micro (1 GB RAM):
#   A) 2 GB de SWAP  (sin esto k3s + build de imagen mata la instancia por OOM)
#   B) Instala k3s mínimo (sin traefik, sin metrics-server, sin serv-lb)
set -euxo pipefail

# ---------------------------------------------------------------------------
# A) SWAP 2 GB  (requisito #5)
# ---------------------------------------------------------------------------
if [ ! -f /swapfile ]; then
    fallocate -l 2G /swapfile || dd if=/dev/zero of=/swapfile bs=1M count=2048
    chmod 600 /swapfile
    mkswap /swapfile
    swapon /swapfile
    echo '/swapfile none swap sw 0 0' >> /etc/fstab
    # menos agresivo al swap: prioriza RAM
    sysctl -w vm.swappiness=10
    echo 'vm.swappiness=10' >> /etc/sysctl.d/99-swap.conf
fi

# ---------------------------------------------------------------------------
# B) k3s mínimo  (requisito #7)  — 1 nodo, foco self-healing
# ---------------------------------------------------------------------------
curl -sfL https://get.k3s.io | \
    INSTALL_K3S_EXEC="--disable traefik --disable metrics-server --disable servicelb" sh -

# kubeconfig utilizable por el usuario ubuntu
install -d -o ubuntu -g ubuntu /home/ubuntu/.kube
cp /etc/rancher/k3s/k3s.yaml /home/ubuntu/.kube/config
chown ubuntu:ubuntu /home/ubuntu/.kube/config
echo 'export KUBECONFIG=/home/ubuntu/.kube/config' >> /home/ubuntu/.bashrc

# docker.io SOLO para construir la imagen nativa amd64 (sin buildx) e importarla a k3s
apt-get update -y
apt-get install -y docker.io
usermod -aG docker ubuntu

echo "user-data OK: swap 2G + k3s minimo + docker (build) listos"
