#Requires -Version 5.1
<#
  WinOpt Unificata - Tests\Test-DomainOwnership.ps1
  TASK 16 - Verifica automatica che nessuna proprieta' sia gestita da due
  domini contemporaneamente, fra:
    - Baseline01Domain (TASK 10)
    - EdgeCoreDomain (TASK 15)
    - WindowsUIUXDomain (TASK 16)
    - EdgeUIUXDomain (TASK 16)
    - OneDriveDomain (TASK 21B-E, aggiunto - solo la parte a registro
      partecipa al controllo di sovrapposizione fisica Hive+Path+
      ValueName; le proprieta' Service/Task non hanno un equivalente di
      registro con cui potrebbero mai collidere)

  Copertura deliberatamente limitata a questi 5 domini, coerente con
  l'elenco esplicito del TASK 16 (poi esteso nel TASK 21B-E) - vedi
  Domains\WindowsUIUXDomain.ps1 per la nota sul "pilota" del TASK 9
  (WindowsBaselineDomain.ps1), considerato ritirato e non incluso qui.

  I domini basati su registro (Baseline01Domain/EdgeCoreDomain/
  WindowsUIUXDomain) sono confrontati per collisione su Hive+Path+
  ValueName - l'identita' reale di una proprieta' di registro, non il nome
  interno WinOpt (due domini potrebbero teoricamente usare nomi diversi
  per riferirsi allo stesso valore fisico: e' quello che conta davvero).
  EdgeUIUXDomain (JSON, non registro) non puo' per costruzione
  sovrapporsi a nessuno dei tre - verificato solo al proprio interno
  (DotPath duplicati).
#>

Set-StrictMode -Version Latest
$ErrorActionPreference = 'Stop'

. (Join-Path $PSScriptRoot '..\Domains\Baseline01Domain.ps1')
. (Join-Path $PSScriptRoot '..\Domains\EdgeCoreDomain.ps1')
. (Join-Path $PSScriptRoot '..\Domains\WindowsUIUXDomain.ps1')
. (Join-Path $PSScriptRoot '..\Domains\EdgeUIUXDomain.ps1')
. (Join-Path $PSScriptRoot '..\Domains\OneDriveDomain.ps1')
. (Join-Path $PSScriptRoot '..\Domains\FirefoxDomain.ps1')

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

function Get-WouRegistryDomainIdentityKeys {
    <# Restituisce l'elenco di identita' fisiche (Hive|Path|ValueName, tutto
       minuscolo per un confronto case-insensitive - il registro di Windows
       stesso e' case-insensitive sui nomi) di un manifest in formato
       Baseline01/EdgeCore/WindowsUIUX (Hive/Path/ValueName). #>
    param([object[]]$Manifest)
    return @($Manifest | ForEach-Object {
        "{0}|{1}|{2}" -f $_.Hive.ToLowerInvariant(), $_.Path.ToLowerInvariant(), $_.ValueName.ToLowerInvariant()
    })
}

function Find-WouOwnershipOverlap {
    <# Confronta N insiemi di identita' (uno per dominio, con etichetta) e
       ritorna un elenco di collisioni: { Identity; Domains } per ogni
       identita' rivendicata da piu' di un dominio. #>
    param([hashtable]$DomainIdentitySets)   # DomainName -> string[] identities

    $owner = @{}   # identity -> lista domini che la rivendicano
    foreach ($domainName in $DomainIdentitySets.Keys) {
        foreach ($identity in $DomainIdentitySets[$domainName]) {
            if (-not $owner.ContainsKey($identity)) { $owner[$identity] = New-Object System.Collections.Generic.List[string] }
            $owner[$identity].Add($domainName)
        }
    }
    $overlaps = @()
    foreach ($identity in $owner.Keys) {
        if ($owner[$identity].Count -gt 1) {
            $overlaps += [PSCustomObject]@{ Identity = $identity; Domains = @($owner[$identity]) }
        }
    }
    # BUG TROVATO IN TEST: un array PowerShell vuoto restituito tramite
    # "return" collassa a $null invece di restare un array vuoto (stesso
    # pattern gia' incontrato piu' volte in questo progetto) - avvolgerlo
    # in @(...) al momento del return garantisce che il chiamante riceva
    # sempre un vero array, anche con zero elementi.
    return @($overlaps)
}

# ═════════════════════════════════════════════════════════════════════════════
# T01 - Nessun overlap fra i 3 domini basati su registro
# ═════════════════════════════════════════════════════════════════════════════
Invoke-Test "T01 - Baseline01Domain, EdgeCoreDomain, WindowsUIUXDomain e OneDriveDomain (parte registro) non condividono nessuna proprieta' di registro (Hive+Path+ValueName)" {
    $oneDriveRegistryManifest = @((Get-WouOneDriveRawTable) | Where-Object { $_.Kind -eq 'Registry' } | ForEach-Object {
        [PSCustomObject]@{ Name = $_.Name; Hive = $_.Hive; Path = $_.Path; ValueName = $_.ValueName }
    })
    $sets = @{
        'Baseline01Domain'  = Get-WouRegistryDomainIdentityKeys -Manifest (Get-WouBaseline01Manifest)
        'EdgeCoreDomain'    = Get-WouRegistryDomainIdentityKeys -Manifest (Get-WouEdgeCoreManifest)
        'WindowsUIUXDomain' = Get-WouRegistryDomainIdentityKeys -Manifest (Get-WouWindowsUIUXManifest)
        'OneDriveDomain'    = Get-WouRegistryDomainIdentityKeys -Manifest $oneDriveRegistryManifest
    }
    $overlaps = @(Find-WouOwnershipOverlap -DomainIdentitySets $sets)
    if ($overlaps.Count -gt 0) {
        $detail = ($overlaps | ForEach-Object { "$($_.Identity) -> [$($_.Domains -join ', ')]" }) -join "`n    "
        throw "Trovate $($overlaps.Count) sovrapposizioni:`n    $detail"
    }
    Assert-Equal 0 $overlaps.Count "nessuna sovrapposizione attesa"
}

Invoke-Test "T01b - conferma quantitativa: la somma delle proprieta' dei 4 domini registro coincide col numero di identita' fisiche uniche" {
    $oneDriveRegistryManifest = @((Get-WouOneDriveRawTable) | Where-Object { $_.Kind -eq 'Registry' } | ForEach-Object {
        [PSCustomObject]@{ Name = $_.Name; Hive = $_.Hive; Path = $_.Path; ValueName = $_.ValueName }
    })
    $b01 = Get-WouRegistryDomainIdentityKeys -Manifest (Get-WouBaseline01Manifest)
    $edge = Get-WouRegistryDomainIdentityKeys -Manifest (Get-WouEdgeCoreManifest)
    $winuiux = Get-WouRegistryDomainIdentityKeys -Manifest (Get-WouWindowsUIUXManifest)
    $onedrive = Get-WouRegistryDomainIdentityKeys -Manifest $oneDriveRegistryManifest
    $all = @($b01) + @($edge) + @($winuiux) + @($onedrive)
    $unique = $all | Select-Object -Unique
    Assert-Equal $all.Count $unique.Count "se ci fosse anche una sola sovrapposizione, il conteggio unico sarebbe inferiore al totale"
}

# ═════════════════════════════════════════════════════════════════════════════
# T02 - EdgeUIUXDomain (JSON) non ha duplicati interni
# ═════════════════════════════════════════════════════════════════════════════
Invoke-Test "T02 - EdgeUIUXDomain non ha percorsi JSON duplicati al proprio interno (isolato per costruzione dagli altri 3, basati su registro)" {
    $rows = Get-WouEdgeUIUXRawTable
    $paths = $rows | Select-Object -ExpandProperty DotPath
    Assert-Equal $paths.Count ($paths | Select-Object -Unique).Count "nessun DotPath deve ripetersi"
}

# ═════════════════════════════════════════════════════════════════════════════
# T02b - FirefoxDomain (file interi: policies.json/user.js/prefs.js/
# userChrome.css) non ha duplicati interni - isolato per costruzione dagli
# altri domini (nessun registro toccato, percorsi esclusivi di Firefox,
# stesso principio gia' applicato a EdgeUIUXDomain in T02).
# ═════════════════════════════════════════════════════════════════════════════
Invoke-Test "T02b - FirefoxDomain non ha percorsi file duplicati al proprio interno (isolato per costruzione, mai registro, percorsi esclusivi di Firefox)" {
    # Path di test SENZA lettera di unita' Windows (Join-Path su Linux non
    # risolve un PSDrive "C:" - limite ambientale, non pertinente alla
    # logica verificata qui: nessuna sovrapposizione fra i 4 file gestiti).
    $ffInstall = [PSCustomObject]@{ InstallDir = 'ProgramFiles\Mozilla Firefox' }
    $ffProfile = [PSCustomObject]@{ Path = 'AppData\Roaming\Mozilla\Firefox\Profiles\abc.default-release' }
    $fileMap = Get-WouFirefoxBackupFileMap -FirefoxInstall $ffInstall -Profile $ffProfile
    $paths = $fileMap | Select-Object -ExpandProperty Path
    Assert-Equal $paths.Count ($paths | Select-Object -Unique).Count "nessun percorso file deve ripetersi"
    $relatives = $fileMap | Select-Object -ExpandProperty Relative
    Assert-Equal $relatives.Count ($relatives | Select-Object -Unique).Count "nessuna chiave relativa di backup deve ripetersi"
}

# ═════════════════════════════════════════════════════════════════════════════
# T03 - Nomi Core (Name) univoci ANCHE fra domini diversi (I22/AdoptionSnapshot
# usano Name come chiave - utile che restino leggibili/distinguibili anche se
# non e' l'identita' fisica che conta per l'overlap del registro)
# ═════════════════════════════════════════════════════════════════════════════
Invoke-Test "T03 - i nomi Core (WinOpt-interni) sono tutti univoci anche guardando i 5 domini insieme" {
    $allNames = @()
    $allNames += (Get-WouBaseline01Manifest) | Select-Object -ExpandProperty Name
    $allNames += (Get-WouEdgeCoreManifest) | Select-Object -ExpandProperty Name
    $allNames += (Get-WouWindowsUIUXManifest) | Select-Object -ExpandProperty Name
    $allNames += (Get-WouEdgeUIUXManifest) | Select-Object -ExpandProperty Name
    $allNames += (Get-WouOneDriveRawTable) | Select-Object -ExpandProperty Name
    Assert-Equal $allNames.Count ($allNames | Select-Object -Unique).Count "nessun nome Core deve ripetersi fra domini diversi"
}

# ═════════════════════════════════════════════════════════════════════════════
# T04 - Deliberata verifica NEGATIVA: il rilevatore trova davvero un overlap se introdotto
# ═════════════════════════════════════════════════════════════════════════════
Invoke-Test "T04 - Find-WouOwnershipOverlap rileva correttamente una collisione iniettata (prova che il rilevatore funziona davvero)" {
    $sets = @{
        'DomainA' = @('hklm|software\test|samevalue')
        'DomainB' = @('hklm|software\test|samevalue')
    }
    $overlaps = @(Find-WouOwnershipOverlap -DomainIdentitySets $sets)
    Assert-Equal 1 $overlaps.Count "una collisione deliberatamente iniettata deve essere trovata"
    Assert-True (@($overlaps[0].Domains) -contains 'DomainA') "DomainA deve comparire fra i rivendicatori"
    Assert-True (@($overlaps[0].Domains) -contains 'DomainB') "DomainB deve comparire fra i rivendicatori"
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
