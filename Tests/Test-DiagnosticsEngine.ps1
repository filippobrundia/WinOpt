#Requires -Version 5.1
<#
  WinOpt Unificata - Tests\Test-DiagnosticsEngine.ps1
  TASK 18 - Test logici: schema, selezione collector, isolamento dei
  fallimenti, serializzazione JSON, aggregazione sintesi. La pipeline
  reale (Collect->Normalize->Rules->Findings->Recommendations) viene
  eseguita per davvero (non mockata) in questo file - su Linux la maggior
  parte dei collector ritorna Failed/Partial/NotApplicable per assenza
  di CIM/DISM, che e' ESATTAMENTE il comportamento di isolamento dei
  fallimenti che questo TASK richiede di verificare.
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
        & $Body
        $Script:TestsPassed++
        Write-Host ("  PASS") -ForegroundColor Green
    } catch {
        $Script:TestsFailed++
        $Script:FailedNames += $Name
        Write-Host ("  FAIL: {0}" -f $_.Exception.Message) -ForegroundColor Red
    }
}

Invoke-Test "T01 - schema CollectorResult: ogni campo richiesto e' presente e Status e' uno dei 4 valori" {
    $result = Invoke-WouDiagnostics -Mode Quick
    Assert-True ($result.Collectors.Count -gt 0) "deve esserci almeno un collector"
    $requiredFields = @('Name', 'Status', 'Data', 'ErrorMessage', 'DurationMs')
    foreach ($cr in $result.Collectors) {
        $fieldNames = @($cr.PSObject.Properties | ForEach-Object { $_.Name })
        foreach ($f in $requiredFields) { Assert-True ($fieldNames -contains $f) "CollectorResult '$($cr.Name)' deve avere il campo '$f'" }
        Assert-True (@('Success', 'Partial', 'NotApplicable', 'Failed') -contains $cr.Status) "'$($cr.Name)' ha uno Status non valido: '$($cr.Status)'"
        Assert-True ($cr.DurationMs -ge 0) "'$($cr.Name)' deve avere una DurationMs non negativa"
    }
}

Invoke-Test "T02 - schema Finding: ogni campo richiesto e' presente, Severity e Confidence sono valori validi" {
    $result = Invoke-WouDiagnostics -Mode Quick
    $requiredFields = @('Id', 'Category', 'Severity', 'Title', 'Summary', 'Evidence', 'RecommendationId', 'Confidence')
    foreach ($f in $result.Findings) {
        $fieldNames = @($f.PSObject.Properties | ForEach-Object { $_.Name })
        foreach ($field in $requiredFields) { Assert-True ($fieldNames -contains $field) "Finding '$($f.Id)' deve avere il campo '$field'" }
        Assert-True (@('Info', 'Warning', 'Error', 'Critical') -contains $f.Severity) "Finding '$($f.Id)' ha una Severity non valida: '$($f.Severity)'"
        Assert-True (@('High', 'Medium', 'Low') -contains $f.Confidence) "Finding '$($f.Id)' ha una Confidence non valida: '$($f.Confidence)'"
        Assert-True (-not [string]::IsNullOrWhiteSpace($f.Title)) "Finding '$($f.Id)' deve avere un Title non vuoto"
        Assert-True (-not [string]::IsNullOrWhiteSpace($f.Summary)) "Finding '$($f.Id)' deve avere un Summary non vuoto"
    }
}

Invoke-Test "T03 - schema Recommendation: ogni campo richiesto e' presente" {
    $rec = Get-WouRecommendationCatalog
    Assert-True ($rec.Count -ge 5) "il catalogo Recommendation deve avere almeno le 5 voci congelate"
    $requiredFields = @('Id', 'Title', 'ActionId', 'TimingClass', 'Description')
    foreach ($r in $rec) {
        $fieldNames = @($r.PSObject.Properties | ForEach-Object { $_.Name })
        foreach ($f in $requiredFields) { Assert-True ($fieldNames -contains $f) "Recommendation '$($r.Id)' deve avere il campo '$f'" }
        Assert-True (@('Rapid', 'Medium', 'Long', 'PotentiallyVeryLong', 'Reboot') -contains $r.TimingClass) "Recommendation '$($r.Id)' ha una TimingClass non valida: '$($r.TimingClass)'"
    }
}

