#Requires -Version 5.1
<#
  WinOpt Unificata - Tests\Test-MaintenanceEngine-Sandbox.ps1
  TASK 19 - Sandbox: mocka SOLO Invoke-WouNativeToolProcess (l'unico
  confine con sfc.exe/dism.exe/chkdsk.exe/fsutil.exe/reagentc.exe),
  lasciando REALE l'intera pipeline (parsing outcome, dispatch, Verify,
  Queue, dipendenze, PendingStore). MAI un repair reale, MAI uno
  shutdown/reboot reale (questo sottosistema non li chiama comunque - vedi
  Test-MaintenanceEngine.ps1 test 23).

  Tecnica di override: SEMPRE "Set-Item -Path Function:X -Value {...}"
  SENZA GetNewClosure() a meno di catturare variabili locali del test
  (bug reale gia' trovato e corretto nel TASK 17/18: GetNewClosure()
  congela anche le chiamate ad altre funzioni fatte dallo scriptblock).
  Ogni test ri-carica MaintenanceEngine.ps1 all'inizio.
#>

Set-StrictMode -Version Latest
$ErrorActionPreference = 'Stop'

. (Join-Path $PSScriptRoot '..\Maintenance\MaintenanceEngine.ps1')

$Script:TestsRun    = 0
$Script:TestsPassed = 0
$Script:TestsFailed = 0
$Script:FailedNames = @()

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
        . (Join-Path $PSScriptRoot '..\Maintenance\MaintenanceEngine.ps1')
        & $Body
        $Script:TestsPassed++
        Write-Host ("  PASS") -ForegroundColor Green
    } catch {
        $Script:TestsFailed++
        $Script:FailedNames += $Name
        Write-Host ("  FAIL: {0}" -f $_.Exception.Message) -ForegroundColor Red
    }
}

# ═════════════════════════════════════════════════════════════════════════════
# T01 - Nessuna azione necessaria (Diagnostics pulito -> nessuna azione disponibile)
# ═════════════════════════════════════════════════════════════════════════════
Invoke-Test "T01 - nessuna azione necessaria: un DiagnosticsResult senza Finding pertinenti non propone alcuna azione" {
    $cleanDiag = [PSCustomObject]@{
        Findings = @([PSCustomObject]@{ Id = 'PendingReboot'; RecommendationId = 'ReviewPendingReboot'; Summary = 'riavvio in sospeso' })
        Recommendations = @([PSCustomObject]@{ Id = 'ReviewPendingReboot'; Description = 'controlla' })
    }
    $available = @(Get-WouAvailableActionsForDiagnostics -DiagnosticsResult $cleanDiag)
    Assert-Equal 1 $available.Count "solo ReviewPendingReboot deve risultare disponibile (nessuna azione SFC/DISM/CHKDSK proposta)"
    Assert-Equal 'ReviewPendingReboot' $available[0].ActionEntry.Id "l'unica azione disponibile deve essere quella realmente giustificata"
}

# ═════════════════════════════════════════════════════════════════════════════
# T02 - SFC consigliato: ciclo reale con boundary mockato
# ═════════════════════════════════════════════════════════════════════════════
Invoke-Test "T02 - SFC consigliato: violazioni rilevate -> corruzione riparata -> Verified" {
    Set-Item -Path Function:Invoke-WouNativeToolProcess -Value {
        param([string]$FilePath, [string[]]$ArgumentList)
        if ($FilePath -eq 'sfc.exe') {
            return [PSCustomObject]@{ Output = "Windows Resource Protection found corrupt files and successfully repaired them."; ExitCode = 0 }
        }
        throw "chiamata inattesa a $FilePath in questo scenario"
    }

    $result = Invoke-WouMaintenanceActionExecution -ActionId 'RunSfcScan'
    Assert-Equal 'Success' $result.Status "exit code 0 deve produrre Status=Success"
    Assert-Equal 'Verified' $result.VerificationStatus "corruzione riparata e confermata deve essere Verified"
    Assert-True ($result.OutputSummary -match 'CorruptionRepaired') "l'esito strutturato deve riportare CorruptionRepaired"
}

