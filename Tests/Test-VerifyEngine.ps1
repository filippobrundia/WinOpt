#Requires -Version 5.1
<#
  WinOpt Unificata - Tests\Test-VerifyEngine.ps1
  Suite di test automatici per TASK 4 (Verify Engine generico).

  Stesso harness minimale senza Pester dei task precedenti.
#>

Set-StrictMode -Version Latest
$ErrorActionPreference = 'Stop'

. (Join-Path $PSScriptRoot '..\Core\VerifyEngine.ps1')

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

# ─────────────────────────────────────────────────────────────────────────────
# Fabbriche di Reader fittizi che rispettano il contratto strutturato
# { Status; Value; ErrorMessage } di Invoke-DomainPropertyVerify.
# ─────────────────────────────────────────────────────────────────────────────
function New-FoundReader {
    param($Value)
    return { param($p) [PSCustomObject]@{ Status = 'Found'; Value = $Value } }.GetNewClosure()
}
function New-NotFoundReader {
    return { param($p) [PSCustomObject]@{ Status = 'NotFound'; Value = $null } }.GetNewClosure()
}
function New-ReadErrorReader {
    param([string]$Msg = 'lettura non riuscita')
    return { param($p) [PSCustomObject]@{ Status = 'ReadError'; Value = $null; ErrorMessage = $Msg } }.GetNewClosure()
}
function New-ThrowingReader {
    param([string]$Msg = 'boom')
    return { param($p) throw $Msg }.GetNewClosure()
}

# ═════════════════════════════════════════════════════════════════════════════
# Compare-WouValues - test diretti sulla primitiva pura
# ═════════════════════════════════════════════════════════════════════════════

Invoke-Test "01 - Exact: stringa identica -> Match" {
    $r = Compare-WouValues -Expected 'abc' -Actual 'abc' -ComparisonType 'Exact'
    Assert-Equal 'Match' $r.Outcome "stringhe identiche devono corrispondere"
}

Invoke-Test "02 - Exact: stringa diversa -> Mismatch" {
    $r = Compare-WouValues -Expected 'abc' -Actual 'abd' -ComparisonType 'Exact'
    Assert-Equal 'Mismatch' $r.Outcome "stringhe diverse non devono corrispondere"
}

Invoke-Test "03 - Numeric: Int32 1 vs Int64 1 -> Match" {
    $r = Compare-WouValues -Expected ([int32]1) -Actual ([int64]1) -ComparisonType 'Numeric'
    Assert-Equal 'Match' $r.Outcome "stesso valore numerico, tipi CLR diversi, deve corrispondere sotto Numeric"
}

Invoke-Test "04 - numero 1 vs stringa '1': comportamento esplicito, non accidentale, sotto Exact e Numeric" {
    $rExact = Compare-WouValues -Expected 1 -Actual '1' -ComparisonType 'Exact'
    Assert-Equal 'Mismatch' $rExact.Outcome "Exact: numero e stringa sono kind diversi, mai coercizzati"
    Assert-True ($rExact.Reason -like 'KIND_MISMATCH*') "il motivo deve dichiarare esplicitamente il kind mismatch"

    $rNumeric = Compare-WouValues -Expected 1 -Actual '1' -ComparisonType 'Numeric'
    Assert-Equal 'Mismatch' $rNumeric.Outcome "Numeric: una stringa non viene MAI parsata come numero"
    Assert-True ($rNumeric.Reason -like 'NUMERIC_KIND_MISMATCH*') "il motivo deve dichiarare esplicitamente il kind mismatch numerico"
}

Invoke-Test "05 - Boolean: true/true Match, true/false Mismatch" {
    $rMatch = Compare-WouValues -Expected $true -Actual $true -ComparisonType 'Boolean'
    Assert-Equal 'Match' $rMatch.Outcome "true/true deve corrispondere"
    $rMismatch = Compare-WouValues -Expected $true -Actual $false -ComparisonType 'Boolean'
    Assert-Equal 'Mismatch' $rMismatch.Outcome "true/false non deve corrispondere"
}

Invoke-Test "07b - null atteso vs null reale (confronto puro) -> Match" {
    $r = Compare-WouValues -Expected $null -Actual $null -ComparisonType 'Exact'
    Assert-Equal 'Match' $r.Outcome "null contro null deve sempre corrispondere, qualunque ComparisonType"
}