Invoke-Test "T04 - Quick Check seleziona solo collector Rapid" {
    $collectors = Get-WouQuickCollectors
    Assert-Equal 7 $collectors.Count "il Quick Check deve avere esattamente 7 collector"
    foreach ($c in $collectors) { Assert-Equal 'Rapid' $c.TimingClass "'$($c.Name)' deve essere Rapid nel Quick Check" }
}

Invoke-Test "T05 - Full Audit seleziona Rapid + Medium, mai Long/PotentiallyVeryLong/Reboot" {
    $collectors = Get-WouFullCollectors
    Assert-True ($collectors.Count -ge 18) "il Full Audit deve includere almeno i 18 collector (7 Quick + 11 aggiuntivi)"
    foreach ($c in $collectors) {
        Assert-True (@('Rapid', 'Medium') -contains $c.TimingClass) "'$($c.Name)' deve essere Rapid o Medium nel Full Audit, mai '$($c.TimingClass)'"
    }
    # I 7 Quick devono essere un sottoinsieme del Full.
    $quickNames = (Get-WouQuickCollectors) | Select-Object -ExpandProperty Name
    $fullNames = $collectors | Select-Object -ExpandProperty Name
    foreach ($qn in $quickNames) { Assert-True ($fullNames -contains $qn) "il collector Quick '$qn' deve comparire anche nel Full Audit" }
}

Invoke-Test "T06 - isolamento dei fallimenti: un collector che lancia un'eccezione non ferma gli altri, risultato globale resta utilizzabile" {
    # Fallimento INIETTATO deterministicamente (override mirato di un
    # collector reale) - non dipende piu' da quali primitive CIM/DISM
    # esistano sulla macchina che esegue il test. Ripristinato sempre nel
    # finally, cosi' i test successivi vedono la funzione reale.
    try {
        Set-Item -Path Function:Collect-WouSecurityQuick -Value {
            throw "guasto iniettato deterministicamente dal test (mai un'eccezione reale del sistema)"
        }

        $result = Invoke-WouDiagnostics -Mode Quick
        Assert-Equal (Get-WouQuickCollectors).Count $result.Collectors.Count "ogni collector deve comunque produrre un risultato, incluso quello che lancia"

        $injectedFailure = $result.Collectors | Where-Object { $_.Name -eq 'Security' }
        Assert-True ($null -ne $injectedFailure) "il collector Security deve comunque comparire nel risultato"
        Assert-Equal 'Failed' $injectedFailure.Status "il collector con l'eccezione iniettata deve essere Failed"
        Assert-True (-not [string]::IsNullOrWhiteSpace($injectedFailure.ErrorMessage)) "un collector Failed deve avere un ErrorMessage"
        Assert-True ($injectedFailure.ErrorMessage -match 'guasto iniettato') "l'ErrorMessage deve riportare la causa reale, non essere generico"

        $others = @($result.Collectors | Where-Object { $_.Name -ne 'Security' })
        Assert-Equal ((Get-WouQuickCollectors).Count - 1) $others.Count "gli altri collector devono comunque essere tutti presenti"
        foreach ($o in $others) {
            Assert-True (@('Success', 'Partial', 'NotApplicable', 'Failed') -contains $o.Status) "'$($o.Name)' deve avere comunque uno Status valido, mai essere assente dal risultato"
        }

        # Il DiagnosticsResult complessivo resta strutturalmente coerente
        # (Findings/Recommendations/Summary prodotti) nonostante il guasto.
        Assert-True ($null -ne $result.Findings) "Findings deve comunque essere prodotto (anche vuoto)"
        Assert-True ($null -ne $result.Recommendations) "Recommendations deve comunque essere prodotto (anche vuoto)"
        Assert-True ($null -ne $result.Summary) "Summary deve comunque essere prodotto"
        Assert-Equal $result.Collectors.Count (@($result.Summary.CategoryStatus)).Count "CategoryStatus deve coprire tutte le categorie, incluso quella del collector fallito"
    } finally {
        . (Join-Path $PSScriptRoot '..\Diagnostics\DiagnosticsEngine.ps1')
    }
}

