#Requires -Version 5.1
<#
  WinOpt Unificata - Maintenance\Actions.ps1
  TASK 19 - Catalogo azioni + esecuzione/verifica di ciascuna.

  ═══════════════════════════════════════════════════════════════════════
  FONTE NORMATIVA: WinOpt v20.15 e 258 \Modules\85_REPAIR\RUN_REPAIR.ps1
  (identico fra le due suite) + _COMMON\Common.ps1
  (Get-WocToolOutcome/ConvertTo-WocCleanToolText) + \Modules\40_CLEAN\
  DEEP.ps1 (pulizia cache Windows Update).
  ═══════════════════════════════════════════════════════════════════════

  Get-WouToolOutcome e ConvertTo-WouCleanToolText sotto sono un PORTING
  FEDELE (non riscritti a memoria) delle funzioni Get-WocToolOutcome/
  ConvertTo-WocCleanToolText della fonte - maturate attraverso 5
  iterazioni di test REALI su hardware (v1.2-v1.5 del changelog
  originale), che hanno scoperto in ordine:
    - i pattern italiani scritti a memoria non corrispondevano alla
      formulazione reale di Windows (v1.2);
    - un mismatch fra codepage console e l'encoding di cattura
      nascondeva l'esito reale di SFC/DISM (v1.3, lettere accentate);
    - sfc.exe puo' scrivere il proprio output in UTF-16LE grezzo quando
      lo stdout e' rediretto - un byte NUL dopo ogni carattere corrompeva
      qualunque match testuale (v1.4);
    - la spaziatura irregolare dell'output DISM richiedeva \s+ al posto
      di spazi letterali (v1.5).
  Questi bug erano tutti INVISIBILI leggendo il codice, scoperti solo
  eseguendo davvero su Windows reale - riscriverli "a memoria" avrebbe
  reintrodotto esattamente gli stessi problemi. Portati verbatim.

  Principio esplicito della fonte, preservato: un output NON riconosciuto
  (UNKNOWN) non genera MAI una proposta di correzione - non e' un
  "problema", e' un'incertezza.
#>

Set-StrictMode -Version Latest

$Script:WOU_MAINT_VALID_TIME_CLASSES = @('Rapid', 'Medium', 'Long', 'PotentiallyVeryLong', 'Reboot')
$Script:WOU_MAINT_VALID_RISK_LEVELS  = @('Low', 'Medium', 'High')


# ─────────────────────────────────────────────────────────────────────────────
# HELPER DI PARSING - porting fedele dalla fonte (vedi intestazione)
# ─────────────────────────────────────────────────────────────────────────────

function ConvertTo-WouCleanToolText {
    <# Rimuove NUL residui (sfc.exe puo' scrivere UTF-16LE grezzo quando lo
       stdout e' rediretto) e collassa il rumore delle progress bar
       testuali, PRIMA di qualunque pattern matching. #>
    param([string]$Text)
    if (-not $Text) { return "" }
    $t = $Text -replace "`0", ""
    $t = $t -replace "\[=*\s*\d{1,3}([.,]\d+)?%\s*=*\]", " "
    return $t
}


function Get-WouToolOutcome {
    <# Ritorna sempre "OK"|"PROBLEM"|"UNKNOWN" - MAI un default ottimistico
       su output non riconosciuto. I pattern coprono EN+IT esplicitamente;
       altre lingue restano onestamente UNKNOWN (mai un problema
       inventato). #>
    param([string]$Text, [string[]]$OkPatterns, [string[]]$ProblemPatterns)
    foreach ($p in $OkPatterns) { if ($Text -match $p) { return "OK" } }
    foreach ($p in $ProblemPatterns) { if ($Text -match $p) { return "PROBLEM" } }
    return "UNKNOWN"
}


function Set-WouConsoleUtf8ForToolCapture {
    <# SFC/DISM possono scrivere output con lettere accentate che si
       corrompono se il codepage console non e' UTF-8 (causa reale trovata
       in v1.3 della fonte) - allineamento esplicito prima di catturare. #>
    try {
        & chcp.com 65001 | Out-Null
        [Console]::OutputEncoding = [System.Text.Encoding]::UTF8
        return $true
    } catch {
        return $false
    }
}


