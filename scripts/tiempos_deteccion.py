#!/usr/bin/env python3
"""
tiempos_deteccion.py - EFT ADY1103, Andys Motors
-------------------------------------------------
Cruza la BITACORA del simulador (hora real en que se encendio cada falla) con:
  1. Las alertas de Prometheus (serie ALERTS{alertstate="firing"}).
  2. El historial de las alarmas de CloudWatch (si el AWS CLI esta disponible).
y calcula cuanto tardo la solucion en detectar cada falla (MTTD), para
compararlo con las 3 h 08 min del post-mortem.

Uso (en la EC2, al terminar la simulacion):
  python3 scripts/tiempos_deteccion.py evidencias/05-simulacion/bitacora_incidente_*.csv

Solo usa la biblioteca estandar de Python. No contiene credenciales: el AWS CLI
usa el rol de la instancia (LabInstanceProfile).
"""
import csv, json, subprocess, sys, urllib.parse, urllib.request
from datetime import datetime, timedelta, timezone

PROM = "http://localhost:9090"

# Que alerta deberia detectar cada escenario de falla del simulador
ESPERADO = {
    "agenda_silenciosa": (["AgendamientosNoSeGuardan"], ["AndysMotors-EFT-Agenda-ExitoBajoSLA"]),
    "db_lenta":          (["LatenciaDegradada", "LatenciaSobreSLO"], []),
    "gateway_lento":     (["ProveedorDePagosLento"], ["AndysMotors-EFT-Pagos-LatenciaSobreSLA"]),
    "crm_huerfano":      (["OportunidadesSinCliente"], []),
    "gateway_rechazos":  (["RechazoDePagosAnormal"], ["AndysMotors-EFT-Pagos-RechazoAnormal"]),
}


def utc(s):
    return datetime.fromisoformat(s.replace("Z", "+00:00")).astimezone(timezone.utc)


def leer_bitacora(ruta):
    eventos = []
    with open(ruta, newline="", encoding="utf-8") as f:
        for fila in csv.DictReader(f):
            if fila.get("tipo") == "escenario" and fila.get("accion") == "ON":
                eventos.append((fila["escenario"], utc(fila["hora_real_utc"]), fila["hora_incidente"]))
    inicio = fin = None
    with open(ruta, newline="", encoding="utf-8") as f:
        horas = [utc(r["hora_real_utc"]) for r in csv.DictReader(f) if r.get("hora_real_utc")]
        inicio, fin = min(horas), max(horas)
    return eventos, inicio, fin


def prometheus_disparos(inicio, fin):
    """Devuelve {alertname: [timestamps en que estuvo firing]}."""
    q = 'max by (alertname) (ALERTS{alertstate="firing"})'
    params = urllib.parse.urlencode({"query": q, "start": inicio.timestamp(),
                                     "end": (fin + timedelta(minutes=5)).timestamp(), "step": "10"})
    with urllib.request.urlopen(f"{PROM}/api/v1/query_range?{params}", timeout=30) as r:
        data = json.load(r)["data"]["result"]
    return {s["metric"]["alertname"]: [datetime.fromtimestamp(float(t), timezone.utc) for t, _ in s["values"]]
            for s in data}


def cloudwatch_disparos(inicio, fin):
    """Devuelve {alarma: [horas en que paso a ALARM]} desde el historial de CloudWatch."""
    try:
        out = subprocess.run(
            ["aws", "cloudwatch", "describe-alarm-history", "--region", "us-east-1",
             "--history-item-type", "StateUpdate",
             "--start-date", inicio.isoformat(), "--end-date", (fin + timedelta(minutes=10)).isoformat(),
             "--max-items", "500", "--output", "json"],
            capture_output=True, text=True, check=True).stdout
    except Exception as e:  # sin AWS CLI o sin permisos: se informa y se sigue
        print(f"(CloudWatch no consultado: {e})", file=sys.stderr)
        return {}
    res = {}
    for item in json.loads(out).get("AlarmHistoryItems", []):
        if item["AlarmName"].startswith("AndysMotors-EFT-") and "to ALARM" in item["HistorySummary"]:
            res.setdefault(item["AlarmName"], []).append(utc(item["Timestamp"]))
    return res


def primera(disparos, nombres, desde):
    """Primer instante >= desde en que alguna de las alertas estaba disparada."""
    mejor = None
    for n in nombres:
        for t in sorted(disparos.get(n, [])):
            if t >= desde - timedelta(seconds=5):
                if mejor is None or t < mejor[1]:
                    mejor = (n, t)
                break
    return mejor


def fmt(delta):
    s = int(delta.total_seconds())
    return f"{s // 60} min {s % 60:02d} s"


def main():
    if len(sys.argv) < 2:
        sys.exit(__doc__)
    eventos, inicio, fin = leer_bitacora(sys.argv[1])
    prom = prometheus_disparos(inicio, fin)
    cw = cloudwatch_disparos(inicio, fin)
    local = lambda t: (t - timedelta(hours=3)).strftime("%H:%M:%S")  # Chile, UTC-3 en verano

    lineas = ["| Falla (hora del incidente) | Encendida (hora real) | Alerta Prometheus | Detectada | MTTD Prometheus "
              "| Alarma CloudWatch + SNS | Detectada | MTTD CloudWatch |",
              "|---|---|---|---|---|---|---|---|"]
    for esc, t0, h_inc in eventos:
        alertas, alarmas = ESPERADO.get(esc, ([], []))
        p = primera(prom, alertas, t0)
        c = primera(cw, alarmas, t0) if alarmas else None
        lineas.append(
            f"| `{esc}` ({h_inc}) | {local(t0)} "
            f"| {p[0] if p else '-'} | {local(p[1]) if p else 'no detectada'} | {fmt(p[1] - t0) if p else '-'} "
            f"| {c[0] if c else ('no aplica' if not alarmas else '-')} | {local(c[1]) if c else '-'} "
            f"| {fmt(c[1] - t0) if c else '-'} |")
    lineas.append("")
    lineas.append("Referencia post-mortem: MTTD = **3 h 08 min** (deteccion por reclamo de la sucursal Maipu, 0 alertas).")
    lineas.append("Nota: la simulacion corre con el reloj acelerado; los MTTD medidos son en tiempo real (reloj de pared).")
    texto = "\n".join(lineas)
    print(texto)
    with open("tiempos_deteccion.md", "w", encoding="utf-8") as f:
        f.write("# Tiempos de deteccion de la solucion (simulacion del INC-2026-1114)\n\n" + texto + "\n")
    print("\nGuardado en tiempos_deteccion.md")


if __name__ == "__main__":
    main()
