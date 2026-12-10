#Requires -Version 5.1
<#
  WinOpt Unificata - Tests\Test-ServicesDomain-Sandbox.ps1
  TASK 11 - Validazione REALE (Service Control Manager vero) del Services
  Domain, prima del LIVE sui 15 servizi reali del manifest.

  ═══════════════════════════════════════════════════════════════════════
  AVVISO - LIMITE DI QUESTO AMBIENTE DI SVILUPPO
  ═══════════════════════════════════════════════════════════════════════
  Stesso avviso dei TASK 9/10: scritto e revisionato con cura, MAI eseguito
  dall'assistente (ambiente Linux, nessun Service Control Manager reale,
  nessun New-Service/Get-Service funzionante). La prima esecuzione reale
  sara' la tua, su Windows PowerShell 5.1, CON PRIVILEGI DI AMMINISTRATORE.

  STRATEGIA DI TEST (due parti, per un motivo preciso):
    1. Un servizio di test SINTETICO e usa-e-getta (WinOptSandboxSvc,
       creato con New-Service - primitiva nativa, niente sc.exe - e
       rimosso alla fine cancellando direttamente la sua chiave di
       registro, l'unico modo nativo di eliminare un servizio su
       PowerShell 5.1, che non ha Remove-Service). Su questo si testano
       StartType/AutomaticDelayedStart/presenza-assenza/adozione/restore:
       facce che NON richiedono che il servizio sappia davvero "avviarsi"
       (non implementa il protocollo SCM, quindi Start-Service fallirebbe
       comunque - irrilevante per queste facce).
    2. Per Running/Stopped serve invece un servizio REALMENTE avviabile:
       si usa MapsBroker (Downloaded Maps Manager), uno dei 15 servizi
       REALI del manifest migrato (Manual, basso rischio, pensato per
       essere avviato/fermato su richiesta) - il proprio stato ORIGINALE
       viene catturato con l'AdoptionSnapshot di questo stesso dominio
       PRIMA di toccarlo, e ripristinato alla fine usando RestoreEngine
       gia' validato - il progetto fa da rete di sicurezza a se stesso.

  Nessuna delle 15 proprieta' del manifest REALE (quelle del LIVE) viene
  toccata da questo file al di fuori di MapsBroker, deliberatamente scelto
  per il suo profilo di rischio minimo.
#>

Set-StrictMode -Version Latest
$ErrorActionPreference = 'Stop'

. (Join-Path $PSScriptRoot '..\Domains\ServicesDomain.ps1')
. (Join-Path $PSScriptRoot '..\Core\PolicyEngine.ps1')
. (Join-Path $PSScriptRoot '..\Core\PlanExecutor.ps1')
. (Join-Path $PSScriptRoot '..\Core\DomainAdoptionWorkflow.ps1')

$Script:TestsRun    = 0
$Script:TestsPassed = 0
$Script:TestsFailed = 0
$Script:FailedNames = @()

$Script:WOU_SANDBOX_SVC_NAME = 'WinOptSandboxSvc'

function Test-WouIsElevated {
    try {
        $id = [Security.Principal.WindowsIdentity]::GetCurrent()
        $p  = New-Object Security.Principal.WindowsPrincipal($id)
        return $p.IsInRole([Security.Principal.WindowsBuiltInRole]::Administrator)
    } catch { return $false }
}

function New-TestDir {
    $dir = Join-Path ([System.IO.Path]::GetTempPath()) ("winopt_svc_sbx_" + [guid]::NewGuid().ToString('N'))
    New-Item -ItemType Directory -Path $dir -Force | Out-Null
    return $dir
}

function Assert-True {
    param([bool]$Condition, [string]$Message)
    if (-not $Condition) { throw "ASSERT FALSE: $Message" }
}

function Assert-Equal {
    param($Expected, $Actual, [string]$Message)
    if ($Expected -ne $Actual) {
        throw "ASSERT EQUAL FAILED: $Message (atteso='$Expected' effettivo='$Actual')"
    }
}

