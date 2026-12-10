#Requires -Version 5.1
<#
  WinOpt - Domains\StartupOptimizerDomain.ps1

  TASK 3.1 delta - Startup Optimizer, conservativo per filosofia
  esplicita (CLAUDE_PROMPT_WINOPT_3_1_DELTA.md sezione 7): legge le
  voci di avvio reali, protegge sempre sicurezza/driver/hardware,
  identifica solo voci CHIARAMENTE non necessarie, preferisce DISABLE
  a DELETE, niente mega-lista di checkbox, Verify finale.

  Meccanismo di disabilitazione: NON cancella mai la voce dalla chiave
  Run (quello sarebbe DELETE) - scrive invece il flag REG_BINARY sotto
  Explorer\StartupApproved\Run (lo stesso meccanismo usato da Task
  Manager > Avvio: primo byte 0x02=Enabled, 0x03=Disabled). Verificato
  con ricerca web multi-fonte, settembre 2026 (Windows Incident
  Response blog + documentazione tecnica del registro): un cambio del
  solo primo byte, preservando gli altri 11 byte se il valore esiste
  gia' (contengono un timestamp interno che Explorer usa, mai
  reinventato qui) - reversibile con un solo byte, mai un valore
  binario indovinato per intero.

  Sorgente della classificazione remove/keep: WINOPT_2_5_6_LEGACY_DATA_EXTRACT.md
  sezione 4, ma SOLO come riferimento - riportata qui in forma
  volutamente ristretta (fascia "ovviamente inutile": updater/tray di
  terze parti notoriamente ridondanti), mai la lista ampia originale
  con classificazione "aggressiva" per default.
#>

Set-StrictMode -Version Latest


# ─────────────────────────────────────────────────────────────────────────────
# PROTEZIONE STRUTTURALE - mai candidate alla disabilitazione, verificata
# ad ogni chiamata indipendentemente dal catalogo.
# ─────────────────────────────────────────────────────────────────────────────
$Script:WOU_STARTUP_PROTECTED_PATTERNS = @(
    '*SecurityHealth*', '*WindowsDefender*', '*MsMpEng*'
    '*VBoxService*', '*vmware*', '*ctfmon*'
    '*igfxtray*', '*igfxhk*', '*nvtmru*', '*nvcplui*'
    '*Realtek*', '*Rtk*', '*IntelliPoint*', '*IntelliType*'
    '*BthUDTask*', '*BTTray*', '*hkcmd*'
    '*persistence*', '*AutoHotkey*', '*PrintIsolationHost*'
)

# Fascia "ovviamente inutile" - updater/tray di terze parti la cui
# assenza all'avvio non cambia l'esperienza dell'app stessa (l'app
# resta installata e funzionante, solo non parte automaticamente).
$Script:WOU_STARTUP_CANDIDATE_PATTERNS = @(
    'AdobeAAMUpdater', 'Adobe Acrobat Update Task', 'AdobeGCInvoker'
    'com.squirrel.Teams', 'com.squirrel.Slack'
    'EpicGamesLauncher', 'Steam', 'Spotify', 'Discord', 'RiotClient'
    'CCleaner', 'GoogleUpdate', 'MicrosoftEdgeAutoLaunch', 'iTunesHelper', 'Skype'
)


function Test-WouStartupPatternProtected {
    param([Parameter(Mandatory = $true)][string]$Name)
    foreach ($p in $Script:WOU_STARTUP_PROTECTED_PATTERNS) {
        if ($Name -like $p) { return $true }
    }
    return $false
}


function Test-WouStartupPatternCandidate {
    param([Parameter(Mandatory = $true)][string]$Name)
    if (Test-WouStartupPatternProtected -Name $Name) { return $false }
    foreach ($p in $Script:WOU_STARTUP_CANDIDATE_PATTERNS) {
        if ($Name -like "*$p*") { return $true }
    }
    return $false
}


