#requires -Version 5.1
<#
    DSH Widget — виджет состояния DeepSeek Harness для Windows 10/11.

    Показывает, чем занят агент прямо сейчас (думает / выполняет команду / ждёт ответа),
    сколько идёт ход и сколько шагов сделано, а когда работа закончена — присылает
    всплывающее уведомление.

    Данные берутся из локального движка widget-engine.js (порт по умолчанию 45871),
    который читает журналы сессий ~/.dsh/sessions и ничего не меняет в самом DSH.

    Запуск: см. start-widget.vbs / install.ps1
#>

[CmdletBinding()]
param(
    [int]$Port = 0,
    [switch]$SelfTest,
    [switch]$ShowSettings,
    [switch]$ShowAbout,
    [switch]$SettingsSave,
    [ValidateSet('working', 'thinking', 'done', 'waiting', 'approval', 'error', 'idle', 'subagents', 'list', 'many', 'six', 'empty', 'offline')]
    [string]$Demo = '',
    [ValidateSet('', 'system', 'light', 'dark')]
    [string]$DemoTheme = '',
    [ValidateSet('', 'en', 'ru', 'zh-CN')]
    [string]$DemoLang = ''
)

$ErrorActionPreference = 'Stop'
$scriptDir = Split-Path -Parent $MyInvocation.MyCommand.Path
$script:configPath = Join-Path $scriptDir 'config.json'
$script:enginePath = Join-Path $scriptDir 'widget-engine.js'
$script:appVersion = '1.0.12'
$versionFile = Join-Path $scriptDir 'VERSION'
if (Test-Path -LiteralPath $versionFile) {
    try {
        $fileVersion = (Get-Content -LiteralPath $versionFile -Raw -Encoding UTF8).Trim()
        if ($fileVersion) { $script:appVersion = $fileVersion }
    } catch { }
}
$script:author = 'Муратов Михаил'
# Заполним, когда появится доступ к GitHub (и будет известен точный URL репозитория).
$script:repoUrl = 'https://github.com/MuratovMikhail/dsh-widget'

function Write-WidgetLog([string]$message) {
    try {
        $path = Join-Path $scriptDir 'widget.log'
        # Не даём логу расти без предела: после 256 КБ начинаем новый файл.
        if (Test-Path -LiteralPath $path) {
            if ((Get-Item -LiteralPath $path).Length -gt 262144) {
                Move-Item -LiteralPath $path -Destination ($path + '.1') -Force -ErrorAction SilentlyContinue
            }
        }
        $line = (Get-Date).ToString('HH:mm:ss') + ' ' + $message
        Add-Content -LiteralPath $path -Value $line -ErrorAction SilentlyContinue
    } catch { }
}

# ------------------------------------------------------------------ конфиг

$defaults = [ordered]@{
    port               = 45871
    sound              = $true
    soundMode          = 'builtin'
    theme              = 'system'
    opacity            = 100
    accentBar          = $true
    autostart          = $false
    launchMode         = ''
    exitWhenDshClosedMin = 10
    x                  = $null
    y                  = $null
    balance            = $true
    balanceSource      = 'account'
    balanceApiKey      = ''
    balanceIntervalSec = 300
    pinnedSessionId    = $null
    topMost            = $true
    doneVisibleSec     = 180
    maxSessions        = 3
    language           = 'auto'
}

$script:config = [ordered]@{}
foreach ($k in $defaults.Keys) { $script:config[$k] = $defaults[$k] }
if (Test-Path -LiteralPath $script:configPath) {
    try {
        $loaded = Get-Content -LiteralPath $script:configPath -Raw -Encoding UTF8 | ConvertFrom-Json
        foreach ($k in $defaults.Keys) {
            if ($null -ne $loaded.$k) { $script:config[$k] = $loaded.$k }
        }
    } catch { }
}
if ($Port -gt 0) { $script:config.port = $Port }
$script:port = [int]$script:config.port

function Save-Config {
    try {
        # $script:config содержит только ключи из $defaults, поэтому мусор из старых версий в файл не попадает.
        $json = $script:config | ConvertTo-Json -Depth 4
        [System.IO.File]::WriteAllText($script:configPath, $json, (New-Object System.Text.UTF8Encoding($false)))
    } catch { }
}

# ------------------------------------------------------------------ язык
# Строки UI переведены по исходному русскому тексту. Так проще не разъехаться
# с уже существующим интерфейсом; en.json/zh-CN.json — словари «русский → перевод».

$script:localeDir = Join-Path $scriptDir 'locale'

function Resolve-UiLanguage([string]$value) {
    if ($value -in @('en', 'ru', 'zh-CN')) { return $value }
    $name = ''
    try { $name = [System.Globalization.CultureInfo]::CurrentUICulture.Name } catch { }
    if ($name -match '^ru') { return 'ru' }
    # Традиционный китайский намеренно не подхватываем: перевода zh-TW нет.
    if ($name -match '^zh-(CN|Hans|SG)') { return 'zh-CN' }
    return 'en'
}

function Read-LocaleMap([string]$code) {
    $map = @{}
    $path = Join-Path $script:localeDir ($code + '.json')
    if (-not (Test-Path -LiteralPath $path)) { return $map }
    try {
        $obj = Get-Content -LiteralPath $path -Raw -Encoding UTF8 | ConvertFrom-Json
        foreach ($p in $obj.PSObject.Properties) { $map[[string]$p.Name] = [string]$p.Value }
    } catch { }
    return $map
}

$script:language = Resolve-UiLanguage $(if ($DemoLang) { $DemoLang } else { [string]$script:config.language })
$script:localeMap = Read-LocaleMap $script:language
$script:fallbackMap = if ($script:language -ne 'en') { Read-LocaleMap 'en' } else { @{} }

function T([string]$text) {
    if (-not $text) { return $text }
    $value = $text
    if ($script:localeMap.ContainsKey($text)) {
        $value = [string]$script:localeMap[$text]
    } elseif ($script:language -ne 'ru' -and $script:fallbackMap.ContainsKey($text)) {
        $value = [string]$script:fallbackMap[$text]
    }
    if ($args.Count -gt 0) {
        try { return [string]::Format($value, $args) } catch { return $value }
    }
    return $value
}

# ------------------------------------------------------------------ Win32 / WinForms

Add-Type -AssemblyName System.Windows.Forms
Add-Type -AssemblyName System.Drawing
Add-Type -AssemblyName Microsoft.VisualBasic
[System.Windows.Forms.Application]::EnableVisualStyles()

if (-not ('DshCardForm' -as [type])) {
    Add-Type -ReferencedAssemblies 'System.Windows.Forms', 'System.Drawing' -TypeDefinition @'
using System;
using System.Drawing;
using System.Windows.Forms;
using System.Runtime.InteropServices;

public class DshCardForm : Form
{
    public DshCardForm()
    {
        this.DoubleBuffered = true;
        this.SetStyle(
            ControlStyles.OptimizedDoubleBuffer |
            ControlStyles.AllPaintingInWmPaint |
            ControlStyles.UserPaint |
            ControlStyles.Opaque |
            ControlStyles.ResizeRedraw,
            true);
        this.FormBorderStyle = FormBorderStyle.None;
        this.ShowInTaskbar = false;
        this.TopMost = true;
        this.StartPosition = FormStartPosition.Manual;
        this.MinimizeBox = false;
        this.MaximizeBox = false;
        this.Text = "DeepSeek Harness";
        this.AutoScaleMode = AutoScaleMode.None;
    }

    // Стиль Opaque отключает стандартную заливку фона: иначе WinForms на мгновение
    // рисует окно белым, прежде чем отработает наш Paint.
    protected override void OnPaintBackground(PaintEventArgs e)
    {
        e.Graphics.Clear(this.BackColor);
    }
}

public static class DshNative
{
    [DllImport("user32.dll")] public static extern bool SetForegroundWindow(IntPtr hWnd);
    [DllImport("user32.dll")] public static extern bool ShowWindowAsync(IntPtr hWnd, int nCmdShow);
    [DllImport("user32.dll")] public static extern bool SetProcessDPIAware();
    [DllImport("user32.dll")] public static extern IntPtr GetForegroundWindow();
    [DllImport("user32.dll")] public static extern uint GetWindowThreadProcessId(IntPtr hWnd, out uint processId);
    [DllImport("user32.dll", CharSet = CharSet.Unicode)] public static extern int GetWindowText(IntPtr hWnd, System.Text.StringBuilder text, int count);
    [DllImport("user32.dll", CharSet = CharSet.Unicode)] public static extern int GetWindowTextLength(IntPtr hWnd);
    [DllImport("dwmapi.dll", PreserveSig = true)] public static extern int DwmSetWindowAttribute(IntPtr hwnd, int attr, ref int value, int size);

    public delegate bool EnumWindowsProc(IntPtr hWnd, IntPtr lParam);
    [DllImport("user32.dll")] public static extern bool EnumWindows(EnumWindowsProc callback, IntPtr lParam);
    [DllImport("user32.dll")] public static extern bool IsWindowVisible(IntPtr hWnd);
    [DllImport("user32.dll")] public static extern bool IsIconic(IntPtr hWnd);
    [DllImport("user32.dll")] public static extern bool BringWindowToTop(IntPtr hWnd);
    [DllImport("user32.dll")] public static extern bool SetWindowPos(IntPtr hWnd, IntPtr after, int x, int y, int cx, int cy, uint flags);
    [DllImport("user32.dll")] public static extern void keybd_event(byte key, byte scan, uint flags, UIntPtr extra);
    [DllImport("user32.dll")] public static extern bool AttachThreadInput(uint attach, uint attachTo, bool attachFlag);
    [DllImport("user32.dll")] public static extern void SwitchToThisWindow(IntPtr hWnd, bool altTab);
    [DllImport("kernel32.dll")] public static extern uint GetCurrentThreadId();
    [DllImport("user32.dll")] public static extern bool ReleaseCapture();
    [DllImport("user32.dll")] public static extern IntPtr SendMessage(IntPtr hWnd, int msg, IntPtr wParam, IntPtr lParam);
    [DllImport("shell32.dll", CharSet = CharSet.Unicode)] public static extern int SetCurrentProcessExplicitAppUserModelID(string appId);

    // Перетаскивание безрамочного окна за любую его точку.
    public static void BeginDrag(IntPtr h)
    {
        ReleaseCapture();
        SendMessage(h, 0xA1, new IntPtr(2), IntPtr.Zero); // WM_NCLBUTTONDOWN, HTCAPTION
    }

    // Windows не даёт чужому процессу забрать фокус: пробуем несколько известных обходов.
    public static bool ForceForeground(IntPtr h)
    {
        if (h == IntPtr.Zero) return false;
        try
        {
            if (IsIconic(h)) ShowWindowAsync(h, 9);
            SetWindowPos(h, new IntPtr(0), 0, 0, 0, 0, 0x0001 | 0x0002 | 0x0040); // NOSIZE|NOMOVE|SHOWWINDOW
            if (SetForegroundWindow(h) && GetForegroundWindow() == h) return true;

            uint pid;
            uint targetThread = GetWindowThreadProcessId(h, out pid);
            uint me = GetCurrentThreadId();
            bool attached = AttachThreadInput(me, targetThread, true);
            try
            {
                BringWindowToTop(h);
                SetForegroundWindow(h);
            }
            finally
            {
                if (attached) AttachThreadInput(me, targetThread, false);
            }
            if (GetForegroundWindow() == h) return true;

            // имитация нажатия Alt снимает «замок» фокуса
            keybd_event(0x12, 0, 0, UIntPtr.Zero);
            keybd_event(0x12, 0, 2, UIntPtr.Zero);
            SetForegroundWindow(h);
            if (GetForegroundWindow() == h) return true;

            SwitchToThisWindow(h, true);
            return GetForegroundWindow() == h;
        }
        catch
        {
            return false;
        }
    }

    // Ищет видимое окно, чей заголовок заканчивается суффиксом и содержит фрагмент.
    public static IntPtr FindWindowByTitle(string suffix, string contains)
    {
        IntPtr found = IntPtr.Zero;
        EnumWindows(delegate (IntPtr h, IntPtr l)
        {
            if (!IsWindowVisible(h)) return true;
            int len = GetWindowTextLength(h);
            if (len <= 0) return true;
            System.Text.StringBuilder sb = new System.Text.StringBuilder(len + 2);
            GetWindowText(h, sb, sb.Capacity);
            string title = sb.ToString();
            if (suffix != null && !title.EndsWith(suffix, StringComparison.OrdinalIgnoreCase)) return true;
            if (contains != null && title.IndexOf(contains, StringComparison.OrdinalIgnoreCase) < 0) return true;
            found = h;
            return false;
        }, IntPtr.Zero);
        return found;
    }

    // Список окон, в заголовке которых есть «DeepSeek Harness»: "hwnd|visible|title".
    // Нужен, чтобы UI сам решал, какое окно подходит, и мог залогировать кандидатов.
    public static string[] ListDshWindows()
    {
        System.Collections.Generic.List<string> list = new System.Collections.Generic.List<string>();
        EnumWindows(delegate (IntPtr h, IntPtr l)
        {
            int len = GetWindowTextLength(h);
            if (len <= 0) return true;
            System.Text.StringBuilder sb = new System.Text.StringBuilder(len + 2);
            GetWindowText(h, sb, sb.Capacity);
            string title = sb.ToString();
            if (title.IndexOf("DeepSeek Harness", StringComparison.OrdinalIgnoreCase) < 0) return true;
            list.Add(h.ToInt64().ToString() + "|" + (IsWindowVisible(h) ? "1" : "0") + "|" + title);
            return true;
        }, IntPtr.Zero);
        return list.ToArray();
    }
    [DllImport("gdi32.dll")] public static extern IntPtr CreateRoundRectRgn(int left, int top, int right, int bottom, int width, int height);
    [DllImport("gdi32.dll")] public static extern bool DeleteObject(IntPtr hObject);
    [DllImport("user32.dll")] public static extern int SetWindowRgn(IntPtr hwnd, IntPtr region, bool redraw);

    // Скругление углов средствами DWM есть только в Windows 11.
    // Возвращает true, если система сама скруглила окно.
    public static bool RoundCorners(IntPtr hwnd)
    {
        try
        {
            // DWMWCP_ROUND появился только в Windows 11 (build 22000). На Windows 10
            // атрибут может вернуть успех, но окно останется квадратным — тогда нужен
            // запасной путь через SetWindowRgn.
            if (Environment.OSVersion.Version.Build < 22000) return false;

            int pref = 2; // DWMWCP_ROUND
            int hr = DwmSetWindowAttribute(hwnd, 33, ref pref, sizeof(int));
            if (hr == 0) return true;

            int legacy = 2; // DWMWA_USE_IMMERSIVE_DARK_MODE на старых сборках
            DwmSetWindowAttribute(hwnd, 20, ref legacy, sizeof(int));
            return false;
        }
        catch
        {
            return false;
        }
    }

    // Скругление окна регионом. Основной путь: в отличие от DWM, регион не делает
    // окно прозрачным для композитора, поэтому GDI-текст сохраняет ClearType.
    // Возвращает true, если система приняла регион (SetWindowRgn != 0).
    public static bool ApplyRoundRegion(IntPtr hwnd, int width, int height, int radius)
    {
        IntPtr rgn = IntPtr.Zero;
        try
        {
            rgn = CreateRoundRectRgn(0, 0, width + 1, height + 1, radius, radius);
            if (SetWindowRgn(hwnd, rgn, true) != 0) return true;
            // При ошибке SetWindowRgn регион не забирает — иначе утечёт GDI-объект.
            DeleteObject(rgn);
            return false;
        }
        catch
        {
            if (rgn != IntPtr.Zero) DeleteObject(rgn);
            return false;
        }
    }
}

// Тёмное оформление выпадающих списков: системный белый фон здесь не годится.
public class DshDarkColorTable : ProfessionalColorTable
{
    static readonly Color Bg = Color.FromArgb(255, 29, 30, 34);
    static readonly Color Hover = Color.FromArgb(255, 45, 48, 56);
    public override Color ToolStripDropDownBackground { get { return Bg; } }
    public override Color ImageMarginGradientBegin { get { return Bg; } }
    public override Color ImageMarginGradientMiddle { get { return Bg; } }
    public override Color ImageMarginGradientEnd { get { return Bg; } }
    public override Color MenuItemSelected { get { return Hover; } }
    public override Color MenuItemBorder { get { return Hover; } }
    public override Color MenuBorder { get { return Color.FromArgb(255, 58, 61, 70); } }
}

public class DshDarkMenuRenderer : ToolStripProfessionalRenderer
{
    public DshDarkMenuRenderer() : base(new DshDarkColorTable()) { }
    protected override void OnRenderItemText(ToolStripItemTextRenderEventArgs e)
    {
        e.TextColor = Color.FromArgb(255, 230, 232, 238);
        base.OnRenderItemText(e);
    }
}
'@
}

# Не объявляем процесс DPI-aware: геометрия виджета фиксированная (328 px), и при
# масштабе 125–150 % системное масштабирование Windows надёжнее, чем обрезанный текст.
# На 100 % разницы нет; на остальных масштабах карточка чуть мягче, но не ломается.
# try { [DshNative]::SetProcessDPIAware() | Out-Null } catch { }
try { [DshNative]::SetCurrentProcessExplicitAppUserModelID('DSH.Widget') | Out-Null } catch { }

# ------------------------------------------------------------------ однократный запуск

$createdNew = $false
$script:mutex = New-Object System.Threading.Mutex($true, 'Local\DshWidgetUi', [ref]$createdNew)
if (-not $createdNew) {
    if (-not $SelfTest) { Write-WidgetLog 'уже запущен: второй экземпляр выходит'; return }
}

# ------------------------------------------------------------------ поиск Node и движка

# Аккуратный выход: гасим движок, убираем иконку и файл состояния.
function Exit-Widget {
    try { if ($script:engineProc -and -not $script:engineProc.HasExited) { $script:engineProc.Kill() } } catch { }
    try { $tray.Visible = $false; $tray.Dispose() } catch { }
    Remove-RuntimeState
    try { $form.Close() } catch { }
    [System.Windows.Forms.Application]::Exit()
}

function Restart-Widget {
    try {
        $helper = Join-Path $scriptDir 'tools\restart-widget.ps1'
        if (Test-Path -LiteralPath $helper) {
            Start-Process -FilePath 'powershell.exe' -ArgumentList @('-NoProfile', '-ExecutionPolicy', 'Bypass', '-File', ('"' + $helper + '"')) -WindowStyle Hidden | Out-Null
        } else {
            Start-Process -FilePath 'wscript.exe' -ArgumentList ('"' + (Join-Path $scriptDir 'start-widget.vbs') + '"') | Out-Null
        }
    } catch { }
    Exit-Widget
}
function Get-NodePath {
    $candidates = @(
        (Join-Path $env:LOCALAPPDATA 'Programs\DeepSeek Harness\resources\runtime\primary-runtime\dependencies\node\bin\node.exe'),
        (Join-Path $env:USERPROFILE '.dsh\dsh-runtimes\dsh-primary-runtime\dependencies\node\bin\node.exe')
    )
    foreach ($c in $candidates) {
        if (Test-Path -LiteralPath $c) { return $c }
    }
    $cmd = Get-Command node.exe -ErrorAction SilentlyContinue
    if ($cmd) { return $cmd.Source }
    return $null
}

$script:nodePath = Get-NodePath
$script:engineProc = $null

function Test-Engine {
    $wc = $null
    try {
        $wc = New-Object System.Net.WebClient
        $wc.Proxy = $null
        $wc.Encoding = [System.Text.Encoding]::UTF8
        $raw = $wc.DownloadString("http://127.0.0.1:$($script:port)/health")
        return ($raw -match '"ok"\s*:\s*true')
    } catch { return $false } finally { if ($wc) { $wc.Dispose() } }
}

