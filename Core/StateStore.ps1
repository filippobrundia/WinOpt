#Requires -Version 5.1
<#
  WinOpt Unificata - Core\StateStore.ps1
  TASK 1 - Core State Schema

  Fonte normativa: Specifica Architetturale WinOpt Unificata v2.2 (ARCHITECTURAL FREEZE), §B.

  SCOPE DI QUESTO FILE (e solo questo):
    - struttura completa dello state file (16 campi definiti in v2.2 §B)
    - lettura                 (Get-WinOptState)
    - validazione             (Test-WinOptStateObject)
    - creazione iniziale      (Initialize-WinOptState)
    - scrittura atomica       (Save-WinOptState, .tmp -> File.Replace/Move)
    - gestione file mancante, JSON corrotto, SchemaVersion non supportata

  ESPLICITAMENTE FUORI SCOPE (vedi risposta accompagnatoria, punto 7):
    - AdoptionSnapshot reale (cattura/marker/hash)
    - Policy Engine, profili, Apply, Rollback, Verify
    - Importer legacy da WinOpt 2.5.8 / RyzenBuild v20.15
    - Qualunque modifica ai due MASTER

  Questo file non dipende da _COMMON\Common.ps1 delle suite congelate.
  Motivo (vedi decisioni): lo State Store deve essere testabile in isolamento,
  senza trascinarsi dietro la logica di logging/Apply/Verify pensata per un
  contesto diverso (moduli APPLY/VERIFY con contatori OK/WARN/FAIL). Se in
  futuro servirà una funzione di logging condivisa, verrà progettata apposta
  per il nuovo Core - non riusata da un file pensato per un altro scopo solo
  perché "già esiste".
#>

Set-StrictMode -Version Latest

# ─────────────────────────────────────────────────────────────────────────────
# COSTANTI DI MODULO
# ─────────────────────────────────────────────────────────────────────────────

# Versione dello schema che QUESTO codice sa leggere/scrivere. Cambia solo
# quando cambia la FORMA dei dati (nuovo campo obbligatorio, campo rimosso,
# cambio di tipo) - mai ad ogni release della suite.
#
# STORIA:
#   v1 (TASK 1) - i 16 campi originali della Specifica v2.2 §B.
#   v2 (TASK 7) - aggiunti 'ProfileConsistency' e 'ProfileTransition',
#                 necessari per l'orchestratore di transizione tra profili
#                 (vedi Core\ProfileTransitionOrchestrator.ps1). Nessuna
#                 migrazione automatica v1->v2 e' implementata: un file
#                 scritto da TASK 1/2/3/4/5/6 (schema 1) viene oggi
#                 correttamente rilevato come UnsupportedSchemaVersion e
#                 bloccato (mai riparato o reinterpretato a forza) - stesso
#                 comportamento gia' testato per qualunque versione non
#                 riconosciuta fin dal TASK 1. La migrazione reale e' un
#                 problema per quando esisteranno davvero dati di produzione
#                 da preservare, non ora, in fase di soli domini fittizi.
$Script:WOU_SCHEMA_VERSION = 2

# Versione del componente Core che scrive/modifica lo stato. Placeholder fino
# a quando non esiste uno schema di versionamento ufficiale per la suite
# unificata (decisione [OPEN], non bloccante per la Fase 1 - vedi Specifica
# v2.2 §S).
$Script:WOU_DEFAULT_WINOPT_VERSION = "2.2.0-core-task7"

$Script:WOU_DEFAULT_STATE_PATH = "C:\WinOpt\State\winopt.state.json"

# Campi obbligatori di primo livello. I primi 16 sono quelli della
# Specifica v2.2 §B (TASK 1); 'ProfileConsistency' e 'ProfileTransition'
# sono l'estensione introdotta dal TASK 7.
$Script:WOU_REQUIRED_TOP_LEVEL_FIELDS = @(
    'SchemaVersion','WinOptVersion','MachineId','FirstRunTimestamp',
    'Adoption','CurrentProfile','PreviousProfile','AppliedModules',
    'UIUXState','Findings','PendingActions','MaintenanceQueue',
    'RebootPending','LastAudit','ActionHistory','DurationHistory',
    'ProfileConsistency','ProfileTransition'
)

