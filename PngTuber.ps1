# PNGTuber (versi 19). Loaded by LyricOverlay.ps1 after Extras.ps1
# A character picture that reacts to the microphone: idle picture while quiet, talking picture
# (with a bounce) while you speak. The character can change every time you start talking.

Add-Type -TypeDefinition @'
using System; using System.Runtime.InteropServices;
[ComImport, Guid("BCDE0395-E52F-467C-8E3D-C4579291692E")] class PtEnumCo {}
[Guid("A95664D2-9614-4F35-A746-DE8DB63617E6"), InterfaceType(ComInterfaceType.InterfaceIsIUnknown)]
interface IPtEnum { int Skip(); [PreserveSig] int Default(int flow, int role, out IPtDevice d); }
[Guid("D666063F-1587-4E43-81F1-B948E807363F"), InterfaceType(ComInterfaceType.InterfaceIsIUnknown)]
interface IPtDevice { [PreserveSig] int Activate(ref Guid iid, int ctx, IntPtr p, [MarshalAs(UnmanagedType.IUnknown)] out object o); }
[Guid("C02216F6-8C67-4B5B-9D00-D008E73E0064"), InterfaceType(ComInterfaceType.InterfaceIsIUnknown)]
interface IPtMeter { [PreserveSig] int Peak(out float v); }
public static class PtMic {
  static IPtMeter m;
  static DateTime retry = DateTime.MinValue;
  // peak level 0..1 of the default microphone, or -1 when there is no microphone
  public static float Peak() {
    try {
      if (m == null) {
        if (DateTime.UtcNow < retry) return -1;
        IPtDevice d = null; object o = null; Guid g = typeof(IPtMeter).GUID;
        int hr = ((IPtEnum)new PtEnumCo()).Default(1, 0, out d);
        if (hr != 0 || d == null) { retry = DateTime.UtcNow.AddSeconds(3); return -1; }
        hr = d.Activate(ref g, 23, IntPtr.Zero, out o);
        if (hr != 0 || o == null) { retry = DateTime.UtcNow.AddSeconds(3); return -1; }
        m = (IPtMeter)o;
      }
      float v;
      if (m.Peak(out v) != 0) { m = null; retry = DateTime.UtcNow.AddSeconds(1); return -1; }
      return v;
    } catch { m = null; retry = DateTime.UtcNow.AddSeconds(3); return -1; }
  }
  // look for the default microphone again (after it was changed in Windows)
  public static void Reset() { m = null; retry = DateTime.MinValue; }
}
'@

$ptFile = Join-Path $root 'pngtuber.json'
$ptDir = Join-Path $root 'pngtuber'
$pt = @{ enabled = $true; char = ''; auto = 1; gap = 2.0; sens = 15; size = 360; bounce = 100; flip = $false; anim = $true; fx = 0; x = $null; y = $null }
try {
    if (Test-Path -LiteralPath $ptFile) {
        (Get-Content -LiteralPath $ptFile -Raw | ConvertFrom-Json).PSObject.Properties | ForEach-Object { $pt[$_.Name] = $_.Value }
    }
} catch { Write-Log "pngtuber.json: $_" }
$ptAutoNames = @('Mati (ganti manual saja)', 'Urut: ganti tiap mulai bicara', 'Acak: ganti tiap mulai bicara')
$ptFxNames = @('Pop (membesar)', 'Putar (flip)', 'Tanpa efek')

$script:ptChars = @()
$script:ptIndex = -1
$script:ptCache = @{}
$script:ptLimit = 0
$script:ptDpi = [Math]::Max(1.0, [System.Windows.Forms.Screen]::PrimaryScreen.Bounds.Width / [System.Windows.SystemParameters]::PrimaryScreenWidth)
$script:ptShown = ''
$script:ptEditing = $false
$script:ptUi = $null
$script:ptBusy = $false
$script:ptLevel = 0.0
$script:ptMicOk = $true
$script:ptTalking = $false
$script:ptTalkUntil = 0
$script:ptLastVoice = -100000
$script:ptTalkAmt = 0.0
$script:ptPhase = 0.0
$script:ptSwitchAt = -100000
$script:ptBlinkUntil = 0
$script:ptNextBlink = 3000
$script:ptLast = 0
$script:ptWide = 100.0
$script:ptPad = 40.0
$ptClock = [System.Diagnostics.Stopwatch]::StartNew()
$ptRand = New-Object System.Random

# ---------- save settings (a moment after the last change) ----------
function Save-PtNow {
    try { $pt | ConvertTo-Json | Set-Content -LiteralPath $ptFile -Encoding UTF8 } catch { Write-Log "pngtuber save: $_" }
}
$script:ptSaveTimer = New-Object System.Windows.Threading.DispatcherTimer
$script:ptSaveTimer.Interval = [TimeSpan]::FromMilliseconds(500)
$script:ptSaveTimer.Add_Tick({ $script:ptSaveTimer.Stop(); Save-PtNow })
function Save-Pt { $script:ptSaveTimer.Stop(); $script:ptSaveTimer.Start() }

