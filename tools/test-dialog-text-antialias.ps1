#requires -Version 5.1
<#
    Регрессионный тест сглаживания текста в окнах «Настройки виджета» и «О программе».

    Запуск (Windows PowerShell 5.1, STA, без интерактивного ввода, без видимых окон):
        powershell.exe -NoProfile -STA -ExecutionPolicy Bypass -File tools\test-dialog-text-antialias.ps1

    Что проверяется:
      * производственная политика текста из widget-ui.ps1 (Initialize-WidgetTextPolicy /
        Set-WidgetTextPolicy) реально переводит Label/LinkLabel/Button/CheckBox/RadioButton
        на GDI TextRenderer (UseCompatibleTextRendering = $false); на исходном main@2fb9940
        таких helper'ов нет, а UseCompatibleTextRendering по умолчанию True (GDI+ DrawString
        с SystemDefault) — в окне настроек это давало двухцветный растр;
      * каждый текстовый контрол в widget-ui.ps1 создаётся через Set-WidgetTextPolicy;
      * вёрстка «О программе»: КАЖДЫЙ проверяемый Label (литеральные New-AboutLabel, включая
        однострочные и заголовок «DSH Widget», плюс LinkLabel'ы) с фактическими шрифтами и
        локалями RU/EN/ZH: естественная высота GDI needH (TextRenderer.MeasureText, WordBreak)
        должна быть <= Height Label (учитывается descender), needW <= Width, Label внутри окна
        $W/$H — ловит и обрезку при переносе, и обрезку descender однострочного заголовка;
      * offscreen-отрисовка (DrawToBitmap / производственный DshDarkMenuRenderer) этих же
        классов с палитрами и шрифтами виджета в темах light/dark, шрифтах Variable Text,
        Variable Display, fallback Segoe UI и (если установлен) Microsoft YaHei UI даёт
        больше двух RGB-цветов и промежуточные AA-пиксели (цветные или серые).
        Двухцветный растр — FAIL.

    Контрольный режим -LegacyCompat воспроизводит исходную политику: производственные
    helper'ы не применяются (глобальный default остаётся compat=True, контролы создаются
    так же, как до правки). Ожидаемый результат — FAIL: compat=True. На чистой Windows 11
    в оконном контексте compat=True даёт двухцветный растр (реальные снимки SelfTest
    «Настройки виджета»: заголовок ровно 2 цвета). В offscreen bitmap эта ОС для
    SystemDefault может рисовать ClearType, поэтому решающей для compat=True здесь является
    проверка фактического свойства UseCompatibleTextRendering, а пиксельная проверка ловит
    двухцветный растр там, где он воспроизводится offscreen (и любую регрессию отрисовки).

    Тест не читает config.json, не обращается к установленной копии и не показывает окна.
#>
[CmdletBinding()]
param(
    [switch]$LegacyCompat
)

$ErrorActionPreference = 'Stop'
$repoRoot = Split-Path -Parent $PSScriptRoot
$uiPath = Join-Path $repoRoot 'widget-ui.ps1'
$script:failures = New-Object System.Collections.Generic.List[string]
$script:rows = 0

function Add-Failure([string]$message) {
    $script:failures.Add($message)
}

function Finish-Test {
    Write-Output ''
    if ($script:failures.Count -gt 0) {
        Write-Output ('RESULT: FAIL (' + $script:failures.Count + ' проблем)')
        foreach ($f in $script:failures) { Write-Output ('  FAIL: ' + $f) }
        exit 1
    }
    Write-Output ('RESULT: PASS (' + $script:rows + ' offscreen-рендеров, все с AA; политика текста применена)')
    exit 0
}

Write-Output '== DSH dialog text antialias test =='
Write-Output ('mode: ' + $(if ($LegacyCompat) { 'legacy-compat (контрольный режим compat=True)' } else { 'production' }))

# --- только Windows PowerShell 5.1 STA (там WinForms = .NET Framework, как у виджета) ---
$thread = [System.Threading.Thread]::CurrentThread
if ($thread.GetApartmentState() -ne [System.Threading.ApartmentState]::STA) {
    Add-Failure 'нужен STA-поток: запускайте powershell.exe -NoProfile -STA -File tools\test-dialog-text-antialias.ps1'
    Finish-Test
}
Write-Output ('apartment: ' + $thread.GetApartmentState() + '; PowerShell ' + $PSVersionTable.PSVersion.ToString())

