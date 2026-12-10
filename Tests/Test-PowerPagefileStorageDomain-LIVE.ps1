#Requires -Version 5.1
<#
  WinOpt Unificata - Tests\Test-PowerPagefileStorageDomain-LIVE.ps1
  TASK 14 - Test manuale sul PC reale, con le 4 proprieta' vere del dominio
  Power/Pagefile/Storage, sui tre profili PERFORMANCE / BALANCED /
  AGGRESSIVE (identici fra loro - dipendono solo dal tipo di macchina).

  ═══════════════════════════════════════════════════════════════════════
  ATTENZIONE - QUESTO SCRIPT MODIFICA IMPOSTAZIONI REALI DI SISTEMA
  ═══════════════════════════════════════════════════════════════════════
  Richiede privilegi di amministratore.

  Effetti reali delle 4 proprieta':
    Power.Plan             - cambia il piano di alimentazione attivo.
                              Reversibile immediatamente, nessun riavvio.
    Power.HibernateEnabled - su desktop, disattiva l'ibernazione
                              (elimina hiberfil.sys, libera spazio disco,
                              disattiva anche Fast Startup). Reversibile
                              via "powercfg /hibernate on". Su laptop:
                              Unmanaged, mai toccata.
    Pagefile.Mode           - attiva la gestione automatica Windows del
                              pagefile. L'EFFETTO PRATICO (ridimensionamento
                              reale del file di paging) e' al PROSSIMO
                              RIAVVIO - lo script lo segnala chiaramente,
                              mai un falso Success sull'effetto immediato.
    Storage.TRIM            - riabilita TRIM (fsutil) SOLO se un SSD/NVMe
                              e' rilevato. Su un sistema senza SSD/NVMe,
                              risulta NotApplicable: nessuna regola cieca
                              applicata a un HDD.

  Cosa fa, in ordine:
    1. Verifica i privilegi di amministratore.
    2. Rileva laptop/desktop e mostra i target risultanti.
    3. Mostra i valori CORRENTI delle 4 proprieta'.
    4. Chiede conferma esplicita ("SCRIVI LIVE").
    5. Adotta il dominio (cattura AdoptionSnapshot, sola lettura).
    6. Applica in sequenza PERFORMANCE -> BALANCED -> AGGRESSIVE ->
       PERFORMANCE, verificando dopo ciascun passo.
    7. Mostra lo stato finale, segnalando esplicitamente quali proprieta'
       richiedono un riavvio per l'effetto pratico pieno.

  Cosa NON fa: non riavvia mai la macchina; non crea nuovi power scheme
  (powercfg /duplicatescheme); non scrive mai dimensioni di pagefile
  Custom (nessun default congelato); non applica mai TRIM su un sistema
  senza SSD/NVMe rilevato.
#>

[CmdletBinding()]
param(
    [string]$StatePath = (Join-Path $env:LOCALAPPDATA 'WinOpt\PowerPagefileStorage\winopt.state.json'),
    [string]$AdoptionRoot = (Join-Path $env:LOCALAPPDATA 'WinOpt\PowerPagefileStorage\Adoption')
)

Set-StrictMode -Version Latest
$ErrorActionPreference = 'Stop'

. (Join-Path $PSScriptRoot '..\Domains\PowerPagefileStorageDomain.ps1')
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
        Write-Host ("  {0,-24} = {1}" -f $entry.Name, $display)
    }
}

function Show-WouPlanPreview {
    param([object[]]$Plan)
    foreach ($row in $Plan) {
        Write-Host ("  {0,-24} {1,-10}->{2,-10} {3}" -f $row.Property, $row.SourceManagementState, $row.TargetManagementState, $row.Action)
    }
}