# ═════════════════════════════════════════════════════════════════════════════
# T03 - Dipendenza DISM->SFC nella Queue, con boundary mockato per entrambi
# ═════════════════════════════════════════════════════════════════════════════
Invoke-Test "T03 - dipendenza DISM->SFC: entrambe in coda, DISM viene eseguita per prima, poi SFC" {
    $Script:ExecutionOrder = New-Object System.Collections.Generic.List[string]
    Set-Item -Path Function:Invoke-WouNativeToolProcess -Value {
        param([string]$FilePath, [string[]]$ArgumentList)
        if ($FilePath -eq 'DISM.exe') {
            $Script:ExecutionOrder.Add('DISM')
            return [PSCustomObject]@{ Output = "No component store corruption detected."; ExitCode = 0 }
        }
        if ($FilePath -eq 'sfc.exe') {
            $Script:ExecutionOrder.Add('SFC')
            return [PSCustomObject]@{ Output = "Windows Resource Protection did not find any integrity violations."; ExitCode = 0 }
        }
        throw "chiamata inattesa a $FilePath"
    }

    $results = Invoke-WouMaintenanceQueue -ActionIds @('RunSfcScan', 'RunDismRestoreHealth') -Confirmed
    Assert-Equal 2 $results.Count "entrambe le azioni devono produrre un risultato"
    Assert-Equal 'DISM' $Script:ExecutionOrder[0] "DISM deve essere invocato per primo (dipendenza)"
    Assert-True ($Script:ExecutionOrder -contains 'SFC') "SFC deve comunque essere invocato dopo"
    $sfcResult = $results | Where-Object { $_.ActionId -eq 'RunSfcScan' }
    Assert-Equal 'Success' $sfcResult.Status "SFC mockato con esito pulito deve risultare Success"
}

# ═════════════════════════════════════════════════════════════════════════════
# T04 - CHKDSK: scan pulito, poi scan con problemi
# ═════════════════════════════════════════════════════════════════════════════
Invoke-Test "T04 - CHKDSK: scan pulito produce Verified, scan con problemi produce Unresolved (mai un falso Success)" {
    Set-Item -Path Function:Invoke-WouNativeToolProcess -Value {
        param([string]$FilePath, [string[]]$ArgumentList)
        if ($FilePath -eq 'chkdsk.exe') {
            return [PSCustomObject]@{ Output = "Windows has scanned the file system and found no problems."; ExitCode = 0 }
        }
        throw "chiamata inattesa a $FilePath"
    }
    $resultClean = Invoke-WouMaintenanceActionExecution -ActionId 'RunChkdskScan'
    Assert-Equal 'Success' $resultClean.Status "nessun problema deve produrre Success"
    Assert-Equal 'Verified' $resultClean.VerificationStatus "nessun problema deve produrre Verified"

    Set-Item -Path Function:Invoke-WouNativeToolProcess -Value {
        param([string]$FilePath, [string[]]$ArgumentList)
        if ($FilePath -eq 'chkdsk.exe') {
            return [PSCustomObject]@{ Output = "Windows has scanned the file system and found problems."; ExitCode = 0 }
        }
        throw "chiamata inattesa a $FilePath"
    }
    $resultProblem = Invoke-WouMaintenanceActionExecution -ActionId 'RunChkdskScan'
    Assert-Equal 'Unresolved' $resultProblem.VerificationStatus "problemi rilevati devono produrre Unresolved, mai Verified"
}

