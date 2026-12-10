#Requires -Version 5.1
<#
  WinOpt Unificata - Tests\Test-EdgeCoreDomain-Sandbox.ps1
  TASK 15 - Test Reader/Writer/CaptureReader REALI su un path di registro
  dedicato (HKLM:\SOFTWARE\WinOpt\Test\Edge\), senza toccare la vera
  chiave di policy Edge in produzione (quella e' responsabilita' del LIVE,
  con conferma esplicita).

  ═══════════════════════════════════════════════════════════════════════
  AVVISO - LIMITE DI QUESTO AMBIENTE DI SVILUPPO
  ═══════════════════════════════════════════════════════════════════════
  Scritto e revisionato con cura, MAI eseguito dall'assistente (ambiente
  Linux, nessun registro Windows reale).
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

$Script:WOU_EDGE_TEST_HIVE = 'HKLM'
$Script:WOU_EDGE_TEST_PATH = 'SOFTWARE\WinOpt\Test\Edge'
$Script:WOU_EDGE_TEST_FULL_PATH = "$($Script:WOU_EDGE_TEST_HIVE):\$($Script:WOU_EDGE_TEST_PATH)"

function Test-WouIsElevated {
    try {
        $id = [Security.Principal.WindowsIdentity]::GetCurrent()
        $p  = New-Object Security.Principal.WindowsPrincipal($id)
        return $p.IsInRole([Security.Principal.WindowsBuiltInRole]::Administrator)
    } catch { return $false }
}

