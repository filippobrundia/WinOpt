#Requires -Version 5.1
<#
  WinOpt Unificata - Core\VerifyEngine.ps1
  TASK 4 - Verify Engine generico

  Fonte normativa: Specifica Architetturale WinOpt Unificata v2.2 (FREEZE),
  I5 (UNKNOWN != FAIL, UNKNOWN != OK), I8, I20/I21.

  SCOPE DI QUESTO FILE (e solo questo):
    - una primitiva di confronto PURA, senza I/O (Compare-WouValues), che
      dato un valore atteso e uno reale decide Match/Mismatch secondo una
      semantica di confronto dichiarata esplicitamente dal chiamante - MAI
      indovinata
    - una primitiva di verifica COMPLETA (Invoke-DomainPropertyVerify) che
      usa un Reader fornito dal dominio per ottenere il valore reale, e
      produce un risultato strutturato Domain/Property/ExpectedValue/
      ActualValue/Outcome/ComparisonType/Reason
    - la regola architetturale congelata UNKNOWN != FAIL, UNKNOWN != OK,
      applicata sia quando il Reader lancia un'eccezione sia quando
      dichiara esplicitamente di non poter determinare lo stato

  ESPLICITAMENTE FUORI SCOPE (vedi risposta accompagnatoria):
    - Profile Engine, calcolo delta dei tre profili
    - Managed->Unmanaged orchestrato, Apply reale, Full Rollback orchestrato
    - lettura reale di registro/servizi/Windows
    - importer legacy, 01_BASELINE

  QUESTO FILE NON DIPENDE DA NESSUN ALTRO FILE DEL CORE (ne' StateStore, ne'
  AdoptionStore). E' una primitiva pura di confronto/verifica, pensata fin
  dall'inizio per essere usata da piu' consumer futuri (Apply, Restore da
  AdoptionSnapshot, Managed->Unmanaged, Full Rollback, Profile Engine) senza
  che nessuno di questi debba conoscerne i dettagli interni - e senza che
  questo file debba conoscere i dettagli di nessuno di loro.


  ═══════════════════════════════════════════════════════════════════════
  DECISIONI SULLA SEMANTICA DI CONFRONTO (leggere prima di usare il file)
  ═══════════════════════════════════════════════════════════════════════

  Cinque ComparisonType, dichiarati esplicitamente dal chiamante (mai
  dedotti automaticamente dal tipo del valore):

    Exact
      - Nessuna conversione tra "categorie" di valore (kind) diverse: un
        numero non e' MAI confrontato con una stringa, un booleano non e'
        MAI confrontato con un numero o una stringa, anche se i loro
        "ToString()" sarebbero coincidenti. Kind diverso = Mismatch, sempre.
      - Per i numeri, Exact e' deliberatamente rigoroso anche sul TIPO CLR:
        un [Int32] e un [Int64] con lo stesso valore matematico sono
        Mismatch sotto Exact (tipi .NET diversi). Questo e' intenzionale:
        Exact serve per i casi in cui l'identita' di tipo conta davvero
        (es. confrontare byte-per-byte un tipo di valore di registro). Per
        i casi normali in cui un dominio si aspetta solo "stesso valore
        numerico, non importa la larghezza del tipo", esiste ComparisonType
        Numeric - la scelta fra i due e' del chiamante, mai automatica.
      - Per le stringhe, il confronto e' case-sensitive (Ordinal).

    Numeric
      - Confronta il VALORE numerico indipendentemente dal tipo CLU esatto
        (Int32 1 == Int64 1 == Double 1.0). Richiede pero' che ENTRAMBI i
        lati siano gia' di tipo numerico: una stringa "1" non viene MAI
        interpretata/parsata come numero sotto Numeric - e' un Mismatch
        esplicito e deliberato (kind diverso), non un errore di battitura
        da correggere in futuro. Se un dominio ha davvero bisogno di
        confrontare un numero con la sua rappresentazione testuale, deve
        farlo esplicitamente nel proprio Reader (che e' del dominio, non di
        questo motore) - Verify non indovina mai una conversione simile.
      - IMPORTANTE (TASK 10A): Numeric confronta per VALORE MATEMATICO, non
        per pattern di bit. Int32(-1) e UInt32(4294967295) sono Mismatch
        sotto Numeric (-1 != 4294967295 come numeri), anche se rappresentano
        lo stesso DWORD a 32 bit - per quello esiste ComparisonType DWord,
        deliberatamente separato, non un'estensione di Numeric.

    DWord
      - Confronta per PATTERN A 32 BIT, non per valore matematico: Int32(-1)
        e UInt32(4294967295) sono Match (stesso 0xFFFFFFFF), perche' un
        registro DWORD e' fisicamente una quantita' a 32 bit e diverse API
        .NET/PowerShell possono restituirne il contenuto sia come Int32 con
        segno sia come UInt32 senza segno secondo il contesto - un dominio
        che legge un vero REG_DWORD deve poter dichiarare questa semantica
        esplicitamente, non subirla come effetto collaterale di Numeric.
        Introdotto dopo un fallimento REALE su Windows (LIVE test TASK 10):
        Multimedia.NetworkThrottlingIndex (valore atteso 0xFFFFFFFF,
        rappresentato come Int32 -1 nel manifest) risultava erroneamente
        Mismatch contro il valore realmente scritto nel registro
        (4294967295, letto come UInt32 in quel contesto), anche se il byte
        pattern sul disco era gia' esattamente quello desiderato. Resta
        comunque rigoroso quanto Numeric su un punto: richiede Kind='Number'
        su entrambi i lati (una stringa non diventa mai un DWORD per
        coincidenza), e due valori DAVVERO diversi (es. 1 e -1, o
        4294967294 e 4294967295) restano Mismatch - vedi
        ConvertTo-WouDWordCanonical per l'unica trasformazione ammessa
        (reinterpretazione di bit tramite BitConverter, mai un cast diretto
        ne' una maschera con il letterale 0xFFFFFFFF scritto a mano, che in
        PowerShell e' esso stesso -1 e non maschera nulla).

    Boolean
      - Richiede che ENTRAMBI i lati siano gia' [bool] (dopo il Reader).
        Nessuna interpretazione di 0/1, "true"/"false", "Yes"/"No" ecc.: se
        un dominio legge un valore che rappresenta un booleano in una forma
        diversa (es. un DWORD di registro 0/1), e' compito del Reader del
        dominio normalizzarlo a $true/$false PRIMA di restituirlo - non di
        questo motore indovinare quale forma testuale/numerica "conta come"
        booleano.

    CaseInsensitiveString
      - L'unico ComparisonType che esegue una conversione esplicita
        (ToString() su entrambi i lati) prima del confronto, perche' e'
        precisamente cio' che il chiamante ha dichiarato dichiarando questo
        tipo: "questa proprieta' e' testuale e il maiuscolo/minuscolo non e'
        significativo". Non e' una conversione "magica" perche' e' quella
        esplicitamente richiesta dal nome del ComparisonType stesso.

  Presenza/assenza di null e' gestita in modo UNIFORME, indipendentemente
  dal ComparisonType scelto: entrambi null => Match; uno solo dei due null
  => Mismatch. Nessun ComparisonType puo' far risultare un valore reale
  "uguale" a null per coincidenza di tipo.

  UNKNOWN e' riservato ESCLUSIVAMENTE al caso in cui il Reader non sia
  riuscito a determinare lo stato reale (eccezione, o dichiarazione
  esplicita di errore). Non esiste alcun percorso di codice in questo file
  che trasformi un Mismatch in Unknown o viceversa.

  ═══════════════════════════════════════════════════════════════════════
  ESTENSIONE TASK 9 - MARCATORE NotPresent (registro Windows reale)
  ═══════════════════════════════════════════════════════════════════════

  Motivazione: un valore di registro puo' essere realmente ASSENTE (la
  chiave/valore non esiste), uno stato diverso sia da "presente e vale
  $null" (che questo motore gia' supportava dal TASK 3) sia da qualunque
  valore reale. Rappresentarlo con $null avrebbe confuso i due concetti;
  rappresentarlo con una stringa "magica" arbitraria avrebbe rotto
  ComparisonType='Numeric' (una stringa non e' mai un Number, quindi due
  marcatori-stringa identici sarebbero risultati "Mismatch" invece di
  "Match" sotto Numeric - esattamente il tipo di comportamento accidentale
  che questo motore vuole evitare).

  Soluzione minima: un settimo... anzi un SESTO "kind" a se' stante,
  'NotPresent', riconosciuto da un marcatore strutturato canonico
  (New-WouNotPresentMarker) e trattato con un pre-check UNIVERSALE in
  Compare-WouValues, esattamente parallelo a quello gia' esistente per
  Null - quindi "NotPresent contro NotPresent" e' sempre Match, sotto
  QUALUNQUE ComparisonType (Exact, Numeric, Boolean, CaseInsensitiveString),
  senza bisogno che i chiamanti (RestoreEngine, PolicyEngine, PlanExecutor)
  cambino comportamento in base al ComparisonType dichiarato dalla
  proprieta'.

  IMPATTO SUI FILE GIA' VALIDATI: nessuno richiesto. Il marcatore e' un
  valore opaco per RestoreEngine/PolicyEngine/PlanExecutor/AdoptionStore/
  StateStore - lo trattano come tratterebbero qualunque altro valore
  (lo salvano, lo passano al Writer, lo ripassano a Compare-WouValues).
  Solo VerifyEngine.ps1 deve sapere cosa significa. La suite di
  regressione TASK 1-8 (106 test) e' stata rieseguita per confermare che
  nessun comportamento preesistente e' cambiato (i 106 test non usano mai
  questo marcatore, quindi il pre-check aggiunto non li tocca).
