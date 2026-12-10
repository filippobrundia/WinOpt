#Requires -Version 5.1
<#
  WinOpt Unificata - Tests\Test-PowerPagefileStorageDomain.ps1
  TASK 14 - Test logici del manifest/schema del Power/Pagefile/Storage
  Domain. Dominio fittizio (nessuna chiamata reale a powercfg/CIM/fsutil)
  ma manifest/schema REALI (la costruzione dello schema chiama le vere
  funzioni di rilevamento, che su questa macchina Linux falliscono in modo
  controllato e ricadono sui default DESKTOP - vedi Domains\
  PowerPagefileStorageDomain.ps1).
#>

Set-StrictMode -Version Latest
$ErrorActionPreference = 'Stop'

. (Join-Path $PSScriptRoot '..\Domains\PowerPagefileStorageDomain.ps1')
. (Join-Path $PSScriptRoot '..\Core\PolicyEngine.ps1')
. (Join-Path $PSScriptRoot '..\Core\PlanExecutor.ps1')
. (Join-Path $PSScriptRoot '..\Core\DomainAdoptionWorkflow.ps1')

$Script:TestsRun    = 0
$Script:TestsPassed = 0
$Script:TestsFailed = 0
$Script:FailedNames = @()

function New-TestDir {
    $dir = Join-Path ([System.IO.Path]::GetTempPath()) ("winopt_pps_test_" + [guid]::NewGuid().ToString('N'))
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
# Sistema fittizio: stesse 5 proprieta' del dominio reale, stato + toggle
# SsdPresent/TrimUnknown/DiskDetectionFails iniettabili per esercitare
# NotApplicable/Unknown senza hardware reale.
# ─────────────────────────────────────────────────────────────────────────────
function New-FakePpsSystem {
    param(
        [hashtable]$InitialState = @{},
        [bool]$SsdPresent = $true,
        [bool]$TrimUnknown = $false,
        [bool]$DiskDetectionFails = $false
    )
    $state = @{}
    foreach ($k in $InitialState.Keys) { $state[$k] = $InitialState[$k] }
    $writeLog = New-Object System.Collections.Generic.List[string]

    $structuredReader = {
        param($PropertyName)
        if ($PropertyName -eq 'Storage.TRIM') {
            if ($DiskDetectionFails) { return [PSCustomObject]@{ Status = 'ReadError'; Value = $null; ErrorMessage = 'rilevamento dischi fallito (fittizio)' } }
            if (-not $SsdPresent) { return [PSCustomObject]@{ Status = 'NotApplicable'; Value = $null; ErrorMessage = 'nessun SSD/NVMe (fittizio)' } }
            if ($TrimUnknown) { return [PSCustomObject]@{ Status = 'ReadError'; Value = $null; ErrorMessage = 'output fsutil non riconosciuto (fittizio)' } }
        }
        if ($state.ContainsKey($PropertyName)) { return [PSCustomObject]@{ Status = 'Found'; Value = $state[$PropertyName] } }
        return [PSCustomObject]@{ Status = 'NotFound'; Value = $null }
    }.GetNewClosure()

    $captureReader = {
        $result = @{}
        foreach ($name in @('Power.Plan', 'Power.HibernateEnabled', 'Power.FastStartup', 'Pagefile.Mode', 'Storage.TRIM')) {
            if ($name -eq 'Storage.TRIM' -and (-not $SsdPresent -or $TrimUnknown -or $DiskDetectionFails)) {
                $result[$name] = New-WouNotPresentMarker
                continue
            }
            if ($state.ContainsKey($name)) { $result[$name] = $state[$name] } else { $result[$name] = New-WouNotPresentMarker }
        }
        return $result
    }.GetNewClosure()

    $writer = {
        param($PropertyName, $Value)
        $writeLog.Add($PropertyName)
        if (Test-WouIsNotPresent -Value $Value) { $state.Remove($PropertyName); return }
        $state[$PropertyName] = $Value
    }.GetNewClosure()

    return [PSCustomObject]@{ State = $state; StructuredReader = $structuredReader; CaptureReader = $captureReader; Writer = $writer; WriteLog = $writeLog }
}

# ═════════════════════════════════════════════════════════════════════════════
# T01 - Manifest/schema
# ═════════════════════════════════════════════════════════════════════════════
Invoke-Test "T01 - il manifest ha 5 proprieta', nomi univoci, coerenti con lo schema" {
    $manifest = Get-WouPowerPagefileStorageManifest
    Assert-Equal 5 $manifest.Count "il manifest deve avere esattamente 5 proprieta' (TASK 3.1 delta: Power.FastStartup aggiunta)"
    $names = $manifest | Select-Object -ExpandProperty Name
    Assert-Equal $names.Count ($names | Select-Object -Unique).Count "nomi univoci"

    $schema = Get-WouPowerPagefileStorageDesiredStateSchema
    Assert-Equal $manifest.Count $schema.Keys.Count "manifest e schema devono coincidere nel numero di proprieta'"
}

Invoke-Test "T01b - proprieta' coerenti nei 3 profili (TASK 3.4.0: Power.Plan=Balanced in BALANCED/AGGRESSIVE, High/Ultimate solo in PERFORMANCE su desktop)" {
    $schema = Get-WouPowerPagefileStorageDesiredStateSchema
    foreach ($propName in $schema.Keys) {
        $perf = $schema[$propName]['PERFORMANCE']
        $bal  = $schema[$propName]['BALANCED']
        $agg  = $schema[$propName]['AGGRESSIVE']
        Assert-Equal $perf.ManagementState $bal.ManagementState "'$propName': PERFORMANCE e BALANCED devono avere lo stesso ManagementState"
        Assert-Equal $bal.ManagementState $agg.ManagementState "'$propName': BALANCED e AGGRESSIVE devono avere lo stesso ManagementState"
        if ($perf.ManagementState -eq 'Managed') {
            Assert-Equal $bal.Value $agg.Value "'$propName': stesso Value fra BALANCED e AGGRESSIVE"
            if ($propName -eq 'Power.Plan') {
                Assert-Equal $Script:WOU_GUID_BALANCED $bal.Value "'Power.Plan': BALANCED deve usare lo schema Balanced"
                Assert-Equal $Script:WOU_GUID_BALANCED $agg.Value "'Power.Plan': AGGRESSIVE deve usare lo schema Balanced"
            } else {
                Assert-Equal $perf.Value $bal.Value "'$propName': stesso Value fra PERFORMANCE e BALANCED"
            }
        }
    }
}

# ═════════════════════════════════════════════════════════════════════════════
# T02 - I22
# ═════════════════════════════════════════════════════════════════════════════
Invoke-Test "T02 - l'adozione cattura tutte e 5 le proprieta'" {
    $dir = New-TestDir
    $statePath = Join-Path $dir "winopt.state.json"
    try {
        $sys = New-FakePpsSystem -InitialState @{
            'Power.Plan' = $Script:WOU_GUID_HIGH_PERF; 'Power.HibernateEnabled' = $false; 'Power.FastStartup' = $true
            'Pagefile.Mode' = 'SystemManaged'; 'Storage.TRIM' = 'Enabled'
        }
        $def = [PSCustomObject]@{ Name = $Script:WOU_PPS_DOMAIN_NAME; Properties = Get-WouPowerPagefileStoragePropertyNames; CaptureReader = $sys.CaptureReader }
        $adopt = Invoke-WouDomainAdoption -StatePath $statePath -AdoptionRoot $dir -DomainDefinition $def
        Assert-Equal 'Adopted' $adopt.Result "l'adozione deve riuscire"
        $snap = Test-DomainAdoptionSnapshot -Root $dir -Domain $Script:WOU_PPS_DOMAIN_NAME
        Assert-Equal 5 $snap.BackupDocument.PropertyCount "devono essere catturate tutte e 5 le proprieta'"
    } finally {
        Remove-Item -LiteralPath $dir -Recurse -Force -ErrorAction SilentlyContinue
    }
}

# ═════════════════════════════════════════════════════════════════════════════
# T03 - Power plan: read/write/restore
# ═════════════════════════════════════════════════════════════════════════════
Invoke-Test "T03 - Power Plan: Managed->Managed applica il GUID desiderato, Managed->Unmanaged ripristina quello di adozione" {
    $dir = New-TestDir
    $statePath = Join-Path $dir "winopt.state.json"
    try {
        $sys = New-FakePpsSystem -InitialState @{ 'Power.Plan' = $Script:WOU_GUID_BALANCED }
        $def = [PSCustomObject]@{ Name = $Script:WOU_PPS_DOMAIN_NAME; Properties = Get-WouPowerPagefileStoragePropertyNames; CaptureReader = $sys.CaptureReader }
        Invoke-WouDomainAdoption -StatePath $statePath -AdoptionRoot $dir -DomainDefinition $def | Out-Null

        $schema = @{ 'Power.Plan' = @{
            'A' = @{ ManagementState = 'Managed'; Value = $Script:WOU_GUID_HIGH_PERF; ComparisonType = 'Exact' }
            'B' = @{ ManagementState = 'Unmanaged' }
        } }
        $planApply = New-DomainPolicyPlan -Domain $Script:WOU_PPS_DOMAIN_NAME -DesiredStateSchema $schema -SourceProfile 'B' -TargetProfile 'A' -Reader $sys.StructuredReader -AdoptionRoot $dir
        $rowApply = $planApply | Where-Object { $_.Property -eq 'Power.Plan' }
        Assert-Equal 'ApplyDesired' $rowApply.Action "GUID diverso da Desired deve produrre ApplyDesired"
        $execApply = Invoke-WouPlanExecution -Plan @($rowApply) -Writer $sys.Writer -Reader $sys.StructuredReader -AdoptionRoot $dir
        Assert-Equal 'Applied' $execApply.Rows[0].ExecutionOutcome "l'applicazione deve riuscire"
        Assert-Equal $Script:WOU_GUID_HIGH_PERF $sys.State['Power.Plan'] "il piano attivo fittizio deve essere quello desiderato"

        $planRestore = New-DomainPolicyPlan -Domain $Script:WOU_PPS_DOMAIN_NAME -DesiredStateSchema $schema -SourceProfile 'A' -TargetProfile 'B' -Reader $sys.StructuredReader -AdoptionRoot $dir
        $rowRestore = $planRestore | Where-Object { $_.Property -eq 'Power.Plan' }
        Assert-Equal 'RestoreAdoption' $rowRestore.Action "A->B deve richiedere RestoreAdoption"
        $execRestore = Invoke-WouPlanExecution -Plan @($rowRestore) -Writer $sys.Writer -Reader $sys.StructuredReader -AdoptionRoot $dir
        Assert-Equal 'Restored' $execRestore.Rows[0].ExecutionOutcome "il ripristino deve riuscire"
        Assert-Equal $Script:WOU_GUID_BALANCED $sys.State['Power.Plan'] "deve tornare al GUID REALE di adozione (Balanced), non a un default"
    } finally {
        Remove-Item -LiteralPath $dir -Recurse -Force -ErrorAction SilentlyContinue
    }
}

# ═════════════════════════════════════════════════════════════════════════════
# T04 - Pagefile SystemManaged
# ═════════════════════════════════════════════════════════════════════════════
Invoke-Test "T04 - Pagefile: SystemManaged e' l'unico valore Desired nel manifest (decisione congelata)" {
    $schema = Get-WouPowerPagefileStorageDesiredStateSchema
    foreach ($p in @('PERFORMANCE', 'BALANCED', 'AGGRESSIVE')) {
        Assert-Equal 'SystemManaged' $schema['Pagefile.Mode'][$p].Value "Pagefile.Mode deve essere SystemManaged in '$p'"
    }
}

# ═════════════════════════════════════════════════════════════════════════════
# T05 - Pagefile Custom: rappresentabile ma non scrivibile senza dati congelati
# ═════════════════════════════════════════════════════════════════════════════
Invoke-Test "T05 - Pagefile: 'Custom' e' rappresentabile come stato (Reader/comparazione), ma il Writer reale rifiuta di scriverlo senza dimensioni congelate" {
    $sys = New-FakePpsSystem -InitialState @{ 'Pagefile.Mode' = 'Custom' }
    $r = Invoke-DomainPropertyVerify -Domain 'D' -Property 'Pagefile.Mode' -ExpectedValue 'SystemManaged' -Reader $sys.StructuredReader -ComparisonType 'Exact'
    Assert-Equal 'Mismatch' $r.Outcome "'Custom' reale contro 'SystemManaged' desiderato deve essere un Mismatch riconosciuto, non un errore"

    # Il Writer REALE (non quello fittizio di questo test) deve rifiutare
    # esplicitamente un tentativo di scrivere Custom - verificato qui
    # chiamando la funzione vera del dominio, isolata dal resto.
    $threw = $false
    try { Set-WouPagefileMode -Mode 'Custom' } catch { $threw = $true; Assert-True ($_.Exception.Message -like '*congelate*' -or $_.Exception.Message -like '*non supportata*') "il motivo deve essere esplicito" }
    Assert-True $threw "il Writer reale deve rifiutare 'Custom' senza dimensioni congelate, mai scriverlo con un default arbitrario"
}

# ═════════════════════════════════════════════════════════════════════════════
# T06 - Restore completo pagefile
# ═════════════════════════════════════════════════════════════════════════════
Invoke-Test "T06 - Pagefile: Managed->Unmanaged ripristina la modalita' REALE di adozione" {
    $dir = New-TestDir
    $statePath = Join-Path $dir "winopt.state.json"
    try {
        $sys = New-FakePpsSystem -InitialState @{ 'Pagefile.Mode' = 'Custom' }   # tweak preesistente dell'utente
        $def = [PSCustomObject]@{ Name = $Script:WOU_PPS_DOMAIN_NAME; Properties = Get-WouPowerPagefileStoragePropertyNames; CaptureReader = $sys.CaptureReader }
        Invoke-WouDomainAdoption -StatePath $statePath -AdoptionRoot $dir -DomainDefinition $def | Out-Null

        & $sys.Writer 'Pagefile.Mode' 'SystemManaged'   # simula un ApplyDesired avvenuto

        $planRestore = [PSCustomObject]@{
            Domain = $Script:WOU_PPS_DOMAIN_NAME; Property = 'Pagefile.Mode'
            SourceManagementState = 'Managed'; TargetManagementState = 'Unmanaged'
            CurrentValue = $null; DesiredValue = $null; ComparisonType = $null
            Action = 'RestoreAdoption'; Reason = 'test'
        }
        $exec = Invoke-WouPlanExecution -Plan @($planRestore) -Writer $sys.Writer -Reader $sys.StructuredReader -AdoptionRoot $dir
        Assert-Equal 'Restored' $exec.Rows[0].ExecutionOutcome "il ripristino deve riuscire"
        Assert-Equal 'Custom' $sys.State['Pagefile.Mode'] "deve tornare a 'Custom' (valore REALE di adozione), non a SystemManaged"
    } finally {
        Remove-Item -LiteralPath $dir -Recurse -Force -ErrorAction SilentlyContinue
    }
}

# ═════════════════════════════════════════════════════════════════════════════
# T07 - TRIM su SSD
# ═════════════════════════════════════════════════════════════════════════════
Invoke-Test "T07 - TRIM: con SSD presente e disabilitato, ApplyDesired lo riabilita correttamente" {
    $dir = New-TestDir
    try {
        $sys = New-FakePpsSystem -SsdPresent $true -InitialState @{ 'Storage.TRIM' = 'Disabled' }
        Invoke-DomainAdoptionCapture -Root $dir -Domain $Script:WOU_PPS_DOMAIN_NAME -Properties (& $sys.CaptureReader) | Out-Null
        $schema = Get-WouPowerPagefileStorageDesiredStateSchema

        $plan = New-DomainPolicyPlan -Domain $Script:WOU_PPS_DOMAIN_NAME -DesiredStateSchema $schema -SourceProfile 'BALANCED' -TargetProfile 'PERFORMANCE' -Reader $sys.StructuredReader -AdoptionRoot $dir
        $row = $plan | Where-Object { $_.Property -eq 'Storage.TRIM' }
        Assert-Equal 'ApplyDesired' $row.Action "TRIM disabilitato con SSD presente deve produrre ApplyDesired"

        $exec = Invoke-WouPlanExecution -Plan @($row) -Writer $sys.Writer -Reader $sys.StructuredReader -AdoptionRoot $dir
        Assert-Equal 'Applied' $exec.Rows[0].ExecutionOutcome "la riabilitazione deve riuscire"
        Assert-Equal 'Enabled' $sys.State['Storage.TRIM'] "TRIM deve risultare abilitato"
    } finally {
        Remove-Item -LiteralPath $dir -Recurse -Force -ErrorAction SilentlyContinue
    }
}

# ═════════════════════════════════════════════════════════════════════════════
# T08 - Comportamento su HDD (nessun SSD)
# ═════════════════════════════════════════════════════════════════════════════
Invoke-Test "T08 - TRIM: nessun SSD/NVMe rilevato -> NotApplicable, MAI una regola cieca applicata a HDD" {
    $dir = New-TestDir
    try {
        $sys = New-FakePpsSystem -SsdPresent $false
        Invoke-DomainAdoptionCapture -Root $dir -Domain $Script:WOU_PPS_DOMAIN_NAME -Properties (& $sys.CaptureReader) | Out-Null
        $schema = Get-WouPowerPagefileStorageDesiredStateSchema

        $plan = New-DomainPolicyPlan -Domain $Script:WOU_PPS_DOMAIN_NAME -DesiredStateSchema $schema -SourceProfile 'BALANCED' -TargetProfile 'PERFORMANCE' -Reader $sys.StructuredReader -AdoptionRoot $dir
        $row = $plan | Where-Object { $_.Property -eq 'Storage.TRIM' }
        Assert-Equal 'NotApplicable' $row.Action "senza SSD/NVMe, TRIM deve essere NotApplicable"

        $exec = Invoke-WouPlanExecution -Plan @($row) -Writer $sys.Writer -Reader $sys.StructuredReader -AdoptionRoot $dir
        Assert-Equal 'NotApplicable' $exec.Rows[0].ExecutionOutcome "l'esecuzione deve confermare NotApplicable"
        Assert-Equal 0 (@($sys.WriteLog)).Count "nessuna scrittura fsutil deve avvenire su un sistema senza SSD/NVMe"
    } finally {
        Remove-Item -LiteralPath $dir -Recurse -Force -ErrorAction SilentlyContinue
    }
}

# ═════════════════════════════════════════════════════════════════════════════
# T09 - NotApplicable (duplicato esplicito, come richiesto dalla checklist)
# ═════════════════════════════════════════════════════════════════════════════
Invoke-Test "T09 - NotApplicable non produce mai una scrittura, ed e' distinto da Unknown" {
    $sys = New-FakePpsSystem -SsdPresent $false
    $r = Invoke-DomainPropertyVerify -Domain 'D' -Property 'Storage.TRIM' -ExpectedValue 'Enabled' -Reader $sys.StructuredReader -ComparisonType 'Exact'
    Assert-Equal 'NotApplicable' $r.Outcome "nessun SSD deve produrre NotApplicable"
    Assert-True ($r.Outcome -ne 'Unknown') "NotApplicable non deve mai coincidere con Unknown"
}

# ═════════════════════════════════════════════════════════════════════════════
# T10 - Unknown (stato non determinabile)
# ═════════════════════════════════════════════════════════════════════════════
Invoke-Test "T10 - stato TRIM non determinabile (output fsutil irriconoscibile) produce Unknown, nessuna azione per precauzione" {
    $dir = New-TestDir
    try {
        $sys = New-FakePpsSystem -SsdPresent $true -TrimUnknown $true
        Invoke-DomainAdoptionCapture -Root $dir -Domain $Script:WOU_PPS_DOMAIN_NAME -Properties (& $sys.CaptureReader) | Out-Null
        $schema = Get-WouPowerPagefileStorageDesiredStateSchema

        $plan = New-DomainPolicyPlan -Domain $Script:WOU_PPS_DOMAIN_NAME -DesiredStateSchema $schema -SourceProfile 'BALANCED' -TargetProfile 'PERFORMANCE' -Reader $sys.StructuredReader -AdoptionRoot $dir
        $row = $plan | Where-Object { $_.Property -eq 'Storage.TRIM' }
        Assert-Equal 'Unknown' $row.Action "stato non determinabile deve produrre Unknown, mai un'azione"

        $exec = Invoke-WouPlanExecution -Plan @($row) -Writer $sys.Writer -Reader $sys.StructuredReader -AdoptionRoot $dir
        Assert-Equal 'Blocked' $exec.Rows[0].ExecutionOutcome "Unknown in esecuzione diventa Blocked, mai un tentativo di scrittura"
        Assert-Equal 0 (@($sys.WriteLog)).Count "nessuna scrittura deve avvenire con stato non determinabile"
    } finally {
        Remove-Item -LiteralPath $dir -Recurse -Force -ErrorAction SilentlyContinue
    }
}

# ═════════════════════════════════════════════════════════════════════════════
# T11 - Managed->Managed
# ═════════════════════════════════════════════════════════════════════════════
Invoke-Test "T11 - Managed->Managed con valore gia' conforme produce NoOp reale" {
    $dir = New-TestDir
    try {
        $sys = New-FakePpsSystem -InitialState @{ 'Power.HibernateEnabled' = $false }
        Invoke-DomainAdoptionCapture -Root $dir -Domain $Script:WOU_PPS_DOMAIN_NAME -Properties (& $sys.CaptureReader) | Out-Null
        $schema = Get-WouPowerPagefileStorageDesiredStateSchema

        $plan = New-DomainPolicyPlan -Domain $Script:WOU_PPS_DOMAIN_NAME -DesiredStateSchema $schema -SourceProfile 'BALANCED' -TargetProfile 'PERFORMANCE' -Reader $sys.StructuredReader -AdoptionRoot $dir
        $row = $plan | Where-Object { $_.Property -eq 'Power.HibernateEnabled' }
        Assert-Equal 'NoOp' $row.Action "hibernazione gia' disattivata contro Desired=disattivata deve produrre NoOp"
    } finally {
        Remove-Item -LiteralPath $dir -Recurse -Force -ErrorAction SilentlyContinue
    }
}

# ═════════════════════════════════════════════════════════════════════════════
# T12 - Managed->Unmanaged
# ═════════════════════════════════════════════════════════════════════════════
Invoke-Test "T12 - Managed->Unmanaged ripristina lo stato REALE di adozione per Storage.TRIM" {
    $dir = New-TestDir
    $statePath = Join-Path $dir "winopt.state.json"
    try {
        $sys = New-FakePpsSystem -SsdPresent $true -InitialState @{ 'Storage.TRIM' = 'Disabled' }   # deliberatamente disabilitato dall'utente
        $def = [PSCustomObject]@{ Name = $Script:WOU_PPS_DOMAIN_NAME; Properties = Get-WouPowerPagefileStoragePropertyNames; CaptureReader = $sys.CaptureReader }
        Invoke-WouDomainAdoption -StatePath $statePath -AdoptionRoot $dir -DomainDefinition $def | Out-Null

        & $sys.Writer 'Storage.TRIM' 'Enabled'   # simula un ApplyDesired avvenuto

        $planRestore = [PSCustomObject]@{
            Domain = $Script:WOU_PPS_DOMAIN_NAME; Property = 'Storage.TRIM'
            SourceManagementState = 'Managed'; TargetManagementState = 'Unmanaged'
            CurrentValue = $null; DesiredValue = $null; ComparisonType = $null
            Action = 'RestoreAdoption'; Reason = 'test'
        }
        $exec = Invoke-WouPlanExecution -Plan @($planRestore) -Writer $sys.Writer -Reader $sys.StructuredReader -AdoptionRoot $dir
        Assert-Equal 'Restored' $exec.Rows[0].ExecutionOutcome "il ripristino deve riuscire"
        Assert-Equal 'Disabled' $sys.State['Storage.TRIM'] "deve tornare a 'Disabled' (scelta REALE dell'utente), non a Enabled"
    } finally {
        Remove-Item -LiteralPath $dir -Recurse -Force -ErrorAction SilentlyContinue
    }
}

# ═════════════════════════════════════════════════════════════════════════════
# T13 - Ciclo completo dei 3 profili
# ═════════════════════════════════════════════════════════════════════════════
Invoke-Test "T13 - il ciclo PERFORMANCE->BALANCED->AGGRESSIVE->PERFORMANCE applica Power.Plan solo quando il profilo cambia schema" {
    $dir = New-TestDir
    try {
        $schema = Get-WouPowerPagefileStorageDesiredStateSchema
        $perfPlan = $schema['Power.Plan']['PERFORMANCE'].Value
        $balPlan  = $schema['Power.Plan']['BALANCED'].Value
        $sys = New-FakePpsSystem -InitialState @{
            'Power.Plan' = $perfPlan; 'Power.HibernateEnabled' = $false; 'Power.FastStartup' = $false
            'Pagefile.Mode' = 'SystemManaged'; 'Storage.TRIM' = 'Enabled'
        }
        Invoke-DomainAdoptionCapture -Root $dir -Domain $Script:WOU_PPS_DOMAIN_NAME -Properties (& $sys.CaptureReader) | Out-Null

        # PERFORMANCE -> BALANCED
        $plan1 = New-DomainPolicyPlan -Domain $Script:WOU_PPS_DOMAIN_NAME -DesiredStateSchema $schema -SourceProfile 'PERFORMANCE' -TargetProfile 'BALANCED' -Reader $sys.StructuredReader -AdoptionRoot $dir
        $exec1 = Invoke-WouPlanExecution -Plan $plan1 -Writer $sys.Writer -Reader $sys.StructuredReader -AdoptionRoot $dir
        Assert-Equal 'Success' $exec1.PlanOutcome "PERFORMANCE->BALANCED deve riuscire"
        Assert-Equal $balPlan $sys.State['Power.Plan'] "in BALANCED Power.Plan deve essere Balanced"

        # BALANCED -> AGGRESSIVE (stessi valori -> tutto NoOp)
        $plan2 = New-DomainPolicyPlan -Domain $Script:WOU_PPS_DOMAIN_NAME -DesiredStateSchema $schema -SourceProfile 'BALANCED' -TargetProfile 'AGGRESSIVE' -Reader $sys.StructuredReader -AdoptionRoot $dir
        foreach ($row in $plan2) {
            Assert-Equal 'NoOp' $row.Action "BALANCED->AGGRESSIVE deve produrre NoOp per '$($row.Property)'"
        }

        # AGGRESSIVE -> PERFORMANCE
        $plan3 = New-DomainPolicyPlan -Domain $Script:WOU_PPS_DOMAIN_NAME -DesiredStateSchema $schema -SourceProfile 'AGGRESSIVE' -TargetProfile 'PERFORMANCE' -Reader $sys.StructuredReader -AdoptionRoot $dir
        $exec3 = Invoke-WouPlanExecution -Plan $plan3 -Writer $sys.Writer -Reader $sys.StructuredReader -AdoptionRoot $dir
        Assert-Equal 'Success' $exec3.PlanOutcome "AGGRESSIVE->PERFORMANCE deve riuscire"
        Assert-Equal $perfPlan $sys.State['Power.Plan'] "in PERFORMANCE Power.Plan deve tornare allo schema PERFORMANCE"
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
