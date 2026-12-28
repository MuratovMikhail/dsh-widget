#requires -Version 5.1
<#
    DSH Widget — headless-тесты системных WinForms-диалогов «Настройки виджета» и «О программе».

    Запуск (Windows PowerShell 5.1, STA, без интерактивного ввода):
        powershell.exe -NoProfile -STA -ExecutionPolicy Bypass -File tools\test-dialog-ui.ps1

    Что проверяется:
      * чистая логика: модель формы, значения по умолчанию, валидация, Result -> config/effects;
      * штатные контролы WinForms в собранных формах, системные цвета/шрифты, отсутствие WPF и
        собственной отрисовки/FlatStyle/палитр (сканер кода без комментариев);
      * поведение без ввода пользователя: ключ (маска/показ/значение), источник баланса, подсказки
        режимов, прозрачность, «Вернуть по умолчанию», «Отмена» без сохранения, ошибка валидации
        через ErrorProvider, ошибка записи от контроллера, успешный Save;
      * offscreen DrawToBitmap: текст Label/Button/CheckBox/RadioButton с UseCompatibleTextRendering=false
        даёт больше двух цветов и промежуточные пиксели (детектор ловит двухцветный растр);
      * компактные размеры форм, TrackBar без засечек, обычная высота полей; 6 системных GroupBox
        с точными заголовками/геометрией (включая отдельную группу «Язык»), футер, прозрачность 10..100;
      * живой цикл сообщений (Application.Run): настоящий вложенный ShowDialog из обработчика
        события при работающем независимом таймере, который, как Update-Snapshot контроллера,
        обращается к script-scope $form (высота карточки 92) — диалог обязан сохранить
        620x540 / 416x257 и не сжаться до 92 (регрессия на коллизию имён $form);
      * меню трея/карточки: системное Win32-меню через ContextMenu/MenuItem (без ContextMenuStrip
        и тёмного рендерера), 6 пунктов + 2 штатных разделителя, прежние обработчики, Popup
        обновляет «Скрыть/Показать» и Enabled пункта баланса, единый экземпляр для трея и формы;
      * стартовый кадр: нейтральный локализованный placeholder «Подключаюсь… / Загружаю состояние…»
        до первого реального опроса движка; offline-текст — только после фактической неудачи
        первого опроса; SelfTest этого placeholder не показывает; startupPending входит в viewKey;
      * белые списки упаковки и шаг CI.
#>

$ErrorActionPreference = 'Stop'

if ([System.Threading.Thread]::CurrentThread.GetApartmentState() -ne [System.Threading.ApartmentState]::STA) {
    Write-Output 'FAIL: test must run in an STA thread (use powershell.exe -STA)'
    exit 1
}

$RepoRoot = Split-Path -Parent $PSScriptRoot
$script:pass = 0
$script:fail = 0
$script:expectedVersion = (Get-Content -LiteralPath (Join-Path $RepoRoot 'VERSION') -Raw -Encoding UTF8).Trim()

function Assert-True {
    param($Condition, [string]$Name)
    if ($Condition) { $script:pass++ } else { $script:fail++; Write-Output ('FAIL: ' + $Name) }
}
function Assert-Equal {
    param($Actual, $Expected, [string]$Name)
    if ($Actual -eq $Expected) { $script:pass++ } else { $script:fail++; Write-Output ('FAIL: ' + $Name + ' (expected [' + $Expected + '], got [' + $Actual + '])') }
}
function Section([string]$Name) { Write-Output ('--- ' + $Name) }

Add-Type -AssemblyName System.Windows.Forms
Add-Type -AssemblyName System.Drawing
[System.Windows.Forms.Application]::EnableVisualStyles()
[System.Windows.Forms.Application]::SetCompatibleTextRenderingDefault($false)

$dialogPath = Join-Path $RepoRoot 'widget-dialogs.ps1'
$uiPath = Join-Path $RepoRoot 'widget-ui.ps1'
$iconPath = Join-Path $RepoRoot 'assets\DSHWidget.ico'
Assert-True (Test-Path -LiteralPath $dialogPath) 'widget-dialogs.ps1 exists'
. $dialogPath

# ================================================================== helpers

function Get-CodeOnly {
    # Текст файла без комментариев (<# ... #> и строк, начинающихся с #).
    param([string]$Path)
    $t = [System.IO.File]::ReadAllText($Path, [System.Text.Encoding]::UTF8)
    $t = [regex]::Replace($t, '(?s)<#.*?#>', '')
    $lines = @($t -split "`r?`n" | Where-Object { $_ -notmatch '^\s*#' })
    return ($lines -join "`n")
}

