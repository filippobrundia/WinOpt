#Requires -Version 5.1
<#
  WinOpt Unificata - Tests\Test-DomainAdoptionWorkflow.ps1
  Suite di test automatici per TASK 8 (Domain First-Management / Adoption Workflow).

  Stesso harness minimale senza Pester dei task precedenti.
  Domini/profili fittizi, nessuna lettura/scrittura reale di Windows.
#>

Set-StrictMode -Version Latest
$ErrorActionPreference = 'Stop'

. (Join-Path $PSScriptRoot '..\Core\DomainAdoptionWorkflow.ps1')

$Script:TestsRun    = 0
$Script:TestsPassed = 0
$Script:TestsFailed = 0
$Script:FailedNames = @()

function New-TestDir {
    $dir = Join-Path ([System.IO.Path]::GetTempPath()) ("winopt_adoptwf_test_" + [guid]::NewGuid().ToString('N'))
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

function New-CountingCaptureReader {
    <# CaptureReader che restituisce SEMPRE lo stesso hashtable, e conta
       quante volte e' stato realmente invocato (tramite [ref], non
       $script: - lezione appresa nel TASK 7). #>
    param([hashtable]$Values)
    $callCount = [ref]0
    $reader = { $callCount.Value++; return $Values.Clone() }.GetNewClosure()
    return [PSCustomObject]@{ Reader = $reader; CallCount = $callCount }
}

function New-ThrowingCaptureReader {
    param([string]$Msg = 'lettura di adozione fallita')
    return { throw $Msg }.GetNewClosure()
}

# ═════════════════════════════════════════════════════════════════════════════
# T01 - Dominio mai adottato -> capture completa + marker + register
# ═════════════════════════════════════════════════════════════════════════════
Invoke-Test "T01 - un dominio mai adottato viene catturato interamente, con marker valido e state registrato" {
    $dir = New-TestDir
    $statePath = Join-Path $dir "winopt.state.json"
    try {
        $cr = New-CountingCaptureReader -Values @{ 'P1' = 'v1'; 'P2' = 'v2' }
        $def = [PSCustomObject]@{ Name = 'DOM1'; Properties = @('P1', 'P2'); CaptureReader = $cr.Reader }

        $r = Invoke-WouDomainAdoption -StatePath $statePath -AdoptionRoot $dir -DomainDefinition $def

        Assert-Equal 'Adopted' $r.Result "Result deve essere Adopted"
        Assert-Equal $true $r.Recaptured "Recaptured deve essere true alla prima adozione"
        Assert-Equal 1 $cr.CallCount.Value "CaptureReader deve essere invocato esattamente una volta"

        $snap = Test-DomainAdoptionSnapshot -Root $dir -Domain 'DOM1'
        Assert-Equal 'Valid' $snap.Status "la snapshot su disco deve essere Valid (marker+hash corretti)"

        $state = (Get-WinOptState -Path $statePath).State
        $modules = @($state.Adoption.Modules.PSObject.Properties | ForEach-Object { $_.Name })
        Assert-True ($modules -contains 'DOM1') "Adoption.Modules deve contenere DOM1"
        Assert-Equal $true $state.Adoption.Modules.DOM1.Valid "l'entry in Adoption.Modules deve avere Valid=true"
    } finally {
        Remove-Item -LiteralPath $dir -Recurse -Force -ErrorAction SilentlyContinue
    }
}

