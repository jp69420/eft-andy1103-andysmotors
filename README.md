# Andys Motors · Plan de mejora de observabilidad frente al incidente INC-2026-1114

**Evaluación Final Transversal · ADY1103 Monitoreo y Observabilidad**
**Estudiante:** Juan Pablo Rojas · **Rol:** Ingeniero de Observabilidad e Infraestructura
**Entorno:** AWS Academy Learner Lab (us-east-1) · **Fecha de la simulación:** 9 de diciembre de 2026

---

## Declaración de uso de Inteligencia Artificial

En este trabajo **sí se utilizaron herramientas de Inteligencia Artificial**.

| Ítem | Detalle |
|---|---|
| **Herramienta** | Claude (Anthropic), modelo Claude Opus 5.5, a través de claude.ai |
| **Propósito** | 1) Diseñar y escribir los archivos de configuración comentados (`docker-compose.yml`, `prometheus.yml`, reglas de Prometheus, provisioning y los 3 dashboards de Grafana). 2) Escribir el script de CloudWatch (filtros métricos, alarmas SNS, dashboard unificado y etiquetas) y el script `tiempos_deteccion.py`. 3) Guiar paso a paso el despliegue en el Learner Lab y diagnosticar errores (reglas del security group en IPv6, etiquetas mal escritas, error del AWS CLI). 4) Seleccionar las evidencias y redactar este informe. |
| **Validación propia** | Toda la configuración se ejecutó y verificó en el Learner Lab: `promtool check config`, 10 *targets* en UP, una prueba corta y una simulación completa del incidente, correos SNS recibidos y auditoría de etiquetas. Las cifras de este informe provienen de esas ejecuciones y del post-mortem. |

**Prompts principales utilizados** (resumidos, en orden):

1. *"Necesito que me ayudes con esta actividad […] lo vamos a hacer en AWS Learner Lab […] hagamos lo necesario para dejar listas todas las evidencias para luego pasar al informe y después la presentación"* (adjuntando las instrucciones de la EFT, la EP4 y las indicaciones del docente).
2. *"Primero dime cuánto más o menos nos vamos a demorar en hacer las evidencias dependiendo de lo que tengo."*
3. *"No vamos a grabar, solo vamos a tomar capturas de momentos clave […] Prometheus y Grafana no [existen]."*
4. *"Toda la infra que tenía ya no existe, así que vamos a tener que crearla desde 0, vamos paso a paso y le vamos sacando captura a las evidencias."*
5. Consultas de soporte durante el despliegue, por ejemplo: *"la página no carga y este es el SG"*, *"para Grafana dame el comando"*, *"pásame para poder sacar las capturas finales"*.
6. *"Te voy a pasar el informe con todas las evidencias que saqué, solo saca las que no son necesarias para el README."*
7. *"Está todo subido, míralo por ti mismo"* (solicitud de redactar este README).

---

## Índice

