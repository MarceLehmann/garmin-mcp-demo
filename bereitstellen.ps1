#Requires -Version 7.0
<#
.SYNOPSIS
    Legt alles in Azure an und veröffentlicht den MCP-Server: Ressourcengruppe, Speicherkonto,
    Function App (Flex Consumption, Python 3.12) und den Code. Optional mit Key Vault für echte Garmin-Daten.

.DESCRIPTION
    Standard: Beispieldaten (DEMO=1). Mit -Echtdaten legt das Skript zusätzlich einen Key Vault an,
    gibt der Function App eine verwaltete Identität mit Leserecht auf das Geheimnis und fragt den
    persönlichen Garmin-API-Schlüssel verdeckt ab.

    Am Ende stehen die MCP-Adresse für Copilot Studio und der Systemschlüssel «mcp_extension» bereit.
    Der Schlüssel steht im Portal unter App-Schlüssel. Nur auf Wunsch zeigt ihn das Skript an (-SchluesselAnzeigen)
    oder legt ihn in die Zwischenablage (-SchluesselKopieren).

    Voraussetzung: Azure CLI, angemeldet mit «az login». Aufruf im Projektordner.

.EXAMPLE
    ./bereitstellen.ps1
.EXAMPLE
    ./bereitstellen.ps1 -Name garmin-mcp-marcel -Region westeurope
.EXAMPLE
    ./bereitstellen.ps1 -Echtdaten
#>
[CmdletBinding()]
param(
    # Name der Function App, weltweit eindeutig (Teil der Adresse <name>.azurewebsites.net)
    [ValidatePattern('^[a-z0-9][a-z0-9-]{1,58}[a-z0-9]$')]
    [string]$Name = "garmin-mcp-$(-join ((48..57) + (97..102) | Get-Random -Count 6 | ForEach-Object { [char]$_ }))",
    [string]$Ressourcengruppe = "",
    # Region mit Flex Consumption: az functionapp list-flexconsumption-locations -o table
    [string]$Region = "switzerlandnorth",
    # Optional: Name oder ID des Azure-Abos. Leer = aktuelles Abo der Azure CLI
    [string]$Abo = "",
    [string]$Zeitzone = "Europe/Zurich",
    [switch]$Echtdaten,
    # Systemschlüssel in der Konsole ausgeben
    [switch]$SchluesselAnzeigen,
    # Systemschlüssel in die Zwischenablage legen
    [switch]$SchluesselKopieren
)

$ErrorActionPreference = "Stop"
. (Join-Path $PSScriptRoot "gruppe.ps1")
if (-not $Ressourcengruppe) { $Ressourcengruppe = "rg-$Name" }
$aboArgs = if ($Abo) { @("--subscription", $Abo) } else { @() }

function Invoke-Az {
    $ausgabe = & az @args @aboArgs --only-show-errors
    if ($LASTEXITCODE -ne 0) { throw "az $($args[0..1] -join ' ') ist fehlgeschlagen (Code $LASTEXITCODE)." }
    return $ausgabe
}

function Write-Schritt([string]$text) { Write-Host "`n> $text" -ForegroundColor Cyan }

# ---------- Voraussetzungen ----------
if (-not (Get-Command az -ErrorAction SilentlyContinue)) { throw "Azure CLI fehlt: https://aka.ms/installazurecli" }
$dateien = "function_app.py", "garmin_quelle.py", "host.json", "requirements.txt"
foreach ($d in $dateien) {
    if (-not (Test-Path (Join-Path $PSScriptRoot $d))) { throw "$d fehlt. Das Skript im Projektordner starten." }
}
$konto = Invoke-Az account show --query "{abo:name, benutzer:user.name}" -o json | ConvertFrom-Json
if (-not $konto) { throw "Nicht angemeldet: zuerst «az login»." }
Write-Host "Abo: $($konto.abo)"
Write-Host "Function App: $Name | Ressourcengruppe: $Ressourcengruppe | Region: $Region | Modus: $(if ($Echtdaten) { 'Echtdaten (Key Vault)' } else { 'Beispieldaten' })"

# Speicherkonto: 3 bis 24 Kleinbuchstaben und Ziffern
$speicher = ("st" + ($Name -replace '[^a-z0-9]', ''))
if ($speicher.Length -gt 24) { $speicher = $speicher.Substring(0, 24) }

