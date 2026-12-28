#requires -Version 5.1
<#
    DSH Widget — системные диалоги «Настройки виджета» и «О программе» (WinForms).

    Модуль представления: НЕ читает и НЕ пишет config.json, не запускает процессы,
    не знает о переменных контроллера. Принимает модель/строки и возвращает результат.
    Побочные эффекты (сохранение, ссылки, возврат в угол) выполняет контроллер
    widget-ui.ps1 через переданные callback-скрипты.

    Только штатные контролы WinForms: системная рамка/заголовок/иконка, системный шрифт
    SystemFonts.MessageBoxFont, системные цвета (BackColor/ForeColor не задаются),
    стандартные Button/CheckBox/RadioButton/ComboBox/NumericUpDown/TrackBar/TextBox/
    LinkLabel/PictureBox/GroupBox/Label. Никакой собственной отрисовки, тем, палитр и WPF.
    Текст рисует системный GDI TextRenderer: UseCompatibleTextRendering = $false у каждого
    контрола, у которого есть это свойство (плюс глобальная политика в widget-ui.ps1).

    На тёмной Windows контролы .NET Framework WinForms не перекрашиваются — это цена
    «чисто системного» вида.
#>

# ------------------------------------------------------------------ видимые границы окна (для снимка SelfTest)

if (-not ('DshDlgWindowRect' -as [type])) {
    Add-Type -TypeDefinition @'
using System;
using System.Runtime.InteropServices;
public static class DshDlgWindowRect {
    [StructLayout(LayoutKind.Sequential)] private struct RECT { public int Left, Top, Right, Bottom; }
    [DllImport("dwmapi.dll")] private static extern int DwmGetWindowAttribute(IntPtr hwnd, int attr, out RECT rect, int size);
    [DllImport("user32.dll")] private static extern bool GetWindowRect(IntPtr hwnd, out RECT rect);
    // Видимая рамка окна без невидимых полей DWM: x, y, w, h. При неудаче — обычный GetWindowRect.
    public static int[] GetVisibleRect(IntPtr hwnd) {
        RECT r;
        int hr = DwmGetWindowAttribute(hwnd, 9, out r, Marshal.SizeOf(typeof(RECT)));
        if (hr != 0) { if (!GetWindowRect(hwnd, out r)) { return new int[0]; } }
        return new int[] { r.Left, r.Top, r.Right - r.Left, r.Bottom - r.Top };
    }
}
'@
}

function Get-DshDlgVisibleRect {
    # Возвращает [x, y, w, h] видимой части окна в экранных пикселях.
    param($Form)
    $rect = @()
    try { $rect = @([DshDlgWindowRect]::GetVisibleRect($Form.Handle)) } catch { $rect = @() }
    if ($rect.Count -eq 4 -and [int]$rect[2] -gt 0 -and [int]$rect[3] -gt 0) {
        return @([int]$rect[0], [int]$rect[1], [int]$rect[2], [int]$rect[3])
    }
    $b = $Form.Bounds
    return @([int]$b.X, [int]$b.Y, [int]$b.Width, [int]$b.Height)
}

# ------------------------------------------------------------------ чистая модель формы

function ConvertTo-SettingsDialogModel {
    # config + pluginInstalled -> начальное состояние формы. Ничего не меняет в config.
    param($Config, [bool]$PluginInstalled)
    $mode = [string]$Config.launchMode
    if ($mode -notin @('plugin', 'startup', 'manual')) {
        if ($PluginInstalled) { $mode = 'plugin' } else { $mode = 'manual' }
    }
    if ($mode -eq 'plugin' -and -not $PluginInstalled) { $mode = 'manual' }

    $themeIndex = 0
    switch ([string]$Config.theme) { 'light' { $themeIndex = 1 } 'dark' { $themeIndex = 2 } }

    $soundIndex = 0
    switch ([string]$Config.soundMode) {
        'system' { $soundIndex = 1 }
        'off' { $soundIndex = 2 }
        default { if (-not [bool]$Config.sound) { $soundIndex = 2 } }
    }

    $sourceIndex = 0
    switch ([string]$Config.balanceSource) { 'apikey' { $sourceIndex = 1 } 'off' { $sourceIndex = 2 } }

    $langValues = @('auto', 'en', 'ru', 'zh-CN')
    $langIndex = [array]::IndexOf($langValues, [string]$Config.language)
    if ($langIndex -lt 0) { $langIndex = 0 }

    $opacity = 100
    try { $opacity = [int]$Config.opacity } catch { $opacity = 100 }
    if ($opacity -lt 10) { $opacity = 10 }
    if ($opacity -gt 100) { $opacity = 100 }

    # Сохранённое значение показываем в допустимых границах NumericUpDown.
    $done = 180
    try { $done = [int]$Config.doneVisibleSec } catch { $done = 180 }
    if ($done -lt 30) { $done = 30 }
    if ($done -gt 3600) { $done = 3600 }

    $sessions = 3
    try { $sessions = [int]$Config.maxSessions } catch { $sessions = 3 }
    if ($sessions -lt 1) { $sessions = 1 }
    if ($sessions -gt 3) { $sessions = 3 }

    return [pscustomobject]@{
        LaunchMode      = $mode
        PluginInstalled = $PluginInstalled
        TopMost         = [bool]$Config.topMost
        ThemeIndex      = $themeIndex
        AccentBar       = [bool]$Config.accentBar
        Opacity         = $opacity
        LanguageIndex   = $langIndex
        SoundIndex      = $soundIndex
        DoneVisibleSec  = [string]$done
        MaxSessions     = [string]$sessions
        Balance         = [bool]$Config.balance
        SourceIndex     = $sourceIndex
        BalanceApiKey   = [string]$Config.balanceApiKey
    }
}

function Test-SettingsDialogIntegerText {
    param($Text, [int]$Min, [int]$Max)
    if ($null -eq $Text) { return $false }
    $t = ([string]$Text).Trim()
    if ($t -notmatch '^[0-9]+$') { return $false }
    $v = 0
    if (-not [int]::TryParse($t, [ref]$v)) { return $false }
    return ($v -ge $Min -and $v -le $Max)
}

function Get-SettingsDialogValidationErrors {
    # Возвращает имена невалидных полей в порядке фокуса. Без молчаливого clamp.
    param($Values)
    $fields = @()
    if (-not (Test-SettingsDialogIntegerText $Values.DoneVisibleSec 30 3600)) { $fields += 'DoneVisibleSec' }
    if (-not (Test-SettingsDialogIntegerText $Values.MaxSessions 1 3)) { $fields += 'MaxSessions' }
    return $fields
}

