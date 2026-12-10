#Requires -Version 5.1
<#
  WinOpt Unificata - Tests\Test-PolicyEngine.ps1
  Suite di test automatici per TASK 5 (Policy Engine / Current -> Desired Delta).

  Stesso harness minimale senza Pester dei task precedenti.

  Dominio fittizio, tre profili fittizi A/B/C (non i veri profili WinOpt).
  Nessuna lettura o scrittura reale di Windows in nessun punto.
#>

Set-StrictMode -Version Latest
$ErrorActionPreference = 'Stop'

. (Join-Path $PSScriptRoot '..\Core\PolicyEngine.ps1')

$Script:TestsRun    = 0
$Script:TestsPassed = 0
$Script:TestsFailed = 0
$Script:FailedNames = @()

function New-TestDir {
    $dir = Join-Path ([System.IO.Path]::GetTempPath()) ("winopt_policy_test_" + [guid]::NewGuid().ToString('N'))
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

# ─────────────────────────────────────────────────────────────────────────────
# Schema Desired State fittizio a tre profili A/B/C, che copre tutte le
# combinazioni richieste dal TASK.
# ─────────────────────────────────────────────────────────────────────────────
function Get-FakePolicySchema {
    return @{
        # Managed in tutti i profili, con valori DIVERSI in ciascuno.
        'Prop.AlwaysManagedDifferent' = @{
            'A' = @{ ManagementState = 'Managed'; Value = 'A-Value'; ComparisonType = 'Exact' }
            'B' = @{ ManagementState = 'Managed'; Value = 'B-Value'; ComparisonType = 'Exact' }
            'C' = @{ ManagementState = 'Managed'; Value = 'C-Value'; ComparisonType = 'Exact' }
        }
        # Managed in A, Unmanaged in B e C -> transizione A->B esercita
        # Managed->Unmanaged.
        'Prop.ManagedAtoUnmanagedElsewhere' = @{
            'A' = @{ ManagementState = 'Managed'; Value = 'OnlyManagedInA'; ComparisonType = 'Exact' }
            'B' = @{ ManagementState = 'Unmanaged' }
            'C' = @{ ManagementState = 'Unmanaged' }
        }
        # Unmanaged in A, Managed in B e C -> transizione A->B esercita
        # Unmanaged->Managed.
        'Prop.UnmanagedAtoManagedElsewhere' = @{
            'A' = @{ ManagementState = 'Unmanaged' }
            'B' = @{ ManagementState = 'Managed'; Value = 'ManagedInBAndC'; ComparisonType = 'Exact' }
            'C' = @{ ManagementState = 'Managed'; Value = 'ManagedInBAndC'; ComparisonType = 'Exact' }
        }
        # Unmanaged in tutti i profili.
        'Prop.AlwaysUnmanaged' = @{
            'A' = @{ ManagementState = 'Unmanaged' }
            'B' = @{ ManagementState = 'Unmanaged' }
            'C' = @{ ManagementState = 'Unmanaged' }
        }
        # Stesso valore in A e B (gia' conforme se il Current riflette
        # quel valore), valore diverso in C.
        'Prop.SameInAandB' = @{
            'A' = @{ ManagementState = 'Managed'; Value = 'Same'; ComparisonType = 'Exact' }
            'B' = @{ ManagementState = 'Managed'; Value = 'Same'; ComparisonType = 'Exact' }
            'C' = @{ ManagementState = 'Managed'; Value = 'DifferentInC'; ComparisonType = 'Exact' }
        }
        # Comparabile solo con ComparisonType Numeric fra tipi CLR diversi.
        'Prop.NumericAcrossTypes' = @{
            'A' = @{ ManagementState = 'Managed'; Value = ([int32]10); ComparisonType = 'Numeric' }
            'B' = @{ ManagementState = 'Managed'; Value = ([int64]20); ComparisonType = 'Numeric' }
            'C' = @{ ManagementState = 'Managed'; Value = ([int32]10); ComparisonType = 'Numeric' }
        }
        # Stesso valore numerico ma ComparisonType Exact: la distinzione di
        # tipo CLR deve continuare a contare.
        'Prop.ExactStrictNumeric' = @{
            'A' = @{ ManagementState = 'Managed'; Value = ([int64]99); ComparisonType = 'Exact' }
            'B' = @{ ManagementState = 'Managed'; Value = ([int64]99); ComparisonType = 'Exact' }
        }
    }
}

function New-FakeCurrentStateReader {
    param(
        [hashtable]$CurrentValues = @{},
        [string[]]$UnreadableProperties = @()
    )
    return {
        param($Property)
        if ($UnreadableProperties -contains $Property) {
            return [PSCustomObject]@{ Status = 'ReadError'; Value = $null; ErrorMessage = 'simulated read failure' }
        }
        if ($CurrentValues.ContainsKey($Property)) {
            return [PSCustomObject]@{ Status = 'Found'; Value = $CurrentValues[$Property] }
        }
        return [PSCustomObject]@{ Status = 'NotFound'; Value = $null }
    }.GetNewClosure()
}

function New-TestDomainWithAdoption {
    <# Prepara Root+dominio con un'AdoptionSnapshot valida contenente un
       valore per 'Prop.ManagedAtoUnmanagedElsewhere' DIVERSO sia dal
       valore del profilo A sia da qualunque valore "corrente" simulato -
       cosi' un test puo' verificare che RestoreAdoption riporti DAVVERO il
       valore di adozione, non uno degli altri due per coincidenza. #>
    param([string]$Root, [string]$Domain = '99_POLICYDOMAIN')
    $adoptionProps = @{
        'Prop.AlwaysManagedDifferent'         = 'AdoptionValue-Ignored1'
        'Prop.ManagedAtoUnmanagedElsewhere'   = 'AdoptionValue-ForRestore'
        'Prop.UnmanagedAtoManagedElsewhere'   = 'AdoptionValue-Ignored2'
        'Prop.AlwaysUnmanaged'                = 'AdoptionValue-Ignored3'
        'Prop.SameInAandB'                    = 'AdoptionValue-Ignored4'
        'Prop.NumericAcrossTypes'             = 0
        'Prop.ExactStrictNumeric'             = 0
    }
    Invoke-DomainAdoptionCapture -Root $Root -Domain $Domain -Properties $adoptionProps | Out-Null
    return $Domain
}

# ═════════════════════════════════════════════════════════════════════════════
# T01 - Managed->Managed, valore differente -> ApplyDesired
# ═════════════════════════════════════════════════════════════════════════════
Invoke-Test "T01 - Managed->Managed con Current diverso dal nuovo Desired produce ApplyDesired" {
    $dir = New-TestDir
    try {
        $domain = New-TestDomainWithAdoption -Root $dir
        $schema = Get-FakePolicySchema
        # Current riflette ancora il valore del profilo A ("A-Value"),
        # ma la transizione e' verso B (Desired = "B-Value").
        $reader = New-FakeCurrentStateReader -CurrentValues @{ 'Prop.AlwaysManagedDifferent' = 'A-Value' }

        $plan = New-DomainPolicyPlan -Domain $domain -DesiredStateSchema $schema `
                    -SourceProfile 'A' -TargetProfile 'B' -Reader $reader -AdoptionRoot $dir

        $row = $plan | Where-Object { $_.Property -eq 'Prop.AlwaysManagedDifferent' }
        Assert-Equal 'ApplyDesired' $row.Action "Current='A-Value' contro Desired B='B-Value' deve produrre ApplyDesired"
        Assert-Equal 'Managed' $row.SourceManagementState "SourceManagementState deve essere Managed"
        Assert-Equal 'Managed' $row.TargetManagementState "TargetManagementState deve essere Managed"
        Assert-Equal 'B-Value' $row.DesiredValue "DesiredValue deve essere quello del profilo di destinazione"
        Assert-Equal 'A-Value' $row.CurrentValue "CurrentValue deve essere quello letto dal Reader"
    } finally {
        Remove-Item -LiteralPath $dir -Recurse -Force -ErrorAction SilentlyContinue
    }
}

# ═════════════════════════════════════════════════════════════════════════════
# T02 - Managed->Managed, gia' conforme -> NoOp
# ═════════════════════════════════════════════════════════════════════════════
Invoke-Test "T02 - Managed->Managed con Current gia' uguale al nuovo Desired produce NoOp" {
    $dir = New-TestDir
    try {
        $domain = New-TestDomainWithAdoption -Root $dir
        $schema = Get-FakePolicySchema
        $reader = New-FakeCurrentStateReader -CurrentValues @{ 'Prop.AlwaysManagedDifferent' = 'B-Value' }

        $plan = New-DomainPolicyPlan -Domain $domain -DesiredStateSchema $schema `
                    -SourceProfile 'A' -TargetProfile 'B' -Reader $reader -AdoptionRoot $dir

        $row = $plan | Where-Object { $_.Property -eq 'Prop.AlwaysManagedDifferent' }
        Assert-Equal 'NoOp' $row.Action "Current gia' uguale al Desired di destinazione deve produrre NoOp"
    } finally {
        Remove-Item -LiteralPath $dir -Recurse -Force -ErrorAction SilentlyContinue
    }
}

# ═════════════════════════════════════════════════════════════════════════════
# T03 - Managed->Unmanaged -> RestoreAdoption (incondizionato)
# ═════════════════════════════════════════════════════════════════════════════
Invoke-Test "T03 - Managed->Unmanaged produce RestoreAdoption con il valore REALE di adozione, non quello del profilo" {
    $dir = New-TestDir
    try {
        $domain = New-TestDomainWithAdoption -Root $dir
        $schema = Get-FakePolicySchema
        # Anche se il Reader restituisse il valore "corretto" del profilo A,
        # RestoreAdoption deve puntare al valore di ADOZIONE, non a quello.
        $reader = New-FakeCurrentStateReader -CurrentValues @{ 'Prop.ManagedAtoUnmanagedElsewhere' = 'OnlyManagedInA' }

        $plan = New-DomainPolicyPlan -Domain $domain -DesiredStateSchema $schema `
                    -SourceProfile 'A' -TargetProfile 'B' -Reader $reader -AdoptionRoot $dir

        $row = $plan | Where-Object { $_.Property -eq 'Prop.ManagedAtoUnmanagedElsewhere' }
        Assert-Equal 'RestoreAdoption' $row.Action "Managed->Unmanaged deve produrre RestoreAdoption"
        Assert-Equal 'Managed' $row.SourceManagementState "SourceManagementState deve essere Managed"
        Assert-Equal 'Unmanaged' $row.TargetManagementState "TargetManagementState deve essere Unmanaged"
        Assert-Equal 'AdoptionValue-ForRestore' $row.DesiredValue "DesiredValue deve essere il valore REALE registrato in adozione"
    } finally {
        Remove-Item -LiteralPath $dir -Recurse -Force -ErrorAction SilentlyContinue
    }
}

# ═════════════════════════════════════════════════════════════════════════════
# T04 - Unmanaged->Managed, differente -> ApplyDesired
# ═════════════════════════════════════════════════════════════════════════════
Invoke-Test "T04 - Unmanaged->Managed con Current diverso dal Desired produce ApplyDesired" {
    $dir = New-TestDir
    try {
        $domain = New-TestDomainWithAdoption -Root $dir
        $schema = Get-FakePolicySchema
        $reader = New-FakeCurrentStateReader -CurrentValues @{ 'Prop.UnmanagedAtoManagedElsewhere' = 'QualcosaDiEsterno' }

        $plan = New-DomainPolicyPlan -Domain $domain -DesiredStateSchema $schema `
                    -SourceProfile 'A' -TargetProfile 'B' -Reader $reader -AdoptionRoot $dir

        $row = $plan | Where-Object { $_.Property -eq 'Prop.UnmanagedAtoManagedElsewhere' }
        Assert-Equal 'ApplyDesired' $row.Action "Current diverso dal nuovo Desired deve produrre ApplyDesired"
        Assert-Equal 'Unmanaged' $row.SourceManagementState "SourceManagementState deve essere Unmanaged"
        Assert-Equal 'Managed' $row.TargetManagementState "TargetManagementState deve essere Managed"
    } finally {
        Remove-Item -LiteralPath $dir -Recurse -Force -ErrorAction SilentlyContinue
    }
}

# ═════════════════════════════════════════════════════════════════════════════
# T05 - Unmanaged->Managed, gia' conforme -> NoOp
# ═════════════════════════════════════════════════════════════════════════════
Invoke-Test "T05 - Unmanaged->Managed con Current gia' uguale al Desired produce NoOp" {
    $dir = New-TestDir
    try {
        $domain = New-TestDomainWithAdoption -Root $dir
        $schema = Get-FakePolicySchema
        $reader = New-FakeCurrentStateReader -CurrentValues @{ 'Prop.UnmanagedAtoManagedElsewhere' = 'ManagedInBAndC' }

        $plan = New-DomainPolicyPlan -Domain $domain -DesiredStateSchema $schema `
                    -SourceProfile 'A' -TargetProfile 'B' -Reader $reader -AdoptionRoot $dir

        $row = $plan | Where-Object { $_.Property -eq 'Prop.UnmanagedAtoManagedElsewhere' }
        Assert-Equal 'NoOp' $row.Action "Current gia' conforme al Desired deve produrre NoOp anche partendo da Unmanaged"
    } finally {
        Remove-Item -LiteralPath $dir -Recurse -Force -ErrorAction SilentlyContinue
    }
}

# ═════════════════════════════════════════════════════════════════════════════
# T06 - Unmanaged->Unmanaged -> NoOp
# ═════════════════════════════════════════════════════════════════════════════
Invoke-Test "T06 - Unmanaged->Unmanaged produce sempre NoOp, senza nemmeno leggere il Current" {
    $dir = New-TestDir
    try {
        $domain = New-TestDomainWithAdoption -Root $dir
        $schema = Get-FakePolicySchema
        $readerCalls = New-Object System.Collections.Generic.List[string]
        $reader = {
            param($Property)
            $readerCalls.Add($Property)
            return [PSCustomObject]@{ Status = 'NotFound'; Value = $null }
        }.GetNewClosure()

        $plan = New-DomainPolicyPlan -Domain $domain -DesiredStateSchema $schema `
                    -SourceProfile 'A' -TargetProfile 'B' -Reader $reader -AdoptionRoot $dir

        $row = $plan | Where-Object { $_.Property -eq 'Prop.AlwaysUnmanaged' }
        Assert-Equal 'NoOp' $row.Action "Unmanaged->Unmanaged deve produrre NoOp"
        Assert-True ($readerCalls -notcontains 'Prop.AlwaysUnmanaged') "il Reader non deve nemmeno essere invocato per una proprieta' Unmanaged->Unmanaged"
    } finally {
        Remove-Item -LiteralPath $dir -Recurse -Force -ErrorAction SilentlyContinue
    }
}

# ═════════════════════════════════════════════════════════════════════════════
# T07 - Current modificato esternamente -> decisione basata sul valore reale
# ═════════════════════════════════════════════════════════════════════════════
Invoke-Test "T07 - una modifica esterna al Current viene rispecchiata nella decisione, non ignorata" {
    $dir = New-TestDir
    try {
        $domain = New-TestDomainWithAdoption -Root $dir
        $schema = Get-FakePolicySchema
        # 'Prop.SameInAandB' e' 'Same' sia in A sia in B: se nulla fosse
        # cambiato, la transizione A->B sarebbe gia' conforme (NoOp).
        # Ma l'utente (o un altro programma) ha cambiato il valore reale
        # a "CambiatoDaUtente" DOPO che WinOpt lo aveva impostato: il
        # Policy Engine deve vedere QUESTO, non presumere "Same" solo
        # perche' e' cio' che un vecchio AppliedModules avrebbe detto
        # (concetto che questo motore non consulta nemmeno).
        $reader = New-FakeCurrentStateReader -CurrentValues @{ 'Prop.SameInAandB' = 'CambiatoDaUtente' }

        $plan = New-DomainPolicyPlan -Domain $domain -DesiredStateSchema $schema `
                    -SourceProfile 'A' -TargetProfile 'B' -Reader $reader -AdoptionRoot $dir

        $row = $plan | Where-Object { $_.Property -eq 'Prop.SameInAandB' }
        Assert-Equal 'ApplyDesired' $row.Action "il valore realmente letto (modificato esternamente) deve guidare la decisione, producendo ApplyDesired invece del NoOp che ci si aspetterebbe ignorando la modifica esterna"
        Assert-Equal 'CambiatoDaUtente' $row.CurrentValue "CurrentValue deve riflettere il valore REALE, non quello nominale dei due profili"
    } finally {
        Remove-Item -LiteralPath $dir -Recurse -Force -ErrorAction SilentlyContinue
    }
}

# ═════════════════════════════════════════════════════════════════════════════
# T08 - Current Unknown -> Unknown, nessuna azione inventata
# ═════════════════════════════════════════════════════════════════════════════
Invoke-Test "T08 - un Current non determinabile produce Action=Unknown, mai un delta inventato" {
    $dir = New-TestDir
    try {
        $domain = New-TestDomainWithAdoption -Root $dir
        $schema = Get-FakePolicySchema
        $reader = New-FakeCurrentStateReader -UnreadableProperties @('Prop.AlwaysManagedDifferent')

        $plan = New-DomainPolicyPlan -Domain $domain -DesiredStateSchema $schema `
                    -SourceProfile 'A' -TargetProfile 'B' -Reader $reader -AdoptionRoot $dir

        $row = $plan | Where-Object { $_.Property -eq 'Prop.AlwaysManagedDifferent' }
        Assert-Equal 'Unknown' $row.Action "Current non determinabile deve produrre Unknown"
        Assert-True ($row.Action -ne 'NoOp') "Unknown non deve mai coincidere con NoOp"
        Assert-True ($row.Action -ne 'ApplyDesired') "Unknown non deve mai coincidere con ApplyDesired (nessun delta inventato)"
    } finally {
        Remove-Item -LiteralPath $dir -Recurse -Force -ErrorAction SilentlyContinue
    }
}

# ═════════════════════════════════════════════════════════════════════════════
# T09 - Numeric comparison tra tipi CLR differenti
# ═════════════════════════════════════════════════════════════════════════════
Invoke-Test "T09 - ComparisonType Numeric riconosce come conforme lo stesso valore in tipi CLR diversi" {
    $dir = New-TestDir
    try {
        $domain = New-TestDomainWithAdoption -Root $dir
        $schema = Get-FakePolicySchema
        # Desired di B = Int64(20). Il Current reale e' Int32(20): stesso
        # valore, tipo CLR diverso.
        $reader = New-FakeCurrentStateReader -CurrentValues @{ 'Prop.NumericAcrossTypes' = [int32]20 }

        $plan = New-DomainPolicyPlan -Domain $domain -DesiredStateSchema $schema `
                    -SourceProfile 'A' -TargetProfile 'B' -Reader $reader -AdoptionRoot $dir

        $row = $plan | Where-Object { $_.Property -eq 'Prop.NumericAcrossTypes' }
        Assert-Equal 'NoOp' $row.Action "sotto Numeric, Int32(20) contro Int64(20) devono essere considerati conformi"
        Assert-Equal 'Numeric' $row.ComparisonType "il ComparisonType riportato deve essere quello dichiarato dalla proprieta'"
    } finally {
        Remove-Item -LiteralPath $dir -Recurse -Force -ErrorAction SilentlyContinue
    }
}

# ═════════════════════════════════════════════════════════════════════════════
# T10 - Exact comparison che conserva la distinzione di tipo
# ═════════════════════════════════════════════════════════════════════════════
Invoke-Test "T10 - ComparisonType Exact continua a distinguere i tipi CLR anche a parita' di valore numerico" {
    $dir = New-TestDir
    try {
        $domain = New-TestDomainWithAdoption -Root $dir
        $schema = Get-FakePolicySchema
        # Desired = Int64(99) sia in A sia in B. Il Current reale e'
        # Int32(99): stesso valore, tipo diverso - sotto Exact deve
        # risultare un mismatch (ApplyDesired), NON un NoOp.
        $reader = New-FakeCurrentStateReader -CurrentValues @{ 'Prop.ExactStrictNumeric' = [int32]99 }

        $plan = New-DomainPolicyPlan -Domain $domain -DesiredStateSchema $schema `
                    -SourceProfile 'A' -TargetProfile 'B' -Reader $reader -AdoptionRoot $dir

        $row = $plan | Where-Object { $_.Property -eq 'Prop.ExactStrictNumeric' }
        Assert-Equal 'ApplyDesired' $row.Action "sotto Exact, Int32(99) contro Int64(99) devono restare un mismatch nonostante il valore numerico coincida"
    } finally {
        Remove-Item -LiteralPath $dir -Recurse -Force -ErrorAction SilentlyContinue
    }
}

# ═════════════════════════════════════════════════════════════════════════════
# T11 - Piu' domini indipendenti
# ═════════════════════════════════════════════════════════════════════════════
Invoke-Test "T11 - piani generati per domini diversi non si mescolano" {
    $dir = New-TestDir
    try {
        $domainX = New-TestDomainWithAdoption -Root $dir -Domain 'DOMAIN_X'
        $domainY = New-TestDomainWithAdoption -Root $dir -Domain 'DOMAIN_Y'
        $schema = Get-FakePolicySchema

        $readerX = New-FakeCurrentStateReader -CurrentValues @{ 'Prop.AlwaysManagedDifferent' = 'A-Value' }
        $readerY = New-FakeCurrentStateReader -CurrentValues @{ 'Prop.AlwaysManagedDifferent' = 'B-Value' }

        $planX = New-DomainPolicyPlan -Domain $domainX -DesiredStateSchema $schema -SourceProfile 'A' -TargetProfile 'B' -Reader $readerX -AdoptionRoot $dir
        $planY = New-DomainPolicyPlan -Domain $domainY -DesiredStateSchema $schema -SourceProfile 'A' -TargetProfile 'B' -Reader $readerY -AdoptionRoot $dir

        $rowX = $planX | Where-Object { $_.Property -eq 'Prop.AlwaysManagedDifferent' }
        $rowY = $planY | Where-Object { $_.Property -eq 'Prop.AlwaysManagedDifferent' }

        Assert-Equal 'DOMAIN_X' $rowX.Domain "la riga di planX deve riportare DOMAIN_X"
        Assert-Equal 'DOMAIN_Y' $rowY.Domain "la riga di planY deve riportare DOMAIN_Y"
        Assert-Equal 'ApplyDesired' $rowX.Action "DOMAIN_X (Current='A-Value') deve richiedere ApplyDesired"
        Assert-Equal 'NoOp' $rowY.Action "DOMAIN_Y (Current gia'='B-Value') deve risultare NoOp"
    } finally {
        Remove-Item -LiteralPath $dir -Recurse -Force -ErrorAction SilentlyContinue
    }
}

# ═════════════════════════════════════════════════════════════════════════════
# T12 - Ciclo A->B->C->A produce piani coerenti
# ═════════════════════════════════════════════════════════════════════════════
Invoke-Test "T12 - il ciclo A->B->C->A produce piani coerenti (Target di un piano = Source del successivo)" {
    $dir = New-TestDir
    try {
        $domain = New-TestDomainWithAdoption -Root $dir
        $schema = Get-FakePolicySchema
        $reader = New-FakeCurrentStateReader -CurrentValues @{
            'Prop.AlwaysManagedDifferent' = 'A-Value'
            'Prop.NumericAcrossTypes'     = [int32]10
        }

        $planAB = New-DomainPolicyPlan -Domain $domain -DesiredStateSchema $schema -SourceProfile 'A' -TargetProfile 'B' -Reader $reader -AdoptionRoot $dir
        $planBC = New-DomainPolicyPlan -Domain $domain -DesiredStateSchema $schema -SourceProfile 'B' -TargetProfile 'C' -Reader $reader -AdoptionRoot $dir
        $planCA = New-DomainPolicyPlan -Domain $domain -DesiredStateSchema $schema -SourceProfile 'C' -TargetProfile 'A' -Reader $reader -AdoptionRoot $dir

        foreach ($propName in @('Prop.AlwaysManagedDifferent', 'Prop.NumericAcrossTypes')) {
            $rowAB = $planAB | Where-Object { $_.Property -eq $propName }
            $rowBC = $planBC | Where-Object { $_.Property -eq $propName }
            $rowCA = $planCA | Where-Object { $_.Property -eq $propName }

            Assert-Equal $rowAB.TargetManagementState $rowBC.SourceManagementState "il TargetManagementState di A->B deve coincidere col SourceManagementState di B->C per '$propName'"
            Assert-Equal $rowBC.TargetManagementState $rowCA.SourceManagementState "il TargetManagementState di B->C deve coincidere col SourceManagementState di C->A per '$propName'"
            Assert-Equal $rowCA.TargetManagementState $rowAB.SourceManagementState "il TargetManagementState di C->A deve coincidere col SourceManagementState di A->B per '$propName' (il ciclo si chiude)"
        }

        # Nessuno dei tre piani deve contenere un'azione non riconosciuta.
        foreach ($plan in @($planAB, $planBC, $planCA)) {
            foreach ($row in $plan) {
                Assert-True (@('NoOp', 'ApplyDesired', 'RestoreAdoption', 'Unknown') -contains $row.Action) "ogni riga di piano deve avere un'azione fra quelle riconosciute (trovato '$($row.Action)' per '$($row.Property)')"
            }
        }
    } finally {
        Remove-Item -LiteralPath $dir -Recurse -Force -ErrorAction SilentlyContinue
    }
}

# ═════════════════════════════════════════════════════════════════════════════
# T13 - Il Policy Engine non modifica realmente nessun valore
# ═════════════════════════════════════════════════════════════════════════════
Invoke-Test "T13 - generare un piano non modifica ne' l'AdoptionSnapshot su disco ne' alcun valore reale" {
    $dir = New-TestDir
    try {
        $domain = New-TestDomainWithAdoption -Root $dir
        $schema = Get-FakePolicySchema
        $reader = New-FakeCurrentStateReader -CurrentValues @{ 'Prop.AlwaysManagedDifferent' = 'A-Value' }

        $paths = Get-DomainAdoptionPaths -Root $dir -Domain $domain
        $hashBefore = (Get-FileHash -LiteralPath $paths.BackupFile -Algorithm SHA256).Hash
        $writeTimeBefore = (Get-Item -LiteralPath $paths.BackupFile).LastWriteTimeUtc

        # Genera piani per TUTTE le transizioni possibili fra i tre profili -
        # se una qualunque di queste toccasse il disco, lo vedremmo qui.
        foreach ($pair in @(@('A','B'), @('B','C'), @('C','A'), @('A','C'), @('C','B'), @('B','A'))) {
            New-DomainPolicyPlan -Domain $domain -DesiredStateSchema $schema `
                -SourceProfile $pair[0] -TargetProfile $pair[1] -Reader $reader -AdoptionRoot $dir | Out-Null
        }

        $hashAfter = (Get-FileHash -LiteralPath $paths.BackupFile -Algorithm SHA256).Hash
        $writeTimeAfter = (Get-Item -LiteralPath $paths.BackupFile).LastWriteTimeUtc

        Assert-Equal $hashBefore $hashAfter "l'hash del backup di adozione non deve cambiare dopo aver generato piani"
        Assert-Equal $writeTimeBefore $writeTimeAfter "il file di backup non deve essere stato riscritto"
    } finally {
        Remove-Item -LiteralPath $dir -Recurse -Force -ErrorAction SilentlyContinue
    }
}

# ═════════════════════════════════════════════════════════════════════════════
# T14 (extra) - Managed->Unmanaged con AdoptionSnapshot invalida -> Unknown,
# mai una RestoreAdoption "a vuoto"
# ═════════════════════════════════════════════════════════════════════════════
Invoke-Test "T14 - Managed->Unmanaged con AdoptionSnapshot invalida produce Unknown, non una RestoreAdoption senza garanzie" {
    $dir = New-TestDir
    try {
        $domain = New-TestDomainWithAdoption -Root $dir
        $schema = Get-FakePolicySchema

        $paths = Get-DomainAdoptionPaths -Root $dir -Domain $domain
        Remove-Item -LiteralPath $paths.MarkerFile -Force

        $reader = New-FakeCurrentStateReader -CurrentValues @{}
        $plan = New-DomainPolicyPlan -Domain $domain -DesiredStateSchema $schema `
                    -SourceProfile 'A' -TargetProfile 'B' -Reader $reader -AdoptionRoot $dir

        $row = $plan | Where-Object { $_.Property -eq 'Prop.ManagedAtoUnmanagedElsewhere' }
        Assert-Equal 'Unknown' $row.Action "senza una AdoptionSnapshot valida, RestoreAdoption non puo' essere promesso: deve risultare Unknown"
        Assert-True ($row.Reason -like 'ADOPTION_SNAPSHOT_INVALID*') "il motivo deve indicare esplicitamente che la snapshot di adozione non e' valida"
    } finally {
        Remove-Item -LiteralPath $dir -Recurse -Force -ErrorAction SilentlyContinue
    }
}

# ═════════════════════════════════════════════════════════════════════════════
# T15 (TASK 11) - NotApplicable: entita' assente produce Action=NotApplicable,
# mai un delta inventato ne' un semplice Unknown
# ═════════════════════════════════════════════════════════════════════════════
Invoke-Test "T15 - Managed->Managed con Reader che dichiara NotApplicable produce Action=NotApplicable, distinto da Unknown" {
    $dir = New-TestDir
    try {
        $domain = New-TestDomainWithAdoption -Root $dir
        $schema = Get-FakePolicySchema
        $reader = { param($p) [PSCustomObject]@{ Status = 'NotApplicable'; Value = $null; ErrorMessage = 'entita'' non installata' } }

        $plan = New-DomainPolicyPlan -Domain $domain -DesiredStateSchema $schema `
                    -SourceProfile 'A' -TargetProfile 'B' -Reader $reader -AdoptionRoot $dir

        $row = $plan | Where-Object { $_.Property -eq 'Prop.AlwaysManagedDifferent' }
        Assert-Equal 'NotApplicable' $row.Action "Action deve essere NotApplicable"
        Assert-True ($row.Action -ne 'Unknown') "NotApplicable non deve mai coincidere con Unknown: sono due incertezze di natura diversa"
        Assert-True ($row.Action -ne 'ApplyDesired') "NotApplicable non deve mai produrre un delta inventato"
    } finally {
        Remove-Item -LiteralPath $dir -Recurse -Force -ErrorAction SilentlyContinue
    }
}

Invoke-Test "T16 - Unmanaged->Managed con entita' NotApplicable produce anch'esso Action=NotApplicable (stessa cella gestita nell'altra direzione)" {
    $dir = New-TestDir
    try {
        $domain = New-TestDomainWithAdoption -Root $dir
        $schema = Get-FakePolicySchema
        $reader = { param($p) [PSCustomObject]@{ Status = 'NotApplicable'; Value = $null; ErrorMessage = 'entita'' non installata' } }

        $plan = New-DomainPolicyPlan -Domain $domain -DesiredStateSchema $schema `
                    -SourceProfile 'A' -TargetProfile 'B' -Reader $reader -AdoptionRoot $dir

        $row = $plan | Where-Object { $_.Property -eq 'Prop.UnmanagedAtoManagedElsewhere' }
        Assert-Equal 'NotApplicable' $row.Action "anche Unmanaged->Managed deve produrre NotApplicable quando l'entita' non esiste"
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
