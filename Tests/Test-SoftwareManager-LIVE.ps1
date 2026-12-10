#Requires -Version 5.1
<#
  WinOpt Unificata - Tests\Test-SoftwareManager-LIVE.ps1
  TASK 17 - Test manuale sul PC reale: mostra il catalogo completo con lo
  stato REALE rilevato, poi permette di scegliere UN SOLO pacchetto
  innocuo per un'installazione di prova reale.

  ═══════════════════════════════════════════════════════════════════════
  ATTENZIONE - QUESTO SCRIPT PUO' INSTALLARE UN SINGOLO PACCHETTO REALE
  ═══════════════════════════════════════════════════════════════════════
  NON installa nulla automaticamente. Mostra il catalogo e lo stato, poi
  chiede di scegliere un solo pacchetto (preferibilmente piccolo e non
  gia' installato), mostra il comando ESATTO prima di eseguirlo, chiede
  "SCRIVI LIVE", e solo allora installa - verificando il risultato dopo.

  Se il pacchetto scelto risulta gia' installato, il risultato
  "AlreadyInstalled" e' un esito VALIDO e ATTESO per questo test - non
  disinstallare nulla solo per poter provare un'installazione da zero.

  Non chiude alcun processo, non modifica repository winget, non scarica
  nulla al di fuori del meccanismo standard di winget install --id.
#>

Set-StrictMode -Version Latest
$ErrorActionPreference = 'Stop'

. (Join-Path $PSScriptRoot '..\Domains\SoftwareManager.ps1')

function Write-WouSectionHeader {
    param([string]$Text)
    Write-Host ""
    Write-Host ("=" * 74) -ForegroundColor DarkGray
    Write-Host $Text -ForegroundColor Yellow
    Write-Host ("=" * 74) -ForegroundColor DarkGray
}

function Test-WouIsElevated {
    try {
        $id = [Security.Principal.WindowsIdentity]::GetCurrent()
        $p  = New-Object Security.Principal.WindowsPrincipal($id)
        return $p.IsInRole([Security.Principal.WindowsBuiltInRole]::Administrator)
    } catch { return $false }
}

# ─────────────────────────────────────────────────────────────────────────────
Write-WouSectionHeader "WinOpt Unificata - Software Manager (TASK 17) - modalita' LIVE"

if (-not (Test-WouIsElevated)) {
    Write-Host "ATTENZIONE: non sei in una sessione elevata. La maggior parte delle voci del catalogo richiede privilegi di amministratore per l'installazione (winget install --scope machine implicito per molti pacchetti)." -ForegroundColor Yellow
    Write-Host "Puoi comunque continuare per esplorare il catalogo e lo stato; l'installazione potrebbe fallire senza elevazione." -ForegroundColor Yellow
}

if (-not (Test-WouWingetAvailable)) {
    Write-Host "winget non risulta disponibile su questo sistema (winget.exe non trovato)." -ForegroundColor Red
    Write-Host "Impossibile procedere con rilevamento/installazione." -ForegroundColor Red
    exit 1
}
Write-Host "winget rilevato come disponibile."

# ─────────────────────────────────────────────────────────────────────────────
Write-WouSectionHeader "CATALOGO COMPLETO CON STATO REALE"
Write-Host "(il rilevamento di ogni voce puo' richiedere qualche secondo - 'winget list --id ... --exact' per ciascuna)"
Write-Host ""

$catalogWithStatus = Get-WouSoftwareCatalogWithStatus
$i = 0
foreach ($entry in $catalogWithStatus) {
    $i++
    $badgeText = if ($entry.Badge) { " [$($entry.Badge)]" } else { "" }
    $statusColor = switch ($entry.Status) {
        'Installed'    { 'Green' }
        'NotInstalled' { 'DarkGray' }
        default        { 'Yellow' }
    }
    Write-Host ("{0,2}. {1,-32} {2,-14}{3,-24} {4}" -f $i, $entry.Name, "[$($entry.Category)]", $badgeText, $entry.Status) -ForegroundColor $statusColor
}

Write-WouSectionHeader "DEV STACK (Windows Features)"
foreach ($entry in (Get-WouDevStackCatalog)) {
    $status = Get-WouWindowsFeatureStatus -FeatureName $entry.WindowsFeature
    $statusColor = switch ($status) {
        'Enabled'  { 'Green' }
        'Disabled' { 'DarkGray' }
        default    { 'Yellow' }
    }
    Write-Host ("    {0,-40} {1}" -f $entry.Name, $status) -ForegroundColor $statusColor
}

Write-WouSectionHeader "PRESET CONSIGLIATO (badge Essential/Must Have)"
foreach ($p in (Get-WouSoftwareRecommendedPreset)) {
    Write-Host ("  - {0} [{1}]" -f $p.Name, $p.Badge)
}

# ─────────────────────────────────────────────────────────────────────────────
Write-WouSectionHeader "SCEGLI UN SOLO PACCHETTO PER IL TEST DI INSTALLAZIONE"
Write-Host "Questo script installa AL MASSIMO UN pacchetto, scelto da te ora."
Write-Host "Preferisci un pacchetto piccolo e NON gia' installato, se disponibile."
Write-Host "Se scegli un pacchetto gia' installato, il risultato AlreadyInstalled e' valido e accettabile - non verra' disinstallato nulla per forzare un test da zero."
Write-Host ""
Write-Host "Digita il numero del pacchetto (1-$($catalogWithStatus.Count)), oppure 'ESCI' per non installare nulla."
$choice = Read-Host "Scelta"

if ($choice -eq 'ESCI' -or [string]::IsNullOrWhiteSpace($choice)) {
    Write-Host "Nessuna installazione richiesta. Uscita." -ForegroundColor Yellow
    exit 0
}

$choiceIndex = 0
if (-not [int]::TryParse($choice, [ref]$choiceIndex) -or $choiceIndex -lt 1 -or $choiceIndex -gt $catalogWithStatus.Count) {
    Write-Host "Scelta non valida - nessuna installazione effettuata." -ForegroundColor Red
    exit 1
}
$selected = $catalogWithStatus[$choiceIndex - 1]

Write-WouSectionHeader "PACCHETTO SELEZIONATO"
Write-Host ("Nome:            {0}" -f $selected.Name)
Write-Host ("Categoria:       {0}" -f $selected.Category)
Write-Host ("WingetId:        {0}" -f $selected.WingetId)
Write-Host ("Stato attuale:   {0}" -f $selected.Status)
Write-Host ("Richiede admin:  {0}" -f $selected.RequiresAdmin)
Write-Host ("Richiede reboot: {0}" -f $selected.RequiresReboot)

if ($selected.Status -eq 'Installed') {
    Write-Host ""
    Write-Host "Questo pacchetto risulta GIA' installato. Procedendo, il risultato atteso e' 'AlreadyInstalled' - un esito valido per questo test (nessuna disinstallazione verra' eseguita)." -ForegroundColor Yellow
}

Write-WouSectionHeader "COMANDO CHE VERRA' ESEGUITO (mostrato prima di qualunque scrittura)"
$commandPreview = "winget.exe install --id $($selected.WingetId) --exact --silent --accept-package-agreements --accept-source-agreements --disable-interactivity"
Write-Host $commandPreview -ForegroundColor White
Write-Host ""
Write-Host "Se il pacchetto risulta gia' installato (vedi sopra), questo comando NON verra' eseguito - il check-then-act del Software Manager lo evita a monte."

Write-WouSectionHeader "CONFERMA RICHIESTA"
Write-Host "Digita esattamente SCRIVI LIVE per procedere con l'installazione di prova."
$confirmation = Read-Host "Conferma"
if ($confirmation -ne 'SCRIVI LIVE') {
    Write-Host "Conferma non ricevuta - nessuna installazione effettuata. Uscita." -ForegroundColor Yellow
    exit 0
}

Write-WouSectionHeader "INSTALLAZIONE IN CORSO"
$result = Install-WouSoftwareItem -CatalogEntry $selected

$outcomeColor = switch ($result.Outcome) {
    'Installed'        { 'Green' }
    'AlreadyInstalled' { 'DarkYellow' }
    'RebootRequired'   { 'Yellow' }
    default            { 'Red' }
}
Write-Host ("Outcome: {0}" -f $result.Outcome) -ForegroundColor $outcomeColor
if ($null -ne $result.ExitCode) { Write-Host ("ExitCode: {0}" -f $result.ExitCode) }
if ($result.ErrorMessage) { Write-Host ("ErrorMessage: {0}" -f $result.ErrorMessage) -ForegroundColor Red }

Write-WouSectionHeader "VERIFICA POST-INSTALLAZIONE"
$finalStatus = Get-WouWingetInstallStatus -WingetId $selected.WingetId
Write-Host ("Stato rilevato ora: {0}" -f $finalStatus)

Write-Host ""
if ($result.Outcome -in @('Installed', 'AlreadyInstalled')) {
    Write-Host "Test completato con esito valido." -ForegroundColor Green
} elseif ($result.Outcome -eq 'RebootRequired') {
    Write-Host "Installazione completata ma richiede un riavvio per essere pienamente attiva - nessun riavvio eseguito da questo script." -ForegroundColor Yellow
} else {
    Write-Host "Esito non ottimale - rivedi Reason/ErrorMessage sopra." -ForegroundColor Red
}