# ---------- Ressourcen ----------
Write-Schritt "Ressourcengruppe"
$tags = "zweck=garmin-mcp", "app=$Name"
if ((Invoke-Az group exists -n $Ressourcengruppe -o tsv) -eq "false") {
    Invoke-Az group create -n $Ressourcengruppe -l $Region --tags @tags -o none
}
else {
    # Eine bestehende Gruppe nur nach einem abgebrochenen Lauf weiterverwenden, nie eine fremde:
    # entfernen.ps1 löscht später alles darin, was als eigen gilt
    $gruppe = (Invoke-Az group show -n $Ressourcengruppe -o json) -join "`n" | ConvertFrom-Json
    if ($gruppe.tags.zweck -ne "garmin-mcp" -or $gruppe.tags.app -ne $Name) {
        throw "Die Ressourcengruppe $Ressourcengruppe gibt es schon und sie gehört nicht zu $Name. Bitte einen anderen Namen wählen."
    }
    $fremd = @(Get-Gruppeninhalt -Gruppe $Ressourcengruppe -App $Name -AboArgs $aboArgs | Where-Object { -not $_.Eigen })
    if ($fremd) { throw "In $Ressourcengruppe liegen fremde Ressourcen: $($fremd.Name -join ', '). Bitte einen anderen Namen wählen." }
    Write-Host "  Gruppe aus einem früheren Lauf wird weiterverwendet."
}

Write-Schritt "Speicherkonto $speicher"
Invoke-Az storage account create -n $speicher -g $Ressourcengruppe -l $Region --sku Standard_LRS `
    --allow-blob-public-access false --min-tls-version TLS1_2 --tags @tags -o none

Write-Schritt "Function App (Flex Consumption, Python 3.12)"
Invoke-Az functionapp create -g $Ressourcengruppe -n $Name --storage-account $speicher `
    --flexconsumption-location $Region --runtime python --runtime-version 3.12 `
    --disable-app-insights true --https-only true --tags @tags -o none

$einstellungen = @("ZEITZONE=$Zeitzone")

if ($Echtdaten) {
    Write-Schritt "Verwaltete Identität und Key Vault"
    $appPrincipal = Invoke-Az functionapp identity assign -g $Ressourcengruppe -n $Name --query principalId -o tsv
    $vault = ("kv-" + ($Name -replace '[^a-zA-Z0-9-]', ''))
    if ($vault.Length -gt 24) { $vault = $vault.Substring(0, 24).TrimEnd('-') }
    $vaultId = Invoke-Az keyvault create -n $vault -g $Ressourcengruppe -l $Region `
        --enable-rbac-authorization true --tags @tags --query id -o tsv

    # Function App darf das Geheimnis lesen, die angemeldete Person darf es setzen
    Invoke-Az role assignment create --assignee-object-id $appPrincipal --assignee-principal-type ServicePrincipal `
        --role "Key Vault Secrets User" --scope $vaultId -o none
    # az ad kennt --subscription nicht, deshalb ohne Invoke-Az
    $ich = & az ad signed-in-user show --query id -o tsv --only-show-errors
    if ($LASTEXITCODE -ne 0 -or -not $ich) { throw "Die angemeldete Person konnte nicht gelesen werden." }
    Invoke-Az role assignment create --assignee-object-id $ich --assignee-principal-type User `
        --role "Key Vault Secrets Officer" --scope $vaultId -o none

    $geheim = Read-Host -AsSecureString "Persönlicher Garmin-API-Schlüssel (Eingabe bleibt verdeckt)"
    # Direkt per HTTPS in den Key Vault: Der Schlüssel steht nie in einer Datei oder Befehlszeile
    $zugang = ConvertTo-SecureString (Invoke-Az account get-access-token --resource https://vault.azure.net --query accessToken -o tsv) -AsPlainText -Force
    # Rollen brauchen bis zu einigen Minuten, bis sie greifen
    $ok = $false
    foreach ($versuch in 1..12) {
        try {
            Invoke-RestMethod -Method Put -Uri "https://$vault.vault.azure.net/secrets/garmin-api-key?api-version=7.4" `
                -Authentication Bearer -Token $zugang -ContentType "application/json; charset=utf-8" `
                -Body (@{ value = [System.Net.NetworkCredential]::new("", $geheim).Password } | ConvertTo-Json) | Out-Null
            $ok = $true
            break
        }
        catch {
            Write-Host "  Key Vault noch nicht bereit (HTTP $([int]$_.Exception.Response.StatusCode)), Versuch $versuch/12"
            if ($versuch -lt 12) { Start-Sleep 15 }
        }
    }
    if (-not $ok) { throw "Geheimnis konnte nicht gespeichert werden. Rollen im Key Vault prüfen." }

    $einstellungen += "GARMIN_API_KEY=@Microsoft.KeyVault(SecretUri=https://$vault.vault.azure.net/secrets/garmin-api-key/)"
}
else {
    $einstellungen += "DEMO=1"
}

Write-Schritt "App-Einstellungen"
Invoke-Az functionapp config appsettings set -g $Ressourcengruppe -n $Name --settings @einstellungen -o none

