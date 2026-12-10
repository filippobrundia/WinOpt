#Requires -Version 5.1
<#
  WinOpt Unificata - Tests\Test-ProfileTransitionOrchestrator.ps1
  Suite di test automatici per TASK 7 (Profile Transition Orchestrator).

  Stesso harness minimale senza Pester dei task precedenti.
  Domini/profili fittizi, nessuna lettura/scrittura reale di Windows.
#>

Set-StrictMode -Version Latest
$ErrorActionPreference = 'Stop'

. (Join-Path $PSScriptRoot '..\Core\ProfileTransitionOrchestrator.ps1')

$Script:TestsRun    = 0
$Script:TestsPassed = 0
$Script:TestsFailed = 0
$Script:FailedNames = @()

function New-TestDir {
    $dir = Join-Path ([System.IO.Path]::GetTempPath()) ("winopt_orch_test_" + [guid]::NewGuid().ToString('N'))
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

$KnownProfiles = @('A', 'B', 'C')

function New-FakeExecSystem {
    param([hashtable]$InitialState = @{}, [bool]$WriterThrows = $false, [string[]]$ThrowOnlyFor = @())
    $state = @{}
    foreach ($k in $InitialState.Keys) { $state[$k] = $InitialState[$k] }
    $writer = {
        param($Name, $Value)
        if ($WriterThrows -and ($ThrowOnlyFor.Count -eq 0 -or $ThrowOnlyFor -contains $Name)) {
            throw "scrittura simulata fallita per $Name"
        }
        $state[$Name] = $Value
    }.GetNewClosure()
    $reader = {
        param($Name)
        if ($state.ContainsKey($Name)) { return [PSCustomObject]@{ Status = 'Found'; Value = $state[$Name] } }
        return [PSCustomObject]@{ Status = 'NotFound'; Value = $null }
    }.GetNewClosure()
    return [PSCustomObject]@{ State = $state; Writer = $writer; Reader = $reader }
}

function Get-SimpleSchema {
    <# Una proprieta' Managed in A/B con valori diversi - il caso base per
       quasi tutti i test di questa suite. #>
    return @{
        'Prop1' = @{
            'A' = @{ ManagementState = 'Managed'; Value = 'A-Value'; ComparisonType = 'Exact' }
            'B' = @{ ManagementState = 'Managed'; Value = 'B-Value'; ComparisonType = 'Exact' }
            'C' = @{ ManagementState = 'Managed'; Value = 'C-Value'; ComparisonType = 'Exact' }
        }
    }
}

function Get-SchemaWithUnmanagedInB {
    <# Managed in A, Unmanaged in B -> esercita Managed->Unmanaged nella
       transizione A->B. #>
    return @{
        'Prop1' = @{
            'A' = @{ ManagementState = 'Managed'; Value = 'A-Value'; ComparisonType = 'Exact' }
            'B' = @{ ManagementState = 'Unmanaged' }
            'C' = @{ ManagementState = 'Unmanaged' }
        }
    }
}

function New-DomainWithAdoption {
    param([string]$Root, [string]$Domain = '99_ORCHDOMAIN', [hashtable]$AdoptionProps = @{ 'Prop1' = 'Adoption-Value' })
    Invoke-DomainAdoptionCapture -Root $Root -Domain $Domain -Properties $AdoptionProps | Out-Null
    return $Domain
}

function New-StateAt {
    param([string]$StatePath, [string]$Profile)
    Initialize-WinOptState -Path $StatePath | Out-Null
    if ($null -ne $Profile) {
        $s = (Get-WinOptState -Path $StatePath).State
        $s.CurrentProfile = $Profile
        Save-WinOptState -Path $StatePath -StateObject $s | Out-Null
    }
}

# ═════════════════════════════════════════════════════════════════════════════
# T01 - Transizione A->B completamente riuscita
# ═════════════════════════════════════════════════════════════════════════════
Invoke-Test "T01 - transizione A->B interamente riuscita aggiorna CurrentProfile=B, PreviousProfile=A, ProfileConsistency=Consistent" {
    $dir = New-TestDir
    $statePath = Join-Path $dir "winopt.state.json"
    try {
        $domain = New-DomainWithAdoption -Root $dir
        New-StateAt -StatePath $statePath -Profile 'A'
        $sys = New-FakeExecSystem -InitialState @{ 'Prop1' = 'A-Value' }

        $spec = @{ Domain = $domain; Schema = (Get-SimpleSchema); Reader = $sys.Reader; Writer = $sys.Writer }
        $result = Invoke-WouProfileTransition -StatePath $statePath -AdoptionRoot $dir -TargetProfile 'B' -DomainSpecs @($spec) -KnownProfiles $KnownProfiles

        Assert-Equal 'Committed' $result.TransitionOutcome "la transizione deve risultare Committed"
        Assert-Equal 'Success' $result.PlanOutcome "il PlanOutcome complessivo deve essere Success"

        $final = (Get-WinOptState -Path $statePath).State
        Assert-Equal 'B' $final.CurrentProfile "CurrentProfile deve diventare B"
        Assert-Equal 'A' $final.PreviousProfile "PreviousProfile deve diventare A"
        Assert-Equal 'Consistent' $final.ProfileConsistency "ProfileConsistency deve essere Consistent"
        Assert-Equal 'Completed' $final.ProfileTransition.Status "ProfileTransition.Status deve essere Completed"
        Assert-True ($null -ne $final.ProfileTransition.CompletedAt) "CompletedAt deve essere valorizzato"
    } finally {
        Remove-Item -LiteralPath $dir -Recurse -Force -ErrorAction SilentlyContinue
    }
}

# ═════════════════════════════════════════════════════════════════════════════
# T02 - CurrentProfile non cambia PRIMA del completamento
# ═════════════════════════════════════════════════════════════════════════════
Invoke-Test "T02 - CurrentProfile resta il valore di partenza durante l'esecuzione (TransitionInProgress), cambia solo a fine transizione" {
    $dir = New-TestDir
    $statePath = Join-Path $dir "winopt.state.json"
    try {
        $domain = New-DomainWithAdoption -Root $dir
        New-StateAt -StatePath $statePath -Profile 'A'

        # Writer che, PRIMA di scrivere, controlla lo stato del file: se
        # CurrentProfile fosse gia' stato aggiornato a meta' esecuzione,
        # lo vedremmo qui.
        $sawPrematureUpdate = [ref]$false
        $state = @{ 'Prop1' = 'A-Value' }
        $writer = {
            param($Name, $Value)
            $midState = (Get-WinOptState -Path $statePath).State
            if ($midState.CurrentProfile -eq 'B') { $sawPrematureUpdate.Value = $true }
            $state[$Name] = $Value
        }.GetNewClosure()
        $reader = {
            param($Name)
            if ($state.ContainsKey($Name)) { return [PSCustomObject]@{ Status = 'Found'; Value = $state[$Name] } }
            return [PSCustomObject]@{ Status = 'NotFound'; Value = $null }
        }.GetNewClosure()

        $spec = @{ Domain = $domain; Schema = (Get-SimpleSchema); Reader = $reader; Writer = $writer }
        Invoke-WouProfileTransition -StatePath $statePath -AdoptionRoot $dir -TargetProfile 'B' -DomainSpecs @($spec) -KnownProfiles $KnownProfiles | Out-Null

        Assert-True (-not $sawPrematureUpdate.Value) "CurrentProfile non deve MAI risultare gia' 'B' durante l'esecuzione del piano"
    } finally {
        Remove-Item -LiteralPath $dir -Recurse -Force -ErrorAction SilentlyContinue
    }
}

# ═════════════════════════════════════════════════════════════════════════════
# T03 - Piano con Unknown gia' noto -> nessuna scrittura, transizione bloccata
# ═════════════════════════════════════════════════════════════════════════════
Invoke-Test "T03 - un Unknown gia' noto in pianificazione blocca l'INTERA transizione, senza scrivere nulla (nemmeno i metadati)" {
    $dir = New-TestDir
    $statePath = Join-Path $dir "winopt.state.json"
    try {
        $domain = New-DomainWithAdoption -Root $dir
        New-StateAt -StatePath $statePath -Profile 'A'
        $stateHashBefore = (Get-FileHash -LiteralPath $statePath -Algorithm SHA256).Hash

        # Reader che rende IRRIMEDIABILMENTE Unknown la proprieta' (ReadError).
        $writerCalled = [ref]$false
        $writer = { param($n, $v) $writerCalled.Value = $true }.GetNewClosure()
        $reader = { param($n) [PSCustomObject]@{ Status = 'ReadError'; Value = $null; ErrorMessage = 'simulato' } }.GetNewClosure()

        $spec = @{ Domain = $domain; Schema = (Get-SimpleSchema); Reader = $reader; Writer = $writer }
        $result = Invoke-WouProfileTransition -StatePath $statePath -AdoptionRoot $dir -TargetProfile 'B' -DomainSpecs @($spec) -KnownProfiles $KnownProfiles

        Assert-Equal 'Blocked' $result.TransitionOutcome "TransitionOutcome deve essere Blocked"
        Assert-Equal 'PLAN_CONTAINS_UNKNOWN_ROWS' $result.Reason "il motivo deve essere esplicito"
        Assert-True (-not $writerCalled.Value) "il Writer non deve mai essere invocato"

        $stateHashAfter = (Get-FileHash -LiteralPath $statePath -Algorithm SHA256).Hash
        Assert-Equal $stateHashBefore $stateHashAfter "lo state file non deve essere toccato, nemmeno per i metadati di transizione"
    } finally {
        Remove-Item -LiteralPath $dir -Recurse -Force -ErrorAction SilentlyContinue
    }
}

# ═════════════════════════════════════════════════════════════════════════════
# T04/T05 - una riga fallisce dopo che altre riescono -> CurrentProfile resta A, ProfileConsistency=Partial
# ═════════════════════════════════════════════════════════════════════════════
Invoke-Test "T04-T05 - un fallimento parziale lascia CurrentProfile=A e marca ProfileConsistency=Partial (mai Consistent)" {
    $dir = New-TestDir
    $statePath = Join-Path $dir "winopt.state.json"
    try {
        $domain = New-DomainWithAdoption -Root $dir -AdoptionProps @{ 'PropOk' = 'Adoption-Ok'; 'PropFail' = 'Adoption-Fail' }
        New-StateAt -StatePath $statePath -Profile 'A'

        $schema = @{
            'PropOk' = @{
                'A' = @{ ManagementState = 'Managed'; Value = 'A-Ok'; ComparisonType = 'Exact' }
                'B' = @{ ManagementState = 'Managed'; Value = 'B-Ok'; ComparisonType = 'Exact' }
            }
            'PropFail' = @{
                'A' = @{ ManagementState = 'Managed'; Value = 'A-Fail'; ComparisonType = 'Exact' }
                'B' = @{ ManagementState = 'Managed'; Value = 'B-Fail'; ComparisonType = 'Exact' }
            }
        }
        $sys = New-FakeExecSystem -InitialState @{ 'PropOk' = 'A-Ok'; 'PropFail' = 'A-Fail' } -WriterThrows $true -ThrowOnlyFor @('PropFail')

        $spec = @{ Domain = $domain; Schema = $schema; Reader = $sys.Reader; Writer = $sys.Writer }
        $result = Invoke-WouProfileTransition -StatePath $statePath -AdoptionRoot $dir -TargetProfile 'B' -DomainSpecs @($spec) -KnownProfiles $KnownProfiles

        Assert-Equal 'NotCommitted' $result.TransitionOutcome "TransitionOutcome deve essere NotCommitted"
        Assert-Equal 'Partial' $result.PlanOutcome "PlanOutcome deve essere Partial (un successo + un fallimento)"

        $final = (Get-WinOptState -Path $statePath).State
        Assert-Equal 'A' $final.CurrentProfile "CurrentProfile deve restare A"
        Assert-Equal 'Partial' $final.ProfileConsistency "ProfileConsistency deve essere Partial, mai Consistent"
        Assert-True ($final.ProfileConsistency -ne 'Consistent') "verifica esplicita: non deve mai dichiararsi coerente con A senza segnalare la divergenza"
        Assert-Equal 'B-Ok' $sys.State['PropOk'] "PropOk deve essere stata realmente scritta verso B, a dimostrazione della divergenza reale da A"
    } finally {
        Remove-Item -LiteralPath $dir -Recurse -Force -ErrorAction SilentlyContinue
    }
}

# ═════════════════════════════════════════════════════════════════════════════
# T06 - TransitionInProgress scritto prima dell'esecuzione
# ═════════════════════════════════════════════════════════════════════════════
Invoke-Test "T06 - TransitionInProgress viene persistito prima che qualunque scrittura reale avvenga" {
    $dir = New-TestDir
    $statePath = Join-Path $dir "winopt.state.json"
    try {
        $domain = New-DomainWithAdoption -Root $dir
        New-StateAt -StatePath $statePath -Profile 'A'

        $sawInProgress = [ref]$false
        $state = @{ 'Prop1' = 'A-Value' }
        $writer = {
            param($n, $v)
            $mid = (Get-WinOptState -Path $statePath).State
            if ($mid.ProfileConsistency -eq 'TransitionInProgress') { $sawInProgress.Value = $true }
            $state[$n] = $v
        }.GetNewClosure()
        $reader = {
            param($n)
            if ($state.ContainsKey($n)) { return [PSCustomObject]@{ Status = 'Found'; Value = $state[$n] } }
            return [PSCustomObject]@{ Status = 'NotFound'; Value = $null }
        }.GetNewClosure()

        $spec = @{ Domain = $domain; Schema = (Get-SimpleSchema); Reader = $reader; Writer = $writer }
        Invoke-WouProfileTransition -StatePath $statePath -AdoptionRoot $dir -TargetProfile 'B' -DomainSpecs @($spec) -KnownProfiles $KnownProfiles | Out-Null

        Assert-True $sawInProgress.Value "il Writer deve vedere ProfileConsistency=TransitionInProgress gia' persistito quando viene invocato"
    } finally {
        Remove-Item -LiteralPath $dir -Recurse -Force -ErrorAction SilentlyContinue
    }
}

# ═════════════════════════════════════════════════════════════════════════════
# T07 - Crash simulato dopo InProgress -> riconosciuto come Interrupted
# ═════════════════════════════════════════════════════════════════════════════
Invoke-Test "T07 - un TransitionInProgress trovato in una nuova lettura viene riconosciuto come Interrupted, senza modificare nulla" {
    $dir = New-TestDir
    $statePath = Join-Path $dir "winopt.state.json"
    try {
        New-StateAt -StatePath $statePath -Profile 'A'
        Set-WouTransitionInProgress -StatePath $statePath -SourceProfile 'A' -TargetProfile 'B' | Out-Null

        $hashBefore = (Get-FileHash -LiteralPath $statePath -Algorithm SHA256).Hash
        $crash = Test-WouTransitionCrashState -StatePath $statePath
        $hashAfter = (Get-FileHash -LiteralPath $statePath -Algorithm SHA256).Hash

        Assert-Equal 'Interrupted' $crash.Status "deve essere riconosciuto come Interrupted"
        Assert-Equal 'A' $crash.SourceProfile "SourceProfile deve essere riportato correttamente"
        Assert-Equal 'B' $crash.TargetProfile "TargetProfile deve essere riportato correttamente"
        Assert-Equal $hashBefore $hashAfter "la diagnosi non deve modificare il file di stato (nessun resume automatico)"
    } finally {
        Remove-Item -LiteralPath $dir -Recurse -Force -ErrorAction SilentlyContinue
    }
}

# ═════════════════════════════════════════════════════════════════════════════
# T08 - Seconda transizione mentre una e' InProgress -> bloccata
# ═════════════════════════════════════════════════════════════════════════════
Invoke-Test "T08 - avviare una transizione mentre un'altra e' gia' InProgress viene bloccato al preflight" {
    $dir = New-TestDir
    $statePath = Join-Path $dir "winopt.state.json"
    try {
        $domain = New-DomainWithAdoption -Root $dir
        New-StateAt -StatePath $statePath -Profile 'A'
        Set-WouTransitionInProgress -StatePath $statePath -SourceProfile 'A' -TargetProfile 'B' | Out-Null

        $sys = New-FakeExecSystem -InitialState @{ 'Prop1' = 'A-Value' }
        $spec = @{ Domain = $domain; Schema = (Get-SimpleSchema); Reader = $sys.Reader; Writer = $sys.Writer }
        $result = Invoke-WouProfileTransition -StatePath $statePath -AdoptionRoot $dir -TargetProfile 'C' -DomainSpecs @($spec) -KnownProfiles $KnownProfiles

        Assert-Equal 'Blocked' $result.TransitionOutcome "la seconda transizione deve essere bloccata"
        Assert-True ($result.Reason -like '*ANOTHER_TRANSITION_IN_PROGRESS*') "il motivo deve indicare esplicitamente una transizione gia' in corso"
    } finally {
        Remove-Item -LiteralPath $dir -Recurse -Force -ErrorAction SilentlyContinue
    }
}

# ═════════════════════════════════════════════════════════════════════════════
# T09 - Target profile inesistente -> nessuna modifica
# ═════════════════════════════════════════════════════════════════════════════
Invoke-Test "T09 - un profilo target non riconosciuto blocca la transizione senza modificare nulla" {
    $dir = New-TestDir
    $statePath = Join-Path $dir "winopt.state.json"
    try {
        $domain = New-DomainWithAdoption -Root $dir
        New-StateAt -StatePath $statePath -Profile 'A'
        $hashBefore = (Get-FileHash -LiteralPath $statePath -Algorithm SHA256).Hash

        $sys = New-FakeExecSystem -InitialState @{ 'Prop1' = 'A-Value' }
        $spec = @{ Domain = $domain; Schema = (Get-SimpleSchema); Reader = $sys.Reader; Writer = $sys.Writer }
        $result = Invoke-WouProfileTransition -StatePath $statePath -AdoptionRoot $dir -TargetProfile 'ZZZ_INESISTENTE' -DomainSpecs @($spec) -KnownProfiles $KnownProfiles

        Assert-Equal 'Blocked' $result.TransitionOutcome "un target sconosciuto deve bloccare la transizione"
        Assert-True ($result.Reason -like '*UNKNOWN_TARGET_PROFILE*') "il motivo deve essere esplicito"
        $hashAfter = (Get-FileHash -LiteralPath $statePath -Algorithm SHA256).Hash
        Assert-Equal $hashBefore $hashAfter "lo state file non deve essere modificato"
    } finally {
        Remove-Item -LiteralPath $dir -Recurse -Force -ErrorAction SilentlyContinue
    }
}

# ═════════════════════════════════════════════════════════════════════════════
# T10 - State file corrotto -> nessuna modifica
# ═════════════════════════════════════════════════════════════════════════════
Invoke-Test "T10 - uno state file corrotto blocca la transizione al preflight, senza tentare nulla" {
    $dir = New-TestDir
    $statePath = Join-Path $dir "winopt.state.json"
    try {
        $domain = New-DomainWithAdoption -Root $dir
        Set-Content -LiteralPath $statePath -Value "{ non e' json valido [[[" -Encoding UTF8 -NoNewline
        $rawBefore = Get-Content -LiteralPath $statePath -Raw

        $sys = New-FakeExecSystem -InitialState @{ 'Prop1' = 'A-Value' }
        $spec = @{ Domain = $domain; Schema = (Get-SimpleSchema); Reader = $sys.Reader; Writer = $sys.Writer }
        $result = Invoke-WouProfileTransition -StatePath $statePath -AdoptionRoot $dir -TargetProfile 'B' -DomainSpecs @($spec) -KnownProfiles $KnownProfiles

        Assert-Equal 'Blocked' $result.TransitionOutcome "uno state file corrotto deve bloccare la transizione"
        Assert-True ($result.Reason -like '*STATE_NOT_VALID*') "il motivo deve indicare lo stato non valido"

        $rawAfter = Get-Content -LiteralPath $statePath -Raw
        Assert-Equal $rawBefore $rawAfter "il file corrotto non deve essere ne' riparato ne' sovrascritto"
    } finally {
        Remove-Item -LiteralPath $dir -Recurse -Force -ErrorAction SilentlyContinue
    }
}

# ═════════════════════════════════════════════════════════════════════════════
# T11 - Transizione A->A gia' coerente -> Success senza scritture reali
# ═════════════════════════════════════════════════════════════════════════════
Invoke-Test "T11 - una transizione A->A gia' conforme produce Success con sole righe NoOp, nessuna scrittura reale" {
    $dir = New-TestDir
    $statePath = Join-Path $dir "winopt.state.json"
    try {
        $domain = New-DomainWithAdoption -Root $dir
        New-StateAt -StatePath $statePath -Profile 'A'

        $writeCount = [ref]0
        $state = @{ 'Prop1' = 'A-Value' }
        $writer = { param($n, $v) $writeCount.Value++; $state[$n] = $v }.GetNewClosure()
        $reader = {
            param($n)
            if ($state.ContainsKey($n)) { return [PSCustomObject]@{ Status = 'Found'; Value = $state[$n] } }
            return [PSCustomObject]@{ Status = 'NotFound'; Value = $null }
        }.GetNewClosure()

        $spec = @{ Domain = $domain; Schema = (Get-SimpleSchema); Reader = $reader; Writer = $writer }
        $result = Invoke-WouProfileTransition -StatePath $statePath -AdoptionRoot $dir -TargetProfile 'A' -DomainSpecs @($spec) -KnownProfiles $KnownProfiles

        Assert-Equal 'Committed' $result.TransitionOutcome "A->A gia' coerente deve comunque risultare Committed"
        Assert-Equal 'Success' $result.PlanOutcome "PlanOutcome deve essere Success"
        Assert-Equal 0 $writeCount.Value "nessuna scrittura reale deve avvenire se tutto e' gia' conforme (tutte righe NoOp)"
        foreach ($row in $result.Rows) { Assert-Equal 'NoOp' $row.ExecutionOutcome "ogni riga deve essere NoOp" }
    } finally {
        Remove-Item -LiteralPath $dir -Recurse -Force -ErrorAction SilentlyContinue
    }
}

# ═════════════════════════════════════════════════════════════════════════════
# T12 - External drift rilevato dal Reader viene rispettato
# ═════════════════════════════════════════════════════════════════════════════
Invoke-Test "T12 - una modifica esterna rilevata dal Reader guida davvero la transizione, non viene ignorata" {
    $dir = New-TestDir
    $statePath = Join-Path $dir "winopt.state.json"
    try {
        $domain = New-DomainWithAdoption -Root $dir
        New-StateAt -StatePath $statePath -Profile 'A'
        # Il valore REALE e' gia' 'B-Value' (modificato esternamente, non da
        # WinOpt) anche se CurrentProfile dichiara ancora A.
        $sys = New-FakeExecSystem -InitialState @{ 'Prop1' = 'B-Value' }

        $writeCount = [ref]0
        $originalWriter = $sys.Writer
        $countingWriter = { param($n, $v) $writeCount.Value++; & $originalWriter $n $v }.GetNewClosure()

        $spec = @{ Domain = $domain; Schema = (Get-SimpleSchema); Reader = $sys.Reader; Writer = $countingWriter }
        $result = Invoke-WouProfileTransition -StatePath $statePath -AdoptionRoot $dir -TargetProfile 'B' -DomainSpecs @($spec) -KnownProfiles $KnownProfiles

        Assert-Equal 'Committed' $result.TransitionOutcome "la transizione deve comunque riuscire"
        Assert-Equal 0 $writeCount.Value "nessuna scrittura deve avvenire: il valore reale coincide gia' col target, a prescindere da cosa dicesse CurrentProfile"
        Assert-Equal 'NoOp' $result.Rows[0].ExecutionOutcome "la riga deve essere NoOp perche' il Current reale gia' coincide col Desired di B"
    } finally {
        Remove-Item -LiteralPath $dir -Recurse -Force -ErrorAction SilentlyContinue
    }
}

# ═════════════════════════════════════════════════════════════════════════════
# T13 - Managed->Unmanaged riuscito contribuisce al successo complessivo
# ═════════════════════════════════════════════════════════════════════════════
Invoke-Test "T13 - una transizione con Managed->Unmanaged riuscito (RestoreAdoption) produce Success e aggiorna CurrentProfile" {
    $dir = New-TestDir
    $statePath = Join-Path $dir "winopt.state.json"
    try {
        $domain = New-DomainWithAdoption -Root $dir -AdoptionProps @{ 'Prop1' = 'Adoption-Value' }
        New-StateAt -StatePath $statePath -Profile 'A'
        $sys = New-FakeExecSystem -InitialState @{ 'Prop1' = 'A-Value' }

        $spec = @{ Domain = $domain; Schema = (Get-SchemaWithUnmanagedInB); Reader = $sys.Reader; Writer = $sys.Writer }
        $result = Invoke-WouProfileTransition -StatePath $statePath -AdoptionRoot $dir -TargetProfile 'B' -DomainSpecs @($spec) -KnownProfiles $KnownProfiles

        Assert-Equal 'Committed' $result.TransitionOutcome "la transizione deve risultare Committed"
        Assert-Equal 'Restored' $result.Rows[0].ExecutionOutcome "la riga deve essere Restored (Managed->Unmanaged)"
        Assert-Equal 'Adoption-Value' $sys.State['Prop1'] "il valore reale deve essere quello di adozione, non quello del profilo A"

        $final = (Get-WinOptState -Path $statePath).State
        Assert-Equal 'B' $final.CurrentProfile "CurrentProfile deve diventare B nonostante l'azione fosse RestoreAdoption, non ApplyDesired"
    } finally {
        Remove-Item -LiteralPath $dir -Recurse -Force -ErrorAction SilentlyContinue
    }
}

# ═════════════════════════════════════════════════════════════════════════════
# T14 - Managed->Unmanaged fallito impedisce il commit del target
# ═════════════════════════════════════════════════════════════════════════════
Invoke-Test "T14 - un Managed->Unmanaged fallito (RestoreAdoption fallita) impedisce il commit verso il target" {
    $dir = New-TestDir
    $statePath = Join-Path $dir "winopt.state.json"
    try {
        $domain = New-DomainWithAdoption -Root $dir -AdoptionProps @{ 'Prop1' = 'Adoption-Value' }
        New-StateAt -StatePath $statePath -Profile 'A'

        $sys = New-FakeExecSystem -InitialState @{ 'Prop1' = 'A-Value' } -WriterThrows $true

        $spec = @{ Domain = $domain; Schema = (Get-SchemaWithUnmanagedInB); Reader = $sys.Reader; Writer = $sys.Writer }
        $result = Invoke-WouProfileTransition -StatePath $statePath -AdoptionRoot $dir -TargetProfile 'B' -DomainSpecs @($spec) -KnownProfiles $KnownProfiles

        Assert-Equal 'NotCommitted' $result.TransitionOutcome "TransitionOutcome deve essere NotCommitted"
        Assert-Equal 'WriteFailed' $result.Rows[0].ExecutionOutcome "la riga deve riportare WriteFailed"

        $final = (Get-WinOptState -Path $statePath).State
        Assert-Equal 'A' $final.CurrentProfile "CurrentProfile NON deve diventare B se il ripristino fallisce"
        Assert-Equal 'Partial' $final.ProfileConsistency "ProfileConsistency deve essere Partial"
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
