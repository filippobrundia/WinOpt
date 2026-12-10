#Requires -Version 5.1
<#
  WinOpt Unificata - Core\ProfileDomainRegistry.ps1
  TASK 20 - Registro dei 6 domini a 3 profili (PERFORMANCE/BALANCED/
  AGGRESSIVE), usato dal launcher (WinOpt.ps1) per orchestrare
  Invoke-WouProfileTransition su TUTTI i domini in un colpo solo.

  QUESTO FILE E' UN ADAPTER SOPRA I DOMINI ESISTENTI (TASK 10-15), MAI UNA
  MODIFICA AD ESSI - coerente con "non riaprire TASK 1-19" (TASK 20 §24).
  Ogni riga sotto usa SOLO le funzioni pubbliche gia' validate su Windows
  reale in ciascun TASK, con le firme verificate leggendo il codice
  sorgente reale (non a memoria) prima di scrivere questo file.

  I domini UIUX (WindowsUIUXDomain/EdgeUIUXDomain, TASK 16) NON fanno
  parte di questo registro - hanno una semantica APPLY/REVERT a se',
  orchestrata direttamente dalle loro stesse funzioni
  (Invoke-WouWindowsUIUXApply/Revert, Invoke-WouEdgeUIUXApply/Revert),
  mai attraverso una transizione a 3 profili.
#>

Set-StrictMode -Version Latest

. (Join-Path $PSScriptRoot '..\Domains\Baseline01Domain.ps1')
. (Join-Path $PSScriptRoot '..\Domains\ServicesDomain.ps1')
. (Join-Path $PSScriptRoot '..\Domains\WindowsUpdateDomain.ps1')
. (Join-Path $PSScriptRoot '..\Domains\SecurityDomain.ps1')
. (Join-Path $PSScriptRoot '..\Domains\PowerPagefileStorageDomain.ps1')
. (Join-Path $PSScriptRoot '..\Domains\EdgeCoreDomain.ps1')
. (Join-Path $PSScriptRoot '..\Domains\ScheduledTasksDomain.ps1')
. (Join-Path $PSScriptRoot 'HardwareDetect.ps1')


function Get-WouSysMainCanDisableFlag {
    <#
      TASK 20J - UNICO punto in cui HardwareDetect.ps1 viene consultato
      per decidere se SysMain e' gestibile in AGGRESSIVE - "HardwareDetect
      osserva, il profilo decide": questa funzione si limita a leggere il
      fatto gia' calcolato da Get-WouHardwareDetectReport
      (SysMainGuidance.CanDisableSysMain, TASK 20) e restituirlo cosi'
      com'e' - nessuna nuova logica di decisione qui, nessuna chiamata
      hardware sparsa altrove nel progetto. Se HardwareDetect stesso non
      riesce a determinare con certezza (qualunque motivo), il suo stesso
      principio "No False Positives" gia' garantisce CanDisableSysMain=
      $false di default - questa funzione eredita quella prudenza senza
      doverla reimplementare.

      Chiamata da Get-WouProfileDomainRegistry (sotto), quindi da
      Get-WouProfileDomainSpecs - l'UNICO percorso che sia WinOpt.ps1
      (CLI) sia UI\WinOpt.Gui.ps1 (GUI) usano per Optimize: CLI e GUI
      ottengono quindi automaticamente lo stesso comportamento, senza
      alcuna dipendenza nascosta dalla GUI e senza bisogno di modificare
      ne' WinOpt.ps1 ne' UI\WinOpt.Gui.ps1 per questo fix.
    #>
    try {
        $report = Get-WouHardwareDetectReport
        return [bool]$report.SysMainGuidance.CanDisableSysMain
    } catch {
        return $false   # mai un'eccezione qui - prudente per costruzione, coerente con HardwareDetect stesso
    }
}


