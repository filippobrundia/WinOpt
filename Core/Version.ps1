#Requires -Version 5.1
<#
  WinOpt Unificata - Core\Version.ps1
  TASK 20K - Release Candidate: UNICA fonte della versione, mai
  duplicata in altri file - GUI, CLI e README fanno tutti riferimento a
  questo stesso file /VERSION tramite Get-WouVersion.
#>

Set-StrictMode -Version Latest

function Get-WouVersion {
    <# Legge /VERSION relativo alla root del progetto - se assente o
       illeggibile, ritorna un valore onesto ("sconosciuta"), mai una
       versione inventata. #>
    param([Parameter(Mandatory = $true)][string]$RootPath)
    $versionPath = Join-Path $RootPath 'VERSION'
    if (-not (Test-Path -LiteralPath $versionPath)) { return 'sconosciuta' }
    try {
        $v = (Get-Content -LiteralPath $versionPath -Raw -Encoding UTF8).Trim()
        if ([string]::IsNullOrWhiteSpace($v)) { return 'sconosciuta' }
        return $v
    } catch {
        return 'sconosciuta'
    }
}
