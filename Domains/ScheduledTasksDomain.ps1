#Requires -Version 5.1
<#
  WinOpt Unificata - Domains\ScheduledTasksDomain.ps1
  TASK 3.4.0 - Dominio Task Pianificati di telemetria pesanti (reversibile).

  Disabilita (MAI cancella: Disable-ScheduledTask / Enable-ScheduledTask)
  solo i 4 task pianificati Microsoft notoriamente responsabili di picchi
  CPU/disco in idle e consumo batteria su portatili/PC datati, che continuano
  a girare anche quando il servizio DiagTrack e' disabilitato:
    - \Microsoft\Windows\Application Experience\Microsoft Compatibility Appraiser
    - \Microsoft\Windows\Customer Experience Improvement Program\Consolidator
    - \Microsoft\Windows\Customer Experience Improvement Program\UsbCeip
    - \Microsoft\Windows\DiskDiagnostic\Microsoft-Windows-DiskDiagnosticDataCollector

  Se un task non esiste sulla macchina/build corrente: NotApplicable
  (stessa semantica di ServicesDomain/OneDriveDomain - nessun errore
  inventato, nessuna creazione di task in fase di restore).
#>

Set-StrictMode -Version Latest

. (Join-Path $PSScriptRoot 'WindowsBaselineDomain.ps1')

$Script:WOU_SCHEDTASKS_DOMAIN_NAME = 'WinOpt.ScheduledTasks'
$Script:WOU_SCHEDTASKS_PROFILES    = @('PERFORMANCE', 'BALANCED', 'AGGRESSIVE')


function Get-WouScheduledTasksRawTable {
    return @(
        [PSCustomObject]@{
            Name = 'Task.CompatAppraiser'
            TaskPath = '\Microsoft\Windows\Application Experience\'
            TaskName = 'Microsoft Compatibility Appraiser'
            Perf = $false; Bal = $false; Agg = $false
            Note = 'CompatTelRunner.exe: causa frequente di picchi CPU/disco in background e consumo batteria'
        }
        [PSCustomObject]@{
            Name = 'Task.CeipConsolidator'
            TaskPath = '\Microsoft\Windows\Customer Experience Improvement Program\'
            TaskName = 'Consolidator'
            Perf = $false; Bal = $false; Agg = $false
            Note = 'Invio dati Customer Experience Improvement Program'
        }
        [PSCustomObject]@{
            Name = 'Task.CeipUsbCeip'
            TaskPath = '\Microsoft\Windows\Customer Experience Improvement Program\'
            TaskName = 'UsbCeip'
            Perf = $false; Bal = $false; Agg = $false
            Note = 'Telemetria dispositivi USB CEIP'
        }
        [PSCustomObject]@{
            Name = 'Task.DiskDiagnosticCollector'
            TaskPath = '\Microsoft\Windows\DiskDiagnostic\'
            TaskName = 'Microsoft-Windows-DiskDiagnosticDataCollector'
            Perf = $false; Bal = $false; Agg = $false
            Note = 'Raccolta dati diagnostici disco Microsoft'
        }
    )
}


function Get-WouScheduledTasksPropertyNames {
    return @((Get-WouScheduledTasksRawTable).Name)
}


function Get-WouScheduledTasksDesiredStateSchema {
    $rows = Get-WouScheduledTasksRawTable
    $schema = @{}
    foreach ($row in $rows) {
        $perProfile = @{}
        foreach ($profileName in $Script:WOU_SCHEDTASKS_PROFILES) {
            $shortField = switch ($profileName) {
                'PERFORMANCE' { 'Perf' }
                'BALANCED'    { 'Bal' }
                'AGGRESSIVE'  { 'Agg' }
            }
            $val = $row.$shortField
            if ($null -eq $val) {
                $perProfile[$profileName] = @{ ManagementState = 'Unmanaged' }
            } else {
                $perProfile[$profileName] = @{
                    ManagementState = 'Managed'
                    Value           = [bool]$val
                    ComparisonType  = 'Boolean'
                }
            }
        }
        $schema[$row.Name] = $perProfile
    }
    return $schema
}