function Get-SettingsDialogDefaults {
    # Кнопка «Вернуть по умолчанию»: те же значения, что прежние сбросы диалога.
    param([bool]$PluginInstalled)
    return [pscustomobject]@{
        LaunchMode      = $(if ($PluginInstalled) { 'plugin' } else { 'manual' })
        PluginInstalled = $PluginInstalled
        TopMost         = $true
        ThemeIndex      = 0
        AccentBar       = $true
        Opacity         = 100
        LanguageIndex   = 0
        SoundIndex      = 0
        DoneVisibleSec  = '180'
        MaxSessions     = '3'
        Balance         = $true
        SourceIndex     = 0
        BalanceApiKey   = ''
    }
}

function ConvertFrom-SettingsDialogResult {
    # Значения формы -> значения config + флаги побочных эффектов. Ничего не пишет.
    param($Values, [bool]$PluginInstalled)

    $requestedMode = [string]$Values.LaunchMode
    $mode = $requestedMode
    if ($mode -notin @('plugin', 'startup', 'manual')) { $mode = 'manual' }
    $fallback = $false
    if ($mode -eq 'plugin' -and -not $PluginInstalled) { $mode = 'manual'; $fallback = $true }

    $themeIndex = 0
    if (-not [int]::TryParse([string]$Values.ThemeIndex, [ref]$themeIndex)) { $themeIndex = 0 }
    if ($themeIndex -lt 0 -or $themeIndex -gt 2) { $themeIndex = 0 }
    $themeValues = @('system', 'light', 'dark')

    $soundIndex = 0
    if (-not [int]::TryParse([string]$Values.SoundIndex, [ref]$soundIndex)) { $soundIndex = 0 }
    if ($soundIndex -lt 0 -or $soundIndex -gt 2) { $soundIndex = 0 }
    $soundModes = @('builtin', 'system', 'off')

    $sourceIndex = 0
    if (-not [int]::TryParse([string]$Values.SourceIndex, [ref]$sourceIndex)) { $sourceIndex = 0 }
    if ($sourceIndex -lt 0 -or $sourceIndex -gt 2) { $sourceIndex = 0 }
    $sourceValues = @('account', 'apikey', 'off')

    $langIndex = 0
    if (-not [int]::TryParse([string]$Values.LanguageIndex, [ref]$langIndex)) { $langIndex = 0 }
    if ($langIndex -lt 0 -or $langIndex -gt 3) { $langIndex = 0 }
    $langValues = @('auto', 'en', 'ru', 'zh-CN')

    $opacity = 100
    if (-not [int]::TryParse([string]$Values.Opacity, [ref]$opacity)) { $opacity = 100 }
    if ($opacity -lt 10) { $opacity = 10 }
    if ($opacity -gt 100) { $opacity = 100 }

    $done = [int](([string]$Values.DoneVisibleSec).Trim())
    $sessions = [int](([string]$Values.MaxSessions).Trim())

    $config = [ordered]@{
        launchMode           = $mode
        autostart            = ($mode -eq 'startup')
        exitWhenDshClosedMin = $(if ($mode -eq 'plugin') { 5 } else { 0 })
        topMost              = [bool]$Values.TopMost
        theme                = $themeValues[$themeIndex]
        sound                = ($soundIndex -ne 2)
        soundMode            = $soundModes[$soundIndex]
        doneVisibleSec       = $done
        maxSessions          = $sessions
        opacity              = $opacity
        accentBar            = [bool]$Values.AccentBar
        balance              = [bool]$Values.Balance
        balanceSource        = $sourceValues[$sourceIndex]
        balanceApiKey        = ([string]$Values.BalanceApiKey).Trim()
        language             = $langValues[$langIndex]
    }
    $effects = [pscustomobject]@{
        RemoveBridge           = ($mode -ne 'plugin' -and $PluginInstalled)
        ResetCustomSoundBroken = $true
        ModeFallback           = $fallback
        RequestedMode          = $requestedMode
    }
    return [pscustomobject]@{ Config = $config; Effects = $effects }
}

# ------------------------------------------------------------------ значок (без отрисовки интерфейса)

function Get-DshIconFrameBitmap {
    # В .ico кадры бывают сжаты PNG — Icon.ToBitmap() их не понимает, поэтому достаём кадр сами.
    param([string]$Path, [int]$Size = 48)
    try {
        if (-not $Path -or -not (Test-Path -LiteralPath $Path)) { return $null }
        $bytes = [System.IO.File]::ReadAllBytes($Path)
        $count = [BitConverter]::ToUInt16($bytes, 4)
        for ($i = 0; $i -lt $count; $i++) {
            $o = 6 + $i * 16
            $w = [int]$bytes[$o]
            if ($w -eq 0) { $w = 256 }
            if ($w -ne $Size) { continue }
            $len = [int][BitConverter]::ToUInt32($bytes, $o + 8)
            $off = [int][BitConverter]::ToUInt32($bytes, $o + 12)
            $ms = New-Object System.IO.MemoryStream($bytes, $off, $len)
            try {
                $img = [System.Drawing.Image]::FromStream($ms)
                $bmp = New-Object System.Drawing.Bitmap($img.Width, $img.Height)
                $g = [System.Drawing.Graphics]::FromImage($bmp)
                try { $g.DrawImage($img, 0, 0, $img.Width, $img.Height) } finally { $g.Dispose(); $img.Dispose() }
                return $bmp
            } finally { $ms.Dispose() }
        }
    } catch { }
    return $null
}

# ------------------------------------------------------------------ штатные контролы WinForms

function Add-DshDlgGroup {
    param($Parent, [string]$Text, [int]$X, [int]$Y, [int]$W, [int]$H)
    $g = New-Object System.Windows.Forms.GroupBox
    $g.Text = $Text
    $g.Location = New-Object System.Drawing.Point($X, $Y)
    $g.Size = New-Object System.Drawing.Size($W, $H)
    $g.UseCompatibleTextRendering = $false
    $Parent.Controls.Add($g)
    return $g
}

function Add-DshDlgLabel {
    param($Parent, [string]$Text, [int]$X, [int]$Y, [int]$W, [int]$H)
    $l = New-Object System.Windows.Forms.Label
    $l.AutoSize = $false
    $l.Text = $Text
    $l.Location = New-Object System.Drawing.Point($X, $Y)
    $l.Size = New-Object System.Drawing.Size($W, $H)
    $l.UseCompatibleTextRendering = $false
    $Parent.Controls.Add($l)
    return $l
}

function Add-DshDlgCheckBox {
    param($Parent, [string]$Text, [int]$X, [int]$Y, [int]$W = 0, [int]$H = 0, [bool]$Checked = $false)
    $c = New-Object System.Windows.Forms.CheckBox
    $c.Text = $Text
    $c.Checked = $Checked
    if ($W -gt 0 -and $H -gt 0) {
        $c.AutoSize = $false
        $c.Location = New-Object System.Drawing.Point($X, $Y)
        $c.Size = New-Object System.Drawing.Size($W, $H)
    } else {
        $c.AutoSize = $true
        $c.Location = New-Object System.Drawing.Point($X, $Y)
    }
    $c.UseCompatibleTextRendering = $false
    $Parent.Controls.Add($c)
    return $c
}

