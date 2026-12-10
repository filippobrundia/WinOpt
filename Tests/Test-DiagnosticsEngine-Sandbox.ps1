#Requires -Version 5.1
<#
  WinOpt Unificata - Tests\Test-DiagnosticsEngine-Sandbox.ps1
  TASK 18 - Sandbox: mocka SOLO i boundary Windows (le funzioni
  Collect-Wou* che chiamano CIM/DISM/registro), lasciando l'intera
  pipeline reale (Invoke-WouDiagnostics -> Invoke-WouDiagnosticsRules ->
  Get-WouRecommendationsForFindings -> Build-WouDiagnosticsSummary)
  effettivamente eseguita, invariata. Nessuna scrittura, in nessun
  scenario - Diagnostics e' read-only per costruzione.

  Tecnica di override: SEMPRE "Set-Item -Path Function:X -Value {...}"
  SENZA GetNewClosure() quando lo scriptblock non cattura variabili
  locali del test (solo $Script:, gia' visibile, o valori letterali) -
  bug reale gia' trovato e corretto nel TASK 17 (GetNewClosure() congela
  anche le chiamate ad altre funzioni fatte dallo scriptblock, non solo
  le variabili catturate). Ogni test ri-carica DiagnosticsEngine.ps1
  all'inizio (garanzia di indipendenza fra test).
#>

Set-StrictMode -Version Latest
$ErrorActionPreference = 'Stop'

. (Join-Path $PSScriptRoot '..\Diagnostics\DiagnosticsEngine.ps1')

$Script:TestsRun    = 0
$Script:TestsPassed = 0
$Script:TestsFailed = 0
$Script:FailedNames = @()

function Assert-True {
    param([bool]$Condition, [string]$Message)
    if (-not $Condition) { throw "ASSERT FALSE: $Message" }
}

function Assert-Equal {
    param($Expected, $Actual, [string]$Message)
    if ($Expected -ne $Actual) {
        throw "ASSERT EQUAL FAILED: $Message (atteso='$Expected' effettivo='$Actual')"
    }
}

function Invoke-Test {
    param([string]$Name, [scriptblock]$Body)
    $Script:TestsRun++
    Write-Host ("[TEST] {0}" -f $Name) -ForegroundColor Cyan
    try {
        . (Join-Path $PSScriptRoot '..\Diagnostics\DiagnosticsEngine.ps1')
        & $Body
        $Script:TestsPassed++
        Write-Host ("  PASS") -ForegroundColor Green
    } catch {
        $Script:TestsFailed++
        $Script:FailedNames += $Name
        Write-Host ("  FAIL: {0}" -f $_.Exception.Message) -ForegroundColor Red
    }
}

function Set-WouHealthyMachineMocks {
    <# Mocka tutti e 7 i collector Quick con dati di una macchina "sana",
       cosi' che Invoke-WouDiagnostics -Mode Quick esegua la pipeline
       reale (Rules/Recommendations/Summary) su dati controllati. #>
    Set-Item -Path Function:Collect-WouSystemInfo -Value {
        return [PSCustomObject]@{
            WindowsVersion = '10.0.26100'; WindowsBuild = '26100'; WindowsCaption = 'Windows 11 Pro'
            UptimeSeconds = 3600; SystemDrive = 'C:'; FreeSpaceBytes = 200GB; TotalSpaceBytes = 500GB; FreeSpacePercent = 40
            PendingReboot = $false; PendingRebootIndicators = [PSCustomObject]@{ ComponentBasedServicing = $false; WindowsUpdateAutoUpdate = $false; PendingFileRename = $false }
            SystemDriveDirty = $false; SystemDriveDirtyDetermined = $true
        }
    }
    Set-Item -Path Function:Collect-WouCpuRam -Value {
        return [PSCustomObject]@{ CpuName = 'Test CPU'; CpuCores = 8; CpuLogicalProcs = 16; TotalRamBytes = 32GB; FreeRamBytes = 20GB; UsedRamPercent = 37.5; MemoryPressure = 'Low' }
    }
    Set-Item -Path Function:Collect-WouStorage -Value {
        return [PSCustomObject]@{
            PhysicalDisks = @([PSCustomObject]@{ FriendlyName = 'NVMe Disk'; MediaType = 'SSD'; HealthStatus = 'Healthy'; SizeBytes = 500GB; BusType = 'NVMe' })
            Volumes = @([PSCustomObject]@{ DeviceId = 'C:'; SizeBytes = 500GB; FreeSpaceBytes = 200GB; FreeSpacePercent = 40 })
            SsdOrNvmeCount = 1; TrimStatus = 'Enabled'
        }
    }
    Set-Item -Path Function:Collect-WouWindowsUpdateQuick -Value {
        return [PSCustomObject]@{ ServiceStates = @([PSCustomObject]@{ Name = 'wuauserv'; Status = 'Running'; StartType = 'Manual' }); PendingReboot = $false }
    }
    Set-Item -Path Function:Collect-WouSecurityQuick -Value {
        return [PSCustomObject]@{
            Defender = [PSCustomObject]@{ Present = $true; RealTimeProtectionEnabled = $true; SignatureAgeHours = 4; TamperProtectionReadable = $true; TamperProtectionEnabled = $true }
            ThirdPartyAvRegistered = $false
            FirewallProfiles = @([PSCustomObject]@{ Name = 'Domain'; Enabled = $true }, [PSCustomObject]@{ Name = 'Private'; Enabled = $true }, [PSCustomObject]@{ Name = 'Public'; Enabled = $true })
        }
    }
    Set-Item -Path Function:Collect-WouEventLogQuick -Value {
        return [PSCustomObject]@{ WindowHours = 24; Logs = [PSCustomObject]@{ System = [PSCustomObject]@{ ErrorCount = 1; CriticalCount = 0; SampleMessages = @() }; Application = [PSCustomObject]@{ ErrorCount = 0; CriticalCount = 0; SampleMessages = @() } } }
    }
    Set-Item -Path Function:Collect-WouPowerQuick -Value {
        return [PSCustomObject]@{ IsLaptop = $false; BatteryPresent = $false; ActivePowerPlanName = 'Bilanciato' }
    }
}

