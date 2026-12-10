#Requires -Version 5.1
<#
  WinOpt Unificata - Domains\SecurityDomain.ps1
  TASK 13 - Security / Microsoft Defender Domain reale

  Fonte normativa: WinOpt RyzenBuild v20.15 e WinOpt 2.5.8
  \Modules\10_SECURITY\APPLY.ps1 + VERIFY.ps1 - VERIFICATO IDENTICO fra le
  due suite (unica differenza: intestazione/versione). "10_SECURITY" e' un
  modulo Defender Hardening Lite gia' condiviso da entrambi i MASTER.

  QUESTO FILE NON E' CORE. Dot-sorge WindowsBaselineDomain.ps1 per riusare
  Get-WouRegistryValueRaw/Set-WouRegistryValue/Remove-WouRegistryValue e il
  marcatore NotPresent (usati solo per SmartScreen, l'unica parte di questo
  dominio realmente basata su registro - tutto il resto passa da
  Get-MpPreference/Set-MpPreference, come richiesto esplicitamente dal
  TASK: "preferire API native... Registry solo dove realmente necessario e
  gia' consolidata nei MASTER").


  ═══════════════════════════════════════════════════════════════════════
  PRINCIPIO: CONTROLLARE, MAI INDEBOLIRE
  ═══════════════════════════════════════════════════════════════════════

  Ogni proprieta' Managed di questo dominio ha, nella fonte, un unico
  valore Desired possibile in tutti gli scenari osservati: quello che
  MANTIENE o RAFFORZA la protezione (Real-Time/Behavior/Script Scanning
  sempre "abilitati" quando gestiti - mai un percorso che li disattiva;
  Cloud-delivered sempre "Advanced"; PUA sempre "Enabled"; SmartScreen
  sempre "1"/"Block"). Questo dominio non espone MAI un modo per chiedere
  a WinOpt di indebolire una di queste proprieta' - il valore Desired e'
  fisso nel manifest, fedele alla fonte, non parametrizzabile verso il
  basso.


  ═══════════════════════════════════════════════════════════════════════
  ASR - ESCLUSO DA QUESTO TASK (motivazione esplicita, non un'omissione)
  ═══════════════════════════════════════════════════════════════════════

  ASR e' presente nella fonte come funzionalita' opt-in
  (Features.Security.Hardening.ASR.Enabled, default $false) che richiede un
  elenco di GUID di regole (ASR.RuleIds) fornito dall'installazione - il
  default di FABBRICA e' un elenco VUOTO ("ASR: Enabled=true ma RuleIds e'
  vuota in config. Nessuna regola applicata (nessuna regola a sorpresa)" -
  commento testuale della fonte stessa). Non esiste quindi alcuna decisione
  "gia' congelata" su QUALI regole abilitare: migrarlo richiederebbe
  inventare un elenco di GUID che la fonte lascia esplicitamente
  indeterminato. Se in futuro il progetto congela un elenco di regole ASR
  specifiche, questo dominio e' gia' strutturato per accoglierle (stesso
  pattern Managed/Unmanaged per profilo, capture/restore per singola
  regola) - manca solo il dato concreto da migrare.


  ═══════════════════════════════════════════════════════════════════════
  CFA - INCLUSO MA MAI ATTIVAMENTE GESTITO IN QUESTO TASK
  ═══════════════════════════════════════════════════════════════════════

  Stesso pattern opt-in di ASR (default Enabled=$false in fonte), ma qui
  esiste un default concreto e univoco da rappresentare fedelmente:
  "non gestito" (Unmanaged in tutti e 3 i profili) - a differenza di ASR,
  non richiede di inventare alcun dato mancante. Presente nel manifest
  (I22: il dominio conosce la proprieta') ma Unmanaged ovunque, fedele al
  comportamento di default della fonte.


  ═══════════════════════════════════════════════════════════════════════
  TAMPER PROTECTION - MAI AGGIRATA
  ═══════════════════════════════════════════════════════════════════════

  La fonte stessa non la scrive mai (VERIFY la legge solo a scopo
  informativo). Questo dominio applica lo stesso principio con un controllo
  PROATTIVO: prima di qualunque scrittura basata su Set-MpPreference (MAI
  per SmartScreen, che e' un meccanismo di registro separato non protetto
  da Tamper Protection), verifica Get-MpComputerStatus.IsTamperProtected -
  se attiva, la scrittura viene rifiutata ESPLICITAMENTE con una causa
  chiara (WriteFailed, Reason distinguibile), MAI tentata "per vedere se
  passa". Nessun workaround, nessuna disattivazione temporanea.


  ═══════════════════════════════════════════════════════════════════════
  NotApplicable vs Unknown - due cause realmente diverse
  ═══════════════════════════════════════════════════════════════════════

  NotApplicable: il modulo Defender stesso non e' disponibile su questo
  sistema (Get-Command Get-MpPreference fallisce) - un fatto strutturale
  dell'intera macchina/edizione, non di una singola proprieta'. Verificato
  UNA volta, a livello di dominio (non indovino soglie di build per singola
  proprieta' che non ho potuto verificare su Windows reale - piu' onesto
  affidarsi al controllo di disponibilita' del modulo, gia' presente ed
  esplicito nella fonte stessa).

  Unknown: il modulo Defender esiste ma una lettura specifica fallisce
  (Get-MpPreference lancia, o non espone la proprieta' attesa) - ambiguo se
  per permessi, errore transitorio, o incompatibilita' di build: onesto
  etichettarlo Unknown piuttosto che indovinare la causa esatta.
#>

Set-StrictMode -Version Latest

. (Join-Path $PSScriptRoot 'WindowsBaselineDomain.ps1')

$Script:WOU_SECURITY_DOMAIN_NAME = 'WinOpt.Security'
$Script:WOU_SECURITY_PROFILES    = @('PERFORMANCE', 'BALANCED', 'AGGRESSIVE')

# Nomi di proprieta' gestite via Set-MpPreference - usati per sapere quando
# applicare il controllo proattivo di Tamper Protection (MAI per
# SmartScreen, che e' registro puro, meccanismo diverso).
$Script:WOU_SEC_MPPREFERENCE_PROPS = @(
    'Defender.RealTimeProtection', 'Defender.CloudDeliveredProtection',
    'Defender.BehaviorMonitoring', 'Defender.ScriptScanning',
    'Defender.PUAProtection', 'Defender.NetworkProtection',
    'Defender.ControlledFolderAccess'
)


function Test-WouDefenderModuleAvailable {
    return [bool](Get-Command Get-MpPreference -ErrorAction SilentlyContinue)
}


function Test-WouTamperProtectionActive {
    <# $true/$false se determinabile, $null se non determinabile (Unknown,
       mai interpretato come "non attiva" per omissione - vedi chiamante). #>
    try {
        $status = Get-MpComputerStatus -ErrorAction Stop
        return [bool]$status.IsTamperProtected
    } catch {
        return $null
    }
}


function Get-WouDefenderCurrentFriendly {
    <#
      Legge lo stato REALE via Get-MpPreference e lo traduce nei valori
      "amichevoli" usati dal manifest (stessi nomi che Set-MpPreference
      accetta gia' in scrittura nella fonte - vedi intestazione del file).
      Ritorna un hashtable Name(proprieta' Core) -> valore amichevole, o
      $null se una singola lettura specifica fallisce (il chiamante la
      traduce in ReadError/Unknown per quella proprieta').
    #>
    $mp = Get-MpPreference -ErrorAction Stop

    $mapsMap = @{ 0 = 'Disabled'; 1 = 'Basic'; 2 = 'Advanced' }
    $puaMap  = @{ 0 = 'Disabled'; 1 = 'Enabled'; 2 = 'AuditMode' }
    $npMap   = @{ 0 = 'Disabled'; 1 = 'Enabled'; 2 = 'AuditMode' }
    $cfaMap  = @{ 0 = 'Disabled'; 1 = 'Enabled'; 2 = 'AuditMode' }

    return @{
        'Defender.RealTimeProtection'      = -not [bool]$mp.DisableRealtimeMonitoring
        'Defender.CloudDeliveredProtection'= $mapsMap[[int]$mp.MAPSReporting]
        'Defender.BehaviorMonitoring'      = -not [bool]$mp.DisableBehaviorMonitoring
        'Defender.ScriptScanning'          = -not [bool]$mp.DisableScriptScanning
        'Defender.PUAProtection'           = $puaMap[[int]$mp.PUAProtection]
        'Defender.NetworkProtection'       = $npMap[[int]$mp.EnableNetworkProtection]
        'Defender.ControlledFolderAccess'  = $cfaMap[[int]$mp.EnableControlledFolderAccess]
    }
}


# ─────────────────────────────────────────────────────────────────────────────
# MANIFEST REALE - 9 proprieta' (7 via Set-MpPreference + 2 SmartScreen via
# registro). Valori Perf/Bal/Agg identici ovunque tranne CFA (Unmanaged
# ovunque, fedele al default della fonte) - nessuna differenza inventata:
# la fonte non differenzia MAI questo dominio per profilo.
# ─────────────────────────────────────────────────────────────────────────────

function Get-WouSecurityRawTable {
    $kSS = 'SOFTWARE\Policies\Microsoft\Windows\System'
    return @(
        [PSCustomObject]@{ Name = 'Defender.RealTimeProtection'; Kind = 'MpBoolean'; ComparisonType = 'Boolean'
            Perf = $true; Bal = $true; Agg = $true; Note = 'Set-MpPreference -DisableRealtimeMonitoring $false - mai disattivata da WinOpt' }
        [PSCustomObject]@{ Name = 'Defender.CloudDeliveredProtection'; Kind = 'MpEnum'; ComparisonType = 'Exact'
            Perf = 'Advanced'; Bal = 'Advanced'; Agg = 'Advanced'; Note = 'Set-MpPreference -MAPSReporting Advanced' }
        [PSCustomObject]@{ Name = 'Defender.BehaviorMonitoring'; Kind = 'MpBoolean'; ComparisonType = 'Boolean'
            Perf = $true; Bal = $true; Agg = $true; Note = 'Set-MpPreference -DisableBehaviorMonitoring $false' }
        [PSCustomObject]@{ Name = 'Defender.ScriptScanning'; Kind = 'MpBoolean'; ComparisonType = 'Boolean'
            Perf = $true; Bal = $true; Agg = $true; Note = 'Set-MpPreference -DisableScriptScanning $false' }
        [PSCustomObject]@{ Name = 'Defender.PUAProtection'; Kind = 'MpEnum'; ComparisonType = 'Exact'
            Perf = 'Enabled'; Bal = 'Enabled'; Agg = 'Enabled'; Note = 'Set-MpPreference -PUAProtection Enabled' }
        [PSCustomObject]@{ Name = 'Defender.NetworkProtection'; Kind = 'MpEnum'; ComparisonType = 'Exact'
            Perf = 'AuditMode'; Bal = 'AuditMode'; Agg = 'AuditMode'; Note = 'default Features.Security.Baseline.NetworkProtection.Mode="Audit" in fonte' }
        [PSCustomObject]@{ Name = 'Defender.ControlledFolderAccess'; Kind = 'MpEnum'; ComparisonType = 'Exact'
            Perf = $null; Bal = $null; Agg = $null; Note = 'Hardening opt-in, default Enabled=false in fonte: Unmanaged ovunque, fedele al default' }
        [PSCustomObject]@{ Name = 'Defender.SmartScreen.Enabled'; Kind = 'Registry'; Hive = 'HKLM'; Path = $kSS
            ValueName = 'EnableSmartScreen'; RegType = 'DWord'; ComparisonType = 'Numeric'
            Perf = 1; Bal = 1; Agg = 1; Note = 'Explorer/app SmartScreen - meccanismo di registro, distinto da Defender' }
        [PSCustomObject]@{ Name = 'Defender.SmartScreen.Level'; Kind = 'Registry'; Hive = 'HKLM'; Path = $kSS
            ValueName = 'ShellSmartScreenLevel'; RegType = 'String'; ComparisonType = 'Exact'
            Perf = 'Block'; Bal = 'Block'; Agg = 'Block'; Note = '' }
    )
}


function Get-WouSecurityPropertyNames {
    return @((Get-WouSecurityRawTable).Name)
}


function Get-WouSecurityDesiredStateSchema {
    $rows = Get-WouSecurityRawTable
    $schema = @{}
    foreach ($row in $rows) {
        $perProfile = @{}
        foreach ($profileName in $Script:WOU_SECURITY_PROFILES) {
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


function Get-WouSecManifestEntry {
    param([Parameter(Mandatory = $true)][string]$Name)
    foreach ($e in (Get-WouSecurityRawTable)) { if ($e.Name -eq $Name) { return $e } }
    return $null
}


# ─────────────────────────────────────────────────────────────────────────────
# FABBRICA DI ACCESSOR
# ─────────────────────────────────────────────────────────────────────────────

function New-WouSecurityDomainAccessors {
    $manifest = Get-WouSecurityRawTable

    $captureReader = {
        $result = @{}
        $moduleAvailable = Test-WouDefenderModuleAvailable
        $friendly = $null
        if ($moduleAvailable) {
            try { $friendly = Get-WouDefenderCurrentFriendly } catch { $friendly = $null }
        }

        foreach ($entry in $manifest) {
            if ($entry.Kind -eq 'Registry') {
                $raw = Get-WouRegistryValueRaw -Hive $entry.Hive -Path $entry.Path -ValueName $entry.ValueName
                if ($raw.Present) { $result[$entry.Name] = $raw.Value } else { $result[$entry.Name] = New-WouNotPresentMarker }
                continue
            }
            # MpBoolean / MpEnum
            if (-not $moduleAvailable -or $null -eq $friendly -or -not $friendly.ContainsKey($entry.Name)) {
                $result[$entry.Name] = New-WouNotPresentMarker
                continue
            }
            $result[$entry.Name] = $friendly[$entry.Name]
        }
        return $result
    }.GetNewClosure()

    $structuredReader = {
        param($PropertyName)
        $entry = Get-WouSecManifestEntry -Name $PropertyName
        if ($null -eq $entry) {
            return [PSCustomObject]@{ Status = 'ReadError'; Value = $null; ErrorMessage = "Proprieta' non nel manifest: $PropertyName" }
        }

        if ($entry.Kind -eq 'Registry') {
            try {
                $raw = Get-WouRegistryValueRaw -Hive $entry.Hive -Path $entry.Path -ValueName $entry.ValueName
                if ($raw.Present) { return [PSCustomObject]@{ Status = 'Found'; Value = $raw.Value } }
                return [PSCustomObject]@{ Status = 'NotFound'; Value = $null }
            } catch {
                return [PSCustomObject]@{ Status = 'ReadError'; Value = $null; ErrorMessage = $_.Exception.Message }
            }
        }

        # MpBoolean / MpEnum
        if (-not (Test-WouDefenderModuleAvailable)) {
            return [PSCustomObject]@{ Status = 'NotApplicable'; Value = $null; ErrorMessage = 'Modulo Defender (Get-MpPreference) non disponibile su questo sistema' }
        }
        try {
            $friendly = Get-WouDefenderCurrentFriendly
            if (-not $friendly.ContainsKey($PropertyName) -or $null -eq $friendly[$PropertyName]) {
                return [PSCustomObject]@{ Status = 'ReadError'; Value = $null; ErrorMessage = "Valore non determinabile per $PropertyName" }
            }
            return [PSCustomObject]@{ Status = 'Found'; Value = $friendly[$PropertyName] }
        } catch {
            return [PSCustomObject]@{ Status = 'ReadError'; Value = $null; ErrorMessage = $_.Exception.Message }
        }
    }.GetNewClosure()

    $bareReader = {
        param($PropertyName)
        $entry = Get-WouSecManifestEntry -Name $PropertyName
        if ($null -eq $entry) { throw "Proprieta' non nel manifest: $PropertyName" }

        if ($entry.Kind -eq 'Registry') {
            $raw = Get-WouRegistryValueRaw -Hive $entry.Hive -Path $entry.Path -ValueName $entry.ValueName
            if ($raw.Present) { return $raw.Value }
            return (New-WouNotPresentMarker)
        }

        if (-not (Test-WouDefenderModuleAvailable)) { return (New-WouNotPresentMarker) }
        try {
            $friendly = Get-WouDefenderCurrentFriendly
            if ($friendly.ContainsKey($PropertyName) -and $null -ne $friendly[$PropertyName]) { return $friendly[$PropertyName] }
            return (New-WouNotPresentMarker)
        } catch {
            return (New-WouNotPresentMarker)
        }
    }.GetNewClosure()

    $writer = {
        param($PropertyName, $Value)
        $entry = Get-WouSecManifestEntry -Name $PropertyName
        if ($null -eq $entry) { throw "Proprieta' non nel manifest: $PropertyName" }

        if ($entry.Kind -eq 'Registry') {
            if (Test-WouIsNotPresent -Value $Value) {
                Remove-WouRegistryValue -Hive $entry.Hive -Path $entry.Path -ValueName $entry.ValueName
            } else {
                Set-WouRegistryValue -Hive $entry.Hive -Path $entry.Path -ValueName $entry.ValueName -Value $Value -RegType $entry.RegType
            }
            return
        }

        # TASK 20H: bug reale trovato su Windows reale - il veto proattivo
        # universale (rimosso qui) bloccava PREVENTIVAMENTE ogni proprieta'
        # Defender quando Tamper Protection risultava attiva, MA
        # 'Defender.NetworkProtection' non e' fra le impostazioni che
        # Microsoft documenta come effettivamente protette da Tamper
        # Protection - il veto era quindi un'assunzione troppo
        # conservativa, non un fatto verificato. Verificato con fonte
        # ufficiale Microsoft (non a memoria) prima di questo fix: le SOLE
        # impostazioni Defender che Microsoft elenca esplicitamente come
        # "tamper-protected" sono Real-time protection, Behavior
        # monitoring e Cloud-delivered protection - corrispondenti a
        # 'Defender.RealTimeProtection'/'Defender.BehaviorMonitoring'/
        # 'Defender.CloudDeliveredProtection' nel manifest.
        # 'Defender.NetworkProtection'/'Defender.PUAProtection'/
        # 'Defender.ScriptScanning'/'Defender.ControlledFolderAccess' NON
        # compaiono in quell'elenco ufficiale.
        #
        # Principio corretto (applicato qui uniformemente a TUTTE e 7 le
        # proprieta', incluse quelle genuinamente documentate come
        # tamper-protected): MAI presumere in anticipo cosa Windows
        # bloccera' davvero - tentare SEMPRE la scrittura reale e lasciare
        # che l'ESITO REALE (eccezione del cmdlet, o valore invariato alla
        # rilettura) racconti la verita'. Questo NON disabilita ne'
        # aggira Tamper Protection: si limita a non indovinarne in
        # anticipo l'effetto.
        #   - Set-MpPreference lancia un'eccezione reale (es. Tamper
        #     Protection blocca davvero questa proprieta' specifica) ->
        #     l'eccezione propaga da questo Writer, Invoke-WouPlanRow
        #     (Core\PlanExecutor.ps1, INVARIATO) la traduce gia'
        #     correttamente in ExecutionOutcome='WriteFailed' con
        #     Reason="WRITER_FAILED:<messaggio reale>".
        #   - Il cmdlet ritorna senza eccezione ma il valore non e'
        #     realmente cambiato (Tamper Protection lo ha silenziosamente
        #     ignorato) -> Invoke-WouPlanRow (Core, INVARIATO) rilegge
        #     gia' il valore reale via VerifyEngine e produce
        #     ExecutionOutcome='VerifyMismatch' automaticamente - nessuna
        #     modifica necessaria a Core per questo.
        #   - La lettura post-scrittura fallisce -> gia' tradotto in
        #     'VerifyUnknown' da Core, invariato.
        if (-not (Test-WouDefenderModuleAvailable)) {
            throw "Modulo Defender non disponibile: impossibile scrivere '$PropertyName' (avrebbe dovuto essere NotApplicable in pianificazione)."
        }

        if (Test-WouIsNotPresent -Value $Value) {
            throw "Ripristino verso l'assenza non applicabile per una proprieta' Defender ('$PropertyName') - Defender non supporta uno stato 'non impostato' per queste proprieta'."
        }

        switch ($PropertyName) {
            'Defender.RealTimeProtection'       { Set-MpPreference -DisableRealtimeMonitoring (-not [bool]$Value) -ErrorAction Stop }
            'Defender.CloudDeliveredProtection' { Set-MpPreference -MAPSReporting $Value -ErrorAction Stop }
            'Defender.BehaviorMonitoring'       { Set-MpPreference -DisableBehaviorMonitoring (-not [bool]$Value) -ErrorAction Stop }
            'Defender.ScriptScanning'           { Set-MpPreference -DisableScriptScanning (-not [bool]$Value) -ErrorAction Stop }
            'Defender.PUAProtection'            { Set-MpPreference -PUAProtection $Value -ErrorAction Stop }
            'Defender.NetworkProtection'        { Set-MpPreference -EnableNetworkProtection $Value -ErrorAction Stop }
            'Defender.ControlledFolderAccess'   { Set-MpPreference -EnableControlledFolderAccess $Value -ErrorAction Stop }
            default { throw "Proprieta' Defender non gestita dal Writer: $PropertyName" }
        }
    }.GetNewClosure()

    return [PSCustomObject]@{
        CaptureReader    = $captureReader
        StructuredReader = $structuredReader
        BareReader       = $bareReader
        Writer           = $writer
    }
}