# ═════════════════════════════════════════════════════════════════════════════
# T02 - Dominio gia' validamente adottato -> nessuna ricattura
# ═════════════════════════════════════════════════════════════════════════════
Invoke-Test "T02 - un dominio gia' validamente adottato non viene ricatturato: CaptureReader non e' nemmeno invocato" {
    $dir = New-TestDir
    $statePath = Join-Path $dir "winopt.state.json"
    try {
        $cr = New-CountingCaptureReader -Values @{ 'P1' = 'v1' }
        $def = [PSCustomObject]@{ Name = 'DOM1'; Properties = @('P1'); CaptureReader = $cr.Reader }

        Invoke-WouDomainAdoption -StatePath $statePath -AdoptionRoot $dir -DomainDefinition $def | Out-Null
        Assert-Equal 1 $cr.CallCount.Value "precondizione: una chiamata alla prima adozione"

        $paths = Get-DomainAdoptionPaths -Root $dir -Domain 'DOM1'
        $hashBefore = (Get-FileHash -LiteralPath $paths.BackupFile -Algorithm SHA256).Hash

        $r2 = Invoke-WouDomainAdoption -StatePath $statePath -AdoptionRoot $dir -DomainDefinition $def

        Assert-Equal 'Adopted' $r2.Result "Result deve restare Adopted"
        Assert-Equal $false $r2.Recaptured "Recaptured deve essere false la seconda volta"
        Assert-Equal 1 $cr.CallCount.Value "CaptureReader NON deve essere invocato una seconda volta"

        $hashAfter = (Get-FileHash -LiteralPath $paths.BackupFile -Algorithm SHA256).Hash
        Assert-Equal $hashBefore $hashAfter "il file di backup non deve essere cambiato"
    } finally {
        Remove-Item -LiteralPath $dir -Recurse -Force -ErrorAction SilentlyContinue
    }
}

# ═════════════════════════════════════════════════════════════════════════════
# T03/T04/T05 - Snapshot invalida / marker mancante / hash mismatch -> ricattura ammessa
# ═════════════════════════════════════════════════════════════════════════════
Invoke-Test "T03 - marker mancante consente la ricattura" {
    $dir = New-TestDir
    $statePath = Join-Path $dir "winopt.state.json"
    try {
        $cr = New-CountingCaptureReader -Values @{ 'P1' = 'v2' }
        $def = [PSCustomObject]@{ Name = 'DOM1'; Properties = @('P1'); CaptureReader = $cr.Reader }

        Invoke-DomainAdoptionCapture -Root $dir -Domain 'DOM1' -Properties @{ 'P1' = 'v1-vecchio' } | Out-Null
        $paths = Get-DomainAdoptionPaths -Root $dir -Domain 'DOM1'
        Remove-Item -LiteralPath $paths.MarkerFile -Force

        $r = Invoke-WouDomainAdoption -StatePath $statePath -AdoptionRoot $dir -DomainDefinition $def

        Assert-Equal 'Adopted' $r.Result "la ricattura deve riuscire"
        Assert-Equal $true $r.Recaptured "Recaptured deve essere true"
        Assert-Equal 1 $cr.CallCount.Value "CaptureReader deve essere invocato per la ricattura"

        $snap = Test-DomainAdoptionSnapshot -Root $dir -Domain 'DOM1'
        Assert-Equal 'v2' $snap.BackupDocument.Properties.P1 "il contenuto deve riflettere la NUOVA cattura"
    } finally {
        Remove-Item -LiteralPath $dir -Recurse -Force -ErrorAction SilentlyContinue
    }
}

Invoke-Test "T04 - hash mismatch (backup manomesso) consente la ricattura" {
    $dir = New-TestDir
    $statePath = Join-Path $dir "winopt.state.json"
    try {
        $cr = New-CountingCaptureReader -Values @{ 'P1' = 'v-nuovo' }
        $def = [PSCustomObject]@{ Name = 'DOM1'; Properties = @('P1'); CaptureReader = $cr.Reader }

        Invoke-DomainAdoptionCapture -Root $dir -Domain 'DOM1' -Properties @{ 'P1' = 'v-originale' } | Out-Null
        $paths = Get-DomainAdoptionPaths -Root $dir -Domain 'DOM1'
        $content = Get-Content -LiteralPath $paths.BackupFile -Raw
        Set-Content -LiteralPath $paths.BackupFile -Value ($content -replace 'v-originale', 'MANOMESSO') -Encoding UTF8 -NoNewline

        $r = Invoke-WouDomainAdoption -StatePath $statePath -AdoptionRoot $dir -DomainDefinition $def

        Assert-Equal 'Adopted' $r.Result "la ricattura deve riuscire dopo un hash mismatch"
        Assert-Equal $true $r.Recaptured "Recaptured deve essere true"

        $snap = Test-DomainAdoptionSnapshot -Root $dir -Domain 'DOM1'
        Assert-Equal 'Valid' $snap.Status "dopo la ricattura la snapshot deve essere Valid"
        Assert-Equal 'v-nuovo' $snap.BackupDocument.Properties.P1 "il contenuto deve riflettere la nuova cattura, non quello manomesso"
    } finally {
        Remove-Item -LiteralPath $dir -Recurse -Force -ErrorAction SilentlyContinue
    }
}

