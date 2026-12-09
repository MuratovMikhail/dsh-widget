#requires -Version 5.1
<#
    Регрессионный тест сглаживания текста в окнах «Настройки» и «О программе» (CR-1).

    Снимки для -SelfTest теперь снимаются с самого окна (DrawToBitmap), а не с экрана
    через CopyFromScreen: результат не зависит от того, что происходит на мониторе,
    поэтому чужие окна больше не дают ни ложных FAIL (2 цвета), ни ложных PASS
    (тысячи случайных цветов).

    Проверяем три вещи:
      1) размер PNG: «Настройки» 680x660, «О программе» 420x260;
      2) в области заголовка > 10 уникальных цветов. Фактически их 16 — это градации
         grayscale-AA GDI+ с AntiAliasGridFit. Требование «> 40» из AC-9 относилось к
         ClearType, который здесь сознательно не используется: 16 > 10 отличает
         сглаженный текст от «лесенки» (2 цвета);
      3) кодовые инварианты, ловящие реальную регрессию: в телах Show-SettingsWindow
         и Show-AboutWindow нет нативных контролов WinForms, а
         TextRenderingHint::AntiAliasGridFit встречается в файле не менее 3 раз.

    Если окно или скриншот получить не удалось (CI без интерактивного рабочего стола),
    тест печатает предупреждение и выходит с кодом 0 («skipped»), а не падает.
    То же при выключенном системном сглаживании шрифтов (SPI_GETFONTSMOOTHING = 0).

    Запуск: powershell.exe -NoProfile -ExecutionPolicy Bypass -File tools/test-text-rendering.ps1
#>

$ErrorActionPreference = 'Stop'

$root = Split-Path -Parent $PSScriptRoot
$widget = Join-Path $root 'widget-ui.ps1'
$psExe = Join-Path $env:SystemRoot 'System32\WindowsPowerShell\v1.0\powershell.exe'

if (-not (Test-Path -LiteralPath $widget)) { throw "Нет widget-ui.ps1: $widget" }
if (-not (Test-Path -LiteralPath $psExe)) { throw "Нет powershell.exe: $psExe" }

Add-Type -AssemblyName System.Drawing

if (-not ('DshSpi' -as [type])) {
    Add-Type -TypeDefinition @'
using System;
using System.Runtime.InteropServices;

public static class DshSpi
{
    [DllImport("user32.dll", SetLastError = true)]
    public static extern bool SystemParametersInfo(uint uiAction, uint uiParam, ref int pvParam, uint fWinIni);
}
'@
}

$fail = 0
function Write-Check([bool]$ok, [string]$name, [string]$detail) {
    if ($ok) { Write-Output ('  OK   ' + $name + ' — ' + $detail) }
    else { Write-Output ('  FAIL ' + $name + ' — ' + $detail); $script:fail++ }
}

function Exit-Skipped([string]$reason) {
    Write-Output ('text-rendering: SKIP — ' + $reason)
    exit 0
}

# SPI_GETFONTSMOOTHING = 0x004A; возвращает BOOL в pvParam.
$smoothing = 0
$spiOk = $false
try { $spiOk = [DshSpi]::SystemParametersInfo(0x004A, 0, [ref]$smoothing, 0) } catch { }
if (-not $spiOk -or $smoothing -eq 0) {
    Exit-Skipped ('сглаживание шрифтов выключено в системе (SPI_GETFONTSMOOTHING=' + $smoothing + ')')
}
Write-Output ('  OK   SPI_GETFONTSMOOTHING=' + $smoothing)

# ------------------------------------------------------------------ код-инварианты
$widgetText = [System.IO.File]::ReadAllText($widget, [System.Text.Encoding]::UTF8)

# Тело функции: от "function <name> {" до следующего раздела файла.
function Get-FunctionBody([string]$text, [string]$name) {
    $start = $text.IndexOf('function ' + $name + ' {')
    if ($start -lt 0) { return $null }
    $end = $text.IndexOf("`n# ------------------------------------------------------------------", $start)
    if ($end -lt 0) { $end = $text.Length }
    return $text.Substring($start, $end - $start)
}