1. [Introducción](#1-introducción)
2. [Planteamiento del problema](#2-planteamiento-del-problema)
3. [Objetivos de la observabilidad](#3-objetivos-de-la-observabilidad)
4. [Desarrollo de la solución](#4-desarrollo-de-la-solución)
   - [4.1 Arquitectura](#41-arquitectura)
   - [4.2 Métricas de infraestructura: Prometheus, exporters y PromQL](#42-métricas-de-infraestructura-prometheus-exporters-y-promql)
   - [4.3 Instrumentación y logs: CloudWatch](#43-instrumentación-y-logs-cloudwatch)
   - [4.4 Alarmas y notificaciones](#44-alarmas-y-notificaciones)
   - [4.5 Los tres dashboards](#45-los-tres-dashboards)
   - [4.6 Evidencias dinámicas: el incidente simulado](#46-evidencias-dinámicas-el-incidente-simulado)
   - [4.7 Estrategia FinOps](#47-estrategia-finops)
5. [Conclusiones](#5-conclusiones)
6. [Estructura del repositorio](#6-estructura-del-repositorio)

---

## 1. Introducción

**Andys Motors** comercializa vehículos nuevos y usados en cinco sucursales: Santiago Centro, Providencia, Maipú, Concepción y Viña del Mar. Su sitio web no vende directamente. Permite consultar el catálogo, solicitar contacto y **agendar visitas a sucursal**. La venta la cierra un ejecutivo en el **CRM**, y la reserva o el pie se cobran en la plataforma de **Pagos**, que autoriza cada transacción con un **proveedor externo**. Todas las plataformas comparten una **base de datos central**.

```
Cliente --> HAProxy --> Sitio web --> Stock
                                  --> Agenda  --\
                                  --> CRM     ---+--> Base de datos central
Caja    --> HAProxy --> Pagos ------------------/
                          \--> Proveedor externo de pagos
```

Para este rubro, **el dato crítico no es si un servidor está encendido, sino si la venta avanza**: un agendamiento que no se guarda, una oportunidad que el vendedor no ve o una reserva que no se puede pagar son ventas perdidas, aunque la infraestructura esté "en verde". Este informe da continuidad a las evaluaciones parciales (niveles de servicio, stack Open Source, CloudWatch y auditoría FinOps) y las convierte en un plan de mejora implementado y probado contra el incidente real.

## 2. Planteamiento del problema

### 2.1 El incidente INC-2026-1114

El sábado 14 de noviembre de 2026, durante la **Feria de Usados Certificados** (la campaña más importante del semestre), cuatro fallas se encadenaron durante casi cinco horas **sin que se disparara ninguna alerta**:

| Hora | Falla | Qué veía la infraestructura | Qué pasaba en el negocio |
|---|---|---|---|
| 10:12 | `agenda_silenciosa`: Agenda 2.3.0 responde `201` pero no guarda | `201` en ~30 ms, sin errores | **486** clientes con una confirmación de visita que no existía |
| 11:05 | `db_lenta`: reporte de Marketing sin índice en la BD primaria | CPU de RDS al 71 %, sin alarma | +300 a 900 ms por consulta en todas las plataformas |
| 11:40 | `gateway_lento`: el proveedor pasa de ~250 ms a 3-8 s | CPU de EC2 al 46 % | Pagos lentos; ticket P3 sin escalar |
| 12:10 | `crm_huerfano`: se desactiva la vinculación cliente-oportunidad | Ninguna señal | **163** oportunidades sin cliente |
| 12:30 | `gateway_rechazos`: el antifraude rechaza ~45 % (normal 4 %) | Respuestas `402` que nadie miraba | **229 de 412** pagos fallidos |

El incidente **lo detectó la sucursal Maipú a las 13:20**, cuando llegaron clientes con reservas inexistentes: **MTTD de 3 h 08 min**, MTTR de 4 h 38 min y **0 alertas automáticas**.

### 2.2 Impacto económico

| Concepto | CLP |
|---|---|
| Agendamientos perdidos definitivamente (272 × 279.720) | 76.083.840 |
| Oportunidades nunca recontactadas (65 × 186.480) | 12.121.200 |
| Reservas perdidas por pagos fallidos (47 × 1.132.200) | 53.213.400 |
| Costos operativos (sala de crisis, call center, compensaciones) | 13.425.000 |
| **Impacto directo total** | **154.843.440** (≈ USD 162.993) |

Sin contar el daño reputacional: 38 reseñas de una estrella en 48 horas.

### 2.3 Acuerdos e indicadores de nivel de servicio afectados

| SLI | Definición | SLO | SLA | Observado (10:00-15:00) | Resultado |
|---|---|---|---|---|---|
| Disponibilidad técnica | Respuestas no-5xx / respuestas totales | ≥ 99,5 % | ≥ 99,0 % | 98,6 % (Pagos: 85,9 %) | **Incumplido** |
| Latencia p95 - Sitio web | Percentil 95 del tiempo de respuesta | ≤ 2 s | ≤ 3 s | 1,9 s | Al límite |
| Latencia p95 - Pagos | Percentil 95 del tiempo de respuesta | ≤ 2 s | ≤ 3 s | 7,4 s | **Incumplido** |
| Éxito de negocio - Agenda | Agendamientos confirmados / solicitados | ≥ 99 % | ≥ 98 % | **0 %** entre 10:12 y 14:50 | **Incumplido** |

El **presupuesto de error mensual de los tres SLO se consumió en un solo día**.

### 2.4 Causa raíz: ceguera de observabilidad

Las señales existían: `agendamientos_confirmados_total` quedó plano mientras `agendamientos_solicitados_total` seguía subiendo, los logs registraban cada `"agendamiento descartado sin persistir"` y el proveedor tenía su propia métrica de latencia. **Nada de eso se recolectaba, graficaba ni alertaba.** La observabilidad estaba diseñada desde la infraestructura (CPU, `/health`, balanceador) y no desde los resultados del negocio.

## 3. Objetivos de la observabilidad

| # | Objetivo | Indicador de éxito | Acción del post-mortem |
|---|---|---|---|
| O1 | **Detectar cada una de las 4 fallas en minutos**, no en horas | MTTD < 5 min por falla (frente a 3 h 08 min) | AC-1, AC-2, AC-5 |
| O2 | Medir el **negocio**, no solo la infraestructura | Agendamientos, oportunidades y pagos visibles en tiempo real | AC-2 |
| O3 | **Aislar la causa**: propia, de la base de datos o del proveedor | Consultas PromQL que separan cada origen | AC-1 |
| O4 | **Avisar automáticamente a soporte** | Alarma de CloudWatch con correo SNS por falla de negocio | AC-5 |
| O5 | Centralizar los **logs** de las 6 plataformas | Un Log Group consultable con Logs Insights y un dashboard unificado | AC-4 |
| O6 | Traducir la falla a **pesos perdidos por minuto** | Dashboard de Costos y Pérdidas | AC-3 |
| O7 | Saber **cuánto cuesta observar** y quién lo paga | Etiquetado FinOps al 100 % y proyección costo-beneficio | AC-6, AC-7 |

## 4. Desarrollo de la solución

### 4.1 Arquitectura

```
                       EC2 andys-motors · t3.medium · LabInstanceProfile
              +------------------------------------------------------------------+
Internet :80->|  HAProxy :80 :8404                                               |
              |    web :8081  stock :8082  agenda :8083                          |
              |    crm :8084  pagos :8085  gateway :8086   postgres              |
              |        | /metrics                    | /var/log/andysmotors/*.log|
              |        v                             v                           |
              |  Prometheus :9090 <-- node_exporter :9100      CloudWatch Agent -+--> CloudWatch Logs /andysmotors/plataformas
              |        |   (reglas SLI + 10 alertas)                             |       7 filtros métricos -> AndysMotors/Incidente
              |        v                                                         |       3 alarmas -> SNS andysmotors-alertas -> correo
              |  Grafana :3000  (Infraestructura · Negocio · Costos y Pérdidas)  |       Dashboard unificado AndysMotors-EFT-Incidente
              +------------------------------------------------------------------+
```

**Justificación de la arquitectura:**

| Decisión | Por qué |
|---|---|
| **Una sola EC2 t3.medium** (4 GB) | Los 8 contenedores del caso más los 3 del monitoreo suman 11. Con t3.small la instancia se queda sin memoria. En la simulación el uso de memoria se mantuvo entre 28 y 33 % ([Q5](#consultas-promql)). |
| **Prometheus + Grafana (Open Source)** para métricas | Las plataformas ya exponían métricas RED y de negocio en `/metrics` que nadie recolectaba. Prometheus las lee **sin costo por serie**, con resolución de 10 s y PromQL para aislar fallas. |
| **CloudWatch** para logs y alarmas | Los logs JSON estaban dispersos en archivos locales. CloudWatch los centraliza, los procesa con filtros métricos y **notifica por SNS** sin mantener un servidor de correo. Además, la alarma no depende de la misma EC2 que monitorea. |
| **Las dos herramientas** | Prometheus da **velocidad y detalle** (detectó en ~1,5 min); CloudWatch da **notificación gestionada y trazabilidad de logs** (avisó en < 3 min). Si la instancia cae, CloudWatch sigue avisando. |
| `network_mode: host` en el stack | Prometheus alcanza `localhost:8081-8086` igual que un agente instalado en la máquina, sin depender de la red interna de Docker. Es la configuración más simple y equivalente al despliegue en varios servidores con IP privadas. |

Evidencias del entorno:

| Instancia t3.medium | Security group (puertos 3000 y 9090 solo para la IP del administrador) |
|---|---|
| ![config](evidencias/evidencias/01-infra-base/01-config-instancia.png) | ![sg](evidencias/evidencias/01-infra-base/03-security-group.png) |
| ![running](evidencias/evidencias/01-infra-base/02-instancia-running.png) | ![tags](evidencias/evidencias/01-infra-base/04-tags-ec2.png) |

| Docker y Compose | 8 contenedores healthy y 3,7 GB de RAM | Sitio de Andys Motors |
|---|---|---|
| ![docker](evidencias/evidencias/01-infra-base/05-docker-instalado.png) | ![healthy](evidencias/evidencias/01-infra-base/06-contenedores-healthy.png) | ![web](evidencias/evidencias/01-infra-base/07-sitio-web.png) |

### 4.2 Métricas de infraestructura: Prometheus, exporters y PromQL

**Archivos (comentados línea por línea):**

- [`monitoreo/docker-compose.yml`](monitoreo/docker-compose.yml): Prometheus v2.55.1, node_exporter v1.8.2 y Grafana 11.3.0, con versiones fijas. **Rotación de datos:** `--storage.tsdb.retention.time=7d` y `--storage.tsdb.retention.size=2GB`, lo que ocurra primero.
- [`monitoreo/prometheus/prometheus.yml`](monitoreo/prometheus/prometheus.yml): `scrape_interval: 10s` (la simulación va acelerada x6) y **10 targets** en 5 *jobs*: las 6 plataformas, HAProxy, node_exporter, Prometheus y Grafana. Cada uno lleva las etiquetas `capa`, `entorno` e `instancia`.
- [`monitoreo/prometheus/reglas/andys.rules.yml`](monitoreo/prometheus/reglas/andys.rules.yml): **9 recording rules** (SLI de disponibilidad, latencia p95, éxito de negocio y pérdida en CLP por minuto) y **10 reglas de alerta** ligadas a los SLO.
- [`monitoreo/grafana/provisioning/`](monitoreo/grafana/provisioning): la fuente de datos y los dashboards se cargan solos al arrancar (*dashboards como código*).

| `promtool check config`: SUCCESS y 19 reglas | `docker compose up` y 10 targets en UP |
|---|---|
| ![promtool](evidencias/evidencias/02-prometheus/01-promtool-check.png) | ![compose](evidencias/evidencias/02-prometheus/02-compose-y-targets.png) |

| Targets en la interfaz de Prometheus | |
|---|---|
| ![t1](evidencias/evidencias/02-prometheus/03-targets-ui-1.png) | ![t2](evidencias/evidencias/02-prometheus/04-targets-ui-2.png) |

| Reglas de alerta | Recording rules (SLI y pérdidas) |
|---|---|
| ![alertas](evidencias/evidencias/02-prometheus/05-reglas-alertas.png) | ![sli](evidencias/evidencias/02-prometheus/06-reglas-sli.png) |

<a id="consultas-promql"></a>
#### Consultas PromQL para aislar fallas de infraestructura

El detalle y la explicación de cada consulta están en [`promql/consultas.md`](promql/consultas.md). Todas las capturas cubren la prueba corta (18:22-18:54) y la simulación completa (19:01-20:03).

**Q1. ¿Qué plataforma está fuera del SLO de latencia?** `histogram_quantile` sobre los buckets sumados por `servicio` y `le`, sin las rutas `/metrics` ni `/health`, filtrado con `> 2`. Solo **pagos y gateway** superan el SLO de forma sostenida (~9,7 s), justo durante `gateway_lento`. Web apenas roza los 2 s en dos instantes y el resto nunca lo supera.

![Q1](evidencias/evidencias/02-prometheus/Q1.png)

**Q2. ¿La lentitud es nuestra o del proveedor?** Es el cociente entre el p95 del proveedor y el p95 de Pagos. Normalmente vale **~1**: casi todo el tiempo de Pagos es espera al proveedor. **Cae a ~0,2** durante `db_lenta`, porque el tiempo se va en la base de datos y no en el proveedor. Así se distinguen dos causas distintas con una sola consulta.

![Q2](evidencias/evidencias/02-prometheus/q2-proveedor-vs-pagos.png)

**Q3. ¿Es una degradación transversal?** Cuenta cuántas plataformas que usan la base de datos superan 1 s de p95 al mismo tiempo. **Hallazgo:** durante `db_lenta` la consulta marcó **1** y no ≥3, porque stock y crm subieron a **~0,96 s**, justo bajo el umbral. El método funciona, pero el umbral debe calibrarse con la línea base real (~0,1 s): con `> 0.5` se habrían contado 3 o 4 plataformas. Es un ajuste para la siguiente iteración (sección 5).

![Q3](evidencias/evidencias/02-prometheus/Q3.png)

**Q4. ¿Qué porcentaje de los pagos falla y con qué código?** Errores de `POST /api/pagos` divididos por código (`ignoring(status_code) group_left`). Los **402** (rechazo del proveedor) pasan del ~4 % normal a **~50 %** durante `gateway_rechazos`, en la prueba corta y en la simulación completa. Los **502** (timeouts) aparecen con `gateway_lento`.

![Q4](evidencias/evidencias/02-prometheus/Q4.png)

**Q5. ¿La instancia EC2 es la culpable?** CPU y memoria según node_exporter. La **CPU se mantuvo entre 5 y 15 %** durante casi todo el incidente, con un único pico de ~60 % a las 19:37 que no alcanzó el umbral de 80 % y la **memoria entre 30 y 33 %**. **La causa no fue la capacidad: escalar la instancia no habría resuelto nada**, igual que en el post-mortem (CPU máxima del 46 %).

| CPU | Memoria |
|---|---|
| ![cpu](evidencias/evidencias/02-prometheus/q5-cpu.png) | ![mem](evidencias/evidencias/02-prometheus/q5-memoria.png) |

> **Nota de calidad de datos:** el indicador *gauge* "CPU de la EC2" del dashboard de Infraestructura mostró valores cercanos a 76 %, inconsistentes con Q5 y con `CPUUtilization` de CloudWatch (10-20 %). Para el análisis se usan Q5 y CloudWatch como fuente válida, y el *gauge* queda como punto a revisar.

### 4.3 Instrumentación y logs: CloudWatch

**Captura de logs.** El CloudWatch Agent ([`cloudwatch/amazon-cloudwatch-agent.json`](cloudwatch/amazon-cloudwatch-agent.json), explicado en [`cloudwatch/README.md`](cloudwatch/README.md)) envía los 6 archivos JSON de `/var/log/andysmotors/` a **un solo Log Group** `/andysmotors/plataformas`, con **un Log Stream por plataforma** y **retención de 30 días**, para cubrir la ventana mensual del SLO y corregir el hallazgo H3 de la EP4 sobre logs que nunca expiran.

| Agente en ejecución | 6 Log Streams | Retención de 1 mes y 7 filtros |
|---|---|---|
| ![agente](evidencias/evidencias/04-cloudwatch/01-agente-running.png) | ![streams](evidencias/evidencias/04-cloudwatch/02-log-streams.png) | ![retencion](evidencias/evidencias/04-cloudwatch/07-log-group-retencion.png) |

**Métricas personalizadas de negocio.** El script idempotente [`cloudwatch/configurar_cloudwatch.sh`](cloudwatch/configurar_cloudwatch.sh) crea **7 filtros métricos** sobre los campos JSON de los logs, en el namespace **`AndysMotors/Incidente`**:

| Métrica | Patrón | Falla que revela |
|---|---|---|
| `AgendamientosSolicitados` | `{ $.servicio = "agenda" && $.mensaje = "peticion atendida" && $.metodo = "POST" && $.ruta = "/api/agendamientos" && $.status != 400 }` | Denominador del SLI de agenda |
| `AgendamientosDescartados` | `{ $.mensaje = "agendamiento descartado sin persistir" }` | `agenda_silenciosa` |
| `OportunidadesSinCliente` | `{ $.mensaje = "oportunidad creada sin cliente asociado" }` | `crm_huerfano` |
| `PagosIntentados` | `POST /api/pagos` atendido | Denominador de pagos |
| `PagosRechazados` | igual + `$.status = 402` | `gateway_rechazos` |
| `LatenciaPagosMs` | igual, valor `$.duracion_ms` | `gateway_lento` y `db_lenta` |
| `ErroresPlataformas` | `{ $.nivel = "error" }` | Timeouts, errores de red y de BD |

No se usa el evento `"escenario de falla modificado"`, que es una señal de administración del laboratorio y no existiría en un incidente real.

| Ejecución del script | Filtros métricos en la consola | |
|---|---|---|
| ![script](evidencias/evidencias/04-cloudwatch/03-script-configuracion.png) | ![f1](evidencias/evidencias/04-cloudwatch/04-filtros-metricos-1.png) | ![f2](evidencias/evidencias/04-cloudwatch/05-filtros-metricos-2.png) |

**Dashboard unificado `AndysMotors-EFT-Incidente`.** Centraliza el estado de las 3 alarmas; las métricas de los filtros (agendamientos solicitados vs. descartados, % perdidos con línea de SLA, oportunidades sin cliente, % de pagos rechazados, latencia de pagos con líneas de SLO y SLA, errores vs. CPU de la EC2); y **4 consultas de Logs Insights** (advertencias y errores por plataforma, p95 por plataforma, agendamientos perdidos por sucursal y línea de tiempo de eventos de negocio).

![cw-peak](evidencias/evidencias/04-cloudwatch/10-dashboard-peak.png)

*A las 19:44, con las 3 alarmas en ALARM: 2.321 agendamientos descartados, 2.023 oportunidades sin cliente, latencia de pagos sobre el SLA y rechazos sobre el 10 %.*

![cw-logs](evidencias/evidencias/04-cloudwatch/11-dashboard-logs-insights.png)

*Logs Insights entrega lo que el post-mortem tuvo que reconstruir a mano: agendamientos perdidos **por sucursal** y la línea de tiempo de cada evento de negocio.*

### 4.4 Alarmas y notificaciones

**Umbrales fundamentados en el SLA y en la tolerancia del rubro:**

| Alarma (CloudWatch → SNS) | Expresión | Umbral | Fundamento |
|---|---|---|---|
| `AndysMotors-EFT-Agenda-ExitoBajoSLA` | Metric Math `IF(m2 > 0, 100 * m1 / m2, 0)` (descartados / solicitados) | **> 2 %**, 2 de 3 minutos | SLA de éxito de negocio ≥ 98 %. En operación normal el valor es 0: cualquier descarte indica que la persistencia está rota |
| `AndysMotors-EFT-Pagos-RechazoAnormal` | 100 × rechazados / intentados | **> 10 %**, 2 de 3 minutos | La tasa normal es 4 % (post-mortem 4.2). 10 % deja margen al ruido sin esperar el 45 % del incidente |
| `AndysMotors-EFT-Pagos-LatenciaSobreSLA` | Promedio de `LatenciaPagosMs` | **> 3.000 ms**, 2 de 3 minutos | SLA de latencia ≤ 3 s |

- **2 de 3 datapoints** filtra un minuto aislado, pero mantiene la detección bajo 3 minutos: menos del 7 % del presupuesto de error mensual (43,8 min con un SLO de 99,9 %).
- **Datos faltantes = `notBreaching`**: de madrugada no hay tráfico y la alarma no debe sonar.
- Las alarmas notifican **ALARM y OK** al tópico `andysmotors-alertas`, con suscripción por correo confirmada. Soporte sabe cuándo empieza y cuándo termina cada falla.

**Alertas complementarias en Prometheus** (detección más rápida, con resolución de 10 s):

| Alerta | Condición | `for` | Cubre |
|---|---|---|---|
| `AgendamientosNoSeGuardan` | éxito de agenda < 98 % (SLA) | 1 m | `agenda_silenciosa` |
| `OportunidadesSinCliente` | vinculación < 95 % | 1 m | `crm_huerfano` |
| `RechazoDePagosAnormal` | pagos no aprobados > 10 % | 1 m | `gateway_rechazos` |
| `ProveedorDePagosLento` | p95 del proveedor > 2 s (SLO) | 1 m | `gateway_lento` |
| `LatenciaSobreSLO` | p95 de cualquier plataforma > 2 s | 1 m | Latencia |
| `LatenciaDegradada` | p95 de stock, agenda, crm o pagos > 1 s (50 % del SLO) | 1 m | `db_lenta`, como aviso temprano |
| `DisponibilidadBajoSLO` | no-5xx < 99,5 % | 2 m | Disponibilidad |
| `TargetCaido`, `CPUAlta`, `MemoriaAlta` | `up == 0`, CPU > 80 %, memoria > 85 % | 30 s / 2 m | Salud de la plataforma y del monitoreo |

**Configuración y notificación:**

| Tópico y suscripción | Correo de confirmación | Suscripción confirmada |
|---|---|---|
| ![topico](evidencias/evidencias/06-alarma-sns/01-topico-y-suscripcion.png) | ![conf](evidencias/evidencias/06-alarma-sns/02-correo-confirmacion.png) | ![ok](evidencias/evidencias/06-alarma-sns/04-suscripcion-confirmed.png) |

| Las 3 alarmas creadas | Detalle de la alarma de Agenda (Metric Math, 2 de 3, SNS) |
|---|---|
| ![alarmas](evidencias/evidencias/06-alarma-sns/05-alarmas-creadas.png) | ![detalle](evidencias/evidencias/06-alarma-sns/06-config-alarma-agenda.png) |

| Correo ALARM de Agenda (19:15) | Detalle de un correo ALARM (Pagos-RechazoAnormal) | Correo OK al recuperarse |
|---|---|---|
| ![alarm-agenda](evidencias/evidencias/06-alarma-sns/07-correo-alarm-agenda.png) | ![alarm-detalle](evidencias/evidencias/06-alarma-sns/09-detalle-correo-alarm.png) | ![ok-detalle](evidencias/evidencias/06-alarma-sns/10-detalle-correo-ok.png) |

![bandeja](evidencias/evidencias/06-alarma-sns/08-bandeja-correos.png)

*La bandeja de soporte muestra la secuencia completa de ALARM y OK de la prueba corta y de la simulación.*

### 4.5 Los tres dashboards

Los tres están versionados como JSON en [`monitoreo/grafana/dashboards/`](monitoreo/grafana/dashboards). Cada uno cumple los requisitos mínimos: **3 o más paneles con distintos tipos de visualización**, títulos claros con unidades, ejes etiquetados y **semáforos con umbrales según los SLO y SLA**.

| Dashboard | Audiencia y lenguaje | Paneles y visualizaciones | Semaforización |
|---|---|---|---|
| **01 · Infraestructura (SRE)** | Equipo técnico, jerga técnica (p95, RED, req/s) | 12: *stat* de disponibilidad por plataforma, series de latencia p95 y del proveedor, tasa de peticiones, barras de errores por código, *gauges* de CPU, memoria y disco, *stat* de targets UP/DOWN, red y CPU por proceso | Disponibilidad: rojo < 99 % (SLA), amarillo < 99,5 % (SLO). Latencia: líneas en 2 s (SLO) y 3 s (SLA) |
| **02 · Negocio (Gerencia Comercial)** | Gerencia, lenguaje ejecutivo ("visitas que SÍ quedaron registradas") | 9: 3 *stats* de semáforo, series de pedidas vs. registradas y de oportunidades creadas vs. con cliente, % de pagos fallidos, *donut* de resultado de pagos, monto cobrado, barras de visitas perdidas por sucursal | Agenda: rojo < 98 % (SLA), verde ≥ 99 % (SLO). Pagos: amarillo en el 4 % normal, rojo > 10 % |
| **03 · Costos y Pérdidas (Gerencia y Finanzas)** | Gerencia general y finanzas, en CLP y USD | 10: pérdida acumulada en CLP y USD, pérdida por minuto, serie apilada por causa, barras por causa, costo mensual y por minuto de la observabilidad, minutos que pagan un año, pérdida evitable y tabla de parámetros | Pérdida por minuto: amarillo > 50.000, rojo > 200.000 CLP/min |

**Valorización de pérdidas** (parámetros del post-mortem, sección 4.2, como *recording rules* de Prometheus):

```promql
# Agenda: agendamientos no guardados x CLP 279.720 (margen 1.332.000 x conversion 21 %)
clamp_min(sum(rate(agendamientos_solicitados_total[2m])) - sum(rate(agendamientos_confirmados_total[2m])), 0) * 60 * 279720
# CRM: oportunidades sin cliente x CLP 186.480 (conversion 14 %)
clamp_min(sum(rate(oportunidades_creadas_total[2m])) - sum(rate(oportunidades_vinculadas_total[2m])), 0) * 60 * 186480
# Pagos: solo los fallidos POR SOBRE el 4 % normal x 22 % de abandono x CLP 1.132.200 (conversion 85 %)
clamp_min(sum(rate(pagos_total{resultado!="aprobado"}[2m])) - 0.04 * sum(rate(pagos_total[2m])), 0) * 60 * 0.22 * 1132200
```

> El simulador comprime la jornada (x6) y genera unas 7 veces más agendamientos por minuto que el caso real. Por eso los **montos de la simulación demuestran el método y la detección**, mientras que la **comparación costo-beneficio usa las cifras del post-mortem** (sección 4.7).

### 4.6 Evidencias dinámicas: el incidente simulado

El incidente se reprodujo con `scripts/simular_incidente.py` del docente (velocidad x6, ~62 min), a partir de las **19:01:18 (hora de Chile)**. La bitácora está en [`evidencias/evidencias/05-simulacion/Bitacora`](evidencias/evidencias/05-simulacion/Bitacora). Sus columnas `hora_real_local` están en UTC porque la instancia usa ese huso, y en este informe se convierten a hora de Chile (UTC-3).

![inicio](evidencias/evidencias/05-simulacion/00-inicio-simulacion.png)

#### Tiempos de detección (MTTD) por falla

Los calculó [`scripts/tiempos_deteccion.py`](scripts/tiempos_deteccion.py), que cruza la bitácora con la serie `ALERTS` de Prometheus y con el historial de alarmas de CloudWatch ([resultado](evidencias/evidencias/05-simulacion/tiempos_deteccion.md)):

| Falla | Encendida | Prometheus | **MTTD** | CloudWatch + correo SNS | **MTTD** |
|---|---|---|---|---|---|
| `agenda_silenciosa` | 19:13:19 | 19:14:48 `AgendamientosNoSeGuardan` | **1 min 29 s** | 19:15:37 `Agenda-ExitoBajoSLA` | **2 min 18 s** |
| `db_lenta` | 19:22:09 | 19:23:48 `LatenciaDegradada` | **1 min 39 s** | — | — |
| `gateway_lento` | 19:27:59 | 19:29:28 `ProveedorDePagosLento` | **1 min 29 s** | 19:30:54 `Pagos-LatenciaSobreSLA` | **2 min 55 s** |
| `crm_huerfano` | 19:32:58 | 19:34:28 `OportunidadesSinCliente` | **1 min 30 s** | — | — |
| `gateway_rechazos` | 19:36:19 | 19:38:08 `RechazoDePagosAnormal` | **1 min 49 s** | 19:38:59 `Pagos-RechazoAnormal` | **2 min 40 s** |
| **Post-mortem (sin la solución)** | 10:12 | — | **3 h 08 min** | 0 alertas | — |

**Las 5 fallas se detectaron en menos de 2 minutos y las 3 de negocio con alarma se notificaron por correo en menos de 3 minutos.** La prueba corta (velocidad x12) dio resultados equivalentes: entre 1 min 20 s y 1 min 45 s en Prometheus y entre 1 min 52 s y 2 min 44 s en CloudWatch.

![tiempos](evidencias/evidencias/05-simulacion/01-tiempos-y-bitacora.png)

#### La secuencia del incidente en los dashboards

**1. Operación normal (19:08-19:09).** Todo en verde.

| Infraestructura | Negocio |
|---|---|
| ![infra-normal](evidencias/evidencias/03-grafana/01-infra-normal.png) | ![negocio-normal](evidencias/evidencias/03-grafana/02-negocio-normal.png) |

**2. `agenda_silenciosa` (19:16): la falla que nadie vio.** El dashboard de Negocio cae a rojo mientras **Infraestructura sigue 100 % en verde** (Agenda responde `201` en ~5 ms). Es la "ceguera" del post-mortem, resuelta.

| Negocio: la agenda cae | Infraestructura: todo verde |
|---|---|
| ![agenda-cae](evidencias/evidencias/03-grafana/03-negocio-agenda-cae.png) | ![infra-verde](evidencias/evidencias/03-grafana/04-infra-sigue-verde.png) |

| Prometheus: `AgendamientosNoSeGuardan` en firing | CloudWatch: alarma de Agenda en ALARM |
|---|---|
| ![firing](evidencias/evidencias/02-prometheus/08-alerta-agenda-firing.png) | ![cw-agenda](evidencias/evidencias/04-cloudwatch/09-dashboard-alarma-agenda.png) |

**3. `db_lenta` (19:27) y `gateway_lento` (19:32).** La latencia p95 de stock, agenda, crm y web sube de ~0,1 a ~0,96 s (efecto de la BD), mientras el proveedor externo salta a **~9,6 s**. El panel del proveedor aísla cada causa.

| `db_lenta`: latencia transversal | `gateway_lento`: proveedor a 9,6 s |
|---|---|
| ![db](evidencias/evidencias/03-grafana/05-infra-latencia-db.png) | ![gw](evidencias/evidencias/03-grafana/06-infra-proveedor-lento.png) |

![alertas-db](evidencias/evidencias/02-prometheus/09-alertas-db-y-proveedor.png)

**4. `crm_huerfano` y `gateway_rechazos` (19:37-19:44): el peor momento.** Agenda 0 %, CRM 0 % y pagos aprobados en 51 %. La disponibilidad del gateway cae bajo el SLA (98,1 %).

| Negocio: CRM sin clientes | Negocio: todo en rojo |
|---|---|
| ![crm](evidencias/evidencias/03-grafana/08-negocio-crm-huerfano.png) | ![rojo](evidencias/evidencias/03-grafana/10-negocio-todo-rojo.png) |

| Infraestructura: disponibilidad del gateway bajo el SLA | Prometheus: 7 alertas en firing |
|---|---|
| ![disp](evidencias/evidencias/03-grafana/07-infra-disponibilidad-gateway.png) | ![peak](evidencias/evidencias/02-prometheus/10-alertas-peak.png) |

**5. Costos y Pérdidas en el peor momento (19:39).** La gerencia ve **cuánto se pierde por minuto y por qué causa**, la pregunta que nadie pudo responder el 14 de noviembre. En la misma pantalla aparece el costo de evitarlo.

![costos](evidencias/evidencias/03-grafana/09-costos-peak.png)

**6. Recuperación (19:59-20:04).** Las alertas se apagan solas, llegan los correos OK y los semáforos vuelven a verde.

| Infraestructura recuperada | Negocio recuperado |
|---|---|
| ![infra-ok](evidencias/evidencias/03-grafana/11-infra-recuperado.png) | ![negocio-ok](evidencias/evidencias/03-grafana/12-negocio-recuperado.png) |

| Prometheus: alertas apagándose | CloudWatch: alarmas volviendo a OK |
|---|---|
| ![rec](evidencias/evidencias/02-prometheus/11-alertas-recuperacion.png) | ![cw-rec](evidencias/evidencias/04-cloudwatch/12-dashboard-recuperacion.png) |

### 4.7 Estrategia FinOps

#### Taxonomía de etiquetas

Se mantiene la taxonomía de la EP4: **5 claves obligatorias en PascalCase, con valores de listas cerradas**.

| Clave | Pregunta que responde | Valor aplicado |
|---|---|---|
| `Entorno` | ¿En qué etapa del ciclo de vida está? | `lab` |
| `Responsable` | ¿Qué equipo responde por el recurso y su gasto? | `sre@andysmotors.cl` |
| `CentroDeCostos` | ¿Qué área paga? | `CC-100-TI` |
| `Proyecto` | ¿A qué iniciativa pertenece? | `observabilidad` |
| `Plataforma` | ¿Qué sistema de negocio soporta? | `transversal`, salvo las alarmas: `agenda` y `pagos` |

Se etiquetaron **todos los recursos desplegados, incluidos los secundarios**: la instancia, el volumen EBS y el security group (al crearlos y por CLI); el Log Group, las 3 alarmas y el dashboard (desde el script); y el tópico SNS (al crearlo). Los contenedores del stack también llevan `Proyecto` y `Plataforma` como *labels* de Docker.

| Etiquetas del volumen EBS y del security group | Auditoría: 9 de 9 recursos cumplen (100 %) |
|---|---|
| ![tags-vol](evidencias/evidencias/07-finops/01-tags-volumen-sg.png) | ![auditoria](evidencias/evidencias/07-finops/02-auditoria-etiquetas.png) |

La auditoría usa la Resource Groups Tagging API (`get-resources --tag-filters Key=Proyecto,Values=observabilidad`) y verifica las 5 claves en cada recurso. En una cuenta real, estas claves se activarían como **Cost Allocation Tags** desde la cuenta pagadora para agrupar el gasto en Cost Explorer por `CentroDeCostos` y `Plataforma` (*showback*). Como se documentó en la EP4, el Learner Lab no lo permite.

#### Proyección del costo de la observabilidad (producción, us-east-1)

| Componente | Base del cálculo | USD/mes |
|---|---|---|
| CloudWatch (escenario B optimizado de la EP4) | 100 series, batching cada 60 s, logs INFO con 30 días de retención, 3 dashboards, 20 alarmas estándar (AWS Pricing Calculator) | 252,30 |
| EC2 de monitoreo `t3.medium` 24×7 | 0,0416 USD/h × 730 h | 30,37 |
| EBS gp3 de 20 GB | 0,08 USD/GB-mes × 20 | 1,60 |
| **Total observabilidad propuesta** | | **284,27 USD/mes ≈ CLP 270.056/mes** |
| **Total anual** | | **≈ USD 3.411 ≈ CLP 3.240.672** |

Decisiones de optimización (de la auditoría FinOps de la EP4): **Prometheus para las métricas de alta frecuencia** (sin costo por serie ni por llamada a la API, a diferencia de `PutMetricData`); **filtros métricos sobre logs ya ingeridos** en lugar de un script de inyección; dimensiones de baja cardinalidad; y **retención de 30 días** en lugar de *Never expire*.

#### Relación costo-beneficio

| Indicador | Cálculo | Valor |
|---|---|---|
| Pérdida por minuto del incidente real | CLP 154.843.440 / 278 min (10:12-14:50) | **CLP 556.991/min** |
| Costo de la observabilidad por minuto | CLP 270.056 / 43.800 min | **CLP 6,17/min** |
| **Minutos de incidente que pagan un año de observabilidad** | CLP 3.240.672 / 556.991 | **5,8 minutos** |
| Detección: post-mortem vs. solución | 188 min vs. ≤ 3 min | **185 min antes** |
| **Pérdida evitable estimada en un solo incidente** | 185 min × CLP 556.991 | **≈ CLP 103.043.296** |
| Retorno sobre el costo anual | 103.043.296 / 3.240.672 | **≈ 32 veces** |

Incluso con un supuesto conservador, si la detección temprana evitara solo **la mitad** de esa pérdida (≈ CLP 51,5 millones), la inversión anual se recuperaría **16 veces en un solo incidente**. La observabilidad cuesta lo mismo que **6 minutos** del incidente que ya ocurrió.

## 5. Conclusiones

1. **La observabilidad orientada al negocio elimina la ceguera técnica.** En la simulación, `agenda_silenciosa` se detectó en **1 min 29 s** mientras el dashboard de Infraestructura seguía 100 % en verde. Ninguna métrica de CPU, `/health` o balanceador la habría revelado. La diferencia la hizo medir **agendamientos confirmados frente a solicitados**, la acción AC-2 del post-mortem.

2. **El MTTD pasa de 3 h 08 min a menos de 3 minutos.** Las 5 fallas encadenadas se detectaron en **menos de 2 minutos** (Prometheus) y las 3 de negocio con alarma llegaron a soporte por **correo SNS en menos de 3 minutos**. Con esta solución, el 14 de noviembre la alarma de Agenda habría sonado cerca de las **10:15**, antes del correo masivo de las 10:30 que multiplicó el tráfico, y no a las 13:20 en el mesón de Maipú.

3. **Métricas, logs y costos se complementan.** Prometheus aporta velocidad y aislamiento de causa: Q2 separa la base de datos del proveedor y Q5 descarta la capacidad. CloudWatch aporta logs centralizados, trazabilidad por sucursal y notificación gestionada que no depende de la EC2 monitoreada. El dashboard de Costos traduce todo a **pesos por minuto**, lo que habría evitado tratar la falla de pagos como un P3 durante una hora.

4. **La inversión se justifica sola.** Observar la plataforma cuesta unos **CLP 270 mil al mes**. El incidente costó **CLP 557 mil por minuto**. Con **6 minutos de incidente evitados al año** la solución se paga, y la detección temprana de un incidente como el INC-2026-1114 evitaría del orden de **CLP 100 millones**. El etiquetado al 100 % asegura que cada peso de ese costo tenga dueño.

5. **Mejoras para la siguiente iteración**, a partir de lo observado:
   - Calibrar el umbral de degradación transversal (Q3 y `LatenciaDegradada`) a **0,5 s**, de acuerdo con la línea base real (~0,1 s). Con 1 s la falla de la base de datos quedó justo bajo el límite (~0,96 s).
   - Revisar el *gauge* de CPU de Grafana, inconsistente con node_exporter y CloudWatch.
   - Agregar alarmas de CloudWatch para `OportunidadesSinCliente` y para la latencia transversal; hoy solo las cubre Prometheus.
   - Implementar las acciones de proceso del post-mortem que no son parte de este encargo: no desplegar en días de campaña (AC-8), mover los reportes a una réplica de lectura (AC-9) y probar la persistencia en los despliegues (AC-10).

## 6. Estructura del repositorio

| Ruta | Contenido |
|---|---|
| [`monitoreo/docker-compose.yml`](monitoreo/docker-compose.yml) | Stack Prometheus + node_exporter + Grafana (comentado) |
| [`monitoreo/prometheus/prometheus.yml`](monitoreo/prometheus/prometheus.yml) | Targets y etiquetas (comentado) |
| [`monitoreo/prometheus/reglas/andys.rules.yml`](monitoreo/prometheus/reglas/andys.rules.yml) | Recording rules (SLI y pérdidas en CLP) y 10 alertas ligadas a los SLO |
| [`monitoreo/grafana/`](monitoreo/grafana) | Provisioning y los 3 dashboards como código |
| [`promql/consultas.md`](promql/consultas.md) | Consultas PromQL explicadas |
| [`cloudwatch/`](cloudwatch) | Agente, script de filtros, alarmas, dashboard y etiquetas, con su documentación |
| [`scripts/tiempos_deteccion.py`](scripts/tiempos_deteccion.py) | Cálculo de MTTD a partir de la bitácora |
| [`evidencias/evidencias/`](evidencias/evidencias) | 62 capturas organizadas por tema, bitácora y tiempos de detección |

**Reproducir:** levantar el entorno del caso ([Manual 1 del docente](https://github.com/asanchezo-duoc/ADY1103-Activities/blob/main/Casos/AndysMotors/manuales/01-un-servidor.md)) en una `t3.medium`; ejecutar `cd monitoreo && cp env.ejemplo .env && docker compose up -d`; instalar el agente con `cloudwatch/amazon-cloudwatch-agent.json`; crear el tópico SNS `andysmotors-alertas` y ejecutar `bash cloudwatch/configurar_cloudwatch.sh`.
