#Requires -Version 5.1
<#
  WinOpt Unificata - Tests\Test-WinOpt340Features.ps1
  TASK 3.4.0 - Suite di test dedicata a tutte le modifiche, rimozioni e
  aggiunte della versione 3.4.0 (tutti i test sono isolati/mockati, nessuna
  scrittura sul sistema reale).
#>

Set-StrictMode -Version Latest
$ErrorActionPreference = 'Stop'

$WOU_ROOT = Split-Path $PSScriptRoot -Parent
. (Join-Path $WOU_ROOT 'Core\HardwareDetect.ps1')
. (Join-Path $WOU_ROOT 'Domains\Baseline01Domain.ps1')
. (Join-Path $WOU_ROOT 'Domains\ServicesDomain.ps1')
. (Join-Path $WOU_ROOT 'Domains\WindowsUIUXDomain.ps1')
. (Join-Path $WOU_ROOT 'Domains\OneDriveDomain.ps1')
. (Join-Path $WOU_ROOT 'Domains\FirefoxDomain.ps1')
. (Join-Path $WOU_ROOT 'Domains\StartupOptimizerDomain.ps1')
. (Join-Path $WOU_ROOT 'Domains\SoftwareManager.ps1')
. (Join-Path $WOU_ROOT 'Domains\EdgeCoreDomain.ps1')
. (Join-Path $WOU_ROOT 'Maintenance\CleanActions.ps1')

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

Invoke-Test "T01 - HardwareDetect 3.4.0: PC datato <8GB -> AGGRESSIVE, desktop 32GB -> BALANCED, laptop 16GB -> BALANCED" {
    $lowLaptop = [PSCustomObject]@{ CpuCores = 2; TotalRamBytes = 4GB; IsLaptop = $true; AllDisksAreSsdOrNvme = $true; AnyHddPresent = $false; DiskTypeCertain = $true }
    $r1 = Get-WouRecommendedProfile -Facts $lowLaptop
    Assert-Equal 'AGGRESSIVE' $r1.RecommendedProfile "notebook 4GB RAM deve ricevere consiglio AGGRESSIVE"

    $desktop32 = [PSCustomObject]@{ CpuCores = 8; TotalRamBytes = 32GB; IsLaptop = $false; AllDisksAreSsdOrNvme = $true; AnyHddPresent = $false; DiskTypeCertain = $true }
    $r2 = Get-WouRecommendedProfile -Facts $desktop32
    Assert-Equal 'BALANCED' $r2.RecommendedProfile "desktop 32GB RAM deve ricevere consiglio BALANCED (mai AGGRESSIVE)"

    $laptop16 = [PSCustomObject]@{ CpuCores = 6; TotalRamBytes = 16GB; IsLaptop = $true; AllDisksAreSsdOrNvme = $true; AnyHddPresent = $false; DiskTypeCertain = $true }
    $r3 = Get-WouRecommendedProfile -Facts $laptop16
    Assert-Equal 'BALANCED' $r3.RecommendedProfile "laptop 16GB RAM deve ricevere consiglio BALANCED"
}

Invoke-Test "T02 - Baseline01 3.4.0: rimossi placebo Multimedia/Cortana, aggiunti DisableSearchBoxSuggestions/SCOOBE/AccountNotifications, Copilot in tutti i profili" {
    $names = @((Get-WouBaseline01RawTable).Name)
    foreach ($removed in @('Multimedia.NetworkThrottlingIndex', 'Multimedia.SystemResponsiveness', 'Search.AllowCortana', 'Search.DisableWebSearch', 'Search.BingSearchEnabled')) {
        Assert-True ($names -notcontains $removed) "'$removed' deve essere stato rimosso"
    }
    foreach ($added in @('Search.DisableSearchBoxSuggestions', 'Privacy.ScoobeSystemSetting', 'StartMenu.AccountNotifications')) {
        Assert-True ($names -contains $added) "'$added' deve essere presente in Baseline01"
    }
    $schema = Get-WouBaseline01DesiredStateSchema
    foreach ($p in @('PERFORMANCE', 'BALANCED', 'AGGRESSIVE')) {
        Assert-Equal 'Managed' $schema['Copilot.RemoveAppUser'][$p].ManagementState "Copilot.RemoveAppUser deve essere Managed in $p"
        Assert-Equal 1 $schema['Copilot.RemoveAppUser'][$p].Value "Copilot.RemoveAppUser deve essere 1 in $p"
    }
}