Invoke-Test "09 - CaseInsensitiveString: 'ABC' vs 'abc' Match SOLO se dichiarato; Exact resta case-sensitive" {
    $rCI = Compare-WouValues -Expected 'ABC' -Actual 'abc' -ComparisonType 'CaseInsensitiveString'
    Assert-Equal 'Match' $rCI.Outcome "con CaseInsensitiveString il maiuscolo/minuscolo non deve contare"

    $rExact = Compare-WouValues -Expected 'ABC' -Actual 'abc' -ComparisonType 'Exact'
    Assert-Equal 'Mismatch' $rExact.Outcome "Exact resta case-sensitive per definizione: nessuna normalizzazione implicita"
}

Invoke-Test "10 - Exact non normalizza: Int32 1 vs Int64 1 resta Mismatch (a differenza di Numeric)" {
    $r = Compare-WouValues -Expected ([int32]1) -Actual ([int64]1) -ComparisonType 'Exact'
    Assert-Equal 'Mismatch' $r.Outcome "Exact e' rigoroso anche sul tipo CLR esatto, non solo sul valore"
}

# ═════════════════════════════════════════════════════════════════════════════
# Invoke-DomainPropertyVerify - test con Reader (contratto strutturato)
# ═════════════════════════════════════════════════════════════════════════════

Invoke-Test "06 - proprieta' assente (NotFound) e' distinta da presente-con-null (Found+null): motivi diversi" {
    $rNotFound = Invoke-DomainPropertyVerify -Domain 'D' -Property 'P' -ExpectedValue 'X' -Reader (New-NotFoundReader)
    Assert-Equal 'Mismatch' $rNotFound.Outcome "Expected non-null + assente reale deve essere Mismatch"
    Assert-Equal 'ACTUAL_NOT_FOUND' $rNotFound.Reason "il motivo deve indicare assenza, non un semplice valore diverso"

    $rFoundNull = Invoke-DomainPropertyVerify -Domain 'D' -Property 'P' -ExpectedValue 'X' -Reader (New-FoundReader -Value $null)
    Assert-Equal 'Mismatch' $rFoundNull.Outcome "Expected non-null + presente-e-null deve essere Mismatch"
    Assert-Equal 'NULL_VS_NON_NULL' $rFoundNull.Reason "il motivo deve essere diverso da quello del caso NotFound"

    Assert-True ($rNotFound.Reason -ne $rFoundNull.Reason) "i due casi devono avere un motivo (Reason) esplicitamente diverso"
}

Invoke-Test "07 - null atteso vs null reale, tramite Reader Found -> Match" {
    $r = Invoke-DomainPropertyVerify -Domain 'D' -Property 'P' -ExpectedValue $null -Reader (New-FoundReader -Value $null)
    Assert-Equal 'Match' $r.Outcome "null atteso e null realmente letto devono corrispondere"
    Assert-Equal 'BOTH_NULL' $r.Reason "il motivo deve essere BOTH_NULL"
}

Invoke-Test "08 - Reader che lancia eccezione -> Unknown (mai Mismatch)" {
    $r = Invoke-DomainPropertyVerify -Domain 'D' -Property 'P' -ExpectedValue 'X' -Reader (New-ThrowingReader -Msg 'errore simulato')
    Assert-Equal 'Unknown' $r.Outcome "un Reader che lancia un'eccezione deve produrre Unknown"
    Assert-True ($r.Reason -like 'READER_THREW*') "il motivo deve indicare che il Reader ha lanciato un'eccezione"
}

Invoke-Test "08b - Reader che dichiara ReadError -> Unknown (mai Mismatch)" {
    $r = Invoke-DomainPropertyVerify -Domain 'D' -Property 'P' -ExpectedValue 'X' -Reader (New-ReadErrorReader -Msg 'accesso negato')
    Assert-Equal 'Unknown' $r.Outcome "un Reader che dichiara ReadError deve produrre Unknown"
    Assert-True ($r.Reason -like 'READ_ERROR*') "il motivo deve riportare l'errore dichiarato dal Reader"
}

Invoke-Test "08c - Unknown non e' mai silenziosamente uguale a Match ne' a Mismatch (verifica esplicita del valore letterale)" {
    $r = Invoke-DomainPropertyVerify -Domain 'D' -Property 'P' -ExpectedValue 'X' -Reader (New-ThrowingReader)
    Assert-True ($r.Outcome -ne 'Match') "Unknown non deve mai coincidere testualmente con Match"
    Assert-True ($r.Outcome -ne 'Mismatch') "Unknown non deve mai coincidere testualmente con Mismatch"
    Assert-Equal 'Unknown' $r.Outcome "l'unico valore ammesso in questo scenario e' Unknown"
}