# ---------- find the characters ----------
$ptIdleWords = 'idle', 'diam', 'normal', 'close', 'closed', 'tutup', 'mouth_closed'
$ptTalkWords = 'talk', 'bicara', 'speak', 'open', 'opened', 'buka', 'mouth_open', 'mulut'
$ptBlinkWords = 'blink', 'kedip'
function Select-PtFile($files, $words) {
    foreach ($w in $words) {
        foreach ($f in $files) { if ($f.BaseName.ToLower() -eq $w) { return $f.FullName } }
    }
    foreach ($w in $words) {
        foreach ($f in $files) { if ($f.BaseName.ToLower().StartsWith($w)) { return $f.FullName } }
    }
    $null
}
function New-PtChar([string]$name, $files) {
    $talk = Select-PtFile $files $ptTalkWords
    $blink = Select-PtFile $files $ptBlinkWords
    $idle = Select-PtFile $files $ptIdleWords
    if (-not $idle) {
        foreach ($f in $files) { if ($f.FullName -ne $talk -and $f.FullName -ne $blink) { $idle = $f.FullName; break } }
    }
    if (-not $idle) { $idle = $talk }
    if (-not $idle) { return $null }
    if (-not $talk) { $talk = $idle }
    @{ name = $name; idle = $idle; talk = $talk; blink = $blink }
}
function Load-PtChars {
    $script:ptCache = @{}
    $script:ptShown = ''
    $list = @()
    try {
        if (-not (Test-Path -LiteralPath $ptDir)) { [void](New-Item -ItemType Directory -Path $ptDir) }
        $exts = '.png', '.jpg', '.jpeg', '.bmp', '.gif'
        # one folder per character
        foreach ($d in @(Get-ChildItem -LiteralPath $ptDir -Directory | Sort-Object Name)) {
            $files = @(Get-ChildItem -LiteralPath $d.FullName -File | Where-Object { $exts -contains $_.Extension.ToLower() } | Sort-Object Name)
            if ($files.Count -eq 0) { continue }
            $c = New-PtChar $d.Name $files
            if ($c) { $list += , $c }
        }
        # loose pictures: Nama.png, or Nama_idle.png + Nama_talk.png
        $groups = @{}
        foreach ($f in @(Get-ChildItem -LiteralPath $ptDir -File | Where-Object { $exts -contains $_.Extension.ToLower() } | Sort-Object Name)) {
            $key = [regex]::Replace($f.BaseName, '(?i)[ _-](idle|diam|talk|bicara|blink|kedip)$', '')
            if (-not $groups.ContainsKey($key)) { $groups[$key] = @() }
            $groups[$key] += $f
        }
        foreach ($key in @($groups.Keys | Sort-Object)) {
            $files = @($groups[$key])
            $items = @(foreach ($f in $files) {
                $suffix = [regex]::Match($f.BaseName, '(?i)[ _-](idle|diam|talk|bicara|blink|kedip)$')
                [pscustomobject]@{ BaseName = $(if ($suffix.Success) { $suffix.Groups[1].Value } else { 'idle' }); FullName = $f.FullName }
            })
            $c = New-PtChar $key $items
            if ($c) { $list += , $c }
        }
    } catch { Write-Log "pngtuber chars: $_" }
    $script:ptChars = $list
    $at = -1
    for ($i = 0; $i -lt $list.Count; $i++) { if ($list[$i].name -eq [string]$pt.char) { $at = $i } }
    if ($at -lt 0 -and $list.Count -gt 0) { $at = 0 }
    $script:ptIndex = $at
    if ($at -ge 0) { $pt.char = $list[$at].name }
}

function Get-PtImage([string]$path) {
    if (-not $path) { return $null }
    # decode height follows the size on screen (steps of 100 px, with room for DPI scaling and the hop)
    $limit = [int][Math]::Min(1200, [Math]::Ceiling([Math]::Max(100, [double]$pt.size) * $script:ptDpi * 1.1 / 100) * 100)
    if ($limit -ne $script:ptLimit) { $script:ptLimit = $limit; $script:ptCache = @{}; $script:ptShown = '' }
    if ($script:ptCache.ContainsKey($path)) { return $script:ptCache[$path] }
    $img = $null
    try {
        $b = New-Object System.Windows.Media.Imaging.BitmapImage
        $b.BeginInit(); $b.CacheOption = 'OnLoad'; $b.CreateOptions = 'IgnoreColorProfile'
        $b.UriSource = New-Object System.Uri($path); $b.EndInit()
        if ($b.PixelHeight -gt $limit) {   # huge picture: decode smaller to save memory
            $b = New-Object System.Windows.Media.Imaging.BitmapImage
            $b.BeginInit(); $b.CacheOption = 'OnLoad'; $b.CreateOptions = 'IgnoreColorProfile'
            $b.UriSource = New-Object System.Uri($path); $b.DecodePixelHeight = $limit; $b.EndInit()
        }
        $b.Freeze(); $img = $b
    } catch { Write-Log "pngtuber gambar $path : $_" }
    $script:ptCache[$path] = $img
    $img
}
function Get-PtChar { if ($script:ptIndex -ge 0 -and $script:ptIndex -lt $script:ptChars.Count) { $script:ptChars[$script:ptIndex] } else { $null } }

