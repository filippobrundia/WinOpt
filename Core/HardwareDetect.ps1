#Requires -Version 5.1
<#
  WinOpt Unificata - Core\HardwareDetect.ps1
  TASK 20 - Modulo di osservazione hardware, punto architetturale
  esplicitamente aperto fin dal TASK 11.

  PRINCIPIO CONGELATO (dichiarato esplicitamente dal TASK 20):
    HardwareDetect osserva.
    Il profilo decide.
    Il modulo esegue.
    Verify controlla.

  Questo file produce SOLO fatti e raccomandazioni/guardrail - non decide,
  non esegue, non modifica nulla sul sistema. E' puramente read-only,
  esattamente come Diagnostics (TASK 18), di cui riusa lo stile ma non il
  codice (self-contained, nessuna dipendenza incrociata).


  ═══════════════════════════════════════════════════════════════════════
  SYSMAIN IN AGGRESSIVE - LA DOMANDA APERTA DAL TASK 11, RISPOSTA QUI
  ═══════════════════════════════════════════════════════════════════════

  Get-WouSysMainAggressiveGuidance sotto fornisce ora il FATTO/la GUIDA
  che mancava: "tutti i dischi rilevati sono SSD/NVMe con certezza?" - se
  si', SysMain puo' essere disattivato in sicurezza in AGGRESSIVE; se c'e'
  anche un solo HDD o il tipo non e' determinabile con certezza, NON deve
  mai essere disattivato alla cieca.

  DELIBERATAMENTE NON MODIFICO Domains\ServicesDomain.ps1 (TASK 11, gia'
  validato su Windows reale) per consumare automaticamente questa guida -
  farlo significherebbe riaprire un dominio gia' chiuso e validato, vietato
  esplicitamente dal TASK 20 ("non riaprire TASK 1-19" / "non modificare
  domini gia' validati salvo bug concreto"). SysMain in ServicesDomain.ps1
  resta Unmanaged in AGGRESSIVE esattamente come deciso nel TASK 11 - il
  fatto che HardwareDetect ora esista non lo altera automaticamente,
  coerente col principio stesso: "HardwareDetect osserva, IL PROFILO (nel
  senso del modulo che lo applica) decide" - oggi ServicesDomain.ps1 non
  consulta questa guida, quindi la sua decisione resta quella gia' presa.
  Questa guida e' pensata per essere mostrata nella UI Optimize (§5/§6 del
  TASK 20, "Warnings/guardrails") e per un futuro TASK che, se voluto,
  cablera' esplicitamente questa lettura dentro il dominio - una scelta
  degna di un TASK dedicato con la sua stessa validazione Windows reale,
  non di un'aggiunta silenziosa qui. AGGRESSIVE resta "realmente
  aggressivo": nessun'altra caratteristica del profilo viene attenuata,
  solo questo UNO specifico servizio resta cauto quando l'evidenza e'
  incerta - esattamente il principio "No False Positives" gia' applicato
  in tutto il progetto (TASK 11, TASK 18).
#>

Set-StrictMode -Version Latest


function Test-WouIsLaptopMachine {
    <# Stessa tecnica gia' validata (TASK 14/18) - reimplementata qui
       self-contained, HardwareDetect non dipende da altri moduli. #>
    try {
        $bat = Get-CimInstance -ClassName Win32_Battery -ErrorAction SilentlyContinue
        if ($bat) { return $true }
        $chassis = Get-CimInstance -ClassName Win32_SystemEnclosure -ErrorAction SilentlyContinue
        $laptopTypes = @(8, 9, 10, 11, 14, 30, 31, 32)
        if ($chassis -and ($chassis.ChassisTypes | Where-Object { $_ -in $laptopTypes })) { return $true }
        return $false
    } catch {
        return $false
    }
}


