#Requires -Version 5.1
<#
  WinOpt Unificata - Domains\EdgeUIUXDomain.ps1
  TASK 16 - Edge UIUX Domain reale (preset APPLY/REVERT su file Preferences
  JSON di Edge, non un profilo)

  Fonte normativa: WinOpt v20.15 e WinOpt 2.5.8 \Modules\03_EDGE\APPLY.ps1
  (coda "PREFERENCES UTENTE") + APPLY_USER.ps1 (stessa logica, duplicata
  per essere rilanciata dopo un riavvio) - la parte deliberatamente esclusa
  dal TASK 15 (Edge Core).

  QUESTO FILE NON E' CORE.


  ═══════════════════════════════════════════════════════════════════════
  PERCHE' QUESTO DOMINIO NON RIUSA New-WouRegistryDomainAccessors
  ═══════════════════════════════════════════════════════════════════════

  Le 23 proprieta' UIUX di Edge vivono nel file "Preferences" (JSON) del
  profilo Edge, sotto chiavi ANNIDATE (es. "edge.toolbar.
  show_favorites_button", tre livelli) - non nel registro. Serve quindi un
  Reader/Writer/CaptureReader dedicato al formato JSON, con lo STESSO
  contratto a 4 funzioni gia' validato per il registro (TASK 9) ma
  un'implementazione diversa: legge l'intero file, naviga/crea il percorso
  annidato, scrive/elimina SOLO la foglia richiesta, riscrive l'intero file
  preservando ogni altra chiave (mai un file "solo le nostre chiavi").


  ═══════════════════════════════════════════════════════════════════════
  SICUREZZA: Edge aperto puo' sovrascrivere Preferences mentre scriviamo
  ═══════════════════════════════════════════════════════════════════════

  Un'istanza di Edge in esecuzione tiene il file Preferences aperto e lo
  riscrive periodicamente (autosave) - una nostra scrittura concorrente
  rischia di essere sovrascritta pochi istanti dopo, silenziosamente.
  Questo dominio NON chiude mai Edge da solo: Set-WouEdgePreferenceLeaf
  RIFIUTA la scrittura (eccezione esplicita, causa chiara) se rileva
  processi msedge.exe in esecuzione, A MENO CHE il chiamante non passi
  esplicitamente -AllowWithEdgeRunning (mai impostato di default; lo
  script LIVE lo imposta SOLO dopo aver spiegato il rischio e ottenuto una
  conferma esplicita separata dall'utente - "non killarlo silenziosamente"
  significa anche "non scrivere silenziosamente mentre e' aperto").


  ═══════════════════════════════════════════════════════════════════════
  OWNERSHIP - dominio isolato per costruzione
  ═══════════════════════════════════════════════════════════════════════

  Nessuna sovrapposizione possibile con i domini basati su registro
  (Baseline01Domain/EdgeCoreDomain/WindowsUIUXDomain): questo dominio non
  tocca MAI il registro. L'unica sovrapposizione verificabile e' interna
  a questo stesso file (percorsi JSON duplicati) - vedi
  Tests\Test-DomainOwnership.ps1.


  ═══════════════════════════════════════════════════════════════════════
  ESCLUSIONI (presenti nella fonte, non migrate)
  ═══════════════════════════════════════════════════════════════════════

  - Home page -> Google (ShowHomeButton/HomepageIsNewTabPage/
    HomepageLocation): la fonte STESSA documenta che HomepageLocation e'
    ignorata da Edge 145+ consumer senza MDM/Intune ("impostare
    manualmente da edge://settings/startHomeNTP se necessario") - non
    affidabile sulla versione corrente di Edge, coerente con "se non
    affidabile -> escluderla" (gia' principio guida nel TASK 15). Nessuna
    alternativa automatizzabile nota. Esclusa esplicitamente.
  - Welcome page "vista" (has_seen_welcome_page): e' un flag "gia' vista",
    non una preferenza UIUX ripetibile in senso stretto (una volta
    marcato, REVERT non ha un significato reale utile - "farla ricomparire"
    non e' mai stato un obiettivo della fonte). Escluso per evitare un
    APPLY/REVERT senza scopo pratico.
#>

Set-StrictMode -Version Latest

. (Join-Path $PSScriptRoot 'WindowsBaselineDomain.ps1')
. (Join-Path $PSScriptRoot '..\Core\DomainAdoptionWorkflow.ps1')
. (Join-Path $PSScriptRoot '..\Core\PolicyEngine.ps1')
. (Join-Path $PSScriptRoot '..\Core\PlanExecutor.ps1')

$Script:WOU_EDGEUIUX_DOMAIN_NAME = 'WinOpt.EdgeUIUX'
$Script:WOU_EDGEUIUX_STATE_BASELINE = 'BASELINE'
$Script:WOU_EDGEUIUX_STATE_UIUX     = 'UIUX'


function Get-WouEdgePreferencesFilePath {
    return Join-Path $env:LOCALAPPDATA 'Microsoft\Edge\User Data\Default\Preferences'
}


function Test-WouEdgeProcessRunning {
    return [bool](Get-Process -Name 'msedge' -ErrorAction SilentlyContinue)
}


function Get-WouEdgePreferencesDocument {
    param([string]$Path = (Get-WouEdgePreferencesFilePath))

    if (-not (Test-Path -LiteralPath $Path)) {
        return [PSCustomObject]@{}
    }
    try {
        $raw = Get-Content -LiteralPath $Path -Raw -Encoding UTF8
        if ([string]::IsNullOrWhiteSpace($raw)) { return [PSCustomObject]@{} }
        return ($raw | ConvertFrom-Json)
    } catch {
        throw "Preferences JSON non leggibile o corrotto ($Path): $($_.Exception.Message)"
    }
}


function Get-WouJsonLeafValue {
    param([Parameter(Mandatory = $true)]$Document, [Parameter(Mandatory = $true)][string]$DotPath)

    $parts = $DotPath -split '\.'
    $cur = $Document
    foreach ($part in $parts) {
        if ($null -eq $cur) { return [PSCustomObject]@{ Present = $false; Value = $null } }
        if ($cur -isnot [System.Management.Automation.PSCustomObject]) { return [PSCustomObject]@{ Present = $false; Value = $null } }
        $names = @($cur.PSObject.Properties | ForEach-Object { $_.Name })
        if ($names -notcontains $part) { return [PSCustomObject]@{ Present = $false; Value = $null } }
        $cur = $cur.$part
    }
    return [PSCustomObject]@{ Present = $true; Value = $cur }
}


function Set-WouEdgePreferenceLeaf {
    param(
        [Parameter(Mandatory = $true)][string]$DotPath,
        [Parameter(Mandatory = $true)]$Value,
        [switch]$AllowWithEdgeRunning
    )

    if ((Test-WouEdgeProcessRunning) -and (-not $AllowWithEdgeRunning)) {
        throw "EDGE_RUNNING: Microsoft Edge risulta in esecuzione - una scrittura concorrente sul file Preferences rischia di essere sovrascritta silenziosamente dall'autosave di Edge. Nessuna scrittura tentata. Chiudi Edge oppure autorizza esplicitamente (-AllowWithEdgeRunning, solo dopo conferma interattiva - vedi script LIVE)."
    }

    $path = Get-WouEdgePreferencesFilePath
    $doc = Get-WouEdgePreferencesDocument -Path $path

    $parts = $DotPath -split '\.'
    $leafName = $parts[-1]
    $parentParts = $parts[0..($parts.Count - 2)]

    $cur = $doc
    foreach ($part in $parentParts) {
        $names = @($cur.PSObject.Properties | ForEach-Object { $_.Name })
        if ($names -notcontains $part -or $null -eq $cur.$part -or $cur.$part -isnot [System.Management.Automation.PSCustomObject]) {
            $cur | Add-Member -NotePropertyName $part -NotePropertyValue ([PSCustomObject]@{}) -Force
        }
        $cur = $cur.$part
    }

    if (Test-WouIsNotPresent -Value $Value) {
        $names = @($cur.PSObject.Properties | ForEach-Object { $_.Name })
        if ($names -contains $leafName) {
            $cur.PSObject.Properties.Remove($leafName)
        }
    } else {
        $cur | Add-Member -NotePropertyName $leafName -NotePropertyValue $Value -Force
    }

    $parentDir = Split-Path -Path $path -Parent
    if (-not (Test-Path -LiteralPath $parentDir)) {
        New-Item -ItemType Directory -Path $parentDir -Force | Out-Null
    }
    ($doc | ConvertTo-Json -Depth 50) | Out-File -LiteralPath $path -Encoding UTF8 -Force
}


# ─────────────────────────────────────────────────────────────────────────────
# MANIFEST - 23 proprieta' JSON annidate
# ─────────────────────────────────────────────────────────────────────────────

function Get-WouEdgeUIUXRawTable {
    return @(
        [PSCustomObject]@{ Name = 'EdgeUIUX.TabGroups.Enabled';               DotPath = 'browser.enable_tab_groups';                       Value = $false }
        [PSCustomObject]@{ Name = 'EdgeUIUX.TabGroups.CollapseFreezing';      DotPath = 'browser.tab_groups_collapse_freezing';            Value = $false }
        [PSCustomObject]@{ Name = 'EdgeUIUX.Toolbar.AppsButton';              DotPath = 'browser.show_toolbar_apps_button';                Value = $true }
        [PSCustomObject]@{ Name = 'EdgeUIUX.Toolbar.BookmarksButton';         DotPath = 'browser.show_toolbar_bookmarks_button';           Value = $false }
        [PSCustomObject]@{ Name = 'EdgeUIUX.Toolbar.DownloadsButton';         DotPath = 'browser.show_toolbar_downloads_button';           Value = $true }
        [PSCustomObject]@{ Name = 'EdgeUIUX.Toolbar.HistoryButton';           DotPath = 'browser.show_toolbar_history_button';             Value = $true }
        [PSCustomObject]@{ Name = 'EdgeUIUX.Toolbar.PerformanceCenterButton'; DotPath = 'browser.show_toolbar_performance_center_button';  Value = 0
            Note = 'Fedele alla fonte: intero (0), non booleano, a differenza degli altri toolbar button - incoerenza della fonte stessa, portata cosi'' com''e''.' }
        [PSCustomObject]@{ Name = 'EdgeUIUX.Toolbar.ShareButton';             DotPath = 'browser.show_toolbar_share_button';               Value = $false }
        [PSCustomObject]@{ Name = 'EdgeUIUX.Toolbar.WebCaptureButton';        DotPath = 'browser.show_toolbar_web_capture_button';         Value = $true }
        [PSCustomObject]@{ Name = 'EdgeUIUX.Toolbar.SplitWindowButton';       DotPath = 'browser.show_edge_split_window_toolbar_button';   Value = $true }
        [PSCustomObject]@{ Name = 'EdgeUIUX.BookmarkBar.ShowOnAllTabs';       DotPath = 'bookmark_bar.show_on_all_tabs';                   Value = $false }
        [PSCustomObject]@{ Name = 'EdgeUIUX.EdgeToolbar.FavoritesButton';     DotPath = 'edge.toolbar.show_favorites_button';              Value = $false }
        [PSCustomObject]@{ Name = 'EdgeUIUX.EdgeToolbar.CollectionsButton';   DotPath = 'edge.toolbar.show_collections_button';            Value = $false }
        [PSCustomObject]@{ Name = 'EdgeUIUX.EdgeToolbar.SplitScreen';         DotPath = 'edge.toolbar.show_split_screen';                  Value = $true }
        [PSCustomObject]@{ Name = 'EdgeUIUX.EdgeToolbar.HistoryButton';       DotPath = 'edge.toolbar.show_history_button';                Value = $true }
        [PSCustomObject]@{ Name = 'EdgeUIUX.EdgeToolbar.AppsButton';          DotPath = 'edge.toolbar.show_apps_button';                   Value = $true }
        [PSCustomObject]@{ Name = 'EdgeUIUX.EdgeToolbar.DownloadsButton';     DotPath = 'edge.toolbar.show_downloads_button';              Value = $true }
        [PSCustomObject]@{ Name = 'EdgeUIUX.EdgeToolbar.PerformanceButton';   DotPath = 'edge.toolbar.show_performance_button';            Value = $false }
        [PSCustomObject]@{ Name = 'EdgeUIUX.EdgeToolbar.VpnButton';           DotPath = 'edge.toolbar.show_vpn_button';                    Value = $false }
        [PSCustomObject]@{ Name = 'EdgeUIUX.EdgeToolbar.DropButton';          DotPath = 'edge.toolbar.show_drop_button';                   Value = $false }
        [PSCustomObject]@{ Name = 'EdgeUIUX.EdgeToolbar.WebCapture';          DotPath = 'edge.toolbar.show_web_capture';                   Value = $true }
        [PSCustomObject]@{ Name = 'EdgeUIUX.EdgeToolbar.ShareButton';         DotPath = 'edge.toolbar.show_share_button';                  Value = $false }
        [PSCustomObject]@{ Name = 'EdgeUIUX.EdgeToolbar.FeedbackButton';      DotPath = 'edge.toolbar.show_feedback_button';               Value = $false }
    )
}

function Get-WouEdgeUIUXPropertyNames {
    return @((Get-WouEdgeUIUXRawTable).Name)
}

function Get-WouEdgeUIUXManifest {
    $rows = Get-WouEdgeUIUXRawTable
    return @($rows | ForEach-Object { [PSCustomObject]@{ Name = $_.Name; DotPath = $_.DotPath } })
}


function Get-WouEdgeUIUXDesiredStateSchema {
    $rows = Get-WouEdgeUIUXRawTable
    $schema = @{}
    foreach ($row in $rows) {
        $cmpType = if ($row.Value -is [bool]) { 'Boolean' } else { 'Numeric' }
        $schema[$row.Name] = @{
            $Script:WOU_EDGEUIUX_STATE_BASELINE = @{ ManagementState = 'Unmanaged' }
            $Script:WOU_EDGEUIUX_STATE_UIUX     = @{ ManagementState = 'Managed'; Value = $row.Value; ComparisonType = $cmpType }
        }
    }
    return $schema
}


function Get-WouEdgeUIUXManifestEntry {
    param([string]$Name)
    foreach ($e in (Get-WouEdgeUIUXRawTable)) { if ($e.Name -eq $Name) { return $e } }
    return $null
}


# ─────────────────────────────────────────────────────────────────────────────
# ACCESSOR
# ─────────────────────────────────────────────────────────────────────────────

function New-WouEdgeUIUXDomainAccessors {
    param([switch]$AllowWithEdgeRunning)

    $manifest = Get-WouEdgeUIUXRawTable

    $captureReader = {
        $doc = Get-WouEdgePreferencesDocument
        $result = @{}
        foreach ($entry in $manifest) {
            $leaf = Get-WouJsonLeafValue -Document $doc -DotPath $entry.DotPath
            if ($leaf.Present) { $result[$entry.Name] = $leaf.Value } else { $result[$entry.Name] = New-WouNotPresentMarker }
        }
        return $result
    }.GetNewClosure()

    $structuredReader = {
        param($PropertyName)
        $entry = Get-WouEdgeUIUXManifestEntry -Name $PropertyName
        if ($null -eq $entry) {
            return [PSCustomObject]@{ Status = 'ReadError'; Value = $null; ErrorMessage = "Proprieta' non nel manifest: $PropertyName" }
        }
        try {
            $doc = Get-WouEdgePreferencesDocument
            $leaf = Get-WouJsonLeafValue -Document $doc -DotPath $entry.DotPath
            if ($leaf.Present) { return [PSCustomObject]@{ Status = 'Found'; Value = $leaf.Value } }
            return [PSCustomObject]@{ Status = 'NotFound'; Value = $null }
        } catch {
            return [PSCustomObject]@{ Status = 'ReadError'; Value = $null; ErrorMessage = $_.Exception.Message }
        }
    }.GetNewClosure()

    $bareReader = {
        param($PropertyName)
        $entry = Get-WouEdgeUIUXManifestEntry -Name $PropertyName
        if ($null -eq $entry) { throw "Proprieta' non nel manifest: $PropertyName" }
        $doc = Get-WouEdgePreferencesDocument
        $leaf = Get-WouJsonLeafValue -Document $doc -DotPath $entry.DotPath
        if ($leaf.Present) { return $leaf.Value }
        return (New-WouNotPresentMarker)
    }.GetNewClosure()

    $writer = {
        param($PropertyName, $Value)
        $entry = Get-WouEdgeUIUXManifestEntry -Name $PropertyName
        if ($null -eq $entry) { throw "Proprieta' non nel manifest: $PropertyName" }
        Set-WouEdgePreferenceLeaf -DotPath $entry.DotPath -Value $Value -AllowWithEdgeRunning:$AllowWithEdgeRunning
    }.GetNewClosure()

    return [PSCustomObject]@{
        CaptureReader    = $captureReader
        StructuredReader = $structuredReader
        BareReader       = $bareReader
        Writer           = $writer
    }
}


# ─────────────────────────────────────────────────────────────────────────────
# APPLY / REVERT
# ─────────────────────────────────────────────────────────────────────────────

function Invoke-WouEdgeUIUXApply {
    param(
        [Parameter(Mandatory = $true)][string]$StatePath,
        [Parameter(Mandatory = $true)][string]$AdoptionRoot,
        [switch]$AllowWithEdgeRunning
    )

    $accessors = New-WouEdgeUIUXDomainAccessors -AllowWithEdgeRunning:$AllowWithEdgeRunning
    $domainDef = [PSCustomObject]@{
        Name          = $Script:WOU_EDGEUIUX_DOMAIN_NAME
        Properties    = Get-WouEdgeUIUXPropertyNames
        CaptureReader = $accessors.CaptureReader
    }
    $adoption = Invoke-WouDomainAdoption -StatePath $StatePath -AdoptionRoot $AdoptionRoot -DomainDefinition $domainDef
    if ($adoption.Result -ne 'Adopted') {
        return [PSCustomObject]@{ Phase = 'Adoption'; Result = $adoption.Result; Reason = $adoption.Reason; PlanOutcome = $null; Rows = @() }
    }

    $schema = Get-WouEdgeUIUXDesiredStateSchema
    $plan = New-DomainPolicyPlan -Domain $Script:WOU_EDGEUIUX_DOMAIN_NAME -DesiredStateSchema $schema `
                -SourceProfile $Script:WOU_EDGEUIUX_STATE_BASELINE -TargetProfile $Script:WOU_EDGEUIUX_STATE_UIUX `
                -Reader $accessors.StructuredReader -AdoptionRoot $AdoptionRoot
    $exec = Invoke-WouPlanExecution -Plan $plan -Writer $accessors.Writer -Reader $accessors.StructuredReader -AdoptionRoot $AdoptionRoot

    return [PSCustomObject]@{ Phase = 'Apply'; Result = 'Applied'; Reason = $null; PlanOutcome = $exec.PlanOutcome; Rows = $exec.Rows }
}


function Invoke-WouEdgeUIUXRevert {
    param(
        [Parameter(Mandatory = $true)][string]$StatePath,
        [Parameter(Mandatory = $true)][string]$AdoptionRoot,
        [switch]$AllowWithEdgeRunning
    )

    $accessors = New-WouEdgeUIUXDomainAccessors -AllowWithEdgeRunning:$AllowWithEdgeRunning
    $snap = Test-DomainAdoptionSnapshot -Root $AdoptionRoot -Domain $Script:WOU_EDGEUIUX_DOMAIN_NAME
    if ($snap.Status -ne 'Valid') {
        return [PSCustomObject]@{ Phase = 'Revert'; Result = 'NoAdoptionSnapshot'; Reason = "Nessuna AdoptionSnapshot valida per $Script:WOU_EDGEUIUX_DOMAIN_NAME - APPLY non e' mai stato eseguito con successo. Nessuna modifica effettuata."; PlanOutcome = $null; Rows = @() }
    }

    $schema = Get-WouEdgeUIUXDesiredStateSchema
    $plan = New-DomainPolicyPlan -Domain $Script:WOU_EDGEUIUX_DOMAIN_NAME -DesiredStateSchema $schema `
                -SourceProfile $Script:WOU_EDGEUIUX_STATE_UIUX -TargetProfile $Script:WOU_EDGEUIUX_STATE_BASELINE `
                -Reader $accessors.StructuredReader -AdoptionRoot $AdoptionRoot
    $exec = Invoke-WouPlanExecution -Plan $plan -Writer $accessors.Writer -Reader $accessors.StructuredReader -AdoptionRoot $AdoptionRoot

    return [PSCustomObject]@{ Phase = 'Revert'; Result = 'Reverted'; Reason = $null; PlanOutcome = $exec.PlanOutcome; Rows = $exec.Rows }
}
