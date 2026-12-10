#Requires -Version 5.1
<#
  WinOpt Unificata - Logs\Logging.ps1
  TASK 20 - Logging unificato (§18): separa il riepilogo user-facing dal
  log tecnico, con rotazione/pulizia semplice - niente crescita illimitata.
#>

Set-StrictMode -Version Latest

$Script:WOU_LOG_MAX_FILES = 10   # rotazione semplice: mantiene solo i piu' recenti


function Get-WouLogFilePath {
    param([Parameter(Mandatory = $true)][string]$LogsRoot, [ValidateSet('Technical', 'Summary')][string]$Kind = 'Technical')
    if (-not (Test-Path -LiteralPath $LogsRoot)) { New-Item -ItemType Directory -Path $LogsRoot -Force | Out-Null }
    $stamp = Get-Date -Format 'yyyyMMdd'
    $suffix = if ($Kind -eq 'Summary') { 'summary' } else { 'technical' }
    return Join-Path $LogsRoot "WinOpt_$($suffix)_$stamp.log"
}


function Write-WouLog {
    <# Log TECNICO - dettaglio completo, mai mostrato direttamente
       all'utente (§19: nessuna eccezione grezza in UI). #>
    param(
        [Parameter(Mandatory = $true)][string]$LogsRoot,
        [Parameter(Mandatory = $true)][string]$Message,
        [ValidateSet('INFO', 'WARN', 'ERROR', 'OK')][string]$Level = 'INFO'
    )
    $path = Get-WouLogFilePath -LogsRoot $LogsRoot -Kind 'Technical'
    $line = "[{0:yyyy-MM-dd HH:mm:ss}] [{1}] {2}" -f (Get-Date), $Level, $Message
    Add-Content -LiteralPath $path -Value $line -Encoding UTF8
}


function Write-WouUserSummary {
    <# Riepilogo LEGGIBILE - poche righe per l'utente, mai un dump tecnico. #>
    param([Parameter(Mandatory = $true)][string]$LogsRoot, [Parameter(Mandatory = $true)][string]$Message)
    $path = Get-WouLogFilePath -LogsRoot $LogsRoot -Kind 'Summary'
    $line = "[{0:yyyy-MM-dd HH:mm}] {1}" -f (Get-Date), $Message
    Add-Content -LiteralPath $path -Value $line -Encoding UTF8
}


function Invoke-WouLogRotation {
    <# Rimuove i file di log piu' vecchi oltre WOU_LOG_MAX_FILES per
       ciascun Kind - pulizia semplice, mai una crescita illimitata. #>
    param([Parameter(Mandatory = $true)][string]$LogsRoot)
    if (-not (Test-Path -LiteralPath $LogsRoot)) { return }
    foreach ($pattern in @('WinOpt_technical_*.log', 'WinOpt_summary_*.log')) {
        $files = @(Get-ChildItem -LiteralPath $LogsRoot -Filter $pattern -File -ErrorAction SilentlyContinue | Sort-Object LastWriteTime -Descending)
        if ($files.Count -gt $Script:WOU_LOG_MAX_FILES) {
            $toRemove = @($files | Select-Object -Skip $Script:WOU_LOG_MAX_FILES)
            foreach ($f in $toRemove) { Remove-Item -LiteralPath $f.FullName -Force -ErrorAction SilentlyContinue }
        }
    }
}


function ConvertTo-WouUserFriendlyError {
    <# Traduce un'eccezione PowerShell grezza in un messaggio user-facing
       breve - i dettagli tecnici restano SOLO nel log tecnico (§19). #>
    param([Parameter(Mandatory = $true)]$ErrorRecord, [Parameter(Mandatory = $true)][string]$LogsRoot)
    Write-WouLog -LogsRoot $LogsRoot -Level 'ERROR' -Message ("Eccezione: {0}`nStackTrace: {1}" -f $ErrorRecord.Exception.Message, $ErrorRecord.ScriptStackTrace)
    return "Operazione non completata. [Mostra dettagli] -> vedi log tecnico in $LogsRoot"
}
