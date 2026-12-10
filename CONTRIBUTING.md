# Come contribuire a WinOpt

Grazie per l'interesse. Contributi benvenuti — segui queste linee guida per mantenere il progetto coerente, reversibile e sicuro.

---

## Prima di aprire una Pull Request

1. **Testa la suite automatica** — ogni modifica deve passare la validazione AST/XAML e tutti i test in `Tests\` (non-LIVE/non-Sandbox).
2. **Un dominio o fix per PR** — evita di mescolare modifiche non correlate nella stessa PR.
3. **Rispetta la filosofia del progetto** — nessuna metrica/punteggio inventato, verifica reale post-scrittura (`VerifyEngine`), adozione dello stato pre-esistente (`AdoptionSnapshot`), reversibilità garantita, nessun riavvio o riparazione automatica.

## Cosa accettiamo

- Fix di bug documentati con causa reale e test di regressione
- Nuove policy Windows 11 / browser verificate su documentazione ufficiale Microsoft/Mozilla
- Miglioramenti a diagnostica, manutenzione nativa CLI o usabilità GUI/CLI

## Cosa non accettiamo

- Modifiche che disabilitano Windows Defender, Tamper Protection o componenti di sicurezza
- Tweak placebo non verificati, registry cleaner o RAM cleaner
- Modifiche a driver kernel o servizi protetti nella blocklist strutturale
- Rimozione dei meccanismi di `AdoptionSnapshot` / `Verify` / conferma esplicita

## Segnalare un bug

Apri una Issue indicando:
- Versione di WinOpt (`VERSION`) e build esatta di Windows (`winver`)
- Azione eseguita (GUI o CLI) e profilo selezionato
- Estratto del log tecnico in `Logs\Data\` (senza dati sensibili)
- Comportamento atteso vs comportamento osservato

## Segnalare un problema di sicurezza

Non aprire una Issue pubblica. Vedi [SECURITY.md](SECURITY.md).
