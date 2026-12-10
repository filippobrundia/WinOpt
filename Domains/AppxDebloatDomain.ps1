#Requires -Version 5.1
<#
  WinOpt - Domains\AppxDebloatDomain.ps1

  TASK 3.1 delta - Broad AppX debloat, di ritorno dentro WinOpt dopo
  l'esclusione della 3.0. Fonte ESCLUSIVA della blacklist:
  WINOPT_2_5_6_LEGACY_DATA_EXTRACT.md sezione 1 ("Broad AppX debloat -
  elenco reale 01_BASELINE"), estratta a sua volta dal pacchetto reale
  WinOpt 2.5.6 - nessun pattern inventato o aggiunto qui.

  Decisione 3.1 (CLAUDE_PROMPT_WINOPT_3_1_DELTA.md):
  - remove BY DEFAULT delle AppX opzionali/non essenziali, niente decine
    di checkbox;
  - assente = PASS (AlreadyRemoved), indipendentemente da chi l'abbia
    rimossa (Rufus, WinOpt, Windows, l'utente);
  - NESSUN rollback generico promesso - rimuovere un'app non e' un
    "toggle" reversibile come una chiave di registro, e promettere un
    Revert qui sarebbe disonesto (reinstallare un AppX rimosso richiede
    la sorgente originale, non sempre disponibile/verificabile). Questo
    dominio NON usa AdoptionStore/RestoreEngine - stesso pattern gia'
    in uso da Domains\SoftwareManager.ps1 (azione diretta, Outcome
    strutturato, mai un Revert promesso per un'installazione/rimozione
    software);
  - protezione STRUTTURALE, non a discrezione del pattern del singolo
    utente: Store, Edge, WebView2, Defender, Windows Update, App
    Installer/winget, framework/runtime AppX, componenti strutturali
    Windows non sono MAI candidati alla rimozione, verificato ad ogni
    chiamata indipendentemente da cosa contiene il catalogo;
  - pochi FEATURE PACK opzionali (Gaming, Phone/Cross-device, Remote
    Assistance), mai rimossi di default - l'utente li rimuove solo se
    vuole, coerenti con app che una minoranza reale usa attivamente.
#>

Set-StrictMode -Version Latest


# ─────────────────────────────────────────────────────────────────────────────
# PROTEZIONE STRUTTURALE - MAI rimovibili da questo dominio, a prescindere
# da qualunque voce del catalogo. Verificata ad ogni chiamata di rimozione,
# non solo in fase di costruzione della tabella.
# ─────────────────────────────────────────────────────────────────────────────
$Script:WOU_APPX_PROTECTED_PATTERNS = @(
    'Microsoft.WindowsStore*'
    'Microsoft.StorePurchaseApp*'
    'Microsoft.MicrosoftEdge*'
    'Microsoft.Edge*'
    '*WebView2*'
    'Microsoft.SecHealthUI*'
    'Windows.SecHealthUI*'
    'Microsoft.DesktopAppInstaller*'
    'Microsoft.WindowsTerminal*'
    'Microsoft.WindowsCalculator*'
    'Microsoft.NET.Native*'
    'Microsoft.VCLibs*'
    'Microsoft.UI.Xaml*'
    'Microsoft.WindowsAppRuntime*'
    'Microsoft.Windows.Photos*'
)


function Test-WouAppxPatternProtected {
    <# Vero se il pattern candidato alla rimozione corrisponde (anche
       parzialmente, per prudenza) a un pattern protetto. Confronto
       testuale semplice sul prefisso del pattern, non un match Appx
       reale - basta a impedire che un pattern del catalogo protegga
       accidentalmente Store/Edge/WebView2/Defender/Update/winget/
       framework. #>
    param([Parameter(Mandatory = $true)][string]$Pattern)
    foreach ($protectedPattern in $Script:WOU_APPX_PROTECTED_PATTERNS) {
        $protectedPrefix = $protectedPattern.TrimEnd('*')
        $candidatePrefix = $Pattern.TrimEnd('*')
        if ($candidatePrefix -like "$protectedPrefix*" -or $protectedPrefix -like "$candidatePrefix*") {
            return $true
        }
    }
    return $false
}


function Get-WouAppxDebloatCatalogRawTable {
    <#
      Fonte: WINOPT_2_5_6_LEGACY_DATA_EXTRACT.md sezione 1, verbatim.
      FeaturePack = 'Core' (rimossa di default) oppure il nome del
      feature pack opzionale (mai rimossa di default, richiede
      selezione esplicita dell'utente).
    #>
    return @(
        [PSCustomObject]@{ Name = 'Xbox App';                Pattern = 'Microsoft.XboxApp*';                          FeaturePack = 'Gaming' }
        [PSCustomObject]@{ Name = 'Gaming App';               Pattern = 'Microsoft.GamingApp*';                        FeaturePack = 'Gaming' }
        [PSCustomObject]@{ Name = 'Xbox Game Bar Overlay';    Pattern = 'Microsoft.XboxGamingOverlay*';                FeaturePack = 'Gaming' }
        [PSCustomObject]@{ Name = 'Xbox Game Overlay';        Pattern = 'Microsoft.XboxGameOverlay*';                  FeaturePack = 'Gaming' }
        [PSCustomObject]@{ Name = 'Xbox Speech Overlay';      Pattern = 'Microsoft.XboxSpeechToTextOverlay*';          FeaturePack = 'Gaming' }

        [PSCustomObject]@{ Name = 'WebExperience / Widgets';  Pattern = 'MicrosoftWindows.Client.WebExperience*';      FeaturePack = 'Core' }
        [PSCustomObject]@{ Name = 'Widgets (Windows)';        Pattern = 'Microsoft.WindowsWidgets*';                   FeaturePack = 'Core' }
        [PSCustomObject]@{ Name = 'Copilot';                  Pattern = 'Microsoft.Copilot*';                          FeaturePack = 'Core' }
        [PSCustomObject]@{ Name = 'Office Hub (Microsoft 365)'; Pattern = 'Microsoft.MicrosoftOfficeHub*';             FeaturePack = 'Core' }
        [PSCustomObject]@{ Name = 'Teams (consumer)';         Pattern = 'MicrosoftTeams*';                             FeaturePack = 'Core' }
        [PSCustomObject]@{ Name = 'Teams (consumer, MSTeams)'; Pattern = 'MSTeams*';                                   FeaturePack = 'Core' }

        [PSCustomObject]@{ Name = 'Phone Link';               Pattern = 'Microsoft.YourPhone*';                        FeaturePack = 'Phone/Cross-device' }
        [PSCustomObject]@{ Name = 'CrossDevice';              Pattern = 'MicrosoftWindows.CrossDevice*';               FeaturePack = 'Phone/Cross-device' }

        [PSCustomObject]@{ Name = 'Get Help';                 Pattern = 'Microsoft.GetHelp*';                          FeaturePack = 'Remote Assistance' }
        [PSCustomObject]@{ Name = 'QuickAssist';              Pattern = 'MicrosoftCorporationII.QuickAssist*';         FeaturePack = 'Remote Assistance' }

        [PSCustomObject]@{ Name = 'Get Started';              Pattern = 'Microsoft.Getstarted*';                       FeaturePack = 'Core' }
        [PSCustomObject]@{ Name = 'Feedback Hub';             Pattern = 'Microsoft.WindowsFeedbackHub*';               FeaturePack = 'Core' }
        [PSCustomObject]@{ Name = 'People';                   Pattern = 'Microsoft.People*';                           FeaturePack = 'Core' }
        [PSCustomObject]@{ Name = 'Solitaire';                Pattern = 'Microsoft.MicrosoftSolitaireCollection*';     FeaturePack = 'Core' }
        [PSCustomObject]@{ Name = 'Groove Music';             Pattern = 'Microsoft.ZuneMusic*';                        FeaturePack = 'Core' }
        [PSCustomObject]@{ Name = 'Movies & TV';              Pattern = 'Microsoft.ZuneVideo*';                        FeaturePack = 'Core' }
        [PSCustomObject]@{ Name = 'Clipchamp';                Pattern = 'Clipchamp.Clipchamp*';                        FeaturePack = 'Core' }
        [PSCustomObject]@{ Name = 'Bing News';                Pattern = 'Microsoft.BingNews*';                         FeaturePack = 'Core' }
        [PSCustomObject]@{ Name = 'Bing Weather';             Pattern = 'Microsoft.BingWeather*';                      FeaturePack = 'Core' }
        [PSCustomObject]@{ Name = 'Maps';                     Pattern = 'Microsoft.WindowsMaps*';                      FeaturePack = 'Core' }
        [PSCustomObject]@{ Name = 'Outlook (New)';            Pattern = 'Microsoft.OutlookForWindows*';                FeaturePack = 'Core' }
        [PSCustomObject]@{ Name = 'Outlook (Office)';         Pattern = 'Microsoft.Office.Outlook*';                   FeaturePack = 'Core' }
        [PSCustomObject]@{ Name = 'Power Automate';           Pattern = '*PowerAutomate*';                             FeaturePack = 'Core' }
        [PSCustomObject]@{ Name = 'Power Automate (MS)';      Pattern = 'Microsoft.PowerAutomate*';                    FeaturePack = 'Core' }
        [PSCustomObject]@{ Name = 'Bing Search';              Pattern = 'Microsoft.BingSearch*';                       FeaturePack = 'Core' }
        [PSCustomObject]@{ Name = 'Bing Apps (altri)';        Pattern = 'Microsoft.Bing*';                             FeaturePack = 'Core' }
        [PSCustomObject]@{ Name = 'Microsoft Family';         Pattern = '*MicrosoftFamily*';                           FeaturePack = 'Core' }
        [PSCustomObject]@{ Name = 'Family Safety';            Pattern = '*FamilySafety*';                              FeaturePack = 'Core' }
        [PSCustomObject]@{ Name = 'Family (Corp)';            Pattern = 'MicrosoftCorporationII.MicrosoftFamily*';     FeaturePack = 'Core' }
        [PSCustomObject]@{ Name = 'LinkedIn';                 Pattern = '*LinkedIn*';                                  FeaturePack = 'Core' }
        [PSCustomObject]@{ Name = 'LinkedIn (publisher)';     Pattern = '7EE7776C.LinkedIn*';                          FeaturePack = 'Core' }
        [PSCustomObject]@{ Name = 'WhatsApp';                 Pattern = '*WhatsApp*';                                  FeaturePack = 'Core' }
        [PSCustomObject]@{ Name = 'WhatsApp (publisher)';     Pattern = '5319275A.WhatsAppDesktop*';                   FeaturePack = 'Core' }
        [PSCustomObject]@{ Name = 'Dev Home';                 Pattern = 'Microsoft.Windows.DevHome*';                  FeaturePack = 'Core' }
        [PSCustomObject]@{ Name = 'Sticky Notes';             Pattern = 'Microsoft.MicrosoftStickyNotes*';             FeaturePack = 'Core' }

        # ── Delta ULTRA reale (WINOPT_2_5_6_LEGACY_DATA_EXTRACT.md
        # sezione 2) - il solo aggiuntivo reale rispetto al baseline
        # sopra e' Microsoft.Todos*, tutti gli altri gia' coperti. ──────
        [PSCustomObject]@{ Name = 'Microsoft To Do';          Pattern = 'Microsoft.Todos*';                            FeaturePack = 'Core' }
    )
}


function Get-WouAppxDebloatDefaultCatalog {
    <# Solo le voci Core (rimosse di default) - i feature pack opzionali
       restano fuori finche' l'utente non li seleziona esplicitamente
       (nessun meccanismo di selezione in questa versione: WinOpt applica
       solo Core, i feature pack sono un delta futuro se richiesto). #>
    return @(Get-WouAppxDebloatCatalogRawTable | Where-Object { $_.FeaturePack -eq 'Core' })
}


function Get-WouAppxPackageStatus {
    <# Vero se il pattern e' presente come pacchetto installato (per
       qualunque utente) O come pacchetto provisioned (per i nuovi
       utenti futuri) - un'app puo' essere assente per l'utente
       corrente ma ancora provisioned, e viceversa; "presente" qui
       significa "presente in almeno una delle due forme". #>
    param([Parameter(Mandatory = $true)][string]$Pattern)
    try {
        $installed = @(Get-AppxPackage -AllUsers -Name $Pattern -ErrorAction SilentlyContinue)
        $provisioned = @(Get-AppxProvisionedPackage -Online -ErrorAction SilentlyContinue | Where-Object { $_.PackageName -like $Pattern })
        $present = ($installed.Count -gt 0) -or ($provisioned.Count -gt 0)
        return [PSCustomObject]@{ Status = 'Found'; Present = $present; InstalledCount = $installed.Count; ProvisionedCount = $provisioned.Count; ErrorMessage = $null }
    } catch {
        return [PSCustomObject]@{ Status = 'ReadError'; Present = $null; InstalledCount = 0; ProvisionedCount = 0; ErrorMessage = $_.Exception.Message }
    }
}


function New-WouAppxRemoveResult {
    param(
        [Parameter(Mandatory = $true)][string]$Name,
        [Parameter(Mandatory = $true)][string]$Pattern,
        [Parameter(Mandatory = $true)][ValidateSet('Removed', 'AlreadyRemoved', 'Failed', 'Protected', 'ReadError')][string]$Outcome,
        [string]$ErrorMessage = $null
    )
    return [PSCustomObject]@{ Name = $Name; Pattern = $Pattern; Outcome = $Outcome; ErrorMessage = $ErrorMessage }
}


function Remove-WouAppxByPattern {
    <#
      Check-then-act, Verify post-azione (stesso principio gia' validato
      in Install-WouSoftwareWingetItem): legge lo stato PRIMA (assente
      = AlreadyRemoved immediato, mai un tentativo di rimozione
      superfluo), rimuove SOLO se presente, poi RILEGGE per confermare -
      mai un successo dichiarato sulla sola assenza di eccezioni.
      Protezione strutturale verificata qui, non solo a monte nel
      catalogo - un pattern protetto non viene MAI toccato anche se
      qualcuno lo passasse direttamente a questa funzione.
    #>
    param(
        [Parameter(Mandatory = $true)][string]$Name,
        [Parameter(Mandatory = $true)][string]$Pattern
    )

    if (Test-WouAppxPatternProtected -Pattern $Pattern) {
        return New-WouAppxRemoveResult -Name $Name -Pattern $Pattern -Outcome 'Protected' -ErrorMessage 'Pattern strutturalmente protetto - mai rimosso da questo dominio.'
    }

    $preStatus = Get-WouAppxPackageStatus -Pattern $Pattern
    if ($preStatus.Status -ne 'Found') {
        return New-WouAppxRemoveResult -Name $Name -Pattern $Pattern -Outcome 'ReadError' -ErrorMessage $preStatus.ErrorMessage
    }
    if (-not $preStatus.Present) {
        return New-WouAppxRemoveResult -Name $Name -Pattern $Pattern -Outcome 'AlreadyRemoved'
    }

    try {
        Get-AppxPackage -AllUsers -Name $Pattern -ErrorAction SilentlyContinue | ForEach-Object {
            Remove-AppxPackage -Package $_.PackageFullName -AllUsers -ErrorAction Stop
        }
        Get-AppxProvisionedPackage -Online -ErrorAction SilentlyContinue | Where-Object { $_.PackageName -like $Pattern } | ForEach-Object {
            Remove-AppxProvisionedPackage -Online -PackageName $_.PackageName -ErrorAction Stop | Out-Null
        }
    } catch {
        return New-WouAppxRemoveResult -Name $Name -Pattern $Pattern -Outcome 'Failed' -ErrorMessage $_.Exception.Message
    }

    $postStatus = Get-WouAppxPackageStatus -Pattern $Pattern
    if ($postStatus.Status -eq 'Found' -and -not $postStatus.Present) {
        return New-WouAppxRemoveResult -Name $Name -Pattern $Pattern -Outcome 'Removed'
    }
    return New-WouAppxRemoveResult -Name $Name -Pattern $Pattern -Outcome 'Failed' -ErrorMessage 'Comando di rimozione completato senza eccezioni, ma il pacchetto risulta ancora presente alla riverifica.'
}


function Invoke-WouAppxDebloat {
    <#
      Applica il debloat Core (default) a tutto il catalogo - ogni voce
      passa da Remove-WouAppxByPattern (check-then-act, Verify, mai un
      rollback promesso). Ritorna un riepilogo aggregato oltre ai
      risultati per singola voce, per la scrittura in History/GUI.
    #>
    $catalog = Get-WouAppxDebloatDefaultCatalog
    $results = @($catalog | ForEach-Object { Remove-WouAppxByPattern -Name $_.Name -Pattern $_.Pattern })

    $summary = [PSCustomObject]@{
        Total          = $results.Count
        Removed        = @($results | Where-Object Outcome -eq 'Removed').Count
        AlreadyRemoved = @($results | Where-Object Outcome -eq 'AlreadyRemoved').Count
        Failed         = @($results | Where-Object Outcome -eq 'Failed').Count
        ReadError      = @($results | Where-Object Outcome -eq 'ReadError').Count
        Protected      = @($results | Where-Object Outcome -eq 'Protected').Count
    }

    return [PSCustomObject]@{ Results = $results; Summary = $summary }
}
