#Requires -Version 5.1
<#
  WinOpt Unificata - State\MachineFingerprint.ps1
  TASK 20 - Punto architetturale aperto: un MachineId casuale nel JSON
  non basta a rilevare uno State copiato su un'altra macchina.

  Fingerprint PRUDENTE: combina alcuni identificatori nativi
  relativamente stabili (MachineGuid, seriali BIOS/scheda madre,
  ProcessorId) in un HASH ONE-WAY (SHA-256) - MAI i valori grezzi
  memorizzati o esposti. L'hash serve SOLO al confronto "questo State
  sembra appartenere a un altro PC", non puo' essere usato per risalire
  ai valori originali ne' come identificatore di tracking al di fuori di
  questo confronto interno.
#>

Set-StrictMode -Version Latest


function Get-WouMachineFingerprint {
    <# Ritorna una stringa Base64 (hash SHA-256) o $null se NESSUN dato e'
       disponibile (mai un valore fittizio/inventato in quel caso - un
       fingerprint assente e' onestamente "non determinabile", non un
       "match" o "mismatch" forzato). #>
    $components = New-Object System.Collections.Generic.List[string]

    try {
        $guid = Get-ItemPropertyValue -LiteralPath 'HKLM:\SOFTWARE\Microsoft\Cryptography' -Name 'MachineGuid' -ErrorAction Stop
        if ($guid) { $components.Add([string]$guid) }
    } catch { }

    try {
        $bios = Get-CimInstance -ClassName Win32_BIOS -ErrorAction Stop
        if ($bios.SerialNumber) { $components.Add([string]$bios.SerialNumber) }
    } catch { }

    try {
        $board = Get-CimInstance -ClassName Win32_BaseBoard -ErrorAction Stop
        if ($board.SerialNumber) { $components.Add([string]$board.SerialNumber) }
    } catch { }

    try {
        $cpu = Get-CimInstance -ClassName Win32_Processor -ErrorAction Stop | Select-Object -First 1
        if ($cpu.ProcessorId) { $components.Add([string]$cpu.ProcessorId) }
    } catch { }

    if ($components.Count -eq 0) { return $null }

    $combined = ($components -join '|')
    $sha256 = [System.Security.Cryptography.SHA256]::Create()
    try {
        $hashBytes = $sha256.ComputeHash([System.Text.Encoding]::UTF8.GetBytes($combined))
        return [Convert]::ToBase64String($hashBytes)
    } finally {
        $sha256.Dispose()
    }
}


function Test-WouMachineFingerprintStatus {
    <# Ritorna 'Match'|'Mismatch'|'Unknown' - MAI un default ottimistico.
       'Unknown' copre sia "nessun fingerprint memorizzato" (State v1/piu'
       vecchio) sia "impossibile calcolare quello corrente" - in
       entrambi i casi, la decisione di applicare vecchi AdoptionSnapshot
       spetta all'utente, mai automatica (vedi TASK 20 §13). #>
    param([string]$StoredFingerprint)

    if ([string]::IsNullOrWhiteSpace($StoredFingerprint)) { return 'Unknown' }
    $current = Get-WouMachineFingerprint
    if ([string]::IsNullOrWhiteSpace($current)) { return 'Unknown' }
    if ($current -eq $StoredFingerprint) { return 'Match' }
    return 'Mismatch'
}