# Campi che devono essere un "oggetto" (mappa chiave/valore), mai un array,
# mai null - anche se vuoti ( {} ).
$Script:WOU_OBJECT_FIELDS = @('AppliedModules','UIUXState','DurationHistory')

# Campi che devono essere una collezione (anche vuota), mai null.
# NOTA DI COMPATIBILITA' (vedi decisioni): non impongo un controllo di tipo
# "-is [System.Array]" stretto su questi campi. ConvertFrom-Json su Windows
# PowerShell 5.1 e' storicamente inconsistente nel restituire un array reale
# quando l'array JSON contiene esattamente un elemento (puo' restituire lo
# scalare nudo in alcuni contesti di assegnazione). Un controllo di tipo
# stretto qui rischierebbe falsi CorruptSchema su stati altrimenti validi.
# Verifico quindi solo "non deve essere null" - la responsabilita' di
# costruire davvero un array resta di New-WinOptStateObject/Save-WinOptState.
$Script:WOU_COLLECTION_FIELDS = @('Findings','PendingActions','ActionHistory')

# Campi legittimamente nullable per definizione della Specifica (nessun
# controllo di tipo oltre alla presenza della chiave). 'ProfileTransition'
# (TASK 7) e' nullable allo stesso titolo: nullo finche' nessuna transizione
# e' mai stata tentata su questa macchina.
$Script:WOU_NULLABLE_FIELDS = @('CurrentProfile','PreviousProfile','MaintenanceQueue','RebootPending','LastAudit','ProfileTransition')


# ─────────────────────────────────────────────────────────────────────────────
# PERCORSO DEFAULT
# ─────────────────────────────────────────────────────────────────────────────

function Get-WinOptStateDefaultPath {
    <#
      Percorso canonico dello state file secondo la Specifica v2.2 §B.
      Isolato in una funzione (invece di una costante usata direttamente
      ovunque) cosi' i test possono sempre passare -Path esplicito senza
      toccare mai il percorso reale di produzione.
    #>
    return $Script:WOU_DEFAULT_STATE_PATH
}


# ─────────────────────────────────────────────────────────────────────────────
# COSTRUZIONE DI UNO STATE OBJECT NUOVO (in memoria, non scritto su disco)
# ─────────────────────────────────────────────────────────────────────────────

