#Requires -Version 5.1
<#
  WinOpt Unificata - Domains\PowerPagefileStorageDomain.ps1
  TASK 14 - Power / Pagefile / Storage (TRIM) Domain reale

  Fonte normativa:
    - Power plan + Hibernate: WinOpt v20.15 e 2.5.8 \Modules\01_BASELINE\
      APPLY.ps1, sezione "POWER PLAN" (verificata identica fra le suite)
    - Pagefile: stesso file, sezione "PAGEFILE" (Features.Pagefile.Mode,
      default "SystemManaged")
    - TRIM: \Modules\70_HWCHECK\TRIM_FIX.ps1 + Get-WocTrimStatus in
      _COMMON\Common.ps1 (fsutil behavior query/set DisableDeleteNotify,
      rilevamento SSD/NVMe via Get-PhysicalDisk) - anch'essa identica fra
      le due suite.

  QUESTO FILE NON E' CORE.


  ═══════════════════════════════════════════════════════════════════════
  PERCHE' LO SCHEMA NON E' UNA FUNZIONE PURAMENTE STATICA QUI
  ═══════════════════════════════════════════════════════════════════════

  A differenza di Baseline01/Services/WindowsUpdate/Security (dove il
  Desired di ogni profilo e' un dato fisso, indipendente dalla macchina),
  la fonte per Power Plan e Hibernate dipende da un fatto hardware reale
  (laptop vs desktop, rilevato via Win32_Battery/Win32_SystemEnclosure -
  STESSA tecnica della fonte, MAI un modulo HardwareDetect generico non
  ancora esistente) - non dal profilo WinOpt scelto: la fonte non
  differenzia MAI questo comportamento per PERFORMANCE/BALANCED/AGGRESSIVE,
  solo per tipo di macchina. Get-WouPowerPagefileStorageDesiredStateSchema
  quindi ESEGUE UNA RILEVAZIONE REALE (laptop/desktop, presenza di
  "Ultimate Performance") al momento della chiamata, e usa il risultato
  come lo STESSO valore Desired in tutti e 3 i profili - fedele alla
  fonte, non un'invenzione architetturale: e' esattamente equivalente a
  come un Reader legge lo stato reale ad ogni chiamata, applicato qui alla
  scelta del target invece che alla lettura del valore attuale.


  ═══════════════════════════════════════════════════════════════════════
  SEMPLIFICAZIONE DICHIARATA: NESSUNA CREAZIONE DI NUOVO POWER SCHEME
  ═══════════════════════════════════════════════════════════════════════

  La fonte, se "Ultimate Performance" non e' presente su un desktop, lo
  CREA con "powercfg /duplicatescheme". Questo dominio NON lo fa: sceglie
  solo fra schemi GIA' presenti sul sistema (Balanced se laptop, Ultimate
  Performance se gia' presente su desktop, altrimenti High Performance,
  sempre presente di default su ogni Windows). Motivo: creare un nuovo
  power scheme e' un effetto collaterale piu' invasivo di una semplice
  selezione, complica adozione/restore (bisognerebbe decidere se rimuovere
  lo schema creato al momento del restore, cosa che la fonte stessa non fa
  nemmeno), e High Performance e' praticamente equivalente allo scopo per
  la stragrande maggioranza dei sistemi reali (Ultimate Performance e'
  raramente preinstallato di default). Questa e' una scelta dichiarata di
  minor invasivita', non un'omissione.


  ═══════════════════════════════════════════════════════════════════════
  PAGEFILE: SCRITTO/VERIFICATO vs EFFETTO PIENAMENTE ATTIVO
  ═══════════════════════════════════════════════════════════════════════

  La fonte stessa lo dichiara esplicitamente: la riconfigurazione del
  pagefile e' "effettivo al prossimo riavvio". La proprieta' del
  ManagementState (AutomaticManagedPagefile) e' pero' leggibile
  IMMEDIATAMENTE dopo la scrittura (e' un flag di configurazione, non il
  file di paging stesso) - Verify la rilegge e conferma correttamente
  "Applied" nel senso proprio del Core ("scritto e riconfermato"), MAI nel
  senso di "il file di paging e' gia' stato ridimensionato sul disco". Il
  manifest dichiara esplicitamente RequiresRebootForFullEffect=$true per
  questa proprieta' - il LIVE script lo mostra chiaramente dopo un Apply
  riuscito, senza mai dichiarare un falso Success sull'effetto pratico.


  ═══════════════════════════════════════════════════════════════════════
  FUORI SCOPE (dichiarato, non omesso per svista)
  ═══════════════════════════════════════════════════════════════════════

  disable8dot3/disablelastaccess (fsutil, presenti in 01_BASELINE): tweak
  filesystem generali, non Power/Pagefile/Storage-TRIM - fuori dallo scope
  esplicito di questo TASK. Candidati per un futuro dominio Filesystem.

  Dimensioni Pagefile "Custom": la fonte le lascia $null di default
  (Features.Pagefile.CustomMinMB/CustomMaxMB) - nessun valore congelato da
  migrare senza inventarlo (stesso principio gia' applicato ad ASR nel
  TASK 13). Solo la modalita' SystemManaged e' migrata; Custom resta una
  capacita' del dominio (rappresentabile) senza un default concreto.
