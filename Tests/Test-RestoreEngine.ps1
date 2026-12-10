#Requires -Version 5.1
<#
  WinOpt Unificata - Tests\Test-RestoreEngine.ps1
  Suite di test automatici per TASK 3 (ripristino granulare da AdoptionSnapshot).

  Stesso harness minimale senza Pester dei task precedenti.

  Dominio fittizio: Writer/Reader operano su un semplice hashtable in
  memoria che simula "lo stato reale del sistema" - nessuna lettura o
  scrittura reale di Windows avviene in nessun punto di questa suite.
#>

Set-StrictMode -Version Latest
$ErrorActionPreference = 'Stop'

. (Join-Path $PSScriptRoot '..\Core\RestoreEngine.ps1')

$Script:TestsRun    = 0
$Script:TestsPassed = 0
$Script:TestsFailed = 0
$Script:FailedNames = @()

function New-TestDir {
    $dir = Join-Path ([System.IO.Path]::GetTempPath()) ("winopt_restore_test_" + [guid]::NewGuid().ToString('N'))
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

function Assert-Null {
    param($Actual, [string]$Message)
    if ($null -ne $Actual) { throw "ASSERT NULL FAILED: $Message (effettivo='$Actual')" }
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
# Fabbrica di un "sistema fittizio": un hashtable in memoria + Writer/Reader
# chiusi su di esso tramite GetNewClosure(), cosi' funzionano correttamente
# indipendentemente da dove vengono invocati dentro RestoreEngine.ps1.
# ─────────────────────────────────────────────────────────────────────────────
function New-FakeDomainSystem {
    param([hashtable]$InitialState = @{})

    $state = @{}
    foreach ($k in $InitialState.Keys) { $state[$k] = $InitialState[$k] }

    $callLog = New-Object System.Collections.Generic.List[string]

    $writer = {
        param($Name, $Value)
        $callLog.Add("WRITE:$Name")
        $state[$Name] = $Value
    }.GetNewClosure()

    $reader = {
        param($Name)
        $callLog.Add("READ:$Name")
        if ($state.ContainsKey($Name)) { return $state[$Name] }
        return $null
    }.GetNewClosure()

    return [PSCustomObject]@{
        State    = $state
        Writer   = $writer
        Reader   = $reader
        CallLog  = $callLog
    }
}

function New-FakeDomainSystemWithThrowingWriter {
    <# Writer che lancia sempre un'eccezione - usato per T10/T12 per provare
       in modo diretto che il Writer non viene MAI invocato quando le
       precondizioni falliscono (se venisse invocato, il test fallirebbe
       con l'eccezione stessa). #>
    $callLog = New-Object System.Collections.Generic.List[string]
    $writer = {
        param($Name, $Value)
        $callLog.Add("WRITE:$Name")
        throw "Questo Writer non deve MAI essere invocato in questo test."
    }.GetNewClosure()
    $reader = {
        param($Name)
        $callLog.Add("READ:$Name")
        return "non-dovrebbe-essere-letto"
    }.GetNewClosure()
    return [PSCustomObject]@{ Writer = $writer; Reader = $reader; CallLog = $callLog }
}

function Get-FakeDomainFullPropertySurface {
    return @{
        'PropA'      = 'ValueA-Adoption'
        'PropB'      = 'ValueB-Adoption'
        'PropC.Null' = $null
        'PropD.Int'  = 7
    }
}

# ═════════════════════════════════════════════════════════════════════════════
# T01 - Restore di una singola proprieta'
# ═════════════════════════════════════════════════════════════════════════════
Invoke-Test "T01 - restore di una singola proprieta' riesce e viene verificato per rilettura" {
    $dir = New-TestDir
    try {
        $props = Get-FakeDomainFullPropertySurface
        Invoke-DomainAdoptionCapture -Root $dir -Domain '99_TESTDOMAIN' -Properties $props | Out-Null

        $sys = New-FakeDomainSystem -InitialState @{ 'PropA' = 'ValoreCorrenteDiverso' }
        $r = Restore-DomainAdoptionProperty -Root $dir -Domain '99_TESTDOMAIN' -PropertyName 'PropA' `
                 -Writer $sys.Writer -Reader $sys.Reader

        Assert-Equal 'Restored' $r.Result "Result deve essere Restored"
        Assert-Equal 'ValueA-Adoption' $r.RestoredValue "RestoredValue deve provenire dallo snapshot"
        Assert-Equal 'ValoreCorrenteDiverso' $r.PreviousValue "PreviousValue deve essere quello letto prima della scrittura"
        Assert-Equal 'ValueA-Adoption' $r.VerifiedValue "VerifiedValue deve essere quello riletto dopo la scrittura"
        Assert-Equal $true $r.VerifiedMatch "VerifiedMatch deve essere true"
        Assert-Equal 'ValueA-Adoption' $sys.State['PropA'] "il sistema fittizio deve riflettere davvero il nuovo valore"
    } finally {
        Remove-Item -LiteralPath $dir -Recurse -Force -ErrorAction SilentlyContinue
    }
}

# ═════════════════════════════════════════════════════════════════════════════
# T02 - Le altre proprieta' restano intatte
# ═════════════════════════════════════════════════════════════════════════════
Invoke-Test "T02 - il restore di una proprieta' non tocca le altre" {
    $dir = New-TestDir
    try {
        $props = Get-FakeDomainFullPropertySurface
        Invoke-DomainAdoptionCapture -Root $dir -Domain '99_TESTDOMAIN' -Properties $props | Out-Null

        $sys = New-FakeDomainSystem -InitialState @{
            'PropA' = 'A-corrente'; 'PropB' = 'B-corrente'; 'PropD.Int' = 999
        }
        Restore-DomainAdoptionProperty -Root $dir -Domain '99_TESTDOMAIN' -PropertyName 'PropA' `
            -Writer $sys.Writer -Reader $sys.Reader | Out-Null

        Assert-Equal 'ValueA-Adoption' $sys.State['PropA'] "PropA deve essere stata ripristinata"
        Assert-Equal 'B-corrente' $sys.State['PropB'] "PropB NON deve essere stata toccata"
        Assert-Equal 999 $sys.State['PropD.Int'] "PropD.Int NON deve essere stata toccata"

        $writeCalls = @($sys.CallLog | Where-Object { $_ -like 'WRITE:*' })
        Assert-Equal 1 $writeCalls.Count "il Writer deve essere stato chiamato esattamente una volta"
        Assert-Equal 'WRITE:PropA' $writeCalls[0] "l'unica scrittura deve riguardare PropA"
    } finally {
        Remove-Item -LiteralPath $dir -Recurse -Force -ErrorAction SilentlyContinue
    }
}

# ═════════════════════════════════════════════════════════════════════════════
# T03 - Proprieta' inesistente nello snapshot
# ═════════════════════════════════════════════════════════════════════════════
Invoke-Test "T03 - una proprieta' non presente nello snapshot non viene mai inventata" {
    $dir = New-TestDir
    try {
        $props = Get-FakeDomainFullPropertySurface
        Invoke-DomainAdoptionCapture -Root $dir -Domain '99_TESTDOMAIN' -Properties $props | Out-Null

        $sys = New-FakeDomainSystemWithThrowingWriter
        $r = Restore-DomainAdoptionProperty -Root $dir -Domain '99_TESTDOMAIN' -PropertyName 'PropZ.MaiEsistita' `
                 -Writer $sys.Writer -Reader $sys.Reader

        Assert-Equal 'PropertyNotFoundInSnapshot' $r.Result "Result deve essere PropertyNotFoundInSnapshot"
        Assert-Equal $false $r.PropertyExisted "PropertyExisted deve essere false"
        Assert-Null $r.RestoredValue "RestoredValue deve restare null, mai inventato"
        Assert-Equal 0 (@($sys.CallLog).Count) "ne' Writer ne' Reader devono essere stati invocati"
    } finally {
        Remove-Item -LiteralPath $dir -Recurse -Force -ErrorAction SilentlyContinue
    }
}

# ═════════════════════════════════════════════════════════════════════════════
# T04 - Snapshot mai catturata (dominio del tutto sconosciuto)
# ═════════════════════════════════════════════════════════════════════════════
Invoke-Test "T04 - un dominio mai adottato produce SnapshotInvalid, mai un tentativo di scrittura" {
    $dir = New-TestDir
    try {
        $sys = New-FakeDomainSystemWithThrowingWriter
        $r = Restore-DomainAdoptionProperty -Root $dir -Domain 'DOMINIO_MAI_ESISTITO' -PropertyName 'QualunquePropr' `
                 -Writer $sys.Writer -Reader $sys.Reader

        Assert-Equal 'SnapshotInvalid' $r.Result "Result deve essere SnapshotInvalid"
        Assert-Equal 'MARKER_MISSING' $r.Reason "il motivo per un dominio mai adottato e' MARKER_MISSING"
        Assert-Equal 0 (@($sys.CallLog).Count) "ne' Writer ne' Reader devono essere stati invocati"
    } finally {
        Remove-Item -LiteralPath $dir -Recurse -Force -ErrorAction SilentlyContinue
    }
}

# ═════════════════════════════════════════════════════════════════════════════
# T05 - Marker mancante dopo una cattura riuscita (distinto da T04)
# ═════════════════════════════════════════════════════════════════════════════
Invoke-Test "T05 - un dominio adottato correttamente ma con marker rimosso in seguito blocca il restore" {
    $dir = New-TestDir
    try {
        $props = Get-FakeDomainFullPropertySurface
        Invoke-DomainAdoptionCapture -Root $dir -Domain '99_TESTDOMAIN' -Properties $props | Out-Null

        # Precondizione: a marker presente, il restore funziona.
        $sysOk = New-FakeDomainSystem -InitialState @{}
        $rOk = Restore-DomainAdoptionProperty -Root $dir -Domain '99_TESTDOMAIN' -PropertyName 'PropA' `
                   -Writer $sysOk.Writer -Reader $sysOk.Reader
        Assert-Equal 'Restored' $rOk.Result "precondizione: con marker presente il restore riesce"

        $paths = Get-DomainAdoptionPaths -Root $dir -Domain '99_TESTDOMAIN'
        Remove-Item -LiteralPath $paths.MarkerFile -Force

        $sys = New-FakeDomainSystemWithThrowingWriter
        $r = Restore-DomainAdoptionProperty -Root $dir -Domain '99_TESTDOMAIN' -PropertyName 'PropA' `
                 -Writer $sys.Writer -Reader $sys.Reader

        Assert-Equal 'SnapshotInvalid' $r.Result "Result deve essere SnapshotInvalid dopo la rimozione del marker"
        Assert-Equal 'MARKER_MISSING' $r.Reason "il motivo deve essere MARKER_MISSING"
        Assert-Equal 0 (@($sys.CallLog).Count) "nessun tentativo di scrittura deve avvenire senza marker"
    } finally {
        Remove-Item -LiteralPath $dir -Recurse -Force -ErrorAction SilentlyContinue
    }
}

# ═════════════════════════════════════════════════════════════════════════════
# T06 - Hash mismatch
# ═════════════════════════════════════════════════════════════════════════════
Invoke-Test "T06 - un backup manomesso (hash non corrispondente) blocca il restore" {
    $dir = New-TestDir
    try {
        $props = Get-FakeDomainFullPropertySurface
        Invoke-DomainAdoptionCapture -Root $dir -Domain '99_TESTDOMAIN' -Properties $props | Out-Null

        $paths = Get-DomainAdoptionPaths -Root $dir -Domain '99_TESTDOMAIN'
        $content = Get-Content -LiteralPath $paths.BackupFile -Raw
        $tampered = $content -replace 'ValueA-Adoption', 'MANOMESSO'
        Set-Content -LiteralPath $paths.BackupFile -Value $tampered -Encoding UTF8 -NoNewline

        $sys = New-FakeDomainSystemWithThrowingWriter
        $r = Restore-DomainAdoptionProperty -Root $dir -Domain '99_TESTDOMAIN' -PropertyName 'PropA' `
                 -Writer $sys.Writer -Reader $sys.Reader

        Assert-Equal 'SnapshotInvalid' $r.Result "Result deve essere SnapshotInvalid"
        Assert-Equal 'HASH_MISMATCH' $r.Reason "il motivo deve essere HASH_MISMATCH"
        Assert-Equal 0 (@($sys.CallLog).Count) "nessun tentativo di scrittura deve avvenire con hash non corrispondente"
    } finally {
        Remove-Item -LiteralPath $dir -Recurse -Force -ErrorAction SilentlyContinue
    }
}

# ═════════════════════════════════════════════════════════════════════════════
# T07 - Valore null ammesso dallo schema
# ═════════════════════════════════════════════════════════════════════════════
Invoke-Test "T07 - una proprieta' il cui valore catturato era null viene ripristinata correttamente a null" {
    $dir = New-TestDir
    try {
        $props = Get-FakeDomainFullPropertySurface   # 'PropC.Null' = $null
        Invoke-DomainAdoptionCapture -Root $dir -Domain '99_TESTDOMAIN' -Properties $props | Out-Null

        $sys = New-FakeDomainSystem -InitialState @{ 'PropC.Null' = 'valore-non-null-da-sovrascrivere' }
        $r = Restore-DomainAdoptionProperty -Root $dir -Domain '99_TESTDOMAIN' -PropertyName 'PropC.Null' `
                 -Writer $sys.Writer -Reader $sys.Reader

        Assert-Equal 'Restored' $r.Result "Result deve essere Restored anche per un valore null"
        Assert-Equal $true $r.PropertyExisted "PropertyExisted deve essere true (la chiave esiste, il valore e' null)"
        Assert-Null $r.RestoredValue "RestoredValue deve essere null"
        Assert-Null $sys.State['PropC.Null'] "il sistema fittizio deve riflettere il valore null"
    } finally {
        Remove-Item -LiteralPath $dir -Recurse -Force -ErrorAction SilentlyContinue
    }
}

# ═════════════════════════════════════════════════════════════════════════════
# T08 - Piu' restore consecutivi
# ═════════════════════════════════════════════════════════════════════════════
Invoke-Test "T08 - piu' restore consecutivi (stessa proprieta') vedono come PreviousValue il risultato del precedente" {
    $dir = New-TestDir
    try {
        $props = Get-FakeDomainFullPropertySurface
        Invoke-DomainAdoptionCapture -Root $dir -Domain '99_TESTDOMAIN' -Properties $props | Out-Null

        $sys = New-FakeDomainSystem -InitialState @{ 'PropA' = 'valore-iniziale-esterno' }

        $r1 = Restore-DomainAdoptionProperty -Root $dir -Domain '99_TESTDOMAIN' -PropertyName 'PropA' -Writer $sys.Writer -Reader $sys.Reader
        Assert-Equal 'Restored' $r1.Result "primo restore deve riuscire"
        Assert-Equal 'valore-iniziale-esterno' $r1.PreviousValue "il primo restore vede il valore ESTERNO come precedente"

        $r2 = Restore-DomainAdoptionProperty -Root $dir -Domain '99_TESTDOMAIN' -PropertyName 'PropA' -Writer $sys.Writer -Reader $sys.Reader
        Assert-Equal 'Restored' $r2.Result "il secondo restore (idempotente) deve riuscire comunque"
        Assert-Equal 'ValueA-Adoption' $r2.PreviousValue "il secondo restore vede il risultato del PRIMO come valore precedente"
        Assert-Equal 'ValueA-Adoption' $r2.VerifiedValue "il valore resta coerente al secondo giro"
    } finally {
        Remove-Item -LiteralPath $dir -Recurse -Force -ErrorAction SilentlyContinue
    }
}

# ═════════════════════════════════════════════════════════════════════════════
# T09 - Due domini indipendenti
# ═════════════════════════════════════════════════════════════════════════════
Invoke-Test "T09 - il restore su un dominio non interferisce con un altro dominio" {
    $dir = New-TestDir
    try {
        Invoke-DomainAdoptionCapture -Root $dir -Domain 'DOMAIN_A' -Properties @{ 'X' = 'A-adoption' } | Out-Null
        Invoke-DomainAdoptionCapture -Root $dir -Domain 'DOMAIN_B' -Properties @{ 'X' = 'B-adoption' } | Out-Null

        $sysA = New-FakeDomainSystem -InitialState @{ 'X' = 'A-corrente' }
        $sysB = New-FakeDomainSystem -InitialState @{ 'X' = 'B-corrente' }

        $rA = Restore-DomainAdoptionProperty -Root $dir -Domain 'DOMAIN_A' -PropertyName 'X' -Writer $sysA.Writer -Reader $sysA.Reader
        $rB = Restore-DomainAdoptionProperty -Root $dir -Domain 'DOMAIN_B' -PropertyName 'X' -Writer $sysB.Writer -Reader $sysB.Reader

        Assert-Equal 'A-adoption' $rA.RestoredValue "DOMAIN_A deve ripristinare il proprio valore"
        Assert-Equal 'B-adoption' $rB.RestoredValue "DOMAIN_B deve ripristinare il proprio valore, non quello di A"
        Assert-Equal 'A-adoption' $sysA.State['X'] "il sistema fittizio A non deve contenere il valore di B"
        Assert-Equal 'B-adoption' $sysB.State['X'] "il sistema fittizio B non deve contenere il valore di A"
    } finally {
        Remove-Item -LiteralPath $dir -Recurse -Force -ErrorAction SilentlyContinue
    }
}

# ═════════════════════════════════════════════════════════════════════════════
# T10 - Nessuna modifica se la precondizione di validazione fallisce (riepilogo esplicito)
# ═════════════════════════════════════════════════════════════════════════════
Invoke-Test "T10 - in ciascuno dei casi di precondizione fallita il Writer non viene MAI invocato" {
    $dir = New-TestDir
    try {
        $props = Get-FakeDomainFullPropertySurface
        Invoke-DomainAdoptionCapture -Root $dir -Domain '99_TESTDOMAIN' -Properties $props | Out-Null
        $paths = Get-DomainAdoptionPaths -Root $dir -Domain '99_TESTDOMAIN'

        # Caso 1: proprieta' inesistente
        $sys1 = New-FakeDomainSystemWithThrowingWriter
        Restore-DomainAdoptionProperty -Root $dir -Domain '99_TESTDOMAIN' -PropertyName 'NonEsiste' -Writer $sys1.Writer -Reader $sys1.Reader | Out-Null
        Assert-Equal 0 (@($sys1.CallLog | Where-Object { $_ -like 'WRITE:*' })).Count "caso proprieta' inesistente: Writer mai invocato"

        # Caso 2: dominio mai adottato
        $sys2 = New-FakeDomainSystemWithThrowingWriter
        Restore-DomainAdoptionProperty -Root $dir -Domain 'DOMINIO_INESISTENTE' -PropertyName 'PropA' -Writer $sys2.Writer -Reader $sys2.Reader | Out-Null
        Assert-Equal 0 (@($sys2.CallLog | Where-Object { $_ -like 'WRITE:*' })).Count "caso dominio inesistente: Writer mai invocato"

        # Caso 3: hash manomesso
        $content = Get-Content -LiteralPath $paths.BackupFile -Raw
        Set-Content -LiteralPath $paths.BackupFile -Value ($content -replace 'ValueB-Adoption', 'X') -Encoding UTF8 -NoNewline
        $sys3 = New-FakeDomainSystemWithThrowingWriter
        Restore-DomainAdoptionProperty -Root $dir -Domain '99_TESTDOMAIN' -PropertyName 'PropB' -Writer $sys3.Writer -Reader $sys3.Reader | Out-Null
        Assert-Equal 0 (@($sys3.CallLog | Where-Object { $_ -like 'WRITE:*' })).Count "caso hash manomesso: Writer mai invocato"
    } finally {
        Remove-Item -LiteralPath $dir -Recurse -Force -ErrorAction SilentlyContinue
    }
}

# ═════════════════════════════════════════════════════════════════════════════
# T11 (extra) - VerifyMismatch: il Writer non lancia eccezioni ma il valore
# reale dopo la scrittura non corrisponde comunque a quello atteso
# ═════════════════════════════════════════════════════════════════════════════
Invoke-Test "T11 - un Writer che 'finge' di scrivere senza applicare davvero il valore produce VerifyMismatch, non Restored" {
    $dir = New-TestDir
    try {
        $props = Get-FakeDomainFullPropertySurface
        Invoke-DomainAdoptionCapture -Root $dir -Domain '99_TESTDOMAIN' -Properties $props | Out-Null

        # Writer che non lancia eccezioni ma non applica davvero la modifica
        # (simula un comando "riuscito" che pero' non ha avuto effetto reale -
        # esattamente il caso che il requisito #7 del TASK vuole intercettare).
        $fakeState = @{ 'PropA' = 'valore-che-non-cambia-mai' }
        $lyingWriter = { param($Name, $Value) }.GetNewClosure()
        $reader = { param($Name) if ($fakeState.ContainsKey($Name)) { $fakeState[$Name] } else { $null } }.GetNewClosure()

        $r = Restore-DomainAdoptionProperty -Root $dir -Domain '99_TESTDOMAIN' -PropertyName 'PropA' `
                 -Writer $lyingWriter -Reader $reader

        Assert-Equal 'VerifyMismatch' $r.Result "Result deve essere VerifyMismatch, non Restored, quando la scrittura non ha eseguito eccezioni ma il valore reale non e' cambiato"
        Assert-Equal $false $r.VerifiedMatch "VerifiedMatch deve essere false"
        Assert-Equal 'ValueA-Adoption' $r.RestoredValue "RestoredValue riporta comunque cosa si e' TENTATO di ripristinare"
        Assert-Equal 'valore-che-non-cambia-mai' $r.VerifiedValue "VerifiedValue riporta il valore reale rimasto invariato"
    } finally {
        Remove-Item -LiteralPath $dir -Recurse -Force -ErrorAction SilentlyContinue
    }
}

# ═════════════════════════════════════════════════════════════════════════════
# T12 (extra) - Writer che lancia eccezione -> WriteFailed, distinto da VerifyMismatch
# ═════════════════════════════════════════════════════════════════════════════
Invoke-Test "T12 - un Writer che lancia un'eccezione produce WriteFailed, distinto da VerifyMismatch" {
    $dir = New-TestDir
    try {
        $props = Get-FakeDomainFullPropertySurface
        Invoke-DomainAdoptionCapture -Root $dir -Domain '99_TESTDOMAIN' -Properties $props | Out-Null

        $sys = New-FakeDomainSystemWithThrowingWriter
        $r = Restore-DomainAdoptionProperty -Root $dir -Domain '99_TESTDOMAIN' -PropertyName 'PropA' `
                 -Writer $sys.Writer -Reader $sys.Reader

        Assert-Equal 'WriteFailed' $r.Result "Result deve essere WriteFailed"
        Assert-Equal 'WRITER_THREW' $r.Reason "Reason deve essere WRITER_THREW"
        Assert-Null $r.VerifiedValue "VerifiedValue non deve essere popolato se la scrittura e' fallita"
        Assert-Null $r.VerifiedMatch "VerifiedMatch non deve essere popolato se la scrittura e' fallita"
    } finally {
        Remove-Item -LiteralPath $dir -Recurse -Force -ErrorAction SilentlyContinue
    }
}

# ═════════════════════════════════════════════════════════════════════════════
# T13 (TASK 4) - RestoreEngine usa DAVVERO Compare-WouValues, non solo per
# coincidenza: un caso che il vecchio confronto a stringa avrebbe gestito
# diversamente da come lo gestisce ComparisonType='Numeric'.
# ═════════════════════════════════════════════════════════════════════════════
Invoke-Test "T13 - Restore-DomainAdoptionProperty con -ComparisonType Numeric riconosce come Match tipi CLR numerici diversi" {
    $dir = New-TestDir
    try {
        $props = @{ 'NumericProp' = [int32]42 }
        Invoke-DomainAdoptionCapture -Root $dir -Domain '99_TESTDOMAIN' -Properties $props | Out-Null

        # NOTA (scoperta durante i test): il tipo CLR con cui un numero
        # sopravvive al round-trip JSON dipende dalla versione/piattaforma
        # di PowerShell (qui, PS7 su Linux, ConvertFrom-Json produce sempre
        # Int64 per un intero, indipendentemente da come e' stato scritto
        # in origine). Il test non puo' quindi assumere un tipo CLR fisso
        # per il valore nello snapshot - lo interroga a runtime e sceglie
        # per il Writer un tipo DIVERSO da quello reale, cosi' il mismatch
        # di tipo sotto 'Exact' e' garantito qualunque sia il comportamento
        # di ConvertFrom-Json sulla piattaforma in uso (inclusa Windows
        # PowerShell 5.1, dove il comportamento storico e' diverso da PS7).
        $snapshotCheck = Test-DomainAdoptionSnapshot -Root $dir -Domain '99_TESTDOMAIN'
        $snapshotType  = $snapshotCheck.BackupDocument.Properties.'NumericProp'.GetType()
        $differentType = if ($snapshotType -eq [int64]) { [int32] } else { [int64] }

        $fakeState = @{}
        $writer = { param($Name, $Value) $fakeState[$Name] = $Value -as $differentType }.GetNewClosure()
        $reader = { param($Name) if ($fakeState.ContainsKey($Name)) { $fakeState[$Name] } else { $null } }.GetNewClosure()

        $rNumeric = Restore-DomainAdoptionProperty -Root $dir -Domain '99_TESTDOMAIN' -PropertyName 'NumericProp' `
                        -Writer $writer -Reader $reader -ComparisonType 'Numeric'
        Assert-Equal 'Restored' $rNumeric.Result "con ComparisonType Numeric, tipi CLR numerici diversi con lo stesso valore devono essere considerati un restore riuscito"
        Assert-Equal $true $rNumeric.VerifiedMatch "VerifiedMatch deve essere true sotto Numeric"

        # Stesso identico scenario ma con ComparisonType (default) 'Exact':
        # deve invece risultare un mismatch di TIPO, a dimostrazione che il
        # comportamento dipende REALMENTE dalla primitiva Compare-WouValues
        # e non da un confronto a stringa che li avrebbe sempre considerati
        # uguali (42 vs 42 come stringa sarebbe stato "uguale" in ogni caso,
        # mascherando la differenza di tipo).
        $fakeState2 = @{}
        $writer2 = { param($Name, $Value) $fakeState2[$Name] = $Value -as $differentType }.GetNewClosure()
        $reader2 = { param($Name) if ($fakeState2.ContainsKey($Name)) { $fakeState2[$Name] } else { $null } }.GetNewClosure()

        $rExact = Restore-DomainAdoptionProperty -Root $dir -Domain '99_TESTDOMAIN' -PropertyName 'NumericProp' `
                      -Writer $writer2 -Reader $reader2 -ComparisonType 'Exact'
        Assert-Equal 'VerifyMismatch' $rExact.Result "con ComparisonType Exact (default), un tipo CLR numerico deliberatamente diverso deve risultare un mismatch: prova che il confronto e' quello reale di VerifyEngine, non un residuo a stringa"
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
