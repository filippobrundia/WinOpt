#Requires -Version 5.1
<#
  WinOpt Unificata - Tests\Test-AdoptionStore.ps1
  Suite di test automatici per TASK 2 (AdoptionSnapshot per-dominio + marker/hash).

  Stesso harness minimale senza Pester usato in Test-StateStore.ps1 (TASK 1).

  Dominio fittizio di test: "99_TESTDOMAIN". Le sue "proprieta'" sono valori
  del tutto inventati (stringhe/numeri/booleani) - nessuna lettura reale di
  Windows avviene in nessun punto di questa suite.
#>

Set-StrictMode -Version Latest
$ErrorActionPreference = 'Stop'

. (Join-Path $PSScriptRoot '..\Core\AdoptionStore.ps1')

$Script:TestsRun    = 0
$Script:TestsPassed = 0
$Script:TestsFailed = 0
$Script:FailedNames = @()

function New-TestDir {
    $dir = Join-Path ([System.IO.Path]::GetTempPath()) ("winopt_adopt_test_" + [guid]::NewGuid().ToString('N'))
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

# Set di proprieta' fittizie del dominio di test - rappresenta l'intera
# superficie gestibile su TUTTI e tre i profili (I22), non un sottoinsieme:
# alcune proprieta' sono etichettate nel nome come "appartenenti" a un solo
# profilo ipotetico, proprio per dimostrare che la cattura non fa filtraggio.
function Get-FakeDomainFullPropertySurface {
    return @{
        'Common.SettingAlwaysManaged'        = 'ValueA'
        'PerformanceOnly.FakeService'        = 'Automatic'
        'AggressiveOnly.FakeRegistryTweak'   = 1
        'BalancedOnly.FakeFeatureFlag'       = $false
        'Common.NumericThreshold'            = 42
    }
}

$TestDomain = '99_TESTDOMAIN'

# ═════════════════════════════════════════════════════════════════════════════
# T01 - Prima cattura valida
# ═════════════════════════════════════════════════════════════════════════════
Invoke-Test "T01 - prima cattura produce backup+marker validi con hash corretto" {
    $dir  = New-TestDir
    try {
        $props = Get-FakeDomainFullPropertySurface
        $cap = Invoke-DomainAdoptionCapture -Root $dir -Domain $TestDomain -Properties $props

        Assert-Equal 'Captured' $cap.Result "Result deve essere Captured"
        Assert-Equal 'Valid' $cap.Snapshot.Status "la snapshot risultante deve essere Valid"

        $paths = Get-DomainAdoptionPaths -Root $dir -Domain $TestDomain
        Assert-True (Test-Path -LiteralPath $paths.BackupFile) "il file di backup deve esistere"
        Assert-True (Test-Path -LiteralPath $paths.MarkerFile) "il file marker deve esistere"

        $expectedHash = (Get-FileHash -LiteralPath $paths.BackupFile -Algorithm SHA256).Hash
        $marker = Get-Content -LiteralPath $paths.MarkerFile -Raw | ConvertFrom-Json
        Assert-Equal $expectedHash $marker.Sha256 "l'hash nel marker deve corrispondere all'hash reale del backup"
    } finally {
        Remove-Item -LiteralPath $dir -Recurse -Force -ErrorAction SilentlyContinue
    }
}

# ═════════════════════════════════════════════════════════════════════════════
# T02 - Seconda cattura non sovrascrive la prima
# ═════════════════════════════════════════════════════════════════════════════
Invoke-Test "T02 - una seconda cattura su snapshot gia' valida viene saltata, non sovrascritta" {
    $dir  = New-TestDir
    try {
        $props1 = Get-FakeDomainFullPropertySurface
        $cap1 = Invoke-DomainAdoptionCapture -Root $dir -Domain $TestDomain -Properties $props1
        Assert-Equal 'Captured' $cap1.Result "precondizione: prima cattura riuscita"

        $paths = Get-DomainAdoptionPaths -Root $dir -Domain $TestDomain
        $backupWriteTimeBefore = (Get-Item -LiteralPath $paths.BackupFile).LastWriteTimeUtc
        $hashBefore = (Get-FileHash -LiteralPath $paths.BackupFile -Algorithm SHA256).Hash

        Start-Sleep -Milliseconds 50

        # Proprieta' DIVERSE dalla prima cattura: se ci fosse un bug di
        # sovrascrittura, lo vedremmo riflesso nel contenuto del backup.
        $props2 = @{ 'Common.SettingAlwaysManaged' = 'VALORE_DIVERSO_SE_SOVRASCRITTO' }
        $cap2 = Invoke-DomainAdoptionCapture -Root $dir -Domain $TestDomain -Properties $props2

        Assert-Equal 'SkippedAlreadyValid' $cap2.Result "Result deve essere SkippedAlreadyValid"

        $backupWriteTimeAfter = (Get-Item -LiteralPath $paths.BackupFile).LastWriteTimeUtc
        $hashAfter = (Get-FileHash -LiteralPath $paths.BackupFile -Algorithm SHA256).Hash

        Assert-Equal $backupWriteTimeBefore $backupWriteTimeAfter "il file di backup non deve essere stato riscritto"
        Assert-Equal $hashBefore $hashAfter "l'hash del backup non deve essere cambiato"

        $reread = Test-DomainAdoptionSnapshot -Root $dir -Domain $TestDomain
        Assert-Equal 'ValueA' $reread.BackupDocument.Properties.'Common.SettingAlwaysManaged' "il contenuto deve restare quello della PRIMA cattura"
    } finally {
        Remove-Item -LiteralPath $dir -Recurse -Force -ErrorAction SilentlyContinue
    }
}

# ═════════════════════════════════════════════════════════════════════════════
# T03 - Backup incompleto (mai arrivato a destinazione) -> non valido, ma recuperabile
# ═════════════════════════════════════════════════════════════════════════════
Invoke-Test "T03 - un residuo di scrittura interrotta (solo .tmp, nessun backup finale) e' invalido e non blocca una cattura successiva" {
    $dir  = New-TestDir
    try {
        $paths = Get-DomainAdoptionPaths -Root $dir -Domain $TestDomain
        New-Item -ItemType Directory -Path $paths.DomainDir -Force | Out-Null

        # Simula un crash a meta' della scrittura atomica del backup: resta
        # solo un file .tmp orfano, il backup finale non e' mai atterrato.
        $orphanTmp = Join-Path $paths.DomainDir "adoption.snapshot.json.deadbeef.tmp"
        Set-Content -LiteralPath $orphanTmp -Value '{"partial": true' -Encoding UTF8 -NoNewline

        $status = Test-DomainAdoptionSnapshot -Root $dir -Domain $TestDomain
        Assert-Equal 'Invalid' $status.Status "senza backup finale ne' marker, la snapshot deve essere Invalid"
        Assert-Equal 'MARKER_MISSING' $status.Reason "in assenza totale di marker, il motivo riportato e' MARKER_MISSING"

        # Una cattura successiva deve riuscire senza essere ostacolata dal
        # file .tmp orfano lasciato dal tentativo interrotto.
        $props = Get-FakeDomainFullPropertySurface
        $cap = Invoke-DomainAdoptionCapture -Root $dir -Domain $TestDomain -Properties $props
        Assert-Equal 'Captured' $cap.Result "una nuova cattura deve riuscire nonostante il residuo .tmp orfano"

        $finalStatus = Test-DomainAdoptionSnapshot -Root $dir -Domain $TestDomain
        Assert-Equal 'Valid' $finalStatus.Status "dopo la cattura di recupero la snapshot deve essere Valid"
    } finally {
        Remove-Item -LiteralPath $dir -Recurse -Force -ErrorAction SilentlyContinue
    }
}

# ═════════════════════════════════════════════════════════════════════════════
# T04 - Backup alterato dopo la cattura -> hash mismatch
# ═════════════════════════════════════════════════════════════════════════════
Invoke-Test "T04 - alterare il backup dopo la cattura produce HASH_MISMATCH in validazione" {
    $dir  = New-TestDir
    try {
        $props = Get-FakeDomainFullPropertySurface
        $cap = Invoke-DomainAdoptionCapture -Root $dir -Domain $TestDomain -Properties $props
        Assert-Equal 'Captured' $cap.Result "precondizione: cattura iniziale riuscita"

        $paths = Get-DomainAdoptionPaths -Root $dir -Domain $TestDomain
        $content = Get-Content -LiteralPath $paths.BackupFile -Raw
        $tampered = $content -replace 'ValueA', 'ValueA_MANOMESSO'
        Set-Content -LiteralPath $paths.BackupFile -Value $tampered -Encoding UTF8 -NoNewline

        $status = Test-DomainAdoptionSnapshot -Root $dir -Domain $TestDomain
        Assert-Equal 'Invalid' $status.Status "un backup manomesso deve risultare Invalid"
        Assert-Equal 'HASH_MISMATCH' $status.Reason "il motivo deve essere HASH_MISMATCH"
        Assert-True ($status.Sha256Expected -ne $status.Sha256Actual) "l'hash atteso e quello reale devono differire"
    } finally {
        Remove-Item -LiteralPath $dir -Recurse -Force -ErrorAction SilentlyContinue
    }
}

# ═════════════════════════════════════════════════════════════════════════════
# T05 - Marker mancante (backup intatto) -> snapshot invalida comunque
# ═════════════════════════════════════════════════════════════════════════════
Invoke-Test "T05 - un backup perfettamente intatto ma senza marker resta Invalid (il marker e' l'unica fonte di verita')" {
    $dir  = New-TestDir
    try {
        $props = Get-FakeDomainFullPropertySurface
        $cap = Invoke-DomainAdoptionCapture -Root $dir -Domain $TestDomain -Properties $props
        Assert-Equal 'Captured' $cap.Result "precondizione: cattura iniziale riuscita"

        $paths = Get-DomainAdoptionPaths -Root $dir -Domain $TestDomain
        Assert-True (Test-Path -LiteralPath $paths.BackupFile) "precondizione: il backup esiste"

        Remove-Item -LiteralPath $paths.MarkerFile -Force

        $status = Test-DomainAdoptionSnapshot -Root $dir -Domain $TestDomain
        Assert-Equal 'Invalid' $status.Status "senza marker la snapshot deve risultare Invalid anche se il backup e' intatto"
        Assert-Equal 'MARKER_MISSING' $status.Reason "il motivo deve essere MARKER_MISSING"
    } finally {
        Remove-Item -LiteralPath $dir -Recurse -Force -ErrorAction SilentlyContinue
    }
}

# ═════════════════════════════════════════════════════════════════════════════
# T06 - Integrazione con lo State Store
# ═════════════════════════════════════════════════════════════════════════════
Invoke-Test "T06 - Register-WinOptDomainAdoption aggiorna correttamente Adoption.Modules nello State Store" {
    $dir  = New-TestDir
    $statePath = Join-Path $dir "winopt.state.json"
    $adoptionRoot = Join-Path $dir "Adoption"
    try {
        $props = Get-FakeDomainFullPropertySurface
        $reg = Register-WinOptDomainAdoption -StatePath $statePath -AdoptionRoot $adoptionRoot `
                   -Domain $TestDomain -Properties $props -CaptureMethod 'DirectCapture' -UserDeclaredFresh $true

        Assert-Equal 'Captured' $reg.Result "Result deve essere Captured alla prima registrazione"

        $stateRead = Get-WinOptState -Path $statePath
        Assert-Equal 'Valid' $stateRead.Status "lo state file deve restare Valid dopo l'integrazione"

        $modules = @($stateRead.State.Adoption.Modules.PSObject.Properties.Name)
        Assert-True ($modules -contains $TestDomain) "Adoption.Modules deve contenere il dominio registrato"

        $entry = $stateRead.State.Adoption.Modules.$TestDomain
        Assert-Equal $true $entry.Valid "l'entry deve avere Valid=true"
        Assert-Equal 'DirectCapture' $entry.CaptureMethod "CaptureMethod deve essere quello passato"
        Assert-Equal $true $entry.UserDeclaredFresh "UserDeclaredFresh deve essere quello passato"

        $diskStatus = Test-DomainAdoptionSnapshot -Root $adoptionRoot -Domain $TestDomain
        Assert-Equal $diskStatus.Marker.Sha256 $entry.Sha256 "lo Sha256 nello state deve corrispondere a quello reale su disco"

        # Seconda chiamata: deve risultare AlreadyAdopted, non una nuova cattura.
        $reg2 = Register-WinOptDomainAdoption -StatePath $statePath -AdoptionRoot $adoptionRoot `
                    -Domain $TestDomain -Properties $props
        Assert-Equal 'AlreadyAdopted' $reg2.Result "una seconda registrazione deve risultare AlreadyAdopted"
    } finally {
        Remove-Item -LiteralPath $dir -Recurse -Force -ErrorAction SilentlyContinue
    }
}

# ═════════════════════════════════════════════════════════════════════════════
# T07 - Cattura dell'intera superficie di proprieta', non solo del "profilo attivo"
# ═════════════════════════════════════════════════════════════════════════════
Invoke-Test "T07 - vengono catturate tutte le proprieta' fornite, incluse quelle di profili diversi da quello ipoteticamente attivo (I22)" {
    $dir  = New-TestDir
    try {
        $fullSurface = Get-FakeDomainFullPropertySurface
        Assert-Equal 5 $fullSurface.Count "precondizione: il set fittizio ha 5 proprieta' distinte"

        $cap = Invoke-DomainAdoptionCapture -Root $dir -Domain $TestDomain -Properties $fullSurface
        Assert-Equal 'Captured' $cap.Result "la cattura deve riuscire"

        $backupDoc = $cap.Snapshot.BackupDocument
        Assert-Equal 5 $backupDoc.PropertyCount "PropertyCount deve riflettere TUTTE le proprieta' fornite"

        $capturedNames = @($backupDoc.Properties.PSObject.Properties.Name)
        foreach ($name in $fullSurface.Keys) {
            Assert-True ($capturedNames -contains $name) "la proprieta' '$name' (di un profilo non necessariamente attivo) deve essere presente nella cattura"
        }

        # Verifica puntuale che una proprieta' "di un solo profilo ipotetico"
        # sia presente con il suo valore esatto, non solo "elencata".
        Assert-Equal 1 $backupDoc.Properties.'AggressiveOnly.FakeRegistryTweak' "il valore di una proprieta' non 'attiva' deve comunque essere quello reale catturato"
    } finally {
        Remove-Item -LiteralPath $dir -Recurse -Force -ErrorAction SilentlyContinue
    }
}

# ═════════════════════════════════════════════════════════════════════════════
# Test aggiuntivi (oltre ai 7 richiesti, stesso standard del TASK 1)
# ═════════════════════════════════════════════════════════════════════════════

Invoke-Test "T08 - marker con JSON corrotto viene distinto da marker assente (MARKER_CORRUPT)" {
    $dir  = New-TestDir
    try {
        $props = Get-FakeDomainFullPropertySurface
        Invoke-DomainAdoptionCapture -Root $dir -Domain $TestDomain -Properties $props | Out-Null

        $paths = Get-DomainAdoptionPaths -Root $dir -Domain $TestDomain
        Set-Content -LiteralPath $paths.MarkerFile -Value "{ non e' json ][" -Encoding UTF8 -NoNewline

        $status = Test-DomainAdoptionSnapshot -Root $dir -Domain $TestDomain
        Assert-Equal 'Invalid' $status.Status "un marker corrotto deve risultare Invalid"
        Assert-Equal 'MARKER_CORRUPT' $status.Reason "il motivo deve essere MARKER_CORRUPT, distinto da MARKER_MISSING"
    } finally {
        Remove-Item -LiteralPath $dir -Recurse -Force -ErrorAction SilentlyContinue
    }
}

Invoke-Test "T09 - un dominio con snapshot Invalid puo' essere ricatturato (solo Valid e' protetto)" {
    $dir  = New-TestDir
    try {
        $props = Get-FakeDomainFullPropertySurface
        Invoke-DomainAdoptionCapture -Root $dir -Domain $TestDomain -Properties $props | Out-Null

        $paths = Get-DomainAdoptionPaths -Root $dir -Domain $TestDomain
        Remove-Item -LiteralPath $paths.MarkerFile -Force   # rende la snapshot Invalid (T05)

        $newProps = @{ 'Common.SettingAlwaysManaged' = 'VALORE_DELLA_RICATTURA' }
        $cap2 = Invoke-DomainAdoptionCapture -Root $dir -Domain $TestDomain -Properties $newProps
        Assert-Equal 'Captured' $cap2.Result "una snapshot Invalid (marker mancante) deve poter essere ricatturata"

        $final = Test-DomainAdoptionSnapshot -Root $dir -Domain $TestDomain
        Assert-Equal 'Valid' $final.Status "dopo la ricattura la snapshot deve essere Valid"
        Assert-Equal 'VALORE_DELLA_RICATTURA' $final.BackupDocument.Properties.'Common.SettingAlwaysManaged' "il contenuto deve riflettere la nuova cattura"
    } finally {
        Remove-Item -LiteralPath $dir -Recurse -Force -ErrorAction SilentlyContinue
    }
}

Invoke-Test "T10 - due domini distinti nello stesso Root/State non interferiscono tra loro" {
    $dir  = New-TestDir
    $statePath = Join-Path $dir "winopt.state.json"
    $adoptionRoot = Join-Path $dir "Adoption"
    try {
        $propsA = @{ 'X' = 'DomainA-Value' }
        $propsB = @{ 'X' = 'DomainB-Value' }

        $regA = Register-WinOptDomainAdoption -StatePath $statePath -AdoptionRoot $adoptionRoot -Domain 'DOMAIN_A' -Properties $propsA
        $regB = Register-WinOptDomainAdoption -StatePath $statePath -AdoptionRoot $adoptionRoot -Domain 'DOMAIN_B' -Properties $propsB

        Assert-Equal 'Captured' $regA.Result "DOMAIN_A deve essere catturato"
        Assert-Equal 'Captured' $regB.Result "DOMAIN_B deve essere catturato"

        $stateRead = Get-WinOptState -Path $statePath
        $modules = @($stateRead.State.Adoption.Modules.PSObject.Properties.Name)
        Assert-True ($modules -contains 'DOMAIN_A') "lo state deve contenere DOMAIN_A"
        Assert-True ($modules -contains 'DOMAIN_B') "lo state deve contenere DOMAIN_B"

        $statusA = Test-DomainAdoptionSnapshot -Root $adoptionRoot -Domain 'DOMAIN_A'
        $statusB = Test-DomainAdoptionSnapshot -Root $adoptionRoot -Domain 'DOMAIN_B'
        Assert-Equal 'DomainA-Value' $statusA.BackupDocument.Properties.X "il contenuto di DOMAIN_A non deve mescolarsi con DOMAIN_B"
        Assert-Equal 'DomainB-Value' $statusB.BackupDocument.Properties.X "il contenuto di DOMAIN_B non deve mescolarsi con DOMAIN_A"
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