function Start-Engine {
    if (-not $script:nodePath) { return $false }
    if ($script:engineProc -and -not $script:engineProc.HasExited) { return $true }
    try {
        $psi = New-Object System.Diagnostics.ProcessStartInfo
        $psi.FileName = $script:nodePath
        $psi.Arguments = '"' + $script:enginePath + '" --port ' + $script:port + ' --parent-pid ' + $PID
        $psi.WorkingDirectory = $scriptDir
        $psi.UseShellExecute = $false
        $psi.CreateNoWindow = $true
        $psi.WindowStyle = [System.Diagnostics.ProcessWindowStyle]::Hidden
        $script:engineProc = [System.Diagnostics.Process]::Start($psi)
        Start-Sleep -Milliseconds 400
        $ok = Test-Engine
        if (-not $ok -and $script:engineProc.HasExited) {
            Write-WidgetLog ('engine exit code ' + $script:engineProc.ExitCode + ' (node ' + $script:nodePath + ')')
        }
        return $ok
    } catch { return $false }
}

# Демо-снимкам движок не нужен: не плодим node.exe на каждый кадр превью.
if (-not ($SelfTest -and ($Demo -or $ShowSettings))) {
    if (-not (Test-Engine)) { Start-Engine | Out-Null }
}

# ------------------------------------------------------------------ шрифты и цвета

function Get-FirstFont([string[]]$names, [single]$size, $style) {
    $installed = (New-Object System.Drawing.Text.InstalledFontCollection).Families | ForEach-Object { $_.Name }
    foreach ($n in $names) {
        if ($installed -contains $n) { return New-Object System.Drawing.Font($n, $size, $style) }
    }
    return New-Object System.Drawing.Font('Segoe UI', $size, $style)
}

$uiFontNames = @('Segoe UI Variable Small Text', 'Segoe UI Variable Text', 'Segoe UI')
$statusFontNames = @('Segoe UI Variable Display', 'Segoe UI Semibold', 'Segoe UI')
if ($script:language -eq 'zh-CN') {
    $uiFontNames = @('Microsoft YaHei UI', 'Microsoft YaHei') + $uiFontNames
    $statusFontNames = @('Microsoft YaHei UI', 'Microsoft YaHei') + $statusFontNames
}
$script:fontLabel  = Get-FirstFont $uiFontNames 7.5 ([System.Drawing.FontStyle]::Regular)
$script:fontTitle  = Get-FirstFont $uiFontNames 9.5 ([System.Drawing.FontStyle]::Regular)
$script:fontStatus = Get-FirstFont $statusFontNames 14 ([System.Drawing.FontStyle]::Bold)
$script:fontDetail = Get-FirstFont $uiFontNames 8.5 ([System.Drawing.FontStyle]::Regular)
try {
    $script:fontGear = New-Object System.Drawing.Font('Segoe MDL2 Assets', 16, [System.Drawing.FontStyle]::Regular, [System.Drawing.GraphicsUnit]::Pixel)
} catch {
    $script:fontGear = Get-FirstFont @('Segoe UI Symbol', 'Segoe UI') 12 ([System.Drawing.FontStyle]::Regular)
}
$script:gearFormat = New-Object System.Drawing.StringFormat
$script:gearFormat.Alignment = [System.Drawing.StringAlignment]::Center
$script:gearFormat.LineAlignment = [System.Drawing.StringAlignment]::Center

# ------------------------------------------------------------------ состояние запуска

# runtime.json нужен внешним скриптам (остановка, удаление), чтобы гасить именно наши процессы.
function Save-RuntimeState {
    try {
        $state = [ordered]@{ ui = $PID; engine = $null; started = (Get-Date).ToString('o') }
        if ($script:engineProc -and -not $script:engineProc.HasExited) { $state.engine = $script:engineProc.Id }
        $json = $state | ConvertTo-Json
        [System.IO.File]::WriteAllText((Join-Path $scriptDir 'runtime.json'), $json, (New-Object System.Text.UTF8Encoding($false)))
    } catch { }
}

function Remove-RuntimeState {
    try { Remove-Item -LiteralPath (Join-Path $scriptDir 'runtime.json') -Force -ErrorAction SilentlyContinue } catch { }
}

# ------------------------------------------------------------------ тема

$script:palettes = @{
    dark  = @{
        bg = @(21, 23, 28); hover = @(26, 29, 35); border = @(44, 48, 58)
        text = @(232, 234, 237); muted = @(148, 155, 166); dim = @(110, 117, 128)
        track = @(38, 42, 51); field = @(32, 36, 44); button = @(44, 48, 58)
        working = @(76, 141, 255); subagents = @(150, 128, 255); waiting = @(255, 176, 32)
        done = @(52, 199, 89); error = @(255, 107, 107); idle = @(110, 117, 128)
    }
    light = @{
        bg = @(246, 247, 249); hover = @(240, 242, 246); border = @(212, 216, 224)
        text = @(26, 29, 35); muted = @(88, 95, 108); dim = @(128, 135, 148)
        track = @(224, 227, 233); field = @(255, 255, 255); button = @(234, 236, 240)
        working = @(41, 98, 214); subagents = @(112, 84, 224); waiting = @(190, 128, 16)
        done = @(26, 150, 66); error = @(198, 40, 40); idle = @(128, 135, 148)
    }
}

function Get-SystemAccentColor {
    # Официальный источник — UISettings (WinRT): ровно то значение, что Windows считает акцентом.
    try {
        if (-not $script:uiSettings) {
            $script:uiSettingsType = [Windows.UI.ViewManagement.UISettings, Windows.UI.ViewManagement, ContentType = WindowsRuntime]
            $script:uiColorType = [Windows.UI.ViewManagement.UIColorType, Windows.UI.ViewManagement, ContentType = WindowsRuntime]
            $script:uiSettings = [Activator]::CreateInstance($script:uiSettingsType)
        }
        $c = $script:uiSettings.GetColorValue($script:uiColorType::Accent)
        return [System.Drawing.Color]::FromArgb(255, [int]$c.R, [int]$c.G, [int]$c.B)
    } catch { }
    # Запасные пути: DWM AccentColor (0xAABBGGRR), затем классический цвет выделения.
    try {
        $v = Get-ItemProperty -Path 'HKCU:\Software\Microsoft\Windows\DWM' -Name AccentColor -ErrorAction Stop
        $n = [uint32]$v.AccentColor
        return [System.Drawing.Color]::FromArgb(255, [int]($n -band 0xFF), [int](($n -shr 8) -band 0xFF), [int](($n -shr 16) -band 0xFF))
    } catch { }
    try {
        $c = Get-ItemProperty -Path 'HKCU:\Control Panel\Colors' -Name Hilight -ErrorAction Stop
        $parts = ([string]$c.Hilight).Split(' ') | Where-Object { $_ -ne '' }
        if ($parts.Count -eq 3) {
            return [System.Drawing.Color]::FromArgb(255, [int]$parts[0], [int]$parts[1], [int]$parts[2])
        }
    } catch { }
    return $null
}

function Get-SystemTheme {
    try {
        $v = Get-ItemProperty -Path 'HKCU:\Software\Microsoft\Windows\CurrentVersion\Themes\Personalize' -Name AppsUseLightTheme -ErrorAction Stop
        if ([int]$v.AppsUseLightTheme -eq 1) { return 'light' }
        return 'dark'
    } catch {
        return 'dark'
    }
}

# 'system' | 'light' | 'dark' из конфига -> фактическая тема
function Get-EffectiveTheme {
    $mode = [string]$script:config.theme
    if ($mode -eq 'light' -or $mode -eq 'dark') { return $mode }
    return (Get-SystemTheme)
}

# --- контраст акцента: акцент Windows бывает пастельным/серым, а название и спиннер
# должны читаться на фоне карточки в любой теме.

function Get-RelativeLuminance([System.Drawing.Color]$c) {
    $linear = {
        param([double]$v)
        $s = $v / 255.0
        if ($s -le 0.03928) { return ($s / 12.92) }
        return [math]::Pow((($s + 0.055) / 1.055), 2.4)
    }
    $r = & $linear $c.R
    $g = & $linear $c.G
    $b = & $linear $c.B
    return (0.2126 * $r + 0.7152 * $g + 0.0722 * $b)
}

function Get-ContrastRatio([System.Drawing.Color]$a, [System.Drawing.Color]$b) {
    $la = Get-RelativeLuminance $a
    $lb = Get-RelativeLuminance $b
    $hi = [math]::Max($la, $lb)
    $lo = [math]::Min($la, $lb)
    return (($hi + 0.05) / ($lo + 0.05))
}

function Mix-Color([System.Drawing.Color]$a, [System.Drawing.Color]$b, [double]$t) {
    return [System.Drawing.Color]::FromArgb(
        255,
        [int][math]::Round($a.R + ($b.R - $a.R) * $t),
        [int][math]::Round($a.G + ($b.G - $a.G) * $t),
        [int][math]::Round($a.B + ($b.B - $a.B) * $t))
}

# Подмешивает белый/чёрный, пока контраст с фоном не достигнет target.
function Get-ReadableAccent([System.Drawing.Color]$accent, [System.Drawing.Color]$bg, [double]$target) {
    if ((Get-ContrastRatio $accent $bg) -ge $target) { return $accent }
    $toward = if ((Get-RelativeLuminance $bg) -lt 0.5) {
        [System.Drawing.Color]::White
    } else {
        [System.Drawing.Color]::Black
    }
    for ($i = 1; $i -le 10; $i++) {
        $candidate = Mix-Color $accent $toward ($i / 10.0)
        if ((Get-ContrastRatio $candidate $bg) -ge $target) { return $candidate }
    }
    return $toward
}

function Set-ThemePalette([string]$theme) {
    $p = $script:palettes[$theme]
    if (-not $p) { $p = $script:palettes['dark']; $theme = 'dark' }

    $rgb = { param($a) [System.Drawing.Color]::FromArgb(255, $a[0], $a[1], $a[2]) }
    $script:theme = $theme
    $script:clrBg      = & $rgb $p.bg
    $script:clrBgHover = & $rgb $p.hover
    $script:clrBorder  = & $rgb $p.border
    $script:clrText    = & $rgb $p.text
    $script:clrMuted   = & $rgb $p.muted
    $script:clrDim     = & $rgb $p.dim
    $script:clrTrack   = & $rgb $p.track
    $script:clrField   = & $rgb $p.field
    $script:clrButton  = & $rgb $p.button
    $script:accentByState = @{
        working   = & $rgb $p.working
        subagents = & $rgb $p.subagents
        waiting   = & $rgb $p.waiting
        done      = & $rgb $p.done
        error     = & $rgb $p.error
        idle      = & $rgb $p.idle
        stale     = & $rgb $p.idle
        offline   = & $rgb $p.idle
    }

    # В режиме контрастных цветов Windows и при включённом акценте красим рабочие
    # состояния, спиннер и название сессии системным акцентом.
    $script:highContrast = [bool][System.Windows.Forms.SystemInformation]::HighContrast
    $useAccent = $script:highContrast -or [bool]$script:config.accentBar
    $script:accentColor = $null
    $script:accentSpinner = $script:accentByState['working']
    $script:clrTitle = $script:clrMuted
    if ($useAccent) {
        $accent = Get-SystemAccentColor
        if ($accent) {
            $script:accentColor = $accent
            # Спиннеру достаточно 3:1, названию (мелкий текст) — 4.5:1.
            $script:accentSpinner = Get-ReadableAccent $accent $script:clrBg 3.0
            $script:clrTitle = Get-ReadableAccent $accent $script:clrBg 4.5
            $script:accentByState['working'] = $script:accentSpinner
        }
    }
}

Set-ThemePalette (Get-EffectiveTheme)


# ------------------------------------------------------------------ состояние

$script:snap = $null
$script:engineOk = $false
$script:dshRunning = $true
$script:lastDshCheck = [DateTime]::MinValue
$script:lastThemeCheck = [DateTime]::MinValue
$script:lastSnapAt = Get-Date
$script:startedAtMs = [DateTimeOffset]::UtcNow.ToUnixTimeMilliseconds()
$script:lastCompletionAt = 0
$script:completionSeen = $false
$script:lastDshTitle = ''
$script:lastDshTitleAt = [DateTime]::MinValue
$script:lastBusyAt = Get-Date
$script:emptySince = $null
$script:dshGoneSince = $null
$script:anim = 0
$script:hoverRow = $null
$script:gearHover = $false
$script:collapseHover = $false
$script:dragging = $false
$script:dragMoved = $false
$script:dragStart = $null
$script:formStart = $null
$script:cardVisible = $true
$script:manualShow = $false
# Скругление карточки сделано регионом (а не DWM): по этому признаку регион
# пересчитывается при каждом изменении высоты окна.
$script:regionCorners = $false
$script:rows = @()
$script:cardExtra = 0
$script:overflowCount = 0
$script:projectLabel = 'DSH'
$script:viewKey = ''

$script:soundPlayer = $null
$script:customSoundBroken = $false

$CARD_W = 328
$CARD_H = 92
$HEADER_H = 26
$BLOCK_H = 58
$FOOTER_H = 14
# Дополнительная строка субагента под блоком сессии.
$SUB_LINE_H = 16

# ------------------------------------------------------------------ текст

function Get-StatusText($primary, $engineOk) {
    if (-not $engineOk) { return @{ status = (T 'Нет связи с движком'); detail = (T 'Перезапускаю…'); state = 'offline' } }
    if (-not $primary) {
        if ($script:dshRunning) { return @{ status = (T 'Нет активных задач'); detail = (T 'Запустите сессию в DSH'); state = 'idle' } }
        return @{ status = (T 'DeepSeek Harness не запущен'); detail = (T 'Откройте приложение'); state = 'idle' }
    }
    return (Get-SessionText $primary)
}

function Get-SessionTextRaw($s) {
    $act = $s.activity
    switch ([string]$s.status) {
        'working' {
            $subCount = 0
            if ($s.subagents) { $subCount = [int]$s.subagents.active }
            # Родитель ждёт субагентов: так и говорим, а ниже покажем, кто именно работает.
            if ($act.kind -eq 'tool' -and $act.tool -eq 'wait_agent' -and $subCount -gt 0) {
                return @{ status = (T 'Работают субагенты'); detail = (Get-SubagentDetail $s); state = 'subagents' }
            }
            $texts = $null
            if ($act.kind -eq 'tool') {
                $verb = switch ($act.tool) {
                    'pwsh' { 'Выполняет команду' }
                    'bash' { 'Выполняет команду' }
                    'read' { 'Читает файл' }
                    'write' { 'Пишет файл' }
                    'edit' { 'Правит файл' }
                    'str_replace_editor' { 'Правит файл' }
                    'grep' { 'Ищет в файлах' }
                    'glob' { 'Ищет файлы' }
                    'web_search' { 'Ищет в интернете' }
                    'web_fetch' { 'Открывает страницу' }
                    'subagent' { 'Запустил субагента' }
                    'subagent_fork' { 'Запустил субагента' }
                    'wait_agent' { 'Ждёт субагента' }
                    'present' { 'Готовит результат' }
                    'todo_write' { 'Обновляет план' }
                    'workflow' { 'Выполняет сценарий' }
                    'skill' { 'Загружает навык' }
                    default { 'Работает' }
                }
                $texts = @{ status = (T $verb); detail = [string]$act.detail; state = 'working' }
            }
            elseif ($act.kind -eq 'question' -or $act.kind -eq 'approval') {
                # Страховка для старых снимков: статус ещё working, но агент уже ждёт.
                $texts = Get-WaitingText $act
            }
            else {
                $texts = @{ status = (T 'Думает…'); detail = ''; state = 'working' }
            }
            # Субагенты работают в фоне: их число видно и тогда, когда родитель занят
            # своим делом, и когда все они уже завершились.
            $countText = Get-SubagentDetail $s
            if ($countText) {
                if ($texts.detail) { $texts.detail = $countText + ' · ' + $texts.detail }
                else { $texts.detail = $countText }
            }
            return $texts
        }
        'waiting' { return (Get-WaitingText $act) }
        'subagents' {
            $n = 0
            if ($s.subagents) { $n = [int]$s.subagents.active }
            return @{ status = (T 'Работают субагенты'); detail = (Get-SubagentDetail $s); state = 'subagents' }
        }
        'done' {
            $preview = ''
            if ($s.done) { $preview = [string]$s.done.preview }
            if ($s.done -and $s.done.ok -eq $false) {
                if (-not $preview) { $preview = T 'Ход завершился с ошибкой' }
                return @{ status = (T 'Остановлено'); detail = $preview; state = 'error' }
            }
            return @{ status = (T 'Готово'); detail = $preview; state = 'done' }
        }
        'stale' {
            return @{ status = (T 'Пауза'); detail = (T 'Ход прерван — DSH был закрыт'); state = 'stale' }
        }
        default {
            return @{ status = (T 'Нет активных задач'); detail = ''; state = 'idle' }
        }
    }
}

# Ожидание ответа: вопрос агента или подтверждение инструмента.
function Get-WaitingText($act) {
    $detail = ''
    if ($act -and $act.detail) { $detail = [string]$act.detail }
    if ($act -and $act.kind -eq 'approval') {
        $tool = [string]$act.tool
        if ($tool -and $detail) { $detail = $tool + ' · ' + $detail }
        elseif ($tool) { $detail = $tool }
        return @{ status = (T 'Ждёт подтверждения'); detail = $detail; state = 'waiting' }
    }
    if ($detail) { $detail = (T '«') + $detail + (T '»') }
    return @{ status = (T 'Ждёт вашего ответа'); detail = $detail; state = 'waiting' }
}

function Get-SessionText($s) {
    return (Get-SessionTextRaw $s)
}

# Компактный прогресс плана: «2/5». Показывается, только пока план не выполнен.
function Get-PlanChip($s) {
    if ($s -and $s.todos -and ([int]$s.todos.total -gt 0) -and ([int]$s.todos.done -lt [int]$s.todos.total)) {
        return ([string]$s.todos.done + '/' + [string]$s.todos.total)
    }
    return ''
}

function Get-SessionMeta($s) {
    switch ([string]$s.status) {
        'working' {
            if ($null -eq $s.elapsedMs) { return '' }
            $elapsed = [double]$s.elapsedMs + ((Get-Date) - $script:lastSnapAt).TotalMilliseconds
            return (Format-Duration $elapsed)
        }
        'done' {
            if ($s.done -and $s.done.durationMs) { return (T 'за {0}' (Format-Duration ([double]$s.done.durationMs))) }
            return ''
        }
        default { return '' }
    }
}

# Один блок карточки: значок состояния, заголовок, время, статус, деталь и чип плана.
function Draw-Row($g, $row, [int]$top) {
    if ($script:hoverRow -eq [int]$row.index) {
        $hoverBrush = New-Object System.Drawing.SolidBrush($script:clrBgHover)
        $hoverPath = New-RoundedPath 4 ($top + 1) ($CARD_W - 8) 56 8
        $g.FillPath($hoverBrush, $hoverPath)
        $hoverPath.Dispose(); $hoverBrush.Dispose()
    }

    $stateKey = [string]$row.state
    $accent = $script:accentByState[$stateKey]
    if (-not $accent) { $accent = $script:clrDim }
    Draw-StateGlyph $g $stateKey 22 ($top + 30.5) $accent

    Draw-TextLine $g ([string]$row.title) $script:fontTitle $script:clrTitle 16 ($top + 2) ($CARD_W - 106) 16 $false
    if ($row.meta) { Draw-TextLine $g ([string]$row.meta) $script:fontLabel $script:clrMuted ($CARD_W - 76) ($top + 2) 60 16 $true }

    $statusW = $CARD_W - 50
    if ($row.plan) {
        Draw-TextLine $g ([string]$row.plan) $script:fontLabel $script:clrMuted ($CARD_W - 60) ($top + 17) 44 22 $true
        $statusW = $CARD_W - 98
    }
    Draw-TextLine $g ([string]$row.status) $script:fontStatus $script:clrText 34 ($top + 17) $statusW 22 $false
    if ($row.detail) {
        Draw-TextLine $g ([string]$row.detail) $script:fontDetail $script:clrMuted 34 ($top + 43) ($CARD_W - 50) 14 $false
    }
}

function Draw-StateGlyph($g, [string]$state, [single]$cx, [single]$cy, $color) {
    switch ($state) {
        'working' { Draw-Spinner $g $cx $cy $color }
        'subagents' { Draw-Spinner $g $cx $cy $color }
        'waiting' { Draw-HaloDot $g $cx $cy $color $true }
        'done' { Draw-HaloDot $g $cx $cy $color $false }
        'error' { Draw-HaloDot $g $cx $cy $color $false }
        default { Draw-FilledDot $g $cx $cy $color 3.5 }
    }
}