function Get-WouToolOutputTail {
    <# Il messaggio di stato finale di sfc/dism arriva DOPO la fase di
       avvio e la progress bar - la CODA del testo, non la testa (insight
       della fonte: i primi 400 caratteri non erano mai sufficienti). #>
    param([string]$Text, [int]$MaxLength = 700)
    if ($Text.Length -gt $MaxLength) { return $Text.Substring($Text.Length - $MaxLength) }
    return $Text
}


function New-WouMaintenanceResult {
    param(
        [Parameter(Mandatory = $true)][string]$ActionId,
        [Parameter(Mandatory = $true)][ValidateSet('Success', 'Failed', 'Partial', 'Skipped', 'PendingReboot')][string]$Status,
        [Parameter(Mandatory = $true)][datetime]$StartedAt,
        [Parameter(Mandatory = $true)][datetime]$CompletedAt,
        [Nullable[int]]$ExitCode = $null,
        [bool]$RebootRequired = $false,
        [string]$VerificationStatus = 'NotApplicable',
        [string]$ErrorMessage = $null,
        [string]$OutputSummary = $null
    )
    return [PSCustomObject]@{
        ActionId            = $ActionId
        Status              = $Status
        StartedAt           = $StartedAt
        CompletedAt         = $CompletedAt
        DurationMs          = [int]($CompletedAt - $StartedAt).TotalMilliseconds
        ExitCode            = $ExitCode
        RebootRequired      = $RebootRequired
        VerificationStatus  = $VerificationStatus
        ErrorMessage        = $ErrorMessage
        OutputSummary       = $OutputSummary
    }
}


# ─────────────────────────────────────────────────────────────────────────────
# CONFINE ESTERNO - unico punto che invoca processi nativi reali. Tutta la
# logica di parsing/decisione a valle resta REALE ed esercitata nei test:
# la sandbox mocka SOLO questa funzione (per FilePath), mai i singoli
# Invoke-WouRun*Action.
# ─────────────────────────────────────────────────────────────────────────────

function Invoke-WouNativeToolProcess {
    param([Parameter(Mandatory = $true)][string]$FilePath, [string[]]$ArgumentList = @())
    $out = & $FilePath @ArgumentList 2>&1
    $exitCode = $LASTEXITCODE
    return [PSCustomObject]@{ Output = ($out | Out-String); ExitCode = $exitCode }
}


# ─────────────────────────────────────────────────────────────────────────────
# CATALOGO - dati puri (serializzabili JSON), nessuno scriptblock incorporato.
# La dispatch verso l'esecuzione reale avviene per ActionId, non tramite
# codice incorporato nei dati (stesso principio "niente logica UI
# hardcodata nei dati" gia' applicato al Software Manager, TASK 17).
# ─────────────────────────────────────────────────────────────────────────────

