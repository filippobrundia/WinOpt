#Requires -Version 5.1
<#
  WinOpt - WinOpt.ps1
  TASK 20 - Launcher CLI (fallback e riferimento canonico per la GUI:
  entrambi chiamano ESATTAMENTE le stesse funzioni backend, mai logica
  duplicata - vedi UI\WinOpt.Gui.ps1).

  Menu congelato (TASK 20 §2):
    1 OPTIMIZE   2 UIUX   3 SOFTWARE   4 QUICK CHECK   5 FULL AUDIT
    6 REPAIR / MAINTENANCE   7 HISTORY / ROLLBACK   0 EXIT
#>

[CmdletBinding()]
param([switch]$Advanced)

Set-StrictMode -Version Latest
$ErrorActionPreference = 'Stop'

$Script:WOU_ROOT = $PSScriptRoot
$Script:WOU_STATE_DATA_ROOT = Join-Path $WOU_ROOT 'State\Data'
$Script:WOU_ADOPTION_ROOT   = Join-Path $WOU_STATE_DATA_ROOT 'Adoption'
$Script:WOU_PENDING_ROOT    = Join-Path $WOU_STATE_DATA_ROOT 'Pending'
$Script:WOU_HISTORY_ROOT    = Join-Path $WOU_STATE_DATA_ROOT 'History'
$Script:WOU_LOGS_ROOT       = Join-Path $WOU_ROOT 'Logs\Data'
$Script:WOU_STATE_PATH      = Join-Path $WOU_STATE_DATA_ROOT 'winopt.state.json'
$Script:WOU_FINGERPRINT_SIDECAR = Join-Path $WOU_STATE_DATA_ROOT 'machine.fingerprint'
$Script:WOU_KNOWN_PROFILES  = @('PERFORMANCE', 'BALANCED', 'AGGRESSIVE')

# ─────────────────────────────────────────────────────────────────────────────
# BOOTSTRAP - dot-source di tutto il backend gia' validato (TASK 1-19),
# nessuna riscrittura, nessuna duplicazione.
# ─────────────────────────────────────────────────────────────────────────────
. (Join-Path $WOU_ROOT 'Core\Version.ps1')
. (Join-Path $WOU_ROOT 'Core\StateStore.ps1')
. (Join-Path $WOU_ROOT 'Core\AdoptionStore.ps1')
. (Join-Path $WOU_ROOT 'Core\RestoreEngine.ps1')
. (Join-Path $WOU_ROOT 'Core\VerifyEngine.ps1')
. (Join-Path $WOU_ROOT 'Core\PolicyEngine.ps1')
. (Join-Path $WOU_ROOT 'Core\PlanExecutor.ps1')
. (Join-Path $WOU_ROOT 'Core\ProfileTransitionOrchestrator.ps1')
. (Join-Path $WOU_ROOT 'Core\DomainAdoptionWorkflow.ps1')
. (Join-Path $WOU_ROOT 'Core\HardwareDetect.ps1')
. (Join-Path $WOU_ROOT 'Core\ProfileDomainRegistry.ps1')
. (Join-Path $WOU_ROOT 'Domains\WindowsUIUXDomain.ps1')
. (Join-Path $WOU_ROOT 'Domains\EdgeUIUXDomain.ps1')
. (Join-Path $WOU_ROOT 'Domains\SoftwareManager.ps1')
. (Join-Path $WOU_ROOT 'Diagnostics\DiagnosticsEngine.ps1')
. (Join-Path $WOU_ROOT 'Maintenance\MaintenanceEngine.ps1')
. (Join-Path $WOU_ROOT 'State\MachineFingerprint.ps1')
. (Join-Path $WOU_ROOT 'State\StateMigration.ps1')
. (Join-Path $WOU_ROOT 'State\ActionHistory.ps1')
. (Join-Path $WOU_ROOT 'Logs\Logging.ps1')


function Write-WouHeader {
    param([string]$Text)
    Write-Host ""
    Write-Host ("=" * 70) -ForegroundColor DarkGray
    Write-Host "  $Text" -ForegroundColor Cyan
    Write-Host ("=" * 70) -ForegroundColor DarkGray
}

function Read-WouMenuChoice {
    param([string]$Prompt = "Scelta")
    return (Read-Host $Prompt)
}