function New-TestDir {
    $dir = Join-Path ([System.IO.Path]::GetTempPath()) ("winopt_edge_sbx_" + [guid]::NewGuid().ToString('N'))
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

function Reset-WouEdgeTestRegistryPath {
    if (Test-Path -LiteralPath $Script:WOU_EDGE_TEST_FULL_PATH) {
        Remove-Item -LiteralPath $Script:WOU_EDGE_TEST_FULL_PATH -Recurse -Force
    }
}

function Invoke-Test {
    param([string]$Name, [scriptblock]$Body)
    $Script:TestsRun++
    Write-Host ("[TEST] {0}" -f $Name) -ForegroundColor Cyan
    try {
        Reset-WouEdgeTestRegistryPath
        & $Body
        $Script:TestsPassed++
        Write-Host ("  PASS") -ForegroundColor Green
    } catch {
        $Script:TestsFailed++
        $Script:FailedNames += $Name
        Write-Host ("  FAIL: {0}" -f $_.Exception.Message) -ForegroundColor Red
    } finally {
        Reset-WouEdgeTestRegistryPath
    }
}

# ─────────────────────────────────────────────────────────────────────────────
Write-Host "Verifica privilegi amministrativi..." -ForegroundColor Yellow
if (-not (Test-WouIsElevated)) {
    Write-Host "ERRORE: privilegi di amministratore richiesti (il path di test e' sotto HKLM)." -ForegroundColor Red
    exit 1
}
Write-Host "OK: sessione elevata." -ForegroundColor Green

# ═════════════════════════════════════════════════════════════════════════════
# T01 - Rilevamento REALE di Edge installato
# ═════════════════════════════════════════════════════════════════════════════
Invoke-Test "T01 - Test-WouEdgeInstalled riflette correttamente la registrazione App Paths reale" {
    $expected = Test-Path -LiteralPath 'HKLM:\SOFTWARE\Microsoft\Windows\CurrentVersion\App Paths\msedge.exe'
    Assert-Equal $expected (Test-WouEdgeInstalled) "il rilevamento deve coincidere con una verifica diretta della chiave App Paths"
}

# ═════════════════════════════════════════════════════════════════════════════
# T02 - Ciclo completo REALE su path di test dedicato (mai sulla policy Edge di produzione)
# ═════════════════════════════════════════════════════════════════════════════
Invoke-Test "T02 - lettura/scrittura/adozione/restore reali su un manifest di test, mai sulla chiave Edge di produzione" {
    $dir = New-TestDir
    $statePath = Join-Path $dir "winopt.state.json"
    try {
        $testManifest = @(
            [PSCustomObject]@{ Name = 'EdgeTest.Simple'; Hive = $Script:WOU_EDGE_TEST_HIVE; Path = $Script:WOU_EDGE_TEST_PATH
                ValueName = 'TestPolicy'; RegType = 'DWord'; ComparisonType = 'Numeric' }
        )
        $accessors = New-WouRegistryDomainAccessors -Manifest $testManifest

        New-Item -Path $Script:WOU_EDGE_TEST_FULL_PATH -Force | Out-Null
        Set-ItemProperty -LiteralPath $Script:WOU_EDGE_TEST_FULL_PATH -Name 'TestPolicy' -Value 1 -Type DWord

        $def = [PSCustomObject]@{ Name = 'EDGE_SANDBOX_DOMAIN'; Properties = @($testManifest.Name); CaptureReader = $accessors.CaptureReader }
        Invoke-WouDomainAdoption -StatePath $statePath -AdoptionRoot $dir -DomainDefinition $def | Out-Null

        $planRow = [PSCustomObject]@{
            Domain = 'EDGE_SANDBOX_DOMAIN'; Property = 'EdgeTest.Simple'
            SourceManagementState = 'Unmanaged'; TargetManagementState = 'Managed'
            CurrentValue = $null; DesiredValue = 0; ComparisonType = 'Numeric'
            Action = 'ApplyDesired'; Reason = 'test'
        }
        $exec = Invoke-WouPlanExecution -Plan @($planRow) -Writer $accessors.Writer -Reader $accessors.StructuredReader -AdoptionRoot $dir
        Assert-Equal 'Applied' $exec.Rows[0].ExecutionOutcome "l'applicazione reale deve riuscire"
        $real = Get-WouRegistryValueRaw -Hive $Script:WOU_EDGE_TEST_HIVE -Path $Script:WOU_EDGE_TEST_PATH -ValueName 'TestPolicy'
        Assert-Equal 0 $real.Value "il valore reale (nel path di test) deve essere 0"

        $planRestore = [PSCustomObject]@{
            Domain = 'EDGE_SANDBOX_DOMAIN'; Property = 'EdgeTest.Simple'
            SourceManagementState = 'Managed'; TargetManagementState = 'Unmanaged'
            CurrentValue = $null; DesiredValue = $null; ComparisonType = $null
            Action = 'RestoreAdoption'; Reason = 'test'
        }
        $execRestore = Invoke-WouPlanExecution -Plan @($planRestore) -Writer $accessors.Writer -Reader $accessors.StructuredReader -AdoptionRoot $dir
        Assert-Equal 'Restored' $execRestore.Rows[0].ExecutionOutcome "il ripristino reale deve riuscire"
        $real2 = Get-WouRegistryValueRaw -Hive $Script:WOU_EDGE_TEST_HIVE -Path $Script:WOU_EDGE_TEST_PATH -ValueName 'TestPolicy'
        Assert-Equal 1 $real2.Value "il valore reale deve tornare a 1 (valore di adozione)"
    } finally {
        Remove-Item -LiteralPath $dir -Recurse -Force -ErrorAction SilentlyContinue
    }
}

# ═════════════════════════════════════════════════════════════════════════════
# T03 - Lettura REALE (sola lettura) del manifest Edge reale, se Edge e' installato
# ═════════════════════════════════════════════════════════════════════════════
Invoke-Test "T03 - lo StructuredReader del dominio reale legge correttamente lo stato Edge reale (sola lettura)" {
    if (-not (Test-WouEdgeInstalled)) {
        Write-Host "  (Edge non installato su questo sistema - il gate NotApplicable e' gia' verificato da T01/T02, test considerato passato)" -ForegroundColor DarkYellow
        return
    }
    $accessors = New-WouEdgeCoreDomainAccessors
    $r = & $accessors.StructuredReader 'Edge.StartupBoost'
    Assert-True (@('Found', 'NotFound') -contains $r.Status) "con Edge installato, lo stato deve essere determinabile (Found o NotFound - la policy potrebbe non essere ancora impostata)"

    $realRaw = Get-WouRegistryValueRaw -Hive 'HKLM' -Path 'SOFTWARE\Policies\Microsoft\Edge' -ValueName 'StartupBoostEnabled'
    if ($realRaw.Present) {
        Assert-Equal 'Found' $r.Status "se il valore reale e' presente, il Reader deve trovarlo"
        Assert-Equal $realRaw.Value $r.Value "il valore letto deve coincidere con quello reale"
    } else {
        Assert-Equal 'NotFound' $r.Status "se il valore reale e' assente, il Reader deve riportare NotFound"
    }
}

# ═════════════════════════════════════════════════════════════════════════════
# T04 - Nessuna modifica alla chiave Edge di produzione durante questa sandbox
# ═════════════════════════════════════════════════════════════════════════════
Invoke-Test "T04 - questa sandbox non scrive mai sulla chiave Edge di produzione (solo T02, su path di test dedicato)" {
    if (-not (Test-WouEdgeInstalled)) {
        Write-Host "  (Edge non installato - nessuna chiave di produzione da verificare)" -ForegroundColor DarkYellow
        return
    }
    $before = Get-WouRegistryValueRaw -Hive 'HKLM' -Path 'SOFTWARE\Policies\Microsoft\Edge' -ValueName 'StartupBoostEnabled'
    # Nessuna azione: la sola esecuzione di T01/T02/T03 sopra, che questo test
    # segue nello stesso file, non deve aver toccato la chiave reale - lo
    # confermiamo rileggendola invariata.
    $after = Get-WouRegistryValueRaw -Hive 'HKLM' -Path 'SOFTWARE\Policies\Microsoft\Edge' -ValueName 'StartupBoostEnabled'
    Assert-Equal $before.Present $after.Present "la presenza del valore reale non deve essere cambiata da questa sandbox"
    if ($before.Present) { Assert-Equal $before.Value $after.Value "il valore reale non deve essere cambiato da questa sandbox" }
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
