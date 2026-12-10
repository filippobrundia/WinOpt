#Requires -Version 5.1
<#
  WinOpt - Tests\Test-StartupOptimizerDomain.ps1

  TASK 3.1 delta - Test logici del dominio StartupOptimizerDomain.ps1,
  con un registro fittizio in memoria (Test-Path/Get-ItemProperty/
  Get-ItemPropertyValue/Set-ItemProperty/New-Item ridefiniti - stesso
  principio gia' validato per AppxDebloatDomain: mock del confine
  esterno, mai della logica sotto test).
#>

$ErrorActionPreference = 'Stop'
$WOU_ROOT = Split-Path -Path $PSScriptRoot -Parent
. (Join-Path $WOU_ROOT 'Domains\StartupOptimizerDomain.ps1')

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

function New-FakeStartupRegistry {
    <# $RunEntries: hashtable "Hive|Path" -> hashtable Nome->Comando.
       $ApprovedEntries: hashtable "Hive|Subkey|Nome" -> byte[] (stato
       gia' presente in StartupApproved). #>
    param(
        [hashtable]$RunEntries = @{},
        [hashtable]$ApprovedEntries = @{}
    )
    $Script:T_RunState = @{}
    foreach ($k in $RunEntries.Keys) { $Script:T_RunState[$k] = $RunEntries[$k].Clone() }
    $Script:T_ApprovedState = @{}
    foreach ($k in $ApprovedEntries.Keys) { $Script:T_ApprovedState[$k] = $ApprovedEntries[$k] }

    function global:Test-Path {
        param([string]$LiteralPath)
        if ($LiteralPath -match 'StartupApproved\\(Run32|Run|StartupFolder)$') {
            return $true  # semplificazione: la chiave StartupApproved esiste sempre in questo fake
        }
        $key = ($LiteralPath -replace '^\w+:\\', '')
        $hive = ($LiteralPath -split ':')[0]
        return $Script:T_RunState.ContainsKey("$hive|$key")
    }
    function global:Get-ItemProperty {
        param([string]$LiteralPath)
        $key = ($LiteralPath -replace '^\w+:\\', '')
        $hive = ($LiteralPath -split ':')[0]
        $entries = $Script:T_RunState["$hive|$key"]
        if (-not $entries) { throw "chiave fittizia non trovata: $LiteralPath" }
        $obj = [PSCustomObject]@{}
        foreach ($n in $entries.Keys) { $obj | Add-Member -NotePropertyName $n -NotePropertyValue $entries[$n] }
        return $obj
    }
    function global:Get-ItemPropertyValue {
        param([string]$LiteralPath, [string]$Name)
        if ($LiteralPath -match 'StartupApproved\\(Run32|Run|StartupFolder)$') {
            $subkey = $Matches[1]
            $hive = ($LiteralPath -split ':')[0]
            $key = "$hive|$subkey|$Name"
            if ($Script:T_ApprovedState.ContainsKey($key)) { return $Script:T_ApprovedState[$key] }
            throw [System.Management.Automation.PSArgumentException]::new("valore fittizio assente")
        }
        throw "percorso fittizio non gestito: $LiteralPath"
    }
    function global:New-Item {
        param([string]$Path, [switch]$Force)
        return $null
    }
    function global:Set-ItemProperty {
        param([string]$LiteralPath, [string]$Name, $Value, [string]$Type, [switch]$Force)
        if ($LiteralPath -match 'StartupApproved\\(Run32|Run|StartupFolder)$') {
            $subkey = $Matches[1]
            $hive = ($LiteralPath -split ':')[0]
            $Script:T_ApprovedState["$hive|$subkey|$Name"] = $Value
        }
    }

    return [PSCustomObject]@{ RunState = $Script:T_RunState; ApprovedState = $Script:T_ApprovedState }
}

function Remove-FakeStartupRegistry {
    Remove-Item Function:Test-Path, Function:Get-ItemProperty, Function:Get-ItemPropertyValue, Function:New-Item, Function:Set-ItemProperty -ErrorAction SilentlyContinue
}

# ═════════════════════════════════════════════════════════════════════════════
# T01 - Interpretazione stato (gia' verificato a mano, qui come regressione)
# ═════════════════════════════════════════════════════════════════════════════
Invoke-Test "T01 - interpretazione del primo byte: 02/06=Enabled, 03=Disabled, assente=Enabled (default reale di Task Manager), formato non riconosciuto=Unknown" {
    Assert-Equal 'Enabled' (Get-WouStartupEnabledLabel -ApprovedState ([PSCustomObject]@{ Status = 'Found'; RawBytes = [byte[]](2, 0, 0) })) "02 deve essere Enabled"
    Assert-Equal 'Enabled' (Get-WouStartupEnabledLabel -ApprovedState ([PSCustomObject]@{ Status = 'Found'; RawBytes = [byte[]](4, 0, 0) })) "04 deve essere Enabled"
    Assert-Equal 'Enabled' (Get-WouStartupEnabledLabel -ApprovedState ([PSCustomObject]@{ Status = 'Found'; RawBytes = [byte[]](6, 0, 0) })) "06 deve essere Enabled"
    Assert-Equal 'Disabled' (Get-WouStartupEnabledLabel -ApprovedState ([PSCustomObject]@{ Status = 'Found'; RawBytes = [byte[]](1, 0, 0) })) "01 deve essere Disabled (reale Windows 11)"
    Assert-Equal 'Disabled' (Get-WouStartupEnabledLabel -ApprovedState ([PSCustomObject]@{ Status = 'Found'; RawBytes = [byte[]](3, 0, 0) })) "03 deve essere Disabled"
    Assert-Equal 'Disabled' (Get-WouStartupEnabledLabel -ApprovedState ([PSCustomObject]@{ Status = 'Found'; RawBytes = [byte[]](5, 0, 0) })) "05 deve essere Disabled (reale Windows 11)"
    Assert-Equal 'Enabled' (Get-WouStartupEnabledLabel -ApprovedState ([PSCustomObject]@{ Status = 'Unknown'; RawBytes = $null })) "assente deve essere Enabled (default reale)"
    Assert-Equal 'Unknown' (Get-WouStartupEnabledLabel -ApprovedState ([PSCustomObject]@{ Status = 'Found'; RawBytes = [byte[]](99, 0, 0) })) "un byte non riconosciuto deve essere Unknown, mai un'assunzione"
}

# ═════════════════════════════════════════════════════════════════════════════
# T02 - Protezione strutturale
# ═════════════════════════════════════════════════════════════════════════════
Invoke-Test "T02 - i pattern protetti (sicurezza/driver/hardware) sono rilevati, nessun candidato del catalogo li viola" {
    foreach ($p in @('SecurityHealthSystray', 'MsMpEng', 'RtkAudUService', 'igfxTray', 'VBoxService')) {
        Assert-True (Test-WouStartupPatternProtected -Name $p) "'$p' deve essere rilevato come protetto"
    }
    foreach ($c in $Script:WOU_STARTUP_CANDIDATE_PATTERNS) {
        Assert-True (-not (Test-WouStartupPatternProtected -Name $c)) "'$c' (candidato) non deve mai coincidere con un pattern protetto"
    }
}

Invoke-Test "T03 - Disable-WouStartupEntry rifiuta SEMPRE una voce protetta, anche se passata direttamente con Candidate=true" {
    $entry = [PSCustomObject]@{ Name = 'MsMpEng'; Hive = 'HKLM'; ApprovedSubkey = 'Run'; Status = 'Enabled'; Protected = $true; Candidate = $true }
    $result = Disable-WouStartupEntry -Entry $entry
    Assert-Equal 'Protected' $result.Outcome "una voce Protected=true deve sempre essere rifiutata"
}

Invoke-Test "T04 - Disable-WouStartupEntry rifiuta una voce non nella fascia candidata (nessuna azione automatica su ignoto)" {
    $entry = [PSCustomObject]@{ Name = 'AppSconosciutaXYZ'; Hive = 'HKLM'; ApprovedSubkey = 'Run'; Status = 'Enabled'; Protected = $false; Candidate = $false }
    $result = Disable-WouStartupEntry -Entry $entry
    Assert-Equal 'NotCandidate' $result.Outcome "una voce non candidata non deve mai essere toccata automaticamente"
}

# ═════════════════════════════════════════════════════════════════════════════
# T05-T08 - Disable-WouStartupEntry: check-then-act, Verify, preservazione byte
# ═════════════════════════════════════════════════════════════════════════════
Invoke-Test "T05 - voce gia' Disabled = AlreadyDisabled, nessuna scrittura" {
    $entry = [PSCustomObject]@{ Name = 'AdobeAAMUpdater'; Hive = 'HKLM'; ApprovedSubkey = 'Run'; Status = 'Disabled'; Protected = $false; Candidate = $true }
    $fake = New-FakeStartupRegistry
    try {
        $result = Disable-WouStartupEntry -Entry $entry
        Assert-Equal 'AlreadyDisabled' $result.Outcome "gia' disabilitata deve essere AlreadyDisabled"
    } finally { Remove-FakeStartupRegistry }
}

Invoke-Test "T06 - voce Enabled, senza flag StartupApproved preesistente, viene disabilitata con successo e la riverifica lo conferma" {
    $entry = [PSCustomObject]@{ Name = 'AdobeAAMUpdater'; Hive = 'HKLM'; ApprovedSubkey = 'Run'; Status = 'Enabled'; Protected = $false; Candidate = $true }
    $fake = New-FakeStartupRegistry
    try {
        $result = Disable-WouStartupEntry -Entry $entry
        Assert-Equal 'Disabled' $result.Outcome "deve risultare Disabled dopo la scrittura riuscita"
        $written = $fake.ApprovedState['HKLM|Run|AdobeAAMUpdater']
        Assert-Equal 3 $written[0] "il primo byte scritto deve essere 0x03 (Disabled)"
        Assert-Equal 12 $written.Count "il valore scritto deve essere di 12 byte anche quando creato da zero"
    } finally { Remove-FakeStartupRegistry }
}

Invoke-Test "T07 - voce Enabled CON un flag StartupApproved preesistente (formato Enabled) preserva gli altri 11 byte, cambia solo il primo" {
    $entry = [PSCustomObject]@{ Name = 'AdobeAAMUpdater'; Hive = 'HKLM'; ApprovedSubkey = 'Run'; Status = 'Enabled'; Protected = $false; Candidate = $true }
    $preexisting = [byte[]](2, 10, 20, 30, 40, 50, 60, 70, 80, 90, 100, 110)
    $fake = New-FakeStartupRegistry -ApprovedEntries @{ 'HKLM|Run|AdobeAAMUpdater' = $preexisting }
    try {
        $result = Disable-WouStartupEntry -Entry $entry
        Assert-Equal 'Disabled' $result.Outcome "deve risultare Disabled"
        $written = $fake.ApprovedState['HKLM|Run|AdobeAAMUpdater']
        Assert-Equal 3 $written[0] "il primo byte deve diventare 0x03"
        for ($i = 1; $i -lt 12; $i++) {
            Assert-Equal $preexisting[$i] $written[$i] "il byte in posizione $i deve restare invariato (mai reinventato)"
        }
    } finally { Remove-FakeStartupRegistry }
}

Invoke-Test "T08 - la scrittura completa senza eccezioni ma la riverifica non conferma Disabled = Failed (mai un successo sulla sola assenza di errori)" {
    $entry = [PSCustomObject]@{ Name = 'AdobeAAMUpdater'; Hive = 'HKLM'; ApprovedSubkey = 'Run'; Status = 'Enabled'; Protected = $false; Candidate = $true }
    $fake = New-FakeStartupRegistry
    # Sovrascrive Set-ItemProperty perche' non scriva davvero nulla (simula un fallimento silenzioso)
    function global:Set-ItemProperty { param([string]$LiteralPath, [string]$Name, $Value, [string]$Type, [switch]$Force) }
    try {
        $result = Disable-WouStartupEntry -Entry $entry
        Assert-Equal 'Failed' $result.Outcome "senza scrittura reale, la riverifica deve fallire e produrre Failed"
    } finally { Remove-FakeStartupRegistry }
}

# ═════════════════════════════════════════════════════════════════════════════
# T09 - Invoke-WouStartupOptimize: aggregazione, mai tocca le non-candidate
# ═════════════════════════════════════════════════════════════════════════════
Invoke-Test "T09 - Invoke-WouStartupOptimize applica SOLO alle voci candidate, mai a sicurezza/driver o app sconosciute" {
    $fake = New-FakeStartupRegistry -RunEntries @{
        'HKLM|SOFTWARE\Microsoft\Windows\CurrentVersion\Run' = @{
            'MsMpEng' = 'C:\Program Files\Windows Defender\MsMpEng.exe'
            'AdobeAAMUpdater' = 'C:\Program Files\Adobe\AAM\AAMUpdater.exe'
            'AppSconosciutaXYZ' = 'C:\App\app.exe'
        }
    }
    try {
        $run = Invoke-WouStartupOptimize
        Assert-Equal 3 $run.Summary.TotalEntries "devono essere lette tutte e 3 le voci reali"
        Assert-Equal 1 $run.Summary.CandidateEntries "solo AdobeAAMUpdater deve essere candidata"
        Assert-Equal 1 $run.Summary.Disabled "solo la voce candidata deve essere disabilitata"

        $msDefenderResult = $run.Entries | Where-Object { $_.Name -eq 'MsMpEng' }
        Assert-True $msDefenderResult.Protected "MsMpEng deve risultare Protected nella lettura"

        $unknownResult = $run.Entries | Where-Object { $_.Name -eq 'AppSconosciutaXYZ' }
        Assert-True (-not $unknownResult.Candidate) "AppSconosciutaXYZ non deve mai essere candidata (fuori dalla fascia ristretta)"
    } finally { Remove-FakeStartupRegistry }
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