function Get-WouMaintenanceActionCatalog {
    return @(
        [PSCustomObject]@{
            Id = 'RunSfcScan'; Title = 'Verifica e ripara i file di sistema (SFC)'
            Description = 'Esegue sfc.exe /scannow: verifica i file di sistema protetti e ripara automaticamente le corruzioni trovate.'
            TimeClass = 'Long'; RequiresAdmin = $true; RequiresReboot = $false; RiskLevel = 'Low'; CanAutoRun = $false
            Preconditions = @('Nessuna anomalia diagnostica attuale richiede questa operazione - eseguibile comunque manualmente (Advanced).')
            VerifyAction = 'VerifySfc'
        }
        [PSCustomObject]@{
            Id = 'RunDismScanHealth'; Title = 'Verifica il component store (DISM ScanHealth)'
            Description = 'Esegue DISM /Online /Cleanup-Image /ScanHealth: verifica in sola lettura se il component store e'' danneggiato. Non ripara nulla.'
            TimeClass = 'Medium'; RequiresAdmin = $true; RequiresReboot = $false; RiskLevel = 'Low'; CanAutoRun = $false
            Preconditions = @('Nessuna anomalia diagnostica attuale richiede questa operazione - eseguibile comunque manualmente (Advanced).')
            VerifyAction = $null
        }
        [PSCustomObject]@{
            Id = 'RunDismRestoreHealth'; Title = 'Ripara il component store (DISM RestoreHealth)'
            Description = 'Esegue DISM /Online /Cleanup-Image /RestoreHealth: ripara il component store (richiede accesso a Windows Update o a un media di installazione). Modifica file di sistema - richiede conferma esplicita.'
            TimeClass = 'PotentiallyVeryLong'; RequiresAdmin = $true; RequiresReboot = $false; RiskLevel = 'Medium'; CanAutoRun = $false
            Preconditions = @('DISM ScanHealth deve aver rilevato un component store danneggiato (ComponentStoreSuspicious), oppure richiesta esplicita Advanced.')
            VerifyAction = 'VerifyDism'
        }
        [PSCustomObject]@{
            Id = 'RunChkdskScan'; Title = 'Verifica il filesystem (CHKDSK online)'
            Description = 'Esegue chkdsk C: /scan: verifica online il filesystem senza bloccare il disco. Sola diagnosi, nessuna riparazione.'
            TimeClass = 'Long'; RequiresAdmin = $true; RequiresReboot = $false; RiskLevel = 'Low'; CanAutoRun = $false
            Preconditions = @('Nessuna anomalia diagnostica attuale richiede questa operazione - eseguibile comunque manualmente (Advanced).')
            VerifyAction = 'VerifyChkdskScan'
        }
        [PSCustomObject]@{
            Id = 'ScheduleChkdskRepair'; Title = 'Pianifica la riparazione CHKDSK al prossimo riavvio'
            Description = 'Pianifica un controllo/riparazione CHKDSK offline sul volume di sistema al prossimo riavvio (necessario perche'' il volume di sistema non puo'' essere bloccato mentre Windows e'' in esecuzione). NON esegue alcun riavvio - solo pianifica.'
            TimeClass = 'Reboot'; RequiresAdmin = $true; RequiresReboot = $true; RiskLevel = 'High'; CanAutoRun = $false
            Preconditions = @('Il volume di sistema deve risultare marcato "dirty" (FilesystemErrorsDetected) o CHKDSK /scan deve aver rilevato problemi.', 'Richiede una conferma SEPARATA, distinta dalla conferma generale di esecuzione.')
            VerifyAction = 'VerifyChkdskDirtyBit'
        }
        [PSCustomObject]@{
            Id = 'ReviewPendingReboot'; Title = 'Ricontrolla lo stato di riavvio in sospeso'
            Description = 'Ricontrolla gli indicatori nativi di riavvio in sospeso e mostra le opzioni "Riavvia ora"/"Riavvia dopo" - non esegue MAI un riavvio da solo.'
            TimeClass = 'Rapid'; RequiresAdmin = $false; RequiresReboot = $false; RiskLevel = 'Low'; CanAutoRun = $false
            Preconditions = @()
            VerifyAction = $null
        }
        [PSCustomObject]@{
            Id = 'ClearWindowsUpdateCache'; Title = 'Svuota la cache di download di Windows Update'
            Description = 'Ferma i servizi Windows Update, svuota SoftwareDistribution\Download, riavvia i servizi. Nessuna configurazione o cronologia di aggiornamento viene alterata.'
            TimeClass = 'Medium'; RequiresAdmin = $true; RequiresReboot = $false; RiskLevel = 'Low'; CanAutoRun = $false
            Preconditions = @('Nessuna anomalia diagnostica attuale richiede questa operazione - eseguibile comunque manualmente (Advanced).')
            VerifyAction = 'VerifyWuCacheCleared'
        }
        [PSCustomObject]@{
            Id = 'RepairWinRE'; Title = 'Riabilita l''ambiente di ripristino Windows (WinRE)'
            Description = 'Esegue reagentc /enable per riabilitare l''ambiente di ripristino Windows, se risulta disabilitato.'
            TimeClass = 'Rapid'; RequiresAdmin = $true; RequiresReboot = $false; RiskLevel = 'Low'; CanAutoRun = $false
            Preconditions = @('WinRE deve risultare disabilitato.')
            VerifyAction = 'VerifyWinRE'
        }
    )
}


function Get-WouMaintenanceActionEntry {
    param([Parameter(Mandatory = $true)][string]$Id)
    foreach ($a in (Get-WouMaintenanceActionCatalog)) { if ($a.Id -eq $Id) { return $a } }
    return $null
}


