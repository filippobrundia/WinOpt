#Requires -Version 5.1
<#
  WinOpt Unificata - Tests\Test-Baseline01Domain.ps1
  TASK 10 - Test logici del manifest/schema del vero 01_BASELINE.

  Questi test riguardano la STRUTTURA del manifest e la sua integrazione
  con PolicyEngine/PlanExecutor - usano un Reader/Writer fittizio (stesso
  approccio dei TASK 1-8), non toccano mai il registro reale. La
  validazione contro il registro reale e' in Test-Baseline01-Sandbox.ps1
  (path dedicato) e Test-Baseline01-LIVE.ps1 (sistema reale).
#>

Set-StrictMode -Version Latest
$ErrorActionPreference = 'Stop'

. (Join-Path $PSScriptRoot '..\Domains\Baseline01Domain.ps1')
. (Join-Path $PSScriptRoot '..\Core\PolicyEngine.ps1')
. (Join-Path $PSScriptRoot '..\Core\PlanExecutor.ps1')
. (Join-Path $PSScriptRoot '..\Core\DomainAdoptionWorkflow.ps1')

$Script:TestsRun    = 0
$Script:TestsPassed = 0
$Script:TestsFailed = 0
$Script:FailedNames = @()

function New-TestDir {
    $dir = Join-Path ([System.IO.Path]::GetTempPath()) ("winopt_bl01_test_" + [guid]::NewGuid().ToString('N'))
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
# Sistema fittizio: hashtable in memoria + Writer/Reader (contratto
# strutturato) + CaptureReader coerente con la fabbrica generica del
# TASK 9, ma qui alimentato da uno stato simulato invece che dal registro
# reale (stesso pattern di TASK 5/6/7, applicato al manifest VERO).
# ─────────────────────────────────────────────────────────────────────────────
function New-FakeBaseline01System {
    param([hashtable]$InitialState = @{})
    $state = @{}
    foreach ($k in $InitialState.Keys) { $state[$k] = $InitialState[$k] }
    $writeLog = New-Object System.Collections.Generic.List[string]

    $writer = {
        param($Name, $Value)
        $writeLog.Add($Name)
        if (Test-WouIsNotPresent -Value $Value) { $state.Remove($Name) } else { $state[$Name] = $Value }
    }.GetNewClosure()

    $structuredReader = {
        param($Name)
        if ($state.ContainsKey($Name)) { return [PSCustomObject]@{ Status = 'Found'; Value = $state[$Name] } }
        return [PSCustomObject]@{ Status = 'NotFound'; Value = $null }
    }.GetNewClosure()

    $captureReader = {
        $manifest = Get-WouBaseline01Manifest
        $result = @{}
        foreach ($m in $manifest) {
            if ($state.ContainsKey($m.Name)) { $result[$m.Name] = $state[$m.Name] }
            else { $result[$m.Name] = New-WouNotPresentMarker }
        }
        return $result
    }.GetNewClosure()

    return [PSCustomObject]@{ State = $state; Writer = $writer; StructuredReader = $structuredReader; CaptureReader = $captureReader; WriteLog = $writeLog }
}

# ═════════════════════════════════════════════════════════════════════════════
# T01 - Struttura del manifest/schema
# ═════════════════════════════════════════════════════════════════════════════
Invoke-Test "T01 - il manifest ha nomi univoci, campi obbligatori popolati, e lo schema copre le stesse proprieta'" {
    $rows = Get-WouBaseline01RawTable
    Assert-True ($rows.Count -ge 30) "il manifest deve essere sostanziale (almeno 30 proprieta'), trovate $($rows.Count)"

    $names = $rows | Select-Object -ExpandProperty Name
    $uniqueNames = $names | Select-Object -Unique
    Assert-Equal $names.Count $uniqueNames.Count "tutti i nomi delle proprieta' devono essere univoci"

    foreach ($row in $rows) {
        Assert-True (-not [string]::IsNullOrWhiteSpace($row.Name)) "Name non deve essere vuoto"
        Assert-True (@('HKLM', 'HKCU') -contains $row.Hive) "Hive deve essere HKLM o HKCU per '$($row.Name)'"
        Assert-True (-not [string]::IsNullOrWhiteSpace($row.Path)) "Path non deve essere vuoto per '$($row.Name)'"
        Assert-True (-not [string]::IsNullOrWhiteSpace($row.ValueName)) "ValueName non deve essere vuoto per '$($row.Name)'"
        Assert-True (@('DWord', 'String') -contains $row.RegType) "RegType deve essere DWord o String per '$($row.Name)'"
        Assert-True (@('Exact', 'Numeric', 'Boolean', 'CaseInsensitiveString', 'DWord') -contains $row.ComparisonType) "ComparisonType deve essere valido per '$($row.Name)'"
    }

    $manifest = Get-WouBaseline01Manifest
    $schema = Get-WouBaseline01DesiredStateSchema
    Assert-Equal $manifest.Count $schema.Keys.Count "il manifest e lo schema devono coprire lo stesso numero di proprieta'"
    foreach ($m in $manifest) {
        Assert-True ($schema.ContainsKey($m.Name)) "la proprieta' '$($m.Name)' del manifest deve avere una voce nello schema"
    }
}

# ═════════════════════════════════════════════════════════════════════════════
# T02 - I22: lo schema copre tutti e 3 i profili per ogni proprieta'
# ═════════════════════════════════════════════════════════════════════════════
Invoke-Test "T02 - ogni proprieta' dichiara un ManagementState per TUTTI e 3 i profili (I22)" {
    $schema = Get-WouBaseline01DesiredStateSchema
    foreach ($propName in $schema.Keys) {
        foreach ($profileName in @('PERFORMANCE', 'BALANCED', 'AGGRESSIVE')) {
            $entry = $schema[$propName][$profileName]
            Assert-True ($null -ne $entry) "'$propName' deve avere una dichiarazione per il profilo '$profileName'"
            Assert-True (@('Managed', 'Unmanaged') -contains $entry.ManagementState) "'$propName'/'$profileName' deve avere ManagementState valido"
            if ($entry.ManagementState -eq 'Managed') {
                Assert-True ($entry.ContainsKey('Value')) "'$propName'/'$profileName' Managed deve avere un Value"
            }
        }
    }
}

# ═════════════════════════════════════════════════════════════════════════════
# T03 - I22 end-to-end: la cattura include l'intera superficie, non solo il profilo attivo
# ═════════════════════════════════════════════════════════════════════════════
Invoke-Test "T03 - Invoke-WouDomainAdoption cattura TUTTE le proprieta' del manifest, incluse quelle Unmanaged nel profilo di riferimento" {
    $dir = New-TestDir
    $statePath = Join-Path $dir "winopt.state.json"
    try {
        $sys = New-FakeBaseline01System
        $def = [PSCustomObject]@{ Name = $Script:WOU_BASELINE01_DOMAIN_NAME; Properties = @((Get-WouBaseline01Manifest).Name); CaptureReader = $sys.CaptureReader }
        $adopt = Invoke-WouDomainAdoption -StatePath $statePath -AdoptionRoot $dir -DomainDefinition $def
        Assert-Equal 'Adopted' $adopt.Result "l'adozione deve riuscire"

        $snap = Test-DomainAdoptionSnapshot -Root $dir -Domain $Script:WOU_BASELINE01_DOMAIN_NAME
        Assert-Equal 'Valid' $snap.Status "la snapshot deve essere Valid"
        $capturedNames = @($snap.BackupDocument.Properties.PSObject.Properties | ForEach-Object { $_.Name })
        $manifest = Get-WouBaseline01Manifest
        Assert-Equal $manifest.Count $capturedNames.Count "il numero di proprieta' catturate deve coincidere col manifest completo"
        foreach ($m in $manifest) {
            Assert-True ($capturedNames -contains $m.Name) "'$($m.Name)' deve essere presente nella cattura, indipendentemente dal suo ManagementState in un profilo specifico"
        }
    } finally {
        Remove-Item -LiteralPath $dir -Recurse -Force -ErrorAction SilentlyContinue
    }
}

# ═════════════════════════════════════════════════════════════════════════════
# T04 - Test dei tre profili: transizioni A->B, B->C, C->A
# ═════════════════════════════════════════════════════════════════════════════
Invoke-Test "T04 - PERFORMANCE->BALANCED->AGGRESSIVE->PERFORMANCE producono piani coerenti (Target di uno = Source del successivo)" {
    $dir = New-TestDir
    try {
        $sys = New-FakeBaseline01System
        Invoke-DomainAdoptionCapture -Root $dir -Domain $Script:WOU_BASELINE01_DOMAIN_NAME -Properties (& $sys.CaptureReader) | Out-Null
        $schema = Get-WouBaseline01DesiredStateSchema

        $planPB = New-DomainPolicyPlan -Domain $Script:WOU_BASELINE01_DOMAIN_NAME -DesiredStateSchema $schema -SourceProfile 'PERFORMANCE' -TargetProfile 'BALANCED' -Reader $sys.StructuredReader -AdoptionRoot $dir
        $planBA = New-DomainPolicyPlan -Domain $Script:WOU_BASELINE01_DOMAIN_NAME -DesiredStateSchema $schema -SourceProfile 'BALANCED' -TargetProfile 'AGGRESSIVE' -Reader $sys.StructuredReader -AdoptionRoot $dir
        $planAP = New-DomainPolicyPlan -Domain $Script:WOU_BASELINE01_DOMAIN_NAME -DesiredStateSchema $schema -SourceProfile 'AGGRESSIVE' -TargetProfile 'PERFORMANCE' -Reader $sys.StructuredReader -AdoptionRoot $dir

        $manifest = Get-WouBaseline01Manifest
        foreach ($m in $manifest) {
            $rPB = $planPB | Where-Object { $_.Property -eq $m.Name }
            $rBA = $planBA | Where-Object { $_.Property -eq $m.Name }
            $rAP = $planAP | Where-Object { $_.Property -eq $m.Name }
            Assert-Equal $rPB.TargetManagementState $rBA.SourceManagementState "coerenza PB->BA per '$($m.Name)'"
            Assert-Equal $rBA.TargetManagementState $rAP.SourceManagementState "coerenza BA->AP per '$($m.Name)'"
            Assert-Equal $rAP.TargetManagementState $rPB.SourceManagementState "il ciclo si chiude per '$($m.Name)'"
        }
    } finally {
        Remove-Item -LiteralPath $dir -Recurse -Force -ErrorAction SilentlyContinue
    }
}

# ═════════════════════════════════════════════════════════════════════════════
# T05 - Ciclo completo A->C->B->A
# ═════════════════════════════════════════════════════════════════════════════
Invoke-Test "T05 - il ciclo PERFORMANCE->AGGRESSIVE->BALANCED->PERFORMANCE produce solo azioni riconosciute, mai Unknown inatteso" {
    $dir = New-TestDir
    try {
        $sys = New-FakeBaseline01System
        Invoke-DomainAdoptionCapture -Root $dir -Domain $Script:WOU_BASELINE01_DOMAIN_NAME -Properties (& $sys.CaptureReader) | Out-Null
        $schema = Get-WouBaseline01DesiredStateSchema

        $sequence = @(@('PERFORMANCE', 'AGGRESSIVE'), @('AGGRESSIVE', 'BALANCED'), @('BALANCED', 'PERFORMANCE'))
        foreach ($pair in $sequence) {
            $plan = New-DomainPolicyPlan -Domain $Script:WOU_BASELINE01_DOMAIN_NAME -DesiredStateSchema $schema -SourceProfile $pair[0] -TargetProfile $pair[1] -Reader $sys.StructuredReader -AdoptionRoot $dir
            foreach ($row in $plan) {
                Assert-True (@('NoOp', 'ApplyDesired', 'RestoreAdoption', 'Unknown') -contains $row.Action) "azione riconosciuta per '$($row.Property)' in $($pair[0])->$($pair[1])"
                Assert-True ($row.Action -ne 'Unknown') "nessuna riga deve essere Unknown quando lo stato e' interamente noto (Reader coerente, AdoptionSnapshot valida) - trovato Unknown per '$($row.Property)' ($($row.Reason))"
            }
        }
    } finally {
        Remove-Item -LiteralPath $dir -Recurse -Force -ErrorAction SilentlyContinue
    }
}

# ═════════════════════════════════════════════════════════════════════════════
# T06 - Managed->Unmanaged reale (via PlanExecutor, dominio fittizio)
# ═════════════════════════════════════════════════════════════════════════════
Invoke-Test "T06 - la transizione PERFORMANCE->BALANCED su Graphics.HAGS produce RestoreAdoption e ripristina il valore di adozione" {
    $dir = New-TestDir
    try {
        $sys = New-FakeBaseline01System -InitialState @{}
        $captured = & $sys.CaptureReader
        Invoke-DomainAdoptionCapture -Root $dir -Domain $Script:WOU_BASELINE01_DOMAIN_NAME -Properties $captured | Out-Null
        # HAGS assente all'adozione (macchina fittizia "vergine").

        $schema = Get-WouBaseline01DesiredStateSchema
        $plan = New-DomainPolicyPlan -Domain $Script:WOU_BASELINE01_DOMAIN_NAME -DesiredStateSchema $schema -SourceProfile 'PERFORMANCE' -TargetProfile 'BALANCED' -Reader $sys.StructuredReader -AdoptionRoot $dir
        $hagsRow = $plan | Where-Object { $_.Property -eq 'Graphics.HAGS' }
        Assert-Equal 'RestoreAdoption' $hagsRow.Action "HAGS e' Managed in PERFORMANCE e Unmanaged in BALANCED: deve produrre RestoreAdoption"

        $exec = Invoke-WouPlanExecution -Plan @($hagsRow) -Writer $sys.Writer -Reader $sys.StructuredReader -AdoptionRoot $dir
        Assert-Equal 'Restored' $exec.Rows[0].ExecutionOutcome "il ripristino deve riuscire (assente contro assente = Match, grazie al marcatore NotPresent)"
        Assert-True (-not $sys.State.ContainsKey('Graphics.HAGS')) "HAGS deve restare assente nel sistema fittizio dopo il ripristino"
    } finally {
        Remove-Item -LiteralPath $dir -Recurse -Force -ErrorAction SilentlyContinue
    }
}

# ═════════════════════════════════════════════════════════════════════════════
# T07 - NotPresent reale nel flusso completo (dominio fittizio)
# ═════════════════════════════════════════════════════════════════════════════
Invoke-Test "T07 - una proprieta' Managed applicata partendo da assente scrive correttamente, e la successiva ApplyDesired resta coerente" {
    $dir = New-TestDir
    try {
        $sys = New-FakeBaseline01System
        Invoke-DomainAdoptionCapture -Root $dir -Domain $Script:WOU_BASELINE01_DOMAIN_NAME -Properties (& $sys.CaptureReader) | Out-Null

        $schema = Get-WouBaseline01DesiredStateSchema
        $plan = New-DomainPolicyPlan -Domain $Script:WOU_BASELINE01_DOMAIN_NAME -DesiredStateSchema $schema -SourceProfile 'BALANCED' -TargetProfile 'PERFORMANCE' -Reader $sys.StructuredReader -AdoptionRoot $dir
        $telemetryRow = $plan | Where-Object { $_.Property -eq 'Privacy.AllowTelemetry' }
        Assert-Equal 'ApplyDesired' $telemetryRow.Action "una proprieta' Managed in entrambi i profili ma assente nel sistema deve produrre ApplyDesired"

        $exec = Invoke-WouPlanExecution -Plan @($telemetryRow) -Writer $sys.Writer -Reader $sys.StructuredReader -AdoptionRoot $dir
        Assert-Equal 'Applied' $exec.Rows[0].ExecutionOutcome "la scrittura deve riuscire e verificarsi correttamente"
        Assert-Equal 0 $sys.State['Privacy.AllowTelemetry'] "il valore reale (fittizio) deve riflettere il Desired"
    } finally {
        Remove-Item -LiteralPath $dir -Recurse -Force -ErrorAction SilentlyContinue
    }
}

# ═════════════════════════════════════════════════════════════════════════════
# T08 - Proprieta' non valida/non supportata -> Unknown/Blocked
# ═════════════════════════════════════════════════════════════════════════════
Invoke-Test "T08 - una proprieta' non dichiarata per un profilo produce Unknown in pianificazione, mai un delta inventato" {
    $dir = New-TestDir
    try {
        $sys = New-FakeBaseline01System
        Invoke-DomainAdoptionCapture -Root $dir -Domain $Script:WOU_BASELINE01_DOMAIN_NAME -Properties (& $sys.CaptureReader) | Out-Null

        # Schema deliberatamente incompleto: una proprieta' senza dichiarazione per 'AGGRESSIVE'.
        $badSchema = @{
            'Fake.Prop' = @{
                'PERFORMANCE' = @{ ManagementState = 'Managed'; Value = 1; ComparisonType = 'Numeric' }
                'BALANCED'    = @{ ManagementState = 'Managed'; Value = 1; ComparisonType = 'Numeric' }
                # 'AGGRESSIVE' mancante di proposito
            }
        }
        $plan = New-DomainPolicyPlan -Domain $Script:WOU_BASELINE01_DOMAIN_NAME -DesiredStateSchema $badSchema -SourceProfile 'BALANCED' -TargetProfile 'AGGRESSIVE' -Reader $sys.StructuredReader -AdoptionRoot $dir
        Assert-Equal 'Unknown' $plan[0].Action "una proprieta' non dichiarata per il profilo target deve produrre Unknown"

        $exec = Invoke-WouPlanExecution -Plan $plan -Writer $sys.Writer -Reader $sys.StructuredReader -AdoptionRoot $dir
        Assert-Equal 'Blocked' $exec.Rows[0].ExecutionOutcome "in esecuzione, Unknown diventa Blocked, mai un tentativo di scrittura"
        Assert-Equal 0 (@($sys.WriteLog)).Count "nessuna scrittura deve avvenire per una proprieta' Unknown/Blocked"
    } finally {
        Remove-Item -LiteralPath $dir -Recurse -Force -ErrorAction SilentlyContinue
    }
}

# ═════════════════════════════════════════════════════════════════════════════
# T09 - Nessuna scrittura durante preview (generazione piano)
# ═════════════════════════════════════════════════════════════════════════════
Invoke-Test "T09 - generare piani per tutte le transizioni possibili non scrive mai nulla" {
    $dir = New-TestDir
    try {
        $sys = New-FakeBaseline01System
        Invoke-DomainAdoptionCapture -Root $dir -Domain $Script:WOU_BASELINE01_DOMAIN_NAME -Properties (& $sys.CaptureReader) | Out-Null
        $schema = Get-WouBaseline01DesiredStateSchema

        foreach ($pair in @(@('PERFORMANCE','BALANCED'), @('BALANCED','AGGRESSIVE'), @('AGGRESSIVE','PERFORMANCE'), @('PERFORMANCE','AGGRESSIVE'), @('AGGRESSIVE','BALANCED'), @('BALANCED','PERFORMANCE'))) {
            New-DomainPolicyPlan -Domain $Script:WOU_BASELINE01_DOMAIN_NAME -DesiredStateSchema $schema -SourceProfile $pair[0] -TargetProfile $pair[1] -Reader $sys.StructuredReader -AdoptionRoot $dir | Out-Null
        }
        Assert-Equal 0 (@($sys.WriteLog)).Count "nessuna delle sei generazioni di piano deve aver mai chiamato il Writer"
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
