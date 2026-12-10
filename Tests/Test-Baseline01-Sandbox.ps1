#Requires -Version 5.1
<#
  WinOpt Unificata - Tests\Test-Baseline01-Sandbox.ps1
  TASK 10 - Validazione REALE (registro vero, path dedicato e disponibile)
  del meccanismo a TRE profili usato dal vero 01_BASELINE, senza toccare
  nessuna delle 48 proprieta' reali del manifest (quelle sono responsabilita'
  di Test-Baseline01-LIVE.ps1, con conferma esplicita).

  ═══════════════════════════════════════════════════════════════════════
  AVVISO - LIMITE DI QUESTO AMBIENTE DI SVILUPPO
  ═══════════════════════════════════════════════════════════════════════
  Stesso avviso del TASK 9: questo file e' stato scritto e revisionato con
  cura ma NON eseguito dall'assistente (ambiente Linux, nessun registro
  Windows reale). Riusa esclusivamente le primitive di
  Domains\WindowsBaselineDomain.ps1 gia' validate da un LIVE test reale.

  Path usato: HKCU:\Software\WinOpt\Test\ (stesso path dedicato del TASK 9,
  creato e distrutto ad ogni test).
#>

Set-StrictMode -Version Latest
$ErrorActionPreference = 'Stop'

. (Join-Path $PSScriptRoot '..\Domains\WindowsBaselineDomain.ps1')
. (Join-Path $PSScriptRoot '..\Core\PolicyEngine.ps1')
. (Join-Path $PSScriptRoot '..\Core\PlanExecutor.ps1')
. (Join-Path $PSScriptRoot '..\Core\DomainAdoptionWorkflow.ps1')

$Script:TestsRun    = 0
$Script:TestsPassed = 0
$Script:TestsFailed = 0
$Script:FailedNames = @()

$Script:WOU_TEST_HIVE = 'HKCU'
$Script:WOU_TEST_PATH = 'Software\WinOpt\Test'
$Script:WOU_TEST_FULL_PATH = "$($Script:WOU_TEST_HIVE):\$($Script:WOU_TEST_PATH)"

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

function Reset-WouTestRegistryPath {
    if (Test-Path -LiteralPath $Script:WOU_TEST_FULL_PATH) {
        Remove-Item -LiteralPath $Script:WOU_TEST_FULL_PATH -Recurse -Force
    }
}

function New-TestDir {
    $dir = Join-Path ([System.IO.Path]::GetTempPath()) ("winopt_bl01_sbx_" + [guid]::NewGuid().ToString('N'))
    New-Item -ItemType Directory -Path $dir -Force | Out-Null
    return $dir
}

function Invoke-Test {
    param([string]$Name, [scriptblock]$Body)
    $Script:TestsRun++
    Write-Host ("[TEST] {0}" -f $Name) -ForegroundColor Cyan
    try {
        Reset-WouTestRegistryPath
        & $Body
        $Script:TestsPassed++
        Write-Host ("  PASS") -ForegroundColor Green
    } catch {
        $Script:TestsFailed++
        $Script:FailedNames += $Name
        Write-Host ("  FAIL: {0}" -f $_.Exception.Message) -ForegroundColor Red
    } finally {
        Reset-WouTestRegistryPath
    }
}

# ─────────────────────────────────────────────────────────────────────────────
# Manifest fittizio a 3 profili, sotto il path sandbox - stessa VARIETA' di
# combinazioni Managed/Unmanaged del vero manifest 01_BASELINE, cosi' il
# meccanismo a tre profili viene validato con I/O reale.
# ─────────────────────────────────────────────────────────────────────────────
function Get-WouBl01SandboxManifest {
    return @(
        [PSCustomObject]@{ Name='S.AllProfilesSame';  Hive=$Script:WOU_TEST_HIVE; Path=$Script:WOU_TEST_PATH; ValueName='AllProfilesSame';  RegType='DWord'; ComparisonType='Numeric' }
        [PSCustomObject]@{ Name='S.PerfOnly';         Hive=$Script:WOU_TEST_HIVE; Path=$Script:WOU_TEST_PATH; ValueName='PerfOnly';         RegType='DWord'; ComparisonType='Numeric' }
        [PSCustomObject]@{ Name='S.BalOnly';          Hive=$Script:WOU_TEST_HIVE; Path=$Script:WOU_TEST_PATH; ValueName='BalOnly';          RegType='DWord'; ComparisonType='Numeric' }
        [PSCustomObject]@{ Name='S.AggOnly';          Hive=$Script:WOU_TEST_HIVE; Path=$Script:WOU_TEST_PATH; ValueName='AggOnly';          RegType='String'; ComparisonType='Exact' }
    )
}

