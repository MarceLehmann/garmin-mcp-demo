"""Azure Function App als MCP-Server: drei Lesewerkzeuge für Garmin-Daten.

Endpunkt nach dem Veröffentlichen: https://<app>.azurewebsites.net/runtime/webhooks/mcp
Schutz: Systemschlüssel «mcp_extension» im Header x-functions-key.
"""
import json
import logging

import azure.functions as func

import garmin_quelle

app = func.FunctionApp()

KEINE_EINGABEN = "[]"


def _antwort(werkzeug, daten_holen) -> str:
    try:
        return json.dumps(daten_holen(), ensure_ascii=False)
    except Exception as e:
        # Nur den Fehlertyp protokollieren, nie Gesundheitsdaten oder Antworttexte.
        # Eine neutrale Ausnahme ohne Originalmeldung lässt den Werkzeugaufruf als Fehler enden.
        logging.error("%s fehlgeschlagen: %s", werkzeug, type(e).__name__)
        raise RuntimeError(f"{werkzeug} fehlgeschlagen") from None


@app.mcp_tool_trigger(
    arg_name="context",
    tool_name="letzte_nacht",
    description="Schlaf der letzten Nacht von der Garmin-Uhr: Dauer, Tiefschlaf, REM, Leichtschlaf, Schlafscore und HRV.",
    tool_properties=KEINE_EINGABEN,
)
def letzte_nacht(context) -> str:
    return _antwort("letzte_nacht", garmin_quelle.letzte_nacht)


@app.mcp_tool_trigger(
    arg_name="context",
    tool_name="aktivitaet_heute",
    description="Aktivität von heute: Schritte, aktive Kalorien, Intensitätsminuten, Ruhepuls und mittlerer Stress.",
    tool_properties=KEINE_EINGABEN,
)
def aktivitaet_heute(context) -> str:
    return _antwort("aktivitaet_heute", garmin_quelle.aktivitaet_heute)


@app.mcp_tool_trigger(
    arg_name="context",
    tool_name="trend_7_tage",
    description="Die letzten sieben Tage je Tag und als Mittelwert: Schritte, aktive Kalorien, Ruhepuls und Stress.",
    tool_properties=KEINE_EINGABEN,
)
def trend_7_tage(context) -> str:
    return _antwort("trend_7_tage", garmin_quelle.trend_7_tage)
