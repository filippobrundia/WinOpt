#Requires -Version 5.1
<#
  WinOpt Unificata - Domains\Baseline01Domain.ps1
  TASK 10 - Migrazione reale di 01_BASELINE

  Fonte normativa: Specifica Architetturale WinOpt Unificata v2.2 (FREEZE);
  Core\PolicyEngine.ps1 (matrice Managed/Unmanaged); Core\VerifyEngine.ps1
  (marcatore NotPresent, TASK 9); Domains\WindowsBaselineDomain.ps1 (pattern
  generico validato dal LIVE test reale del TASK 9 - riusato qui SENZA
  modifiche: nessuna primitiva di registro reimplementata).

  QUESTO FILE NON E' CORE, vive in Domains\. Dot-sorge
  WindowsBaselineDomain.ps1 per riusare Get-WouRegistryValueRaw,
  Set-WouRegistryValue, Remove-WouRegistryValue, New-WouRegistryDomainAccessors,
  Get-WouManifestEntry - tutte GIA' validate dal pilota TASK 9 (LIVE
  Success/Success reale). Questo file aggiunge SOLO dati (il manifest) e la
  costruzione dello schema a tre profili - zero logica nuova di
  lettura/scrittura registro.

  SCOPE: manifest REALE del dominio 01_BASELINE - 50 proprieta', tutte
  Registry-based, reversibili, verificabili, senza reboot obbligatorio per
  la SCRITTURA (alcune richiedono logoff/riavvio per l'effetto pratico -
  segnalato dove pertinente, mai bloccante per Apply/Verify), estratte
  ESCLUSIVAMENTE dai due MASTER congelati (WinOpt RyzenBuild v20.15 per il
  profilo PERFORMANCE, WinOpt 2.5.8 BASE per BALANCED, WinOpt 2.5.8
  10_ULTRA_ADDON per AGGRESSIVE) - nessun tweak nuovo inventato.


  ═══════════════════════════════════════════════════════════════════════
  ESCLUSIONI ESPLICITE (segnalate, non semplicemente omesse)
  ═══════════════════════════════════════════════════════════════════════

  - Windows Update (Active Hours, NoAutoRebootWithLoggedOnUsers,
    ExcludeWUDriversInQualityUpdate): presenti in entrambi i MASTER ma
    esclusi per esplicita indicazione del TASK 10 ("Windows Update
    complesso") - meritano un modulo dedicato, con la logica di
    validazione (range Active Hours, ecc.) che i MASTER gia' dimostrano
    necessaria e che qui sarebbe fuori posto.
  - DNS over HTTPS / adapter DNS (EnableAutoDoh, DoH templates, DNS
    primario su adapter): esclusi, dominio "rete/TCP".
  - Pagefile, Power Plan, Hibernate: esclusi esplicitamente dal TASK 10
    (pagefile, power tuning avanzato).
  - AllowNewsAndInterests (HKLM, policy macchina per i Widget/feed):
    ESISTE nei MASTER ed e' un meccanismo tecnicamente diverso e piu'
    affidabile (Group Policy machine-wide) rispetto al controllo utente
    Explorer\Advanced\TaskbarDa che ha fallito nel TASK 9B - ma la
    decisione presa in quel task ("i Widget saranno affrontati
    separatamente, in un modulo appropriato") riguardava il CONCETTO
    Widget nel suo complesso, non solo quel singolo meccanismo fallito.
    Per rispettarla alla lettera, ANCHE questa policy resta fuori da
    01_BASELINE in questo TASK, deferita allo stesso futuro modulo.
  - Servizi, task pianificati, rimozione AppX: domini specialistici
    esclusi esplicitamente dal TASK 10, coerenti con le esclusioni gia'
    ferme dal TASK 9.
  - 10_SECURITY (SmartScreen, Defender/ASR/CFA): dominio specialistico
    esplicitamente escluso.
  - HAGS (Hardware-accelerated GPU Scheduling): INCLUSA (vedi manifest) -
    e' una singola chiave DWORD, reversibile, non "power tuning" ne'
    "rete"; l'effetto pratico richiede un logoff/riavvio ma la SCRITTURA
    e la VERIFICA del valore di registro sono immediate - coerente con
    "senza reboot obbligatorio" inteso come "l'operazione non richiede
    un riavvio per completarsi", non come "l'effetto e' immediato al 100%"
    (nessuna impostazione Windows basata su policy di sistema lo garantisce
    davvero, nemmeno le voci di telemetria che gia' richiedono un nuovo
    logon per certi servizi).
  - NetworkThrottlingIndex / SystemResponsiveness (Multimedia\SystemProfile):
    INCLUSE nonostante il nome contenga "Network" - sono parametri dello
    scheduler multimediale (priorita' dei processi), non configurazione di
    rete/TCP/IP: non toccano adapter, DNS, firewall o connettivita'. Sono
    gia' trattate come baseline (non come modulo "rete") in ENTRAMBI i
    MASTER. Rinominate con prefisso "Multimedia." invece di "Network." nel
    manifest per evitare l'ambiguita' visiva nel nome, non nel contenuto.


  ═══════════════════════════════════════════════════════════════════════
  TABELLA COMPATTA
  ═══════════════════════════════════════════════════════════════════════

  Per tenere leggibili 50 proprieta', ciascuna riga della tabella usa i
  campi brevi Perf/Bal/Agg: un valore concreto significa "Managed con
  questo valore in questo profilo"; $null significa "Unmanaged in questo
  profilo". Nessuna proprieta' di questo dominio ha mai, legittimamente,
  un Desired value nullo quando Managed (sono tutti DWORD 0/1/2/... o una
  stringa numerica breve) - $null come sentinella "Unmanaged" in questa
  tabella non e' quindi mai ambiguo con un vero valore atteso.
  Get-WouBaseline01DesiredStateSchema espande questa tabella nella forma
  esatta richiesta da PolicyEngine (TASK 5) - non introduce alcuna
  semantica nuova.
#>

Set-StrictMode -Version Latest

. (Join-Path $PSScriptRoot 'WindowsBaselineDomain.ps1')

$Script:WOU_BASELINE01_DOMAIN_NAME = 'WinOpt.01_BASELINE'
$Script:WOU_BASELINE01_PROFILES    = @('PERFORMANCE', 'BALANCED', 'AGGRESSIVE')


function Get-WouBaseline01RawTable {
    <#
      Fonte: WinOpt RyzenBuild v20.15 \Modules\01_BASELINE\APPLY.ps1 (blocco
      REGISTRO: TELEMETRIA/CEIP/CLOUDCONTENT/CONTENTDELIVERYMANAGER/
      ADVERTISING ID/START MENU/BING/INPUT PERSONALIZATION/COPILOT/
      RECALL-AI/ACTIVITY HISTORY/FIND MY DEVICE/CROSS-DEVICE CLIPBOARD/
      LOCK SCREEN CAMERA/SETTINGS SYNC/LOCATION SCRIPTING/GPU HAGS/
      MULTIMEDIA SYSTEMPROFILE), piu' WinOpt 2.5.8 \Modules\10_ULTRA_ADDON\
      APPLY.ps1 (blocco EFFETTI VISIVI) per il profilo AGGRESSIVE.

      Valori PERFORMANCE/BALANCED identici per l'intero blocco privacy/
      telemetria: v20.15 e 2.5.8-BASE applicano esattamente le stesse
      politiche in quell'area (v20 e' un'evoluzione di 258, non una
      suite alternativa) - riflesso fedele della fonte, non una
      semplificazione nostra.
    #>
    $kDC     = 'SOFTWARE\Policies\Microsoft\Windows\DataCollection'
    $kDC2    = 'SOFTWARE\Microsoft\Windows\CurrentVersion\Policies\DataCollection'
    $kCC     = 'SOFTWARE\Policies\Microsoft\Windows\CloudContent'
    $kWER    = 'SOFTWARE\Policies\Microsoft\Windows\Windows Error Reporting'
    $kDO     = 'SOFTWARE\Policies\Microsoft\Windows\DeliveryOptimization'
    $kSQM    = 'SOFTWARE\Policies\Microsoft\SQMClient\Windows'
    $kADV    = 'SOFTWARE\Policies\Microsoft\Windows\AdvertisingInfo'
    $kSrch   = 'SOFTWARE\Policies\Microsoft\Windows\Windows Search'
    $kInp    = 'SOFTWARE\Policies\Microsoft\InputPersonalization'
    $kCop    = 'SOFTWARE\Policies\Microsoft\Windows\WindowsCopilot'
    $kAI     = 'SOFTWARE\Policies\Microsoft\Windows\WindowsAI'
    $kAct    = 'SOFTWARE\Policies\Microsoft\Windows\System'
    $kFMD    = 'SOFTWARE\Policies\Microsoft\FindMyDevice'
    $kSync   = 'SOFTWARE\Policies\Microsoft\Windows\SettingSync'
    $kLoc    = 'SOFTWARE\Policies\Microsoft\Windows\LocationAndSensors'
    $kPerso  = 'SOFTWARE\Policies\Microsoft\Windows\Personalization'
    $kExpPol = 'SOFTWARE\Policies\Microsoft\Windows\Explorer'
    $kSysP   = 'SOFTWARE\Microsoft\Windows NT\CurrentVersion\Multimedia\SystemProfile'
    $kCDM    = 'Software\Microsoft\Windows\CurrentVersion\ContentDeliveryManager'   # HKCU
    $kCopUsr = 'Software\Policies\Microsoft\Windows\WindowsAI'                      # HKCU
    $kGfx    = 'SYSTEM\CurrentControlSet\Control\GraphicsDrivers'
    $kPers   = 'Software\Microsoft\Windows\CurrentVersion\Themes\Personalize'       # HKCU
    $kVFX    = 'Software\Microsoft\Windows\CurrentVersion\Explorer\VisualEffects'   # HKCU
    $kDesk   = 'Control Panel\Desktop'                                             # HKCU
    $kExp    = 'Software\Microsoft\Windows\CurrentVersion\Explorer\Advanced'        # HKCU

    return @(
        # ── Telemetria ──────────────────────────────────────────────────────
        [PSCustomObject]@{ Name='Privacy.AllowTelemetry';              Hive='HKLM'; Path=$kDC;  ValueName='AllowTelemetry';                              RegType='DWord'; ComparisonType='Numeric'; Perf=0; Bal=0; Agg=0; Note='Livello telemetria: Security/Basic (0)' }
        [PSCustomObject]@{ Name='Privacy.AllowTelemetryLegacyPath';    Hive='HKLM'; Path=$kDC2; ValueName='AllowTelemetry';                              RegType='DWord'; ComparisonType='Numeric'; Perf=0; Bal=0; Agg=0; Note='Stesso controllo, percorso legacy letto da alcune build' }
        [PSCustomObject]@{ Name='Privacy.FeedbackNotifications';       Hive='HKLM'; Path=$kDC;  ValueName='DoNotShowFeedbackNotifications';              RegType='DWord'; ComparisonType='Numeric'; Perf=1; Bal=1; Agg=1; Note='Nasconde le richieste di feedback' }
        [PSCustomObject]@{ Name='Privacy.LimitEnhancedDiagnosticData'; Hive='HKLM'; Path=$kDC;  ValueName='LimitEnhancedDiagnosticDataWindowsAnalytics'; RegType='DWord'; ComparisonType='Numeric'; Perf=0; Bal=0; Agg=0; Note='Limita i dati diagnostici avanzati' }
        [PSCustomObject]@{ Name='Privacy.DeviceNameInTelemetry';       Hive='HKLM'; Path=$kDC;  ValueName='AllowDeviceNameInTelemetry';                  RegType='DWord'; ComparisonType='Numeric'; Perf=0; Bal=0; Agg=0; Note='Non invia il nome macchina in telemetria' }
        [PSCustomObject]@{ Name='Privacy.ErrorReporting';              Hive='HKLM'; Path=$kWER; ValueName='Disabled';                                    RegType='DWord'; ComparisonType='Numeric'; Perf=1; Bal=1; Agg=1; Note='Windows Error Reporting disabilitato' }
        [PSCustomObject]@{ Name='Privacy.DeliveryOptimizationMode';    Hive='HKLM'; Path=$kDO;  ValueName='DODownloadMode';                              RegType='DWord'; ComparisonType='Numeric'; Perf=0; Bal=0; Agg=0; Note='Delivery Optimization: solo HTTP, nessun peering P2P' }
        [PSCustomObject]@{ Name='Privacy.CEIP';                        Hive='HKLM'; Path=$kSQM; ValueName='CEIPEnable';                                  RegType='DWord'; ComparisonType='Numeric'; Perf=0; Bal=0; Agg=0; Note='Customer Experience Improvement Program disattivo' }

        # ── CloudContent / Spotlight / Lock screen ──────────────────────────
        [PSCustomObject]@{ Name='CloudContent.ConsumerFeatures';   Hive='HKLM'; Path=$kCC; ValueName='DisableWindowsConsumerFeatures';               RegType='DWord'; ComparisonType='Numeric'; Perf=1; Bal=1; Agg=1; Note='Disattiva installazioni suggerite (app consumer)' }
        [PSCustomObject]@{ Name='CloudContent.CloudOptimizedContent'; Hive='HKLM'; Path=$kCC; ValueName='DisableCloudOptimizedContent';               RegType='DWord'; ComparisonType='Numeric'; Perf=1; Bal=1; Agg=1; Note='Disattiva contenuti ottimizzati dal cloud' }
        [PSCustomObject]@{ Name='CloudContent.LockScreenAppNotifications'; Hive='HKLM'; Path=$kCC; ValueName='DisableLockScreenAppNotifications';    RegType='DWord'; ComparisonType='Numeric'; Perf=1; Bal=1; Agg=1; Note='Notifiche app su lock screen disattive' }
        [PSCustomObject]@{ Name='CloudContent.SpotlightFeatures';  Hive='HKLM'; Path=$kCC; ValueName='DisableWindowsSpotlightFeatures';               RegType='DWord'; ComparisonType='Numeric'; Perf=1; Bal=1; Agg=1; Note='Spotlight disattivato' }
        [PSCustomObject]@{ Name='CloudContent.SpotlightActionCenter'; Hive='HKLM'; Path=$kCC; ValueName='DisableWindowsSpotlightOnActionCenter';       RegType='DWord'; ComparisonType='Numeric'; Perf=1; Bal=1; Agg=1; Note='Spotlight su Centro notifiche disattivato' }
        [PSCustomObject]@{ Name='CloudContent.SpotlightSettings';  Hive='HKLM'; Path=$kCC; ValueName='DisableWindowsSpotlightOnSettings';               RegType='DWord'; ComparisonType='Numeric'; Perf=1; Bal=1; Agg=1; Note='Spotlight su app Impostazioni disattivato' }
        [PSCustomObject]@{ Name='CloudContent.TailoredExperiences'; Hive='HKLM'; Path=$kCC; ValueName='DisableTailoredExperiencesWithDiagnosticData';   RegType='DWord'; ComparisonType='Numeric'; Perf=1; Bal=1; Agg=1; Note='Nessuna esperienza personalizzata da dati diagnostici' }

        # ── ContentDeliveryManager (suggerimenti Start/Store, HKCU) ─────────
        [PSCustomObject]@{ Name='ContentDelivery.SilentInstalledApps';   Hive='HKCU'; Path=$kCDM; ValueName='SilentInstalledAppsEnabled';   RegType='DWord'; ComparisonType='Numeric'; Perf=0; Bal=0; Agg=0; Note='Blocca installazioni silenziose suggerite' }
        [PSCustomObject]@{ Name='ContentDelivery.SystemPaneSuggestions'; Hive='HKCU'; Path=$kCDM; ValueName='SystemPaneSuggestionsEnabled'; RegType='DWord'; ComparisonType='Numeric'; Perf=0; Bal=0; Agg=0; Note='Suggerimenti nel pannello di sistema disattivi' }
        [PSCustomObject]@{ Name='ContentDelivery.PreInstalledApps';      Hive='HKCU'; Path=$kCDM; ValueName='PreInstalledAppsEnabled';      RegType='DWord'; ComparisonType='Numeric'; Perf=0; Bal=0; Agg=0; Note='App preinstallate suggerite disattive' }
        [PSCustomObject]@{ Name='ContentDelivery.OemPreInstalledApps';   Hive='HKCU'; Path=$kCDM; ValueName='OemPreInstalledAppsEnabled';   RegType='DWord'; ComparisonType='Numeric'; Perf=0; Bal=0; Agg=0; Note='App preinstallate OEM suggerite disattive' }

        # ── Advertising ID / Start menu ──────────────────────────────────────
        [PSCustomObject]@{ Name='Privacy.AdvertisingIdPolicy';   Hive='HKLM'; Path=$kADV;    ValueName='DisabledByGroupPolicy';   RegType='DWord'; ComparisonType='Numeric'; Perf=1; Bal=1; Agg=1; Note='Advertising ID disattivato via policy macchina' }
        [PSCustomObject]@{ Name='StartMenu.HideRecommendedSection'; Hive='HKLM'; Path=$kExpPol; ValueName='HideRecommendedSection'; RegType='DWord'; ComparisonType='Numeric'; Perf=1; Bal=1; Agg=1; Note='Nasconde la sezione Consigliati (tile promozionali) nel menu Start' }

        # ── Ricerca solo locale / anti-nag Windows 11 (TASK 3.4.0) ───────────
        # Rimosse le chiavi legacy Windows Search / Cortana (Cortana ritirata,
        # DisableWebSearch/BingSearchEnabled ignorate su Win 11 moderno) e
        # sostituite con la policy reale di Windows 11 22H2-26H2.
        [PSCustomObject]@{ Name='Search.DisableSearchBoxSuggestions'; Hive='HKCU'; Path='Software\Policies\Microsoft\Windows\Explorer'; ValueName='DisableSearchBoxSuggestions'; RegType='DWord'; ComparisonType='Numeric'; Perf=1; Bal=1; Agg=1; Note='Blocca suggerimenti web/Bing/AI nella ricerca Start (ricerca solo locale, Win 11 22H2-26H2)' }
        [PSCustomObject]@{ Name='Privacy.ScoobeSystemSetting';        Hive='HKCU'; Path='Software\Microsoft\Windows\CurrentVersion\UserProfileEngagement'; ValueName='ScoobeSystemSettingEnabled'; RegType='DWord'; ComparisonType='Numeric'; Perf=0; Bal=0; Agg=0; Note='Disattiva la schermata post-update "Completa la configurazione del dispositivo"' }
        [PSCustomObject]@{ Name='StartMenu.AccountNotifications';     Hive='HKCU'; Path=$kExp; ValueName='Start_AccountNotifications'; RegType='DWord'; ComparisonType='Numeric'; Perf=0; Bal=0; Agg=0; Note='Nasconde badge e promemoria backup/account Microsoft nel menu Start' }

        # ── Input personalization ────────────────────────────────────────────
        [PSCustomObject]@{ Name='InputPersonalization.Allow';       Hive='HKLM'; Path=$kInp; ValueName='AllowInputPersonalization';      RegType='DWord'; ComparisonType='Numeric'; Perf=0; Bal=0; Agg=0; Note='Personalizzazione input disattivata' }
        [PSCustomObject]@{ Name='InputPersonalization.RestrictInk'; Hive='HKLM'; Path=$kInp; ValueName='RestrictImplicitInkCollection';   RegType='DWord'; ComparisonType='Numeric'; Perf=1; Bal=1; Agg=1; Note='Raccolta implicita scrittura a mano limitata' }
        [PSCustomObject]@{ Name='InputPersonalization.RestrictText';Hive='HKLM'; Path=$kInp; ValueName='RestrictImplicitTextCollection';  RegType='DWord'; ComparisonType='Numeric'; Perf=1; Bal=1; Agg=1; Note='Raccolta implicita testo digitato limitata' }

        # ── Copilot / Recall-AI ───────────────────────────────────────────────
        [PSCustomObject]@{ Name='Copilot.TurnOff';       Hive='HKLM'; Path=$kCop;    ValueName='TurnOffWindowsCopilot';      RegType='DWord'; ComparisonType='Numeric'; Perf=1; Bal=1; Agg=1; Note='Copilot nascosto dalla UI' }
        [PSCustomObject]@{ Name='Copilot.RemoveAppUser'; Hive='HKCU'; Path=$kCopUsr; ValueName='RemoveMicrosoftCopilotApp'; RegType='DWord'; ComparisonType='Numeric'; Perf=1; Bal=1; Agg=1; Note='Rimuove il pacchetto app Copilot (esteso a tutti e 3 i profili in 3.4.0)' }
        [PSCustomObject]@{ Name='AI.DisableDataAnalysis'; Hive='HKLM'; Path=$kAI;    ValueName='DisableAIDataAnalysis';      RegType='DWord'; ComparisonType='Numeric'; Perf=1; Bal=1; Agg=1; Note='Analisi dati AI disattivata' }
        [PSCustomObject]@{ Name='AI.DisableRecall';       Hive='HKLM'; Path=$kAI;    ValueName='AllowRecallEnablement';      RegType='DWord'; ComparisonType='Numeric'; Perf=0; Bal=0; Agg=0; Note='Windows Recall (24H2+) non abilitabile' }

        # ── Activity History / Cross-device ──────────────────────────────────
        [PSCustomObject]@{ Name='ActivityHistory.EnableFeed';         Hive='HKLM'; Path=$kAct; ValueName='EnableActivityFeed';       RegType='DWord'; ComparisonType='Numeric'; Perf=0; Bal=0; Agg=0; Note='Cronologia attivita'' disattivata' }
        [PSCustomObject]@{ Name='ActivityHistory.PublishActivities';  Hive='HKLM'; Path=$kAct; ValueName='PublishUserActivities';    RegType='DWord'; ComparisonType='Numeric'; Perf=0; Bal=0; Agg=0; Note='Pubblicazione attivita'' utente disattivata' }
        [PSCustomObject]@{ Name='ActivityHistory.UploadActivities';   Hive='HKLM'; Path=$kAct; ValueName='UploadUserActivities';     RegType='DWord'; ComparisonType='Numeric'; Perf=0; Bal=0; Agg=0; Note='Upload attivita'' utente disattivato' }
        [PSCustomObject]@{ Name='ActivityHistory.CrossDeviceClipboard'; Hive='HKLM'; Path=$kAct; ValueName='AllowCrossDeviceClipboard'; RegType='DWord'; ComparisonType='Numeric'; Perf=0; Bal=0; Agg=0; Note='Clipboard cross-device disattivata' }

        # ── Find My Device / Lock screen / Settings Sync / Location ─────────
        [PSCustomObject]@{ Name='FindMyDevice.Allow';              Hive='HKLM'; Path=$kFMD;   ValueName='AllowFindMyDevice';              RegType='DWord'; ComparisonType='Numeric'; Perf=0; Bal=0; Agg=0; Note='Find My Device disattivato' }
        [PSCustomObject]@{ Name='LockScreen.NoCamera';             Hive='HKLM'; Path=$kPerso; ValueName='NoLockScreenCamera';             RegType='DWord'; ComparisonType='Numeric'; Perf=1; Bal=1; Agg=1; Note='Fotocamera da lock screen disattivata' }
        [PSCustomObject]@{ Name='SettingsSync.Disable';            Hive='HKLM'; Path=$kSync;  ValueName='DisableSettingSync';             RegType='DWord'; ComparisonType='Numeric'; Perf=2; Bal=2; Agg=2; Note='Sincronizzazione impostazioni cloud disattivata' }
        [PSCustomObject]@{ Name='SettingsSync.DisableUserOverride'; Hive='HKLM'; Path=$kSync; ValueName='DisableSettingsSyncUserOverride'; RegType='DWord'; ComparisonType='Numeric'; Perf=1; Bal=1; Agg=1; Note='Utente non puo'' riattivare la sync' }
        [PSCustomObject]@{ Name='Location.DisableScripting';       Hive='HKLM'; Path=$kLoc;   ValueName='DisableLocationScripting';       RegType='DWord'; ComparisonType='Numeric'; Perf=1; Bal=1; Agg=1; Note='Accesso location via script/API bloccato (non disattiva il GPS fisico)' }

        # ── GPU (TASK 3.4.0: rimossi Multimedia.NetworkThrottlingIndex e
        #    Multimedia.SystemResponsiveness - residui placebo/rischiosi
        #    senza benefici misurabili su CPU multi-core moderne) ──────────────
        [PSCustomObject]@{ Name='Graphics.HAGS';                      Hive='HKLM'; Path=$kGfx; ValueName='HwSchMode';              RegType='DWord'; ComparisonType='Numeric'; Perf=2;          Bal=$null; Agg=$null; Note='Hardware-accelerated GPU Scheduling - effetto pieno dopo logoff/riavvio (solo PERFORMANCE)' }

        # ── Effetti visivi (fonte: 2.5.8\10_ULTRA_ADDON - solo AGGRESSIVE) ──
        [PSCustomObject]@{ Name='VisualEffects.Transparency';      Hive='HKCU'; Path=$kPers; ValueName='EnableTransparency'; RegType='DWord';  ComparisonType='Numeric'; Perf=$null; Bal=$null; Agg=0;   Note='Trasparenza UI disattivata (solo AGGRESSIVE)' }
        [PSCustomObject]@{ Name='VisualEffects.VisualFXSetting';   Hive='HKCU'; Path=$kVFX;  ValueName='VisualFXSetting';    RegType='DWord';  ComparisonType='Numeric'; Perf=$null; Bal=$null; Agg=2;   Note='Effetti visivi: "Prestazioni migliori" (solo AGGRESSIVE)' }
        [PSCustomObject]@{ Name='VisualEffects.MinAnimate';        Hive='HKCU'; Path=$kDesk; ValueName='MinAnimate';         RegType='String'; ComparisonType='Exact';   Perf=$null; Bal=$null; Agg='0'; Note='Animazioni minimizza/ripristina disattivate (solo AGGRESSIVE)' }
        [PSCustomObject]@{ Name='VisualEffects.TaskbarAnimations'; Hive='HKCU'; Path=$kExp;  ValueName='TaskbarAnimations';  RegType='DWord';  ComparisonType='Numeric'; Perf=$null; Bal=$null; Agg=0;   Note='Animazioni taskbar disattivate (solo AGGRESSIVE)' }

        # ── Widgets / News (TASK 3.1 delta) ──────────────────────────────────
        # Fonte: WINOPT_2_5_6_LEGACY_DATA_EXTRACT.md #3 - policy MACCHINA
        # (HKLM\SOFTWARE\Policies\Microsoft\Dsh), non il valore utente
        # Explorer\Advanced\TaskbarDa gia' dimostrato fallire su Windows
        # reale (permessi negati, vedi WindowsBaselineDomain.ps1 TASK 9B) -
        # stesso principio: nessuna proprieta' ammessa qui che richieda
        # workaround privilegiati (ACL/takeown/SYSTEM), questa e' una
        # normale policy machine-wide scrivibile con permessi admin
        # ordinari. Rimozione FISICA dell'AppX (WindowsWidgets/
        # WebExperience) e' un concetto separato, gestita dal debloat AppX,
        # non da questa policy.
        [PSCustomObject]@{ Name='Widgets.AllowNewsAndInterests'; Hive='HKLM'; Path='SOFTWARE\Policies\Microsoft\Dsh'; ValueName='AllowNewsAndInterests'; RegType='DWord'; ComparisonType='Numeric'; Perf=0; Bal=0; Agg=0; Note='Widgets/News disattivati via policy macchina (target confermato affidabile, TaskbarDa HKCU fallisce su permessi utente ordinari)' }

        # ── Teams consumer - Chat icon (TASK 3.1 delta) ──────────────────────
        # Verificato (ricerca web multi-fonte, settembre 2026): NON esiste
        # una policy scrivibile con permessi admin ordinari che impedisca
        # davvero l'auto-installazione di Teams consumer. La chiave che lo
        # farebbe (ConfigureChatAutoInstall, sotto Communications) e'
        # protetta da ACL TrustedInstaller - modificarla richiederebbe
        # takeown/Set-Acl, esplicitamente vietato dalla stessa decisione
        # architetturale gia' presa per Widgets/TaskbarDa (vedi
        # WindowsBaselineDomain.ps1 TASK 9B: "nessuna proprieta' ammessa
        # nel dominio reale deve richiedere workaround privilegiati").
        # Questa policy (Windows Chat\ChatIcon) e' l'UNICA leva scrivibile
        # in modo affidabile: nasconde l'icona Chat in taskbar, non
        # impedisce l'installazione stessa - patch minima onesta, non un
        # blocco completo. La rimozione FISICA dell'AppX Teams (MSTeams/
        # MicrosoftTeams) resta comunque gestita dal debloat AppX.
        [PSCustomObject]@{ Name='Teams.ChatIconTaskbar'; Hive='HKLM'; Path='SOFTWARE\Policies\Microsoft\Windows\Windows Chat'; ValueName='ChatIcon'; RegType='DWord'; ComparisonType='Numeric'; Perf=3; Bal=3; Agg=3; Note='Icona Chat/Teams consumer nascosta dalla taskbar (3=nascosta) - NON impedisce da sola la reinstallazione AppX, vedi rimozione AppX separata' }
    )
}


function Get-WouBaseline01Manifest {
    <# Vista "manifest piatto" della tabella - la forma richiesta dalla
       fabbrica di accessor generica (Name/Hive/Path/ValueName/RegType/
       ComparisonType), identica a quella del pilota TASK 9. #>
    $rows = Get-WouBaseline01RawTable
    return @($rows | ForEach-Object {
        [PSCustomObject]@{
            Name = $_.Name; Hive = $_.Hive; Path = $_.Path
            ValueName = $_.ValueName; RegType = $_.RegType; ComparisonType = $_.ComparisonType
        }
    })
}


function Get-WouBaseline01DesiredStateSchema {
    <# Espande la tabella compatta Perf/Bal/Agg nella forma esatta richiesta
       da PolicyEngine\New-DomainPolicyPlan (TASK 5): hashtable per
       proprieta', poi per profilo, con ManagementState/Value/ComparisonType
       (Managed) o solo ManagementState (Unmanaged). Nessuna semantica
       nuova: stessa regola gia' usata da
       Get-WouBaselinePilotDesiredStateSchema nel TASK 9, qui applicata a
       tre profili invece di due e letta dalla tabella compatta invece che
       da un campo Desired annidato. #>
    $rows = Get-WouBaseline01RawTable
    $schema = @{}
    foreach ($row in $rows) {
        $perProfile = @{}
        foreach ($profileName in $Script:WOU_BASELINE01_PROFILES) {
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
    return $schema
}