if (-not (Test-Path -LiteralPath $uiPath)) {
    Add-Failure "не найден производственный скрипт: $uiPath"
    Finish-Test
}

Add-Type -AssemblyName System.Windows.Forms
Add-Type -AssemblyName System.Drawing
[System.Windows.Forms.Application]::EnableVisualStyles()

# --- производственный код: политика текста, палитры и рендерер меню берутся из widget-ui.ps1 ---
$srcText = [System.IO.File]::ReadAllText($uiPath, [System.Text.Encoding]::UTF8)
$tokens = $null
$parseErrors = $null
$ast = [System.Management.Automation.Language.Parser]::ParseFile($uiPath, [ref]$tokens, [ref]$parseErrors)
if ($parseErrors.Count -gt 0) {
    Add-Failure ('widget-ui.ps1 не разбирается парсером PowerShell: ' + $parseErrors[0].Message)
    Finish-Test
}
$funcAsts = $ast.FindAll({ param($n) $n -is [System.Management.Automation.Language.FunctionDefinitionAst] }, $true)
$initFn = $funcAsts | Where-Object { $_.Name -eq 'Initialize-WidgetTextPolicy' } | Select-Object -First 1
$applyFn = $funcAsts | Where-Object { $_.Name -eq 'Set-WidgetTextPolicy' } | Select-Object -First 1
if (-not $initFn -or -not $applyFn) {
    Add-Failure 'в widget-ui.ps1 нет производственной политики текста (Initialize-WidgetTextPolicy/Set-WidgetTextPolicy): контролы остаются на compat=True (исходное поведение main@2fb9940)'
    Finish-Test
}
$paletteAst = $ast.FindAll({
        param($n)
        $n -is [System.Management.Automation.Language.AssignmentStatementAst] -and $n.Left.Extent.Text -eq '$script:palettes'
    }, $true) | Select-Object -First 1
if (-not $paletteAst) {
    Add-Failure 'в widget-ui.ps1 не найдена палитра $script:palettes'
    Finish-Test
}
Invoke-Expression $initFn.Extent.Text
Invoke-Expression $applyFn.Extent.Text
$script:palettes = $null
Invoke-Expression ('$script:palettes = ' + $paletteAst.Right.Extent.Text)
if (-not $script:palettes.light -or -not $script:palettes.dark) {
    Add-Failure 'палитра $script:palettes не содержит light/dark'
    Finish-Test
}

# C#-типы виджета (DshDarkMenuRenderer для пунктов выпадающих списков) компилируются без создания окон.
$csMarker = "Add-Type -ReferencedAssemblies 'System.Windows.Forms', 'System.Drawing' -TypeDefinition @'"
$csStart = $srcText.IndexOf($csMarker)
if ($csStart -lt 0) {
    Add-Failure 'в widget-ui.ps1 не найден C#-блок типов WinForms'
    Finish-Test
}
$csBodyStart = $srcText.IndexOf("`n", $csStart) + 1
$csEnd = $srcText.IndexOf("`n'@", $csBodyStart)
if ($csEnd -lt 0) {
    Add-Failure 'в widget-ui.ps1 не найден конец C#-блока типов WinForms'
    Finish-Test
}
$csSource = $srcText.Substring($csBodyStart, $csEnd - $csBodyStart)
if (-not ('DshDarkMenuRenderer' -as [type])) {
    Add-Type -ReferencedAssemblies 'System.Windows.Forms', 'System.Drawing' -TypeDefinition $csSource
}

