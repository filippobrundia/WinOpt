#Requires -Version 5.1
<#
  WinOpt Unificata - Diagnostics\Rules.ps1
  TASK 18 - Diagnostics Engine: EVALUATE RULES -> FINDINGS (fase 3 della
  pipeline).

  ═══════════════════════════════════════════════════════════════════════
  PRINCIPIO 11 - NO FALSE POSITIVES (applicato in ogni regola, non solo
  dichiarato)
  ═══════════════════════════════════════════════════════════════════════

  - Soglie di spazio disco ragionevoli.
  - Hardware HealthStatus 'Unknown' non diventa mai Critical.
  - Nessuna regola generica "servizio fermo = problema".
  - Pochi eventi Error nel log NON generano un Finding; soglia minima, e
    comunque Confidence Low/Medium (mai High).
  - BitLocker disattivato: NESSUNA regola lo valuta - resta dato esposto,
    non Finding.
  - Defender assente: NotApplicable se un altro AV e' registrato.
  - SFC/DISM: segnali indiretti (Event Log) - Confidence sempre Low.
    CHKDSK: segnale nativo autorevole (bit dirty) - Confidence High.
#>

Set-StrictMode -Version Latest


function New-WouFinding {
    param(
        [Parameter(Mandatory = $true)][string]$Id,
        [Parameter(Mandatory = $true)][string]$Category,
        [Parameter(Mandatory = $true)][ValidateSet('Info', 'Warning', 'Error', 'Critical')][string]$Severity,
        [Parameter(Mandatory = $true)][string]$Title,
        [Parameter(Mandatory = $true)][string]$Summary,
        $Evidence = $null,
        [string]$RecommendationId = $null,
        [Parameter(Mandatory = $true)][ValidateSet('High', 'Medium', 'Low')][string]$Confidence
    )
    return [PSCustomObject]@{
        Id = $Id; Category = $Category; Severity = $Severity; Title = $Title; Summary = $Summary
        Evidence = $Evidence; RecommendationId = $RecommendationId; Confidence = $Confidence
    }
}


function Get-WouCollectorData {
    param([hashtable]$CollectorMap, [string]$Name)
    if (-not $CollectorMap.ContainsKey($Name)) { return $null }
    $cr = $CollectorMap[$Name]
    if ($cr.Status -eq 'Success' -or $cr.Status -eq 'Partial') { return $cr.Data }
    return $null
}


function Invoke-WouLowDiskSpaceRule {
    param([hashtable]$CollectorMap)
    $data = Get-WouCollectorData -CollectorMap $CollectorMap -Name 'System'
    if ($null -eq $data -or $null -eq $data.FreeSpacePercent) { return @() }

    $pct = $data.FreeSpacePercent
    $findings = @()
    if ($pct -lt 5) {
        $findings += New-WouFinding -Id 'LowDiskSpace' -Category 'Storage' -Severity 'Critical' `
            -Title 'Spazio disco di sistema quasi esaurito' `
            -Summary "Il disco di sistema ($($data.SystemDrive)) ha solo il $pct% di spazio libero." `
            -Evidence $data -RecommendationId 'ReviewStorageUsage' -Confidence 'High'
    } elseif ($pct -lt 15) {
        $findings += New-WouFinding -Id 'LowDiskSpace' -Category 'Storage' -Severity 'Warning' `
            -Title 'Spazio disco di sistema limitato' `
            -Summary "Il disco di sistema ($($data.SystemDrive)) ha il $pct% di spazio libero." `
            -Evidence $data -RecommendationId 'ReviewStorageUsage' -Confidence 'High'
    }
    return @($findings)
}