#>

Set-StrictMode -Version Latest

# TASK 10A - aggiunto 'DWord' (vedi sezione dedicata piu' sotto, prima di
# Compare-WouValues, per la motivazione completa: un registro DWORD e'
# una quantita' a 32 bit, e due rappresentazioni CLR con lo stesso bit
# pattern (es. Int32 -1 e UInt32 4294967295, entrambe 0xFFFFFFFF) devono
# poter essere considerate equivalenti - ma SOLO quando la proprieta'
# dichiara esplicitamente questa semantica, mai per 'Numeric' in generale.
$Script:WOU_VERIFY_COMPARISON_TYPES = @('Exact', 'Numeric', 'Boolean', 'CaseInsensitiveString', 'DWord')

# Tipi CLR considerati "numerici" ai fini di Get-WouValueKind. [bool] e'
# volutamente escluso (in .NET e' un tipo a se', e qui deve restare
# categorizzato come 'Boolean', mai come 'Number', anche se alcuni linguaggi
# lo tratterebbero come 0/1).
$Script:WOU_VERIFY_NUMERIC_CLR_TYPES = @(
    [byte], [sbyte], [int16], [uint16], [int32], [uint32],
    [int64], [uint64], [single], [double], [decimal]
)

# Marcatore canonico di "valore assente" (TASK 9). E' un PSCustomObject con
# una forma fissa e riconoscibile - sopravvive intatto al round-trip JSON
# (ConvertTo-Json / ConvertFrom-Json), perche' il riconoscimento e' basato
# sulla FORMA del valore (ha una proprieta' WouMarker='NotPresent'), non
# sull'identita' dell'istanza .NET originale.
$Script:WOU_NOT_PRESENT_TAG = 'NotPresent'

