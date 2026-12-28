# Privacy policy

DSH Widget (current version 1.0.11) is a local Windows desktop widget for DeepSeek Harness (DSH). It does not collect telemetry, analytics or crash reports, and does not sell or share user data.

## Local data

- Reads DSH session journals from `%USERPROFILE%\.dsh` or `DSH_HOME`, read-only.
- Reads `%USERPROFILE%\.dsh\.credentials.yaml` only when the balance is enabled and `balanceSource = account`; in `apikey` and `off` modes that file is not opened.
- Stores settings in `config.json` next to the application and writes a local `widget.log`.
- Reads the Windows accent colour and theme setting.

These files stay on the user's computer. The portable archive does not include the user's `config.json` or logs.

## Network access

The only network requests are the optional DeepSeek balance requests, made only when **Show DeepSeek balance** is enabled and a source is selected:

- `account` (default): `platform.deepseek.com` — the issuer from the DSH account grant;
- `apikey`: `https://api.deepseek.com/user/balance` with the key from `balanceApiKey`.

Only the balance is requested; session contents, prompts, logs and questions are not sent. The account token is never stored or logged by the widget; the request goes only to the grant's issuer when it is an `https` address under `*.deepseek.com`. A custom API key is stored locally in `config.json` in plain text.

The local engine listens on `127.0.0.1` only and is not exposed to the network. In version 1.0.11 it has no authentication token, so other processes of the same Windows user can send requests to it; see [SECURITY.md](SECURITY.md). Disable the balance with `"balance": false`, `"balanceSource": "off"` or the "Off" source in Settings.

## Uninstallation

The uninstaller removes the application, shortcuts and the optional autostart entry, and asks separately whether to keep `config.json`. Delete `config.json` (and `widget.log`) manually to remove all local settings.

## Contact

Privacy questions can be opened as a GitHub issue: <https://github.com/MuratovMikhail/dsh-widget/issues>. Report vulnerabilities privately via [SECURITY.md](SECURITY.md).
