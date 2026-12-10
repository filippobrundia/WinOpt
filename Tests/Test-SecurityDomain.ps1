#Requires -Version 5.1
<#
  WinOpt Unificata - Tests\Test-SecurityDomain.ps1
  TASK 13 - Test logici del manifest/schema del Security/Defender Domain.

  Dominio fittizio (nessun Get-MpPreference reale) ma manifest/schema REALI.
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

function New-TestDir {
    $dir = Join-Path ([System.IO.Path]::GetTempPath()) ("winopt_sec_test_" + [guid]::NewGuid().ToString('N'))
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

# ─────────────────────────────────────────────────────────────────────────────
# Sistema fittizio: simula Get-MpPreference/registro con stato + toggle
# ModuleAvailable/TamperActive iniettabili, per testare i percorsi
# NotApplicable/Unknown/Tamper senza un Defender reale.
# ─────────────────────────────────────────────────────────────────────────────
function New-FakeSecuritySystem {
    param(
        [hashtable]$InitialState = @{},
        [bool]$ModuleAvailable = $true,
        [Nullable[bool]]$TamperActive = $false,
        [string[]]$UnreadableProps = @()
    )
    $state = @{}
    foreach ($k in $InitialState.Keys) { $state[$k] = $InitialState[$k] }
    $writeLog = New-Object System.Collections.Generic.List[string]
    $manifest = Get-WouSecurityRawTable
    $findEntry = { param($n) foreach ($e in $manifest) { if ($e.Name -eq $n) { return $e } }; return $null }.GetNewClosure()

    $structuredReader = {
        param($PropertyName)
        $entry = & $findEntry $PropertyName
        if ($entry.Kind -eq 'Registry') {
            if ($state.ContainsKey($PropertyName)) { return [PSCustomObject]@{ Status = 'Found'; Value = $state[$PropertyName] } }
            return [PSCustomObject]@{ Status = 'NotFound'; Value = $null }
        }
        if (-not $ModuleAvailable) {
            return [PSCustomObject]@{ Status = 'NotApplicable'; Value = $null; ErrorMessage = 'modulo Defender non disponibile (fittizio)' }
        }
        if ($UnreadableProps -contains $PropertyName) {
            return [PSCustomObject]@{ Status = 'ReadError'; Value = $null; ErrorMessage = 'lettura fittizia fallita' }
        }
        if ($state.ContainsKey($PropertyName)) { return [PSCustomObject]@{ Status = 'Found'; Value = $state[$PropertyName] } }
        return [PSCustomObject]@{ Status = 'NotFound'; Value = $null }
    }.GetNewClosure()

    $captureReader = {
        $result = @{}
        foreach ($entry in $manifest) {
            if ($entry.Kind -ne 'Registry' -and -not $ModuleAvailable) {
                $result[$entry.Name] = New-WouNotPresentMarker
                continue
            }
            if ($state.ContainsKey($entry.Name)) { $result[$entry.Name] = $state[$entry.Name] }
            else { $result[$entry.Name] = New-WouNotPresentMarker }
        }
        return $result
    }.GetNewClosure()

    $writer = {
        param($PropertyName, $Value)
        $entry = & $findEntry $PropertyName
        if ($entry.Kind -ne 'Registry') {
            if (-not $ModuleAvailable) { throw "modulo non disponibile (fittizio)" }
            # TASK 20H: nessun veto proattivo su Tamper Protection - il
            # writer fittizio ora rispecchia il comportamento REALE
            # corretto (tenta sempre, mai una presunzione anticipata).
        }
        $writeLog.Add($PropertyName)
        if (Test-WouIsNotPresent -Value $Value) { $state.Remove($PropertyName); return }
        $state[$PropertyName] = $Value
    }.GetNewClosure()

    return [PSCustomObject]@{ State = $state; StructuredReader = $structuredReader; CaptureReader = $captureReader; Writer = $writer; WriteLog = $writeLog }
}

# ═════════════════════════════════════════════════════════════════════════════
# T01 - Struttura manifest/schema
# ═════════════════════════════════════════════════════════════════════════════
Invoke-Test "T01 - il manifest ha 9 proprieta', nomi univoci, campi validi" {
    $rows = Get-WouSecurityRawTable
    Assert-Equal 9 $rows.Count "il manifest deve avere esattamente 9 proprieta'"
    $names = $rows | Select-Object -ExpandProperty Name
    Assert-Equal $names.Count ($names | Select-Object -Unique).Count "nomi univoci"
    foreach ($row in $rows) {
        Assert-True (@('MpBoolean', 'MpEnum', 'Registry') -contains $row.Kind) "Kind valido per '$($row.Name)'"
    }
    $manifest = Get-WouSecurityPropertyNames
    $schema = Get-WouSecurityDesiredStateSchema
    Assert-Equal $manifest.Count $schema.Keys.Count "manifest e schema devono coincidere"
}

Invoke-Test "T01b - nessuna proprieta' Managed indebolisce mai la protezione (valori sempre 'attivi'/'massimi')" {
    $rows = Get-WouSecurityRawTable
    $weakValues = @($false, 'Disabled')
    foreach ($row in $rows) {
        foreach ($p in @('Perf', 'Bal', 'Agg')) {
            $v = $row.$p
            if ($null -ne $v) {
                Assert-True ($weakValues -notcontains $v) "'$($row.Name)'/'$p' non deve mai avere un valore che indebolisce la protezione (trovato '$v')"
            }
        }
    }
}

# ═════════════════════════════════════════════════════════════════════════════
# T02 - I22
# ═════════════════════════════════════════════════════════════════════════════
Invoke-Test "T02 - l'adozione cattura tutte e 9 le proprieta', inclusa CFA (mai Managed in nessun profilo)" {
    $dir = New-TestDir
    $statePath = Join-Path $dir "winopt.state.json"
    try {
        $sys = New-FakeSecuritySystem -InitialState @{
            'Defender.RealTimeProtection' = $true; 'Defender.CloudDeliveredProtection' = 'Advanced'
            'Defender.BehaviorMonitoring' = $true; 'Defender.ScriptScanning' = $true
            'Defender.PUAProtection' = 'Enabled'; 'Defender.NetworkProtection' = 'AuditMode'
            'Defender.ControlledFolderAccess' = 'Disabled'
            'Defender.SmartScreen.Enabled' = 1; 'Defender.SmartScreen.Level' = 'Block'
        }
        $def = [PSCustomObject]@{ Name = $Script:WOU_SECURITY_DOMAIN_NAME; Properties = Get-WouSecurityPropertyNames; CaptureReader = $sys.CaptureReader }
        $adopt = Invoke-WouDomainAdoption -StatePath $statePath -AdoptionRoot $dir -DomainDefinition $def
        Assert-Equal 'Adopted' $adopt.Result "l'adozione deve riuscire"
        $snap = Test-DomainAdoptionSnapshot -Root $dir -Domain $Script:WOU_SECURITY_DOMAIN_NAME
        Assert-Equal 9 $snap.BackupDocument.PropertyCount "devono essere catturate tutte e 9 le proprieta', CFA inclusa"
    } finally {
        Remove-Item -LiteralPath $dir -Recurse -Force -ErrorAction SilentlyContinue
    }
}

# ═════════════════════════════════════════════════════════════════════════════
# T03 - PUA / Cloud / Network Protection (enum string)
# ═════════════════════════════════════════════════════════════════════════════
Invoke-Test "T03 - PUA/Cloud/NetworkProtection confrontano correttamente i valori enum come stringhe" {
    $sys = New-FakeSecuritySystem -InitialState @{ 'Defender.PUAProtection' = 'AuditMode'; 'Defender.CloudDeliveredProtection' = 'Basic'; 'Defender.NetworkProtection' = 'Disabled' }
    $rPua = Invoke-DomainPropertyVerify -Domain 'D' -Property 'Defender.PUAProtection' -ExpectedValue 'Enabled' -Reader $sys.StructuredReader -ComparisonType 'Exact'
    $rCloud = Invoke-DomainPropertyVerify -Domain 'D' -Property 'Defender.CloudDeliveredProtection' -ExpectedValue 'Advanced' -Reader $sys.StructuredReader -ComparisonType 'Exact'
    $rNet = Invoke-DomainPropertyVerify -Domain 'D' -Property 'Defender.NetworkProtection' -ExpectedValue 'AuditMode' -Reader $sys.StructuredReader -ComparisonType 'Exact'
    Assert-Equal 'Mismatch' $rPua.Outcome "AuditMode reale contro Enabled desiderato deve essere Mismatch"
    Assert-Equal 'Mismatch' $rCloud.Outcome "Basic reale contro Advanced desiderato deve essere Mismatch"
    Assert-Equal 'Mismatch' $rNet.Outcome "Disabled reale contro AuditMode desiderato deve essere Mismatch"
}

# ═════════════════════════════════════════════════════════════════════════════
# T04 - ASR: assente per motivazione esplicita
# ═════════════════════════════════════════════════════════════════════════════
Invoke-Test "T04 - ASR non compare nel manifest (nessun elenco di regole congelato nella fonte)" {
    $names = Get-WouSecurityPropertyNames
    $asrProps = $names | Where-Object { $_ -like '*ASR*' -or $_ -like '*AttackSurface*' }
    Assert-Equal 0 (@($asrProps)).Count "nessuna proprieta' ASR deve comparire nel manifest di questo TASK"
}

# ═════════════════════════════════════════════════════════════════════════════
# T05 - CFA: presente, mai Managed
# ═════════════════════════════════════════════════════════════════════════════
Invoke-Test "T05 - Controlled Folder Access e' presente nel manifest ma Unmanaged in tutti e 3 i profili" {
    $schema = Get-WouSecurityDesiredStateSchema
    foreach ($p in @('PERFORMANCE', 'BALANCED', 'AGGRESSIVE')) {
        Assert-Equal 'Unmanaged' $schema['Defender.ControlledFolderAccess'][$p].ManagementState "CFA deve essere Unmanaged in '$p', fedele al default della fonte"
    }
}

# ═════════════════════════════════════════════════════════════════════════════
# T06 - NotApplicable (modulo Defender non disponibile)
# ═════════════════════════════════════════════════════════════════════════════
Invoke-Test "T06 - modulo Defender non disponibile produce NotApplicable per le proprieta' Mp-based, mai per SmartScreen (registro)" {
    $dir = New-TestDir
    try {
        $sys = New-FakeSecuritySystem -ModuleAvailable $false -InitialState @{ 'Defender.SmartScreen.Enabled' = 1 }
        Invoke-DomainAdoptionCapture -Root $dir -Domain $Script:WOU_SECURITY_DOMAIN_NAME -Properties (& $sys.CaptureReader) | Out-Null
        $schema = Get-WouSecurityDesiredStateSchema

        $plan = New-DomainPolicyPlan -Domain $Script:WOU_SECURITY_DOMAIN_NAME -DesiredStateSchema $schema -SourceProfile 'BALANCED' -TargetProfile 'PERFORMANCE' -Reader $sys.StructuredReader -AdoptionRoot $dir
        $rowRT = $plan | Where-Object { $_.Property -eq 'Defender.RealTimeProtection' }
        Assert-Equal 'NotApplicable' $rowRT.Action "una proprieta' Mp-based deve essere NotApplicable quando il modulo non e' disponibile"

        $rowSS = $plan | Where-Object { $_.Property -eq 'Defender.SmartScreen.Enabled' }
        Assert-True ($rowSS.Action -ne 'NotApplicable') "SmartScreen (registro) non deve mai essere influenzato dalla disponibilita' del modulo Defender"
    } finally {
        Remove-Item -LiteralPath $dir -Recurse -Force -ErrorAction SilentlyContinue
    }
}

# ═════════════════════════════════════════════════════════════════════════════
# T07 - Unknown (lettura fallita, modulo disponibile)
# ═════════════════════════════════════════════════════════════════════════════
Invoke-Test "T07 - una lettura specifica fallita (modulo disponibile) produce Unknown, distinto da NotApplicable" {
    $sys = New-FakeSecuritySystem -ModuleAvailable $true -UnreadableProps @('Defender.BehaviorMonitoring')
    $r = Invoke-DomainPropertyVerify -Domain 'D' -Property 'Defender.BehaviorMonitoring' -ExpectedValue $true -Reader $sys.StructuredReader -ComparisonType 'Boolean'
    Assert-Equal 'Unknown' $r.Outcome "una lettura fallita con modulo disponibile deve produrre Unknown"
    Assert-True ($r.Outcome -ne 'NotApplicable') "Unknown non deve mai coincidere con NotApplicable"
}

# ═════════════════════════════════════════════════════════════════════════════
# T08 - Managed->Managed
# ═════════════════════════════════════════════════════════════════════════════
Invoke-Test "T08 - Managed->Managed applica correttamente RealTimeProtection quando risulta disattivata" {
    $dir = New-TestDir
    try {
        $sys = New-FakeSecuritySystem -InitialState @{ 'Defender.RealTimeProtection' = $false }
        Invoke-DomainAdoptionCapture -Root $dir -Domain $Script:WOU_SECURITY_DOMAIN_NAME -Properties (& $sys.CaptureReader) | Out-Null
        $schema = Get-WouSecurityDesiredStateSchema

        $plan = New-DomainPolicyPlan -Domain $Script:WOU_SECURITY_DOMAIN_NAME -DesiredStateSchema $schema -SourceProfile 'BALANCED' -TargetProfile 'PERFORMANCE' -Reader $sys.StructuredReader -AdoptionRoot $dir
        $row = $plan | Where-Object { $_.Property -eq 'Defender.RealTimeProtection' }
        Assert-Equal 'ApplyDesired' $row.Action "disattivata contro Desired=abilitata deve produrre ApplyDesired"

        $exec = Invoke-WouPlanExecution -Plan @($row) -Writer $sys.Writer -Reader $sys.StructuredReader -AdoptionRoot $dir
        Assert-Equal 'Applied' $exec.Rows[0].ExecutionOutcome "l'applicazione deve riuscire"
        Assert-Equal $true $sys.State['Defender.RealTimeProtection'] "deve risultare abilitata dopo l'applicazione"
    } finally {
        Remove-Item -LiteralPath $dir -Recurse -Force -ErrorAction SilentlyContinue
    }
}

# ═════════════════════════════════════════════════════════════════════════════
# T09 - Managed->Unmanaged
# ═════════════════════════════════════════════════════════════════════════════
Invoke-Test "T09 - Managed->Unmanaged ripristina il valore reale di adozione" {
    $dir = New-TestDir
    $statePath = Join-Path $dir "winopt.state.json"
    try {
        $sys = New-FakeSecuritySystem -InitialState @{ 'Defender.PUAProtection' = 'AuditMode' }
        # 'AuditMode' e' il valore REALE di adozione (tweak preesistente dell'utente).
        $def = [PSCustomObject]@{ Name = $Script:WOU_SECURITY_DOMAIN_NAME; Properties = Get-WouSecurityPropertyNames; CaptureReader = $sys.CaptureReader }
        Invoke-WouDomainAdoption -StatePath $statePath -AdoptionRoot $dir -DomainDefinition $def | Out-Null

        & $sys.Writer 'Defender.PUAProtection' 'Enabled'   # simula un ApplyDesired avvenuto

        $planRestore = [PSCustomObject]@{
            Domain = $Script:WOU_SECURITY_DOMAIN_NAME; Property = 'Defender.PUAProtection'
            SourceManagementState = 'Managed'; TargetManagementState = 'Unmanaged'
            CurrentValue = $null; DesiredValue = $null; ComparisonType = $null
            Action = 'RestoreAdoption'; Reason = 'test'
        }
        $exec = Invoke-WouPlanExecution -Plan @($planRestore) -Writer $sys.Writer -Reader $sys.StructuredReader -AdoptionRoot $dir
        Assert-Equal 'Restored' $exec.Rows[0].ExecutionOutcome "il ripristino deve riuscire"
        Assert-Equal 'AuditMode' $sys.State['Defender.PUAProtection'] "deve tornare al valore REALE di adozione (AuditMode), non a un default"
    } finally {
        Remove-Item -LiteralPath $dir -Recurse -Force -ErrorAction SilentlyContinue
    }
}

# ═════════════════════════════════════════════════════════════════════════════
# T10 - Ciclo completo dei 3 profili
# ═════════════════════════════════════════════════════════════════════════════
Invoke-Test "T10 - il ciclo PERFORMANCE->BALANCED->AGGRESSIVE->PERFORMANCE produce solo NoOp (valori identici, CFA sempre Unmanaged->Unmanaged)" {
    $dir = New-TestDir
    try {
        $initial = @{
            'Defender.RealTimeProtection' = $true; 'Defender.CloudDeliveredProtection' = 'Advanced'
            'Defender.BehaviorMonitoring' = $true; 'Defender.ScriptScanning' = $true
            'Defender.PUAProtection' = 'Enabled'; 'Defender.NetworkProtection' = 'AuditMode'
            'Defender.SmartScreen.Enabled' = 1; 'Defender.SmartScreen.Level' = 'Block'
        }
        $sys = New-FakeSecuritySystem -InitialState $initial
        Invoke-DomainAdoptionCapture -Root $dir -Domain $Script:WOU_SECURITY_DOMAIN_NAME -Properties (& $sys.CaptureReader) | Out-Null
        $schema = Get-WouSecurityDesiredStateSchema

        $sequence = @(@('PERFORMANCE', 'BALANCED'), @('BALANCED', 'AGGRESSIVE'), @('AGGRESSIVE', 'PERFORMANCE'))
        foreach ($pair in $sequence) {
            $plan = New-DomainPolicyPlan -Domain $Script:WOU_SECURITY_DOMAIN_NAME -DesiredStateSchema $schema -SourceProfile $pair[0] -TargetProfile $pair[1] -Reader $sys.StructuredReader -AdoptionRoot $dir
            foreach ($row in $plan) {
                Assert-Equal 'NoOp' $row.Action "con valori gia' conformi e identici nei 3 profili (CFA sempre Unmanaged), ogni transizione deve produrre solo NoOp per '$($row.Property)' ($($pair[0])->$($pair[1]))"
            }
        }
    } finally {
        Remove-Item -LiteralPath $dir -Recurse -Force -ErrorAction SilentlyContinue
    }
}

# ═════════════════════════════════════════════════════════════════════════════
# T11 - Tamper Protection: MAI un veto proattivo (TASK 20H)
# ═════════════════════════════════════════════════════════════════════════════
Invoke-Test "T11 - Tamper Protection attiva NON blocca preventivamente la scrittura - bug reale trovato su Windows, corretto" {
    <#
      BUG REALE TROVATO IN TEST (Windows reale, TASK 20H): il veto
      universale precedente bloccava 'Defender.NetworkProtection' PRIMA
      di tentare Set-MpPreference, presumendo che Tamper Protection lo
      avrebbe impedito - ma NetworkProtection non e' fra le impostazioni
      che Microsoft documenta come effettivamente tamper-protected
      (verificato con fonte ufficiale prima del fix, non a memoria: solo
      RealTimeProtection/BehaviorMonitoring/CloudDeliveredProtection lo
      sono). Il principio corretto, applicato qui uniformemente a TUTTE
      le proprieta' (incluse quelle genuinamente protette): tentare
      sempre, mai presumere in anticipo - l'esito REALE (eccezione del
      cmdlet o mismatch alla rilettura) e' l'unica fonte di verita',
      gestita gia' correttamente da Core (Invoke-WouPlanRow, INVARIATO).
    #>
    $sys = New-FakeSecuritySystem -TamperActive $true -InitialState @{ 'Defender.RealTimeProtection' = $false }
    $threw = $false
    try {
        & $sys.Writer 'Defender.RealTimeProtection' $true
    } catch {
        $threw = $true
    }
    Assert-True (-not $threw) "con Tamper Protection attiva, il writer deve comunque TENTARE la scrittura, mai rifiutarsi preventivamente"
    Assert-Equal $true $sys.State['Defender.RealTimeProtection'] "il tentativo deve aver scritto il valore (il fittizio non simula piu' un blocco preventivo - l'esito reale di Windows, se un blocco genuino esiste, arriva dal cmdlet stesso o dalla rilettura, non da una nostra assunzione)"

    # Verifica STATICA diretta sul file reale: conferma che il veto
    # proattivo sia stato realmente rimosso dal codice di produzione, non
    # solo dal fittizio di questo test.
    $secDomainContent = Get-Content -LiteralPath (Join-Path $PSScriptRoot '..\Domains\SecurityDomain.ps1') -Raw
    Assert-True ($secDomainContent -notmatch "if \(\`$tamper -eq \`$true\)") "il Writer reale non deve piu' contenere un controllo proattivo che blocca la scrittura solo perche' Tamper Protection e' attiva"
    Assert-True ($secDomainContent -match 'function Test-WouTamperProtectionActive') "Test-WouTamperProtectionActive deve restare disponibile come utility di sola lettura (mai rimossa, solo non piu' usata come cancello)"
}

Invoke-Test "T11b - Tamper Protection NON influenza mai SmartScreen (meccanismo di registro separato)" {
    $sys = New-FakeSecuritySystem -TamperActive $true
    & $sys.Writer 'Defender.SmartScreen.Enabled' 1
    Assert-Equal 1 $sys.State['Defender.SmartScreen.Enabled'] "SmartScreen deve scriversi normalmente anche con Tamper Protection attiva su Defender"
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