# Быстрая статистика по пикселям bitmap (LockBits), чтобы не гонять GetPixel из PowerShell.
if (-not ('DshAaProbe' -as [type])) {
    Add-Type -ReferencedAssemblies 'System.Drawing' -TypeDefinition @'
using System;
using System.Collections.Generic;
using System.Drawing;
using System.Drawing.Imaging;
using System.Runtime.InteropServices;

public static class DshAaProbe
{
    // Возвращает [uniq, aaPx, fringePx, inkPx, aaclr]; bg = самый частый цвет области,
    // ink = самый далёкий от bg цвет, aaPx = пиксели, не равные ни bg, ни ink.
    public static int[] Stats(Bitmap bmp, int x0, int y0, int x1, int y1, out int bg, out int ink)
    {
        x0 = Math.Max(0, x0); y0 = Math.Max(0, y0);
        x1 = Math.Min(bmp.Width, x1); y1 = Math.Min(bmp.Height, y1);
        int w = x1 - x0, h = y1 - y0;
        Dictionary<int, int> cnt = new Dictionary<int, int>();
        if (w <= 0 || h <= 0) { bg = 0; ink = 0; return new int[] { 0, 0, 0, 0, 0 }; }
        BitmapData data = bmp.LockBits(new Rectangle(x0, y0, w, h), ImageLockMode.ReadOnly, PixelFormat.Format32bppArgb);
        try
        {
            byte[] row = new byte[w * 4];
            for (int y = 0; y < h; y++)
            {
                Marshal.Copy(new IntPtr(data.Scan0.ToInt64() + (long)y * data.Stride), row, 0, w * 4);
                for (int x = 0; x < w; x++)
                {
                    int key = row[x * 4] | (row[x * 4 + 1] << 8) | (row[x * 4 + 2] << 16);
                    int n;
                    cnt.TryGetValue(key, out n);
                    cnt[key] = n + 1;
                }
            }
        }
        finally { bmp.UnlockBits(data); }

        int bgKey = 0, bgCount = -1;
        foreach (KeyValuePair<int, int> kv in cnt) { if (kv.Value > bgCount) { bgCount = kv.Value; bgKey = kv.Key; } }
        int br = bgKey & 0xFF, bgc = (bgKey >> 8) & 0xFF, bb = (bgKey >> 16) & 0xFF;
        int inkKey = bgKey; double best = -1;
        foreach (int key in cnt.Keys)
        {
            if (key == bgKey) continue;
            int r = key & 0xFF, g = (key >> 8) & 0xFF, b = (key >> 16) & 0xFF;
            double d = (r - br) * (r - br) + (g - bgc) * (g - bgc) + (b - bb) * (b - bb);
            if (d > best) { best = d; inkKey = key; }
        }
        int inkPx = cnt.ContainsKey(inkKey) && inkKey != bgKey ? cnt[inkKey] : 0;
        int aaPx = 0, fringePx = 0, aaColors = 0;
        foreach (KeyValuePair<int, int> kv in cnt)
        {
            if (kv.Key == bgKey || kv.Key == inkKey) continue;
            aaPx += kv.Value; aaColors++;
            int r = kv.Key & 0xFF, g = (kv.Key >> 8) & 0xFF, b = (kv.Key >> 16) & 0xFF;
            int spread = Math.Max(r, Math.Max(g, b)) - Math.Min(r, Math.Min(g, b));
            if (spread > 12) fringePx += kv.Value;
        }
        bg = bgKey; ink = inkKey;
        return new int[] { cnt.Count, aaPx, fringePx, inkPx, aaColors };
    }
}
'@
}

# --- статическая проверка: каждый текстовый контрол диалогов создаётся через производственный helper ---
$rawCreations = [regex]::Matches($srcText, 'New-Object\s+System\.Windows\.Forms\.(Label|LinkLabel|Button|CheckBox|RadioButton)\b')
$wrappedCreations = [regex]::Matches($srcText, 'Set-WidgetTextPolicy\s*\(\s*New-Object\s+System\.Windows\.Forms\.(Label|LinkLabel|Button|CheckBox|RadioButton)\b')
if ($rawCreations.Count -eq 0 -or $wrappedCreations.Count -ne $rawCreations.Count) {
    Add-Failure ("не все текстовые контролы widget-ui.ps1 обёрнуты в Set-WidgetTextPolicy: всего $($rawCreations.Count), обёрнуто $($wrappedCreations.Count)")
} else {
    Write-Output ("source: текстовых контролов в widget-ui.ps1: $($rawCreations.Count), все создаются через Set-WidgetTextPolicy")
}

# --- политика: как у виджета. В -LegacyCompat не применяется (исходный compat=True). ---
$policy = 'legacy'
if (-not $LegacyCompat) {
    $policy = Initialize-WidgetTextPolicy
}
Write-Output ('policy: ' + $policy)

