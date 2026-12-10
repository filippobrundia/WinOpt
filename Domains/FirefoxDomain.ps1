#Requires -Version 5.1
<#
  WinOpt Unificata - Domains\FirefoxDomain.ps1
  TASK 1.1-A - Firefox come dominio WinOpt dedicato, parallelo a Edge.

  Fonte normativa: Firefox_Smart_Tuned_v4.7 (pacchetto esterno fornito
  dall'utente) - policy/CSS/toolbar Smart riusati SENZA modifiche al
  contenuto (nessuna reinvenzione), integrati nel modello WinOpt:
  logging, History, async GUI gia' validata, nessun popup autonomo del
  vecchio pacchetto (niente MessageBox/finestre proprie, niente processi
  PowerShell separati lanciati alla cieca).

  ═══════════════════════════════════════════════════════════════════════
  PERCHE' QUESTO DOMINIO NON USA IL MODELLO PROPERTY-BY-PROPERTY
  (AdoptionStore/PolicyEngine/PlanExecutor, come Edge/OneDrive)
  ═══════════════════════════════════════════════════════════════════════

  Firefox Smart Tuned non modifica singole proprieta' discrete: sostituisce
  INTERAMENTE policies.json (copia file), applica un blocco CSS delimitato
  da marker dentro userChrome.css, e RICOSTRUISCE l'intero JSON
  'browser.uiCustomization.state' della toolbar - nessuna di queste tre
  operazioni e' naturalmente scomponibile in "singole proprieta' con un
  Reader/Writer uniforme" senza introdurre complessita' e rischio (es.
  disfare un JSON di layout costruito internamente da Firefox). Il
  pacchetto originale stesso adotta un modello "backup di file interi,
  apply/restore atomico" - questo dominio preserva FEDELMENTE quel
  principio, integrandolo nel resto del modello WinOpt.

  Le singole preferenze applicate dalla policy (Preferences.*) restano
  comunque ISPEZIONABILI singolarmente da Get-WouFirefoxStatus/
  Test-WouFirefoxVerify (stessa tecnica del pacchetto originale:
  confronto "atteso da policies.json applicato" vs "realmente presente"),
  cosi' un drift su una singola preferenza resta rilevabile anche se
  l'unita' di Apply/Revert resta il file intero.

  ═══════════════════════════════════════════════════════════════════════
  INSTALLAZIONE - un solo backend
  ═══════════════════════════════════════════════════════════════════════

  Se Firefox e' assente, questo dominio NON scarica/installa da
  download.mozilla.org (come faceva il pacchetto originale) - usa SEMPRE
  il SoftwareManager WinOpt gia' esistente (catalogo: Software.Firefox,
  WingetId Mozilla.Firefox) - mai un secondo installer indipendente.
  Invoke-WouFirefoxApply chiama direttamente Install-WouSoftwareItem
  quando Firefox e' assente, verifica REALMENTE l'installazione (mai un
  successo dichiarato solo perche' il backend lo segnala), poi prosegue
  con il resto della sequenza Apply - un solo gesto per l'utente.

  Esclusione deliberata: l'aggiornamento di Firefox via download diretto
  (presente nel pacchetto originale) NON e' stato migrato - violerebbe
  "un solo backend di installazione" (il SoftwareManager usa winget, non
  un download diretto da mozilla.org). Firefox si aggiorna nativamente da
  solo (background updater) - un comando WinOpt dedicato di aggiornamento
  software resta fuori scope per questo task.

  ═══════════════════════════════════════════════════════════════════════
  REVERSIBILITA'
  ═══════════════════════════════════════════════════════════════════════

  Come il pacchetto originale: backup di policies.json/user.js/prefs.js/
  userChrome.css PRIMA di ogni Apply, sotto lo State Root WinOpt (mai
  %ProgramData%, che era usato dal pacchetto originale ma non e' il
  posto giusto per lo stato di un dominio WinOpt). Il Revert ripristina
  ESATTAMENTE lo stato pre-Apply, incluso ELIMINARE un file che non
  esisteva prima dell'Apply (mai lasciare un file vuoto/fantasma). Se
  nessun backup esiste, Revert si rifiuta esplicitamente (mai un default
  generico spacciato per "stato precedente reale").

  ═══════════════════════════════════════════════════════════════════════
  OWNERSHIP - dominio isolato per costruzione
  ═══════════════════════════════════════════════════════════════════════

  Nessuna sovrapposizione possibile con altri domini: questo dominio non
  tocca MAI il registro, ne' i percorsi di Edge/Windows - solo
  %ProgramFiles%\Mozilla Firefox\distribution\policies.json e
  %APPDATA%\Mozilla\Firefox\Profiles\<profilo>\* (userChrome.css,
  prefs.js, user.js) - percorsi esclusivi di Firefox.

  ═══════════════════════════════════════════════════════════════════════
  CONTENUTO PRESERVATO DALLA FONTE (v4.7, verificato voce per voce)
  ═══════════════════════════════════════════════════════════════════════

  policies.json e managed-userChrome.css sono riusati COSI' COME SONO
  (nessuna modifica al contenuto): privacy equilibrata (Tracking
  Protection/Fingerprinting/Cryptomining ON, telemetria/studies OFF),
  home alleggerita (Nova/Widget OFF, ricerca centrale ON, Top Sites OFF
  [TASK 3.2.1: invertiti rispetto alla v4.7 originale, su richiesta
  esplicita dell'utente - homepage pulita con solo la ricerca],
  Stories/Pocket/meteo/sponsor OFF), GPC ON, PDF.js nativo, funzioni AI
  disponibili e sbloccate (GenerativeAI/AIControls, provider Gemini),
  sidebar moderna a destra, estensioni uBlock Origin + SponsorBlock +
  Video DownloadHelper [TASK 3.2.2: force-install aggiunto su richiesta
  esplicita dell'utente, che ne possiede gia' una licenza - era stata
  lasciata opzionale nella v4.7 originale]. Nessuna chiave
  della fonte risultava obsoleta alla verifica di questo task.
#>

Set-StrictMode -Version Latest

$Script:WOU_FIREFOX_DOMAIN_NAME = 'WinOpt.Firefox'
# BUG REALE TROVATO IN TEST: i marker devono corrispondere ESATTAMENTE a
# quelli presenti nel contenuto del file CSS sorgente (riusato senza
# modifiche) - marker diversi avrebbero impedito a Set-WouFirefoxManagedBlock
# di trovare e sostituire un blocco scritto da un Apply precedente,
# causando un accumulo di blocchi duplicati ad ogni Apply successivo.
$Script:WOU_FIREFOX_MANAGED_CSS_BEGIN = '/* ==== FIREFOX SMART TUNED BEGIN ==== */'
$Script:WOU_FIREFOX_MANAGED_CSS_END   = '/* ==== FIREFOX SMART TUNED END ==== */'


# ─────────────────────────────────────────────────────────────────────────────
# RILEVAMENTO INSTALLAZIONE / PROFILO - porting diretto dalla fonte
# (Common.ps1), stessa logica, mai reinventata.
# ─────────────────────────────────────────────────────────────────────────────

function Get-WouFirefoxInstall {
    <# Ritorna $null se Firefox non e' installato - mai un'eccezione. #>
    $roots = @("$env:ProgramFiles\Mozilla Firefox", "${env:ProgramFiles(x86)}\Mozilla Firefox") | Where-Object { $_ }
    foreach ($dir in $roots) {
        $exe = Join-Path $dir 'firefox.exe'
        if (Test-Path -LiteralPath $exe) {
            $item = Get-Item -LiteralPath $exe
            return [PSCustomObject]@{ Exe = $item.FullName; InstallDir = $dir; Version = $item.VersionInfo.ProductVersion }
        }
    }
    return $null
}


function Test-WouFirefoxProcessRunning {
    return [bool](Get-Process -Name 'firefox' -ErrorAction SilentlyContinue)
}


function Stop-WouFirefoxProcess {
    <#
      TASK 3.4.0 - Chiusura "educata" di Firefox (CloseMainWindow + attesa
      fino a 3s) con fallback a Stop-Process -Force solo se il processo
      resta bloccato. Evita il kill brusco che favorisce il banner nativo
      "Sembra che Firefox sia stato reinstallato" al riavvio successivo.
    #>
    param([int]$GracefulTimeoutMs = 3000)

    $procs = @(Get-Process -Name 'firefox' -ErrorAction SilentlyContinue)
    if ($procs.Count -eq 0) { return }

    foreach ($p in $procs) {
        try {
            if ($p.MainWindowHandle -ne [IntPtr]::Zero) {
                [void]$p.CloseMainWindow()
            }
        } catch { }
    }

    $elapsed = 0
    $stepMs = 250
    while ($elapsed -lt $GracefulTimeoutMs) {
        Start-Sleep -Milliseconds $stepMs
        $elapsed += $stepMs
        if (-not (Get-Process -Name 'firefox' -ErrorAction SilentlyContinue)) {
            return
        }
    }

    # Fallback: solo se Firefox non ha risposto alla chiusura ordinata
    Get-Process -Name 'firefox' -ErrorAction SilentlyContinue | Stop-Process -Force -ErrorAction SilentlyContinue
    Start-Sleep -Milliseconds 500
}


function Get-WouFirefoxProfiles {
    <# Legge profiles.ini - ritorna sempre un array (anche vuoto), mai $null. #>
    $ini = Join-Path $env:APPDATA 'Mozilla\Firefox\profiles.ini'
    if (-not (Test-Path -LiteralPath $ini)) { return @() }

    $sections = @()
    $cur = @{}
    foreach ($raw in Get-Content -LiteralPath $ini) {
        $line = $raw.Trim()
        if ($line -match '^\[(.+)\]$') {
            if ($cur.Count) { $sections += [PSCustomObject]$cur }
            $cur = @{ Section = $Matches[1] }
        } elseif ($line -match '^([^=]+)=(.*)$') {
            $cur[$Matches[1].Trim()] = $Matches[2].Trim()
        }
    }
    if ($cur.Count) { $sections += [PSCustomObject]$cur }

    $base = Split-Path -Path $ini -Parent
    $out = @()
    foreach ($s in ($sections | Where-Object { $_.Section -like 'Profile*' })) {
        if (@($s.PSObject.Properties.Name) -notcontains 'Path') { continue }
        $rel = if (@($s.PSObject.Properties.Name) -contains 'IsRelative') { [string]$s.IsRelative } else { '1' }
        $full = if ($rel -eq '1') { Join-Path $base ([string]$s.Path) } else { [string]$s.Path }
        if (Test-Path -LiteralPath $full) {
            $isDefault = $false
            if (@($s.PSObject.Properties.Name) -contains 'Default') { $isDefault = ([string]$s.Default -eq '1') }
            $out += [PSCustomObject]@{
                Name    = if (@($s.PSObject.Properties.Name) -contains 'Name') { [string]$s.Name } else { $s.Section }
                Path    = $full
                Default = $isDefault
            }
        }
    }
    return @($out)
}


function Get-WouFirefoxLockedProfile {
    $profiles = @(Get-WouFirefoxProfiles)
    foreach ($p in $profiles) {
        foreach ($lockName in @('parent.lock', '.parentlock')) {
            if (Test-Path -LiteralPath (Join-Path $p.Path $lockName)) { return $p }
        }
    }
    return $null
}


function Get-WouFirefoxPrimaryProfile {
    $profiles = @(Get-WouFirefoxProfiles)
    if ($profiles.Count -eq 0) { return $null }

    # Firefox registra il profilo REALE dell'installazione in
    # installs.ini - piu' affidabile di profiles.ini Default=1.
    $installsIni = Join-Path $env:APPDATA 'Mozilla\Firefox\installs.ini'
    if (Test-Path -LiteralPath $installsIni) {
        foreach ($line in Get-Content -LiteralPath $installsIni) {
            if ($line -match '^Default=(.+)$') {
                $relative = $Matches[1].Trim()
                $full = Join-Path (Join-Path $env:APPDATA 'Mozilla\Firefox') $relative
                $hit = @($profiles | Where-Object { $_.Path -eq $full })
                if ($hit.Count) { return $hit[0] }
            }
        }
    }

    $dr = @($profiles | Where-Object { $_.Name -eq 'default-release' })
    if ($dr.Count) { return $dr[0] }

    $d = @($profiles | Where-Object { $_.Default })
    if ($d.Count) { return $d[0] }

    $ranked = @($profiles | Sort-Object {
        $prefs = Join-Path $_.Path 'prefs.js'
        if (Test-Path -LiteralPath $prefs) { (Get-Item -LiteralPath $prefs).LastWriteTimeUtc } else { [datetime]::MinValue }
    } -Descending)
    if ($ranked.Count) { return $ranked[0] }
    return $null
}


function Get-WouFirefoxActualProfile {
    <#
      Stesso ordine di priorita' della fonte: 1) profilo bloccato (Firefox
      aperto - indicatore piu' affidabile); 2) profilo predefinito
      dell'installazione; 3) profilo modificato piu' di recente.
    #>
    $locked = Get-WouFirefoxLockedProfile
    if ($locked) { return $locked }
    $primary = Get-WouFirefoxPrimaryProfile
    if ($primary) { return $primary }
    $profiles = @(Get-WouFirefoxProfiles)
    if ($profiles.Count -eq 0) { return $null }
    $ranked = @($profiles | Sort-Object {
        $prefs = Join-Path $_.Path 'prefs.js'
        if (Test-Path -LiteralPath $prefs) { (Get-Item -LiteralPath $prefs).LastWriteTimeUtc } else { [datetime]::MinValue }
    } -Descending)
    return $ranked[0]
}


# ─────────────────────────────────────────────────────────────────────────────
# LETTURA/SCRITTURA prefs.js - porting diretto dalla fonte.
# ─────────────────────────────────────────────────────────────────────────────

function Get-WouFirefoxPrefString {
    param([string]$PrefsPath, [string]$PrefName)
    if (-not (Test-Path -LiteralPath $PrefsPath)) { return $null }
    $pattern = '^user_pref\("' + [regex]::Escape($PrefName) + '",\s*"(.*)"\);$'
    foreach ($line in Get-Content -LiteralPath $PrefsPath) {
        if ($line -match $pattern) { return [regex]::Unescape($Matches[1]) }
    }
    return $null
}


function Set-WouFirefoxPrefString {
    param([string]$PrefsPath, [string]$PrefName, [string]$Value)
    if (-not (Test-Path -LiteralPath $PrefsPath)) { New-Item -ItemType File -Path $PrefsPath -Force | Out-Null }
    $lines = @(Get-Content -LiteralPath $PrefsPath)
    $escaped = $Value.Replace('\', '\\').Replace('"', '\"')
    $newLine = 'user_pref("' + $PrefName + '", "' + $escaped + '");'
    $found = $false
    for ($i = 0; $i -lt $lines.Count; $i++) {
        if ($lines[$i] -match ('^user_pref\("' + [regex]::Escape($PrefName) + '",')) { $lines[$i] = $newLine; $found = $true }
    }
    if (-not $found) { $lines += $newLine }
    Set-Content -LiteralPath $PrefsPath -Value $lines -Encoding UTF8
}


function Get-WouFirefoxEffectivePref {
    <# prefs.js ha precedenza (e' lo stato scritto da Firefox stesso);
       user.js come fallback (preferenze forzate ad ogni avvio). #>
    param([string]$ProfilePath, [string]$Name)
    $pattern = '^user_pref\("' + [regex]::Escape($Name) + '",\s*(.+)\);$'
    foreach ($candidate in @((Join-Path $ProfilePath 'prefs.js'), (Join-Path $ProfilePath 'user.js'))) {
        if (-not (Test-Path -LiteralPath $candidate)) { continue }
        foreach ($line in Get-Content -LiteralPath $candidate) {
            if ($line.Trim() -match $pattern) {
                $v = $Matches[1].Trim()
                if ($v -eq 'true') { return $true }
                if ($v -eq 'false') { return $false }
                if ($v -match '^"(.*)"$') { return $Matches[1] }
                return $v
            }
        }
    }
    return $null
}


function Get-WouFirefoxAddonState {
    param([string]$ProfilePath)
    $ext = Join-Path $ProfilePath 'extensions.json'
    if (-not (Test-Path -LiteralPath $ext)) { return @() }
    try {
        $j = Get-Content -LiteralPath $ext -Raw | ConvertFrom-Json
        return @($j.addons | ForEach-Object { [PSCustomObject]@{ Id = $_.id; Name = $_.defaultLocale.name; Active = [bool]$_.active } })
    } catch {
        return @()
    }
}


# ─────────────────────────────────────────────────────────────────────────────
# BACKUP / RIPRISTINO - unita' atomica di Apply/Revert (file interi, non
# proprieta' singole) - stessa logica della fonte, sotto lo State Root
# WinOpt invece di %ProgramData%.
# ─────────────────────────────────────────────────────────────────────────────

function Get-WouFirefoxBackupFileMap {
    <# I 4 file gestiti da questo dominio - stessa lista della fonte. #>
    param($FirefoxInstall, $Profile)
    return @(
        [PSCustomObject]@{ Relative = 'SYSTEM\policies.json';       Path = (Join-Path $FirefoxInstall.InstallDir 'distribution\policies.json') }
        [PSCustomObject]@{ Relative = 'PROFILE\user.js';            Path = (Join-Path $Profile.Path 'user.js') }
        [PSCustomObject]@{ Relative = 'PROFILE\prefs.js';           Path = (Join-Path $Profile.Path 'prefs.js') }
        [PSCustomObject]@{ Relative = 'PROFILE\chrome\userChrome.css'; Path = (Join-Path $Profile.Path 'chrome\userChrome.css') }
    )
}


function Backup-WouFirefoxFile {
    param([string]$Path, [string]$BackupRoot, [string]$Relative)
    if (-not (Test-Path -LiteralPath $Path)) { return $false }
    $dst = Join-Path $BackupRoot $Relative
    New-Item -ItemType Directory -Path (Split-Path -Path $dst -Parent) -Force | Out-Null
    Copy-Item -LiteralPath $Path -Destination $dst -Force
    return $true
}


function Set-WouFirefoxManagedBlock {
    <# Sostituisce SOLO il blocco delimitato da marker, preservando ogni
       altra riga del file (mai un file "solo le nostre regole"). #>
    param([string]$Target, [string]$BlockContent, [string]$BeginMarker, [string]$EndMarker)
    $existing = if (Test-Path -LiteralPath $Target) { Get-Content -LiteralPath $Target -Raw } else { '' }
    $pattern = "(?ms)^\s*$([regex]::Escape($BeginMarker)).*?$([regex]::Escape($EndMarker))\s*(\r?\n)?"
    $existing = [regex]::Replace($existing, $pattern, '')
    New-Item -ItemType Directory -Path (Split-Path -Path $Target -Parent) -Force | Out-Null
    Set-Content -LiteralPath $Target -Value (($existing.TrimEnd() + "`r`n`r`n" + $BlockContent.Trim() + "`r`n").TrimStart()) -Encoding UTF8
}


function Set-WouFirefoxSmartToolbar {
    <# Ricostruisce 'browser.uiCustomization.state' con il set di pulsanti
       Smart, preservando i pulsanti di estensioni gia' presenti. #>
    param([string]$ProfilePath)
    $prefsPath = Join-Path $ProfilePath 'prefs.js'
    $raw = Get-WouFirefoxPrefString -PrefsPath $prefsPath -PrefName 'browser.uiCustomization.state'
    if (-not $raw) { return $false }
    try { $state = $raw | ConvertFrom-Json } catch { return $false }
    if (-not $state.placements) { return $false }

    $nav = @($state.placements.'nav-bar')
    $wanted = @('back-button', 'forward-button', 'stop-reload-button', 'home-button', 'urlbar-container', 'screenshot-button', 'downloads-button', 'sidebar-button', 'unified-extensions-button')
    $keep = @()
    foreach ($id in $nav) {
        if ($id -match 'browser-action$' -or $id -match 'action-button--') { $keep += $id }
    }
    $new = @()
    foreach ($id in ($wanted + $keep)) { if ($id -and $new -notcontains $id) { $new += $id } }
    $state.placements.'nav-bar' = $new

    $json = $state | ConvertTo-Json -Depth 12 -Compress
    Set-WouFirefoxPrefString -PrefsPath $prefsPath -PrefName 'browser.uiCustomization.state' -Value $json
    return $true
}


# ─────────────────────────────────────────────────────────────────────────────
# STATUS / VERIFY - stessa logica della fonte (FIREFOX_STATUS.ps1 ==
# FIREFOX_VERIFY.ps1 nella fonte originale): confronto "atteso dalla
# policy applicata" vs "realmente presente sul sistema". Ritorna dati
# strutturati - la GUI/CLI WinOpt li formatta, nessuna finestra propria.
# ─────────────────────────────────────────────────────────────────────────────

function New-WouFirefoxStatusRow {
    param([string]$Area, [string]$Item, [string]$State, [string]$Detail)
    return [PSCustomObject]@{ Area = $Area; Item = $Item; State = $State; Detail = $Detail }
}


function Get-WouFirefoxManagedPoliciesPath {
    <#
      Il policies.json GESTITO da WinOpt (la fonte, riusata senza
      modifiche) - risolto relativamente alla root del progetto, MAI
      hardcoded a un path assoluto del PC di sviluppo.
    #>
    param([Parameter(Mandatory = $true)][string]$WouRoot)
    return Join-Path $WouRoot 'Domains\FirefoxPolicy\policies.json'
}


function Get-WouFirefoxManagedCssPath {
    param([Parameter(Mandatory = $true)][string]$WouRoot)
    return Join-Path $WouRoot 'Domains\FirefoxPolicy\managed-userChrome.css'
}


function Get-WouFirefoxStatus {
    <#
      Ritorna un array di righe (Area/Item/State/Detail) - State e' uno
      tra 'OK'/'WARN'/'ERROR', mai un'eccezione non gestita: se Firefox
      non e' installato, una singola riga ERROR lo segnala, senza
      interrompere il chiamante.
    #>
    param([Parameter(Mandatory = $true)][string]$WouRoot)

    $rows = @()
    $ff = Get-WouFirefoxInstall
    if (-not $ff) {
        $rows += New-WouFirefoxStatusRow 'Sistema' 'Firefox' 'ERROR' 'Non installato'
        return @($rows)
    }
    $rows += New-WouFirefoxStatusRow 'Sistema' 'Firefox' 'OK' $ff.Version

    $profile = Get-WouFirefoxActualProfile
    if ($profile) {
        $rows += New-WouFirefoxStatusRow 'Profilo' 'Profilo attivo' 'OK' "$($profile.Name) | $($profile.Path)"
    } else {
        $rows += New-WouFirefoxStatusRow 'Profilo' 'Profilo attivo' 'ERROR' 'Non rilevato'
    }

    $policyPath = Join-Path $ff.InstallDir 'distribution\policies.json'
    $po = $null
    if (Test-Path -LiteralPath $policyPath) {
        try {
            $po = Get-Content -LiteralPath $policyPath -Raw | ConvertFrom-Json
            $rows += New-WouFirefoxStatusRow 'Policy' 'policies.json' 'OK' $policyPath
        } catch {
            $rows += New-WouFirefoxStatusRow 'Policy' 'policies.json' 'ERROR' 'JSON non valido'
        }
    } else {
        $rows += New-WouFirefoxStatusRow 'Policy' 'policies.json' 'WARN' 'Assente (Apply non ancora eseguito)'
    }

    if ($po) {
        $p = $po.policies
        foreach ($c in @(
            @{ A = 'Debloat'; I = 'Telemetria'; V = ($p.DisableTelemetry -eq $true) }
            @{ A = 'Debloat'; I = 'Firefox Studies'; V = ($p.DisableFirefoxStudies -eq $true) }
            @{ A = 'Home'; I = 'Top Sites sponsorizzati'; V = ($p.FirefoxHome.SponsoredTopSites -eq $false) }
            @{ A = 'Home'; I = 'Stories / Pocket'; V = (($p.FirefoxHome.Stories -eq $false) -and ($p.FirefoxHome.Pocket -eq $false)) }
            @{ A = 'Home'; I = 'Box di ricerca centrale'; V = ($p.FirefoxHome.Search -eq $true) }
            @{ A = 'Home'; I = 'Top Sites (riquadri siti)'; V = ($p.FirefoxHome.TopSites -eq $false) }
            @{ A = 'Privacy'; I = 'Tracking Protection'; V = ($p.EnableTrackingProtection.Value -eq $true) }
            @{ A = 'Privacy'; I = 'Fingerprinting'; V = ($p.EnableTrackingProtection.Fingerprinting -eq $true) }
            @{ A = 'AI'; I = 'Funzioni generative'; V = ($p.GenerativeAI.Enabled -eq $true) }
            @{ A = 'AI'; I = 'Chatbot sidebar'; V = ($p.GenerativeAI.Chatbot -eq $true) }
            @{ A = 'PDF'; I = 'Viewer PDF nativo'; V = ($p.PDFjs.Enabled -eq $true) }
        )) {
            $rows += New-WouFirefoxStatusRow $c.A $c.I ($(if ($c.V) { 'OK' } else { 'WARN' })) ($(if ($c.V) { 'ON' } else { 'OFF/non conforme' }))
        }

        $prefs = $p.Preferences
        $prefChecks = @(
            @{ A = 'Performance'; I = 'Unload tab sotto pressione RAM'; N = 'browser.tabs.unloadOnLowMemory'; Want = $true }
            @{ A = 'Privacy'; I = 'Global Privacy Control'; N = 'privacy.globalprivacycontrol.enabled'; Want = $true }
            @{ A = 'Home'; I = 'Widget nuova scheda'; N = 'browser.newtabpage.activity-stream.widgets.system.enabled'; Want = $false }
            @{ A = 'AI'; I = 'Provider chatbot'; N = 'browser.ml.chat.provider'; Want = 'https://gemini.google.com' }
            @{ A = 'Sidebar'; I = 'Posizione'; N = 'sidebar.position_start'; Want = $false }
            @{ A = 'Sidebar'; I = 'Sidebar moderna'; N = 'sidebar.revamp'; Want = $true }
            @{ A = 'Sicurezza'; I = 'JavaScript nei PDF'; N = 'pdfjs.enableScripting'; Want = $false }
            @{ A = 'Performance'; I = 'Timeout unload tab inattiva'; N = 'browser.tabs.min_inactive_duration_before_unload'; Want = 300000 }
            @{ A = 'Rete'; I = 'DNS prefetch'; N = 'network.dns.disablePrefetch'; Want = $true }
            @{ A = 'Home'; I = 'Discover Stream (feed notizie)'; N = 'browser.newtabpage.activity-stream.discoverystream.enabled'; Want = $false }
        )
        foreach ($c in $prefChecks) {
            $entry = if ($prefs -and (@($prefs.PSObject.Properties.Name) -contains $c.N)) { $prefs.PSObject.Properties[$c.N].Value } else { $null }
            $value = if ($entry) { $entry.Value } else { $null }
            $ok = ($value -eq $c.Want)
            $rows += New-WouFirefoxStatusRow $c.A $c.I ($(if ($ok) { 'OK' } else { 'WARN' })) ($(if ($null -ne $entry) { "$value" } else { 'policy assente' }))
        }
    }

    if ($profile) {
        $addons = @(Get-WouFirefoxAddonState -ProfilePath $profile.Path)
        foreach ($c in @(
            @{ Name = 'uBlock Origin'; Re = 'uBlock0@raymondhill\.net|uBlock Origin' }
            @{ Name = 'SponsorBlock'; Re = 'sponsorBlocker@ajay\.app|SponsorBlock' }
            @{ Name = 'Video DownloadHelper'; Re = '\{b9db16a4-6edc-47ec-a1f4-b86292ed211d\}|Video ?Download ?Helper' }
        )) {
            $hit = @($addons | Where-Object { (($_.Id + ' ' + $_.Name) -match $c.Re) -and $_.Active })
            $rows += New-WouFirefoxStatusRow 'Estensioni' $c.Name ($(if ($hit.Count) { 'OK' } else { 'WARN' })) ($(if ($hit.Count) { 'Attiva' } else { 'Non installata / non attiva' }))
        }
    }

    return @($rows)
}


function Test-WouFirefoxVerify {
    <#
      Nome "Verify" richiesto dal contratto Status/Apply/Revert/Verify di
      WinOpt - stessa identica logica di Get-WouFirefoxStatus (coerente
      con la fonte originale, dove FIREFOX_VERIFY.ps1 delega interamente
      a FIREFOX_STATUS.ps1: non esiste un controllo "verify" distinto da
      "status" in questo dominio). Restituisce inoltre un riepilogo
      Ok/Drift aggregato, utile per un esito booleano rapido.
    #>
    param([Parameter(Mandatory = $true)][string]$WouRoot)

    $rows = @(Get-WouFirefoxStatus -WouRoot $WouRoot)
    $errorCount = @($rows | Where-Object { $_.State -eq 'ERROR' }).Count
    $warnCount = @($rows | Where-Object { $_.State -eq 'WARN' }).Count
    $overall = if ($errorCount -gt 0) { 'Error' } elseif ($warnCount -gt 0) { 'Drift' } else { 'Ok' }
    return [PSCustomObject]@{ Overall = $overall; ErrorCount = $errorCount; WarnCount = $warnCount; Rows = $rows }
}


# ─────────────────────────────────────────────────────────────────────────────
# APPLY / REVERT
# ─────────────────────────────────────────────────────────────────────────────

function Invoke-WouFirefoxApply {
    <#
      Sequenza (stessa della fonte, integrata nel modello WinOpt):
      1) Firefox assente -> installa tramite SoftwareManager (unico
         backend, mai un secondo installer).
      2) Rileva il profilo reale (crea il primo se assente).
      3) Chiude Firefox (mai una scrittura concorrente con l'autosave).
      4) Backup dei 4 file gestiti sotto lo State Root WinOpt.
      5) Applica policies.json (copia file, contenuto della fonte, mai
         modificato), il blocco CSS gestito, la Toolbar Smart.
      Mai un MessageBox o un avvio automatico di Firefox: il risultato
      strutturato torna al chiamante GUI/CLI, che decide come mostrarlo.
    #>
    param(
        [Parameter(Mandatory = $true)][string]$WouRoot,
        [Parameter(Mandatory = $true)][string]$StateRoot
    )

    $ff = Get-WouFirefoxInstall
    if (-not $ff) {
        # TASK 1.1-A (fix dopo evidenza Windows reale): Firefox APPLY con
        # Firefox assente deve installarlo tramite il SoftwareManager
        # esistente, in UN SOLO gesto - mai un secondo installer, mai
        # fermarsi con un messaggio che rimanda l'utente a un altro
        # pulsante. Un solo backend di installazione (Domains\
        # SoftwareManager.ps1, gia' dot-sourced dal chiamante GUI/CLI
        # tramite RequiredScripts - dot-source difensivo qui SOLO se non
        # gia' disponibile, per restare testabile in isolamento).
        if (-not (Get-Command Install-WouSoftwareItem -ErrorAction SilentlyContinue)) {
            . (Join-Path $WouRoot 'Domains\SoftwareManager.ps1')
        }
        $catalogEntry = Get-WouSoftwareCatalogEntry -Id 'Software.Firefox'
        if (-not $catalogEntry) {
            return [PSCustomObject]@{ Phase = 'Install'; Result = 'NotInstalled'; Reason = "Firefox non e' nel catalogo Software - impossibile installarlo automaticamente."; Rows = @() }
        }
        $installResult = Install-WouSoftwareItem -CatalogEntry $catalogEntry
        if ($installResult.Outcome -notin @('Installed', 'AlreadyInstalled')) {
            return [PSCustomObject]@{ Phase = 'Install'; Result = 'InstallFailed'; Reason = "Installazione di Firefox non riuscita tramite Software (esito: $($installResult.Outcome))$(if ($installResult.ErrorMessage) { " - $($installResult.ErrorMessage)" })."; Rows = @() }
        }
        # Verifica REALE post-installazione - mai un successo dichiarato
        # solo perche' il backend ha ritornato Installed/AlreadyInstalled.
        $ff = Get-WouFirefoxInstall
        if (-not $ff) {
            return [PSCustomObject]@{ Phase = 'Install'; Result = 'InstallFailed'; Reason = "Il backend Software ha segnalato successo, ma Firefox risulta ancora assente alla riverifica."; Rows = @() }
        }
    }

    $profile = Get-WouFirefoxActualProfile
    if (-not $profile) {
        return [PSCustomObject]@{ Phase = 'Profile'; Result = 'NoProfile'; Reason = "Nessun profilo Firefox rilevato - avvia Firefox almeno una volta, poi riprova."; Rows = @() }
    }

    Stop-WouFirefoxProcess

    $backupRoot = Join-Path $StateRoot ('Firefox\Backups\{0}' -f (Get-Date -Format 'yyyyMMdd_HHmmss'))
    New-Item -ItemType Directory -Path $backupRoot -Force | Out-Null
    $fileMap = Get-WouFirefoxBackupFileMap -FirefoxInstall $ff -Profile $profile
    foreach ($f in $fileMap) { Backup-WouFirefoxFile -Path $f.Path -BackupRoot $backupRoot -Relative $f.Relative | Out-Null }

    $lastBackupFile = Join-Path $StateRoot 'Firefox\LastBackup.txt'
    $lastProfileFile = Join-Path $StateRoot 'Firefox\LastProfile.txt'
    New-Item -ItemType Directory -Path (Split-Path -Path $lastBackupFile -Parent) -Force | Out-Null
    Set-Content -LiteralPath $lastBackupFile -Value $backupRoot -Encoding UTF8
    Set-Content -LiteralPath $lastProfileFile -Value $profile.Path -Encoding UTF8

    $policySrc = Get-WouFirefoxManagedPoliciesPath -WouRoot $WouRoot
    $cssSrc = Get-WouFirefoxManagedCssPath -WouRoot $WouRoot
    if (-not (Test-Path -LiteralPath $policySrc)) { throw "File policy WinOpt Firefox mancante: $policySrc" }

    $dist = Join-Path $ff.InstallDir 'distribution'
    New-Item -ItemType Directory -Path $dist -Force | Out-Null
    Copy-Item -LiteralPath $policySrc -Destination (Join-Path $dist 'policies.json') -Force
    # Verifica esplicita che il file copiato sia JSON valido, mai un
    # "successo" dichiarato senza controllo reale.
    Get-Content -LiteralPath (Join-Path $dist 'policies.json') -Raw | ConvertFrom-Json | Out-Null

    if (Test-Path -LiteralPath $cssSrc) {
        $chrome = Join-Path $profile.Path 'chrome'
        $cssContent = Get-Content -LiteralPath $cssSrc -Raw
        Set-WouFirefoxManagedBlock -Target (Join-Path $chrome 'userChrome.css') -BlockContent $cssContent `
            -BeginMarker $Script:WOU_FIREFOX_MANAGED_CSS_BEGIN -EndMarker $Script:WOU_FIREFOX_MANAGED_CSS_END
    }

    $toolbarApplied = Set-WouFirefoxSmartToolbar -ProfilePath $profile.Path

    return [PSCustomObject]@{
        Phase        = 'Apply'
        Result       = 'Applied'
        Reason       = $null
        BackupRoot   = $backupRoot
        ProfilePath  = $profile.Path
        ToolbarApplied = $toolbarApplied
        Rows         = @()
    }
}


function Invoke-WouFirefoxRevert {
    <#
      Ripristina dall'ULTIMO backup registrato (stesso modello della
      fonte: un solo backup "corrente", non una cronologia di backup
      multipli - mai feature non richiesta). Se un file non esisteva nel
      backup (cioe' non esisteva prima dell'Apply), viene ELIMINATO, mai
      lasciato vuoto o fantasma.
    #>
    param([Parameter(Mandatory = $true)][string]$StateRoot)

    $lastBackupFile = Join-Path $StateRoot 'Firefox\LastBackup.txt'
    if (-not (Test-Path -LiteralPath $lastBackupFile)) {
        return [PSCustomObject]@{ Phase = 'Revert'; Result = 'NoBackup'; Reason = "Nessun backup disponibile - Apply non e' mai stato eseguito con successo su questo sistema. Nessuna modifica effettuata."; Rows = @() }
    }
    $backupRoot = (Get-Content -LiteralPath $lastBackupFile -Raw).Trim()
    if (-not (Test-Path -LiteralPath $backupRoot)) {
        return [PSCustomObject]@{ Phase = 'Revert'; Result = 'BackupMissing'; Reason = "Il backup registrato non e' piu' presente sul disco ($backupRoot). Nessuna modifica effettuata."; Rows = @() }
    }

    $ff = Get-WouFirefoxInstall
    if (-not $ff) {
        return [PSCustomObject]@{ Phase = 'Revert'; Result = 'NotInstalled'; Reason = "Firefox non e' installato - nulla da ripristinare."; Rows = @() }
    }

    $lastProfileFile = Join-Path $StateRoot 'Firefox\LastProfile.txt'
    $profilePath = if (Test-Path -LiteralPath $lastProfileFile) {
        (Get-Content -LiteralPath $lastProfileFile -Raw).Trim()
    } else {
        $p = Get-WouFirefoxPrimaryProfile
        if ($p) { $p.Path } else { $null }
    }
    if (-not $profilePath) {
        return [PSCustomObject]@{ Phase = 'Revert'; Result = 'NoProfile'; Reason = "Nessun profilo Firefox rilevato per il ripristino."; Rows = @() }
    }

    Stop-WouFirefoxProcess

    $pairs = @(
        @{ Relative = 'SYSTEM\policies.json'; Dst = (Join-Path $ff.InstallDir 'distribution\policies.json') }
        @{ Relative = 'PROFILE\user.js'; Dst = (Join-Path $profilePath 'user.js') }
        @{ Relative = 'PROFILE\prefs.js'; Dst = (Join-Path $profilePath 'prefs.js') }
        @{ Relative = 'PROFILE\chrome\userChrome.css'; Dst = (Join-Path $profilePath 'chrome\userChrome.css') }
    )
    foreach ($pair in $pairs) {
        $old = Join-Path $backupRoot $pair.Relative
        if (Test-Path -LiteralPath $old) {
            New-Item -ItemType Directory -Path (Split-Path -Path $pair.Dst -Parent) -Force | Out-Null
            Copy-Item -LiteralPath $old -Destination $pair.Dst -Force
        } else {
            Remove-Item -LiteralPath $pair.Dst -Force -ErrorAction SilentlyContinue
        }
    }

    return [PSCustomObject]@{ Phase = 'Revert'; Result = 'Reverted'; Reason = $null; BackupRoot = $backupRoot; ProfilePath = $profilePath; Rows = @() }
}
