#Requires -Version 5.1
<#
  WinOpt Unificata - Tests\Test-WindowsBaselinePilot-LIVE.ps1
  TASK 9 - Test manuale sul PC reale, con le 12 proprieta' vere del pilota.

  ═══════════════════════════════════════════════════════════════════════
  ATTENZIONE - QUESTO SCRIPT MODIFICA IMPOSTAZIONI REALI DI WINDOWS
  ═══════════════════════════════════════════════════════════════════════
  A differenza di tutti i test precedenti (TASK 1-8, dominio/registro
  fittizio; TASK 9 sandbox, path di test dedicato e disponibile), QUESTO
  SCRIPT tocca 12 valori REALI sotto HKCU (Explorer, ricerca, taskbar,
  suggerimenti di Windows, Advertising ID, sfondo del desktop). Vedi
  Domains\WindowsBaselineDomain.ps1 per l'elenco completo con le chiavi
  esatte.

  Cosa fa, in ordine:
    1. Mostra i valori CORRENTI di tutte e 12 le proprieta', prima di
       toccare qualunque cosa.
    2. Chiede conferma esplicita ("SCRIVI LIVE") prima della prima
       scrittura reale - nessuna modifica avviene prima di quella
       conferma testuale.
    3. Adotta il dominio (cattura AdoptionSnapshot, marker/hash) - questo
       passo NON modifica alcuna impostazione, legge soltanto.
    4. Applica il profilo PERFORMANCE, verifica.
    5. Applica il profilo BALANCED, verifica (esercitando anche il
       ripristino delle proprieta' che tornano Unmanaged).
    6. Mostra lo stato finale, confrontato con quello iniziale.

  Cosa NON fa:
    - Nessun riavvio, nessuna richiesta di riavvio.
    - Nessuna modifica fuori dalle 12 proprieta' del manifest.
    - Nessun tentativo automatico di "riparare" un fallimento - se una
      riga fallisce, lo script la segnala e prosegue con le altre (stessa
      semantica conservativa del TASK 6/7), senza rollback automatico.

  Come annullare manualmente, se necessario, DOPO l'esecuzione: lo stato
  di adozione (il valore di ciascuna proprieta' PRIMA di questo script)
  resta salvato nella AdoptionSnapshot sotto -AdoptionRoot. Rilanciare
  questo stesso script e scegliere il profilo BALANCED riporta le
  proprieta' Unmanaged in BALANCED al loro valore di adozione; le
  proprieta' Managed in entrambi i profili vanno invece esplicitamente
  riportate a mano se si desidera un valore diverso da quello di
  BALANCED (BALANCED e' stato scelto come profilo "meno invasivo" fra i
  due, ma resta comunque un profilo Managed per la maggior parte delle
  proprieta' - non un rollback completo, che e' esplicitamente fuori
  scope per questo TASK).
#>

[CmdletBinding()]
param(
    [string]$StatePath = (Join-Path $env:LOCALAPPDATA 'WinOpt\Pilot\winopt.state.json'),
    [string]$AdoptionRoot = (Join-Path $env:LOCALAPPDATA 'WinOpt\Pilot\Adoption')
)

Set-StrictMode -Version Latest
$ErrorActionPreference = 'Stop'

. (Join-Path $PSScriptRoot '..\Domains\WindowsBaselineDomain.ps1')
. (Join-Path $PSScriptRoot '..\Core\PlanExecutor.ps1')
. (Join-Path $PSScriptRoot '..\Core\PolicyEngine.ps1')
. (Join-Path $PSScriptRoot '..\Core\DomainAdoptionWorkflow.ps1')

function Write-WouSectionHeader {
    param([string]$Text)
    Write-Host ""
    Write-Host ("=" * 70) -ForegroundColor DarkGray
    Write-Host $Text -ForegroundColor Yellow
    Write-Host ("=" * 70) -ForegroundColor DarkGray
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
        Write-Host ("  {0,-42} = {1}" -f $entry.Name, $display)
    }
}

function Show-WouPlanPreview {
    param([object[]]$Plan)
    foreach ($row in $Plan) {
        Write-Host ("  {0,-42} {1,-10}->{2,-10} {3}" -f $row.Property, $row.SourceManagementState, $row.TargetManagementState, $row.Action)
    }
}

function Show-WouExecutionResult {
    <#
      TASK 9A: per ogni riga NON riuscita, stampa esplicitamente Property,
      ExecutionOutcome, Reason, ErrorMessage estratto e il path/valore di
      registro coinvolto - non piu' solo "WriteFailed" senza causa. Reason
      contiene gia' il messaggio d'eccezione reale (scritto da
      PlanExecutor.ps1/TASK 6, invariato) - il problema nella versione
      precedente di questo script era che non veniva mai mostrato.
    #>
    param($ExecResult, [object[]]$Manifest)
    Write-Host ("PlanOutcome: {0}" -f $ExecResult.PlanOutcome) -ForegroundColor $(if ($ExecResult.PlanOutcome -eq 'Success') { 'Green' } else { 'Red' })
    $successOutcomes = @('NoOp', 'Applied', 'Restored')
    foreach ($row in $ExecResult.Rows) {
        $isSuccess = $successOutcomes -contains $row.ExecutionOutcome
        $color = if ($isSuccess) { if ($row.ExecutionOutcome -eq 'NoOp') { 'DarkGray' } else { 'Green' } } else { 'Red' }
        Write-Host ("  {0,-42} {1}" -f $row.Property, $row.ExecutionOutcome) -ForegroundColor $color

        if (-not $isSuccess) {
            $entry = Get-WouManifestEntry -Manifest $Manifest -Name $row.Property
            $regRef = if ($entry) { "$($entry.Hive):\$($entry.Path)\$($entry.ValueName) ($($entry.RegType))" } else { '(proprieta'' non trovata nel manifest)' }

            $errorMessageText = $row.Reason
            if ($row.Reason -match '^[A-Z_]+:(.*)$') { $errorMessageText = $Matches[1] }

            Write-Host ("      Reason:        {0}" -f $row.Reason) -ForegroundColor Red
            Write-Host ("      ErrorMessage:  {0}" -f $errorMessageText) -ForegroundColor Red
            Write-Host ("      Registry:      {0}" -f $regRef) -ForegroundColor Red
        }
    }
}

# ─────────────────────────────────────────────────────────────────────────────
Write-WouSectionHeader "WinOpt Unificata - Pilota WindowsBaselineDomain (TASK 9) - modalita' LIVE"
Write-Host "Questo script modifichera' impostazioni REALI di Windows sotto HKCU."
Write-Host "Nessuna scrittura avverra' prima della conferma esplicita richiesta piu' sotto."
Write-Host "State file:      $StatePath"
Write-Host "Adoption root:   $AdoptionRoot"

$manifest = Get-WouBaselinePilotManifest
$accessors = New-WouRegistryDomainAccessors -Manifest $manifest
$schema = Get-WouBaselinePilotDesiredStateSchema -Manifest $manifest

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
Write-WouSectionHeader "FASE 1 - Adozione del dominio (sola lettura + scrittura di AdoptionSnapshot/State, NON delle 12 proprieta' reali)"
$domainDef = [PSCustomObject]@{
    Name          = $Script:WOU_BASELINE_DOMAIN_NAME
    Properties    = @($manifest.Name)
    CaptureReader = $accessors.CaptureReader
}
$adoption = Invoke-WouDomainAdoption -StatePath $StatePath -AdoptionRoot $AdoptionRoot -DomainDefinition $domainDef
Write-Host ("Adoption Result: {0}   Reason: {1}" -f $adoption.Result, $adoption.Reason)
if ($adoption.Result -ne 'Adopted') {
    Write-Host "L'adozione non e' riuscita - lo script si ferma qui, nessuna delle 12 proprieta' e' stata toccata." -ForegroundColor Red
    exit 1
}

# Se questa e' la prima esecuzione, lo State Store non ha ancora un
# CurrentProfile: lo trattiamo come profilo di partenza "BALANCED" per
# poter calcolare un primo piano (non esiste ancora un vero FirstRun
# globale in questo TASK - e' esplicitamente fuori scope).
$stateNow = (Get-WinOptState -Path $StatePath).State
if ($null -eq $stateNow.CurrentProfile) {
    $stateNow.CurrentProfile = 'BALANCED'
    Save-WinOptState -Path $StatePath -StateObject $stateNow | Out-Null
    Write-Host "Nessun CurrentProfile precedente: impostato 'BALANCED' come punto di partenza (nessuna proprieta' reale toccata da questa riga)."
}

# ─────────────────────────────────────────────────────────────────────────────
Write-WouSectionHeader "FASE 2 - Applicazione del profilo PERFORMANCE"
$planToPerf = New-DomainPolicyPlan -Domain $Script:WOU_BASELINE_DOMAIN_NAME -DesiredStateSchema $schema `
                  -SourceProfile 'BALANCED' -TargetProfile 'PERFORMANCE' -Reader $accessors.StructuredReader -AdoptionRoot $AdoptionRoot
Write-Host "Piano calcolato:"
Show-WouPlanPreview -Plan $planToPerf

$unknownRows = @($planToPerf | Where-Object { $_.Action -eq 'Unknown' })
if ($unknownRows.Count -gt 0) {
    Write-Host "Il piano contiene righe Unknown - lo script si ferma qui per prudenza, nessuna scrittura." -ForegroundColor Red
    $unknownRows | ForEach-Object { Write-Host ("  {0}: {1}" -f $_.Property, $_.Reason) -ForegroundColor Red }
    exit 1
}

$execPerf = Invoke-WouPlanExecution -Plan $planToPerf -Writer $accessors.Writer -Reader $accessors.StructuredReader -AdoptionRoot $AdoptionRoot
Show-WouExecutionResult -ExecResult $execPerf -Manifest $manifest

# ─────────────────────────────────────────────────────────────────────────────
Write-WouSectionHeader "STATO DOPO PERFORMANCE"
Show-WouCurrentValues -Manifest $manifest -StructuredReader $accessors.StructuredReader

# ─────────────────────────────────────────────────────────────────────────────
Write-WouSectionHeader "FASE 3 - Applicazione del profilo BALANCED (ripristina le proprieta' che diventano Unmanaged)"
$planToBalanced = New-DomainPolicyPlan -Domain $Script:WOU_BASELINE_DOMAIN_NAME -DesiredStateSchema $schema `
                      -SourceProfile 'PERFORMANCE' -TargetProfile 'BALANCED' -Reader $accessors.StructuredReader -AdoptionRoot $AdoptionRoot
Write-Host "Piano calcolato:"
Show-WouPlanPreview -Plan $planToBalanced

$unknownRows2 = @($planToBalanced | Where-Object { $_.Action -eq 'Unknown' })
if ($unknownRows2.Count -gt 0) {
    Write-Host "Il piano contiene righe Unknown - lo script si ferma qui per prudenza, nessuna scrittura ulteriore." -ForegroundColor Red
    $unknownRows2 | ForEach-Object { Write-Host ("  {0}: {1}" -f $_.Property, $_.Reason) -ForegroundColor Red }
    exit 1
}

$execBalanced = Invoke-WouPlanExecution -Plan $planToBalanced -Writer $accessors.Writer -Reader $accessors.StructuredReader -AdoptionRoot $AdoptionRoot
Show-WouExecutionResult -ExecResult $execBalanced -Manifest $manifest

# ─────────────────────────────────────────────────────────────────────────────
Write-WouSectionHeader "STATO FINALE (dopo il ritorno a BALANCED)"
Show-WouCurrentValues -Manifest $manifest -StructuredReader $accessors.StructuredReader

Write-WouSectionHeader "RIEPILOGO"
Write-Host ("PERFORMANCE:  {0}" -f $execPerf.PlanOutcome)
Write-Host ("BALANCED:     {0}" -f $execBalanced.PlanOutcome)
Write-Host ""
Write-Host "Nessun riavvio e' stato richiesto o eseguito da questo script."
Write-Host "L'AdoptionSnapshot resta disponibile sotto: $AdoptionRoot"
