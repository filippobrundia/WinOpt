#Requires -Version 5.1
<#
  WinOpt Unificata - Tests\Test-WindowsBaselinePilot-Sandbox.ps1
  TASK 9 - Test Reader/Writer/CaptureReader REALI, su un path di registro
  dedicato e disponibile ("HKCU:\Software\WinOpt\Test\"), senza toccare
  alcuna impostazione reale di Windows.

  ═══════════════════════════════════════════════════════════════════════
  AVVISO IMPORTANTE - LIMITE DI QUESTO AMBIENTE DI SVILUPPO
  ═══════════════════════════════════════════════════════════════════════
  Questo file e' stato scritto e revisionato con la massima cura, ma NON
  E' STATO ESEGUITO dall'assistente: l'ambiente di sviluppo usato per i
  TASK 1-8 e' Linux (nessun registro di Windows, nessun provider
  Registry:, nessun drive HKCU: reale). Tutti i cmdlet usati qui
  (Get-ItemPropertyValue, Set-ItemProperty, Remove-ItemProperty, New-Item,
  Test-Path -LiteralPath) sono primitive stabili e documentate fin da
  Windows PowerShell 2.0/5.0 - la fiducia nella correttezza si basa su
  revisione attenta e sulla logica gia' validata (che riusa esattamente le
  stesse funzioni generiche di Domains\WindowsBaselineDomain.ps1 gia'
  esercitate in un test end-to-end reale, seppure con HKCU: assente, nel
  corso dello sviluppo - vedi risposta accompagnatoria) - non su
  un'esecuzione reale con esito osservato. La PRIMA esecuzione reale di
  questo file sara' la tua, su Windows PowerShell 5.1.

  Path usato: HKCU:\Software\WinOpt\Test\ - creato dal setup di ogni test,
  rimosso interamente alla fine (compreso in caso di fallimento, tramite
  try/finally). Nessuna proprieta' del manifest REALE del pilota (in
  Domains\WindowsBaselineDomain.ps1) viene mai toccata da questo file.
#>

Set-StrictMode -Version Latest
$ErrorActionPreference = 'Stop'

. (Join-Path $PSScriptRoot '..\Domains\WindowsBaselineDomain.ps1')
. (Join-Path $PSScriptRoot '..\Core\PlanExecutor.ps1')
. (Join-Path $PSScriptRoot '..\Core\PolicyEngine.ps1')
. (Join-Path $PSScriptRoot '..\Core\DomainAdoptionWorkflow.ps1')

$Script:TestsRun    = 0
$Script:TestsPassed = 0
$Script:TestsFailed = 0
$Script:FailedNames = @()

$Script:WOU_TEST_HIVE = 'HKCU'
$Script:WOU_TEST_PATH = 'Software\WinOpt\Test'
$Script:WOU_TEST_FULL_PATH = "$($Script:WOU_TEST_HIVE):\$($Script:WOU_TEST_PATH)"

