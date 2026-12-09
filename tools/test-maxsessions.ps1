#requires -Version 5.1
<#
    Регрессионный тест лимита одновременно показанных сессий (FR-1).

    Проверяет два места:
      1) карточка: при maxSessions = 5 демо «many» (4 сессии) показывает 4 блока,
         высота снимка 266 px (26 + 4 * 58 + 8). При старом потолке 3 выходило
         226 px — 3 блока и футер «ещё 1 сессия» (14 + 4);
      2) настройки: степпер принимает 1–5 и при сохранении не зажимает 5 до 3,
         иначе в config.json окажется 3.

    Пользовательские файлы сохраняются и восстанавливаются: config.json, ярлыки
    Startup («DSH Widget.lnk» и legacy) и pending-plugin.json — save в SelfTest
    реально удаляет ярлык и pending-маркер. Снимки selftest-*.png удаляются.
    Если снимок не создан (нет рабочего стола) — тест печатает предупреждение
    и выходит с кодом 0 («skipped»).

    Запуск: powershell.exe -NoProfile -ExecutionPolicy Bypass -File tools/test-maxsessions.ps1
#>

$ErrorActionPreference = 'Stop'

$root = Split-Path -Parent $PSScriptRoot
$widget = Join-Path $root 'widget-ui.ps1'
$configPath = Join-Path $root 'config.json'
$manyShot = Join-Path $root 'selftest-many.png'
$psExe = Join-Path $env:SystemRoot 'System32\WindowsPowerShell\v1.0\powershell.exe'

if (-not (Test-Path -LiteralPath $widget)) { throw "Нет widget-ui.ps1: $widget" }
if (-not (Test-Path -LiteralPath $psExe)) { throw "Нет powershell.exe: $psExe" }

Add-Type -AssemblyName System.Drawing

function Invoke-WidgetUi {
    param([string[]]$Arguments)
    $out = & $psExe -NoProfile -STA -ExecutionPolicy Bypass -File $widget @Arguments 2>&1
    return [pscustomobject]@{ Code = $LASTEXITCODE; Text = (($out | Out-String).Trim()) }
}

# Нет интерактивного рабочего стола: снимок не создан — не валим сборку.
function Exit-Skipped {
    Write-Output '  SKIP снимок selftest-*.png не создан — вероятно нет интерактивного рабочего стола'
    Write-Output 'maxsessions: skipped'
    exit 0
}

$fail = 0
$hadConfig = Test-Path -LiteralPath $configPath
$savedConfig = $null
if ($hadConfig) { $savedConfig = [System.IO.File]::ReadAllBytes($configPath) }

$startupDir = [Environment]::GetFolderPath('Startup')
$startupLinks = @((Join-Path $startupDir 'DSH Widget.lnk'), (Join-Path $startupDir 'DeepSeek Harness Widget.lnk'))
$startupBackup = @{}
foreach ($lnk in $startupLinks) {
    if (Test-Path -LiteralPath $lnk) { $startupBackup[$lnk] = [System.IO.File]::ReadAllBytes($lnk) }
}
$pendingPath = Join-Path $root 'pending-plugin.json'
$pendingBackup = $null
if (Test-Path -LiteralPath $pendingPath) { $pendingBackup = [System.IO.File]::ReadAllBytes($pendingPath) }