function Add-DshDlgRadio {
    param($Parent, [string]$Text, [int]$X, [int]$Y, [bool]$Checked = $false)
    $r = New-Object System.Windows.Forms.RadioButton
    $r.Text = $Text
    $r.Checked = $Checked
    $r.AutoSize = $true
    $r.Location = New-Object System.Drawing.Point($X, $Y)
    $r.UseCompatibleTextRendering = $false
    $Parent.Controls.Add($r)
    return $r
}

function Add-DshDlgCombo {
    param($Parent, [string[]]$Items, [int]$SelectedIndex, [int]$X, [int]$Y, [int]$W)
    $cb = New-Object System.Windows.Forms.ComboBox
    $cb.DropDownStyle = [System.Windows.Forms.ComboBoxStyle]::DropDownList
    $cb.Location = New-Object System.Drawing.Point($X, $Y)
    $cb.Width = $W
    if ($Items -and $Items.Count -gt 0) { $cb.Items.AddRange([object[]]$Items) }
    if ($SelectedIndex -ge 0 -and $SelectedIndex -lt $cb.Items.Count) { $cb.SelectedIndex = $SelectedIndex }
    $Parent.Controls.Add($cb)
    return $cb
}

function Add-DshDlgNumeric {
    param($Parent, [int]$Value, [int]$Min, [int]$Max, [int]$X, [int]$Y, [int]$W)
    $n = New-Object System.Windows.Forms.NumericUpDown
    $n.Minimum = [decimal]$Min
    $n.Maximum = [decimal]$Max
    $v = $Value
    if ($v -lt $Min) { $v = $Min }
    if ($v -gt $Max) { $v = $Max }
    $n.Value = [decimal]$v
    $n.Location = New-Object System.Drawing.Point($X, $Y)
    $n.Width = $W
    $Parent.Controls.Add($n)
    return $n
}

function Add-DshDlgTrack {
    param($Parent, [int]$Value, [int]$Min, [int]$Max, [int]$X, [int]$Y, [int]$W, [int]$H)
    $t = New-Object System.Windows.Forms.TrackBar
    $t.AutoSize = $false
    $t.TickStyle = [System.Windows.Forms.TickStyle]::None
    $t.Minimum = $Min
    $t.Maximum = $Max
    $t.SmallChange = 1
    $t.LargeChange = 5
    $v = $Value
    if ($v -lt $Min) { $v = $Min }
    if ($v -gt $Max) { $v = $Max }
    $t.Value = $v
    $t.Location = New-Object System.Drawing.Point($X, $Y)
    $t.Size = New-Object System.Drawing.Size($W, $H)
    $Parent.Controls.Add($t)
    return $t
}

function Add-DshDlgText {
    param($Parent, [string]$Value, [int]$X, [int]$Y, [int]$W)
    $tb = New-Object System.Windows.Forms.TextBox
    $tb.Text = $Value
    $tb.Location = New-Object System.Drawing.Point($X, $Y)
    $tb.Width = $W
    $Parent.Controls.Add($tb)
    return $tb
}

function Add-DshDlgButton {
    param($Parent, [string]$Text, [int]$X, [int]$Y, [int]$W = 0, [int]$H = 0)
    $b = New-Object System.Windows.Forms.Button
    $b.Text = $Text
    if ($W -gt 0 -and $H -gt 0) {
        $b.AutoSize = $false
        $b.Location = New-Object System.Drawing.Point($X, $Y)
        $b.Size = New-Object System.Drawing.Size($W, $H)
    } else {
        $b.AutoSize = $true
        $b.Location = New-Object System.Drawing.Point($X, $Y)
    }
    $b.UseCompatibleTextRendering = $false
    $Parent.Controls.Add($b)
    return $b
}

function Add-DshDlgLink {
    param($Parent, [string]$Text, [int]$X, [int]$Y, [int]$W = 0)
    $l = New-Object System.Windows.Forms.LinkLabel
    $l.Text = $Text
    if ($W -gt 0) {
        $l.AutoSize = $false
        $l.Location = New-Object System.Drawing.Point($X, $Y)
        $l.Size = New-Object System.Drawing.Size($W, 18)
    } else {
        $l.AutoSize = $true
        $l.Location = New-Object System.Drawing.Point($X, $Y)
    }
    $l.UseCompatibleTextRendering = $false
    $Parent.Controls.Add($l)
    return $l
}

function Disable-DshDlgCompatibleText {
    # Явная политика GDI TextRenderer для всего дерева контролов (у кого есть свойство).
    param($Control)
    if (-not $Control) { return }
    $prop = $Control.GetType().GetProperty('UseCompatibleTextRendering')
    if ($prop -and $prop.CanWrite) { try { $prop.SetValue($Control, $false, $null) } catch { } }
    foreach ($child in @($Control.Controls)) { Disable-DshDlgCompatibleText $child }
}

# ------------------------------------------------------------------ диалог «Настройки виджета»

