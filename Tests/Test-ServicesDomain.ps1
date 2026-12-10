#Requires -Version 5.1
<#
  WinOpt Unificata - Tests\Test-ServicesDomain.ps1
  TASK 11 - Test logici del manifest/schema del Services Domain.

  Usano il manifest REALE (Get-WouServicesRawTable/Manifest/Schema, da
  Domains\ServicesDomain.ps1) ma un sistema fittizio (nessun Get-Service/
  Set-Service reale) - stesso approccio del TASK 10. La validazione contro
  servizi reali e' in Test-ServicesDomain-Sandbox.ps1 e -LIVE.ps1.
#>

Set-StrictMode -Version Latest
$ErrorActionPreference = 'Stop'

. (Join-Path $PSScriptRoot '..\Domains\ServicesDomain.ps1')
. (Join-Path $PSScriptRoot '..\Core\PolicyEngine.ps1')
. (Join-Path $PSScriptRoot '..\Core\PlanExecutor.ps1')
. (Join-Path $PSScriptRoot '..\Core\DomainAdoptionWorkflow.ps1')
. (Join-Path $PSScriptRoot '..\Core\StateStore.ps1')
. (Join-Path $PSScriptRoot '..\Core\AdoptionStore.ps1')
. (Join-Path $PSScriptRoot '..\Core\RestoreEngine.ps1')
. (Join-Path $PSScriptRoot '..\Core\VerifyEngine.ps1')
. (Join-Path $PSScriptRoot '..\Core\ProfileTransitionOrchestrator.ps1')
. (Join-Path $PSScriptRoot '..\Core\ProfileDomainRegistry.ps1')

$Script:TestsRun    = 0
$Script:TestsPassed = 0
$Script:TestsFailed = 0
$Script:FailedNames = @()

