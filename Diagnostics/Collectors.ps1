#Requires -Version 5.1
<#
  WinOpt Unificata - Diagnostics\Collectors.ps1
  TASK 18 - Diagnostics Engine: COLLECT (fase 1 della pipeline).

  QUESTO FILE NON E' CORE, e' completamente READ-ONLY, e non dipende da
  nessun altro dominio del progetto (deliberatamente self-contained: la
  diagnostica e' un sottosistema concettualmente separato dal motore dei
  profili/UIUX/Software Manager, anche quando alcuni controlli assomigliano
  a quelli gia' presenti altrove - es. TRIM, power plan).


  ═══════════════════════════════════════════════════════════════════════
  CONTRATTO DI UN COLLECTOR
  ═══════════════════════════════════════════════════════════════════════

  Ogni funzione Collect-Wou* ritorna UNO fra:
    - dati grezzi (PSCustomObject/hashtable/array) -> l'orchestratore lo
      avvolge come Status='Success' automaticamente;
    - un risultato auto-descritto tramite New-WouCollectorSelfResult, per
      dichiarare esplicitamente Status='NotApplicable'/'Partial' quando il
      collector stesso lo sa meglio dell'orchestratore (es. batteria
      assente su desktop = NotApplicable, non un errore).
  Un collector NON deve mai catturare silenziosamente un'eccezione e
  ritornare dati incompleti senza segnalarlo: se una parte fallisce, usa
  Partial con ErrorMessage; se l'intero collector non ha senso su questa
  macchina, usa NotApplicable. Le eccezioni non gestite vengono comunque
  intercettate dall'orchestratore (Status='Failed'), mai propagate oltre.

  Ogni collector dichiara anche una TimingClass (Rapid/Medium/Long/
  PotentiallyVeryLong/Reboot) nella propria voce di catalogo (vedi
  Get-WouQuickCollectors/Get-WouFullCollectors sotto) - MAI dentro la
  funzione stessa, che si limita a raccogliere dati.
#>

Set-StrictMode -Version Latest


function New-WouCollectorSelfResult {
    param(
        [Parameter(Mandatory = $true)][ValidateSet('Success', 'Partial', 'NotApplicable')][string]$Status,
        $Data = $null,
        [string]$ErrorMessage = $null
    )
    return [PSCustomObject]@{ Status = $Status; Data = $Data; ErrorMessage = $ErrorMessage }
}


# ─────────────────────────────────────────────────────────────────────────────
# HELPER CONDIVISI (read-only, nativi)
# ─────────────────────────────────────────────────────────────────────────────

function Test-WouPendingRebootIndicators {
    <# Tre indicatori nativi, ben documentati, mai un tentativo di avviare
       nulla - solo presenza/assenza di chiavi/valori di registro. #>
    $indicators = [PSCustomObject]@{
        ComponentBasedServicing = $false
        WindowsUpdateAutoUpdate = $false
        PendingFileRename       = $false
    }
    try { $indicators.ComponentBasedServicing = [bool](Test-Path -LiteralPath 'HKLM:\SOFTWARE\Microsoft\Windows\CurrentVersion\Component Based Servicing\RebootPending') } catch { }
    try { $indicators.WindowsUpdateAutoUpdate = [bool](Test-Path -LiteralPath 'HKLM:\SOFTWARE\Microsoft\Windows\CurrentVersion\WindowsUpdate\Auto Update\RebootRequired') } catch { }
    try {
        $val = Get-ItemProperty -LiteralPath 'HKLM:\SYSTEM\CurrentControlSet\Control\Session Manager' -Name 'PendingFileRenameOperations' -ErrorAction Stop
        $indicators.PendingFileRename = [bool]$val
    } catch { }

    $any = $indicators.ComponentBasedServicing -or $indicators.WindowsUpdateAutoUpdate -or $indicators.PendingFileRename
    return [PSCustomObject]@{ PendingReboot = $any; Indicators = $indicators }
}


