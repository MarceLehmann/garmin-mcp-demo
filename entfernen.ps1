#Requires -Version 7.0
<#
.SYNOPSIS
    Löscht die Ressourcengruppe, die bereitstellen.ps1 angelegt hat, mit allem darin.

.EXAMPLE
    ./entfernen.ps1 -Ressourcengruppe rg-garmin-mcp-1a2b3c
#>
[CmdletBinding()]
param(
    [Parameter(Mandatory)][string]$Ressourcengruppe,
    [string]$Abo = "",
    # ohne Rückfrage löschen
    [switch]$Ja
)

$ErrorActionPreference = "Stop"
$aboArgs = if ($Abo) { @("--subscription", $Abo) } else { @() }

$tag = & az group show -n $Ressourcengruppe --query "tags.zweck" -o tsv @aboArgs --only-show-errors
if ($LASTEXITCODE -ne 0) { throw "Ressourcengruppe $Ressourcengruppe nicht gefunden." }
if ($tag -ne "garmin-mcp") { throw "$Ressourcengruppe stammt nicht von bereitstellen.ps1 (Tag zweck=garmin-mcp fehlt). Abbruch." }

& az resource list -g $Ressourcengruppe --query "[].{Name:name, Typ:type}" -o table @aboArgs --only-show-errors
if ($LASTEXITCODE -ne 0) { throw "Ressourcen konnten nicht aufgelistet werden. Es wurde nichts gelöscht." }
$tresore = & az keyvault list -g $Ressourcengruppe --query "[].name" -o tsv @aboArgs --only-show-errors
if (-not $Ja) {
    $antwort = Read-Host "Diese Ressourcen endgültig löschen? (ja/nein)"
    if ($antwort -ne "ja") { Write-Host "Abgebrochen."; return }
}
& az group delete -n $Ressourcengruppe --yes --no-wait @aboArgs --only-show-errors
if ($LASTEXITCODE -ne 0) { throw "Löschen fehlgeschlagen." }
Write-Host "Löschen gestartet, dauert etwa eine Minute."
if ($tresore) {
    Write-Host "Der Key Vault $tresore bleibt danach noch 90 Tage im Papierkorb (soft delete). Den Namen kannst du in dieser Zeit nicht neu verwenden."
}