# ─────────────────────────────────────────────────────────────────────────────
# DIPENDENZE - rappresentate esplicitamente (mai una lista hardcodata
# nella Queue): DISM RestoreHealth deve precedere SFC quando entrambi sono
# in coda, perche'' un component store riparato puo'' risolvere corruzioni
# che altrimenti SFC non potrebbe correggere da solo (ordine raccomandato
# da Microsoft stesso: DISM prima, poi SFC).
# ─────────────────────────────────────────────────────────────────────────────

function Get-WouMaintenanceActionDependencies {
    param([Parameter(Mandatory = $true)][string]$ActionId)
    switch ($ActionId) {
        'RunSfcScan' { return @('RunDismRestoreHealth') }   # se RestoreHealth e' anche in coda, deve girare prima
        default      { return @() }
    }
}


# ─────────────────────────────────────────────────────────────────────────────
# ESECUZIONE + VERIFICA - una funzione per azione. Ognuna produce un
# MaintenanceResult completo. Il "Verify" (quando presente) e' SPECIFICO
# per l'azione (punto 9 del TASK), mai un check generico.
# ─────────────────────────────────────────────────────────────────────────────

function Invoke-WouRunSfcScanAction {
    $startedAt = Get-Date
    Set-WouConsoleUtf8ForToolCapture | Out-Null
    try {
        $proc = Invoke-WouNativeToolProcess -FilePath 'sfc.exe' -ArgumentList @('/scannow')
        $text = ConvertTo-WouCleanToolText -Text $proc.Output
        $tail = Get-WouToolOutputTail -Text $text

        # Ordine deliberato: "riparato" e "non riparato" sono controllati
        # PRIMA del generico OK - un messaggio di riparazione potrebbe
        # altrimenti far scattare per errore il pattern OK generico.
        #
        # AVVISO DI ONESTA': i pattern OkPatterns/ProblemPatterns di
        # Get-WouToolOutcome usati per "nessuna violazione"/"violazioni
        # rilevate" sono un porting FEDELE e verificato su hardware reale
        # (fonte 85_REPAIR, v1.2-v1.5). I pattern qui sotto per distinguere
        # "riparato con successo" da "non tutto riparato" (richiesti
        # esplicitamente dal TASK 19, ma NON presenti nella fonte, che usa
        # /verifyonly a scopo diagnostico e /scannow solo come azione senza
        # riparsarne l'esito in dettaglio) sono invece BEST-EFFORT, basati
        # sulla formulazione inglese standard Microsoft, mai verificati su
        # hardware reale da questo progetto - la primissima esecuzione
        # reale (sandbox/LIVE) e' la verifica autentica.
        $repairedCheck = Get-WouToolOutcome -Text $text -OkPatterns @() -ProblemPatterns @(
            'successfully repaired (them|it)',
            'sono stat[ei] riparat[ei] con successo'
        )
        $notRepairedCheck = Get-WouToolOutcome -Text $text -OkPatterns @() -ProblemPatterns @(
            'unable to fix (some|all) of (them|it)',
            'was unable to fix',
            'impossibile\s+(correggere|riparare)\s+alcun'
        )
        $cleanCheck = Get-WouToolOutcome -Text $text `
            -OkPatterns @('did not find any integrity violations', "non ha (trovato|rilevato) (alcuna )?violazion", 'nessuna violazione (di )?integrit.\s*trovata') `
            -ProblemPatterns @('found corrupt files', "sono state rilevate violazioni dell.?integrit.")

        $sfcOutcome = if ($repairedCheck -eq 'PROBLEM') { 'CorruptionRepaired' }
            elseif ($notRepairedCheck -eq 'PROBLEM') { 'CorruptionNotRepaired' }
            elseif ($cleanCheck -eq 'OK') { 'NoIntegrityViolations' }
            else { 'Unknown' }

        $completedAt = Get-Date
        $status = if ($proc.ExitCode -eq 0) { 'Success' } else { 'Failed' }
        $verification = switch ($sfcOutcome) {
            'NoIntegrityViolations' { 'Verified' }
            'CorruptionRepaired'    { 'Verified' }
            'CorruptionNotRepaired' { 'Unresolved' }
            default                 { 'Unknown' }
        }

        return New-WouMaintenanceResult -ActionId 'RunSfcScan' -Status $status -StartedAt $startedAt -CompletedAt $completedAt `
            -ExitCode $proc.ExitCode -RebootRequired $false -VerificationStatus $verification `
            -OutputSummary "SfcOutcome=$sfcOutcome; $tail" `
            -ErrorMessage $(if ($sfcOutcome -eq 'Unknown') { "Output non riconosciuto (lingua/formato inatteso) - MAI dichiarato Success sulla sola base di questo, exit code=$($proc.ExitCode)." } else { $null })
    } catch {
        $completedAt = Get-Date
        return New-WouMaintenanceResult -ActionId 'RunSfcScan' -Status 'Failed' -StartedAt $startedAt -CompletedAt $completedAt `
            -VerificationStatus 'Unknown' -ErrorMessage $_.Exception.Message
    }
}


