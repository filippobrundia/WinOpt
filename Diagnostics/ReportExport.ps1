#Requires -Version 5.1
<#
  WinOpt - Diagnostics\ReportExport.ps1

  TASK 3.1 delta - "Esporta report diagnostico" (HTML leggibile + JSON
  tecnico). Riusa Invoke-WouDiagnostics -Mode Full (Diagnostics\
  DiagnosticsEngine.ps1) SENZA duplicare alcuna raccolta dati - questo
  file si limita a serializzare il risultato gia' prodotto, mai a
  ricalcolarlo.

  Dati sensibili: l'unico campo identificabile come tale nei collector
  esistenti e' MACAddress (Collect-WouNetworkBasics). Per default viene
  redatto ("REDACTED") in ENTRAMBI gli export - passare
  -IncludeSensitiveData per includerlo esplicitamente. Nessun altro
  collector raccoglie IP pubblici o numeri di serie.
#>

Set-StrictMode -Version Latest


function ConvertTo-WouRedactedDiagnosticsResult {
    <# Copia PROFONDA del risultato di Invoke-WouDiagnostics con
       MACAddress redatto in ActiveAdapters - mai una mutazione
       dell'oggetto originale (che potrebbe essere riusato altrove dal
       chiamante, es. per la GUI). #>
    param([Parameter(Mandatory = $true)]$Result)

    $clone = $Result | ConvertTo-Json -Depth 15 | ConvertFrom-Json
    foreach ($collector in $clone.Collectors) {
        if ($collector.Name -eq 'NetworkBasics' -and $collector.Data -and $collector.Data.ActiveAdapters) {
            foreach ($adapter in $collector.Data.ActiveAdapters) {
                if ($adapter.PSObject.Properties.Name -contains 'MACAddress' -and $adapter.MACAddress) {
                    $adapter.MACAddress = 'REDACTED'
                }
            }
        }
    }
    return $clone
}


function Export-WouDiagnosticsJson {
    <# Serializza il risultato (gia' redatto o meno, a seconda del
       chiamante) su file JSON. Ritorna il path scritto. #>
    param(
        [Parameter(Mandatory = $true)]$Result,
        [Parameter(Mandatory = $true)][string]$OutputPath
    )
    $json = $Result | ConvertTo-Json -Depth 15
    Set-Content -LiteralPath $OutputPath -Value $json -Encoding UTF8
    return $OutputPath
}


function Get-WouDiagnosticsHtmlSeverityColor {
    param([string]$Severity)
    switch ($Severity) {
        'Critical' { return '#DC2626' }
        'Error'    { return '#EA580C' }
        'Warning'  { return '#CA8A04' }
        'Info'     { return '#2563EB' }
        default    { return '#16A34A' }
    }
}


function ConvertTo-WouHtmlEscaped {
    param([object]$Text)
    if ($null -eq $Text) { return '' }
    return [System.Net.WebUtility]::HtmlEncode([string]$Text)
}