#>

Set-StrictMode -Version Latest

. (Join-Path $PSScriptRoot 'WindowsBaselineDomain.ps1')   # per New-WouNotPresentMarker/Test-WouIsNotPresent (VerifyEngine, TASK 9)

$Script:WOU_PPS_DOMAIN_NAME = 'WinOpt.PowerPagefileStorage'
$Script:WOU_PPS_PROFILES    = @('PERFORMANCE', 'BALANCED', 'AGGRESSIVE')

$Script:WOU_GUID_BALANCED  = '381b4222-f694-41f0-9685-ff5bb260df2e'
$Script:WOU_GUID_HIGH_PERF = '8c5e7fda-e8bf-4a96-9a85-a6e23a8c635c'
$Script:WOU_GUID_ULTIMATE  = 'e9a42b02-d5df-448d-aa00-03f14749eb61'


# ─────────────────────────────────────────────────────────────────────────────
# PRIMITIVE - powercfg / CIM / fsutil / cmdlet Storage, mai tool esterni
# ─────────────────────────────────────────────────────────────────────────────

function Test-WouIsLaptopMachine {
    <# Stessa tecnica della fonte: batteria presente, altrimenti tipo di
       chassis. Fallback a DESKTOP se il rilevamento stesso fallisce -
       stesso comportamento della fonte, mai un errore bloccante. #>
    try {
        $bat = Get-CimInstance -ClassName Win32_Battery -ErrorAction SilentlyContinue
        if ($bat) { return $true }
        $chassis = Get-CimInstance -ClassName Win32_SystemEnclosure -ErrorAction SilentlyContinue
        $laptopTypes = @(8, 9, 10, 11, 14, 30, 31, 32)
        if ($chassis -and ($chassis.ChassisTypes | Where-Object { $_ -in $laptopTypes })) { return $true }
        return $false
    } catch {
        return $false   # fallback DESKTOP, fedele alla fonte
    }
}


function Test-WouPowerSchemeExists {
    param([Parameter(Mandatory = $true)][string]$Guid)
    try {
        $list = & powercfg.exe /list 2>$null
        return [bool]($list | Select-String -Pattern $Guid -SimpleMatch)
    } catch {
        return $false
    }
}