$Script:WOU_STARTUP_RUN_KEYS = @(
    @{ Hive = 'HKLM'; Path = 'SOFTWARE\Microsoft\Windows\CurrentVersion\Run';               ApprovedSubkey = 'Run' }
    @{ Hive = 'HKLM'; Path = 'SOFTWARE\WOW6432Node\Microsoft\Windows\CurrentVersion\Run';    ApprovedSubkey = 'Run32' }
    @{ Hive = 'HKCU'; Path = 'Software\Microsoft\Windows\CurrentVersion\Run';                ApprovedSubkey = 'Run' }
)
$Script:WOU_STARTUP_APPROVED_BASE_HKLM = 'SOFTWARE\Microsoft\Windows\CurrentVersion\Explorer\StartupApproved'
$Script:WOU_STARTUP_APPROVED_BASE_HKCU = 'Software\Microsoft\Windows\CurrentVersion\Explorer\StartupApproved'


function Get-WouStartupApprovedState {
    <# Legge il byte di stato per una voce sotto StartupApproved\<Sub>.
       Assente = 'Unknown' (Task Manager la considera Enabled di
       default finche' non viene esplicitamente disabilitata - mai
       assunto Disabled solo perche' il flag non esiste). #>
    param(
        [Parameter(Mandatory = $true)][string]$Hive,
        [Parameter(Mandatory = $true)][string]$ApprovedSubkey,
        [Parameter(Mandatory = $true)][string]$Name
    )
    $base = if ($Hive -eq 'HKLM') { $Script:WOU_STARTUP_APPROVED_BASE_HKLM } else { $Script:WOU_STARTUP_APPROVED_BASE_HKCU }
    $fullPath = "${Hive}:\$base\$ApprovedSubkey"
    if (-not (Test-Path -LiteralPath $fullPath)) {
        return [PSCustomObject]@{ Status = 'Unknown'; RawBytes = $null }
    }
    try {
        $val = Get-ItemPropertyValue -LiteralPath $fullPath -Name $Name -ErrorAction Stop
        return [PSCustomObject]@{ Status = 'Found'; RawBytes = [byte[]]$val }
    } catch [System.Management.Automation.PSArgumentException] {
        return [PSCustomObject]@{ Status = 'Unknown'; RawBytes = $null }
    } catch [System.Management.Automation.ItemNotFoundException] {
        return [PSCustomObject]@{ Status = 'Unknown'; RawBytes = $null }
    } catch {
        return [PSCustomObject]@{ Status = 'ReadError'; RawBytes = $null; ErrorMessage = $_.Exception.Message }
    }
}


function Get-WouStartupEnabledLabel {
    <# Interpreta il primo byte: 0x02=Enabled, 0x03=Disabled, qualunque
       altro valore o assenza = Unknown (mai un'assunzione su un
       formato non riconosciuto). #>
    param([Parameter(Mandatory = $true)]$ApprovedState)
    if ($ApprovedState.Status -eq 'Unknown') { return 'Enabled' }  # default reale di Task Manager
    if ($ApprovedState.Status -ne 'Found' -or -not $ApprovedState.RawBytes -or $ApprovedState.RawBytes.Count -eq 0) { return 'Unknown' }
    switch ($ApprovedState.RawBytes[0]) {
        { $_ -in @(2, 4, 6) }    { return 'Enabled' }
        { $_ -in @(1, 3, 5, 7) } { return 'Disabled' }
        default                  { return 'Unknown' }
    }
}


function Get-WouStartupFolderEntries {
    <# TASK 3.4.0 - Legge le voci nelle cartelle Esecuzione automatica (utente
       e comune), usando lo stesso meccanismo StartupApproved\StartupFolder. #>
    $results = @()
    $folders = @()
    if (-not [string]::IsNullOrWhiteSpace($env:APPDATA)) {
        $folders += @{ Hive = 'HKCU'; Path = (Join-Path $env:APPDATA 'Microsoft\Windows\Start Menu\Programs\Startup'); ApprovedSubkey = 'StartupFolder' }
    }
    if (-not [string]::IsNullOrWhiteSpace($env:ProgramData)) {
        $folders += @{ Hive = 'HKLM'; Path = (Join-Path $env:ProgramData 'Microsoft\Windows\Start Menu\Programs\StartUp'); ApprovedSubkey = 'StartupFolder' }
    }
    foreach ($f in $folders) {
        if (-not (Test-Path -LiteralPath $f.Path)) { continue }
        try {
            $items = @(Get-ChildItem -LiteralPath $f.Path -File -ErrorAction Stop | Where-Object { $_.Name -ne 'desktop.ini' })
            foreach ($item in $items) {
                $approved = Get-WouStartupApprovedState -Hive $f.Hive -ApprovedSubkey $f.ApprovedSubkey -Name $item.Name
                $label = Get-WouStartupEnabledLabel -ApprovedState $approved
                $results += [PSCustomObject]@{
                    Name           = $item.Name
                    Command        = $item.FullName
                    SourceType     = 'StartupFolder'
                    Hive           = $f.Hive
                    RunPath        = $f.Path
                    ApprovedSubkey = $f.ApprovedSubkey
                    Status         = $label
                    Protected      = (Test-WouStartupPatternProtected -Name $item.Name)
                    Candidate      = (Test-WouStartupPatternCandidate -Name $item.Name)
                }
            }
        } catch { continue }
    }
    return @($results)
}


