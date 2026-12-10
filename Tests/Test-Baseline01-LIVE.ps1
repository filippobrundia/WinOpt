#Requires -Version 5.1
<#
  WinOpt Unificata - Tests\Test-Baseline01-LIVE.ps1
  TASK 10 - Test manuale sul PC reale, con le 48 proprieta' vere del nuovo
  01_BASELINE, sui tre profili PERFORMANCE / BALANCED / AGGRESSIVE.

  ═══════════════════════════════════════════════════════════════════════
  ATTENZIONE - QUESTO SCRIPT MODIFICA IMPOSTAZIONI REALI DI WINDOWS
  ═══════════════════════════════════════════════════════════════════════
  A differenza del pilota TASK 9 (11 proprieta', solo HKCU), la maggior
  parte delle 48 proprieta' di questo modulo e' sotto HKLM (policy di
  sistema: telemetria, CloudContent, ricerca, Copilot/AI, activity
  history, HAGS, scheduler multimediale) - RICHIEDE PRIVILEGI DI
  AMMINISTRATORE. Lo script verifica l'elevazione all'avvio e si ferma
  subito, senza toccare nulla, se non e' elevato.

  Cosa fa, in ordine:
    1. Verifica i privilegi di amministratore - si ferma se assenti.
    2. Mostra i valori CORRENTI di tutte e 48 le proprieta'.
    3. Chiede conferma esplicita ("SCRIVI LIVE") prima della prima
       scrittura reale.
    4. Adotta il dominio (cattura AdoptionSnapshot, sola lettura sulle 48
       proprieta' reali).
    5. Applica in sequenza PERFORMANCE -> BALANCED -> AGGRESSIVE ->
       PERFORMANCE (un ciclo completo sui tre profili, non solo una
       transizione), verificando dopo ciascun passo.
    6. Mostra lo stato finale e un riepilogo che non nasconde un
       eventuale esito Partial.

  Cosa NON fa:
    - Nessun riavvio, nessuna richiesta di riavvio (alcune proprieta',
      es. Graphics.HAGS, richiedono un logoff/riavvio per l'EFFETTO
      pratico, ma la scrittura e la verifica del valore di registro sono
      immediate e non richiedono di riavviare per completarsi).
    - Nessuna modifica fuori dalle 48 proprieta' del manifest.
    - Nessun tentativo automatico di "riparare" un fallimento.
#>

[CmdletBinding()]
param(
    [string]$StatePath = (Join-Path $env:LOCALAPPDATA 'WinOpt\Baseline01\winopt.state.json'),
    [string]$AdoptionRoot = (Join-Path $env:LOCALAPPDATA 'WinOpt\Baseline01\Adoption')
)

Set-StrictMode -Version Latest
$ErrorActionPreference = 'Stop'

. (Join-Path $PSScriptRoot '..\Domains\Baseline01Domain.ps1')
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
            'Found'    { $r.Value }
            'NotFound' { '(assente)' }
            default    { "(errore: $($r.ErrorMessage))" }
        }
        Write-Host ("  {0,-40} = {1}" -f $entry.Name, $display)
    }
}

function Show-WouPlanPreview {
    param([object[]]$Plan)
    $byAction = $Plan | Group-Object Action
    foreach ($g in $byAction) {
        Write-Host ("  {0}: {1}" -f $g.Name, $g.Count)
    }
    $interesting = $Plan | Where-Object { $_.Action -ne 'NoOp' }
    foreach ($row in $interesting) {
        Write-Host ("    {0,-40} {1,-10}->{2,-10} {3}" -f $row.Property, $row.SourceManagementState, $row.TargetManagementState, $row.Action)
    }
}