function Get-WouScheduledTaskStateRaw {
    <# Ritorna { Status='Found'|'NotApplicable'|'ReadError'; Enabled=$bool|$null; ErrorMessage } #>
    param(
        [Parameter(Mandatory = $true)][string]$TaskPath,
        [Parameter(Mandatory = $true)][string]$TaskName
    )

    if (-not (Get-Command -Name 'Get-ScheduledTask' -ErrorAction SilentlyContinue)) {
        return [PSCustomObject]@{ Status = 'NotApplicable'; Enabled = $null; ErrorMessage = 'Get-ScheduledTask non disponibile su questo sistema.' }
    }

    try {
        $task = Get-ScheduledTask -TaskPath $TaskPath -TaskName $TaskName -ErrorAction Stop
        if ($null -eq $task) {
            return [PSCustomObject]@{ Status = 'NotApplicable'; Enabled = $null; ErrorMessage = "Task '$TaskPath$TaskName' non presente." }
        }
        $enabled = ($task.State.ToString() -ne 'Disabled')
        return [PSCustomObject]@{ Status = 'Found'; Enabled = $enabled; ErrorMessage = $null }
    } catch {
        $msg = $_.Exception.Message
        if ($msg -match 'No MSFT_ScheduledTask|Nessun oggetto MSFT_ScheduledTask|corrispondente trovato|not found|non trovato|Impossibile trovare|ObjectNotFound') {
            return [PSCustomObject]@{ Status = 'NotApplicable'; Enabled = $null; ErrorMessage = "Task '$TaskPath$TaskName' non presente su questa macchina." }
        }
        return [PSCustomObject]@{ Status = 'ReadError'; Enabled = $null; ErrorMessage = $msg }
    }
}


function Set-WouScheduledTaskEnabledState {
    param(
        [Parameter(Mandatory = $true)][string]$TaskPath,
        [Parameter(Mandatory = $true)][string]$TaskName,
        [Parameter(Mandatory = $true)][bool]$Enabled
    )

    if ($Enabled) {
        Enable-ScheduledTask -TaskPath $TaskPath -TaskName $TaskName -ErrorAction Stop | Out-Null
    } else {
        Disable-ScheduledTask -TaskPath $TaskPath -TaskName $TaskName -ErrorAction Stop | Out-Null
    }
}


function New-WouScheduledTasksDomainAccessors {
    $rows = Get-WouScheduledTasksRawTable
    $byName = @{}
    foreach ($r in $rows) { $byName[$r.Name] = $r }

    $captureReader = {
        $result = @{}
        foreach ($row in $rows) {
            $st = Get-WouScheduledTaskStateRaw -TaskPath $row.TaskPath -TaskName $row.TaskName
            if ($st.Status -eq 'Found') {
                $result[$row.Name] = [bool]$st.Enabled
            } else {
                $result[$row.Name] = New-WouNotPresentMarker
            }
        }
        return $result
    }.GetNewClosure()

    $structuredReader = {
        param($PropertyName)
        if (-not $byName.ContainsKey($PropertyName)) {
            return [PSCustomObject]@{ Status = 'ReadError'; Value = $null; ErrorMessage = "Proprieta' non nel manifest ScheduledTasks: $PropertyName" }
        }
        $row = $byName[$PropertyName]
        $st = Get-WouScheduledTaskStateRaw -TaskPath $row.TaskPath -TaskName $row.TaskName
        switch ($st.Status) {
            'Found'         { return [PSCustomObject]@{ Status = 'Found'; Value = [bool]$st.Enabled } }
            'NotApplicable' { return [PSCustomObject]@{ Status = 'NotApplicable'; Value = $null; ErrorMessage = $st.ErrorMessage } }
            default         { return [PSCustomObject]@{ Status = 'ReadError'; Value = $null; ErrorMessage = $st.ErrorMessage } }
        }
    }.GetNewClosure()

    $bareReader = {
        param($PropertyName)
        if (-not $byName.ContainsKey($PropertyName)) { throw "Proprieta' non nel manifest ScheduledTasks: $PropertyName" }
        $row = $byName[$PropertyName]
        $st = Get-WouScheduledTaskStateRaw -TaskPath $row.TaskPath -TaskName $row.TaskName
        if ($st.Status -eq 'Found') { return [bool]$st.Enabled }
        return (New-WouNotPresentMarker)
    }.GetNewClosure()

    $writer = {
        param($PropertyName, $Value)
        if (-not $byName.ContainsKey($PropertyName)) { throw "Proprieta' non nel manifest ScheduledTasks: $PropertyName" }
        if (Test-WouIsNotPresent -Value $Value) {
            # MAI registrare un task che non esisteva prima - no-op sicuro.
            return
        }
        $row = $byName[$PropertyName]
        Set-WouScheduledTaskEnabledState -TaskPath $row.TaskPath -TaskName $row.TaskName -Enabled ([bool]$Value)
    }.GetNewClosure()

    return [PSCustomObject]@{
        CaptureReader    = $captureReader
        StructuredReader = $structuredReader
        BareReader       = $bareReader
        Writer           = $writer
    }
}