# Крутящийся кружок: дуга 300° в цвете акцента, оборот примерно раз в секунду.
function Draw-Spinner($g, [single]$cx, [single]$cy, $color) {
    $r = [single]5
    $pen = New-Object System.Drawing.Pen($color, 2.2)
    $pen.StartCap = [System.Drawing.Drawing2D.LineCap]::Round
    $pen.EndCap = [System.Drawing.Drawing2D.LineCap]::Round
    $start = [single](($script:anim * 18) % 360)
    $g.DrawArc($pen, [single]($cx - $r), [single]($cy - $r), [single]($r * 2), [single]($r * 2), $start, 300)
    $pen.Dispose()
}

# Единый значок для ожидания/готово/ошибки: цветная точка с мягким ореолом.
# У ожидания ореол пульсирует, у готово и ошибки — статичный.
function Draw-HaloDot($g, [single]$cx, [single]$cy, $color, [bool]$pulse) {
    $alpha = 55
    if ($pulse) {
        $phase = 0.5 + 0.5 * [math]::Sin($script:anim / 8.0)
        $alpha = [int](30 + 45 * $phase)
    }
    $halo = [System.Drawing.Color]::FromArgb($alpha, $color.R, $color.G, $color.B)
    $haloBrush = New-Object System.Drawing.SolidBrush($halo)
    $g.FillEllipse($haloBrush, [single]($cx - 6.5), [single]($cy - 6.5), [single]13, [single]13)
    $haloBrush.Dispose()
    Draw-FilledDot $g $cx $cy $color 3.5
}

function Draw-FilledDot($g, [single]$cx, [single]$cy, $color, [single]$r) {
    $brush = New-Object System.Drawing.SolidBrush($color)
    $g.FillEllipse($brush, [single]($cx - $r), [single]($cy - $r), [single]($r * 2), [single]($r * 2))
    $brush.Dispose()
}

# Точка субагента: завершённый — статичная зелёная, работающий — пульсирует цветом акцента.
function Draw-SubDot($g, [single]$cx, [single]$cy, $color, [bool]$done) {
    if (-not $done) {
        # Пульс в два раза быстрее, чем у индикатора ожидания: строк субагентов много,
        # и медленное дыхание на них читается как «замерло».
        $phase = 0.5 + 0.5 * [math]::Sin($script:anim / 4.0)
        $halo = [System.Drawing.Color]::FromArgb([int](40 + 60 * $phase), $color.R, $color.G, $color.B)
        $haloBrush = New-Object System.Drawing.SolidBrush($halo)
        $g.FillEllipse($haloBrush, [single]($cx - 5.5), [single]($cy - 5.5), [single]11, [single]11)
        $haloBrush.Dispose()
    }
    $r = 2.5
    if ($done) { $r = 3 }
    $brush = New-Object System.Drawing.SolidBrush($color)
    $g.FillEllipse($brush, [single]($cx - $r), [single]($cy - $r), [single]($r * 2), [single]($r * 2))
    $brush.Dispose()
}

function Get-VisibleSessions {
    $snap = $script:snap
    if (-not $snap) { return @() }
    $limit = 3
    if ($null -ne $script:config.maxSessions) { $limit = [int]$script:config.maxSessions }
    # Потолок совпадает с диапазоном степпера в настройках (1–5): конфиг мог остаться
    # от будущей версии или быть поправлен вручную, карточка не должна «разъехаться».
    if ($limit -lt 1) { $limit = 1 }
    if ($limit -gt 5) { $limit = 5 }

    $list = @()
    if ($snap.primary -and ([string]$snap.primary.status -notin @('idle', 'stale'))) { $list += $snap.primary }
    foreach ($o in @(Get-OtherSessions $limit)) {
        if ($list.Count -ge $limit) { break }
        $list += $o
    }
    return $list
}

# Лимит передаётся снаружи: раньше здесь стояла жёсткая обрезка до 3, из-за которой
# значение maxSessions > 3 в конфиге ни на что не влияло.
function Get-OtherSessions([int]$limit = 3) {
    $snap = $script:snap
    if (-not $snap -or -not $snap.sessions) { return @() }
    $primaryId = ''
    if ($snap.primary) { $primaryId = [string]$snap.primary.id }

    $rank = @{ waiting = 0; working = 1; subagents = 2; done = 3; stale = 4; idle = 5 }
    # В список — только живые сессии: простой и брошенные ходы не занимают место.
    $list = @($snap.sessions | Where-Object {
            [string]$_.id -ne $primaryId -and [string]$_.status -notin @('idle', 'stale')
        })
    $list = @($list | Sort-Object `
        @{ Expression = { $v = $rank[[string]$_.status]; if ($null -eq $v) { 9 } else { $v } } }, `
        @{ Expression = { [double]$_.lastEventAt }; Descending = $true })
    if ($limit -lt 1) { $limit = 1 }
    return @($list | Select-Object -First $limit)
}

