#Requires -Version 5.1
<#
  WinOpt Unificata - Tests\Test-EdgeCoreDomain-LIVE.ps1
  TASK 15 - Test manuale sul PC reale, con le 17 policy vere dell'Edge
  Core Domain, sui tre profili PERFORMANCE / BALANCED / AGGRESSIVE.

  ═══════════════════════════════════════════════════════════════════════
  ATTENZIONE - QUESTO SCRIPT MODIFICA POLICY EDGE REALI
  ═══════════════════════════════════════════════════════════════════════
  Richiede privilegi di amministratore (tutte le 17 proprieta' sono HKLM).

  Cosa fa questo script: SOLO scrittura di policy di registro (Group
  Policy-equivalent per Edge). NON disinstalla Edge, NON tocca WebView2,
  NON tocca Edge Update, NON blocca login/sync/password manager (nessuna
  di queste aree e' nel manifest). NON chiude forzatamente Edge (le
  policy di registro sono scrivibili con Edge aperto senza conflitti -
  vedi Domains\EdgeCoreDomain.ps1 per la motivazione completa).

  Cosa fa, in ordine:
    1. Verifica i privilegi di amministratore.
    2. Verifica che Edge sia installato.
    3. Mostra i valori CORRENTI delle 17 proprieta'.
    4. Chiede conferma esplicita ("SCRIVI LIVE").
    5. Adotta il dominio (cattura AdoptionSnapshot, sola lettura).
    6. Applica in sequenza PERFORMANCE -> BALANCED -> AGGRESSIVE ->
       PERFORMANCE, verificando dopo ciascun passo.
    7. Mostra lo stato finale, segnalando che l'effetto pratico pieno
       su una sessione Edge gia' aperta richiede un riavvio del browser
       (non dell'intero sistema).
#>

[CmdletBinding()]
param(
    [string]$StatePath = (Join-Path $env:LOCALAPPDATA 'WinOpt\EdgeCore\winopt.state.json'),
    [string]$AdoptionRoot = (Join-Path $env:LOCALAPPDATA 'WinOpt\EdgeCore\Adoption')
)

Set-StrictMode -Version Latest
$ErrorActionPreference = 'Stop'

. (Join-Path $PSScriptRoot '..\Domains\EdgeCoreDomain.ps1')
. (Join-Path $PSScriptRoot '..\Core\PlanExecutor.ps1')
. (Join-Path $PSScriptRoot '..\Core\PolicyEngine.ps1')
. (Join-Path $PSScriptRoot '..\Core\DomainAdoptionWorkflow.ps1')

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

function Show-WouCurrentValues {
    param([object[]]$Manifest, [scriptblock]$StructuredReader)
    foreach ($entry in $Manifest) {
        $r = & $StructuredReader $entry.Name
        $display = switch ($r.Status) {
            'Found'         { $r.Value }
            'NotFound'      { '(assente)' }
            'NotApplicable' { "(non applicabile: $($r.ErrorMessage))" }
            default         { "(errore: $($r.ErrorMessage))" }
        }
        Write-Host ("  {0,-32} = {1}" -f $entry.Name, $display)
    }
}

function Show-WouPlanPreview {
    param([object[]]$Plan)
    $byAction = $Plan | Group-Object Action
    foreach ($g in $byAction) { Write-Host ("  {0}: {1}" -f $g.Name, $g.Count) }
    $interesting = $Plan | Where-Object { $_.Action -ne 'NoOp' }
    foreach ($row in $interesting) {
        Write-Host ("    {0,-32} {1,-10}->{2,-10} {3}" -f $row.Property, $row.SourceManagementState, $row.TargetManagementState, $row.Action)
    }
}

function Show-WouExecutionResult {
    param($ExecResult, [object[]]$Manifest)
    $outcomeColor = if ($ExecResult.PlanOutcome -eq 'Success') { 'Green' } else { 'Red' }
    Write-Host ("PlanOutcome: {0}" -f $ExecResult.PlanOutcome) -ForegroundColor $outcomeColor
    if ($ExecResult.PlanOutcome -ne 'Success') {
        Write-Host "  ATTENZIONE: non e' Success - nessun esito viene nascosto." -ForegroundColor Red
    }
    $okOutcomes = @('NoOp', 'Applied', 'Restored', 'NotApplicable')
    foreach ($row in $ExecResult.Rows) {
        $isOk = $okOutcomes -contains $row.ExecutionOutcome
        $color = if (-not $isOk) { 'Red' } elseif ($row.ExecutionOutcome -eq 'NoOp') { 'DarkGray' } elseif ($row.ExecutionOutcome -eq 'NotApplicable') { 'DarkYellow' } else { 'Green' }
        Write-Host ("  {0,-32} {1}" -f $row.Property, $row.ExecutionOutcome) -ForegroundColor $color
        if (-not $isOk) {
            $entry = $Manifest | Where-Object { $_.Name -eq $row.Property }
            $regRef = if ($entry) { "$($entry.Hive):\$($entry.Path)\$($entry.ValueName) ($($entry.RegType))" } else { '(sconosciuto)' }
            $errorMessageText = $row.Reason
            if ($row.Reason -match '^[A-Z_]+:(.*)$') { $errorMessageText = $Matches[1] }
            Write-Host ("      Reason:        {0}" -f $row.Reason) -ForegroundColor Red
            Write-Host ("      ErrorMessage:  {0}" -f $errorMessageText) -ForegroundColor Red
            Write-Host ("      Registry:      {0}" -f $regRef) -ForegroundColor Red
        }
    }
}

# ─────────────────────────────────────────────────────────────────────────────
Write-WouSectionHeader "WinOpt Unificata - Edge Core Domain reale (TASK 15) - modalita' LIVE"

if (-not (Test-WouIsElevated)) {
    Write-Host "ERRORE: privilegi di amministratore richiesti." -ForegroundColor Red
    exit 1
}
Write-Host "Sessione elevata: OK."

if (-not (Test-WouEdgeInstalled)) {
    Write-Host "Microsoft Edge non risulta installato su questa macchina (registrazione App Paths assente)." -ForegroundColor Yellow
    Write-Host "Tutte le proprieta' risulteranno NotApplicable." -ForegroundColor Yellow
} else {
    Write-Host "Edge rilevato come installato."
}
Write-Host "Questo script scrive SOLO policy di registro - non chiude Edge forzatamente, non lo disinstalla, non tocca WebView2/Edge Update/login/sync."

$manifest = Get-WouEdgeCoreManifest
$accessors = New-WouEdgeCoreDomainAccessors
$schema = Get-WouEdgeCoreDesiredStateSchema

Write-WouSectionHeader "STATO INIZIALE (prima di qualunque modifica)"
Show-WouCurrentValues -Manifest $manifest -StructuredReader $accessors.StructuredReader

Write-WouSectionHeader "CONFERMA RICHIESTA"
Write-Host "Digita esattamente SCRIVI LIVE per procedere con la prima scrittura reale."
$confirmation = Read-Host "Conferma"
if ($confirmation -ne 'SCRIVI LIVE') {
    Write-Host "Conferma non ricevuta - nessuna modifica effettuata. Uscita." -ForegroundColor Yellow
    exit 0
}

# ─────────────────────────────────────────────────────────────────────────────
Write-WouSectionHeader "FASE 1 - Adozione del dominio (sola lettura sulle 17 policy reali)"
$domainDef = [PSCustomObject]@{
    Name          = $Script:WOU_EDGE_DOMAIN_NAME
    Properties    = Get-WouEdgeCorePropertyNames
    CaptureReader = $accessors.CaptureReader
}
$adoption = Invoke-WouDomainAdoption -StatePath $StatePath -AdoptionRoot $AdoptionRoot -DomainDefinition $domainDef
Write-Host ("Adoption Result: {0}   Reason: {1}" -f $adoption.Result, $adoption.Reason)
if ($adoption.Result -ne 'Adopted') {
    Write-Host "L'adozione non e' riuscita - nessuna policy e' stata toccata." -ForegroundColor Red
    exit 1
}

$stateNow = (Get-WinOptState -Path $StatePath).State
if ($null -eq $stateNow.CurrentProfile) {
    $stateNow.CurrentProfile = 'PERFORMANCE'
    Save-WinOptState -Path $StatePath -StateObject $stateNow | Out-Null
    Write-Host "Nessun CurrentProfile precedente: impostato 'PERFORMANCE' come punto di partenza (nessuna policy reale toccata da questa riga)."
}

$cycle = @(
    @('PERFORMANCE', 'BALANCED'),
    @('BALANCED', 'AGGRESSIVE'),
    @('AGGRESSIVE', 'PERFORMANCE')
)
$results = @()
$anyProblem = $false

foreach ($pair in $cycle) {
    Write-WouSectionHeader ("FASE - {0} -> {1}" -f $pair[0], $pair[1])
    $plan = New-DomainPolicyPlan -Domain $Script:WOU_EDGE_DOMAIN_NAME -DesiredStateSchema $schema `
                -SourceProfile $pair[0] -TargetProfile $pair[1] -Reader $accessors.StructuredReader -AdoptionRoot $AdoptionRoot
    Write-Host "Piano calcolato (riepilogo):"
    Show-WouPlanPreview -Plan $plan

    $unknownRows = @($plan | Where-Object { $_.Action -eq 'Unknown' })
    if ($unknownRows.Count -gt 0) {
        Write-Host "Il piano contiene righe Unknown - lo script si ferma qui per prudenza." -ForegroundColor Red
        $unknownRows | ForEach-Object { Write-Host ("  {0}: {1}" -f $_.Property, $_.Reason) -ForegroundColor Red }
        break
    }

    $exec = Invoke-WouPlanExecution -Plan $plan -Writer $accessors.Writer -Reader $accessors.StructuredReader -AdoptionRoot $AdoptionRoot
    Show-WouExecutionResult -ExecResult $exec -Manifest $manifest
    $results += [PSCustomObject]@{ Transition = "$($pair[0])->$($pair[1])"; PlanOutcome = $exec.PlanOutcome }
    if ($exec.PlanOutcome -ne 'Success') { $anyProblem = $true }
}

# ─────────────────────────────────────────────────────────────────────────────
Write-WouSectionHeader "STATO FINALE"
Show-WouCurrentValues -Manifest $manifest -StructuredReader $accessors.StructuredReader

Write-WouSectionHeader "RIEPILOGO"
foreach ($r in $results) {
    $color = if ($r.PlanOutcome -eq 'Success') { 'Green' } else { 'Red' }
    Write-Host ("{0,-24} {1}" -f $r.Transition, $r.PlanOutcome) -ForegroundColor $color
}
if ($anyProblem) {
    Write-Host ""
    Write-Host "ATTENZIONE: almeno una fase del ciclo NON e' Success." -ForegroundColor Red
} else {
    Write-Host ""
    Write-Host "Tutte le fasi del ciclo sono Success." -ForegroundColor Green
}
Write-Host ""
Write-Host "Nessun riavvio di sistema e' stato eseguito. Edge non e' stato chiuso forzatamente."
Write-Host "L'effetto pratico pieno su una sessione Edge gia' aperta puo' richiedere di riavviare il browser (non il sistema)."
Write-Host "L'AdoptionSnapshot resta disponibile sotto: $AdoptionRoot"
