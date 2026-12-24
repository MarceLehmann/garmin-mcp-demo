"""Tests ohne Azure und ohne Garmin-Konto: python -m unittest -v (im Projektordner).

Beispieldaten-Modus und der echte Weg mit einem nachgebauten Garmin-Client.
"""
import datetime as dt
import json
import os
import unittest
from unittest import mock

from zoneinfo import ZoneInfo

import garmin_quelle

TAG = dt.date(2026, 12, 22)


class Beispieldaten(unittest.TestCase):
    def setUp(self):
        self._env = mock.patch.dict(os.environ, {"DEMO": "1"})
        self._env.start()

    def tearDown(self):
        self._env.stop()

    def test_letzte_nacht_phasen_ergeben_dauer(self):
        n = garmin_quelle.letzte_nacht(TAG)
        self.assertTrue(n["beispieldaten"])
        self.assertEqual(n["tiefschlaf_min"] + n["rem_min"] + n["leichtschlaf_min"], n["schlaf_min"])
        self.assertGreater(n["leichtschlaf_min"], 0)

    def test_aktivitaet_heute_felder(self):
        a = garmin_quelle.aktivitaet_heute(TAG)
        for feld in ("datum", "schritte", "aktive_kcal", "intensitaetsminuten", "ruhepuls", "stress_mittel"):
            self.assertIn(feld, a)
        self.assertNotIn("schlaf_min", a)
        self.assertEqual(a["datum"], "2026-12-22")

    def test_trend_sieben_tage_und_mittel(self):
        t = garmin_quelle.trend_7_tage(TAG)
        self.assertEqual(len(t["tage"]), 7)
        self.assertEqual(t["von"], "2026-12-16")
        schritte = [x["schritte"] for x in t["tage"]]
        self.assertAlmostEqual(t["mittel"]["schritte"], round(sum(schritte) / 7, 1))

    def test_deterministisch(self):
        self.assertEqual(garmin_quelle.letzte_nacht(TAG), garmin_quelle.letzte_nacht(TAG))

    def test_heute_in_zeitzone(self):
        # 23:30 UTC am 21.12. ist in Zürich schon der 22.12.
        utc = dt.datetime(2026, 12, 21, 23, 30, tzinfo=dt.timezone.utc)
        with mock.patch.object(garmin_quelle, "ZEITZONE", ZoneInfo("Europe/Zurich")), \
                mock.patch("garmin_quelle.dt.datetime") as d:
            d.now.side_effect = lambda tz=None: utc.astimezone(tz)
            self.assertEqual(garmin_quelle.heute(), TAG)


class FalscherClient:
    """Nachbau des Garmin-Clients mit festen Antworten im Format der Personal API."""

    def __init__(self, schlaf=None, hrv=None, summaries=None):
        self.schlaf, self.hrv, self.summaries = schlaf, hrv, summaries

    def __enter__(self):
        return self

    def __exit__(self, *a):
        return False

    def get_daily_sleep(self, tag):
        return self.schlaf

    def get_daily_hrv(self, tag):
        return self.hrv

    def get_daily_summaries(self, von, bis):
        return self.summaries


SUMMARY = {
    "calendarDate": "2026-12-22",
    "movement": {"steps": {"value": 8000}},
    "calories": {"burnedActive": 500},
    "intensityMinutes": {"moderate": 20, "vigorous": 10},
    "heartRate": {"restingValue": 60},
    "stress": {"avgLevel": 30},
}


class EchterWeg(unittest.TestCase):
    def setUp(self):
        self._env = mock.patch.dict(os.environ, {"DEMO": "0"})
        self._env.start()

    def tearDown(self):
        self._env.stop()

    def _mit(self, client):
        return mock.patch("garmin_quelle._client", return_value=client)

    def test_nacht_umrechnung(self):
        schlaf = {"sleepTimeSeconds": 7 * 3600, "deepSleepSeconds": 3600, "remSleepSeconds": 5400,
                  "lightSleepSeconds": 16200, "sleepScores": {"overall": {"value": 80}}}
        with self._mit(FalscherClient(schlaf=schlaf, hrv={"hrvSummary": {"lastNightAvg": 40}})):
            n = garmin_quelle.letzte_nacht(TAG)
        self.assertEqual((n["schlaf_min"], n["tiefschlaf_min"], n["rem_min"], n["leichtschlaf_min"]), (420, 60, 90, 270))
        self.assertEqual((n["schlafscore"], n["hrv_nacht"], n["daten_vorhanden"]), (80, 40, True))

    def test_nacht_ohne_daten(self):
        with self._mit(FalscherClient(schlaf=None, hrv=None)):
            n = garmin_quelle.letzte_nacht(TAG)
        self.assertFalse(n["daten_vorhanden"])
        self.assertIsNone(n["schlaf_min"])

    def test_aktivitaet_felder_und_intensitaet(self):
        with self._mit(FalscherClient(summaries={"data": [SUMMARY]})):
            a = garmin_quelle.aktivitaet_heute(TAG)
        self.assertEqual((a["schritte"], a["aktive_kcal"], a["ruhepuls"], a["stress_mittel"]), (8000, 500, 60, 30))
        self.assertEqual(a["intensitaetsminuten"], 40)  # intensiv zählt doppelt

    def test_aktivitaet_ohne_daten(self):
        with self._mit(FalscherClient(summaries={})):
            a = garmin_quelle.aktivitaet_heute(TAG)
        self.assertFalse(a["daten_vorhanden"])

    def test_trend_mit_luecken(self):
        luecke = {**SUMMARY, "calendarDate": "2026-12-21", "heartRate": {}}
        with self._mit(FalscherClient(summaries={"data": [luecke, SUMMARY]})):
            t = garmin_quelle.trend_7_tage(TAG)
        self.assertEqual(t["tage_mit_daten"], 2)
        self.assertEqual(t["mittel"]["ruhepuls"], 60.0)


class Werkzeuge(unittest.TestCase):
    """Die MCP-Funktionen selbst: JSON-Text zurück, Fehler werden weitergeworfen."""

    def test_rueckgabe_ist_json(self):
        import function_app

        with mock.patch.dict(os.environ, {"DEMO": "1"}):
            for f in (function_app.letzte_nacht, function_app.aktivitaet_heute, function_app.trend_7_tage):
                self.assertIsInstance(json.loads(f("{}")), dict)

    def test_fehler_wird_weitergeworfen(self):
        import function_app

        with mock.patch.dict(os.environ, {"DEMO": "0"}), \
                mock.patch("garmin_quelle._client", side_effect=RuntimeError("kein Netz")), \
                self.assertLogs(level="ERROR"):
            with self.assertRaises(RuntimeError):
                function_app.letzte_nacht("{}")


if __name__ == "__main__":
    unittest.main()
