# Contributing

Thanks for helping with DSH Widget. The project is a small Windows desktop tool: PowerShell 5.1 + WinForms for the UI and a dependency-free Node engine.

## Requirements

- Windows 10 (1809+, x64) or Windows 11 (x64); Windows PowerShell 5.1
- Node.js 22.15+ (24.x is what DSH bundles)
- Inno Setup 6.3+ — only for building the installer

## Local checks

Run these before opening a pull request; CI runs the same checks in the `engine-and-scripts` job:

```powershell
node --check widget-engine.js
node tools\test-subagents.js
node tools\test-selection.js
node tools\test-ack.js
node tools\test-content.js
node tools\test-widgetdir.mjs
node tools\test-fast-start.js
```

`test-subagents.js` — subagent logic on a synthetic `DSH_HOME`; `test-selection.js` — "sticky" session selection and pinning with two active sessions; `test-ack.js` — "viewed" acknowledgement and a new turn bringing the session back; `test-content.js` — question, approval, error, plan, split records, incremental reads and local HTTP protection; `test-widgetdir.mjs` — widget folder resolution (`DSH_WIDGET_DIR`, `install-dir.txt`, default path); `test-fast-start.js` — single-pass zstd frame reading, incremental fast start and no duplicate application of journal events.

The native Settings and About dialogs, system menus and startup placeholder are covered by a headless WinForms test (Windows PowerShell 5.1, STA):

```powershell
powershell.exe -NoProfile -STA -ExecutionPolicy Bypass -File .\tools\test-dialog-ui.ps1
```

PowerShell files must be UTF-8 **with BOM**. CI checks every `.ps1`: the BOM bytes and `[System.Management.Automation.Language.Parser]::ParseFile` with no syntax errors. `tools\fix-bom.ps1 -Path <file>` re-saves a file with BOM. CI runs the dialog test in the same `engine-and-scripts` job.

## UI previews

`tools\make-previews.ps1` re-captures the card screenshots and the native Settings window into `docs\<lang>\preview-*.png`. It needs Windows PowerShell and a desktop session; it is a development tool, not part of the application.

```powershell
powershell -ExecutionPolicy Bypass -File .\tools\make-previews.ps1 -Lang en
powershell -ExecutionPolicy Bypass -File .\tools\make-previews.ps1 -Lang ru
powershell -ExecutionPolicy Bypass -File .\tools\make-previews.ps1 -Lang zh-CN   # the tool still supports it
```

Only `docs\en` and `docs\ru` are shipped and included in the portable archive.

## Builds

The version is read from `VERSION` (currently `1.0.12`); no `-Version` argument is needed.

```powershell
# portable archive, audit and package contents (scratch build under $env:TEMP)
powershell -ExecutionPolicy Bypass -File .\release.ps1 -OutDir "$env:TEMP\dsh-build"
powershell -ExecutionPolicy Bypass -File .\tools\audit-release.ps1 -Path "$env:TEMP\dsh-build\dsh-widget-1.0.12.zip"
powershell -ExecutionPolicy Bypass -File .\tools\test-package.ps1 -Zip "$env:TEMP\dsh-build\dsh-widget-1.0.12.zip"

# installer -> dist\DSHWidget-Setup-<version>.exe (Inno Setup 6.3+)
powershell -ExecutionPolicy Bypass -File .\build-installer.ps1

# installer lifecycle test: ONLY in an isolated Windows VM / clean machine
powershell -ExecutionPolicy Bypass -File .\tools\test-installer.ps1 -Exe .\dist\DSHWidget-Setup-1.0.12.exe
```

Never run the installer or the lifecycle tests on a machine with a working DSH Widget installation: they change shortcuts, autostart, the DSH profile and installed files. Do not commit `config.json`, `widget.log`, `dist\`, `_backup\`, archives, `selftest-*.png` or `.test-*` directories.

## Branch model and pull requests

- `main` is protected: changes land through a pull request, the required check `engine-and-scripts` must pass, and force-pushes and branch deletion are blocked.
- Create a short-lived branch from `main` (`feat/*`, `fix/*`, `docs/*`), commit, push it and open a pull request into `main`. Merge after green CI without rewriting history.
- Release tags are created on `main` after the merge. Pushing a `v*` tag runs `.github/workflows/release.yml`: it runs the engine tests, builds `dsh-widget-<version>.zip` and `DSHWidget-Setup-<version>.exe`, writes `SHA256SUMS.txt` and publishes the GitHub Release.
- Keep changes focused; update README/CHANGELOG when behavior or public settings change; keep user-facing strings in `locale\en.json`, `ru.json` and `zh-CN.json`.

## Commit style

Short imperative subject, for example:

```text
Fix first completion sound
Add Windows 10 fallback for rounded corners
```

## License

By contributing, you agree that your changes are released under the MIT License (see [LICENSE](LICENSE)).