# ---------- Code ----------
Write-Schritt "Code veröffentlichen (ZIP mit Remote-Build, dauert einige Minuten)"
$zip = Join-Path ([System.IO.Path]::GetTempPath()) "garmin-mcp-$Name.zip"
Compress-Archive -Path ($dateien | ForEach-Object { Join-Path $PSScriptRoot $_ }) -DestinationPath $zip -Force
try {
    Invoke-Az functionapp deployment source config-zip -g $Ressourcengruppe -n $Name --src $zip --build-remote true -o none
}
finally { Remove-Item $zip -Force -ErrorAction SilentlyContinue }

# ---------- Schlüssel und Test ----------
$url = "https://$Name.azurewebsites.net/runtime/webhooks/mcp"
Write-Schritt "Auf den MCP-Server warten"
$schluessel = $null
foreach ($versuch in 1..20) {
    try { Invoke-WebRequest -Uri $url -Method Post -SkipHttpErrorCheck -TimeoutSec 30 | Out-Null } catch { }
    $schluessel = & az functionapp keys list -g $Ressourcengruppe -n $Name --query "systemKeys.mcp_extension" -o tsv @aboArgs --only-show-errors 2>$null
    if ($LASTEXITCODE -eq 0 -and $schluessel) { break }
    Start-Sleep 15
}
if (-not $schluessel) { throw "Systemschlüssel mcp_extension noch nicht vorhanden. Später im Portal unter App-Schlüssel nachsehen." }

Write-Schritt "Test: Werkzeuge abrufen"
$kopf = @{ "x-functions-key" = $schluessel; "Accept" = "application/json, text/event-stream" }
$init = @{ jsonrpc = "2.0"; id = 1; method = "initialize"; params = @{ protocolVersion = "2025-06-18"; capabilities = @{}; clientInfo = @{ name = "bereitstellen"; version = "1.0" } } } | ConvertTo-Json -Depth 5
$liste = @{ jsonrpc = "2.0"; id = 2; method = "tools/list" } | ConvertTo-Json
$testOk = $false
$grund = ""
foreach ($versuch in 1..5) {
    try {
        $kopf.Remove("Mcp-Session-Id")
        $antwort = Invoke-WebRequest -Uri $url -Method Post -Headers $kopf -ContentType "application/json" -Body $init -SkipHttpErrorCheck -TimeoutSec 60
        $sitzung = $antwort.Headers["Mcp-Session-Id"] | Select-Object -First 1
        if ($sitzung) { $kopf["Mcp-Session-Id"] = $sitzung }
        $antwort = Invoke-WebRequest -Uri $url -Method Post -Headers $kopf -ContentType "application/json" -Body $liste -SkipHttpErrorCheck -TimeoutSec 60
        $werkzeuge = [regex]::Matches($antwort.Content, '"name"\s*:\s*"([a-z_0-9]+)"') | ForEach-Object { $_.Groups[1].Value } | Select-Object -Unique
        $testOk = $antwort.StatusCode -eq 200 -and $antwort.Content -match '"tools"\s*:\s*\[' -and $antwort.Content -notmatch '"error"\s*:\s*\{' -and [bool]$werkzeuge
        $grund = "HTTP $($antwort.StatusCode)"
    }
    catch { $grund = "keine Antwort" }
    if ($testOk) { break }
    if ($versuch -lt 5) { Start-Sleep 10 }
}
if ($testOk) { Write-Host "  Werkzeuge: $($werkzeuge -join ', ')" -ForegroundColor Green }

# ---------- Ergebnis ----------
if ($testOk) { Write-Host "`nFertig." -ForegroundColor Green }
else { Write-Warning "Angelegt und veröffentlicht, aber der Test ist fehlgeschlagen: keine Werkzeugliste ($grund). In ein paar Minuten in Copilot Studio versuchen oder das Protokoll der Function App im Portal ansehen." }
Write-Host "Server-URL für Copilot Studio: $url"
Write-Host "Authentifizierung: API-Schlüssel, Typ Header, Name x-functions-key"
if ($SchluesselAnzeigen) {
    Write-Host "Systemschlüssel mcp_extension: $schluessel"
}
if ($SchluesselKopieren) {
    try {
        $schluessel | Set-Clipboard -ErrorAction Stop
        Write-Host "Systemschlüssel mcp_extension liegt in der Zwischenablage. Nach dem Einfügen etwas anderes kopieren."
    }
    catch { Write-Warning "Zwischenablage nicht verfügbar. Schlüssel im Azure-Portal unter App-Schlüssel (mcp_extension) kopieren." }
}
if (-not $SchluesselAnzeigen -and -not $SchluesselKopieren) {
    Write-Host "Systemschlüssel: im Azure-Portal in der Function App unter App-Schlüssel (mcp_extension)."
}
Write-Host "Alles wieder entfernen: ./entfernen.ps1 -Ressourcengruppe $Ressourcengruppe -Abo `"$($konto.abo)`""
# Fehlercode für Automatisierungen, wenn der Test fehlgeschlagen ist
if (-not $testOk) { exit 1 }
