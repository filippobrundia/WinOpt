#Requires -Version 5.1
<#
  WinOpt Unificata - Tests\Test-EdgeUIUXDomain.ps1
  TASK 16 - Test logici dell'Edge UIUX Domain (JSON Preferences,
  APPLY/REVERT). Usa un file JSON temporaneo reale (non Edge vero) per
  validare davvero la lettura/scrittura annidata - non solo un dominio
  fittizio in memoria, dato che qui la logica JSON stessa e' la parte piu'
  delicata da provare.
#>

Set-StrictMode -Version Latest
$ErrorActionPreference = 'Stop'

. (Join-Path $PSScriptRoot '..\Domains\EdgeUIUXDomain.ps1')

$Script:TestsRun    = 0
$Script:TestsPassed = 0
$Script:TestsFailed = 0
$Script:FailedNames = @()

function New-TestDir {
    $dir = Join-Path ([System.IO.Path]::GetTempPath()) ("winopt_edgeuiux_test_" + [guid]::NewGuid().ToString('N'))
    New-Item -ItemType Directory -Path $dir -Force | Out-Null
    return $dir
}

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

# ─────────────────────────────────────────────────────────────────────────────
# Preferences JSON REALE (file temporaneo su disco), Edge-running fittizio
# controllabile - ridefiniamo le due funzioni di sistema per la durata dei
# test, il resto del dominio (Get-WouJsonLeafValue/Set-WouEdgePreferenceLeaf/
# gli accessor) resta il codice VERO, esercitato per davvero contro il file.
# ─────────────────────────────────────────────────────────────────────────────
function Use-WouEdgeTestPrefsFile {
    param([string]$TestFile, [object]$InitialDocument = $null, [bool]$EdgeRunning = $false)

    if ($null -ne $InitialDocument) {
        ($InitialDocument | ConvertTo-Json -Depth 50) | Out-File -LiteralPath $TestFile -Encoding UTF8 -Force
    } elseif (Test-Path -LiteralPath $TestFile) {
        Remove-Item -LiteralPath $TestFile -Force
    }

    Set-Item -Path Function:Get-WouEdgePreferencesFilePath -Value ([scriptblock]::Create("'$TestFile'")).GetNewClosure()
    Set-Item -Path Function:Test-WouEdgeProcessRunning -Value ([scriptblock]::Create("`$$EdgeRunning")).GetNewClosure()
}

Invoke-Test "T01 - il manifest ha 23 proprieta', nomi e DotPath univoci" {
    $rows = Get-WouEdgeUIUXRawTable
    Assert-Equal 23 $rows.Count "il manifest deve avere esattamente 23 proprieta'"
    $names = $rows | Select-Object -ExpandProperty Name
    Assert-Equal $names.Count ($names | Select-Object -Unique).Count "nomi univoci"
    $paths = $rows | Select-Object -ExpandProperty DotPath
    Assert-Equal $paths.Count ($paths | Select-Object -Unique).Count "DotPath univoci"
}

Invoke-Test "T02 - I22: l'adozione cattura tutte e 23 le proprieta' dal file JSON reale" {
    $dir = New-TestDir
    $testFile = Join-Path $dir "Preferences"
    $statePath = Join-Path $dir "winopt.state.json"
    try {
        Use-WouEdgeTestPrefsFile -TestFile $testFile -InitialDocument ([PSCustomObject]@{
            browser = [PSCustomObject]@{ enable_tab_groups = $true }
        })

        Invoke-WouEdgeUIUXApply -StatePath $statePath -AdoptionRoot $dir | Out-Null
        $snap = Test-DomainAdoptionSnapshot -Root $dir -Domain $Script:WOU_EDGEUIUX_DOMAIN_NAME
        Assert-Equal 'Valid' $snap.Status "la snapshot deve essere Valid"
        Assert-Equal 23 $snap.BackupDocument.PropertyCount "devono essere catturate tutte e 23 le proprieta'"
    } finally {
        Remove-Item -LiteralPath $dir -Recurse -Force -ErrorAction SilentlyContinue
    }
}

Invoke-Test "T03 - APPLY scrive realmente i valori annidati nel file JSON" {
    $dir = New-TestDir
    $testFile = Join-Path $dir "Preferences"
    $statePath = Join-Path $dir "winopt.state.json"
    try {
        Use-WouEdgeTestPrefsFile -TestFile $testFile -InitialDocument ([PSCustomObject]@{
            browser = [PSCustomObject]@{ enable_tab_groups = $true }
        })

        $result = Invoke-WouEdgeUIUXApply -StatePath $statePath -AdoptionRoot $dir
        Assert-Equal 'Applied' $result.Result "APPLY deve riuscire"
        Assert-Equal 'Success' $result.PlanOutcome "il piano deve riuscire interamente"

        $real = Get-Content -LiteralPath $testFile -Raw | ConvertFrom-Json
        Assert-Equal $false $real.browser.enable_tab_groups "il valore reale nel file deve riflettere il preset (false)"
        Assert-Equal $true $real.edge.toolbar.show_split_screen "un percorso annidato nuovo (edge.toolbar.*) deve essere creato correttamente"
    } finally {
        Remove-Item -LiteralPath $dir -Recurse -Force -ErrorAction SilentlyContinue
    }
}

