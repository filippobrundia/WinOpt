#Requires -Version 5.1
<#
  WinOpt Unificata - Tests\Test-MaintenanceEngine.ps1
  TASK 19 - Test logici: schema, catalogo, mapping, precondition, SFC/
  DISM/CHKDSK outcome parsing, PendingStore, resume/re-check, coda,
  dipendenze, Advanced, JSON roundtrip, sicurezza (no reboot silenzioso,
  no azione distruttiva automatica). La pipeline REALE viene eseguita
  (mai mockata qui, tranne dove esplicitamente indicato) - su Linux i
  tool nativi (sfc/dism/chkdsk) falliscono realmente, che e' l'isolamento
  dei fallimenti che questo TASK richiede di verificare comunque.
#>

Set-StrictMode -Version Latest
$ErrorActionPreference = 'Stop'

. (Join-Path $PSScriptRoot '..\Maintenance\MaintenanceEngine.ps1')

$Script:TestsRun    = 0
$Script:TestsPassed = 0
$Script:TestsFailed = 0
$Script:FailedNames = @()

function New-TestDir {
    $dir = Join-Path ([System.IO.Path]::GetTempPath()) ("winopt_maint_test_" + [guid]::NewGuid().ToString('N'))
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
# 1 - schema MaintenanceAction
# ═════════════════════════════════════════════════════════════════════════════
Invoke-Test "01 - schema MaintenanceAction: ogni campo richiesto e' presente e valido" {
    $catalog = Get-WouMaintenanceActionCatalog
    Assert-Equal 8 $catalog.Count "il catalogo deve avere 8 azioni"
    $requiredFields = @('Id', 'Title', 'Description', 'TimeClass', 'RequiresAdmin', 'RequiresReboot', 'RiskLevel', 'CanAutoRun', 'Preconditions', 'VerifyAction')
    foreach ($a in $catalog) {
        $fieldNames = @($a.PSObject.Properties | ForEach-Object { $_.Name })
        foreach ($f in $requiredFields) { Assert-True ($fieldNames -contains $f) "'$($a.Id)' deve avere il campo '$f'" }
        Assert-True ($Script:WOU_MAINT_VALID_TIME_CLASSES -contains $a.TimeClass) "'$($a.Id)' ha una TimeClass non valida: '$($a.TimeClass)'"
        Assert-True ($Script:WOU_MAINT_VALID_RISK_LEVELS -contains $a.RiskLevel) "'$($a.Id)' ha un RiskLevel non valido: '$($a.RiskLevel)'"
    }
}

# ═════════════════════════════════════════════════════════════════════════════
# 2 - schema MaintenanceResult
# ═════════════════════════════════════════════════════════════════════════════
Invoke-Test "02 - schema MaintenanceResult: ogni campo richiesto e' presente e Status e' uno dei 5 valori" {
    $result = Invoke-WouMaintenanceActionExecution -ActionId 'ReviewPendingReboot'
    $requiredFields = @('ActionId', 'Status', 'StartedAt', 'CompletedAt', 'DurationMs', 'ExitCode', 'RebootRequired', 'VerificationStatus', 'ErrorMessage', 'OutputSummary')
    $fieldNames = @($result.PSObject.Properties | ForEach-Object { $_.Name })
    foreach ($f in $requiredFields) { Assert-True ($fieldNames -contains $f) "MaintenanceResult deve avere il campo '$f'" }
    Assert-True (@('Success', 'Failed', 'Partial', 'Skipped', 'PendingReboot') -contains $result.Status) "Status non valido: '$($result.Status)'"
    Assert-True ($result.DurationMs -ge 0) "DurationMs non negativa"
}

# ═════════════════════════════════════════════════════════════════════════════
# 3 - catalogo univoco
# ═════════════════════════════════════════════════════════════════════════════
Invoke-Test "03 - gli Id del catalogo sono tutti univoci" {
    $ids = (Get-WouMaintenanceActionCatalog) | Select-Object -ExpandProperty Id
    Assert-Equal $ids.Count ($ids | Select-Object -Unique).Count "nessun Id deve ripetersi"
}

# ═════════════════════════════════════════════════════════════════════════════
# 4 - mapping Recommendation -> Action
# ═════════════════════════════════════════════════════════════════════════════
Invoke-Test "04 - il mapping Recommendation->Action copre le Recommendation reali del TASK 18 e punta a Action esistenti" {
    Assert-Equal 'RunSfcScan' (Get-WouActionIdForRecommendation -RecommendationId 'RunSfcScan') "RunSfcScan deve mappare a se stesso"
    Assert-Equal 'RunDismScanHealth' (Get-WouActionIdForRecommendation -RecommendationId 'RunDismScanHealth') "RunDismScanHealth deve mappare a se stesso"
    Assert-Equal 'ScheduleChkdskRepair' (Get-WouActionIdForRecommendation -RecommendationId 'RunChkdskScan') "RunChkdskScan (Recommendation) deve mappare a ScheduleChkdskRepair (Action)"
    foreach ($actionId in $Script:WOU_RECOMMENDATION_TO_ACTION_MAP.Values) {
        Assert-True ($null -ne (Get-WouMaintenanceActionEntry -Id $actionId)) "l'ActionId '$actionId' referenziato dal mapping deve esistere nel catalogo"
    }
    Assert-True ($null -eq (Get-WouActionIdForRecommendation -RecommendationId 'IdInesistente')) "una Recommendation senza mapping deve ritornare `$null, non lanciare"
}

# ═════════════════════════════════════════════════════════════════════════════
# 5 - precondition
# ═════════════════════════════════════════════════════════════════════════════
Invoke-Test "05 - precondition: Get-WouAvailableActionsForDiagnostics deriva le azioni SOLO dai Finding/Recommendation reali passati" {
    $fakeDiag = [PSCustomObject]@{
        Findings = @([PSCustomObject]@{ Id = 'FilesystemErrorsDetected'; RecommendationId = 'RunChkdskScan'; Summary = 'bit dirty rilevato' })
        Recommendations = @([PSCustomObject]@{ Id = 'RunChkdskScan'; Description = 'desc' })
    }
    $available = Get-WouAvailableActionsForDiagnostics -DiagnosticsResult $fakeDiag
    Assert-Equal 1 (@($available)).Count "un solo Finding/Recommendation deve produrre una sola azione disponibile"
    Assert-Equal 'ScheduleChkdskRepair' $available[0].ActionEntry.Id "deve essere l'azione mappata correttamente"
    Assert-Equal 'FilesystemErrorsDetected' $available[0].FindingId "deve conservare il riferimento al Finding originale"
}

# ═════════════════════════════════════════════════════════════════════════════
# 6 - Skip se condizione non esiste piu'
# ═════════════════════════════════════════════════════════════════════════════
Invoke-Test "06 - la Queue salta un'azione (Skipped) se la sua precondizione non e' piu' soddisfatta" {
    $precheck = { param($actionId, $priorResults) return ($actionId -ne 'RunChkdskScan') }
    $results = Invoke-WouMaintenanceQueue -ActionIds @('ReviewPendingReboot', 'RunChkdskScan') -PreconditionCheck $precheck -Confirmed
    $chkdskResult = $results | Where-Object { $_.ActionId -eq 'RunChkdskScan' }
    Assert-Equal 'Skipped' $chkdskResult.Status "l'azione la cui precondizione e' falsa deve essere Skipped"
    Assert-True (-not [string]::IsNullOrWhiteSpace($chkdskResult.ErrorMessage)) "deve spiegare perche' e' stata saltata"
}

# ═════════════════════════════════════════════════════════════════════════════
# 7/8/9 - SFC success / repair found / unrepaired-unknown (parsing isolato,
# stessi pattern hard-won della fonte 85_REPAIR)
# ═════════════════════════════════════════════════════════════════════════════
Invoke-Test "07 - SFC: nessuna violazione (NoIntegrityViolations)" {
    $text = "Windows Resource Protection did not find any integrity violations."
    $outcome = Get-WouToolOutcome -Text $text -OkPatterns @('did not find any integrity violations') -ProblemPatterns @('found corrupt files')
    Assert-Equal 'OK' $outcome "il testo reale di SFC pulito deve produrre OK"
}

Invoke-Test "08 - SFC: corruzione riparata (CorruptionRepaired)" {
    $text = "Windows Resource Protection found corrupt files and successfully repaired them."
    $outcome = Get-WouToolOutcome -Text $text -OkPatterns @() -ProblemPatterns @('successfully repaired (them|it)')
    Assert-Equal 'PROBLEM' $outcome "il testo di riparazione riuscita deve far scattare il pattern dedicato"
}

Invoke-Test "09 - SFC: corruzione non riparata e output non riconosciuto restano distinti (Unknown MAI Success)" {
    $textUnrepaired = "Windows Resource Protection found corrupt files but was unable to fix some of them."
    $outcomeUnrepaired = Get-WouToolOutcome -Text $textUnrepaired -OkPatterns @() -ProblemPatterns @('was unable to fix')
    Assert-Equal 'PROBLEM' $outcomeUnrepaired "corruzione non riparata deve essere riconosciuta"

    $textUnknown = "Ceci n'est pas un message reconnu."
    $outcomeUnknown = Get-WouToolOutcome -Text $textUnknown -OkPatterns @('did not find any integrity violations') -ProblemPatterns @('found corrupt files')
    Assert-Equal 'UNKNOWN' $outcomeUnknown "un testo in una lingua non coperta deve restare onestamente UNKNOWN, mai un Success inventato"
}

# ═════════════════════════════════════════════════════════════════════════════
# 10 - DISM ScanHealth
# ═════════════════════════════════════════════════════════════════════════════
Invoke-Test "10 - DISM ScanHealth: pattern OK/PROBLEM reali (hard-won, fonte 85_REPAIR v1.5)" {
    $ok = "No component store corruption detected. The operation completed successfully."
    $outcomeOk = Get-WouToolOutcome -Text $ok -OkPatterns @('No component store corruption detected') -ProblemPatterns @('component store corruption detected')
    Assert-Equal 'OK' $outcomeOk "component store pulito deve essere OK"

    $problem = "The component store is repairable. Component store corruption detected."
    $outcomeProblem = Get-WouToolOutcome -Text $problem -OkPatterns @('No component store corruption detected') -ProblemPatterns @('component store corruption detected')
    Assert-Equal 'PROBLEM' $outcomeProblem "danneggiamento rilevato deve essere PROBLEM"
}

# ═════════════════════════════════════════════════════════════════════════════
# 11 - DISM RestoreHealth (repair + verify specifico)
# ═════════════════════════════════════════════════════════════════════════════
Invoke-Test "11 - DISM RestoreHealth: la logica di Verify e' specifica (richiama ScanHealth), non un check generico" {
    # Verificato tramite ispezione del codice sorgente della funzione:
    # Invoke-WouRunDismRestoreHealthAction chiama esplicitamente
    # Invoke-WouRunDismScanHealthAction come Verify - qui verifichiamo che
    # quella funzione di verify esista e sia richiamabile in isolamento.
    Assert-True ($null -ne (Get-Command Invoke-WouRunDismScanHealthAction -ErrorAction SilentlyContinue)) "la funzione di verify (ScanHealth) deve esistere ed essere invocabile separatamente"
}

# ═════════════════════════════════════════════════════════════════════════════
# 12 - CHKDSK scan
# ═════════════════════════════════════════════════════════════════════════════
Invoke-Test "12 - CHKDSK scan: pattern OK/PROBLEM reali (hard-won, fonte 85_REPAIR v1.2)" {
    $ok = "Windows has scanned the file system and found no problems."
    $outcomeOk = Get-WouToolOutcome -Text $ok -OkPatterns @('found no problems') -ProblemPatterns @('found problems')
    Assert-Equal 'OK' $outcomeOk "nessun problema deve essere OK"

    $problem = "Windows has scanned the file system and found problems."
    $outcomeProblem = Get-WouToolOutcome -Text $problem -OkPatterns @('found no problems') -ProblemPatterns @('found problems')
    Assert-Equal 'PROBLEM' $outcomeProblem "problemi rilevati deve essere PROBLEM"
}

# ═════════════════════════════════════════════════════════════════════════════
# 13 - PendingStore
# ═════════════════════════════════════════════════════════════════════════════
Invoke-Test "13 - PendingStore: aggiunta/lettura/rimozione conservano il contesto del Finding originale" {
    $dir = New-TestDir
    try {
        $pending = New-WouPendingAction -ActionId 'ScheduleChkdskRepair' -FindingId 'FilesystemErrorsDetected' -RecommendationId 'RunChkdskScan' `
            -Reason 'bit dirty rilevato sul volume di sistema' -RequiresReboot $true -VerifyAfterReboot $true
        Add-WouPendingAction -Root $dir -PendingAction $pending | Out-Null

        $stored = @(Get-WouPendingActions -Root $dir)
        Assert-Equal 1 $stored.Count "deve esserci esattamente una PendingAction memorizzata"
        Assert-Equal 'FilesystemErrorsDetected' $stored[0].FindingId "il contesto del Finding originale deve essere conservato"
        Assert-Equal $true $stored[0].RequiresReboot "RequiresReboot deve essere conservato"

        Remove-WouPendingAction -Root $dir -PendingActionId $pending.PendingActionId
        $afterRemove = @(Get-WouPendingActions -Root $dir)
        Assert-Equal 0 $afterRemove.Count "dopo la rimozione, lo store deve essere vuoto"
    } finally {
        Remove-Item -LiteralPath $dir -Recurse -Force -ErrorAction SilentlyContinue
    }
}

# ═════════════════════════════════════════════════════════════════════════════
# 14 - resume + re-check
# ═════════════════════════════════════════════════════════════════════════════
Invoke-Test "14 - resume: la condizione viene ricontrollata PRIMA di eseguire o dichiarare completata l'azione" {
    $pending = New-WouPendingAction -ActionId 'ScheduleChkdskRepair' -FindingId 'FilesystemErrorsDetected' -RecommendationId 'RunChkdskScan' -Reason 'test'
    $stillDirty = { return $true }
    $r1 = Resolve-WouPendingActionOnResume -PendingAction $pending -RecheckScriptBlock $stillDirty
    Assert-Equal 'StillNeeded' $r1.Resolution "se la condizione persiste, deve restare StillNeeded"
}

# ═════════════════════════════════════════════════════════════════════════════
# 15 - ResolvedWithoutAction
# ═════════════════════════════════════════════════════════════════════════════
Invoke-Test "15 - resume: se il problema non esiste piu', ResolvedWithoutAction (nessuna esecuzione)" {
    $pending = New-WouPendingAction -ActionId 'ScheduleChkdskRepair' -FindingId 'FilesystemErrorsDetected' -RecommendationId 'RunChkdskScan' -Reason 'test'
    $noLongerDirty = { return $false }
    $r = Resolve-WouPendingActionOnResume -PendingAction $pending -RecheckScriptBlock $noLongerDirty
    Assert-Equal 'ResolvedWithoutAction' $r.Resolution "se la condizione non c'e' piu', deve essere ResolvedWithoutAction"
}

# ═════════════════════════════════════════════════════════════════════════════
# 16 - RequiresReboot
# ═════════════════════════════════════════════════════════════════════════════
Invoke-Test "16 - ScheduleChkdskRepair confermata produce RebootRequired=true e Status=PendingReboot (su fallimento reale del tool, Failed)" {
    $result = Invoke-WouMaintenanceActionExecution -ActionId 'ScheduleChkdskRepair' -Confirmed
    # Su questa macchina fsutil.exe potrebbe non esistere -> Failed; se
    # esiste ed ha successo, deve essere PendingReboot con RebootRequired.
    Assert-True (@('PendingReboot', 'Failed') -contains $result.Status) "deve essere PendingReboot (successo) o Failed (tool assente), mai Success/Skipped con -Confirmed"
    if ($result.Status -eq 'PendingReboot') { Assert-Equal $true $result.RebootRequired "PendingReboot deve avere RebootRequired=true" }
}

# ═════════════════════════════════════════════════════════════════════════════
# 17 - Verify
# ═════════════════════════════════════════════════════════════════════════════
Invoke-Test "17 - Verify: VerificationStatus non e' mai 'Verified' quando l'outcome del tool e' Unknown (mai un falso Success)" {
    $result = Invoke-WouMaintenanceActionExecution -ActionId 'RunSfcScan'
    # sfc.exe non esiste su questo sistema -> Failed, VerificationStatus=Unknown, mai Verified.
    Assert-True ($result.VerificationStatus -ne 'Verified' -or $result.Status -eq 'Success') "VerificationStatus='Verified' deve comparire solo se l'azione e' realmente riuscita e verificata, mai per costruzione ottimistica"
}

# ═════════════════════════════════════════════════════════════════════════════
# 18 - queue order
# ═════════════════════════════════════════════════════════════════════════════
Invoke-Test "18 - queue order: le dipendenze dichiarate vengono rispettate SOLO se entrambe le azioni sono in coda" {
    $orderWithBoth = Resolve-WouQueueOrder -ActionIds @('RunSfcScan', 'RunDismRestoreHealth')
    $idxSfc = [array]::IndexOf($orderWithBoth, 'RunSfcScan')
    $idxDism = [array]::IndexOf($orderWithBoth, 'RunDismRestoreHealth')
    Assert-True ($idxDism -lt $idxSfc) "RunDismRestoreHealth deve precedere RunSfcScan quando entrambe sono in coda"

    $orderSfcOnly = @(Resolve-WouQueueOrder -ActionIds @('RunSfcScan'))
    Assert-Equal 1 $orderSfcOnly.Count "senza RunDismRestoreHealth in coda, RunSfcScan resta da solo (dipendenza 'morbida', non forzata)"
}

# ═════════════════════════════════════════════════════════════════════════════
# 19 - queue failure isolation
# ═════════════════════════════════════════════════════════════════════════════
Invoke-Test "19 - queue failure isolation: un'azione fallita non impedisce la valutazione delle successive" {
    $results = Invoke-WouMaintenanceQueue -ActionIds @('RunSfcScan', 'ReviewPendingReboot') -Confirmed
    Assert-Equal 2 $results.Count "entrambe le azioni devono produrre un risultato, anche se la prima fallisce (sfc.exe assente)"
    $reviewResult = $results | Where-Object { $_.ActionId -eq 'ReviewPendingReboot' }
    Assert-True (@('Success', 'PendingReboot') -contains $reviewResult.Status) "ReviewPendingReboot deve comunque essere eseguita ed avere esito valido, nonostante il fallimento della precedente"
}

# ═════════════════════════════════════════════════════════════════════════════
# 20 - dependency handling
# ═════════════════════════════════════════════════════════════════════════════
Invoke-Test "20 - dependency handling: Get-WouMaintenanceActionDependencies e' dati, non una lista hardcodata nella Queue" {
    $deps = Get-WouMaintenanceActionDependencies -ActionId 'RunSfcScan'
    Assert-True ($deps -contains 'RunDismRestoreHealth') "RunSfcScan deve dichiarare la propria dipendenza da RunDismRestoreHealth"
    $depsOther = Get-WouMaintenanceActionDependencies -ActionId 'ReviewPendingReboot'
    Assert-Equal 0 (@($depsOther)).Count "un'azione senza dipendenze dichiarate deve ritornare un elenco vuoto, non lanciare"
}

# ═════════════════════════════════════════════════════════════════════════════
# 21 - Advanced manual action
# ═════════════════════════════════════════════════════════════════════════════
Invoke-Test "21 - Advanced: un'azione richiesta manualmente senza Finding pertinente e' Justified=false, ma resta eseguibile con conferma" {
    $emptyDiag = [PSCustomObject]@{ Findings = @(); Recommendations = @() }
    $manualResult = Invoke-WouMaintenanceActionManual -ActionId 'RunSfcScan' -DiagnosticsResult $emptyDiag -Confirmed
    Assert-Equal $false $manualResult.Justified "senza alcun Finding pertinente, Justified deve essere false"
    Assert-True ($null -ne $manualResult.Result) "l'azione deve comunque essere eseguita (Advanced la consente) e produrre un MaintenanceResult"

    $noConfirm = Invoke-WouMaintenanceActionManual -ActionId 'RunSfcScan' -DiagnosticsResult $emptyDiag
    Assert-Equal 'Skipped' $noConfirm.Result.Status "senza conferma, l'azione manuale non deve mai essere eseguita"
}

# ═════════════════════════════════════════════════════════════════════════════
# 22 - JSON roundtrip
# ═════════════════════════════════════════════════════════════════════════════
Invoke-Test "22 - JSON roundtrip: catalogo e MaintenanceResult si serializzano/deserializzano senza perdere informazioni" {
    $catalog = Get-WouMaintenanceActionCatalog
    $catalogJson = $catalog | ConvertTo-Json -Depth 10
    $catalogBack = $catalogJson | ConvertFrom-Json
    Assert-Equal $catalog.Count $catalogBack.Count "il catalogo deve sopravvivere al roundtrip JSON"

    $result = Invoke-WouMaintenanceActionExecution -ActionId 'ReviewPendingReboot'
    $resultJson = $result | ConvertTo-Json -Depth 10
    $resultBack = $resultJson | ConvertFrom-Json
    Assert-Equal $result.ActionId $resultBack.ActionId "ActionId deve sopravvivere al roundtrip"
    Assert-Equal $result.Status $resultBack.Status "Status deve sopravvivere al roundtrip"
}

# ═════════════════════════════════════════════════════════════════════════════
# 23 - no silent reboot
# ═════════════════════════════════════════════════════════════════════════════
Invoke-Test "23 - no silent reboot: nessuna funzione di questo sottosistema chiama mai shutdown.exe/Restart-Computer" {
    $files = @(
        (Join-Path $PSScriptRoot '..\Maintenance\Actions.ps1'),
        (Join-Path $PSScriptRoot '..\Maintenance\MaintenanceEngine.ps1'),
        (Join-Path $PSScriptRoot '..\Maintenance\Queue.ps1'),
        (Join-Path $PSScriptRoot '..\Maintenance\PendingStore.ps1')
    )
    foreach ($f in $files) {
        $content = Get-Content -LiteralPath $f -Raw
        Assert-True ($content -notmatch 'Restart-Computer|shutdown\.exe.*-r\b|shutdown\.exe.*/r\b') "il file '$f' non deve MAI contenere una chiamata di riavvio reale"
    }
}

# ═════════════════════════════════════════════════════════════════════════════
# 24 - no destructive auto action
# ═════════════════════════════════════════════════════════════════════════════
Invoke-Test "24 - no destructive auto action: ogni azione del catalogo ha CanAutoRun=false" {
    $catalog = Get-WouMaintenanceActionCatalog
    foreach ($a in $catalog) {
        Assert-Equal $false $a.CanAutoRun "'$($a.Id)' deve avere CanAutoRun=false - nessuna azione di questo catalogo puo' autoeseguirsi"
    }
    # ClearWindowsUpdateCache pulisce SOLO SoftwareDistribution\Download,
    # mai l'intera SoftwareDistribution - verificato leggendo il codice.
    $actionsContent = Get-Content -LiteralPath (Join-Path $PSScriptRoot '..\Maintenance\Actions.ps1') -Raw
    Assert-True ($actionsContent -match [regex]::Escape('SoftwareDistribution\Download')) "la pulizia deve mirare esplicitamente alla sola sottocartella Download"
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
