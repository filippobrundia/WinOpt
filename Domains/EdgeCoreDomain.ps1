#Requires -Version 5.1
<#
  WinOpt Unificata - Domains\EdgeCoreDomain.ps1
  TASK 15 - Microsoft Edge Core Domain reale

  Fonte normativa: WinOpt v20.15 e WinOpt 2.5.8 \Modules\03_EDGE\APPLY.ps1
  (sezione registro HKLM:\SOFTWARE\Policies\Microsoft\Edge - VERIFICATA
  quasi identica fra le due suite, unica differenza reale:
  HardwareAccelerationModeEnabled, presente solo in v20, e
  SleepingTabsEnabled reso condizionale in v20 mediante un override di
  CONFIG MACCHINA-SPECIFICO, non un default generico - vedi sotto).

  QUESTO FILE NON E' CORE. Dot-sorge WindowsBaselineDomain.ps1 e riusa
  DIRETTAMENTE New-WouRegistryDomainAccessors (TASK 9) senza alcuna
  logica di lettura/scrittura propria per le singole proprieta' - tutte
  e 17 sono semplici DWORD di registro sotto un'unica chiave HKLM, lo
  stesso caso d'uso gia' coperto dalla fabbrica generica. L'unica
  aggiunta di questo file e' un gate "Edge e' installato?" (vedi sotto),
  composto SOPRA la fabbrica generica, non duplicato al suo interno.


  ═══════════════════════════════════════════════════════════════════════
  DECISIONE: SleepingTabsEnabled = Managed(1) in TUTTI i profili, non 0
  ═══════════════════════════════════════════════════════════════════════

  v20.15 applica SleepingTabsEnabled=0 su questa specifica macchina, ma il
  proprio codice sorgente lo dichiara esplicitamente: "TARATURA HARDWARE
  (questa macchina, non un default generico) ... Desktop 64GB RAM:
  SleepingTabsEnabled = 0 ... Su un PC con poca RAM tornerebbe utile:
  rimettere a 1 in quel caso" - e il valore e' letto da
  Get-Feature $cfg "Features.Edge.SleepingTabsEnabled" $true, cioe' con
  DEFAULT PARAMETRICO true(1) quando non sovrascritto da un config
  specifico. Il valore "0" osservato in v20.15 e' quindi un override per
  QUELLA macchina, non la policy generica del profilo PERFORMANCE - la
  fonte stessa lo etichetta come non generalizzabile. Migrato quindi come
  1 (default reale, coincide anche con 2.5.8) in tutti e 3 i profili,
  fedele alla decisione di default effettiva, non alla taratura di una
  singola macchina.


  ═══════════════════════════════════════════════════════════════════════
  DECISIONE: HardwareAccelerationModeEnabled solo in PERFORMANCE
  ═══════════════════════════════════════════════════════════════════════

  Presente SOLO in v20.15 (258 non ha questa riga affatto). Applicato in
  modo incondizionato nel codice (non dietro un Get-Feature), quindi -a
  differenza di SleepingTabs- E' una vera decisione del profilo
  PERFORMANCE, non una taratura macchina-specifica nascosta in config.
  Managed solo in PERFORMANCE, Unmanaged in BALANCED/AGGRESSIVE - stesso
  principio gia' applicato a Copilot.RemoveAppUser nel TASK 10 (proprieta'
  presente in una sola fonte, migrata solo nel profilo che la contiene).


  ═══════════════════════════════════════════════════════════════════════
  ESCLUSIONI - UIUX (TASK 16, non questo TASK)
  ═══════════════════════════════════════════════════════════════════════

  ShowHomeButton, HomepageIsNewTabPage, HomepageLocation (pagina iniziale);
  FavoritesBarEnabled (preferiti); UserFeedbackAllowed
  (feedback) - tutte esplicitamente elencate come UIUX nel TASK 15,
  presenti nella fonte ma NON migrate qui. L'INTERA sezione "Preferences
  JSON" della fonte (APPLY.ps1 coda + APPLY_USER.ps1 per intero: toolbar,
  tab groups, split screen, VPN, Drop, cronologia/app/download/web capture,
  collections) e' UIUX per costruzione - corrisponde quasi verbatim alla
  lista di esclusione del TASK 15, confermando che l'intera Preferences
  JSON appartiene al TASK 16, nessuna eccezione Core al suo interno.


  ═══════════════════════════════════════════════════════════════════════
  ESCLUSIONI - non Core, non UIUX, deliberatamente fuori scope
  ═══════════════════════════════════════════════════════════════════════

  ExtensionInstallForcelist (installazione forzata di uBlock Origin): non
  e' una policy di comportamento/privacy/performance ma un provisioning di
  un'estensione specifica di terze parti - una scelta di prodotto distinta
  che merita una decisione dedicata, non una migrazione automatica dentro
  "Edge Core". Esclusa, non dimenticata.

  Chiavi legacy che la fonte stessa rimuove attivamente perche' obsolete
  su Edge corrente (commento originale: "non esiste in Edge 145"):
  EdgeCopilotEnabled, EdgeFollowEnabled, MetricsReportingEnabled,
  NewTabPageLocation (quest'ultima anche esplicitamente in conflitto con
  HomepageLocation, gia' UIUX). Non migrate: non richiedono nemmeno una
  pulizia attiva in questo Core, dato che questo dominio non le ha mai
  scritte.


  ═══════════════════════════════════════════════════════════════════════
  PERCHE' QUESTO DOMINIO NON CHIUDE MAI Edge.exe
  ═══════════════════════════════════════════════════════════════════════

  La fonte chiude msedge.exe prima di scrivere - ma lo fa perche' scrive
  ANCHE la Preferences JSON (un file che un'istanza di Edge in esecuzione
  potrebbe sovrascrivere concorrentemente). Questo dominio scrive
  ESCLUSIVAMENTE policy di registro HKLM (Group Policy-equivalent):
  scrivibili in modo sicuro con Edge aperto, senza alcun conflitto di
  concorrenza - il registro non viene mai riscritto da un'istanza Edge in
  esecuzione. Chiudere Edge qui non sarebbe fedele replica della fonte, ma
  un'interruzione inutile del lavoro dell'utente, in diretto contrasto con
  "non chiude Edge forzatamente salvo reale necessita'" (TASK 15).


  ═══════════════════════════════════════════════════════════════════════
  EFFETTO: scritto/verificato subito, pienamente attivo al riavvio di Edge
  ═══════════════════════════════════════════════════════════════════════

  Le policy Chromium vengono lette a ogni avvio del browser (e in parte
  ricontrollate periodicamente durante l'esecuzione). Verify rilegge il
  valore di registro subito dopo la scrittura e conferma correttamente
  "Applied" nel senso proprio del Core (scritto e riconfermato) - l'EFFETTO
  PRATICO completo su una sessione Edge gia' aperta richiede pero' un
  riavvio del browser (non dell'intero sistema). Il LIVE script lo segnala
  esplicitamente dopo ogni Apply riuscito.
#>

Set-StrictMode -Version Latest

. (Join-Path $PSScriptRoot 'WindowsBaselineDomain.ps1')

$Script:WOU_EDGE_DOMAIN_NAME = 'WinOpt.EdgeCore'
$Script:WOU_EDGE_PROFILES    = @('PERFORMANCE', 'BALANCED', 'AGGRESSIVE')


function Test-WouEdgeInstalled {
    <# Verifica affidabile e nativa: la registrazione standard di Windows
       "App Paths" per l'eseguibile, indipendente dal percorso di
       installazione reale (Program Files vs Program Files (x86) vs
       percorso per-utente). #>
    $appPathsKey = 'HKLM:\SOFTWARE\Microsoft\Windows\CurrentVersion\App Paths\msedge.exe'
    return (Test-Path -LiteralPath $appPathsKey)
}


# ─────────────────────────────────────────────────────────────────────────────
# uBlock Origin Lite - force-install (TASK 3.1.1 delta)
#
# Verificato con la massima certezza possibile prima di implementare: il
# repository GitHub ufficiale del progetto (uBlockOrigin/uBOL-home,
# organizzazione stessa, non una fonte di terze parti) linka direttamente
# l'estensione per Microsoft Edge con questo ID, esplicitamente basata
# sulla MV3 API - "uBO Lite (uBOL) is an efficient content blocker based
# on the MV3 API." La transizione MV2->MV3 di Edge (in corso al momento
# dello sviluppo) NON riguarda questa estensione, che e' MV3 nativamente.
#
# ExtensionInstallForcelist e' una chiave REGISTRO MULTI-VALORE (non un
# singolo DWORD/String come le altre 17 proprieta' di questo file) -
# ogni voce forzata vive sotto un nome numerico proprio (1, 2, 3, ...),
# valore REG_SZ "extensionId" o "extensionId;updateUrl" (Microsoft Learn,
# ExtensionInstallForcelist policy). Senza update URL esplicito, Edge usa
# di default l'update URL del Microsoft Edge Add-ons Store - motivo per
# cui WinOpt scrive solo l'ID, mai un update URL inventato.
#
# Per questo motivo NON puo' passare per la fabbrica generica
# New-WouRegistryDomainAccessors (pensata per un valore per proprieta') -
# accessor dedicati che leggono/scrivono SOLO la voce WinOpt, mai le
# altre gia' presenti (che potrebbero essere policy aziendali o di altri
# strumenti - preservate sempre integralmente).
$Script:WOU_UBLOCK_EDGE_EXTENSION_ID = 'cimighlppcgcoapaliogpjjdehbnofhn'
$Script:WOU_EDGE_FORCELIST_PATH = 'HKLM:\SOFTWARE\Policies\Microsoft\Edge\ExtensionInstallForcelist'


function Get-WouEdgeForcelistEntriesRaw {
    <# { Status='Found'|'NotFound'|'ReadError'; Entries=@{ '1'='id1'; '2'='id2;url' } } #>
    if (-not (Test-Path -LiteralPath $Script:WOU_EDGE_FORCELIST_PATH)) {
        return [PSCustomObject]@{ Status = 'NotFound'; Entries = @{}; ErrorMessage = $null }
    }
    try {
        $props = Get-ItemProperty -LiteralPath $Script:WOU_EDGE_FORCELIST_PATH -ErrorAction Stop
        $entries = @{}
        foreach ($name in $props.PSObject.Properties.Name) {
            if ($name -match '^PS(Path|ParentPath|ChildName|Provider)$') { continue }
            $entries[$name] = $props.$name
        }
        return [PSCustomObject]@{ Status = 'Found'; Entries = $entries; ErrorMessage = $null }
    } catch {
        return [PSCustomObject]@{ Status = 'ReadError'; Entries = @{}; ErrorMessage = $_.Exception.Message }
    }
}


function Test-WouEdgeUblockForceInstalled {
    <# Vero se ESISTE gia' una voce (di qualunque indice) il cui valore
       inizia per l'ID uBlock - un valore "id;updateUrl" resta
       riconosciuto, non solo il caso "id" nudo. #>
    $raw = Get-WouEdgeForcelistEntriesRaw
    if ($raw.Status -ne 'Found') { return $false }
    foreach ($v in $raw.Entries.Values) {
        if ($v -eq $Script:WOU_UBLOCK_EDGE_EXTENSION_ID -or $v -like "$($Script:WOU_UBLOCK_EDGE_EXTENSION_ID);*") { return $true }
    }
    return $false
}


function Set-WouEdgeUblockForceInstallState {
    <#
      Enabled=$true: se gia' presente, no-op. Altrimenti trova il primo
      indice numerico libero fra le voci ESISTENTI (mai sovrascrive un
      indice occupato da un'altra policy/tool) e scrive SOLO quella
      nuova voce - tutte le altre restano intatte.

      Enabled=$false (Revert): trova la/le voci il cui valore e' l'ID
      uBlock e le rimuove - SOLO quelle, mai altre voci della stessa
      lista.
    #>
    param([Parameter(Mandatory = $true)][bool]$Enabled)

    $raw = Get-WouEdgeForcelistEntriesRaw

    if ($Enabled) {
        if (Test-WouEdgeUblockForceInstalled) { return }
        if ($raw.Status -ne 'Found') {
            New-Item -Path $Script:WOU_EDGE_FORCELIST_PATH -Force | Out-Null
        }
        $usedIndexes = @($raw.Entries.Keys | Where-Object { $_ -match '^\d+$' } | ForEach-Object { [int]$_ })
        $freeIndex = 1
        while ($freeIndex -in $usedIndexes) { $freeIndex++ }
        Set-ItemProperty -LiteralPath $Script:WOU_EDGE_FORCELIST_PATH -Name "$freeIndex" -Value $Script:WOU_UBLOCK_EDGE_EXTENSION_ID -Type String -Force
    } else {
        if ($raw.Status -ne 'Found') { return }
        foreach ($name in @($raw.Entries.Keys)) {
            $v = $raw.Entries[$name]
            if ($v -eq $Script:WOU_UBLOCK_EDGE_EXTENSION_ID -or $v -like "$($Script:WOU_UBLOCK_EDGE_EXTENSION_ID);*") {
                Remove-ItemProperty -LiteralPath $Script:WOU_EDGE_FORCELIST_PATH -Name $name -Force -ErrorAction SilentlyContinue
            }
        }
    }
}


# ─────────────────────────────────────────────────────────────────────────────
# MANIFEST REALE - 17 proprieta', tutte HKLM:\SOFTWARE\Policies\Microsoft\
# Edge, identiche nei 3 profili tranne HardwareAccelerationModeEnabled.
# ─────────────────────────────────────────────────────────────────────────────

function Get-WouEdgeCoreRawTable {
    $kEdge = 'SOFTWARE\Policies\Microsoft\Edge'
    return @(
        [PSCustomObject]@{ Name = 'Edge.StartupBoost'; ValueName = 'StartupBoostEnabled'
            Perf = 0; Bal = 0; Agg = 0; Note = 'Avvio anticipato in background disattivato' }
        [PSCustomObject]@{ Name = 'Edge.BackgroundMode'; ValueName = 'BackgroundModeEnabled'
            Perf = 0; Bal = 0; Agg = 0; Note = 'Edge non resta attivo in background dopo la chiusura' }
        [PSCustomObject]@{ Name = 'Edge.SleepingTabs'; ValueName = 'SleepingTabsEnabled'
            Perf = 1; Bal = 1; Agg = 1; Note = 'Default reale della fonte (Get-Feature...true) - vedi motivazione in testa al file, non la taratura 64GB-RAM di una singola macchina' }
        [PSCustomObject]@{ Name = 'Edge.HardwareAcceleration'; ValueName = 'HardwareAccelerationModeEnabled'
            Perf = 1; Bal = $null; Agg = $null; Note = 'Solo v20.15 - vedi motivazione in testa al file' }
        [PSCustomObject]@{ Name = 'Edge.ShowRecommendations'; ValueName = 'ShowRecommendationsEnabled'
            Perf = 0; Bal = 0; Agg = 0; Note = '' }
        [PSCustomObject]@{ Name = 'Edge.ShoppingAssistant'; ValueName = 'EdgeShoppingAssistantEnabled'
            Perf = 0; Bal = 0; Agg = 0; Note = '' }
        [PSCustomObject]@{ Name = 'Edge.MicrosoftRewards'; ValueName = 'ShowMicrosoftRewards'
            Perf = 0; Bal = 0; Agg = 0; Note = '' }
        [PSCustomObject]@{ Name = 'Edge.PromotionalTabs'; ValueName = 'PromotionalTabsEnabled'
            Perf = 0; Bal = 0; Agg = 0; Note = 'Contenuti sponsorizzati/promozionali' }
        [PSCustomObject]@{ Name = 'Edge.HubsSidebar'; ValueName = 'HubsSidebarEnabled'
            Perf = 0; Bal = 0; Agg = 0; Note = 'Sidebar/Copilot hub - comportamento (attiva/disattiva il sottosistema), non solo posizionamento UI' }
        [PSCustomObject]@{ Name = 'Edge.NewTabPageContent'; ValueName = 'NewTabPageContentEnabled'
            Perf = 0; Bal = 0; Agg = 0; Note = 'Feed contenuti (MSN) sulla nuova scheda' }
        [PSCustomObject]@{ Name = 'Edge.PersonalizationReporting'; ValueName = 'PersonalizationReportingEnabled'
            Perf = 0; Bal = 0; Agg = 0; Note = '' }
        [PSCustomObject]@{ Name = 'Edge.DiagnosticData'; ValueName = 'DiagnosticData'
            Perf = 0; Bal = 0; Agg = 0; Note = '' }
        [PSCustomObject]@{ Name = 'Edge.DoNotTrack'; ValueName = 'ConfigureDoNotTrack'
            Perf = 1; Bal = 1; Agg = 1; Note = '' }
        [PSCustomObject]@{ Name = 'Edge.SpotlightExperiences'; ValueName = 'SpotlightExperiencesAndRecommendationsEnabled'
            Perf = 0; Bal = 0; Agg = 0; Note = '' }
        [PSCustomObject]@{ Name = 'Edge.HideFirstRunExperience'; ValueName = 'HideFirstRunExperience'
            Perf = 1; Bal = 1; Agg = 1; Note = 'Riduzione onboarding invasivo' }
        [PSCustomObject]@{ Name = 'Edge.DefaultBrowserNag'; ValueName = 'DefaultBrowserSettingEnabled'
            Perf = 0; Bal = 0; Agg = 0; Note = 'Riduzione prompt invasivo "imposta come browser predefinito"' }
        [PSCustomObject]@{ Name = 'Edge.NewTabPagePrerender'; ValueName = 'NewTabPagePrerenderEnabled'
            Perf = 0; Bal = 0; Agg = 0; Note = 'Precaricamento risorse in background dalla NTP - performance, non layout visivo' }

        # ── New Tab Page cleanup (TASK 3.1.4 fix) ─────────────────────────
        # Verificate su Microsoft Learn prima di implementare (settembre
        # 2026, entrambe ancora documentate e supportate): sono policy
        # MACCHINA sotto la stessa chiave Edge policy delle altre righe
        # di questa tabella - riclassificate qui da EdgeUIUXDomain.ps1
        # (dove un TASK precedente le aveva escluse come "UIUX, non
        # Core" guardando solo la categoria concettuale "layout NTP") -
        # tecnicamente sono policy di REGISTRO macchina-wide come tutte
        # le altre 18 proprieta' di questo file, non Preferences JSON
        # per-profilo come il resto di EdgeUIUXDomain: appartengono qui.
        [PSCustomObject]@{ Name = 'Edge.NewTabPageQuickLinks'; ValueName = 'NewTabPageQuickLinksEnabled'
            Perf = 0; Bal = 0; Agg = 0; Note = 'Quick links sotto la barra di ricerca nella NTP - "Allow quick links on the new tab page", policy documentata Microsoft Learn' }
        [PSCustomObject]@{ Name = 'Edge.NewTabPageHideDefaultTopSites'; ValueName = 'NewTabPageHideDefaultTopSites'
            Perf = 1; Bal = 1; Agg = 1; Note = 'Nasconde i siti principali predefiniti sulla NTP (distinta da QuickLinks: non rimuove necessariamente ogni quick link aggiunto dall''utente)' }

        # ── Rete / Sleeping Tabs (TASK 3.4.0, verificate Microsoft Learn) ──
        [PSCustomObject]@{ Name = 'Edge.NetworkPrediction'; ValueName = 'NetworkPredictionOptions'
            Perf = 2; Bal = 2; Agg = 2; Note = 'NetworkPredictionNever (2): disattiva DNS prefetch, preconnessioni TCP/SSL e prerendering in background (equivalente Firefox dns.disablePrefetch/predictor.enabled)' }
        [PSCustomObject]@{ Name = 'Edge.SleepingTabsTimeout'; ValueName = 'SleepingTabsTimeout'
            Perf = $null; Bal = $null; Agg = 300; Note = 'Timeout Sleeping Tabs a 5 minuti (300s) SOLO in AGGRESSIVE per PC/notebook con poca RAM (in BALANCED/PERFORMANCE resta Unmanaged col default nativo di 15 minuti)' }
    ) | ForEach-Object {
        $_ | Add-Member -NotePropertyName Hive -NotePropertyValue 'HKLM' -PassThru |
             Add-Member -NotePropertyName Path -NotePropertyValue $kEdge -PassThru |
             Add-Member -NotePropertyName RegType -NotePropertyValue 'DWord' -PassThru |
             Add-Member -NotePropertyName ComparisonType -NotePropertyValue 'Numeric' -PassThru
    }
}


function Get-WouEdgeCoreManifest {
    $rows = Get-WouEdgeCoreRawTable
    return @($rows | ForEach-Object {
        [PSCustomObject]@{
            Name = $_.Name; Hive = $_.Hive; Path = $_.Path
            ValueName = $_.ValueName; RegType = $_.RegType; ComparisonType = $_.ComparisonType
        }
    })
}


function Get-WouEdgeCorePropertyNames {
    return @((Get-WouEdgeCoreRawTable).Name) + @('Edge.UBlockOriginLiteForceInstall')
}


function Get-WouEdgeCoreDesiredStateSchema {
    $rows = Get-WouEdgeCoreRawTable
    $schema = @{}
    foreach ($row in $rows) {
        $perProfile = @{}
        foreach ($profileName in $Script:WOU_EDGE_PROFILES) {
            $shortField = switch ($profileName) {
                'PERFORMANCE' { 'Perf' }
                'BALANCED'    { 'Bal' }
                'AGGRESSIVE'  { 'Agg' }
            }
            $val = $row.$shortField
            if ($null -eq $val) {
                $perProfile[$profileName] = @{ ManagementState = 'Unmanaged' }
            } else {
                $perProfile[$profileName] = @{
                    ManagementState = 'Managed'
                    Value           = $val
                    ComparisonType  = $row.ComparisonType
                }
            }
        }
        $schema[$row.Name] = $perProfile
    }

    # TASK 3.1.1 delta: uBlock Origin Lite force-install, Managed(true)
    # in tutti e 3 i profili - stessa decisione dei tweak privacy/UX gia'
    # presenti in questo dominio (nessuna condizione per profilo nella
    # fonte/richiesta). Boolean, mai il valore letterale del registro
    # (che e' l'ID stringa) - la proprieta' e' "presente/assente", non
    # "quale indice".
    $ublockEntry = @{ ManagementState = 'Managed'; Value = $true; ComparisonType = 'Boolean' }
    $schema['Edge.UBlockOriginLiteForceInstall'] = @{ 'PERFORMANCE' = $ublockEntry; 'BALANCED' = $ublockEntry; 'AGGRESSIVE' = $ublockEntry }

    return $schema
}


# ─────────────────────────────────────────────────────────────────────────────
# ACCESSOR - composizione sopra New-WouRegistryDomainAccessors (TASK 9),
# con l'aggiunta del gate "Edge installato?" (NotApplicable altrimenti).
# Nessuna primitiva di registro reimplementata.
# ─────────────────────────────────────────────────────────────────────────────

function New-WouEdgeCoreDomainAccessors {
    $manifest = Get-WouEdgeCoreManifest
    $inner = New-WouRegistryDomainAccessors -Manifest $manifest
    $ublockProp = 'Edge.UBlockOriginLiteForceInstall'

    $captureReader = {
        if (-not (Test-WouEdgeInstalled)) {
            $result = @{}
            foreach ($m in $manifest) { $result[$m.Name] = New-WouNotPresentMarker }
            $result[$ublockProp] = New-WouNotPresentMarker
            return $result
        }
        $result = & $inner.CaptureReader
        $result[$ublockProp] = Test-WouEdgeUblockForceInstalled
        return $result
    }.GetNewClosure()

    $structuredReader = {
        param($PropertyName)
        if (-not (Test-WouEdgeInstalled)) {
            return [PSCustomObject]@{ Status = 'NotApplicable'; Value = $null; ErrorMessage = 'Microsoft Edge non risulta installato su questa macchina (registrazione App Paths assente)' }
        }
        if ($PropertyName -eq $ublockProp) {
            return [PSCustomObject]@{ Status = 'Found'; Value = (Test-WouEdgeUblockForceInstalled) }
        }
        return (& $inner.StructuredReader $PropertyName)
    }.GetNewClosure()

    $bareReader = {
        param($PropertyName)
        if (-not (Test-WouEdgeInstalled)) { return (New-WouNotPresentMarker) }
        if ($PropertyName -eq $ublockProp) { return (Test-WouEdgeUblockForceInstalled) }
        return (& $inner.BareReader $PropertyName)
    }.GetNewClosure()

    $writer = {
        param($PropertyName, $Value)
        if (-not (Test-WouEdgeInstalled)) {
            throw "Microsoft Edge non risulta installato: impossibile scrivere '$PropertyName' (avrebbe dovuto essere NotApplicable in pianificazione)."
        }
        if ($PropertyName -eq $ublockProp) {
            if (Test-WouIsNotPresent -Value $Value) {
                Set-WouEdgeUblockForceInstallState -Enabled $false
                return
            }
            Set-WouEdgeUblockForceInstallState -Enabled ([bool]$Value)
            return
        }
        & $inner.Writer $PropertyName $Value
    }.GetNewClosure()

    return [PSCustomObject]@{
        CaptureReader    = $captureReader
        StructuredReader = $structuredReader
        BareReader       = $bareReader
        Writer           = $writer
    }
}
