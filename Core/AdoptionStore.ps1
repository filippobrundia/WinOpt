#Requires -Version 5.1
<#
  WinOpt Unificata - Core\AdoptionStore.ps1
  TASK 2 - AdoptionSnapshot per-dominio + marker/hash

  Fonte normativa: Specifica Architetturale WinOpt Unificata v2.2 (FREEZE),
  §B (Adoption.Modules), §D (Snapshot/Rollback, D.1), §D.3, I1/I16/I17/I22.

  SCOPE DI QUESTO FILE (e solo questo):
    - cattura AdoptionSnapshot per-dominio, su un set di proprieta' fornito
      dal chiamante (Core NON conosce il contenuto reale di alcun dominio -
      vedi decisioni)
    - backup su file dedicato per dominio, scrittura atomica
    - marker scritto SOLO a backup completato (mai prima)
    - SHA-256 del backup, calcolato sul file realmente scritto su disco
    - validazione marker/hash (Test-DomainAdoptionSnapshot)
    - nessuna sovrascrittura automatica di una AdoptionSnapshot gia' Valid
      (I1/I16): solo uno stato Valid=true blocca una nuova cattura, qualunque
      altro stato (mai catturato, incompleto, corrotto) la consente
    - integrazione minima con lo State Store del TASK 1
      (Register-WinOptDomainAdoption)

  ESPLICITAMENTE FUORI SCOPE (vedi risposta accompagnatoria):
    - Profile Engine, transizioni Managed/Unmanaged
    - Apply, Full Rollback, Verify generico
    - Importer legacy reale da WinOpt 2.5.8 / RyzenBuild v20.15 (il campo
      CaptureMethod="LegacyImported" e' gia' modellato nello schema, ma
      nessuna logica di lettura dai vecchi formati di backup e' implementata
      qui - un chiamante puo' comunque passare quel CaptureMethod se ha gia'
      ottenuto i valori per altra via, ma la lettura dei vecchi file
      reg.jsonl/services.txt non e' compito di questo modulo)
    - Qualunque modifica reale a 01_BASELINE o ad altri moduli delle suite
      congelate

  Il "dominio" e' un semplice nome (stringa) e le sue proprieta' sono un
  hashtable Nome->Valore fornito dal chiamante. Questo file non sa e non
  deve sapere COME quelle proprieta' sono state lette (registro, servizi,
  o - come nei test di questo task - valori fittizi). Questo mantiene il
  Core generico e riusabile da qualunque futuro modulo dominio, invece di
  legarlo a un formato di raccolta specifico fin da questa fase.
#>

Set-StrictMode -Version Latest

. (Join-Path $PSScriptRoot 'StateStore.ps1')

# ─────────────────────────────────────────────────────────────────────────────
# COSTANTI DI MODULO
# ─────────────────────────────────────────────────────────────────────────────

$Script:WOU_ADOPTION_DEFAULT_ROOT = "C:\WinOpt\State\Adoption"
$Script:WOU_ADOPTION_BACKUP_FILENAME = 'adoption.snapshot.json'
$Script:WOU_ADOPTION_MARKER_FILENAME = 'adoption.snapshot.marker.json'
$Script:WOU_ADOPTION_CAPTURE_METHODS = @('DirectCapture', 'LegacyImported')
$Script:WOU_ADOPTION_MARKER_REQUIRED_FIELDS = @('Domain','CapturedAt','CaptureMethod','BackupFile','Sha256','PropertyCount')


function Get-WinOptAdoptionDefaultRoot {
    <# Percorso canonico della cartella di adozione. Isolato in funzione
       (stesso motivo di Get-WinOptStateDefaultPath in StateStore.ps1) cosi'
       i test passano sempre -Root esplicito senza toccare mai il percorso
       reale di produzione. #>
    return $Script:WOU_ADOPTION_DEFAULT_ROOT
}


