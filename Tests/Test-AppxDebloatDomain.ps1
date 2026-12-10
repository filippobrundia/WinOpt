#Requires -Version 5.1
<#
  WinOpt - Tests\Test-AppxDebloatDomain.ps1

  TASK 3.1 delta - Test logici del dominio AppxDebloatDomain.ps1. I
  cmdlet reali (Get-AppxPackage, Get-AppxProvisionedPackage,
  Remove-AppxPackage, Remove-AppxProvisionedPackage) non esistono fuori
  da Windows - qui vengono ridefiniti come funzioni fittizie che
  simulano uno stato in memoria, stesso principio gia' validato per
  winget.exe in Test-SoftwareManager (mock del confine esterno, mai
  della logica sotto test).
#>

$ErrorActionPreference = 'Stop'
$WOU_ROOT = Split-Path -Path $PSScriptRoot -Parent
. (Join-Path $WOU_ROOT 'Domains\AppxDebloatDomain.ps1')

$Script:TestsRun = 0
$Script:TestsPassed = 0
$Script:TestsFailed = 0
$Script:FailedNames = @()

function Invoke-Test {
    param([string]$Name, [scriptblock]$Body)
    $Script:TestsRun++
    Write-Host "[TEST] $Name"
    try {
        & $Body
        $Script:TestsPassed++
        Write-Host "  PASS" -ForegroundColor Green
    } catch {
        $Script:TestsFailed++
        $Script:FailedNames += $Name
        Write-Host "  FAIL: $($_.Exception.Message)" -ForegroundColor Red
    }
}

function Assert-True { param($Condition, $Message) if (-not $Condition) { throw "ASSERT FALSE: $Message" } }
function Assert-Equal { param($Expected, $Actual, $Message) if ($Expected -ne $Actual) { throw "ASSERT EQUAL FAILED: $Message (atteso='$Expected' effettivo='$Actual')" } }

function New-FakeAppxSystem {
    <# $InstalledPatterns/$ProvisionedPatterns: pattern (Nome AppX
       fittizio) presenti come installati/provisioned all'inizio.
       RemoveShouldFail: se true, Remove-AppxPackage/
       Remove-AppxProvisionedPackage lanciano un'eccezione, mai
       rimuovendo nulla dallo stato. #>
    param(
        [string[]]$InstalledNames = @(),
        [string[]]$ProvisionedNames = @(),
        [bool]$RemoveShouldFail = $false,
        [bool]$VerifyStaysPresent = $false
    )
    $installed = New-Object System.Collections.Generic.List[string]
    $provisioned = New-Object System.Collections.Generic.List[string]
    foreach ($n in $InstalledNames) { $installed.Add($n) }
    foreach ($n in $ProvisionedNames) { $provisioned.Add($n) }

    return [PSCustomObject]@{ Installed = $installed; Provisioned = $provisioned; RemoveShouldFail = $RemoveShouldFail; VerifyStaysPresent = $VerifyStaysPresent }
}

# ═════════════════════════════════════════════════════════════════════════════
# T01 - Catalogo
# ═════════════════════════════════════════════════════════════════════════════
Invoke-Test "T01 - il catalogo ha 41 voci reali (fonte legacy verbatim), nomi univoci, 32 Core di default" {
    $catalog = Get-WouAppxDebloatCatalogRawTable
    Assert-Equal 41 $catalog.Count "il catalogo deve avere esattamente 41 voci (30 broad baseline + 1 delta ULTRA reale Microsoft.Todos, alcune con piu' pattern)"
    $names = $catalog | Select-Object -ExpandProperty Name
    Assert-Equal $names.Count ($names | Select-Object -Unique).Count "nomi univoci"

    $core = Get-WouAppxDebloatDefaultCatalog
    Assert-Equal 32 $core.Count "devono essere 32 le voci Core (rimosse di default)"
    foreach ($c in $core) { Assert-Equal 'Core' $c.FeaturePack "'$($c.Name)' nel catalogo di default deve essere FeaturePack=Core" }
}

Invoke-Test "T02 - i feature pack opzionali (Gaming/Phone-CrossDevice/Remote Assistance) NON sono nel catalogo di default" {
    $core = Get-WouAppxDebloatDefaultCatalog
    $optionalPacks = @('Gaming', 'Phone/Cross-device', 'Remote Assistance')
    foreach ($c in $core) {
        Assert-True ($c.FeaturePack -notin $optionalPacks) "'$($c.Name)' e' un feature pack opzionale, non deve comparire nel catalogo di default"
    }
}

