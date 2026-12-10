#Requires -Version 5.1
<#
  WinOpt Unificata - Tests\Test-WindowsUIUXDomain-Sandbox.ps1
  TASK 16A - Validazione REALE delle funzioni APPLY/REVERT vere,
  reindirizzate su un path di registro dedicato tramite override
  temporaneo di Get-WouWindowsUIUXRawTable - MAI sulle 31 chiavi reali.

  ═══════════════════════════════════════════════════════════════════════
  BUG REALE TROVATO IN TEST (Windows reale) - CORRETTO QUI
  ═══════════════════════════════════════════════════════════════════════
  La versione precedente di questo file definiva l'override della tabella
  con "function Get-WouWindowsUIUXRawTable { ... }" DENTRO un'altra
  funzione (Use-WouWinUIUXTestTable). Verificato empiricamente: una
  funzione definita con la parola chiave "function" DENTRO un'altra
  funzione non si propaga MAI fuori da quella funzione (scope locale,
  distrutto al ritorno) - quindi l'override non aveva MAI effetto, e
  Invoke-WouWindowsUIUXApply usava la tabella REALE (31 proprieta' vere)
  anche nei test. Il "finally" faceva poi "Remove-Item Function:
  Get-WouWindowsUIUXRawTable" - questo SI propaga fuori dalla funzione
  chiamante (comportamento diverso da "function", verificato
  empiricamente) - cancellando la funzione REALE del dominio, da cui
  "Get-WouWindowsUIUXRawTable non riconosciuto" nei test successivi.

  Fix, seguendo esattamente le regole richieste:
    - l'override usa "Set-Item -Path Function:..." (verificato: SI
      propaga correttamente al chiamante, a differenza di "function"),
      chiamato DIRETTAMENTE nel corpo di ciascun test (mai in una
      funzione wrapper separata);
    - il dominio viene ri-dot-sorgente all'INIZIO di ogni test (prima
      del corpo), garantendo che le funzioni reali siano sempre presenti
      indipendentemente da cosa abbia lasciato il test precedente;
    - nessun "Remove-Item Function:..." incondizionato nel cleanup - il
      ri-dot-source del test SUCCESSIVO e' gia' sufficiente a ripristinare
      lo stato reale, senza rischiare di cancellare funzioni vere.

  ═══════════════════════════════════════════════════════════════════════
  AVVISO - LIMITE DI QUESTO AMBIENTE DI SVILUPPO
  ═══════════════════════════════════════════════════════════════════════
  Scritto e revisionato con cura, MAI eseguito dall'assistente (ambiente
  Linux, nessun registro Windows reale) - solo lo scoping PowerShell delle
  tecniche di override e' stato verificato empiricamente (funziona
  identico su qualunque piattaforma, e' comportamento del linguaggio, non
  del sistema operativo).
#>

Set-StrictMode -Version Latest
$ErrorActionPreference = 'Stop'

. (Join-Path $PSScriptRoot '..\Domains\WindowsUIUXDomain.ps1')

$Script:TestsRun    = 0
$Script:TestsPassed = 0
$Script:TestsFailed = 0
$Script:FailedNames = @()

$Script:WOU_WINUIUX_TEST_PATH = 'Software\WinOpt\Test\WinUIUX'
$Script:WOU_WINUIUX_TEST_FULL_PATH = "HKCU:\$($Script:WOU_WINUIUX_TEST_PATH)"

$Script:WouWinUIUXTestTableScriptblock = {
    return @(
        [PSCustomObject]@{ Name = 'UIUX.Test.Simple'; Path = $Script:WOU_WINUIUX_TEST_PATH; ValueName = 'TestSimple'; RegType = 'DWord'; ComparisonType = 'Numeric'; Value = 0 } |
            Add-Member -NotePropertyName Hive -NotePropertyValue 'HKCU' -PassThru
        [PSCustomObject]@{ Name = 'UIUX.Test.String'; Path = $Script:WOU_WINUIUX_TEST_PATH; ValueName = 'TestString'; RegType = 'String'; ComparisonType = 'Exact'; Value = 'preset-value' } |
            Add-Member -NotePropertyName Hive -NotePropertyValue 'HKCU' -PassThru
        [PSCustomObject]@{ Name = 'UIUX.Test.InitiallyAbsent'; Path = $Script:WOU_WINUIUX_TEST_PATH; ValueName = 'TestAbsent'; RegType = 'DWord'; ComparisonType = 'Numeric'; Value = 1 } |
            Add-Member -NotePropertyName Hive -NotePropertyValue 'HKCU' -PassThru
    )
}

function Test-WouIsElevated {
    try {
        $id = [Security.Principal.WindowsIdentity]::GetCurrent()
        $p  = New-Object Security.Principal.WindowsPrincipal($id)
        return $p.IsInRole([Security.Principal.WindowsBuiltInRole]::Administrator)
    } catch { return $false }
}

