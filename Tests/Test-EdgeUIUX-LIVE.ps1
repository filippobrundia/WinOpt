#Requires -Version 5.1
<#
  WinOpt Unificata - Tests\Test-EdgeUIUX-LIVE.ps1
  TASK 16 - Test manuale sul PC reale del preset Edge UIUX (23 proprieta'
  JSON reali, file Preferences), APPLY seguito da REVERT.

  ═══════════════════════════════════════════════════════════════════════
  ATTENZIONE - QUESTO SCRIPT MODIFICA IL FILE PREFERENCES DI EDGE
  ═══════════════════════════════════════════════════════════════════════
  Modifica SOLO chiavi JSON specifiche del profilo Edge "Default" -
  preserva ogni altra chiave del file (mai una sovrascrittura totale).

  GESTIONE "EDGE APERTO" (richiesta esplicita del TASK 16):
  Se Edge risulta in esecuzione, questo script:
    1. LO RILEVA (non scrive alla cieca).
    2. SPIEGA il rischio (l'autosave di Edge potrebbe sovrascrivere la
       nostra modifica pochi istanti dopo, silenziosamente).
    3. CHIEDE una conferma ESPLICITA E SEPARATA, testualmente diversa
       dalla conferma "SCRIVI LIVE" principale.
    4. Se non confermato, NON KILLA Edge e NON scrive - si ferma.
  Non chiude mai Edge automaticamente, in nessun caso.

  Cosa fa, in ordine:
    1. Verifica se Edge e' installato / se il profilo Default esiste.
    2. Rileva se Edge e' in esecuzione - se si', spiega e chiede conferma
       separata prima di proseguire.
    3. Mostra i valori CORRENTI delle 23 proprieta'.
    4. Mostra il diff atteso.
    5. Chiede conferma "SCRIVI LIVE" per l'APPLY.
    6. APPLY, verifica.
    7. Chiede conferma separata per REVERT.
    8. REVERT, verifica che sia tornato allo stato iniziale.
#>

[CmdletBinding()]
param(
    [string]$StatePath = (Join-Path $env:LOCALAPPDATA 'WinOpt\EdgeUIUX\winopt.state.json'),
    [string]$AdoptionRoot = (Join-Path $env:LOCALAPPDATA 'WinOpt\EdgeUIUX\Adoption')
)

Set-StrictMode -Version Latest
$ErrorActionPreference = 'Stop'

. (Join-Path $PSScriptRoot '..\Domains\EdgeUIUXDomain.ps1')

function Write-WouSectionHeader {
    param([string]$Text)
    Write-Host ""
    Write-Host ("=" * 74) -ForegroundColor DarkGray
    Write-Host $Text -ForegroundColor Yellow
    Write-Host ("=" * 74) -ForegroundColor DarkGray
}

function Show-WouCurrentValues {
    param([object[]]$Manifest, [scriptblock]$StructuredReader)
    foreach ($entry in $Manifest) {
        $r = & $StructuredReader $entry.Name
        $display = switch ($r.Status) {
            'Found'    { $r.Value }
            'NotFound' { '(assente)' }
            default    { "(errore: $($r.ErrorMessage))" }
        }
        Write-Host ("  {0,-36} = {1}" -f $entry.Name, $display)
    }
}

function Show-WouResultRows {
    param($Result)
    $color = if ($Result.PlanOutcome -eq 'Success') { 'Green' } else { 'Red' }
    Write-Host ("PlanOutcome: {0}" -f $Result.PlanOutcome) -ForegroundColor $color
    $okOutcomes = @('NoOp', 'Applied', 'Restored')
    foreach ($row in $Result.Rows) {
        $isOk = $okOutcomes -contains $row.ExecutionOutcome
        $rowColor = if (-not $isOk) { 'Red' } elseif ($row.ExecutionOutcome -eq 'NoOp') { 'DarkGray' } else { 'Green' }
        Write-Host ("  {0,-36} {1}" -f $row.Property, $row.ExecutionOutcome) -ForegroundColor $rowColor
        if (-not $isOk) {
            $errorMessageText = $row.Reason
            if ($row.Reason -match '^[A-Z_]+:(.*)$') { $errorMessageText = $Matches[1] }
            Write-Host ("      Reason:        {0}" -f $row.Reason) -ForegroundColor Red
            Write-Host ("      ErrorMessage:  {0}" -f $errorMessageText) -ForegroundColor Red
        }
    }
}

# ─────────────────────────────────────────────────────────────────────────────
Write-WouSectionHeader "WinOpt Unificata - Edge UIUX (TASK 16) - modalita' LIVE"
Write-Host "23 proprieta' JSON nel file Preferences del profilo Edge 'Default'."

$prefsPath = Get-WouEdgePreferencesFilePath
Write-Host ("File Preferences: {0}" -f $prefsPath)
if (-not (Test-Path -LiteralPath $prefsPath)) {
    Write-Host "Il file Preferences non esiste ancora - probabilmente Edge non e' mai stato avviato su questo utente." -ForegroundColor Yellow
    Write-Host "Avvia Edge almeno una volta, poi rilancia questo script." -ForegroundColor Yellow
    exit 1
}