# ---------- the overlay window ----------
$ptImg = New-Object System.Windows.Controls.Image
$ptImg.Stretch = 'Uniform'; $ptImg.IsHitTestVisible = $false
[System.Windows.Media.RenderOptions]::SetBitmapScalingMode($ptImg, 'HighQuality')
$ptImg.RenderTransformOrigin = New-Object System.Windows.Point(0.5, 1)
$ptScale = New-Object System.Windows.Media.ScaleTransform
$ptTilt = New-Object System.Windows.Media.RotateTransform
$ptMove = New-Object System.Windows.Media.TranslateTransform
$ptGroup = New-Object System.Windows.Media.TransformGroup
$ptGroup.Children.Add($ptScale); $ptGroup.Children.Add($ptTilt); $ptGroup.Children.Add($ptMove)
$ptImg.RenderTransform = $ptGroup

$ptFrame = New-Object System.Windows.Shapes.Rectangle
$ptDash = New-Object System.Windows.Media.DoubleCollection; [void]$ptDash.Add(4); [void]$ptDash.Add(3)
$ptFrame.Stroke = New-Brush '#FF22D3EE'; $ptFrame.StrokeThickness = 2; $ptFrame.StrokeDashArray = $ptDash
$ptFrame.RadiusX = 16; $ptFrame.RadiusY = 16; $ptFrame.Margin = '2'; $ptFrame.Visibility = 'Collapsed'; $ptFrame.IsHitTestVisible = $false
$ptHint = New-Text 11 '#FFFFFFFF'
$ptHint.Text = 'Seret = pindah. Roda mouse = ukuran. Ctrl+Alt+Y = simpan.'
$ptHint.Background = New-Brush '#F2171920'; $ptHint.Padding = '10,5'; $ptHint.HorizontalAlignment = 'Center'; $ptHint.TextWrapping = 'Wrap'
$ptHint.VerticalAlignment = 'Top'; $ptHint.Margin = '8,6'; $ptHint.Visibility = 'Collapsed'
$ptGrid = New-Object System.Windows.Controls.Grid
$ptGrid.Background = New-Brush '#01000000'
[void]$ptGrid.Children.Add($ptImg); [void]$ptGrid.Children.Add($ptFrame); [void]$ptGrid.Children.Add($ptHint)
$ptWin = New-Object System.Windows.Window -Property @{ WindowStyle = 'None'; AllowsTransparency = $true; Background = [System.Windows.Media.Brushes]::Transparent; Topmost = $true; ShowInTaskbar = $false; ShowActivated = $false; ResizeMode = 'NoResize'; Left = 0; Top = 0; Width = 200; Height = 200 }
$ptWin.Content = $ptGrid
$ptHandle = (New-Object System.Windows.Interop.WindowInteropHelper($ptWin)).EnsureHandle()

function Set-PtThrough([bool]$through) {
    $style = [Native]::GetWindowLong($ptHandle, -20)
    $style = $style -bor 0x080000A0
    if (-not $through) { $style = $style -band (-bnot 0x20) }
    [void][Native]::SetWindowLong($ptHandle, -20, $style)
}
Set-PtThrough $true

# the character stands on its "feet" point (x = middle, y = bottom), so a new picture or size keeps its place
function Apply-PtLayout {
    $c = Get-PtChar
    if (-not $c) { return }
    $img = Get-PtImage $c.idle
    $size = [Math]::Max(60, [double]$pt.size)
    $ratio = 1.0
    if ($img -and $img.PixelHeight -gt 0) { $ratio = $img.PixelWidth / $img.PixelHeight }
    $w = $size * $ratio
    $pad = [Math]::Ceiling($size * 0.14)
    $ptImg.Height = $size; $ptImg.Width = $w
    if ($script:ptShown -eq '' -and $img) { $ptImg.Source = $img }
    $ptWin.Width = $w + 2 * $pad; $ptWin.Height = $size + 2 * $pad
    $script:ptWide = $w; $script:ptPad = $pad
    if ($null -eq $pt.x -or $null -eq $pt.y) {
        $pt.x = [System.Windows.SystemParameters]::WorkArea.Right - 40 - $w / 2
        $pt.y = [System.Windows.SystemParameters]::WorkArea.Bottom - 10
    }
    $vl = [System.Windows.SystemParameters]::VirtualScreenLeft; $vt = [System.Windows.SystemParameters]::VirtualScreenTop
    $vw = [System.Windows.SystemParameters]::VirtualScreenWidth; $vh = [System.Windows.SystemParameters]::VirtualScreenHeight
    $pt.x = [Math]::Min($vl + $vw, [Math]::Max($vl, [double]$pt.x))
    $pt.y = [Math]::Min($vt + $vh + $size * 0.3, [Math]::Max($vt + 60, [double]$pt.y))
    $ptWin.Left = [double]$pt.x - $ptWin.Width / 2
    $ptWin.Top = [double]$pt.y - ($size + $pad)
}
function Set-PtFrame([string]$path) {
    if ($path -eq $script:ptShown) { return }
    $img = Get-PtImage $path
    if ($img) {
        $ptImg.Source = $img; $script:ptShown = $path
        if ($script:ptUi) { $script:ptUi.Preview.Source = $img }
    }
}

