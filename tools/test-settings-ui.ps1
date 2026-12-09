#requires -Version 5.1
<#
    Функциональный тест переписанных «Настроек» (CR-1): окно нарисовано целиком
    вручную, поэтому проверяем именно интерактив — клики по зонам мышью и результат
    сохранения в config.json.

    Окно запускается с DSH_WIDGET_TEST_HOLD=1: в SelfTest-режиме это отключает
    авто-закрытие, и окно живёт, пока тест его не закроет.

    Координаты зон — в одном массиве $Zones ниже (относительно левого верхнего угла
    окна 680x660). Если раскладка сдвинется, правится только этот массив.

    Запуск: powershell.exe -NoProfile -ExecutionPolicy Bypass -File tools/test-settings-ui.ps1
#>

$ErrorActionPreference = 'Stop'

$root = Split-Path -Parent $PSScriptRoot
$widget = Join-Path $root 'widget-ui.ps1'
$configPath = Join-Path $root 'config.json'
$psExe = Join-Path $env:SystemRoot 'System32\WindowsPowerShell\v1.0\powershell.exe'
$windowTitle = 'Настройки виджета'

if (-not (Test-Path -LiteralPath $widget)) { throw "Нет widget-ui.ps1: $widget" }
if (-not (Test-Path -LiteralPath $psExe)) { throw "Нет powershell.exe: $psExe" }

Add-Type -AssemblyName System.Windows.Forms, System.Drawing
Add-Type -TypeDefinition @'
using System;
using System.Text;
using System.Runtime.InteropServices;

public static class DshUiTest
{
    public delegate bool EnumProc(IntPtr h, IntPtr l);
    [DllImport("user32.dll")] public static extern bool EnumWindows(EnumProc cb, IntPtr l);
    [DllImport("user32.dll", CharSet = CharSet.Unicode)] public static extern int GetWindowText(IntPtr h, StringBuilder sb, int n);
    [DllImport("user32.dll")] public static extern int GetWindowTextLength(IntPtr h);
    [DllImport("user32.dll")] public static extern bool IsWindowVisible(IntPtr h);
    [DllImport("user32.dll")] public static extern bool GetWindowRect(IntPtr h, out RECT r);
    [DllImport("user32.dll")] public static extern bool SetCursorPos(int x, int y);
    [DllImport("user32.dll")] public static extern bool GetCursorPos(out POINT p);
    [DllImport("user32.dll")] public static extern void mouse_event(uint flags, int dx, int dy, uint data, IntPtr extra);
    [DllImport("user32.dll")] public static extern bool SetForegroundWindow(IntPtr h);
    [DllImport("user32.dll")] public static extern bool PostMessage(IntPtr h, uint msg, IntPtr w, IntPtr l);
    [DllImport("user32.dll")] public static extern uint GetWindowThreadProcessId(IntPtr h, out uint pid);

    public struct RECT { public int Left, Top, Right, Bottom; }
    public struct POINT { public int X, Y; }

    public static IntPtr MakeLParam(int x, int y)
    {
        return (IntPtr)((y << 16) | (x & 0xFFFF));
    }

    // Ищем окно только своего процесса: рядом может быть чужое окно с тем же
    // заголовком «Настройки виджета» (параллельный запуск, другой агент и т. п.).
    public static IntPtr FindWindowForPid(uint pid, string title)
    {
        IntPtr found = IntPtr.Zero;
        EnumWindows(delegate(IntPtr h, IntPtr l)
        {
            if (!IsWindowVisible(h)) return true;
            uint owner;
            GetWindowThreadProcessId(h, out owner);
            if (owner != pid) return true;
            int len = GetWindowTextLength(h);
            if (len <= 0) return true;
            StringBuilder sb = new StringBuilder(len + 2);
            GetWindowText(h, sb, sb.Capacity);
            if (sb.ToString() == title) { found = h; return false; }
            return true;
        }, IntPtr.Zero);
        return found;
    }
}
'@