function Invoke-WouRunDismScanHealthAction {
    $startedAt = Get-Date
    Set-WouConsoleUtf8ForToolCapture | Out-Null
    try {
        $proc = Invoke-WouNativeToolProcess -FilePath 'DISM.exe' -ArgumentList @('/Online', '/Cleanup-Image', '/ScanHealth')
        $text = ConvertTo-WouCleanToolText -Text $proc.Output
        $tail = Get-WouToolOutputTail -Text $text

        # Pattern verificati su hardware reale (fonte 85_REPAIR v1.5).
        $outcome = Get-WouToolOutcome -Text $text `
            -OkPatterns @(
                'No component store corruption detected',
                "non\s+sono\s+stat[ei]\s+rilevat[ei]\s+danneggiament",
                "nessun\s+danneggiamento(\s+dell.?archivio(\s+dei)?\s+componenti)?\s+rilevat",
                'danneggiamento.{0,20}non.{0,15}(rilevat|trovat)',
                'negozio\s+component.{0,25}non.{0,20}danneggiat'
            ) `
            -ProblemPatterns @(
                'component store corruption detected',
                'archivio(\s+dei)?\s+componenti.{1,4}ripristinabile',
                'rilevato\s+danneggiamento',
                'danneggiamento.{0,20}(rilevat|trovat)',
                'negozio\s+component.{0,25}(danneggiat|ripristinabile)'
            )

        $completedAt = Get-Date
        $status = if ($proc.ExitCode -eq 0) { 'Success' } else { 'Failed' }
        return New-WouMaintenanceResult -ActionId 'RunDismScanHealth' -Status $status -StartedAt $startedAt -CompletedAt $completedAt `
            -ExitCode $proc.ExitCode -RebootRequired $false -VerificationStatus 'NotApplicable' `
            -OutputSummary "DismScanHealthOutcome=$outcome; $tail" `
            -ErrorMessage $(if ($outcome -eq 'UNKNOWN') { "Output non riconosciuto - exit code=$($proc.ExitCode) (0=comando terminato senza errori, ma il testo non e' stato interpretato)." } else { $null })
    } catch {
        $completedAt = Get-Date
        return New-WouMaintenanceResult -ActionId 'RunDismScanHealth' -Status 'Failed' -StartedAt $startedAt -CompletedAt $completedAt `
            -VerificationStatus 'Unknown' -ErrorMessage $_.Exception.Message
    }
}


