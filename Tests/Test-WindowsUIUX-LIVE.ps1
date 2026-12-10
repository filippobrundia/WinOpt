#Requires -Version 5.1
<#
  WinOpt Unificata - Tests\Test-WindowsUIUX-LIVE.ps1
  TASK 16 - Test manuale sul PC reale del preset Windows UIUX (31
  proprieta' reali), APPLY seguito da REVERT nella stessa esecuzione.

  ═══════════════════════════════════════════════════════════════════════
  ATTENZIONE - QUESTO SCRIPT MODIFICA IMPOSTAZIONI REALI, POI LE RIPRISTINA
  ═══════════════════════════════════════════════════════════════════════
  Tutte le 31 proprieta' sono HKCU (nessun amministratore richiesto).
  UIUX NON e' un profilo tecnico: questo script applica un unico preset
  fisso (fedele a 02_UIUX), poi lo ripristina - non c'e' scelta fra
  PERFORMANCE/BALANCED/AGGRESSIVE qui.

  Cosa fa, in ordine:
    1. Mostra i valori CORRENTI delle 31 proprieta'.
    2. Mostra il diff atteso (preset UIUX).
    3. Chiede conferma esplicita ("SCRIVI LIVE").
    4. APPLY: adotta (cattura AdoptionSnapshot) e applica il preset.
    5. Verifica ogni proprieta' dopo la scrittura.
    6. Chiede una SECONDA conferma prima di REVERT (permette di ispezionare
       il risultato dell'APPLY con calma prima di ripristinare).
    7. REVERT: ripristina lo stato catturato al punto 4.
    8. Verifica che il ripristino sia tornato esattamente allo stato
       iniziale.

  NON riavvia Explorer automaticamente - alcune modifiche (context menu
  classico, tema scuro, ecc.) potrebbero non essere visibili finche' non
  riavvii Explorer o effettui logout/login manualmente.
#>

[CmdletBinding()]
param(
    [string]$StatePath = (Join-Path $env:LOCALAPPDATA 'WinOpt\WindowsUIUX\winopt.state.json'),
    [string]$AdoptionRoot = (Join-Path $env:LOCALAPPDATA 'WinOpt\WindowsUIUX\Adoption')
)

Set-StrictMode -Version Latest
$ErrorActionPreference = 'Stop'

. (Join-Path $PSScriptRoot '..\Domains\WindowsUIUXDomain.ps1')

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
    param($Result, [object[]]$Manifest)
    $color = if ($Result.PlanOutcome -eq 'Success') { 'Green' } else { 'Red' }
    Write-Host ("PlanOutcome: {0}" -f $Result.PlanOutcome) -ForegroundColor $color
    $okOutcomes = @('NoOp', 'Applied', 'Restored')
    foreach ($row in $Result.Rows) {
        $isOk = $okOutcomes -contains $row.ExecutionOutcome
        $rowColor = if (-not $isOk) { 'Red' } elseif ($row.ExecutionOutcome -eq 'NoOp') { 'DarkGray' } else { 'Green' }
        Write-Host ("  {0,-36} {1}" -f $row.Property, $row.ExecutionOutcome) -ForegroundColor $rowColor
        if (-not $isOk) {
            $entry = $Manifest | Where-Object { $_.Name -eq $row.Property }
            $regRef = if ($entry) { "$($entry.Hive):\$($entry.Path)\$($entry.ValueName)" } else { '(sconosciuto)' }
            $errorMessageText = $row.Reason
            if ($row.Reason -match '^[A-Z_]+:(.*)$') { $errorMessageText = $Matches[1] }
            Write-Host ("      Reason:        {0}" -f $row.Reason) -ForegroundColor Red
            Write-Host ("      ErrorMessage:  {0}" -f $errorMessageText) -ForegroundColor Red
            Write-Host ("      Registry:      {0}" -f $regRef) -ForegroundColor Red
        }
    }
}

# ─────────────────────────────────────────────────────────────────────────────
Write-WouSectionHeader "WinOpt Unificata - Windows UIUX (TASK 16) - modalita' LIVE"
Write-Host "31 proprieta', tutte HKCU (nessun amministratore richiesto)."
Write-Host "Questo script esegue APPLY, ti lascia ispezionare, poi chiede conferma per REVERT."

$manifest = Get-WouWindowsUIUXManifest
$accessors = New-WouWindowsUIUXDomainAccessors

Write-WouSectionHeader "STATO INIZIALE (prima di qualunque modifica)"
Show-WouCurrentValues -Manifest $manifest -StructuredReader $accessors.StructuredReader

Write-WouSectionHeader "CONFERMA RICHIESTA - APPLY"
Write-Host "Digita esattamente SCRIVI LIVE per applicare il preset UIUX."
$confirmation = Read-Host "Conferma"
if ($confirmation -ne 'SCRIVI LIVE') {
    Write-Host "Conferma non ricevuta - nessuna modifica effettuata. Uscita." -ForegroundColor Yellow
    exit 0
}

Write-WouSectionHeader "APPLY"
$applyResult = Invoke-WouWindowsUIUXApply -StatePath $StatePath -AdoptionRoot $AdoptionRoot
if ($applyResult.Result -ne 'Applied') {
    Write-Host ("APPLY non riuscito: {0} - {1}" -f $applyResult.Result, $applyResult.Reason) -ForegroundColor Red
    exit 1
}
Show-WouResultRows -Result $applyResult -Manifest $manifest

Write-WouSectionHeader "STATO DOPO APPLY"
Show-WouCurrentValues -Manifest $manifest -StructuredReader $accessors.StructuredReader
Write-Host ""
Write-Host "Alcune modifiche (context menu classico, tema, ecc.) potrebbero non essere visibili finche' non riavvii Explorer o effettui logout/login." -ForegroundColor Yellow

Write-WouSectionHeader "CONFERMA RICHIESTA - REVERT"
Write-Host "Digita esattamente SCRIVI LIVE per ripristinare lo stato originale (REVERT)."
Write-Host "Qualunque altro input lascia il preset UIUX applicato e termina qui (potrai rilanciare questo script in seguito per fare REVERT)."
$confirmation2 = Read-Host "Conferma"
if ($confirmation2 -ne 'SCRIVI LIVE') {
    Write-Host "REVERT non confermato - il preset UIUX resta applicato. Uscita." -ForegroundColor Yellow
    exit 0
}

Write-WouSectionHeader "REVERT"
$revertResult = Invoke-WouWindowsUIUXRevert -StatePath $StatePath -AdoptionRoot $AdoptionRoot
if ($revertResult.Result -ne 'Reverted') {
    Write-Host ("REVERT non riuscito: {0} - {1}" -f $revertResult.Result, $revertResult.Reason) -ForegroundColor Red
    exit 1
}
Show-WouResultRows -Result $revertResult -Manifest $manifest

Write-WouSectionHeader "STATO FINALE (dopo REVERT - deve coincidere con lo stato iniziale)"
Show-WouCurrentValues -Manifest $manifest -StructuredReader $accessors.StructuredReader

Write-Host ""
if ($applyResult.PlanOutcome -eq 'Success' -and $revertResult.PlanOutcome -eq 'Success') {
    Write-Host "Ciclo APPLY -> REVERT completato con successo." -ForegroundColor Green
} else {
    Write-Host "ATTENZIONE: almeno una fase non e' Success - rivedi il dettaglio sopra." -ForegroundColor Red
}
Write-Host "Nessun riavvio e' stato eseguito da questo script."
Write-Host "L'AdoptionSnapshot resta disponibile sotto: $AdoptionRoot"
