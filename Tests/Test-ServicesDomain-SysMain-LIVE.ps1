#Requires -Version 5.1
<#
  WinOpt Unificata - Tests\Test-ServicesDomain-SysMain-LIVE.ps1
  TASK 20J - Ultimo debito funzionale: HardwareDetect -> SysMain, chiuso.

  Legge HardwareDetect.ps1 REALE (Get-WouHardwareDetectReport) - MAI un
  presupposto sul tipo di disco - e usa ESCLUSIVAMENTE il Writer/Reader
  reali del dominio (New-WouServiceDomainAccessors) e Sort-WouServicesPlanRows
  (la stessa funzione di produzione, TASK 20I) - nessun comando sc.exe/
  Set-Service scritto a mano qui, cosi' questo LIVE valida esattamente il
  percorso che GUI/CLI eseguirebbero (Core\ProfileDomainRegistry.ps1,
  Get-WouSysMainCanDisableFlag).

  ═══════════════════════════════════════════════════════════════════════
  NESSUNA SUPPOSIZIONE SULLO STATO INIZIALE: questo script legge lo stato
  REALE di SysMain (StartType/Status) prima di fare qualunque cosa, e lo
  usa come riferimento per il ripristino finale.

  RAMIFICAZIONE (mai un tentativo se HardwareDetect non conferma SSD-only
  con certezza - "HardwareDetect osserva, il profilo decide"):
    - CanDisableSysMain=True (SSD/NVMe-only certo): porta SysMain a
      Disabled/Stopped, verifica, ripristina allo stato iniziale.
    - CanDisableSysMain=False (HDD presente O tipo storage incerto):
      NON modifica nulla - mostra solo che SysMain resta Unmanaged in
      AGGRESSIVE su questa macchina.
  ═══════════════════════════════════════════════════════════════════════
#>

Set-StrictMode -Version Latest
$ErrorActionPreference = 'Stop'

. (Join-Path $PSScriptRoot '..\Domains\ServicesDomain.ps1')
. (Join-Path $PSScriptRoot '..\Core\HardwareDetect.ps1')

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

function Get-WouSysMainState {
    param($Accessors)
    $st = & $Accessors.StructuredReader 'Svc.SysMain.StartType'
    $ss = & $Accessors.StructuredReader 'Svc.SysMain.Status'
    return [PSCustomObject]@{ StartType = $st.Value; StartTypeStatus = $st.Status; Status = $ss.Value; StatusStatus = $ss.Status }
}