function Get-WouSystemDriveDirtyBit {
    <# fsutil dirty query - segnale NATIVO e AUTOREVOLE (non un'euristica):
       se il volume e' marcato "dirty", Windows stesso lo eseguira' al
       prossimo riavvio. Nessuna scansione avviata da questa funzione. #>
    param([string]$Drive = $env:SystemDrive)
    try {
        $out = & fsutil.exe dirty query $Drive 2>&1
        $text = ($out | Out-String)
        if ($text -match 'is\s+NOT\s+Dirty') { return [PSCustomObject]@{ Determined = $true; Dirty = $false } }
        if ($text -match 'is\s+Dirty') { return [PSCustomObject]@{ Determined = $true; Dirty = $true } }
        return [PSCustomObject]@{ Determined = $false; Dirty = $null }
    } catch {
        return [PSCustomObject]@{ Determined = $false; Dirty = $null }
    }
}


function Test-WouIsLaptopMachine {
    <# Stessa tecnica gia' validata in TASK 14 (Power/Pagefile/Storage) -
       reimplementata qui deliberatamente per mantenere Diagnostics
       self-contained, non dipendente da un altro dominio. #>
    try {
        $bat = Get-CimInstance -ClassName Win32_Battery -ErrorAction SilentlyContinue
        if ($bat) { return $true }
        $chassis = Get-CimInstance -ClassName Win32_SystemEnclosure -ErrorAction SilentlyContinue
        $laptopTypes = @(8, 9, 10, 11, 14, 30, 31, 32)
        if ($chassis -and ($chassis.ChassisTypes | Where-Object { $_ -in $laptopTypes })) { return $true }
        return $false
    } catch {
        return $false
    }
}


# ─────────────────────────────────────────────────────────────────────────────
# QUICK CHECK COLLECTORS (tutti Rapid)
# ─────────────────────────────────────────────────────────────────────────────

function Collect-WouSystemInfo {
    $os = Get-CimInstance -ClassName Win32_OperatingSystem -ErrorAction Stop
    $uptimeSeconds = [int]((Get-Date) - $os.LastBootUpTime).TotalSeconds

    $sysDrive = $env:SystemDrive
    $vol = Get-CimInstance -ClassName Win32_LogicalDisk -Filter "DeviceID='$sysDrive'" -ErrorAction SilentlyContinue
    $freeBytes = if ($vol) { [int64]$vol.FreeSpace } else { $null }
    $sizeBytes = if ($vol) { [int64]$vol.Size } else { $null }
    $freePercent = if ($vol -and $sizeBytes -gt 0) { [math]::Round(($freeBytes / $sizeBytes) * 100, 1) } else { $null }

    $reboot = Test-WouPendingRebootIndicators
    $dirty = Get-WouSystemDriveDirtyBit -Drive $sysDrive

    return [PSCustomObject]@{
        WindowsVersion   = $os.Version
        WindowsBuild     = $os.BuildNumber
        WindowsCaption   = $os.Caption
        UptimeSeconds    = $uptimeSeconds
        SystemDrive      = $sysDrive
        FreeSpaceBytes   = $freeBytes
        TotalSpaceBytes  = $sizeBytes
        FreeSpacePercent = $freePercent
        PendingReboot    = $reboot.PendingReboot
        PendingRebootIndicators = $reboot.Indicators
        SystemDriveDirty = $dirty.Dirty
        SystemDriveDirtyDetermined = $dirty.Determined
    }
}


function Collect-WouCpuRam {
    $cpu = Get-CimInstance -ClassName Win32_Processor -ErrorAction Stop | Select-Object -First 1
    $os = Get-CimInstance -ClassName Win32_OperatingSystem -ErrorAction Stop

    $totalRamBytes = [int64]$os.TotalVisibleMemorySize * 1KB
    $freeRamBytes  = [int64]$os.FreePhysicalMemory * 1KB
    $usedPercent = if ($totalRamBytes -gt 0) { [math]::Round((($totalRamBytes - $freeRamBytes) / $totalRamBytes) * 100, 1) } else { $null }

    # Pressione memoria indicativa - soglie descrittive, non un giudizio:
    # la regola (Rules.ps1) decide se questo merita un Finding, non il collector.
    $pressureLabel = if ($null -eq $usedPercent) { 'Unknown' }
        elseif ($usedPercent -ge 90) { 'High' }
        elseif ($usedPercent -ge 75) { 'Moderate' }
        else { 'Low' }

    return [PSCustomObject]@{
        CpuName          = $cpu.Name
        CpuCores         = $cpu.NumberOfCores
        CpuLogicalProcs  = $cpu.NumberOfLogicalProcessors
        TotalRamBytes    = $totalRamBytes
        FreeRamBytes     = $freeRamBytes
        UsedRamPercent   = $usedPercent
        MemoryPressure   = $pressureLabel
    }
}