function Get-WouProfileDomainRegistry {
    <# Un elemento per dominio: DomainName (Core), DisplayName (UI),
       GetAccessors/GetSchema/GetPropertyNames (scriptblock, valutati al
       momento dell'uso - MAI un valore cache-abile, ogni dominio legge
       lo stato reale ad ogni chiamata, coerente col resto del progetto). #>
    return @(
        [PSCustomObject]@{
            DomainName = $Script:WOU_BASELINE01_DOMAIN_NAME; DisplayName = 'Baseline Windows (privacy/telemetria/performance)'
            GetAccessors = { New-WouRegistryDomainAccessors -Manifest (Get-WouBaseline01Manifest) }
            GetSchema = { Get-WouBaseline01DesiredStateSchema }
            GetPropertyNames = { @((Get-WouBaseline01Manifest) | Select-Object -ExpandProperty Name) }
        }
        [PSCustomObject]@{
            DomainName = $Script:WOU_SERVICES_DOMAIN_NAME; DisplayName = 'Servizi Windows'
            GetAccessors = { New-WouServiceDomainAccessors -ServiceNames (Get-WouServicesServiceNames) }
            GetSchema = { Get-WouServicesDesiredStateSchema -SysMainCanDisableInAggressive (Get-WouSysMainCanDisableFlag) }
            GetPropertyNames = { Get-WouServicesPropertyNames }
            # TASK 20I: unico dominio con un RowOrderer - riordina
            # StartType/Status di uno stesso servizio quando la
            # transizione lo richiede (bug reale trovato su Windows:
            # Windows non puo' avviare un servizio il cui StartType e'
            # ancora Disabled). Vedi Sort-WouServicesPlanRows in
            # ServicesDomain.ps1 per la motivazione e la semantica
            # completa - Core (ProfileTransitionOrchestrator.ps1) applica
            # questo hook in modo del tutto agnostico, senza sapere cosa
            # faccia o perche' esista.
            RowOrderer = { param($Plan) Sort-WouServicesPlanRows -PlanRows $Plan }
        }
        [PSCustomObject]@{
            DomainName = $Script:WOU_WINDOWSUPDATE_DOMAIN_NAME; DisplayName = 'Windows Update'
            GetAccessors = { New-WouWindowsUpdateDomainAccessors }
            GetSchema = { Get-WouWindowsUpdateDesiredStateSchema }
            GetPropertyNames = { @((Get-WouWindowsUpdateManifest) | Select-Object -ExpandProperty Name) }
        }
        [PSCustomObject]@{
            DomainName = $Script:WOU_SECURITY_DOMAIN_NAME; DisplayName = 'Sicurezza / Defender'
            GetAccessors = { New-WouSecurityDomainAccessors }
            GetSchema = { Get-WouSecurityDesiredStateSchema }
            GetPropertyNames = { Get-WouSecurityPropertyNames }
        }
        [PSCustomObject]@{
            DomainName = $Script:WOU_PPS_DOMAIN_NAME; DisplayName = 'Power / Pagefile / Storage'
            GetAccessors = { New-WouPowerPagefileStorageDomainAccessors }
            GetSchema = { Get-WouPowerPagefileStorageDesiredStateSchema }
            GetPropertyNames = { Get-WouPowerPagefileStoragePropertyNames }
        }
        [PSCustomObject]@{
            DomainName = $Script:WOU_EDGE_DOMAIN_NAME; DisplayName = 'Microsoft Edge (Core)'
            GetAccessors = { New-WouEdgeCoreDomainAccessors }
            GetSchema = { Get-WouEdgeCoreDesiredStateSchema }
            GetPropertyNames = { Get-WouEdgeCorePropertyNames }
        }
        [PSCustomObject]@{
            DomainName = $Script:WOU_SCHEDTASKS_DOMAIN_NAME; DisplayName = 'Task Pianificati Telemetria'
            GetAccessors = { New-WouScheduledTasksDomainAccessors }
            GetSchema = { Get-WouScheduledTasksDesiredStateSchema }
            GetPropertyNames = { Get-WouScheduledTasksPropertyNames }
        }
    )
}


function Get-WouProfileDomainSpecs {
    <# Costruisce i DomainSpecs {Domain;Schema;Reader;Writer;RowOrderer}
       attesi da ProfileTransitionOrchestrator.ps1 (TASK 7-8, esteso TASK
       20I) - verificato leggendo il codice sorgente reale: Reader =
       StructuredReader. RowOrderer e' opzionale ($null per tutti i
       domini tranne Services) - un DomainSpec senza RowOrderer non
       altera in alcun modo il comportamento dell'orchestratore. #>
    $specs = @()
    foreach ($entry in (Get-WouProfileDomainRegistry)) {
        $accessors = & $entry.GetAccessors
        $schema = & $entry.GetSchema
        $rowOrderer = if ($entry.PSObject.Properties.Name -contains 'RowOrderer') { $entry.RowOrderer } else { $null }
        $specs += [PSCustomObject]@{
            Domain = $entry.DomainName
            Schema = $schema
            Reader = $accessors.StructuredReader
            Writer = $accessors.Writer
            RowOrderer = $rowOrderer
        }
    }
    return @($specs)
}


function Invoke-WouEnsureAllProfileDomainsAdopted {
    <# Adotta OGNI dominio a 3 profili se non gia' adottato -
       idempotente per costruzione (I1, TASK 2): non ricattura se gia'
       valida. Deve essere chiamata prima del PRIMO Invoke-WouProfileTransition
       (il preflight blocca altrimenti con ADOPTION_SNAPSHOT_INVALID_FOR_DOMAIN). #>
    param([Parameter(Mandatory = $true)][string]$StatePath, [Parameter(Mandatory = $true)][string]$AdoptionRoot)

    $results = @()
    foreach ($entry in (Get-WouProfileDomainRegistry)) {
        $accessors = & $entry.GetAccessors
        $propertyNames = & $entry.GetPropertyNames
        $domainDef = [PSCustomObject]@{
            Name          = $entry.DomainName
            Properties    = $propertyNames
            CaptureReader = $accessors.CaptureReader
        }
        $adoption = Invoke-WouDomainAdoption -StatePath $StatePath -AdoptionRoot $AdoptionRoot -DomainDefinition $domainDef
        $results += [PSCustomObject]@{ Domain = $entry.DomainName; DisplayName = $entry.DisplayName; Result = $adoption.Result; Reason = $adoption.Reason }
    }
    return @($results)
}
