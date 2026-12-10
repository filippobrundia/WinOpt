#Requires -Version 5.1
<#
  WinOpt Unificata - Maintenance\MaintenanceEngine.ps1
  TASK 19 - Orchestrazione: Diagnostics decide cosa serve, Maintenance
  esegue solo cio' che e' necessario, Advanced permette comunque
  l'esecuzione manuale.

  QUESTO FILE NON E' CORE. Non replica il motore Diagnostics (TASK 18):
  CONSUMA i Finding/Recommendation gia' prodotti da esso (passati come
  parametro), non li ricalcola.
#>

Set-StrictMode -Version Latest

. (Join-Path $PSScriptRoot 'Actions.ps1')
. (Join-Path $PSScriptRoot 'PendingStore.ps1')
. (Join-Path $PSScriptRoot 'Queue.ps1')


# RecommendationId (TASK 18) -> ActionId (TASK 19) - l'UNICO punto che
# collega i due sottosistemi. Diagnostics non conosce Maintenance;
# Maintenance conosce il vocabolario di Diagnostics solo qui.
$Script:WOU_RECOMMENDATION_TO_ACTION_MAP = @{
    'RunSfcScan'          = 'RunSfcScan'
    'RunDismScanHealth'   = 'RunDismScanHealth'
    'RunChkdskScan'       = 'ScheduleChkdskRepair'   # il Finding FilesystemErrorsDetected (bit dirty) implica gia' un repair offline necessario
    'ReviewPendingReboot' = 'ReviewPendingReboot'
}


function Get-WouActionIdForRecommendation {
    param([Parameter(Mandatory = $true)][string]$RecommendationId)
    if ($Script:WOU_RECOMMENDATION_TO_ACTION_MAP.ContainsKey($RecommendationId)) {
        return $Script:WOU_RECOMMENDATION_TO_ACTION_MAP[$RecommendationId]
    }
    return $null
}


function Get-WouAvailableActionsForDiagnostics {
    <#
      Deriva l'elenco di azioni Maintenance effettivamente giustificate da
      un DiagnosticsResult (TASK 18) - MAI un elenco statico indipendente
      dai Finding realmente prodotti (stesso principio gia' applicato a
      Get-WouRecommendationsForFindings, TASK 18).
    #>
    param([Parameter(Mandatory = $true)]$DiagnosticsResult)

    $actions = @()
    foreach ($rec in @($DiagnosticsResult.Recommendations)) {
        $actionId = Get-WouActionIdForRecommendation -RecommendationId $rec.Id
        if (-not $actionId) { continue }
        $entry = Get-WouMaintenanceActionEntry -Id $actionId
        if (-not $entry) { continue }

        $relatedFinding = @($DiagnosticsResult.Findings | Where-Object { $_.RecommendationId -eq $rec.Id }) | Select-Object -First 1
        $actions += [PSCustomObject]@{
            ActionEntry      = $entry
            RecommendationId = $rec.Id
            FindingId        = if ($relatedFinding) { $relatedFinding.Id } else { $null }
            Reason           = if ($relatedFinding) { $relatedFinding.Summary } else { $rec.Description }
        }
    }
    return @($actions)
}


function Invoke-WouMaintenanceActionManual {
    <#
      Percorso ADVANCED: l'utente puo' chiedere manualmente un'azione
      ANCHE senza un Finding che la giustifichi - ma se non c'e' un
      Finding pertinente, il chiamante (LIVE/GUI) deve mostrare "Nessuna
      anomalia diagnostica attuale richiede questa operazione" PRIMA della
      conferma (punto 12 del TASK) - questa funzione fornisce
      l'informazione ($Justified), non decide l'interfaccia.
    #>
    param(
        [Parameter(Mandatory = $true)][string]$ActionId,
        $DiagnosticsResult = $null,
        [switch]$Confirmed
    )

    $entry = Get-WouMaintenanceActionEntry -Id $ActionId
    if (-not $entry) {
        $now = Get-Date
        return [PSCustomObject]@{
            Justified = $false; ActionEntry = $null
            Result = (New-WouMaintenanceResult -ActionId $ActionId -Status 'Failed' -StartedAt $now -CompletedAt $now -VerificationStatus 'NotApplicable' -ErrorMessage "ActionId sconosciuto: $ActionId")
        }
    }

    $justified = $false
    if ($DiagnosticsResult) {
        $available = @(Get-WouAvailableActionsForDiagnostics -DiagnosticsResult $DiagnosticsResult)
        $justified = [bool]($available | Where-Object { $_.ActionEntry.Id -eq $ActionId })
    }

    if (-not $Confirmed) {
        $now = Get-Date
        return [PSCustomObject]@{
            Justified = $justified; ActionEntry = $entry
            Result = (New-WouMaintenanceResult -ActionId $ActionId -Status 'Skipped' -StartedAt $now -CompletedAt $now -VerificationStatus 'NotApplicable' -ErrorMessage 'Conferma non ricevuta - azione non eseguita.')
        }
    }

    $execResult = Invoke-WouMaintenanceActionExecution -ActionId $ActionId -Confirmed:$Confirmed
    return [PSCustomObject]@{ Justified = $justified; ActionEntry = $entry; Result = $execResult }
}