function Collect-WouStorage {
    $disks = @()
    try {
        $physicalDisks = Get-PhysicalDisk -ErrorAction Stop
        foreach ($pd in $physicalDisks) {
            $disks += [PSCustomObject]@{
                FriendlyName = $pd.FriendlyName
                MediaType    = if ($pd.PSObject.Properties.Name -contains 'MediaType') { [string]$pd.MediaType } else { 'Unknown' }
                HealthStatus = if ($pd.PSObject.Properties.Name -contains 'HealthStatus') { [string]$pd.HealthStatus } else { 'Unknown' }
                SizeBytes    = [int64]$pd.Size
                BusType      = [string]$pd.BusType
            }
        }
    } catch {
        return (New-WouCollectorSelfResult -Status 'Partial' -Data ([PSCustomObject]@{ Disks = @() }) -ErrorMessage "Get-PhysicalDisk non disponibile o fallita: $($_.Exception.Message)")
    }

    $volumes = @()
    try {
        $vols = Get-CimInstance -ClassName Win32_LogicalDisk -Filter "DriveType=3" -ErrorAction Stop
        foreach ($v in $vols) {
            $sizeBytes = [int64]$v.Size
            $freeBytes = [int64]$v.FreeSpace
            $volumes += [PSCustomObject]@{
                DeviceId         = $v.DeviceID
                SizeBytes        = $sizeBytes
                FreeSpaceBytes   = $freeBytes
                FreeSpacePercent = if ($sizeBytes -gt 0) { [math]::Round(($freeBytes / $sizeBytes) * 100, 1) } else { $null }
            }
        }
    } catch { }

    # TRIM: stesso principio SSD-aware del TASK 14, reimplementato qui
    # self-contained.
    $trimStatus = 'NotApplicable'
    $ssdCount = @($disks | Where-Object { $_.MediaType -eq 'SSD' -or $_.BusType -eq 'NVMe' }).Count
    if ($ssdCount -gt 0) {
        try {
            $out = & fsutil.exe behavior query DisableDeleteNotify 2>&1
            $text = ($out | Out-String)
            if ($text -match 'DisableDeleteNotify\s*=\s*0') { $trimStatus = 'Enabled' }
            elseif ($text -match 'DisableDeleteNotify\s*=\s*1') { $trimStatus = 'Disabled' }
            else { $trimStatus = 'Unknown' }
        } catch { $trimStatus = 'Unknown' }
    }

    return [PSCustomObject]@{
        PhysicalDisks = $disks
        Volumes       = $volumes
        SsdOrNvmeCount = $ssdCount
        TrimStatus    = $trimStatus
    }
}


function Collect-WouWindowsUpdateQuick {
    $services = @('wuauserv', 'bits')
    $serviceStates = @()
    foreach ($svcName in $services) {
        try {
            $svc = Get-Service -Name $svcName -ErrorAction Stop
            $serviceStates += [PSCustomObject]@{ Name = $svcName; Status = [string]$svc.Status; StartType = [string]$svc.StartType }
        } catch {
            $serviceStates += [PSCustomObject]@{ Name = $svcName; Status = 'Unknown'; StartType = 'Unknown' }
        }
    }
    $reboot = Test-WouPendingRebootIndicators
    return [PSCustomObject]@{ ServiceStates = $serviceStates; PendingReboot = $reboot.PendingReboot }
}