function Invoke-WouRunDismRestoreHealthAction {
    $startedAt = Get-Date
    Set-WouConsoleUtf8ForToolCapture | Out-Null
    try {
        $proc = Invoke-WouNativeToolProcess -FilePath 'DISM.exe' -ArgumentList @('/Online', '/Cleanup-Image', '/RestoreHealth')
        $text = ConvertTo-WouCleanToolText -Text $proc.Output
        $tail = Get-WouToolOutputTail -Text $text
        $completedAt = Get-Date
        $status = if ($proc.ExitCode -eq 0) { 'Success' } else { 'Failed' }

        # Verify specifico (punto 9 del TASK): dopo una RestoreHealth, la
        # verifica corretta e' un nuovo ScanHealth, non "il processo e'
        # terminato" - MAI dichiarato Success solo perche' l'exit code e' 0.
        $verifyResult = Invoke-WouRunDismScanHealthAction
        $verifyOutcome = if ($verifyResult.OutputSummary -match 'DismScanHealthOutcome=(\w+)') { $Matches[1] } else { 'UNKNOWN' }
        $verification = switch ($verifyOutcome) {
            'OK'      { 'Verified' }
            'PROBLEM' { 'Unresolved' }
            default   { 'Unknown' }
        }

        return New-WouMaintenanceResult -ActionId 'RunDismRestoreHealth' -Status $status -StartedAt $startedAt -CompletedAt $completedAt `
            -ExitCode $proc.ExitCode -RebootRequired $false -VerificationStatus $verification `
            -OutputSummary "RestoreHealth: $tail | Verify(ScanHealth): $($verifyResult.OutputSummary)"
    } catch {
        $completedAt = Get-Date
        return New-WouMaintenanceResult -ActionId 'RunDismRestoreHealth' -Status 'Failed' -StartedAt $startedAt -CompletedAt $completedAt `
            -VerificationStatus 'Unknown' -ErrorMessage $_.Exception.Message
    }
}


function Invoke-WouRunChkdskScanAction {
    $startedAt = Get-Date
    Set-WouConsoleUtf8ForToolCapture | Out-Null
    try {
        $proc = Invoke-WouNativeToolProcess -FilePath 'chkdsk.exe' -ArgumentList @($env:SystemDrive, '/scan')
        $text = ConvertTo-WouCleanToolText -Text $proc.Output
        $tail = Get-WouToolOutputTail -Text $text

        # Pattern verificati su hardware reale (fonte 85_REPAIR v1.2).
        $outcome = Get-WouToolOutcome -Text $text `
            -OkPatterns @('found no problems', 'nessun problema rilevato') `
            -ProblemPatterns @('found problems', 'rilevat[oi] error', 'file system.{0,20}danneggiat', 'necessari[oa].{0,15}chkdsk\s*/f')

        $completedAt = Get-Date
        $status = if ($proc.ExitCode -eq 0) { 'Success' } else { 'Failed' }
        $verification = switch ($outcome) {
            'OK'      { 'Verified' }
            'PROBLEM' { 'Unresolved' }
            default   { 'Unknown' }
        }
        return New-WouMaintenanceResult -ActionId 'RunChkdskScan' -Status $status -StartedAt $startedAt -CompletedAt $completedAt `
            -ExitCode $proc.ExitCode -RebootRequired $false -VerificationStatus $verification `
            -OutputSummary "ChkdskScanOutcome=$outcome; $tail"
    } catch {
        $completedAt = Get-Date
        return New-WouMaintenanceResult -ActionId 'RunChkdskScan' -Status 'Failed' -StartedAt $startedAt -CompletedAt $completedAt `
            -VerificationStatus 'Unknown' -ErrorMessage $_.Exception.Message
    }
}


function Invoke-WouScheduleChkdskRepairAction {
    <#
      MAI eseguito senza -Confirmed (conferma SEPARATA, oltre a quella
      generale) - vedi motivazione in Preconditions del catalogo. Non
      esegue mai chkdsk /f interattivamente (il volume di sistema non puo'
      essere bloccato) - usa "fsutil dirty set" per marcare il volume,
      esattamente il meccanismo nativo che fa si' che autochk lo verifichi
      al prossimo avvio, SENZA pianificare alcun riavvio.
    #>
    param([switch]$Confirmed)

    $startedAt = Get-Date
    if (-not $Confirmed) {
        $completedAt = Get-Date
        return New-WouMaintenanceResult -ActionId 'ScheduleChkdskRepair' -Status 'Skipped' -StartedAt $startedAt -CompletedAt $completedAt `
            -VerificationStatus 'NotApplicable' -ErrorMessage 'Richiede una conferma separata ed esplicita (-Confirmed) - non eseguita.'
    }

    try {
        $proc = Invoke-WouNativeToolProcess -FilePath 'fsutil.exe' -ArgumentList @('dirty', 'set', $env:SystemDrive)
        $completedAt = Get-Date
        $status = if ($proc.ExitCode -eq 0) { 'PendingReboot' } else { 'Failed' }
        return New-WouMaintenanceResult -ActionId 'ScheduleChkdskRepair' -Status $status -StartedAt $startedAt -CompletedAt $completedAt `
            -ExitCode $proc.ExitCode -RebootRequired $true -VerificationStatus 'NotApplicable' `
            -OutputSummary "Volume $($env:SystemDrive) marcato per verifica CHKDSK al prossimo riavvio. Nessun riavvio eseguito da WinOpt."
    } catch {
        $completedAt = Get-Date
        return New-WouMaintenanceResult -ActionId 'ScheduleChkdskRepair' -Status 'Failed' -StartedAt $startedAt -CompletedAt $completedAt `
            -VerificationStatus 'Unknown' -ErrorMessage $_.Exception.Message
    }
}