function Get-DomainAdoptionPaths {
    <# Percorsi di backup e marker per un dominio, dati Root e Domain. #>
    param(
        [Parameter(Mandatory = $true)][string]$Root,
        [Parameter(Mandatory = $true)][string]$Domain
    )
    $domainDir = Join-Path $Root $Domain
    return [PSCustomObject]@{
        DomainDir  = $domainDir
        BackupFile = Join-Path $domainDir $Script:WOU_ADOPTION_BACKUP_FILENAME
        MarkerFile = Join-Path $domainDir $Script:WOU_ADOPTION_MARKER_FILENAME
    }
}


# ─────────────────────────────────────────────────────────────────────────────
# SCRITTURA ATOMICA GENERICA (privata a questo file)
# ─────────────────────────────────────────────────────────────────────────────

function Write-WouAtomicJsonFile {
    <#
      Stessa tecnica di Save-WinOptState (TASK 1): file temporaneo univoco,
      Flush(true) fisico su disco, poi File.Replace/Move atomico.

      DECISIONE: non riuso Save-WinOptState per questo scopo (quella funzione
      valida lo schema specifico dello state file e non e' pensata per
      scrivere JSON arbitrario). Duplico qui una versione minima e generica
      della sola meccanica di scrittura atomica, con lo stesso comportamento
      testato nel TASK 1. Se in futuro emergesse un terzo punto che ne ha
      bisogno, sara' il momento giusto per estrarre un helper condiviso in
      un file di utility dedicato - non prima, per non introdurre un
      accoppiamento tra due schemi diversi con un'unica funzione "furba".

      A differenza di Save-WinOptState, qui NON viene creato un file .bak
      alla sostituzione: per lo state file unico ha senso (un solo file,
      un solo generation-back utile); per i backup/marker per-dominio,
      moltiplicato per ogni dominio adottato, produrrebbe file .bak ridondanti
      senza un beneficio equivalente - il marker stesso e' gia' la garanzia
      di validita' richiesta.
    #>
    param(
        [Parameter(Mandatory = $true)][string]$Path,
        [Parameter(Mandatory = $true)]$Object
    )

    $dir = Split-Path -Parent $Path
    if ([string]::IsNullOrWhiteSpace($dir)) {
        return [PSCustomObject]@{ Success = $false; Errors = @('INVALID_PATH: percorso senza cartella padre') }
    }
    if (-not (Test-Path -LiteralPath $dir -PathType Container)) {
        try {
            New-Item -ItemType Directory -Path $dir -Force -ErrorAction Stop | Out-Null
        } catch {
            return [PSCustomObject]@{ Success = $false; Errors = @("DIR_CREATE_FAILED:$($_.Exception.Message)") }
        }
    }

    $json = $Object | ConvertTo-Json -Depth 30

    $tmpName = "{0}.{1}.tmp" -f (Split-Path -Leaf $Path), ([guid]::NewGuid().ToString('N'))
    $tmpPath = Join-Path $dir $tmpName

    try {
        $utf8NoBom = New-Object System.Text.UTF8Encoding($false)
        $fs = [System.IO.File]::Open(
            $tmpPath, [System.IO.FileMode]::CreateNew,
            [System.IO.FileAccess]::Write, [System.IO.FileShare]::None
        )
        try {
            $bytes = $utf8NoBom.GetBytes($json)
            $fs.Write($bytes, 0, $bytes.Length)
            $fs.Flush($true)
        } finally {
            $fs.Close()
        }
    } catch {
        Remove-Item -LiteralPath $tmpPath -ErrorAction SilentlyContinue
        return [PSCustomObject]@{ Success = $false; Errors = @("TMP_WRITE_FAILED:$($_.Exception.Message)") }
    }

    try {
        if (Test-Path -LiteralPath $Path -PathType Leaf) {
            # BUG TROVATO IN TEST (T09): File.Replace(src, dst, $null, ...) non
            # significa "nessun backup" come si potrebbe intuire dalla firma
            # .NET - PowerShell marshalla $null come stringa vuota per questo
            # overload, e File.Replace la rifiuta esplicitamente ("Parameter
            # 'path' cannot be an empty string"). Soluzione: passare comunque
            # un percorso di backup reale (throwaway) e cancellarlo subito
            # dopo - lo scambio atomico del file principale resta garantito
            # da File.Replace; solo la pulizia del backup incidentale avviene
            # dopo, in modo non-atomico ma non critico (nel peggiore dei casi
            # resta un file .replace-tmp-* orfano, mai una perdita di stato).
            $throwawayBackup = "$Path.replace-tmp-" + ([guid]::NewGuid().ToString('N'))
            [System.IO.File]::Replace($tmpPath, $Path, $throwawayBackup, $true)
            Remove-Item -LiteralPath $throwawayBackup -ErrorAction SilentlyContinue
        } else {
            [System.IO.File]::Move($tmpPath, $Path)
        }
    } catch {
        Remove-Item -LiteralPath $tmpPath -ErrorAction SilentlyContinue
        return [PSCustomObject]@{ Success = $false; Errors = @("ATOMIC_REPLACE_FAILED:$($_.Exception.Message)") }
    }

    return [PSCustomObject]@{ Success = $true; Errors = @() }
}