# ---------- choosing the character ----------
function Set-PtChar([int]$index, [bool]$effect) {
    if ($script:ptChars.Count -eq 0) { return }
    $n = $script:ptChars.Count
    $script:ptIndex = (($index % $n) + $n) % $n
    $pt.char = $script:ptChars[$script:ptIndex].name
    $script:ptShown = ''
    Apply-PtLayout
    Set-PtFrame (Get-PtChar).idle
    if ($effect) { $script:ptSwitchAt = $ptClock.ElapsedMilliseconds }
    if ($script:ptUi) {
        $script:ptBusy = $true; $script:ptUi.Chars.SelectedIndex = $script:ptIndex; $script:ptUi.CharName.Text = $pt.char; $script:ptBusy = $false
    }
    Save-Pt
}
function Step-PtChar([int]$direction) { Set-PtChar ($script:ptIndex + $direction) $true; $info.Text = "PNGTuber: $($pt.char)" }

function Set-PtShown([bool]$on) {
    $pt.enabled = $on
    if ($script:ptUi) { $script:ptBusy = $true; $script:ptUi.On.IsChecked = $on; $script:ptBusy = $false }
    Save-Pt
    Update-PtVisibility
}
function Update-PtVisibility {
    $want = [bool]$pt.enabled -and $script:ptChars.Count -gt 0
    if ($want -and -not $ptWin.IsVisible) { Apply-PtLayout; $ptWin.Show(); Set-PtThrough (-not $script:ptEditing) }
    elseif (-not $want -and $ptWin.IsVisible) { $ptWin.Hide() }
}

# ---------- move and resize with the mouse ----------
function Switch-PtEdit {
    if (-not $script:ptEditing) {
        if ($script:ptChars.Count -eq 0) { $info.Text = 'PNGTuber: belum ada karakter di folder pngtuber'; return }
        if (-not $pt.enabled) { Set-PtShown $true }
        $script:ptEditing = $true
        Set-PtThrough $false
        $ptFrame.Stroke = New-Brush ([string]$cfg.uiAccent)
        $ptFrame.Visibility = 'Visible'; $ptHint.Visibility = 'Visible'; $ptGrid.Cursor = [System.Windows.Input.Cursors]::SizeAll
        $info.Text = 'PNGTuber: seret untuk pindah, roda mouse untuk ukuran'
    } else {
        $script:ptEditing = $false
        Set-PtThrough $true
        $ptFrame.Visibility = 'Collapsed'; $ptHint.Visibility = 'Collapsed'; $ptGrid.Cursor = $null
        Save-Pt
        $info.Text = 'PNGTuber: posisi tersimpan'
    }
    if ($script:ptUi) { $script:ptUi.Edit.Content = $(if ($script:ptEditing) { 'Kunci posisi (simpan)' } else { 'Atur posisi dan ukuran' }) }
}
$ptWin.add_MouseLeftButtonDown({
    if (-not $script:ptEditing) { return }
    try { $ptWin.DragMove() } catch { }
    $pt.x = $ptWin.Left + $ptWin.Width / 2
    $pt.y = $ptWin.Top + $ptWin.Height - $script:ptPad
    Save-Pt
})
$ptWin.add_MouseWheel({
    param($sender, $e)
    if (-not $script:ptEditing) { return }
    $pt.size = [Math]::Min(900, [Math]::Max(100, [double]$pt.size + [Math]::Sign($e.Delta) * 20))
    Apply-PtLayout; Save-Pt
    if ($script:ptUi) { $script:ptBusy = $true; $script:ptUi.Size.Value = [double]$pt.size; $script:ptBusy = $false }
})