function Get-WouHardwareFacts {
    <#
      Osservazione pura - ogni sotto-blocco e' isolato dai fallimenti
      degli altri (stesso principio di Diagnostics, TASK 18): un CIM
      provider assente non deve mai far fallire l'intera rilevazione.
    #>
    $facts = [PSCustomObject]@{
        CpuName               = $null
        CpuCores              = $null
        CpuLogicalProcessors  = $null
        TotalRamBytes         = $null
        IsLaptop              = $false
        BatteryPresent        = $false
        Disks                 = @()
        AllDisksAreSsdOrNvme  = $false
        AnyHddPresent         = $false
        DiskTypeCertain       = $false
        GpuNames              = @()
        WindowsBuild          = $null
        WindowsVersion        = $null
        WindowsCaption        = $null
    }

    try {
        $cpu = Get-CimInstance -ClassName Win32_Processor -ErrorAction Stop | Select-Object -First 1
        $facts.CpuName = $cpu.Name
        $facts.CpuCores = $cpu.NumberOfCores
        $facts.CpuLogicalProcessors = $cpu.NumberOfLogicalProcessors
    } catch { }

    try {
        $os = Get-CimInstance -ClassName Win32_OperatingSystem -ErrorAction Stop
        $facts.TotalRamBytes = [int64]$os.TotalVisibleMemorySize * 1KB
        $facts.WindowsBuild = $os.BuildNumber
        $facts.WindowsVersion = $os.Version
        $facts.WindowsCaption = $os.Caption
    } catch { }

    $facts.IsLaptop = Test-WouIsLaptopMachine
    $facts.BatteryPresent = $facts.IsLaptop

    try {
        $disks = Get-PhysicalDisk -ErrorAction Stop
        $diskList = @()
        $allDetermined = $true
        $anyHdd = $false
        $allSsdOrNvme = $true
        foreach ($d in $disks) {
            $mediaType = if ($d.PSObject.Properties.Name -contains 'MediaType') { [string]$d.MediaType } else { 'Unknown' }
            $busType = [string]$d.BusType
            $isSsdOrNvme = ($mediaType -eq 'SSD') -or ($busType -eq 'NVMe')
            $isHdd = ($mediaType -eq 'HDD')
            if ($mediaType -eq 'Unknown' -or [string]::IsNullOrWhiteSpace($mediaType)) { $allDetermined = $false }
            if ($isHdd) { $anyHdd = $true; $allSsdOrNvme = $false }
            if (-not $isSsdOrNvme -and -not $isHdd) { $allSsdOrNvme = $false }   # tipo non chiaramente SSD ne' HDD -> prudente, non conta come "tutto SSD"
            $diskList += [PSCustomObject]@{ FriendlyName = $d.FriendlyName; MediaType = $mediaType; BusType = $busType }
        }
        $facts.Disks = $diskList
        $facts.AnyHddPresent = $anyHdd
        $facts.DiskTypeCertain = $allDetermined -and ($diskList.Count -gt 0)
        $facts.AllDisksAreSsdOrNvme = $facts.DiskTypeCertain -and $allSsdOrNvme -and (-not $anyHdd)
    } catch { }

    try {
        $gpus = Get-CimInstance -ClassName Win32_VideoController -ErrorAction Stop
        $facts.GpuNames = @($gpus | ForEach-Object { $_.Name } | Where-Object { $_ })
    } catch { }

    return $facts
}


