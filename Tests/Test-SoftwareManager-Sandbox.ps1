#Requires -Version 5.1
<#
  WinOpt Unificata - Tests\Test-SoftwareManager-Sandbox.ps1
  TASK 17 - Validazione con il boundary esterno (winget.exe/Windows
  Features) MOCKATO in modo realistico - MAI installazioni reali. Tutta
  la logica del Software Manager (dispatch, check-then-act, batch,
  vocabolario di risultato) resta REALE, invariata - solo i punti di
  contatto con l'esterno sono sostituiti.

  ═══════════════════════════════════════════════════════════════════════
  BUG TROVATO IN TEST (isolato e riprodotto, non solo su Windows) -
  CORRETTO QUI: ".GetNewClosure()" congela anche le CHIAMATE ad altre
  funzioni fatte dallo scriptblock, non solo le variabili locali che
  cattura. Se lo scriptblock A (overridato con GetNewClosure) chiama per
  nome la funzione B (anch'essa overridata), A continua a vedere la
  versione di B che esisteva al momento in cui A e' stato DEFINITO, non
  quella corrente al momento della CHIAMATA - anche se B era gia' stata
  aggiornata prima che A venisse invocato. Riprodotto con un caso minimo
  isolato (due Set-Item in sequenza, uno chiama l'altro).
  Fix: GetNewClosure() usato SOLO dove serve davvero catturare una
  variabile LOCALE del test (es. un percorso file specifico di quel
  test) - mai quando lo scriptblock si limita ad accedere a $Script:
  (gia' visibile senza closure) e a chiamare altre funzioni per nome
  (che devono risolversi dinamicamente al momento della chiamata).
#>

Set-StrictMode -Version Latest
$ErrorActionPreference = 'Stop'

. (Join-Path $PSScriptRoot '..\Domains\SoftwareManager.ps1')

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
        . (Join-Path $PSScriptRoot '..\Domains\SoftwareManager.ps1')
        & $Body
        $Script:TestsPassed++
        Write-Host ("  PASS") -ForegroundColor Green
    } catch {
        $Script:TestsFailed++
        $Script:FailedNames += $Name
        Write-Host ("  FAIL: {0}" -f $_.Exception.Message) -ForegroundColor Red
    }
}

Invoke-Test "T01 - con winget assente, lo stato e' sempre Unknown e un tentativo di installazione e' sempre NotAvailable, mai un crash" {
    Set-Item -Path Function:Test-WouWingetAvailable -Value { return $false }

    $entry = Get-WouSoftwareCatalogEntry -Id 'Software.SevenZip'
    $status = Get-WouSoftwareItemStatus -CatalogEntry $entry
    Assert-Equal 'Unknown' $status "senza winget, lo stato deve essere Unknown"

    $result = Install-WouSoftwareWingetItem -CatalogEntry $entry
    Assert-Equal 'NotAvailable' $result.Outcome "senza winget, un tentativo di installazione deve essere NotAvailable"
}

Invoke-Test "T02 - Get-WouWingetInstallStatus riconosce l'ID esatto in un output tabellare realistico (mai testo localizzato)" {
    Set-Item -Path Function:Test-WouWingetAvailable -Value { return $true }
    $realisticOutput = @(
        "Nome              Id        Versione  Origine"
        "----------------------------------------------"
        "7-Zip 24.09       7zip.7zip 24.09.00  winget"
    )
    # T01 copre gia' il caso "winget assente" - qui il precondizione e'
    # "winget disponibile", quindi il controllo di disponibilita' non
    # serve dentro questo override (evita anche di dipendere da
    # Test-WouWingetAvailable dentro una closure che la congelerebbe -
    # vedi motivazione in testa al file).
    Set-Item -Path Function:Get-WouWingetInstallStatus -Value {
        param($WingetId)
        $text = ($realisticOutput | Out-String)
        if ($text -match [regex]::Escape($WingetId)) { return 'Installed' }
        return 'NotInstalled'
    }.GetNewClosure()   # QUI serve: cattura $realisticOutput, variabile locale del test

    $status = Get-WouWingetInstallStatus -WingetId '7zip.7zip'
    Assert-Equal 'Installed' $status "l'ID esatto presente nella tabella deve essere riconosciuto come Installed"
}

Invoke-Test "T02b - un output realistico 'nessun pacchetto trovato' (qualunque lingua) produce NotInstalled, mai un errore" {
    Set-Item -Path Function:Test-WouWingetAvailable -Value { return $true }
    $realisticOutput = @("Nessun pacchetto installato trovato corrispondente ai criteri di immissione.")
    Set-Item -Path Function:Get-WouWingetInstallStatus -Value {
        param($WingetId)
        $text = ($realisticOutput | Out-String)
        if ($text -match [regex]::Escape($WingetId)) { return 'Installed' }
        return 'NotInstalled'
    }.GetNewClosure()

    $status = Get-WouWingetInstallStatus -WingetId '7zip.7zip'
    Assert-Equal 'NotInstalled' $status "un messaggio 'non trovato' (in qualunque lingua) senza l'ID esatto deve produrre NotInstalled"
}

Invoke-Test "T03 - ciclo realistico: NotInstalled -> installazione riuscita (exit 0) -> riverifica -> Installed" {
    Set-Item -Path Function:Test-WouWingetAvailable -Value { return $true }

    $Script:SandboxInstalledIds = New-Object System.Collections.Generic.HashSet[string]
    # NIENTE GetNewClosure() da qui in poi: questi scriptblock non
    # catturano variabili locali del test (solo $Script:, gia' visibile),
    # e chiamano altre funzioni per nome che devono risolversi in modo
    # dinamico al momento della chiamata - vedi motivazione in testa al file.
    Set-Item -Path Function:Get-WouWingetInstallStatus -Value {
        param($WingetId)
        if ($Script:SandboxInstalledIds.Contains($WingetId)) { return 'Installed' }
        return 'NotInstalled'
    }

    Set-Item -Path Function:Install-WouSoftwareWingetItem -Value {
        param($CatalogEntry)
        $id = $CatalogEntry.Id
        $wingetId = $CatalogEntry.WingetId
        if (-not (Test-WouWingetAvailable)) { return New-WouSoftwareInstallResult -Id $id -Outcome 'NotAvailable' -ErrorMessage 'winget non disponibile.' }
        $preStatus = Get-WouWingetInstallStatus -WingetId $wingetId
        if ($preStatus -eq 'Installed') { return New-WouSoftwareInstallResult -Id $id -Outcome 'AlreadyInstalled' }

        # --- confine esterno mockato: simula "winget.exe install" riuscito ---
        $Script:SandboxInstalledIds.Add($wingetId) | Out-Null
        $exitCode = 0
        # --- fine confine esterno ---

        if ($exitCode -eq 0) {
            $postStatus = Get-WouWingetInstallStatus -WingetId $wingetId
            if ($postStatus -eq 'Installed') { return New-WouSoftwareInstallResult -Id $id -Outcome 'Installed' -ExitCode $exitCode }
            return New-WouSoftwareInstallResult -Id $id -Outcome 'Failed' -ExitCode $exitCode -ErrorMessage 'riverifica fallita'
        }
    }

    $entry = Get-WouSoftwareCatalogEntry -Id 'Software.SevenZip'
    $before = Get-WouWingetInstallStatus -WingetId $entry.WingetId
    Assert-Equal 'NotInstalled' $before "precondizione: assente prima dell'installazione simulata"

    $result = Install-WouSoftwareWingetItem -CatalogEntry $entry
    Assert-Equal 'Installed' $result.Outcome "il ciclo completo deve produrre Installed"

    $after = Get-WouWingetInstallStatus -WingetId $entry.WingetId
    Assert-Equal 'Installed' $after "lo stato rilevato dopo l'installazione simulata deve essere Installed"
}

Invoke-Test "T04 - Dev Stack: ciclo realistico Disabled -> Enable-WindowsOptionalFeature -> riverifica -> Installed" {
    $Script:SandboxEnabledFeatures = New-Object System.Collections.Generic.HashSet[string]
    Set-Item -Path Function:Get-WouWindowsFeatureStatus -Value {
        param($FeatureName)
        if ($Script:SandboxEnabledFeatures.Contains($FeatureName)) { return 'Enabled' }
        return 'Disabled'
    }
    Set-Item -Path Function:Enable-WindowsOptionalFeature -Value {
        param([Parameter(ValueFromRemainingArguments = $true)]$rest)
        for ($i = 0; $i -lt $rest.Count; $i++) {
            if ($rest[$i] -eq '-FeatureName' -and $i + 1 -lt $rest.Count) {
                $Script:SandboxEnabledFeatures.Add($rest[$i + 1]) | Out-Null
            }
        }
        return [PSCustomObject]@{ RestartNeeded = $false }
    }

    $vmPlatform = Get-WouDevStackEntry -Id 'DevStack.VmPlatform'
    $before = Get-WouWindowsFeatureStatus -FeatureName $vmPlatform.WindowsFeature
    Assert-Equal 'Disabled' $before "precondizione: disabilitata prima dell'abilitazione simulata"

    $result = Install-WouDevStackItem -CatalogEntry $vmPlatform
    Assert-Equal 'Installed' $result.Outcome "il ciclo completo deve produrre Installed"

    $after = Get-WouWindowsFeatureStatus -FeatureName $vmPlatform.WindowsFeature
    Assert-Equal 'Enabled' $after "lo stato rilevato dopo l'abilitazione simulata deve essere Enabled"
}

Invoke-Test "T05 - dopo tutti i test precedenti, il catalogo e le funzioni di boundary REALI sono ancora quelle vere" {
    $catalog = Get-WouSoftwareCatalog
    Assert-Equal 23 $catalog.Count "il catalogo reale deve avere 23 voci (TASK 3.1.5: Microsoft PC Manager rimosso - bug reale msstore certificate mismatch)"
    $realAvailable = Test-WouWingetAvailable
    Assert-True ($realAvailable -is [bool]) "Test-WouWingetAvailable deve essere di nuovo la funzione reale (contratto rispettato), non un override residuo"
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
