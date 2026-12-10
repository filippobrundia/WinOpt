#Requires -Version 5.1
<#
  WinOpt Unificata - Core\PlanExecutor.ps1
  TASK 6 - Plan Executor / esecuzione controllata del piano

  Fonte normativa: Specifica Architetturale WinOpt Unificata v2.2 (FREEZE);
  output del Policy Engine (TASK 5); I8, I20, I21.

  SCOPE DI QUESTO FILE (e solo questo):
    - esegue un piano gia' prodotto dal Policy Engine (TASK 5), riga per
      riga, usando ESCLUSIVAMENTE le primitive gia' validate:
        NoOp            -> nessuna scrittura, registra solo l'esito
        ApplyDesired    -> Writer del dominio + Invoke-DomainPropertyVerify
                            (Core\VerifyEngine.ps1) per la conferma
        RestoreAdoption -> Restore-DomainAdoptionProperty
                            (Core\RestoreEngine.ps1), NON reimplementata
        Unknown         -> nessuna scrittura, resta Blocked
    - produce un risultato strutturato per riga e un esito complessivo del
      piano (Success/Partial/Failed/Blocked)
    - NON ricalcola mai il delta: legge Action/DesiredValue/ComparisonType
      cosi' come li ha decisi il Policy Engine, non li rivaluta

  RESPONSABILITA' NETTE (vedi richiesta esplicita "mantieni nette queste
  responsabilita'"):
      Policy Engine  -> DECIDE cosa andrebbe fatto (TASK 5, invariato qui)
      Plan Executor  -> ESEGUE quel piano (questo file)
      Verify Engine  -> VERIFICA il risultato di una scrittura (TASK 4,
                         richiamato qui, non duplicato)
      Restore Engine -> RIPRISTINA da AdoptionSnapshot (TASK 3, richiamato
                         qui per le righe RestoreAdoption, non duplicato)

  ESPLICITAMENTE FUORI SCOPE (vedi risposta accompagnatoria):
    - aggiornamento di CurrentProfile/PreviousProfile nello State Store
    - rollback automatico dell'intero piano in caso di fallimento parziale
    - un vero Profile Transition orchestrator (che un domani decidera' cosa
      fare del risultato di questo executor - qui ci si ferma al risultato
      strutturato)
    - dipendenze/ordinamento fra righe di piano, workflow engine
    - scrittura in ActionHistory (vedi nota nella risposta accompagnatoria
      sul perche' non e' stata inclusa qui)
    - profili reali, servizi/registro reali, Full Rollback, importer
      legacy, 01_BASELINE, HardwareDetect


  ═══════════════════════════════════════════════════════════════════════
  SEMANTICA DEGLI ESITI
  ═══════════════════════════════════════════════════════════════════════

  ExecutionOutcome per riga (vocabolario unico, condiviso fra ApplyDesired
  e RestoreAdoption cosi' un consumer futuro non deve conoscere quale
  motore ha prodotto la riga per interpretarne l'esito):

    NoOp               - nessuna azione necessaria, nessuna scrittura
    Applied            - ApplyDesired riuscito, confermato da Verify=Match
    Restored           - RestoreAdoption riuscito, confermato da RestoreEngine
    WriteFailed        - il Writer ha lanciato un'eccezione (nessuna verifica
                          possibile: non si e' mai arrivati a scrivere nulla
                          di osservabile)
    VerifyMismatch     - il Writer non ha lanciato eccezioni ma il valore
                          reale dopo la scrittura non corrisponde a quello
                          atteso - MAI dichiarato successo
    VerifyUnknown      - la scrittura non ha lanciato eccezioni ma non e'
                          stato possibile determinare lo stato reale dopo
                          la scrittura (Reader in errore) - MAI FAIL, MAI OK
    PreconditionFailed - una precondizione necessaria per l'azione non era
                          soddisfatta AL MOMENTO DELL'ESECUZIONE (tipicamente
                          per RestoreAdoption: la AdoptionSnapshot risultava
                          valida quando il Policy Engine ha pianificato
                          l'azione, ma non lo e' piu' ora - vedi test
                          dedicato). Distinto da 'Blocked': qui si e'
                          TENTATO qualcosa e si e' scoperto un problema,
                          non si e' rifiutato di provare fin dall'inizio.
    Blocked            - la riga di piano era gia' 'Unknown' (il Policy
                          Engine non sapeva decidere): nessun tentativo di
                          scrittura viene fatto, per costruzione

  Esito complessivo del piano (PlanOutcome), calcolato per precedenza:
    1) nessun fallimento (WriteFailed/VerifyMismatch/VerifyUnknown/
       PreconditionFailed) e nessun Blocked           -> Success
    2) nessun fallimento ma almeno un Blocked          -> Blocked
    3) almeno un fallimento E almeno un esito riuscito
       (NoOp/Applied/Restored)                         -> Partial
    4) almeno un fallimento e NESSUN esito riuscito     -> Failed

  Questa e' la semantica "piu' semplice e conservativa" richiesta: nessun
  rollback automatico, nessuna interruzione anticipata del piano - ogni
  riga viene comunque eseguita ed registrata, l'aggregazione avviene solo
  alla fine, in sola lettura del risultato per-riga.