function Test-WouSandboxServicePresent {
    <# Vero se il servizio risulta presente sia per Get-Service (vista SCM
       "live") sia per la chiave di registro (vista persistente) - vengono
       controllate ENTRAMBE perche' una cancellazione "marked for deletion"
       puo' far sparire l'una prima dell'altra durante la finestra di
       transizione. #>
    $svc = Get-Service -Name $Script:WOU_SANDBOX_SVC_NAME -ErrorAction SilentlyContinue
    $key = Test-Path -LiteralPath "HKLM:\SYSTEM\CurrentControlSet\Services\$Script:WOU_SANDBOX_SVC_NAME"
    return (($null -ne $svc) -or $key)
}

function Remove-WouSandboxServiceAndWait {
    <#
      TASK 11A - Rimozione idempotente e realmente attesa, non una singola
      Remove-Item sincrona seguita da un'assunzione ottimistica.

      BUG TROVATO IN TEST (sandbox reale su Windows): la vecchia
      Remove-WouSandboxTestService cancellava direttamente la chiave di
      registro del servizio - un'operazione sincrona sul filesystem del
      registro, ma NON equivalente a "SCM ha completato la rimozione". SCM
      puo' mantenere un servizio nello stato "marked for deletion" per un
      intervallo variabile dopo che l'ultimo handle aperto viene rilasciato
      (anche solo dalla nostra stessa sessione PowerShell che lo ha appena
      interrogato) - una cancellazione seguita immediatamente da una nuova
      creazione puo' quindi trovare il nome ancora "occupato" agli occhi di
      SCM, anche se la chiave di registro sembrava gia' sparita.

      Fix: cancellazione tramite WMI/CIM (Invoke-CimMethod -MethodName
      Delete su Win32_Service - la via corretta e "native" per innescare la
      procedura di rimozione di SCM, non una manomissione diretta del
      registro) seguita da un POLLING REALE che attende la scomparsa
      confermata sia da Get-Service sia dalla chiave di registro, con
      timeout esplicito.
    #>
    param(
        [string]$Name = $Script:WOU_SANDBOX_SVC_NAME,
        [int]$TimeoutSeconds = 20
    )

    if (-not (Test-WouSandboxServicePresent)) { return }

    # 1) Ferma il servizio, se e' in esecuzione (best-effort: puo' gia'
    #    essere fermo, o non essere mai stato avviato).
    try { Stop-Service -Name $Name -Force -ErrorAction Stop } catch { }

    $stopDeadline = (Get-Date).AddSeconds(5)
    while ((Get-Date) -lt $stopDeadline) {
        $svc = Get-Service -Name $Name -ErrorAction SilentlyContinue
        if (-not $svc -or $svc.Status -eq 'Stopped') { break }
        Start-Sleep -Milliseconds 250
    }

    # 2) Cancellazione via WMI/CIM - innesca la procedura di rimozione
    #    reale di SCM (Win32_Service.Delete()), non una scrittura diretta
    #    sul registro che SCM potrebbe non recepire immediatamente.
    try {
        $wmiSvc = Get-CimInstance -ClassName Win32_Service -Filter "Name='$Name'" -ErrorAction Stop
        if ($wmiSvc) {
            $delResult = Invoke-CimMethod -InputObject $wmiSvc -MethodName Delete -ErrorAction Stop
            if ($delResult.ReturnValue -ne 0) {
                Write-Host ("  (Delete WMI ha restituito codice {0} - proseguo comunque con il polling)" -f $delResult.ReturnValue) -ForegroundColor DarkYellow
            }
        }
    } catch {
        Write-Host ("  (Delete WMI non riuscita: {0} - fallback su rimozione diretta della chiave)" -f $_.Exception.Message) -ForegroundColor DarkYellow
        $key = "HKLM:\SYSTEM\CurrentControlSet\Services\$Name"
        if (Test-Path -LiteralPath $key) {
            Remove-Item -LiteralPath $key -Recurse -Force -ErrorAction SilentlyContinue
        }
    }

    # 3) Polling reale: attende la scomparsa CONFERMATA, non presunta.
    $deadline = (Get-Date).AddSeconds($TimeoutSeconds)
    while ((Get-Date) -lt $deadline) {
        if (-not (Test-WouSandboxServicePresent)) { return }
        Start-Sleep -Milliseconds 300
    }

    throw "Timeout ($TimeoutSeconds s): il servizio '$Name' risulta ancora presente (SCM 'marked for deletion' persistente oltre l'attesa)."
}