Invoke-Test "T05 - una snapshot del tutto assente (dominio mai visto) e' trattata come da adottare, non come errore" {
    $dir = New-TestDir
    $statePath = Join-Path $dir "winopt.state.json"
    try {
        $cr = New-CountingCaptureReader -Values @{ 'P1' = 'v1' }
        $def = [PSCustomObject]@{ Name = 'DOM_MAI_VISTO'; Properties = @('P1'); CaptureReader = $cr.Reader }

        $r = Invoke-WouDomainAdoption -StatePath $statePath -AdoptionRoot $dir -DomainDefinition $def
        Assert-Equal 'Adopted' $r.Result "un dominio del tutto nuovo deve essere adottato normalmente"
        Assert-Equal 1 $cr.CallCount.Value "CaptureReader deve essere invocato"
    } finally {
        Remove-Item -LiteralPath $dir -Recurse -Force -ErrorAction SilentlyContinue
    }
}

# ═════════════════════════════════════════════════════════════════════════════
# T06 - Capture include proprieta' I22 anche se non usate dal target corrente
# ═════════════════════════════════════════════════════════════════════════════
Invoke-Test "T06 - la cattura include tutte le proprieta' dichiarate (I22), anche quelle non gestite dal profilo oggi attivo" {
    $dir = New-TestDir
    $statePath = Join-Path $dir "winopt.state.json"
    try {
        $fullSurface = @{
            'Common.Always'          = 'x'
            'PerformanceOnly.Fake'   = 'y'
            'AggressiveOnly.Fake'    = 'z'
        }
        $cr = New-CountingCaptureReader -Values $fullSurface
        $def = [PSCustomObject]@{ Name = 'DOM1'; Properties = @($fullSurface.Keys); CaptureReader = $cr.Reader }

        Invoke-WouDomainAdoption -StatePath $statePath -AdoptionRoot $dir -DomainDefinition $def | Out-Null

        $snap = Test-DomainAdoptionSnapshot -Root $dir -Domain 'DOM1'
        $capturedNames = @($snap.BackupDocument.Properties.PSObject.Properties | ForEach-Object { $_.Name })
        foreach ($name in $fullSurface.Keys) {
            Assert-True ($capturedNames -contains $name) "la proprieta' '$name' deve essere presente nella cattura anche se non 'attiva' in nessun profilo specifico di questo test"
        }
        Assert-Equal 3 $snap.BackupDocument.PropertyCount "PropertyCount deve riflettere TUTTE le proprieta' dichiarate"
    } finally {
        Remove-Item -LiteralPath $dir -Recurse -Force -ErrorAction SilentlyContinue
    }
}

# ═════════════════════════════════════════════════════════════════════════════
# T06b - Violazione di I22 (CaptureReader restituisce meno proprieta' del dichiarato) -> bloccato
# ═════════════════════════════════════════════════════════════════════════════
Invoke-Test "T06b - un CaptureReader che restituisce MENO proprieta' di quelle dichiarate viola I22 e blocca l'adozione" {
    $dir = New-TestDir
    $statePath = Join-Path $dir "winopt.state.json"
    try {
        $incompleteReader = { return @{ 'P1' = 'v1' } }   # manca 'P2', dichiarata sotto
        $def = [PSCustomObject]@{ Name = 'DOM1'; Properties = @('P1', 'P2'); CaptureReader = $incompleteReader }

        $r = Invoke-WouDomainAdoption -StatePath $statePath -AdoptionRoot $dir -DomainDefinition $def

        Assert-Equal 'AdoptionFailed' $r.Result "una cattura incompleta rispetto a I22 deve fallire l'adozione"
        Assert-True ($r.Reason -like '*CAPTURE_PROPERTY_SET_MISMATCH*') "il motivo deve indicare esplicitamente il disallineamento"

        $snap = Test-DomainAdoptionSnapshot -Root $dir -Domain 'DOM1'
        Assert-True ($snap.Status -ne 'Valid') "nessuna snapshot valida deve risultare da una cattura rifiutata"
    } finally {
        Remove-Item -LiteralPath $dir -Recurse -Force -ErrorAction SilentlyContinue
    }
}

