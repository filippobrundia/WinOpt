#Requires -Version 5.1
<#
  WinOpt Unificata - Tests\Test-PlanExecutor.ps1
  Suite di test automatici per TASK 6 (Plan Executor).

  Stesso harness minimale senza Pester dei task precedenti.
  Domini fittizi, nessuna lettura/scrittura reale di Windows.
#>

Set-StrictMode -Version Latest
$ErrorActionPreference = 'Stop'

. (Join-Path $PSScriptRoot '..\Core\PlanExecutor.ps1')

$Script:TestsRun    = 0
$Script:TestsPassed = 0
$Script:TestsFailed = 0
$Script:FailedNames = @()

function New-TestDir {
    $dir = Join-Path ([System.IO.Path]::GetTempPath()) ("winopt_exec_test_" + [guid]::NewGuid().ToString('N'))
    New-Item -ItemType Directory -Path $dir -Force | Out-Null
    return $dir
}

function Assert-True {
    param([bool]$Condition, [string]$Message)
    if (-not $Condition) { throw "ASSERT FALSE: $Message" }
}

function Assert-Null {
    param($Actual, [string]$Message)
    if ($null -ne $Actual) { throw "ASSERT NULL FAILED: $Message (effettivo='$Actual')" }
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
# Fabbrica di un sistema fittizio: hashtable in memoria + Writer/Reader
# (Reader nel contratto STRUTTURATO di VerifyEngine) + log delle chiamate.
# ─────────────────────────────────────────────────────────────────────────────
function New-FakeExecSystem {
    param([hashtable]$InitialState = @{}, [bool]$WriterThrows = $false, [bool]$WriterIsLying = $false)

    $state = @{}
    foreach ($k in $InitialState.Keys) { $state[$k] = $InitialState[$k] }
    $callLog = New-Object System.Collections.Generic.List[string]

    $writer = {
        param($Name, $Value)
        $callLog.Add("WRITE:$Name")
        if ($WriterThrows) { throw "scrittura simulata fallita" }
        if ($WriterIsLying) { return }   # non applica nulla, ma non lancia errori
        $state[$Name] = $Value
    }.GetNewClosure()

    $reader = {
        param($Name)
        $callLog.Add("READ:$Name")
        if ($state.ContainsKey($Name)) {
            return [PSCustomObject]@{ Status = 'Found'; Value = $state[$Name] }
        }
        return [PSCustomObject]@{ Status = 'NotFound'; Value = $null }
    }.GetNewClosure()

    return [PSCustomObject]@{ State = $state; Writer = $writer; Reader = $reader; CallLog = $callLog }
}

function New-PlanRow {
    param(
        [string]$Domain, [string]$Property, [string]$Action,
        $CurrentValue = $null, $DesiredValue = $null, [string]$ComparisonType = 'Exact'
    )
    return [PSCustomObject]@{
        Domain                = $Domain
        Property              = $Property
        SourceManagementState = 'Managed'
        TargetManagementState = 'Managed'
        CurrentValue          = $CurrentValue
        DesiredValue          = $DesiredValue
        ComparisonType        = $ComparisonType
        Action                = $Action
        Reason                = 'test-fixture'
    }
}

$Domain = '99_EXECDOMAIN'

# ═════════════════════════════════════════════════════════════════════════════
# T01 - NoOp non chiama Writer
# ═════════════════════════════════════════════════════════════════════════════
Invoke-Test "T01 - una riga NoOp non chiama mai il Writer" {
    $dir = New-TestDir
    try {
        $sys = New-FakeExecSystem -InitialState @{ 'P' = 'valore-stabile' }
        $plan = @( (New-PlanRow -Domain $Domain -Property 'P' -Action 'NoOp' -CurrentValue 'valore-stabile' -DesiredValue 'valore-stabile') )

        $result = Invoke-WouPlanExecution -Plan $plan -Writer $sys.Writer -Reader $sys.Reader -AdoptionRoot $dir

        Assert-Equal 'NoOp' $result.Rows[0].ExecutionOutcome "ExecutionOutcome deve essere NoOp"
        Assert-Equal 0 (@($sys.CallLog | Where-Object { $_ -like 'WRITE:*' })).Count "il Writer non deve mai essere chiamato per una riga NoOp"
    } finally {
        Remove-Item -LiteralPath $dir -Recurse -Force -ErrorAction SilentlyContinue
    }
}

# ═════════════════════════════════════════════════════════════════════════════
# T02 - ApplyDesired riuscito -> Verify Match
# ═════════════════════════════════════════════════════════════════════════════
Invoke-Test "T02 - ApplyDesired riuscito produce Applied con VerifyOutcome=Match" {
    $dir = New-TestDir
    try {
        $sys = New-FakeExecSystem -InitialState @{ 'P' = 'vecchio' }
        $plan = @( (New-PlanRow -Domain $Domain -Property 'P' -Action 'ApplyDesired' -CurrentValue 'vecchio' -DesiredValue 'nuovo') )

        $result = Invoke-WouPlanExecution -Plan $plan -Writer $sys.Writer -Reader $sys.Reader -AdoptionRoot $dir
        $row = $result.Rows[0]

        Assert-Equal 'Applied' $row.ExecutionOutcome "ExecutionOutcome deve essere Applied"
        Assert-Equal 'Match' $row.VerifyOutcome "VerifyOutcome deve essere Match"
        Assert-Equal 'nuovo' $row.ActualValue "ActualValue deve riflettere il valore realmente scritto"
        Assert-Equal 'nuovo' $sys.State['P'] "il sistema fittizio deve riflettere davvero il nuovo valore"
    } finally {
        Remove-Item -LiteralPath $dir -Recurse -Force -ErrorAction SilentlyContinue
    }
}

# ═════════════════════════════════════════════════════════════════════════════
# T03 - ApplyDesired con Writer exception -> WriteFailed
# ═════════════════════════════════════════════════════════════════════════════
Invoke-Test "T03 - ApplyDesired con Writer che lancia un'eccezione produce WriteFailed" {
    $dir = New-TestDir
    try {
        $sys = New-FakeExecSystem -InitialState @{ 'P' = 'vecchio' } -WriterThrows $true
        $plan = @( (New-PlanRow -Domain $Domain -Property 'P' -Action 'ApplyDesired' -CurrentValue 'vecchio' -DesiredValue 'nuovo') )

        $result = Invoke-WouPlanExecution -Plan $plan -Writer $sys.Writer -Reader $sys.Reader -AdoptionRoot $dir
        $row = $result.Rows[0]

        Assert-Equal 'WriteFailed' $row.ExecutionOutcome "ExecutionOutcome deve essere WriteFailed"
        Assert-Null $row.VerifyOutcome "VerifyOutcome non deve essere popolato se la scrittura e' fallita: non si e' mai arrivati a verificare nulla"
        Assert-Null $row.ActualValue "ActualValue non deve essere popolato se la scrittura e' fallita"
    } finally {
        Remove-Item -LiteralPath $dir -Recurse -Force -ErrorAction SilentlyContinue
    }
}

# ═════════════════════════════════════════════════════════════════════════════
# T04 - ApplyDesired con Writer inefficace -> VerifyMismatch
# ═════════════════════════════════════════════════════════════════════════════
Invoke-Test "T04 - ApplyDesired con Writer che non applica il valore (ma non lancia errori) produce VerifyMismatch" {
    $dir = New-TestDir
    try {
        $sys = New-FakeExecSystem -InitialState @{ 'P' = 'vecchio' } -WriterIsLying $true
        $plan = @( (New-PlanRow -Domain $Domain -Property 'P' -Action 'ApplyDesired' -CurrentValue 'vecchio' -DesiredValue 'nuovo') )

        $result = Invoke-WouPlanExecution -Plan $plan -Writer $sys.Writer -Reader $sys.Reader -AdoptionRoot $dir
        $row = $result.Rows[0]

        Assert-Equal 'VerifyMismatch' $row.ExecutionOutcome "un Writer che non lancia eccezioni ma non applica il valore non deve mai risultare Applied"
        Assert-Equal 'Mismatch' $row.VerifyOutcome "VerifyOutcome deve essere Mismatch"
        Assert-Equal 'vecchio' $row.ActualValue "ActualValue deve riflettere il valore reale rimasto invariato"
    } finally {
        Remove-Item -LiteralPath $dir -Recurse -Force -ErrorAction SilentlyContinue
    }
}

# ═════════════════════════════════════════════════════════════════════════════
# T05 - RestoreAdoption riuscito usa REALMENTE RestoreEngine
# ═════════════════════════════════════════════════════════════════════════════
Invoke-Test "T05 - RestoreAdoption riuscito delega davvero a RestoreEngine (non una reimplementazione)" {
    $dir = New-TestDir
    try {
        Invoke-DomainAdoptionCapture -Root $dir -Domain $Domain -Properties @{ 'P' = 'ValoreDiAdozione' } | Out-Null

        $sys = New-FakeExecSystem -InitialState @{ 'P' = 'ValoreCorrenteDiverso' }
        $plan = @( (New-PlanRow -Domain $Domain -Property 'P' -Action 'RestoreAdoption' -DesiredValue 'ValoreDiAdozione') )

        $result = Invoke-WouPlanExecution -Plan $plan -Writer $sys.Writer -Reader $sys.Reader -AdoptionRoot $dir
        $row = $result.Rows[0]

        Assert-Equal 'Restored' $row.ExecutionOutcome "ExecutionOutcome deve essere Restored"
        Assert-Equal 'ValoreDiAdozione' $sys.State['P'] "il sistema fittizio deve riflettere il valore di adozione"
        Assert-Equal 'ValoreCorrenteDiverso' $row.PreviousValue "PreviousValue deve provenire da RestoreEngine (letto prima della scrittura)"
        Assert-Equal 'Match' $row.VerifyOutcome "VerifyOutcome deve essere Match"
    } finally {
        Remove-Item -LiteralPath $dir -Recurse -Force -ErrorAction SilentlyContinue
    }
}

# ═════════════════════════════════════════════════════════════════════════════
# T06 - RestoreAdoption fallito non viene dichiarato successo
# ═════════════════════════════════════════════════════════════════════════════
Invoke-Test "T06 - RestoreAdoption con AdoptionSnapshot invalidata a runtime non viene mai dichiarato Restored" {
    $dir = New-TestDir
    try {
        Invoke-DomainAdoptionCapture -Root $dir -Domain $Domain -Properties @{ 'P' = 'ValoreDiAdozione' } | Out-Null
        # Simula un'invalidazione avvenuta DOPO che il Policy Engine ha
        # pianificato l'azione (marker rimosso) - la riga di piano diceva
        # ancora RestoreAdoption, ma all'esecuzione la precondizione non
        # e' piu' soddisfatta.
        $paths = Get-DomainAdoptionPaths -Root $dir -Domain $Domain
        Remove-Item -LiteralPath $paths.MarkerFile -Force

        $sys = New-FakeExecSystem -InitialState @{ 'P' = 'ValoreCorrente' }
        $plan = @( (New-PlanRow -Domain $Domain -Property 'P' -Action 'RestoreAdoption' -DesiredValue 'ValoreDiAdozione') )

        $result = Invoke-WouPlanExecution -Plan $plan -Writer $sys.Writer -Reader $sys.Reader -AdoptionRoot $dir
        $row = $result.Rows[0]

        Assert-Equal 'PreconditionFailed' $row.ExecutionOutcome "una precondizione fallita a runtime non deve MAI risultare Restored"
        Assert-True ($row.ExecutionOutcome -ne 'Restored') "verifica esplicita: non deve mai coincidere con Restored"
        Assert-Equal 'ValoreCorrente' $sys.State['P'] "il sistema fittizio non deve essere stato modificato"
    } finally {
        Remove-Item -LiteralPath $dir -Recurse -Force -ErrorAction SilentlyContinue
    }
}

# ═════════════════════════════════════════════════════════════════════════════
# T07 - Unknown non esegue alcuna scrittura
# ═════════════════════════════════════════════════════════════════════════════
Invoke-Test "T07 - una riga Unknown non chiama ne' Writer ne' Reader e resta Blocked" {
    $dir = New-TestDir
    try {
        $sys = New-FakeExecSystem -InitialState @{ 'P' = 'invariato' }
        $plan = @( (New-PlanRow -Domain $Domain -Property 'P' -Action 'Unknown') )

        $result = Invoke-WouPlanExecution -Plan $plan -Writer $sys.Writer -Reader $sys.Reader -AdoptionRoot $dir
        $row = $result.Rows[0]

        Assert-Equal 'Blocked' $row.ExecutionOutcome "ExecutionOutcome deve essere Blocked"
        Assert-Equal 0 (@($sys.CallLog)).Count "ne' Writer ne' Reader devono essere invocati per una riga Unknown"
    } finally {
        Remove-Item -LiteralPath $dir -Recurse -Force -ErrorAction SilentlyContinue
    }
}

# ═════════════════════════════════════════════════════════════════════════════
# T08 - piano con tutte righe riuscite -> Success
# ═════════════════════════════════════════════════════════════════════════════
Invoke-Test "T08 - un piano con NoOp/Applied/Restored, senza fallimenti ne' Blocked, produce PlanOutcome=Success" {
    $dir = New-TestDir
    try {
        Invoke-DomainAdoptionCapture -Root $dir -Domain $Domain -Properties @{ 'PRestore' = 'AdozioneX' } | Out-Null
        $sys = New-FakeExecSystem -InitialState @{ 'PNoOp' = 'gia-conforme'; 'PApply' = 'vecchio'; 'PRestore' = 'diverso' }

        $plan = @(
            (New-PlanRow -Domain $Domain -Property 'PNoOp'    -Action 'NoOp'            -CurrentValue 'gia-conforme' -DesiredValue 'gia-conforme')
            (New-PlanRow -Domain $Domain -Property 'PApply'   -Action 'ApplyDesired'     -CurrentValue 'vecchio'     -DesiredValue 'nuovo')
            (New-PlanRow -Domain $Domain -Property 'PRestore' -Action 'RestoreAdoption'  -DesiredValue 'AdozioneX')
        )

        $result = Invoke-WouPlanExecution -Plan $plan -Writer $sys.Writer -Reader $sys.Reader -AdoptionRoot $dir

        Assert-Equal 'Success' $result.PlanOutcome "un piano interamente riuscito deve produrre PlanOutcome=Success"
        Assert-Equal 3 $result.Counts.Total "Counts.Total deve contare tutte le righe"
        Assert-Equal 3 $result.Counts.Success "Counts.Success deve contare tutte le righe riuscite"
        Assert-Equal 0 $result.Counts.Failed "Counts.Failed deve essere zero"
        Assert-Equal 0 $result.Counts.Blocked "Counts.Blocked deve essere zero"
    } finally {
        Remove-Item -LiteralPath $dir -Recurse -Force -ErrorAction SilentlyContinue
    }
}

# ═════════════════════════════════════════════════════════════════════════════
# T09 - piano misto successi/fallimenti -> Partial/Failed con semantica esplicita
# ═════════════════════════════════════════════════════════════════════════════
Invoke-Test "T09a - un piano con almeno un successo e almeno un fallimento produce PlanOutcome=Partial" {
    $dir = New-TestDir
    try {
        $sys = New-FakeExecSystem -InitialState @{ 'POk' = 'gia-conforme'; 'PFail' = 'vecchio' } -WriterThrows $false
        # Per ottenere UN fallimento reale in mezzo a un successo, uso due
        # sistemi diversi (un solo Writer/Reader non puo' comportarsi in
        # modo diverso per proprieta' diverse nello stesso test in modo
        # pulito) - piu' semplice: costruiamo il piano con due righe che
        # useranno lo stesso sistema, ma la seconda con un Writer dedicato
        # che lancia eccezioni SOLO per quella proprieta'.
        $callLog = New-Object System.Collections.Generic.List[string]
        $state = @{ 'POk' = 'gia-conforme'; 'PFail' = 'vecchio' }
        $mixedWriter = {
            param($Name, $Value)
            $callLog.Add("WRITE:$Name")
            if ($Name -eq 'PFail') { throw "fallimento simulato solo per PFail" }
            $state[$Name] = $Value
        }.GetNewClosure()
        $mixedReader = {
            param($Name)
            if ($state.ContainsKey($Name)) { return [PSCustomObject]@{ Status = 'Found'; Value = $state[$Name] } }
            return [PSCustomObject]@{ Status = 'NotFound'; Value = $null }
        }.GetNewClosure()

        $plan = @(
            (New-PlanRow -Domain $Domain -Property 'POk'   -Action 'NoOp'         -CurrentValue 'gia-conforme' -DesiredValue 'gia-conforme')
            (New-PlanRow -Domain $Domain -Property 'PFail' -Action 'ApplyDesired' -CurrentValue 'vecchio'      -DesiredValue 'nuovo')
        )

        $result = Invoke-WouPlanExecution -Plan $plan -Writer $mixedWriter -Reader $mixedReader -AdoptionRoot $dir

        Assert-Equal 'Partial' $result.PlanOutcome "un mix di successo e fallimento deve produrre Partial"
        Assert-Equal 1 $result.Counts.Success "un successo atteso"
        Assert-Equal 1 $result.Counts.Failed "un fallimento atteso"
    } finally {
        Remove-Item -LiteralPath $dir -Recurse -Force -ErrorAction SilentlyContinue
    }
}

Invoke-Test "T09b - un piano dove TUTTO fallisce (nessun successo) produce PlanOutcome=Failed, non Partial" {
    $dir = New-TestDir
    try {
        $sys = New-FakeExecSystem -InitialState @{ 'P1' = 'vecchio'; 'P2' = 'vecchio' } -WriterThrows $true
        $plan = @(
            (New-PlanRow -Domain $Domain -Property 'P1' -Action 'ApplyDesired' -CurrentValue 'vecchio' -DesiredValue 'nuovo')
            (New-PlanRow -Domain $Domain -Property 'P2' -Action 'ApplyDesired' -CurrentValue 'vecchio' -DesiredValue 'nuovo')
        )

        $result = Invoke-WouPlanExecution -Plan $plan -Writer $sys.Writer -Reader $sys.Reader -AdoptionRoot $dir

        Assert-Equal 'Failed' $result.PlanOutcome "se nessuna riga riesce, il piano deve essere Failed, non Partial"
        Assert-Equal 0 $result.Counts.Success "zero successi attesi"
        Assert-Equal 2 $result.Counts.Failed "due fallimenti attesi"
    } finally {
        Remove-Item -LiteralPath $dir -Recurse -Force -ErrorAction SilentlyContinue
    }
}

# ═════════════════════════════════════════════════════════════════════════════
# T10 - Piu' domini indipendenti
# ═════════════════════════════════════════════════════════════════════════════
Invoke-Test "T10 - un piano che copre piu' domini esegue ciascuna riga sul proprio dominio senza mescolare i dati" {
    $dir = New-TestDir
    try {
        Invoke-DomainAdoptionCapture -Root $dir -Domain 'DOMAIN_A' -Properties @{ 'P' = 'Adoption-A' } | Out-Null
        Invoke-DomainAdoptionCapture -Root $dir -Domain 'DOMAIN_B' -Properties @{ 'P' = 'Adoption-B' } | Out-Null

        $sys = New-FakeExecSystem -InitialState @{ 'P' = 'ValoreCondivisoIniziale' }
        $plan = @(
            (New-PlanRow -Domain 'DOMAIN_A' -Property 'P' -Action 'RestoreAdoption' -DesiredValue 'Adoption-A')
            (New-PlanRow -Domain 'DOMAIN_B' -Property 'P' -Action 'RestoreAdoption' -DesiredValue 'Adoption-B')
        )

        $result = Invoke-WouPlanExecution -Plan $plan -Writer $sys.Writer -Reader $sys.Reader -AdoptionRoot $dir

        $rowA = $result.Rows | Where-Object { $_.Domain -eq 'DOMAIN_A' }
        $rowB = $result.Rows | Where-Object { $_.Domain -eq 'DOMAIN_B' }
        Assert-Equal 'Restored' $rowA.ExecutionOutcome "DOMAIN_A deve ripristinare il proprio valore di adozione"
        Assert-Equal 'Restored' $rowB.ExecutionOutcome "DOMAIN_B deve ripristinare il proprio valore di adozione"
        # Il sistema fittizio e' condiviso in questo test (stessa proprieta'
        # 'P' scritta due volte in sequenza): l'ultimo valore vince, ma
        # ENTRAMBE le righe devono aver letto/scritto il valore di adozione
        # corretto per il PROPRIO dominio, non quello dell'altro.
        Assert-Equal 'Adoption-A' $rowA.ActualValue "DOMAIN_A non deve aver ripristinato il valore di B"
        Assert-Equal 'Adoption-B' $rowB.ActualValue "DOMAIN_B non deve aver ripristinato il valore di A"
    } finally {
        Remove-Item -LiteralPath $dir -Recurse -Force -ErrorAction SilentlyContinue
    }
}

# ═════════════════════════════════════════════════════════════════════════════
# T11 - Nessuna modifica ad AdoptionSnapshot
# ═════════════════════════════════════════════════════════════════════════════
Invoke-Test "T11 - eseguire un piano (incluse righe RestoreAdoption) non modifica mai i file di AdoptionSnapshot su disco" {
    $dir = New-TestDir
    try {
        Invoke-DomainAdoptionCapture -Root $dir -Domain $Domain -Properties @{ 'P' = 'Adozione' } | Out-Null
        $paths = Get-DomainAdoptionPaths -Root $dir -Domain $Domain
        $hashBefore = (Get-FileHash -LiteralPath $paths.BackupFile -Algorithm SHA256).Hash
        $markerHashBefore = (Get-FileHash -LiteralPath $paths.MarkerFile -Algorithm SHA256).Hash

        $sys = New-FakeExecSystem -InitialState @{ 'P' = 'diverso' }
        $plan = @( (New-PlanRow -Domain $Domain -Property 'P' -Action 'RestoreAdoption' -DesiredValue 'Adozione') )
        Invoke-WouPlanExecution -Plan $plan -Writer $sys.Writer -Reader $sys.Reader -AdoptionRoot $dir | Out-Null

        $hashAfter = (Get-FileHash -LiteralPath $paths.BackupFile -Algorithm SHA256).Hash
        $markerHashAfter = (Get-FileHash -LiteralPath $paths.MarkerFile -Algorithm SHA256).Hash

        Assert-Equal $hashBefore $hashAfter "il file di backup dell'AdoptionSnapshot non deve cambiare"
        Assert-Equal $markerHashBefore $markerHashAfter "il file marker dell'AdoptionSnapshot non deve cambiare"
    } finally {
        Remove-Item -LiteralPath $dir -Recurse -Force -ErrorAction SilentlyContinue
    }
}

# ═════════════════════════════════════════════════════════════════════════════
# T12 - Nessuna modifica a CurrentProfile (State Store)
# ═════════════════════════════════════════════════════════════════════════════
Invoke-Test "T12 - eseguire un piano non modifica in alcun modo il file di stato WinOpt (CurrentProfile incluso)" {
    $dir = New-TestDir
    $statePath = Join-Path $dir "winopt.state.json"
    try {
        Initialize-WinOptState -Path $statePath | Out-Null
        $hashBefore = (Get-FileHash -LiteralPath $statePath -Algorithm SHA256).Hash
        $writeTimeBefore = (Get-Item -LiteralPath $statePath).LastWriteTimeUtc

        $sys = New-FakeExecSystem -InitialState @{ 'P' = 'vecchio' }
        $plan = @( (New-PlanRow -Domain $Domain -Property 'P' -Action 'ApplyDesired' -CurrentValue 'vecchio' -DesiredValue 'nuovo') )
        Invoke-WouPlanExecution -Plan $plan -Writer $sys.Writer -Reader $sys.Reader -AdoptionRoot $dir | Out-Null

        $hashAfter = (Get-FileHash -LiteralPath $statePath -Algorithm SHA256).Hash
        $writeTimeAfter = (Get-Item -LiteralPath $statePath).LastWriteTimeUtc

        Assert-Equal $hashBefore $hashAfter "il file di stato WinOpt non deve essere toccato dall'esecuzione del piano"
        Assert-Equal $writeTimeBefore $writeTimeAfter "il file di stato non deve risultare riscritto"
    } finally {
        Remove-Item -LiteralPath $dir -Recurse -Force -ErrorAction SilentlyContinue
    }
}

# ═════════════════════════════════════════════════════════════════════════════
# T13 - Risultato strutturato completo
# ═════════════════════════════════════════════════════════════════════════════
Invoke-Test "T13 - ogni riga di risultato contiene tutti i campi richiesti, correttamente popolati" {
    $dir = New-TestDir
    try {
        $sys = New-FakeExecSystem -InitialState @{ 'P' = 'vecchio' }
        $plan = @( (New-PlanRow -Domain $Domain -Property 'P' -Action 'ApplyDesired' -CurrentValue 'vecchio' -DesiredValue 'nuovo' -ComparisonType 'Exact') )

        $result = Invoke-WouPlanExecution -Plan $plan -Writer $sys.Writer -Reader $sys.Reader -AdoptionRoot $dir
        $row = $result.Rows[0]

        foreach ($field in @('Domain','Property','PlannedAction','ExecutionOutcome','PreviousValue','TargetValue','ActualValue','VerifyOutcome','Reason')) {
            Assert-True ($row.PSObject.Properties.Name -contains $field) "il risultato per riga deve contenere il campo '$field'"
        }
        Assert-Equal $Domain $row.Domain "Domain deve essere popolato correttamente"
        Assert-Equal 'P' $row.Property "Property deve essere popolato correttamente"
        Assert-Equal 'ApplyDesired' $row.PlannedAction "PlannedAction deve riflettere l'azione decisa dal Policy Engine"
        Assert-Equal 'vecchio' $row.PreviousValue "PreviousValue deve riflettere il CurrentValue del piano"
        Assert-Equal 'nuovo' $row.TargetValue "TargetValue deve riflettere il DesiredValue del piano"
        Assert-True ($null -ne $row.Reason) "Reason deve sempre essere popolato"
    } finally {
        Remove-Item -LiteralPath $dir -Recurse -Force -ErrorAction SilentlyContinue
    }
}

# ═════════════════════════════════════════════════════════════════════════════
# T14 (TASK 9) - ConvertTo-WouBareReaderAdapter preserva NotFound come
# marcatore NotPresent, non lo collassa a $null (bug trovato collegando
# un dominio Registry reale)
# ═════════════════════════════════════════════════════════════════════════════
Invoke-Test "T14 - RestoreAdoption verso una proprieta' Current=NotFound viene verificata correttamente come Restored, non VerifyMismatch" {
    $dir = New-TestDir
    try {
        # AdoptionSnapshot con la proprieta' registrata come ASSENTE
        # all'adozione (esattamente come farebbe un dominio Registry reale
        # per un valore che non esiste).
        $marker = New-WouNotPresentMarker
        Invoke-DomainAdoptionCapture -Root $dir -Domain $Domain -Properties @{ 'P' = $marker } | Out-Null

        # Il sistema fittizio non ha MAI avuto 'P' impostata: il Reader
        # strutturato riporta correttamente Status='NotFound'.
        $writeLog = New-Object System.Collections.Generic.List[string]
        $fakeState = @{}
        $writer = {
            param($n, $v)
            $writeLog.Add("WRITE:$n")
            if (Test-WouIsNotPresent -Value $v) { $fakeState.Remove($n) } else { $fakeState[$n] = $v }
        }.GetNewClosure()
        $reader = {
            param($n)
            if ($fakeState.ContainsKey($n)) { return [PSCustomObject]@{ Status = 'Found'; Value = $fakeState[$n] } }
            return [PSCustomObject]@{ Status = 'NotFound'; Value = $null }
        }.GetNewClosure()

        $plan = @( (New-PlanRow -Domain $Domain -Property 'P' -Action 'RestoreAdoption' -DesiredValue $marker) )
        $result = Invoke-WouPlanExecution -Plan $plan -Writer $writer -Reader $reader -AdoptionRoot $dir
        $row = $result.Rows[0]

        Assert-Equal 'Restored' $row.ExecutionOutcome "assente contro assente deve essere Restored, non VerifyMismatch"
        Assert-Equal 'Match' $row.VerifyOutcome "VerifyOutcome deve essere Match"
    } finally {
        Remove-Item -LiteralPath $dir -Recurse -Force -ErrorAction SilentlyContinue
    }
}

# ═════════════════════════════════════════════════════════════════════════════
# T15 (TASK 11) - NotApplicable in esecuzione: nessuna scrittura, e non
# impedisce PlanOutcome=Success
# ═════════════════════════════════════════════════════════════════════════════
Invoke-Test "T15 - una riga NotApplicable non chiama mai il Writer, e non impedisce PlanOutcome=Success" {
    $dir = New-TestDir
    try {
        $sys = New-FakeExecSystem -InitialState @{ 'PGood' = 'valore-conforme' }
        $plan = @(
            (New-PlanRow -Domain $Domain -Property 'PGood' -Action 'NoOp' -CurrentValue 'valore-conforme' -DesiredValue 'valore-conforme')
            ([PSCustomObject]@{
                Domain = $Domain; Property = 'PAssente'
                SourceManagementState = 'Unmanaged'; TargetManagementState = 'Managed'
                CurrentValue = $null; DesiredValue = 'Automatic'; ComparisonType = 'Exact'
                Action = 'NotApplicable'; Reason = 'ENTITY_NOT_APPLICABLE:test'
            })
        )

        $result = Invoke-WouPlanExecution -Plan $plan -Writer $sys.Writer -Reader $sys.Reader -AdoptionRoot $dir
        $row = $result.Rows | Where-Object { $_.Property -eq 'PAssente' }

        Assert-Equal 'NotApplicable' $row.ExecutionOutcome "ExecutionOutcome deve essere NotApplicable"
        Assert-Equal 0 (@($sys.CallLog | Where-Object { $_ -like 'WRITE:*' })).Count "il Writer non deve mai essere chiamato per una riga NotApplicable"
        Assert-Equal 'Success' $result.PlanOutcome "un piano con NoOp+NotApplicable, senza fallimenti, deve restare Success"
        Assert-Equal 1 $result.Counts.NotApplicable "il conteggio dedicato deve riflettere la riga NotApplicable"
    } finally {
        Remove-Item -LiteralPath $dir -Recurse -Force -ErrorAction SilentlyContinue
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
