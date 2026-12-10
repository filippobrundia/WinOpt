#Requires -Version 5.1
<#
  WinOpt Unificata - Tests\Test-WindowsUpdateDomain-Sandbox.ps1
  TASK 12 - Test Reader/Writer/CaptureReader REALI su un path di registro
  dedicato (HKLM:\SOFTWARE\WinOpt\Test\WU\), senza toccare alcuna policy
  Windows Update reale (quelle sono responsabilita' del LIVE, con conferma
  esplicita).

  ═══════════════════════════════════════════════════════════════════════
  AVVISO - LIMITE DI QUESTO AMBIENTE DI SVILUPPO
  ═══════════════════════════════════════════════════════════════════════
  Stesso avviso dei TASK 9/10/11: scritto e revisionato con cura, MAI
  eseguito dall'assistente (ambiente Linux, nessun registro Windows reale).

  Path usato: HKLM:\SOFTWARE\WinOpt\Test\WU\ (richiede amministratore,
  essendo sotto HKLM - a differenza del path HKCU usato nei TASK 9/10).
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

$Script:WOU_WU_TEST_HIVE = 'HKLM'
$Script:WOU_WU_TEST_PATH = 'SOFTWARE\WinOpt\Test\WU'
$Script:WOU_WU_TEST_FULL_PATH = "$($Script:WOU_WU_TEST_HIVE):\$($Script:WOU_WU_TEST_PATH)"

function Test-WouIsElevated {
    try {
        $id = [Security.Principal.WindowsIdentity]::GetCurrent()
        $p  = New-Object Security.Principal.WindowsPrincipal($id)
        return $p.IsInRole([Security.Principal.WindowsBuiltInRole]::Administrator)
    } catch { return $false }
}

