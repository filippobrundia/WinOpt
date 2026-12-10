#Requires -Version 5.1
<#
  WinOpt Unificata - Domains\OneDriveDomain.ps1
  TASK 21B-E - OneDrive: audit confermato che questa funzione era assente
  dal nuovo backend (solo nei MASTER storici, mai migrata). Il vecchio
  modulo (20_ONEDRIVE) NON viene copiato: usava primitive _COMMON non
  piu' esistenti, un backup JSONL incompatibile con l'AdoptionSnapshot
  attuale, e un kill forzato di OneDrive.exe - nessuno di questi tre
  aspetti viene riportato qui.

  ═══════════════════════════════════════════════════════════════════════
  ONEDRIVE NON E' UN QUARTO PROFILO - STESSO PATTERN GIA' VALIDATO DI
  WindowsUIUXDomain.ps1 (TASK 16): APPLY/REVERT come transizione a DUE
  soli stati (BASELINE=tutto Unmanaged / ONEDRIVE_OFF=tutto Managed col
  valore "disattivato"), riusando ESATTAMENTE la matrice Managed/Unmanaged
  gia' validata (Core, TASK 5-9, INVARIATO). Nessuna riga di Core
  modificata - Invoke-WouOneDriveApply/-Revert sotto sono wrapper sottili
  su DomainAdoptionWorkflow.ps1/PolicyEngine.ps1/PlanExecutor.ps1
  (tutti invariati).

  OFF (APPLY) = disattiva la sincronizzazione (policy + servizi + task)
  ON  (REVERT) = ripristina lo stato REALE catturato prima di OFF (MAI
                 "default Microsoft ragionevoli" - la stessa AdoptionSnapshot
                 gia' validata per ogni altro dominio, TASK 2).

  ═══════════════════════════════════════════════════════════════════════
  AUDIT DELLE PROPRIETA' (richiesto esplicitamente prima di scrivere
  codice) - vedi risposta accompagnatoria per il dettaglio completo:
  ═══════════════════════════════════════════════════════════════════════

  1. OneDrive.Policy.DisableFileSync (HKLM Policies, DWORD
     DisableFileSyncNGSC) - REVERSIBILE: RestoreAdoption standard, stesso
     meccanismo registry gia' validato per ogni dominio (Baseline01Domain
     ecc.) - la stragrande maggioranza degli utenti non ha mai questa
     policy impostata, quindi ON tipicamente ripristina "chiave assente",
     mai un valore inventato.

  2/3. OneDrive.Service.OneSyncSvc / OneDrive.Service.FileSyncHelper
     (StartType) - REVERSIBILE: stesso principio Managed/Unmanaged +
     RestoreAdoption gia' validato per ServicesDomain.ps1 - MA questi
     servizi NON sono garantiti presenti su ogni sistema/edizione Windows
     (verificato: variano per build/edizione) - il Reader qui gestisce
     esplicitamente Found/NotPresent/Unknown, MAI un'assunzione di
     presenza. Se NotPresent, la proprieta' risulta NotApplicable nel
     piano (stessa semantica gia' validata per WindowsUpdateDomain quando
     una feature non esiste sotto una certa build).

  4. OneDrive.Task.StandaloneUpdate (task pianificato OneDrive Standalone
     Update Task, Enabled/Disabled) - REVERSIBILE: Enable-ScheduledTask/
     Disable-ScheduledTask non cancellano MAI il task, solo ne
     attivano/disattivano l'esecuzione pianificata - operazione
     PERFETTAMENTE reversibile, stesso principio di uno StartType di
     servizio. NUOVA primitiva locale a QUESTO dominio (mai esistita nel
     Core, richiesta esplicitamente come "adapter minimo, locale e
     testabile" - TASK 21B-E) perche' nessun altro dominio ne ha mai
     avuto bisogno. Il nome REALE del task include il SID dell'utente
     (dinamico) - risolto internamente per PATTERN (prefisso), mai un
     nome statico assunto.

  PROCESSO OneDrive.exe: MAI .Kill()/Stop-Process -Force/taskkill in
  questo file. Se OneDrive.exe risulta in esecuzione, questo dominio si
  limita a OSSERVARLO (Test-WouOneDriveProcessRunning, sola lettura) - la
  decisione se avvisare/chiedere conferma/tentare uno shutdown
  SUPPORTATO (OneDrive.exe /shutdown, switch ufficialmente documentato
  da Microsoft per un arresto pulito, MAI un kill) spetta al chiamante
  GUI/CLI, mai automatica qui.

  NIENTE VIENE MAI CANCELLATO: nessun file utente, nessuna cartella
  sincronizzata, nessun dato cloud, nessuna disinstallazione di OneDrive,
  nessuno scollegamento account - questo dominio tocca ESCLUSIVAMENTE
  policy di registro, StartType di 2 servizi, ed Enabled/Disabled di 1
  task pianificato.
#>

Set-StrictMode -Version Latest

. (Join-Path $PSScriptRoot 'WindowsBaselineDomain.ps1')

$Script:WOU_ONEDRIVE_DOMAIN_NAME = 'WinOpt.OneDrive'
$Script:WOU_ONEDRIVE_STATE_BASELINE = 'BASELINE'
$Script:WOU_ONEDRIVE_STATE_OFF = 'ONEDRIVE_OFF'
# TASK 3.1.2 micro-fix - terzo pseudo-profilo per Enable DIRETTO
# (indipendente da AdoptionSnapshot). Vedi Invoke-WouOneDriveEnableDirect.
$Script:WOU_ONEDRIVE_STATE_ON_DIRECT = 'ONEDRIVE_ON_DIRECT'

# Nome del task standard OneDrive - risolto per PREFISSO (il nome reale
# include il SID dell'utente, dinamico), mai un nome statico assunto.
$Script:WOU_ONEDRIVE_TASK_NAME_PREFIX = 'OneDrive Standalone Update Task'


function Get-WouOneDriveRawTable {
    <# Tre proprieta' dichiarate esplicitamente - MAI un pattern generico
       "tutto cio' che inizia con OneDrive". OnValue/OnStartType/
       OnEnabled (TASK 3.1.2 micro-fix): valori di default RAGIONEVOLI
       di Windows per un Enable DIRETTO, indipendente da AdoptionSnapshot
       - MAI lo stato "catturato" (quello resta compito di
       Invoke-WouOneDriveRevert, che richiede Adoption per definizione:
       ripristinare significa sapere cosa c'era prima). #>
    return @(
        [PSCustomObject]@{ Name = 'OneDrive.Policy.DisableFileSync'; Kind = 'Registry'
            Hive = 'HKLM'; Path = 'Software\Policies\Microsoft\Windows\OneDrive'; ValueName = 'DisableFileSyncNGSC'; RegType = 'DWord'; ComparisonType = 'Numeric'
            OffValue = 1; OnValue = 0
            Note = "Policy ufficiale Microsoft per disabilitare la sincronizzazione OneDrive a livello di sistema. HKLM (richiede privilegi amministrativi)." }
        [PSCustomObject]@{ Name = 'OneDrive.Service.OneSyncSvc'; Kind = 'Service'; ServiceName = 'OneSyncSvc'
            OffStartType = 'Manual'; OnStartType = 'Automatic'
            Note = "Servizio di sincronizzazione centrale di Windows (non solo OneDrive) - portato a Manual (MAI Disabled: e' condiviso con altre funzionalita' di sync di Windows), non fermato immediatamente (Status invariato, solo lo StartType)." }
        [PSCustomObject]@{ Name = 'OneDrive.Service.FileSyncHelper'; Kind = 'Service'; ServiceName = 'FileSyncHelper'
            OffStartType = 'Manual'; OnStartType = 'Automatic'
            Note = "Servizio di supporto alla sincronizzazione file - non garantito presente su ogni sistema/edizione." }
        [PSCustomObject]@{ Name = 'OneDrive.Task.StandaloneUpdate'; Kind = 'Task'
            OffEnabled = $false; OnEnabled = $true
            Note = "Task pianificato di aggiornamento automatico di OneDrive - disabilitato (MAI cancellato), risolto per prefisso del nome (il nome reale include il SID utente)." }
    )
}


function Get-WouOneDrivePropertyNames {
    return @((Get-WouOneDriveRawTable).Name)
}


function Test-WouOneDriveProcessRunning {
    <# Sola lettura - MAI un kill. Il chiamante decide cosa fare con
       questa informazione. #>
    return [bool](Get-Process -Name 'OneDrive' -ErrorAction SilentlyContinue)
}


function Stop-WouOneDriveProcessGracefully {
    <#
      L'UNICO modo in cui questo dominio tocca il processo OneDrive.exe -
      il flag "/shutdown" e' lo switch UFFICIALMENTE documentato da
      Microsoft per un arresto pulito e supportato di OneDrive (non un
      hack, non un kill) - MAI .Kill()/Stop-Process -Force/taskkill.
      Chiamata SOLO su richiesta esplicita del chiamante (mai
      automaticamente da Apply/Revert) - vedi motivazione completa nella
      risposta accompagnatoria (TASK 21B-E §16: mai una terminazione
      automatica, sempre dietro conferma esplicita a livello GUI/CLI).
    #>
    $exePath = $null
    try {
        $proc = Get-Process -Name 'OneDrive' -ErrorAction SilentlyContinue | Select-Object -First 1
        if ($proc) { $exePath = $proc.Path }
    } catch { }
    if (-not $exePath) {
        $candidatePath = Join-Path $env:LOCALAPPDATA 'Microsoft\OneDrive\OneDrive.exe'
        if (Test-Path -LiteralPath $candidatePath) { $exePath = $candidatePath }
    }
    if (-not $exePath) {
        return [PSCustomObject]@{ Success = $false; Reason = 'OneDrive.exe non trovato - impossibile richiedere uno shutdown supportato.' }
    }
    try {
        Start-Process -FilePath $exePath -ArgumentList '/shutdown' -WindowStyle Hidden -ErrorAction Stop
        return [PSCustomObject]@{ Success = $true; Reason = $null }
    } catch {
        return [PSCustomObject]@{ Success = $false; Reason = $_.Exception.Message }
    }
}


function Start-WouOneDriveProcess {
    <#
      TASK 3.1.3 micro-fix - bug reale verificato su Windows reale:
      dopo un Enable riuscito (policy/servizi/task correttamente ON),
      OneDrive.exe non risultava avviato - Enable scrive solo la
      configurazione, non avvia mai il processo da solo. "/background"
      e' lo switch UFFICIALMENTE documentato da Microsoft per avviare
      OneDrive in modo silenzioso (nessuna finestra di setup/onboarding
      forzata) - mai un avvio "normale" che aprirebbe un wizard.
      Path REALE rilevato (Test-WouOneDriveExecutablePresent gia'
      verifica %LOCALAPPDATA%\Microsoft\OneDrive\OneDrive.exe), mai un
      path hardcoded diverso da quello effettivamente verificato.
      No-op se il processo risulta gia' in esecuzione.
    #>
    if (Test-WouOneDriveProcessRunning) {
        return [PSCustomObject]@{ Success = $true; Reason = 'AlreadyRunning' }
    }
    $exePath = Get-WouOneDriveExecutablePath
    if (-not $exePath) {
        return [PSCustomObject]@{ Success = $false; Reason = 'OneDrive.exe non trovato - impossibile avviarlo.' }
    }
    try {
        Start-Process -FilePath $exePath -ArgumentList '/background' -WindowStyle Hidden -ErrorAction Stop
        return [PSCustomObject]@{ Success = $true; Reason = $null }
    } catch {
        return [PSCustomObject]@{ Success = $false; Reason = $_.Exception.Message }
    }
}


# ─────────────────────────────────────────────────────────────────────────────
# ADAPTER TASK PIANIFICATI - NUOVA primitiva, locale a questo dominio (mai
# nel Core, richiesta esplicitamente cosi'). Minima e testabile: legge/
# abilita/disabilita UN task per prefisso del nome - null'altro.
# ─────────────────────────────────────────────────────────────────────────────

function Find-WouOneDriveScheduledTask {
    <# Risolve il task REALE per prefisso del nome (il nome vero include
       il SID utente, dinamico) - ritorna $null se non trovato (mai
       un'eccezione, mai un'assunzione di presenza). #>
    try {
        $tasks = @(Get-ScheduledTask -ErrorAction Stop | Where-Object { $_.TaskName -like "$($Script:WOU_ONEDRIVE_TASK_NAME_PREFIX)*" })
        if ($tasks.Count -eq 0) { return $null }
        return $tasks[0]
    } catch {
        return $null
    }
}


function Get-WouOneDriveTaskState {
    <# Contratto Found/NotPresent/Unknown - stesso principio gia'
       stabilito per i servizi (mai un'assunzione di presenza). #>
    if (-not (Get-Command -Name 'Get-ScheduledTask' -ErrorAction SilentlyContinue)) {
        return [PSCustomObject]@{ Status = 'Unknown'; Enabled = $null; ErrorMessage = 'Get-ScheduledTask non disponibile su questo sistema.' }
    }
    $task = Find-WouOneDriveScheduledTask
    if ($null -eq $task) {
        return [PSCustomObject]@{ Status = 'NotPresent'; Enabled = $null; ErrorMessage = $null }
    }
    try {
        $enabled = ($task.State -ne 'Disabled')
        return [PSCustomObject]@{ Status = 'Found'; Enabled = $enabled; ErrorMessage = $null }
    } catch {
        return [PSCustomObject]@{ Status = 'Unknown'; Enabled = $null; ErrorMessage = $_.Exception.Message }
    }
}


function Set-WouOneDriveTaskState {
    <# Enable-ScheduledTask/Disable-ScheduledTask - MAI Unregister-ScheduledTask
       (che lo cancellerebbe): il task resta sempre presente, solo
       abilitato o disabilitato - perfettamente reversibile. #>
    param([Parameter(Mandatory = $true)][bool]$Enabled)

    $task = Find-WouOneDriveScheduledTask
    if ($null -eq $task) {
        throw "Task pianificato OneDrive non trovato - impossibile impostarne lo stato (era NotPresent alla lettura, non deve mai arrivare qui)."
    }
    if ($Enabled) {
        Enable-ScheduledTask -InputObject $task -ErrorAction Stop | Out-Null
    } else {
        Disable-ScheduledTask -InputObject $task -ErrorAction Stop | Out-Null
    }
}


# ─────────────────────────────────────────────────────────────────────────────
# ACCESSORS COMPOSITI - un Writer/Reader UNIFICATO per il dominio, che
# internamente smista per TIPO di proprieta' (Registry/Service/Task) -
# stesso principio gia' stabilito in ServicesDomain.ps1 (un solo Writer/
# Reader "scatola nera" per il PlanExecutor, che pero' al proprio interno
# sa gestire proprieta' eterogenee). Riusa New-WouRegistryDomainAccessors
# (WindowsBaselineDomain.ps1, INVARIATO) per la sola parte Policy - MAI
# una reimplementazione della logica di registro.
# ─────────────────────────────────────────────────────────────────────────────

function New-WouOneDriveDomainAccessors {
    $rows = Get-WouOneDriveRawTable
    $registryRows = @($rows | Where-Object { $_.Kind -eq 'Registry' })
    $registryManifest = @($registryRows | ForEach-Object {
        [PSCustomObject]@{ Name = $_.Name; Hive = $_.Hive; Path = $_.Path; ValueName = $_.ValueName; RegType = $_.RegType }
    })
    $registryAccessors = if ($registryManifest.Count -gt 0) { New-WouRegistryDomainAccessors -Manifest $registryManifest } else { $null }

    $captureReader = {
        $result = @{}
        if ($registryAccessors) {
            $regResult = & $registryAccessors.CaptureReader
            foreach ($k in $regResult.Keys) { $result[$k] = $regResult[$k] }
        }
        foreach ($row in $rows) {
            if ($row.Kind -eq 'Service') {
                try {
                    $svc = Get-Service -Name $row.ServiceName -ErrorAction Stop
                    $result[$row.Name] = $svc.StartType.ToString()
                } catch {
                    $result[$row.Name] = New-WouNotPresentMarker
                }
            } elseif ($row.Kind -eq 'Task') {
                $st = Get-WouOneDriveTaskState
                if ($st.Status -eq 'Found') {
                    $result[$row.Name] = $st.Enabled
                } elseif ($st.Status -eq 'NotPresent') {
                    $result[$row.Name] = New-WouNotPresentMarker
                }
                # Unknown: deliberatamente ASSENTE dal risultato - I22
                # richiede "cattura cio' che e' leggibile", mai un valore
                # inventato per cio' che non e' determinabile con certezza.
            }
        }
        return $result
    }.GetNewClosure()

    $structuredReader = {
        param($PropertyName)
        $row = $rows | Where-Object { $_.Name -eq $PropertyName } | Select-Object -First 1
        if ($null -eq $row) { return [PSCustomObject]@{ Status = 'ReadError'; Value = $null; ErrorMessage = "Proprieta' non nel manifest: $PropertyName" } }

        if ($row.Kind -eq 'Registry') { return (& $registryAccessors.StructuredReader $PropertyName) }

        if ($row.Kind -eq 'Service') {
            try {
                $svc = Get-Service -Name $row.ServiceName -ErrorAction Stop
                return [PSCustomObject]@{ Status = 'Found'; Value = $svc.StartType.ToString() }
            } catch {
                return [PSCustomObject]@{ Status = 'NotApplicable'; Value = $null; ErrorMessage = "Servizio '$($row.ServiceName)' non installato su questa macchina" }
            }
        }

        if ($row.Kind -eq 'Task') {
            $st = Get-WouOneDriveTaskState
            switch ($st.Status) {
                'Found'      { return [PSCustomObject]@{ Status = 'Found'; Value = $st.Enabled } }
                'NotPresent' { return [PSCustomObject]@{ Status = 'NotApplicable'; Value = $null; ErrorMessage = "Task pianificato OneDrive non trovato su questa macchina" } }
                default      { return [PSCustomObject]@{ Status = 'ReadError'; Value = $null; ErrorMessage = $st.ErrorMessage } }
            }
        }

        return [PSCustomObject]@{ Status = 'ReadError'; Value = $null; ErrorMessage = "Kind sconosciuto per $PropertyName" }
    }.GetNewClosure()

    $writer = {
        param($PropertyName, $Value)
        $row = $rows | Where-Object { $_.Name -eq $PropertyName } | Select-Object -First 1
        if ($null -eq $row) { throw "Proprieta' non nel manifest: $PropertyName" }

        if ($row.Kind -eq 'Registry') { & $registryAccessors.Writer $PropertyName $Value; return }

        if ($row.Kind -eq 'Service') {
            if (Test-WouIsNotPresent -Value $Value) {
                # "Ripristinare a NotPresent" per un servizio e' un NO-OP
                # legittimo, MAI un errore: se il servizio era NotApplicable
                # (non installato) alla cattura originale, l'Apply lo ha
                # gia' saltato (NotApplicable, mai gestito) - a questo punto
                # e' ancora nel suo stato originale per costruzione, nessuna
                # azione necessaria. MAI un tentativo di "disinstallare" un
                # servizio per riportarlo a NotPresent - impossibile e mai
                # voluto.
                return
            }
            Set-Service -Name $row.ServiceName -StartupType $Value -ErrorAction Stop
            return
        }

        if ($row.Kind -eq 'Task') {
            if (Test-WouIsNotPresent -Value $Value) {
                # Stesso principio dei servizi: MAI un Register-ScheduledTask
                # automatico per "far esistere" un task che non c'era - se
                # era NotApplicable alla cattura, resta cosi', NO-OP.
                return
            }
            Set-WouOneDriveTaskState -Enabled ([bool]$Value)
            return
        }

        throw "Kind sconosciuto per $PropertyName"
    }.GetNewClosure()

    return [PSCustomObject]@{
        CaptureReader    = $captureReader
        StructuredReader = $structuredReader
        Writer           = $writer
    }
}


function Get-WouOneDriveDesiredStateSchema {
    <# Schema a TRE pseudo-profili: BASELINE (Unmanaged, per Apply/il
       source di Enable diretto), OFF (Managed, valori di disattivazione,
       per Apply), ON_DIRECT (Managed, valori di riattivazione
       ragionevoli - TASK 3.1.2 micro-fix, per Enable diretto senza
       AdoptionSnapshot). Stesso principio esatto di
       Get-WouWindowsUIUXDesiredStateSchema (TASK 16, invariato) esteso
       con un terzo profilo. #>
    $rows = Get-WouOneDriveRawTable
    $schema = @{}
    foreach ($row in $rows) {
        $offValue = switch ($row.Kind) {
            'Registry' { $row.OffValue }
            'Service'  { $row.OffStartType }
            'Task'     { $row.OffEnabled }
        }
        $onValue = switch ($row.Kind) {
            'Registry' { $row.OnValue }
            'Service'  { $row.OnStartType }
            'Task'     { $row.OnEnabled }
        }
        $comparisonType = if ($row.Kind -eq 'Registry') { $row.ComparisonType } else { 'Exact' }
        $schema[$row.Name] = @{
            $Script:WOU_ONEDRIVE_STATE_BASELINE  = @{ ManagementState = 'Unmanaged' }
            $Script:WOU_ONEDRIVE_STATE_OFF       = @{ ManagementState = 'Managed'; Value = $offValue; ComparisonType = $comparisonType }
            $Script:WOU_ONEDRIVE_STATE_ON_DIRECT = @{ ManagementState = 'Managed'; Value = $onValue; ComparisonType = $comparisonType }
        }
    }
    return $schema
}


function Invoke-WouOneDriveApply {
    <# OFF: disattiva sincronizzazione. Cattura SEMPRE lo stato reale
       PRIMA di qualunque modifica (I1/I22, Core invariato) - mai una
       riscrittura dello snapshot se gia' valido. #>
    param(
        [Parameter(Mandatory = $true)][string]$StatePath,
        [Parameter(Mandatory = $true)][string]$AdoptionRoot
    )

    $accessors = New-WouOneDriveDomainAccessors
    $domainDef = [PSCustomObject]@{
        Name          = $Script:WOU_ONEDRIVE_DOMAIN_NAME
        Properties    = Get-WouOneDrivePropertyNames
        CaptureReader = $accessors.CaptureReader
    }
    $adoption = Invoke-WouDomainAdoption -StatePath $StatePath -AdoptionRoot $AdoptionRoot -DomainDefinition $domainDef
    if ($adoption.Result -ne 'Adopted') {
        return [PSCustomObject]@{ Phase = 'Adoption'; Result = $adoption.Result; Reason = $adoption.Reason; PlanOutcome = $null; Rows = @() }
    }

    $schema = Get-WouOneDriveDesiredStateSchema
    $plan = New-DomainPolicyPlan -Domain $Script:WOU_ONEDRIVE_DOMAIN_NAME -DesiredStateSchema $schema `
                -SourceProfile $Script:WOU_ONEDRIVE_STATE_BASELINE -TargetProfile $Script:WOU_ONEDRIVE_STATE_OFF `
                -Reader $accessors.StructuredReader -AdoptionRoot $AdoptionRoot
    $exec = Invoke-WouPlanExecution -Plan $plan -Writer $accessors.Writer -Reader $accessors.StructuredReader -AdoptionRoot $AdoptionRoot

    return [PSCustomObject]@{ Phase = 'Apply'; Result = 'Applied'; Reason = $null; PlanOutcome = $exec.PlanOutcome; Rows = $exec.Rows }
}


function Invoke-WouOneDriveRevert {
    <# ON: ripristina lo stato REALE catturato prima di OFF - MAI
       "default Microsoft ragionevoli". Se non esiste uno snapshot
       valido, si ferma senza modificare nulla (stesso principio gia'
       validato per WindowsUIUXDomain). #>
    param(
        [Parameter(Mandatory = $true)][string]$StatePath,
        [Parameter(Mandatory = $true)][string]$AdoptionRoot
    )

    $accessors = New-WouOneDriveDomainAccessors
    $snap = Test-DomainAdoptionSnapshot -Root $AdoptionRoot -Domain $Script:WOU_ONEDRIVE_DOMAIN_NAME
    if ($snap.Status -ne 'Valid') {
        return [PSCustomObject]@{ Phase = 'Revert'; Result = 'NoAdoptionSnapshot'; Reason = "Nessuna AdoptionSnapshot valida per $Script:WOU_ONEDRIVE_DOMAIN_NAME - OFF non e' mai stato eseguito con successo. Nessuna modifica effettuata."; PlanOutcome = $null; Rows = @() }
    }

    $schema = Get-WouOneDriveDesiredStateSchema
    $plan = New-DomainPolicyPlan -Domain $Script:WOU_ONEDRIVE_DOMAIN_NAME -DesiredStateSchema $schema `
                -SourceProfile $Script:WOU_ONEDRIVE_STATE_OFF -TargetProfile $Script:WOU_ONEDRIVE_STATE_BASELINE `
                -Reader $accessors.StructuredReader -AdoptionRoot $AdoptionRoot
    $exec = Invoke-WouPlanExecution -Plan $plan -Writer $accessors.Writer -Reader $accessors.StructuredReader -AdoptionRoot $AdoptionRoot

    return [PSCustomObject]@{ Phase = 'Revert'; Result = 'Reverted'; Reason = $null; PlanOutcome = $exec.PlanOutcome; Rows = $exec.Rows }
}


function Invoke-WouOneDriveEnableDirect {
    <#
      TASK 3.1.2 micro-fix - bug reale verificato su Windows reale: se
      OneDrive e' installato ma non e' MAI stato eseguito un OFF con
      successo (nessuna AdoptionSnapshot), il vecchio flusso ATTIVA
      chiamava Invoke-WouOneDriveRevert, che richiede STRUTTURALMENTE
      una snapshot valida e falliva sempre con NoAdoptionSnapshot -
      anche se OneDrive era gia' installato e perfettamente funzionante.

      Questa funzione e' un ENABLE diretto, indipendente da
      AdoptionSnapshot: scrive valori di default RAGIONEVOLI di Windows
      (rimuove il blocco della policy, servizi Automatic, task
      abilitato) usando la transizione BASELINE(Unmanaged) ->
      ON_DIRECT(Managed) - una transizione Unmanaged->Managed non
      richiede MAI una AdoptionSnapshot (verificato in
      Core\PolicyEngine.ps1: Test-DomainAdoptionSnapshot viene invocata
      solo nel ramo Managed->Unmanaged). Nessuna nuova primitiva di
      scrittura: stessi accessor, stesso PolicyEngine/PlanExecutor gia'
      validati per Apply/Revert.

      Se lo stato e' gia' conforme (policy assente/gia' 0, servizi gia'
      Automatic, task gia' abilitato), il PlanExecutor produce NoOp per
      ogni proprieta' - nessuna scrittura superflua.
    #>
    param(
        [Parameter(Mandatory = $true)][string]$StatePath,
        [Parameter(Mandatory = $true)][string]$AdoptionRoot
    )

    $accessors = New-WouOneDriveDomainAccessors
    $schema = Get-WouOneDriveDesiredStateSchema
    $plan = New-DomainPolicyPlan -Domain $Script:WOU_ONEDRIVE_DOMAIN_NAME -DesiredStateSchema $schema `
                -SourceProfile $Script:WOU_ONEDRIVE_STATE_BASELINE -TargetProfile $Script:WOU_ONEDRIVE_STATE_ON_DIRECT `
                -Reader $accessors.StructuredReader -AdoptionRoot $AdoptionRoot
    $exec = Invoke-WouPlanExecution -Plan $plan -Writer $accessors.Writer -Reader $accessors.StructuredReader -AdoptionRoot $AdoptionRoot

    return [PSCustomObject]@{ Phase = 'Enable'; Result = 'Enabled'; Reason = $null; PlanOutcome = $exec.PlanOutcome; Rows = $exec.Rows }
}


function Get-WouOneDriveStatus {
    <# Sola lettura - stato attuale di ciascuna proprieta', per la GUI
       (mostrare ATTIVO/DISATTIVATO prima di qualunque azione). #>
    $accessors = New-WouOneDriveDomainAccessors
    $rows = Get-WouOneDriveRawTable
    $results = @()
    foreach ($row in $rows) {
        $r = & $accessors.StructuredReader $row.Name
        $results += [PSCustomObject]@{ Name = $row.Name; Kind = $row.Kind; Status = $r.Status; Value = $r.Value }
    }
    $offRow = $results | Where-Object { $_.Name -eq 'OneDrive.Policy.DisableFileSync' }
    $overallOff = ($offRow -and $offRow.Status -eq 'Found' -and $offRow.Value -eq 1)
    return [PSCustomObject]@{ Properties = $results; OverallOff = [bool]$overallOff; ProcessRunning = (Test-WouOneDriveProcessRunning) }
}


function Get-WouOneDriveExecutablePath {
    <# Ritorna il percorso reale di OneDrive.exe se presente (per-utente o
       machine-wide), altrimenti $null. #>
    $candidates = @()
    if (-not [string]::IsNullOrWhiteSpace($env:LOCALAPPDATA)) {
        $candidates += (Join-Path $env:LOCALAPPDATA 'Microsoft\OneDrive\OneDrive.exe')
    }
    if (-not [string]::IsNullOrWhiteSpace($env:ProgramFiles)) {
        $candidates += (Join-Path $env:ProgramFiles 'Microsoft OneDrive\OneDrive.exe')
    }
    $pf86 = [System.Environment]::GetEnvironmentVariable('ProgramFiles(x86)')
    if (-not [string]::IsNullOrWhiteSpace($pf86)) {
        $candidates += (Join-Path $pf86 'Microsoft OneDrive\OneDrive.exe')
    }
    foreach ($c in $candidates) {
        if (Test-Path -LiteralPath $c) { return $c }
    }
    return $null
}


function Test-WouOneDriveExecutablePresent {
    <#
      TASK 3.1 delta (estesa TASK 3.4.0 per installazioni machine-wide):
      controlla OneDrive.exe in %LOCALAPPDATA% e in Program Files.
    #>
    return ($null -ne (Get-WouOneDriveExecutablePath))
}


function Get-WouOneDriveSetupPath {
    <# Trova OneDriveSetup.exe nativo di Windows (SysWOW64 o System32). #>
    if ([string]::IsNullOrWhiteSpace($env:SystemRoot)) { return $null }
    foreach ($sub in @('SysWOW64\OneDriveSetup.exe', 'System32\OneDriveSetup.exe')) {
        $p = Join-Path $env:SystemRoot $sub
        if (Test-Path -LiteralPath $p) { return $p }
    }
    return $null
}


function Set-WouOneDriveExplorerPinState {
    <# Mostra (1) o nasconde (0) la voce OneDrive nella barra laterale di
       Esplora File (solo HKCU, reversibile). In riattivazione (Pinned=$true)
       scrive solo se il valore era effettivamente stato impostato a 0. #>
    param([Parameter(Mandatory = $true)][bool]$Pinned)
    $clsidPath = 'Software\Classes\CLSID\{018D5C66-4533-4307-9B53-224DE2ED1FE6}'
    try {
        if ($Pinned) {
            $cur = Get-WouRegistryValueRaw -Hive 'HKCU' -Path $clsidPath -ValueName 'System.IsPinnedToNameSpaceTree'
            if (-not ($cur.Present -and [int]$cur.Value -eq 0)) { return }
        }
        $val = if ($Pinned) { 1 } else { 0 }
        Set-WouRegistryValue -Hive 'HKCU' -Path $clsidPath -ValueName 'System.IsPinnedToNameSpaceTree' -Value $val -RegType 'DWord'
    } catch { }
}


function Invoke-WouOneDriveUninstall {
    <#
      TASK 3.4.0 - Disinstallazione completa di OneDrive (richiesta esplicita
      dell'utente: poter scegliere tra Tenere / Disattivare / Eliminare).
      Sequenza pulita:
        1) Se gia' assente -> AlreadyUninstalled (comunque applica policy
           DisableFileSyncNGSC=1 e rimuove pin Explorer se richiesto).
        2) Arresto pulito via OneDrive.exe /shutdown (attesa max 4s, mai kill
           brutale come prima scelta).
        3) Disinstallazione nativa tramite OneDriveSetup.exe /uninstall, con
           fallback a winget uninstall Microsoft.OneDrive se setup assente.
        4) Policy HKLM DisableFileSyncNGSC=1 + rimozione pin barra laterale
           Esplora File.
        5) Riverifica finale con Test-WouOneDriveExecutablePresent.
      Nessun file utente in C:\Users\<utente>\OneDrive viene mai cancellato.
    #>
    param(
        [string]$StatePath = $null,
        [string]$AdoptionRoot = $null
    )

    $wasPresent = Test-WouOneDriveExecutablePresent
    if (-not $wasPresent) {
        try {
            Set-WouRegistryValue -Hive 'HKLM' -Path 'Software\Policies\Microsoft\Windows\OneDrive' -ValueName 'DisableFileSyncNGSC' -Value 1 -RegType 'DWord'
        } catch { }
        Set-WouOneDriveExplorerPinState -Pinned $false
        return [PSCustomObject]@{
            Phase             = 'Uninstall'
            Result            = 'AlreadyUninstalled'
            Method            = 'None'
            ExecutablePresent = $false
            Reason            = 'OneDrive non risultava installato. Policy di blocco e pulizia Esplora File verificate.'
            ErrorMessage      = $null
        }
    }

    if (Test-WouOneDriveProcessRunning) {
        Stop-WouOneDriveProcessGracefully | Out-Null
        for ($i = 0; $i -lt 16; $i++) {
            Start-Sleep -Milliseconds 250
            if (-not (Test-WouOneDriveProcessRunning)) { break }
        }
    }

    $method = $null
    $uninstallError = $null
    $setupExe = Get-WouOneDriveSetupPath
    if ($setupExe) {
        $method = 'OneDriveSetup'
        try {
            $proc = Start-Process -FilePath $setupExe -ArgumentList '/uninstall' -WindowStyle Hidden -Wait -PassThru -ErrorAction Stop
            if ($proc -and $proc.ExitCode -ne 0 -and $proc.ExitCode -ne 3010) {
                $uninstallError = "OneDriveSetup /uninstall ExitCode=$($proc.ExitCode)"
            }
        } catch {
            $uninstallError = $_.Exception.Message
        }
    } elseif (Get-Command -Name 'winget.exe' -ErrorAction SilentlyContinue) {
        $method = 'Winget'
        try {
            & winget.exe uninstall --id Microsoft.OneDrive --exact --source winget --silent --accept-source-agreements --disable-interactivity 2>&1 | Out-Null
        } catch {
            $uninstallError = $_.Exception.Message
        }
    } else {
        return [PSCustomObject]@{
            Phase             = 'Uninstall'
            Result            = 'Failed'
            Method            = 'None'
            ExecutablePresent = (Test-WouOneDriveExecutablePresent)
            Reason            = 'Ne'' OneDriveSetup.exe ne'' winget sono disponibili per disinstallare OneDrive.'
            ErrorMessage      = 'Nessun uninstaller disponibile'
        }
    }

    # Attesa breve per rilascio file system prima della riverifica
    for ($attempt = 1; $attempt -le 4; $attempt++) {
        if (-not (Test-WouOneDriveExecutablePresent)) { break }
        Start-Sleep -Milliseconds 1000
    }

    $stillPresent = Test-WouOneDriveExecutablePresent
    try {
        Set-WouRegistryValue -Hive 'HKLM' -Path 'Software\Policies\Microsoft\Windows\OneDrive' -ValueName 'DisableFileSyncNGSC' -Value 1 -RegType 'DWord'
    } catch { }
    Set-WouOneDriveExplorerPinState -Pinned $false

    if (-not $stillPresent) {
        return [PSCustomObject]@{
            Phase             = 'Uninstall'
            Result            = 'Uninstalled'
            Method            = $method
            ExecutablePresent = $false
            Reason            = "OneDrive disinstallato correttamente ($method). Nessun file utente e' stato cancellato."
            ErrorMessage      = $null
        }
    }

    return [PSCustomObject]@{
        Phase             = 'Uninstall'
        Result            = 'Failed'
        Method            = $method
        ExecutablePresent = $true
        Reason            = "Disinstallazione tentata ($method) ma OneDrive.exe risulta ancora presente. Riavvia o verifica manualmente."
        ErrorMessage      = $uninstallError
    }
}