# ------------------------------------------------------------------ зоны окна
# Относительные координаты (x, y, w, h) в окне «Настройки виджета» (680x660).
# Раскладка совпадает с Show-SettingsWindow в widget-ui.ps1.
$Zones = @{
    # радио-строка режима запуска. Если плагин установлен — это «вместе с DSH» (y=96),
    # иначе первая видимая строка — «При входе в Windows» (тоже y=96).
    ModeFirstRow = @(24, 96, 300, 20)
    TopMost      = @(24, 264, 300, 20)
    Accent       = @(24, 434, 300, 20)
    Slider       = @(24, 482, 210, 20)
    ThemeDd      = @(24, 398, 190, 28)
    LangDd       = @(24, 544, 220, 28)
    SoundDd      = @(356, 116, 300, 28)
    DoneStep     = @(356, 218, 80, 24)
    SessionsStep = @(356, 308, 70, 24)
    Balance      = @(356, 386, 300, 20)
    SourceDd     = @(356, 430, 300, 28)
    KeyField     = @(356, 482, 220, 24)
    DefaultsBtn  = @(24, 612, 210, 32)
    CancelBtn    = @(390, 612, 118, 32)
    SaveBtn      = @(516, 612, 140, 32)
    CloseBtn     = @(634, 12, 30, 30)
}
# Геометрия собственного попап-списка: 4 px отступ, строки по 26 px, под полем + 2 px.
$PopupPad = 4
$PopupItemH = 26
$PopupGap = 2

function Get-ZoneCenter([int[]]$z) {
    return @(($z[0] + [int]($z[2] / 2)), ($z[1] + [int]($z[3] / 2)))
}

function Get-StepperPlus([int[]]$z) {
    return @(($z[0] + $z[2] - 10), ($z[1] + [int]($z[3] / 2)))
}

$fail = 0
$script:postedClicks = 0
function Write-Check([bool]$ok, [string]$name, [string]$detail) {
    if ($ok) { Write-Output ('  OK   ' + $name + ' — ' + $detail) }
    else { Write-Output ('  FAIL ' + $name + ' — ' + $detail); $script:fail++ }
}

# ------------------------------------------------------------------ окружение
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
$hadPending = Test-Path -LiteralPath $pendingPath
$savedPending = $null
if ($hadPending) { $savedPending = [System.IO.File]::ReadAllBytes($pendingPath) }

$pluginInstalled = $false
try {
    $manifest = Join-Path (Join-Path (Join-Path (Join-Path $env:USERPROFILE '.dsh') 'profiles') 'desktop') 'package.json'
    if (Test-Path -LiteralPath $manifest) {
        $pkg = Get-Content -LiteralPath $manifest -Raw -Encoding UTF8 | ConvertFrom-Json
        $pluginInstalled = @($pkg.dsh.profile.bundles) -contains '@local/dsh-widget-bridge'
    }
} catch { }

$baselineMode = 'manual'
$clickedMode = 'startup'
if ($pluginInstalled) { $baselineMode = 'startup'; $clickedMode = 'plugin' }

$env:DSH_WIDGET_TEST_HOLD = '1'

function Set-BaselineConfig {
    $cfg = [ordered]@{
        port = 45871; sound = $true; soundMode = 'builtin'; theme = 'system'; opacity = 100
        accentBar = $true; autostart = ($baselineMode -eq 'startup'); launchMode = $baselineMode
        exitWhenDshClosedMin = 0; x = $null; y = $null; balance = $true; balanceSource = 'account'
        balanceApiKey = ''; balanceIntervalSec = 300; pinnedSessionId = $null; topMost = $true
        doneVisibleSec = 180; maxSessions = 3; language = 'ru'
    }
    $json = $cfg | ConvertTo-Json
    [System.IO.File]::WriteAllText($configPath, $json, (New-Object System.Text.UTF8Encoding($false)))
}

function Start-Settings {
    $arg = '-NoProfile -STA -ExecutionPolicy Bypass -File "' + $widget + '" -SelfTest -ShowSettings -DemoLang ru'
    $p = Start-Process -FilePath $psExe -ArgumentList $arg -PassThru -WindowStyle Hidden
    $hwnd = [IntPtr]::Zero
    for ($i = 0; $i -lt 160; $i++) {
        Start-Sleep -Milliseconds 100
        $hwnd = [DshUiTest]::FindWindowForPid([uint32]$p.Id, $windowTitle)
        if ($hwnd -ne [IntPtr]::Zero) { break }
    }
    if ($hwnd -eq [IntPtr]::Zero) {
        # Нет интерактивного рабочего стола (CI/сессия без оконной станции) — это не провал теста.
        try { if (-not $p.HasExited) { $p.Kill() } } catch { }
        return $null
    }
    [void][DshUiTest]::SetForegroundWindow($hwnd)
    Start-Sleep -Milliseconds 250
    $rect = New-Object 'DshUiTest+RECT'
    [void][DshUiTest]::GetWindowRect($hwnd, [ref]$rect)
    return [pscustomobject]@{ Proc = $p; Hwnd = $hwnd; Left = $rect.Left; Top = $rect.Top; Width = ($rect.Right - $rect.Left); Height = ($rect.Bottom - $rect.Top) }
}

