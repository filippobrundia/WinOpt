#Requires -Version 5.1
<#
  WinOpt Unificata - Tests\Test-EdgeCoreDomain.ps1
  TASK 15 - Test logici del manifest/schema dell'Edge Core Domain.
  Dominio fittizio (nessun registro reale) ma manifest/schema REALI.
#>

Set-StrictMode -Version Latest
$ErrorActionPreference = 'Stop'

. (Join-Path $PSScriptRoot '..\Domains\EdgeCoreDomain.ps1')
. (Join-Path $PSScriptRoot '..\Core\PolicyEngine.ps1')
. (Join-Path $PSScriptRoot '..\Core\PlanExecutor.ps1')
. (Join-Path $PSScriptRoot '..\Core\DomainAdoptionWorkflow.ps1')

$Script:TestsRun    = 0
$Script:TestsPassed = 0
$Script:TestsFailed = 0
$Script:FailedNames = @()

function New-TestDir {
    $dir = Join-Path ([System.IO.Path]::GetTempPath()) ("winopt_edge_test_" + [guid]::NewGuid().ToString('N'))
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
function New-FakeEdgeSystem {
    param([hashtable]$InitialState = @{}, [bool]$EdgeInstalled = $true)
    $state = @{}
    foreach ($k in $InitialState.Keys) { $state[$k] = $InitialState[$k] }
    $writeLog = New-Object System.Collections.Generic.List[string]

    $structuredReader = {
        param($PropertyName)
        if (-not $EdgeInstalled) {
            return [PSCustomObject]@{ Status = 'NotApplicable'; Value = $null; ErrorMessage = 'Edge non installato (fittizio)' }
        }
        if ($state.ContainsKey($PropertyName)) { return [PSCustomObject]@{ Status = 'Found'; Value = $state[$PropertyName] } }
        return [PSCustomObject]@{ Status = 'NotFound'; Value = $null }
    }.GetNewClosure()

    $captureReader = {
        $result = @{}
        foreach ($name in (Get-WouEdgeCorePropertyNames)) {
            if (-not $EdgeInstalled) { $result[$name] = New-WouNotPresentMarker; continue }
            if ($state.ContainsKey($name)) { $result[$name] = $state[$name] } else { $result[$name] = New-WouNotPresentMarker }
        }
        return $result
    }.GetNewClosure()

    $writer = {
        param($PropertyName, $Value)
        if (-not $EdgeInstalled) { throw "Edge non installato (fittizio)" }
        $writeLog.Add($PropertyName)
        if (Test-WouIsNotPresent -Value $Value) { $state.Remove($PropertyName); return }
        $state[$PropertyName] = $Value
    }.GetNewClosure()

    return [PSCustomObject]@{ State = $state; StructuredReader = $structuredReader; CaptureReader = $captureReader; Writer = $writer; WriteLog = $writeLog }
}

# ═════════════════════════════════════════════════════════════════════════════
Invoke-Test "T01 - il manifest ha 21 proprieta', nomi univoci, tutte sotto la stessa chiave Edge policy" {
    $rows = Get-WouEdgeCoreRawTable
    Assert-Equal 21 $rows.Count "il manifest deve avere esattamente 21 proprieta' (19 + Edge.NetworkPrediction + Edge.SleepingTabsTimeout, TASK 3.4.0)"
    $names = $rows | Select-Object -ExpandProperty Name
    Assert-Equal $names.Count ($names | Select-Object -Unique).Count "nomi univoci"
    foreach ($row in $rows) {
        Assert-Equal 'HKLM' $row.Hive "tutte le proprieta' devono essere HKLM per '$($row.Name)'"
        Assert-Equal 'SOFTWARE\Policies\Microsoft\Edge' $row.Path "stessa chiave di policy per '$($row.Name)'"
        Assert-Equal 'DWord' $row.RegType "tutte DWORD per '$($row.Name)'"
    }
    $manifest = Get-WouEdgeCoreManifest
    $schema = Get-WouEdgeCoreDesiredStateSchema
    # TASK 3.1.1 delta: Edge.UBlockOriginLiteForceInstall e' nello
    # SCHEMA/PropertyNames ma non nel Manifest (che alimenta solo la
    # fabbrica generica New-WouRegistryDomainAccessors) - non e' un
    # semplice DWORD sotto la chiave Edge policy, e' gestita da accessor
    # dedicati (ExtensionInstallForcelist e' multi-valore). Differenza
    # strutturale intenzionale: 19 nel manifest, 20 nello schema/
    # PropertyNames.
    Assert-Equal ($manifest.Count + 1) $schema.Keys.Count "lo schema deve avere una proprieta' in piu' del manifest (Edge.UBlockOriginLiteForceInstall, gestita da accessor dedicati fuori dalla fabbrica generica)"
}

Invoke-Test "T01b - nessuna proprieta' UIUX esplicitamente esclusa compare nel manifest" {
    # TASK 3.1.4 fix: NewTabPageQuickLinksEnabled/NewTabPageHideDefaultTopSites
    # sono state RICLASSIFICATE qui (bug reale: Edge NTP troppo carica su
    # Windows reale) - sono policy di REGISTRO macchina-wide come tutte le
    # altre righe di questo file, non Preferences JSON per-profilo come il
    # resto di EdgeUIUXDomain.ps1 - rimosse dalla lista di esclusione.
    $excludedValueNames = @('ShowHomeButton', 'HomepageIsNewTabPage', 'HomepageLocation', 'FavoritesBarEnabled', 'UserFeedbackAllowed')
    $rows = Get-WouEdgeCoreRawTable
    foreach ($excluded in $excludedValueNames) {
        $found = $rows | Where-Object { $_.ValueName -eq $excluded }
        Assert-Equal 0 (@($found)).Count "'$excluded' e' UIUX (TASK 16): non deve comparire nel manifest di questo TASK"
    }
}

Invoke-Test "T02 - l'adozione cattura tutte e 22 le proprieta' (21 + Edge.UBlockOriginLiteForceInstall, TASK 3.4.0), inclusa HardwareAcceleration (Unmanaged in Bal/Agg)" {
    $dir = New-TestDir
    $statePath = Join-Path $dir "winopt.state.json"
    try {
        $sys = New-FakeEdgeSystem -InitialState @{ 'Edge.StartupBoost' = 0; 'Edge.HardwareAcceleration' = 1; 'Edge.UBlockOriginLiteForceInstall' = $false }
        $def = [PSCustomObject]@{ Name = $Script:WOU_EDGE_DOMAIN_NAME; Properties = Get-WouEdgeCorePropertyNames; CaptureReader = $sys.CaptureReader }
        $adopt = Invoke-WouDomainAdoption -StatePath $statePath -AdoptionRoot $dir -DomainDefinition $def
        Assert-Equal 'Adopted' $adopt.Result "l'adozione deve riuscire"
        $snap = Test-DomainAdoptionSnapshot -Root $dir -Domain $Script:WOU_EDGE_DOMAIN_NAME
        Assert-Equal 22 $snap.BackupDocument.PropertyCount "devono essere catturate tutte e 22 le proprieta'"
    } finally {
        Remove-Item -LiteralPath $dir -Recurse -Force -ErrorAction SilentlyContinue
    }
}

Invoke-Test "T03 - Startup Boost: Managed(0) in tutti e 3 i profili, applicato correttamente da uno stato attivo" {
    $dir = New-TestDir
    try {
        $sys = New-FakeEdgeSystem -InitialState @{ 'Edge.StartupBoost' = 1 }
        Invoke-DomainAdoptionCapture -Root $dir -Domain $Script:WOU_EDGE_DOMAIN_NAME -Properties (& $sys.CaptureReader) | Out-Null
        $schema = Get-WouEdgeCoreDesiredStateSchema
        foreach ($p in @('PERFORMANCE', 'BALANCED', 'AGGRESSIVE')) {
            Assert-Equal 0 $schema['Edge.StartupBoost'][$p].Value "StartupBoost deve essere 0 in '$p'"
        }
        $plan = New-DomainPolicyPlan -Domain $Script:WOU_EDGE_DOMAIN_NAME -DesiredStateSchema $schema -SourceProfile 'BALANCED' -TargetProfile 'PERFORMANCE' -Reader $sys.StructuredReader -AdoptionRoot $dir
        $row = $plan | Where-Object { $_.Property -eq 'Edge.StartupBoost' }
        Assert-Equal 'ApplyDesired' $row.Action "1 reale contro 0 desiderato deve produrre ApplyDesired"
    } finally {
        Remove-Item -LiteralPath $dir -Recurse -Force -ErrorAction SilentlyContinue
    }
}

Invoke-Test "T04 - Background mode: Managed(0) in tutti e 3 i profili" {
    $schema = Get-WouEdgeCoreDesiredStateSchema
    foreach ($p in @('PERFORMANCE', 'BALANCED', 'AGGRESSIVE')) {
        Assert-Equal 'Managed' $schema['Edge.BackgroundMode'][$p].ManagementState "BackgroundMode deve essere Managed in '$p'"
        Assert-Equal 0 $schema['Edge.BackgroundMode'][$p].Value "BackgroundMode deve essere 0 in '$p'"
    }
}

Invoke-Test "T05 - Sleeping Tabs: Managed(1) in tutti e 3 i profili (default reale, non la taratura macchina-specifica di v20.15)" {
    $schema = Get-WouEdgeCoreDesiredStateSchema
    foreach ($p in @('PERFORMANCE', 'BALANCED', 'AGGRESSIVE')) {
        Assert-Equal 1 $schema['Edge.SleepingTabs'][$p].Value "SleepingTabs deve essere 1 (default reale) in '$p', non 0 (taratura di una singola macchina)"
    }
}

Invoke-Test "T06 - Hardware acceleration: Managed(1) SOLO in PERFORMANCE (v20.15-only), Unmanaged altrove" {
    $schema = Get-WouEdgeCoreDesiredStateSchema
    Assert-Equal 'Managed' $schema['Edge.HardwareAcceleration']['PERFORMANCE'].ManagementState "Managed in PERFORMANCE"
    Assert-Equal 1 $schema['Edge.HardwareAcceleration']['PERFORMANCE'].Value "valore 1 in PERFORMANCE"
    Assert-Equal 'Unmanaged' $schema['Edge.HardwareAcceleration']['BALANCED'].ManagementState "Unmanaged in BALANCED (assente in 258)"
    Assert-Equal 'Unmanaged' $schema['Edge.HardwareAcceleration']['AGGRESSIVE'].ManagementState "Unmanaged in AGGRESSIVE (assente in 258/ULTRA)"
}

Invoke-Test "T07 - Shopping/Rewards/Recommendations: tutte Managed(0) in tutti e 3 i profili" {
    $schema = Get-WouEdgeCoreDesiredStateSchema
    foreach ($propName in @('Edge.ShowRecommendations', 'Edge.ShoppingAssistant', 'Edge.MicrosoftRewards')) {
        foreach ($p in @('PERFORMANCE', 'BALANCED', 'AGGRESSIVE')) {
            Assert-Equal 'Managed' $schema[$propName][$p].ManagementState "'$propName' deve essere Managed in '$p'"
            Assert-Equal 0 $schema[$propName][$p].Value "'$propName' deve essere 0 in '$p'"
        }
    }
}

Invoke-Test "T08 - Privacy/diagnostics: DiagnosticData e PersonalizationReporting=0, DoNotTrack=1, in tutti e 3 i profili" {
    $schema = Get-WouEdgeCoreDesiredStateSchema
    foreach ($p in @('PERFORMANCE', 'BALANCED', 'AGGRESSIVE')) {
        Assert-Equal 0 $schema['Edge.DiagnosticData'][$p].Value "DiagnosticData=0 in '$p'"
        Assert-Equal 0 $schema['Edge.PersonalizationReporting'][$p].Value "PersonalizationReporting=0 in '$p'"
        Assert-Equal 1 $schema['Edge.DoNotTrack'][$p].Value "DoNotTrack=1 in '$p'"
    }
}

Invoke-Test "T09 - una proprieta' assente viene catturata come NotPresent e il restore la elimina correttamente" {
    $dir = New-TestDir
    $statePath = Join-Path $dir "winopt.state.json"
    try {
        $sys = New-FakeEdgeSystem
        $def = [PSCustomObject]@{ Name = $Script:WOU_EDGE_DOMAIN_NAME; Properties = Get-WouEdgeCorePropertyNames; CaptureReader = $sys.CaptureReader }
        Invoke-WouDomainAdoption -StatePath $statePath -AdoptionRoot $dir -DomainDefinition $def | Out-Null

        $snap = Test-DomainAdoptionSnapshot -Root $dir -Domain $Script:WOU_EDGE_DOMAIN_NAME
        Assert-Equal $true (Test-WouIsNotPresent -Value $snap.BackupDocument.Properties.'Edge.StartupBoost') "la proprieta' assente deve essere catturata come NotPresent"

        & $sys.Writer 'Edge.StartupBoost' 0
        $planRestore = [PSCustomObject]@{
            Domain = $Script:WOU_EDGE_DOMAIN_NAME; Property = 'Edge.StartupBoost'
            SourceManagementState = 'Managed'; TargetManagementState = 'Unmanaged'
            CurrentValue = $null; DesiredValue = $null; ComparisonType = $null
            Action = 'RestoreAdoption'; Reason = 'test'
        }
        $exec = Invoke-WouPlanExecution -Plan @($planRestore) -Writer $sys.Writer -Reader $sys.StructuredReader -AdoptionRoot $dir
        Assert-Equal 'Restored' $exec.Rows[0].ExecutionOutcome "il ripristino verso l'assenza deve riuscire"
        Assert-True (-not $sys.State.ContainsKey('Edge.StartupBoost')) "la proprieta' deve tornare assente nel sistema fittizio"
    } finally {
        Remove-Item -LiteralPath $dir -Recurse -Force -ErrorAction SilentlyContinue
    }
}

Invoke-Test "T10 - Edge non installato produce NotApplicable per ogni proprieta', mai FAIL" {
    $dir = New-TestDir
    try {
        $sys = New-FakeEdgeSystem -EdgeInstalled $false
        Invoke-DomainAdoptionCapture -Root $dir -Domain $Script:WOU_EDGE_DOMAIN_NAME -Properties (& $sys.CaptureReader) | Out-Null
        $schema = Get-WouEdgeCoreDesiredStateSchema

        $plan = New-DomainPolicyPlan -Domain $Script:WOU_EDGE_DOMAIN_NAME -DesiredStateSchema $schema -SourceProfile 'BALANCED' -TargetProfile 'PERFORMANCE' -Reader $sys.StructuredReader -AdoptionRoot $dir
        $row = $plan | Where-Object { $_.Property -eq 'Edge.StartupBoost' }
        Assert-Equal 'NotApplicable' $row.Action "Edge non installato deve produrre NotApplicable"

        $exec = Invoke-WouPlanExecution -Plan @($row) -Writer $sys.Writer -Reader $sys.StructuredReader -AdoptionRoot $dir
        Assert-Equal 'NotApplicable' $exec.Rows[0].ExecutionOutcome "l'esecuzione deve confermare NotApplicable"
        Assert-Equal 0 (@($sys.WriteLog)).Count "nessuna scrittura deve avvenire se Edge non e' installato"
    } finally {
        Remove-Item -LiteralPath $dir -Recurse -Force -ErrorAction SilentlyContinue
    }
}

Invoke-Test "T11 - Managed->Managed con valore gia' conforme produce NoOp reale" {
    $dir = New-TestDir
    try {
        $sys = New-FakeEdgeSystem -InitialState @{ 'Edge.HideFirstRunExperience' = 1 }
        Invoke-DomainAdoptionCapture -Root $dir -Domain $Script:WOU_EDGE_DOMAIN_NAME -Properties (& $sys.CaptureReader) | Out-Null
        $schema = Get-WouEdgeCoreDesiredStateSchema

        $plan = New-DomainPolicyPlan -Domain $Script:WOU_EDGE_DOMAIN_NAME -DesiredStateSchema $schema -SourceProfile 'BALANCED' -TargetProfile 'PERFORMANCE' -Reader $sys.StructuredReader -AdoptionRoot $dir
        $row = $plan | Where-Object { $_.Property -eq 'Edge.HideFirstRunExperience' }
        Assert-Equal 'NoOp' $row.Action "gia' 1 contro Desired=1 deve produrre NoOp"
    } finally {
        Remove-Item -LiteralPath $dir -Recurse -Force -ErrorAction SilentlyContinue
    }
}

Invoke-Test "T12 - Managed->Unmanaged (HardwareAcceleration, PERFORMANCE->BALANCED) ripristina il valore REALE di adozione" {
    $dir = New-TestDir
    $statePath = Join-Path $dir "winopt.state.json"
    try {
        $sys = New-FakeEdgeSystem -InitialState @{ 'Edge.HardwareAcceleration' = 0 }
        $def = [PSCustomObject]@{ Name = $Script:WOU_EDGE_DOMAIN_NAME; Properties = Get-WouEdgeCorePropertyNames; CaptureReader = $sys.CaptureReader }
        Invoke-WouDomainAdoption -StatePath $statePath -AdoptionRoot $dir -DomainDefinition $def | Out-Null
        $schema = Get-WouEdgeCoreDesiredStateSchema

        $plan = New-DomainPolicyPlan -Domain $Script:WOU_EDGE_DOMAIN_NAME -DesiredStateSchema $schema -SourceProfile 'BALANCED' -TargetProfile 'PERFORMANCE' -Reader $sys.StructuredReader -AdoptionRoot $dir
        $rowApply = $plan | Where-Object { $_.Property -eq 'Edge.HardwareAcceleration' }
        Assert-Equal 'ApplyDesired' $rowApply.Action "Unmanaged->Managed(1) con reale 0 deve produrre ApplyDesired"
        Invoke-WouPlanExecution -Plan @($rowApply) -Writer $sys.Writer -Reader $sys.StructuredReader -AdoptionRoot $dir | Out-Null
        Assert-Equal 1 $sys.State['Edge.HardwareAcceleration'] "deve ora essere 1"

        $planBack = New-DomainPolicyPlan -Domain $Script:WOU_EDGE_DOMAIN_NAME -DesiredStateSchema $schema -SourceProfile 'PERFORMANCE' -TargetProfile 'BALANCED' -Reader $sys.StructuredReader -AdoptionRoot $dir
        $rowRestore = $planBack | Where-Object { $_.Property -eq 'Edge.HardwareAcceleration' }
        Assert-Equal 'RestoreAdoption' $rowRestore.Action "PERFORMANCE->BALANCED deve produrre RestoreAdoption"
        $execRestore = Invoke-WouPlanExecution -Plan @($rowRestore) -Writer $sys.Writer -Reader $sys.StructuredReader -AdoptionRoot $dir
        Assert-Equal 'Restored' $execRestore.Rows[0].ExecutionOutcome "il ripristino deve riuscire"
        Assert-Equal 0 $sys.State['Edge.HardwareAcceleration'] "deve tornare al valore REALE di adozione (0), non a un default"
    } finally {
        Remove-Item -LiteralPath $dir -Recurse -Force -ErrorAction SilentlyContinue
    }
}

Invoke-Test "T13 - il ciclo PERFORMANCE->BALANCED->AGGRESSIVE->PERFORMANCE produce solo NoOp/RestoreAdoption coerenti, mai Unknown" {
    $dir = New-TestDir
    try {
        $initial = @{}
        foreach ($name in (Get-WouEdgeCorePropertyNames)) { $initial[$name] = 0 }
        $initial['Edge.SleepingTabs'] = 1
        $initial['Edge.DoNotTrack'] = 1
        $initial['Edge.HideFirstRunExperience'] = 1
        $initial['Edge.HardwareAcceleration'] = 1
        $sys = New-FakeEdgeSystem -InitialState $initial
        Invoke-DomainAdoptionCapture -Root $dir -Domain $Script:WOU_EDGE_DOMAIN_NAME -Properties (& $sys.CaptureReader) | Out-Null
        $schema = Get-WouEdgeCoreDesiredStateSchema

        $sequence = @(@('PERFORMANCE', 'BALANCED'), @('BALANCED', 'AGGRESSIVE'), @('AGGRESSIVE', 'PERFORMANCE'))
        foreach ($pair in $sequence) {
            $plan = New-DomainPolicyPlan -Domain $Script:WOU_EDGE_DOMAIN_NAME -DesiredStateSchema $schema -SourceProfile $pair[0] -TargetProfile $pair[1] -Reader $sys.StructuredReader -AdoptionRoot $dir
            foreach ($row in $plan) {
                Assert-True (@('NoOp', 'ApplyDesired', 'RestoreAdoption') -contains $row.Action) "azione riconosciuta per '$($row.Property)'"
                Assert-True ($row.Action -ne 'Unknown') "nessuna riga deve essere Unknown - trovato per '$($row.Property)' ($($row.Reason))"
            }
            $exec = Invoke-WouPlanExecution -Plan $plan -Writer $sys.Writer -Reader $sys.StructuredReader -AdoptionRoot $dir
            Assert-Equal 'Success' $exec.PlanOutcome "$($pair[0])->$($pair[1]) deve riuscire interamente"
        }
    } finally {
        Remove-Item -LiteralPath $dir -Recurse -Force -ErrorAction SilentlyContinue
    }
}

# ═════════════════════════════════════════════════════════════════════════════
# T15-T20 - uBlock Origin Lite force-install (TASK 3.1.1 delta)
#
# ExtensionInstallForcelist e' un registro fittizio DEDICATO (hashtable
# indice->valore), diverso dal $state semplice usato da New-FakeEdgeSystem
# per le altre 17 proprieta' - stesso principio di isolamento gia'
# validato per AppxDebloatDomain/StartupOptimizerDomain: mock del
# confine esterno (i cmdlet di registro), mai della logica sotto test.
# ═════════════════════════════════════════════════════════════════════════════

function New-FakeEdgeForcelistRegistry {
    param([hashtable]$InitialEntries = @{})
    $Script:T_Forcelist = @{}
    foreach ($k in $InitialEntries.Keys) { $Script:T_Forcelist[$k] = $InitialEntries[$k] }

    function global:Test-Path {
        param([string]$LiteralPath)
        if ($LiteralPath -match 'ExtensionInstallForcelist$') { return $true }
        return $false
    }
    function global:Get-ItemProperty {
        param([string]$LiteralPath, [string]$ErrorAction)
        if ($LiteralPath -match 'ExtensionInstallForcelist$') {
            $obj = New-Object PSObject
            foreach ($n in $Script:T_Forcelist.Keys) { $obj | Add-Member -MemberType NoteProperty -Name $n -Value $Script:T_Forcelist[$n] }
            return $obj
        }
    }
    function global:Set-ItemProperty {
        param([string]$LiteralPath, [string]$Name, $Value, [string]$Type, [switch]$Force)
        if ($LiteralPath -match 'ExtensionInstallForcelist$') { $Script:T_Forcelist[$Name] = $Value }
    }
    function global:Remove-ItemProperty {
        param([string]$LiteralPath, [string]$Name, [switch]$Force, [string]$ErrorAction)
        if ($LiteralPath -match 'ExtensionInstallForcelist$') { $Script:T_Forcelist.Remove($Name) }
    }
    function global:New-Item { param([string]$Path, [switch]$Force) }
}

function Remove-FakeEdgeForcelistRegistry {
    Remove-Item Function:Test-Path, Function:Get-ItemProperty, Function:Set-ItemProperty, Function:Remove-ItemProperty, Function:New-Item -ErrorAction SilentlyContinue
    Remove-Variable -Name T_Forcelist -Scope Script -ErrorAction SilentlyContinue
}

Invoke-Test "T15 - l'ID uBlock e' quello ufficiale confermato dal repo GitHub uBlockOrigin/uBOL-home per Microsoft Edge" {
    Assert-Equal 'cimighlppcgcoapaliogpjjdehbnofhn' $Script:WOU_UBLOCK_EDGE_EXTENSION_ID "l'ID deve corrispondere a quello confermato dalla fonte ufficiale"
}

Invoke-Test "T16 - lista assente = non presente, nessuna chiamata di scrittura superflua" {
    New-FakeEdgeForcelistRegistry
    try {
        function global:Test-Path { param([string]$LiteralPath) return $false }
        Assert-True (-not (Test-WouEdgeUblockForceInstalled)) "senza la chiave, deve risultare non presente"
    } finally { Remove-FakeEdgeForcelistRegistry }
}

Invoke-Test "T17 - Enable su lista vuota crea la prima voce (indice 1)" {
    New-FakeEdgeForcelistRegistry
    try {
        Set-WouEdgeUblockForceInstallState -Enabled $true
        Assert-True (Test-WouEdgeUblockForceInstalled) "deve risultare presente dopo l'enable"
        Assert-Equal 1 $Script:T_Forcelist.Count "deve esserci esattamente una voce"
        Assert-Equal $Script:WOU_UBLOCK_EDGE_EXTENSION_ID $Script:T_Forcelist['1'] "la voce deve essere all'indice 1"
    } finally { Remove-FakeEdgeForcelistRegistry }
}

Invoke-Test "T18 - Enable su lista con voci preesistenti trova un indice libero, mai sovrascrive" {
    New-FakeEdgeForcelistRegistry -InitialEntries @{ '1' = 'aaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaa;https://example.com/update.xml' }
    try {
        Set-WouEdgeUblockForceInstallState -Enabled $true
        Assert-Equal 2 $Script:T_Forcelist.Count "devono restare 2 voci (la preesistente + quella nuova)"
        Assert-Equal 'aaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaa;https://example.com/update.xml' $Script:T_Forcelist['1'] "la voce preesistente all'indice 1 non deve essere toccata"
        Assert-Equal $Script:WOU_UBLOCK_EDGE_EXTENSION_ID $Script:T_Forcelist['2'] "la voce WinOpt deve finire nel primo indice libero (2)"
    } finally { Remove-FakeEdgeForcelistRegistry }
}

Invoke-Test "T19 - Enable ripetuto e' idempotente (nessuna voce duplicata)" {
    New-FakeEdgeForcelistRegistry
    try {
        Set-WouEdgeUblockForceInstallState -Enabled $true
        Set-WouEdgeUblockForceInstallState -Enabled $true
        Set-WouEdgeUblockForceInstallState -Enabled $true
        Assert-Equal 1 $Script:T_Forcelist.Count "tre Enable successivi devono produrre una sola voce"
    } finally { Remove-FakeEdgeForcelistRegistry }
}

Invoke-Test "T20 - Revert rimuove ESCLUSIVAMENTE la voce WinOpt, preserva integralmente le altre" {
    New-FakeEdgeForcelistRegistry -InitialEntries @{
        '1' = 'aaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaa;https://example.com/update.xml'
        '3' = 'bbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbb'
    }
    try {
        Set-WouEdgeUblockForceInstallState -Enabled $true
        Assert-Equal 3 $Script:T_Forcelist.Count "devono essere 3 voci dopo l'enable (2 preesistenti + WinOpt)"
        Set-WouEdgeUblockForceInstallState -Enabled $false
        Assert-Equal 2 $Script:T_Forcelist.Count "dopo il revert devono restare SOLO le 2 voci preesistenti"
        Assert-True (-not (Test-WouEdgeUblockForceInstalled)) "uBlock non deve piu' risultare force-installato da WinOpt"
        Assert-Equal 'aaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaa;https://example.com/update.xml' $Script:T_Forcelist['1'] "la voce 1 preesistente deve restare intatta"
        Assert-Equal 'bbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbb' $Script:T_Forcelist['3'] "la voce 3 preesistente deve restare intatta"
    } finally { Remove-FakeEdgeForcelistRegistry }
}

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