function New-DshSettingsDialog {
    [CmdletBinding()]
    param(
        $Model,
        $Strings,
        [string]$Language = 'ru',
        [string]$IconPath = '',
        [scriptblock]$OnResetPosition = $null,
        [scriptblock]$OnSave = $null,
        [scriptblock]$OnOpenLink = $null
    )

    $baseFont = [System.Drawing.SystemFonts]::MessageBoxFont  # системный шрифт (Segoe UI 9pt на Windows 10/11)
    $form = New-Object System.Windows.Forms.Form
    $form.Text = [string]$Strings.Title
    $form.Font = $baseFont
    $form.FormBorderStyle = [System.Windows.Forms.FormBorderStyle]::FixedDialog
    $form.MaximizeBox = $false
    $form.MinimizeBox = $false
    $form.ShowInTaskbar = $false
    $form.StartPosition = [System.Windows.Forms.FormStartPosition]::CenterScreen
    $form.AutoScaleMode = [System.Windows.Forms.AutoScaleMode]::Dpi
    $form.AutoScaleDimensions = New-Object System.Drawing.SizeF(96, 96)
    $form.ClientSize = New-Object System.Drawing.Size(604, 501)
    if ($IconPath -and (Test-Path -LiteralPath $IconPath)) {
        try { $form.Icon = New-Object System.Drawing.Icon($IconPath) } catch { }
    }

    # ---------------- левая колонка: запуск и окно
    $grpLaunch = Add-DshDlgGroup $form ([string]$Strings.GroupLaunch) 10 8 296 196
    $rbPlugin = Add-DshDlgRadio $grpLaunch ([string]$Strings.RbPlugin) 10 22 ([bool]($Model.LaunchMode -eq 'plugin'))
    $rbStartup = Add-DshDlgRadio $grpLaunch ([string]$Strings.RbStartup) 10 43 ([bool]($Model.LaunchMode -eq 'startup'))
    $rbManual = Add-DshDlgRadio $grpLaunch ([string]$Strings.RbManual) 10 64 ([bool]($Model.LaunchMode -eq 'manual'))
    $hintTop = 87
    if (-not $Model.PluginInstalled) {
        # Недоступный режим не показываем серым огрызком — объясняем в подсказке.
        $rbPlugin.Visible = $false
        $rbStartup.Top = 22
        $rbManual.Top = 43
        $hintTop = 66
    }
    $lblModeHint = Add-DshDlgLabel $grpLaunch '' 10 $hintTop 276 50
    $cbTopMost = Add-DshDlgCheckBox $grpLaunch ([string]$Strings.CbTopMost) 10 140 0 0 ([bool]$Model.TopMost)
    $btnResetPosition = Add-DshDlgButton $grpLaunch ([string]$Strings.BtnResetPosition) 10 164

    # ---------------- левая колонка: оформление
    $grpLook = Add-DshDlgGroup $form ([string]$Strings.GroupLook) 10 210 296 161
    $lblTheme = Add-DshDlgLabel $grpLook ([string]$Strings.LblTheme) 10 22 150 17
    $cbTheme = Add-DshDlgCombo $grpLook ([string[]]@($Strings.ThemeItems)) ([int]$Model.ThemeIndex) 10 40 150
    $cbAccent = Add-DshDlgCheckBox $grpLook ([string]$Strings.CbAccent) 10 68 276 32 ([bool]$Model.AccentBar)
    $lblOpacity = Add-DshDlgLabel $grpLook ([string]$Strings.LblOpacity) 10 104 180 17
    $lblOpacityValue = Add-DshDlgLabel $grpLook '' 216 104 70 17
    $lblOpacityValue.TextAlign = [System.Drawing.ContentAlignment]::MiddleRight
    $trackOpacity = Add-DshDlgTrack $grpLook ([int]$Model.Opacity) 10 100 10 123 270 30

    # ---------------- левая колонка: язык (отдельная системная рамка)
    # Заголовок группы и есть подпись поля «Язык» — отдельный Label не нужен (не дублируем).
    $grpLanguage = Add-DshDlgGroup $form ([string]$Strings.GroupLanguage) 10 377 296 74
    $cbLanguage = Add-DshDlgCombo $grpLanguage ([string[]]@($Strings.LangItems)) ([int]$Model.LanguageIndex) 10 22 150
    $cbLanguage.AccessibleName = [string]$Strings.GroupLanguage
    $lblLanguageHint = Add-DshDlgLabel $grpLanguage ([string]$Strings.HintLanguage) 10 50 276 16

    # ---------------- правая колонка: уведомления
    $grpNotifications = Add-DshDlgGroup $form ([string]$Strings.GroupNotifications) 312 8 282 146
    $lblSound = Add-DshDlgLabel $grpNotifications ([string]$Strings.LblSound) 10 22 260 17
    $cbSound = Add-DshDlgCombo $grpNotifications ([string[]]@($Strings.SoundItems)) ([int]$Model.SoundIndex) 10 40 266
    $lblSoundHint = Add-DshDlgLabel $grpNotifications ([string]$Strings.HintSound) 10 68 266 32
    $lblDone = Add-DshDlgLabel $grpNotifications ([string]$Strings.LblDone) 10 106 190 32
    $numDone = Add-DshDlgNumeric $grpNotifications ([int]$Model.DoneVisibleSec) 30 3600 210 108 66

    # ---------------- правая колонка: карточка
    $grpCard = Add-DshDlgGroup $form ([string]$Strings.GroupCard) 312 160 282 62
    $lblSessions = Add-DshDlgLabel $grpCard ([string]$Strings.LblSessions) 10 22 190 32
    $numSessions = Add-DshDlgNumeric $grpCard ([int]$Model.MaxSessions) 1 3 210 24 66

    # ---------------- правая колонка: баланс DeepSeek
    $grpBalance = Add-DshDlgGroup $form ([string]$Strings.GroupBalance) 312 228 282 186
    $cbBalance = Add-DshDlgCheckBox $grpBalance ([string]$Strings.CbBalance) 10 22 0 0 ([bool]$Model.Balance)
    $lblSource = Add-DshDlgLabel $grpBalance ([string]$Strings.LblSource) 10 46 200 17
    $cbSource = Add-DshDlgCombo $grpBalance ([string[]]@($Strings.SourceItems)) ([int]$Model.SourceIndex) 10 64 266

    $lblKey = Add-DshDlgLabel $grpBalance ([string]$Strings.LblKey) 10 94 200 17
    # Кнопка-«глаз»: обычная стандартная Button с текстом «Показать ключ»/«Скрыть ключ»;
    # ширина — по более длинной подписи, чтобы текст не прыгал при переключении.
    $eyeW = [math]::Max(
        [System.Windows.Forms.TextRenderer]::MeasureText([string]$Strings.EyeShow, $baseFont).Width,
        [System.Windows.Forms.TextRenderer]::MeasureText([string]$Strings.EyeHide, $baseFont).Width) + 24
    $tbKeyW = 266 - 6 - $eyeW
    $tbKey = Add-DshDlgText $grpBalance ([string]$Model.BalanceApiKey) 10 114 $tbKeyW
    $tbKey.UseSystemPasswordChar = $true
    $btnEye = Add-DshDlgButton $grpBalance ([string]$Strings.EyeShow) (10 + $tbKeyW + 6) 113 $eyeW 25
    $lblKeyHint = Add-DshDlgLabel $grpBalance ([string]$Strings.HintKey) 10 143 266 16
    $lnkKey = Add-DshDlgLink $grpBalance ([string]$Strings.LinkKey) 10 161

    # ---------------- подвал
    $separator = New-Object System.Windows.Forms.Panel
    $separator.Location = New-Object System.Drawing.Point(10, 457)
    $separator.Size = New-Object System.Drawing.Size(584, 2)
    $separator.BorderStyle = [System.Windows.Forms.BorderStyle]::Fixed3D
    $form.Controls.Add($separator)

    $btnDefaults = Add-DshDlgButton $form ([string]$Strings.BtnDefaults) 10 466
    $btnSave = Add-DshDlgButton $form ([string]$Strings.BtnSave) 0 466
    $btnCancel = Add-DshDlgButton $form ([string]$Strings.BtnCancel) 0 466
    $btnSave.Left = 604 - 10 - $btnSave.PreferredSize.Width
    $btnCancel.Left = $btnSave.Left - 8 - $btnCancel.PreferredSize.Width

    $form.AcceptButton = $btnSave
    $form.CancelButton = $btnCancel
    $btnCancel.DialogResult = [System.Windows.Forms.DialogResult]::Cancel

    $errorProvider = New-Object System.Windows.Forms.ErrorProvider
    $errorProvider.ContainerControl = $form
    $errorProvider.BlinkStyle = [System.Windows.Forms.ErrorBlinkStyle]::NeverBlink

    $state = @{
        Form = $form; Model = $Model; Strings = $Strings; Language = $Language
        OnResetPosition = $OnResetPosition; OnSave = $OnSave; OnOpenLink = $OnOpenLink
        RbPlugin = $rbPlugin; RbStartup = $rbStartup; RbManual = $rbManual; LblModeHint = $lblModeHint
        CbTopMost = $cbTopMost; BtnResetPosition = $btnResetPosition
        GrpLaunch = $grpLaunch; GrpLook = $grpLook; GrpLanguage = $grpLanguage
        GrpNotifications = $grpNotifications; GrpCard = $grpCard
        LblTheme = $lblTheme; CbTheme = $cbTheme; CbAccent = $cbAccent; LblOpacity = $lblOpacity
        LblOpacityValue = $lblOpacityValue; TrackOpacity = $trackOpacity
        CbLanguage = $cbLanguage; LblLanguageHint = $lblLanguageHint
        LblSound = $lblSound; CbSound = $cbSound; LblSoundHint = $lblSoundHint; LblDone = $lblDone
        NumDone = $numDone; LblSessions = $lblSessions; NumSessions = $numSessions
        CbBalance = $cbBalance; LblSource = $lblSource; CbSource = $cbSource; TbKey = $tbKey; BtnEye = $btnEye
        LblKey = $lblKey; LblKeyHint = $lblKeyHint; LnkKey = $lnkKey; GrpBalance = $grpBalance
        BtnDefaults = $btnDefaults; BtnCancel = $btnCancel; BtnSave = $btnSave
        ErrorProvider = $errorProvider
        Accepted = $false; SaveError = $null; LastError = $null; Values = $null
        ShotError = $null; OpenMs = $null; OpenWatch = $null
        AutoCloseMs = 0; AutoCloseTimer = $null; ShotPath = ''; SaveOnClose = $false
    }
    $form.Tag = $state

    $state.UpdateModeHint = {
        param($c)
        $hint = [string]$c.Strings.HintManual
        if ($c.RbPlugin.Checked) { $hint = [string]$c.Strings.HintPlugin }
        elseif ($c.RbStartup.Checked) { $hint = [string]$c.Strings.HintStartup }
        elseif ($c.RbManual.Checked) { $hint = [string]$c.Strings.HintManual }
        $c.LblModeHint.Text = $hint
    }
    $state.UpdateOpacityLabel = {
        param($c)
        $fmt = [string]$c.Strings.OpacityFormat
        if (-not $fmt) { $fmt = '{0} %' }
        $c.LblOpacityValue.Text = [string]::Format($fmt, [int]$c.TrackOpacity.Value)
    }
    $state.UpdateKeyVisibility = {
        param($c)
        $show = ([int]$c.CbSource.SelectedIndex -eq 1)
        $c.LblKey.Visible = $show
        $c.TbKey.Visible = $show
        $c.BtnEye.Visible = $show
        $c.LblKeyHint.Visible = $show
        $c.LnkKey.Visible = $show
        # Высота группы: с ключом 186, без ключа 96 (в design-пикселях 96 DPI).
        $scale = 1.0
        try { if ($c.Form.DeviceDpi -gt 0) { $scale = [double]$c.Form.DeviceDpi / 96.0 } } catch { }
        $base = 96
        if ($show) { $base = 186 }
        $c.GrpBalance.Height = [int][math]::Round($base * $scale)
    }
    $state.ToggleKeyVisible = {
        param($c)
        $hidden = -not [bool]$c.TbKey.UseSystemPasswordChar
        $c.TbKey.UseSystemPasswordChar = $hidden
        if ($hidden) { $c.BtnEye.Text = [string]$c.Strings.EyeShow } else { $c.BtnEye.Text = [string]$c.Strings.EyeHide }
    }
    $state.GetValues = {
        param($c)
        $mode = 'manual'
        if ($c.RbPlugin.Checked) { $mode = 'plugin' }
        elseif ($c.RbStartup.Checked) { $mode = 'startup' }
        return [pscustomobject]@{
            LaunchMode      = $mode
            PluginInstalled = [bool]$c.Model.PluginInstalled
            TopMost         = [bool]$c.CbTopMost.Checked
            ThemeIndex      = [int]$c.CbTheme.SelectedIndex
            AccentBar       = [bool]$c.CbAccent.Checked
            Opacity         = [int]$c.TrackOpacity.Value
            LanguageIndex   = [int]$c.CbLanguage.SelectedIndex
            SoundIndex      = [int]$c.CbSound.SelectedIndex
            DoneVisibleSec  = ([string]$c.NumDone.Text).Trim()
            MaxSessions     = ([string]$c.NumSessions.Text).Trim()
            Balance         = [bool]$c.CbBalance.Checked
            SourceIndex     = [int]$c.CbSource.SelectedIndex
            BalanceApiKey   = [string]$c.TbKey.Text
        }
    }
    $state.ShowError = {
        param($c, [string]$Message)
        $c.LastError = $Message
        if ($c.Form.Visible) {
            try {
                [void][System.Windows.Forms.MessageBox]::Show($c.Form, $Message, [string]$c.Strings.Title, [System.Windows.Forms.MessageBoxButtons]::OK, [System.Windows.Forms.MessageBoxIcon]::Warning)
            } catch { }
        }
    }
    $state.SetDefaults = {
        param($c)
        $d = Get-SettingsDialogDefaults -PluginInstalled ([bool]$c.Model.PluginInstalled)
        if ($d.LaunchMode -eq 'plugin') { $c.RbPlugin.Checked = $true }
        elseif ($d.LaunchMode -eq 'startup') { $c.RbStartup.Checked = $true }
        else { $c.RbManual.Checked = $true }
        $c.CbTopMost.Checked = [bool]$d.TopMost
        $c.CbTheme.SelectedIndex = [int]$d.ThemeIndex
        $c.CbAccent.Checked = [bool]$d.AccentBar
        $c.TrackOpacity.Value = [int]$d.Opacity
        $c.CbLanguage.SelectedIndex = [int]$d.LanguageIndex
        $c.CbSound.SelectedIndex = [int]$d.SoundIndex
        $c.NumDone.Value = [decimal][int]$d.DoneVisibleSec
        $c.NumSessions.Value = [decimal][int]$d.MaxSessions
        $c.CbBalance.Checked = [bool]$d.Balance
        $c.CbSource.SelectedIndex = [int]$d.SourceIndex
        $c.TbKey.Text = [string]$d.BalanceApiKey
        $c.TbKey.UseSystemPasswordChar = $true
        $c.BtnEye.Text = [string]$c.Strings.EyeShow
        $c.ErrorProvider.SetError($c.NumDone, '')
        $c.ErrorProvider.SetError($c.NumSessions, '')
        & $c.UpdateModeHint $c
        & $c.UpdateOpacityLabel $c
        & $c.UpdateKeyVisibility $c
    }
    $state.ResetPosition = {
        param($c)
        if (-not $c.OnResetPosition) { return }
        try { & $c.OnResetPosition } catch { }
    }
    $state.OpenKeyLink = {
        param($c)
        if (-not $c.OnOpenLink) { return }
        $err = $null
        try { $err = & $c.OnOpenLink ([string]$c.Strings.KeyUrl) } catch { $err = [string]$c.Strings.ErrorOpenLink }
        if ($err) { & $c.ShowError $c ([string]$err) }
    }
    $state.RequestSave = {
        param($c)
        $c.ErrorProvider.SetError($c.NumDone, '')
        $c.ErrorProvider.SetError($c.NumSessions, '')
        $values = & $c.GetValues $c
        $fields = @(Get-SettingsDialogValidationErrors -Values $values)
        if ($fields.Count -gt 0) {
            # NumericUpDown сам приводит текст к границам, но если значение ещё не
            # зафиксировано (пустое/нечисловое) — не сохраняем, показываем ErrorProvider.
            $first = $null
            foreach ($f in $fields) {
                if ($f -eq 'DoneVisibleSec') {
                    $c.ErrorProvider.SetError($c.NumDone, ([string]::Format([string]$c.Strings.ErrorRange, 30, 3600)))
                    if (-not $first) { $first = $c.NumDone }
                } elseif ($f -eq 'MaxSessions') {
                    $c.ErrorProvider.SetError($c.NumSessions, ([string]::Format([string]$c.Strings.ErrorRange, 1, 3)))
                    if (-not $first) { $first = $c.NumSessions }
                }
            }
            if ($first) { try { [void]$first.Focus() } catch { } }
            $c.Accepted = $false
            return $false
        }
        $err = $null
        if ($c.OnSave) {
            try { $err = & $c.OnSave $values } catch { $err = [string]$c.Strings.ErrorSave }
        }
        if ($err) {
            $c.SaveError = [string]$err
            $c.Accepted = $false
            & $c.ShowError $c ([string]$err)
            return $false
        }
        $c.SaveError = $null
        $c.Values = $values
        $c.Accepted = $true
        $c.Form.DialogResult = [System.Windows.Forms.DialogResult]::OK
        $c.Form.Close()
        return $true
    }
    $state.TakeShot = {
        param($c, [string]$Path)
        if (-not $Path) { return $false }
        try {
            $dir = Split-Path -Parent $Path
            if ($dir -and -not (Test-Path -LiteralPath $dir)) { [void][System.IO.Directory]::CreateDirectory($dir) }
            $r = @(Get-DshDlgVisibleRect -Form $c.Form)
            $bmp = New-Object System.Drawing.Bitmap([int]$r[2], [int]$r[3])
            $g = [System.Drawing.Graphics]::FromImage($bmp)
            try { $g.CopyFromScreen([int]$r[0], [int]$r[1], 0, 0, (New-Object System.Drawing.Size([int]$r[2], [int]$r[3]))) } finally { $g.Dispose() }
            $bmp.Save($Path, [System.Drawing.Imaging.ImageFormat]::Png)
            $bmp.Dispose()
            return $true
        } catch {
            $c.ShotError = $_.Exception.Message
            return $false
        }
    }

    # ---- события (после начальной расстановки значений, чтобы не ловить служебные срабатывания)
    $rbPlugin.Add_CheckedChanged({ param($sender, $e) $c = $sender.FindForm().Tag; if ($c) { & $c.UpdateModeHint $c } })
    $rbStartup.Add_CheckedChanged({ param($sender, $e) $c = $sender.FindForm().Tag; if ($c) { & $c.UpdateModeHint $c } })
    $rbManual.Add_CheckedChanged({ param($sender, $e) $c = $sender.FindForm().Tag; if ($c) { & $c.UpdateModeHint $c } })
    $trackOpacity.Add_ValueChanged({ param($sender, $e) $c = $sender.FindForm().Tag; if ($c) { & $c.UpdateOpacityLabel $c } })
    $cbSource.Add_SelectedIndexChanged({ param($sender, $e) $c = $sender.FindForm().Tag; if ($c) { & $c.UpdateKeyVisibility $c } })
    $btnEye.Add_Click({ param($sender, $e) $c = $sender.FindForm().Tag; if ($c) { & $c.ToggleKeyVisible $c } })
    $btnDefaults.Add_Click({ param($sender, $e) $c = $sender.FindForm().Tag; if ($c) { & $c.SetDefaults $c } })
    $btnResetPosition.Add_Click({ param($sender, $e) $c = $sender.FindForm().Tag; if ($c) { & $c.ResetPosition $c } })
    $lnkKey.Add_LinkClicked({ param($sender, $e) $c = $sender.FindForm().Tag; if ($c) { & $c.OpenKeyLink $c } })
    $btnSave.Add_Click({ param($sender, $e) $c = $sender.FindForm().Tag; if ($c) { & $c.RequestSave $c } })
    $numDone.Add_ValueChanged({ param($sender, $e) $c = $sender.FindForm().Tag; if ($c) { $c.ErrorProvider.SetError($sender, '') } })
    $numSessions.Add_ValueChanged({ param($sender, $e) $c = $sender.FindForm().Tag; if ($c) { $c.ErrorProvider.SetError($sender, '') } })
    # После ухода фокуса NumericUpDown сам приводит значение к границам — снимаем ошибку.
    $numDone.Add_Leave({ param($sender, $e) $c = $sender.FindForm().Tag; if ($c) { $c.ErrorProvider.SetError($sender, '') } })
    $numSessions.Add_Leave({ param($sender, $e) $c = $sender.FindForm().Tag; if ($c) { $c.ErrorProvider.SetError($sender, '') } })

    # ---- начальное состояние
    & $state.UpdateModeHint $state
    & $state.UpdateOpacityLabel $state
    & $state.UpdateKeyVisibility $state
    Disable-DshDlgCompatibleText $form
    return $form
}

