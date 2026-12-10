#Requires -Version 5.1
<#
  WinOpt Unificata - Tests\Test-Maintenance-Action-LIVE.ps1
  TASK 19 - Consente UNA SOLA azione di Maintenance reale. Mostra il
  comando, TimeClass/RiskLevel, richiede "SCRIVI LIVE", verifica il
  risultato.

  ═══════════════════════════════════════════════════════════════════════
  COMPORTAMENTO DI DEFAULT: NoActionRequired se nulla e' realmente necessario
  ═══════════════════════════════════════════════════════════════════════
  Per default (senza -Advanced), questo script esegue un Full Audit reale
  e propone SOLO le azioni realmente giustificate da un Finding. Se
  nessuna lo e' (es. la diagnosi segnala solo PendingReboot/EventLog Info,
  nessun SFC/DISM/CHKDSK realmente necessario), lo script si ferma con
  NoActionRequired - un risultato VALIDO e preferibile a forzare una
  manutenzione inutile solo per "testare qualcosa".

  Il flusso Advanced (parametro -Advanced) permette di scegliere
  MANUALMENTE una qualunque azione del catalogo anche senza Finding
  pertinente - ma mostra sempre "Nessuna anomalia diagnostica attuale
  richiede questa operazione" PRIMA della conferma, quando e' il caso
  (punto 12 del TASK).

  ═══════════════════════════════════════════════════════════════════════
  SICUREZZA
  ═══════════════════════════════════════════════════════════════════════
  Nessuna azione distruttiva automatica. Nessun riavvio mai eseguito da
  questo script (anche ScheduleChkdskRepair si limita a marcare il volume
  - il riavvio resta una scelta manuale dell'utente, sempre). DISM
  RestoreHealth e ScheduleChkdskRepair, essendo RiskLevel Medium/High,
  mostrano un avviso aggiuntivo prima della conferma.
#>

[CmdletBinding()]
param([switch]$Advanced)

Set-StrictMode -Version Latest
$ErrorActionPreference = 'Stop'

. (Join-Path $PSScriptRoot '..\Diagnostics\DiagnosticsEngine.ps1')
. (Join-Path $PSScriptRoot '..\Maintenance\MaintenanceEngine.ps1')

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

function Get-WouRepresentativeCommand {
    <# Solo a scopo informativo (mostrato PRIMA della conferma) - il
       comando reale viene sempre invocato tramite le funzioni interne,
       mai eseguito come stringa di shell. #>
    param([string]$ActionId)
    switch ($ActionId) {
        'RunSfcScan'              { return 'sfc.exe /scannow' }
        'RunDismScanHealth'       { return 'DISM.exe /Online /Cleanup-Image /ScanHealth' }
        'RunDismRestoreHealth'    { return 'DISM.exe /Online /Cleanup-Image /RestoreHealth' }
        'RunChkdskScan'           { return "chkdsk.exe $env:SystemDrive /scan" }
        'ScheduleChkdskRepair'    { return "fsutil.exe dirty set $env:SystemDrive" }
        'ReviewPendingReboot'     { return '(sola lettura di indicatori di registro nativi)' }
        'ClearWindowsUpdateCache' { return 'Stop-Service wuauserv,bits,... ; Remove-Item SoftwareDistribution\Download\* ; Start-Service ...' }
        'RepairWinRE'             { return 'reagentc.exe /enable' }
        default                   { return '(comando non disponibile)' }
    }
}

# ─────────────────────────────────────────────────────────────────────────────
Write-WouSectionHeader "WinOpt Unificata - Maintenance Action (TASK 19) - modalita' LIVE"

if (-not (Test-WouIsElevated)) {
    Write-Host "ATTENZIONE: sessione non elevata. Tutte le azioni di questo catalogo richiedono privilegi di amministratore." -ForegroundColor Yellow
}

Write-Host "Esecuzione Full Audit (Diagnostics, TASK 18) in corso per determinare cosa e' realmente necessario..."
$diag = Invoke-WouDiagnostics -Mode Full
$available = @(Get-WouAvailableActionsForDiagnostics -DiagnosticsResult $diag)

Write-WouSectionHeader "AZIONI GIUSTIFICATE DALLA DIAGNOSI REALE"
if ($available.Count -eq 0) {
    Write-Host "  Nessuna azione di Maintenance risulta necessaria in base alla diagnosi attuale." -ForegroundColor Green
} else {
    foreach ($a in $available) {
        Write-Host ("  [{0}] {1} - {2}" -f $a.ActionEntry.Id, $a.ActionEntry.Title, $a.Reason) -ForegroundColor Yellow
    }
}

if (-not $Advanced -and $available.Count -eq 0) {
    Write-WouSectionHeader "RISULTATO"
    Write-Host "NoActionRequired" -ForegroundColor Green
    Write-Host ""
    Write-Host "Nessuna azione e' stata eseguita - e' il comportamento corretto quando nessuna repair e' realmente necessaria."
    Write-Host "Per scegliere manualmente un'azione anche senza necessita' diagnosticata, rilancia con -Advanced."
    exit 0
}

# ─────────────────────────────────────────────────────────────────────────────
Write-WouSectionHeader "SELEZIONE AZIONE"
# BUG REALE TROVATO IN TEST (Windows PowerShell 5.1): un'istruzione
# if/else usata come ESPRESSIONE di assegnazione RI-ENUMERA il risultato
# del branch eseguito, anche quando quel branch e' gia' un "@(...)" -
# con un solo elemento, il risultato finale collassa a un oggetto
# scalare (PSCustomObject singolo, non un array) invece di restare
# System.Object[]. Verificato empiricamente: "$x = if(...){@(A)}else{@(B)}"
# puo' produrre uno scalare anche se A/B sono gia' avvolti in @() - serve
# avvolgere l'INTERA espressione if/else, non solo i singoli branch.
# PowerShell 7+ nasconde il sintomo con la sua proprieta' ".Count"
# universale (presente anche sugli oggetti scalari) - Windows PowerShell
# 5.1 non ce l'ha: "Impossibile trovare la proprieta' 'Count'".
$candidates = @(if ($Advanced) { @(Get-WouMaintenanceActionCatalog) } else { @($available | ForEach-Object { $_.ActionEntry }) })

$i = 0
foreach ($entry in $candidates) {
    $i++
    $isJustified = [bool]($available | Where-Object { $_.ActionEntry.Id -eq $entry.Id })
    $justifiedText = if ($isJustified) { '(giustificata dalla diagnosi)' } else { 'Nessuna anomalia diagnostica attuale richiede questa operazione.' }
    Write-Host ("  {0}. [{1}] {2} - {3}" -f $i, $entry.Id, $entry.Title, $justifiedText)
    Write-Host ("     TimeClass: {0}   RiskLevel: {1}   RequiresReboot: {2}" -f $entry.TimeClass, $entry.RiskLevel, $entry.RequiresReboot)
}
Write-Host ""
Write-Host "Digita il numero dell'azione da eseguire (una sola), oppure 'ESCI' per non eseguire nulla."
$choice = Read-Host "Scelta"
if ($choice -eq 'ESCI' -or [string]::IsNullOrWhiteSpace($choice)) {
    Write-Host "Nessuna azione richiesta. Uscita." -ForegroundColor Yellow
    exit 0
}
$choiceIndex = 0
if (-not [int]::TryParse($choice, [ref]$choiceIndex) -or $choiceIndex -lt 1 -or $choiceIndex -gt $candidates.Count) {
    Write-Host "Scelta non valida - nessuna azione eseguita." -ForegroundColor Red
    exit 1
}
$selected = $candidates[$choiceIndex - 1]
$selectedJustified = [bool]($available | Where-Object { $_.ActionEntry.Id -eq $selected.Id })

Write-WouSectionHeader "AZIONE SELEZIONATA"
Write-Host ("Id:              {0}" -f $selected.Id)
Write-Host ("Titolo:          {0}" -f $selected.Title)
Write-Host ("Descrizione:     {0}" -f $selected.Description)
Write-Host ("TimeClass:       {0}" -f $selected.TimeClass)
Write-Host ("RiskLevel:       {0}" -f $selected.RiskLevel)
Write-Host ("RequiresReboot:  {0}" -f $selected.RequiresReboot)
if (-not $selectedJustified) {
    Write-Host ""
    Write-Host "Nessuna anomalia diagnostica attuale richiede questa operazione." -ForegroundColor Yellow
}
if ($selected.RiskLevel -in @('Medium', 'High')) {
    Write-Host ""
    Write-Host ("ATTENZIONE: questa azione ha RiskLevel={0} - {1}" -f $selected.RiskLevel, $selected.Description) -ForegroundColor Magenta
}

Write-WouSectionHeader "COMANDO CHE VERRA' ESEGUITO"
Write-Host (Get-WouRepresentativeCommand -ActionId $selected.Id) -ForegroundColor White
Write-Host ""
Write-Host "Nessun riavvio verra' eseguito da questo script, in nessun caso."

Write-WouSectionHeader "CONFERMA RICHIESTA"
Write-Host "Digita esattamente SCRIVI LIVE per procedere con questa singola azione."
$confirmation = Read-Host "Conferma"
if ($confirmation -ne 'SCRIVI LIVE') {
    Write-Host "Conferma non ricevuta - nessuna azione eseguita. Uscita." -ForegroundColor Yellow
    exit 0
}

Write-WouSectionHeader "ESECUZIONE"
$manualResult = Invoke-WouMaintenanceActionManual -ActionId $selected.Id -DiagnosticsResult $diag -Confirmed
$result = $manualResult.Result

$color = switch ($result.Status) {
    'Success'       { 'Green' }
    'PendingReboot' { 'Yellow' }
    default         { 'Red' }
}
Write-Host ("Status: {0}" -f $result.Status) -ForegroundColor $color
Write-Host ("VerificationStatus: {0}" -f $result.VerificationStatus)
Write-Host ("DurationMs: {0}" -f $result.DurationMs)
if ($null -ne $result.ExitCode) { Write-Host ("ExitCode: {0}" -f $result.ExitCode) }
if ($result.OutputSummary) { Write-Host ("OutputSummary: {0}" -f $result.OutputSummary) }
if ($result.ErrorMessage) { Write-Host ("ErrorMessage: {0}" -f $result.ErrorMessage) -ForegroundColor Red }

Write-WouSectionHeader "COMPLETATO"
if ($result.Status -eq 'PendingReboot') {
    Write-Host "L'azione richiede un riavvio per completarsi - nessun riavvio e' stato eseguito da questo script."
    Write-Host "Riavvia quando preferisci ('Riavvia ora' / 'Riavvia dopo' restano una scelta manuale)."
} else {
    Write-Host "Nessun riavvio e' stato eseguito da questo script."
}
