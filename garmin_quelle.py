"""Garmin-Daten für die drei MCP-Werkzeuge.

DEMO=1 liefert erfundene Beispieldaten (für Video und Tests).
Ohne DEMO liest das Modul über die offizielle Garmin Connect Personal API,
der persönliche API-Schlüssel kommt aus der App-Einstellung GARMIN_API_KEY.

Das Beispiel ist für eine Person gebaut: ein Garmin-Konto, ein Schlüssel.
"""
from __future__ import annotations

import datetime as dt
import os
import tempfile
import threading
from pathlib import Path
from zoneinfo import ZoneInfo

# Azure Functions läuft in UTC. «Heute» und «letzte Nacht» gelten in deiner Zeitzone.
ZEITZONE = ZoneInfo(os.environ.get("ZEITZONE", "Europe/Zurich"))

# Token-Cache: flüchtig und je Instanz. Nach einem Kaltstart holt der Client ein neues Token.
_TOKEN_CACHE = Path(tempfile.gettempdir()) / "garmin-bearer-token.json"
_TOKEN_SPERRE = threading.Lock()


def _demo() -> bool:
    return os.environ.get("DEMO", "0") == "1"


def heute() -> dt.date:
    return dt.datetime.now(ZEITZONE).date()


def _min(sekunden) -> int | None:
    return round(sekunden / 60) if isinstance(sekunden, (int, float)) else None


# ---------- Beispieldaten (erfunden) ----------
def _demo_tag(tag: dt.date) -> dict:
    # deterministisch je Datum, damit Tests und Aufnahme stabil bleiben
    n = tag.toordinal() % 7
    return {
        "datum": tag.isoformat(),
        "schritte": 6200 + n * 850,
        "aktive_kcal": 420 + n * 35,
        "intensitaetsminuten": 15 + n * 5,
        "ruhepuls": 58 + (n % 3),
        "stress_mittel": 24 + n,
        "schlaf_min": 400 + n * 9,
        "hrv_nacht": 44 + n,
    }


def _demo_nacht(tag: dt.date) -> dict:
    d = _demo_tag(tag)
    gesamt = d["schlaf_min"]
    tief, rem = 70 + (tag.toordinal() % 4) * 5, 90
    return {
        "datum": d["datum"],
        "beispieldaten": True,
        "einschlafen": "23:10",
        "aufwachen": (dt.datetime(2000, 1, 1, 23, 10) + dt.timedelta(minutes=gesamt)).strftime("%H:%M"),
        "schlaf_min": gesamt,
        "tiefschlaf_min": tief,
        "rem_min": rem,
        "leichtschlaf_min": gesamt - tief - rem,
        "schlafscore": 72 + tag.toordinal() % 15,
        "hrv_nacht": d["hrv_nacht"],
    }


# ---------- Echte Daten ----------
def _client():
    from garmin_personal_api import GarminPersonalApiClient, PersonalApiAuthenticator

    with _TOKEN_SPERRE:
        with PersonalApiAuthenticator(bearer_token_cache_file=_TOKEN_CACHE) as auth:
            token = auth.obtain_token(os.environ["GARMIN_API_KEY"].strip())
    return GarminPersonalApiClient(token.access_token, timeout=20)


def _echte_nacht(tag: dt.date) -> dict:
    with _client() as c:
        sl = c.get_daily_sleep(tag.isoformat()) or {}
        hrv = (c.get_daily_hrv(tag.isoformat()) or {}).get("hrvSummary") or {}
    return {
        "datum": tag.isoformat(),
        "beispieldaten": False,
        "daten_vorhanden": bool(sl.get("sleepTimeSeconds")),
        "schlaf_min": _min(sl.get("sleepTimeSeconds")),
        "tiefschlaf_min": _min(sl.get("deepSleepSeconds")),
        "rem_min": _min(sl.get("remSleepSeconds")),
        "leichtschlaf_min": _min(sl.get("lightSleepSeconds")),
        "schlafscore": ((sl.get("sleepScores") or {}).get("overall") or {}).get("value"),
        "hrv_nacht": hrv.get("lastNightAvg"),
    }


def _tag_aus_summary(s: dict) -> dict:
    im = s.get("intensityMinutes") or {}
    return {
        "datum": s.get("calendarDate"),
        "schritte": ((s.get("movement") or {}).get("steps") or {}).get("value"),
        "aktive_kcal": (s.get("calories") or {}).get("burnedActive"),
        "intensitaetsminuten": (im.get("moderate") or 0) + 2 * (im.get("vigorous") or 0),
        "ruhepuls": (s.get("heartRate") or {}).get("restingValue"),
        "stress_mittel": (s.get("stress") or {}).get("avgLevel"),
    }


def _echte_tage(von: dt.date, bis: dt.date) -> list[dict]:
    with _client() as c:
        res = c.get_daily_summaries(von.isoformat(), bis.isoformat()) or {}
    daten = res.get("data", []) if isinstance(res, dict) else []
    return [_tag_aus_summary(s) for s in daten]


# ---------- Öffentliche Funktionen der drei Werkzeuge ----------
def letzte_nacht(tag: dt.date | None = None) -> dict:
    tag = tag or heute()
    return _demo_nacht(tag) if _demo() else _echte_nacht(tag)


def aktivitaet_heute(tag: dt.date | None = None) -> dict:
    tag = tag or heute()
    if _demo():
        d = _demo_tag(tag)
        d.pop("schlaf_min")
        d.pop("hrv_nacht")
        return {**d, "beispieldaten": True}
    tage = _echte_tage(tag, tag)
    if not tage:
        return {"datum": tag.isoformat(), "beispieldaten": False, "daten_vorhanden": False}
    return {**tage[0], "beispieldaten": False, "daten_vorhanden": True}


def trend_7_tage(tag: dt.date | None = None) -> dict:
    tag = tag or heute()
    von = tag - dt.timedelta(days=6)
    if _demo():
        tage = [_demo_tag(von + dt.timedelta(days=i)) for i in range(7)]
    else:
        tage = _echte_tage(von, tag)

    def mittel(feld):
        werte = [t[feld] for t in tage if isinstance(t.get(feld), (int, float))]
        return round(sum(werte) / len(werte), 1) if werte else None

    return {
        "von": von.isoformat(),
        "bis": tag.isoformat(),
        "beispieldaten": _demo(),
        "tage_mit_daten": len(tage),
        "tage": tage,
        "mittel": {f: mittel(f) for f in ("schritte", "aktive_kcal", "ruhepuls", "stress_mittel")},
    }
