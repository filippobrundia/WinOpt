#Requires -Version 5.1
<#
  WinOpt Unificata - Domains\SoftwareManager.ps1
  TASK 17 - Software Manager: catalogo curato, non un package manager
  generico.

  QUESTO FILE NON E' CORE, e DELIBERATAMENTE NON riusa PolicyEngine/
  PlanExecutor/AdoptionStore/DomainAdoptionWorkflow.


  ═══════════════════════════════════════════════════════════════════════
  PERCHE' QUESTO MODULO NON E' UN "DOMINIO" NEL SENSO DEI TASK 9-16
  ═══════════════════════════════════════════════════════════════════════

  Ogni dominio precedente rappresenta uno STATO PERSISTENTE confrontabile
  (Current vs Desired, Managed/Unmanaged, con AdoptionSnapshot e restore).
  Installare un software e' invece un'AZIONE IMPERATIVA una tantum: non
  c'e' un "profilo" a cui un pacchetto installato debba conformarsi, non
  c'e' un "Adoption" di uno stato preesistente da ripristinare al
  disinstallare (il TASK stesso lo esclude: "non implementare per ora
  disinstallazioni massime"). Forzare questo modulo dentro
  PolicyEngine/PlanExecutor significherebbe piegare un'azione imperativa
  dentro un modello pensato per stato dichiarativo - un errore concettuale,
  non solo stilistico. "Software Manager deve restare separato dal motore
  dei profili" (TASK 17) conferma questa scelta.

  Il Core (TASK 1-8) resta quindi interamente INVARIATO da questo file.


  ═══════════════════════════════════════════════════════════════════════
  CATALOGO CONGELATO - ID Winget verificati (non a memoria)
  ═══════════════════════════════════════════════════════════════════════

  Ogni WingetId in questo file e' stato verificato tramite ricerca web
  (winget-pkgs su GitHub, winstall.app, winget.run) al momento della
  scrittura, non recuperato dalla sola memoria del modello - due correzioni
  non ovvie emerse: "KDE.digiKam" (K maiuscola, non "digikam" minuscolo) e
  "BlueStack.BlueStacks" (BlueStack singolare, non "BlueStacks"). Nonostante
  questo, gli ID Winget possono cambiare nel tempo (rinominati, deprecati) -
  la PRIMA esecuzione reale su Windows (sandbox/LIVE) e' la verifica
  definitiva, non questa ricerca.


  ═══════════════════════════════════════════════════════════════════════
  RILEVAMENTO: MAI testo localizzato, sempre l'ID esatto
  ═══════════════════════════════════════════════════════════════════════

  "winget list --id <ID> --exact" produce comunque una tabella la cui
  colonna Id contiene l'ID esatto in chiaro (mai tradotto/localizzato,
  a differenza dei messaggi "nessun pacchetto trovato" che SONO
  localizzati e quindi inaffidabili da fare pattern-matching). Il Reader
  quindi cerca l'ID ESATTO nell'output della tabella, mai un messaggio di
  stato in linguaggio naturale - funziona a prescindere dalla lingua di
  Windows.


  ═══════════════════════════════════════════════════════════════════════
  INSTALLAZIONE: check-then-act invece di interpretare i codici di uscita
  di winget per "gia' installato"
  ═══════════════════════════════════════════════════════════════════════

  I codici di uscita di winget per "pacchetto gia' installato" durante un
  "install" (non "upgrade") non sono documentati in modo uniforme e
  affidabile per ogni pacchetto. Invece di indovinarli, questo modulo
  interroga PRIMA lo stato reale (lo stesso Reader usato per il
  rilevamento) - se gia' Installed, ritorna AlreadyInstalled SENZA MAI
  invocare "winget install". Questo evita di dipendere da un'interpretazione
  incerta dei codici di uscita per quel caso specifico, e riduce anche il
  traffico/i tentativi di rete inutili.


  ═══════════════════════════════════════════════════════════════════════
  SICUREZZA - vincoli del TASK 17 rispettati per costruzione
  ═══════════════════════════════════════════════════════════════════════

  - Nessun download diretto di EXE da URL: SEMPRE winget install --id.
  - Nessuno script remoto, nessun irm|iex.
  - Nessuna modifica ai sources di winget (mai "winget source add/reset").
  - "--accept-source-agreements"/"--accept-package-agreements" sono
    parametri STANDARD di winget per l'uso non interattivo contro la
    fonte Microsoft GIA' predefinita e attendibile (mai un'aggiunta di
    fonte nuova/non verificata) - non e' "accettare automaticamente fonti
    non attendibili" nel senso vietato dal TASK, che si riferisce a NON
    aggiungere/fidarsi di repository di terze parti.
#>

Set-StrictMode -Version Latest

$Script:WOU_SOFTWARE_VALID_CATEGORIES = @(
    'Office', 'Compressione', 'Ricerca file', 'PDF Viewer', 'PDF Tools', 'Editor',
    'Analisi disco', 'Media Player', 'Screenshot', 'Immagini', 'Foto', 'RAW',
    'Video/Streaming', 'Backup', 'Cloud', 'Browser alternativo', 'Developer',
    'Gaming', 'Android', 'Utility Microsoft'
)
$Script:WOU_SOFTWARE_VALID_BADGES = @('Essential', 'Must Have')


# ─────────────────────────────────────────────────────────────────────────────
# CATALOGO - dati puri, nessuna logica UI (checkbox/rendering sono
# responsabilita' di un futuro layer GUI, mai di questo file)
# ─────────────────────────────────────────────────────────────────────────────

