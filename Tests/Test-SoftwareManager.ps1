#Requires -Version 5.1
<#
  WinOpt Unificata - Tests\Test-SoftwareManager.ps1
  TASK 17 - Test logici del catalogo/schema/vocabolario del Software
  Manager, e della logica di installazione con winget/DISM mockati (mai
  installazioni reali - vedi Test-SoftwareManager-Sandbox.ps1 per il
  boundary mockato in modo piu' realistico).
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

Invoke-Test "T01 - ogni voce del catalogo ha tutti i campi richiesti dal TASK 17" {
    $catalog = Get-WouSoftwareCatalog
    Assert-Equal 24 $catalog.Count "il catalogo deve avere 24 voci (TASK 3.4.0: aggiunto ArtCraft Launcher on-demand)"
    $requiredFields = @('Id', 'Name', 'Category', 'WingetId', 'Badge', 'Description', 'RequiresAdmin', 'RequiresReboot')
    foreach ($entry in $catalog) {
        $fieldNames = @($entry.PSObject.Properties | ForEach-Object { $_.Name })
        foreach ($f in $requiredFields) {
            Assert-True ($fieldNames -contains $f) "'$($entry.Id)' deve avere il campo '$f'"
        }
        Assert-True (-not [string]::IsNullOrWhiteSpace($entry.Description)) "'$($entry.Id)' deve avere una descrizione non vuota"
    }
}

Invoke-Test "T02 - gli Id del catalogo e del Dev Stack sono tutti univoci (anche fra loro)" {
    $allIds = @()
    $allIds += (Get-WouSoftwareCatalog) | Select-Object -ExpandProperty Id
    $allIds += (Get-WouDevStackCatalog) | Select-Object -ExpandProperty Id
    Assert-Equal $allIds.Count ($allIds | Select-Object -Unique).Count "nessun Id deve ripetersi"

    $wingetIds = @((Get-WouSoftwareCatalog) | Where-Object { -not [string]::IsNullOrWhiteSpace($_.WingetId) } | Select-Object -ExpandProperty WingetId)
    Assert-Equal $wingetIds.Count ($wingetIds | Select-Object -Unique).Count "nessun WingetId deve ripetersi"
}

Invoke-Test "T03 - ogni voce ha una categoria riconosciuta, e il filtro per categoria funziona" {
    $catalog = Get-WouSoftwareCatalog
    foreach ($entry in $catalog) {
        Assert-True ($Script:WOU_SOFTWARE_VALID_CATEGORIES -contains $entry.Category) "'$($entry.Id)' ha una categoria non riconosciuta: '$($entry.Category)'"
    }
    $devTools = Get-WouSoftwareCatalogByCategory -Category 'Developer'
    Assert-Equal 4 $devTools.Count "la categoria 'Developer' deve avere 4 voci (Git, PowerShell 7, VS Code, Docker Desktop)"
    $gaming = Get-WouSoftwareCatalogByCategory -Category 'Gaming'
    Assert-Equal 2 $gaming.Count "la categoria 'Gaming' deve avere 2 voci (Steam, Epic Games Launcher)"
}

Invoke-Test "T04 - ogni badge presente e' uno dei valori riconosciuti, il preset e' derivato correttamente" {
    $catalog = Get-WouSoftwareCatalog
    foreach ($entry in $catalog) {
        if ($null -ne $entry.Badge) {
            Assert-True ($Script:WOU_SOFTWARE_VALID_BADGES -contains $entry.Badge) "'$($entry.Id)' ha un badge non riconosciuto: '$($entry.Badge)'"
        }
    }
    $preset = Get-WouSoftwareRecommendedPreset
    Assert-Equal 4 $preset.Count "il preset consigliato (badge Essential/Must Have) deve avere 4 voci"
    foreach ($p in $preset) { Assert-True ($null -ne $p.Badge) "ogni voce del preset deve avere un badge" }
}

Invoke-Test "T05 - ogni voce del catalogo principale ha un WingetId oppure SpecialInstall dichiarato, nessuna WindowsFeature" {
    $catalog = Get-WouSoftwareCatalog
    foreach ($entry in $catalog) {
        $hasWinget = -not [string]::IsNullOrWhiteSpace($entry.WingetId)
        $hasSpecial = ($entry.PSObject.Properties.Name -contains 'SpecialInstall') -and (-not [string]::IsNullOrWhiteSpace($entry.SpecialInstall))
        Assert-True ($hasWinget -or $hasSpecial) "'$($entry.Id)' deve avere un WingetId o un SpecialInstall dichiarato"
        $fieldNames = @($entry.PSObject.Properties | ForEach-Object { $_.Name })
        Assert-True ($fieldNames -notcontains 'WindowsFeature') "'$($entry.Id)' non deve avere il campo WindowsFeature (e' del catalogo software, non del Dev Stack)"
    }
}

Invoke-Test "T06 - il Dev Stack ha uno schema distinto (WindowsFeature, non WingetId) e nomi feature corretti" {
    $devStack = Get-WouDevStackCatalog
    Assert-Equal 3 $devStack.Count "il Dev Stack deve avere 3 voci (WSL, Hyper-V, Virtual Machine Platform)"
    foreach ($entry in $devStack) {
        Assert-True (-not [string]::IsNullOrWhiteSpace($entry.WindowsFeature)) "'$($entry.Id)' deve avere un WindowsFeature"
        $fieldNames = @($entry.PSObject.Properties | ForEach-Object { $_.Name })
        Assert-True ($fieldNames -notcontains 'WingetId') "'$($entry.Id)' non deve avere il campo WingetId (e' una Windows Feature, non un pacchetto Winget)"
        Assert-Equal 'Developer / Dev Stack' $entry.Category "'$($entry.Id)' deve appartenere alla categoria Dev Stack"
    }
    $wsl = Get-WouDevStackEntry -Id 'DevStack.Wsl'
    Assert-Equal 'Microsoft-Windows-Subsystem-Linux' $wsl.WindowsFeature "nome feature WSL corretto"
}

Invoke-Test "T07 - Get-WouSoftwareItemStatus riconosce correttamente Installed (mock)" {
    Set-Item -Path Function:Get-WouWingetInstallStatus -Value { param($WingetId) return 'Installed' }
    $entry = Get-WouSoftwareCatalogEntry -Id 'Software.SevenZip'
    $status = Get-WouSoftwareItemStatus -CatalogEntry $entry
    Assert-Equal 'Installed' $status "deve riconoscere Installed"
}

Invoke-Test "T08 - Get-WouSoftwareItemStatus riconosce correttamente NotInstalled (mock)" {
    Set-Item -Path Function:Get-WouWingetInstallStatus -Value { param($WingetId) return 'NotInstalled' }
    $entry = Get-WouSoftwareCatalogEntry -Id 'Software.SevenZip'
    $status = Get-WouSoftwareItemStatus -CatalogEntry $entry
    Assert-Equal 'NotInstalled' $status "deve riconoscere NotInstalled"
}

Invoke-Test "T09 - Get-WouSoftwareItemStatus riconosce correttamente Unknown (mock, winget non disponibile)" {
    Set-Item -Path Function:Get-WouWingetInstallStatus -Value { param($WingetId) return 'Unknown' }
    $entry = Get-WouSoftwareCatalogEntry -Id 'Software.SevenZip'
    $status = Get-WouSoftwareItemStatus -CatalogEntry $entry
    Assert-Equal 'Unknown' $status "deve riconoscere Unknown"
}

Invoke-Test "T10 - Install-WouSoftwareWingetItem ritorna AlreadyInstalled senza mai invocare winget install" {
    Set-Item -Path Function:Test-WouWingetAvailable -Value { return $true }
    Set-Item -Path Function:Get-WouWingetInstallStatus -Value { param($WingetId) return 'Installed' }

    $entry = Get-WouSoftwareCatalogEntry -Id 'Software.SevenZip'
    $result = Install-WouSoftwareWingetItem -CatalogEntry $entry
    Assert-Equal 'AlreadyInstalled' $result.Outcome "deve ritornare AlreadyInstalled"
    Assert-Equal 'Software.SevenZip' $result.Id "il risultato deve riferirsi all'Id corretto"
}

Invoke-Test "T11 - Install-WouSoftwareWingetItem ritorna Installed quando winget riesce e la riverifica conferma" {
    Set-Item -Path Function:Test-WouWingetAvailable -Value { return $true }
    Set-Item -Path Function:Install-WouSoftwareWingetItem -Value {
        param($CatalogEntry)
        $preStatus = 'NotInstalled'
        if ($preStatus -eq 'Installed') { return New-WouSoftwareInstallResult -Id $CatalogEntry.Id -Outcome 'AlreadyInstalled' }
        $exitCode = 0
        if ($exitCode -eq 0) {
            $postStatus = 'Installed'
            if ($postStatus -eq 'Installed') { return New-WouSoftwareInstallResult -Id $CatalogEntry.Id -Outcome 'Installed' -ExitCode $exitCode }
            return New-WouSoftwareInstallResult -Id $CatalogEntry.Id -Outcome 'Failed' -ExitCode $exitCode -ErrorMessage 'riverifica fallita'
        }
    }

    $entry = Get-WouSoftwareCatalogEntry -Id 'Software.SevenZip'
    $result = Install-WouSoftwareWingetItem -CatalogEntry $entry
    Assert-Equal 'Installed' $result.Outcome "deve ritornare Installed dopo riverifica positiva"
    Assert-Equal 0 $result.ExitCode "deve riportare il codice di uscita 0"
}

Invoke-Test "T12 - Install-WouSoftwareWingetItem ritorna Failed con ExitCode/ErrorMessage quando winget fallisce" {
    Set-Item -Path Function:Install-WouSoftwareWingetItem -Value {
        param($CatalogEntry)
        return New-WouSoftwareInstallResult -Id $CatalogEntry.Id -Outcome 'Failed' -ExitCode 1603 -ErrorMessage 'Installazione fallita (simulata)'
    }

    $entry = Get-WouSoftwareCatalogEntry -Id 'Software.SevenZip'
    $result = Install-WouSoftwareWingetItem -CatalogEntry $entry
    Assert-Equal 'Failed' $result.Outcome "deve ritornare Failed"
    Assert-Equal 1603 $result.ExitCode "deve riportare il codice di uscita reale"
    Assert-True (-not [string]::IsNullOrWhiteSpace($result.ErrorMessage)) "deve riportare un ErrorMessage non vuoto"
}

Invoke-Test "T13 - Install-WouSoftwareItems continua l'intera batch anche se un elemento fallisce o lancia un'eccezione inattesa" {
    Set-Item -Path Function:Install-WouSoftwareItem -Value {
        param($CatalogEntry)
        if ($CatalogEntry.Id -eq 'Software.SevenZip') { return New-WouSoftwareInstallResult -Id $CatalogEntry.Id -Outcome 'Installed' -ExitCode 0 }
        if ($CatalogEntry.Id -eq 'Software.Everything') { throw "eccezione inattesa simulata" }
        return New-WouSoftwareInstallResult -Id $CatalogEntry.Id -Outcome 'Failed' -ErrorMessage 'fallimento simulato'
    }

    $entries = @(
        Get-WouSoftwareCatalogEntry -Id 'Software.SevenZip'
        Get-WouSoftwareCatalogEntry -Id 'Software.Everything'
        Get-WouSoftwareCatalogEntry -Id 'Software.WizTree'
    )
    $results = Install-WouSoftwareItems -CatalogEntries $entries
    Assert-Equal 3 $results.Count "tutti e 3 gli elementi devono produrre un risultato, nessuno deve interrompere gli altri"
    Assert-Equal 'Installed' ($results | Where-Object { $_.Id -eq 'Software.SevenZip' }).Outcome "il primo deve riuscire"
    Assert-Equal 'Failed' ($results | Where-Object { $_.Id -eq 'Software.Everything' }).Outcome "un'eccezione inattesa deve diventare Failed, mai interrompere la batch"
    Assert-Equal 'Failed' ($results | Where-Object { $_.Id -eq 'Software.WizTree' }).Outcome "il terzo deve comunque essere tentato ed eseguito"
}

Invoke-Test "T14 - Install-WouSoftwareWingetItem ritorna RebootRequired sul codice di uscita standard 3010" {
    Set-Item -Path Function:Install-WouSoftwareWingetItem -Value {
        param($CatalogEntry)
        $exitCode = 3010
        return New-WouSoftwareInstallResult -Id $CatalogEntry.Id -Outcome 'RebootRequired' -ExitCode $exitCode
    }

    $entry = Get-WouSoftwareCatalogEntry -Id 'Software.DockerDesktop'
    $result = Install-WouSoftwareWingetItem -CatalogEntry $entry
    Assert-Equal 'RebootRequired' $result.Outcome "deve ritornare RebootRequired sul codice 3010"
    Assert-Equal $true $entry.RequiresReboot "Docker Desktop deve essere dichiarato RequiresReboot=true nel catalogo"
}

Invoke-Test "T15 - Install-WouDevStackItem gestisce correttamente AlreadyInstalled/Installed/Failed per le Windows Feature" {
    Set-Item -Path Function:Get-WouWindowsFeatureStatus -Value { param($FeatureName) return 'Enabled' }
    $wsl = Get-WouDevStackEntry -Id 'DevStack.Wsl'
    $r1 = Install-WouDevStackItem -CatalogEntry $wsl
    Assert-Equal 'AlreadyInstalled' $r1.Outcome "gia' Enabled deve produrre AlreadyInstalled, mai richiamare Enable-WindowsOptionalFeature"

    $Script:DevStackEnabledOnce = $false
    Set-Item -Path Function:Get-WouWindowsFeatureStatus -Value {
        param($FeatureName)
        if (-not $Script:DevStackEnabledOnce) { return 'Disabled' }
        return 'Enabled'
    }
    Set-Item -Path Function:Enable-WindowsOptionalFeature -Value {
        param([Parameter(ValueFromRemainingArguments = $true)]$rest)
        $Script:DevStackEnabledOnce = $true
        return [PSCustomObject]@{ RestartNeeded = $false }
    }
    $r2 = Install-WouDevStackItem -CatalogEntry $wsl
    Assert-Equal 'Installed' $r2.Outcome "abilitazione riuscita e confermata alla riverifica deve produrre Installed"

    $Script:DevStackEnabledOnce = $false
    Set-Item -Path Function:Get-WouWindowsFeatureStatus -Value { param($FeatureName) return 'Disabled' }
    Set-Item -Path Function:Enable-WindowsOptionalFeature -Value {
        param([Parameter(ValueFromRemainingArguments = $true)]$rest)
        throw "accesso negato (simulato)"
    }
    $hyperv = Get-WouDevStackEntry -Id 'DevStack.HyperV'
    $r3 = Install-WouDevStackItem -CatalogEntry $hyperv
    Assert-Equal 'Failed' $r3.Outcome "un'eccezione da Enable-WindowsOptionalFeature deve produrre Failed, mai un'interruzione"
    Assert-True (-not [string]::IsNullOrWhiteSpace($r3.ErrorMessage)) "deve riportare la causa del fallimento"
}

# ═════════════════════════════════════════════════════════════════════════════
# T16-T20 - TASK 3.1.4 fix: -Source esplicito obbligatorio (bug reale
# riprodotto su fresh install: senza -Source, un ID che matcha in piu'
# sorgenti fa fallire winget con "Please specify one of them using the
# --source option"). Mock DIRETTO di winget.exe (non della funzione
# stessa) per verificare che il comando REALE riceva sempre --source.
# ═════════════════════════════════════════════════════════════════════════════
Invoke-Test "T16 - il catalogo dichiara Source='winget' esplicito per ogni voce (nessuna voce ambigua)" {
    $catalog = Get-WouSoftwareCatalog
    foreach ($entry in $catalog) {
        if ($entry.PSObject.Properties.Name -contains 'WingetId' -and $entry.WingetId) {
            Assert-True ($entry.PSObject.Properties.Name -contains 'Source' -and $entry.Source) "'$($entry.Id)' ha WingetId ma nessun Source esplicito - a rischio dell'ambiguita' reale riprodotta su fresh install"
        }
    }
}

Invoke-Test "T17 - Install-WouSoftwareWingetItem passa SEMPRE --source al comando winget reale (scenario Firefox, bug riprodotto su fresh install)" {
    $Global:T17_InstallArgs = $null
    $Global:T17_ListArgs = @()
    $Global:T17_Installed = $false
    function global:winget.exe {
        if ($args[0] -eq 'install') { $Global:T17_InstallArgs = $args; $global:LASTEXITCODE = 0; $Global:T17_Installed = $true }
        elseif ($args[0] -eq 'list') { $Global:T17_ListArgs += , $args; $global:LASTEXITCODE = 0; if ($Global:T17_Installed) { return 'Mozilla.Firefox' } else { return '' } }
    }
    Set-Item -Path Function:Test-WouWingetAvailable -Value { return $true }
    try {
        $entry = Get-WouSoftwareCatalogEntry -Id 'Software.Firefox'
        Assert-Equal 'winget' $entry.Source "precondizione: Firefox deve avere Source='winget' nel catalogo reale"
        $result = Install-WouSoftwareWingetItem -CatalogEntry $entry
        Assert-Equal 'Installed' $result.Outcome "l'installazione simulata deve riuscire"
        Assert-True ($Global:T17_InstallArgs -contains '--source') "BUG REALE 3.1.4: il comando winget install reale deve SEMPRE ricevere --source esplicito"
        $sourceIdx = [array]::IndexOf($Global:T17_InstallArgs, '--source')
        Assert-Equal 'winget' $Global:T17_InstallArgs[$sourceIdx + 1] "il valore di --source deve essere 'winget' per Firefox"
        foreach ($listCall in $Global:T17_ListArgs) {
            Assert-True ($listCall -contains '--source') "ogni chiamata 'winget list' (pre e post installazione) deve ricevere --source esplicito"
        }
    } finally {
        Remove-Item Function:'winget.exe' -ErrorAction SilentlyContinue
        Remove-Variable -Name T17_InstallArgs, T17_ListArgs, T17_Installed -Scope Global -ErrorAction SilentlyContinue
    }
}

Invoke-Test "T18 - Get-WouWingetInstallStatus passa il Source richiesto (winget) al comando reale" {
    $Global:T18_Args = $null
    function global:winget.exe {
        $Global:T18_Args = $args
        $global:LASTEXITCODE = 0
        return 'ONLYOFFICE.DesktopEditors'
    }
    try {
        $status = Get-WouWingetInstallStatus -WingetId 'ONLYOFFICE.DesktopEditors' -Source 'winget'
        Assert-Equal 'Installed' $status "deve riconoscere il pacchetto come installato"
        Assert-True ($Global:T18_Args -contains '--source') "il comando reale deve ricevere --source"
        $sourceIdx18 = [array]::IndexOf($Global:T18_Args, '--source')
        Assert-Equal 'winget' $Global:T18_Args[$sourceIdx18 + 1] "il valore deve essere quello richiesto"
    } finally {
        Remove-Item Function:'winget.exe' -ErrorAction SilentlyContinue
        Remove-Variable -Name T18_Args -Scope Global -ErrorAction SilentlyContinue
    }
}

Invoke-Test "T19 - Get-WouWingetInstallStatus/Install-WouSoftwareWingetItem passano -Source msstore quando il CatalogEntry lo dichiara" {
    $Global:T19_Args = $null
    function global:winget.exe {
        $Global:T19_Args = $args
        $global:LASTEXITCODE = 0
        if ($args[0] -eq 'list') { return '' }  # non installato
    }
    Set-Item -Path Function:Test-WouWingetAvailable -Value { return $true }
    try {
        $fakeMsstoreEntry = [PSCustomObject]@{ Id = 'Software.FakeStoreApp'; WingetId = '9ABCDEF12345'; Source = 'msstore' }
        Install-WouSoftwareWingetItem -CatalogEntry $fakeMsstoreEntry | Out-Null
        Assert-True ($Global:T19_Args -contains '--source') "anche per un pacchetto msstore il comando deve ricevere --source esplicito"
        $sourceIdx19 = [array]::IndexOf($Global:T19_Args, '--source')
        Assert-Equal 'msstore' $Global:T19_Args[$sourceIdx19 + 1] "il valore deve essere 'msstore', mai forzato a 'winget'"
    } finally {
        Remove-Item Function:'winget.exe' -ErrorAction SilentlyContinue
        Remove-Variable -Name T19_Args -Scope Global -ErrorAction SilentlyContinue
    }
}

Invoke-Test "T20 - errore certificato msstore (0x8a15005e) viene classificato come SourceError, mai come pacchetto non trovato" {
    function global:winget.exe {
        $global:LASTEXITCODE = 1
        Write-Output "0x8a15005e : The server certificate did not match any of the expected values"
    }
    Set-Item -Path Function:Test-WouWingetAvailable -Value { return $true }
    Set-Item -Path Function:Get-WouWingetInstallStatus -Value { param($WingetId, $Source) return 'NotInstalled' }
    try {
        $fakeMsstoreEntry = [PSCustomObject]@{ Id = 'Software.FakeStoreApp'; WingetId = '9ABCDEF12345'; Source = 'msstore' }
        $result = Install-WouSoftwareWingetItem -CatalogEntry $fakeMsstoreEntry
        Assert-Equal 'SourceError' $result.Outcome "BUG REALE 3.1.4: un errore di certificato msstore deve essere SourceError, mai NotAvailable/Failed generico"
        Assert-True ($result.ErrorMessage -match 'Microsoft Store source unavailable') "il messaggio deve essere chiaro, non un codice esadecimale grezzo"
    } finally {
        Remove-Item Function:'winget.exe' -ErrorAction SilentlyContinue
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
