#!/usr/bin/env bash
# =============================================================================
# configurar_cloudwatch.sh - EFT ADY1103, Andys Motors
# -----------------------------------------------------------------------------
# Ejecutar en AWS CloudShell (us-east-1). Es idempotente: se puede repetir.
# Crea: retencion del Log Group, 7 filtros metricos (metricas personalizadas),
# 3 alarmas ligadas a SNS, el dashboard unificado y las etiquetas FinOps.
# No contiene credenciales: usa el rol de la sesion de CloudShell (voclabs).
# =============================================================================
set -euo pipefail

REGION="us-east-1"
LOG_GROUP="${LOG_GROUP:-/andysmotors/plataformas}"   # donde el agente envia los 6 logs
NS="AndysMotors/Incidente"                            # namespace de las metricas personalizadas
TOPIC_NAME="${TOPIC_NAME:-andysmotors-alertas}"       # topico SNS de soporte (creado en la EP3)
DASHBOARD="AndysMotors-EFT-Incidente"
INSTANCE_NAME="andys-motors"

# Taxonomia FinOps de la EP4 (5 claves obligatorias)
TAGS_KV=(Entorno=lab Responsable=sre@andysmotors.cl CentroDeCostos=CC-100-TI Proyecto=observabilidad Plataforma=transversal)
TAGS_CLI=(); for kv in "${TAGS_KV[@]}"; do TAGS_CLI+=("Key=${kv%%=*},Value=${kv#*=}"); done

export AWS_DEFAULT_REGION="$REGION"
ACCOUNT=$(aws sts get-caller-identity --query Account --output text)
TOPIC_ARN="arn:aws:sns:${REGION}:${ACCOUNT}:${TOPIC_NAME}"
aws sns get-topic-attributes --topic-arn "$TOPIC_ARN" >/dev/null \
  || { echo "No existe el topico $TOPIC_ARN"; exit 1; }
INSTANCE_ID=$(aws ec2 describe-instances \
  --filters "Name=tag:Name,Values=${INSTANCE_NAME}" "Name=instance-state-name,Values=running" \
  --query 'Reservations[0].Instances[0].InstanceId' --output text)
echo "Cuenta $ACCOUNT | Topico $TOPIC_ARN | Instancia $INSTANCE_ID | Log Group $LOG_GROUP"

# --- 1. Retencion -------------------------------------------------------------
echo "[1/5] Retencion de 30 dias en $LOG_GROUP"
aws logs put-retention-policy --log-group-name "$LOG_GROUP" --retention-in-days 30

# --- 2. Filtros metricos ------------------------------------------------------
# filtro <nombre> <patron> <valor> [defaultValue] [unidad]
filtro() {
  local nombre="$1" patron="$2" valor="$3" defecto="${4:-}" unidad="${5:-Count}"
  local t="metricName=${nombre},metricNamespace=${NS},metricValue=${valor},unit=${unidad}"
  [[ -n "$defecto" ]] && t="${t},defaultValue=${defecto}"
  aws logs put-metric-filter --log-group-name "$LOG_GROUP" --filter-name "EFT-${nombre}" \
    --filter-pattern "$patron" --metric-transformations "$t"
  echo "   filtro EFT-${nombre} -> ${NS}/${nombre}"
}
echo "[2/5] Filtros metricos"
PAGO='$.servicio = "pagos" && $.ruta = "/api/pagos" && $.metodo = "POST" && $.mensaje = "peticion atendida"'
filtro AgendamientosSolicitados '{ $.servicio = "agenda" && $.mensaje = "peticion atendida" && $.metodo = "POST" && $.ruta = "/api/agendamientos" && $.status != 400 }' 1 0
filtro AgendamientosDescartados '{ $.mensaje = "agendamiento descartado sin persistir" }' 1 0
filtro OportunidadesSinCliente  '{ $.mensaje = "oportunidad creada sin cliente asociado" }' 1 0
filtro PagosIntentados          "{ ${PAGO} }" 1 0
filtro PagosRechazados          "{ ${PAGO} && \$.status = 402 }" 1 0
filtro LatenciaPagosMs          "{ ${PAGO} }" '$.duracion_ms' '' Milliseconds
filtro ErroresPlataformas       '{ $.nivel = "error" }' 1 0