function Get-WouSoftwareCatalogRawTable {
    return @(
        [PSCustomObject]@{ Id = 'Software.OnlyOffice';   Name = 'ONLYOFFICE Desktop Editors'; Category = 'Office';             WingetId = 'ONLYOFFICE.DesktopEditors'; Source = 'winget';   Badge = 'Essential'; Description = 'Suite ufficio completa (documenti, fogli, presentazioni) - Windows non include un equivalente gratuito.'; RequiresAdmin = $true; RequiresReboot = $false }
        [PSCustomObject]@{ Id = 'Software.ArtCraftLauncher'; Name = 'ArtCraft Launcher';        Category = 'Office';             WingetId = $null; Source = 'github_release'; SpecialInstall = 'ArtCraftLauncher'; GitHubRepo = 'storytold/craft-launcher'; Badge = $null; Description = 'Launcher leggero della suite ArtCraft (WordCraft, GridCraft, DeckCraft, PdfCraft, PhotoCraft): scarica l''installer MSI ufficiale on-demand, poi installi dal Launcher solo cio'' che ti serve.'; RequiresAdmin = $true; RequiresReboot = $false }
        [PSCustomObject]@{ Id = 'Software.SevenZip';      Name = '7-Zip';                       Category = 'Compressione';       WingetId = '7zip.7zip'; Source = 'winget';                    Badge = $null;        Description = 'Compressione/estrazione con supporto ai formati che Explorer non gestisce nativamente (7z, rar in lettura, tar, ecc.).'; RequiresAdmin = $true; RequiresReboot = $false }
        [PSCustomObject]@{ Id = 'Software.Everything';    Name = 'Everything';                  Category = 'Ricerca file';       WingetId = 'voidtools.Everything'; Source = 'winget';         Badge = 'Must Have'; Description = 'Ricerca file istantanea basata su indice MFT - la ricerca nativa di Windows e'' notoriamente lenta/inaffidabile.'; RequiresAdmin = $true; RequiresReboot = $false }
        [PSCustomObject]@{ Id = 'Software.SumatraPDF';    Name = 'SumatraPDF';                  Category = 'PDF Viewer';         WingetId = 'SumatraPDF.SumatraPDF'; Source = 'winget';        Badge = $null;        Description = 'Visualizzatore PDF leggero e veloce.'; RequiresAdmin = $true; RequiresReboot = $false }
        [PSCustomObject]@{ Id = 'Software.PDF24';         Name = 'PDF24 Creator';               Category = 'PDF Tools';          WingetId = 'geeksoftwareGmbH.PDF24Creator'; Source = 'winget';Badge = 'Must Have'; Description = 'Creazione/modifica/unione PDF - Windows non include strumenti di editing PDF nativi.'; RequiresAdmin = $true; RequiresReboot = $false }
        [PSCustomObject]@{ Id = 'Software.NotepadPlusPlus'; Name = 'Notepad++';                 Category = 'Editor';             WingetId = 'Notepad++.Notepad++'; Source = 'winget';          Badge = $null;        Description = 'Editor di testo con evidenziazione sintassi, molto piu'' capace del Blocco Note nativo.'; RequiresAdmin = $true; RequiresReboot = $false }
        [PSCustomObject]@{ Id = 'Software.WizTree';       Name = 'WizTree';                     Category = 'Analisi disco';      WingetId = 'AntibodySoftware.WizTree'; Source = 'winget';     Badge = 'Must Have'; Description = 'Visualizzazione rapida dello spazio disco occupato - Windows non ha uno strumento nativo equivalente.'; RequiresAdmin = $true; RequiresReboot = $false }
        [PSCustomObject]@{ Id = 'Software.MpcBe';         Name = 'MPC-BE';                      Category = 'Media Player';       WingetId = 'MPC-BE.MPC-BE'; Source = 'winget';                Badge = $null;        Description = 'Player multimediale con supporto codec ampio, alternativa piu'' capace al player nativo.'; RequiresAdmin = $true; RequiresReboot = $false }
        [PSCustomObject]@{ Id = 'Software.ShareX';        Name = 'ShareX';                      Category = 'Screenshot';         WingetId = 'ShareX.ShareX'; Source = 'winget';                Badge = $null;        Description = 'Cattura schermo/annotazione avanzata, oltre lo Strumento di cattura nativo.'; RequiresAdmin = $true; RequiresReboot = $false }
        [PSCustomObject]@{ Id = 'Software.IrfanView';     Name = 'IrfanView';                   Category = 'Immagini';           WingetId = 'IrfanSkiljan.IrfanView'; Source = 'winget';       Badge = $null;        Description = 'Visualizzatore/convertitore immagini leggero e veloce.'; RequiresAdmin = $true; RequiresReboot = $false }
        [PSCustomObject]@{ Id = 'Software.DigiKam';       Name = 'digiKam';                     Category = 'Foto';               WingetId = 'KDE.digiKam'; Source = 'winget';                  Badge = $null;        Description = 'Gestione e organizzazione libreria fotografica.'; RequiresAdmin = $true; RequiresReboot = $false }
        [PSCustomObject]@{ Id = 'Software.Darktable';     Name = 'darktable';                   Category = 'RAW';                WingetId = 'darktable.darktable'; Source = 'winget';          Badge = $null;        Description = 'Sviluppo RAW non distruttivo, alternativa gratuita a Lightroom.'; RequiresAdmin = $true; RequiresReboot = $false }
        [PSCustomObject]@{ Id = 'Software.ObsStudio';     Name = 'OBS Studio';                  Category = 'Video/Streaming';    WingetId = 'OBSProject.OBSStudio'; Source = 'winget';         Badge = $null;        Description = 'Registrazione schermo e streaming - Windows non include uno strumento equivalente.'; RequiresAdmin = $true; RequiresReboot = $false }
        [PSCustomObject]@{ Id = 'Software.VeeamAgent';    Name = 'Veeam Agent';                 Category = 'Backup';             WingetId = 'Veeam.VeeamAgent'; Source = 'winget';             Badge = $null;        Description = 'Backup immagine/file piu'' capace della Cronologia file nativa.'; RequiresAdmin = $true; RequiresReboot = $false }
        [PSCustomObject]@{ Id = 'Software.GoogleDrive';   Name = 'Google Drive';                Category = 'Cloud';              WingetId = 'Google.GoogleDrive'; Source = 'winget';           Badge = $null;        Description = 'Sincronizzazione con Google Drive.'; RequiresAdmin = $true; RequiresReboot = $false }
        [PSCustomObject]@{ Id = 'Software.Firefox';       Name = 'Firefox';                     Category = 'Browser alternativo';WingetId = 'Mozilla.Firefox'; Source = 'winget';              Badge = $null;        Description = 'Browser alternativo a Edge.'; RequiresAdmin = $true; RequiresReboot = $false }
        [PSCustomObject]@{ Id = 'Software.Git';           Name = 'Git';                         Category = 'Developer';          WingetId = 'Git.Git'; Source = 'winget';                      Badge = $null;        Description = 'Sistema di controllo versione - non incluso in Windows.'; RequiresAdmin = $true; RequiresReboot = $false }
        [PSCustomObject]@{ Id = 'Software.PowerShell7';   Name = 'PowerShell 7';                Category = 'Developer';          WingetId = 'Microsoft.PowerShell'; Source = 'winget';         Badge = $null;        Description = 'PowerShell moderno multipiattaforma, distinto dalla 5.1 integrata in Windows.'; RequiresAdmin = $true; RequiresReboot = $false }
        [PSCustomObject]@{ Id = 'Software.VSCode';        Name = 'Visual Studio Code';          Category = 'Developer';          WingetId = 'Microsoft.VisualStudioCode'; Source = 'winget';   Badge = $null;        Description = 'Editor per lo sviluppo software.'; RequiresAdmin = $true; RequiresReboot = $false }
        [PSCustomObject]@{ Id = 'Software.DockerDesktop'; Name = 'Docker Desktop';              Category = 'Developer';          WingetId = 'Docker.DockerDesktop'; Source = 'winget';         Badge = $null;        Description = 'Containerizzazione per lo sviluppo.'; RequiresAdmin = $true; RequiresReboot = $true }
        [PSCustomObject]@{ Id = 'Software.Steam';         Name = 'Steam';                       Category = 'Gaming';             WingetId = 'Valve.Steam'; Source = 'winget';                  Badge = $null;        Description = 'Piattaforma di distribuzione giochi.'; RequiresAdmin = $true; RequiresReboot = $false }
        [PSCustomObject]@{ Id = 'Software.EpicGames';     Name = 'Epic Games Launcher';         Category = 'Gaming';             WingetId = 'EpicGames.EpicGamesLauncher'; Source = 'winget';  Badge = $null;        Description = 'Piattaforma di distribuzione giochi Epic.'; RequiresAdmin = $true; RequiresReboot = $false }
        [PSCustomObject]@{ Id = 'Software.BlueStacks';    Name = 'BlueStacks';                  Category = 'Android';            WingetId = 'BlueStack.BlueStacks'; Source = 'winget';         Badge = $null;        Description = 'Emulatore Android per eseguire app/giochi mobile su Windows.'; RequiresAdmin = $true; RequiresReboot = $false }
        # TASK 3.1.5 fix: Microsoft PC Manager RIMOSSO dal catalogo -
        # bug reale riprodotto su Windows fresh install: la sorgente
        # msstore restituisce 0x8a15005e (certificate mismatch),
        # riprodotto da WinOpt, dal tool standalone PC Manager e anche
        # dopo login Microsoft Store - non un problema risolvibile lato
        # WinOpt (nessun workaround TLS/certificate pinning introdotto).
        # Le funzioni dedicate (Install-WouPCManagerItem,
        # Get-WouPCManagerHomeGeoId, Set-WouPCManagerHomeGeoId,
        # Get-WouPCManagerInstallStatus) restano nel file, innocue -
        # semplicemente non piu' raggiungibili dal catalogo/GUI. Vedi
        # README per installazione manuale.
    )
    # Windows Terminal deliberatamente ASSENTE da questo elenco - vedi
    # intestazione del file: non e' un software esterno normale, e il
    # TASK 17 lo esclude esplicitamente dal catalogo Winget standard.
}


function Get-WouSoftwareCatalog {
    return @(Get-WouSoftwareCatalogRawTable)
}


function Get-WouSoftwareCatalogByCategory {
    param([Parameter(Mandatory = $true)][string]$Category)
    return @(Get-WouSoftwareCatalogRawTable | Where-Object { $_.Category -eq $Category })
}


function Get-WouSoftwareRecommendedPreset {
    <# Il preset consigliato E' i badge (Essential/Must Have) - dato
       derivato, non un secondo elenco parallelo da tenere sincronizzato a
       mano. "niente logica UI hardcodata nei dati" si applica anche qui:
       questa funzione seleziona dati, non decide come vengono mostrati. #>
    return @(Get-WouSoftwareCatalogRawTable | Where-Object { $null -ne $_.Badge })
}


function Get-WouSoftwareCatalogEntry {
    param([Parameter(Mandatory = $true)][string]$Id)
    foreach ($e in (Get-WouSoftwareCatalogRawTable)) { if ($e.Id -eq $Id) { return $e } }
    return $null
}


# ─────────────────────────────────────────────────────────────────────────────
# DEV STACK - Windows Features, chiaramente distinte dai pacchetti Winget
# (schema diverso: WindowsFeature invece di WingetId)
# ─────────────────────────────────────────────────────────────────────────────

function Get-WouDevStackRawTable {
    return @(
        [PSCustomObject]@{ Id = 'DevStack.Wsl';   Name = 'WSL (Windows Subsystem for Linux)'; Category = 'Developer / Dev Stack'
            WindowsFeature = 'Microsoft-Windows-Subsystem-Linux'; Badge = $null
            Description = 'Esecuzione di distribuzioni Linux native dentro Windows.'; RequiresAdmin = $true; RequiresReboot = $true }
        [PSCustomObject]@{ Id = 'DevStack.HyperV'; Name = 'Hyper-V'; Category = 'Developer / Dev Stack'
            WindowsFeature = 'Microsoft-Hyper-V-All'; Badge = $null
            Description = 'Piattaforma di virtualizzazione nativa di Windows.'; RequiresAdmin = $true; RequiresReboot = $true }
        [PSCustomObject]@{ Id = 'DevStack.VmPlatform'; Name = 'Virtual Machine Platform'; Category = 'Developer / Dev Stack'
            WindowsFeature = 'VirtualMachinePlatform'; Badge = $null
            Description = 'Piattaforma di virtualizzazione di base richiesta da WSL2 e altri strumenti.'; RequiresAdmin = $true; RequiresReboot = $true }
    )
}

function Get-WouDevStackCatalog {
    return @(Get-WouDevStackRawTable)
}

function Get-WouDevStackEntry {
    param([Parameter(Mandatory = $true)][string]$Id)
    foreach ($e in (Get-WouDevStackRawTable)) { if ($e.Id -eq $Id) { return $e } }
    return $null
}


# ─────────────────────────────────────────────────────────────────────────────
# RILEVAMENTO - stato reale, mai testo localizzato
# ─────────────────────────────────────────────────────────────────────────────

function Test-WouWingetAvailable {
    return [bool](Get-Command winget.exe -ErrorAction SilentlyContinue)
}


