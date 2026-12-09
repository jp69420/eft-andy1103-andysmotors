# Consultas PromQL para aislar fallas de infraestructura

Todas se ejecutan en Prometheus (`http://<IP>:9090/graph`) o en el panel correspondiente de Grafana.
Las series `servicio:*` y `destino:*` son *recording rules* de
[`monitoreo/prometheus/reglas/andys.rules.yml`](../monitoreo/prometheus/reglas/andys.rules.yml):
se calculan una vez cada 10 s y los dashboards solo las leen (más baratas y rápidas que recalcular).

---

## Q1. ¿Qué plataforma está fuera del SLO de latencia? (p95 por plataforma)

```promql
histogram_quantile(
  0.95,
  sum by (servicio, le) (
    rate(http_request_duration_seconds_bucket{route!~"/metrics|/health"}[1m])
  )
) > 2
```

- `rate(...[1m])`: peticiones por segundo en cada *bucket* del histograma, último minuto.
- `sum by (servicio, le)`: junta las rutas y métodos de cada plataforma **conservando `le`**, que
  `histogram_quantile` necesita.
- `> 2`: filtra y deja solo las plataformas sobre el SLO (p95 ≤ 2 s). Vacío = todo sano.
- **Detecta:** `gateway_lento` (pagos sube a 3-8 s) y `db_lenta` (stock, agenda, crm y pagos).
- Optimización: se descartan `/metrics` y `/health` (tráfico de monitoreo que siempre responde rápido
  y "maquilla" el percentil).

📸 Evidencia: `evidencias/02-prometheus/q1-latencia-p95.png`

---

## Q2. ¿La lentitud es nuestra o del proveedor externo? (dependencia vs. plataforma)

```promql
histogram_quantile(0.95,
  sum by (le) (rate(dependencia_request_duration_seconds_bucket{destino="gateway-externo"}[1m])))
/
histogram_quantile(0.95,
  sum by (le) (rate(http_request_duration_seconds_bucket{servicio="pagos", route="/api/pagos"}[1m])))
```

- Numerador: p95 de lo que **el proveedor** tarda en responderle a Pagos.
- Denominador: p95 de lo que **Pagos** tarda en responderle al cliente.
- Si el cociente está cerca de **1**, casi todo el tiempo de Pagos se pasa esperando al proveedor:
  la falla es externa (`gateway_lento`). Si es bajo, el tiempo se va en otra parte (base de datos).
- **Detecta y aísla:** `gateway_lento` frente a `db_lenta`. Es la medición propia del proveedor
  que el post-mortem echó de menos (factor contribuyente "dependencia sin medición propia").

📸 Evidencia: `evidencias/02-prometheus/q2-proveedor-vs-pagos.png`

---

## Q3. ¿Es una degradación transversal? (cuántas plataformas con base de datos están lentas a la vez)

```promql
count(
  servicio:latencia_p95:seconds_rate1m{servicio=~"stock|agenda|crm|pagos"} > 1
)
```

- Las cuatro plataformas del filtro son las que consultan la base de datos central.
- Cuenta cuántas superan 1 s de p95 (50 % del SLO) **al mismo tiempo**.
- Resultado 1 → problema de una plataforma. Resultado **≥ 3** → causa común: la base de datos.
- **Detecta y aísla:** `db_lenta` (el reporte de Marketing sin índice sobre la base primaria).

📸 Evidencia: `evidencias/02-prometheus/q3-degradacion-transversal.png`

---

## Q4. ¿Qué porcentaje de los pagos falla y con qué código? (errores por tipo)

```promql
sum by (status_code) (
  rate(http_requests_total{servicio="pagos", route="/api/pagos", status_code=~"402|5.."}[2m])
)
/ ignoring (status_code) group_left
sum (rate(http_requests_total{servicio="pagos", route="/api/pagos"}[2m]))
* 100
```

- Divide las respuestas con error de `POST /api/pagos`, **separadas por código**, por el total.
- `ignoring (status_code) group_left`: permite dividir varias series (una por código) por un único total.
- `402` = rechazo del proveedor (`gateway_rechazos`); `502` = el proveedor no respondió a tiempo.
- Normal: ~4 % de 402. Durante `gateway_rechazos` sube a ~45 %.

📸 Evidencia: `evidencias/02-prometheus/q4-errores-pagos.png`

---

## Q5. ¿La instancia EC2 es la culpable? (descartar la infraestructura)

```promql
100 * (1 - avg by (instancia) (rate(node_cpu_seconds_total{mode="idle"}[1m])))
```

```promql
100 * (1 - node_memory_MemAvailable_bytes / node_memory_MemTotal_bytes)
```

- CPU y memoria de la EC2 según node_exporter.
- Durante el incidente real la CPU **nunca pasó de 46 %**. Si estas dos consultas siguen bajas
  mientras Q1 y Q3 se disparan, la causa **no es capacidad**: escalar la instancia no lo habría
  resuelto. Esta es la "ceguera" del post-mortem: mirar solo CPU.

📸 Evidencia: `evidencias/02-prometheus/q5-cpu-memoria.png`

---

## Q6. ¿Estamos viendo todo? (salud del propio monitoreo)

```promql
up == 0
```

Lista los *targets* que Prometheus no puede leer. Vacío = las 6 plataformas, HAProxy,
node_exporter, Prometheus y Grafana responden.

📸 Evidencia: `evidencias/02-prometheus/targets-up.png`