try {
    # Конфиг с максимальным лимитом: именно его должен поддерживать UI.
    $configJson = '{"maxSessions":5}'
    [System.IO.File]::WriteAllText($configPath, $configJson, (New-Object System.Text.UTF8Encoding($false)))

    # --- (1) карточка: 4 блока без футера «ещё N сессий»
    $r = Invoke-WidgetUi @('-SelfTest', '-Demo', 'many', '-DemoLang', 'ru')
    if (-not (Test-Path -LiteralPath $manyShot)) { Exit-Skipped }
    if ($r.Code -ne 0) {
        Write-Output ('  FAIL selftest many: код ' + $r.Code + ' | ' + $r.Text)
        $fail++
    } else {
        $img = [System.Drawing.Image]::FromFile($manyShot)
        $w = [int]$img.Width
        $h = [int]$img.Height
        $img.Dispose()
        if ($h -eq 266) {
            Write-Output ('  OK   many: ' + $w + 'x' + $h + ' px (4 блока, без футера)')
        } else {
            Write-Output ('  FAIL many: ' + $w + 'x' + $h + ' px, ожидалось 266 px (при потолке 3 было бы 226)')
            $fail++
        }
    }

    # --- (1b) карточка: 6 сессий при лимите 5 → 5 блоков + футер «ещё 1 сессия» (AC-2)
    $sixShot = Join-Path $root 'selftest-six.png'
    $r = Invoke-WidgetUi @('-SelfTest', '-Demo', 'six', '-DemoLang', 'ru')
    if ($r.Code -ne 0) {
        Write-Output ('  FAIL selftest six: код ' + $r.Code + ' | ' + $r.Text)
        $fail++
    } elseif (-not (Test-Path -LiteralPath $sixShot)) {
        Write-Output ('  FAIL selftest six: нет снимка ' + $sixShot)
        $fail++
    } else {
        $img = [System.Drawing.Image]::FromFile($sixShot)
        $w = [int]$img.Width
        $h = [int]$img.Height
        $img.Dispose()
        if ($w -eq 328 -and $h -eq 342) {
            Write-Output ('  OK   six: ' + $w + 'x' + $h + ' px (5 блоков + футер «ещё 1 сессия»)')
        } else {
            Write-Output ('  FAIL six: ' + $w + 'x' + $h + ' px, ожидалось 328x342 (26 + 5*58 + 8 + 14 + 4)')
            $fail++
        }
    }

    # --- (2) настройки: сохранение не должно зажимать 5 до 3
    $r = Invoke-WidgetUi @('-SelfTest', '-ShowSettings', '-SettingsSave', '-DemoLang', 'ru')
    if ($r.Code -ne 0) {
        Write-Output ('  FAIL settings save: код ' + $r.Code + ' | ' + $r.Text)
        $fail++
    } elseif (-not (Test-Path -LiteralPath $configPath)) {
        Write-Output '  FAIL settings save: config.json не записан'
        $fail++
    } else {
        $saved = $null
        try { $saved = Get-Content -LiteralPath $configPath -Raw -Encoding UTF8 | ConvertFrom-Json } catch { }
        if ($null -eq $saved -or $null -eq $saved.maxSessions) {
            Write-Output '  FAIL settings save: в config.json нет maxSessions'
            $fail++
        } else {
            $value = [int]$saved.maxSessions
            if ($value -eq 5) {
                Write-Output ('  OK   settings save: maxSessions=' + $value)
            } else {
                Write-Output ('  FAIL settings save: maxSessions=' + $value + ', ожидалось 5 (степпер зажал значение)')
                $fail++
            }
        }
    }
}
finally {
    if ($hadConfig) { [System.IO.File]::WriteAllBytes($configPath, $savedConfig) }
    else { Remove-Item -LiteralPath $configPath -Force -ErrorAction SilentlyContinue }
    # Save из SelfTest вызывает Set-Autostart($false) и удаляет pending-plugin.json —
    # возвращаем пользовательские файлы байт-в-байт.
    foreach ($lnk in $startupLinks) {
        if ($startupBackup.ContainsKey($lnk)) { [System.IO.File]::WriteAllBytes($lnk, $startupBackup[$lnk]) }
        else { Remove-Item -LiteralPath $lnk -Force -ErrorAction SilentlyContinue }
    }
    if ($null -ne $pendingBackup) { [System.IO.File]::WriteAllBytes($pendingPath, $pendingBackup) }
    else { Remove-Item -LiteralPath $pendingPath -Force -ErrorAction SilentlyContinue }
    Get-ChildItem -LiteralPath $root -Filter 'selftest-*.png' -File -ErrorAction SilentlyContinue |
        Remove-Item -Force -ErrorAction SilentlyContinue
}

if ($fail -gt 0) {
    Write-Output ('maxsessions: FAIL (' + $fail + ')')
    exit 1
}
Write-Output 'maxsessions: ok'