function Export-WouDiagnosticsHtml {
    <#
      Genera un report HTML leggibile (non tecnico) dal risultato di
      Invoke-WouDiagnostics: intestazione con data/modalita', riepilogo
      per categoria con stato colorato, elenco Findings con severity e
      raccomandazioni. Nessun collector ricalcolato qui - solo
      presentazione del risultato gia' prodotto.
    #>
    param(
        [Parameter(Mandatory = $true)]$Result,
        [Parameter(Mandatory = $true)][string]$OutputPath
    )

    $generatedAt = Get-Date -Format 'yyyy-MM-dd HH:mm:ss'
    $modeLabel = if ($Result.Mode -eq 'Full') { 'Full Audit' } else { 'Quick Check' }

    $sb = New-Object System.Text.StringBuilder
    [void]$sb.AppendLine('<!DOCTYPE html><html lang="it"><head><meta charset="UTF-8">')
    [void]$sb.AppendLine("<title>WinOpt - Report diagnostico</title>")
    [void]$sb.AppendLine('<style>')
    [void]$sb.AppendLine('body{font-family:Segoe UI,Arial,sans-serif;background:#0F172A;color:#E2E8F0;margin:0;padding:24px;}')
    [void]$sb.AppendLine('h1{font-size:22px;margin:0 0 4px 0;} .sub{color:#94A3B8;margin-bottom:24px;}')
    [void]$sb.AppendLine('.card{background:#1E293B;border-radius:8px;padding:16px;margin-bottom:16px;}')
    [void]$sb.AppendLine('.cat{display:flex;justify-content:space-between;align-items:center;padding:8px 0;border-bottom:1px solid #334155;}')
    [void]$sb.AppendLine('.badge{display:inline-block;padding:2px 10px;border-radius:12px;color:white;font-size:12px;font-weight:bold;}')
    [void]$sb.AppendLine('.finding{padding:10px;margin-bottom:8px;border-left:4px solid #334155;background:#0F172A;border-radius:4px;}')
    [void]$sb.AppendLine('.finding .msg{font-weight:bold;} .finding .meta{color:#94A3B8;font-size:12px;margin-top:4px;}')
    [void]$sb.AppendLine('</style></head><body>')
    [void]$sb.AppendLine("<h1>WinOpt - Report diagnostico</h1>")
    [void]$sb.AppendLine("<div class='sub'>Generato il $generatedAt - $modeLabel</div>")

    [void]$sb.AppendLine('<div class="card"><h2>Riepilogo per categoria</h2>')
    foreach ($cat in $Result.Summary.CategoryStatus) {
        $color = Get-WouDiagnosticsHtmlSeverityColor -Severity $cat.Status
        $catName = ConvertTo-WouHtmlEscaped $cat.Category
        $statusName = ConvertTo-WouHtmlEscaped $cat.Status
        [void]$sb.AppendLine("<div class='cat'><span>$catName</span><span class='badge' style='background:$color'>$statusName ($($cat.FindingCount))</span></div>")
    }
    [void]$sb.AppendLine('</div>')

    if (@($Result.Findings).Count -gt 0) {
        [void]$sb.AppendLine('<div class="card"><h2>Dettagli</h2>')
        foreach ($f in $Result.Findings) {
            $color = Get-WouDiagnosticsHtmlSeverityColor -Severity $f.Severity
            $title = ConvertTo-WouHtmlEscaped $f.Title
            $summary = ConvertTo-WouHtmlEscaped $f.Summary
            $cat = ConvertTo-WouHtmlEscaped $f.Category
            $sev = ConvertTo-WouHtmlEscaped $f.Severity
            [void]$sb.AppendLine("<div class='finding' style='border-left-color:$color'><div class='msg'>$title</div><div>$summary</div><div class='meta'>$cat - $sev</div></div>")
        }
        [void]$sb.AppendLine('</div>')
    } else {
        [void]$sb.AppendLine("<div class='card'>Nessuna anomalia rilevata.</div>")
    }

    if (@($Result.Recommendations).Count -gt 0) {
        [void]$sb.AppendLine('<div class="card"><h2>Raccomandazioni</h2><ul>')
        foreach ($r in $Result.Recommendations) {
            $title = ConvertTo-WouHtmlEscaped $r.Title
            [void]$sb.AppendLine("<li>$title</li>")
        }
        [void]$sb.AppendLine('</ul></div>')
    }

    [void]$sb.AppendLine('</body></html>')

    Set-Content -LiteralPath $OutputPath -Value $sb.ToString() -Encoding UTF8
    return $OutputPath
}


function Invoke-WouDiagnosticsExport {
    <#
      Punto di ingresso unico: esegue Full Audit (riuso diretto di
      Invoke-WouDiagnostics, nessuna raccolta duplicata), poi scrive sia
      l'HTML leggibile sia il JSON tecnico nella cartella indicata.
      -IncludeSensitiveData include il MAC address reale (redatto per
      default in ENTRAMBI i file altrimenti).
    #>
    param(
        [Parameter(Mandatory = $true)][string]$OutputDirectory,
        [switch]$IncludeSensitiveData
    )

    if (-not (Test-Path -LiteralPath $OutputDirectory)) {
        New-Item -Path $OutputDirectory -ItemType Directory -Force | Out-Null
    }

    $result = Invoke-WouDiagnostics -Mode Full
    $exportResult = if ($IncludeSensitiveData) { $result } else { ConvertTo-WouRedactedDiagnosticsResult -Result $result }

    $stamp = Get-Date -Format 'yyyyMMdd_HHmmss'
    $htmlPath = Join-Path $OutputDirectory "WinOpt_Report_$stamp.html"
    $jsonPath = Join-Path $OutputDirectory "WinOpt_Report_$stamp.json"

    Export-WouDiagnosticsHtml -Result $exportResult -OutputPath $htmlPath | Out-Null
    Export-WouDiagnosticsJson -Result $exportResult -OutputPath $jsonPath | Out-Null

    return [PSCustomObject]@{ HtmlPath = $htmlPath; JsonPath = $jsonPath; Result = $result }
}


function Start-WouMemoryDiagnostic {
    <#
      TASK 3.1 delta - "Test memoria RAM". Richiama semplicemente lo
      strumento nativo di Windows (mdsched.exe) - nessun nuovo motore,
      nessuna logica di test propria. Lo strumento nativo pianifica un
      riavvio con conferma propria; WinOpt si limita ad aprirlo.
    #>
    Start-Process -FilePath 'mdsched.exe'
}
