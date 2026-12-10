#Requires -Version 5.1
<#
  WinOpt Unificata - Tests\Test-ScheduledTasksDomain.ps1
  TASK 3.4.0 - Test logici del dominio ScheduledTasksDomain.ps1 (mockati,
  non toccano mai i task pianificati reali di Windows).
#>

Set-StrictMode -Version Latest
$ErrorActionPreference = 'Stop'

. (Join-Path $PSScriptRoot '..\Domains\ScheduledTasksDomain.ps1')
. (Join-Path $PSScriptRoot '..\Core\PolicyEngine.ps1')
. (Join-Path $PSScriptRoot '..\Core\PlanExecutor.ps1')
. (Join-Path $PSScriptRoot '..\Core\DomainAdoptionWorkflow.ps1')

$Script:TestsRun    = 0
$Script:TestsPassed = 0
$Script:TestsFailed = 0
$Script:FailedNames = @()

function New-TestDir {
    $dir = Join-Path ([System.IO.Path]::GetTempPath()) ("winopt_sched_test_" + [guid]::NewGuid().ToString('N'))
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

Invoke-Test "T01 - il manifest ha 4 task pianificati univoci, tutti Managed($false) nei 3 profili" {
    $rows = Get-WouScheduledTasksRawTable
    Assert-Equal 4 $rows.Count "devono esserci 4 task pianificati di telemetria"
    $names = @($rows | Select-Object -ExpandProperty Name)
    Assert-Equal $names.Count ($names | Select-Object -Unique).Count "nomi univoci"

    $schema = Get-WouScheduledTasksDesiredStateSchema
    Assert-Equal $rows.Count $schema.Keys.Count "schema e manifest coerenti"
    foreach ($n in $names) {
        foreach ($p in @('PERFORMANCE', 'BALANCED', 'AGGRESSIVE')) {
            Assert-Equal 'Managed' $schema[$n][$p].ManagementState "$n deve essere Managed in $p"
            Assert-Equal $false $schema[$n][$p].Value "$n deve essere disabilitato ($false) in $p"
        }
    }
}

Invoke-Test "T02 - task presente viene disabilitato e riverificato, task assente risulta NotApplicable" {
    $Script:FakeTasks = @{
        'Microsoft Compatibility Appraiser' = $true
        'Consolidator'                      = $true
        'UsbCeip'                           = $false
        # DiskDiagnosticDataCollector intenzionalmente assente
    }

    Set-Item -Path Function:Get-WouScheduledTaskStateRaw -Value {
        param([string]$TaskPath, [string]$TaskName)
        if ($Script:FakeTasks.ContainsKey($TaskName)) {
            return [PSCustomObject]@{ Status = 'Found'; Enabled = [bool]$Script:FakeTasks[$TaskName]; ErrorMessage = $null }
        }
        return [PSCustomObject]@{ Status = 'NotApplicable'; Enabled = $null; ErrorMessage = 'Task assente (mock)' }
    }
    Set-Item -Path Function:Set-WouScheduledTaskEnabledState -Value {
        param([string]$TaskPath, [string]$TaskName, [bool]$Enabled)
        $Script:FakeTasks[$TaskName] = $Enabled
    }

    $dir = New-TestDir
    $statePath = Join-Path $dir 'winopt.state.json'
    try {
        $acc = New-WouScheduledTasksDomainAccessors
        $def = [PSCustomObject]@{ Name = $Script:WOU_SCHEDTASKS_DOMAIN_NAME; Properties = (Get-WouScheduledTasksPropertyNames); CaptureReader = $acc.CaptureReader }
        $ad = Invoke-WouDomainAdoption -StatePath $statePath -AdoptionRoot $dir -DomainDefinition $def
        Assert-Equal 'Adopted' $ad.Result "adozione deve riuscire"

        $schema = Get-WouScheduledTasksDesiredStateSchema
        $plan = New-DomainPolicyPlan -Domain $Script:WOU_SCHEDTASKS_DOMAIN_NAME -DesiredStateSchema $schema `
            -SourceProfile 'BALANCED' -TargetProfile 'BALANCED' -Reader $acc.StructuredReader -AdoptionRoot $dir

        $diskRow = $plan | Where-Object { $_.Property -eq 'Task.DiskDiagnosticCollector' }
        Assert-Equal 'NotApplicable' $diskRow.Action "task assente deve produrre NotApplicable"

        $exec = Invoke-WouPlanExecution -Plan $plan -Writer $acc.Writer -Reader $acc.StructuredReader -AdoptionRoot $dir
        Assert-Equal 'Success' $exec.PlanOutcome "piano deve riuscire interamente"
        Assert-Equal $false $Script:FakeTasks['Microsoft Compatibility Appraiser'] "CompatAppraiser deve risultare disabilitato"
        Assert-Equal $false $Script:FakeTasks['Consolidator'] "Consolidator deve risultare disabilitato"
    } finally {
        Remove-Item -LiteralPath $dir -Recurse -Force -ErrorAction SilentlyContinue
    }
}

Write-Host ""
Write-Host ("Totale: {0} | Superati: {1} | Falliti: {2}" -f $Script:TestsRun, $Script:TestsPassed, $Script:TestsFailed)
if ($Script:TestsFailed -gt 0) { exit 1 }
exit 0
