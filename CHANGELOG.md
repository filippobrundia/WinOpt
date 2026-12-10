# Changelog

Tutte le modifiche rilevanti a questo progetto sono documentate in questo
file, in ordine cronologico inverso (più recente in cima). Formato
ispirato a [Keep a Changelog](https://keepachangelog.com/it/1.0.0/).

## [3.4.0] - 2026-12-10 - Pulizia profili, Windows 11 26H2, Clean CLI, OneDrive Uninstall, Startup v2, ArtCraft Launcher

### Added

- **ScheduledTasksDomain** (`Domains\ScheduledTasksDomain.ps1`): nuovo dominio reversibile (`Disable/Enable-ScheduledTask`, mai cancellazione) per i 4 task di telemetria pesanti (`Microsoft Compatibility Appraiser` / `CompatTelRunner`, `CEIP\Consolidator`, `CEIP\UsbCeip`, `DiskDiagnosticDataCollector`), con riconoscimento IT/EN di task assente (`NotApplicable`).
- **Assets**: ripristinati `Assets\WinOpt.ico` e `Assets\WinOpt.png` nel pacchetto finale.
- **Ricerca solo locale + anti-nag Windows 11 22H2–26H2** (`Baseline01Domain.ps1`): aggiunte `DisableSearchBoxSuggestions = 1`, `ScoobeSystemSettingEnabled = 0` e `Start_AccountNotifications = 0`.
- **OneDrive a 3 stati** (`OneDriveDomain.ps1` + GUI): aggiunto il pulsante **DISINSTALLA** (`Invoke-WouOneDriveUninstall`) con chiusura pulita `/shutdown`, rimozione tramite `OneDriveSetup.exe /uninstall` (fallback `winget`), rimozione pin da Esplora File e policy `DisableFileSyncNGSC = 1` — senza mai toccare i file utente e sempre reinstallabile via `RIATTIVA`.
- **Pulizia profonda nativa Windows CLI** (`Maintenance\CleanActions.ps1`): aggiunte `CleanWingetCache`, `FlushDnsCache` (`ipconfig /flushdns`), `CleanDirectXShaderCache`, `CleanCrashDumps` (`Minidump`/`MEMORY.DMP`/`CrashDumps`), `CleanDismComponentStore` (`DISM /StartComponentCleanup`), `CleanDiskNative` (`cleanmgr /sagerun:99` su chiavi sicure), `OptimizeSystemVolume` (`-ReTrim` su SSD/NVMe, `-Defrag` solo su HDD) e `CleanDismResetBase` (`DISM /StartComponentCleanup /ResetBase`, solo Advanced con avviso).
- **Startup Optimizer v2** (`StartupOptimizerDomain.ps1` + dialog interattivo `Show-WouStartupOptimizerDialog`): estesa la lettura oltre le chiavi `Run` a **Cartella Esecuzione automatica** (`StartupFolder`) e **`StartupTask` MSIX/Store** di Windows 11, con attivazione/disattivazione selettiva per singola voce (sempre reversibile, driver e sicurezza protetti); corretto anche il parsing reale dei byte `StartupApproved` su Windows 11 (`0x02/0x04/0x06` = Enabled, `0x01/0x03/0x05/0x07` = Disabled).
- **Edge Core** (`Domains\EdgeCoreDomain.ps1`): aggiunte `NetworkPredictionOptions = 2` (`NetworkPredictionNever`, in tutti e 3 i profili) e `SleepingTabsTimeout = 300` (5 minuti, solo in `AGGRESSIVE` per PC/notebook con poca RAM; in `BALANCED`/`PERFORMANCE` resta il default nativo di 15 minuti).
- **ArtCraft Launcher** (`SoftwareManager.ps1`): aggiunto al catalogo Software (`Office`) con scaricamento on-demand dell'installer MSI ufficiale da `storytold/craft-launcher` (oppure da `Software\Local\` offline), installazione/rimozione MSI verificata e zero peso aggiuntivo nel pacchetto WinOpt.
- **Aggiorna app (`winget upgrade --all`)**: aggiunto pulsante dedicato nel dialog Software (`Invoke-WouSoftwareUpgradeAll`).

### Changed

- **Profili e Power Plan (`PowerPagefileStorageDomain.ps1`)**: su desktop, `BALANCED` e `AGGRESSIVE` usano ora lo schema `Balanced` (ottimale per CPU moderne e PC datati); `High/Ultimate Performance` resta riservato al solo profilo `PERFORMANCE`. Sui laptop tutti e 3 i profili mantengono `Balanced` e ibernazione intatta.
- **`HardwareDetect.ps1`**: corretta la raccomandazione inversa — macchine con poche risorse (`< 8 GB RAM` o `≤ 2 core`) ricevono consiglio `AGGRESSIVE`; desktop/laptop con buone risorse (inclusi PC datati con 16–32 GB RAM) ricevono consiglio `BALANCED`.
- **`ServicesDomain.ps1`**: `DPS` e `PcaSvc` non vengono più disabilitati in `BALANCED`/`PERFORMANCE` (restano disabilitati solo in `AGGRESSIVE`).
- **`Baseline01Domain.ps1`**: esteso `Copilot.RemoveAppUser = 1` a tutti e 3 i profili; corretto il commento di `DODownloadMode = 0`.
- **`FirefoxDomain.ps1`**: `Stop-WouFirefoxProcess` tenta ora una chiusura ordinata (`CloseMainWindow` + attesa max 3s) prima del fallback a `Stop-Process -Force`, riducendo la comparsa del banner nativo di reinstallazione.

### Removed

- **`Baseline01Domain.ps1`**: rimossi i tweak placebo/rischiosi `Multimedia.NetworkThrottlingIndex` e `Multimedia.SystemResponsiveness`, e le chiavi legacy obsolete `Search.AllowCortana`, `Search.DisableWebSearch`, `Search.ConnectedSearchUseWeb`, `Search.BingSearchEnabled`.
- **`WindowsUIUXDomain.ps1`**: rimosse 4 chiavi datate/rischiose (`UIUX.BackgroundApps.Disable`, `UIUX.FontSmoothing.Gamma`, `UIUX.Menu.ShowDelay`, `UIUX.Shutdown.WaitToKillAppTimeout`).

## [3.3.0] - 2026-09-19 - Prima pubblicazione pubblica

### Added

- **Optimize**: profili PERFORMANCE / BALANCED / AGGRESSIVE, con
  anteprima e conferma esplicita prima di ogni cambio.
- **HardwareDetect**: rilevamento CPU/RAM/storage per suggerire il
  profilo più adatto.
- **Controllo PC**: Quick Check / Full Audit, diagnostica in sola
  lettura a due livelli di profondità.
- **Diagnostica avanzata**: test memoria RAM (mdsched.exe nativo),
  esportazione report diagnostico HTML+JSON.
- **Manutenzione**: azioni di riparazione (SFC/DISM/CHKDSK) proposte
  solo quando necessarie o su richiesta esplicita, Deep Verify, Clean.
- **AppX Debloat**: rimozione di app opzionali preinstallate, mai
  reinstallazione automatica.
- **Startup Optimizer**: disattivazione (mai cancellazione) delle voci
  di avvio automatico chiaramente ridondanti.
- **Software Manager**: catalogo installazione/rimozione via winget,
  con rilevamento dello stato reale.
- **Browser**: Microsoft Edge (Apply/Revert/Status, incluso
  uBlock Origin Lite force-install) e Firefox Smart Tuned
  (Apply/Revert/Status/Verify, installazione automatica se assente).
- **Windows UIUX**: interfaccia alleggerita e reversibile
  (Apply/Revert), Start = More pins.
- **OneDrive**: attivazione/disattivazione sincronizzazione, verificata
  dopo ogni azione.
- **History**: cronologia strutturata delle operazioni eseguite, con
  rollback dove esiste una procedura affidabile.
- Tema Light/Dark automatico, coerente con il tema di Windows.
- GUI (WPF) con fallback automatico alla modalità CLI; stesso backend
  condiviso da entrambe.

### Notes

- Nessun installer richiesto: pacchetto **portable-first**, estrai e
  avvia `WinOpt.cmd`.
- Alcune operazioni richiedono privilegi di amministratore (segnalato
  quando necessario).
- Suite di test inclusa in `Tests\` (unitari, integrazione, Sandbox,
  LIVE) - vedi il [README](README.md#requisiti) per i dettagli su quali
  vengono eseguiti automaticamente in CI e quali richiedono un ambiente
  Windows reale.
