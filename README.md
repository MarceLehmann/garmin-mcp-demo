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
- ein Azure-Abo, die Azure CLI und PowerShell 7 (läuft auch auf macOS und Linux)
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

### 2. In Azure bereitstellen (ein Skript)
Voraussetzung: PowerShell 7 und die Azure CLI, angemeldet mit `az login`.

```powershell
./bereitstellen.ps1
```

Das Skript legt in einem Lauf an: Ressourcengruppe, Speicherkonto und Function App (Flex Consumption, Python 3.12, Beispieldaten mit `DEMO=1`). Es veröffentlicht den Code, wartet auf den MCP-Server und ruft zur Kontrolle die Werkzeugliste ab. Am Ende zeigt es die Server-URL. Den Systemschlüssel `mcp_extension` findest du im Azure-Portal in der Function App unter App-Schlüssel.

Nützliche Parameter:
- `-Name garmin-mcp-meinname`: Name der Function App, weltweit eindeutig (Standard: zufällige Endung)
- `-Region westeurope`: andere Region mit Flex Consumption (Standard `switzerlandnorth`)
- `-Abo "<Name oder ID>"`: bestimmtes Azure-Abo statt des aktuellen
- `-Echtdaten`: echte Garmin-Daten statt Beispieldaten, siehe Schritt 4
- `-SchluesselAnzeigen`: Systemschlüssel in der Konsole ausgeben
- `-SchluesselKopieren`: Systemschlüssel in die Zwischenablage legen

Alles wieder entfernen:
```powershell
./entfernen.ps1 -Ressourcengruppe rg-<name-der-app>
```
Das Skript zeigt Abo und Inhalt und fragt zur Bestätigung nach dem Namen der Gruppe. Es löscht nur Gruppen, die `bereitstellen.ps1` angelegt hat. Liegt eine fremde Ressource darin, bricht es ab und löscht nichts. Es löscht die gezeigten Ressourcen einzeln und die Gruppe erst, wenn sie leer ist. Hast du beim Anlegen `-Abo` angegeben, gib es hier auch an.

<details>
<summary>Von Hand statt mit dem Skript</summary>

1. Eine Function App anlegen: Plan Flex Consumption, Laufzeit Python 3.12.
2. Unter den Umgebungsvariablen `DEMO` auf `1` setzen.
3. Den Code als ZIP mit Remote-Build veröffentlichen:
   ```powershell
   Compress-Archive -Path function_app.py, garmin_quelle.py, host.json, requirements.txt -DestinationPath garmin-mcp.zip -Force
   az functionapp deployment source config-zip -g <ressourcengruppe> -n <name-der-app> --src garmin-mcp.zip --build-remote true
   ```
4. Unter App-Schlüssel den Systemschlüssel `mcp_extension` kopieren.
</details>

Der Endpunkt ist `https://<name-der-app>.azurewebsites.net/runtime/webhooks/mcp`.

### 3. In Copilot Studio verbinden
1. Im Agenten Tools öffnen, Tool hinzufügen, Neues Tool, Model Context Protocol.
2. Name, Beschreibung und die Server-URL von oben eintragen.
3. Authentifizierung API-Schlüssel, Typ Header, Name `x-functions-key`.
4. Die Verbindung anlegen und dabei den Systemschlüssel `mcp_extension` einfügen.
5. Im Testchat fragen: «Wie habe ich letzte Nacht geschlafen?»

### 4. Echte Daten statt Beispieldaten
```powershell
./bereitstellen.ps1 -Echtdaten
```
Zusätzlich zum Standard legt das Skript einen Key Vault an, gibt der Function App eine systemseitig zugewiesene Identität mit der Rolle «Key Vault Secrets User» und dir die Rolle «Key Vault Secrets Officer» auf diesen Key Vault. **-Echtdaten ist nicht in Azure getestet.** Den persönlichen Garmin-API-Schlüssel fragt es verdeckt ab und speichert ihn nur im Key Vault. Die Function App liest ihn über den Verweis in `GARMIN_API_KEY`. Dafür brauchst du im Abo das Recht, Rollen zuzuweisen (zum Beispiel Besitzer).

Von Hand: Identität zuweisen, Geheimnis im Key Vault ablegen, Rolle «Key Vault Secrets User» vergeben, `GARMIN_API_KEY` auf `@Microsoft.KeyVault(SecretUri=https://<vault>.vault.azure.net/secrets/<name>/)` setzen und `DEMO` entfernen. Optional `ZEITZONE` setzen, Standard ist `Europe/Zurich`.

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
