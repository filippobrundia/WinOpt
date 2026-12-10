#Requires -Version 5.1
<#
  WinOpt Unificata - Core\PolicyEngine.ps1
  TASK 5 - Policy Engine / Current -> Desired Delta

  Fonte normativa: Specifica Architetturale WinOpt Unificata v2.2 (FREEZE),
  §E (Profile Engine), matrice Managed/Unmanaged (I15/I18/I20/I21), I22.

  SCOPE DI QUESTO FILE (e solo questo):
    - dati un Desired State dichiarativo per-profilo, un profilo sorgente,
      un profilo destinazione e un Reader del Current State reale, produce
      un PIANO strutturato (una decisione per proprieta'), SENZA eseguire
      alcuna azione
    - implementa esattamente la matrice Managed/Unmanaged congelata:
          Managed   -> Managed   : NoOp se Current==Desired, altrimenti ApplyDesired
          Managed   -> Unmanaged : RestoreAdoption (incondizionato)
          Unmanaged -> Managed   : NoOp se Current==Desired, altrimenti ApplyDesired
          Unmanaged -> Unmanaged : NoOp
    - il confronto Current-vs-Desired riusa Invoke-DomainPropertyVerify
      (Core\VerifyEngine.ps1) - nessuna logica di confronto duplicata
    - il Current State e' SEMPRE letto realmente tramite Reader, mai
      assunto da AppliedModules/PreviousProfile o da qualunque altro
      metadato su "cosa WinOpt pensa di aver applicato" - quei metadati,
      se in futuro esisteranno in questo Core, sono NOTE STORICHE, non
      fonte di verita' per il calcolo del delta (vedi Specifica v2.2 §E:
      "il Policy Engine deve sempre confrontare Desired State contro una
      lettura fresca del Current State reale, mai contro il proprio log")
    - UNKNOWN != FAIL: se il Current non e' determinabile, l'azione
      pianificata per quella proprieta' e' esplicitamente 'Unknown', mai
      un delta inventato
    - TASK 11: quando il Reader del dominio dichiara Status='NotApplicable'
      (l'entita' sottostante, es. un servizio Windows, non esiste affatto
      su questa macchina - vedi Core\VerifyEngine.ps1), le celle Managed->
      Managed e Unmanaged->Managed producono Action='NotApplicable' invece
      di ApplyDesired: non e' un delta da applicare ne' un'incertezza da
      segnalare come Unknown, e' un fatto strutturale della macchina.
      Attiva un valore di Action gia' previsto nell'enum ma mai prodotto
      da alcun percorso di codice fino a questo TASK.

  ESPLICITAMENTE FUORI SCOPE (vedi risposta accompagnatoria):
    - esecuzione del piano (Apply reale, RestoreAdoption reale)
    - orchestrazione Managed->Unmanaged (qui si genera solo la RIGA di
      piano che la richiede - l'esecuzione con RestoreEngine+VerifyEngine
      e' un TASK successivo)
    - aggiornamento di CurrentProfile/PreviousProfile nello State Store
    - Full Rollback, servizi/registro/task Windows reali
    - importer legacy, 01_BASELINE, HardwareDetect

  Questo file dipende da AdoptionStore.ps1 (per leggere l'AdoptionSnapshot
  quando serve una riga RestoreAdoption) e da VerifyEngine.ps1 (per il
  confronto Current-vs-Desired). Non conosce e non deve conoscere Windows:
  il Reader del Current State e' fornito dal chiamante, esattamente come
  nei TASK precedenti.


  ═══════════════════════════════════════════════════════════════════════
  SCHEMA DEL DESIRED STATE DICHIARATIVO (usato dai test, non ancora dai
  veri profili WinOpt - vedi vincoli del TASK)
  ═══════════════════════════════════════════════════════════════════════

  Un hashtable indicizzato per NOME PROPRIETA', ciascuna delle quali mappa
  ogni profilo alla propria dichiarazione:

    @{
      'NomeProprieta' = @{
        'ProfiloA' = @{ ManagementState = 'Managed'; Value = 'X'; ComparisonType = 'Exact' }
        'ProfiloB' = @{ ManagementState = 'Unmanaged' }
        'ProfiloC' = @{ ManagementState = 'Managed'; Value = 'Y'; ComparisonType = 'Numeric' }
      }
    }

  Regole:
    - ManagementState e' 'Managed' o 'Unmanaged' (obbligatorio per ogni
      profilo dichiarato).
    - Se Managed, Value e' obbligatoria; ComparisonType e' opzionale,
      default 'Exact' (stessa semantica di Core\VerifyEngine.ps1 - nessuna
      logica di confronto duplicata qui).
    - Se Unmanaged, Value/ComparisonType sono ignorate anche se presenti
      (Unmanaged significa "nessun valore assegnato da questo profilo").
    - Ogni proprieta' che un dominio e' in grado di gestire deve dichiarare
      una voce per OGNI profilo su cui potrebbe essere usata (coerente con
      I22) - una voce mancante per un profilo e' trattata come un errore
      di schema esplicito (Action='Unknown', mai una supposizione).
#>

Set-StrictMode -Version Latest

. (Join-Path $PSScriptRoot 'AdoptionStore.ps1')
. (Join-Path $PSScriptRoot 'VerifyEngine.ps1')

$Script:WOU_POLICY_MANAGEMENT_STATES = @('Managed', 'Unmanaged')
$Script:WOU_POLICY_ACTIONS           = @('NoOp', 'ApplyDesired', 'RestoreAdoption', 'Unknown', 'NotApplicable')


function Get-WouProfileEntry {
    <#
      Estrae la dichiarazione di una proprieta' per un profilo specifico
      dallo schema dichiarativo, con una validazione minima della sua
      forma. Ritorna $null se il profilo non e' dichiarato per quella
      proprieta' (il chiamante decide cosa fare - qui non si assume nulla).
    #>
    param(
        [Parameter(Mandatory = $true)][hashtable]$Schema,
        [Parameter(Mandatory = $true)][string]$Property,
        [Parameter(Mandatory = $true)][string]$ProfileName
    )

    if (-not $Schema.ContainsKey($Property)) { return $null }
    $profileMap = $Schema[$Property]
    if (-not $profileMap.ContainsKey($ProfileName)) { return $null }
    return $profileMap[$ProfileName]
}


function Get-WouPropertyPolicyDecision {
    <#
      Decisione per UNA proprieta' di UN dominio, data la sua dichiarazione
      nel profilo sorgente e nel profilo destinazione. Implementa
      esattamente la matrice Managed/Unmanaged congelata.

      Non esegue mai alcuna scrittura - solo lettura (tramite Reader, solo
      quando la cella della matrice lo richiede davvero) e decisione.
    #>
    param(
        [Parameter(Mandatory = $true)][string]$Domain,
        [Parameter(Mandatory = $true)][string]$Property,
        [AllowNull()]$SourceEntry,
        [AllowNull()]$TargetEntry,
        [Parameter(Mandatory = $true)][scriptblock]$Reader,
        [Parameter(Mandatory = $true)][string]$AdoptionRoot
    )

    $rec = [ordered]@{
        Domain                = $Domain
        Property              = $Property
        SourceManagementState = $null
        TargetManagementState = $null
        CurrentValue          = $null
        DesiredValue          = $null
        ComparisonType        = $null
        Action                = 'Unknown'
        Reason                = $null
    }

    if ($null -eq $SourceEntry -or $null -eq $TargetEntry) {
        $rec.Reason = 'PROFILE_NOT_DECLARED_FOR_PROPERTY'
        return [PSCustomObject]$rec
    }

    if ($Script:WOU_POLICY_MANAGEMENT_STATES -notcontains $SourceEntry.ManagementState -or
        $Script:WOU_POLICY_MANAGEMENT_STATES -notcontains $TargetEntry.ManagementState) {
        $rec.Reason = 'INVALID_MANAGEMENT_STATE_IN_SCHEMA'
        return [PSCustomObject]$rec
    }

    $rec.SourceManagementState = $SourceEntry.ManagementState
    $rec.TargetManagementState = $TargetEntry.ManagementState

    $srcManaged = ($SourceEntry.ManagementState -eq 'Managed')
    $tgtManaged = ($TargetEntry.ManagementState -eq 'Managed')

    # ── Managed -> Managed ──────────────────────────────────────────────────
    if ($srcManaged -and $tgtManaged) {
        $desiredValue = $TargetEntry.Value
        $cmpType = if ($TargetEntry.ContainsKey('ComparisonType') -and $TargetEntry.ComparisonType) { $TargetEntry.ComparisonType } else { 'Exact' }
        $rec.DesiredValue   = $desiredValue
        $rec.ComparisonType = $cmpType

        $verify = Invoke-DomainPropertyVerify -Domain $Domain -Property $Property `
                      -ExpectedValue $desiredValue -Reader $Reader -ComparisonType $cmpType
        $rec.CurrentValue = $verify.ActualValue

        switch ($verify.Outcome) {
            'Match'         { $rec.Action = 'NoOp';         $rec.Reason = "MANAGED_MANAGED_MATCH:$($verify.Reason)" }
            'Mismatch'      { $rec.Action = 'ApplyDesired'; $rec.Reason = "MANAGED_MANAGED_MISMATCH:$($verify.Reason)" }
            'Unknown'       { $rec.Action = 'Unknown';      $rec.Reason = "CURRENT_STATE_UNKNOWN:$($verify.Reason)" }
            'NotApplicable' { $rec.Action = 'NotApplicable';$rec.Reason = "ENTITY_NOT_APPLICABLE:$($verify.Reason)" }
            default         { $rec.Action = 'Unknown';      $rec.Reason = "UNEXPECTED_VERIFY_OUTCOME:$($verify.Outcome)" }
        }
        return [PSCustomObject]$rec
    }

    # ── Managed -> Unmanaged (RestoreAdoption incondizionato) ───────────────
    if ($srcManaged -and (-not $tgtManaged)) {
        $snap = Test-DomainAdoptionSnapshot -Root $AdoptionRoot -Domain $Domain
        if ($snap.Status -ne 'Valid') {
            # Non possiamo promettere un RestoreAdoption che non sapremmo a
            # cosa restituire: e' un'incertezza reale, non un semplice "non
            # fare nulla" - Unknown, non NoOp e non RestoreAdoption a vuoto.
            $rec.Action = 'Unknown'
            $rec.Reason = "ADOPTION_SNAPSHOT_INVALID:$($snap.Reason)"
            return [PSCustomObject]$rec
        }

        $propsNode = $snap.BackupDocument.Properties
        $existingNames = @()
        if ($null -ne $propsNode) { $existingNames = @($propsNode.PSObject.Properties | ForEach-Object { $_.Name }) }

        if ($existingNames -notcontains $Property) {
            $rec.Action = 'Unknown'
            $rec.Reason = 'PROPERTY_NOT_IN_ADOPTION_SNAPSHOT'
            return [PSCustomObject]$rec
        }

        # DesiredValue qui rappresenta il valore verso cui punta l'azione
        # RestoreAdoption: quello registrato in adozione, non un valore di
        # profilo (Unmanaged non ne assegna uno). Nessuna lettura del
        # Current State: la Specifica descrive questa cella come
        # incondizionata (a differenza delle altre due celle "Managed"),
        # quindi il Reader non viene nemmeno invocato qui.
        $rec.DesiredValue = $propsNode.$Property
        $rec.Action = 'RestoreAdoption'
        $rec.Reason = 'MANAGED_TO_UNMANAGED_UNCONDITIONAL_RESTORE'
        return [PSCustomObject]$rec
    }

    # ── Unmanaged -> Managed ─────────────────────────────────────────────────
    if ((-not $srcManaged) -and $tgtManaged) {
        $desiredValue = $TargetEntry.Value
        $cmpType = if ($TargetEntry.ContainsKey('ComparisonType') -and $TargetEntry.ComparisonType) { $TargetEntry.ComparisonType } else { 'Exact' }
        $rec.DesiredValue   = $desiredValue
        $rec.ComparisonType = $cmpType

        $verify = Invoke-DomainPropertyVerify -Domain $Domain -Property $Property `
                      -ExpectedValue $desiredValue -Reader $Reader -ComparisonType $cmpType
        $rec.CurrentValue = $verify.ActualValue

        switch ($verify.Outcome) {
            'Match'         { $rec.Action = 'NoOp';         $rec.Reason = "UNMANAGED_MANAGED_MATCH:$($verify.Reason)" }
            'Mismatch'      { $rec.Action = 'ApplyDesired'; $rec.Reason = "UNMANAGED_MANAGED_MISMATCH:$($verify.Reason)" }
            'Unknown'       { $rec.Action = 'Unknown';      $rec.Reason = "CURRENT_STATE_UNKNOWN:$($verify.Reason)" }
            'NotApplicable' { $rec.Action = 'NotApplicable';$rec.Reason = "ENTITY_NOT_APPLICABLE:$($verify.Reason)" }
            default         { $rec.Action = 'Unknown';      $rec.Reason = "UNEXPECTED_VERIFY_OUTCOME:$($verify.Outcome)" }
        }
        return [PSCustomObject]$rec
    }

    # ── Unmanaged -> Unmanaged ───────────────────────────────────────────────
    $rec.Action = 'NoOp'
    $rec.Reason = 'UNMANAGED_UNMANAGED_NOOP'
    return [PSCustomObject]$rec
}


function New-DomainPolicyPlan {
    <#
      Genera il piano completo per un dominio: una decisione per ciascuna
      proprieta' dichiarata nello schema, per la transizione
      SourceProfile -> TargetProfile. Non esegue nulla - solo lettura
      (tramite Reader, solo dove la matrice lo richiede) e decisione.
    #>
    param(
        [Parameter(Mandatory = $true)][string]$Domain,
        [Parameter(Mandatory = $true)][hashtable]$DesiredStateSchema,
        [Parameter(Mandatory = $true)][string]$SourceProfile,
        [Parameter(Mandatory = $true)][string]$TargetProfile,
        [Parameter(Mandatory = $true)][scriptblock]$Reader,
        [string]$AdoptionRoot = (Get-WinOptAdoptionDefaultRoot)
    )

    $plan = New-Object System.Collections.Generic.List[object]

    foreach ($property in $DesiredStateSchema.Keys) {
        $sourceEntry = Get-WouProfileEntry -Schema $DesiredStateSchema -Property $property -ProfileName $SourceProfile
        $targetEntry = Get-WouProfileEntry -Schema $DesiredStateSchema -Property $property -ProfileName $TargetProfile

        $decision = Get-WouPropertyPolicyDecision -Domain $Domain -Property $property `
                        -SourceEntry $sourceEntry -TargetEntry $targetEntry `
                        -Reader $Reader -AdoptionRoot $AdoptionRoot

        $plan.Add($decision)
    }

    return @($plan.ToArray())
}