Invoke-Test "11-support - Invoke-DomainPropertyVerify con esito Found e valori identici -> Match, campi risultato popolati correttamente" {
    $r = Invoke-DomainPropertyVerify -Domain 'DOM' -Property 'PROP' -ExpectedValue 'ciao' -Reader (New-FoundReader -Value 'ciao') -ComparisonType 'Exact'
    Assert-Equal 'DOM' $r.Domain "il campo Domain deve essere quello passato"
    Assert-Equal 'PROP' $r.Property "il campo Property deve essere quello passato"
    Assert-Equal 'ciao' $r.ExpectedValue "ExpectedValue deve riflettere il valore atteso"
    Assert-Equal 'ciao' $r.ActualValue "ActualValue deve riflettere il valore letto"
    Assert-Equal 'Exact' $r.ComparisonType "ComparisonType deve essere riportato nel risultato"
    Assert-Equal 'Match' $r.Outcome "Outcome deve essere Match"
}

# ═════════════════════════════════════════════════════════════════════════════
# Marcatore NotPresent (TASK 9) - test dedicati alla nuova estensione
# ═════════════════════════════════════════════════════════════════════════════

Invoke-Test "12 - NotPresent contro NotPresent e' sempre Match, sotto qualunque ComparisonType" {
    $m1 = New-WouNotPresentMarker
    $m2 = New-WouNotPresentMarker
    foreach ($ct in @('Exact', 'Numeric', 'Boolean', 'CaseInsensitiveString')) {
        $r = Compare-WouValues -Expected $m1 -Actual $m2 -ComparisonType $ct
        Assert-Equal 'Match' $r.Outcome "NotPresent vs NotPresent deve essere Match sotto $ct"
        Assert-Equal 'BOTH_NOT_PRESENT' $r.Reason "il motivo deve essere BOTH_NOT_PRESENT sotto $ct"
    }
}

Invoke-Test "13 - NotPresent contro un valore reale e' sempre Mismatch, mai confuso con un valore numerico/stringa/booleano" {
    $m = New-WouNotPresentMarker
    $r1 = Compare-WouValues -Expected $m -Actual 0 -ComparisonType 'Numeric'
    Assert-Equal 'Mismatch' $r1.Outcome "NotPresent vs 0 (Numeric) deve essere Mismatch, non Match per coincidenza"
    $r2 = Compare-WouValues -Expected $m -Actual '' -ComparisonType 'Exact'
    Assert-Equal 'Mismatch' $r2.Outcome "NotPresent vs stringa vuota (Exact) deve essere Mismatch"
    $r3 = Compare-WouValues -Expected $m -Actual $false -ComparisonType 'Boolean'
    Assert-Equal 'Mismatch' $r3.Outcome "NotPresent vs false (Boolean) deve essere Mismatch"
}

Invoke-Test "14 - NotPresent e null restano concetti distinti, mai confusi fra loro" {
    $m = New-WouNotPresentMarker
    $r = Compare-WouValues -Expected $m -Actual $null -ComparisonType 'Exact'
    Assert-Equal 'Mismatch' $r.Outcome "NotPresent vs null devono risultare diversi, non intercambiabili"
}

Invoke-Test "15 - il marcatore sopravvive al round-trip JSON e continua a essere riconosciuto come NotPresent" {
    $original = New-WouNotPresentMarker
    $json = $original | ConvertTo-Json
    $roundTripped = $json | ConvertFrom-Json

    Assert-Equal $true (Test-WouIsNotPresent -Value $roundTripped) "il valore riletto da JSON deve essere riconosciuto come NotPresent"
    $r = Compare-WouValues -Expected $original -Actual $roundTripped -ComparisonType 'Numeric'
    Assert-Equal 'Match' $r.Outcome "il marcatore originale e quello ricostruito da JSON devono confrontarsi come Match, sotto qualunque ComparisonType"
}

Invoke-Test "16 - Invoke-DomainPropertyVerify riconosce correttamente NotPresent atteso e trovato tramite un Reader strutturato" {
    $marker = New-WouNotPresentMarker
    $reader = { param($p) [PSCustomObject]@{ Status = 'Found'; Value = (New-WouNotPresentMarker) } }
    $r = Invoke-DomainPropertyVerify -Domain 'D' -Property 'P' -ExpectedValue $marker -Reader $reader -ComparisonType 'Numeric'
    Assert-Equal 'Match' $r.Outcome "atteso NotPresent, trovato NotPresent (via Reader), deve essere Match anche sotto Numeric"
}

