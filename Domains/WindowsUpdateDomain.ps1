#Requires -Version 5.1
<#
  WinOpt Unificata - Domains\WindowsUpdateDomain.ps1
  TASK 12 - Windows Update Domain reale

  Fonte normativa: WinOpt RyzenBuild v20.15 \Modules\01_BASELINE\APPLY.ps1
  (sezione WINDOWS UPDATE) e WinOpt 2.5.8 \Modules\01_BASELINE\APPLY.ps1
  (sezione identica, verificato riga per riga). 10_ULTRA_ADDON NON tocca mai
  Windows Update in nessuna delle due suite (0 occorrenze) - motivo per cui
  le 5 proprieta' migrate qui sono Managed con lo STESSO valore in tutti e
  tre i profili: nessuna differenza inventata dove la fonte non ne ha mai
  avuta una.

  QUESTO FILE NON E' CORE. Dot-sorge WindowsBaselineDomain.ps1 per riusare
  Get-WouRegistryValueRaw/Set-WouRegistryValue/Remove-WouRegistryValue e il
  marcatore NotPresent - nessuna primitiva di registro reimplementata
  (stesso principio di riuso gia' applicato in Baseline01Domain.ps1 e
  ServicesDomain.ps1).


  ═══════════════════════════════════════════════════════════════════════
  PRINCIPIO: CONTROLLARE WINDOWS UPDATE, MAI ROMPERLO
  ═══════════════════════════════════════════════════════════════════════

  Le 5 proprieta' migrate sono ESATTAMENTE quelle gia' presenti e
  consolidate nei MASTER - nessuna policy nuova, nessun blocco permanente
  degli aggiornamenti, nessuna modifica ai servizi Windows Update (dominio
  Servizi, TASK 11, separato) o a WaaSMedicSvc. Il dominio scrive registro,
  non esegue mai scansioni Windows Update ne' installa alcunche'.


  ═══════════════════════════════════════════════════════════════════════
  NotApplicable QUI: un gate di build minima, non "l'entita' non esiste"
  ═══════════════════════════════════════════════════════════════════════

  A differenza del Services Domain (TASK 11), dove NotApplicable significa
  "il servizio non esiste affatto", per proprieta' di registro pure
  un'assenza e' normalmente solo "non ancora configurato" (ApplyDesired la
  scrive, comportamento gia' corretto in Baseline01Domain). Il TASK chiede
  pero' esplicitamente "policy assente/non supportata sulla build corrente
  -> NotApplicable" - un concetto REALMENTE diverso: non "il valore non
  c'e' ancora", ma "questa versione di Windows potrebbe non rispettare
  questa policy anche se la scrivessimo".

  Le "Active Hours" amministrate (SetActiveHours/ActiveHoursStart/
  ActiveHoursEnd) sono state introdotte in Windows 10 1703 (build 15063);
  ExcludeWUDriversInQualityUpdate in Windows 10 1607 (build 14393).
  NoAutoRebootWithLoggedOnUsers non ha una build minima nota (policy
  esistente da Windows 7/8). Ho verificato la documentazione Microsoft
  corrente per questi stessi percorsi di registro e non ho trovato prove di
  un modello sostitutivo su Windows 11 - il meccanismo classico via
  Group Policy risulta ancora quello corrente. Se il LIVE test su una build
  reale dimostrasse il contrario, il gate qui sotto e' il punto preciso da
  correggere (vedi $Script:WOU_WU_MIN_BUILD).

  Ogni proprieta' del manifest dichiara un MinBuildNumber (o $null se non
  pertinente); il Reader strutturato controlla la build del sistema PRIMA
  di leggere il valore reale - se la build e' inferiore, Status=
  'NotApplicable', mai un tentativo di lettura/scrittura che potrebbe non
  avere alcun effetto sulla versione di Windows in uso.


  ═══════════════════════════════════════════════════════════════════════
  ACTIVE HOURS: VALIDAZIONE DI RANGE
  ═══════════════════════════════════════════════════════════════════════

  La fonte valida esplicitamente Start/End (0-23) e lo SPAN massimo (18 ore
  - vincolo reale imposto da Windows dal 1703 in poi, valori oltre vengono
  ignorati/limitati dal sistema operativo). Test-WouActiveHoursRangeValid
  replica questa stessa validazione. LIMITE ONESTO: il contratto Writer del
  Core scrive UNA proprieta' alla volta (Start e End sono due proprieta'
  indipendenti, mai una coppia) - non esiste quindi un punto naturale per
  validare lo SPAN combinato al momento della singola scrittura senza
  introdurre una dipendenza incrociata fra proprieta' che il Core non
  supporta (e che non ho introdotto, non essendoci necessita' dimostrata:
  vedi "Importante" nel TASK). La validazione di range (0-23) resta invece
  applicata per-valore, in scrittura, per entrambe le proprieta'. Lo SPAN
  dei valori DICHIARATI nel manifest (8/23, span 15h) e' verificato una
  volta sola come invariante del manifest stesso (vedi test dedicato).
