#Requires -Version 5.1
<#
  WinOpt Unificata - Domains\WindowsBaselineDomain.ps1
  TASK 9 - Primo dominio Windows reale (pilota 01_BASELINE)

  Fonte normativa: Specifica Architetturale WinOpt Unificata v2.2 (FREEZE),
  I22, §D.1; Core\VerifyEngine.ps1 (marcatore NotPresent, estensione TASK 9).

  QUESTO FILE NON E' CORE. Vive in Domains\, non in Core\, apposta: il Core
  (StateStore/AdoptionStore/RestoreEngine/VerifyEngine/PolicyEngine/
  PlanExecutor/ProfileTransitionOrchestrator/DomainAdoptionWorkflow) non
  contiene NESSUN path di registro, NESSUN nome di valore, NESSUna
  conoscenza di Windows - tutto cio' che e' specifico del registro vive
  esclusivamente qui. Questo file dipende dal Core (lo dot-sorge per
  ottenere New-WouNotPresentMarker/Test-WouIsNotPresent), non viceversa.

  SCOPE DI QUESTO FILE:
    - due primitive di registro GENERICHE, riusabili da qualunque manifest
      (Get-WouRegistryValueRaw, Set-WouRegistryValue/Remove-WouRegistryValue)
    - una fabbrica di accessor GENERICA (New-WouRegistryDomainAccessors) che,
      dato un manifest qualsiasi, produce i quattro contratti richiesti dal
      Core (CaptureReader, Reader strutturato per VerifyEngine/PolicyEngine,
      Reader "a valore nudo" per RestoreEngine, Writer) - riusata SIA dal
      pilota reale sotto sia dai test sandbox (TASK 9), senza duplicare
      logica fra i due
    - il manifest REALE del pilota: 12 proprieta' Explorer/privacy/
      consumer-experience, tutte sotto HKCU (nessun privilegio
      amministrativo richiesto), nessuna delle categorie escluse
      esplicitamente dal TASK (niente BCD/boot/BitLocker/rete/firewall/
      Defender ASR-CFA/WU complesso/servizi critici/AppX/Task Scheduler/
      pagefile/storage/TRIM/reboot)
    - la costruzione del Desired State dichiarativo per i due profili di
      test BALANCED/PERFORMANCE, nella forma esatta richiesta da
      PolicyEngine (TASK 5)


  ═══════════════════════════════════════════════════════════════════════
  GESTIONE DEL VALORE ASSENTE (vedi anche Core\VerifyEngine.ps1)
  ═══════════════════════════════════════════════════════════════════════

  Get-WouRegistryValueRaw ritorna SEMPRE { Present; Value }. Quando
  Present=$false, i Reader/CaptureReader di questo file restituiscono il
  marcatore canonico New-WouNotPresentMarker (Core\VerifyEngine.ps1) al
  posto del valore - MAI $null. Questo garantisce che:
    - una proprieta' originariamente assente venga catturata nella
      AdoptionSnapshot come "assente", non come "presente e vale null";
    - il Writer, ricevendo il marcatore durante un RestoreAdoption,
      esegua un Remove-ItemProperty invece di un Set-ItemProperty;
    - la verifica post-restore (Compare-WouValues) riconosca "assente
      contro assente" come Match sotto QUALUNQUE ComparisonType, incluso
      Numeric (vedi l'estensione in VerifyEngine.ps1: senza di essa, un
      Remove-ItemProperty riuscito su una proprieta' DWORD sarebbe stato
      segnalato come VerifyMismatch invece di Restored).
#>

Set-StrictMode -Version Latest

. (Join-Path $PSScriptRoot '..\Core\VerifyEngine.ps1')

$Script:WOU_BASELINE_DOMAIN_NAME = 'WindowsBaselinePilot'


# ─────────────────────────────────────────────────────────────────────────────
# PRIMITIVE DI REGISTRO GENERICHE (nessuna conoscenza di uno specifico
# valore - solo Hive/Path/ValueName/Type, forniti dal chiamante)
# ─────────────────────────────────────────────────────────────────────────────