# ═════════════════════════════════════════════════════════════════════════════
# T03 - Protezione strutturale
# ═════════════════════════════════════════════════════════════════════════════
Invoke-Test "T03 - i pattern strutturalmente protetti (Store/Edge/WebView2/Defender/winget/framework) sono rilevati" {
    $protectedCandidates = @('Microsoft.WindowsStore*', 'Microsoft.MicrosoftEdge*', 'Microsoft.Edge*', '*WebView2*', 'Microsoft.SecHealthUI*', 'Microsoft.DesktopAppInstaller*', 'Microsoft.VCLibs*', 'Microsoft.UI.Xaml*', 'Microsoft.WindowsAppRuntime*')
    foreach ($p in $protectedCandidates) {
        Assert-True (Test-WouAppxPatternProtected -Pattern $p) "'$p' deve essere rilevato come protetto"
    }
}

Invoke-Test "T04 - nessuna voce del catalogo reale (default o feature pack) risulta erroneamente protetta" {
    $catalog = Get-WouAppxDebloatCatalogRawTable
    foreach ($entry in $catalog) {
        Assert-True (-not (Test-WouAppxPatternProtected -Pattern $entry.Pattern)) "'$($entry.Name)' ($($entry.Pattern)) non deve risultare protetto - altrimenti sarebbe un bug nella blacklist stessa"
    }
}

Invoke-Test "T05 - Remove-WouAppxByPattern rifiuta SEMPRE un pattern protetto, anche se passato direttamente (bypassando il catalogo)" {
    $result = Remove-WouAppxByPattern -Name 'Edge (tentativo diretto)' -Pattern 'Microsoft.MicrosoftEdge*'
    Assert-Equal 'Protected' $result.Outcome "un pattern protetto deve sempre risultare Protected, mai rimosso"
}

# ═════════════════════════════════════════════════════════════════════════════
# T06-T09 - Remove-WouAppxByPattern: check-then-act, Verify, Outcome
# ═════════════════════════════════════════════════════════════════════════════
Invoke-Test "T06 - pattern assente (ne installato ne provisioned) = AlreadyRemoved, NESSUNA chiamata a Remove" {
    $sys = New-FakeAppxSystem
    function Get-AppxPackage { param([switch]$AllUsers, $Name, $ErrorAction) @() }
    function Get-AppxProvisionedPackage { param([switch]$Online, $ErrorAction) @() }
    $Script:T06RemoveCalled = $false
    function Remove-AppxPackage { param($Package, [switch]$AllUsers, $ErrorAction) $Script:T06RemoveCalled = $true }
    try {
        $result = Remove-WouAppxByPattern -Name 'App fittizia' -Pattern 'Fake.App*'
        Assert-Equal 'AlreadyRemoved' $result.Outcome "assente in entrambe le forme deve essere AlreadyRemoved"
        Assert-True (-not $Script:T06RemoveCalled) "Remove-AppxPackage non deve mai essere chiamato se gia' assente"
    } finally {
        Remove-Item Function:Get-AppxPackage, Function:Get-AppxProvisionedPackage, Function:Remove-AppxPackage -ErrorAction SilentlyContinue
        Remove-Item Variable:T06RemoveCalled -ErrorAction SilentlyContinue
    }
}

Invoke-Test "T07 - pattern presente (installato) viene rimosso e la riverifica conferma l'assenza = Removed" {
    $state = @{ Present = $true }
    function Get-AppxPackage {
        param([switch]$AllUsers, $Name, $ErrorAction)
        if ($state.Present) { return @([PSCustomObject]@{ PackageFullName = 'Fake.App_1.0.0.0_x64__abc' }) }
        return @()
    }
    function Get-AppxProvisionedPackage { param([switch]$Online, $ErrorAction) @() }
    function Remove-AppxPackage { param($Package, [switch]$AllUsers, $ErrorAction) $state.Present = $false }
    try {
        $result = Remove-WouAppxByPattern -Name 'App fittizia' -Pattern 'Fake.App*'
        Assert-Equal 'Removed' $result.Outcome "presente poi rimosso con successo deve essere Removed"
    } finally {
        Remove-Item Function:Get-AppxPackage, Function:Get-AppxProvisionedPackage, Function:Remove-AppxPackage -ErrorAction SilentlyContinue
    }
}