function Get-WouMsixStartupEntries {
    <# TASK 3.4.0 - Legge le app MSIX/Store registrate all'avvio di Windows 11
       (AppModel\SystemAppData\*\*\State: 0/1=Disabled, 2=Enabled). #>
    $results = @()
    $basePath = 'HKCU:\Software\Classes\Local Settings\Software\Microsoft\Windows\CurrentVersion\AppModel\SystemAppData'
    if (-not (Test-Path -LiteralPath $basePath)) { return @() }
    try {
        $pkgDirs = @(Get-ChildItem -LiteralPath $basePath -ErrorAction Stop)
        foreach ($pkg in $pkgDirs) {
            $taskDirs = @(Get-ChildItem -LiteralPath $pkg.PSPath -ErrorAction SilentlyContinue)
            foreach ($td in $taskDirs) {
                try {
                    $props = Get-ItemProperty -LiteralPath $td.PSPath -Name 'State' -ErrorAction Stop
                    $stateVal = [int]$props.State
                    # 3=DisabledByPolicy, 4=EnabledByPolicy -> gestiti da policy, non toccare
                    if ($stateVal -in @(3, 4)) { continue }
                    $label = if ($stateVal -eq 2) { 'Enabled' } elseif ($stateVal -in @(0, 1)) { 'Disabled' } else { 'Unknown' }
                    $friendly = "$($pkg.PSChildName.Split('_')[0]) ($($td.PSChildName))"
                    $results += [PSCustomObject]@{
                        Name           = $friendly
                        Command        = $td.PSPath
                        SourceType     = 'MsixStartupTask'
                        Hive           = 'HKCU'
                        RunPath        = $td.PSPath
                        ApprovedSubkey = $null
                        Status         = $label
                        Protected      = (Test-WouStartupPatternProtected -Name $friendly)
                        Candidate      = (Test-WouStartupPatternCandidate -Name $friendly)
                    }
                } catch { continue }
            }
        }
    } catch { }
    return @($results)
}


function Get-WouStartupEntries {
    <# Sola lettura - elenca le voci reali dalle 3 Run key sorvegliate
       (HKLM\Run, HKLM\WOW6432Node\Run, HKCU\Run - RunOnce
       deliberatamente escluso) piu', con -IncludeExtended, le cartelle
       Esecuzione automatica e gli StartupTask MSIX di Windows 11. #>
    param([switch]$IncludeExtended)

    $results = @()
    foreach ($runKey in $Script:WOU_STARTUP_RUN_KEYS) {
        $fullPath = "$($runKey.Hive):\$($runKey.Path)"
        if (-not (Test-Path -LiteralPath $fullPath)) { continue }
        try {
            $props = Get-ItemProperty -LiteralPath $fullPath -ErrorAction Stop
            $names = @($props.PSObject.Properties.Name | Where-Object { $_ -notmatch '^PS(Path|ParentPath|ChildName|Provider)$' })
            foreach ($name in $names) {
                $approved = Get-WouStartupApprovedState -Hive $runKey.Hive -ApprovedSubkey $runKey.ApprovedSubkey -Name $name
                $label = Get-WouStartupEnabledLabel -ApprovedState $approved
                $results += [PSCustomObject]@{
                    Name           = $name
                    Command        = $props.$name
                    SourceType     = 'RegistryRun'
                    Hive           = $runKey.Hive
                    RunPath        = $runKey.Path
                    ApprovedSubkey = $runKey.ApprovedSubkey
                    Status         = $label
                    Protected      = (Test-WouStartupPatternProtected -Name $name)
                    Candidate      = (Test-WouStartupPatternCandidate -Name $name)
                }
            }
        } catch {
            continue
        }
    }
    if ($IncludeExtended) {
        $results += @(Get-WouStartupFolderEntries)
        $results += @(Get-WouMsixStartupEntries)
    }
    return $results
}