# ═════════════════════════════════════════════════════════════════════════════
# T07 - CaptureReader che fallisce -> dominio non adottato
# ═════════════════════════════════════════════════════════════════════════════
Invoke-Test "T07 - un CaptureReader che lancia un'eccezione lascia il dominio non adottato, in modo esplicito" {
    $dir = New-TestDir
    $statePath = Join-Path $dir "winopt.state.json"
    try {
        $def = [PSCustomObject]@{ Name = 'DOM1'; Properties = @('P1'); CaptureReader = (New-ThrowingCaptureReader -Msg 'accesso negato') }

        $r = Invoke-WouDomainAdoption -StatePath $statePath -AdoptionRoot $dir -DomainDefinition $def

        Assert-Equal 'AdoptionFailed' $r.Result "Result deve essere AdoptionFailed"
        Assert-True ($r.Reason -like '*CAPTURE_READER_THREW*') "il motivo deve indicare che il CaptureReader ha lanciato un'eccezione"

        $snap = Test-DomainAdoptionSnapshot -Root $dir -Domain 'DOM1'
        Assert-True ($snap.Status -ne 'Valid') "nessuna snapshot deve risultare valida"
    } finally {
        Remove-Item -LiteralPath $dir -Recurse -Force -ErrorAction SilentlyContinue
    }
}