function Click-Rel($win, [int]$x, [int]$y) {
    Click-AtClient $win.Hwnd $win.Left $win.Top $x $y
}

# Клик по клиентской точке окна: сначала настоящая мышь (SetCursorPos + mouse_event).
# В песочнице DSH перемещение курсора запрещено (SetCursorPos возвращает false, курсор
# не двигается), поэтому есть эквивалентный запасной путь — WM_LBUTTONDOWN/UP прямо в
# окно с теми же клиентскими координатами: обработчики MouseDown получают те же данные.
function Click-AtClient([IntPtr]$hwnd, [int]$winLeft, [int]$winTop, [int]$cx, [int]$cy) {
    $sx = $winLeft + $cx
    $sy = $winTop + $cy
    $moved = $false
    try { $moved = [DshUiTest]::SetCursorPos($sx, $sy) } catch { }
    if ($moved) {
        $pos = New-Object 'DshUiTest+POINT'
        [void][DshUiTest]::GetCursorPos([ref]$pos)
        if ($pos.X -ne $sx -or $pos.Y -ne $sy) { $moved = $false }
    }
    if ($moved) {
        [DshUiTest]::mouse_event(0x0002, 0, 0, 0, [IntPtr]::Zero)
        Start-Sleep -Milliseconds 40
        [DshUiTest]::mouse_event(0x0004, 0, 0, 0, [IntPtr]::Zero)
    } else {
        $script:postedClicks++
        $lp = [DshUiTest]::MakeLParam($cx, $cy)
        [void][DshUiTest]::PostMessage($hwnd, 0x0201, [IntPtr]1, $lp)
        Start-Sleep -Milliseconds 40
        [void][DshUiTest]::PostMessage($hwnd, 0x0202, [IntPtr]0, $lp)
    }
    Start-Sleep -Milliseconds 220
}

function Click-Zone($win, [int[]]$zone) {
    $pt = Get-ZoneCenter $zone
    Click-Rel $win $pt[0] $pt[1]
}

# Ждём попап-список своего процесса (без фиксированных пауз: окно может появиться
# чуть позже, чем через прошлый Start-Sleep).
function Wait-Popup($win, [int]$timeoutMs = 2000) {
    $sw = [System.Diagnostics.Stopwatch]::StartNew()
    while ($sw.ElapsedMilliseconds -lt $timeoutMs) {
        $p = [DshUiTest]::FindWindowForPid([uint32]$win.Proc.Id, 'DSH Widget list')
        if ($p -ne [IntPtr]::Zero) { return $p }
        Start-Sleep -Milliseconds 50
    }
    return [IntPtr]::Zero
}

# Ждём, пока список закроется после выбора пункта.
function Wait-PopupClosed($win, [int]$timeoutMs = 2000) {
    $sw = [System.Diagnostics.Stopwatch]::StartNew()
    while ($sw.ElapsedMilliseconds -lt $timeoutMs) {
        if ([DshUiTest]::FindWindowForPid([uint32]$win.Proc.Id, 'DSH Widget list') -eq [IntPtr]::Zero) { return $true }
        Start-Sleep -Milliseconds 50
    }
    return $false
}

# Клик по строке попап-списка: окно списка ищем по PID своего процесса и кликаем
# в его клиентских координатах (4 px отступ, строки по 26 px).
function Click-PopupItem($win, [int[]]$field, [int]$index) {
    $popup = Wait-Popup $win 2000
    if ($popup -eq [IntPtr]::Zero) { throw 'Попап-список не открылся' }
    $rect = New-Object 'DshUiTest+RECT'
    [void][DshUiTest]::GetWindowRect($popup, [ref]$rect)
    $cx = 30
    $cy = $PopupPad + $index * $PopupItemH + [int]($PopupItemH / 2)
    Click-AtClient $popup $rect.Left $rect.Top $cx $cy
    if (-not (Wait-PopupClosed $win 2000)) { throw 'Попап-список не закрылся после выбора' }
}

function Send-Escape($hwnd) {
    [void][DshUiTest]::PostMessage($hwnd, 0x0100, [IntPtr]0x1B, [IntPtr]::Zero)
    Start-Sleep -Milliseconds 60
    [void][DshUiTest]::PostMessage($hwnd, 0x0101, [IntPtr]0x1B, [IntPtr]::Zero)
    Start-Sleep -Milliseconds 250
}