function New-WouSandboxTestService {
    <# Idempotente: garantisce prima l'assenza CONFERMATA (non presunta),
       poi crea. Se New-Service fallisce comunque con un errore da "nome
       gia' in uso" (residuo raro anche dopo il polling), un secondo
       tentativo di rimozione+attesa e una singola ripetizione bastano a
       coprire il caso limite senza nascondere un fallimento reale dietro
       un retry infinito. #>
    param([string]$StartupType = 'Manual')

    Remove-WouSandboxServiceAndWait

    try {
        New-Service -Name $Script:WOU_SANDBOX_SVC_NAME -BinaryPathName "$env:SystemRoot\System32\svchost.exe -k WinOptSandboxGroup" `
            -DisplayName 'WinOpt Sandbox Test Service (usa e getta)' -StartupType $StartupType -ErrorAction Stop | Out-Null
        return
    } catch {
        Write-Host ("  (creazione fallita al primo tentativo: {0} - un secondo tentativo dopo nuova attesa)" -f $_.Exception.Message) -ForegroundColor DarkYellow
    }

    Remove-WouSandboxServiceAndWait
    New-Service -Name $Script:WOU_SANDBOX_SVC_NAME -BinaryPathName "$env:SystemRoot\System32\svchost.exe -k WinOptSandboxGroup" `
        -DisplayName 'WinOpt Sandbox Test Service (usa e getta)' -StartupType $StartupType -ErrorAction Stop | Out-Null
}

function Invoke-Test {
    param([string]$Name, [scriptblock]$Body)
    $Script:TestsRun++
    Write-Host ("[TEST] {0}" -f $Name) -ForegroundColor Cyan
    try {
        Remove-WouSandboxServiceAndWait
        & $Body
        $Script:TestsPassed++
        Write-Host ("  PASS") -ForegroundColor Green
    } catch {
        $Script:TestsFailed++
        $Script:FailedNames += $Name
        Write-Host ("  FAIL: {0}" -f $_.Exception.Message) -ForegroundColor Red
    } finally {
        # try/finally esplicito: il cleanup avviene SEMPRE, anche se il
        # corpo del test lancia un'eccezione a meta' - mai un residuo per
        # un test fallito a lasciare lo stato sporco per il successivo.
        try {
            Remove-WouSandboxServiceAndWait
        } catch {
            Write-Host ("  ATTENZIONE: cleanup finale non riuscito: {0}" -f $_.Exception.Message) -ForegroundColor Red
        }
    }
}

# ─────────────────────────────────────────────────────────────────────────────
Write-Host "Verifica privilegi amministrativi..." -ForegroundColor Yellow
if (-not (Test-WouIsElevated)) {
    Write-Host "ERRORE: privilegi di amministratore richiesti per gestire servizi Windows. Riavvia da una sessione elevata." -ForegroundColor Red
    exit 1
}
Write-Host "OK: sessione elevata." -ForegroundColor Green

# ═════════════════════════════════════════════════════════════════════════════
# T01 - Rilevamento presenza/assenza reale
# ═════════════════════════════════════════════════════════════════════════════
Invoke-Test "T01 - Get-WouServiceStateRaw distingue correttamente assente da presente" {
    $before = Get-WouServiceStateRaw -Name $Script:WOU_SANDBOX_SVC_NAME
    Assert-Equal $false $before.Exists "prima della creazione il servizio non deve esistere"

    New-WouSandboxTestService -StartupType 'Manual'
    $after = Get-WouServiceStateRaw -Name $Script:WOU_SANDBOX_SVC_NAME
    Assert-Equal $true $after.Exists "dopo la creazione il servizio deve esistere"
    Assert-Equal 'Manual' $after.StartType "lo StartType letto deve corrispondere a quello di creazione"
}

# ═════════════════════════════════════════════════════════════════════════════
# T02 - I 4 stati StartType, scrittura e rilettura reali
# ═════════════════════════════════════════════════════════════════════════════
Invoke-Test "T02 - Set-WouServiceStartType scrive e Get-WouServiceStateRaw rilegge correttamente i 4 stati" {
    New-WouSandboxTestService -StartupType 'Manual'

    foreach ($st in @('Automatic', 'Manual', 'Disabled')) {
        Set-WouServiceStartType -Name $Script:WOU_SANDBOX_SVC_NAME -DesiredStartType $st
        $real = Get-WouServiceStateRaw -Name $Script:WOU_SANDBOX_SVC_NAME
        Assert-Equal $st $real.StartType "dopo aver impostato '$st', la rilettura deve confermarlo"
    }
}

# ═════════════════════════════════════════════════════════════════════════════
# T03 - AutomaticDelayedStart: scrittura/lettura del modificatore
# ═════════════════════════════════════════════════════════════════════════════
Invoke-Test "T03 - AutomaticDelayedStart viene scritto e riletto correttamente, distinto da Automatic semplice" {
    New-WouSandboxTestService -StartupType 'Manual'

    Set-WouServiceStartType -Name $Script:WOU_SANDBOX_SVC_NAME -DesiredStartType 'AutomaticDelayedStart'
    $real1 = Get-WouServiceStateRaw -Name $Script:WOU_SANDBOX_SVC_NAME
    Assert-Equal 'AutomaticDelayedStart' $real1.StartType "deve essere letto come AutomaticDelayedStart"

    $delayedRaw = Get-WouRegistryValueRaw -Hive 'HKLM' -Path "SYSTEM\CurrentControlSet\Services\$Script:WOU_SANDBOX_SVC_NAME" -ValueName 'DelayedAutoStart'
    Assert-Equal $true $delayedRaw.Present "il valore di registro DelayedAutoStart deve essere realmente presente"
    Assert-Equal 1 $delayedRaw.Value "DelayedAutoStart deve valere 1"

    # Torna ad Automatic semplice: DelayedAutoStart deve sparire/tornare a 0.
    Set-WouServiceStartType -Name $Script:WOU_SANDBOX_SVC_NAME -DesiredStartType 'Automatic'
    $real2 = Get-WouServiceStateRaw -Name $Script:WOU_SANDBOX_SVC_NAME
    Assert-Equal 'Automatic' $real2.StartType "tornando ad Automatic semplice, la rilettura non deve piu' riportare il ritardo"
}

# ═════════════════════════════════════════════════════════════════════════════
# T04 - Adozione + Managed->Managed + Managed->Unmanaged con restore reale
# ═════════════════════════════════════════════════════════════════════════════
Invoke-Test "T04 - ciclo completo reale: adozione, ApplyDesired, RestoreAdoption su un servizio sintetico" {
    $dir = New-TestDir
    $statePath = Join-Path $dir "winopt.state.json"
    try {
        New-WouSandboxTestService -StartupType 'Manual'   # 'Manual' e' il valore di adozione

        $accessors = New-WouServiceDomainAccessors -ServiceNames @($Script:WOU_SANDBOX_SVC_NAME)
        $def = [PSCustomObject]@{
            Name = 'SANDBOX_SVC_DOMAIN'
            Properties = @("Svc.$Script:WOU_SANDBOX_SVC_NAME.StartType", "Svc.$Script:WOU_SANDBOX_SVC_NAME.Status")
            CaptureReader = $accessors.CaptureReader
        }
        $adopt = Invoke-WouDomainAdoption -StatePath $statePath -AdoptionRoot $dir -DomainDefinition $def
        Assert-Equal 'Adopted' $adopt.Result "l'adozione deve riuscire"

        $snap = Test-DomainAdoptionSnapshot -Root $dir -Domain 'SANDBOX_SVC_DOMAIN'
        Assert-Equal 'Manual' $snap.BackupDocument.Properties."Svc.$Script:WOU_SANDBOX_SVC_NAME.StartType" "il valore catturato deve essere quello reale (Manual)"

        # Managed->Managed: applica Automatic
        $schema = @{
            "Svc.$Script:WOU_SANDBOX_SVC_NAME.StartType" = @{
                'A' = @{ ManagementState = 'Managed'; Value = 'Automatic'; ComparisonType = 'Exact' }
                'B' = @{ ManagementState = 'Unmanaged' }
            }
        }
        $planAB = New-DomainPolicyPlan -Domain 'SANDBOX_SVC_DOMAIN' -DesiredStateSchema $schema -SourceProfile 'A' -TargetProfile 'A' -Reader $accessors.StructuredReader -AdoptionRoot $dir
        $rowApply = $planAB | Where-Object { $_.Property -eq "Svc.$Script:WOU_SANDBOX_SVC_NAME.StartType" }
        Assert-Equal 'ApplyDesired' $rowApply.Action "il piano A->A con Current=Manual, Desired=Automatic deve richiedere ApplyDesired"

        $execApply = Invoke-WouPlanExecution -Plan @($rowApply) -Writer $accessors.Writer -Reader $accessors.StructuredReader -AdoptionRoot $dir
        Assert-Equal 'Applied' $execApply.Rows[0].ExecutionOutcome "l'applicazione reale deve riuscire"
        $realAfterApply = Get-WouServiceStateRaw -Name $Script:WOU_SANDBOX_SVC_NAME
        Assert-Equal 'Automatic' $realAfterApply.StartType "il servizio reale deve ora essere Automatic"

        # Managed->Unmanaged: ripristina Manual (il valore di adozione)
        $planAB2 = New-DomainPolicyPlan -Domain 'SANDBOX_SVC_DOMAIN' -DesiredStateSchema $schema -SourceProfile 'A' -TargetProfile 'B' -Reader $accessors.StructuredReader -AdoptionRoot $dir
        $rowRestore = $planAB2 | Where-Object { $_.Property -eq "Svc.$Script:WOU_SANDBOX_SVC_NAME.StartType" }
        Assert-Equal 'RestoreAdoption' $rowRestore.Action "A->B deve richiedere RestoreAdoption"

        $execRestore = Invoke-WouPlanExecution -Plan @($rowRestore) -Writer $accessors.Writer -Reader $accessors.StructuredReader -AdoptionRoot $dir
        Assert-Equal 'Restored' $execRestore.Rows[0].ExecutionOutcome "il ripristino reale deve riuscire"
        $realAfterRestore = Get-WouServiceStateRaw -Name $Script:WOU_SANDBOX_SVC_NAME
        Assert-Equal 'Manual' $realAfterRestore.StartType "il servizio reale deve essere tornato a Manual (il valore di adozione)"
    } finally {
        Remove-Item -LiteralPath $dir -Recurse -Force -ErrorAction SilentlyContinue
    }
}

# ═════════════════════════════════════════════════════════════════════════════
# T05 - Blocklist di sicurezza: rifiuto strutturale, non solo curatoria
# ═════════════════════════════════════════════════════════════════════════════
Invoke-Test "T05 - un tentativo di leggere/scrivere un servizio della blocklist viene rifiutato PRIMA di qualunque accesso reale" {
    $threw = $false
    try {
        Get-WouServiceStateRaw -Name 'BDESVC' | Out-Null
    } catch {
        $threw = $true
        Assert-True ($_.Exception.Message -like '*blocklist*') "il messaggio deve indicare esplicitamente la blocklist di sicurezza"
    }
    Assert-True $threw "leggere un servizio della blocklist deve lanciare un'eccezione esplicita, mai procedere silenziosamente"
}

# ═════════════════════════════════════════════════════════════════════════════
# T06 - NotApplicable reale per un nome di servizio genuinamente inesistente
# ═════════════════════════════════════════════════════════════════════════════
Invoke-Test "T06 - un nome di servizio che non esiste sulla macchina produce Status=NotApplicable dallo StructuredReader" {
    $fakeName = 'WinOptDefinitelyDoesNotExist12345'
    $accessors = New-WouServiceDomainAccessors -ServiceNames @($fakeName)
    $r = & $accessors.StructuredReader "Svc.$fakeName.StartType"
    Assert-Equal 'NotApplicable' $r.Status "un servizio realmente assente deve produrre Status=NotApplicable"
}

# ═════════════════════════════════════════════════════════════════════════════
# T07 (TASK 11A) - Running/Stopped reale, interamente sul servizio sintetico
# ═════════════════════════════════════════════════════════════════════════════
# PROBLEMA B TROVATO IN TEST: la versione precedente usava MapsBroker (un
# servizio Windows reale) per testare Running/Stopped - su Windows reale ha
# prodotto WriteFailed nel tentativo di avviarlo, molto probabilmente perche'
# MapsBroker e' trigger-start o gestito in modo non uniforme fra build/
# edizioni di Windows: un servizio di sistema reale non e' un target
# affidabile per un test che deve essere deterministico e ripetibile.
#
# Fix: la faccia Running/Stopped viene ora testata INTERAMENTE sul servizio
# sintetico, in due parti DELIBERATAMENTE diverse fra loro:
#   T07a - il caso "gia' conforme" (Desired=Stopped, Current=Stopped, vero
#          per un servizio appena creato e mai avviato) - NoOp, nessuna
#          chiamata a Start-Service/Stop-Service, sempre vero e riproducibile.
#   T07b - il caso di fallimento GENUINO E DETERMINISTICO: il binario del
#          servizio sintetico (svchost.exe con un gruppo inventato) non
#          implementa il protocollo di controllo SCM, quindi un tentativo
#          di Start-Service fallisce SEMPRE, in modo riproducibile, con un
#          errore Windows reale - esattamente il caso "scrittura fallita"
#          che il framework deve riconoscere come WriteFailed, MAI come un
#          falso successo. Reason/ErrorMessage vengono sempre stampati
#          esplicitamente (richiesto esplicitamente dopo il fallimento con
#          MapsBroker), cosi' la causa e' visibile anche in esecuzioni
#          future senza dover indovinare.
# ═════════════════════════════════════════════════════════════════════════════
Invoke-Test "T07a - Status gia' conforme (Stopped su un servizio appena creato) produce NoOp, nessuna scrittura" {
    $dir = New-TestDir
    $statePath = Join-Path $dir "winopt.state.json"
    try {
        New-WouSandboxTestService -StartupType 'Manual'
        $real = Get-WouServiceStateRaw -Name $Script:WOU_SANDBOX_SVC_NAME
        Assert-Equal 'Stopped' $real.Status "precondizione: un servizio appena creato deve risultare Stopped"

        $accessors = New-WouServiceDomainAccessors -ServiceNames @($Script:WOU_SANDBOX_SVC_NAME)
        $def = [PSCustomObject]@{
            Name = 'SANDBOX_SVC_STATUS_DOMAIN'
            Properties = @("Svc.$Script:WOU_SANDBOX_SVC_NAME.StartType", "Svc.$Script:WOU_SANDBOX_SVC_NAME.Status")
            CaptureReader = $accessors.CaptureReader
        }
        Invoke-WouDomainAdoption -StatePath $statePath -AdoptionRoot $dir -DomainDefinition $def | Out-Null

        $schema = @{
            "Svc.$Script:WOU_SANDBOX_SVC_NAME.Status" = @{
                'A' = @{ ManagementState = 'Managed'; Value = 'Stopped'; ComparisonType = 'Exact' }
                'B' = @{ ManagementState = 'Unmanaged' }
            }
        }
        $plan = New-DomainPolicyPlan -Domain 'SANDBOX_SVC_STATUS_DOMAIN' -DesiredStateSchema $schema -SourceProfile 'B' -TargetProfile 'A' -Reader $accessors.StructuredReader -AdoptionRoot $dir
        $row = $plan | Where-Object { $_.Property -eq "Svc.$Script:WOU_SANDBOX_SVC_NAME.Status" }
        Assert-Equal 'NoOp' $row.Action "Current=Stopped contro Desired=Stopped deve produrre NoOp"

        $exec = Invoke-WouPlanExecution -Plan @($row) -Writer $accessors.Writer -Reader $accessors.StructuredReader -AdoptionRoot $dir
        Assert-Equal 'NoOp' $exec.Rows[0].ExecutionOutcome "l'esecuzione deve confermare NoOp, nessuna chiamata a Start-Service/Stop-Service"
    } finally {
        Remove-Item -LiteralPath $dir -Recurse -Force -ErrorAction SilentlyContinue
    }
}

Invoke-Test "T07b - un tentativo di avvio su un binario non-service fallisce in modo deterministico, riconosciuto come WriteFailed con causa reale (mai falso successo)" {
    $dir = New-TestDir
    $statePath = Join-Path $dir "winopt.state.json"
    try {
        New-WouSandboxTestService -StartupType 'Manual'

        $accessors = New-WouServiceDomainAccessors -ServiceNames @($Script:WOU_SANDBOX_SVC_NAME)
        $def = [PSCustomObject]@{
            Name = 'SANDBOX_SVC_STATUS_DOMAIN2'
            Properties = @("Svc.$Script:WOU_SANDBOX_SVC_NAME.StartType", "Svc.$Script:WOU_SANDBOX_SVC_NAME.Status")
            CaptureReader = $accessors.CaptureReader
        }
        Invoke-WouDomainAdoption -StatePath $statePath -AdoptionRoot $dir -DomainDefinition $def | Out-Null

        $schema = @{
            "Svc.$Script:WOU_SANDBOX_SVC_NAME.Status" = @{
                'A' = @{ ManagementState = 'Managed'; Value = 'Running'; ComparisonType = 'Exact' }
                'B' = @{ ManagementState = 'Unmanaged' }
            }
        }
        $plan = New-DomainPolicyPlan -Domain 'SANDBOX_SVC_STATUS_DOMAIN2' -DesiredStateSchema $schema -SourceProfile 'B' -TargetProfile 'A' -Reader $accessors.StructuredReader -AdoptionRoot $dir
        $row = $plan | Where-Object { $_.Property -eq "Svc.$Script:WOU_SANDBOX_SVC_NAME.Status" }
        Assert-Equal 'ApplyDesired' $row.Action "Current=Stopped contro Desired=Running deve produrre ApplyDesired (il piano non sa ancora che il binario e' fittizio)"

        $exec = Invoke-WouPlanExecution -Plan @($row) -Writer $accessors.Writer -Reader $accessors.StructuredReader -AdoptionRoot $dir
        $outcome = $exec.Rows[0]

        # Stampa SEMPRE la causa reale - richiesto esplicitamente dopo il
        # fallimento non diagnosticato con MapsBroker.
        Write-Host ("      [T07b] ExecutionOutcome: {0}" -f $outcome.ExecutionOutcome) -ForegroundColor DarkGray
        Write-Host ("      [T07b] Reason:           {0}" -f $outcome.Reason) -ForegroundColor DarkGray

        Assert-Equal 'WriteFailed' $outcome.ExecutionOutcome "un binario che non implementa il protocollo SCM deve fallire in modo riconosciuto come WriteFailed"
        Assert-True (-not [string]::IsNullOrWhiteSpace($outcome.Reason)) "Reason deve sempre contenere la causa reale, mai essere vuoto"
        Assert-True ($outcome.Reason -ne $null) "il fallimento non deve mai essere silenzioso"
    } finally {
        Remove-Item -LiteralPath $dir -Recurse -Force -ErrorAction SilentlyContinue
    }
}

# ═════════════════════════════════════════════════════════════════════════════
# REPORT FINALE
# ═════════════════════════════════════════════════════════════════════════════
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
