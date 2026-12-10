# WinOpt

> **Windows 11 the way it should be** — privacy, performance and zero bloat, declarative, verifiable and reversible on every reinstall.
>
> 🇮🇹 [Leggi la documentazione in italiano (README_IT.md)](README_IT.md)

![Windows 11](https://img.shields.io/badge/Windows-11-0078D4?logo=windows11)
![PowerShell](https://img.shields.io/badge/PowerShell-5.1%2B-5391FE?logo=powershell)
![Version](https://img.shields.io/badge/version-3.4.0-brightgreen)
![License](https://img.shields.io/badge/license-MIT-blue)

---

> ⚠️ **This tool is designed for personal devices only.**
> Do not run on corporate, managed, or MDM/Intune-enrolled machines.
> If you are a sysadmin looking for enterprise hardening, use CIS Baselines or Microsoft Security Baselines instead.

---

## WinOpt v3.4.0 — Current Release Highlights

WinOpt 3.4.0 is built on a **declarative Core engine** (`Managed` / `Unmanaged`, pre-change `AdoptionSnapshot`, post-write `VerifyEngine`, and honest rollback) shared identically by both **WPF GUI** and **CLI**:

- **WPF GUI + CLI fallback (`WinOpt.cmd`)** — automatic Light/Dark theme following Windows, async background workers, structured Action History.
- **3 Hardware-Aware Profiles (`BALANCED` / `PERFORMANCE` / `AGGRESSIVE`)**:
  - `BALANCED` *(recommended default for modern PCs and older PCs with 16–32 GB RAM)*: privacy, telemetry, local-only Start search (`DisableSearchBoxSuggestions`), anti-nag (`SCOOBE`, account notifications), `FastStartup = OFF`, `TRIM = ON`, `Balanced` power plan on desktop & laptop, keeps `WSearch`, `SysMain`, `DPS` and `PcaSvc` intact.
  - `PERFORMANCE` *(desktop)*: adds `HAGS = ON`, `High/Ultimate Performance` power plan on desktop, `Hibernate = OFF` on desktop, `Edge.HardwareAcceleration = ON`.
  - `AGGRESSIVE` *(tight profile for dated/low-resource notebooks and PCs)*: disables visual effects/transparency, `WSearch`, `SysMain` (SSD-only verified by `HardwareDetect`), secondary services (`DPS`, `PcaSvc`, `MapsBroker`, `RemoteRegistry`, `WMPNetworkSvc`, `RetailDemo`), and tightens Edge `SleepingTabsTimeout` to 5 minutes (`300s`) — while keeping laptop `Balanced` power plan & Hibernate safe.
- **Reversible Telemetry Scheduled Tasks (`ScheduledTasksDomain`)**: disables (never deletes) `Microsoft Compatibility Appraiser` (`CompatTelRunner`), `CEIP\Consolidator`, `CEIP\UsbCeip`, and `DiskDiagnosticDataCollector`.
- **Independent UI/UX Presets (Windows UIUX + Edge UIUX)**: separate `APPLY / REVERT` toggles, completely independent from performance profiles, with automatic Explorer shell refresh.
- **Microsoft Edge Core + Firefox Smart Tuned**:
  - Edge: zero Startup Boost/Background Mode, Sleeping Tabs, `NetworkPredictionOptions = 2`, clean New Tab Page, **uBlock Origin Lite (MV3)** force-installed without touching existing policies.
  - Firefox: balanced privacy/performance `policies.json` (`Locked: false`), `uBlock Origin` + `SponsorBlock` + `Video DownloadHelper`, clean toolbar/CSS, graceful close (`CloseMainWindow`) before Apply, atomic backup & revert.
- **OneDrive 3-State Management**: **Keep / Enable**, **Disable (Reversible)**, or **Uninstall** (`OneDriveSetup.exe /uninstall` + Explorer pin cleanup + policy block — never deletes user files, always reinstallable).
- **Deep Native Windows CLI Clean (`CleanActions`)**: Temp, WinGet cache, Delivery Optimization, WER, thumbnails, DirectX Shader Cache, crash dumps, `ipconfig /flushdns`, `DISM /StartComponentCleanup` (+ `/ResetBase` in Advanced), `cleanmgr /sagerun`, hardware-aware `Optimize-Volume` (`-ReTrim` SSD / `-Defrag` HDD only). Zero registry/RAM cleaners.
- **Startup Optimizer v2**: interactive dialog scanning `Run` keys, `Startup` folders, and Windows 11 MSIX `StartupTask`s (reversible via `StartupApproved`/`State`, drivers & security structurally protected).
- **Curated Software Manager (`winget`) + ArtCraft Launcher**: 24 curated apps, one-click `winget upgrade --all`, plus on-demand official MSI installer for **ArtCraft Launcher** (`storytold/craft-launcher`, or offline via `Software\Local\`).
- **Read-Only Diagnostics & Guided Maintenance**: Quick Check / Full Audit, HTML+JSON report export (MAC redacted), SFC / DISM / CHKDSK / WinRE / Memory Test — never run automatically without explicit confirmation.

---

## How to use

**Requirements**: Windows 11 (22H2, 23H2, 24H2, 25H2, 26H2) — Windows PowerShell 5.1+ — Portable (no installer required)

```text
1. Download WinOpt_3.4.0.zip from Releases (ready-to-use portable package, no repo/test files)
2. Extract to any local folder (e.g. C:\WinOpt\)
3. Run WinOpt.cmd (launches WPF GUI; use "WinOpt.cmd -cli" for CLI mode)
4. Review the HardwareDetect recommendation and preview before confirming any action
```

---

## Reversibility & Safety

- **No silent restarts, no forced repairs, no registry/RAM cleaners.**
- **Never disables Windows Defender** (hardens Defender Lite while respecting Tamper Protection).
- **Structural blocklists** prevent touching kernel drivers, BitLocker, RDP, Windows Hello/Biometrics, networking stack, Store, WebView2, or App Installer.
- **AdoptionSnapshot before first change**: WinOpt captures the real pre-existing machine state before modifying any declarative domain, enabling genuine restoration to your original state rather than guessed defaults.
- **File integrity**: every release file hash is recorded in [MANIFEST_SHA256.txt](MANIFEST_SHA256.txt).

---

## Project structure

```text
WinOpt/
├── WinOpt.cmd / WinOpt.ps1          ← Entry point (WPF GUI with automatic CLI fallback)
├── VERSION                          ← Single source of truth for release version (3.4.0)
├── CHANGELOG.md                     ← Detailed release history
├── MANIFEST_SHA256.txt              ← SHA-256 checksums of all package files
├── Core/                            ← Declarative engine (State, Adoption, Policy, Plan, Restore, Verify, HardwareDetect)
├── Domains/                         ← Optimization domains (Baseline01, Services, WindowsUpdate, Security, PowerPagefileStorage, EdgeCore, ScheduledTasks, WindowsUIUX, EdgeUIUX, Firefox, OneDrive, AppxDebloat, StartupOptimizer, SoftwareManager)
├── Diagnostics/                     ← Read-only Quick Check / Full Audit + HTML/JSON report export
├── Maintenance/                     ← SFC / DISM / CHKDSK / WinRE / Deep Verify / Native CLI Clean
├── UI/                              ← WPF GUI (Light/Dark theme, async workers)
├── State/ & Logs/                   ← Local runtime persistence & structured logs (never shipped in releases)
├── Assets/                          ← Application icons (WinOpt.ico / WinOpt.png)
└── Tests/                           ← Automated unit, integration, Sandbox and LIVE test suites
```

---

## Release History

- **v3.4.0 (current)** — Hardware-aware profile cleanup for Windows 11 22H2–26H2, reversible telemetry `ScheduledTasksDomain`, Edge Core refinements (`NetworkPredictionOptions = 2`, `SleepingTabsTimeout = 300` in `AGGRESSIVE`), OneDrive 3-state (incl. Uninstall), deep native Windows CLI Clean, Startup Optimizer v2 (`Run` + Startup folder + MSIX), ArtCraft Launcher on-demand MSI + `winget upgrade --all`, graceful Firefox close. See [CHANGELOG.md](CHANGELOG.md).
- **v3.3.0** — Unified declarative 3.x architecture with WPF GUI + CLI backend, HardwareDetect, independent Windows/Edge UIUX, Firefox Smart Tuned, Diagnostics, Maintenance, AppX Debloat, Software Manager, and Action History.
- **v2.5.8 / v2.5.7 (legacy)** — Previous script-based releases (`Modules\` + `LAUNCHER.cmd`), preserved in [Releases](https://github.com/filippobrundia/WinOpt/releases) for historical reference.

---

## Security & Contributing

- To report vulnerabilities or security issues, see [SECURITY.md](SECURITY.md).
- Pull requests and bug reports are welcome — see [CONTRIBUTING.md](CONTRIBUTING.md).

---

## Disclaimer

> ⚠️ This suite modifies Windows services, registry and configurations.
> The author is not responsible for any damage resulting from its use.
> **Always use on a system with a recent backup.**
> **For personal devices only — not intended for corporate or managed environments.**
> Not affiliated with Microsoft.

---

## License

[MIT](LICENSE) — © 2025–2026 WinOpt Contributors