#>

Set-StrictMode -Version Latest

. (Join-Path $PSScriptRoot 'RestoreEngine.ps1')   # porta con se' AdoptionStore.ps1 e VerifyEngine.ps1

$Script:WOU_EXEC_SUCCESS_OUTCOMES = @('NoOp', 'Applied', 'Restored', 'NotApplicable')
$Script:WOU_EXEC_FAILURE_OUTCOMES = @('WriteFailed', 'VerifyMismatch', 'VerifyUnknown', 'PreconditionFailed')


function ConvertTo-WouBareReaderAdapter {
    <#
      RestoreEngine (TASK 3) usa un Reader "a valore nudo" (& $Reader
      $Property -> valore); il Plan Executor riceve invece un Reader
      strutturato (contratto di VerifyEngine/TASK 4: {Status; Value;
      ErrorMessage}), perche' e' quello che serve per ApplyDesired. Per
      poter chiamare Restore-DomainAdoptionProperty SENZA reimplementarne
      la logica, questo adattatore avvolge il Reader strutturato in un
      Reader a valore nudo equivalente - nessuna duplicazione, solo
      traduzione di contratto.
    #>
    param([Parameter(Mandatory = $true)][scriptblock]$StructuredReader)

    return {
        param($Property)
        $r = & $StructuredReader $Property
        if ($null -eq $r -or (@($r.PSObject.Properties | ForEach-Object { $_.Name }) -notcontains 'Status')) { return $null }
        if ($r.Status -eq 'Found') { return $r.Value }
        if ($r.Status -eq 'NotFound') {
            # BUG TROVATO NEL TASK 9, usando un vero dominio Registry: senza
            # questo ramo, uno Status='NotFound' (proprieta' realmente
            # assente) veniva collassato a $null - perdendo la distinzione
            # fra "assente" e "presente e vale null" appena introdotta in
            # VerifyEngine.ps1 (marcatore NotPresent). Una RestoreAdoption
            # verso una proprieta' originariamente assente falliva quindi
            # con un falso VerifyMismatch anche quando il Writer aveva
            # eliminato correttamente il valore reale. New-WouNotPresentMarker
            # e' gia' disponibile qui: PlanExecutor.ps1 dot-sorge
            # RestoreEngine.ps1, che a sua volta dot-sorge VerifyEngine.ps1.
            return (New-WouNotPresentMarker)
        }
        if ($r.Status -eq 'NotApplicable') {
            # TASK 11: stesso trattamento di NotFound, ai fini del restore -
            # se l'entita' sottostante non esiste (es. un servizio non
            # installato), "ripristinare" verso di essa e' equivalente a
            # ripristinare verso l'assenza. RestoreEngine non ha bisogno di
            # sapere SE l'assenza sia dovuta a "valore mai impostato" o a
            # "l'intera entita' non esiste" - per il confronto di restore,
            # il marcatore NotPresent rappresenta correttamente entrambi.
            return (New-WouNotPresentMarker)
        }
        return $null
    }.GetNewClosure()
}


