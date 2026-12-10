#Requires -Version 5.1
<#
  WinOpt Unificata - Tests\Test-SecurityDomain-LIVE.ps1
  TASK 13 - Test manuale sul PC reale, con le 9 proprieta' vere del
  Security/Defender Domain, sui tre profili PERFORMANCE / BALANCED /
  AGGRESSIVE (identici fra loro tranne CFA, sempre Unmanaged).

  ═══════════════════════════════════════════════════════════════════════
  ATTENZIONE - QUESTO SCRIPT MODIFICA IMPOSTAZIONI DI SICUREZZA REALI
  ═══════════════════════════════════════════════════════════════════════
  Richiede privilegi di amministratore. Applica SOLO le proprieta' del
  manifest, tutte nella direzione che MANTIENE o RAFFORZA la protezione
  (mai una disattivazione di Defender/firewall). Non tocca ASR (escluso,
  vedi Domains\SecurityDomain.ps1) ne' Controlled Folder Access (presente
  ma mai Managed in questo TASK). Non tenta MAI di scrivere se Tamper
  Protection risulta attiva - lo script rileva e segnala, non aggira.

  Cosa fa, in ordine:
    1. Verifica i privilegi di amministratore.
    2. Verifica la disponibilita' del modulo Defender e lo stato di Tamper
       Protection (informativo).
    3. Mostra i valori CORRENTI delle 9 proprieta'.
    4. Chiede conferma esplicita ("SCRIVI LIVE").
    5. Adotta il dominio (cattura AdoptionSnapshot, sola lettura).
    6. Applica in sequenza PERFORMANCE -> BALANCED -> AGGRESSIVE ->
       PERFORMANCE, verificando dopo ciascun passo.
    7. Mostra lo stato finale e un riepilogo che non nasconde Partial.

  Cosa NON fa: non disabilita mai Defender o il firewall; non tocca ASR;
  non gestisce mai attivamente Controlled Folder Access; non richiede o
  esegue mai un riavvio; non tenta workaround se Tamper Protection blocca
  una scrittura.
#>

[CmdletBinding()]
param(
    [string]$StatePath = (Join-Path $env:LOCALAPPDATA 'WinOpt\Security\winopt.state.json'),
    [string]$AdoptionRoot = (Join-Path $env:LOCALAPPDATA 'WinOpt\Security\Adoption')
)

Set-StrictMode -Version Latest
$ErrorActionPreference = 'Stop'

. (Join-Path $PSScriptRoot '..\Domains\SecurityDomain.ps1')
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
        Write-Host ("  {0,-36} = {1}" -f $entry.Name, $display)
    }
}

function Show-WouPlanPreview {
    param([object[]]$Plan)
    foreach ($row in $Plan) {
        Write-Host ("  {0,-36} {1,-10}->{2,-10} {3}" -f $row.Property, $row.SourceManagementState, $row.TargetManagementState, $row.Action)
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
        Write-Host ("  {0,-36} {1}" -f $row.Property, $row.ExecutionOutcome) -ForegroundColor $color
        if (-not $isOk) {
            $errorMessageText = $row.Reason
            if ($row.Reason -match '^[A-Z_]+:(.*)$') { $errorMessageText = $Matches[1] }
            Write-Host ("      Reason:        {0}" -f $row.Reason) -ForegroundColor Red
            Write-Host ("      ErrorMessage:  {0}" -f $errorMessageText) -ForegroundColor Red
            if ($row.Reason -like '*TAMPER_PROTECTION_ACTIVE*') {
                Write-Host "      -> Tamper Protection attiva: WinOpt non tenta workaround. Gestisci da Sicurezza di Windows se necessario." -ForegroundColor Yellow
            }
        }
    }
}

# ─────────────────────────────────────────────────────────────────────────────
Write-WouSectionHeader "WinOpt Unificata - Security/Defender Domain reale (TASK 13) - modalita' LIVE"

if (-not (Test-WouIsElevated)) {
    Write-Host "ERRORE: privilegi di amministratore richiesti." -ForegroundColor Red
    exit 1
}
Write-Host "Sessione elevata: OK."
Write-Host "Questo script applica SOLO impostazioni che mantengono o rafforzano la protezione."
Write-Host "ASR escluso (nessun elenco regole congelato nella fonte). Controlled Folder Access presente ma mai gestito attivamente."

if (-not (Test-WouDefenderModuleAvailable)) {
    Write-Host "Modulo Defender (Get-MpPreference) non disponibile su questo sistema." -ForegroundColor Yellow
    Write-Host "Le proprieta' Mp-based risulteranno NotApplicable - solo SmartScreen (registro) sara' gestibile." -ForegroundColor Yellow
} else {
    $tamper = Test-WouTamperProtectionActive
    Write-Host ("Tamper Protection: {0}" -f $(if ($null -eq $tamper) { 'non determinabile' } else { $tamper }))
    if ($tamper -eq $true) {
        Write-Host "Tamper Protection e' ATTIVA: le proprieta' Defender (non SmartScreen) risulteranno WriteFailed per progetto - nessun tentativo di aggirarla." -ForegroundColor Yellow
    }
}

$manifest = Get-WouSecurityRawTable
$accessors = New-WouSecurityDomainAccessors
$schema = Get-WouSecurityDesiredStateSchema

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
Write-WouSectionHeader "FASE 1 - Adozione del dominio (sola lettura sulle 9 proprieta' reali)"
$domainDef = [PSCustomObject]@{
    Name          = $Script:WOU_SECURITY_DOMAIN_NAME
    Properties    = Get-WouSecurityPropertyNames
    CaptureReader = $accessors.CaptureReader
}
$adoption = Invoke-WouDomainAdoption -StatePath $StatePath -AdoptionRoot $AdoptionRoot -DomainDefinition $domainDef
Write-Host ("Adoption Result: {0}   Reason: {1}" -f $adoption.Result, $adoption.Reason)
if ($adoption.Result -ne 'Adopted') {
    Write-Host "L'adozione non e' riuscita - nessuna proprieta' e' stata toccata." -ForegroundColor Red
    exit 1
}

$stateNow = (Get-WinOptState -Path $StatePath).State
if ($null -eq $stateNow.CurrentProfile) {
    $stateNow.CurrentProfile = 'PERFORMANCE'
    Save-WinOptState -Path $StatePath -StateObject $stateNow | Out-Null
    Write-Host "Nessun CurrentProfile precedente: impostato 'PERFORMANCE' come punto di partenza (nessuna proprieta' reale toccata da questa riga)."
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
    $plan = New-DomainPolicyPlan -Domain $Script:WOU_SECURITY_DOMAIN_NAME -DesiredStateSchema $schema `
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
Write-Host "Nessun riavvio e' stato richiesto o eseguito da questo script."
Write-Host "Defender e firewall restano pienamente attivi e funzionanti."
Write-Host "L'AdoptionSnapshot resta disponibile sotto: $AdoptionRoot"
