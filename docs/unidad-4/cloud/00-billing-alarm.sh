#!/usr/bin/env bash
#
# 00-billing-alarm.sh — Alarmas de facturación ANTES de encender nada.
#
# Regla del proyecto: cuenta de créditos finitos (~1 semana de vida).
# Presupuesto confirmado: 10 USD  ->  alarma 50% = 5 USD, 80% = 8 USD.
#
# NOTA IMPORTANTE (leer una vez):
#   - Las métricas de facturación de CloudWatch SOLO viven en us-east-1.
#   - Requiere activar antes: Billing console -> Billing preferences ->
#     "Receive CloudWatch billing alerts" (marcar y guardar). Sin esto la
#     métrica AWS/Billing EstimatedCharges no aparece.
#   - EstimatedCharges refleja el gasto BRUTO (antes de aplicar créditos),
#     que es justo lo que queremos vigilar para no quemar créditos.
#
# Alternativa recomendada además de esto: AWS Budgets (ver README, sección 1b),
# que sí entiende el saldo de créditos. Aquí dejamos las 2 alarmas CloudWatch
# tal como pide el runbook (#1).
set -euo pipefail

REGION="us-east-1"                       # obligatorio para métricas de billing
ALERT_EMAIL="TU_CORREO@example.com"
SNS_TOPIC_NAME="portafolio-billing-alerts"
THRESH_50=5     # 50% de 10 USD
THRESH_80=8     # 80% de 10 USD

echo "==> Creando/obteniendo topic SNS ($SNS_TOPIC_NAME) en $REGION"
TOPIC_ARN=$(aws sns create-topic \
    --name "$SNS_TOPIC_NAME" \
    --region "$REGION" \
    --query 'TopicArn' --output text)
echo "    TopicArn: $TOPIC_ARN"

echo "==> Suscribiendo email $ALERT_EMAIL (CONFIRMA el correo que llega)"
aws sns subscribe \
    --topic-arn "$TOPIC_ARN" \
    --protocol email \
    --notification-endpoint "$ALERT_EMAIL" \
    --region "$REGION" >/dev/null
echo "    Revisa tu bandeja y pulsa 'Confirm subscription'."

echo "==> Alarma 50% ($THRESH_50 USD)"
aws cloudwatch put-metric-alarm \
    --alarm-name "portafolio-billing-50pct" \
    --alarm-description "Gasto AWS >= 5 USD (50% del presupuesto)" \
    --namespace "AWS/Billing" --metric-name "EstimatedCharges" \
    --dimensions Name=Currency,Value=USD \
    --statistic Maximum --period 21600 --evaluation-periods 1 \
    --threshold "$THRESH_50" --comparison-operator GreaterThanOrEqualToThreshold \
    --alarm-actions "$TOPIC_ARN" \
    --region "$REGION"

echo "==> Alarma 80% ($THRESH_80 USD)"
aws cloudwatch put-metric-alarm \
    --alarm-name "portafolio-billing-80pct" \
    --alarm-description "Gasto AWS >= 8 USD (80% del presupuesto)" \
    --namespace "AWS/Billing" --metric-name "EstimatedCharges" \
    --dimensions Name=Currency,Value=USD \
    --statistic Maximum --period 21600 --evaluation-periods 1 \
    --threshold "$THRESH_80" --comparison-operator GreaterThanOrEqualToThreshold \
    --alarm-actions "$TOPIC_ARN" \
    --region "$REGION"

echo "==> Listo. Alarmas activas. NO continúes hasta confirmar el email de SNS."
