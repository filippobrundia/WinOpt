#Requires -Version 5.1
<#
  WinOpt Unificata - Maintenance\Queue.ps1
  TASK 19 - Night Queue: coda semplice e lineare, non un orchestratore
  distribuito. Esegue le azioni UNA ALLA VOLTA, nell'ordine stabilito
  (dopo aver risolto le dipendenze note - vedi Get-WouMaintenanceActionDependencies
  in Actions.ps1), isolando i fallimenti.
#>

Set-StrictMode -Version Latest

. (Join-Path $PSScriptRoot 'Actions.ps1')


function Resolve-WouQueueOrder {
    <#
      Riordina l'elenco di ActionId richiesto in modo che le dipendenze
      dichiarate vengano eseguite prima, MA SOLO SE la dipendenza e'
      realmente presente nella stessa coda (una dipendenza "morbida": se
      RunDismRestoreHealth non e' in coda, RunSfcScan resta dov'e', non
      viene forzato un ordine artificiale). Algoritmo semplice (non un
      risolutore di grafi generico): sufficiente per le dipendenze
      attualmente dichiarate, in linea con "non costruire un orchestratore
      distribuito complesso".
    #>
    param([Parameter(Mandatory = $true)][string[]]$ActionIds)

    $remaining = [System.Collections.Generic.List[string]]::new()
    foreach ($id in $ActionIds) { $remaining.Add($id) }
    $ordered = [System.Collections.Generic.List[string]]::new()

    $maxPasses = $ActionIds.Count + 1
    $pass = 0
    while ($remaining.Count -gt 0 -and $pass -lt $maxPasses) {
        $pass++
        $progressed = $false
        for ($i = 0; $i -lt $remaining.Count; $i++) {
            $id = $remaining[$i]
            $deps = @(Get-WouMaintenanceActionDependencies -ActionId $id)
            $unmetDeps = @($deps | Where-Object { $remaining -contains $_ })
            if ($unmetDeps.Count -eq 0) {
                $ordered.Add($id)
                $remaining.RemoveAt($i)
                $progressed = $true
                break
            }
        }
        if (-not $progressed) {
            # Dipendenza circolare (non dovrebbe accadere con le
            # dipendenze attuali) - accoda quel che resta cosi' com'e'
            # piuttosto che bloccarsi in un ciclo infinito.
            foreach ($id in $remaining) { $ordered.Add($id) }
            $remaining.Clear()
        }
    }
    return @($ordered)
}


function Invoke-WouMaintenanceQueue {
    <#
      Esegue una serie di azioni, una alla volta, nell'ordine risolto
      dalle dipendenze. Un'azione fallita NON abortisce automaticamente la
      coda - la successiva viene comunque valutata tramite la sua
      Precondition (fornita da $PreconditionCheck, opzionale): se la
      precondizione non e' piu' soddisfatta (es. il problema che
      giustificava quell'azione e' scomparso, o dipendeva da un
      successo/fallimento della precedente), quell'azione viene Skipped
      con motivo esplicito, MAI eseguita "alla cieca".
    #>
    param(
        [Parameter(Mandatory = $true)][string[]]$ActionIds,
        [scriptblock]$PreconditionCheck = $null,   # param($ActionId, $PriorResults) -> $true/$false
        [switch]$Confirmed
    )

    $orderedIds = @(Resolve-WouQueueOrder -ActionIds $ActionIds)
    $results = @()

    foreach ($actionId in $orderedIds) {
        if ($PreconditionCheck) {
            $shouldRun = $true
            try {
                $shouldRun = & $PreconditionCheck $actionId $results
            } catch {
                $shouldRun = $true   # un errore nella valutazione stessa non deve bloccare: esegue comunque, prudente per difetto
            }
            if (-not $shouldRun) {
                $now = Get-Date
                $results += (New-WouMaintenanceResult -ActionId $actionId -Status 'Skipped' -StartedAt $now -CompletedAt $now `
                    -VerificationStatus 'NotApplicable' -ErrorMessage 'Precondizione non piu'' soddisfatta - azione saltata, non eseguita.')
                continue
            }
        }

        try {
            $results += (Invoke-WouMaintenanceActionExecution -ActionId $actionId -Confirmed:$Confirmed)
        } catch {
            # Isolamento dei fallimenti: un'eccezione INATTESA in
            # un'azione non deve mai abortire l'intera coda.
            $now = Get-Date
            $results += (New-WouMaintenanceResult -ActionId $actionId -Status 'Failed' -StartedAt $now -CompletedAt $now `
                -VerificationStatus 'Unknown' -ErrorMessage "Eccezione inattesa: $($_.Exception.Message)")
        }
    }

    return @($results)
}
