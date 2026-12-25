#Requires -Version 7.0
<#
.SYNOPSIS
    Löscht die Ressourcengruppe, die bereitstellen.ps1 angelegt hat, mit allem darin.

.DESCRIPTION
    Gelöscht wird nur, wenn die Gruppe von bereitstellen.ps1 stammt und keine fremden Ressourcen enthält.
    Sonst bricht das Skript ab und nennt die fremden Ressourcen, auch mit -Ja.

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
& az group delete -n $Ressourcengruppe --yes --no-wait @aboArgs --only-show-errors
if ($LASTEXITCODE -ne 0) { throw "Löschen fehlgeschlagen." }
Write-Host "Löschen gestartet, dauert etwa eine Minute."
$tresore = @($inhalt | Where-Object Typ -eq "Microsoft.KeyVault/vaults")
if ($tresore) {
    Write-Host "Der Key Vault $($tresore.Name -join ', ') bleibt danach noch 90 Tage im Papierkorb (soft delete). Den Namen kannst du in dieser Zeit nicht neu verwenden."
}