function Show-DshSettingsDialog {
    [CmdletBinding()]
    param(
        $Model,
        $Strings,
        [string]$Language = 'ru',
        [string]$IconPath = '',
        [IntPtr]$OwnerHwnd = [IntPtr]::Zero,
        [scriptblock]$OnResetPosition = $null,
        [scriptblock]$OnSave = $null,
        [scriptblock]$OnOpenLink = $null,
        [int]$AutoCloseMs = 0,
        [string]$ShotPath = '',
        [switch]$SaveOnClose
    )
    # Имя локальной переменной диалога — $dialogForm, а НЕ $form: в контроллере widget-ui.ps1
    # на script-scope живёт карточка $form, а PowerShell-колбэки (таймеры опроса/анимации,
    # OnResetPosition), вызванные во время вложенного модального цикла ShowDialog, видят
    # локальные переменные стека вызовов. С $form здесь Update-Snapshot сжимал бы диалог
    # до высоты карточки (92 px) и двигал бы диалог вместо карточки.
    $watch = [System.Diagnostics.Stopwatch]::StartNew()
    $dialogForm = New-DshSettingsDialog -Model $Model -Strings $Strings -Language $Language -IconPath $IconPath -OnResetPosition $OnResetPosition -OnSave $OnSave -OnOpenLink $OnOpenLink
    $c = $dialogForm.Tag
    $c.OpenWatch = $watch
    $c.OpenMs = $null
    $c.AutoCloseMs = $AutoCloseMs
    $c.ShotPath = [string]$ShotPath
    $c.SaveOnClose = [bool]$SaveOnClose
    # Только для снимка SelfTest: без интерактивного переднего плана окно должно быть
    # поверх остальных, чтобы CopyFromScreen захватил именно диалог. На вид не влияет.
    if ($ShotPath) { $dialogForm.TopMost = $true }

    $dialogForm.Add_Shown({
        param($sender, $e)
        $c = $sender.Tag
        if (-not $c) { return }
        if ($null -eq $c.OpenMs -and $c.OpenWatch) { $c.OpenMs = $c.OpenWatch.ElapsedMilliseconds }
        if ($c.AutoCloseMs -le 0 -or $c.AutoCloseTimer) { return }
        $timer = New-Object System.Windows.Forms.Timer
        $timer.Interval = [int]$c.AutoCloseMs
        $timer.Tag = $c
        $timer.Add_Tick({
            param($ts, $te)
            $ts.Stop()
            $c = $ts.Tag
            if (-not $c) { return }
            if ($c.ShotPath) { [void](& $c.TakeShot $c ([string]$c.ShotPath)) }
            if ($c.SaveOnClose) { [void](& $c.RequestSave $c) } else { $c.Form.Close() }
        })
        $c.AutoCloseTimer = $timer
        $timer.Start()
    })

    $ownerWindow = $null
    if ($OwnerHwnd -ne [IntPtr]::Zero) {
        try {
            $ownerWindow = New-Object System.Windows.Forms.NativeWindow
            $ownerWindow.AssignHandle($OwnerHwnd)
        } catch { $ownerWindow = $null }
    }
    try {
        if ($ownerWindow) { [void]$dialogForm.ShowDialog($ownerWindow) } else { [void]$dialogForm.ShowDialog() }
    } finally {
        if ($ownerWindow) { try { $ownerWindow.ReleaseHandle() } catch { } }
        try { if ($c.AutoCloseTimer) { $c.AutoCloseTimer.Stop(); $c.AutoCloseTimer.Dispose() } } catch { }
        try { $dialogForm.Dispose() } catch { }
    }
    $totalMs = $watch.ElapsedMilliseconds
    return [pscustomobject]@{
        Accepted = [bool]$c.Accepted
        Values   = $c.Values
        ShotError = $c.ShotError
        Timing   = [pscustomobject]@{ OpenMs = $c.OpenMs; TotalMs = $totalMs }
    }
}

