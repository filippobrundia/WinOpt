#Requires -Version 5.1
<#
  WinOpt Unificata - Core\RestoreEngine.ps1
  TASK 3 - Ripristino granulare da AdoptionSnapshot

  Fonte normativa: Specifica Architetturale WinOpt Unificata v2.2 (FREEZE),
  §D ("un backup si legge tutte le volte che serve"), I19, I20, I21.

  SCOPE DI QUESTO FILE (e solo questo):
    - legge una proprieta' specifica dalla AdoptionSnapshot di un dominio
    - valida snapshot/marker/hash PRIMA di usare qualunque valore (riusa
      Test-DomainAdoptionSnapshot del TASK 2 - nessuna logica di validazione
      duplicata)
    - ripristina SOLO quella proprieta', tramite un Writer fornito dal
      chiamante (Core non sa e non deve sapere come si scrive davvero su un
      dominio reale - vedi decisioni)
    - non inventa mai un valore se la proprieta' non e' nello snapshot
    - fallisce in modo esplicito se la snapshot non e' valida
    - produce un risultato strutturato pensato per essere riusato sia dal
      futuro Full Rollback sia dalla futura transizione Managed->Unmanaged
      (I20/I21) - questo file non implementa ne' l'uno ne' l'altro
    - verifica il risultato leggendo di nuovo il valore reale (tramite un
      Reader fornito dal chiamante) invece di fidarsi della sola assenza di
      eccezioni durante la scrittura - questo E' il punto di aggancio per
      il futuro Verify generico (TASK successivo), non il Verify stesso:
      qui la verifica e' scoped a un singolo valore appena scritto, non a un
      confronto Desired-vs-Current profile-aware

  ESPLICITAMENTE FUORI SCOPE (vedi risposta accompagnatoria):
    - Profile Engine, transizioni Managed/Unmanaged complete
    - Apply reale, Full Rollback orchestrato su un intero dominio
    - Verify generico (questo file prepara solo l'aggancio, non lo generalizza)
    - Importer legacy
    - Qualunque modifica reale a 01_BASELINE o a Windows

  DECISIONE DI DESIGN CENTRALE: Writer e Reader sono forniti dal chiamante.
  Esattamente come Invoke-DomainAdoptionCapture (TASK 2) non sa come si
  raccolgono le proprieta' di un dominio reale, questo file non sa come si
  SCRIVE o si LEGGE una proprieta' reale (registro, servizio, file di
  configurazione, ecc.). Questo mantiene il motore di ripristino riusabile
  da qualunque futuro dominio, e permette di testarlo qui con un dominio
  fittizio (Writer/Reader che operano su un semplice hashtable in memoria)
  senza toccare mai Windows.
#>

Set-StrictMode -Version Latest

. (Join-Path $PSScriptRoot 'AdoptionStore.ps1')
. (Join-Path $PSScriptRoot 'VerifyEngine.ps1')


