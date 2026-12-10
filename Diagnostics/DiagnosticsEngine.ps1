#Requires -Version 5.1
<#
  WinOpt Unificata - Diagnostics\DiagnosticsEngine.ps1
  TASK 18 - Diagnostics Engine: orchestrazione dell'intera pipeline
  Collect -> Normalize -> Evaluate Rules -> Findings -> Recommendations.

  QUESTO FILE NON E' CORE (nessuna relazione con PolicyEngine/
  PlanExecutor/AdoptionStore - Diagnostics e' un sottosistema
  interamente separato, di sola lettura).
#>

Set-StrictMode -Version Latest

. (Join-Path $PSScriptRoot 'Collectors.ps1')
. (Join-Path $PSScriptRoot 'Rules.ps1')
. (Join-Path $PSScriptRoot 'Recommendations.ps1')


function Invoke-WouCollector {
    <#
      Esegue UN collector, cronometrato, con isolamento dei fallimenti
      (fase 9 del TASK: un collector fallito non deve mai fermare gli
      altri). Se il collector ritorna un risultato "auto-descritto"
      (New-WouCollectorSelfResult: ha una proprieta' Status riconosciuta),
      lo status dichiarato dal collector viene rispettato; altrimenti si
      presume Success.
    #>
    param([Parameter(Mandatory = $true)]$CollectorDef)

    $sw = [System.Diagnostics.Stopwatch]::StartNew()
    try {
        $raw = & $CollectorDef.ScriptBlock
        $sw.Stop()

        $isSelfDescribed = ($raw -is [PSCustomObject]) -and
            (@($raw.PSObject.Properties | ForEach-Object { $_.Name }) -contains 'Status') -and
            (@($raw.PSObject.Properties | ForEach-Object { $_.Name }) -contains 'Data') -and
            (@('Success', 'Partial', 'NotApplicable') -contains $raw.Status)

        if ($isSelfDescribed) {
            return [PSCustomObject]@{
                Name = $CollectorDef.Name; Category = $CollectorDef.Category; TimingClass = $CollectorDef.TimingClass
                Status = $raw.Status; Data = $raw.Data; ErrorMessage = $raw.ErrorMessage; DurationMs = $sw.ElapsedMilliseconds
            }
        }

        return [PSCustomObject]@{
            Name = $CollectorDef.Name; Category = $CollectorDef.Category; TimingClass = $CollectorDef.TimingClass
            Status = 'Success'; Data = $raw; ErrorMessage = $null; DurationMs = $sw.ElapsedMilliseconds
        }
    } catch {
        $sw.Stop()
        return [PSCustomObject]@{
            Name = $CollectorDef.Name; Category = $CollectorDef.Category; TimingClass = $CollectorDef.TimingClass
            Status = 'Failed'; Data = $null; ErrorMessage = $_.Exception.Message; DurationMs = $sw.ElapsedMilliseconds
        }
    }
}


function Get-WouFullCollectors {
    <# Full Audit = Quick (Rapid) + gli aggiuntivi (Medium) - mai una
       tabella separata da tenere sincronizzata a mano. #>
    return @((Get-WouQuickCollectors) + (Get-WouFullOnlyCollectors))
}


function Build-WouDiagnosticsSummary {
    <# Sintesi a 3 livelli (punto 7 del TASK): conteggio per severity sui
       Finding, piu' uno stato aggregato "OK/Warning/..." per CATEGORIA
       (derivato dal Finding piu' severo di quella categoria, o OK se
       nessun Finding la riguarda). #>
    param([object[]]$Findings, [object[]]$CollectorResults)

    $severityRank = @{ 'Info' = 0; 'Warning' = 1; 'Error' = 2; 'Critical' = 3 }
    $counts = [PSCustomObject]@{
        OK       = 0
        Info     = @($Findings | Where-Object { $_.Severity -eq 'Info' }).Count
        Warning  = @($Findings | Where-Object { $_.Severity -eq 'Warning' }).Count
        Error    = @($Findings | Where-Object { $_.Severity -eq 'Error' }).Count
        Critical = @($Findings | Where-Object { $_.Severity -eq 'Critical' }).Count
    }

    $categories = @($CollectorResults | Select-Object -ExpandProperty Category -Unique)
    $categoryStatus = @()
    foreach ($cat in $categories) {
        $catFindings = @($Findings | Where-Object { $_.Category -eq $cat })
        if ($catFindings.Count -eq 0) {
            $categoryStatus += [PSCustomObject]@{ Category = $cat; Status = 'OK'; FindingCount = 0 }
            $counts.OK++
        } else {
            $worst = ($catFindings | Sort-Object { $severityRank[$_.Severity] } -Descending | Select-Object -First 1).Severity
            $categoryStatus += [PSCustomObject]@{ Category = $cat; Status = $worst; FindingCount = $catFindings.Count }
        }
    }

    return [PSCustomObject]@{ Counts = $counts; CategoryStatus = $categoryStatus }
}


function Invoke-WouDiagnostics {
    <#
      Punto di ingresso unico della pipeline. -Mode 'Quick' esegue solo i
      collector Rapid; -Mode 'Full' esegue Rapid+Medium. Interamente
      read-only: nessun collector di questo file scrive mai nulla.
    #>
    param([ValidateSet('Quick', 'Full')][string]$Mode = 'Quick')

    $startedAt = Get-Date

    $collectorDefs = if ($Mode -eq 'Quick') { Get-WouQuickCollectors } else { Get-WouFullCollectors }

    $collectorResults = @()
    foreach ($def in $collectorDefs) {
        $collectorResults += (Invoke-WouCollector -CollectorDef $def)
    }

    $findings = @(Invoke-WouDiagnosticsRules -CollectorResults $collectorResults)
    $recommendations = @(Get-WouRecommendationsForFindings -Findings $findings)
    $summary = Build-WouDiagnosticsSummary -Findings $findings -CollectorResults $collectorResults

    $completedAt = Get-Date

    return [PSCustomObject]@{
        Mode            = $Mode
        StartedAt       = $startedAt
        CompletedAt     = $completedAt
        Collectors      = $collectorResults
        Findings        = $findings
        Recommendations = $recommendations
        Summary         = $summary
    }
}