function New-TestDir {
    $dir = Join-Path ([System.IO.Path]::GetTempPath()) ("winopt_wu_sbx_" + [guid]::NewGuid().ToString('N'))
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

function Reset-WouWuTestRegistryPath {
    if (Test-Path -LiteralPath $Script:WOU_WU_TEST_FULL_PATH) {
        Remove-Item -LiteralPath $Script:WOU_WU_TEST_FULL_PATH -Recurse -Force
    }
}

function Invoke-Test {
    param([string]$Name, [scriptblock]$Body)
    $Script:TestsRun++
    Write-Host ("[TEST] {0}" -f $Name) -ForegroundColor Cyan
    try {
        Reset-WouWuTestRegistryPath
        & $Body
        $Script:TestsPassed++
        Write-Host ("  PASS") -ForegroundColor Green
    } catch {
        $Script:TestsFailed++
        $Script:FailedNames += $Name
        Write-Host ("  FAIL: {0}" -f $_.Exception.Message) -ForegroundColor Red
    } finally {
        Reset-WouWuTestRegistryPath
    }
}

# ─────────────────────────────────────────────────────────────────────────────
# Manifest di SOLO TEST sotto il path sandbox - stessa struttura del
# manifest reale (incluso un gate MinBuildNumber, per validare il
# meccanismo con I/O reale), ma nessuna delle 5 policy WU vere.
# ─────────────────────────────────────────────────────────────────────────────
function Get-WouWuSandboxManifest {
    return @(
        [PSCustomObject]@{ Name = 'WUTest.Simple'; Hive = $Script:WOU_WU_TEST_HIVE; Path = $Script:WOU_WU_TEST_PATH
            ValueName = 'TestSimple'; RegType = 'DWord'; ComparisonType = 'Numeric'; MinBuildNumber = $null }
        [PSCustomObject]@{ Name = 'WUTest.HighGate'; Hive = $Script:WOU_WU_TEST_HIVE; Path = $Script:WOU_WU_TEST_PATH
            ValueName = 'TestHighGate'; RegType = 'DWord'; ComparisonType = 'Numeric'; MinBuildNumber = 999999 }
    )
}

function New-WouWuSandboxAccessors {
    $manifest = Get-WouWuSandboxManifest
    $findEntry = { param($n) foreach ($e in $manifest) { if ($e.Name -eq $n) { return $e } }; return $null }.GetNewClosure()

    $structuredReader = {
        param($PropertyName)
        $entry = & $findEntry $PropertyName
        if ($null -ne $entry.MinBuildNumber -and (Get-WouCurrentOSBuildNumber) -lt $entry.MinBuildNumber) {
            return [PSCustomObject]@{ Status = 'NotApplicable'; Value = $null; ErrorMessage = "richiede build >= $($entry.MinBuildNumber)" }
        }
        $raw = Get-WouRegistryValueRaw -Hive $entry.Hive -Path $entry.Path -ValueName $entry.ValueName
        if ($raw.Present) { return [PSCustomObject]@{ Status = 'Found'; Value = $raw.Value } }
        return [PSCustomObject]@{ Status = 'NotFound'; Value = $null }
    }.GetNewClosure()

    $captureReader = {
        $result = @{}
        foreach ($entry in $manifest) {
            if ($null -ne $entry.MinBuildNumber -and (Get-WouCurrentOSBuildNumber) -lt $entry.MinBuildNumber) {
                $result[$entry.Name] = New-WouNotPresentMarker
                continue
            }
            $raw = Get-WouRegistryValueRaw -Hive $entry.Hive -Path $entry.Path -ValueName $entry.ValueName
            if ($raw.Present) { $result[$entry.Name] = $raw.Value } else { $result[$entry.Name] = New-WouNotPresentMarker }
        }
        return $result
    }.GetNewClosure()

    $writer = {
        param($PropertyName, $Value)
        $entry = & $findEntry $PropertyName
        if (Test-WouIsNotPresent -Value $Value) {
            Remove-WouRegistryValue -Hive $entry.Hive -Path $entry.Path -ValueName $entry.ValueName
            return
        }
        Set-WouRegistryValue -Hive $entry.Hive -Path $entry.Path -ValueName $entry.ValueName -Value $Value -RegType $entry.RegType
    }.GetNewClosure()

    return [PSCustomObject]@{ StructuredReader = $structuredReader; CaptureReader = $captureReader; Writer = $writer }
}

# ─────────────────────────────────────────────────────────────────────────────
Write-Host "Verifica privilegi amministrativi..." -ForegroundColor Yellow
if (-not (Test-WouIsElevated)) {
    Write-Host "ERRORE: privilegi di amministratore richiesti (il path di test e' sotto HKLM)." -ForegroundColor Red
    exit 1
}
Write-Host "OK: sessione elevata." -ForegroundColor Green

# ═════════════════════════════════════════════════════════════════════════════
# T01 - Lettura/scrittura reale di un DWORD sotto HKLM
# ═════════════════════════════════════════════════════════════════════════════
Invoke-Test "T01 - scrive e rilegge correttamente un DWORD sotto il path di test HKLM" {
    $accessors = New-WouWuSandboxAccessors
    & $accessors.Writer 'WUTest.Simple' 1
    $raw = Get-WouRegistryValueRaw -Hive $Script:WOU_WU_TEST_HIVE -Path $Script:WOU_WU_TEST_PATH -ValueName 'TestSimple'
    Assert-Equal $true $raw.Present "il valore deve essere realmente presente"
    Assert-Equal 1 $raw.Value "il valore deve essere quello scritto"
}

# ═════════════════════════════════════════════════════════════════════════════
# T02 - Adozione reale, capture NotPresent per il valore assente
# ═════════════════════════════════════════════════════════════════════════════
Invoke-Test "T02 - l'adozione reale cattura correttamente presente/assente, incluso il gate di build" {
    $dir = New-TestDir
    $statePath = Join-Path $dir "winopt.state.json"
    try {
        New-Item -Path $Script:WOU_WU_TEST_FULL_PATH -Force | Out-Null
        Set-ItemProperty -LiteralPath $Script:WOU_WU_TEST_FULL_PATH -Name 'TestSimple' -Value 7 -Type DWord

        $accessors = New-WouWuSandboxAccessors
        $manifest = Get-WouWuSandboxManifest
        $def = [PSCustomObject]@{ Name = 'WU_SANDBOX_DOMAIN'; Properties = @($manifest.Name); CaptureReader = $accessors.CaptureReader }
        $adopt = Invoke-WouDomainAdoption -StatePath $statePath -AdoptionRoot $dir -DomainDefinition $def
        Assert-Equal 'Adopted' $adopt.Result "l'adozione deve riuscire"

        $snap = Test-DomainAdoptionSnapshot -Root $dir -Domain 'WU_SANDBOX_DOMAIN'
        Assert-Equal 7 $snap.BackupDocument.Properties.'WUTest.Simple' "il valore presente deve essere catturato correttamente"
        Assert-Equal $true (Test-WouIsNotPresent -Value $snap.BackupDocument.Properties.'WUTest.HighGate') "la proprieta' col gate di build irraggiungibile deve essere catturata come NotPresent"
    } finally {
        Remove-Item -LiteralPath $dir -Recurse -Force -ErrorAction SilentlyContinue
    }
}

# ═════════════════════════════════════════════════════════════════════════════
# T03 - NotApplicable reale (gate di build sempre irraggiungibile in questo test)
# ═════════════════════════════════════════════════════════════════════════════
Invoke-Test "T03 - una proprieta' con MinBuildNumber irraggiungibile produce Status=NotApplicable dallo StructuredReader reale" {
    $accessors = New-WouWuSandboxAccessors
    $r = & $accessors.StructuredReader 'WUTest.HighGate'
    Assert-Equal 'NotApplicable' $r.Status "il gate di build (999999) deve sempre risultare NotApplicable su qualunque build reale"
}

# ═════════════════════════════════════════════════════════════════════════════
# T04 - ApplyDesired + Verify reale, poi RestoreAdoption
# ═════════════════════════════════════════════════════════════════════════════
Invoke-Test "T04 - ApplyDesired scrive e verifica realmente, RestoreAdoption ripristina il valore di adozione" {
    $dir = New-TestDir
    $statePath = Join-Path $dir "winopt.state.json"
    try {
        New-Item -Path $Script:WOU_WU_TEST_FULL_PATH -Force | Out-Null
        Set-ItemProperty -LiteralPath $Script:WOU_WU_TEST_FULL_PATH -Name 'TestSimple' -Value 3 -Type DWord

        $accessors = New-WouWuSandboxAccessors
        $manifest = Get-WouWuSandboxManifest
        $def = [PSCustomObject]@{ Name = 'WU_SANDBOX_DOMAIN'; Properties = @($manifest.Name); CaptureReader = $accessors.CaptureReader }
        Invoke-WouDomainAdoption -StatePath $statePath -AdoptionRoot $dir -DomainDefinition $def | Out-Null

        $planRow = [PSCustomObject]@{
            Domain = 'WU_SANDBOX_DOMAIN'; Property = 'WUTest.Simple'
            SourceManagementState = 'Unmanaged'; TargetManagementState = 'Managed'
            CurrentValue = $null; DesiredValue = 42; ComparisonType = 'Numeric'
            Action = 'ApplyDesired'; Reason = 'test'
        }
        $exec = Invoke-WouPlanExecution -Plan @($planRow) -Writer $accessors.Writer -Reader $accessors.StructuredReader -AdoptionRoot $dir
        Assert-Equal 'Applied' $exec.Rows[0].ExecutionOutcome "l'applicazione reale deve riuscire"
        $real1 = Get-WouRegistryValueRaw -Hive $Script:WOU_WU_TEST_HIVE -Path $Script:WOU_WU_TEST_PATH -ValueName 'TestSimple'
        Assert-Equal 42 $real1.Value "il valore reale deve essere 42"

        $planRestore = [PSCustomObject]@{
            Domain = 'WU_SANDBOX_DOMAIN'; Property = 'WUTest.Simple'
            SourceManagementState = 'Managed'; TargetManagementState = 'Unmanaged'
            CurrentValue = $null; DesiredValue = $null; ComparisonType = $null
            Action = 'RestoreAdoption'; Reason = 'test'
        }
        $execRestore = Invoke-WouPlanExecution -Plan @($planRestore) -Writer $accessors.Writer -Reader $accessors.StructuredReader -AdoptionRoot $dir
        Assert-Equal 'Restored' $execRestore.Rows[0].ExecutionOutcome "il ripristino reale deve riuscire"
        $real2 = Get-WouRegistryValueRaw -Hive $Script:WOU_WU_TEST_HIVE -Path $Script:WOU_WU_TEST_PATH -ValueName 'TestSimple'
        Assert-Equal 3 $real2.Value "il valore reale deve essere tornato a 3 (valore di adozione)"
    } finally {
        Remove-Item -LiteralPath $dir -Recurse -Force -ErrorAction SilentlyContinue
    }
}

# ═════════════════════════════════════════════════════════════════════════════
# T05 - Nessuna modifica fuori dal path di test
# ═════════════════════════════════════════════════════════════════════════════
Invoke-Test "T05 - nessuna operazione di questa suite tocca chiavi al di fuori di HKLM:\SOFTWARE\WinOpt\Test\WU" {
    $manifest = Get-WouWuSandboxManifest
    foreach ($entry in $manifest) {
        Assert-Equal $Script:WOU_WU_TEST_HIVE $entry.Hive "ogni proprieta' sandbox deve usare l'hive di test"
        Assert-Equal $Script:WOU_WU_TEST_PATH $entry.Path "ogni proprieta' sandbox deve usare il path di test dedicato"
    }
    Assert-True (-not (Test-Path -LiteralPath $Script:WOU_WU_TEST_FULL_PATH)) "il path di test deve essere assente all'inizio di questo test (pulizia automatica)"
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