function Show-WouExecutionResult {
    <# Diagnostica completa per riga non riuscita (TASK 9A, invariata):
       Property, ExecutionOutcome, Reason, ErrorMessage, registro
       coinvolto - mai un WriteFailed nudo senza causa. #>
    param($ExecResult, [object[]]$Manifest)
    $outcomeColor = if ($ExecResult.PlanOutcome -eq 'Success') { 'Green' } else { 'Red' }
    Write-Host ("PlanOutcome: {0}" -f $ExecResult.PlanOutcome) -ForegroundColor $outcomeColor
    if ($ExecResult.PlanOutcome -eq 'Partial') {
        Write-Host "  ATTENZIONE: esito PARZIALE - alcune proprieta' sono state modificate, altre no. Vedi dettaglio sotto, non e' un successo." -ForegroundColor Red
    }

    $successOutcomes = @('NoOp', 'Applied', 'Restored')
    $failedRows = @($ExecResult.Rows | Where-Object { $successOutcomes -notcontains $_.ExecutionOutcome })
    $okRows     = @($ExecResult.Rows | Where-Object { $successOutcomes -contains $_.ExecutionOutcome -and $_.ExecutionOutcome -ne 'NoOp' })

    Write-Host ("  Righe totali: {0}   Riuscite/NoOp: {1}   Non riuscite: {2}" -f $ExecResult.Rows.Count, ($ExecResult.Rows.Count - $failedRows.Count), $failedRows.Count)

    foreach ($row in $okRows) {
        Write-Host ("  OK   {0,-40} {1}" -f $row.Property, $row.ExecutionOutcome) -ForegroundColor Green
    }
    foreach ($row in $failedRows) {
        $entry = Get-WouManifestEntry -Manifest $Manifest -Name $row.Property
        $regRef = if ($entry) { "$($entry.Hive):\$($entry.Path)\$($entry.ValueName) ($($entry.RegType))" } else { '(proprieta'' non trovata nel manifest)' }
        $errorMessageText = $row.Reason
        if ($row.Reason -match '^[A-Z_]+:(.*)$') { $errorMessageText = $Matches[1] }

        Write-Host ("  FAIL {0,-40} {1}" -f $row.Property, $row.ExecutionOutcome) -ForegroundColor Red
        Write-Host ("       Reason:        {0}" -f $row.Reason) -ForegroundColor Red
        Write-Host ("       ErrorMessage:  {0}" -f $errorMessageText) -ForegroundColor Red
        Write-Host ("       Registry:      {0}" -f $regRef) -ForegroundColor Red
    }
}

# ─────────────────────────────────────────────────────────────────────────────
Write-WouSectionHeader "WinOpt Unificata - 01_BASELINE reale (TASK 10) - modalita' LIVE"

if (-not (Test-WouIsElevated)) {
    Write-Host "ERRORE: privilegi di amministratore richiesti (la maggior parte delle 48 proprieta' e' sotto HKLM)." -ForegroundColor Red
    Write-Host "Riavvia questo script da una sessione PowerShell 'Esegui come amministratore'. Nessuna modifica effettuata." -ForegroundColor Red
    exit 1
}

Write-Host "Sessione elevata: OK."
Write-Host "Questo script modifichera' impostazioni REALI di Windows (in gran parte HKLM)."
Write-Host "Nessuna scrittura avverra' prima della conferma esplicita richiesta piu' sotto."
Write-Host "State file:      $StatePath"
Write-Host "Adoption root:   $AdoptionRoot"

$manifest = Get-WouBaseline01Manifest
$accessors = New-WouRegistryDomainAccessors -Manifest $manifest
$schema = Get-WouBaseline01DesiredStateSchema
Write-Host ("Proprieta' nel manifest: {0}" -f $manifest.Count)

Write-WouSectionHeader "STATO INIZIALE (prima di qualunque modifica)"
Show-WouCurrentValues -Manifest $manifest -StructuredReader $accessors.StructuredReader

Write-WouSectionHeader "CONFERMA RICHIESTA"
Write-Host "Digita esattamente SCRIVI LIVE per procedere con la prima scrittura reale."
Write-Host "Qualunque altro input interrompe lo script senza modificare nulla."
$confirmation = Read-Host "Conferma"
if ($confirmation -ne 'SCRIVI LIVE') {
    Write-Host "Conferma non ricevuta - nessuna modifica effettuata. Uscita." -ForegroundColor Yellow
    exit 0
}