# ═════════════════════════════════════════════════════════════════════════════
# T08 - Failure di un dominio blocca la transizione prima di qualsiasi Writer
# ═════════════════════════════════════════════════════════════════════════════
Invoke-Test "T08 - se un dominio non e' adottabile, la transizione completa viene bloccata prima che QUALUNQUE Writer venga invocato" {
    $dir = New-TestDir
    $statePath = Join-Path $dir "winopt.state.json"
    try {
        Initialize-WinOptState -Path $statePath | Out-Null
        $s = (Get-WinOptState -Path $statePath).State
        $s.CurrentProfile = 'A'
        Save-WinOptState -Path $statePath -StateObject $s | Out-Null

        $writeCountGood = [ref]0
        $stateGood = @{ 'P1' = 'A-Value' }
        $writerGood = { param($n, $v) $writeCountGood.Value++; $stateGood[$n] = $v }.GetNewClosure()
        $readerGood = {
            param($n)
            if ($stateGood.ContainsKey($n)) { return [PSCustomObject]@{ Status = 'Found'; Value = $stateGood[$n] } }
            return [PSCustomObject]@{ Status = 'NotFound'; Value = $null }
        }.GetNewClosure()
        $schemaGood = @{
            'P1' = @{
                'A' = @{ ManagementState = 'Managed'; Value = 'A-Value'; ComparisonType = 'Exact' }
                'B' = @{ ManagementState = 'Managed'; Value = 'B-Value'; ComparisonType = 'Exact' }
            }
        }
        $goodCr = New-CountingCaptureReader -Values @{ 'P1' = 'Adoption-Good' }
        $specGood = @{
            Domain = 'DOM_GOOD'; Schema = $schemaGood; Reader = $readerGood; Writer = $writerGood
            Properties = @('P1'); CaptureReader = $goodCr.Reader
        }

        $specBad = @{
            Domain = 'DOM_BAD'; Schema = $schemaGood; Reader = $readerGood; Writer = $writerGood
            Properties = @('P1'); CaptureReader = (New-ThrowingCaptureReader -Msg 'dominio non leggibile')
        }

        $result = Invoke-WouProfileTransitionWithAdoption -StatePath $statePath -AdoptionRoot $dir `
                      -TargetProfile 'B' -DomainSpecs @($specGood, $specBad) -KnownProfiles @('A', 'B', 'C')

        Assert-Equal 'Blocked' $result.TransitionOutcome "l'intera transizione deve essere bloccata"
        Assert-True ($result.Reason -like '*DOM_BAD*') "il motivo deve identificare il dominio che ha fatto fallire l'adozione"
        Assert-Equal 0 $writeCountGood.Value "il Writer del dominio SANO non deve mai essere invocato se un altro dominio non e' adottabile"
        Assert-Equal 0 (@($result.Rows)).Count "nessuna riga di piano deve essere stata generata/eseguita"
    } finally {
        Remove-Item -LiteralPath $dir -Recurse -Force -ErrorAction SilentlyContinue
    }
}

# ═════════════════════════════════════════════════════════════════════════════
# T09 - Due domini entrambi validi -> il workflow procede
# ═════════════════════════════════════════════════════════════════════════════
Invoke-Test "T09 - due domini gia' entrambi validamente adottati permettono alla transizione di procedere normalmente" {
    $dir = New-TestDir
    $statePath = Join-Path $dir "winopt.state.json"
    try {
        Initialize-WinOptState -Path $statePath | Out-Null
        $s = (Get-WinOptState -Path $statePath).State
        $s.CurrentProfile = 'A'
        Save-WinOptState -Path $statePath -StateObject $s | Out-Null

        Invoke-DomainAdoptionCapture -Root $dir -Domain 'DOM_A' -Properties @{ 'P1' = 'Adoption-A' } | Out-Null
        Invoke-DomainAdoptionCapture -Root $dir -Domain 'DOM_B' -Properties @{ 'P1' = 'Adoption-B' } | Out-Null

        $sys1 = @{ 'P1' = 'A-Value' }; $sys2 = @{ 'P1' = 'A-Value' }
        $mkWriter = { param($st) { param($n, $v) $st[$n] = $v }.GetNewClosure() }
        $mkReader = { param($st) { param($n) if ($st.ContainsKey($n)) { [PSCustomObject]@{Status='Found';Value=$st[$n]} } else { [PSCustomObject]@{Status='NotFound';Value=$null} } }.GetNewClosure() }

        $schema = @{ 'P1' = @{ 'A' = @{ManagementState='Managed';Value='A-Value';ComparisonType='Exact'}; 'B' = @{ManagementState='Managed';Value='B-Value';ComparisonType='Exact'} } }
        $neverCalled = New-ThrowingCaptureReader -Msg 'non deve mai essere invocato: gia adottato'

        $specA = @{ Domain='DOM_A'; Schema=$schema; Reader=(& $mkReader $sys1); Writer=(& $mkWriter $sys1); Properties=@('P1'); CaptureReader=$neverCalled }
        $specB = @{ Domain='DOM_B'; Schema=$schema; Reader=(& $mkReader $sys2); Writer=(& $mkWriter $sys2); Properties=@('P1'); CaptureReader=$neverCalled }

        $result = Invoke-WouProfileTransitionWithAdoption -StatePath $statePath -AdoptionRoot $dir `
                      -TargetProfile 'B' -DomainSpecs @($specA, $specB) -KnownProfiles @('A', 'B', 'C')

        Assert-Equal 'Committed' $result.TransitionOutcome "la transizione deve procedere e riuscire"
        Assert-Equal 'Success' $result.PlanOutcome "PlanOutcome deve essere Success"
    } finally {
        Remove-Item -LiteralPath $dir -Recurse -Force -ErrorAction SilentlyContinue
    }
}

# ═════════════════════════════════════════════════════════════════════════════
# T10 - Uno valido + uno nuovo -> cattura solo quello nuovo
# ═════════════════════════════════════════════════════════════════════════════
Invoke-Test "T10 - con un dominio gia' valido e uno nuovo, solo il CaptureReader del nuovo viene invocato" {
    $dir = New-TestDir
    $statePath = Join-Path $dir "winopt.state.json"
    try {
        Invoke-DomainAdoptionCapture -Root $dir -Domain 'DOM_OLD' -Properties @{ 'P1' = 'Adoption-Old' } | Out-Null

        $crOld = New-CountingCaptureReader -Values @{ 'P1' = 'NON-DOVREBBE-ESSERE-USATO' }
        $crNew = New-CountingCaptureReader -Values @{ 'P1' = 'Adoption-New' }

        $defOld = [PSCustomObject]@{ Name = 'DOM_OLD'; Properties = @('P1'); CaptureReader = $crOld.Reader }
        $defNew = [PSCustomObject]@{ Name = 'DOM_NEW'; Properties = @('P1'); CaptureReader = $crNew.Reader }

        $batch = Invoke-WouDomainAdoptionBatch -StatePath $statePath -AdoptionRoot $dir -DomainDefinitions @($defOld, $defNew)

        Assert-Equal $true $batch.AllAdopted "entrambi i domini devono risultare adottati"
        Assert-Equal 0 $crOld.CallCount.Value "il CaptureReader del dominio gia' valido non deve mai essere invocato"
        Assert-Equal 1 $crNew.CallCount.Value "il CaptureReader del dominio nuovo deve essere invocato esattamente una volta"
    } finally {
        Remove-Item -LiteralPath $dir -Recurse -Force -ErrorAction SilentlyContinue
    }
}