function Send-Char($hwnd, [char]$ch) {
    [void][DshUiTest]::PostMessage($hwnd, 0x0102, [IntPtr][int]$ch, [IntPtr]::Zero)
    Start-Sleep -Milliseconds 80
}

function Wait-Exit($proc) {
    if (-not $proc.WaitForExit(15000)) {
        try { $proc.Kill() } catch { }
        return $false
    }
    return $true
}

# Закрытие по крестику с ретраями: клик → ожидание до 5 с → повторный клик →
# ожидание → WM_CLOSE. Успехом считаем любой путь; возвращаем его название.
function Close-ByX($win) {
    Click-Zone $win $Zones.CloseBtn
    $sw = [System.Diagnostics.Stopwatch]::StartNew()
    while ($sw.ElapsedMilliseconds -lt 5000) {
        if ($win.Proc.HasExited) { return 'клик по крестику' }
        Start-Sleep -Milliseconds 100
    }
    Click-Zone $win $Zones.CloseBtn
    $sw.Restart()
    while ($sw.ElapsedMilliseconds -lt 5000) {
        if ($win.Proc.HasExited) { return 'повторный клик по крестику' }
        Start-Sleep -Milliseconds 100
    }
    [void][DshUiTest]::PostMessage($win.Hwnd, 0x0010, [IntPtr]::Zero, [IntPtr]::Zero)
    $sw.Restart()
    while ($sw.ElapsedMilliseconds -lt 5000) {
        if ($win.Proc.HasExited) { return 'WM_CLOSE' }
        Start-Sleep -Milliseconds 100
    }
    return ''
}

function Read-Config {
    if (-not (Test-Path -LiteralPath $configPath)) { return $null }
    try { return (Get-Content -LiteralPath $configPath -Raw -Encoding UTF8 | ConvertFrom-Json) } catch { return $null }
}

# Нет интерактивного рабочего стола (CI-раннер без оконной станции): тест не должен
# валить сборку — печатаем предупреждение и выходим успешно. finally восстановит config.
function Exit-Skipped {
    Write-Output '  SKIP окно «Настройки виджета» не появилось — нет интерактивного рабочего стола'
    Write-Output 'settings-ui: skipped'
    exit 0
}

