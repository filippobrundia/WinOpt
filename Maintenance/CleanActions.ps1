#Requires -Version 5.1
<#
  WinOpt Unificata - Maintenance\CleanActions.ps1
  TASK 21B-D - Clean: recupero CONCETTUALE delle funzioni del vecchio
  40_CLEAN\SAFE.ps1 (MASTER) - MAI una copia dello script originale.
  Nuove Maintenance Action moderne, coerenti col motore attuale (stesso
  schema New-WouMaintenanceResult di Actions.ps1, stesso pattern
  error-containment per-item gia' validato in
  Invoke-WouClearWindowsUpdateCacheAction).

  Ogni categoria: azione strutturata, RiskLevel dichiarato, CanAutoRun
  SEMPRE false, logging tramite il chiamante (Maintenance action
  generiche), error containment per-item (un file bloccato non deve mai
  interrompere l'intera pulizia), quantita' liberata riportata quando
  misurabile, MAI un kill di processi browser.

  Vietato per esplicita richiesta: registry cleaner, RAM cleaner, cache
  killer indiscriminato, cancellazione cieca di directory - ogni
  categoria opera SOLO sui percorsi noti e dichiarati qui sotto, mai un
  pattern generico "cancella tutto sotto X".
#>

Set-StrictMode -Version Latest

. (Join-Path $PSScriptRoot 'Actions.ps1')


function Format-WouCleanBytes {
    <# Formattazione leggibile - MAI "0MB" per quantita' piccole ma reali. #>
    param([int64]$Bytes)
    if ($Bytes -ge 1GB) { return "$([math]::Round($Bytes / 1GB, 2))GB" }
    if ($Bytes -ge 1MB) { return "$([math]::Round($Bytes / 1MB, 1))MB" }
    if ($Bytes -ge 1KB) { return "$([math]::Round($Bytes / 1KB, 0))KB" }
    return "${Bytes}B"
}


function Get-WouCleanCategoryCatalog {
    <#
      Catalogo delle categorie Clean - percorsi ESATTI e dichiarati, MAI
      un pattern generico. DefaultSelected riflette il piano approvato:
      Temp utente/Windows/Delivery Optimization/WER/Thumbnail cache
      selezionati di default; Browser cache/Cestino NON selezionati di
      default (piu' rischiosi/intrusivi); Windows Update cache riusa
      l'azione ESISTENTE (Actions.ps1, invariata - Id='ClearWindowsUpdateCache',
      mai duplicata qui). Prefetch e' SOLO Advanced, mai selezionato di
      default, mai raccomandato come manutenzione ordinaria (Windows lo
      ricostruisce automaticamente).
    #>
    return @(
        [PSCustomObject]@{
            Id = 'CleanUserTemp'; Title = 'Pulisci file temporanei utente'
            Description = "Rimuove il contenuto di %TEMP% (cartella temporanea dell'utente corrente). File in uso vengono saltati, mai forzati."
            RiskLevel = 'Low'; DefaultSelected = $true; IsAdvanced = $false
        }
        [PSCustomObject]@{
            Id = 'CleanWindowsTemp'; Title = 'Pulisci file temporanei di Windows'
            Description = 'Rimuove il contenuto di %WINDIR%\Temp. File in uso vengono saltati, mai forzati.'
            RiskLevel = 'Low'; DefaultSelected = $true; IsAdvanced = $false
        }
        [PSCustomObject]@{
            Id = 'CleanDeliveryOptimization'; Title = 'Pulisci cache Delivery Optimization'
            Description = 'Rimuove la cache di Delivery Optimization (%WINDIR%\SoftwareDistribution\DeliveryOptimization\Cache) - dati di condivisione peer-to-peer degli aggiornamenti, ricostruiti automaticamente.'
            RiskLevel = 'Low'; DefaultSelected = $true; IsAdvanced = $false
        }
        [PSCustomObject]@{
            Id = 'CleanWer'; Title = 'Pulisci segnalazioni di errore (WER)'
            Description = 'Rimuove i report di errore archiviati/in coda (Windows Error Reporting), sia utente sia di sistema - mai informazioni di sistema attive.'
            RiskLevel = 'Low'; DefaultSelected = $true; IsAdvanced = $false
        }
        [PSCustomObject]@{
            Id = 'CleanThumbnailCache'; Title = 'Pulisci cache miniature'
            Description = 'Rimuove i file thumbcache_*.db (cache miniature di Esplora File) - vengono rigenerati automaticamente.'
            RiskLevel = 'Low'; DefaultSelected = $true; IsAdvanced = $false
        }
        [PSCustomObject]@{
            Id = 'CleanWingetCache'; Title = 'Pulisci cache Winget'
            Description = 'Rimuove i pacchetti/installer temporanei rimasti in %LOCALAPPDATA%\Temp\WinGet.'
            RiskLevel = 'Low'; DefaultSelected = $true; IsAdvanced = $false
        }
        [PSCustomObject]@{
            Id = 'FlushDnsCache'; Title = 'Svuota cache DNS (ipconfig /flushdns)'
            Description = 'Esegue ipconfig /flushdns per azzerare la cache di risoluzione DNS locale.'
            RiskLevel = 'Low'; DefaultSelected = $true; IsAdvanced = $false
        }
        [PSCustomObject]@{
            Id = 'CleanDirectXShaderCache'; Title = 'Pulisci DirectX Shader Cache'
            Description = 'Rimuove la cache shader DirectX (%LOCALAPPDATA%\D3DSCache) - utile dopo aggiornamenti driver GPU o stuttering, rigenerata automaticamente.'
            RiskLevel = 'Low'; DefaultSelected = $false; IsAdvanced = $false
        }
        [PSCustomObject]@{
            Id = 'CleanCrashDumps'; Title = 'Pulisci crash dump (Minidump / CrashDumps)'
            Description = 'Rimuove i dump di arresto anomalo (%WINDIR%\Minidump, MEMORY.DMP, %LOCALAPPDATA%\CrashDumps).'
            RiskLevel = 'Low'; DefaultSelected = $false; IsAdvanced = $false
        }
        [PSCustomObject]@{
            Id = 'ClearWindowsUpdateCache'; Title = 'Pulisci cache Windows Update'
            Description = 'Azione gia'' esistente (Maintenance\Actions.ps1, invariata) - qui solo esposta anche come categoria Clean selezionabile.'
            RiskLevel = 'Low'; DefaultSelected = $false; IsAdvanced = $false
        }
        [PSCustomObject]@{
            Id = 'CleanDismComponentStore'; Title = 'Pulisci Component Store WinSxS (DISM StartComponentCleanup)'
            Description = 'Esegue DISM /Online /Cleanup-Image /StartComponentCleanup: rimuove in sicurezza le vecchie versioni di componenti Windows accumulate dagli aggiornamenti (puo'' liberare 2-6 GB).'
            RiskLevel = 'Low'; DefaultSelected = $false; IsAdvanced = $false
        }
        [PSCustomObject]@{
            Id = 'CleanDiskNative'; Title = 'Pulizia Disco nativa Windows (cleanmgr /sagerun)'
            Description = 'Esegue Pulizia Disco nativa di Windows sui profili sicuri (log upgrade, file di installazione temporanei, residui aggiornamenti).'
            RiskLevel = 'Low'; DefaultSelected = $false; IsAdvanced = $false
        }
        [PSCustomObject]@{
            Id = 'OptimizeSystemVolume'; Title = 'Ottimizza disco di sistema (TRIM su SSD / Defrag solo su HDD)'
            Description = 'Rileva il tipo di disco di sistema: esegue Optimize-Volume -ReTrim su SSD/NVMe oppure -Defrag solo se il disco e'' un HDD.'
            RiskLevel = 'Low'; DefaultSelected = $false; IsAdvanced = $false
        }
        [PSCustomObject]@{
            Id = 'CleanRecycleBin'; Title = 'Svuota il Cestino'
            Description = 'Elimina DEFINITIVAMENTE il contenuto del Cestino - operazione irreversibile, per questo NON selezionata di default.'
            RiskLevel = 'Medium'; DefaultSelected = $false; IsAdvanced = $false
        }
        [PSCustomObject]@{
            Id = 'CleanBrowserCache'; Title = 'Pulisci cache Edge'
            Description = 'Rimuove la cache di Microsoft Edge. Se Edge risulta aperto, questa categoria viene SALTATA (mai una chiusura forzata del browser) - riprovare a Edge chiuso.'
            RiskLevel = 'Low'; DefaultSelected = $false; IsAdvanced = $false
        }
        [PSCustomObject]@{
            Id = 'CleanDismResetBase'; Title = 'Pulisci WinSxS profondo (DISM /StartComponentCleanup /ResetBase)'
            Description = 'Esegue DISM /StartComponentCleanup /ResetBase: libera il massimo spazio dal component store, ma rende permanenti gli aggiornamenti gia'' installati (non saranno piu'' disinstallabili).'
            RiskLevel = 'Medium'; DefaultSelected = $false; IsAdvanced = $true
        }
        [PSCustomObject]@{
            Id = 'CleanPrefetch'; Title = 'Pulisci Prefetch'
            Description = 'Rimuove i file di prefetch (%WINDIR%\Prefetch). Windows li ricostruisce automaticamente, ma la ricostruzione puo'' rallentare temporaneamente l''avvio delle applicazioni usate di frequente - NON raccomandato come manutenzione ordinaria.'
            RiskLevel = 'Low'; DefaultSelected = $false; IsAdvanced = $true
        }
    )
}


function Get-WouCleanCategoryEntry {
    param([Parameter(Mandatory = $true)][string]$Id)
    foreach ($c in (Get-WouCleanCategoryCatalog)) { if ($c.Id -eq $Id) { return $c } }
    return $null
}


function Get-WouCleanCategoryPaths {
    <#
      UNICA fonte di verita' per i percorsi reali di ciascuna categoria -
      usata sia da Invoke-WouCleanAnalyze (sola lettura) sia da
      Invoke-WouCleanExecute (cancellazione) - mai due elenchi di
      percorsi diversi che potrebbero disallinearsi.
    #>
    param([Parameter(Mandatory = $true)][string]$CategoryId)

    switch ($CategoryId) {
        'CleanUserTemp' {
            return @($env:TEMP)
        }
        'CleanWindowsTemp' {
            return @((Join-Path $env:SystemRoot 'Temp'))
        }
        'CleanDeliveryOptimization' {
            return @((Join-Path $env:SystemRoot 'SoftwareDistribution\DeliveryOptimization\Cache'))
        }
        'CleanWer' {
            return @(
                (Join-Path $env:LOCALAPPDATA 'Microsoft\Windows\WER\ReportArchive')
                (Join-Path $env:LOCALAPPDATA 'Microsoft\Windows\WER\ReportQueue')
                (Join-Path $env:ProgramData 'Microsoft\Windows\WER\ReportArchive')
                (Join-Path $env:ProgramData 'Microsoft\Windows\WER\ReportQueue')
            )
        }
        'CleanWingetCache' {
            return @((Join-Path $env:LOCALAPPDATA 'Temp\WinGet'))
        }
        'CleanDirectXShaderCache' {
            return @((Join-Path $env:LOCALAPPDATA 'D3DSCache'))
        }
        'CleanCrashDumps' {
            return @(
                (Join-Path $env:SystemRoot 'Minidump')
                (Join-Path $env:LOCALAPPDATA 'CrashDumps')
            )
        }
        'CleanBrowserCache' {
            return @(
                (Join-Path $env:LOCALAPPDATA 'Microsoft\Edge\User Data\Default\Cache')
                (Join-Path $env:LOCALAPPDATA 'Microsoft\Edge\User Data\Default\Code Cache')
            )
        }
        'CleanPrefetch' {
            return @((Join-Path $env:SystemRoot 'Prefetch'))
        }
        default { return @() }
    }
}


function Get-WouCleanThumbnailCacheFiles {
    <# Caso speciale: file specifici per pattern (thumbcache_*.db), non
       un'intera cartella - MAI un pattern generico su tutta la cartella
       Explorer (che contiene anche altri dati, non solo le miniature). #>
    $explorerDir = Join-Path $env:LOCALAPPDATA 'Microsoft\Windows\Explorer'
    if (-not (Test-Path -LiteralPath $explorerDir)) { return @() }
    return @(Get-ChildItem -LiteralPath $explorerDir -Filter 'thumbcache_*.db' -Force -ErrorAction SilentlyContinue)
}


function Test-WouEdgeRunning {
    return [bool](Get-Process -Name 'msedge' -ErrorAction SilentlyContinue)
}


function Measure-WouCleanCategorySize {
    <# Sola lettura - MAI cancella nulla. Usata per "Analizza": stima lo
       spazio liberabile prima di qualunque conferma di cancellazione. #>
    param([Parameter(Mandatory = $true)][string]$CategoryId)

    if ($CategoryId -eq 'CleanRecycleBin') {
        try {
            $shell = New-Object -ComObject Shell.Application
            $recycleBin = $shell.NameSpace(10)
            $totalSize = 0L
            $itemCount = 0
            foreach ($item in $recycleBin.Items()) {
                $itemCount++
                try { $totalSize += [int64]$recycleBin.GetDetailsOf($item, 3) } catch { }
            }
            return [PSCustomObject]@{ CategoryId = $CategoryId; SizeBytes = $totalSize; ItemCount = $itemCount; Status = 'Success'; ErrorMessage = $null }
        } catch {
            return [PSCustomObject]@{ CategoryId = $CategoryId; SizeBytes = 0; ItemCount = 0; Status = 'Unknown'; ErrorMessage = $_.Exception.Message }
        }
    }

    if ($CategoryId -eq 'CleanBrowserCache' -and (Test-WouEdgeRunning)) {
        return [PSCustomObject]@{ CategoryId = $CategoryId; SizeBytes = 0; ItemCount = 0; Status = 'Skipped'; ErrorMessage = 'Edge risulta aperto - analisi saltata, mai una chiusura forzata.' }
    }

    if ($CategoryId -in @('FlushDnsCache', 'CleanDismComponentStore', 'CleanDismResetBase', 'CleanDiskNative', 'OptimizeSystemVolume')) {
        return [PSCustomObject]@{ CategoryId = $CategoryId; SizeBytes = 0; ItemCount = 0; Status = 'Skipped'; ErrorMessage = 'Azione CLI nativa Windows (eseguita su richiesta, nessuna stima statica).' }
    }

    if ($CategoryId -eq 'ClearWindowsUpdateCache') {
        $cachePath = Join-Path $env:SystemRoot 'SoftwareDistribution\Download'
        $items = if (Test-Path -LiteralPath $cachePath) { @(Get-ChildItem -LiteralPath $cachePath -Recurse -Force -ErrorAction SilentlyContinue) } else { @() }
        $measureResultA = $items | Where-Object { -not $_.PSIsContainer } | Measure-Object -Property Length -Sum
        $size = if ($measureResultA) { $measureResultA.Sum } else { 0 }
        return [PSCustomObject]@{ CategoryId = $CategoryId; SizeBytes = [int64]($size); ItemCount = @($items).Count; Status = 'Success'; ErrorMessage = $null }
    }

    $files = if ($CategoryId -eq 'CleanThumbnailCache') {
        @(Get-WouCleanThumbnailCacheFiles)
    } else {
        $paths = @(Get-WouCleanCategoryPaths -CategoryId $CategoryId)
        $collected = @()
        foreach ($p in $paths) {
            if ((-not [string]::IsNullOrWhiteSpace($p)) -and (Test-Path -LiteralPath $p)) {
                $collected += @(Get-ChildItem -LiteralPath $p -Recurse -Force -ErrorAction SilentlyContinue | Where-Object { -not $_.PSIsContainer })
            }
        }
        if ($CategoryId -eq 'CleanCrashDumps' -and -not [string]::IsNullOrWhiteSpace($env:SystemRoot)) {
            $memDump = Join-Path $env:SystemRoot 'MEMORY.DMP'
            if (Test-Path -LiteralPath $memDump) { $collected += @(Get-Item -LiteralPath $memDump -Force -ErrorAction SilentlyContinue) }
        }
        $collected
    }

    $measureResultB = $files | Measure-Object -Property Length -Sum
    $totalBytes = if ($measureResultB) { $measureResultB.Sum } else { 0 }
    return [PSCustomObject]@{ CategoryId = $CategoryId; SizeBytes = [int64]($totalBytes); ItemCount = @($files).Count; Status = 'Success'; ErrorMessage = $null }
}


function Invoke-WouCleanCategoryExecute {
    <#
      Cancellazione reale di UNA categoria - error containment per-item
      (stesso pattern di Invoke-WouClearWindowsUpdateCacheAction, gia'
      validato): un file bloccato/in uso viene SALTATO, mai un errore che
      interrompe l'intera categoria. MAI un kill di processi.
      ClearWindowsUpdateCache delega interamente alla action ESISTENTE
      (Actions.ps1, invariata) - mai una reimplementazione qui.
    #>
    param([Parameter(Mandatory = $true)][string]$CategoryId)

    $startedAt = Get-Date

    if ($CategoryId -eq 'ClearWindowsUpdateCache') {
        return (Invoke-WouClearWindowsUpdateCacheAction)
    }

    if ($CategoryId -eq 'FlushDnsCache') {
        try {
            $proc = Invoke-WouNativeToolProcess -FilePath 'ipconfig.exe' -ArgumentList @('/flushdns')
            $completedAt = Get-Date
            $ok = ($proc.ExitCode -eq 0)
            return New-WouMaintenanceResult -ActionId $CategoryId -Status $(if ($ok) { 'Success' } else { 'Failed' }) `
                -StartedAt $startedAt -CompletedAt $completedAt -ExitCode $proc.ExitCode `
                -VerificationStatus 'NotApplicable' -OutputSummary $(if ($ok) { 'Cache DNS svuotata correttamente.' } else { 'ipconfig /flushdns non riuscito.' }) `
                -ErrorMessage $(if ($ok) { $null } else { $proc.Output.Trim() })
        } catch {
            return New-WouMaintenanceResult -ActionId $CategoryId -Status 'Failed' -StartedAt $startedAt -CompletedAt (Get-Date) `
                -VerificationStatus 'Unknown' -ErrorMessage $_.Exception.Message
        }
    }

    if ($CategoryId -eq 'CleanDismComponentStore' -or $CategoryId -eq 'CleanDismResetBase') {
        try {
            $dismArgs = @('/Online', '/Cleanup-Image', '/StartComponentCleanup')
            if ($CategoryId -eq 'CleanDismResetBase') { $dismArgs += '/ResetBase' }
            $proc = Invoke-WouNativeToolProcess -FilePath 'DISM.exe' -ArgumentList $dismArgs
            $completedAt = Get-Date
            $ok = ($proc.ExitCode -eq 0 -or $proc.ExitCode -eq 3010)
            $summary = if ($ok) {
                if ($CategoryId -eq 'CleanDismResetBase') { 'DISM StartComponentCleanup /ResetBase completato.' } else { 'DISM StartComponentCleanup completato.' }
            } else { "DISM terminato con ExitCode=$($proc.ExitCode)." }
            return New-WouMaintenanceResult -ActionId $CategoryId -Status $(if ($ok) { 'Success' } else { 'Failed' }) `
                -StartedAt $startedAt -CompletedAt $completedAt -ExitCode $proc.ExitCode -RebootRequired ($proc.ExitCode -eq 3010) `
                -VerificationStatus 'NotApplicable' -OutputSummary $summary `
                -ErrorMessage $(if ($ok) { $null } else { Get-WouToolOutputTail -Text (ConvertTo-WouCleanToolText -Text $proc.Output) })
        } catch {
            return New-WouMaintenanceResult -ActionId $CategoryId -Status 'Failed' -StartedAt $startedAt -CompletedAt (Get-Date) `
                -VerificationStatus 'Unknown' -ErrorMessage $_.Exception.Message
        }
    }

    if ($CategoryId -eq 'CleanDiskNative') {
        try {
            $vcRoot = 'HKLM:\SOFTWARE\Microsoft\Windows\CurrentVersion\Explorer\VolumeCaches'
            $safeKeys = @(
                'Update Cleanup', 'Windows Upgrade Log Files', 'Temporary Setup Files',
                'Old ChkDsk Files', 'Setup Log Files', 'Delivery Optimization Files',
                'Temporary Files', 'Windows Error Reporting Files', 'Previous Installations'
            )
            foreach ($sk in $safeKeys) {
                $p = Join-Path $vcRoot $sk
                if (Test-Path -LiteralPath $p) {
                    Set-ItemProperty -LiteralPath $p -Name 'StateFlags0099' -Value 2 -Type DWord -Force -ErrorAction SilentlyContinue
                }
            }
            $proc = Invoke-WouNativeToolProcess -FilePath 'cleanmgr.exe' -ArgumentList @('/sagerun:99')
            $completedAt = Get-Date
            $ok = ($proc.ExitCode -eq 0)
            return New-WouMaintenanceResult -ActionId $CategoryId -Status $(if ($ok) { 'Success' } else { 'Failed' }) `
                -StartedAt $startedAt -CompletedAt $completedAt -ExitCode $proc.ExitCode `
                -VerificationStatus 'NotApplicable' -OutputSummary $(if ($ok) { 'Pulizia Disco nativa Windows completata (cleanmgr /sagerun:99).' } else { "cleanmgr terminato con ExitCode=$($proc.ExitCode)." }) `
                -ErrorMessage $(if ($ok) { $null } else { $proc.Output.Trim() })
        } catch {
            return New-WouMaintenanceResult -ActionId $CategoryId -Status 'Failed' -StartedAt $startedAt -CompletedAt (Get-Date) `
                -VerificationStatus 'Unknown' -ErrorMessage $_.Exception.Message
        }
    }

    if ($CategoryId -eq 'OptimizeSystemVolume') {
        try {
            $sysDrive = if ($env:SystemDrive) { $env:SystemDrive.TrimEnd(':') } else { 'C' }
            $diskType = 'Unknown'
            try {
                $part = Get-Partition -DriveLetter $sysDrive -ErrorAction Stop
                $disk = Get-PhysicalDisk -ErrorAction Stop | Where-Object { $_.DeviceId -eq "$($part.DiskNumber)" } | Select-Object -First 1
                if ($disk) {
                    if ($disk.MediaType -eq 'SSD' -or $disk.BusType -eq 'NVMe') { $diskType = 'SSD' }
                    elseif ($disk.MediaType -eq 'HDD') { $diskType = 'HDD' }
                }
            } catch { }

            if ($diskType -eq 'HDD') {
                Optimize-Volume -DriveLetter $sysDrive -Defrag -ErrorAction Stop | Out-Null
                $summary = "Volume ${sysDrive}: (HDD rilevato) deframmentato tramite Optimize-Volume -Defrag."
            } else {
                Optimize-Volume -DriveLetter $sysDrive -ReTrim -ErrorAction Stop | Out-Null
                $summary = "Volume ${sysDrive}: ($diskType) ottimizzato tramite Optimize-Volume -ReTrim."
            }
            return New-WouMaintenanceResult -ActionId $CategoryId -Status 'Success' -StartedAt $startedAt -CompletedAt (Get-Date) `
                -ExitCode 0 -VerificationStatus 'NotApplicable' -OutputSummary $summary
        } catch {
            return New-WouMaintenanceResult -ActionId $CategoryId -Status 'Failed' -StartedAt $startedAt -CompletedAt (Get-Date) `
                -VerificationStatus 'Unknown' -ErrorMessage $_.Exception.Message
        }
    }

    if ($CategoryId -eq 'CleanBrowserCache' -and (Test-WouEdgeRunning)) {
        $completedAt = Get-Date
        return New-WouMaintenanceResult -ActionId $CategoryId -Status 'Skipped' -StartedAt $startedAt -CompletedAt $completedAt `
            -VerificationStatus 'NotApplicable' -OutputSummary 'Edge risulta aperto - pulizia saltata, mai una chiusura forzata del browser. Riprovare a Edge chiuso.'
    }

    if ($CategoryId -eq 'CleanRecycleBin') {
        try {
            Clear-RecycleBin -Force -ErrorAction Stop
            $completedAt = Get-Date
            return New-WouMaintenanceResult -ActionId $CategoryId -Status 'Success' -StartedAt $startedAt -CompletedAt $completedAt `
                -VerificationStatus 'NotApplicable' -OutputSummary 'Cestino svuotato.'
        } catch {
            $completedAt = Get-Date
            return New-WouMaintenanceResult -ActionId $CategoryId -Status 'Failed' -StartedAt $startedAt -CompletedAt $completedAt `
                -VerificationStatus 'Unknown' -ErrorMessage $_.Exception.Message
        }
    }

    $files = if ($CategoryId -eq 'CleanThumbnailCache') {
        @(Get-WouCleanThumbnailCacheFiles)
    } else {
        $paths = @(Get-WouCleanCategoryPaths -CategoryId $CategoryId)
        $collected = @()
        foreach ($p in $paths) {
            if ((-not [string]::IsNullOrWhiteSpace($p)) -and (Test-Path -LiteralPath $p)) {
                $collected += @(Get-ChildItem -LiteralPath $p -Recurse -Force -ErrorAction SilentlyContinue | Where-Object { -not $_.PSIsContainer })
            }
        }
        if ($CategoryId -eq 'CleanCrashDumps' -and -not [string]::IsNullOrWhiteSpace($env:SystemRoot)) {
            $memDump = Join-Path $env:SystemRoot 'MEMORY.DMP'
            if (Test-Path -LiteralPath $memDump) { $collected += @(Get-Item -LiteralPath $memDump -Force -ErrorAction SilentlyContinue) }
        }
        $collected
    }

    $freedBytes = 0L
    $cleanErrors = @()
    $deletedCount = 0
    foreach ($file in $files) {
        try {
            $size = $file.Length
            Remove-Item -LiteralPath $file.FullName -Force -ErrorAction Stop
            $freedBytes += [int64]$size
            $deletedCount++
        } catch {
            $cleanErrors += "$($file.Name): $($_.Exception.Message)"
        }
    }

    $completedAt = Get-Date
    $status = if ($cleanErrors.Count -eq 0) { 'Success' } elseif ($deletedCount -gt 0) { 'Partial' } else { 'Failed' }
    return New-WouMaintenanceResult -ActionId $CategoryId -Status $status -StartedAt $startedAt -CompletedAt $completedAt `
        -VerificationStatus 'NotApplicable' `
        -OutputSummary "Liberati $(Format-WouCleanBytes -Bytes $freedBytes) ($deletedCount file). $(if ($cleanErrors.Count -gt 0) { "$($cleanErrors.Count) file saltati (in uso o non accessibili)." })" `
        -ErrorMessage $(if ($cleanErrors.Count -gt 5) { ($cleanErrors[0..4] -join '; ') + "; e altri $($cleanErrors.Count - 5)..." } elseif ($cleanErrors.Count -gt 0) { $cleanErrors -join '; ' } else { $null })
}