# ═════════════════════════════════════════════════════════════════════════════
# ComparisonType DWord (TASK 10A) - test dedicati al bug reale trovato sul
# LIVE test di Windows (Multimedia.NetworkThrottlingIndex)
# ═════════════════════════════════════════════════════════════════════════════

Invoke-Test "17 - DWord: Int32(-1) e UInt32(4294967295) sono Match (stesso bit pattern 0xFFFFFFFF)" {
    $r = Compare-WouValues -Expected ([int32]-1) -Actual ([uint32]4294967295) -ComparisonType 'DWord'
    Assert-Equal 'Match' $r.Outcome "Int32(-1) e UInt32(4294967295) devono essere Match sotto DWord"
    Assert-Equal 'DWORD_BITPATTERN_EQUAL' $r.Reason "il motivo deve essere esplicito"
}

Invoke-Test "18 - DWord: Int64(-1) e UInt32(4294967295) sono Match (round-trip JSON plausibile)" {
    $r = Compare-WouValues -Expected ([int64]-1) -Actual ([uint32]4294967295) -ComparisonType 'DWord'
    Assert-Equal 'Match' $r.Outcome "Int64(-1) e UInt32(4294967295) devono essere Match sotto DWord"
}

Invoke-Test "19 - DWord: la stessa Int32(-1) confrontata con se stessa resta Match (caso banale, nessuna regressione)" {
    $r = Compare-WouValues -Expected ([int32]-1) -Actual ([int32]-1) -ComparisonType 'DWord'
    Assert-Equal 'Match' $r.Outcome "-1 vs -1 deve restare Match"
}

Invoke-Test "20 - DWord: valori DAVVERO diversi restano Mismatch (1 vs -1)" {
    $r = Compare-WouValues -Expected ([int32]1) -Actual ([int32]-1) -ComparisonType 'DWord'
    Assert-Equal 'Mismatch' $r.Outcome "1 e -1 sono bit pattern diversi: devono restare Mismatch, DWord non deve diventare permissivo"
}

Invoke-Test "21 - DWord: valori DAVVERO diversi restano Mismatch (4294967294 vs 4294967295)" {
    $r = Compare-WouValues -Expected ([uint32]4294967294) -Actual ([uint32]4294967295) -ComparisonType 'DWord'
    Assert-Equal 'Mismatch' $r.Outcome "4294967294 e 4294967295 differiscono di un bit: devono restare Mismatch"
}

Invoke-Test "22 - DWord: una stringa non diventa mai un DWORD per coincidenza (stessa disciplina di Numeric)" {
    $r = Compare-WouValues -Expected ([int32]-1) -Actual '4294967295' -ComparisonType 'DWord'
    Assert-Equal 'Mismatch' $r.Outcome "una stringa non deve mai essere interpretata come DWORD"
    Assert-True ($r.Reason -like 'DWORD_KIND_MISMATCH*') "il motivo deve indicare esplicitamente il kind mismatch"
}

Invoke-Test "23 - DWord: il marcatore -1 sopravvive al round-trip JSON e resta riconosciuto come lo stesso DWORD" {
    $original = [int32]-1
    $json = $original | ConvertTo-Json
    $roundTripped = $json | ConvertFrom-Json
    $r = Compare-WouValues -Expected $original -Actual $roundTripped -ComparisonType 'DWord'
    Assert-Equal 'Match' $r.Outcome "il valore originale e quello ricostruito da JSON devono combaciare sotto DWord"
}

Invoke-Test "24 - Numeric NON diventa permissivo: Int32(-1) vs UInt32(4294967295) restano Mismatch sotto Numeric (nessuna regressione del ComparisonType esistente)" {
    $r = Compare-WouValues -Expected ([int32]-1) -Actual ([uint32]4294967295) -ComparisonType 'Numeric'
    Assert-Equal 'Mismatch' $r.Outcome "sotto Numeric, -1 e 4294967295 sono numeri diversi: devono restare Mismatch. DWord e' un ComparisonType separato, non una modifica di Numeric"
}

Invoke-Test "25 - Invoke-DomainPropertyVerify con ComparisonType=DWord riconosce correttamente il caso reale del LIVE test" {
    $reader = { param($p) [PSCustomObject]@{ Status = 'Found'; Value = [uint32]4294967295 } }
    $r = Invoke-DomainPropertyVerify -Domain 'D' -Property 'NetworkThrottlingIndex' -ExpectedValue ([int32]-1) -Reader $reader -ComparisonType 'DWord'
    Assert-Equal 'Match' $r.Outcome "il caso reale del LIVE test (Expected=-1, Actual letto come UInt32 4294967295) deve risultare Match"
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
