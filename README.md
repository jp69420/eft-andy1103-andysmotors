# EFT ADY1103 · Andys Motors frente al incidente INC-2026-1114

> **Informe técnico ejecutivo en construcción.** Esta versión contiene la configuración de la
> solución; el informe completo (Introducción, Planteamiento del problema, Objetivos, Desarrollo,
> Conclusiones y Declaración de uso de IA) se agrega al terminar de capturar las evidencias.

## Estructura del repositorio

| Carpeta / archivo | Contenido |
|---|---|
| [`monitoreo/docker-compose.yml`](monitoreo/docker-compose.yml) | Stack Prometheus + node_exporter + Grafana (comentado) |
| [`monitoreo/prometheus/prometheus.yml`](monitoreo/prometheus/prometheus.yml) | Targets: 6 plataformas, HAProxy, node_exporter y el propio stack (comentado) |
| [`monitoreo/prometheus/reglas/andys.rules.yml`](monitoreo/prometheus/reglas/andys.rules.yml) | Recording rules (SLI y pérdidas en CLP) y alertas ligadas a los SLO |
| [`monitoreo/grafana/`](monitoreo/grafana) | Provisioning y los 3 dashboards como código (Infraestructura, Negocio, Costos y Pérdidas) |
| [`promql/consultas.md`](promql/consultas.md) | Consultas PromQL para aislar fallas de infraestructura |
| [`cloudwatch/`](cloudwatch) | Agente de CloudWatch, filtros métricos, alarmas SNS, dashboard unificado y etiquetas |
| [`scripts/tiempos_deteccion.py`](scripts/tiempos_deteccion.py) | Cruza la bitácora del simulador con las alertas y calcula el MTTD |
| [`evidencias/`](evidencias) | Capturas, bitácora CSV y tiempos de detección |