Invoke-Test "T04 - APPLY ripetuto e' idempotente (secondo giro: Success, AdoptionSnapshot invariata)" {
    $dir = New-TestDir
    $testFile = Join-Path $dir "Preferences"
    $statePath = Join-Path $dir "winopt.state.json"
    try {
        Use-WouEdgeTestPrefsFile -TestFile $testFile -InitialDocument ([PSCustomObject]@{
            browser = [PSCustomObject]@{ enable_tab_groups = $true }
        })
        Invoke-WouEdgeUIUXApply -StatePath $statePath -AdoptionRoot $dir | Out-Null
        $snap1 = Test-DomainAdoptionSnapshot -Root $dir -Domain $Script:WOU_EDGEUIUX_DOMAIN_NAME
        $hashBefore = $snap1.Marker.Sha256

        $result2 = Invoke-WouEdgeUIUXApply -StatePath $statePath -AdoptionRoot $dir
        Assert-Equal 'Success' $result2.PlanOutcome "la seconda APPLY deve essere Success"
        $snap2 = Test-DomainAdoptionSnapshot -Root $dir -Domain $Script:WOU_EDGEUIUX_DOMAIN_NAME
        Assert-Equal $hashBefore $snap2.Marker.Sha256 "l'AdoptionSnapshot non deve cambiare alla seconda APPLY"
    } finally {
        Remove-Item -LiteralPath $dir -Recurse -Force -ErrorAction SilentlyContinue
    }
}

Invoke-Test "T05 - REVERT ripristina realmente il valore JSON originale" {
    $dir = New-TestDir
    $testFile = Join-Path $dir "Preferences"
    $statePath = Join-Path $dir "winopt.state.json"
    try {
        Use-WouEdgeTestPrefsFile -TestFile $testFile -InitialDocument ([PSCustomObject]@{
            browser = [PSCustomObject]@{ enable_tab_groups = $true }
        })
        Invoke-WouEdgeUIUXApply -StatePath $statePath -AdoptionRoot $dir | Out-Null

        $result = Invoke-WouEdgeUIUXRevert -StatePath $statePath -AdoptionRoot $dir
        Assert-Equal 'Reverted' $result.Result "REVERT deve riuscire"
        Assert-Equal 'Success' $result.PlanOutcome "il piano di REVERT deve riuscire interamente"

        $real = Get-Content -LiteralPath $testFile -Raw | ConvertFrom-Json
        Assert-Equal $true $real.browser.enable_tab_groups "deve tornare al valore REALE originale (true)"
    } finally {
        Remove-Item -LiteralPath $dir -Recurse -Force -ErrorAction SilentlyContinue
    }
}

Invoke-Test "T06 - REVERT elimina realmente le chiavi che erano assenti all'adozione (non le lascia a false)" {
    $dir = New-TestDir
    $testFile = Join-Path $dir "Preferences"
    $statePath = Join-Path $dir "winopt.state.json"
    try {
        Use-WouEdgeTestPrefsFile -TestFile $testFile -InitialDocument ([PSCustomObject]@{})   # tutto assente
        Invoke-WouEdgeUIUXApply -StatePath $statePath -AdoptionRoot $dir | Out-Null
        $afterApply = Get-Content -LiteralPath $testFile -Raw | ConvertFrom-Json
        Assert-Equal $false $afterApply.browser.enable_tab_groups "precondizione: APPLY deve aver scritto il preset anche partendo da assente"

        Invoke-WouEdgeUIUXRevert -StatePath $statePath -AdoptionRoot $dir | Out-Null
        $afterRevert = Get-Content -LiteralPath $testFile -Raw | ConvertFrom-Json
        $afterRevertTopNames = @($afterRevert.PSObject.Properties | ForEach-Object { $_.Name })
        $names = if ($afterRevertTopNames -contains 'browser') { @($afterRevert.browser.PSObject.Properties | ForEach-Object { $_.Name }) } else { @() }
        Assert-True ($names -notcontains 'enable_tab_groups') "dopo REVERT la chiave deve essere realmente ELIMINATA dal file, non impostata a false"
    } finally {
        Remove-Item -LiteralPath $dir -Recurse -Force -ErrorAction SilentlyContinue
    }
}

