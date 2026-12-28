**English** · [Русский](README.ru.md) · [Website](https://muratovmikhail.github.io/dsh-widget/)

[![CI](https://github.com/MuratovMikhail/dsh-widget/actions/workflows/ci.yml/badge.svg)](https://github.com/MuratovMikhail/dsh-widget/actions/workflows/ci.yml)
[![Latest release](https://img.shields.io/github/v/release/MuratovMikhail/dsh-widget)](https://github.com/MuratovMikhail/dsh-widget/releases/latest)
[![License: MIT](https://img.shields.io/badge/License-MIT-yellow.svg)](LICENSE)
[![Windows 10/11 x64](https://img.shields.io/badge/Windows-10%2F11%20x64-0078D4)](#requirements)

[Download the latest release](https://github.com/MuratovMikhail/dsh-widget/releases/latest)

# DSH Widget — a DeepSeek Harness status widget for Windows

A floating desktop widget that shows **what DeepSeek Harness (DSH) is doing right now**, **what is waiting for your answer**, and **what has already finished**. It is a small unofficial Windows tool: DSH is not modified, and the widget only reads the session logs the app already writes to disk. Author: **Mikhail Muratov**.

![The widget running a command](docs/en/preview-working.png)

## What it shows

- **Project and session** — the header reads `DSH · billing-service`; below it are the session name and what is happening.
- **Status** — "Thinking…", "Running a command", "Reading a file", "Searching the web", "Started a subagent" and so on, with a short detail: which command, which file, which query.
- **Time** — how long the current turn has been running (`4:32`), or the finished turn's duration (`took 3:12`).
- **Plan** — when the agent keeps a `todo_write` list, `2/5` is shown next to the status.
- **Waiting for your answer** — the status "Waiting for your answer" and the question text.
- **Waiting for approval** — the widget says which tool and reason are waiting for permission.
- **Done and error** — "Done" with a preview of the answer (3 minutes by default), or "Stopped" with a red dot when the turn failed. An error is not dismissed by focusing DSH: it stays until you click the block or `doneVisibleSec` expires.
- **Subagents** — since 1.0.11 the card lists up to three subagents of the current turn under the session: a pulsing dot in the accent colour for each one working, a green dot for each finished one. Labels come from DSH; the running count stays visible while the parent is busy with its own step, and finished subagents are counted separately. The lines are hidden once the turn is done.
- **Balance** — an optional amount in the header; 5 units or less is highlighted in amber.
- **Completion sound** — a quiet sound on success and the Windows system error sound on failure. No pop-up windows.
- **Tray icon** with a menu. The icon is static; the current state is in its tooltip.
- **Only when relevant** — the card is visible when there is work, a wait, subagents, or a recent "Done"; when everything is finished and viewed, it hides and returns on new work.

| State | What it looks like |
|---|---|
| Working | spinner in the Windows accent colour, turn time, tool detail |
| Waiting for your answer | amber pulsing dot, the question text |
| Waiting for approval | amber dot, the tool and the reason |
| Subagents at work | spinner in the Windows accent colour, the number of running subagents and a line per subagent (pulsing dot — working, green — finished) |
| Done | green dot with a soft halo, a preview of the answer (3 minutes by default) |
| Error | red dot with a halo, "Stopped", preview/reason |
| Idle / offline | gray dot, "No active tasks" or "Engine offline" |

More states (demo data, dark theme):

![Done](docs/en/preview-done.png)
![Waiting for an answer](docs/en/preview-waiting.png)
![Waiting for approval](docs/en/preview-approval.png)
![Error](docs/en/preview-error.png)
![Subagents at work](docs/en/preview-subagents.png)

## Installation

### Installer (recommended)

`DSHWidget-Setup-1.0.12.exe` needs no administrator rights and installs per-user to `%LOCALAPPDATA%\Programs\DSH Widget`.

1. Run it. The installer is not code-signed, so SmartScreen may say "Unknown publisher": check the SHA-256 against the release page (`SHA256SUMS.txt`), then choose "More info" → "Run anyway".
2. Choose the installation folder, the launch mode (below) and, optionally, a desktop shortcut.
3. To uninstall: "Settings → Apps → DSH Widget → Uninstall". The widget is closed first; shortcuts and autostart are removed; the installer asks separately whether to keep `config.json`.

| Mode | What happens |
|---|---|
| **With DeepSeek Harness** (default) | a service plugin `dsh-widget-bridge` is installed into the DSH profile: the widget appears when DSH starts and closes with it. If the plugin does not work, the widget exits by itself 5 minutes after DSH is closed |
| **At Windows sign-in** | a shortcut in "Startup": the widget runs permanently, including while DSH is closed. The plugin is not installed |
| **Manual only** | no autostart: the widget is started from a Start menu shortcut |

**If DSH has never been opened** on the computer, the installer still finishes. It temporarily switches the widget to manual mode and starts a background finisher. The finisher waits for the first DSH profile, installs the bridge after DSH closes, and switches the widget to "With DeepSeek Harness" automatically. The widget simply works in the meantime. If the computer is restarted while the finisher is still waiting, the attempt is repeated at the next Windows sign-in through `RunOnce`. If the DSH profile already exists but setup has not completed, run the installer again: it will install the plugin immediately. If DSH has still never been opened, running the installer again starts the same temporary manual mode with a background finisher; the bridge appears only after DSH creates the profile and closes.

### From the archive / sources

1. Unpack the archive and double-click **`start-widget.vbs`** (it starts PowerShell without a console window).
2. Shortcuts in the Start menu and on the desktop: `powershell -ExecutionPolicy Bypass -File .\install.ps1`.
3. Autostart: `install.ps1 -Autostart`; remove shortcuts and autostart: `install.ps1 -Remove`.

Building the installer and running the checks is described in [CONTRIBUTING.md](CONTRIBUTING.md).

## Controls

| Action | Result |
|---|---|
| Drag the widget | moves it; the position is saved in `config.json` |
| Gear in the top-right corner | the settings window |
| "—" next to the gear | hides the card to the tray |
| Left-click the tray icon | show or hide the widget |
| Right-click the widget | the tray menu |
| Click a session block | tries to focus the matching DSH window (by title); otherwise focuses an available DSH window or launches DSH. The click also marks a done or failed turn as seen |
| Double-click the widget | switches to DSH, or launches it |
| Right-click the tray icon | "Show/Hide widget", "Open DeepSeek Harness", "Settings…", "About", "Refresh balance", "Exit" |
| Double-click the tray icon | open DeepSeek Harness |

The tray icon is the static "D": its colour and shape do not change, and hovering shows the current state in the tooltip. The tray and card menus are standard Windows system menus. The card remains the primary place for the full status.

> **Can't see the tray icon?** Windows tucks new icons under the `^` arrow by the clock. Click `^` or enable the icon in "Settings → Personalization → Taskbar → Other system tray icons". The full menu is also available without the tray: right-click the widget itself.

### Multiple DSH windows

Active sessions are shown **as equals**: the widget is a stack of identical blocks, each with its own name, status, detail and time. Idle sessions are not in the stack — only working, waiting and recently finished ones.

![Several sessions in the widget](docs/en/preview-list.png)

If more sessions are active than fit, the first ones by priority are shown and the bottom line says "1 more session":

![Four sessions, three shown](docs/en/preview-many.png)

The number of blocks is the "How many sessions to show at once" setting (1–3, default 3). The widget grows upward and its bottom edge stays in place. Clicking a block tries to focus that session's separate DSH window; if there is no suitable window, the widget focuses an available DSH window or launches DSH. It cannot switch tabs inside the main DSH window — DSH has no external API for that.

**Viewed tasks remove themselves.** When the DSH window of a finished session comes into focus (DSH titles it "<session> — DeepSeek Harness"), the block disappears at once. Unviewed Done blocks stay for `doneVisibleSec` seconds (180 by default); errors stay until clicked or until that time expires. A new turn in the session brings it back.

Selection is "sticky": blocks are not reordered on every neighbour's event. The main session shown in the tray changes only when the current one goes to sleep or when an agent in another window asks a question. Pinning is available only in `config.json` (`pinnedSessionId`) — there is no UI item; the value is applied when the engine starts.

## How it works

```
~/.dsh/sessions/<project>/<session>/session.v4.jsonl.zstd
        │  a stream of appended zstd frames, NDJSON events inside
        ▼
widget-engine.js      (Node, no dependencies)
   turn/start · step/start · tool/call · tool/result · assistant/message · turn/end · job/*
        │  http://127.0.0.1:45871/status   (localhost only, read-only)
        ▼
widget-ui.ps1         (PowerShell 5.1 + WinForms)
   widget · tray · system dialogs · sound · launching DSH
```

- **DSH is not modified.** The engine reads the session logs that DSH writes plus, for the optional balance, the account grant. The only thing added to DSH is the optional `dsh-widget-bridge` plugin, and it only starts the widget together with DSH.
- **Incremental reads:** after the first pass only new bytes are read, not the whole log — logs can be 8–10 MB.
- **Only balance requests go outside:** to `platform.deepseek.com` (DSH account) or `api.deepseek.com` (your own API key). Everything else stays on `127.0.0.1`.
- **Works with any DSH** that writes sessions to `%USERPROFILE%\.dsh` or to the directory in `DSH_HOME`: the desktop app, `dsh web`, headless.
- **Node comes from the installed DSH** (`...\DeepSeek Harness\resources\runtime\primary-runtime\dependencies\node\bin\node.exe`), so nothing needs to be installed separately. The engine needs a Node with zstd support (22.15+; DSH bundles 24.x).

The widget reads the journal rather than an internal API because the journal already has everything it needs — event types, tool names, arguments, time and the turn-end marker — in the stable `session.v4` format.

## Privacy and security

- The engine's HTTP server listens **only on `127.0.0.1`**. It serves no CORS headers, and requests with an `Origin` header or a foreign `Host` get 403. The current version has no authentication token for this local HTTP interface: other processes running as the same Windows user can send requests to it. That is a known limitation; see [SECURITY.md](SECURITY.md).
- The widget reads:
  - `%USERPROFILE%\.dsh\sessions\**\session.v*.jsonl.zstd` — session logs, read-only;
  - `%USERPROFILE%\.dsh\.credentials.yaml` — **only** when the balance is enabled and `balanceSource = account` (in `apikey` and `off` modes the file is not opened);
  - its own `config.json` next to the scripts, and writes a local `widget.log`.
- The account token is never stored or logged by the widget. The account balance request goes only to the issuer from the DSH grant, and only when it is an `https` address under `*.deepseek.com` (normally `platform.deepseek.com`). The key-based request goes to `https://api.deepseek.com/user/balance`.
- There is no telemetry. The portable archive contains no `config.json`, logs, keys or user paths; `release.ps1` checks this and `tools/audit-release.ps1` checks the finished archive again.

Full details: [PRIVACY.md](PRIVACY.md).

## Balance

The amount in the header is optional. `balanceSource` selects where it comes from:

| `balanceSource` | What happens |
|---|---|
| `account` (default) | reads the grant DSH keeps in `%USERPROFILE%\.dsh\.credentials.yaml` and asks `platform.deepseek.com` for the wallet balances — the same source as the DSH account settings |
| `apikey` | calls the official `https://api.deepseek.com/user/balance` with the key from `balanceApiKey` |
| `off` | reads and requests nothing; the balance is hidden |

Only the amount is shown. If a refresh fails, the last known number stays with a tilde: `~¥29.76`. An amount of 5 or less is amber. With no data or with the balance off, the header simply leaves no gap. The balance refreshes every `balanceIntervalSec` seconds (300 by default), after each finished turn, and manually via the tray menu → "Refresh balance". To turn it off: `"balance": false` or the "Off" source.

```json
{ "balanceSource": "apikey", "balanceApiKey": "sk-..." }
```

The key is stored in `config.json` in plain text, like the other settings. If that matters, use `account`: no separate key is needed then.

## Settings

Gear in the top-right corner of the card, or tray → **"Settings…"**. The window is a standard Windows dialog built from native WinForms controls, with the system frame, font and colours; it opens at 620×540 (604×501 client area).

![Settings window](docs/en/preview-settings.png)

| Group | What is configured |
|---|---|
| Startup and window | "With DeepSeek Harness" / "At Windows sign-in" / "Manually, from a shortcut" with a hint for the selected mode (the "with DSH" mode is unavailable when the plugin is not installed); always on top; reset the widget position |
| Appearance | theme (system / light / dark), indicator and title in the Windows accent colour, opacity 10–100 % |
| Language | Auto / English / Русский / 简体中文; applied after the widget restarts |
| Notifications | completion sound (built-in "knock-knock" / Windows system sound / no sound), how many seconds to show Done and errors (30–3600 s) |
| Card | how many sessions to show at once (1–3, all equal) |
| DeepSeek balance | whether to show it, where to take it from (DeepSeek account / own key / off), the key (masked, with a Show key / Hide key button). The key field appears only for "Own DeepSeek key" |

Changes are applied with "Save" — no widget restart is needed (the exception is the language: after saving a new language the widget restarts). "Reset widget position" in the Startup and window group takes effect immediately and does not close the window. If the balance source or key changes, the balance is requested again immediately. "Restore defaults" returns the defaults in the window. The "same as system" card theme follows a Windows theme switch on the fly:

![Light theme](docs/en/preview-light.png)

The engine port and the balance refresh interval are not in the settings window; set them in `config.json`.

## Languages

The interface is translated into English, Russian and Simplified Chinese; this user documentation is available in English and Russian. By default the widget follows the Windows UI language and falls back to English. Change it in **Settings → Language**: Auto / English / Русский / 简体中文; the new language applies after the widget restarts. The card, tray, settings and About window are translated; session titles, commands and other DSH data are shown as-is.

## About

Tray → **"About"**: a standard Windows dialog (416×257) with the application icon, the version, a short description, the author, the MIT license, the GitHub repository link and an "Open widget folder" link (where `config.json` and `widget.log` also live). The same menu is available by right-clicking the widget. Like Settings, it uses the native Windows frame, font and colours.

## config.json

Created automatically next to the scripts. It is not included in the portable archive.

| Key | Default | Meaning |
|---|---|---|
| `port` | `45871` | local engine port |
| `sound` | `true` | completion sound |
| `soundMode` | `builtin` | `builtin` (built-in "knock-knock"), `system` (Windows), `off` (no sound) |
| `theme` | `system` | appearance: `system` / `light` / `dark` |
| `accentBar` | `true` | indicator and title colours as in Windows |
| `opacity` | `100` | widget opacity, % (10–100) |
| `topMost` | `true` | keep the widget above other windows |
| `x`, `y` | — | widget position (saved when dragging) |
| `launchMode` | `''` | `plugin` / `startup` / `manual` — the mode selected at install time |
| `autostart` | `false` | mirrors the autostart state (a shortcut in "Startup") |
| `exitWhenDshClosedMin` | `10` | minutes after DSH closes before the widget exits; `0` — never. The installer sets `5` in plugin mode |
| `balance` | `true` | show the DeepSeek balance in the widget |
| `balanceSource` | `account` | `account` / `apikey` / `off` — where to take the amount from |
| `balanceApiKey` | `''` | your own DeepSeek key (instead of the DSH account grant) |
| `balanceIntervalSec` | `300` | how often to refresh the balance, seconds (minimum 60) |
| `doneVisibleSec` | `180` | how long to show Done and errors, seconds (30–3600) |
| `maxSessions` | `3` | how many sessions to show at once (1–3) |
| `language` | `auto` | UI language: `auto` (Windows UI, English fallback) / `en` / `ru` / `zh-CN` |
| `pinnedSessionId` | `null` | pinned session for advanced use (there is no UI item for it) |

## Notification sound

The default sound is `assets\notify.wav`, a quiet double knock on wood from Pixabay ("Soft Wood Knock Double" by HerrParadox; the first two of five knocks, mono 44.1 kHz). It is included under the Pixabay Content License and may not be distributed as a separate sound; see [THIRD_PARTY_NOTICES.md](THIRD_PARTY_NOTICES.md).

In **Settings → Notifications** choose:

- **Built-in "knock-knock"** — works right after installation;
- **Windows system sound** — the standard notification sound;
- **No sound**.

When a turn fails, the Windows system error sound plays (with sound enabled). There is no separate "Test" button: you hear the sound at the next completion. There is no "custom file" mode in the current version; `soundFile` from older configs is ignored.

## Requirements

- Windows 10 (1809 or newer, x64) or Windows 11 (x64). Physically tested on Windows 11; Windows 10 support relies on the fallbacks described below and in the code.
- Windows PowerShell 5.1 — built into Windows.
- Node.js 22.15+ with `zlib` zstd support (DSH bundles 24.x). No separate installation is needed when DSH is installed.

### Windows 10 notes

Windows 11 gets DWM rounded corners. On Windows 10 the widget falls back to a rounded window region; `Segoe UI Variable` is absent there, so Segoe UI and Segoe MDL2 Assets are used. The Chinese UI uses Microsoft YaHei UI. Windows 10 S mode, 32-bit Windows and Windows 10 ARM are not supported. Windows 10 is past the end of regular Microsoft support (14 October 2025), so support here is best-effort.

## Limitations

- **This is not a Windows 11 widgets board widget.** The board only accepts packaged MSIX applications with a Widget Provider (Windows App SDK, package signing, COM activator registration). This widget is an ordinary always-on-top window: the same idea without MSIX packaging, mandatory signing or administrator rights.
- "What it does" is known at the level of steps and tool calls. While the model is generating text you see "Thinking…": streamed text reaches the log only when the message is complete.
- Subagents are tracked through the logs of child sessions (`parentSession`, `delegationDepth`); the widget waits for the whole tree to settle. A subagent with no events for more than 30 minutes stops counting as active.
- With several DSH windows open, active sessions are shown as a stack, while the main session shown in the tray is chosen by the "stickiness" rule.
- A turn interrupted by closing DSH is not treated as current work and does not occupy the widget.
- Background jobs (`job/*`) are counted by the engine for diagnostics but are not shown in the card; the history of finished turns is not stored.
- The card is designed for a fixed 328 px. At 125–150 % Windows scaling it is scaled as a whole (slightly softer, but not clipped); at 100 % it is the sharpest.
- Windows only: the UI is built on WinForms.

## Diagnostics

```powershell
# what the widget sees right now
powershell -ExecutionPolicy Bypass -File .\tools\status.ps1

# raw engine response
Invoke-RestMethod http://127.0.0.1:45871/status | ConvertTo-Json -Depth 6
```

- "Connecting…" / "Loading status…" — the neutral placeholder at normal startup, shown until the first engine response; "Engine offline" appears only after a real failure.
- "Engine offline" — `node.exe` was not found (DSH is not installed), the port is taken by another process, or the engine could not be started.
- The card is empty / "No active tasks" — there are no session logs in `%USERPROFILE%\.dsh\sessions` yet.
- After editing a `.ps1`, Cyrillic turned into mojibake — the file was saved without a BOM. Re-save it: `powershell -File .\tools\fix-bom.ps1 -Path .\widget-ui.ps1`.
- The detailed log is `widget.log` next to the widget (rotated after 256 KB at `widget.log.1`).
- **The installer says "Unable to create folder …is-*.tmp. Error 5: Access is denied"** when started directly from the project folder inside the DSH workspace: that folder has special ACLs. Copy `DSHWidget-Setup-*.exe` to the desktop or "Downloads" and run it from there. On a recipient's machine this does not occur.

## License

The code is MIT, see [LICENSE](LICENSE). DeepSeek Harness and its name belong to their respective owners; this is an unofficial project. The sound `assets\notify.wav` is under the Pixabay Content License (see [THIRD_PARTY_NOTICES.md](THIRD_PARTY_NOTICES.md)).

## Contributing

See [CONTRIBUTING.md](CONTRIBUTING.md) for local checks, builds and pull-request rules. Report security issues privately via [SECURITY.md](SECURITY.md); privacy details are in [PRIVACY.md](PRIVACY.md).