function Invoke-WouReviewPendingRebootAction {
    $startedAt = Get-Date
    try {
        $indicators = [PSCustomObject]@{ ComponentBasedServicing = $false; WindowsUpdateAutoUpdate = $false; PendingFileRename = $false }
        try { $indicators.ComponentBasedServicing = [bool](Test-Path -LiteralPath 'HKLM:\SOFTWARE\Microsoft\Windows\CurrentVersion\Component Based Servicing\RebootPending') } catch { }
        try { $indicators.WindowsUpdateAutoUpdate = [bool](Test-Path -LiteralPath 'HKLM:\SOFTWARE\Microsoft\Windows\CurrentVersion\WindowsUpdate\Auto Update\RebootRequired') } catch { }
        try {
            $val = Get-ItemProperty -LiteralPath 'HKLM:\SYSTEM\CurrentControlSet\Control\Session Manager' -Name 'PendingFileRenameOperations' -ErrorAction Stop
            $indicators.PendingFileRename = [bool]$val
        } catch { }
        $pending = $indicators.ComponentBasedServicing -or $indicators.WindowsUpdateAutoUpdate -or $indicators.PendingFileRename

        $completedAt = Get-Date
        $status = if ($pending) { 'PendingReboot' } else { 'Success' }
        return New-WouMaintenanceResult -ActionId 'ReviewPendingReboot' -Status $status -StartedAt $startedAt -CompletedAt $completedAt `
            -RebootRequired $pending -VerificationStatus 'NotApplicable' `
            -OutputSummary "PendingReboot=$pending (ComponentBasedServicing=$($indicators.ComponentBasedServicing), WindowsUpdateAutoUpdate=$($indicators.WindowsUpdateAutoUpdate), PendingFileRename=$($indicators.PendingFileRename)). Nessun riavvio eseguito - solo verifica."
    } catch {
        $completedAt = Get-Date
        return New-WouMaintenanceResult -ActionId 'ReviewPendingReboot' -Status 'Failed' -StartedAt $startedAt -CompletedAt $completedAt `
            -VerificationStatus 'Unknown' -ErrorMessage $_.Exception.Message
    }
}


function Invoke-WouClearWindowsUpdateCacheAction {
    <# Fedele alla fonte (40_CLEAN\DEEP.ps1): ferma i servizi WU, svuota
       SOLO SoftwareDistribution\Download (mai l'intera cartella
       SoftwareDistribution, mai indiscriminatamente), riavvia i servizi. #>
    $startedAt = Get-Date
    $wuServices = @('wuauserv', 'bits', 'dosvc', 'cryptsvc')
    $stoppedServices = @()
    try {
        foreach ($svcName in $wuServices) {
            try {
                $svc = Get-Service -Name $svcName -ErrorAction Stop
                if ($svc.Status -eq 'Running') {
                    Stop-Service -Name $svcName -Force -ErrorAction SilentlyContinue
                    $stoppedServices += $svcName
                }
            } catch { }
        }

        $cachePath = Join-Path $env:SystemRoot 'SoftwareDistribution\Download'
        $freedBytes = 0
        $cleanErrors = @()
        if (Test-Path -LiteralPath $cachePath) {
            $items = Get-ChildItem -LiteralPath $cachePath -Force -ErrorAction SilentlyContinue
            foreach ($item in $items) {
                try {
                    $size = if ($item.PSIsContainer) { (Get-ChildItem -LiteralPath $item.FullName -Recurse -Force -ErrorAction SilentlyContinue | Measure-Object -Property Length -Sum).Sum } else { $item.Length }
                    Remove-Item -LiteralPath $item.FullName -Recurse -Force -ErrorAction Stop
                    $freedBytes += [int64]($size)
                } catch {
                    $cleanErrors += "$($item.Name): $($_.Exception.Message)"
                }
            }
        }

        foreach ($svcName in $stoppedServices) {
            try { Start-Service -Name $svcName -ErrorAction SilentlyContinue } catch { }
        }

        $completedAt = Get-Date
        $status = if ($cleanErrors.Count -eq 0) { 'Success' } elseif ($freedBytes -gt 0) { 'Partial' } else { 'Failed' }
        return New-WouMaintenanceResult -ActionId 'ClearWindowsUpdateCache' -Status $status -StartedAt $startedAt -CompletedAt $completedAt `
            -VerificationStatus 'NotApplicable' `
            -OutputSummary "Liberati $([math]::Round($freedBytes / 1MB, 1))MB. Servizi riavviati: $($stoppedServices -join ', ')." `
            -ErrorMessage $(if ($cleanErrors.Count -gt 0) { $cleanErrors -join '; ' } else { $null })
    } catch {
        $completedAt = Get-Date
        # Anche in caso di eccezione, tenta di riavviare i servizi fermati
        # prima di uscire - mai lasciare Windows Update permanentemente fermo.
        foreach ($svcName in $stoppedServices) {
            try { Start-Service -Name $svcName -ErrorAction SilentlyContinue } catch { }
        }
        return New-WouMaintenanceResult -ActionId 'ClearWindowsUpdateCache' -Status 'Failed' -StartedAt $startedAt -CompletedAt $completedAt `
            -VerificationStatus 'Unknown' -ErrorMessage $_.Exception.Message
    }
}


function Invoke-WouRepairWinREAction {
    $startedAt = Get-Date
    try {
        $proc = Invoke-WouNativeToolProcess -FilePath 'reagentc.exe' -ArgumentList @('/enable')
        $completedAt = Get-Date
        $status = if ($proc.ExitCode -eq 0) { 'Success' } else { 'Failed' }

        $verifyProc = Invoke-WouNativeToolProcess -FilePath 'reagentc.exe' -ArgumentList @('/info')
        $verifyText = ConvertTo-WouCleanToolText -Text $verifyProc.Output
        $verifyOutcome = Get-WouToolOutcome -Text $verifyText -OkPatterns @('Enabled', "Abilitat[oa]") -ProblemPatterns @('Disabled', "Disabilitat[oa]")
        $verification = switch ($verifyOutcome) {
            'OK'      { 'Verified' }
            'PROBLEM' { 'Unresolved' }
            default   { 'Unknown' }
        }

        return New-WouMaintenanceResult -ActionId 'RepairWinRE' -Status $status -StartedAt $startedAt -CompletedAt $completedAt `
            -ExitCode $proc.ExitCode -RebootRequired $false -VerificationStatus $verification `
            -OutputSummary "reagentc /enable exit=$($proc.ExitCode); verifica: $verifyOutcome"
    } catch {
        $completedAt = Get-Date
        return New-WouMaintenanceResult -ActionId 'RepairWinRE' -Status 'Failed' -StartedAt $startedAt -CompletedAt $completedAt `
            -VerificationStatus 'Unknown' -ErrorMessage $_.Exception.Message
    }
}