$textTypes = @('Label', 'LinkLabel', 'Button', 'CheckBox', 'RadioButton')
$globalOk = $true
foreach ($t in $textTypes) {
    $probe = New-Object ('System.Windows.Forms.' + $t)
    $actual = [bool]$probe.UseCompatibleTextRendering
    $probe.Dispose()
    Write-Output ('  raw ' + $t.PadRight(12) + ' UseCompatibleTextRendering=' + $actual)
    if ($actual) { $globalOk = $false }
}
if ($LegacyCompat) {
    Add-Failure 'compat=True (исходная политика): контролы рисуются через GDI+ DrawString/SystemDefault — на реальном окне «Настройки виджета» это двухцветный растр без AA'
} else {
    if (-not $globalOk -and $policy -ne 'per-control') {
        Add-Failure 'глобальная политика не применилась: новые контролы остались с UseCompatibleTextRendering=True'
    }
    if ($policy -eq 'per-control') {
        Write-Output '  глобальный SetCompatibleTextRenderingDefault недоступен в этом хосте — проверяем явную настройку helper-ом'
    }
    $helperFail = @()
    foreach ($t in $textTypes) {
        $probe = New-Object ('System.Windows.Forms.' + $t)
        $probe.UseCompatibleTextRendering = $true
        $probe = Set-WidgetTextPolicy $probe
        if ([bool]$probe.UseCompatibleTextRendering) { $helperFail += $t }
        $probe.Dispose()
    }
    if ($helperFail.Count -gt 0) {
        Add-Failure ('Set-WidgetTextPolicy не сбрасывает UseCompatibleTextRendering для: ' + ($helperFail -join ', '))
    } else {
        Write-Output '  Set-WidgetTextPolicy($false) подтверждён для Label/LinkLabel/Button/CheckBox/RadioButton'
    }
}

# --- шрифты: фактические семейства из цепочки виджета (Variable Text/Display, fallback Segoe UI, YaHei UI) ---
$installed = @((New-Object System.Drawing.Text.InstalledFontCollection).Families | ForEach-Object { $_.Name })
$fontNames = @()
foreach ($n in @('Segoe UI Variable Text', 'Segoe UI Variable Display', 'Segoe UI', 'Microsoft YaHei UI')) {
    if ($installed -contains $n) { $fontNames += $n }
}
if ($installed -notcontains 'Segoe UI') {
    Add-Failure 'не установлен базовый шрифт Segoe UI — проверить рендеринг невозможно'
    Finish-Test
}
if (($installed -notcontains 'Segoe UI Variable Text') -and ($installed -notcontains 'Segoe UI Variable Display')) {
    Write-Output 'NOTE: Segoe UI Variable не установлен (не Windows 11) — проверяется fallback Segoe UI'
}
if ($installed -notcontains 'Microsoft YaHei UI') {
    Write-Output 'NOTE: Microsoft YaHei UI не установлен — шрифт не проверяется'
}
Write-Output ('fonts: ' + ($fontNames -join ' | '))

