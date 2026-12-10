#Requires -Version 5.1
<#
  WinOpt Unificata - Tests\Test-ServicesDomain-WSearch-LIVE.ps1
  TASK 20I - Test manuale dedicato SOLO a WSearch, il servizio con
  evidenza reale del bug di ordering (AGGRESSIVE->PERFORMANCE ha prodotto
  WriteFailed: "impossibile avviare il servizio, StartType e' ancora
  Disabled" - causa: Core\PolicyEngine.ps1 itera un hashtable non
  ordinato, l'ordine StartType-prima-di-Status dichiarato nella tabella
  si perdeva; fix: Sort-WouServicesPlanRows, TASK 20I).

  Usa ESCLUSIVAMENTE il Writer/Reader REALI del dominio
  (New-WouServiceDomainAccessors) e Sort-WouServicesPlanRows (la stessa
  funzione di produzione) - MAI un comando sc.exe/Set-Service scritto a
  mano qui, cosi' questo LIVE valida esattamente il percorso che GUI/CLI
  eseguirebbero.

  ═══════════════════════════════════════════════════════════════════════
  NON ASSUME UNO STATO INIZIALE PULITO (TASK 20I §9): al momento della
  scrittura di questo test, la macchina reale risultava
  StartType=Automatic, Status=Stopped (non Automatic+Running) a causa del
  Partial precedente - questo script LEGGE lo stato iniziale reale,
  qualunque esso sia, e lo usa come riferimento per il ripristino finale -
  mai un valore presunto a priori.
  ═══════════════════════════════════════════════════════════════════════

  Ciclo eseguito: [stato iniziale reale] -> Disabled/Stopped ->
  Automatic/Running (il passaggio che falliva - deve riuscire al PRIMO
  tentativo, nessun "esegui due volte") -> ripristino allo stato iniziale.
#>

Set-StrictMode -Version Latest
$ErrorActionPreference = 'Stop'

. (Join-Path $PSScriptRoot '..\Domains\ServicesDomain.ps1')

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

function Get-WouWSearchState {
    param($Accessors)
    $st = & $Accessors.StructuredReader 'Svc.WSearch.StartType'
    $ss = & $Accessors.StructuredReader 'Svc.WSearch.Status'
    return [PSCustomObject]@{ StartType = $st.Value; StartTypeStatus = $st.Status; Status = $ss.Value; StatusStatus = $ss.Status }
}

function Invoke-WouWSearchTransition {
    <#
      Applica UNA transizione (StartType/Status target) usando il Writer
      REALE del dominio, nell'ordine deciso da Sort-WouServicesPlanRows -
      la STESSA funzione di produzione, non una copia riscritta qui.
    #>
    param($Accessors, [string]$TargetStartType, [string]$TargetStatus)

    $planRows = @(
        [PSCustomObject]@{ Domain = $Script:WOU_SERVICES_DOMAIN_NAME; Property = 'Svc.WSearch.StartType'; Action = 'ApplyDesired'; DesiredValue = $TargetStartType }
        [PSCustomObject]@{ Domain = $Script:WOU_SERVICES_DOMAIN_NAME; Property = 'Svc.WSearch.Status'; Action = 'ApplyDesired'; DesiredValue = $TargetStatus }
    )
    $ordered = @(Sort-WouServicesPlanRows -PlanRows $planRows)
    Write-Host ("  Ordine applicato: {0}" -f (($ordered | ForEach-Object { $_.Property }) -join ' -> ')) -ForegroundColor DarkGray

    foreach ($row in $ordered) {
        try {
            & $Accessors.Writer $row.Property $row.DesiredValue
        } catch {
            Write-Host ("  WriteFailed su {0}: {1}" -f $row.Property, $_.Exception.Message) -ForegroundColor Red
            return $false
        }
    }
    return $true
}

# ─────────────────────────────────────────────────────────────────────────────
Write-WouSectionHeader "WinOpt Unificata - WSearch ordering (TASK 20I) - modalita' LIVE"

if (-not (Test-WouIsElevated)) {
    Write-Host "ATTENZIONE: sessione non elevata - la gestione dei servizi richiede privilegi di amministratore." -ForegroundColor Yellow
}

$accessors = New-WouServiceDomainAccessors -ServiceNames @('WSearch')