# ─────────────────────────────────────────────────────────────────────────────
# COSTRUZIONE DOCUMENTO DI CATTURA
# ─────────────────────────────────────────────────────────────────────────────

function New-DomainAdoptionCaptureDocument {
    <#
      Costruisce il documento di backup per un dominio. "Properties" e' tutto
      cio' che il chiamante fornisce - questo file non filtra, non sceglie
      un sottoinsieme, non conosce il concetto di profilo. E' compito del
      chiamante (il futuro modulo dominio) fornire QUI la superficie
      completa richiesta da I22: tutte le proprieta' gestibili in almeno uno
      dei tre profili, non solo quelle del profilo attivo.
    #>
    param(
        [Parameter(Mandatory = $true)][string]$Domain,
        [Parameter(Mandatory = $true)][hashtable]$Properties,
        [ValidateSet('DirectCapture', 'LegacyImported')]
        [string]$CaptureMethod = 'DirectCapture',
        $UserDeclaredFresh = $null,
        [string]$LegacySourceSuite = $null,
        [Parameter(Mandatory = $true)][string]$CapturedAt
    )

    return [PSCustomObject]@{
        Domain            = $Domain
        CapturedAt        = $CapturedAt
        CaptureMethod     = $CaptureMethod
        UserDeclaredFresh = $UserDeclaredFresh
        LegacySourceSuite = $LegacySourceSuite
        PropertyCount     = $Properties.Count
        Properties        = [PSCustomObject]$Properties
    }
}


function Write-DomainAdoptionBackup {
    param(
        [Parameter(Mandatory = $true)][string]$Path,
        [Parameter(Mandatory = $true)]$Document
    )
    return Write-WouAtomicJsonFile -Path $Path -Object $Document
}


function Write-DomainAdoptionMarker {
    <#
      Scritto SOLO dopo che il backup e' stato scritto con successo e il suo
      hash reale e' stato calcolato dal file su disco (non dalla stringa JSON
      in memoria prima della scrittura - cosi' l'hash rispecchia esattamente
      cio' che e' davvero persistito, incluse eventuali normalizzazioni fatte
      dal filesystem/encoding).
    #>
    param(
        [Parameter(Mandatory = $true)][string]$Path,
        [Parameter(Mandatory = $true)][string]$Domain,
        [Parameter(Mandatory = $true)][string]$BackupFilePath,
        [Parameter(Mandatory = $true)][string]$Sha256,
        [Parameter(Mandatory = $true)][string]$CapturedAt,
        [Parameter(Mandatory = $true)][int]$PropertyCount,
        [string]$CaptureMethod = 'DirectCapture'
    )

    $marker = [PSCustomObject]@{
        Domain        = $Domain
        CapturedAt    = $CapturedAt
        CaptureMethod = $CaptureMethod
        BackupFile    = $BackupFilePath
        Sha256        = $Sha256
        PropertyCount = $PropertyCount
    }

    return Write-WouAtomicJsonFile -Path $Path -Object $marker
}