function Show-WouExecutionResult {
    param($ExecResult)
    $outcomeColor = if ($ExecResult.PlanOutcome -eq 'Success') { 'Green' } else { 'Red' }
    Write-Host ("PlanOutcome: {0}" -f $ExecResult.PlanOutcome) -ForegroundColor $outcomeColor
    if ($ExecResult.PlanOutcome -ne 'Success') {
        Write-Host "  ATTENZIONE: non e' Success - nessun esito viene nascosto." -ForegroundColor Red
    }
    $okOutcomes = @('NoOp', 'Applied', 'Restored', 'NotApplicable')
    foreach ($row in $ExecResult.Rows) {
        $isOk = $okOutcomes -contains $row.ExecutionOutcome
        $color = if (-not $isOk) { 'Red' } elseif ($row.ExecutionOutcome -eq 'NoOp') { 'DarkGray' } elseif ($row.ExecutionOutcome -eq 'NotApplicable') { 'DarkYellow' } else { 'Green' }
        Write-Host ("  {0,-24} {1}" -f $row.Property, $row.ExecutionOutcome) -ForegroundColor $color
        if ($isOk -and $row.ExecutionOutcome -eq 'Applied' -and $Script:WOU_PPS_REQUIRES_REBOOT_FOR_FULL_EFFECT -contains $row.Property) {
            Write-Host "      -> scritto e verificato ora; l'effetto PRATICO pieno richiede un riavvio (non eseguito da questo script)." -ForegroundColor Yellow
        }
        if (-not $isOk) {
            $errorMessageText = $row.Reason
            if ($row.Reason -match '^[A-Z_]+:(.*)$') { $errorMessageText = $Matches[1] }
            Write-Host ("      Reason:        {0}" -f $row.Reason) -ForegroundColor Red
            Write-Host ("      ErrorMessage:  {0}" -f $errorMessageText) -ForegroundColor Red
        }
    }
}

# ─────────────────────────────────────────────────────────────────────────────
Write-WouSectionHeader "WinOpt Unificata - Power/Pagefile/Storage Domain reale (TASK 14) - modalita' LIVE"

if (-not (Test-WouIsElevated)) {
    Write-Host "ERRORE: privilegi di amministratore richiesti." -ForegroundColor Red
    exit 1
}
Write-Host "Sessione elevata: OK."

$isLaptop = Test-WouIsLaptopMachine
Write-Host ("Tipo macchina rilevato: {0}" -f $(if ($isLaptop) { 'LAPTOP' } else { 'DESKTOP' }))
if ($isLaptop) {
    Write-Host "  -> Power Plan target: Balanced. Hibernate: Unmanaged (mai toccata su laptop)."
} else {
    $ultimatePresent = Test-WouPowerSchemeExists -Guid $Script:WOU_GUID_ULTIMATE
    Write-Host ("  -> Power Plan target: {0}. Hibernate: verra' disattivata se attiva." -f $(if ($ultimatePresent) { 'Ultimate Performance (gia'' presente)' } else { 'High Performance (Ultimate non presente - non ne verra'' creato uno nuovo)' }))
}
Write-Host "Questo script NON riavvia mai la macchina. Pagefile.Mode richiede un riavvio per l'effetto pratico pieno (segnalato esplicitamente)."

$manifest = Get-WouPowerPagefileStorageManifest
$accessors = New-WouPowerPagefileStorageDomainAccessors
$schema = Get-WouPowerPagefileStorageDesiredStateSchema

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
Write-WouSectionHeader "FASE 1 - Adozione del dominio (sola lettura sulle 4 proprieta' reali)"
$domainDef = [PSCustomObject]@{
    Name          = $Script:WOU_PPS_DOMAIN_NAME
    Properties    = Get-WouPowerPagefileStoragePropertyNames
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
    $plan = New-DomainPolicyPlan -Domain $Script:WOU_PPS_DOMAIN_NAME -DesiredStateSchema $schema `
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
    Show-WouExecutionResult -ExecResult $exec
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
Write-Host "Nessun riavvio e' stato eseguito da questo script."
Write-Host "Se Pagefile.Mode e' stato applicato, l'effetto pratico pieno richiede un riavvio manuale (quando preferisci)."
Write-Host "L'AdoptionSnapshot resta disponibile sotto: $AdoptionRoot"
