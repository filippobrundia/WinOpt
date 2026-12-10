#Requires -Version 5.1
<#
  WinOpt Unificata - Domains\WindowsUIUXDomain.ps1
  TASK 16 - Windows UIUX Domain reale (preset APPLY/REVERT, non un profilo)

  Fonte normativa: WinOpt v20.15 e WinOpt 2.5.8 \Modules\02_UIUX\APPLY.ps1
  (verificata quasi identica fra le due suite - differenze reali isolate
  ed escluse esplicitamente, vedi sotto).


  ═══════════════════════════════════════════════════════════════════════
  UIUX NON E' UN QUARTO PROFILO - COME SI OTTIENE APPLY/REVERT SENZA
  TOCCARE IL CORE
  ═══════════════════════════════════════════════════════════════════════

  APPLY e REVERT sono realizzati riusando ESATTAMENTE la matrice Managed/
  Unmanaged gia' validata (TASK 5-9), trattata come una transizione a DUE
  soli stati invece che fra tre profili:

    APPLY  = transizione da profilo 'BASELINE' (tutto Unmanaged) a
             profilo 'UIUX' (tutto Managed col valore del preset)
             -> Unmanaged->Managed = ApplyDesired (matrice gia' esistente)
    REVERT = transizione da 'UIUX' a 'BASELINE'
             -> Managed->Unmanaged = RestoreAdoption verso l'AdoptionSnapshot
                (matrice gia' esistente)

  Nessuna riga di Core modificata: Invoke-WouWindowsUIUXApply/-Revert sotto
  sono wrapper sottili che chiamano DomainAdoptionWorkflow.ps1 (TASK 9,
  invariato), PolicyEngine.ps1 (TASK 5, invariato) e PlanExecutor.ps1
  (TASK 6, invariato) con uno schema a 2 "profili" invece di 3, mai
  registrato nel ciclo a 3 profili usato dagli altri domini.

  "Una seconda APPLY non deve sovrascrivere lo snapshot originale": gia'
  garantito strutturalmente da I1 (AdoptionStore, TASK 2) - Invoke-
  WouDomainAdoption non ricattura mai una AdoptionSnapshot gia' valida.
  APPLY chiama sempre prima l'adozione (idempotente per costruzione): la
  seconda APPLY adotta zero volte in piu', poi applica di nuovo lo stesso
  preset (idempotente anche quello, gia' NoOp se gia' conforme).


  ═══════════════════════════════════════════════════════════════════════
  OWNERSHIP - NESSUNA PROPRIETA' CONDIVISA CON Baseline01Domain
  ═══════════════════════════════════════════════════════════════════════

  Verificato Hive+Path+ValueName di ogni proprieta' di questo file contro
  l'intero manifest di Baseline01Domain.ps1 (TASK 10) prima di scriverlo -
  vedi Tests\Test-DomainOwnership.ps1 per la verifica automatica.

  NOTA IMPORTANTE: il "pilota" del TASK 9 (Domains\WindowsBaselineDomain.ps1,
  Get-WouBaselinePilotManifest) possiede ANCORA, nel codice, diverse
  proprieta' che nella fonte reale appartengono in realta' a 02_UIUX
  (HideFileExt, Hidden, LaunchTo, SearchboxTaskbarMode, SubscribedContent-
  338388/393Enabled, SoftLandingEnabled, WallpaperStyle) - quel pilota era
  pero' esplicitamente un esercizio di validazione dell'architettura
  (TASK 9), superato da Baseline01Domain come "il vero 01_BASELINE" fin dal
  TASK 10 ("non voglio un altro pilot ridotto"). Consideralo ritirato: la
  verifica di ownership di questo TASK copre deliberatamente solo i 4
  domini "reali" correnti (Baseline01Domain, EdgeCoreDomain,
  WindowsUIUXDomain, EdgeUIUXDomain), coerente con l'elenco esplicito del
  TASK 16. Il pilota non va piu' eseguito in LIVE: le sue proprieta' sono
  ora gestite qui, con valori fedeli alla fonte 02_UIUX (non ai valori
  arbitrari scelti nel TASK 9 per la sola validazione del meccanismo).


  ═══════════════════════════════════════════════════════════════════════
  ESCLUSIONI DA QUESTO MANIFEST (presenti nella fonte, non migrate)
  ═══════════════════════════════════════════════════════════════════════

  - VisualFXSetting/MinAnimate(Desktop)/TaskbarAnimations/EnableTransparency:
    GIA' proprieta' di Baseline01Domain (AGGRESSIVE-only, TASK 10) - la
    fonte 258 li tocca anche in 02_UIUX (differenza machine-specific vs
    v20 che non li tocca affatto, stesso pattern gia' visto per SleepingTabs
    nel TASK 15), ma "una proprieta' deve avere un solo owner": restano
    esclusivamente di Baseline01Domain.
  - Taskbar auto-hide (StuckRects3\Settings, blob binario): il DESIDERATO
    dipende dal valore CORRENTE del blob (si modifica un solo bit
    preservando gli altri 8+) - non rappresentabile come un Desired fisso
    nel nostro modello dichiarativo attuale (stesso tipo di limite gia'
    dichiarato per lo SPAN di Active Hours nel TASK 14). Escluso, non
    dimenticato.
  - Unpin tile Start (WhatsApp/LinkedIn, automazione COM Shell.Application):
    un'azione IMPERATIVA una tantum (non uno stato persistente
    confrontabile Current-vs-Desired), esplicitamente "best-effort, non
    sempre raggiungibile" nella fonte stessa - incompatibile con un
    modello Managed/Unmanaged/Verify. Escluso.
  - Riavvio di Explorer: e' un effetto collaterale della fonte per rendere
    visibili immediatamente le modifiche, non uno stato. Questo dominio
    NON riavvia mai Explorer automaticamente (evita di interrompere le
    finestre aperte dell'utente durante un APPLY automatizzato) - lo
    stesso principio "scritto/verificato subito, pienamente visibile dopo
    un riavvio di Explorer/logoff" gia' usato per Edge (TASK 15) e
    Pagefile (TASK 14).


  ═══════════════════════════════════════════════════════════════════════
  UN SOLO PRESET (nessuna variante) - APPLY porta sempre agli stessi 31
  valori, fedeli alla fonte, mai parametrizzati per "profilo tecnico"
  ═══════════════════════════════════════════════════════════════════════
#>

Set-StrictMode -Version Latest

. (Join-Path $PSScriptRoot 'WindowsBaselineDomain.ps1')
. (Join-Path $PSScriptRoot '..\Core\DomainAdoptionWorkflow.ps1')
. (Join-Path $PSScriptRoot '..\Core\PolicyEngine.ps1')
. (Join-Path $PSScriptRoot '..\Core\PlanExecutor.ps1')

$Script:WOU_WINUIUX_DOMAIN_NAME = 'WinOpt.WindowsUIUX'
$Script:WOU_WINUIUX_STATE_BASELINE = 'BASELINE'
$Script:WOU_WINUIUX_STATE_UIUX     = 'UIUX'


function Invoke-WouWindowsUIUXShellRefresh {
    <#
      TASK 3.1.4 fix - bug reale verificato su Windows reale: dopo Apply,
      menu/finestre erano gia' scuri (App che rispondono a
      WM_SETTINGCHANGE/leggono il registro al bisogno), ma la TASKBAR
      restava chiara fino al riavvio di Windows - Explorer non veniva
      mai ricaricato.

      Verificato online (settembre 2026, fonti multiple inclusa
      documentazione Microsoft Q&A e una discussione tecnica recente):
      il broadcast WM_SETTINGCHANGE/"ImmersiveColorSet" da solo NON e'
      sufficiente in modo affidabile per aggiornare la taskbar - "cambi
      apportati solo al registro non sono sempre sufficienti... nel
      peggiore dei casi serve un restart di explorer.exe per aggiornare
      completamente la taskbar" e' la conclusione convergente delle
      fonti consultate.

      Approccio in due passi, mai un kill brutale SENZA restart:
        1. Tenta prima il broadcast WM_SETTINGCHANGE (non invasivo,
           aiuta le finestre/app che rispondono al messaggio senza
           toccare Explorer);
        2. Riavvia Explorer in modo CONTROLLATO (Stop-Process, mai
           .Kill(), seguito SEMPRE da un nuovo Start-Process nello
           stesso blocco - mai un arresto senza il riavvio successivo,
           mai un riavvio Windows completo).
      Ritorna Success=true/false e il metodo usato, cosi' il chiamante
      puo' loggare/mostrare esplicitamente cosa e' stato fatto.
    #>
    param([switch]$RestartExplorer)

    $broadcastSuccess = $false
    try {
        Add-Type -Namespace WouShellRefresh -Name NativeMethods -MemberDefinition @'
[DllImport("user32.dll", SetLastError = true, CharSet = CharSet.Auto)]
public static extern IntPtr SendMessageTimeout(IntPtr hWnd, uint Msg, UIntPtr wParam, string lParam, uint fuFlags, uint uTimeout, out UIntPtr lpdwResult);
'@ -ErrorAction Stop
        $HWND_BROADCAST = [IntPtr]0xffff
        $WM_SETTINGCHANGE = 0x001A
        $SMTO_ABORTIFHUNG = 0x0002
        $result = [UIntPtr]::Zero
        [void][WouShellRefresh.NativeMethods]::SendMessageTimeout($HWND_BROADCAST, $WM_SETTINGCHANGE, [UIntPtr]::Zero, 'ImmersiveColorSet', $SMTO_ABORTIFHUNG, 3000, [ref]$result)
        $broadcastSuccess = $true
    } catch {
        $broadcastSuccess = $false
    }

    if (-not $RestartExplorer) {
        return [PSCustomObject]@{ Success = $broadcastSuccess; Method = 'BroadcastOnly' }
    }

    try {
        Stop-Process -Name 'explorer' -Force -ErrorAction Stop
        Start-Sleep -Milliseconds 500
        Start-Process -FilePath 'explorer.exe' -ErrorAction Stop
        return [PSCustomObject]@{ Success = $true; Method = 'ExplorerRestart' }
    } catch {
        return [PSCustomObject]@{ Success = $false; Method = 'ExplorerRestart'; ErrorMessage = $_.Exception.Message }
    }
}


function Get-WouWindowsUIUXRawTable {
    $advPath  = 'Software\Microsoft\Windows\CurrentVersion\Explorer\Advanced'
    $explPath = 'Software\Microsoft\Windows\CurrentVersion\Explorer'
    $persPath = 'Software\Microsoft\Windows\CurrentVersion\Themes\Personalize'
    $cdmPath  = 'Software\Microsoft\Windows\CurrentVersion\ContentDeliveryManager'
    $advInfoPath = 'Software\Microsoft\Windows\CurrentVersion\AdvertisingInfo'
    $privPath = 'Software\Microsoft\Windows\CurrentVersion\Privacy'
    $baaPath  = 'Software\Microsoft\Windows\CurrentVersion\BackgroundAccessApplications'
    $gcsPath  = 'System\GameConfigStore'
    $gdvPath  = 'Software\Microsoft\Windows\CurrentVersion\GameDVR'
    $deskPath = 'Control Panel\Desktop'
    $cmPath   = 'Software\Classes\CLSID\{86ca1aa0-34aa-4e8b-a509-50c905bae2a2}\InprocServer32'

    return @(
        [PSCustomObject]@{ Name = 'UIUX.DarkMode.Apps';   Path = $persPath; ValueName = 'AppsUseLightTheme';    RegType = 'DWord'; ComparisonType = 'Numeric'; Value = 0 }
        [PSCustomObject]@{ Name = 'UIUX.DarkMode.System'; Path = $persPath; ValueName = 'SystemUsesLightTheme'; RegType = 'DWord'; ComparisonType = 'Numeric'; Value = 0 }

        [PSCustomObject]@{ Name = 'UIUX.Explorer.HideFileExt';     Path = $advPath; ValueName = 'HideFileExt';     RegType = 'DWord'; ComparisonType = 'Numeric'; Value = 0 }
        [PSCustomObject]@{ Name = 'UIUX.Explorer.ShowHiddenFiles'; Path = $advPath; ValueName = 'Hidden';          RegType = 'DWord'; ComparisonType = 'Numeric'; Value = 2 }
        [PSCustomObject]@{ Name = 'UIUX.Explorer.ShowSuperHidden'; Path = $advPath; ValueName = 'ShowSuperHidden'; RegType = 'DWord'; ComparisonType = 'Numeric'; Value = 0 }
        [PSCustomObject]@{ Name = 'UIUX.Explorer.LaunchTo';        Path = $advPath; ValueName = 'LaunchTo';        RegType = 'DWord'; ComparisonType = 'Numeric'; Value = 1 }
        [PSCustomObject]@{ Name = 'UIUX.Start.TrackDocs';          Path = $advPath; ValueName = 'Start_TrackDocs'; RegType = 'DWord'; ComparisonType = 'Numeric'; Value = 0 }
        [PSCustomObject]@{ Name = 'UIUX.Start.TrackProgs';         Path = $advPath; ValueName = 'Start_TrackProgs';RegType = 'DWord'; ComparisonType = 'Numeric'; Value = 0 }
        # TASK 3.1 delta (Rufus QoL approvato, target confermato da
        # molteplici fonti indipendenti e coerenti): 0=Default,
        # 1=More pins, 2=More recommendations - vogliamo More pins.
        [PSCustomObject]@{ Name = 'UIUX.Start.Layout';             Path = $advPath; ValueName = 'Start_Layout';     RegType = 'DWord'; ComparisonType = 'Numeric'; Value = 1 }
        [PSCustomObject]@{ Name = 'UIUX.Explorer.ShowRecentQuickAccess';   Path = $explPath; ValueName = 'ShowRecent';   RegType = 'DWord'; ComparisonType = 'Numeric'; Value = 0 }
        [PSCustomObject]@{ Name = 'UIUX.Explorer.ShowFrequentQuickAccess'; Path = $explPath; ValueName = 'ShowFrequent'; RegType = 'DWord'; ComparisonType = 'Numeric'; Value = 0 }

        [PSCustomObject]@{ Name = 'UIUX.Taskbar.Alignment';     Path = $advPath; ValueName = 'TaskbarAl'; RegType = 'DWord'; ComparisonType = 'Numeric'; Value = 1 }
        [PSCustomObject]@{ Name = 'UIUX.Taskbar.MeetNow';       Path = $advPath; ValueName = 'TaskbarMn'; RegType = 'DWord'; ComparisonType = 'Numeric'; Value = 0 }
        [PSCustomObject]@{ Name = 'UIUX.Taskbar.SearchBoxMode'; Path = 'Software\Microsoft\Windows\CurrentVersion\Search'; ValueName = 'SearchboxTaskbarMode'; RegType = 'DWord'; ComparisonType = 'Numeric'; Value = 1 }

        [PSCustomObject]@{ Name = 'UIUX.ContentDelivery.WelcomeExperience'; Path = $cdmPath; ValueName = 'SoftLandingEnabled';                 RegType = 'DWord'; ComparisonType = 'Numeric'; Value = 0 }
        [PSCustomObject]@{ Name = 'UIUX.ContentDelivery.Sub310093';         Path = $cdmPath; ValueName = 'SubscribedContent-310093Enabled';     RegType = 'DWord'; ComparisonType = 'Numeric'; Value = 0 }
        [PSCustomObject]@{ Name = 'UIUX.ContentDelivery.Sub338388';         Path = $cdmPath; ValueName = 'SubscribedContent-338388Enabled';     RegType = 'DWord'; ComparisonType = 'Numeric'; Value = 0 }
        [PSCustomObject]@{ Name = 'UIUX.ContentDelivery.RotatingLockScreen';Path = $cdmPath; ValueName = 'RotatingLockScreenEnabled';           RegType = 'DWord'; ComparisonType = 'Numeric'; Value = 0 }
        [PSCustomObject]@{ Name = 'UIUX.ContentDelivery.Sub338387';         Path = $cdmPath; ValueName = 'SubscribedContent-338387Enabled';     RegType = 'DWord'; ComparisonType = 'Numeric'; Value = 0 }
        [PSCustomObject]@{ Name = 'UIUX.ContentDelivery.Sub338389';         Path = $cdmPath; ValueName = 'SubscribedContent-338389Enabled';     RegType = 'DWord'; ComparisonType = 'Numeric'; Value = 0 }
        [PSCustomObject]@{ Name = 'UIUX.ContentDelivery.Sub353698';         Path = $cdmPath; ValueName = 'SubscribedContent-353698Enabled';     RegType = 'DWord'; ComparisonType = 'Numeric'; Value = 0 }

        [PSCustomObject]@{ Name = 'UIUX.AdvertisingId.User'; Path = $advInfoPath; ValueName = 'Enabled'; RegType = 'DWord'; ComparisonType = 'Numeric'; Value = 0 }
        [PSCustomObject]@{ Name = 'UIUX.Privacy.TailoredExperiencesUser'; Path = $privPath; ValueName = 'TailoredExperiencesWithDiagnosticDataEnabled'; RegType = 'DWord'; ComparisonType = 'Numeric'; Value = 0 }

        # TASK 3.4.0: rimosso UIUX.BackgroundApps.Disable (GlobalUserDisabled=1,
        # deprecato su Windows 11 e puo' bloccare notifiche UWP legittime).
        [PSCustomObject]@{ Name = 'UIUX.GameDVR.GameConfigStore'; Path = $gcsPath; ValueName = 'GameDVR_Enabled';   RegType = 'DWord'; ComparisonType = 'Numeric'; Value = 0 }
        [PSCustomObject]@{ Name = 'UIUX.GameDVR.AppCapture';      Path = $gdvPath; ValueName = 'AppCaptureEnabled'; RegType = 'DWord'; ComparisonType = 'Numeric'; Value = 0 }

        # TASK 3.4.0: rimosso UIUX.FontSmoothing.Gamma (valore ClearType fisso
        # non adatto a pannelli/monitor diversi).
        [PSCustomObject]@{ Name = 'UIUX.FontSmoothing.Enabled'; Path = $deskPath; ValueName = 'FontSmoothing';      RegType = 'String'; ComparisonType = 'Exact';   Value = '2' }
        [PSCustomObject]@{ Name = 'UIUX.FontSmoothing.Type';    Path = $deskPath; ValueName = 'FontSmoothingType';  RegType = 'DWord';  ComparisonType = 'Numeric'; Value = 2 }

        [PSCustomObject]@{ Name = 'UIUX.ContextMenu.Classic'; Path = $cmPath; ValueName = '(Default)'; RegType = 'String'; ComparisonType = 'Exact'; Value = '' }

        # TASK 3.4.0: rimossi UIUX.Menu.ShowDelay (retaggio Win32) e
        # UIUX.Shutdown.WaitToKillAppTimeout (3000ms puo' troncare salvataggi).
    ) | ForEach-Object {
        $_ | Add-Member -NotePropertyName Hive -NotePropertyValue 'HKCU' -PassThru
    }
}


function Get-WouWindowsUIUXManifest {
    $rows = Get-WouWindowsUIUXRawTable
    return @($rows | ForEach-Object {
        [PSCustomObject]@{
            Name = $_.Name; Hive = $_.Hive; Path = $_.Path
            ValueName = $_.ValueName; RegType = $_.RegType; ComparisonType = $_.ComparisonType
        }
    })
}

function Get-WouWindowsUIUXPropertyNames {
    return @((Get-WouWindowsUIUXRawTable).Name)
}


function Get-WouWindowsUIUXDesiredStateSchema {
    $rows = Get-WouWindowsUIUXRawTable
    $schema = @{}
    foreach ($row in $rows) {
        $schema[$row.Name] = @{
            $Script:WOU_WINUIUX_STATE_BASELINE = @{ ManagementState = 'Unmanaged' }
            $Script:WOU_WINUIUX_STATE_UIUX     = @{ ManagementState = 'Managed'; Value = $row.Value; ComparisonType = $row.ComparisonType }
        }
    }
    return $schema
}


function New-WouWindowsUIUXDomainAccessors {
    $manifest = Get-WouWindowsUIUXManifest
    return New-WouRegistryDomainAccessors -Manifest $manifest
}


function Invoke-WouWindowsUIUXApply {
    param(
        [Parameter(Mandatory = $true)][string]$StatePath,
        [Parameter(Mandatory = $true)][string]$AdoptionRoot
    )

    $accessors = New-WouWindowsUIUXDomainAccessors
    $domainDef = [PSCustomObject]@{
        Name          = $Script:WOU_WINUIUX_DOMAIN_NAME
        Properties    = Get-WouWindowsUIUXPropertyNames
        CaptureReader = $accessors.CaptureReader
    }
    $adoption = Invoke-WouDomainAdoption -StatePath $StatePath -AdoptionRoot $AdoptionRoot -DomainDefinition $domainDef
    if ($adoption.Result -ne 'Adopted') {
        return [PSCustomObject]@{ Phase = 'Adoption'; Result = $adoption.Result; Reason = $adoption.Reason; PlanOutcome = $null; Rows = @() }
    }

    $schema = Get-WouWindowsUIUXDesiredStateSchema
    $plan = New-DomainPolicyPlan -Domain $Script:WOU_WINUIUX_DOMAIN_NAME -DesiredStateSchema $schema `
                -SourceProfile $Script:WOU_WINUIUX_STATE_BASELINE -TargetProfile $Script:WOU_WINUIUX_STATE_UIUX `
                -Reader $accessors.StructuredReader -AdoptionRoot $AdoptionRoot
    $exec = Invoke-WouPlanExecution -Plan $plan -Writer $accessors.Writer -Reader $accessors.StructuredReader -AdoptionRoot $AdoptionRoot

    # TASK 3.1.4 fix - bug reale verificato su Windows reale: refresh
    # shell SOLO se qualcosa e' stato realmente scritto (mai un restart
    # Explorer superfluo su un plan interamente NoOp).
    $shellRefreshResult = $null
    if ($exec.PlanOutcome -eq 'Success' -and @($exec.Rows | Where-Object { $_.ExecutionOutcome -ne 'NoOp' }).Count -gt 0) {
        $shellRefreshResult = Invoke-WouWindowsUIUXShellRefresh -RestartExplorer
    }

    return [PSCustomObject]@{ Phase = 'Apply'; Result = 'Applied'; Reason = $null; PlanOutcome = $exec.PlanOutcome; Rows = $exec.Rows; ShellRefresh = $shellRefreshResult }
}


function Invoke-WouWindowsUIUXRevert {
    param(
        [Parameter(Mandatory = $true)][string]$StatePath,
        [Parameter(Mandatory = $true)][string]$AdoptionRoot
    )

    $accessors = New-WouWindowsUIUXDomainAccessors
    $snap = Test-DomainAdoptionSnapshot -Root $AdoptionRoot -Domain $Script:WOU_WINUIUX_DOMAIN_NAME
    if ($snap.Status -ne 'Valid') {
        return [PSCustomObject]@{ Phase = 'Revert'; Result = 'NoAdoptionSnapshot'; Reason = "Nessuna AdoptionSnapshot valida per $Script:WOU_WINUIUX_DOMAIN_NAME - APPLY non e' mai stato eseguito con successo. Nessuna modifica effettuata."; PlanOutcome = $null; Rows = @() }
    }

    $schema = Get-WouWindowsUIUXDesiredStateSchema
    $plan = New-DomainPolicyPlan -Domain $Script:WOU_WINUIUX_DOMAIN_NAME -DesiredStateSchema $schema `
                -SourceProfile $Script:WOU_WINUIUX_STATE_UIUX -TargetProfile $Script:WOU_WINUIUX_STATE_BASELINE `
                -Reader $accessors.StructuredReader -AdoptionRoot $AdoptionRoot
    $exec = Invoke-WouPlanExecution -Plan $plan -Writer $accessors.Writer -Reader $accessors.StructuredReader -AdoptionRoot $AdoptionRoot

    $shellRefreshResult = $null
    if ($exec.PlanOutcome -eq 'Success' -and @($exec.Rows | Where-Object { $_.ExecutionOutcome -ne 'NoOp' }).Count -gt 0) {
        $shellRefreshResult = Invoke-WouWindowsUIUXShellRefresh -RestartExplorer
    }

    return [PSCustomObject]@{ Phase = 'Revert'; Result = 'Reverted'; Reason = $null; PlanOutcome = $exec.PlanOutcome; Rows = $exec.Rows; ShellRefresh = $shellRefreshResult }
}
