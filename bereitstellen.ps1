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
    Der Schlüssel kommt in die Zwischenablage (Windows) und wird nur mit -SchluesselAnzeigen ausgegeben.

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
    [switch]$SchluesselAnzeigen,
    # Schlüssel weder anzeigen noch in die Zwischenablage legen (z. B. für automatische Läufe)
    [switch]$OhneSchluesselausgabe
)

$ErrorActionPreference = "Stop"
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
# Bestehende fremde Gruppen nie übernehmen: entfernen.ps1 löscht später alles, was das Tag trägt
if ((Invoke-Az group exists -n $Ressourcengruppe) -ne "false") {
    $tag = Invoke-Az group show -n $Ressourcengruppe --query "tags.zweck" -o tsv
    if ($tag -ne "garmin-mcp") {
        throw "Die Ressourcengruppe $Ressourcengruppe gibt es schon und sie stammt nicht von diesem Skript. Bitte einen anderen Namen wählen."
    }
}
Invoke-Az group create -n $Ressourcengruppe -l $Region --tags zweck=garmin-mcp -o none

Write-Schritt "Speicherkonto $speicher"
Invoke-Az storage account create -n $speicher -g $Ressourcengruppe -l $Region --sku Standard_LRS `
    --allow-blob-public-access false --min-tls-version TLS1_2 -o none

Write-Schritt "Function App (Flex Consumption, Python 3.12)"
Invoke-Az functionapp create -g $Ressourcengruppe -n $Name --storage-account $speicher `
    --flexconsumption-location $Region --runtime python --runtime-version 3.12 `
    --disable-app-insights true --https-only true -o none

$einstellungen = @("ZEITZONE=$Zeitzone")

if ($Echtdaten) {
    Write-Schritt "Verwaltete Identität und Key Vault"
    $appPrincipal = Invoke-Az functionapp identity assign -g $Ressourcengruppe -n $Name --query principalId -o tsv
    $vault = ("kv-" + ($Name -replace '[^a-zA-Z0-9-]', ''))
    if ($vault.Length -gt 24) { $vault = $vault.Substring(0, 24).TrimEnd('-') }
    $vaultId = Invoke-Az keyvault create -n $vault -g $Ressourcengruppe -l $Region `
        --enable-rbac-authorization true --query id -o tsv

    # Function App darf das Geheimnis lesen, die angemeldete Person darf es setzen
    Invoke-Az role assignment create --assignee-object-id $appPrincipal --assignee-principal-type ServicePrincipal `
        --role "Key Vault Secrets User" --scope $vaultId -o none
    $ich = Invoke-Az ad signed-in-user show --query id -o tsv
    Invoke-Az role assignment create --assignee-object-id $ich --assignee-principal-type User `
        --role "Key Vault Secrets Officer" --scope $vaultId -o none

    $geheim = Read-Host -AsSecureString "Persönlicher Garmin-API-Schlüssel (Eingabe bleibt verdeckt)"
    $tmp = New-TemporaryFile
    try {
        [System.IO.File]::WriteAllText($tmp, [System.Net.NetworkCredential]::new("", $geheim).Password)
        # Rollen brauchen bis zu einigen Minuten, bis sie greifen
        $ok = $false
        foreach ($versuch in 1..12) {
            & az keyvault secret set --vault-name $vault -n garmin-api-key --file $tmp @aboArgs --only-show-errors -o none 2>$null
            if ($LASTEXITCODE -eq 0) { $ok = $true; break }
            Write-Host "  Rolle greift noch nicht, neuer Versuch in 15 s ($versuch/12)"
            Start-Sleep 15
        }
        if (-not $ok) { throw "Geheimnis konnte nicht gespeichert werden. Rollen im Key Vault prüfen." }
    }
    finally { Remove-Item $tmp -Force -ErrorAction SilentlyContinue }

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
$antwort = Invoke-WebRequest -Uri $url -Method Post -Headers $kopf -ContentType "application/json" -Body $init -SkipHttpErrorCheck
$sitzung = $antwort.Headers["Mcp-Session-Id"] | Select-Object -First 1
if ($sitzung) { $kopf["Mcp-Session-Id"] = $sitzung }
$liste = @{ jsonrpc = "2.0"; id = 2; method = "tools/list" } | ConvertTo-Json
$antwort = Invoke-WebRequest -Uri $url -Method Post -Headers $kopf -ContentType "application/json" -Body $liste -SkipHttpErrorCheck
$werkzeuge = [regex]::Matches($antwort.Content, '"name"\s*:\s*"([a-z_0-9]+)"') | ForEach-Object { $_.Groups[1].Value } | Select-Object -Unique
if ($antwort.StatusCode -eq 200 -and $werkzeuge) {
    Write-Host "  Werkzeuge: $($werkzeuge -join ', ')" -ForegroundColor Green
}
else {
    Write-Warning "Werkzeugliste nicht erhalten (HTTP $($antwort.StatusCode)). Kurz warten und in Copilot Studio erneut versuchen."
}

# ---------- Ergebnis ----------
Write-Host "`nFertig." -ForegroundColor Green
Write-Host "Server-URL für Copilot Studio: $url"
Write-Host "Authentifizierung: API-Schlüssel, Typ Header, Name x-functions-key"
if ($OhneSchluesselausgabe) {
    Write-Host "Systemschlüssel: im Portal unter App-Schlüssel (mcp_extension)."
}
elseif ($SchluesselAnzeigen) {
    Write-Host "Systemschlüssel mcp_extension: $schluessel"
}
elseif (Get-Command Set-Clipboard -ErrorAction SilentlyContinue) {
    $schluessel | Set-Clipboard
    Write-Host "Systemschlüssel mcp_extension liegt in der Zwischenablage."
}
else {
    Write-Host "Systemschlüssel anzeigen: erneut mit -SchluesselAnzeigen oder im Portal unter App-Schlüssel."
}
Write-Host "Alles wieder entfernen: ./entfernen.ps1 -Ressourcengruppe $Ressourcengruppe -Abo `"$($konto.abo)`""
