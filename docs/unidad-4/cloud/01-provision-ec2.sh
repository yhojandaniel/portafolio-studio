#!/usr/bin/env bash
#
# 01-provision-ec2.sh — Crea SG + key pair + EC2 t3.micro + Elastic IP.
# Ejecutar SOLO después de confirmar las alarmas de billing (00).
#
# Región: us-east-1   Instancia: t3.micro   SO: Ubuntu 22.04 amd64
set -euo pipefail

REGION="us-east-1"
NAME="portafolio-cloud"
KEY_NAME="portafolio-key"
KEY_FILE="./${KEY_NAME}.pem"
SG_NAME="portafolio-sg"
INSTANCE_TYPE="t3.micro"
VOL_SIZE=8                      # GiB gp3
USERDATA="file://02-userdata-setup.sh"

# Puerto 6443 (API de k3s) — cerrado por defecto. Poner en 1 solo si necesitas
# kubectl EXTERNO desde tu laptop. Para la demo entras por SSH, así que 0.
OPEN_6443=0

echo "==> Mi IP pública (para SSH 22)"
MY_IP=$(curl -s https://checkip.amazonaws.com)
echo "    MY_IP=$MY_IP"

echo "==> AMI Ubuntu 22.04 amd64 (SSM Canonical)"
AMI_ID=$(aws ssm get-parameters \
    --names /aws/service/canonical/ubuntu/server/22.04/stable/current/amd64/hvm/ebs-gp2/ami-id \
    --region "$REGION" --query 'Parameters[0].Value' --output text)
echo "    AMI_ID=$AMI_ID"

echo "==> Key pair ($KEY_NAME)"
if [ ! -f "$KEY_FILE" ]; then
    aws ec2 create-key-pair --key-name "$KEY_NAME" --region "$REGION" \
        --query 'KeyMaterial' --output text > "$KEY_FILE"
    chmod 600 "$KEY_FILE"
    echo "    Guardada: $KEY_FILE"
else
    echo "    Ya existe $KEY_FILE (reutilizo)"
fi

echo "==> Security Group ($SG_NAME)"
SG_ID=$(aws ec2 create-security-group \
    --group-name "$SG_NAME" \
    --description "Portafolio cloud demo" \
    --region "$REGION" --query 'GroupId' --output text)
echo "    SG_ID=$SG_ID"

# 22 SOLO mi IP
aws ec2 authorize-security-group-ingress --group-id "$SG_ID" --region "$REGION" \
    --protocol tcp --port 22 --cidr "${MY_IP}/32"
# 80 y 443 abiertos (web + Let's Encrypt HTTP-01)
aws ec2 authorize-security-group-ingress --group-id "$SG_ID" --region "$REGION" \
    --protocol tcp --port 80 --cidr 0.0.0.0/0
aws ec2 authorize-security-group-ingress --group-id "$SG_ID" --region "$REGION" \
    --protocol tcp --port 443 --cidr 0.0.0.0/0
# 6443 opcional (kubectl externo)
if [ "$OPEN_6443" = "1" ]; then
    aws ec2 authorize-security-group-ingress --group-id "$SG_ID" --region "$REGION" \
        --protocol tcp --port 6443 --cidr "${MY_IP}/32"
fi

echo "==> Lanzando instancia $INSTANCE_TYPE"
INSTANCE_ID=$(aws ec2 run-instances \
    --image-id "$AMI_ID" --instance-type "$INSTANCE_TYPE" \
    --key-name "$KEY_NAME" --security-group-ids "$SG_ID" \
    --user-data "$USERDATA" --region "$REGION" \
    --block-device-mappings "DeviceName=/dev/sda1,Ebs={VolumeSize=${VOL_SIZE},VolumeType=gp3}" \
    --tag-specifications "ResourceType=instance,Tags=[{Key=Name,Value=${NAME}}]" \
    --query 'Instances[0].InstanceId' --output text)
echo "    INSTANCE_ID=$INSTANCE_ID"

echo "==> Esperando estado running..."
aws ec2 wait instance-running --instance-ids "$INSTANCE_ID" --region "$REGION"

echo "==> Elastic IP (¡liberar al terminar! ver 06-teardown.sh)"
ALLOC_ID=$(aws ec2 allocate-address --domain vpc --region "$REGION" \
    --query 'AllocationId' --output text)
aws ec2 associate-address --instance-id "$INSTANCE_ID" \
    --allocation-id "$ALLOC_ID" --region "$REGION" >/dev/null
EIP=$(aws ec2 describe-addresses --allocation-ids "$ALLOC_ID" --region "$REGION" \
    --query 'Addresses[0].PublicIp' --output text)

# Guardar IDs para el teardown
cat > ./cloud-state.env <<EOF
REGION=$REGION
INSTANCE_ID=$INSTANCE_ID
SG_ID=$SG_ID
ALLOC_ID=$ALLOC_ID
EIP=$EIP
KEY_NAME=$KEY_NAME
EOF

echo "==========================================================="
echo " Instancia lista."
echo "   Elastic IP : $EIP"
echo "   SSH        : ssh -i $KEY_FILE ubuntu@$EIP"
echo "   Estado     : ./cloud-state.env (usado por 06-teardown.sh)"
echo " Siguiente   : apunta tu DuckDNS a $EIP y corre 04-tls-duckdns-certbot.sh"
echo "==========================================================="
