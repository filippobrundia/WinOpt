#Requires -Version 5.1
<#
  WinOpt Unificata - State\ActionHistory.ps1
  TASK 20 - Punto architetturale aperto: cronologia persistente e
  strutturata (§11), non un log testuale ingestibile.

  Persistenza JSON (array strutturato), stesso principio di
  PendingStore.ps1 (TASK 19) - reimplementato qui deliberatamente
  self-contained. Rotazione semplice: mantiene le N voci piu' recenti nel
  file principale, evitando crescita illimitata (§18) senza introdurre un
  meccanismo di rotazione complesso.
#>

Set-StrictMode -Version Latest

$Script:WOU_HISTORY_MAX_ENTRIES = 1000


function New-WouHistoryEntry {
    param(
        [Parameter(Mandatory = $true)][string]$OperationType,   # es. 'ProfileTransition','UIUXApply','UIUXRevert','SoftwareInstall','MaintenanceAction'
        [string]$Domain = $null,
        [string]$SourceProfile = $null,
        [string]$TargetProfile = $null,
        [Parameter(Mandatory = $true)][string]$Action,
        [Parameter(Mandatory = $true)][string]$Outcome,
        [bool]$RebootRequired = $false,
        $Details = $null
    )
    return [PSCustomObject]@{
        # TASK RC2 (fix stabilizzazione): Timestamp SEMPRE una stringa ISO
        # 8601 round-trip ('o'), MAI un oggetto [datetime] reale. ROOT
        # CAUSE del crash History reale: [datetime] serializzato via
        # ConvertTo-Json in Windows PowerShell 5.1 produce un oggetto
        # COMPLESSO (con proprieta' value/DisplayHint/DateTime, mai una
        # stringa semplice) - alla rilettura (ConvertFrom-Json),
        # PowerShell 5.1 NON lo ricostruisce come [datetime], ma come
        # PSCustomObject - un cast diretto [datetime]$e.Timestamp (usato
        # sia in GUI sia in CLI, PRIMA di questo fix) falliva quindi
        # SEMPRE per ogni entry scritta prima di questo fix. Una stringa
        # ISO e' un valore JSON semplice, mai ambiguo alla rilettura.
        Timestamp      = (Get-Date).ToString('o')
        OperationType  = $OperationType
        Domain         = $Domain
        SourceProfile  = $SourceProfile
        TargetProfile  = $TargetProfile
        Action         = $Action
        Outcome        = $Outcome
        RebootRequired = $RebootRequired
        Details        = $Details
    }
}


function Get-WouHistoryStorePath {
    param([string]$Root)
    return (Join-Path $Root 'history.json')
}


function ConvertTo-WouHistoryFlatArray {
    <#
      TASK RC2 (fix dopo evidenza Windows reale) - normalizzazione
      DIFENSIVA esplicita del risultato di ConvertFrom-Json. La
      riproduzione fedele su PowerShell 7/Core (Linux) NON manifesta
      alcuna anomalia (verificato passo-passo: 3 entry scritte -> 3
      lette, ad ogni fase) - il comportamento segnalato su Windows
      PowerShell 5.1 (3 -> 1) non e' stato riproducibile qui, quindi
      QUESTA funzione applica la normalizzazione RICHIESTA esplicitamente
      come difesa robusta, indipendente dalla causa esatta: gestisce sia
      un array GIA' piatto, sia il caso (ipotizzato per WinPS5.1, non
      confermato empiricamente in questo ambiente) in cui l'array a
      livello superiore risulti annidato come UN SOLO elemento
      contenitore. MAI una normalizzazione ricorsiva profonda (che
      rischierebbe di disfare un campo Details che fosse esso stesso un
      array/oggetto complesso) - solo UN livello di appiattimento.
    #>
    param($Parsed)

    if ($null -eq $Parsed) { return @() }

    # Caso normale (gia' verificato qui): un array piatto di
    # PSCustomObject - ogni elemento e' un'ENTRY vera (ha almeno una
    # proprieta' tipica di un'entry History), non un altro contenitore.
    #
    # BUG REALE TROVATO IN TEST (stesso identico difetto gia' documentato
    # in TASK 21B-C, DeepVerify.ps1): "Argument types do not match" -
    # System.Collections.Generic.List[object] avvolto in @() puo'
    # produrre questo errore in determinati contesti. Fix: array
    # semplice (+=), MAI List[object], coerente col resto del progetto.
    $asArray = @($Parsed)
    $flat = @()
    foreach ($item in $asArray) {
        if ($null -eq $item) { continue }
        # Un elemento e' considerato un CONTENITORE annidato (da
        # appiattire) solo se e' ESSO STESSO un array/collezione (mai un
        # PSCustomObject, mai una stringa) - un'entry History vera e'
        # sempre un PSCustomObject con proprieta' nominate, mai un array.
        $isNestedContainer = ($item -is [System.Array]) -or (
            ($item -is [System.Collections.IEnumerable]) -and
            (-not ($item -is [string])) -and
            (-not ($item -is [System.Management.Automation.PSCustomObject]))
        )
        if ($isNestedContainer) {
            foreach ($sub in $item) { if ($null -ne $sub) { $flat += $sub } }
        } else {
            $flat += $item
        }
    }
    return @($flat)
}


