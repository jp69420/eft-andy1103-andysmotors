# Tiempos de deteccion de la solucion (simulacion del INC-2026-1114)

| Falla (hora del incidente) | Encendida (hora real) | Alerta Prometheus | Detectada | MTTD Prometheus | Alarma CloudWatch + SNS | Detectada | MTTD CloudWatch |
|---|---|---|---|---|---|---|---|
| `agenda_silenciosa` (10:12) | 19:13:19 | AgendamientosNoSeGuardan | 19:14:48 | 1 min 29 s | AndysMotors-EFT-Agenda-ExitoBajoSLA | 19:15:37 | 2 min 18 s |
| `db_lenta` (11:05) | 19:22:09 | LatenciaDegradada | 19:23:48 | 1 min 39 s | no aplica | - | - |
| `gateway_lento` (11:40) | 19:27:59 | ProveedorDePagosLento | 19:29:28 | 1 min 29 s | AndysMotors-EFT-Pagos-LatenciaSobreSLA | 19:30:54 | 2 min 55 s |
| `crm_huerfano` (12:10) | 19:32:58 | OportunidadesSinCliente | 19:34:28 | 1 min 30 s | no aplica | - | - |
| `gateway_rechazos` (12:30) | 19:36:19 | RechazoDePagosAnormal | 19:38:08 | 1 min 49 s | AndysMotors-EFT-Pagos-RechazoAnormal | 19:38:59 | 2 min 40 s |

Referencia post-mortem: MTTD = **3 h 08 min** (deteccion por reclamo de la sucursal Maipu, 0 alertas).
Nota: la simulacion corre con el reloj acelerado (x6); los MTTD medidos son en tiempo real (reloj de pared), hora de Chile (UTC-3).
