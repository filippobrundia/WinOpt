#Requires -Version 5.1
<#
  WinOpt Unificata - Tests\Test-Maintenance-READONLY-LIVE.ps1
  TASK 19 - Legge un DiagnosticsResult reale (TASK 18, Full Audit) e
  mostra quali azioni di Maintenance sarebbero disponibili in base ai
  Finding/Recommendation reali - NON esegue NULLA. Interamente read-only,
  nessuna conferma necessaria (stesso principio degli script LIVE
  Diagnostics del TASK 18).
#>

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

Write-WouSectionHeader "WinOpt Unificata - Maintenance READONLY (TASK 19) - nessuna esecuzione"
Write-Host "Questo script NON esegue alcuna azione - legge solo un Full Audit reale e mostra cosa sarebbe disponibile."

Write-Host "Esecuzione Full Audit (Diagnostics, TASK 18) in corso..."
$diag = Invoke-WouDiagnostics -Mode Full

Write-WouSectionHeader "SINTESI DIAGNOSTICS"
$counts = $diag.Summary.Counts
Write-Host ("  OK: {0}   Info: {1}   Warning: {2}   Error: {3}   Critical: {4}" -f $counts.OK, $counts.Info, $counts.Warning, $counts.Error, $counts.Critical)

Write-WouSectionHeader "AZIONI DI MAINTENANCE DISPONIBILI IN BASE ALLA DIAGNOSI REALE"
$available = @(Get-WouAvailableActionsForDiagnostics -DiagnosticsResult $diag)
if ($available.Count -eq 0) {
    Write-Host "  Nessuna azione di Maintenance risulta necessaria in base alla diagnosi attuale." -ForegroundColor Green
} else {
    foreach ($a in $available) {
        Write-Host ("  [{0}] {1}" -f $a.ActionEntry.Id, $a.ActionEntry.Title) -ForegroundColor Yellow
        Write-Host ("      Motivo: {0}" -f $a.Reason)
        Write-Host ("      TimeClass: {0}   RiskLevel: {1}   RequiresReboot: {2}" -f $a.ActionEntry.TimeClass, $a.ActionEntry.RiskLevel, $a.ActionEntry.RequiresReboot)
    }
}

Write-WouSectionHeader "CATALOGO COMPLETO (per riferimento - Advanced puo' comunque richiederle manualmente)"
foreach ($entry in (Get-WouMaintenanceActionCatalog)) {
    $isAvailable = [bool]($available | Where-Object { $_.ActionEntry.Id -eq $entry.Id })
    $mark = if ($isAvailable) { [char]0x2192 } else { ' ' }
    $color = if ($isAvailable) { 'Yellow' } else { 'DarkGray' }
    Write-Host ("  {0} {1,-24} [{2,-20}/{3,-6}]" -f $mark, $entry.Id, $entry.TimeClass, $entry.RiskLevel) -ForegroundColor $color
}

Write-WouSectionHeader "COMPLETATO"
Write-Host "Nessuna azione e' stata eseguita. Nessuna modifica al sistema."
Write-Host "Per eseguire una singola azione reale, usa Test-Maintenance-Action-LIVE.ps1 (richiede SCRIVI LIVE)."