function Get-WouHistoryEntries {
    <#
      Ritorna sempre un array (anche vuoto) - mai $null. -Last limita il
      numero di voci piu' recenti restituite (per una UI che mostra solo
      le ultime N, senza dover caricare tutto).

      TASK RC2 (fix dopo evidenza Windows reale) - il risultato di
      ConvertFrom-Json viene ora passato attraverso
      ConvertTo-WouHistoryFlatArray (normalizzazione difensiva esplicita)
      invece di un semplice @() - vedi quella funzione per il dettaglio.
      Aggiunta anche una DIAGNOSTICA "best effort" (mai un'eccezione se
      fallisce): se il conteggio di entry DOPO il parsing risulta
      SOSPETTOSAMENTE inferiore al numero di elementi top-level separati
      da virgola nel JSON grezzo, viene scritto un file
      'history.diag.log' accanto al file History stesso, con RAW JSON,
      tipo restituito da ConvertFrom-Json e conteggi ad ogni fase - cosi'
      se il problema si ripresentasse su Windows, la diagnostica
      richiesta e' gia' disponibile senza un ulteriore giro di fix.
    #>
    param([Parameter(Mandatory = $true)][string]$Root, [int]$Last = 0)
    $path = Get-WouHistoryStorePath -Root $Root
    if (-not (Test-Path -LiteralPath $path)) { return @() }
    try {
        $raw = Get-Content -LiteralPath $path -Raw -Encoding UTF8
        if ([string]::IsNullOrWhiteSpace($raw)) { return @() }
        $parsed = $raw | ConvertFrom-Json
        $entries = @(ConvertTo-WouHistoryFlatArray -Parsed $parsed)

        # Diagnostica best-effort - MAI un'eccezione se questo blocco
        # stesso fallisce (e' solo un aiuto per una futura diagnosi, non
        # deve mai interferire con la lettura reale).
        try {
            $topLevelCommaEstimate = 1
            if ($raw.TrimStart().StartsWith('[')) {
                $topLevelCommaEstimate = ([regex]::Matches($raw, '(?m)^\s*\{')).Count
                if ($topLevelCommaEstimate -eq 0) { $topLevelCommaEstimate = 1 }
            }
            if ($entries.Count -lt $topLevelCommaEstimate) {
                $diagPath = Join-Path (Split-Path -Path $path -Parent) 'history.diag.log'
                $diagLines = @(
                    "[$(Get-Date -Format 'o')] ANOMALIA RILEVATA in Get-WouHistoryEntries"
                    "  Stima elementi top-level (conteggio '{' a inizio riga): $topLevelCommaEstimate"
                    "  Entry effettivamente normalizzate: $($entries.Count)"
                    "  Tipo restituito da ConvertFrom-Json: $(if ($null -eq $parsed) { '(null)' } else { $parsed.GetType().FullName })"
                    "  @(parsed).Count: $(@($parsed).Count)"
                    "  RAW JSON:"
                    $raw
                    "  ---"
                )
                Add-Content -LiteralPath $diagPath -Value ($diagLines -join "`r`n") -Encoding UTF8
            }
        } catch { }

        if ($Last -gt 0 -and $entries.Count -gt $Last) {
            return @($entries | Select-Object -Last $Last)
        }
        return $entries
    } catch {
        throw "ActionHistory corrotta o non leggibile ($path): $($_.Exception.Message)"
    }
}


