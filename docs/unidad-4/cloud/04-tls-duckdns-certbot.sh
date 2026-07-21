#!/usr/bin/env bash
#
# 04-tls-duckdns-certbot.sh — TLS Let's Encrypt (certbot standalone) + DuckDNS.
# Correr DENTRO de la instancia EC2 (ssh), como usuario ubuntu con sudo.
#
# Arquitectura TLS:
#   Internet --443--> nginx (host, termina TLS) --> http://127.0.0.1:30080 (NodePort k3s) --> pod
#   certbot standalone usa el puerto 80 un instante para el reto HTTP-01.
#
# Prerrequisito: tu subdominio DuckDNS ya apunta a la Elastic IP.
set -euo pipefail

# ------- CONFIG -------
DUCKDNS_SUB="jhojandje"                    # -> jhojandje.duckdns.org
EMAIL="TU_CORREO@example.com"
# Token secreto: se lee de secrets.env (gitignored). NO poner el token aquí.
SECRETS="$(dirname "$0")/secrets.env"
# shellcheck disable=SC1090
[ -f "$SECRETS" ] && source "$SECRETS"
: "${DUCKDNS_TOKEN:?falta DUCKDNS_TOKEN: crea secrets.env con DUCKDNS_TOKEN=...}"
# ----------------------
DOMAIN="${DUCKDNS_SUB}.duckdns.org"

echo "==> 1) Actualiza DuckDNS -> IP pública actual"
curl -s "https://www.duckdns.org/update?domains=${DUCKDNS_SUB}&token=${DUCKDNS_TOKEN}&ip=" ; echo

echo "==> 2) Instala nginx + certbot"
sudo apt-get update -y
sudo apt-get install -y nginx certbot

echo "==> 3) Emite certificado (standalone; nginx se detiene un momento)"
sudo systemctl stop nginx
sudo certbot certonly --standalone -d "$DOMAIN" \
    --non-interactive --agree-tos -m "$EMAIL"

echo "==> 4) nginx como terminador TLS -> NodePort 30080"
sudo tee /etc/nginx/sites-available/portafolio >/dev/null <<NGINX
server {
    listen 80;
    server_name ${DOMAIN};
    return 301 https://\$host\$request_uri;
}
server {
    listen 443 ssl;
    server_name ${DOMAIN};

    ssl_certificate     /etc/letsencrypt/live/${DOMAIN}/fullchain.pem;
    ssl_certificate_key /etc/letsencrypt/live/${DOMAIN}/privkey.pem;

    location / {
        proxy_pass http://127.0.0.1:30080;
        proxy_set_header Host \$host;
        proxy_set_header X-Real-IP \$remote_addr;
        proxy_set_header X-Forwarded-For \$proxy_add_x_forwarded_for;
        proxy_set_header X-Forwarded-Proto \$scheme;
    }
}
NGINX
sudo ln -sf /etc/nginx/sites-available/portafolio /etc/nginx/sites-enabled/portafolio
sudo rm -f /etc/nginx/sites-enabled/default
sudo nginx -t
sudo systemctl restart nginx

echo "==========================================================="
echo " HTTPS listo:  https://${DOMAIN}"
echo " Prueba:       curl -I https://${DOMAIN}/health"
echo "==========================================================="
