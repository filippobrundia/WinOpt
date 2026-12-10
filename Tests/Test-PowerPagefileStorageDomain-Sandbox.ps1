#Requires -Version 5.1
<#
  WinOpt Unificata - Tests\Test-PowerPagefileStorageDomain-Sandbox.ps1
  TASK 14 - Validazione REALE, con cautela differenziata per rischio (stesso
  principio del TASK 13/Security):

    Power.Plan   - ciclo completo REALE (lettura/scrittura/ripristino):
                   cambiare il piano di alimentazione attivo e' pienamente
                   reversibile, nessuna perdita di dati, nessun riavvio.
    Storage.TRIM - ciclo completo REALE se un SSD/NVMe e' presente: e' un
                   flag di comportamento del filesystem, nessuna perdita
                   di dati, nessun riavvio, immediatamente reversibile.
                   Se nessun SSD e' presente, verifica che il dominio lo
                   riconosca correttamente (NotApplicable), invece di
                   saltare il test.
    Power.HibernateEnabled - SOLA LETTURA reale: "powercfg /hibernate off"
                   elimina realmente hiberfil.sys (libera spazio, ma e' un
                   file reale che viene cancellato) - reversibile via
                   "powercfg /hibernate on", ma non e' un'operazione da
                   eseguire senza conferma esplicita. Il ciclo di
                   scrittura completo e' responsabilita' del LIVE.
    Pagefile.Mode - SOLA LETTURA reale: la fonte stessa dichiara l'effetto
                   pratico "al prossimo riavvio" - stesso principio,
                   scrittura reale differita al LIVE con conferma esplicita.

  ═══════════════════════════════════════════════════════════════════════
  AVVISO - LIMITE DI QUESTO AMBIENTE DI SVILUPPO
  ═══════════════════════════════════════════════════════════════════════
  Scritto e revisionato con cura, MAI eseguito dall'assistente (ambiente
  Linux, nessun powercfg/CIM/fsutil reale).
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

function Test-WouIsElevated {
    try {
        $id = [Security.Principal.WindowsIdentity]::GetCurrent()
        $p  = New-Object Security.Principal.WindowsPrincipal($id)
        return $p.IsInRole([Security.Principal.WindowsBuiltInRole]::Administrator)
    } catch { return $false }
}