function Get-WouWingetInstallStatus {
    <# Ritorna 'Installed'|'NotInstalled'|'Unknown'. Cerca l'ID ESATTO
       nell'output tabellare di "winget list --id ... --exact" - mai un
       messaggio "non trovato" in linguaggio naturale (localizzato, quindi
       inaffidabile).
       TASK 3.1.4 fix (bug reale riprodotto su fresh install): senza
       -Source esplicito, winget interroga TUTTE le sorgenti configurate
       (winget + msstore) e, quando un ID matcha in piu' di una,
       restituisce "Please specify one of them using the --source option"
       invece di un risultato - -Source e' quindi OBBLIGATORIO, mai
       opzionale, per ogni pacchetto del catalogo (default 'winget' solo
       per retrocompatibilita' con chiamate che non lo specificano ancora). #>
    param(
        [Parameter(Mandatory = $true)][string]$WingetId,
        [string]$Source = 'winget'
    )

    if (-not (Test-WouWingetAvailable)) { return 'Unknown' }

    try {
        $output = & winget.exe list --id $WingetId --exact --source $Source --accept-source-agreements --disable-interactivity 2>&1
        $text = ($output | Out-String)
        if ($text -match [regex]::Escape($WingetId)) { return 'Installed' }
        return 'NotInstalled'
    } catch {
        return 'Unknown'
    }
}


function Get-WouWindowsFeatureStatus {
    <# Ritorna 'Enabled'|'Disabled'|'Unknown'. #>
    param([Parameter(Mandatory = $true)][string]$FeatureName)

    try {
        $f = Get-WindowsOptionalFeature -Online -FeatureName $FeatureName -ErrorAction Stop
        switch ($f.State) {
            'Enabled'  { return 'Enabled' }
            'Disabled' { return 'Disabled' }
            default    { return 'Unknown' }   # DisablePending/EnablePending/altro: stato transitorio, onesto dichiararlo non determinato
        }
    } catch {
        return 'Unknown'
    }
}


function Get-WouSoftwareItemStatus {
    <# Dispatcher: riconosce se l'entry e' un pacchetto Winget o una
       Windows Feature dal proprio schema (WingetId vs WindowsFeature),
       mai un flag esplicito duplicato da mantenere sincronizzato. #>
    param([Parameter(Mandatory = $true)]$CatalogEntry)

    if ($CatalogEntry.PSObject.Properties.Name -contains 'WindowsFeature' -and $CatalogEntry.WindowsFeature) {
        return Get-WouWindowsFeatureStatus -FeatureName $CatalogEntry.WindowsFeature
    }
    # TASK 1.1 RC1 (fix reale): Microsoft PC Manager e' un'app Microsoft
    # Store (MSIX/AppX) - "winget list --id ... --exact" (il percorso
    # standard usato per TUTTI gli altri pacchetti) puo' non trovarla se
    # installata direttamente dallo Store (non tramite winget) - serve
    # una detection dedicata multi-source (vedi Get-WouPCManagerInstallStatus).
    if ($CatalogEntry.PSObject.Properties.Name -contains 'SpecialInstall' -and $CatalogEntry.SpecialInstall -eq 'PCManagerRegion') {
        return Get-WouPCManagerInstallStatus -WingetId $CatalogEntry.WingetId
    }
    if ($CatalogEntry.PSObject.Properties.Name -contains 'SpecialInstall' -and $CatalogEntry.SpecialInstall -eq 'ArtCraftLauncher') {
        return Get-WouArtCraftLauncherInstallStatus
    }
    if ($CatalogEntry.PSObject.Properties.Name -contains 'WingetId' -and $CatalogEntry.WingetId) {
        $itemSource = if ($CatalogEntry.PSObject.Properties.Name -contains 'Source' -and $CatalogEntry.Source) { $CatalogEntry.Source } else { 'winget' }
        return Get-WouWingetInstallStatus -WingetId $CatalogEntry.WingetId -Source $itemSource
    }
    return 'Unknown'
}


function Get-WouSoftwareCatalogWithStatus {
    <# Vista arricchita (dati + stato rilevato) - resta comunque dati puri:
       aggiunge un campo Status, non decide come venga mostrato. #>
    param([object[]]$CatalogEntries = (Get-WouSoftwareCatalogRawTable))
    return @($CatalogEntries | ForEach-Object {
        $status = Get-WouSoftwareItemStatus -CatalogEntry $_
        $_ | Add-Member -NotePropertyName Status -NotePropertyValue $status -PassThru -Force
    })
}


# ─────────────────────────────────────────────────────────────────────────────
# INSTALLAZIONE - risultato strutturato, mai un'eccezione che interrompe la batch
# ─────────────────────────────────────────────────────────────────────────────

function New-WouSoftwareInstallResult {
    param(
        [Parameter(Mandatory = $true)][string]$Id,
        [Parameter(Mandatory = $true)][ValidateSet('Installed', 'AlreadyInstalled', 'Failed', 'NotAvailable', 'RebootRequired', 'SourceError')][string]$Outcome,
        [Nullable[int]]$ExitCode = $null,
        [string]$ErrorMessage = $null
    )
    return [PSCustomObject]@{ Id = $Id; Outcome = $Outcome; ExitCode = $ExitCode; ErrorMessage = $ErrorMessage }
}


function Install-WouSoftwareWingetItem {
    <# Installa UN pacchetto Winget. Check-then-act: se gia' installato,
       ritorna AlreadyInstalled SENZA MAI invocare "winget install" (vedi
       motivazione in testa al file).
       TASK 3.1.4 fix (bug reale riprodotto su fresh install, Firefox e
       altri): senza -Source esplicito, un ID che matcha in piu' sorgenti
       (winget + msstore) fa fallire winget con "Please specify one of
       them using the --source option" - MAI un'installazione fallita
       per questo motivo evitabile. $CatalogEntry.Source e' ora
       obbligatorio nel catalogo (default 'winget' se assente, solo per
       retrocompatibilita' con chiamate esterne come OneDriveDomain.ps1
       che costruiscono un CatalogEntry minimale). #>
    param([Parameter(Mandatory = $true)]$CatalogEntry)

    $id = $CatalogEntry.Id
    $wingetId = $CatalogEntry.WingetId
    $source = if ($CatalogEntry.PSObject.Properties.Name -contains 'Source' -and $CatalogEntry.Source) { $CatalogEntry.Source } else { 'winget' }

    if (-not (Test-WouWingetAvailable)) {
        return New-WouSoftwareInstallResult -Id $id -Outcome 'NotAvailable' -ErrorMessage 'winget non disponibile su questo sistema.'
    }

    $preStatus = Get-WouWingetInstallStatus -WingetId $wingetId -Source $source
    if ($preStatus -eq 'Installed') {
        return New-WouSoftwareInstallResult -Id $id -Outcome 'AlreadyInstalled'
    }

    try {
        $output = & winget.exe install --id $wingetId --exact --source $source --silent `
            --accept-package-agreements --accept-source-agreements --disable-interactivity 2>&1
        $exitCode = $LASTEXITCODE
        $text = ($output | Out-String)

        if ($exitCode -eq 0) {
            # Verifica: ri-usa lo stesso Reader, mai un successo dichiarato
            # sulla sola base del codice di uscita.
            $postStatus = Get-WouWingetInstallStatus -WingetId $wingetId -Source $source
            if ($postStatus -eq 'Installed') {
                return New-WouSoftwareInstallResult -Id $id -Outcome 'Installed' -ExitCode $exitCode
            }
            return New-WouSoftwareInstallResult -Id $id -Outcome 'Failed' -ExitCode $exitCode -ErrorMessage "Codice di uscita 0 ma il pacchetto non risulta installato alla riverifica. Output: $text"
        }

        if ($exitCode -eq 3010) {
            return New-WouSoftwareInstallResult -Id $id -Outcome 'RebootRequired' -ExitCode $exitCode
        }

        # TASK 3.1.4 fix (bug reale riprodotto su fresh install): la
        # sorgente msstore puo' restituire un errore di certificato TLS
        # (0x8a15005e) indipendente dal pacchetto - riprodotto anche da
        # WinOpt, da PC Manager standalone e anche dopo login Microsoft
        # Store, quindi NON e' un problema del singolo pacchetto ne' di
        # PC Manager. Classificato esplicitamente come SourceError - MAI
        # presentato come "pacchetto non trovato" (NotAvailable sarebbe
        # fuorviante: il pacchetto esiste, e' la sorgente a non
        # rispondere). Nessun bypass TLS/certificate pinning, nessuna
        # disabilitazione di verifiche di sicurezza - solo una
        # classificazione onesta dell'errore.
        if ($text -match '0x8a15005e' -or $text -match 'server certificate did not match') {
            return New-WouSoftwareInstallResult -Id $id -Outcome 'SourceError' -ExitCode $exitCode -ErrorMessage "Microsoft Store source unavailable / certificate mismatch"
        }

        # Euristica best-effort (documentata come tale): un output che
        # indica chiaramente "pacchetto non trovato" nella fonte winget,
        # distinto da un fallimento di installazione generico.
        if ($text -match 'No package found|No installed package found') {
            return New-WouSoftwareInstallResult -Id $id -Outcome 'NotAvailable' -ExitCode $exitCode -ErrorMessage $text.Trim()
        }

        return New-WouSoftwareInstallResult -Id $id -Outcome 'Failed' -ExitCode $exitCode -ErrorMessage $text.Trim()
    } catch {
        return New-WouSoftwareInstallResult -Id $id -Outcome 'Failed' -ErrorMessage $_.Exception.Message
    }
}


function Install-WouDevStackItem {
    <# Abilita UNA Windows Feature del Dev Stack. Stesso contratto di
       risultato dell'installazione Winget - un solo vocabolario di esito
       condiviso, come richiesto dal TASK 17. #>
    param([Parameter(Mandatory = $true)]$CatalogEntry)

    $id = $CatalogEntry.Id
    $featureName = $CatalogEntry.WindowsFeature

    $preStatus = Get-WouWindowsFeatureStatus -FeatureName $featureName
    if ($preStatus -eq 'Enabled') {
        return New-WouSoftwareInstallResult -Id $id -Outcome 'AlreadyInstalled'
    }

    try {
        $result = Enable-WindowsOptionalFeature -Online -FeatureName $featureName -All -NoRestart -ErrorAction Stop
        if ($result -and $result.PSObject.Properties.Name -contains 'RestartNeeded' -and $result.RestartNeeded) {
            return New-WouSoftwareInstallResult -Id $id -Outcome 'RebootRequired'
        }
        $postStatus = Get-WouWindowsFeatureStatus -FeatureName $featureName
        if ($postStatus -eq 'Enabled') {
            return New-WouSoftwareInstallResult -Id $id -Outcome 'Installed'
        }
        return New-WouSoftwareInstallResult -Id $id -Outcome 'RebootRequired' -ErrorMessage 'La feature richiede tipicamente un riavvio per risultare pienamente attiva.'
    } catch {
        return New-WouSoftwareInstallResult -Id $id -Outcome 'Failed' -ErrorMessage $_.Exception.Message
    }
}


function Install-WouSoftwareItem {
    <# Dispatcher singolo - stesso pattern di Get-WouSoftwareItemStatus. #>
    param([Parameter(Mandatory = $true)]$CatalogEntry)

    if ($CatalogEntry.PSObject.Properties.Name -contains 'WindowsFeature' -and $CatalogEntry.WindowsFeature) {
        return Install-WouDevStackItem -CatalogEntry $CatalogEntry
    }
    if ($CatalogEntry.PSObject.Properties.Name -contains 'SpecialInstall' -and $CatalogEntry.SpecialInstall -eq 'PCManagerRegion') {
        return Install-WouPCManagerItem -CatalogEntry $CatalogEntry
    }
    if ($CatalogEntry.PSObject.Properties.Name -contains 'SpecialInstall' -and $CatalogEntry.SpecialInstall -eq 'ArtCraftLauncher') {
        return Install-WouArtCraftLauncherItem -CatalogEntry $CatalogEntry
    }
    return Install-WouSoftwareWingetItem -CatalogEntry $CatalogEntry
}


function Install-WouSoftwareItems {
    <#
      Installazione MULTIPLA (batch) - un fallimento su un elemento NON
      deve mai interrompere gli altri. Ogni iterazione e' avvolta nel
      proprio try/catch indipendente, cosi' anche un'eccezione realmente
      inattesa (non gia' gestita dentro Install-WouSoftwareItem/
      Install-WouDevStackItem) non puo' mai far saltare l'intera batch.
    #>
    param([Parameter(Mandatory = $true)][object[]]$CatalogEntries)

    $results = @()
    foreach ($entry in $CatalogEntries) {
        try {
            $results += (Install-WouSoftwareItem -CatalogEntry $entry)
        } catch {
            $results += (New-WouSoftwareInstallResult -Id $entry.Id -Outcome 'Failed' -ErrorMessage "Eccezione inattesa: $($_.Exception.Message)")
        }
    }
    return @($results)
}


# ─────────────────────────────────────────────────────────────────────────────
# DISINSTALLAZIONE - TASK 21B-F. Stesso stile/vincoli dell'installazione
# sopra: risultato strutturato, mai un'eccezione che interrompe la batch,
# check-then-act, verify post-azione SEMPRE (mai un successo dichiarato
# sulla sola base del codice di uscita di winget).
#
# SICUREZZA (TASK 21B-F §7/§19) - vincoli rispettati per costruzione:
# - Nessun guessing di comandi, nessun MSI/product-code guessing.
# - Nessuna registry uninstall string arbitraria.
# - Nessun Win32_Product (WMI - notoriamente lento e con effetti
#   collaterali, deprecato per questo scopo).
# - Rimovibile SOLO se esiste un WingetId affidabile nel catalogo WinOpt
#   (mai un pacchetto visto da "winget list" ma non presente nel nostro
#   catalogo) E winget e' disponibile sul sistema.
# - Dev Stack (Windows Feature) MAI rimovibile da questo modulo in questa
#   versione - la disabilitazione di una feature ha impatti/dipendenze
#   non ancora sufficientemente verificati per essere automatizzati con
#   sicurezza (accettabile per RC2, TASK 21B-F §8) - CanInstall resta
#   vero, CanUninstall e' sempre falso per queste entry.
# ─────────────────────────────────────────────────────────────────────────────

function Test-WouSoftwareRemovable {
    <#
      Decisione DETERMINISTICA se un'entry del catalogo e' rimovibile in
      modo affidabile - mai un tentativo "best effort" su cio' che non e'
      certo. Usata sia dal backend (per rifiutare esplicitamente un
      tentativo su un'entry non rimovibile) sia dalla GUI (per abilitare/
      disabilitare la checkbox di rimozione).
    #>
    param([Parameter(Mandatory = $true)]$CatalogEntry)

    if ($CatalogEntry.PSObject.Properties.Name -contains 'WindowsFeature' -and $CatalogEntry.WindowsFeature) {
        return $false
    }
    # TASK 1.1-B: Microsoft PC Manager - App Store, non c'e' evidenza
    # concreta che "winget uninstall --id 9PM860492SZD --exact" sia
    # affidabile per questo tipo specifico di pacchetto (source msstore,
    # non un pacchetto winget tradizionale) - "non inventare
    # rimovibilita'" (TASK 1.1-B): resta esplicitamente non rimovibile
    # dalla GUI finche' non emerga evidenza concreta del contrario.
    if ($CatalogEntry.PSObject.Properties.Name -contains 'SpecialInstall' -and $CatalogEntry.SpecialInstall -eq 'PCManagerRegion') {
        return $false
    }
    if ($CatalogEntry.PSObject.Properties.Name -contains 'SpecialInstall' -and $CatalogEntry.SpecialInstall -eq 'ArtCraftLauncher') {
        return $true
    }
    if ($CatalogEntry.PSObject.Properties.Name -contains 'WingetId' -and $CatalogEntry.WingetId) {
        return (Test-WouWingetAvailable)
    }
    return $false
}


function New-WouSoftwareUninstallResult {
    param(
        [Parameter(Mandatory = $true)][string]$Id,
        [Parameter(Mandatory = $true)][ValidateSet('Removed', 'StillInstalled', 'UninstallFailed', 'NotInstalled', 'NonRemovable', 'RebootRequired', 'RequiresUserContext')][string]$Outcome,
        [Nullable[int]]$ExitCode = $null,
        [string]$ErrorMessage = $null
    )
    return [PSCustomObject]@{ Id = $Id; Outcome = $Outcome; ExitCode = $ExitCode; ErrorMessage = $ErrorMessage }
}


# ─────────────────────────────────────────────────────────────────────────────
# UNINSTALL USER-SCOPE - TASK 1.1 RC2 (fix reale). ROOT CAUSE dimostrata
# su Windows reale: alcuni pacchetti winget sono installati "user scope"
# (per il solo utente corrente, non machine-wide) - winget stesso rifiuta
# ESPLICITAMENTE di disinstallarli da un processo elevato (admin):
# "The package installed for user scope cannot be uninstalled when
# running with administrator privileges." Questo NON e' un fallimento
# generico (StillInstalled) - e' una condizione SPECIFICA e riconoscibile
# dal testo di winget, che richiede di rieseguire il comando nel contesto
# dell'utente interattivo NON elevato (medium integrity).
#
# Tecnica per "de-elevare": Shell.Application COM ShellExecute -
# explorer.exe gira SEMPRE a medium integrity, anche per un utente admin
# loggato (e' l'unico modo nativo, documentato, senza credenziali
# salvate, per lanciare un processo figlio che NON eredita l'elevazione
# del chiamante). MAI Start-Process diretto (erediterebbe l'elevazione),
# MAI una password/credenziale salvata, MAI un secondo account.
# ─────────────────────────────────────────────────────────────────────────────

function Test-WouUserScopeUninstallBlocked {
    <#
      TASK 1.1 RC3 (fix reale dopo evidenza Windows reale): la RC2
      usava UN SOLO regex che richiedeva i tre termini in sequenza
      continua ('user scope.*cannot be uninstalled.*administrator') -
      su Windows reale il ramo non si attivava mai, nonostante il
      messaggio di winget fosse quello atteso. Causa probabile: winget,
      quando l'output NON e' un vero terminale interattivo (catturato
      da PowerShell), puo' includere sequenze di escape ANSI o
      caratteri di controllo (spinner/progress) che interrompono la
      sequenza continua richiesta da un singolo regex.
      Fix: pulizia dell'output (rimozione sequenze ANSI/caratteri di
      controllo) PRIMA del match, poi TRE controlli INDIPENDENTI
      (mai un singolo pattern che richiede adiacenza) - riconosce la
      condizione anche se i tre termini finiscono su righe diverse o
      separati da caratteri imprevisti. Case-insensitive esplicito
      ((?i)), inglese e italiano (winget puo' essere localizzato).
    #>
    param([string]$WingetOutputText)
    if ([string]::IsNullOrWhiteSpace($WingetOutputText)) { return $false }

    # Rimuove sequenze ANSI (colori/cursore) e caratteri di controllo
    # non stampabili (tranne CR/LF/TAB) - mai alterare il testo in modo
    # da introdurre falsi positivi, solo pulizia difensiva.
    $clean = [regex]::Replace($WingetOutputText, "`e\[[0-9;]*[a-zA-Z]", '')
    $clean = -join ($clean.ToCharArray() | Where-Object { [int][char]$_ -ge 32 -or $_ -eq "`r" -or $_ -eq "`n" -or $_ -eq "`t" })

    $englishMatch = ($clean -match '(?i)user scope') -and ($clean -match '(?i)cannot be uninstalled') -and ($clean -match '(?i)administrator')
    $italianMatch = ($clean -match "(?i)ambito utente|installato per l'ambito utente") -and ($clean -match '(?i)amministrator')
    return ($englishMatch -or $italianMatch)
}


function Invoke-WouAsInteractiveUser {
    <#
      Avvia un comando nel contesto dell'utente interattivo (medium
      integrity), anche se QUESTO processo gira elevato - tramite
      Shell.Application COM (mai Start-Process diretto, che
      erediterebbe l'elevazione). "Fire and forget": non ritorna un
      handle di processo attendibile - il chiamante deve sincronizzarsi
      diversamente (es. un file marker su disco).
    #>
    param([Parameter(Mandatory = $true)][string]$FilePath, [string]$Arguments = '', [string]$WorkingDirectory = $env:TEMP)
    try {
        $shell = New-Object -ComObject Shell.Application
        $shell.ShellExecute($FilePath, $Arguments, $WorkingDirectory, 'open', 1) | Out-Null
        [System.Runtime.InteropServices.Marshal]::ReleaseComObject($shell) | Out-Null
        return $true
    } catch {
        return $false
    }
}


function Invoke-WouWingetUninstallUserScopeViaShellExecute {
    <#
      Esegue "winget uninstall" nel contesto dell'utente interattivo
      NON elevato, tramite Invoke-WouAsInteractiveUser (Shell.Application
      ShellExecute) - dato che ShellExecute e' "fire and forget", la
      sincronizzazione avviene tramite un file marker temporaneo (mai
      una password/credenziale salvata, mai un secondo account, mai
      un'attesa indefinita - un timeout esplicito).
    #>
    param([Parameter(Mandatory = $true)][string]$WingetId, [string]$Source = 'winget', [int]$TimeoutSeconds = 60)

    $markerDir = Join-Path $env:TEMP ("WouUninstallUserScope_" + [guid]::NewGuid().ToString('N'))
    New-Item -ItemType Directory -Path $markerDir -Force | Out-Null
    $resultFile = Join-Path $markerDir 'result.json'
    $doneFile = Join-Path $markerDir 'done.marker'

    try {
        $escapedWingetId = $WingetId.Replace("'", "''")
        $escapedSource = $Source.Replace("'", "''")
        $escapedResultFile = $resultFile.Replace("'", "''")
        $escapedDoneFile = $doneFile.Replace("'", "''")
        $innerScript = @"
`$out = & winget.exe uninstall --id '$escapedWingetId' --exact --source '$escapedSource' --silent --accept-source-agreements --disable-interactivity 2>&1
`$exitCode = `$LASTEXITCODE
[PSCustomObject]@{ ExitCode = `$exitCode; Output = (`$out | Out-String) } | ConvertTo-Json -Compress | Set-Content -LiteralPath '$escapedResultFile' -Encoding UTF8
New-Item -ItemType File -Path '$escapedDoneFile' -Force | Out-Null
"@
        $innerScriptPath = Join-Path $markerDir 'run.ps1'
        Set-Content -LiteralPath $innerScriptPath -Value $innerScript -Encoding UTF8

        $launched = Invoke-WouAsInteractiveUser -FilePath 'powershell.exe' -Arguments "-NoProfile -ExecutionPolicy Bypass -WindowStyle Hidden -File `"$innerScriptPath`""
        if (-not $launched) {
            return [PSCustomObject]@{ Success = $false; Reason = 'Impossibile avviare il processo non elevato (nessuna sessione utente interattiva disponibile, o Shell.Application non utilizzabile).'; Method = 'ShellExecute' }
        }

        $sw = [System.Diagnostics.Stopwatch]::StartNew()
        while (-not (Test-Path -LiteralPath $doneFile) -and $sw.Elapsed.TotalSeconds -lt $TimeoutSeconds) {
            Start-Sleep -Milliseconds 500
        }

        if (-not (Test-Path -LiteralPath $doneFile)) {
            return [PSCustomObject]@{ Success = $false; Reason = "Timeout: il processo eseguito nel contesto utente non ha completato entro $TimeoutSeconds secondi."; Method = 'ShellExecute' }
        }

        $result = $null
        try { $result = Get-Content -LiteralPath $resultFile -Raw | ConvertFrom-Json } catch { }
        if (-not $result) {
            return [PSCustomObject]@{ Success = $false; Reason = 'Risultato non leggibile dal processo eseguito nel contesto utente.'; Method = 'ShellExecute' }
        }
        return [PSCustomObject]@{ Success = $true; ExitCode = $result.ExitCode; Output = $result.Output; Method = 'ShellExecute' }
    } finally {
        Remove-Item -LiteralPath $markerDir -Recurse -Force -ErrorAction SilentlyContinue
    }
}


function Invoke-WouWingetUninstallUserScopeViaScheduledTask {
    <#
      TASK 1.1 RC3 (fallback - Task D): se Shell.Application non produce
      un risultato verificabile, usa uno Scheduled Task TEMPORANEO con
      -RunLevel Limited - esegue SEMPRE a medium integrity (mai elevato),
      anche se creato/avviato da questo processo admin. Tecnica
      Windows-nativa alternativa, mai una password/credenziale salvata,
      mai persistente - cancellato SEMPRE nel blocco finally, incluso
      quando il timeout scade o si verifica un'eccezione.
    #>
    param([Parameter(Mandatory = $true)][string]$WingetId, [string]$Source = 'winget', [int]$TimeoutSeconds = 60)

    $taskName = "WinOptUninstallUserScope_" + [guid]::NewGuid().ToString('N').Substring(0, 12)
    $markerDir = Join-Path $env:TEMP ("WouUninstallUserScope_" + [guid]::NewGuid().ToString('N'))
    New-Item -ItemType Directory -Path $markerDir -Force | Out-Null
    $resultFile = Join-Path $markerDir 'result.json'
    $doneFile = Join-Path $markerDir 'done.marker'

    try {
        if (-not (Get-Command Register-ScheduledTask -ErrorAction SilentlyContinue)) {
            return [PSCustomObject]@{ Success = $false; Reason = 'Il modulo ScheduledTasks non e'' disponibile su questo sistema.'; Method = 'ScheduledTask' }
        }

        $escapedWingetId = $WingetId.Replace("'", "''")
        $escapedSource = $Source.Replace("'", "''")
        $escapedResultFile = $resultFile.Replace("'", "''")
        $escapedDoneFile = $doneFile.Replace("'", "''")
        $innerScript = @"
`$out = & winget.exe uninstall --id '$escapedWingetId' --exact --source '$escapedSource' --silent --accept-source-agreements --disable-interactivity 2>&1
`$exitCode = `$LASTEXITCODE
[PSCustomObject]@{ ExitCode = `$exitCode; Output = (`$out | Out-String) } | ConvertTo-Json -Compress | Set-Content -LiteralPath '$escapedResultFile' -Encoding UTF8
New-Item -ItemType File -Path '$escapedDoneFile' -Force | Out-Null
"@
        $innerScriptPath = Join-Path $markerDir 'run.ps1'
        Set-Content -LiteralPath $innerScriptPath -Value $innerScript -Encoding UTF8

        $currentUser = "$env:USERDOMAIN\$env:USERNAME"
        $action = New-ScheduledTaskAction -Execute 'powershell.exe' -Argument "-NoProfile -ExecutionPolicy Bypass -WindowStyle Hidden -File `"$innerScriptPath`""
        $principal = New-ScheduledTaskPrincipal -UserId $currentUser -RunLevel Limited -LogonType Interactive
        Register-ScheduledTask -TaskName $taskName -Action $action -Principal $principal -Force | Out-Null
        Start-ScheduledTask -TaskName $taskName

        $sw = [System.Diagnostics.Stopwatch]::StartNew()
        while (-not (Test-Path -LiteralPath $doneFile) -and $sw.Elapsed.TotalSeconds -lt $TimeoutSeconds) {
            Start-Sleep -Milliseconds 500
        }

        if (-not (Test-Path -LiteralPath $doneFile)) {
            return [PSCustomObject]@{ Success = $false; Reason = "Timeout: lo Scheduled Task non ha completato entro $TimeoutSeconds secondi."; Method = 'ScheduledTask' }
        }

        $result = $null
        try { $result = Get-Content -LiteralPath $resultFile -Raw | ConvertFrom-Json } catch { }
        if (-not $result) {
            return [PSCustomObject]@{ Success = $false; Reason = 'Risultato non leggibile dallo Scheduled Task.'; Method = 'ScheduledTask' }
        }
        return [PSCustomObject]@{ Success = $true; ExitCode = $result.ExitCode; Output = $result.Output; Method = 'ScheduledTask' }
    } catch {
        return [PSCustomObject]@{ Success = $false; Reason = "Impossibile creare/avviare lo Scheduled Task: $($_.Exception.Message)"; Method = 'ScheduledTask' }
    } finally {
        # GARANZIA (requisito esplicito): il task viene SEMPRE rimosso,
        # mai lasciato registrato - anche in caso di timeout o eccezione.
        try { Unregister-ScheduledTask -TaskName $taskName -Confirm:$false -ErrorAction SilentlyContinue } catch { }
        Remove-Item -LiteralPath $markerDir -Recurse -Force -ErrorAction SilentlyContinue
    }
}


function Invoke-WouWingetUninstallUserScope {
    <#
      Orchestratore (TASK 1.1 RC4, fix reale dopo evidenza Windows
      reale): la RC3 tentava Shell.Application ShellExecute e si
      fidava di "Success=true" (il processo e' partito e ha prodotto un
      risultato) per NON ricadere sullo Scheduled Task - ma "Success"
      significava solo "abbiamo ottenuto un risultato", non "il
      processo era realmente de-elevato". Evidenza reale: il processo
      lanciato via ShellExecute ha prodotto ESATTAMENTE lo stesso
      errore dell'tentativo elevato originale ("cannot be uninstalled
      when running with administrator privileges") - la prova che ha
      EREDITATO l'elevazione del chiamante, non l'ha persa.
      New-Object -ComObject Shell.Application carica shell32.dll
      DIRETTAMENTE nel processo chiamante (elevato) - non delega
      automaticamente all'istanza di explorer.exe gia' in esecuzione a
      medium integrity; ShellExecute chiamato cosi' non de-eleva in modo
      affidabile.
      Fix: dopo ShellExecute, se l'output prodotto ripropone ANCORA la
      firma esatta del blocco user-scope, il tentativo NON viene
      considerato attendibile (anche se "Success=true") - si ricade
      SEMPRE sullo Scheduled Task con -RunLevel Limited, l'unica delle
      due tecniche il cui de-privilegio e' garantito dal servizio Task
      Scheduler stesso (esegue sempre a medium integrity per un
      principal Limited, indipendentemente da chi crea/avvia il task).
    #>
    param([Parameter(Mandatory = $true)][string]$WingetId, [string]$Source = 'winget', [int]$TimeoutSeconds = 60)

    $shellResult = Invoke-WouWingetUninstallUserScopeViaShellExecute -WingetId $WingetId -Source $Source -TimeoutSeconds $TimeoutSeconds
    if ($shellResult.Success -and -not (Test-WouUserScopeUninstallBlocked -WingetOutputText $shellResult.Output)) {
        return $shellResult
    }
    try {
        if ($Script:WOU_LOGS_ROOT -and (Get-Command Write-WouLog -ErrorAction SilentlyContinue)) {
            $reasonText = if ($shellResult.Success) { "l'output riproduce ancora il blocco user-scope - il processo ha ereditato l'elevazione, non era realmente de-elevato" } else { $shellResult.Reason }
            Write-WouLog -LogsRoot $Script:WOU_LOGS_ROOT -Level 'INFO' -Message "SOFTWARE_UNINSTALL_DEELEVATE_SHELLEXEC_NOT_TRUSTED=$reasonText"
        }
    } catch { }
    return Invoke-WouWingetUninstallUserScopeViaScheduledTask -WingetId $WingetId -Source $Source -TimeoutSeconds $TimeoutSeconds
}


function Uninstall-WouSoftwareWingetItem {
    <#
      Disinstalla UN pacchetto Winget. Check-then-act: se GIA' non
      installato, ritorna NotInstalled SENZA MAI invocare
      "winget uninstall" (simmetrico al check-then-act dell'installazione).
      "--exact" e l'ID esatto dal catalogo, mai il display name (TASK
      21B-F §4) - stessa identica garanzia gia' presente nell'installazione.
    #>
    param([Parameter(Mandatory = $true)]$CatalogEntry)

    $id = $CatalogEntry.Id
    $wingetId = $CatalogEntry.WingetId
    $source = if ($CatalogEntry.PSObject.Properties.Name -contains 'Source' -and $CatalogEntry.Source) { $CatalogEntry.Source } else { 'winget' }

    if (-not (Test-WouWingetAvailable)) {
        return New-WouSoftwareUninstallResult -Id $id -Outcome 'NonRemovable' -ErrorMessage 'winget non disponibile su questo sistema.'
    }

    $preStatus = Get-WouWingetInstallStatus -WingetId $wingetId -Source $source
    if ($preStatus -ne 'Installed') {
        return New-WouSoftwareUninstallResult -Id $id -Outcome 'NotInstalled'
    }

    try {
        $output = & winget.exe uninstall --id $wingetId --exact --source $source --silent `
            --accept-source-agreements --disable-interactivity 2>&1
        $exitCode = $LASTEXITCODE
        $text = ($output | Out-String)

        if ($exitCode -eq 3010) {
            return New-WouSoftwareUninstallResult -Id $id -Outcome 'RebootRequired' -ExitCode $exitCode
        }

        # TASK 1.1 RC2/RC3 (fix reale): se winget rifiuta esplicitamente
        # perche' il pacchetto e' installato "user scope" e questo
        # processo gira elevato, ritenta nel contesto dell'utente
        # interattivo NON elevato - MAI trattarlo come un generico
        # StillInstalled (il primo tentativo, nel processo admin, non ha
        # nemmeno realmente provato a disinstallare). Logging esplicito
        # (TASK 1.1 RC3, requisito esplicito) - cosi' il prossimo test
        # reale mostra subito dove il percorso si ferma.
        $userScopeDetected = Test-WouUserScopeUninstallBlocked -WingetOutputText $text
        try {
            if ($Script:WOU_LOGS_ROOT -and (Get-Command Write-WouLog -ErrorAction SilentlyContinue)) {
                Write-WouLog -LogsRoot $Script:WOU_LOGS_ROOT -Level 'INFO' -Message "SOFTWARE_UNINSTALL_USER_SCOPE_DETECTED=$userScopeDetected"
            }
        } catch { }
        if ($userScopeDetected) {
            try {
                if ($Script:WOU_LOGS_ROOT -and (Get-Command Write-WouLog -ErrorAction SilentlyContinue)) {
                    Write-WouLog -LogsRoot $Script:WOU_LOGS_ROOT -Level 'INFO' -Message "SOFTWARE_UNINSTALL_DEELEVATE_START"
                }
            } catch { }
            $userScopeResult = Invoke-WouWingetUninstallUserScope -WingetId $wingetId -Source $source
            try {
                if ($Script:WOU_LOGS_ROOT -and (Get-Command Write-WouLog -ErrorAction SilentlyContinue)) {
                    Write-WouLog -LogsRoot $Script:WOU_LOGS_ROOT -Level 'INFO' -Message "SOFTWARE_UNINSTALL_DEELEVATE_METHOD=$($userScopeResult.Method)"
                    Write-WouLog -LogsRoot $Script:WOU_LOGS_ROOT -Level 'INFO' -Message "SOFTWARE_UNINSTALL_DEELEVATE_EXIT=$($userScopeResult.ExitCode)"
                    $outputSummary = if ($userScopeResult.Output) { ($userScopeResult.Output -replace '\r?\n', ' | ').Trim() } else { $userScopeResult.Reason }
                    Write-WouLog -LogsRoot $Script:WOU_LOGS_ROOT -Level 'INFO' -Message "SOFTWARE_UNINSTALL_DEELEVATE_OUTPUT=$outputSummary"
                }
            } catch { }
            if (-not $userScopeResult.Success) {
                try {
                    if ($Script:WOU_LOGS_ROOT -and (Get-Command Write-WouLog -ErrorAction SilentlyContinue)) {
                        Write-WouLog -LogsRoot $Script:WOU_LOGS_ROOT -Level 'ERROR' -Message "SOFTWARE_UNINSTALL_DEELEVATE_VERIFY=Failed"
                    }
                } catch { }
                return New-WouSoftwareUninstallResult -Id $id -Outcome 'RequiresUserContext' -ErrorMessage "Il pacchetto e' installato per il solo utente corrente e non puo' essere rimosso da WinOpt in esecuzione elevata. Tentativo automatico nel contesto utente non riuscito: $($userScopeResult.Reason) Prova a rimuoverlo da WinOpt NON eseguito come amministratore."
            }
            $exitCode = $userScopeResult.ExitCode
            $text = $userScopeResult.Output
            if ($exitCode -eq 3010) {
                return New-WouSoftwareUninstallResult -Id $id -Outcome 'RebootRequired' -ExitCode $exitCode
            }
        }

        # Verify SEMPRE (TASK 21B-F §5), CON BOUNDED RETRY (TASK 1.1-A -
        # fix dopo evidenza Windows reale: una singola rilettura
        # immediata dopo "winget uninstall" puo' essere troppo precoce
        # per alcuni pacchetti - lo stato interno del sistema non e'
        # ancora aggiornato nell'istante subito successivo. Fino a 3
        # tentativi, con una breve attesa fra ciascuno - mai un'attesa
        # lunga o un loop indefinito, durata totale massima ~2 secondi.
        # Generico per QUALSIASI pacchetto, non solo Firefox). Ri-usa lo
        # stesso Reader gia' validato per l'installazione, mai un
        # successo dichiarato sulla sola base del codice di uscita.
        # 'Unknown' viene trattato come StillInstalled (conservativo: mai
        # dichiarare Removed senza certezza reale).
        $postStatus = 'Installed'
        for ($attempt = 1; $attempt -le 3; $attempt++) {
            $postStatus = Get-WouWingetInstallStatus -WingetId $wingetId -Source $source
            if ($postStatus -eq 'NotInstalled') { break }
            if ($attempt -lt 3) { Start-Sleep -Milliseconds 1000 }
        }
        if ($postStatus -eq 'NotInstalled') {
            if ($userScopeDetected) {
                try {
                    if ($Script:WOU_LOGS_ROOT -and (Get-Command Write-WouLog -ErrorAction SilentlyContinue)) {
                        Write-WouLog -LogsRoot $Script:WOU_LOGS_ROOT -Level 'INFO' -Message "SOFTWARE_UNINSTALL_DEELEVATE_VERIFY=Removed"
                    }
                } catch { }
            }
            return New-WouSoftwareUninstallResult -Id $id -Outcome 'Removed' -ExitCode $exitCode
        }
        if ($userScopeDetected) {
            try {
                if ($Script:WOU_LOGS_ROOT -and (Get-Command Write-WouLog -ErrorAction SilentlyContinue)) {
                    Write-WouLog -LogsRoot $Script:WOU_LOGS_ROOT -Level 'INFO' -Message "SOFTWARE_UNINSTALL_DEELEVATE_VERIFY=StillInstalled"
                }
            } catch { }
        }
        $stillMsg = if ($exitCode -ne 0) { $text.Trim() } else { 'Codice di uscita 0 ma il pacchetto risulta ancora installato alla riverifica.' }
        return New-WouSoftwareUninstallResult -Id $id -Outcome 'StillInstalled' -ExitCode $exitCode -ErrorMessage $stillMsg
    } catch {
        return New-WouSoftwareUninstallResult -Id $id -Outcome 'UninstallFailed' -ErrorMessage $_.Exception.Message
    }
}


function Uninstall-WouSoftwareItem {
    <# Dispatcher singolo - stesso pattern di Install-WouSoftwareItem.
       Il Dev Stack (Windows Feature) e le entry non rimovibili ritornano
       SEMPRE NonRemovable, MAI un tentativo. #>
    param([Parameter(Mandatory = $true)]$CatalogEntry)

    if (-not (Test-WouSoftwareRemovable -CatalogEntry $CatalogEntry)) {
        $reason = if ($CatalogEntry.PSObject.Properties.Name -contains 'WindowsFeature' -and $CatalogEntry.WindowsFeature) {
            'Dev Stack (Windows Feature) non rimovibile dalla GUI in questa versione.'
        } else {
            'Nessun metodo di rimozione affidabile per questa voce del catalogo.'
        }
        return New-WouSoftwareUninstallResult -Id $CatalogEntry.Id -Outcome 'NonRemovable' -ErrorMessage $reason
    }
    if ($CatalogEntry.PSObject.Properties.Name -contains 'SpecialInstall' -and $CatalogEntry.SpecialInstall -eq 'ArtCraftLauncher') {
        return Uninstall-WouArtCraftLauncherItem -CatalogEntry $CatalogEntry
    }
    return Uninstall-WouSoftwareWingetItem -CatalogEntry $CatalogEntry
}


function Uninstall-WouSoftwareItems {
    <#
      Disinstallazione MULTIPLA (batch) - un fallimento su un elemento
      NON deve mai interrompere gli altri (TASK 21B-F §18), stesso
      pattern gia' validato di Install-WouSoftwareItems.
    #>
    param([Parameter(Mandatory = $true)][object[]]$CatalogEntries)

    $results = @()
    foreach ($entry in $CatalogEntries) {
        try {
            $results += (Uninstall-WouSoftwareItem -CatalogEntry $entry)
        } catch {
            $results += (New-WouSoftwareUninstallResult -Id $entry.Id -Outcome 'UninstallFailed' -ErrorMessage "Eccezione inattesa: $($_.Exception.Message)")
        }
    }
    return @($results)
}


# ─────────────────────────────────────────────────────────────────────────────
# MICROSOFT PC MANAGER - TASK 1.1-B. Fonte normativa: Install-PCManager.cmd
# (fornito dall'utente) - logica portata in PowerShell WinOpt SENZA
# reinventarla: stessa doppia strategia Get/Set-WinHomeLocation con
# fallback registro, stesso GeoID USA (244), stesso App ID Store
# (9PM860492SZD), stesso comando winget install -e --id ... --accept-
# source-agreements --accept-package-agreements.
#
# App Microsoft Store disponibile SOLO per la regione USA - la GARANZIA
# richiesta esplicitamente e' che la regione geografica dell'utente non
# resti MAI modificata a fine operazione, in NESSUNA circostanza
# (successo, fallimento winget/Store, o eccezione inattesa) - il
# ripristino vive in un blocco finally, mai in un percorso "solo se
# successo".
# ─────────────────────────────────────────────────────────────────────────────

function Get-WouPCManagerInstallStatus {
    <#
      TASK 1.1 RC1 (fix reale): detection MULTI-SOURCE (mai un solo
      identificatore) - Microsoft PC Manager e' un'app Microsoft Store
      (MSIX/AppX). "winget list --id ... --exact" (il percorso standard,
      usato per tutti gli altri pacchetti del catalogo) puo' non trovarla
      se l'app e' stata installata direttamente dallo Store (non tramite
      winget), o se il source msstore non e' correttamente configurato
      sul sistema - un falso "Non installato" reale osservato su Windows.

      Priorita' (fonti autorevoli, mai un'euristica fragile come un
      collegamento/cartella):
        1) AppX/MSIX package identity - la fonte piu' diretta per
           un'app Store, indipendente da winget.
        2) winget exact (stesso Reader gia' validato per tutto il resto
           del catalogo) - fallback.
      "Installed" se UNA QUALUNQUE fonte autorevole conferma la presenza.
      Logging esplicito di ogni fonte, cosi' su Windows reale si vede
      immediatamente quale detection ha funzionato.
    #>
    param([string]$WingetId = '9PM860492SZD', [string]$AppxNamePattern = 'PCManager|MicrosoftPCManager')

    $appxResult = 'Unknown'
    try {
        $appx = @(Get-AppxPackage -ErrorAction SilentlyContinue | Where-Object { $_.Name -match $AppxNamePattern -or $_.PackageFullName -match $AppxNamePattern })
        if ($appx.Count -eq 0) {
            # -AllUsers puo' richiedere privilegi elevati - un fallimento
            # qui non deve mai far crollare la detection, solo lasciare
            # il risultato del primo tentativo.
            try {
                $appxAllUsers = @(Get-AppxPackage -AllUsers -ErrorAction SilentlyContinue | Where-Object { $_.Name -match $AppxNamePattern -or $_.PackageFullName -match $AppxNamePattern })
                if ($appxAllUsers.Count -gt 0) { $appx = $appxAllUsers }
            } catch { }
        }
        $appxResult = if ($appx.Count -gt 0) { 'Installed' } else { 'NotInstalled' }
    } catch {
        $appxResult = 'Unknown'
    }

    $wingetResult = Get-WouWingetInstallStatus -WingetId $WingetId

    $final = if ($appxResult -eq 'Installed' -or $wingetResult -eq 'Installed') {
        'Installed'
    } elseif ($appxResult -eq 'NotInstalled' -and $wingetResult -eq 'NotInstalled') {
        'NotInstalled'
    } else {
        'Unknown'
    }

    # Logging DIFENSIVO - mai un crash della detection per un problema di
    # logging (Write-WouLog richiede -LogsRoot obbligatorio; se
    # $Script:WOU_LOGS_ROOT non fosse disponibile in questo contesto, il
    # risultato della detection resta comunque valido).
    try {
        if ($Script:WOU_LOGS_ROOT -and (Get-Command Write-WouLog -ErrorAction SilentlyContinue)) {
            Write-WouLog -LogsRoot $Script:WOU_LOGS_ROOT -Level 'INFO' -Message "PCMANAGER_DETECT_APPX=$appxResult"
            Write-WouLog -LogsRoot $Script:WOU_LOGS_ROOT -Level 'INFO' -Message "PCMANAGER_DETECT_WINGET=$wingetResult"
            Write-WouLog -LogsRoot $Script:WOU_LOGS_ROOT -Level 'INFO' -Message "PCMANAGER_DETECT_REGISTRY=NotChecked"
            Write-WouLog -LogsRoot $Script:WOU_LOGS_ROOT -Level 'INFO' -Message "PCMANAGER_FINAL_STATUS=$final"
        }
    } catch { }

    return $final
}


function Get-WouPCManagerHomeGeoId {
    <#
      Legge il GeoID corrente della "Regione geografica" (Impostazioni
      internazionali di Windows) - stessa doppia strategia della fonte
      (Get-WinHomeLocation, fallback al registro se il cmdlet non e'
      disponibile). Ritorna $null se ENTRAMBE le strategie falliscono,
      mai un valore inventato - un GeoID sconosciuto non va MAI
      assunto/forzato a un default.
    #>
    try {
        return (Get-WinHomeLocation).GeoId
    } catch {
        try {
            return (Get-ItemProperty -Path 'HKCU:\Control Panel\International\Geo' -Name Nation -ErrorAction Stop).Nation
        } catch {
            return $null
        }
    }
}


function Set-WouPCManagerHomeGeoId {
    <# Imposta il GeoID - stessa doppia strategia della fonte
       (Set-WinHomeLocation, fallback al registro). Ritorna $true/$false,
       mai un'eccezione che interromperebbe il chiamante. #>
    param([Parameter(Mandatory = $true)]$GeoId)
    try {
        Set-WinHomeLocation -GeoId $GeoId
        return $true
    } catch {
        try {
            Set-ItemProperty -Path 'HKCU:\Control Panel\International\Geo' -Name Nation -Type String -Value $GeoId -ErrorAction Stop
            return $true
        } catch {
            return $false
        }
    }
}


function Install-WouPCManagerItem {
    <#
      Sequenza (fonte: Install-PCManager.cmd, TASK 1.1-B):
        1) check-then-act: se GIA' installato, ritorna AlreadyInstalled
           SENZA toccare la regione (mai un cambio di regione non
           necessario).
        2) legge il GeoID ORIGINALE - se NON leggibile con certezza, si
           FERMA qui (mai un tentativo "al buio" che rischierebbe di
           lasciare la regione in uno stato sconosciuto in caso di
           successivo fallimento del ripristino).
        3) imposta temporaneamente GeoID USA (244), aggiorna le sorgenti
           winget, installa (winget install -e --id 9PM860492SZD).
        4) verifica REALMENTE l'installazione (mai un successo dichiarato
           sulla sola base del codice di uscita).
        5) IN OGNI CASO (successo, fallimento, eccezione), il blocco
           finally ripristina il GeoID ORIGINALE - garanzia richiesta
           esplicitamente, mai una regione lasciata modificata.
    #>
    param([Parameter(Mandatory = $true)]$CatalogEntry)

    $id = $CatalogEntry.Id
    $wingetId = $CatalogEntry.WingetId
    $usGeoId = 244

    if (-not (Test-WouWingetAvailable)) {
        return New-WouSoftwareInstallResult -Id $id -Outcome 'NotAvailable' -ErrorMessage 'winget non disponibile su questo sistema.'
    }

    $preStatus = Get-WouPCManagerInstallStatus -WingetId $wingetId
    if ($preStatus -eq 'Installed') {
        return New-WouSoftwareInstallResult -Id $id -Outcome 'AlreadyInstalled'
    }

    $originalGeoId = Get-WouPCManagerHomeGeoId
    if ($null -eq $originalGeoId) {
        return New-WouSoftwareInstallResult -Id $id -Outcome 'Failed' -ErrorMessage "Impossibile leggere la regione geografica corrente - installazione NON tentata, per non rischiare di lasciare la regione in uno stato sconosciuto."
    }

    $regionChanged = $false
    try {
        $regionChanged = Set-WouPCManagerHomeGeoId -GeoId $usGeoId
        if (-not $regionChanged) {
            return New-WouSoftwareInstallResult -Id $id -Outcome 'Failed' -ErrorMessage "Impossibile impostare temporaneamente la regione USA - installazione non tentata."
        }

        try { & winget.exe source update 2>&1 | Out-Null } catch { }

        $output = & winget.exe install -e --id $wingetId --accept-source-agreements --accept-package-agreements --disable-interactivity 2>&1
        $exitCode = $LASTEXITCODE
        $text = ($output | Out-String)

        if ($exitCode -eq 3010) {
            return New-WouSoftwareInstallResult -Id $id -Outcome 'RebootRequired' -ExitCode $exitCode
        }

        # Verify SEMPRE - mai un successo dichiarato sulla sola base del
        # codice di uscita (stesso principio del resto del backend) -
        # detection multi-source (AppX + winget).
        $postStatus = Get-WouPCManagerInstallStatus -WingetId $wingetId
        if ($postStatus -eq 'Installed') {
            return New-WouSoftwareInstallResult -Id $id -Outcome 'Installed' -ExitCode $exitCode
        }
        $failMsg = if ($exitCode -ne 0) { $text.Trim() } else { 'Codice di uscita 0 ma il pacchetto non risulta installato alla riverifica.' }
        return New-WouSoftwareInstallResult -Id $id -Outcome 'Failed' -ExitCode $exitCode -ErrorMessage $failMsg
    } catch {
        return New-WouSoftwareInstallResult -Id $id -Outcome 'Failed' -ErrorMessage $_.Exception.Message
    } finally {
        # GARANZIA (TASK 1.1-B, requisito esplicito): il ripristino
        # avviene SEMPRE se la regione e' stata realmente cambiata sopra
        # - indipendentemente da successo/fallimento/eccezione. Mai una
        # regione lasciata modificata a fine operazione.
        if ($regionChanged) {
            Set-WouPCManagerHomeGeoId -GeoId $originalGeoId | Out-Null
        }
    }
}


# ─────────────────────────────────────────────────────────────────────────────
# ARTCRAFT LAUNCHER - TASK 3.4.0
# Il Launcher ufficiale della suite ArtCraft (WordCraft, GridCraft, DeckCraft,
# PdfCraft, PhotoCraft) non ha un pacchetto ufficiale su winget, ma e'
# distribuito come MSI ufficiale su GitHub Releases (storytold/craft-launcher).
# WinOpt NON include l'installer nel proprio ZIP (resta leggerissimo): lo
# scarica on-demand solo quando l'utente lo seleziona, verificando che l'URL
# appartenga rigorosamente a github.com/storytold/craft-launcher/releases/download,
# oppure usa un MSI offline opzionale se presente in Software\Local\.
# ─────────────────────────────────────────────────────────────────────────────

function Get-WouArtCraftUninstallEntry {
    <# Legge la voce Uninstall del registro per 'ArtCraft Launcher'. #>
    $roots = @(
        'HKLM:\SOFTWARE\Microsoft\Windows\CurrentVersion\Uninstall\*'
        'HKLM:\SOFTWARE\WOW6432Node\Microsoft\Windows\CurrentVersion\Uninstall\*'
        'HKCU:\SOFTWARE\Microsoft\Windows\CurrentVersion\Uninstall\*'
    )
    foreach ($r in $roots) {
        try {
            $hit = Get-ItemProperty -Path $r -ErrorAction SilentlyContinue | Where-Object {
                ($_.PSObject.Properties.Name -contains 'DisplayName') -and ($_.DisplayName -like 'ArtCraft Launcher*')
            } | Select-Object -First 1
            if ($hit) { return $hit }
        } catch { }
    }
    return $null
}


function Get-WouArtCraftLauncherInstallStatus {
    <# Ritorna 'Installed' | 'NotInstalled' | 'Unknown'. #>
    try {
        $entry = Get-WouArtCraftUninstallEntry
        if ($entry) { return 'Installed' }
        return 'NotInstalled'
    } catch {
        return 'Unknown'
    }
}


function Get-WouArtCraftLatestReleaseAsset {
    <# Interroga l'API ufficiale GitHub Releases di storytold/craft-launcher e
       seleziona l'asset MSI Windows compatibile con l'architettura corrente. #>
    param([string]$GitHubRepo = 'storytold/craft-launcher')

    [System.Net.ServicePointManager]::SecurityProtocol = [System.Net.SecurityProtocolType]::Tls12
    $apiUrl = "https://api.github.com/repos/$GitHubRepo/releases/latest"
    $headers = @{ 'User-Agent' = 'WinOpt-SoftwareManager'; 'Accept' = 'application/vnd.github+json' }
    $release = Invoke-RestMethod -Uri $apiUrl -Headers $headers -TimeoutSec 20 -ErrorAction Stop
    if (-not $release -or -not $release.assets) {
        throw "Nessun asset trovato nell'ultima release ufficiale di $GitHubRepo."
    }

    $arch = if ($env:PROCESSOR_ARCHITECTURE -match 'ARM64') { 'arm64' } elseif ([Environment]::Is64BitOperatingSystem) { 'x64' } else { 'x86' }
    $msiAsset = $release.assets | Where-Object { $_.name -match "(?i)windows.*$arch.*\.msi$" } | Select-Object -First 1
    if (-not $msiAsset) {
        $msiAsset = $release.assets | Where-Object { $_.name -match '(?i)windows.*\.msi$' } | Select-Object -First 1
    }
    if (-not $msiAsset) {
        throw "Nessun installer MSI Windows trovato nella release $($release.tag_name) di $GitHubRepo."
    }

    $dlUrl = [string]$msiAsset.browser_download_url
    $allowedPrefix = "https://github.com/$GitHubRepo/releases/download/"
    if (-not $dlUrl.StartsWith($allowedPrefix, [System.StringComparison]::OrdinalIgnoreCase)) {
        throw "URL di download non valido o fuori dal repository ufficiale: $dlUrl"
    }

    return [PSCustomObject]@{
        TagName     = [string]$release.tag_name
        FileName    = [string]$msiAsset.name
        DownloadUrl = $dlUrl
        Size        = [int64]$msiAsset.size
    }
}


function Install-WouArtCraftLauncherItem {
    <#
      Installa ArtCraft Launcher on-demand (MSI ufficiale da GitHub Releases,
      o MSI locale opzionale in Software\Local\). Check-then-act e riverifica
      finale obbligatoria.
    #>
    param([Parameter(Mandatory = $true)]$CatalogEntry)

    $id = $CatalogEntry.Id
    $repo = if ($CatalogEntry.PSObject.Properties.Name -contains 'GitHubRepo' -and $CatalogEntry.GitHubRepo) { $CatalogEntry.GitHubRepo } else { 'storytold/craft-launcher' }

    if ((Get-WouArtCraftLauncherInstallStatus) -eq 'Installed') {
        return New-WouSoftwareInstallResult -Id $id -Outcome 'AlreadyInstalled'
    }

    $tempDir = $null
    try {
        # 1) Supporto opzionale installer locale (es. su chiavetta offline)
        $localMsi = $null
        $localDir = Join-Path (Split-Path $PSScriptRoot -Parent) 'Software\Local'
        if (Test-Path -LiteralPath $localDir) {
            $foundLocal = Get-ChildItem -LiteralPath $localDir -Filter '*artcraft*launcher*.msi' -File -ErrorAction SilentlyContinue | Sort-Object LastWriteTime -Descending | Select-Object -First 1
            if ($foundLocal) { $localMsi = $foundLocal.FullName }
        }

        $msiPath = $localMsi
        if (-not $msiPath) {
            $asset = Get-WouArtCraftLatestReleaseAsset -GitHubRepo $repo
            $tempDir = Join-Path $env:TEMP ("WinOpt_ArtCraft_" + [guid]::NewGuid().ToString('N'))
            New-Item -ItemType Directory -Path $tempDir -Force | Out-Null
            $msiPath = Join-Path $tempDir $asset.FileName

            [System.Net.ServicePointManager]::SecurityProtocol = [System.Net.SecurityProtocolType]::Tls12
            Invoke-WebRequest -Uri $asset.DownloadUrl -OutFile $msiPath -UseBasicParsing -TimeoutSec 120 -ErrorAction Stop

            if (-not (Test-Path -LiteralPath $msiPath) -or (Get-Item -LiteralPath $msiPath).Length -lt 100KB) {
                return New-WouSoftwareInstallResult -Id $id -Outcome 'Failed' -ErrorMessage 'Download installer ArtCraft Launcher incompleto o file non valido.'
            }
        }

        $proc = Start-Process -FilePath 'msiexec.exe' -ArgumentList @('/i', "`"$msiPath`"", '/passive', '/norestart') -Wait -PassThru -ErrorAction Stop
        $exitCode = if ($proc) { [int]$proc.ExitCode } else { -1 }

        if ($exitCode -eq 3010) {
            return New-WouSoftwareInstallResult -Id $id -Outcome 'RebootRequired' -ExitCode $exitCode
        }
        if ($exitCode -eq 0) {
            for ($attempt = 1; $attempt -le 3; $attempt++) {
                if ((Get-WouArtCraftLauncherInstallStatus) -eq 'Installed') {
                    return New-WouSoftwareInstallResult -Id $id -Outcome 'Installed' -ExitCode $exitCode
                }
                if ($attempt -lt 3) { Start-Sleep -Milliseconds 1000 }
            }
            return New-WouSoftwareInstallResult -Id $id -Outcome 'Failed' -ExitCode $exitCode -ErrorMessage 'Installer terminato con codice 0 ma ArtCraft Launcher non risulta rilevato alla riverifica.'
        }

        return New-WouSoftwareInstallResult -Id $id -Outcome 'Failed' -ExitCode $exitCode -ErrorMessage "msiexec terminato con ExitCode=$exitCode."
    } catch {
        return New-WouSoftwareInstallResult -Id $id -Outcome 'Failed' -ErrorMessage $_.Exception.Message
    } finally {
        if ($tempDir -and (Test-Path -LiteralPath $tempDir)) {
            Remove-Item -LiteralPath $tempDir -Recurse -Force -ErrorAction SilentlyContinue
        }
    }
}


function Uninstall-WouArtCraftLauncherItem {
    <# Disinstalla ArtCraft Launcher usando il ProductCode MSI letto dal registro
       Uninstall reale, poi riverifica. #>
    param([Parameter(Mandatory = $true)]$CatalogEntry)

    $id = $CatalogEntry.Id
    $entry = Get-WouArtCraftUninstallEntry
    if (-not $entry) {
        return New-WouSoftwareUninstallResult -Id $id -Outcome 'NotInstalled'
    }

    $uninst = [string]$entry.UninstallString
    if ($uninst -notmatch '(\{[0-9A-Fa-f-]{36}\})') {
        return New-WouSoftwareUninstallResult -Id $id -Outcome 'NonRemovable' -ErrorMessage "ProductCode MSI non trovato nella voce Uninstall: $uninst"
    }
    $productCode = $Matches[1]

    try {
        $proc = Start-Process -FilePath 'msiexec.exe' -ArgumentList @('/x', $productCode, '/passive', '/norestart') -Wait -PassThru -ErrorAction Stop
        $exitCode = if ($proc) { [int]$proc.ExitCode } else { -1 }
        if ($exitCode -eq 3010) {
            return New-WouSoftwareUninstallResult -Id $id -Outcome 'RebootRequired' -ExitCode $exitCode
        }
        for ($attempt = 1; $attempt -le 3; $attempt++) {
            if ((Get-WouArtCraftLauncherInstallStatus) -eq 'NotInstalled') {
                return New-WouSoftwareUninstallResult -Id $id -Outcome 'Removed' -ExitCode $exitCode
            }
            if ($attempt -lt 3) { Start-Sleep -Milliseconds 1000 }
        }
        return New-WouSoftwareUninstallResult -Id $id -Outcome 'StillInstalled' -ExitCode $exitCode -ErrorMessage "msiexec /x terminato (ExitCode=$exitCode) ma ArtCraft Launcher risulta ancora installato."
    } catch {
        return New-WouSoftwareUninstallResult -Id $id -Outcome 'UninstallFailed' -ErrorMessage $_.Exception.Message
    }
}


function Invoke-WouSoftwareUpgradeAll {
    <# TASK 3.4.0 - Aggiorna i pacchetti winget installati (manuale, mai automatico). #>
    if (-not (Test-WouWingetAvailable)) {
        return [PSCustomObject]@{ Outcome = 'NotAvailable'; ExitCode = $null; Output = 'winget non disponibile su questo sistema.' }
    }
    try {
        $out = & winget.exe upgrade --all --source winget --silent --accept-package-agreements --accept-source-agreements --disable-interactivity 2>&1
        $code = $LASTEXITCODE
        $text = ($out | Out-String).Trim()
        $outcome = if ($code -eq 0) { 'Success' } elseif ($code -eq 3010) { 'RebootRequired' } else { 'Partial' }
        return [PSCustomObject]@{ Outcome = $outcome; ExitCode = $code; Output = $text }
    } catch {
        return [PSCustomObject]@{ Outcome = 'Failed'; ExitCode = $null; Output = $_.Exception.Message }
    }
}
