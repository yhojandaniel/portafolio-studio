#!/usr/bin/env bash
#
# 06-teardown.sh — LIMPIEZA FINAL. Corre esto en cuanto tengas la evidencia.
# Créditos finitos: cada hora encendida o EIP suelta cuesta.
#
# TERMINA la instancia (no solo stop) y LIBERA la Elastic IP.
# Lee IDs desde ./cloud-state.env (lo generó 01-provision-ec2.sh).
set -euo pipefail

if [ ! -f ./cloud-state.env ]; then
    echo "ERROR: no encuentro ./cloud-state.env. Usa la consola AWS a mano." >&2
    exit 1
fi
# shellcheck disable=SC1091
source ./cloud-state.env

echo "==> Recursos a eliminar:"
echo "    INSTANCE_ID=$INSTANCE_ID  EIP=$EIP  ALLOC_ID=$ALLOC_ID  SG_ID=$SG_ID"
read -r -p "¿Confirmas terminar TODO? (escribe SI): " ok
[ "$ok" = "SI" ] || { echo "Cancelado."; exit 1; }

echo "==> Desasociar y LIBERAR Elastic IP (deja de cobrar)"
ASSOC_ID=$(aws ec2 describe-addresses --allocation-ids "$ALLOC_ID" --region "$REGION" \
    --query 'Addresses[0].AssociationId' --output text 2>/dev/null || echo "None")
[ "$ASSOC_ID" != "None" ] && aws ec2 disassociate-address --association-id "$ASSOC_ID" --region "$REGION" || true
aws ec2 release-address --allocation-id "$ALLOC_ID" --region "$REGION"

echo "==> TERMINAR instancia (no stop)"
aws ec2 terminate-instances --instance-ids "$INSTANCE_ID" --region "$REGION" >/dev/null
aws ec2 wait instance-terminated --instance-ids "$INSTANCE_ID" --region "$REGION"

echo "==> Borrar Security Group"
aws ec2 delete-security-group --group-id "$SG_ID" --region "$REGION" || \
    echo "    (si falla, espera unos segundos a que se libere la ENI y reintenta)"

echo "==> (Opcional) borrar key pair:"
echo "    aws ec2 delete-key-pair --key-name $KEY_NAME --region $REGION"
echo "==> (Opcional) borrar alarmas/SNS:"
echo "    aws cloudwatch delete-alarms --alarm-names portafolio-billing-50pct portafolio-billing-80pct --region us-east-1"

rm -f ./cloud-state.env
echo "==> Limpieza completa. Verifica en consola que NO queda nada 'running'."