# ─────────────────────────────────────────────────────────────────────────────
# VALIDAZIONE (marker + hash)
# ─────────────────────────────────────────────────────────────────────────────

function Test-DomainAdoptionSnapshot {
    <#
      Determina se l'AdoptionSnapshot di un dominio e' Valid, e se non lo e'
      indica ESATTAMENTE perche' (Reason), cosi' i chiamanti (e i test)
      possono distinguere i diversi casi richiesti dalla Specifica:
      marker mancante, marker corrotto, backup mancante, backup corrotto,
      hash non corrispondente.

      L'ordine dei controlli e' deliberato: il marker viene verificato PRIMA
      del backup, perche' e' il marker - non il backup - la fonte di verita'
      sulla validita' (I10 in Specifica v2/v2.1/v2.2: un backup senza marker
      valido non e' mai attendibile, anche se il suo contenuto fosse per
      puro caso intatto).

      Ritorna sempre:
        Domain, Status ('Valid'|'Invalid'), Reason (string|$null),
        Marker (oggetto marker se leggibile, altrimenti $null),
        BackupDocument (documento di backup se leggibile, altrimenti $null),
        Sha256Expected, Sha256Actual
    #>
    param(
        [Parameter(Mandatory = $true)][string]$Root,
        [Parameter(Mandatory = $true)][string]$Domain
    )

    $paths = Get-DomainAdoptionPaths -Root $Root -Domain $Domain

    $result = [ordered]@{
        Domain          = $Domain
        Status          = 'Invalid'
        Reason          = $null
        Marker          = $null
        BackupDocument  = $null
        Sha256Expected  = $null
        Sha256Actual    = $null
    }

    # ── Marker ───────────────────────────────────────────────────────────────
    if (-not (Test-Path -LiteralPath $paths.MarkerFile -PathType Leaf)) {
        $result.Reason = 'MARKER_MISSING'
        return [PSCustomObject]$result
    }

    $markerRaw = $null
    try {
        $markerRaw = Get-Content -LiteralPath $paths.MarkerFile -Raw -Encoding UTF8 -ErrorAction Stop
    } catch {
        $result.Reason = "MARKER_READ_FAILED:$($_.Exception.Message)"
        return [PSCustomObject]$result
    }
    if ([string]::IsNullOrWhiteSpace($markerRaw)) {
        $result.Reason = 'MARKER_EMPTY'
        return [PSCustomObject]$result
    }

    $marker = $null
    try {
        $marker = $markerRaw | ConvertFrom-Json -ErrorAction Stop
    } catch {
        $result.Reason = 'MARKER_CORRUPT'
        return [PSCustomObject]$result
    }
    $result.Marker = $marker

    $markerProps = @($marker.PSObject.Properties | ForEach-Object { $_.Name })
    foreach ($f in $Script:WOU_ADOPTION_MARKER_REQUIRED_FIELDS) {
        if ($markerProps -notcontains $f) {
            $result.Reason = "MARKER_SCHEMA_INVALID:$f"
            return [PSCustomObject]$result
        }
    }

    # ── Backup ───────────────────────────────────────────────────────────────
    if (-not (Test-Path -LiteralPath $paths.BackupFile -PathType Leaf)) {
        $result.Reason = 'BACKUP_MISSING'
        return [PSCustomObject]$result
    }

    $backupRaw = $null
    try {
        $backupRaw = Get-Content -LiteralPath $paths.BackupFile -Raw -Encoding UTF8 -ErrorAction Stop
    } catch {
        $result.Reason = "BACKUP_READ_FAILED:$($_.Exception.Message)"
        return [PSCustomObject]$result
    }
    if ([string]::IsNullOrWhiteSpace($backupRaw)) {
        $result.Reason = 'BACKUP_EMPTY'
        return [PSCustomObject]$result
    }

    $backupDoc = $null
    try {
        $backupDoc = $backupRaw | ConvertFrom-Json -ErrorAction Stop
    } catch {
        $result.Reason = 'BACKUP_CORRUPT'
        return [PSCustomObject]$result
    }
    $result.BackupDocument = $backupDoc

    # ── Hash ─────────────────────────────────────────────────────────────────
    $actualHash = (Get-FileHash -LiteralPath $paths.BackupFile -Algorithm SHA256).Hash
    $result.Sha256Actual   = $actualHash
    $result.Sha256Expected = [string]$marker.Sha256

    if ($actualHash -ne [string]$marker.Sha256) {
        $result.Reason = 'HASH_MISMATCH'
        return [PSCustomObject]$result
    }

    $result.Status = 'Valid'
    $result.Reason = $null
    return [PSCustomObject]$result
}