function Invoke-WouPlanRow {
    <#
      Esegue UNA riga di piano, secondo PlannedAction. Non ricalcola mai il
      delta: usa Action/DesiredValue/ComparisonType esattamente come
      decisi dal Policy Engine.
    #>
    param(
        [Parameter(Mandatory = $true)]$PlanRow,
        [Parameter(Mandatory = $true)][scriptblock]$Writer,
        [Parameter(Mandatory = $true)][scriptblock]$Reader,
        [Parameter(Mandatory = $true)][string]$AdoptionRoot
    )

    $result = [ordered]@{
        Domain           = $PlanRow.Domain
        Property         = $PlanRow.Property
        PlannedAction    = $PlanRow.Action
        ExecutionOutcome = $null
        PreviousValue    = $PlanRow.CurrentValue
        TargetValue      = $PlanRow.DesiredValue
        ActualValue      = $null
        VerifyOutcome    = $null
        Reason           = $null
    }

    switch ($PlanRow.Action) {

        # ── NoOp: nessuna scrittura, per costruzione ────────────────────────
        'NoOp' {
            $result.ExecutionOutcome = 'NoOp'
            $result.ActualValue      = $PlanRow.CurrentValue
            $result.Reason           = 'NOOP_NO_ACTION_TAKEN'
            return [PSCustomObject]$result
        }

        # ── Unknown: nessuna scrittura, resta esplicitamente bloccato ───────
        'Unknown' {
            $result.ExecutionOutcome = 'Blocked'
            $result.Reason           = "PLAN_UNKNOWN:$($PlanRow.Reason)"
            return [PSCustomObject]$result
        }

        # ── NotApplicable (TASK 11): nessuna scrittura, l'entita' sottostante
        #    non esiste su questa macchina - distinto da Blocked (che indica
        #    un'incertezza) e da un fallimento: e' un fatto strutturale
        #    riconosciuto e accettato, non un problema da segnalare come tale.
        'NotApplicable' {
            $result.ExecutionOutcome = 'NotApplicable'
            $result.Reason           = "PLAN_NOT_APPLICABLE:$($PlanRow.Reason)"
            return [PSCustomObject]$result
        }

        # ── ApplyDesired: Writer + Invoke-DomainPropertyVerify ──────────────
        'ApplyDesired' {
            try {
                & $Writer $PlanRow.Property $PlanRow.DesiredValue
            } catch {
                $result.ExecutionOutcome = 'WriteFailed'
                $result.Reason           = "WRITER_FAILED:$($_.Exception.Message)"
                return [PSCustomObject]$result
            }

            $cmpType = if ((@($PlanRow.PSObject.Properties | ForEach-Object { $_.Name }) -contains 'ComparisonType') -and $PlanRow.ComparisonType) {
                $PlanRow.ComparisonType
            } else {
                'Exact'
            }

            # Nessuna eccezione != successo (requisito esplicito): il
            # risultato dipende SEMPRE da questa rilettura, mai dalla sola
            # assenza di errori nella scrittura.
            $verify = Invoke-DomainPropertyVerify -Domain $PlanRow.Domain -Property $PlanRow.Property `
                          -ExpectedValue $PlanRow.DesiredValue -Reader $Reader -ComparisonType $cmpType

            $result.ActualValue   = $verify.ActualValue
            $result.VerifyOutcome = $verify.Outcome

            switch ($verify.Outcome) {
                'Match'    { $result.ExecutionOutcome = 'Applied';       $result.Reason = "APPLY_VERIFIED:$($verify.Reason)" }
                'Mismatch' { $result.ExecutionOutcome = 'VerifyMismatch';$result.Reason = "APPLY_VERIFY_MISMATCH:$($verify.Reason)" }
                'Unknown'  { $result.ExecutionOutcome = 'VerifyUnknown'; $result.Reason = "APPLY_VERIFY_UNKNOWN:$($verify.Reason)" }
                default    { $result.ExecutionOutcome = 'VerifyUnknown'; $result.Reason = "APPLY_VERIFY_UNEXPECTED:$($verify.Outcome)" }
            }
            return [PSCustomObject]$result
        }

        # ── RestoreAdoption: delega interamente a RestoreEngine ─────────────
        'RestoreAdoption' {
            $bareReader = ConvertTo-WouBareReaderAdapter -StructuredReader $Reader
            $cmpType = if ((@($PlanRow.PSObject.Properties | ForEach-Object { $_.Name }) -contains 'ComparisonType') -and $PlanRow.ComparisonType) {
                $PlanRow.ComparisonType
            } else {
                'Exact'
            }

            $restore = Restore-DomainAdoptionProperty -Root $AdoptionRoot -Domain $PlanRow.Domain `
                           -PropertyName $PlanRow.Property -Writer $Writer -Reader $bareReader -ComparisonType $cmpType

            $result.PreviousValue = $restore.PreviousValue
            $result.ActualValue   = $restore.VerifiedValue
            $result.TargetValue   = $restore.RestoredValue
            if ($null -ne $restore.VerifiedMatch) {
                $result.VerifyOutcome = if ($restore.VerifiedMatch) { 'Match' } else { 'Mismatch' }
            }

            switch ($restore.Result) {
                'Restored'         { $result.ExecutionOutcome = 'Restored';           $result.Reason = 'RESTORE_ADOPTION_SUCCEEDED' }
                'VerifyMismatch'   { $result.ExecutionOutcome = 'VerifyMismatch';      $result.Reason = "RESTORE_VERIFY_MISMATCH:$($restore.Reason)" }
                'WriteFailed'      { $result.ExecutionOutcome = 'WriteFailed';         $result.Reason = "RESTORE_WRITE_FAILED:$($restore.Errors -join '; ')" }
                'VerifyReadFailed' { $result.ExecutionOutcome = 'VerifyUnknown';       $result.Reason = "RESTORE_VERIFY_READ_FAILED:$($restore.Errors -join '; ')" }
                'PropertyNotFoundInSnapshot' { $result.ExecutionOutcome = 'PreconditionFailed'; $result.Reason = "RESTORE_PRECONDITION_FAILED:$($restore.Reason)" }
                'SnapshotInvalid'  { $result.ExecutionOutcome = 'PreconditionFailed';  $result.Reason = "RESTORE_PRECONDITION_FAILED:$($restore.Reason)" }
                default            { $result.ExecutionOutcome = 'PreconditionFailed';  $result.Reason = "RESTORE_UNEXPECTED_RESULT:$($restore.Result)" }
            }
            return [PSCustomObject]$result
        }

        default {
            $result.ExecutionOutcome = 'Blocked'
            $result.Reason           = "UNRECOGNIZED_PLANNED_ACTION:$($PlanRow.Action)"
            return [PSCustomObject]$result
        }
    }
}


