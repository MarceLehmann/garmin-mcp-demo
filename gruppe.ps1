# Gemeinsame Prüfung für bereitstellen.ps1 und entfernen.ps1. Nicht direkt aufrufen.

# Liefert alle Ressourcen der Gruppe mit der Angabe, ob sie zu dieser Bereitstellung gehören.
# Dazu gehören: Ressourcen mit den Tags zweck=garmin-mcp und app=<Name> sowie der Plan, den Azure beim
# Anlegen der Function App selbst erzeugt (er trägt keine Tags). Alles andere gilt als fremd.
function Get-Gruppeninhalt {
    param([string]$Gruppe, [string]$App, [string[]]$AboArgs)

    $json = & az resource list -g $Gruppe -o json @AboArgs --only-show-errors
    if ($LASTEXITCODE -ne 0) { throw "Die Ressourcen in $Gruppe konnten nicht aufgelistet werden. Es wurde nichts geändert." }
    $ressourcen = @(($json -join "`n") | ConvertFrom-Json)

    $eigeneApp = @($ressourcen | Where-Object {
            $_.type -eq "Microsoft.Web/sites" -and $_.tags.zweck -eq "garmin-mcp" -and $_.tags.app -eq $App })
    $planId = ""
    if ($eigeneApp.Count -gt 1) { throw "In $Gruppe gibt es mehrere Function Apps mit dem Tag app=$App. Es wurde nichts geändert." }
    if ($eigeneApp.Count -eq 1) {
        $planId = & az functionapp show --ids $eigeneApp[0].id --query "properties.serverFarmId || appServicePlanId || serverFarmId" -o tsv --only-show-errors
        if ($LASTEXITCODE -ne 0 -or -not $planId) { throw "Der Plan der Function App konnte nicht gelesen werden. Es wurde nichts geändert." }
    }
    # Bricht das Anlegen nach dem Plan ab, gibt es noch keine Function App. Dann zählt der Name, den die Azure CLI vergibt.
    $planMuster = "^ASP-$([regex]::Escape(($Gruppe -replace '[^a-zA-Z0-9]', '')))-[0-9a-f]{4}$"

    foreach ($r in $ressourcen) {
        $eigen = $r.tags.zweck -eq "garmin-mcp" -and $r.tags.app -eq $App
        if (-not $eigen -and $r.type -eq "Microsoft.Web/serverFarms") {
            $eigen = if ($planId) { $r.id -eq $planId } else { $r.sku.name -eq "FC1" -and $r.name -match $planMuster }
        }
        [pscustomobject]@{ Id = $r.id; Name = $r.name; Typ = $r.type; Eigen = [bool]$eigen }
    }
}