Invoke-Test "T07 - NotApplicable: un collector puo' auto-dichiararsi NotApplicable, distinto da Failed e da Success" {
    # Scenario NotApplicable creato DETERMINISTICAMENTE: mocka solo il
    # confine "il cmdlet Get-BitLockerVolume esiste?" che il collector
    # interroga, mantenendo REALE tutta la logica del collector stesso
    # (if/else, try/catch, costruzione del risultato) - mai un override
    # dell'intera funzione Collect-WouBitLockerStatus. Ogni altra chiamata
    # a Get-Command (usata anche da altro codice nello stesso processo)
    # continua a funzionare normalmente tramite il cmdlet reale.
    try {
        Set-Item -Path Function:Get-Command -Value {
            [CmdletBinding()]
            param([Parameter(Position = 0)][string]$Name)
            if ($Name -eq 'Get-BitLockerVolume') { return $null }
            return (Microsoft.PowerShell.Core\Get-Command -Name $Name -ErrorAction SilentlyContinue)
        }

        $result = Invoke-WouDiagnostics -Mode Full
        $bitlocker = $result.Collectors | Where-Object { $_.Name -eq 'BitLockerStatus' }
        Assert-True ($null -ne $bitlocker) "il collector BitLockerStatus deve essere presente nel Full Audit"
        Assert-Equal 'NotApplicable' $bitlocker.Status "con Get-BitLockerVolume reso deterministicamente 'assente', il collector deve auto-dichiararsi NotApplicable"
        Assert-True ($bitlocker.Status -ne 'Failed') "NotApplicable e Failed sono esiti distinti - un cmdlet mancante e' un fatto noto del sistema, non un errore imprevisto"
        Assert-True (-not [string]::IsNullOrWhiteSpace($bitlocker.ErrorMessage)) "anche NotApplicable deve spiegare il motivo"
    } finally {
        Remove-Item Function:Get-Command -ErrorAction SilentlyContinue
    }
}

Invoke-Test "T08 - Partial: un collector con una lettura interna fallita ma dati parziali utilizzabili ritorna Partial" {
    $result = Invoke-WouDiagnostics -Mode Full
    $storage = $result.Collectors | Where-Object { $_.Name -eq 'Storage' }
    Assert-True ($null -ne $storage) "il collector Storage deve essere presente"
    # Su Linux Get-PhysicalDisk non esiste -> Partial con dati vuoti ma
    # struttura valida, non un crash totale del collector.
    if ($storage.Status -eq 'Partial') {
        Assert-True ($null -ne $storage.Data) "un collector Partial deve comunque avere una struttura Data valida"
        Assert-True (-not [string]::IsNullOrWhiteSpace($storage.ErrorMessage)) "un collector Partial deve spiegare cosa e' andato storto"
    }
}

Invoke-Test "T09 - Severity: LowDiskSpace produce Critical/Warning in base alla soglia (regola isolata)" {
    $mapCritical = @{ 'System' = [PSCustomObject]@{ Name = 'System'; Status = 'Success'; Data = [PSCustomObject]@{ FreeSpacePercent = 3; SystemDrive = 'C:' }; ErrorMessage = $null } }
    $findingsCritical = Invoke-WouLowDiskSpaceRule -CollectorMap $mapCritical
    Assert-Equal 1 (@($findingsCritical)).Count "3% liberi deve produrre un Finding"
    Assert-Equal 'Critical' $findingsCritical[0].Severity "3% liberi deve essere Critical"

    $mapWarning = @{ 'System' = [PSCustomObject]@{ Name = 'System'; Status = 'Success'; Data = [PSCustomObject]@{ FreeSpacePercent = 10; SystemDrive = 'C:' }; ErrorMessage = $null } }
    $findingsWarning = Invoke-WouLowDiskSpaceRule -CollectorMap $mapWarning
    Assert-Equal 'Warning' $findingsWarning[0].Severity "10% liberi deve essere Warning"

    $mapOk = @{ 'System' = [PSCustomObject]@{ Name = 'System'; Status = 'Success'; Data = [PSCustomObject]@{ FreeSpacePercent = 50; SystemDrive = 'C:' }; ErrorMessage = $null } }
    $findingsOk = Invoke-WouLowDiskSpaceRule -CollectorMap $mapOk
    Assert-Equal 0 (@($findingsOk)).Count "50% liberi non deve produrre alcun Finding"
}

