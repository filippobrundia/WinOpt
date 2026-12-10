#Requires -Version 5.1
<#
  WinOpt Unificata - Maintenance\PendingStore.ps1
  TASK 19 - Archivio delle azioni di manutenzione in sospeso (es.
  ScheduleChkdskRepair, che matura solo al prossimo riavvio).

  Persistenza su file JSON, stesso principio di StateStore.ps1 (TASK 2,
  Core) ma DELIBERATAMENTE reimplementato qui, non riusato: PendingStore
  appartiene al sottosistema Maintenance, concettualmente separato dal
  motore dei profili (stesso principio di isolamento gia' applicato a
  Diagnostics, TASK 18).

  Conserva il CONTESTO del Finding originale (FindingId/RecommendationId/
  Reason), non solo "esegui X" - al resume, il contesto permette di
  ricontrollare se il problema esiste ancora prima di agire.
#>

Set-StrictMode -Version Latest


function New-WouPendingAction {
    param(
        [Parameter(Mandatory = $true)][string]$ActionId,
        [string]$FindingId = $null,
        [string]$RecommendationId = $null,
        [Parameter(Mandatory = $true)][string]$Reason,
        [bool]$RequiresReboot = $false,
        [bool]$VerifyAfterReboot = $false
    )
    return [PSCustomObject]@{
        PendingActionId    = [guid]::NewGuid().ToString()
        ActionId           = $ActionId
        FindingId          = $FindingId
        RecommendationId   = $RecommendationId
        CreatedAt          = Get-Date
        Reason             = $Reason
        RequiresReboot     = $RequiresReboot
        VerifyAfterReboot  = $VerifyAfterReboot
    }
}


function Get-WouPendingStorePath {
    param([string]$Root)
    return (Join-Path $Root 'pending.json')
}


function Get-WouPendingActions {
    <# Ritorna sempre un array (anche vuoto, mai $null) - store assente o
       vuoto e' un caso legittimo, non un errore. #>
    param([Parameter(Mandatory = $true)][string]$Root)
    $path = Get-WouPendingStorePath -Root $Root
    if (-not (Test-Path -LiteralPath $path)) { return @() }
    try {
        $raw = Get-Content -LiteralPath $path -Raw -Encoding UTF8
        if ([string]::IsNullOrWhiteSpace($raw)) { return @() }
        $items = $raw | ConvertFrom-Json
        return @($items)
    } catch {
        throw "PendingStore corrotto o non leggibile ($path): $($_.Exception.Message)"
    }
}


function Save-WouPendingActions {
    param([Parameter(Mandatory = $true)][string]$Root, [Parameter(Mandatory = $true)][AllowEmptyCollection()][object[]]$Actions)
    if (-not (Test-Path -LiteralPath $Root)) { New-Item -ItemType Directory -Path $Root -Force | Out-Null }
    $path = Get-WouPendingStorePath -Root $Root
    ($Actions | ConvertTo-Json -Depth 10) | Out-File -LiteralPath $path -Encoding UTF8 -Force
}


function Add-WouPendingAction {
    param([Parameter(Mandatory = $true)][string]$Root, [Parameter(Mandatory = $true)]$PendingAction)
    $current = @(Get-WouPendingActions -Root $Root)
    $current += $PendingAction
    Save-WouPendingActions -Root $Root -Actions $current
    return $PendingAction
}


function Remove-WouPendingAction {
    param([Parameter(Mandatory = $true)][string]$Root, [Parameter(Mandatory = $true)][string]$PendingActionId)
    $current = @(Get-WouPendingActions -Root $Root)
    $remaining = @($current | Where-Object { $_.PendingActionId -ne $PendingActionId })
    Save-WouPendingActions -Root $Root -Actions $remaining
}


function Resolve-WouPendingActionOnResume {
    <#
      Punto di ingresso "al resume" (riavvio/ripresa) richiesto
      esplicitamente dal TASK 19: PRIMA di eseguire o dichiarare
      completata una PendingAction, ricontrolla la condizione originale
      tramite $RecheckScriptBlock (fornito dal chiamante - tipicamente una
      nuova query mirata, es. il bit dirty per CHKDSK). Se il problema non
      esiste piu': ResolvedWithoutAction, la PendingAction viene rimossa
      SENZA eseguire nulla.
    #>
    param(
        [Parameter(Mandatory = $true)]$PendingAction,
        [Parameter(Mandatory = $true)][scriptblock]$RecheckScriptBlock
    )
    $stillNeeded = & $RecheckScriptBlock
    if (-not $stillNeeded) {
        return [PSCustomObject]@{ Resolution = 'ResolvedWithoutAction'; PendingAction = $PendingAction }
    }
    return [PSCustomObject]@{ Resolution = 'StillNeeded'; PendingAction = $PendingAction }
}