# ---------- one animation step ----------
function Get-PtBack([double]$t) {
    if ($t -le 0) { return 0.0 }
    if ($t -ge 1) { return 1.0 }
    $u = $t - 1
    1 + 2.70158 * $u * $u * $u + 1.70158 * $u * $u
}
function Update-PngTuber {
    $now = $ptClock.ElapsedMilliseconds
    $dt = [Math]::Min(0.1, [Math]::Max(0.001, ($now - $script:ptLast) / 1000.0))
    $script:ptLast = $now

    # microphone
    $peak = [double][PtMic]::Peak()
    $script:ptMicOk = $peak -ge 0
    if ($peak -lt 0) { $peak = 0 }
    $level = [Math]::Min(1.0, $peak * 2.5)
    $script:ptLevel = [Math]::Max($level, $script:ptLevel * 0.85)
    $voice = $level -gt ([double]$pt.sens / 100.0)

    if ($voice) {
        # a new stretch of speech starts after enough silence: that is when the character may change
        if (-not $script:ptTalking -and ($now - $script:ptLastVoice) -ge ([double]$pt.gap * 1000) -and -not $script:ptEditing -and $script:ptChars.Count -gt 1) {
            if ([int]$pt.auto -eq 1) { Set-PtChar ($script:ptIndex + 1) $true }
            elseif ([int]$pt.auto -eq 2) { Set-PtChar ($script:ptIndex + 1 + $ptRand.Next($script:ptChars.Count - 1)) $true }
        }
        $script:ptLastVoice = $now
        $script:ptTalkUntil = $now + 220
    }
    $talking = $now -lt $script:ptTalkUntil
    $script:ptTalking = $talking

    $c = Get-PtChar
    if (-not $c) { return }

    # which picture
    $frame = $c.idle
    if ($talking) { $frame = $c.talk }
    elseif ($c.blink) {
        if ($now -ge $script:ptNextBlink) { $script:ptBlinkUntil = $now + 130; $script:ptNextBlink = $now + 2500 + $ptRand.Next(3500) }
        if ($now -lt $script:ptBlinkUntil) { $frame = $c.blink }
    }
    Set-PtFrame $frame

    # movement
    $target = 0.0
    if ($talking) { $target = 1.0 }
    $script:ptTalkAmt += ($target - $script:ptTalkAmt) * [Math]::Min(1.0, $dt * 14)
    if (-not $talking -and $script:ptTalkAmt -lt 0.01) { $script:ptTalkAmt = 0.0 }
    $amt = $script:ptTalkAmt
    $strength = [double]$pt.bounce / 100.0
    $lv = [Math]::Min(1.0, $script:ptLevel)
    $script:ptPhase += $dt * (9 + 6 * $lv) * $amt
    $size = [double]$pt.size
    $hop = $size * 0.035 * $strength * (0.6 + 0.4 * $lv) * $amt
    $t = $now / 1000.0
    $breath = 1 + 0.012 * [Math]::Sin($t * 1.7) * (1 - $amt)
    $sx = 1.0; $sy = $breath + 0.025 * $strength * $amt * [Math]::Sin($script:ptPhase * 2)
    $ptMove.Y = - [Math]::Abs([Math]::Sin($script:ptPhase)) * $hop
    $ptTilt.Angle = [Math]::Sin($script:ptPhase * 0.5) * 2.5 * $strength * $amt

    # switching effect
    $k = ($now - $script:ptSwitchAt) / 380.0
    if ($k -lt 1) {
        $e = Get-PtBack $k
        if ([int]$pt.fx -eq 0) { $sx = 0.4 + 0.6 * $e; $sy = $sy * (0.4 + 0.6 * $e) }
        elseif ([int]$pt.fx -eq 1) { $sx = [Math]::Max(0.03, $e) }
    }
    if (-not $pt.anim) {   # animation off: only the pictures change, nothing moves
        $sx = 1.0; $sy = 1.0; $ptMove.Y = 0; $ptTilt.Angle = 0
    }
    if ($pt.flip) { $sx = - $sx }
    $ptScale.ScaleX = [Math]::Round($sx, 3); $ptScale.ScaleY = [Math]::Round($sy, 3)

    if ($script:ptUi) {
        $script:ptUi.Level.Value = $script:ptLevel * 100
        $script:ptUi.Mic.Text = if (-not $script:ptMicOk) { 'Mikrofon tidak ditemukan. Cek Windows > Suara > Input, lalu klik "Cari mikrofon lagi".' } elseif ($talking) { 'Bicara terdeteksi' } else { 'Diam. Bicara untuk menguji.' }
    }
}

$script:ptTimer = New-Object System.Windows.Threading.DispatcherTimer
$script:ptTimer.Interval = [TimeSpan]::FromMilliseconds(33)
$script:ptTimer.Add_Tick({
    try {
        if ($ptWin.IsVisible) {
            Update-PngTuber
            $busy = $script:ptTalking -or $script:ptTalkAmt -gt 0 -or $script:ptEditing -or $script:ptUi -or ($ptClock.ElapsedMilliseconds - $script:ptSwitchAt) -lt 450
            $want = if ($busy) { 33 } else { 66 }
        }
        else { $want = 250 }
        if ($script:ptTimer.Interval.TotalMilliseconds -ne $want) { $script:ptTimer.Interval = [TimeSpan]::FromMilliseconds($want) }
    } catch { Write-Log "pngtuber: $_ $($_.ScriptStackTrace)"; $script:ptTimer.Stop() }
})