function Get-WouRecommendedProfile {
    <#
      Suggerimento, MAI un blocco: l'utente puo' sempre scegliere
      esplicitamente un profilo diverso (§5 del TASK 20, "non bloccare una
      scelta esplicita dell'utente"). Euristica volutamente semplice e
      dichiarata come tale - non una scienza esatta.
    #>
    param([Parameter(Mandatory = $true)]$Facts)

    $warnings = @()
    $recommended = 'BALANCED'   # default prudente quando i fatti sono incerti

    # TASK 3.4.0: logica corretta per PC datati e moderni.
    # AGGRESSIVE (profilo stretto: animazioni/trasparenze OFF, WSearch OFF,
    # servizi extra OFF) e' pensato per macchine con poche risorse (<=8GB RAM
    # o CPU <=2 core), NON per desktop potenti. Su macchine con buone risorse
    # (>=16GB RAM o >=4 core + >=8GB RAM) si consiglia BALANCED; su desktop
    # potenti si segnala PERFORMANCE come opzione dedicata.
    $lowRam = ($null -ne $Facts.TotalRamBytes -and $Facts.TotalRamBytes -lt 8GB)
    $lowCpu = ($null -ne $Facts.CpuCores -and $Facts.CpuCores -le 2)

    if ($lowRam -or ($lowCpu -and ($null -eq $Facts.TotalRamBytes -or $Facts.TotalRamBytes -lt 16GB))) {
        $recommended = 'AGGRESSIVE'
        $warnings += 'Risorse ridotte rilevate (RAM inferiore a 8GB o CPU <=2 core): consigliato AGGRESSIVE per alleggerire UI e servizi in background (Power Plan resta Balanced sui laptop).'
    } elseif ($Facts.IsLaptop) {
        $recommended = 'BALANCED'
        $warnings += 'Macchina rilevata come laptop: consigliato BALANCED (su notebook con poche risorse puoi usare AGGRESSIVE mantenendo Power Plan Balanced e ibernazione intatta).'
    } elseif ($Facts.CpuCores -ge 8 -and $Facts.TotalRamBytes -ge 16GB -and $Facts.AllDisksAreSsdOrNvme) {
        $recommended = 'BALANCED'
        $warnings += 'Desktop con buone risorse rilevato: consigliato BALANCED per uso quotidiano, oppure PERFORMANCE se desideri massima reattivita'' GPU/energia (HAGS + High Performance).'
    } else {
        $recommended = 'BALANCED'
    }

    if ($Facts.AnyHddPresent) {
        $warnings += 'Almeno un disco HDD rilevato: alcune ottimizzazioni SSD-specifiche (es. SysMain in AGGRESSIVE) restano prudentemente non gestite su questa macchina.'
    }
    if (-not $Facts.DiskTypeCertain) {
        $warnings += 'Il tipo di almeno un disco non e'' determinabile con certezza - alcune ottimizzazioni storage-specifiche restano prudentemente non gestite.'
    }

    return [PSCustomObject]@{ RecommendedProfile = $recommended; Warnings = @($warnings) }
}


function Get-WouSysMainAggressiveGuidance {
    <# Vedi motivazione completa in testa al file - fornisce il FATTO/la
       GUIDA per la domanda aperta dal TASK 11, senza applicarla da sola. #>
    param([Parameter(Mandatory = $true)]$Facts)

    if ($Facts.DiskTypeCertain -and $Facts.AllDisksAreSsdOrNvme) {
        return [PSCustomObject]@{
            CanDisableSysMain = $true
            Reason = 'Tutti i dischi rilevati sono SSD/NVMe, determinato con certezza - SysMain puo'' essere disattivato in sicurezza in AGGRESSIVE.'
        }
    }
    $reason = if (-not $Facts.DiskTypeCertain) {
        'Il tipo di almeno un disco non e'' determinabile con certezza.'
    } elseif ($Facts.AnyHddPresent) {
        'Almeno un disco HDD e'' presente.'
    } else {
        'Configurazione disco non chiaramente tutta SSD/NVMe.'
    }
    return [PSCustomObject]@{
        CanDisableSysMain = $false
        Reason = "$reason SysMain resta Unmanaged in AGGRESSIVE - mai disattivato alla cieca."
    }
}


function Get-WouHardwareDetectReport {
    <# Punto di ingresso unico - fatti + raccomandazioni/guardrail in un
       solo oggetto, pensato per essere consumato dalla UI Optimize. #>
    $facts = Get-WouHardwareFacts
    $profileGuidance = Get-WouRecommendedProfile -Facts $facts
    $sysMainGuidance = Get-WouSysMainAggressiveGuidance -Facts $facts

    return [PSCustomObject]@{
        Facts             = $facts
        RecommendedProfile = $profileGuidance.RecommendedProfile
        Warnings          = $profileGuidance.Warnings
        SysMainGuidance   = $sysMainGuidance
    }
}
