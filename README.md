# Garmin-Daten als MCP-Server mit Azure Functions

Beispielcode zum Video «Garmin-Daten im Copilot-Studio-Agenten: Azure Function als MCP-Server» (PowerPlatformAcademy).

## Was der Code tut
Eine Azure Function App in Python stellt drei Lesewerkzeuge als MCP-Server (Model Context Protocol) bereit:

- `letzte_nacht`: Schlaf der letzten Nacht (Dauer, Tiefschlaf, REM, Leichtschlaf, Schlafscore, HRV)
- `aktivitaet_heute`: Schritte, aktive Kalorien, Intensitätsminuten, Ruhepuls und mittlerer Stress von heute
- `trend_7_tage`: die letzten sieben Tage je Tag und als Mittelwert

Ein Agent in Copilot Studio findet die Werkzeuge über den MCP-Endpunkt der Function App und ruft sie auf. Eine eigene Webapp braucht es nicht.

Mit der Einstellung `DEMO=1` liefert die Function App erfundene Beispieldaten. Ohne diese Einstellung liest sie über die offizielle Garmin Connect Personal API.

## Voraussetzungen
- Python 3.12
- ein Azure-Abo und die Azure CLI
- ein Copilot-Studio-Agent
- für echte Daten: ein persönlicher API-Schlüssel der Garmin Connect Personal API
- nur für den lokalen Start des MCP-Servers: Azure Functions Core Tools ab Version 4.0.7030 und Azurite

## Einrichtung

### 1. Lokal testen (PowerShell)
```powershell
python -m venv .venv
.\.venv\Scripts\Activate.ps1
pip install -r requirements.txt
python -m unittest -v
```
Die Tests brauchen weder Azure noch Garmin.

Optional den MCP-Server lokal starten. Azurite läuft im Vordergrund, deshalb in einem eigenen Fenster:
```powershell
# Fenster 1
azurite --location .azurite
```
```powershell
# Fenster 2
Copy-Item local.settings.example.json local.settings.json
func start
```
Der Endpunkt ist dann `http://localhost:7071/runtime/webhooks/mcp`.

### 2. In Azure bereitstellen
1. Eine Function App anlegen: Plan Flex Consumption, Laufzeit Python 3.12.
2. Unter den Umgebungsvariablen `DEMO` auf `1` setzen.
3. Den Code als ZIP mit Remote-Build veröffentlichen:
   ```powershell
   Compress-Archive -Path function_app.py, garmin_quelle.py, host.json, requirements.txt -DestinationPath garmin-mcp.zip -Force
   az functionapp deployment source config-zip -g <ressourcengruppe> -n <name-der-app> --src garmin-mcp.zip --build-remote true
   ```
4. Unter App-Schlüssel den Systemschlüssel `mcp_extension` kopieren.

Der Endpunkt ist `https://<name-der-app>.azurewebsites.net/runtime/webhooks/mcp`.

### 3. In Copilot Studio verbinden
1. Im Agenten Tools öffnen, Tool hinzufügen, Neues Tool, Model Context Protocol.
2. Name, Beschreibung und die Server-URL von oben eintragen.
3. Authentifizierung API-Schlüssel, Typ Header, Name `x-functions-key`.
4. Die Verbindung anlegen und dabei den Systemschlüssel `mcp_extension` einfügen.
5. Im Testchat fragen: «Wie habe ich letzte Nacht geschlafen?»

### 4. Echte Daten statt Beispieldaten
1. Der Function App eine systemseitig zugewiesene verwaltete Identität geben.
2. Den Garmin-Schlüssel als Geheimnis in einem Key Vault ablegen und der Identität die Rolle «Key Vault Secrets User» geben.
3. Die Einstellung `GARMIN_API_KEY` als Verweis setzen: `@Microsoft.KeyVault(SecretUri=https://<vault>.vault.azure.net/secrets/<name>/)`.
4. `DEMO` entfernen. Optional `ZEITZONE` setzen, Standard ist `Europe/Zurich`.

## Was bewusst fehlt
- **Mehrere Personen:** Das Beispiel ist für eine Person gebaut, ein Garmin-Konto, ein Schlüssel. Wer den Systemschlüssel kennt, liest die Daten. Für mehrere Personen braucht jede Person einen eigenen Garmin-Schlüssel, eine Zuordnung von Entra-Konto zu Schlüssel und eine Prüfung bei jedem Aufruf.
- **Schreibwerkzeuge:** Der Agent liest nur, er ändert nichts in Garmin Connect.
- **Überwachung:** Kein Application Insights, keine Warnungen. Für den Dauerbetrieb ergänzen.
- **Dauerhafter Token-Cache:** Das Garmin-Token liegt im temporären Ordner der Instanz. Nach einem Kaltstart holt die Function App ein neues.
- **Medizinische Bewertung:** Der Agent ersetzt keine ärztliche Beurteilung.

Gesundheitsdaten sind besonders schützenswert. Betreibe die Function App in deinem eigenen Tenant und teile Schlüssel und Werte in keinem öffentlichen Kanal.

## Hinweis
Unabhängiges Beispielprojekt. Nicht mit Garmin oder Microsoft verbunden und von ihnen weder geprüft noch unterstützt.

## Lizenz
MIT, siehe [LICENSE](LICENSE).

## Quellen
- [MCP-Erweiterung für Azure Functions](https://learn.microsoft.com/azure/azure-functions/functions-bindings-mcp)
- [MCP-Server in Copilot Studio hinzufügen](https://learn.microsoft.com/microsoft-copilot-studio/mcp-add-existing-server-to-agent)
- [Key-Vault-Verweise](https://learn.microsoft.com/azure/app-service/app-service-key-vault-references)