function Invoke-WouSafe {
    <# Esegue uno scriptblock traducendo qualunque eccezione grezza in un
       messaggio user-facing (TASK 20 §19) - il dettaglio tecnico resta
       SOLO nel log. #>
    param([scriptblock]$Body)
    try {
        & $Body
    } catch {
        $msg = ConvertTo-WouUserFriendlyError -ErrorRecord $_ -LogsRoot $Script:WOU_LOGS_ROOT
        Write-Host $msg -ForegroundColor Red
    }
}

# ─────────────────────────────────────────────────────────────────────────────
# STARTUP - preflight State, fingerprint macchina, pending, log rotation.
# ─────────────────────────────────────────────────────────────────────────────
function Initialize-WouStartup {
    Invoke-WouLogRotation -LogsRoot $Script:WOU_LOGS_ROOT
    Write-WouLog -LogsRoot $Script:WOU_LOGS_ROOT -Level 'INFO' -Message 'Avvio WinOpt.'

    $preflight = Invoke-WouStatePreflightCheck -StatePath $Script:WOU_STATE_PATH
    if ($preflight.Decision -eq 'Archived') {
        Write-Host "ATTENZIONE: uno State precedente (schema $($preflight.DetectedVersion)) e' stato archiviato in:" -ForegroundColor Yellow
        Write-Host "  $($preflight.ArchivedPath)" -ForegroundColor Yellow
        Write-Host "Si riparte con uno State pulito - nessun dato precedente e' stato cancellato." -ForegroundColor Yellow
        Write-WouLog -LogsRoot $Script:WOU_LOGS_ROOT -Level 'WARN' -Message "State precedente archiviato: $($preflight.ArchivedPath)"
    }

    $init = Initialize-WinOptState -Path $Script:WOU_STATE_PATH
    if ($init.Result -eq 'BlockedExistingInvalid') {
        Write-Host "ERRORE: lo State esistente non e' valido e non puo' essere usato in sicurezza." -ForegroundColor Red
        Write-Host "Nessuna modifica effettuata. Dettagli: $($init.Errors -join '; ')" -ForegroundColor Red
        exit 1
    }

    # Fingerprint macchina (TASK 20 §13) - sidecar separato, MAI dentro lo
    # schema v2 congelato dello State (nessuna riapertura del TASK 1-2).
    $currentFingerprint = Get-WouMachineFingerprint
    if (Test-Path -LiteralPath $Script:WOU_FINGERPRINT_SIDECAR) {
        $stored = (Get-Content -LiteralPath $Script:WOU_FINGERPRINT_SIDECAR -Raw -Encoding UTF8).Trim()
        $status = Test-WouMachineFingerprintStatus -StoredFingerprint $stored
        if ($status -eq 'Mismatch') {
            Write-Host "ATTENZIONE: questo State sembra appartenere a un'altra macchina (fingerprint hardware diverso)." -ForegroundColor Yellow
            Write-Host "Nessun AdoptionSnapshot precedente verra' applicato automaticamente - procedi con cautela, verifica manualmente prima di APPLY/REPAIR." -ForegroundColor Yellow
            Write-WouLog -LogsRoot $Script:WOU_LOGS_ROOT -Level 'WARN' -Message 'Machine fingerprint mismatch rilevato.'
        }
    } elseif ($currentFingerprint) {
        New-Item -ItemType Directory -Path (Split-Path $Script:WOU_FINGERPRINT_SIDECAR -Parent) -Force | Out-Null
        $currentFingerprint | Out-File -LiteralPath $Script:WOU_FINGERPRINT_SIDECAR -Encoding UTF8 -Force
    }

    # Pending actions (TASK 19 integrato in Home, TASK 20 §16) - solo
    # rilevamento e stato, MAI esecuzione automatica.
    $pending = @(Get-WouPendingActions -Root $Script:WOU_PENDING_ROOT)
    return [PSCustomObject]@{ PendingCount = $pending.Count; PendingActions = $pending }
}


