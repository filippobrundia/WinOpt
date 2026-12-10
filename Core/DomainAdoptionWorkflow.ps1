#Requires -Version 5.1
<#
  WinOpt Unificata - Core\DomainAdoptionWorkflow.ps1
  TASK 8 - Domain First-Management / Adoption Workflow

  Fonte normativa: Specifica Architetturale WinOpt Unificata v2.2 (FREEZE),
  §D.1 (workflow di prima gestione di un dominio), I16, I17, I22.

  SCOPE DI QUESTO FILE (e solo questo):
    - un'interfaccia dichiarativa DomainDefinition (Name, Properties,
      CaptureReader) che descrive COME un dominio si fa catturare, senza
      che il Core sappia nulla del suo contenuto reale
    - il workflow Test/Validate -> Capture -> Register per UN dominio
      (Invoke-WouDomainAdoption), interamente sopra le primitive gia'
      validate di AdoptionStore.ps1 (TASK 2) - nessuna reimplementazione di
      hash/marker/capture
    - lo stesso workflow per PIU' domini, come gate "tutto o niente" prima
      di qualunque scrittura reale (Invoke-WouDomainAdoptionBatch)
    - una funzione di composizione che collega questo gate al Profile
      Transition Orchestrator del TASK 7 SENZA modificarlo
      (Invoke-WouProfileTransitionWithAdoption)

  ESPLICITAMENTE FUORI SCOPE (vedi risposta accompagnatoria):
    - Windows Registry reale, servizi reali, 01_BASELINE, HardwareDetect
    - importer legacy, launcher, GUI
    - rollback completo, PreTransitionSnapshot, migrazione schema v1->v2
    - un secondo meccanismo di backup/marker/hash (si riusa SOLO quello
      del TASK 2)


  ═══════════════════════════════════════════════════════════════════════
  INTERFACCIA DomainDefinition
  ═══════════════════════════════════════════════════════════════════════

    @{
      Name          = 'NomeDominio'
      Properties    = @('Prop1', 'Prop2', 'Prop3')   # elenco dichiarativo
                        completo (I22): OGNI proprieta' che il dominio puo'
                        gestire in almeno uno dei tre profili, non solo
                        quelle Managed nel profilo oggi attivo
      CaptureReader = { <scriptblock, senza parametri, ritorna un
                          hashtable Nome->Valore per TUTTE le proprieta'
                          dichiarate, leggendo lo stato reale (o fittizio)
                          del dominio> }
    }

  Il Core non chiama MAI CaptureReader proprieta'-per-proprieta': lo invoca
  una volta sola, e se lancia un'eccezione l'intero dominio non viene
  adottato (nessuna adozione parziale di un sottoinsieme di proprieta').
  Questo e' anche il motivo per cui e' un contratto diverso, e
  volutamente piu' semplice, dal Reader strutturato per-proprieta' di
  VerifyEngine/PolicyEngine (TASK 4/5): quei motori leggono UNA proprieta'
  alla volta durante il confronto Current-vs-Desired; l'adozione invece
  cattura l'INTERA superficie in un solo passaggio, perche' e' cosi' che
  I22 la definisce - un'istantanea coerente del dominio, non N letture
  indipendenti che potrebbero riflettere N istanti diversi.

  Dopo la cattura, il Core valida che l'insieme di chiavi restituito da
  CaptureReader coincida ESATTAMENTE con Properties dichiarato - ne' di
  meno (violazione di I22) ne' di piu' (proprieta' non dichiarata,
  probabile bug del DomainDefinition). Un disallineamento blocca
  l'adozione, non viene "corretto" silenziosamente.


  ═══════════════════════════════════════════════════════════════════════
  RESPONSABILITA' ESATTE (mantenute nette, come nei task precedenti)
  ═══════════════════════════════════════════════════════════════════════

    AdoptionStore (TASK 2)      -> sa TUTTO di backup/marker/hash/validita'
    DomainAdoptionWorkflow (qui) -> decide QUANDO invocare AdoptionStore,
                                     valida il contratto DomainDefinition,
                                     orchestra piu' domini come gate
    ProfileTransitionOrchestrator (TASK 7) -> invariato, non sa nulla di
                                     DomainDefinition ne' di adozione: si
                                     aspetta semplicemente che, quando
                                     viene invocato, l'AdoptionSnapshot dei
                                     domini coinvolti sia gia' valida (cosa
                                     che il proprio preflight continua a
                                     verificare esattamente come nel
                                     TASK 7 - vedi sotto "perche' zero
                                     modifiche all'orchestratore")


  ═══════════════════════════════════════════════════════════════════════
  PERCHE' ZERO MODIFICHE A ProfileTransitionOrchestrator.ps1
  ═══════════════════════════════════════════════════════════════════════

  Il preflight del TASK 7 (Test-WouTransitionPreflight) gia' verifica,
  come richiesto in quel task, che l'AdoptionSnapshot di ogni dominio
  coinvolto sia Valid - e blocca l'intera transizione altrimenti
  (ADOPTION_SNAPSHOT_INVALID_FOR_DOMAIN). Questo e' esattamente il
  comportamento "conservativo" che serve anche qui: se il nuovo workflow
  di adozione (questo file) viene eseguito PRIMA di chiamare
  Invoke-WouProfileTransition, e riesce, il preflight del TASK 7 trovera'
  gia' tutto valido e procedera' normalmente - senza che una sola riga di
  quel file venga toccata. La composizione (Invoke-WouDomainAdoptionBatch
  seguito da Invoke-WouProfileTransition, invariato) e' sufficiente a
  realizzare il flusso richiesto:

      Preflight read-only -> domini coinvolti -> adozione dei domini che
      ne hanno bisogno -> PolicyEngine -> PlanExecutor

  senza introdurre un secondo meccanismo concorrente e senza rischiare
  regressioni su un componente gia' validato.
#>

Set-StrictMode -Version Latest

. (Join-Path $PSScriptRoot 'ProfileTransitionOrchestrator.ps1')   # porta con se' tutto il Core esistente

$Script:WOU_ADOPTION_WORKFLOW_OK_RESULTS = @('AlreadyAdopted', 'StateSynced', 'Captured')


# ─────────────────────────────────────────────────────────────────────────────
# ADOZIONE DI UN SINGOLO DOMINIO
# ─────────────────────────────────────────────────────────────────────────────

function Invoke-WouDomainAdoption {
    <#
      Workflow Test/Validate -> Capture -> Register per UN dominio,
      interamente sopra le primitive del TASK 2 (Test-DomainAdoptionSnapshot,
      Invoke-DomainAdoptionCapture tramite Register-WinOptDomainAdoption,
      Register-WinOptDomainAdoption stesso).

      Se il dominio e' gia' validamente adottato (marker+hash validi su
      disco): CaptureReader NON viene nemmeno invocato (nessuna lettura
      reale non necessaria), nessuna sovrascrittura, solo un'eventuale
      sincronizzazione dello State Store se la sua cache locale non
      rispecchia ancora la realta' del disco (stesso comportamento
      self-healing gia' validato in Register-WinOptDomainAdoption/TASK 2 -
      copre anche il caso "crash fra file snapshot e register").

      Ritorna: { Domain; Result ('Adopted'|'AdoptionFailed'); Reason;
                 Recaptured (bool) }
    #>
    param(
        [Parameter(Mandatory = $true)][string]$StatePath,
        [Parameter(Mandatory = $true)][string]$AdoptionRoot,
        [Parameter(Mandatory = $true)]$DomainDefinition
    )

    $domain = $DomainDefinition.Name

    $out = [ordered]@{
        Domain     = $domain
        Result     = 'AdoptionFailed'
        Reason     = $null
        Recaptured = $false
    }

    # ── STEP 1: Test/Validate (sola lettura, riuso diretto del TASK 2) ─────
    $diskStatus = Test-DomainAdoptionSnapshot -Root $AdoptionRoot -Domain $domain

    $propertiesForRegister = @{}   # dummy: usato da Register SOLO se il
                                    # disco non e' gia' Valid - vedi sotto

    if ($diskStatus.Status -ne 'Valid') {

        # ── STEP 2: Capture (SOLO ora, mai prima) ───────────────────────────
        $captured = $null
        try {
            $captured = & $DomainDefinition.CaptureReader
        } catch {
            $out.Reason = "CAPTURE_READER_THREW:$($_.Exception.Message)"
            return [PSCustomObject]$out
        }

        if ($null -eq $captured -or -not ($captured -is [hashtable])) {
            $out.Reason = 'CAPTURE_READER_INVALID_RESULT'
            return [PSCustomObject]$out
        }

        # Applicazione di I22: l'insieme catturato deve coincidere
        # ESATTAMENTE con quello dichiarato - ne' di meno (violazione di
        # I22) ne' di piu' (probabile bug del DomainDefinition).
        $declared = @($DomainDefinition.Properties)
        $capturedNames = @($captured.Keys)
        $missing = @($declared | Where-Object { $capturedNames -notcontains $_ })
        $extra   = @($capturedNames | Where-Object { $declared -notcontains $_ })
        if ($missing.Count -gt 0 -or $extra.Count -gt 0) {
            $out.Reason = "CAPTURE_PROPERTY_SET_MISMATCH:missing=[$($missing -join ',')];extra=[$($extra -join ',')]"
            return [PSCustomObject]$out
        }

        $propertiesForRegister = $captured
    }

    # ── STEP 3: Register (riuso diretto del TASK 2 - gestisce da solo se
    #    catturare davvero, riallineare solo lo State Store, o non fare
    #    nulla, in base allo stato REALE del disco) ──────────────────────────
    $reg = Register-WinOptDomainAdoption -StatePath $StatePath -AdoptionRoot $AdoptionRoot `
               -Domain $domain -Properties $propertiesForRegister

    if ($Script:WOU_ADOPTION_WORKFLOW_OK_RESULTS -notcontains $reg.Result) {
        $out.Reason = "REGISTER_FAILED:$($reg.Result):$($reg.Errors -join '; ')"
        return [PSCustomObject]$out
    }

    $out.Result     = 'Adopted'
    $out.Recaptured = ($reg.Result -eq 'Captured')
    $out.Reason     = $reg.Result   # 'AlreadyAdopted' | 'StateSynced' | 'Captured' - diagnostico, non un errore
    return [PSCustomObject]$out
}


# ─────────────────────────────────────────────────────────────────────────────
# ADOZIONE DI PIU' DOMINI COME GATE "TUTTO O NIENTE"
# ─────────────────────────────────────────────────────────────────────────────

function Invoke-WouDomainAdoptionBatch {
    <#
      Adotta ciascun dominio in modo indipendente (un fallimento su un
      dominio non impedisce di tentare gli altri - utile in diagnostica, e
      sicuro perche' ogni adozione e' autonoma e idempotente). L'esito
      complessivo (AllAdopted) e' pero' pensato per essere usato come gate
      "tutto o niente" dal CHIAMANTE (vedi Invoke-WouProfileTransition-
      WithAdoption sotto): se anche un solo dominio fallisce l'adozione,
      nessuno dei domini deve procedere alle fasi successive (PolicyEngine/
      PlanExecutor) - richiesta esplicita del TASK, per evitare che un
      dominio venga modificato mentre un altro non e' ancora adottabile.

      Ritorna: { AllAdopted (bool); Results (array per-dominio) }
    #>
    param(
        [Parameter(Mandatory = $true)][string]$StatePath,
        [Parameter(Mandatory = $true)][string]$AdoptionRoot,
        [Parameter(Mandatory = $true)][object[]]$DomainDefinitions
    )

    $results = New-Object System.Collections.Generic.List[object]
    $allOk = $true

    foreach ($def in $DomainDefinitions) {
        $r = Invoke-WouDomainAdoption -StatePath $StatePath -AdoptionRoot $AdoptionRoot -DomainDefinition $def
        $results.Add($r)
        if ($r.Result -ne 'Adopted') { $allOk = $false }
    }

    return [PSCustomObject]@{
        AllAdopted = $allOk
        Results    = @($results.ToArray())
    }
}


# ─────────────────────────────────────────────────────────────────────────────
# COMPOSIZIONE CON IL PROFILE TRANSITION ORCHESTRATOR (TASK 7, invariato)
# ─────────────────────────────────────────────────────────────────────────────

function Invoke-WouProfileTransitionWithAdoption {
    <#
      Flusso completo richiesto dal TASK 8:

        Preflight read-only
              |
        determinazione domini coinvolti  (= i domini in $DomainSpecs)
              |
        adozione dei domini che ne hanno bisogno   (Invoke-WouDomainAdoptionBatch)
              |
        PolicyEngine + PlanExecutor   (Invoke-WouProfileTransition, TASK 7, INVARIATO)

      Se l'adozione fallisce anche per un solo dominio, la transizione
      viene bloccata PRIMA che Invoke-WouProfileTransition venga anche
      solo chiamato - nessun Writer di nessun dominio viene mai invocato.

      -DomainSpecs: ogni elemento deve contenere, oltre ai campi gia' noti
      dal TASK 7 (Domain, Schema, Reader, Writer), anche Properties e
      CaptureReader (per costruire il DomainDefinition di quel dominio).
    #>
    param(
        [Parameter(Mandatory = $true)][string]$StatePath,
        [Parameter(Mandatory = $true)][string]$AdoptionRoot,
        [Parameter(Mandatory = $true)][string]$TargetProfile,
        [Parameter(Mandatory = $true)][object[]]$DomainSpecs,
        [Parameter(Mandatory = $true)][string[]]$KnownProfiles
    )

    $domainDefs = @($DomainSpecs | ForEach-Object {
        [PSCustomObject]@{ Name = $_.Domain; Properties = $_.Properties; CaptureReader = $_.CaptureReader }
    })

    $adoption = Invoke-WouDomainAdoptionBatch -StatePath $StatePath -AdoptionRoot $AdoptionRoot -DomainDefinitions $domainDefs

    if (-not $adoption.AllAdopted) {
        $failed = @($adoption.Results | Where-Object { $_.Result -ne 'Adopted' })
        $summary = ($failed | ForEach-Object { "$($_.Domain):$($_.Reason)" }) -join '; '
        return [PSCustomObject]@{
            TransitionOutcome = 'Blocked'
            Reason            = "DOMAIN_ADOPTION_FAILED:$summary"
            SourceProfile     = $null
            TargetProfile     = $TargetProfile
            PlanOutcome       = $null
            Rows              = @()
            AdoptionResults   = $adoption.Results
        }
    }

    $simpleSpecs = @($DomainSpecs | ForEach-Object {
        @{ Domain = $_.Domain; Schema = $_.Schema; Reader = $_.Reader; Writer = $_.Writer }
    })

    $result = Invoke-WouProfileTransition -StatePath $StatePath -AdoptionRoot $AdoptionRoot `
                  -TargetProfile $TargetProfile -DomainSpecs $simpleSpecs -KnownProfiles $KnownProfiles

    Add-Member -InputObject $result -NotePropertyName 'AdoptionResults' -NotePropertyValue $adoption.Results -Force
    return $result
}