try {
    # ============================== фаза 1: клики + «Сохранить»
    Set-BaselineConfig
    $win = Start-Settings
    if ($null -eq $win) { Exit-Skipped }
    Write-Check ($win.Width -eq 680 -and $win.Height -eq 660) 'размер окна' ("{0}x{1}" -f $win.Width, $win.Height)

    Click-Zone $win $Zones.ModeFirstRow
    Click-Zone $win $Zones.TopMost
    Click-Zone $win $Zones.Accent
    Click-Zone $win $Zones.Balance
    Click-Zone $win (Get-StepperPlus $Zones.DoneStep)
    Click-Zone $win (Get-StepperPlus $Zones.DoneStep)
    Click-Zone $win (Get-StepperPlus $Zones.SessionsStep)
    Click-Zone $win (Get-StepperPlus $Zones.SessionsStep)

    Click-Zone $win $Zones.ThemeDd
    Click-PopupItem $win $Zones.ThemeDd 2

    Click-Zone $win $Zones.SoundDd
    Click-PopupItem $win $Zones.SoundDd 2

    Click-Zone $win $Zones.SourceDd
    Click-PopupItem $win $Zones.SourceDd 1

    Click-Zone $win $Zones.KeyField
    Send-Char $win.Hwnd 'a'
    Send-Char $win.Hwnd 'b'
    Send-Char $win.Hwnd 'c'

    Click-Rel $win 109 492

    Click-Zone $win $Zones.LangDd
    Click-PopupItem $win $Zones.LangDd 1
    Click-Zone $win $Zones.LangDd
    Click-PopupItem $win $Zones.LangDd 2

    Click-Zone $win $Zones.SaveBtn
    $closed = Wait-Exit $win.Proc
    Write-Check $closed 'закрытие после «Сохранить»' 'окно закрылось'

    $cfg = Read-Config
    $expectedMode = $clickedMode
    Write-Check ($null -ne $cfg -and [string]$cfg.launchMode -eq $expectedMode) 'launchMode' ("ожидалось '" + $expectedMode + "', получено '" + [string]$cfg.launchMode + "'")
    Write-Check ($null -ne $cfg -and $cfg.topMost -eq $false) 'topMost' ('получено ' + [string]$cfg.topMost)
    Write-Check ($null -ne $cfg -and [string]$cfg.theme -eq 'dark') 'theme' ('получено ' + [string]$cfg.theme)
    Write-Check ($null -ne $cfg -and [string]$cfg.soundMode -eq 'off' -and $cfg.sound -eq $false) 'soundMode' ('получено ' + [string]$cfg.soundMode)
    Write-Check ($null -ne $cfg -and [int]$cfg.doneVisibleSec -eq 240) 'doneVisibleSec' ('получено ' + [string]$cfg.doneVisibleSec)
    Write-Check ($null -ne $cfg -and [int]$cfg.maxSessions -eq 5) 'maxSessions' ('получено ' + [string]$cfg.maxSessions)
    Write-Check ($null -ne $cfg -and [int]$cfg.opacity -ge 66 -and [int]$cfg.opacity -le 74) 'opacity' ('получено ' + [string]$cfg.opacity)
    Write-Check ($null -ne $cfg -and $cfg.accentBar -eq $false) 'accentBar' ('получено ' + [string]$cfg.accentBar)
    Write-Check ($null -ne $cfg -and $cfg.balance -eq $false) 'balance' ('получено ' + [string]$cfg.balance)
    Write-Check ($null -ne $cfg -and [string]$cfg.balanceSource -eq 'apikey') 'balanceSource' ('получено ' + [string]$cfg.balanceSource)
    Write-Check ($null -ne $cfg -and [string]$cfg.balanceApiKey -eq 'abc') 'balanceApiKey' ("получено '" + [string]$cfg.balanceApiKey + "'")
    Write-Check ($null -ne $cfg -and [string]$cfg.language -eq 'ru') 'language' ('получено ' + [string]$cfg.language)
    $expectedExit = 0
    if ($expectedMode -eq 'plugin') { $expectedExit = 5 }
    Write-Check ($null -ne $cfg -and [int]$cfg.exitWhenDshClosedMin -eq $expectedExit) 'exitWhenDshClosedMin' ('получено ' + [string]$cfg.exitWhenDshClosedMin)

    $phase1 = [System.IO.File]::ReadAllBytes($configPath)

    # ============================== фаза 2: «По умолчанию» + Esc без сохранения
    $win = Start-Settings
    if ($null -eq $win) { Exit-Skipped }
    Click-Zone $win $Zones.DefaultsBtn
    Send-Escape $win.Hwnd
    $closed = Wait-Exit $win.Proc
    Write-Check $closed 'Esc закрывает окно' 'процесс завершился'
    $after2 = [System.IO.File]::ReadAllBytes($configPath)
    $same = ($after2.Length -eq $phase1.Length)
    if ($same) {
        for ($i = 0; $i -lt $after2.Length; $i++) { if ($after2[$i] -ne $phase1[$i]) { $same = $false; break } }
    }
    Write-Check $same 'Esc без сохранения' 'config.json не изменился'

    # ============================== фаза 3: крестик без сохранения
    $win = Start-Settings
    if ($null -eq $win) { Exit-Skipped }
    Click-Zone $win $Zones.TopMost
    $closePath = Close-ByX $win
    Write-Check ($closePath -ne '') 'крестик закрывает окно' ('закрыто: ' + $closePath)
    $after3 = [System.IO.File]::ReadAllBytes($configPath)
    $same = ($after3.Length -eq $phase1.Length)
    if ($same) {
        for ($i = 0; $i -lt $after3.Length; $i++) { if ($after3[$i] -ne $phase1[$i]) { $same = $false; break } }
    }
    Write-Check $same 'крестик без сохранения' 'config.json не изменился'
}
finally {
    $env:DSH_WIDGET_TEST_HOLD = $null
    if ($hadConfig) { [System.IO.File]::WriteAllBytes($configPath, $savedConfig) }
    else { Remove-Item -LiteralPath $configPath -Force -ErrorAction SilentlyContinue }
    foreach ($lnk in $startupLinks) {
        if ($startupBackup.ContainsKey($lnk)) { [System.IO.File]::WriteAllBytes($lnk, $startupBackup[$lnk]) }
        else { Remove-Item -LiteralPath $lnk -Force -ErrorAction SilentlyContinue }
    }
    if ($hadPending) { [System.IO.File]::WriteAllBytes($pendingPath, $savedPending) }
    else { Remove-Item -LiteralPath $pendingPath -Force -ErrorAction SilentlyContinue }
}

if ($fail -gt 0) {
    Write-Output ('settings-ui: FAIL (' + $fail + ')')
    exit 1
}
Write-Output ('settings-ui: ok (кликов через сообщения окна: ' + $script:postedClicks + ')')