#>

Set-StrictMode -Version Latest

. (Join-Path $PSScriptRoot 'WindowsBaselineDomain.ps1')

$Script:WOU_WINDOWSUPDATE_DOMAIN_NAME = 'WinOpt.WindowsUpdate'
$Script:WOU_WU_PROFILES               = @('PERFORMANCE', 'BALANCED', 'AGGRESSIVE')


function Get-WouCurrentOSBuildNumber {
    <# Numero di build corrente del sistema, per il gate MinBuildNumber.
       Doppio percorso (CIM poi .NET) per robustezza - nessuno dei due e'
       un tool esterno. #>
    try {
        return [int](Get-CimInstance -ClassName Win32_OperatingSystem -ErrorAction Stop).BuildNumber
    } catch {
        return [int]([System.Environment]::OSVersion.Version.Build)
    }
}


function Test-WouActiveHoursRangeValid {
    <# Stessa validazione della fonte: Start/End in 0-23, span massimo 18
       ore (vincolo reale imposto da Windows). #>
    param([int]$Start, [int]$End)
    if ($Start -lt 0 -or $Start -gt 23) { return $false }
    if ($End -lt 0 -or $End -gt 23) { return $false }
    $span = (($End - $Start) + 24) % 24
    if ($span -gt 18) { return $false }
    return $true
}


# ─────────────────────────────────────────────────────────────────────────────
# MANIFEST REALE - 5 proprieta', identiche nei 3 profili (fonte: vedi
# intestazione del file)
# ─────────────────────────────────────────────────────────────────────────────

function Get-WouWindowsUpdateRawTable {
    $kWU   = 'SOFTWARE\Policies\Microsoft\Windows\WindowsUpdate'
    $kWUAU = "$kWU\AU"

    return @(
        [PSCustomObject]@{
            Name = 'WU.ExcludeDriversFromQualityUpdate'; Hive = 'HKLM'; Path = $kWU
            ValueName = 'ExcludeWUDriversInQualityUpdate'; RegType = 'DWord'; ComparisonType = 'Numeric'
            MinBuildNumber = 14393
            Perf = 1; Bal = 1; Agg = 1
            Note = 'Esclude i driver dagli aggiornamenti di qualita'' automatici (Windows 10 1607+)'
        },
        [PSCustomObject]@{
            Name = 'WU.NoAutoRebootWithLoggedOnUsers'; Hive = 'HKLM'; Path = $kWUAU
            ValueName = 'NoAutoRebootWithLoggedOnUsers'; RegType = 'DWord'; ComparisonType = 'Numeric'
            MinBuildNumber = $null
            Perf = 1; Bal = 1; Agg = 1
            Note = 'Non riavvia automaticamente con utenti collegati - best-effort, dipende da AUOptions non gestito qui (vedi nota nella fonte)'
        },
        [PSCustomObject]@{
            Name = 'WU.ActiveHours.Enabled'; Hive = 'HKLM'; Path = $kWU
            ValueName = 'SetActiveHours'; RegType = 'DWord'; ComparisonType = 'Numeric'
            MinBuildNumber = 15063
            Perf = 1; Bal = 1; Agg = 1
            Note = 'Abilita ore attive amministrate (Windows 10 1703+)'
        },
        [PSCustomObject]@{
            Name = 'WU.ActiveHours.Start'; Hive = 'HKLM'; Path = $kWU
            ValueName = 'ActiveHoursStart'; RegType = 'DWord'; ComparisonType = 'Numeric'
            MinBuildNumber = 15063
            Perf = 8; Bal = 8; Agg = 8
            Note = 'Inizio ore attive, 0-23 (Windows 10 1703+)'
        },
        [PSCustomObject]@{
            Name = 'WU.ActiveHours.End'; Hive = 'HKLM'; Path = $kWU
            ValueName = 'ActiveHoursEnd'; RegType = 'DWord'; ComparisonType = 'Numeric'
            MinBuildNumber = 15063
            Perf = 23; Bal = 23; Agg = 23
            Note = 'Fine ore attive, 0-23, span massimo 18h rispetto a Start (Windows 10 1703+)'
        }
    )
}


function Get-WouWindowsUpdateManifest {
    $rows = Get-WouWindowsUpdateRawTable
    return @($rows | ForEach-Object {
        [PSCustomObject]@{
            Name = $_.Name; Hive = $_.Hive; Path = $_.Path
            ValueName = $_.ValueName; RegType = $_.RegType; ComparisonType = $_.ComparisonType
            MinBuildNumber = $_.MinBuildNumber
        }
    })
}


