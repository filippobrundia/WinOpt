#Requires -Version 5.1
<#
  WinOpt Unificata - Tests\Test-ServicesDomain-LIVE.ps1
  TASK 11 - Test manuale sul PC reale, con i 15 servizi veri del dominio,
  sui tre profili PERFORMANCE / BALANCED / AGGRESSIVE.

  ═══════════════════════════════════════════════════════════════════════
  ATTENZIONE - QUESTO SCRIPT MODIFICA SERVIZI REALI DI WINDOWS
  ═══════════════════════════════════════════════════════════════════════
  Richiede privilegi di amministratore (tutti i servizi Windows vivono
  sotto HKLM e Set-Service/Start-Service/Stop-Service li richiedono).
  Lo script verifica l'elevazione all'avvio e si ferma subito, senza
  toccare nulla, se non eseguito come amministratore.

  Servizi coinvolti (15, vedi Domains\ServicesDomain.ps1 per i dettagli e
  le motivazioni): DiagTrack, dmwappushservice, SysMain, WerSvc,
  MapsBroker, RemoteRegistry, DPS, PcaSvc, XblAuthManager, XblGameSave,
  XboxGipSvc, XboxNetApiSvc, WSearch, WMPNetworkSvc, RetailDemo.

  ESCLUSI DELIBERATAMENTE (vedi Domains\ServicesDomain.ps1, blocklist):
  BDESVC (BitLocker), TermService/UmRdpService/SessionEnv (Remote
  Desktop), WbioSrvc (Windows Hello biometrico), oltre a una blocklist
  strutturale di servizi realmente critici (RPC, DCOM, rete di base,
  Defender, ecc.) mai gestibile indipendentemente dal manifest.

  Cosa fa, in ordine:
    1. Verifica i privilegi di amministratore.
    2. Mostra la lista dei 15 servizi coinvolti.
    3. Mostra lo stato CORRENTE (StartType + Status) di ciascuno.
    4. Chiede conferma esplicita ("SCRIVI LIVE").
    5. Adotta il dominio (cattura AdoptionSnapshot, sola lettura).
    6. Applica in sequenza PERFORMANCE -> BALANCED -> AGGRESSIVE ->
       PERFORMANCE, verificando dopo ciascun passo.
    7. Mostra lo stato finale e un riepilogo che non nasconde un
       eventuale esito Partial, ne' righe NotApplicable/Unknown.

  Cosa NON fa: nessun riavvio; nessuna modifica a servizi fuori dai 15
  del manifest; nessun tentativo automatico di "riparare" un fallimento.
#>

[CmdletBinding()]
param(
    [string]$StatePath = (Join-Path $env:LOCALAPPDATA 'WinOpt\Services\winopt.state.json'),
    [string]$AdoptionRoot = (Join-Path $env:LOCALAPPDATA 'WinOpt\Services\Adoption')
)

Set-StrictMode -Version Latest
$ErrorActionPreference = 'Stop'

. (Join-Path $PSScriptRoot '..\Domains\ServicesDomain.ps1')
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

function Show-WouServiceList {
    param([string[]]$ServiceNames)
    foreach ($n in $ServiceNames) { Write-Host "  - $n" }
}

function Show-WouCurrentValues {
    param([object[]]$Manifest, [scriptblock]$StructuredReader)
    foreach ($entry in $Manifest) {
        $r = & $StructuredReader $entry.Name
        $display = switch ($r.Status) {
            'Found'         { $r.Value }
            'NotApplicable' { '(servizio non installato)' }
            'ReadError'     { "(non leggibile: $($r.ErrorMessage))" }
            default         { "($($r.Status))" }
        }
        Write-Host ("  {0,-34} = {1}" -f $entry.Name, $display)
    }
}

function Show-WouPlanPreview {
    param([object[]]$Plan)
    $byAction = $Plan | Group-Object Action
    foreach ($g in $byAction) { Write-Host ("  {0}: {1}" -f $g.Name, $g.Count) }
    $interesting = $Plan | Where-Object { $_.Action -notin @('NoOp') }
    foreach ($row in $interesting) {
        Write-Host ("    {0,-34} {1,-10}->{2,-10} {3}" -f $row.Property, $row.SourceManagementState, $row.TargetManagementState, $row.Action)
    }
}

