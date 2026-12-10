#Requires -Version 5.1
<#
  WinOpt Unificata - Core\ProfileTransitionOrchestrator.ps1
  TASK 7 - Profile Transition Orchestrator

  Fonte normativa: Specifica Architetturale WinOpt Unificata v2.2 (FREEZE),
  §E (Profile Engine), I4 (CurrentProfile aggiornato solo se il Verify
  post-transizione ha esito coerente), I2 (una transizione di profilo non
  tocca mai AdoptionSnapshot).

  SCOPE DI QUESTO FILE (e solo questo):
    - orchestra una transizione completa fra due profili usando
      ESCLUSIVAMENTE i componenti gia' validati:
          Policy Engine  (TASK 5) -> genera il piano
          Plan Executor  (TASK 6) -> esegue il piano
          State Store    (TASK 1/7) -> persiste l'esito
    - introduce ProfileConsistency e i metadati di transizione nello
      State Store (estensione di schema v1->v2, vedi Core\StateStore.ps1)
    - CurrentProfile viene aggiornato SOLO a fine transizione, e SOLO se
      l'intero piano e' risultato Success (I4, generalizzato qui a livello
      di intera transizione multi-dominio, non solo di singolo modulo)
    - persiste esplicitamente uno stato 'TransitionInProgress' PRIMA di
      qualunque scrittura reale, per poter distinguere in seguito
      "transizione mai iniziata" da "transizione iniziata ma interrotta"
    - fornisce una funzione di sola diagnosi (Test-WouTransitionCrashState)
      per riconoscere una transizione interrotta al riavvio, SENZA tentare
      di riprenderla

  ESPLICITAMENTE FUORI SCOPE (vedi risposta accompagnatoria):
    - resume automatico di una transizione interrotta
    - rollback automatico dell'intera transizione in caso di fallimento
    - PreTransitionSnapshot reale (non necessaria a questo task: la
      "coerenza" qui e' tracciata solo tramite ProfileConsistency, non
      tramite un vero secondo livello di snapshot - vedi limiti)
    - servizi/registro reali, profili WinOpt veri, 01_BASELINE,
      HardwareDetect, importer legacy, launcher, GUI


  ═══════════════════════════════════════════════════════════════════════
  SEMANTICA DI ProfileConsistency (definitiva per questo task)
  ═══════════════════════════════════════════════════════════════════════

  Tre valori persistiti nello State Store:

    Consistent
      CurrentProfile e' l'ultimo profilo per cui un'intera transizione
      (o il FirstRun) e' stata completata con successo end-to-end, E il
      sistema reale e' stato verificato coerente con esso in quel momento.

    TransitionInProgress
      Una transizione e' stata avviata (persistita PRIMA di ogni scrittura
      reale) e non e' ancora arrivata a un esito finale. Se questo valore
      viene trovato all'apertura di una NUOVA sessione (non nella stessa
      esecuzione che l'ha scritto), significa che la transizione
      precedente e' stata interrotta (crash, chiusura forzata, ecc.) - vedi
      Test-WouTransitionCrashState piu' sotto, che lo rileva SENZA scrivere
      nulla e SENZA tentare un resume.

    Partial
      Una transizione e' stata tentata, il piano NON e' risultato
      interamente Success (una o piu' righe sono fallite, sono rimaste
      Unknown/Blocked in esecuzione, o una RestoreAdoption non e' andata a
      buon fine), e CurrentProfile NON e' stato aggiornato al target. Il
      punto essenziale: 'Partial' NON significa "sei ancora coerente con
      CurrentProfile" - significa esplicitamente il contrario: alcune
      proprieta' potrebbero essere gia' state scritte con successo verso
      il target prima che un'altra fallisse, quindi il sistema reale puo'
      divergere sia dal vecchio CurrentProfile sia dal TargetProfile
      mancato. E' il segnale esplicito richiesto per non "fingere" una
      coerenza che non esiste.

  Ho deliberatamente NON introdotto un quarto valore persistito
  'Drifted' distinto da 'Partial': descriverebbero la stessa situazione
  reale (il sistema diverge da qualunque profilo dichiarato) senza
  aggiungere informazione utile a un consumer futuro - la scelta piu'
  semplice e conservativa richiesta esplicitamente e' un solo valore che
  significa "non fidarti di CurrentProfile senza controllare i dettagli
  della transizione", con i DETTAGLI (quali proprieta', quale esito
  aggregato del piano) conservati in ProfileTransition, non codificati in
  altre varianti dell'enum.

  'Interrupted' NON e' un valore persistito di ProfileConsistency: e' la
  DIAGNOSI restituita da una funzione di sola lettura quando trova
  ProfileConsistency='TransitionInProgress' in una sessione che non l'ha
  scritta lei stessa. Tenerlo separato dal valore persistito evita di dover
  "inventare" una scrittura extra solo per rietichettare uno stato che,
  di fatto, e' ancora esattamente "una transizione non conclusa" - cambia
  solo l'interpretazione (interrotta vs. ancora in corso ora), non il dato.


  ═══════════════════════════════════════════════════════════════════════
  SCHEMA DI ProfileTransition (oggetto nello State Store, nullable)
  ═══════════════════════════════════════════════════════════════════════

    {
      "SourceProfile": "A",
      "TargetProfile": "B",
      "Status": "InProgress" | "Completed" | "Partial",
      "StartedAt": "2026-08-14T..Z",
      "CompletedAt": "2026-08-14T..Z" | null,
      "PlanOutcome": "Success" | "Partial" | "Failed" | "Blocked" | null,
      "FailureSummary": "testo breve" | null
    }

  Rimane l'ultimo tentativo di transizione (riuscito o no), non un elenco
  storico - la cronologia dettagliata, se servira', e' compito di
  ActionHistory in un task futuro, non di questo campo.


  ═══════════════════════════════════════════════════════════════════════
  POLITICA "UNKNOWN NOTO IN FASE DI PIANIFICAZIONE" (decisione richiesta)
  ═══════════════════════════════════════════════════════════════════════

  Adottata l'opzione conservativa esplicitamente suggerita: se il piano
  COMPLETO (tutti i domini coinvolti) contiene anche una sola riga con
  Action='Unknown' gia' in fase di pianificazione, l'INTERA transizione
  viene bloccata PRIMA di qualunque scrittura reale e prima ancora di
  persistere TransitionInProgress. Nessuna riga "sicura" viene eseguita a
  parte. Motivazione: eseguire selettivamente le righe sicure di una
  transizione che si sa gia' essere incompleta produrrebbe comunque un
  sistema che diverge da entrambi i profili dichiarati (lo stesso problema
  di fondo di un fallimento a meta') - meglio non iniziare affatto quando
  lo si puo' sapere in anticipo, piuttosto che iniziare e poi scoprire la
  stessa cosa a meta' esecuzione.
#>

Set-StrictMode -Version Latest

. (Join-Path $PSScriptRoot 'PlanExecutor.ps1')   # porta con se' RestoreEngine/AdoptionStore/VerifyEngine/StateStore
. (Join-Path $PSScriptRoot 'PolicyEngine.ps1')

$Script:WOU_TRANSITION_FAILURE_OUTCOMES = @('WriteFailed', 'VerifyMismatch', 'VerifyUnknown', 'PreconditionFailed')


# ─────────────────────────────────────────────────────────────────────────────
# PREFLIGHT
# ─────────────────────────────────────────────────────────────────────────────

function Test-WouTransitionPreflight {
    <#
      Controlli PRIMA di generare qualunque piano o toccare qualunque file:
        - state file valido
        - profilo target fra quelli noti al chiamante (KnownProfiles)
        - AdoptionSnapshot valida per OGNI dominio coinvolto (interpretazione
          conservativa: un dominio non ancora adottato correttamente non
          puo' partecipare a NESSUNA transizione, anche se questa
          transizione specifica non avrebbe usato la sua AdoptionSnapshot)
        - nessun'altra transizione gia' marcata InProgress

      Il profilo SORGENTE non e' un parametro fornito dal chiamante: viene
      sempre letto da CurrentProfile nello State Store, che e' l'unica
      fonte di verita' su "da dove si parte" (coerente con I4/§E: mai
      fidarsi di un'affermazione esterna su quale sia lo stato attuale).

      Non scrive mai nulla su disco.
    #>
    param(
        [Parameter(Mandatory = $true)][string]$StatePath,
        [Parameter(Mandatory = $true)][string]$AdoptionRoot,
        [Parameter(Mandatory = $true)][string]$TargetProfile,
        [Parameter(Mandatory = $true)][object[]]$DomainSpecs,
        [Parameter(Mandatory = $true)][string[]]$KnownProfiles
    )

    $result = [ordered]@{
        Passed        = $false
        Reason        = $null
        SourceProfile = $null
        StateObject   = $null
    }

    $stateRead = Get-WinOptState -Path $StatePath
    if ($stateRead.Status -ne 'Valid') {
        $result.Reason = "STATE_NOT_VALID:$($stateRead.Status)"
        return [PSCustomObject]$result
    }
    $result.StateObject = $stateRead.State

    if ($KnownProfiles -notcontains $TargetProfile) {
        $result.Reason = "UNKNOWN_TARGET_PROFILE:$TargetProfile"
        return [PSCustomObject]$result
    }

    $currentConsistency = $stateRead.State.ProfileConsistency
    if ($currentConsistency -eq 'TransitionInProgress') {
        $result.Reason = 'ANOTHER_TRANSITION_IN_PROGRESS'
        return [PSCustomObject]$result
    }

    foreach ($spec in $DomainSpecs) {
        $snap = Test-DomainAdoptionSnapshot -Root $AdoptionRoot -Domain $spec.Domain
        if ($snap.Status -ne 'Valid') {
            $result.Reason = "ADOPTION_SNAPSHOT_INVALID_FOR_DOMAIN:$($spec.Domain):$($snap.Reason)"
            return [PSCustomObject]$result
        }
    }

    $result.Passed = $true
    $result.SourceProfile = $stateRead.State.CurrentProfile
    return [PSCustomObject]$result
}


# ─────────────────────────────────────────────────────────────────────────────
# PERSISTENZA DEI METADATI DI TRANSIZIONE
# ─────────────────────────────────────────────────────────────────────────────

function Set-WouTransitionInProgress {
    <# Scritto PRIMA di qualunque scrittura reale sul sistema (fittizio). #>
    param(
        [Parameter(Mandatory = $true)][string]$StatePath,
        [Parameter(Mandatory = $true)][string]$SourceProfile,
        [Parameter(Mandatory = $true)][string]$TargetProfile
    )

    $read = Get-WinOptState -Path $StatePath
    if ($read.Status -ne 'Valid') {
        return [PSCustomObject]@{ Success = $false; Errors = @("STATE_NOT_VALID:$($read.Status)") }
    }

    $state = $read.State
    $state.ProfileConsistency = 'TransitionInProgress'
    $state.ProfileTransition = [PSCustomObject]@{
        SourceProfile  = $SourceProfile
        TargetProfile  = $TargetProfile
        Status         = 'InProgress'
        StartedAt      = (Get-Date).ToUniversalTime().ToString('o')
        CompletedAt    = $null
        PlanOutcome    = $null
        FailureSummary = $null
    }

    return Save-WinOptState -Path $StatePath -StateObject $state
}


function Set-WouTransitionCompleted {
    <# Unico punto dell'intero Core in cui CurrentProfile viene aggiornato. #>
    param(
        [Parameter(Mandatory = $true)][string]$StatePath,
        [Parameter(Mandatory = $true)][string]$SourceProfile,
        [Parameter(Mandatory = $true)][string]$TargetProfile,
        [Parameter(Mandatory = $true)][string]$PlanOutcome
    )

    $read = Get-WinOptState -Path $StatePath
    if ($read.Status -ne 'Valid') {
        return [PSCustomObject]@{ Success = $false; Errors = @("STATE_NOT_VALID:$($read.Status)") }
    }

    $state = $read.State
    $state.PreviousProfile = $SourceProfile
    $state.CurrentProfile  = $TargetProfile
    $state.ProfileConsistency = 'Consistent'
    $state.ProfileTransition = [PSCustomObject]@{
        SourceProfile  = $SourceProfile
        TargetProfile  = $TargetProfile
        Status         = 'Completed'
        StartedAt      = $state.ProfileTransition.StartedAt
        CompletedAt    = (Get-Date).ToUniversalTime().ToString('o')
        PlanOutcome    = $PlanOutcome
        FailureSummary = $null
    }

    return Save-WinOptState -Path $StatePath -StateObject $state
}


function Set-WouTransitionPartial {
    <# CurrentProfile NON viene toccato qui - resta quello che era. #>
    param(
        [Parameter(Mandatory = $true)][string]$StatePath,
        [Parameter(Mandatory = $true)][string]$SourceProfile,
        [Parameter(Mandatory = $true)][string]$TargetProfile,
        [Parameter(Mandatory = $true)][string]$PlanOutcome,
        [string]$FailureSummary = $null
    )

    $read = Get-WinOptState -Path $StatePath
    if ($read.Status -ne 'Valid') {
        return [PSCustomObject]@{ Success = $false; Errors = @("STATE_NOT_VALID:$($read.Status)") }
    }

    $state = $read.State
    # CurrentProfile e PreviousProfile: deliberatamente non modificati.
    $state.ProfileConsistency = 'Partial'
    $state.ProfileTransition = [PSCustomObject]@{
        SourceProfile  = $SourceProfile
        TargetProfile  = $TargetProfile
        Status         = 'Partial'
        StartedAt      = $state.ProfileTransition.StartedAt
        CompletedAt    = (Get-Date).ToUniversalTime().ToString('o')
        PlanOutcome    = $PlanOutcome
        FailureSummary = $FailureSummary
    }

    return Save-WinOptState -Path $StatePath -StateObject $state
}


# ─────────────────────────────────────────────────────────────────────────────
# DIAGNOSI DI UNA TRANSIZIONE INTERROTTA (sola lettura, nessun resume)
# ─────────────────────────────────────────────────────────────────────────────

function Test-WouTransitionCrashState {
    <#
      Da chiamare all'apertura di una sessione (concettualmente: prima che
      un futuro launcher permetta qualunque nuova azione). Non scrive mai
      nulla e non tenta alcun resume - riconosce soltanto la situazione.
    #>
    param([Parameter(Mandatory = $true)][string]$StatePath)

    $read = Get-WinOptState -Path $StatePath
    if ($read.Status -ne 'Valid') {
        return [PSCustomObject]@{ Status = 'StateNotValid'; Detail = $read.Status }
    }

    if ($read.State.ProfileConsistency -eq 'TransitionInProgress') {
        return [PSCustomObject]@{
            Status        = 'Interrupted'
            SourceProfile = $read.State.ProfileTransition.SourceProfile
            TargetProfile = $read.State.ProfileTransition.TargetProfile
            StartedAt     = $read.State.ProfileTransition.StartedAt
        }
    }

    return [PSCustomObject]@{ Status = 'NoInterruption' }
}


