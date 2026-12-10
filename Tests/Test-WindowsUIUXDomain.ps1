#Requires -Version 5.1
<#
  WinOpt Unificata - Tests\Test-WindowsUIUXDomain.ps1
  TASK 16 - Test logici del Windows UIUX Domain (APPLY/REVERT, non profili).
  Registro fittizio (nessuna scrittura reale) ma manifest/schema REALI, e
  APPLY/REVERT REALMENTE eseguiti attraverso DomainAdoptionWorkflow/
  PolicyEngine/PlanExecutor (gli stessi del Core, invariati).
#>

Set-StrictMode -Version Latest
$ErrorActionPreference = 'Stop'

. (Join-Path $PSScriptRoot '..\Domains\WindowsUIUXDomain.ps1')

$Script:TestsRun    = 0
$Script:TestsPassed = 0
$Script:TestsFailed = 0
$Script:FailedNames = @()

function New-TestDir {
    $dir = Join-Path ([System.IO.Path]::GetTempPath()) ("winopt_winuiux_test_" + [guid]::NewGuid().ToString('N'))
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

function New-FakeWinUIUXSystem {
    param([hashtable]$InitialState = @{})
    $state = @{}
    foreach ($k in $InitialState.Keys) { $state[$k] = $InitialState[$k] }
    $writeLog = New-Object System.Collections.Generic.List[string]

    $structuredReader = {
        param($PropertyName)
        if ($state.ContainsKey($PropertyName)) { return [PSCustomObject]@{ Status = 'Found'; Value = $state[$PropertyName] } }
        return [PSCustomObject]@{ Status = 'NotFound'; Value = $null }
    }.GetNewClosure()

    $captureReader = {
        $result = @{}
        foreach ($name in (Get-WouWindowsUIUXPropertyNames)) {
            if ($state.ContainsKey($name)) { $result[$name] = $state[$name] } else { $result[$name] = New-WouNotPresentMarker }
        }
        return $result
    }.GetNewClosure()

    $writer = {
        param($PropertyName, $Value)
        $writeLog.Add($PropertyName)
        if (Test-WouIsNotPresent -Value $Value) { $state.Remove($PropertyName); return }
        $state[$PropertyName] = $Value
    }.GetNewClosure()

    return [PSCustomObject]@{ State = $state; StructuredReader = $structuredReader; CaptureReader = $captureReader; Writer = $writer; WriteLog = $writeLog }
}

Invoke-Test "T01 - il manifest ha 28 proprieta', nomi univoci, tutte HKCU (TASK 3.4.0: rimosse 4 chiavi datate/rischiose)" {
    $rows = Get-WouWindowsUIUXRawTable
    Assert-Equal 28 $rows.Count "il manifest deve avere esattamente 28 proprieta' (TASK 3.4.0)"
    $names = $rows | Select-Object -ExpandProperty Name
    Assert-Equal $names.Count ($names | Select-Object -Unique).Count "nomi univoci"
    foreach ($row in $rows) { Assert-Equal 'HKCU' $row.Hive "'$($row.Name)' deve essere HKCU" }
}

Invoke-Test "T02 - APPLY cattura l'intera superficie I22 nell'AdoptionSnapshot, non solo cio' che verra' scritto" {
    $dir = New-TestDir
    $statePath = Join-Path $dir "winopt.state.json"
    try {
        $sys = New-FakeWinUIUXSystem
        function New-WouWindowsUIUXDomainAccessors { return $sys }

        Invoke-WouWindowsUIUXApply -StatePath $statePath -AdoptionRoot $dir | Out-Null
        $snap = Test-DomainAdoptionSnapshot -Root $dir -Domain $Script:WOU_WINUIUX_DOMAIN_NAME
        Assert-Equal 'Valid' $snap.Status "la snapshot deve essere Valid"
        Assert-Equal 28 $snap.BackupDocument.PropertyCount "devono essere catturate tutte e 28 le proprieta'"
    } finally {
        Remove-Item -LiteralPath $dir -Recurse -Force -ErrorAction SilentlyContinue
        Remove-Item Function:New-WouWindowsUIUXDomainAccessors -ErrorAction SilentlyContinue
    }
}

Invoke-Test "T03 - APPLY porta ogni proprieta' al valore del preset, partendo da uno stato realmente diverso" {
    $dir = New-TestDir
    $statePath = Join-Path $dir "winopt.state.json"
    try {
        $sys = New-FakeWinUIUXSystem -InitialState @{ 'UIUX.Explorer.HideFileExt' = 1; 'UIUX.DarkMode.Apps' = 1 }
        function New-WouWindowsUIUXDomainAccessors { return $sys }

        $result = Invoke-WouWindowsUIUXApply -StatePath $statePath -AdoptionRoot $dir
        Assert-Equal 'Applied' $result.Result "APPLY deve riuscire"
        Assert-Equal 'Success' $result.PlanOutcome "il piano deve riuscire interamente"
        Assert-Equal 0 $sys.State['UIUX.Explorer.HideFileExt'] "deve ora essere il valore del preset (0)"
        Assert-Equal 0 $sys.State['UIUX.DarkMode.Apps'] "deve ora essere il valore del preset (0)"
    } finally {
        Remove-Item -LiteralPath $dir -Recurse -Force -ErrorAction SilentlyContinue
        Remove-Item Function:New-WouWindowsUIUXDomainAccessors -ErrorAction SilentlyContinue
    }
}

Invoke-Test "T04 - una seconda APPLY e' idempotente: non ricattura, non cambia l'AdoptionSnapshot originale" {
    $dir = New-TestDir
    $statePath = Join-Path $dir "winopt.state.json"
    try {
        $sys = New-FakeWinUIUXSystem -InitialState @{ 'UIUX.Explorer.HideFileExt' = 1 }
        function New-WouWindowsUIUXDomainAccessors { return $sys }

        Invoke-WouWindowsUIUXApply -StatePath $statePath -AdoptionRoot $dir | Out-Null
        $snap1 = Test-DomainAdoptionSnapshot -Root $dir -Domain $Script:WOU_WINUIUX_DOMAIN_NAME
        $hashBefore = $snap1.Marker.Sha256

        $result2 = Invoke-WouWindowsUIUXApply -StatePath $statePath -AdoptionRoot $dir
        Assert-Equal 'Applied' $result2.Result "la seconda APPLY deve comunque riuscire"
        Assert-Equal 'Success' $result2.PlanOutcome "la seconda APPLY deve essere Success (idempotente: gia' conforme -> NoOp)"

        $snap2 = Test-DomainAdoptionSnapshot -Root $dir -Domain $Script:WOU_WINUIUX_DOMAIN_NAME
        Assert-Equal $hashBefore $snap2.Marker.Sha256 "l'AdoptionSnapshot NON deve essere cambiata dalla seconda APPLY - stesso hash"
        Assert-Equal 1 $snap2.BackupDocument.Properties.'UIUX.Explorer.HideFileExt' "il valore ORIGINALE catturato (1) deve restare quello, non essere sovrascritto col preset (0)"
    } finally {
        Remove-Item -LiteralPath $dir -Recurse -Force -ErrorAction SilentlyContinue
        Remove-Item Function:New-WouWindowsUIUXDomainAccessors -ErrorAction SilentlyContinue
    }
}

Invoke-Test "T05 - REVERT ripristina esattamente il valore REALE catturato all'adozione, non un default" {
    $dir = New-TestDir
    $statePath = Join-Path $dir "winopt.state.json"
    try {
        $sys = New-FakeWinUIUXSystem -InitialState @{ 'UIUX.Explorer.HideFileExt' = 1; 'UIUX.Taskbar.Alignment' = 0 }
        function New-WouWindowsUIUXDomainAccessors { return $sys }

        Invoke-WouWindowsUIUXApply -StatePath $statePath -AdoptionRoot $dir | Out-Null
        Assert-Equal 0 $sys.State['UIUX.Explorer.HideFileExt'] "precondizione: APPLY deve aver scritto il preset"

        $result = Invoke-WouWindowsUIUXRevert -StatePath $statePath -AdoptionRoot $dir
        Assert-Equal 'Reverted' $result.Result "REVERT deve riuscire"
        Assert-Equal 'Success' $result.PlanOutcome "il piano di REVERT deve riuscire interamente"
        Assert-Equal 1 $sys.State['UIUX.Explorer.HideFileExt'] "deve tornare al valore REALE di adozione (1), non a un default"
        Assert-Equal 0 $sys.State['UIUX.Taskbar.Alignment'] "deve tornare al valore REALE di adozione (0)"
    } finally {
        Remove-Item -LiteralPath $dir -Recurse -Force -ErrorAction SilentlyContinue
        Remove-Item Function:New-WouWindowsUIUXDomainAccessors -ErrorAction SilentlyContinue
    }
}

Invoke-Test "T06 - ciclo completo APPLY->REVERT riporta OGNI proprieta' esattamente allo stato iniziale" {
    $dir = New-TestDir
    $statePath = Join-Path $dir "winopt.state.json"
    try {
        $initial = @{}
        foreach ($name in (Get-WouWindowsUIUXPropertyNames)) { $initial[$name] = 999 }
        $sys = New-FakeWinUIUXSystem -InitialState $initial
        function New-WouWindowsUIUXDomainAccessors { return $sys }

        Invoke-WouWindowsUIUXApply -StatePath $statePath -AdoptionRoot $dir | Out-Null
        foreach ($name in (Get-WouWindowsUIUXPropertyNames)) {
            Assert-True ($sys.State[$name] -ne 999) "'$name' deve essere cambiato dall'APPLY"
        }

        Invoke-WouWindowsUIUXRevert -StatePath $statePath -AdoptionRoot $dir | Out-Null
        foreach ($name in (Get-WouWindowsUIUXPropertyNames)) {
            Assert-Equal 999 $sys.State[$name] "'$name' deve essere tornato ESATTAMENTE al valore iniziale (999) dopo REVERT"
        }
    } finally {
        Remove-Item -LiteralPath $dir -Recurse -Force -ErrorAction SilentlyContinue
        Remove-Item Function:New-WouWindowsUIUXDomainAccessors -ErrorAction SilentlyContinue
    }
}

Invoke-Test "T07 - una proprieta' assente all'adozione viene ripristinata come assente dopo REVERT (marcatore NotPresent, TASK 9)" {
    $dir = New-TestDir
    $statePath = Join-Path $dir "winopt.state.json"
    try {
        $sys = New-FakeWinUIUXSystem
        function New-WouWindowsUIUXDomainAccessors { return $sys }

        Invoke-WouWindowsUIUXApply -StatePath $statePath -AdoptionRoot $dir | Out-Null
        Assert-Equal 0 $sys.State['UIUX.Explorer.HideFileExt'] "precondizione: APPLY deve aver scritto il preset anche partendo da assente"

        Invoke-WouWindowsUIUXRevert -StatePath $statePath -AdoptionRoot $dir | Out-Null
        Assert-True (-not $sys.State.ContainsKey('UIUX.Explorer.HideFileExt')) "dopo REVERT, una proprieta' originariamente assente deve tornare assente"
    } finally {
        Remove-Item -LiteralPath $dir -Recurse -Force -ErrorAction SilentlyContinue
        Remove-Item Function:New-WouWindowsUIUXDomainAccessors -ErrorAction SilentlyContinue
    }
}

Invoke-Test "T08 - REVERT senza una precedente APPLY non fa nulla e lo segnala esplicitamente" {
    $dir = New-TestDir
    $statePath = Join-Path $dir "winopt.state.json"
    try {
        $sys = New-FakeWinUIUXSystem
        function New-WouWindowsUIUXDomainAccessors { return $sys }

        $result = Invoke-WouWindowsUIUXRevert -StatePath $statePath -AdoptionRoot $dir
        Assert-Equal 'NoAdoptionSnapshot' $result.Result "senza una APPLY precedente, REVERT deve segnalarlo esplicitamente"
        Assert-Equal 0 (@($sys.WriteLog)).Count "nessuna scrittura deve avvenire"
    } finally {
        Remove-Item -LiteralPath $dir -Recurse -Force -ErrorAction SilentlyContinue
        Remove-Item Function:New-WouWindowsUIUXDomainAccessors -ErrorAction SilentlyContinue
    }
}

# ═════════════════════════════════════════════════════════════════════════════
# T09-T10 - TASK 3.1.4 fix: refresh shell dopo Apply/Revert (bug reale
# verificato su Windows reale: taskbar restava chiara dopo Apply finche'
# non si riavviava Windows). Mock DIRETTO di Invoke-WouWindowsUIUXShellRefresh
# per verificare CHIAMATA/non-chiamata, mai la sua implementazione interna
# (che dipende da API Win32 non disponibili in questo ambiente Linux).
# ═════════════════════════════════════════════════════════════════════════════
Invoke-Test "T09 - Apply chiama il refresh shell quando almeno una proprieta' viene realmente modificata" {
    $dir = New-TestDir
    $statePath = Join-Path $dir "winopt.state.json"
    try {
        $initial = @{}
        foreach ($name in (Get-WouWindowsUIUXPropertyNames)) { $initial[$name] = 999 }
        $sys = New-FakeWinUIUXSystem -InitialState $initial
        function New-WouWindowsUIUXDomainAccessors { return $sys }
        $Global:T09_RefreshCalled = $false
        $Global:T09_RestartExplorerRequested = $false
        function global:Invoke-WouWindowsUIUXShellRefresh {
            param([switch]$RestartExplorer)
            $Global:T09_RefreshCalled = $true
            $Global:T09_RestartExplorerRequested = [bool]$RestartExplorer
            return [PSCustomObject]@{ Success = $true; Method = 'Mock' }
        }

        $result = Invoke-WouWindowsUIUXApply -StatePath $statePath -AdoptionRoot $dir
        Assert-True $Global:T09_RefreshCalled "BUG REALE 3.1.4: dopo un Apply che modifica proprieta' reali, il refresh shell deve essere chiamato"
        Assert-True $Global:T09_RestartExplorerRequested "il refresh dopo Apply deve richiedere anche il restart controllato di Explorer (il solo broadcast non e' affidabile secondo le fonti verificate)"
        Assert-True ($result.PSObject.Properties.Name -contains 'ShellRefresh') "il risultato deve esporre esplicitamente l'esito del refresh shell"
    } finally {
        Remove-Item -LiteralPath $dir -Recurse -Force -ErrorAction SilentlyContinue
        Remove-Item Function:New-WouWindowsUIUXDomainAccessors, Function:Invoke-WouWindowsUIUXShellRefresh -ErrorAction SilentlyContinue
        Remove-Variable -Name T09_RefreshCalled, T09_RestartExplorerRequested -Scope Global -ErrorAction SilentlyContinue
    }
}

Invoke-Test "T10 - Apply NON chiama il refresh shell quando il plan e' interamente NoOp (nessuna proprieta' modificata)" {
    $dir = New-TestDir
    $statePath = Join-Path $dir "winopt.state.json"
    try {
        # Stato iniziale GIA' conforme al target UIUX - ogni proprieta'
        # produce NoOp, mai un refresh superfluo.
        $schema = Get-WouWindowsUIUXDesiredStateSchema
        $conforming = @{}
        foreach ($name in (Get-WouWindowsUIUXPropertyNames)) { $conforming[$name] = $schema[$name][$Script:WOU_WINUIUX_STATE_UIUX].Value }
        $sys = New-FakeWinUIUXSystem -InitialState $conforming
        function New-WouWindowsUIUXDomainAccessors { return $sys }
        $Global:T10_RefreshCalled = $false
        function global:Invoke-WouWindowsUIUXShellRefresh {
            param([switch]$RestartExplorer)
            $Global:T10_RefreshCalled = $true
            return [PSCustomObject]@{ Success = $true; Method = 'Mock' }
        }

        Invoke-WouWindowsUIUXApply -StatePath $statePath -AdoptionRoot $dir | Out-Null
        Assert-True (-not $Global:T10_RefreshCalled) "con un plan interamente NoOp, il refresh shell non deve mai essere chiamato"
    } finally {
        Remove-Item -LiteralPath $dir -Recurse -Force -ErrorAction SilentlyContinue
        Remove-Item Function:New-WouWindowsUIUXDomainAccessors, Function:Invoke-WouWindowsUIUXShellRefresh -ErrorAction SilentlyContinue
        Remove-Variable -Name T10_RefreshCalled -Scope Global -ErrorAction SilentlyContinue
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
