#Requires -Version 5.1
<#
  WinOpt Unificata - Tests\Test-Diagnostics-Quick-LIVE.ps1
  TASK 18 - Quick Check reale sul PC. Interamente READ-ONLY: nessuna
  conferma "SCRIVI LIVE" e' richiesta o necessaria, perche' questo script
  non modifica NULLA (registro, servizi, aggiornamenti, repair, riavvio -
  nessuno di questi viene mai toccato).
#>

Set-StrictMode -Version Latest
$ErrorActionPreference = 'Stop'

. (Join-Path $PSScriptRoot '..\Diagnostics\DiagnosticsEngine.ps1')

function Write-WouSectionHeader {
    param([string]$Text)
    Write-Host ""
    Write-Host ("=" * 74) -ForegroundColor DarkGray
    Write-Host $Text -ForegroundColor Yellow
    Write-Host ("=" * 74) -ForegroundColor DarkGray
}

Write-WouSectionHeader "WinOpt Unificata - Quick Check (TASK 18) - READ-ONLY, nessuna conferma necessaria"
Write-Host "Questo script legge solo - nessuna scrittura, nessun servizio toccato, nessun aggiornamento, nessun repair, nessun riavvio."

$result = Invoke-WouDiagnostics -Mode Quick
$durationMs = ($result.CompletedAt - $result.StartedAt).TotalMilliseconds

Write-WouSectionHeader "COLLECTORS"
foreach ($c in $result.Collectors) {
    $color = switch ($c.Status) {
        'Success'       { 'Green' }
        'Partial'       { 'DarkYellow' }
        'NotApplicable' { 'DarkGray' }
        default         { 'Red' }
    }
    Write-Host ("  {0,-16} {1,-14} {2,6}ms" -f $c.Name, $c.Status, $c.DurationMs) -ForegroundColor $color
    if ($c.ErrorMessage) { Write-Host ("      {0}" -f $c.ErrorMessage) -ForegroundColor Red }
}

Write-WouSectionHeader "FINDINGS"
if ($result.Findings.Count -eq 0) {
    Write-Host "  Nessun Finding." -ForegroundColor Green
} else {
    foreach ($f in $result.Findings) {
        $color = switch ($f.Severity) { 'Critical' { 'Red' }; 'Error' { 'Red' }; 'Warning' { 'Yellow' }; default { 'White' } }
        Write-Host ("  [{0}] {1} (Confidence: {2})" -f $f.Severity, $f.Title, $f.Confidence) -ForegroundColor $color
        Write-Host ("      {0}" -f $f.Summary)
        if ($f.RecommendationId) { Write-Host ("      -> Recommendation: {0}" -f $f.RecommendationId) -ForegroundColor Cyan }
    }
}

Write-WouSectionHeader "RECOMMENDATIONS"
if ($result.Recommendations.Count -eq 0) {
    Write-Host "  Nessuna Recommendation." -ForegroundColor Green
} else {
    foreach ($r in $result.Recommendations) {
        Write-Host ("  {0} [{1}]" -f $r.Title, $r.TimingClass) -ForegroundColor Cyan
        Write-Host ("      {0}" -f $r.Description)
    }
}

Write-WouSectionHeader "SINTESI"
$counts = $result.Summary.Counts
Write-Host ("  OK: {0}   Info: {1}   Warning: {2}   Error: {3}   Critical: {4}" -f $counts.OK, $counts.Info, $counts.Warning, $counts.Error, $counts.Critical)
Write-Host ""
foreach ($cat in $result.Summary.CategoryStatus) {
    $mark = switch ($cat.Status) { 'OK' { [char]0x2713 }; default { [char]0x26A0 } }
    $color = if ($cat.Status -eq 'OK') { 'Green' } else { 'Yellow' }
    Write-Host ("  {0} {1,-14} {2}" -f $mark, $cat.Category, $cat.Status) -ForegroundColor $color
}

Write-WouSectionHeader "COMPLETATO"
Write-Host ("Durata totale: {0}ms" -f [math]::Round($durationMs, 0))
Write-Host "Nessuna modifica e' stata effettuata al sistema."