function Add-WouHistoryEntry {
    <#
      Aggiunge una voce, applicando la rotazione (mantiene solo le
      ultime WOU_HISTORY_MAX_ENTRIES) - mai una crescita illimitata.

      TASK RC2 (fix dopo log Windows reale) - ROOT CAUSE del "Count=1"
      DIMOSTRATA empiricamente (10 scritture concorrenti da runspace
      paralleli -> 1 sola sopravvive nel file finale, file comunque
      VALIDO, mai corrotto): questa funzione faceva un read-modify-write
      SENZA alcuna sincronizzazione - quando piu' azioni GUI (Maintenance/
      Software/Clean, ciascuna nella propria runspace async) scrivono in
      History quasi simultaneamente, l'ULTIMO scrittore a completare
      sovrascrive silenziosamente il lavoro di TUTTI gli altri (mai un
      errore, solo PERDITA di entry - coerente con un file di ~10KB
      contenente una sola entry con un campo Details verboso, es. output
      nativo DISM/CHKDSK). Fix: l'intera sequenza lettura-modifica-
      scrittura e' ora protetta da un Mutex GLOBALE a livello di sistema
      (sincronizza fra PROCESSI/runspace diversi, non solo thread dello
      stesso processo) - un timeout di 10s evita un blocco indefinito in
      caso di problema; il rilascio e' garantito da un finally.
    #>
    param([Parameter(Mandatory = $true)][string]$Root, [Parameter(Mandatory = $true)]$Entry)

    if (-not (Test-Path -LiteralPath $Root)) { New-Item -ItemType Directory -Path $Root -Force | Out-Null }

    $mutex = New-Object System.Threading.Mutex($false, 'Global\WinOptUnificata_HistoryWriteLock')
    $acquired = $false
    try {
        $acquired = $mutex.WaitOne(10000)
        if (-not $acquired) {
            throw "Impossibile acquisire il lock di scrittura History entro 10 secondi - un'altra operazione potrebbe essere bloccata."
        }

        $current = @(Get-WouHistoryEntries -Root $Root)
        $current += $Entry
        if ($current.Count -gt $Script:WOU_HISTORY_MAX_ENTRIES) {
            $current = @($current | Select-Object -Last $Script:WOU_HISTORY_MAX_ENTRIES)
        }

        $path = Get-WouHistoryStorePath -Root $Root
        ($current | ConvertTo-Json -Depth 10) | Out-File -LiteralPath $path -Encoding UTF8 -Force
        return $Entry
    } finally {
        if ($acquired) { $mutex.ReleaseMutex() }
        $mutex.Dispose()
    }
}


function Get-WouHistoryEntryTimestampDisplay {
    <#
      TASK RC2 (fix stabilizzazione) - punto di ingresso UNICO e SICURO
      da usare in GUI/CLI: prende l'INTERA entry (non solo il valore
      Timestamp) e gestisce anche il caso in cui la proprieta' Timestamp
      sia interamente ASSENTE dall'oggetto (non solo null) - QUESTO era
      l'errore GUI reale ("Impossibile trovare la proprieta' 'Timestamp'
      in questo oggetto"): sotto Set-StrictMode, un accesso diretto a
      $entry.Timestamp su un oggetto privo di quella proprieta' lancia
      un'eccezione PRIMA ancora che qualunque normalizzazione possa
      intervenire. Mai un'eccezione, mai una data inventata.
    #>
    param($Entry, [string]$Format = 'yyyy-MM-dd HH:mm')
    if ($null -eq $Entry) { return '(data non disponibile)' }
    $propNames = @($Entry.PSObject.Properties.Name)
    if ($propNames -notcontains 'Timestamp') { return '(data non disponibile)' }
    return Get-WouHistoryTimestampDisplay -RawValue $Entry.Timestamp -Format $Format
}