function Invoke-WouPendingRebootRule {
    param([hashtable]$CollectorMap)
    $data = Get-WouCollectorData -CollectorMap $CollectorMap -Name 'System'
    if ($null -eq $data -or -not $data.PendingReboot) { return @() }

    return @(New-WouFinding -Id 'PendingReboot' -Category 'System' -Severity 'Warning' `
        -Title 'Riavvio in sospeso' `
        -Summary 'Il sistema ha uno o piu'' indicatori di riavvio in sospeso (Component Based Servicing/Windows Update/rinomina file pendente).' `
        -Evidence $data.PendingRebootIndicators -RecommendationId 'ReviewPendingReboot' -Confidence 'Medium')
}


function Invoke-WouDefenderRule {
    param([hashtable]$CollectorMap)
    $data = Get-WouCollectorData -CollectorMap $CollectorMap -Name 'Security'
    if ($null -eq $data) { return @() }

    if (-not $data.Defender.Present) {
        if ($data.ThirdPartyAvRegistered) { return @() }
        return @(New-WouFinding -Id 'NoAntivirus' -Category 'Security' -Severity 'Warning' `
            -Title 'Nessun antivirus rilevato' `
            -Summary 'Microsoft Defender non e'' disponibile e nessun altro antivirus risulta registrato nel Security Center.' `
            -Evidence $data -RecommendationId $null -Confidence 'Medium')
    }

    if ($data.Defender.PSObject.Properties.Name -contains 'ReadError') { return @() }

    $findings = @()
    if ($data.Defender.PSObject.Properties.Name -contains 'RealTimeProtectionEnabled' -and -not $data.Defender.RealTimeProtectionEnabled) {
        $findings += New-WouFinding -Id 'DefenderRealTimeOff' -Category 'Security' -Severity 'Warning' `
            -Title 'Protezione in tempo reale disattivata' `
            -Summary 'Microsoft Defender risulta installato ma la protezione in tempo reale e'' disattivata.' `
            -Evidence $data.Defender -RecommendationId $null -Confidence 'High'
    }
    if ($null -ne $data.Defender.SignatureAgeHours -and $data.Defender.SignatureAgeHours -gt 168) {
        $findings += New-WouFinding -Id 'DefenderSignaturesOld' -Category 'Security' -Severity 'Warning' `
            -Title 'Firme antivirus non aggiornate da tempo' `
            -Summary "Le firme di Microsoft Defender risultano aggiornate $([math]::Round($data.Defender.SignatureAgeHours / 24, 1)) giorni fa." `
            -Evidence $data.Defender -RecommendationId $null -Confidence 'Medium'
    }
    return @($findings)
}


function Invoke-WouFirewallRule {
    param([hashtable]$CollectorMap)
    $data = Get-WouCollectorData -CollectorMap $CollectorMap -Name 'Security'
    if ($null -eq $data -or -not $data.FirewallProfiles) { return @() }

    $disabled = @($data.FirewallProfiles | Where-Object { -not $_.Enabled })
    if ($disabled.Count -eq 0) { return @() }

    $names = ($disabled | ForEach-Object { $_.Name }) -join ', '
    return @(New-WouFinding -Id 'FirewallProfileDisabled' -Category 'Security' -Severity 'Warning' `
        -Title 'Uno o piu'' profili firewall disattivati' `
        -Summary "Profili firewall disattivati: $names." `
        -Evidence $disabled -RecommendationId $null -Confidence 'High')
}


function Invoke-WouDiskHealthRule {
    param([hashtable]$CollectorMap)
    $data = Get-WouCollectorData -CollectorMap $CollectorMap -Name 'Storage'
    if ($null -eq $data -or -not $data.PhysicalDisks) { return @() }

    $findings = @()
    foreach ($disk in $data.PhysicalDisks) {
        if ($disk.HealthStatus -eq 'Warning') {
            $findings += New-WouFinding -Id 'DiskHealthWarning' -Category 'Storage' -Severity 'Warning' `
                -Title "Stato di salute disco in avviso: $($disk.FriendlyName)" `
                -Summary "Il disco '$($disk.FriendlyName)' riporta HealthStatus=Warning." `
                -Evidence $disk -RecommendationId $null -Confidence 'Medium'
        } elseif ($disk.HealthStatus -eq 'Unhealthy') {
            $findings += New-WouFinding -Id 'DiskHealthUnhealthy' -Category 'Storage' -Severity 'Error' `
                -Title "Stato di salute disco compromesso: $($disk.FriendlyName)" `
                -Summary "Il disco '$($disk.FriendlyName)' riporta HealthStatus=Unhealthy." `
                -Evidence $disk -RecommendationId $null -Confidence 'High'
        }
        # 'Unknown' (o qualunque altro valore) non genera MAI un Finding -
        # dato realmente indeterminato, non un problema accertato.
    }
    return @($findings)
}


function Invoke-WouEventLogConservativeRule {
    param([hashtable]$CollectorMap)
    $data = Get-WouCollectorData -CollectorMap $CollectorMap -Name 'EventLog'
    if ($null -eq $data) { return @() }

    $findings = @()
    foreach ($logName in @('System', 'Application')) {
        if (-not ($data.Logs.PSObject.Properties.Name -contains $logName)) { continue }
        $logData = $data.Logs.$logName
        if ($logData.PSObject.Properties.Name -contains 'ReadError') { continue }

        $criticalCount = if ($logData.PSObject.Properties.Name -contains 'CriticalCount') { $logData.CriticalCount } else { 0 }
        $errorCount = if ($logData.PSObject.Properties.Name -contains 'ErrorCount') { $logData.ErrorCount } else { 0 }

        if ($criticalCount -gt 0) {
            $findings += New-WouFinding -Id 'EventLogCriticalEvents' -Category 'EventLog' -Severity 'Warning' `
                -Title "Eventi Critical nel log $logName" `
                -Summary "$criticalCount evento/i di livello Critical nelle ultime $($data.WindowHours) ore nel log $logName." `
                -Evidence $logData -RecommendationId $null -Confidence 'Medium'
        } elseif ($errorCount -ge 10) {
            $findings += New-WouFinding -Id 'EventLogManyErrors' -Category 'EventLog' -Severity 'Info' `
                -Title "Numero elevato di eventi Error nel log $logName" `
                -Summary "$errorCount eventi di livello Error nelle ultime $($data.WindowHours) ore nel log $logName - puo'' essere normale, merita solo attenzione se persiste." `
                -Evidence $logData -RecommendationId $null -Confidence 'Low'
        }
    }
    return @($findings)
}


function Invoke-WouRecommendChkdskRule {
    param([hashtable]$CollectorMap)
    $data = Get-WouCollectorData -CollectorMap $CollectorMap -Name 'System'
    if ($null -eq $data -or -not $data.SystemDriveDirtyDetermined) { return @() }
    if (-not $data.SystemDriveDirty) { return @() }

    return @(New-WouFinding -Id 'FilesystemErrorsDetected' -Category 'Storage' -Severity 'Error' `
        -Title 'Bit "dirty" impostato sul volume di sistema' `
        -Summary "Il volume $($data.SystemDrive) e'' marcato come 'dirty' - Windows lo verifichera'' al prossimo riavvio." `
        -Evidence @{ SystemDrive = $data.SystemDrive; Dirty = $true } -RecommendationId 'RunChkdskScan' -Confidence 'High')
}