# ═════════════════════════════════════════════════════════════════════════════
# T01 - Macchina sana: nessun Finding, Summary tutto OK
# ═════════════════════════════════════════════════════════════════════════════
Invoke-Test "T01 - macchina sana: pipeline reale eseguita end-to-end, zero Finding, tutte le categorie OK" {
    Set-WouHealthyMachineMocks
    $result = Invoke-WouDiagnostics -Mode Quick

    Assert-Equal 7 $result.Collectors.Count "7 collector Quick"
    foreach ($cr in $result.Collectors) { Assert-Equal 'Success' $cr.Status "'$($cr.Name)' deve essere Success su una macchina sana mockata" }
    Assert-Equal 0 $result.Findings.Count "una macchina sana non deve produrre alcun Finding"
    Assert-Equal 0 $result.Recommendations.Count "senza Finding, nessuna Recommendation"
    foreach ($cat in $result.Summary.CategoryStatus) { Assert-Equal 'OK' $cat.Status "categoria '$($cat.Category)' deve essere OK" }
}

# ═════════════════════════════════════════════════════════════════════════════
# T02 - Low disk space
# ═════════════════════════════════════════════════════════════════════════════
Invoke-Test "T02 - low disk space: il Finding e la Recommendation attraversano l'intera pipeline reale" {
    Set-WouHealthyMachineMocks
    Set-Item -Path Function:Collect-WouSystemInfo -Value {
        return [PSCustomObject]@{
            WindowsVersion = '10.0.26100'; WindowsBuild = '26100'; WindowsCaption = 'Windows 11 Pro'
            UptimeSeconds = 3600; SystemDrive = 'C:'; FreeSpaceBytes = 10GB; TotalSpaceBytes = 500GB; FreeSpacePercent = 2
            PendingReboot = $false; PendingRebootIndicators = [PSCustomObject]@{ ComponentBasedServicing = $false; WindowsUpdateAutoUpdate = $false; PendingFileRename = $false }
            SystemDriveDirty = $false; SystemDriveDirtyDetermined = $true
        }
    }

    $result = Invoke-WouDiagnostics -Mode Quick
    $finding = $result.Findings | Where-Object { $_.Id -eq 'LowDiskSpace' }
    Assert-True ($null -ne $finding) "deve comparire il Finding LowDiskSpace"
    Assert-Equal 'Critical' $finding.Severity "2% liberi deve essere Critical"

    $rec = $result.Recommendations | Where-Object { $_.Id -eq 'ReviewStorageUsage' }
    Assert-True ($null -ne $rec) "deve comparire la Recommendation ReviewStorageUsage"

    $storageCat = $result.Summary.CategoryStatus | Where-Object { $_.Category -eq 'Storage' }
    Assert-Equal 'Critical' $storageCat.Status "la categoria Storage nella sintesi deve riflettere Critical"
}