Invoke-Test "T07 - NotPresent: proprieta' JSON assente catturata correttamente come NotPresent" {
    $dir = New-TestDir
    $testFile = Join-Path $dir "Preferences"
    $statePath = Join-Path $dir "winopt.state.json"
    try {
        Use-WouEdgeTestPrefsFile -TestFile $testFile -InitialDocument ([PSCustomObject]@{})
        Invoke-WouEdgeUIUXApply -StatePath $statePath -AdoptionRoot $dir | Out-Null
        $snap = Test-DomainAdoptionSnapshot -Root $dir -Domain $Script:WOU_EDGEUIUX_DOMAIN_NAME
        Assert-Equal $true (Test-WouIsNotPresent -Value $snap.BackupDocument.Properties.'EdgeUIUX.TabGroups.Enabled') "una proprieta' JSON assente deve essere catturata come NotPresent, mai come false/null per omissione"
    } finally {
        Remove-Item -LiteralPath $dir -Recurse -Force -ErrorAction SilentlyContinue
    }
}

Invoke-Test "T08 - lettura JSON annidata: naviga correttamente percorsi a 3 livelli" {
    $doc = [PSCustomObject]@{ edge = [PSCustomObject]@{ toolbar = [PSCustomObject]@{ show_favorites_button = $false } } }
    $leaf = Get-WouJsonLeafValue -Document $doc -DotPath 'edge.toolbar.show_favorites_button'
    Assert-Equal $true $leaf.Present "il percorso a 3 livelli deve essere trovato"
    Assert-Equal $false $leaf.Value "il valore deve essere quello reale"
}

Invoke-Test "T09 - preservazione: chiavi JSON non gestite sopravvivono intatte a scrittura ED eliminazione" {
    $dir = New-TestDir
    $testFile = Join-Path $dir "Preferences"
    try {
        Use-WouEdgeTestPrefsFile -TestFile $testFile -InitialDocument ([PSCustomObject]@{
            browser = [PSCustomObject]@{ has_seen_welcome_page = $true; some_third_party_key = 'must-survive' }
            totally_unrelated_extension_data = [PSCustomObject]@{ foo = 'bar'; nested = [PSCustomObject]@{ deep = 42 } }
        })

        Set-WouEdgePreferenceLeaf -DotPath 'browser.enable_tab_groups' -Value $false
        $marker = New-WouNotPresentMarker
        Set-WouEdgePreferenceLeaf -DotPath 'browser.enable_tab_groups' -Value $marker   # scrive poi elimina, il resto deve sopravvivere a entrambe

        $final = Get-Content -LiteralPath $testFile -Raw | ConvertFrom-Json
        Assert-Equal $true $final.browser.has_seen_welcome_page "chiave utente non gestita (livello 2) deve sopravvivere"
        Assert-Equal 'must-survive' $final.browser.some_third_party_key "chiave di terze parti (livello 2) deve sopravvivere"
        Assert-Equal 'bar' $final.totally_unrelated_extension_data.foo "sezione completamente estranea deve sopravvivere"
        Assert-Equal 42 $final.totally_unrelated_extension_data.nested.deep "valore annidato in sezione estranea deve sopravvivere"
    } finally {
        Remove-Item -LiteralPath $dir -Recurse -Force -ErrorAction SilentlyContinue
    }
}

Invoke-Test "T10 - Edge aperto: la scrittura viene rifiutata esplicitamente, mai un tentativo silenzioso" {
    $dir = New-TestDir
    $testFile = Join-Path $dir "Preferences"
    try {
        Use-WouEdgeTestPrefsFile -TestFile $testFile -InitialDocument ([PSCustomObject]@{}) -EdgeRunning $true

        $threw = $false
        try {
            Set-WouEdgePreferenceLeaf -DotPath 'browser.enable_tab_groups' -Value $false
        } catch {
            $threw = $true
            Assert-True ($_.Exception.Message -like '*EDGE_RUNNING*') "il motivo deve indicare esplicitamente che Edge e' in esecuzione"
        }
        Assert-True $threw "con Edge in esecuzione, la scrittura deve essere rifiutata, mai tentata silenziosamente"

        $unchanged = Get-Content -LiteralPath $testFile -Raw | ConvertFrom-Json
        $unchangedNames = @($unchanged.PSObject.Properties | ForEach-Object { $_.Name })
        Assert-True ($unchangedNames.Count -eq 0) "il file non deve essere stato toccato"
    } finally {
        Remove-Item -LiteralPath $dir -Recurse -Force -ErrorAction SilentlyContinue
    }
}

Invoke-Test "T10b - Edge aperto MA con autorizzazione esplicita: la scrittura procede" {
    $dir = New-TestDir
    $testFile = Join-Path $dir "Preferences"
    try {
        Use-WouEdgeTestPrefsFile -TestFile $testFile -InitialDocument ([PSCustomObject]@{}) -EdgeRunning $true

        Set-WouEdgePreferenceLeaf -DotPath 'browser.enable_tab_groups' -Value $false -AllowWithEdgeRunning
        $real = Get-Content -LiteralPath $testFile -Raw | ConvertFrom-Json
        Assert-Equal $false $real.browser.enable_tab_groups "con autorizzazione esplicita, la scrittura deve procedere normalmente"
    } finally {
        Remove-Item -LiteralPath $dir -Recurse -Force -ErrorAction SilentlyContinue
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
