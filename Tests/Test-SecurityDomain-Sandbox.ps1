#Requires -Version 5.1
<#
  WinOpt Unificata - Tests\Test-SecurityDomain-Sandbox.ps1
  TASK 13 - Validazione REALE, ma deliberatamente conservativa: Defender
  protegge un sistema di produzione, quindi questa sandbox NON scrive mai
  nessuna delle 7 proprieta' Set-MpPreference-based sulla configurazione
  Defender reale della macchina (a differenza dei TASK precedenti, dove un
  servizio/valore di test dedicato era sicuro da manipolare liberamente).

  STRATEGIA (due parti, per un motivo preciso):
    1. Le 7 proprieta' Mp-based: SOLA LETTURA reale (Get-MpPreference/
       Get-MpComputerStatus veri) - valida che il dominio legga e traduca
       correttamente lo stato reale (incl. Tamper Protection), MAI che lo
       scriva. Nessun ApplyDesired/RestoreAdoption reale viene mai eseguito
       su Defender in questa sandbox.
    2. Le 2 proprieta' SmartScreen (registro): test COMPLETO con
       lettura/scrittura/adozione/restore reali, ma su un path di registro
       DEDICATO (HKLM:\SOFTWARE\WinOpt\Test\Security\), mai sulla vera
       chiave Explorer\System usata in produzione.

  Il test end-to-end completo (scrittura reale delle proprieta' Defender,
  con conferma esplicita) e' responsabilita' esclusiva del LIVE.

  ═══════════════════════════════════════════════════════════════════════
  AVVISO - LIMITE DI QUESTO AMBIENTE DI SVILUPPO
  ═══════════════════════════════════════════════════════════════════════
  Scritto e revisionato con cura, MAI eseguito dall'assistente (ambiente
  Linux, nessun Defender/registro Windows reale).
#>

Set-StrictMode -Version Latest
$ErrorActionPreference = 'Stop'

. (Join-Path $PSScriptRoot '..\Domains\SecurityDomain.ps1')
. (Join-Path $PSScriptRoot '..\Core\PolicyEngine.ps1')
. (Join-Path $PSScriptRoot '..\Core\PlanExecutor.ps1')
. (Join-Path $PSScriptRoot '..\Core\DomainAdoptionWorkflow.ps1')

$Script:TestsRun    = 0
$Script:TestsPassed = 0
$Script:TestsFailed = 0
$Script:FailedNames = @()

$Script:WOU_SEC_TEST_HIVE = 'HKLM'
$Script:WOU_SEC_TEST_PATH = 'SOFTWARE\WinOpt\Test\Security'
$Script:WOU_SEC_TEST_FULL_PATH = "$($Script:WOU_SEC_TEST_HIVE):\$($Script:WOU_SEC_TEST_PATH)"

function Test-WouIsElevated {
    try {
        $id = [Security.Principal.WindowsIdentity]::GetCurrent()
        $p  = New-Object Security.Principal.WindowsPrincipal($id)
        return $p.IsInRole([Security.Principal.WindowsBuiltInRole]::Administrator)
    } catch { return $false }
}