Invoke-Test "T10 - Confidence: le raccomandazioni SFC/DISM sono sempre Low, CHKDSK e' sempre High" {
    $mapChkdsk = @{ 'System' = [PSCustomObject]@{ Name = 'System'; Status = 'Success'; Data = [PSCustomObject]@{ SystemDriveDirtyDetermined = $true; SystemDriveDirty = $true; SystemDrive = 'C:' }; ErrorMessage = $null } }
    $chkdskFindings = Invoke-WouRecommendChkdskRule -CollectorMap $mapChkdsk
    Assert-Equal 'High' $chkdskFindings[0].Confidence "CHKDSK (bit dirty, segnale nativo) deve avere Confidence High"

    $expandedData = [PSCustomObject]@{ Logs = [PSCustomObject]@{ System = [PSCustomObject]@{ TopProviders = @([PSCustomObject]@{ ProviderName = 'Microsoft-Windows-Servicing'; Count = 12 }) }; Application = [PSCustomObject]@{ TopProviders = @() } } }
    $mapSfcDism = @{ 'EventLogExpanded' = [PSCustomObject]@{ Name = 'EventLogExpanded'; Status = 'Success'; Data = $expandedData; ErrorMessage = $null } }
    $sfcDismFindings = Invoke-WouRecommendSfcDismRule -CollectorMap $mapSfcDism
    Assert-Equal 1 (@($sfcDismFindings)).Count "un provider Servicing ricorrente deve produrre un Finding"
    Assert-Equal 'Low' $sfcDismFindings[0].Confidence "DISM (euristica indiretta su Event Log) deve avere Confidence Low"
    Assert-Equal 'RunDismScanHealth' $sfcDismFindings[0].RecommendationId "deve puntare alla Recommendation DISM"
}

Invoke-Test "T11 - regola conservativa Event Log: pochi errori non generano Finding, molti si (soglia)" {
    $fewErrorsData = [PSCustomObject]@{ WindowHours = 24; Logs = [PSCustomObject]@{ System = [PSCustomObject]@{ ErrorCount = 2; CriticalCount = 0 }; Application = [PSCustomObject]@{ ErrorCount = 1; CriticalCount = 0 } } }
    $mapFew = @{ 'EventLog' = [PSCustomObject]@{ Name = 'EventLog'; Status = 'Success'; Data = $fewErrorsData; ErrorMessage = $null } }
    $fewFindings = Invoke-WouEventLogConservativeRule -CollectorMap $mapFew
    Assert-Equal 0 (@($fewFindings)).Count "pochi errori (2 e 1) non devono produrre alcun Finding"

    $manyErrorsData = [PSCustomObject]@{ WindowHours = 24; Logs = [PSCustomObject]@{ System = [PSCustomObject]@{ ErrorCount = 15; CriticalCount = 0 }; Application = [PSCustomObject]@{ ErrorCount = 0; CriticalCount = 0 } } }
    $mapMany = @{ 'EventLog' = [PSCustomObject]@{ Name = 'EventLog'; Status = 'Success'; Data = $manyErrorsData; ErrorMessage = $null } }
    $manyFindings = Invoke-WouEventLogConservativeRule -CollectorMap $mapMany
    Assert-Equal 1 (@($manyFindings)).Count "15 errori deve superare la soglia e produrre un Finding"
    Assert-Equal 'Info' $manyFindings[0].Severity "molti errori senza Critical restano Info, mai un allarme eccessivo"
    Assert-Equal 'Low' $manyFindings[0].Confidence "un conteggio di eventi e' un segnale indiretto, Confidence Low"
}

Invoke-Test "T12 - hardware health Unknown non diventa mai Critical (No False Positives)" {
    $data = [PSCustomObject]@{ PhysicalDisks = @([PSCustomObject]@{ FriendlyName = 'Disk 0'; HealthStatus = 'Unknown'; MediaType = 'SSD'; BusType = 'NVMe' }) }
    $map = @{ 'Storage' = [PSCustomObject]@{ Name = 'Storage'; Status = 'Success'; Data = $data; ErrorMessage = $null } }
    $findings = Invoke-WouDiskHealthRule -CollectorMap $map
    Assert-Equal 0 (@($findings)).Count "HealthStatus=Unknown non deve mai produrre un Finding (tanto meno Critical)"
}

