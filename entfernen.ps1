#Requires -Version 7.0
<#
.SYNOPSIS
    Löscht alles, was bereitstellen.ps1 angelegt hat, und danach die leere Ressourcengruppe.

.DESCRIPTION
    Gelöscht wird nur, wenn die Gruppe von bereitstellen.ps1 stammt und keine fremden Ressourcen enthält.
    Sonst bricht das Skript ab und nennt die fremden Ressourcen, auch mit -Ja.
    Die geprüften Ressourcen werden einzeln gelöscht. Kommt inzwischen eine neue dazu, bleiben sie und die Gruppe stehen.

.EXAMPLE
    ./entfernen.ps1 -Ressourcengruppe rg-garmin-mcp-1a2b3c
#>
[CmdletBinding()]
param(
    [Parameter(Mandatory)][string]$Ressourcengruppe,
    # Name oder ID des Azure-Abos. Leer = aktuelles Abo der Azure CLI
    [string]$Abo = "",
    # Gruppenname nicht abfragen. Die Prüfung auf fremde Ressourcen läuft trotzdem.
    [switch]$Ja
)

$ErrorActionPreference = "Stop"
. (Join-Path $PSScriptRoot "gruppe.ps1")
$aboArgs = if ($Abo) { @("--subscription", $Abo) } else { @() }

$aboName = & az account show --query name -o tsv @aboArgs --only-show-errors
if ($LASTEXITCODE -ne 0) { throw "Abo nicht gefunden oder nicht angemeldet: zuerst «az login»." }
$gruppe = & az group show -n $Ressourcengruppe -o json @aboArgs --only-show-errors
if ($LASTEXITCODE -ne 0) { throw "Ressourcengruppe $Ressourcengruppe im Abo $aboName nicht gefunden." }
$gruppe = ($gruppe -join "`n") | ConvertFrom-Json
if ($gruppe.tags.zweck -ne "garmin-mcp" -or -not $gruppe.tags.app) {
    throw "$Ressourcengruppe stammt nicht von dieser Version von bereitstellen.ps1 (Tags zweck und app fehlen). Es wurde nichts gelöscht."
}

$inhalt = @(Get-Gruppeninhalt -Gruppe $Ressourcengruppe -App $gruppe.tags.app -AboArgs $aboArgs)
Write-Host "Abo: $aboName"
Write-Host "Ressourcengruppe: $Ressourcengruppe"
$inhalt | ForEach-Object { Write-Host "  $($_.Name)  ($($_.Typ))" }

$fremd = @($inhalt | Where-Object { -not $_.Eigen })
if ($fremd) {
    throw "Nicht von bereitstellen.ps1 angelegt: $($fremd.Name -join ', '). Es wurde nichts gelöscht. Diese Ressourcen zuerst verschieben oder die eigenen im Portal einzeln löschen."
}
if (-not $Ja) {
    $antwort = Read-Host "Alles endgültig löschen? Zur Bestätigung den Namen der Ressourcengruppe eintippen"
    if ($antwort -ne $Ressourcengruppe) { Write-Host "Abgebrochen, es wurde nichts gelöscht."; return }
}

# Nur die gezeigten Ressourcen löschen, einzeln und in dieser Reihenfolge: App, Plan, dann der Rest
$folge = "Microsoft.Web/sites", "Microsoft.Web/serverFarms"
$sortiert = @($folge | ForEach-Object { $typ = $_; $inhalt | Where-Object Typ -eq $typ }) + @($inhalt | Where-Object Typ -notin $folge)
foreach ($r in $sortiert) {
    Write-Host "Lösche $($r.Name) ..."
    # Azure löscht den leeren Plan teils schon mit der App. Deshalb zählt nicht der einzelne Befehl, sondern die Kontrolle danach.
    & az resource delete --ids $r.Id --only-show-errors | Out-Null
}

# Kontrolle: Azure zeigt Gelöschtes manchmal noch kurz an
foreach ($versuch in 1..12) {
    $json = & az resource list -g $Ressourcengruppe -o json @aboArgs --only-show-errors
    if ($LASTEXITCODE -ne 0) { throw "Der Inhalt von $Ressourcengruppe konnte nicht kontrolliert werden. Die Gruppe bleibt stehen, bitte im Portal nachsehen." }
    $rest = @(($json -join "`n") | ConvertFrom-Json)
    $eigenerRest = @($rest | Where-Object { $_.id -in $inhalt.Id })
    if (-not $eigenerRest) { break }
    if ($versuch -lt 12) { Start-Sleep 10 }
}
if ($eigenerRest) {
    throw "Nicht gelöscht: $($eigenerRest.name -join ', '). Die Gruppe bleibt stehen. Das Skript später nochmals starten."
}
if ($rest) {
    Write-Warning "Inzwischen neu in der Gruppe: $($rest.name -join ', '). Diese Ressourcen und die Gruppe bleiben stehen."
}
else {
    & az group delete -n $Ressourcengruppe --yes @aboArgs --only-show-errors
    if ($LASTEXITCODE -ne 0) { throw "Die Ressourcen sind gelöscht, die leere Gruppe $Ressourcengruppe nicht." }
    Write-Host "Alles gelöscht, auch die Ressourcengruppe."
}
$tresore = @($inhalt | Where-Object Typ -eq "Microsoft.KeyVault/vaults")
if ($tresore) {
    Write-Host "Der Key Vault $($tresore.Name -join ', ') bleibt danach noch 90 Tage im Papierkorb (soft delete). Den Namen kannst du in dieser Zeit nicht neu verwenden."
}