# ═════════════════════════════════════════════════════════════════════════════
# T11 - Nessun overwrite di AdoptionSnapshot valida
# ═════════════════════════════════════════════════════════════════════════════
Invoke-Test "T11 - l'intero workflow (batch incluso) non sovrascrive mai una AdoptionSnapshot gia' valida" {
    $dir = New-TestDir
    $statePath = Join-Path $dir "winopt.state.json"
    try {
        $cr = New-CountingCaptureReader -Values @{ 'P1' = 'v-primo' }
        $def = [PSCustomObject]@{ Name = 'DOM1'; Properties = @('P1'); CaptureReader = $cr.Reader }
        Invoke-WouDomainAdoption -StatePath $statePath -AdoptionRoot $dir -DomainDefinition $def | Out-Null

        $paths = Get-DomainAdoptionPaths -Root $dir -Domain 'DOM1'
        $hashBefore = (Get-FileHash -LiteralPath $paths.BackupFile -Algorithm SHA256).Hash

        # Un secondo DomainDefinition per lo STESSO dominio, con un
        # CaptureReader che restituirebbe un valore diverso SE invocato.
        $crDiverso = New-CountingCaptureReader -Values @{ 'P1' = 'v-diverso-se-sovrascritto' }
        $defDiverso = [PSCustomObject]@{ Name = 'DOM1'; Properties = @('P1'); CaptureReader = $crDiverso.Reader }
        Invoke-WouDomainAdoptionBatch -StatePath $statePath -AdoptionRoot $dir -DomainDefinitions @($defDiverso) | Out-Null

        $hashAfter = (Get-FileHash -LiteralPath $paths.BackupFile -Algorithm SHA256).Hash
        Assert-Equal $hashBefore $hashAfter "il backup non deve mai essere sovrascritto quando gia' valido"
        Assert-Equal 0 $crDiverso.CallCount.Value "il secondo CaptureReader non deve mai essere invocato"
    } finally {
        Remove-Item -LiteralPath $dir -Recurse -Force -ErrorAction SilentlyContinue
    }
}

# ═════════════════════════════════════════════════════════════════════════════
# T12 - Adoption.Modules aggiornato solo dopo validazione positiva
# ═════════════════════════════════════════════════════════════════════════════
Invoke-Test "T12 - un'adozione fallita non scrive alcuna entry in Adoption.Modules" {
    $dir = New-TestDir
    $statePath = Join-Path $dir "winopt.state.json"
    try {
        Initialize-WinOptState -Path $statePath | Out-Null
        $def = [PSCustomObject]@{ Name = 'DOM_FALLISCE'; Properties = @('P1'); CaptureReader = (New-ThrowingCaptureReader) }

        Invoke-WouDomainAdoption -StatePath $statePath -AdoptionRoot $dir -DomainDefinition $def | Out-Null

        $state = (Get-WinOptState -Path $statePath).State
        $modules = @($state.Adoption.Modules.PSObject.Properties | ForEach-Object { $_.Name })
        Assert-True ($modules -notcontains 'DOM_FALLISCE') "Adoption.Modules non deve contenere un dominio la cui adozione e' fallita"
    } finally {
        Remove-Item -LiteralPath $dir -Recurse -Force -ErrorAction SilentlyContinue
    }
}