# ─────────────────────────────────────────────────────────────────────────────
# ORCHESTRAZIONE COMPLETA
# ─────────────────────────────────────────────────────────────────────────────

function Invoke-WouProfileTransition {
    <#
      Flusso: Preflight -> (blocco se Unknown gia' noto) -> persisti
      TransitionInProgress -> esegui il piano per ciascun dominio (Plan
      Executor, TASK 6) -> aggrega -> commit SOLO se l'intero esito
      aggregato e' Success.

      -DomainSpecs: array di hashtable/PSCustomObject, ciascuno con
        Domain, Schema (Desired State dichiarativo, TASK 5), Reader
        (contratto strutturato di VerifyEngine), Writer.
    #>
    param(
        [Parameter(Mandatory = $true)][string]$StatePath,
        [Parameter(Mandatory = $true)][string]$AdoptionRoot,
        [Parameter(Mandatory = $true)][string]$TargetProfile,
        [Parameter(Mandatory = $true)][object[]]$DomainSpecs,
        [Parameter(Mandatory = $true)][string[]]$KnownProfiles
    )

    $preflight = Test-WouTransitionPreflight -StatePath $StatePath -AdoptionRoot $AdoptionRoot `
                     -TargetProfile $TargetProfile -DomainSpecs $DomainSpecs -KnownProfiles $KnownProfiles

    if (-not $preflight.Passed) {
        return [PSCustomObject]@{
            TransitionOutcome = 'Blocked'
            Reason            = "PREFLIGHT_FAILED:$($preflight.Reason)"
            SourceProfile     = $preflight.SourceProfile
            TargetProfile     = $TargetProfile
            PlanOutcome       = $null
            Rows              = @()
        }
    }

    $sourceProfile = $preflight.SourceProfile

    # Genera il piano per ciascun dominio - SOLA LETTURA, nessuna scrittura
    # ancora, nemmeno dei metadati di transizione.
    $domainPlans = @{}
    $allPlannedRows = New-Object System.Collections.Generic.List[object]
    foreach ($spec in $DomainSpecs) {
        $plan = New-DomainPolicyPlan -Domain $spec.Domain -DesiredStateSchema $spec.Schema `
                    -SourceProfile $sourceProfile -TargetProfile $TargetProfile `
                    -Reader $spec.Reader -AdoptionRoot $AdoptionRoot
        # TASK 20I - hook OPZIONALE e GENERICO: se il DomainSpec fornisce
        # un RowOrderer (scriptblock), viene applicato al piano di QUESTO
        # dominio prima di memorizzarlo/eseguirlo - Core non sa ne' deve
        # sapere COSA fa il riordino o PERCHE' (nessuna conoscenza di
        # "servizi"/"WSearch" introdotta qui). Un DomainSpec che non
        # fornisce RowOrderer (la stragrande maggioranza) non cambia
        # comportamento in alcun modo.
        if ($spec.PSObject.Properties.Name -contains 'RowOrderer' -and $spec.RowOrderer) {
            $plan = @(& $spec.RowOrderer $plan)
        }
        $domainPlans[$spec.Domain] = $plan
        foreach ($row in $plan) { $allPlannedRows.Add($row) }
    }

    # Politica conservativa: Unknown gia' noto in pianificazione blocca
    # TUTTO prima di qualunque scrittura (vedi nota di decisione in testa
    # al file).
    $unknownAtPlanning = @($allPlannedRows | Where-Object { $_.Action -eq 'Unknown' })
    if ($unknownAtPlanning.Count -gt 0) {
        return [PSCustomObject]@{
            TransitionOutcome = 'Blocked'
            Reason            = 'PLAN_CONTAINS_UNKNOWN_ROWS'
            SourceProfile     = $sourceProfile
            TargetProfile     = $TargetProfile
            PlanOutcome       = $null
            Rows              = @($allPlannedRows.ToArray())
        }
    }

    # Da qui in poi si scrive per davvero (sul sistema fittizio) - prima
    # di tutto, persisti che una transizione e' iniziata.
    $inProgressSave = Set-WouTransitionInProgress -StatePath $StatePath -SourceProfile $sourceProfile -TargetProfile $TargetProfile
    if (-not $inProgressSave.Success) {
        return [PSCustomObject]@{
            TransitionOutcome = 'Blocked'
            Reason            = "STATE_PERSIST_FAILED:$($inProgressSave.Errors -join '; ')"
            SourceProfile     = $sourceProfile
            TargetProfile     = $TargetProfile
            PlanOutcome       = $null
            Rows              = @($allPlannedRows.ToArray())
        }
    }

    # Esecuzione per dominio (Writer/Reader distinti per dominio - Plan
    # Executor del TASK 6 non e' modificato, viene invocato una volta per
    # dominio con il proprio piano e la propria coppia Writer/Reader).
    $combinedRows = New-Object System.Collections.Generic.List[object]
    foreach ($spec in $DomainSpecs) {
        $plan = $domainPlans[$spec.Domain]
        $execResult = Invoke-WouPlanExecution -Plan $plan -Writer $spec.Writer -Reader $spec.Reader -AdoptionRoot $AdoptionRoot
        foreach ($row in $execResult.Rows) { $combinedRows.Add($row) }
    }

    $nFail    = @($combinedRows | Where-Object { $Script:WOU_TRANSITION_FAILURE_OUTCOMES -contains $_.ExecutionOutcome }).Count
    $nBlocked = @($combinedRows | Where-Object { $_.ExecutionOutcome -eq 'Blocked' }).Count
    $nSuccess = @($combinedRows | Where-Object { @('NoOp', 'Applied', 'Restored') -contains $_.ExecutionOutcome }).Count

    if ($nFail -eq 0 -and $nBlocked -eq 0) {
        $overallPlanOutcome = 'Success'
    } elseif ($nFail -eq 0 -and $nBlocked -gt 0) {
        $overallPlanOutcome = 'Blocked'
    } elseif ($nFail -gt 0 -and $nSuccess -gt 0) {
        $overallPlanOutcome = 'Partial'
    } else {
        $overallPlanOutcome = 'Failed'
    }

    if ($overallPlanOutcome -eq 'Success') {
        $commit = Set-WouTransitionCompleted -StatePath $StatePath -SourceProfile $sourceProfile -TargetProfile $TargetProfile -PlanOutcome $overallPlanOutcome
        $transitionOutcome = if ($commit.Success) { 'Committed' } else { 'CommitFailed' }
    } else {
        $failingRows = @($combinedRows | Where-Object { $Script:WOU_TRANSITION_FAILURE_OUTCOMES -contains $_.ExecutionOutcome -or $_.ExecutionOutcome -eq 'Blocked' })
        $summary = ($failingRows | ForEach-Object { "$($_.Domain).$($_.Property):$($_.ExecutionOutcome)" }) -join '; '
        Set-WouTransitionPartial -StatePath $StatePath -SourceProfile $sourceProfile -TargetProfile $TargetProfile `
            -PlanOutcome $overallPlanOutcome -FailureSummary $summary | Out-Null
        $transitionOutcome = 'NotCommitted'
    }

    return [PSCustomObject]@{
        TransitionOutcome = $transitionOutcome
        Reason            = $null
        SourceProfile     = $sourceProfile
        TargetProfile     = $TargetProfile
        PlanOutcome       = $overallPlanOutcome
        Rows              = @($combinedRows.ToArray())
    }
}
