#Requires -Version 5.1
<#
  WinOpt Unificata - Tests\Test-WindowsUpdateDomain.ps1
  TASK 12 - Test logici del manifest/schema del Windows Update Domain.

  Dominio fittizio (nessun registro reale) ma manifest/schema REALI - stesso
  approccio dei TASK 10/11.
#>

Set-StrictMode -Version Latest
$ErrorActionPreference = 'Stop'

. (Join-Path $PSScriptRoot '..\Domains\WindowsUpdateDomain.ps1')
. (Join-Path $PSScriptRoot '..\Core\PolicyEngine.ps1')
. (Join-Path $PSScriptRoot '..\Core\PlanExecutor.ps1')
. (Join-Path $PSScriptRoot '..\Core\DomainAdoptionWorkflow.ps1')

$Script:TestsRun    = 0
$Script:TestsPassed = 0
$Script:TestsFailed = 0
$Script:FailedNames = @()

function New-TestDir {
    $dir = Join-Path ([System.IO.Path]::GetTempPath()) ("winopt_wu_test_" + [guid]::NewGuid().ToString('N'))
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
# Sistema fittizio: hashtable Name -> Valore (o assente), + build corrente
# fittizia iniettabile - per testare davvero il gate MinBuildNumber senza
# dipendere dalla build reale della macchina di sviluppo.
# ─────────────────────────────────────────────────────────────────────────────
function New-FakeWuSystem {
    param([hashtable]$InitialState = @{}, [int]$FakeBuildNumber = 26100)
    $state = @{}
    foreach ($k in $InitialState.Keys) { $state[$k] = $InitialState[$k] }
    $writeLog = New-Object System.Collections.Generic.List[string]
    $manifest = Get-WouWindowsUpdateManifest

    $findEntry = { param($n) foreach ($e in $manifest) { if ($e.Name -eq $n) { return $e } }; return $null }.GetNewClosure()

    $structuredReader = {
        param($PropertyName)
        $entry = & $findEntry $PropertyName
        if ($null -eq $entry) { return [PSCustomObject]@{ Status = 'ReadError'; Value = $null; ErrorMessage = 'sconosciuta' } }
        if ($null -ne $entry.MinBuildNumber -and $FakeBuildNumber -lt $entry.MinBuildNumber) {
            return [PSCustomObject]@{ Status = 'NotApplicable'; Value = $null; ErrorMessage = "richiede build >= $($entry.MinBuildNumber)" }
        }
        if ($state.ContainsKey($PropertyName)) { return [PSCustomObject]@{ Status = 'Found'; Value = $state[$PropertyName] } }
        return [PSCustomObject]@{ Status = 'NotFound'; Value = $null }
    }.GetNewClosure()

    $captureReader = {
        $result = @{}
        foreach ($entry in $manifest) {
            if ($null -ne $entry.MinBuildNumber -and $FakeBuildNumber -lt $entry.MinBuildNumber) {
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
        if ($null -ne $entry.MinBuildNumber -and $FakeBuildNumber -lt $entry.MinBuildNumber) {
            throw "build insufficiente per '$PropertyName'"
        }
        $writeLog.Add($PropertyName)
        if (Test-WouIsNotPresent -Value $Value) { $state.Remove($PropertyName); return }
        if ($PropertyName -in @('WU.ActiveHours.Start', 'WU.ActiveHours.End')) {
            $iv = [int]$Value
            if ($iv -lt 0 -or $iv -gt 23) { throw "valore non valido per '$PropertyName': $Value" }
        }
        $state[$PropertyName] = $Value
    }.GetNewClosure()

    return [PSCustomObject]@{ State = $state; StructuredReader = $structuredReader; CaptureReader = $captureReader; Writer = $writer; WriteLog = $writeLog }
}

# ═════════════════════════════════════════════════════════════════════════════
# T01 - Struttura manifest/schema
# ═════════════════════════════════════════════════════════════════════════════
Invoke-Test "T01 - il manifest ha 5 proprieta', nomi univoci, campi validi, coerenti con lo schema" {
    $rows = Get-WouWindowsUpdateRawTable
    Assert-Equal 5 $rows.Count "il manifest deve avere esattamente 5 proprieta'"

    $names = $rows | Select-Object -ExpandProperty Name
    Assert-Equal $names.Count ($names | Select-Object -Unique).Count "nomi univoci"

    foreach ($row in $rows) {
        Assert-Equal 'HKLM' $row.Hive "tutte le proprieta' WU sono HKLM (policy macchina) per '$($row.Name)'"
        Assert-Equal 'DWord' $row.RegType "tutte le proprieta' sono DWORD per '$($row.Name)'"
        Assert-Equal 'Numeric' $row.ComparisonType "ComparisonType deve essere Numeric per '$($row.Name)'"
    }

    $manifest = Get-WouWindowsUpdateManifest
    $schema = Get-WouWindowsUpdateDesiredStateSchema
    Assert-Equal $manifest.Count $schema.Keys.Count "manifest e schema devono coincidere nel numero di proprieta'"
}

Invoke-Test "T01b - le 5 proprieta' sono Managed con lo STESSO valore in tutti e 3 i profili (fedele alla fonte: ULTRA non tocca mai WU)" {
    $schema = Get-WouWindowsUpdateDesiredStateSchema
    foreach ($propName in $schema.Keys) {
        $perf = $schema[$propName]['PERFORMANCE']
        $bal  = $schema[$propName]['BALANCED']
        $agg  = $schema[$propName]['AGGRESSIVE']
        Assert-Equal 'Managed' $perf.ManagementState "'$propName' deve essere Managed in PERFORMANCE"
        Assert-Equal 'Managed' $bal.ManagementState "'$propName' deve essere Managed in BALANCED"
        Assert-Equal 'Managed' $agg.ManagementState "'$propName' deve essere Managed in AGGRESSIVE"
        Assert-Equal $perf.Value $bal.Value "'$propName': PERFORMANCE e BALANCED devono avere lo stesso valore"
        Assert-Equal $bal.Value $agg.Value "'$propName': BALANCED e AGGRESSIVE devono avere lo stesso valore"
    }
}

# ═════════════════════════════════════════════════════════════════════════════
# T02 - I22
# ═════════════════════════════════════════════════════════════════════════════
Invoke-Test "T02 - l'adozione cattura tutte e 5 le proprieta', indipendentemente dal ManagementState in un profilo specifico" {
    $dir = New-TestDir
    $statePath = Join-Path $dir "winopt.state.json"
    try {
        $sys = New-FakeWuSystem
        $def = [PSCustomObject]@{ Name = $Script:WOU_WINDOWSUPDATE_DOMAIN_NAME; Properties = @((Get-WouWindowsUpdateManifest).Name); CaptureReader = $sys.CaptureReader }
        $adopt = Invoke-WouDomainAdoption -StatePath $statePath -AdoptionRoot $dir -DomainDefinition $def
        Assert-Equal 'Adopted' $adopt.Result "l'adozione deve riuscire"

        $snap = Test-DomainAdoptionSnapshot -Root $dir -Domain $Script:WOU_WINDOWSUPDATE_DOMAIN_NAME
        Assert-Equal 5 $snap.BackupDocument.PropertyCount "devono essere catturate tutte e 5 le proprieta'"
    } finally {
        Remove-Item -LiteralPath $dir -Recurse -Force -ErrorAction SilentlyContinue
    }
}

# ═════════════════════════════════════════════════════════════════════════════
# T03 - Active Hours (Start/End, validazione di range)
# ═════════════════════════════════════════════════════════════════════════════
Invoke-Test "T03 - Active Hours: i valori dichiarati nel manifest (8-23) sono validi (span 15h <= 18h)" {
    $rows = Get-WouWindowsUpdateRawTable
    $s = ($rows | Where-Object { $_.Name -eq 'WU.ActiveHours.Start' }).Perf
    $e = ($rows | Where-Object { $_.Name -eq 'WU.ActiveHours.End' }).Perf
    Assert-True (Test-WouActiveHoursRangeValid -Start $s -End $e) "8-23 deve essere un range valido"
}

Invoke-Test "T03b - Active Hours: range fuori 0-23 o span oltre 18h sono correttamente rifiutati dal validatore" {
    Assert-True (-not (Test-WouActiveHoursRangeValid -Start -1 -End 10)) "-1 non e' un'ora valida"
    Assert-True (-not (Test-WouActiveHoursRangeValid -Start 5 -End 24)) "24 non e' un'ora valida (0-23)"
    Assert-True (-not (Test-WouActiveHoursRangeValid -Start 0 -End 19)) "span di 19h supera il massimo di 18h"
    Assert-True (Test-WouActiveHoursRangeValid -Start 0 -End 18) "span di esattamente 18h deve essere valido (limite incluso)"
}

Invoke-Test "T03c - un tentativo di scrivere Active Hours Start/End fuori range viene rifiutato dal Writer" {
    $sys = New-FakeWuSystem
    $threw = $false
    try { & $sys.Writer 'WU.ActiveHours.Start' 99 } catch { $threw = $true }
    Assert-True $threw "il Writer deve rifiutare un valore Start fuori 0-23"
}

# ═════════════════════════════════════════════════════════════════════════════
# T04 - NoAutoRebootWithLoggedOnUsers
# ═════════════════════════════════════════════════════════════════════════════
Invoke-Test "T04 - NoAutoRebootWithLoggedOnUsers non ha un gate di build (sempre applicabile) e viene applicato correttamente" {
    $rows = Get-WouWindowsUpdateRawTable
    $row = $rows | Where-Object { $_.Name -eq 'WU.NoAutoRebootWithLoggedOnUsers' }
    Assert-True ($null -eq $row.MinBuildNumber) "NoAutoRebootWithLoggedOnUsers non deve avere un gate di build minima"

    $sys = New-FakeWuSystem -FakeBuildNumber 1   # build fittizia bassissima
    & $sys.Writer 'WU.NoAutoRebootWithLoggedOnUsers' 1
    Assert-Equal 1 $sys.State['WU.NoAutoRebootWithLoggedOnUsers'] "deve scrivere correttamente anche su una build fittizia molto bassa"
}

# ═════════════════════════════════════════════════════════════════════════════
# T05 - ExcludeWUDriversInQualityUpdate
# ═════════════════════════════════════════════════════════════════════════════
Invoke-Test "T05 - ExcludeDriversFromQualityUpdate viene applicato e verificato correttamente sopra la build minima" {
    $dir = New-TestDir
    try {
        $sys = New-FakeWuSystem -FakeBuildNumber 26100
        Invoke-DomainAdoptionCapture -Root $dir -Domain $Script:WOU_WINDOWSUPDATE_DOMAIN_NAME -Properties (& $sys.CaptureReader) | Out-Null
        $schema = Get-WouWindowsUpdateDesiredStateSchema

        $plan = New-DomainPolicyPlan -Domain $Script:WOU_WINDOWSUPDATE_DOMAIN_NAME -DesiredStateSchema $schema -SourceProfile 'BALANCED' -TargetProfile 'PERFORMANCE' -Reader $sys.StructuredReader -AdoptionRoot $dir
        $row = $plan | Where-Object { $_.Property -eq 'WU.ExcludeDriversFromQualityUpdate' }
        Assert-Equal 'ApplyDesired' $row.Action "assente inizialmente, deve produrre ApplyDesired"

        $exec = Invoke-WouPlanExecution -Plan @($row) -Writer $sys.Writer -Reader $sys.StructuredReader -AdoptionRoot $dir
        Assert-Equal 'Applied' $exec.Rows[0].ExecutionOutcome "l'applicazione deve riuscire"
        Assert-Equal 1 $sys.State['WU.ExcludeDriversFromQualityUpdate'] "il valore fittizio deve riflettere il Desired"
    } finally {
        Remove-Item -LiteralPath $dir -Recurse -Force -ErrorAction SilentlyContinue
    }
}

# ═════════════════════════════════════════════════════════════════════════════
# T06 - NotPresent (riuso del marcatore TASK 9)
# ═════════════════════════════════════════════════════════════════════════════
Invoke-Test "T06 - una proprieta' assente viene catturata come NotPresent, mai come null, e il restore la elimina correttamente" {
    $dir = New-TestDir
    $statePath = Join-Path $dir "winopt.state.json"
    try {
        $sys = New-FakeWuSystem -FakeBuildNumber 26100   # nessuna proprieta' popolata: tutte assenti
        $def = [PSCustomObject]@{ Name = $Script:WOU_WINDOWSUPDATE_DOMAIN_NAME; Properties = @((Get-WouWindowsUpdateManifest).Name); CaptureReader = $sys.CaptureReader }
        Invoke-WouDomainAdoption -StatePath $statePath -AdoptionRoot $dir -DomainDefinition $def | Out-Null

        $snap = Test-DomainAdoptionSnapshot -Root $dir -Domain $Script:WOU_WINDOWSUPDATE_DOMAIN_NAME
        Assert-Equal $true (Test-WouIsNotPresent -Value $snap.BackupDocument.Properties.'WU.NoAutoRebootWithLoggedOnUsers') "la proprieta' assente deve essere catturata come NotPresent"

        # Applica, poi torna Unmanaged: deve ripristinare l'assenza.
        $schema = Get-WouWindowsUpdateDesiredStateSchema
        & $sys.Writer 'WU.NoAutoRebootWithLoggedOnUsers' 1
        Assert-Equal 1 $sys.State['WU.NoAutoRebootWithLoggedOnUsers'] "precondizione: ora presente"

        $planRestore = [PSCustomObject]@{
            Domain = $Script:WOU_WINDOWSUPDATE_DOMAIN_NAME; Property = 'WU.NoAutoRebootWithLoggedOnUsers'
            SourceManagementState = 'Managed'; TargetManagementState = 'Unmanaged'
            CurrentValue = $null; DesiredValue = $null; ComparisonType = $null
            Action = 'RestoreAdoption'; Reason = 'test'
        }
        $exec = Invoke-WouPlanExecution -Plan @($planRestore) -Writer $sys.Writer -Reader $sys.StructuredReader -AdoptionRoot $dir
        Assert-Equal 'Restored' $exec.Rows[0].ExecutionOutcome "il ripristino verso l'assenza deve riuscire"
        Assert-True (-not $sys.State.ContainsKey('WU.NoAutoRebootWithLoggedOnUsers')) "la proprieta' deve essere di nuovo assente nel sistema fittizio"
    } finally {
        Remove-Item -LiteralPath $dir -Recurse -Force -ErrorAction SilentlyContinue
    }
}

# ═════════════════════════════════════════════════════════════════════════════
# T07 - NotApplicable (gate di build minima)
# ═════════════════════════════════════════════════════════════════════════════
Invoke-Test "T07 - Active Hours su una build fittizia sotto la soglia minima produce NotApplicable, mai FAIL" {
    $dir = New-TestDir
    try {
        $sys = New-FakeWuSystem -FakeBuildNumber 10240   # Windows 10 RTM, precedente a 1703 (15063)
        Invoke-DomainAdoptionCapture -Root $dir -Domain $Script:WOU_WINDOWSUPDATE_DOMAIN_NAME -Properties (& $sys.CaptureReader) | Out-Null
        $schema = Get-WouWindowsUpdateDesiredStateSchema

        $plan = New-DomainPolicyPlan -Domain $Script:WOU_WINDOWSUPDATE_DOMAIN_NAME -DesiredStateSchema $schema -SourceProfile 'BALANCED' -TargetProfile 'PERFORMANCE' -Reader $sys.StructuredReader -AdoptionRoot $dir
        $rowAH = $plan | Where-Object { $_.Property -eq 'WU.ActiveHours.Start' }
        Assert-Equal 'NotApplicable' $rowAH.Action "Active Hours sotto la build minima deve produrre NotApplicable"

        $rowNoReboot = $plan | Where-Object { $_.Property -eq 'WU.NoAutoRebootWithLoggedOnUsers' }
        Assert-True ($rowNoReboot.Action -ne 'NotApplicable') "NoAutoRebootWithLoggedOnUsers non ha un gate di build: non deve mai risultare NotApplicable"

        $exec = Invoke-WouPlanExecution -Plan @($rowAH) -Writer $sys.Writer -Reader $sys.StructuredReader -AdoptionRoot $dir
        Assert-Equal 'NotApplicable' $exec.Rows[0].ExecutionOutcome "l'esecuzione deve confermare NotApplicable, mai un fallimento"
        Assert-Equal 0 (@($sys.WriteLog)).Count "nessuna scrittura deve avvenire per una proprieta' NotApplicable"
    } finally {
        Remove-Item -LiteralPath $dir -Recurse -Force -ErrorAction SilentlyContinue
    }
}

# ═════════════════════════════════════════════════════════════════════════════
# T08 - Managed->Managed
# ═════════════════════════════════════════════════════════════════════════════
Invoke-Test "T08 - Managed->Managed con valore gia' conforme produce NoOp reale" {
    $dir = New-TestDir
    try {
        $sys = New-FakeWuSystem -InitialState @{ 'WU.ExcludeDriversFromQualityUpdate' = 1 } -FakeBuildNumber 26100
        Invoke-DomainAdoptionCapture -Root $dir -Domain $Script:WOU_WINDOWSUPDATE_DOMAIN_NAME -Properties (& $sys.CaptureReader) | Out-Null
        $schema = Get-WouWindowsUpdateDesiredStateSchema

        $plan = New-DomainPolicyPlan -Domain $Script:WOU_WINDOWSUPDATE_DOMAIN_NAME -DesiredStateSchema $schema -SourceProfile 'BALANCED' -TargetProfile 'PERFORMANCE' -Reader $sys.StructuredReader -AdoptionRoot $dir
        $row = $plan | Where-Object { $_.Property -eq 'WU.ExcludeDriversFromQualityUpdate' }
        Assert-Equal 'NoOp' $row.Action "valore gia' conforme (1) deve produrre NoOp"
    } finally {
        Remove-Item -LiteralPath $dir -Recurse -Force -ErrorAction SilentlyContinue
    }
}

# ═════════════════════════════════════════════════════════════════════════════
# T09 - Managed->Unmanaged
# ═════════════════════════════════════════════════════════════════════════════
Invoke-Test "T09 - Managed->Unmanaged ripristina il valore di adozione" {
    $dir = New-TestDir
    $statePath = Join-Path $dir "winopt.state.json"
    try {
        $sys = New-FakeWuSystem -InitialState @{ 'WU.ExcludeDriversFromQualityUpdate' = 0 } -FakeBuildNumber 26100
        # 0 e' il valore REALE di adozione (tweak preesistente dell'utente).
        $def = [PSCustomObject]@{ Name = $Script:WOU_WINDOWSUPDATE_DOMAIN_NAME; Properties = @((Get-WouWindowsUpdateManifest).Name); CaptureReader = $sys.CaptureReader }
        Invoke-WouDomainAdoption -StatePath $statePath -AdoptionRoot $dir -DomainDefinition $def | Out-Null

        & $sys.Writer 'WU.ExcludeDriversFromQualityUpdate' 1   # simula un ApplyDesired avvenuto

        $planRestore = [PSCustomObject]@{
            Domain = $Script:WOU_WINDOWSUPDATE_DOMAIN_NAME; Property = 'WU.ExcludeDriversFromQualityUpdate'
            SourceManagementState = 'Managed'; TargetManagementState = 'Unmanaged'
            CurrentValue = $null; DesiredValue = $null; ComparisonType = $null
            Action = 'RestoreAdoption'; Reason = 'test'
        }
        $exec = Invoke-WouPlanExecution -Plan @($planRestore) -Writer $sys.Writer -Reader $sys.StructuredReader -AdoptionRoot $dir
        Assert-Equal 'Restored' $exec.Rows[0].ExecutionOutcome "il ripristino deve riuscire"
        Assert-Equal 0 $sys.State['WU.ExcludeDriversFromQualityUpdate'] "deve tornare al valore REALE di adozione (0), non a un default"
    } finally {
        Remove-Item -LiteralPath $dir -Recurse -Force -ErrorAction SilentlyContinue
    }
}

# ═════════════════════════════════════════════════════════════════════════════
# T10 - Ciclo completo dei 3 profili
# ═════════════════════════════════════════════════════════════════════════════
Invoke-Test "T10 - il ciclo PERFORMANCE->BALANCED->AGGRESSIVE->PERFORMANCE produce solo NoOp (valori identici nei 3 profili)" {
    $dir = New-TestDir
    try {
        $initial = @{}
        foreach ($entry in (Get-WouWindowsUpdateManifest)) { $initial[$entry.Name] = 1 }
        $initial['WU.ActiveHours.Start'] = 8
        $initial['WU.ActiveHours.End'] = 23
        $sys = New-FakeWuSystem -InitialState $initial -FakeBuildNumber 26100
        Invoke-DomainAdoptionCapture -Root $dir -Domain $Script:WOU_WINDOWSUPDATE_DOMAIN_NAME -Properties (& $sys.CaptureReader) | Out-Null
        $schema = Get-WouWindowsUpdateDesiredStateSchema

        $sequence = @(@('PERFORMANCE', 'BALANCED'), @('BALANCED', 'AGGRESSIVE'), @('AGGRESSIVE', 'PERFORMANCE'))
        foreach ($pair in $sequence) {
            $plan = New-DomainPolicyPlan -Domain $Script:WOU_WINDOWSUPDATE_DOMAIN_NAME -DesiredStateSchema $schema -SourceProfile $pair[0] -TargetProfile $pair[1] -Reader $sys.StructuredReader -AdoptionRoot $dir
            foreach ($row in $plan) {
                Assert-Equal 'NoOp' $row.Action "con valori gia' conformi e identici nei 3 profili, ogni transizione deve produrre solo NoOp per '$($row.Property)' ($($pair[0])->$($pair[1]))"
            }
        }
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