function New-TestDir {
    $dir = Join-Path ([System.IO.Path]::GetTempPath()) ("winopt_pps_sbx_" + [guid]::NewGuid().ToString('N'))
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
Write-Host "Verifica privilegi amministrativi..." -ForegroundColor Yellow
if (-not (Test-WouIsElevated)) {
    Write-Host "ERRORE: privilegi di amministratore richiesti." -ForegroundColor Red
    exit 1
}
Write-Host "OK: sessione elevata." -ForegroundColor Green

# ═════════════════════════════════════════════════════════════════════════════
# T01 - Power Plan: ciclo REALE completo (adozione, apply, restore)
# ═════════════════════════════════════════════════════════════════════════════
Invoke-Test "T01 - Power Plan: adozione, cambio reale del piano attivo, ripristino reale del piano originale" {
    $dir = New-TestDir
    $statePath = Join-Path $dir "winopt.state.json"
    try {
        $originalGuidRaw = Get-WouActivePowerSchemeGuidRaw
        Assert-Equal 'Found' $originalGuidRaw.Status "il piano attivo originale deve essere leggibile"

        $accessors = New-WouPowerPagefileStorageDomainAccessors
        $def = [PSCustomObject]@{ Name = $Script:WOU_PPS_DOMAIN_NAME; Properties = Get-WouPowerPagefileStoragePropertyNames; CaptureReader = $accessors.CaptureReader }
        $adopt = Invoke-WouDomainAdoption -StatePath $statePath -AdoptionRoot $dir -DomainDefinition $def
        Assert-Equal 'Adopted' $adopt.Result "l'adozione deve riuscire"

        # Sceglie un target REALMENTE diverso da quello originale, per
        # esercitare un cambiamento vero (Balanced, sempre presente).
        $targetGuid = $Script:WOU_GUID_BALANCED
        if ($originalGuidRaw.Value -eq $Script:WOU_GUID_BALANCED) { $targetGuid = $Script:WOU_GUID_HIGH_PERF }

        $planRow = [PSCustomObject]@{
            Domain = $Script:WOU_PPS_DOMAIN_NAME; Property = 'Power.Plan'
            SourceManagementState = 'Unmanaged'; TargetManagementState = 'Managed'
            CurrentValue = $null; DesiredValue = $targetGuid; ComparisonType = 'Exact'
            Action = 'ApplyDesired'; Reason = 'test'
        }
        $exec = Invoke-WouPlanExecution -Plan @($planRow) -Writer $accessors.Writer -Reader $accessors.StructuredReader -AdoptionRoot $dir
        Assert-Equal 'Applied' $exec.Rows[0].ExecutionOutcome "il cambio reale del piano deve riuscire"
        $afterApply = Get-WouActivePowerSchemeGuidRaw
        Assert-Equal $targetGuid $afterApply.Value "il piano attivo reale deve essere quello desiderato"

        $planRestore = [PSCustomObject]@{
            Domain = $Script:WOU_PPS_DOMAIN_NAME; Property = 'Power.Plan'
            SourceManagementState = 'Managed'; TargetManagementState = 'Unmanaged'
            CurrentValue = $null; DesiredValue = $null; ComparisonType = $null
            Action = 'RestoreAdoption'; Reason = 'test'
        }
        $execRestore = Invoke-WouPlanExecution -Plan @($planRestore) -Writer $accessors.Writer -Reader $accessors.StructuredReader -AdoptionRoot $dir
        Assert-Equal 'Restored' $execRestore.Rows[0].ExecutionOutcome "il ripristino reale deve riuscire"
        $afterRestore = Get-WouActivePowerSchemeGuidRaw
        Assert-Equal $originalGuidRaw.Value $afterRestore.Value "il piano attivo reale deve essere tornato ESATTAMENTE a quello originale"
    } finally {
        Remove-Item -LiteralPath $dir -Recurse -Force -ErrorAction SilentlyContinue
    }
}

# ═════════════════════════════════════════════════════════════════════════════
# T02 - Storage.TRIM: ciclo REALE se SSD/NVMe presente, altrimenti NotApplicable riconosciuto
# ═════════════════════════════════════════════════════════════════════════════
Invoke-Test "T02 - Storage.TRIM: comportamento reale corretto sia con SSD/NVMe presente sia assente" {
    $dir = New-TestDir
    $statePath = Join-Path $dir "winopt.state.json"
    try {
        $ssdRaw = Get-WouSsdOrNvmeDiskCount
        Assert-Equal 'Found' $ssdRaw.Status "il rilevamento dischi deve riuscire su un sistema Windows reale"

        $accessors = New-WouPowerPagefileStorageDomainAccessors

        if ($ssdRaw.Value -eq 0) {
            Write-Host "  (nessun SSD/NVMe rilevato su questa macchina - verifico solo che il dominio lo riconosca correttamente)" -ForegroundColor DarkYellow
            $r = & $accessors.StructuredReader 'Storage.TRIM'
            Assert-Equal 'NotApplicable' $r.Status "senza SSD/NVMe, lo StructuredReader deve dichiarare NotApplicable"
            return
        }

        $originalTrimRaw = Get-WouTrimStatusRaw
        Assert-Equal 'Found' $originalTrimRaw.Status "lo stato TRIM originale deve essere determinabile"

        $def = [PSCustomObject]@{ Name = $Script:WOU_PPS_DOMAIN_NAME; Properties = Get-WouPowerPagefileStoragePropertyNames; CaptureReader = $accessors.CaptureReader }
        $adopt = Invoke-WouDomainAdoption -StatePath $statePath -AdoptionRoot $dir -DomainDefinition $def
        Assert-Equal 'Adopted' $adopt.Result "l'adozione deve riuscire"

        # Assicura TRIM abilitato (il valore Desired reale del dominio),
        # poi verifica un vero ciclo NoOp/Restore.
        if ($originalTrimRaw.Value -eq 'Disabled') {
            $planEnable = [PSCustomObject]@{
                Domain = $Script:WOU_PPS_DOMAIN_NAME; Property = 'Storage.TRIM'
                SourceManagementState = 'Unmanaged'; TargetManagementState = 'Managed'
                CurrentValue = $null; DesiredValue = 'Enabled'; ComparisonType = 'Exact'
                Action = 'ApplyDesired'; Reason = 'test'
            }
            $execEnable = Invoke-WouPlanExecution -Plan @($planEnable) -Writer $accessors.Writer -Reader $accessors.StructuredReader -AdoptionRoot $dir
            Assert-Equal 'Applied' $execEnable.Rows[0].ExecutionOutcome "la riabilitazione reale di TRIM deve riuscire"
        }

        $planRestore = [PSCustomObject]@{
            Domain = $Script:WOU_PPS_DOMAIN_NAME; Property = 'Storage.TRIM'
            SourceManagementState = 'Managed'; TargetManagementState = 'Unmanaged'
            CurrentValue = $null; DesiredValue = $null; ComparisonType = $null
            Action = 'RestoreAdoption'; Reason = 'test'
        }
        $execRestore = Invoke-WouPlanExecution -Plan @($planRestore) -Writer $accessors.Writer -Reader $accessors.StructuredReader -AdoptionRoot $dir
        Assert-Equal 'Restored' $execRestore.Rows[0].ExecutionOutcome "il ripristino reale deve riuscire"
        $finalTrimRaw = Get-WouTrimStatusRaw
        Assert-Equal $originalTrimRaw.Value $finalTrimRaw.Value "lo stato TRIM reale deve essere tornato ESATTAMENTE a quello originale"
    } finally {
        Remove-Item -LiteralPath $dir -Recurse -Force -ErrorAction SilentlyContinue
    }
}

# ═════════════════════════════════════════════════════════════════════════════
# T03 - Hibernate: sola lettura reale (scrittura riservata al LIVE)
# ═════════════════════════════════════════════════════════════════════════════
Invoke-Test "T03 - Power.HibernateEnabled: lo StructuredReader legge correttamente lo stato reale (sola lettura, nessuna scrittura in sandbox)" {
    $accessors = New-WouPowerPagefileStorageDomainAccessors
    $r = & $accessors.StructuredReader 'Power.HibernateEnabled'
    Write-Host ("  (Hibernate reale su questa macchina: Status={0} Value={1})" -f $r.Status, $r.Value) -ForegroundColor DarkGray
    Assert-True (@('Found', 'NotFound') -contains $r.Status) "lo stato deve essere determinabile (Found o NotFound), mai un errore su un sistema Windows reale"
}

# ═════════════════════════════════════════════════════════════════════════════
# T04 - Pagefile: sola lettura reale (scrittura riservata al LIVE)
# ═════════════════════════════════════════════════════════════════════════════
Invoke-Test "T04 - Pagefile.Mode: lo StructuredReader legge correttamente la modalita' reale (sola lettura, nessuna scrittura in sandbox)" {
    $accessors = New-WouPowerPagefileStorageDomainAccessors
    $r = & $accessors.StructuredReader 'Pagefile.Mode'
    Write-Host ("  (Pagefile.Mode reale su questa macchina: {0})" -f $r.Value) -ForegroundColor DarkGray
    Assert-Equal 'Found' $r.Status "la modalita' pagefile deve essere sempre determinabile su un sistema Windows reale"
    Assert-True (@('SystemManaged', 'Custom') -contains $r.Value) "il valore deve essere uno dei due stati rappresentati"
}

# ═════════════════════════════════════════════════════════════════════════════
# T05 - Nessuna proprieta' fuori manifest viene mai toccata
# ═════════════════════════════════════════════════════════════════════════════
Invoke-Test "T05 - il manifest reale contiene esattamente le 4 proprieta' attese, nessuna in piu'" {
    $names = Get-WouPowerPagefileStoragePropertyNames
    $expected = @('Power.Plan', 'Power.HibernateEnabled', 'Pagefile.Mode', 'Storage.TRIM')
    Assert-Equal $expected.Count $names.Count "il numero di proprieta' deve coincidere"
    foreach ($n in $expected) { Assert-True ($names -contains $n) "'$n' deve essere nel manifest" }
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