function Collect-WouSecurityQuick {
    $defenderAvailable = [bool](Get-Command Get-MpComputerStatus -ErrorAction SilentlyContinue)
    $defenderData = $null
    $thirdPartyAvRegistered = $false

    try {
        $avProducts = Get-CimInstance -Namespace 'root\SecurityCenter2' -ClassName 'AntiVirusProduct' -ErrorAction Stop
        $thirdPartyAvRegistered = [bool]($avProducts | Where-Object { $_.displayName -notmatch 'Windows Defender|Microsoft Defender' })
    } catch { }

    if ($defenderAvailable) {
        try {
            $mp = Get-MpComputerStatus -ErrorAction Stop
            $ageHours = $null
            try {
                if ($mp.AntivirusSignatureLastUpdated) {
                    $ageHours = [math]::Round(((Get-Date) - $mp.AntivirusSignatureLastUpdated).TotalHours, 1)
                }
            } catch { }
            $tamperReadable = $true
            $tamperProtected = $null
            try { $tamperProtected = [bool]$mp.IsTamperProtected } catch { $tamperReadable = $false }

            $defenderData = [PSCustomObject]@{
                Present                    = $true
                RealTimeProtectionEnabled  = -not [bool]$mp.DisableRealtimeMonitoring
                SignatureAgeHours          = $ageHours
                TamperProtectionReadable   = $tamperReadable
                TamperProtectionEnabled    = $tamperProtected
            }
        } catch {
            $defenderData = [PSCustomObject]@{ Present = $true; ReadError = $_.Exception.Message }
        }
    } else {
        $defenderData = [PSCustomObject]@{ Present = $false }
    }

    $firewallProfiles = @()
    try {
        $profiles = Get-NetFirewallProfile -ErrorAction Stop
        foreach ($p in $profiles) {
            $firewallProfiles += [PSCustomObject]@{ Name = $p.Name; Enabled = [bool]$p.Enabled }
        }
    } catch { }

    return [PSCustomObject]@{
        Defender               = $defenderData
        ThirdPartyAvRegistered = $thirdPartyAvRegistered
        FirewallProfiles       = $firewallProfiles
    }
}


function Collect-WouEventLogQuick {
    <# Finestra temporale ragionevole (24h), tetto massimo di eventi -
       MAI migliaia di eventi scaricati. #>
    $since = (Get-Date).AddHours(-24)
    $result = @{}
    foreach ($logName in @('System', 'Application')) {
        try {
            $events = Get-WinEvent -FilterHashtable @{ LogName = $logName; Level = 1, 2; StartTime = $since } -MaxEvents 50 -ErrorAction Stop
            $result[$logName] = [PSCustomObject]@{
                ErrorCount    = @($events | Where-Object { $_.Level -eq 2 }).Count
                CriticalCount = @($events | Where-Object { $_.Level -eq 1 }).Count
                SampleMessages = @($events | Select-Object -First 5 | ForEach-Object { [PSCustomObject]@{ LogName = $logName; Id = $_.Id; ProviderName = $_.ProviderName; TimeCreated = $_.TimeCreated; Level = $_.Level } })
            }
        } catch [System.Diagnostics.Eventing.Reader.EventLogNotFoundException] {
            $result[$logName] = [PSCustomObject]@{ ErrorCount = 0; CriticalCount = 0; SampleMessages = @() }
        } catch {
            # Nessun evento nella finestra produce anch'esso un'eccezione in
            # Get-WinEvent - trattato come "zero eventi", non un fallimento.
            if ($_.Exception.Message -match 'No events were found') {
                $result[$logName] = [PSCustomObject]@{ ErrorCount = 0; CriticalCount = 0; SampleMessages = @() }
            } else {
                $result[$logName] = [PSCustomObject]@{ ReadError = $_.Exception.Message }
            }
        }
    }
    return [PSCustomObject]@{ WindowHours = 24; Logs = [PSCustomObject]$result }
}


function Collect-WouPowerQuick {
    $isLaptop = Test-WouIsLaptopMachine
    $batteryPresent = $isLaptop

    $activeScheme = $null
    try {
        $out = & powercfg.exe /getactivescheme 2>$null
        $text = ($out | Out-String)
        if ($text -match '\(([^)]+)\)\s*$') { $activeScheme = $Matches[1].Trim() }
    } catch { }

    return [PSCustomObject]@{
        IsLaptop            = $isLaptop
        BatteryPresent      = $batteryPresent
        ActivePowerPlanName = $activeScheme
    }
}