function Get-WouRegistryValueRaw {
    <#
      Legge un valore di registro. Non lancia MAI un'eccezione per
      "chiave assente" o "valore assente" - li rappresenta esplicitamente
      con Present=$false. Lancia eccezione solo per errori realmente
      anomali (es. accesso negato), che il chiamante (Reader strutturato)
      trasforma in Status='ReadError', mai in una falsa assenza.
    #>
    param(
        [Parameter(Mandatory = $true)][string]$Hive,
        [Parameter(Mandatory = $true)][string]$Path,
        [Parameter(Mandatory = $true)][string]$ValueName
    )

    $fullPath = "{0}:\{1}" -f $Hive, $Path

    if (-not (Test-Path -LiteralPath $fullPath)) {
        return [PSCustomObject]@{ Present = $false; Value = $null }
    }

    try {
        $val = Get-ItemPropertyValue -LiteralPath $fullPath -Name $ValueName -ErrorAction Stop
        return [PSCustomObject]@{ Present = $true; Value = $val }
    } catch [System.Management.Automation.PSArgumentException] {
        # Chiave presente ma valore specifico assente - stato legittimo,
        # non un errore.
        return [PSCustomObject]@{ Present = $false; Value = $null }
    } catch [System.Management.Automation.ItemNotFoundException] {
        return [PSCustomObject]@{ Present = $false; Value = $null }
    }
    # Qualunque ALTRA eccezione (es. accesso negato) si propaga volutamente
    # al chiamante - non deve mai essere silenziosamente scambiata per
    # "valore assente".
}


function Set-WouRegistryValue {
    <# Scrive un valore reale, creando la chiave se non esiste ancora.
       L'eccezione, se ne emerge una, viene ri-lanciata arricchita col
       percorso/valore coinvolto (TASK 9A - richiesto per diagnosticare un
       WriteFailed reale senza dover indovinare quale proprieta' l'abbia
       causato). Il messaggio originale di .NET/PowerShell non viene
       perso, solo preceduto dal contesto. #>
    param(
        [Parameter(Mandatory = $true)][string]$Hive,
        [Parameter(Mandatory = $true)][string]$Path,
        [Parameter(Mandatory = $true)][string]$ValueName,
        [Parameter(Mandatory = $true)]$Value,
        [Parameter(Mandatory = $true)][string]$RegType
    )

    $fullPath = "{0}:\{1}" -f $Hive, $Path

    try {
        if (-not (Test-Path -LiteralPath $fullPath)) {
            New-Item -Path $fullPath -Force -ErrorAction Stop | Out-Null
        }
        Set-ItemProperty -LiteralPath $fullPath -Name $ValueName -Value $Value -Type $RegType -ErrorAction Stop
    } catch {
        throw "Scrittura fallita su '$fullPath\$ValueName' (tipo $RegType, valore '$Value'): $($_.Exception.Message)"
    }
}