function Restore-DomainAdoptionProperty {
    <#
      Ripristina UNA SOLA proprieta' di un dominio al valore registrato
      nella sua AdoptionSnapshot.

      TASK 4 - AGGIORNAMENTO: il confronto fra valore atteso e valore
      verificato non usa piu' un confronto provvisorio a stringa - usa
      Compare-WouValues (Core\VerifyEngine.ps1), la stessa primitiva pura
      usata dal Verify Engine generico. Nessuna logica di confronto
      duplicata fra i due file. Il nuovo parametro -ComparisonType (default
      'Exact', identico al comportamento precedente per tutti i casi gia'
      testati nel TASK 3) permette a un chiamante di dichiarare una
      semantica diversa quando la proprieta' lo richiede (es. 'Numeric' per
      valori che possono arrivare con tipi CLR diversi da quelli catturati
      nello snapshot).

      Parametri:
        -Root, -Domain, -PropertyName : identificano cosa ripristinare
        -Writer : scriptblock invocato come "& $Writer $PropertyName $Value"
                  - esegue la scrittura reale (per i test: su un hashtable
                  fittizio, mai su Windows). Puo' lanciare un'eccezione per
                  segnalare un fallimento di scrittura.
        -Reader : scriptblock invocato come "& $Reader $PropertyName" -
                  ritorna il valore CORRENTE reale di quella proprieta'.
                  Usato sia per registrare il valore precedente (diagnostica/
                  storico) sia, DOPO la scrittura, per confermare che il
                  valore sia davvero cambiato come atteso (requisito
                  esplicito: non basta l'assenza di eccezioni). NOTA: questo
                  e' il contratto "a valore nudo" del TASK 3, INVARIATO -
                  vedi Core\VerifyEngine.ps1 per il perche' Invoke-
                  DomainPropertyVerify ne usa uno diverso, piu' ricco.
        -ComparisonType : 'Exact' (default) | 'Numeric' | 'Boolean' |
                  'CaseInsensitiveString' - vedi Core\VerifyEngine.ps1 per
                  la semantica esatta di ciascuno.

      Valori possibili di Result:
        'Restored'                 - successo, verificato per rilettura
        'VerifyMismatch'           - il Writer non ha lanciato eccezioni ma
                                      la rilettura post-scrittura non
                                      corrisponde al valore atteso
        'WriteFailed'               - il Writer ha lanciato un'eccezione
        'VerifyReadFailed'          - il Reader ha lanciato un'eccezione
                                       DOPO la scrittura (esito incerto: la
                                       scrittura potrebbe essere riuscita ma
                                       non e' stato possibile confermarlo)
        'PropertyNotFoundInSnapshot'- la proprieta' non esiste nello
                                       snapshot: nessun valore inventato,
                                       Writer MAI invocato
        'SnapshotInvalid'           - snapshot/marker/hash non validi:
                                       Writer MAI invocato

      Il campo Errors e' sempre un array (eventualmente vuoto), mai $null,
      per coerenza con la convenzione gia' stabilita nei TASK precedenti.
    #>
    param(
        [Parameter(Mandatory = $true)][string]$Root,
        [Parameter(Mandatory = $true)][string]$Domain,
        [Parameter(Mandatory = $true)][string]$PropertyName,
        [Parameter(Mandatory = $true)][scriptblock]$Writer,
        [Parameter(Mandatory = $true)][scriptblock]$Reader,
        [ValidateSet('Exact', 'Numeric', 'Boolean', 'CaseInsensitiveString', 'DWord')]
        [string]$ComparisonType = 'Exact'
    )

    $result = [ordered]@{
        Domain          = $Domain
        PropertyName    = $PropertyName
        Result          = 'SnapshotInvalid'   # default prudente: finche' non
                                               # dimostrato il contrario, il
                                               # ripristino NON e' riuscito
        Reason          = $null
        SnapshotStatus  = $null
        PropertyExisted = $null
        RestoredValue   = $null
        PreviousValue   = $null
        VerifiedValue   = $null
        VerifiedMatch   = $null
        AttemptedAt     = $null
        CompletedAt     = $null
        Errors          = @()
    }

    # ── 1) Valida snapshot/marker/hash PRIMA di usare qualunque valore ─────
    $snapshot = Test-DomainAdoptionSnapshot -Root $Root -Domain $Domain
    $result.SnapshotStatus = $snapshot.Status

    if ($snapshot.Status -ne 'Valid') {
        $result.Result = 'SnapshotInvalid'
        $result.Reason = $snapshot.Reason
        $result.Errors = @("SNAPSHOT_INVALID:$($snapshot.Reason)")
        return [PSCustomObject]$result
    }

    # ── 2) La proprieta' deve esistere nello snapshot - mai inventata ──────
    $propsNode = $snapshot.BackupDocument.Properties
    $existingNames = @()
    if ($null -ne $propsNode) {
        $existingNames = @($propsNode.PSObject.Properties | ForEach-Object { $_.Name })
    }

    if ($existingNames -notcontains $PropertyName) {
        $result.Result          = 'PropertyNotFoundInSnapshot'
        $result.PropertyExisted = $false
        $result.Reason          = 'PROPERTY_NOT_IN_SNAPSHOT'
        $result.Errors          = @('PROPERTY_NOT_IN_SNAPSHOT')
        return [PSCustomObject]$result
    }

    $result.PropertyExisted = $true
    $valueToRestore = $propsNode.$PropertyName
    $result.RestoredValue = $valueToRestore

    $result.AttemptedAt = (Get-Date).ToUniversalTime().ToString('o')

    # ── 3) Lettura del valore corrente PRIMA della scrittura (diagnostica) ─
    #      Best-effort: un fallimento qui non blocca il tentativo di
    #      ripristino (potrebbe essere la primissima volta che la proprieta'
    #      viene letta), ma viene comunque registrato negli errori.
    try {
        $result.PreviousValue = & $Reader $PropertyName
    } catch {
        $result.Errors += "PRE_READ_FAILED:$($_.Exception.Message)"
    }

    # ── 4) Scrittura tramite il Writer fornito dal chiamante ───────────────
    try {
        & $Writer $PropertyName $valueToRestore
    } catch {
        $result.Result      = 'WriteFailed'
        $result.Reason      = 'WRITER_THREW'
        $result.Errors     += "WRITER_FAILED:$($_.Exception.Message)"
        $result.CompletedAt = (Get-Date).ToUniversalTime().ToString('o')
        return [PSCustomObject]$result
    }

    # ── 5) Verifica per rilettura - MAI fidarsi della sola assenza di
    #      eccezioni (requisito esplicito del TASK 3) ──────────────────────
    $verifiedValue = $null
    try {
        $verifiedValue = & $Reader $PropertyName
    } catch {
        $result.Result      = 'VerifyReadFailed'
        $result.Reason      = 'READER_THREW_POST_WRITE'
        $result.Errors     += "VERIFY_READ_FAILED:$($_.Exception.Message)"
        $result.CompletedAt = (Get-Date).ToUniversalTime().ToString('o')
        return [PSCustomObject]$result
    }

    $result.VerifiedValue = $verifiedValue
    $cmp = Compare-WouValues -Expected $valueToRestore -Actual $verifiedValue -ComparisonType $ComparisonType
    $match = ($cmp.Outcome -eq 'Match')
    $result.VerifiedMatch = $match
    $result.CompletedAt   = (Get-Date).ToUniversalTime().ToString('o')

    if ($match) {
        $result.Result = 'Restored'
    } else {
        $result.Result  = 'VerifyMismatch'
        $result.Reason  = $cmp.Reason
        $result.Errors += "VALUE_MISMATCH_AFTER_WRITE:$($cmp.Reason)"
    }

    return [PSCustomObject]$result
}