# ------------------------------------------------------------------ диалог «О программе»

function New-DshAboutDialog {
    [CmdletBinding()]
    param(
        $Strings,
        [string]$Language = 'ru',
        [string]$IconPath = '',
        [scriptblock]$OnOpenRepo = $null,
        [scriptblock]$OnOpenFolder = $null
    )

    $baseFont = [System.Drawing.SystemFonts]::MessageBoxFont
    $form = New-Object System.Windows.Forms.Form
    $form.Text = [string]$Strings.Title
    $form.Font = $baseFont
    $form.FormBorderStyle = [System.Windows.Forms.FormBorderStyle]::FixedDialog
    $form.MaximizeBox = $false
    $form.MinimizeBox = $false
    $form.ShowInTaskbar = $false
    $form.StartPosition = [System.Windows.Forms.FormStartPosition]::CenterScreen
    $form.AutoScaleMode = [System.Windows.Forms.AutoScaleMode]::Dpi
    $form.AutoScaleDimensions = New-Object System.Drawing.SizeF(96, 96)
    $form.ClientSize = New-Object System.Drawing.Size(400, 218)
    $form.KeyPreview = $true
    if ($IconPath -and (Test-Path -LiteralPath $IconPath)) {
        try { $form.Icon = New-Object System.Drawing.Icon($IconPath) } catch { }
    }

    # Иконка 48px из .ico (кадр достаём сами: PNG-кадры Icon.ToBitmap не читает).
    $iconBitmap = Get-DshIconFrameBitmap -Path $IconPath -Size 48
    if (-not $iconBitmap) { $iconBitmap = Get-DshIconFrameBitmap -Path $IconPath -Size 64 }
    $pbIcon = $null
    if ($iconBitmap) {
        $pbIcon = New-Object System.Windows.Forms.PictureBox
        $pbIcon.Location = New-Object System.Drawing.Point(14, 8)
        $pbIcon.Size = New-Object System.Drawing.Size(48, 48)
        $pbIcon.SizeMode = [System.Windows.Forms.PictureBoxSizeMode]::Zoom
        $pbIcon.Image = $iconBitmap
        $form.Controls.Add($pbIcon)
    }

    # Заголовок — тот же системный шрифт, полужирное начертание (стандартный bold-заголовок).
    $titleFont = New-Object System.Drawing.Font($baseFont.FontFamily, [single]12, [System.Drawing.FontStyle]::Bold)
    $lblTitle = Add-DshDlgLabel $form 'DSH Widget' 74 6 310 26
    $lblTitle.Font = $titleFont
    $lblTitle.UseCompatibleTextRendering = $false
    $lblVersion = Add-DshDlgLabel $form ([string]$Strings.VersionText) 75 34 300 17
    $lblTagline = Add-DshDlgLabel $form ([string]$Strings.Tagline) 14 64 372 17
    $lblDesc1 = Add-DshDlgLabel $form ([string]$Strings.Desc1) 14 84 372 32
    $lblDesc2 = Add-DshDlgLabel $form ([string]$Strings.Desc2) 14 118 372 32
    $lblAuthor = Add-DshDlgLabel $form ([string]$Strings.AuthorText) 14 156 372 17
    $lblLicense = Add-DshDlgLabel $form ([string]$Strings.License) 14 175 90 17
    $lnkFolder = Add-DshDlgLink $form ([string]$Strings.FolderLabel) 112 173
    $repoUrl = [string]$Strings.RepoUrl
    $lnkRepo = $null
    $lblRepoPlaceholder = $null
    if ($repoUrl) {
        $lnkRepo = Add-DshDlgLink $form $repoUrl 14 194
    } else {
        $lblRepoPlaceholder = Add-DshDlgLabel $form ([string]$Strings.RepoPlaceholder) 14 195 372 17
    }

    $state = @{
        Form = $form; Strings = $Strings; Language = $Language
        OnOpenRepo = $OnOpenRepo; OnOpenFolder = $OnOpenFolder
        LblTitle = $lblTitle; LblVersion = $lblVersion; LblTagline = $lblTagline
        LblDesc1 = $lblDesc1; LblDesc2 = $lblDesc2; LblAuthor = $lblAuthor; LblLicense = $lblLicense
        PbIcon = $pbIcon; LnkFolder = $lnkFolder; LnkRepo = $lnkRepo; LblRepoPlaceholder = $lblRepoPlaceholder
        IconBitmap = $iconBitmap
        Accepted = $false; ShotError = $null; LastError = $null
        OpenMs = $null; OpenWatch = $null; AutoCloseMs = 0; AutoCloseTimer = $null; ShotPath = ''
    }
    $form.Tag = $state

    $state.ShowError = {
        param($c, [string]$Message)
        $c.LastError = $Message
        if ($c.Form.Visible) {
            try {
                [void][System.Windows.Forms.MessageBox]::Show($c.Form, $Message, [string]$c.Strings.Title, [System.Windows.Forms.MessageBoxButtons]::OK, [System.Windows.Forms.MessageBoxIcon]::Warning)
            } catch { }
        }
    }
    $state.OpenRepo = {
        param($c)
        $err = $null
        try { if ($c.OnOpenRepo) { $err = & $c.OnOpenRepo } } catch { $err = [string]$c.Strings.ErrorOpenLink }
        if ($err) { & $c.ShowError $c ([string]$err) }
    }
    $state.OpenFolder = {
        param($c)
        $err = $null
        try { if ($c.OnOpenFolder) { $err = & $c.OnOpenFolder } } catch { $err = [string]$c.Strings.ErrorOpenFolder }
        if ($err) { & $c.ShowError $c ([string]$err) }
    }
    $state.TakeShot = {
        param($c, [string]$Path)
        if (-not $Path) { return $false }
        try {
            $dir = Split-Path -Parent $Path
            if ($dir -and -not (Test-Path -LiteralPath $dir)) { [void][System.IO.Directory]::CreateDirectory($dir) }
            $r = @(Get-DshDlgVisibleRect -Form $c.Form)
            $bmp = New-Object System.Drawing.Bitmap([int]$r[2], [int]$r[3])
            $g = [System.Drawing.Graphics]::FromImage($bmp)
            try { $g.CopyFromScreen([int]$r[0], [int]$r[1], 0, 0, (New-Object System.Drawing.Size([int]$r[2], [int]$r[3]))) } finally { $g.Dispose() }
            $bmp.Save($Path, [System.Drawing.Imaging.ImageFormat]::Png)
            $bmp.Dispose()
            return $true
        } catch {
            $c.ShotError = $_.Exception.Message
            return $false
        }
    }

    if ($lnkRepo) {
        $lnkRepo.Add_LinkClicked({ param($sender, $e) $c = $sender.FindForm().Tag; if ($c) { & $c.OpenRepo $c } })
    }
    $lnkFolder.Add_LinkClicked({ param($sender, $e) $c = $sender.FindForm().Tag; if ($c) { & $c.OpenFolder $c } })
    $form.Add_KeyDown({
        param($sender, $e)
        if ($e.KeyCode -eq [System.Windows.Forms.Keys]::Escape) { $e.Handled = $true; $sender.Close() }
    })

    Disable-DshDlgCompatibleText $form
    return $form
}

