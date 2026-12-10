#Requires -Version 5.1
<#
  WinOpt Unificata - Tests\Test-Diagnostics-Full-LIVE.ps1
  TASK 18 - Full Audit reale sul PC. Interamente READ-ONLY come il Quick
  Check - nessuna conferma necessaria, nessuna modifica al sistema.
  Esegue anche i collector Medium (piu' lenti del Quick, ma mai Long/
  PotentiallyVeryLong/Reboot - quelli restano sempre e solo Recommendation).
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

Write-WouSectionHeader "WinOpt Unificata - Full Audit (TASK 18) - READ-ONLY, nessuna conferma necessaria"
Write-Host "Questo script legge solo - nessuna scrittura, nessun servizio toccato, nessun aggiornamento, nessun repair, nessun riavvio."
Write-Host "SFC/DISM/CHKDSK NON vengono mai avviati da questo script - al massimo compaiono come Recommendation."
Write-Host "Puo' richiedere qualche secondo in piu' del Quick Check (collector aggiuntivi, classe Medium)."

$result = Invoke-WouDiagnostics -Mode Full
$durationMs = ($result.CompletedAt - $result.StartedAt).TotalMilliseconds

Write-WouSectionHeader ("COLLECTORS ({0})" -f $result.Collectors.Count)
foreach ($c in $result.Collectors) {
    $color = switch ($c.Status) {
        'Success'       { 'Green' }
        'Partial'       { 'DarkYellow' }
        'NotApplicable' { 'DarkGray' }
        default         { 'Red' }
    }
    Write-Host ("  {0,-20} {1,-14} {2,6}ms  [{3}]" -f $c.Name, $c.Status, $c.DurationMs, $c.TimingClass) -ForegroundColor $color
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
        $isHeavy = $r.TimingClass -in @('Long', 'PotentiallyVeryLong', 'Reboot')
        $color = if ($isHeavy) { 'Magenta' } else { 'Cyan' }
        Write-Host ("  {0} [{1}]" -f $r.Title, $r.TimingClass) -ForegroundColor $color
        Write-Host ("      {0}" -f $r.Description)
        if ($isHeavy) { Write-Host "      NON eseguita da questo script - solo il modulo Maintenance (TASK 19) puo' eseguirla, con conferma esplicita." -ForegroundColor Magenta }
    }
}

Write-WouSectionHeader "SINTESI"
$counts = $result.Summary.Counts
Write-Host ("  OK: {0}   Info: {1}   Warning: {2}   Error: {3}   Critical: {4}" -f $counts.OK, $counts.Info, $counts.Warning, $counts.Error, $counts.Critical)
Write-Host ""
foreach ($cat in $result.Summary.CategoryStatus) {
    $mark = switch ($cat.Status) { 'OK' { [char]0x2713 }; default { [char]0x26A0 } }
    $color = if ($cat.Status -eq 'OK') { 'Green' } else { 'Yellow' }
    Write-Host ("  {0} {1,-16} {2}" -f $mark, $cat.Category, $cat.Status) -ForegroundColor $color
}

Write-WouSectionHeader "COMPLETATO"
Write-Host ("Durata totale: {0}ms" -f [math]::Round($durationMs, 0))
Write-Host "Nessuna modifica e' stata effettuata al sistema. Nessun SFC/DISM/CHKDSK e' stato avviato."
