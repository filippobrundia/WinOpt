@echo off
REM WinOpt Unificata - WinOpt.cmd
REM TASK 20 - Bootstrap: prova la GUI (WPF), ricade su CLI se non
REM disponibile (assemblies WPF assenti, sessione non interattiva, ecc.)
REM GUI e CLI usano ESATTAMENTE lo stesso backend - nessuna differenza di
REM comportamento fra le due modalita'.

setlocal
set "WOU_ROOT=%~dp0"

where powershell.exe >nul 2>nul
if errorlevel 1 (
    echo PowerShell non trovato su questo sistema. Impossibile avviare WinOpt.
    pause
    exit /b 1
)

if /I "%1"=="-cli" (
    echo Avvio WinOpt in modalita' CLI ^(richiesta esplicita^)...
    powershell.exe -NoProfile -ExecutionPolicy Bypass -File "%WOU_ROOT%WinOpt.ps1"
    exit /b %ERRORLEVEL%
)

echo Avvio WinOpt ^(GUI^)...
powershell.exe -NoProfile -ExecutionPolicy Bypass -File "%WOU_ROOT%UI\WinOpt.Gui.ps1"
if errorlevel 1 (
    echo.
    echo La GUI non e' partita correttamente - passaggio automatico alla modalita' CLI.
    echo.
    powershell.exe -NoProfile -ExecutionPolicy Bypass -File "%WOU_ROOT%WinOpt.ps1"
)
exit /b %ERRORLEVEL%
