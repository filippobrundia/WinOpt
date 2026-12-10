# Software/

Cartella prevista dalla struttura finale del TASK 20, deliberatamente
vuota in questa release.

`Domains\SoftwareManager.ps1` (TASK 17, gia' validato su Windows reale)
resta in `Domains\` invece di essere spostato qui: spostarlo avrebbe
richiesto aggiornare ogni riferimento esistente nei test/script LIVE gia'
validati (`Tests\Test-SoftwareManager*.ps1`) senza alcun beneficio
funzionale - un rischio non giustificato, in linea con "non riaprire
TASK 1-19" (TASK 20 SS24).

WinOpt.ps1 e UI\WinOpt.Gui.ps1 dot-sorgono `Domains\SoftwareManager.ps1`
direttamente. Questa cartella e' pronta per ospitare eventuale codice
Software-specifico genuinamente nuovo in una release futura.
