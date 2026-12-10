#Requires -Version 5.1
<#
  WinOpt Unificata - Tests\Test-EdgeUIUXDomain-Sandbox.ps1
  TASK 16A - Validazione REALE delle funzioni APPLY/REVERT vere per Edge
  UIUX, reindirizzate su un file JSON temporaneo dedicato - MAI sul vero
  file Preferences di Edge (quello e' responsabilita' del LIVE), MAI
  un'assunzione su msedge realmente in esecuzione o meno.

  ═══════════════════════════════════════════════════════════════════════
  BUG REALI TROVATI IN TEST (Windows reale) - CORRETTI QUI
  ═══════════════════════════════════════════════════════════════════════
  T01 (precedente): asserisce Test-WouEdgeProcessRunning=$false in modo
  incondizionato - falso su qualunque macchina reale con Edge aperto (era
  aperto durante il test Windows). Fix: verifica solo che la funzione sia
  ben educata (bool, mai un'eccezione), MAI un valore specifico atteso.

  T02 (precedente): asserisce che il vero file Preferences dell'utente
  sia assente - falso su qualunque macchina dove Edge sia gia' stato
  usato (come nel test Windows). Fix: reindirizzato su un path temporaneo
  ESPLICITAMENTE controllato dal test (%TEMP%\WinOpt\EdgeUIUXSandbox\
  Default\Preferences, suggerito esplicitamente), mai sul vero file.

  T03 (precedente): APPLY/REVERT falliva perche' Edge era realmente
  aperto sulla macchina di test, e la scrittura (correttamente, per
  progetto) veniva rifiutata dal guardrail Tamper-safe di
  EdgeUIUXDomain.ps1 (EDGE_RUNNING) - il test non passava mai
  -AllowWithEdgeRunning. Fix: la sandbox opera su un file ISOLATO
  (mai il vero Preferences), quindi lo stato del vero processo Edge e'
  del tutto irrilevante per la sicurezza di questa scrittura - si passa
  -AllowWithEdgeRunning (un parametro GIA' esistente e validato del
  dominio, non un indebolimento del comportamento reale: il dominio vero,
  quando NON gli si passa questo parametro, continua a rifiutarsi
  correttamente di scrivere con Edge aperto - vedi Test-EdgeUIUXDomain.ps1
  T10/T10b, invariati, che continuano a validare esattamente questo
  comportamento sul vero meccanismo).
#>

Set-StrictMode -Version Latest
$ErrorActionPreference = 'Stop'

. (Join-Path $PSScriptRoot '..\Domains\EdgeUIUXDomain.ps1')

if ([string]::IsNullOrEmpty($env:LOCALAPPDATA)) {
    $env:LOCALAPPDATA = Join-Path ([System.IO.Path]::GetTempPath()) ("winopt_fake_localappdata_" + [guid]::NewGuid().ToString('N'))
}
if ([string]::IsNullOrEmpty($env:TEMP)) {
    # $env:TEMP e' specifica di Windows - su questo ambiente Linux e' vuota
    # per definizione (non e' un bug, e' un limite dell'ambiente di test).
    $env:TEMP = [System.IO.Path]::GetTempPath()
}

$Script:TestsRun    = 0
$Script:TestsPassed = 0
$Script:TestsFailed = 0
$Script:FailedNames = @()

# Path di sandbox ESPLICITAMENTE controllato, suggerito nella richiesta di
# fix - MAI il vero profilo Edge.
$Script:WOU_EDGEUIUX_SANDBOX_ROOT  = Join-Path $env:TEMP 'WinOpt\EdgeUIUXSandbox'
$Script:WOU_EDGEUIUX_SANDBOX_PREFS = Join-Path $Script:WOU_EDGEUIUX_SANDBOX_ROOT 'Default\Preferences'

function New-TestDir {
    $dir = Join-Path ([System.IO.Path]::GetTempPath()) ("winopt_edgeuiux_sbx_" + [guid]::NewGuid().ToString('N'))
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

function Reset-WouEdgeUIUXSandboxPrefs {
    # Rimuove l'INTERA radice del sandbox (non solo la sottocartella
    # "Default") - un residuo vuoto della sola cartella radice e' comunque
    # un residuo, da eliminare interamente ad ogni reset.
    if (Test-Path -LiteralPath $Script:WOU_EDGEUIUX_SANDBOX_ROOT) {
        Remove-Item -LiteralPath $Script:WOU_EDGEUIUX_SANDBOX_ROOT -Recurse -Force -ErrorAction SilentlyContinue
    }
}

function Invoke-Test {
    param([string]$Name, [scriptblock]$Body)
    $Script:TestsRun++
    Write-Host ("[TEST] {0}" -f $Name) -ForegroundColor Cyan
    try {
        # Ricarica SEMPRE il dominio reale all'inizio di ogni test -
        # garanzia di indipendenza fra test, indipendentemente da quale
        # override abbia lasciato il test precedente.
        . (Join-Path $PSScriptRoot '..\Domains\EdgeUIUXDomain.ps1')
        Reset-WouEdgeUIUXSandboxPrefs
        & $Body
        $Script:TestsPassed++
        Write-Host ("  PASS") -ForegroundColor Green
    } catch {
        $Script:TestsFailed++
        $Script:FailedNames += $Name
        Write-Host ("  FAIL: {0}" -f $_.Exception.Message) -ForegroundColor Red
    } finally {
        Reset-WouEdgeUIUXSandboxPrefs
    }
}

# ═════════════════════════════════════════════════════════════════════════════
# T01 - Test-WouEdgeProcessRunning: solo il CONTRATTO, mai un valore
# specifico (Edge potrebbe essere realmente aperto o chiuso - entrambi
# validi).
# ═════════════════════════════════════════════════════════════════════════════
Invoke-Test "T01 - Test-WouEdgeProcessRunning rispetta il contratto (bool, mai un'eccezione) indipendentemente dallo stato REALE di Edge" {
    $result = $null
    $threw = $false
    try { $result = Test-WouEdgeProcessRunning } catch { $threw = $true }
    Assert-True (-not $threw) "non deve mai lanciare un'eccezione, indipendentemente da cosa sia realmente in esecuzione"
    Assert-True ($result -is [bool]) "deve restituire sempre un booleano (True se Edge e' aperto, False se e' chiuso - entrambi esiti legittimi)"
    Write-Host ("  (stato reale rilevato su questa macchina: Edge in esecuzione = {0})" -f $result) -ForegroundColor DarkGray
}

# ═════════════════════════════════════════════════════════════════════════════
# T02 - Get-WouEdgePreferencesDocument su un path di sandbox ESPLICITO,
# mai sul vero profilo Edge dell'utente (che potrebbe gia' esistere).
# ═════════════════════════════════════════════════════════════════════════════
Invoke-Test "T02 - su un path di sandbox esplicito e sicuro: file assente -> oggetto vuoto, nessuna eccezione" {
    Set-Item -Path Function:Get-WouEdgePreferencesFilePath -Value ([scriptblock]::Create("'$($Script:WOU_EDGEUIUX_SANDBOX_PREFS)'"))

    Assert-True (-not (Test-Path -LiteralPath $Script:WOU_EDGEUIUX_SANDBOX_PREFS)) "precondizione: il path di sandbox deve essere assente (ripulito prima di ogni test)"

    $doc = Get-WouEdgePreferencesDocument
    $names = @($doc.PSObject.Properties | ForEach-Object { $_.Name })
    Assert-Equal 0 $names.Count "un file di sandbox assente deve produrre un documento vuoto, mai un errore"

    # Bonus: con il file presente, deve leggerlo correttamente (nessuna
    # assunzione sbagliata nell'altra direzione).
    $parentDir = Split-Path -Path $Script:WOU_EDGEUIUX_SANDBOX_PREFS -Parent
    New-Item -ItemType Directory -Path $parentDir -Force | Out-Null
    (@{ browser = @{ some_key = 'some_value' } } | ConvertTo-Json -Depth 5) | Out-File -LiteralPath $Script:WOU_EDGEUIUX_SANDBOX_PREFS -Encoding UTF8

    $doc2 = Get-WouEdgePreferencesDocument
    Assert-Equal 'some_value' $doc2.browser.some_key "con il file di sandbox presente, deve leggerlo correttamente"
}

# ═════════════════════════════════════════════════════════════════════════════
# T03 - APPLY/REVERT reali su file JSON di sandbox isolato, indipendenti
# dal vero profilo Edge e dallo stato reale di msedge (autorizzazione
# esplicita -AllowWithEdgeRunning, sicura perche' il file e' isolato).
# ═════════════════════════════════════════════════════════════════════════════
Invoke-Test "T03 - APPLY/REVERT reali completano un ciclo intero su un file JSON di sandbox isolato, indipendentemente dal vero profilo Edge o da msedge in esecuzione" {
    $dir = New-TestDir
    $statePath = Join-Path $dir "winopt.state.json"
    try {
        Set-Item -Path Function:Get-WouEdgePreferencesFilePath -Value ([scriptblock]::Create("'$($Script:WOU_EDGEUIUX_SANDBOX_PREFS)'"))
        Set-Item -Path Function:Get-WouEdgeUIUXRawTable -Value {
            return @(
                [PSCustomObject]@{ Name = 'EdgeUIUX.Test.TabGroups'; DotPath = 'browser.enable_tab_groups'; Value = $false }
            )
        }

        $parentDir = Split-Path -Path $Script:WOU_EDGEUIUX_SANDBOX_PREFS -Parent
        New-Item -ItemType Directory -Path $parentDir -Force | Out-Null
        $initial = [PSCustomObject]@{
            browser = [PSCustomObject]@{ some_unmanaged_key = 'must-survive'; enable_tab_groups = $true }
        }
        ($initial | ConvertTo-Json -Depth 10) | Out-File -LiteralPath $Script:WOU_EDGEUIUX_SANDBOX_PREFS -Encoding UTF8

        # -AllowWithEdgeRunning: sicuro qui perche' operiamo su un file
        # ISOLATO (mai il vero Preferences) - lo stato reale di msedge e'
        # del tutto irrilevante per questa scrittura. Il comportamento
        # REALE del dominio (rifiuto senza questo parametro) resta
        # validato invariato in Test-EdgeUIUXDomain.ps1 (T10/T10b).
        $applyResult = Invoke-WouEdgeUIUXApply -StatePath $statePath -AdoptionRoot $dir -AllowWithEdgeRunning
        Assert-Equal 'Applied' $applyResult.Result "APPLY reale deve riuscire, indipendentemente dallo stato reale di msedge"
        Assert-Equal 'Success' $applyResult.PlanOutcome "il piano reale deve riuscire interamente"

        $afterApply = Get-Content -LiteralPath $Script:WOU_EDGEUIUX_SANDBOX_PREFS -Raw | ConvertFrom-Json
        Assert-Equal $false $afterApply.browser.enable_tab_groups "il valore reale deve riflettere il preset"
        Assert-Equal 'must-survive' $afterApply.browser.some_unmanaged_key "la chiave non gestita deve sopravvivere all'APPLY reale"

        $revertResult = Invoke-WouEdgeUIUXRevert -StatePath $statePath -AdoptionRoot $dir -AllowWithEdgeRunning
        Assert-Equal 'Reverted' $revertResult.Result "REVERT reale deve riuscire"
        $afterRevert = Get-Content -LiteralPath $Script:WOU_EDGEUIUX_SANDBOX_PREFS -Raw | ConvertFrom-Json
        Assert-Equal $true $afterRevert.browser.enable_tab_groups "deve tornare al valore reale originale"
        Assert-Equal 'must-survive' $afterRevert.browser.some_unmanaged_key "la chiave non gestita deve sopravvivere anche al REVERT reale"
    } finally {
        Remove-Item -LiteralPath $dir -Recurse -Force -ErrorAction SilentlyContinue
    }
}

# ═════════════════════════════════════════════════════════════════════════════
# T04 - Conferma che le funzioni REALI del dominio sono ancora intatte
# dopo l'intera esecuzione di questo file.
# ═════════════════════════════════════════════════════════════════════════════
Invoke-Test "T04 - dopo tutti i test precedenti, le funzioni REALI del dominio (path e manifest) sono ancora quelle vere" {
    $realPath = Get-WouEdgePreferencesFilePath
    # Verifica indipendente dal separatore di percorso (\ su Windows, / su
    # Linux in questo ambiente di sviluppo - Join-Path normalizza in modo
    # diverso sulle due piattaforme, non e' un comportamento del dominio):
    # controlla i segmenti attesi singolarmente, non un pattern con
    # separatori letterali.
    $normalizedPath = $realPath -replace '[\\/]', '|'
    Assert-True ($normalizedPath -like '*Microsoft|Edge|User Data|Default|Preferences') "Get-WouEdgePreferencesFilePath deve essere ancora la funzione reale, mai un override residuo (path: $realPath)"

    $rows = Get-WouEdgeUIUXRawTable
    Assert-Equal 23 $rows.Count "il manifest reale deve avere ancora 23 proprieta', mai svuotato da un test precedente"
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
