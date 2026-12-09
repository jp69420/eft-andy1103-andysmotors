# CloudWatch: logs centralizados, métricas personalizadas, alarmas y dashboard unificado

## `amazon-cloudwatch-agent.json` (explicación línea por línea)

JSON no admite comentarios, por eso la explicación va aquí.

| Clave | Valor | Por qué |
|---|---|---|
| `agent.region` | `us-east-1` | Misma región que el resto de los recursos del caso (EP3 y EP4) |
| `agent.run_as_user` | `root` | Los archivos de `/var/log/andysmotors/` los crean los contenedores como root |
| `collect_list[].file_path` | `/var/log/andysmotors/<plataforma>.log` | Cada plataforma escribe su log JSON en el host (volumen del `docker-compose` del caso) |
| `log_group_name` | `/andysmotors/plataformas` | **Un solo Log Group** para las seis plataformas: Logs Insights consulta todo junto y un filtro métrico cubre a todas |
| `log_stream_name` | `web`, `stock`, `agenda`, `crm`, `pagos`, `gateway` | **Un Log Stream por plataforma**: se puede aislar una plataforma sin parsear el mensaje |
| `retention_in_days` | `30` | Hallazgo H3 de la EP4: un grupo que nunca expira crece sin límite. 30 días cubren la ventana mensual del SLO y el análisis post-mortem |
| `timezone` | `UTC` | El campo `ts` de cada línea ya viene en UTC (ISO 8601) |
| `force_flush_interval` | `5` | Envía los logs cada 5 s (por defecto son 5 s también; se deja explícito) para que la alarma reaccione rápido |

Aplicar (en la EC2):

```bash
sudo cp cloudwatch/amazon-cloudwatch-agent.json /opt/aws/amazon-cloudwatch-agent/etc/amazon-cloudwatch-agent.json
sudo /opt/aws/amazon-cloudwatch-agent/bin/amazon-cloudwatch-agent-ctl -a fetch-config -m ec2 \
  -c file:/opt/aws/amazon-cloudwatch-agent/etc/amazon-cloudwatch-agent.json -s
sudo /opt/aws/amazon-cloudwatch-agent/bin/amazon-cloudwatch-agent-ctl -a status
```

## `configurar_cloudwatch.sh`

Script idempotente (se puede ejecutar varias veces) que crea, en este orden:

1. **Retención** de 30 días en el Log Group.
2. **Filtros métricos** sobre los logs JSON → namespace `AndysMotors/Incidente` (métricas personalizadas):

| Métrica | Patrón del filtro | Qué detecta |
|---|---|---|
| `AgendamientosSolicitados` | `{ $.servicio = "agenda" && $.mensaje = "peticion atendida" && $.metodo = "POST" && $.status != 400 }` | Denominador del SLI de agenda |
| `AgendamientosDescartados` | `{ $.mensaje = "agendamiento descartado sin persistir" }` | `agenda_silenciosa` (el 201 que no guarda) |
| `OportunidadesSinCliente` | `{ $.mensaje = "oportunidad creada sin cliente asociado" }` | `crm_huerfano` |
| `PagosIntentados` | `{ $.servicio = "pagos" && $.ruta = "/api/pagos" && $.metodo = "POST" && $.mensaje = "peticion atendida" }` | Denominador de pagos |
| `PagosRechazados` | igual + `$.status = 402` | `gateway_rechazos` |
| `LatenciaPagosMs` | igual que `PagosIntentados`, valor `$.duracion_ms` | `gateway_lento` y `db_lenta` |
| `ErroresPlataformas` | `{ $.nivel = "error" }` | Timeouts, errores de red y de base de datos |

   No se usa `"escenario de falla modificado"`: es una señal del laboratorio, no de un incidente real.

3. **Tres alarmas** conectadas al tópico SNS `andysmotors-alertas` (correo de soporte):

| Alarma | Expresión | Umbral | Fundamento |
|---|---|---|---|
| `AndysMotors-EFT-Agenda-ExitoBajoSLA` | `100 × Descartados / Solicitados` (Metric Math) | `> 2 %` en 2 de 3 minutos | SLA de éxito de negocio ≥ 98 % (post-mortem 2.3) |
| `AndysMotors-EFT-Pagos-RechazoAnormal` | `100 × Rechazados / Intentados` | `> 10 %` en 2 de 3 minutos | Lo normal es 4 % (post-mortem 4.2); 10 % deja margen al ruido |
| `AndysMotors-EFT-Pagos-LatenciaSobreSLA` | `LatenciaPagosMs` (promedio, 1 min) | `> 3000 ms` en 2 de 3 minutos | SLA de latencia ≤ 3 s |

   Datos faltantes = `notBreaching`: de madrugada no hay tráfico y no debe sonar.

4. **Dashboard unificado** `AndysMotors-EFT-Incidente` (métricas de los filtros + Logs Insights + estado de alarmas + CPU de la EC2).
5. **Etiquetas** de la taxonomía FinOps de la EP4 en el Log Group, las alarmas y el dashboard.