$allowWithEdgeRunning = $false
if (Test-WouEdgeProcessRunning) {
    Write-WouSectionHeader "ATTENZIONE - MICROSOFT EDGE E' IN ESECUZIONE"
    Write-Host "Edge tiene il file Preferences aperto e lo riscrive periodicamente (autosave)." -ForegroundColor Yellow
    Write-Host "Una nostra scrittura concorrente rischia di essere sovrascritta silenziosamente pochi istanti dopo." -ForegroundColor Yellow
    Write-Host ""
    Write-Host "Opzioni:" -ForegroundColor Yellow
    Write-Host "  1. Chiudi manualmente Edge ora, poi rilancia questo script (piu' sicuro)." -ForegroundColor Yellow
    Write-Host "  2. Prosegui comunque, a tuo rischio - questo script NON chiude Edge per te." -ForegroundColor Yellow
    Write-Host ""
    Write-Host "Questo script NON killa mai Edge automaticamente." -ForegroundColor Yellow
    Write-Host "Digita esattamente PROSEGUI CON EDGE APERTO per continuare comunque, qualunque altro input interrompe qui."
    $edgeConfirm = Read-Host "Conferma"
    if ($edgeConfirm -ne 'PROSEGUI CON EDGE APERTO') {
        Write-Host "Non confermato - nessuna modifica effettuata. Chiudi Edge e rilancia lo script quando pronto." -ForegroundColor Yellow
        exit 0
    }
    $allowWithEdgeRunning = $true
    Write-Host "Proseguo con Edge aperto, come confermato esplicitamente." -ForegroundColor Yellow
}

$manifest = Get-WouEdgeUIUXManifest
$accessors = New-WouEdgeUIUXDomainAccessors -AllowWithEdgeRunning:$allowWithEdgeRunning

Write-WouSectionHeader "STATO INIZIALE (prima di qualunque modifica)"
Show-WouCurrentValues -Manifest $manifest -StructuredReader $accessors.StructuredReader

Write-WouSectionHeader "CONFERMA RICHIESTA - APPLY"
Write-Host "Digita esattamente SCRIVI LIVE per applicare il preset UIUX di Edge."
$confirmation = Read-Host "Conferma"
if ($confirmation -ne 'SCRIVI LIVE') {
    Write-Host "Conferma non ricevuta - nessuna modifica effettuata. Uscita." -ForegroundColor Yellow
    exit 0
}

Write-WouSectionHeader "APPLY"
$applyResult = Invoke-WouEdgeUIUXApply -StatePath $StatePath -AdoptionRoot $AdoptionRoot -AllowWithEdgeRunning:$allowWithEdgeRunning
if ($applyResult.Result -ne 'Applied') {
    Write-Host ("APPLY non riuscito: {0} - {1}" -f $applyResult.Result, $applyResult.Reason) -ForegroundColor Red
    exit 1
}
Show-WouResultRows -Result $applyResult

Write-WouSectionHeader "STATO DOPO APPLY"
Show-WouCurrentValues -Manifest $manifest -StructuredReader $accessors.StructuredReader
Write-Host ""
Write-Host "Se Edge era aperto durante la scrittura, riavvia il browser per essere certo che le modifiche non vengano sovrascritte dall'autosave residuo." -ForegroundColor Yellow

Write-WouSectionHeader "CONFERMA RICHIESTA - REVERT"
Write-Host "Digita esattamente SCRIVI LIVE per ripristinare lo stato originale (REVERT)."
Write-Host "Qualunque altro input lascia il preset UIUX applicato e termina qui."
$confirmation2 = Read-Host "Conferma"
if ($confirmation2 -ne 'SCRIVI LIVE') {
    Write-Host "REVERT non confermato - il preset UIUX resta applicato. Uscita." -ForegroundColor Yellow
    exit 0
}

if ((Test-WouEdgeProcessRunning) -and (-not $allowWithEdgeRunning)) {
    Write-Host "Edge risulta ora in esecuzione (non lo era prima) - stessa cautela: nessuna scrittura senza conferma." -ForegroundColor Yellow
    Write-Host "Digita esattamente PROSEGUI CON EDGE APERTO per confermare, qualunque altro input interrompe qui."
    $edgeConfirm2 = Read-Host "Conferma"
    if ($edgeConfirm2 -ne 'PROSEGUI CON EDGE APERTO') {
        Write-Host "Non confermato - REVERT non eseguito. Il preset UIUX resta applicato." -ForegroundColor Yellow
        exit 0
    }
    $allowWithEdgeRunning = $true
}

Write-WouSectionHeader "REVERT"
$revertResult = Invoke-WouEdgeUIUXRevert -StatePath $StatePath -AdoptionRoot $AdoptionRoot -AllowWithEdgeRunning:$allowWithEdgeRunning
if ($revertResult.Result -ne 'Reverted') {
    Write-Host ("REVERT non riuscito: {0} - {1}" -f $revertResult.Result, $revertResult.Reason) -ForegroundColor Red
    exit 1
}
Show-WouResultRows -Result $revertResult

Write-WouSectionHeader "STATO FINALE (dopo REVERT - deve coincidere con lo stato iniziale)"
Show-WouCurrentValues -Manifest $manifest -StructuredReader $accessors.StructuredReader

Write-Host ""
if ($applyResult.PlanOutcome -eq 'Success' -and $revertResult.PlanOutcome -eq 'Success') {
    Write-Host "Ciclo APPLY -> REVERT completato con successo." -ForegroundColor Green
} else {
    Write-Host "ATTENZIONE: almeno una fase non e' Success - rivedi il dettaglio sopra." -ForegroundColor Red
}
Write-Host "Nessun processo Edge e' stato chiuso da questo script."
Write-Host "L'AdoptionSnapshot resta disponibile sotto: $AdoptionRoot"