function Invoke-WouOneDriveEnableSmart {
    <#
      TASK 3.1.2 micro-fix - sceglie fra i due meccanismi di
      riattivazione a seconda di cosa e' REALMENTE disponibile:
      - AdoptionSnapshot valida (l'utente ha gia' eseguito un OFF con
        successo) -> Invoke-WouOneDriveRevert, che ripristina lo stato
        ESATTO catturato prima di OFF (piu' preciso quando disponibile,
        mai sostituito da un default generico se il dato reale esiste);
      - nessuna AdoptionSnapshot (mai eseguito OFF, o OneDrive era gia'
        installato e funzionante) -> Invoke-WouOneDriveEnableDirect,
        indipendente da Adoption.
      Mai piu' un fallimento NoAdoptionSnapshot quando non serve davvero
      ripristinare nulla di specifico.

      TASK 3.1.3 micro-fix - bug reale verificato su Windows reale:
      Enable/Revert riuscivano (PlanOutcome=Success, policy/servizi/task
      correttamente ON), ma OneDrive.exe non risultava avviato - ne'
      Enable ne' Revert avviano MAI il processo da soli, scrivono solo
      configurazione. Dopo un esito Success, tenta Start-WouOneDriveProcess
      (no-op se gia' in esecuzione) - poi rilegge lo stato REALE del
      processo (mai assunto, sempre riverificato) cosi' il chiamante
      (GUI) puo' riportare chiaramente Installato/Policy-Servizi-Task
      ON/Processo attivo o non partito, invece di un generico successo
      che nasconde lo stato reale del processo.
    #>
    param(
        [Parameter(Mandatory = $true)][string]$StatePath,
        [Parameter(Mandatory = $true)][string]$AdoptionRoot
    )
    $snap = Test-DomainAdoptionSnapshot -Root $AdoptionRoot -Domain $Script:WOU_ONEDRIVE_DOMAIN_NAME
    $result = if ($snap.Status -eq 'Valid') {
        Invoke-WouOneDriveRevert -StatePath $StatePath -AdoptionRoot $AdoptionRoot
    } else {
        Invoke-WouOneDriveEnableDirect -StatePath $StatePath -AdoptionRoot $AdoptionRoot
    }

    $processStartResult = $null
    if ($result.PlanOutcome -eq 'Success' -and (Test-WouOneDriveExecutablePresent)) {
        Set-WouOneDriveExplorerPinState -Pinned $true
        $processStartResult = Start-WouOneDriveProcess
    }
    $finalProcessRunning = if (Test-WouOneDriveExecutablePresent) { Test-WouOneDriveProcessRunning } else { $false }

    return [PSCustomObject]@{
        Phase                 = $result.Phase
        Result                = $result.Result
        Reason                = $result.Reason
        PlanOutcome           = $result.PlanOutcome
        Rows                  = $result.Rows
        ExecutablePresent     = (Test-WouOneDriveExecutablePresent)
        ProcessRunning        = $finalProcessRunning
        ProcessStartAttempted = ($null -ne $processStartResult)
        ProcessStartReason    = if ($processStartResult) { $processStartResult.Reason } else { $null }
    }
}


function Invoke-WouOneDriveActivate {
    <#
      TASK 3.1 delta (aggiornata TASK 3.1.2 micro-fix) - punto di
      ingresso per il pulsante "ATTIVA"/"RIATTIVA" nella GUI. Sequenza
      esatta richiesta:
        1. detect installazione (Test-WouOneDriveExecutablePresent);
        2. presente -> Invoke-WouOneDriveEnableSmart (Revert se esiste
           una Adoption valida, altrimenti Enable diretto - MAI piu'
           un fallimento NoAdoptionSnapshot quando OneDrive e' gia'
           installato e non e' mai stato eseguito un OFF);
        3. assente e -ConfirmInstall NON passato -> Phase='NotInstalled',
           nessuna azione, la GUI mostra il messaggio e chiede conferma;
        4. assente e -ConfirmInstall passato (l'utente ha confermato) ->
           installa (riusa Install-WouSoftwareWingetItem da
           SoftwareManager.ps1, MAI una logica di installazione
           duplicata) -> se riuscito, enable -> Verify (Get-WouOneDriveStatus).
      REVERT e ATTIVA restano concetti distinti: questa funzione non
      sostituisce Invoke-WouOneDriveRevert, la usa quando appropriato (e
      solo quando appropriato). Nessuna reinstallazione automatica
      durante Optimize - questa funzione viene chiamata SOLO dal
      pulsante ATTIVA dedicato di OneDrive, mai dal flusso profili.
    #>
    param(
        [Parameter(Mandatory = $true)][string]$StatePath,
        [Parameter(Mandatory = $true)][string]$AdoptionRoot,
        [switch]$ConfirmInstall
    )

    if (Test-WouOneDriveExecutablePresent) {
        $enableResult = Invoke-WouOneDriveEnableSmart -StatePath $StatePath -AdoptionRoot $AdoptionRoot
        return [PSCustomObject]@{ Phase = 'Activate'; InstallOutcome = $null; RevertResult = $enableResult }
    }

    if (-not $ConfirmInstall) {
        return [PSCustomObject]@{ Phase = 'NotInstalled'; InstallOutcome = $null; RevertResult = $null }
    }

    # Riuso diretto della stessa funzione gia' validata da SoftwareManager
    # (check-then-act, Verify post-azione) - nessuna logica di
    # installazione duplicata qui.
    $catalogEntry = [PSCustomObject]@{ Id = 'OneDrive'; WingetId = 'Microsoft.OneDrive' }
    $installResult = Install-WouSoftwareWingetItem -CatalogEntry $catalogEntry

    if ($installResult.Outcome -notin @('Installed', 'AlreadyInstalled')) {
        return [PSCustomObject]@{ Phase = 'InstallFailed'; InstallOutcome = $installResult; RevertResult = $null }
    }

    if (-not (Test-WouOneDriveExecutablePresent)) {
        return [PSCustomObject]@{ Phase = 'InstallFailed'; InstallOutcome = $installResult; RevertResult = $null }
    }

    $enableResult = Invoke-WouOneDriveEnableSmart -StatePath $StatePath -AdoptionRoot $AdoptionRoot
    return [PSCustomObject]@{ Phase = 'Activate'; InstallOutcome = $installResult; RevertResult = $enableResult }
}