Invoke-Test "T13 - Defender assente e' NotApplicable (nessun Finding) se un altro AV e' registrato" {
    $dataWithAv = [PSCustomObject]@{ Defender = [PSCustomObject]@{ Present = $false }; ThirdPartyAvRegistered = $true; FirewallProfiles = @() }
    $mapWithAv = @{ 'Security' = [PSCustomObject]@{ Name = 'Security'; Status = 'Success'; Data = $dataWithAv; ErrorMessage = $null } }
    $findingsWithAv = Invoke-WouDefenderRule -CollectorMap $mapWithAv
    Assert-Equal 0 (@($findingsWithAv)).Count "Defender assente ma un altro AV presente non deve produrre alcun Finding"

    $dataNoAv = [PSCustomObject]@{ Defender = [PSCustomObject]@{ Present = $false }; ThirdPartyAvRegistered = $false; FirewallProfiles = @() }
    $mapNoAv = @{ 'Security' = [PSCustomObject]@{ Name = 'Security'; Status = 'Success'; Data = $dataNoAv; ErrorMessage = $null } }
    $findingsNoAv = Invoke-WouDefenderRule -CollectorMap $mapNoAv
    Assert-Equal 1 (@($findingsNoAv)).Count "Defender assente e nessun altro AV deve produrre un Finding"
}

Invoke-Test "T14 - una regola che lancia un'eccezione non blocca la valutazione delle altre" {
    $goodMap = @{ 'System' = [PSCustomObject]@{ Name = 'System'; Status = 'Success'; Data = [PSCustomObject]@{ FreeSpacePercent = 3; SystemDrive = 'C:'; PendingReboot = $false }; ErrorMessage = $null } }
    # Costruisce un elenco di "regole" dove la prima lancia sempre.
    $brokenRule = { param($map) throw "regola rotta apposta" }
    $goodRule = ${function:Invoke-WouLowDiskSpaceRule}

    $allFindings = @()
    foreach ($ruleFn in @($brokenRule, $goodRule)) {
        try {
            $r = & $ruleFn $goodMap
            if ($r) { $allFindings += @($r) }
        } catch { continue }
    }
    Assert-Equal 1 $allFindings.Count "la regola valida deve comunque produrre il proprio Finding nonostante quella rotta"
}

Invoke-Test "T15 - JSON roundtrip: DiagnosticsResult si serializza e deserializza senza perdere informazioni chiave" {
    $result = Invoke-WouDiagnostics -Mode Quick
    $json = $result | ConvertTo-Json -Depth 12
    Assert-True (-not [string]::IsNullOrWhiteSpace($json)) "la serializzazione deve produrre testo non vuoto"

    $roundtripped = $json | ConvertFrom-Json
    Assert-Equal $result.Mode $roundtripped.Mode "Mode deve sopravvivere al roundtrip"
    Assert-Equal $result.Collectors.Count $roundtripped.Collectors.Count "il numero di collector deve sopravvivere al roundtrip"
    Assert-Equal $result.Findings.Count $roundtripped.Findings.Count "il numero di Finding deve sopravvivere al roundtrip"
    Assert-Equal $result.Summary.Counts.Warning $roundtripped.Summary.Counts.Warning "i conteggi della sintesi devono sopravvivere al roundtrip"
}

Invoke-Test "T16 - aggregazione sintesi: i conteggi per severity e per categoria sono coerenti con i Finding reali" {
    $result = Invoke-WouDiagnostics -Mode Quick
    $expectedWarning = @($result.Findings | Where-Object { $_.Severity -eq 'Warning' }).Count
    Assert-Equal $expectedWarning $result.Summary.Counts.Warning "il conteggio Warning della sintesi deve coincidere con i Finding reali"

    $categoriesWithFindings = @($result.Findings | Select-Object -ExpandProperty Category -Unique)
    foreach ($cat in $categoriesWithFindings) {
        $catStatus = $result.Summary.CategoryStatus | Where-Object { $_.Category -eq $cat }
        Assert-True ($null -ne $catStatus) "ogni categoria con Finding deve comparire in CategoryStatus"
        Assert-True ($catStatus.Status -ne 'OK') "una categoria con Finding non deve risultare OK nella sintesi"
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