# --- вёрстка окна «О программе»: полный текст каждого Label помещается в свой прямоугольник ---
# GDI-метрики TextRenderer шире GDI+ и выше по строке: русская вторая строка описания переносится
# на две строки (Height=32), а заголовок 16 Bold требует 30 px (нижняя строка descender «g»).
# Для КАЖДОГО проверяемого Label (включая однострочные, в т.ч. заголовок) требуем, чтобы
# естественная высота GDI needH = TextRenderer.MeasureText(text, font, Size(width,0), WordBreak).Height
# была <= Height Label, естественная ширина needW <= Width, а сам Label не выходил за окно $W/$H
# из Show-AboutWindow. Ловит и «Height=18 при переносе на две строки», и обрезку descender заголовка.
$aboutFunc = $funcAsts | Where-Object { $_.Name -eq 'Show-AboutWindow' } | Select-Object -First 1
if (-not $aboutFunc) {
    Add-Failure 'в widget-ui.ps1 не найдена функция Show-AboutWindow — проверить вёрстку About невозможно'
} else {
    $aboutText = $aboutFunc.Extent.Text
    $dimMatch = [regex]::Match($aboutText, '\$W\s*=\s*(\d+)\s*;\s*\$H\s*=\s*(\d+)')
    if (-not $dimMatch.Success) {
        Add-Failure 'не удалось определить размеры окна About ($W/$H) в Show-AboutWindow'
    } else {
        $aboutW = [int]$dimMatch.Groups[1].Value
        $aboutH = [int]$dimMatch.Groups[2].Value
        Write-Output ("about layout: окно {0}x{1}; проверка полного текста всех Label (needH<=Height, needW<=Width) для RU/EN/ZH" -f $aboutW, $aboutH)
        $localeMaps = @{ 'ru' = @{} }
        foreach ($code in 'en', 'zh-CN') {
            $lm = @{}
            $lp = Join-Path $repoRoot ('locale\' + $code + '.json')
            if (Test-Path -LiteralPath $lp) {
                $lo = Get-Content -LiteralPath $lp -Raw -Encoding UTF8 | ConvertFrom-Json
                foreach ($pp in $lo.PSObject.Properties) { $lm[[string]$pp.Name] = [string]$pp.Value }
            }
            $localeMaps[$code] = $lm
        }
        $labelCalls = [regex]::Matches($aboutText, 'New-AboutLabel\s+''([^'']+)''\s+(\d+)\s+(\d+)\s+(\d+)\s+(\d+)\s+(\$script:\w+|\$\w+)')
        if ($labelCalls.Count -eq 0) {
            Add-Failure 'в Show-AboutWindow не найдено ни одного литерального New-AboutLabel — проверка вёрстки невозможна'
        }
        # LinkLabel'ы создаются вручную (не через New-AboutLabel): берём их геометрию и текст из кода.
        $gitTopMatch = [regex]::Match($aboutText, '\$gitTop\s*=\s*(\d+)')
        $lnkGitMatch = [regex]::Match($aboutText, '\$lnkGit\.Left\s*=\s*(\d+);\s*\$lnkGit\.Top\s*=\s*\$gitTop;\s*\$lnkGit\.Width\s*=\s*(\d+);\s*\$lnkGit\.Height\s*=\s*(\d+)')
        $lnkFolderMatch = [regex]::Match($aboutText, '\$lnkFolder\.Left\s*=\s*(\d+);\s*\$lnkFolder\.Top\s*=\s*(\d+);\s*\$lnkFolder\.Width\s*=\s*(\d+);\s*\$lnkFolder\.Height\s*=\s*(\d+)')
        $repoUrlMatch = [regex]::Match($srcText, '\$script:repoUrl\s*=\s*''([^'']+)''')
        $linksParsed = $gitTopMatch.Success -and $lnkGitMatch.Success -and $lnkFolderMatch.Success -and $repoUrlMatch.Success
        if (-not $linksParsed) {
            Add-Failure 'не удалось разобрать геометрию/текст LinkLabel окна About ($gitTop/$lnkGit/$lnkFolder/$script:repoUrl)'
        }
        # Роли шрифтов из Show-AboutWindow: titleFont = status 16 Bold; bodyFont = ui 9.5; fontDetail = ui 8.5; fontLabel = ui 7.5.
        $fontVarMap = @{
            '$titleFont'          = @('status', 16.0, [System.Drawing.FontStyle]::Bold)
            '$bodyFont'           = @('ui', 9.5, [System.Drawing.FontStyle]::Regular)
            '$script:fontDetail'  = @('ui', 8.5, [System.Drawing.FontStyle]::Regular)
            '$script:fontLabel'   = @('ui', 7.5, [System.Drawing.FontStyle]::Regular)
        }
        foreach ($lang in 'ru', 'en', 'zh-CN') {
            $installedNow = @((New-Object System.Drawing.Text.InstalledFontCollection).Families | ForEach-Object { $_.Name })
            $uiNames = @('Segoe UI Variable Small Text', 'Segoe UI Variable Text', 'Segoe UI')
            $statusNames = @('Segoe UI Variable Display', 'Segoe UI Semibold', 'Segoe UI')
            if ($lang -eq 'zh-CN') {
                # как в widget-ui.ps1: для zh-CN цепочка шрифтов начинается с Microsoft YaHei UI
                $uiNames = @('Microsoft YaHei UI', 'Microsoft YaHei') + $uiNames
                $statusNames = @('Microsoft YaHei UI', 'Microsoft YaHei') + $statusNames
            }
            $uiFam = 'Segoe UI'; foreach ($n in $uiNames) { if ($installedNow -contains $n) { $uiFam = $n; break } }
            $stFam = 'Segoe UI'; foreach ($n in $statusNames) { if ($installedNow -contains $n) { $stFam = $n; break } }
            $fontCache = @{}
            $lmap = $localeMaps[$lang]
            $wbFlags = [System.Windows.Forms.TextFormatFlags]::WordBreak
            $checkLabel = {
                param([string]$tag, [string]$text, [int]$x, [int]$y, [int]$w, [int]$h, [string]$fam, [double]$size, $style)
                $fkey = "$fam|$size|$style"
                if (-not $fontCache.ContainsKey($fkey)) {
                    $fontCache[$fkey] = New-Object System.Drawing.Font($fam, [single]$size, [System.Drawing.FontStyle]$style)
                }
                $lfont = $fontCache[$fkey]
                $wrapped = [System.Windows.Forms.TextRenderer]::MeasureText($text, $lfont, (New-Object System.Drawing.Size($w, 0)), $wbFlags)
                $single = [System.Windows.Forms.TextRenderer]::MeasureText($text, $lfont)
                $lineH = [math]::Max(1, $single.Height)
                $lines = [int][math]::Round($wrapped.Height / [double]$lineH)
                $problems = @()
                if ($wrapped.Height -gt $h) {
                    $problems += "естественная высота GDI needH=$($wrapped.Height) больше Height=$h — текст обрезан (включая descender)"
                }
                if ($wrapped.Width -gt $w) {
                    $problems += "естественная ширина GDI needW=$($wrapped.Width) больше Width=$w"
                }
                if ($x -lt 0 -or $y -lt 0 -or ($x + $w) -gt $aboutW -or ($y + $h) -gt $aboutH) {
                    $problems += "Label выходит за границы окна ${aboutW}x${aboutH}"
                }
                $short = if ($text.Length -gt 36) { $text.Substring(0, 36) + '…' } else { $text }
                if ($problems.Count -gt 0) {
                    Add-Failure ("About/$lang $tag ${w}x${h}@($x,$y) '$short': " + ($problems -join '; '))
                    Write-Output ("  FAIL About/{0,-5} {1,-16} {2,3}x{3,-2}@({4},{5}) lines={6} needH={7} [{8}]" -f $lang, $tag, $w, $h, $x, $y, $lines, $wrapped.Height, $short)
                } else {
                    Write-Output ("  ok   About/{0,-5} {1,-16} {2,3}x{3,-2}@({4},{5}) lines={6} needH={7} [{8}]" -f $lang, $tag, $w, $h, $x, $y, $lines, $wrapped.Height, $short)
                }
            }
            foreach ($mc in $labelCalls) {
                $src = $mc.Groups[1].Value
                $text = if ($lmap.ContainsKey($src)) { [string]$lmap[$src] } else { $src }
                $x = [int]$mc.Groups[2].Value; $y = [int]$mc.Groups[3].Value
                $w = [int]$mc.Groups[4].Value; $h = [int]$mc.Groups[5].Value
                $fv = $mc.Groups[6].Value
                if (-not $fontVarMap.ContainsKey($fv)) {
                    Add-Failure ("About/$lang`: неизвестная переменная шрифта $fv у Label '$src'")
                    continue
                }
                $spec = $fontVarMap[$fv]
                $fam = if ($spec[0] -eq 'status') { $stFam } else { $uiFam }
                & $checkLabel 'New-AboutLabel' $text $x $y $w $h $fam ([double]$spec[1]) $spec[2]
            }
            if ($linksParsed) {
                & $checkLabel 'lnkGit(LinkLabel)' $repoUrlMatch.Groups[1].Value ([int]$lnkGitMatch.Groups[1].Value) ([int]$gitTopMatch.Groups[1].Value) ([int]$lnkGitMatch.Groups[2].Value) ([int]$lnkGitMatch.Groups[3].Value) $uiFam 8.5 ([System.Drawing.FontStyle]::Regular)
                $folderKey = 'Открыть папку виджета'
                $folderText = if ($lmap.ContainsKey($folderKey)) { [string]$lmap[$folderKey] } else { $folderKey }
                & $checkLabel 'lnkFolder(LinkLabel)' $folderText ([int]$lnkFolderMatch.Groups[1].Value) ([int]$lnkFolderMatch.Groups[2].Value) ([int]$lnkFolderMatch.Groups[3].Value) ([int]$lnkFolderMatch.Groups[4].Value) $uiFam 8.5 ([System.Drawing.FontStyle]::Regular)
            }
        }
    }
}

function New-PolicyControl([string]$type) {
    $c = New-Object ('System.Windows.Forms.' + $type)
    if (-not $LegacyCompat) { $c = Set-WidgetTextPolicy $c }
    return $c
}

function Get-Color([object]$rgb, [int]$a = 255) {
    return [System.Drawing.Color]::FromArgb($a, [int]$rgb[0], [int]$rgb[1], [int]$rgb[2])
}

function Invoke-RenderCase {
    param([string]$Class, [string]$Theme, [string]$FontName)
    $pal = $script:palettes[$Theme]
    $bg = Get-Color $pal.bg
    $fg = Get-Color $pal.text
    $muted = Get-Color $pal.muted
    $field = Get-Color $pal.field
    $btn = Get-Color $pal.button
    $accent = Get-Color $pal.working

    $bmp = $null
    $ctl = $null
    $menu = $null
    $menuItem = $null
    $rect = $null
    try {
        switch ($Class) {
            'Label' {
                $ctl = New-PolicyControl 'Label'
                $ctl.Text = 'Настройки виджета'
                $ctl.BackColor = $bg; $ctl.ForeColor = $fg
                $ctl.Font = New-Object System.Drawing.Font($FontName, 12, [System.Drawing.FontStyle]::Bold)
                $ctl.AutoSize = $false; $ctl.TextAlign = [System.Drawing.ContentAlignment]::TopLeft
                $w = 380; $h = 36; $crop = @(1, 1, ($w - 2), ($h - 2))
            }
            'Button' {
                $ctl = New-PolicyControl 'Button'
                $ctl.Text = 'Сохранить'
                $ctl.BackColor = $btn; $ctl.ForeColor = $fg
                $ctl.Font = New-Object System.Drawing.Font($FontName, 9, [System.Drawing.FontStyle]::Regular)
                $ctl.FlatStyle = [System.Windows.Forms.FlatStyle]::Flat
                $ctl.FlatAppearance.BorderColor = $muted
                $ctl.AutoSize = $false; $ctl.TextAlign = [System.Drawing.ContentAlignment]::MiddleCenter
                $w = 180; $h = 32; $crop = @(3, 3, ($w - 6), ($h - 6))
            }
            'CheckBox' {
                $ctl = New-PolicyControl 'CheckBox'
                $ctl.Text = 'Поверх всех окон'
                $ctl.BackColor = $bg; $ctl.ForeColor = $fg
                $ctl.Font = New-Object System.Drawing.Font($FontName, 9, [System.Drawing.FontStyle]::Regular)
                $ctl.FlatStyle = [System.Windows.Forms.FlatStyle]::Flat
                $ctl.AutoSize = $false; $ctl.Checked = $true
                $w = 320; $h = 24; $crop = @(26, 2, ($w - 28), ($h - 4))
            }
            'RadioButton' {
                $ctl = New-PolicyControl 'RadioButton'
                $ctl.Text = 'Только вручную, по ярлыку'
                $ctl.BackColor = $bg; $ctl.ForeColor = $fg
                $ctl.Font = New-Object System.Drawing.Font($FontName, 9, [System.Drawing.FontStyle]::Regular)
                $ctl.FlatStyle = [System.Windows.Forms.FlatStyle]::Flat
                $ctl.AutoSize = $false; $ctl.Checked = $true
                $w = 340; $h = 24; $crop = @(26, 2, ($w - 28), ($h - 4))
            }
            'LinkLabel' {
                $ctl = New-PolicyControl 'LinkLabel'
                $ctl.Text = 'Открыть папку виджета'
                $ctl.BackColor = $bg
                $ctl.Font = New-Object System.Drawing.Font($FontName, 8.5, [System.Drawing.FontStyle]::Regular)
                $ctl.LinkColor = $accent; $ctl.ActiveLinkColor = $fg; $ctl.VisitedLinkColor = $accent
                $ctl.LinkBehavior = [System.Windows.Forms.LinkBehavior]::HoverUnderline
                $ctl.AutoSize = $false
                $w = 280; $h = 24; $crop = @(1, 2, ($w - 2), ($h - 4))
            }
            'MenuItem' {
                # Пункт выпадающего списка рисует производственный DshDarkMenuRenderer (как в New-Dropdown).
                $menu = New-Object System.Windows.Forms.ContextMenuStrip
                $menu.Renderer = New-Object DshDarkMenuRenderer
                $menu.ShowImageMargin = $false; $menu.ShowCheckMargin = $false
                $menuItem = New-Object System.Windows.Forms.ToolStripMenuItem('  Тёмная тема')
                $menuItem.Font = New-Object System.Drawing.Font($FontName, 9, [System.Drawing.FontStyle]::Regular)
                [void]$menu.Items.Add($menuItem)
                $w = 220; $h = 28
                $bmp = New-Object System.Drawing.Bitmap($w, $h)
                $g = [System.Drawing.Graphics]::FromImage($bmp)
                $g.Clear([System.Drawing.Color]::FromArgb(255, 29, 30, 34))
                $rect = New-Object System.Drawing.Rectangle(0, 0, $w, $h)
                $tea = New-Object System.Windows.Forms.ToolStripItemTextRenderEventArgs($g, $menuItem, $menuItem.Text, $rect, [System.Drawing.Color]::Black, $menuItem.Font, [System.Drawing.ContentAlignment]::MiddleLeft)
                $menu.Renderer.DrawItemText($tea)
                $g.Dispose()
                $crop = @(2, 2, ($w - 4), ($h - 4))
            }
        }
        if ($Class -ne 'MenuItem') {
            $null = $ctl.Handle
            $bmp = New-Object System.Drawing.Bitmap($w, $h)
            $ctl.DrawToBitmap($bmp, (New-Object System.Drawing.Rectangle(0, 0, $w, $h)))
        }
        $bgKey = 0; $inkKey = 0
        $stats = [DshAaProbe]::Stats($bmp, [int]$crop[0], [int]$crop[1], [int]($crop[0] + $crop[2]), [int]($crop[1] + $crop[3]), [ref]$bgKey, [ref]$inkKey)
        $uniq = [int]$stats[0]; $aaPx = [int]$stats[1]; $fringePx = [int]$stats[2]
        $script:rows++
        $ok = ($uniq -gt 2) -and ($aaPx -gt 0)
        $line = '{0,-12} {1,-5} {2,-26} uniq={3,3} aa_px={4,4} fringe={5,4}' -f $Class, $Theme, $FontName, $uniq, $aaPx, $fringePx
        if ($ok) {
            Write-Output ('  PASS ' + $line)
        } else {
            Write-Output ('  FAIL ' + $line + '  <- двухцветный растр без AA')
            Add-Failure ("$Class/$Theme/$FontName`: uniq=$uniq aa_px=$aaPx (двухцветный растр)")
        }
    } catch {
        Add-Failure ("$Class/$Theme/$FontName`: исключение отрисовки: " + $_.Exception.Message)
    } finally {
        if ($menuItem) { $menuItem.Dispose() }
        if ($menu) { $menu.Dispose() }
        if ($ctl) { $ctl.Dispose() }
        if ($bmp) { $bmp.Dispose() }
    }
}

Write-Output '-- offscreen-отрисовка (палитры и шрифты виджета; AA = uniq>2 и промежуточные пиксели) --'
$classes = @('Label', 'Button', 'CheckBox', 'RadioButton', 'LinkLabel', 'MenuItem')
foreach ($theme in @('light', 'dark')) {
    foreach ($fontName in $fontNames) {
        foreach ($cls in $classes) {
            Invoke-RenderCase -Class $cls -Theme $theme -FontName $fontName
        }
    }
}

Finish-Test
