# Features 9-15. Loaded by LyricOverlay.ps1 after Panel.ps1
Add-Type -TypeDefinition @'
using System; using System.Runtime.InteropServices;
[ComImport, Guid("BCDE0395-E52F-467C-8E3D-C4579291692E")] class LoEnumCo {}
[Guid("A95664D2-9614-4F35-A746-DE8DB63617E6"), InterfaceType(ComInterfaceType.InterfaceIsIUnknown)]
interface ILoEnum { int Skip(); [PreserveSig] int Default(int flow, int role, out ILoDevice d); }
[Guid("D666063F-1587-4E43-81F1-B948E807363F"), InterfaceType(ComInterfaceType.InterfaceIsIUnknown)]
interface ILoDevice { [PreserveSig] int Activate(ref Guid iid, int ctx, IntPtr p, [MarshalAs(UnmanagedType.IUnknown)] out object o); }
[Guid("C02216F6-8C67-4B5B-9D00-D008E73E0064"), InterfaceType(ComInterfaceType.InterfaceIsIUnknown)]
interface ILoMeter { [PreserveSig] int Peak(out float v); }
public static class LoExtra {
  static ILoMeter m;
  public static float Peak() {
    try {
      if (m == null) { ILoDevice d; object o; Guid g = typeof(ILoMeter).GUID;
        ((ILoEnum)new LoEnumCo()).Default(0, 1, out d); d.Activate(ref g, 23, IntPtr.Zero, out o); m = (ILoMeter)o; }
      float v; if (m.Peak(out v) != 0) m = null; return v;
    } catch { m = null; return 0; }
  }
  [StructLayout(LayoutKind.Sequential)] struct LII { public uint size; public uint time; }
  [DllImport("user32.dll")] static extern bool GetLastInputInfo(ref LII i);
  public static double IdleSeconds() { LII i = new LII(); i.size = 8; GetLastInputInfo(ref i); return unchecked((uint)Environment.TickCount - i.time) / 1000.0; }
  [DllImport("user32.dll")] static extern int GetWindowLong(IntPtr h, int i);
  [DllImport("user32.dll")] static extern int SetWindowLong(IntPtr h, int i, int v);
  public static void ClickThrough(IntPtr h) { SetWindowLong(h, -20, GetWindowLong(h, -20) | 0x80000A0); }
}
'@
$xFile = Join-Path $root 'extras.json'
$xMemory = Join-Path $root 'lyric-memory.csv'
$xo = @{ beat = $false; whisper = $false; saver = $false; emoji = $false; multi = $false; ghost = $false; saverMinutes = 3
  monitors = @(@{ font = 'Segoe UI'; color = '#FF22D3EE'; size = 40; place = 'Bottom' }, @{ font = 'Georgia'; color = '#FFFFD166'; size = 52; place = 'Center' }, @{ font = 'Consolas'; color = '#FF7CFF9B'; size = 34; place = 'Top' }) }
try { if (Test-Path -LiteralPath $xFile) { (Get-Content -LiteralPath $xFile -Raw | ConvertFrom-Json).PSObject.Properties | ForEach-Object { $xo[$_.Name] = $_.Value } } } catch { Write-Log "extras.json: $_" }
function Save-Extras { $xo | ConvertTo-Json -Depth 4 | Set-Content -LiteralPath $xFile }
function New-Brush([string]$hex) { New-Object System.Windows.Media.SolidColorBrush([System.Windows.Media.ColorConverter]::ConvertFromString($hex)) }
function New-Text([double]$size, [string]$color) {
    $t = New-Object System.Windows.Controls.TextBlock
    $t.FontSize = $size; $t.Foreground = New-Brush $color; $t.TextWrapping = 'Wrap'; $t.TextAlignment = 'Center'; $t.IsHitTestVisible = $false
    $t
}
function New-Overlay([double]$left, [double]$top, [double]$width, [double]$height) {
    $w = New-Object System.Windows.Window -Property @{ WindowStyle = 'None'; AllowsTransparency = $true; Background = [System.Windows.Media.Brushes]::Transparent; Topmost = $true; ShowInTaskbar = $false; ShowActivated = $false; Left = $left; Top = $top; Width = $width; Height = $height }
    [LoExtra]::ClickThrough((New-Object System.Windows.Interop.WindowInteropHelper($w)).EnsureHandle())
    $w
}

# 13. symbol chosen from words in the line (Indonesian and English)
$xMood = [ordered]@{
    'love|heart|cinta|sayang|hati' = 0x2665; 'night|moon|dream|malam|bulan|mimpi' = 0x263E; 'sun|light|day|matahari|pagi|cahaya' = 0x2600
    'rain|cry|tears|hujan|tangis|air mata' = 0x2602; 'star|sky|bintang|langit' = 0x2605; 'fire|burn|api|bakar' = 0x1F525
    'sing|song|music|lagu|nyanyi' = 0x266B; 'enemy|enemies|fight|war|lawan|musuh|perang' = 0x2694 }
