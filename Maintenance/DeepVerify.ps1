#Requires -Version 5.1
<#
  WinOpt Unificata - Maintenance\DeepVerify.ps1
  TASK 21B-C - Deep Verify: orchestratore LEGGERO, MAI un nuovo engine.

  Riusa ESCLUSIVAMENTE Invoke-WouMaintenanceActionManual (TASK 19,
  invariata) per le 3 azioni standard, IN SEQUENZA:
    1. RunSfcScan
    2. RunDismScanHealth
    3. RunChkdskScan

  MAI eseguite automaticamente (sono repair action, non verifiche):
    - RunDismRestoreHealth
    - ScheduleChkdskRepair (implica CHKDSK /f offline)
  Se una verifica trova un problema reale (VerificationStatus=Unresolved),
  questo file produce SOLO una Recommendation - l'utente sceglie poi se
  lanciare la repair corrispondente da Advanced (gia' esistente, TASK
  21B-B), mai un'esecuzione automatica.

  Nessuna nuova logica di scansione/riparazione qui - questo file non
  chiama MAI direttamente sfc.exe/DISM.exe/chkdsk.exe, ne' Actions.ps1 in
  alcun modo diverso da come Invoke-WouMaintenanceActionManual gia' fa.
#>

Set-StrictMode -Version Latest

. (Join-Path $PSScriptRoot 'MaintenanceEngine.ps1')


$Script:WOU_DEEP_VERIFY_STEPS = @('RunSfcScan', 'RunDismScanHealth', 'RunChkdskScan')

# Mappa problema-trovato -> repair CORRISPONDENTE gia' esistente nel
# catalogo Advanced (TASK 21B-B) - MAI eseguita qui, solo suggerita.
# RunSfcScan non compare: SFC E' GIA' l'azione di repair per se stessa
# (CorruptionRepaired/CorruptionNotRepaired sono gia' il suo stesso
# esito finale - nessun'altra action Advanced esiste per "riparare la
# riparazione SFC").
$Script:WOU_DEEP_VERIFY_PROBLEM_TO_REPAIR_MAP = @{
    'RunDismScanHealth' = 'RunDismRestoreHealth'
    'RunChkdskScan'     = 'ScheduleChkdskRepair'
}


function Get-WouDeepVerifySteps {
    <# Espone i 3 step con i loro metadati reali (RiskLevel/TimeClass/
       RequiresReboot) dal catalogo gia' esistente - per la schermata
       "cosa verra' eseguito" PRIMA di partire (mai una stima di durata
       inventata: solo le TimeClass gia' presenti nel catalogo). #>
    return @($Script:WOU_DEEP_VERIFY_STEPS | ForEach-Object { Get-WouMaintenanceActionEntry -Id $_ })
}


function Invoke-WouDeepVerify {
    <#
      Esegue i 3 step IN SEQUENZA (mai in parallelo, mai un ordine
      diverso) tramite Invoke-WouMaintenanceActionManual - IDENTICO
      percorso che una singola azione Advanced userebbe, nessuna
      semantica diversa. -Confirmed va sempre passato esplicitamente dal
      chiamante (mai un default silenzioso qui) - Deep Verify e'
      manuale per definizione.
    #>
    param([switch]$Confirmed)

    $startedAt = Get-Date
    $stepResults = @()
    foreach ($actionId in $Script:WOU_DEEP_VERIFY_STEPS) {
        $manualResult = Invoke-WouMaintenanceActionManual -ActionId $actionId -Confirmed:$Confirmed
        $stepResults += $manualResult.Result
    }

    $recommendations = @()
    foreach ($r in $stepResults) {
        # RILEVAZIONE PROBLEMA: verificato che il backend (TASK 19,
        # invariato) usa DUE convenzioni diverse - SFC/CHKDSK mappano
        # l'esito su VerificationStatus='Unresolved', ma
        # Invoke-WouRunDismScanHealthAction imposta SEMPRE
        # VerificationStatus='NotApplicable' e codifica il problema solo
        # nel testo di OutputSummary ("DismScanHealthOutcome=PROBLEM").
        # Questa e' l'esatta ragione per cui il primo test empirico di
        # questo fix non rilevava il problema DISM - riprodotto e
        # confermato prima di applicare la correzione. MAI modificato il
        # backend per uniformare le due convenzioni - l'orchestratore si
        # limita a riconoscere ENTRAMBE, cosi' com'e' gia' oggi.
        $hasProblem = ($r.VerificationStatus -eq 'Unresolved') -or ($r.OutputSummary -match '=PROBLEM;')
        if (-not $hasProblem) { continue }
        $repairActionId = $Script:WOU_DEEP_VERIFY_PROBLEM_TO_REPAIR_MAP[$r.ActionId]
        if (-not $repairActionId) { continue }   # es. RunSfcScan: nessuna repair Advanced separata da suggerire
        $repairEntry = Get-WouMaintenanceActionEntry -Id $repairActionId
        $recommendations += [PSCustomObject]@{
            SourceActionId       = $r.ActionId
            RecommendedActionId  = $repairActionId
            RecommendedActionTitle = if ($repairEntry) { $repairEntry.Title } else { $repairActionId }
            Reason               = $r.OutputSummary
        }
    }

    $anyFailed = [bool]($stepResults | Where-Object { $_.Status -eq 'Failed' })
    $overallStatus = if ($anyFailed) { 'Partial' }
        elseif ($recommendations.Count -gt 0) { 'ProblemsFound' }
        else { 'Clean' }

    # BUG REALE TROVATO IN TEST (riprodotto in isolamento prima di questo
    # fix): "Argument types do not match" - combinare
    # System.Collections.Generic.List[object] avvolto in @() con una
    # proprieta' [datetime] nello stesso letterale [PSCustomObject]@{}
    # genera un errore genuino di PowerShell (non concettuale). Risolto
    # usando array semplici (+=) ovunque in questo file, coerente col
    # resto del progetto (che non usa mai List[object] per questo scopo).
    $completedAt = Get-Date
    return [PSCustomObject]@{
        StartedAt       = $startedAt
        CompletedAt     = $completedAt
        Steps           = @($stepResults)
        Recommendations = @($recommendations)
        OverallStatus   = $overallStatus
    }
}
