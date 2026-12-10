#Requires -Version 5.1
<#
  WinOpt Unificata - Tests\Test-StateStore.ps1
  Suite di test automatici per TASK 1 (Core State Schema / StateStore.ps1).

  Non dipende da Pester (deliberatamente, per restare eseguibile identica sia
  su Windows PowerShell 5.1 sia su PowerShell 7+ senza gestire versioni di
  moduli esterni) - harness minimale con Assert-True/Assert-Equal e contatori
  PASS/FAIL.

  Ogni test lavora in una cartella temporanea dedicata e la ripulisce alla
  fine, cosi' i test sono indipendenti tra loro e ripetibili.
#>

Set-StrictMode -Version Latest
$ErrorActionPreference = 'Stop'

. (Join-Path $PSScriptRoot '..\Core\StateStore.ps1')

$Script:TestsRun    = 0
$Script:TestsPassed = 0
$Script:TestsFailed = 0
$Script:FailedNames = @()

function New-TestDir {
    $dir = Join-Path ([System.IO.Path]::GetTempPath()) ("winopt_test_" + [guid]::NewGuid().ToString('N'))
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

# ═════════════════════════════════════════════════════════════════════════════
# T01 - Creazione iniziale su file assente
# ═════════════════════════════════════════════════════════════════════════════
Invoke-Test "T01 - Initialize-WinOptState crea un nuovo state file quando assente" {
    $dir  = New-TestDir
    $path = Join-Path $dir "winopt.state.json"
    try {
        Assert-True (-not (Test-Path $path)) "il file non deve esistere prima del test"

        $r = Initialize-WinOptState -Path $path
        Assert-Equal 'Created' $r.Result "Result deve essere Created"
        Assert-True (Test-Path -LiteralPath $path) "il file deve esistere dopo Initialize"

        Assert-Equal 2 $r.State.SchemaVersion "SchemaVersion deve essere 2 (dal TASK 7: aggiunti ProfileConsistency/ProfileTransition)"
        Assert-True ([guid]::TryParse([string]$r.State.MachineId, [ref]([guid]::Empty))) "MachineId deve essere un GUID valido"
        Assert-True (-not [string]::IsNullOrWhiteSpace([string]$r.State.FirstRunTimestamp)) "FirstRunTimestamp deve essere valorizzato"

        $reread = Get-WinOptState -Path $path
        Assert-Equal 'Valid' $reread.Status "il file appena creato deve essere Valid se riletto"
        Assert-Equal $r.State.MachineId $reread.State.MachineId "MachineId deve sopravvivere al round-trip su disco"
    } finally {
        Remove-Item -LiteralPath $dir -Recurse -Force -ErrorAction SilentlyContinue
    }
}

# ═════════════════════════════════════════════════════════════════════════════
# T02 - Idempotenza: seconda Initialize non sovrascrive
# ═════════════════════════════════════════════════════════════════════════════
Invoke-Test "T02 - una seconda Initialize su file gia' valido non lo ricrea/modifica" {
    $dir  = New-TestDir
    $path = Join-Path $dir "winopt.state.json"
    try {
        $first  = Initialize-WinOptState -Path $path
        $firstMachineId = $first.State.MachineId
        $firstWriteTime = (Get-Item -LiteralPath $path).LastWriteTimeUtc

        Start-Sleep -Milliseconds 50

        $second = Initialize-WinOptState -Path $path
        Assert-Equal 'AlreadyExists' $second.Result "Result deve essere AlreadyExists"
        Assert-Equal $firstMachineId $second.State.MachineId "MachineId non deve cambiare tra due Initialize"

        $secondWriteTime = (Get-Item -LiteralPath $path).LastWriteTimeUtc
        Assert-Equal $firstWriteTime $secondWriteTime "il file non deve essere stato riscritto dalla seconda Initialize"
    } finally {
        Remove-Item -LiteralPath $dir -Recurse -Force -ErrorAction SilentlyContinue
    }
}

# ═════════════════════════════════════════════════════════════════════════════
# T03 - JSON corrotto: bloccato, non ricreato, non toccato
# ═════════════════════════════════════════════════════════════════════════════
Invoke-Test "T03 - JSON malformato viene rilevato e bloccato senza essere ricreato" {
    $dir  = New-TestDir
    $path = Join-Path $dir "winopt.state.json"
    try {
        $garbage = "{ questo non e' json valido !!! ["
        Set-Content -LiteralPath $path -Value $garbage -Encoding UTF8 -NoNewline

        $read = Get-WinOptState -Path $path
        Assert-Equal 'CorruptJson' $read.Status "Status deve essere CorruptJson"

        $init = Initialize-WinOptState -Path $path
        Assert-Equal 'BlockedExistingInvalid' $init.Result "Initialize deve bloccarsi, non ricreare"
        Assert-Equal 'CorruptJson' $init.DetectedStatus "DetectedStatus deve riportare CorruptJson"

        $contentAfter = Get-Content -LiteralPath $path -Raw
        Assert-Equal $garbage $contentAfter "il file corrotto non deve essere stato modificato da Initialize"
    } finally {
        Remove-Item -LiteralPath $dir -Recurse -Force -ErrorAction SilentlyContinue
    }
}

# ═════════════════════════════════════════════════════════════════════════════
# T04 - JSON valido ma schema incompleto (campo obbligatorio mancante)
# ═════════════════════════════════════════════════════════════════════════════
Invoke-Test "T04 - JSON valido ma con un campo obbligatorio mancante viene rilevato come CorruptSchema" {
    $dir  = New-TestDir
    $path = Join-Path $dir "winopt.state.json"
    try {
        $partial = @{
            SchemaVersion     = 1
            WinOptVersion     = "test"
            MachineId         = [guid]::NewGuid().ToString()
            FirstRunTimestamp = (Get-Date).ToUniversalTime().ToString('o')
            # 'Adoption' mancante di proposito
            CurrentProfile    = $null
            PreviousProfile   = $null
            AppliedModules    = @{}
            UIUXState         = @{}
            Findings          = @()
            PendingActions    = @()
            MaintenanceQueue  = $null
            RebootPending     = $null
            LastAudit         = $null
            ActionHistory     = @()
            DurationHistory   = @{}
        } | ConvertTo-Json -Depth 10
        Set-Content -LiteralPath $path -Value $partial -Encoding UTF8

        $read = Get-WinOptState -Path $path
        Assert-Equal 'CorruptSchema' $read.Status "Status deve essere CorruptSchema"
        Assert-True ($read.Errors -contains 'MISSING_FIELD:Adoption') "gli errori devono elencare il campo mancante"

        $init = Initialize-WinOptState -Path $path
        Assert-Equal 'BlockedExistingInvalid' $init.Result "Initialize deve bloccarsi anche su schema incompleto"
    } finally {
        Remove-Item -LiteralPath $dir -Recurse -Force -ErrorAction SilentlyContinue
    }
}

# ═════════════════════════════════════════════════════════════════════════════
# T05 - SchemaVersion non supportata (futura)
# ═════════════════════════════════════════════════════════════════════════════
Invoke-Test "T05 - SchemaVersion sconosciuta (troppo recente) viene bloccata, non interpretata a forza" {
    $dir  = New-TestDir
    $path = Join-Path $dir "winopt.state.json"
    try {
        $valid = New-WinOptStateObject
        $valid.SchemaVersion = 999
        Save-WinOptState -Path $path -StateObject $valid | Out-Null
        # Save-WinOptState valida PRIMA di scrivere: con SchemaVersion=999
        # dovrebbe RIFIUTARSI di scrivere. Verifichiamo esattamente questo,
        # non solo il comportamento di lettura.
        Assert-True (-not (Test-Path -LiteralPath $path)) "Save-WinOptState non deve scrivere un oggetto con SchemaVersion non supportata"
    } finally {
        Remove-Item -LiteralPath $dir -Recurse -Force -ErrorAction SilentlyContinue
    }
}

Invoke-Test "T05b - SchemaVersion futura scritta manualmente su disco viene rilevata in lettura come non supportata" {
    $dir  = New-TestDir
    $path = Join-Path $dir "winopt.state.json"
    try {
        $obj = New-WinOptStateObject
        $obj.SchemaVersion = 999
        $json = $obj | ConvertTo-Json -Depth 20
        # Scrittura diretta, bypassando Save-WinOptState (che rifiuterebbe),
        # per simulare un file scritto da una versione futura del Core.
        Set-Content -LiteralPath $path -Value $json -Encoding UTF8

        $read = Get-WinOptState -Path $path
        Assert-Equal 'UnsupportedSchemaVersion' $read.Status "Status deve essere UnsupportedSchemaVersion"

        $init = Initialize-WinOptState -Path $path
        Assert-Equal 'BlockedExistingInvalid' $init.Result "Initialize deve bloccarsi su SchemaVersion non supportata"
        Assert-Equal 'UnsupportedSchemaVersion' $init.DetectedStatus "DetectedStatus deve riportare UnsupportedSchemaVersion"
    } finally {
        Remove-Item -LiteralPath $dir -Recurse -Force -ErrorAction SilentlyContinue
    }
}

# ═════════════════════════════════════════════════════════════════════════════
# T06 - Save-WinOptState non scrive mai un oggetto invalido sopra uno valido
# ═════════════════════════════════════════════════════════════════════════════
Invoke-Test "T06 - Save-WinOptState rifiuta un oggetto invalido e non tocca lo stato valido esistente" {
    $dir  = New-TestDir
    $path = Join-Path $dir "winopt.state.json"
    try {
        $init = Initialize-WinOptState -Path $path
        Assert-Equal 'Created' $init.Result "precondizione: file valido creato"
        $before = Get-Content -LiteralPath $path -Raw

        $broken = New-WinOptStateObject
        $broken.PSObject.Properties.Remove('MachineId')  # rende l'oggetto invalido

        $save = Save-WinOptState -Path $path -StateObject $broken
        Assert-True (-not $save.Success) "Save deve fallire su oggetto invalido"
        Assert-True ($save.Errors -contains 'MISSING_FIELD:MachineId') "gli errori devono indicare il campo mancante"

        $after = Get-Content -LiteralPath $path -Raw
        Assert-Equal $before $after "il file su disco non deve essere cambiato da un Save fallito"
    } finally {
        Remove-Item -LiteralPath $dir -Recurse -Force -ErrorAction SilentlyContinue
    }
}

# ═════════════════════════════════════════════════════════════════════════════
# T07 - Nessun file temporaneo residuo dopo una scrittura riuscita
# ═════════════════════════════════════════════════════════════════════════════
Invoke-Test "T07 - dopo un Save riuscito non restano file .tmp nella cartella" {
    $dir  = New-TestDir
    $path = Join-Path $dir "winopt.state.json"
    try {
        Initialize-WinOptState -Path $path | Out-Null
        $tmpLeftovers = Get-ChildItem -LiteralPath $dir -Filter "*.tmp" -ErrorAction SilentlyContinue
        Assert-Equal 0 (@($tmpLeftovers).Count) "non devono restare file .tmp dopo una scrittura riuscita"
    } finally {
        Remove-Item -LiteralPath $dir -Recurse -Force -ErrorAction SilentlyContinue
    }
}

# ═════════════════════════════════════════════════════════════════════════════
# T08 - File .bak creato al secondo salvataggio (sostituzione atomica reale)
# ═════════════════════════════════════════════════════════════════════════════
Invoke-Test "T08 - un secondo Save su un file esistente produce un .bak con il contenuto precedente" {
    $dir  = New-TestDir
    $path = Join-Path $dir "winopt.state.json"
    $bak  = "$path.bak"
    try {
        $first = Initialize-WinOptState -Path $path
        $firstMachineId = $first.State.MachineId

        $second = New-WinOptStateObject -MachineId ([guid]::NewGuid().ToString())
        $save = Save-WinOptState -Path $path -StateObject $second
        Assert-True $save.Success "il secondo Save deve riuscire"

        Assert-True (Test-Path -LiteralPath $bak) "deve esistere un file .bak dopo il secondo Save"
        $bakContent = Get-Content -LiteralPath $bak -Raw | ConvertFrom-Json
        Assert-Equal $firstMachineId $bakContent.MachineId "il .bak deve contenere il contenuto PRECEDENTE, non quello nuovo"

        $currentContent = Get-Content -LiteralPath $path -Raw | ConvertFrom-Json
        Assert-Equal $second.MachineId $currentContent.MachineId "il file corrente deve contenere il valore nuovo"
    } finally {
        Remove-Item -LiteralPath $dir -Recurse -Force -ErrorAction SilentlyContinue
    }
}

# ═════════════════════════════════════════════════════════════════════════════
# T09 - Round-trip di array con esattamente un elemento (nota di compatibilita' 5.1)
# ═════════════════════════════════════════════════════════════════════════════
Invoke-Test "T09 - un array con un solo elemento (es. ActionHistory) sopravvive al round-trip su disco" {
    $dir  = New-TestDir
    $path = Join-Path $dir "winopt.state.json"
    try {
        $obj = New-WinOptStateObject
        $obj.ActionHistory = @(
            [PSCustomObject]@{ EventId = "1"; What = "test-singolo-elemento" }
        )
        $save = Save-WinOptState -Path $path -StateObject $obj
        Assert-True $save.Success "il Save con un array a un elemento deve riuscire"

        $reread = Get-WinOptState -Path $path
        Assert-Equal 'Valid' $reread.Status "il file riletto deve risultare Valid"
        Assert-True ($null -ne $reread.State.ActionHistory) "ActionHistory non deve essere null dopo il round-trip"

        $count = @($reread.State.ActionHistory).Count
        Assert-Equal 1 $count "ActionHistory deve contenere esattamente 1 elemento dopo il round-trip"
    } finally {
        Remove-Item -LiteralPath $dir -Recurse -Force -ErrorAction SilentlyContinue
    }
}

# ═════════════════════════════════════════════════════════════════════════════
# T10 - Array vuoti restano array vuoti (non null) dopo il round-trip
# ═════════════════════════════════════════════════════════════════════════════
Invoke-Test "T10 - Findings/PendingActions/ActionHistory vuoti restano non-null dopo il round-trip" {
    $dir  = New-TestDir
    $path = Join-Path $dir "winopt.state.json"
    try {
        Initialize-WinOptState -Path $path | Out-Null
        $reread = Get-WinOptState -Path $path
        Assert-Equal 'Valid' $reread.Status "il file appena creato deve essere Valid"
        Assert-True ($null -ne $reread.State.Findings) "Findings non deve essere null"
        Assert-True ($null -ne $reread.State.PendingActions) "PendingActions non deve essere null"
        Assert-True ($null -ne $reread.State.ActionHistory) "ActionHistory non deve essere null"
        Assert-Equal 0 (@($reread.State.Findings).Count) "Findings deve essere vuoto al FirstRun"
    } finally {
        Remove-Item -LiteralPath $dir -Recurse -Force -ErrorAction SilentlyContinue
    }
}

# ═════════════════════════════════════════════════════════════════════════════
# T11 - File presente ma vuoto (0 byte) trattato come corrotto, non come assente
# ═════════════════════════════════════════════════════════════════════════════
Invoke-Test "T11 - un file di stato vuoto (0 byte) e' trattato come corrotto, non come 'assente'" {
    $dir  = New-TestDir
    $path = Join-Path $dir "winopt.state.json"
    try {
        New-Item -ItemType File -Path $path -Force | Out-Null
        $read = Get-WinOptState -Path $path
        Assert-Equal 'CorruptJson' $read.Status "un file vuoto deve risultare CorruptJson, non Missing"

        $init = Initialize-WinOptState -Path $path
        Assert-Equal 'BlockedExistingInvalid' $init.Result "Initialize non deve trattare un file vuoto come 'da creare'"
    } finally {
        Remove-Item -LiteralPath $dir -Recurse -Force -ErrorAction SilentlyContinue
    }
}

# ═════════════════════════════════════════════════════════════════════════════
# T12 - Creazione automatica della cartella se assente
# ═════════════════════════════════════════════════════════════════════════════
Invoke-Test "T12 - Initialize crea anche la cartella padre se non esiste ancora" {
    $baseDir = New-TestDir
    $nestedDir = Join-Path $baseDir "State\Nested"
    $path = Join-Path $nestedDir "winopt.state.json"
    try {
        Assert-True (-not (Test-Path -LiteralPath $nestedDir)) "la cartella annidata non deve esistere prima del test"
        $init = Initialize-WinOptState -Path $path
        Assert-Equal 'Created' $init.Result "Result deve essere Created anche con cartella da creare"
        Assert-True (Test-Path -LiteralPath $path) "il file deve esistere dopo Initialize"
    } finally {
        Remove-Item -LiteralPath $baseDir -Recurse -Force -ErrorAction SilentlyContinue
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