function Remove-WouRegistryValue {
    <# Elimina un valore SOLO se presente - idempotente: se e' gia'
       assente, non fa nulla (non e' un errore). Eccezione arricchita col
       contesto, stesso motivo di Set-WouRegistryValue. #>
    param(
        [Parameter(Mandatory = $true)][string]$Hive,
        [Parameter(Mandatory = $true)][string]$Path,
        [Parameter(Mandatory = $true)][string]$ValueName
    )

    $fullPath = "{0}:\{1}" -f $Hive, $Path
    if (-not (Test-Path -LiteralPath $fullPath)) { return }

    $current = Get-WouRegistryValueRaw -Hive $Hive -Path $Path -ValueName $ValueName
    if ($current.Present) {
        try {
            Remove-ItemProperty -LiteralPath $fullPath -Name $ValueName -ErrorAction Stop
        } catch {
            throw "Eliminazione fallita su '$fullPath\$ValueName': $($_.Exception.Message)"
        }
    }
}


# ─────────────────────────────────────────────────────────────────────────────
# FABBRICA DI ACCESSOR GENERICA (dato un manifest, produce i 4 contratti
# richiesti dal Core - riusata sia dal pilota reale sia dai test sandbox)
# ─────────────────────────────────────────────────────────────────────────────

function Get-WouManifestEntry {
    param([Parameter(Mandatory = $true)][object[]]$Manifest, [Parameter(Mandatory = $true)][string]$Name)
    foreach ($e in $Manifest) { if ($e.Name -eq $Name) { return $e } }
    return $null
}


function New-WouRegistryDomainAccessors {
    <#
      Data una lista di voci manifest { Name; Hive; Path; ValueName;
      RegType }, produce:
        CaptureReader     : scriptblock senza parametri -> hashtable
                            Name->Valore (o marcatore NotPresent), per
                            TUTTE le voci del manifest (I22)
        StructuredReader  : scriptblock(Property) -> {Status;Value;
                            ErrorMessage} (contratto VerifyEngine/TASK 4)
        BareReader        : scriptblock(Property) -> valore o marcatore
                            NotPresent (contratto RestoreEngine/TASK 3)
        Writer            : scriptblock(Property,Value) -> scrive il
                            valore reale, o elimina la voce se Value e' il
                            marcatore NotPresent (contratto TASK 3/6)
    #>
    param([Parameter(Mandatory = $true)][object[]]$Manifest)

    $captureReader = {
        $result = @{}
        foreach ($entry in $Manifest) {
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
        $entry = Get-WouManifestEntry -Manifest $Manifest -Name $PropertyName
        if ($null -eq $entry) {
            return [PSCustomObject]@{ Status = 'ReadError'; Value = $null; ErrorMessage = "Proprieta' non nel manifest: $PropertyName" }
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
        $entry = Get-WouManifestEntry -Manifest $Manifest -Name $PropertyName
        if ($null -eq $entry) { throw "Proprieta' non nel manifest: $PropertyName" }
        $raw = Get-WouRegistryValueRaw -Hive $entry.Hive -Path $entry.Path -ValueName $entry.ValueName
        if ($raw.Present) { return $raw.Value }
        return (New-WouNotPresentMarker)
    }.GetNewClosure()

    $writer = {
        param($PropertyName, $Value)
        $entry = Get-WouManifestEntry -Manifest $Manifest -Name $PropertyName
        if ($null -eq $entry) { throw "Proprieta' non nel manifest: $PropertyName" }

        if (Test-WouIsNotPresent -Value $Value) {
            Remove-WouRegistryValue -Hive $entry.Hive -Path $entry.Path -ValueName $entry.ValueName
            return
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


# ─────────────────────────────────────────────────────────────────────────────
# MANIFEST REALE DEL PILOTA - 12 proprieta', tutte HKCU, tutte non
# distruttive, nessun reboot, coerenti con le esclusioni esplicite del
# TASK 9 (vedi motivazione nella risposta accompagnatoria)
# ─────────────────────────────────────────────────────────────────────────────

function Get-WouBaselinePilotManifest {
    $advPath = 'Software\Microsoft\Windows\CurrentVersion\Explorer\Advanced'
    $cdmPath = 'Software\Microsoft\Windows\CurrentVersion\ContentDeliveryManager'

    return @(
        [PSCustomObject]@{
            Name = 'Explorer.HideFileExt'; Hive = 'HKCU'; Path = $advPath; ValueName = 'HideFileExt'
            RegType = 'DWord'; ComparisonType = 'Numeric'
            Desired = @{
                BALANCED    = @{ ManagementState = 'Managed'; Value = 0 }
                PERFORMANCE = @{ ManagementState = 'Managed'; Value = 0 }
            }
        },
        [PSCustomObject]@{
            Name = 'Explorer.ShowHiddenFiles'; Hive = 'HKCU'; Path = $advPath; ValueName = 'Hidden'
            RegType = 'DWord'; ComparisonType = 'Numeric'
            Desired = @{
                BALANCED    = @{ ManagementState = 'Managed'; Value = 2 }
                PERFORMANCE = @{ ManagementState = 'Managed'; Value = 1 }
            }
        },
        [PSCustomObject]@{
            Name = 'Explorer.LaunchTo'; Hive = 'HKCU'; Path = $advPath; ValueName = 'LaunchTo'
            RegType = 'DWord'; ComparisonType = 'Numeric'
            Desired = @{
                BALANCED    = @{ ManagementState = 'Managed'; Value = 2 }
                PERFORMANCE = @{ ManagementState = 'Managed'; Value = 1 }
            }
        },
        [PSCustomObject]@{
            Name = 'Explorer.ShowRecentFiles'; Hive = 'HKCU'; Path = $advPath; ValueName = 'ShowRecent'
            RegType = 'DWord'; ComparisonType = 'Numeric'
            Desired = @{
                BALANCED    = @{ ManagementState = 'Managed'; Value = 1 }
                PERFORMANCE = @{ ManagementState = 'Unmanaged' }
            }
        },
        [PSCustomObject]@{
            Name = 'Explorer.ShowFrequentFolders'; Hive = 'HKCU'; Path = $advPath; ValueName = 'ShowFrequent'
            RegType = 'DWord'; ComparisonType = 'Numeric'
            Desired = @{
                BALANCED    = @{ ManagementState = 'Managed'; Value = 1 }
                PERFORMANCE = @{ ManagementState = 'Unmanaged' }
            }
        },
        [PSCustomObject]@{
            Name = 'Taskbar.SearchBoxMode'; Hive = 'HKCU'
            Path = 'Software\Microsoft\Windows\CurrentVersion\Search'; ValueName = 'SearchboxTaskbarMode'
            RegType = 'DWord'; ComparisonType = 'Numeric'
            Desired = @{
                BALANCED    = @{ ManagementState = 'Managed'; Value = 1 }
                PERFORMANCE = @{ ManagementState = 'Managed'; Value = 0 }
            }
        },
        # TASK 9B - proprieta' RIMOSSA DEFINITIVAMENTE dal pilot.
        # Storia: originariamente 'Feeds\ShellFeedsTaskbarViewMode'
        # (impostazione Windows 10 "News and interests", obsoleta su
        # Windows 11 - vedi TASK 9A). Sostituita con
        # 'Explorer\Advanced\TaskbarDa' nel TASK 9A, ipotizzando che il
        # fallimento originale fosse dovuto alla chiave obsoleta.
        # Il secondo LIVE test su Windows reale ha pero' dimostrato che
        # ANCHE TaskbarDa fallisce, con lo stesso errore
        # ("Tentativo di eseguire un'operazione non autorizzata") -
        # prova diretta che il controllo dei Widget sulla taskbar
        # richiede permessi/percorso diversi da un semplice valore
        # utente in Explorer\Advanced su questo sistema. Decisione
        # architetturale (TASK 9B): nessun workaround privilegiato
        # (niente ACL, takeown, esecuzione come SYSTEM, policy
        # macchina) per questo pilot - una proprieta' ammessa nel
        # dominio reale deve essere scrivibile in modo affidabile con
        # i permessi utente ordinari. I Widget verranno affrontati
        # separatamente, in un modulo appropriato, eventualmente
        # tramite una policy supportata. Il pilot resta a 11
        # proprieta' (nessuna voce 'Taskbar.WidgetsMode' nell'array
        # che segue).
        [PSCustomObject]@{
            Name = 'ContentDelivery.StartSuggestions'; Hive = 'HKCU'; Path = $cdmPath
            ValueName = 'SubscribedContent-338388Enabled'; RegType = 'DWord'; ComparisonType = 'Numeric'
            Desired = @{
                BALANCED    = @{ ManagementState = 'Managed'; Value = 1 }
                PERFORMANCE = @{ ManagementState = 'Managed'; Value = 0 }
            }
        },
        [PSCustomObject]@{
            Name = 'ContentDelivery.SettingsSuggestions'; Hive = 'HKCU'; Path = $cdmPath
            ValueName = 'SubscribedContent-338393Enabled'; RegType = 'DWord'; ComparisonType = 'Numeric'
            Desired = @{
                BALANCED    = @{ ManagementState = 'Managed'; Value = 1 }
                PERFORMANCE = @{ ManagementState = 'Managed'; Value = 0 }
            }
        },
        [PSCustomObject]@{
            Name = 'ContentDelivery.WelcomeTips'; Hive = 'HKCU'; Path = $cdmPath
            ValueName = 'SoftLandingEnabled'; RegType = 'DWord'; ComparisonType = 'Numeric'
            Desired = @{
                BALANCED    = @{ ManagementState = 'Unmanaged' }
                PERFORMANCE = @{ ManagementState = 'Managed'; Value = 0 }
            }
        },
        [PSCustomObject]@{
            Name = 'Privacy.AdvertisingId'; Hive = 'HKCU'
            Path = 'Software\Microsoft\Windows\CurrentVersion\AdvertisingInfo'; ValueName = 'Enabled'
            RegType = 'DWord'; ComparisonType = 'Numeric'
            Desired = @{
                BALANCED    = @{ ManagementState = 'Managed'; Value = 1 }
                PERFORMANCE = @{ ManagementState = 'Managed'; Value = 0 }
            }
        },
        [PSCustomObject]@{
            Name = 'Desktop.WallpaperStyle'; Hive = 'HKCU'
            Path = 'Control Panel\Desktop'; ValueName = 'WallpaperStyle'
            RegType = 'String'; ComparisonType = 'Exact'
            Desired = @{
                BALANCED    = @{ ManagementState = 'Unmanaged' }
                PERFORMANCE = @{ ManagementState = 'Managed'; Value = '10' }
            }
        }
    )
}


function Get-WouBaselinePilotDesiredStateSchema {
    <#
      Converte il manifest (che porta gia' con se' Desired per profilo,
      per comodita' di lettura/manutenzione in un solo posto) nella forma
      esatta richiesta da PolicyEngine\New-DomainPolicyPlan (TASK 5):
      hashtable indicizzato per proprieta', poi per profilo.
    #>
    param([Parameter(Mandatory = $true)][object[]]$Manifest)

    $schema = @{}
    foreach ($entry in $Manifest) {
        $perProfile = @{}
        foreach ($profileName in $entry.Desired.Keys) {
            $decl = $entry.Desired[$profileName]
            if ($decl.ManagementState -eq 'Managed') {
                $perProfile[$profileName] = @{
                    ManagementState = 'Managed'
                    Value           = $decl.Value
                    ComparisonType  = $entry.ComparisonType
                }
            } else {
                $perProfile[$profileName] = @{ ManagementState = 'Unmanaged' }
            }
        }
        $schema[$entry.Name] = $perProfile
    }
    return $schema
}