function New-WinOptStateObject {
    <#
      Costruisce un nuovo state object con tutti i 16 campi della Specifica
      v2.2 §B, popolati con i default corretti per un FirstRun:
        - SchemaVersion     = versione corrente supportata da questo codice
        - WinOptVersion     = versione del Core che sta scrivendo
        - MachineId         = nuovo GUID (a meno che non ne sia fornito uno,
                               usato solo nei test per verificare
                               deterministicamente il valore)
        - FirstRunTimestamp = timestamp UTC ISO 8601 corrente
        - Adoption.Modules  = oggetto vuoto (nessun dominio adottato ancora -
                               la cattura reale e' fuori scope in questo task)
        - tutti gli altri campi ai loro default "vuoto" (oggetto vuoto,
          array vuoto, o null dove la Specifica lo prevede esplicitamente
          come nullable)

      Ritorna un PSCustomObject - stessa forma restituita da ConvertFrom-Json,
      cosi' Test-WinOptStateObject puo' validare indifferentemente un oggetto
      appena creato o uno riletto da disco senza logica duplicata.
    #>
    param(
        [string]$WinOptVersion = $Script:WOU_DEFAULT_WINOPT_VERSION,
        [string]$MachineId     = ([guid]::NewGuid().ToString())
    )

    $nowUtcIso = (Get-Date).ToUniversalTime().ToString('o')

    # NOTA DI IMPLEMENTAZIONE (bug reale trovato in fase di test): un cast
    # [PSCustomObject]@{...} converte SOLO il livello piu' esterno di una
    # hashtable. I valori annidati (es. Adoption.Modules) restavano
    # Hashtable/OrderedDictionary .NET, non PSCustomObject - e su una
    # Hashtable, "$val.PSObject.Properties.Name" ritorna i MEMBRI DEL TIPO
    # Hashtable (Count, Keys, Values...), non le sue chiavi, facendo fallire
    # la validazione anche su un oggetto costruito correttamente. Soluzione:
    # ogni livello annidato "a oggetto" e' esplicitamente un PSCustomObject,
    # cosi' un oggetto appena creato in memoria e uno riletto da JSON hanno
    # sempre la stessa identica forma a runtime, senza logica di validazione
    # doppia per tipo.
    $obj = [PSCustomObject]@{
        SchemaVersion     = $Script:WOU_SCHEMA_VERSION
        WinOptVersion     = $WinOptVersion
        MachineId         = $MachineId
        FirstRunTimestamp = $nowUtcIso

        Adoption          = [PSCustomObject]@{
            Modules = [PSCustomObject]@{}
        }

        CurrentProfile    = $null
        PreviousProfile   = $null

        AppliedModules    = [PSCustomObject]@{}
        UIUXState         = [PSCustomObject]@{}

        Findings          = @()
        PendingActions    = @()

        MaintenanceQueue  = $null
        RebootPending     = $null
        LastAudit         = $null

        ActionHistory     = @()
        DurationHistory   = [PSCustomObject]@{}

        # TASK 7 - nuovi campi. ProfileConsistency parte da 'Consistent':
        # una macchina mai gestita e' vacuamente coerente con l'assenza di
        # un profilo (CurrentProfile = $null). ProfileTransition parte da
        # $null: nessuna transizione e' mai stata tentata.
        ProfileConsistency = 'Consistent'
        ProfileTransition  = $null
    }

    return $obj
}


# ─────────────────────────────────────────────────────────────────────────────
# VALIDAZIONE STRUTTURALE
# ─────────────────────────────────────────────────────────────────────────────

function Test-WinOptStateObject {
    <#
      Valida un oggetto (gia' parsato, in memoria) contro lo schema definito
      dalla Specifica v2.2 §B. Non tocca il disco. Usata sia da
      Get-WinOptState (dopo il parse di un file) sia da Save-WinOptState
      (prima di scrivere, per non poter mai scrivere su disco un oggetto
      strutturalmente invalido - vedi vincolo esplicito del TASK 1).

      Ritorna sempre un oggetto con due campi:
        Valid  : bool
        Errors : string[] (codici macchina-leggibili tipo "MISSING_FIELD:X",
                 non testo libero, cosi' i test possono asserire su codici
                 stabili invece che su messaggi che potrebbero cambiare)
    #>
    param(
        [Parameter(Mandatory = $true)]
        [AllowNull()]
        $StateObject
    )

    $errors = New-Object System.Collections.Generic.List[string]

    if ($null -eq $StateObject) {
        $errors.Add('NULL_OBJECT')
        return [PSCustomObject]@{ Valid = $false; Errors = $errors.ToArray() }
    }

    # ── Presenza di tutti i campi obbligatori di primo livello ─────────────
    # NOTA (bug trovato nel TASK 8, corretto qui in via preventiva): sotto
    # "Set-StrictMode -Version Latest", l'accesso diretto
    # "$obj.PSObject.Properties.Name" lancia un'eccezione se $obj ha zero
    # proprieta', invece di restituire un array vuoto. Si passa sempre
    # attraverso una vera iterazione di pipeline ("| ForEach-Object"), sicura
    # anche su collezioni vuote.
    $presentProps = @($StateObject.PSObject.Properties | ForEach-Object { $_.Name })
    foreach ($field in $Script:WOU_REQUIRED_TOP_LEVEL_FIELDS) {
        if ($presentProps -notcontains $field) {
            $errors.Add("MISSING_FIELD:$field")
        }
    }
    if ($errors.Count -gt 0) {
        # Senza tutti i campi base non ha senso proseguire con controlli piu'
        # fini (andrebbero in errore su proprieta' inesistenti).
        return [PSCustomObject]@{ Valid = $false; Errors = $errors.ToArray() }
    }

    # ── SchemaVersion ───────────────────────────────────────────────────────
    $svParsed = 0
    $svRaw    = $StateObject.SchemaVersion
    if (-not [int]::TryParse([string]$svRaw, [ref]$svParsed)) {
        $errors.Add('INVALID_TYPE:SchemaVersion')
    } elseif ($svParsed -ne $Script:WOU_SCHEMA_VERSION) {
        # Sia "piu' recente di quanto questo codice capisca" sia "piu' vecchia
        # senza un percorso di migrazione implementato" ricadono qui: in
        # entrambi i casi questo codice non puo' garantire di interpretarla
        # correttamente, quindi la tratta come non supportata (mai come "va
        # bene comunque").
        $errors.Add('UNSUPPORTED_SCHEMA_VERSION')
    }

    # ── WinOptVersion ────────────────────────────────────────────────────────
    if ([string]::IsNullOrWhiteSpace([string]$StateObject.WinOptVersion)) {
        $errors.Add('INVALID_VALUE:WinOptVersion')
    }

    # ── MachineId (deve essere un GUID valido) ─────────────────────────────
    $guidOut = [guid]::Empty
    if (-not [guid]::TryParse([string]$StateObject.MachineId, [ref]$guidOut)) {
        $errors.Add('INVALID_VALUE:MachineId')
    }

    # ── FirstRunTimestamp (deve essere una data ISO 8601 valida) ───────────
    $dtOut = [datetime]::MinValue
    $tsOk = [datetime]::TryParse(
        [string]$StateObject.FirstRunTimestamp,
        [System.Globalization.CultureInfo]::InvariantCulture,
        [System.Globalization.DateTimeStyles]::RoundtripKind,
        [ref]$dtOut
    )
    if (-not $tsOk) {
        $errors.Add('INVALID_VALUE:FirstRunTimestamp')
    }

    # ── Adoption.Modules ─────────────────────────────────────────────────────
    if ($null -eq $StateObject.Adoption) {
        $errors.Add('INVALID_VALUE:Adoption')
    } else {
        $adoptionProps = @($StateObject.Adoption.PSObject.Properties | ForEach-Object { $_.Name })
        if ($adoptionProps -notcontains 'Modules') {
            $errors.Add('MISSING_FIELD:Adoption.Modules')
        } elseif ($null -eq $StateObject.Adoption.Modules) {
            $errors.Add('INVALID_VALUE:Adoption.Modules')
        }
    }

    # ── Campi "oggetto" (mai null, mai array) ──────────────────────────────
    foreach ($field in $Script:WOU_OBJECT_FIELDS) {
        $val = $StateObject.$field
        if ($null -eq $val) {
            $errors.Add("INVALID_VALUE:$field")
        } elseif ($val -is [System.Array]) {
            $errors.Add("INVALID_TYPE:$field")
        }
    }

    # ── Campi "collezione" (mai null - vedi nota di compatibilita' sopra) ──
    foreach ($field in $Script:WOU_COLLECTION_FIELDS) {
        $val = $StateObject.$field
        if ($null -eq $val) {
            $errors.Add("INVALID_VALUE:$field")
        }
    }

    # ── Campi nullable per definizione: nessun controllo oltre alla presenza
    #    della chiave, gia' verificata sopra. Niente da fare qui, elencati
    #    solo per documentare esplicitamente che la loro assenza di
    #    validazione e' intenzionale, non dimenticata. ─────────────────────
    # ($Script:WOU_NULLABLE_FIELDS)

    $valid = ($errors.Count -eq 0)
    return [PSCustomObject]@{ Valid = $valid; Errors = $errors.ToArray() }
}


# ─────────────────────────────────────────────────────────────────────────────
# LETTURA
# ─────────────────────────────────────────────────────────────────────────────

function Get-WinOptState {
    <#
      Legge e valida lo state file. Non scrive mai nulla su disco.

      Ritorna sempre un oggetto con:
        Path   : string
        Status : 'Missing' | 'Valid' | 'CorruptJson' | 'CorruptSchema' | 'UnsupportedSchemaVersion'
        State  : PSCustomObject (solo se Status = 'Valid', altrimenti $null)
        Errors : string[] (vuoto se Status = 'Valid' o 'Missing')
    #>
    param(
        [string]$Path = (Get-WinOptStateDefaultPath)
    )

    if (-not (Test-Path -LiteralPath $Path -PathType Leaf)) {
        return [PSCustomObject]@{
            Path = $Path; Status = 'Missing'; State = $null; Errors = @()
        }
    }

    $raw = $null
    try {
        $raw = Get-Content -LiteralPath $Path -Raw -Encoding UTF8 -ErrorAction Stop
    } catch {
        return [PSCustomObject]@{
            Path = $Path; Status = 'CorruptJson'; State = $null
            Errors = @("READ_FAILED:$($_.Exception.Message)")
        }
    }

    if ([string]::IsNullOrWhiteSpace($raw)) {
        return [PSCustomObject]@{
            Path = $Path; Status = 'CorruptJson'; State = $null
            Errors = @('EMPTY_FILE')
        }
    }

    $parsed = $null
    try {
        $parsed = $raw | ConvertFrom-Json -ErrorAction Stop
    } catch {
        return [PSCustomObject]@{
            Path = $Path; Status = 'CorruptJson'; State = $null
            Errors = @("JSON_PARSE_FAILED:$($_.Exception.Message)")
        }
    }

    $validation = Test-WinOptStateObject -StateObject $parsed
    if (-not $validation.Valid) {
        $status = if ($validation.Errors -contains 'UNSUPPORTED_SCHEMA_VERSION') {
            'UnsupportedSchemaVersion'
        } else {
            'CorruptSchema'
        }
        return [PSCustomObject]@{
            Path = $Path; Status = $status; State = $null
            Errors = $validation.Errors
        }
    }

    return [PSCustomObject]@{
        Path = $Path; Status = 'Valid'; State = $parsed; Errors = @()
    }
}


# ─────────────────────────────────────────────────────────────────────────────
# SCRITTURA ATOMICA
# ─────────────────────────────────────────────────────────────────────────────

function Save-WinOptState {
    <#
      Scrive lo state object su disco in modo crash-safe:
        1) valida l'oggetto in memoria - un oggetto invalido non viene MAI
           scritto, indipendentemente da cosa c'e' gia' su disco (questo e'
           il meccanismo concreto che impedisce di "sovrascrivere uno stato
           valido con uno corrotto": la corruzione non arriva mai a toccare
           il file system);
        2) scrive il JSON completo su un file temporaneo univoco (nome con
           GUID, cosi' due scritture concorrenti non si pestano i piedi sullo
           stesso .tmp), in modalita' CreateNew esclusiva;
        3) esegue Flush(true) sul FileStream per forzare la scrittura fisica
           sul disco prima di procedere (non solo nei buffer del processo);
        4) sostituisce il file finale in modo atomico:
             - se il target non esiste ancora: File.Move (rename, atomico
               sullo stesso volume);
             - se il target esiste gia': File.Replace, che sostituisce il
               contenuto in un'unica operazione atomica a livello di
               filesystem NTFS e conserva una copia del contenuto precedente
               in un file .bak - una rete di sicurezza aggiuntiva, non
               richiesta esplicitamente ma naturale sottoprodotto della
               primitiva piu' robusta disponibile per questo scopo.
        5) in caso di qualunque errore nei passaggi 2-4, il file temporaneo
           residuo viene ripulito e il file di stato precedente (se esisteva)
           resta intatto, perche' non e' mai stato toccato direttamente.

      Ritorna: { Success: bool; Errors: string[]; Path: string }
    #>
    param(
        [Parameter(Mandatory = $true)][string]$Path,
        [Parameter(Mandatory = $true)]$StateObject
    )

    $validation = Test-WinOptStateObject -StateObject $StateObject
    if (-not $validation.Valid) {
        return [PSCustomObject]@{
            Success = $false; Path = $Path; Errors = $validation.Errors
        }
    }

    $dir = Split-Path -Parent $Path
    if ([string]::IsNullOrWhiteSpace($dir)) {
        return [PSCustomObject]@{
            Success = $false; Path = $Path
            Errors = @('INVALID_PATH: percorso senza cartella padre')
        }
    }

    if (-not (Test-Path -LiteralPath $dir -PathType Container)) {
        try {
            New-Item -ItemType Directory -Path $dir -Force -ErrorAction Stop | Out-Null
        } catch {
            return [PSCustomObject]@{
                Success = $false; Path = $Path
                Errors = @("DIR_CREATE_FAILED:$($_.Exception.Message)")
            }
        }
    }

    $json = $StateObject | ConvertTo-Json -Depth 30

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
            $fs.Flush($true)   # flush fisico su disco, non solo sui buffer del processo
        } finally {
            $fs.Close()
        }
    } catch {
        Remove-Item -LiteralPath $tmpPath -ErrorAction SilentlyContinue
        return [PSCustomObject]@{
            Success = $false; Path = $Path
            Errors = @("TMP_WRITE_FAILED:$($_.Exception.Message)")
        }
    }

    try {
        if (Test-Path -LiteralPath $Path -PathType Leaf) {
            $backupPath = "$Path.bak"
            [System.IO.File]::Replace($tmpPath, $Path, $backupPath, $true)
        } else {
            [System.IO.File]::Move($tmpPath, $Path)
        }
    } catch {
        Remove-Item -LiteralPath $tmpPath -ErrorAction SilentlyContinue
        return [PSCustomObject]@{
            Success = $false; Path = $Path
            Errors = @("ATOMIC_REPLACE_FAILED:$($_.Exception.Message)")
        }
    }

    return [PSCustomObject]@{ Success = $true; Path = $Path; Errors = @() }
}