# ---------- settings window (same look as the LyricOverlay settings) ----------
[xml]$ptx = @"
<Window xmlns="http://schemas.microsoft.com/winfx/2006/xaml/presentation" xmlns:x="http://schemas.microsoft.com/winfx/2006/xaml"
  Title="PNGTuber" Width="540" SizeToContent="Height" ResizeMode="CanMinimize" WindowStyle="None" AllowsTransparency="True" Background="Transparent"
  WindowStartupLocation="CenterScreen" FontFamily="Segoe UI Variable Text, Segoe UI" FontSize="13" Foreground="{DynamicResource Text}" Topmost="True">
 <Window.Resources>
$uiStylesBody
 </Window.Resources>
 <Grid Margin="16">
  <Border CornerRadius="{DynamicResource RadLg}" Background="{DynamicResource Bg}"><Border.Effect><DropShadowEffect RenderingBias="Performance" BlurRadius="24" ShadowDepth="4" Direction="270" Opacity="0.5" Color="#FF000000"/></Border.Effect></Border>
  <Border CornerRadius="{DynamicResource RadLg}" Background="{DynamicResource Bg}" BorderBrush="{DynamicResource Line}" BorderThickness="1">
  <DockPanel Margin="22,0,8,18">
   <Grid x:Name="TitleBar" DockPanel.Dock="Top" Background="Transparent" Height="58" Margin="0,0,14,0">
    <StackPanel Orientation="Horizontal" VerticalAlignment="Center" IsHitTestVisible="False">
     <Border Width="32" Height="32" CornerRadius="{DynamicResource RadSm}" Background="{DynamicResource Accent}"><TextBlock Text="&#xE77B;" FontFamily="Segoe Fluent Icons, Segoe MDL2 Assets" FontSize="16" Foreground="{DynamicResource AccentInk}" HorizontalAlignment="Center" VerticalAlignment="Center"/></Border>
     <StackPanel Margin="12,0,0,0" VerticalAlignment="Center"><TextBlock Text="PNGTuber" FontSize="15" FontWeight="SemiBold"/><TextBlock Text="Karakter bergerak dan berganti mengikuti suara kamu" FontSize="11.5" Foreground="{DynamicResource TextDim}"/></StackPanel>
    </StackPanel>
    <StackPanel Orientation="Horizontal" HorizontalAlignment="Right" VerticalAlignment="Center"><Button x:Name="Minimize" Style="{StaticResource WinButton}" Content="&#xE921;" Margin="0,0,4,0"/><Button x:Name="CloseWin" Style="{StaticResource CloseButton}" Content="&#xE8BB;"/></StackPanel>
   </Grid>
   <Grid DockPanel.Dock="Bottom" Margin="0,14,14,0">
    <Grid.ColumnDefinitions><ColumnDefinition/><ColumnDefinition/></Grid.ColumnDefinitions>
    <Button x:Name="Edit" Style="{StaticResource PrimaryButton}" Content="Atur posisi dan ukuran" Margin="0,0,6,0"/>
    <Button x:Name="Folder" Grid.Column="1" Content="Buka folder karakter" Margin="6,0,0,0"/>
   </Grid>
   <ScrollViewer VerticalScrollBarVisibility="Auto" MaxHeight="520" Margin="0,4,0,0">
    <StackPanel Margin="0,0,14,6">
     <Border Style="{StaticResource CardBox}">
      <StackPanel>
       <TextBlock Style="{StaticResource Head}" Text="Karakter"/>
       <DockPanel>
        <Border Width="96" Height="96" CornerRadius="{DynamicResource RadSm}" Background="{DynamicResource Surface2}" Margin="0,0,14,0" DockPanel.Dock="Left"><Image x:Name="Preview" Margin="6" Stretch="Uniform"/></Border>
        <StackPanel VerticalAlignment="Center">
         <TextBlock x:Name="CharName" FontSize="18" FontWeight="Bold"/>
         <CheckBox x:Name="On" Content="Tampilkan (Ctrl+Alt+T)"/>
        </StackPanel>
       </DockPanel>
       <ListBox x:Name="Chars" Margin="0,12,0,0" MaxHeight="110" SelectionMode="Single"/>
       <Grid Margin="0,6,0,0">
        <Grid.ColumnDefinitions><ColumnDefinition/><ColumnDefinition/><ColumnDefinition/></Grid.ColumnDefinitions>
        <Button x:Name="Prev" Content="&#x25C0; Sebelumnya" Margin="0,0,4,0"/>
        <Button x:Name="Next" Grid.Column="1" Content="Berikutnya &#x25B6;" Margin="4,0"/>
        <Button x:Name="Reload" Grid.Column="2" Content="Muat ulang" Margin="4,0,0,0"/>
       </Grid>
      </StackPanel>
     </Border>
     <Border Style="{StaticResource CardBox}">
      <StackPanel>
       <TextBlock Style="{StaticResource Head}" Text="Suara dan ganti karakter"/>
       <TextBlock Style="{StaticResource Sub}" Text="Ganti karakter saat bicara" Margin="0,0,0,6"/>
       <ListBox x:Name="Auto" SelectionMode="Single"/>
       <TextBlock x:Name="GapText" Style="{StaticResource Sub}" Text="Hening"/>
       <Slider x:Name="Gap" Minimum="0.5" Maximum="10" TickFrequency="0.5" IsSnapToTickEnabled="True"/>
       <TextBlock x:Name="SensText" Style="{StaticResource Sub}" Text="Ambang"/>
       <ProgressBar x:Name="Level" Height="8" Minimum="0" Maximum="100" Margin="0,6,0,0"/>
       <Slider x:Name="Sens" Minimum="1" Maximum="100"/>
       <TextBlock x:Name="Mic" Foreground="{DynamicResource Accent}" FontSize="12"/>
       <Button x:Name="MicReset" Content="Cari mikrofon lagi" HorizontalAlignment="Left" Margin="0,8,0,0"/>
      </StackPanel>
     </Border>
     <Border Style="{StaticResource CardBox}">
      <StackPanel>
       <TextBlock Style="{StaticResource Head}" Text="Tampilan dan gerak"/>
       <TextBlock x:Name="SizeText" Style="{StaticResource Sub}" Text="Ukuran" Margin="0,0,0,2"/>
       <Slider x:Name="Size" Minimum="100" Maximum="900"/>
       <CheckBox x:Name="Anim" Content="Animasi gerak (goyang, napas, efek jeli)"/>
       <TextBlock x:Name="BounceText" Style="{StaticResource Sub}" Text="Goyang"/>
       <Slider x:Name="Bounce" Minimum="0" Maximum="200"/>
       <TextBlock Style="{StaticResource Sub}" Text="Efek saat karakter berganti"/>
       <ListBox x:Name="Fx" SelectionMode="Single"/>
       <CheckBox x:Name="Flip" Content="Cermin (balik kiri-kanan)"/>
      </StackPanel>
     </Border>
     <TextBlock Style="{StaticResource Sub}" Text="Tombol cepat (Ctrl+Alt+): T tampil/sembunyi, ] karakter berikutnya, [ karakter sebelumnya, Y atur posisi."/>
    </StackPanel>
   </ScrollViewer>
  </DockPanel>
  </Border>
 </Grid>