# ═════════════════════════════════════════════════════════════════════════════
# T03 - Pending reboot
# ═════════════════════════════════════════════════════════════════════════════
Invoke-Test "T03 - pending reboot: Finding e Recommendation di tipo Reboot generati correttamente" {
    Set-WouHealthyMachineMocks
    Set-Item -Path Function:Collect-WouSystemInfo -Value {
        return [PSCustomObject]@{
            WindowsVersion = '10.0.26100'; WindowsBuild = '26100'; WindowsCaption = 'Windows 11 Pro'
            UptimeSeconds = 3600; SystemDrive = 'C:'; FreeSpaceBytes = 200GB; TotalSpaceBytes = 500GB; FreeSpacePercent = 40
            PendingReboot = $true; PendingRebootIndicators = [PSCustomObject]@{ ComponentBasedServicing = $true; WindowsUpdateAutoUpdate = $false; PendingFileRename = $false }
            SystemDriveDirty = $false; SystemDriveDirtyDetermined = $true
        }
    }

    $result = Invoke-WouDiagnostics -Mode Quick
    $finding = $result.Findings | Where-Object { $_.Id -eq 'PendingReboot' }
    Assert-True ($null -ne $finding) "deve comparire il Finding PendingReboot"
    Assert-Equal 'Warning' $finding.Severity "riavvio in sospeso deve essere Warning"

    $rec = $result.Recommendations | Where-Object { $_.Id -eq 'ReviewPendingReboot' }
    Assert-True ($null -ne $rec) "deve comparire la Recommendation ReviewPendingReboot"
    Assert-Equal 'Reboot' $rec.TimingClass "la Recommendation di riavvio deve avere TimingClass=Reboot"
}

# ═════════════════════════════════════════════════════════════════════════════
# T04 - Disk health warning
# ═════════════════════════════════════════════════════════════════════════════
Invoke-Test "T04 - disk health warning: attraversa l'intera pipeline fino alla sintesi" {
    Set-WouHealthyMachineMocks
    Set-Item -Path Function:Collect-WouStorage -Value {
        return [PSCustomObject]@{
            PhysicalDisks = @([PSCustomObject]@{ FriendlyName = 'Old HDD'; MediaType = 'HDD'; HealthStatus = 'Warning'; SizeBytes = 1TB; BusType = 'SATA' })
            Volumes = @(); SsdOrNvmeCount = 0; TrimStatus = 'NotApplicable'
        }
    }

    $result = Invoke-WouDiagnostics -Mode Quick
    $finding = $result.Findings | Where-Object { $_.Id -eq 'DiskHealthWarning' }
    Assert-True ($null -ne $finding) "deve comparire il Finding DiskHealthWarning"
    Assert-Equal 'Warning' $finding.Severity "HealthStatus=Warning deve produrre Severity=Warning"
    Assert-Equal 'Medium' $finding.Confidence "salute disco indiretta: Confidence Medium, non High"
}

# ═════════════════════════════════════════════════════════════════════════════
# T05 - Collector failure (isolamento reale, non simulato solo a parole)
# ═════════════════════════════════════════════════════════════════════════════
Invoke-Test "T05 - un collector che lancia un'eccezione reale non impedisce agli altri di produrre Finding regolarmente" {
    Set-WouHealthyMachineMocks
    Set-Item -Path Function:Collect-WouSecurityQuick -Value { throw "guasto simulato nel collector Security" }
    # Storage in low-space per avere comunque un Finding da un ALTRO collector.
    Set-Item -Path Function:Collect-WouSystemInfo -Value {
        return [PSCustomObject]@{
            WindowsVersion = '10.0.26100'; WindowsBuild = '26100'; WindowsCaption = 'Windows 11 Pro'
            UptimeSeconds = 3600; SystemDrive = 'C:'; FreeSpaceBytes = 10GB; TotalSpaceBytes = 500GB; FreeSpacePercent = 2
            PendingReboot = $false; PendingRebootIndicators = [PSCustomObject]@{ ComponentBasedServicing = $false; WindowsUpdateAutoUpdate = $false; PendingFileRename = $false }
            SystemDriveDirty = $false; SystemDriveDirtyDetermined = $true
        }
    }

    $result = Invoke-WouDiagnostics -Mode Quick
    Assert-Equal 7 $result.Collectors.Count "tutti e 7 i collector devono produrre un risultato, incluso quello guasto"

    $securityResult = $result.Collectors | Where-Object { $_.Name -eq 'Security' }
    Assert-Equal 'Failed' $securityResult.Status "il collector guasto deve essere Failed"
    Assert-True (-not [string]::IsNullOrWhiteSpace($securityResult.ErrorMessage)) "deve riportare l'errore reale"

    # Gli altri collector, e le regole che dipendono da loro, devono
    # funzionare regolarmente nonostante il guasto altrove.
    $diskFinding = $result.Findings | Where-Object { $_.Id -eq 'LowDiskSpace' }
    Assert-True ($null -ne $diskFinding) "il Finding di un altro collector (Storage/System) deve comunque comparire"
}