# ─────────────────────────────────────────────────────────────────────────────
# 1. Stato iniziale REALE (qualunque esso sia)
# ─────────────────────────────────────────────────────────────────────────────
Write-WouSectionHeader "STATO INIZIALE REALE"
$initial = Get-WouWSearchState -Accessors $accessors
Write-Host ("WSearch attuale: StartType={0} (Status lettura={1})   Status={2} (Status lettura={3})" -f $initial.StartType, $initial.StartTypeStatus, $initial.Status, $initial.StatusStatus)
if ($initial.StartTypeStatus -ne 'Found' -or $initial.StatusStatus -ne 'Found') {
    Write-Host "Impossibile leggere lo stato iniziale in modo affidabile - interruzione prudente." -ForegroundColor Red
    exit 1
}

Write-WouSectionHeader "CONFERMA RICHIESTA"
Write-Host "Questo test portera' WSearch: stato attuale -> Disabled/Stopped -> Automatic/Running (il passaggio che falliva) -> ripristino allo stato iniziale."
Write-Host "Digita esattamente SCRIVI LIVE per procedere."
if ((Read-Host "Conferma") -ne 'SCRIVI LIVE') {
    Write-Host "Conferma non ricevuta - nessuna modifica effettuata. Uscita." -ForegroundColor Yellow
    exit 0
}

# ─────────────────────────────────────────────────────────────────────────────
# 2. Porta a Disabled/Stopped
# ─────────────────────────────────────────────────────────────────────────────
Write-WouSectionHeader "FASE 1: -> Disabled/Stopped"
$ok1 = Invoke-WouWSearchTransition -Accessors $accessors -TargetStartType 'Disabled' -TargetStatus 'Stopped'
$after1 = Get-WouWSearchState -Accessors $accessors
Write-Host ("Stato dopo Fase 1: StartType={0}  Status={1}" -f $after1.StartType, $after1.Status) -ForegroundColor $(if ($ok1 -and $after1.StartType -eq 'Disabled' -and $after1.Status -eq 'Stopped') { 'Green' } else { 'Red' })

# ─────────────────────────────────────────────────────────────────────────────
# 3. Porta a Automatic/Running - IL PASSAGGIO CHE FALLIVA, deve riuscire
#    al PRIMO tentativo, nessun secondo APPLY.
# ─────────────────────────────────────────────────────────────────────────────
Write-WouSectionHeader "FASE 2: -> Automatic/Running (il passaggio che falliva prima del fix)"
$ok2 = Invoke-WouWSearchTransition -Accessors $accessors -TargetStartType 'Automatic' -TargetStatus 'Running'
$after2 = Get-WouWSearchState -Accessors $accessors
$fase2Riuscita = $ok2 -and $after2.StartType -eq 'Automatic' -and $after2.Status -eq 'Running'
Write-Host ("Stato dopo Fase 2: StartType={0}  Status={1}" -f $after2.StartType, $after2.Status) -ForegroundColor $(if ($fase2Riuscita) { 'Green' } else { 'Red' })
if ($fase2Riuscita) {
    Write-Host "RISULTATO: Automatic/Running raggiunto al PRIMO tentativo - nessun workaround, nessun secondo APPLY." -ForegroundColor Green
} else {
    Write-Host "RISULTATO: la Fase 2 NON e' riuscita al primo tentativo - il fix TASK 20I non ha risolto il problema su questa macchina. Verificare manualmente." -ForegroundColor Red
}

# ─────────────────────────────────────────────────────────────────────────────
# 4. Ripristino allo stato iniziale REALE (mai un valore presunto)
# ─────────────────────────────────────────────────────────────────────────────
Write-WouSectionHeader "RIPRISTINO ALLO STATO INIZIALE"
Write-Host ("Ripristino a: StartType={0}  Status={1}" -f $initial.StartType, $initial.Status)
$okRestore = Invoke-WouWSearchTransition -Accessors $accessors -TargetStartType $initial.StartType -TargetStatus $initial.Status
$afterRestore = Get-WouWSearchState -Accessors $accessors
$restoreOk = $okRestore -and $afterRestore.StartType -eq $initial.StartType -and $afterRestore.Status -eq $initial.Status
Write-Host ("Stato dopo ripristino: StartType={0}  Status={1}" -f $afterRestore.StartType, $afterRestore.Status) -ForegroundColor $(if ($restoreOk) { 'Green' } else { 'Red' })
if (-not $restoreOk) {
    Write-Host "ATTENZIONE: il ripristino non e' stato confermato - verifica manualmente lo stato di WSearch." -ForegroundColor Red
}

Write-WouSectionHeader "COMPLETATO"
Write-Host ("Fase 2 (il passaggio che falliva) riuscita al primo tentativo: {0}" -f $fase2Riuscita)
Write-Host ("Ripristino allo stato iniziale confermato: {0}" -f $restoreOk)