</Window>
"@
function Fill-PtList($list, $items, [int]$selected) {
    $list.Items.Clear()
    foreach ($i in $items) { [void]$list.Items.Add([string]$i) }
    $list.SelectedIndex = $selected
}
function Show-PtSettings {
    if ($script:ptWinUi) { [void]$script:ptWinUi.Activate(); return }
    $w = [Windows.Markup.XamlReader]::Load((New-Object System.Xml.XmlNodeReader $ptx))
    $u = @{}
    foreach ($n in 'TitleBar', 'Minimize', 'CloseWin', 'Preview', 'CharName', 'On', 'Chars', 'Reload', 'Prev', 'Next', 'Folder', 'Auto', 'GapText', 'Gap', 'SensText', 'Sens', 'Level', 'Mic', 'MicReset', 'SizeText', 'Size', 'BounceText', 'Bounce', 'Fx', 'Flip', 'Anim', 'Edit') { $u[$n] = $w.FindName($n) }
    Register-Themed $w   # colours follow the theme chosen in the main settings window
    $script:ptBusy = $true
    Fill-PtList $u.Chars @($script:ptChars | ForEach-Object { $_.name }) $script:ptIndex
    Fill-PtList $u.Auto $ptAutoNames ([int]$pt.auto)
    Fill-PtList $u.Fx $ptFxNames ([int]$pt.fx)
    $u.On.IsChecked = [bool]$pt.enabled
    $u.Flip.IsChecked = [bool]$pt.flip
    $u.Anim.IsChecked = [bool]$pt.anim
    $u.Gap.Value = [double]$pt.gap; $u.Sens.Value = [double]$pt.sens; $u.Size.Value = [double]$pt.size; $u.Bounce.Value = [double]$pt.bounce
    $u.Edit.Content = $(if ($script:ptEditing) { 'Kunci posisi (simpan)' } else { 'Atur posisi dan ukuran' })
    $u.GapText.Text = "Hening sebelum dianggap bicara baru: $([double]$pt.gap) detik"
    $u.SensText.Text = "Ambang suara mikrofon: $([int]$pt.sens)%  (batang harus melewati titik geser saat kamu bicara)"
    $u.SizeText.Text = "Ukuran: $([int]$pt.size)"
    $u.BounceText.Text = "Goyang saat bicara: $([int]$pt.bounce)%"
    $c = Get-PtChar
    $u.CharName.Text = $(if ($c) { $c.name } else { 'Belum ada karakter. Taruh di folder pngtuber lalu klik Muat ulang.' })
    if ($ptImg.Source) { $u.Preview.Source = $ptImg.Source }
    $script:ptBusy = $false
    $script:ptUi = $u; $script:ptWinUi = $w

    $u.TitleBar.add_MouseLeftButtonDown({ try { $script:ptWinUi.DragMove() } catch { } })
    $u.Minimize.add_Click({ $script:ptWinUi.WindowState = 'Minimized' })
    $u.CloseWin.add_Click({ $script:ptWinUi.Close() })
    $u.On.add_Click({ if (-not $script:ptBusy) { Set-PtShown ([bool]$script:ptUi.On.IsChecked) } })
    $u.Flip.add_Click({ if (-not $script:ptBusy) { $pt.flip = [bool]$script:ptUi.Flip.IsChecked; Save-Pt } })
    $u.Anim.add_Click({ if (-not $script:ptBusy) { $pt.anim = [bool]$script:ptUi.Anim.IsChecked; Save-Pt } })
    $u.Chars.add_SelectionChanged({ if (-not $script:ptBusy -and $script:ptUi.Chars.SelectedIndex -ge 0) { Set-PtChar $script:ptUi.Chars.SelectedIndex $true } })
    $u.Auto.add_SelectionChanged({ if (-not $script:ptBusy -and $script:ptUi.Auto.SelectedIndex -ge 0) { $pt.auto = $script:ptUi.Auto.SelectedIndex; Save-Pt } })
    $u.Fx.add_SelectionChanged({ if (-not $script:ptBusy -and $script:ptUi.Fx.SelectedIndex -ge 0) { $pt.fx = $script:ptUi.Fx.SelectedIndex; Save-Pt } })
    $u.Gap.add_ValueChanged({ if (-not $script:ptBusy) { $pt.gap = [Math]::Round($script:ptUi.Gap.Value, 1); $script:ptUi.GapText.Text = "Hening sebelum dianggap bicara baru: $($pt.gap) detik"; Save-Pt } })
    $u.Sens.add_ValueChanged({ if (-not $script:ptBusy) { $pt.sens = [int]$script:ptUi.Sens.Value; $script:ptUi.SensText.Text = "Ambang suara mikrofon: $($pt.sens)%  (batang harus melewati titik geser saat kamu bicara)"; Save-Pt } })
    $u.Size.add_ValueChanged({ if (-not $script:ptBusy) { $pt.size = [int]$script:ptUi.Size.Value; $script:ptUi.SizeText.Text = "Ukuran: $($pt.size)"; Apply-PtLayout; Save-Pt } })
    $u.Bounce.add_ValueChanged({ if (-not $script:ptBusy) { $pt.bounce = [int]$script:ptUi.Bounce.Value; $script:ptUi.BounceText.Text = "Goyang saat bicara: $($pt.bounce)%"; Save-Pt } })
    $u.Prev.add_Click({ Step-PtChar -1 })
    $u.Next.add_Click({ Step-PtChar 1 })
    $u.Edit.add_Click({ Switch-PtEdit })
    $u.MicReset.add_Click({ [PtMic]::Reset() })
    $u.Folder.add_Click({ try { [void](New-Item -ItemType Directory -Path $ptDir -Force); Start-Process explorer.exe -ArgumentList "`"$ptDir`"" } catch { Write-Log "pngtuber folder: $_" } })
    $u.Reload.add_Click({
        Load-PtChars
        $script:ptBusy = $true
        Fill-PtList $script:ptUi.Chars @($script:ptChars | ForEach-Object { $_.name }) $script:ptIndex
        $script:ptBusy = $false
        if ($script:ptIndex -ge 0) { Set-PtChar $script:ptIndex $false }
        Update-PtVisibility
    })
    $w.add_Closed({ $script:ptUi = $null; $script:ptWinUi = $null; Save-PtNow })
    $w.Show()
    [void]$w.Activate()
}
$script:ptWinUi = $null

# ---------- hotkeys (Ctrl+Alt+T, ], [, Y) and the tray menu ----------
function Invoke-PtAction([int]$id) {
    switch ($id) {
        201 { Set-PtShown (-not [bool]$pt.enabled); $info.Text = $(if ($pt.enabled) { 'PNGTuber: nyala' } else { 'PNGTuber: mati' }) }
        202 { Step-PtChar 1 }
        203 { Step-PtChar -1 }
        204 { Switch-PtEdit }
    }
}
# the shortcuts themselves are registered by Shortcuts.ps1 (they can be changed in the settings)
$source.AddHook([System.Windows.Interop.HwndSourceHook] {
    param($hwnd, $msg, $wParam, $lParam, [ref]$handled)
    if ($msg -eq 0x0312) {
        $id = $wParam.ToInt32()
        if ($id -ge 201 -and $id -le 204) { Invoke-PtAction $id; $handled.Value = $true }
    }
    [IntPtr]::Zero
})
$ptItem = New-Object System.Windows.Forms.ToolStripMenuItem 'PNGTuber...'
$ptItem.add_Click({ Show-PtSettings })
$menu.Items.Insert(1, $ptItem)

Load-PtChars
if ($script:ptIndex -ge 0) { Apply-PtLayout; Set-PtFrame (Get-PtChar).idle }
Update-PtVisibility
Save-PtNow
$script:ptTimer.Start()
