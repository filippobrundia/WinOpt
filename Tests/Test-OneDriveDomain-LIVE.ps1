#Requires -Version 5.1
<#
  WinOpt Unificata - Tests\Test-OneDriveDomain-LIVE.ps1
  TASK 21B-E - Test manuale dedicato al dominio OneDrive.

  Usa ESCLUSIVAMENTE il backend reale (Domains\OneDriveDomain.ps1) - mai
  un comando scritto a mano qui, cosi' questo LIVE valida esattamente il
  percorso che GUI/CLI eseguirebbero.

  ═══════════════════════════════════════════════════════════════════════
  NON assume alcuno stato iniziale: legge lo stato REALE prima di fare
  qualunque cosa. NON tocca MAI file utente/sincronizzati. NON disinstalla
  MAI OneDrive. NON termina MAI forzatamente il processo (nessun kill in
  questo script - solo la lettura di Test-WouOneDriveProcessRunning e,
  SOLO su conferma esplicita separata, lo shutdown SUPPORTATO /shutdown).
  ═══════════════════════════════════════════════════════════════════════

  Ciclo eseguito: [stato iniziale reale] -> OFF -> Verify (rilettura) ->
  ON (ripristino) -> Verify -> confronto con lo stato iniziale.
#>

Set-StrictMode -Version Latest
$ErrorActionPreference = 'Stop'

. (Join-Path $PSScriptRoot '..\Core\StateStore.ps1')
. (Join-Path $PSScriptRoot '..\Core\AdoptionStore.ps1')
. (Join-Path $PSScriptRoot '..\Core\RestoreEngine.ps1')
. (Join-Path $PSScriptRoot '..\Core\VerifyEngine.ps1')
. (Join-Path $PSScriptRoot '..\Core\PolicyEngine.ps1')
. (Join-Path $PSScriptRoot '..\Core\PlanExecutor.ps1')
. (Join-Path $PSScriptRoot '..\Core\DomainAdoptionWorkflow.ps1')
. (Join-Path $PSScriptRoot '..\Domains\OneDriveDomain.ps1')

function Write-WouSectionHeader {
    param([string]$Text)
    Write-Host ""
    Write-Host ("=" * 74) -ForegroundColor DarkGray
    Write-Host $Text -ForegroundColor Yellow
    Write-Host ("=" * 74) -ForegroundColor DarkGray
}

function Test-WouIsElevated {
    try {
        $id = [Security.Principal.WindowsIdentity]::GetCurrent()
        $p  = New-Object Security.Principal.WindowsPrincipal($id)
        return $p.IsInRole([Security.Principal.WindowsBuiltInRole]::Administrator)
    } catch { return $false }
}

# ─────────────────────────────────────────────────────────────────────────────
Write-WouSectionHeader "WinOpt Unificata - OneDrive (TASK 21B-E) - modalita' LIVE"

if (-not (Test-WouIsElevated)) {
    Write-Host "ATTENZIONE: sessione non elevata - la policy HKLM e la gestione dei servizi richiedono privilegi di amministratore." -ForegroundColor Yellow
}

# ─────────────────────────────────────────────────────────────────────────────
# 1. Stato iniziale REALE (qualunque esso sia)
# ─────────────────────────────────────────────────────────────────────────────
Write-WouSectionHeader "STATO INIZIALE REALE"
$initialStatus = Get-WouOneDriveStatus
foreach ($p in $initialStatus.Properties) {
    Write-Host ("  $($p.Name): Status=$($p.Status) Value=$($p.Value)")
}
Write-Host ("OverallOff (secondo la policy): $($initialStatus.OverallOff)")
Write-Host ("OneDrive.exe in esecuzione: $($initialStatus.ProcessRunning)") -ForegroundColor $(if ($initialStatus.ProcessRunning) { 'Yellow' } else { 'Gray' })

$dir = Join-Path $PSScriptRoot '..\State\Data'
$statePath = Join-Path $dir 'winopt.state.json'

Write-WouSectionHeader "COSA VERRA' MODIFICATO"
Write-Host "Verranno toccati SOLO: policy HKLM DisableFileSyncNGSC, StartType dei servizi OneSyncSvc/FileSyncHelper (se presenti), stato Enabled/Disabled del task di aggiornamento OneDrive."
Write-Host "NESSUN file sincronizzato, NESSUNA disinstallazione, NESSUN kill del processo."
Write-Host "Lo stato ORIGINALE (qualunque esso sia) verra' ripristinato automaticamente a fine test."

