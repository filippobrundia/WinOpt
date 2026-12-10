#Requires -Version 5.1
<#
  WinOpt Unificata - Tests\Test-SecurityDomain-NetworkProtection-LIVE.ps1
  TASK 20H - Test manuale dedicato SOLO a 'Defender.NetworkProtection',
  la proprieta' con evidenza reale su Windows (Tamper Protection attiva,
  ma NetworkProtection NON e' fra le impostazioni che Microsoft documenta
  come effettivamente protette - il vecchio veto preventivo era
  un'assunzione sbagliata, ora rimosso).

  Usa il Reader/Writer REALI del dominio (New-WouSecurityDomainAccessors),
  MAI una chiamata Set-MpPreference scritta a mano qui - stesso codice che
  gira in produzione, cosi' questo LIVE valida esattamente cio' che la GUI/
  CLI eseguirebbero.

  ═══════════════════════════════════════════════════════════════════════
  NON spegne MAI Tamper Protection, nemmeno temporaneamente - Tamper
  Protection viene solo LETTA (informativo), mai scritta. Se la scrittura
  di NetworkProtection fallisce o produce un mismatch, questo script lo
  riporta onestamente (WriteFailed/VerifyMismatch reali) - non tenta MAI
  un workaround per aggirare un blocco reale.
  ═══════════════════════════════════════════════════════════════════════
#>

Set-StrictMode -Version Latest
$ErrorActionPreference = 'Stop'

. (Join-Path $PSScriptRoot '..\Domains\SecurityDomain.ps1')

function Write-WouSectionHeader {
    param([string]$Text)
    Write-Host ""
    Write-Host ("=" * 74) -ForegroundColor DarkGray
    Write-Host $Text -ForegroundColor Yellow
    Write-Host ("=" * 74) -ForegroundColor DarkGray
}

function Test-WouIsElevated {
    try {
        $id = [Security.Principal.WindowsIdentity]::GetCurrent()
        $p  = New-Object Security.Principal.WindowsPrincipal($id)
        return $p.IsInRole([Security.Principal.WindowsBuiltInRole]::Administrator)
    } catch { return $false }
}

# ─────────────────────────────────────────────────────────────────────────────
Write-WouSectionHeader "WinOpt Unificata - Defender.NetworkProtection (TASK 20H) - modalita' LIVE"
Write-Host "Test dedicato a UNA sola proprieta' - non tocca nessun'altra impostazione Defender."

if (-not (Test-WouIsElevated)) {
    Write-Host "ATTENZIONE: sessione non elevata - Set-MpPreference richiede privilegi di amministratore." -ForegroundColor Yellow
}
if (-not (Test-WouDefenderModuleAvailable)) {
    Write-Host "Modulo Defender (Get-MpPreference) non disponibile su questo sistema - impossibile procedere." -ForegroundColor Red
    exit 1
}

$accessors = New-WouSecurityDomainAccessors

# ─────────────────────────────────────────────────────────────────────────────
# 1. Stato iniziale + 2. Tamper Protection (sola lettura, informativo)
# ─────────────────────────────────────────────────────────────────────────────
Write-WouSectionHeader "STATO INIZIALE"
$initialRead = & $accessors.StructuredReader 'Defender.NetworkProtection'
Write-Host ("Defender.NetworkProtection attuale: {0} (Status={1})" -f $initialRead.Value, $initialRead.Status)

$tamper = Test-WouTamperProtectionActive
$tamperText = if ($null -eq $tamper) { 'non determinabile' } elseif ($tamper) { 'ATTIVA' } else { 'non attiva' }
Write-Host ("Tamper Protection: {0}" -f $tamperText) -ForegroundColor $(if ($tamper -eq $true) { 'Yellow' } else { 'Gray' })
if ($tamper -eq $true) {
    Write-Host "Tamper Protection e' attiva, ma NetworkProtection non e' fra le impostazioni che Microsoft documenta come protette da essa - procediamo comunque a TENTARE, mai a presumere in anticipo." -ForegroundColor Yellow
}

if ($initialRead.Status -ne 'Found') {
    Write-Host "Impossibile leggere lo stato iniziale in modo affidabile (Status=$($initialRead.Status)) - interruzione prudente." -ForegroundColor Red
    exit 1
}
$originalValue = $initialRead.Value

# ─────────────────────────────────────────────────────────────────────────────
# 3. Comando previsto + 4. Conferma
# ─────────────────────────────────────────────────────────────────────────────
Write-WouSectionHeader "COMANDO CHE VERRA' ESEGUITO"
Write-Host "Set-MpPreference -EnableNetworkProtection AuditMode" -ForegroundColor White
Write-Host ""
Write-Host ("Valore attuale: {0}   ->   Valore target di prova: AuditMode" -f $originalValue)
Write-Host "Se la scrittura riesce e viene verificata, questo script la RIPRISTINERA' automaticamente al valore originale ($originalValue) al termine."