# ═════════════════════════════════════════════════════════════════════════════
# T06 - Raccomandazione SFC/DISM/CHKDSK (scenario combinato)
# ═════════════════════════════════════════════════════════════════════════════
Invoke-Test "T06 - scenario con bit dirty + eventi Servicing/CSI produce le 3 Recommendation pesanti, mai eseguite" {
    Set-WouHealthyMachineMocks
    Set-Item -Path Function:Collect-WouSystemInfo -Value {
        return [PSCustomObject]@{
            WindowsVersion = '10.0.26100'; WindowsBuild = '26100'; WindowsCaption = 'Windows 11 Pro'
            UptimeSeconds = 3600; SystemDrive = 'C:'; FreeSpaceBytes = 200GB; TotalSpaceBytes = 500GB; FreeSpacePercent = 40
            PendingReboot = $false; PendingRebootIndicators = [PSCustomObject]@{ ComponentBasedServicing = $false; WindowsUpdateAutoUpdate = $false; PendingFileRename = $false }
            SystemDriveDirty = $true; SystemDriveDirtyDetermined = $true
        }
    }
    Set-Item -Path Function:Collect-WouEventLogExpanded -Value {
        return [PSCustomObject]@{
            WindowDays = 3
            Logs = [PSCustomObject]@{
                System = [PSCustomObject]@{ TotalCount = 20; TopProviders = @([PSCustomObject]@{ ProviderName = 'Microsoft-Windows-Servicing'; Count = 8 }, [PSCustomObject]@{ ProviderName = 'Microsoft-Windows-CSI'; Count = 5 }) }
                Application = [PSCustomObject]@{ TotalCount = 0; TopProviders = @() }
            }
        }
    }

    $collectorDefs = @((Get-WouQuickCollectors) + @([PSCustomObject]@{ Name = 'EventLogExpanded'; Category = 'EventLog'; TimingClass = 'Medium'; ScriptBlock = ${function:Collect-WouEventLogExpanded} }))
    $collectorResults = @($collectorDefs | ForEach-Object { Invoke-WouCollector -CollectorDef $_ })
    $findings = @(Invoke-WouDiagnosticsRules -CollectorResults $collectorResults)
    $recommendations = @(Get-WouRecommendationsForFindings -Findings $findings)

    $chkdskFinding = $findings | Where-Object { $_.Id -eq 'FilesystemErrorsDetected' }
    Assert-True ($null -ne $chkdskFinding) "il bit dirty deve produrre FilesystemErrorsDetected"
    Assert-Equal 'RunChkdskScan' $chkdskFinding.RecommendationId "deve puntare a RunChkdskScan"

    $dismFinding = $findings | Where-Object { $_.Id -eq 'ComponentStoreSuspicious' }
    Assert-True ($null -ne $dismFinding) "gli eventi Servicing devono produrre ComponentStoreSuspicious"

    $sfcFinding = $findings | Where-Object { $_.Id -eq 'SystemFilesSuspicious' }
    Assert-True ($null -ne $sfcFinding) "gli eventi CSI devono produrre SystemFilesSuspicious"

    $recIds = @($recommendations | ForEach-Object { $_.Id })
    Assert-True ($recIds -contains 'RunChkdskScan') "la Recommendation RunChkdskScan deve comparire"
    Assert-True ($recIds -contains 'RunDismScanHealth') "la Recommendation RunDismScanHealth deve comparire"
    Assert-True ($recIds -contains 'RunSfcScan') "la Recommendation RunSfcScan deve comparire"

    # Diagnostics non esegue MAI queste azioni - verifica strutturale: nessuna
    # Recommendation ha eseguito nulla, sono solo dati.
    foreach ($rec in $recommendations) {
        $fieldNames = @($rec.PSObject.Properties | ForEach-Object { $_.Name })
        Assert-True ($fieldNames -notcontains 'Executed') "una Recommendation non deve mai avere un campo che implichi esecuzione avvenuta"
    }
}

Write-Host ""
Write-Host "════════════════════════════════════════════════════" -ForegroundColor White
Write-Host ("Totale: {0}   PASS: {1}   FAIL: {2}" -f $Script:TestsRun, $Script:TestsPassed, $Script:TestsFailed) -ForegroundColor White
if ($Script:TestsFailed -gt 0) {
    Write-Host ("Test falliti: {0}" -f ($Script:FailedNames -join ', ')) -ForegroundColor Red
    exit 1
} else {
    Write-Host "TUTTI I TEST SUPERATI" -ForegroundColor Green
    exit 0
}