function Show-DshAboutDialog {
    [CmdletBinding()]
    param(
        $Strings,
        [string]$Language = 'ru',
        [string]$IconPath = '',
        [IntPtr]$OwnerHwnd = [IntPtr]::Zero,
        [scriptblock]$OnOpenRepo = $null,
        [scriptblock]$OnOpenFolder = $null,
        [int]$AutoCloseMs = 0,
        [string]$ShotPath = ''
    )
    # Имя локальной переменной диалога — $dialogForm, а НЕ $form (та же причина, что и в
    # Show-DshSettingsDialog): иначе таймеры контроллера во время модального цикла видят
    # диалог вместо карточки $form из widget-ui.ps1.
    $watch = [System.Diagnostics.Stopwatch]::StartNew()
    $dialogForm = New-DshAboutDialog -Strings $Strings -Language $Language -IconPath $IconPath -OnOpenRepo $OnOpenRepo -OnOpenFolder $OnOpenFolder
    $c = $dialogForm.Tag
    $c.OpenWatch = $watch
    $c.OpenMs = $null
    $c.AutoCloseMs = $AutoCloseMs
    $c.ShotPath = [string]$ShotPath
    # Только для снимка SelfTest (см. Show-DshSettingsDialog): окно поверх остальных.
    if ($ShotPath) { $dialogForm.TopMost = $true }

    $dialogForm.Add_Shown({
        param($sender, $e)
        $c = $sender.Tag
        if (-not $c) { return }
        if ($null -eq $c.OpenMs -and $c.OpenWatch) { $c.OpenMs = $c.OpenWatch.ElapsedMilliseconds }
        if ($c.AutoCloseMs -le 0 -or $c.AutoCloseTimer) { return }
        $timer = New-Object System.Windows.Forms.Timer
        $timer.Interval = [int]$c.AutoCloseMs
        $timer.Tag = $c
        $timer.Add_Tick({
            param($ts, $te)
            $ts.Stop()
            $c = $ts.Tag
            if (-not $c) { return }
            if ($c.ShotPath) { [void](& $c.TakeShot $c ([string]$c.ShotPath)) }
            $c.Form.Close()
        })
        $c.AutoCloseTimer = $timer
        $timer.Start()
    })

    $ownerWindow = $null
    if ($OwnerHwnd -ne [IntPtr]::Zero) {
        try {
            $ownerWindow = New-Object System.Windows.Forms.NativeWindow
            $ownerWindow.AssignHandle($OwnerHwnd)
        } catch { $ownerWindow = $null }
    }
    try {
        if ($ownerWindow) { [void]$dialogForm.ShowDialog($ownerWindow) } else { [void]$dialogForm.ShowDialog() }
    } finally {
        if ($ownerWindow) { try { $ownerWindow.ReleaseHandle() } catch { } }
        try { if ($c.AutoCloseTimer) { $c.AutoCloseTimer.Stop(); $c.AutoCloseTimer.Dispose() } } catch { }
        try { if ($c.IconBitmap) { $c.IconBitmap.Dispose() } } catch { }
        try { $dialogForm.Dispose() } catch { }
    }
    $totalMs = $watch.ElapsedMilliseconds
    return [pscustomobject]@{
        Accepted  = $false
        ShotError = $c.ShotError
        Timing    = [pscustomobject]@{ OpenMs = $c.OpenMs; TotalMs = $totalMs }
    }
}