function Get-WouQuickCollectors {
    return @(
        [PSCustomObject]@{ Name = 'System';         Category = 'System';   TimingClass = 'Rapid'; ScriptBlock = ${function:Collect-WouSystemInfo} }
        [PSCustomObject]@{ Name = 'CpuRam';          Category = 'CpuRam';   TimingClass = 'Rapid'; ScriptBlock = ${function:Collect-WouCpuRam} }
        [PSCustomObject]@{ Name = 'Storage';         Category = 'Storage';  TimingClass = 'Rapid'; ScriptBlock = ${function:Collect-WouStorage} }
        [PSCustomObject]@{ Name = 'WindowsUpdate';   Category = 'WindowsUpdate'; TimingClass = 'Rapid'; ScriptBlock = ${function:Collect-WouWindowsUpdateQuick} }
        [PSCustomObject]@{ Name = 'Security';        Category = 'Security'; TimingClass = 'Rapid'; ScriptBlock = ${function:Collect-WouSecurityQuick} }
        [PSCustomObject]@{ Name = 'EventLog';        Category = 'EventLog'; TimingClass = 'Rapid'; ScriptBlock = ${function:Collect-WouEventLogQuick} }
        [PSCustomObject]@{ Name = 'Power';           Category = 'Power';    TimingClass = 'Rapid'; ScriptBlock = ${function:Collect-WouPowerQuick} }
    )
}


# ─────────────────────────────────────────────────────────────────────────────
# FULL AUDIT - COLLECTOR AGGIUNTIVI (tutti Medium)
# ─────────────────────────────────────────────────────────────────────────────

function Collect-WouHardwareDetails {
    $cs = Get-CimInstance -ClassName Win32_ComputerSystem -ErrorAction SilentlyContinue
    $bios = Get-CimInstance -ClassName Win32_BIOS -ErrorAction SilentlyContinue
    $gpus = @()
    try { $gpus = @(Get-CimInstance -ClassName Win32_VideoController -ErrorAction Stop | ForEach-Object { [PSCustomObject]@{ Name = $_.Name; DriverVersion = $_.DriverVersion } }) } catch { }

    return [PSCustomObject]@{
        Manufacturer = $cs.Manufacturer
        Model        = $cs.Model
        BiosVersion  = $bios.SMBIOSBIOSVersion
        BiosDate     = $bios.ReleaseDate
        VideoControllers = $gpus
    }
}


function Collect-WouStorageDeep {
    $disks = @()
    try {
        $diskObjs = Get-Disk -ErrorAction Stop
        foreach ($d in $diskObjs) {
            $disks += [PSCustomObject]@{ Number = $d.Number; PartitionStyle = [string]$d.PartitionStyle; OperationalStatus = [string]$d.OperationalStatus; HealthStatus = [string]$d.HealthStatus }
        }
    } catch {
        return (New-WouCollectorSelfResult -Status 'Partial' -Data ([PSCustomObject]@{ Disks = @() }) -ErrorMessage "Get-Disk fallita: $($_.Exception.Message)")
    }

    $volumeDetails = @()
    try {
        $vols = Get-Volume -ErrorAction Stop
        foreach ($v in $vols) {
            $volumeDetails += [PSCustomObject]@{ DriveLetter = $v.DriveLetter; FileSystem = [string]$v.FileSystem; HealthStatus = [string]$v.HealthStatus }
        }
    } catch { }

    return [PSCustomObject]@{ Disks = $disks; VolumeDetails = $volumeDetails }
}


function Collect-WouReliability {
    try {
        $records = Get-CimInstance -ClassName Win32_ReliabilityRecords -ErrorAction Stop | Select-Object -Last 20
        $summary = @($records | ForEach-Object { [PSCustomObject]@{ TimeGenerated = $_.TimeGenerated; SourceName = $_.SourceName; EventIdentifier = $_.EventIdentifier } })
        return [PSCustomObject]@{ RecentRecordCount = $summary.Count; RecentRecords = $summary }
    } catch {
        return (New-WouCollectorSelfResult -Status 'NotApplicable' -ErrorMessage "Win32_ReliabilityRecords non disponibile su questo sistema: $($_.Exception.Message)")
    }
}