# ═════════════════════════════════════════════════════════════════════════════
# T13 - Crash fra file snapshot e register -> riallineamento senza ricattura
# ═════════════════════════════════════════════════════════════════════════════
Invoke-Test "T13 - se il backup su disco e' valido ma lo State Store non lo sa ancora (crash simulato), il workflow riallinea senza ricatturare" {
    $dir = New-TestDir
    $statePath = Join-Path $dir "winopt.state.json"
    try {
        Initialize-WinOptState -Path $statePath | Out-Null

        # Simula un crash avvenuto DOPO la scrittura di backup+marker su
        # disco ma PRIMA della sincronizzazione dello State Store: chiamiamo
        # direttamente la primitiva di cattura del TASK 2, MAI Register.
        Invoke-DomainAdoptionCapture -Root $dir -Domain 'DOM1' -Properties @{ 'P1' = 'Adoption-GiaSuDisco' } | Out-Null

        $state = (Get-WinOptState -Path $statePath).State
        $modulesBefore = @($state.Adoption.Modules.PSObject.Properties | ForEach-Object { $_.Name })
        Assert-True ($modulesBefore -notcontains 'DOM1') "precondizione: lo State Store non sa ancora nulla di DOM1"

        $cr = New-CountingCaptureReader -Values @{ 'P1' = 'NON-DOVREBBE-ESSERE-USATO' }
        $def = [PSCustomObject]@{ Name = 'DOM1'; Properties = @('P1'); CaptureReader = $cr.Reader }

        $r = Invoke-WouDomainAdoption -StatePath $statePath -AdoptionRoot $dir -DomainDefinition $def

        Assert-Equal 'Adopted' $r.Result "il dominio deve risultare adottato dopo il riallineamento"
        Assert-Equal $false $r.Recaptured "non deve essere stata una NUOVA cattura, solo un riallineamento"
        Assert-Equal 0 $cr.CallCount.Value "il CaptureReader non deve essere invocato: il backup su disco era gia' valido"

        $stateAfter = (Get-WinOptState -Path $statePath).State
        $modulesAfter = @($stateAfter.Adoption.Modules.PSObject.Properties | ForEach-Object { $_.Name })
        Assert-True ($modulesAfter -contains 'DOM1') "lo State Store deve ora contenere DOM1"
        Assert-Equal $true $stateAfter.Adoption.Modules.DOM1.Valid "l'entry deve avere Valid=true dopo il riallineamento"
    } finally {
        Remove-Item -LiteralPath $dir -Recurse -Force -ErrorAction SilentlyContinue
    }
}

# ═════════════════════════════════════════════════════════════════════════════
# T14 - Nessuna modifica reale durante preview/preflight
# ═════════════════════════════════════════════════════════════════════════════
Invoke-Test "T14 - il solo preflight (senza procedere all'adozione/esecuzione) non crea alcun file di AdoptionSnapshot" {
    $dir = New-TestDir
    $statePath = Join-Path $dir "winopt.state.json"
    try {
        Initialize-WinOptState -Path $statePath | Out-Null
        $s = (Get-WinOptState -Path $statePath).State
        $s.CurrentProfile = 'A'
        Save-WinOptState -Path $statePath -StateObject $s | Out-Null

        $schema = @{ 'P1' = @{ 'A' = @{ManagementState='Managed';Value='A-Value';ComparisonType='Exact'}; 'B' = @{ManagementState='Managed';Value='B-Value';ComparisonType='Exact'} } }
        $sys = @{ 'P1' = 'A-Value' }
        $reader = { param($n) if ($sys.ContainsKey($n)) { [PSCustomObject]@{Status='Found';Value=$sys[$n]} } else { [PSCustomObject]@{Status='NotFound';Value=$null} } }.GetNewClosure()

        # Solo il preflight del TASK 7 (sola lettura per definizione),
        # senza mai chiamare l'adozione o l'esecuzione.
        $spec = @{ Domain = 'DOM_MAI_ADOTTATO'; Schema = $schema; Reader = $reader; Writer = { param($n,$v) } }
        Test-WouTransitionPreflight -StatePath $statePath -AdoptionRoot $dir -TargetProfile 'B' -DomainSpecs @($spec) -KnownProfiles @('A','B','C') | Out-Null

        $paths = Get-DomainAdoptionPaths -Root $dir -Domain 'DOM_MAI_ADOTTATO'
        Assert-True (-not (Test-Path -LiteralPath $paths.BackupFile)) "il solo preflight non deve MAI creare un file di backup di adozione"
        Assert-True (-not (Test-Path -LiteralPath $paths.MarkerFile)) "il solo preflight non deve MAI creare un file marker"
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