function New-TestDir {
    $dir = Join-Path ([System.IO.Path]::GetTempPath()) ("winopt_svc_test_" + [guid]::NewGuid().ToString('N'))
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
# Sistema fittizio di servizi: hashtable Name -> { Exists; StartType; Status }
# + Reader/Writer/CaptureReader che rispettano ESATTAMENTE gli stessi
# contratti del dominio reale (Svc.<Nome>.<Faccia>, NotApplicable per
# assenza durante il confronto, NotPresent per cattura/restore) ma senza
# mai chiamare Get-Service/Set-Service reali.
# ─────────────────────────────────────────────────────────────────────────────
function New-FakeServicesSystem {
    param([hashtable]$InitialState = @{})   # Name -> @{ Exists; StartType; Status }
    $state = @{}
    foreach ($k in $InitialState.Keys) { $state[$k] = $InitialState[$k].Clone() }
    $writeLog = New-Object System.Collections.Generic.List[string]

    $parseProp = {
        param($PropertyName)
        if ($PropertyName -notmatch '^Svc\.(.+)\.(StartType|Status)$') { throw "Nome proprieta' non riconosciuto: $PropertyName" }
        return @{ Service = $Matches[1]; Facet = $Matches[2] }
    }.GetNewClosure()

    $structuredReader = {
        param($PropertyName)
        $p = & $parseProp $PropertyName
        if (-not $state.ContainsKey($p.Service) -or -not $state[$p.Service].Exists) {
            return [PSCustomObject]@{ Status = 'NotApplicable'; Value = $null; ErrorMessage = "Servizio '$($p.Service)' non installato (fittizio)" }
        }
        $val = $state[$p.Service][$p.Facet]
        return [PSCustomObject]@{ Status = 'Found'; Value = $val }
    }.GetNewClosure()

    $captureReader = {
        $result = @{}
        foreach ($svcName in (Get-WouServicesServiceNames)) {
            if ($state.ContainsKey($svcName) -and $state[$svcName].Exists) {
                $result["Svc.$svcName.StartType"] = $state[$svcName].StartType
                $result["Svc.$svcName.Status"]     = $state[$svcName].Status
            } else {
                $result["Svc.$svcName.StartType"] = New-WouNotPresentMarker
                $result["Svc.$svcName.Status"]     = New-WouNotPresentMarker
            }
        }
        return $result
    }.GetNewClosure()

    $writer = {
        param($PropertyName, $Value)
        $p = & $parseProp $PropertyName
        $writeLog.Add($PropertyName)
        if (Test-WouIsNotPresent -Value $Value) {
            if ($state.ContainsKey($p.Service) -and $state[$p.Service].Exists) {
                throw "Ripristino verso assenza richiesto ma il servizio fittizio '$($p.Service)' esiste ancora."
            }
            return
        }
        if (-not $state.ContainsKey($p.Service)) { $state[$p.Service] = @{ Exists = $true; StartType = $null; Status = $null } }
        $state[$p.Service][$p.Facet] = $Value
    }.GetNewClosure()

    return [PSCustomObject]@{ State = $state; StructuredReader = $structuredReader; CaptureReader = $captureReader; Writer = $writer; WriteLog = $writeLog }
}

# ═════════════════════════════════════════════════════════════════════════════
# T01 - Struttura del manifest/schema
# ═════════════════════════════════════════════════════════════════════════════
Invoke-Test "T01 - il manifest ha nomi univoci, campi validi, e lo schema copre le stesse proprieta'" {
    $rows = Get-WouServicesRawTable
    Assert-True ($rows.Count -ge 20) "il manifest deve essere sostanziale, trovate $($rows.Count) proprieta'"

    $names = $rows | Select-Object -ExpandProperty Name
    Assert-Equal $names.Count ($names | Select-Object -Unique).Count "tutti i nomi devono essere univoci"

    foreach ($row in $rows) {
        Assert-True ($row.Name -match '^Svc\.(.+)\.(StartType|Status)$') "il nome deve rispettare la convenzione Svc.<Nome>.<Faccia>: '$($row.Name)'"
        Assert-True (@('StartType', 'Status') -contains $row.Facet) "Facet deve essere StartType o Status per '$($row.Name)'"
        Assert-Equal 'Exact' $row.ComparisonType "ComparisonType deve essere Exact (enum stringa) per '$($row.Name)'"
    }

    $names2 = Get-WouServicesPropertyNames
    $schema = Get-WouServicesDesiredStateSchema
    Assert-Equal $names2.Count $schema.Keys.Count "manifest e schema devono coprire lo stesso numero di proprieta'"
}

Invoke-Test "T01b - nessun servizio della blocklist di sicurezza compare nel manifest" {
    $svcNames = Get-WouServicesServiceNames
    foreach ($forbidden in $Script:WOU_SVC_FORBIDDEN_NAMES) {
        Assert-True ($svcNames -notcontains $forbidden) "'$forbidden' e' nella blocklist di sicurezza: non deve mai comparire nel manifest gestito"
    }
}

# ═════════════════════════════════════════════════════════════════════════════
# T02 - I22 su tutti i profili
# ═════════════════════════════════════════════════════════════════════════════
Invoke-Test "T02 - ogni proprieta' dichiara un ManagementState per tutti e 3 i profili (I22)" {
    $schema = Get-WouServicesDesiredStateSchema
    foreach ($propName in $schema.Keys) {
        foreach ($profileName in @('PERFORMANCE', 'BALANCED', 'AGGRESSIVE')) {
            $entry = $schema[$propName][$profileName]
            Assert-True ($null -ne $entry) "'$propName' deve avere una dichiarazione per '$profileName'"
            Assert-True (@('Managed', 'Unmanaged') -contains $entry.ManagementState) "'$propName'/'$profileName' ManagementState valido"
        }
    }
}

# ═════════════════════════════════════════════════════════════════════════════
# T03 - Stati StartType, incluso AutomaticDelayedStart
# ═════════════════════════════════════════════════════════════════════════════
Invoke-Test "T03 - i 4 stati StartType (incluso AutomaticDelayedStart) sono confrontati correttamente" {
    $sys = New-FakeServicesSystem -InitialState @{ 'FakeSvc' = @{ Exists = $true; StartType = 'AutomaticDelayedStart'; Status = 'Running' } }
    $reader = { param($p) & $sys.StructuredReader $p }

    foreach ($case in @(
        @{ Expected = 'AutomaticDelayedStart'; Outcome = 'Match' }
        @{ Expected = 'Automatic'; Outcome = 'Mismatch' }
        @{ Expected = 'Manual'; Outcome = 'Mismatch' }
        @{ Expected = 'Disabled'; Outcome = 'Mismatch' }
    )) {
        $r = Invoke-DomainPropertyVerify -Domain 'D' -Property 'Svc.FakeSvc.StartType' -ExpectedValue $case.Expected -Reader $sys.StructuredReader -ComparisonType 'Exact'
        Assert-Equal $case.Outcome $r.Outcome "Expected='$($case.Expected)' contro reale 'AutomaticDelayedStart' deve essere $($case.Outcome)"
    }
}

# ═════════════════════════════════════════════════════════════════════════════
# T04 - Running/Stopped, separato da StartType
# ═════════════════════════════════════════════════════════════════════════════
Invoke-Test "T04 - Status (Running/Stopped) e' confrontato indipendentemente da StartType" {
    $sys = New-FakeServicesSystem -InitialState @{ 'FakeSvc' = @{ Exists = $true; StartType = 'Manual'; Status = 'Stopped' } }
    $rStart = Invoke-DomainPropertyVerify -Domain 'D' -Property 'Svc.FakeSvc.StartType' -ExpectedValue 'Manual' -Reader $sys.StructuredReader -ComparisonType 'Exact'
    $rStatus = Invoke-DomainPropertyVerify -Domain 'D' -Property 'Svc.FakeSvc.Status' -ExpectedValue 'Running' -Reader $sys.StructuredReader -ComparisonType 'Exact'
    Assert-Equal 'Match' $rStart.Outcome "StartType='Manual' deve corrispondere"
    Assert-Equal 'Mismatch' $rStatus.Outcome "Status='Stopped' reale contro Desired='Running' deve essere Mismatch, indipendentemente da StartType"
}

# ═════════════════════════════════════════════════════════════════════════════
# T05 - DelayedAutoStart come modificatore di StartType, non proprieta' a se'
# ═════════════════════════════════════════════════════════════════════════════
Invoke-Test "T05 - 'Automatic' e 'AutomaticDelayedStart' sono valori distinti dello stesso StartType, mai confusi" {
    $sys = New-FakeServicesSystem -InitialState @{ 'FakeSvc' = @{ Exists = $true; StartType = 'Automatic'; Status = 'Running' } }
    $r = Invoke-DomainPropertyVerify -Domain 'D' -Property 'Svc.FakeSvc.StartType' -ExpectedValue 'AutomaticDelayedStart' -Reader $sys.StructuredReader -ComparisonType 'Exact'
    Assert-Equal 'Mismatch' $r.Outcome "'Automatic' semplice non deve mai risultare uguale a 'AutomaticDelayedStart'"
}

# ═════════════════════════════════════════════════════════════════════════════
# T06 - Servizio assente -> NotApplicable, non FAIL
# ═════════════════════════════════════════════════════════════════════════════
Invoke-Test "T06 - un servizio assente produce Action=NotApplicable in pianificazione, mai un delta ne' un fallimento" {
    $dir = New-TestDir
    try {
        $sys = New-FakeServicesSystem   # nessun servizio esiste
        Invoke-DomainAdoptionCapture -Root $dir -Domain $Script:WOU_SERVICES_DOMAIN_NAME -Properties (& $sys.CaptureReader) | Out-Null
        $schema = Get-WouServicesDesiredStateSchema

        $plan = New-DomainPolicyPlan -Domain $Script:WOU_SERVICES_DOMAIN_NAME -DesiredStateSchema $schema -SourceProfile 'BALANCED' -TargetProfile 'PERFORMANCE' -Reader $sys.StructuredReader -AdoptionRoot $dir
        $row = $plan | Where-Object { $_.Property -eq 'Svc.DiagTrack.StartType' }
        Assert-Equal 'NotApplicable' $row.Action "un servizio assente deve produrre Action=NotApplicable"

        $exec = Invoke-WouPlanExecution -Plan @($row) -Writer $sys.Writer -Reader $sys.StructuredReader -AdoptionRoot $dir
        Assert-Equal 'NotApplicable' $exec.Rows[0].ExecutionOutcome "l'esecuzione deve confermare NotApplicable"
        Assert-Equal 0 (@($sys.WriteLog)).Count "nessuna scrittura deve avvenire per un servizio assente"
    } finally {
        Remove-Item -LiteralPath $dir -Recurse -Force -ErrorAction SilentlyContinue
    }
}

# ═════════════════════════════════════════════════════════════════════════════
# T07 - Servizio presente ma non leggibile -> Unknown
# ═════════════════════════════════════════════════════════════════════════════
Invoke-Test "T07 - un servizio presente ma non leggibile (es. driver kernel) produce Unknown, distinto da NotApplicable" {
    $reader = { param($p) [PSCustomObject]@{ Status = 'ReadError'; Value = $null; ErrorMessage = "servizio driver kernel (Boot/System) - non gestibile" } }
    $r = Invoke-DomainPropertyVerify -Domain 'D' -Property 'Svc.FakeDriver.StartType' -ExpectedValue 'Manual' -Reader $reader -ComparisonType 'Exact'
    Assert-Equal 'Unknown' $r.Outcome "un servizio presente ma illeggibile/non gestibile deve produrre Unknown"
    Assert-True ($r.Outcome -ne 'NotApplicable') "Unknown (presente ma illeggibile) non deve mai coincidere con NotApplicable (assente)"
}

# ═════════════════════════════════════════════════════════════════════════════
# T08 - Managed->Managed reale (dominio fittizio)
# ═════════════════════════════════════════════════════════════════════════════
Invoke-Test "T08 - Managed->Managed con valore realmente diverso produce ApplyDesired e lo applica correttamente" {
    $dir = New-TestDir
    try {
        $sys = New-FakeServicesSystem -InitialState @{ 'DiagTrack' = @{ Exists = $true; StartType = 'Automatic'; Status = 'Running' } }
        Invoke-DomainAdoptionCapture -Root $dir -Domain $Script:WOU_SERVICES_DOMAIN_NAME -Properties (& $sys.CaptureReader) | Out-Null
        $schema = Get-WouServicesDesiredStateSchema

        $plan = New-DomainPolicyPlan -Domain $Script:WOU_SERVICES_DOMAIN_NAME -DesiredStateSchema $schema -SourceProfile 'BALANCED' -TargetProfile 'PERFORMANCE' -Reader $sys.StructuredReader -AdoptionRoot $dir
        $row = $plan | Where-Object { $_.Property -eq 'Svc.DiagTrack.StartType' }
        Assert-Equal 'ApplyDesired' $row.Action "DiagTrack Automatic reale contro Desired Disabled deve produrre ApplyDesired"

        $exec = Invoke-WouPlanExecution -Plan @($row) -Writer $sys.Writer -Reader $sys.StructuredReader -AdoptionRoot $dir
        Assert-Equal 'Applied' $exec.Rows[0].ExecutionOutcome "l'applicazione deve riuscire"
        Assert-Equal 'Disabled' $sys.State['DiagTrack'].StartType "il valore fittizio deve riflettere il nuovo StartType"
    } finally {
        Remove-Item -LiteralPath $dir -Recurse -Force -ErrorAction SilentlyContinue
    }
}

# ═════════════════════════════════════════════════════════════════════════════
# T09 - Managed->Unmanaged con restore completo
# ═════════════════════════════════════════════════════════════════════════════
Invoke-Test "T09 - Managed->Unmanaged ripristina lo StartType di adozione (SysMain: PERFORMANCE Managed -> AGGRESSIVE Unmanaged)" {
    $dir = New-TestDir
    try {
        $sys = New-FakeServicesSystem -InitialState @{ 'SysMain' = @{ Exists = $true; StartType = 'Manual'; Status = 'Stopped' } }
        Invoke-DomainAdoptionCapture -Root $dir -Domain $Script:WOU_SERVICES_DOMAIN_NAME -Properties (& $sys.CaptureReader) | Out-Null
        # 'SysMain' era 'Manual' all'adozione (tweak preesistente dell'utente, non un default WinOpt).

        $schema = Get-WouServicesDesiredStateSchema
        $plan = New-DomainPolicyPlan -Domain $Script:WOU_SERVICES_DOMAIN_NAME -DesiredStateSchema $schema -SourceProfile 'PERFORMANCE' -TargetProfile 'AGGRESSIVE' -Reader $sys.StructuredReader -AdoptionRoot $dir
        $row = $plan | Where-Object { $_.Property -eq 'Svc.SysMain.StartType' }
        Assert-Equal 'RestoreAdoption' $row.Action "PERFORMANCE Managed -> AGGRESSIVE Unmanaged deve produrre RestoreAdoption"

        $exec = Invoke-WouPlanExecution -Plan @($row) -Writer $sys.Writer -Reader $sys.StructuredReader -AdoptionRoot $dir
        Assert-Equal 'Restored' $exec.Rows[0].ExecutionOutcome "il ripristino deve riuscire"
        Assert-Equal 'Manual' $sys.State['SysMain'].StartType "SysMain deve tornare al valore REALE di adozione (Manual, il tweak preesistente), non a un default"
    } finally {
        Remove-Item -LiteralPath $dir -Recurse -Force -ErrorAction SilentlyContinue
    }
}

# ═════════════════════════════════════════════════════════════════════════════
# T10 - Ciclo PERFORMANCE->BALANCED->AGGRESSIVE->PERFORMANCE
# ═════════════════════════════════════════════════════════════════════════════
Invoke-Test "T10 - il ciclo completo dei 3 profili produce piani coerenti, senza Unknown inatteso" {
    $dir = New-TestDir
    try {
        $initial = @{}
        foreach ($svcName in (Get-WouServicesServiceNames)) {
            $initial[$svcName] = @{ Exists = $true; StartType = 'Manual'; Status = 'Stopped' }
        }
        $sys = New-FakeServicesSystem -InitialState $initial
        Invoke-DomainAdoptionCapture -Root $dir -Domain $Script:WOU_SERVICES_DOMAIN_NAME -Properties (& $sys.CaptureReader) | Out-Null
        $schema = Get-WouServicesDesiredStateSchema

        $sequence = @(@('PERFORMANCE', 'BALANCED'), @('BALANCED', 'AGGRESSIVE'), @('AGGRESSIVE', 'PERFORMANCE'))
        foreach ($pair in $sequence) {
            $plan = New-DomainPolicyPlan -Domain $Script:WOU_SERVICES_DOMAIN_NAME -DesiredStateSchema $schema -SourceProfile $pair[0] -TargetProfile $pair[1] -Reader $sys.StructuredReader -AdoptionRoot $dir
            foreach ($row in $plan) {
                Assert-True (@('NoOp', 'ApplyDesired', 'RestoreAdoption', 'Unknown', 'NotApplicable') -contains $row.Action) "azione riconosciuta per '$($row.Property)'"
                Assert-True ($row.Action -ne 'Unknown') "nessuna riga deve essere Unknown quando tutti i servizi esistono e sono leggibili - trovato per '$($row.Property)' ($($row.Reason))"
            }
            $exec = Invoke-WouPlanExecution -Plan $plan -Writer $sys.Writer -Reader $sys.StructuredReader -AdoptionRoot $dir
            Assert-Equal 'Success' $exec.PlanOutcome "$($pair[0])->$($pair[1]) deve riuscire interamente"
        }
    } finally {
        Remove-Item -LiteralPath $dir -Recurse -Force -ErrorAction SilentlyContinue
    }
}

# ═════════════════════════════════════════════════════════════════════════════
# T11-T15 (TASK 20I) - BUG REALE TROVATO SU WINDOWS: AGGRESSIVE->PERFORMANCE
# ha prodotto WriteFailed su Svc.WSearch.Status ("Impossibile avviare il
# servizio... StartType e' ancora Disabled"). Causa confermata leggendo il
# codice reale: Core\PolicyEngine.ps1 itera $DesiredStateSchema.Keys su un
# hashtable ORDINARIO (non [ordered]) - l'ordine dichiarato nella tabella
# grezza (StartType prima di Status) si perde. Fix: Sort-WouServicesPlanRows
# (nuova, in questo dominio) riordina il PIANO GIA' COSTRUITO in base alla
# direzione reale della transizione - MAI un controllo "if $service -eq
# 'WSearch'", generico per qualunque servizio con entrambe le proprieta'.
# ═════════════════════════════════════════════════════════════════════════════

Invoke-Test "T11 - Scenario A: Disabled+Stopped -> Automatic+Running: StartType deve eseguire prima di Status (mai avviare un servizio Disabled)" {
    $planRows = @(
        [PSCustomObject]@{ Domain = $Script:WOU_SERVICES_DOMAIN_NAME; Property = 'Svc.WSearch.Status'; Action = 'RestoreAdoption'; DesiredValue = 'Running' }
        [PSCustomObject]@{ Domain = $Script:WOU_SERVICES_DOMAIN_NAME; Property = 'Svc.WSearch.StartType'; Action = 'ApplyDesired'; DesiredValue = 'Automatic' }
    )
    $sorted = @(Sort-WouServicesPlanRows -PlanRows $planRows)
    $stIdx = [array]::IndexOf($sorted.Property, 'Svc.WSearch.StartType')
    $ssIdx = [array]::IndexOf($sorted.Property, 'Svc.WSearch.Status')
    Assert-True ($stIdx -lt $ssIdx) "StartType (indice $stIdx) deve precedere Status (indice $ssIdx) quando il target e' Running - riproduzione diretta del bug reale (Svc.WSearch, AGGRESSIVE->PERFORMANCE)"
}

Invoke-Test "T12 - Scenario B: Automatic+Running -> Disabled+Stopped: Status deve eseguire prima di StartType" {
    $planRows = @(
        [PSCustomObject]@{ Domain = $Script:WOU_SERVICES_DOMAIN_NAME; Property = 'Svc.WSearch.StartType'; Action = 'ApplyDesired'; DesiredValue = 'Disabled' }
        [PSCustomObject]@{ Domain = $Script:WOU_SERVICES_DOMAIN_NAME; Property = 'Svc.WSearch.Status'; Action = 'ApplyDesired'; DesiredValue = 'Stopped' }
    )
    $sorted = @(Sort-WouServicesPlanRows -PlanRows $planRows)
    $stIdx = [array]::IndexOf($sorted.Property, 'Svc.WSearch.StartType')
    $ssIdx = [array]::IndexOf($sorted.Property, 'Svc.WSearch.Status')
    Assert-True ($ssIdx -lt $stIdx) "Status (indice $ssIdx) deve precedere StartType (indice $stIdx) quando il target e' Disabled"
}

Invoke-Test "T13 - Scenario C (RestoreAdoption): il riordino si applica ANCHE al ripristino, non solo ad ApplyDesired - deve riuscire al primo tentativo" {
    # AGGRESSIVE: Disabled+Stopped -> AdoptionSnapshot: Automatic+Running ->
    # Managed->Unmanaged/restore: entrambe le righe sono RestoreAdoption.
    $planRows = @(
        [PSCustomObject]@{ Domain = $Script:WOU_SERVICES_DOMAIN_NAME; Property = 'Svc.TestSvc.Status'; Action = 'RestoreAdoption'; DesiredValue = 'Running' }
        [PSCustomObject]@{ Domain = $Script:WOU_SERVICES_DOMAIN_NAME; Property = 'Svc.TestSvc.StartType'; Action = 'RestoreAdoption'; DesiredValue = 'Automatic' }
    )
    $sorted = @(Sort-WouServicesPlanRows -PlanRows $planRows)
    $stIdx = [array]::IndexOf($sorted.Property, 'Svc.TestSvc.StartType')
    $ssIdx = [array]::IndexOf($sorted.Property, 'Svc.TestSvc.Status')
    Assert-True ($stIdx -lt $ssIdx) "il riordino deve applicarsi anche quando entrambe le righe sono RestoreAdoption (non solo ApplyDesired) - StartType prima di Status"
}

Set-Item -Path Function:Get-Service -Value {
    param($Name, [switch]$ErrorAction)
    return [PSCustomObject]@{ Name = $Name; Status = 'Stopped'; StartType = 'Disabled' }
}
Set-Item -Path Function:Set-Service -Value {
    param($Name, $StartupType, [switch]$ErrorAction)
    $Script:__T14_StartTypeWritten = $true
}
Set-Item -Path Function:Start-Service -Value {
    param($Name, [switch]$ErrorAction)
    if (-not $Script:__T14_StartTypeWritten) { throw "Impossibile avviare il servizio '$Name': lo StartType e' ancora Disabled (simulato, come il bug reale)" }
}
Invoke-Test "T14 - nessun secondo tentativo necessario: con l'ordine corretto, entrambe le righe sono eseguibili in una sola passata (via Invoke-WouPlanRow reale, Core invariato)" {
    $accessors = New-WouServiceDomainAccessors -ServiceNames @('TestSvcT14')
    $dir = New-TestDir
    try {
        $planRows = @(
            [PSCustomObject]@{ Domain = $Script:WOU_SERVICES_DOMAIN_NAME; Property = 'Svc.TestSvcT14.Status'; Action = 'ApplyDesired'; CurrentValue = 'Stopped'; DesiredValue = 'Running'; ComparisonType = 'Exact' }
            [PSCustomObject]@{ Domain = $Script:WOU_SERVICES_DOMAIN_NAME; Property = 'Svc.TestSvcT14.StartType'; Action = 'ApplyDesired'; CurrentValue = 'Disabled'; DesiredValue = 'Automatic'; ComparisonType = 'Exact' }
        )
        $sorted = @(Sort-WouServicesPlanRows -PlanRows $planRows)

        $anyFailed = $false
        foreach ($row in $sorted) {
            $result = Invoke-WouPlanRow -PlanRow $row -Writer $accessors.Writer -Reader $accessors.StructuredReader -AdoptionRoot $dir
            if ($result.ExecutionOutcome -eq 'WriteFailed') { $anyFailed = $true }
        }
        Assert-True (-not $anyFailed) "con l'ordine corretto (StartType prima di Status), l'avvio del servizio non deve mai fallire al primo tentativo - nessun secondo APPLY necessario"
    } finally {
        Remove-Item -LiteralPath $dir -Recurse -Force -ErrorAction SilentlyContinue
        Remove-Item Function:Get-Service, Function:Set-Service, Function:Start-Service -ErrorAction SilentlyContinue
        Remove-Item Variable:__T14_StartTypeWritten -ErrorAction SilentlyContinue
    }
}

Invoke-Test "T15 - servizi con Status Unmanaged non subiscono alcun riordino artificiale (nessuno start/stop indotto dal riordino stesso)" {
    $planRows = @(
        [PSCustomObject]@{ Domain = $Script:WOU_SERVICES_DOMAIN_NAME; Property = 'Svc.SysMain.StartType'; Action = 'ApplyDesired'; DesiredValue = 'Automatic' }
        [PSCustomObject]@{ Domain = $Script:WOU_SERVICES_DOMAIN_NAME; Property = 'Svc.SysMain.Status'; Action = 'NotApplicable'; DesiredValue = $null }
    )
    $sorted = @(Sort-WouServicesPlanRows -PlanRows $planRows)
    Assert-Equal 'Svc.SysMain.StartType' $sorted[0].Property "con Status Unmanaged/NotApplicable (nessuna scrittura reale su quella riga), l'ordine originale deve restare invariato - nessun riordino artificiale indotto"
    Assert-Equal 'NotApplicable' $sorted[1].Action "la riga Status deve restare esattamente com'era, mai trasformata in un'azione reale dal riordino"

    # Verifica anche generalita': un servizio NON hardcoded (nome
    # inventato) con lo stesso pattern deve comportarsi identicamente -
    # mai un "if ($service -eq 'WSearch'/'SysMain')" nel codice reale.
    $secDomainContent = Get-Content -LiteralPath (Join-Path $PSScriptRoot '..\Domains\ServicesDomain.ps1') -Raw
    if ($secDomainContent -match '(?s)function Sort-WouServicesPlanRows \{.*?\n\}') {
        $sortFuncText = $Matches[0]
        # Rimuove i blocchi di commento <# ... #> prima del controllo - il
        # commento della funzione stessa spiega DELIBERATAMENTE cosa NON
        # scrivere ("MAI un controllo if $service -eq 'WSearch'") a scopo
        # illustrativo: e' prosa, non codice reale, e non deve far
        # scattare un falso positivo (bug analogo gia' trovato e corretto
        # nel TASK 20H con lo stesso pattern di verifica).
        $sortFuncCodeOnly = $sortFuncText -replace '(?s)<#.*?#>', ''
        Assert-True ($sortFuncCodeOnly -notmatch "-eq\s+'WSearch'|-eq\s+`"WSearch`"") "Sort-WouServicesPlanRows non deve mai contenere, nel CODICE reale (commenti esclusi), un controllo hardcoded sul nome 'WSearch' - deve restare generico per qualunque servizio"
    }
}

# ═════════════════════════════════════════════════════════════════════════════
# T16-T26 (TASK 20J) - ultimo debito funzionale: HardwareDetect -> SysMain.
# "HardwareDetect osserva. Il profilo decide. Il modulo esegue. Verify
# controlla." - ServicesDomain.ps1 riceve un booleano gia' deciso
# (-SysMainCanDisableInAggressive), MAI una chiamata HardwareDetect al
# proprio interno. Core\ProfileDomainRegistry.ps1 e' l'UNICO punto che
# consulta HardwareDetect.ps1 (Get-WouSysMainCanDisableFlag), condiviso
# identico da CLI (WinOpt.ps1) e GUI (UI\WinOpt.Gui.ps1) tramite
# Get-WouProfileDomainSpecs - nessuna modifica necessaria a nessuno dei
# due file per questo fix.
# ═════════════════════════════════════════════════════════════════════════════

Invoke-Test "T16 - SSD-only certo: SysMain diventa Managed/Disabled+Stopped in AGGRESSIVE" {
    $schema = Get-WouServicesDesiredStateSchema -SysMainCanDisableInAggressive $true
    $st = $schema['Svc.SysMain.StartType']['AGGRESSIVE']
    $ss = $schema['Svc.SysMain.Status']['AGGRESSIVE']
    Assert-Equal 'Managed' $st.ManagementState "con SSD-only certo, StartType deve diventare Managed in AGGRESSIVE"
    Assert-Equal 'Disabled' $st.Value "il valore gestito deve essere Disabled"
    Assert-Equal 'Managed' $ss.ManagementState "con SSD-only certo, Status deve diventare Managed in AGGRESSIVE"
    Assert-Equal 'Stopped' $ss.Value "il valore gestito deve essere Stopped"
}

Invoke-Test "T17 - HDD presente (o comunque flag=false): SysMain resta Unmanaged in AGGRESSIVE" {
    $schema = Get-WouServicesDesiredStateSchema -SysMainCanDisableInAggressive $false
    $st = $schema['Svc.SysMain.StartType']['AGGRESSIVE']
    $ss = $schema['Svc.SysMain.Status']['AGGRESSIVE']
    Assert-Equal 'Unmanaged' $st.ManagementState "con HDD presente (flag=false), StartType deve restare Unmanaged"
    Assert-Equal 'Unmanaged' $ss.ManagementState "con HDD presente (flag=false), Status deve restare Unmanaged"
}

Invoke-Test "T18 - tipo storage incerto: stesso risultato di HDD presente (Unmanaged, mai una disabilitazione alla cieca)" {
    # Get-WouSysMainCanDisableFlag ritorna $false sia per HDD presente sia
    # per storage incerto (DiskTypeCertain=$false) - stesso booleano,
    # stesso risultato Unmanaged: verificato qui che il dominio non
    # distingua i due casi (non deve: entrambi sono "non possiamo
    # confermare SSD-only", la reazione corretta e' identica).
    $schema = Get-WouServicesDesiredStateSchema -SysMainCanDisableInAggressive $false
    Assert-Equal 'Unmanaged' $schema['Svc.SysMain.StartType']['AGGRESSIVE'].ManagementState "storage incerto deve produrre lo stesso Unmanaged di HDD presente"
}

Invoke-Test "T19 - PERFORMANCE invariato: SysMain resta Managed/Automatic indipendentemente dal flag" {
    foreach ($flag in @($true, $false)) {
        $schema = Get-WouServicesDesiredStateSchema -SysMainCanDisableInAggressive $flag
        $st = $schema['Svc.SysMain.StartType']['PERFORMANCE']
        $ss = $schema['Svc.SysMain.Status']['PERFORMANCE']
        Assert-Equal 'Managed' $st.ManagementState "PERFORMANCE StartType deve restare Managed (flag=$flag)"
        Assert-Equal 'Automatic' $st.Value "PERFORMANCE StartType deve restare Automatic (flag=$flag)"
        Assert-Equal 'Unmanaged' $ss.ManagementState "PERFORMANCE Status deve restare Unmanaged (flag=$flag)"
    }
}

Invoke-Test "T20 - BALANCED invariato: SysMain resta Managed/Automatic indipendentemente dal flag" {
    foreach ($flag in @($true, $false)) {
        $schema = Get-WouServicesDesiredStateSchema -SysMainCanDisableInAggressive $flag
        $st = $schema['Svc.SysMain.StartType']['BALANCED']
        $ss = $schema['Svc.SysMain.Status']['BALANCED']
        Assert-Equal 'Managed' $st.ManagementState "BALANCED StartType deve restare Managed (flag=$flag)"
        Assert-Equal 'Automatic' $st.Value "BALANCED StartType deve restare Automatic (flag=$flag)"
        Assert-Equal 'Unmanaged' $ss.ManagementState "BALANCED Status deve restare Unmanaged (flag=$flag)"
    }
}

Invoke-Test "T21 - AdoptionSnapshot include SysMain quando diventa gestibile (I22: cattura l'intera superficie, indipendente dal profilo attivo)" {
    $dir = New-TestDir
    $statePath = Join-Path $dir 'winopt.state.json'
    try {
        # Property names non cambiano MAI in base al flag (solo i VALORI
        # Agg cambiano) - I22 cattura sempre l'intera superficie
        # dichiarata, quindi SysMain e' gia' presente prima ancora che
        # AGGRESSIVE lo gestisca.
        $accessors = New-WouServiceDomainAccessors -ServiceNames (Get-WouServicesServiceNames)
        $domainDef = [PSCustomObject]@{
            Name = $Script:WOU_SERVICES_DOMAIN_NAME
            Properties = Get-WouServicesPropertyNames
            CaptureReader = $accessors.CaptureReader
        }
        $adoption = Invoke-WouDomainAdoption -StatePath $statePath -AdoptionRoot $dir -DomainDefinition $domainDef
        Assert-Equal 'Adopted' $adoption.Result "l'adozione deve riuscire"

        $snap = Test-DomainAdoptionSnapshot -Root $dir -Domain $Script:WOU_SERVICES_DOMAIN_NAME
        Assert-Equal 'Valid' $snap.Status "lo snapshot deve essere valido"
        $capturedNames = @($snap.BackupDocument.Properties.PSObject.Properties | ForEach-Object { $_.Name })
        Assert-True ($capturedNames -contains 'Svc.SysMain.StartType') "SysMain.StartType deve essere presente nello snapshot (I22, indipendente dal profilo attivo)"
        Assert-True ($capturedNames -contains 'Svc.SysMain.Status') "SysMain.Status deve essere presente nello snapshot (I22, indipendente dal profilo attivo)"
    } finally {
        Remove-Item -LiteralPath $dir -Recurse -Force -ErrorAction SilentlyContinue
    }
}

Set-Item -Path Function:Get-Service -Value {
    param($Name, [switch]$ErrorAction)
    $state = $Script:__T22_ServiceState
    if ($state.ContainsKey($Name)) { return [PSCustomObject]@{ Name = $Name; Status = $state[$Name].Status; StartType = $state[$Name].StartType } }
    throw "Cannot find any service with service name '$Name'."
}
Set-Item -Path Function:Set-Service -Value {
    param($Name, $StartupType, [switch]$ErrorAction)
    $Script:__T22_ServiceState[$Name].StartType = $StartupType
}
Set-Item -Path Function:Stop-Service -Value {
    param($Name, [switch]$Force, [switch]$ErrorAction)
    $Script:__T22_ServiceState[$Name].Status = 'Stopped'
}
Set-Item -Path Function:Start-Service -Value {
    param($Name, [switch]$ErrorAction)
    if ($Script:__T22_ServiceState[$Name].StartType -eq 'Disabled') { throw "Impossibile avviare il servizio '$Name': lo StartType e' ancora Disabled (simulato)" }
    $Script:__T22_ServiceState[$Name].Status = 'Running'
}
Invoke-Test "T22 - AGGRESSIVE disabilita SysMain al primo tentativo (Status prima di StartType, nessun secondo APPLY)" {
    $Script:__T22_ServiceState = @{ 'SysMain' = @{ Status = 'Running'; StartType = 'Automatic' } }
    $accessors = New-WouServiceDomainAccessors -ServiceNames @('SysMain')
    $dir = New-TestDir
    try {
        $planRows = @(
            [PSCustomObject]@{ Domain = $Script:WOU_SERVICES_DOMAIN_NAME; Property = 'Svc.SysMain.StartType'; Action = 'ApplyDesired'; CurrentValue = 'Automatic'; DesiredValue = 'Disabled'; ComparisonType = 'Exact' }
            [PSCustomObject]@{ Domain = $Script:WOU_SERVICES_DOMAIN_NAME; Property = 'Svc.SysMain.Status'; Action = 'ApplyDesired'; CurrentValue = 'Running'; DesiredValue = 'Stopped'; ComparisonType = 'Exact' }
        )
        $sorted = @(Sort-WouServicesPlanRows -PlanRows $planRows)
        Assert-Equal 'Svc.SysMain.Status' $sorted[0].Property "per disabilitare, Status deve eseguire per primo"

        $anyFailed = $false
        foreach ($row in $sorted) {
            $result = Invoke-WouPlanRow -PlanRow $row -Writer $accessors.Writer -Reader $accessors.StructuredReader -AdoptionRoot $dir
            if ($result.ExecutionOutcome -eq 'WriteFailed') { $anyFailed = $true }
        }
        Assert-True (-not $anyFailed) "la disabilitazione di SysMain deve riuscire al primo tentativo"
        Assert-Equal 'Disabled' $Script:__T22_ServiceState['SysMain'].StartType "lo stato finale simulato deve essere Disabled"
        Assert-Equal 'Stopped' $Script:__T22_ServiceState['SysMain'].Status "lo stato finale simulato deve essere Stopped"
    } finally {
        Remove-Item -LiteralPath $dir -Recurse -Force -ErrorAction SilentlyContinue
    }
}

Invoke-Test "T23 - ritorno a PERFORMANCE ripristina SysMain al primo tentativo (StartType prima di Status, nessun secondo APPLY - stesso bug-pattern del TASK 20I)" {
    # Stato REALE prima che AGGRESSIVE tocchi mai SysMain: Running/Automatic
    # - questo e' cio' che I22 deve catturare nell'AdoptionSnapshot.
    $Script:__T22_ServiceState = @{ 'SysMain' = @{ Status = 'Running'; StartType = 'Automatic' } }
    $accessors = New-WouServiceDomainAccessors -ServiceNames @('SysMain')
    $dir = New-TestDir
    try {
        $domainDef = [PSCustomObject]@{
            Name = $Script:WOU_SERVICES_DOMAIN_NAME
            Properties = @('Svc.SysMain.StartType', 'Svc.SysMain.Status')
            CaptureReader = $accessors.CaptureReader
        }
        $statePath = Join-Path $dir 'winopt.state.json'
        $adoption = Invoke-WouDomainAdoption -StatePath $statePath -AdoptionRoot $dir -DomainDefinition $domainDef
        Assert-Equal 'Adopted' $adoption.Result "l'adozione deve catturare correttamente lo stato Running/Automatic PRIMA che AGGRESSIVE lo modifichi"

        # Ora simula che AGGRESSIVE abbia gia' disabilitato il servizio -
        # il ritorno a PERFORMANCE deve ripristinare da QUESTO stato allo
        # snapshot originale appena catturato.
        $Script:__T22_ServiceState['SysMain'] = @{ Status = 'Stopped'; StartType = 'Disabled' }

        $planRows = @(
            [PSCustomObject]@{ Domain = $Script:WOU_SERVICES_DOMAIN_NAME; Property = 'Svc.SysMain.Status'; Action = 'RestoreAdoption'; CurrentValue = 'Stopped'; DesiredValue = 'Running'; ComparisonType = 'Exact' }
            [PSCustomObject]@{ Domain = $Script:WOU_SERVICES_DOMAIN_NAME; Property = 'Svc.SysMain.StartType'; Action = 'ApplyDesired'; CurrentValue = 'Disabled'; DesiredValue = 'Automatic'; ComparisonType = 'Exact' }
        )
        $sorted = @(Sort-WouServicesPlanRows -PlanRows $planRows)
        Assert-Equal 'Svc.SysMain.StartType' $sorted[0].Property "per ripristinare verso Running, StartType deve eseguire per primo"

        $anyFailed = $false
        foreach ($row in $sorted) {
            $result = Invoke-WouPlanRow -PlanRow $row -Writer $accessors.Writer -Reader $accessors.StructuredReader -AdoptionRoot $dir
            if ($result.ExecutionOutcome -eq 'WriteFailed') { $anyFailed = $true }
        }
        Assert-True (-not $anyFailed) "il ripristino di SysMain verso PERFORMANCE deve riuscire al primo tentativo - stesso bug-pattern gia' risolto per WSearch nel TASK 20I"
        Assert-Equal 'Automatic' $Script:__T22_ServiceState['SysMain'].StartType "lo stato finale simulato deve essere Automatic"
        Assert-Equal 'Running' $Script:__T22_ServiceState['SysMain'].Status "lo stato finale simulato deve essere Running (ripristinato dall'AdoptionSnapshot reale, non da un valore inventato)"
    } finally {
        Remove-Item -LiteralPath $dir -Recurse -Force -ErrorAction SilentlyContinue
    }
}
Remove-Item Function:Get-Service, Function:Set-Service, Function:Stop-Service, Function:Start-Service -ErrorAction SilentlyContinue
Remove-Item Variable:__T22_ServiceState -ErrorAction SilentlyContinue

Invoke-Test "T24 - ordering corretto: Sort-WouServicesPlanRows copre SysMain SENZA alcuna modifica (stessa funzione generica del TASK 20I, mai un caso speciale)" {
    $rowsDisable = @(
        [PSCustomObject]@{ Property = 'Svc.SysMain.StartType'; Action = 'ApplyDesired'; DesiredValue = 'Disabled' }
        [PSCustomObject]@{ Property = 'Svc.SysMain.Status'; Action = 'ApplyDesired'; DesiredValue = 'Stopped' }
    )
    $sortedDisable = @(Sort-WouServicesPlanRows -PlanRows $rowsDisable)
    Assert-Equal 'Svc.SysMain.Status' $sortedDisable[0].Property "disabilitazione: Status prima di StartType"

    $rowsRestore = @(
        [PSCustomObject]@{ Property = 'Svc.SysMain.Status'; Action = 'RestoreAdoption'; DesiredValue = 'Running' }
        [PSCustomObject]@{ Property = 'Svc.SysMain.StartType'; Action = 'ApplyDesired'; DesiredValue = 'Automatic' }
    )
    $sortedRestore = @(Sort-WouServicesPlanRows -PlanRows $rowsRestore)
    Assert-Equal 'Svc.SysMain.StartType' $sortedRestore[0].Property "ripristino: StartType prima di Status"

    $svcDomainContent = Get-Content -LiteralPath (Join-Path $PSScriptRoot '..\Domains\ServicesDomain.ps1') -Raw
    if ($svcDomainContent -match '(?s)function Sort-WouServicesPlanRows \{.*?\n\}') {
        $sortFuncCodeOnly = $Matches[0] -replace '(?s)<#.*?#>', ''
        Assert-True ($sortFuncCodeOnly -notmatch "-eq\s+'SysMain'|-eq\s+`"SysMain`"") "Sort-WouServicesPlanRows non deve mai contenere un controllo hardcoded su 'SysMain' - la copertura e' automatica, generica"
    }
}

Invoke-Test "T25 - nessuna dipendenza dalla GUI: il fatto hardware e' letto da Core\ProfileDomainRegistry.ps1, mai da UI\WinOpt.Gui.ps1" {
    $registryContent = Get-Content -LiteralPath (Join-Path $PSScriptRoot '..\Core\ProfileDomainRegistry.ps1') -Raw
    Assert-True ($registryContent -match 'function Get-WouSysMainCanDisableFlag') "Get-WouSysMainCanDisableFlag deve esistere in Core\ProfileDomainRegistry.ps1 (l'adapter), non nella GUI"
    Assert-True ($registryContent -match [regex]::Escape('GetSchema = { Get-WouServicesDesiredStateSchema -SysMainCanDisableInAggressive (Get-WouSysMainCanDisableFlag) }')) "il registro dei domini deve collegare il flag hardware allo schema Services in un unico punto"

    $guiPath = Join-Path $PSScriptRoot '..\UI\WinOpt.Gui.ps1'
    if (Test-Path -LiteralPath $guiPath) {
        $guiContent = Get-Content -LiteralPath $guiPath -Raw
        Assert-True ($guiContent -notmatch 'SysMainCanDisableInAggressive|Get-WouSysMainCanDisableFlag') "la GUI non deve mai referenziare direttamente il flag SysMain - deve ottenerlo automaticamente tramite Get-WouProfileDomainSpecs, senza saperlo"
    }
}

Invoke-Test "T26 - CLI e GUI usano lo stesso backend/facts path: entrambi passano per Get-WouProfileDomainSpecs, che a sua volta usa Get-WouSysMainCanDisableFlag" {
    $cliPath = Join-Path $PSScriptRoot '..\WinOpt.ps1'
    $guiPath = Join-Path $PSScriptRoot '..\UI\WinOpt.Gui.ps1'
    foreach ($p in @($cliPath, $guiPath)) {
        if (-not (Test-Path -LiteralPath $p)) { continue }
        $content = Get-Content -LiteralPath $p -Raw
        Assert-True ($content -match 'Get-WouProfileDomainSpecs') "'$p' deve costruire i DomainSpecs tramite Get-WouProfileDomainSpecs (Core\ProfileDomainRegistry.ps1) - lo stesso percorso per CLI e GUI, mai una duplicazione della logica SysMain"
    }

    # Verifica diretta: Get-WouProfileDomainSpecs (chiamata da entrambi)
    # produce davvero uno schema Services che incorpora il flag hardware
    # reale di QUESTA macchina - stesso risultato indipendentemente da chi
    # chiama.
    $specs = Get-WouProfileDomainSpecs
    $svcSpec = $specs | Where-Object { $_.Domain -eq $Script:WOU_SERVICES_DOMAIN_NAME }
    Assert-True ($null -ne $svcSpec) "il DomainSpec di Services deve essere presente"
    Assert-True ($svcSpec.Schema.ContainsKey('Svc.SysMain.StartType')) "lo schema costruito da Get-WouProfileDomainSpecs deve includere SysMain, con il flag hardware reale gia' applicato"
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