Invoke-Test "T03 - Services 3.4.0: DPS e PcaSvc Unmanaged in BALANCED/PERFORMANCE, Disabled/Stopped solo in AGGRESSIVE" {
    $schema = Get-WouServicesDesiredStateSchema
    foreach ($svc in @('DPS', 'PcaSvc')) {
        Assert-Equal 'Unmanaged' $schema["Svc.$svc.StartType"]['BALANCED'].ManagementState "$svc StartType deve essere Unmanaged in BALANCED"
        Assert-Equal 'Unmanaged' $schema["Svc.$svc.StartType"]['PERFORMANCE'].ManagementState "$svc StartType deve essere Unmanaged in PERFORMANCE"
        Assert-Equal 'Managed'   $schema["Svc.$svc.StartType"]['AGGRESSIVE'].ManagementState "$svc StartType deve essere Managed in AGGRESSIVE"
        Assert-Equal 'Disabled'  $schema["Svc.$svc.StartType"]['AGGRESSIVE'].Value "$svc StartType deve essere Disabled in AGGRESSIVE"
        Assert-Equal 'Stopped'   $schema["Svc.$svc.Status"]['AGGRESSIVE'].Value "$svc Status deve essere Stopped in AGGRESSIVE"
    }
}

Invoke-Test "T04 - CleanActions 3.4.0: nuove categorie CLI native presenti e mock Execute funzionante" {
    $catalog = Get-WouCleanCategoryCatalog
    $ids = @($catalog | Select-Object -ExpandProperty Id)
    foreach ($expectedId in @('CleanWingetCache', 'FlushDnsCache', 'CleanDirectXShaderCache', 'CleanCrashDumps', 'CleanDismComponentStore', 'CleanDiskNative', 'OptimizeSystemVolume', 'CleanDismResetBase')) {
        Assert-True ($ids -contains $expectedId) "categoria Clean '$expectedId' deve essere presente"
    }
    $resetBase = $catalog | Where-Object { $_.Id -eq 'CleanDismResetBase' }
    Assert-Equal $true $resetBase.IsAdvanced "CleanDismResetBase deve essere IsAdvanced"
    Assert-Equal $false $resetBase.DefaultSelected "CleanDismResetBase non deve mai essere DefaultSelected"

    Set-Item -Path Function:Invoke-WouNativeToolProcess -Value {
        param([string]$FilePath, [string[]]$ArgumentList = @())
        return [PSCustomObject]@{ Output = "Mock OK ($FilePath)"; ExitCode = 0 }
    }
    try {
        $rDns = Invoke-WouCleanCategoryExecute -CategoryId 'FlushDnsCache'
        Assert-Equal 'Success' $rDns.Status "FlushDnsCache mock deve riuscire"
        $rDism = Invoke-WouCleanCategoryExecute -CategoryId 'CleanDismComponentStore'
        Assert-Equal 'Success' $rDism.Status "CleanDismComponentStore mock deve riuscire"
    } finally {
        . (Join-Path $WOU_ROOT 'Maintenance\Actions.ps1')
    }
}

Invoke-Test "T05 - OneDrive 3.4.0: Invoke-WouOneDriveUninstall gestisce AlreadyUninstalled senza errori" {
    Set-Item -Path Function:Test-WouOneDriveExecutablePresent -Value { return $false }
    Set-Item -Path Function:Set-WouRegistryValue -Value { param([Parameter(ValueFromRemainingArguments = $true)]$r) }
    Set-Item -Path Function:Set-WouOneDriveExplorerPinState -Value { param([bool]$Pinned) }
    try {
        $res = Invoke-WouOneDriveUninstall
        Assert-Equal 'Uninstall' $res.Phase "Phase deve essere Uninstall"
        Assert-Equal 'AlreadyUninstalled' $res.Result "se assente deve ritornare AlreadyUninstalled"
        Assert-Equal $false $res.ExecutablePresent "ExecutablePresent deve essere false"
    } finally {
        . (Join-Path $WOU_ROOT 'Domains\WindowsBaselineDomain.ps1')
        . (Join-Path $WOU_ROOT 'Domains\OneDriveDomain.ps1')
    }
}