function Invoke-WouSysMainTransition {
    <# Stesso pattern del LIVE WSearch (TASK 20I) - Writer reale +
       Sort-WouServicesPlanRows reale, mai una copia riscritta qui. #>
    param($Accessors, [string]$TargetStartType, [string]$TargetStatus)

    $planRows = @(
        [PSCustomObject]@{ Domain = $Script:WOU_SERVICES_DOMAIN_NAME; Property = 'Svc.SysMain.StartType'; Action = 'ApplyDesired'; DesiredValue = $TargetStartType }
        [PSCustomObject]@{ Domain = $Script:WOU_SERVICES_DOMAIN_NAME; Property = 'Svc.SysMain.Status'; Action = 'ApplyDesired'; DesiredValue = $TargetStatus }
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
Write-WouSectionHeader "WinOpt Unificata - SysMain / HardwareDetect (TASK 20J) - modalita' LIVE"

if (-not (Test-WouIsElevated)) {
    Write-Host "ATTENZIONE: sessione non elevata - la gestione dei servizi richiede privilegi di amministratore." -ForegroundColor Yellow
}

$accessors = New-WouServiceDomainAccessors -ServiceNames @('SysMain')

# ─────────────────────────────────────────────────────────────────────────────
# 1. Stato iniziale REALE
# ─────────────────────────────────────────────────────────────────────────────
Write-WouSectionHeader "STATO INIZIALE REALE"
$initial = Get-WouSysMainState -Accessors $accessors
Write-Host ("SysMain attuale: StartType={0} (lettura={1})   Status={2} (lettura={3})" -f $initial.StartType, $initial.StartTypeStatus, $initial.Status, $initial.StatusStatus)
if ($initial.StartTypeStatus -ne 'Found' -or $initial.StatusStatus -ne 'Found') {
    Write-Host "Impossibile leggere lo stato iniziale in modo affidabile - interruzione prudente." -ForegroundColor Red
    exit 1
}

# ─────────────────────────────────────────────────────────────────────────────
# 2. HardwareDetect REALE
# ─────────────────────────────────────────────────────────────────────────────
Write-WouSectionHeader "HARDWAREDETECT (sola osservazione)"
$hwReport = Get-WouHardwareDetectReport
Write-Host ("RecommendedProfile: {0}" -f $hwReport.RecommendedProfile)
Write-Host ("AllDisksAreSsdNvme: {0}   AnyHddPresent: {1}   DiskTypeCertain: {2}" -f $hwReport.Facts.AllDisksAreSsdOrNvme, $hwReport.Facts.AnyHddPresent, $hwReport.Facts.DiskTypeCertain)
$canDisable = [bool]$hwReport.SysMainGuidance.CanDisableSysMain
Write-Host ("SysMainGuidance.CanDisableSysMain: {0}" -f $canDisable) -ForegroundColor $(if ($canDisable) { 'Green' } else { 'Yellow' })
Write-Host ("Motivo: {0}" -f $hwReport.SysMainGuidance.Reason)

# ─────────────────────────────────────────────────────────────────────────────
# 3/4. Ramificazione + conferma
# ─────────────────────────────────────────────────────────────────────────────
if (-not $canDisable) {
    Write-WouSectionHeader "RISULTATO"
    Write-Host "SysMain resta Unmanaged in AGGRESSIVE su questa macchina - nessuna modifica effettuata." -ForegroundColor Green
    Write-Host "HardwareDetect non conferma SSD/NVMe-only con certezza (HDD presente o tipo storage incerto) - mai una disabilitazione alla cieca."
    exit 0
}

Write-WouSectionHeader "CONFERMA RICHIESTA"
Write-Host "HardwareDetect conferma SSD/NVMe-only con certezza su questa macchina."
Write-Host "Questo test portera' SysMain: stato attuale -> Disabled/Stopped -> ripristino allo stato iniziale."
Write-Host "Digita esattamente SCRIVI LIVE per procedere."
if ((Read-Host "Conferma") -ne 'SCRIVI LIVE') {
    Write-Host "Conferma non ricevuta - nessuna modifica effettuata. Uscita." -ForegroundColor Yellow
    exit 0
}

# ─────────────────────────────────────────────────────────────────────────────
# 5. Disabilita
# ─────────────────────────────────────────────────────────────────────────────
Write-WouSectionHeader "DISABILITAZIONE (Status -> Stopped, poi StartType -> Disabled)"
$okDisable = Invoke-WouSysMainTransition -Accessors $accessors -TargetStartType 'Disabled' -TargetStatus 'Stopped'
$afterDisable = Get-WouSysMainState -Accessors $accessors
$disableOk = $okDisable -and $afterDisable.StartType -eq 'Disabled' -and $afterDisable.Status -eq 'Stopped'
Write-Host ("Stato dopo disabilitazione: StartType={0}  Status={1}" -f $afterDisable.StartType, $afterDisable.Status) -ForegroundColor $(if ($disableOk) { 'Green' } else { 'Red' })

# ─────────────────────────────────────────────────────────────────────────────
# 6. Ripristino allo stato iniziale REALE
# ─────────────────────────────────────────────────────────────────────────────
Write-WouSectionHeader "RIPRISTINO ALLO STATO INIZIALE"
Write-Host ("Ripristino a: StartType={0}  Status={1}" -f $initial.StartType, $initial.Status)
$okRestore = Invoke-WouSysMainTransition -Accessors $accessors -TargetStartType $initial.StartType -TargetStatus $initial.Status
$afterRestore = Get-WouSysMainState -Accessors $accessors
$restoreOk = $okRestore -and $afterRestore.StartType -eq $initial.StartType -and $afterRestore.Status -eq $initial.Status
Write-Host ("Stato dopo ripristino: StartType={0}  Status={1}" -f $afterRestore.StartType, $afterRestore.Status) -ForegroundColor $(if ($restoreOk) { 'Green' } else { 'Red' })
if (-not $restoreOk) {
    Write-Host "ATTENZIONE: il ripristino non e' stato confermato - verifica manualmente lo stato di SysMain." -ForegroundColor Red
}

Write-WouSectionHeader "COMPLETATO"
Write-Host ("Disabilitazione riuscita al primo tentativo: {0}" -f $disableOk)
Write-Host ("Ripristino allo stato iniziale confermato: {0}" -f $restoreOk)