if ($initialStatus.ProcessRunning) {
    Write-Host ""
    Write-Host "OneDrive.exe risulta in esecuzione." -ForegroundColor Yellow
    Write-Host "Digita SI per tentare uno shutdown SUPPORTATO (OneDrive.exe /shutdown, switch ufficiale Microsoft) prima di procedere, oppure premi Invio per continuare senza."
    $shutdownChoice = Read-Host "Tentare lo shutdown supportato? (SI/[Invio])"
    if ($shutdownChoice -eq 'SI') {
        $shutdownResult = Stop-WouOneDriveProcessGracefully
        if ($shutdownResult.Success) { Write-Host "Shutdown richiesto." -ForegroundColor Green }
        else { Write-Host "Shutdown non riuscito: $($shutdownResult.Reason)" -ForegroundColor Red }
    }
}

Write-WouSectionHeader "CONFERMA RICHIESTA"
Write-Host "Digita esattamente SCRIVI LIVE per procedere con OFF -> Verify -> ON -> Verify."
if ((Read-Host "Conferma") -ne 'SCRIVI LIVE') {
    Write-Host "Conferma non ricevuta - nessuna modifica effettuata. Uscita." -ForegroundColor Yellow
    exit 0
}

# ─────────────────────────────────────────────────────────────────────────────
# 2. OFF
# ─────────────────────────────────────────────────────────────────────────────
Write-WouSectionHeader "FASE 1: OFF (Invoke-WouOneDriveApply)"
$applyResult = Invoke-WouOneDriveApply -StatePath $statePath -AdoptionRoot $dir
Write-Host ("Phase=$($applyResult.Phase)  Result=$($applyResult.Result)  PlanOutcome=$($applyResult.PlanOutcome)")
foreach ($row in $applyResult.Rows) {
    Write-Host ("  $($row.Property): $($row.ExecutionOutcome)  ($($row.PreviousValue) -> $($row.TargetValue))")
}

# ─────────────────────────────────────────────────────────────────────────────
# 3. Verify (rilettura reale)
# ─────────────────────────────────────────────────────────────────────────────
Write-WouSectionHeader "VERIFY DOPO OFF (rilettura reale)"
$afterOffStatus = Get-WouOneDriveStatus
foreach ($p in $afterOffStatus.Properties) { Write-Host ("  $($p.Name): Status=$($p.Status) Value=$($p.Value)") }
Write-Host ("OverallOff: $($afterOffStatus.OverallOff)") -ForegroundColor $(if ($afterOffStatus.OverallOff) { 'Green' } else { 'Red' })

# ─────────────────────────────────────────────────────────────────────────────
# 4. ON (ripristino)
# ─────────────────────────────────────────────────────────────────────────────
Write-WouSectionHeader "FASE 2: ON (Invoke-WouOneDriveRevert - ripristino allo stato REALE originale)"
$revertResult = Invoke-WouOneDriveRevert -StatePath $statePath -AdoptionRoot $dir
Write-Host ("Phase=$($revertResult.Phase)  Result=$($revertResult.Result)  PlanOutcome=$($revertResult.PlanOutcome)")
foreach ($row in $revertResult.Rows) {
    Write-Host ("  $($row.Property): $($row.ExecutionOutcome)  ($($row.PreviousValue) -> $($row.TargetValue))")
}

# ─────────────────────────────────────────────────────────────────────────────
# 5. Verify finale - confronto con lo stato iniziale
# ─────────────────────────────────────────────────────────────────────────────
Write-WouSectionHeader "VERIFY FINALE - confronto con lo stato iniziale"
$finalStatus = Get-WouOneDriveStatus
$allMatch = $true
foreach ($p in $finalStatus.Properties) {
    $initial = $initialStatus.Properties | Where-Object { $_.Name -eq $p.Name } | Select-Object -First 1
    $match = ($initial.Status -eq $p.Status) -and ("$($initial.Value)" -eq "$($p.Value)")
    if (-not $match) { $allMatch = $false }
    $color = if ($match) { 'Green' } else { 'Red' }
    Write-Host ("  $($p.Name): iniziale=[$($initial.Status)/$($initial.Value)]  finale=[$($p.Status)/$($p.Value)]  $(if ($match) { 'OK' } else { 'DIVERSO' })") -ForegroundColor $color
}

Write-WouSectionHeader "COMPLETATO"
Write-Host ("Ripristino allo stato iniziale confermato: $allMatch") -ForegroundColor $(if ($allMatch) { 'Green' } else { 'Red' })
if (-not $allMatch) {
    Write-Host "ATTENZIONE: almeno una proprieta' non e' tornata al valore iniziale - verificare manualmente." -ForegroundColor Red
}