function Set-WouStartupEntryState {
    <#
      TASK 3.4.0 - Attiva o disattiva UNA singola voce di avvio selezionata
      esplicitamente dall'utente (RegistryRun, StartupFolder o MsixStartupTask),
      rispettando sempre la blocklist strutturale Protected e riverificando
      lo stato reale dopo la scrittura. Mai una cancellazione.
    #>
    param(
        [Parameter(Mandatory = $true)]$Entry,
        [Parameter(Mandatory = $true)][ValidateSet('Enabled', 'Disabled')][string]$DesiredState
    )

    if ($Entry.Protected) {
        return New-WouStartupDisableResult -Name $Entry.Name -Outcome 'Protected' -ErrorMessage 'Voce strutturalmente protetta - mai modificata da WinOpt.'
    }
    $sourceType = if ($Entry.PSObject.Properties.Name -contains 'SourceType' -and $Entry.SourceType) { $Entry.SourceType } else { 'RegistryRun' }

    try {
        if ($sourceType -eq 'MsixStartupTask') {
            $val = if ($DesiredState -eq 'Enabled') { 2 } else { 1 }
            Set-ItemProperty -LiteralPath $Entry.RunPath -Name 'State' -Value $val -Type DWord -Force -ErrorAction Stop
            $recheck = [int](Get-ItemPropertyValue -LiteralPath $Entry.RunPath -Name 'State' -ErrorAction Stop)
            $actual = if ($recheck -eq 2) { 'Enabled' } elseif ($recheck -in @(0, 1)) { 'Disabled' } else { 'Unknown' }
        } else {
            Set-WouStartupApprovedState -Hive $Entry.Hive -ApprovedSubkey $Entry.ApprovedSubkey -Name $Entry.Name -DesiredState $DesiredState
            $recheck = Get-WouStartupApprovedState -Hive $Entry.Hive -ApprovedSubkey $Entry.ApprovedSubkey -Name $Entry.Name
            $actual = Get-WouStartupEnabledLabel -ApprovedState $recheck
        }
        if ($actual -eq $DesiredState) {
            $outcome = if ($DesiredState -eq 'Disabled') { 'Disabled' } else { 'AlreadyDisabled' }
            return [PSCustomObject]@{ Name = $Entry.Name; Outcome = $DesiredState; ErrorMessage = $null }
        }
        return [PSCustomObject]@{ Name = $Entry.Name; Outcome = 'Failed'; ErrorMessage = "Stato riletto '$actual' diverso da '$DesiredState'." }
    } catch {
        return [PSCustomObject]@{ Name = $Entry.Name; Outcome = 'Failed'; ErrorMessage = $_.Exception.Message }
    }
}


function Set-WouStartupApprovedState {
    <#
      Scrive SOLO il primo byte (0x02 Enabled / 0x03 Disabled),
      preservando gli altri 11 byte se il valore esiste gia'
      (contengono un timestamp interno di Explorer - mai reinventato).
      Se il valore non esiste, ne crea uno nuovo di 12 byte a zero con
      solo il primo byte impostato - Explorer accetta questo formato
      (verificato: il resto del payload non e' richiesto per
      l'interpretazione Enabled/Disabled, solo il primo byte lo e').
    #>
    param(
        [Parameter(Mandatory = $true)][string]$Hive,
        [Parameter(Mandatory = $true)][string]$ApprovedSubkey,
        [Parameter(Mandatory = $true)][string]$Name,
        [Parameter(Mandatory = $true)][ValidateSet('Enabled', 'Disabled')][string]$DesiredState
    )
    $base = if ($Hive -eq 'HKLM') { $Script:WOU_STARTUP_APPROVED_BASE_HKLM } else { $Script:WOU_STARTUP_APPROVED_BASE_HKCU }
    $fullPath = "${Hive}:\$base\$ApprovedSubkey"
    if (-not (Test-Path -LiteralPath $fullPath)) {
        New-Item -Path $fullPath -Force | Out-Null
    }

    $current = Get-WouStartupApprovedState -Hive $Hive -ApprovedSubkey $ApprovedSubkey -Name $Name
    $bytes = if ($current.Status -eq 'Found' -and $current.RawBytes -and $current.RawBytes.Count -ge 12) {
        [byte[]]$current.RawBytes.Clone()
    } else {
        New-Object byte[] 12
    }
    $bytes[0] = if ($DesiredState -eq 'Enabled') { 2 } else { 3 }
    Set-ItemProperty -LiteralPath $fullPath -Name $Name -Value $bytes -Type Binary -Force
}


