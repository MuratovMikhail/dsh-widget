# Security policy

## Supported versions

Security fixes are provided for the current **1.x** release line; the current release is **1.0.12**.

## Reporting a vulnerability

Please do **not** open a public issue for a security problem. Use GitHub's private vulnerability reporting:
<https://github.com/MuratovMikhail/dsh-widget/security/advisories/new>

Include the affected version (About window or `VERSION`), the Windows version, steps to reproduce, impact and any proof of concept, with personal data removed.

## Scope

DSH Widget runs locally on Windows. It:

- reads DSH session journals from `%USERPROFILE%\.dsh` or `DSH_HOME`;
- makes optional balance requests to `platform.deepseek.com` (DSH account grant) or `api.deepseek.com` (`https://api.deepseek.com/user/balance`, own API key);
- starts a local HTTP engine on `127.0.0.1`;
- stores settings in `config.json` next to the app.

The engine checks `Origin` and `Host` (requests with an `Origin` header or a foreign `Host` get 403) and is intended for loopback use only. In the current version **1.0.12** it provides no authentication token, so other processes running as the same Windows user can send requests to it. This is a known limitation, not a remote vulnerability.

## API keys and logs

A custom DeepSeek API key is stored in plain text in `config.json`, like the other settings. Do not commit or share `config.json`, `widget.log` or session journals. The portable archive is scanned before publication, but the installed folder is your own data.

## Installer

The **1.0.12** installer is **not code-signed**. Windows SmartScreen may show "Unknown publisher". Verify the SHA-256 checksum published with the GitHub release (`SHA256SUMS.txt`) before running it.

## No telemetry

The widget has no telemetry, analytics, crash upload or background network connection except the optional balance requests described above.
