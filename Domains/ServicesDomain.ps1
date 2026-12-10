#Requires -Version 5.1
<#
  WinOpt Unificata - Domains\ServicesDomain.ps1
  TASK 11 - Services Domain reale

  Fonte normativa: Specifica Architetturale WinOpt Unificata v2.2 (FREEZE);
  Core\PolicyEngine.ps1/VerifyEngine.ps1 (estensione NotApplicable, TASK 11
  - vedi quei file per la motivazione completa); Domains\WindowsBaselineDomain.ps1
  (primitive di registro generiche, riusate qui per DelayedAutoStart).

  QUESTO FILE NON E' CORE. Dot-sorge WindowsBaselineDomain.ps1 per riusare
  Get-WouRegistryValueRaw/Set-WouRegistryValue/Remove-WouRegistryValue e il
  marcatore NotPresent - nessuna primitiva di registro reimplementata.


  ═══════════════════════════════════════════════════════════════════════
  MODELLO: TRE FACCE PER SERVIZIO, GESTITE SEPARATAMENTE
  ═══════════════════════════════════════════════════════════════════════

  Per ogni servizio, il dominio espone fino a DUE proprieta' indipendenti
  (mai confuse fra loro, come richiesto esplicitamente dal TASK):

    Svc.<Nome>.StartType
      Un singolo valore stringa fra: 'Automatic' | 'AutomaticDelayedStart' |
      'Manual' | 'Disabled'. Sotto il cofano corrisponde a DUE valori di
      registro reali (HKLM\SYSTEM\CurrentControlSet\Services\<nome>\Start
      + \DelayedAutoStart, quest'ultimo significativo solo quando
      Start=Automatic) - collassati in UN SOLO valore semantico perche' e'
      cosi' che l'utente/l'amministratore li pensa (e' la stessa scelta che
      fa services.msc), e perche' PolicyEngine/VerifyEngine gestiscono UNA
      Desired per proprieta', non una coppia. ComparisonType=Exact (stringa).

    Svc.<Nome>.Status
      'Running' | 'Stopped'. Concetto COMPLETAMENTE SEPARATO da StartType:
      un servizio Manual puo' essere Running o Stopped a seconda del
      momento, e forzarne uno specifico contraddirebbe il significato di
      "Manual" - per questo, nel manifest sotto, Status e' Managed SOLO per
      i servizi/profili dove la fonte (MASTER) esegue esplicitamente uno
      Start-ServiceSafe/Stop-ServiceSafe, mai per inferenza da StartType.

  DelayedAutoStart non e' una terza proprieta' Core-visibile: e' un
  dettaglio di implementazione di StartType, gestito internamente dal
  Writer/Reader di questo dominio (Set-/Get-WouServiceDelayedAutoStart).


  ═══════════════════════════════════════════════════════════════════════
  ASSENZA DI UN SERVIZIO: NotApplicable, non NotFound (vedi VerifyEngine)
  ═══════════════════════════════════════════════════════════════════════

  Un servizio Windows o esiste per intero o non esiste affatto - non c'e'
  un concetto intermedio di "il servizio esiste ma StartType no" (a
  differenza di una chiave di registro, dove il concetto e' genuino). Per
  questo lo StructuredReader di questo dominio, quando un servizio non e'
  installato, dichiara Status='NotApplicable' (introdotto in Core nel
  TASK 11 apposta per questo caso) - MAI 'NotFound'. PolicyEngine traduce
  questo in Action='NotApplicable': nessun delta inventato, nessun
  fallimento, un fatto strutturale della macchina riconosciuto per quello
  che e'.

  Il CaptureReader (usato SOLO per l'AdoptionSnapshot, non per le decisioni
  correnti) e il BareReader (usato SOLO da RestoreEngine) continuano invece
  a usare il marcatore NotPresent (TASK 9) per un servizio assente - sono
  meccanismi diversi con scopi diversi, vedi Core\PlanExecutor.ps1 per
  l'adattatore che li mette in comunicazione.


  ═══════════════════════════════════════════════════════════════════════
  GUARDRAIL STRUTTURALI (non solo curatoria del manifest)
  ═══════════════════════════════════════════════════════════════════════

  1. Servizi driver kernel (StartType reale Boot o System, valori 0/1 del
     registro Start): MAI gestiti, nemmeno se qualcuno li aggiungesse per
     errore al manifest. Get-WouServiceStateRaw li riconosce e restituisce
     un errore esplicito ("servizio driver kernel, non gestibile") che
     VerifyEngine trasforma in Unknown (non in NotApplicable: il servizio
     ESISTE, semplicemente non e' un servizio che gestiamo).

  2. Blocklist esplicita di nomi mai gestibili, indipendentemente dal
     manifest (difesa in profondita', non solo "non li ho messi in
     lista"): $Script:WOU_SVC_FORBIDDEN_NAMES sotto. Qualunque tentativo di
     leggere/scrivere uno di questi nomi tramite le funzioni di questo file
     lancia un errore esplicito PRIMA di toccare qualunque cosa.
#>

Set-StrictMode -Version Latest

. (Join-Path $PSScriptRoot 'WindowsBaselineDomain.ps1')

$Script:WOU_SERVICES_DOMAIN_NAME = 'WinOpt.Services'
$Script:WOU_SERVICES_PROFILES    = @('PERFORMANCE', 'BALANCED', 'AGGRESSIVE')

# Blocklist di difesa in profondita' (TASK 11, "guardrail" esplicito) -
# oltre a non includerli nel manifest, queste funzioni si rifiutano
# strutturalmente di leggerli/scriverli, per non dipendere SOLO dalla
# disciplina di chi scrive il manifest.
$Script:WOU_SVC_FORBIDDEN_NAMES = @(
    # BitLocker: rischio reale di compromettere la gestione della cifratura
    # disco su una macchina che la usa (vedi risposta accompagnatoria).
    'BDESVC',
    # Remote Desktop: rischio reale di perdere l'accesso remoto alla
    # macchina di test.
    'TermService', 'UmRdpService', 'SessionEnv',
    # Biometria: rischio di rompere Windows Hello (impronta/volto).
    'WbioSrvc',
    # Servizi realmente critici per l'avvio/la stabilita' del sistema o
    # per lo stack di rete di base - mai candidati a "ottimizzazione".
    'RpcSs', 'RpcEptMapper', 'DcomLaunch', 'LSM', 'EventLog', 'PlugPlay',
    'Power', 'SamSs', 'Winmgmt', 'gpsvc', 'ProfSvc', 'Schedule',
    'Dnscache', 'Dhcp', 'nsi', 'netprofm', 'NlaSvc', 'LanmanServer',
    'LanmanWorkstation', 'Tcpip', 'Afd', 'BFE', 'MpsSvc', 'WinDefend'
)


function Test-WouServiceIsForbidden {
    param([Parameter(Mandatory = $true)][string]$Name)
    return ($Script:WOU_SVC_FORBIDDEN_NAMES -contains $Name)
}


function Get-WouServiceStateRaw {
    <#
      Legge lo stato reale di un servizio: { Exists; StartType; Status }.
      StartType e' gia' la stringa collassata (Automatic|
      AutomaticDelayedStart|Manual|Disabled) - MAI un valore grezzo di
      registro. Se il servizio e' un driver kernel (Boot/System), Exists=
      $true ma StartType/Status sono $null e IsKernelDriver=$true, cosi' il
      chiamante puo' trattarlo come "presente ma non gestibile" (Unknown),
      distinto da "assente" (NotApplicable).
    #>
    param([Parameter(Mandatory = $true)][string]$Name)

    if (Test-WouServiceIsForbidden -Name $Name) {
        throw "Servizio '$Name' e' nella blocklist di sicurezza di WinOpt (mai gestito, indipendentemente dal manifest)."
    }

    $result = [ordered]@{
        Exists          = $false
        StartType       = $null
        Status          = $null
        IsKernelDriver  = $false
    }

    $svc = $null
    try {
        $svc = Get-Service -Name $Name -ErrorAction Stop
    } catch {
        return [PSCustomObject]$result
    }

    $result.Exists = $true
    $result.Status = "$($svc.Status)"

    $rawStart = "$($svc.StartType)"
    if ($rawStart -eq 'Boot' -or $rawStart -eq 'System') {
        $result.IsKernelDriver = $true
        return [PSCustomObject]$result
    }

    if ($rawStart -eq 'Automatic') {
        $delayed = Get-WouRegistryValueRaw -Hive 'HKLM' -Path "SYSTEM\CurrentControlSet\Services\$Name" -ValueName 'DelayedAutoStart'
        if ($delayed.Present -and [int]$delayed.Value -eq 1) {
            $result.StartType = 'AutomaticDelayedStart'
        } else {
            $result.StartType = 'Automatic'
        }
    } elseif ($rawStart -eq 'Manual') {
        $result.StartType = 'Manual'
    } elseif ($rawStart -eq 'Disabled') {
        $result.StartType = 'Disabled'
    } else {
        # Valore di StartType non riconosciuto (fuori dai 5 valori standard
        # di ServiceStartMode) - trattato come non gestibile, mai come uno
        # dei 4 stati supportati per coincidenza.
        $result.IsKernelDriver = $true
    }

    return [PSCustomObject]$result
}


function Set-WouServiceStartType {
    <#
      Scrive il singolo valore StartType collassato, decomponendolo nelle
      due primitive reali (Set-Service -StartupType + registro
      DelayedAutoStart) SOLO quando necessario. Usa esclusivamente
      ServiceController (Set-Service) e le primitive di registro gia'
      validate - niente sc.exe.
    #>
    param(
        [Parameter(Mandatory = $true)][string]$Name,
        [Parameter(Mandatory = $true)]
        [ValidateSet('Automatic', 'AutomaticDelayedStart', 'Manual', 'Disabled')]
        [string]$DesiredStartType
    )

    if (Test-WouServiceIsForbidden -Name $Name) {
        throw "Servizio '$Name' e' nella blocklist di sicurezza di WinOpt (mai gestito, indipendentemente dal manifest)."
    }

    $svcCheck = Get-Service -Name $Name -ErrorAction Stop   # lascia propagare se assente: il chiamante (Writer) non deve mai arrivare qui per un servizio NotApplicable
    if ("$($svcCheck.StartType)" -eq 'Boot' -or "$($svcCheck.StartType)" -eq 'System') {
        throw "Servizio '$Name' e' un driver kernel (Boot/System) - WinOpt non modifica MAI questo tipo di servizio."
    }

    switch ($DesiredStartType) {
        'Automatic' {
            Set-Service -Name $Name -StartupType Automatic -ErrorAction Stop
            Remove-WouRegistryValue -Hive 'HKLM' -Path "SYSTEM\CurrentControlSet\Services\$Name" -ValueName 'DelayedAutoStart'
        }
        'AutomaticDelayedStart' {
            Set-Service -Name $Name -StartupType Automatic -ErrorAction Stop
            Set-WouRegistryValue -Hive 'HKLM' -Path "SYSTEM\CurrentControlSet\Services\$Name" -ValueName 'DelayedAutoStart' -Value 1 -RegType 'DWord'
        }
        'Manual' {
            Set-Service -Name $Name -StartupType Manual -ErrorAction Stop
        }
        'Disabled' {
            Set-Service -Name $Name -StartupType Disabled -ErrorAction Stop
        }
    }
}


function Set-WouServiceStatus {
    param(
        [Parameter(Mandatory = $true)][string]$Name,
        [Parameter(Mandatory = $true)][ValidateSet('Running', 'Stopped')][string]$DesiredStatus
    )

    if (Test-WouServiceIsForbidden -Name $Name) {
        throw "Servizio '$Name' e' nella blocklist di sicurezza di WinOpt (mai gestito, indipendentemente dal manifest)."
    }

    if ($DesiredStatus -eq 'Running') {
        Start-Service -Name $Name -ErrorAction Stop
    } else {
        Stop-Service -Name $Name -Force -ErrorAction Stop
    }
}


# ─────────────────────────────────────────────────────────────────────────────
# FABBRICA DI ACCESSOR (stesso pattern di New-WouRegistryDomainAccessors,
# TASK 9 - qui specializzata per servizi invece che per registro puro)
# ─────────────────────────────────────────────────────────────────────────────

function New-WouServiceDomainAccessors {
    <#
      Dato un elenco di nomi di servizio, produce i 4 contratti richiesti
      dal Core per le proprieta' Svc.<Nome>.StartType e Svc.<Nome>.Status di
      ciascuno.
    #>
    param([Parameter(Mandatory = $true)][string[]]$ServiceNames)

    $captureReader = {
        $result = @{}
        foreach ($svcName in $ServiceNames) {
            $raw = Get-WouServiceStateRaw -Name $svcName
            if (-not $raw.Exists -or $raw.IsKernelDriver) {
                $result["Svc.$svcName.StartType"] = New-WouNotPresentMarker
                $result["Svc.$svcName.Status"]     = New-WouNotPresentMarker
            } else {
                $result["Svc.$svcName.StartType"] = $raw.StartType
                $result["Svc.$svcName.Status"]     = $raw.Status
            }
        }
        return $result
    }.GetNewClosure()

    $structuredReader = {
        param($PropertyName)
        if ($PropertyName -notmatch '^Svc\.(.+)\.(StartType|Status)$') {
            return [PSCustomObject]@{ Status = 'ReadError'; Value = $null; ErrorMessage = "Nome proprieta' non riconosciuto: $PropertyName" }
        }
        $svcName = $Matches[1]
        $facet   = $Matches[2]

        if ($ServiceNames -notcontains $svcName) {
            return [PSCustomObject]@{ Status = 'ReadError'; Value = $null; ErrorMessage = "Servizio non nel manifest di questo dominio: $svcName" }
        }

        try {
            $raw = Get-WouServiceStateRaw -Name $svcName
        } catch {
            return [PSCustomObject]@{ Status = 'ReadError'; Value = $null; ErrorMessage = $_.Exception.Message }
        }

        if (-not $raw.Exists) {
            return [PSCustomObject]@{ Status = 'NotApplicable'; Value = $null; ErrorMessage = "Servizio '$svcName' non installato su questa macchina" }
        }
        if ($raw.IsKernelDriver) {
            return [PSCustomObject]@{ Status = 'ReadError'; Value = $null; ErrorMessage = "Servizio '$svcName' e' un driver kernel (Boot/System) - non gestibile" }
        }

        if ($facet -eq 'StartType') {
            return [PSCustomObject]@{ Status = 'Found'; Value = $raw.StartType }
        } else {
            return [PSCustomObject]@{ Status = 'Found'; Value = $raw.Status }
        }
    }.GetNewClosure()

    $bareReader = {
        param($PropertyName)
        if ($PropertyName -notmatch '^Svc\.(.+)\.(StartType|Status)$') {
            throw "Nome proprieta' non riconosciuto: $PropertyName"
        }
        $svcName = $Matches[1]
        $facet   = $Matches[2]
        $raw = Get-WouServiceStateRaw -Name $svcName
        if (-not $raw.Exists -or $raw.IsKernelDriver) { return (New-WouNotPresentMarker) }
        if ($facet -eq 'StartType') { return $raw.StartType } else { return $raw.Status }
    }.GetNewClosure()

    $writer = {
        param($PropertyName, $Value)
        if ($PropertyName -notmatch '^Svc\.(.+)\.(StartType|Status)$') {
            throw "Nome proprieta' non riconosciuto: $PropertyName"
        }
        $svcName = $Matches[1]
        $facet   = $Matches[2]

        if (Test-WouIsNotPresent -Value $Value) {
            # "Ripristina l'assenza" non ha un'azione reale per un servizio
            # (non lo disinstalliamo mai): se il servizio e' ancora assente,
            # non c'e' nulla da fare - coerente con il fatto che WinOpt non
            # installa/disinstalla mai servizi, solo ne gestisce lo stato se
            # gia' presenti (vedi "nessuna disabilitazione cieca" e assenza
            # di qualunque logica di installazione in questo file).
            $check = Get-WouServiceStateRaw -Name $svcName
            if ($check.Exists) {
                throw "Il ripristino richiede l'assenza del servizio '$svcName', ma il servizio esiste ora sulla macchina - WinOpt non lo disinstalla mai automaticamente. Intervento manuale necessario."
            }
            return
        }

        if ($facet -eq 'StartType') {
            Set-WouServiceStartType -Name $svcName -DesiredStartType $Value
        } else {
            Set-WouServiceStatus -Name $svcName -DesiredStatus $Value
        }
    }.GetNewClosure()

    return [PSCustomObject]@{
        CaptureReader    = $captureReader
        StructuredReader = $structuredReader
        BareReader       = $bareReader
        Writer           = $writer
    }
}


# ─────────────────────────────────────────────────────────────────────────────
# MANIFEST REALE - 12 servizi, estratti dai due MASTER (RyzenBuild v20.15 =>
# PERFORMANCE; WinOpt 2.5.8 BASE => BALANCED; WinOpt 2.5.8 10_ULTRA_ADDON =>
# AGGRESSIVE). Vedi risposta accompagnatoria per l'elenco completo dei
# servizi VALUTATI E SCARTATI (BDESVC/TermService/UmRdpService/SessionEnv/
# WbioSrvc) con motivazione.
# ─────────────────────────────────────────────────────────────────────────────

function Get-WouServicesRawTable {
    <#
      Perf/Bal/Agg: $null = Unmanaged in quel profilo, altrimenti il valore
      Managed (stessa convenzione compatta di Baseline01Domain.ps1/TASK 10).
      Status e' dichiarato Managed SOLO dove la fonte esegue esplicitamente
      uno Start-ServiceSafe/Stop-ServiceSafe - mai per inferenza da
      StartType (vedi decisioni in testa al file).

      -SysMainCanDisableInAggressive (TASK 20J, default $false = prudente):
      UNICO parametro con cui questo dominio riceve un fatto hardware gia'
      calcolato - MAI una chiamata a HardwareDetect da qui dentro (questo
      file resta hardware-agnostico, riceve solo un booleano gia' deciso
      da chi costruisce lo schema, vedi Core\ProfileDomainRegistry.ps1).
      Quando $true, AGGRESSIVE gestisce SysMain (StartType=Disabled,
      Status=Stopped) - PERFORMANCE/BALANCED restano SEMPRE Automatic,
      mai influenzati da questo parametro.
    #>
    param([bool]$SysMainCanDisableInAggressive = $false)
    return @(
        # ── DiagTrack (telemetria) - fonte: 01_BASELINE, tutte le suite ────
        [PSCustomObject]@{ Name = 'Svc.DiagTrack.StartType'; ServiceName = 'DiagTrack'; Facet = 'StartType'; ComparisonType = 'Exact'
            Perf = 'Disabled'; Bal = 'Disabled'; Agg = 'Disabled'; Note = 'Connected User Experiences and Telemetry' }
        [PSCustomObject]@{ Name = 'Svc.DiagTrack.Status'; ServiceName = 'DiagTrack'; Facet = 'Status'; ComparisonType = 'Exact'
            Perf = 'Stopped'; Bal = 'Stopped'; Agg = 'Stopped'; Note = '' }

        # ── dmwappushservice ────────────────────────────────────────────────
        [PSCustomObject]@{ Name = 'Svc.dmwappushservice.StartType'; ServiceName = 'dmwappushservice'; Facet = 'StartType'; ComparisonType = 'Exact'
            Perf = 'Disabled'; Bal = 'Disabled'; Agg = 'Disabled'; Note = 'WAP Push Message Routing' }
        [PSCustomObject]@{ Name = 'Svc.dmwappushservice.Status'; ServiceName = 'dmwappushservice'; Facet = 'Status'; ComparisonType = 'Exact'
            Perf = 'Stopped'; Bal = 'Stopped'; Agg = 'Stopped'; Note = '' }

        # ── SysMain (Superfetch) - HDD-aware in fonte (10_ULTRA_ADDON).
        #    TASK 20J: HardwareDetect.ps1 (TASK 20) ora esiste e puo'
        #    determinare con certezza "tutti i dischi sono SSD/NVMe" -
        #    AGGRESSIVE gestisce SysMain (disattivandolo) SOLO quando
        #    -SysMainCanDisableInAggressive e' $true (fatto gia' deciso da
        #    chi costruisce lo schema, MAI calcolato qui). Se incerto o
        #    HDD presente, resta Unmanaged come prima - mai una
        #    disabilitazione cieca. PERFORMANCE/BALANCED invariati in ogni
        #    caso. ──────────────────────────────────────────────────────
        [PSCustomObject]@{ Name = 'Svc.SysMain.StartType'; ServiceName = 'SysMain'; Facet = 'StartType'; ComparisonType = 'Exact'
            Perf = 'Automatic'; Bal = 'Automatic'; Agg = $(if ($SysMainCanDisableInAggressive) { 'Disabled' } else { $null })
            Note = 'Superfetch/Prefetch. AGGRESSIVE Managed(Disabled) SOLO se HardwareDetect conferma con certezza SSD/NVMe-only (TASK 20J) - altrimenti Unmanaged, mai una disabilitazione cieca.' }
        [PSCustomObject]@{ Name = 'Svc.SysMain.Status'; ServiceName = 'SysMain'; Facet = 'Status'; ComparisonType = 'Exact'
            Perf = $null; Bal = $null; Agg = $(if ($SysMainCanDisableInAggressive) { 'Stopped' } else { $null })
            Note = 'La fonte non forza mai Running/Stopped per PERFORMANCE/BALANCED. AGGRESSIVE Managed(Stopped) SOLO se SSD/NVMe-only certo (TASK 20J), coerentemente con StartType=Disabled.' }

        # ── WerSvc (Windows Error Reporting service) ────────────────────────
        [PSCustomObject]@{ Name = 'Svc.WerSvc.StartType'; ServiceName = 'WerSvc'; Facet = 'StartType'; ComparisonType = 'Exact'
            Perf = 'Disabled'; Bal = 'Disabled'; Agg = 'Disabled'; Note = 'Windows Error Reporting Service' }
        [PSCustomObject]@{ Name = 'Svc.WerSvc.Status'; ServiceName = 'WerSvc'; Facet = 'Status'; ComparisonType = 'Exact'
            Perf = 'Stopped'; Bal = 'Stopped'; Agg = 'Stopped'; Note = '' }

        # ── MapsBroker (Downloaded Maps Manager) ────────────────────────────
        [PSCustomObject]@{ Name = 'Svc.MapsBroker.StartType'; ServiceName = 'MapsBroker'; Facet = 'StartType'; ComparisonType = 'Exact'
            Perf = 'Manual'; Bal = 'Manual'; Agg = 'Disabled'; Note = 'ULTRA la disabilita esplicitamente; BASE/v20 la lasciano Manual' }
        [PSCustomObject]@{ Name = 'Svc.MapsBroker.Status'; ServiceName = 'MapsBroker'; Facet = 'Status'; ComparisonType = 'Exact'
            Perf = $null; Bal = $null; Agg = $null; Note = 'mai forzata dalla fonte' }

        # ── RemoteRegistry ───────────────────────────────────────────────────
        [PSCustomObject]@{ Name = 'Svc.RemoteRegistry.StartType'; ServiceName = 'RemoteRegistry'; Facet = 'StartType'; ComparisonType = 'Exact'
            Perf = 'Manual'; Bal = 'Manual'; Agg = 'Disabled'; Note = 'default Features.Services=Manual; ULTRA la disabilita+ferma esplicitamente' }
        [PSCustomObject]@{ Name = 'Svc.RemoteRegistry.Status'; ServiceName = 'RemoteRegistry'; Facet = 'Status'; ComparisonType = 'Exact'
            Perf = $null; Bal = $null; Agg = 'Stopped'; Note = 'ULTRA esegue uno Stop-ServiceSafe esplicito' }

        # ── DPS (Diagnostic Policy Service) - TASK 3.4.0: solo AGGRESSIVE ───
        # Su BALANCED/PERFORMANCE resta Unmanaged per preservare la
        # risoluzione problemi integrata di Windows (rete/audio).
        [PSCustomObject]@{ Name = 'Svc.DPS.StartType'; ServiceName = 'DPS'; Facet = 'StartType'; ComparisonType = 'Exact'
            Perf = $null; Bal = $null; Agg = 'Disabled'; Note = 'Diagnostic Policy Service: disabilitato solo in AGGRESSIVE (3.4.0)' }
        [PSCustomObject]@{ Name = 'Svc.DPS.Status'; ServiceName = 'DPS'; Facet = 'Status'; ComparisonType = 'Exact'
            Perf = $null; Bal = $null; Agg = 'Stopped'; Note = '' }

        # ── PcaSvc (Program Compatibility Assistant) - TASK 3.4.0: solo AGGRESSIVE
        # Su BALANCED/PERFORMANCE resta Unmanaged per preservare gli shim di
        # compatibilita' delle applicazioni Win32.
        [PSCustomObject]@{ Name = 'Svc.PcaSvc.StartType'; ServiceName = 'PcaSvc'; Facet = 'StartType'; ComparisonType = 'Exact'
            Perf = $null; Bal = $null; Agg = 'Disabled'; Note = 'Program Compatibility Assistant: disabilitato solo in AGGRESSIVE (3.4.0)' }
        [PSCustomObject]@{ Name = 'Svc.PcaSvc.Status'; ServiceName = 'PcaSvc'; Facet = 'Status'; ComparisonType = 'Exact'
            Perf = $null; Bal = $null; Agg = 'Stopped'; Note = '' }

        # ── Xbox (Auth/GameSave/Gip/NetApi) - default KeepForGamePass=true
        #    in ENTRAMBE le suite, ULTRA non lo sovrascrive mai: stesso
        #    valore in tutti e 3 i profili, fedele alla fonte. ─────────────
        [PSCustomObject]@{ Name = 'Svc.XblAuthManager.StartType'; ServiceName = 'XblAuthManager'; Facet = 'StartType'; ComparisonType = 'Exact'
            Perf = 'Manual'; Bal = 'Manual'; Agg = 'Manual'; Note = 'Xbox Live Auth Manager (Game Pass)' }
        [PSCustomObject]@{ Name = 'Svc.XblAuthManager.Status'; ServiceName = 'XblAuthManager'; Facet = 'Status'; ComparisonType = 'Exact'
            Perf = $null; Bal = $null; Agg = $null; Note = '' }
        [PSCustomObject]@{ Name = 'Svc.XblGameSave.StartType'; ServiceName = 'XblGameSave'; Facet = 'StartType'; ComparisonType = 'Exact'
            Perf = 'Manual'; Bal = 'Manual'; Agg = 'Manual'; Note = 'Xbox Live Game Save' }
        [PSCustomObject]@{ Name = 'Svc.XblGameSave.Status'; ServiceName = 'XblGameSave'; Facet = 'Status'; ComparisonType = 'Exact'
            Perf = $null; Bal = $null; Agg = $null; Note = '' }
        [PSCustomObject]@{ Name = 'Svc.XboxGipSvc.StartType'; ServiceName = 'XboxGipSvc'; Facet = 'StartType'; ComparisonType = 'Exact'
            Perf = 'Manual'; Bal = 'Manual'; Agg = 'Manual'; Note = 'Xbox Accessory Management' }
        [PSCustomObject]@{ Name = 'Svc.XboxGipSvc.Status'; ServiceName = 'XboxGipSvc'; Facet = 'Status'; ComparisonType = 'Exact'
            Perf = $null; Bal = $null; Agg = $null; Note = '' }
        [PSCustomObject]@{ Name = 'Svc.XboxNetApiSvc.StartType'; ServiceName = 'XboxNetApiSvc'; Facet = 'StartType'; ComparisonType = 'Exact'
            Perf = 'Manual'; Bal = 'Manual'; Agg = 'Manual'; Note = 'Xbox Live Networking' }
        [PSCustomObject]@{ Name = 'Svc.XboxNetApiSvc.Status'; ServiceName = 'XboxNetApiSvc'; Facet = 'Status'; ComparisonType = 'Exact'
            Perf = $null; Bal = $null; Agg = $null; Note = '' }

        # ── WSearch (Windows Search) ─────────────────────────────────────────
        # TASK 11B - Status corretto dopo un WriteFailed reale nel LIVE test
        # ("impossibile avviare il servizio WSearch"). Diagnosi: la fonte
        # (Set-ServiceStart + Start-ServiceSafe) presume che avviare WSearch
        # sia sempre affidabile, ma su Windows reale l'avvio esplicito puo'
        # fallire (dipende da build/edizione/stato del servizio - Windows
        # Search puo' essere trigger-start o gia' in una transizione di
        # stato non compatibile con un avvio forzato immediato). Impedire
        # attivamente un fallimento significa NON assumere un requisito
        # troppo forte: StartType=Automatic e' sufficiente a garantire che
        # Windows AVVII il servizio da solo al momento giusto - non serve
        # che WinOpt lo forzi a mano. Status resta quindi Unmanaged in
        # PERFORMANCE/BALANCED (nessun tentativo di "accenderlo"
        # forzatamente), e Managed(Stopped) SOLO in AGGRESSIVE, dove la
        # disabilitazione esplicita del servizio (StartType=Disabled)
        # giustifica davvero anche l'arresto esplicito - Stop-Service e'
        # un'operazione affidabile quanto Start-Service e' inaffidabile.
        [PSCustomObject]@{ Name = 'Svc.WSearch.StartType'; ServiceName = 'WSearch'; Facet = 'StartType'; ComparisonType = 'Exact'
            Perf = 'Automatic'; Bal = 'Automatic'; Agg = 'Disabled'
            Note = 'PERFORMANCE/BALANCED: default abilitato (BaseEnabled=true in fonte). AGGRESSIVE: ULTRA lo disabilita di default (UltraEnabled=false in fonte), con avviso esplicito sulla ricerca piu'' lenta.' }
        [PSCustomObject]@{ Name = 'Svc.WSearch.Status'; ServiceName = 'WSearch'; Facet = 'Status'; ComparisonType = 'Exact'
            Perf = $null; Bal = $null; Agg = 'Stopped'
            Note = 'PERFORMANCE/BALANCED Unmanaged: WinOpt non forza mai l''avvio di WSearch, StartType=Automatic basta a lasciare che sia Windows a farlo quando serve. AGGRESSIVE Managed(Stopped): la disabilitazione esplicita giustifica anche l''arresto esplicito.' }

        # ── WMPNetworkSvc / RetailDemo - presenti SOLO in ULTRA nella
        #    fonte: Unmanaged in PERFORMANCE/BALANCED (BASE non li tocca
        #    affatto), Managed solo in AGGRESSIVE. ──────────────────────────
        [PSCustomObject]@{ Name = 'Svc.WMPNetworkSvc.StartType'; ServiceName = 'WMPNetworkSvc'; Facet = 'StartType'; ComparisonType = 'Exact'
            Perf = $null; Bal = $null; Agg = 'Disabled'; Note = 'Windows Media Player Network Sharing - solo ULTRA la tocca nella fonte' }
        [PSCustomObject]@{ Name = 'Svc.WMPNetworkSvc.Status'; ServiceName = 'WMPNetworkSvc'; Facet = 'Status'; ComparisonType = 'Exact'
            Perf = $null; Bal = $null; Agg = 'Stopped'; Note = 'ULTRA esegue uno Stop-ServiceSafe esplicito' }
        [PSCustomObject]@{ Name = 'Svc.RetailDemo.StartType'; ServiceName = 'RetailDemo'; Facet = 'StartType'; ComparisonType = 'Exact'
            Perf = $null; Bal = $null; Agg = 'Disabled'; Note = 'Retail Demo Service - solo ULTRA la tocca nella fonte' }
        [PSCustomObject]@{ Name = 'Svc.RetailDemo.Status'; ServiceName = 'RetailDemo'; Facet = 'Status'; ComparisonType = 'Exact'
            Perf = $null; Bal = $null; Agg = $null; Note = 'ULTRA non esegue uno stop esplicito per questo servizio nella fonte' }
    )
}


function Get-WouServicesPropertyNames {
    return @((Get-WouServicesRawTable).Name)
}


function Sort-WouServicesPlanRows {
    <#
      TASK 20I - BUG REALE TROVATO SU WINDOWS: AGGRESSIVE->PERFORMANCE ha
      prodotto PlanOutcome=Partial con WriteFailed su Svc.WSearch.Status
      ("Impossibile avviare il servizio... StartType e' ancora Disabled").

      CAUSA CONFERMATA (letta nel codice reale, non ipotizzata): Core\
      PolicyEngine.ps1, New-DomainPolicyPlan, itera
      "$DesiredStateSchema.Keys" su un hashtable ORDINARIO (@{}, non
      [ordered]) - PowerShell NON garantisce che l'enumerazione .Keys
      rispetti l'ordine di inserimento per un hashtable semplice. L'ordine
      dichiarato in Get-WouServicesRawTable (StartType prima di Status per
      ogni servizio) viene quindi perso non appena la tabella entra nello
      schema, e Core puo' pianificare Status PRIMA di StartType - Windows
      non puo' avviare un servizio il cui StartType e' ancora Disabled.

      PERCHE' NON SI PUO' CORREGGERE SOLO CON UN ORDINE STATICO NELLO
      SCHEMA: l'ordine corretto DIPENDE DALLA DIREZIONE della transizione
      (abilitare vs disabilitare un servizio) - lo schema stesso e'
      indipendente dalla transizione (contiene i valori di TUTTI e 3 i
      profili, costruito una sola volta), quindi nessun ordine di
      inserimento fisso puo' essere corretto in entrambe le direzioni
      contemporaneamente. Il riordino deve avvenire sul PIANO GIA'
      COSTRUITO (che conosce gia' l'Action/DesiredValue reali per QUESTA
      transizione specifica), non sullo schema.

      PRINCIPIO (generico, MAI un controllo "if ($service -eq 'WSearch')"
      - si applica a QUALUNQUE servizio del manifest con entrambe le
      proprieta' StartType/Status presenti nello stesso piano):
        - se la riga Status di questa transizione porta a 'Running' ->
          StartType deve eseguire PRIMA di Status (non si puo' avviare un
          servizio Disabled).
        - se la riga StartType di questa transizione porta a 'Disabled'
          -> Status deve eseguire PRIMA di StartType (ferma il servizio
          prima di disabilitarlo, prassi pulita anche se non sempre
          strettamente imposta dal sistema operativo).
        - altrimenti (Manual/AutomaticDelayed/altri valori, o quando una
          delle due righe non esegue comunque una scrittura reale -
          NoOp/NotApplicable/Unmanaged) -> nessuna preferenza, l'ordine
          originale resta invariato (deterministico e conservativo, mai
          un riordino non necessario).
      Vale per Action='ApplyDesired' E 'RestoreAdoption' allo stesso modo
      (entrambe producono un DesiredValue reale da scrivere per questa
      transizione specifica - la dipendenza StartType/Status non conosce
      differenza fra le due).

      Consumata da un hook OPZIONALE e GENERICO introdotto in
      Core\ProfileTransitionOrchestrator.ps1 (mai reso consapevole di
      "servizi" o "WSearch" - riceve solo un riferimento di funzione
      opaco tramite il DomainSpec, se presente) - Core resta
      completamente domain-agnostic, la conoscenza semantica vive
      interamente qui.
    #>
    param([Parameter(Mandatory = $true)][object[]]$PlanRows)

    $rows = @($PlanRows)
    if ($rows.Count -eq 0) { return @($rows) }

    $writingActions = @('ApplyDesired', 'RestoreAdoption')

    # Raggruppa per ServiceName (estratto dal nome Property
    # 'Svc.<ServiceName>.<Facet>') le righe StartType/Status presenti in
    # QUESTO piano - un servizio potrebbe avere solo una delle due, o
    # nessuna (altri domini/proprieta' non 'Svc.*' restano semplicemente
    # ignorati da questo raggruppamento).
    $byService = @{}
    foreach ($row in $rows) {
        if ($row.Property -notmatch '^Svc\.([^.]+)\.(StartType|Status)$') { continue }
        $svcName = $Matches[1]
        $facet = $Matches[2]
        if (-not $byService.ContainsKey($svcName)) { $byService[$svcName] = @{} }
        $byService[$svcName][$facet] = $row
    }

    $desiredOrderByService = @{}   # ServiceName -> 'StartTypeFirst' | 'StatusFirst'
    foreach ($svcName in $byService.Keys) {
        $entry = $byService[$svcName]
        if (-not ($entry.ContainsKey('StartType') -and $entry.ContainsKey('Status'))) { continue }
        $st = $entry['StartType']
        $ss = $entry['Status']
        $stWrites = $writingActions -contains $st.Action
        $ssWrites = $writingActions -contains $ss.Action
        if (-not ($stWrites -or $ssWrites)) { continue }

        if ($ssWrites -and $ss.DesiredValue -eq 'Running') {
            $desiredOrderByService[$svcName] = 'StartTypeFirst'
        } elseif ($stWrites -and $st.DesiredValue -eq 'Disabled') {
            $desiredOrderByService[$svcName] = 'StatusFirst'
        }
        # Altri casi (Manual/AutomaticDelayed/nessuna scrittura reale su
        # una delle due) - nessuna voce aggiunta, ordine originale
        # conservato per costruzione (vedi loop di ricostruzione sotto).
    }

    if ($desiredOrderByService.Count -eq 0) { return @($rows) }

    # Ricostruisce l'elenco preservando la posizione di ogni riga NON
    # coinvolta - alla prima occorrenza (in ordine originale) di una delle
    # due righe di un servizio con un ordine desiderato, emette ENTRAMBE
    # nell'ordine corretto; la seconda occorrenza incontrata piu' avanti
    # viene saltata (gia' emessa).
    $emittedServices = New-Object System.Collections.Generic.HashSet[string]
    $result = New-Object System.Collections.Generic.List[object]
    foreach ($row in $rows) {
        if ($row.Property -match '^Svc\.([^.]+)\.(StartType|Status)$') {
            $svcName = $Matches[1]
            if ($desiredOrderByService.ContainsKey($svcName)) {
                if ($emittedServices.Contains($svcName)) { continue }
                $emittedServices.Add($svcName) | Out-Null
                $entry = $byService[$svcName]
                if ($desiredOrderByService[$svcName] -eq 'StartTypeFirst') {
                    $result.Add($entry['StartType'])
                    $result.Add($entry['Status'])
                } else {
                    $result.Add($entry['Status'])
                    $result.Add($entry['StartType'])
                }
                continue
            }
        }
        $result.Add($row)
    }
    return @($result.ToArray())
}


function Get-WouServicesServiceNames {
    return @((Get-WouServicesRawTable | Select-Object -ExpandProperty ServiceName -Unique))
}


function Get-WouServicesDesiredStateSchema {
    <# Stessa espansione Perf/Bal/Agg -> ManagementState/Value/ComparisonType
       gia' usata in Baseline01Domain.ps1 (TASK 10) - nessuna semantica
       nuova, solo applicata a questa tabella.
       -SysMainCanDisableInAggressive: passato direttamente a
       Get-WouServicesRawTable (TASK 20J) - vedi motivazione li'. #>
    param([bool]$SysMainCanDisableInAggressive = $false)
    $rows = Get-WouServicesRawTable -SysMainCanDisableInAggressive $SysMainCanDisableInAggressive
    $schema = @{}
    foreach ($row in $rows) {
        $perProfile = @{}
        foreach ($profileName in $Script:WOU_SERVICES_PROFILES) {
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