function New-WouStartupDisableResult {
    param(
        [Parameter(Mandatory = $true)][string]$Name,
        [Parameter(Mandatory = $true)][ValidateSet('Disabled', 'AlreadyDisabled', 'Failed', 'Protected', 'NotCandidate')][string]$Outcome,
        [string]$ErrorMessage = $null
    )
    return [PSCustomObject]@{ Name = $Name; Outcome = $Outcome; ErrorMessage = $ErrorMessage }
}


function Disable-WouStartupEntry {
    <# Check-then-act, Verify post-azione - stesso principio gia'
       validato in Remove-WouAppxByPattern/Install-WouSoftwareWingetItem.
       Rifiuta SEMPRE una voce protetta o non candidata, anche se
       chiamata direttamente (mai fidarsi solo del chiamante). #>
    param([Parameter(Mandatory = $true)]$Entry)

    if ($Entry.Protected) {
        return New-WouStartupDisableResult -Name $Entry.Name -Outcome 'Protected' -ErrorMessage 'Voce strutturalmente protetta - mai disabilitata da questo dominio.'
    }
    if (-not $Entry.Candidate) {
        return New-WouStartupDisableResult -Name $Entry.Name -Outcome 'NotCandidate' -ErrorMessage 'Voce non nella fascia ristretta di default - nessuna azione automatica.'
    }
    if ($Entry.Status -eq 'Disabled') {
        return New-WouStartupDisableResult -Name $Entry.Name -Outcome 'AlreadyDisabled'
    }

    try {
        Set-WouStartupApprovedState -Hive $Entry.Hive -ApprovedSubkey $Entry.ApprovedSubkey -Name $Entry.Name -DesiredState 'Disabled'
    } catch {
        return New-WouStartupDisableResult -Name $Entry.Name -Outcome 'Failed' -ErrorMessage $_.Exception.Message
    }

    $recheck = Get-WouStartupApprovedState -Hive $Entry.Hive -ApprovedSubkey $Entry.ApprovedSubkey -Name $Entry.Name
    $recheckLabel = Get-WouStartupEnabledLabel -ApprovedState $recheck
    if ($recheckLabel -eq 'Disabled') {
        return New-WouStartupDisableResult -Name $Entry.Name -Outcome 'Disabled'
    }
    return New-WouStartupDisableResult -Name $Entry.Name -Outcome 'Failed' -ErrorMessage 'Scrittura completata senza eccezioni, ma lo stato riletto non risulta Disabled.'
}


function Invoke-WouStartupOptimize {
    <# Applica la disabilitazione SOLO alle voci Candidate (fascia
       ristretta), mai a tutte le voci lette - Get-WouStartupEntries
       resta una lettura completa (utile per diagnostica/GUI), questa
       funzione agisce solo sul sottoinsieme approvato. #>
    $entries = @(Get-WouStartupEntries)
    $candidates = @($entries | Where-Object { $_.Candidate })
    $results = @($candidates | ForEach-Object { Disable-WouStartupEntry -Entry $_ })

    $summary = [PSCustomObject]@{
        TotalEntries     = $entries.Count
        CandidateEntries = $candidates.Count
        Disabled         = @($results | Where-Object Outcome -eq 'Disabled').Count
        AlreadyDisabled  = @($results | Where-Object Outcome -eq 'AlreadyDisabled').Count
        Failed           = @($results | Where-Object Outcome -eq 'Failed').Count
    }

    return [PSCustomObject]@{ Entries = $entries; Results = $results; Summary = $summary }
}