# ═════════════════════════════════════════════════════════════════════════════
# T05 - Pending/Reboot: ScheduleChkdskRepair confermata (fsutil mockato)
# ═════════════════════════════════════════════════════════════════════════════
Invoke-Test "T05 - Pending/Reboot: ScheduleChkdskRepair confermata produce PendingReboot reale (mai un riavvio eseguito)" {
    Set-Item -Path Function:Invoke-WouNativeToolProcess -Value {
        param([string]$FilePath, [string[]]$ArgumentList)
        if ($FilePath -eq 'fsutil.exe') {
            return [PSCustomObject]@{ Output = "Il volume e' stato marcato come dirty."; ExitCode = 0 }
        }
        throw "chiamata inattesa a $FilePath"
    }

    $resultNoConfirm = Invoke-WouMaintenanceActionExecution -ActionId 'ScheduleChkdskRepair'
    Assert-Equal 'Skipped' $resultNoConfirm.Status "senza -Confirmed, deve essere Skipped, MAI eseguita"

    $resultConfirmed = Invoke-WouMaintenanceActionExecution -ActionId 'ScheduleChkdskRepair' -Confirmed
    Assert-Equal 'PendingReboot' $resultConfirmed.Status "con -Confirmed e fsutil mockato con successo, deve essere PendingReboot"
    Assert-Equal $true $resultConfirmed.RebootRequired "deve dichiarare RebootRequired=true"
    Assert-True ($resultConfirmed.OutputSummary -match 'Nessun riavvio eseguito') "deve dichiarare esplicitamente che nessun riavvio e' stato eseguito"

    # Pending memorizzato nello store per il resume successivo.
    $dir = Join-Path ([System.IO.Path]::GetTempPath()) ("winopt_maint_pending_" + [guid]::NewGuid().ToString('N'))
    try {
        $pending = New-WouPendingAction -ActionId 'ScheduleChkdskRepair' -FindingId 'FilesystemErrorsDetected' -RecommendationId 'RunChkdskScan' `
            -Reason 'bit dirty confermato dal test' -RequiresReboot $true -VerifyAfterReboot $true
        Add-WouPendingAction -Root $dir -PendingAction $pending | Out-Null
        $stored = @(Get-WouPendingActions -Root $dir)
        Assert-Equal 1 $stored.Count "la PendingAction deve essere memorizzata per il resume dopo il riavvio"
    } finally {
        Remove-Item -LiteralPath $dir -Recurse -Force -ErrorAction SilentlyContinue
    }
}

# ═════════════════════════════════════════════════════════════════════════════
# T06 - failure isolation queue: un tool che lancia non blocca gli altri
# ═════════════════════════════════════════════════════════════════════════════
Invoke-Test "T06 - failure isolation queue: un boundary che lancia un'eccezione reale non impedisce alle altre azioni di essere valutate" {
    Set-Item -Path Function:Invoke-WouNativeToolProcess -Value {
        param([string]$FilePath, [string[]]$ArgumentList)
        if ($FilePath -eq 'sfc.exe') { throw "guasto iniettato deterministicamente nel boundary sfc.exe" }
        if ($FilePath -eq 'DISM.exe') { return [PSCustomObject]@{ Output = "No component store corruption detected."; ExitCode = 0 } }
        throw "chiamata inattesa a $FilePath"
    }

    $results = Invoke-WouMaintenanceQueue -ActionIds @('RunDismScanHealth', 'RunSfcScan') -Confirmed
    Assert-Equal 2 $results.Count "entrambe le azioni devono comunque produrre un risultato"

    $sfcResult = $results | Where-Object { $_.ActionId -eq 'RunSfcScan' }
    Assert-Equal 'Failed' $sfcResult.Status "l'azione con l'eccezione iniettata deve essere Failed"
    Assert-True ($sfcResult.ErrorMessage -match 'guasto iniettato') "deve riportare la causa reale"

    $dismResult = $results | Where-Object { $_.ActionId -eq 'RunDismScanHealth' }
    Assert-Equal 'Success' $dismResult.Status "l'altra azione deve comunque riuscire regolarmente, mai bloccata dal guasto della precedente"
}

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