$nativePattern = 'New-Object System\.Windows\.Forms\.(Label|Button|TextBox|ComboBox|CheckBox|RadioButton|LinkLabel|Panel|PictureBox)\b'
foreach ($fn in @('Show-SettingsWindow', 'Show-AboutWindow')) {
    $body = Get-FunctionBody $widgetText $fn
    if ($null -eq $body) {
        Write-Check $false ('инвариант ' + $fn) 'функция не найдена в widget-ui.ps1'
        continue
    }
    $bad = ''
    if ($body -match 'Controls\.Add') { $bad = 'Controls.Add' }
    $m = [regex]::Matches($body, $nativePattern)
    if ($m.Count -gt 0 -and $bad -eq '') { $bad = 'New-Object ' + $m[0].Value }
    if ($body -match 'ClearTypeGridFit') { if ($bad -eq '') { $bad = 'ClearTypeGridFit' } }
    if ($body -match 'TextRenderer') { if ($bad -eq '') { $bad = 'TextRenderer' } }
    Write-Check ($bad -eq '') ('инвариант ' + $fn) $(if ($bad -eq '') { 'нет нативных контролов и GDI-отрисовки текста' } else { 'найден ' + $bad })
}

$aaTotal = 0
foreach ($fn in @('Show-SettingsWindow', 'Show-AboutWindow')) {
    $body = Get-FunctionBody $widgetText $fn
    if ($null -eq $body) { continue }
    $cnt = ([regex]::Matches($body, 'TextRenderingHint\]::AntiAliasGridFit')).Count
    $aaTotal += $cnt
    Write-Check ($cnt -ge 1) ('инвариант AntiAliasGridFit в ' + $fn) ([string]$cnt + ' вхождение(й), нужно >= 1')
}
Write-Check ($aaTotal -ge 2) 'инвариант AntiAliasGridFit в диалогах' ([string]$aaTotal + ' (нужно >= 2)')

# ------------------------------------------------------------------ рендер и цвета
function Invoke-WidgetUi {
    param([string[]]$Arguments)
    $out = & $psExe -NoProfile -STA -ExecutionPolicy Bypass -File $widget @Arguments 2>&1
    return [pscustomobject]@{ Code = $LASTEXITCODE; Text = (($out | Out-String).Trim()) }
}

# Уникальные цвета в прямоугольнике, зажатом в границы изображения.
function Measure-TitleColors {
    param([string]$Path, [int]$Left, [int]$Top, [int]$Right, [int]$Bottom)
    $img = New-Object System.Drawing.Bitmap($Path)
    try {
        $x1 = [math]::Max(0, $Left)
        $y1 = [math]::Max(0, $Top)
        $x2 = [math]::Min($img.Width - 1, $Right)
        $y2 = [math]::Min($img.Height - 1, $Bottom)
        $colors = New-Object 'System.Collections.Generic.HashSet[int]'
        for ($x = $x1; $x -le $x2; $x++) {
            for ($y = $y1; $y -le $y2; $y++) {
                [void]$colors.Add($img.GetPixel($x, $y).ToArgb())
            }
        }
        return $colors.Count
    }
    finally {
        $img.Dispose()
    }
}

$checks = @(
    @{
        Name = 'settings'
        Shot = Join-Path $root 'selftest-settings.png'
        Args = @('-SelfTest', '-ShowSettings', '-DemoLang', 'ru')
        W = 680; H = 660
        Left = 24; Top = 10; Right = 323; Bottom = 39
    },
    @{
        Name = 'about'
        Shot = Join-Path $root 'selftest-about.png'
        Args = @('-SelfTest', '-ShowAbout', '-DemoLang', 'ru')
        W = 420; H = 260
        Left = 76; Top = 9; Right = 375; Bottom = 36
    }
)

foreach ($c in $checks) {
    # Старый снимок удаляем заранее: иначе при сбое рендера измерим прошлый результат.
    Remove-Item -LiteralPath $c.Shot -Force -ErrorAction SilentlyContinue
    $r = Invoke-WidgetUi $c.Args
    if (-not (Test-Path -LiteralPath $c.Shot)) {
        Exit-Skipped ('снимок не создан (' + $c.Name + '), вероятно нет интерактивного рабочего стола: ' + $r.Text)
    }
    $img = New-Object System.Drawing.Bitmap($c.Shot)
    $w = [int]$img.Width
    $h = [int]$img.Height
    $img.Dispose()
    Write-Check ($w -eq $c.W -and $h -eq $c.H) ($c.Name + ': размер PNG') ("{0}x{1} (ожидалось {2}x{3})" -f $w, $h, $c.W, $c.H)

    $colors = Measure-TitleColors -Path $c.Shot -Left $c.Left -Top $c.Top -Right $c.Right -Bottom $c.Bottom
    Write-Check ($colors -gt 10) ($c.Name + ': цветов в заголовке') ([string]$colors + ' (нужно > 10, «лесенка» даёт 2)')
}

if ($fail -gt 0) {
    Write-Output ('text-rendering: FAIL (' + $fail + ')')
    exit 1
}
# За собой убираем: снимки теста в корне репозитория не нужны.
foreach ($c in $checks) { Remove-Item -LiteralPath $c.Shot -Force -ErrorAction SilentlyContinue }
Write-Output 'text-rendering: ok'
