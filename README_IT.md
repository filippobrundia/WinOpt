# WinOpt

**Versione:** 3.4.0

Suite di ottimizzazione per Windows 11, unificata da due suite precedenti
(RyzenBuild v20.15 e General 2.5.8). Gestisce profili di sistema, UIUX,
browser, software, diagnostica e manutenzione tramite un motore
dichiarativo (Managed/Unmanaged, adozione dello stato originale, verifica
dopo ogni scrittura) condiviso da CLI e GUI.

## Requisiti

- Windows 11 (target principale)
- Windows PowerShell 5.1 (supportato; nessuna dipendenza da PowerShell 7)
- Nessun installer necessario — **portable-first**: estrai e avvia
- Alcune operazioni richiedono **privilegi di amministratore** (verrà
  segnalato quando serve)

## Come avviarla

Scarica `WinOpt_3.4.0.zip` dalla sezione [Releases](https://github.com/filippobrundia/WinOpt/releases), estrai la cartella e avvia:

```
WinOpt.cmd
```

Prova ad avviare la GUI (WPF); se non riesce (assembly WPF assenti,
sessione non interattiva), passa automaticamente alla modalità CLI.
Per forzare la modalità CLI:

```
WinOpt.cmd -cli
```

GUI e CLI usano **esattamente lo stesso backend** — nessuna differenza di
comportamento tra le due modalità.

## Profili: PERFORMANCE / BALANCED / AGGRESSIVE

Tre profili di ottimizzazione, dal più conservativo al più aggressivo.
Prima di ogni cambio profilo viene mostrata un'anteprima (incluso il
suggerimento di HardwareDetect, basato su CPU/RAM/tipo di storage) e
richiesta una conferma esplicita. Dopo l'applicazione viene mostrato
l'esito dettagliato di ogni proprietà modificata, incluse eventuali righe
non riuscite con causa reale.

## UIUX (Windows / Edge)

Due preset APPLY/REVERT indipendenti per l'aspetto di Windows e di Edge.
Se Edge risulta aperto, viene mostrato un avviso e richiesta conferma
prima di procedere — **Edge non viene mai chiuso automaticamente**.

## Edge — privacy/performance e uBlock Origin Lite

Applicati automaticamente con Optimize (parte del profilo, non un
pulsante separato): riduzione di prompt/contenuti promozionali,
telemetria minima, e **uBlock Origin Lite force-installato** (ID
ufficiale confermato dal repository GitHub `uBlockOrigin/uBOL-home`).
Aggiunto in un indice libero di `ExtensionInstallForcelist`, senza mai
toccare altre estensioni forzate già presenti (da policy aziendali o
altri strumenti) — REVERT rimuove esclusivamente la voce aggiunta da
WinOpt.

## Firefox Smart Tuned

Un dominio dedicato, parallelo a Edge: Status/Apply/Revert/Verify, con
privacy equilibrata, riduzione telemetria e contenuti sponsorizzati,
Tracking Protection, Global Privacy Control, PDF.js nativo, funzioni AI
disponibili, sidebar moderna. Se Firefox non è installato, **Apply lo
installa automaticamente** tramite il modulo Software (un solo gesto),
poi applica la configurazione. Backup/restore dei file coinvolti prima di
ogni Apply, ripristinati esattamente da Revert (incluso eliminare un file
che non esisteva prima).

**Dopo una fresh install**, Firefox scrive la configurazione in un
profilo utente che viene creato solo al primo avvio del browser — se
Apply viene eseguito prima che il profilo esista, restituisce un
messaggio esplicito che lo spiega, invece di un errore tecnico. La
sequenza consigliata:
1. installare Firefox/Edge;
2. avviare il browser almeno una volta;
3. chiuderlo;
4. eseguire Apply WinOpt;
5. se necessario, rilanciare Apply per verifica/idempotenza.

## Software