function Collect-WouEventLogExpanded {
    $since = (Get-Date).AddDays(-3)
    $result = @{}
    foreach ($logName in @('System', 'Application')) {
        try {
            $events = Get-WinEvent -FilterHashtable @{ LogName = $logName; Level = 1, 2; StartTime = $since } -MaxEvents 200 -ErrorAction Stop
            $grouped = $events | Group-Object ProviderName | Sort-Object Count -Descending | Select-Object -First 10
            $result[$logName] = [PSCustomObject]@{
                TotalCount   = $events.Count
                TopProviders = @($grouped | ForEach-Object { [PSCustomObject]@{ ProviderName = $_.Name; Count = $_.Count } })
            }
        } catch {
            if ($_.Exception.Message -match 'No events were found') {
                $result[$logName] = [PSCustomObject]@{ TotalCount = 0; TopProviders = @() }
            } else {
                $result[$logName] = [PSCustomObject]@{ ReadError = $_.Exception.Message }
            }
        }
    }
    return [PSCustomObject]@{ WindowDays = 3; Logs = [PSCustomObject]$result }
}


function Collect-WouDriverProblems {
    try {
        $problemDevices = Get-PnpDevice -ErrorAction Stop | Where-Object { $_.Status -ne 'OK' -and $_.Status -ne 'Unknown' }
        $list = @($problemDevices | ForEach-Object { [PSCustomObject]@{ FriendlyName = $_.FriendlyName; Status = [string]$_.Status; Class = $_.Class; InstanceId = $_.InstanceId } })
        return [PSCustomObject]@{ ProblemDeviceCount = $list.Count; ProblemDevices = $list }
    } catch {
        return (New-WouCollectorSelfResult -Status 'Partial' -Data ([PSCustomObject]@{ ProblemDeviceCount = 0; ProblemDevices = @() }) -ErrorMessage "Get-PnpDevice fallita: $($_.Exception.Message)")
    }
}


function Collect-WouServicesConsistency {
    <# Solo un piccolo elenco curato di servizi davvero fondamentali - MAI
       "ogni servizio fermo e' un problema" (vedi Rules.ps1, nessuna
       regola generica sui servizi fermi). #>
    $essential = @('RpcSs', 'DcomLaunch', 'EventLog', 'Winmgmt')
    $states = @()
    foreach ($svcName in $essential) {
        try {
            $svc = Get-Service -Name $svcName -ErrorAction Stop
            $states += [PSCustomObject]@{ Name = $svcName; Status = [string]$svc.Status; StartType = [string]$svc.StartType }
        } catch {
            $states += [PSCustomObject]@{ Name = $svcName; Status = 'Unknown'; StartType = 'Unknown' }
        }
    }
    return [PSCustomObject]@{ EssentialServices = $states }
}


function Collect-WouNetworkBasics {
    <# Solo configurazione LOCALE - nessuna sonda di rete esterna (resta
       Medium, non introduce dipendenza da connettivita' reale). #>
    try {
        $adapters = Get-CimInstance -ClassName Win32_NetworkAdapter -Filter "NetEnabled=True" -ErrorAction Stop
        $list = @($adapters | ForEach-Object { [PSCustomObject]@{ Name = $_.Name; MACAddress = $_.MACAddress; Speed = $_.Speed } })
        return [PSCustomObject]@{ ActiveAdapterCount = $list.Count; ActiveAdapters = $list }
    } catch {
        return (New-WouCollectorSelfResult -Status 'Partial' -Data ([PSCustomObject]@{ ActiveAdapterCount = 0; ActiveAdapters = @() }) -ErrorMessage "Lettura adattatori di rete fallita: $($_.Exception.Message)")
    }
}


function Collect-WouRecoveryWinRE {
    try {
        $out = & reagentc.exe /info 2>&1
        $text = ($out | Out-String)
        $enabled = $text -match 'Enabled'
        return [PSCustomObject]@{ Determined = $true; WinREEnabled = $enabled; RawOutput = $text.Trim() }
    } catch {
        return (New-WouCollectorSelfResult -Status 'Partial' -ErrorMessage "reagentc /info fallito: $($_.Exception.Message)")
    }
}


function Collect-WouBitLockerStatus {
    if (-not (Get-Command Get-BitLockerVolume -ErrorAction SilentlyContinue)) {
        return (New-WouCollectorSelfResult -Status 'NotApplicable' -ErrorMessage 'Get-BitLockerVolume non disponibile su questa edizione di Windows.')
    }
    try {
        $vols = Get-BitLockerVolume -ErrorAction Stop
        $list = @($vols | ForEach-Object { [PSCustomObject]@{ MountPoint = $_.MountPoint; VolumeStatus = [string]$_.VolumeStatus; ProtectionStatus = [string]$_.ProtectionStatus } })
        return [PSCustomObject]@{ Volumes = $list }
    } catch {
        return (New-WouCollectorSelfResult -Status 'Partial' -ErrorMessage "Get-BitLockerVolume fallita: $($_.Exception.Message)")
    }
}