# ─────────────────────────────────────────────────────────────────────────────
# CATTURA (solo disco - nessun tocco allo State Store)
# ─────────────────────────────────────────────────────────────────────────────

function Invoke-DomainAdoptionCapture {
    <#
      Cattura l'AdoptionSnapshot di un dominio sul filesystem (backup +
      marker), rispettando I1/I16: se esiste gia' una snapshot Valid per
      quel dominio, NON viene rifatta - viene restituita quella esistente
      (Result = 'SkippedAlreadyValid'), senza toccare alcun file.

      Qualunque altro stato (mai catturato, marker mancante, backup mancante,
      corrotto, hash non corrispondente) consente una cattura pulita: solo
      "Valid" e' protetto, non "presente mai" o "presente ma non valido" -
      coerente con la lettera di I1 ("nessuno snapshot ORIGINALE VALIDO
      viene mai sovrascritto").
    #>
    param(
        [Parameter(Mandatory = $true)][string]$Root,
        [Parameter(Mandatory = $true)][string]$Domain,
        [Parameter(Mandatory = $true)][hashtable]$Properties,
        [ValidateSet('DirectCapture', 'LegacyImported')]
        [string]$CaptureMethod = 'DirectCapture',
        $UserDeclaredFresh = $null,
        [string]$LegacySourceSuite = $null
    )

    $existing = Test-DomainAdoptionSnapshot -Root $Root -Domain $Domain
    if ($existing.Status -eq 'Valid') {
        return [PSCustomObject]@{
            Result   = 'SkippedAlreadyValid'
            Domain   = $Domain
            Snapshot = $existing
            Errors   = @()
        }
    }

    $paths = Get-DomainAdoptionPaths -Root $Root -Domain $Domain
    if (-not (Test-Path -LiteralPath $paths.DomainDir -PathType Container)) {
        try {
            New-Item -ItemType Directory -Path $paths.DomainDir -Force -ErrorAction Stop | Out-Null
        } catch {
            return [PSCustomObject]@{
                Result = 'CaptureFailed'; Domain = $Domain; Snapshot = $null
                Errors = @("DIR_CREATE_FAILED:$($_.Exception.Message)")
            }
        }
    }

    $capturedAt = (Get-Date).ToUniversalTime().ToString('o')

    $doc = New-DomainAdoptionCaptureDocument -Domain $Domain -Properties $Properties `
              -CaptureMethod $CaptureMethod -UserDeclaredFresh $UserDeclaredFresh `
              -LegacySourceSuite $LegacySourceSuite -CapturedAt $capturedAt

    $backupWrite = Write-DomainAdoptionBackup -Path $paths.BackupFile -Document $doc
    if (-not $backupWrite.Success) {
        return [PSCustomObject]@{
            Result = 'CaptureFailed'; Domain = $Domain; Snapshot = $null
            Errors = $backupWrite.Errors
        }
    }

    # Hash calcolato SUL FILE SCRITTO, non sulla stringa JSON in memoria.
    $hash = (Get-FileHash -LiteralPath $paths.BackupFile -Algorithm SHA256).Hash

    $markerWrite = Write-DomainAdoptionMarker -Path $paths.MarkerFile -Domain $Domain `
                       -BackupFilePath $paths.BackupFile -Sha256 $hash -CapturedAt $capturedAt `
                       -PropertyCount $Properties.Count -CaptureMethod $CaptureMethod
    if (-not $markerWrite.Success) {
        # Il backup e' gia' su disco ma il marker no: per design questo NON
        # e' una snapshot valida (I10) - il prossimo Test-DomainAdoptionSnapshot
        # la trovera' correttamente come MARKER_MISSING, e una futura chiamata
        # a questa stessa funzione la ri-tentera' da capo (il backup verra'
        # sovrascritto, non essendo protetto senza un marker valido).
        return [PSCustomObject]@{
            Result = 'CaptureFailed'; Domain = $Domain; Snapshot = $null
            Errors = $markerWrite.Errors
        }
    }

    $final = Test-DomainAdoptionSnapshot -Root $Root -Domain $Domain
    return [PSCustomObject]@{
        Result   = 'Captured'
        Domain   = $Domain
        Snapshot = $final
        Errors   = @()
    }
}


