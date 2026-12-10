#Requires -Version 5.1
<#
  WinOpt Unificata - Tests\Test-WindowsUpdateDomain-LIVE.ps1
  TASK 12 - Test manuale sul PC reale, con le 5 policy Windows Update vere,
  sui tre profili PERFORMANCE / BALANCED / AGGRESSIVE (identici fra loro,
  fedele alla fonte - vedi Domains\WindowsUpdateDomain.ps1).

  ═══════════════════════════════════════════════════════════════════════
  ATTENZIONE - QUESTO SCRIPT MODIFICA POLICY WINDOWS UPDATE REALI
  ═══════════════════════════════════════════════════════════════════════
  Richiede privilegi di amministratore (le 5 proprieta' sono tutte HKLM).

  Cosa fa questo script: SOLO scrittura di 5 valori di registro (policy
  Group Policy locali per Windows Update). NON avvia mai una scansione
  Windows Update, NON installa alcun aggiornamento, NON riavvia mai la
  macchina. Windows Update resta pienamente funzionante: queste policy ne
  controllano il comportamento (blocco driver automatici, niente riavvio
  con utenti collegati, ore attive amministrate), non lo disattivano.

  Cosa fa, in ordine:
    1. Verifica i privilegi di amministratore.
    2. Mostra i valori CORRENTI delle 5 policy.
    3. Chiede conferma esplicita ("SCRIVI LIVE").
    4. Adotta il dominio (cattura AdoptionSnapshot, sola lettura).
    5. Applica in sequenza PERFORMANCE -> BALANCED -> AGGRESSIVE ->
       PERFORMANCE, verificando dopo ciascun passo.
    6. Mostra lo stato finale e un riepilogo che non nasconde Partial.
#>

[CmdletBinding()]
param(
    [string]$StatePath = (Join-Path $env:LOCALAPPDATA 'WinOpt\WindowsUpdate\winopt.state.json'),
    [string]$AdoptionRoot = (Join-Path $env:LOCALAPPDATA 'WinOpt\WindowsUpdate\Adoption')
)

Set-StrictMode -Version Latest
$ErrorActionPreference = 'Stop'

. (Join-Path $PSScriptRoot '..\Domains\WindowsUpdateDomain.ps1')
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
        Write-Host ("  {0,-40} = {1}" -f $entry.Name, $display)
    }
}

function Show-WouPlanPreview {
    param([object[]]$Plan)
    foreach ($row in $Plan) {
        Write-Host ("  {0,-40} {1,-10}->{2,-10} {3}" -f $row.Property, $row.SourceManagementState, $row.TargetManagementState, $row.Action)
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
        Write-Host ("  {0,-40} {1}" -f $row.Property, $row.ExecutionOutcome) -ForegroundColor $color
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
Write-WouSectionHeader "WinOpt Unificata - Windows Update Domain reale (TASK 12) - modalita' LIVE"

if (-not (Test-WouIsElevated)) {
    Write-Host "ERRORE: privilegi di amministratore richiesti (tutte e 5 le proprieta' sono HKLM)." -ForegroundColor Red
    exit 1
}
Write-Host "Sessione elevata: OK."
Write-Host "Questo script scrive SOLO 5 valori di registro (policy locali) - nessuna scansione, nessuna installazione, nessun riavvio."

$manifest = Get-WouWindowsUpdateManifest
$accessors = New-WouWindowsUpdateDomainAccessors
$schema = Get-WouWindowsUpdateDesiredStateSchema
Write-Host ("Build Windows rilevata: {0}" -f (Get-WouCurrentOSBuildNumber))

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
Write-WouSectionHeader "FASE 1 - Adozione del dominio (sola lettura sulle 5 policy reali)"
$domainDef = [PSCustomObject]@{
    Name          = $Script:WOU_WINDOWSUPDATE_DOMAIN_NAME
    Properties    = @($manifest.Name)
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
    $plan = New-DomainPolicyPlan -Domain $Script:WOU_WINDOWSUPDATE_DOMAIN_NAME -DesiredStateSchema $schema `
                -SourceProfile $pair[0] -TargetProfile $pair[1] -Reader $accessors.StructuredReader -AdoptionRoot $AdoptionRoot
    Write-Host "Piano calcolato (diff):"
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
Write-Host "Nessun riavvio, nessuna scansione, nessuna installazione e' stata eseguita da questo script."
Write-Host "L'AdoptionSnapshot resta disponibile sotto: $AdoptionRoot"