function Read-TestLocale {
    param([string]$Lang)
    $map = @{}
    $p = Join-Path $RepoRoot ('locale\' + $Lang + '.json')
    $obj = Get-Content -LiteralPath $p -Raw -Encoding UTF8 | ConvertFrom-Json
    foreach ($prop in $obj.PSObject.Properties) { $map[[string]$prop.Name] = [string]$prop.Value }
    return $map
}

function Tr {
    param($Map, [string]$Text)
    if ($Map.ContainsKey($Text)) { return [string]$Map[$Text] }
    return $Text
}

function Get-TestSettingsStrings {
    param([string]$Lang = 'ru', [bool]$PluginInstalled = $true)
    $m = Read-TestLocale $Lang
    $pluginNote = if (-not $PluginInstalled) { Tr $m 'Плагин не установлен: режим «вместе с DSH» недоступен. Переустановите виджет.' } else { '' }
    $hintPlugin = Tr $m 'Виджет откроется вместе с DSH и закроется вместе с ним.'
    $hintStartup = Tr $m 'Виджет будет работать всегда, даже если DSH закрыт.'
    $hintManual = Tr $m 'Запуск только ярлыком из «Пуск». Автозапуска нет.'
    if ($pluginNote) { $hintStartup = $pluginNote + "`n" + $hintStartup; $hintManual = $pluginNote + "`n" + $hintManual }
    return @{
        Title = (Tr $m 'Настройки виджета'); GroupLaunch = (Tr $m 'Запуск и окно')
        RbPlugin = (Tr $m 'Вместе с DeepSeek Harness'); RbStartup = (Tr $m 'При входе в Windows'); RbManual = (Tr $m 'Только вручную, по ярлыку')
        HintPlugin = $hintPlugin; HintStartup = $hintStartup; HintManual = $hintManual
        CbTopMost = (Tr $m 'Поверх всех окон'); BtnResetPosition = (Tr $m 'Вернуть виджет в угол')
        GroupLook = (Tr $m 'Оформление'); LblTheme = (Tr $m 'Тема')
        ThemeItems = @((Tr $m 'Как в системе'), (Tr $m 'Светлая'), (Tr $m 'Тёмная'))
        CbAccent = (Tr $m 'Цвет индикатора и названия как в Windows'); LblOpacity = (Tr $m 'Прозрачность виджета'); OpacityFormat = '{0} %'
        GroupLanguage = (Tr $m 'Язык'); LangItems = @((Tr $m 'Авто'), 'English', (Tr $m 'Русский'), '简体中文')
        HintLanguage = (Tr $m 'Применится после перезапуска виджета.')
        GroupNotifications = (Tr $m 'Уведомления'); LblSound = (Tr $m 'Звук завершения')
        SoundItems = @((Tr $m 'Встроенный «тук-тук»'), (Tr $m 'Системный сигнал Windows'), (Tr $m 'Без звука'))
        HintSound = (Tr $m 'При ошибке звучит системный сигнал Windows.')
        LblDone = (Tr $m 'Сколько секунд показывать «Готово» и ошибку'); UnitSeconds = (Tr $m 'сек')
        GroupCard = (Tr $m 'Карточка'); LblSessions = (Tr $m 'Сколько сессий показывать одновременно')
        GroupBalance = (Tr $m 'Баланс DeepSeek'); CbBalance = (Tr $m 'Показывать баланс DeepSeek'); LblSource = (Tr $m 'Откуда брать баланс')
        SourceItems = @((Tr $m 'Аккаунт DeepSeek (как в DSH)'), (Tr $m 'Свой ключ DeepSeek'), (Tr $m 'Выключен'))
        LblKey = (Tr $m 'Ключ DeepSeek'); HintKey = (Tr $m 'Хранится локально в config.json'); LinkKey = (Tr $m 'Где взять ключ?')
        KeyUrl = 'https://platform.deepseek.com/api_keys'; EyeShow = (Tr $m 'Показать ключ'); EyeHide = (Tr $m 'Скрыть ключ')
        BtnDefaults = (Tr $m 'Вернуть по умолчанию'); BtnCancel = (Tr $m 'Отмена'); BtnSave = (Tr $m 'Сохранить')
        ErrorRange = (Tr $m 'Введите целое число от {0} до {1}.'); ErrorSave = (Tr $m 'Не удалось сохранить настройки. Проверьте доступ к файлу config.json.')
        ErrorOpenLink = (Tr $m 'Не удалось открыть ссылку.')
    }
}

function Get-TestAboutStrings {
    param([string]$Lang = 'ru', [string]$RepoUrl = 'https://github.com/MuratovMikhail/dsh-widget')
    $m = Read-TestLocale $Lang
    return @{
        Title = (Tr $m 'О DSH Widget'); VersionText = ((Tr $m 'Версия ') + $script:expectedVersion)
        Tagline = (Tr $m 'Виджет состояния DeepSeek Harness для Windows.')
        Desc1 = (Tr $m 'Показывает, чем занят агент, чего он ждёт от вас и что уже готово.')
        Desc2 = (Tr $m 'Неофициальный проект. DSH не изменяется: виджет только читает локальные журналы сессий.')
        AuthorText = ((Tr $m 'Автор: ') + (Tr $m 'Муратов Михаил')); License = (Tr $m 'Лицензия MIT'); RepoLabel = 'GitHub'
        RepoUrl = $RepoUrl; RepoPlaceholder = (Tr $m 'Ссылка появится после публикации репозитория.')
        FolderLabel = (Tr $m 'Открыть папку виджета'); ErrorOpenLink = (Tr $m 'Не удалось открыть ссылку.'); ErrorOpenFolder = (Tr $m 'Не удалось открыть папку виджета.')
    }
}

function Get-WidgetConfig {
    param([hashtable]$Overrides = @{})
    $cfg = [ordered]@{
        port = 45871; sound = $true; soundMode = 'builtin'; theme = 'system'; opacity = 100; accentBar = $true
        autostart = $false; launchMode = ''; exitWhenDshClosedMin = 10; x = $null; y = $null
        balance = $true; balanceSource = 'account'; balanceApiKey = ''; balanceIntervalSec = 300
        pinnedSessionId = $null; topMost = $true; doneVisibleSec = 180; maxSessions = 3; language = 'auto'
    }
    foreach ($k in $Overrides.Keys) { $cfg[$k] = $Overrides[$k] }
    return [pscustomobject]$cfg
}

function Get-AllControls {
    param($Root)
    $all = New-Object System.Collections.Generic.List[object]
    $queue = New-Object System.Collections.Generic.Queue[object]
    $queue.Enqueue($Root)
    while ($queue.Count -gt 0) {
        $c = $queue.Dequeue()
        foreach ($ch in $c.Controls) { $all.Add($ch); $queue.Enqueue($ch) }
    }
    return @($all.ToArray())
}

function Get-BitmapTextStats {
    # distinct ARGB colors + "промежуточные" пиксели: не фон и не почти чёрный текст.
    param($Bitmap)
    $bg = $Bitmap.GetPixel(0, 0).ToArgb()
    $colors = New-Object 'System.Collections.Generic.HashSet[int]'
    $mid = 0
    for ($y = 0; $y -lt $Bitmap.Height; $y++) {
        for ($x = 0; $x -lt $Bitmap.Width; $x++) {
            $p = $Bitmap.GetPixel($x, $y)
            [void]$colors.Add($p.ToArgb())
            if ($p.ToArgb() -ne $bg -and ($p.R -gt 40 -or $p.G -gt 40 -or $p.B -gt 40)) { $mid++ }
        }
    }
    return [pscustomobject]@{ Colors = $colors.Count; Intermediate = $mid; Bg = $bg; HasAA = ($colors.Count -gt 2 -and $mid -gt 0) }
}

function Get-ControlRenderStats {
    param($Control)
    $bmp = New-Object System.Drawing.Bitmap($Control.Width, $Control.Height)
    try {
        $Control.DrawToBitmap($bmp, (New-Object System.Drawing.Rectangle(0, 0, $Control.Width, $Control.Height)))
        return (Get-BitmapTextStats $bmp)
    } finally { $bmp.Dispose() }
}

function Set-NumericRawText {
    # Внутренний edit NumericUpDown: позволяет смоделировать ещё не зафиксированный
    # пользовательский ввод (обычный Text-сеттер сразу приводит значение к границам).
    param($Numeric, [string]$Text)
    $edit = @($Numeric.Controls | Where-Object { $_.GetType().Name -eq 'UpDownEdit' })[0]
    if (-not $edit) { throw 'UpDownEdit not found inside NumericUpDown' }
    $edit.Text = $Text
}

function Move-Offscreen {
    param($Form)
    $Form.StartPosition = [System.Windows.Forms.FormStartPosition]::Manual
    $Form.Location = New-Object System.Drawing.Point(-32000, -32000)
    $Form.ShowInTaskbar = $false
}

$baseFont = [System.Drawing.SystemFonts]::MessageBoxFont
$winBack = [System.Drawing.SystemColors]::Window
$winText = [System.Drawing.SystemColors]::WindowText
$ctlBack = [System.Drawing.SystemColors]::Control
$ctlText = [System.Drawing.SystemColors]::ControlText

# ================================================================== 1. ЧИСТАЯ ЛОГИКА

Section 'Model: config -> form'
$mDefault = ConvertTo-SettingsDialogModel -Config (Get-WidgetConfig) -PluginInstalled $true
Assert-Equal $mDefault.LaunchMode 'plugin' 'empty launchMode + plugin installed -> plugin'
Assert-Equal $mDefault.TopMost $true 'default topMost'
Assert-Equal $mDefault.ThemeIndex 0 'default theme index'
Assert-Equal $mDefault.AccentBar $true 'default accentBar'
Assert-Equal $mDefault.Opacity 100 'default opacity'
Assert-Equal $mDefault.LanguageIndex 0 'default language index'
Assert-Equal $mDefault.SoundIndex 0 'default sound index'
Assert-Equal $mDefault.DoneVisibleSec '180' 'default doneVisibleSec'
Assert-Equal $mDefault.MaxSessions '3' 'default maxSessions'
Assert-Equal $mDefault.Balance $true 'default balance'
Assert-Equal $mDefault.SourceIndex 0 'default source index'
Assert-Equal $mDefault.BalanceApiKey '' 'default api key'

$mNoPlugin = ConvertTo-SettingsDialogModel -Config (Get-WidgetConfig) -PluginInstalled $false
Assert-Equal $mNoPlugin.LaunchMode 'manual' 'empty launchMode + no plugin -> manual'
$mStale = ConvertTo-SettingsDialogModel -Config (Get-WidgetConfig @{ launchMode = 'plugin' }) -PluginInstalled $false
Assert-Equal $mStale.LaunchMode 'manual' 'saved plugin without bridge -> manual'
$mStale2 = ConvertTo-SettingsDialogModel -Config (Get-WidgetConfig @{ launchMode = 'klingon' }) -PluginInstalled $true
Assert-Equal $mStale2.LaunchMode 'plugin' 'unknown launchMode -> plugin when bridge installed'
$mStale3 = ConvertTo-SettingsDialogModel -Config (Get-WidgetConfig @{ launchMode = 'klingon' }) -PluginInstalled $false
Assert-Equal $mStale3.LaunchMode 'manual' 'unknown launchMode -> manual without bridge'

$mAll = ConvertTo-SettingsDialogModel -Config (Get-WidgetConfig @{ launchMode = 'startup'; theme = 'light'; opacity = 70; soundMode = 'system'; doneVisibleSec = 42; maxSessions = 2; balance = $false; balanceSource = 'apikey'; balanceApiKey = 'sk-x'; language = 'zh-CN'; topMost = $false; accentBar = $false }) -PluginInstalled $true
Assert-Equal $mAll.LaunchMode 'startup' 'launchMode startup kept'
Assert-Equal $mAll.ThemeIndex 1 'theme light -> index 1'
Assert-Equal $mAll.Opacity 70 'opacity read'
Assert-Equal $mAll.SoundIndex 1 'soundMode system -> index 1'
Assert-Equal $mAll.DoneVisibleSec '42' 'doneVisibleSec read'
Assert-Equal $mAll.MaxSessions '2' 'maxSessions read'
Assert-Equal $mAll.Balance $false 'balance false read'
Assert-Equal $mAll.SourceIndex 1 'balanceSource apikey -> index 1'
Assert-Equal $mAll.BalanceApiKey 'sk-x' 'api key read into model'
Assert-Equal $mAll.LanguageIndex 3 'language zh-CN -> index 3'
Assert-Equal $mAll.TopMost $false 'topMost false read'
Assert-Equal $mAll.AccentBar $false 'accentBar false read'

$mDark = ConvertTo-SettingsDialogModel -Config (Get-WidgetConfig @{ theme = 'dark'; soundMode = 'off'; balanceSource = 'off' }) -PluginInstalled $true
Assert-Equal $mDark.ThemeIndex 2 'theme dark -> index 2'
Assert-Equal $mDark.SoundIndex 2 'soundMode off -> index 2'
Assert-Equal $mDark.SourceIndex 2 'balanceSource off -> index 2'
$mSoundFlag = ConvertTo-SettingsDialogModel -Config (Get-WidgetConfig @{ sound = $false; soundMode = 'builtin' }) -PluginInstalled $true
Assert-Equal $mSoundFlag.SoundIndex 2 'sound=false legacy flag -> sound index off'
$mLangEn = ConvertTo-SettingsDialogModel -Config (Get-WidgetConfig @{ language = 'en' }) -PluginInstalled $true
Assert-Equal $mLangEn.LanguageIndex 1 'language en -> index 1'
$mLangRu = ConvertTo-SettingsDialogModel -Config (Get-WidgetConfig @{ language = 'ru' }) -PluginInstalled $true
Assert-Equal $mLangRu.LanguageIndex 2 'language ru -> index 2'
$mLangBad = ConvertTo-SettingsDialogModel -Config (Get-WidgetConfig @{ language = 'xx' }) -PluginInstalled $true
Assert-Equal $mLangBad.LanguageIndex 0 'unknown language -> auto index 0'

$mClamp = ConvertTo-SettingsDialogModel -Config (Get-WidgetConfig @{ opacity = 5; doneVisibleSec = 99999; maxSessions = 0; theme = 'dark'; sound = $false; soundMode = 'off'; balanceSource = 'apikey' }) -PluginInstalled $true
Assert-Equal $mClamp.Opacity 10 'opacity 5 clamped to 10 (new 10..100 range)'
Assert-Equal $mClamp.DoneVisibleSec '3600' 'doneVisibleSec high clamped to 3600'
Assert-Equal $mClamp.MaxSessions '1' 'maxSessions low clamped to 1'
$mClamp2 = ConvertTo-SettingsDialogModel -Config (Get-WidgetConfig @{ opacity = 130; doneVisibleSec = 5; maxSessions = 9 }) -PluginInstalled $true
Assert-Equal $mClamp2.Opacity 100 'opacity high clamped to 100'
Assert-Equal $mClamp2.DoneVisibleSec '30' 'doneVisibleSec low clamped to 30'
Assert-Equal $mClamp2.MaxSessions '3' 'maxSessions high clamped to 3'

# Прозрачность 10..100: 10 читается как 10, 10–49 сохраняются (старого пола 50 больше нет).
$mOpacity10 = ConvertTo-SettingsDialogModel -Config (Get-WidgetConfig @{ opacity = 10 }) -PluginInstalled $true
Assert-Equal $mOpacity10.Opacity 10 'model: opacity 10 read as 10'
$mOpacity9 = ConvertTo-SettingsDialogModel -Config (Get-WidgetConfig @{ opacity = 9 }) -PluginInstalled $true
Assert-Equal $mOpacity9.Opacity 10 'model: opacity 9 clamped to 10'
$mOpacity49 = ConvertTo-SettingsDialogModel -Config (Get-WidgetConfig @{ opacity = 49 }) -PluginInstalled $true
Assert-Equal $mOpacity49.Opacity 49 'model: opacity 49 preserved (no old 50 floor)'
$mOpacity100 = ConvertTo-SettingsDialogModel -Config (Get-WidgetConfig @{ opacity = 100 }) -PluginInstalled $true
Assert-Equal $mOpacity100.Opacity 100 'model: opacity 100 read as 100'
$mOpacity101 = ConvertTo-SettingsDialogModel -Config (Get-WidgetConfig @{ opacity = 101 }) -PluginInstalled $true
Assert-Equal $mOpacity101.Opacity 100 'model: opacity 101 clamped to 100'
$mOpacityNeg = ConvertTo-SettingsDialogModel -Config (Get-WidgetConfig @{ opacity = -20 }) -PluginInstalled $true
Assert-Equal $mOpacityNeg.Opacity 10 'model: negative opacity clamped to 10'
$mOpacityNan = ConvertTo-SettingsDialogModel -Config (Get-WidgetConfig @{ opacity = 'abc' }) -PluginInstalled $true
Assert-Equal $mOpacityNan.Opacity 100 'model: non-numeric opacity -> 100'

Section 'Validation: integer text and field errors'
Assert-True (Test-SettingsDialogIntegerText '180' 30 3600) '180 valid for 30..3600'
Assert-True (Test-SettingsDialogIntegerText '30' 30 3600) 'low bound valid'
Assert-True (Test-SettingsDialogIntegerText '3600' 30 3600) 'high bound valid'
Assert-True (Test-SettingsDialogIntegerText ' 180 ' 30 3600) 'surrounding spaces valid'
Assert-True (-not (Test-SettingsDialogIntegerText '29' 30 3600)) '29 invalid for 30..3600'
Assert-True (-not (Test-SettingsDialogIntegerText '3601' 30 3600)) '3601 invalid for 30..3600'
Assert-True (-not (Test-SettingsDialogIntegerText 'abc' 30 3600)) 'abc invalid'
Assert-True (-not (Test-SettingsDialogIntegerText '' 30 3600)) 'empty invalid'
Assert-True (-not (Test-SettingsDialogIntegerText '1.5' 30 3600)) 'fraction invalid'
Assert-True (-not (Test-SettingsDialogIntegerText '-5' 30 3600)) 'negative invalid'
Assert-True (-not (Test-SettingsDialogIntegerText $null 30 3600)) 'null invalid'
Assert-True (-not (Test-SettingsDialogIntegerText '99999999999999999999' 30 3600)) 'overflow invalid'
Assert-True (Test-SettingsDialogIntegerText '1' 1 3) '1 valid for sessions 1..3'
Assert-True (Test-SettingsDialogIntegerText '3' 1 3) '3 valid for sessions 1..3'
Assert-True (-not (Test-SettingsDialogIntegerText '0' 1 3)) '0 invalid for sessions 1..3'
Assert-True (-not (Test-SettingsDialogIntegerText '4' 1 3)) '4 invalid for sessions 1..3'

$veOk = @(Get-SettingsDialogValidationErrors -Values ([pscustomobject]@{ DoneVisibleSec = '180'; MaxSessions = '3' }))
Assert-Equal $veOk.Count 0 'valid values -> no errors'
$veDone = @(Get-SettingsDialogValidationErrors -Values ([pscustomobject]@{ DoneVisibleSec = ''; MaxSessions = '3' }))
Assert-Equal $veDone.Count 1 'empty done -> one error'
Assert-Equal $veDone[0] 'DoneVisibleSec' 'empty done -> DoneVisibleSec'
$veSess = @(Get-SettingsDialogValidationErrors -Values ([pscustomobject]@{ DoneVisibleSec = '180'; MaxSessions = 'x' }))
Assert-Equal $veSess.Count 1 'bad sessions -> one error'
Assert-Equal $veSess[0] 'MaxSessions' 'bad sessions -> MaxSessions'
$veBoth = @(Get-SettingsDialogValidationErrors -Values ([pscustomobject]@{ DoneVisibleSec = '29'; MaxSessions = '4' }))
Assert-Equal $veBoth.Count 2 'both invalid -> two errors'
Assert-Equal $veBoth[0] 'DoneVisibleSec' 'errors ordered: Done first'
Assert-Equal $veBoth[1] 'MaxSessions' 'errors ordered: Sessions second'

Section 'Defaults: pure values'
$dInstalled = Get-SettingsDialogDefaults -PluginInstalled $true
Assert-Equal $dInstalled.LaunchMode 'plugin' 'defaults: plugin when installed'
Assert-Equal $dInstalled.TopMost $true 'defaults: topMost true'
Assert-Equal $dInstalled.ThemeIndex 0 'defaults: theme system'
Assert-Equal $dInstalled.AccentBar $true 'defaults: accentBar true'
Assert-Equal $dInstalled.Opacity 100 'defaults: opacity 100'
Assert-Equal $dInstalled.LanguageIndex 0 'defaults: language auto'
Assert-Equal $dInstalled.SoundIndex 0 'defaults: sound builtin'
Assert-Equal $dInstalled.DoneVisibleSec '180' 'defaults: done 180'
Assert-Equal $dInstalled.MaxSessions '3' 'defaults: sessions 3'
Assert-Equal $dInstalled.Balance $true 'defaults: balance true'
Assert-Equal $dInstalled.SourceIndex 0 'defaults: source account'
Assert-Equal $dInstalled.BalanceApiKey '' 'defaults: api key empty'
$dNoPlugin = Get-SettingsDialogDefaults -PluginInstalled $false
Assert-Equal $dNoPlugin.LaunchMode 'manual' 'defaults: manual without bridge'

$convDef = ConvertFrom-SettingsDialogResult -Values $dInstalled -PluginInstalled $true
Assert-Equal $convDef.Config.launchMode 'plugin' 'defaults result: launchMode plugin'
Assert-Equal $convDef.Config.autostart $false 'defaults result: autostart false'
Assert-Equal $convDef.Config.exitWhenDshClosedMin 5 'defaults result: exitWhenDshClosedMin 5 for plugin'
Assert-Equal $convDef.Config.topMost $true 'defaults result: topMost true'
Assert-Equal $convDef.Config.theme 'system' 'defaults result: theme system'
Assert-Equal $convDef.Config.sound $true 'defaults result: sound true'
Assert-Equal $convDef.Config.soundMode 'builtin' 'defaults result: soundMode builtin'
Assert-Equal $convDef.Config.doneVisibleSec 180 'defaults result: done 180'
Assert-Equal $convDef.Config.maxSessions 3 'defaults result: sessions 3'
Assert-Equal $convDef.Config.opacity 100 'defaults result: opacity 100'
Assert-Equal $convDef.Config.accentBar $true 'defaults result: accentBar true'
Assert-Equal $convDef.Config.balance $true 'defaults result: balance true'
Assert-Equal $convDef.Config.balanceSource 'account' 'defaults result: balanceSource account'
Assert-Equal $convDef.Config.balanceApiKey '' 'defaults result: api key empty'
Assert-Equal $convDef.Config.language 'auto' 'defaults result: language auto'
$convDefNo = ConvertFrom-SettingsDialogResult -Values $dNoPlugin -PluginInstalled $false
Assert-Equal $convDefNo.Config.launchMode 'manual' 'defaults result no bridge: manual'
Assert-Equal $convDefNo.Config.exitWhenDshClosedMin 0 'defaults result no bridge: exit 0'
Assert-Equal $convDefNo.Effects.RemoveBridge $false 'defaults result no bridge: no bridge removal'

Section 'Result -> config + effects'
$formVals = [pscustomobject]@{
    LaunchMode = 'plugin'; PluginInstalled = $true; TopMost = $false; ThemeIndex = 2; AccentBar = $false; Opacity = 65
    LanguageIndex = 2; SoundIndex = 1; DoneVisibleSec = ' 45 '; MaxSessions = ' 2 '; Balance = $false; SourceIndex = 1; BalanceApiKey = '  sk-abc  '
}
$conv = ConvertFrom-SettingsDialogResult -Values $formVals -PluginInstalled $true
Assert-Equal $conv.Config.launchMode 'plugin' 'Result: launchMode plugin'
Assert-Equal $conv.Config.autostart $false 'Result: plugin autostart false'
Assert-Equal $conv.Config.exitWhenDshClosedMin 5 'Result: plugin exit 5 min'
Assert-Equal $conv.Config.topMost $false 'Result: topMost false'
Assert-Equal $conv.Config.theme 'dark' 'Result: theme dark'
Assert-Equal $conv.Config.sound $true 'Result: sound true for system'
Assert-Equal $conv.Config.soundMode 'system' 'Result: soundMode system'
Assert-Equal $conv.Config.doneVisibleSec 45 'Result: doneVisibleSec trimmed int'
Assert-Equal $conv.Config.maxSessions 2 'Result: maxSessions trimmed int'
Assert-Equal $conv.Config.opacity 65 'Result: opacity 65'
Assert-Equal $conv.Config.accentBar $false 'Result: accentBar false'
Assert-Equal $conv.Config.balance $false 'Result: balance false'
Assert-Equal $conv.Config.balanceSource 'apikey' 'Result: balanceSource apikey'
Assert-Equal $conv.Config.balanceApiKey 'sk-abc' 'Result: api key trimmed'
Assert-Equal $conv.Config.language 'ru' 'Result: language ru'
Assert-Equal $conv.Effects.RemoveBridge $false 'Result: plugin keeps bridge'
Assert-Equal $conv.Effects.ResetCustomSoundBroken $true 'Result: custom sound reset flag'
Assert-Equal $conv.Effects.ModeFallback $false 'Result: no mode fallback'
Assert-Equal $conv.Effects.RequestedMode 'plugin' 'Result: requested mode recorded'

$convStartup = ConvertFrom-SettingsDialogResult -Values ([pscustomobject]@{ LaunchMode = 'startup'; ThemeIndex = 0; AccentBar = $true; Opacity = 100; LanguageIndex = 0; SoundIndex = 2; DoneVisibleSec = '30'; MaxSessions = '1'; Balance = $true; SourceIndex = 0; BalanceApiKey = ''; TopMost = $true }) -PluginInstalled $true
Assert-Equal $convStartup.Config.launchMode 'startup' 'Startup: launchMode'
Assert-Equal $convStartup.Config.autostart $true 'Startup: autostart true'
Assert-Equal $convStartup.Config.exitWhenDshClosedMin 0 'Startup: exit 0'
Assert-Equal $convStartup.Config.sound $false 'Startup: sound index 2 -> sound false'
Assert-Equal $convStartup.Config.soundMode 'off' 'Startup: soundMode off'
Assert-Equal $convStartup.Effects.RemoveBridge $true 'Startup: RemoveBridge true with bridge installed'
Assert-True ($convStartup.Config -is [System.Collections.Specialized.OrderedDictionary]) 'Result config is ordered dictionary'

$convManual = ConvertFrom-SettingsDialogResult -Values ([pscustomobject]@{ LaunchMode = 'manual'; ThemeIndex = 0; AccentBar = $true; Opacity = 100; LanguageIndex = 0; SoundIndex = 0; DoneVisibleSec = '180'; MaxSessions = '3'; Balance = $true; SourceIndex = 0; BalanceApiKey = ''; TopMost = $true }) -PluginInstalled $true
Assert-Equal $convManual.Config.launchMode 'manual' 'Manual: launchMode'
Assert-Equal $convManual.Config.autostart $false 'Manual: autostart false'
Assert-Equal $convManual.Config.exitWhenDshClosedMin 0 'Manual: exit 0'
Assert-Equal $convManual.Effects.RemoveBridge $true 'Manual: RemoveBridge true with bridge installed'

$convManualNo = ConvertFrom-SettingsDialogResult -Values ([pscustomobject]@{ LaunchMode = 'manual'; ThemeIndex = 0; AccentBar = $true; Opacity = 100; LanguageIndex = 0; SoundIndex = 0; DoneVisibleSec = '180'; MaxSessions = '3'; Balance = $true; SourceIndex = 0; BalanceApiKey = ''; TopMost = $true }) -PluginInstalled $false
Assert-Equal $convManualNo.Effects.RemoveBridge $false 'Manual without bridge: RemoveBridge false'

$convFallback = ConvertFrom-SettingsDialogResult -Values ([pscustomobject]@{ LaunchMode = 'plugin'; ThemeIndex = 0; AccentBar = $true; Opacity = 100; LanguageIndex = 0; SoundIndex = 0; DoneVisibleSec = '180'; MaxSessions = '3'; Balance = $true; SourceIndex = 0; BalanceApiKey = ''; TopMost = $true }) -PluginInstalled $false
Assert-Equal $convFallback.Config.launchMode 'manual' 'Plugin without bridge: fallback manual'
Assert-Equal $convFallback.Effects.ModeFallback $true 'Plugin without bridge: ModeFallback flag'
Assert-Equal $convFallback.Effects.RequestedMode 'plugin' 'Plugin without bridge: requested mode kept'
Assert-Equal $convFallback.Effects.RemoveBridge $false 'Plugin without bridge: RemoveBridge false'

$convBad = ConvertFrom-SettingsDialogResult -Values ([pscustomobject]@{ LaunchMode = 'weird'; ThemeIndex = 9; AccentBar = $true; Opacity = 'abc'; LanguageIndex = 99; SoundIndex = -1; DoneVisibleSec = '180'; MaxSessions = '3'; Balance = $true; SourceIndex = 'x'; BalanceApiKey = ''; TopMost = $true }) -PluginInstalled $true
Assert-Equal $convBad.Config.launchMode 'manual' 'Bad result: launchMode falls back to manual'
Assert-Equal $convBad.Config.theme 'system' 'Bad result: theme index out of range -> system'
Assert-Equal $convBad.Config.opacity 100 'Bad result: non-numeric opacity -> 100'
Assert-Equal $convBad.Config.language 'auto' 'Bad result: language index out of range -> auto'
Assert-Equal $convBad.Config.soundMode 'builtin' 'Bad result: sound index out of range -> builtin'
Assert-Equal $convBad.Config.balanceSource 'account' 'Bad result: source index out of range -> account'
# Result -> config: прозрачность 10..100 (10 и 10–49 сохраняются, ниже 10 -> 10, выше 100 -> 100, мусор -> 100).
foreach ($opCase in @(@('10', 10), @('9', 10), @('49', 49), @('100', 100), @('101', 100), @('500', 100), @('-5', 10), @('abc', 100))) {
    $valsOp = [pscustomobject]@{ LaunchMode = 'manual'; ThemeIndex = 0; AccentBar = $true; Opacity = $opCase[0]; LanguageIndex = 0; SoundIndex = 0; DoneVisibleSec = '180'; MaxSessions = '3'; Balance = $true; SourceIndex = 0; BalanceApiKey = ''; TopMost = $true }
    $convOp = ConvertFrom-SettingsDialogResult -Values $valsOp -PluginInstalled $true
    Assert-Equal $convOp.Config.opacity $opCase[1] ('Result: opacity ' + $opCase[0] + ' -> ' + $opCase[1])
}

$allowedConfigKeys = @('launchMode','autostart','exitWhenDshClosedMin','topMost','theme','sound','soundMode','doneVisibleSec','maxSessions','opacity','accentBar','balance','balanceSource','balanceApiKey','language')
Assert-Equal @($conv.Config.Keys).Count 15 'Result config writes exactly 15 keys'
$extraKeys = @($conv.Config.Keys | Where-Object { $allowedConfigKeys -notcontains $_ })
Assert-Equal $extraKeys.Count 0 'Result config has no unexpected keys'

Section 'Config: 20 keys preserved by controller-style merge'
$defaultKeys = @('port','sound','soundMode','theme','opacity','accentBar','autostart','launchMode','exitWhenDshClosedMin','x','y','balance','balanceSource','balanceApiKey','balanceIntervalSec','pinnedSessionId','topMost','doneVisibleSec','maxSessions','language')
Assert-Equal $defaultKeys.Count 20 'defaults contract still has 20 keys'
$saved = [ordered]@{}
foreach ($k in $defaultKeys) { $saved[$k] = $null }
$saved['port'] = 45871; $saved['sound'] = $true; $saved['soundMode'] = 'builtin'; $saved['theme'] = 'system'; $saved['opacity'] = 100
$saved['accentBar'] = $true; $saved['autostart'] = $false; $saved['launchMode'] = 'plugin'; $saved['exitWhenDshClosedMin'] = 5
$saved['x'] = 123; $saved['y'] = 456; $saved['balance'] = $true; $saved['balanceSource'] = 'apikey'; $saved['balanceApiKey'] = 'sk-old'
$saved['balanceIntervalSec'] = 300; $saved['pinnedSessionId'] = 'sess-1'; $saved['topMost'] = $true; $saved['doneVisibleSec'] = 180
$saved['maxSessions'] = 3; $saved['language'] = 'auto'
foreach ($k in $conv.Config.Keys) { $saved[$k] = $conv.Config[$k] }
Assert-Equal @($saved.Keys).Count 20 'merged config still has 20 keys'
Assert-Equal $saved['port'] 45871 'merge preserves port'
Assert-Equal $saved['balanceIntervalSec'] 300 'merge preserves balanceIntervalSec'
Assert-Equal $saved['pinnedSessionId'] 'sess-1' 'merge preserves pinnedSessionId'
Assert-Equal $saved['x'] 123 'merge preserves x'
Assert-Equal $saved['y'] 456 'merge preserves y'
Assert-Equal $saved['launchMode'] 'plugin' 'merge writes launchMode'
Assert-Equal $saved['theme'] 'dark' 'merge writes theme'
Assert-Equal $saved['doneVisibleSec'] 45 'merge writes doneVisibleSec'
Assert-Equal $saved['maxSessions'] 2 'merge writes maxSessions'
Assert-Equal $saved['balanceApiKey'] 'sk-abc' 'merge writes api key'
Assert-Equal $saved['language'] 'ru' 'merge writes language'

# ================================================================== 2. СКАНЕР ИСХОДНИКОВ

Section 'Source scan: no WPF / custom paint / FlatStyle / palette'
$code = Get-CodeOnly $dialogPath
Assert-True ($code.Length -gt 1000) 'scanner sees module code'
foreach ($needle in @('PresentationFramework','PresentationCore','WindowsBase','XamlReader','DshDialogWpf','DwmSetWindowAttribute','SetDarkTitleBar','Add_Paint','OnPaint','DrawString','DrawLine','DrawRectangle','FillRectangle','FillPath','DrawPath','SmoothingMode','FlatStyle','FlatAppearance','LinkColor','ActiveLinkColor','VisitedLinkColor','TextRenderingHint','ConvertTo-DshDialogPalette','Get-DshAccentRoles','ConvertFrom-DshHexColor','Get-DshAccentHex','Get-DialogThemeName','AccentHex','AccentControl','OnAccent','RoundedPath','SolidBrush','new-Object System.Drawing.Pen','New-Object System.Drawing.Pen')) {
    Assert-True ($code.IndexOf($needle) -lt 0) ('module code has no: ' + $needle)
}
Assert-True ($code -notmatch 'System\.Windows\.(?!Forms\.|System\.)') 'module code has no WPF System.Windows.* namespaces'
Assert-True ($code -notmatch '(?m)\.\s*BackColor\s*=') 'module never assigns BackColor'
Assert-True ($code -notmatch '(?m)\.\s*ForeColor\s*=') 'module never assigns ForeColor'
Assert-True ($code -notmatch '(?m)\.\s*FlatStyle\s*=') 'module never sets FlatStyle'
Assert-True ($code -notmatch '(?m)\.\s*LinkColor\s*=') 'module never sets LinkColor'
Assert-True ($code -notmatch '(?m)\.\s*ActiveLinkColor\s*=') 'module never sets ActiveLinkColor'
Assert-True ($code -notmatch '(?m)\.\s*VisitedLinkColor\s*=') 'module never sets VisitedLinkColor'
$fontCreates = @([regex]::Matches($code, 'New-Object System\.Drawing\.Font\('))
Assert-Equal $fontCreates.Count 1 'module creates exactly one Font (bold About title from system family)'
$fontLine = @($code -split "`n" | Where-Object { $_ -match 'New-Object System\.Drawing\.Font\(' }) -join ' '
Assert-True ($fontLine -match '\$baseFont\.FontFamily') 'the only custom Font uses the system font family'
Assert-True ($fontLine -match 'Bold') 'the only custom Font is a bold style of the system font'
Assert-True ($code -notmatch 'System\.FontFamily\s*\(') 'no explicit FontFamily creation'
Assert-True ($code -match 'SystemFonts\]::MessageBoxFont') 'form font comes from SystemFonts.MessageBoxFont'
Assert-True ($code -match 'UseCompatibleTextRendering\s*=\s*\$false') 'module sets UseCompatibleTextRendering=$false'
Assert-True ($code -match 'FixedDialog') 'forms use FormBorderStyle.FixedDialog'
Assert-True ($code -notmatch 'FormBorderStyle\]::None') 'module does not use borderless forms'
Assert-True ($code -notmatch 'FormBorderStyle\]::Sizable') 'module does not use sizable forms'
foreach ($needle in @('Save-Config','Start-Process','Restart-Widget','Set-Autostart','Invoke-EngineJson','configPath','script:config','Remove-Item','pending-plugin')) {
    Assert-True ($code.IndexOf($needle) -lt 0) ('presenter code has no side effect / config access: ' + $needle)
}
Assert-True ($code -notmatch 'DshCardForm') 'module does not touch the card form'
Assert-True ($code -notmatch 'NotifyIcon') 'module does not touch the tray'

$uiCode = Get-CodeOnly $uiPath
Assert-True ($uiCode.IndexOf('-AssemblyName Presentation') -lt 0) 'widget-ui does not load WPF assemblies'
Assert-True ($uiCode.IndexOf('XamlReader') -lt 0) 'widget-ui has no XAML loader'
Assert-True ($uiCode.IndexOf('DshDialogWpf') -lt 0) 'widget-ui has no WPF initializer'
Assert-True ($uiCode.IndexOf('FlatStyle') -lt 0) 'widget-ui has no FlatStyle manual controls'
Assert-True ($uiCode.IndexOf('Update-SettingsKeyVisibility') -lt 0) 'old manual key-visibility helper removed'
Assert-True ($uiCode.IndexOf('Get-IconFrameBitmap') -lt 0) 'old dialog icon helper removed from widget-ui'
Assert-True ($uiCode.IndexOf("widget-dialogs.ps1") -ge 0) 'widget-ui loads widget-dialogs.ps1'
Assert-True ($uiCode.IndexOf('Show-DshSettingsDialog') -ge 0 -and $uiCode.IndexOf('Show-DshAboutDialog') -ge 0) 'controller calls native presenters'
$txtrIdx = $uiCode.IndexOf('SetCompatibleTextRenderingDefault($false)')
$firstFormIdx = $uiCode.IndexOf('New-Object DshCardForm')
$firstWinFormsCtlIdx = $uiCode.IndexOf('New-Object System.Windows.Forms.')
Assert-True ($txtrIdx -ge 0) 'widget-ui sets global GDI text policy'
Assert-True ($txtrIdx -lt $firstFormIdx) 'global text policy is set before the card form is created'
if ($firstWinFormsCtlIdx -ge 0) { Assert-True ($txtrIdx -lt $firstWinFormsCtlIdx) 'global text policy is set before first WinForms control' }
Assert-True ($uiCode -match 'Save-ConfigChecked') 'controller uses checked config save'

Section 'Locale parity and keys'
$locRu = Read-TestLocale 'ru'; $locEn = Read-TestLocale 'en'; $locZh = Read-TestLocale 'zh-CN'
Assert-Equal @($locRu.Keys).Count @($locEn.Keys).Count 'ru/en key counts match'
Assert-Equal @($locRu.Keys).Count @($locZh.Keys).Count 'ru/zh key counts match'
$missEn = @($locRu.Keys | Where-Object { -not $locEn.ContainsKey($_) })
$missZh = @($locRu.Keys | Where-Object { -not $locZh.ContainsKey($_) })
$extraEn = @($locEn.Keys | Where-Object { -not $locRu.ContainsKey($_) })
$extraZh = @($locZh.Keys | Where-Object { -not $locRu.ContainsKey($_) })
Assert-Equal $missEn.Count 0 'every ru key exists in en'
Assert-Equal $missZh.Count 0 'every ru key exists in zh-CN'
Assert-Equal $extraEn.Count 0 'every en key exists in ru'
Assert-Equal $extraZh.Count 0 'every zh-CN key exists in ru'
# Сырые ключи JSON (с учётом регистра): карта-хеш PS регистронезависима и могла бы скрыть коллизию.
# ConvertFrom-Json в PS 5.1 падает на ключах, отличающихся только регистром, поэтому проверяем и это.
$rawLocaleKeys = @{}
foreach ($f in @('ru','en','zh-CN')) {
    $rawObj = Get-Content -LiteralPath (Join-Path $RepoRoot ('locale\' + $f + '.json')) -Raw -Encoding UTF8 | ConvertFrom-Json
    $rawLocaleKeys[$f] = @($rawObj.PSObject.Properties | ForEach-Object { [string]$_.Name })
    $rawDups = @($rawLocaleKeys[$f] | Group-Object { $_.ToLowerInvariant() } | Where-Object Count -gt 1)
    Assert-Equal $rawDups.Count 0 ($f + ': raw JSON has no keys differing only by case (PS 5.1 ConvertFrom-Json)')
    Assert-Equal $rawLocaleKeys[$f].Count $locRu.Keys.Count ($f + ': raw JSON key count equals loaded map count')
}
$newKeys = @('Запуск и окно','Карточка','Показать ключ','Скрыть ключ','Введите целое число от {0} до {1}.','Не удалось сохранить настройки. Проверьте доступ к файлу config.json.','Не удалось открыть ссылку.','Не удалось открыть папку виджета.')
foreach ($k in $newKeys) {
    Assert-True ($locRu.ContainsKey($k) -and $locEn.ContainsKey($k) -and $locZh.ContainsKey($k)) ('native key present in all locales: ' + $k)
}
# Новые канонические заголовки (обычный регистр) — точные значения по языкам.
$headingExpect = [ordered]@{
    'Оформление'       = @{ 'ru' = 'Оформление';      'en' = 'Appearance';       'zh-CN' = '外观' }
    'Уведомления'      = @{ 'ru' = 'Уведомления';     'en' = 'Notifications';    'zh-CN' = '通知' }
    'Баланс DeepSeek'  = @{ 'ru' = 'Баланс DeepSeek'; 'en' = 'DeepSeek balance'; 'zh-CN' = 'DeepSeek 余额' }
    'Язык'             = @{ 'ru' = 'Язык';            'en' = 'Language';         'zh-CN' = '语言' }
}
foreach ($k in $headingExpect.Keys) {
    Assert-True ($rawLocaleKeys['ru'] -ccontains $k -and $rawLocaleKeys['en'] -ccontains $k -and $rawLocaleKeys['zh-CN'] -ccontains $k) ('canonical heading key present in all locales: ' + $k)
    Assert-Equal $locRu[$k] $headingExpect[$k]['ru'] ('locale ru: ' + $k)
    Assert-Equal $locEn[$k] $headingExpect[$k]['en'] ('locale en: ' + $k)
    Assert-Equal $locZh[$k] $headingExpect[$k]['zh-CN'] ('locale zh-CN: ' + $k)
}
# Уточнение дизайн-контракта (согласовано с Lead): три мёртвых legacy-ключа, отличавшихся от
# новых только регистром, удалены из всех locale — иначе PS 5.1 не парсит файл целиком.
foreach ($gone in @('ОФОРМЛЕНИЕ','УВЕДОМЛЕНИЯ','БАЛАНС DEEPSEEK')) {
    Assert-True ($rawLocaleKeys['ru'] -cnotcontains $gone -and $rawLocaleKeys['en'] -cnotcontains $gone -and $rawLocaleKeys['zh-CN'] -cnotcontains $gone) ('case-colliding legacy key removed from all locales: ' + $gone)
}
# Legacy-ключи, не конфликтующие по регистру, сохранены (parity не сломана).
foreach ($kept in @('Оформление и язык','ОКНО','ВИДЖЕТ','ЗАПУСК','Запуск и окно','Карточка')) {
    Assert-True ($rawLocaleKeys['ru'] -ccontains $kept -and $rawLocaleKeys['en'] -ccontains $kept -and $rawLocaleKeys['zh-CN'] -ccontains $kept) ('kept legacy key still present in all locales: ' + $kept)
}
# Новые заголовки — обычный регистр, не ALL CAPS (ru/en); в EN без WinForms-mnemonic '&'.
foreach ($k in @('Оформление','Уведомления','Баланс DeepSeek')) {
    Assert-True ($locRu[$k] -cne $locRu[$k].ToUpperInvariant()) ('ru heading is not ALL CAPS: ' + $k)
    Assert-True ($locEn[$k] -cne $locEn[$k].ToUpperInvariant()) ('en heading is not ALL CAPS: ' + $k)
}
foreach ($k in @('Запуск и окно','Оформление','Язык','Уведомления','Карточка','Баланс DeepSeek')) {
    Assert-True ($locEn[$k] -notmatch '&') ('en group caption has no WinForms mnemonic ampersand: ' + $k)
}
Assert-Equal $locEn['Баланс DeepSeek'] 'DeepSeek balance' 'en balance heading is sentence case exactly'
Assert-Equal $locEn['Уведомления'] 'Notifications' 'en notifications heading is title case exactly'
# Ключи стартового placeholder (нейтральный локализованный статус загрузки, не тревога).
$startupKeyExpect = [ordered]@{
    'Подключаюсь…'        = @{ 'ru' = 'Подключаюсь…'; 'en' = 'Connecting…'; 'zh-CN' = '正在连接…' }
    'Загружаю состояние…' = @{ 'ru' = 'Загружаю состояние…'; 'en' = 'Loading status…'; 'zh-CN' = '正在加载状态…' }
}
foreach ($k in $startupKeyExpect.Keys) {
    Assert-True ($rawLocaleKeys['ru'] -ccontains $k -and $rawLocaleKeys['en'] -ccontains $k -and $rawLocaleKeys['zh-CN'] -ccontains $k) ('startup placeholder key present in all locales: ' + $k)
    Assert-True (-not [string]::IsNullOrWhiteSpace($locRu[$k]) -and -not [string]::IsNullOrWhiteSpace($locEn[$k]) -and -not [string]::IsNullOrWhiteSpace($locZh[$k])) ('startup placeholder key is non-empty in all locales: ' + $k)
    Assert-Equal $locRu[$k] $startupKeyExpect[$k]['ru'] ('locale ru startup: ' + $k)
    Assert-Equal $locEn[$k] $startupKeyExpect[$k]['en'] ('locale en startup: ' + $k)
    Assert-Equal $locZh[$k] $startupKeyExpect[$k]['zh-CN'] ('locale zh-CN startup: ' + $k)
    Assert-True ($locRu[$k] -cne $locRu[$k].ToUpperInvariant()) ('ru startup text is not ALL CAPS: ' + $k)
    Assert-True ($locEn[$k] -cne $locEn[$k].ToUpperInvariant()) ('en startup text is not ALL CAPS: ' + $k)
}

Section 'Packaging whitelists and CI'
$releaseText = [System.IO.File]::ReadAllText((Join-Path $RepoRoot 'release.ps1'), [System.Text.Encoding]::UTF8)
$buildText = [System.IO.File]::ReadAllText((Join-Path $RepoRoot 'build-installer.ps1'), [System.Text.Encoding]::UTF8)
$issText = [System.IO.File]::ReadAllText((Join-Path $RepoRoot 'installer.iss'), [System.Text.Encoding]::UTF8)
$pkgTestText = [System.IO.File]::ReadAllText((Join-Path $RepoRoot 'tools\test-package.ps1'), [System.Text.Encoding]::UTF8)
$ciText = [System.IO.File]::ReadAllText((Join-Path $RepoRoot '.github\workflows\ci.yml'), [System.Text.Encoding]::UTF8)
$releaseYml = [System.IO.File]::ReadAllText((Join-Path $RepoRoot '.github\workflows\release.yml'), [System.Text.Encoding]::UTF8)
Assert-True ($releaseText -match "'widget-dialogs\.ps1'") 'release.ps1 whitelist includes widget-dialogs.ps1'
Assert-True ($buildText -match "'widget-dialogs\.ps1'") 'build-installer.ps1 required list includes widget-dialogs.ps1'
Assert-True ($issText -match 'Source: "widget-dialogs\.ps1"') 'installer.iss installs widget-dialogs.ps1'
Assert-True ($pkgTestText -match "'widget-dialogs\.ps1'") 'tools/test-package.ps1 requires widget-dialogs.ps1'
Assert-True ($ciText -match 'tools\\test-dialog-ui\.ps1') 'ci.yml runs tools/test-dialog-ui.ps1'
$ciDialogLine = @($ciText -split "`r?`n" | Where-Object { $_ -match 'test-dialog-ui\.ps1' }) -join ' '
Assert-True ($ciDialogLine -match '-STA') 'ci.yml runs the dialog test in STA'
Assert-True ($releaseYml -match 'release\.ps1') 'release.yml builds through release.ps1 whitelist'
Assert-True (-not ($releaseText -match 'test-dialog-ui')) 'test script itself is not shipped in the package whitelist'
foreach ($rel in @('widget-dialogs.ps1','widget-ui.ps1','tools\test-dialog-ui.ps1','release.ps1','build-installer.ps1','tools\test-package.ps1')) {
    $bytes = [System.IO.File]::ReadAllBytes((Join-Path $RepoRoot $rel))
    $bom = ($bytes.Length -ge 3 -and $bytes[0] -eq 0xEF -and $bytes[1] -eq 0xBB -and $bytes[2] -eq 0xBF)
    Assert-True $bom ($rel + ': UTF-8 BOM')
    $tokens = $null; $errors = $null
    [void][System.Management.Automation.Language.Parser]::ParseFile((Join-Path $RepoRoot $rel), [ref]$tokens, [ref]$errors)
    Assert-Equal @($errors).Count 0 ($rel + ': PowerShell parser errors')
}

# ================================================================== 3. ФОРМА НАСТРОЕК (WINFORMS, OFFSCREEN)

Section 'Settings form: construction (headless, not shown)'
$cfgMain = Get-WidgetConfig @{ launchMode = 'plugin'; topMost = $true; theme = 'dark'; accentBar = $false; opacity = 85; language = 'auto'; soundMode = 'system'; doneVisibleSec = 60; maxSessions = 2; balance = $false; balanceSource = 'apikey'; balanceApiKey = 'sk-test-secret' }
$stringsRu = Get-TestSettingsStrings -Lang 'ru' -PluginInstalled $true
$modelMain = ConvertTo-SettingsDialogModel -Config $cfgMain -PluginInstalled $true
$form = New-DshSettingsDialog -Model $modelMain -Strings $stringsRu -Language 'ru' -IconPath $iconPath
$st = $form.Tag
Assert-True ($form -is [System.Windows.Forms.Form]) 'settings builder returns a Form'
Assert-Equal $form.Text $stringsRu.Title 'settings title localized (ru)'
Assert-Equal $form.FormBorderStyle ([System.Windows.Forms.FormBorderStyle]::FixedDialog) 'settings uses FixedDialog system frame'
Assert-Equal $form.MaximizeBox $false 'settings MaximizeBox false'
Assert-Equal $form.MinimizeBox $false 'settings MinimizeBox false'
Assert-Equal $form.ShowInTaskbar $false 'settings ShowInTaskbar false'
Assert-Equal $form.StartPosition ([System.Windows.Forms.FormStartPosition]::CenterScreen) 'settings StartPosition CenterScreen'
Assert-Equal $form.AutoScaleMode ([System.Windows.Forms.AutoScaleMode]::Dpi) 'settings AutoScaleMode Dpi (not None)'
Assert-Equal $form.AutoScaleDimensions.Width 96 'settings design DPI width 96'
Assert-Equal $form.AutoScaleDimensions.Height 96 'settings design DPI height 96'
Assert-True ($null -ne $form.Icon) 'settings has system title-bar icon'
Assert-True ($form.AcceptButton -is [System.Windows.Forms.Button]) 'AcceptButton is a standard Button'
Assert-True ($form.CancelButton -is [System.Windows.Forms.Button]) 'CancelButton is a standard Button'
Assert-Equal $form.AcceptButton $st.BtnSave 'AcceptButton is Save'
Assert-Equal $form.CancelButton $st.BtnCancel 'CancelButton is Cancel'
Assert-Equal $form.BackColor $ctlBack 'form uses system Control background'
Assert-Equal $form.ForeColor $ctlText 'form uses system ControlText foreground'
Assert-Equal $form.Font.Name $baseFont.Name 'form font family is the system font'
Assert-Equal ([single]$form.Font.SizeInPoints) ([single]$baseFont.SizeInPoints) 'form font size is the system size'
Assert-Equal $form.Font.Style ([System.Drawing.FontStyle]::Regular) 'form font style is regular'

$all = @(Get-AllControls $form)
$byType = @{}
foreach ($c in $all) { $n = $c.GetType().Name; if (-not $byType.ContainsKey($n)) { $byType[$n] = 0 }; $byType[$n]++ }
foreach ($t in @('GroupBox','Label','RadioButton','CheckBox','ComboBox','NumericUpDown','TrackBar','TextBox','Button','LinkLabel','Panel')) {
    Assert-True ($byType.ContainsKey($t) -and $byType[$t] -gt 0) ('settings form contains standard control: ' + $t)
}
Assert-Equal $byType['GroupBox'] 6 'settings has 6 GroupBox sections (launch, look, language, notifications, card, balance)'
Assert-Equal $byType['RadioButton'] 3 'settings has 3 RadioButtons (launch mode)'
Assert-Equal $byType['CheckBox'] 3 'settings has 3 CheckBoxes (topmost, accent, balance)'
Assert-Equal $byType['ComboBox'] 4 'settings has 4 ComboBoxes (theme, language, sound, balance source)'
Assert-Equal $byType['NumericUpDown'] 2 'settings has 2 NumericUpDowns (done seconds, sessions)'
Assert-Equal $byType['TrackBar'] 1 'settings has 1 TrackBar (opacity)'
Assert-Equal $byType['TextBox'] 1 'settings has 1 TextBox (api key)'
Assert-Equal $byType['Button'] 5 'settings has 5 Buttons (reset pos, eye, defaults, cancel, save)'
Assert-Equal $byType['LinkLabel'] 1 'settings has 1 LinkLabel (where to get key)'
Assert-Equal $byType['Panel'] 1 'settings has 1 separator Panel'
Assert-True ($byType['Label'] -ge 12) 'settings has labels for all captions/hints'

# ---- заголовки и геометрия 6 групп (дизайн-контракт: 96 DPI, координаты относительно формы)
$expectedTitlesRu = @('Запуск и окно','Оформление','Язык','Уведомления','Карточка','Баланс DeepSeek')
$actualTitlesRu = @($all | Where-Object { $_.GetType().Name -eq 'GroupBox' } | ForEach-Object { $_.Text })
Assert-Equal $actualTitlesRu.Count 6 'RU: exactly six GroupBox captions'
Assert-Equal (($actualTitlesRu | Sort-Object) -join ' | ') (($expectedTitlesRu | Sort-Object) -join ' | ') 'RU: six GroupBox captions match the agreed design (title case, no ALL CAPS legacy)'
$groupSpecs = @(
    @{ Name = 'Launch';        Ctrl = $st.GrpLaunch;        Bounds = '10,8,296,196';  Title = 'Запуск и окно' },
    @{ Name = 'Look';          Ctrl = $st.GrpLook;          Bounds = '10,210,296,161'; Title = 'Оформление' },
    @{ Name = 'Language';      Ctrl = $st.GrpLanguage;      Bounds = '10,377,296,74'; Title = 'Язык' },
    @{ Name = 'Notifications'; Ctrl = $st.GrpNotifications; Bounds = '312,8,282,146'; Title = 'Уведомления' },
    @{ Name = 'Card';          Ctrl = $st.GrpCard;          Bounds = '312,160,282,62'; Title = 'Карточка' },
    @{ Name = 'Balance';       Ctrl = $st.GrpBalance;       Bounds = '312,228,282,186'; Title = 'Баланс DeepSeek' }
)
$formClientRect = New-Object System.Drawing.Rectangle(0, 0, $form.ClientSize.Width, $form.ClientSize.Height)
foreach ($gs in $groupSpecs) {
    $g = $gs.Ctrl
    Assert-True ($null -ne $g -and $g -is [System.Windows.Forms.GroupBox]) ('group exists: ' + $gs.Name)
    Assert-Equal ('{0},{1},{2},{3}' -f $g.Left, $g.Top, $g.Width, $g.Height) $gs.Bounds ('group bounds (x,y,w,h): ' + $gs.Name)
    Assert-Equal $g.Text $gs.Title ('group title: ' + $gs.Name)
    Assert-Equal $g.Parent $form ('group is top-level on form: ' + $gs.Name)
    Assert-Equal $g.FlatStyle ([System.Windows.Forms.FlatStyle]::Standard) ('group uses standard FlatStyle: ' + $gs.Name)
    Assert-Equal $g.BackColor $ctlBack ('group uses system background: ' + $gs.Name)
    Assert-True ($formClientRect.Contains($g.Bounds)) ('group inside client area: ' + $gs.Name)
    # все дочерние контролы группы лежат внутри её рамки
    $innerRect = New-Object System.Drawing.Rectangle(0, 0, $g.Width, $g.Height)
    foreach ($ch in $g.Controls) {
        Assert-True ($innerRect.Contains($ch.Bounds)) ('child inside its GroupBox (' + $gs.Name + '): ' + $ch.GetType().Name + ' "' + $ch.Text + '" ' + $ch.Bounds)
    }
}
# зазоры 6px, как у остальных групп
Assert-Equal ($st.GrpLook.Top - $st.GrpLaunch.Bottom) 6 'left gap Launch->Look is 6px'
Assert-Equal ($st.GrpLanguage.Top - $st.GrpLook.Bottom) 6 'left gap Look->Language is 6px'
Assert-Equal ($st.GrpCard.Top - $st.GrpNotifications.Bottom) 6 'right gap Notifications->Card is 6px'
Assert-Equal ($st.GrpBalance.Top - $st.GrpCard.Bottom) 6 'right gap Card->Balance is 6px'
Assert-Equal $st.GrpLaunch.Right 306 'left groups keep width 296 at x=10'
Assert-Equal $st.GrpLanguage.Right 306 'language group keeps width 296 at x=10'
Assert-Equal $st.GrpBalance.Right 594 'right groups keep width 282 at x=312'
# группы не пересекаются между собой
$groups6 = @($groupSpecs | ForEach-Object { $_.Ctrl })
$groupOverlaps = @()
for ($gi = 0; $gi -lt $groups6.Count; $gi++) {
    for ($gj = $gi + 1; $gj -lt $groups6.Count; $gj++) {
        if ($groups6[$gi].Bounds.IntersectsWith($groups6[$gj].Bounds)) { $groupOverlaps += ($groupSpecs[$gi].Name + '~' + $groupSpecs[$gj].Name) }
    }
}
Assert-Equal $groupOverlaps.Count 0 ('no overlapping GroupBoxes: ' + ($groupOverlaps -join ','))

# ---- «Оформление»: без языка; под TrackBar ровно 8px нижнего отступа
$lookChildren = @($st.GrpLook.Controls)
Assert-True (-not ($lookChildren -contains $st.CbLanguage)) 'language ComboBox is not inside the Appearance group'
Assert-True (-not ($lookChildren -contains $st.LblLanguageHint)) 'language hint is not inside the Appearance group'
$lookCombos = @($lookChildren | Where-Object { $_.GetType().Name -eq 'ComboBox' })
Assert-Equal $lookCombos.Count 1 'Appearance group has exactly one ComboBox (theme)'
Assert-Equal $lookCombos[0] $st.CbTheme 'Appearance group ComboBox is the theme selector'
Assert-Equal ('{0},{1},{2},{3}' -f $st.GrpLook.Left, $st.GrpLook.Top, $st.GrpLook.Width, $st.GrpLook.Height) '10,210,296,161' 'Appearance group is 296x161 at 10,210'
Assert-Equal ('{0},{1},{2},{3}' -f $st.LblTheme.Left, $st.LblTheme.Top, $st.LblTheme.Width, $st.LblTheme.Height) '10,22,150,17' 'theme label keeps y=22'
Assert-Equal ('{0},{1},{2}' -f $st.CbTheme.Left, $st.CbTheme.Top, $st.CbTheme.Width) '10,40,150' 'theme combo keeps y=40 w=150'
Assert-Equal ('{0},{1},{2},{3}' -f $st.CbAccent.Left, $st.CbAccent.Top, $st.CbAccent.Width, $st.CbAccent.Height) '10,68,276,32' 'accent checkbox keeps 10,68 276x32'
Assert-Equal ('{0},{1}' -f $st.LblOpacity.Left, $st.LblOpacity.Top) '10,104' 'opacity label keeps y=104'
Assert-Equal ('{0},{1}' -f $st.LblOpacityValue.Left, $st.LblOpacityValue.Top) '216,104' 'opacity value keeps y=104 at right'
Assert-Equal ('{0},{1},{2},{3}' -f $st.TrackOpacity.Left, $st.TrackOpacity.Top, $st.TrackOpacity.Width, $st.TrackOpacity.Height) '10,123,270,30' 'opacity TrackBar keeps 10,123 270x30'
Assert-Equal ($st.GrpLook.Height - ($st.TrackOpacity.Top + $st.TrackOpacity.Height)) 8 'Appearance group has 8px bottom padding under the opacity TrackBar'

# ---- «Язык»: отдельная штатная рамка, только ComboBox + подсказка, без дублирующего Label «Язык»
Assert-Equal $st.CbLanguage.Parent $st.GrpLanguage 'language ComboBox lives in its own GroupBox'
Assert-Equal $st.LblLanguageHint.Parent $st.GrpLanguage 'language hint lives in the Language GroupBox'
Assert-Equal $st.CbLanguage.Left 10 'language ComboBox x=10 inside its group'
Assert-Equal $st.CbLanguage.Top 22 'language ComboBox y=22 inside its group'
Assert-Equal $st.CbLanguage.Width 150 'language ComboBox width 150'
Assert-True ($st.CbLanguage.Height -le 28) 'language ComboBox keeps ordinary native height'
Assert-Equal ('{0},{1},{2},{3}' -f $st.LblLanguageHint.Left, $st.LblLanguageHint.Top, $st.LblLanguageHint.Width, $st.LblLanguageHint.Height) '10,50,276,16' 'language hint at 10,50 276x16 inside its group'
Assert-Equal $st.LblLanguageHint.Text $stringsRu.HintLanguage 'language hint text localized (ru)'
$langChildren = @($st.GrpLanguage.Controls)
Assert-Equal $langChildren.Count 2 'Language group contains exactly two controls'
$langChildTypes = @($langChildren | ForEach-Object { $_.GetType().Name } | Sort-Object)
Assert-Equal ($langChildTypes -join ',') 'ComboBox,Label' 'Language group holds only the ComboBox and the hint Label'
Assert-Equal $st.CbLanguage.AccessibleName 'Язык' 'language ComboBox AccessibleName is the RU GroupBox caption'
Assert-Equal $st.CbLanguage.AccessibleName $stringsRu.GroupLanguage 'AccessibleName equals localized GroupLanguage'
$dupLangLabels = @($all | Where-Object { $_.GetType().Name -eq 'Label' -and $_.Text -eq 'Язык' })
Assert-Equal $dupLangLabels.Count 0 'no extra visible Label with the text "Язык" (the group caption is the only heading)'

# ---- футер: separator y=457, кнопки y=466, без пересечений и выхода за клиентскую область
$separator = @($all | Where-Object { $_.GetType().Name -eq 'Panel' })[0]
Assert-Equal ('{0},{1},{2},{3}' -f $separator.Left, $separator.Top, $separator.Width, $separator.Height) '10,457,584,2' 'footer separator at y=457 (10,457 584x2)'
Assert-Equal $separator.BorderStyle ([System.Windows.Forms.BorderStyle]::Fixed3D) 'separator is a standard Fixed3D Panel'
foreach ($btnFooter in @($st.BtnDefaults, $st.BtnSave, $st.BtnCancel)) {
    Assert-Equal $btnFooter.Top 466 ('footer button y=466: ' + $btnFooter.Text)
    Assert-True ($btnFooter.Bottom -le $form.ClientSize.Height - 10) ('footer button stays 10px above client bottom: ' + $btnFooter.Text)
    Assert-True ($formClientRect.Contains($btnFooter.Bounds)) ('footer button inside client area: ' + $btnFooter.Text)
    Assert-True ($btnFooter.Top -ge $separator.Bottom) ('footer button is below separator: ' + $btnFooter.Text)
}
Assert-Equal ($st.BtnSave.Left + $st.BtnSave.Width) (604 - 10) 'Save button stays right-aligned to client width 604'
Assert-True ($st.BtnCancel.Right -lt $st.BtnSave.Left) 'Cancel button sits left of Save without overlap'
Assert-True ($st.BtnDefaults.Right -lt $st.BtnCancel.Left) 'Defaults button sits left of Cancel without overlap'
Assert-True ($formClientRect.Contains($separator.Bounds)) 'separator inside client area'

$badFonts = @($all | Where-Object { $_.Font.Name -ne $baseFont.Name -or [single]$_.Font.SizeInPoints -ne [single]$baseFont.SizeInPoints -or $_.Font.Style -ne [System.Drawing.FontStyle]::Regular })
Assert-Equal $badFonts.Count 0 'all settings controls use the regular system font'
$defaultLink = New-Object System.Windows.Forms.LinkLabel
$sysLinkColor = $defaultLink.LinkColor; $sysActiveLinkColor = $defaultLink.ActiveLinkColor; $sysVisitedLinkColor = $defaultLink.VisitedLinkColor
$defaultLink.Dispose()

$badUctr = @()
foreach ($c in $all) {
    $prop = $c.GetType().GetProperty('UseCompatibleTextRendering')
    if ($prop -and $prop.CanWrite) {
        if ([bool]$prop.GetValue($c, $null)) { $badUctr += $c.GetType().Name + ':' + $c.Text }
    }
}
Assert-Equal $badUctr.Count 0 'every settings control with UseCompatibleTextRendering has it false'

$customColors = @()
foreach ($c in $all) {
    $tn = $c.GetType().Name
    if ($tn -in @('TextBox','ComboBox','NumericUpDown','UpDownEdit','UpDownButtons')) {
        if ($c.BackColor -ne $winBack -or $c.ForeColor -ne $winText) { $customColors += ($tn + ' colors=' + $c.BackColor + '/' + $c.ForeColor) }
    } elseif ($tn -eq 'TrackBar') {
        if ($c.BackColor -ne $ctlBack -or $c.ForeColor -ne $winText) { $customColors += ($tn + ' colors=' + $c.BackColor + '/' + $c.ForeColor) }
    } else {
        if ($c.BackColor -ne $ctlBack -or $c.ForeColor -ne $ctlText) { $customColors += ($tn + ' colors=' + $c.BackColor + '/' + $c.ForeColor) }
    }
    if ($tn -in @('Button','CheckBox','RadioButton') -and $c.FlatStyle -ne [System.Windows.Forms.FlatStyle]::Standard) { $customColors += ($tn + ' FlatStyle=' + $c.FlatStyle) }
    if ($tn -eq 'LinkLabel') {
        # WinForms defaults (system link palette), not overridden anywhere in the module.
        if ($c.LinkColor.ToArgb() -ne $sysLinkColor.ToArgb() -or $c.ActiveLinkColor.ToArgb() -ne $sysActiveLinkColor.ToArgb() -or $c.VisitedLinkColor.ToArgb() -ne $sysVisitedLinkColor.ToArgb()) { $customColors += 'LinkLabel custom link colors' }
        if ($c.LinkBehavior -ne [System.Windows.Forms.LinkBehavior]::SystemDefault) { $customColors += 'LinkLabel custom LinkBehavior' }
    }
}
Assert-Equal $customColors.Count 0 ('all settings controls keep system colors / standard flat style: ' + ($customColors -join '; '))

Assert-Equal $st.TrackOpacity.TickStyle ([System.Windows.Forms.TickStyle]::None) 'opacity TrackBar has TickStyle None (no ticks/extra line)'
Assert-Equal $st.TrackOpacity.Minimum 10 'opacity TrackBar minimum 10 (new 10..100 range)'
Assert-Equal $st.TrackOpacity.Maximum 100 'opacity TrackBar maximum 100'
Assert-Equal $st.TrackOpacity.SmallChange 1 'opacity TrackBar SmallChange 1'
Assert-Equal $st.TrackOpacity.LargeChange 5 'opacity TrackBar LargeChange 5'
Assert-Equal $st.TrackOpacity.Value 85 'opacity TrackBar initial value from model'
Assert-Equal $st.TrackOpacity.AutoSize $false 'opacity TrackBar has fixed native height'
Assert-True ($st.TrackOpacity.Height -ge 22 -and $st.TrackOpacity.Height -le 36) 'opacity TrackBar compact height'
Assert-Equal $st.NumDone.Minimum 30 'done NumericUpDown minimum 30'
Assert-Equal $st.NumDone.Maximum 3600 'done NumericUpDown maximum 3600'
Assert-Equal $st.NumDone.Value 60 'done NumericUpDown initial value'
Assert-Equal $st.NumSessions.Minimum 1 'sessions NumericUpDown minimum 1'
Assert-Equal $st.NumSessions.Maximum 3 'sessions NumericUpDown maximum 3'
Assert-Equal $st.NumSessions.Value 2 'sessions NumericUpDown initial value'
Assert-True ($st.NumDone.Height -le 28) 'done NumericUpDown has ordinary native height'
Assert-True ($st.NumSessions.Height -le 28) 'sessions NumericUpDown has ordinary native height'
Assert-True ($st.CbTheme.Height -le 28) 'theme ComboBox has ordinary native height'
Assert-True ($st.CbSource.Height -le 28) 'source ComboBox has ordinary native height'
Assert-True ($st.TbKey.Height -le 28) 'api key TextBox has ordinary native height'
Assert-Equal $st.CbTheme.DropDownStyle ([System.Windows.Forms.ComboBoxStyle]::DropDownList) 'theme uses standard DropDownList ComboBox'
Assert-Equal $st.CbSource.DropDownStyle ([System.Windows.Forms.ComboBoxStyle]::DropDownList) 'source uses standard DropDownList ComboBox'
Assert-Equal $st.CbSound.DropDownStyle ([System.Windows.Forms.ComboBoxStyle]::DropDownList) 'sound uses standard DropDownList ComboBox'
Assert-Equal $st.CbLanguage.DropDownStyle ([System.Windows.Forms.ComboBoxStyle]::DropDownList) 'language uses standard DropDownList ComboBox'
Assert-Equal $st.CbTheme.Items.Count 3 'theme ComboBox has 3 items'
Assert-Equal $st.CbTheme.SelectedIndex 2 'theme ComboBox reflects model (dark)'
Assert-Equal $st.CbTheme.Items[0] $stringsRu.ThemeItems[0] 'theme ComboBox first item localized'
Assert-Equal $st.CbSound.SelectedIndex 1 'sound ComboBox reflects model (system)'
Assert-Equal $st.CbSound.Items.Count 3 'sound ComboBox has 3 items'
Assert-Equal $st.CbSource.SelectedIndex 1 'source ComboBox reflects model (apikey)'
Assert-Equal $st.CbLanguage.SelectedIndex 0 'language ComboBox reflects model (auto)'
Assert-Equal $st.CbLanguage.Items.Count 4 'language ComboBox has 4 items'
Assert-Equal $st.TbKey.UseSystemPasswordChar $true 'api key TextBox uses system password mask'
Assert-Equal $st.TbKey.Text 'sk-test-secret' 'api key TextBox holds model value'
Assert-Equal $st.BtnEye.Text $stringsRu.EyeShow 'eye button initially says Show key'
Assert-Equal $st.CbTopMost.Checked $true 'topMost checkbox reflects model'
Assert-Equal $st.CbAccent.Checked $false 'accent checkbox reflects model'
Assert-Equal $st.CbBalance.Checked $false 'balance checkbox reflects model'
Assert-Equal $st.RbPlugin.Checked $true 'plugin radio reflects model'
Assert-Equal $st.RbStartup.Checked $false 'startup radio unchecked'
Assert-Equal $st.RbManual.Checked $false 'manual radio unchecked'
Assert-Equal $st.LblOpacityValue.Text '85 %' 'opacity value label shows formatted percent'
Assert-Equal $st.LblOpacityValue.TextAlign ([System.Drawing.ContentAlignment]::MiddleRight) 'opacity value is right-aligned'
Assert-Equal $st.LblModeHint.Text $stringsRu.HintPlugin 'mode hint initially shows plugin hint'
Assert-Equal $st.LnkKey.Text $stringsRu.LinkKey 'key link text localized'
Assert-Equal $st.LblKey.Text $stringsRu.LblKey 'key label text localized'
Assert-Equal $st.LblKeyHint.Text $stringsRu.HintKey 'key hint text localized'
Assert-Equal $st.LblDone.Text $stringsRu.LblDone 'done label text localized'
Assert-Equal $st.LblSessions.Text $stringsRu.LblSessions 'sessions label text localized'
Assert-Equal $st.BtnDefaults.Text $stringsRu.BtnDefaults 'defaults button text localized'
Assert-Equal $st.BtnCancel.Text $stringsRu.BtnCancel 'cancel button text localized'
Assert-Equal $st.BtnSave.Text $stringsRu.BtnSave 'save button text localized'
Assert-Equal $st.BtnResetPosition.Text $stringsRu.BtnResetPosition 'reset position button text localized'
Assert-Equal $st.BtnEye.FlatStyle ([System.Windows.Forms.FlatStyle]::Standard) 'eye button is a standard Button'
Assert-Equal $st.BtnEye.AutoSize $false 'eye button keeps fixed width for Show/Hide captions'
Assert-True ($st.BtnEye.Width -ge 75) 'eye button wide enough for its caption'
Assert-True ($st.TbKey.Right -lt $st.BtnEye.Left) 'key TextBox and eye button do not overlap'
Assert-True ($st.LblKeyHint.Top -ge $st.TbKey.Bottom) 'key hint sits below the key row'
Assert-True ($st.LnkKey.Top -ge $st.LblKeyHint.Bottom) 'key link sits below the hint'
Assert-True ($st.ErrorProvider -is [System.Windows.Forms.ErrorProvider]) 'state exposes standard ErrorProvider'
Assert-Equal $st.ErrorProvider.BlinkStyle ([System.Windows.Forms.ErrorBlinkStyle]::NeverBlink) 'ErrorProvider blink style NeverBlink'

# точные размеры по дизайн-контракту (96 DPI; WinForms Size включает невидимые поля DWM ~7px)
Assert-Equal ('{0}x{1}' -f $form.ClientSize.Width, $form.ClientSize.Height) '604x501' 'settings ClientSize is 604x501 (footer moved down 11px)'
Assert-Equal ('{0}x{1}' -f $form.Width, $form.Height) '620x540' 'settings outer Form.Size is 620x540 at 96 DPI'
# compact sizes (WinForms Size includes invisible DWM resize margins ~7px per side)
Assert-True ($form.Width -ge 580 -and $form.Width -le 650) ('settings form width compact: ' + $form.Width)
Assert-True ($form.Height -ge 480 -and $form.Height -le 595) ('settings form height compact: ' + $form.Height)
Assert-True ($form.ClientSize.Width -ge 560 -and $form.ClientSize.Width -le 630) ('settings client width compact: ' + $form.ClientSize.Width)
Assert-True ($form.ClientSize.Height -ge 440 -and $form.ClientSize.Height -le 570) ('settings client height compact: ' + $form.ClientSize.Height)
Assert-True ($form.Height -lt 600 -and $form.Width -lt 652) 'settings dialog is smaller than the WPF preview (652x719)'
Assert-True ($form.ClientSize.Height -lt 719) 'settings height well below WPF preview'

Section 'Settings form: state transitions offscreen (no input)'
Move-Offscreen $form
$form.Show()
[System.Windows.Forms.Application]::DoEvents()
Assert-True $form.Visible 'settings form is shown (offscreen for test)'
Assert-Equal $st.LblKey.Visible $true 'key label visible when source is apikey'
Assert-Equal $st.TbKey.Visible $true 'key textbox visible when source is apikey'
Assert-Equal $st.BtnEye.Visible $true 'eye button visible when source is apikey'
Assert-Equal $st.LblKeyHint.Visible $true 'key hint visible when source is apikey'
Assert-Equal $st.LnkKey.Visible $true 'key link visible when source is apikey'
Assert-Equal $st.GrpBalance.Height 186 'balance group shows full key block height for apikey'

# AA render detector on production controls (production UseCompatibleTextRendering=false)
$aaLabel = Get-ControlRenderStats $st.LblModeHint
$aaButton = Get-ControlRenderStats $st.BtnSave
$aaCheck = Get-ControlRenderStats $st.CbTopMost
$aaRadio = Get-ControlRenderStats $st.RbStartup
Write-Output ('aa-pixels: label colors={0} mid={1}; button colors={2} mid={3}; checkbox colors={4} mid={5}; radio colors={6} mid={7}' -f $aaLabel.Colors, $aaLabel.Intermediate, $aaButton.Colors, $aaButton.Intermediate, $aaCheck.Colors, $aaCheck.Intermediate, $aaRadio.Colors, $aaRadio.Intermediate)
Assert-True $aaLabel.HasAA ('Label renders anti-aliased system text (colors > 2, intermediate pixels): ' + $aaLabel.Colors + '/' + $aaLabel.Intermediate)
Assert-True $aaButton.HasAA ('Button renders anti-aliased system text: ' + $aaButton.Colors + '/' + $aaButton.Intermediate)
Assert-True $aaCheck.HasAA ('CheckBox renders anti-aliased system text: ' + $aaCheck.Colors + '/' + $aaCheck.Intermediate)
Assert-True $aaRadio.HasAA ('RadioButton renders anti-aliased system text: ' + $aaRadio.Colors + '/' + $aaRadio.Intermediate)
Assert-Equal $st.LblModeHint.UseCompatibleTextRendering $false 'production Label UCTR=false'
Assert-Equal $st.BtnSave.UseCompatibleTextRendering $false 'production Button UCTR=false'
Assert-Equal $st.CbTopMost.UseCompatibleTextRendering $false 'production CheckBox UCTR=false'
Assert-Equal $st.RbStartup.UseCompatibleTextRendering $false 'production RadioButton UCTR=false'
# detector self-check: a flat two-colour raster must be rejected
$flat = New-Object System.Drawing.Bitmap(60, 24)
$fg = [System.Drawing.Graphics]::FromImage($flat)
try {
    $fg.Clear([System.Drawing.Color]::White)
    $fg.FillRectangle([System.Drawing.Brushes]::Black, 5, 6, 30, 10)
} finally { $fg.Dispose() }
$flatStats = Get-BitmapTextStats $flat
$flat.Dispose()
Assert-Equal $flatStats.Colors 2 'detector self-check: flat raster has exactly 2 colours'
Assert-Equal $flatStats.Intermediate 0 'detector self-check: flat raster has no intermediate pixels'
Assert-Equal $flatStats.HasAA $false 'detector self-check: flat two-colour raster is rejected as non-AA'
# UCTR=true regression detector: a GDI+ text label is reported non-AA in the same way? Compare flags
$uc = New-Object System.Windows.Forms.Label
$uc.Text = $st.LblModeHint.Text; $uc.AutoSize = $true; $uc.UseCompatibleTextRendering = $true; $uc.Font = $form.Font
$form.Controls.Add($uc); $uc.Visible = $false
Assert-True $uc.UseCompatibleTextRendering 'regression control: UCTR=true is visible to the per-control check'
$form.Controls.Remove($uc); $uc.Dispose()

# launch-mode hints follow radio selection
$st.RbStartup.Checked = $true
Assert-Equal $st.LblModeHint.Text $stringsRu.HintStartup 'startup radio -> startup hint'
$st.RbManual.Checked = $true
Assert-Equal $st.LblModeHint.Text $stringsRu.HintManual 'manual radio -> manual hint'
$st.RbPlugin.Checked = $true
Assert-Equal $st.LblModeHint.Text $stringsRu.HintPlugin 'plugin radio -> plugin hint'

# opacity label follows TrackBar (10..100, with space, right-aligned)
$st.TrackOpacity.Value = 100
Assert-Equal $st.LblOpacityValue.Text '100 %' 'opacity 100 -> "100 %"'
$st.TrackOpacity.Value = 50
Assert-Equal $st.LblOpacityValue.Text '50 %' 'opacity 50 -> "50 %"'
$st.TrackOpacity.Value = 10
Assert-Equal $st.LblOpacityValue.Text '10 %' 'opacity 10 -> "10 %"'
Assert-Equal $st.LblOpacityValue.TextAlign ([System.Drawing.ContentAlignment]::MiddleRight) 'opacity value remains right-aligned after changes'
$st.TrackOpacity.Value = 85

# eye: mask <-> plain, value preserved through toggles and source switches
$st.BtnEye.PerformClick()
Assert-Equal $st.TbKey.UseSystemPasswordChar $false 'eye click reveals key (mask off)'
Assert-Equal $st.BtnEye.Text $stringsRu.EyeHide 'eye button says Hide key after reveal'
Assert-Equal $st.TbKey.Text 'sk-test-secret' 'key value unchanged after reveal'
Assert-Equal (& $st.GetValues $st).BalanceApiKey 'sk-test-secret' 'GetValues keeps key after reveal'
$st.BtnEye.PerformClick()
Assert-Equal $st.TbKey.UseSystemPasswordChar $true 'second eye click masks key again'
Assert-Equal $st.BtnEye.Text $stringsRu.EyeShow 'eye button says Show key after masking'
Assert-Equal $st.TbKey.Text 'sk-test-secret' 'key value unchanged after mask'
$st.BtnEye.PerformClick()   # leave revealed to prove source switch does not lose the value
$st.CbSource.SelectedIndex = 0
Assert-Equal $st.TbKey.Visible $false 'source account hides key textbox'
Assert-Equal $st.LblKey.Visible $false 'source account hides key label'
Assert-Equal $st.BtnEye.Visible $false 'source account hides eye button'
Assert-Equal $st.LblKeyHint.Visible $false 'source account hides key hint'
Assert-Equal $st.LnkKey.Visible $false 'source account hides key link'
Assert-Equal $st.GrpBalance.Height 96 'balance group shrinks when key block hidden'
Assert-Equal $st.TbKey.Text 'sk-test-secret' 'key value survives hiding the block'
$st.CbSource.SelectedIndex = 2
Assert-Equal $st.TbKey.Visible $false 'source off hides key block'
Assert-Equal $st.GrpBalance.Height 96 'balance group stays compact for off source'
$st.CbSource.SelectedIndex = 1
Assert-Equal $st.TbKey.Visible $true 'source apikey shows key block again'
Assert-Equal $st.BtnEye.Visible $true 'source apikey shows eye button again'
Assert-Equal $st.GrpBalance.Height 186 'balance group restores full height for apikey'
Assert-Equal $st.TbKey.Text 'sk-test-secret' 'key value survives source round-trip'
Assert-Equal (& $st.GetValues $st).BalanceApiKey 'sk-test-secret' 'GetValues keeps key after source round-trip'

# defaults via button click (no save yet)
$st.CbTopMost.Checked = $false; $st.CbAccent.Checked = $false; $st.CbBalance.Checked = $false
$st.CbTheme.SelectedIndex = 2; $st.CbSound.SelectedIndex = 1; $st.CbLanguage.SelectedIndex = 3; $st.CbSource.SelectedIndex = 1
$st.TrackOpacity.Value = 55; $st.NumDone.Value = 999; $st.NumSessions.Value = 1; $st.TbKey.Text = 'sk-temporary-secret'
$st.RbStartup.Checked = $true
$st.BtnDefaults.PerformClick()
$vDef = & $st.GetValues $st
Assert-Equal $st.CbTopMost.Checked $true 'defaults click: topMost true'
Assert-Equal $st.RbPlugin.Checked $true 'defaults click: plugin radio when bridge installed'
Assert-Equal $st.RbStartup.Checked $false 'defaults click: startup radio off'
Assert-Equal $st.CbTheme.SelectedIndex 0 'defaults click: theme system'
Assert-Equal $st.CbAccent.Checked $true 'defaults click: accentBar true'
Assert-Equal $st.TrackOpacity.Value 100 'defaults click: opacity 100'
Assert-Equal $st.LblOpacityValue.Text '100 %' 'defaults click: opacity label 100 %'
Assert-Equal $st.CbLanguage.SelectedIndex 0 'defaults click: language auto'
Assert-Equal $st.CbSound.SelectedIndex 0 'defaults click: sound builtin'
Assert-Equal $st.NumDone.Value 180 'defaults click: done 180'
Assert-Equal $st.NumSessions.Value 3 'defaults click: sessions 3'
Assert-Equal $st.CbBalance.Checked $true 'defaults click: balance true'
Assert-Equal $st.CbSource.SelectedIndex 0 'defaults click: source account'
Assert-Equal $st.TbKey.Text '' 'defaults click: api key cleared'
Assert-Equal $st.TbKey.UseSystemPasswordChar $true 'defaults click: key masked again'
Assert-Equal $st.BtnEye.Text $stringsRu.EyeShow 'defaults click: eye caption reset'
Assert-Equal $st.TbKey.Visible $false 'defaults click: key block hidden for account'
Assert-Equal $st.GrpBalance.Height 96 'defaults click: balance group compact after reset'
Assert-Equal $st.LblModeHint.Text $stringsRu.HintPlugin 'defaults click: hint updated to plugin'
Assert-Equal $vDef.LaunchMode 'plugin' 'defaults click: GetValues launchMode plugin'
Assert-Equal $vDef.ThemeIndex 0 'defaults click: GetValues theme 0'
Assert-Equal $vDef.AccentBar $true 'defaults click: GetValues accentBar true'
Assert-Equal ([int]$vDef.Opacity) 100 'defaults click: GetValues opacity 100'
Assert-Equal $vDef.LanguageIndex 0 'defaults click: GetValues language 0'
Assert-Equal $vDef.SoundIndex 0 'defaults click: GetValues sound 0'
Assert-Equal $vDef.DoneVisibleSec '180' 'defaults click: GetValues done 180'
Assert-Equal $vDef.MaxSessions '3' 'defaults click: GetValues sessions 3'
Assert-Equal $vDef.Balance $true 'defaults click: GetValues balance true'
Assert-Equal $vDef.SourceIndex 0 'defaults click: GetValues source 0'
Assert-Equal $vDef.BalanceApiKey '' 'defaults click: GetValues key empty'
Assert-Equal $st.Accepted $false 'defaults click does not accept/save'
$dCheck = Get-SettingsDialogDefaults -PluginInstalled $true
foreach ($field in @('LaunchMode','TopMost','ThemeIndex','AccentBar','Opacity','LanguageIndex','SoundIndex','DoneVisibleSec','MaxSessions','Balance','SourceIndex','BalanceApiKey')) {
    Assert-Equal ([string]$vDef.$field) ([string]$dCheck.$field) ('defaults click matches pure defaults: ' + $field)
}

# save success: RequestSave -> callback with values -> Accepted, config mapping
$script:saveSpy = @{ Count = 0; Values = $null; Return = $null }
$onSaveOk = { param($v) $script:saveSpy.Count++; $script:saveSpy.Values = $v; return $script:saveSpy.Return }
$form2 = New-DshSettingsDialog -Model $modelMain -Strings $stringsRu -Language 'ru' -IconPath $iconPath -OnSave $onSaveOk
$st2 = $form2.Tag
Move-Offscreen $form2
$form2.Show()
[System.Windows.Forms.Application]::DoEvents()
$st2.RbStartup.Checked = $true
$st2.CbTopMost.Checked = $false
$st2.CbTheme.SelectedIndex = 1
$st2.CbAccent.Checked = $false
$st2.TrackOpacity.Value = 70
$st2.CbLanguage.SelectedIndex = 2
$st2.CbSound.SelectedIndex = 1
$st2.NumDone.Value = 45
$st2.NumSessions.Value = 2
$st2.CbBalance.Checked = $false
$st2.CbSource.SelectedIndex = 1
$st2.TbKey.Text = '  sk-new  '
$ok = & $st2.RequestSave $st2
Assert-Equal $ok $true 'RequestSave returns true on success'
Assert-Equal $script:saveSpy.Count 1 'OnSave callback called exactly once'
Assert-Equal $st2.Accepted $true 'state.Accepted true after successful save'
Assert-Equal $st2.SaveError $null 'no save error after success'
Assert-Equal $script:saveSpy.Values.LaunchMode 'startup' 'saved values: launchMode startup'
Assert-Equal $script:saveSpy.Values.ThemeIndex 1 'saved values: theme index 1'
Assert-Equal $script:saveSpy.Values.AccentBar $false 'saved values: accentBar false'
Assert-Equal ([int]$script:saveSpy.Values.Opacity) 70 'saved values: opacity 70'
Assert-Equal $script:saveSpy.Values.LanguageIndex 2 'saved values: language index 2'
Assert-Equal $script:saveSpy.Values.SoundIndex 1 'saved values: sound index 1'
Assert-Equal $script:saveSpy.Values.DoneVisibleSec '45' 'saved values: done 45'
Assert-Equal $script:saveSpy.Values.MaxSessions '2' 'saved values: sessions 2'
Assert-Equal $script:saveSpy.Values.Balance $false 'saved values: balance false'
Assert-Equal $script:saveSpy.Values.SourceIndex 1 'saved values: source index 1'
Assert-Equal $script:saveSpy.Values.BalanceApiKey '  sk-new  ' 'saved values: raw key passed to controller (trim happens in ConvertFrom)'
Assert-Equal $script:saveSpy.Values.TopMost $false 'saved values: topMost false'
Assert-Equal $script:saveSpy.Values.PluginInstalled $true 'saved values: pluginInstalled flag'
Assert-Equal $st2.Values.DoneVisibleSec '45' 'state.Values mirrors saved values'
$convSaved = ConvertFrom-SettingsDialogResult -Values $script:saveSpy.Values -PluginInstalled $true
Assert-Equal $convSaved.Config.launchMode 'startup' 'saved values map to startup config'
Assert-Equal $convSaved.Config.autostart $true 'saved values map autostart true'
Assert-Equal $convSaved.Config.exitWhenDshClosedMin 0 'saved values map exit 0'
Assert-Equal $convSaved.Config.theme 'light' 'saved values map theme light'
Assert-Equal $convSaved.Config.soundMode 'system' 'saved values map soundMode system'
Assert-Equal $convSaved.Config.doneVisibleSec 45 'saved values map done 45'
Assert-Equal $convSaved.Config.maxSessions 2 'saved values map sessions 2'
Assert-Equal $convSaved.Config.opacity 70 'saved values map opacity 70'
Assert-Equal $convSaved.Config.language 'ru' 'saved values map language ru'
Assert-Equal $convSaved.Config.balanceApiKey 'sk-new' 'saved values map trimmed api key'
Assert-Equal $convSaved.Effects.RemoveBridge $true 'saved values: startup removes bridge when installed'
Assert-Equal $convSaved.Effects.ResetCustomSoundBroken $true 'saved values: custom sound reset'
Assert-True (-not $form2.Visible) 'form closes after successful save'
$form2.Dispose()

# cancel: no OnSave call, form returns Cancel, accepted stays false; also after defaults
$script:cancelSpy = @{ Count = 0 }
$onCancelSpy = { param($v) $script:cancelSpy.Count++; return $null }
$form3 = New-DshSettingsDialog -Model $modelMain -Strings $stringsRu -Language 'ru' -IconPath $iconPath -OnSave $onCancelSpy
$st3 = $form3.Tag
Move-Offscreen $form3
$form3.Add_Shown({
    $st3.TbKey.Text = 'sk-unsaved'
    $st3.TrackOpacity.Value = 55
    $st3.NumDone.Value = 777
    $st3.BtnDefaults.PerformClick()
    $st3.TbKey.Text = 'sk-unsaved-after-defaults'
    $st3.BtnCancel.PerformClick()
})
$dlgRes = $form3.ShowDialog()
Assert-Equal $dlgRes ([System.Windows.Forms.DialogResult]::Cancel) 'Cancel button closes modal dialog with Cancel'
Assert-Equal $script:cancelSpy.Count 0 'Cancel never calls OnSave'
Assert-Equal $st3.Accepted $false 'Cancel leaves Accepted false'
Assert-Equal $st3.Values $null 'Cancel leaves no saved values'
Assert-True (-not $form3.Visible) 'form hidden after Cancel'
$form3.Dispose()

# validation error path: invalid numeric text -> ErrorProvider, no OnSave, form stays open
$script:valSpy = @{ Count = 0 }
$onValSpy = { param($v) $script:valSpy.Count++; return $null }
$form4 = New-DshSettingsDialog -Model $modelMain -Strings $stringsRu -Language 'ru' -IconPath $iconPath -OnSave $onValSpy
$st4 = $form4.Tag
Move-Offscreen $form4
$form4.Show()
[System.Windows.Forms.Application]::DoEvents()
Set-NumericRawText $st4.NumDone '5'
Set-NumericRawText $st4.NumSessions 'abc'
Assert-Equal $st4.NumDone.Text '5' 'raw pending text is visible to the presenter before validation'
Assert-Equal $st4.NumSessions.Text 'abc' 'raw pending sessions text is visible before validation'
$ok4 = & $st4.RequestSave $st4
Assert-Equal $ok4 $false 'RequestSave rejects invalid numeric text'
Assert-Equal $script:valSpy.Count 0 'OnSave not called when validation fails'
Assert-Equal $st4.Accepted $false 'Accepted false after validation failure'
Assert-True $form4.Visible 'form stays open after validation failure'
$errDone = $st4.ErrorProvider.GetError($st4.NumDone)
$errSess = $st4.ErrorProvider.GetError($st4.NumSessions)
Assert-Equal $errDone ([string]::Format($stringsRu.ErrorRange, 30, 3600)) 'ErrorProvider shows done range error'
Assert-Equal $errSess ([string]::Format($stringsRu.ErrorRange, 1, 3)) 'ErrorProvider shows sessions range error'
Set-NumericRawText $st4.NumDone '120'
Set-NumericRawText $st4.NumSessions '2'
$ok4b = & $st4.RequestSave $st4
Assert-Equal $ok4b $true 'RequestSave succeeds after correcting invalid text'
Assert-Equal $script:valSpy.Count 1 'OnSave called once after correction'
Assert-Equal $st4.Values.DoneVisibleSec '120' 'corrected done value passed to OnSave'
Assert-Equal $st4.Values.MaxSessions '2' 'corrected sessions value passed to OnSave'
$form4.Dispose()

# save callback error: Accepted stays false, SaveError recorded, no values
$script:failSpy = @{ Count = 0 }
$onSaveFail = { param($v) $script:failSpy.Count++; return 'Не удалось сохранить настройки. Проверьте доступ к файлу config.json.' }
$form5 = New-DshSettingsDialog -Model $modelMain -Strings $stringsRu -Language 'ru' -IconPath $iconPath -OnSave $onSaveFail
$st5 = $form5.Tag
$ok5 = & $st5.RequestSave $st5
Assert-Equal $ok5 $false 'RequestSave returns false when controller reports save failure'
Assert-Equal $script:failSpy.Count 1 'OnSave called on failure path'
Assert-Equal $st5.Accepted $false 'Accepted false after save failure'
Assert-Equal $st5.SaveError 'Не удалось сохранить настройки. Проверьте доступ к файлу config.json.' 'SaveError holds localized message'
Assert-Equal $st5.LastError $st5.SaveError 'LastError recorded for hidden-form path (no modal MessageBox)'
Assert-Equal $st5.Values $null 'no saved values after save failure'
$form5.Dispose()

# no plugin installed: plugin radio hidden, manual/startup shift up, defaults choose manual
$stringsRuNo = Get-TestSettingsStrings -Lang 'ru' -PluginInstalled $false
$modelNo = ConvertTo-SettingsDialogModel -Config (Get-WidgetConfig @{ balanceSource = 'apikey'; balanceApiKey = 'sk-x' }) -PluginInstalled $false
$form6 = New-DshSettingsDialog -Model $modelNo -Strings $stringsRuNo -Language 'ru' -IconPath $iconPath
$st6 = $form6.Tag
Move-Offscreen $form6
$form6.Show(); [System.Windows.Forms.Application]::DoEvents()
Assert-Equal $modelNo.LaunchMode 'manual' 'no plugin: model forces manual'
Assert-Equal $st6.RbPlugin.Visible $false 'no plugin: plugin radio hidden'
Assert-Equal $st6.RbStartup.Top 22 'no plugin: startup radio moved up'
Assert-Equal $st6.RbManual.Top 43 'no plugin: manual radio moved up'
Assert-Equal $st6.RbManual.Checked $true 'no plugin: manual radio selected'
Assert-Equal $st6.LblModeHint.Text $stringsRuNo.HintManual 'no plugin: manual hint includes plugin note'
Assert-True ($st6.LblModeHint.Text.Contains('DSH')) 'no plugin: hint text populated'
$st6.RbStartup.Checked = $true
Assert-Equal $st6.LblModeHint.Text $stringsRuNo.HintStartup 'no plugin: startup hint includes plugin note'
$st6.BtnDefaults.PerformClick()
Assert-Equal $st6.RbManual.Checked $true 'no plugin: defaults choose manual'
Assert-Equal $st6.RbStartup.Checked $false 'no plugin: defaults uncheck startup'
Assert-Equal (& $st6.GetValues $st6).LaunchMode 'manual' 'no plugin: GetValues launchMode manual'
$form6.Dispose()

Section 'Settings form: EN / ZH localization and layout'
foreach ($lang in @('en','zh-CN')) {
    $s = Get-TestSettingsStrings -Lang $lang -PluginInstalled $true
    $cfgL = Get-WidgetConfig @{ launchMode = 'plugin'; balanceSource = 'apikey'; balanceApiKey = 'sk-x'; doneVisibleSec = 120; maxSessions = 2; opacity = 90; soundMode = 'builtin'; language = 'auto' }
    $modL = ConvertTo-SettingsDialogModel -Config $cfgL -PluginInstalled $true
    $fL = New-DshSettingsDialog -Model $modL -Strings $s -Language $lang -IconPath $iconPath
    $stL = $fL.Tag
    Assert-Equal $fL.Text $s.Title ($lang + ': settings title localized')
    Assert-Equal $stL.BtnEye.Text $s.EyeShow ($lang + ': eye button localized')
    Assert-Equal $stL.BtnDefaults.Text $s.BtnDefaults ($lang + ': defaults button localized')
    Assert-Equal $stL.BtnCancel.Text $s.BtnCancel ($lang + ': cancel button localized')
    Assert-Equal $stL.BtnSave.Text $s.BtnSave ($lang + ': save button localized')
    Assert-Equal $stL.LblModeHint.Text $s.HintPlugin ($lang + ': plugin hint localized')
    Assert-Equal $stL.CbTheme.Items[2] $s.ThemeItems[2] ($lang + ': theme item localized')
    Assert-Equal $stL.CbSound.Items[2] $s.SoundItems[2] ($lang + ': sound item localized')
    Assert-Equal $stL.CbSource.Items[0] $s.SourceItems[0] ($lang + ': source item localized')
    $headingExpected = @{
        'en' = @('Startup and window','Appearance','Language','Notifications','Card','DeepSeek balance')
        'zh-CN' = @('启动与窗口','外观','语言','通知','卡片','DeepSeek 余额')
    }
    $groups = @($stL.Form.Controls | Where-Object { $_.GetType().Name -eq 'GroupBox' } | ForEach-Object { $_.Text })
    Assert-Equal $groups.Count 6 ($lang + ': settings has six GroupBox sections')
    Assert-Equal (($groups | Sort-Object) -join ' | ') (($headingExpected[$lang] | Sort-Object) -join ' | ') ($lang + ': all six GroupBox captions match the agreed design')
    if ($lang -ne 'zh-CN') {
        foreach ($gt in $groups) { Assert-True ($gt -cne $gt.ToUpperInvariant()) ($lang + ': group caption is not ALL CAPS: ' + $gt) }
    }
    $allL = @(Get-AllControls $fL)
    $dupLangL = @($allL | Where-Object { $_.GetType().Name -eq 'Label' -and $_.Text -eq $headingExpected[$lang][2] })
    Assert-Equal $dupLangL.Count 0 ($lang + ': no visible Label duplicates the Language group caption')
    Assert-Equal $stL.GrpLook.Text $headingExpected[$lang][1] ($lang + ': appearance group caption exact')
    Assert-Equal $stL.GrpNotifications.Text $headingExpected[$lang][3] ($lang + ': notifications group caption exact')
    Assert-Equal $stL.GrpCard.Text $headingExpected[$lang][4] ($lang + ': card group caption exact')
    Assert-Equal $stL.GrpBalance.Text $headingExpected[$lang][5] ($lang + ': balance group caption exact')
    Assert-Equal $stL.GrpLanguage.Text $headingExpected[$lang][2] ($lang + ': separate Language GroupBox caption exact')
    Assert-Equal $stL.CbLanguage.Parent $stL.GrpLanguage ($lang + ': language ComboBox is inside the separate Language GroupBox')
    Assert-Equal $stL.LblLanguageHint.Parent $stL.GrpLanguage ($lang + ': language hint is inside the Language GroupBox')
    Assert-Equal $stL.CbLanguage.AccessibleName $headingExpected[$lang][2] ($lang + ': AccessibleName equals the localized Language caption')
    Assert-Equal ('{0},{1},{2},{3}' -f $stL.GrpLook.Left, $stL.GrpLook.Top, $stL.GrpLook.Width, $stL.GrpLook.Height) '10,210,296,161' ($lang + ': appearance group geometry stays 296x161 at 10,210')
    Assert-Equal ('{0},{1},{2},{3}' -f $stL.GrpLanguage.Left, $stL.GrpLanguage.Top, $stL.GrpLanguage.Width, $stL.GrpLanguage.Height) '10,377,296,74' ($lang + ': language group geometry stays 296x74 at 10,377')
    Assert-Equal $stL.LblOpacityValue.Text '90 %' ($lang + ': opacity label format')
    Move-Offscreen $fL
    $fL.Show(); [System.Windows.Forms.Application]::DoEvents()
    $stL.BtnEye.PerformClick()
    Assert-Equal $stL.BtnEye.Text $s.EyeHide ($lang + ': hide-key caption localized')
    Assert-Equal $stL.TbKey.Text 'sk-x' ($lang + ': key value preserved')
    Assert-True ($fL.Width -ge 580 -and $fL.Width -le 650 -and $fL.Height -ge 480 -and $fL.Height -le 590) ($lang + ': settings form stays compact ' + $fL.Width + 'x' + $fL.Height)
    $fL.Dispose()
}

# ================================================================== 4. ФОРМА «О ПРОГРАММЕ»

Section 'About form: construction, localization, links'
foreach ($lang in @('ru','en','zh-CN')) {
    $script:aboutSpy = @{ Repo = 0; Folder = 0 }
    $onRepo = { $script:aboutSpy.Repo++; return $null }
    $onFolder = { $script:aboutSpy.Folder++; return $null }
    $sA = Get-TestAboutStrings -Lang $lang
    $fA = New-DshAboutDialog -Strings $sA -Language $lang -IconPath $iconPath -OnOpenRepo $onRepo -OnOpenFolder $onFolder
    $stA = $fA.Tag
    $allA = @(Get-AllControls $fA)
    $typesA = @{}
    foreach ($c in $allA) { $n = $c.GetType().Name; if (-not $typesA.ContainsKey($n)) { $typesA[$n] = 0 }; $typesA[$n]++ }
    Assert-True ($fA -is [System.Windows.Forms.Form]) ($lang + ': about builder returns a Form')
    Assert-Equal $fA.Text $sA.Title ($lang + ': about title localized')
    Assert-Equal $fA.FormBorderStyle ([System.Windows.Forms.FormBorderStyle]::FixedDialog) ($lang + ': about uses FixedDialog system frame')
    Assert-Equal $fA.MaximizeBox $false ($lang + ': about MaximizeBox false')
    Assert-Equal $fA.MinimizeBox $false ($lang + ': about MinimizeBox false')
    Assert-Equal $fA.ShowInTaskbar $false ($lang + ': about ShowInTaskbar false')
    Assert-Equal $fA.AutoScaleMode ([System.Windows.Forms.AutoScaleMode]::Dpi) ($lang + ': about AutoScaleMode Dpi')
    Assert-Equal $fA.KeyPreview $true ($lang + ': about KeyPreview for Esc')
    Assert-True ($null -ne $fA.Icon) ($lang + ': about has title-bar icon')
    Assert-Equal $fA.BackColor $ctlBack ($lang + ': about uses system Control background')
    Assert-Equal $fA.ForeColor $ctlText ($lang + ': about uses system ControlText foreground')
    Assert-True ($typesA.ContainsKey('PictureBox') -and $typesA['PictureBox'] -eq 1) ($lang + ': about has one PictureBox icon')
    Assert-True ($typesA['LinkLabel'] -eq 2) ($lang + ': about has GitHub and folder LinkLabels')
    Assert-True ($typesA['Label'] -ge 7) ($lang + ': about has text labels')
    $pb = @($allA | Where-Object { $_.GetType().Name -eq 'PictureBox' })[0]
    Assert-True ($null -ne $pb.Image) ($lang + ': about PictureBox has the app icon bitmap')
    Assert-Equal $pb.Size.Width 48 ($lang + ': about icon width 48')
    Assert-Equal $pb.Size.Height 48 ($lang + ': about icon height 48')
    Assert-Equal $stA.LblVersion.Text $sA.VersionText ($lang + ': about version label shows localized version text')
    Assert-True ($stA.LblVersion.Text.Contains($script:expectedVersion)) ($lang + ': about version text contains ' + $script:expectedVersion)
    Assert-Equal $stA.LblTagline.Text $sA.Tagline ($lang + ': about tagline localized')
    Assert-Equal $stA.LblDesc1.Text $sA.Desc1 ($lang + ': about description 1 localized')
    Assert-Equal $stA.LblDesc2.Text $sA.Desc2 ($lang + ': about description 2 localized')
    Assert-Equal $stA.LblAuthor.Text $sA.AuthorText ($lang + ': about author localized')
    Assert-Equal $stA.LblLicense.Text $sA.License ($lang + ': about license localized')
    Assert-Equal $stA.LnkRepo.Text $sA.RepoUrl ($lang + ': GitHub LinkLabel holds repo URL')
    Assert-Equal $stA.LnkFolder.Text $sA.FolderLabel ($lang + ': folder LinkLabel localized')
    Assert-True ($stA.LblTitle.Font.Style -band [System.Drawing.FontStyle]::Bold) ($lang + ': about title is bold')
    Assert-Equal $stA.LblTitle.Font.FontFamily.Name $baseFont.FontFamily.Name ($lang + ': about bold title keeps system font family')
    Assert-Equal $stA.LblTitle.Text 'DSH Widget' ($lang + ': about app name')
    $badA = @()
    foreach ($c in $allA) {
        if ($c -eq $stA.LblTitle) { continue }
        if ($c.Font.Name -ne $baseFont.Name -or [single]$c.Font.SizeInPoints -ne [single]$baseFont.SizeInPoints -or $c.Font.Style -ne [System.Drawing.FontStyle]::Regular) { $badA += ($c.GetType().Name + ':' + $c.Text) }
        $prop = $c.GetType().GetProperty('UseCompatibleTextRendering')
        if ($prop -and $prop.CanWrite -and [bool]$prop.GetValue($c, $null)) { $badA += ('UCTR ' + $c.GetType().Name) }
        $tn = $c.GetType().Name
        if ($tn -in @('TextBox','ComboBox','NumericUpDown')) { if ($c.BackColor -ne $winBack) { $badA += ($tn + ' bg') } }
        else { if ($c.BackColor -ne $ctlBack -or $c.ForeColor -ne $ctlText) { $badA += ($tn + ' colors') } }
        if ($tn -eq 'LinkLabel' -and ($c.LinkColor.ToArgb() -ne $sysLinkColor.ToArgb() -or $c.ActiveLinkColor.ToArgb() -ne $sysActiveLinkColor.ToArgb() -or $c.VisitedLinkColor.ToArgb() -ne $sysVisitedLinkColor.ToArgb())) { $badA += 'LinkLabel custom colors' }
    }
    Assert-Equal $badA.Count 0 ($lang + ': about controls keep system font/colors/UCTR=false: ' + ($badA -join '; '))
    Assert-True ($fA.Width -ge 380 -and $fA.Width -le 440) ($lang + ': about width compact ' + $fA.Width)
    Assert-True ($fA.Height -ge 230 -and $fA.Height -le 280) ($lang + ': about height compact ' + $fA.Height)
    & $stA.OpenRepo $stA
    & $stA.OpenFolder $stA
    Assert-Equal $script:aboutSpy.Repo 1 ($lang + ': repo callback invoked once')
    Assert-Equal $script:aboutSpy.Folder 1 ($lang + ': folder callback invoked once')
    Assert-Equal $stA.LastError $null ($lang + ': no link error on success')
    $fA.Dispose()
}
# link error callbacks surface localized messages without throwing
$script:errSpy = @{ Repo = 0; Folder = 0 }
$fErr = New-DshAboutDialog -Strings (Get-TestAboutStrings -Lang 'ru') -Language 'ru' -IconPath $iconPath -OnOpenRepo { $script:errSpy.Repo++; return 'Не удалось открыть ссылку.' } -OnOpenFolder { $script:errSpy.Folder++; return 'Не удалось открыть папку виджета.' }
$stErr = $fErr.Tag
& $stErr.OpenRepo $stErr
Assert-Equal $stErr.LastError 'Не удалось открыть ссылку.' 'about repo error recorded'
& $stErr.OpenFolder $stErr
Assert-Equal $stErr.LastError 'Не удалось открыть папку виджета.' 'about folder error recorded'
$fErr.Dispose()
# no repo URL -> placeholder label instead of GitHub link
$sNoRepo = Get-TestAboutStrings -Lang 'ru' -RepoUrl ''
$fNoRepo = New-DshAboutDialog -Strings $sNoRepo -Language 'ru' -IconPath $iconPath
$stNoRepo = $fNoRepo.Tag
$allNo = @(Get-AllControls $fNoRepo)
Assert-True ($null -eq $stNoRepo.LnkRepo) 'no repo URL: GitHub link not created'
Assert-True ($null -ne $stNoRepo.LblRepoPlaceholder) 'no repo URL: placeholder label created'
Assert-Equal $stNoRepo.LblRepoPlaceholder.Text $sNoRepo.RepoPlaceholder 'no repo URL: placeholder localized'
Assert-Equal @($allNo | Where-Object { $_.GetType().Name -eq 'LinkLabel' }).Count 1 'no repo URL: only folder LinkLabel remains'
Assert-True ($null -eq $stNoRepo.PbIcon -or $stNoRepo.PbIcon -is [System.Windows.Forms.PictureBox]) 'icon picturebox state exposed'
$fNoRepo.Dispose()

# ================================================================== 5. ПРОЗРАЧНОСТЬ 10..100: UI + SAVE + REOPEN

Section 'Opacity 10..100: track, values, save and reopen'
# Модель уже проверена выше (10->10, 9->10, 49->49, 100/101->100, invalid->100); здесь — живая форма,
# сохранение значения 10 через OnSave/ConvertFrom и повторное открытие из сохранённого config.
$script:opSpy = @{ Count = 0; Values = $null }
$onSaveOp = { param($v) $script:opSpy.Count++; $script:opSpy.Values = $v; return $null }
$cfgOp10 = Get-WidgetConfig @{ launchMode = 'plugin'; opacity = 10; balanceSource = 'account'; balanceApiKey = '' }
$modelOp10 = ConvertTo-SettingsDialogModel -Config $cfgOp10 -PluginInstalled $true
Assert-Equal $modelOp10.Opacity 10 'opacity=10: model reads 10'
$formOp = New-DshSettingsDialog -Model $modelOp10 -Strings $stringsRu -Language 'ru' -IconPath $iconPath -OnSave $onSaveOp
$stOp = $formOp.Tag
Assert-Equal $stOp.TrackOpacity.Minimum 10 'opacity=10: TrackBar Minimum 10'
Assert-Equal $stOp.TrackOpacity.Maximum 100 'opacity=10: TrackBar Maximum 100'
Assert-Equal $stOp.TrackOpacity.SmallChange 1 'opacity=10: TrackBar SmallChange 1'
Assert-Equal $stOp.TrackOpacity.LargeChange 5 'opacity=10: TrackBar LargeChange 5'
Assert-Equal $stOp.TrackOpacity.Value 10 'opacity=10: TrackBar Value is 10'
Assert-Equal $stOp.LblOpacityValue.Text '10 %' 'opacity=10: label is "10 %"'
Assert-Equal $stOp.LblOpacityValue.TextAlign ([System.Drawing.ContentAlignment]::MiddleRight) 'opacity=10: label stays right-aligned'
Assert-Equal ($stOp.GrpLook.Height - ($stOp.TrackOpacity.Top + $stOp.TrackOpacity.Height)) 8 'opacity=10: no layout change around the TrackBar'
Move-Offscreen $formOp
$formOp.Show(); [System.Windows.Forms.Application]::DoEvents()
Assert-True $formOp.Visible 'opacity=10: form shown offscreen'
Assert-Equal $stOp.TrackOpacity.Value 10 'opacity=10: shown TrackBar stays at 10'
Assert-Equal $stOp.LblOpacityValue.Text '10 %' 'opacity=10: shown label stays "10 %"'
$okOp = & $stOp.RequestSave $stOp
Assert-Equal $okOp $true 'opacity=10: RequestSave succeeds'
Assert-Equal $script:opSpy.Count 1 'opacity=10: OnSave called once'
Assert-Equal ([int]$script:opSpy.Values.Opacity) 10 'opacity=10: Values.Opacity passed to controller is 10 (not clamped to 50)'
$convOp10 = ConvertFrom-SettingsDialogResult -Values $script:opSpy.Values -PluginInstalled $true
Assert-Equal ([int]$convOp10.Config.opacity) 10 'opacity=10: ConvertFrom result config.opacity is 10'
Assert-True (-not $formOp.Visible) 'opacity=10: form closes after successful save'
$formOp.Dispose()

# Повторное открытие: config с сохранённым opacity=10 (то, что записал бы Save-ConfigChecked).
$cfgReopen = Get-WidgetConfig @{ launchMode = 'plugin'; opacity = [int]$convOp10.Config.opacity }
$modelReopen = ConvertTo-SettingsDialogModel -Config $cfgReopen -PluginInstalled $true
$formRe = New-DshSettingsDialog -Model $modelReopen -Strings $stringsRu -Language 'ru' -IconPath $iconPath
$stRe = $formRe.Tag
Assert-Equal $stRe.TrackOpacity.Value 10 'reopen with config.opacity=10: TrackBar Value 10'
Assert-Equal $stRe.LblOpacityValue.Text '10 %' 'reopen with config.opacity=10: label "10 %"'
Assert-Equal ([int](& $stRe.GetValues $stRe).Opacity) 10 'reopen with config.opacity=10: GetValues returns 10'
$formRe.Dispose()

# Круговорот config -> модель -> форма -> значения -> config на границах диапазона.
foreach ($rtCase in @(@(10, 10), @(49, 49), @(50, 50), @(9, 10), @(0, 10), @(100, 100), @(101, 100))) {
    $cfgRt = Get-WidgetConfig @{ launchMode = 'plugin'; opacity = [int]$rtCase[0] }
    $modelRt = ConvertTo-SettingsDialogModel -Config $cfgRt -PluginInstalled $true
    $formRt = New-DshSettingsDialog -Model $modelRt -Strings $stringsRu -Language 'ru' -IconPath $iconPath
    $stRt = $formRt.Tag
    $valsRt = & $stRt.GetValues $stRt
    $convRt = ConvertFrom-SettingsDialogResult -Values $valsRt -PluginInstalled $true
    Assert-Equal ([int]$modelRt.Opacity) ([int]$rtCase[1]) ('roundtrip config ' + $rtCase[0] + ': model opacity -> ' + $rtCase[1])
    Assert-Equal ([int]$stRt.TrackOpacity.Value) ([int]$rtCase[1]) ('roundtrip config ' + $rtCase[0] + ': TrackBar at ' + $rtCase[1])
    Assert-Equal ([int]$valsRt.Opacity) ([int]$rtCase[1]) ('roundtrip config ' + $rtCase[0] + ': form Value ' + $rtCase[1])
    Assert-Equal ([int]$convRt.Config.opacity) ([int]$rtCase[1]) ('roundtrip config ' + $rtCase[0] + ': saved opacity ' + $rtCase[1])
    Assert-Equal $stRt.LblOpacityValue.Text ([string]$rtCase[1] + ' %') ('roundtrip config ' + $rtCase[0] + ': label "' + $rtCase[1] + ' %"')
    $formRt.Dispose()
}

# Статическая проверка синхронности ограничений 10..100 в коде (модуль + оба места контроллера)
# и новых канонических строк заголовков в widget-ui.ps1.
$dlgCodeOp = Get-CodeOnly $dialogPath
$uiCodeOp = Get-CodeOnly $uiPath
Assert-Equal @([regex]::Matches($dlgCodeOp, 'if \(\$opacity -lt 10\) \{ \$opacity = 10 \}')).Count 2 'dialog module: clamp 10 present in both ConvertTo model and ConvertFrom result'
Assert-True (-not ($dlgCodeOp -match 'if \(\$opacity -lt 50\)')) 'dialog module: old 50 floor removed'
Assert-True ($dlgCodeOp -match 'Add-DshDlgTrack \$grpLook \(\[int\]\$Model\.Opacity\) 10 100 10 123 270 30') 'dialog module: TrackBar built with Minimum 10, Maximum 100, value from model'
Assert-Equal @([regex]::Matches($uiCodeOp, '\[math\]::Max\(10, \[math\]::Min\(100, \[int\]\$script:config\.opacity\)\)')).Count 2 'widget-ui: Max(10, Min(100, ...)) applied in both card paths (startup and after Save)'
Assert-True (-not ($uiCodeOp -match 'Max\(50, \[math\]::Min\(100, \[int\]\$script:config\.opacity\)')) 'widget-ui: no old Max(50,...) clamp left'
Assert-True ($uiCodeOp -match "GroupLook\s*=\s*T 'Оформление'") 'widget-ui: GroupLook uses new canonical key Оформление'
Assert-True ($uiCodeOp -match "GroupLanguage\s*=\s*T 'Язык'") 'widget-ui: new GroupLanguage string mapped to T Язык'
Assert-True ($uiCodeOp -match "GroupNotifications\s*=\s*T 'Уведомления'") 'widget-ui: GroupNotifications uses new canonical key Уведомления'
Assert-True ($uiCodeOp -match "GroupBalance\s*=\s*T 'Баланс DeepSeek'") 'widget-ui: GroupBalance uses new canonical key Баланс DeepSeek'
Assert-True (-not ($uiCodeOp -cmatch "T 'Оформление и язык'")) 'widget-ui: old Оформление и язык key no longer used in code'
Assert-True (-not ($uiCodeOp -cmatch "T 'УВЕДОМЛЕНИЯ'")) 'widget-ui: old ALL-CAPS УВЕДОМЛЕНИЯ key no longer used in code'
Assert-True (-not ($uiCodeOp -cmatch "T 'БАЛАНС DEEPSEEK'")) 'widget-ui: old ALL-CAPS БАЛАНС DEEPSEEK key no longer used in code'
Assert-True (-not ($uiCodeOp -match 'LblLanguage')) 'widget-ui: unused LblLanguage string removed'

# ================================================================== 6. ЖИВОЙ ЦИКЛ СООБЩЕНИЙ: КОЛЛИЗИЯ ИМЁН $form

Section 'Live message loop: modal dialog vs controller script-scope $form (dynamic scope regression)'

# В widget-ui.ps1 карточка лежит в script-scope переменной $form. Таймеры контроллера
# (опрос/анимация) продолжают тикать внутри вложенного модального цикла ShowDialog, а их
# обработчики — обычные scriptblock'и, которые видят локальные переменные стека вызовов.
# Если Show-Dsh*Dialog держит диалог в локальной $form, Update-Snapshot сжимает диалог
# до высоты карточки (92 px). Ниже — настоящий вложенный ShowDialog из обработчика Shown
# при работающем Application.Run и независимый таймер, ведущий себя как Update-Snapshot:
# обращается к $form и ставит Height = 92 (Get-CardHeight(0,0) = $CARD_H = 92).

function Update-CardStubSnapshot {
    # Аналог Update-Snapshot контроллера: $form здесь — НЕ параметр и НЕ локальная
    # переменная, а script-scope карточка (как в widget-ui.ps1).
    $script:reg.PollCalls++
    $script:reg.TargetIsCard += [bool]([object]::ReferenceEquals($form, $script:cardStub))
    $script:reg.TargetTypes += $form.GetType().Name
    $form.Height = 92      # как $form.Height = $wantHeight в Update-Snapshot (высота карточки 92)
    $script:reg.CardHeightAfter = $form.Height
}

function Invoke-DialogLiveLoopCase {
    param([ValidateSet('settings', 'about')][string]$Kind)

    # Формы, оставшиеся от предыдущих секций (offscreen-настройки и т.п.), закрываем,
    # чтобы в OpenForms во время модального цикла был только диалог и host.
    foreach ($of in @([System.Windows.Forms.Application]::OpenForms)) {
        try { $of.Close(); $of.Dispose() } catch { }
    }
    [System.Windows.Forms.Application]::DoEvents()

    $script:reg = @{
        Kind = $Kind; PollCalls = 0; TargetIsCard = @(); TargetTypes = @(); Observed = @()
        Errors = @(); Result = $null; Returned = $false; CardHeightAfter = $null
    }
    $script:cardStub = New-Object System.Windows.Forms.Form
    $script:cardStub.Name = 'DshCardStub'
    $script:cardStub.ShowInTaskbar = $false
    $script:cardStub.FormBorderStyle = [System.Windows.Forms.FormBorderStyle]::None
    $script:cardStub.StartPosition = [System.Windows.Forms.FormStartPosition]::Manual
    $script:cardStub.Location = New-Object System.Drawing.Point(-32000, -32000)
    $script:cardStub.Size = New-Object System.Drawing.Size(328, 92)
    $script:form = $script:cardStub           # script-scope $form = "карточка", как в widget-ui.ps1

    $script:regHost = New-Object System.Windows.Forms.Form
    $script:regHost.Name = 'DshRegressionHost'
    $script:regHost.ShowInTaskbar = $false
    $script:regHost.FormBorderStyle = [System.Windows.Forms.FormBorderStyle]::None
    $script:regHost.StartPosition = [System.Windows.Forms.FormStartPosition]::Manual
    $script:regHost.Location = New-Object System.Drawing.Point(-32000, -32000)
    $script:regHost.Size = New-Object System.Drawing.Size(40, 40)

    $script:regPoll = New-Object System.Windows.Forms.Timer
    $script:regPoll.Interval = 30
    $script:regPoll.Add_Tick({
        param($ts, $e)
        # Тик происходит в живом вложенном цикле модального ShowDialog.
        try { Update-CardStubSnapshot } catch { $script:reg.Errors += $_.Exception.Message }
        # Наблюдаем диалог снаружи, пока он открыт; заодно уводим его с экрана,
        # чтобы прогон теста не мелькал окном перед пользователем.
        foreach ($open in @([System.Windows.Forms.Application]::OpenForms)) {
            if ($open -ne $script:regHost) {
                $script:reg.Observed += ('{0}x{1}' -f $open.Width, $open.Height)
                try { $open.Location = New-Object System.Drawing.Point(-32000, -32000) } catch { }
            }
        }
    })

    $script:regHost.Add_Shown({
        param($sender, $e)
        $script:regPoll.Start()
        try {
            if ($script:reg.Kind -eq 'settings') {
                $r = Show-DshSettingsDialog -Model $modelMain -Strings $stringsRu -Language 'ru' -IconPath $iconPath -AutoCloseMs 800
            } else {
                $r = Show-DshAboutDialog -Strings (Get-TestAboutStrings -Lang 'ru') -Language 'ru' -IconPath $iconPath -AutoCloseMs 800
            }
            $script:reg.Result = $r
            $script:reg.Returned = $true
        } catch {
            $script:reg.Errors += $_.Exception.Message
        } finally {
            try { $script:regPoll.Stop() } catch { }
            try { $sender.Close() } catch { }
        }
    })

    [System.Windows.Forms.Application]::Run($script:regHost)

    $script:regPoll.Dispose()
    $script:regHost.Dispose()
    $script:cardStub.Dispose()
    $script:form = $null
    return $script:reg
}

# Статическая страховка рядом с динамической регрессией: в Show-Dsh*Dialog не должно быть
# локальной переменной $form (только $dialogForm); комментарии сканер отбрасывает.
$regCode = Get-CodeOnly $dialogPath
foreach ($fnName in @('Show-DshSettingsDialog', 'Show-DshAboutDialog')) {
    $fnStart = $regCode.IndexOf('function ' + $fnName + ' {')
    $fnNext = $regCode.IndexOf("`nfunction ", $fnStart + 1)
    if ($fnNext -lt 0) { $fnNext = $regCode.Length }
    $fnCode = ''
    if ($fnStart -ge 0) { $fnCode = $regCode.Substring($fnStart, $fnNext - $fnStart) }
    Assert-True ($fnCode.Length -gt 200) ($fnName + ': function body found by scanner')
    Assert-True ($fnCode -match '\$dialogForm\b') ($fnName + ': dialog lives in $dialogForm')
    Assert-True (-not ($fnCode -match '\$form\b')) ($fnName + ': no local $form that could shadow the controller card')
}

$liveSettings = Invoke-DialogLiveLoopCase -Kind 'settings'
Write-Output ('live-loop settings: pollCalls={0} observed=[{1}] targetIsCard=[{2}]' -f $liveSettings.PollCalls, (@($liveSettings.Observed | Sort-Object -Unique) -join ','), (@($liveSettings.TargetIsCard | Select-Object -Unique) -join ','))
Assert-True ($liveSettings.Returned -and $null -ne $liveSettings.Result) 'settings live-loop: real Show-DshSettingsDialog was invoked from an event handler and returned'
Assert-True ($null -ne $liveSettings.Result.Timing.OpenMs) 'settings live-loop: real modal dialog was shown under Application.Run (OpenMs recorded)'
Assert-True ($liveSettings.Errors.Count -eq 0) ('settings live-loop: no exceptions: ' + ($liveSettings.Errors -join '; '))
Assert-True ($liveSettings.PollCalls -ge 3) ('settings live-loop: controller-like timer ticked while the modal dialog was open (calls=' + $liveSettings.PollCalls + ')')
Assert-True ($liveSettings.Observed.Count -ge 3) ('settings live-loop: dialog was observed by the timer while open (observations=' + $liveSettings.Observed.Count + ')')
$badLive = @($liveSettings.Observed | Where-Object { $_ -ne '620x540' })
Assert-Equal $badLive.Count 0 ('settings live-loop: dialog keeps 620x540 under controller-like polling; observed=[' + (@($liveSettings.Observed | Sort-Object -Unique) -join ',') + ']')
Assert-True (-not ($liveSettings.Observed -contains '620x92')) 'settings live-loop: dialog was NOT shrunk to card height 92'
$notCard = @($liveSettings.TargetIsCard | Where-Object { -not $_ })
Assert-Equal $notCard.Count 0 'settings live-loop: every timer tick resolved $form to the script-scope card stub'
Assert-Equal $liveSettings.CardHeightAfter 92 'settings live-loop: Update-Snapshot-like write hit the card stub (Height=92)'

$liveAbout = Invoke-DialogLiveLoopCase -Kind 'about'
Write-Output ('live-loop about: pollCalls={0} observed=[{1}] targetIsCard=[{2}]' -f $liveAbout.PollCalls, (@($liveAbout.Observed | Sort-Object -Unique) -join ','), (@($liveAbout.TargetIsCard | Select-Object -Unique) -join ','))
Assert-True ($liveAbout.Returned -and $null -ne $liveAbout.Result) 'about live-loop: real Show-DshAboutDialog was invoked from an event handler and returned'
Assert-True ($null -ne $liveAbout.Result.Timing.OpenMs) 'about live-loop: real modal dialog was shown under Application.Run (OpenMs recorded)'
Assert-True ($liveAbout.Errors.Count -eq 0) ('about live-loop: no exceptions: ' + ($liveAbout.Errors -join '; '))
Assert-True ($liveAbout.PollCalls -ge 3) ('about live-loop: controller-like timer ticked while the modal dialog was open (calls=' + $liveAbout.PollCalls + ')')
Assert-True ($liveAbout.Observed.Count -ge 3) ('about live-loop: dialog was observed by the timer while open (observations=' + $liveAbout.Observed.Count + ')')
$badLiveAbout = @($liveAbout.Observed | Where-Object { $_ -ne '416x257' })
Assert-Equal $badLiveAbout.Count 0 ('about live-loop: dialog keeps 416x257 under controller-like polling; observed=[' + (@($liveAbout.Observed | Sort-Object -Unique) -join ',') + ']')
Assert-True (-not ($liveAbout.Observed -contains '416x92')) 'about live-loop: dialog was NOT shrunk to card height 92'
$notCardA = @($liveAbout.TargetIsCard | Where-Object { -not $_ })
Assert-Equal $notCardA.Count 0 'about live-loop: every timer tick resolved $form to the script-scope card stub'
Assert-Equal $liveAbout.CardHeightAfter 92 'about live-loop: Update-Snapshot-like write hit the card stub (Height=92)'

# ================================================================== 7. МЕНЮ ТРЕЯ/КАРТОЧКИ: СИСТЕМНОЕ WIN32 CONTEXTMENU

Section 'Tray/card menu: native Win32 ContextMenu contract'
# Меню трея/карточки — настоящее системное Win32-меню (popup-окно класса #32768) через
# штатную WinForms-обёртку System.Windows.Forms.ContextMenu + MenuItem. ContextMenuStrip
# и кастомный тёмный рендерер удалены; шрифт/цвета/рендерер не задаются — всё у ОС.
$menuCode = Get-CodeOnly $uiPath
foreach ($gone in @('DshDarkColorTable', 'DshDarkMenuRenderer', 'DshDark', 'ProfessionalColorTable', 'ContextMenuStrip', 'ToolStripMenuItem', 'ToolStripSeparator', 'ToolStripProfessionalRenderer', 'OnRenderItemText', 'ShowImageMargin', 'Add_Opening')) {
    Assert-True (-not ($menuCode -cmatch [regex]::Escape($gone))) ('menu: legacy dark/ToolStrip symbol removed from widget-ui: ' + $gone)
}
Assert-True (-not ($menuCode -cmatch 'ToolStrip')) 'menu: no ToolStrip* controls remain anywhere in widget-ui'
Assert-Equal @([regex]::Matches($menuCode, '\$menu\s*=\s*New-Object System\.Windows\.Forms\.ContextMenu\b')).Count 1 'menu: one native ContextMenu instance created'
Assert-Equal @([regex]::Matches($menuCode, 'New-Object System\.Windows\.Forms\.MenuItem\(')).Count 8 'menu: eight native MenuItems created (6 commands + 2 separators)'
foreach ($miName in @('miShow', 'miOpen', 'miSettings', 'miAbout', 'miBalance', 'miExit')) {
    Assert-True ($menuCode -cmatch ('\$' + $miName + '\s*=\s*New-Object System\.Windows\.Forms\.MenuItem\(')) ('menu: ' + $miName + ' is a native System.Windows.Forms.MenuItem')
    Assert-True ($menuCode -cmatch ('\$' + $miName + '\.Add_Click\(')) ('menu: ' + $miName + ' keeps its Click handler')
}
# Меню и пункты не получают собственный шрифт/рендерер/цвета/отрисовку.
Assert-True (-not ($menuCode -cmatch '\$menu\.(Font|Renderer|BackColor|ForeColor|ShowImageMargin|RightToLeft|DefaultItem|OwnerDraw)\s*=')) 'menu: ContextMenu gets no custom Font/Renderer/colors/owner-draw'
Assert-True (-not ($menuCode -cmatch '\$mi\w+\.(Font|ForeColor|BackColor|Image|Renderer|FlatStyle|Padding|Margin|OwnerDraw)\s*=')) 'menu: MenuItems get no custom styling'
Assert-True (-not ($menuCode -cmatch '\$menu\.(Font|Renderer|BackColor|ForeColor|ShowImageMargin|RightToLeft)\b')) 'menu: no Font/Renderer/color properties referenced on the native ContextMenu'
# Состав и порядок: Show, Open, Settings, About, разделитель, Balance, разделитель, Exit.
$menuAddMatches = [regex]::Matches($menuCode, '\[void\]\$menu\.MenuItems\.Add\((.+)\)\s*$', [System.Text.RegularExpressions.RegexOptions]::Multiline)
$menuAdded = @($menuAddMatches | ForEach-Object { $_.Groups[1].Value.Trim() })
$menuExpectedOrder = @('$miShow', '$miOpen', '$miSettings', '$miAbout', "(New-Object System.Windows.Forms.MenuItem('-'))", '$miBalance', "(New-Object System.Windows.Forms.MenuItem('-'))", '$miExit')
Assert-Equal $menuAdded.Count 8 'menu: exactly eight entries added to MenuItems'
Assert-Equal ($menuAdded -join ' | ') ($menuExpectedOrder -join ' | ') 'menu: exact order of 6 commands and 2 native separators MenuItem(''-'')'
Assert-Equal @([regex]::Matches($menuCode, "New-Object System\.Windows\.Forms\.MenuItem\('-'\)")).Count 2 'menu: exactly two native separator MenuItems ("-"), not decorative panels'
Assert-True (-not ($menuCode -cmatch '\$menu\.Items\.Add\(')) 'menu: old Items.Add (ContextMenuStrip) calls are gone; MenuItems.Add is used'
Assert-Equal @([regex]::Matches($menuCode, '\$menu\.MenuItems\.Add\(')).Count 8 'menu: eight MenuItems.Add calls'
# Обработчики: логика прежняя.
Assert-True ($menuCode -cmatch '\$miOpen\.Add_Click\(\{\s*Open-DshWindow\s*\}\)') 'menu: Open item still calls Open-DshWindow'
Assert-True ($menuCode -cmatch '\$miSettings\.Add_Click\(\{\s*Show-SettingsWindow\s*\}\)') 'menu: Settings item still calls Show-SettingsWindow'
Assert-True ($menuCode -cmatch '\$miAbout\.Add_Click\(\{\s*Show-AboutWindow\s*\}\)') 'menu: About item still calls Show-AboutWindow'
Assert-True ($menuCode -cmatch '\$miExit\.Add_Click\(\{\s*Exit-Widget\s*\}\)') 'menu: Exit item still calls Exit-Widget'
Assert-True ($menuCode -cmatch "Invoke-EngineJson '/balance/refresh'") 'menu: Balance item still refreshes engine balance'
Assert-True ($menuCode -cmatch '\$miBalance\.Add_Click\(\{') 'menu: Balance item keeps its Click handler with Update-Snapshot'
$pillBlockStart = $menuCode.IndexOf('$miBalance.Add_Click({')
$pillBlockEnd = $menuCode.IndexOf('})', $pillBlockStart)
if ($pillBlockStart -ge 0 -and $pillBlockEnd -gt $pillBlockStart) {
    $balanceBlock = $menuCode.Substring($pillBlockStart, $pillBlockEnd - $pillBlockStart)
    Assert-True ($balanceBlock.Contains('Update-Snapshot')) 'menu: Balance handler still calls Update-Snapshot'
}
$showBlockStart = $menuCode.IndexOf('$miShow.Add_Click({')
$showBlockEnd = $menuCode.IndexOf('})', $showBlockStart)
if ($showBlockStart -ge 0 -and $showBlockEnd -gt $showBlockStart) {
    $showBlock = $menuCode.Substring($showBlockStart, $showBlockEnd - $showBlockStart)
    Assert-True ($showBlock.Contains('$script:cardVisible = -not $script:cardVisible')) 'menu: Show/Hide toggles cardVisible'
    Assert-True ($showBlock.Contains('$script:manualShow = $script:cardVisible')) 'menu: Show/Hide updates manualShow'
    Assert-True ($showBlock.Contains('$form.Show()') -and $showBlock.Contains('$form.BringToFront()') -and $showBlock.Contains('$form.Hide()')) 'menu: Show/Hide still shows/brings to front or hides the card'
}
# Единый экземпляр для трея и карточки + штатные нативные свойства.
Assert-Equal @([regex]::Matches($menuCode, '\$tray\.ContextMenu\s*=\s*\$menu')).Count 1 'menu: tray assigned the native ContextMenu property once'
Assert-Equal @([regex]::Matches($menuCode, '\$form\.ContextMenu\s*=\s*\$menu')).Count 1 'menu: form assigned the native ContextMenu property once'
Assert-True (-not ($menuCode -cmatch '\$tray\.ContextMenuStrip')) 'menu: tray.ContextMenuStrip no longer used'
Assert-True (-not ($menuCode -cmatch '\$form\.ContextMenuStrip')) 'menu: form.ContextMenuStrip no longer used'
Assert-True ($menuCode -cmatch '\$tray\.Add_MouseDoubleClick\(\{\s*Open-DshWindow\s*\}\)') 'menu: tray double-click handler unchanged'
Assert-True ($menuCode -cmatch '\$tray\.Add_MouseClick\(\{') 'menu: tray left-click handler kept'
# Динамическое состояние перед каждым показом: штатное событие Popup.
Assert-True ($menuCode -cmatch '\$menu\.Add_Popup\(\{') 'menu: dynamic state is refreshed in the native Popup event'
Assert-True (-not ($menuCode -cmatch '\$menu\.Add_Opening\(')) 'menu: no ToolStrip Opening handler left'
$popupStart = $menuCode.IndexOf('$menu.Add_Popup({')
$popupEnd = $menuCode.IndexOf('})', $popupStart)
$popupBlock = ''
if ($popupStart -ge 0 -and $popupEnd -gt $popupStart) { $popupBlock = $menuCode.Substring($popupStart, $popupEnd - $popupStart) }
Assert-True ($popupBlock.Contains('$miShow.Text = if ($script:cardVisible) { T ''Скрыть виджет'' } else { T ''Показать виджет'' }')) 'menu Popup: updates Show/Hide text from cardVisible before every open'
Assert-True ($popupBlock.Contains('$miBalance.Enabled = [bool]$script:config.balance')) 'menu Popup: updates Balance.Enabled from config.balance (disabled when false)'
Assert-True ($popupBlock.Contains("T 'Скрыть виджет'") -and $popupBlock.Contains("T 'Показать виджет'")) 'menu Popup: both Show and Hide captions localized via T'
# Карточка не тронута: её шрифт остался (и не используется меню).
Assert-True ($menuCode -cmatch '\$script:fontLabel\s*=\s*Get-FirstFont') 'card font $script:fontLabel kept (still used by card drawing)'
Assert-True ($menuCode -cmatch 'Draw-TextLine \$g \$script:projectLabel \$script:fontLabel') 'card drawing still uses $script:fontLabel'
Assert-True (-not ($menuCode -cmatch '\$script:fontLabel[^\r\n]*\$menu')) 'menu does not consume the card font'

# ================================================================== 8. СПИННЕР СУБАГЕНТОВ: СИСТЕМНЫЙ АКЦЕНТ

Section 'Card spinner: subagents state uses the Windows accent (not purple palette)'
$uiCard = Get-CodeOnly $uiPath
$paletteStart = $uiCard.IndexOf('$script:palettes = @{')
$paletteBlock = ''
if ($paletteStart -ge 0) {
    $paletteBlock = $uiCard.Substring($paletteStart, $uiCard.IndexOf('function Get-SystemAccentColor', $paletteStart) - $paletteStart)
}
Assert-True ($paletteBlock -cmatch 'subagents = @\(112, 84, 224\)') 'light palette still defines default subagents purple (accent off keeps default colours)'
Assert-True ($paletteBlock -cmatch 'subagents = @\(150, 128, 255\)') 'dark palette still defines default subagents purple (accent off keeps default colours)'
$stpStart = $uiCard.IndexOf('function Set-ThemePalette(')
$stpEnd = $uiCard.IndexOf("`nSet-ThemePalette (Get-EffectiveTheme)", $stpStart)
$stp = ''
if ($stpStart -ge 0 -and $stpEnd -gt $stpStart) { $stp = $uiCard.Substring($stpStart, $stpEnd - $stpStart) }
Assert-True ($stp.Length -gt 300) 'Set-ThemePalette function body found'
Assert-True ($stp -cmatch '\$useAccent = \$script:highContrast -or \[bool\]\$script:config\.accentBar') 'accent mode is still highContrast OR config.accentBar (behaviour preserved)'
Assert-True ($stp -cmatch 'if \(\$useAccent\) \{') 'accent branch kept'
$iSpinner = $stp.IndexOf('$script:accentSpinner = Get-ReadableAccent $accent $script:clrBg 3.0')
$iAccentBranch = $stp.IndexOf('if ($accent) {')
$iWorking = $stp.IndexOf('$script:accentByState[''working''] = $script:accentSpinner')
$iSubagents = $stp.IndexOf('$script:accentByState[''subagents''] = $script:accentSpinner')
Assert-True ($iSpinner -ge 0) 'Set-ThemePalette computes readable accentSpinner (3:1 to card background)'
Assert-True ($iAccentBranch -ge 0 -and $iAccentBranch -lt $iSpinner) 'accentSpinner is computed only inside the successful system-accent branch'
Assert-True ($iWorking -gt $iSpinner) 'working state receives accentSpinner'
Assert-True ($iSubagents -gt $iWorking) 'subagents state ALSO receives accentSpinner (fix: purple no longer sticks when subagents appear)'
Assert-Equal @([regex]::Matches($uiCard, '\$script:accentByState\[''working''\]\s*=')).Count 1 'working accent override happens in exactly one place'
Assert-Equal @([regex]::Matches($uiCard, '\$script:accentByState\[''subagents''\]\s*=')).Count 1 'subagents accent override happens in exactly one place (only the decorative palette default remains elsewhere)'
Assert-True (-not ($uiCard -cmatch 'accentByState\[''subagents''\]\s*=\s*&\s*\$rgb\s*\$p\.working')) 'subagents is not aliased to the palette working colour; it uses the readable system accent'
$usStart = $uiCard.IndexOf('function Update-Snapshot {')
$usEnd = $uiCard.IndexOf("`nfunction ", $usStart + 10)
if ($usEnd -lt 0) { $usEnd = $uiCard.Length }
$us = $uiCard.Substring($usStart, $usEnd - $usStart)
Assert-True ($us -cmatch '\$accentOldKey = \$null') 'Update-Snapshot normalises the old accent to a null/ARGB key'
Assert-True ($us -cmatch 'if \(\$script:accentColor\) \{ \$accentOldKey = \[int\]\$script:accentColor\.ToArgb\(\) \}') 'old accent key is ARGB when an accent was known (null otherwise)'
Assert-True ($us -cmatch '\$accentNewKey = \$null') 'new accent key is normalised the same way'
Assert-True ($us -cmatch 'if \(\$accentNow\) \{ \$accentNewKey = \[int\]\$accentNow\.ToArgb\(\) \}') 'new accent key is ARGB when Windows reports an accent (null otherwise)'
Assert-True ($us -cmatch '\$accentChanged = \(\$accentOldKey -ne \$accentNewKey\)') 'changed compares normalised keys in both directions (accent appearance and disappearance are detected)'
Assert-True ($us -cmatch 'if \(\$accentChanged -and \$null -ne \$accentNewKey\) \{ Write-WidgetLog') 'new non-empty accent is logged only when it actually changed'
Assert-True (-not ($us -cmatch '\$accentChanged = \[bool\]\(\$accentNow -and \$script:accentColor')) 'old one-way accent comparison (both non-null only) is gone'
Assert-True ($us -cmatch 'if \(\$want -ne \$script:theme -or \$hc -ne \$script:highContrast -or \$accentChanged\) \{\s*Set-ThemePalette \$want') 'changed accent in either direction re-runs Set-ThemePalette (working+subagents+fallback recalculated)'
Assert-True ($us -cmatch '\$accentNow = Get-SystemAccentColor') 'accent is re-read from Windows when accentBar/highContrast is active'
# Изолированная проверка той же формулы нормализации: null/ARGB, появление, исчезновение, равенство.
foreach ($acCase in @(@($null, $null, $false, 'both null (accentBar off) -> no change, no extra repaint'), @($null, 123, $true, 'accent appears after being unavailable -> changed'), @(123, $null, $true, 'accent disappears -> changed'), @(123, 123, $false, 'same accent -> no change'), @(123, 456, $true, 'different accent -> changed'))) {
    $acChanged = ($acCase[0] -ne $acCase[1])
    Assert-Equal $acChanged $acCase[2] ('accent normalisation: ' + $acCase[3])
}

# ================================================================== 9. СТАРТ: ПЕРВЫЙ КАДР НЕ ЖДЁТ СЕТЬ

Section 'Startup: first paint is not blocked by the engine request'
$uiBoot = Get-CodeOnly $uiPath
Assert-True (-not ($uiBoot -cmatch 'New-Object System\.Net\.WebClient')) 'no WebClient (100 s default timeout) is left in widget-ui'
Assert-True ($uiBoot -cmatch 'function Invoke-LocalHttpText\(') 'short-timeout local HTTP helper exists'
Assert-True ($uiBoot -cmatch '\$req\.Timeout = \$timeoutMs' -and $uiBoot -cmatch '\$req\.ReadWriteTimeout = \$timeoutMs') 'helper sets both Timeout and ReadWriteTimeout'
Assert-True ($uiBoot -cmatch 'Invoke-LocalHttpText ''/health'' ''GET'' \$null 600') 'Test-Engine uses a short 600 ms timeout for /health'
Assert-True ($uiBoot -cmatch 'function Invoke-EngineJson\(\[string\]\$path, \[string\]\$method = ''GET'', \[string\]\$body = \$null, \[int\]\$TimeoutMs = 1200\)') 'Invoke-EngineJson has an optional TimeoutMs parameter with the short 1200 ms default'
Assert-True ($uiBoot -cmatch '\$raw = Invoke-LocalHttpText \$path \$method \$body \$TimeoutMs') 'Invoke-EngineJson passes its TimeoutMs through to Invoke-LocalHttpText'
Assert-True ($uiBoot -cmatch '\$raw = Invoke-LocalHttpText ''/health'' ''GET'' \$null 600') 'health checks stay short (600 ms) and are not given the long timeout'
Assert-Equal @([regex]::Matches($uiBoot, "Invoke-EngineJson '/balance/refresh' -TimeoutMs 20000")).Count 2 '/balance/refresh calls (after Save and from tray/card menu) use the long 20000 ms timeout'
Assert-Equal @([regex]::Matches($uiBoot, "Invoke-EngineJson '/balance/refresh'")).Count 2 'exactly two /balance/refresh call sites exist and both carry the long timeout (none left on the 1200 ms default)'
Assert-Equal @([regex]::Matches($uiBoot, '-TimeoutMs 20000')).Count 2 'no other engine call uses the long timeout — status/ack/refresh stay on their own defaults'
$engineRawBoot = [System.IO.File]::ReadAllText((Join-Path $RepoRoot 'widget-engine.js'), [System.Text.Encoding]::UTF8)
Assert-Equal @([regex]::Matches($engineRawBoot, 'AbortSignal\.timeout\(15000\)')).Count 2 'engine balance fetches are each limited to 15000 ms (platform + API key)'
Assert-True (20000 -gt 15000) 'UI refresh timeout (20000 ms) exceeds the engine server-side balance limit (15000 ms) with margin'
$shownStart = $uiBoot.IndexOf('$form.Add_Shown({')
$shownEnd = $uiBoot.IndexOf("`n})", $shownStart)
$shownBlock = ''
if ($shownStart -ge 0 -and $shownEnd -gt $shownStart) { $shownBlock = $uiBoot.Substring($shownStart, $shownEnd - $shownStart) }
Assert-True ($shownBlock.Length -gt 50) 'Add_Shown block found'
Assert-True (-not ($shownBlock -cmatch 'Update-Snapshot')) 'Add_Shown no longer calls Update-Snapshot synchronously before returning to the message loop'
Assert-True ($shownBlock -cmatch '\$firstPollTimer\.Start\(\)' -and $shownBlock -cmatch '\$pollTimer\.Start\(\)') 'Add_Shown starts the first-poll timer and the regular poll timer'
Assert-True ($shownBlock -cmatch 'if \(-not \$SelfTest\) \{') 'SelfTest path still bypasses engine polling (unchanged)'
$fpStart = $uiBoot.IndexOf('$firstPollTimer = New-Object System.Windows.Forms.Timer')
$fpBlock = ''
if ($fpStart -ge 0) { $fpBlock = $uiBoot.Substring($fpStart, [math]::Min(500, $uiBoot.Length - $fpStart)) }
Assert-True ($fpBlock -cmatch '\$firstPollTimer\.Interval = 120') 'first-poll timer interval is 120 ms (after the first WM_PAINT)'
Assert-True ($fpBlock -cmatch '\$firstPollTimer\.Stop\(\)') 'first-poll timer is one-shot'
Assert-True ($fpBlock -cmatch 'Update-Snapshot') 'first-poll timer triggers Update-Snapshot after the card is painted'
# ---- Стартовый placeholder: «Подключаюсь… / Загружаю состояние…» до первого опроса,
# ---- offline-текст — только после фактической неудачи первого опроса.
Assert-True ($uiBoot -cmatch '\$script:startupPending = -not \[bool\]\$SelfTest') 'startupPending is initialised true only for normal (non-SelfTest) startup'
Assert-Equal @([regex]::Matches($uiBoot, '\$script:startupPending = \$false')).Count 2 'startupPending is cleared in exactly two places (first snapshot success and catch)'
Assert-True ($uiBoot -cmatch '\$script:engineOk = \$true\s*\$script:startupPending = \$false\s*\$script:lastSnapAt = Get-Date') 'successful first /status clears startupPending right after engineOk=true'
Assert-True ($uiBoot -cmatch '\$script:engineOk = \$false\s*\$script:startupPending = \$false\s*\$script:missedPolls\+\+') 'failed first /status (catch) clears startupPending too — offline appears only after a real failure'
$gstStart = $uiBoot.IndexOf('function Get-StatusText(')
$gstEnd = $uiBoot.IndexOf("`nfunction ", $gstStart + 10)
$gst = ''
if ($gstStart -ge 0 -and $gstEnd -gt $gstStart) { $gst = $uiBoot.Substring($gstStart, $gstEnd - $gstStart) }
$iPendingCheck = $gst.IndexOf('if ($script:startupPending)')
$iOfflineCheck = $gst.IndexOf('if (-not $engineOk)')
Assert-True ($iPendingCheck -ge 0) 'Get-StatusText checks startupPending'
Assert-True ($iOfflineCheck -gt $iPendingCheck) 'startupPending is checked BEFORE the offline (engineOk) branch'
Assert-True ($gst -cmatch "if \(\`$script:startupPending\) \{ return @\{ status = \(T 'Подключаюсь…'\); detail = \(T 'Загружаю состояние…'\); state = 'idle' \} \}") 'pending state returns the neutral localized connecting/loading text with a calm idle state (no red/offline look)'
Assert-True ($gst -cmatch "if \(-not \`$engineOk\) \{ return @\{ status = \(T 'Нет связи с движком'\); detail = \(T 'Перезапускаю…'\); state = 'offline' \} \}") 'offline branch (Нет связи с движком / Перезапускаю…) still exists after pending is cleared'
Assert-True ($gst -cmatch "T 'Нет активных задач'") 'the real empty/idle state is still reachable after a successful snapshot'
$gkStart = $uiBoot.IndexOf('function Get-ViewKey')
$gkEnd = $uiBoot.IndexOf("`nfunction ", $gkStart + 10)
$gk = ''
if ($gkStart -ge 0 -and $gkEnd -gt $gkStart) { $gk = $uiBoot.Substring($gkStart, $gkEnd - $gkStart) }
Assert-True ($gk -cmatch '\[string\]\$script:startupPending') 'startupPending is part of Get-ViewKey so clearing it changes viewKey and triggers Invalidate'
Assert-True ($uiBoot -cmatch '\$oldKey = \$script:viewKey\s*Update-ViewCache\s*\$wantHeight = Get-CardHeight') 'catch path recomputes viewKey (and invalidates) after the failed poll'

# ================================================================== ИТОГ

Write-Output ''
Write-Output ('dialog-ui tests: passed=' + $script:pass + ' failed=' + $script:fail)
if ($script:fail -gt 0) { exit 1 }
Write-Output 'dialog-ui: ok'
exit 0