# ─────────────────────────────────────────────────────────────────────────────
# INTEGRAZIONE MINIMA CON LO STATE STORE (TASK 1)
# ─────────────────────────────────────────────────────────────────────────────

function Register-WinOptDomainAdoption {
    <#
      Punto di ingresso che integra la cattura per-dominio con lo State
      Store del TASK 1. Il disco (marker+hash) resta la fonte di verita'
      tecnica; l'entry in Adoption.Modules.<Domain> dello state file e' una
      cache/indice per comodita' di lettura, mai fidata ciecamente:
      questa funzione la ri-valida sempre contro il disco reale e la
      allinea (self-healing) invece di fidarsi di un flag Valid salvato in
      precedenza, cosi' un eventuale disallineamento (es. crash fra
      scrittura del marker su disco e salvataggio dello state file) non
      produce mai una doppia cattura ne' uno stato imprevedibile.

      Risultati possibili:
        AlreadyAdopted   - disco Valid, state gia' coerente: nessuna scrittura
        StateSynced      - disco Valid, state non coerente: solo lo state e'
                            stato riallineato (nessuna nuova cattura)
        Captured         - nessuna snapshot valida su disco: cattura eseguita
                            e state aggiornato
        CaptureFailed    - la cattura su disco e' fallita: lo state NON viene
                            toccato
        StateSyncFailed  - la cattura su disco e' riuscita ma il salvataggio
                            dello state e' fallito (disco resta comunque
                            valido: un prossimo tentativo si limitera' a
                            un semplice StateSynced)
        StateUnavailable - lo state file stesso e' mancante-non-creabile o
                            gia' presente ma invalido (vedi TASK 1): nessuna
                            cattura viene tentata
    #>
    param(
        [Parameter(Mandatory = $true)][string]$StatePath,
        [Parameter(Mandatory = $true)][string]$AdoptionRoot,
        [Parameter(Mandatory = $true)][string]$Domain,
        [Parameter(Mandatory = $true)][hashtable]$Properties,
        [ValidateSet('DirectCapture', 'LegacyImported')]
        [string]$CaptureMethod = 'DirectCapture',
        $UserDeclaredFresh = $null,
        [string]$LegacySourceSuite = $null
    )

    $init = Initialize-WinOptState -Path $StatePath
    if ($init.Result -ne 'Created' -and $init.Result -ne 'AlreadyExists') {
        return [PSCustomObject]@{
            Result = 'StateUnavailable'; Domain = $Domain; Snapshot = $null
            Errors = $init.Errors
        }
    }

    function Write-AdoptionEntryToState {
        param($StateObj, $DiskSnapshot)
        $entry = [PSCustomObject]@{
            AdoptedAt         = $DiskSnapshot.Marker.CapturedAt
            CaptureMethod     = $DiskSnapshot.Marker.CaptureMethod
            UserDeclaredFresh = $DiskSnapshot.BackupDocument.UserDeclaredFresh
            LegacySourceSuite = $DiskSnapshot.BackupDocument.LegacySourceSuite
            BackupFile        = $DiskSnapshot.Marker.BackupFile
            Sha256            = $DiskSnapshot.Marker.Sha256
            Valid             = $true
        }
        Add-Member -InputObject $StateObj.Adoption.Modules -NotePropertyName $Domain -NotePropertyValue $entry -Force
        return $StateObj
    }

    $diskStatus = Test-DomainAdoptionSnapshot -Root $AdoptionRoot -Domain $Domain

    if ($diskStatus.Status -eq 'Valid') {
        $currentState = (Get-WinOptState -Path $StatePath).State

        $cachedEntry = $null
        # BUG TROVATO NEL TASK 8, di origine TASK 2: sotto "Set-StrictMode
        # -Version Latest", "$obj.PSObject.Properties.Name" (member-access
        # diretto) LANCIA un'eccezione se $obj ha zero proprieta' - invece
        # di restituire semplicemente un array vuoto come ci si
        # aspetterebbe. Il caso non era mai stato esercitato nei test del
        # TASK 2/7 perche' li' Register-WinOptDomainAdoption veniva sempre
        # chiamato PRIMA che esistesse gia' una cattura valida su disco per
        # quel dominio (si andava nel ramo "cattura", non in questo ramo
        # "gia' valido"). Il TASK 8 lo ha esercitato per la prima volta (il
        # caso "crash fra file snapshot e register": disco gia' valido,
        # Adoption.Modules ancora del tutto vuoto). Corretto passando
        # attraverso una vera iterazione di pipeline ("| ForEach-Object"),
        # che su una collezione vuota restituisce correttamente zero
        # elementi invece di sollevare un errore di proprieta' mancante.
        if (@($currentState.Adoption.Modules.PSObject.Properties | ForEach-Object { $_.Name }) -contains $Domain) {
            $cachedEntry = $currentState.Adoption.Modules.$Domain
        }

        $alreadyCoherent = $false
        if ($cachedEntry -and
            (@($cachedEntry.PSObject.Properties | ForEach-Object { $_.Name }) -contains 'Valid') -and
            $cachedEntry.Valid -eq $true -and
            [string]$cachedEntry.Sha256 -eq [string]$diskStatus.Marker.Sha256) {
            $alreadyCoherent = $true
        }

        if ($alreadyCoherent) {
            return [PSCustomObject]@{
                Result = 'AlreadyAdopted'; Domain = $Domain; Snapshot = $diskStatus; Errors = @()
            }
        }

        $currentState = Write-AdoptionEntryToState -StateObj $currentState -DiskSnapshot $diskStatus
        $save = Save-WinOptState -Path $StatePath -StateObject $currentState
        if (-not $save.Success) {
            return [PSCustomObject]@{
                Result = 'StateSyncFailed'; Domain = $Domain; Snapshot = $diskStatus; Errors = $save.Errors
            }
        }
        return [PSCustomObject]@{
            Result = 'StateSynced'; Domain = $Domain; Snapshot = $diskStatus; Errors = @()
        }
    }

    # Nessuna snapshot valida su disco: prova una cattura reale.
    $capture = Invoke-DomainAdoptionCapture -Root $AdoptionRoot -Domain $Domain -Properties $Properties `
                   -CaptureMethod $CaptureMethod -UserDeclaredFresh $UserDeclaredFresh `
                   -LegacySourceSuite $LegacySourceSuite

    if ($capture.Result -ne 'Captured') {
        return [PSCustomObject]@{
            Result = 'CaptureFailed'; Domain = $Domain; Snapshot = $null; Errors = $capture.Errors
        }
    }

    $currentState = (Get-WinOptState -Path $StatePath).State
    $currentState = Write-AdoptionEntryToState -StateObj $currentState -DiskSnapshot $capture.Snapshot
    $save = Save-WinOptState -Path $StatePath -StateObject $currentState
    if (-not $save.Success) {
        return [PSCustomObject]@{
            Result = 'StateSyncFailed'; Domain = $Domain; Snapshot = $capture.Snapshot; Errors = $save.Errors
        }
    }

    return [PSCustomObject]@{
        Result = 'Captured'; Domain = $Domain; Snapshot = $capture.Snapshot; Errors = @()
    }
}