function New-TestDir {
    $dir = Join-Path ([System.IO.Path]::GetTempPath()) ("winopt_winuiux_sbx_" + [guid]::NewGuid().ToString('N'))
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

function Reset-WouWinUIUXTestRegistryPath {
    if (Test-Path -LiteralPath $Script:WOU_WINUIUX_TEST_FULL_PATH) {
        Remove-Item -LiteralPath $Script:WOU_WINUIUX_TEST_FULL_PATH -Recurse -Force
    }
}

function Get-WouRegistryValueSafe {
    param([string]$ValueName)
    try {
        $val = Get-ItemPropertyValue -LiteralPath $Script:WOU_WINUIUX_TEST_FULL_PATH -Name $ValueName -ErrorAction Stop
        return [PSCustomObject]@{ Present = $true; Value = $val }
    } catch {
        return [PSCustomObject]@{ Present = $false; Value = $null }
    }
}

function Invoke-Test {
    param([string]$Name, [scriptblock]$Body)
    $Script:TestsRun++
    Write-Host ("[TEST] {0}" -f $Name) -ForegroundColor Cyan
    try {
        . (Join-Path $PSScriptRoot '..\Domains\WindowsUIUXDomain.ps1')
        Reset-WouWinUIUXTestRegistryPath
        & $Body
        $Script:TestsPassed++
        Write-Host ("  PASS") -ForegroundColor Green
    } catch {
        $Script:TestsFailed++
        $Script:FailedNames += $Name
        Write-Host ("  FAIL: {0}" -f $_.Exception.Message) -ForegroundColor Red
    } finally {
        Reset-WouWinUIUXTestRegistryPath
    }
}

Invoke-Test "T01 - APPLY reale scrive i valori del preset sotto il path di test dedicato, MAI sulle chiavi reali" {
    Set-Item -Path Function:Get-WouWindowsUIUXRawTable -Value $Script:WouWinUIUXTestTableScriptblock

    $dir = New-TestDir
    $statePath = Join-Path $dir "winopt.state.json"
    try {
        New-Item -Path $Script:WOU_WINUIUX_TEST_FULL_PATH -Force | Out-Null
        Set-ItemProperty -LiteralPath $Script:WOU_WINUIUX_TEST_FULL_PATH -Name 'TestSimple' -Value 5 -Type DWord
        Set-ItemProperty -LiteralPath $Script:WOU_WINUIUX_TEST_FULL_PATH -Name 'TestString' -Value 'valore-originale' -Type String
        $preCheck = Get-WouRegistryValueSafe -ValueName 'TestAbsent'
        Assert-Equal $false $preCheck.Present "precondizione: TestAbsent deve essere assente prima dell'APPLY"

        $result = Invoke-WouWindowsUIUXApply -StatePath $statePath -AdoptionRoot $dir
        Assert-Equal 'Applied' $result.Result "APPLY reale deve riuscire"
        Assert-Equal 'Success' $result.PlanOutcome "il piano reale deve riuscire interamente"

        $real1 = Get-WouRegistryValueSafe -ValueName 'TestSimple'
        $real2 = Get-WouRegistryValueSafe -ValueName 'TestString'
        $real3 = Get-WouRegistryValueSafe -ValueName 'TestAbsent'
        Assert-Equal $true $real1.Present "TestSimple deve essere presente"
        Assert-Equal 0 $real1.Value "il valore reale deve essere quello del preset"
        Assert-Equal $true $real2.Present "TestString deve essere presente"
        Assert-Equal 'preset-value' $real2.Value "il valore reale deve essere quello del preset"
        Assert-Equal $true $real3.Present "TestAbsent deve essere stato REALMENTE creato dall'APPLY (era assente prima)"
        Assert-Equal 1 $real3.Value "il valore reale deve essere quello del preset (1)"
    } finally {
        Remove-Item -LiteralPath $dir -Recurse -Force -ErrorAction SilentlyContinue
    }
}

Invoke-Test "T02 - REVERT reale ripristina i valori originali e ELIMINA realmente la proprieta' che era assente" {
    Set-Item -Path Function:Get-WouWindowsUIUXRawTable -Value $Script:WouWinUIUXTestTableScriptblock

    $dir = New-TestDir
    $statePath = Join-Path $dir "winopt.state.json"
    try {
        New-Item -Path $Script:WOU_WINUIUX_TEST_FULL_PATH -Force | Out-Null
        Set-ItemProperty -LiteralPath $Script:WOU_WINUIUX_TEST_FULL_PATH -Name 'TestSimple' -Value 5 -Type DWord
        Set-ItemProperty -LiteralPath $Script:WOU_WINUIUX_TEST_FULL_PATH -Name 'TestString' -Value 'valore-originale' -Type String

        Invoke-WouWindowsUIUXApply -StatePath $statePath -AdoptionRoot $dir | Out-Null

        $result = Invoke-WouWindowsUIUXRevert -StatePath $statePath -AdoptionRoot $dir
        Assert-Equal 'Reverted' $result.Result "REVERT reale deve riuscire"
        Assert-Equal 'Success' $result.PlanOutcome "il piano di REVERT reale deve riuscire interamente"

        $real1 = Get-WouRegistryValueSafe -ValueName 'TestSimple'
        $real2 = Get-WouRegistryValueSafe -ValueName 'TestString'
        $real3 = Get-WouRegistryValueSafe -ValueName 'TestAbsent'
        Assert-Equal 5 $real1.Value "deve tornare al valore reale originale"
        Assert-Equal 'valore-originale' $real2.Value "deve tornare al valore reale originale"
        Assert-Equal $false $real3.Present "'TestAbsent' deve essere stato realmente eliminato dal registro dopo REVERT"
    } finally {
        Remove-Item -LiteralPath $dir -Recurse -Force -ErrorAction SilentlyContinue
    }
}

Invoke-Test "T03 - una seconda APPLY reale e' idempotente: l'AdoptionSnapshot su disco non cambia" {
    Set-Item -Path Function:Get-WouWindowsUIUXRawTable -Value $Script:WouWinUIUXTestTableScriptblock

    $dir = New-TestDir
    $statePath = Join-Path $dir "winopt.state.json"
    try {
        New-Item -Path $Script:WOU_WINUIUX_TEST_FULL_PATH -Force | Out-Null
        Set-ItemProperty -LiteralPath $Script:WOU_WINUIUX_TEST_FULL_PATH -Name 'TestSimple' -Value 7 -Type DWord

        Invoke-WouWindowsUIUXApply -StatePath $statePath -AdoptionRoot $dir | Out-Null
        $paths = Get-DomainAdoptionPaths -Root $dir -Domain $Script:WOU_WINUIUX_DOMAIN_NAME
        $hashBefore = (Get-FileHash -LiteralPath $paths.BackupFile -Algorithm SHA256).Hash

        Invoke-WouWindowsUIUXApply -StatePath $statePath -AdoptionRoot $dir | Out-Null
        $hashAfter = (Get-FileHash -LiteralPath $paths.BackupFile -Algorithm SHA256).Hash
        Assert-Equal $hashBefore $hashAfter "il file di backup dell'AdoptionSnapshot non deve cambiare fra le due APPLY"
    } finally {
        Remove-Item -LiteralPath $dir -Recurse -Force -ErrorAction SilentlyContinue
    }
}

Invoke-Test "T04 - dopo tutti i test precedenti, Get-WouWindowsUIUXRawTable REALE e' ancora presente e restituisce 31 proprieta'" {
    $table = Get-WouWindowsUIUXRawTable

    # Diagnostica (visibile solo se il test fallisce, utile per future
    # regressioni): tipo reale dell'oggetto restituito.
    Write-Host ("  (tipo reale restituito da Get-WouWindowsUIUXRawTable: {0})" -f $table.GetType().FullName) -ForegroundColor DarkGray

    # BUG TROVATO IN TEST (Windows PowerShell 5.1 reale): PowerShell 7+ ha
    # aggiunto una proprieta' ".Count" universale su QUALUNQUE oggetto,
    # inclusi gli scalari - Windows PowerShell 5.1 NO. Get-WouWindowsUIUXRawTable
    # restituisce correttamente un array di 31 elementi (verificato: e' un
    # vero array, "@() | ForEach-Object {...}" nella sua implementazione
    # produce comunque una collezione quando ci sono piu' elementi), quindi
    # "$table.Count" e' gia' sicuro qui. Il problema reale era la riga
    # successiva: "($table | Where-Object {...}).Count" - quando
    # Where-Object trova ESATTAMENTE UN elemento, PowerShell collassa il
    # risultato della pipeline a uno SCALARE (non un array con un solo
    # elemento) - su PS7+ quello scalare ha comunque ".Count"=1 (la
    # proprieta' universale), ma su Windows PowerShell 5.1 (il vero
    # bersaglio di questo progetto) uno scalare NON ha ".Count": sotto
    # StrictMode, l'accesso lancia "proprieta' non trovata". Fix: avvolgere
    # SEMPRE il risultato di Where-Object in "@(...)" prima di ".Count" -
    # stesso pattern difensivo gia' applicato ovunque in questo progetto.
    $tableCount = @($table).Count
    Assert-Equal 31 $tableCount "la tabella reale deve avere ancora 31 proprieta', mai svuotata o rimossa da un test precedente"

    $matches = @($table | Where-Object { $_.Name -eq 'UIUX.Explorer.HideFileExt' })
    Assert-Equal 1 $matches.Count "una proprieta' reale nota deve essere ancora presente, esattamente una volta"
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