Invoke-Test "T06 - SoftwareManager 3.4.0: ArtCraft Launcher nel catalogo, rimovibile, detection mock" {
    $entry = Get-WouSoftwareCatalogEntry -Id 'Software.ArtCraftLauncher'
    Assert-True ($null -ne $entry) "Software.ArtCraftLauncher deve esistere nel catalogo"
    Assert-Equal 'Office' $entry.Category "ArtCraft Launcher deve appartenere alla categoria Office"
    Assert-Equal 'ArtCraftLauncher' $entry.SpecialInstall "SpecialInstall deve essere ArtCraftLauncher"
    Assert-Equal $true (Test-WouSoftwareRemovable -CatalogEntry $entry) "ArtCraft Launcher deve essere rimovibile"

    Set-Item -Path Function:Get-WouArtCraftUninstallEntry -Value { return [PSCustomObject]@{ DisplayName = 'ArtCraft Launcher'; UninstallString = 'MsiExec.exe /X{11111111-2222-3333-4444-555555555555}' } }
    try {
        Assert-Equal 'Installed' (Get-WouSoftwareItemStatus -CatalogEntry $entry) "deve rilevare Installed quando presente nel registro Uninstall"
    } finally {
        . (Join-Path $WOU_ROOT 'Domains\SoftwareManager.ps1')
    }
}

Invoke-Test "T07 - StartupOptimizer 3.4.0: Set-WouStartupEntryState rifiuta sempre voci Protected" {
    $protectedEntry = [PSCustomObject]@{ Name = 'SecurityHealth'; SourceType = 'RegistryRun'; Hive = 'HKLM'; RunPath = 'x'; ApprovedSubkey = 'Run'; Status = 'Enabled'; Protected = $true; Candidate = $false }
    $res = Set-WouStartupEntryState -Entry $protectedEntry -DesiredState 'Disabled'
    Assert-Equal 'Protected' $res.Outcome "una voce protetta deve sempre essere rifiutata con Protected"
}

Invoke-Test "T08 - Firefox 3.4.0: Stop-WouFirefoxProcess usa chiusura educata CloseMainWindow prima del fallback" {
    $ffCode = Get-Content -LiteralPath (Join-Path $WOU_ROOT 'Domains\FirefoxDomain.ps1') -Raw
    Assert-True ($ffCode -match 'CloseMainWindow\(\)') "Stop-WouFirefoxProcess deve tentare CloseMainWindow prima del kill forzato"
}

Invoke-Test "T09 - EdgeCore 3.4.0: NetworkPredictionOptions=2 in tutti i profili, SleepingTabsTimeout=300 solo in AGGRESSIVE" {
    $schema = Get-WouEdgeCoreDesiredStateSchema
    foreach ($p in @('PERFORMANCE', 'BALANCED', 'AGGRESSIVE')) {
        Assert-Equal 'Managed' $schema['Edge.NetworkPrediction'][$p].ManagementState "NetworkPrediction deve essere Managed in $p"
        Assert-Equal 2 $schema['Edge.NetworkPrediction'][$p].Value "NetworkPredictionOptions deve essere 2 (Never) in $p"
    }
    Assert-Equal 'Unmanaged' $schema['Edge.SleepingTabsTimeout']['PERFORMANCE'].ManagementState "SleepingTabsTimeout deve restare Unmanaged in PERFORMANCE"
    Assert-Equal 'Unmanaged' $schema['Edge.SleepingTabsTimeout']['BALANCED'].ManagementState "SleepingTabsTimeout deve restare Unmanaged in BALANCED"
    Assert-Equal 'Managed'   $schema['Edge.SleepingTabsTimeout']['AGGRESSIVE'].ManagementState "SleepingTabsTimeout deve essere Managed in AGGRESSIVE"
    Assert-Equal 300         $schema['Edge.SleepingTabsTimeout']['AGGRESSIVE'].Value "SleepingTabsTimeout deve essere 300s (5 minuti) in AGGRESSIVE"
}

Write-Host ""
Write-Host ("Totale: {0} | Superati: {1} | Falliti: {2}" -f $Script:TestsRun, $Script:TestsPassed, $Script:TestsFailed)
if ($Script:TestsFailed -gt 0) { exit 1 }
exit 0
