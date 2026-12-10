#Requires -Version 5.1
<#
  WinOpt Unificata - Diagnostics\Recommendations.ps1
  TASK 18 - Diagnostics Engine: FINDINGS -> RECOMMENDATIONS (fase 5 della
  pipeline).

  Diagnostics NON esegue MAI la Recommendation - questo file si limita a
  MAPPARE un RecommendationId (gia' presente su un Finding) a un oggetto
  Recommendation completo (Title/ActionId/TimingClass/Description). Le
  azioni pesanti (SFC/DISM/CHKDSK) restano puri dati fino al TASK 19
  (Maintenance/Repair), che le eseguira' davvero.
#>

Set-StrictMode -Version Latest


function Get-WouRecommendationCatalog {
    return @(
        [PSCustomObject]@{ Id = 'ReviewStorageUsage'; Title = 'Verifica lo spazio utilizzato sul disco'; ActionId = $null; TimingClass = 'Rapid'
            Description = 'Analizza manualmente cosa occupa spazio sul disco di sistema (es. con WizTree, gia'' nel catalogo Software) - nessuna azione automatica.' }
        [PSCustomObject]@{ Id = 'ReviewPendingReboot'; Title = 'Pianifica un riavvio'; ActionId = $null; TimingClass = 'Reboot'
            Description = 'Il sistema ha aggiornamenti o operazioni in sospeso che si completano al riavvio - pianifica un riavvio quando conveniente.' }
        [PSCustomObject]@{ Id = 'RunDismScanHealth'; Title = 'Verifica il component store con DISM'; ActionId = 'DismScanHealth'; TimingClass = 'Long'
            Description = 'DISM /Online /Cleanup-Image /ScanHealth verifica (sola lettura) l''integrita'' del component store. Verra'' eseguito solo dal modulo Maintenance (TASK 19), mai da Diagnostics.' }
        [PSCustomObject]@{ Id = 'RunSfcScan'; Title = 'Verifica i file di sistema con SFC'; ActionId = 'SfcScan'; TimingClass = 'Long'
            Description = 'SFC /scannow verifica e ripara i file di sistema protetti. Verra'' eseguito solo dal modulo Maintenance (TASK 19), mai da Diagnostics.' }
        [PSCustomObject]@{ Id = 'RunChkdskScan'; Title = 'Pianifica una verifica CHKDSK'; ActionId = 'ChkdskScan'; TimingClass = 'PotentiallyVeryLong'
            Description = 'Il volume di sistema e'' marcato come "dirty" - CHKDSK verifichera'' e correggera'' eventuali errori del filesystem al prossimo riavvio. Verra'' eseguito solo dal modulo Maintenance (TASK 19), mai da Diagnostics.' }
    )
}


function Get-WouRecommendationById {
    param([Parameter(Mandatory = $true)][string]$Id)
    foreach ($r in (Get-WouRecommendationCatalog)) { if ($r.Id -eq $Id) { return $r } }
    return $null
}


function Get-WouRecommendationsForFindings {
    <#
      Deriva l'elenco di Recommendation UNICHE effettivamente necessarie a
      partire dai Finding prodotti dalle regole - mai un elenco statico
      indipendente dai Finding realmente generati (coerente con "separare
      la diagnosi dall'azione", non duplicare dati).
    #>
    param([Parameter(Mandatory = $true)][AllowEmptyCollection()][object[]]$Findings)

    $neededIds = @($Findings | Where-Object { $_.RecommendationId } | ForEach-Object { $_.RecommendationId } | Select-Object -Unique)
    $recommendations = @()
    foreach ($id in $neededIds) {
        $rec = Get-WouRecommendationById -Id $id
        if ($rec) { $recommendations += $rec }
    }
    return @($recommendations)
}