# ─────────────────────────────────────────────────────────────────────────────
Write-WouSectionHeader "FASE 1 - Adozione del dominio (sola lettura sulle 48 proprieta' reali)"
$domainDef = [PSCustomObject]@{
    Name          = $Script:WOU_BASELINE01_DOMAIN_NAME
    Properties    = @($manifest.Name)
    CaptureReader = $accessors.CaptureReader
}
$adoption = Invoke-WouDomainAdoption -StatePath $StatePath -AdoptionRoot $AdoptionRoot -DomainDefinition $domainDef
Write-Host ("Adoption Result: {0}   Reason: {1}" -f $adoption.Result, $adoption.Reason)
if ($adoption.Result -ne 'Adopted') {
    Write-Host "L'adozione non e' riuscita - lo script si ferma qui, nessuna delle 48 proprieta' e' stata toccata." -ForegroundColor Red
    exit 1
}

$stateNow = (Get-WinOptState -Path $StatePath).State
if ($null -eq $stateNow.CurrentProfile) {
    $stateNow.CurrentProfile = 'PERFORMANCE'
    Save-WinOptState -Path $StatePath -StateObject $stateNow | Out-Null
    Write-Host "Nessun CurrentProfile precedente: impostato 'PERFORMANCE' come punto di partenza del ciclo (nessuna proprieta' reale toccata da questa riga)."
}

# Ciclo completo sui tre profili, partendo dal CurrentProfile attuale.
$cycle = @(
    @('PERFORMANCE', 'BALANCED'),
    @('BALANCED', 'AGGRESSIVE'),
    @('AGGRESSIVE', 'PERFORMANCE')
)

$results = @()
$anyPartial = $false

foreach ($pair in $cycle) {
    Write-WouSectionHeader ("FASE - Applicazione del profilo {0} -> {1}" -f $pair[0], $pair[1])
    $plan = New-DomainPolicyPlan -Domain $Script:WOU_BASELINE01_DOMAIN_NAME -DesiredStateSchema $schema `
                -SourceProfile $pair[0] -TargetProfile $pair[1] -Reader $accessors.StructuredReader -AdoptionRoot $AdoptionRoot
    Write-Host "Piano calcolato (riepilogo):"
    Show-WouPlanPreview -Plan $plan

    $unknownRows = @($plan | Where-Object { $_.Action -eq 'Unknown' })
    if ($unknownRows.Count -gt 0) {
        Write-Host "Il piano contiene righe Unknown - lo script si ferma qui per prudenza, nessuna scrittura per questa fase." -ForegroundColor Red
        $unknownRows | ForEach-Object { Write-Host ("  {0}: {1}" -f $_.Property, $_.Reason) -ForegroundColor Red }
        break
    }

    $exec = Invoke-WouPlanExecution -Plan $plan -Writer $accessors.Writer -Reader $accessors.StructuredReader -AdoptionRoot $AdoptionRoot
    Show-WouExecutionResult -ExecResult $exec -Manifest $manifest
    $results += [PSCustomObject]@{ Transition = "$($pair[0])->$($pair[1])"; PlanOutcome = $exec.PlanOutcome }
    if ($exec.PlanOutcome -ne 'Success') { $anyPartial = $true }
}

# ─────────────────────────────────────────────────────────────────────────────
Write-WouSectionHeader "STATO FINALE"
Show-WouCurrentValues -Manifest $manifest -StructuredReader $accessors.StructuredReader

Write-WouSectionHeader "RIEPILOGO (nessun esito Partial viene nascosto)"
foreach ($r in $results) {
    $color = if ($r.PlanOutcome -eq 'Success') { 'Green' } else { 'Red' }
    Write-Host ("{0,-24} {1}" -f $r.Transition, $r.PlanOutcome) -ForegroundColor $color
}
if ($anyPartial) {
    Write-Host ""
    Write-Host "ATTENZIONE: almeno una fase del ciclo NON e' Success. Rivedi il dettaglio sopra prima di considerare il modulo pienamente affidabile su questa macchina." -ForegroundColor Red
} else {
    Write-Host ""
    Write-Host "Tutte le fasi del ciclo sono Success." -ForegroundColor Green
}
Write-Host ""
Write-Host "Nessun riavvio e' stato richiesto o eseguito da questo script."
Write-Host "L'AdoptionSnapshot resta disponibile sotto: $AdoptionRoot"