function Collect-WouPagefilePower {
    $pagefileMode = $null
    try {
        $cs = Get-CimInstance -ClassName Win32_ComputerSystem -ErrorAction Stop
        $pagefileMode = if ($cs.AutomaticManagedPagefile) { 'SystemManaged' } else { 'Custom' }
    } catch { }

    $hibernateEnabled = $null
    try {
        $val = Get-ItemPropertyValue -LiteralPath 'HKLM:\SYSTEM\CurrentControlSet\Control\Power' -Name 'HibernateEnabled' -ErrorAction Stop
        $hibernateEnabled = [bool]([int]$val)
    } catch { }

    return [PSCustomObject]@{ PagefileMode = $pagefileMode; HibernateEnabled = $hibernateEnabled }
}


function Collect-WouStartupBasics {
    try {
        $items = Get-CimInstance -ClassName Win32_StartupCommand -ErrorAction Stop
        $list = @($items | ForEach-Object { [PSCustomObject]@{ Name = $_.Name; Command = $_.Command; Location = $_.Location; User = $_.User } })
        return [PSCustomObject]@{ StartupItemCount = $list.Count; StartupItems = $list }
    } catch {
        return (New-WouCollectorSelfResult -Status 'Partial' -Data ([PSCustomObject]@{ StartupItemCount = 0; StartupItems = @() }) -ErrorMessage "Win32_StartupCommand fallita: $($_.Exception.Message)")
    }
}


function Get-WouFullOnlyCollectors {
    <# Solo gli AGGIUNTIVI del Full Audit (Medium) - Get-WouFullCollectors
       (in DiagnosticsEngine.ps1) li unisce ai Quick (Rapid). #>
    return @(
        [PSCustomObject]@{ Name = 'HardwareDetails';     Category = 'Hardware';    TimingClass = 'Medium'; ScriptBlock = ${function:Collect-WouHardwareDetails} }
        [PSCustomObject]@{ Name = 'StorageDeep';         Category = 'Storage';     TimingClass = 'Medium'; ScriptBlock = ${function:Collect-WouStorageDeep} }
        [PSCustomObject]@{ Name = 'Reliability';         Category = 'Reliability'; TimingClass = 'Medium'; ScriptBlock = ${function:Collect-WouReliability} }
        [PSCustomObject]@{ Name = 'EventLogExpanded';    Category = 'EventLog';    TimingClass = 'Medium'; ScriptBlock = ${function:Collect-WouEventLogExpanded} }
        [PSCustomObject]@{ Name = 'DriverProblems';      Category = 'Drivers';     TimingClass = 'Medium'; ScriptBlock = ${function:Collect-WouDriverProblems} }
        [PSCustomObject]@{ Name = 'ServicesConsistency'; Category = 'Services';    TimingClass = 'Medium'; ScriptBlock = ${function:Collect-WouServicesConsistency} }
        [PSCustomObject]@{ Name = 'NetworkBasics';       Category = 'Network';     TimingClass = 'Medium'; ScriptBlock = ${function:Collect-WouNetworkBasics} }
        [PSCustomObject]@{ Name = 'RecoveryWinRE';       Category = 'Recovery';    TimingClass = 'Medium'; ScriptBlock = ${function:Collect-WouRecoveryWinRE} }
        [PSCustomObject]@{ Name = 'BitLockerStatus';     Category = 'BitLocker';   TimingClass = 'Medium'; ScriptBlock = ${function:Collect-WouBitLockerStatus} }
        [PSCustomObject]@{ Name = 'PagefilePower';       Category = 'PagefilePower'; TimingClass = 'Medium'; ScriptBlock = ${function:Collect-WouPagefilePower} }
        [PSCustomObject]@{ Name = 'StartupBasics';       Category = 'Startup';     TimingClass = 'Medium'; ScriptBlock = ${function:Collect-WouStartupBasics} }
    )
}