function Show-WouExecutionResult {
    param($ExecResult, [object[]]$Manifest, [string[]]$ServiceNames)
    $outcomeColor = if ($ExecResult.PlanOutcome -eq 'Success') { 'Green' } else { 'Red' }
    Write-Host ("PlanOutcome: {0}" -f $ExecResult.PlanOutcome) -ForegroundColor $outcomeColor
    if ($ExecResult.PlanOutcome -ne 'Success') {
        Write-Host "  ATTENZIONE: non e' Success - vedi dettaglio sotto, nessun esito viene nascosto." -ForegroundColor Red
    }

    $okOutcomes = @('NoOp', 'Applied', 'Restored', 'NotApplicable')
    $failedRows = @($ExecResult.Rows | Where-Object { $okOutcomes -notcontains $_.ExecutionOutcome })
    $okRows     = @($ExecResult.Rows | Where-Object { $okOutcomes -contains $_.ExecutionOutcome -and $_.ExecutionOutcome -ne 'NoOp' })

    Write-Host ("  Righe totali: {0}   OK/NotApplicable/NoOp: {1}   Problematiche: {2}" -f $ExecResult.Rows.Count, ($ExecResult.Rows.Count - $failedRows.Count), $failedRows.Count)

    foreach ($row in $okRows) {
        $color = if ($row.ExecutionOutcome -eq 'NotApplicable') { 'DarkYellow' } else { 'Green' }
        Write-Host ("  OK   {0,-34} {1}" -f $row.Property, $row.ExecutionOutcome) -ForegroundColor $color
    }
    foreach ($row in $failedRows) {
        $errorMessageText = $row.Reason
        if ($row.Reason -match '^[A-Z_]+:(.*)$') { $errorMessageText = $Matches[1] }
        Write-Host ("  FAIL {0,-34} {1}" -f $row.Property, $row.ExecutionOutcome) -ForegroundColor Red
        Write-Host ("       Reason:       {0}" -f $row.Reason) -ForegroundColor Red
        Write-Host ("       ErrorMessage: {0}" -f $errorMessageText) -ForegroundColor Red
    }
}

# ─────────────────────────────────────────────────────────────────────────────
Write-WouSectionHeader "WinOpt Unificata - Services Domain reale (TASK 11) - modalita' LIVE"

if (-not (Test-WouIsElevated)) {
    Write-Host "ERRORE: privilegi di amministratore richiesti (tutti i servizi Windows vivono sotto HKLM)." -ForegroundColor Red
    Write-Host "Riavvia questo script da una sessione PowerShell 'Esegui come amministratore'. Nessuna modifica effettuata." -ForegroundColor Red
    exit 1
}
Write-Host "Sessione elevata: OK."

$serviceNames = Get-WouServicesServiceNames
$manifest = Get-WouServicesPropertyNames | ForEach-Object { [PSCustomObject]@{ Name = $_ } }
$accessors = New-WouServiceDomainAccessors -ServiceNames $serviceNames
$schema = Get-WouServicesDesiredStateSchema

Write-WouSectionHeader ("SERVIZI COINVOLTI ({0})" -f $serviceNames.Count)
Show-WouServiceList -ServiceNames $serviceNames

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
Write-WouSectionHeader "FASE 1 - Adozione del dominio (sola lettura sui servizi reali)"
$domainDef = [PSCustomObject]@{
    Name          = $Script:WOU_SERVICES_DOMAIN_NAME
    Properties    = Get-WouServicesPropertyNames
    CaptureReader = $accessors.CaptureReader
}
$adoption = Invoke-WouDomainAdoption -StatePath $StatePath -AdoptionRoot $AdoptionRoot -DomainDefinition $domainDef
Write-Host ("Adoption Result: {0}   Reason: {1}" -f $adoption.Result, $adoption.Reason)
if ($adoption.Result -ne 'Adopted') {
    Write-Host "L'adozione non e' riuscita - lo script si ferma qui, nessun servizio e' stato toccato." -ForegroundColor Red
    exit 1
}

$stateNow = (Get-WinOptState -Path $StatePath).State
if ($null -eq $stateNow.CurrentProfile) {
    $stateNow.CurrentProfile = 'PERFORMANCE'
    Save-WinOptState -Path $StatePath -StateObject $stateNow | Out-Null
    Write-Host "Nessun CurrentProfile precedente: impostato 'PERFORMANCE' come punto di partenza del ciclo (nessun servizio reale toccato da questa riga)."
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
    $plan = New-DomainPolicyPlan -Domain $Script:WOU_SERVICES_DOMAIN_NAME -DesiredStateSchema $schema `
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
    Show-WouExecutionResult -ExecResult $exec -Manifest $manifest -ServiceNames $serviceNames
    $results += [PSCustomObject]@{ Transition = "$($pair[0])->$($pair[1])"; PlanOutcome = $exec.PlanOutcome }
    if ($exec.PlanOutcome -ne 'Success') { $anyProblem = $true }
}

# ─────────────────────────────────────────────────────────────────────────────
Write-WouSectionHeader "STATO FINALE"
Show-WouCurrentValues -Manifest $manifest -StructuredReader $accessors.StructuredReader

Write-WouSectionHeader "RIEPILOGO (nessun esito viene nascosto)"
foreach ($r in $results) {
    $color = if ($r.PlanOutcome -eq 'Success') { 'Green' } else { 'Red' }
    Write-Host ("{0,-24} {1}" -f $r.Transition, $r.PlanOutcome) -ForegroundColor $color
}
if ($anyProblem) {
    Write-Host ""
    Write-Host "ATTENZIONE: almeno una fase del ciclo NON e' Success. Rivedi il dettaglio sopra." -ForegroundColor Red
} else {
    Write-Host ""
    Write-Host "Tutte le fasi del ciclo sono Success." -ForegroundColor Green
}
Write-Host ""
Write-Host "Nessun riavvio e' stato richiesto o eseguito da questo script."
Write-Host "L'AdoptionSnapshot resta disponibile sotto: $AdoptionRoot"