function Get-WouActivePowerSchemeGuidRaw {
    <# { Status='Found'|'ReadError'; Value; ErrorMessage } #>
    try {
        $activeLine = & powercfg.exe /getactivescheme 2>$null
        if ($activeLine -match '([0-9a-fA-F]{8}-[0-9a-fA-F]{4}-[0-9a-fA-F]{4}-[0-9a-fA-F]{4}-[0-9a-fA-F]{12})') {
            return [PSCustomObject]@{ Status = 'Found'; Value = $Matches[1].ToLowerInvariant(); ErrorMessage = $null }
        }
        return [PSCustomObject]@{ Status = 'ReadError'; Value = $null; ErrorMessage = "Output di 'powercfg /getactivescheme' non riconosciuto" }
    } catch {
        return [PSCustomObject]@{ Status = 'ReadError'; Value = $null; ErrorMessage = $_.Exception.Message }
    }
}


function Set-WouActivePowerScheme {
    param([Parameter(Mandatory = $true)][string]$Guid)
    & powercfg.exe /setactive $Guid 2>$null | Out-Null
    if ($LASTEXITCODE -ne 0) {
        throw "powercfg /setactive $Guid fallito (ExitCode=$LASTEXITCODE)"
    }
}


function Get-WouHibernateEnabledRaw {
    <# Lettura via registro (veloce, affidabile) - HibernateEnabled sotto
       HKLM:\SYSTEM\CurrentControlSet\Control\Power. Stesso pattern gia'
       validato in WindowsBaselineDomain.ps1\Get-WouRegistryValueRaw
       (TASK 9): distingue esplicitamente "valore davvero assente" da
       "errore di lettura reale" (permessi, ecc.) - un catch generico
       confonderebbe le due cose, trasformando un errore vero in un
       silenzioso "assente" invece che in Unknown. #>
    $path = 'HKLM:\SYSTEM\CurrentControlSet\Control\Power'
    if (-not (Test-Path -LiteralPath $path)) {
        return [PSCustomObject]@{ Status = 'NotFound'; Value = $null; ErrorMessage = $null }
    }
    try {
        $val = Get-ItemPropertyValue -LiteralPath $path -Name 'HibernateEnabled' -ErrorAction Stop
        return [PSCustomObject]@{ Status = 'Found'; Value = [bool]([int]$val); ErrorMessage = $null }
    } catch [System.Management.Automation.PSArgumentException] {
        return [PSCustomObject]@{ Status = 'NotFound'; Value = $null; ErrorMessage = $null }
    } catch [System.Management.Automation.ItemNotFoundException] {
        return [PSCustomObject]@{ Status = 'NotFound'; Value = $null; ErrorMessage = $null }
    } catch {
        # Qualunque ALTRA eccezione (permessi, ecc.) e' un vero errore di
        # lettura - mai scambiata per "assente".
        return [PSCustomObject]@{ Status = 'ReadError'; Value = $null; ErrorMessage = $_.Exception.Message }
    }
}


function Set-WouHibernateState {
    param([Parameter(Mandatory = $true)][bool]$Enabled)
    $arg = if ($Enabled) { 'on' } else { 'off' }
    & powercfg.exe /hibernate $arg 2>$null | Out-Null
    if ($LASTEXITCODE -ne 0) {
        throw "powercfg /hibernate $arg fallito (ExitCode=$LASTEXITCODE)"
    }
}