function Get-Mood([string]$text) {
    foreach ($k in $xMood.Keys) { if ($text -match "(?i)\b($k)\b") { return [char]::ConvertFromUtf32($xMood[$k]) } }
    ''
}

# 15. previous line, faint, behind the active one
$xGhost = New-Text 40 '#FFFFFFFF'
$xGhost.Opacity = 0.2; $xGhost.RenderTransform = New-Object System.Windows.Media.TranslateTransform
$textStack.Children.Insert(0, $xGhost)

# 14. other monitors, each with its own style
$script:xScreens = @()
function Update-Screens {
    foreach ($s in $script:xScreens) { $s.win.Close() }
    $script:xScreens = @()
    if (-not $xo.multi) { return }
    $f = [System.Windows.Forms.Screen]::PrimaryScreen.Bounds.Width / [System.Windows.SystemParameters]::PrimaryScreenWidth
    $i = 0
    foreach ($screen in @([System.Windows.Forms.Screen]::AllScreens | Where-Object { -not $_.Primary })) {
        $style = @($xo.monitors)[$i % @($xo.monitors).Count]; $i++
        $b = $screen.Bounds
        $win = New-Overlay ($b.X / $f) ($b.Y / $f) ($b.Width / $f) ($b.Height / $f)
        $text = New-Text $style.size $style.color
        $text.FontFamily = New-Object System.Windows.Media.FontFamily([string]$style.font)
        $text.VerticalAlignment = $style.place; $text.Margin = '60'
        $win.Content = $text; $win.Show()
        $script:xScreens += @{ win = $win; text = $text }
    }
}

# wrap the original Show-Line
$xShowLine = ${function:Show-Line}
$script:xPrevious = ''; $script:xLine = ''; $script:xWeight = $null
function Set-Weight($weight) { $main.FontWeight = $weight; foreach ($l in $script:allLayers) { $l.block.FontWeight = $weight } }
function Show-Line([string]$text, [string]$following) {
    if ($script:xWeight) { Set-Weight $script:xWeight; $script:xWeight = $null }
    $script:xPrevious = $script:xLine; $script:xLine = $text
    $shown = if ($xo.emoji) { "$text $(Get-Mood $text)".Trim() } else { $text }
    & $xShowLine $shown $following
    $xGhost.Text = if ($xo.ghost -and -not $script:isCollage) { $script:xPrevious } else { '' }
    $xGhost.FontFamily = $main.FontFamily; $xGhost.FontSize = $main.FontSize * 1.25
    $xGhost.RenderTransform.Y = -0.45 * $main.FontSize
    foreach ($s in $script:xScreens) { $s.text.Text = $shown }
}

# 10 and 11. react to the sound level of the default output device
$xPulse = New-Object System.Windows.Media.ScaleTransform
$group.Children.Add($xPulse)
$script:xAverage = 0.2; $script:xBeat = 0.0; $script:xDim = 1.0
function Update-Sound {
    $level = if ($xo.beat -or $xo.whisper) { [double][LoExtra]::Peak() } else { 0 }
    $script:xAverage = $script:xAverage * 0.95 + $level * 0.05
    $hit = if ($xo.beat -and $script:playing) { [Math]::Min(1, [Math]::Max(0, ($level - $script:xAverage) * 5)) } else { 0 }
    $script:xBeat = [Math]::Max($hit, $script:xBeat * 0.7)
    $xPulse.CenterX = $stage.ActualWidth / 2; $xPulse.CenterY = $stage.ActualHeight / 2
    $xPulse.ScaleX = $xPulse.ScaleY = 1 + 0.14 * $script:xBeat
    if ($script:xBeat -gt 0.5 -and -not $script:xWeight) { $script:xWeight = $main.FontWeight; Set-Weight ([System.Windows.FontWeights]::Black) }
    elseif ($script:xBeat -lt 0.2 -and $script:xWeight) { Set-Weight $script:xWeight; $script:xWeight = $null }
    $target = if ($xo.whisper -and $script:playing -and $script:xAverage -lt 0.12) { 0.3 } else { 1.0 }
    $script:xDim += ($target - $script:xDim) * 0.06
    $window.Content.Opacity = $script:xDim
}