function Get-WouBl01SandboxSchema {
    return @{
        'S.AllProfilesSame' = @{
            'PERFORMANCE' = @{ ManagementState = 'Managed'; Value = 1; ComparisonType = 'Numeric' }
            'BALANCED'    = @{ ManagementState = 'Managed'; Value = 1; ComparisonType = 'Numeric' }
            'AGGRESSIVE'  = @{ ManagementState = 'Managed'; Value = 1; ComparisonType = 'Numeric' }
        }
        'S.PerfOnly' = @{
            'PERFORMANCE' = @{ ManagementState = 'Managed'; Value = 42; ComparisonType = 'Numeric' }
            'BALANCED'    = @{ ManagementState = 'Unmanaged' }
            'AGGRESSIVE'  = @{ ManagementState = 'Unmanaged' }
        }
        'S.BalOnly' = @{
            'PERFORMANCE' = @{ ManagementState = 'Unmanaged' }
            'BALANCED'    = @{ ManagementState = 'Managed'; Value = 7; ComparisonType = 'Numeric' }
            'AGGRESSIVE'  = @{ ManagementState = 'Unmanaged' }
        }
        'S.AggOnly' = @{
            'PERFORMANCE' = @{ ManagementState = 'Unmanaged' }
            'BALANCED'    = @{ ManagementState = 'Unmanaged' }
            'AGGRESSIVE'  = @{ ManagementState = 'Managed'; Value = 'agg-value'; ComparisonType = 'Exact' }
        }
    }
}

# ═════════════════════════════════════════════════════════════════════════════
# T01 - Adozione reale a 4 proprieta', I22 completa
# ═════════════════════════════════════════════════════════════════════════════
Invoke-Test "T01 - adozione reale cattura tutte e 4 le proprieta' del manifest sandbox, incluse quelle assenti" {
    $dir = New-TestDir
    $statePath = Join-Path $dir "winopt.state.json"
    try {
        New-Item -Path $Script:WOU_TEST_FULL_PATH -Force | Out-Null
        Set-ItemProperty -LiteralPath $Script:WOU_TEST_FULL_PATH -Name 'AllProfilesSame' -Value 0 -Type DWord
        # PerfOnly/BalOnly/AggOnly restano deliberatamente assenti.

        $manifest = Get-WouBl01SandboxManifest
        $accessors = New-WouRegistryDomainAccessors -Manifest $manifest
        $def = [PSCustomObject]@{ Name = 'BL01_SANDBOX'; Properties = @($manifest.Name); CaptureReader = $accessors.CaptureReader }
        $adopt = Invoke-WouDomainAdoption -StatePath $statePath -AdoptionRoot $dir -DomainDefinition $def
        Assert-Equal 'Adopted' $adopt.Result "l'adozione deve riuscire"

        $snap = Test-DomainAdoptionSnapshot -Root $dir -Domain 'BL01_SANDBOX'
        Assert-Equal 4 $snap.BackupDocument.PropertyCount "devono essere catturate tutte e 4 le proprieta'"
        Assert-Equal 0 $snap.BackupDocument.Properties.'S.AllProfilesSame' "il valore presente deve essere catturato correttamente"
        Assert-Equal $true (Test-WouIsNotPresent -Value $snap.BackupDocument.Properties.'S.PerfOnly') "PerfOnly deve essere catturata come NotPresent"
    } finally {
        Remove-Item -LiteralPath $dir -Recurse -Force -ErrorAction SilentlyContinue
    }
}