function Invoke-WouMaintenanceActionExecution {
    <# Dispatcher unico per ActionId - punto di ingresso usato da
       MaintenanceEngine.ps1/Queue.ps1, mai i singoli Invoke-WouRun*
       chiamati direttamente dall'esterno di questo file. #>
    param([Parameter(Mandatory = $true)][string]$ActionId, [switch]$Confirmed)

    switch ($ActionId) {
        'RunSfcScan'             { return Invoke-WouRunSfcScanAction }
        'RunDismScanHealth'      { return Invoke-WouRunDismScanHealthAction }
        'RunDismRestoreHealth'   { return Invoke-WouRunDismRestoreHealthAction }
        'RunChkdskScan'          { return Invoke-WouRunChkdskScanAction }
        'ScheduleChkdskRepair'   { return Invoke-WouScheduleChkdskRepairAction -Confirmed:$Confirmed }
        'ReviewPendingReboot'    { return Invoke-WouReviewPendingRebootAction }
        'ClearWindowsUpdateCache' { return Invoke-WouClearWindowsUpdateCacheAction }
        'RepairWinRE'            { return Invoke-WouRepairWinREAction }
        default {
            $now = Get-Date
            return New-WouMaintenanceResult -ActionId $ActionId -Status 'Failed' -StartedAt $now -CompletedAt $now -VerificationStatus 'NotApplicable' -ErrorMessage "ActionId sconosciuto: $ActionId"
        }
    }
}