Catalogo di programmi comuni con rilevamento dello stato installato
(winget), più il pulsante **Aggiorna app** (`winget upgrade --all`) e
**ArtCraft Launcher** (scaricato on-demand dalla release MSI ufficiale su
GitHub `storytold/craft-launcher`, oppure letto offline da `Software\Local\`
se presente, così lo ZIP di WinOpt resta leggero e dal Launcher scegli solo
le app ArtCraft che ti servono). Le installazioni e le rimozioni avvengono
solo dopo conferma esplicita, elencando i pacchetti coinvolti. Un'app già
installata è selezionabile per la rimozione solo se WinOpt sa gestirla in
modo affidabile — non viene mai tentata una rimozione "per tentativi". Il
Dev Stack (funzionalità opzionali di Windows) può essere installato ma non
rimosso dalla GUI in questa versione.

**Microsoft PC Manager non è più nel catalogo** (dalla 3.1.5): la
sorgente Microsoft Store restituisce un errore di certificato
(`0x8a15005e`) su alcune installazioni Windows — riprodotto anche fuori
da WinOpt e dopo il login allo Store, quindi non risolvibile lato
WinOpt. Chi lo desidera può installarlo manualmente dal Microsoft Store
(cercando "PC Manager") o via `winget install -e --id 9PM860492SZD`.

## HardwareDetect

Rilevamento di CPU, RAM e tipo di storage, usato per suggerire il profilo
di ottimizzazione più adatto prima di ogni cambio profilo.

## Quick Check / Full Audit

Diagnostica in sola lettura, a due livelli di profondità. Non modifica
mai il sistema.

## Maintenance

Azioni di riparazione (SFC, DISM, CHKDSK, ecc.) proposte solo quando
realmente necessarie in base alla diagnostica, o richiedibili manualmente
in modalità Advanced. **Nessuna riparazione viene eseguita
automaticamente** — ogni azione richiede conferma esplicita, e nessuna
azione pesante (CHKDSK offline, ecc.) viene programmata senza una
conferma separata.

## Deep Verify

Verifica approfondita e mirata (oltre a Quick Check/Full Audit), anch'essa
in sola lettura salvo conferma esplicita per le eventuali azioni di
riparazione consigliate.

## Clean

Pulizia di file temporanei, cache (`Temp`, `WinGet`, `Delivery Optimization`,
`WER`, miniature, `DirectX Shader Cache`, crash dump, `Windows Update`,
cache Edge) e pulizia profonda nativa da riga di comando (`ipconfig /flushdns`,
`DISM /StartComponentCleanup`, `cleanmgr /sagerun`, `Optimize-Volume`
hardware-aware `-ReTrim`/`-Defrag`, più `/ResetBase` e `Prefetch` solo in
Advanced), sempre con anteprima prima di ogni conferma.

## OneDrive

Tre scelte esplicite: **RIATTIVA**, **DISATTIVA** (reversibile su policy,
servizi e task) e **DISINSTALLA** (arresto pulito `/shutdown`, rimozione
nativa tramite `OneDriveSetup.exe /uninstall` senza toccare alcun file
utente, pulizia barra Esplora File e policy di blocco). Se l'utente preme
RIATTIVA e OneDrive non risulta installato, WinOpt lo segnala e propone la
reinstallazione — solo con conferma esplicita, mai automaticamente durante
Optimize.

## AppX Debloat

Rimozione (mai reinstallazione automatica) di app opzionali/non essenziali
preinstallate con Windows (Xbox app, Copilot, Office Hub, Clipchamp, Bing
apps, LinkedIn, WhatsApp e altre — mai Store, Edge, WebView2, Defender,
Windows Update, App Installer o componenti strutturali di Windows). Se
un'app è già assente, nessuna azione. Nessun rollback generico promesso
per la rimozione software.

## Startup Optimizer

Dialog interattivo che legge le voci di avvio da chiavi `Run`, cartella
`Esecuzione automatica` e `StartupTask` MSIX/Store di Windows 11. Permette
di disattivare/riattivare (mai cancellare) singole voci oppure i candidati
consigliati — sempre reversibile. Sicurezza, driver e componenti Windows
restano protetti e non modificabili.

## Diagnostica avanzata

**Test memoria RAM**: richiama lo strumento nativo di Windows
(mdsched.exe), nessun motore proprietario.

**Esporta report diagnostico**: genera un report HTML leggibile e un JSON
tecnico da Full Audit, salvati in `Documenti\WinOpt\Report`. Il MAC
address degli adattatori di rete è redatto per default.

## History

Cronologia strutturata delle operazioni eseguite, robusta anche in
presenza di voci storiche in formati precedenti. Il rollback è disponibile
solo dove esiste davvero una procedura affidabile (es. tornare al profilo
precedente, o usare REVERT per UIUX) — non è promesso per azioni non
reversibili per natura, come l'installazione o la rimozione di software.

## Note importanti

- **Nessun riavvio automatico** in nessuna circostanza — se un'operazione
  lo richiede, viene sempre chiesto esplicitamente all'utente.
- **Nessuna riparazione pesante automatica** — SFC/DISM/CHKDSK vengono
  solo proposti o eseguiti manualmente su richiesta esplicita.
- Le azioni "Advanced"/manuali (accessibili senza che la diagnostica le
  richieda) vanno usate consapevolmente.

## Limiti noti di questa release

Scelte deliberate per questa versione, non bug:

- **Tema Light/Dark automatico**: WinOpt segue automaticamente il tema
  di Windows (registro `AppsUseLightTheme`), senza toggle manuale in
  questa versione. Applicato sia alla Home sia a tutti i dialog
  secondari (Software/Maintenance/OneDrive/Clean/Cronologia) tramite
  stili condivisi impliciti — nessun controllo (pulsante, testo, area
  di output) resta sui colori di default di Windows.
- **"Cosa ho fatto"** mostra SOLO il risultato dell'ultima azione
  eseguita (mai una cronologia) — qualunque azione, incluse quelle
  read-only come Firefox STATUS/Quick Check/Full Audit, aggiorna questa
  area. Tre accessi distinti sotto: "Mostra dettagli" (log tecnico
  dell'ultima azione, collassato di default), "Cronologia" (operazioni
  precedenti — apre lo stesso dialog del pulsante "History" nella card
  dedicata), "Apri log" (il file di log tecnico della sessione corrente,
  con l'app predefinita di Windows).
- Il refresh automatico della lista Software dopo install/uninstall,
  confermato funzionante su Windows reale (T39/T40/T41).
- Alcuni pacchetti Winget sono installati "per il solo utente corrente" —
  se WinOpt gira come amministratore, la rimozione viene tentata
  automaticamente nel contesto utente non elevato (tramite due tecniche
  in cascata: Shell.Application, poi uno Scheduled Task temporaneo con
  privilegi limitati se la prima non produce un risultato verificabile);
  se nessuna delle due riesce (nessuna sessione interattiva disponibile),
  l'esito è esplicito ("Richiede contesto utente") e va ripetuto avviando
  WinOpt senza privilegi elevati.
- Microsoft PC Manager non è rimovibile dalla GUI in questa versione
  (detection ora multi-source: AppX/MSIX prioritaria, winget come
  fallback).
- Il CLI non espone ancora Firefox né Software Uninstall (solo la GUI) —
  rimandato a una versione futura.
- **Elevazione UAC granulare non implementata**: quando un'operazione
  richiede privilegi di amministratore, va avviata una sessione elevata —
  non esiste ancora un'elevazione selettiva per singola azione.
- **Teams consumer — mitigazione parziale**: non esiste una policy
  scrivibile con permessi admin ordinari che impedisca realmente
  l'auto-installazione (la chiave che lo farebbe è protetta da ACL
  TrustedInstaller). WinOpt nasconde l'icona Chat in taskbar
  (`Windows Chat\ChatIcon`), ma non blocca del tutto la reinstallazione —
  la rimozione fisica dell'AppX resta gestita da AppX Debloat.
- **Start "VisiblePlaces" non implementato**: le icone accanto al
  pulsante Power nel menu Start (Documenti/Download/Rete/ecc.) sono
  configurate tramite un valore di registro binario (concatenazione di
  GUID) il cui formato esatto non è stato verificato con sufficiente
  certezza — rimandato per non rischiare di corrompere il menu Start.
  "Start = More pins" (`Start_Layout`) è invece implementato.
- Il messaggio "Cosa ho fatto" mostra i dati reali del piano applicato
  nel formato tecnico esistente (già validato) — una versione più
  discorsiva (prima/dopo, perché) è rimandata a un affinamento futuro.

## Struttura del repository

```
WinOpt\
  WinOpt.cmd, WinOpt.ps1     launcher (GUI con fallback CLI) e CLI
  VERSION                     versione della release (fonte unica)
  README.md / README_IT.md    documentazione EN / IT
  CHANGELOG.md                cronologia delle release (3.4.0 prima, poi versioni precedenti)
  LICENSE                     licenza MIT
  Core\                       motore: stato, adozione, policy, verifica, orchestrazione
  Domains\                    domini di ottimizzazione (Baseline, Servizi, Update, Sicurezza, Firefox, ecc.)
  Diagnostics\                Quick Check / Full Audit
  Maintenance\                azioni di riparazione, coda, pending
  State\                      persistenza dello stato (creata al primo avvio, non versionata)
  Logs\                       logging (i log runtime vengono creati al bisogno, non versionati)
  UI\                         GUI WPF
  Software\                   README del catalogo Software Manager
  Assets\                     icona applicazione (WinOpt.ico/.png)
  Tests\                      suite di test completa, inclusi i test *-LIVE.ps1
  .github\workflows\          CI: esegue i test non-LIVE/non-Sandbox a ogni push/PR
```

I test `*-Sandbox.ps1` richiedono privilegi di amministratore e accesso
reale al registro di Windows — non eseguibili in CI, vanno validati su
un Windows reale. I test `*-LIVE.ps1` sono interattivi (richiedono
`SCRIVI LIVE`) e **non vengono mai avviati automaticamente**, né da
GUI/CLI né da CI — solo manualmente da chi sviluppa/valida la suite.

## Licenza

Distribuito sotto licenza [MIT](LICENSE) — libero uso, modifica e
redistribuzione, anche commerciale, senza garanzie.