# ═════════════════════════════════════════════════════════════════════════════
# T02 - Transizione reale PERFORMANCE->BALANCED->AGGRESSIVE->PERFORMANCE
# ═════════════════════════════════════════════════════════════════════════════
Invoke-Test "T02 - il ciclo completo dei tre profili applica/ripristina realmente i valori attesi ad ogni passo" {
    $dir = New-TestDir
    $statePath = Join-Path $dir "winopt.state.json"
    try {
        $manifest = Get-WouBl01SandboxManifest
        $accessors = New-WouRegistryDomainAccessors -Manifest $manifest
        $schema = Get-WouBl01SandboxSchema

        $def = [PSCustomObject]@{ Name = 'BL01_SANDBOX'; Properties = @($manifest.Name); CaptureReader = $accessors.CaptureReader }
        Invoke-WouDomainAdoption -StatePath $statePath -AdoptionRoot $dir -DomainDefinition $def | Out-Null

        # PERFORMANCE -> BALANCED
        $plan1 = New-DomainPolicyPlan -Domain 'BL01_SANDBOX' -DesiredStateSchema $schema -SourceProfile 'PERFORMANCE' -TargetProfile 'BALANCED' -Reader $accessors.StructuredReader -AdoptionRoot $dir
        $exec1 = Invoke-WouPlanExecution -Plan $plan1 -Writer $accessors.Writer -Reader $accessors.StructuredReader -AdoptionRoot $dir
        Assert-Equal 'Success' $exec1.PlanOutcome "PERFORMANCE->BALANCED deve riuscire interamente"
        $real1 = Get-WouRegistryValueRaw -Hive $Script:WOU_TEST_HIVE -Path $Script:WOU_TEST_PATH -ValueName 'BalOnly'
        Assert-Equal 7 $real1.Value "BalOnly deve essere realmente scritto a 7"

        # BALANCED -> AGGRESSIVE
        $plan2 = New-DomainPolicyPlan -Domain 'BL01_SANDBOX' -DesiredStateSchema $schema -SourceProfile 'BALANCED' -TargetProfile 'AGGRESSIVE' -Reader $accessors.StructuredReader -AdoptionRoot $dir
        $exec2 = Invoke-WouPlanExecution -Plan $plan2 -Writer $accessors.Writer -Reader $accessors.StructuredReader -AdoptionRoot $dir
        Assert-Equal 'Success' $exec2.PlanOutcome "BALANCED->AGGRESSIVE deve riuscire interamente"
        $real2 = Get-WouRegistryValueRaw -Hive $Script:WOU_TEST_HIVE -Path $Script:WOU_TEST_PATH -ValueName 'AggOnly'
        Assert-Equal 'agg-value' $real2.Value "AggOnly deve essere realmente scritto"
        $balAfter = Get-WouRegistryValueRaw -Hive $Script:WOU_TEST_HIVE -Path $Script:WOU_TEST_PATH -ValueName 'BalOnly'
        Assert-Equal $false $balAfter.Present "BalOnly deve essere stato realmente ripristinato/eliminato (era assente all'adozione)"

        # AGGRESSIVE -> PERFORMANCE
        $plan3 = New-DomainPolicyPlan -Domain 'BL01_SANDBOX' -DesiredStateSchema $schema -SourceProfile 'AGGRESSIVE' -TargetProfile 'PERFORMANCE' -Reader $accessors.StructuredReader -AdoptionRoot $dir
        $exec3 = Invoke-WouPlanExecution -Plan $plan3 -Writer $accessors.Writer -Reader $accessors.StructuredReader -AdoptionRoot $dir
        Assert-Equal 'Success' $exec3.PlanOutcome "AGGRESSIVE->PERFORMANCE deve riuscire interamente"
        $real3 = Get-WouRegistryValueRaw -Hive $Script:WOU_TEST_HIVE -Path $Script:WOU_TEST_PATH -ValueName 'PerfOnly'
        Assert-Equal 42 $real3.Value "PerfOnly deve essere realmente scritto a 42"
        $aggAfter = Get-WouRegistryValueRaw -Hive $Script:WOU_TEST_HIVE -Path $Script:WOU_TEST_PATH -ValueName 'AggOnly'
        Assert-Equal $false $aggAfter.Present "AggOnly deve essere stato realmente eliminato (assente all'adozione)"
    } finally {
        Remove-Item -LiteralPath $dir -Recurse -Force -ErrorAction SilentlyContinue
    }
}

# ═════════════════════════════════════════════════════════════════════════════
# T03 - Proprieta' Managed in tutti i profili con lo stesso valore -> NoOp reale
# ═════════════════════════════════════════════════════════════════════════════
Invoke-Test "T03 - una proprieta' gia' conforme in tutti i profili produce NoOp reale, nessuna scrittura" {
    $dir = New-TestDir
    $statePath = Join-Path $dir "winopt.state.json"
    try {
        New-Item -Path $Script:WOU_TEST_FULL_PATH -Force | Out-Null
        Set-ItemProperty -LiteralPath $Script:WOU_TEST_FULL_PATH -Name 'AllProfilesSame' -Value 1 -Type DWord

        $manifest = Get-WouBl01SandboxManifest
        $accessors = New-WouRegistryDomainAccessors -Manifest $manifest
        $schema = Get-WouBl01SandboxSchema
        $def = [PSCustomObject]@{ Name = 'BL01_SANDBOX'; Properties = @($manifest.Name); CaptureReader = $accessors.CaptureReader }
        Invoke-WouDomainAdoption -StatePath $statePath -AdoptionRoot $dir -DomainDefinition $def | Out-Null

        $plan = New-DomainPolicyPlan -Domain 'BL01_SANDBOX' -DesiredStateSchema $schema -SourceProfile 'PERFORMANCE' -TargetProfile 'AGGRESSIVE' -Reader $accessors.StructuredReader -AdoptionRoot $dir
        $row = $plan | Where-Object { $_.Property -eq 'S.AllProfilesSame' }
        Assert-Equal 'NoOp' $row.Action "il piano deve richiedere NoOp"

        $writeTimeBefore = (Get-ItemProperty -LiteralPath $Script:WOU_TEST_FULL_PATH).PSObject.Properties['AllProfilesSame']
        $exec = Invoke-WouPlanExecution -Plan @($row) -Writer $accessors.Writer -Reader $accessors.StructuredReader -AdoptionRoot $dir
        Assert-Equal 'NoOp' $exec.Rows[0].ExecutionOutcome "l'esecuzione deve confermare NoOp"
        $real = Get-WouRegistryValueRaw -Hive $Script:WOU_TEST_HIVE -Path $Script:WOU_TEST_PATH -ValueName 'AllProfilesSame'
        Assert-Equal 1 $real.Value "il valore reale deve restare invariato"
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