# 12. typography screensaver after no keyboard / mouse input
$script:xSaver = $null; $script:xTick = 0
function Update-Saver {
    $idle = $xo.saver -and [LoExtra]::IdleSeconds() -ge 60 * [double]$xo.saverMinutes
    if (-not $idle) { if ($script:xSaver) { $script:xSaver.Close(); $script:xSaver = $null }; return }
    if (-not $script:xSaver) {
        $script:xSaver = New-Overlay 0 0 ([System.Windows.SystemParameters]::PrimaryScreenWidth) ([System.Windows.SystemParameters]::PrimaryScreenHeight)
        $script:xSaver.Background = New-Brush '#E6000000'
        $script:xSaver.Content = New-Object System.Windows.Controls.Canvas
        $script:xSaver.Show(); $script:xTick = 0
    }
    if ($script:xTick++ % 50) { return }
    $canvas = $script:xSaver.Content; $canvas.Children.Clear()
    $line = if ($script:playing -and $script:xLine) { $script:xLine } elseif (Test-Path -LiteralPath $xMemory) { (Import-Csv -LiteralPath $xMemory | Get-Random).Lirik } else { 'LyricOverlay' }
    $words = @($line -split '\s+' | Where-Object { $_ })
    $step = $script:xSaver.Height * 0.8 / [Math]::Max(1, $words.Count)
    for ($i = 0; $i -lt $words.Count; $i++) {
        $t = New-Text ([Math]::Min($step * 0.8, $rand.Next(40, 150))) @('#FFFFFFFF', '#FF22D3EE', '#FFFF6B9D', '#FFFFD166')[$rand.Next(4)]
        $t.Text = $words[$i]; $t.FontFamily = $main.FontFamily; $t.TextWrapping = 'NoWrap'
        [System.Windows.Controls.Canvas]::SetLeft($t, $rand.Next(40, [int]($script:xSaver.Width * 0.55)))
        [System.Windows.Controls.Canvas]::SetTop($t, $script:xSaver.Height * 0.08 + $i * $step)
        [void]$canvas.Children.Add($t)
        $t.BeginAnimation([System.Windows.UIElement]::OpacityProperty, (New-Anim 0 1 (400 + 250 * $i)))
    }
}

# 9. Lyric Memory (Ctrl+Alt+F saves the line being sung)
function Save-Memory {
    if ($script:index -lt 0 -or $script:index -ge $script:texts.Length) { $info.Text = 'Belum ada lirik untuk disimpan'; return }
    [pscustomobject]@{ Lagu = $cardUi.Title.Text; Artis = $cardUi.Artist.Text; Waktu = (Format-Time $script:times[$script:index]); Lirik = $script:texts[$script:index]; Disimpan = (Get-Date -Format 'yyyy-MM-dd HH:mm') } |
        Export-Csv -LiteralPath $xMemory -Append -NoTypeInformation -Encoding UTF8
    $info.Text = 'Tersimpan di Lyric Memory'
}
$source.AddHook([System.Windows.Interop.HwndSourceHook] {
    param($hwnd, $msg, $wParam, $lParam, [ref]$handled)
    if ($msg -eq 0x0312 -and $wParam.ToInt32() -eq 101) { Save-Memory; $handled.Value = $true }
    [IntPtr]::Zero
})

$sub = $menu.Items.Add('Fitur ekstra')
$item = $sub.DropDownItems.Add('Simpan lirik ini (Ctrl+Alt+F)'); $item.add_Click({ Save-Memory })
$item = $sub.DropDownItems.Add('Lihat Lyric Memory')
$item.add_Click({ if (Test-Path -LiteralPath $xMemory) { Import-Csv -LiteralPath $xMemory | Out-GridView -Title 'Lyric Memory' } })
foreach ($pair in @(@('beat', 'Beat Typography'), @('whisper', 'Whisper Mode'), @('saver', 'Lyric Screensaver'), @('emoji', 'Contextual Emoji'), @('multi', 'Multi-Monitor Lyrics'), @('ghost', 'Ghost Lyrics'))) {
    $item = $sub.DropDownItems.Add($pair[1]); $item.Tag = $pair[0]; $item.Checked = [bool]$xo[$pair[0]]
    $item.add_Click({ param($s, $e) $k = [string]$s.Tag; $xo[$k] = -not $xo[$k]; $s.Checked = $xo[$k]; Save-Extras; if ($k -eq 'multi') { Update-Screens }; $xTimer.Interval = [TimeSpan]::FromMilliseconds(60); $xTimer.Start() })
}
Save-Extras
Update-Screens
$xTimer = New-Object System.Windows.Threading.DispatcherTimer
$xTimer.Interval = [TimeSpan]::FromMilliseconds(60)
# 0 = nothing to do, the timer stops (the tray menu starts it again)
function Get-ExtrasMs {
    if ($script:xSaver) { return 60 }
    if (($xo.beat -or $xo.whisper) -and $script:playing) { return 60 }
    if ($script:xBeat -gt 0.01 -or [Math]::Abs(1 - $script:xDim) -gt 0.01) { return 60 }
    if ($xo.saver -or $xo.beat -or $xo.whisper) { return 1000 }
    0
}
$xTimer.Add_Tick({ try {
    Update-Sound; Update-Saver
    $ms = Get-ExtrasMs
    if ($ms -eq 0) {
        $xTimer.Stop()
        $script:xBeat = 0.0; $script:xDim = 1.0; $xPulse.ScaleX = $xPulse.ScaleY = 1; $window.Content.Opacity = 1
        if ($script:xWeight) { Set-Weight $script:xWeight; $script:xWeight = $null }
    } elseif ($xTimer.Interval.TotalMilliseconds -ne $ms) { $xTimer.Interval = [TimeSpan]::FromMilliseconds($ms) }
} catch { Write-Log "extras: $_ $($_.ScriptStackTrace)"; $xTimer.Stop() } })
$xTimer.Start()