function Invoke-WouPlanExecution {
    <#
      Esegue un piano completo (array di righe prodotte dal Policy Engine,
      TASK 5), riga per riga, e produce il risultato aggregato.

      Nessun rollback automatico: ogni riga viene eseguita ed registrata
      indipendentemente dall'esito delle altre (semantica "piu' semplice e
      conservativa" richiesta esplicitamente per questa fase).
    #>
    param(
        [Parameter(Mandatory = $true)][object[]]$Plan,
        [Parameter(Mandatory = $true)][scriptblock]$Writer,
        [Parameter(Mandatory = $true)][scriptblock]$Reader,
        [string]$AdoptionRoot = (Get-WinOptAdoptionDefaultRoot)
    )

    $rows = New-Object System.Collections.Generic.List[object]
    foreach ($planRow in $Plan) {
        $rows.Add( (Invoke-WouPlanRow -PlanRow $planRow -Writer $Writer -Reader $Reader -AdoptionRoot $AdoptionRoot) )
    }

    $nSuccess = @($rows | Where-Object { $Script:WOU_EXEC_SUCCESS_OUTCOMES -contains $_.ExecutionOutcome }).Count
    $nFailed  = @($rows | Where-Object { $Script:WOU_EXEC_FAILURE_OUTCOMES -contains $_.ExecutionOutcome }).Count
    $nBlocked = @($rows | Where-Object { $_.ExecutionOutcome -eq 'Blocked' }).Count
    $nNotApplicable = @($rows | Where-Object { $_.ExecutionOutcome -eq 'NotApplicable' }).Count

    if ($nFailed -eq 0 -and $nBlocked -eq 0) {
        $planOutcome = 'Success'
    } elseif ($nFailed -eq 0 -and $nBlocked -gt 0) {
        $planOutcome = 'Blocked'
    } elseif ($nFailed -gt 0 -and $nSuccess -gt 0) {
        $planOutcome = 'Partial'
    } else {
        $planOutcome = 'Failed'
    }

    # BUG TROVATO IN TEST: "@($rows).Count" (wrapping diretto di un
    # System.Collections.Generic.List[object] nell'operatore array-
    # subexpression) genera un errore non terminante "Argument types do not
    # match" in questo ambiente PowerShell - un problema noto/ambiguo di
    # interazione fra l'operatore @() e IList generici in certe versioni.
    # "$rows.Count" (proprieta' nativa della List) e "@($rows | Where-Object
    # {...}).Count" (dove @() avvolge l'OUTPUT della pipeline, gia' un array
    # normale, non la List stessa) sono entrambi sicuri e usati sotto.
    return [PSCustomObject]@{
        PlanOutcome = $planOutcome
        Rows        = @($rows.ToArray())
        Counts      = [PSCustomObject]@{
            Total         = $rows.Count
            Success       = $nSuccess
            Failed        = $nFailed
            Blocked       = $nBlocked
            NotApplicable = $nNotApplicable
        }
    }
}