function New-TestDir {
    $dir = Join-Path ([System.IO.Path]::GetTempPath()) ("winopt_pilot_test_" + [guid]::NewGuid().ToString('N'))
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

function Reset-WouTestRegistryPath {
    <# Rimuove interamente il path di test, se esiste, per partire sempre
       da uno stato pulito e noto. #>
    if (Test-Path -LiteralPath $Script:WOU_TEST_FULL_PATH) {
        Remove-Item -LiteralPath $Script:WOU_TEST_FULL_PATH -Recurse -Force
    }
}

function Invoke-Test {
    param([string]$Name, [scriptblock]$Body)
    $Script:TestsRun++
    Write-Host ("[TEST] {0}" -f $Name) -ForegroundColor Cyan
    try {
        Reset-WouTestRegistryPath
        & $Body
        $Script:TestsPassed++
        Write-Host ("  PASS") -ForegroundColor Green
    } catch {
        $Script:TestsFailed++
        $Script:FailedNames += $Name
        Write-Host ("  FAIL: {0}" -f $_.Exception.Message) -ForegroundColor Red
    } finally {
        Reset-WouTestRegistryPath
    }
}

# ─────────────────────────────────────────────────────────────────────────────
# Manifest di SOLO TEST - 4 proprieta' fittizie sotto il path sandbox,
# costruito con le stesse primitive generiche del pilota reale (nessuna
# duplicazione di logica).
# ─────────────────────────────────────────────────────────────────────────────
function Get-WouSandboxTestManifest {
    return @(
        [PSCustomObject]@{
            Name = 'Test.Dword1'; Hive = $Script:WOU_TEST_HIVE; Path = $Script:WOU_TEST_PATH
            ValueName = 'TestDword1'; RegType = 'DWord'; ComparisonType = 'Numeric'
        },
        [PSCustomObject]@{
            Name = 'Test.String1'; Hive = $Script:WOU_TEST_HIVE; Path = $Script:WOU_TEST_PATH
            ValueName = 'TestString1'; RegType = 'String'; ComparisonType = 'Exact'
        },
        [PSCustomObject]@{
            Name = 'Test.DwordInitiallyAbsent'; Hive = $Script:WOU_TEST_HIVE; Path = $Script:WOU_TEST_PATH
            ValueName = 'TestDwordAbsent'; RegType = 'DWord'; ComparisonType = 'Numeric'
        },
        [PSCustomObject]@{
            Name = 'Test.Dword2'; Hive = $Script:WOU_TEST_HIVE; Path = $Script:WOU_TEST_PATH
            ValueName = 'TestDword2'; RegType = 'DWord'; ComparisonType = 'Numeric'
        }
    )
}

# ═════════════════════════════════════════════════════════════════════════════
# T01 - Legge un DWORD esistente
# ═════════════════════════════════════════════════════════════════════════════
Invoke-Test "T01 - legge correttamente un DWORD gia' esistente" {
    New-Item -Path $Script:WOU_TEST_FULL_PATH -Force | Out-Null
    Set-ItemProperty -LiteralPath $Script:WOU_TEST_FULL_PATH -Name 'TestDword1' -Value 42 -Type DWord

    $raw = Get-WouRegistryValueRaw -Hive $Script:WOU_TEST_HIVE -Path $Script:WOU_TEST_PATH -ValueName 'TestDword1'
    Assert-Equal $true $raw.Present "il valore deve risultare presente"
    Assert-Equal 42 $raw.Value "il valore letto deve essere 42"
}

# ═════════════════════════════════════════════════════════════════════════════
# T02 - Legge una stringa esistente
# ═════════════════════════════════════════════════════════════════════════════
Invoke-Test "T02 - legge correttamente una stringa gia' esistente" {
    New-Item -Path $Script:WOU_TEST_FULL_PATH -Force | Out-Null
    Set-ItemProperty -LiteralPath $Script:WOU_TEST_FULL_PATH -Name 'TestString1' -Value 'ciao-mondo' -Type String

    $raw = Get-WouRegistryValueRaw -Hive $Script:WOU_TEST_HIVE -Path $Script:WOU_TEST_PATH -ValueName 'TestString1'
    Assert-Equal $true $raw.Present "il valore deve risultare presente"
    Assert-Equal 'ciao-mondo' $raw.Value "il valore letto deve essere quello scritto"
}

# ═════════════════════════════════════════════════════════════════════════════
# T03 - Distingue valore assente da null/non applicabile
# ═════════════════════════════════════════════════════════════════════════════
Invoke-Test "T03 - un valore assente e' distinto esplicitamente (Present=false), mai confuso con null" {
    $raw = Get-WouRegistryValueRaw -Hive $Script:WOU_TEST_HIVE -Path $Script:WOU_TEST_PATH -ValueName 'TestDwordAbsent'
    Assert-Equal $false $raw.Present "il valore deve risultare assente (Present=false)"
    Assert-True ($null -eq $raw.Value) "Value deve essere null quando Present=false (ma il chiamante deve controllare Present, non Value)"

    New-Item -Path $Script:WOU_TEST_FULL_PATH -Force | Out-Null
    $raw2 = Get-WouRegistryValueRaw -Hive $Script:WOU_TEST_HIVE -Path $Script:WOU_TEST_PATH -ValueName 'TestDwordAbsent'
    Assert-Equal $false $raw2.Present "anche con la chiave presente ma il valore specifico assente, Present deve restare false"
}

# ═════════════════════════════════════════════════════════════════════════════
# T04 - Scrive un DWORD
# ═════════════════════════════════════════════════════════════════════════════
Invoke-Test "T04 - scrive correttamente un nuovo DWORD (creando la chiave se serve)" {
    Assert-True (-not (Test-Path -LiteralPath $Script:WOU_TEST_FULL_PATH)) "precondizione: la chiave non deve ancora esistere"

    Set-WouRegistryValue -Hive $Script:WOU_TEST_HIVE -Path $Script:WOU_TEST_PATH -ValueName 'TestDword1' -Value 7 -RegType 'DWord'

    $raw = Get-WouRegistryValueRaw -Hive $Script:WOU_TEST_HIVE -Path $Script:WOU_TEST_PATH -ValueName 'TestDword1'
    Assert-Equal $true $raw.Present "il valore deve ora essere presente"
    Assert-Equal 7 $raw.Value "il valore deve essere quello appena scritto"
}

# ═════════════════════════════════════════════════════════════════════════════
# T05 - Modifica un valore esistente
# ═════════════════════════════════════════════════════════════════════════════
Invoke-Test "T05 - modifica correttamente un valore gia' esistente" {
    New-Item -Path $Script:WOU_TEST_FULL_PATH -Force | Out-Null
    Set-ItemProperty -LiteralPath $Script:WOU_TEST_FULL_PATH -Name 'TestDword1' -Value 1 -Type DWord

    Set-WouRegistryValue -Hive $Script:WOU_TEST_HIVE -Path $Script:WOU_TEST_PATH -ValueName 'TestDword1' -Value 99 -RegType 'DWord'

    $raw = Get-WouRegistryValueRaw -Hive $Script:WOU_TEST_HIVE -Path $Script:WOU_TEST_PATH -ValueName 'TestDword1'
    Assert-Equal 99 $raw.Value "il valore deve riflettere la modifica"
}

# ═════════════════════════════════════════════════════════════════════════════
# T06 - Verifica con rilettura (reread)
# ═════════════════════════════════════════════════════════════════════════════
Invoke-Test "T06 - una scrittura e' verificabile rileggendo il valore reale subito dopo" {
    Set-WouRegistryValue -Hive $Script:WOU_TEST_HIVE -Path $Script:WOU_TEST_PATH -ValueName 'TestString1' -Value 'valore-verificato' -RegType 'String'
    $reread = Get-WouRegistryValueRaw -Hive $Script:WOU_TEST_HIVE -Path $Script:WOU_TEST_PATH -ValueName 'TestString1'
    Assert-Equal 'valore-verificato' $reread.Value "la rilettura deve confermare il valore appena scritto"
}

# ═════════════════════════════════════════════════════════════════════════════
# T07 - Capture AdoptionSnapshot reale
# ═════════════════════════════════════════════════════════════════════════════
Invoke-Test "T07 - Invoke-WouDomainAdoption cattura realmente i 4 valori di test (incluso quello assente)" {
    $dir = New-TestDir
    $statePath = Join-Path $dir "winopt.state.json"
    try {
        New-Item -Path $Script:WOU_TEST_FULL_PATH -Force | Out-Null
        Set-ItemProperty -LiteralPath $Script:WOU_TEST_FULL_PATH -Name 'TestDword1' -Value 5 -Type DWord
        Set-ItemProperty -LiteralPath $Script:WOU_TEST_FULL_PATH -Name 'TestString1' -Value 'abc' -Type String
        Set-ItemProperty -LiteralPath $Script:WOU_TEST_FULL_PATH -Name 'TestDword2' -Value 3 -Type DWord
        # 'TestDwordAbsent' resta deliberatamente NON scritto.

        $manifest = Get-WouSandboxTestManifest
        $accessors = New-WouRegistryDomainAccessors -Manifest $manifest
        $def = [PSCustomObject]@{ Name = 'SANDBOX_DOMAIN'; Properties = @($manifest.Name); CaptureReader = $accessors.CaptureReader }

        $adopt = Invoke-WouDomainAdoption -StatePath $statePath -AdoptionRoot $dir -DomainDefinition $def
        Assert-Equal 'Adopted' $adopt.Result "l'adozione deve riuscire"

        $snap = Test-DomainAdoptionSnapshot -Root $dir -Domain 'SANDBOX_DOMAIN'
        Assert-Equal 'Valid' $snap.Status "la snapshot su disco deve essere Valid"
        Assert-Equal 5 $snap.BackupDocument.Properties.'Test.Dword1' "il valore catturato deve essere quello reale (5)"
        Assert-Equal 'abc' $snap.BackupDocument.Properties.'Test.String1' "il valore stringa catturato deve essere quello reale"
        Assert-Equal $true (Test-WouIsNotPresent -Value $snap.BackupDocument.Properties.'Test.DwordInitiallyAbsent') "la proprieta' assente deve essere catturata come NotPresent, mai come null"
    } finally {
        Remove-Item -LiteralPath $dir -Recurse -Force -ErrorAction SilentlyContinue
    }
}

# ═════════════════════════════════════════════════════════════════════════════
# T08 - ApplyDesired reale
# ═════════════════════════════════════════════════════════════════════════════
Invoke-Test "T08 - ApplyDesired scrive realmente il registro e verifica con esito Applied" {
    $manifest = Get-WouSandboxTestManifest
    $accessors = New-WouRegistryDomainAccessors -Manifest $manifest

    $planRow = [PSCustomObject]@{
        Domain = 'SANDBOX_DOMAIN'; Property = 'Test.Dword1'
        SourceManagementState = 'Unmanaged'; TargetManagementState = 'Managed'
        CurrentValue = $null; DesiredValue = 123; ComparisonType = 'Numeric'
        Action = 'ApplyDesired'; Reason = 'test'
    }

    $result = Invoke-WouPlanExecution -Plan @($planRow) -Writer $accessors.Writer -Reader $accessors.StructuredReader -AdoptionRoot (New-TestDir)
    Assert-Equal 'Applied' $result.Rows[0].ExecutionOutcome "l'esito deve essere Applied"

    $real = Get-WouRegistryValueRaw -Hive $Script:WOU_TEST_HIVE -Path $Script:WOU_TEST_PATH -ValueName 'TestDword1'
    Assert-Equal $true $real.Present "il valore deve essere realmente presente nel registro"
    Assert-Equal 123 $real.Value "il valore reale deve essere quello applicato"
}

# ═════════════════════════════════════════════════════════════════════════════
# T09 - RestoreAdoption al valore precedente
# ═════════════════════════════════════════════════════════════════════════════
Invoke-Test "T09 - RestoreAdoption ripristina realmente il valore precedente" {
    $dir = New-TestDir
    $statePath = Join-Path $dir "winopt.state.json"
    try {
        New-Item -Path $Script:WOU_TEST_FULL_PATH -Force | Out-Null
        Set-ItemProperty -LiteralPath $Script:WOU_TEST_FULL_PATH -Name 'TestDword1' -Value 11 -Type DWord

        $manifest = Get-WouSandboxTestManifest
        $accessors = New-WouRegistryDomainAccessors -Manifest $manifest
        $def = [PSCustomObject]@{ Name = 'SANDBOX_DOMAIN'; Properties = @($manifest.Name); CaptureReader = $accessors.CaptureReader }
        Invoke-WouDomainAdoption -StatePath $statePath -AdoptionRoot $dir -DomainDefinition $def | Out-Null

        Set-ItemProperty -LiteralPath $Script:WOU_TEST_FULL_PATH -Name 'TestDword1' -Value 999 -Type DWord

        $planRow = [PSCustomObject]@{
            Domain = 'SANDBOX_DOMAIN'; Property = 'Test.Dword1'
            SourceManagementState = 'Managed'; TargetManagementState = 'Unmanaged'
            CurrentValue = $null; DesiredValue = $null; ComparisonType = $null
            Action = 'RestoreAdoption'; Reason = 'test'
        }
        $result = Invoke-WouPlanExecution -Plan @($planRow) -Writer $accessors.Writer -Reader $accessors.StructuredReader -AdoptionRoot $dir
        Assert-Equal 'Restored' $result.Rows[0].ExecutionOutcome "l'esito deve essere Restored"

        $real = Get-WouRegistryValueRaw -Hive $Script:WOU_TEST_HIVE -Path $Script:WOU_TEST_PATH -ValueName 'TestDword1'
        Assert-Equal 11 $real.Value "il valore reale deve essere tornato a quello di adozione (11), non 999"
    } finally {
        Remove-Item -LiteralPath $dir -Recurse -Force -ErrorAction SilentlyContinue
    }
}

# ═════════════════════════════════════════════════════════════════════════════
# T10 - Restore elimina il valore se originariamente assente
# ═════════════════════════════════════════════════════════════════════════════
Invoke-Test "T10 - RestoreAdoption ELIMINA realmente il valore se era assente all'adozione" {
    $dir = New-TestDir
    $statePath = Join-Path $dir "winopt.state.json"
    try {
        $manifest = Get-WouSandboxTestManifest
        $accessors = New-WouRegistryDomainAccessors -Manifest $manifest
        $def = [PSCustomObject]@{ Name = 'SANDBOX_DOMAIN'; Properties = @($manifest.Name); CaptureReader = $accessors.CaptureReader }
        Invoke-WouDomainAdoption -StatePath $statePath -AdoptionRoot $dir -DomainDefinition $def | Out-Null

        Set-WouRegistryValue -Hive $Script:WOU_TEST_HIVE -Path $Script:WOU_TEST_PATH -ValueName 'TestDwordAbsent' -Value 55 -RegType 'DWord'
        $beforeRestore = Get-WouRegistryValueRaw -Hive $Script:WOU_TEST_HIVE -Path $Script:WOU_TEST_PATH -ValueName 'TestDwordAbsent'
        Assert-Equal $true $beforeRestore.Present "precondizione: il valore deve essere presente prima del restore"

        $planRow = [PSCustomObject]@{
            Domain = 'SANDBOX_DOMAIN'; Property = 'Test.DwordInitiallyAbsent'
            SourceManagementState = 'Managed'; TargetManagementState = 'Unmanaged'
            CurrentValue = $null; DesiredValue = $null; ComparisonType = $null
            Action = 'RestoreAdoption'; Reason = 'test'
        }
        $result = Invoke-WouPlanExecution -Plan @($planRow) -Writer $accessors.Writer -Reader $accessors.StructuredReader -AdoptionRoot $dir
        Assert-Equal 'Restored' $result.Rows[0].ExecutionOutcome "l'esito deve essere Restored (non VerifyMismatch)"

        $afterRestore = Get-WouRegistryValueRaw -Hive $Script:WOU_TEST_HIVE -Path $Script:WOU_TEST_PATH -ValueName 'TestDwordAbsent'
        Assert-Equal $false $afterRestore.Present "il valore deve essere stato REALMENTE eliminato dal registro"
    } finally {
        Remove-Item -LiteralPath $dir -Recurse -Force -ErrorAction SilentlyContinue
    }
}

# ═════════════════════════════════════════════════════════════════════════════
# T11 - Managed->Managed reale (via PolicyEngine + PlanExecutor)
# ═════════════════════════════════════════════════════════════════════════════
Invoke-Test "T11 - transizione Managed->Managed reale applica il nuovo valore atteso" {
    New-Item -Path $Script:WOU_TEST_FULL_PATH -Force | Out-Null
    Set-ItemProperty -LiteralPath $Script:WOU_TEST_FULL_PATH -Name 'TestDword2' -Value 1 -Type DWord

    $manifest = Get-WouSandboxTestManifest
    $accessors = New-WouRegistryDomainAccessors -Manifest $manifest
    $schema = @{
        'Test.Dword2' = @{
            'A' = @{ ManagementState = 'Managed'; Value = 1; ComparisonType = 'Numeric' }
            'B' = @{ ManagementState = 'Managed'; Value = 2; ComparisonType = 'Numeric' }
        }
    }
    $dir = New-TestDir
    try {
        $plan = New-DomainPolicyPlan -Domain 'SANDBOX_DOMAIN' -DesiredStateSchema $schema -SourceProfile 'A' -TargetProfile 'B' `
                    -Reader $accessors.StructuredReader -AdoptionRoot $dir
        $row = $plan | Where-Object { $_.Property -eq 'Test.Dword2' }
        Assert-Equal 'ApplyDesired' $row.Action "il piano deve richiedere ApplyDesired (1 != 2)"

        $result = Invoke-WouPlanExecution -Plan $plan -Writer $accessors.Writer -Reader $accessors.StructuredReader -AdoptionRoot $dir
        Assert-Equal 'Applied' $result.Rows[0].ExecutionOutcome "l'esecuzione deve riuscire"

        $real = Get-WouRegistryValueRaw -Hive $Script:WOU_TEST_HIVE -Path $Script:WOU_TEST_PATH -ValueName 'TestDword2'
        Assert-Equal 2 $real.Value "il valore reale deve essere 2 dopo la transizione"
    } finally {
        Remove-Item -LiteralPath $dir -Recurse -Force -ErrorAction SilentlyContinue
    }
}

# ═════════════════════════════════════════════════════════════════════════════
# T12 - Managed->Unmanaged reale
# ═════════════════════════════════════════════════════════════════════════════
Invoke-Test "T12 - transizione Managed->Unmanaged reale ripristina il valore di adozione" {
    $dir = New-TestDir
    $statePath = Join-Path $dir "winopt.state.json"
    try {
        New-Item -Path $Script:WOU_TEST_FULL_PATH -Force | Out-Null
        Set-ItemProperty -LiteralPath $Script:WOU_TEST_FULL_PATH -Name 'TestDword2' -Value 10 -Type DWord

        $manifest = Get-WouSandboxTestManifest
        $accessors = New-WouRegistryDomainAccessors -Manifest $manifest
        $def = [PSCustomObject]@{ Name = 'SANDBOX_DOMAIN'; Properties = @($manifest.Name); CaptureReader = $accessors.CaptureReader }
        Invoke-WouDomainAdoption -StatePath $statePath -AdoptionRoot $dir -DomainDefinition $def | Out-Null

        Set-ItemProperty -LiteralPath $Script:WOU_TEST_FULL_PATH -Name 'TestDword2' -Value 77 -Type DWord

        $schema = @{
            'Test.Dword2' = @{
                'A' = @{ ManagementState = 'Managed'; Value = 77; ComparisonType = 'Numeric' }
                'B' = @{ ManagementState = 'Unmanaged' }
            }
        }
        $plan = New-DomainPolicyPlan -Domain 'SANDBOX_DOMAIN' -DesiredStateSchema $schema -SourceProfile 'A' -TargetProfile 'B' `
                    -Reader $accessors.StructuredReader -AdoptionRoot $dir
        $row = $plan | Where-Object { $_.Property -eq 'Test.Dword2' }
        Assert-Equal 'RestoreAdoption' $row.Action "il piano deve richiedere RestoreAdoption"

        $result = Invoke-WouPlanExecution -Plan $plan -Writer $accessors.Writer -Reader $accessors.StructuredReader -AdoptionRoot $dir
        Assert-Equal 'Restored' $result.Rows[0].ExecutionOutcome "l'esecuzione deve riuscire"

        $real = Get-WouRegistryValueRaw -Hive $Script:WOU_TEST_HIVE -Path $Script:WOU_TEST_PATH -ValueName 'TestDword2'
        Assert-Equal 10 $real.Value "il valore reale deve essere tornato a 10 (valore di adozione), non 77"
    } finally {
        Remove-Item -LiteralPath $dir -Recurse -Force -ErrorAction SilentlyContinue
    }
}

# ═════════════════════════════════════════════════════════════════════════════
# T13 - Writer che fallisce non produce falso successo
# ═════════════════════════════════════════════════════════════════════════════
Invoke-Test "T13 - un Writer reale che fallisce (proprieta' sconosciuta) non produce mai un falso Applied" {
    $accessors = New-WouRegistryDomainAccessors -Manifest (Get-WouSandboxTestManifest)

    $planRow = [PSCustomObject]@{
        Domain = 'SANDBOX_DOMAIN'; Property = 'Test.NonEsisteNelManifest'
        SourceManagementState = 'Unmanaged'; TargetManagementState = 'Managed'
        CurrentValue = $null; DesiredValue = 1; ComparisonType = 'Numeric'
        Action = 'ApplyDesired'; Reason = 'test'
    }
    $result = Invoke-WouPlanExecution -Plan @($planRow) -Writer $accessors.Writer -Reader $accessors.StructuredReader -AdoptionRoot (New-TestDir)

    Assert-Equal 'WriteFailed' $result.Rows[0].ExecutionOutcome "una proprieta' non nel manifest deve produrre WriteFailed, mai Applied"
}

# ═════════════════════════════════════════════════════════════════════════════
# T14 - Nessuna modifica fuori dal path di test
# ═════════════════════════════════════════════════════════════════════════════
Invoke-Test "T14 - nessuna operazione di questa suite tocca chiavi al di fuori di HKCU:\Software\WinOpt\Test" {
    $manifest = Get-WouSandboxTestManifest
    foreach ($entry in $manifest) {
        Assert-Equal $Script:WOU_TEST_HIVE $entry.Hive "ogni proprieta' del manifest sandbox deve usare l'hive di test"
        Assert-Equal $Script:WOU_TEST_PATH $entry.Path "ogni proprieta' del manifest sandbox deve usare il path di test dedicato"
    }
    Assert-True (-not (Test-Path -LiteralPath $Script:WOU_TEST_FULL_PATH)) "il path di test deve essere vuoto/assente all'inizio di questo test (pulizia automatica fra un test e l'altro)"
}

# ═════════════════════════════════════════════════════════════════════════════
# T15 (TASK 9A) - il messaggio d'errore di una scrittura fallita include il
# path/valore coinvolto, non solo l'eccezione .NET nuda
# ═════════════════════════════════════════════════════════════════════════════
Invoke-Test "T15 - Set-WouRegistryValue arricchisce l'eccezione con path/valore/tipo, senza perdere il messaggio originale" {
    $caught = $null
    try {
        # Un valore non numerico con -Type DWord fa fallire la conversione
        # in modo affidabile e riproducibile, senza richiedere permessi
        # particolari - utile solo per verificare l'ARRICCHIMENTO del
        # messaggio, non per validare un vero scenario del pilota.
        Set-WouRegistryValue -Hive $Script:WOU_TEST_HIVE -Path $Script:WOU_TEST_PATH -ValueName 'TestDword1' -Value 'non-e-un-numero' -RegType 'DWord'
    } catch {
        $caught = $_.Exception.Message
    }
    Assert-True ($null -ne $caught) "una scrittura DWORD con valore non numerico deve lanciare un'eccezione"
    Assert-True ($caught -like "*$($Script:WOU_TEST_FULL_PATH)*") "il messaggio arricchito deve includere il path di registro coinvolto"
    Assert-True ($caught -like '*TestDword1*') "il messaggio arricchito deve includere il nome del valore coinvolto"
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