function Get-WouFastStartupEnabledRaw {
    <#
      TASK 3.1 delta - Fast Startup (fonte:
      WINOPT_2_5_6_LEGACY_DATA_EXTRACT.md, target Rufus QoL approvato).
      HiberbootEnabled sotto HKLM:\SYSTEM\CurrentControlSet\Control\
      Session Manager\Power - chiave DIVERSA da HibernateEnabled
      (Control\Power, gia' gestita sopra da Get-WouHibernateEnabledRaw):
      HibernateEnabled controlla l'ibernazione vera e propria,
      HiberbootEnabled controlla SOLO il comportamento di spegnimento
      ibrido (Fast Startup). Scrivibile con permessi admin ordinari
      (nessun ACL/TrustedInstaller coinvolto, a differenza del caso
      Teams/Widgets gia' documentato altrove nel progetto).
    #>
    $path = 'HKLM:\SYSTEM\CurrentControlSet\Control\Session Manager\Power'
    if (-not (Test-Path -LiteralPath $path)) {
        return [PSCustomObject]@{ Status = 'NotFound'; Value = $null; ErrorMessage = $null }
    }
    try {
        $val = Get-ItemPropertyValue -LiteralPath $path -Name 'HiberbootEnabled' -ErrorAction Stop
        return [PSCustomObject]@{ Status = 'Found'; Value = [bool]([int]$val); ErrorMessage = $null }
    } catch [System.Management.Automation.PSArgumentException] {
        return [PSCustomObject]@{ Status = 'NotFound'; Value = $null; ErrorMessage = $null }
    } catch [System.Management.Automation.ItemNotFoundException] {
        return [PSCustomObject]@{ Status = 'NotFound'; Value = $null; ErrorMessage = $null }
    } catch {
        return [PSCustomObject]@{ Status = 'ReadError'; Value = $null; ErrorMessage = $_.Exception.Message }
    }
}


function Set-WouFastStartupState {
    param([Parameter(Mandatory = $true)][bool]$Enabled)
    $path = 'HKLM:\SYSTEM\CurrentControlSet\Control\Session Manager\Power'
    if (-not (Test-Path -LiteralPath $path)) {
        New-Item -Path $path -Force | Out-Null
    }
    $val = if ($Enabled) { 1 } else { 0 }
    Set-ItemProperty -LiteralPath $path -Name 'HiberbootEnabled' -Value $val -Type DWord -Force
}


function Get-WouPagefileModeRaw {
    try {
        $cs = Get-CimInstance -ClassName Win32_ComputerSystem -ErrorAction Stop
        $mode = if ($cs.AutomaticManagedPagefile) { 'SystemManaged' } else { 'Custom' }
        return [PSCustomObject]@{ Status = 'Found'; Value = $mode; ErrorMessage = $null }
    } catch {
        return [PSCustomObject]@{ Status = 'ReadError'; Value = $null; ErrorMessage = $_.Exception.Message }
    }
}


function Set-WouPagefileMode {
    param([Parameter(Mandatory = $true)][ValidateSet('SystemManaged', 'Custom')][string]$Mode)
    if ($Mode -eq 'Custom') {
        throw "Modalita' Custom non supportata da questo dominio senza dimensioni esplicite e congelate (vedi intestazione del file) - solo SystemManaged e' scrivibile qui."
    }
    $cs = Get-CimInstance -ClassName Win32_ComputerSystem -ErrorAction Stop
    if (-not $cs.AutomaticManagedPagefile) {
        $cs | Set-CimInstance -Property @{ AutomaticManagedPagefile = $true } -ErrorAction Stop
    }
}


function Get-WouSsdOrNvmeDiskCount {
    <# { Status='Found'|'ReadError'; Value=<int>; ErrorMessage } - stessa
       tecnica della fonte (Get-PhysicalDisk, MediaType/BusType). #>
    try {
        $disks = Get-PhysicalDisk -ErrorAction Stop
        $count = @($disks | Where-Object { $_.MediaType -eq 'SSD' -or $_.BusType -eq 'NVMe' }).Count
        return [PSCustomObject]@{ Status = 'Found'; Value = $count; ErrorMessage = $null }
    } catch {
        return [PSCustomObject]@{ Status = 'ReadError'; Value = $null; ErrorMessage = $_.Exception.Message }
    }
}


function Get-WouTrimStatusRaw {
    <#
      Porting fedele di Get-WocTrimStatus (fonte, _COMMON\Common.ps1):
      interroga 'fsutil behavior query DisableDeleteNotify' - MAI un
      default ottimistico su output non riconosciuto.
      Ritorna { Status='Found'|'ReadError'; Value='Enabled'|'Disabled' }.
    #>
    try {
        $out = & fsutil.exe behavior query DisableDeleteNotify 2>&1
        $text = ($out -join ' ')
        if ($text -match 'DisableDeleteNotify\s*=\s*0') { return [PSCustomObject]@{ Status = 'Found'; Value = 'Enabled'; ErrorMessage = $null } }
        if ($text -match 'DisableDeleteNotify\s*=\s*1') { return [PSCustomObject]@{ Status = 'Found'; Value = 'Disabled'; ErrorMessage = $null } }
        return [PSCustomObject]@{ Status = 'ReadError'; Value = $null; ErrorMessage = "Output di 'fsutil behavior query DisableDeleteNotify' non riconosciuto: $text" }
    } catch {
        return [PSCustomObject]@{ Status = 'ReadError'; Value = $null; ErrorMessage = $_.Exception.Message }
    }
}


function Set-WouTrimState {
    param([Parameter(Mandatory = $true)][ValidateSet('Enabled', 'Disabled')][string]$DesiredState)
    $arg = if ($DesiredState -eq 'Enabled') { '0' } else { '1' }
    & fsutil.exe behavior set DisableDeleteNotify $arg | Out-Null
    if ($LASTEXITCODE -ne 0) {
        throw "fsutil behavior set DisableDeleteNotify $arg fallito (ExitCode=$LASTEXITCODE)"
    }
}


# ─────────────────────────────────────────────────────────────────────────────
# MANIFEST + SCHEMA (rilevazione reale al momento della chiamata - vedi
# motivazione nell'intestazione del file)
# ─────────────────────────────────────────────────────────────────────────────

function Get-WouPowerPagefileStorageManifest {
    return @(
        [PSCustomObject]@{ Name = 'Power.Plan'; ComparisonType = 'Exact' }
        [PSCustomObject]@{ Name = 'Power.HibernateEnabled'; ComparisonType = 'Boolean' }
        [PSCustomObject]@{ Name = 'Power.FastStartup'; ComparisonType = 'Boolean' }
        [PSCustomObject]@{ Name = 'Pagefile.Mode'; ComparisonType = 'Exact' }
        [PSCustomObject]@{ Name = 'Storage.TRIM'; ComparisonType = 'Exact' }
    )
}

function Get-WouPowerPagefileStoragePropertyNames {
    return @((Get-WouPowerPagefileStorageManifest).Name)
}


function Get-WouPowerPagefileStorageDesiredStateSchema {
    $isLaptop = Test-WouIsLaptopMachine

    # TASK 3.4.0: Power.Plan differenziato per profilo su desktop.
    # Su laptop tutti e 3 i profili restano sempre su Balanced (mai bruciare
    # autonomia/termiche). Su desktop, BALANCED e AGGRESSIVE usano Balanced
    # (raccomandato da Microsoft/AMD per C-states e boost single-core su CPU
    # moderne e consumi sensati su PC datati); solo PERFORMANCE usa
    # Ultimate Performance (se presente) o High Performance.
    $balPlanEntry = @{ ManagementState = 'Managed'; Value = $Script:WOU_GUID_BALANCED; ComparisonType = 'Exact' }
    if ($isLaptop) {
        $perfPlanEntry = $balPlanEntry
    } elseif (Test-WouPowerSchemeExists -Guid $Script:WOU_GUID_ULTIMATE) {
        $perfPlanEntry = @{ ManagementState = 'Managed'; Value = $Script:WOU_GUID_ULTIMATE; ComparisonType = 'Exact' }
    } else {
        $perfPlanEntry = @{ ManagementState = 'Managed'; Value = $Script:WOU_GUID_HIGH_PERF; ComparisonType = 'Exact' }
    }

    $schema = @{}

    $schema['Power.Plan'] = @{ 'PERFORMANCE' = $perfPlanEntry; 'BALANCED' = $balPlanEntry; 'AGGRESSIVE' = $balPlanEntry }

    if ($isLaptop) {
        # Fedele alla fonte: su laptop l'ibernazione resta attiva, mai
        # gestita da WinOpt (nessuna azione, mai un valore forzato).
        $hibEntry = @{ ManagementState = 'Unmanaged' }
    } else {
        $hibEntry = @{ ManagementState = 'Managed'; Value = $false; ComparisonType = 'Boolean' }
    }
    $schema['Power.HibernateEnabled'] = @{ 'PERFORMANCE' = $hibEntry; 'BALANCED' = $hibEntry; 'AGGRESSIVE' = $hibEntry }

    # TASK 3.1 delta (Rufus QoL approvato): Fast Startup OFF in TUTTI i
    # profili, indipendentemente da laptop/desktop - a differenza di
    # Hibernate (dove il laptop resta Unmanaged), Fast Startup non ha
    # nella fonte alcuna eccezione condizionata al tipo di macchina.
    $fastStartupEntry = @{ ManagementState = 'Managed'; Value = $false; ComparisonType = 'Boolean' }
    $schema['Power.FastStartup'] = @{ 'PERFORMANCE' = $fastStartupEntry; 'BALANCED' = $fastStartupEntry; 'AGGRESSIVE' = $fastStartupEntry }

    $pfEntry = @{ ManagementState = 'Managed'; Value = 'SystemManaged'; ComparisonType = 'Exact' }
    $schema['Pagefile.Mode'] = @{ 'PERFORMANCE' = $pfEntry; 'BALANCED' = $pfEntry; 'AGGRESSIVE' = $pfEntry }

    $trimEntry = @{ ManagementState = 'Managed'; Value = 'Enabled'; ComparisonType = 'Exact' }
    $schema['Storage.TRIM'] = @{ 'PERFORMANCE' = $trimEntry; 'BALANCED' = $trimEntry; 'AGGRESSIVE' = $trimEntry }

    return $schema
}


# Proprieta' che richiedono un riavvio per l'effetto PRATICO pieno, anche se
# scritte e verificate correttamente subito (vedi intestazione del file).
$Script:WOU_PPS_REQUIRES_REBOOT_FOR_FULL_EFFECT = @('Pagefile.Mode')


# ─────────────────────────────────────────────────────────────────────────────
# FABBRICA DI ACCESSOR
# ─────────────────────────────────────────────────────────────────────────────

function New-WouPowerPagefileStorageDomainAccessors {
    $captureReader = {
        $result = @{}

        $planRaw = Get-WouActivePowerSchemeGuidRaw
        $result['Power.Plan'] = if ($planRaw.Status -eq 'Found') { $planRaw.Value } else { New-WouNotPresentMarker }

        $hibRaw = Get-WouHibernateEnabledRaw
        $result['Power.HibernateEnabled'] = if ($hibRaw.Status -eq 'Found') { $hibRaw.Value } else { New-WouNotPresentMarker }

        $fsRaw = Get-WouFastStartupEnabledRaw
        $result['Power.FastStartup'] = if ($fsRaw.Status -eq 'Found') { $fsRaw.Value } else { New-WouNotPresentMarker }

        $pfRaw = Get-WouPagefileModeRaw
        $result['Pagefile.Mode'] = if ($pfRaw.Status -eq 'Found') { $pfRaw.Value } else { New-WouNotPresentMarker }

        $ssdRaw = Get-WouSsdOrNvmeDiskCount
        if ($ssdRaw.Status -eq 'Found' -and $ssdRaw.Value -gt 0) {
            $trimRaw = Get-WouTrimStatusRaw
            $result['Storage.TRIM'] = if ($trimRaw.Status -eq 'Found') { $trimRaw.Value } else { New-WouNotPresentMarker }
        } else {
            $result['Storage.TRIM'] = New-WouNotPresentMarker
        }

        return $result
    }.GetNewClosure()

    $structuredReader = {
        param($PropertyName)
        switch ($PropertyName) {
            'Power.Plan' {
                $r = Get-WouActivePowerSchemeGuidRaw
                if ($r.Status -eq 'Found') { return [PSCustomObject]@{ Status = 'Found'; Value = $r.Value } }
                return [PSCustomObject]@{ Status = 'ReadError'; Value = $null; ErrorMessage = $r.ErrorMessage }
            }
            'Power.HibernateEnabled' {
                $r = Get-WouHibernateEnabledRaw
                if ($r.Status -eq 'Found') { return [PSCustomObject]@{ Status = 'Found'; Value = $r.Value } }
                if ($r.Status -eq 'NotFound') { return [PSCustomObject]@{ Status = 'NotFound'; Value = $null } }
                return [PSCustomObject]@{ Status = 'ReadError'; Value = $null; ErrorMessage = $r.ErrorMessage }
            }
            'Power.FastStartup' {
                $r = Get-WouFastStartupEnabledRaw
                if ($r.Status -eq 'Found') { return [PSCustomObject]@{ Status = 'Found'; Value = $r.Value } }
                if ($r.Status -eq 'NotFound') { return [PSCustomObject]@{ Status = 'NotFound'; Value = $null } }
                return [PSCustomObject]@{ Status = 'ReadError'; Value = $null; ErrorMessage = $r.ErrorMessage }
            }
            'Pagefile.Mode' {
                $r = Get-WouPagefileModeRaw
                if ($r.Status -eq 'Found') { return [PSCustomObject]@{ Status = 'Found'; Value = $r.Value } }
                return [PSCustomObject]@{ Status = 'ReadError'; Value = $null; ErrorMessage = $r.ErrorMessage }
            }
            'Storage.TRIM' {
                $ssdRaw = Get-WouSsdOrNvmeDiskCount
                if ($ssdRaw.Status -ne 'Found') {
                    return [PSCustomObject]@{ Status = 'ReadError'; Value = $null; ErrorMessage = $ssdRaw.ErrorMessage }
                }
                if ($ssdRaw.Value -eq 0) {
                    return [PSCustomObject]@{ Status = 'NotApplicable'; Value = $null; ErrorMessage = 'Nessun disco SSD/NVMe rilevato: TRIM non applicabile' }
                }
                $trimRaw = Get-WouTrimStatusRaw
                if ($trimRaw.Status -eq 'Found') { return [PSCustomObject]@{ Status = 'Found'; Value = $trimRaw.Value } }
                return [PSCustomObject]@{ Status = 'ReadError'; Value = $null; ErrorMessage = $trimRaw.ErrorMessage }
            }
            default {
                return [PSCustomObject]@{ Status = 'ReadError'; Value = $null; ErrorMessage = "Proprieta' non nel manifest: $PropertyName" }
            }
        }
    }.GetNewClosure()

    $bareReader = {
        param($PropertyName)
        $r = & $structuredReader $PropertyName
        if ($r.Status -eq 'Found') { return $r.Value }
        if ($r.Status -eq 'NotFound' -or $r.Status -eq 'NotApplicable') { return (New-WouNotPresentMarker) }
        throw "Lettura fallita per '$PropertyName': $($r.ErrorMessage)"
    }.GetNewClosure()

    $writer = {
        param($PropertyName, $Value)

        if (Test-WouIsNotPresent -Value $Value) {
            throw "Ripristino verso l'assenza non applicabile per '$PropertyName' - nessuna di queste proprieta' supporta uno stato 'non impostato'."
        }

        switch ($PropertyName) {
            'Power.Plan'             { Set-WouActivePowerScheme -Guid $Value }
            'Power.HibernateEnabled' { Set-WouHibernateState -Enabled ([bool]$Value) }
            'Power.FastStartup'      { Set-WouFastStartupState -Enabled ([bool]$Value) }
            'Pagefile.Mode'          { Set-WouPagefileMode -Mode $Value }
            'Storage.TRIM'           { Set-WouTrimState -DesiredState $Value }
            default { throw "Proprieta' non gestita dal Writer: $PropertyName" }
        }
    }.GetNewClosure()

    return [PSCustomObject]@{
        CaptureReader    = $captureReader
        StructuredReader = $structuredReader
        BareReader       = $bareReader
        Writer           = $writer
    }
}