function Invoke-WouRecommendSfcDismRule {
    param([hashtable]$CollectorMap)
    $findings = @()

    $expanded = Get-WouCollectorData -CollectorMap $CollectorMap -Name 'EventLogExpanded'
    if ($null -eq $expanded) { return @() }

    foreach ($logName in @('System', 'Application')) {
        if (-not ($expanded.Logs.PSObject.Properties.Name -contains $logName)) { continue }
        $logData = $expanded.Logs.$logName
        if ($logData.PSObject.Properties.Name -contains 'ReadError') { continue }
        if (-not ($logData.PSObject.Properties.Name -contains 'TopProviders')) { continue }

        $servicingHit = $logData.TopProviders | Where-Object { $_.ProviderName -match 'Servicing' }
        if ($servicingHit) {
            $findings += New-WouFinding -Id 'ComponentStoreSuspicious' -Category 'System' -Severity 'Warning' `
                -Title 'Possibile corruzione del component store' `
                -Summary "Rilevati eventi ripetuti dal provider '$($servicingHit[0].ProviderName)' - segnale INDIRETTO, non una diagnosi certa. DISM ScanHealth puo'' confermare o escludere." `
                -Evidence $servicingHit -RecommendationId 'RunDismScanHealth' -Confidence 'Low'
        }

        $csiHit = $logData.TopProviders | Where-Object { $_.ProviderName -match 'CSI|SideBySide' }
        if ($csiHit) {
            $findings += New-WouFinding -Id 'SystemFilesSuspicious' -Category 'System' -Severity 'Warning' `
                -Title 'Possibile corruzione di file di sistema' `
                -Summary "Rilevati eventi ripetuti dal provider '$($csiHit[0].ProviderName)' - segnale INDIRETTO, non una diagnosi certa. SFC /scannow puo'' confermare o escludere." `
                -Evidence $csiHit -RecommendationId 'RunSfcScan' -Confidence 'Low'
        }
    }
    return @($findings)
}


function Get-WouAllRules {
    return @(
        ${function:Invoke-WouLowDiskSpaceRule}
        ${function:Invoke-WouPendingRebootRule}
        ${function:Invoke-WouDefenderRule}
        ${function:Invoke-WouFirewallRule}
        ${function:Invoke-WouDiskHealthRule}
        ${function:Invoke-WouEventLogConservativeRule}
        ${function:Invoke-WouRecommendChkdskRule}
        ${function:Invoke-WouRecommendSfcDismRule}
    )
}


function Invoke-WouDiagnosticsRules {
    param([Parameter(Mandatory = $true)][AllowEmptyCollection()][object[]]$CollectorResults)

    $map = @{}
    foreach ($cr in $CollectorResults) { $map[$cr.Name] = $cr }

    $allFindings = @()
    foreach ($ruleFn in (Get-WouAllRules)) {
        try {
            $ruleFindings = & $ruleFn $map
            if ($ruleFindings) { $allFindings += @($ruleFindings) }
        } catch {
            # Una regola guasta non deve mai abortire la valutazione delle
            # altre - viene silenziosamente saltata.
            continue
        }
    }
    return @($allFindings)
}