Invoke-Test "T08 - il comando di rimozione lancia un'eccezione = Failed, mai un successo dichiarato" {
    function Get-AppxPackage { param([switch]$AllUsers, $Name, $ErrorAction) @([PSCustomObject]@{ PackageFullName = 'Fake.App_1.0.0.0_x64__abc' }) }
    function Get-AppxProvisionedPackage { param([switch]$Online, $ErrorAction) @() }
    function Remove-AppxPackage { param($Package, [switch]$AllUsers, $ErrorAction) throw "rimozione fittizia fallita" }
    try {
        $result = Remove-WouAppxByPattern -Name 'App fittizia' -Pattern 'Fake.App*'
        Assert-Equal 'Failed' $result.Outcome "un'eccezione durante la rimozione deve produrre Failed"
        Assert-True (-not [string]::IsNullOrEmpty($result.ErrorMessage)) "Failed deve riportare il motivo"
    } finally {
        Remove-Item Function:Get-AppxPackage, Function:Get-AppxProvisionedPackage, Function:Remove-AppxPackage -ErrorAction SilentlyContinue
    }
}

Invoke-Test "T09 - il comando di rimozione completa SENZA eccezioni ma il pacchetto risulta ancora presente alla riverifica = Failed (mai un successo sulla sola assenza di errori)" {
    function Get-AppxPackage { param([switch]$AllUsers, $Name, $ErrorAction) @([PSCustomObject]@{ PackageFullName = 'Fake.App_1.0.0.0_x64__abc' }) }
    function Get-AppxProvisionedPackage { param([switch]$Online, $ErrorAction) @() }
    function Remove-AppxPackage { param($Package, [switch]$AllUsers, $ErrorAction) }  # non lancia, ma non cambia nulla
    try {
        $result = Remove-WouAppxByPattern -Name 'App fittizia' -Pattern 'Fake.App*'
        Assert-Equal 'Failed' $result.Outcome "ancora presente alla riverifica, pur senza eccezioni, deve essere Failed"
    } finally {
        Remove-Item Function:Get-AppxPackage, Function:Get-AppxProvisionedPackage, Function:Remove-AppxPackage -ErrorAction SilentlyContinue
    }
}

Invoke-Test "T10 - la lettura fallisce (eccezione durante Get-AppxPackage) = ReadError, mai confuso con AlreadyRemoved" {
    function Get-AppxPackage { param([switch]$AllUsers, $Name, $ErrorAction) throw "lettura fittizia fallita" }
    function Get-AppxProvisionedPackage { param([switch]$Online, $ErrorAction) @() }
    try {
        $result = Remove-WouAppxByPattern -Name 'App fittizia' -Pattern 'Fake.App*'
        Assert-Equal 'ReadError' $result.Outcome "un errore di lettura vero non deve mai essere scambiato per assenza"
    } finally {
        Remove-Item Function:Get-AppxPackage, Function:Get-AppxProvisionedPackage -ErrorAction SilentlyContinue
    }
}

# ═════════════════════════════════════════════════════════════════════════════
# T11 - Invoke-WouAppxDebloat: aggregazione
# ═════════════════════════════════════════════════════════════════════════════
Invoke-Test "T11 - Invoke-WouAppxDebloat applica tutto il catalogo Core reale e produce un riepilogo coerente (tutte le voci elaborate)" {
    function Get-AppxPackage { param([switch]$AllUsers, $Name, $ErrorAction) @() }
    function Get-AppxProvisionedPackage { param([switch]$Online, $ErrorAction) @() }
    try {
        $run = Invoke-WouAppxDebloat
        Assert-Equal 32 $run.Results.Count "devono essere elaborate tutte e 32 le voci Core"
        Assert-Equal 32 $run.Summary.Total "il riepilogo Total deve coincidere col numero di voci"
        Assert-Equal 32 $run.Summary.AlreadyRemoved "con tutto assente (fake system vuoto), tutte le voci devono risultare AlreadyRemoved"
        Assert-Equal 0 $run.Summary.Failed "nessun fallimento atteso in questo scenario"
        Assert-Equal 0 $run.Summary.Protected "nessuna voce del catalogo Core deve mai risultare Protected (sarebbe un bug nella blacklist)"
    } finally {
        Remove-Item Function:Get-AppxPackage, Function:Get-AppxProvisionedPackage -ErrorAction SilentlyContinue
    }
}

# ═════════════════════════════════════════════════════════════════════════════
# REPORT FINALE
# ═════════════════════════════════════════════════════════════════════════════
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