function Get-WouWindowsUpdateDesiredStateSchema {
    $rows = Get-WouWindowsUpdateRawTable
    $schema = @{}
    foreach ($row in $rows) {
        $perProfile = @{}
        foreach ($profileName in $Script:WOU_WU_PROFILES) {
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


# ─────────────────────────────────────────────────────────────────────────────
# FABBRICA DI ACCESSOR - stesso pattern di New-WouRegistryDomainAccessors
# (TASK 9), qui con l'aggiunta del gate MinBuildNumber prima di ogni lettura/
# scrittura, e della validazione di range per Active Hours in scrittura.
# ─────────────────────────────────────────────────────────────────────────────

function Get-WouWuManifestEntry {
    param([Parameter(Mandatory = $true)][string]$Name)
    foreach ($e in (Get-WouWindowsUpdateManifest)) { if ($e.Name -eq $Name) { return $e } }
    return $null
}


function New-WouWindowsUpdateDomainAccessors {
    $manifest = Get-WouWindowsUpdateManifest

    $captureReader = {
        $currentBuild = Get-WouCurrentOSBuildNumber
        $result = @{}
        foreach ($entry in $manifest) {
            if ($null -ne $entry.MinBuildNumber -and $currentBuild -lt $entry.MinBuildNumber) {
                $result[$entry.Name] = New-WouNotPresentMarker
                continue
            }
            $raw = Get-WouRegistryValueRaw -Hive $entry.Hive -Path $entry.Path -ValueName $entry.ValueName
            if ($raw.Present) {
                $result[$entry.Name] = $raw.Value
            } else {
                $result[$entry.Name] = New-WouNotPresentMarker
            }
        }
        return $result
    }.GetNewClosure()

    $structuredReader = {
        param($PropertyName)
        $entry = Get-WouWuManifestEntry -Name $PropertyName
        if ($null -eq $entry) {
            return [PSCustomObject]@{ Status = 'ReadError'; Value = $null; ErrorMessage = "Proprieta' non nel manifest: $PropertyName" }
        }

        if ($null -ne $entry.MinBuildNumber) {
            $currentBuild = Get-WouCurrentOSBuildNumber
            if ($currentBuild -lt $entry.MinBuildNumber) {
                return [PSCustomObject]@{
                    Status = 'NotApplicable'; Value = $null
                    ErrorMessage = "Richiede build Windows >= $($entry.MinBuildNumber), corrente: $currentBuild"
                }
            }
        }

        try {
            $raw = Get-WouRegistryValueRaw -Hive $entry.Hive -Path $entry.Path -ValueName $entry.ValueName
            if ($raw.Present) {
                return [PSCustomObject]@{ Status = 'Found'; Value = $raw.Value }
            } else {
                return [PSCustomObject]@{ Status = 'NotFound'; Value = $null }
            }
        } catch {
            return [PSCustomObject]@{ Status = 'ReadError'; Value = $null; ErrorMessage = $_.Exception.Message }
        }
    }.GetNewClosure()

    $bareReader = {
        param($PropertyName)
        $entry = Get-WouWuManifestEntry -Name $PropertyName
        if ($null -eq $entry) { throw "Proprieta' non nel manifest: $PropertyName" }

        if ($null -ne $entry.MinBuildNumber) {
            $currentBuild = Get-WouCurrentOSBuildNumber
            if ($currentBuild -lt $entry.MinBuildNumber) { return (New-WouNotPresentMarker) }
        }

        $raw = Get-WouRegistryValueRaw -Hive $entry.Hive -Path $entry.Path -ValueName $entry.ValueName
        if ($raw.Present) { return $raw.Value }
        return (New-WouNotPresentMarker)
    }.GetNewClosure()

    $writer = {
        param($PropertyName, $Value)
        $entry = Get-WouWuManifestEntry -Name $PropertyName
        if ($null -eq $entry) { throw "Proprieta' non nel manifest: $PropertyName" }

        if ($null -ne $entry.MinBuildNumber) {
            $currentBuild = Get-WouCurrentOSBuildNumber
            if ($currentBuild -lt $entry.MinBuildNumber) {
                throw "Proprieta' '$PropertyName' richiede build Windows >= $($entry.MinBuildNumber) (corrente: $currentBuild) - scrittura rifiutata."
            }
        }

        if (Test-WouIsNotPresent -Value $Value) {
            Remove-WouRegistryValue -Hive $entry.Hive -Path $entry.Path -ValueName $entry.ValueName
            return
        }

        # Validazione di range per Active Hours Start/End (0-23), replicata
        # dalla fonte - vedi intestazione del file per il limite onesto
        # sulla validazione dello SPAN combinato.
        if ($PropertyName -eq 'WU.ActiveHours.Start' -or $PropertyName -eq 'WU.ActiveHours.End') {
            $intVal = [int]$Value
            if ($intVal -lt 0 -or $intVal -gt 23) {
                throw "Valore non valido per '$PropertyName': $Value (deve essere 0-23)."
            }
        }

        Set-WouRegistryValue -Hive $entry.Hive -Path $entry.Path -ValueName $entry.ValueName `
            -Value $Value -RegType $entry.RegType
    }.GetNewClosure()

    return [PSCustomObject]@{
        CaptureReader    = $captureReader
        StructuredReader = $structuredReader
        BareReader       = $bareReader
        Writer           = $writer
    }
}