# --- 3. Alarmas -> SNS --------------------------------------------------------
echo "[3/5] Alarmas"
ratio_alarm() {   # ratio_alarm <nombre> <descripcion> <numerador> <denominador> <umbral%>
  local nombre="$1" desc="$2" num="$3" den="$4" umbral="$5"
  aws cloudwatch put-metric-alarm --alarm-name "$nombre" --alarm-description "$desc" \
    --metrics "[
      {\"Id\":\"m1\",\"ReturnData\":false,\"MetricStat\":{\"Metric\":{\"Namespace\":\"${NS}\",\"MetricName\":\"${num}\"},\"Period\":60,\"Stat\":\"Sum\"}},
      {\"Id\":\"m2\",\"ReturnData\":false,\"MetricStat\":{\"Metric\":{\"Namespace\":\"${NS}\",\"MetricName\":\"${den}\"},\"Period\":60,\"Stat\":\"Sum\"}},
      {\"Id\":\"e1\",\"ReturnData\":true,\"Label\":\"% ${num}/${den}\",\"Expression\":\"IF(m2 > 0, 100 * m1 / m2, 0)\"}
    ]" \
    --comparison-operator GreaterThanThreshold --threshold "$umbral" \
    --evaluation-periods 3 --datapoints-to-alarm 2 --treat-missing-data notBreaching \
    --alarm-actions "$TOPIC_ARN" --ok-actions "$TOPIC_ARN"
  echo "   alarma $nombre (> ${umbral}%)"
}
ratio_alarm AndysMotors-EFT-Agenda-ExitoBajoSLA \
  "AC-5. Agendamientos respondidos 201 pero NO guardados sobre el 2% (SLA exito de negocio >= 98%). Revisar el ultimo despliegue de Agenda." \
  AgendamientosDescartados AgendamientosSolicitados 2
ratio_alarm AndysMotors-EFT-Pagos-RechazoAnormal \
  "Pagos rechazados sobre el 10% (normal 4%). Posible antifraude o degradacion del proveedor externo." \
  PagosRechazados PagosIntentados 10
aws cloudwatch put-metric-alarm --alarm-name AndysMotors-EFT-Pagos-LatenciaSobreSLA \
  --alarm-description "Latencia promedio de POST /api/pagos sobre 3 s (SLA de latencia). Revisar proveedor externo y base de datos." \
  --namespace "$NS" --metric-name LatenciaPagosMs --statistic Average --period 60 \
  --comparison-operator GreaterThanThreshold --threshold 3000 \
  --evaluation-periods 3 --datapoints-to-alarm 2 --treat-missing-data notBreaching \
  --alarm-actions "$TOPIC_ARN" --ok-actions "$TOPIC_ARN"
echo "   alarma AndysMotors-EFT-Pagos-LatenciaSobreSLA (> 3000 ms)"

# --- 4. Dashboard unificado ---------------------------------------------------
echo "[4/5] Dashboard $DASHBOARD"
A1="arn:aws:cloudwatch:${REGION}:${ACCOUNT}:alarm"
Q="SOURCE '${LOG_GROUP}'"
cat > /tmp/dashboard-eft.json <<EOF
{
  "start": "-PT1H", "periodOverride": "inherit",
  "widgets": [
    {"type":"text","x":0,"y":0,"width":24,"height":2,"properties":{"markdown":"## Andys Motors - Incidente INC-2026-1114 (dashboard unificado)\\nLogs de las 6 plataformas en **${LOG_GROUP}** procesados con filtros metricos (namespace **${NS}**) y Logs Insights. Umbrales = SLA del post-mortem: exito de agenda >= 98%, rechazo de pagos normal 4%, latencia <= 3 s."}},
    {"type":"alarm","x":0,"y":2,"width":24,"height":3,"properties":{"title":"Estado de las alarmas de negocio (notifican a soporte por SNS)","alarms":["${A1}:AndysMotors-EFT-Agenda-ExitoBajoSLA","${A1}:AndysMotors-EFT-Pagos-RechazoAnormal","${A1}:AndysMotors-EFT-Pagos-LatenciaSobreSLA"]}},
    {"type":"metric","x":0,"y":5,"width":8,"height":6,"properties":{"title":"Agenda: solicitados vs. descartados sin guardar (por minuto)","region":"${REGION}","view":"timeSeries","stat":"Sum","period":60,
      "metrics":[["${NS}","AgendamientosSolicitados",{"label":"Solicitados","color":"#1f77b4"}],[".","AgendamientosDescartados",{"label":"Descartados sin guardar","color":"#d62728"}]],
      "yAxis":{"left":{"label":"Agendamientos / min","min":0}}}},
    {"type":"metric","x":8,"y":5,"width":8,"height":6,"properties":{"title":"Agenda: % de agendamientos perdidos (SLA: maximo 2%)","region":"${REGION}","view":"timeSeries","period":60,
      "metrics":[[{"expression":"IF(m2 > 0, 100 * m1 / m2, 0)","label":"% perdidos","id":"e1","color":"#d62728"}],["${NS}","AgendamientosDescartados",{"id":"m1","stat":"Sum","visible":false}],[".","AgendamientosSolicitados",{"id":"m2","stat":"Sum","visible":false}]],
      "annotations":{"horizontal":[{"label":"SLA 2%","value":2,"color":"#ff7f0e"}]},"yAxis":{"left":{"label":"%","min":0,"max":100}}}},
    {"type":"metric","x":16,"y":5,"width":8,"height":6,"properties":{"title":"CRM: oportunidades creadas sin cliente (por minuto)","region":"${REGION}","view":"timeSeries","stat":"Sum","period":60,
      "metrics":[["${NS}","OportunidadesSinCliente",{"label":"Sin cliente","color":"#ff7f0e"}]],"yAxis":{"left":{"label":"Oportunidades / min","min":0}}}},
    {"type":"metric","x":0,"y":11,"width":8,"height":6,"properties":{"title":"Pagos: % rechazados (normal 4%, alarma 10%)","region":"${REGION}","view":"timeSeries","period":60,
      "metrics":[[{"expression":"IF(m2 > 0, 100 * m1 / m2, 0)","label":"% rechazados","id":"e1","color":"#d62728"}],["${NS}","PagosRechazados",{"id":"m1","stat":"Sum","visible":false}],[".","PagosIntentados",{"id":"m2","stat":"Sum","visible":false}]],
      "annotations":{"horizontal":[{"label":"Normal 4%","value":4,"color":"#2ca02c"},{"label":"Alarma 10%","value":10,"color":"#d62728"}]},"yAxis":{"left":{"label":"%","min":0,"max":100}}}},
    {"type":"metric","x":8,"y":11,"width":8,"height":6,"properties":{"title":"Pagos: latencia de POST /api/pagos (ms)","region":"${REGION}","view":"timeSeries","period":60,
      "metrics":[["${NS}","LatenciaPagosMs",{"stat":"Average","label":"Promedio"}],["...",{"stat":"Maximum","label":"Maximo"}]],
      "annotations":{"horizontal":[{"label":"SLO 2 s","value":2000,"color":"#ff7f0e"},{"label":"SLA 3 s","value":3000,"color":"#d62728"}]},"yAxis":{"left":{"label":"Milisegundos","min":0}}}},
    {"type":"metric","x":16,"y":11,"width":8,"height":6,"properties":{"title":"Errores en logs vs. CPU de la EC2","region":"${REGION}","view":"timeSeries","period":60,
      "metrics":[["${NS}","ErroresPlataformas",{"stat":"Sum","label":"Errores en logs / min"}],["AWS/EC2","CPUUtilization","InstanceId","${INSTANCE_ID}",{"stat":"Average","label":"CPU EC2 %","yAxis":"right"}]],
      "yAxis":{"left":{"label":"Errores / min","min":0},"right":{"label":"CPU %","min":0,"max":100}}}},
    {"type":"log","x":0,"y":17,"width":12,"height":7,"properties":{"title":"Logs Insights: advertencias y errores por plataforma","region":"${REGION}","view":"table",
      "query":"${Q} | filter nivel in [\"warn\",\"error\"] and mensaje != \"escenario de falla modificado\" | stats count(*) as eventos by servicio, nivel, mensaje | sort eventos desc"}},
    {"type":"log","x":12,"y":17,"width":12,"height":7,"properties":{"title":"Logs Insights: latencia p95 y peticiones por plataforma","region":"${REGION}","view":"table",
      "query":"${Q} | filter mensaje = \"peticion atendida\" and ruta not in [\"/health\",\"/metrics\"] | stats count(*) as peticiones, avg(duracion_ms) as prom_ms, pct(duracion_ms, 95) as p95_ms by servicio | sort p95_ms desc"}},
    {"type":"log","x":0,"y":24,"width":12,"height":7,"properties":{"title":"Logs Insights: agendamientos perdidos por sucursal","region":"${REGION}","view":"bar",
      "query":"${Q} | filter mensaje = \"agendamiento descartado sin persistir\" | stats count(*) as perdidos by sucursal | sort perdidos desc"}},
    {"type":"log","x":12,"y":24,"width":12,"height":7,"properties":{"title":"Logs Insights: linea de tiempo de eventos de negocio (por minuto)","region":"${REGION}","view":"timeSeries",
      "query":"${Q} | filter mensaje in [\"agendamiento descartado sin persistir\",\"oportunidad creada sin cliente asociado\"] or (servicio = \"pagos\" and status = 402) | stats count(*) as eventos by bin(1m), mensaje"}}
  ]
}
EOF
aws cloudwatch put-dashboard --dashboard-name "$DASHBOARD" --dashboard-body file:///tmp/dashboard-eft.json \
  --query 'DashboardValidationMessages' --output text

# --- 5. Etiquetas FinOps ------------------------------------------------------
echo "[5/5] Etiquetas"
LG_ARN="arn:aws:logs:${REGION}:${ACCOUNT}:log-group:${LOG_GROUP}"
aws resourcegroupstaggingapi tag-resources --resource-arn-list \
  "$LG_ARN" "${A1}:AndysMotors-EFT-Agenda-ExitoBajoSLA" "${A1}:AndysMotors-EFT-Pagos-RechazoAnormal" "${A1}:AndysMotors-EFT-Pagos-LatenciaSobreSLA" \
  --tags "$(IFS=,; echo "${TAGS_KV[*]}")" --query 'FailedResourcesMap'
aws cloudwatch tag-resource --resource-arn "arn:aws:cloudwatch::${ACCOUNT}:dashboard/${DASHBOARD}" --tags "${TAGS_CLI[@]}" \
  || echo "   (no se pudo etiquetar el dashboard; etiquetarlo desde la consola)"
# Las alarmas de agenda pertenecen a la plataforma agenda; las de pagos a pagos
aws cloudwatch tag-resource --resource-arn "${A1}:AndysMotors-EFT-Agenda-ExitoBajoSLA" --tags Key=Plataforma,Value=agenda
aws cloudwatch tag-resource --resource-arn "${A1}:AndysMotors-EFT-Pagos-RechazoAnormal" --tags Key=Plataforma,Value=pagos
aws cloudwatch tag-resource --resource-arn "${A1}:AndysMotors-EFT-Pagos-LatenciaSobreSLA" --tags Key=Plataforma,Value=pagos

echo; echo "Listo. Resumen:"
aws logs describe-metric-filters --log-group-name "$LOG_GROUP" --filter-name-prefix EFT- \
  --query 'metricFilters[].[filterName,metricTransformations[0].metricName]' --output table
aws cloudwatch describe-alarms --alarm-name-prefix AndysMotors-EFT- \
  --query 'MetricAlarms[].[AlarmName,StateValue,Threshold]' --output table
