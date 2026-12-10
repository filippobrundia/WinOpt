#Requires -Version 5.1
<#
  WinOpt Unificata - State\StateMigration.ps1
  TASK 20 - Politica esplicita per lo State pre-release (§12 del TASK).

  ═══════════════════════════════════════════════════════════════════════
  DECISIONE ESPLICITA: REJECT + ARCHIVE, MAI MIGRAZIONE SILENZIOSA
  ═══════════════════════════════════════════════════════════════════════

  Lo schema v2 (StateStore.ps1, TASK 2) e' quello usato fin dall'inizio di
  questo progetto - non esiste, in tutta la storia di questa build, uno
  State v1 realmente prodotto da versioni precedenti (progetto
  pre-release). La politica dichiarata qui e' quindi FORWARD-LOOKING: se
  mai venisse incontrato uno State con SchemaVersion diverso da quello
  atteso (v1 di un ipotetico prototipo precedente, o un file corrotto),
  la politica e':

    REJECT + ARCHIVE, MAI MIGRAZIONE AUTOMATICA SILENZIOSA.

  Motivazione: una migrazione automatica presume di sapere come tradurre
  correttamente OGNI campo di uno schema precedente - un'assunzione che,
  se sbagliata anche in un solo punto, puo' applicare silenziosamente
  AdoptionSnapshot o stato di profilo INCOERENTI con la realta' del
  sistema. Lo stesso principio "No False Positives"/"mai un'assunzione
  ottimistica" gia' applicato in tutto il progetto (TASK 11, 18, 19) vale
  anche qui: e' piu' sicuro ripartire da uno stato pulito (con una nuova
  adozione, che cattura la realta' REALE della macchina) che tentare di
  reinterpretare dati di formato incerto.

  Il file precedente NON viene mai cancellato: viene rinominato con un
  suffisso timestampato (archiviato) e l'utente viene informato
  esplicitamente - nessuna perdita silenziosa di dati, nessuna
  applicazione silenziosa di dati potenzialmente incoerenti.
#>

Set-StrictMode -Version Latest

$Script:WOU_EXPECTED_STATE_SCHEMA_VERSION = 2


function Get-WouStateSchemaVersion {
    <# Ritorna il numero di schema dichiarato nel file, o $null se
       assente/illeggibile - MAI un default ottimistico (es. presumere v2
       su un file che non lo dichiara affatto). #>
    param([Parameter(Mandatory = $true)][string]$StatePath)
    if (-not (Test-Path -LiteralPath $StatePath)) { return $null }
    try {
        $raw = Get-Content -LiteralPath $StatePath -Raw -Encoding UTF8
        if ([string]::IsNullOrWhiteSpace($raw)) { return $null }
        $obj = $raw | ConvertFrom-Json
        if ($obj.PSObject.Properties.Name -contains 'SchemaVersion') { return [int]$obj.SchemaVersion }
        return $null
    } catch {
        return $null
    }
}


function Invoke-WouStatePreflightCheck {
    <#
      Da chiamare PRIMA di qualunque uso dello State esistente (avvio
      Home/CLI/GUI). Ritorna una decisione strutturata, MAI un'azione gia'
      eseguita silenziosamente:
        'Ready'           - schema atteso, nessuna azione necessaria
        'NoExistingState' - nessuno State presente (prima esecuzione)
        'Archived'        - schema diverso/illeggibile: ARCHIVIATO
                             (rinominato), pronto per una nuova adozione
                             pulita
    #>
    param([Parameter(Mandatory = $true)][string]$StatePath)

    if (-not (Test-Path -LiteralPath $StatePath)) {
        return [PSCustomObject]@{ Decision = 'NoExistingState'; ArchivedPath = $null; DetectedVersion = $null }
    }

    $version = Get-WouStateSchemaVersion -StatePath $StatePath
    if ($version -eq $Script:WOU_EXPECTED_STATE_SCHEMA_VERSION) {
        return [PSCustomObject]@{ Decision = 'Ready'; ArchivedPath = $null; DetectedVersion = $version }
    }

    $timestamp = Get-Date -Format 'yyyyMMdd_HHmmss'
    $archivedPath = "$StatePath.v$($version).archived_$timestamp"
    try {
        Move-Item -LiteralPath $StatePath -Destination $archivedPath -Force
    } catch {
        # Se anche l'archiviazione fallisce, non tentare comunque di
        # leggere/usare il file originale - segnala e basta.
        return [PSCustomObject]@{ Decision = 'Archived'; ArchivedPath = $null; DetectedVersion = $version; ArchiveError = $_.Exception.Message }
    }
    return [PSCustomObject]@{ Decision = 'Archived'; ArchivedPath = $archivedPath; DetectedVersion = $version }
}