function Show-WouHome {
    param($StartupInfo)
    Write-WouHeader ("WinOpt - Home (v{0})" -f (Get-WouVersion -RootPath $Script:WOU_ROOT))

    $stateRead = Get-WinOptState -Path $Script:WOU_STATE_PATH
    $currentProfile = if ($stateRead.Status -eq 'Valid' -and $stateRead.State.CurrentProfile) { $stateRead.State.CurrentProfile } else { '(non ancora impostato)' }
    $consistency = if ($stateRead.Status -eq 'Valid') { $stateRead.State.ProfileConsistency } else { 'Sconosciuta' }

    Write-Host ("Current profile:      {0}" -f $currentProfile)
    Write-Host ("ProfileConsistency:    {0}" -f $consistency)
    Write-Host ("Pending actions:       {0}" -f $StartupInfo.PendingCount)
    if ($StartupInfo.PendingCount -gt 0) {
        foreach ($p in $StartupInfo.PendingActions) {
            Write-Host ("  - [{0}] {1} (creata {2:yyyy-MM-dd HH:mm})" -f $p.ActionId, $p.Reason, [datetime]$p.CreatedAt) -ForegroundColor Yellow
        }
    }
}


# ─────────────────────────────────────────────────────────────────────────────
# 1 - OPTIMIZE
# ─────────────────────────────────────────────────────────────────────────────
function Invoke-WouMenuOptimize {
    Write-WouHeader "OPTIMIZE"
    Write-Host "Rilevamento hardware in corso (sola lettura - HardwareDetect osserva, non decide)..."
    $hw = Get-WouHardwareDetectReport
    Write-Host ("Profilo consigliato: {0}" -f $hw.RecommendedProfile) -ForegroundColor Green
    foreach ($w in $hw.Warnings) { Write-Host ("  Avviso: {0}" -f $w) -ForegroundColor Yellow }
    if (-not $hw.SysMainGuidance.CanDisableSysMain) {
        Write-Host ("  SysMain (AGGRESSIVE): {0}" -f $hw.SysMainGuidance.Reason) -ForegroundColor Yellow
    }

    Write-Host ""
    Write-Host "1. PERFORMANCE  - derivato da RyzenBuild v20.15, orientato a prestazioni hardware-specifiche"
    Write-Host "2. BALANCED     - derivato da General 2.5.8 BASE, tweak generici, prudenti"
    Write-Host "3. AGGRESSIVE   - derivato da General 2.5.8 ULTRA, il piu'' invasivo dei tre"
    Write-Host "0. Torna al menu"
    $choice = Read-WouMenuChoice
    $target = switch ($choice) { '1' { 'PERFORMANCE' }; '2' { 'BALANCED' }; '3' { 'AGGRESSIVE' }; default { $null } }
    if (-not $target) { return }

    Invoke-WouSafe {
        Write-Host "Adozione di tutti i domini (se non gia' fatta) in corso..."
        $adoptions = Invoke-WouEnsureAllProfileDomainsAdopted -StatePath $Script:WOU_STATE_PATH -AdoptionRoot $Script:WOU_ADOPTION_ROOT
        $failedAdoptions = @($adoptions | Where-Object { $_.Result -ne 'Adopted' })
        if ($failedAdoptions.Count -gt 0) {
            Write-Host "Adozione non riuscita per uno o piu'' domini - operazione interrotta:" -ForegroundColor Red
            foreach ($f in $failedAdoptions) { Write-Host ("  {0}: {1} ({2})" -f $f.DisplayName, $f.Result, $f.Reason) -ForegroundColor Red }
            return
        }

        $stateNow = (Get-WinOptState -Path $Script:WOU_STATE_PATH).State
        if (-not $stateNow.CurrentProfile) {
            $stateNow.CurrentProfile = 'PERFORMANCE'
            Save-WinOptState -Path $Script:WOU_STATE_PATH -StateObject $stateNow | Out-Null
        }

        $specs = Get-WouProfileDomainSpecs
        Write-Host "Costruzione del piano (preview, nessuna scrittura ancora)..."
        $result = Invoke-WouProfileTransition -StatePath $Script:WOU_STATE_PATH -AdoptionRoot $Script:WOU_ADOPTION_ROOT `
            -TargetProfile $target -DomainSpecs $specs -KnownProfiles $Script:WOU_KNOWN_PROFILES

        if ($result.TransitionOutcome -eq 'Blocked') {
            Write-Host ("Operazione bloccata: {0}" -f $result.Reason) -ForegroundColor Red
            Write-WouLog -LogsRoot $Script:WOU_LOGS_ROOT -Level 'WARN' -Message "Transizione bloccata: $($result.Reason)"
            return
        }

        Write-Host ("{0} -> {1}: PlanOutcome={2}" -f $result.SourceProfile, $result.TargetProfile, $result.PlanOutcome) -ForegroundColor $(if ($result.PlanOutcome -eq 'Success') { 'Green' } else { 'Yellow' })
        $byOutcome = $result.Rows | Group-Object ExecutionOutcome
        foreach ($g in $byOutcome) { Write-Host ("  {0}: {1}" -f $g.Name, $g.Count) }

        Add-WouHistoryEntry -Root $Script:WOU_HISTORY_ROOT -Entry (New-WouHistoryEntry -OperationType 'ProfileTransition' `
            -SourceProfile $result.SourceProfile -TargetProfile $result.TargetProfile -Action 'Invoke-WouProfileTransition' `
            -Outcome $result.PlanOutcome -Details "TransitionOutcome=$($result.TransitionOutcome)") | Out-Null
        Write-WouLog -LogsRoot $Script:WOU_LOGS_ROOT -Level 'OK' -Message "Transizione $($result.SourceProfile)->$($result.TargetProfile): $($result.PlanOutcome)"
    }
}


# ─────────────────────────────────────────────────────────────────────────────
# 2 - UIUX
# ─────────────────────────────────────────────────────────────────────────────
function Invoke-WouMenuUiux {
    Write-WouHeader "UIUX"
    Write-Host "1. Windows UIUX - APPLY"
    Write-Host "2. Windows UIUX - REVERT"
    Write-Host "3. Edge UIUX - APPLY"
    Write-Host "4. Edge UIUX - REVERT"
    Write-Host "0. Torna al menu"
    $choice = Read-WouMenuChoice

    Invoke-WouSafe {
        switch ($choice) {
            '1' {
                $r = Invoke-WouWindowsUIUXApply -StatePath $Script:WOU_STATE_PATH -AdoptionRoot $Script:WOU_ADOPTION_ROOT
                Write-Host ("Windows UIUX APPLY: {0} (PlanOutcome={1})" -f $r.Result, $r.PlanOutcome)
                Add-WouHistoryEntry -Root $Script:WOU_HISTORY_ROOT -Entry (New-WouHistoryEntry -OperationType 'UIUXApply' -Domain 'WindowsUIUX' -Action 'Apply' -Outcome $r.Result) | Out-Null
            }
            '2' {
                if (Test-WouEdgeProcessRunning) { }   # placeholder di simmetria, non pertinente a Windows UIUX
                $r = Invoke-WouWindowsUIUXRevert -StatePath $Script:WOU_STATE_PATH -AdoptionRoot $Script:WOU_ADOPTION_ROOT
                Write-Host ("Windows UIUX REVERT: {0} (PlanOutcome={1})" -f $r.Result, $r.PlanOutcome)
                Add-WouHistoryEntry -Root $Script:WOU_HISTORY_ROOT -Entry (New-WouHistoryEntry -OperationType 'UIUXRevert' -Domain 'WindowsUIUX' -Action 'Revert' -Outcome $r.Result) | Out-Null
            }
            '3' {
                $allow = $false
                if (Test-WouEdgeProcessRunning) {
                    Write-Host "Microsoft Edge risulta in esecuzione - chiudilo per procedere in sicurezza." -ForegroundColor Yellow
                    Write-Host "Digita PROSEGUI per continuare comunque (rischio di sovrascrittura da autosave), altro per annullare."
                    if ((Read-Host "Conferma") -eq 'PROSEGUI') { $allow = $true } else { return }
                }
                $r = Invoke-WouEdgeUIUXApply -StatePath $Script:WOU_STATE_PATH -AdoptionRoot $Script:WOU_ADOPTION_ROOT -AllowWithEdgeRunning:$allow
                Write-Host ("Edge UIUX APPLY: {0} (PlanOutcome={1})" -f $r.Result, $r.PlanOutcome)
                Add-WouHistoryEntry -Root $Script:WOU_HISTORY_ROOT -Entry (New-WouHistoryEntry -OperationType 'UIUXApply' -Domain 'EdgeUIUX' -Action 'Apply' -Outcome $r.Result) | Out-Null
            }
            '4' {
                $allow = $false
                if (Test-WouEdgeProcessRunning) {
                    Write-Host "Microsoft Edge risulta in esecuzione - chiudilo per procedere in sicurezza." -ForegroundColor Yellow
                    Write-Host "Digita PROSEGUI per continuare comunque, altro per annullare."
                    if ((Read-Host "Conferma") -eq 'PROSEGUI') { $allow = $true } else { return }
                }
                $r = Invoke-WouEdgeUIUXRevert -StatePath $Script:WOU_STATE_PATH -AdoptionRoot $Script:WOU_ADOPTION_ROOT -AllowWithEdgeRunning:$allow
                Write-Host ("Edge UIUX REVERT: {0} (PlanOutcome={1})" -f $r.Result, $r.PlanOutcome)
                Add-WouHistoryEntry -Root $Script:WOU_HISTORY_ROOT -Entry (New-WouHistoryEntry -OperationType 'UIUXRevert' -Domain 'EdgeUIUX' -Action 'Revert' -Outcome $r.Result) | Out-Null
            }
        }
    }
}


# ─────────────────────────────────────────────────────────────────────────────
# 3 - SOFTWARE
# ─────────────────────────────────────────────────────────────────────────────
function Invoke-WouMenuSoftware {
    Write-WouHeader "SOFTWARE"
    Invoke-WouSafe {
        Write-Host "Rilevamento stato installato in corso..."
        $catalog = @(Get-WouSoftwareCatalogWithStatus)
        $i = 0
        foreach ($e in $catalog) {
            $i++
            $mark = if ($e.Status -eq 'Installed') { '[x]' } else { '[ ]' }
            $badge = if ($e.Badge) { " ($($e.Badge))" } else { '' }
            Write-Host ("{0,2}. {1} {2,-28}{3}  [{4}]" -f $i, $mark, $e.Name, $badge, $e.Category)
        }
        Write-Host ""
        Write-Host "Digita i numeri da installare separati da virgola (es. 1,3,5), o 'DEVSTACK' per il Dev Stack, o INVIO per tornare."
        $sel = Read-Host "Selezione"
        if ([string]::IsNullOrWhiteSpace($sel)) { return }

        if ($sel -eq 'DEVSTACK') {
            $devEntries = @(Get-WouDevStackCatalog)
            foreach ($d in $devEntries) { Write-Host ("  {0}: {1}" -f $d.Id, (Get-WouWindowsFeatureStatus -FeatureName $d.WindowsFeature)) }
            return
        }

        $indices = $sel -split ',' | ForEach-Object { $_.Trim() } | Where-Object { $_ -match '^\d+$' } | ForEach-Object { [int]$_ }
        $entries = @($indices | Where-Object { $_ -ge 1 -and $_ -le $catalog.Count } | ForEach-Object { $catalog[$_ - 1] })
        if ($entries.Count -eq 0) { Write-Host "Nessuna selezione valida."; return }

        Write-Host "Digita SCRIVI LIVE per confermare l'installazione dei pacchetti selezionati."
        if ((Read-Host "Conferma") -ne 'SCRIVI LIVE') { Write-Host "Annullato."; return }

        $results = Install-WouSoftwareItems -CatalogEntries $entries
        foreach ($r in $results) {
            Write-Host ("{0}: {1}" -f $r.Id, $r.Outcome) -ForegroundColor $(if ($r.Outcome -in @('Installed', 'AlreadyInstalled')) { 'Green' } else { 'Red' })
            Add-WouHistoryEntry -Root $Script:WOU_HISTORY_ROOT -Entry (New-WouHistoryEntry -OperationType 'SoftwareInstall' -Action $r.Id -Outcome $r.Outcome) | Out-Null
        }
    }
}


# ─────────────────────────────────────────────────────────────────────────────
# 4/5 - QUICK CHECK / FULL AUDIT (consumano il TASK 18 cosi' com'e', mai duplicato)
# ─────────────────────────────────────────────────────────────────────────────
function Show-WouDiagnosticsResult {
    param($Result)
    $counts = $Result.Summary.Counts
    Write-Host ("OK: {0}   Info: {1}   Warning: {2}   Error: {3}   Critical: {4}" -f $counts.OK, $counts.Info, $counts.Warning, $counts.Error, $counts.Critical)
    foreach ($cat in $Result.Summary.CategoryStatus) {
        $mark = if ($cat.Status -eq 'OK') { [char]0x2713 } else { [char]0x26A0 }
        Write-Host ("  {0} {1,-16} {2}" -f $mark, $cat.Category, $cat.Status)
    }
    if ($Result.Findings.Count -gt 0) {
        Write-Host ""
        Write-Host "Dettagli (livello 2 - utente):"
        foreach ($f in $Result.Findings) { Write-Host ("  [{0}] {1}: {2}" -f $f.Severity, $f.Title, $f.Summary) }
    }
    return $Result
}

function Invoke-WouMenuQuickCheck {
    Write-WouHeader "QUICK CHECK"
    Invoke-WouSafe {
        $result = Invoke-WouDiagnostics -Mode Quick
        Show-WouDiagnosticsResult -Result $result | Out-Null
        $Script:WOU_LAST_DIAGNOSTICS = $result
    }
}

function Invoke-WouMenuFullAudit {
    Write-WouHeader "FULL AUDIT"
    Invoke-WouSafe {
        $result = Invoke-WouDiagnostics -Mode Full
        Show-WouDiagnosticsResult -Result $result | Out-Null
        $Script:WOU_LAST_DIAGNOSTICS = $result
    }
}


# ─────────────────────────────────────────────────────────────────────────────
# 6 - REPAIR / MAINTENANCE
# ─────────────────────────────────────────────────────────────────────────────
function Invoke-WouMenuMaintenance {
    Write-WouHeader "REPAIR / MAINTENANCE"
    Invoke-WouSafe {
        if (-not $Script:WOU_LAST_DIAGNOSTICS) {
            Write-Host "Esecuzione Full Audit per determinare cosa e' necessario..."
            $Script:WOU_LAST_DIAGNOSTICS = Invoke-WouDiagnostics -Mode Full
        }
        $available = @(Get-WouAvailableActionsForDiagnostics -DiagnosticsResult $Script:WOU_LAST_DIAGNOSTICS)
        $candidates = @(if ($Advanced) { @(Get-WouMaintenanceActionCatalog) } else { @($available | ForEach-Object { $_.ActionEntry }) })

        if ($candidates.Count -eq 0) {
            Write-Host "NoActionRequired - nessuna azione di manutenzione risulta necessaria." -ForegroundColor Green
            return
        }

        $i = 0
        foreach ($entry in $candidates) {
            $i++
            $justified = [bool]($available | Where-Object { $_.ActionEntry.Id -eq $entry.Id })
            $tag = if ($justified) { '(consigliata)' } else { 'Nessuna anomalia diagnostica attuale richiede questa operazione.' }
            Write-Host ("{0,2}. [{1}] {2}  RiskLevel={3} TimeClass={4}  {5}" -f $i, $entry.Id, $entry.Title, $entry.RiskLevel, $entry.TimeClass, $tag)
        }
        Write-Host "0. Torna al menu"
        $choice = Read-WouMenuChoice
        if (-not [int]::TryParse($choice, [ref]([int]0)) -or $choice -eq '0') { return }
        $idx = [int]$choice
        if ($idx -lt 1 -or $idx -gt $candidates.Count) { return }
        $selected = $candidates[$idx - 1]

        Write-Host ("Comando: vedi Actions.ps1 per l'azione '{0}'" -f $selected.Id)
        Write-Host "Digita SCRIVI LIVE per confermare."
        if ((Read-Host "Conferma") -ne 'SCRIVI LIVE') { Write-Host "Annullato."; return }

        $manualResult = Invoke-WouMaintenanceActionManual -ActionId $selected.Id -DiagnosticsResult $Script:WOU_LAST_DIAGNOSTICS -Confirmed
        $result = $manualResult.Result
        Write-Host ("Status: {0}   VerificationStatus: {1}" -f $result.Status, $result.VerificationStatus) -ForegroundColor $(if ($result.Status -eq 'Success') { 'Green' } else { 'Yellow' })
        Add-WouHistoryEntry -Root $Script:WOU_HISTORY_ROOT -Entry (New-WouHistoryEntry -OperationType 'MaintenanceAction' -Action $selected.Id -Outcome $result.Status -RebootRequired $result.RebootRequired -Details $result.OutputSummary) | Out-Null

        if ($result.Status -eq 'PendingReboot') {
            Add-WouPendingAction -Root $Script:WOU_PENDING_ROOT -PendingAction (New-WouPendingAction -ActionId $selected.Id -Reason "Completata con esito PendingReboot" -RequiresReboot $true -VerifyAfterReboot $true) | Out-Null
        }
    }
}


# ─────────────────────────────────────────────────────────────────────────────
# 7 - HISTORY
# ─────────────────────────────────────────────────────────────────────────────
function Invoke-WouMenuHistory {
    Write-WouHeader "HISTORY"
    Invoke-WouSafe {
        $entries = @(Get-WouHistoryEntriesSorted -Root $Script:WOU_HISTORY_ROOT -Last 20)
        if ($entries.Count -eq 0) { Write-Host "Nessuna cronologia disponibile."; return }
        $i = 0
        foreach ($e in $entries) {
            $i++
            # TASK RC2 (fix stabilizzazione): error containment PER-ENTRY -
            # una singola entry malformata non deve mai impedire la
            # visualizzazione delle altre. Get-WouHistoryEntryTimestampDisplay
            # (ActionHistory.ps1, backend condiviso con la GUI) non lancia
            # mai un'eccezione per un Timestamp in qualunque formato
            # (nuovo/legacy/assente) - root cause del crash CLI reale:
            # [datetime]$e.Timestamp falliva sempre per entry scritte
            # prima di questo fix (serializzazione [datetime] complessa).
            try {
                $opType = if (@($e.PSObject.Properties.Name) -contains 'OperationType') { $e.OperationType } else { '(sconosciuto)' }
                $action = if (@($e.PSObject.Properties.Name) -contains 'Action') { $e.Action } else { '(sconosciuto)' }
                $outcome = if (@($e.PSObject.Properties.Name) -contains 'Outcome') { $e.Outcome } else { '(sconosciuto)' }
                $rollbackHint = switch ($opType) {
                    'ProfileTransition' { '(rollback: torna al profilo precedente da OPTIMIZE)' }
                    'UIUXApply'         { '(rollback: usa REVERT dallo stesso dominio UIUX)' }
                    default             { '(nessun rollback affidabile disponibile per questo tipo di operazione)' }
                }
                $tsDisplay = Get-WouHistoryEntryTimestampDisplay -Entry $e
                Write-Host ("{0,2}. [{1}] {2} - {3}: {4} {5}" -f $i, $tsDisplay, $opType, $action, $outcome, $rollbackHint)
            } catch {
                Write-Host ("{0,2}. (entry non leggibile - dettagli nel log tecnico)" -f $i)
            }
        }
    }
}


# ─────────────────────────────────────────────────────────────────────────────
# MAIN LOOP
# ─────────────────────────────────────────────────────────────────────────────
$Script:WOU_LAST_DIAGNOSTICS = $null
$startupInfo = Initialize-WouStartup

$running = $true
while ($running) {
    Show-WouHome -StartupInfo $startupInfo
    Write-Host ""
    Write-Host "1 OPTIMIZE   2 UIUX   3 SOFTWARE   4 QUICK CHECK   5 FULL AUDIT"
    Write-Host "6 REPAIR / MAINTENANCE   7 HISTORY   0 EXIT"
    $choice = Read-WouMenuChoice
    switch ($choice) {
        '1' { Invoke-WouMenuOptimize }
        '2' { Invoke-WouMenuUiux }
        '3' { Invoke-WouMenuSoftware }
        '4' { Invoke-WouMenuQuickCheck }
        '5' { Invoke-WouMenuFullAudit }
        '6' { Invoke-WouMenuMaintenance }
        '7' { Invoke-WouMenuHistory }
        '0' { $running = $false }
        default { Write-Host "Scelta non valida." -ForegroundColor Red }
    }
    if ($running) {
        $startupInfo.PendingActions = @(Get-WouPendingActions -Root $Script:WOU_PENDING_ROOT)
        $startupInfo.PendingCount = $startupInfo.PendingActions.Count
    }
}
Write-Host "Uscita da WinOpt." -ForegroundColor Cyan