Write-WouSectionHeader "CONFERMA RICHIESTA"
Write-Host "Digita esattamente SCRIVI LIVE per procedere."
if ((Read-Host "Conferma") -ne 'SCRIVI LIVE') {
    Write-Host "Conferma non ricevuta - nessuna scrittura effettuata. Uscita." -ForegroundColor Yellow
    exit 0
}

# ─────────────────────────────────────────────────────────────────────────────
# 5. Tentativo di scrittura + 6. Rilettura immediata + 7. Risultato reale
# ─────────────────────────────────────────────────────────────────────────────
Write-WouSectionHeader "TENTATIVO DI SCRITTURA (AuditMode)"
$writeOutcome = 'Unknown'
$writeError = $null
try {
    & $accessors.Writer 'Defender.NetworkProtection' 'AuditMode'
    Write-Host "Set-MpPreference completato senza eccezioni." -ForegroundColor Green
} catch {
    $writeOutcome = 'WriteFailed'
    $writeError = $_.Exception.Message
    Write-Host ("WriteFailed - errore reale del cmdlet: {0}" -f $writeError) -ForegroundColor Red
}

if ($writeOutcome -ne 'WriteFailed') {
    $afterWriteRead = & $accessors.StructuredReader 'Defender.NetworkProtection'
    Write-Host ("Valore riletto subito dopo la scrittura: {0} (Status={1})" -f $afterWriteRead.Value, $afterWriteRead.Status)
    if ($afterWriteRead.Status -eq 'Found' -and $afterWriteRead.Value -eq 'AuditMode') {
        $writeOutcome = 'Match'
        Write-Host "RISULTATO: la scrittura ha avuto effetto reale - AuditMode confermato alla rilettura." -ForegroundColor Green
    } elseif ($afterWriteRead.Status -eq 'Found') {
        $writeOutcome = 'VerifyMismatch'
        Write-Host ("RISULTATO: VerifyMismatch - il cmdlet non ha lanciato, ma il valore reale e' '{0}', non 'AuditMode'. Se Tamper Protection sta bloccando silenziosamente questa proprieta' specifica, questo e' l'esito atteso - onestamente riportato, mai mascherato da un falso successo." -f $afterWriteRead.Value) -ForegroundColor Yellow
    } else {
        $writeOutcome = 'VerifyUnknown'
        Write-Host ("RISULTATO: VerifyUnknown - impossibile rileggere il valore dopo la scrittura (Status={0})." -f $afterWriteRead.Status) -ForegroundColor Yellow
    }
}

# ─────────────────────────────────────────────────────────────────────────────
# 8. Ripristino allo stato originale (stesso Writer+Verify, mai un workaround)
# ─────────────────────────────────────────────────────────────────────────────
Write-WouSectionHeader "RIPRISTINO AL VALORE ORIGINALE"
if ($writeOutcome -eq 'Match') {
    Write-Host ("Ripristino di Defender.NetworkProtection a '{0}'..." -f $originalValue)
    try {
        & $accessors.Writer 'Defender.NetworkProtection' $originalValue
        $afterRestoreRead = & $accessors.StructuredReader 'Defender.NetworkProtection'
        if ($afterRestoreRead.Status -eq 'Found' -and $afterRestoreRead.Value -eq $originalValue) {
            Write-Host ("Ripristino confermato: {0}" -f $afterRestoreRead.Value) -ForegroundColor Green
        } else {
            Write-Host ("ATTENZIONE: ripristino NON confermato alla rilettura - valore attuale: {0} (atteso: {1}). Verifica manualmente." -f $afterRestoreRead.Value, $originalValue) -ForegroundColor Red
        }
    } catch {
        Write-Host ("ATTENZIONE: il ripristino ha lanciato un'eccezione - {0}. Verifica manualmente lo stato di Defender.NetworkProtection." -f $_.Exception.Message) -ForegroundColor Red
    }
} else {
    Write-Host "Nessun ripristino necessario: la proprieta' non risulta effettivamente cambiata (esito: $writeOutcome)." -ForegroundColor Gray
}

Write-WouSectionHeader "COMPLETATO"
Write-Host ("Esito complessivo: {0}" -f $writeOutcome)
Write-Host "Tamper Protection non e' mai stata letta come blocco preventivo, ne' modificata in alcun modo."