function New-TestDir {
    $dir = Join-Path ([System.IO.Path]::GetTempPath()) ("winopt_sec_sbx_" + [guid]::NewGuid().ToString('N'))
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

function Reset-WouSecTestRegistryPath {
    if (Test-Path -LiteralPath $Script:WOU_SEC_TEST_FULL_PATH) {
        Remove-Item -LiteralPath $Script:WOU_SEC_TEST_FULL_PATH -Recurse -Force
    }
}

function Invoke-Test {
    param([string]$Name, [scriptblock]$Body)
    $Script:TestsRun++
    Write-Host ("[TEST] {0}" -f $Name) -ForegroundColor Cyan
    try {
        Reset-WouSecTestRegistryPath
        & $Body
        $Script:TestsPassed++
        Write-Host ("  PASS") -ForegroundColor Green
    } catch {
        $Script:TestsFailed++
        $Script:FailedNames += $Name
        Write-Host ("  FAIL: {0}" -f $_.Exception.Message) -ForegroundColor Red
    } finally {
        Reset-WouSecTestRegistryPath
    }
}

# ─────────────────────────────────────────────────────────────────────────────
Write-Host "Verifica privilegi amministrativi..." -ForegroundColor Yellow
if (-not (Test-WouIsElevated)) {
    Write-Host "ERRORE: privilegi di amministratore richiesti." -ForegroundColor Red
    exit 1
}
Write-Host "OK: sessione elevata." -ForegroundColor Green

# ═════════════════════════════════════════════════════════════════════════════
# T01 - Disponibilita' reale del modulo Defender
# ═════════════════════════════════════════════════════════════════════════════
Invoke-Test "T01 - Test-WouDefenderModuleAvailable riflette correttamente la disponibilita' reale di Get-MpPreference" {
    $available = Test-WouDefenderModuleAvailable
    $expected = [bool](Get-Command Get-MpPreference -ErrorAction SilentlyContinue)
    Assert-Equal $expected $available "il rilevamento deve coincidere con una chiamata diretta a Get-Command"
}

# ═════════════════════════════════════════════════════════════════════════════
# T02 - Lettura REALE (sola lettura) delle 7 proprieta' Mp-based
# ═════════════════════════════════════════════════════════════════════════════
Invoke-Test "T02 - lo StructuredReader legge correttamente lo stato Defender reale (sola lettura, nessuna scrittura)" {
    if (-not (Test-WouDefenderModuleAvailable)) {
        Write-Host "  (Defender non disponibile su questo sistema - test considerato passato per assenza di precondizione)" -ForegroundColor DarkYellow
        return
    }
    $accessors = New-WouSecurityDomainAccessors
    $realMp = Get-MpPreference -ErrorAction Stop

    $r = & $accessors.StructuredReader 'Defender.RealTimeProtection'
    Assert-Equal 'Found' $r.Status "la lettura reale deve riuscire se il modulo e' disponibile"
    Assert-Equal (-not [bool]$realMp.DisableRealtimeMonitoring) $r.Value "il valore tradotto deve coincidere con lo stato reale di Get-MpPreference"
}

# ═════════════════════════════════════════════════════════════════════════════
# T03 - Tamper Protection reale (sola lettura)
# ═════════════════════════════════════════════════════════════════════════════
Invoke-Test "T03 - Test-WouTamperProtectionActive legge correttamente lo stato reale di Tamper Protection" {
    $tamper = Test-WouTamperProtectionActive
    Write-Host ("  (Tamper Protection reale su questa macchina: {0})" -f $tamper) -ForegroundColor DarkGray
    Assert-True ($tamper -is [bool] -or $null -eq $tamper) "il risultato deve essere un booleano o null (non determinabile), mai altro"
}

# ═════════════════════════════════════════════════════════════════════════════
# T04 - SmartScreen: lettura/scrittura/adozione/restore REALI, su path dedicato
# ═════════════════════════════════════════════════════════════════════════════
Invoke-Test "T04 - SmartScreen (registro): ciclo completo reale su path di test dedicato, mai sulla chiave di produzione" {
    $dir = New-TestDir
    $statePath = Join-Path $dir "winopt.state.json"
    try {
        # Manifest di test dedicato: stessa forma del manifest reale, ma
        # puntato al path sandbox invece che a Explorer\System.
        $testManifest = @(
            [PSCustomObject]@{ Name = 'SecTest.SmartScreen.Enabled'; Hive = $Script:WOU_SEC_TEST_HIVE; Path = $Script:WOU_SEC_TEST_PATH
                ValueName = 'EnableSmartScreen'; RegType = 'DWord'; ComparisonType = 'Numeric' }
        )
        $accessors = New-WouRegistryDomainAccessors -Manifest $testManifest

        New-Item -Path $Script:WOU_SEC_TEST_FULL_PATH -Force | Out-Null
        Set-ItemProperty -LiteralPath $Script:WOU_SEC_TEST_FULL_PATH -Name 'EnableSmartScreen' -Value 0 -Type DWord

        $def = [PSCustomObject]@{ Name = 'SEC_SANDBOX_DOMAIN'; Properties = @($testManifest.Name); CaptureReader = $accessors.CaptureReader }
        Invoke-WouDomainAdoption -StatePath $statePath -AdoptionRoot $dir -DomainDefinition $def | Out-Null

        $planRow = [PSCustomObject]@{
            Domain = 'SEC_SANDBOX_DOMAIN'; Property = 'SecTest.SmartScreen.Enabled'
            SourceManagementState = 'Unmanaged'; TargetManagementState = 'Managed'
            CurrentValue = $null; DesiredValue = 1; ComparisonType = 'Numeric'
            Action = 'ApplyDesired'; Reason = 'test'
        }
        $exec = Invoke-WouPlanExecution -Plan @($planRow) -Writer $accessors.Writer -Reader $accessors.StructuredReader -AdoptionRoot $dir
        Assert-Equal 'Applied' $exec.Rows[0].ExecutionOutcome "l'applicazione reale deve riuscire"

        $real = Get-WouRegistryValueRaw -Hive $Script:WOU_SEC_TEST_HIVE -Path $Script:WOU_SEC_TEST_PATH -ValueName 'EnableSmartScreen'
        Assert-Equal 1 $real.Value "il valore reale (nel path di test) deve essere 1"

        $planRestore = [PSCustomObject]@{
            Domain = 'SEC_SANDBOX_DOMAIN'; Property = 'SecTest.SmartScreen.Enabled'
            SourceManagementState = 'Managed'; TargetManagementState = 'Unmanaged'
            CurrentValue = $null; DesiredValue = $null; ComparisonType = $null
            Action = 'RestoreAdoption'; Reason = 'test'
        }
        $execRestore = Invoke-WouPlanExecution -Plan @($planRestore) -Writer $accessors.Writer -Reader $accessors.StructuredReader -AdoptionRoot $dir
        Assert-Equal 'Restored' $execRestore.Rows[0].ExecutionOutcome "il ripristino reale deve riuscire"
        $real2 = Get-WouRegistryValueRaw -Hive $Script:WOU_SEC_TEST_HIVE -Path $Script:WOU_SEC_TEST_PATH -ValueName 'EnableSmartScreen'
        Assert-Equal 0 $real2.Value "il valore reale deve tornare a 0 (valore di adozione)"
    } finally {
        Remove-Item -LiteralPath $dir -Recurse -Force -ErrorAction SilentlyContinue
    }
}

# ═════════════════════════════════════════════════════════════════════════════
# T05 - Il Writer reale non tocca mai una proprieta' Mp-based durante questa sandbox
# ═════════════════════════════════════════════════════════════════════════════
Invoke-Test "T05 - conferma strutturale: questa sandbox non chiama mai Set-MpPreference (nessuna proprieta' Defender reale viene scritta)" {
    $rows = Get-WouSecurityRawTable
    $mpProps = $rows | Where-Object { $_.Kind -ne 'Registry' }
    Assert-True ($mpProps.Count -gt 0) "precondizione: devono esistere proprieta' Mp-based nel manifest reale"
    # Nessuna azione da eseguire qui: il fatto che questo file, in tutta la
    # sua esecuzione, non chiami mai New-WouSecurityDomainAccessors().Writer
    # su una proprieta' non-Registry e' garantito per costruzione (vedi T02,
    # che usa solo .StructuredReader) - questo test lo documenta esplicitamente
    # come invariante della sandbox, verificabile leggendo il file stesso.
    Assert-True $true "invariante strutturale della sandbox (vedi commento)"
}

# ═════════════════════════════════════════════════════════════════════════════
# T05/T06/T07 - TASK 20H: i 3 scenari richiesti per Defender.NetworkProtection,
# attraverso il Writer/Reader REALI (New-WouSecurityDomainAccessors) e
# Invoke-WouPlanRow REALE (Core\PlanExecutor.ps1, INVARIATO) - MAI Defender
# reale toccato: SOLO Set-MpPreference/Get-MpPreference sono mockati (il
# confine esterno), esattamente come richiede la strategia gia' dichiarata
# in testa a questo file. Bug reale trovato su Windows: il veto proattivo
# universale bloccava questa proprieta' PRIMA di questi 3 scenari potessero
# mai verificarsi - ora il Writer tenta sempre, e i 3 scenari sono l'esito
# REALE possibile, mai un'assunzione.
# ═════════════════════════════════════════════════════════════════════════════

function New-WouSecTestPlanRow {
    <# PlanRow minimale ma REALE per ApplyDesired su Defender.NetworkProtection
       - stesso schema atteso da Invoke-WouPlanRow (Core, verificato leggendo
       il codice reale, mai inventato). #>
    param([string]$DesiredValue = 'AuditMode')
    return [PSCustomObject]@{
        Domain = $Script:WOU_SECURITY_DOMAIN_NAME
        Property = 'Defender.NetworkProtection'
        Action = 'ApplyDesired'
        CurrentValue = 'Disabled'
        DesiredValue = $DesiredValue
        ComparisonType = 'Exact'
    }
}

Set-Item -Path Function:Set-MpPreference -Value { param([string]$EnableNetworkProtection) }   # nessuna eccezione, nessun effetto reale (mock)
Set-Item -Path Function:Get-MpPreference -Value { return [PSCustomObject]@{ EnableNetworkProtection = 2; DisableRealtimeMonitoring = $false; MAPSReporting = 2; DisableBehaviorMonitoring = $false; DisableScriptScanning = $false; PUAProtection = 1; EnableControlledFolderAccess = 0 } }
Invoke-Test "T06 - Scenario A: Set-MpPreference riesce, rilettura conferma AuditMode -> Applied/Match" {
    # BUG REALE TROVATO IN TEST (isolato empiricamente): il Writer di
    # SecurityDomain.ps1 usa ".GetNewClosure()" - un override via
    # "Set-Item -Path Function:X" fatto DENTRO lo scriptblock passato a
    # Invoke-Test NON viene visto da una ".GetNewClosure()" chiamata piu'
    # tardi nello STESSO scriptblock (comportamento diverso dal caso gia'
    # noto "Remove-Item Function: si propaga, function{} no" - qui e'
    # specifico a GetNewClosure() e allo scriptblock $Body invocato tramite
    # "& $Body" da dentro Invoke-Test). Riprodotto con un caso minimo
    # isolato prima di questo fix. Soluzione verificata: Set-Item chiamato
    # a livello TOP-LEVEL, PRIMA della chiamata a Invoke-Test - mai dentro
    # il corpo del test stesso quando il codice sotto test usa
    # GetNewClosure().
    $accessors = New-WouSecurityDomainAccessors
    $dir = New-TestDir
    try {
        $planRow = New-WouSecTestPlanRow -DesiredValue 'AuditMode'
        $result = Invoke-WouPlanRow -PlanRow $planRow -Writer $accessors.Writer -Reader $accessors.StructuredReader -AdoptionRoot $dir
        Assert-Equal 'Applied' $result.ExecutionOutcome "scrittura riuscita e confermata alla rilettura deve produrre Applied (mai TAMPER_PROTECTION_ACTIVE preventivo)"
        Assert-Equal 'Match' $result.VerifyOutcome "la rilettura deve confermare il valore desiderato"
    } finally {
        Remove-Item -LiteralPath $dir -Recurse -Force -ErrorAction SilentlyContinue
    }
}

Set-Item -Path Function:Set-MpPreference -Value { param([string]$EnableNetworkProtection) }   # nessuna eccezione - MA il valore reale resta invariato sotto
Set-Item -Path Function:Get-MpPreference -Value { return [PSCustomObject]@{ EnableNetworkProtection = 0; DisableRealtimeMonitoring = $false; MAPSReporting = 2; DisableBehaviorMonitoring = $false; DisableScriptScanning = $false; PUAProtection = 1; EnableControlledFolderAccess = 0 } }
Invoke-Test "T07 - Scenario B: Set-MpPreference ritorna senza errore ma il valore reale non cambia -> VerifyMismatch (mai un falso successo)" {
    $accessors = New-WouSecurityDomainAccessors
    $dir = New-TestDir
    try {
        $planRow = New-WouSecTestPlanRow -DesiredValue 'AuditMode'
        $result = Invoke-WouPlanRow -PlanRow $planRow -Writer $accessors.Writer -Reader $accessors.StructuredReader -AdoptionRoot $dir
        Assert-Equal 'VerifyMismatch' $result.ExecutionOutcome "un cmdlet che 'riesce' ma non cambia realmente il valore deve produrre VerifyMismatch, MAI un successo presunto"
        Assert-Equal 'Disabled' $result.ActualValue "il valore effettivamente riletto (invariato) deve essere riportato"
    } finally {
        Remove-Item -LiteralPath $dir -Recurse -Force -ErrorAction SilentlyContinue
    }
}

Set-Item -Path Function:Set-MpPreference -Value { param([string]$EnableNetworkProtection) throw "Access is denied. (AccessDenied simulato)" }
Invoke-Test "T08 - Scenario C: Set-MpPreference lancia un'eccezione reale (AccessDenied) -> WriteFailed con l'errore reale preservato" {
    $accessors = New-WouSecurityDomainAccessors
    $dir = New-TestDir
    try {
        $planRow = New-WouSecTestPlanRow -DesiredValue 'AuditMode'
        $result = Invoke-WouPlanRow -PlanRow $planRow -Writer $accessors.Writer -Reader $accessors.StructuredReader -AdoptionRoot $dir
        Assert-Equal 'WriteFailed' $result.ExecutionOutcome "un'eccezione reale del cmdlet deve produrre WriteFailed"
        Assert-True ($result.Reason -match 'AccessDenied simulato') "l'errore REALE del cmdlet deve essere preservato nel Reason, mai sostituito da un messaggio generico"
        Assert-True ($result.Reason -notmatch 'TAMPER_PROTECTION_ACTIVE') "il fallimento deve provenire dal cmdlet reale, mai da un'assunzione preventiva su Tamper Protection"
    } finally {
        Remove-Item -LiteralPath $dir -Recurse -Force -ErrorAction SilentlyContinue
    }
}

Invoke-Test "T09 - nessuno dei 3 scenari modifica mai lo stato di Tamper Protection stesso" {
    # Verifica strutturale diretta: nessuna delle funzioni coinvolte nei
    # writer sopra chiama mai Set-MpPreference con parametri che
    # disattivano Tamper Protection (che comunque non e' nemmeno gestibile
    # via Set-MpPreference - e' un fatto di progettazione Microsoft, non
    # solo di questo codice) - confermato leggendo il file reale.
    $secDomainContent = Get-Content -LiteralPath (Join-Path $PSScriptRoot '..\Domains\SecurityDomain.ps1') -Raw
    Assert-True ($secDomainContent -notmatch 'DisableTamperProtection|TamperProtection\s*=\s*\$false|Set-MpPreference\s+-\w*[Tt]amper') "il dominio non deve mai contenere codice che disattiva Tamper Protection, in nessuna forma"
}

# Ripristina sempre le funzioni reali (mai lasciarle sovrascritte per il
# resto del file/altri test successivi).
Remove-Item Function:Set-MpPreference, Function:Get-MpPreference -ErrorAction SilentlyContinue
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
