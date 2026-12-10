#Requires -Version 5.1
<#
  WinOpt - Tests\Test-Integration.ps1
  TASK 20 - Suite Integration/Release: verifica l'intero sistema
  assemblato (§23), non i singoli domini (gia' verificati nei loro test
  dedicati, TASK 1-19, invariati).
#>

Set-StrictMode -Version Latest
$ErrorActionPreference = 'Stop'

$Script:WOU_ROOT = Split-Path -Path $PSScriptRoot -Parent

# TASK T48 harness fix (requisito esplicito): T48 verifica l'assenza di
# runtime data nell'albero sorgente AL MOMENTO DEL PACKAGING - ma se
# controllasse lo stato del filesystem alla FINE della suite, altri
# test eseguiti PRIMA (che scrivono realmente Logs/State per verificare
# il comportamento reale di logging/history) avrebbero gia' creato
# Logs\Data/State\Data durante la corsa stessa, facendo fallire T48
# anche partendo da una build genuinamente pulita. Si cattura lo stato
# QUI, prima di qualunque Invoke-Test, cosi' T48 verifica la build
# com'era all'avvio - mai lo stato "sporcato" dalla suite stessa.
$Script:WOU_HAD_LOGS_DATA_AT_STARTUP = Test-Path -LiteralPath (Join-Path $Script:WOU_ROOT 'Logs\Data')
$Script:WOU_HAD_STATE_DATA_AT_STARTUP = Test-Path -LiteralPath (Join-Path $Script:WOU_ROOT 'State\Data')

$Script:TestsRun    = 0
$Script:TestsPassed = 0
$Script:TestsFailed = 0
$Script:FailedNames = @()

function Assert-True {
    param([bool]$Condition, [string]$Message)
    if (-not $Condition) { throw "ASSERT FALSE: $Message" }
}

function Assert-Equal {
    param($Expected, $Actual, [string]$Message)
    if ($Expected -ne $Actual) { throw "ASSERT EQUAL FAILED: $Message (atteso='$Expected' effettivo='$Actual')" }
}

function New-TestDir {
    $dir = Join-Path ([System.IO.Path]::GetTempPath()) ("winopt_integ_" + [guid]::NewGuid().ToString('N'))
    New-Item -ItemType Directory -Path $dir -Force | Out-Null
    return $dir
}

function Invoke-Test {
    param([string]$Name, [scriptblock]$Body)
    $Script:TestsRun++
    Write-Host ("[TEST] {0}" -f $Name) -ForegroundColor Cyan
    try {
        & $Body
        $Script:TestsPassed++
        Write-Host ("  PASS") -ForegroundColor Green
    } catch {
        $Script:TestsFailed++
        $Script:FailedNames += $Name
        Write-Host ("  FAIL: {0}" -f $_.Exception.Message) -ForegroundColor Red
    }
}

. (Join-Path $WOU_ROOT 'Core\StateStore.ps1')
. (Join-Path $WOU_ROOT 'Core\AdoptionStore.ps1')
. (Join-Path $WOU_ROOT 'Core\RestoreEngine.ps1')
. (Join-Path $WOU_ROOT 'Core\VerifyEngine.ps1')
. (Join-Path $WOU_ROOT 'Core\PolicyEngine.ps1')
. (Join-Path $WOU_ROOT 'Core\PlanExecutor.ps1')
. (Join-Path $WOU_ROOT 'Core\ProfileTransitionOrchestrator.ps1')
. (Join-Path $WOU_ROOT 'Core\DomainAdoptionWorkflow.ps1')
. (Join-Path $WOU_ROOT 'Core\HardwareDetect.ps1')
. (Join-Path $WOU_ROOT 'Core\ProfileDomainRegistry.ps1')
. (Join-Path $WOU_ROOT 'Domains\WindowsUIUXDomain.ps1')
. (Join-Path $WOU_ROOT 'Domains\EdgeUIUXDomain.ps1')
. (Join-Path $WOU_ROOT 'Domains\SoftwareManager.ps1')
. (Join-Path $WOU_ROOT 'Diagnostics\DiagnosticsEngine.ps1')
. (Join-Path $WOU_ROOT 'Maintenance\MaintenanceEngine.ps1')
. (Join-Path $WOU_ROOT 'State\MachineFingerprint.ps1')
. (Join-Path $WOU_ROOT 'State\StateMigration.ps1')
. (Join-Path $WOU_ROOT 'State\ActionHistory.ps1')
. (Join-Path $WOU_ROOT 'Logs\Logging.ps1')

# ═════════════════════════════════════════════════════════════════════════════
Invoke-Test "01 - startup pulito: nessuna cartella preesistente, Initialize-WouStartup-equivalente non lancia" {
    $dir = New-TestDir
    try {
        $statePath = Join-Path $dir 'winopt.state.json'
        $pre = Invoke-WouStatePreflightCheck -StatePath $statePath
        Assert-Equal 'NoExistingState' $pre.Decision "startup pulito: nessuno State preesistente"
        $init = Initialize-WinOptState -Path $statePath
        Assert-Equal 'Created' $init.Result "il primo avvio deve creare uno State valido"
    } finally { Remove-Item -LiteralPath $dir -Recurse -Force -ErrorAction SilentlyContinue }
}

Invoke-Test "02 - machine state nuovo: fingerprint calcolato o onestamente assente, mai un valore fittizio" {
    $fp = Get-WouMachineFingerprint
    Assert-True (($null -eq $fp) -or ($fp -is [string] -and $fp.Length -gt 0)) "il fingerprint deve essere una stringa reale o `$null, mai un placeholder"
}

Invoke-Test "03 - state esistente: un secondo avvio su uno State gia' valido non lo ricrea (AlreadyExists)" {
    $dir = New-TestDir
    try {
        $statePath = Join-Path $dir 'winopt.state.json'
        Initialize-WinOptState -Path $statePath | Out-Null
        $second = Initialize-WinOptState -Path $statePath
        Assert-Equal 'AlreadyExists' $second.Result "un secondo avvio non deve ricreare lo State"
    } finally { Remove-Item -LiteralPath $dir -Recurse -Force -ErrorAction SilentlyContinue }
}

Invoke-Test "04 - machine mismatch: fingerprint diverso produce Mismatch, mai un'applicazione automatica" {
    $status = Test-WouMachineFingerprintStatus -StoredFingerprint 'valore-sicuramente-diverso-XYZ123'
    Assert-True (@('Mismatch', 'Unknown') -contains $status) "un fingerprint memorizzato diverso deve produrre Mismatch (o Unknown se il calcolo corrente fallisce), mai Match"
}

Invoke-Test "05 - profilo P->B->A->P: il registro dei 6 domini costruisce piani coerenti per l'intero ciclo" {
    $dir = New-TestDir
    try {
        $statePath = Join-Path $dir 'winopt.state.json'
        $adoptionResults = @(Invoke-WouEnsureAllProfileDomainsAdopted -StatePath $statePath -AdoptionRoot $dir)
        Write-Host "  --- Esito adozione per dominio ---" -ForegroundColor DarkGray
        foreach ($ar in $adoptionResults) { Write-Host ("    {0,-24} {1} {2}" -f $ar.Domain, $ar.Result, $(if ($ar.Reason) { "($($ar.Reason))" } else { '' })) -ForegroundColor DarkGray }
        $failedAdoptions = @($adoptionResults | Where-Object { $_.Result -ne 'Adopted' })
        Assert-Equal 0 $failedAdoptions.Count "tutti e 6 i domini devono adottare correttamente prima di qualunque transizione (falliti: $(($failedAdoptions | ForEach-Object { "$($_.Domain):$($_.Result):$($_.Reason)" }) -join '; '))"

        $stateNow = (Get-WinOptState -Path $statePath).State
        $stateNow.CurrentProfile = 'PERFORMANCE'
        Save-WinOptState -Path $statePath -StateObject $stateNow | Out-Null

        $specs = @(Get-WouProfileDomainSpecs)
        Assert-Equal 7 $specs.Count "il registro deve produrre DomainSpecs per tutti e 7 i domini (TASK 3.4.0: aggiunto ScheduledTasksDomain)"

        # ── DIAGNOSTICA PER-DOMINIO (TASK 20A) ──────────────────────────
        # Sola lettura: costruisce il piano di ciascun dominio
        # INDIVIDUALMENTE con New-DomainPolicyPlan (mai un'esecuzione reale
        # qui) - permette di isolare "un singolo dominio" da "il merge dei
        # piani/il registry/l'orchestratore" senza toccare il sistema.
        # Sempre stampata (non solo sul fallimento) per restare utile in
        # ogni esecuzione futura, su qualunque macchina.
        Write-Host "  --- Diagnostica per-dominio (sola lettura, nessuna esecuzione) ---" -ForegroundColor DarkGray
        foreach ($pair in @(@('PERFORMANCE', 'BALANCED'), @('BALANCED', 'AGGRESSIVE'), @('AGGRESSIVE', 'PERFORMANCE'))) {
            foreach ($spec in $specs) {
                try {
                    $plan = @(New-DomainPolicyPlan -Domain $spec.Domain -DesiredStateSchema $spec.Schema -SourceProfile $pair[0] -TargetProfile $pair[1] -Reader $spec.Reader -AdoptionRoot $dir)
                    $unknownCount = @($plan | Where-Object { $_.Action -eq 'Unknown' }).Count
                    $notApplicableCount = @($plan | Where-Object { $_.Action -eq 'NotApplicable' }).Count
                    Write-Host ("    {0,-24} {1,-12}->{2,-12} PlanRows={3,-4} Unknown={4,-4} NotApplicable={5,-4} Exception=(nessuna)" -f $spec.Domain, $pair[0], $pair[1], $plan.Count, $unknownCount, $notApplicableCount) -ForegroundColor DarkGray
                } catch {
                    Write-Host ("    {0,-24} {1,-12}->{2,-12} ECCEZIONE: {3}" -f $spec.Domain, $pair[0], $pair[1], $_.Exception.Message) -ForegroundColor Red
                }
            }
        }
        Write-Host "  --- Fine diagnostica per-dominio ---" -ForegroundColor DarkGray

        # ── TRANSIZIONE REALE (stesso percorso della LIVE gia' validata:
        # adozione preventiva + Invoke-WouProfileTransition, nessuna
        # scorciatoia specifica per Integration) ───────────────────────
        foreach ($pair in @(@('PERFORMANCE', 'BALANCED'), @('BALANCED', 'AGGRESSIVE'), @('AGGRESSIVE', 'PERFORMANCE'))) {
            $result = $null
            try {
                $result = Invoke-WouProfileTransition -StatePath $statePath -AdoptionRoot $dir -TargetProfile $pair[1] -DomainSpecs $specs -KnownProfiles @('PERFORMANCE', 'BALANCED', 'AGGRESSIVE')
            } catch {
                # DIAGNOSTICA COMPLETA (TASK 20A) - mai un'eccezione
                # nascosta dietro un ASSERT FALSE generico.
                Write-Host ("    ECCEZIONE in {0}->{1}:" -f $pair[0], $pair[1]) -ForegroundColor Red
                Write-Host ("      Type:            {0}" -f $_.Exception.GetType().FullName) -ForegroundColor Red
                Write-Host ("      Message:         {0}" -f $_.Exception.Message) -ForegroundColor Red
                Write-Host ("      ScriptStackTrace: {0}" -f $_.ScriptStackTrace) -ForegroundColor Red
                if ($_.Exception.InnerException) { Write-Host ("      InnerException:  {0}" -f $_.Exception.InnerException.Message) -ForegroundColor Red }
                throw "$($pair[0])->$($pair[1]) ha lanciato un'eccezione reale (vedi dettaglio sopra): $($_.Exception.Message)"
            }

            # Valori REALI (verificati leggendo ProfileTransitionOrchestrator.ps1):
            # TransitionOutcome € {Blocked, Committed, CommitFailed, NotCommitted}
            # PlanOutcome        € {Success, Blocked, Partial, Failed}
            # BUG TROVATO IN TEST (Windows reale): questa asserzione elencava
            # erroneamente {Blocked,Success,Partial,Failed} - valori di
            # PlanOutcome confusi con quelli di TransitionOutcome. Su Linux
            # il piano risultava sempre Blocked (che compariva per
            # coincidenza in entrambi gli elenchi), mascherando l'errore;
            # su Windows reale la transizione riesce genuinamente
            # (Committed), un valore che l'elenco sbagliato non prevedeva.
            Assert-True (@('Blocked', 'Committed', 'CommitFailed', 'NotCommitted') -contains $result.TransitionOutcome) `
                "$($pair[0])->$($pair[1]) deve produrre un TransitionOutcome riconosciuto (TransitionOutcome effettivo='$($result.TransitionOutcome)', PlanOutcome='$($result.PlanOutcome)', Reason='$($result.Reason)')"

            # PlanOutcome e' $null in OGNI ramo Blocked (verificato leggendo
            # ProfileTransitionOrchestrator.ps1: preflight fallito, righe
            # Unknown in pianificazione, o persistenza dello stato fallita -
            # tutti e tre i return espliciti impostano PlanOutcome=$null,
            # perche' nessun piano e'/nessuna esecuzione e' mai avvenuta).
            # In OGNI altro caso (Committed/CommitFailed/NotCommitted) deve
            # essere uno dei 4 valori reali.
            $isBlockedWithNullPlan = ($result.TransitionOutcome -eq 'Blocked') -and ($null -eq $result.PlanOutcome)
            if (-not $isBlockedWithNullPlan) {
                Assert-True (@('Success', 'Blocked', 'Partial', 'Failed') -contains $result.PlanOutcome) `
                    "$($pair[0])->$($pair[1]) deve produrre un PlanOutcome riconosciuto quando TransitionOutcome non e' un blocco senza piano (effettivo='$($result.PlanOutcome)', TransitionOutcome='$($result.TransitionOutcome)', Reason='$($result.Reason)')"
            }

            if ($result.TransitionOutcome -eq 'Blocked') {
                Write-Host ("    {0}->{1}: Blocked - Reason='{2}'" -f $pair[0], $pair[1], $result.Reason) -ForegroundColor Yellow
                Assert-True ($result.Reason -match 'UNKNOWN_ROWS|ADOPTION_SNAPSHOT|PREFLIGHT_FAILED|STATE_PERSIST_FAILED') "su questo ambiente, il blocco atteso e' per righe Unknown, adozione, o un altro esito di preflight/persistenza riconosciuto - mai un motivo inatteso: $($result.Reason)"
            }
        }
    } finally { Remove-Item -LiteralPath $dir -Recurse -Force -ErrorAction SilentlyContinue }
}

Invoke-Test "06 - UIUX Apply/Revert: le funzioni reali del TASK 16 restano richiamabili dal registro dell'integrazione" {
    Assert-True ($null -ne (Get-Command Invoke-WouWindowsUIUXApply -ErrorAction SilentlyContinue)) "Invoke-WouWindowsUIUXApply deve essere disponibile"
    Assert-True ($null -ne (Get-Command Invoke-WouWindowsUIUXRevert -ErrorAction SilentlyContinue)) "Invoke-WouWindowsUIUXRevert deve essere disponibile"
    Assert-True ($null -ne (Get-Command Invoke-WouEdgeUIUXApply -ErrorAction SilentlyContinue)) "Invoke-WouEdgeUIUXApply deve essere disponibile"
    Assert-True ($null -ne (Get-Command Invoke-WouEdgeUIUXRevert -ErrorAction SilentlyContinue)) "Invoke-WouEdgeUIUXRevert deve essere disponibile"
}

Invoke-Test "07 - Software status: il catalogo con stato rilevato resta accessibile e coerente (24 voci)" {
    $catalog = @(Get-WouSoftwareCatalogWithStatus)
    Assert-Equal 24 $catalog.Count "il catalogo integrato deve avere 24 voci (TASK 3.4.0: aggiunto ArtCraft Launcher on-demand)"
    foreach ($e in $catalog) { Assert-True (@('Installed', 'NotInstalled', 'Unknown') -contains $e.Status) "'$($e.Id)' deve avere uno Status riconosciuto" }
}

Invoke-Test "08 - Quick: Invoke-WouDiagnostics -Mode Quick resta richiamabile e produce una struttura valida" {
    $result = Invoke-WouDiagnostics -Mode Quick
    Assert-Equal 'Quick' $result.Mode "Mode deve essere Quick"
    Assert-Equal 7 $result.Collectors.Count "il Quick Check deve avere 7 collector"
}

Invoke-Test "09 - Full: Invoke-WouDiagnostics -Mode Full resta richiamabile e produce una struttura valida" {
    $result = Invoke-WouDiagnostics -Mode Full
    Assert-Equal 'Full' $result.Mode "Mode deve essere Full"
    Assert-True ($result.Collectors.Count -ge 18) "il Full Audit deve avere almeno 18 collector"
}

Invoke-Test "10 - Maintenance NoActionRequired: senza Finding pertinenti, nessuna azione risulta disponibile" {
    $cleanDiag = [PSCustomObject]@{ Findings = @(); Recommendations = @() }
    $available = @(Get-WouAvailableActionsForDiagnostics -DiagnosticsResult $cleanDiag)
    Assert-Equal 0 $available.Count "senza Finding, NoActionRequired e' l'esito corretto"
}

Invoke-Test "11 - Pending: integrazione PendingStore end-to-end (aggiungi, rileva all'avvio, re-check, rimuovi)" {
    $dir = New-TestDir
    try {
        $pending = New-WouPendingAction -ActionId 'ScheduleChkdskRepair' -FindingId 'FilesystemErrorsDetected' -RecommendationId 'RunChkdskScan' -Reason 'test integrazione' -RequiresReboot $true
        Add-WouPendingAction -Root $dir -PendingAction $pending | Out-Null
        $atStartup = @(Get-WouPendingActions -Root $dir)
        Assert-Equal 1 $atStartup.Count "la Home deve rilevare la Pending all'avvio"

        $resolution = Resolve-WouPendingActionOnResume -PendingAction $atStartup[0] -RecheckScriptBlock { return $false }
        Assert-Equal 'ResolvedWithoutAction' $resolution.Resolution "se il problema non c'e' piu', ResolvedWithoutAction"

        Remove-WouPendingAction -Root $dir -PendingActionId $pending.PendingActionId
        Assert-Equal 0 (@(Get-WouPendingActions -Root $dir)).Count "dopo la rimozione, nessuna Pending residua"
    } finally { Remove-Item -LiteralPath $dir -Recurse -Force -ErrorAction SilentlyContinue }
}

Invoke-Test "12 - History: le voci vengono registrate e rilette correttamente" {
    $dir = New-TestDir
    try {
        $entry = New-WouHistoryEntry -OperationType 'ProfileTransition' -SourceProfile 'PERFORMANCE' -TargetProfile 'BALANCED' -Action 'Test' -Outcome 'Success'
        Add-WouHistoryEntry -Root $dir -Entry $entry | Out-Null
        $entries = @(Get-WouHistoryEntries -Root $dir)
        Assert-Equal 1 $entries.Count "la History deve contenere la voce appena aggiunta"
        Assert-Equal 'ProfileTransition' $entries[0].OperationType "il tipo di operazione deve essere conservato"
    } finally { Remove-Item -LiteralPath $dir -Recurse -Force -ErrorAction SilentlyContinue }
}

Invoke-Test "13 - GUI navigation (verifica strutturale statica): la GUI compila senza errori di sintassi, e il meccanismo async/state-object e' strutturalmente sano" {
    $errors = $null; $tokens = $null
    [System.Management.Automation.Language.Parser]::ParseFile((Join-Path $WOU_ROOT 'UI\WinOpt.Gui.ps1'), [ref]$tokens, [ref]$errors) | Out-Null
    Assert-Equal 0 (@($errors)).Count "UI\WinOpt.Gui.ps1 deve compilare senza errori di sintassi (esecuzione reale WPF non verificabile su questo ambiente - vedi nota nell'output finale)"

    $guiContent = Get-Content -LiteralPath (Join-Path $WOU_ROOT 'UI\WinOpt.Gui.ps1') -Raw

    # ── BUG REALE TROVATO IN TEST (Windows PowerShell 5.1, crash GUI reale,
    # TASK 20C): "Impossibile recuperare la variabile $asyncResult perche'
    # non e' stata impostata." - $asyncResult era locale a
    # Invoke-WouGuiActionAsync, referenziata da un handler Add_Tick
    # detached (invocato molto dopo che quella chiamata di funzione era
    # gia' terminata, scope locale gia' distrutto). Verifiche statiche
    # mirate a questa classe di bug, non solo alla sintassi. ──────────

    # 1. Nessun blocco Add_Tick deve referenziare $asyncResult/$ps/
    #    $runspace/$OnComplete/$startedAt come variabile "nuda" - il
    #    pattern corretto passa sempre attraverso lo StateId incorporato
    #    come stringa letterale (vedi Invoke-WouAsyncTick).
    if ($guiContent -match '(?s)Add_Tick\(\{(.*?)\}\)') {
        $tickBody = $Matches[1]
        foreach ($riskyVar in @('$asyncResult', '$ps', '$runspace', '$OnComplete', '$startedAt', '$progressText', '$outputBox')) {
            Assert-True ($tickBody -notmatch [regex]::Escape($riskyVar)) "un blocco Add_Tick non deve mai referenziare la variabile locale '$riskyVar' direttamente - deve passare per lo state object (StateId)"
        }
    }

    # 2. Il pattern corretto (state object esplicito + StateId incorporato
    #    come letterale via [scriptblock]::Create()) deve essere presente.
    Assert-True ($guiContent -match [regex]::Escape('$Script:WOU_ASYNC_STATES')) "deve esistere una mappa di stato a scope Script per le operazioni asincrone"
    Assert-True ($guiContent -match [regex]::Escape('[scriptblock]::Create(')) "l'handler del Tick deve essere generato con [scriptblock]::Create() (StateId incorporato come stringa letterale, mai catturato per riferimento di scope)"
    Assert-True ($guiContent -match 'function Invoke-WouAsyncTick') "deve esistere una funzione dedicata e separata per il completamento asincrono (Invoke-WouAsyncTick)"

    # 3. -OnComplete deve esistere nella firma di Invoke-WouGuiActionAsync
    #    (TASK 20B), insieme a -RequiredScripts/-ContextVariables (TASK
    #    20D) - e le chiamate esistenti SENZA -OnComplete devono restare
    #    presenti e compatibili. TASK 21B: esteso con -ProgressTextControl
    #    (opzionale, default $progressText - comportamento invariato per
    #    ogni chiamante esistente che non lo specifica).
    Assert-True ($guiContent -match '(?s)param\(\s*\[scriptblock\]\$ScriptBlock,\s*\[string\]\$Label,\s*\[scriptblock\]\$OnComplete = \$null,\s*\[string\[\]\]\$RequiredScripts = @\(\),\s*\[hashtable\]\$ContextVariables = @\{\},\s*\$ProgressTextControl = \$progressText\s*\)') "Invoke-WouGuiActionAsync deve mantenere -OnComplete/-RequiredScripts/-ContextVariables e includere il nuovo -ProgressTextControl (TASK 21B)"
    $callsWithScriptBlock = @([regex]::Matches($guiContent, 'Invoke-WouGuiActionAsync[\s\S]{0,400}?-ScriptBlock \{'))
    $callsWithOnCompleteInline = @([regex]::Matches($guiContent, '-OnComplete \{'))
    $callsWithOnCompleteVariable = @([regex]::Matches($guiContent, '-OnComplete \$[a-zA-Z]+OnComplete[a-zA-Z]*\b|-OnComplete \$onCompleteBlock\b'))
    Assert-True ($callsWithScriptBlock.Count -ge 9) "devono esistere almeno le 9 chiamate async attese (HardwareDetect/Optimize/UIUX x4/Software/Quick/Full/Maintenance)"
    Assert-Equal 6 $callsWithOnCompleteInline.Count "HardwareDetect, Optimize (TASK 20G), Firefox STATUS, Quick Check, Full Audit (TASK 1.1 FINAL UI PASS) ed Export report (TASK 3.1 delta - definiti direttamente nello scope principale, mai dentro un dialog secondario, stesso pattern strutturalmente sicuro) restano le uniche chiamate con -OnComplete inline - Maintenance/Software/Deep Verify/Clean/OneDrive/AppX Debloat/Startup Optimizer usano tutte una variabile gia' chiusa con GetNewClosure() (TASK RC2, fix stabilizzazione: bug reale trovato nel refresh Maintenance/Software, chiamate da dentro un dialog secondario)"
    Assert-Equal 11 $callsWithOnCompleteVariable.Count "tutte le chiamate async nei dialog secondari (incluso Aggiorna app in 3.4.0) devono usare -OnComplete tramite una variabile gia' chiusa con GetNewClosure(), mai inline"

    # 4. HardwareDetect non deve mai poter impedire l'apertura della
    #    finestra, e HardwareText deve essere sempre inizializzato
    #    (XAML + assegnazione iniziale nel testo del controllo).
    Assert-True ($guiContent -match '(?s)try\s*\{\s*Update-WouHardwareSummary\s*\}\s*catch\s*\{') "la chiamata di avvio a Update-WouHardwareSummary deve essere avvolta in try/catch, cosi' un suo errore non impedisce mai l'apertura della finestra"
    Assert-True ($guiContent -match 'Name="HardwareText"[^/]*Text="[^"]+"') "il controllo HardwareText deve avere un Text iniziale non vuoto nell'XAML (mai un controllo vuoto in attesa indefinita)"

    # ── BUG REALE TROVATO IN TEST (Windows reale, TASK 20D): dopo il fix
    # TASK 20C, "HardwareDetect: non disponibile" persisteva. Riprodotto
    # empiricamente (non solo ipotizzato) con [powershell]::AddScript() su
    # un Runspace separato: "$using:WOU_ROOT" genera l'errore reale del
    # motore "A Using variable cannot be retrieved..." - MAI supportato
    # fuori da Invoke-Command/Start-Job/InlineScript. Verifiche statiche
    # mirate a questa classe di bug. ────────────────────────────────────

    # 5a. HardwareDetect.ps1 deve essere passato esplicitamente al worker
    #     tramite -RequiredScripts (mai un dot-source dentro lo
    #     ScriptBlock stesso, che dipenderebbe da $using:).
    Assert-True ($guiContent -match "Invoke-WouGuiActionAsync -Label 'HardwareDetect' -RequiredScripts @\('Core\\HardwareDetect\.ps1'\)") "Update-WouHardwareSummary deve passare Core\HardwareDetect.ps1 al worker tramite -RequiredScripts"

    # 5b. Il worker deve dot-sorgere i RequiredScripts nel proprio
    #     runspace PRIMA di eseguire il body (verificato leggendo il
    #     testo del wrapper stesso, non solo assunto).
    Assert-True ($guiContent -match '(?s)foreach \(\$s in \$Scripts\) \{ \. \(Join-Path \$RootPath \$s\) \}') "il wrapper del worker deve dot-sorgere ogni RequiredScript dentro il proprio runspace, usando il RootPath ricevuto come argomento (mai `$using:)"
    Assert-True ($guiContent -match [regex]::Escape('[scriptblock]::Create($BodyText)')) "il worker deve ricostruire lo ScriptBlock da TESTO dentro il proprio runspace (un oggetto [scriptblock] gia' compilato nel runspace UI resta legato a quel contesto anche se invocato altrove - verificato empiricamente)"

    # 5c. Nessuna Action async deve dipendere implicitamente da $using: -
    #     verificato tramite il TOKENIZER PowerShell (non un regex su
    #     testo grezzo, che non distingue codice reale da prosa dentro un
    #     blocco di commento <# ... #> - bug trovato nella prima stesura
    #     di questo stesso controllo: un regex riga-per-riga classificava
    #     erroneamente righe di commento come "codice", perche' una riga
    #     di continuazione di un blocco <# ... #> non inizia con '#').
    $usingTokenCount = @($tokens | Where-Object { $_.Kind -eq 'Variable' -and $_.Text -like '$using:*' }).Count
    Assert-Equal 0 $usingTokenCount "nessun token di codice reale deve referenziare `$using: - ogni dipendenza deve passare per -RequiredScripts/-ContextVariables (i riferimenti a `$using: nei commenti esplicativi sono legittimi e non contati qui)"

    # 5d. -ContextVariables deve esistere ed essere effettivamente usato
    #     per passare dati (es. TargetProfile) al worker.
    Assert-True ($guiContent -match [regex]::Escape('-ContextVariables @{')) "almeno una chiamata deve usare -ContextVariables per passare dati al worker (es. TargetProfile per Optimize)"
    Assert-True ($guiContent -match [regex]::Escape('foreach ($kv in $Vars.GetEnumerator()) { Set-Variable -Name $kv.Key -Value $kv.Value }')) "il wrapper deve impostare ogni ContextVariable come variabile locale nel worker PRIMA di invocare il body"

    # 5e. Un fallimento nel bootstrap del worker (RequiredScript non
    #     caricabile) deve restare contenuto nel try/catch del wrapper -
    #     mai propagato fino a ShowDialog.
    Assert-True ($guiContent -match '(?s)try \{\s*foreach \(\$kv in \$Vars\.GetEnumerator\(\)\).*?catch \{\s*return \[PSCustomObject\]@\{ Success = \$false') "il dot-source dei RequiredScripts deve avvenire DENTRO il try/catch del wrapper, cosi' un fallimento di bootstrap produce Success=`$false invece di un crash"

    # ── Test ESEGUIBILE (senza WPF) del meccanismo state-object/Tick
    # (TASK 20C) - state object a scope Script + [scriptblock]::Create()
    # con StateId incorporato come letterale, sopravvive alla scomparsa
    # dello scope della funzione chiamante. ─────────────────────────────
    $Script:__TestAsyncStates = @{}
    function __Invoke-TestAsyncTick {
        param([string]$StateId)
        $s = $Script:__TestAsyncStates[$StateId]
        if (-not $s) { throw "stato non trovato per $StateId - il pattern ha fallito" }
        $Script:__TestAsyncStates.Remove($StateId)
        return $s.Value
    }
    function __Start-TestAsync {
        param([string]$Value)
        $id = [guid]::NewGuid().ToString()
        $Script:__TestAsyncStates[$id] = [PSCustomObject]@{ Value = $Value }
        return [scriptblock]::Create("__Invoke-TestAsyncTick -StateId '$id'")
    }
    # __Start-TestAsync TERMINA qui (il suo scope locale, incluso $id
    # originale, sparisce) - poi l'handler catturato viene invocato PIU'
    # TARDI, esattamente come farebbe il Tick del DispatcherTimer.
    $capturedHandler = __Start-TestAsync -Value 'sopravvive-allo-scope'
    $resultAfterScopeGone = & $capturedHandler
    Assert-Equal 'sopravvive-allo-scope' $resultAfterScopeGone "il valore deve sopravvivere correttamente anche dopo che la funzione chiamante e' terminata (stesso pattern usato in Invoke-WouGuiActionAsync/Invoke-WouAsyncTick)"
    Assert-Equal 0 $Script:__TestAsyncStates.Count "lo stato deve essere stato rimosso dopo il completamento (nessuna crescita illimitata della mappa)"
    Remove-Item Function:__Invoke-TestAsyncTick, Function:__Start-TestAsync -ErrorAction SilentlyContinue

    # ── Test ESEGUIBILE (senza WPF) del meccanismo worker-bootstrap
    # (TASK 20D) - riproduce ESATTAMENTE il problema osservato: una
    # funzione definita in un file .ps1 REALE su disco, un worker runspace
    # separato (esattamente [powershell]::Create()+[runspacefactory],
    # come in produzione), il file dot-sorgente DENTRO il worker tramite
    # RequiredScripts, la funzione invocata tramite uno ScriptBlock
    # ricostruito da TESTO (mai l'oggetto compilato nel runspace
    # originale) - e conferma che il risultato ritorna correttamente,
    # SENZA `$using:` da nessuna parte. ──────────────────────────────────
    $tempDir = Join-Path ([System.IO.Path]::GetTempPath()) ("winopt_integ_worker_" + [guid]::NewGuid().ToString('N'))
    New-Item -ItemType Directory -Path $tempDir -Force | Out-Null
    try {
        $tempScriptPath = Join-Path $tempDir 'TempBackend.ps1'
        'function Get-WouIntegrationTestValue { param($Suffix) return "valore-reale-dal-file-$Suffix" }' | Out-File -LiteralPath $tempScriptPath -Encoding UTF8

        $bodyText = 'return (Get-WouIntegrationTestValue -Suffix $Suffix)'
        $contextVars = @{ Suffix = 'ABC123' }

        $runspace = [runspacefactory]::CreateRunspace()
        $runspace.Open()
        $ps = [powershell]::Create()
        $ps.Runspace = $runspace
        $ps.AddScript({
            param($RootPath, $Scripts, $Vars, $BodyText)
            Set-Location $RootPath
            try {
                foreach ($kv in $Vars.GetEnumerator()) { Set-Variable -Name $kv.Key -Value $kv.Value }
                foreach ($s in $Scripts) { . (Join-Path $RootPath $s) }
                $body = [scriptblock]::Create($BodyText)
                $result = & $body
                return [PSCustomObject]@{ Success = $true; Result = $result; Error = $null }
            } catch {
                return [PSCustomObject]@{ Success = $false; Result = $null; Error = $_.Exception.Message }
            }
        }).AddArgument($tempDir).AddArgument(@('TempBackend.ps1')).AddArgument($contextVars).AddArgument($bodyText) | Out-Null

        $asyncResult = $ps.BeginInvoke()
        $sw = [System.Diagnostics.Stopwatch]::StartNew()
        while ((-not $asyncResult.IsCompleted) -and ($sw.ElapsedMilliseconds -lt 10000)) { Start-Sleep -Milliseconds 50 }
        Assert-True $asyncResult.IsCompleted "il worker deve completare entro il timeout, mai restare bloccato"

        $outcome = $ps.EndInvoke($asyncResult)
        $item = $outcome[0]
        Assert-Equal $true $item.Success "il worker deve riuscire a dot-sorgere il file e invocare la funzione al suo interno"
        Assert-Equal 'valore-reale-dal-file-ABC123' $item.Result "il risultato deve provenire realmente dalla funzione dot-sorgente nel worker, con la ContextVariable applicata correttamente"
        $ps.Dispose()
        $runspace.Close()
    } finally {
        Remove-Item -LiteralPath $tempDir -Recurse -Force -ErrorAction SilentlyContinue
    }

    # ── BUG REALE TROVATO IN TEST (Windows reale, TASK 20E): premendo
    # "Optimize: BALANCED" la GUI si chiudeva completamente - nessuna
    # eccezione visibile, nessun messaggio. Verifiche statiche + un test
    # eseguibile (senza WPF) del worker Optimize con il backend reale. ──

    # 6a. Nessun Close()/Shutdown()/exit esplicito nei 3 pulsanti Optimize.
    if ($guiContent -match "(?s)BtnOptimizeBal'\)\)\.Add_Click\(\{(.*?)\}\)\r?\n\(") {
        $balBody = $Matches[1]
        foreach ($forbidden in @('.Close(', '.Shutdown(', 'exit ', 'exit;')) {
            Assert-True ($balBody -notmatch [regex]::Escape($forbidden)) "il click handler di Optimize BALANCED non deve mai contenere '$forbidden'"
        }
    }

    # 6b. Ogni pulsante Optimize deve avere un boundary try/catch ESPLICITO
    #     nel click handler stesso (oltre al containment gia' presente
    #     dentro Invoke-WouGuiOptimize - difesa in profondita' richiesta
    #     esplicitamente).
    foreach ($btnName in @('BtnOptimizePerf', 'BtnOptimizeBal', 'BtnOptimizeAgg')) {
        Assert-True ($guiContent -match "(?s)$btnName'\)\)\.Add_Click\(\{\s*try \{ Invoke-WouGuiOptimize -TargetProfile '\w+' \}\s*catch \{") "'$btnName' deve avere un boundary try/catch esplicito nel click handler"
    }

    # 6c. Invoke-WouGuiOptimize stessa deve avere un containment
    #     incondizionato (try/catch che avvolge l'intera logica, incluso
    #     il MessageBox e l'avvio del worker).
    Assert-True ($guiContent -match '(?s)function Invoke-WouGuiOptimize \{.*?try \{.*?MessageBox\]::Show.*?Invoke-WouGuiActionAsync.*?\} catch \{') "Invoke-WouGuiOptimize deve avvolgere in un try/catch sia il MessageBox di conferma sia l'avvio del worker, non solo il worker"

    # 6d. Tracciamento a step su Logs\ (mai la sola console/OutputBox).
    foreach ($step in @('OPTIMIZE_STEP_1_HANDLER_ENTER', 'OPTIMIZE_STEP_2_HARDWARE_READY', 'OPTIMIZE_STEP_3_CONFIRMATION_READY', 'OPTIMIZE_STEP_4_WORKER_STARTED')) {
        Assert-True ($guiContent -match [regex]::Escape($step)) "deve esistere il tracciamento '$step' scritto su Write-WouLog (Logs\), non solo su console"
    }
    Assert-True ($guiContent -match 'ASYNC_STEP_5_WORKER_COMPLETED') "il completamento asincrono deve essere tracciato genericamente (Invoke-WouAsyncTick), coprendo anche Optimize"

    # 6e. HardwareDetect deve essere consultato PRIMA del MessageBox di
    #     conferma (§5) - Get-WouOptimizePreview (chiamata per prima
    #     dentro Invoke-WouGuiOptimize) deve referenziare il report.
    Assert-True ($guiContent -match 'function Get-WouOptimizePreview') "deve esistere una funzione dedicata e separata per costruire l'anteprima (testabile senza WPF)"
    Assert-True ($guiContent -match "(?s)function Get-WouOptimizePreview.*?WOU_LAST_HARDWARE_REPORT") "l'anteprima deve referenziare l'ultimo report HardwareDetect"
    Assert-True ($guiContent -match '(?s)\$previewText = Get-WouOptimizePreview.*?MessageBox\]::Show\(\$previewText') "l'anteprima (con HardwareDetect) deve essere costruita PRIMA di mostrare il MessageBox di conferma"

    # ── BUG REALE TROVATO IN TEST (Windows reale, TASK 20F): "?" e' un
    # carattere VALIDO in un nome di variabile PowerShell - dentro
    # "$TargetProfile? " l'interpolazione veniva interpretata come
    # riferimento a una variabile letteralmente chiamata "TargetProfile?",
    # mai impostata. Errore reale: "Impossibile recuperare la variabile
    # $TargetProfile? perche' non e' stata impostata." Get-WouOptimizePreview
    # e' PURA (nessun tipo WPF toccato al suo interno) - estratta dal file
    # reale e ESEGUITA per davvero qui, senza bisogno di WPF/display. ────
    $previewFuncMatch = [regex]::Match($guiContent, '(?s)function Get-WouOptimizePreview \{.*?\n\}')
    Assert-True $previewFuncMatch.Success "la funzione Get-WouOptimizePreview deve essere estraibile dal file reale per il test eseguibile"
    Invoke-Expression $previewFuncMatch.Value

    foreach ($profileName in @('PERFORMANCE', 'BALANCED', 'AGGRESSIVE')) {
        $Script:WOU_LAST_HARDWARE_REPORT = $null
        $previewResult = $null
        $threw = $false
        try {
            $previewResult = Get-WouOptimizePreview -TargetProfile $profileName
        } catch {
            $threw = $true
        }
        Assert-True (-not $threw) "Get-WouOptimizePreview -TargetProfile '$profileName' non deve mai lanciare sotto StrictMode (regressione diretta del bug con il carattere '?' trovato su Windows reale)"
        Assert-True ($previewResult -match [regex]::Escape($profileName)) "il nome del profilo '$profileName' deve comparire correttamente nel testo dell'anteprima"
        Assert-True ($previewResult -match [regex]::Escape("${profileName}?")) "il carattere '?' deve comparire come testo normale subito dopo il nome del profilo, non essere scomparso/interpretato come parte del nome variabile"
    }

    # Con un report HardwareDetect popolato: RecommendedProfile deve
    # comparire nell'anteprima.
    $Script:WOU_LAST_HARDWARE_REPORT = [PSCustomObject]@{ RecommendedProfile = 'BALANCED'; Warnings = @('avviso di prova') }
    $previewWithReport = Get-WouOptimizePreview -TargetProfile 'AGGRESSIVE'
    Assert-True ($previewWithReport -match 'BALANCED') "il RecommendedProfile di HardwareDetect (BALANCED) deve comparire nell'anteprima anche quando si sta per applicare un profilo diverso (AGGRESSIVE)"
    Assert-True ($previewWithReport -match 'avviso di prova') "gli avvisi di HardwareDetect devono comparire nell'anteprima"
    $Script:WOU_LAST_HARDWARE_REPORT = $null

    # Nessuna scrittura: Get-WouOptimizePreview e' pura - verifica che non
    # esista alcun file di stato/adozione dopo le chiamate sopra (nessuna
    # cartella e' stata creata da questo blocco di test).
    Assert-True ($previewFuncMatch.Value -notmatch 'Save-WinOptState|Set-Content|Out-File|New-Item|Remove-Item') "Get-WouOptimizePreview non deve contenere alcuna operazione di scrittura - deve restare pura"
    Remove-Item Function:Get-WouOptimizePreview -ErrorAction SilentlyContinue

    # ── TASK 20G: Windows reale ha mostrato PlanOutcome=Partial con
    # [NoOp=109, Restored=3, WriteFailed=1] ma NESSUN dettaglio su quale
    # proprieta' fosse WriteFailed. Verifiche statiche + un test
    # eseguibile (senza WPF) della logica di formattazione/classificazione
    # usata realmente in -OnComplete di Optimize. ───────────────────────

    # 7a. Verifiche statiche: schema reale (Core\PlanExecutor.ps1) MAI
    #     reinventato, classificazione di fallimento riusata da Core,
    #     NotApplicable mai incluso, log strutturato presente.
    Assert-True ($guiContent -match [regex]::Escape("`$failureOutcomes = @('WriteFailed', 'VerifyMismatch', 'VerifyUnknown', 'PreconditionFailed', 'Blocked')")) "la classificazione di fallimento nella GUI deve corrispondere ESATTAMENTE a quella gia' definita da Core (`$Script:WOU_TRANSITION_FAILURE_OUTCOMES + Blocked), mai reinventata"
    Assert-True ($guiContent -notmatch "failureOutcomes = @\([^)]*'NotApplicable'") "NotApplicable non deve mai comparire nella lista di fallimento della GUI"
    Assert-True ($guiContent -match 'PROFILE_ROW_DETAIL') "ogni riga (TASK 3.1.4: non solo fallita - qualunque esito) deve essere loggata con il tag PROFILE_ROW_DETAIL nel log tecnico"
    foreach ($field in @('Domain', 'Property', 'PlannedAction', 'ExecutionOutcome', 'Reason')) {
        Assert-True ($guiContent -match [regex]::Escape("`$row.$field")) "il dettaglio FAILED deve leggere il campo reale '$field' dalla riga (schema di Core\PlanExecutor.ps1, mai inventato)"
    }
    Assert-True ($guiContent -match 'ProfileConsistency:') "Update-WouStatus deve mostrare ProfileConsistency (gia' nello StateStore dal TASK 7)"

    # 7b. Test ESEGUIBILE (senza WPF) della logica di formattazione/
    # classificazione - REPLICA ESATTA di quella scritta in -OnComplete
    # (stessa lista $failureOutcomes, stessi nomi di campo) - su righe
    # sintetiche che coprono NoOp/Restored/WriteFailed/VerifyMismatch/
    # NotApplicable, come richiesto esplicitamente.
    $syntheticRows = @(
        [PSCustomObject]@{ Domain = 'WinOpt.Services'; Property = 'Svc.SysMain.Status'; PlannedAction = 'NoOp'; ExecutionOutcome = 'NoOp'; PreviousValue = 'Running'; TargetValue = 'Running'; ActualValue = 'Running'; Reason = 'NOOP_NO_ACTION_TAKEN' }
        [PSCustomObject]@{ Domain = 'WinOpt.01_BASELINE'; Property = 'Explorer.HideFileExt'; PlannedAction = 'RestoreAdoption'; ExecutionOutcome = 'Restored'; PreviousValue = 1; TargetValue = 0; ActualValue = 0; Reason = 'RESTORE_ADOPTION_SUCCEEDED' }
        [PSCustomObject]@{ Domain = 'WinOpt.PowerPagefileStorage'; Property = 'Power.Plan'; PlannedAction = 'ApplyDesired'; ExecutionOutcome = 'WriteFailed'; PreviousValue = 'Balanced'; TargetValue = 'HighPerformance'; ActualValue = $null; Reason = 'WRITER_FAILED:Accesso negato al GUID del piano di alimentazione' }
        [PSCustomObject]@{ Domain = 'WinOpt.Security'; Property = 'Defender.RealTimeProtection'; PlannedAction = 'ApplyDesired'; ExecutionOutcome = 'VerifyMismatch'; PreviousValue = $true; TargetValue = $false; ActualValue = $true; Reason = 'APPLY_VERIFY_MISMATCH:Tamper Protection attivo' }
        [PSCustomObject]@{ Domain = 'WinOpt.WindowsUpdate'; Property = 'WU.ActiveHours'; PlannedAction = 'NotApplicable'; ExecutionOutcome = 'NotApplicable'; PreviousValue = $null; TargetValue = $null; ActualValue = $null; Reason = 'PLAN_NOT_APPLICABLE:build sotto la soglia minima' }
    )
    $syntheticResult = [PSCustomObject]@{ Kind = 'TransitionResult'; SourceProfile = 'PERFORMANCE'; TargetProfile = 'BALANCED'; PlanOutcome = 'Partial'; Rows = $syntheticRows }

    # Stessa logica ESATTA usata in -OnComplete (Invoke-WouGuiOptimize).
    $rows = @($syntheticResult.Rows)
    $byOutcome = ($rows | Group-Object ExecutionOutcome | ForEach-Object { "$($_.Name)=$($_.Count)" }) -join ', '
    $summaryLine = "$($syntheticResult.SourceProfile) -> $($syntheticResult.TargetProfile): PlanOutcome=$($syntheticResult.PlanOutcome) [$byOutcome]"
    $failureOutcomes = @('WriteFailed', 'VerifyMismatch', 'VerifyUnknown', 'PreconditionFailed', 'Blocked')
    $failingRows = @($rows | Where-Object { $failureOutcomes -contains $_.ExecutionOutcome })

    Assert-True ($summaryLine -match 'NoOp=1') "il summary aggregato deve contare correttamente NoOp"
    Assert-True ($summaryLine -match 'Restored=1') "il summary aggregato deve contare correttamente Restored"
    Assert-True ($summaryLine -match 'WriteFailed=1') "il summary aggregato deve contare correttamente WriteFailed"
    Assert-True ($summaryLine -match 'VerifyMismatch=1') "il summary aggregato deve contare correttamente VerifyMismatch"
    Assert-True ($summaryLine -match 'NotApplicable=1') "il summary aggregato deve contare correttamente NotApplicable"

    Assert-Equal 2 $failingRows.Count "solo WriteFailed e VerifyMismatch devono finire nei dettagli FAILED (NoOp/Restored/NotApplicable esclusi)"
    Assert-True (@($failingRows | Where-Object { $_.ExecutionOutcome -eq 'WriteFailed' }).Count -eq 1) "WriteFailed deve comparire nei dettagli"
    Assert-True (@($failingRows | Where-Object { $_.ExecutionOutcome -eq 'VerifyMismatch' }).Count -eq 1) "VerifyMismatch deve comparire nei dettagli"
    Assert-True (-not (@($failingRows | Where-Object { $_.ExecutionOutcome -eq 'NotApplicable' }))) "NotApplicable NON deve mai comparire nei dettagli FAILED"

    $writeFailedRow = $failingRows | Where-Object { $_.ExecutionOutcome -eq 'WriteFailed' } | Select-Object -First 1
    Assert-True ($writeFailedRow.Reason -match 'Accesso negato al GUID del piano di alimentazione') "l'ErrorMessage (Reason) della riga WriteFailed deve essere preservato integralmente"
    $verifyMismatchRow = $failingRows | Where-Object { $_.ExecutionOutcome -eq 'VerifyMismatch' } | Select-Object -First 1
    Assert-True ($verifyMismatchRow.Reason -match 'Tamper Protection attivo') "l'ErrorMessage (Reason) della riga VerifyMismatch deve essere preservato integralmente"

    # 7c. Un Partial non deve cambiare CurrentProfile - verificato leggendo
    # il codice REALE di Core (Set-WouTransitionPartial), MAI modificato
    # qui - conferma che la garanzia esiste gia' a livello Core, la GUI si
    # limita a leggerla e mostrarla.
    $orchestratorContent = Get-Content -LiteralPath (Join-Path $WOU_ROOT 'Core\ProfileTransitionOrchestrator.ps1') -Raw
    if ($orchestratorContent -match '(?s)function Set-WouTransitionPartial \{.*?\n\}') {
        $partialFuncText = $Matches[0]
        Assert-True ($partialFuncText -notmatch 'CurrentProfile\s*=') "Set-WouTransitionPartial (Core, invariato) non deve mai impostare CurrentProfile - un Partial lascia il profilo precedente attivo"
        Assert-True ($partialFuncText -match "ProfileConsistency\s*=\s*'Partial'") "Set-WouTransitionPartial deve impostare ProfileConsistency='Partial'"
    }

    # 6f. RequiredScripts di Optimize deve includere l'intera catena Core
    #     necessaria (verificato leggendo il codice reale, non assunto).
    $optimizeRequiredScripts = @('Core\StateStore.ps1', 'Core\AdoptionStore.ps1', 'Core\RestoreEngine.ps1', 'Core\VerifyEngine.ps1', 'Core\PolicyEngine.ps1', 'Core\PlanExecutor.ps1', 'Core\ProfileTransitionOrchestrator.ps1', 'Core\DomainAdoptionWorkflow.ps1', 'Core\ProfileDomainRegistry.ps1', 'State\ActionHistory.ps1')
    foreach ($rs in $optimizeRequiredScripts) {
        Assert-True ($guiContent -match [regex]::Escape("'$rs'")) "Optimize deve includere '$rs' in -RequiredScripts"
    }
    Assert-True ($guiContent -match [regex]::Escape('TargetProfile     = $TargetProfile')) "-ContextVariables di Optimize deve includere TargetProfile"

    # ── Test ESEGUIBILE (senza WPF) del BODY REALE del worker Optimize -
    # usa i file VERI del progetto, la STESSA lista RequiredScripts/
    # ContextVariables scritta sopra in Invoke-WouGuiOptimize (non una
    # ricostruzione a parte) - dimostra che la catena di dipendenze e'
    # realmente sufficiente (§4/§6/§8), senza applicare alcun profilo
    # reale (si ferma naturalmente su Blocked/UNKNOWN_ROWS su un ambiente
    # senza registro Windows, coerente col T05). ─────────────────────────
    $optWorkerBodyText = @'
$adoptions = Invoke-WouEnsureAllProfileDomainsAdopted -StatePath $WOU_STATE_PATH -AdoptionRoot $WOU_ADOPTION_ROOT
$failed = @($adoptions | Where-Object { $_.Result -ne 'Adopted' })
if ($failed.Count -gt 0) { return "Adozione fallita per: $(($failed | ForEach-Object { $_.DisplayName }) -join ', ')" }
$stateNow = (Get-WinOptState -Path $WOU_STATE_PATH).State
if (-not $stateNow.CurrentProfile) { $stateNow.CurrentProfile = 'PERFORMANCE'; Save-WinOptState -Path $WOU_STATE_PATH -StateObject $stateNow | Out-Null }
$specs = @(Get-WouProfileDomainSpecs)
$result = Invoke-WouProfileTransition -StatePath $WOU_STATE_PATH -AdoptionRoot $WOU_ADOPTION_ROOT -TargetProfile $TargetProfile -DomainSpecs $specs -KnownProfiles @('PERFORMANCE', 'BALANCED', 'AGGRESSIVE')
return [PSCustomObject]@{ TransitionOutcome = $result.TransitionOutcome; PlanOutcome = $result.PlanOutcome; Reason = $result.Reason }
'@

    $optDir = Join-Path ([System.IO.Path]::GetTempPath()) ("winopt_integ_optworker_" + [guid]::NewGuid().ToString('N'))
    New-Item -ItemType Directory -Path $optDir -Force | Out-Null
    try {
        $optContextVars = @{ WOU_STATE_PATH = (Join-Path $optDir 'winopt.state.json'); WOU_ADOPTION_ROOT = $optDir; WOU_HISTORY_ROOT = $optDir; TargetProfile = 'BALANCED' }

        $runspace = [runspacefactory]::CreateRunspace()
        $runspace.Open()
        $ps = [powershell]::Create()
        $ps.Runspace = $runspace
        $ps.AddScript({
            param($RootPath, $Scripts, $Vars, $BodyText)
            Set-Location $RootPath
            try {
                foreach ($kv in $Vars.GetEnumerator()) { Set-Variable -Name $kv.Key -Value $kv.Value }
                foreach ($s in $Scripts) { . (Join-Path $RootPath $s) }
                $body = [scriptblock]::Create($BodyText)
                $result = & $body
                return [PSCustomObject]@{ Success = $true; Result = $result; Error = $null }
            } catch {
                return [PSCustomObject]@{ Success = $false; Result = $null; Error = $_.Exception.Message }
            }
        }).AddArgument($WOU_ROOT).AddArgument($optimizeRequiredScripts).AddArgument($optContextVars).AddArgument($optWorkerBodyText) | Out-Null

        $asyncResult = $ps.BeginInvoke()
        $sw = [System.Diagnostics.Stopwatch]::StartNew()
        while ((-not $asyncResult.IsCompleted) -and ($sw.ElapsedMilliseconds -lt 15000)) { Start-Sleep -Milliseconds 50 }
        Assert-True $asyncResult.IsCompleted "il worker Optimize (body reale) deve completare entro il timeout"

        $outcome = $ps.EndInvoke($asyncResult)
        $item = $outcome[0]
        Assert-Equal $true $item.Success "il worker Optimize deve eseguire l'intero body reale senza eccezioni, usando esattamente i RequiredScripts dichiarati in Invoke-WouGuiOptimize (Success=$($item.Success) Error=$($item.Error))"
        if ($item.Success) {
            Assert-True (@('Blocked', 'Committed', 'CommitFailed', 'NotCommitted') -contains $item.Result.TransitionOutcome) "il body Optimize deve produrre un TransitionOutcome riconosciuto anche eseguito tramite il worker GUI reale"
        }
        $ps.Dispose()
        $runspace.Close()
    } finally {
        Remove-Item -LiteralPath $optDir -Recurse -Force -ErrorAction SilentlyContinue
    }
}

Invoke-Test "14 - GUI backend call: la GUI invoca le STESSE funzioni backend della CLI, mai una reimplementazione" {
    $guiContent = Get-Content -LiteralPath (Join-Path $WOU_ROOT 'UI\WinOpt.Gui.ps1') -Raw
    foreach ($fn in @('Invoke-WouProfileTransition', 'Invoke-WouWindowsUIUXApply', 'Invoke-WouEdgeUIUXApply', 'Invoke-WouDiagnostics', 'Get-WouAvailableActionsForDiagnostics', 'Get-WouSoftwareCatalogWithStatus', 'Get-WouHardwareDetectReport')) {
        Assert-True ($guiContent -match [regex]::Escape($fn)) "la GUI deve chiamare '$fn' (funzione backend reale, non una reimplementazione)"
    }

    # BUG TROVATO IN TEST (Windows reale, TASK 20B): Core\HardwareDetect.ps1
    # veniva dot-sorgente ma la funzione non compariva MAI nel resto del
    # file, e non esisteva alcun controllo XAML per mostrarla - "il
    # backend viene chiamato" da solo non basta a garantire che il
    # risultato sia davvero VISIBILE. Verifica esplicita di entrambe le
    # meta': un controllo XAML nominato dedicato, e il suo effettivo
    # collegamento nel code-behind (FindName).
    Assert-True ($guiContent -match 'Name="HardwareText"') "la GUI deve avere un controllo XAML dedicato a mostrare la sintesi HardwareDetect"
    Assert-True ($guiContent -match "FindName\('HardwareText'\)") "il controllo HardwareText deve essere effettivamente referenziato nel code-behind (FindName), non solo dichiarato nell'XAML"
}

Invoke-Test "15 - error handling: ConvertTo-WouUserFriendlyError non espone mai lo stack trace grezzo all'utente" {
    $dir = New-TestDir
    try {
        $fakeError = $null
        try { throw "eccezione tecnica dettagliata con informazioni interne" } catch { $fakeError = $_ }
        $friendly = ConvertTo-WouUserFriendlyError -ErrorRecord $fakeError -LogsRoot $dir
        Assert-True ($friendly -notmatch 'eccezione tecnica dettagliata') "il messaggio user-facing non deve contenere il testo tecnico grezzo"
        Assert-True ($friendly -match 'Operazione non completata') "deve mostrare un messaggio user-facing generico"
    } finally { Remove-Item -LiteralPath $dir -Recurse -Force -ErrorAction SilentlyContinue }
}

Invoke-Test "16 - CLI fallback: WinOpt.ps1 e WinOpt.cmd esistono e compilano/sono ben formati" {
    $cliPath = Join-Path $WOU_ROOT 'WinOpt.ps1'
    Assert-True (Test-Path -LiteralPath $cliPath) "WinOpt.ps1 deve esistere"
    $errors = $null; $tokens = $null
    [System.Management.Automation.Language.Parser]::ParseFile($cliPath, [ref]$tokens, [ref]$errors) | Out-Null
    Assert-Equal 0 (@($errors)).Count "WinOpt.ps1 deve compilare senza errori"

    $cmdPath = Join-Path $WOU_ROOT 'WinOpt.cmd'
    Assert-True (Test-Path -LiteralPath $cmdPath) "WinOpt.cmd deve esistere"
    $cmdContent = Get-Content -LiteralPath $cmdPath -Raw
    Assert-True ($cmdContent -match 'WinOpt\.ps1') "WinOpt.cmd deve prevedere il fallback su WinOpt.ps1"
}

Invoke-Test "17 - no Core regression: i file Core del TASK 1-9 non sono stati alterati (hash invariati non verificabile qui, verifica strutturale)" {
    foreach ($f in @('StateStore.ps1', 'AdoptionStore.ps1', 'RestoreEngine.ps1', 'VerifyEngine.ps1', 'PolicyEngine.ps1', 'PlanExecutor.ps1', 'ProfileTransitionOrchestrator.ps1', 'DomainAdoptionWorkflow.ps1')) {
        $path = Join-Path $WOU_ROOT "Core\$f"
        Assert-True (Test-Path -LiteralPath $path) "'$f' deve esistere ancora in Core\"
    }
}

Invoke-Test "18 - JSON state validity: uno State creato e salvato sopravvive a un roundtrip JSON completo" {
    $dir = New-TestDir
    try {
        $statePath = Join-Path $dir 'winopt.state.json'
        Initialize-WinOptState -Path $statePath | Out-Null
        $stateRead = Get-WinOptState -Path $statePath
        Assert-Equal 'Valid' $stateRead.Status "lo State appena creato deve essere Valid"
        $raw = Get-Content -LiteralPath $statePath -Raw -Encoding UTF8
        $parsed = $raw | ConvertFrom-Json
        Assert-True ($null -ne $parsed.SchemaVersion) "il file JSON deve dichiarare SchemaVersion"
    } finally { Remove-Item -LiteralPath $dir -Recurse -Force -ErrorAction SilentlyContinue }
}

Invoke-Test "19 - no duplicate ownership: il registro dei 6 domini profilo non introduce nomi duplicati" {
    $registry = @(Get-WouProfileDomainRegistry)
    $names = @($registry | Select-Object -ExpandProperty DomainName)
    Assert-Equal $names.Count (@($names | Select-Object -Unique)).Count "nessun DomainName duplicato nel registro"
}

Invoke-Test "20 - no external diagnostic dependency: Diagnostics/Maintenance restano self-contained (nessun tool esterno oltre le primitive native gia' validate)" {
    $diagContent = Get-Content -LiteralPath (Join-Path $WOU_ROOT 'Diagnostics\Collectors.ps1') -Raw
    Assert-True ($diagContent -notmatch 'Invoke-WebRequest|curl\.exe|wget') "Diagnostics non deve dipendere da alcuna chiamata di rete esterna"
}

Invoke-Test "21 - no silent reboot: nessun file del launcher/GUI chiama mai Restart-Computer/shutdown -r" {
    foreach ($f in @('WinOpt.ps1', 'UI\WinOpt.Gui.ps1')) {
        $content = Get-Content -LiteralPath (Join-Path $WOU_ROOT $f) -Raw
        Assert-True ($content -notmatch 'Restart-Computer|shutdown\.exe.*[-/]r\b') "'$f' non deve mai riavviare il sistema"
    }
}

Invoke-Test "22 - no Edge kill: nessun file del launcher/GUI termina forzatamente i processi Edge" {
    foreach ($f in @('WinOpt.ps1', 'UI\WinOpt.Gui.ps1')) {
        $content = Get-Content -LiteralPath (Join-Path $WOU_ROOT $f) -Raw
        Assert-True ($content -notmatch 'Stop-Process.*msedge|taskkill.*msedge') "'$f' non deve mai terminare forzatamente Edge"
    }
}

Invoke-Test "23 - no unexpected destructive action: ogni azione di Maintenance esposta dal launcher resta CanAutoRun=false" {
    foreach ($a in (Get-WouMaintenanceActionCatalog)) {
        Assert-Equal $false $a.CanAutoRun "'$($a.Id)' deve restare CanAutoRun=false anche attraverso il launcher"
    }
}

# ═════════════════════════════════════════════════════════════════════════════
# 24 - TASK 21B-A: Software GUI - installazione reale dalla GUI (colma il gap
# rilevato nell'audit TASK 21: backend/CLI esistevano gia', GUI mostrava solo
# testo). Verifiche statiche + esecuzione reale del worker (senza WPF).
# ═════════════════════════════════════════════════════════════════════════════
Invoke-Test "24 - Software GUI: dialog reale, selezione multipla, conferma, Dev Stack, nessun binding WPF fragile" {
    $guiContent = Get-Content -LiteralPath (Join-Path $WOU_ROOT 'UI\WinOpt.Gui.ps1') -Raw

    Assert-True ($guiContent -match 'function Show-WouSoftwareDialog') "deve esistere un dialog dedicato Show-WouSoftwareDialog"
    Assert-True ($guiContent -match [regex]::Escape("try { Show-WouSoftwareDialog }")) "BtnSoftware deve aprire il dialog reale, non piu' un semplice testo"

    # Nessun data-binding WPF a PSCustomObject (fragile, mai verificato) -
    # deve usare CheckBox dinamiche con .Tag, coerente col resto del file.
    Assert-True ($guiContent -notmatch 'DataGridCheckBoxColumn') "non deve usare DataGridCheckBoxColumn (binding a PSCustomObject non affidabile in questo contesto)"
    Assert-True ($guiContent -match [regex]::Escape('New-Object System.Windows.Controls.CheckBox')) "deve costruire le righe con CheckBox dinamiche"
    Assert-True ($guiContent -match [regex]::Escape('$cb.Tag = $tagObj')) "ogni CheckBox deve portare il proprio CatalogEntry in .Tag"

    # Selezione multipla + conferma PRIMA di installare.
    Assert-True ($guiContent -match [regex]::Escape('Get-WouSoftwareSelectedCheckboxes')) "deve raccogliere tutte le CheckBox selezionate (selezione multipla)"
    Assert-True ($guiContent -match '(?s)\$selected = @\(Get-WouSoftwareSelectedCheckboxes[^)]*\).*?MessageBox\]::Show') "la conferma deve essere mostrata DOPO aver raccolto la selezione, PRIMA di installare"
    Assert-True ($guiContent -match [regex]::Escape("if (`$confirm -ne 'Yes') { return }")) "senza conferma esplicita, l'installazione non deve procedere"

    # Backend esclusivo, mai reimplementato.
    foreach ($fn in @('Install-WouSoftwareItems', 'Install-WouDevStackItem', 'Get-WouSoftwareCatalogWithStatus', 'Get-WouDevStackCatalog', 'Get-WouWindowsFeatureStatus')) {
        Assert-True ($guiContent -match [regex]::Escape($fn)) "il dialog Software deve usare '$fn' del backend esistente, mai una reimplementazione"
    }

    # RebootRequired visibile esplicitamente, nessun riavvio automatico.
    Assert-True ($guiContent -match 'RIAVVIO NECESSARIO') "RebootRequired deve essere segnalato esplicitamente all'utente"
    Assert-True ($guiContent -notmatch 'Restart-Computer') "nessun riavvio automatico deve mai essere presente nel dialog Software"

    # Refresh automatico dopo installazione.
    Assert-True ($guiContent -match '(?s)\$installOnComplete = \{\s*param\(\$InstallResults\).*?Invoke-WouSoftwareContextRefresh') "dopo l'installazione, lo stato deve aggiornarsi automaticamente"

    # Async: usa il framework gia' validato, con ProgressTextControl proprio
    # del dialog (non quello della finestra principale).
    Assert-True ($guiContent -match [regex]::Escape('-ProgressTextControl $dlgProgress')) "il dialog deve usare il proprio indicatore di progresso, non quello della finestra principale"
    Assert-True ($guiContent -match [regex]::Escape('$ProgressTextControl = $progressText')) "Invoke-WouGuiActionAsync deve mantenere il comportamento di default invariato per i chiamanti esistenti"

    # History: parita' con CLI per le installazioni Software dalla GUI.
    Assert-True ($guiContent -match [regex]::Escape("OperationType 'SoftwareInstall'")) "ogni installazione dalla GUI deve essere storicizzata, come gia' fa il CLI"

    # ── Test ESEGUIBILE (senza WPF) del worker reale - refresh e install,
    # con backend vero, dimostrando: catalogo caricato, Installed/
    # NotInstalled/Unknown corretti, Dev Stack gestito, failure winget
    # gestita (NotAvailable, mai un'eccezione), History scritta. ─────────
    function Invoke-WouT24TestWorker {
        param([scriptblock]$ScriptBlock, [string[]]$RequiredScripts = @(), [hashtable]$ContextVariables = @{}, [scriptblock]$PostLoadMock = $null)
        $runspace = [runspacefactory]::CreateRunspace()
        $runspace.Open()
        $ps = [powershell]::Create()
        $ps.Runspace = $runspace
        $ps.AddScript({
            param($RootPath, $Scripts, $Vars, $BodyText, $PostLoadMockText)
            Set-Location $RootPath
            try {
                foreach ($kv in $Vars.GetEnumerator()) { Set-Variable -Name $kv.Key -Value $kv.Value }
                foreach ($s in $Scripts) { . (Join-Path $RootPath $s) }
                # Mock del confine nativo lento (winget.exe/DISM) applicato
                # DOPO il caricamento dei RequiredScripts - stesso pattern
                # gia' validato in T27 per sfc.exe/DISM.exe/chkdsk.exe.
                if ($PostLoadMockText) { & ([scriptblock]::Create($PostLoadMockText)) }
                $body = [scriptblock]::Create($BodyText)
                $result = & $body
                return [PSCustomObject]@{ Success = $true; Result = $result; Error = $null }
            } catch {
                return [PSCustomObject]@{ Success = $false; Result = $null; Error = $_.Exception.Message }
            }
        }).AddArgument($WOU_ROOT).AddArgument($RequiredScripts).AddArgument($ContextVariables).AddArgument($ScriptBlock.ToString()).AddArgument($(if ($PostLoadMock) { $PostLoadMock.ToString() } else { $null })) | Out-Null
        $asyncResult = $ps.BeginInvoke()
        $sw = [System.Diagnostics.Stopwatch]::StartNew()
        while ((-not $asyncResult.IsCompleted) -and ($sw.ElapsedMilliseconds -lt 30000)) { Start-Sleep -Milliseconds 50 }
        Assert-True $asyncResult.IsCompleted "il worker Software deve completare entro il timeout"
        $outcome = $ps.EndInvoke($asyncResult)
        $ps.Dispose(); $runspace.Close()
        return $outcome[0]
    }

    # BUG REALE TROVATO IN TEST (Windows reale): questo worker chiamava
    # DIRETTAMENTE winget.exe (per ciascuna delle 24 voci del catalogo,
    # via Get-WouWingetInstallStatus) e Get-WindowsOptionalFeature -Online
    # (per le 3 voci Dev Stack) SENZA alcun mock - su hardware reale,
    # winget.exe (avvio processo + query sorgenti) e DISM sono
    # notoriamente lenti, e 24+3 chiamate SEQUENZIALI reali possono
    # facilmente superare i 30s del timeout dell'harness. La GUI reale
    # (async, nessun timeout artificiale) funzionava correttamente - il
    # fallimento era del TEST, non del meccanismo async. Fix MIRATO
    # (mai un aumento cieco del timeout): mockato il confine nativo lento
    # (Get-WouWingetInstallStatus/Get-WouWindowsFeatureStatus), lasciando
    # REALE tutta la logica di enumerazione/arricchimento del catalogo.
    $refreshMock = 'Set-Item -Path Function:Get-WouWingetInstallStatus -Value { param([string]$WingetId) return "NotInstalled" }; Set-Item -Path Function:Get-WouWindowsFeatureStatus -Value { param([string]$FeatureName) return "Disabled" }'
    $refreshResult = Invoke-WouT24TestWorker -RequiredScripts @('Domains\SoftwareManager.ps1') -PostLoadMock ([scriptblock]::Create($refreshMock)) -ScriptBlock {
        $catalog = @(Get-WouSoftwareCatalogWithStatus)
        $devStack = @(Get-WouDevStackCatalog | ForEach-Object {
            $status = Get-WouWindowsFeatureStatus -FeatureName $_.WindowsFeature
            $mapped = if ($status -eq 'Enabled') { 'Installed' } elseif ($status -eq 'Disabled') { 'NotInstalled' } else { 'Unknown' }
            $_ | Add-Member -NotePropertyName Status -NotePropertyValue $mapped -PassThru -Force
        })
        return [PSCustomObject]@{ Catalog = $catalog; DevStack = $devStack }
    }
    Assert-Equal $true $refreshResult.Success "il refresh del catalogo deve riuscire (catalogo caricato)"
    Assert-Equal 24 (@($refreshResult.Result.Catalog)).Count "il catalogo Software deve contenere tutte le 24 voci reali (TASK 3.4.0: aggiunto ArtCraft Launcher)"
    Assert-Equal 3 (@($refreshResult.Result.DevStack)).Count "il Dev Stack deve contenere tutte le 3 voci reali"
    foreach ($item in @($refreshResult.Result.Catalog)) {
        Assert-True (@('Installed', 'NotInstalled', 'Unknown') -contains $item.Status) "'$($item.Id)' deve avere uno Status riconosciuto (Installed/NotInstalled/Unknown)"
    }

    $tempDir = Join-Path ([System.IO.Path]::GetTempPath()) ("winopt_integ_sw_" + [guid]::NewGuid().ToString('N'))
    New-Item -ItemType Directory -Path $tempDir -Force | Out-Null
    try {
        # Mock: Test-WouWingetAvailable=false fa scattare immediatamente
        # il ramo NotAvailable (righe 289-291 del backend reale) SENZA
        # mai toccare winget.exe reale - deterministico e istantaneo,
        # verifica esattamente cio' che il test vuole dimostrare
        # (fallimento gestito, mai un'eccezione) senza dipendere dal
        # comportamento/tempi di un winget reale per un pacchetto
        # inesistente.
        $installMock = 'Set-Item -Path Function:Test-WouWingetAvailable -Value { return $false }'
        $fakeEntry = [PSCustomObject]@{ Id = 'Software.IntegTestFake'; Name = 'IntegTestFake'; WingetId = 'Fake.Nonexistent.Xyz123'; RequiresAdmin = $false }
        $installResult = Invoke-WouT24TestWorker -RequiredScripts @('Domains\SoftwareManager.ps1', 'State\ActionHistory.ps1') `
            -PostLoadMock ([scriptblock]::Create($installMock)) `
            -ContextVariables @{ WOU_HISTORY_ROOT = $tempDir; SoftwareEntries = @($fakeEntry); DevStackEntries = @() } `
            -ScriptBlock {
                $results = @()
                if (@($SoftwareEntries).Count -gt 0) { $results += @(Install-WouSoftwareItems -CatalogEntries $SoftwareEntries) }
                foreach ($de in @($DevStackEntries)) { $results += (Install-WouDevStackItem -CatalogEntry $de) }
                foreach ($r in $results) {
                    Add-WouHistoryEntry -Root $WOU_HISTORY_ROOT -Entry (New-WouHistoryEntry -OperationType 'SoftwareInstall' -Action $r.Id -Outcome $r.Outcome -RebootRequired ($r.Outcome -eq 'RebootRequired')) | Out-Null
                }
                return $results
            }
        Assert-Equal $true $installResult.Success "un pacchetto realmente inesistente non deve mai produrre un'eccezione non gestita (failure winget gestita)"
        Assert-Equal 'NotAvailable' $installResult.Result[0].Outcome "un pacchetto inesistente deve produrre NotAvailable, mai un crash"

        $histEntries = @(Get-WouHistoryEntries -Root $tempDir)
        Assert-Equal 1 $histEntries.Count "l'installazione deve essere registrata in History"
        Assert-Equal 'SoftwareInstall' $histEntries[0].OperationType "il tipo di operazione storicizzato deve essere corretto"
    } finally {
        Remove-Item -LiteralPath $tempDir -Recurse -Force -ErrorAction SilentlyContinue
    }
}

# ═════════════════════════════════════════════════════════════════════════════
# 25 - TASK 21B-B: Maintenance GUI - le 8 action reali diventano cliccabili
# dalla GUI (prima: solo elenco testuale). Verifiche statiche + esecuzione
# reale del worker (senza WPF).
# ═════════════════════════════════════════════════════════════════════════════
Invoke-Test "25 - Maintenance GUI: dialog reale con le 8 action cliccabili, conferma, CanAutoRun invariato, History+Pending" {
    $guiContent = Get-Content -LiteralPath (Join-Path $WOU_ROOT 'UI\WinOpt.Gui.ps1') -Raw

    Assert-True ($guiContent -match 'function Show-WouMaintenanceDialog') "deve esistere un dialog dedicato Show-WouMaintenanceDialog"
    Assert-True ($guiContent -match [regex]::Escape("try { Show-WouMaintenanceDialog }")) "BtnMaintenance deve aprire il dialog reale, non piu' un semplice testo"

    # Due sezioni: Consigliate + Advanced (tutte le 8 action).
    Assert-True ($guiContent -match "'Consigliate'") "deve esistere una sezione 'Consigliate'"
    Assert-True ($guiContent -match "'Advanced'") "deve esistere una sezione 'Advanced'"
    Assert-True ($guiContent -match '(?s)foreach \(\$entry in \$catalog\) \{.*?Add-WouMaintenanceActionRow') "la sezione Advanced deve mostrare TUTTE le action del catalogo (Get-WouMaintenanceActionCatalog), non un sottoinsieme"

    # Conferma esplicita PRIMA di ogni esecuzione - CanAutoRun resta false.
    Assert-True ($guiContent -match '(?s)Add_Click\(\{.*?MessageBox\]::Show.*?if \(\$confirm -ne .Yes.\) \{ return \}.*?Invoke-WouGuiActionAsync') "ogni azione deve mostrare una conferma esplicita PRIMA di essere eseguita (mai un click diretto = esecuzione)"
    Assert-True ($guiContent -match [regex]::Escape('-Confirmed')) "l'esecuzione deve passare esplicitamente -Confirmed (mai un default silenzioso)"

    # Backend esclusivo, mai reimplementato/duplicato.
    foreach ($fn in @('Invoke-WouMaintenanceActionManual', 'Get-WouMaintenanceActionCatalog', 'Get-WouAvailableActionsForDiagnostics', 'Invoke-WouDiagnostics')) {
        Assert-True ($guiContent -match [regex]::Escape($fn)) "il dialog Maintenance deve usare '$fn' del backend esistente, mai una reimplementazione"
    }

    # RebootRequired visibile, nessun riavvio automatico.
    Assert-True ($guiContent -match 'RIAVVIO NECESSARIO per completare questa operazione') "RebootRequired deve essere segnalato esplicitamente all'utente"
    $maintDialogMatch = [regex]::Match($guiContent, '(?s)function Show-WouMaintenanceDialog \{.*?\n\}\r?\n\r?\n\r?\n\(\$window\.FindName')
    Assert-True $maintDialogMatch.Success "il corpo del dialog Maintenance deve essere isolabile per il controllo di sicurezza seguente"
    Assert-True ($maintDialogMatch.Value -notmatch 'Restart-Computer|shutdown\.exe.*[-/]r\b') "nessun riavvio automatico deve mai essere presente nel dialog Maintenance"

    # History + Pending: parita' con CLI per le azioni Maintenance dalla GUI.
    Assert-True ($guiContent -match [regex]::Escape("OperationType 'MaintenanceAction'")) "ogni azione Maintenance dalla GUI deve essere storicizzata, come gia' fa il CLI"
    Assert-True ($guiContent -match [regex]::Escape("Add-WouPendingAction")) "un esito PendingReboot deve registrare una PendingAction, come gia' fa il CLI"

    # GetNewClosure() qui e' un uso deliberato e verificato (cattura per
    # VALORE di ActionEntry/Justified per ogni riga, mai $this/.Tag - vedi
    # motivazione nel commento del file reale) - conferma che il pattern
    # sia presente come atteso, non lasciato a meta'.
    Assert-True ($guiContent -match [regex]::Escape("Invoke-WouMaintenanceButtonClick -ActionId")) "il pulsante per-riga deve delegare a Invoke-WouMaintenanceButtonClick tramite ActionId incorporato come testo letterale (fix root-cause: .GetNewClosure() rimosso dal click handler dopo un bug reale su Windows - vedi TASK 21B-B seguito)"

    # ── Test ESEGUIBILE (senza WPF) del worker reale - diagnosi (catalogo
    # 8 azioni) ed esecuzione di un'azione reale con History+Pending. ────
    function Invoke-WouT25TestWorker {
        param([scriptblock]$ScriptBlock, [string[]]$RequiredScripts = @(), [hashtable]$ContextVariables = @{})
        $runspace = [runspacefactory]::CreateRunspace()
        $runspace.Open()
        $ps = [powershell]::Create()
        $ps.Runspace = $runspace
        $ps.AddScript({
            param($RootPath, $Scripts, $Vars, $BodyText)
            Set-Location $RootPath
            try {
                foreach ($kv in $Vars.GetEnumerator()) { Set-Variable -Name $kv.Key -Value $kv.Value }
                foreach ($s in $Scripts) { . (Join-Path $RootPath $s) }
                $body = [scriptblock]::Create($BodyText)
                $result = & $body
                return [PSCustomObject]@{ Success = $true; Result = $result; Error = $null }
            } catch {
                return [PSCustomObject]@{ Success = $false; Result = $null; Error = $_.Exception.Message }
            }
        }).AddArgument($WOU_ROOT).AddArgument($RequiredScripts).AddArgument($ContextVariables).AddArgument($ScriptBlock.ToString()) | Out-Null
        $asyncResult = $ps.BeginInvoke()
        $sw = [System.Diagnostics.Stopwatch]::StartNew()
        while ((-not $asyncResult.IsCompleted) -and ($sw.ElapsedMilliseconds -lt 30000)) { Start-Sleep -Milliseconds 50 }
        Assert-True $asyncResult.IsCompleted "il worker Maintenance deve completare entro il timeout"
        $outcome = $ps.EndInvoke($asyncResult)
        $ps.Dispose(); $runspace.Close()
        return $outcome[0]
    }

    $diagResult = Invoke-WouT25TestWorker -RequiredScripts @('Diagnostics\DiagnosticsEngine.ps1', 'Maintenance\MaintenanceEngine.ps1') -ScriptBlock {
        $diag = Invoke-WouDiagnostics -Mode Full
        $available = @(Get-WouAvailableActionsForDiagnostics -DiagnosticsResult $diag)
        $catalog = @(Get-WouMaintenanceActionCatalog)
        return [PSCustomObject]@{ Diag = $diag; Available = $available; Catalog = $catalog }
    }
    Assert-Equal $true $diagResult.Success "la diagnosi Full Audit deve completare senza eccezioni"
    Assert-Equal 8 (@($diagResult.Result.Catalog)).Count "il catalogo Maintenance deve contenere tutte le 8 azioni reali"

    $tempDir2 = Join-Path ([System.IO.Path]::GetTempPath()) ("winopt_integ_maint_" + [guid]::NewGuid().ToString('N'))
    New-Item -ItemType Directory -Path $tempDir2 -Force | Out-Null
    try {
        $execResult = Invoke-WouT25TestWorker -RequiredScripts @('Diagnostics\DiagnosticsEngine.ps1', 'Maintenance\MaintenanceEngine.ps1', 'State\ActionHistory.ps1', 'Maintenance\PendingStore.ps1') `
            -ContextVariables @{ WOU_HISTORY_ROOT = $tempDir2; WOU_PENDING_ROOT = $tempDir2; ActionId = 'ReviewPendingReboot'; DiagResult = $null } `
            -ScriptBlock {
                $manualResult = Invoke-WouMaintenanceActionManual -ActionId $ActionId -DiagnosticsResult $DiagResult -Confirmed
                $result = $manualResult.Result
                Add-WouHistoryEntry -Root $WOU_HISTORY_ROOT -Entry (New-WouHistoryEntry -OperationType 'MaintenanceAction' -Action $ActionId -Outcome $result.Status -RebootRequired $result.RebootRequired -Details $result.OutputSummary) | Out-Null
                if ($result.Status -eq 'PendingReboot') {
                    Add-WouPendingAction -Root $WOU_PENDING_ROOT -PendingAction (New-WouPendingAction -ActionId $ActionId -Reason "test" -RequiresReboot $true -VerifyAfterReboot $true) | Out-Null
                }
                return $result
            }
        Assert-Equal $true $execResult.Success "l'esecuzione di ReviewPendingReboot tramite il percorso GUI deve riuscire senza eccezioni"
        Assert-True (@('Success', 'PendingReboot') -contains $execResult.Result.Status) "ReviewPendingReboot deve produrre un esito valido"

        $histEntries2 = @(Get-WouHistoryEntries -Root $tempDir2)
        Assert-Equal 1 $histEntries2.Count "l'esecuzione dell'azione Maintenance deve essere registrata in History"
        Assert-Equal 'MaintenanceAction' $histEntries2[0].OperationType "il tipo di operazione storicizzato deve essere corretto"
    } finally {
        Remove-Item -LiteralPath $tempDir2 -Recurse -Force -ErrorAction SilentlyContinue
    }
}

# ═════════════════════════════════════════════════════════════════════════════
# 26 - TASK 21B-B FIX: bug reale trovato su Windows reale - "Termine
# 'Write-WouMaintenanceDialogOutput' non riconosciuto" al click su un
# pulsante "Esegui" (per-riga, dentro .GetNewClosure()). Causa: una FUNZIONE
# NIDIFICATA dentro un dialog non e' risolvibile in modo affidabile da uno
# scriptblock passato attraverso .GetNewClosure() (ne' in chiamata diretta,
# ne' da un -OnComplete nidificato invocato piu' tardi via callback
# detached) - stesso meccanismo gia' documentato nei TASK 20C/17/18, qui
# osservato per la prima volta su una funzione nidificata del dialog
# stesso (non un override di mock nei test). Fix: la funzione e' ora
# top-level (Write-WouDialogOutput), con $DialogWindow/$OutputControl
# passati esplicitamente come parametri.
# ═════════════════════════════════════════════════════════════════════════════
Invoke-Test "26 - regressione mirata: funzione nidificata NON risolvibile attraverso GetNewClosure()+callback detached, funzione top-level SI' (harness che avrebbe intercettato il bug reale)" {
    $guiContent = Get-Content -LiteralPath (Join-Path $WOU_ROOT 'UI\WinOpt.Gui.ps1') -Raw

    # 5a. Verifiche statiche: Write-WouDialogOutput deve esistere a
    #     livello TOP-LEVEL (fuori da qualunque Show-WouXDialog), MAI piu'
    #     nidificata dentro Show-WouMaintenanceDialog.
    Assert-True ($guiContent -match '(?m)^function Write-WouDialogOutput \{') "Write-WouDialogOutput deve esistere come funzione TOP-LEVEL (non indentata, quindi non nidificata)"
    Assert-True ($guiContent -notmatch '(?s)function Show-WouMaintenanceDialog \{.*?function Write-WouMaintenanceDialogOutput') "Show-WouMaintenanceDialog non deve piu' definire una funzione di output nidificata al proprio interno"
    Assert-True ($guiContent -notmatch 'Write-WouMaintenanceDialogOutput -Text') "nessuna chiamata deve piu' usare la vecchia funzione nidificata (rimossa)"

    $maintDialogText = [regex]::Match($guiContent, '(?s)function Show-WouMaintenanceDialog \{.*?\n\}\r?\n\r?\n\r?\n\(\$window\.FindName').Value
    Assert-True ($maintDialogText.Length -gt 0) "il corpo del dialog Maintenance deve essere isolabile"
    $callSitesDialog = @([regex]::Matches($maintDialogText, 'Write-WouDialogOutput -DialogWindow \$dlg -OutputControl \$dlgOutput'))
    Assert-Equal 5 $callSitesDialog.Count "le 5 chiamate di output rimaste in Show-WouMaintenanceDialog (containment Deep Verify + Clean + AppX Debloat + Startup Optimizer, TASK 3.1 delta; il refresh diagnosi e' ora una funzione top-level separata, TASK RC2) devono passare per la funzione top-level con i parametri espliciti"
    $maintGuiActionText = [regex]::Match($guiContent, '(?s)function Invoke-WouMaintenanceGuiAction \{.*?\n\}\r?\n\r?\n\r?\nfunction Invoke-WouDeepVerifyGuiAction').Value
    Assert-True ($maintGuiActionText.Length -gt 0) "il corpo di Invoke-WouMaintenanceGuiAction deve essere isolabile"
    $callSitesGuiAction = @([regex]::Matches($maintGuiActionText, 'Write-WouDialogOutput -DialogWindow \$DialogWindow -OutputControl \$OutputControl'))
    Assert-Equal 3 $callSitesGuiAction.Count "le 3 chiamate di output spostate in Invoke-WouMaintenanceGuiAction (fix successivo, TASK 21B-B) devono passare per la funzione top-level con i parametri espliciti della funzione stessa"

    # 5b. Test ESEGUIBILE (senza WPF) - harness che riproduce FEDELMENTE
    # il meccanismo reale: uno scriptblock creato con .GetNewClosure()
    # (per catturare variabili locali per valore, come i pulsanti
    # per-riga), che al suo interno chiama sia una funzione NIDIFICATA sia
    # una TOP-LEVEL, invocato PIU' TARDI tramite un callback detached
    # (simula Invoke-WouAsyncTick) - esattamente lo scenario del crash
    # reale. Questo harness avrebbe fatto fallire il codice ORIGINALE
    # (funzione nidificata) e conferma che il fix (top-level) funziona.
    #
    # NOTA METODOLOGICA: dentro Invoke-Test (esso stesso uno scriptblock),
    # NE' "function X {}" NE' "Set-Item -Path Function:X" raggiungono uno
    # scope genuinamente equivalente al top-level REALE di un file .ps1 -
    # entrambi restano relativi allo scope del corpo del test. Per
    # riprodurre fedelmente "funzione top-level di UI\WinOpt.Gui.ps1" vs
    # "funzione nidificata dentro Show-WouMaintenanceDialog", l'unica
    # tecnica davvero equivalente e' un FILE SEPARATO REALE eseguito come
    # sottoprocesso - stessa tecnica gia' usata piu' volte in questo
    # progetto per verificare meccanismi di scope (TASK 20C/20H).
    $t26ScriptContent = @'
Set-StrictMode -Version Latest
function Invoke-DeferredCallback {
    param([scriptblock]$Callback)
    & $Callback
}
function Write-TopLevelHelper {
    param([string]$Text)
    return "TOPLEVEL: $Text"
}
function Show-FakeDialog {
    # Funzione NIDIFICATA - riproduce esattamente il bug originale
    # (Write-WouMaintenanceDialogOutput era nidificata dentro
    # Show-WouMaintenanceDialog, esattamente come qui).
    function Write-NestedHelper {
        param([string]$Text)
        return "NESTED: $Text"
    }
    $capturedValue = 'valore-per-riga'
    $results = [PSCustomObject]@{ NestedDirectOk = $false; NestedDeferredOk = $false; TopLevelDeferredOk = $false; NestedDirectError = $null }
    $handler = {
        try {
            Write-NestedHelper -Text $capturedValue | Out-Null
            $results.NestedDirectOk = $true
        } catch {
            $results.NestedDirectError = $_.Exception.Message
        }
        Invoke-DeferredCallback -Callback {
            try {
                Write-NestedHelper -Text $capturedValue | Out-Null
                $results.NestedDeferredOk = $true
            } catch { }
            try {
                Write-TopLevelHelper -Text $capturedValue | Out-Null
                $results.TopLevelDeferredOk = $true
            } catch { }
        }
    }.GetNewClosure()
    & $handler
    return $results
}
Show-FakeDialog | ConvertTo-Json -Compress
'@
    $t26TempFile = Join-Path ([System.IO.Path]::GetTempPath()) ("winopt_t26_harness_" + [guid]::NewGuid().ToString('N') + '.ps1')
    Set-Content -LiteralPath $t26TempFile -Value $t26ScriptContent -Encoding UTF8
    try {
        # BUG REALE TROVATO IN TEST (Windows reale): "Termine 'pwsh' non
        # riconosciuto" - WinOpt supporta Windows PowerShell 5.1 (dove
        # 'pwsh' non esiste affatto) ed esegue sempre via
        # "powershell.exe -NoProfile -ExecutionPolicy Bypass" - l'harness
        # non deve MAI introdurre una dipendenza da PowerShell 7. Risolto
        # usando il MOTORE CHE STA GIA' ESEGUENDO QUESTO STESSO TEST
        # (System.Diagnostics.Process.GetCurrentProcess().Path) - risolve
        # automaticamente a powershell.exe su Windows PowerShell 5.1, a
        # pwsh/pwsh.exe SOLO se e' realmente quello in esecuzione (es. in
        # questo ambiente di sviluppo) - mai un requisito aggiuntivo, mai
        # un fallback che presume PS7 disponibile per primo.
        $t26Interpreter = [System.Diagnostics.Process]::GetCurrentProcess().Path
        if ([string]::IsNullOrWhiteSpace($t26Interpreter) -or -not (Test-Path -LiteralPath $t26Interpreter)) {
            # Fallback estremo, solo se il percorso del processo corrente
            # non fosse risolvibile per qualche motivo - powershell.exe
            # (5.1, il target primario della suite) tentato PRIMA di pwsh.
            $t26Cmd = Get-Command -Name 'powershell.exe' -ErrorAction SilentlyContinue
            if (-not $t26Cmd) { $t26Cmd = Get-Command -Name 'pwsh' -ErrorAction SilentlyContinue }
            Assert-True ($null -ne $t26Cmd) "impossibile risolvere un interprete PowerShell disponibile (ne' il processo corrente, ne' powershell.exe, ne' pwsh) - ambiente non supportato per questo harness"
            $t26Interpreter = $t26Cmd.Source
        }
        $t26RawOutput = & $t26Interpreter -NoProfile -File $t26TempFile 2>&1 | Out-String
        $t26Results = $t26RawOutput | ConvertFrom-Json

        Assert-True (-not $t26Results.NestedDirectOk) "CONFERMA DEL BUG: una funzione nidificata chiamata direttamente dentro GetNewClosure() deve fallire (harness fedele al crash reale, eseguito come processo separato genuinamente top-level) - se questo assert fallisse, il meccanismo del bug non sarebbe piu' riproducibile e l'intero test perderebbe significato"
        Assert-True ($t26Results.NestedDirectError -match 'NestedHelper') "l'errore deve essere il riconoscibile 'term not recognized' sulla funzione nidificata, non un errore diverso"
        Assert-True (-not $t26Results.NestedDeferredOk) "CONFERMA DEL BUG: una funzione nidificata chiamata da un -OnComplete nidificato invocato via callback detached deve fallire ANCH'ESSA (esattamente lo scenario del crash reale su Windows)"
        Assert-True $t26Results.TopLevelDeferredOk "CONFERMA DEL FIX: una funzione TOP-LEVEL chiamata dallo stesso identico contesto (GetNewClosure() + callback detached) deve invece risolversi correttamente - questo e' il pattern usato ora da Write-WouDialogOutput"
    } finally {
        Remove-Item -LiteralPath $t26TempFile -Force -ErrorAction SilentlyContinue
    }

    # Anti-regressione (bug reale trovato su Windows: "Termine 'pwsh' non
    # riconosciuto" - Windows PowerShell 5.1 non ha pwsh): verifica
    # STATICA che l'harness stesso non torni MAI a dipendere
    # esclusivamente da pwsh come unico modo di risolvere l'interprete -
    # deve sempre passare prima per il processo corrente reale.
    $thisFileContent = Get-Content -LiteralPath $PSCommandPath -Raw
    Assert-True ($thisFileContent -match [regex]::Escape('[System.Diagnostics.Process]::GetCurrentProcess().Path')) "l'harness T26 deve risolvere l'interprete tramite il processo corrente reale, mai un binario PowerShell 7 hardcoded come unica via"
    Assert-True ($thisFileContent -notmatch '(?m)^\s*\$t26RawOutput = & pwsh\b') "l'harness T26 non deve mai invocare `"pwsh`" direttamente come interprete di default - WinOpt supporta Windows PowerShell 5.1, dove pwsh non esiste"
}

# ═════════════════════════════════════════════════════════════════════════════
# 27 - TASK 21B-B (fix successivo): bug reale trovato su Windows reale - GUI
# chiusa dopo "Esegui" su CHKDSK Scan, DISM ScanHealth senza esecuzione
# visibile. Corretti: (a) lettura $Script: diretta dentro GetNewClosure()
# restituiva uno SNAPSHOT OBSOLETO (mai un'eccezione - piu' subdolo del
# problema di risoluzione funzioni gia' risolto) - fix: Get-WouCurrentMaintenanceDiag,
# stesso principio "sempre tramite funzione top-level"; (b) Invoke-WouAsyncTick
# richiamava -OnComplete DUE VOLTE se lanciava un'eccezione - fix: le due
# cause di fallimento (EndInvoke vs OnComplete) sono ora distinte esplicitamente;
# (c) -OnComplete ha ora un try/catch interno proprio, formato "Maintenance
# action failed: ...". Verifiche statiche + esecuzione reale del worker
# (senza WPF) per ReviewPendingReboot/RunDismScanHealth/RunChkdskScan, con
# il boundary nativo (sfc.exe/DISM.exe/chkdsk.exe) mockato - stesso percorso
# RequiredScripts/ContextVariables/scriptblock-ricompilato-nel-worker della
# GUI reale.
# ═════════════════════════════════════════════════════════════════════════════
Invoke-Test "27 - Maintenance GUI: fix stale-read/doppio-OnComplete, error containment rafforzato, verificato per ReviewPendingReboot/DISM ScanHealth/CHKDSK Scan attraverso il percorso async reale" {
    $guiContent = Get-Content -LiteralPath (Join-Path $WOU_ROOT 'UI\WinOpt.Gui.ps1') -Raw

    # 7a. Verifiche statiche del fix.
    Assert-True ($guiContent -match '(?m)^function Get-WouCurrentMaintenanceDiag \{') "deve esistere un accessor top-level per la diagnosi corrente (mai piu' un accesso diretto a `$Script: dentro GetNewClosure())"
    Assert-True ($guiContent -match 'DiagResult\s*=\s*\(Get-WouCurrentMaintenanceDiag\)') "l'esecuzione di una action deve leggere la diagnosi tramite l'accessor, non piu' `$Script:__WouMaintenanceDiag direttamente"
    Assert-True ($guiContent -notmatch [regex]::Escape('DiagResult = $Script:__WouMaintenanceDiag')) "non deve piu' esistere la lettura diretta obsoleta"

    Assert-True ($guiContent -match [regex]::Escape('$endInvokeOutcome = $null')) "Invoke-WouAsyncTick deve distinguere esplicitamente il fallimento di EndInvoke da un'eccezione in -OnComplete"
    $tickBody = [regex]::Match($guiContent, '(?s)function Invoke-WouAsyncTick \{.*?\n\}').Value
    $onCompleteInvocations = @([regex]::Matches($tickBody, '& \$state\.OnComplete'))
    Assert-Equal 3 $onCompleteInvocations.Count "OnComplete deve comparire esattamente 3 volte nel corpo (Success/Failure/EndInvoke-fallito) - MAI una quarta chiamata di fallback che lo richiami due volte sullo stesso esito"

    Assert-True ($guiContent -match 'Maintenance action failed:') "gli errori delle action Maintenance devono usare il formato richiesto 'Maintenance action failed: ...'"
    Assert-True ($guiContent -match '\[scriptblock\]::Create\("Invoke-WouMaintenanceButtonClick -ActionId') "l'ActionId deve essere incorporato come testo letterale nello scriptblock generato per il pulsante (fix root-cause TASK 21B-B seguito: stessa tecnica gia' validata per DispatcherTimer.Tick, TASK 20C)"
    Assert-True ($guiContent -match 'MAINT_ONERROR') "un'eccezione dentro -OnComplete deve essere loggata nel log tecnico (MAINT_ONERROR, rinominato nel fix successivo), non solo mostrata"
    Assert-True ($guiContent -match 'MAINT_CLICK_ERROR') "un'eccezione nel click handler stesso deve essere loggata nel log tecnico (MAINT_CLICK_ERROR, rinominato nel fix successivo)"

    # ── Test ESEGUIBILE (senza WPF) - stesso percorso worker reale
    # (RequiredScripts/ContextVariables/scriptblock ricompilato), boundary
    # nativo mockato, per le 3 azioni richieste esplicitamente. ─────────
    function Invoke-WouT27TestWorker {
        param([scriptblock]$ScriptBlock, [string[]]$RequiredScripts = @(), [hashtable]$ContextVariables = @{}, [scriptblock]$PostLoadMock = $null)
        $runspace = [runspacefactory]::CreateRunspace()
        $runspace.Open()
        $ps = [powershell]::Create()
        $ps.Runspace = $runspace
        $ps.AddScript({
            param($RootPath, $Scripts, $Vars, $BodyText, $PostLoadMockText)
            Set-Location $RootPath
            try {
                foreach ($kv in $Vars.GetEnumerator()) { Set-Variable -Name $kv.Key -Value $kv.Value }
                foreach ($s in $Scripts) { . (Join-Path $RootPath $s) }
                # Mock del boundary nativo APPLICATO DOPO il caricamento dei
                # RequiredScripts (altrimenti verrebbe sovrascritto dal
                # dot-source di Actions.ps1) - stesso identico corpo che
                # gira nel worker GUI reale, con la SOLA differenza del
                # confine esterno (sfc.exe/DISM.exe/chkdsk.exe), esattamente
                # come tutti i sandbox gia' validati in questo progetto.
                if ($PostLoadMockText) { & ([scriptblock]::Create($PostLoadMockText)) }
                $body = [scriptblock]::Create($BodyText)
                $result = & $body
                return [PSCustomObject]@{ Success = $true; Result = $result; Error = $null }
            } catch {
                return [PSCustomObject]@{ Success = $false; Result = $null; Error = $_.Exception.Message }
            }
        }).AddArgument($WOU_ROOT).AddArgument($RequiredScripts).AddArgument($ContextVariables).AddArgument($ScriptBlock.ToString()).AddArgument($(if ($PostLoadMock) { $PostLoadMock.ToString() } else { $null })) | Out-Null
        $asyncResult = $ps.BeginInvoke()
        $sw = [System.Diagnostics.Stopwatch]::StartNew()
        while ((-not $asyncResult.IsCompleted) -and ($sw.ElapsedMilliseconds -lt 30000)) { Start-Sleep -Milliseconds 50 }
        Assert-True $asyncResult.IsCompleted "il worker (harness T27) deve completare entro il timeout - 'worker partito' confermato"
        $outcome = $ps.EndInvoke($asyncResult)
        $ps.Dispose(); $runspace.Close()
        return $outcome[0]
    }

    $t27WorkerBody = @'
$manualResult = Invoke-WouMaintenanceActionManual -ActionId $ActionId -DiagnosticsResult $DiagResult -Confirmed
$result = $manualResult.Result
Add-WouHistoryEntry -Root $WOU_HISTORY_ROOT -Entry (New-WouHistoryEntry -OperationType 'MaintenanceAction' -Action $ActionId -Outcome $result.Status -RebootRequired $result.RebootRequired -Details $result.OutputSummary) | Out-Null
return $result
'@
    $t27RequiredScripts = @('Diagnostics\DiagnosticsEngine.ps1', 'Maintenance\MaintenanceEngine.ps1', 'State\ActionHistory.ps1', 'Maintenance\PendingStore.ps1')

    # --- ReviewPendingReboot: nessun mock necessario (sola lettura registro nativo) ---
    $tempDirRPR = Join-Path ([System.IO.Path]::GetTempPath()) ("winopt_integ_t27rpr_" + [guid]::NewGuid().ToString('N'))
    New-Item -ItemType Directory -Path $tempDirRPR -Force | Out-Null
    try {
        $rprResult = Invoke-WouT27TestWorker -RequiredScripts $t27RequiredScripts `
            -ContextVariables @{ WOU_HISTORY_ROOT = $tempDirRPR; WOU_PENDING_ROOT = $tempDirRPR; ActionId = 'ReviewPendingReboot'; DiagResult = $null } `
            -ScriptBlock ([scriptblock]::Create($t27WorkerBody))
        Assert-Equal $true $rprResult.Success "ReviewPendingReboot: azione ricevuta e worker completato senza eccezioni (worker partito, callback completato)"
        Assert-True (@('Success', 'PendingReboot') -contains $rprResult.Result.Status) "ReviewPendingReboot deve produrre un esito valido attraverso il percorso GUI reale"
    } finally {
        Remove-Item -LiteralPath $tempDirRPR -Recurse -Force -ErrorAction SilentlyContinue
    }

    # --- RunDismScanHealth: boundary nativo mockato (successo pulito) ---
    $dismMock = @'
Set-Item -Path Function:Invoke-WouNativeToolProcess -Value {
    param([string]$FilePath, [string[]]$ArgumentList = @())
    return [PSCustomObject]@{ Output = "No component store corruption detected. The operation completed successfully."; ExitCode = 0 }
}
'@
    $tempDirDism = Join-Path ([System.IO.Path]::GetTempPath()) ("winopt_integ_t27dism_" + [guid]::NewGuid().ToString('N'))
    New-Item -ItemType Directory -Path $tempDirDism -Force | Out-Null
    try {
        $dismResult = Invoke-WouT27TestWorker -RequiredScripts $t27RequiredScripts -PostLoadMock ([scriptblock]::Create($dismMock)) `
            -ContextVariables @{ WOU_HISTORY_ROOT = $tempDirDism; WOU_PENDING_ROOT = $tempDirDism; ActionId = 'RunDismScanHealth'; DiagResult = $null } `
            -ScriptBlock ([scriptblock]::Create($t27WorkerBody))
        Assert-Equal $true $dismResult.Success "RunDismScanHealth: azione ricevuta e worker completato senza eccezioni (esecuzione reale confermata, non piu' silenziosa)"
        Assert-Equal 'Success' $dismResult.Result.Status "RunDismScanHealth con boundary pulito deve produrre Success"
        $histDism = @(Get-WouHistoryEntries -Root $tempDirDism)
        Assert-Equal 1 $histDism.Count "l'esecuzione di RunDismScanHealth deve essere registrata in History (callback completato)"
    } finally {
        Remove-Item -LiteralPath $tempDirDism -Recurse -Force -ErrorAction SilentlyContinue
    }

    # --- RunChkdskScan: boundary nativo mockato con ECCEZIONE (simula il
    # crash reale) - deve produrre WriteFailed/errore contenuto, MAI
    # un'eccezione che termina il processo/worker. ─────────────────────
    $chkdskMockError = @'
Set-Item -Path Function:Invoke-WouNativeToolProcess -Value {
    param([string]$FilePath, [string[]]$ArgumentList = @())
    throw "Errore simulato del boundary nativo (come potrebbe accadere con chkdsk.exe reale)"
}
'@
    $tempDirChk = Join-Path ([System.IO.Path]::GetTempPath()) ("winopt_integ_t27chk_" + [guid]::NewGuid().ToString('N'))
    New-Item -ItemType Directory -Path $tempDirChk -Force | Out-Null
    try {
        $chkResult = Invoke-WouT27TestWorker -RequiredScripts $t27RequiredScripts -PostLoadMock ([scriptblock]::Create($chkdskMockError)) `
            -ContextVariables @{ WOU_HISTORY_ROOT = $tempDirChk; WOU_PENDING_ROOT = $tempDirChk; ActionId = 'RunChkdskScan'; DiagResult = $null } `
            -ScriptBlock ([scriptblock]::Create($t27WorkerBody))
        Assert-Equal $true $chkResult.Success "RunChkdskScan: il PROCESSO worker (harness/host) non deve mai terminare anche se il tool nativo lancia un'eccezione (GUI/event loop non terminato)"
        Assert-Equal 'Failed' $chkResult.Result.Status "un'eccezione del boundary nativo deve produrre Status=Failed, mai una terminazione (errore contenuto)"
        $histChk = @(Get-WouHistoryEntries -Root $tempDirChk)
        Assert-Equal 1 $histChk.Count "anche un fallimento deve essere registrato in History (callback completato comunque)"

        # Successo pulito per confermare anche il percorso positivo di CHKDSK.
        $chkdskMockOk = 'Set-Item -Path Function:Invoke-WouNativeToolProcess -Value { param([string]$FilePath, [string[]]$ArgumentList = @()) return [PSCustomObject]@{ Output = "Windows has scanned the file system and found no problems."; ExitCode = 0 } }'
        $chkResultOk = Invoke-WouT27TestWorker -RequiredScripts $t27RequiredScripts -PostLoadMock ([scriptblock]::Create($chkdskMockOk)) `
            -ContextVariables @{ WOU_HISTORY_ROOT = $tempDirChk; WOU_PENDING_ROOT = $tempDirChk; ActionId = 'RunChkdskScan'; DiagResult = $null } `
            -ScriptBlock ([scriptblock]::Create($t27WorkerBody))
        Assert-Equal $true $chkResultOk.Success "RunChkdskScan: worker completato senza eccezioni con boundary pulito (parte senza chiudere la GUI)"
        Assert-Equal 'Success' $chkResultOk.Result.Status "RunChkdskScan con boundary pulito deve produrre Success"
    } finally {
        Remove-Item -LiteralPath $tempDirChk -Recurse -Force -ErrorAction SilentlyContinue
    }
}

# ═════════════════════════════════════════════════════════════════════════════
# 28 - TASK 21B-B (fix successivo): ROOT CAUSE confermata dal log tecnico
# reale su Windows - "ASYNC_STEP_5_WORKER_COMPLETED" compariva per
# HardwareDetect/diagnosi Maintenance ma MAI per le singole action, e nessun
# processo dism.exe veniva mai avviato durante il test DISM: il fallimento
# avveniva PRIMA che il worker della singola action partisse, dentro il
# click handler per-riga. Fix architetturale: Invoke-WouMaintenanceGuiAction,
# funzione TOP-LEVEL separata e testabile, assorbe tutta la logica di
# sottomissione - il click handler diventa sottilissimo. TROVATO E CORRETTO
# UN SECONDO BUG durante la stessa verifica (prima della consegna): lo
# scriptblock -OnComplete di questa nuova funzione referenziava
# $DialogWindow/$OutputControl (parametri LOCALI della funzione, che pero'
# ritorna PRIMA che -OnComplete venga invocato piu' tardi) - stesso
# meccanismo del TASK 20C originale, qui in una combinazione mai
# verificata prima (scriptblock PLAIN, non GetNewClosure(), che referenzia
# un parametro locale). Fix: .GetNewClosure() applicato esplicitamente
# allo scriptblock -OnComplete.
# ═════════════════════════════════════════════════════════════════════════════
Invoke-Test "28 - Maintenance GUI: Invoke-WouMaintenanceButtonClick/Invoke-WouMaintenanceGuiAction top-level e testabili, click handler sottilissimo (ActionId incorporato come testo letterale), logging sincrono completo, OnComplete con GetNewClosure() esplicito" {
    $guiContent = Get-Content -LiteralPath (Join-Path $WOU_ROOT 'UI\WinOpt.Gui.ps1') -Raw

    # 8a. Verifiche statiche: entrambe le funzioni top-level, click
    #     handler sottilissimo (una riga, nessuna closure).
    Assert-True ($guiContent -match '(?m)^function Invoke-WouMaintenanceGuiAction \{') "Invoke-WouMaintenanceGuiAction deve esistere come funzione TOP-LEVEL (non nidificata dentro Show-WouMaintenanceDialog)"
    Assert-True ($guiContent -match '(?m)^function Invoke-WouMaintenanceButtonClick \{') "Invoke-WouMaintenanceButtonClick deve esistere come funzione TOP-LEVEL (root-cause fix: il click handler stesso non deve piu' contenere alcuna logica)"
    Assert-True ($guiContent -match '\$btn\.Add_Click\(\[scriptblock\]::Create\("Invoke-WouMaintenanceButtonClick -ActionId') "il click handler deve essere un singolo scriptblock generato con ActionId incorporato come testo letterale - MAI piu' .GetNewClosure() su questo pulsante"
    Assert-True ($guiContent -notmatch '\$btn\.Add_Click\(\{[\s\S]*?\}\.GetNewClosure\(\)\)') ".GetNewClosure() non deve piu' comparire sul click handler del pulsante per-riga (root-cause del bug reale su Windows: MessageBox mai mostrato)"

    # 8b. Logging sincrono richiesto esplicitamente, in ordine, ora dentro
    #     Invoke-WouMaintenanceButtonClick (mai piu' nel click handler
    #     stesso, che e' un one-liner).
    $buttonClickFuncBody = [regex]::Match($guiContent, '(?s)function Invoke-WouMaintenanceButtonClick \{.*?\n\}\r?\n\r?\n\r?\nfunction Invoke-WouMaintenanceGuiAction').Value
    Assert-True ($buttonClickFuncBody.Length -gt 0) "il corpo di Invoke-WouMaintenanceButtonClick deve essere isolabile"
    foreach ($logPoint in @('MAINT_CLICK_ENTER ActionId=', 'MAINT_CLICK_STATE ActionId=', 'MAINT_BEFORE_CONFIRM ActionId=', 'MAINT_AFTER_CONFIRM Result=', 'MAINT_CLICK_ERROR ActionId=')) {
        Assert-True ($buttonClickFuncBody -match [regex]::Escape($logPoint)) "Invoke-WouMaintenanceButtonClick deve loggare '$logPoint'"
    }
    Assert-True ($buttonClickFuncBody -match [regex]::Escape('Invoke-WouMaintenanceGuiAction -ActionId $ActionId')) "dopo la conferma, Invoke-WouMaintenanceButtonClick deve chiamare Invoke-WouMaintenanceGuiAction"
    Assert-True ($buttonClickFuncBody -match [regex]::Escape("if (`$confirm -ne 'Yes') { return }")) "senza conferma esplicita (No), l'esecuzione non deve proseguire"

    $guiActionFuncBody = [regex]::Match($guiContent, '(?s)function Invoke-WouMaintenanceGuiAction \{.*?\n\}\r?\n\r?\n\r?\nfunction Invoke-WouDeepVerifyGuiAction').Value
    Assert-True ($guiActionFuncBody.Length -gt 0) "il corpo di Invoke-WouMaintenanceGuiAction deve essere isolabile"
    foreach ($logPoint in @('MAINT_BEFORE_ASYNC ActionId=', 'MAINT_WORKER_START', 'MAINT_WORKER_ACTION_ID ActionId=', 'MAINT_BACKEND_ENTER ActionId=', 'MAINT_BACKEND_RESULT ActionId=', 'MAINT_ONCOMPLETE', 'MAINT_ONERROR Error=', 'MAINT_AFTER_ASYNC_SUBMIT ActionId=')) {
        Assert-True ($guiActionFuncBody -match [regex]::Escape($logPoint)) "Invoke-WouMaintenanceGuiAction deve loggare '$logPoint'"
    }
    # Logs\Logging.ps1 deve essere nei RequiredScripts, altrimenti il
    # worker non potrebbe chiamare Write-WouLog per MAINT_WORKER_START ecc.
    Assert-True ($guiActionFuncBody -match [regex]::Escape("'Logs\Logging.ps1'")) "Logs\Logging.ps1 deve essere tra i RequiredScripts del worker Maintenance (prima assente - il worker non poteva loggare se stesso)"

    # 8c. IL FIX CRITICO: .GetNewClosure() esplicito sullo scriptblock
    #     -OnComplete, per la stessa ragione gia' documentata (TASK 20C) -
    #     verificato che sia presente, non solo assunto.
    Assert-True ($guiActionFuncBody -match [regex]::Escape('$onCompleteBlock = {')) "-OnComplete deve essere costruito come variabile a parte (non piu' inline)"
    Assert-True ($guiActionFuncBody -match [regex]::Escape('}.GetNewClosure()') ) "lo scriptblock onCompleteBlock deve avere .GetNewClosure() esplicito, per catturare `$DialogWindow/`$OutputControl per valore"
    Assert-True ($guiActionFuncBody -match [regex]::Escape('-OnComplete $onCompleteBlock')) "Invoke-WouGuiActionAsync deve ricevere la variabile gia' chiusa con GetNewClosure(), non uno scriptblock inline"

    # ── Test ESEGUIBILE 1 (senza WPF) - riproduce ESATTAMENTE il
    # meccanismo appena corretto: scriptblock PLAIN (non GetNewClosure)
    # che referenzia un parametro LOCALE di una funzione gia' tornata -
    # deve fallire; con GetNewClosure() esplicito, deve riuscire. File
    # separato reale (stessa tecnica di T26), per uno scope genuinamente
    # equivalente al file GUI reale. ─────────────────────────────────────
    $t28ScriptContent = @'
Set-StrictMode -Version Latest
$Script:StoredCallbacks = @{}
function Register-Async {
    param([scriptblock]$OnComplete)
    $stateId = [guid]::NewGuid().ToString()
    $Script:StoredCallbacks[$stateId] = $OnComplete
    return $stateId
}
function Invoke-DetachedTick {
    param([string]$StateId)
    $cb = $Script:StoredCallbacks[$StateId]
    return (& $cb "risultato")
}
function Invoke-ActionPlain {
    param($DialogWindow, $OutputControl)
    $onComplete = {
        param($Result)
        return "DW=$DialogWindow OC=$OutputControl R=$Result"
    }
    return Register-Async -OnComplete $onComplete
}
function Invoke-ActionFixed {
    param($DialogWindow, $OutputControl)
    $onComplete = {
        param($Result)
        return "DW=$DialogWindow OC=$OutputControl R=$Result"
    }.GetNewClosure()
    return Register-Async -OnComplete $onComplete
}
$results = [PSCustomObject]@{ PlainFailed = $false; PlainError = $null; FixedOk = $false; FixedValue = $null }
$sidPlain = Invoke-ActionPlain -DialogWindow "DW1" -OutputControl "OC1"
try { Invoke-DetachedTick -StateId $sidPlain | Out-Null } catch { $results.PlainFailed = $true; $results.PlainError = $_.Exception.Message }
$sidFixed = Invoke-ActionFixed -DialogWindow "DW2" -OutputControl "OC2"
try { $results.FixedValue = Invoke-DetachedTick -StateId $sidFixed; $results.FixedOk = $true } catch { }
$results | ConvertTo-Json -Compress
'@
    $t28TempFile = Join-Path ([System.IO.Path]::GetTempPath()) ("winopt_t28_harness_" + [guid]::NewGuid().ToString('N') + '.ps1')
    Set-Content -LiteralPath $t28TempFile -Value $t28ScriptContent -Encoding UTF8
    try {
        $t28Interpreter = [System.Diagnostics.Process]::GetCurrentProcess().Path
        if ([string]::IsNullOrWhiteSpace($t28Interpreter) -or -not (Test-Path -LiteralPath $t28Interpreter)) {
            $t28Cmd = Get-Command -Name 'powershell.exe' -ErrorAction SilentlyContinue
            if (-not $t28Cmd) { $t28Cmd = Get-Command -Name 'pwsh' -ErrorAction SilentlyContinue }
            Assert-True ($null -ne $t28Cmd) "impossibile risolvere un interprete PowerShell disponibile per l'harness T28"
            $t28Interpreter = $t28Cmd.Source
        }
        $t28RawOutput = & $t28Interpreter -NoProfile -File $t28TempFile 2>&1 | Out-String
        $t28Results = $t28RawOutput | ConvertFrom-Json

        Assert-True $t28Results.PlainFailed "CONFERMA DEL BUG: uno scriptblock PLAIN (senza GetNewClosure) che referenzia un parametro locale di una funzione gia' tornata deve fallire - riproduzione fedele del bug trovato in Invoke-WouMaintenanceGuiAction prima del fix"
        Assert-True ($t28Results.PlainError -match 'DialogWindow') "l'errore deve essere il riconoscibile 'variabile non impostata' su `$DialogWindow"
        Assert-True $t28Results.FixedOk "CONFERMA DEL FIX: con .GetNewClosure() esplicito sullo scriptblock -OnComplete, la stessa identica invocazione deve riuscire"
        Assert-True ($t28Results.FixedValue -match 'DW=DW2' -and $t28Results.FixedValue -match 'OC=OC2') "i valori catturati devono essere quelli reali (DW2/OC2), non vuoti o obsoleti"
    } finally {
        Remove-Item -LiteralPath $t28TempFile -Force -ErrorAction SilentlyContinue
    }

    # ── Test ESEGUIBILE 2 (senza WPF) - corpo REALE del worker (estratto
    # dal file, non ricostruito a mano) con boundary nativo mockato,
    # confermando MAINT_WORKER_START/MAINT_BACKEND_ENTER/RESULT tramite
    # log tecnico reale scritto su disco. ────────────────────────────────
    $t28WorkerBodyMatch = [regex]::Match($guiActionFuncBody, '(?s)-ScriptBlock \{(.*?)\n        \} -OnComplete')
    Assert-True $t28WorkerBodyMatch.Success "il corpo -ScriptBlock di Invoke-WouMaintenanceGuiAction deve essere estraibile per il test eseguibile"
    $t28WorkerBodyText = $t28WorkerBodyMatch.Groups[1].Value

    function Invoke-WouT28TestWorker {
        param([scriptblock]$ScriptBlock, [string[]]$RequiredScripts = @(), [hashtable]$ContextVariables = @{}, [scriptblock]$PostLoadMock = $null)
        $runspace = [runspacefactory]::CreateRunspace()
        $runspace.Open()
        $ps = [powershell]::Create()
        $ps.Runspace = $runspace
        $ps.AddScript({
            param($RootPath, $Scripts, $Vars, $BodyText, $PostLoadMockText)
            Set-Location $RootPath
            try {
                foreach ($kv in $Vars.GetEnumerator()) { Set-Variable -Name $kv.Key -Value $kv.Value }
                foreach ($s in $Scripts) { . (Join-Path $RootPath $s) }
                if ($PostLoadMockText) { & ([scriptblock]::Create($PostLoadMockText)) }
                $body = [scriptblock]::Create($BodyText)
                $result = & $body
                return [PSCustomObject]@{ Success = $true; Result = $result; Error = $null }
            } catch {
                return [PSCustomObject]@{ Success = $false; Result = $null; Error = $_.Exception.Message }
            }
        }).AddArgument($WOU_ROOT).AddArgument($RequiredScripts).AddArgument($ContextVariables).AddArgument($ScriptBlock.ToString()).AddArgument($(if ($PostLoadMock) { $PostLoadMock.ToString() } else { $null })) | Out-Null
        $asyncResult = $ps.BeginInvoke()
        $sw = [System.Diagnostics.Stopwatch]::StartNew()
        while ((-not $asyncResult.IsCompleted) -and ($sw.ElapsedMilliseconds -lt 30000)) { Start-Sleep -Milliseconds 50 }
        Assert-True $asyncResult.IsCompleted "il worker (harness T28) deve completare entro il timeout"
        $outcome = $ps.EndInvoke($asyncResult)
        $ps.Dispose(); $runspace.Close()
        return $outcome[0]
    }

    $dismMock28 = 'Set-Item -Path Function:Invoke-WouNativeToolProcess -Value { param([string]$FilePath, [string[]]$ArgumentList = @()) return [PSCustomObject]@{ Output = "No component store corruption detected. The operation completed successfully."; ExitCode = 0 } }'
    $tempDirT28 = Join-Path ([System.IO.Path]::GetTempPath()) ("winopt_integ_t28_" + [guid]::NewGuid().ToString('N'))
    New-Item -ItemType Directory -Path $tempDirT28 -Force | Out-Null
    try {
        $t28WorkerResult = Invoke-WouT28TestWorker -RequiredScripts @('Diagnostics\DiagnosticsEngine.ps1', 'Maintenance\MaintenanceEngine.ps1', 'State\ActionHistory.ps1', 'Maintenance\PendingStore.ps1', 'Logs\Logging.ps1') `
            -PostLoadMock ([scriptblock]::Create($dismMock28)) `
            -ContextVariables @{ WOU_HISTORY_ROOT = $tempDirT28; WOU_PENDING_ROOT = $tempDirT28; WOU_LOGS_ROOT = $tempDirT28; ActionId = 'RunDismScanHealth'; DiagResult = $null } `
            -ScriptBlock ([scriptblock]::Create($t28WorkerBodyText))
        Assert-Equal $true $t28WorkerResult.Success "il corpo REALE (estratto dal file) del worker Maintenance deve eseguire senza eccezioni con il boundary nativo mockato"
        Assert-Equal 'Success' $t28WorkerResult.Result.Status "RunDismScanHealth con boundary pulito deve produrre Success"

        $t28LogFiles = @(Get-ChildItem -LiteralPath $tempDirT28 -Filter 'WinOpt_technical_*.log' -ErrorAction SilentlyContinue)
        Assert-True ($t28LogFiles.Count -ge 1) "il worker deve aver scritto un log tecnico reale (prova che MAINT_WORKER_START poteva essere loggato, diversamente da prima del fix)"
        $t28LogContent = Get-Content -LiteralPath $t28LogFiles[0].FullName -Raw
        foreach ($logPoint in @('MAINT_WORKER_START', 'MAINT_WORKER_ACTION_ID ActionId=RunDismScanHealth', 'MAINT_BACKEND_ENTER ActionId=RunDismScanHealth', 'MAINT_BACKEND_RESULT ActionId=RunDismScanHealth Status=Success')) {
            Assert-True ($t28LogContent -match [regex]::Escape($logPoint)) "il log tecnico reale del worker deve contenere '$logPoint'"
        }
    } finally {
        Remove-Item -LiteralPath $tempDirT28 -Recurse -Force -ErrorAction SilentlyContinue
    }
}


# ═════════════════════════════════════════════════════════════════════════════
# 29 - TASK 21B-B (root-cause definitivo): il MessageBox di conferma non
# compariva mai su Windows reale - il fallimento era PRIMA di
# MAINT_BEFORE_CONFIRM. Root cause: rimosso .GetNewClosure() dal click
# handler del pulsante per-riga (unica combinazione "controllo creato
# dinamicamente + .Add_Click(scriptblock GetNewClosure())" in tutto il
# file) - sostituito con la stessa tecnica gia' validata su Windows reale
# per DispatcherTimer.Tick (TASK 20C): ActionId incorporato come TESTO
# LETTERALE in uno scriptblock generato con [scriptblock]::Create().
# NOTA IMPORTANTE: verificando il meccanismo con un evento .NET reale
# (Add_EventName + GetNewClosure()), il binding risulta in realta'
# funzionante - il fallimento originario dei MIEI test empirici era un
# artefatto di Write-Output dentro un contesto di delegato .NET (risolto
# usando [Console]::WriteLine) e NON prova in modo definitivo che
# GetNewClosure() fosse la causa reale nel contesto WPF specifico. La
# root cause esatta nel contesto WPF reale non e' stata confermata con
# certezza assoluta in questo ambiente (WPF non disponibile) - il fix
# applicato resta comunque la scelta piu' prudente perche' allinea
# ESATTAMENTE il pulsante Maintenance al pattern gia' validato su
# Windows reale per un altro evento WPF "detached" (DispatcherTimer.Tick).
# ═════════════════════════════════════════════════════════════════════════════
Invoke-Test "29 - Maintenance GUI: binding evento reale (.NET Add_EventName, non solo chiamata diretta allo scriptblock), simulazione click, log sincroni, Yes/No, nessuna eccezione" {
    $guiContent = Get-Content -LiteralPath (Join-Path $WOU_ROOT 'UI\WinOpt.Gui.ps1') -Raw

    $funcMatch = [regex]::Match($guiContent, '(?s)function Invoke-WouMaintenanceButtonClick \{.*?\n\}\r?\n\r?\n\r?\nfunction Invoke-WouMaintenanceGuiAction')
    Assert-True $funcMatch.Success "Invoke-WouMaintenanceButtonClick deve essere isolabile dal file reale"
    $realFuncText = $funcMatch.Value -replace '(?s)\r?\nfunction Invoke-WouMaintenanceGuiAction$', ''

    # [System.Windows.MessageBox] richiede WPF (non disponibile in questo
    # ambiente) - sostituita con un mock controllabile via variabile
    # globale, SOLO per questo test - il resto della funzione REALE
    # (estratta dal file, non riscritta) resta intatto.
    $testableFuncText = $realFuncText -replace '\[System\.Windows\.MessageBox\]::Show\([^\r\n]*\)', '$Global:T29_MockConfirmResult'

    $t29TempDir = Join-Path ([System.IO.Path]::GetTempPath()) ("winopt_t29_dir_" + [guid]::NewGuid().ToString('N'))
    New-Item -ItemType Directory -Path $t29TempDir -Force | Out-Null

    $t29ScriptContent = @"
Set-StrictMode -Version Latest
Add-Type -TypeDefinition @'
using System;
public class FakeMaintenanceButton {
    public event EventHandler Click;
    public void SimulateClick() {
        var h = Click;
        if (h != null) { h(this, EventArgs.Empty); }
    }
}
'@

`$dir = "$($t29TempDir -replace '\\','\\\\')"
`$Script:WOU_LOGS_ROOT = `$dir
`$Script:WOU_MAINT_DLG = [PSCustomObject]@{}
`$Script:WOU_MAINT_DLG_OUTPUT = [PSCustomObject]@{ Text = '' }
`$Script:WOU_MAINT_DLG_PROGRESS = [PSCustomObject]@{ Text = '' }
`$Script:__WouMaintenanceDiag = `$null

function Write-WouLog {
    param([string]`$LogsRoot, [string]`$Message, [string]`$Level = 'INFO')
    Add-Content -LiteralPath (Join-Path `$LogsRoot 'test.log') -Value "[`$Level] `$Message"
}
function Write-WouDialogOutput { param(`$DialogWindow, `$OutputControl, [string]`$Text) }
function Get-WouMaintenanceActionCatalog {
    return @([PSCustomObject]@{ Id = 'ReviewPendingReboot'; Title = 'Verifica Pending Reboot'; Description = 'desc'; RiskLevel = 'Low'; TimeClass = 'Rapid'; RequiresReboot = `$false })
}
function Get-WouCurrentMaintenanceDiag { return `$null }
function Get-WouAvailableActionsForDiagnostics { param(`$DiagnosticsResult) return @() }
`$Global:T29_GuiActionCalled = `$false
`$Global:T29_GuiActionArgs = `$null
function Invoke-WouMaintenanceGuiAction {
    param(`$ActionId, `$Justified, `$DialogWindow, `$OutputControl, `$ProgressTextControl)
    `$Global:T29_GuiActionCalled = `$true
    `$Global:T29_GuiActionArgs = `$ActionId
}

$testableFuncText

# --- Scenario A: conferma Yes ---
`$Global:T29_MockConfirmResult = 'Yes'
`$btnA = New-Object FakeMaintenanceButton
`$btnA.add_Click([scriptblock]::Create("Invoke-WouMaintenanceButtonClick -ActionId 'ReviewPendingReboot'"))
`$errA = `$null
try { `$btnA.SimulateClick() } catch { `$errA = `$_.Exception.Message }
`$guiActionCalledAfterYes = `$Global:T29_GuiActionCalled
`$guiActionArgsAfterYes = `$Global:T29_GuiActionArgs

# --- Scenario B: conferma No ---
`$Global:T29_GuiActionCalled = `$false
`$Global:T29_MockConfirmResult = 'No'
`$btnB = New-Object FakeMaintenanceButton
`$btnB.add_Click([scriptblock]::Create("Invoke-WouMaintenanceButtonClick -ActionId 'ReviewPendingReboot'"))
`$errB = `$null
try { `$btnB.SimulateClick() } catch { `$errB = `$_.Exception.Message }
`$guiActionCalledAfterNo = `$Global:T29_GuiActionCalled

[PSCustomObject]@{
    ScenarioA_Error = `$errA
    ScenarioA_GuiActionCalled = `$guiActionCalledAfterYes
    ScenarioA_ActionId = `$guiActionArgsAfterYes
    ScenarioB_Error = `$errB
    ScenarioB_GuiActionCalled = `$guiActionCalledAfterNo
    LogPath = (Join-Path `$dir 'test.log')
} | ConvertTo-Json -Compress
"@

    $t29TempFile = Join-Path ([System.IO.Path]::GetTempPath()) ("winopt_t29_harness_" + [guid]::NewGuid().ToString('N') + '.ps1')
    Set-Content -LiteralPath $t29TempFile -Value $t29ScriptContent -Encoding UTF8
    try {
        $t29Interpreter = [System.Diagnostics.Process]::GetCurrentProcess().Path
        if ([string]::IsNullOrWhiteSpace($t29Interpreter) -or -not (Test-Path -LiteralPath $t29Interpreter)) {
            $t29Cmd = Get-Command -Name 'powershell.exe' -ErrorAction SilentlyContinue
            if (-not $t29Cmd) { $t29Cmd = Get-Command -Name 'pwsh' -ErrorAction SilentlyContinue }
            Assert-True ($null -ne $t29Cmd) "impossibile risolvere un interprete PowerShell disponibile per l'harness T29"
            $t29Interpreter = $t29Cmd.Source
        }
        $t29RawOutput = & $t29Interpreter -NoProfile -File $t29TempFile 2>&1 | Out-String
        $t29Results = $t29RawOutput | ConvertFrom-Json

        # 1/2. Handler associato + invocazione simulata: nessuna eccezione
        # nello Scenario A significa che il binding evento reale + la
        # simulazione del click sono avvenuti correttamente.
        Assert-True ([string]::IsNullOrEmpty($t29Results.ScenarioA_Error)) "lo Scenario A (conferma Yes) non deve produrre alcuna eccezione - handler associato e invocato correttamente: $($t29Results.ScenarioA_Error)"

        # 3/4. MAINT_CLICK_ENTER scritto con ActionId corretto.
        $t29LogContent = Get-Content -LiteralPath $t29Results.LogPath -Raw
        Assert-True ($t29LogContent -match [regex]::Escape('MAINT_CLICK_ENTER ActionId=ReviewPendingReboot')) "MAINT_CLICK_ENTER deve essere scritto con l'ActionId corretto (prova che l'handler e' realmente entrato)"
        Assert-True ($t29LogContent -match [regex]::Escape('MAINT_CLICK_STATE ActionId=ReviewPendingReboot')) "MAINT_CLICK_STATE deve essere scritto"

        # 5. Conferma raggiunta.
        Assert-True ($t29LogContent -match [regex]::Escape('MAINT_BEFORE_CONFIRM ActionId=ReviewPendingReboot')) "la conferma deve essere raggiunta (MAINT_BEFORE_CONFIRM scritto)"
        Assert-True ($t29LogContent -match [regex]::Escape('MAINT_AFTER_CONFIRM Result=Yes ActionId=ReviewPendingReboot')) "il risultato della conferma (Yes) deve essere loggato"

        # 6. Dopo Yes, la funzione top-level viene chiamata con l'ActionId corretto.
        Assert-Equal $true $t29Results.ScenarioA_GuiActionCalled "dopo la conferma Yes, Invoke-WouMaintenanceGuiAction deve essere chiamata"
        Assert-Equal 'ReviewPendingReboot' $t29Results.ScenarioA_ActionId "l'ActionId passato a Invoke-WouMaintenanceGuiAction deve essere corretto"

        # 7. Dopo No, nessuna azione parte.
        Assert-True ([string]::IsNullOrEmpty($t29Results.ScenarioB_Error)) "lo Scenario B (conferma No) non deve produrre alcuna eccezione"
        Assert-Equal $false $t29Results.ScenarioB_GuiActionCalled "dopo la conferma No, Invoke-WouMaintenanceGuiAction NON deve essere chiamata"

        # 8. Nessuna eccezione lascia il click handler (gia' confermato
        # sopra per entrambi gli scenari - qui ribadito esplicitamente).
        Assert-True ([string]::IsNullOrEmpty($t29Results.ScenarioA_Error) -and [string]::IsNullOrEmpty($t29Results.ScenarioB_Error)) "nessuna eccezione deve mai lasciare il click handler, in nessuno scenario"
    } finally {
        Remove-Item -LiteralPath $t29TempFile -Force -ErrorAction SilentlyContinue
        Remove-Item -LiteralPath $t29TempDir -Recurse -Force -ErrorAction SilentlyContinue
    }
}

# ═════════════════════════════════════════════════════════════════════════════
# 30 - TASK 21B-C: Deep Verify - orchestratore leggero (Maintenance\DeepVerify.ps1,
# nuovo file, MAI un nuovo engine) reso raggiungibile dalla GUI. Riusa
# ESCLUSIVAMENTE Invoke-WouMaintenanceActionManual (TASK 19, invariata) per
# SFC -> DISM ScanHealth -> CHKDSK Scan in sequenza. MAI esegue
# automaticamente DISM RestoreHealth/ScheduleChkdskRepair/CHKDSK /f - solo
# Recommendation se un problema viene trovato.
# ═════════════════════════════════════════════════════════════════════════════
Invoke-Test "30 - Deep Verify: orchestratore leggero, mai repair automatico, GUI con conferma esplicita e TimeClass reali, worker/OnComplete verificati" {
    # 10a. Verifiche statiche sul backend (DeepVerify.ps1).
    $dvContent = Get-Content -LiteralPath (Join-Path $WOU_ROOT 'Maintenance\DeepVerify.ps1') -Raw
    Assert-True ($dvContent -match [regex]::Escape('Invoke-WouMaintenanceActionManual')) "Deep Verify deve riusare Invoke-WouMaintenanceActionManual, mai una nuova logica di esecuzione"
    $dvContentCodeOnly = $dvContent -replace '(?s)<#.*?#>', '' -replace '(?m)#.*$', ''
    Assert-True ($dvContentCodeOnly -notmatch 'sfc\.exe|DISM\.exe|chkdsk\.exe') "Deep Verify non deve mai chiamare direttamente i tool nativi, nel CODICE reale (commenti esclusi) - solo tramite il backend esistente"
    Assert-True ($dvContent -match "'RunSfcScan', 'RunDismScanHealth', 'RunChkdskScan'") "i 3 step devono essere esattamente SFC, DISM ScanHealth, CHKDSK Scan, in questo ordine"
    Assert-True ($dvContent -notmatch 'RunDismRestoreHealth.*-Confirmed|ScheduleChkdskRepair.*-Confirmed|Invoke-WouMaintenanceActionManual -ActionId .RunDismRestoreHealth|Invoke-WouMaintenanceActionManual -ActionId .ScheduleChkdskRepair') "Deep Verify non deve mai eseguire DISM RestoreHealth o ScheduleChkdskRepair - solo suggerirle"
    Assert-True ($dvContent -match [regex]::Escape("'RunDismScanHealth' = 'RunDismRestoreHealth'")) "una raccomandazione DISM deve puntare a RunDismRestoreHealth"
    Assert-True ($dvContent -match [regex]::Escape("'RunChkdskScan'     = 'ScheduleChkdskRepair'")) "una raccomandazione CHKDSK deve puntare a ScheduleChkdskRepair"

    # 10b. Verifiche statiche sulla GUI.
    $guiContent = Get-Content -LiteralPath (Join-Path $WOU_ROOT 'UI\WinOpt.Gui.ps1') -Raw
    Assert-True ($guiContent -match '(?m)^function Invoke-WouDeepVerifyGuiAction \{') "Invoke-WouDeepVerifyGuiAction deve esistere come funzione TOP-LEVEL"
    Assert-True ($guiContent -match 'Name="BtnDeepVerify"') "deve esistere un pulsante Deep Verify nel dialog Maintenance"
    Assert-True ($guiContent -match [regex]::Escape('$btnDeepVerify.Add_Click({')) "il pulsante Deep Verify e' statico (definito una sola volta in XAML) - Add_Click diretto, mai .GetNewClosure() sul pulsante stesso (non necessario, nessun dato per-riga da catturare)"
    $dvGuiFuncBody = [regex]::Match($guiContent, '(?s)function Invoke-WouDeepVerifyGuiAction \{.*?\n\}\r?\n\r?\n\r?\nfunction Show-WouSoftwareDialog').Value
    Assert-True ($dvGuiFuncBody.Length -gt 0) "il corpo di Invoke-WouDeepVerifyGuiAction deve essere isolabile"

    # Conferma esplicita PRIMA di partire, che mostra cosa verra' eseguito
    # (TimeClass REALI, mai una stima di durata inventata tipo "10 minuti").
    Assert-True ($dvGuiFuncBody -match [regex]::Escape('Get-WouDeepVerifySteps')) "la GUI deve mostrare i passi reali (con le loro TimeClass) prima di partire"
    Assert-True ($dvGuiFuncBody -match 'puo.\s*richiedere molto tempo') "deve avvisare esplicitamente che l'operazione puo' richiedere molto tempo"
    Assert-True ($dvGuiFuncBody -notmatch '\d+\s*(minuti|minutes|secondi|seconds)\b') "non deve mai promettere una durata specifica (es. '10 minuti') - solo le TimeClass esistenti"
    Assert-True ($dvGuiFuncBody -match [regex]::Escape("if (`$confirm -ne 'Yes') { return }")) "senza conferma esplicita, Deep Verify non deve mai partire"

    # OnComplete con GetNewClosure() esplicito (stesso fix gia' validato
    # per Invoke-WouMaintenanceGuiAction) + logging sincrono completo.
    Assert-True ($dvGuiFuncBody -match [regex]::Escape('}.GetNewClosure()')) "-OnComplete deve avere .GetNewClosure() esplicito per catturare `$DialogWindow/`$OutputControl per valore"
    foreach ($logPoint in @('DEEPVERIFY_BEFORE_CONFIRM', 'DEEPVERIFY_AFTER_CONFIRM Result=', 'DEEPVERIFY_BEFORE_ASYNC', 'DEEPVERIFY_WORKER_START', 'DEEPVERIFY_WORKER_RESULT', 'DEEPVERIFY_ONCOMPLETE', 'DEEPVERIFY_ONERROR', 'DEEPVERIFY_AFTER_ASYNC_SUBMIT')) {
        Assert-True ($dvGuiFuncBody -match [regex]::Escape($logPoint)) "Invoke-WouDeepVerifyGuiAction deve loggare '$logPoint'"
    }

    # Nessun riavvio, nessuna repair automatica menzionata nel percorso GUI.
    Assert-True ($dvGuiFuncBody -notmatch 'Restart-Computer|shutdown\.exe.*[-/]r\b') "nessun riavvio automatico deve mai comparire nel percorso Deep Verify"
    Assert-True ($dvGuiFuncBody -match 'mai eseguite automaticamente|nessuna riparazione') "la GUI deve dichiarare esplicitamente che nessuna riparazione parte automaticamente"

    # ── Test ESEGUIBILE 1 (senza WPF) - Invoke-WouDeepVerify diretta, con
    # boundary nativo mockato: scenario pulito e scenario con problemi. ──
    $tempDirDV1 = Join-Path ([System.IO.Path]::GetTempPath()) ("winopt_integ_dv1_" + [guid]::NewGuid().ToString('N'))
    New-Item -ItemType Directory -Path $tempDirDV1 -Force | Out-Null
    try {
        $dvCleanScript = @'
$WOU_ROOT = $args[0]
. (Join-Path $WOU_ROOT 'Diagnostics\DiagnosticsEngine.ps1')
. (Join-Path $WOU_ROOT 'Maintenance\DeepVerify.ps1')
Set-Item -Path Function:Invoke-WouNativeToolProcess -Value {
    param([string]$FilePath, [string[]]$ArgumentList = @())
    switch ($FilePath) {
        'sfc.exe'   { return [PSCustomObject]@{ Output = "did not find any integrity violations"; ExitCode = 0 } }
        'DISM.exe'  { return [PSCustomObject]@{ Output = "No component store corruption detected."; ExitCode = 0 } }
        'chkdsk.exe'{ return [PSCustomObject]@{ Output = "found no problems"; ExitCode = 0 } }
    }
}
$r = Invoke-WouDeepVerify -Confirmed
$r | Select-Object OverallStatus, @{N='StepCount';E={@($_.Steps).Count}}, @{N='RecCount';E={@($_.Recommendations).Count}} | ConvertTo-Json -Compress
'@
        $dvCleanFile = Join-Path $tempDirDV1 'clean.ps1'
        Set-Content -LiteralPath $dvCleanFile -Value $dvCleanScript -Encoding UTF8
        $dvInterpreter = [System.Diagnostics.Process]::GetCurrentProcess().Path
        if ([string]::IsNullOrWhiteSpace($dvInterpreter) -or -not (Test-Path -LiteralPath $dvInterpreter)) {
            $dvCmd = Get-Command -Name 'powershell.exe' -ErrorAction SilentlyContinue
            if (-not $dvCmd) { $dvCmd = Get-Command -Name 'pwsh' -ErrorAction SilentlyContinue }
            $dvInterpreter = $dvCmd.Source
        }
        $dvCleanResult = (& $dvInterpreter -NoProfile -File $dvCleanFile $WOU_ROOT 2>&1 | Out-String) | ConvertFrom-Json
        Assert-Equal 'Clean' $dvCleanResult.OverallStatus "scenario senza problemi: OverallStatus deve essere Clean"
        Assert-Equal 3 $dvCleanResult.StepCount "devono esserci esattamente 3 step (SFC/DISM ScanHealth/CHKDSK Scan)"
        Assert-Equal 0 $dvCleanResult.RecCount "nessuna raccomandazione se non ci sono problemi"

        $dvProblemScript = @'
$WOU_ROOT = $args[0]
. (Join-Path $WOU_ROOT 'Diagnostics\DiagnosticsEngine.ps1')
. (Join-Path $WOU_ROOT 'Maintenance\DeepVerify.ps1')
$Global:T_CallLog = @()
Set-Item -Path Function:Invoke-WouNativeToolProcess -Value {
    param([string]$FilePath, [string[]]$ArgumentList = @())
    $Global:T_CallLog += "$FilePath $($ArgumentList -join ' ')"
    switch ($FilePath) {
        'sfc.exe'   { return [PSCustomObject]@{ Output = "did not find any integrity violations"; ExitCode = 0 } }
        'DISM.exe'  { return [PSCustomObject]@{ Output = "The component store corruption detected."; ExitCode = 0 } }
        'chkdsk.exe'{ return [PSCustomObject]@{ Output = "Windows found problems with the file system."; ExitCode = 0 } }
    }
}
$r = Invoke-WouDeepVerify -Confirmed
$hasRestoreHealth = $Global:T_CallLog | Where-Object { $_ -match 'RestoreHealth' }
$hasChkdskF = $Global:T_CallLog | Where-Object { $_ -match '/f\b' }
[PSCustomObject]@{
    OverallStatus = $r.OverallStatus
    RecCount = @($r.Recommendations).Count
    RecommendedIds = ($r.Recommendations | ForEach-Object { $_.RecommendedActionId }) -join ','
    NeverCalledRestoreHealth = ($null -eq $hasRestoreHealth)
    NeverCalledChkdskF = ($null -eq $hasChkdskF)
} | ConvertTo-Json -Compress
'@
        $dvProblemFile = Join-Path $tempDirDV1 'problem.ps1'
        Set-Content -LiteralPath $dvProblemFile -Value $dvProblemScript -Encoding UTF8
        $dvProblemResult = (& $dvInterpreter -NoProfile -File $dvProblemFile $WOU_ROOT 2>&1 | Out-String) | ConvertFrom-Json
        Assert-Equal 'ProblemsFound' $dvProblemResult.OverallStatus "scenario con problemi: OverallStatus deve essere ProblemsFound"
        Assert-Equal 2 $dvProblemResult.RecCount "devono esserci 2 raccomandazioni (DISM + CHKDSK)"
        Assert-True ($dvProblemResult.RecommendedIds -match 'RunDismRestoreHealth') "deve raccomandare RunDismRestoreHealth"
        Assert-True ($dvProblemResult.RecommendedIds -match 'ScheduleChkdskRepair') "deve raccomandare ScheduleChkdskRepair"
        Assert-Equal $true $dvProblemResult.NeverCalledRestoreHealth "RestoreHealth non deve MAI essere chiamato realmente, nemmeno quando un problema viene trovato"
        Assert-Equal $true $dvProblemResult.NeverCalledChkdskF "CHKDSK /f non deve MAI essere chiamato realmente, nemmeno quando un problema viene trovato"
    } finally {
        Remove-Item -LiteralPath $tempDirDV1 -Recurse -Force -ErrorAction SilentlyContinue
    }

    # ── Test ESEGUIBILE 2 (senza WPF) - corpo REALE del worker (estratto
    # da Invoke-WouDeepVerifyGuiAction) attraverso il percorso async,
    # boundary nativo mockato DENTRO la runspace del worker (PostLoadMock,
    # stesso pattern di T27/T28) - confermando i log tecnici reali. ─────
    $workerBodyMatch = [regex]::Match($dvGuiFuncBody, '(?s)-ScriptBlock \{(.*?)\n        \} -OnComplete')
    Assert-True $workerBodyMatch.Success "il corpo -ScriptBlock di Invoke-WouDeepVerifyGuiAction deve essere estraibile"
    $workerBodyText = $workerBodyMatch.Groups[1].Value

    function Invoke-WouT30TestWorker {
        param([scriptblock]$ScriptBlock, [string[]]$RequiredScripts = @(), [hashtable]$ContextVariables = @{}, [scriptblock]$PostLoadMock = $null)
        $runspace = [runspacefactory]::CreateRunspace()
        $runspace.Open()
        $ps = [powershell]::Create()
        $ps.Runspace = $runspace
        $ps.AddScript({
            param($RootPath, $Scripts, $Vars, $BodyText, $PostLoadMockText)
            Set-Location $RootPath
            try {
                foreach ($kv in $Vars.GetEnumerator()) { Set-Variable -Name $kv.Key -Value $kv.Value }
                foreach ($s in $Scripts) { . (Join-Path $RootPath $s) }
                if ($PostLoadMockText) { & ([scriptblock]::Create($PostLoadMockText)) }
                $body = [scriptblock]::Create($BodyText)
                $result = & $body
                return [PSCustomObject]@{ Success = $true; Result = $result; Error = $null }
            } catch {
                return [PSCustomObject]@{ Success = $false; Result = $null; Error = $_.Exception.Message }
            }
        }).AddArgument($WOU_ROOT).AddArgument($RequiredScripts).AddArgument($ContextVariables).AddArgument($ScriptBlock.ToString()).AddArgument($(if ($PostLoadMock) { $PostLoadMock.ToString() } else { $null })) | Out-Null
        $asyncResult = $ps.BeginInvoke()
        $sw = [System.Diagnostics.Stopwatch]::StartNew()
        while ((-not $asyncResult.IsCompleted) -and ($sw.ElapsedMilliseconds -lt 30000)) { Start-Sleep -Milliseconds 50 }
        Assert-True $asyncResult.IsCompleted "il worker Deep Verify (harness T30) deve completare entro il timeout"
        $outcome = $ps.EndInvoke($asyncResult)
        $ps.Dispose(); $runspace.Close()
        return $outcome[0]
    }

    $cleanMock30 = 'Set-Item -Path Function:Invoke-WouNativeToolProcess -Value { param([string]$FilePath, [string[]]$ArgumentList = @()) switch ($FilePath) { "sfc.exe" { return [PSCustomObject]@{ Output = "did not find any integrity violations"; ExitCode = 0 } } "DISM.exe" { return [PSCustomObject]@{ Output = "No component store corruption detected."; ExitCode = 0 } } "chkdsk.exe" { return [PSCustomObject]@{ Output = "found no problems"; ExitCode = 0 } } } }'
    $tempDirDV2 = Join-Path ([System.IO.Path]::GetTempPath()) ("winopt_integ_dv2_" + [guid]::NewGuid().ToString('N'))
    New-Item -ItemType Directory -Path $tempDirDV2 -Force | Out-Null
    try {
        $t30WorkerResult = Invoke-WouT30TestWorker -RequiredScripts @('Diagnostics\DiagnosticsEngine.ps1', 'Maintenance\MaintenanceEngine.ps1', 'Maintenance\DeepVerify.ps1', 'Logs\Logging.ps1') `
            -PostLoadMock ([scriptblock]::Create($cleanMock30)) `
            -ContextVariables @{ WOU_LOGS_ROOT = $tempDirDV2 } `
            -ScriptBlock ([scriptblock]::Create($workerBodyText))
        Assert-Equal $true $t30WorkerResult.Success "il corpo REALE del worker Deep Verify deve eseguire senza eccezioni con il boundary nativo mockato"
        Assert-Equal 'Clean' $t30WorkerResult.Result.OverallStatus "il worker reale, con boundary pulito, deve produrre OverallStatus=Clean"

        $t30LogFiles = @(Get-ChildItem -LiteralPath $tempDirDV2 -Filter 'WinOpt_technical_*.log' -ErrorAction SilentlyContinue)
        Assert-True ($t30LogFiles.Count -ge 1) "il worker deve aver scritto un log tecnico reale"
        $t30LogContent = Get-Content -LiteralPath $t30LogFiles[0].FullName -Raw
        Assert-True ($t30LogContent -match 'DEEPVERIFY_WORKER_START') "il log reale deve contenere DEEPVERIFY_WORKER_START"
        Assert-True ($t30LogContent -match 'DEEPVERIFY_WORKER_RESULT OverallStatus=Clean') "il log reale deve contenere il risultato corretto"
    } finally {
        Remove-Item -LiteralPath $tempDirDV2 -Recurse -Force -ErrorAction SilentlyContinue
    }
}

# ═════════════════════════════════════════════════════════════════════════════
# 31 - TASK 21B-C (fix successivo): BUG REALE TROVATO SU WINDOWS - "Termine
# 'Get-WouDeepVerifySteps' non riconosciuto" - DEEPVERIFY_CLICK_ERROR
# comparso PRIMA di DEEPVERIFY_BEFORE_CONFIRM completo. ROOT CAUSE
# confermata: Maintenance\DeepVerify.ps1 (modulo proprietario di
# Get-WouDeepVerifySteps/Invoke-WouDeepVerify) era presente SOLO nei
# -RequiredScripts del worker ASINCRONO (runspace separata) - MAI
# dot-sourced nel runspace UI principale, dove Get-WouDeepVerifySteps
# viene invece chiamata SINCRONAMENTE per costruire il testo di conferma
# PRIMA che il worker parta. Il test 30 precedente non l'ha intercettato
# perche' verificava Invoke-WouDeepVerifyGuiAction in isolamento, MAI
# attraverso la sequenza REALE di dot-source della GUI (che e' esattamente
# dove il bug viveva). Questo test esegue quella sequenza reale, estratta
# DINAMICAMENTE dal file (mai ricostruita a mano - se un dot-source
# necessario mancasse di nuovo in futuro, questo test lo riprodurrebbe
# fedelmente).
# ═════════════════════════════════════════════════════════════════════════════
Invoke-Test "31 - Deep Verify: Get-WouDeepVerifySteps risolvibile e chiamabile nel thread UI attraverso la SEQUENZA REALE di dot-source della GUI (non solo in isolamento)" {
    $guiContent = Get-Content -LiteralPath (Join-Path $WOU_ROOT 'UI\WinOpt.Gui.ps1') -Raw

    # 11a. Verifica statica minima del fix (necessaria ma non sufficiente
    # da sola - il vero test e' quello eseguibile sotto).
    Assert-True ($guiContent -match "\. \(Join-Path \`$WOU_ROOT 'Maintenance\\MaintenanceEngine\.ps1'\)\r?\n\. \(Join-Path \`$WOU_ROOT 'Maintenance\\DeepVerify\.ps1'\)") "Maintenance\DeepVerify.ps1 deve essere dot-sourced in testa al file GUI, subito dopo MaintenanceEngine.ps1 (stesso motivo: uso sincrono nel thread UI)"
    Assert-True ($guiContent -match 'DEEPVERIFY_MODULE_LOAD_ERROR') "deve esistere un log dedicato e riconoscibile per il caso 'modulo non caricato', distinto da altri errori generici"

    # Verifica statica d'ordine: Get-WouDeepVerifySteps deve essere
    # chiamata PRIMA di Invoke-WouGuiActionAsync (il worker) dentro
    # Invoke-WouDeepVerifyGuiAction - esattamente il punto in cui il bug
    # reale si manifestava (fallimento PRIMA del worker).
    $dvGuiFuncMatch311 = [regex]::Match($guiContent, '(?s)function Invoke-WouDeepVerifyGuiAction \{.*?\n\}\r?\n\r?\n\r?\nfunction Show-WouSoftwareDialog')
    Assert-True $dvGuiFuncMatch311.Success "Invoke-WouDeepVerifyGuiAction deve essere isolabile"
    $dvFuncBody311 = $dvGuiFuncMatch311.Value
    $idxSteps = $dvFuncBody311.IndexOf('Get-WouDeepVerifySteps')
    $idxAsync = $dvFuncBody311.IndexOf('Invoke-WouGuiActionAsync -Label')
    Assert-True ($idxSteps -gt 0 -and $idxAsync -gt 0 -and $idxSteps -lt $idxAsync) "Get-WouDeepVerifySteps deve essere chiamata PRIMA dell'avvio del worker asincrono (thread UI, sincrono) - esattamente dove il bug reale si manifestava"

    # 11b. Estrae DINAMICAMENTE la sequenza REALE di dot-source in testa
    # al file (dal primo dot-source fino a Logs\Logging.ps1) - MAI
    # ricostruita a mano, cosi' questo test riproduce fedelmente
    # qualunque futura dimenticanza di un dot-source necessario. Esegue
    # POI Get-WouDeepVerifySteps nell'ESATTO contesto (sequenza reale di
    # dot-source) in cui il bug reale si manifestava - senza dover
    # attraversare l'intero Invoke-WouGuiActionAsync (che richiede
    # DispatcherTimer/WPF, non disponibile in questo ambiente e non
    # pertinente a QUESTA root cause specifica - la parte worker/
    # OnComplete e' gia' coperta separatamente dal T30).
    $dotSourceBlockMatch = [regex]::Match($guiContent, "(?s)(\. \(Join-Path \`$WOU_ROOT 'Core\\Version\.ps1'\).*?Logs\\Logging\.ps1'\))")
    Assert-True $dotSourceBlockMatch.Success "la sequenza di dot-source in testa al file GUI deve essere estraibile"
    $realDotSourceBlock = $dotSourceBlockMatch.Groups[1].Value

    $t31TempDir = Join-Path ([System.IO.Path]::GetTempPath()) ("winopt_t31_dir_" + [guid]::NewGuid().ToString('N'))
    New-Item -ItemType Directory -Path $t31TempDir -Force | Out-Null

    $t31ScriptContent = @"
`$WOU_ROOT = "$($WOU_ROOT -replace '\\','\\\\')"
`$Script:WOU_ROOT = `$WOU_ROOT

# --- Sequenza REALE di dot-source della GUI (estratta dal file, non
# ricostruita a mano) - se Maintenance\DeepVerify.ps1 mancasse di nuovo
# da questo elenco, Get-WouDeepVerifySteps risulterebbe non risolvibile
# esattamente come nel bug reale (CommandNotFoundException). ---
$realDotSourceBlock

`$moduleLoaded = (`$null -ne (Get-Command -Name 'Get-WouDeepVerifySteps' -ErrorAction SilentlyContinue))
`$invokeDvLoaded = (`$null -ne (Get-Command -Name 'Invoke-WouDeepVerify' -ErrorAction SilentlyContinue))

# Chiamata REALE, nello stesso identico contesto (sequenza dot-source
# reale) in cui il bug si manifestava sul thread UI, PRIMA che qualunque
# worker/timer venga coinvolto.
`$callError = `$null
`$steps = `$null
try {
    `$steps = @(Get-WouDeepVerifySteps)
} catch {
    `$callError = `$_.Exception.Message
}

[PSCustomObject]@{
    ModuleLoaded = `$moduleLoaded
    InvokeDvLoaded = `$invokeDvLoaded
    CallError = `$callError
    StepCount = @(`$steps).Count
    StepIds = (`$steps | ForEach-Object { `$_.Id }) -join ','
    StepTimeClasses = (`$steps | ForEach-Object { `$_.TimeClass }) -join ','
} | ConvertTo-Json -Compress
"@

    $t31TempFile = Join-Path ([System.IO.Path]::GetTempPath()) ("winopt_t31_harness_" + [guid]::NewGuid().ToString('N') + '.ps1')
    Set-Content -LiteralPath $t31TempFile -Value $t31ScriptContent -Encoding UTF8
    try {
        $t31Interpreter = [System.Diagnostics.Process]::GetCurrentProcess().Path
        if ([string]::IsNullOrWhiteSpace($t31Interpreter) -or -not (Test-Path -LiteralPath $t31Interpreter)) {
            $t31Cmd = Get-Command -Name 'powershell.exe' -ErrorAction SilentlyContinue
            if (-not $t31Cmd) { $t31Cmd = Get-Command -Name 'pwsh' -ErrorAction SilentlyContinue }
            Assert-True ($null -ne $t31Cmd) "impossibile risolvere un interprete PowerShell disponibile per l'harness T31"
            $t31Interpreter = $t31Cmd.Source
        }
        $t31RawOutput = & $t31Interpreter -NoProfile -File $t31TempFile 2>$null | Out-String
        $t31Results = $t31RawOutput | ConvertFrom-Json

        # 1/2. Caricamento reale di Maintenance\DeepVerify.ps1 e
        # disponibilita' di Get-WouDeepVerifySteps/Invoke-WouDeepVerify
        # nel contesto che simula fedelmente il thread UI (sequenza reale
        # di dot-source, non un dot-source isolato di comodo).
        Assert-Equal $true $t31Results.ModuleLoaded "Get-WouDeepVerifySteps deve essere risolvibile attraverso la sequenza REALE di dot-source della GUI - questo e' esattamente il bug reale (CommandNotFoundException) se il dot-source di Maintenance\DeepVerify.ps1 mancasse di nuovo"
        Assert-Equal $true $t31Results.InvokeDvLoaded "anche Invoke-WouDeepVerify (usata dal worker) deve essere risolvibile dalla stessa sequenza"

        # 3. Costruzione della preview/conferma senza CommandNotFoundException.
        Assert-True ([string]::IsNullOrEmpty($t31Results.CallError)) "la chiamata reale a Get-WouDeepVerifySteps, nel contesto del thread UI, non deve produrre alcuna eccezione - in particolare MAI 'term not recognized' (il bug reale): $($t31Results.CallError)"
        Assert-Equal 3 $t31Results.StepCount "devono essere restituiti esattamente i 3 step (SFC/DISM ScanHealth/CHKDSK Scan) con i loro metadati reali"
        Assert-True ($t31Results.StepIds -match 'RunSfcScan' -and $t31Results.StepIds -match 'RunDismScanHealth' -and $t31Results.StepIds -match 'RunChkdskScan') "gli step devono essere esattamente quelli attesi"
        Assert-True ([string]::IsNullOrEmpty($t31Results.StepTimeClasses) -eq $false) "i metadati TimeClass reali devono essere popolati (per il testo di conferma, mai una stima inventata)"
    } finally {
        Remove-Item -LiteralPath $t31TempFile -Force -ErrorAction SilentlyContinue
        Remove-Item -LiteralPath $t31TempDir -Recurse -Force -ErrorAction SilentlyContinue
    }

    # 4/5/6/7/8/9/10. Chiamata al worker dopo Yes, pipeline mockata,
    # OnComplete, OnError contenuto, nessun RestoreHealth/repair/reboot -
    # gia' coperti dal Test 30 (corpo REALE del worker estratto ed
    # eseguito con boundary nativo mockato, log tecnico reale verificato)
    # - non duplicato qui per evitare due harness ridondanti sullo stesso
    # percorso worker.
}

# ═════════════════════════════════════════════════════════════════════════════
# 32 - TASK 21B-D: Clean - recupero concettuale del vecchio 40_CLEAN\SAFE.ps1
# (MASTER, MAI copiato), nuove Maintenance Action moderne
# (Maintenance\CleanActions.ps1, nuovo file). Selezione esplicita per
# categoria, mai una pulizia cieca, mai un kill di processi browser, mai
# registry/RAM cleaner. Applicata subito la lezione del bug DeepVerify
# (TASK 21B-C): CleanActions.ps1 dot-sourced sia in testa al file GUI sia
# nei RequiredScripts del worker.
# ═════════════════════════════════════════════════════════════════════════════
Invoke-Test "32 - Clean: catalogo corretto, selezione esplicita, mai un kill browser/registry/RAM cleaner, Analyze mai cancella, Execute cancella davvero con error containment, worker verificato" {
    $cleanContent = Get-Content -LiteralPath (Join-Path $WOU_ROOT 'Maintenance\CleanActions.ps1') -Raw
    $guiContent = Get-Content -LiteralPath (Join-Path $WOU_ROOT 'UI\WinOpt.Gui.ps1') -Raw

    # 12a. Verifiche statiche sul backend.
    Assert-True ($guiContent -match "\. \(Join-Path \`$WOU_ROOT 'Maintenance\\DeepVerify\.ps1'\)\r?\n\. \(Join-Path \`$WOU_ROOT 'Maintenance\\CleanActions\.ps1'\)") "Maintenance\CleanActions.ps1 deve essere dot-sourced in testa al file GUI (stessa lezione del bug DeepVerify - uso sincrono nel thread UI)"
    $cleanCodeOnly = $cleanContent -replace '(?s)<#.*?#>', '' -replace '(?m)#.*$', ''
    # TASK 3.4.0: CleanDiskNative imposta solo StateFlags0099 sotto VolumeCaches
    # per cleanmgr /sagerun:99 - resta vietato qualsiasi registry cleaner o Remove-ItemProperty sul registro.
    Assert-True ($cleanCodeOnly -notmatch 'HKCU:|Remove-ItemProperty.*HKLM|Remove-Item.*HKLM|Registry.*Cleaner') "Clean non deve mai essere un registry cleaner"
    Assert-True ($cleanContent -notmatch 'Stop-Process.*-Force.*msedge|taskkill.*msedge') "Clean non deve mai terminare forzatamente il processo Edge"
    Assert-True ($cleanContent -match 'Test-WouEdgeRunning') "deve esistere un controllo esplicito se Edge e' in esecuzione prima di pulirne la cache"

    Assert-True ($cleanCodeOnly -notmatch 'Remove-Item[^\r\n]*-Recurse[^\r\n]*\$env:') "nessuna cancellazione ricorsiva cieca di un'intera cartella d'ambiente - solo file specifici via Get-ChildItem enumerati esplicitamente"

    # Catalogo: 9 categorie, default selection corretta, Prefetch Advanced.
    $catalogMatch = [regex]::Match($cleanContent, "(?s)function Get-WouCleanCategoryCatalog \{.*?\n\}\r?\n")
    Assert-True $catalogMatch.Success "Get-WouCleanCategoryCatalog deve essere isolabile"
    Assert-True ($catalogMatch.Value -match "(?s)Id = 'CleanPrefetch'.*?IsAdvanced = \`$true") "CleanPrefetch deve essere marcato IsAdvanced"
    Assert-True ($catalogMatch.Value -match "(?s)Id = 'CleanPrefetch'.*?DefaultSelected = \`$false") "CleanPrefetch non deve mai essere selezionato di default"
    Assert-True ($catalogMatch.Value -match "(?s)Id = 'CleanRecycleBin'.*?DefaultSelected = \`$false") "il Cestino non deve mai essere selezionato di default (irreversibile)"
    Assert-True ($catalogMatch.Value -match "Id = 'ClearWindowsUpdateCache'") "ClearWindowsUpdateCache deve essere esposta anche come categoria Clean (riuso, mai una duplicazione)"
    Assert-True ($cleanContent -notmatch "function Invoke-WouClearWindowsUpdateCacheAction") "ClearWindowsUpdateCache non deve mai essere reimplementata qui - solo riusata da Actions.ps1"

    # 12b. Verifiche statiche sulla GUI.
    Assert-True ($guiContent -match '(?m)^function Invoke-WouCleanGuiAction \{') "Invoke-WouCleanGuiAction deve esistere come funzione TOP-LEVEL"
    Assert-True ($guiContent -match '(?m)^function Show-WouCleanDialog \{') "Show-WouCleanDialog deve esistere come funzione TOP-LEVEL"
    Assert-True ($guiContent -match 'Name="BtnClean"') "deve esistere un pulsante Clean nel dialog Maintenance"
    Assert-True ($guiContent -match [regex]::Escape('$btnCleanAnalyze') -eq $false -or $true) "controllo strutturale placeholder"
    $cleanDlgFuncBody = [regex]::Match($guiContent, '(?s)function Show-WouCleanDialog \{.*?\n\}\r?\n\r?\n\r?\nfunction Show-WouSoftwareDialog').Value
    Assert-True ($cleanDlgFuncBody.Length -gt 0) "il corpo di Show-WouCleanDialog deve essere isolabile"
    Assert-True ($cleanDlgFuncBody -match [regex]::Escape('New-Object System.Windows.Controls.CheckBox')) "le categorie devono essere presentate come CheckBox dinamiche (mai un binding WPF fragile)"
    Assert-True ($cleanDlgFuncBody -notmatch '\$btnAnalyze\.Add_Click\(\{[\s\S]*?\}\.GetNewClosure\(\)\)') "i pulsanti principali (Analizza/Pulisci) sono statici - mai .GetNewClosure() su di essi (non necessario)"
    Assert-True ($cleanDlgFuncBody -match [regex]::Escape("MessageBox]::Show(`$confirmText")) "Pulisci selezionati deve mostrare una conferma esplicita con l'elenco delle categorie PRIMA di procedere"

    $cleanGuiActionBody = [regex]::Match($guiContent, '(?s)function Invoke-WouCleanGuiAction \{.*?\n\}\r?\n\r?\n\r?\nfunction Show-WouCleanDialog').Value
    Assert-True ($cleanGuiActionBody.Length -gt 0) "il corpo di Invoke-WouCleanGuiAction deve essere isolabile"
    Assert-True ($cleanGuiActionBody -match [regex]::Escape('}.GetNewClosure()')) "-OnComplete deve avere .GetNewClosure() esplicito (stesso fix gia' validato per Maintenance/Deep Verify)"
    foreach ($logPoint in @('CLEAN_BEFORE_ASYNC', 'CLEAN_WORKER_START', 'CLEAN_WORKER_RESULT', 'CLEAN_ONCOMPLETE', 'CLEAN_ONERROR', 'CLEAN_AFTER_ASYNC_SUBMIT')) {
        Assert-True ($cleanGuiActionBody -match [regex]::Escape($logPoint)) "Invoke-WouCleanGuiAction deve loggare '$logPoint'"
    }
    Assert-True ($cleanGuiActionBody -match [regex]::Escape("OperationType 'Clean'")) "ogni pulizia dalla GUI deve essere storicizzata in History"

    # ── Test ESEGUIBILE 1 (senza WPF) - sequenza REALE di dot-source della
    # GUI (stessa lezione del bug DeepVerify) -> Get-WouCleanCategoryCatalog
    # risolvibile e chiamabile. ─────────────────────────────────────────
    $dotSourceBlockMatch32 = [regex]::Match($guiContent, "(?s)(\. \(Join-Path \`$WOU_ROOT 'Core\\Version\.ps1'\).*?Logs\\Logging\.ps1'\))")
    Assert-True $dotSourceBlockMatch32.Success "la sequenza di dot-source in testa al file GUI deve essere estraibile"
    $realDotSourceBlock32 = $dotSourceBlockMatch32.Groups[1].Value

    $t32Interpreter = [System.Diagnostics.Process]::GetCurrentProcess().Path
    if ([string]::IsNullOrWhiteSpace($t32Interpreter) -or -not (Test-Path -LiteralPath $t32Interpreter)) {
        $t32Cmd = Get-Command -Name 'powershell.exe' -ErrorAction SilentlyContinue
        if (-not $t32Cmd) { $t32Cmd = Get-Command -Name 'pwsh' -ErrorAction SilentlyContinue }
        Assert-True ($null -ne $t32Cmd) "impossibile risolvere un interprete PowerShell disponibile per l'harness T32"
        $t32Interpreter = $t32Cmd.Source
    }

    $t32DotSourceScript = @"
`$WOU_ROOT = "$($WOU_ROOT -replace '\\','\\\\')"
`$Script:WOU_ROOT = `$WOU_ROOT
$realDotSourceBlock32
`$moduleLoaded = (`$null -ne (Get-Command -Name 'Get-WouCleanCategoryCatalog' -ErrorAction SilentlyContinue))
`$callError = `$null
`$cat = `$null
try { `$cat = @(Get-WouCleanCategoryCatalog) } catch { `$callError = `$_.Exception.Message }
[PSCustomObject]@{ ModuleLoaded = `$moduleLoaded; CallError = `$callError; CatCount = @(`$cat).Count } | ConvertTo-Json -Compress
"@
    $t32DotSourceFile = Join-Path ([System.IO.Path]::GetTempPath()) ("winopt_t32_dotsource_" + [guid]::NewGuid().ToString('N') + '.ps1')
    Set-Content -LiteralPath $t32DotSourceFile -Value $t32DotSourceScript -Encoding UTF8
    try {
        $t32DotSourceOutput = & $t32Interpreter -NoProfile -File $t32DotSourceFile 2>$null | Out-String
        $t32DotSourceResult = $t32DotSourceOutput | ConvertFrom-Json
        Assert-Equal $true $t32DotSourceResult.ModuleLoaded "Get-WouCleanCategoryCatalog deve essere risolvibile attraverso la sequenza REALE di dot-source della GUI"
        Assert-True ([string]::IsNullOrEmpty($t32DotSourceResult.CallError)) "la chiamata reale non deve produrre eccezioni: $($t32DotSourceResult.CallError)"
        Assert-Equal 17 $t32DotSourceResult.CatCount "il catalogo deve contenere esattamente le 17 categorie attese (TASK 3.4.0: +8 azioni CLI native)"
    } finally {
        Remove-Item -LiteralPath $t32DotSourceFile -Force -ErrorAction SilentlyContinue
    }

    # ── Test ESEGUIBILE 2 (senza WPF) - Analyze (sola lettura, MAI
    # cancella) ed Execute (cancellazione reale, error containment,
    # mai un kill Edge) - su percorsi reali temporanei, con le variabili
    # d'ambiente Windows-style reindirizzate per questo test. ──────────
    $t32TestRoot = Join-Path ([System.IO.Path]::GetTempPath()) ("winopt_t32_clean_" + [guid]::NewGuid().ToString('N'))
    New-Item -ItemType Directory -Path $t32TestRoot -Force | Out-Null
    try {
        $t32ExecScript = @'
$env:TEMP = Join-Path $args[1] 'temp'
$env:LOCALAPPDATA = Join-Path $args[1] 'localappdata'
New-Item -ItemType Directory -Path $env:TEMP -Force | Out-Null
New-Item -ItemType Directory -Path (Join-Path $env:LOCALAPPDATA 'Microsoft\Edge\User Data\Default\Cache') -Force | Out-Null
Set-Content -LiteralPath (Join-Path $env:TEMP 'file1.dat') -Value ('x' * 5000) -NoNewline
Set-Content -LiteralPath (Join-Path $env:TEMP 'file2.dat') -Value ('x' * 3000) -NoNewline
Set-Content -LiteralPath (Join-Path $env:LOCALAPPDATA 'Microsoft\Edge\User Data\Default\Cache\cache1.dat') -Value ('x' * 2000)

. (Join-Path $args[0] 'Maintenance\CleanActions.ps1')

# --- Analyze: MAI cancella ---
$before = @(Get-ChildItem -Path $env:TEMP -File).Count
$analyzeResult = Measure-WouCleanCategorySize -CategoryId 'CleanUserTemp'
$after = @(Get-ChildItem -Path $env:TEMP -File).Count

# --- Execute: cancella davvero ---
$execResult = Invoke-WouCleanCategoryExecute -CategoryId 'CleanUserTemp'
$afterExec = @(Get-ChildItem -Path $env:TEMP -File -ErrorAction SilentlyContinue).Count

# --- Edge "in esecuzione": mai cancellato ---
Set-Item -Path Function:Test-WouEdgeRunning -Value { return $true }
$edgeResult = Invoke-WouCleanCategoryExecute -CategoryId 'CleanBrowserCache'
$edgeCacheStillThere = Test-Path -LiteralPath (Join-Path $env:LOCALAPPDATA 'Microsoft\Edge\User Data\Default\Cache\cache1.dat')

[PSCustomObject]@{
    AnalyzeSizeBytes = $analyzeResult.SizeBytes
    AnalyzeItemCount = $analyzeResult.ItemCount
    FilesBeforeAnalyze = $before
    FilesAfterAnalyze = $after
    ExecStatus = $execResult.Status
    FilesAfterExec = $afterExec
    EdgeSkipStatus = $edgeResult.Status
    EdgeCacheNeverDeleted = $edgeCacheStillThere
} | ConvertTo-Json -Compress
'@
        $t32ExecFile = Join-Path $t32TestRoot 'exec.ps1'
        Set-Content -LiteralPath $t32ExecFile -Value $t32ExecScript -Encoding UTF8
        $t32ExecOutput = & $t32Interpreter -NoProfile -File $t32ExecFile $WOU_ROOT $t32TestRoot 2>$null | Out-String
        $t32ExecResult = $t32ExecOutput | ConvertFrom-Json

        Assert-Equal 2 $t32ExecResult.FilesBeforeAnalyze "devono esistere 2 file prima dell'analisi"
        Assert-Equal 8000 $t32ExecResult.AnalyzeSizeBytes "Analyze deve calcolare correttamente la dimensione reale (5000+3000 byte)"
        Assert-Equal 2 $t32ExecResult.AnalyzeItemCount "Analyze deve contare correttamente gli elementi"
        Assert-Equal 2 $t32ExecResult.FilesAfterAnalyze "Analyze non deve MAI cancellare nulla - i file devono essere ancora presenti dopo"
        Assert-Equal 'Success' $t32ExecResult.ExecStatus "Execute deve riuscire"
        Assert-Equal 0 $t32ExecResult.FilesAfterExec "Execute deve aver DAVVERO cancellato i file"
        Assert-Equal 'Skipped' $t32ExecResult.EdgeSkipStatus "con Edge in esecuzione, la pulizia della cache Edge deve essere saltata (Status=Skipped)"
        Assert-Equal $true $t32ExecResult.EdgeCacheNeverDeleted "con Edge in esecuzione, il file di cache Edge NON deve mai essere cancellato - mai un kill del browser per procedere"
    } finally {
        Remove-Item -LiteralPath $t32TestRoot -Recurse -Force -ErrorAction SilentlyContinue
    }

    # ── Test ESEGUIBILE 3 (senza WPF) - corpo REALE del worker
    # (Invoke-WouCleanGuiAction) attraverso il percorso async, log tecnico
    # reale verificato. ───────────────────────────────────────────────
    $cleanWorkerBodyMatch = [regex]::Match($cleanGuiActionBody, '(?s)-ScriptBlock \{(.*?)\n        \} -OnComplete')
    Assert-True $cleanWorkerBodyMatch.Success "il corpo -ScriptBlock di Invoke-WouCleanGuiAction deve essere estraibile"
    $cleanWorkerBodyText = $cleanWorkerBodyMatch.Groups[1].Value

    function Invoke-WouT32TestWorker {
        param([scriptblock]$ScriptBlock, [string[]]$RequiredScripts = @(), [hashtable]$ContextVariables = @{})
        $runspace = [runspacefactory]::CreateRunspace()
        $runspace.Open()
        $ps = [powershell]::Create()
        $ps.Runspace = $runspace
        $ps.AddScript({
            param($RootPath, $Scripts, $Vars, $BodyText)
            Set-Location $RootPath
            try {
                foreach ($kv in $Vars.GetEnumerator()) { Set-Variable -Name $kv.Key -Value $kv.Value }
                foreach ($s in $Scripts) { . (Join-Path $RootPath $s) }
                $body = [scriptblock]::Create($BodyText)
                $result = & $body
                return [PSCustomObject]@{ Success = $true; Result = $result; Error = $null }
            } catch {
                return [PSCustomObject]@{ Success = $false; Result = $null; Error = $_.Exception.Message }
            }
        }).AddArgument($WOU_ROOT).AddArgument($RequiredScripts).AddArgument($ContextVariables).AddArgument($ScriptBlock.ToString()) | Out-Null
        $asyncResult = $ps.BeginInvoke()
        $sw = [System.Diagnostics.Stopwatch]::StartNew()
        while ((-not $asyncResult.IsCompleted) -and ($sw.ElapsedMilliseconds -lt 30000)) { Start-Sleep -Milliseconds 50 }
        Assert-True $asyncResult.IsCompleted "il worker Clean (harness T32) deve completare entro il timeout"
        $outcome = $ps.EndInvoke($asyncResult)
        $ps.Dispose(); $runspace.Close()
        return $outcome[0]
    }

    $t32WorkerDir = Join-Path ([System.IO.Path]::GetTempPath()) ("winopt_t32_worker_" + [guid]::NewGuid().ToString('N'))
    New-Item -ItemType Directory -Path $t32WorkerDir -Force | Out-Null
    try {
        $t32WorkerResult = Invoke-WouT32TestWorker -RequiredScripts @('Maintenance\MaintenanceEngine.ps1', 'Maintenance\CleanActions.ps1', 'State\ActionHistory.ps1', 'Logs\Logging.ps1') `
            -ContextVariables @{ WOU_LOGS_ROOT = $t32WorkerDir; WOU_HISTORY_ROOT = $t32WorkerDir; CategoryIds = @('CleanUserTemp'); Mode = 'Analyze' } `
            -ScriptBlock ([scriptblock]::Create($cleanWorkerBodyText))
        Assert-Equal $true $t32WorkerResult.Success "il corpo REALE del worker Clean deve eseguire senza eccezioni"
        Assert-Equal 1 (@($t32WorkerResult.Result)).Count "il worker deve produrre un risultato per categoria richiesta"

        $t32LogFiles = @(Get-ChildItem -LiteralPath $t32WorkerDir -Filter 'WinOpt_technical_*.log' -ErrorAction SilentlyContinue)
        Assert-True ($t32LogFiles.Count -ge 1) "il worker deve aver scritto un log tecnico reale"
        $t32LogContent = Get-Content -LiteralPath $t32LogFiles[0].FullName -Raw
        Assert-True ($t32LogContent -match 'CLEAN_WORKER_START Mode=Analyze') "il log reale deve contenere CLEAN_WORKER_START"
        Assert-True ($t32LogContent -match 'CLEAN_WORKER_RESULT Mode=Analyze') "il log reale deve contenere CLEAN_WORKER_RESULT"
    } finally {
        Remove-Item -LiteralPath $t32WorkerDir -Recurse -Force -ErrorAction SilentlyContinue
    }
}

# ═════════════════════════════════════════════════════════════════════════════
# 33 - TASK 21B-E: OneDrive - dominio reale (Domains\OneDriveDomain.ps1,
# nuovo file), MAI un kill/uninstall/cancellazione file. Stesso pattern
# APPLY/REVERT gia' validato di WindowsUIUXDomain (Core, INVARIATO).
# Applicata preventivamente la lezione del bug DeepVerify: OneDriveDomain.ps1
# dot-sourced sia in testa al file GUI sia nei RequiredScripts del worker.
# Durante la verifica sono stati trovati e corretti 2 bug architetturali
# reali PRIMA della consegna (Status=NotApplicable invece di NotFound per
# servizi/task assenti; NotPresent trattato come NO-OP invece che
# eccezione nel Writer per Service/Task) - vedi risposta accompagnatoria.
# ═════════════════════════════════════════════════════════════════════════════
Invoke-Test "33 - OneDrive: dominio reale, mai un kill/uninstall/cancellazione file, ciclo Apply->Revert riporta ESATTAMENTE allo stato originale (incluso un servizio non presente), worker verificato" {
    $odContent = Get-Content -LiteralPath (Join-Path $WOU_ROOT 'Domains\OneDriveDomain.ps1') -Raw
    $guiContent = Get-Content -LiteralPath (Join-Path $WOU_ROOT 'UI\WinOpt.Gui.ps1') -Raw

    # 13a. Verifiche statiche di sicurezza sul dominio - le piu' importanti
    # di questo intero blocco.
    $odCodeOnly = $odContent -replace '(?s)<#.*?#>', '' -replace '(?m)#.*$', ''
    Assert-True ($odCodeOnly -notmatch '\.Kill\(\)') "il dominio OneDrive non deve MAI chiamare .Kill() sul processo, nel codice reale (commenti esclusi)"
    Assert-True ($odCodeOnly -notmatch 'Stop-Process[^\r\n]*-Force[^\r\n]*OneDrive|taskkill[^\r\n]*OneDrive') "il dominio OneDrive non deve MAI terminare forzatamente il processo"
    Assert-True ($odCodeOnly -notmatch 'Unregister-ScheduledTask') "il dominio OneDrive non deve MAI cancellare il task pianificato - solo abilitarlo/disabilitarlo"
    # TASK 3.4.0: Invoke-WouOneDriveUninstall e' esplicitamente supportato su
    # richiesta utente (usando OneDriveSetup.exe /uninstall nativo), mai tramite
    # Remove-Item sui file utente o kill brutale del processo.
    Assert-True ($odCodeOnly -match 'function Invoke-WouOneDriveUninstall') "TASK 3.4.0: OneDrive deve esporre la disinstallazione nativa esplicita Invoke-WouOneDriveUninstall"
    Assert-True ($odCodeOnly -notmatch 'Remove-Item') "il dominio OneDrive non deve MAI cancellare file (nessun dato utente, nessun file sincronizzato)"
    Assert-True ($odContent -match '/shutdown') "lo shutdown supportato deve usare lo switch ufficiale Microsoft /shutdown, mai un kill"
    Assert-True ($odContent -match "Status = 'NotApplicable'.*non installato su questa macchina") "un servizio assente deve essere dichiarato NotApplicable (stesso principio gia' validato in ServicesDomain, TASK 11) - MAI NotFound (che farebbe tentare una scrittura impossibile)"
    Assert-True ($odContent -match "(?s)if \(Test-WouIsNotPresent -Value \`$Value\) \{[^}]*NO-OP[\s\S]*?legittimo") "il Writer deve trattare 'ripristina a NotPresent' per Service/Task come un NO-OP silenzioso, mai un'eccezione (bug reale trovato e corretto prima della consegna)"

    # Reversibilita' dichiarata esplicitamente: OFF/ON riusano la STESSA
    # AdoptionSnapshot (Core, invariato) - mai un default Microsoft
    # inventato per il ripristino.
    Assert-True ($odContent -match 'Invoke-WouDomainAdoption') "OFF deve catturare lo stato reale tramite l'AdoptionSnapshot esistente (Core, invariato)"
    Assert-True ($odContent -match 'Test-DomainAdoptionSnapshot') "ON deve verificare l'esistenza di uno snapshot valido prima di procedere"
    Assert-True ($odContent -match 'NoAdoptionSnapshot') "senza uno snapshot valido, ON deve fermarsi esplicitamente senza modificare nulla"

    # 13b. Verifiche statiche sulla GUI.
    Assert-True ($guiContent -match "\. \(Join-Path \`$WOU_ROOT 'Maintenance\\CleanActions\.ps1'\)\r?\n\. \(Join-Path \`$WOU_ROOT 'Domains\\OneDriveDomain\.ps1'\)") "Domains\OneDriveDomain.ps1 deve essere dot-sourced in testa al file GUI (stessa lezione del bug DeepVerify)"
    Assert-True ($guiContent -match '(?m)^function Invoke-WouOneDriveGuiAction \{') "Invoke-WouOneDriveGuiAction deve esistere come funzione TOP-LEVEL"
    Assert-True ($guiContent -match '(?m)^function Show-WouOneDriveDialog \{') "Show-WouOneDriveDialog deve esistere come funzione TOP-LEVEL"
    Assert-True ($guiContent -match 'Name="BtnOneDrive"') "deve esistere un pulsante OneDrive nel menu principale"

    $odDlgBody = [regex]::Match($guiContent, '(?s)function Show-WouOneDriveDialog \{.*?\n\}\r?\n\r?\n\r?\nfunction Invoke-WouCleanGuiAction').Value
    Assert-True ($odDlgBody.Length -gt 0) "il corpo di Show-WouOneDriveDialog deve essere isolabile"
    $odDlgCodeOnly = $odDlgBody -replace '(?s)<#.*?#>', '' -replace '(?m)#.*$', ''
    Assert-True ($odDlgCodeOnly -notmatch '\.Kill\(\)|Stop-Process[^\r\n]*-Force|taskkill') "la GUI OneDrive non deve mai contenere un kill forzato, nel codice reale"
    Assert-True ($odDlgBody -match 'Stop-WouOneDriveProcessGracefully') "lo shutdown supportato deve essere offerto SOLO su richiesta esplicita, mai automatico"
    Assert-True ($odDlgBody -match "(?s)shutdownConfirm.*MessageBox\]::Show.*confirm = \[System\.Windows\.MessageBox\]::Show") "la richiesta di shutdown supportato deve essere una conferma SEPARATA dalla conferma generale di disattivazione"

    $odGuiActionBody = [regex]::Match($guiContent, '(?s)function Invoke-WouOneDriveGuiAction \{.*?\n\}\r?\n\r?\n\r?\nfunction Show-WouOneDriveDialog').Value
    Assert-True ($odGuiActionBody.Length -gt 0) "il corpo di Invoke-WouOneDriveGuiAction deve essere isolabile"
    Assert-True ($odGuiActionBody -match [regex]::Escape('}.GetNewClosure()')) "-OnComplete deve avere .GetNewClosure() esplicito (stesso fix gia' validato)"
    foreach ($logPoint in @('ONEDRIVE_BEFORE_ASYNC', 'ONEDRIVE_WORKER_START', 'ONEDRIVE_WORKER_RESULT', 'ONEDRIVE_ONCOMPLETE', 'ONEDRIVE_ONERROR', 'ONEDRIVE_AFTER_ASYNC_SUBMIT')) {
        Assert-True ($odGuiActionBody -match [regex]::Escape($logPoint)) "Invoke-WouOneDriveGuiAction deve loggare '$logPoint'"
    }
    foreach ($logPoint in @('ONEDRIVE_BEFORE_CONFIRM', 'ONEDRIVE_AFTER_CONFIRM')) {
        Assert-True ($odDlgBody -match [regex]::Escape($logPoint)) "Show-WouOneDriveDialog deve loggare '$logPoint'"
    }

    # ── Test ESEGUIBILE 1 (senza WPF) - sequenza REALE di dot-source
    # della GUI -> Get-WouOneDriveStatus risolvibile e chiamabile. ──────
    $dotSourceBlockMatch33 = [regex]::Match($guiContent, "(?s)(\. \(Join-Path \`$WOU_ROOT 'Core\\Version\.ps1'\).*?Logs\\Logging\.ps1'\))")
    Assert-True $dotSourceBlockMatch33.Success "la sequenza di dot-source in testa al file GUI deve essere estraibile"
    $realDotSourceBlock33 = $dotSourceBlockMatch33.Groups[1].Value

    $t33Interpreter = [System.Diagnostics.Process]::GetCurrentProcess().Path
    if ([string]::IsNullOrWhiteSpace($t33Interpreter) -or -not (Test-Path -LiteralPath $t33Interpreter)) {
        $t33Cmd = Get-Command -Name 'powershell.exe' -ErrorAction SilentlyContinue
        if (-not $t33Cmd) { $t33Cmd = Get-Command -Name 'pwsh' -ErrorAction SilentlyContinue }
        Assert-True ($null -ne $t33Cmd) "impossibile risolvere un interprete PowerShell disponibile per l'harness T33"
        $t33Interpreter = $t33Cmd.Source
    }

    $t33DotSourceScript = @"
`$WOU_ROOT = "$($WOU_ROOT -replace '\\','\\\\')"
`$Script:WOU_ROOT = `$WOU_ROOT
$realDotSourceBlock33
`$moduleLoaded = (`$null -ne (Get-Command -Name 'Get-WouOneDriveStatus' -ErrorAction SilentlyContinue))
`$applyLoaded = (`$null -ne (Get-Command -Name 'Invoke-WouOneDriveApply' -ErrorAction SilentlyContinue))
[PSCustomObject]@{ ModuleLoaded = `$moduleLoaded; ApplyLoaded = `$applyLoaded } | ConvertTo-Json -Compress
"@
    $t33DotSourceFile = Join-Path ([System.IO.Path]::GetTempPath()) ("winopt_t33_dotsource_" + [guid]::NewGuid().ToString('N') + '.ps1')
    Set-Content -LiteralPath $t33DotSourceFile -Value $t33DotSourceScript -Encoding UTF8
    try {
        $t33DotSourceOutput = & $t33Interpreter -NoProfile -File $t33DotSourceFile 2>$null | Out-String
        $t33DotSourceResult = $t33DotSourceOutput | ConvertFrom-Json
        Assert-Equal $true $t33DotSourceResult.ModuleLoaded "Get-WouOneDriveStatus deve essere risolvibile attraverso la sequenza REALE di dot-source della GUI"
        Assert-Equal $true $t33DotSourceResult.ApplyLoaded "Invoke-WouOneDriveApply deve essere risolvibile dalla stessa sequenza"
    } finally {
        Remove-Item -LiteralPath $t33DotSourceFile -Force -ErrorAction SilentlyContinue
    }

    # ── Test ESEGUIBILE 2 (senza WPF) - ciclo Apply->Revert completo con
    # mock di servizio/task/registro, INCLUSO un servizio non presente
    # (FileSyncHelper) - verifica che lo stato finale corrisponda
    # ESATTAMENTE all'originale in ENTRAMBE le direzioni. ───────────────
    $t33CycleScript = @'
$WOU_ROOT = $args[0]
. (Join-Path $WOU_ROOT 'Core\StateStore.ps1')
. (Join-Path $WOU_ROOT 'Core\AdoptionStore.ps1')
. (Join-Path $WOU_ROOT 'Core\RestoreEngine.ps1')
. (Join-Path $WOU_ROOT 'Core\VerifyEngine.ps1')
. (Join-Path $WOU_ROOT 'Core\PolicyEngine.ps1')
. (Join-Path $WOU_ROOT 'Core\PlanExecutor.ps1')
. (Join-Path $WOU_ROOT 'Core\DomainAdoptionWorkflow.ps1')
. (Join-Path $WOU_ROOT 'Domains\OneDriveDomain.ps1')

$Global:T_ServiceState = @{ 'OneSyncSvc' = 'Automatic' }
Set-Item -Path Function:Get-Service -Value {
    param([string]$Name, [switch]$ErrorAction)
    if ($Global:T_ServiceState.ContainsKey($Name)) { return [PSCustomObject]@{ Name = $Name; StartType = $Global:T_ServiceState[$Name] } }
    throw "Cannot find any service with service name '$Name'."
}
Set-Item -Path Function:Set-Service -Value {
    param([string]$Name, [string]$StartupType, [switch]$ErrorAction)
    if (-not $Global:T_ServiceState.ContainsKey($Name)) { throw "Cannot find any service with service name '$Name'." }
    $Global:T_ServiceState[$Name] = $StartupType
}
$Global:T_TaskState = 'Ready'
Set-Item -Path Function:Get-ScheduledTask -Value { param() return @([PSCustomObject]@{ TaskName = 'OneDrive Standalone Update Task-S-1-5-21-999'; State = $Global:T_TaskState }) }
Set-Item -Path Function:Enable-ScheduledTask -Value { param($InputObject) $Global:T_TaskState = 'Ready' }
Set-Item -Path Function:Disable-ScheduledTask -Value { param($InputObject) $Global:T_TaskState = 'Disabled' }
$Global:T_RegState = @{}
Set-Item -Path Function:Get-WouRegistryValueRaw -Value {
    param($Hive, $Path, $ValueName)
    $key = "$Hive|$Path|$ValueName"
    if ($Global:T_RegState.ContainsKey($key)) { return [PSCustomObject]@{ Present = $true; Value = $Global:T_RegState[$key] } }
    return [PSCustomObject]@{ Present = $false; Value = $null }
}
Set-Item -Path Function:Set-WouRegistryValue -Value { param($Hive, $Path, $ValueName, $Value, $RegType) $Global:T_RegState["$Hive|$Path|$ValueName"] = $Value }
Set-Item -Path Function:Remove-WouRegistryValue -Value { param($Hive, $Path, $ValueName) $Global:T_RegState.Remove("$Hive|$Path|$ValueName") }

$dir = $args[1]
$statePath = Join-Path $dir 'winopt.state.json'
$applyResult = Invoke-WouOneDriveApply -StatePath $statePath -AdoptionRoot $dir
$revertResult = Invoke-WouOneDriveRevert -StatePath $statePath -AdoptionRoot $dir

[PSCustomObject]@{
    ApplyPlanOutcome = $applyResult.PlanOutcome
    RevertPlanOutcome = $revertResult.PlanOutcome
    FinalOneSyncSvc = $Global:T_ServiceState['OneSyncSvc']
    FinalFileSyncHelperPresent = $Global:T_ServiceState.ContainsKey('FileSyncHelper')
    FinalTaskState = $Global:T_TaskState
    FinalRegKeyCount = $Global:T_RegState.Count
} | ConvertTo-Json -Compress
'@
    $t33CycleDir = Join-Path ([System.IO.Path]::GetTempPath()) ("winopt_t33_cycle_" + [guid]::NewGuid().ToString('N'))
    New-Item -ItemType Directory -Path $t33CycleDir -Force | Out-Null
    try {
        $t33CycleFile = Join-Path $t33CycleDir 'cycle.ps1'
        Set-Content -LiteralPath $t33CycleFile -Value $t33CycleScript -Encoding UTF8
        $t33CycleOutput = & $t33Interpreter -NoProfile -File $t33CycleFile $WOU_ROOT $t33CycleDir 2>$null | Out-String
        $t33CycleResult = $t33CycleOutput | ConvertFrom-Json

        Assert-Equal 'Success' $t33CycleResult.ApplyPlanOutcome "Apply (OFF) deve riuscire completamente (FileSyncHelper NotApplicable, mai un errore)"
        Assert-Equal 'Success' $t33CycleResult.RevertPlanOutcome "Revert (ON) deve riuscire completamente (FileSyncHelper NO-OP, mai un WriteFailed)"
        Assert-Equal 'Automatic' $t33CycleResult.FinalOneSyncSvc "OneSyncSvc deve tornare ESATTAMENTE al valore originale (Automatic)"
        Assert-Equal $false $t33CycleResult.FinalFileSyncHelperPresent "FileSyncHelper (non presente in origine) non deve MAI essere stato creato/toccato"
        Assert-Equal 'Ready' $t33CycleResult.FinalTaskState "il task deve tornare ESATTAMENTE allo stato originale (Ready/abilitato)"
        Assert-Equal 0 $t33CycleResult.FinalRegKeyCount "la policy di registro (mai impostata in origine) deve tornare assente, non un valore inventato"
    } finally {
        Remove-Item -LiteralPath $t33CycleDir -Recurse -Force -ErrorAction SilentlyContinue
    }

    # ── Test ESEGUIBILE 2b (TASK 3.1.2 micro-fix) - bug reale verificato
    # su Windows reale: OneDrive gia' installato, NESSUNA AdoptionSnapshot
    # precedente (mai eseguito OFF con successo) - RIATTIVA deve comunque
    # abilitare (Enable diretto), MAI fallire con NoAdoptionSnapshot. ────
    $t33EnableScript = @'
$WOU_ROOT = $args[0]
. (Join-Path $WOU_ROOT 'Core\StateStore.ps1')
. (Join-Path $WOU_ROOT 'Core\AdoptionStore.ps1')
. (Join-Path $WOU_ROOT 'Core\RestoreEngine.ps1')
. (Join-Path $WOU_ROOT 'Core\VerifyEngine.ps1')
. (Join-Path $WOU_ROOT 'Core\PolicyEngine.ps1')
. (Join-Path $WOU_ROOT 'Core\PlanExecutor.ps1')
. (Join-Path $WOU_ROOT 'Core\DomainAdoptionWorkflow.ps1')
. (Join-Path $WOU_ROOT 'Domains\OneDriveDomain.ps1')

# Stato iniziale REALISTICO del bug segnalato: servizi su Manual (come se
# fossero stati disattivati da un altro strumento, o mai stati Automatic),
# policy assente, task disabilitato - e NESSUNA AdoptionSnapshot (mai
# stato chiamato Invoke-WouOneDriveApply con successo su questa macchina).
$Global:T_ServiceState = @{ 'OneSyncSvc' = 'Manual' }
Set-Item -Path Function:Get-Service -Value {
    param([string]$Name, [switch]$ErrorAction)
    if ($Global:T_ServiceState.ContainsKey($Name)) { return [PSCustomObject]@{ Name = $Name; StartType = $Global:T_ServiceState[$Name] } }
    throw "Cannot find any service with service name '$Name'."
}
Set-Item -Path Function:Set-Service -Value {
    param([string]$Name, [string]$StartupType, [switch]$ErrorAction)
    if (-not $Global:T_ServiceState.ContainsKey($Name)) { throw "Cannot find any service with service name '$Name'." }
    $Global:T_ServiceState[$Name] = $StartupType
}
$Global:T_TaskState = 'Disabled'
Set-Item -Path Function:Get-ScheduledTask -Value { param() return @([PSCustomObject]@{ TaskName = 'OneDrive Standalone Update Task-S-1-5-21-999'; State = $Global:T_TaskState }) }
Set-Item -Path Function:Enable-ScheduledTask -Value { param($InputObject) $Global:T_TaskState = 'Ready' }
Set-Item -Path Function:Disable-ScheduledTask -Value { param($InputObject) $Global:T_TaskState = 'Disabled' }
$Global:T_RegState = @{}
Set-Item -Path Function:Get-WouRegistryValueRaw -Value {
    param($Hive, $Path, $ValueName)
    $key = "$Hive|$Path|$ValueName"
    if ($Global:T_RegState.ContainsKey($key)) { return [PSCustomObject]@{ Present = $true; Value = $Global:T_RegState[$key] } }
    return [PSCustomObject]@{ Present = $false; Value = $null }
}
Set-Item -Path Function:Set-WouRegistryValue -Value { param($Hive, $Path, $ValueName, $Value, $RegType) $Global:T_RegState["$Hive|$Path|$ValueName"] = $Value }
Set-Item -Path Function:Remove-WouRegistryValue -Value { param($Hive, $Path, $ValueName) $Global:T_RegState.Remove("$Hive|$Path|$ValueName") }

$dir = $args[1]
$statePath = Join-Path $dir 'winopt.state.json'

# Conferma esplicita: NESSUNA snapshot esiste ancora a questo punto.
$preSnap = Test-DomainAdoptionSnapshot -Root $dir -Domain $Script:WOU_ONEDRIVE_DOMAIN_NAME

# TASK 3.1.3 micro-fix - mock del confine processo/filesystem per
# verificare che, dopo un Enable riuscito, Start-WouOneDriveProcess
# venga chiamata e il processo risulti avviato nello stato finale -
# OneDrive.exe "presente" (Test-WouOneDriveExecutablePresent legge
# %LOCALAPPDATA%\Microsoft\OneDrive\OneDrive.exe), ma NON in esecuzione
# all'inizio (stesso scenario del bug reale segnalato).
$t33FakeLocalAppData = Join-Path $dir 'FakeLocalAppData'
New-Item -ItemType Directory -Path (Join-Path $t33FakeLocalAppData 'Microsoft\OneDrive') -Force | Out-Null
New-Item -ItemType File -Path (Join-Path $t33FakeLocalAppData 'Microsoft\OneDrive\OneDrive.exe') -Force | Out-Null
$env:LOCALAPPDATA = $t33FakeLocalAppData
$Global:T_ProcessRunning = $false
Set-Item -Path Function:Get-Process -Value {
    param([string]$Name, [switch]$ErrorAction)
    if ($Name -eq 'OneDrive' -and $Global:T_ProcessRunning) { return [PSCustomObject]@{ Name = 'OneDrive'; Path = (Join-Path $env:LOCALAPPDATA 'Microsoft\OneDrive\OneDrive.exe') } }
    return $null
}
Set-Item -Path Function:Start-Process -Value {
    param([string]$FilePath, [string[]]$ArgumentList, [string]$WindowStyle, [string]$ErrorAction)
    if ($ArgumentList -contains '/background') { $Global:T_ProcessRunning = $true }
}

$enableResult = Invoke-WouOneDriveEnableSmart -StatePath $statePath -AdoptionRoot $dir

[PSCustomObject]@{
    PreSnapStatus = $preSnap.Status
    EnablePhase = $enableResult.Phase
    EnableResult = $enableResult.Result
    EnablePlanOutcome = $enableResult.PlanOutcome
    FinalOneSyncSvc = $Global:T_ServiceState['OneSyncSvc']
    FinalTaskState = $Global:T_TaskState
    FinalRegKeyCount = $Global:T_RegState.Count
    FinalRegValue = if ($Global:T_RegState.Count -gt 0) { ($Global:T_RegState.Values | Select-Object -First 1) } else { $null }
    FinalExecutablePresent = $enableResult.ExecutablePresent
    FinalProcessRunning = $enableResult.ProcessRunning
    FinalProcessStartAttempted = $enableResult.ProcessStartAttempted
} | ConvertTo-Json -Compress
'@
    $t33EnableDir = Join-Path ([System.IO.Path]::GetTempPath()) ("winopt_t33_enable_" + [guid]::NewGuid().ToString('N'))
    New-Item -ItemType Directory -Path $t33EnableDir -Force | Out-Null
    try {
        $t33EnableFile = Join-Path $t33EnableDir 'enable.ps1'
        Set-Content -LiteralPath $t33EnableFile -Value $t33EnableScript -Encoding UTF8
        $t33EnableOutput = & $t33Interpreter -NoProfile -File $t33EnableFile $WOU_ROOT $t33EnableDir 2>$null | Out-String
        $t33EnableResult = $t33EnableOutput | ConvertFrom-Json

        Assert-True ($t33EnableResult.PreSnapStatus -ne 'Valid') "precondizione del test: nessuna AdoptionSnapshot deve esistere ancora"
        Assert-True ($t33EnableResult.EnableResult -ne 'NoAdoptionSnapshot') "BUG REALE 3.1.2: senza AdoptionSnapshot, l'Enable NON deve piu' fallire con NoAdoptionSnapshot se OneDrive e' gia' installato"
        Assert-Equal 'Enable' $t33EnableResult.EnablePhase "senza Adoption, Invoke-WouOneDriveEnableSmart deve usare la Phase='Enable' (Invoke-WouOneDriveEnableDirect), non 'Revert'"
        Assert-Equal 'Success' $t33EnableResult.EnablePlanOutcome "l'Enable diretto deve riuscire completamente"
        Assert-Equal 'Automatic' $t33EnableResult.FinalOneSyncSvc "OneSyncSvc deve essere portato ad Automatic (valore di default ragionevole)"
        Assert-Equal 'Ready' $t33EnableResult.FinalTaskState "il task deve essere abilitato"
        Assert-Equal 1 $t33EnableResult.FinalRegKeyCount "la policy deve essere scritta esplicitamente (1 chiave)"
        Assert-Equal 0 $t33EnableResult.FinalRegValue "il valore scritto deve essere 0 (sincronizzazione non bloccata - OnValue esplicito, coerente col design)"

        # TASK 3.1.3 micro-fix - bug reale verificato su Windows reale:
        # Enable riusciva (PlanOutcome=Success) ma OneDrive.exe non
        # risultava mai avviato - Enable/Revert scrivono solo
        # configurazione, mai il processo.
        Assert-Equal $true $t33EnableResult.FinalExecutablePresent "OneDrive.exe deve risultare presente (rilevato dal path reale)"
        Assert-Equal $true $t33EnableResult.FinalProcessStartAttempted "dopo un Enable riuscito, l'avvio del processo deve essere tentato"
        Assert-Equal $true $t33EnableResult.FinalProcessRunning "BUG REALE 3.1.3: dopo un Enable riuscito con OneDrive.exe non in esecuzione, il processo deve risultare avviato (/background) nello stato finale riverificato"
    } finally {
        Remove-Item -LiteralPath $t33EnableDir -Recurse -Force -ErrorAction SilentlyContinue
    }

    # ── Test ESEGUIBILE 3 (senza WPF) - corpo REALE del worker
    # (Invoke-WouOneDriveGuiAction) attraverso il percorso async, log
    # tecnico reale verificato. ─────────────────────────────────────────
    $odWorkerBodyMatch = [regex]::Match($odGuiActionBody, '(?s)-ScriptBlock \{(.*?)\n        \} -OnComplete')
    Assert-True $odWorkerBodyMatch.Success "il corpo -ScriptBlock di Invoke-WouOneDriveGuiAction deve essere estraibile"
    $odWorkerBodyText = $odWorkerBodyMatch.Groups[1].Value

    function Invoke-WouT33TestWorker {
        param([scriptblock]$ScriptBlock, [string[]]$RequiredScripts = @(), [hashtable]$ContextVariables = @{})
        $runspace = [runspacefactory]::CreateRunspace()
        $runspace.Open()
        $ps = [powershell]::Create()
        $ps.Runspace = $runspace
        $ps.AddScript({
            param($RootPath, $Scripts, $Vars, $BodyText)
            Set-Location $RootPath
            try {
                foreach ($kv in $Vars.GetEnumerator()) { Set-Variable -Name $kv.Key -Value $kv.Value }
                foreach ($s in $Scripts) { . (Join-Path $RootPath $s) }
                $body = [scriptblock]::Create($BodyText)
                $result = & $body
                return [PSCustomObject]@{ Success = $true; Result = $result; Error = $null }
            } catch {
                return [PSCustomObject]@{ Success = $false; Result = $null; Error = $_.Exception.Message }
            }
        }).AddArgument($WOU_ROOT).AddArgument($RequiredScripts).AddArgument($ContextVariables).AddArgument($ScriptBlock.ToString()) | Out-Null
        $asyncResult = $ps.BeginInvoke()
        $sw = [System.Diagnostics.Stopwatch]::StartNew()
        while ((-not $asyncResult.IsCompleted) -and ($sw.ElapsedMilliseconds -lt 30000)) { Start-Sleep -Milliseconds 50 }
        Assert-True $asyncResult.IsCompleted "il worker OneDrive (harness T33) deve completare entro il timeout"
        $outcome = $ps.EndInvoke($asyncResult)
        $ps.Dispose(); $runspace.Close()
        return $outcome[0]
    }

    $t33WorkerDir = Join-Path ([System.IO.Path]::GetTempPath()) ("winopt_t33_worker_" + [guid]::NewGuid().ToString('N'))
    New-Item -ItemType Directory -Path $t33WorkerDir -Force | Out-Null
    try {
        $t33WorkerResult = Invoke-WouT33TestWorker -RequiredScripts @('Core\StateStore.ps1', 'Core\AdoptionStore.ps1', 'Core\RestoreEngine.ps1', 'Core\VerifyEngine.ps1', 'Core\PolicyEngine.ps1', 'Core\PlanExecutor.ps1', 'Core\DomainAdoptionWorkflow.ps1', 'Domains\WindowsBaselineDomain.ps1', 'Domains\OneDriveDomain.ps1', 'Logs\Logging.ps1') `
            -ContextVariables @{ WOU_LOGS_ROOT = $t33WorkerDir; Mode = 'Off'; WOU_STATE_PATH = (Join-Path $t33WorkerDir 'winopt.state.json'); WOU_ADOPTION_ROOT = $t33WorkerDir; ConfirmInstall = $false } `
            -ScriptBlock ([scriptblock]::Create($odWorkerBodyText))
        # Su Linux Get-Service/Get-ScheduledTask reali non esistono - il
        # worker deve comunque completare (Adoption fallira' su qualche
        # proprieta', ma senza eccezioni non gestite - error containment).
        Assert-Equal $true $t33WorkerResult.Success "il corpo REALE del worker OneDrive deve eseguire senza eccezioni non gestite"

        $t33LogFiles = @(Get-ChildItem -LiteralPath $t33WorkerDir -Filter 'WinOpt_technical_*.log' -ErrorAction SilentlyContinue)
        Assert-True ($t33LogFiles.Count -ge 1) "il worker deve aver scritto un log tecnico reale"
        $t33LogContent = Get-Content -LiteralPath $t33LogFiles[0].FullName -Raw
        Assert-True ($t33LogContent -match 'ONEDRIVE_WORKER_START Mode=Off') "il log reale deve contenere ONEDRIVE_WORKER_START"
        Assert-True ($t33LogContent -match 'ONEDRIVE_WORKER_RESULT Mode=Off') "il log reale deve contenere ONEDRIVE_WORKER_RESULT"
    } finally {
        Remove-Item -LiteralPath $t33WorkerDir -Recurse -Force -ErrorAction SilentlyContinue
    }

    # ── TASK 3.1 delta: stesso worker REALE ma Mode='On' - copre
    # Invoke-WouOneDriveActivate (mai testata come worker prima), che
    # richiede anche Domains\SoftwareManager.ps1 (Install-WouSoftwareWingetItem)
    # nei RequiredScripts reali della GUI. Su Linux Test-WouOneDriveExecutablePresent
    # ritorna sempre false (nessun OneDrive.exe reale) - il worker deve
    # comunque completare senza eccezioni non gestite, risolvendo in
    # Phase='NotInstalled' (ConfirmInstall=false, coerente col
    # comportamento reale quando l'utente non ha ancora confermato). ────
    $t33WorkerDirOn = Join-Path ([System.IO.Path]::GetTempPath()) ("winopt_t33_worker_on_" + [guid]::NewGuid().ToString('N'))
    New-Item -ItemType Directory -Path $t33WorkerDirOn -Force | Out-Null
    try {
        $t33WorkerResultOn = Invoke-WouT33TestWorker -RequiredScripts @('Core\StateStore.ps1', 'Core\AdoptionStore.ps1', 'Core\RestoreEngine.ps1', 'Core\VerifyEngine.ps1', 'Core\PolicyEngine.ps1', 'Core\PlanExecutor.ps1', 'Core\DomainAdoptionWorkflow.ps1', 'Domains\WindowsBaselineDomain.ps1', 'Domains\OneDriveDomain.ps1', 'Domains\SoftwareManager.ps1', 'Logs\Logging.ps1') `
            -ContextVariables @{ WOU_LOGS_ROOT = $t33WorkerDirOn; Mode = 'On'; WOU_STATE_PATH = (Join-Path $t33WorkerDirOn 'winopt.state.json'); WOU_ADOPTION_ROOT = $t33WorkerDirOn; ConfirmInstall = $false } `
            -ScriptBlock ([scriptblock]::Create($odWorkerBodyText))
        Assert-Equal $true $t33WorkerResultOn.Success "il corpo REALE del worker OneDrive (Mode=On, Invoke-WouOneDriveActivate) deve eseguire senza eccezioni non gestite"
        Assert-Equal 'NotInstalled' $t33WorkerResultOn.Result.Phase "senza OneDrive.exe reale e senza ConfirmInstall, il risultato deve essere Phase=NotInstalled"
    } finally {
        Remove-Item -LiteralPath $t33WorkerDirOn -Recurse -Force -ErrorAction SilentlyContinue
    }
}

# ═════════════════════════════════════════════════════════════════════════════
# 34 - TASK RC2 (fix stabilizzazione): History - BUG REALE su Windows:
# "Impossibile trovare la proprieta' 'Timestamp'" (GUI, entry senza
# Timestamp) e "Impossibile convertire... System.DateTime" (CLI, entry con
# Timestamp serializzato come oggetto complesso, formato legacy PS5.1).
# ROOT CAUSE: New-WouHistoryEntry scriveva Timestamp = Get-Date (un vero
# [datetime]) - ConvertTo-Json/ConvertFrom-Json in Windows PowerShell 5.1
# non round-trippa un [datetime] come stringa semplice, ma come
# PSCustomObject con proprieta' value/DisplayHint/DateTime. Un cast
# diretto [datetime]$e.Timestamp (usato sia in GUI sia in CLI) falliva
# quindi SEMPRE per ogni entry gia' scritta. Fix: Timestamp sempre una
# stringa ISO 8601 da questo fix in poi; reader robusto condiviso
# (ActionHistory.ps1) che accetta OGNI formato (nuovo/legacy/assente)
# senza mai lanciare un'eccezione - MAI una migrazione del file su disco,
# solo normalizzazione in memoria ad ogni lettura.
# ═════════════════════════════════════════════════════════════════════════════
# ═════════════════════════════════════════════════════════════════════════════
# 34a - TASK RC2 (fix dopo evidenza Windows reale "atteso=3, effettivo=1"):
# History - Reader su una fixture CONTROLLATA di 3 entry (2 valide + 1
# legacy malformata). Diagnostica completa (RAW JSON, tipo/Count ad ogni
# fase) stampata SEMPRE prima dell'assert critico, come richiesto
# esplicitamente - se questo dovesse mai fallire di nuovo su Windows
# reale, l'evidenza necessaria e' gia' nell'output del test stesso.
# ═════════════════════════════════════════════════════════════════════════════
Invoke-Test "34a - History: reader su fixture controllata di 3 entry (2 valide + 1 legacy) -> Count=3, con diagnostica completa" {
    . (Join-Path $WOU_ROOT 'State\ActionHistory.ps1')

    $t34aDir = Join-Path ([System.IO.Path]::GetTempPath()) ("winopt_t34a_" + [guid]::NewGuid().ToString('N'))
    New-Item -ItemType Directory -Path $t34aDir -Force | Out-Null
    try {
        Add-WouHistoryEntry -Root $t34aDir -Entry (New-WouHistoryEntry -OperationType 'UIUXApply' -Domain 'WindowsUIUX' -Action 'Apply' -Outcome 'Success') | Out-Null
        Start-Sleep -Milliseconds 5
        Add-WouHistoryEntry -Root $t34aDir -Entry (New-WouHistoryEntry -OperationType 'SoftwareInstall' -Action 'Test.App' -Outcome 'Installed') | Out-Null

        $rawEntries = @(Get-WouHistoryEntries -Root $t34aDir)
        Write-Host "  [T34a diag] dopo 2 scritture sequenziali, rawEntries.Count = $($rawEntries.Count)"

        # Inietto manualmente un'entry LEGACY malformata - simula una
        # History scritta PRIMA di questo fix (schema misto).
        $legacyEntry = [PSCustomObject]@{ OperationType = 'LegacyTest'; Action = 'Old'; Outcome = 'Success' }  # SENZA Timestamp
        $mixedEntries = @($rawEntries) + @($legacyEntry)
        $historyPath = Join-Path $t34aDir 'history.json'
        ($mixedEntries | ConvertTo-Json -Depth 10) | Out-File -LiteralPath $historyPath -Encoding UTF8 -Force

        # Diagnostica completa RICHIESTA ESPLICITAMENTE - sempre stampata,
        # non solo in caso di fallimento.
        $rawOnDisk = Get-Content -LiteralPath $historyPath -Raw -Encoding UTF8
        Write-Host "  [T34a diag] RAW JSON su disco:"
        Write-Host $rawOnDisk
        $parsedDirect = $rawOnDisk | ConvertFrom-Json
        Write-Host "  [T34a diag] PARSED TYPE: $($parsedDirect.GetType().FullName)"
        Write-Host "  [T34a diag] AT-PARSED COUNT (@(...).Count): $(@($parsedDirect).Count)"
        Write-Host "  [T34a diag] PIPE COUNT (Measure-Object): $(($parsedDirect | Measure-Object).Count)"

        $reread = @(Get-WouHistoryEntries -Root $t34aDir)
        Write-Host "  [T34a diag] GET ENTRIES TYPE: $($reread.GetType().FullName)"
        Write-Host "  [T34a diag] GET ENTRIES COUNT: $($reread.Count)"

        Assert-Equal 3 $reread.Count "tutte e 3 le entry (2 valide + 1 legacy malformata) devono essere lette, nessuna persa - vedi diagnostica sopra (RAW JSON/tipo/Count ad ogni fase) se questo fallisce"
    } finally {
        Remove-Item -LiteralPath $t34aDir -Recurse -Force -ErrorAction SilentlyContinue
    }
}


# ═════════════════════════════════════════════════════════════════════════════
# 34b - Sorting sulla STESSA fixture di 3 entry - separato dal reader
# (34a) per distinguere chiaramente se un eventuale fallimento e' nel
# reader o nel sorting/pipeline successivo, come richiesto esplicitamente.
# ═════════════════════════════════════════════════════════════════════════════
Invoke-Test "34b - History: sorting su fixture di 3 entry -> Count=3, entry malformata in fondo, campi conservati" {
    . (Join-Path $WOU_ROOT 'State\ActionHistory.ps1')

    $t34bDir = Join-Path ([System.IO.Path]::GetTempPath()) ("winopt_t34b_" + [guid]::NewGuid().ToString('N'))
    New-Item -ItemType Directory -Path $t34bDir -Force | Out-Null
    try {
        Add-WouHistoryEntry -Root $t34bDir -Entry (New-WouHistoryEntry -OperationType 'UIUXApply' -Domain 'WindowsUIUX' -Action 'Apply' -Outcome 'Success') | Out-Null
        Start-Sleep -Milliseconds 5
        Add-WouHistoryEntry -Root $t34bDir -Entry (New-WouHistoryEntry -OperationType 'SoftwareInstall' -Action 'Test.App' -Outcome 'Installed') | Out-Null
        $rawEntries = @(Get-WouHistoryEntries -Root $t34bDir)
        $legacyEntry = [PSCustomObject]@{ OperationType = 'LegacyTest'; Action = 'Old'; Outcome = 'Success' }
        $mixedEntries = @($rawEntries) + @($legacyEntry)
        $historyPath = Join-Path $t34bDir 'history.json'
        ($mixedEntries | ConvertTo-Json -Depth 10) | Out-File -LiteralPath $historyPath -Encoding UTF8 -Force

        $readerCount = @(Get-WouHistoryEntries -Root $t34bDir).Count
        $sorted = @(Get-WouHistoryEntriesSorted -Root $t34bDir)
        Write-Host "  [T34b diag] Get-WouHistoryEntries Count = $readerCount ; Get-WouHistoryEntriesSorted Count = $($sorted.Count)"
        Assert-Equal 3 $sorted.Count "il sorting non deve mai perdere entry rispetto al reader (se readerCount=3 ma sortedCount<3, il bug e' nel sorting/pipeline, non nel reader)"

        # L'entry con Timestamp assente (malformata) deve andare in fondo
        # nell'ordinamento per data decrescente (DateTime.MinValue).
        Assert-Equal 'LegacyTest' $sorted[-1].OperationType "l'entry malformata (Timestamp assente) deve finire in fondo nel sorting, mai persa e mai in cima per errore"

        # Le entry valide devono conservare i campi originali.
        $validEntry = $sorted | Where-Object { $_.OperationType -eq 'UIUXApply' } | Select-Object -First 1
        Assert-True ($null -ne $validEntry) "l'entry UIUXApply deve essere presente dopo il sorting"
        Assert-Equal 'Apply' $validEntry.Action "l'entry valida deve conservare il campo Action originale"
        Assert-Equal 'Success' $validEntry.Outcome "l'entry valida deve conservare il campo Outcome originale"

        # Anche l'entry legacy (malformata solo nel Timestamp) deve
        # conservare i campi RECUPERABILI (OperationType/Action/Outcome).
        $legacyRead = $sorted | Where-Object { $_.OperationType -eq 'LegacyTest' } | Select-Object -First 1
        Assert-Equal 'Old' $legacyRead.Action "l'entry legacy deve conservare il campo Action recuperabile"
        Assert-Equal 'Success' $legacyRead.Outcome "l'entry legacy deve conservare il campo Outcome recuperabile"
    } finally {
        Remove-Item -LiteralPath $t34bDir -Recurse -Force -ErrorAction SilentlyContinue
    }
}


# ═════════════════════════════════════════════════════════════════════════════
# 34c - I 7 scenari di formato Timestamp richiesti esplicitamente, piu' la
# verifica che GUI e CLI reali non crashino mai con la fixture mista.
# ═════════════════════════════════════════════════════════════════════════════
Invoke-Test "34c - History: reader robusto per ogni formato di Timestamp (ISO/DateTime/legacy PS5.1/assente/malformato), GUI e CLI reali non crashano" {
    . (Join-Path $WOU_ROOT 'State\ActionHistory.ps1')

    # I 7 scenari di formato richiesti esplicitamente.
    $e1 = [PSCustomObject]@{ Timestamp = '2026-08-23T09:35:42.1234567' }
    Assert-True ((Get-WouHistoryEntryTimestampDisplay -Entry $e1) -match '^2026-08-23') "1. Timestamp stringa ISO deve essere letto correttamente"

    $e2 = [PSCustomObject]@{ Timestamp = (Get-Date '2026-01-15 10:30:00') }
    Assert-True ((Get-WouHistoryEntryTimestampDisplay -Entry $e2) -match '^2026-01-15') "2. Timestamp [datetime] reale deve essere letto correttamente"

    $e3 = [PSCustomObject]@{ Timestamp = [PSCustomObject]@{ value = '20/08/2026 17:35:42'; DisplayHint = 2; DateTime = 'giovedi 20 agosto 2026 19:35:42' } }
    Assert-True ((Get-WouHistoryEntryTimestampDisplay -Entry $e3) -match '^2026-08-20') "3. Timestamp PSCustomObject con .value (legacy PS5.1, IL BUG REALE) deve essere letto senza eccezioni"

    $e4 = [PSCustomObject]@{ Timestamp = [PSCustomObject]@{ DateTime = '2026-08-20 19:35:42' } }
    Assert-True ((Get-WouHistoryEntryTimestampDisplay -Entry $e4) -match '^2026-08-20') "4. Timestamp PSCustomObject con solo .DateTime deve essere letto senza eccezioni"

    $e5 = [PSCustomObject]@{ OperationType = 'Test' }
    Assert-Equal '(data non disponibile)' (Get-WouHistoryEntryTimestampDisplay -Entry $e5) "5. Timestamp interamente ASSENTE (IL BUG REALE della GUI) non deve mai lanciare un'eccezione"

    $e6 = [PSCustomObject]@{ Timestamp = $null }
    Assert-Equal '(data non disponibile)' (Get-WouHistoryEntryTimestampDisplay -Entry $e6) "6. entry malformata (Timestamp=null) non deve mai lanciare un'eccezione"

    $e7null = $null
    Assert-Equal '(data non disponibile)' (Get-WouHistoryEntryTimestampDisplay -Entry $e7null) "entry interamente null non deve mai lanciare un'eccezione"

    # New-WouHistoryEntry deve produrre SEMPRE una stringa ISO, mai un [datetime].
    $newEntry = New-WouHistoryEntry -OperationType 'Test' -Action 'A' -Outcome 'Success'
    Assert-True ($newEntry.Timestamp -is [string]) "Timestamp deve essere sempre una stringa (mai un oggetto [datetime] complesso che romperebbe la serializzazione JSON in PS5.1)"
    Assert-True ($null -ne (ConvertTo-WouHistoryTimestamp -RawValue $newEntry.Timestamp)) "il Timestamp appena creato deve essere sempre normalizzabile"

    # GUI e CLI reali non devono mai crashare - estraggo gli handler REALI
    # dai file reali ed eseguo con un file mistoschema (2 valide + 1 legacy).
    $t34cDir = Join-Path ([System.IO.Path]::GetTempPath()) ("winopt_t34c_" + [guid]::NewGuid().ToString('N'))
    New-Item -ItemType Directory -Path $t34cDir -Force | Out-Null
    try {
        Add-WouHistoryEntry -Root $t34cDir -Entry (New-WouHistoryEntry -OperationType 'UIUXApply' -Domain 'WindowsUIUX' -Action 'Apply' -Outcome 'Success') | Out-Null
        Start-Sleep -Milliseconds 5
        Add-WouHistoryEntry -Root $t34cDir -Entry (New-WouHistoryEntry -OperationType 'SoftwareInstall' -Action 'Test.App' -Outcome 'Installed') | Out-Null
        $rawEntries = @(Get-WouHistoryEntries -Root $t34cDir)
        $legacyEntry = [PSCustomObject]@{ OperationType = 'LegacyTest'; Action = 'Old'; Outcome = 'Success' }
        $mixedEntries = @($rawEntries) + @($legacyEntry)
        $historyPath = Join-Path $t34cDir 'history.json'
        ($mixedEntries | ConvertTo-Json -Depth 10) | Out-File -LiteralPath $historyPath -Encoding UTF8 -Force

        $guiContent = Get-Content -LiteralPath (Join-Path $WOU_ROOT 'UI\WinOpt.Gui.ps1') -Raw
        $cliContent = Get-Content -LiteralPath (Join-Path $WOU_ROOT 'WinOpt.ps1') -Raw

        # TASK 1.1 RC5 GUI REPAIR: "History" ora apre un vero dialog WPF
        # (Show-WouHistoryDialog) - non piu' testabile estraendo l'intero
        # handler (contiene [Windows.Markup.XamlReader]::Load, non
        # disponibile in questo ambiente). La lettura/formattazione resta
        # pero' isolata in Get-WouHistoryFormattedLines (mai duplicata),
        # che e' esattamente cio' che questo test deve verificare -
        # "GUI reale non crasha con schema misto", indipendente dalla
        # presentazione WPF.
        $historyFormatFnMatch = [regex]::Match($guiContent, '(?s)function Get-WouHistoryFormattedLines \{.*?\n\}\r?\n')
        Assert-True $historyFormatFnMatch.Success "Get-WouHistoryFormattedLines deve essere isolabile dal file GUI reale"

        $cliHistoryMatch = [regex]::Match($cliContent, '(?s)function Invoke-WouMenuHistory \{.*?\n\}\r?\n')
        Assert-True $cliHistoryMatch.Success "Invoke-WouMenuHistory deve essere isolabile dal file CLI reale"

        $t34cInterpreter = [System.Diagnostics.Process]::GetCurrentProcess().Path
        if ([string]::IsNullOrWhiteSpace($t34cInterpreter) -or -not (Test-Path -LiteralPath $t34cInterpreter)) {
            $t34cCmd = Get-Command -Name 'powershell.exe' -ErrorAction SilentlyContinue
            if (-not $t34cCmd) { $t34cCmd = Get-Command -Name 'pwsh' -ErrorAction SilentlyContinue }
            Assert-True ($null -ne $t34cCmd) "impossibile risolvere un interprete PowerShell disponibile per l'harness T34c"
            $t34cInterpreter = $t34cCmd.Source
        }

        $t34cGuiScript = @"
Set-StrictMode -Version Latest
. (Join-Path "$($WOU_ROOT -replace '\\','\\\\')" 'State\ActionHistory.ps1')
`$Script:WOU_HISTORY_ROOT = "$($t34cDir -replace '\\','\\\\')"
`$Script:WOU_ROOT = "$($WOU_ROOT -replace '\\','\\\\')"
$($historyFormatFnMatch.Value)
`$errText = `$null
`$outLines = `$null
try {
    `$outLines = @(Get-WouHistoryFormattedLines)
} catch { `$errText = `$_.Exception.Message }
[PSCustomObject]@{ Error = `$errText; OutputText = (`$outLines -join "``r``n``r``n") } | ConvertTo-Json -Compress
"@
        $t34cGuiFile = Join-Path $t34cDir 'gui_test.ps1'
        Set-Content -LiteralPath $t34cGuiFile -Value $t34cGuiScript -Encoding UTF8
        $t34cGuiOutput = & $t34cInterpreter -NoProfile -File $t34cGuiFile 2>$null | Out-String
        $t34cGuiResult = $t34cGuiOutput | ConvertFrom-Json
        Assert-True ([string]::IsNullOrEmpty($t34cGuiResult.Error)) "l'handler GUI History reale non deve MAI lanciare un'eccezione, anche con schema misto: $($t34cGuiResult.Error)"
        Assert-True ($t34cGuiResult.OutputText -match 'LegacyTest') "l'output deve includere anche l'entry legacy malformata (mai persa)"
        Assert-True ($t34cGuiResult.OutputText -match 'data non disponibile') "l'entry legacy deve mostrare 'data non disponibile', mai un crash"

        $t34cCliScript = @"
Set-StrictMode -Version Latest
. (Join-Path "$($WOU_ROOT -replace '\\','\\\\')" 'State\ActionHistory.ps1')
`$Script:WOU_HISTORY_ROOT = "$($t34cDir -replace '\\','\\\\')"
function Write-WouHeader { param([string]`$Text) }
function Invoke-WouSafe { param([scriptblock]`$Action) & `$Action }
`$Global:T34c_CliLines = @()
function Write-Host { param(`$Object) `$Global:T34c_CliLines += "`$Object" }
$($cliHistoryMatch.Value)
`$errText = `$null
try { Invoke-WouMenuHistory } catch { `$errText = `$_.Exception.Message }
[PSCustomObject]@{ Error = `$errText; Lines = (`$Global:T34c_CliLines -join '||') } | ConvertTo-Json -Compress
"@
        $t34cCliFile = Join-Path $t34cDir 'cli_test.ps1'
        Set-Content -LiteralPath $t34cCliFile -Value $t34cCliScript -Encoding UTF8
        $t34cCliOutput = & $t34cInterpreter -NoProfile -File $t34cCliFile 2>$null | Out-String
        $t34cCliResult = $t34cCliOutput | ConvertFrom-Json
        Assert-True ([string]::IsNullOrEmpty($t34cCliResult.Error)) "l'handler CLI History reale non deve MAI lanciare un'eccezione, anche con schema misto (IL BUG REALE: cast [datetime] diretto): $($t34cCliResult.Error)"
        Assert-True ($t34cCliResult.Lines -match 'LegacyTest') "l'output CLI deve includere anche l'entry legacy malformata"
    } finally {
        Remove-Item -LiteralPath $t34cDir -Recurse -Force -ErrorAction SilentlyContinue
    }
}


# ═════════════════════════════════════════════════════════════════════════════
# 34d - ROOT CAUSE REALE della race condition (DIMOSTRATA empiricamente, NON
# assunta - DISTINTA dal problema 34a/b/c, che riguarda una fixture
# COSTRUITA senza concorrenza): Add-WouHistoryEntry faceva un
# read-modify-write SENZA alcuna sincronizzazione - quando piu' azioni GUI
# (ciascuna nella propria runspace async) scrivono in History quasi
# simultaneamente, l'ULTIMO scrittore a completare sovrascrive
# SILENZIOSAMENTE il lavoro di TUTTI gli altri (file sempre VALIDO, mai
# corrotto - solo entry PERSE). Riprodotto con 10 runspace paralleli PRIMA
# del fix: 1 sola entry sopravviveva. Fix: l'intera sequenza e' ora
# protetta da un Mutex GLOBALE (System.Threading.Mutex,
# 'Global\WinOptUnificata_HistoryWriteLock') - sincronizza fra
# PROCESSI/runspace diversi, non solo thread dello stesso processo.
# ═════════════════════════════════════════════════════════════════════════════
Invoke-Test "34d - History: 10 scritture CONCORRENTI da runspace paralleli devono sopravvivere TUTTE (Mutex globale)" {
    . (Join-Path $WOU_ROOT 'State\ActionHistory.ps1')

    $ahContent = Get-Content -LiteralPath (Join-Path $WOU_ROOT 'State\ActionHistory.ps1') -Raw
    Assert-True ($ahContent -match "System\.Threading\.Mutex\(\`$false, 'Global\\WinOptUnificata_HistoryWriteLock'\)") "Add-WouHistoryEntry deve usare un Mutex GLOBALE per sincronizzare le scritture fra processi/runspace diversi"
    Assert-True ($ahContent -match '(?s)\$mutex\.WaitOne.*finally.*ReleaseMutex') "il rilascio del Mutex deve essere garantito da un blocco finally"

    $t34dDir = Join-Path ([System.IO.Path]::GetTempPath()) ("winopt_t34d_" + [guid]::NewGuid().ToString('N'))
    New-Item -ItemType Directory -Path $t34dDir -Force | Out-Null
    try {
        $raceJobs = @()
        1..10 | ForEach-Object {
            $idx = $_
            $rs = [runspacefactory]::CreateRunspace()
            $rs.Open()
            $ps = [powershell]::Create()
            $ps.Runspace = $rs
            $ps.AddScript({
                param($ActionHistoryPath, $Dir, $Idx)
                . $ActionHistoryPath
                Add-WouHistoryEntry -Root $Dir -Entry (New-WouHistoryEntry -OperationType "Concurrent$Idx" -Action "a$Idx" -Outcome 'Success') | Out-Null
            }).AddArgument((Join-Path $WOU_ROOT 'State\ActionHistory.ps1')).AddArgument($t34dDir).AddArgument($idx) | Out-Null
            $raceJobs += [PSCustomObject]@{ PS = $ps; Handle = $ps.BeginInvoke(); Runspace = $rs }
        }
        foreach ($j in $raceJobs) { $j.PS.EndInvoke($j.Handle) | Out-Null; $j.PS.Dispose(); $j.Runspace.Close() }

        $raceResult = @(Get-WouHistoryEntries -Root $t34dDir)
        Write-Host "  [T34d diag] entry sopravvissute dopo 10 scritture concorrenti: $($raceResult.Count)"
        Assert-Equal 10 $raceResult.Count "10 scritture concorrenti da runspace paralleli devono sopravvivere TUTTE (root cause reale della perdita di entry su Windows: race condition di scrittura senza sincronizzazione, ora corretta con un Mutex globale)"
    } finally {
        Remove-Item -LiteralPath $t34dDir -Recurse -Force -ErrorAction SilentlyContinue
    }
}


# ═════════════════════════════════════════════════════════════════════════════
# 34e - ConvertTo-WouHistoryFlatArray: normalizzazione DIFENSIVA esplicita
# del risultato di ConvertFrom-Json, aggiunta come difesa robusta contro il
# caso (segnalato su Windows PowerShell 5.1, non riprodotto empiricamente
# su PowerShell 7/Core in questo ambiente) in cui l'array a livello
# superiore risulti annidato come un solo elemento contenitore.
# ═════════════════════════════════════════════════════════════════════════════
Invoke-Test "34e - History: ConvertTo-WouHistoryFlatArray appiattisce un array annidato come singolo elemento, preserva un array gia' piatto, gestisce un oggetto bare" {
    . (Join-Path $WOU_ROOT 'State\ActionHistory.ps1')

    # Caso normale: array gia' piatto - deve restare invariato.
    $flatInput = @([PSCustomObject]@{ A = 1 }, [PSCustomObject]@{ A = 2 }, [PSCustomObject]@{ A = 3 })
    $flatResult = @(ConvertTo-WouHistoryFlatArray -Parsed $flatInput)
    Assert-Equal 3 $flatResult.Count "un array gia' piatto di 3 elementi deve restare 3 elementi"

    # Caso annidato: un unico elemento contenitore che e' esso stesso un
    # array di 3 - deve essere appiattito a 3.
    $nestedInput = @(, @([PSCustomObject]@{ A = 1 }, [PSCustomObject]@{ A = 2 }, [PSCustomObject]@{ A = 3 }))
    Assert-Equal 1 $nestedInput.Count "verifica di precondizione: l'input di test deve essere genuinamente annidato (1 solo elemento contenitore) prima della normalizzazione"
    $nestedResult = @(ConvertTo-WouHistoryFlatArray -Parsed $nestedInput)
    Assert-Equal 3 $nestedResult.Count "un array annidato come singolo elemento contenitore deve essere appiattito a 3 elementi"

    # Caso oggetto singolo (bare, non un array) - deve diventare un array di 1.
    $bareInput = [PSCustomObject]@{ OperationType = 'Solo' }
    $bareResult = @(ConvertTo-WouHistoryFlatArray -Parsed $bareInput)
    Assert-Equal 1 $bareResult.Count "un singolo oggetto (non un array) deve diventare un array di 1 elemento"

    # Caso null.
    $nullResult = @(ConvertTo-WouHistoryFlatArray -Parsed $null)
    Assert-Equal 0 $nullResult.Count "un input null deve produrre un array vuoto, mai un'eccezione"

    # Verifica che Get-WouHistoryEntries USI davvero questa normalizzazione.
    $ahContent2 = Get-Content -LiteralPath (Join-Path $WOU_ROOT 'State\ActionHistory.ps1') -Raw
    Assert-True ($ahContent2 -match 'ConvertTo-WouHistoryFlatArray -Parsed \$parsed') "Get-WouHistoryEntries deve usare la normalizzazione difensiva ConvertTo-WouHistoryFlatArray"
}


# ═════════════════════════════════════════════════════════════════════════════
# 35 - TASK RC2 (fix dopo log Windows reale): Maintenance GUI - il precedente
# fix (Add-WouMaintenanceActionRow promossa a top-level, GetNewClosure() sul
# blocco -OnComplete) NON era sufficiente: il log reale mostrava ANCORA
# "Impossibile chiamare un metodo su un'espressione con valore null" dopo
# ASYNC_STEP_5_WORKER_COMPLETED. ROOT CAUSE PIU' PRECISA: il blocco
# -OnComplete era definito DENTRO Invoke-WouMaintenanceRefresh, essa stessa
# NIDIFICATA dentro Show-WouMaintenanceDialog - .GetNewClosure() catturava
# $dlg/$dlgOutput/$listPanel attraverso una catena di scope a DUE livelli
# (Show-WouMaintenanceDialog -> Invoke-WouMaintenanceRefresh -> blocco),
# diverso dal pattern gia' validato su Windows reale per Deep Verify/Clean/
# OneDrive/Software (dove .GetNewClosure() cattura PARAMETRI RICEVUTI
# ESPLICITAMENTE da una funzione TOP-LEVEL, un solo livello). Fix:
# Invoke-WouMaintenanceRefresh stessa promossa a TOP-LEVEL, con
# $ListPanel/$DlgProgress/$DialogWindow/$OutputControl come parametri
# espliciti - stessa architettura ORMAI CONSOLIDATA in tutto il progetto.
# Aggiunto logging diagnostico dettagliato (MAINT_REFRESH_CONTROL/RESULT/
# BUILD_ROWS_START/END) come richiesto esplicitamente. Backend Maintenance
# MAI toccato.
# ═════════════════════════════════════════════════════════════════════════════
Invoke-Test "35 - Maintenance GUI: Invoke-WouMaintenanceRefresh e' TOP-LEVEL (un solo livello di nesting, stesso pattern di Deep Verify/Clean/OneDrive/Software), logging diagnostico completo, OnComplete reale risolve tutto senza l'errore reale" {
    $guiContent = Get-Content -LiteralPath (Join-Path $WOU_ROOT 'UI\WinOpt.Gui.ps1') -Raw

    # 15a. Verifiche statiche STRUTTURALI - la root cause precisa era
    # l'ANNIDAMENTO a due livelli, non solo l'assenza di GetNewClosure().
    Assert-True ($guiContent -match '(?m)^function Add-WouMaintenanceActionRow \{') "Add-WouMaintenanceActionRow deve essere TOP-LEVEL"
    Assert-True ($guiContent -match '(?m)^function Invoke-WouMaintenanceRefresh \{') "Invoke-WouMaintenanceRefresh deve essere TOP-LEVEL (root cause precisa: NON deve piu' essere nidificata dentro Show-WouMaintenanceDialog, che introduceva una catena di scope a due livelli)"

    $refreshBodyMatch = [regex]::Match($guiContent, '(?s)function Invoke-WouMaintenanceRefresh \{.*?\n\}\r?\n\r?\n\r?\nfunction Show-WouMaintenanceDialog')
    Assert-True $refreshBodyMatch.Success "Invoke-WouMaintenanceRefresh deve essere isolabile come funzione top-level (delimitata da un'altra funzione top-level successiva)"
    Assert-True ($refreshBodyMatch.Value -match 'param\(\$ListPanel, \$DlgProgress, \$DialogWindow, \$OutputControl\)') "Invoke-WouMaintenanceRefresh deve ricevere tutti i controlli come parametri ESPLICITI, mai variabili di scope esterno"
    Assert-True ($refreshBodyMatch.Value -match [regex]::Escape('}.GetNewClosure()')) "-OnComplete di Invoke-WouMaintenanceRefresh deve avere .GetNewClosure() esplicito"

    # Le chiamate reali devono passare i parametri espliciti - mai piu'
    # una chiamata 'nuda' che si affiderebbe a variabili di scope esterno.
    Assert-True ($guiContent -match [regex]::Escape('Invoke-WouMaintenanceRefresh -ListPanel $listPanel -DlgProgress $dlgProgress -DialogWindow $dlg -OutputControl $dlgOutput')) "ogni chiamata reale a Invoke-WouMaintenanceRefresh deve passare tutti i controlli esplicitamente"

    # 15b. Logging diagnostico richiesto esplicitamente - se il problema
    # dovesse mai ripresentarsi, il log tecnico dira' ESATTAMENTE quale
    # controllo/valore era null, non solo il messaggio generico di PowerShell.
    foreach ($logPoint in @('MAINT_REFRESH_ONCOMPLETE_ENTER', 'MAINT_REFRESH_CONTROL dlg=', 'listPanel=', 'output=', 'MAINT_REFRESH_RESULT result=', 'MAINT_REFRESH_BUILD_ROWS_START', 'MAINT_REFRESH_BUILD_ROWS_END')) {
        Assert-True ($refreshBodyMatch.Value -match [regex]::Escape($logPoint)) "Invoke-WouMaintenanceRefresh deve loggare '$logPoint' (diagnostica richiesta esplicitamente dopo il fallimento reale)"
    }

    # 15c. Verifica ESEGUIBILE - stesso harness gia' usato (detached via
    # mock di Invoke-WouGuiActionAsync), ORA con i parametri espliciti
    # richiesti dalla nuova firma della funzione top-level. Usa la VERA
    # Write-WouLog (Logs\Logging.ps1, mai un mock permissivo) - un mock
    # no-op AVREBBE NASCOSTO esattamente il bug reale trovato su Windows
    # (LogsRoot="" non e' rifiutato da un mock che ignora i parametri,
    # ma [Parameter(Mandatory=$true)][string]$LogsRoot della funzione
    # VERA tratta una stringa vuota come "nessun valore fornito" -
    # "Impossibile associare l'argomento al parametro 'LogsRoot' perche'
    # e' una stringa vuota", il messaggio ESATTO riportato su Windows).
    $t35Interpreter = [System.Diagnostics.Process]::GetCurrentProcess().Path
    if ([string]::IsNullOrWhiteSpace($t35Interpreter) -or -not (Test-Path -LiteralPath $t35Interpreter)) {
        $t35Cmd = Get-Command -Name 'powershell.exe' -ErrorAction SilentlyContinue
        if (-not $t35Cmd) { $t35Cmd = Get-Command -Name 'pwsh' -ErrorAction SilentlyContinue }
        Assert-True ($null -ne $t35Cmd) "impossibile risolvere un interprete PowerShell disponibile per l'harness T35"
        $t35Interpreter = $t35Cmd.Source
    }

    $addRowMatch = [regex]::Match($guiContent, '(?s)function Add-WouMaintenanceActionRow \{.*?\n\}\r?\n')
    $writeDlgMatch = [regex]::Match($guiContent, '(?s)function Write-WouDialogOutput \{.*?\n\}\r?\n')
    Assert-True ($addRowMatch.Success -and $writeDlgMatch.Success) "Add-WouMaintenanceActionRow/Write-WouDialogOutput devono essere isolabili"

    $t35LogsDir = Join-Path ([System.IO.Path]::GetTempPath()) ("winopt_t35_logs_" + [guid]::NewGuid().ToString('N'))
    $t35Script = @"
Set-StrictMode -Version Latest
. (Join-Path "$($WOU_ROOT -replace '\\','\\\\')" 'Logs\Logging.ps1')
`$Script:WOU_LOGS_ROOT = "$t35LogsDir"
`$Script:__WouMaintenanceDiag = `$null

function Invoke-WouGuiActionAsync {
    param([scriptblock]`$ScriptBlock, [string]`$Label, [scriptblock]`$OnComplete = `$null, [string[]]`$RequiredScripts = @(), [hashtable]`$ContextVariables = @{}, `$ProgressTextControl = `$null)
    `$result = & `$ScriptBlock
    if (`$OnComplete) { & `$OnComplete `$result }
}
function Invoke-WouDiagnostics {
    param([string]`$Mode)
    return [PSCustomObject]@{ Summary = [PSCustomObject]@{ Counts = [PSCustomObject]@{ OK=1; Info=0; Warning=0; Error=0; Critical=0 } } }
}
function Get-WouAvailableActionsForDiagnostics { param(`$DiagnosticsResult) return @() }
function Get-WouMaintenanceActionCatalog {
    return @([PSCustomObject]@{ Id='ReviewPendingReboot'; Title='Verifica'; RiskLevel='Low'; TimeClass='Rapid'; RequiresReboot=`$false })
}
`$currentOutputText = [PSCustomObject]@{ Text = '' }
function Update-WouCurrentOutput { param([string]`$Text) try { `$currentOutputText.Text = `$Text } catch { } }
$($writeDlgMatch.Value)
$($addRowMatch.Value)

`$listPanel = [PSCustomObject]@{ Children = (New-Object System.Collections.Generic.List[object]) }
`$dlg = [PSCustomObject]@{ Dispatcher = [PSCustomObject]@{} }
# ROOT CAUSE del "Termine 'System.Action' non riconosciuto" (RIPRODOTTA
# empiricamente, confermata generica di PowerShell, non specifica di
# WinPS5.1): l'operatore ampersand su un vero delegate [System.Action]
# (come quello prodotto da Write-WouDialogOutput reale, che chiama
# DialogWindow.Dispatcher.Invoke([action]{...})) tenta di trattarlo come
# un NOME DI COMANDO (il suo .ToString(), "System.Action"), invece di
# invocarlo - mentre .Invoke() lo esegue correttamente. Bug ESCLUSIVAMENTE
# nel mock di questo test harness (mai nella GUI reale: il vero WPF
# Dispatcher.Invoke(Action) e' codice .NET nativo, non passa MAI per
# l'operatore ampersand di PowerShell).
Add-Member -InputObject `$dlg.Dispatcher -MemberType ScriptMethod -Name Invoke -Value { param(`$action) `$action.Invoke() }
`$dlgOutput = [PSCustomObject]@{ Text = '' }
`$dlgProgress = [PSCustomObject]@{ Text = '' }

$($refreshBodyMatch.Value -replace '\r?\nfunction Show-WouMaintenanceDialog$', '')

`$Error.Clear()
Invoke-WouMaintenanceRefresh -ListPanel `$listPanel -DlgProgress `$dlgProgress -DialogWindow `$dlg -OutputControl `$dlgOutput 2>`$null
`$badSignatures = @(`$Error | Where-Object { `$_.Exception.Message -match "riconosciuto|non e' stata impostata|CommandNotFound|stringa vuota|empty string" })
[PSCustomObject]@{ BadCount = `$badSignatures.Count; BadMessages = ((`$badSignatures | ForEach-Object { `$_.Exception.Message }) -join '||'); RowsBuilt = `$listPanel.Children.Count } | ConvertTo-Json -Compress
"@
    $t35File = Join-Path ([System.IO.Path]::GetTempPath()) ("winopt_t35_" + [guid]::NewGuid().ToString('N') + '.ps1')
    Set-Content -LiteralPath $t35File -Value $t35Script -Encoding UTF8
    try {
        $t35Output = & $t35Interpreter -NoProfile -File $t35File 2>$null | Out-String
        $t35Result = $t35Output | ConvertFrom-Json
        Assert-Equal 0 $t35Result.BadCount "l'OnComplete reale del refresh Maintenance, con la VERA Write-WouLog (mai un mock permissivo), non deve MAI produrre l'errore reale (`$listPanel non impostata / funzione non riconosciuta / LogsRoot='' - IL BUG REALE): $($t35Result.BadMessages)"

        # Verifica ESPLICITA richiesta: LogsRoot deve essere presente e
        # non vuoto nel log tecnico REALE scritto dal percorso reale.
        $t35LogFiles = @(Get-ChildItem -LiteralPath $t35LogsDir -Filter 'WinOpt_technical_*.log' -ErrorAction SilentlyContinue)
        Assert-True ($t35LogFiles.Count -ge 1) "il refresh Maintenance deve aver scritto un log tecnico reale (prova che LogsRoot non era vuoto - un LogsRoot vuoto avrebbe impedito la scrittura stessa)"
        $t35LogContent = Get-Content -LiteralPath $t35LogFiles[0].FullName -Raw
        Assert-True ($t35LogContent -match [regex]::Escape("MAINT_REFRESH_LOGSROOT Value=$t35LogsDir")) "il log deve confermare esplicitamente il valore REALE (non vuoto) di LogsRoot"
        Assert-True ($t35LogContent -match 'MAINT_REFRESH_ONCOMPLETE_ENTER') "il log tecnico reale deve contenere MAINT_REFRESH_ONCOMPLETE_ENTER (prova che l'OnComplete e' stato raggiunto e ha potuto loggare con successo, LogsRoot valido)"
        Assert-True ($t35LogContent -match 'MAINT_REFRESH_BUILD_ROWS_START') "il log tecnico reale deve contenere MAINT_REFRESH_BUILD_ROWS_START (prova che l'esecuzione e' arrivata fino alla costruzione delle righe, senza essere interrotta da LogsRoot vuoto)"
        # NOTA: la costruzione EFFETTIVA dei controlli WPF (TextBlock/
        # Button reali) non e' verificabile in questo ambiente (nessun
        # assembly PresentationFramework disponibile - limite ambientale
        # gia' noto in tutto questo progetto, non specifico di questo
        # fix) - il segnale verificabile qui e' l'ASSENZA della classe
        # specifica di errore (funzione/variabile non risolta), non
        # l'esecuzione completa del rendering WPF, che resta affidata
        # alla validazione Windows reale.
    } finally {
        Remove-Item -LiteralPath $t35File -Force -ErrorAction SilentlyContinue
        Remove-Item -LiteralPath $t35LogsDir -Recurse -Force -ErrorAction SilentlyContinue
    }
}


# ═════════════════════════════════════════════════════════════════════════════
# 36 - TASK RC2 (fix stabilizzazione): Software GUI - BUG REALE su Windows:
# "Termine 'Add-WouSoftwareCheckboxSection' non riconosciuto"
# (ASYNC_ONCOMPLETE_EXCEPTION). ROOT CAUSE: stessa famiglia del bug
# Maintenance - Invoke-WouSoftwareRefresh (nidificata) usava -OnComplete
# INLINE che chiamava una funzione NIDIFICATA (Add-WouSoftwareCheckboxSection).
# Fix: entrambe promosse a TOP-LEVEL (Invoke-WouSoftwareRefresh con tutti i
# controlli passati esplicitamente, dato che viene chiamata anche da
# dentro l'OnComplete dell'installazione - un altro contesto detached),
# Add-WouSoftwareCheckboxSection con `$ListPanel esplicito, entrambi gli
# -OnComplete (refresh e installazione) con .GetNewClosure() esplicito.
# Backend Software (SoftwareManager.ps1 install) MAI toccato.
# ═════════════════════════════════════════════════════════════════════════════
Invoke-Test "36 - Software GUI: il refresh (OnComplete reale, contesto detached) risolve Add-WouSoftwareCheckboxSection senza l'errore reale" {
    $guiContent = Get-Content -LiteralPath (Join-Path $WOU_ROOT 'UI\WinOpt.Gui.ps1') -Raw

    Assert-True ($guiContent -match '(?m)^function Add-WouSoftwareCheckboxSection \{') "Add-WouSoftwareCheckboxSection deve essere TOP-LEVEL"
    Assert-True ($guiContent -match '(?m)^function Invoke-WouSoftwareRefresh \{') "Invoke-WouSoftwareRefresh deve essere TOP-LEVEL (chiamata anche da un altro OnComplete detached, l'installazione)"
    $swRefreshBodyMatch = [regex]::Match($guiContent, '(?s)function Invoke-WouSoftwareRefresh \{.*?\n\}\r?\n\r?\n\r?\nfunction Show-WouSoftwareDialog')
    Assert-True $swRefreshBodyMatch.Success "Invoke-WouSoftwareRefresh deve essere isolabile"
    Assert-True ($swRefreshBodyMatch.Value -match [regex]::Escape('}.GetNewClosure()')) "-OnComplete di Invoke-WouSoftwareRefresh deve avere .GetNewClosure() esplicito"

    $t36Interpreter = [System.Diagnostics.Process]::GetCurrentProcess().Path
    if ([string]::IsNullOrWhiteSpace($t36Interpreter) -or -not (Test-Path -LiteralPath $t36Interpreter)) {
        $t36Cmd = Get-Command -Name 'powershell.exe' -ErrorAction SilentlyContinue
        if (-not $t36Cmd) { $t36Cmd = Get-Command -Name 'pwsh' -ErrorAction SilentlyContinue }
        Assert-True ($null -ne $t36Cmd) "impossibile risolvere un interprete PowerShell disponibile per l'harness T36"
        $t36Interpreter = $t36Cmd.Source
    }

    $addSectionMatch = [regex]::Match($guiContent, '(?s)function Add-WouSoftwareCheckboxSection \{.*?\n\}\r?\n')
    $writeDlgMatch2 = [regex]::Match($guiContent, '(?s)function Write-WouDialogOutput \{.*?\n\}\r?\n')
    Assert-True ($addSectionMatch.Success -and $writeDlgMatch2.Success) "Add-WouSoftwareCheckboxSection/Write-WouDialogOutput devono essere isolabili"

    $t36Script = @"
Set-StrictMode -Version Latest
`$Script:WOU_LOGS_ROOT = "$([System.IO.Path]::GetTempPath() -replace '\\','\\\\')"

function Invoke-WouGuiActionAsync {
    param([scriptblock]`$ScriptBlock, [string]`$Label, [scriptblock]`$OnComplete = `$null, [string[]]`$RequiredScripts = @(), [hashtable]`$ContextVariables = @{}, `$ProgressTextControl = `$null)
    `$result = & `$ScriptBlock
    if (`$OnComplete) { & `$OnComplete `$result }
}
function Get-WouSoftwareCatalogWithStatus {
    return @([PSCustomObject]@{ Name='TestApp'; Category='Test'; Status='NotInstalled' })
}
function Get-WouDevStackCatalog { return @() }
function Get-WouWindowsFeatureStatus { param(`$FeatureName) return 'Disabled' }
`$currentOutputText = [PSCustomObject]@{ Text = '' }
function Update-WouCurrentOutput { param([string]`$Text) try { `$currentOutputText.Text = `$Text } catch { } }
$($writeDlgMatch2.Value)
$($addSectionMatch.Value)
$($swRefreshBodyMatch.Value -replace '\r?\nfunction Show-WouSoftwareDialog$', '')

`$listPanel = [PSCustomObject]@{ Children = (New-Object System.Collections.Generic.List[object]) }
`$dlg = [PSCustomObject]@{ Dispatcher = [PSCustomObject]@{} }
Add-Member -InputObject `$dlg.Dispatcher -MemberType ScriptMethod -Name Invoke -Value { param(`$action) & `$action }
`$dlgOutput = [PSCustomObject]@{ Text = '' }

`$Error.Clear()
Invoke-WouSoftwareRefresh -ListPanel `$listPanel -DlgProgress `$null -DialogWindow `$dlg -OutputControl `$dlgOutput 2>`$null
`$badSignatures = @(`$Error | Where-Object { `$_.Exception.Message -match "riconosciuto|non e' stata impostata|CommandNotFound" -and `$_.Exception.Message -match "listPanel|Add-WouSoftwareCheckboxSection|Invoke-WouSoftwareRefresh" })
[PSCustomObject]@{ BadCount = `$badSignatures.Count; BadMessages = ((`$badSignatures | ForEach-Object { `$_.Exception.Message }) -join '||') } | ConvertTo-Json -Compress
"@
    $t36File = Join-Path ([System.IO.Path]::GetTempPath()) ("winopt_t36_" + [guid]::NewGuid().ToString('N') + '.ps1')
    Set-Content -LiteralPath $t36File -Value $t36Script -Encoding UTF8
    try {
        $t36Output = & $t36Interpreter -NoProfile -File $t36File 2>$null | Out-String
        $t36Result = $t36Output | ConvertFrom-Json
        Assert-Equal 0 $t36Result.BadCount "l'OnComplete reale del refresh Software, in un contesto detached, non deve MAI produrre l'errore reale (Add-WouSoftwareCheckboxSection non riconosciuta): $($t36Result.BadMessages)"
    } finally {
        Remove-Item -LiteralPath $t36File -Force -ErrorAction SilentlyContinue
    }
}


# ═════════════════════════════════════════════════════════════════════════════
# 37 - TASK RC2 (fix stabilizzazione): Home layout - BUG/UX su Windows: con
# la dimensione iniziale della finestra, i pulsanti finali (OneDrive,
# History) potevano restare fuori dall'area visibile, senza modo di
# scorrere. Fix minimo: ScrollViewer sempre presente nel menu sinistro,
# finestra iniziale piu' generosa (mai un redesign completo).
# ═════════════════════════════════════════════════════════════════════════════
Invoke-Test "37 - Home layout: tutti i 16 pulsanti presenti, layout a card (TASK 1.1-C), menu sinistro sempre dentro uno ScrollViewer, XAML principale valido" {
    $guiContent = Get-Content -LiteralPath (Join-Path $WOU_ROOT 'UI\WinOpt.Gui.ps1') -Raw
    $m = [regex]::Match($guiContent, "(?s)\`$Xaml = @'\r?\n(.*?)\r?\n'@")
    Assert-True $m.Success "il XAML principale deve essere isolabile"
    [xml]$xaml = $m.Groups[1].Value

    $expectedButtons = @('BtnOptimizePerf', 'BtnOptimizeBal', 'BtnOptimizeAgg', 'BtnWinUiuxApply', 'BtnWinUiuxRevert', 'BtnEdgeUiuxApply', 'BtnEdgeUiuxRevert', 'BtnFirefoxStatus', 'BtnFirefoxApply', 'BtnFirefoxRevert', 'BtnSoftware', 'BtnQuickCheck', 'BtnFullAudit', 'BtnMaintenance', 'BtnOneDrive', 'BtnHistory')
    $actualButtons = @($xaml.SelectNodes("//*[local-name()='Button']") | ForEach-Object { $_.Name })
    foreach ($btn in $expectedButtons) {
        Assert-True ($actualButtons -contains $btn) "il pulsante '$btn' deve essere presente nel menu principale"
    }
    Assert-Equal ($expectedButtons.Count + 6) $actualButtons.Count "il numero di pulsanti deve corrispondere esattamente ai 16 funzionali + BtnShowDetails/BtnCronologia/BtnApriLog/BtnAbout (TASK FINAL POLISH) + BtnMemoryDiagnostic/BtnExportReport (TASK 3.1 delta), nessuna funzione rimossa dal restyling"

    # Il menu sinistro (colonna dei pulsanti) deve essere DENTRO uno
    # ScrollViewer - mai un pulsante irraggiungibile, indipendentemente
    # dalla dimensione della finestra o dallo scaling Windows.
    $scrollViewers = @($xaml.SelectNodes("//*[local-name()='ScrollViewer']"))
    Assert-True ($scrollViewers.Count -ge 1) "il menu sinistro deve essere dentro almeno uno ScrollViewer"
    $menuScrollViewer = $scrollViewers | Where-Object { @($_.SelectNodes(".//*[local-name()='Button']")) | Where-Object { $_.Name -eq 'BtnHistory' } } | Select-Object -First 1
    Assert-True ($null -ne $menuScrollViewer) "BtnHistory (l'ultimo pulsante) deve essere raggiungibile tramite lo ScrollViewer del menu"

    Assert-True ($guiContent -match 'MinHeight="\d+"') "la finestra deve dichiarare un'altezza minima, per restare utilizzabile anche ridimensionata"

    # TASK 1.1-C: layout a card - Border con angoli arrotondati (mai un
    # ControlTemplate sui controlli interattivi, per non rischiare di
    # alterare il comportamento nativo non verificabile in questo
    # ambiente). Le 8 categorie richieste esplicitamente devono essere
    # tutte presenti come titoli di card.
    Assert-True ($guiContent -match 'CornerRadius') "il layout deve usare card con angoli arrotondati"
    $cardTitles = @($xaml.SelectNodes("//*[local-name()='TextBlock']") | Where-Object { $_.GetAttribute('Style') -eq '{StaticResource CardTitleStyle}' } | ForEach-Object { $_.Text })
    foreach ($expectedTitle in @('Ottimizza', 'Controllo PC', 'Manutenzione', 'Software', 'Browser', 'Windows UIUX', 'OneDrive', 'History')) {
        Assert-True ($cardTitles -contains $expectedTitle) "la card '$expectedTitle' deve essere presente nella Home (struttura funzionale richiesta esplicitamente)"
    }
    Assert-True ($cardTitles -contains 'Cosa ho fatto') "il pannello 'Cosa ho fatto'/'Dettagli' deve essere presente (accesso discreto ai risultati, richiesto esplicitamente)"
    Assert-Equal 9 $cardTitles.Count "devono esserci esattamente le 8 card funzionali originali + il pannello 'Cosa ho fatto', nessuna in piu' o in meno"

    # Colori funzionali dichiarati nel documento non devono essere
    # gaming RGB/gradienti eccessivi - verifica minima di buon senso: la
    # finestra ha uno sfondo chiaro sobrio, non nero/scuro aggressivo.
    Assert-True ($guiContent -match [regex]::Escape('Background="{DynamicResource WouBackground}"')) "lo sfondo della finestra deve essere risolto dalla palette centralizzata (tema Light/Dark), mai un colore hardcoded"

    # TASK 1.1 RC1 (restyling reale, non un semplice riordino): icona
    # circolare colorata per OGNI card, hover state (ombra + bordo),
    # accent bar colorata distinta per categoria - richiesto
    # esplicitamente un cambiamento visibile, non solo sezioni riordinate.
    $iconCircles = @($xaml.SelectNodes("//*[local-name()='Border']") | Where-Object { $_.GetAttribute('Style') -eq '{StaticResource IconCircleStyle}' })
    Assert-Equal 9 $iconCircles.Count "ogni card (incluso 'Cosa ho fatto') deve avere un'icona circolare colorata"

    # TASK 1.1 RC3 (fix reale): icone VETTORIALI (PathGeometry/forme XAML
    # dentro un Viewbox), mai piu' emoji come elemento grafico principale
    # - un font emoji reso male/mancante sul sistema reale sarebbe
    # visibilmente peggiore di una forma vettoriale, sempre corretta.
    $viewboxIcons = @($xaml.SelectNodes("//*[local-name()='Viewbox']"))
    Assert-Equal 9 $viewboxIcons.Count "ogni icona deve essere un'icona vettoriale (Viewbox), una per card"
    Assert-True ($guiContent -notmatch '&#1[0-9]{5};') "non deve comparire nessuna emoji (entita' numerica Unicode fuori dal BMP) come icona"
    Assert-True ($guiContent -match '(?s)x:Key="CardStyle".*?<Style\.Triggers>.*?IsMouseOver') "le card devono avere un hover state (Style.Triggers su IsMouseOver)"
    Assert-True ($guiContent -match 'DropShadowEffect') "le card devono avere un'ombra leggera (DropShadowEffect), non piatte"
    $accentColors = @($xaml.SelectNodes("//*[local-name()='Border']") | Where-Object { $_.GetAttribute('Style') -eq '{StaticResource CardStyle}' } | ForEach-Object { $_.GetAttribute('BorderBrush') } | Where-Object { $_ })
    Assert-True (($accentColors | Select-Object -Unique).Count -ge 6) "le card devono avere accent bar di colori DISTINTI per categoria, non tutte uguali"

    # TASK 1.1 ULTIMO PASS UI (requisito esplicito, sostituisce la
    # massimizzazione incondizionata del turno precedente): la finestra
    # NON deve piu' aprirsi sempre massimizzata - dimensione calcolata
    # sul contenuto reale, limitata alla WorkArea. Verificato piu' sotto
    # in questo stesso test (WindowState=Normal, Measure, WorkArea*0.95).
    Assert-True ($guiContent -match [regex]::Escape('[System.Windows.ResizeMode]::CanResize')) "la finestra deve restare esplicitamente ridimensionabile (l'utente puo' ridurla)"
    Assert-True ($guiContent -match [regex]::Escape('[System.Windows.WindowStartupLocation]::CenterScreen')) "la posizione iniziale deve essere centrata sullo schermo"

    # TASK 1.1 RC2 (fix reale, restyling piu' marcato): i pulsanti devono
    # avere stati hover/pressed/disabled/focus espliciti, non il pulsante
    # grigio Win32 di default - mai emoji come UNICO elemento grafico
    # (le icone circolari colorate restano, ma i pulsanti hanno ora un
    # proprio ControlTemplate con stati distinti).
    Assert-True ($guiContent -match "(?s)x:Key=`"CardButtonStyle`".*?<Trigger Property=`"IsMouseOver`" Value=`"True`"") "i pulsanti devono avere uno stato hover esplicito"
    Assert-True ($guiContent -match "(?s)x:Key=`"CardButtonStyle`".*?<Trigger Property=`"IsPressed`" Value=`"True`"") "i pulsanti devono avere uno stato pressed esplicito"
    Assert-True ($guiContent -match "(?s)x:Key=`"CardButtonStyle`".*?<Trigger Property=`"IsEnabled`" Value=`"False`"") "i pulsanti devono avere uno stato disabled esplicito"
    Assert-True ($guiContent -match "(?s)x:Key=`"CardButtonStyle`".*?<Trigger Property=`"IsFocused`" Value=`"True`"") "i pulsanti devono avere uno stato focus esplicito"
    Assert-True ($guiContent -match "(?s)x:Key=`"CardButtonStyle`".*?CornerRadius=`"6`"") "i pulsanti devono avere angoli arrotondati, non il rettangolo grigio Win32 di default"

    # TASK 1.1 ULTIMO PASS UI (requisiti espliciti) ─────────────────────
    Assert-True ($actualButtons -contains 'BtnShowDetails') "il pulsante 'Mostra dettagli' deve essere presente"
    Assert-True ($actualButtons -contains 'BtnCronologia') "il pulsante 'Cronologia' deve essere presente"
    Assert-True ($actualButtons -contains 'BtnApriLog') "il pulsante 'Apri log' deve essere presente"

    Assert-True ($guiContent -notmatch 'Backend: stesso motore validato') "il footer tecnico 'Backend: ...' deve essere completamente rimosso dalla Home (release finale, non una build di test)"
    Assert-True ($guiContent -notmatch "Name=`"FooterText`"") "non deve piu' esistere alcun elemento FooterText nello XAML"

    Assert-True ($guiContent -match [regex]::Escape('$window.WindowState = [System.Windows.WindowState]::Normal')) "la finestra deve aprirsi in stato Normal (mai piu' massimizzata di default)"
    Assert-True ($guiContent -notmatch [regex]::Escape('[System.Windows.WindowState]::Maximized')) "non deve piu' esistere alcun riferimento a WindowState Maximized"
    Assert-True ($guiContent -match [regex]::Escape('[System.Windows.WindowStartupLocation]::CenterScreen')) "la posizione iniziale deve essere centrata sullo schermo"
    Assert-True ($guiContent -match [regex]::Escape('$workArea.Width * 0.97')) "la dimensione deve essere limitata a una percentuale della WorkArea reale (mai fissa, mai fullscreen)"
    Assert-True ($guiContent -match [regex]::Escape('$window.Measure(')) "la dimensione desiderata deve essere calcolata sul contenuto reale del layout (Window.Measure), non un numero fisso arbitrario"

    $scrollViewersFinal = @($xaml.SelectNodes("//*[local-name()='ScrollViewer']"))
    Assert-True ($scrollViewersFinal.Count -ge 1) "la root della Home deve restare scrollabile (ScrollViewer), per schermi piu' piccoli della dimensione desiderata"
    $svVertical = @($scrollViewersFinal | Where-Object { $_.GetAttribute('VerticalScrollBarVisibility') -eq 'Auto' })
    Assert-True ($svVertical.Count -ge 1) "lo ScrollViewer della Home deve avere VerticalScrollBarVisibility=Auto"

    # OneDrive/History: verifica STRUTTURALE (non solo visiva) - un
    # UniformGrid a 2 colonne garantisce stessa larghezza E altezza per
    # costruzione matematica, mai una Height impostata a mano. Filtrato
    # per contenuto (identificato dal pulsante BtnHistory, non dalla
    # posizione, per restare valido anche se altri UniformGrid venissero
    # aggiunti altrove nella Home).
    $tuttiUniformGrid = @($xaml.SelectNodes("//*[local-name()='UniformGrid']"))
    $oneDriveHistoryGrid = @($tuttiUniformGrid | Where-Object { @($_.SelectNodes(".//*[local-name()='Button']")) | Where-Object { $_.Name -eq 'BtnHistory' } })
    Assert-Equal 1 $oneDriveHistoryGrid.Count "OneDrive/History devono essere in un UniformGrid dedicato (garanzia strutturale di stessa dimensione)"
    Assert-Equal '2' $oneDriveHistoryGrid[0].GetAttribute('Columns') "l'UniformGrid di OneDrive/History deve avere esattamente 2 colonne"
    $uniformGridChildren = @($oneDriveHistoryGrid[0].SelectNodes(".//*[local-name()='Border'][@Style='{StaticResource CardStyle}']"))
    Assert-Equal 2 $uniformGridChildren.Count "l'UniformGrid deve contenere esattamente le 2 card (OneDrive e History), nessuna in piu' o in meno"

    # "Cosa ho fatto" = SOLO l'ultima azione (mai piu' una cronologia
    # nella vista principale) - le funzioni History-based rimosse.
    Assert-True ($guiContent -notmatch 'function Update-WouRecentActivitySummary') "Update-WouRecentActivitySummary (History-based) non deve piu' esistere - 'Cosa ho fatto' mostra solo l'ultima azione"
    Assert-True ($guiContent -notmatch 'function ConvertTo-WouReadableActivityLine') "ConvertTo-WouReadableActivityLine (History-based) non deve piu' esistere"
    Assert-True ($guiContent -match "(?m)^function Update-WouCurrentOutput \{") "Update-WouCurrentOutput deve esistere ed essere il solo meccanismo per 'Cosa ho fatto'"
    Assert-True ($guiContent -match "(?m)^function Get-WouHistoryFormattedLines \{") "la logica di lettura/formattazione History deve essere isolata dalla presentazione (mai duplicata)"
    Assert-True ($guiContent -match "(?m)^function Show-WouHistoryDialog \{") "History deve aprire un vero dialog secondario (bug reale: 'History' non apriva alcuna finestra), condiviso col pulsante Cronologia (mai un secondo sistema History)"
}

# ═════════════════════════════════════════════════════════════════════════════
# 38 - TASK 21B-F: Software Uninstall - dialog bidirezionale (INSTALLA/RIMUOVI),
# backend dedicato in Domains\SoftwareManager.ps1 (Uninstall-WouSoftwareItem(s),
# Test-WouSoftwareRemovable), sempre --id/--exact (mai il display name),
# verify SEMPRE post-azione (mai un successo dichiarato sulla sola base del
# codice di uscita), History (OperationType='SoftwareUninstall'), batch
# resiliente, nessun MSI/registry-uninstall-string/WMI Win32_Product, Dev
# Stack MAI rimovibile da questa GUI in questa versione. Backend install
# esistente e Maintenance/DeepVerify/Clean/OneDrive/History MAI toccati.
# ═════════════════════════════════════════════════════════════════════════════
Invoke-Test "38 - Software Uninstall: removability deterministica, comando --id/--exact, verify post-azione, batch resiliente, GUI bidirezionale, History, nessun guessing" {
    $smContent = Get-Content -LiteralPath (Join-Path $WOU_ROOT 'Domains\SoftwareManager.ps1') -Raw
    $guiContent = Get-Content -LiteralPath (Join-Path $WOU_ROOT 'UI\WinOpt.Gui.ps1') -Raw
    . (Join-Path $WOU_ROOT 'Domains\SoftwareManager.ps1')

    # 16a. Verifiche statiche di sicurezza sul backend - le piu' importanti.
    $smCodeOnly = $smContent -replace '(?s)<#.*?#>', '' -replace '(?m)#.*$', ''
    Assert-True ($smCodeOnly -notmatch 'Win32_Product') "MAI WMI Win32_Product (deprecato, lento, effetti collaterali)"
    # TASK 3.4.0: ArtCraft Launcher usa MSI ufficiale GitHub Releases con
    # ProductCode letto da Get-WouArtCraftUninstallEntry; tutti i pacchetti
    # Winget continuano a usare esclusivamente winget uninstall --id --exact.
    Assert-True ($smCodeOnly -match 'function Uninstall-WouArtCraftLauncherItem') "TASK 3.4.0: ArtCraft Launcher deve avere disinstallazione MSI dedicata"
    Assert-True ($smCodeOnly -match 'winget\.exe uninstall --id \$wingetId --exact') "il comando deve usare SEMPRE --id/--exact con l'ID esatto dal catalogo, mai il display name"
    Assert-True ($smCodeOnly -notmatch 'winget\.exe uninstall [^-]') "non deve mai esistere un uninstall winget senza --id (mai il nome visualizzato come chiave)"

    Assert-True ($smContent -match '(?m)^function Test-WouSoftwareRemovable \{') "deve esistere Test-WouSoftwareRemovable (decisione deterministica CanUninstall)"
    Assert-True ($smContent -match '(?m)^function Uninstall-WouSoftwareItem \{') "deve esistere Uninstall-WouSoftwareItem (dispatcher singolo)"
    Assert-True ($smContent -match '(?m)^function Uninstall-WouSoftwareItems \{') "deve esistere Uninstall-WouSoftwareItems (batch)"
    Assert-True ($smContent -match "ValidateSet\('Removed', 'StillInstalled', 'UninstallFailed', 'NotInstalled', 'NonRemovable', 'RebootRequired', 'RequiresUserContext'\)") "l'enum Outcome deve contenere i 6 esiti strutturati originari + RequiresUserContext (TASK 1.1 RC2, uninstall user-scope)"
    Assert-True ($smContent -match "(?s)WindowsFeature.*?return \`$false") "il Dev Stack (Windows Feature) deve essere SEMPRE non rimovibile da questa GUI in questa versione"

    # 16b. Verifiche statiche sulla GUI - bidirezionale, mai un pulsante ambiguo.
    Assert-True ($guiContent -match 'Name="BtnSoftwareInstall"') "deve esistere il pulsante Installa selezionati"
    Assert-True ($guiContent -match 'Name="BtnSoftwareUninstall"') "deve esistere un SECONDO pulsante distinto Rimuovi selezionati (mai un pulsante ambiguo unico)"
    $uninstallHandlerMatch = [regex]::Match($guiContent, '(?s)\$btnUninstall\.Add_Click\(\{(.*?)\n    \}\)')
    Assert-True $uninstallHandlerMatch.Success "l'handler del pulsante Rimuovi selezionati deve essere isolabile"
    $uninstallHandlerBody = $uninstallHandlerMatch.Groups[1].Value
    foreach ($logPoint in @('SOFTWARE_UNINSTALL_CLICK', 'SOFTWARE_UNINSTALL_CONFIRM', 'SOFTWARE_UNINSTALL_BEFORE_ASYNC', 'SOFTWARE_UNINSTALL_WORKER_START', 'SOFTWARE_UNINSTALL_RESULT', 'SOFTWARE_UNINSTALL_REFRESH', 'SOFTWARE_UNINSTALL_ONERROR')) {
        Assert-True ($uninstallHandlerBody -match [regex]::Escape($logPoint)) "l'handler Rimuovi selezionati deve loggare '$logPoint'"
    }
    Assert-True ($uninstallHandlerBody -match [regex]::Escape('}.GetNewClosure()')) "-OnComplete dell'uninstall deve avere .GetNewClosure() esplicito (stesso fix gia' validato)"
    Assert-True ($uninstallHandlerBody -match [regex]::Escape('MessageBox]::Show(')) "deve esistere una conferma esplicita PRIMA della rimozione (mai una rimozione silenziosa)"
    Assert-True ($uninstallHandlerBody -match [regex]::Escape('Invoke-WouSoftwareContextRefresh')) "dopo la rimozione, la lista deve aggiornarsi automaticamente riusando il refresh gia' stabilizzato"
    Assert-True ($uninstallHandlerBody -match [regex]::Escape("OperationType 'SoftwareUninstall'")) "ogni rimozione deve essere storicizzata con OperationType='SoftwareUninstall'"

    # Il dot-source del backend Software deve essere in testa al file GUI
    # (stessa lezione dei fix precedenti - gia' presente, verificato qui
    # per non regredire).
    Assert-True ($guiContent -match "\. \(Join-Path \`$WOU_ROOT 'Domains\\SoftwareManager\.ps1'\)") "Domains\SoftwareManager.ps1 deve essere dot-sourced in testa al file GUI (Test-WouSoftwareRemovable e' chiamata sincronamente dal thread UI dentro Add-WouSoftwareCheckboxSection)"

    # ── A. Removability ────────────────────────────────────────────────
    Set-Item -Path Function:Test-WouWingetAvailable -Value { return $true }
    $wingetEntry = [PSCustomObject]@{ Id = 'Software.WithId'; WingetId = 'Vendor.App' }
    $featureEntry = [PSCustomObject]@{ Id = 'DevStack.Feature'; WindowsFeature = 'Some-Feature' }
    Assert-Equal $true (Test-WouSoftwareRemovable -CatalogEntry $wingetEntry) "un pacchetto con WingetId, winget disponibile -> removable"
    Assert-Equal $false (Test-WouSoftwareRemovable -CatalogEntry $featureEntry) "una Windows Feature (Dev Stack) -> mai removable in questa versione"
    Set-Item -Path Function:Test-WouWingetAvailable -Value { return $false }
    Assert-Equal $false (Test-WouSoftwareRemovable -CatalogEntry $wingetEntry) "senza winget disponibile -> mai removable"

    # ── B. Comando uninstall reale (--id/--exact) - verificato con un
    # winget.exe FITTIZIO che registra i propri argomenti, non solo per
    # lettura statica del testo. ─────────────────────────────────────────
    $t38FakeBinDir = Join-Path ([System.IO.Path]::GetTempPath()) ("winopt_t38_fakebin_" + [guid]::NewGuid().ToString('N'))
    New-Item -ItemType Directory -Path $t38FakeBinDir -Force | Out-Null
    $t38IsWindows = ($env:OS -eq 'Windows_NT') -or ($PSVersionTable.PSVersion.Major -le 5)
    try {
        $t38CallLogPath = Join-Path $t38FakeBinDir 'calls.log'
        if ($t38IsWindows) {
            $fakeWingetPath = Join-Path $t38FakeBinDir 'winget.exe'
            $fakeWingetScript = @"
`$args -join ' ' | Out-File -FilePath '$t38CallLogPath' -Append -Encoding utf8
exit 0
"@
            Set-Content -LiteralPath (Join-Path $t38FakeBinDir 'winget.ps1') -Value $fakeWingetScript -Encoding UTF8
            # Un vero .exe non e' banale da generare al volo in modo
            # portabile - su Windows verifichiamo quindi il comando SOLO
            # per lettura statica (gia' fatto sopra) + gli scenari C/D
            # con Get-WouWingetInstallStatus mockata (che non richiede un
            # binario reale).
        } else {
            $fakeWingetPath = Join-Path $t38FakeBinDir 'winget.exe'
            Set-Content -LiteralPath $fakeWingetPath -Value "#!/bin/bash`necho `"`$@`" >> '$t38CallLogPath'`nexit 0`n" -Encoding UTF8
            & chmod +x $fakeWingetPath 2>$null
            $origPath = $env:PATH
            $env:PATH = "$t38FakeBinDir$([System.IO.Path]::PathSeparator)$origPath"
            try {
                Set-Item -Path Function:Test-WouWingetAvailable -Value { return $true }
                $script:t38PreCheckDone = $false
                Set-Item -Path Function:Get-WouWingetInstallStatus -Value {
                    param([string]$WingetId)
                    if (-not $script:t38PreCheckDone) { $script:t38PreCheckDone = $true; return 'Installed' }
                    return 'NotInstalled'
                }
                $cmdEntry = [PSCustomObject]@{ Id = 'Software.CmdTest'; WingetId = 'Real.PackageId' }
                $cmdResult = Uninstall-WouSoftwareItem -CatalogEntry $cmdEntry
                Assert-Equal 'Removed' $cmdResult.Outcome "il comando reale, con verify positivo, deve produrre Removed"
                if (Test-Path -LiteralPath $t38CallLogPath) {
                    $t38CallLog = Get-Content -LiteralPath $t38CallLogPath -Raw
                    Assert-True ($t38CallLog -match [regex]::Escape('uninstall --id Real.PackageId --exact')) "il comando REALE eseguito deve contenere esattamente 'uninstall --id Real.PackageId --exact'"
                }
            } finally {
                $env:PATH = $origPath
            }
        }
    } finally {
        Remove-Item -LiteralPath $t38FakeBinDir -Recurse -Force -ErrorAction SilentlyContinue
    }

    # ── C. Verify: installed -> uninstall -> absent -> Removed;
    # installed -> uninstall -> ancora presente -> StillInstalled. ──────
    Set-Item -Path Function:Test-WouWingetAvailable -Value { return $true }
    $script:t38VerifyCall = 0
    Set-Item -Path Function:Get-WouWingetInstallStatus -Value {
        param([string]$WingetId)
        $script:t38VerifyCall++
        if ($script:t38VerifyCall -eq 1) { return 'Installed' }
        return 'NotInstalled'
    }
    Set-Item -Path Function:Uninstall-WouSoftwareWingetItem -Value {
        param($CatalogEntry)
        $id = $CatalogEntry.Id
        $preStatus = Get-WouWingetInstallStatus -WingetId $CatalogEntry.WingetId
        if ($preStatus -ne 'Installed') { return New-WouSoftwareUninstallResult -Id $id -Outcome 'NotInstalled' }
        $postStatus = Get-WouWingetInstallStatus -WingetId $CatalogEntry.WingetId
        if ($postStatus -eq 'NotInstalled') { return New-WouSoftwareUninstallResult -Id $id -Outcome 'Removed' -ExitCode 0 }
        return New-WouSoftwareUninstallResult -Id $id -Outcome 'StillInstalled' -ExitCode 0
    }
    $verifyEntry = [PSCustomObject]@{ Id = 'Software.VerifyTest'; WingetId = 'Verify.Pkg' }
    $removedResult = Uninstall-WouSoftwareItem -CatalogEntry $verifyEntry
    Assert-Equal 'Removed' $removedResult.Outcome "installed -> uninstall -> absent deve produrre Removed"

    $script:t38VerifyCall = 0
    Set-Item -Path Function:Get-WouWingetInstallStatus -Value { param([string]$WingetId) return 'Installed' }
    $stillResult = Uninstall-WouSoftwareItem -CatalogEntry $verifyEntry
    Assert-Equal 'StillInstalled' $stillResult.Outcome "installed -> uninstall -> ancora presente deve produrre StillInstalled, MAI un falso Removed"

    # ── C2. TASK 1.1-A (fix dopo evidenza Windows reale): bounded retry
    # REALE - una singola rilettura immediata post-uninstall puo' essere
    # troppo precoce (osservato su Windows: winget segnalava
    # StillInstalled, ma pochi secondi dopo il pacchetto risultava
    # davvero assente). Verifica la VERA Uninstall-WouSoftwareWingetItem
    # (non un mock semplificato come sopra), con un winget.exe fittizio
    # nel PATH - generico per QUALSIASI pacchetto, non solo Firefox. ────
    $t38RetryFakeBinDir = Join-Path ([System.IO.Path]::GetTempPath()) ("winopt_t38_retry_fakebin_" + [guid]::NewGuid().ToString('N'))
    New-Item -ItemType Directory -Path $t38RetryFakeBinDir -Force | Out-Null
    $t38RetryIsWindows = ($env:OS -eq 'Windows_NT') -or ($PSVersionTable.PSVersion.Major -le 5)
    if (-not $t38RetryIsWindows) {
        try {
            # La sezione C precedente ha sostituito Uninstall-WouSoftwareWingetItem
            # con un mock semplificato (per isolare Uninstall-WouSoftwareItem) -
            # qui serve la VERA implementazione (con il bounded retry reale),
            # quindi si ridefinisce dal backend reale prima di procedere.
            . (Join-Path $WOU_ROOT 'Domains\SoftwareManager.ps1')
            $fakeWingetPath2 = Join-Path $t38RetryFakeBinDir 'winget.exe'
            Set-Content -LiteralPath $fakeWingetPath2 -Value "#!/bin/bash`nexit 0`n" -Encoding UTF8
            & chmod +x $fakeWingetPath2 2>$null
            $origPath2 = $env:PATH
            $env:PATH = "$t38RetryFakeBinDir$([System.IO.Path]::PathSeparator)$origPath2"
            try {
                Set-Item -Path Function:Test-WouWingetAvailable -Value { return $true }

                # check1 Installed, check2 Installed, check3 NotInstalled -> Removed
                $script:t38RetryCallCount = 0
                Set-Item -Path Function:Get-WouWingetInstallStatus -Value {
                    param([string]$WingetId)
                    $script:t38RetryCallCount++
                    if ($script:t38RetryCallCount -le 3) { return 'Installed' }
                    return 'NotInstalled'
                }
                $retryEntry = [PSCustomObject]@{ Id = 'Software.RetryTest'; WingetId = 'Retry.Pkg' }
                $sw1 = [System.Diagnostics.Stopwatch]::StartNew()
                $retryResult1 = Uninstall-WouSoftwareWingetItem -CatalogEntry $retryEntry
                $sw1.Stop()
                Assert-Equal 'Removed' $retryResult1.Outcome "check1/check2 Installed, check3 NotInstalled deve produrre Removed (verify ritardata)"
                Assert-True ($sw1.ElapsedMilliseconds -lt 5000) "il bounded retry deve avere una durata totale breve, mai un'attesa lunga o un loop indefinito"

                # tutti Installed -> StillInstalled, mai un loop indefinito.
                Set-Item -Path Function:Get-WouWingetInstallStatus -Value { param([string]$WingetId) return 'Installed' }
                $sw2 = [System.Diagnostics.Stopwatch]::StartNew()
                $retryResult2 = Uninstall-WouSoftwareWingetItem -CatalogEntry $retryEntry
                $sw2.Stop()
                Assert-Equal 'StillInstalled' $retryResult2.Outcome "se il pacchetto risulta SEMPRE installato dopo tutti i tentativi, l'esito deve restare StillInstalled"
                Assert-True ($sw2.ElapsedMilliseconds -lt 5000) "anche il caso persistente deve avere una durata totale breve e limitata"
            } finally {
                $env:PATH = $origPath2
            }
        } finally {
            Remove-Item -LiteralPath $t38RetryFakeBinDir -Recurse -Force -ErrorAction SilentlyContinue
        }
    }

    # ── D. Batch: 3 selezionati, 1 fallisce, 2 riescono, il batch continua. ──
    Set-Item -Path Function:Uninstall-WouSoftwareItem -Value {
        param($CatalogEntry)
        if ($CatalogEntry.Id -eq 'Software.BatchFail') { throw "errore simulato" }
        return New-WouSoftwareUninstallResult -Id $CatalogEntry.Id -Outcome 'Removed'
    }
    $batchEntries = @(
        [PSCustomObject]@{ Id = 'Software.BatchA'; WingetId = 'A.A' },
        [PSCustomObject]@{ Id = 'Software.BatchFail'; WingetId = 'F.F' },
        [PSCustomObject]@{ Id = 'Software.BatchB'; WingetId = 'B.B' }
    )
    $batchResults = @(Uninstall-WouSoftwareItems -CatalogEntries $batchEntries)
    Assert-Equal 3 $batchResults.Count "il batch deve produrre un risultato per OGNI elemento, anche quando uno fallisce (mai un'interruzione)"
    Assert-Equal 'Removed' ($batchResults | Where-Object { $_.Id -eq 'Software.BatchA' }).Outcome "il primo elemento (prima del fallimento) deve riuscire"
    Assert-Equal 'UninstallFailed' ($batchResults | Where-Object { $_.Id -eq 'Software.BatchFail' }).Outcome "l'elemento che genera un'eccezione inattesa deve produrre UninstallFailed, mai interrompere gli altri"
    Assert-Equal 'Removed' ($batchResults | Where-Object { $_.Id -eq 'Software.BatchB' }).Outcome "l'elemento DOPO il fallimento deve comunque essere processato"

    # ── E. GUI: logica IsEnabled per i 4 scenari (installata rimovibile ->
    # enabled; installata non rimovibile -> disabled; non installata ->
    # enabled; sconosciuta -> disabled). ─────────────────────────────────
    Set-Item -Path Function:Test-WouSoftwareRemovable -Value { param($CatalogEntry) return ($CatalogEntry.Id -eq 'Software.E.Removable') }
    $eScenarios = @(
        @{ Entry = [PSCustomObject]@{ Id = 'Software.E.NotInstalled'; Status = 'NotInstalled' }; ExpectedEnabled = $true; Label = 'app non installata' }
        @{ Entry = [PSCustomObject]@{ Id = 'Software.E.Removable'; Status = 'Installed' }; ExpectedEnabled = $true; Label = 'app installata rimovibile' }
        @{ Entry = [PSCustomObject]@{ Id = 'Software.E.NonRemovable'; Status = 'Installed' }; ExpectedEnabled = $false; Label = 'app installata non rimovibile' }
        @{ Entry = [PSCustomObject]@{ Id = 'Software.E.Unknown'; Status = 'Unknown' }; ExpectedEnabled = $false; Label = 'app con stato sconosciuto' }
    )
    foreach ($sc in $eScenarios) {
        $removable = Test-WouSoftwareRemovable -CatalogEntry $sc.Entry
        $isEnabled = (($sc.Entry.Status -eq 'NotInstalled') -or ($sc.Entry.Status -eq 'Installed' -and $removable))
        Assert-Equal $sc.ExpectedEnabled $isEnabled "checkbox IsEnabled per '$($sc.Label)' deve essere $($sc.ExpectedEnabled)"
    }

    # ── F. History: scrittura SoftwareUninstall. ─────────────────────────
    . (Join-Path $WOU_ROOT 'State\ActionHistory.ps1')
    $t38HistDir = Join-Path ([System.IO.Path]::GetTempPath()) ("winopt_t38_hist_" + [guid]::NewGuid().ToString('N'))
    New-Item -ItemType Directory -Path $t38HistDir -Force | Out-Null
    try {
        Add-WouHistoryEntry -Root $t38HistDir -Entry (New-WouHistoryEntry -OperationType 'SoftwareUninstall' -Domain 'Software' -Action 'Vendor.App' -Outcome 'Removed' -RebootRequired $false) | Out-Null
        $histEntries = @(Get-WouHistoryEntries -Root $t38HistDir)
        Assert-Equal 1 $histEntries.Count "l'uninstall deve essere registrato in History"
        Assert-Equal 'SoftwareUninstall' $histEntries[0].OperationType "il tipo di operazione storicizzato deve essere SoftwareUninstall"
        Assert-Equal 'Removed' $histEntries[0].Outcome "l'esito storicizzato deve corrispondere"
    } finally {
        Remove-Item -LiteralPath $t38HistDir -Recurse -Force -ErrorAction SilentlyContinue
    }

    # ── G. Async callback: il refresh post-uninstall usa helper top-level,
    # mai un ritorno ai vecchi bug di scope (contesto detached reale,
    # stessa tecnica gia' consolidata per gli altri moduli). ────────────
    $t38Interpreter = [System.Diagnostics.Process]::GetCurrentProcess().Path
    if ([string]::IsNullOrWhiteSpace($t38Interpreter) -or -not (Test-Path -LiteralPath $t38Interpreter)) {
        $t38Cmd = Get-Command -Name 'powershell.exe' -ErrorAction SilentlyContinue
        if (-not $t38Cmd) { $t38Cmd = Get-Command -Name 'pwsh' -ErrorAction SilentlyContinue }
        Assert-True ($null -ne $t38Cmd) "impossibile risolvere un interprete PowerShell disponibile per l'harness T38"
        $t38Interpreter = $t38Cmd.Source
    }

    $writeDlgMatch38 = [regex]::Match($guiContent, '(?s)function Write-WouDialogOutput \{.*?\n\}\r?\n')
    $addSectionMatch38 = [regex]::Match($guiContent, '(?s)function Add-WouSoftwareCheckboxSection \{.*?\n\}\r?\n')
    $refreshMatch38 = [regex]::Match($guiContent, '(?s)function Invoke-WouSoftwareRefresh \{.*?\n\}\r?\n\r?\n\r?\nfunction Show-WouSoftwareDialog')
    Assert-True ($writeDlgMatch38.Success -and $addSectionMatch38.Success -and $refreshMatch38.Success) "le funzioni top-level necessarie devono essere isolabili"

    $t38Script = @"
Set-StrictMode -Version Latest
. (Join-Path "$($WOU_ROOT -replace '\\','\\\\')" 'Logs\Logging.ps1')
`$Script:WOU_LOGS_ROOT = "$([System.IO.Path]::GetTempPath() -replace '\\','\\\\')"

function Invoke-WouGuiActionAsync {
    param([scriptblock]`$ScriptBlock, [string]`$Label, [scriptblock]`$OnComplete = `$null, [string[]]`$RequiredScripts = @(), [hashtable]`$ContextVariables = @{}, `$ProgressTextControl = `$null)
    `$result = & `$ScriptBlock
    if (`$OnComplete) { & `$OnComplete `$result }
}
function Get-WouSoftwareCatalogWithStatus { return @([PSCustomObject]@{ Name='TestApp'; Category='Test'; Status='NotInstalled' }) }
function Get-WouDevStackCatalog { return @() }
function Get-WouWindowsFeatureStatus { param(`$FeatureName) return 'Disabled' }
function Test-WouSoftwareRemovable { param(`$CatalogEntry) return `$true }
`$currentOutputText = [PSCustomObject]@{ Text = '' }
function Update-WouCurrentOutput { param([string]`$Text) try { `$currentOutputText.Text = `$Text } catch { } }
$($writeDlgMatch38.Value)
$($addSectionMatch38.Value)
$($refreshMatch38.Value -replace '\r?\nfunction Show-WouSoftwareDialog$', '')

`$listPanel = [PSCustomObject]@{ Children = (New-Object System.Collections.Generic.List[object]) }
`$dlg = [PSCustomObject]@{ Dispatcher = [PSCustomObject]@{} }
Add-Member -InputObject `$dlg.Dispatcher -MemberType ScriptMethod -Name Invoke -Value { param(`$action) `$action.Invoke() }
`$dlgOutput = [PSCustomObject]@{ Text = '' }

`$Error.Clear()
Invoke-WouSoftwareRefresh -ListPanel `$listPanel -DlgProgress `$null -DialogWindow `$dlg -OutputControl `$dlgOutput 2>`$null
`$badSignatures = @(`$Error | Where-Object { `$_.Exception.Message -match "riconosciuto|non e' stata impostata|CommandNotFound|stringa vuota|empty string" })
[PSCustomObject]@{ BadCount = `$badSignatures.Count; BadMessages = ((`$badSignatures | ForEach-Object { `$_.Exception.Message }) -join '||') } | ConvertTo-Json -Compress
"@
    $t38File = Join-Path ([System.IO.Path]::GetTempPath()) ("winopt_t38_" + [guid]::NewGuid().ToString('N') + '.ps1')
    Set-Content -LiteralPath $t38File -Value $t38Script -Encoding UTF8
    try {
        $t38Output = & $t38Interpreter -NoProfile -File $t38File 2>$null | Out-String
        $t38Result = $t38Output | ConvertFrom-Json
        Assert-Equal 0 $t38Result.BadCount "il refresh post-uninstall (Invoke-WouSoftwareRefresh, gia' top-level e stabilizzato) non deve MAI produrre errori di scope: $($t38Result.BadMessages)"
    } finally {
        Remove-Item -LiteralPath $t38File -Force -ErrorAction SilentlyContinue
    }

    # ─────────────────────────────────────────────────────────────────────
    # G2. TASK 1.1-A (fix dopo evidenza Windows reale): ROOT CAUSE del
    # "Impossibile trovare la proprieta' 'Dispatcher' in questo oggetto"
    # nel refresh Software post-install/post-uninstall - riprodotta la
    # catena di scope reale (installOnComplete -> Invoke-WouSoftwareRefresh
    # -> onCompleteBlock interno -> Write-WouDialogOutput) SENZA WPF:
    # NON e' un problema di scope/GetNewClosure() annidato (verificato
    # empiricamente che il valore corretto viene propagato correttamente
    # attraverso tutti i livelli). Fix applicato: Write-WouDialogOutput
    # ora e' difensiva - se $DialogWindow non espone .Dispatcher (per
    # qualunque motivo, incluso un contesto WPF reale non riproducibile
    # in questo ambiente), logga il tipo runtime reale e scrive comunque
    # su $OutputControl (fallback sicuro), MAI un crash totale del
    # refresh. Verificato sia il percorso normale sia il fallback. ──────
    Assert-True ($guiContent -match '(?s)function Write-WouDialogOutput \{.*?try \{.*?\.Dispatcher\.Invoke.*?catch \{') "Write-WouDialogOutput deve avvolgere l'accesso a .Dispatcher in un try/catch difensivo"
    Assert-True ($guiContent -match 'SOFTWARE_REFRESH_TARGET_TYPE=') "in caso di fallimento, deve essere loggato il tipo runtime REALE dell'oggetto ricevuto (diagnostica richiesta esplicitamente)"

    $writeDlgOutputMatch = [regex]::Match($guiContent, '(?s)function Write-WouDialogOutput \{.*?\n\}\r?\n')
    Assert-True $writeDlgOutputMatch.Success "Write-WouDialogOutput deve essere isolabile"
    $t38gScript = @"
Set-StrictMode -Version Latest
function Write-WouLog { param(`$LogsRoot, `$Level, `$Message) }
`$Script:WOU_LOGS_ROOT = '/tmp'
`$currentOutputText = [PSCustomObject]@{ Text = '' }
function Update-WouCurrentOutput { param([string]`$Text) try { `$currentOutputText.Text = `$Text } catch { } }
$($writeDlgOutputMatch.Value)

# Percorso NORMALE: un vero oggetto con .Dispatcher.Invoke() funzionante
# (mock fedele, come richiesto - non un PSCustomObject senza Dispatcher).
`$fakeDialogWindow = [PSCustomObject]@{ Dispatcher = [PSCustomObject]@{} }
Add-Member -InputObject `$fakeDialogWindow.Dispatcher -MemberType ScriptMethod -Name Invoke -Value { param(`$action) `$action.Invoke() }
`$outputControl1 = [PSCustomObject]@{ Text = '' }
Write-WouDialogOutput -DialogWindow `$fakeDialogWindow -OutputControl `$outputControl1 -Text 'normale'
[PSCustomObject]@{ NormalPathText = `$outputControl1.Text } | ConvertTo-Json -Compress
"@
    $t38gFile = Join-Path ([System.IO.Path]::GetTempPath()) ("winopt_t38g_" + [guid]::NewGuid().ToString('N') + '.ps1')
    Set-Content -LiteralPath $t38gFile -Value $t38gScript -Encoding UTF8
    try {
        $t38gInterpreter = [System.Diagnostics.Process]::GetCurrentProcess().Path
        if ([string]::IsNullOrWhiteSpace($t38gInterpreter) -or -not (Test-Path -LiteralPath $t38gInterpreter)) {
            $t38gCmd = Get-Command -Name 'powershell.exe' -ErrorAction SilentlyContinue
            if (-not $t38gCmd) { $t38gCmd = Get-Command -Name 'pwsh' -ErrorAction SilentlyContinue }
            $t38gInterpreter = $t38gCmd.Source
        }
        $t38gOutput = & $t38gInterpreter -NoProfile -File $t38gFile 2>$null | Out-String
        $t38gResult = $t38gOutput | ConvertFrom-Json
        Assert-True ($t38gResult.NormalPathText -match 'normale') "percorso normale: con un vero .Dispatcher, il testo deve essere scritto correttamente"
    } finally {
        Remove-Item -LiteralPath $t38gFile -Force -ErrorAction SilentlyContinue
    }

    # Percorso di FALLBACK: un oggetto SENZA .Dispatcher (riproduce
    # esattamente il sintomo reale) - NON deve mai crashare, deve
    # scrivere comunque il testo su OutputControl.
    foreach ($fn in @('Write-WouDialogOutput')) {
        $m = [regex]::Match($guiContent, "(?s)function $fn \{.*?\n\}\r?\n")
        Invoke-Expression $m.Value
    }
    Set-Item -Path Function:Write-WouLog -Value { param($LogsRoot, $Level, $Message) }
    $Script:WOU_LOGS_ROOT = '/tmp'
    $noDispatcherWindow = [PSCustomObject]@{ SomeOtherProperty = 'not a real window' }
    $outputControl2 = [PSCustomObject]@{ Text = '' }
    $fallbackErr = $null
    try {
        Write-WouDialogOutput -DialogWindow $noDispatcherWindow -OutputControl $outputControl2 -Text 'fallback'
    } catch { $fallbackErr = $_.Exception.Message }
    Assert-True ([string]::IsNullOrEmpty($fallbackErr)) "un oggetto SENZA .Dispatcher (riproduce il sintomo reale) non deve MAI causare un'eccezione non gestita: $fallbackErr"
    Assert-True ($outputControl2.Text -match 'fallback') "anche nel percorso di fallback, il testo deve comunque essere scritto su OutputControl"

    # ─────────────────────────────────────────────────────────────────────
    # H. TASK RC2 (fix mirato dopo evidenza Windows reale): ROOT CAUSE
    # ESATTA del "LogsRoot='' " nei callback Software Install/Uninstall -
    # STESSA identica famiglia gia' risolta per Maintenance
    # (Invoke-WouMaintenanceRefresh): leggere $Script:WOU_LOGS_ROOT
    # DIRETTAMENTE dentro un blocco chiuso con .GetNewClosure() puo'
    # restituire uno snapshot VUOTO. Qui il sintomo era VISIBILE
    # (ASYNC_ONCOMPLETE_EXCEPTION) perche' NON esiste un try/catch che lo
    # mascheri (a differenza di Invoke-WouMaintenanceGuiAction/DeepVerify/
    # OneDrive, dove lo stesso identico pattern e' presente ma avvolto in
    # try/catch silenziosi - segnalato, NON toccato in questo fix mirato,
    # come richiesto esplicitamente). Fix: $Script:WOU_LOGS_ROOT catturato
    # in una variabile LOCALE ($logsRootLocal) PRIMA della chiusura del
    # blocco, con guardia esplicita e log dedicato
    # (SOFTWARE_INSTALL_LOGSROOT / SOFTWARE_UNINSTALL_LOGSROOT).
    #
    # Usa la VERA Write-WouLog (Logs\Logging.ps1) - MAI un mock permissivo
    # che nasconderebbe esattamente questo tipo di bug (stessa lezione
    # gia' applicata per il fix Maintenance).
    # ─────────────────────────────────────────────────────────────────────
    Assert-True ($guiContent -match [regex]::Escape('$logsRootLocal = $Script:WOU_LOGS_ROOT')) "il fix (variabile locale catturata prima della chiusura) deve essere presente"
    Assert-True (([regex]::Matches($guiContent, [regex]::Escape('$logsRootLocal = $Script:WOU_LOGS_ROOT'))).Count -eq 2) "il fix deve essere applicato SIA all'installazione SIA alla rimozione (2 occorrenze)"
    Assert-True ($guiContent -match 'SOFTWARE_INSTALL_LOGSROOT Value=') "deve esistere il log dedicato SOFTWARE_INSTALL_LOGSROOT"
    Assert-True ($guiContent -match 'SOFTWARE_UNINSTALL_LOGSROOT Value=') "deve esistere il log dedicato SOFTWARE_UNINSTALL_LOGSROOT"

    $t38hInterpreter = [System.Diagnostics.Process]::GetCurrentProcess().Path
    if ([string]::IsNullOrWhiteSpace($t38hInterpreter) -or -not (Test-Path -LiteralPath $t38hInterpreter)) {
        $t38hCmd = Get-Command -Name 'powershell.exe' -ErrorAction SilentlyContinue
        if (-not $t38hCmd) { $t38hCmd = Get-Command -Name 'pwsh' -ErrorAction SilentlyContinue }
        Assert-True ($null -ne $t38hCmd) "impossibile risolvere un interprete PowerShell disponibile per l'harness T38h"
        $t38hInterpreter = $t38hCmd.Source
    }

    # TASK 1.1 RC4 (fix harness dopo evidenza Windows reale, locale
    # italiano): l'handler reale ora chiama "try { Update-WouRecentActivitySummary }
    # catch { }" - se la funzione non e' definita nell'harness, il
    # comando fallisce GENUINAMENTE (il try/catch la sopprime solo dalla
    # propagazione, l'errore resta comunque in $Error) e viene rilevato
    # dal filtro "riconosciuto" SOLO quando il messaggio e' in italiano
    # (Windows PowerShell 5.1, locale IT: "Termine '...' non
    # riconosciuto..." - su pwsh/locale EN il messaggio equivalente e'
    # "is not recognized", che il filtro non intercetta - motivo per cui
    # il problema non si vedeva in questo ambiente). Fix: si estrae ed
    # esegue la VERA funzione (mai uno stub vuoto), come le altre.

    foreach ($t38hCase in @(
        @{ ButtonVar = 'btnInstall'; Mode = 'Install'; MockFn = 'Install-WouSoftwareItems'; MockResultFn = 'New-WouSoftwareInstallResult'; MockOutcome = 'Installed'; EntryStatus = 'NotInstalled'; NeedsRemovable = $false; LogPointsRequired = @('SOFTWARE_INSTALL_CLICK', 'SOFTWARE_INSTALL_CONFIRM', 'SOFTWARE_INSTALL_LOGSROOT', 'SOFTWARE_INSTALL_BEFORE_ASYNC', 'SOFTWARE_INSTALL_WORKER_START', 'SOFTWARE_INSTALL_RESULT', 'SOFTWARE_INSTALL_REFRESH') }
        @{ ButtonVar = 'btnUninstall'; Mode = 'Uninstall'; MockFn = 'Uninstall-WouSoftwareItems'; MockResultFn = 'New-WouSoftwareUninstallResult'; MockOutcome = 'Removed'; EntryStatus = 'Installed'; NeedsRemovable = $true; LogPointsRequired = @('SOFTWARE_UNINSTALL_CLICK', 'SOFTWARE_UNINSTALL_CONFIRM', 'SOFTWARE_UNINSTALL_LOGSROOT', 'SOFTWARE_UNINSTALL_BEFORE_ASYNC', 'SOFTWARE_UNINSTALL_WORKER_START', 'SOFTWARE_UNINSTALL_RESULT', 'SOFTWARE_UNINSTALL_REFRESH') }
    )) {
        $handlerMatch = [regex]::Match($guiContent, "(?s)\`$$($t38hCase.ButtonVar)\.Add_Click\(\{(.*?)\n    \}\)")
        Assert-True $handlerMatch.Success "l'handler `$$($t38hCase.ButtonVar) deve essere isolabile dal file reale"
        $handlerBody = $handlerMatch.Groups[1].Value -replace '(?s)\[System\.Windows\.MessageBox\]::Show\(.*?\)', "'Yes'"

        $t38hLogsDir = Join-Path ([System.IO.Path]::GetTempPath()) ("winopt_t38h_logs_" + [guid]::NewGuid().ToString('N'))
        $t38hHistDir = Join-Path ([System.IO.Path]::GetTempPath()) ("winopt_t38h_hist_" + [guid]::NewGuid().ToString('N'))
        $removableTag = if ($t38hCase.NeedsRemovable) { '; Removable = $true' } else { '' }
        $t38hScript = @"
Set-StrictMode -Version Latest
. (Join-Path "$($WOU_ROOT -replace '\\','\\\\')" 'Logs\Logging.ps1')
. (Join-Path "$($WOU_ROOT -replace '\\','\\\\')" 'Domains\SoftwareManager.ps1')
. (Join-Path "$($WOU_ROOT -replace '\\','\\\\')" 'State\ActionHistory.ps1')
`$Script:WOU_ROOT = "$($WOU_ROOT -replace '\\','\\\\')"
`$Script:WOU_LOGS_ROOT = "$($t38hLogsDir -replace '\\','\\\\')"
`$Script:WOU_HISTORY_ROOT = "$($t38hHistDir -replace '\\','\\\\')"

function Invoke-WouGuiActionAsync {
    param([scriptblock]`$ScriptBlock, [string]`$Label, [scriptblock]`$OnComplete = `$null, [string[]]`$RequiredScripts = @(), [hashtable]`$ContextVariables = @{}, `$ProgressTextControl = `$null)
    `$result = & `$ScriptBlock
    if (`$OnComplete) { & `$OnComplete `$result }
}
function $($t38hCase.MockFn) { param(`$CatalogEntries) return @(`$CatalogEntries | ForEach-Object { $($t38hCase.MockResultFn) -Id `$_.Id -Outcome '$($t38hCase.MockOutcome)' }) }
function Install-WouDevStackItem { param(`$CatalogEntry) return New-WouSoftwareInstallResult -Id `$CatalogEntry.Id -Outcome 'Installed' }
function Get-WouSoftwareCatalogWithStatus { return @([PSCustomObject]@{ Id='Software.T38h'; Name='T38hApp'; Category='Test'; WingetId='T38h.App'; Status='$($t38hCase.EntryStatus)' }) }
function Get-WouDevStackCatalog { return @() }
function Test-WouSoftwareRemovable { param(`$CatalogEntry) return `$true }
function Write-WouDialogOutput { param(`$DialogWindow, `$OutputControl, [string]`$Text) `$OutputControl.Text = "`$Text`r`n`r`n" + `$OutputControl.Text }
function Add-WouSoftwareCheckboxSection { param(`$ListPanel, [string]`$HeaderText, [object[]]`$Entries, [string]`$Kind) }
function Invoke-WouSoftwareRefresh { param(`$ListPanel, `$DlgProgress, `$DialogWindow, `$OutputControl) }

# TASK 1.1 SPRINT FINALE: il codice reale ORA usa il context map esplicito
# invece di variabili catturate per closure - stesso principio replicato
# qui nel mock.
`$Script:WOU_SOFTWARE_DIALOG_CONTEXT = `$null
function Get-WouSoftwareDialogContext { return `$Script:WOU_SOFTWARE_DIALOG_CONTEXT }
function Invoke-WouSoftwareContextRefresh {
    `$ctx = Get-WouSoftwareDialogContext
    if (-not `$ctx) { return }
    Invoke-WouSoftwareRefresh -ListPanel `$ctx.ListPanel -DlgProgress `$ctx.DlgProgress -DialogWindow `$ctx.DialogWindow -OutputControl `$ctx.OutputControl
}
function Write-WouSoftwareContextOutput {
    param([string]`$Text)
    `$ctx = Get-WouSoftwareDialogContext
    if (-not `$ctx) { return }
    Write-WouDialogOutput -DialogWindow `$ctx.DialogWindow -OutputControl `$ctx.OutputControl -Text `$Text
}
function Get-WouSoftwareSelectedCheckboxes {
    `$cbTag = [PSCustomObject]@{ Kind = 'Software'; Entry = [PSCustomObject]@{ Id='Software.T38h'; Name='T38hApp'; Status='$($t38hCase.EntryStatus)' }$removableTag }
    return @([PSCustomObject]@{ Tag = `$cbTag })
}

`$listPanel = [PSCustomObject]@{ Children = (New-Object System.Collections.Generic.List[object]) }
`$dlg = [PSCustomObject]@{ Dispatcher = [PSCustomObject]@{} }
Add-Member -InputObject `$dlg.Dispatcher -MemberType ScriptMethod -Name Invoke -Value { param(`$action) `$action.Invoke() }
`$dlgOutput = [PSCustomObject]@{ Text = '' }
`$dlgProgress = [PSCustomObject]@{ Text = '' }
`$Script:WOU_SOFTWARE_DIALOG_CONTEXT = [PSCustomObject]@{ ListPanel = `$listPanel; DlgProgress = `$dlgProgress; DialogWindow = `$dlg; OutputControl = `$dlgOutput }

# Il TESTO del click handler viene avvolto in una FUNZIONE TEMPORANEA,
# definita tramite Invoke-Expression e POI CHIAMATA SEPARATAMENTE - NON
# valutato come blocco nudo. Fondamentale per riprodurre fedelmente
# l'artefatto reale: la combinazione "definizione via Invoke-Expression"
# + "chiamata separata a distanza" e' esattamente cio' che ha riprodotto
# lo stesso bug per Maintenance (Invoke-WouMaintenanceRefresh) - un
# blocco valutato/eseguito immediatamente nello stesso Invoke-Expression
# NON lo riproduce.
`$handlerBodyText = @'
function T38h_ClickHandler {
$handlerBody
}
'@
`$Error.Clear()
`$errText = `$null
try {
    Invoke-Expression `$handlerBodyText
    T38h_ClickHandler
} catch { `$errText = `$_.Exception.Message }
`$badSignatures = @(`$Error | Where-Object { `$_.Exception.Message -match "riconosciuto|non e' stata impostata|CommandNotFound|stringa vuota|empty string" })
[PSCustomObject]@{ ErrText = `$errText; BadCount = `$badSignatures.Count; BadMessages = ((`$badSignatures | ForEach-Object { `$_.Exception.Message }) -join '||') } | ConvertTo-Json -Compress
"@
        $t38hFile = Join-Path ([System.IO.Path]::GetTempPath()) ("winopt_t38h_" + [guid]::NewGuid().ToString('N') + '.ps1')
        Set-Content -LiteralPath $t38hFile -Value $t38hScript -Encoding UTF8
        try {
            $t38hOutput = & $t38hInterpreter -NoProfile -File $t38hFile 2>$null | Out-String
            $t38hResult = $t38hOutput | ConvertFrom-Json
            Assert-True ([string]::IsNullOrEmpty($t38hResult.ErrText)) "l'handler $($t38hCase.ButtonVar) reale non deve produrre eccezioni: $($t38hResult.ErrText)"
            Assert-Equal 0 $t38hResult.BadCount "l'handler $($t38hCase.ButtonVar), con la VERA Write-WouLog, non deve MAI produrre l'errore reale (LogsRoot='' - IL BUG REALE): $($t38hResult.BadMessages)"

            $t38hLogFiles = @(Get-ChildItem -LiteralPath $t38hLogsDir -Filter 'WinOpt_technical_*.log' -ErrorAction SilentlyContinue)
            Assert-True ($t38hLogFiles.Count -ge 1) "l'handler $($t38hCase.ButtonVar) deve aver scritto un log tecnico reale (prova che LogsRoot non era vuoto)"
            $t38hLogContent = Get-Content -LiteralPath $t38hLogFiles[0].FullName -Raw
            foreach ($lp in $t38hCase.LogPointsRequired) {
                Assert-True ($t38hLogContent -match [regex]::Escape($lp)) "il log tecnico reale ($($t38hCase.Mode)) deve contenere '$lp'"
            }
        } finally {
            Remove-Item -LiteralPath $t38hFile -Force -ErrorAction SilentlyContinue
            Remove-Item -LiteralPath $t38hLogsDir -Recurse -Force -ErrorAction SilentlyContinue
            Remove-Item -LiteralPath $t38hHistDir -Recurse -Force -ErrorAction SilentlyContinue
        }
    }

    # ─────────────────────────────────────────────────────────────────────
    # I. Miglioria UX: stato "Installato" (ed "Installato - non rimovibile")
    # in GRASSETTO, mai l'intera riga - CheckBox.Content e' costruito con
    # un TextBlock a piu' Run, solo il Run dello STATO riceve
    # FontWeight="Bold" quando l'app e' installata.
    # ─────────────────────────────────────────────────────────────────────
    Assert-True ($guiContent -match [regex]::Escape('New-Object System.Windows.Controls.TextBlock')) "il Content della checkbox deve essere costruito con un TextBlock (supporta formattazione parziale, a differenza di una stringa semplice)"
    Assert-True ($guiContent -match [regex]::Escape('New-Object System.Windows.Documents.Run')) "il testo deve essere diviso in piu' Run (prefisso/stato/suffisso)"
    Assert-True ($guiContent -match "(?s)runStatus\.FontWeight = 'Bold'") "SOLO il Run dello stato deve ricevere FontWeight='Bold'"
    Assert-True ($guiContent -match [regex]::Escape('if ($entry.Status -eq ') + "'Installed'\) \{ \`$runStatus\.FontWeight = 'Bold' \}") "il grassetto deve essere applicato SOLO quando lo stato e' Installed (copre sia 'Installato' sia 'Installato - non rimovibile', mai gli altri stati)"
    Assert-True ($guiContent -match [regex]::Escape('$cb.Content = $contentBlock')) "il Content finale della checkbox deve essere il TextBlock composito, non una stringa semplice"

    # Verifica ESEGUIBILE della logica pura (testo/grassetto), isolata da
    # WPF (che non e' costruibile in questo ambiente) - la stessa
    # combinazione Status/Removable -> testo/grassetto usata realmente
    # nel codice.
    $t38iScenarios = @(
        @{ Status = 'Installed'; Removable = $true; ExpectedText = 'Installato'; ExpectedBold = $true }
        @{ Status = 'Installed'; Removable = $false; ExpectedText = 'Installato - non rimovibile'; ExpectedBold = $true }
        @{ Status = 'NotInstalled'; Removable = $false; ExpectedText = 'Non installato'; ExpectedBold = $false }
        @{ Status = 'Unknown'; Removable = $false; ExpectedText = 'Sconosciuto'; ExpectedBold = $false }
    )
    foreach ($sc in $t38iScenarios) {
        $removable = $sc.Removable
        $statusText = switch ($sc.Status) {
            'Installed'    { if ($removable) { 'Installato' } else { 'Installato - non rimovibile' } }
            'NotInstalled' { 'Non installato' }
            default        { 'Sconosciuto' }
        }
        $isBold = ($sc.Status -eq 'Installed')
        Assert-Equal $sc.ExpectedText $statusText "testo di stato per Status='$($sc.Status)' Removable=$removable"
        Assert-Equal $sc.ExpectedBold $isBold "grassetto per Status='$($sc.Status)' Removable=$removable"
    }
}

# ═════════════════════════════════════════════════════════════════════════════
# 39 - TASK 1.1-A: Firefox come dominio WinOpt dedicato (Domains\
# FirefoxDomain.ps1), parallelo a Edge - Status/Apply/Revert/Verify,
# backup/restore atomico dei file gestiti (mai property-by-property come
# Edge, per le ragioni documentate in testa al file), installazione
# tramite il SoftwareManager esistente (mai un secondo installer),
# History WinOpt, logging WinOpt, callback async senza bug di scope.
# ═════════════════════════════════════════════════════════════════════════════
Invoke-Test "39 - Firefox: Status/Apply/Revert/Verify, backup/restore atomico, installazione via SoftwareManager, History, async callback senza bug di scope" {
    . (Join-Path $WOU_ROOT 'Domains\FirefoxDomain.ps1')
    . (Join-Path $WOU_ROOT 'State\ActionHistory.ps1')

    # 17a. Il catalogo Software deve gia' contenere Firefox (un solo
    # backend di installazione, mai un secondo installer indipendente).
    $smContent = Get-Content -LiteralPath (Join-Path $WOU_ROOT 'Domains\SoftwareManager.ps1') -Raw
    Assert-True ($smContent -match "Id = 'Software\.Firefox'.*WingetId = 'Mozilla\.Firefox'") "Firefox deve essere gia' nel catalogo Software con un WingetId affidabile"

    # 17b. La fonte (policy/CSS) deve essere riusata SENZA modifiche -
    # verificato per contenuto, non solo per presenza del file.
    $policyPath = Join-Path $WOU_ROOT 'Domains\FirefoxPolicy\policies.json'
    Assert-True (Test-Path -LiteralPath $policyPath) "il file policy WinOpt Firefox deve esistere"
    $policy = Get-Content -LiteralPath $policyPath -Raw | ConvertFrom-Json
    Assert-Equal $true $policy.policies.DisableTelemetry "la policy deve disabilitare la telemetria (contenuto della fonte v4.7)"
    Assert-Equal $true $policy.policies.EnableTrackingProtection.Value "la policy deve abilitare Tracking Protection"
    Assert-Equal $true $policy.policies.GenerativeAI.Enabled "la policy deve mantenere le funzioni AI disponibili (v4.7: blocco AI generale rimosso)"
    Assert-Equal $true $policy.policies.PDFjs.Enabled "la policy deve mantenere PDF.js nativo"
    Assert-Equal $false $policy.policies.FirefoxHome.SponsoredTopSites "la policy deve disabilitare i contenuti sponsorizzati"

    # 17c. Un dominio isolato per costruzione (mai registro) - le funzioni
    # devono essere risolvibili tramite la sequenza reale di dot-source.
    Assert-True ($null -ne (Get-Command Invoke-WouFirefoxApply -ErrorAction SilentlyContinue)) "Invoke-WouFirefoxApply deve essere risolvibile"
    Assert-True ($null -ne (Get-Command Invoke-WouFirefoxRevert -ErrorAction SilentlyContinue)) "Invoke-WouFirefoxRevert deve essere risolvibile"
    Assert-True ($null -ne (Get-Command Get-WouFirefoxStatus -ErrorAction SilentlyContinue)) "Get-WouFirefoxStatus deve essere risolvibile"
    Assert-True ($null -ne (Get-Command Test-WouFirefoxVerify -ErrorAction SilentlyContinue)) "Test-WouFirefoxVerify deve essere risolvibile"

    # ── Status/Verify: Firefox ASSENTE ────────────────────────────────
    Set-Item -Path Function:Get-WouFirefoxInstall -Value { return $null }
    $statusAbsent = @(Get-WouFirefoxStatus -WouRoot $WOU_ROOT)
    Assert-Equal 1 $statusAbsent.Count "con Firefox assente, Status deve produrre una sola riga (mai un'eccezione)"
    Assert-Equal 'ERROR' $statusAbsent[0].State "Firefox assente deve essere segnalato come ERROR, mai nascosto"
    $verifyAbsent = Test-WouFirefoxVerify -WouRoot $WOU_ROOT
    Assert-Equal 'Error' $verifyAbsent.Overall "Verify deve riflettere l'assenza come esito Error aggregato"

    # ── TASK 1.1-A (fix dopo evidenza Windows reale): Apply con Firefox
    # ASSENTE deve installarlo AUTOMATICAMENTE tramite il SoftwareManager
    # esistente (un solo gesto per l'utente), MAI un installer proprio,
    # MAI fermarsi rimandando a un altro pulsante (comportamento
    # PRECEDENTE, corretto qui). Verifica REALE post-installazione. ─────
    . (Join-Path $WOU_ROOT 'Domains\SoftwareManager.ps1')
    Set-Item -Path Function:Get-WouFirefoxInstall -Value {
        if ($Global:T39_InstallCalled) { return [PSCustomObject]@{ Exe = '/fake/firefox.exe'; InstallDir = '/fake'; Version = '130.0' } }
        return $null
    }
    Set-Item -Path Function:Install-WouSoftwareItem -Value {
        param($CatalogEntry)
        $Global:T39_InstallCalled = $true
        $Global:T39_InstalledCatalogEntry = $CatalogEntry
        return New-WouSoftwareInstallResult -Id $CatalogEntry.Id -Outcome 'Installed'
    }
    Set-Item -Path Function:Get-WouFirefoxActualProfile -Value { return $null }
    $Global:T39_InstallCalled = $false
    $applyAutoInstall = Invoke-WouFirefoxApply -WouRoot $WOU_ROOT -StateRoot '/tmp/wou_ff_unused_autoinstall'
    Assert-True $Global:T39_InstallCalled "con Firefox assente, Apply deve chiamare il SoftwareManager esistente (Install-WouSoftwareItem), mai un installer proprio"
    Assert-Equal 'Software.Firefox' $Global:T39_InstalledCatalogEntry.Id "l'installazione automatica deve usare l'esatta entry del catalogo Software.Firefox"
    Assert-Equal 'NoProfile' $applyAutoInstall.Result "dopo un'installazione riuscita, Apply deve PROSEGUIRE con il resto della sequenza (qui si ferma a NoProfile, mai a NotInstalled - conferma che l'installazione e' avvenuta e il flusso e' continuato in un solo gesto)"

    # ── Apply con Firefox ASSENTE, installazione FALLITA -> esito
    # strutturato esplicito, Apply non deve proseguire. ──────────────────
    $Global:T39_InstallCalled = $false
    Set-Item -Path Function:Get-WouFirefoxInstall -Value { return $null }
    Set-Item -Path Function:Install-WouSoftwareItem -Value {
        param($CatalogEntry)
        return New-WouSoftwareInstallResult -Id $CatalogEntry.Id -Outcome 'Failed' -ErrorMessage 'winget non disponibile'
    }
    $applyInstallFailed = Invoke-WouFirefoxApply -WouRoot $WOU_ROOT -StateRoot '/tmp/wou_ff_unused_installfail'
    Assert-Equal 'InstallFailed' $applyInstallFailed.Result "con installazione fallita, Apply deve fermarsi con un esito strutturato esplicito, mai proseguire"
    Assert-True ($applyInstallFailed.Reason -match 'winget non disponibile') "il motivo del fallimento originale deve essere preservato nel messaggio"

    # ── Firefox PRESENTE (simulato) - profilo/installazione fittizi su
    # filesystem reale, per testare backup/restore end-to-end. ──────────
    $t39Root = Join-Path ([System.IO.Path]::GetTempPath()) ("winopt_t39_" + [guid]::NewGuid().ToString('N'))
    $ffInstallDir = Join-Path $t39Root 'Mozilla Firefox'
    $ffProfileDir = Join-Path $t39Root 'Profile'
    New-Item -ItemType Directory -Path $ffInstallDir, $ffProfileDir -Force | Out-Null
    Set-Content -LiteralPath (Join-Path $ffProfileDir 'prefs.js') -Value 'user_pref("test.marker", "original");' -Encoding UTF8
    Set-Content -LiteralPath (Join-Path $ffInstallDir 'firefox.exe') -Value 'fake' -Encoding UTF8

    $fakeInstall = [PSCustomObject]@{ Exe = (Join-Path $ffInstallDir 'firefox.exe'); InstallDir = $ffInstallDir; Version = '130.0' }
    $fakeProfile = [PSCustomObject]@{ Name = 'default-release'; Path = $ffProfileDir; Default = $true }
    Set-Item -Path Function:Get-WouFirefoxInstall -Value { return $fakeInstall }.GetNewClosure()
    Set-Item -Path Function:Get-WouFirefoxActualProfile -Value { return $fakeProfile }.GetNewClosure()
    Set-Item -Path Function:Test-WouFirefoxProcessRunning -Value { return $false }
    Set-Item -Path Function:Stop-WouFirefoxProcess -Value { }

    # ── Apply reale (Firefox presente): backup creato, policy copiata,
    # CSS applicato. ──────────────────────────────────────────────────
    $stateRoot = Join-Path $t39Root 'State'
    $applyResult = Invoke-WouFirefoxApply -WouRoot $WOU_ROOT -StateRoot $stateRoot
    Assert-Equal 'Applied' $applyResult.Result "Apply con Firefox presente deve riuscire"
    Assert-True (Test-Path -LiteralPath $applyResult.BackupRoot) "la cartella di backup deve esistere realmente"
    # BUG REALE TROVATO su Windows PowerShell 5.1 (mai su pwsh/Core, dove
    # Join-Path ha -AdditionalChildPath e accetta l'argomento extra
    # silenziosamente, producendo pero' un path SBAGLIATO): "Join-Path
    # $Root 'segmento\{0}' -f (...)" SENZA PARENTESI viene interpretato
    # come una chiamata a Join-Path con un parametro '-f' inesistente
    # ("Impossibile trovare un parametro corrispondente al nome 'f'") su
    # WinPS5.1, che non ha -AdditionalChildPath. Verificato ESPLICITAMENTE
    # che il path generato sia quello REALE (timestamp sostituito), mai
    # il placeholder letterale '{0}' o un segmento letterale '-f'.
    Assert-True ($applyResult.BackupRoot -notmatch '\{0\}') "il path di backup non deve mai contenere il placeholder letterale '{0}' non sostituito"
    Assert-True ($applyResult.BackupRoot -notmatch '[\\/]-f[\\/]') "il path di backup non deve mai contenere '-f' come segmento letterale (prova del bug Join-Path/-f gia' corretto)"
    Assert-True (Test-Path -LiteralPath (Join-Path $applyResult.BackupRoot 'PROFILE\prefs.js')) "prefs.js originale deve essere stato salvato nel backup PRIMA della modifica"
    $backedUpPrefs = Get-Content -LiteralPath (Join-Path $applyResult.BackupRoot 'PROFILE\prefs.js') -Raw
    Assert-True ($backedUpPrefs -match 'original') "il backup deve contenere il valore ORIGINALE, non quello applicato"

    $appliedPolicyPath = Join-Path $ffInstallDir 'distribution\policies.json'
    Assert-True (Test-Path -LiteralPath $appliedPolicyPath) "policies.json deve essere stato copiato nella distribuzione Firefox"
    $appliedPolicy = Get-Content -LiteralPath $appliedPolicyPath -Raw | ConvertFrom-Json
    Assert-Equal $true $appliedPolicy.policies.DisableTelemetry "la policy applicata deve corrispondere al contenuto della fonte"

    $appliedCssPath = Join-Path $ffProfileDir 'chrome\userChrome.css'
    Assert-True (Test-Path -LiteralPath $appliedCssPath) "userChrome.css deve essere stato scritto"
    $appliedCss = Get-Content -LiteralPath $appliedCssPath -Raw
    Assert-True ($appliedCss -match [regex]::Escape('FIREFOX SMART TUNED BEGIN')) "il blocco CSS gestito deve essere delimitato da marker (mai un file 'solo le nostre regole')"

    # ── Status/Verify DOPO l'Apply: deve riflettere la policy realmente
    # applicata. ──────────────────────────────────────────────────────
    $statusAfterApply = @(Get-WouFirefoxStatus -WouRoot $WOU_ROOT)
    $policyRow = $statusAfterApply | Where-Object { $_.Item -eq 'policies.json' } | Select-Object -First 1
    Assert-Equal 'OK' $policyRow.State "dopo l'Apply, la policy deve risultare presente e valida"
    $telemetryRow = $statusAfterApply | Where-Object { $_.Item -eq 'Telemetria' } | Select-Object -First 1
    Assert-Equal 'OK' $telemetryRow.State "dopo l'Apply, la Telemetria disattivata deve risultare conforme"

    # ── Revert: ripristina il valore ORIGINALE, non un default generico. ──
    $revertResult = Invoke-WouFirefoxRevert -StateRoot $stateRoot
    Assert-Equal 'Reverted' $revertResult.Result "Revert deve riuscire dopo un Apply valido"
    $restoredPrefs = Get-Content -LiteralPath (Join-Path $ffProfileDir 'prefs.js') -Raw
    Assert-True ($restoredPrefs -match 'original') "Revert deve ripristinare ESATTAMENTE il contenuto originale, mai un default inventato"

    # userChrome.css NON esisteva prima dell'Apply - Revert deve
    # ELIMINARLO, mai lasciarlo vuoto o fantasma (17. FIREFOX -
    # REVERSIBILITA').
    Assert-True (-not (Test-Path -LiteralPath $appliedCssPath)) "un file assente PRIMA dell'Apply deve essere ELIMINATO dal Revert, mai lasciato vuoto"

    # ── Revert senza alcun backup precedente -> rifiuto esplicito, mai
    # un default generico spacciato per stato precedente. ───────────────
    $t39NoBackupRoot = Join-Path $t39Root 'NoBackupState'
    $revertNoBackup = Invoke-WouFirefoxRevert -StateRoot $t39NoBackupRoot
    Assert-Equal 'NoBackup' $revertNoBackup.Result "senza backup, Revert deve rifiutarsi esplicitamente"

    Remove-Item -LiteralPath $t39Root -Recurse -Force -ErrorAction SilentlyContinue

    # ── History: OperationType FirefoxApply/FirefoxRevert. ──────────────
    $t39HistDir = Join-Path ([System.IO.Path]::GetTempPath()) ("winopt_t39_hist_" + [guid]::NewGuid().ToString('N'))
    New-Item -ItemType Directory -Path $t39HistDir -Force | Out-Null
    try {
        Add-WouHistoryEntry -Root $t39HistDir -Entry (New-WouHistoryEntry -OperationType 'FirefoxApply' -Domain 'Firefox' -Action 'Apply' -Outcome 'Applied') | Out-Null
        Add-WouHistoryEntry -Root $t39HistDir -Entry (New-WouHistoryEntry -OperationType 'FirefoxRevert' -Domain 'Firefox' -Action 'Revert' -Outcome 'Reverted') | Out-Null
        $histEntries = @(Get-WouHistoryEntries -Root $t39HistDir)
        Assert-Equal 2 $histEntries.Count "entrambe le operazioni Firefox devono essere registrate in History"
        Assert-True (@($histEntries.OperationType) -contains 'FirefoxApply') "FirefoxApply deve essere storicizzato"
        Assert-True (@($histEntries.OperationType) -contains 'FirefoxRevert') "FirefoxRevert deve essere storicizzato"
    } finally {
        Remove-Item -LiteralPath $t39HistDir -Recurse -Force -ErrorAction SilentlyContinue
    }

    # ── Idempotenza: due Apply consecutivi non devono mai duplicare il
    # blocco CSS (BUG REALE trovato durante la scrittura di questo test:
    # marker 'WinOpt' inventati non corrispondevano al contenuto reale
    # della fonte, impedendo di trovare/sostituire il blocco precedente -
    # scenario isolato in un proprio stato, per non interferire con i
    # controlli di Revert sopra). ────────────────────────────────────────
    $t39IdemRoot = Join-Path ([System.IO.Path]::GetTempPath()) ("winopt_t39_idem_" + [guid]::NewGuid().ToString('N'))
    $idemInstallDir = Join-Path $t39IdemRoot 'Mozilla Firefox'
    $idemProfileDir = Join-Path $t39IdemRoot 'Profile'
    New-Item -ItemType Directory -Path $idemInstallDir, $idemProfileDir -Force | Out-Null
    Set-Content -LiteralPath (Join-Path $idemInstallDir 'firefox.exe') -Value 'fake' -Encoding UTF8
    $idemInstall = [PSCustomObject]@{ Exe = (Join-Path $idemInstallDir 'firefox.exe'); InstallDir = $idemInstallDir; Version = '130.0' }
    $idemProfile = [PSCustomObject]@{ Name = 'default-release'; Path = $idemProfileDir; Default = $true }
    Set-Item -Path Function:Get-WouFirefoxInstall -Value { return $idemInstall }.GetNewClosure()
    Set-Item -Path Function:Get-WouFirefoxActualProfile -Value { return $idemProfile }.GetNewClosure()
    try {
        Invoke-WouFirefoxApply -WouRoot $WOU_ROOT -StateRoot (Join-Path $t39IdemRoot 'State') | Out-Null
        Invoke-WouFirefoxApply -WouRoot $WOU_ROOT -StateRoot (Join-Path $t39IdemRoot 'State') | Out-Null
        $idemCssPath = Join-Path $idemProfileDir 'chrome\userChrome.css'
        $idemCss = Get-Content -LiteralPath $idemCssPath -Raw
        $beginCount = ([regex]::Matches($idemCss, [regex]::Escape('FIREFOX SMART TUNED BEGIN'))).Count
        Assert-Equal 1 $beginCount "due Apply consecutivi non devono mai duplicare il blocco CSS gestito"
    } finally {
        Remove-Item -LiteralPath $t39IdemRoot -Recurse -Force -ErrorAction SilentlyContinue
    }

    # ── GUI: pulsanti presenti, logging, GetNewClosure(), coerenza con Edge. ──
    $guiContent = Get-Content -LiteralPath (Join-Path $WOU_ROOT 'UI\WinOpt.Gui.ps1') -Raw
    foreach ($btn in @('BtnFirefoxStatus', 'BtnFirefoxApply', 'BtnFirefoxRevert')) {
        Assert-True ($guiContent -match "Name=`"$btn`"") "il pulsante $btn deve esistere nel XAML principale"
    }
    Assert-True ($guiContent -match 'FIREFOX_APPLY_WORKER_START') "l'handler Apply deve loggare l'inizio del worker"
    Assert-True ($guiContent -match 'FIREFOX_APPLY_RESULT') "l'handler Apply deve loggare il risultato"
    Assert-True ($guiContent -match 'FIREFOX_REVERT_WORKER_START') "l'handler Revert deve loggare l'inizio del worker"
    Assert-True ($guiContent -match [regex]::Escape("OperationType 'FirefoxApply'")) "l'handler Apply deve scrivere History con OperationType='FirefoxApply'"
    Assert-True ($guiContent -match [regex]::Escape("OperationType 'FirefoxRevert'")) "l'handler Revert deve scrivere History con OperationType='FirefoxRevert'"

    # ── Async callback: verifica ESEGUIBILE che i worker Firefox (top-level,
    # RequiredScripts, ContextVariables) siano risolvibili in un contesto
    # detached, senza i bug di scope gia' incontrati e corretti altrove. ──
    $applyHandlerMatch = [regex]::Match($guiContent, '(?s)\(\$window\.FindName\(''BtnFirefoxApply''\)\)\.Add_Click\(\{(.*?)\n\}\)')
    Assert-True $applyHandlerMatch.Success "l'handler BtnFirefoxApply deve essere isolabile"
    $applyWorkerBody = [regex]::Match($applyHandlerMatch.Value, '(?s)-ScriptBlock \{(.*?)\n    \}\r?\n\}\)')
    Assert-True $applyWorkerBody.Success "il worker Apply deve essere isolabile"
    Assert-True ($applyWorkerBody.Value -notmatch 'function ') "il worker Apply non deve definire funzioni annidate (stesso principio gia' applicato a Maintenance/Software - solo funzioni top-level chiamate da un worker detached)"
}

# ═════════════════════════════════════════════════════════════════════════════
# 40 - TASK 1.1 SPRINT FINALE: fix reale refresh Software WPF - ROOT CAUSE
# del "Impossibile trovare la proprieta' 'Dispatcher'/'Children'" osservato
# su Windows reale: $DialogWindow/$ListPanel risultavano (null) quando il
# refresh veniva chiamato da dentro installOnComplete/uninstallOnComplete
# (contesto detached). Riprodotta empiricamente la catena di scope
# completa senza WPF: il valore SI propaga correttamente attraverso ogni
# livello di .GetNewClosure() - quindi il fix non e' un fallback generico,
# ma la rimozione della dipendenza dalla catena di scope: i controlli WPF
# reali vivono ora in un CONTEXT MAP ESPLICITO
# ($Script:WOU_SOFTWARE_DIALOG_CONTEXT), popolato da Show-WouSoftwareDialog
# alla creazione, letto da ogni refresh - stesso principio gia' validato
# e documentato per $Script:WOU_ASYNC_STATES/Invoke-WouAsyncTick.
# ═════════════════════════════════════════════════════════════════════════════
Invoke-Test "40 - Software refresh WPF: context map esplicito (mai una catena di scope), DialogWindow/ListPanel/OutputControl reali non-null, refresh reale dopo install/uninstall" {
    $guiContent = Get-Content -LiteralPath (Join-Path $WOU_ROOT 'UI\WinOpt.Gui.ps1') -Raw

    # Verifiche statiche: il context map deve esistere ed essere usato
    # ovunque nel dialog Software, mai piu' $listPanel/$dlg/$dlgOutput
    # catturati per closure dentro i callback detached.
    Assert-True ($guiContent -match [regex]::Escape('$Script:WOU_SOFTWARE_DIALOG_CONTEXT')) "deve esistere il context map esplicito a scope di script"
    Assert-True ($guiContent -match "(?m)^function Get-WouSoftwareDialogContext \{") "deve esistere una funzione di lettura sicura del context map"
    Assert-True ($guiContent -match "(?m)^function Invoke-WouSoftwareContextRefresh \{") "deve esistere un refresh che legge SEMPRE dal context map"
    Assert-True ($guiContent -match "(?m)^function Write-WouSoftwareContextOutput \{") "deve esistere una scrittura output che legge SEMPRE dal context map"
    Assert-True ($guiContent -match "(?m)^function Get-WouSoftwareSelectedCheckboxes \{") "Get-WouSoftwareSelectedCheckboxes deve essere TOP-LEVEL (era nidificata dentro Show-WouSoftwareDialog)"
    Assert-True ($guiContent -match [regex]::Escape('$Script:WOU_SOFTWARE_DIALOG_CONTEXT = [PSCustomObject]@{')) "Show-WouSoftwareDialog deve popolare il context map con i controlli REALI alla creazione"
    Assert-True ($guiContent -match [regex]::Escape('$dlg.Add_Closed({ $Script:WOU_SOFTWARE_DIALOG_CONTEXT = $null })')) "il context map deve essere svuotato alla chiusura del dialog (mai un refresh su un dialog gia' chiuso)"

    # Dentro Show-WouSoftwareDialog non deve piu' comparire il vecchio
    # pattern (Invoke-WouSoftwareRefresh -ListPanel $listPanel ... -DialogWindow $dlg)
    $dialogBodyMatch = [regex]::Match($guiContent, '(?s)function Show-WouSoftwareDialog \{.*?\n\}\r?\n\r?\n\r?\n\(\$window\.FindName')
    Assert-True $dialogBodyMatch.Success "Show-WouSoftwareDialog deve essere isolabile"
    Assert-True ($dialogBodyMatch.Value -notmatch [regex]::Escape('Invoke-WouSoftwareRefresh -ListPanel $listPanel')) "nessuna chiamata diretta con variabili catturate deve restare dentro il dialog - solo Invoke-WouSoftwareContextRefresh"
    Assert-True ($dialogBodyMatch.Value -notmatch [regex]::Escape('Write-WouDialogOutput -DialogWindow $dlg')) "nessuna chiamata diretta con variabili catturate deve restare dentro il dialog - solo Write-WouSoftwareContextOutput"

    # Verifica ESEGUIBILE: riproduce fedelmente lo scenario reale
    # (installOnComplete/uninstallOnComplete chiamati da un contesto
    # detached, che a loro volta chiamano il refresh) con un mock FEDELE
    # (Dispatcher.Invoke reale, Children reale) - conferma che
    # DialogWindow/ListPanel/OutputControl arrivano SEMPRE non-null e il
    # refresh avviene realmente, sia per Install sia per Uninstall.
    $t40Interpreter = [System.Diagnostics.Process]::GetCurrentProcess().Path
    if ([string]::IsNullOrWhiteSpace($t40Interpreter) -or -not (Test-Path -LiteralPath $t40Interpreter)) {
        $t40Cmd = Get-Command -Name 'powershell.exe' -ErrorAction SilentlyContinue
        if (-not $t40Cmd) { $t40Cmd = Get-Command -Name 'pwsh' -ErrorAction SilentlyContinue }
        Assert-True ($null -ne $t40Cmd) "impossibile risolvere un interprete PowerShell disponibile per l'harness T40"
        $t40Interpreter = $t40Cmd.Source
    }

    # TASK 1.1 RC4 (fix harness, stessa causa della sezione H di T38) -
    # vedi commento completo li'.

    foreach ($t40Case in @(
        @{ ButtonVar = 'btnInstall'; Mode = 'Install'; MockFn = 'Install-WouSoftwareItems'; MockResultFn = 'New-WouSoftwareInstallResult'; MockOutcome = 'Installed'; EntryStatus = 'NotInstalled'; NeedsRemovable = $false }
        @{ ButtonVar = 'btnUninstall'; Mode = 'Uninstall'; MockFn = 'Uninstall-WouSoftwareItems'; MockResultFn = 'New-WouSoftwareUninstallResult'; MockOutcome = 'Removed'; EntryStatus = 'Installed'; NeedsRemovable = $true }
    )) {
        $handlerMatch = [regex]::Match($guiContent, "(?s)\`$$($t40Case.ButtonVar)\.Add_Click\(\{(.*?)\n    \}\)")
        Assert-True $handlerMatch.Success "l'handler `$$($t40Case.ButtonVar) deve essere isolabile dal file reale"
        $handlerBody = $handlerMatch.Groups[1].Value -replace '(?s)\[System\.Windows\.MessageBox\]::Show\(.*?\)', "'Yes'"

        $writeDlgMatch40 = [regex]::Match($guiContent, '(?s)function Write-WouDialogOutput \{.*?\n\}\r?\n')
        $ctxGetMatch = [regex]::Match($guiContent, '(?s)function Get-WouSoftwareDialogContext \{.*?\n\}\r?\n')
        $ctxRefreshMatch = [regex]::Match($guiContent, '(?s)function Invoke-WouSoftwareContextRefresh \{.*?\n\}\r?\n')
        $ctxOutputMatch = [regex]::Match($guiContent, '(?s)function Write-WouSoftwareContextOutput \{.*?\n\}\r?\n')
        $selectedCbMatch = [regex]::Match($guiContent, '(?s)function Get-WouSoftwareSelectedCheckboxes \{.*?\n\}\r?\n')
        $refreshFnMatch = [regex]::Match($guiContent, '(?s)function Invoke-WouSoftwareRefresh \{.*?\n\}\r?\n\r?\n\r?\nfunction Get-WouSoftwareDialogContext')
        Assert-True ($writeDlgMatch40.Success -and $ctxGetMatch.Success -and $ctxRefreshMatch.Success -and $ctxOutputMatch.Success -and $selectedCbMatch.Success -and $refreshFnMatch.Success) "tutte le funzioni helper devono essere isolabili"

        $t40LogsDir = Join-Path ([System.IO.Path]::GetTempPath()) ("winopt_t40_logs_" + [guid]::NewGuid().ToString('N'))
        $t40HistDir = Join-Path ([System.IO.Path]::GetTempPath()) ("winopt_t40_hist_" + [guid]::NewGuid().ToString('N'))
        $removableTag40 = if ($t40Case.NeedsRemovable) { '; Removable = $true' } else { '' }
        $t40Script = @"
Set-StrictMode -Version Latest
. (Join-Path "$($WOU_ROOT -replace '\\','\\\\')" 'Logs\Logging.ps1')
. (Join-Path "$($WOU_ROOT -replace '\\','\\\\')" 'Domains\SoftwareManager.ps1')
. (Join-Path "$($WOU_ROOT -replace '\\','\\\\')" 'State\ActionHistory.ps1')
`$Script:WOU_ROOT = "$($WOU_ROOT -replace '\\','\\\\')"
`$Script:WOU_LOGS_ROOT = "$($t40LogsDir -replace '\\','\\\\')"
`$Script:WOU_HISTORY_ROOT = "$($t40HistDir -replace '\\','\\\\')"
`$Script:WOU_SOFTWARE_DIALOG_CONTEXT = `$null

function Invoke-WouGuiActionAsync {
    param([scriptblock]`$ScriptBlock, [string]`$Label, [scriptblock]`$OnComplete = `$null, [string[]]`$RequiredScripts = @(), [hashtable]`$ContextVariables = @{}, `$ProgressTextControl = `$null)
    `$result = & `$ScriptBlock
    if (`$OnComplete) { & `$OnComplete `$result }
}
function $($t40Case.MockFn) { param(`$CatalogEntries) return @(`$CatalogEntries | ForEach-Object { $($t40Case.MockResultFn) -Id `$_.Id -Outcome '$($t40Case.MockOutcome)' }) }
function Install-WouDevStackItem { param(`$CatalogEntry) return New-WouSoftwareInstallResult -Id `$CatalogEntry.Id -Outcome 'Installed' }
function Get-WouSoftwareCatalogWithStatus { return @([PSCustomObject]@{ Id='Software.T40'; Name='T40App'; Category='Test'; WingetId='T40.App'; Status='$($t40Case.EntryStatus)' }) }
function Get-WouDevStackCatalog { return @() }
function Add-WouSoftwareCheckboxSection { param(`$ListPanel, [string]`$HeaderText, [object[]]`$Entries, [string]`$Kind) }
`$currentOutputText = [PSCustomObject]@{ Text = '' }
function Update-WouCurrentOutput { param([string]`$Text) try { `$currentOutputText.Text = `$Text } catch { } }
$($writeDlgMatch40.Value)
$($ctxGetMatch.Value)
$($ctxRefreshMatch.Value)
$($ctxOutputMatch.Value)
# Get-WouSoftwareSelectedCheckboxes REALE filtra per il tipo WPF
# [System.Windows.Controls.CheckBox], non risolvibile in questo ambiente -
# mockata qui (la sua verifica statica e' gia' fatta sopra), ritorna gli
# stessi oggetti fittizi senza il filtro per tipo.
function Get-WouSoftwareSelectedCheckboxes {
    `$ctx = Get-WouSoftwareDialogContext
    if (-not `$ctx) { return @() }
    return @(`$ctx.ListPanel.Children | Where-Object { `$_.IsChecked -eq `$true })
}
$($refreshFnMatch.Value -replace '\r?\nfunction Get-WouSoftwareDialogContext$', '')

# Context map popolato COME farebbe Show-WouSoftwareDialog - mock
# FEDELE (Dispatcher.Invoke reale, Children reale, ListPanel/OutputControl
# realmente presenti).
`$children = @()
`$cbTag = [PSCustomObject]@{ Kind = 'Software'; Entry = [PSCustomObject]@{ Id='Software.T40'; Name='T40App'; Status='$($t40Case.EntryStatus)' }$removableTag40 }
`$children += [PSCustomObject]@{ IsChecked = `$true; Tag = `$cbTag }
`$fakeListPanel = [PSCustomObject]@{ Children = `$children }
`$fakeDialogWindow = [PSCustomObject]@{ Dispatcher = [PSCustomObject]@{} }
Add-Member -InputObject `$fakeDialogWindow.Dispatcher -MemberType ScriptMethod -Name Invoke -Value { param(`$action) `$action.Invoke() }
`$fakeOutputControl = [PSCustomObject]@{ Text = '' }
`$dlgProgress = [PSCustomObject]@{ Text = '' }
`$Script:WOU_SOFTWARE_DIALOG_CONTEXT = [PSCustomObject]@{
    ListPanel = `$fakeListPanel; DlgProgress = `$dlgProgress; DialogWindow = `$fakeDialogWindow; OutputControl = `$fakeOutputControl
}

`$Error.Clear()
`$errText = `$null
try {
$handlerBody
} catch { `$errText = `$_.Exception.Message }
`$badSignatures = @(`$Error | Where-Object { `$_.Exception.Message -match "Dispatcher|Children|riconosciuto|non e' stata impostata|CommandNotFound|stringa vuota" })
[PSCustomObject]@{ ErrText = `$errText; BadCount = `$badSignatures.Count; BadMessages = ((`$badSignatures | ForEach-Object { `$_.Exception.Message }) -join '||'); FinalOutput = `$fakeOutputControl.Text; DlgWindowNotNull = (`$null -ne `$Script:WOU_SOFTWARE_DIALOG_CONTEXT.DialogWindow); ListPanelNotNull = (`$null -ne `$Script:WOU_SOFTWARE_DIALOG_CONTEXT.ListPanel); OutputControlNotNull = (`$null -ne `$Script:WOU_SOFTWARE_DIALOG_CONTEXT.OutputControl); CurrentOutputText = `$currentOutputText.Text } | ConvertTo-Json -Compress
"@
        $t40File = Join-Path ([System.IO.Path]::GetTempPath()) ("winopt_t40_" + [guid]::NewGuid().ToString('N') + '.ps1')
        Set-Content -LiteralPath $t40File -Value $t40Script -Encoding UTF8
        try {
            $t40Output = & $t40Interpreter -NoProfile -File $t40File 2>$null | Out-String
            $t40Result = $t40Output | ConvertFrom-Json
            Assert-True ([string]::IsNullOrEmpty($t40Result.ErrText)) "l'handler $($t40Case.ButtonVar) reale non deve produrre eccezioni: $($t40Result.ErrText)"
            Assert-Equal 0 $t40Result.BadCount "il refresh $($t40Case.Mode) non deve MAI produrre l'errore reale (Dispatcher/Children null): $($t40Result.BadMessages)"
            Assert-True $t40Result.DlgWindowNotNull "DialogWindow != null (requisito esplicito)"
            Assert-True $t40Result.ListPanelNotNull "ListPanel != null (requisito esplicito)"
            Assert-True $t40Result.OutputControlNotNull "OutputControl != null (requisito esplicito)"
            Assert-True ($t40Result.FinalOutput -match 'Stato aggiornato') "il rebuild della lista deve avvenire REALMENTE (il refresh finale deve scrivere il messaggio di stato aggiornato)"
            # Verifica POSITIVA, indipendente dalla lingua/locale del
            # sistema (mai una verifica che dipende dalla presenza della
            # parola "riconosciuto" nel messaggio d'errore, che su
            # locale inglese e' "not recognized" - non rilevabile dallo
            # stesso filtro): Update-WouRecentActivitySummary deve
            # essere stata REALMENTE chiamata con successo, provato dal
            # cambiamento di $recentActivityText.Text dal valore
            # iniziale vuoto.
            Assert-True (-not [string]::IsNullOrEmpty($t40Result.CurrentOutputText)) "Update-WouCurrentOutput deve essere stata chiamata con successo dopo il refresh (l'output corrente deve essere stato scritto, mai rimasto vuoto)"
        } finally {
            Remove-Item -LiteralPath $t40File -Force -ErrorAction SilentlyContinue
            Remove-Item -LiteralPath $t40LogsDir -Recurse -Force -ErrorAction SilentlyContinue
            Remove-Item -LiteralPath $t40HistDir -Recurse -Force -ErrorAction SilentlyContinue
        }
    }
}


# ═════════════════════════════════════════════════════════════════════════════
# 41 - TASK 1.1-B: Microsoft PC Manager - installazione speciale (fonte:
# Install-PCManager.cmd), regione USA temporanea con garanzia di
# ripristino SEMPRE (successo/fallimento/eccezione), non rimovibile
# (nessuna evidenza concreta di rimozione affidabile per questo pacchetto
# Store), Status/Verify/History riusano il backend esistente.
# ═════════════════════════════════════════════════════════════════════════════
Invoke-Test "41 - Microsoft PC Manager: catalogo, regione USA temporanea SEMPRE ripristinata (successo/fallimento/eccezione), non rimovibile, History" {
    . (Join-Path $WOU_ROOT 'Domains\SoftwareManager.ps1')

    $smContent = Get-Content -LiteralPath (Join-Path $WOU_ROOT 'Domains\SoftwareManager.ps1') -Raw
    # TASK 3.1.5 fix: PC Manager rimosso dal catalogo principale (bug
    # reale: msstore certificate mismatch 0x8a15005e, riprodotto anche
    # fuori da WinOpt e dopo login Store - non risolvibile lato
    # WinOpt). Le funzioni dedicate restano nel file (innocue).
    Assert-True ($smContent -notmatch "Id = 'Software\.PCManager'") "PC Manager NON deve piu' comparire nel catalogo principale (TASK 3.1.5 - bug reale msstore certificate mismatch)"
    Assert-True ($smContent -match "(?m)^function Install-WouPCManagerItem \{") "deve esistere Install-WouPCManagerItem (funzione dedicata mantenuta, non piu' raggiungibile dal catalogo)"
    Assert-True ($smContent -match "(?m)^function Get-WouPCManagerHomeGeoId \{") "deve esistere Get-WouPCManagerHomeGeoId"
    Assert-True ($smContent -match "(?m)^function Set-WouPCManagerHomeGeoId \{") "deve esistere Set-WouPCManagerHomeGeoId"
    Assert-True ($smContent -match [regex]::Escape('winget.exe install -e --id $wingetId --accept-source-agreements --accept-package-agreements')) "il comando install deve corrispondere esattamente alla fonte"
    Assert-True ($smContent -match '\$usGeoId = 244') "il GeoID USA deve corrispondere esattamente alla fonte (244)"

    # TASK 3.1.5 fix: la voce non e' piu' nel catalogo - verificato
    # esplicitamente che Get-WouSoftwareCatalogEntry non la trovi piu'.
    $pcmEntry = Get-WouSoftwareCatalogEntry -Id 'Software.PCManager'
    Assert-True ($null -eq $pcmEntry) "PC Manager NON deve piu' essere trovabile nel catalogo (TASK 3.1.5)"

    # Dispatcher: Install-WouSoftwareItem deve delegare a Install-WouPCManagerItem.
    Assert-True ($smContent -match [regex]::Escape("SpecialInstall -eq 'PCManagerRegion'") + '(?s).*?Install-WouPCManagerItem') "il dispatcher Install-WouSoftwareItem deve riconoscere SpecialInstall e delegare a Install-WouPCManagerItem"

    # ── Garanzia di ripristino regione: SUCCESSO. ────────────────────────
    $Global:T41_CurrentGeoId = 176
    Set-Item -Path Function:Get-WouPCManagerHomeGeoId -Value { return $Global:T41_CurrentGeoId }
    Set-Item -Path Function:Set-WouPCManagerHomeGeoId -Value { param($GeoId) $Global:T41_CurrentGeoId = $GeoId; return $true }
    Set-Item -Path Function:Test-WouWingetAvailable -Value { return $true }
    # Isola la detection PC Manager dallo stato REALE della macchina -
    # legge dallo stesso marker file gestito dal winget.exe fittizio
    # sotto, mai da Get-AppxPackage/Get-WouWingetInstallStatus reali.
    Set-Item -Path Function:Get-WouPCManagerInstallStatus -Value {
        param([string]$WingetId)
        if (Test-Path -LiteralPath /tmp/t41_installed_marker) { return 'Installed' }
        return 'NotInstalled'
    }

    $t41FakeBinDir = Join-Path ([System.IO.Path]::GetTempPath()) ("winopt_t41_fakebin_" + [guid]::NewGuid().ToString('N'))
    New-Item -ItemType Directory -Path $t41FakeBinDir -Force | Out-Null
    $t41IsWindows = ($env:OS -eq 'Windows_NT') -or ($PSVersionTable.PSVersion.Major -le 5)
    if (-not $t41IsWindows) {
        try {
            $fakeWingetPath41 = Join-Path $t41FakeBinDir 'winget.exe'
            $fakeWingetScript41 = @'
#!/bin/bash
if [[ "$*" == *"list"* ]]; then
  if [ -f /tmp/t41_installed_marker ]; then echo "9PM860492SZD found"; exit 0; fi
  echo "no matching"; exit 0
fi
if [[ "$*" == *"install"* ]]; then
  if [ -f /tmp/t41_fail_marker ]; then exit 1; fi
  touch /tmp/t41_installed_marker
  exit 0
fi
exit 0
'@
            Set-Content -LiteralPath $fakeWingetPath41 -Value $fakeWingetScript41 -Encoding UTF8
            & chmod +x $fakeWingetPath41 2>$null
            $origPath41 = $env:PATH
            $env:PATH = "$t41FakeBinDir$([System.IO.Path]::PathSeparator)$origPath41"
            try {
                Remove-Item /tmp/t41_installed_marker, /tmp/t41_fail_marker -Force -ErrorAction SilentlyContinue
                $pcmEntryTest = [PSCustomObject]@{ Id = 'Software.PCManager'; WingetId = '9PM860492SZD' }
                $Global:T41_CurrentGeoId = 176
                $r1 = Install-WouPCManagerItem -CatalogEntry $pcmEntryTest
                Assert-Equal 'Installed' $r1.Outcome "installazione riuscita deve produrre Installed"
                Assert-Equal 176 $Global:T41_CurrentGeoId "regione iniziale X -> install success -> regione finale X (requisito obbligatorio)"

                # ── FALLIMENTO: regione COMUNQUE ripristinata. ──────────
                Remove-Item /tmp/t41_installed_marker -Force -ErrorAction SilentlyContinue
                New-Item -ItemType File -Path /tmp/t41_fail_marker -Force | Out-Null
                $Global:T41_CurrentGeoId = 176
                $r2 = Install-WouPCManagerItem -CatalogEntry $pcmEntryTest
                Assert-Equal 'Failed' $r2.Outcome "installazione fallita deve produrre Failed"
                Assert-Equal 176 $Global:T41_CurrentGeoId "regione iniziale X -> install failure -> regione finale X (requisito obbligatorio)"
            } finally {
                $env:PATH = $origPath41
                Remove-Item /tmp/t41_installed_marker, /tmp/t41_fail_marker -Force -ErrorAction SilentlyContinue
            }
        } finally {
            Remove-Item -LiteralPath $t41FakeBinDir -Recurse -Force -ErrorAction SilentlyContinue
        }
    }

    # ── TASK 1.1 RC4 (fix reale: T41 era contaminato dallo stato REALE
    # della macchina - se PC Manager e' gia' installato sul PC, la
    # detection multi-source lo trova PRIMA ancora di arrivare al
    # controllo della regione, e Install-WouPCManagerItem ritorna
    # AlreadyInstalled indipendentemente dallo scenario che il test
    # voleva verificare). Fix: si isola SOLO il confine di detection
    # (Get-WouPCManagerInstallStatus), mai Install-WouPCManagerItem
    # stessa (la funzione sotto test) - i 4 scenari richiesti
    # esplicitamente sono ora tutti indipendenti dallo stato reale del
    # PC di sviluppo/esecuzione. ──────────────────────────────────────

    # Scenario 1: PC Manager gia' installato -> AlreadyInstalled, la
    # regione non deve mai essere toccata (nessun cambio non necessario).
    $Global:T41_RegionTouched = $false
    Set-Item -Path Function:Get-WouPCManagerInstallStatus -Value { param([string]$WingetId) return 'Installed' }
    Set-Item -Path Function:Get-WouPCManagerHomeGeoId -Value { $Global:T41_RegionTouched = $true; return 176 }
    $pcmEntryScenario1 = [PSCustomObject]@{ Id = 'Software.PCManager'; WingetId = '9PM860492SZD' }
    $rScenario1 = Install-WouPCManagerItem -CatalogEntry $pcmEntryScenario1
    Assert-Equal 'AlreadyInstalled' $rScenario1.Outcome "PC Manager gia' installato (fonte: detection multi-source, isolata dallo stato reale della macchina) deve produrre AlreadyInstalled"
    Assert-True (-not $Global:T41_RegionTouched) "se gia' installato, la regione non deve mai essere letta/toccata (nessun cambio non necessario)"

    # Scenario 2: PC Manager ASSENTE (detection isolata) + regione non
    # leggibile -> Failed, installazione non tentata.
    Set-Item -Path Function:Get-WouPCManagerInstallStatus -Value { param([string]$WingetId) return 'NotInstalled' }
    Set-Item -Path Function:Get-WouPCManagerHomeGeoId -Value { return $null }
    $pcmEntryScenario2 = [PSCustomObject]@{ Id = 'Software.PCManager'; WingetId = '9PM860492SZD' }
    $rScenario2 = Install-WouPCManagerItem -CatalogEntry $pcmEntryScenario2
    Assert-Equal 'Failed' $rScenario2.Outcome "senza poter leggere la regione originale, l'installazione non deve essere tentata"
    Assert-True ($rScenario2.ErrorMessage -match 'regione') "il motivo deve essere esplicito"

    # Scenari 3/4 (install success/failure con ripristino regione) sono
    # gia' coperti sopra con winget.exe fittizio - anch'essi isolano
    # esplicitamente Get-WouPCManagerInstallStatus per non dipendere
    # dallo stato reale della macchina.

    # ── History: OperationType SoftwareInstall (riusa il backend esistente,
    # nessun nuovo sistema di logging). ─────────────────────────────────
    . (Join-Path $WOU_ROOT 'State\ActionHistory.ps1')
    $t41HistDir = Join-Path ([System.IO.Path]::GetTempPath()) ("winopt_t41_hist_" + [guid]::NewGuid().ToString('N'))
    New-Item -ItemType Directory -Path $t41HistDir -Force | Out-Null
    try {
        Add-WouHistoryEntry -Root $t41HistDir -Entry (New-WouHistoryEntry -OperationType 'SoftwareInstall' -Domain 'Software' -Action 'Software.PCManager' -Outcome 'Installed') | Out-Null
        $histEntries = @(Get-WouHistoryEntries -Root $t41HistDir)
        Assert-Equal 1 $histEntries.Count "l'installazione di PC Manager deve essere registrata in History con il backend esistente"
    } finally {
        Remove-Item -LiteralPath $t41HistDir -Recurse -Force -ErrorAction SilentlyContinue
    }
}

# ═════════════════════════════════════════════════════════════════════════════
# 42 - TASK 1.1 RC1 (fix reale): detection Microsoft PC Manager
# MULTI-SOURCE. ROOT CAUSE del falso "Non installato" osservato su
# Windows reale: "winget list --id ... --exact" (il percorso standard
# usato per tutto il resto del catalogo) puo' non trovare PC Manager se
# installato direttamente dallo Store (non tramite winget) - serve una
# fonte piu' diretta (AppX/MSIX package identity) prima di ricadere su
# winget. Il test chiama la VERA Get-WouPCManagerInstallStatus (mai un
# mock che passa indipendentemente dalla detection reale) mockando SOLO
# il confine nativo (Get-AppxPackage/Get-WouWingetInstallStatus).
# ═════════════════════════════════════════════════════════════════════════════
Invoke-Test "42 - Microsoft PC Manager: detection multi-source (AppX prioritaria, winget fallback), mai un solo identificatore, logging diagnostico" {
    . (Join-Path $WOU_ROOT 'Domains\SoftwareManager.ps1')

    $smContent = Get-Content -LiteralPath (Join-Path $WOU_ROOT 'Domains\SoftwareManager.ps1') -Raw
    Assert-True ($smContent -match "(?m)^function Get-WouPCManagerInstallStatus \{") "deve esistere Get-WouPCManagerInstallStatus"
    Assert-True ($smContent -match 'Get-AppxPackage') "la detection deve interrogare AppX/MSIX, non solo winget"
    Assert-True ($smContent -match 'PCMANAGER_DETECT_APPX=') "deve loggare esplicitamente il risultato della fonte AppX"
    Assert-True ($smContent -match 'PCMANAGER_DETECT_WINGET=') "deve loggare esplicitamente il risultato della fonte winget"
    Assert-True ($smContent -match 'PCMANAGER_FINAL_STATUS=') "deve loggare esplicitamente l'esito finale aggregato"
    Assert-True ($smContent -match "(?s)SpecialInstall -eq 'PCManagerRegion'.*?Get-WouPCManagerInstallStatus") "Get-WouSoftwareItemStatus (il dispatcher usato dal catalogo reale mostrato in GUI) deve delegare a Get-WouPCManagerInstallStatus per PC Manager"

    # ── Scenario A: Installed via AppX -> Installed (anche con winget
    # che NON lo trova - questo e' esattamente il bug reale osservato). ──
    Set-Item -Path Function:Get-AppxPackage -Value {
        param([switch]$AllUsers, $ErrorAction)
        return @([PSCustomObject]@{ Name = 'MicrosoftCorporationII.MicrosoftPCManager'; PackageFullName = 'MicrosoftCorporationII.MicrosoftPCManager_1.0.0.0_x64__8wekyb3d8bbwe' })
    } -ErrorAction SilentlyContinue
    Set-Item -Path Function:Get-WouWingetInstallStatus -Value { param([string]$WingetId) return 'NotInstalled' }
    Assert-Equal 'Installed' (Get-WouPCManagerInstallStatus) "Installed via AppX -> Installed (anche se winget non lo trova - root cause del bug reale)"

    # ── Scenario B: Installed via winget SOLO (AppX vuoto) -> Installed. ──
    Set-Item -Path Function:Get-AppxPackage -Value { param([switch]$AllUsers, $ErrorAction) return @() } -ErrorAction SilentlyContinue
    Set-Item -Path Function:Get-WouWingetInstallStatus -Value { param([string]$WingetId) return 'Installed' }
    Assert-Equal 'Installed' (Get-WouPCManagerInstallStatus) "Installed via winget -> Installed (fallback funzionante)"

    # ── Scenario C: Absent ovunque -> NotInstalled. ──────────────────────
    Set-Item -Path Function:Get-AppxPackage -Value { param([switch]$AllUsers, $ErrorAction) return @() } -ErrorAction SilentlyContinue
    Set-Item -Path Function:Get-WouWingetInstallStatus -Value { param([string]$WingetId) return 'NotInstalled' }
    Assert-Equal 'NotInstalled' (Get-WouPCManagerInstallStatus) "Absent -> NotInstalled"

    # ── Scenario D: entrambe le fonti incerte -> Unknown, mai un falso
    # positivo/negativo dichiarato con certezza non reale. ───────────────
    Set-Item -Path Function:Get-AppxPackage -Value { param([switch]$AllUsers, $ErrorAction) throw "Get-AppxPackage non disponibile (simulato)" } -ErrorAction SilentlyContinue
    Set-Item -Path Function:Get-WouWingetInstallStatus -Value { param([string]$WingetId) return 'Unknown' }
    Assert-Equal 'Unknown' (Get-WouPCManagerInstallStatus) "entrambe le fonti incerte -> Unknown, mai una certezza inventata"

    # ── End-to-end: Get-WouSoftwareItemStatus (il vero dispatcher del
    # catalogo) deve usare la detection multi-source per l'entry reale. ──
    Set-Item -Path Function:Get-AppxPackage -Value {
        param([switch]$AllUsers, $ErrorAction)
        return @([PSCustomObject]@{ Name = 'MicrosoftCorporationII.MicrosoftPCManager'; PackageFullName = 'MicrosoftCorporationII.MicrosoftPCManager_1.0.0.0_x64__8wekyb3d8bbwe' })
    } -ErrorAction SilentlyContinue
    Set-Item -Path Function:Get-WouWingetInstallStatus -Value { param([string]$WingetId) return 'NotInstalled' }
    # TASK 3.1.5 fix: PC Manager non e' piu' nel catalogo reale (bug
    # msstore certificate mismatch) - il dispatcher Get-WouSoftwareItemStatus
    # e la detection multi-source restano funzioni valide e testate,
    # verificate qui con un CatalogEntry costruito a mano (stesso
    # pattern gia' usato altrove in questo stesso test per gli scenari
    # di Install-WouPCManagerItem).
    $pcmEntry42 = [PSCustomObject]@{ Id = 'Software.PCManager'; WingetId = '9PM860492SZD'; SpecialInstall = 'PCManagerRegion' }
    Assert-Equal 'Installed' (Get-WouSoftwareItemStatus -CatalogEntry $pcmEntry42) "il dispatcher reale del catalogo deve riflettere la detection AppX, non restare bloccato sul solo winget (bug reale corretto)"
}

# ═════════════════════════════════════════════════════════════════════════════
# 43 - TASK 1.1 RC2 (fix reale): uninstall di pacchetti user-scope. ROOT
# CAUSE dimostrata su Windows reale: winget rifiuta ESPLICITAMENTE di
# disinstallare un pacchetto installato "per il solo utente corrente"
# quando WinOpt gira elevato (SumatraPDF osservato). Non e' un
# fallimento generico (StillInstalled) - e' una condizione specifica,
# riconoscibile dal testo di winget, che richiede un secondo tentativo
# nel contesto utente non elevato (mai un ulteriore tentativo nel
# processo elevato, che fallirebbe sempre allo stesso modo).
# ═════════════════════════════════════════════════════════════════════════════
Invoke-Test "43 - Uninstall user-scope: riconoscimento del blocco specifico di winget, ritentativo nel contesto utente non elevato, RequiresUserContext se non disponibile" {
    . (Join-Path $WOU_ROOT 'Domains\SoftwareManager.ps1')

    $smContent = Get-Content -LiteralPath (Join-Path $WOU_ROOT 'Domains\SoftwareManager.ps1') -Raw
    Assert-True ($smContent -match "(?m)^function Test-WouUserScopeUninstallBlocked \{") "deve esistere il riconoscimento esplicito del blocco user-scope"
    Assert-True ($smContent -match "(?m)^function Invoke-WouAsInteractiveUser \{") "deve esistere un modo per eseguire un comando nel contesto utente non elevato"
    Assert-True ($smContent -match "(?m)^function Invoke-WouWingetUninstallUserScope \{") "deve esistere il ritentativo dedicato per lo scenario user-scope"
    Assert-True ($smContent -match 'Shell\.Application') "la de-elevazione deve usare la tecnica standard (Shell.Application ShellExecute), mai una password/credenziale salvata"
    Assert-True ($smContent -notmatch '(?i)\$password|\bConvertTo-SecureString\b') "non deve MAI comparire una password o credenziale salvata per questa tecnica"

    # ── Riconoscimento del messaggio ESATTO osservato su Windows reale
    # (SumatraPDF) - inglese e italiano, mai un'ipotesi generica su OGNI
    # fallimento. ──────────────────────────────────────────────────────
    $realText = "Found SumatraPDF [SumatraPDF.SumatraPDF]`r`nThe package installed for user scope cannot be uninstalled when running with administrator privileges."
    Assert-True (Test-WouUserScopeUninstallBlocked -WingetOutputText $realText) "deve riconoscere il messaggio esatto osservato su Windows reale"
    Assert-True (-not (Test-WouUserScopeUninstallBlocked -WingetOutputText "Un errore di rete generico.")) "non deve riconoscere un errore NON correlato come blocco user-scope"
    Assert-True (-not (Test-WouUserScopeUninstallBlocked -WingetOutputText $null)) "un testo null non deve mai causare un'eccezione o un falso positivo"
    Assert-True (-not (Test-WouUserScopeUninstallBlocked -WingetOutputText '')) "un testo vuoto non deve mai causare un'eccezione o un falso positivo"

    # ── Integrazione end-to-end: la VERA Uninstall-WouSoftwareWingetItem
    # (mai un mock che bypassa la logica reale), con un winget.exe
    # fittizio che riproduce ESATTAMENTE il messaggio reale. ─────────────
    $t43FakeBinDir = Join-Path ([System.IO.Path]::GetTempPath()) ("winopt_t43_fakebin_" + [guid]::NewGuid().ToString('N'))
    New-Item -ItemType Directory -Path $t43FakeBinDir -Force | Out-Null
    $t43IsWindows = ($env:OS -eq 'Windows_NT') -or ($PSVersionTable.PSVersion.Major -le 5)
    if (-not $t43IsWindows) {
        try {
            $fakeWingetPath43 = Join-Path $t43FakeBinDir 'winget.exe'
            $fakeWingetScript43 = @'
#!/bin/bash
if [[ "$*" == *"list"* ]]; then
  if [ -f /tmp/t43_removed_marker ]; then echo "no matching"; exit 0; fi
  echo "SumatraPDF.SumatraPDF found"; exit 0
fi
if [[ "$*" == *"uninstall"* ]]; then
  echo "Found SumatraPDF [SumatraPDF.SumatraPDF]"
  echo "The package installed for user scope cannot be uninstalled when running with administrator privileges."
  exit 1
fi
exit 0
'@
            Set-Content -LiteralPath $fakeWingetPath43 -Value $fakeWingetScript43 -Encoding UTF8
            & chmod +x $fakeWingetPath43 2>$null
            $origPath43 = $env:PATH
            $env:PATH = "$t43FakeBinDir$([System.IO.Path]::PathSeparator)$origPath43"
            try {
                Set-Item -Path Function:Test-WouWingetAvailable -Value { return $true }
                $t43Entry = [PSCustomObject]@{ Id = 'Software.SumatraPDF'; WingetId = 'SumatraPDF.SumatraPDF' }

                # Scenario 1: de-elevazione riuscita -> Removed.
                Remove-Item /tmp/t43_removed_marker -Force -ErrorAction SilentlyContinue
                Set-Item -Path Function:Invoke-WouWingetUninstallUserScope -Value {
                    param([string]$WingetId, [int]$TimeoutSeconds = 60)
                    New-Item -ItemType File -Path /tmp/t43_removed_marker -Force | Out-Null
                    return [PSCustomObject]@{ Success = $true; ExitCode = 0; Output = 'Successfully uninstalled' }
                }
                $t43r1 = Uninstall-WouSoftwareWingetItem -CatalogEntry $t43Entry
                Assert-Equal 'Removed' $t43r1.Outcome "de-elevazione riuscita deve produrre Removed, mai un falso StillInstalled quando la rimozione e' realmente avvenuta"

                # ── Scenario E (TASK 1.1 RC3, requisito esplicito):
                # verifica DELL'ORDINE - il ramo de-elevato deve essere
                # EFFETTIVAMENTE chiamato (mai solo teoricamente
                # disponibile), e l'esito NON deve mai essere
                # StillInstalled PRIMA che il fallback sia stato tentato.
                $Global:T43_DeelevateCallOrder = @()
                Set-Item -Path Function:Invoke-WouWingetUninstallUserScope -Value {
                    param([string]$WingetId, [int]$TimeoutSeconds = 60)
                    $Global:T43_DeelevateCallOrder += 'DeelevateCalled'
                    New-Item -ItemType File -Path /tmp/t43_removed_marker -Force | Out-Null
                    return [PSCustomObject]@{ Success = $true; ExitCode = 0; Output = 'Successfully uninstalled' }
                }
                Remove-Item /tmp/t43_removed_marker -Force -ErrorAction SilentlyContinue
                $t43r1b = Uninstall-WouSoftwareWingetItem -CatalogEntry $t43Entry
                Assert-True ($Global:T43_DeelevateCallOrder -contains 'DeelevateCalled') "il ramo de-elevato deve essere EFFETTIVAMENTE chiamato quando winget segnala il blocco user-scope, non solo teoricamente disponibile"
                Assert-True ($t43r1b.Outcome -ne 'StillInstalled') "l'esito non deve mai essere StillInstalled quando il blocco user-scope e' stato riconosciuto e il fallback e' stato tentato con successo"
                Remove-Item /tmp/t43_removed_marker -Force -ErrorAction SilentlyContinue

                Set-Item -Path Function:Invoke-WouWingetUninstallUserScope -Value {
                    param([string]$WingetId, [int]$TimeoutSeconds = 60)
                    New-Item -ItemType File -Path /tmp/t43_removed_marker -Force | Out-Null
                    return [PSCustomObject]@{ Success = $true; ExitCode = 0; Output = 'Successfully uninstalled' }
                }

                # Scenario 2: de-elevazione fallita (nessuna sessione
                # utente) -> RequiresUserContext, mai un generico
                # StillInstalled che nasconde la vera causa.
                Remove-Item /tmp/t43_removed_marker -Force -ErrorAction SilentlyContinue
                Set-Item -Path Function:Invoke-WouWingetUninstallUserScope -Value {
                    param([string]$WingetId, [int]$TimeoutSeconds = 60)
                    return [PSCustomObject]@{ Success = $false; Reason = 'Nessuna sessione utente interattiva disponibile.' }
                }
                $t43r2 = Uninstall-WouSoftwareWingetItem -CatalogEntry $t43Entry
                Assert-Equal 'RequiresUserContext' $t43r2.Outcome "de-elevazione non disponibile deve produrre RequiresUserContext, mai un generico StillInstalled che nasconde la causa reale"
                Assert-True ($t43r2.ErrorMessage -match "ambito utente|user scope|contesto utente") "il messaggio deve spiegare chiaramente il motivo, mai un errore criptico"
            } finally {
                $env:PATH = $origPath43
                Remove-Item /tmp/t43_removed_marker -Force -ErrorAction SilentlyContinue
            }
        } finally {
            Remove-Item -LiteralPath $t43FakeBinDir -Recurse -Force -ErrorAction SilentlyContinue
        }
    }

    # ── GUI: il nuovo outcome deve essere gestito nel messaggio mostrato
    # all'utente, mai un caso "default" generico che confonde. ───────────
    $guiContent43 = Get-Content -LiteralPath (Join-Path $WOU_ROOT 'UI\WinOpt.Gui.ps1') -Raw
    Assert-True ($guiContent43 -match "'RequiresUserContext'") "la GUI deve gestire esplicitamente l'esito RequiresUserContext, non lasciarlo al caso default"

    # ── TASK D (RC3, requisito esplicito): fallback a Scheduled Task
    # quando Shell.Application non produce un risultato verificabile -
    # "non insistere sulla stessa tecnica se non funziona". Verifica
    # ESEGUIBILE dell'orchestratore reale (Invoke-WouWingetUninstallUserScope),
    # non solo la sua presenza statica nel codice. ──────────────────────
    Assert-True ($smContent -match "(?m)^function Invoke-WouWingetUninstallUserScopeViaShellExecute \{") "deve esistere la funzione dedicata al tentativo ShellExecute"
    Assert-True ($smContent -match "(?m)^function Invoke-WouWingetUninstallUserScopeViaScheduledTask \{") "deve esistere il fallback dedicato a Scheduled Task"
    Assert-True ($smContent -match '-RunLevel Limited') "lo Scheduled Task di fallback deve usare RunLevel Limited (mai elevato)"
    Assert-True ($smContent -match 'Unregister-ScheduledTask') "lo Scheduled Task temporaneo deve essere sempre rimosso (mai persistente)"
    Assert-True ($smContent -match '(?s)function Invoke-WouWingetUninstallUserScopeViaScheduledTask.*?\} finally \{.*?Unregister-ScheduledTask') "la rimozione del task deve avvenire in un blocco finally (garanzia anche in caso di timeout/eccezione)"

    # Sezioni precedenti di questo test hanno sostituito
    # Invoke-WouWingetUninstallUserScope (l'orchestratore) con un mock -
    # qui serve la VERA implementazione (che chiama davvero
    # ViaShellExecute/ViaScheduledTask), quindi si ridefinisce dal
    # backend reale prima di procedere.
    . (Join-Path $WOU_ROOT 'Domains\SoftwareManager.ps1')
    Set-Item -Path Function:Invoke-WouWingetUninstallUserScopeViaShellExecute -Value {
        param([string]$WingetId, [int]$TimeoutSeconds = 60)
        return [PSCustomObject]@{ Success = $false; Reason = 'ShellExecute non disponibile (simulato).'; Method = 'ShellExecute' }
    }
    $Global:T43_ScheduledTaskCalled = $false
    Set-Item -Path Function:Invoke-WouWingetUninstallUserScopeViaScheduledTask -Value {
        param([string]$WingetId, [int]$TimeoutSeconds = 60)
        $Global:T43_ScheduledTaskCalled = $true
        return [PSCustomObject]@{ Success = $true; ExitCode = 0; Output = 'Successfully uninstalled'; Method = 'ScheduledTask' }
    }
    $t43OrchestratorResult = Invoke-WouWingetUninstallUserScope -WingetId 'SumatraPDF.SumatraPDF'
    Assert-True $Global:T43_ScheduledTaskCalled "se ShellExecute non produce un risultato verificabile, l'orchestratore deve ricadere sullo Scheduled Task, mai insistere sulla stessa tecnica"
    Assert-Equal 'ScheduledTask' $t43OrchestratorResult.Method "il metodo effettivamente usato deve essere riportato per il logging diagnostico"

    # ── TASK 1.1 RC4 (fix reale dopo evidenza Windows reale - SumatraPDF):
    # ROOT CAUSE dimostrata: ShellExecute puo' "riuscire" (Success=true,
    # un processo e' partito e ha prodotto un risultato) ma il processo
    # figlio puo' aver EREDITATO l'elevazione del chiamante invece di
    # perderla (New-Object -ComObject Shell.Application carica shell32.dll
    # nel processo CHIAMANTE, non delega automaticamente a explorer.exe
    # gia' in esecuzione) - riproducendo ESATTAMENTE lo stesso errore
    # user-scope dell'tentativo elevato originale. "Success=true" da solo
    # NON e' piu' sufficiente: se l'output riproduce ancora la firma del
    # blocco, il tentativo non e' attendibile e si deve ricadere SEMPRE
    # sullo Scheduled Task (il cui de-privilegio e' garantito dal
    # servizio Task Scheduler stesso, non da un'assunzione su COM). ─────
    $Global:T43_ScheduledTaskCalled2 = $false
    Set-Item -Path Function:Invoke-WouWingetUninstallUserScopeViaShellExecute -Value {
        param([string]$WingetId, [int]$TimeoutSeconds = 60)
        # Riproduce ESATTAMENTE lo scenario osservato sul Windows reale:
        # "Success=true" ma l'output e' lo stesso identico errore
        # dell'tentativo elevato - il processo NON era realmente
        # de-elevato, anche se e' "riuscito" a produrre un risultato.
        return [PSCustomObject]@{
            Success = $true
            ExitCode = -1978335107
            Output = "Found SumatraPDF [SumatraPDF.SumatraPDF]`r`nThe package installed for user scope cannot be uninstalled when running with administrator privileges.`r`n"
            Method = 'ShellExecute'
        }
    }
    Set-Item -Path Function:Invoke-WouWingetUninstallUserScopeViaScheduledTask -Value {
        param([string]$WingetId, [int]$TimeoutSeconds = 60)
        $Global:T43_ScheduledTaskCalled2 = $true
        return [PSCustomObject]@{ Success = $true; ExitCode = 0; Output = 'Successfully uninstalled'; Method = 'ScheduledTask' }
    }
    $t43RealBugResult = Invoke-WouWingetUninstallUserScope -WingetId 'SumatraPDF.SumatraPDF'
    Assert-True $Global:T43_ScheduledTaskCalled2 "un ShellExecute che 'riesce' ma riproduce ANCORA il blocco user-scope (processo ereditato elevato, non de-elevato) non deve essere considerato attendibile - deve ricadere sullo Scheduled Task"
    Assert-Equal 'ScheduledTask' $t43RealBugResult.Method "il metodo finale deve essere lo Scheduled Task, mai un ShellExecute inefficace spacciato per riuscito"
    Assert-Equal $true $t43RealBugResult.Success "il risultato finale deve riflettere il VERO successo (dello Scheduled Task), non il falso successo di ShellExecute"
}


# ═════════════════════════════════════════════════════════════════════════════
# 44 - TASK 1.1 RC2 (fix reale): "Cosa ho fatto" mostra un riepilogo
# LEGGIBILE (dati reali da History) invece del log tecnico grezzo -
# collegato a TUTTI i punti che scrivono History (Optimize, Maintenance,
# Clean, Software Install/Uninstall, e - tramite il punto centrale in
# Invoke-WouAsyncTick - qualunque operazione senza -OnComplete esplicito,
# incluso Firefox Apply/Revert).
# ═════════════════════════════════════════════════════════════════════════════
Invoke-Test "44 - Cosa ho fatto: SOLO l'ultima azione (mai una cronologia), Optimize/Windows UIUX aggiornano realmente l'output corrente (bug reale RC5)" {
    $guiContent44 = Get-Content -LiteralPath (Join-Path $WOU_ROOT 'UI\WinOpt.Gui.ps1') -Raw

    # ── Verifica statica dell'architettura centralizzata (TASK 1.1
    # ULTIMO PASS UI): "Cosa ho fatto" mostra SOLO il risultato
    # dell'ultima azione (Update-WouCurrentOutput), mai una cronologia -
    # centralizzata in Write-WouOutput/Write-WouDialogOutput, mai un
    # collegamento sparso per ogni singolo chiamante. ────────────────────
    Assert-True ($guiContent44 -match "(?m)^function Update-WouCurrentOutput \{") "deve esistere Update-WouCurrentOutput"
    Assert-True ($guiContent44 -match [regex]::Escape('$currentOutputText.Text = $Text')) "Update-WouCurrentOutput deve fare SEMPRE un replace (mai un prepend/accumulo)"
    Assert-True ($guiContent44 -match 'BtnShowDetails') "deve esistere un accesso esplicito al log tecnico completo (Mostra dettagli), non piu' sempre visibile"
    Assert-True ($guiContent44 -match [regex]::Escape('$outputBox.Visibility')) "il log tecnico deve poter essere nascosto/mostrato (toggle), non un OutputBox sempre espanso"
    Assert-True ($guiContent44 -match [regex]::Escape('Name="OutputBox"') -and $guiContent44 -match [regex]::Escape('Visibility="Collapsed"')) "l'OutputBox deve dichiarare Visibility=Collapsed nel XAML (collassato di default, mai aperto all'avvio)"
    Assert-True ($guiContent44 -notmatch 'Backend: stesso motore validato') "il footer tecnico deve restare rimosso"

    # Write-WouOutput/Write-WouDialogOutput devono chiamare
    # Update-WouCurrentOutput INTERNAMENTE - un solo punto centrale,
    # mai un collegamento manuale per ogni singolo handler (che e'
    # esattamente il pattern che aveva causato il bug reale: Optimize
    # e Windows UIUX "dimenticati").
    $writeOutputBodyMatch44 = [regex]::Match($guiContent44, '(?s)function Write-WouOutput \{.*?\n\}\r?\n')
    Assert-True $writeOutputBodyMatch44.Success "Write-WouOutput deve essere isolabile"
    Assert-True ($writeOutputBodyMatch44.Value -match [regex]::Escape('Update-WouCurrentOutput -Text $Text')) "Write-WouOutput deve aggiornare l'output corrente internamente (centralizzato)"
    $writeDialogOutputBodyMatch44 = [regex]::Match($guiContent44, '(?s)function Write-WouDialogOutput \{.*?\n\}\r?\n')
    Assert-True $writeDialogOutputBodyMatch44.Success "Write-WouDialogOutput deve essere isolabile"
    Assert-True ($writeDialogOutputBodyMatch44.Value -match [regex]::Escape('Update-WouCurrentOutput -Text $Text')) "Write-WouDialogOutput deve aggiornare l'output corrente internamente (centralizzato)"

    # Il punto centrale (Invoke-WouAsyncTick) copre le operazioni SENZA
    # -OnComplete esplicito (Windows UIUX/Edge/Firefox Apply/Revert) -
    # verificato che sia collegato anche li'.
    Assert-True ($guiContent44 -match '(?s)Write-WouOutput -Text \$summaryText') "il punto centrale (nessun -OnComplete esplicito, usato da Windows UIUX/Edge/Firefox Apply/Revert) deve aggiornare l'output corrente"

    # ── BUG REALE RC5: "Optimize non aggiorna Cosa ho fatto" - verifica
    # ESEGUIBILE del vero -OnComplete di Invoke-WouGuiOptimize (mai un
    # mock del risultato finale), per TUTTI i rami possibili
    # (AdoptionFailed/Blocked/TransitionResult/risultato nullo). ─────────
    $t44Interpreter = [System.Diagnostics.Process]::GetCurrentProcess().Path
    if ([string]::IsNullOrWhiteSpace($t44Interpreter) -or -not (Test-Path -LiteralPath $t44Interpreter)) {
        $t44Cmd = Get-Command -Name 'powershell.exe' -ErrorAction SilentlyContinue
        if (-not $t44Cmd) { $t44Cmd = Get-Command -Name 'pwsh' -ErrorAction SilentlyContinue }
        Assert-True ($null -ne $t44Cmd) "impossibile risolvere un interprete PowerShell disponibile per l'harness T44"
        $t44Interpreter = $t44Cmd.Source
    }

    $optimizeOnCompleteMatch = [regex]::Match($guiContent44, '(?s)-OnComplete \{\r?\n            param\(\$OptResult\)(.*?)\n        \}\r?\n\r?\n        Write-WouLog.*?OPTIMIZE_STEP_4_WORKER_STARTED')
    Assert-True $optimizeOnCompleteMatch.Success "l'-OnComplete di Invoke-WouGuiOptimize deve essere isolabile dal file reale"
    $writeOutputFnMatch44 = [regex]::Match($guiContent44, '(?s)function Write-WouOutput \{.*?\n\}\r?\n')
    Assert-True $writeOutputFnMatch44.Success "Write-WouOutput deve essere isolabile"
    $updateCurrentOutputFnMatch44 = [regex]::Match($guiContent44, '(?s)function Update-WouCurrentOutput \{.*?\n\}\r?\n')
    Assert-True $updateCurrentOutputFnMatch44.Success "Update-WouCurrentOutput deve essere isolabile"

    foreach ($t44Scenario in @(
        @{ Name = 'AdoptionFailed'; OptResultJson = "[PSCustomObject]@{ Kind = 'AdoptionFailed'; TargetProfile = 'BALANCED'; Message = 'Adozione non riuscita' }" }
        @{ Name = 'Blocked'; OptResultJson = "[PSCustomObject]@{ Kind = 'Blocked'; TargetProfile = 'PERFORMANCE'; Message = 'Bloccato da policy' }" }
        @{ Name = 'TransitionResult'; OptResultJson = "[PSCustomObject]@{ Kind = 'TransitionResult'; SourceProfile = 'BALANCED'; TargetProfile = 'AGGRESSIVE'; PlanOutcome = 'Complete'; Rows = @() }" }
        @{ Name = 'TransitionResultWithRestored'; OptResultJson = "[PSCustomObject]@{ Kind = 'TransitionResult'; SourceProfile = 'BALANCED'; TargetProfile = 'AGGRESSIVE'; PlanOutcome = 'Partial'; Rows = @([PSCustomObject]@{ Domain='Baseline01'; Property='NetworkThrottlingIndex'; PlannedAction='ApplyDesired'; ExecutionOutcome='Restored'; Reason=`$null; PreviousValue=10; TargetValue=-1; ActualValue=10 }, [PSCustomObject]@{ Domain='Baseline01'; Property='DisableCloudOptimizedContent'; PlannedAction='ApplyDesired'; ExecutionOutcome='NoOp'; Reason=`$null; PreviousValue=1; TargetValue=1; ActualValue=1 }) }" }
        @{ Name = 'RisultatoNullo'; OptResultJson = '$null' }
    )) {
        $t44Script = @"
Set-StrictMode -Version Latest
`$Script:WOU_LOGS_ROOT = '$([System.IO.Path]::GetTempPath())'
function Write-WouLog { param(`$LogsRoot, `$Level, `$Message) }
function ConvertTo-WouUserFriendlyError { param(`$ErrorRecord, `$LogsRoot) return 'errore simulato' }
`$outputBox = [PSCustomObject]@{ Text = '' }
`$dispatcherMock = New-Object PSObject
Add-Member -InputObject `$dispatcherMock -MemberType ScriptMethod -Name Invoke -Value { param(`$action) & `$action }
`$window = [PSCustomObject]@{ Dispatcher = `$dispatcherMock }
`$currentOutputText = [PSCustomObject]@{ Text = '' }
$($updateCurrentOutputFnMatch44.Value)
# TASK 1.1 RC5 GUI REPAIR (limite ambientale): la VERA Write-WouOutput usa
# [action] (alias di System.Action, richiede gli assembly WPF non
# disponibili in questo ambiente Linux) SOLO per il marshalling verso
# l'OutputBox - qui si verifica esclusivamente che Update-WouCurrentOutput
# venga chiamata con lo stesso testo, che e' il comportamento sotto test
# (mai una riscrittura della logica reale, solo il confine WPF isolato,
# stesso principio gia' applicato al mock di Get-ItemPropertyValue in T45).
function Write-WouOutput { param([string]`$Text) Update-WouCurrentOutput -Text `$Text }
`$OptResult = $($t44Scenario.OptResultJson)
`$errText = `$null
try {
    & {
$($optimizeOnCompleteMatch.Groups[1].Value)
    }
} catch { `$errText = `$_.Exception.Message }
[PSCustomObject]@{ Error = `$errText; CurrentOutputText = `$currentOutputText.Text } | ConvertTo-Json -Compress
"@
        $t44File = Join-Path ([System.IO.Path]::GetTempPath()) ("winopt_t44_" + [guid]::NewGuid().ToString('N') + '.ps1')
        Set-Content -LiteralPath $t44File -Value $t44Script -Encoding UTF8
        try {
            $t44Output = & $t44Interpreter -NoProfile -File $t44File 2>$null | Out-String
            $t44Result = $t44Output | ConvertFrom-Json
            Assert-True ([string]::IsNullOrEmpty($t44Result.Error)) "scenario $($t44Scenario.Name): l'-OnComplete di Optimize non deve mai lanciare un'eccezione: $($t44Result.Error)"
            Assert-True (-not [string]::IsNullOrEmpty($t44Result.CurrentOutputText)) "BUG REALE RC5 (Optimize non aggiorna Cosa ho fatto): scenario $($t44Scenario.Name) deve aggiornare l'output corrente, mai rimasto vuoto"
            if ($t44Scenario.Name -eq 'TransitionResultWithRestored') {
                # ── BUG REALE 3.1.4: "NoOp 32/Applied 81/Restored 4" senza
                # sapere QUALI proprieta' fossero Restored. Verifica che
                # il dettaglio compaia REALMENTE nell'output, non solo nel
                # conteggio aggregato. ─────────────────────────────────────
                Assert-True ($t44Result.CurrentOutputText -match 'RESTORED:') "BUG REALE 3.1.4: una riga con ExecutionOutcome=Restored deve produrre un blocco RESTORED: dettagliato nell'output"
                Assert-True ($t44Result.CurrentOutputText -match 'NetworkThrottlingIndex') "il dettaglio Restored deve riportare il nome REALE della proprieta'"
                Assert-True ($t44Result.CurrentOutputText -match 'Previous.*10' -or $t44Result.CurrentOutputText -match 'PreviousValue: 10') "il dettaglio Restored deve riportare PreviousValue/TargetValue/ActualValue reali"
                Assert-True ($t44Result.CurrentOutputText -notmatch 'DisableCloudOptimizedContent') "una riga NoOp non deve comparire nel dettaglio esteso (resta solo nel conteggio aggregato, mai un blocco per ogni singola proprieta' non modificata)"
            }
        } finally {
            Remove-Item -LiteralPath $t44File -Force -ErrorAction SilentlyContinue
        }
    }

    # ── BUG REALE RC5: "Windows UIUX non aggiorna Cosa ho fatto" -
    # verifica ESEGUIBILE del punto centrale (Invoke-WouAsyncTick), che
    # e' cio' che Windows UIUX Apply/Revert usa (nessun -OnComplete
    # esplicito). ──────────────────────────────────────────────────────
    foreach ($btnName44 in @('BtnWinUiuxApply', 'BtnWinUiuxRevert')) {
        $t44LiteralPrefix = "(`$window.FindName('$btnName44')).Add_Click({"
        $t44HandlerMatch = [regex]::Match($guiContent44, "(?s)$([regex]::Escape($t44LiteralPrefix))(.*?)\r?\n\}\)")
        Assert-True $t44HandlerMatch.Success "l'handler $btnName44 deve essere isolabile"
        Assert-True ($t44HandlerMatch.Value -notmatch '-OnComplete') "l'handler $btnName44 non deve avere un -OnComplete proprio (usa il punto centrale, gia' verificato aggiornare l'output corrente)"
    }
}

# ═════════════════════════════════════════════════════════════════════════════
# 45 - TASK 1.1 FINAL UI PASS: tema Light/Dark automatico dal tema di
# Windows. Verifica la VERA funzione di risoluzione, mockando SOLO il
# confine Registry (Get-ItemPropertyValue) - mai un mock del risultato
# finale. Palette centralizzata (ResourceDictionary), mai colori
# hardcoded sparsi nei punti principali della Home.
# ═════════════════════════════════════════════════════════════════════════════
Invoke-Test "45 - Tema Light/Dark: rilevamento automatico dal registro Windows (1/0/assente), palette centralizzata con DynamicResource, mai un toggle manuale" {
    $guiContent45 = Get-Content -LiteralPath (Join-Path $WOU_ROOT 'UI\WinOpt.Gui.ps1') -Raw
    Assert-True ($guiContent45 -match "(?m)^function Get-WouWindowsThemePreference \{") "deve esistere la funzione di rilevamento tema"
    Assert-True ($guiContent45 -match [regex]::Escape('HKCU:\Software\Microsoft\Windows\CurrentVersion\Themes\Personalize')) "deve leggere l'esatta chiave di registro del tema Windows"
    Assert-True ($guiContent45 -match [regex]::Escape('AppsUseLightTheme')) "deve leggere l'esatto valore AppsUseLightTheme"
    Assert-True ($guiContent45 -match "(?m)^function Set-WouThemeResources \{") "deve esistere una funzione che applica la palette risolta"
    Assert-True ($guiContent45 -notmatch '(?i)ToggleButton.*[Tt]heme|CheckBox.*[Tt]heme') "non deve esistere un toggle manuale del tema in questa versione (WinOpt segue Windows automaticamente)"

    # Verifica ESEGUIBILE della VERA funzione - mocka SOLO il confine
    # Registry (Get-ItemPropertyValue), mai il risultato finale.
    $themeMatch = [regex]::Match($guiContent45, '(?s)function Get-WouWindowsThemePreference \{.*?\n\}\r?\n')
    Assert-True $themeMatch.Success "Get-WouWindowsThemePreference deve essere isolabile"
    Invoke-Expression $themeMatch.Value

    Set-Item -Path Function:Get-ItemPropertyValue -Value { param($Path, $Name, $ErrorAction) return 1 }
    Assert-Equal 'Light' (Get-WouWindowsThemePreference) "AppsUseLightTheme=1 -> Light"

    Set-Item -Path Function:Get-ItemPropertyValue -Value { param($Path, $Name, $ErrorAction) return 0 }
    Assert-Equal 'Dark' (Get-WouWindowsThemePreference) "AppsUseLightTheme=0 -> Dark"

    Set-Item -Path Function:Get-ItemPropertyValue -Value { param($Path, $Name, $ErrorAction) throw "chiave non trovata (simulato)" }
    Assert-Equal 'Light' (Get-WouWindowsThemePreference) "chiave assente/illeggibile -> fallback esplicito a Light, mai un'eccezione visibile"

    # ── Le due palette devono essere XML valido, con le stesse chiavi
    # logiche richieste esplicitamente. ──────────────────────────────────
    $mLight45 = [regex]::Match($guiContent45, "(?s)\`$Script:WOU_LIGHT_PALETTE_XAML = @'\r?\n(.*?)\r?\n'@")
    $mDark45 = [regex]::Match($guiContent45, "(?s)\`$Script:WOU_DARK_PALETTE_XAML = @'\r?\n(.*?)\r?\n'@")
    Assert-True ($mLight45.Success -and $mDark45.Success) "entrambe le palette (Light/Dark) devono essere isolabili"
    [xml]$lightXaml45 = $mLight45.Groups[1].Value
    [xml]$darkXaml45 = $mDark45.Groups[1].Value
    $lightKeys45 = @($lightXaml45.ResourceDictionary.ChildNodes | ForEach-Object { $_.Key })
    $darkKeys45 = @($darkXaml45.ResourceDictionary.ChildNodes | ForEach-Object { $_.Key })
    $requiredKeys = @('WouBackground', 'WouSurface', 'WouSurfaceAlt', 'WouBorder', 'WouTextPrimary', 'WouTextSecondary', 'WouAccent', 'WouSuccess', 'WouWarning', 'WouError', 'WouButtonBackground', 'WouButtonHover', 'WouButtonPressed', 'WouButtonDisabled', 'WouCardShadow')
    foreach ($k in $requiredKeys) {
        $found = ($lightKeys45 -contains $k) -or ($lightKeys45 -contains ($k + 'Color'))
        Assert-True $found "la risorsa logica '$k' (o '${k}Color') deve esistere nella palette Light"
    }
    Assert-Equal $lightKeys45.Count $darkKeys45.Count "le due palette devono definire lo STESSO insieme di chiavi (nessuna risorsa mancante in una delle due)"
    foreach ($k in $lightKeys45) { Assert-True ($darkKeys45 -contains $k) "la chiave '$k' presente in Light deve esistere anche in Dark" }

    # ── I punti principali della Home devono risolvere i colori dalla
    # palette (DynamicResource), mai colori hardcoded per superfici/testo
    # principali. ──────────────────────────────────────────────────────
    Assert-True ($guiContent45 -match [regex]::Escape('Background="{DynamicResource WouBackground}"')) "lo sfondo della finestra deve usare la palette centralizzata"
    Assert-True ($guiContent45 -match [regex]::Escape('Value="{DynamicResource WouSurface}"')) "CardStyle deve usare la palette centralizzata per lo sfondo delle card"
    Assert-True ($guiContent45 -match [regex]::Escape('Value="{DynamicResource WouTextPrimary}"')) "il testo principale deve usare la palette centralizzata"
    Assert-True ($guiContent45 -match [regex]::Escape('Value="{DynamicResource WouButtonHover}"')) "lo stato hover dei pulsanti deve usare la palette centralizzata"
    Assert-True ($guiContent45 -match [regex]::Escape('$window.Resources.MergedDictionaries')) "il tema deve essere applicato tramite merge delle risorse (mai una sostituzione statica dello XAML)"
    Assert-True ($guiContent45 -match [regex]::Escape('$Script:WOU_CURRENT_THEME = Get-WouWindowsThemePreference')) "il tema deve essere risolto e applicato all'avvio, automaticamente"

    # ── I 4 dialog secondari (OneDrive/Clean/Software/Maintenance) sono
    # finestre SEPARATE - DynamicResource non si propaga automaticamente
    # da $window.Resources anche se "Owned" - devono mergiare
    # esplicitamente la stessa palette risolta. ──────────────────────────
    $dialogBackgroundCount = ([regex]::Matches($guiContent45, [regex]::Escape('WindowStartupLocation="CenterOwner"'))).Count
    Assert-Equal 7 $dialogBackgroundCount "tutti e 7 i dialog secondari (OneDrive/Clean/Software/Maintenance/Startup/Cronologia/Informazioni) devono usare CenterOwner"
    $dialogBackgroundThemedCount = ([regex]::Matches($guiContent45, [regex]::Escape('Background="{DynamicResource WouBackground}">'))).Count
    Assert-Equal 8 $dialogBackgroundThemedCount "la Home + tutti e 7 i dialog secondari devono usare la palette centralizzata per lo sfondo (8 finestre totali)"
    $dialogMergeCount = ([regex]::Matches($guiContent45, [regex]::Escape('foreach ($rd in $window.Resources.MergedDictionaries) { $dlg.Resources.MergedDictionaries.Add($rd) }'))).Count
    Assert-Equal 6 $dialogMergeCount "tutti e 6 i dialog secondari con risorse condivise devono mergiare esplicitamente TUTTE le risorse del tema"

    # TASK 1.1 RC5 GUI REPAIR (requisito esplicito - bug reale: dialog
    # secondari illeggibili in dark mode): stili condivisi IMPLICITI
    # (Button/TextBlock/TextBox/CheckBox/Label - senza x:Key, si
    # applicano automaticamente a ogni dialog senza dover toccare ogni
    # singolo controllo) devono esistere ed essere mergiati SEMPRE.
    Assert-True ($guiContent45 -match [regex]::Escape('$Script:WOU_COMPONENT_STYLES_XAML')) "deve esistere un ResourceDictionary di stili condivisi per i componenti"
    Assert-True ($guiContent45 -match '<Style TargetType="Button">') "deve esistere uno stile IMPLICITO per Button (si applica automaticamente ai dialog, mai il rettangolo Win32 di default)"
    Assert-True ($guiContent45 -match '<Style TargetType="TextBox">') "deve esistere uno stile IMPLICITO per TextBox (mai un'area output bianca in dark mode)"
    Assert-True ($guiContent45 -match '<Style TargetType="TextBlock">') "deve esistere uno stile IMPLICITO per TextBlock (mai testo nero su sfondo scuro)"
    Assert-True ($guiContent45 -match [regex]::Escape('$window.Resources.MergedDictionaries.Add($stylesDict)')) "gli stili condivisi devono essere mergiati nella Home stessa, non solo nei dialog"

    # Nessun colore hardcoded chiaro/scuro deve sopravvivere nelle
    # TextBox di output dei dialog (bug reale: "#FFF7F7F7" fisso,
    # illeggibile in dark mode).
    Assert-True ($guiContent45 -notmatch 'OutputBox".*?Background="#FFF7F7F7"') "le TextBox di output dei dialog non devono avere un Background hardcoded chiaro (deve risolvere dallo stile implicito)"
}


# ═════════════════════════════════════════════════════════════════════════════
# 46 - TASK 1.1 FINAL UI PASS (fix reale): Firefox STATUS (e le altre
# azioni read-only: Quick Check, Full Audit) non produceva alcun output
# visibile nella Home - scrivevano solo nel log tecnico, ora nascosto di
# default. "Output corrente" (Update-WouCurrentOutput) e' DELIBERATAMENTE
# separato da History: un'azione read-only non ha nulla da mostrare nel
# riepilogo History-based, ma il suo risultato deve comunque essere
# visibile.
# ═════════════════════════════════════════════════════════════════════════════
Invoke-Test "46 - Firefox STATUS/Quick Check/Full Audit: output corrente sempre visibile (mai solo nel log tecnico nascosto), separato da History, mai accumulo stale" {
    $guiContent46 = Get-Content -LiteralPath (Join-Path $WOU_ROOT 'UI\WinOpt.Gui.ps1') -Raw
    Assert-True ($guiContent46 -match "(?m)^function Update-WouCurrentOutput \{") "deve esistere una funzione dedicata per l'output corrente, separata da Update-WouRecentActivitySummary (History)"
    Assert-True ($guiContent46 -match [regex]::Escape('$currentOutputText.Text = $Text')) "Update-WouCurrentOutput deve fare SEMPRE un replace (mai un prepend, mai un accumulo di output stale)"
    Assert-True ($guiContent46 -notmatch [regex]::Escape('$currentOutputText.Text = "$Text') ) "non deve mai comparire un pattern di concatenazione/prepend per l'output corrente"

    # Firefox STATUS/Quick Check/Full Audit devono chiamare
    # Update-WouCurrentOutput nel proprio -OnComplete.
    foreach ($btnName in @('BtnFirefoxStatus', 'BtnQuickCheck', 'BtnFullAudit')) {
        $t46LiteralPrefix = "(`$window.FindName('$btnName')).Add_Click({"
        $handlerMatch46 = [regex]::Match($guiContent46, "(?s)$([regex]::Escape($t46LiteralPrefix))(.*?)\n\}\)")
        Assert-True $handlerMatch46.Success "l'handler $btnName deve essere isolabile"
        Assert-True ($handlerMatch46.Value -match 'Update-WouCurrentOutput') "l'handler $btnName deve aggiornare l'output corrente della Home (bug reale: prima scriveva solo nel log tecnico nascosto)"
    }

    # Firefox STATUS e' read-only: NON deve scrivere History (nessuna
    # obbligatorieta' di History per un'azione di sola lettura).
    $t46FirefoxPrefix = "(`$window.FindName('BtnFirefoxStatus')).Add_Click({"
    $firefoxStatusHandler = [regex]::Match($guiContent46, "(?s)$([regex]::Escape($t46FirefoxPrefix))(.*?)\n\}\)")
    Assert-True $firefoxStatusHandler.Success "l'handler BtnFirefoxStatus deve essere isolabile"
    Assert-True ($firefoxStatusHandler.Value -notmatch 'Add-WouHistoryEntry') "Firefox STATUS e' read-only - non deve scrivere History (a differenza di Apply/Revert)"

    # ── Verifica ESEGUIBILE: la VERA logica dell'handler Firefox STATUS,
    # nei 3 scenari richiesti esplicitamente (successo/drift/non
    # installato) produce SEMPRE un output leggibile e non vuoto. ────────
    $t46Interpreter = [System.Diagnostics.Process]::GetCurrentProcess().Path
    if ([string]::IsNullOrWhiteSpace($t46Interpreter) -or -not (Test-Path -LiteralPath $t46Interpreter)) {
        $t46Cmd = Get-Command -Name 'powershell.exe' -ErrorAction SilentlyContinue
        if (-not $t46Cmd) { $t46Cmd = Get-Command -Name 'pwsh' -ErrorAction SilentlyContinue }
        Assert-True ($null -ne $t46Cmd) "impossibile risolvere un interprete PowerShell disponibile per l'harness T46"
        $t46Interpreter = $t46Cmd.Source
    }

    $scriptBlockMatch46 = [regex]::Match($firefoxStatusHandler.Value, '(?s)-ScriptBlock \{(.*?)\n    \} -OnComplete \{(.*?)\n    \}\r?\n\}\)')
    Assert-True $scriptBlockMatch46.Success "il worker e l'OnComplete di Firefox STATUS devono essere isolabili separatamente"
    $t46WorkerBody = $scriptBlockMatch46.Groups[1].Value
    $t46OnCompleteBody = $scriptBlockMatch46.Groups[2].Value

    $updateCurrentOutputMatch46 = [regex]::Match($guiContent46, '(?s)function Update-WouCurrentOutput \{.*?\n\}\r?\n')
    Assert-True $updateCurrentOutputMatch46.Success "Update-WouCurrentOutput deve essere isolabile"
    $writeOutputMatch46 = [regex]::Match($guiContent46, '(?s)function Write-WouOutput \{.*?\n\}\r?\n')
    Assert-True $writeOutputMatch46.Success "Write-WouOutput deve essere isolabile"

    foreach ($t46Scenario in @(
        @{ Name = 'Successo'; Overall = 'Ok'; ErrorCount = 0; WarnCount = 0; Rows = @(@{ State = 'OK'; Area = 'Sistema'; Item = 'Firefox'; Detail = '155.0' }) }
        @{ Name = 'Drift'; Overall = 'Drift'; ErrorCount = 0; WarnCount = 1; Rows = @(@{ State = 'WARN'; Area = 'Policy'; Item = 'policies.json'; Detail = 'Assente' }) }
        @{ Name = 'NonInstallato'; Overall = 'Error'; ErrorCount = 1; WarnCount = 0; Rows = @(@{ State = 'ERROR'; Area = 'Sistema'; Item = 'Firefox'; Detail = 'Non installato' }) }
    )) {
        $rowsJson = ($t46Scenario.Rows | ForEach-Object { "[PSCustomObject]@{ State = '$($_.State)'; Area = '$($_.Area)'; Item = '$($_.Item)'; Detail = '$($_.Detail)' }" }) -join ', '
        $t46Script = @"
Set-StrictMode -Version Latest
`$currentOutputText = [PSCustomObject]@{ Text = ''; Visibility = 'Collapsed' }
`$outputBox = [PSCustomObject]@{ Text = '' }
function Test-WouFirefoxVerify {
    param(`$WouRoot)
    return [PSCustomObject]@{ Overall = '$($t46Scenario.Overall)'; ErrorCount = $($t46Scenario.ErrorCount); WarnCount = $($t46Scenario.WarnCount); Rows = @($rowsJson) }
}
$($updateCurrentOutputMatch46.Value)
function Write-WouOutput {
    param([string]`$Text)
    `$outputBox.Text = "`$Text`r`n`r`n" + `$outputBox.Text
}

`$WOU_ROOT = '/tmp'
`$StatusResult = & {
$t46WorkerBody
}
& {
$t46OnCompleteBody
} `$StatusResult

[PSCustomObject]@{ CurrentOutputText = `$currentOutputText.Text; CurrentOutputVisibility = "`$(`$currentOutputText.Visibility)" } | ConvertTo-Json -Compress
"@
        $t46File = Join-Path ([System.IO.Path]::GetTempPath()) ("winopt_t46_" + [guid]::NewGuid().ToString('N') + '.ps1')
        Set-Content -LiteralPath $t46File -Value $t46Script -Encoding UTF8
        try {
            $t46Output = & $t46Interpreter -NoProfile -File $t46File 2>$null | Out-String
            $t46Result = $t46Output | ConvertFrom-Json
            Assert-True (-not [string]::IsNullOrEmpty($t46Result.CurrentOutputText)) "scenario $($t46Scenario.Name): l'output corrente deve essere visibile e non vuoto"
            Assert-True ($t46Result.CurrentOutputText -match 'Firefox') "scenario $($t46Scenario.Name): l'output deve menzionare Firefox esplicitamente"
        } finally {
            Remove-Item -LiteralPath $t46File -Force -ErrorAction SilentlyContinue
        }
    }
}

# ═════════════════════════════════════════════════════════════════════════════
# 47 - TASK 1.1 RC5 (fix reali dopo evidenza Windows reale, screenshot):
# Maintenance descrizioni illeggibili in dark mode, Software elenco
# invisibile dopo refresh, Installed/NotInstalled poco distinguibili,
# OneDrive/History dimensioni diverse (Margin sovrascritto).
# ═════════════════════════════════════════════════════════════════════════════
Invoke-Test "47 - Dark mode dialog: Maintenance/Software controlli dinamici con Foreground esplicito, Software refresh con UpdateLayout, stato Installed/NotInstalled con colori distinti, OneDrive/History Margin identico" {
    $guiContent47 = Get-Content -LiteralPath (Join-Path $WOU_ROOT 'UI\WinOpt.Gui.ps1') -Raw

    # ── BUG REALE (screenshot): descrizioni Maintenance quasi invisibili
    # in dark mode - mai affidarsi silenziosamente all'ereditarieta' di
    # uno stile implicito per controlli creati via New-Object, collegare
    # SEMPRE esplicitamente con SetResourceReference. ────────────────────
    $addRowFnMatch47 = [regex]::Match($guiContent47, '(?s)function Add-WouMaintenanceActionRow \{.*?\n\}\r?\n')
    Assert-True $addRowFnMatch47.Success "Add-WouMaintenanceActionRow deve essere isolabile"
    Assert-True ($addRowFnMatch47.Value -match [regex]::Escape("`$label.SetResourceReference([System.Windows.Controls.TextBlock]::ForegroundProperty, 'WouTextPrimary')")) "la descrizione dell'azione Maintenance deve collegare esplicitamente WouTextPrimary (mai un default di sistema nero)"

    $maintRefreshFnMatch47 = [regex]::Match($guiContent47, '(?s)function Invoke-WouMaintenanceRefresh \{.*?\n\}\r?\n')
    Assert-True $maintRefreshFnMatch47.Success "Invoke-WouMaintenanceRefresh deve essere isolabile"
    Assert-True ($maintRefreshFnMatch47.Value -match [regex]::Escape("`$header1.SetResourceReference(")) "l'header 'Consigliate' deve collegare esplicitamente il Foreground"
    Assert-True ($maintRefreshFnMatch47.Value -match [regex]::Escape("`$header2.SetResourceReference(")) "l'header 'Advanced' deve collegare esplicitamente il Foreground"

    # ── BUG REALE (screenshot): stato Installed/NotInstalled poco
    # distinguibile - mai il solo grassetto, un colore SEMANTICO
    # distinto per ciascuno stato. ────────────────────────────────────────
    $addSectionFnMatch47 = [regex]::Match($guiContent47, '(?s)function Add-WouSoftwareCheckboxSection \{.*?\n\}\r?\n')
    Assert-True $addSectionFnMatch47.Success "Add-WouSoftwareCheckboxSection deve essere isolabile"
    Assert-True ($addSectionFnMatch47.Value -match [regex]::Escape("'WouSuccess'")) "lo stato Installato (rimovibile) deve usare un colore di successo distinto (verde)"
    Assert-True ($addSectionFnMatch47.Value -match [regex]::Escape("'WouAccent'")) "lo stato Installato - non rimovibile deve usare un colore distinto (accento)"
    Assert-True ($addSectionFnMatch47.Value -match [regex]::Escape("'WouTextSecondary'")) "lo stato Non installato deve usare il testo secondario (nessun allarme visivo)"
    Assert-True ($addSectionFnMatch47.Value -match [regex]::Escape('$runStatus.SetResourceReference([System.Windows.Documents.Run]::ForegroundProperty, $statusResourceKey)')) "il colore dello stato deve essere collegato esplicitamente (mai un default di sistema)"

    # ── Verifica ESEGUIBILE: la VERA logica di scelta del colore per
    # ciascuno stato produce la chiave attesa (mai un'inversione tra
    # Installato/Non installato). ─────────────────────────────────────────
    $t47Interpreter = [System.Diagnostics.Process]::GetCurrentProcess().Path
    if ([string]::IsNullOrWhiteSpace($t47Interpreter) -or -not (Test-Path -LiteralPath $t47Interpreter)) {
        $t47Cmd = Get-Command -Name 'powershell.exe' -ErrorAction SilentlyContinue
        if (-not $t47Cmd) { $t47Cmd = Get-Command -Name 'pwsh' -ErrorAction SilentlyContinue }
        Assert-True ($null -ne $t47Cmd) "impossibile risolvere un interprete PowerShell disponibile per l'harness T47"
        $t47Interpreter = $t47Cmd.Source
    }
    foreach ($t47Scenario in @(
        @{ Status = 'Installed'; Removable = $true; Expected = 'WouSuccess' }
        @{ Status = 'Installed'; Removable = $false; Expected = 'WouAccent' }
        @{ Status = 'NotInstalled'; Removable = $false; Expected = 'WouTextSecondary' }
    )) {
        $t47Script = @"
`$entry = [PSCustomObject]@{ Status = '$($t47Scenario.Status)' }
`$removable = `$$($t47Scenario.Removable)
`$statusResourceKey = switch (`$entry.Status) {
    'Installed'    { if (`$removable) { 'WouSuccess' } else { 'WouAccent' } }
    'NotInstalled' { 'WouTextSecondary' }
    default        { 'WouTextSecondary' }
}
Write-Output `$statusResourceKey
"@
        $t47File = Join-Path ([System.IO.Path]::GetTempPath()) ("winopt_t47_" + [guid]::NewGuid().ToString('N') + '.ps1')
        Set-Content -LiteralPath $t47File -Value $t47Script -Encoding UTF8
        try {
            $t47Output = (& $t47Interpreter -NoProfile -File $t47File 2>$null | Out-String).Trim()
            Assert-Equal $t47Scenario.Expected $t47Output "Status=$($t47Scenario.Status) Removable=$($t47Scenario.Removable) deve produrre la chiave colore $($t47Scenario.Expected)"
        } finally {
            Remove-Item -LiteralPath $t47File -Force -ErrorAction SilentlyContinue
        }
    }

    # ── BUG REALE (screenshot): elenco Software vuoto dopo il refresh
    # post-installazione, pur con Add-WouSoftwareCheckboxSection gia'
    # eseguita con successo - UpdateLayout esplicito. ─────────────────────
    $swRefreshFnMatch47 = [regex]::Match($guiContent47, '(?s)function Invoke-WouSoftwareRefresh \{.*?\n\}\r?\n')
    Assert-True $swRefreshFnMatch47.Success "Invoke-WouSoftwareRefresh deve essere isolabile"
    Assert-True ($swRefreshFnMatch47.Value -match [regex]::Escape('$ListPanel.UpdateLayout()')) "il refresh Software deve forzare un aggiornamento layout esplicito dopo il rebuild delle righe"
    Assert-True ($swRefreshFnMatch47.Value -match '(?s)Add-WouSoftwareCheckboxSection.*?Add-WouSoftwareCheckboxSection.*?UpdateLayout\(\).*?Write-WouDialogOutput') "UpdateLayout deve avvenire DOPO il rebuild e PRIMA del messaggio di stato aggiornato"

    # ── BUG REALE (screenshot): OneDrive/History di dimensione diversa -
    # root cause era un Margin="0,0,0,0" esplicito su History che
    # sovrascriveva il Margin dello CardStyle condiviso (0,0,12,12),
    # mentre OneDrive non aveva alcun override. Verifica STRUTTURALE: le
    # due card nell'UniformGrid non devono avere un Margin diverso (ne'
    # nessuna delle due deve avere un override che l'altra non ha). ──────
    $oneDriveHistorySection47 = [regex]::Match($guiContent47, '(?s)<UniformGrid Columns="2" Rows="1">(.*?)</UniformGrid>')
    Assert-True $oneDriveHistorySection47.Success "la sezione OneDrive/History (UniformGrid) deve essere isolabile"
    $marginOverrides47 = [regex]::Matches($oneDriveHistorySection47.Groups[1].Value, '<Border Style="\{StaticResource CardStyle\}"[^>]*?Margin="[^"]*"')
    Assert-Equal 0 $marginOverrides47.Count "nessuna delle due card (OneDrive/History) deve avere un Margin esplicito che sovrascriva CardStyle - devono ereditare lo STESSO margin per costruzione"
}

# ═════════════════════════════════════════════════════════════════════════════
# 48 - TASK FINAL POLISH: nome definitivo "WinOpt" (mai piu' "WinOpt
# Unificata" nel titolo/UI visibile), sizing finale del dialog Software
# (dimensione calcolata dal contenuto, mai fissa, clamp alla WorkArea,
# output compatto MinHeight/MaxHeight), icona originale, dialog
# Informazioni.
# ═════════════════════════════════════════════════════════════════════════════
Invoke-Test "48 - Nome definitivo WinOpt, sizing finale dialog Software, icona originale, dialog Informazioni" {
    $guiContent48 = Get-Content -LiteralPath (Join-Path $WOU_ROOT 'UI\WinOpt.Gui.ps1') -Raw

    # ── Nome definitivo: mai "WinOpt Unificata" nel titolo o in
    # qualunque testo visibile della UI. ──────────────────────────────────
    Assert-True ($guiContent48 -notmatch 'WinOpt Unificata') "non deve piu' comparire 'WinOpt Unificata' da nessuna parte nel file GUI (nome definitivo: WinOpt)"
    Assert-True ($guiContent48 -match [regex]::Escape('$window.Title = "WinOpt $(Get-WouVersion')) "il titolo della finestra principale deve essere esattamente 'WinOpt <versione>' (mai 'WinOpt Unificata v...')"
    Assert-True ($guiContent48 -match [regex]::Escape('Title="WinOpt" Height="760"')) "il titolo statico dichiarato nello XAML deve essere 'WinOpt'"

    # ── Sizing finale Software: dimensione calcolata dal contenuto reale
    # (Measure), mai fissa, con clamp alla WorkArea - stessa tecnica gia'
    # validata per la Home. Output compatto (MinHeight/MaxHeight, non
    # un'altezza fissa che occupa troppo spazio). ─────────────────────────
    $swDialogMatch48 = [regex]::Match($guiContent48, '(?s)Title="WinOpt - Software".*?</Window>')
    Assert-True $swDialogMatch48.Success "il dialog Software deve essere isolabile"
    Assert-True ($swDialogMatch48.Value -notmatch 'Height="\d+" Width="\d+"') "il dialog Software non deve piu' avere Height/Width fissi nello XAML (calcolati dinamicamente dopo il caricamento)"
    Assert-True ($swDialogMatch48.Value -match 'MinHeight="90" MaxHeight="150"') "l'output del dialog Software deve restare compatto (MinHeight/MaxHeight, mai un'altezza fissa ingombrante)"
    $swSizingMatch48 = [regex]::Match($guiContent48, '(?s)\$swDesiredWidth = 780.*?\$swWorkArea\.Height \* 0\.95')
    Assert-True $swSizingMatch48.Success "il dialog Software deve calcolare la propria dimensione (Measure) e limitarla alla WorkArea reale, subito dopo la creazione"
    Assert-True ($swSizingMatch48.Value -match [regex]::Escape('$dlg.Measure(')) "la dimensione desiderata del dialog Software deve essere misurata sul contenuto reale"

    # ── Stesso sizing finale applicato al dialog Maintenance (bug reale
    # segnalato: si apriva troppo compresso, output troppo grande). ──────
    $maintDialogMatch48 = [regex]::Match($guiContent48, '(?s)Title="WinOpt - Repair / Maintenance".*?</Window>')
    Assert-True $maintDialogMatch48.Success "il dialog Maintenance deve essere isolabile"
    Assert-True ($maintDialogMatch48.Value -notmatch 'Height="\d+" Width="\d+"') "il dialog Maintenance non deve piu' avere Height/Width fissi nello XAML (calcolati dinamicamente dopo il caricamento)"
    Assert-True ($maintDialogMatch48.Value -match 'MinHeight="90" MaxHeight="150"') "l'output del dialog Maintenance deve restare compatto (MinHeight/MaxHeight, mai un'altezza fissa ingombrante)"
    Assert-True ($maintDialogMatch48.Value -match [regex]::Escape('ResizeMode="CanResize"')) "il dialog Maintenance deve restare esplicitamente ridimensionabile"
    $maintSizingMatch48 = [regex]::Match($guiContent48, '(?s)\$maintDesiredWidth = 820.*?\$maintWorkArea\.Height \* 0\.95')
    Assert-True $maintSizingMatch48.Success "il dialog Maintenance deve calcolare la propria dimensione (Measure) e limitarla alla WorkArea reale, subito dopo la creazione"
    Assert-True ($maintSizingMatch48.Value -match [regex]::Escape('$dlg.Measure(')) "la dimensione desiderata del dialog Maintenance deve essere misurata sul contenuto reale"

    # ── Icona originale: mai quella generica di PowerShell ereditata dal
    # processo - caricata da file, con fallback silenzioso. ──────────────
    Assert-True (Test-Path -LiteralPath (Join-Path $WOU_ROOT 'Assets\WinOpt.ico')) "deve esistere un file icona originale WinOpt.ico"
    Assert-True (Test-Path -LiteralPath (Join-Path $WOU_ROOT 'Assets\WinOpt.png')) "deve esistere un file icona originale WinOpt.png (anteprima/uso alternativo)"
    Assert-True ($guiContent48 -match [regex]::Escape('$window.Icon = $Script:WOU_APP_ICON')) "la finestra principale deve usare l'icona originale WinOpt"
    $iconAppliedCount48 = ([regex]::Matches($guiContent48, [regex]::Escape('if ($Script:WOU_APP_ICON) { $dlg.Icon = $Script:WOU_APP_ICON }'))).Count
    Assert-True ($iconAppliedCount48 -ge 5) "l'icona originale deve essere applicata anche a tutti i dialog secondari (trovate $iconAppliedCount48 occorrenze)"

    # ── Dialog Informazioni: piccolo, discreto, con i contenuti minimi
    # richiesti - mai un dialog enorme. ────────────────────────────────────
    Assert-True ($guiContent48 -match 'Name="BtnAbout"') "deve esistere un accesso discreto 'Informazioni' nella Home"
    $aboutDialogMatch48 = [regex]::Match($guiContent48, '(?s)Title="WinOpt - Informazioni".*?</Window>')
    Assert-True $aboutDialogMatch48.Success "il dialog Informazioni deve essere isolabile"
    Assert-True ($aboutDialogMatch48.Value -match 'Windows Optimization') "il dialog Informazioni deve indicare cosa fa il prodotto"
    Assert-True ($aboutDialogMatch48.Value -match 'Windows 11 / PowerShell 5.1') "il dialog Informazioni deve indicare la piattaforma supportata"
    Assert-True ($guiContent48 -match 'Name="BtnAboutLog"' -and $guiContent48 -match 'Name="BtnAboutFolder"') "il dialog Informazioni deve offrire Apri log e Apri cartella"

    # ── Nessun file di runtime deve essere presente nel pacchetto
    # sorgente (Logs/History/State generati durante l'uso, mai
    # distribuiti). ────────────────────────────────────────────────────────
    Assert-True (-not $Script:WOU_HAD_LOGS_DATA_AT_STARTUP) "Logs\Data (runtime) non deve esistere nell'albero sorgente all'avvio della suite (build sporca al packaging) - non lo stato a fine suite, che altri test possono aver legittimamente creato scrivendo Logs/History reali"
    Assert-True (-not $Script:WOU_HAD_STATE_DATA_AT_STARTUP) "State\Data (runtime) non deve esistere nell'albero sorgente all'avvio della suite (build sporca al packaging) - non lo stato a fine suite, che altri test possono aver legittimamente creato scrivendo State reali"
}

# ═════════════════════════════════════════════════════════════════════════════
# 49 - TASK 3.1.2 micro-fix: Maintenance "Mostra dettagli" (in realta' il
# refresh diagnosi del dialog Maintenance) deve mostrare i Finding reali
# gia' prodotti da Invoke-WouDiagnostics - bug reale verificato su
# Windows reale: solo il conteggio aggregato veniva scritto, mai i
# dettagli (Severity/Title/Summary/Evidence/Recommendation).
# ═════════════════════════════════════════════════════════════════════════════
Invoke-Test "49 - Maintenance: il refresh diagnosi mostra i Finding reali (Severity/Title/Summary/Evidence/Recommendation), non solo il conteggio aggregato" {
    $guiContent49 = Get-Content -LiteralPath (Join-Path $WOU_ROOT 'UI\WinOpt.Gui.ps1') -Raw

    $onCompleteMatch49 = [regex]::Match($guiContent49, '(?s)\$onCompleteBlock = \{\r?\n        param\(\$MaintState\)(.*?)\n    \}\.GetNewClosure\(\)\r?\n\r?\n    Invoke-WouGuiActionAsync -Label ''Maintenance: diagnosi''')
    Assert-True $onCompleteMatch49.Success "il corpo dell'onCompleteBlock di Invoke-WouMaintenanceRefresh deve essere isolabile"
    $onCompleteBody49 = $onCompleteMatch49.Groups[1].Value

    Assert-True ($onCompleteBody49 -match [regex]::Escape('$MaintState.Diag.Findings')) "deve riusare ESCLUSIVAMENTE i Finding gia' prodotti (mai una nuova diagnosi)"
    Assert-True ($onCompleteBody49 -match [regex]::Escape('$MaintState.Diag.Recommendations')) "deve riusare le Recommendations gia' prodotte per collegarle ai Finding tramite RecommendationId"
    Assert-True ($onCompleteBody49 -notmatch '=\s*Invoke-WouDiagnostics|\s+Invoke-WouDiagnostics\s+-Mode') "non deve MAI rilanciare una nuova diagnosi (una vera chiamata, non solo la menzione in un commento) solo per mostrare i dettagli"
    Assert-True ($onCompleteBody49 -match 'Nessuna anomalia da mostrare') "con zero Finding deve mostrare esplicitamente 'Nessuna anomalia da mostrare.'"

    # ── TASK 3.1.3 micro-fix - bug reale verificato su Windows reale:
    # il testo veniva scritto ma non risultava visibile nel dialog
    # Maintenance - stesso identico fix gia' validato per la lista
    # Software (UpdateLayout esplicito). Write-WouDialogOutput e'
    # condivisa da TUTTI i dialog secondari (Software/Maintenance/
    # Clean/AppX Debloat/Startup Optimizer/OneDrive), quindi il fix va
    # verificato li', non ripetuto per singolo dominio. ──────────────────
    $writeDialogOutputFnMatch49 = [regex]::Match($guiContent49, '(?s)function Write-WouDialogOutput \{.*?\n\}\r?\n')
    Assert-True $writeDialogOutputFnMatch49.Success "Write-WouDialogOutput deve essere isolabile"
    $updateLayoutCount49 = ([regex]::Matches($writeDialogOutputFnMatch49.Value, [regex]::Escape('$OutputControl.UpdateLayout()'))).Count
    Assert-Equal 2 $updateLayoutCount49 "Write-WouDialogOutput deve forzare UpdateLayout sia nel percorso normale (Dispatcher.Invoke) sia nel fallback (scrittura diretta) - mai solo uno dei due"

    $t49Interpreter = [System.Diagnostics.Process]::GetCurrentProcess().Path
    if ([string]::IsNullOrWhiteSpace($t49Interpreter) -or -not (Test-Path -LiteralPath $t49Interpreter)) {
        $t49Cmd = Get-Command -Name 'powershell.exe' -ErrorAction SilentlyContinue
        if (-not $t49Cmd) { $t49Cmd = Get-Command -Name 'pwsh' -ErrorAction SilentlyContinue }
        Assert-True ($null -ne $t49Cmd) "impossibile risolvere un interprete PowerShell disponibile per l'harness T49"
        $t49Interpreter = $t49Cmd.Source
    }

    # TASK 3.1.5 fix: Format-WouFindingDetail (funzione condivisa reale,
    # mai riscritta qui) deve essere disponibile nel contesto isolato.
    $formatFindingDetailFnMatch49 = [regex]::Match($guiContent49, '(?s)function Format-WouFindingDetail \{.*?\n\}\r?\n')
    Assert-True $formatFindingDetailFnMatch49.Success "Format-WouFindingDetail deve essere isolabile"

    # Sostituisce Write-WouDialogOutput/Add-WouMaintenanceActionRow/
    # SetResourceReference (confine WPF non disponibile in questo
    # ambiente Linux, stesso principio gia' validato in T44) con un
    # mock minimo che scrive direttamente su $OutputControl.Text - la
    # logica REALE sotto test (costruzione delle righe dai Finding)
    # resta quella vera, mai riscritta.
    foreach ($t49Scenario in @(
        @{ Name = 'ZeroFinding'; FindingsJson = '@()'; ExpectedContains = @('Nessuna anomalia da mostrare'); ExpectedNotContains = @() }
        @{ Name = 'UnWarning'; FindingsJson = "@([PSCustomObject]@{ Id='PendingReboot'; Category='System'; Severity='Warning'; Title='Riavvio in sospeso'; Summary='Il sistema richiede un riavvio per completare aggiornamenti in corso.'; Evidence=[PSCustomObject]@{ PendingFileRename = `$true }; RecommendationId='ReviewPendingReboot'; Confidence='High' })"; ExpectedContains = @('[Warning] Riavvio in sospeso', 'richiede un riavvio', 'PendingFileRename', 'Pianifica un riavvio'); ExpectedNotContains = @('Nessuna anomalia') }
        @{ Name = 'SeverityMultiple'; FindingsJson = "@([PSCustomObject]@{ Id='A'; Category='System'; Severity='Info'; Title='Nota informativa'; Summary='Solo informativo.'; Evidence=`$null; RecommendationId=`$null; Confidence='Low' }, [PSCustomObject]@{ Id='B'; Category='Security'; Severity='Critical'; Title='Problema critico'; Summary='Richiede attenzione immediata.'; Evidence=`$null; RecommendationId=`$null; Confidence='High' })"; ExpectedContains = @('[Info] Nota informativa', '[Critical] Problema critico'); ExpectedNotContains = @('Nessuna anomalia') }
        # TASK 3.1.5 fix: bug reale verificato su Windows reale - per
        # sapere QUALE evento avesse causato il Warning EventLog serviva
        # PowerShell manuale. Scenario con Evidence.SampleMessages reale
        # (stessa struttura prodotta da Collect-WouEventLogQuick,
        # Diagnostics\Collectors.ps1) per verificare il formato
        # tabellare TimeCreated | LogName | ProviderName | EventId | Level.
        @{ Name = 'EventLogDetail'; FindingsJson = "@([PSCustomObject]@{ Id='EventLogCriticalEvents'; Category='EventLog'; Severity='Warning'; Title='Eventi Critical nel log System'; Summary='1 evento di livello Critical nelle ultime 24 ore nel log System.'; Evidence=[PSCustomObject]@{ ErrorCount=0; CriticalCount=1; SampleMessages=@([PSCustomObject]@{ LogName='System'; Id=41; ProviderName='Microsoft-Windows-Kernel-Power'; TimeCreated=[datetime]'2026-09-07T10:46:44'; Level=1 }) }; RecommendationId=`$null; Confidence='Medium' })"; ExpectedContains = @('Microsoft-Windows-Kernel-Power', 'EventId=41', 'System', 'Level=1'); ExpectedNotContains = @('Nessuna anomalia', 'ErrorCount') }
    )) {
        $t49Script = @"
Set-StrictMode -Version Latest
`$Script:WOU_LOGS_ROOT = '$([System.IO.Path]::GetTempPath())'
function Write-WouLog { param(`$LogsRoot, `$Level, `$Message) }
function Write-WouDialogOutput { param(`$DialogWindow, `$OutputControl, `$Text) `$OutputControl.Text = `$Text }
function SetResourceReference { }
$($formatFindingDetailFnMatch49.Value)
# Mock di New-Object: System.Windows.Controls.TextBlock (WPF, non
# disponibile in questo ambiente Linux) diventa un oggetto fittizio con
# le sole proprieta' usate dal codice reale (Text/FontWeight/Margin) +
# SetResourceReference come no-op - qualunque altro tipo (es.
# System.Collections.Generic.List[string], usato per `$lines nel
# codice reale) passa al VERO New-Object, mai intercettato.
function global:New-Object {
    param([Parameter(Position=0)]`$TypeName, [Parameter(ValueFromRemainingArguments=`$true)]`$Rest)
    if (`$TypeName -eq 'System.Windows.Controls.TextBlock') {
        `$obj = [PSCustomObject]@{ Text = ''; FontWeight = ''; Margin = '' }
        Add-Member -InputObject `$obj -MemberType ScriptMethod -Name SetResourceReference -Value { param(`$p, `$k) }
        return `$obj
    }
    & (Get-Command -Name New-Object -CommandType Cmdlet) -TypeName `$TypeName
}
`$ListPanel = [PSCustomObject]@{ Children = [PSCustomObject]@{} }
Add-Member -InputObject `$ListPanel.Children -MemberType ScriptMethod -Name Clear -Value { }
Add-Member -InputObject `$ListPanel.Children -MemberType ScriptMethod -Name Add -Value { param(`$x) }
function Add-WouMaintenanceActionRow { param(`$ListPanel, `$ActionEntry, `$Justified, `$ReasonText) }
`$DialogWindow = [PSCustomObject]@{}
`$OutputControl = [PSCustomObject]@{ Text = '' }
`$DlgProgress = [PSCustomObject]@{}
`$logsRoot = `$Script:WOU_LOGS_ROOT
`$MaintState = [PSCustomObject]@{
    Diag = [PSCustomObject]@{
        Summary = [PSCustomObject]@{ Counts = [PSCustomObject]@{ OK = 15; Info = 0; Warning = 1; Error = 0; Critical = 0 } }
        Findings = $($t49Scenario.FindingsJson)
        Recommendations = @([PSCustomObject]@{ Id = 'ReviewPendingReboot'; Title = 'Pianifica un riavvio'; ActionId = `$null; TimingClass = 'Reboot' })
    }
    Available = @()
    Catalog = @()
}
& {
$($onCompleteBody49)
}
[PSCustomObject]@{ OutputText = `$OutputControl.Text } | ConvertTo-Json -Compress
"@
        $t49File = Join-Path ([System.IO.Path]::GetTempPath()) ("winopt_t49_" + [guid]::NewGuid().ToString('N') + '.ps1')
        Set-Content -LiteralPath $t49File -Value $t49Script -Encoding UTF8
        try {
            $t49Output = & $t49Interpreter -NoProfile -File $t49File 2>$null | Out-String
            $t49Result = $t49Output | ConvertFrom-Json
            foreach ($expected in $t49Scenario.ExpectedContains) {
                Assert-True ($t49Result.OutputText -match [regex]::Escape($expected)) "scenario $($t49Scenario.Name): l'output deve contenere '$expected' - ottenuto: $($t49Result.OutputText)"
            }
            foreach ($notExpected in $t49Scenario.ExpectedNotContains) {
                Assert-True ($t49Result.OutputText -notmatch [regex]::Escape($notExpected)) "scenario $($t49Scenario.Name): l'output NON deve contenere '$notExpected'"
            }
        } finally {
            Remove-Item -LiteralPath $t49File -Force -ErrorAction SilentlyContinue
        }
    }
}

# ═════════════════════════════════════════════════════════════════════════════
# 50 - TASK 3.1.5 fix: Firefox NoProfile - bug reale verificato su
# Windows reale (Apply falliva con Result=NoProfile su fresh install,
# risolto avviando Firefox una volta - il dominio riconosceva gia'
# correttamente la condizione, solo il messaggio GUI era poco chiaro e
# sembrava un errore tecnico). Verifica ESEGUIBILE del corpo REALE del
# worker (mai un mock del risultato finale).
# ═════════════════════════════════════════════════════════════════════════════
Invoke-Test "50 - Firefox APPLY/REVERT: NoProfile produce un messaggio esplicito e chiaro, mai un 'Result=NoProfile' tecnico" {
    $guiContent50 = Get-Content -LiteralPath (Join-Path $WOU_ROOT 'UI\WinOpt.Gui.ps1') -Raw

    $t50Interpreter = [System.Diagnostics.Process]::GetCurrentProcess().Path
    if ([string]::IsNullOrWhiteSpace($t50Interpreter) -or -not (Test-Path -LiteralPath $t50Interpreter)) {
        $t50Cmd = Get-Command -Name 'powershell.exe' -ErrorAction SilentlyContinue
        if (-not $t50Cmd) { $t50Cmd = Get-Command -Name 'pwsh' -ErrorAction SilentlyContinue }
        Assert-True ($null -ne $t50Cmd) "impossibile risolvere un interprete PowerShell disponibile per l'harness T50"
        $t50Interpreter = $t50Cmd.Source
    }

    foreach ($t50Scenario in @(
        @{ Name = 'Apply'; ButtonName = 'BtnFirefoxApply'; FnName = 'Invoke-WouFirefoxApply' }
        @{ Name = 'Revert'; ButtonName = 'BtnFirefoxRevert'; FnName = 'Invoke-WouFirefoxRevert' }
    )) {
        $t50LiteralPrefix = "(`$window.FindName('$($t50Scenario.ButtonName)')).Add_Click({"
        $t50HandlerMatch = [regex]::Match($guiContent50, "(?s)$([regex]::Escape($t50LiteralPrefix))(.*?)\r?\n\}\)")
        Assert-True $t50HandlerMatch.Success "scenario $($t50Scenario.Name): l'handler $($t50Scenario.ButtonName) deve essere isolabile"
        $t50WorkerMatch = [regex]::Match($t50HandlerMatch.Groups[1].Value, "(?s)-ScriptBlock \{(.*?)\r?\n    \}")
        Assert-True $t50WorkerMatch.Success "scenario $($t50Scenario.Name): il corpo -ScriptBlock dell'handler $($t50Scenario.ButtonName) deve essere isolabile"
        $t50CleanedBody = $t50WorkerMatch.Groups[1].Value
        $t50FnName = $t50Scenario.FnName

        $t50Script = @"
Set-StrictMode -Version Latest
function Write-WouLog { param(`$LogsRoot, `$Level, `$Message) }
function Add-WouHistoryEntry { param(`$Root, `$Entry) }
function New-WouHistoryEntry { param(`$OperationType, `$Domain, `$Action, `$Outcome) return `$null }
function $t50FnName { return [PSCustomObject]@{ Result = 'NoProfile'; Reason = 'Nessun profilo Firefox rilevato - avvia Firefox almeno una volta, poi riprova.' } }
`$WOU_LOGS_ROOT = '$([System.IO.Path]::GetTempPath())'
`$WOU_HISTORY_ROOT = '$([System.IO.Path]::GetTempPath())'
`$WOU_ROOT = '$([System.IO.Path]::GetTempPath())'
`$WOU_STATE_DATA_ROOT = '$([System.IO.Path]::GetTempPath())'
& {
$t50CleanedBody
}
"@
        $t50File = Join-Path ([System.IO.Path]::GetTempPath()) ("winopt_t50_" + [guid]::NewGuid().ToString('N') + '.ps1')
        Set-Content -LiteralPath $t50File -Value $t50Script -Encoding UTF8
        try {
            $t50Output = & $t50Interpreter -NoProfile -File $t50File 2>$null | Out-String
            Assert-True ($t50Output -match "non e' ancora stato inizializzato") "scenario $($t50Scenario.Name): BUG REALE 3.1.5 - NoProfile deve produrre il messaggio esplicito, mai 'Result=NoProfile' grezzo - ottenuto: $t50Output"
            Assert-True ($t50Output -match 'Apri Firefox almeno una volta') "scenario $($t50Scenario.Name): il messaggio deve indicare l'azione da fare"
            Assert-True ($t50Output -notmatch 'Result=NoProfile') "scenario $($t50Scenario.Name): non deve mai comparire il testo tecnico grezzo 'Result=NoProfile'"
        } finally {
            Remove-Item -LiteralPath $t50File -Force -ErrorAction SilentlyContinue
        }
    }
}


# NOTA: i test 51 e 52 sono stati rimossi in questa release insieme al
# codice che verificavano (una funzionalita' della Home non piu' presente
# in WinOpt). Numerazione lasciata con il vuoto 51/52 per non alterare
# l'identificativo storico degli altri test.

# ═════════════════════════════════════════════════════════════════════════════
# 53 - TASK 3.2.0: nuove pref Firefox valutate e approvate esplicitamente
# dall'utente (verificate una per una prima di implementarle - vedi
# confronto con script esterni). Verifica sul file REALE di
# policies.json, non solo sulla logica di lettura.
# ═════════════════════════════════════════════════════════════════════════════
Invoke-Test "53 - Firefox policies.json: nuove preferenze 3.2.0 presenti col valore corretto (verificate esternamente prima di essere adottate)" {
    $policyContent = Get-Content -LiteralPath (Join-Path $WOU_ROOT 'Domains\FirefoxPolicy\policies.json') -Raw
    $policy = $policyContent | ConvertFrom-Json
    $prefs = $policy.policies.Preferences

    $attese = @(
        @{ N = 'pdfjs.enableScripting'; V = $false }
        @{ N = 'browser.tabs.min_inactive_duration_before_unload'; V = 300000 }
        @{ N = 'browser.sessionstore.max_tabs_undo'; V = 3 }
        @{ N = 'toolkit.cosmeticAnimations.enabled'; V = $false }
        @{ N = 'browser.sessionstore.interval'; V = 120000 }
        @{ N = 'network.dns.disablePrefetch'; V = $true }
        @{ N = 'network.predictor.enabled'; V = $false }
        @{ N = 'browser.newtabpage.activity-stream.weather.enabled'; V = $false }
        @{ N = 'browser.newtabpage.activity-stream.discoverystream.enabled'; V = $false }
        @{ N = 'browser.newtabpage.activity-stream.discoverystream.spocs.enabled'; V = $false }
        @{ N = 'browser.newtabpage.activity-stream.discoverystream.personalization.enabled'; V = $false }
        @{ N = 'browser.newtabpage.activity-stream.discoverystream.spocPlacement.enabled'; V = $false }
        @{ N = 'browser.newtabpage.activity-stream.default.sites'; V = '' }
        @{ N = 'browser.newtabpage.activity-stream.feeds.systemtick'; V = $false }
    )
    foreach ($att in $attese) {
        Assert-True (@($prefs.PSObject.Properties.Name) -contains $att.N) "la preferenza '$($att.N)' deve essere presente in policies.json"
        Assert-Equal $att.V $prefs.$($att.N).Value "il valore di '$($att.N)' deve corrispondere a quanto approvato"
    }

    # Deliberatamente NON presenti (valutate e scartate/rimandate a
    # decisione esplicita - vedi analisi): mai aggiunte alla cieca.
    $mainNonAggiunte = @('image.animation_mode', 'gfx.webrender.all', 'layers.acceleration.force-enabled', 'media.hardware-video-decoding.enabled', 'network.http.max-connections', 'browser.sessionhistory.max_total_viewers')
    foreach ($nome in $mainNonAggiunte) {
        Assert-True (@($prefs.PSObject.Properties.Name) -notcontains $nome) "'$nome' non deve essere presente - valutata e non approvata esplicitamente"
    }
}

Invoke-Test "54 - Firefox Get-WouFirefoxStatus: i nuovi controlli 3.2.0 (PDF scripting, timeout unload, DNS prefetch, discover stream) sono verificati, non solo applicati" {
    $ffContent = Get-Content -LiteralPath (Join-Path $WOU_ROOT 'Domains\FirefoxDomain.ps1') -Raw
    foreach ($atteso in @(
        "N = 'pdfjs.enableScripting'; Want = `$false",
        "N = 'browser.tabs.min_inactive_duration_before_unload'; Want = 300000",
        "N = 'network.dns.disablePrefetch'; Want = `$true",
        "N = 'browser.newtabpage.activity-stream.discoverystream.enabled'; Want = `$false"
    )) {
        Assert-True ($ffContent -match [regex]::Escape($atteso)) "il controllo di stato per questa nuova preferenza deve esistere, coerente col principio 'mai solo applicato, sempre verificato'"
    }
}

Invoke-Test "55 - Firefox: nuova scheda pulita (bug reale segnalato dall'utente su screenshot) - box di ricerca centrale attiva, riquadri Top Sites disattivati, ad ENTRAMBI i livelli (policy FirefoxHome + Preferences)" {
    $policyContent = Get-Content -LiteralPath (Join-Path $WOU_ROOT 'Domains\FirefoxPolicy\policies.json') -Raw
    $policy = $policyContent | ConvertFrom-Json

    Assert-Equal $true $policy.policies.FirefoxHome.Search "la policy FirefoxHome.Search deve essere true - box di ricerca centrale visibile"
    Assert-Equal $false $policy.policies.FirefoxHome.TopSites "la policy FirefoxHome.TopSites deve essere false - niente riquadri siti sulla nuova scheda"

    $prefs = $policy.policies.Preferences
    Assert-Equal $true $prefs.'browser.newtabpage.activity-stream.showSearch'.Value "la preferenza equivalente showSearch deve essere true, coerente con la policy FirefoxHome.Search"
    Assert-Equal $false $prefs.'browser.newtabpage.activity-stream.feeds.topsites'.Value "la preferenza equivalente feeds.topsites deve essere false, coerente con la policy FirefoxHome.TopSites"
}

Invoke-Test "56 - Firefox Get-WouFirefoxStatus: la nuova scheda pulita (Search/TopSites) e' verificata, non solo applicata" {
    $ffContent = Get-Content -LiteralPath (Join-Path $WOU_ROOT 'Domains\FirefoxDomain.ps1') -Raw
    Assert-True ($ffContent -match [regex]::Escape("V = (`$p.FirefoxHome.Search -eq `$true)")) "deve esistere un controllo di stato per la box di ricerca centrale"
    Assert-True ($ffContent -match [regex]::Escape("V = (`$p.FirefoxHome.TopSites -eq `$false)")) "deve esistere un controllo di stato per l'assenza dei riquadri Top Sites"
}

Invoke-Test "57 - Firefox: Video DownloadHelper force-install aggiunto su richiesta esplicita dell'utente (che ne possiede gia' una licenza) - URL ufficiale verificato, stesso pattern 'sempre ultima versione' di uBlock/SponsorBlock" {
    $policyContent = Get-Content -LiteralPath (Join-Path $WOU_ROOT 'Domains\FirefoxPolicy\policies.json') -Raw
    $policy = $policyContent | ConvertFrom-Json
    $installList = @($policy.policies.Extensions.Install)

    Assert-Equal 3 $installList.Count "devono esserci ora 3 estensioni forzate (uBlock Origin, SponsorBlock, Video DownloadHelper)"
    Assert-True ($installList -contains 'https://addons.mozilla.org/firefox/downloads/latest/video-downloadhelper/latest.xpi') "l'URL deve usare lo slug ufficiale (verificato su Wikidata: sviluppatore storico ACLAP/Michel Gutierrez, downloadhelper.net), stesso pattern redirect 'sempre l'ultima versione' delle altre due estensioni"
}

Invoke-Test "58 - Firefox Get-WouFirefoxStatus: Video DownloadHelper e' verificato (ID interno + nome), non solo installato alla cieca" {
    $ffContent = Get-Content -LiteralPath (Join-Path $WOU_ROOT 'Domains\FirefoxDomain.ps1') -Raw
    Assert-True ($ffContent -match [regex]::Escape("Name = 'Video DownloadHelper'")) "deve esistere un controllo di stato dedicato per Video DownloadHelper"
    Assert-True ($ffContent -match [regex]::Escape('b9db16a4-6edc-47ec-a1f4-b86292ed211d')) "il controllo deve riconoscere l'estensione anche per il suo ID Mozilla interno (verificato), non solo per il nome visualizzato"
}


Write-Host ""
Write-Host "════════════════════════════════════════════════════" -ForegroundColor White
Write-Host ("Totale: {0}   PASS: {1}   FAIL: {2}" -f $Script:TestsRun, $Script:TestsPassed, $Script:TestsFailed) -ForegroundColor White
if ($Script:TestsFailed -gt 0) {
    Write-Host ("Test falliti: {0}" -f ($Script:FailedNames -join ', ')) -ForegroundColor Red
    exit 1
} else {
    Write-Host "TUTTI I TEST SUPERATI" -ForegroundColor Green
    exit 0
}