# Строки карточки считаются один раз на снимок: Paint и мышь не ходят в движок.
function Update-ViewCache {
    $snap = $script:snap
    $rows = @()
    if ($snap) {
        $sessions = @(Get-VisibleSessions)
        for ($i = 0; $i -lt $sessions.Count; $i++) {
            $s = $sessions[$i]
            $texts = Get-SessionText $s
            $title = [string]$s.title
            if (-not $title) { $title = [string]$s.id }
            $state = [string]$texts.state
            $plan = ''
            if ($state -in @('working', 'waiting', 'subagents')) { $plan = Get-PlanChip $s }
            # Строки субагентов: работающие сверху, завершённые — ниже, с зелёной точкой.
            # После завершения хода они не нужны: блок «Готово» и так говорит, что всё закончилось.
            $sub = @()
            if ($state -in @('working', 'waiting', 'subagents') -and $s.subagents -and $s.subagents.items) {
                foreach ($it in @($s.subagents.items | Select-Object -First 3)) {
                    $line = [string]$it.title
                    if (-not $it.done -and $it.detail) { $line = $line + ' · ' + [string]$it.detail }
                    $sub += [pscustomobject]@{ text = $line; done = [bool]$it.done }
                }
            }
            $rows += [pscustomobject]@{
                index   = $i
                session = $s
                title   = $title
                meta    = Get-SessionMeta $s
                status  = [string]$texts.status
                detail  = [string]$texts.detail
                state   = $state
                plan    = $plan
                sub     = $sub
            }
        }
    }
    $script:rows = $rows

    # Высота карточки: базовые блоки плюс по строке на каждого показанного субагента.
    $script:cardExtra = 0
    foreach ($r in $rows) {
        if ($r.sub) { $script:cardExtra += $SUB_LINE_H * @($r.sub).Count }
    }

    $active = 0
    if ($snap -and $null -ne $snap.activeCount) { $active = [int]$snap.activeCount }
    $script:overflowCount = [math]::Max(0, $active - $rows.Count)

    $label = 'DSH'
    $cwd = ''
    if ($snap -and $snap.primary) { $cwd = [string]$snap.primary.cwd }
    if (-not $cwd -and $snap -and $snap.sessions -and $snap.sessions.Count -gt 0) { $cwd = [string]$snap.sessions[0].cwd }
    if ($cwd) {
        $leaf = Split-Path -Leaf ($cwd.TrimEnd('\'))
        if ($leaf) { $label = 'DSH · ' + $leaf }
    }
    $script:projectLabel = $label
    $script:viewKey = Get-ViewKey
}

function Get-ViewKey {
    $snap = $script:snap
    $parts = @($script:projectLabel, [string]$script:engineOk, [string]$script:dshRunning, [string]$script:theme, [string]$script:overflowCount)
    if ($snap -and $snap.balance) {
        $parts += ([string]$snap.balance.enabled + ':' + [string]$snap.balance.amount + ':' + [string]$snap.balance.ok)
    }
    foreach ($r in $script:rows) {
        $parts += ($r.title + '|' + $r.meta + '|' + $r.status + '|' + $r.detail + '|' + $r.state + '|' + $r.plan + '|' + ((@($r.sub) | ForEach-Object { $_.text + ':' + $_.done }) -join ';'))
    }
    return ($parts -join "`n")
}

function Get-CardHeight([int]$count, [int]$overflow) {
    if ($count -lt 1) { $count = 1 }
    $height = $HEADER_H + ($count * $BLOCK_H) + $script:cardExtra + 8
    if ($overflow -gt 0) { $height += $FOOTER_H + 4 }
    return $height
}

# Высота одного блока сессии: базовые 58 плюс строки субагентов под ним.
function Get-RowHeight($row) {
    $extra = 0
    if ($row -and $row.sub) { $extra = $SUB_LINE_H * @($row.sub).Count }
    return ($BLOCK_H + $extra)
}

# Индекс блока сессии под курсором (или $null, если мимо).
function Get-SessionBlockIndex([int]$y, [int]$count) {
    if ($count -le 0 -or $y -lt $HEADER_H) { return $null }
    $top = $HEADER_H
    for ($i = 0; $i -lt $count; $i++) {
        $row = $null
        if ($i -lt $script:rows.Count) { $row = $script:rows[$i] }
        $h = Get-RowHeight $row
        if ($y -lt ($top + $h - 2)) { return $i }
        $top += $h
    }
    return $null
}

# Рабочая область того монитора, на котором стоит карточка.
function Get-CardWorkingArea {
    $pt = New-Object System.Drawing.Point(($form.Left + [int]($form.Width / 2)), ($form.Top + [int]($form.Height / 2)))
    return [System.Windows.Forms.Screen]::FromPoint($pt).WorkingArea
}

# Шестерёнка рисуется вектором: глиф ⚙ смещён внутри текстового бокса и не даёт
# точного центрирования, а здесь центр задан явно.
function Draw-Gear($g, [single]$cx, [single]$cy, [single]$r, $color) {
    # Штатная шестерёнка Windows (Segoe MDL2 Assets, E713): читается как шестерёнка,
    # а не как звезда из тонких лучей.
    $oldHint = $g.TextRenderingHint
    $g.TextRenderingHint = [System.Drawing.Text.TextRenderingHint]::AntiAliasGridFit
    $brush = New-Object System.Drawing.SolidBrush($color)
    $rect = New-Object System.Drawing.RectangleF([single]($cx - 12), [single]($cy - 12), [single]24, [single]24)
    $g.DrawString([string][char]0xE713, $script:fontGear, $brush, $rect, $script:gearFormat)
    $brush.Dispose()
    $g.TextRenderingHint = $oldHint
}

function Draw-Collapse($g, [single]$cx, [single]$cy, $color) {
    # «Свернуть» — короткая горизонтальная черта.
    $pen = New-Object System.Drawing.Pen($color, 1.6)
    $pen.StartCap = [System.Drawing.Drawing2D.LineCap]::Round
    $pen.EndCap = [System.Drawing.Drawing2D.LineCap]::Round
    $g.DrawLine($pen, [single]($cx - 5), [single]$cy, [single]($cx + 5), [single]$cy)
    $pen.Dispose()
}

# Попадание в кнопку «свернуть» (слева от шестерёнки).
function Test-CollapseHit([int]$x, [int]$y) {
    return ($x -ge ($CARD_W - 70) -and $x -le ($CARD_W - 46) -and $y -ge 4 -and $y -le 28)
}

# Попадание в шестерёнку настроек (правый верхний угол карточки).
function Test-GearHit([int]$x, [int]$y) {
    return ($x -ge ($CARD_W - 38) -and $x -le ($CARD_W - 14) -and $y -ge 4 -and $y -le 28)
}

function Get-SubagentWord([int]$n) {
    if ($script:language -eq 'en') { if ($n -eq 1) { return 'subagent' } else { return 'subagents' } }
    if ($script:language -eq 'zh-CN') { return '个子代理' }
    $mod10 = $n % 10
    $mod100 = $n % 100
    if ($mod10 -eq 1 -and $mod100 -ne 11) { return 'субагент' }
    if ($mod10 -ge 2 -and $mod10 -le 4 -and ($mod100 -lt 12 -or $mod100 -gt 14)) { return 'субагента' }
    return 'субагентов'
}

# Пояснение к субагентам: сколько работает и сколько уже завершилось в этом ходе.
function Get-SubagentDetail($s) {
    $active = 0
    $done = 0
    if ($s.subagents) {
        $active = [int]$s.subagents.active
        if ($null -ne $s.subagents.done) { $done = [int]$s.subagents.done }
        elseif ($s.subagents.items) { $done = @($s.subagents.items | Where-Object { $_.done }).Count }
    }
    $parts = @()
    if ($active -gt 0) { $parts += ("$active " + (Get-SubagentWord $active)) }
    if ($done -gt 0) { $parts += (T 'завершено: {0}' $done) }
    if (-not $parts.Count) {
        if ($s.subagents -and $s.subagents.top -and $s.subagents.top.detail) { return [string]$s.subagents.top.detail }
        return ''
    }
    return ($parts -join ' · ')
}

function Get-SessionWord([int]$n) {
    if ($script:language -eq 'en') { if ($n -eq 1) { return 'session' } else { return 'sessions' } }
    if ($script:language -eq 'zh-CN') { return '会话' }
    $mod10 = $n % 10
    $mod100 = $n % 100
    if ($mod10 -eq 1 -and $mod100 -ne 11) { return 'сессия' }
    if ($mod10 -ge 2 -and $mod10 -le 4 -and ($mod100 -lt 12 -or $mod100 -gt 14)) { return 'сессии' }
    return 'сессий'
}

function Format-Duration([double]$ms) {    if ($ms -lt 0) { $ms = 0 }
    $total = [int]([math]::Floor($ms / 1000))
    $m = [int][math]::Floor($total / 60)
    $s = $total % 60
    if ($m -ge 60) { return ('{0}:{1:00}:{2:00}' -f [int][math]::Floor($m / 60), ($m % 60), $s) }
    return ('{0}:{1:00}' -f $m, $s)
}

function New-DemoSnapshot([string]$demoState) {
    $nowMs = [DateTimeOffset]::UtcNow.ToUnixTimeMilliseconds()
    $primary = [ordered]@{
        id            = 'session-demo'
        title         = (T 'Рефакторинг плагина сессий')
        cwd           = 'C:\Projects\billing-service'
        status        = 'working'
        turn          = 3
        step          = 12
        steps         = 12
        elapsedMs     = 271000
        idleMs        = 800
        activity      = @{ kind = 'tool'; tool = 'pwsh'; detail = (T 'Запускает тесты: pnpm test') }
        jobs          = @{ active = 2; registered = 10; settled = 8 }
        subagents     = @{ active = 0; total = 0; top = $null }
        done          = $null
        completionSerial = 0
        todos         = @{ done = 2; total = 5 }
        primary       = $true
    }
    $workingCount = 1
    $activeCount = 1
    switch ($demoState) {
        'thinking' {
            $primary.activity = @{ kind = 'thinking'; tool = $null; detail = '' }
        }
        'done' {
            $primary.status = 'done'
            $primary.elapsedMs = $null
            $primary.todos = @{ done = 5; total = 5 }
            $primary.activity = @{ kind = 'done'; tool = $null; detail = (T 'Сборка зелёная, можно коммитить.') }
            $primary.done = @{
                at = $nowMs; ok = $true; reason = 'completed'
                preview = (T 'Сборка зелёная, можно коммитить.')
                durationMs = 192000
            }
        }
        'error' {
            $primary.status = 'done'
            $primary.elapsedMs = $null
            $primary.todos = @{ done = 3; total = 5 }
            $primary.activity = @{ kind = 'done'; tool = $null; detail = (T 'Тесты упали на шаге сборки.') }
            $primary.done = @{
                at = $nowMs; ok = $false; reason = 'error'
                preview = (T 'Тесты упали на шаге сборки.')
                durationMs = 192000
            }
        }
        'waiting' {
            $primary.status = 'waiting'
            $primary.activity = @{ kind = 'question'; tool = 'ask_user_question'; detail = (T 'Куда коммитить изменения?') }
        }
        'approval' {
            $primary.status = 'waiting'
            $primary.activity = @{ kind = 'approval'; tool = 'pwsh'; detail = 'escalate sandbox to danger-full-access' }
        }
        'subagents' {
            $primary.status = 'subagents'
            $primary.elapsedMs = $null
            $primary.activity = @{ kind = 'subagents'; tool = $null; detail = '' }
            $primary.subagents = @{
                active = 2
                total  = 3
                top    = @{ title = (T 'Проверка формы'); kind = 'tool'; tool = 'pwsh'; detail = (T 'Прогоняет сценарии формы') }
                items  = @(
                    @{ id = 'child-demo-1'; title = (T 'Проверка формы'); kind = 'tool'; tool = 'pwsh'; detail = (T 'Прогоняет сценарии формы'); done = $false },
                    @{ id = 'child-demo-2'; title = (T 'Аудит доступности'); kind = 'tool'; tool = 'read'; detail = 'checkout.html'; done = $false },
                    @{ id = 'child-demo-3'; title = (T 'Проверка контрактов API'); kind = 'done'; tool = $null; detail = ''; done = $true }
                )
            }
        }
        'idle' {
            $primary = $null
            $workingCount = 0
            $activeCount = 0
        }
        'empty' {
            $primary = $null
            $workingCount = 0
            $activeCount = 0
        }
    }

    $demoSessions = @()
    if ($demoState -eq 'list') {
        $workingCount = 2
        $activeCount = 3
        $demoSessions = @(
            [ordered]@{
                id = 'session-demo-2'; title = (T 'Проверка API заказов'); cwd = 'C:\Projects\orders-api'
                status = 'waiting'; step = 7; steps = 7; elapsedMs = $null; lastEventAt = $nowMs - 1200
                activity = @{ kind = 'question'; tool = 'ask_user_question'; detail = (T 'Какой контракт считать основным?') }
                jobs = @{ active = 0 }; subagents = @{ active = 0; total = 0; top = $null }
                done = $null; completionSerial = 0; todos = @{ done = 1; total = 4 }
            },
            [ordered]@{
                id = 'session-demo-3'; title = (T 'Сборка лендинга'); cwd = 'C:\Projects\landing'
                status = 'done'; step = 9; steps = 9; elapsedMs = $null; lastEventAt = $nowMs - 20000
                activity = @{ kind = 'done'; tool = $null; detail = (T 'Готово к публикации.') }
                jobs = @{ active = 0 }; subagents = @{ active = 0; total = 0; top = $null }
                done = @{ at = $nowMs - 20000; ok = $true; reason = 'completed'; preview = (T 'Готово к публикации.'); durationMs = 96000 }
                completionSerial = 1; todos = @{ done = 3; total = 3 }
            }
        )
    }
    if ($demoState -eq 'many') {
        $workingCount = 4
        $activeCount = 4
        $demoSessions = @(
            [ordered]@{
                id = 'session-demo-2'; title = (T 'Сборка лендинга'); cwd = 'C:\Projects\landing'
                status = 'working'; step = 4; steps = 4; elapsedMs = 96000; lastEventAt = $nowMs - 500
                activity = @{ kind = 'tool'; tool = 'read'; detail = 'index.html' }
                jobs = @{ active = 0 }; subagents = @{ active = 0; total = 0; top = $null }
                done = $null; completionSerial = 0; todos = @{ done = 1; total = 3 }
            },
            [ordered]@{
                id = 'session-demo-3'; title = (T 'Проверка API заказов'); cwd = 'C:\Projects\orders-api'
                status = 'working'; step = 7; steps = 7; elapsedMs = 54000; lastEventAt = $nowMs - 1500
                activity = @{ kind = 'tool'; tool = 'pwsh'; detail = (T 'Прогоняет контрактные тесты') }
                jobs = @{ active = 1 }; subagents = @{ active = 0; total = 0; top = $null }
                done = $null; completionSerial = 0; todos = @{ done = 0; total = 2 }
            },
            [ordered]@{
                id = 'session-demo-4'; title = (T 'Задача d'); cwd = 'C:\Projects\billing-service'
                status = 'working'; step = 3; steps = 3; elapsedMs = 23000; lastEventAt = $nowMs - 3000
                activity = @{ kind = 'thinking'; tool = $null; detail = '' }
                jobs = @{ active = 0 }; subagents = @{ active = 0; total = 0; top = $null }
                done = $null; completionSerial = 0; todos = $null
            }
        )
    }

    # Шесть сессий: проверка второй половины AC-2 (5 блоков + футер «ещё 1»).
    # Только для тестов — в превью docs не попадает.
    if ($demoState -eq 'six') {
        $workingCount = 6
        $activeCount = 6
        $demoSessions = @(
            [ordered]@{
                id = 'session-demo-2'; title = (T 'Сборка лендинга'); cwd = 'C:\Projects\landing'
                status = 'working'; step = 4; steps = 4; elapsedMs = 96000; lastEventAt = $nowMs - 400
                activity = @{ kind = 'tool'; tool = 'read'; detail = 'index.html' }
                jobs = @{ active = 0 }; subagents = @{ active = 0; total = 0; top = $null }
                done = $null; completionSerial = 0; todos = @{ done = 1; total = 3 }
            },
            [ordered]@{
                id = 'session-demo-3'; title = (T 'Проверка API заказов'); cwd = 'C:\Projects\orders-api'
                status = 'working'; step = 7; steps = 7; elapsedMs = 54000; lastEventAt = $nowMs - 1200
                activity = @{ kind = 'tool'; tool = 'pwsh'; detail = (T 'Прогоняет контрактные тесты') }
                jobs = @{ active = 1 }; subagents = @{ active = 0; total = 0; top = $null }
                done = $null; completionSerial = 0; todos = @{ done = 0; total = 2 }
            },
            [ordered]@{
                id = 'session-demo-4'; title = (T 'Задача d'); cwd = 'C:\Projects\billing-service'
                status = 'working'; step = 3; steps = 3; elapsedMs = 23000; lastEventAt = $nowMs - 2600
                activity = @{ kind = 'thinking'; tool = $null; detail = '' }
                jobs = @{ active = 0 }; subagents = @{ active = 0; total = 0; top = $null }
                done = $null; completionSerial = 0; todos = $null
            },
            [ordered]@{
                id = 'session-demo-5'; title = (T 'Задача e'); cwd = 'C:\Projects\billing-service'
                status = 'working'; step = 2; steps = 5; elapsedMs = 15000; lastEventAt = $nowMs - 4100
                activity = @{ kind = 'tool'; tool = 'grep'; detail = 'routes.ts' }
                jobs = @{ active = 0 }; subagents = @{ active = 0; total = 0; top = $null }
                done = $null; completionSerial = 0; todos = @{ done = 1; total = 4 }
            },
            [ordered]@{
                id = 'session-demo-6'; title = (T 'Задача f'); cwd = 'C:\Projects\landing'
                status = 'working'; step = 1; steps = 3; elapsedMs = 8000; lastEventAt = $nowMs - 5900
                activity = @{ kind = 'thinking'; tool = $null; detail = '' }
                jobs = @{ active = 0 }; subagents = @{ active = 0; total = 0; top = $null }
                done = $null; completionSerial = 0; todos = $null
            }
        )
    }

    $snap = [ordered]@{
        ok = $true; version = $script:appVersion; now = $nowMs; dshHome = 'C:\dsh-home'
        sessionsTracked = 1 + $demoSessions.Count; workingCount = $workingCount; activeCount = $activeCount
        primary = $primary; pinnedId = $null; lastCompletion = $null; sessions = $demoSessions
        balance = @{ enabled = $true; ok = $true; source = 'platform'; currency = 'CNY'; symbol = '¥'; amount = 42.00; bonus = 0 }
    }
    return ($snap | ConvertTo-Json -Depth 6 | ConvertFrom-Json)
}

function New-RoundedPath([single]$x, [single]$y, [single]$w, [single]$h, [single]$r) {
    $p = New-Object System.Drawing.Drawing2D.GraphicsPath
    $d = $r * 2
    $p.AddArc($x, $y, $d, $d, 180, 90)
    $p.AddArc($x + $w - $d, $y, $d, $d, 270, 90)
    $p.AddArc($x + $w - $d, $y + $h - $d, $d, $d, 0, 90)
    $p.AddArc($x, $y + $h - $d, $d, $d, 90, 90)
    $p.CloseFigure()
    return $p
}


function Draw-TextLine($g, [string]$text, $font, $color, [int]$x, [int]$y, [int]$w, [int]$h, [bool]$right) {
    $flags = [System.Windows.Forms.TextFormatFlags]::NoPrefix -bor `
             [System.Windows.Forms.TextFormatFlags]::SingleLine -bor `
             [System.Windows.Forms.TextFormatFlags]::EndEllipsis -bor `
             [System.Windows.Forms.TextFormatFlags]::NoPadding -bor `
             [System.Windows.Forms.TextFormatFlags]::VerticalCenter
    if ($right) { $flags = $flags -bor [System.Windows.Forms.TextFormatFlags]::Right }
    $rect = New-Object System.Drawing.Rectangle($x, $y, $w, $h)
    [System.Windows.Forms.TextRenderer]::DrawText($g, $text, $font, $rect, $color, $flags)
}

# ------------------------------------------------------------------ карточка

$form = New-Object DshCardForm
$form.Width = $CARD_W
$form.Height = $CARD_H
$form.BackColor = $script:clrBg
$form.TopMost = [bool]$script:config.topMost
        $form.Opacity = [double]([math]::Max(50, [math]::Min(100, [int]$script:config.opacity))) / 100.0

function Get-DefaultPosition {
    $wa = Get-CardWorkingArea
    return @{ x = $wa.Right - $CARD_W - 18; y = $wa.Bottom - $CARD_H - 18 }
}

$startPos = Get-DefaultPosition
if ($null -ne $script:config.x -and $null -ne $script:config.y) {
    $startPos = @{ x = [int]$script:config.x; y = [int]$script:config.y }
}
$form.Left = [int]$startPos.x
$form.Top = [int]$startPos.y

# сохранённая позиция могла остаться от более высокой карточки — зажимаем в рабочую область
$waStart = Get-CardWorkingArea
$form.Left = [int][math]::Max($waStart.Left + 8, [math]::Min($form.Left, $waStart.Right - $form.Width - 8))
$form.Top = [int][math]::Max($waStart.Top + 8, [math]::Min($form.Top, $waStart.Bottom - $form.Height - 8))

$form.Add_HandleCreated({
    # Регион приоритетнее DWM: на Windows 11 окно, скруглённое через
    # DwmSetWindowAttribute(DWMWCP_ROUND), композитится с прозрачностью и теряет
    # ClearType — текст рисуется «лесенкой» (в заголовке диалога всего 2 цвета).
    # Регион оставляет поверхность непрозрачной, и субпиксельное сглаживание работает.
    # DWM остаётся запасным путём, если SetWindowRgn отказал.
    try {
        $script:regionCorners = [DshNative]::ApplyRoundRegion($form.Handle, $form.Width, $form.Height, 12)
        if ($script:regionCorners) {
            Write-WidgetLog 'corners: region=True'
        } else {
            Write-WidgetLog ('corners: dwm=' + [DshNative]::RoundCorners($form.Handle))
        }
    } catch { }
})

$form.Add_Paint({
    param($sender, $e)
    $g = $e.Graphics
    $g.SmoothingMode = [System.Drawing.Drawing2D.SmoothingMode]::AntiAlias
    $g.TextRenderingHint = [System.Drawing.Text.TextRenderingHint]::ClearTypeGridFit

    $g.Clear($script:clrBg)

    # тонкая рамка: на светлом фоне карточка иначе сливается с рабочим столом
    $borderPen = New-Object System.Drawing.Pen($script:clrBorder, 1)
    $borderPath = New-RoundedPath 0.5 0.5 ($CARD_W - 1) ($form.Height - 1) 12
    $g.DrawPath($borderPen, $borderPath)
    $borderPath.Dispose()
    $borderPen.Dispose()

    # строки уже посчитаны в Update-Snapshot; в пустом/офлайн-состоянии показываем одну заглушку
    $rows = @($script:rows)
    if ($rows.Count -eq 0) {
        $texts = Get-StatusText $null $script:engineOk
        if ($script:manualShow -and $script:engineOk) {
            if (-not $script:dshRunning) { $texts = @{ status = (T 'DeepSeek Harness не запущен'); detail = (T 'Откройте приложение'); state = 'idle' } }
            else { $texts = @{ status = (T 'Нет активных задач'); detail = (T 'Запустите сессию в DeepSeek Harness'); state = 'idle' } }
        }
        $rows = @([pscustomobject]@{
                index = 0; session = $null; title = 'DeepSeek Harness'; meta = ''
                status = [string]$texts.status; detail = [string]$texts.detail
                state = [string]$texts.state; plan = ''
            })
    }

    # шапка: проект + баланс
    Draw-TextLine $g $script:projectLabel $script:fontLabel $script:clrMuted 16 5 ($CARD_W - 172) 16 $false

    $bal = $null
    if ($script:snap) { $bal = $script:snap.balance }
    $balText = ''
    $balColor = $script:clrMuted
    if ($bal -and $bal.enabled -and $null -ne $bal.amount) {
        $amount = [double]$bal.amount
        $prefix = if ($bal.ok) { '' } else { '~' }
        $balText = $prefix + [string]$bal.symbol + $amount.ToString('0.00', [System.Globalization.CultureInfo]::InvariantCulture)
        if ($amount -le 5) { $balColor = $script:accentByState['waiting'] }
    }
    if ($balText) { Draw-TextLine $g $balText $script:fontLabel $balColor ($CARD_W - 148) 5 68 16 $true }

    # кнопка «свернуть» — слева от шестерёнки, в одну линию со строкой шапки
    $collapseBox = New-Object System.Drawing.Rectangle(($CARD_W - 70), 3, 24, 24)
    $collapseColor = if ($script:collapseHover) { $script:clrText } else { $script:clrDim }
    if ($script:collapseHover) {
        $hoverBrush2 = New-Object System.Drawing.SolidBrush($script:clrTrack)
        $hoverPath2 = New-RoundedPath $collapseBox.X $collapseBox.Y $collapseBox.Width $collapseBox.Height 7
        $g.FillPath($hoverBrush2, $hoverPath2)
        $hoverPath2.Dispose(); $hoverBrush2.Dispose()
    }
    Draw-Collapse $g ([single]($collapseBox.X + $collapseBox.Width / 2)) ([single]($collapseBox.Y + $collapseBox.Height / 2)) $collapseColor

    # шестерёнка настроек справа от баланса — в одну линию со строкой шапки
    $gearColor = if ($script:gearHover) { $script:clrText } else { $script:clrDim }
    $gearBox = New-Object System.Drawing.Rectangle(($CARD_W - 38), 3, 24, 24)
    if ($script:gearHover) {
        $hoverBrush = New-Object System.Drawing.SolidBrush($script:clrTrack)
        $hoverPath = New-RoundedPath $gearBox.X $gearBox.Y $gearBox.Width $gearBox.Height 7
        $g.FillPath($hoverBrush, $hoverPath)
        $hoverPath.Dispose(); $hoverBrush.Dispose()
    }
    Draw-Gear $g ([single]($gearBox.X + $gearBox.Width / 2)) ([single]($gearBox.Y + $gearBox.Height / 2)) 5.3 $gearColor

    # блоки сессий — все одинаковые, без полосы «прогресса»;
    # под блоком с работающими субагентами идут их строки
    $rowTop = $HEADER_H
    for ($i = 0; $i -lt $rows.Count; $i++) {
        $row = $rows[$i]
        Draw-Row $g $row $rowTop
        if ($row.sub) {
            $k = 0
            foreach ($sub in @($row.sub)) {
                $lineTop = $rowTop + $BLOCK_H + $k * $SUB_LINE_H
                if ($sub.done) { $dotColor = $script:accentByState['done'] } else { $dotColor = $script:accentByState['working'] }
                Draw-SubDot $g 38 ([single]($lineTop + 7)) $dotColor ([bool]$sub.done)
                Draw-TextLine $g ([string]$sub.text) $script:fontDetail $script:clrMuted 48 $lineTop ($CARD_W - 62) 14 $false
                $k++
            }
        }
        $rowTop += (Get-RowHeight $row)
    }

    # подвал — только когда не все сессии поместились
    if ($script:overflowCount -gt 0 -and $rows.Count -eq $script:rows.Count) {
        $n = [int]$script:overflowCount
        $word = Get-SessionWord $n
        Draw-TextLine $g (T 'ещё {0} {1}' $n $word) $script:fontLabel $script:clrMuted 16 ($rowTop + 4) 220 14 $false
    }
})

$form.Add_MouseLeave({
    $script:hoverRow = $null
    $script:gearHover = $false
    $script:collapseHover = $false
    $form.Invalidate()
})

$form.Add_MouseDown({
    param($sender, $e)
    if ($e.Button -eq [System.Windows.Forms.MouseButtons]::Left) {
        $script:dragging = $true
        $script:dragMoved = $false
        $script:dragStart = [System.Windows.Forms.Cursor]::Position
        $script:formStart = @{ x = $form.Left; y = $form.Top }
    }
})

$form.Add_MouseMove({
    param($sender, $e)
    if ($script:dragging) {
        $p = [System.Windows.Forms.Cursor]::Position
        $dx = $p.X - $script:dragStart.X
        $dy = $p.Y - $script:dragStart.Y
        if ([math]::Abs($dx) + [math]::Abs($dy) -gt 3) { $script:dragMoved = $true }
        if ($script:dragMoved) {
            $form.Left = $script:formStart.x + $dx
            $form.Top = $script:formStart.y + $dy
        }
        return
    }

    $overGear = Test-GearHit $e.X $e.Y
    if ($overGear -ne $script:gearHover) { $script:gearHover = $overGear; $form.Invalidate() }
    $overCollapse = Test-CollapseHit $e.X $e.Y
    if ($overCollapse -ne $script:collapseHover) { $script:collapseHover = $overCollapse; $form.Invalidate() }

    # подсвечиваем строку под курсором, а не всю карточку
    $idx = $null
    if (-not ($overGear -or $overCollapse)) { $idx = Get-SessionBlockIndex $e.Y $script:rows.Count }
    if ($idx -ne $script:hoverRow) { $script:hoverRow = $idx; $form.Invalidate() }

    if ($overGear -or $overCollapse -or $null -ne $idx) {
        $form.Cursor = [System.Windows.Forms.Cursors]::Hand
    } else {
        $form.Cursor = [System.Windows.Forms.Cursors]::Default
    }
})

$form.Add_MouseUp({
    param($sender, $e)
    if (-not $script:dragging) { return }
    $script:dragging = $false

    if ($script:dragMoved) {
        # не даём уронить карточку на панель задач или за край экрана
        $wa = Get-CardWorkingArea
        $top = [math]::Max($wa.Top + 8, [math]::Min($form.Top, $wa.Bottom - $form.Height - 8))
        $left = [math]::Max($wa.Left + 8, [math]::Min($form.Left, $wa.Right - $form.Width - 8))
        $form.SetBounds([int]$left, [int]$top, $form.Width, $form.Height)

        $script:config.x = $form.Left
        $script:config.y = $form.Top
        Save-Config
        return
    }

    # клик по «свернуть» — прячем карточку в трей
    if (Test-CollapseHit $e.X $e.Y) {
        $script:cardVisible = $false
        $script:manualShow = $false
        $form.Hide()
        $miShow.Text = T 'Показать виджет'
        return
    }

    # клик по шестерёнке — настройки
    if (Test-GearHit $e.X $e.Y) {
        Show-SettingsWindow
        return
    }

    # Клик по блоку — открыть именно это окно DSH (по заголовку сессии).
    $idx = Get-SessionBlockIndex $e.Y $script:rows.Count
    if ($null -ne $idx) {
        $row = $script:rows[$idx]
        $title = [string]$row.title
        if (-not (Focus-DshWindowForSession $title)) { Open-DshWindow }
        # Ошибку нельзя закрыть автоматически по фокусу; клик по блоку — явное «увидел».
        if ($row.session -and ([string]$row.state -in @('done', 'error'))) {
            Send-Ack ([string]$row.session.id)
        }
    }
})

$form.Add_DoubleClick({ Open-DshWindow })

# ------------------------------------------------------------------ звук

function Play-SystemSound {
    try { [System.Media.SystemSounds]::Asterisk.Play() } catch { }
}

# Встроенный «тук-тук» из assets; если файла нет — системный сигнал.
function Play-BuiltinSound {
    $file = Join-Path $scriptDir 'assets\notify.wav'
    if ($script:customSoundBroken -or -not (Test-Path -LiteralPath $file)) { Play-SystemSound; return }
    try {
        if (-not $script:soundPlayer) { $script:soundPlayer = New-Object System.Media.SoundPlayer }
        $script:soundPlayer.SoundLocation = $file
        $script:soundPlayer.Play()
    } catch {
        $script:customSoundBroken = $true
        Play-SystemSound
    }
}

# Успех — «тук-тук»/системный сигнал; ошибка — системный Hand.
function Play-NotificationSound([bool]$isError = $false) {
    if (-not $script:config.sound) { return }
    $mode = [string]$script:config.soundMode
    if ($mode -eq 'off') { return }
    if ($isError) {
        try { [System.Media.SystemSounds]::Hand.Play() } catch { }
        return
    }
    if ($mode -eq 'system') { Play-SystemSound; return }
    Play-BuiltinSound
}

# Сфокусировать окно DSH, в котором открыта конкретная сессия (по заголовку окна).
function Focus-DshWindowForSession([string]$sessionTitle) {
    if (-not $sessionTitle) { return $false }
    try {
        $suffix = ' — DeepSeek Harness'
        $candidates = @([DshNative]::ListDshWindows())
        if ($candidates.Count -eq 0) {
            Write-WidgetLog 'focus: окон DSH не найдено'
            return $false
        }

        $picked = $null
        $parsed = @($candidates | ForEach-Object { , ($_ -split '\|', 3) })

        # 1) точное совпадение: заголовок оканчивается суффиксом и содержит название сессии
        foreach ($c in $parsed) {
            if ($c.Count -lt 3) { continue }
            if ($c[2].EndsWith($suffix) -and $c[2].IndexOf($sessionTitle, [System.StringComparison]::OrdinalIgnoreCase) -ge 0) { $picked = $c; break }
        }
        # 2) то же по первым 18 символам — на случай, если DSH обрезал заголовок
        if (-not $picked) {
            $short = if ($sessionTitle.Length -gt 18) { $sessionTitle.Substring(0, 18) } else { $sessionTitle }
            foreach ($c in $parsed) {
                if ($c.Count -lt 3) { continue }
                if ($c[2].EndsWith($suffix) -and $c[2].IndexOf($short, [System.StringComparison]::OrdinalIgnoreCase) -ge 0) { $picked = $c; break }
            }
        }
        # 3) любое окно DSH — лучше открыть приложение, чем ничего
        if (-not $picked) {
            foreach ($c in $parsed) {
                if ($c.Count -lt 3) { continue }
                if ($c[2].EndsWith($suffix)) { $picked = $c; break }
            }
        }

        if (-not $picked) {
            $titles = ($parsed | Where-Object { $_.Count -ge 3 } | ForEach-Object { $_[2] }) -join ' | '
            Write-WidgetLog ('focus: подходящего окна нет; кандидаты: ' + $titles)
            return $false
        }

        $hwnd = [IntPtr]([int64]$picked[0])
        $ok = [DshNative]::ForceForeground($hwnd)
        Write-WidgetLog ('focus: «' + $sessionTitle + '» -> [' + $picked[2] + '] ok=' + $ok)
        return $ok
    } catch {
        Write-WidgetLog ('focus error: ' + $_.Exception.Message)
        return $false
    }
}
# ------------------------------------------------------------------ DSH

function Get-DshHome {
    $candidates = New-Object System.Collections.Generic.List[string]
    if ($env:DSH_HOME) { [void]$candidates.Add($env:DSH_HOME) }
    if ($env:USERPROFILE) { [void]$candidates.Add((Join-Path $env:USERPROFILE '.dsh')) }

    foreach ($name in @('DeepSeek Harness.exe', 'dsh.exe')) {
        try {
            $procs = Get-CimInstance Win32_Process -Filter ("Name='" + $name + "'") -ErrorAction SilentlyContinue
            foreach ($p in @($procs)) {
                if (-not $p -or -not $p.ExecutablePath) { continue }
                $exeDir = Split-Path -Parent $p.ExecutablePath
                [void]$candidates.Add((Join-Path $exeDir '.dsh'))
                [void]$candidates.Add((Join-Path (Split-Path -Parent $exeDir) '.dsh'))
            }
        } catch { }
    }

    foreach ($root in @(
        'HKCU:\Software\Microsoft\Windows\CurrentVersion\Uninstall\*',
        'HKLM:\Software\Microsoft\Windows\CurrentVersion\Uninstall\*',
        'HKLM:\Software\WOW6432Node\Microsoft\Windows\CurrentVersion\Uninstall\*'
    )) {
        try {
            Get-ItemProperty $root -ErrorAction SilentlyContinue |
                Where-Object { $_.DisplayName -like '*DeepSeek Harness*' -and $_.InstallLocation } |
                ForEach-Object { [void]$candidates.Add((Join-Path $_.InstallLocation '.dsh')) }
        } catch { }
    }

    foreach ($candidate in ($candidates | Select-Object -Unique)) {
        if (Test-Path -LiteralPath (Join-Path $candidate 'profiles\desktop')) { return $candidate }
    }
    return $null
}

function Get-DshExe {
    foreach ($name in @('DeepSeek Harness.exe', 'dsh.exe')) {
        try {
            $procs = Get-CimInstance Win32_Process -Filter ("Name='" + $name + "'") -ErrorAction SilentlyContinue
            foreach ($p in @($procs)) {
                if ($p -and $p.ExecutablePath -and (Test-Path -LiteralPath $p.ExecutablePath)) { return $p.ExecutablePath }
            }
        } catch { }
    }

    $candidates = New-Object System.Collections.Generic.List[string]
    [void]$candidates.Add((Join-Path $env:LOCALAPPDATA 'Programs\DeepSeek Harness\DeepSeek Harness.exe'))
    [void]$candidates.Add((Join-Path ${env:ProgramFiles} 'DeepSeek Harness\DeepSeek Harness.exe'))

    foreach ($root in @(
        'HKCU:\Software\Microsoft\Windows\CurrentVersion\Uninstall\*',
        'HKLM:\Software\Microsoft\Windows\CurrentVersion\Uninstall\*',
        'HKLM:\Software\WOW6432Node\Microsoft\Windows\CurrentVersion\Uninstall\*'
    )) {
        try {
            Get-ItemProperty $root -ErrorAction SilentlyContinue |
                Where-Object { $_.DisplayName -like '*DeepSeek Harness*' } |
                ForEach-Object {
                    if ($_.InstallLocation) {
                        [void]$candidates.Add((Join-Path $_.InstallLocation 'DeepSeek Harness.exe'))
                    }
                    if ($_.DisplayIcon) {
                        $icon = ([string]$_.DisplayIcon).Split(',')[0].Trim('"')
                        if ($icon -like '*.exe') { [void]$candidates.Add($icon) }
                    }
                }
        } catch { }
    }

    foreach ($c in ($candidates | Select-Object -Unique)) {
        if ($c -and (Test-Path -LiteralPath $c)) { return $c }
    }
    return $null
}

function Open-DshWindow {
    $procs = @(Get-Process -Name 'DeepSeek Harness' -ErrorAction SilentlyContinue | Where-Object { $_.MainWindowHandle -ne 0 })
    if ($procs.Count -gt 0) {
        $h = $procs[0].MainWindowHandle
        try {
            [DshNative]::ShowWindowAsync($h, 9) | Out-Null
            [DshNative]::SetForegroundWindow($h) | Out-Null
        } catch { }
        return
    }
    $exe = Get-DshExe
    if ($exe) { Start-Process -FilePath $exe | Out-Null }
}


# Название сессии из активного окна DSH. DSH подписывает окно как «<сессия> — DeepSeek Harness»,
# поэтому опознаём по суффиксу: PID окна из песочницы может быть недоступен.
function Get-ForegroundDshTitle {
    try {
        $fg = [DshNative]::GetForegroundWindow()
        if ($fg -eq [IntPtr]::Zero) { return '' }
        $len = [DshNative]::GetWindowTextLength($fg)
        if ($len -le 0) { return '' }
        $sb = New-Object System.Text.StringBuilder ($len + 2)
        [void][DshNative]::GetWindowText($fg, $sb, $sb.Capacity)
        $title = $sb.ToString()

        $suffix = ' — DeepSeek Harness'
        if ($title.EndsWith($suffix, [System.StringComparison]::OrdinalIgnoreCase)) {
            return $title.Substring(0, $title.Length - $suffix.Length).Trim()
        }
        return ''
    } catch { return '' }
}

function ConvertTo-TitleKey([string]$text) {
    if (-not $text) { return '' }
    return ($text.ToLowerInvariant() -replace '\s+', ' ').Trim()
}

# Совпадение заголовка окна с названием сессии (DSH может дописывать к заголовку своё).
function Test-TitleMatch([string]$windowTitle, [string]$sessionTitle) {
    $a = ConvertTo-TitleKey $windowTitle
    $b = ConvertTo-TitleKey $sessionTitle
    if (-not $a -or -not $b) { return $false }
    if ($a -eq $b) { return $true }
    $short = if ($a.Length -lt $b.Length) { $a } else { $b }
    if ($short.Length -lt 6) { return $false }
    return ($a.Contains($b) -or $b.Contains($a))
}

# Отметить завершённую сессию просмотренной.
function Send-Ack([string]$id) {
    try {
        Invoke-EngineJson '/ack' 'POST' ('{"id":"' + $id + '"}') | Out-Null
        Write-WidgetLog ('ack ' + $id)
    } catch { }
}

# ------------------------------------------------------------------ настройки

# «Настройки» и «О программе» рисуются целиком сами: ни одного нативного контрола
# WinForms. Причина — нативные контролы рисуют текст через GDI в оконный DC, и на
# Windows 11 с DWM-композицией окно могло оставаться без сглаживания. Здесь весь
# текст рисует Graphics.DrawString с AntiAliasGridFit: сглаживание растеризует GDI+
# в собственном буфере, поэтому оно не зависит от ClearType и композиции окна.

function New-UiRect([int]$x, [int]$y, [int]$w, [int]$h) {
    return (New-Object System.Drawing.Rectangle($x, $y, $w, $h))
}

function New-UiTextFormat([string]$align, [bool]$wrap) {
    $sf = New-Object System.Drawing.StringFormat
    switch ($align) {
        'center' { $sf.Alignment = [System.Drawing.StringAlignment]::Center }
        'right' { $sf.Alignment = [System.Drawing.StringAlignment]::Right }
        default { $sf.Alignment = [System.Drawing.StringAlignment]::Near }
    }
    if ($wrap) {
        $sf.LineAlignment = [System.Drawing.StringAlignment]::Near
    } else {
        $sf.LineAlignment = [System.Drawing.StringAlignment]::Center
        $sf.FormatFlags = [System.Drawing.StringFormatFlags]::NoWrap
        $sf.Trimming = [System.Drawing.StringTrimming]::EllipsisCharacter
    }
    return $sf
}

# Единственный способ рисовать текст в диалогах: GDI+ с явным AntiAliasGridFit.
function Draw-UiText {
    param($g, [string]$text, $font, $color, $rect, [string]$align = 'left', [switch]$Wrap)
    if ($null -eq $text -or $text -eq '') { return }
    $g.TextRenderingHint = [System.Drawing.Text.TextRenderingHint]::AntiAliasGridFit
    $sf = New-UiTextFormat $align ([bool]$Wrap)
    $brush = New-Object System.Drawing.SolidBrush($color)
    $rf = New-Object System.Drawing.RectangleF([single]$rect.X, [single]$rect.Y, [single]$rect.Width, [single]$rect.Height)
    try { $g.DrawString($text, $font, $brush, $rf, $sf) }
    finally { $brush.Dispose(); $sf.Dispose() }
}

function Draw-UiFrame {
    param($g, $rect, $fill, $border)
    $brush = New-Object System.Drawing.SolidBrush($fill)
    try { $g.FillRectangle($brush, $rect) } finally { $brush.Dispose() }
    if ($null -ne $border) {
        $pen = New-Object System.Drawing.Pen($border, 1)
        try { $g.DrawRectangle($pen, $rect.X, $rect.Y, ($rect.Width - 1), ($rect.Height - 1)) } finally { $pen.Dispose() }
    }
}

function Draw-UiCheckGlyph {
    param($g, [int]$x, [int]$y, [bool]$checked, $accent, $line)
    if ($checked) {
        $brush = New-Object System.Drawing.SolidBrush($accent)
        try { $g.FillRectangle($brush, $x, $y, 13, 13) } finally { $brush.Dispose() }
        $pen = New-Object System.Drawing.Pen([System.Drawing.Color]::White, 1.6)
        $pen.StartCap = [System.Drawing.Drawing2D.LineCap]::Round
        $pen.EndCap = [System.Drawing.Drawing2D.LineCap]::Round
        try {
            $g.DrawLine($pen, ($x + 3), ($y + 7), ($x + 5.5), ($y + 9.5))
            $g.DrawLine($pen, ($x + 5.5), ($y + 9.5), ($x + 10), ($y + 4))
        } finally { $pen.Dispose() }
    } else {
        $pen = New-Object System.Drawing.Pen($line, 1)
        try { $g.DrawRectangle($pen, $x, $y, 12, 12) } finally { $pen.Dispose() }
    }
}

function Draw-UiRadioGlyph {
    param($g, [int]$x, [int]$y, [bool]$checked, $accent, $line)
    if ($checked) {
        $pen = New-Object System.Drawing.Pen($accent, 1)
        try { $g.DrawEllipse($pen, $x, $y, 12, 12) } finally { $pen.Dispose() }
        $brush = New-Object System.Drawing.SolidBrush($accent)
        try { $g.FillEllipse($brush, ($x + 3), ($y + 3), 6, 6) } finally { $brush.Dispose() }
    } else {
        $pen = New-Object System.Drawing.Pen($line, 1)
        try { $g.DrawEllipse($pen, $x, $y, 12, 12) } finally { $pen.Dispose() }
    }
}

# Выпадающий список — отдельное безрамочное окно того же класса и с той же отрисовкой.
# Нативных ComboBox/ContextMenuStrip в диалогах нет.
function Show-UiPopup {
    param(
        $Owner,
        [string[]]$Items,
        [int]$Selected,
        [System.Drawing.Rectangle]$FieldScreen,
        $Font,
        [scriptblock]$OnPick,
        [scriptblock]$OnShown
    )
    $itemH = 26
    $pad = 4
    $popupW = [int]$FieldScreen.Width
    $popupH = $pad * 2 + $Items.Count * $itemH
    $popup = New-Object DshCardForm
    $popup.FormBorderStyle = [System.Windows.Forms.FormBorderStyle]::None
    $popup.ShowInTaskbar = $false
    $popup.TopMost = $true
    $popup.StartPosition = [System.Windows.Forms.FormStartPosition]::Manual
    $popup.Width = $popupW
    $popup.Height = $popupH
    $popup.BackColor = $script:clrField
    $popup.Text = 'DSH Widget list'
    $popup.AutoScaleMode = [System.Windows.Forms.AutoScaleMode]::None
    $popup.KeyPreview = $true
    $wa = [System.Windows.Forms.Screen]::FromPoint($FieldScreen.Location).WorkingArea
    $top = [int]($FieldScreen.Bottom + 2)
    if (($top + $popupH) -gt ($wa.Bottom - 4)) { $top = [int]($FieldScreen.Top - $popupH - 2) }
    if ($top -lt ($wa.Top + 4)) { $top = $wa.Top + 4 }
    # По горизонтали тоже держимся рабочей области: список не должен уезжать за край.
    $left = [int]$FieldScreen.Left
    if (($left + $popupW) -gt ($wa.Right - 4)) { $left = [int]($wa.Right - $popupW - 4) }
    if ($left -lt ($wa.Left + 4)) { $left = $wa.Left + 4 }
    $popup.Left = $left
    $popup.Top = $top
    $hover = -1
    $closing = $false
    $ready = $false
    $popup.Add_HandleCreated({
        try {
            # Регион, как у остальных окон: скругление без DWM-прозрачности.
            if (-not [DshNative]::ApplyRoundRegion($popup.Handle, $popup.Width, $popup.Height, 8)) {
                [void][DshNative]::RoundCorners($popup.Handle)
            }
        } catch { }
    })
    $popup.Add_Paint({
        param($sender, $e)
        $g = $e.Graphics
        $g.SmoothingMode = [System.Drawing.Drawing2D.SmoothingMode]::AntiAlias
        $g.TextRenderingHint = [System.Drawing.Text.TextRenderingHint]::AntiAliasGridFit
        $g.Clear($script:clrField)
        for ($i = 0; $i -lt $Items.Count; $i++) {
            $iy = $pad + $i * $itemH
            if ($i -eq $hover) {
                $hb = New-Object System.Drawing.SolidBrush($script:clrButton)
                try { $g.FillRectangle($hb, 1, $iy, ($popup.Width - 2), $itemH) } finally { $hb.Dispose() }
            }
            $col = $script:clrText
            if ($i -eq $Selected) { $col = $script:accentByState['working'] }
            Draw-UiText $g ([string]$Items[$i]) $Font $col (New-UiRect 10 $iy ($popup.Width - 20) $itemH) 'left'
        }
        $pen = New-Object System.Drawing.Pen($script:clrBorder, 1)
        try { $g.DrawRectangle($pen, 0, 0, ($popup.Width - 1), ($popup.Height - 1)) } finally { $pen.Dispose() }
    })
    $popup.Add_MouseMove({
        param($sender, $e)
        $idx = -1
        if ($e.Y -ge $pad -and $e.Y -lt ($pad + $Items.Count * $itemH)) {
            $idx = [int][math]::Floor(($e.Y - $pad) / $itemH)
        }
        if ($idx -ne $hover) { $hover = $idx; $popup.Invalidate() }
    })
    $popup.Add_MouseDown({
        param($sender, $e)
        if ($e.Button -ne [System.Windows.Forms.MouseButtons]::Left) { return }
        $idx = -1
        if ($e.Y -ge $pad -and $e.Y -lt ($pad + $Items.Count * $itemH)) {
            $idx = [int][math]::Floor(($e.Y - $pad) / $itemH)
        }
        $closing = $true
        if ($idx -ge 0 -and $OnPick) { & $OnPick $idx }
        $popup.Close()
    })
    $popup.Add_Shown({ $ready = $true })
    $popup.Add_Deactivate({
        if ($ready -and -not $closing) { $closing = $true; $popup.Close() }
    })
    $popup.Add_KeyDown({
        param($sender, $e)
        if ($e.KeyCode -eq [System.Windows.Forms.Keys]::Escape) { $closing = $true; $popup.Close() }
    })
    $popup.Show($Owner)
    # Ссылку на список запоминаем до вложенного цикла: иначе клик мимо не увидит,
    # что список открыт (функция блокируется, пока список жив).
    if ($OnShown) { & $OnShown $popup }
    # Не ShowDialog: окно-владелец должно оставаться кликабельным, чтобы клик мимо
    # закрывал список. Крутим сообщения сами, пока список виден — заодно остаются
    # живы замыкания обработчиков.
    while ($popup.Visible) {
        [System.Windows.Forms.Application]::DoEvents()
        Start-Sleep -Milliseconds 10
    }
    return $popup
}

function Show-SettingsWindow {
    param([int]$AutoCloseMs = 0, [string]$ShotPath = '', [switch]$SaveOnClose)

    # Функциональному тесту нужно живое окно: таймер авто-закрытия выключен.
    # DSH_WIDGET_TEST_HOLD — тестовый хук: держит окно открытым для кликов Win32-мышью.
    if ($env:DSH_WIDGET_TEST_HOLD -eq '1') { $AutoCloseMs = 0 }

    $bg = $script:clrBg
    $fg = $script:clrText
    $dim = $script:clrDim
    $muted = $script:clrMuted
    $fieldBg = $script:clrField
    $btnBg = $script:clrButton
    $line = $script:clrBorder
    $fieldLine = [System.Drawing.Color]::FromArgb(255, 58, 61, 70)
    $accent = $script:accentByState['working']

    $W = 680; $H = 660
    $left = 24; $right = 356
    $colW = 300
    $fieldH = 24
    $rowH = 20

    $pluginInstalled = $false
    try {
        $dshHome = Get-DshHome
        if ($dshHome) {
            $manifest = Join-Path (Join-Path (Join-Path $dshHome 'profiles') 'desktop') 'package.json'
            if (Test-Path -LiteralPath $manifest) {
                $pkg = Get-Content -LiteralPath $manifest -Raw -Encoding UTF8 | ConvertFrom-Json
                $pluginInstalled = @($pkg.dsh.profile.bundles) -contains '@local/dsh-widget-bridge'
            }
        }
    } catch { }

    $dlg = New-Object DshCardForm
    $dlg.Width = $W; $dlg.Height = $H
    $dlg.BackColor = $bg
    $dlg.TopMost = $false
    $dlg.ShowInTaskbar = $true
    $dlg.Text = T 'Настройки виджета'
    $dlg.FormBorderStyle = [System.Windows.Forms.FormBorderStyle]::None
    if ($script:appIcon) { $dlg.Icon = $script:appIcon }
    $dlg.StartPosition = [System.Windows.Forms.FormStartPosition]::CenterScreen
    $dlg.MaximizeBox = $false
    $dlg.MinimizeBox = $false
    $dlg.KeyPreview = $true
    $dlg.Add_HandleCreated({
        try {
            if (-not [DshNative]::ApplyRoundRegion($dlg.Handle, $dlg.Width, $dlg.Height, 14)) {
                [void][DshNative]::RoundCorners($dlg.Handle)
            }
        } catch { }
    })

    $sectionFont = New-Object System.Drawing.Font($script:fontLabel.FontFamily, 8, [System.Drawing.FontStyle]::Bold)
    $labelFont = New-Object System.Drawing.Font($script:fontDetail.FontFamily, 9, [System.Drawing.FontStyle]::Regular)
    $titleFont = New-Object System.Drawing.Font($script:fontTitle.FontFamily, 14, [System.Drawing.FontStyle]::Bold)
    $closeFont = New-Object System.Drawing.Font($script:fontLabel.FontFamily, 11)
    $hintFont = $script:fontDetail

    # ---------------- исходные значения
    $modeCurrent = [string]$script:config.launchMode
    if ($modeCurrent -ne 'plugin' -and $modeCurrent -ne 'startup' -and $modeCurrent -ne 'manual') {
        $modeCurrent = if ($pluginInstalled) { 'plugin' } else { 'manual' }
    }
    if ($modeCurrent -eq 'plugin' -and -not $pluginInstalled) { $modeCurrent = 'manual' }

    $rowPlugin = 96
    if ($pluginInstalled) { $startupTop = 120; $manualTop = 144; $hintTop = 170 }
    else { $startupTop = 96; $manualTop = 120; $hintTop = 146 }

    $baseHints = @{
        plugin = T 'Виджет откроется вместе с DSH и закроется вместе с ним.'
        startup = T 'Виджет будет работать всегда, даже если DSH закрыт.'
        manual = T 'Запуск только ярлыком из «Пуск». Автозапуска нет.'
    }
    $pluginNote = ''
    if (-not $pluginInstalled) { $pluginNote = T 'Плагин не установлен: режим «вместе с DSH» недоступен. Переустановите виджет.' }
    $hints = @{
        plugin = $baseHints.plugin
        startup = if ($pluginNote) { $pluginNote + "`n" + $baseHints.startup } else { $baseHints.startup }
        manual = if ($pluginNote) { $pluginNote + "`n" + $baseHints.manual } else { $baseHints.manual }
    }

    $themeIndex = switch ([string]$script:config.theme) { 'light' { 1 } 'dark' { 2 } default { 0 } }
    $soundIndex = switch ([string]$script:config.soundMode) {
        'system' { 1 }
        'off' { 2 }
        default { if ([bool]$script:config.sound) { 0 } else { 2 } }
    }
    $langValues = @('auto', 'en', 'ru', 'zh-CN')
    $langIndex = [array]::IndexOf($langValues, [string]$script:config.language)
    if ($langIndex -lt 0) { $langIndex = 0 }
    $sourceIndex = switch ([string]$script:config.balanceSource) { 'apikey' { 1 } 'off' { 2 } default { 0 } }
    $doneValue = [int]$script:config.doneVisibleSec
    if ($doneValue -lt 30) { $doneValue = 30 }
    if ($doneValue -gt 3600) { $doneValue = 3600 }
    $maxValue = [int]$script:config.maxSessions
    if ($maxValue -lt 1) { $maxValue = 1 }
    if ($maxValue -gt 5) { $maxValue = 5 }
    $opacityValue = [int]$script:config.opacity
    if ($opacityValue -lt 50) { $opacityValue = 50 }
    if ($opacityValue -gt 100) { $opacityValue = 100 }

    # Единственное состояние окна: на нём построены и отрисовка, и хит-тест.
    $st = [pscustomobject]@{
        Mode = $modeCurrent
        TopMost = [bool]$script:config.topMost
        Accent = [bool]$script:config.accentBar
        Balance = [bool]$script:config.balance
        ThemeIdx = [int]$themeIndex
        SoundIdx = [int]$soundIndex
        LangIdx = [int]$langIndex
        SourceIdx = [int]$sourceIndex
        DoneSec = $doneValue
        MaxSessions = $maxValue
        Opacity = $opacityValue
        KeyText = [string]$script:config.balanceApiKey
        KeyCaret = 0
        KeyFocus = $false
        Hover = ''
        DragSlider = $false
        Popup = $null
    }

    # ---------------- зоны интерактива
    $zones = New-Object System.Collections.Generic.List[object]
    function Add-Zone([string]$id, [int]$x, [int]$y, [int]$w, [int]$h) {
        $zones.Add(@{ id = $id; x = $x; y = $y; w = $w; h = $h })
    }
    function Get-Zone([int]$px, [int]$py) {
        foreach ($z in $zones) {
            if ($px -ge $z.x -and $px -lt ($z.x + $z.w) -and $py -ge $z.y -and $py -lt ($z.y + $z.h)) { return [string]$z.id }
        }
        return ''
    }

    Add-Zone 'close' ($W - 46) 12 30 30
    if ($pluginInstalled) { Add-Zone 'radio-plugin' $left $rowPlugin $colW $rowH }
    Add-Zone 'radio-startup' $left $startupTop $colW $rowH
    Add-Zone 'radio-manual' $left $manualTop $colW $rowH
    Add-Zone 'check-topmost' $left 264 $colW $rowH
    Add-Zone 'btn-reset' $left 294 210 28
    Add-Zone 'dd-theme' $left 398 190 28
    Add-Zone 'check-accent' $left 434 $colW $rowH
    Add-Zone 'slider' $left 482 210 20
    Add-Zone 'dd-lang' $left 544 220 28
    Add-Zone 'dd-sound' $right 116 $colW 28
    Add-Zone 'num-done-minus' $right 218 18 $fieldH
    Add-Zone 'num-done-plus' ($right + 80 - 18) 218 18 $fieldH
    Add-Zone 'num-sessions-minus' $right 308 16 $fieldH
    Add-Zone 'num-sessions-plus' ($right + 70 - 16) 308 16 $fieldH
    Add-Zone 'check-balance' $right 386 $colW $rowH
    Add-Zone 'dd-source' $right 430 $colW 28
    # Поле ключа существует только при источнике «Свой ключ»: зоны добавляются и
    # убираются вместе с ним, чтобы клик по пустому месту не включал невидимый фокус.
    function Sync-KeyZones {
        $has = $false
        for ($i = 0; $i -lt $zones.Count; $i++) { if ($zones[$i].id -eq 'key-field') { $has = $true; break } }
        if ($st.SourceIdx -eq 1 -and -not $has) {
            $zones.Add(@{ id = 'key-field'; x = $right; y = 482; w = 220; h = $fieldH })
            $zones.Add(@{ id = 'key-link'; x = ($right + 196); y = 512; w = 104; h = 16 })
        } elseif ($st.SourceIdx -ne 1 -and $has) {
            for ($i = $zones.Count - 1; $i -ge 0; $i--) {
                if ($zones[$i].id -eq 'key-field' -or $zones[$i].id -eq 'key-link') { $zones.RemoveAt($i) }
            }
        }
    }
    Sync-KeyZones
    Add-Zone 'btn-defaults' $left ($H - 48) 210 32
    Add-Zone 'btn-cancel' ($W - 290) ($H - 48) 118 32
    Add-Zone 'btn-save' ($W - 164) ($H - 48) 140 32

    # Открыть свой список под полем; повторный клик по полю закрывает его.
    function Open-Dropdown([string[]]$items, [int]$selected, [int]$x, [int]$y, [int]$w, [int]$h, [scriptblock]$pick) {
        if ($st.Popup -and $st.Popup.Visible) {
            try { $st.Popup.Close() } catch { }
            $st.Popup = $null
            return
        }
        $pt = $dlg.PointToScreen((New-Object System.Drawing.Point($x, $y)))
        $fieldScreen = New-Object System.Drawing.Rectangle($pt.X, $pt.Y, $w, $h)
        [void](Show-UiPopup -Owner $dlg -Items $items -Selected $selected -FieldScreen $fieldScreen -Font $labelFont -OnPick $pick -OnShown {
                param($p)
                $st.Popup = $p
            })
        $st.Popup = $null
    }

    $accentSave = [System.Drawing.Color]::FromArgb(255, 58, 108, 210)
    $accentSaveBorder = [System.Drawing.Color]::FromArgb(255, 76, 141, 255)
    $accentSaveHover = [System.Drawing.Color]::FromArgb(255, 70, 124, 228)

    # ---------------- сохранение (то же поведение, что у прежних кнопок)
    $saveAction = {
        $oldLanguage = [string]$script:config.language
        $mode = [string]$st.Mode

        if ($mode -eq 'plugin' -and -not $pluginInstalled) {
            try {
                [void][System.Windows.Forms.MessageBox]::Show(
                    (T 'Плагин bridge не установлен в профиль DSH. Виджет будет запускаться вручную — переустановите виджет, чтобы включить режим «вместе с DSH».'),
                    (T 'Режим запуска'), 'OK', 'Information')
            } catch { }
            $mode = 'manual'
        }

        $script:config.launchMode = $mode
        $script:config.autostart = ($mode -eq 'startup')
        Set-Autostart ($mode -eq 'startup')

        if ($mode -ne 'plugin' -and $pluginInstalled) {
            try {
                $remover = Join-Path $scriptDir 'tools\remove-plugin.ps1'
                if (Test-Path -LiteralPath $remover) {
                    $quoted = '"' + $remover + '"'
                    Start-Process -FilePath 'powershell.exe' -ArgumentList @('-NoProfile', '-ExecutionPolicy', 'Bypass', '-File', $quoted, '-Quiet') -WindowStyle Hidden | Out-Null
                }
            } catch { }
        }

        $script:config.topMost = [bool]$st.TopMost
        $script:config.theme = @('system', 'light', 'dark')[[int]$st.ThemeIdx]
        $soundIdx = [int]$st.SoundIdx
        $script:config.sound = ($soundIdx -ne 2)
        $script:config.soundMode = @('builtin', 'system', 'off')[$soundIdx]
        $script:customSoundBroken = $false
        $script:config.doneVisibleSec = [int]$st.DoneSec
        $script:config.maxSessions = [int]$st.MaxSessions
        $script:config.opacity = [int]$st.Opacity
        $script:config.accentBar = [bool]$st.Accent
        $script:config.balance = [bool]$st.Balance
        $script:config.balanceSource = @('account', 'apikey', 'off')[[int]$st.SourceIdx]
        $script:config.balanceApiKey = ([string]$st.KeyText).Trim()
        $script:config.language = $langValues[[int]$st.LangIdx]
        $script:config.exitWhenDshClosedMin = $(if ($mode -eq 'plugin') { 5 } else { 0 })

        # Пользователь явно выбрал режим — отложенный finisher не должен его перезаписать.
        Remove-Item -LiteralPath (Join-Path $scriptDir 'pending-plugin.json') -Force -ErrorAction SilentlyContinue
        Save-Config

        if ([string]$script:config.language -ne $oldLanguage) {
            $dlg.Close()
            Restart-Widget
            return
        }

        $form.TopMost = [bool]$script:config.topMost
        $form.Opacity = [double]([math]::Max(50, [math]::Min(100, [int]$script:config.opacity))) / 100.0
        Set-ThemePalette (Get-EffectiveTheme)
        $form.BackColor = $script:clrBg
        if ($script:cardVisible -and -not $form.Visible) { $form.Show() }

        try { Invoke-EngineJson '/balance/refresh' | Out-Null } catch { }

        Update-Snapshot
        $form.Invalidate()
        $dlg.Close()
    }

    # ---------------- вспомогательные элементы отрисовки
    function Draw-Stepper($g, [string]$minusId, [string]$plusId, [int]$x, [int]$y, [int]$w, [int]$value, [int]$min, [int]$max) {
        Draw-UiFrame $g (New-UiRect ($x + 1) $y ($w - 2) $fieldH) $fieldBg $fieldLine
        if ($st.Hover -eq $minusId) {
            $hb = New-Object System.Drawing.SolidBrush($btnBg)
            try { $g.FillRectangle($hb, ($x + 1), ($y + 1), 17, ($fieldH - 2)) } finally { $hb.Dispose() }
        }
        if ($st.Hover -eq $plusId) {
            $hb = New-Object System.Drawing.SolidBrush($btnBg)
            try { $g.FillRectangle($hb, ($x + $w - 18), ($y + 1), 17, ($fieldH - 2)) } finally { $hb.Dispose() }
        }
        $minusCol = $fg
        if ($value -le $min) { $minusCol = $dim }
        $plusCol = $fg
        if ($value -ge $max) { $plusCol = $dim }
        Draw-UiText $g '−' $labelFont $minusCol (New-UiRect ($x + 1) $y 17 $fieldH) 'center'
        Draw-UiText $g '+' $labelFont $plusCol (New-UiRect ($x + $w - 18) $y 17 $fieldH) 'center'
        Draw-UiText $g ([string]$value) $labelFont $fg (New-UiRect ($x + 18) $y ($w - 36) $fieldH) 'center'
    }

    function Draw-DropdownField($g, [string]$id, [int]$x, [int]$y, [int]$w, [string]$text) {
        $fill = $fieldBg
        if ($st.Hover -eq $id) { $fill = $btnBg }
        Draw-UiFrame $g (New-UiRect $x $y $w 28) $fill $fieldLine
        Draw-UiText $g $text $labelFont $fg (New-UiRect ($x + 10) $y ($w - 34) 28) 'left'
        $pen = New-Object System.Drawing.Pen($dim, 1.6)
        try {
            $g.DrawLine($pen, ($x + $w - 21), ($y + 11), ($x + $w - 16), ($y + 16))
            $g.DrawLine($pen, ($x + $w - 16), ($y + 16), ($x + $w - 11), ($y + 11))
        } finally { $pen.Dispose() }
    }

    function Draw-UiButton($g, [string]$id, [int]$x, [int]$y, [int]$w, [int]$h, [string]$text, $back, $fore, $border, $hoverCol) {
        $fill = $back
        if ($st.Hover -eq $id) { $fill = $hoverCol }
        Draw-UiFrame $g (New-UiRect $x $y $w $h) $fill $border
        Draw-UiText $g $text $labelFont $fore (New-UiRect ($x + 4) $y ($w - 8) $h) 'center'
    }

    # ---------------- отрисовка окна
    $dlg.Add_Paint({
        param($sender, $e)
        $g = $e.Graphics
        $g.SmoothingMode = [System.Drawing.Drawing2D.SmoothingMode]::AntiAlias
        $g.TextRenderingHint = [System.Drawing.Text.TextRenderingHint]::AntiAliasGridFit
        $g.Clear($bg)

        $pen = New-Object System.Drawing.Pen($line, 1)
        try {
            $path = New-RoundedPath 0.5 0.5 ($W - 1.5) ($H - 1.5) 13
            $g.DrawPath($pen, $path)
            $path.Dispose()
            $g.DrawLine($pen, 0, 54, $W, 54)
            $g.DrawLine($pen, 0, ($H - 60), $W, ($H - 60))
        } finally { $pen.Dispose() }

        # заголовок и крестик
        Draw-UiText $g (T 'Настройки виджета') $titleFont $fg (New-UiRect $left 12 420 30) 'left'
        if ($st.Hover -eq 'close') {
            $hb = New-Object System.Drawing.SolidBrush($btnBg)
            try { $g.FillRectangle($hb, ($W - 46), 12, 30, 30) } finally { $hb.Dispose() }
        }
        $closeCol = $dim
        if ($st.Hover -eq 'close') { $closeCol = $fg }
        Draw-UiText $g '✕' $closeFont $closeCol (New-UiRect ($W - 46) 12 30 30) 'center'

        # ---- левая колонка
        Draw-UiText $g (T 'ЗАПУСК') $sectionFont $dim (New-UiRect $left 72 300 16) 'left'

        $radioRows = @()
        if ($pluginInstalled) { $radioRows += @{ id = 'radio-plugin'; y = $rowPlugin; mode = 'plugin'; text = (T 'Вместе с DeepSeek Harness') } }
        $radioRows += @{ id = 'radio-startup'; y = $startupTop; mode = 'startup'; text = (T 'При входе в Windows') }
        $radioRows += @{ id = 'radio-manual'; y = $manualTop; mode = 'manual'; text = (T 'Только вручную, по ярлыку') }
        foreach ($r in $radioRows) {
            $checked = ($st.Mode -eq [string]$r.mode)
            Draw-UiRadioGlyph $g ($left + 1) ([int]$r.y + 3) $checked $accent $line
            Draw-UiText $g ([string]$r.text) $labelFont $fg (New-UiRect ($left + 19) ([int]$r.y) ($colW - 19) $rowH) 'left'
        }
        Draw-UiText $g ([string]$hints[[string]$st.Mode]) $hintFont $muted (New-UiRect $left $hintTop 300 64) 'left' -Wrap

        Draw-UiText $g (T 'ОКНО') $sectionFont $dim (New-UiRect $left 240 300 16) 'left'
        Draw-UiCheckGlyph $g ($left + 1) 266 $st.TopMost $accent $line
        Draw-UiText $g (T 'Поверх всех окон') $labelFont $fg (New-UiRect ($left + 19) 264 ($colW - 19) $rowH) 'left'
        Draw-UiButton $g 'btn-reset' $left 294 210 28 (T 'Вернуть виджет в угол') $btnBg $fg $line $script:clrBgHover

        Draw-UiText $g (T 'ОФОРМЛЕНИЕ') $sectionFont $dim (New-UiRect $left 356 300 16) 'left'
        Draw-UiText $g (T 'Тема') $labelFont $fg (New-UiRect $left 380 100 18) 'left'
        $themeNames = @((T 'Как в системе'), (T 'Светлая'), (T 'Тёмная'))
        Draw-DropdownField $g 'dd-theme' $left 398 190 ([string]$themeNames[[int]$st.ThemeIdx])
        Draw-UiCheckGlyph $g ($left + 1) 436 $st.Accent $accent $line
        Draw-UiText $g (T 'Цвет индикатора и названия как в Windows') $labelFont $fg (New-UiRect ($left + 19) 434 ($colW - 19) $rowH) 'left'

        Draw-UiText $g ((T 'Прозрачность виджета') + ':  ' + [string]$st.Opacity + '%') $labelFont $fg (New-UiRect $left 462 260 18) 'left'
        # ползунок 50..100: свой трек и кружок
        $pad = 7; $trackY = 492; $span = 210 - $pad * 2
        $trackPen = New-Object System.Drawing.Pen($fieldLine, 3)
        try { $g.DrawLine($trackPen, ($left + $pad), $trackY, ($left + $pad + $span), $trackY) } finally { $trackPen.Dispose() }
        $knobPos = $left + $pad + [int]($span * (($st.Opacity - 50) / 50.0))
        $accentBrush = New-Object System.Drawing.SolidBrush($accent)
        try { $g.FillRectangle($accentBrush, ($left + $pad), ($trackY - 1), [int]($knobPos - ($left + $pad)), 2) } finally { $accentBrush.Dispose() }
        $knob = New-Object System.Drawing.SolidBrush($fg)
        try { $g.FillEllipse($knob, ($knobPos - 6), ($trackY - 6), 12, 12) } finally { $knob.Dispose() }

        Draw-UiText $g (T 'Язык') $sectionFont $dim (New-UiRect $left 520 300 16) 'left'
        $langNames = @((T 'Авто'), 'English', (T 'Русский'), '简体中文')
        Draw-DropdownField $g 'dd-lang' $left 544 220 ([string]$langNames[[int]$st.LangIdx])
        Draw-UiText $g (T 'Применится после перезапуска виджета.') $hintFont $muted (New-UiRect $left 578 300 16) 'left'

        # ---- правая колонка
        Draw-UiText $g (T 'УВЕДОМЛЕНИЯ') $sectionFont $dim (New-UiRect $right 72 300 16) 'left'
        Draw-UiText $g (T 'Звук завершения') $labelFont $fg (New-UiRect $right 96 200 18) 'left'
        $soundNames = @((T 'Встроенный «тук-тук»'), (T 'Системный сигнал Windows'), (T 'Без звука'))
        Draw-DropdownField $g 'dd-sound' $right 116 $colW ([string]$soundNames[[int]$st.SoundIdx])
        Draw-UiText $g (T 'При ошибке звучит системный сигнал Windows.') $hintFont $muted (New-UiRect $right 152 $colW 16) 'left'

        Draw-UiText $g (T 'Сколько секунд показывать «Готово» и ошибку') $labelFont $fg (New-UiRect $right 200 $colW 18) 'left'
        Draw-Stepper $g 'num-done-minus' 'num-done-plus' $right 218 80 $st.DoneSec 30 3600

        Draw-UiText $g (T 'ВИДЖЕТ') $sectionFont $dim (New-UiRect $right 266 300 16) 'left'
        Draw-UiText $g (T 'Сколько сессий показывать одновременно') $labelFont $fg (New-UiRect $right 290 $colW 18) 'left'
        Draw-Stepper $g 'num-sessions-minus' 'num-sessions-plus' $right 308 70 $st.MaxSessions 1 5

        Draw-UiText $g (T 'БАЛАНС DEEPSEEK') $sectionFont $dim (New-UiRect $right 362 300 16) 'left'
        Draw-UiCheckGlyph $g ($right + 1) 388 $st.Balance $accent $line
        Draw-UiText $g (T 'Показывать баланс DeepSeek') $labelFont $fg (New-UiRect ($right + 19) 386 ($colW - 19) $rowH) 'left'
        Draw-UiText $g (T 'Откуда брать баланс') $labelFont $fg (New-UiRect $right 412 200 18) 'left'
        $sourceNames = @((T 'Аккаунт DeepSeek (как в DSH)'), (T 'Свой ключ DeepSeek'), (T 'Выключен'))
        Draw-DropdownField $g 'dd-source' $right 430 $colW ([string]$sourceNames[[int]$st.SourceIdx])

        if ($st.SourceIdx -eq 1) {
            Draw-UiText $g (T 'Ключ DeepSeek') $labelFont $fg (New-UiRect $right 464 200 18) 'left'
            Draw-UiFrame $g (New-UiRect $right 482 220 $fieldH) $fieldBg $fieldLine
            $mask = '*' * ([string]$st.KeyText).Length
            Draw-UiText $g $mask $labelFont $fg (New-UiRect ($right + 8) 482 204 $fieldH) 'left'
            if ($st.KeyFocus) {
                $gw = 0
                if ($mask.Length -gt 0) {
                    $gw = $g.MeasureString($mask.Substring(0, [math]::Min([int]$st.KeyCaret, $mask.Length)), $labelFont).Width
                }
                $caretPen = New-Object System.Drawing.Pen($fg, 1)
                try { $g.DrawLine($caretPen, [int]($right + 8 + $gw), 486, [int]($right + 8 + $gw), 502) } finally { $caretPen.Dispose() }
            }
            Draw-UiText $g (T 'Хранится локально в config.json') $hintFont $muted (New-UiRect $right 512 190 16) 'left'
            $linkCol = $accent
            if ($st.Hover -eq 'key-link') { $linkCol = $fg }
            Draw-UiText $g (T 'Где взять ключ?') $hintFont $linkCol (New-UiRect ($right + 196) 512 104 16) 'left'
        }

        # ---- подвал
        Draw-UiButton $g 'btn-defaults' $left ($H - 48) 210 32 (T 'Вернуть по умолчанию') $btnBg $fg $line $script:clrBgHover
        Draw-UiButton $g 'btn-cancel' ($W - 290) ($H - 48) 118 32 (T 'Отмена') $btnBg $fg $line $script:clrBgHover
        Draw-UiButton $g 'btn-save' ($W - 164) ($H - 48) 140 32 (T 'Сохранить') $accentSave ([System.Drawing.Color]::White) $accentSaveBorder $accentSaveHover
    })

    # ---------------- хит-тест и клавиатура
    $dlg.Add_MouseDown({
        param($sender, $e)
        if ($e.Button -ne [System.Windows.Forms.MouseButtons]::Left) { return }
        $px = [int]$e.X; $py = [int]$e.Y

        # Клик мимо открытого списка — просто закрыть его, не обрабатывая клик.
        if ($st.Popup) {
            if ($st.Popup.Visible) {
                try { $st.Popup.Close() } catch { }
                $st.Popup = $null
                return
            }
            $st.Popup = $null
        }

        # Перетаскивание окна за шапку (кроме крестика).
        if ($py -lt 54 -and -not ($px -ge ($W - 46) -and $px -le ($W - 16) -and $py -ge 12 -and $py -le 42)) {
            try { [DshNative]::BeginDrag($dlg.Handle) } catch { }
            return
        }

        $id = Get-Zone $px $py
        if ($id -ne 'key-field') { $st.KeyFocus = $false }

        switch ($id) {
            'close' { $dlg.Close() }
            'radio-plugin' { $st.Mode = 'plugin'; $dlg.Invalidate() }
            'radio-startup' { $st.Mode = 'startup'; $dlg.Invalidate() }
            'radio-manual' { $st.Mode = 'manual'; $dlg.Invalidate() }
            'check-topmost' { $st.TopMost = -not $st.TopMost; $dlg.Invalidate() }
            'check-accent' { $st.Accent = -not $st.Accent; $dlg.Invalidate() }
            'check-balance' { $st.Balance = -not $st.Balance; $dlg.Invalidate() }
            'btn-reset' {
                $wa = [System.Windows.Forms.Screen]::PrimaryScreen.WorkingArea
                $form.Left = $wa.Right - $form.Width - 18
                $form.Top = $wa.Bottom - $form.Height - 18
                $script:config.x = $form.Left
                $script:config.y = $form.Top
                Save-Config
            }
            'dd-theme' {
                $items = @((T 'Как в системе'), (T 'Светлая'), (T 'Тёмная'))
                Open-Dropdown $items ([int]$st.ThemeIdx) $left 398 190 28 {
                    param($i)
                    $st.ThemeIdx = [int]$i
                    $dlg.Invalidate()
                }
            }
            'dd-lang' {
                $items = @((T 'Авто'), 'English', (T 'Русский'), '简体中文')
                Open-Dropdown $items ([int]$st.LangIdx) $left 544 220 28 {
                    param($i)
                    $st.LangIdx = [int]$i
                    $dlg.Invalidate()
                }
            }
            'dd-sound' {
                $items = @((T 'Встроенный «тук-тук»'), (T 'Системный сигнал Windows'), (T 'Без звука'))
                Open-Dropdown $items ([int]$st.SoundIdx) $right 116 $colW 28 {
                    param($i)
                    $st.SoundIdx = [int]$i
                    $dlg.Invalidate()
                }
            }
            'dd-source' {
                $items = @((T 'Аккаунт DeepSeek (как в DSH)'), (T 'Свой ключ DeepSeek'), (T 'Выключен'))
                Open-Dropdown $items ([int]$st.SourceIdx) $right 430 $colW 28 {
                    param($i)
                    $st.SourceIdx = [int]$i
                    Sync-KeyZones
                    $dlg.Invalidate()
                }
            }
            'num-done-minus' { $st.DoneSec = [math]::Max(30, $st.DoneSec - 30); $dlg.Invalidate() }
            'num-done-plus' { $st.DoneSec = [math]::Min(3600, $st.DoneSec + 30); $dlg.Invalidate() }
            'num-sessions-minus' { $st.MaxSessions = [math]::Max(1, $st.MaxSessions - 1); $dlg.Invalidate() }
            'num-sessions-plus' { $st.MaxSessions = [math]::Min(5, $st.MaxSessions + 1); $dlg.Invalidate() }
            'slider' {
                $st.DragSlider = $true
                $dlg.Capture = $true
                $pad = 7; $span = 210 - $pad * 2
                $rel = $px - $left - $pad
                if ($rel -lt 0) { $rel = 0 }
                if ($rel -gt $span) { $rel = $span }
                $st.Opacity = 50 + [int][math]::Round(($rel / $span) * 50)
                $dlg.Invalidate()
            }
            'key-field' {
                $st.KeyFocus = $true
                $mask = '*' * ([string]$st.KeyText).Length
                $best = $mask.Length
                try {
                    $mg = $dlg.CreateGraphics()
                    for ($i = 0; $i -le $mask.Length; $i++) {
                        $mw = 0
                        if ($i -gt 0) { $mw = $mg.MeasureString($mask.Substring(0, $i), $labelFont).Width }
                        if (($right + 8 + $mw) -ge $px) { $best = $i; break }
                    }
                    $mg.Dispose()
                } catch { }
                $st.KeyCaret = $best
                $dlg.Invalidate()
            }
            'key-link' {
                if ($st.SourceIdx -eq 1) { try { Start-Process 'https://platform.deepseek.com/api_keys' } catch { } }
            }
            'btn-defaults' {
                $st.TopMost = $true
                $st.Mode = if ($pluginInstalled) { 'plugin' } else { 'manual' }
                $st.SoundIdx = 0
                $st.ThemeIdx = 0
                $st.SourceIdx = 0
                $st.LangIdx = 0
                $st.KeyText = ''
                $st.KeyCaret = 0
                $st.KeyFocus = $false
                $st.Opacity = 100
                $st.DoneSec = 180
                $st.MaxSessions = 3
                $st.Accent = $true
                $st.Balance = $true
                Sync-KeyZones
                $dlg.Invalidate()
            }
            'btn-cancel' { $dlg.Close() }
            'btn-save' { & $saveAction }
        }
    })

    $dlg.Add_MouseMove({
        param($sender, $e)
        $px = [int]$e.X; $py = [int]$e.Y
        if ($st.DragSlider) {
            $pad = 7; $span = 210 - $pad * 2
            $rel = $px - $left - $pad
            if ($rel -lt 0) { $rel = 0 }
            if ($rel -gt $span) { $rel = $span }
            $st.Opacity = 50 + [int][math]::Round(($rel / $span) * 50)
            $dlg.Invalidate()
            return
        }
        $id = Get-Zone $px $py
        if ($id -like 'key-*' -and $st.SourceIdx -ne 1) { $id = '' }
        if ($id -ne $st.Hover) {
            $st.Hover = $id
            if ($id -ne '') { $dlg.Cursor = [System.Windows.Forms.Cursors]::Hand }
            else { $dlg.Cursor = [System.Windows.Forms.Cursors]::Default }
            $dlg.Invalidate()
        }
    })

    $dlg.Add_MouseUp({
        param($sender, $e)
        if ($st.DragSlider) { $st.DragSlider = $false; $dlg.Capture = $false }
    })

    $dlg.Add_MouseLeave({
        if ($st.Hover -ne '') { $st.Hover = ''; $dlg.Invalidate() }
    })

    $dlg.Add_KeyDown({
        param($sender, $e)
        if ($e.KeyCode -eq [System.Windows.Forms.Keys]::Escape) { $dlg.Close(); return }
        if ($e.KeyCode -eq [System.Windows.Forms.Keys]::Return) { & $saveAction; return }
        if (-not ($st.KeyFocus -and $st.SourceIdx -eq 1)) { return }
        $txt = [string]$st.KeyText
        $pos = [int]$st.KeyCaret
        if ($pos -lt 0) { $pos = 0 }
        if ($pos -gt $txt.Length) { $pos = $txt.Length }
        if ($e.Control -and $e.KeyCode -eq [System.Windows.Forms.Keys]::V) {
            try {
                $clip = [System.Windows.Forms.Clipboard]::GetText()
                if ($clip) {
                    $clean = ''
                    foreach ($ch in $clip.ToCharArray()) { if (-not [char]::IsControl($ch)) { $clean += $ch } }
                    $st.KeyText = $txt.Substring(0, $pos) + $clean + $txt.Substring($pos)
                    $st.KeyCaret = $pos + $clean.Length
                    $dlg.Invalidate()
                }
            } catch { }
            return
        }
        if ($e.KeyCode -eq [System.Windows.Forms.Keys]::Back) {
            if ($pos -gt 0) {
                $st.KeyText = $txt.Substring(0, $pos - 1) + $txt.Substring($pos)
                $st.KeyCaret = $pos - 1
                $dlg.Invalidate()
            }
            return
        }
        if ($e.KeyCode -eq [System.Windows.Forms.Keys]::Delete) {
            if ($pos -lt $txt.Length) {
                $st.KeyText = $txt.Substring(0, $pos) + $txt.Substring($pos + 1)
                $dlg.Invalidate()
            }
            return
        }
        if ($e.KeyCode -eq [System.Windows.Forms.Keys]::Left) {
            if ($pos -gt 0) { $st.KeyCaret = $pos - 1; $dlg.Invalidate() }
            return
        }
        if ($e.KeyCode -eq [System.Windows.Forms.Keys]::Right) {
            if ($pos -lt $txt.Length) { $st.KeyCaret = $pos + 1; $dlg.Invalidate() }
            return
        }
        if ($e.KeyCode -eq [System.Windows.Forms.Keys]::Home) { $st.KeyCaret = 0; $dlg.Invalidate(); return }
        if ($e.KeyCode -eq [System.Windows.Forms.Keys]::End) { $st.KeyCaret = $txt.Length; $dlg.Invalidate(); return }
    })

    $dlg.Add_KeyPress({
        param($sender, $e)
        if (-not ($st.KeyFocus -and $st.SourceIdx -eq 1)) { return }
        if ([char]::IsControl($e.KeyChar)) { return }
        $txt = [string]$st.KeyText
        $pos = [int]$st.KeyCaret
        if ($pos -lt 0) { $pos = 0 }
        if ($pos -gt $txt.Length) { $pos = $txt.Length }
        $st.KeyText = $txt.Substring(0, $pos) + $e.KeyChar + $txt.Substring($pos)
        $st.KeyCaret = $pos + 1
        $dlg.Invalidate()
    })

    if ($AutoCloseMs -gt 0) {
        $shotTimer = New-Object System.Windows.Forms.Timer
        $shotTimer.Interval = $AutoCloseMs
        $shotTimer.Add_Tick({
            $shotTimer.Stop()
            if ($ShotPath) {
                try {
                    # Снимок делаем с самого окна, а не с экрана: превью и тесты не должны
                    # зависеть от того, что сейчас происходит на мониторе (перекрытие окон).
                    $bmp = New-Object System.Drawing.Bitmap($dlg.Width, $dlg.Height)
                    $dlg.DrawToBitmap($bmp, (New-Object System.Drawing.Rectangle(0, 0, $dlg.Width, $dlg.Height)))
                    $bmp.Save($ShotPath, [System.Drawing.Imaging.ImageFormat]::Png)
                    $bmp.Dispose()
                } catch { }
            }
            if ($SaveOnClose) { & $saveAction } else { $dlg.Close() }
        })
        $shotTimer.Start()
    }

    try {
        [void]$dlg.ShowDialog($form)
    }
    finally {
        # Окно закрыто: освобождаем GDI-объекты, иначе они текут при каждом открытии.
        $sectionFont.Dispose()
        $labelFont.Dispose()
        $titleFont.Dispose()
        $closeFont.Dispose()
    }
}

# ------------------------------------------------------------------ о программе

function Show-AboutWindow {
    param([int]$AutoCloseMs = 0, [string]$ShotPath = '')
    # DSH_WIDGET_TEST_HOLD — тестовый хук: держит окно открытым для кликов Win32-мышью.
    if ($env:DSH_WIDGET_TEST_HOLD -eq '1') { $AutoCloseMs = 0 }

    $bg = $script:clrBg
    $fg = $script:clrText
    $dim = $script:clrDim
    $muted = $script:clrMuted
    $line = $script:clrBorder
    $accent = $script:accentByState['working']
    $W = 420; $H = 260

    $dlg = New-Object DshCardForm
    $dlg.Width = $W; $dlg.Height = $H
    $dlg.BackColor = $bg
    $dlg.TopMost = $false
    $dlg.ShowInTaskbar = $true
    $dlg.Text = T 'О DSH Widget'
    $dlg.FormBorderStyle = [System.Windows.Forms.FormBorderStyle]::None
    $dlg.StartPosition = [System.Windows.Forms.FormStartPosition]::CenterParent
    $dlg.KeyPreview = $true
    $dlg.AutoScaleMode = [System.Windows.Forms.AutoScaleMode]::None
    if ($script:appIcon) { $dlg.Icon = $script:appIcon }
    $dlg.Add_HandleCreated({
        try {
            if (-not [DshNative]::ApplyRoundRegion($dlg.Handle, $dlg.Width, $dlg.Height, 14)) {
                [void][DshNative]::RoundCorners($dlg.Handle)
            }
        } catch { }
    })

    $titleFont = New-Object System.Drawing.Font($script:fontStatus.FontFamily, 16, [System.Drawing.FontStyle]::Bold)
    $labelFont = New-Object System.Drawing.Font($script:fontDetail.FontFamily, 9, [System.Drawing.FontStyle]::Regular)
    $bodyFont = New-Object System.Drawing.Font($script:fontDetail.FontFamily, 9.5)
    $closeFont = New-Object System.Drawing.Font($script:fontLabel.FontFamily, 11)
    $hintFont = $script:fontDetail

    $iconBmp = $null
    try {
        $iconBmp = Get-IconFrameBitmap (Join-Path $scriptDir 'assets\DSHWidget.ico') 64
        if (-not $iconBmp) { $iconBmp = Get-IconFrameBitmap (Join-Path $scriptDir 'assets\DSHWidget.ico') 48 }
    } catch { }

    $zones = New-Object System.Collections.Generic.List[object]
    function Add-AboutZone([string]$id, [int]$x, [int]$y, [int]$w, [int]$h) {
        $zones.Add(@{ id = $id; x = $x; y = $y; w = $w; h = $h })
    }
    function Get-AboutZone([int]$px, [int]$py) {
        foreach ($z in $zones) {
            if ($px -ge $z.x -and $px -lt ($z.x + $z.w) -and $py -ge $z.y -and $py -lt ($z.y + $z.h)) { return [string]$z.id }
        }
        return ''
    }

    Add-AboutZone 'close' ($W - 40) 8 28 28
    Add-AboutZone 'link-github' 86 176 310 16
    Add-AboutZone 'link-folder' 24 220 220 16

    $hover = ''
    $dlg.Add_Paint({
        param($sender, $e)
        $g = $e.Graphics
        $g.SmoothingMode = [System.Drawing.Drawing2D.SmoothingMode]::AntiAlias
        $g.TextRenderingHint = [System.Drawing.Text.TextRenderingHint]::AntiAliasGridFit
        $g.Clear($bg)
        $pen = New-Object System.Drawing.Pen($line, 1)
        try {
            $path = New-RoundedPath 0.5 0.5 ($W - 1.5) ($H - 1.5) 14
            $g.DrawPath($pen, $path)
            $path.Dispose()
            $g.DrawLine($pen, 0, 58, $W, 58)
        } finally { $pen.Dispose() }

        if ($iconBmp) { $g.DrawImage($iconBmp, (New-UiRect 20 9 40 40)) }
        Draw-UiText $g 'DSH Widget' $titleFont $fg (New-UiRect 76 9 300 28) 'left'
        Draw-UiText $g ((T 'Версия ') + $script:appVersion) $labelFont $muted (New-UiRect 78 36 220 16) 'left'

        if ($hover -eq 'close') {
            $hb = New-Object System.Drawing.SolidBrush($script:clrButton)
            try { $g.FillRectangle($hb, ($W - 40), 8, 28, 28) } finally { $hb.Dispose() }
        }
        $closeCol = $dim
        if ($hover -eq 'close') { $closeCol = $fg }
        Draw-UiText $g '✕' $closeFont $closeCol (New-UiRect ($W - 40) 8 28 28) 'center'

        Draw-UiText $g (T 'Виджет состояния DeepSeek Harness для Windows.') $bodyFont $fg (New-UiRect 24 72 372 18) 'left'
        Draw-UiText $g (T 'Показывает, чем занят агент, чего он ждёт от вас и что уже готово.') $hintFont $muted (New-UiRect 24 94 372 18) 'left'
        Draw-UiText $g (T 'Неофициальный проект. DSH не изменяется: виджет только читает локальные журналы сессий.') $hintFont $muted (New-UiRect 24 116 372 32) 'left' -Wrap

        Draw-UiText $g ((T 'Автор: ') + (T $script:author)) $labelFont $muted (New-UiRect 24 154 372 16) 'left'
        Draw-UiText $g 'GitHub' $labelFont $muted (New-UiRect 24 176 64 16) 'left'
        $gitCol = $accent
        if ($hover -eq 'link-github') { $gitCol = $fg }
        Draw-UiText $g ([string]$script:repoUrl) $hintFont $gitCol (New-UiRect 86 176 310 16) 'left'
        Draw-UiText $g (T 'Лицензия MIT') $labelFont $muted (New-UiRect 24 198 200 16) 'left'
        $foldCol = $accent
        if ($hover -eq 'link-folder') { $foldCol = $fg }
        Draw-UiText $g (T 'Открыть папку виджета') $hintFont $foldCol (New-UiRect 24 220 220 16) 'left'
    })

    $dlg.Add_MouseDown({
        param($sender, $e)
        if ($e.Button -ne [System.Windows.Forms.MouseButtons]::Left) { return }
        $px = [int]$e.X; $py = [int]$e.Y
        if ($py -lt 58 -and -not ($px -ge ($W - 40) -and $px -le ($W - 12) -and $py -ge 8 -and $py -le 36)) {
            try { [DshNative]::BeginDrag($dlg.Handle) } catch { }
            return
        }
        switch (Get-AboutZone $px $py) {
            'close' { $dlg.Close() }
            'link-github' { try { Start-Process ([string]$script:repoUrl) } catch { } }
            'link-folder' { try { Start-Process -FilePath $scriptDir } catch { } }
        }
    })

    $dlg.Add_MouseMove({
        param($sender, $e)
        $id = Get-AboutZone ([int]$e.X) ([int]$e.Y)
        if ($id -ne $hover) {
            $hover = $id
            if ($id -ne '') { $dlg.Cursor = [System.Windows.Forms.Cursors]::Hand }
            else { $dlg.Cursor = [System.Windows.Forms.Cursors]::Default }
            $dlg.Invalidate()
        }
    })

    $dlg.Add_MouseLeave({
        if ($hover -ne '') { $hover = ''; $dlg.Invalidate() }
    })

    $dlg.Add_KeyDown({
        param($sender, $e)
        if ($e.KeyCode -eq [System.Windows.Forms.Keys]::Escape) { $dlg.Close() }
    })

    if ($AutoCloseMs -gt 0) {
        $shotTimer = New-Object System.Windows.Forms.Timer
        $shotTimer.Interval = $AutoCloseMs
        $shotTimer.Add_Tick({
            $shotTimer.Stop()
            if ($ShotPath) {
                try {
                    # Снимок с окна, а не с экрана — см. комментарий в Show-SettingsWindow.
                    $bmp = New-Object System.Drawing.Bitmap($dlg.Width, $dlg.Height)
                    $dlg.DrawToBitmap($bmp, (New-Object System.Drawing.Rectangle(0, 0, $dlg.Width, $dlg.Height)))
                    $bmp.Save($ShotPath, [System.Drawing.Imaging.ImageFormat]::Png)
                    $bmp.Dispose()
                } catch { }
            }
            $dlg.Close()
        })
        $dlg.Add_Shown({ $shotTimer.Start() })
    }

    try {
        [void]$dlg.ShowDialog($form)
    }
    finally {
        # Освобождаем GDI-объекты после закрытия окна (шрифты и кадр иконки).
        $titleFont.Dispose()
        $labelFont.Dispose()
        $bodyFont.Dispose()
        $closeFont.Dispose()
        if ($iconBmp) { $iconBmp.Dispose() }
    }
}


# ------------------------------------------------------------------ трей

function Get-IconFrameBitmap([string]$path, [int]$size) {
    # В .ico кадры сжаты PNG — Icon.ToBitmap() их не понимает, поэтому достаём кадр сами.
    try {
        if (-not (Test-Path -LiteralPath $path)) { return $null }
        $bytes = [System.IO.File]::ReadAllBytes($path)
        $count = [BitConverter]::ToUInt16($bytes, 4)
        for ($i = 0; $i -lt $count; $i++) {
            $o = 6 + $i * 16
            $w = [int]$bytes[$o]
            if ($w -eq 0) { $w = 256 }
            if ($w -ne $size) { continue }
            $len = [int][BitConverter]::ToUInt32($bytes, $o + 8)
            $off = [int][BitConverter]::ToUInt32($bytes, $o + 12)
            $ms = New-Object System.IO.MemoryStream($bytes, $off, $len)
            try {
                $img = [System.Drawing.Image]::FromStream($ms)
                $bmp = New-Object System.Drawing.Bitmap($img.Width, $img.Height)
                $g = [System.Drawing.Graphics]::FromImage($bmp)
                $g.DrawImage($img, 0, 0, $img.Width, $img.Height)
                $g.Dispose(); $img.Dispose()
                return $bmp
            } finally { $ms.Dispose() }
        }
    } catch { }
    return $null
}

# Фирменная иконка трея: одна статичная, без точек состояния.
$script:trayIcon = $null
try {
    $trayIconPath = Join-Path $scriptDir 'assets\DSHWidget-Tray.ico'
    if (Test-Path -LiteralPath $trayIconPath) {
        $script:trayIcon = New-Object System.Drawing.Icon($trayIconPath)
        Write-WidgetLog 'tray icon: static branded'
    }
} catch {
    $script:trayIcon = $null
}
if (-not $script:trayIcon) {
    $script:trayIcon = [System.Drawing.SystemIcons]::Application
    Write-WidgetLog 'tray icon: fallback'
}
$script:trayStatus = ''
$script:appIcon = $null
try {
    $appIconPath = Join-Path $scriptDir 'assets\DSHWidget.ico'
    if (Test-Path -LiteralPath $appIconPath) { $script:appIcon = New-Object System.Drawing.Icon($appIconPath) }
} catch { $script:appIcon = $null }

# При выходе гасим движок и убираем иконку, иначе остаётся осиротевший node.exe.
$form.Add_FormClosing({
    try { $tray.Visible = $false; $tray.Dispose() } catch { }
    Remove-RuntimeState
    try {
        if ($script:engineProc -and -not $script:engineProc.HasExited) { $script:engineProc.Kill() }
    } catch { }
})
$tray = New-Object System.Windows.Forms.NotifyIcon
$tray.Icon = $script:trayIcon
$tray.Text = T 'Виджет DSH'
# Регистрируем иконку не сразу, а после старта цикла сообщений (см. Add_Shown):
# так оболочка надёжнее принимает Shell_NotifyIcon.
$tray.Visible = $false

# Левый клик по иконке в трее — показать/скрыть карточку.
$tray.Add_MouseClick({
    param($sender, $e)
    if ($e.Button -ne [System.Windows.Forms.MouseButtons]::Left) { return }
    $script:cardVisible = -not $script:cardVisible
    $script:manualShow = $script:cardVisible
    if ($script:cardVisible) { $script:emptySince = $null; $form.Show(); $form.BringToFront() } else { $form.Hide() }
    $miShow.Text = if ($script:cardVisible) { T 'Скрыть виджет' } else { T 'Показать виджет' }
})
$menu = New-Object System.Windows.Forms.ContextMenuStrip
$menu.ShowImageMargin = $false
$menu.Renderer = New-Object DshDarkMenuRenderer
$menu.Font = $script:fontLabel

$miShow = New-Object System.Windows.Forms.ToolStripMenuItem((T 'Показать виджет'))
$miShow.CheckOnClick = $false
$miShow.Add_Click({
    $script:cardVisible = -not $script:cardVisible
    $script:manualShow = $script:cardVisible
    if ($script:cardVisible) { $script:emptySince = $null; $form.Show(); $form.BringToFront() } else { $form.Hide() }
})

$miOpen = New-Object System.Windows.Forms.ToolStripMenuItem((T 'Открыть DeepSeek Harness'))
$miOpen.Add_Click({ Open-DshWindow })

$miSettings = New-Object System.Windows.Forms.ToolStripMenuItem((T 'Настройки…'))
$miSettings.Add_Click({ Show-SettingsWindow })

$miAbout = New-Object System.Windows.Forms.ToolStripMenuItem((T 'О программе'))
$miAbout.Add_Click({ Show-AboutWindow })

$miBalance = New-Object System.Windows.Forms.ToolStripMenuItem((T 'Обновить баланс'))
$miBalance.Add_Click({
    try { Invoke-EngineJson '/balance/refresh' | Out-Null } catch { }
    Update-Snapshot
})

$miExit = New-Object System.Windows.Forms.ToolStripMenuItem((T 'Выход'))
$miExit.Add_Click({ Exit-Widget })

[void]$menu.Items.Add($miShow)
[void]$menu.Items.Add($miOpen)
[void]$menu.Items.Add($miSettings)
[void]$menu.Items.Add($miAbout)
[void]$menu.Items.Add((New-Object System.Windows.Forms.ToolStripSeparator))
[void]$menu.Items.Add($miBalance)
[void]$menu.Items.Add((New-Object System.Windows.Forms.ToolStripSeparator))
[void]$menu.Items.Add($miExit)

$menu.Add_Opening({
    $miShow.Text = if ($script:cardVisible) { T 'Скрыть виджет' } else { T 'Показать виджет' }
    $miBalance.Enabled = [bool]$script:config.balance
})

$tray.ContextMenuStrip = $menu
$tray.Add_MouseDoubleClick({ Open-DshWindow })

# То же меню по правому клику на самой карточке — на случай, если иконка в трее
# спрятана Windows в «скрытые».
$form.ContextMenuStrip = $menu

function Set-Autostart([bool]$enable) {
    $startup = [Environment]::GetFolderPath('Startup')
    $lnk = Join-Path $startup 'DSH Widget.lnk'
    $legacy = Join-Path $startup 'DeepSeek Harness Widget.lnk'
    if ($enable) {
        $vbs = Join-Path $scriptDir 'start-widget.vbs'
        $shell = New-Object -ComObject WScript.Shell
        $sc = $shell.CreateShortcut($lnk)
        $sc.TargetPath = 'wscript.exe'
        $sc.Arguments = '"' + $vbs + '"'
        $sc.WorkingDirectory = $scriptDir
        $sc.WindowStyle = 7
        $sc.Description = T 'Виджет состояния DeepSeek Harness'
        $sc.Save()
    } else {
        foreach ($f in @($lnk, $legacy)) { if (Test-Path -LiteralPath $f) { Remove-Item -LiteralPath $f -Force } }
    }
}

# ------------------------------------------------------------------ опрос движка

$script:missedPolls = 0

# Все запросы к движку — через один helper: WebClient всегда освобождается.
function Invoke-EngineJson([string]$path, [string]$method = 'GET', [string]$body = $null) {
    $wc = New-Object System.Net.WebClient
    $wc.Proxy = $null
    $wc.Encoding = [System.Text.Encoding]::UTF8
    try {
        if ($method -eq 'POST') {
            $wc.Headers['Content-Type'] = 'application/json'
            return ($wc.UploadString("http://127.0.0.1:$($script:port)$path", 'POST', $body) | ConvertFrom-Json)
        }
        return ($wc.DownloadString("http://127.0.0.1:$($script:port)$path") | ConvertFrom-Json)
    } finally {
        $wc.Dispose()
    }
}

function Update-Snapshot {
    $paletteChanged = $false
    # Тема «как в системе»: раз в 4 секунды проверяем оформление Windows и переключаем палитру.
    if (((Get-Date) - $script:lastThemeCheck).TotalSeconds -gt 4) {
        $script:lastThemeCheck = Get-Date
        $want = Get-EffectiveTheme
        $hc = [bool][System.Windows.Forms.SystemInformation]::HighContrast
        # Акцент Windows меняется отдельно от темы — сравниваем и его, иначе спиннер не перекрасится.
        $accentNow = $null
        if ($hc -or [bool]$script:config.accentBar) { $accentNow = Get-SystemAccentColor }
        $accentChanged = [bool]($accentNow -and $script:accentColor -and ($accentNow.ToArgb() -ne $script:accentColor.ToArgb()))
        if ($accentChanged) { Write-WidgetLog ('accent: #' + $accentNow.R.ToString('X2') + $accentNow.G.ToString('X2') + $accentNow.B.ToString('X2')) }
        if ($want -ne $script:theme -or $hc -ne $script:highContrast -or $accentChanged) {
            Set-ThemePalette $want
            $form.BackColor = $script:clrBg
            $paletteChanged = $true
        }
    }

    # Get-Process недёшев — проверяем не чаще раза в 3 секунды.
    if (((Get-Date) - $script:lastDshCheck).TotalSeconds -gt 3) {
        $script:lastDshCheck = Get-Date
        $script:dshRunning = @(Get-Process -Name 'DeepSeek Harness' -ErrorAction SilentlyContinue).Count -gt 0
    }

    # Авто-выход: если DSH закрыт дольше N минут, виджет завершается, чтобы не висеть в процессах.
    if ($script:dshRunning) {
        $script:dshGoneSince = $null
    } else {
        if (-not $script:dshGoneSince) { $script:dshGoneSince = Get-Date }
        $exitMin = 0
        if ($null -ne $script:config.exitWhenDshClosedMin) { $exitMin = [int]$script:config.exitWhenDshClosedMin }
        if ($exitMin -gt 0 -and ((Get-Date) - $script:dshGoneSince).TotalMinutes -ge $exitMin) {
            Write-WidgetLog ('exit: DSH закрыт дольше ' + $exitMin + ' мин')
            Exit-Widget
            return
        }
    }

    try {
        $script:snap = Invoke-EngineJson '/status'
        $script:engineOk = $true
        $script:lastSnapAt = Get-Date
        $script:missedPolls = 0
    } catch {
        $script:engineOk = $false
        $script:missedPolls++
        if ($script:missedPolls -eq 3) {
            $script:snap = $null
            Start-Engine | Out-Null
        } elseif ($script:missedPolls % 30 -eq 0) {
            Start-Engine | Out-Null
        }
        $oldKey = $script:viewKey
        Update-ViewCache
        $wantHeight = Get-CardHeight $script:rows.Count $script:overflowCount
        if ($form.Height -ne $wantHeight) { $form.Height = $wantHeight }
        if ($script:viewKey -ne $oldKey) { $form.Invalidate() }
        return
    }

    # просмотренные задачи убираем: если в фокусе окно DSH с этой сессией — она считается прочитанной.
    # Недавний фокус тоже учитываем: ход мог завершиться через секунду после того, как вы открыли окно.
    $fgTitle = Get-ForegroundDshTitle
    if ($fgTitle) {
        $script:lastDshTitle = $fgTitle
        $script:lastDshTitleAt = Get-Date
    }
    if ($script:snap.sessions) {
        $recentTitle = ''
        if ($script:lastDshTitle -and ((Get-Date) - $script:lastDshTitleAt).TotalSeconds -lt 15) {
            $recentTitle = $script:lastDshTitle
        }
        foreach ($s in @($script:snap.sessions)) {
            if ([string]$s.status -ne 'done') { continue }
            # Ошибку не считаем просмотренной только потому, что окно DSH было в фокусе:
            # пользователь должен увидеть её на карточке (и снять кликом по блоку).
            if ($s.done -and $s.done.ok -eq $false) { continue }
            $title = [string]$s.title
            if (Test-TitleMatch $fgTitle $title) { Send-Ack ([string]$s.id); continue }
            if ($recentTitle -and (Test-TitleMatch $recentTitle $title)) { Send-Ack ([string]$s.id) }
        }
    }

    # Завершение работы: всплывающего окна нет — только звук, статус виден на карточке.
    # emittedAt — когда движок признал работу завершённой (после субагентов),
    # at — когда закончился сам ход; сравниваем по первому.
    $c = $script:snap.lastCompletion
    if ($c) {
        $emitted = [double]$c.at
        if ($null -ne $c.emittedAt) { $emitted = [double]$c.emittedAt }
        if (-not $script:completionSeen) {
            $script:completionSeen = $true
            $script:lastCompletionAt = $emitted
            # Если виджет стартовал во время хода, первое завершение — не история.
            $ageMs = [double]$script:snap.now - $emitted
            if ($emitted -ge $script:startedAtMs -and $ageMs -lt 90000 -and $script:config.sound) {
                Play-NotificationSound ([bool]($null -ne $c.ok -and $c.ok -eq $false))
            }
        } elseif ($emitted -gt $script:lastCompletionAt) {
            $script:lastCompletionAt = $emitted
            $ageMs = [double]$script:snap.now - $emitted
            # звучим только для свежих завершений — старые (история) не озвучиваем
            if ($ageMs -lt 90000 -and $script:config.sound) {
                Play-NotificationSound ([bool]($null -ne $c.ok -and $c.ok -eq $false))
            }
        }
    }

    $oldKey = $script:viewKey
    Update-ViewCache

    # Пустой карточки не бывает: показываем только когда есть что показывать.
    # Работа появилась — показываем; всё завершилось и просмотрено — прячем (пауза 5 c, чтобы не мигало).
    if ($script:rows.Count -gt 0) {
        $script:emptySince = $null
        if ($script:cardVisible -and -not $form.Visible) { $form.Show(); $form.Invalidate() }
    } elseif ($script:engineOk) {
        if (-not $script:emptySince) { $script:emptySince = Get-Date }
        elseif ($form.Visible -and $script:cardVisible -and ((Get-Date) - $script:emptySince).TotalSeconds -ge 5) { $form.Hide() }
    }

    # Статичная иконка трея; состояние показываем только в подсказке.
    $inset = Get-StatusText $script:snap.primary $script:engineOk
    if ($script:trayStatus -ne $inset.status) {
        $script:trayStatus = $inset.status
        $tray.Text = (T 'Виджет DSH — ') + $inset.status
    }

    # высота карточки зависит от числа показанных сессий; растём вверх и не залезаем
    # на панель задач — позиция зажимается по рабочей области.
    $wantHeight = Get-CardHeight $script:rows.Count $script:overflowCount
    $heightChanged = ($form.Height -ne $wantHeight)
    if ($heightChanged) {
        $wa = Get-CardWorkingArea
        $newTop = $form.Top - ($wantHeight - $form.Height)
        $newTop = [math]::Max($wa.Top + 8, [math]::Min($newTop, $wa.Bottom - $wantHeight - 8))
        $form.SetBounds($form.Left, [int]$newTop, $form.Width, $wantHeight)
        # Регион привязан к размеру окна: при смене высоты его нужно пересчитать,
        # иначе новые углы останутся квадратными (DWM-скруглению пересчёт не нужен).
        if ($script:regionCorners) { [void][DshNative]::ApplyRoundRegion($form.Handle, $form.Width, $form.Height, 12) }
    }

    if ($script:viewKey -ne $oldKey -or $paletteChanged -or $heightChanged) { $form.Invalidate() }
}

$pollTimer = New-Object System.Windows.Forms.Timer
$pollTimer.Interval = 450
$pollTimer.Add_Tick({
    try { Update-Snapshot } catch { Write-WidgetLog ('poll error: ' + $_.Exception.Message) }
})

$animTimer = New-Object System.Windows.Forms.Timer
$animTimer.Interval = 50
$animTimer.Add_Tick({
    $script:anim++
    $active = $false
    foreach ($r in $script:rows) {
        if ([string]$r.state -in @('working', 'waiting', 'subagents')) { $active = $true; break }
    }
    if ($active) { $form.Invalidate() }
})

# ------------------------------------------------------------------ старт

$form.Add_Shown({
    # иконка в трее — после того, как окно и цикл сообщений уже живут
    try {
        $tray.Visible = $true
        Write-WidgetLog ('tray visible=' + $tray.Visible + ' handle=' + $tray.Icon.Handle)
        Save-RuntimeState
    } catch {
        Write-WidgetLog ('tray error: ' + $_.Exception.Message)
    }
    if (-not $SelfTest) {
        Update-Snapshot
        $pollTimer.Start()
    }
    $animTimer.Start()
})

if ($SelfTest) {
    $form.Show()
    if ($DemoTheme) {
        $script:config.theme = $DemoTheme
        $theme = if ($DemoTheme -eq 'system') { Get-EffectiveTheme } else { $DemoTheme }
        Set-ThemePalette $theme
        $script:lastThemeCheck = Get-Date
        $form.BackColor = $script:clrBg
    }
    if ($ShowAbout) {
        $script:snap = New-DemoSnapshot 'working'
        Show-AboutWindow -AutoCloseMs 900 -ShotPath (Join-Path $scriptDir 'selftest-about.png')
        $form.Close()
        $tray.Visible = $false
        Write-Output ('about: ' + (Join-Path $scriptDir 'selftest-about.png'))
        return
    }
    if ($ShowSettings) {
        $script:snap = New-DemoSnapshot 'working'
        # Превью для документации снимаем с демо-значениями: личные пути не должны попасть в архив.
        $script:config.balanceApiKey = ''
        Show-SettingsWindow -AutoCloseMs 900 -ShotPath (Join-Path $scriptDir 'selftest-settings.png') -SaveOnClose:$SettingsSave
        $form.Close()
        $tray.Visible = $false
        Write-Output ('settings: ' + (Join-Path $scriptDir 'selftest-settings.png'))
        return
    }
    if ($Demo -eq 'offline') {
        $script:engineOk = $false
        $script:snap = $null
        $script:manualShow = $true
        $script:lastSnapAt = Get-Date
        Update-ViewCache
        $form.Height = Get-CardHeight $script:rows.Count $script:overflowCount
    } elseif ($Demo) {
        $script:engineOk = $true
        $script:snap = New-DemoSnapshot $Demo
        if ($Demo -eq 'empty' -or $Demo -eq 'idle') { $script:manualShow = $true }
        $script:lastSnapAt = Get-Date
        Update-ViewCache
        $form.Height = Get-CardHeight $script:rows.Count $script:overflowCount
    } else {
        Update-Snapshot
    }
    [System.Windows.Forms.Application]::DoEvents()
    Start-Sleep -Milliseconds 700
    $form.Invalidate()
    [System.Windows.Forms.Application]::DoEvents()
    Start-Sleep -Milliseconds 250

    $shotName = if ($Demo) { $Demo } else { 'live' }
    if ($DemoTheme) { $shotName += '-' + $DemoTheme }
    $shot = Join-Path $scriptDir ('selftest-' + $shotName + '.png')
    $bmp = New-Object System.Drawing.Bitmap($form.Width, $form.Height)
    $form.DrawToBitmap($bmp, (New-Object System.Drawing.Rectangle(0, 0, $form.Width, $form.Height)))
    $bmp.Save($shot, [System.Drawing.Imaging.ImageFormat]::Png)
    $bmp.Dispose()


    # общий снимок экрана — чтобы увидеть карточку в контексте рабочего стола
    $wa = Get-CardWorkingArea
    $sx = [int]($wa.Right - 420); $sy = [int]($wa.Bottom - 300)
    $screenShot = Join-Path $scriptDir ('selftest-screen-' + $shotName + '.png')
    $sb = New-Object System.Drawing.Bitmap(420, 300)
    $sg = [System.Drawing.Graphics]::FromImage($sb)
    try { $sg.CopyFromScreen($sx, $sy, 0, 0, (New-Object System.Drawing.Size(420, 300))) } catch { }
    $sg.Dispose()
    $sb.Save($screenShot, [System.Drawing.Imaging.ImageFormat]::Png)
    $sb.Dispose()

    Write-Output ('card ' + $form.Width + 'x' + $form.Height + ' at ' + $form.Left + ',' + $form.Top)
    $primaryForStatus = $null
    if ($script:snap) { $primaryForStatus = $script:snap.primary }
    Write-Output ('status: ' + (Get-StatusText $primaryForStatus $script:engineOk | ConvertTo-Json -Compress))
    Write-Output ('shot: ' + $shot)
    Write-Output ('screen: ' + $screenShot)
    $form.Close()
    $tray.Visible = $false
    return
}

[System.Windows.Forms.Application]::Run($form)