function ConvertTo-WouHistoryTimestamp {
    <#
      TASK RC2 (fix stabilizzazione) - reader ROBUSTO, condiviso da GUI e
      CLI (mai duplicato - stesso backend). Normalizza un valore
      Timestamp GREZZO nel formato in cui puo' effettivamente trovarsi su
      disco, senza MAI lanciare un'eccezione:
        - stringa ISO 8601 (formato NUOVO, da questo fix in poi)
        - [datetime] reale (se mai scritto/letto direttamente in memoria)
        - stringa locale/altro formato riconoscibile da [datetime]::Parse
        - PSCustomObject con proprieta' .value (risultato di
          ConvertFrom-Json su un [datetime] serializzato da
          ConvertTo-Json in Windows PowerShell 5.1 - il formato LEGACY
          che causava il crash reale)
        - PSCustomObject con proprieta' .DateTime (variante dello stesso
          problema)
        - assente/null/non riconoscibile -> $null (MAI un'eccezione, MAI
          una data inventata)
      Non modifica MAI il file su disco - normalizza solo in memoria, ad
      ogni lettura. Le entry legacy (formato vecchio) restano quindi
      leggibili per sempre, senza bisogno di alcuna migrazione del file.
    #>
    param($RawValue)

    if ($null -eq $RawValue) { return $null }
    if ($RawValue -is [datetime]) { return $RawValue }

    if ($RawValue -is [string]) {
        if ([string]::IsNullOrWhiteSpace($RawValue)) { return $null }
        try {
            return [datetime]::Parse($RawValue, [System.Globalization.CultureInfo]::InvariantCulture, [System.Globalization.DateTimeStyles]::RoundtripKind)
        } catch { }
        try { return [datetime]$RawValue } catch { }
        return $null
    }

    # PSCustomObject legacy (risultato di ConvertFrom-Json su un
    # [datetime] serializzato in PS5.1) - prova .value poi .DateTime,
    # mai un accesso diretto a una proprieta' che potrebbe non esistere
    # (PSObject.Properties.Name, mai $RawValue.value direttamente sotto
    # Set-StrictMode, che lancerebbe se assente).
    try {
        $propNames = @($RawValue.PSObject.Properties.Name)
        if ($propNames -contains 'value') {
            # Il valore .value proviene da un [datetime] .NET originale,
            # formattato secondo la culture del sistema che ha scritto il
            # file - prova la culture CORRENTE (il caso comune: stesso
            # sistema Windows che ha scritto e legge), poi InvariantCulture,
            # poi le culture piu' comuni per WinOpt (it-IT, en-US) - mai
            # un'eccezione se nessuna riesce.
            $rawStr = [string]$RawValue.value
            foreach ($culture in @([System.Globalization.CultureInfo]::CurrentCulture, [System.Globalization.CultureInfo]::InvariantCulture, 'it-IT', 'en-US')) {
                try {
                    $ci = if ($culture -is [System.Globalization.CultureInfo]) { $culture } else { [System.Globalization.CultureInfo]::GetCultureInfo($culture) }
                    return [datetime]::Parse($rawStr, $ci)
                } catch { }
            }
        }
        if ($propNames -contains 'DateTime') {
            try { return [datetime]::Parse([string]$RawValue.DateTime, [System.Globalization.CultureInfo]::InvariantCulture) } catch { }
            try { return [datetime]::Parse([string]$RawValue.DateTime, [System.Globalization.CultureInfo]::CurrentCulture) } catch { }
        }
    } catch { }

    return $null
}


function Get-WouHistoryTimestampDisplay {
    <# Testo leggibile per la visualizzazione (GUI/CLI) - MAI
       un'eccezione, MAI una data inventata per un valore non
       normalizzabile. #>
    param($RawValue, [string]$Format = 'yyyy-MM-dd HH:mm')
    $dt = ConvertTo-WouHistoryTimestamp -RawValue $RawValue
    if ($null -eq $dt) { return '(data non disponibile)' }
    return $dt.ToString($Format)
}


function Get-WouHistoryEntriesSorted {
    <#
      Ordina le entry per Timestamp (piu' recenti prima), usando il
      reader robusto - MAI un errore di sort per un timestamp non
      normalizzabile: le entry senza data valida vengono spostate in
      fondo (DateTime.MinValue), in una posizione deterministica, mai
      un'eccezione che interrompe l'intera lista.
    #>
    param([Parameter(Mandatory = $true)][string]$Root, [int]$Last = 0)
    $entries = @(Get-WouHistoryEntries -Root $Root -Last $Last)
    return @($entries | Sort-Object -Property @{ Expression = {
        $propNames = @($_.PSObject.Properties.Name)
        $rawValue = if ($propNames -contains 'Timestamp') { $_.Timestamp } else { $null }
        $dt = ConvertTo-WouHistoryTimestamp -RawValue $rawValue
        if ($null -eq $dt) { [datetime]::MinValue } else { $dt }
    } } -Descending)
}