function New-WouNotPresentMarker {
    <#
      Da usare SEMPRE (mai ricreato ad-hoc altrove) per rappresentare
      "questo valore non esiste" - tipicamente in un CaptureReader di
      dominio (assenza rilevata al momento dell'adozione) o in un Writer di
      dominio che deve distinguere "scrivi questo valore" da "elimina il
      valore".
    #>
    return [PSCustomObject]@{ WouMarker = $Script:WOU_NOT_PRESENT_TAG }
}

function Test-WouIsNotPresent {
    <# Predicato di comodo per i domini: riconosce il marcatore sia
       nell'istanza originale sia in una ricostruita da JSON. #>
    param($Value)
    if ($null -eq $Value) { return $false }
    if (-not ($Value -is [System.Management.Automation.PSCustomObject])) { return $false }
    $names = @($Value.PSObject.Properties | ForEach-Object { $_.Name })
    if ($names -notcontains 'WouMarker') { return $false }
    return ([string]$Value.WouMarker -eq $Script:WOU_NOT_PRESENT_TAG)
}


function Get-WouValueKind {
    <#
      Categorizza un valore in una delle kind riconosciute da questo
      motore: Null, NotPresent, Boolean, String, Number, oppure 'Other' per
      qualunque altro tipo (array, oggetti complessi non riconosciuti,
      ecc. - fuori scope per un confronto scalare come questo).
    #>
    param($Value)

    if ($null -eq $Value) { return 'Null' }
    if (Test-WouIsNotPresent -Value $Value) { return 'NotPresent' }
    if ($Value -is [bool]) { return 'Boolean' }
    if ($Value -is [string]) { return 'String' }
    foreach ($t in $Script:WOU_VERIFY_NUMERIC_CLR_TYPES) {
        if ($Value -is $t) { return 'Number' }
    }
    return 'Other'
}


function ConvertTo-WouDWordCanonical {
    <#
      TASK 10A. Riporta un valore numerico alla sua rappresentazione
      canonica come pattern di 32 bit SENZA SEGNO (0..4294967295) -
      l'unica rappresentazione che rende Int32(-1) e UInt32(4294967295)
      "lo stesso DWORD", indipendentemente da quale dei due tipi CLR sia
      arrivato da dove (scrittura, lettura Registry, round-trip JSON).

      BUG REALE TROVATO IN TEST (diagnosticato su Windows reale, TASK 10A):
      NON usare MAI un cast diretto "[uint32]$valoreNegativo" - PowerShell
      esegue una conversione CONTROLLATA (checked), non una
      reinterpretazione di bit: lancia OverflowException su qualunque
      Int32 negativo. E NON usare MAI una maschera bit a bit con il
      letterale scritto a mano "0xFFFFFFFF" - PowerShell lo interpreta
      esso stesso come Int32 -1 (vedi TASK 10, stessa sorpresa gia'
      incontrata scrivendo il manifest), quindi "$x -band 0xFFFFFFFF" NON
      maschera davvero a 32 bit: se $x e' gia' negativo, il risultato resta
      -1 esteso a 64 bit invece del pattern a 32 bit atteso. L'unica
      tecnica corretta e verificata e' la reinterpretazione esplicita dei
      byte tramite [System.BitConverter], che NON esegue alcun controllo
      di intervallo e restituisce sempre il pattern di bit reale.
    #>
    param($Value)

    if ($null -eq $Value) {
        throw "ConvertTo-WouDWordCanonical: valore null, non rappresentabile come DWORD"
    }

    # Gia' esprimibile direttamente come intervallo UInt32 (0..4294967295):
    # nessuna reinterpretazione di bit necessaria, il valore e' gia' quello
    # canonico (copre sia un UInt32 reale sia un Int64/Double che porta lo
    # stesso valore non negativo, es. dopo un round-trip JSON).
    if ($Value -ge 0 -and $Value -le 4294967295) {
        return [uint32]$Value
    }

    # Altrimenti deve essere un valore negativo che rappresenta lo stesso
    # pattern a 32 bit in complemento a due (es. Int32/Int64 -1 per
    # 0xFFFFFFFF). Reinterpretazione esplicita dei byte, mai un cast o una
    # maschera bit a bit dirette (vedi motivazione sopra).
    if ($Value -lt 0 -and $Value -ge -2147483648) {
        $bytes = [System.BitConverter]::GetBytes([int32]$Value)
        return [System.BitConverter]::ToUInt32($bytes, 0)
    }

    throw "ConvertTo-WouDWordCanonical: valore '$Value' fuori dall'intervallo rappresentabile in 32 bit (ne' come Int32 con segno ne' come UInt32 senza segno)"
}


function Compare-WouValues {
    <#
      Confronto PURO: nessun I/O, nessuna lettura di stato reale. Riceve
      direttamente i due valori gia' ottenuti dal chiamante e restituisce
      { Outcome; Reason }. Questa e' la funzione condivisa - RestoreEngine
      (TASK 3) e Invoke-DomainPropertyVerify (sotto, in questo stesso file)
      chiamano ENTRAMBI questa funzione, cosi' la logica di confronto esiste
      in un unico posto.

      Outcome possibili qui: 'Match' | 'Mismatch' (mai 'Unknown' - Unknown
      esiste solo al livello di Invoke-DomainPropertyVerify, dove ha senso
      perche' li' un Reader puo' davvero fallire; un confronto puro fra due
      valori gia' disponibili non ha un concetto di "non lo so").
    #>
    param(
        $Expected,
        $Actual,
        [ValidateSet('Exact', 'Numeric', 'Boolean', 'CaseInsensitiveString', 'DWord')]
        [string]$ComparisonType = 'Exact'
    )

    $expKind = Get-WouValueKind -Value $Expected
    $actKind = Get-WouValueKind -Value $Actual

    # Regole universali, indipendenti dal ComparisonType (vedi decisioni).
    if ($expKind -eq 'Null' -and $actKind -eq 'Null') {
        return [PSCustomObject]@{ Outcome = 'Match'; Reason = 'BOTH_NULL' }
    }
    if ($expKind -eq 'Null' -or $actKind -eq 'Null') {
        return [PSCustomObject]@{ Outcome = 'Mismatch'; Reason = 'NULL_VS_NON_NULL' }
    }
    if ($expKind -eq 'NotPresent' -and $actKind -eq 'NotPresent') {
        return [PSCustomObject]@{ Outcome = 'Match'; Reason = 'BOTH_NOT_PRESENT' }
    }
    if ($expKind -eq 'NotPresent' -or $actKind -eq 'NotPresent') {
        return [PSCustomObject]@{ Outcome = 'Mismatch'; Reason = 'NOT_PRESENT_VS_PRESENT' }
    }

    switch ($ComparisonType) {

        'Exact' {
            if ($expKind -ne $actKind) {
                return [PSCustomObject]@{ Outcome = 'Mismatch'; Reason = "KIND_MISMATCH:$expKind vs $actKind" }
            }
            switch ($expKind) {
                'String' {
                    $eq = [string]::Equals([string]$Expected, [string]$Actual, [System.StringComparison]::Ordinal)
                    if ($eq) { return [PSCustomObject]@{ Outcome = 'Match'; Reason = 'STRING_EXACT_EQUAL' } }
                    return [PSCustomObject]@{ Outcome = 'Mismatch'; Reason = 'STRING_EXACT_DIFFERENT' }
                }
                'Boolean' {
                    if ($Expected -eq $Actual) { return [PSCustomObject]@{ Outcome = 'Match'; Reason = 'BOOLEAN_EQUAL' } }
                    return [PSCustomObject]@{ Outcome = 'Mismatch'; Reason = 'BOOLEAN_DIFFERENT' }
                }
                'Number' {
                    if ($Expected.GetType() -eq $Actual.GetType() -and $Expected -eq $Actual) {
                        return [PSCustomObject]@{ Outcome = 'Match'; Reason = 'NUMBER_EXACT_TYPE_AND_VALUE_EQUAL' }
                    }
                    return [PSCustomObject]@{ Outcome = 'Mismatch'; Reason = 'NUMBER_EXACT_TYPE_OR_VALUE_DIFFERENT' }
                }
                default {
                    return [PSCustomObject]@{ Outcome = 'Mismatch'; Reason = "UNSUPPORTED_KIND_FOR_EXACT:$expKind" }
                }
            }
        }

        'Numeric' {
            if ($expKind -ne 'Number' -or $actKind -ne 'Number') {
                return [PSCustomObject]@{ Outcome = 'Mismatch'; Reason = "NUMERIC_KIND_MISMATCH:$expKind vs $actKind" }
            }
            try {
                if ([decimal]$Expected -eq [decimal]$Actual) {
                    return [PSCustomObject]@{ Outcome = 'Match'; Reason = 'NUMERIC_VALUE_EQUAL' }
                }
                return [PSCustomObject]@{ Outcome = 'Mismatch'; Reason = 'NUMERIC_VALUE_DIFFERENT' }
            } catch {
                return [PSCustomObject]@{ Outcome = 'Mismatch'; Reason = "NUMERIC_CAST_FAILED:$($_.Exception.Message)" }
            }
        }

        'DWord' {
            # TASK 10A. Confronto per PATTERN A 32 BIT, non per valore
            # numerico "matematico" come Numeric: un registro DWORD e' una
            # quantita' a 32 bit, quindi Int32(-1) e UInt32(4294967295)
            # DEVONO essere Match qui (stesso bit pattern 0xFFFFFFFF),
            # anche se matematicamente -1 != 4294967295 - esattamente il
            # caso che ha fatto fallire Multimedia.NetworkThrottlingIndex
            # sul LIVE test reale. Richiede comunque Kind='Number' su
            # entrambi i lati (stessa disciplina di Numeric: una stringa
            # non viene mai interpretata come numero, qui nemmeno come
            # DWORD).
            if ($expKind -ne 'Number' -or $actKind -ne 'Number') {
                return [PSCustomObject]@{ Outcome = 'Mismatch'; Reason = "DWORD_KIND_MISMATCH:$expKind vs $actKind" }
            }
            try {
                $expCanonical = ConvertTo-WouDWordCanonical -Value $Expected
                $actCanonical = ConvertTo-WouDWordCanonical -Value $Actual
                if ($expCanonical -eq $actCanonical) {
                    return [PSCustomObject]@{ Outcome = 'Match'; Reason = 'DWORD_BITPATTERN_EQUAL' }
                }
                return [PSCustomObject]@{ Outcome = 'Mismatch'; Reason = 'DWORD_BITPATTERN_DIFFERENT' }
            } catch {
                return [PSCustomObject]@{ Outcome = 'Mismatch'; Reason = "DWORD_CANONICALIZATION_FAILED:$($_.Exception.Message)" }
            }
        }

        'Boolean' {
            if ($expKind -ne 'Boolean' -or $actKind -ne 'Boolean') {
                return [PSCustomObject]@{ Outcome = 'Mismatch'; Reason = "BOOLEAN_KIND_MISMATCH:$expKind vs $actKind" }
            }
            if ($Expected -eq $Actual) { return [PSCustomObject]@{ Outcome = 'Match'; Reason = 'BOOLEAN_EQUAL' } }
            return [PSCustomObject]@{ Outcome = 'Mismatch'; Reason = 'BOOLEAN_DIFFERENT' }
        }

        'CaseInsensitiveString' {
            $eq = [string]::Equals([string]$Expected, [string]$Actual, [System.StringComparison]::OrdinalIgnoreCase)
            if ($eq) { return [PSCustomObject]@{ Outcome = 'Match'; Reason = 'STRING_CASE_INSENSITIVE_EQUAL' } }
            return [PSCustomObject]@{ Outcome = 'Mismatch'; Reason = 'STRING_CASE_INSENSITIVE_DIFFERENT' }
        }
    }
}


function Invoke-DomainPropertyVerify {
    <#
      Verify completo: ottiene il valore reale tramite il Reader del
      dominio e lo confronta con ExpectedValue secondo ComparisonType.

      CONTRATTO DEL READER (diverso, deliberatamente, da quello usato in
      RestoreEngine/TASK 3 - vedi nota sotto "perche' due contratti"):
      invocato come "& $Reader $Property", deve restituire un PSCustomObject
      con:
        Status       : 'Found' | 'NotFound' | 'ReadError' | 'NotApplicable'
                       (obbligatorio)
        Value        : il valore reale, significativo solo se Status='Found'
        ErrorMessage : opzionale, usato se Status='ReadError' o
                       'NotApplicable' (motivo leggibile)

      Un Reader che lancia un'eccezione e' trattato allo stesso modo di uno
      che dichiara Status='ReadError': in entrambi i casi Outcome='Unknown'.

      QUATTRO status, quattro significati REALMENTE diversi (TASK 11 ha
      aggiunto il quarto - vedi motivazione dettagliata nel case
      'NotApplicable' piu' sotto):
        Found          - l'entita' esiste, il valore e' stato letto
        NotFound       - l'entita' esiste, questo valore specifico no
        ReadError      - non e' stato possibile determinare lo stato
                         (permessi, errore transitorio, ecc.)
        NotApplicable  - l'entita' sottostante non esiste affatto su questo
                         sistema (es. un servizio non installato) - un
                         fatto strutturale della macchina, non un errore
                         di lettura ne' un valore mancante da confrontare

      PERCHE' DUE CONTRATTI DI READER DIVERSI NEL CORE (questo file vs
      RestoreEngine.ps1): RestoreEngine legge un valore SUBITO DOPO averlo
      scritto lui stesso - "assente" non e' un esito significativo in quel
      contesto (la proprieta' esiste per definizione, l'ha appena scritta),
      quindi un Reader a valore nudo (con eccezione = fallimento) e'
      sufficiente e piu' semplice. Qui il Verify deve poter distinguere
      esplicitamente "la proprieta' non esiste sul sistema reale" da
      "esiste e vale null" da "non sono riuscito a leggerla" da "l'entita'
      stessa non esiste" - quattro esiti realmente distinti che un valore
      nudo non potrebbe rappresentare senza ambiguita'. Un contratto piu'
      ricco qui e' necessario, non capriccioso.

      Risultato:
        Domain, Property, ExpectedValue, ActualValue, Outcome
        ('Match'|'Mismatch'|'Unknown'|'NotApplicable' - quest'ultimo
        riservato nel TASK 4 per un futuro consumer Managed/Unmanaged e
        attivato qui nel TASK 11, primo caso reale: un servizio Windows
        assente sulla macchina), ComparisonType, Reason.

      BUG TROVATO IN TEST: un parametro Mandatory senza [AllowNull()]
      rifiuta $null in fase di binding PRIMA ancora che il corpo della
      funzione venga eseguito ("Cannot bind argument to parameter
      'ExpectedValue' because it is null") - un problema serio per una
      funzione il cui intero scopo include il confronto esplicito con
      valori null (vedi test "null atteso vs null reale"). Corretto
      aggiungendo [AllowNull()] a -ExpectedValue.
    #>
    param(
        [Parameter(Mandatory = $true)][string]$Domain,
        [Parameter(Mandatory = $true)][string]$Property,
        [Parameter(Mandatory = $true)][AllowNull()]$ExpectedValue,
        [Parameter(Mandatory = $true)][scriptblock]$Reader,
        [ValidateSet('Exact', 'Numeric', 'Boolean', 'CaseInsensitiveString', 'DWord')]
        [string]$ComparisonType = 'Exact'
    )

    $result = [ordered]@{
        Domain         = $Domain
        Property       = $Property
        ExpectedValue  = $ExpectedValue
        ActualValue    = $null
        Outcome        = 'Unknown'
        ComparisonType = $ComparisonType
        Reason         = $null
    }

    $readOutcome = $null
    try {
        $readOutcome = & $Reader $Property
    } catch {
        $result.Outcome = 'Unknown'
        $result.Reason  = "READER_THREW:$($_.Exception.Message)"
        return [PSCustomObject]$result
    }

    if ($null -eq $readOutcome -or
        (@($readOutcome.PSObject.Properties | ForEach-Object { $_.Name }) -notcontains 'Status')) {
        $result.Outcome = 'Unknown'
        $result.Reason  = 'READER_CONTRACT_VIOLATION:missing Status'
        return [PSCustomObject]$result
    }

    switch ($readOutcome.Status) {

        'ReadError' {
            $msg = $null
            if (@($readOutcome.PSObject.Properties | ForEach-Object { $_.Name }) -contains 'ErrorMessage') {
                $msg = $readOutcome.ErrorMessage
            }
            $result.Outcome = 'Unknown'
            $result.Reason  = "READ_ERROR:$msg"
            return [PSCustomObject]$result
        }

        'NotFound' {
            $result.ActualValue = $null
            # Deliberato: "assente" e "presente con valore null" NON sono
            # trattati come equivalenti nemmeno quando ExpectedValue e' esso
            # stesso null - sono due stati realmente diversi del sistema
            # reale, e confonderli sarebbe esattamente il tipo di
            # conversione "magica" che questo motore vuole evitare.
            if ($null -eq $ExpectedValue) {
                $result.Outcome = 'Mismatch'
                $result.Reason  = 'ACTUAL_NOT_FOUND_EXPECTED_NULL'
            } else {
                $result.Outcome = 'Mismatch'
                $result.Reason  = 'ACTUAL_NOT_FOUND'
            }
            return [PSCustomObject]$result
        }

        'NotApplicable' {
            # TASK 11. Distinto sia da NotFound (l'ENTITA' esiste, ma questo
            # singolo valore non e' impostato - es. una chiave di registro
            # presente senza quel value specifico) sia da ReadError
            # (l'entita' esiste ma non e' stato possibile leggerla - errore
            # transitorio o di permessi). NotApplicable significa: l'entita'
            # sottostante NON ESISTE AFFATTO su questo sistema (es. un
            # servizio Windows che qui non e' installato) - non e' un
            # fallimento del confronto, e' un fatto strutturale della
            # macchina. Outcome=NotApplicable SEMPRE, indipendentemente da
            # ExpectedValue - a differenza di NotFound, qui non ha senso
            # nemmeno chiedersi se "il valore atteso coincide", perche' non
            # esiste alcun contenitore in cui quel valore potrebbe stare.
            $result.ActualValue = $null
            $msg = $null
            if (@($readOutcome.PSObject.Properties | ForEach-Object { $_.Name }) -contains 'ErrorMessage') {
                $msg = $readOutcome.ErrorMessage
            }
            $result.Outcome = 'NotApplicable'
            $result.Reason  = if ($msg) { "NOT_APPLICABLE:$msg" } else { 'NOT_APPLICABLE' }
            return [PSCustomObject]$result
        }

        'Found' {
            $actualValue = $readOutcome.Value
            $result.ActualValue = $actualValue
            $cmp = Compare-WouValues -Expected $ExpectedValue -Actual $actualValue -ComparisonType $ComparisonType
            $result.Outcome = $cmp.Outcome
            $result.Reason  = $cmp.Reason
            return [PSCustomObject]$result
        }

        default {
            $result.Outcome = 'Unknown'
            $result.Reason  = "READER_CONTRACT_VIOLATION:unknown Status '$($readOutcome.Status)'"
            return [PSCustomObject]$result
        }
    }
}