# ─────────────────────────────────────────────────────────────────────────────
# ORCHESTRAZIONE: PRIMA CREAZIONE / APERTURA
# ─────────────────────────────────────────────────────────────────────────────

function Initialize-WinOptState {
    <#
      Punto di ingresso unico per "apri o crea" lo state file. Non esegue MAI
      una creazione silenziosa sopra un file esistente non leggibile o non
      valido - vincolo esplicito del TASK 1.

      Comportamento:
        - file assente         -> crea un nuovo state object di default e lo
                                   scrive (Result = 'Created')
        - file presente valido -> non scrive nulla, ritorna lo stato esistente
                                   cosi' com'e' (Result = 'AlreadyExists')
        - file presente ma
          corrotto/non valido/
          schema non supportato -> NON scrive, NON cancella, NON rinomina il
                                    file esistente. Ritorna solo la diagnosi
                                    (Result = 'BlockedExistingInvalid').

      Ritorna: { Result; State; Path; Errors; DetectedStatus }
    #>
    param(
        [string]$Path          = (Get-WinOptStateDefaultPath),
        [string]$WinOptVersion = $Script:WOU_DEFAULT_WINOPT_VERSION
    )

    $existing = Get-WinOptState -Path $Path

    if ($existing.Status -eq 'Valid') {
        return [PSCustomObject]@{
            Result = 'AlreadyExists'; State = $existing.State; Path = $Path
            Errors = @(); DetectedStatus = 'Valid'
        }
    }

    if ($existing.Status -eq 'Missing') {
        $new  = New-WinOptStateObject -WinOptVersion $WinOptVersion
        $save = Save-WinOptState -Path $Path -StateObject $new
        if ($save.Success) {
            return [PSCustomObject]@{
                Result = 'Created'; State = $new; Path = $Path
                Errors = @(); DetectedStatus = 'Missing'
            }
        } else {
            return [PSCustomObject]@{
                Result = 'CreateFailed'; State = $null; Path = $Path
                Errors = $save.Errors; DetectedStatus = 'Missing'
            }
        }
    }

    # CorruptJson | CorruptSchema | UnsupportedSchemaVersion
    return [PSCustomObject]@{
        Result = 'BlockedExistingInvalid'; State = $null; Path = $Path
        Errors = $existing.Errors; DetectedStatus = $existing.Status
    }
}
